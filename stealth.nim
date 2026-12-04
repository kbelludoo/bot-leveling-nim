import std/[asyncdispatch, bitops, random, strutils, sysrand]

randomize()

func sha1Digest*(data: string): array[20, byte] =
  ## Pure RFC-3174 SHA-1 digest with zero external or deprecated imports.
  var h0 = 0x67452301'u32
  var h1 = 0xEFCDAB89'u32
  var h2 = 0x98BADCFE'u32
  var h3 = 0x10325476'u32
  var h4 = 0xC3D2E1F0'u32

  let bitLen = uint64(data.len) * 8'u64
  var msg = newSeqOfCap[byte](data.len + 72)
  for c in data: msg.add(byte(ord(c)))
  msg.add(0x80'u8)
  while (msg.len mod 64) != 56:
    msg.add(0x00'u8)
  for i in countdown(7, 0):
    msg.add(byte((bitLen shr (i * 8)) and 0xFF'u64))

  var w: array[80, uint32]
  var chunkStart = 0
  while chunkStart < msg.len:
    for i in 0 .. 15:
      let j = chunkStart + i * 4
      w[i] = (msg[j].uint32 shl 24) or (msg[j + 1].uint32 shl 16) or
             (msg[j + 2].uint32 shl 8) or msg[j + 3].uint32
    for i in 16 .. 79:
      w[i] = rotateLeftBits(w[i - 3] xor w[i - 8] xor w[i - 14] xor w[i - 16], 1)

    var a = h0; var b = h1; var c = h2; var d = h3; var e = h4
    for i in 0 .. 79:
      var f, k: uint32
      if i < 20:
        f = (b and c) or ((not b) and d); k = 0x5A827999'u32
      elif i < 40:
        f = b xor c xor d; k = 0x6ED9EBA1'u32
      elif i < 60:
        f = (b and c) or (b and d) or (c and d); k = 0x8F1BBCDC'u32
      else:
        f = b xor c xor d; k = 0xCA62C1D6'u32
      let temp = rotateLeftBits(a, 5) + f + e + k + w[i]
      e = d; d = c; c = rotateLeftBits(b, 30); b = a; a = temp

    h0 += a; h1 += b; h2 += c; h3 += d; h4 += e
    chunkStart += 64

  let words = [h0, h1, h2, h3, h4]
  for idx, hv in words:
    result[idx * 4] = byte((hv shr 24) and 0xFF'u32)
    result[idx * 4 + 1] = byte((hv shr 16) and 0xFF'u32)
    result[idx * 4 + 2] = byte((hv shr 8) and 0xFF'u32)
    result[idx * 4 + 3] = byte(hv and 0xFF'u32)

func toHexStr(s: openArray[byte]): string =
  result = ""
  for b in s:
    result.add(toHex(int(b), 2).toLowerAscii)

proc newUUID4*(): string =
  ## Generates a random RFC-4122 v4 UUID for persistent client device fingerprinting.
  var bytes: array[16, byte]
  if not urandom(bytes):
    for i in 0 .. 15:
      bytes[i] = byte(rand(255))
  bytes[6] = (bytes[6] and 0x0F) or 0x40
  bytes[8] = (bytes[8] and 0x3F) or 0x80
  result = toHexStr(bytes[0..3]) & "-" &
           toHexStr(bytes[4..5]) & "-" &
           toHexStr(bytes[6..7]) & "-" &
           toHexStr(bytes[8..9]) & "-" &
           toHexStr(bytes[10..15])

proc applyJitter*(baseMs: int, pct: float = 0.20): int =
  let delta = (baseMs.float * pct).int
  if delta <= 0: return baseMs
  let offset = rand(-delta .. delta)
  result = max(50, baseMs + offset)

proc pacingDelay*(minMs: int = 300, maxMs: int = 600): Future[void] {.async.} =
  let delayMs = rand(minMs .. maxMs)
  await sleepAsync(delayMs)
