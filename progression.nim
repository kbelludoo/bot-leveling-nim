import proto

type
  StatAllocation* = tuple[statId: uint32, points: uint32]

  ProgressSnapshot* = object
    hasProgress*: bool
    level*: int
    exp*: uint64
    xpToNext*: uint64
    promoLocked*: bool
    levelCap*: uint32
    bankedXp*: uint64

  FatigueSnapshot* = object
    hasFatigue*: bool
    fatigueMilli*: uint32
    farmAvailableMs*: uint64
    onlineKpm*: float64

  CharSnapshot* = object
    name*: string
    vocation*: string
    progress*: ProgressSnapshot
    gold*: int64
    hasGold*: bool
    hasStatPoints*: bool
    statPoints*: uint32
    hasTalentPoints*: bool
    talentPoints*: uint32
    fatigue*: FatigueSnapshot

func computeStatAllocation*(vocation: string, points: uint32): seq[StatAllocation] =
  ## Computes stat point distribution matching class scaling rules.
  if points == 0:
    return @[]
  result = @[]
  case vocation
  of "mago":
    let intPts = uint32(points.float * 0.8)
    let vitPts = points - intPts
    if intPts > 0: result.add((6'u32, intPts))
    if vitPts > 0: result.add((3'u32, vitPts))
  of "healer", "sacerdote":
    let intPts = uint32(points.float * 0.7)
    let vitPts = points - intPts
    if intPts > 0: result.add((6'u32, intPts))
    if vitPts > 0: result.add((3'u32, vitPts))
  of "arqueiro":
    let agiPts = uint32(points.float * 0.7)
    let perPts = points - agiPts
    if agiPts > 0: result.add((2'u32, agiPts))
    if perPts > 0: result.add((7'u32, perPts))
  of "assassino":
    let agiPts = uint32(points.float * 0.6)
    let perPts = points - agiPts
    if agiPts > 0: result.add((2'u32, agiPts))
    if perPts > 0: result.add((7'u32, perPts))
  else:
    let strPts = uint32(points.float * 0.8)
    let vitPts = points - strPts
    if strPts > 0: result.add((1'u32, strPts))
    if vitPts > 0: result.add((3'u32, vitPts))

func decodeProgress*(sub: openArray[byte]): ProgressSnapshot =
  ## Single-pass decoder for Progress sub-message (CharacterState Tag 3 / Patch Tag 2).
  result.hasProgress = true
  var offset = 0
  while offset < sub.len:
    let (tagOk, num, wtype) = consumeTag(sub, offset)
    if not tagOk: break
    if wtype == WireVarint:
      let (vOk, v) = consumeVarint(sub, offset)
      if not vOk: break
      case num
      of 1: result.level = clampToInt(v)
      of 2: result.exp = v
      of 3: result.xpToNext = v
      of 4: result.promoLocked = v == 1'u64
      of 5: result.levelCap = clampToUint32(v)
      of 6: result.bankedXp = v
      else: discard
    elif not skipField(sub, offset, wtype):
      break

func decodeWallet(sub: openArray[byte]): tuple[hasGold: bool, gold: int64] =
  var offset = 0
  while offset < sub.len:
    let (tagOk, num, wtype) = consumeTag(sub, offset)
    if not tagOk: break
    if wtype == WireVarint:
      let (vOk, v) = consumeVarint(sub, offset)
      if not vOk: break
      if num == 1:
        result.gold = clampToInt64(v)
        result.hasGold = true
    elif not skipField(sub, offset, wtype):
      break

func decodePoints(sub: openArray[byte]): tuple[hasStat, hasTalent: bool, statPts, talentPts: uint32] =
  var offset = 0
  while offset < sub.len:
    let (tagOk, num, wtype) = consumeTag(sub, offset)
    if not tagOk: break
    if wtype == WireVarint:
      let (vOk, v) = consumeVarint(sub, offset)
      if not vOk: break
      case num
      of 1:
        result.hasStat = true
        result.statPts = clampToUint32(v)
      of 2:
        result.hasTalent = true
        result.talentPts = clampToUint32(v)
      else: discard
    elif not skipField(sub, offset, wtype):
      break

func decodeFatigue*(sub: openArray[byte]): FatigueSnapshot =
  ## Decodes FatigueState protobuf sub-message (CharacterState Tag 20 / Patch Tag 18).
  result.hasFatigue = true
  var offset = 0
  while offset < sub.len:
    let (tagOk, num, wtype) = consumeTag(sub, offset)
    if not tagOk: break
    case wtype
    of WireVarint:
      let (vOk, v) = consumeVarint(sub, offset)
      if not vOk: break
      case num
      of 1: result.fatigueMilli = clampToUint32(v)
      of 4: result.farmAvailableMs = v
      else: discard
    of WireFixed64:
      let (fOk, raw) = consumeFixed64(sub, offset)
      if not fOk: break
      if num == 5:
        result.onlineKpm = cast[float64](raw)
    else:
      if not skipField(sub, offset, wtype):
        break

func decodeCharacterSnapshot*(data: openArray[byte], isPatch: bool): CharSnapshot =
  ## Shared safe decoder for CharacterState (isPatch=false) and CharacterPatch (isPatch=true).
  let progressTag = if isPatch: 2'u32 else: 3'u32
  let walletTag = if isPatch: 3'u32 else: 4'u32
  let pointsTag = if isPatch: 4'u32 else: 5'u32
  let fatigueTag = if isPatch: 18'u32 else: 20'u32

  var offset = 0
  while offset < data.len:
    let (tagOk, num, wtype) = consumeTag(data, offset)
    if not tagOk: break
    if wtype == WireBytes:
      let (bOk, sub) = consumeBytes(data, offset)
      if not bOk: break
      if not isPatch and num == 2'u32:
        result.name = parseStringField(sub, 1)
        result.vocation = parseStringField(sub, 6)
      elif num == progressTag:
        result.progress = decodeProgress(sub)
      elif num == walletTag:
        let w = decodeWallet(sub)
        if w.hasGold:
          result.gold = w.gold
          result.hasGold = true
      elif num == pointsTag:
        let pts = decodePoints(sub)
        if pts.hasStat:
          result.hasStatPoints = true
          result.statPoints = pts.statPts
        if pts.hasTalent:
          result.hasTalentPoints = true
          result.talentPoints = pts.talentPts
      elif num == fatigueTag:
        result.fatigue = decodeFatigue(sub)
    elif not skipField(data, offset, wtype):
      break

func decodeCharacterState*(data: openArray[byte]): CharSnapshot {.inline.} =
  decodeCharacterSnapshot(data, isPatch = false)

func decodeCharacterPatch*(data: openArray[byte]): CharSnapshot {.inline.} =
  decodeCharacterSnapshot(data, isPatch = true)

func shouldRestForFatigue*(fatigueMilli: uint32, farmAvailableMs: uint64): bool =
  ## Returns true when fatigue >= 80% or remaining farm timer < 2 minutes.
  fatigueMilli >= 800'u32 or (farmAvailableMs > 0'u64 and farmAvailableMs < 120_000'u64)

func canResumeFromRest*(fatigueMilli: uint32, farmAvailableMs: uint64, restElapsedSec: float): bool =
  ## Returns true after 5m rest once fatigue < 30% and farm timer recovered.
  let fatigueRecovered = fatigueMilli < 300'u32
  let farmRecovered = farmAvailableMs == 0'u64 or farmAvailableMs > 600_000'u64
  restElapsedSec > 300.0 and fatigueRecovered and farmRecovered
