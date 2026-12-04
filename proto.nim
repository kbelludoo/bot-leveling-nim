const
  WireVarint* = 0'u32
  WireFixed64* = 1'u32
  WireBytes* = 2'u32
  WireFixed32* = 5'u32

func appendVarint*(buf: var seq[byte], val: uint64) =
  var v = val
  while v >= 0x80'u64:
    buf.add(byte((v and 0x7F'u64) or 0x80'u64))
    v = v shr 7
  buf.add(byte(v and 0x7F'u64))

func appendTag*(buf: var seq[byte], fieldNumber: uint32, wireType: uint32) =
  let key = (fieldNumber shl 3) or wireType
  appendVarint(buf, key.uint64)

func appendFixed32*(buf: var seq[byte], val: uint32) =
  buf.add(byte(val and 0xFF'u32))
  buf.add(byte((val shr 8) and 0xFF'u32))
  buf.add(byte((val shr 16) and 0xFF'u32))
  buf.add(byte((val shr 24) and 0xFF'u32))

func appendBytes*(buf: var seq[byte], bytes: openArray[byte]) =
  appendVarint(buf, bytes.len.uint64)
  for b in bytes:
    buf.add(b)

func appendString*(buf: var seq[byte], s: string) =
  appendVarint(buf, s.len.uint64)
  for c in s:
    buf.add(byte(ord(c)))

func wrapClientMsg*(reqId: uint64, opcodeTag: uint32, payload: openArray[byte]): seq[byte] =
  result = @[]
  appendTag(result, 1, WireVarint)
  appendVarint(result, reqId)
  appendTag(result, opcodeTag, WireBytes)
  appendBytes(result, payload)

func buildAuthLogin*(reqId: uint64, user, pass: string): seq[byte] =
  var payload: seq[byte] = @[]
  appendTag(payload, 1, WireBytes)
  appendString(payload, user)
  appendTag(payload, 2, WireBytes)
  appendString(payload, pass)
  result = wrapClientMsg(reqId, 4, payload)

func buildAuthResume*(reqId: uint64, token: string): seq[byte] =
  var payload: seq[byte] = @[]
  appendTag(payload, 1, WireBytes)
  appendString(payload, token)
  result = wrapClientMsg(reqId, 5, payload)

func buildPing*(reqId: uint64): seq[byte] =
  result = wrapClientMsg(reqId, 2, [])

func buildStartHunt*(reqId: uint64, gateId: string, tierMin: uint32, difficulty: string): seq[byte] =
  var payload: seq[byte] = @[]
  if gateId.len > 0:
    appendTag(payload, 1, WireBytes)
    appendString(payload, gateId)
  if tierMin > 0:
    appendTag(payload, 2, WireVarint)
    appendVarint(payload, tierMin.uint64)
  if difficulty.len > 0:
    appendTag(payload, 3, WireBytes)
    appendString(payload, difficulty)
  result = wrapClientMsg(reqId, 30, payload)

func buildLeaveHunt*(reqId: uint64): seq[byte] =
  result = wrapClientMsg(reqId, 31, [])

func buildGiveUp*(reqId: uint64): seq[byte] =
  result = wrapClientMsg(reqId, 36, [])

func buildRevive*(reqId: uint64): seq[byte] =
  result = wrapClientMsg(reqId, 35, [])

func buildEquipBest*(reqId: uint64): seq[byte] =
  var payload: seq[byte] = @[]
  appendTag(payload, 1, WireVarint)
  appendVarint(payload, 2)
  result = wrapClientMsg(reqId, 54, payload)

func buildRepairAll*(reqId: uint64): seq[byte] =
  var payload: seq[byte] = @[]
  appendTag(payload, 2, WireVarint)
  appendVarint(payload, 0)
  result = wrapClientMsg(reqId, 65, payload)

func buildSetAutomation*(reqId: uint64, level: uint32): seq[byte] =
  var hpPotion: seq[byte] = @[]
  appendTag(hpPotion, 1, WireVarint)
  appendVarint(hpPotion, 1) # POTION_TIER_PEQUENA
  appendTag(hpPotion, 2, WireFixed32)
  appendFixed32(hpPotion, 0x3f000000'u32) # 0.5f threshold
  appendTag(hpPotion, 3, WireVarint)
  appendVarint(hpPotion, 1) # fallback = true
  appendTag(hpPotion, 4, WireVarint)
  appendVarint(hpPotion, 1) # best_fit = true

  var manaPotion: seq[byte] = @[]
  appendTag(manaPotion, 1, WireVarint)
  appendVarint(manaPotion, 1) # POTION_TIER_PEQUENA
  appendTag(manaPotion, 2, WireFixed32)
  appendFixed32(manaPotion, 0x3e99999a'u32) # 0.3f threshold
  appendTag(manaPotion, 3, WireVarint)
  appendVarint(manaPotion, 1) # fallback = true
  appendTag(manaPotion, 4, WireVarint)
  appendVarint(manaPotion, 1) # best_fit = true

  var autoMsg: seq[byte] = @[]
  appendTag(autoMsg, 2, WireVarint)
  appendVarint(autoMsg, 1) # auto_continue
  if level >= 15:
    appendTag(autoMsg, 5, WireVarint)
    appendVarint(autoMsg, 1) # auto_arise
  appendTag(autoMsg, 6, WireVarint)
  appendVarint(autoMsg, 1) # auto_chest
  appendTag(autoMsg, 7, WireBytes)
  appendBytes(autoMsg, hpPotion)
  appendTag(autoMsg, 8, WireBytes)
  appendBytes(autoMsg, manaPotion)
  if level >= 15:
    appendTag(autoMsg, 9, WireVarint)
    appendVarint(autoMsg, 1) # auto_shadow_potion
    appendTag(autoMsg, 16, WireVarint)
    appendVarint(autoMsg, 1) # auto_shadow_revive
  appendTag(autoMsg, 21, WireVarint)
  appendVarint(autoMsg, 1) # auto_repair
  appendTag(autoMsg, 26, WireVarint)
  appendVarint(autoMsg, 1) # auto_revive

  var setAuto: seq[byte] = @[]
  appendTag(setAuto, 1, WireBytes)
  appendBytes(setAuto, autoMsg)
  result = wrapClientMsg(reqId, 98, setAuto)

func buildClaimMissions*(reqId: uint64): seq[byte] =
  var payload: seq[byte] = @[]
  appendTag(payload, 1, WireVarint)
  appendVarint(payload, 1)
  appendTag(payload, 2, WireVarint)
  appendVarint(payload, 1)
  appendTag(payload, 3, WireBytes)
  appendString(payload, "daily")
  result = wrapClientMsg(reqId, 410, payload)

func buildPartyInvite*(reqId: uint64, targetName: string): seq[byte] =
  var inviteByName: seq[byte] = @[]
  appendTag(inviteByName, 1, WireBytes)
  appendString(inviteByName, targetName)

  var partyReq: seq[byte] = @[]
  appendTag(partyReq, 2, WireBytes)
  appendBytes(partyReq, inviteByName)
  result = wrapClientMsg(reqId, 290, partyReq)

func buildPartyAnswer*(reqId: uint64, fromAccount: int64, accept: bool): seq[byte] =
  var answer: seq[byte] = @[]
  appendTag(answer, 1, WireVarint)
  appendVarint(answer, fromAccount.uint64)
  appendTag(answer, 2, WireVarint)
  appendVarint(answer, if accept: 1'u64 else: 0'u64)

  var partyReq: seq[byte] = @[]
  appendTag(partyReq, 3, WireBytes)
  appendBytes(partyReq, answer)
  result = wrapClientMsg(reqId, 290, partyReq)

func buildShadowTeamBest*(reqId: uint64): seq[byte] =
  var payload: seq[byte] = @[]
  appendTag(payload, 1, WireVarint)
  appendVarint(payload, 5) # SHADOW_TEAM_ACTION_BEST
  result = wrapClientMsg(reqId, 121, payload)

func buildShadowEquipBest*(reqId: uint64): seq[byte] =
  var payload: seq[byte] = @[]
  appendTag(payload, 2, WireVarint)
  appendVarint(payload, 1) # team = true
  result = wrapClientMsg(reqId, 127, payload)

func buildShadowExpedition*(reqId: uint64, claim: bool = true, startBest: bool = true): seq[byte] =
  var payload: seq[byte] = @[]
  if claim:
    appendTag(payload, 6, WireVarint)
    appendVarint(payload, 1) # collect_all = true
  else:
    appendTag(payload, 1, WireVarint)
    appendVarint(payload, 1) # panel = true
  discard startBest
  result = wrapClientMsg(reqId, 133, payload)

func buildAllocateStats*(reqId: uint64, statAmounts: openArray[(uint32, uint32)]): seq[byte] =
  var payload: seq[byte] = @[]
  for (statId, pts) in statAmounts:
    var sa: seq[byte] = @[]
    appendTag(sa, 1, WireVarint)
    appendVarint(sa, statId.uint64)
    appendTag(sa, 2, WireVarint)
    appendVarint(sa, pts.uint64)
    appendTag(payload, 1, WireBytes)
    appendBytes(payload, sa)
  result = wrapClientMsg(reqId, 90, payload)

func buildAllocateTalent*(reqId: uint64, nodeId: string, points: uint32): seq[byte] =
  var payload: seq[byte] = @[]
  appendTag(payload, 1, WireBytes)
  appendString(payload, nodeId)
  appendTag(payload, 2, WireVarint)
  appendVarint(payload, points.uint64)
  result = wrapClientMsg(reqId, 92, payload)

func buildStartPromotion*(reqId: uint64): seq[byte] =
  var promo: seq[byte] = @[]
  appendTag(promo, 2, WireVarint)
  appendVarint(promo, 1)
  result = wrapClientMsg(reqId, 99, promo)

func buildCombineGems*(reqId: uint64, tier: uint32): seq[byte] =
  var payload: seq[byte] = @[]
  appendTag(payload, 1, WireVarint)
  appendVarint(payload, tier.uint64)
  appendTag(payload, 2, WireVarint)
  appendVarint(payload, 1)
  result = wrapClientMsg(reqId, 85, payload)

func buildEnchant*(reqId: uint64, slot: uint32, safeOnly: bool): seq[byte] =
  var payload: seq[byte] = @[]
  appendTag(payload, 1, WireVarint)
  appendVarint(payload, slot.uint64)
  if safeOnly:
    appendTag(payload, 2, WireVarint)
    appendVarint(payload, 1)
  result = wrapClientMsg(reqId, 80, payload)

func clampToUint32*(v: uint64): uint32 =
  if v > uint64(high(uint32)): high(uint32) else: v.uint32

func clampToInt64*(v: uint64): int64 =
  if v > uint64(high(int64)): high(int64) else: v.int64

func clampToInt*(v: uint64): int =
  if v > uint64(high(int)): high(int) else: v.int

# Decoding helpers
func consumeVarint*(data: openArray[byte], offset: var int): tuple[ok: bool, val: uint64] =
  var v: uint64 = 0
  var shift: int = 0
  while offset < data.len:
    let b = data[offset]
    inc offset
    v = v or ((b.uint64 and 0x7F'u64) shl shift)
    if (b and 0x80'u8) == 0:
      return (true, v)
    shift += 7
    if shift >= 64: return (false, 0'u64)
  return (false, 0'u64)

func consumeTag*(data: openArray[byte], offset: var int): tuple[ok: bool, num: uint32, wtype: uint32] =
  let (ok, v) = consumeVarint(data, offset)
  if not ok: return (false, 0'u32, 0'u32)
  return (true, uint32((v shr 3) and 0xFFFFFFFF'u64), uint32(v and 0x07'u64))

func consumeBytes*(data: openArray[byte], offset: var int): tuple[ok: bool, bytes: seq[byte]] =
  let (ok, len) = consumeVarint(data, offset)
  if not ok: return (false, @[])
  if offset < 0 or offset > data.len or len > uint64(data.len - offset):
    return (false, @[])
  let l = len.int
  var s = newSeqOfCap[byte](l)
  for i in offset ..< offset + l:
    s.add(data[i])
  offset += l
  return (true, s)

func consumeFixed64*(data: openArray[byte], offset: var int): tuple[ok: bool, val: uint64] =
  if offset + 8 > data.len: return (false, 0'u64)
  var v: uint64 = 0
  for i in 0 .. 7:
    v = v or (data[offset + i].uint64 shl (i * 8))
  offset += 8
  return (true, v)

func skipField*(data: openArray[byte], offset: var int, wtype: uint32): bool =
  case wtype
  of WireVarint:
    let (vOk, _) = consumeVarint(data, offset)
    return vOk
  of WireBytes:
    let (bOk, len) = consumeVarint(data, offset)
    if not bOk or offset < 0 or offset > data.len or len > uint64(data.len - offset):
      return false
    offset += len.int
    return true
  of WireFixed32:
    if offset + 4 > data.len: return false
    offset += 4
    return true
  of WireFixed64:
    if offset + 8 > data.len: return false
    offset += 8
    return true
  else:
    return false

func parseStringField*(data: openArray[byte], targetNum: uint32): string =
  var offset = 0
  while offset < data.len:
    let (tagOk, num, wtype) = consumeTag(data, offset)
    if not tagOk: break
    if wtype == WireBytes:
      let (bOk, bData) = consumeBytes(data, offset)
      if not bOk: break
      if num == targetNum:
        var str = newStringOfCap(bData.len)
        for b in bData: str.add(chr(b))
        return str
    elif not skipField(data, offset, wtype):
      break
  return ""

func parseVarintField*(data: openArray[byte], targetNum: uint32): uint64 =
  var offset = 0
  while offset < data.len:
    let (tagOk, num, wtype) = consumeTag(data, offset)
    if not tagOk: break
    if wtype == WireVarint:
      let (vOk, v) = consumeVarint(data, offset)
      if not vOk: break
      if num == targetNum: return v
    elif not skipField(data, offset, wtype):
      break
  return 0'u64
