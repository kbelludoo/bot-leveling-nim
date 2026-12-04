import std/unittest
import ../proto
import ../progression
import ../catalog
import ../socket

func buildFieldBytes(num: uint32, sub: openArray[byte]): seq[byte] =
  result = @[]
  appendTag(result, num, WireBytes)
  appendBytes(result, sub)

func buildFieldVarint(num: uint32, val: uint64): seq[byte] =
  result = @[]
  appendTag(result, num, WireVarint)
  appendVarint(result, val)

func buildFieldString(num: uint32, s: string): seq[byte] =
  result = @[]
  appendTag(result, num, WireBytes)
  appendString(result, s)

func buildFieldFixed64(num: uint32, val: uint64): seq[byte] =
  result = @[]
  appendTag(result, num, WireFixed64)
  for i in 0 .. 7:
    result.add(byte((val shr (i * 8)) and 0xFF'u64))

suite "Protocol Builders and Fail-Closed Decoding":
  test "buildAllocateStats encodes Tag 90 with StatAmount entries":
    let pkt = buildAllocateStats(42'u64, [(2'u32, 12'u32), (7'u32, 8'u32)])
    var offset = 0
    let (ok1, num1, wt1) = consumeTag(pkt, offset)
    check ok1 and num1 == 1'u32 and wt1 == WireVarint
    let (vOk, reqId) = consumeVarint(pkt, offset)
    check vOk and reqId == 42'u64
    let (ok2, num2, wt2) = consumeTag(pkt, offset)
    check ok2 and num2 == 90'u32 and wt2 == WireBytes
    let (bOk, payload) = consumeBytes(pkt, offset)
    check bOk and payload.len > 0

  test "buildStartPromotion, buildCombineGems, buildEnchant encode expected opcodes":
    let promo = buildStartPromotion(7'u64)
    var off = 0
    discard consumeTag(promo, off)
    discard consumeVarint(promo, off)
    let (okP, tagP, wtP) = consumeTag(promo, off)
    check okP and tagP == 99'u32 and wtP == WireBytes

    let gems = buildCombineGems(8'u64, 1'u32)
    off = 0
    discard consumeTag(gems, off)
    discard consumeVarint(gems, off)
    let (okG, tagG, _) = consumeTag(gems, off)
    check okG and tagG == 85'u32

    let ench = buildEnchant(9'u64, 3'u32, true)
    off = 0
    discard consumeTag(ench, off)
    discard consumeVarint(ench, off)
    let (okE, tagE, _) = consumeTag(ench, off)
    check okE and tagE == 80'u32

  test "truncated or malformed protobuf buffers fail closed safely":
    let truncatedBytes = @[byte((1 shl 3) or WireBytes), byte(10), byte(1), byte(2)]
    check parseStringField(truncatedBytes, 1) == ""
    check parseVarintField(truncatedBytes, 1) == 0'u64

    let truncatedFixed = @[byte((1 shl 3) or WireFixed64), byte(1), byte(2)]
    check parseVarintField(truncatedFixed, 2) == 0'u64

    var overVarint = newSeq[byte](12)
    for i in 0 ..< 12: overVarint[i] = 0x80'u8
    var off = 0
    let (ok, _) = consumeVarint(overVarint, off)
    check not ok

    # Adversarial huge WireBytes length (>= high(int) and 0x7FFFFFFFFFFFFFFF) must fail closed without overflow
    let hugeLen = buildFieldVarint(1, 0x7FFFFFFFFFFFFFFF'u64)
    var hugePacket = @[byte((1 shl 3) or WireBytes)]
    for i in 1 ..< hugeLen.len: hugePacket.add(hugeLen[i])
    hugePacket.add(0xAA'u8)
    var hOff = 0
    discard consumeTag(hugePacket, hOff)
    let (hOk, hBytes) = consumeBytes(hugePacket, hOff)
    check not hOk and hBytes.len == 0

    let umaxLen = buildFieldVarint(1, high(uint64))
    var umaxPacket = @[byte((1 shl 3) or WireBytes)]
    for i in 1 ..< umaxLen.len: umaxPacket.add(umaxLen[i])
    var uOff = 0
    discard consumeTag(umaxPacket, uOff)
    let (uOk, _) = consumeBytes(umaxPacket, uOff)
    check not uOk

    # Narrowing varint clamp tests (> uint32.high and > int64.high)
    check clampToUint32(high(uint64)) == high(uint32)
    check clampToInt64(high(uint64)) == high(int64)
    check clampToInt(high(uint64)) == high(int)

  test "Sec-WebSocket-Accept matches RFC 6455 test vector":
    check computeWebSocketAccept("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="

  test "decodeWallet supports zero gold update explicitly":
    var patch: seq[byte] = @[]
    patch.add(buildFieldBytes(3, buildFieldVarint(1, 0'u64)))
    let pt = decodeCharacterPatch(patch)
    check pt.hasGold and pt.gold == 0

suite "Character State, Patch, Fatigue and Stat Scaling":
  test "decodeCharacterState extracts identity, progress, promo cap, wallet, points and fatigue":
    var idSub: seq[byte] = @[]
    idSub.add(buildFieldString(1, "kbel"))
    idSub.add(buildFieldString(6, "assassino"))

    var progSub: seq[byte] = @[]
    progSub.add(buildFieldVarint(1, 16'u64))
    progSub.add(buildFieldVarint(2, 1250'u64))
    progSub.add(buildFieldVarint(3, 5000'u64))
    progSub.add(buildFieldVarint(4, 1'u64))
    progSub.add(buildFieldVarint(5, 20'u64))
    progSub.add(buildFieldVarint(6, 900'u64))

    var walletSub = buildFieldVarint(1, 14563'u64)

    var pointsSub: seq[byte] = @[]
    pointsSub.add(buildFieldVarint(1, 15'u64))
    pointsSub.add(buildFieldVarint(2, 3'u64))

    var fatigueSub: seq[byte] = @[]
    fatigueSub.add(buildFieldVarint(1, 425'u64))
    fatigueSub.add(buildFieldVarint(4, 1800000'u64))
    let kpmBits = cast[uint64](12.5'f64)
    fatigueSub.add(buildFieldFixed64(5, kpmBits))

    var full: seq[byte] = @[]
    full.add(buildFieldBytes(2, idSub))
    full.add(buildFieldBytes(3, progSub))
    full.add(buildFieldBytes(4, walletSub))
    full.add(buildFieldBytes(5, pointsSub))
    full.add(buildFieldBytes(20, fatigueSub))

    let st = decodeCharacterState(full)
    check st.name == "kbel"
    check st.vocation == "assassino"
    check st.progress.hasProgress
    check st.progress.level == 16
    check st.progress.exp == 1250'u64
    check st.progress.xpToNext == 5000'u64
    check st.progress.promoLocked
    check st.progress.levelCap == 20'u32
    check st.progress.bankedXp == 900'u64
    check st.hasGold and st.gold == 14563
    check st.hasStatPoints and st.statPoints == 15'u32
    check st.hasTalentPoints and st.talentPoints == 3'u32
    check st.fatigue.hasFatigue
    check st.fatigue.fatigueMilli == 425'u32
    check st.fatigue.farmAvailableMs == 1800000'u64
    check abs(st.fatigue.onlineKpm - 12.5) < 0.001

  test "decodeCharacterPatch extracts Tag 3 wallet, Tag 4 points and Tag 18 fatigue":
    var progSub: seq[byte] = @[]
    progSub.add(buildFieldVarint(1, 17'u64))
    progSub.add(buildFieldVarint(2, 300'u64))
    progSub.add(buildFieldVarint(3, 6000'u64))

    var patch: seq[byte] = @[]
    patch.add(buildFieldBytes(2, progSub))
    patch.add(buildFieldBytes(3, buildFieldVarint(1, 16200'u64)))
    patch.add(buildFieldBytes(4, buildFieldVarint(1, 5'u64)))
    patch.add(buildFieldBytes(18, buildFieldVarint(1, 850'u64)))

    let pt = decodeCharacterPatch(patch)
    check pt.progress.level == 17
    check pt.hasGold and pt.gold == 16200
    check pt.hasStatPoints and pt.statPoints == 5'u32
    check not pt.hasTalentPoints
    check pt.fatigue.hasFatigue and pt.fatigue.fatigueMilli == 850'u32

  test "decodeCharacterPatch with only talent points omits statPoints update":
    var patch: seq[byte] = @[]
    patch.add(buildFieldBytes(4, buildFieldVarint(2, 4'u64)))
    let pt = decodeCharacterPatch(patch)
    check not pt.hasStatPoints
    check pt.hasTalentPoints and pt.talentPoints == 4'u32

  test "computeStatAllocation splits assassin points 60% AGI / 40% PER":
    let allocs = computeStatAllocation("assassino", 10'u32)
    check allocs.len == 2
    check allocs[0] == (2'u32, 6'u32)
    check allocs[1] == (7'u32, 4'u32)
    check computeStatAllocation("assassino", 0'u32).len == 0

  test "fatigue rest hysteresis triggers and resumes cleanly":
    check shouldRestForFatigue(800'u32, 500_000'u64)
    check shouldRestForFatigue(100'u32, 60_000'u64)
    check not shouldRestForFatigue(200'u32, 500_000'u64)
    check not canResumeFromRest(250'u32, 700_000'u64, 120.0)
    check canResumeFromRest(250'u32, 700_000'u64, 305.0)
    check not canResumeFromRest(400'u32, 700_000'u64, 400.0)

  test "catalog chooses appropriate hunt tier for level 16 and safe fallback on death":
    let best = getBestHuntForLevel(16)
    check best.gateId == "blue-gate"
    check best.tierMin == 16
    let safe = getSafeHuntForLevel(16, 1)
    check safe.gateId == "blue-gate"
    check safe.tierMin == 11

  test "buildSetAutomation omits removed field 10 and includes auto_repair/auto_revive":
    let pkt = buildSetAutomation(1'u64, 16'u32)
    var off = 0
    discard consumeTag(pkt, off)
    discard consumeVarint(pkt, off)
    let (okTop, tagTop, _) = consumeTag(pkt, off)
    check okTop and tagTop == 98'u32
    let (_, reqPayload) = consumeBytes(pkt, off)
    var pOff = 0
    let (okSub, tagSub, _) = consumeTag(reqPayload, pOff)
    check okSub and tagSub == 1'u32
    let (_, autoMsg) = consumeBytes(reqPayload, pOff)
    var aOff = 0
    var hasField10 = false
    var hasField21 = false
    var hasField26 = false
    while aOff < autoMsg.len:
      let (tOk, num, wt) = consumeTag(autoMsg, aOff)
      check tOk
      if num == 10'u32: hasField10 = true
      if num == 21'u32: hasField21 = true
      if num == 26'u32: hasField26 = true
      check skipField(autoMsg, aOff, wt)
    check not hasField10
    check hasField21 and hasField26

  test "buildShadowExpedition avoids WireVarint on WireBytes field 2":
    let pkt = buildShadowExpedition(5'u64, true, true)
    var off = 0
    discard consumeTag(pkt, off)
    discard consumeVarint(pkt, off)
    let (okTop, tagTop, _) = consumeTag(pkt, off)
    check okTop and tagTop == 133'u32
    let (_, reqPayload) = consumeBytes(pkt, off)
    var pOff = 0
    let (okSub, tagSub, wtSub) = consumeTag(reqPayload, pOff)
    check okSub and tagSub == 6'u32 and wtSub == WireVarint
