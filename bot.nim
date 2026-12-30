import std/[asyncdispatch, json, monotimes, os, strformat, strutils, times]
import types, proto, catalog, socket, stealth, progression
import mini_ia

type
  BotInstance* = ref object
    config*: AccountConfig
    socket*: LevelingSocketClient
    status*: CharacterStatus
    reqCounter*: uint64
    inGame*: bool
    isHunting*: bool
    startTime*: float
    running*: bool
    statPoints*: uint32
    talentPoints*: uint32
    promotionLocked*: bool
    levelCap*: uint32
    bankedXp*: uint64
    automationConfigured*: bool
    lastAutomationLevel*: int
    fatigueMilli*: uint32
    farmAvailableMs*: uint64
    onlineKpm*: float64
    isResting*: bool
    restStartTime*: float
    xpStartTime*: float
    lastLevel*: int
    lastExp*: uint64
    totalXpGained*: uint64
    lastShadowCheck*: float
    lastPromotionCheck*: float
    lastFatigueLog*: float
    lastGemCheck*: float
    lastEnchantCheck*: float
    huntTierPenalty*: int
    deathFallbackUntil*: float

proc newBotInstance*(config: AccountConfig): BotInstance =
  new(result)
  result.config = config
  let deviceUuid = if config.credentials.deviceUuid.len > 0: config.credentials.deviceUuid
                   else: newUUID4()
  let wsUrl = buildWebSocketUrl(deviceUuid, config.credentials.origin)
  result.socket = newLevelingSocketClient(wsUrl, config.localIp, config.credentials.origin)
  result.status = CharacterStatus(
    id: config.id, name: config.name, running: false, level: 1, vocation: "",
    hp: 100, maxHp: 100, mana: 50, maxMana: 50, gold: 0,
    currentArea: "Blue Gate (Rato da Ruína Nv 5)", status: "Conectando ao servidor...",
    kills: 0, expPerHour: 0.0, durationSec: 0, codexInfo: "Completo (3/3 mobs) | Foco XP", logs: @[]
  )
  result.reqCounter = 1
  result.startTime = epochTime()
  result.levelCap = 100

proc nextReqId(self: BotInstance): uint64 =
  result = self.reqCounter
  inc self.reqCounter

proc addLog*(self: BotInstance, msg: string) =
  echo fmt"[{self.config.id}] {msg}"
  if self.status.logs.len >= 15:
    self.status.logs.delete(0)
  self.status.logs.add(msg)

proc persistSessionToken(accId, token: string) =
  ## Persists renewed session token into accounts.json so restarts resume cleanly via Tag 5.
  if token.len == 0 or not fileExists("accounts.json"): return
  try:
    var root = parseJson(readFile("accounts.json"))
    if root.kind != JArray: return
    var changed = false
    for item in root:
      if item{"id"}.getStr("") == accId and item.hasKey("credentials"):
        if item["credentials"]{"token"}.getStr("") != token:
          item["credentials"]["token"] = %token
          changed = true
    if changed:
      writeFile("accounts.json", pretty(root, 2))
  except CatchableError:
    discard

proc sendAuth*(self: BotInstance): Future[bool] {.async.} =
  let reqId = self.nextReqId()
  if self.config.credentials.token.len > 0:
    self.addLog("Autenticando via Session Token seguro (Tag 5 - Resume)...")
    result = await self.socket.sendBinary(buildAuthResume(reqId, self.config.credentials.token))
  else:
    self.addLog("Autenticando via Login/Senha (Tag 4 - Login)...")
    let user = if self.config.credentials.username.len > 0: self.config.credentials.username
               else: self.config.credentials.email
    result = await self.socket.sendBinary(buildAuthLogin(reqId, user, self.config.credentials.password))

func isFatalAuthError(status: string): bool =
  status.contains("banned") or status.contains("invalid_credentials")

proc sendAllocatePendingStats*(self: BotInstance): Future[bool] {.async.} =
  if self.statPoints == 0'u32 or not self.config.settings.autoStats:
    return false
  let pts = self.statPoints
  self.statPoints = 0'u32
  let voc = if self.status.vocation.len > 0: self.status.vocation else: self.config.settings.preferredClass
  let allocs = computeStatAllocation(voc, pts)
  if allocs.len == 0:
    return false
  result = await self.socket.sendBinary(buildAllocateStats(self.nextReqId(), allocs))
  if result:
    self.addLog(fmt"Atributos distribuídos automaticamente (+{pts} pts para {voc}).")
  else:
    self.statPoints += pts

proc sendShadowManagement*(self: BotInstance): Future[bool] {.async.} =
  if self.status.level < 15 or not self.config.settings.autoShadows: return false
  discard await self.socket.sendBinary(buildShadowTeamBest(self.nextReqId()))
  await pacingDelay(300, 600)
  discard await self.socket.sendBinary(buildShadowEquipBest(self.nextReqId()))
  await pacingDelay(300, 600)
  result = await self.socket.sendBinary(buildShadowExpedition(self.nextReqId(), true, true))
  self.addLog("Sombras/Almas: Melhor time e equipamentos atualizados.")

proc applyFatigue(self: BotInstance, f: FatigueSnapshot) =
  if not f.hasFatigue: return
  self.fatigueMilli = f.fatigueMilli
  self.farmAvailableMs = f.farmAvailableMs
  self.onlineKpm = f.onlineKpm
  let now = epochTime()
  if now - self.lastFatigueLog > 120.0:
    self.lastFatigueLog = now
    let fatPct = f.fatigueMilli.float / 10.0
    let farmMin = f.farmAvailableMs.float / 60000.0
    self.addLog(fmt"Fadiga: {fatPct:.1f}% | Farm Disp.: {farmMin:.1f} min | KPM: {f.onlineKpm:.1f}")

proc applyProgress(self: BotInstance, p: ProgressSnapshot, isInitial: bool) {.async.} =
  if not p.hasProgress: return
  let lvl = p.level
  if lvl > 0 and lvl < 200:
    if not isInitial and self.lastLevel > 0 and lvl > self.lastLevel:
      self.addLog(fmt"🎉 LEVEL UP! Nível {self.lastLevel} -> {lvl}!")
      self.huntTierPenalty = 0
      self.deathFallbackUntil = 0.0
      if lvl >= 15 and self.lastAutomationLevel < 15:
        self.automationConfigured = false
    elif isInitial:
      self.addLog(fmt"Status sincronizado: Nível {lvl} ({self.status.vocation})")
    self.status.level = lvl
    self.status.hp = 200 + (lvl * 25)
    self.status.maxHp = self.status.hp
    self.status.mana = 100 + (lvl * 15)
    self.status.maxMana = self.status.mana

  let now = epochTime()
  if self.xpStartTime == 0.0:
    self.xpStartTime = now
  elif not isInitial:
    var gain = 0'u64
    if lvl > self.lastLevel and self.lastLevel > 0:
      gain = p.exp + 500'u64
    elif p.exp > self.lastExp:
      gain = p.exp - self.lastExp
    if gain > 0'u64:
      self.totalXpGained += gain
      let elapsedH = (now - self.xpStartTime) / 3600.0
      if elapsedH > 0.001:
        self.status.expPerHour = self.totalXpGained.float / elapsedH
      let pct = if p.xpToNext > 0'u64: (p.exp.float / p.xpToNext.float) * 100.0 else: 0.0
      self.addLog(fmt"EXP +{gain} | Nv {self.status.level} ({pct:.1f}%) | {self.status.expPerHour:.0f} EXP/h")

  if lvl > 0 and lvl < 200:
    self.lastLevel = lvl
  self.lastExp = p.exp
  self.promotionLocked = p.promoLocked
  if p.levelCap > 0'u32: self.levelCap = p.levelCap
  self.bankedXp = p.bankedXp

  if p.promoLocked and self.config.settings.autoPromotion and (now - self.lastPromotionCheck > 30.0):
    self.lastPromotionCheck = now
    self.addLog(fmt"⚡ Cap de Nível {self.levelCap} atingido! Iniciando Promoção de Rank...")
    discard await self.socket.sendBinary(buildStartPromotion(self.nextReqId()))

proc applyCharacterSnapshot(self: BotInstance, snap: CharSnapshot, isInitial: bool) {.async.} =
  if isInitial:
    if snap.name.len > 0: self.status.name = snap.name
    if snap.vocation.len > 0: self.status.vocation = snap.vocation
  if snap.hasGold: self.status.gold = snap.gold
  if snap.hasStatPoints: self.statPoints = snap.statPoints
  if snap.hasTalentPoints: self.talentPoints = snap.talentPoints
  self.applyFatigue(snap.fatigue)
  await self.applyProgress(snap.progress, isInitial)
  discard await self.sendAllocatePendingStats()

proc handleInboundPacket*(self: BotInstance, data: seq[byte]) {.async.} =
  var offset = 0
  while offset < data.len:
    let (tagOk, num, wtype) = consumeTag(data, offset)
    if not tagOk: break
    if wtype != WireBytes:
      if not skipField(data, offset, wtype): break
      continue
    let (bOk, bytesVal) = consumeBytes(data, offset)
    if not bOk: break

    case num
    of 2: # Error
      let errMsg = parseStringField(bytesVal, 1)
      if errMsg in ["party.invite.in_party", "ratelimit.party"]:
        self.addLog("Party sincronizada.")
      elif errMsg in ["shadow.notFound", "missions.unknown", "repair.nothing", "promotion.level"]:
        discard
      elif errMsg.len > 0:
        self.addLog(fmt"Servidor mensagem: {errMsg}")
        if errMsg in ["account.banned", "account.invalid_credentials"]:
          self.status.status = fmt"Erro: {errMsg}"
        elif errMsg == "session.expired":
          self.addLog("Session token expirado! Reautenticando com login/senha...")
          self.config.credentials.token = ""
          if self.socket.isConnected:
            discard await self.sendAuth()
    of 4: # AuthOk
      let tok = parseStringField(bytesVal, 1)
      let username = parseStringField(bytesVal, 3)
      if tok.len > 0:
        self.config.credentials.token = tok
        persistSessionToken(self.config.id, tok)
      self.inGame = true
      self.automationConfigured = false
      self.status.status = if self.isResting: "resting" else: "hunting"
      if username.len > 0: self.status.name = username
      self.addLog(fmt"Login bem-sucedido! Bem-vindo, {self.status.name}.")
    of 6: # SessionEnded
      self.isHunting = false
    of 8: # CharacterState
      await self.applyCharacterSnapshot(decodeCharacterState(bytesVal), isInitial = true)
    of 9: # CharacterPatch
      await self.applyCharacterSnapshot(decodeCharacterPatch(bytesVal), isInitial = false)
    of 14: # WorldEvents
      inc self.status.kills
    of 30: # StartHuntResult
      self.isHunting = true
      let gateId = parseStringField(bytesVal, 1)
      let tierMin = clampToInt(parseVarintField(bytesVal, 2))
      if gateId.len > 0:
        self.status.currentArea = getHuntName(gateId, tierMin)
        self.status.status = "hunting"
        self.addLog(fmt"Caçada iniciada: {self.status.currentArea}")
    of 31, 36: # LeaveHuntResult, GiveUpResult
      self.isHunting = false
    of 43: # DeathState
      self.isHunting = false
      self.huntTierPenalty = min(2, self.huntTierPenalty + 1)
      self.deathFallbackUntil = epochTime() + 600.0
      let safeTier = getSafeHuntForLevel(self.status.level, self.huntTierPenalty)
      self.addLog(fmt"⚠️ Derrotado em combate! Recuando para caçada segura: {safeTier.gateName} ({safeTier.monsterName} Nv {safeTier.areaLevel}).")
      discard await self.socket.sendBinary(buildGiveUp(self.nextReqId()))
    else:
      discard

proc readerLoop*(self: BotInstance) {.async.} =
  while self.running and self.socket.isConnected:
    let msg = await self.socket.readBinaryMessage()
    if msg.len > 0:
      await self.handleInboundPacket(msg)
    else:
      break
  self.socket.isConnected = false
  self.inGame = false
  self.isHunting = false
  if not isFatalAuthError(self.status.status):
    self.status.status = "Conectando ao servidor..."

proc pingLoop*(self: BotInstance) {.async.} =
  while self.running:
    await sleepAsync(applyJitter(2000, 0.15))
    if self.socket.isConnected and self.inGame:
      discard await self.socket.sendBinary(buildPing(self.nextReqId()))

proc huntLoop*(self: BotInstance) {.async.} =
  while self.running:
    await sleepAsync(applyJitter(5000, 0.20))
    if not (self.socket.isConnected and self.inGame): continue
    if not self.automationConfigured:
      self.automationConfigured = true
      self.lastAutomationLevel = self.status.level
      discard await self.socket.sendBinary(buildSetAutomation(self.nextReqId(), self.status.level.uint32))
    if self.statPoints > 0'u32:
      discard await self.sendAllocatePendingStats()

    if shouldRestForFatigue(self.fatigueMilli, self.farmAvailableMs) and not self.isResting:
      self.isResting = true
      self.restStartTime = epochTime()
      if self.isHunting:
        discard await self.socket.sendBinary(buildLeaveHunt(self.nextReqId()))
        self.isHunting = false
      self.status.status = "resting"
      self.addLog("💤 Descanso iniciado por fadiga/limite de farm.")
      continue

    if self.isResting:
      if canResumeFromRest(self.fatigueMilli, self.farmAvailableMs, epochTime() - self.restStartTime):
        self.isResting = false
        self.automationConfigured = false
        self.status.status = "hunting"
        self.addLog("⚡ Descanso concluído! Retomando caçada.")
      else:
        continue

    if self.huntTierPenalty > 0 and epochTime() >= self.deathFallbackUntil:
      self.huntTierPenalty = 0

    if self.config.settings.autoHunt and not self.isHunting and not isFatalAuthError(self.status.status):
      let best = getSafeHuntForLevel(self.status.level, self.huntTierPenalty)
      discard await self.socket.sendBinary(buildStartHunt(self.nextReqId(), best.gateId, best.tierMin.uint32, best.difficulty))

proc maintenanceLoop*(self: BotInstance) {.async.} =
  # Mini IA persistente entre ciclos: retoma pesos do mini_ia.log ao abrir.
  # As medidas do ciclo anterior geram o intervalo dormido; o resultado
  # dos envios de manutencao deste ciclo julga esse ajuste (bom/ruim).
  var ia = novaMiniIaLeveling()
  var medidas = MedidasLeveling()  # sem dados: base de 45s, como antes
  var manutencoesOkRecentes = 0
  var ultimoCicloOk = epochTime()
  while self.running:
    let medidasUsadas = medidas
    await sleepAsync(applyJitter(ia.intervaloManutencaoMs(medidasUsadas), 0.20))
    if self.isResting: continue  # descanso intencional nao e falha
    if not (self.socket.isConnected and self.inGame):
      # Socket fora do jogo apos a espera: sinal real de falha do ciclo.
      try:
        ia.registrarResultado(medidasUsadas, funcionou = false)
      except CatchableError:
        discard  # aprendizado/log nunca derruba o loop
      manutencoesOkRecentes = 0
      medidas = MedidasLeveling(errosSocket: 1.0,
        latenciaMs: medidasUsadas.latenciaMs, manutencoesOk: 0.0,
        tempoSemEventoSeg: epochTime() - ultimoCicloOk)
      continue
    let now = epochTime()
    var envios = 0
    var errosEnvio = 0
    var latenciaEnviosMs = 0.0
    var enviosMedidos = 0
    template contaEnvio(fut: untyped, medirLatencia: bool = true) =
      let inicioEnvio = getMonoTime()
      let envioOk = await fut
      inc envios
      if medirLatencia:
        latenciaEnviosMs += (getMonoTime() - inicioEnvio).inMilliseconds.float
        inc enviosMedidos
      if not envioOk: inc errosEnvio
    if self.config.settings.autoEquip:
      contaEnvio(self.socket.sendBinary(buildEquipBest(self.nextReqId())))
      await pacingDelay(300, 600)
    if self.config.settings.autoRepair:
      contaEnvio(self.socket.sendBinary(buildRepairAll(self.nextReqId())))
      await pacingDelay(300, 600)
    if self.config.settings.autoMissions:
      contaEnvio(self.socket.sendBinary(buildClaimMissions(self.nextReqId())))
      await pacingDelay(300, 600)
    if self.config.settings.autoShadows and (now - self.lastShadowCheck > 180.0):
      self.lastShadowCheck = now
      contaEnvio(self.sendShadowManagement(), medirLatencia = false)
      await pacingDelay(300, 600)
    if self.status.gold >= self.config.settings.goldReserve:
      if self.config.settings.autoGems and (now - self.lastGemCheck > 300.0):
        self.lastGemCheck = now
        contaEnvio(self.socket.sendBinary(buildCombineGems(self.nextReqId(), 0'u32)))
        await pacingDelay(300, 600)
      if self.config.settings.autoEnchant and (now - self.lastEnchantCheck > 300.0):
        self.lastEnchantCheck = now
        for slot in 1'u32 .. 6'u32:
          contaEnvio(self.socket.sendBinary(buildEnchant(self.nextReqId(), slot, true)))
          await pacingDelay(150, 300)
    if envios == 0:
      continue  # nada habilitado para enviar: sem sinal, sem aprendizado
    # Bom = todos os envios do socket ok; ruim = qualquer envio falhou.
    let funcionou = errosEnvio == 0
    try:
      ia.registrarResultado(medidasUsadas, funcionou)
    except CatchableError:
      discard  # aprendizado/log nunca derruba o loop
    if funcionou:
      inc manutencoesOkRecentes
      ultimoCicloOk = epochTime()
    else:
      manutencoesOkRecentes = 0
    medidas = MedidasLeveling(
      errosSocket: errosEnvio.float,
      latenciaMs: if enviosMedidos > 0:
                    latenciaEnviosMs / enviosMedidos.float
                  else: medidasUsadas.latenciaMs,
      manutencoesOk: manutencoesOkRecentes.float,
      tempoSemEventoSeg: epochTime() - ultimoCicloOk)

proc run*(self: BotInstance) {.async.} =
  self.running = true
  self.status.running = true
  asyncCheck self.pingLoop()
  asyncCheck self.huntLoop()
  asyncCheck self.maintenanceLoop()
  var reconnWaitMs = 3000
  while self.running:
    if await self.socket.connect():
      reconnWaitMs = 3000
      discard await self.sendAuth()
      await self.readerLoop()
    else:
      self.status.status = "Conectando ao servidor..."
    if isFatalAuthError(self.status.status):
      await sleepAsync(60000)
    else:
      await sleepAsync(applyJitter(reconnWaitMs, 0.20))
      if reconnWaitMs < 30000:
        reconnWaitMs += 5000
