import std/[asyncdispatch, base64, httpclient, httpcore, random, strutils, uri]
import ws, stealth

const
  chromeUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"
  secChUa = "\"Chromium\";v=\"128\", \"Not;A=Brand\";v=\"24\", \"Google Chrome\";v=\"128\""
  wsGuid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

type
  LevelingSocketClient* = ref object
    ws*: WebSocket
    isConnected*: bool
    url*: string
    localIp*: string
    origin*: string

func computeWebSocketAccept*(secKey: string): string =
  ## Computes RFC-6455 Sec-WebSocket-Accept header value for handshake validation.
  base64.encode(sha1Digest(secKey & wsGuid))

func buildWebSocketUrl*(deviceUuid: string, origin: string = ""): string =
  ## Builds the stealth WebSocket URL using ?d=<uuid> device hint.
  if origin.len == 0:
    return "wss://game.levelingidle2d.com.br:8443/ws?d=" & deviceUuid
  let scheme = if origin.startsWith("https"): "wss" else: "ws"
  let host = origin.replace("https://", "").replace("http://", "").strip(chars = {'/'})
  result = scheme & "://" & host & "/ws?d=" & deviceUuid

proc newLevelingSocketClient*(url: string, localIp: string = "", origin: string = ""): LevelingSocketClient =
  new(result)
  result.url = url
  result.localIp = localIp
  result.origin = if origin.len > 0: origin else: "https://levelingidle2d.com.br"
  result.isConnected = false

proc connectWebSocketStealth*(url: string, localIp: string = "", origin: string = ""): Future[WebSocket] {.async.} =
  var ws = WebSocket()
  ws.masked = true

  var uri = parseUri(url)
  case uri.scheme
  of "wss": uri.scheme = "https"
  of "ws": uri.scheme = "http"
  else:
    raise newException(WebSocketError, "Scheme " & uri.scheme & " not supported")

  if localIp.len > 0:
    echo "[Leveling WS Stealth] Aviso: localIp configurado (", localIp, "), usando interface de saída padrão."

  var secStr = newString(16)
  for i in 0 ..< secStr.len:
    secStr[i] = char rand(255)
  let secKey = base64.encode(secStr)

  let client = newAsyncHttpClient()
  client.headers = newHttpHeaders({
    "Connection": "Upgrade",
    "Upgrade": "websocket",
    "Sec-WebSocket-Version": "13",
    "Sec-WebSocket-Key": secKey,
    "User-Agent": chromeUserAgent,
    "Origin": if origin.len > 0: origin else: "https://levelingidle2d.com.br",
    "Pragma": "no-cache",
    "Cache-Control": "no-cache",
    "sec-ch-ua": secChUa,
    "sec-ch-ua-mobile": "?0",
    "sec-ch-ua-platform": "\"Windows\"",
    "Accept-Encoding": "gzip, deflate, br, zstd",
    "Accept-Language": "pt-BR,pt;q=0.9,en-US;q=0.8,en;q=0.7"
  })

  try:
    let res = await client.get($uri)
    if res.code != Http101:
      raise newException(WebSocketFailedUpgradeError, "Status HTTP inesperado no upgrade: " & $res.code)
    let hasUpgrade = res.headers.getOrDefault("Upgrade")
    if hasUpgrade.toLowerAscii() != "websocket":
      raise newException(WebSocketFailedUpgradeError, "Falha no upgrade para WebSocket")
    let acceptHdr = res.headers.getOrDefault("Sec-WebSocket-Accept").strip()
    if acceptHdr != computeWebSocketAccept(secKey):
      raise newException(WebSocketHandshakeError, "Sec-WebSocket-Accept inválido ou ausente no handshake")
    ws.tcpSocket = client.getSocket()
    ws.readyState = Open
    return ws
  except CatchableError as e:
    client.close()
    raise e

proc connect*(self: LevelingSocketClient): Future[bool] {.async.} =
  if self.ws != nil and self.ws.readyState == Open:
    try:
      self.ws.hangup()
    except CatchableError:
      discard
  try:
    self.ws = await connectWebSocketStealth(self.url, self.localIp, self.origin)
    self.isConnected = true
    result = true
  except CatchableError as e:
    echo "[Leveling WS Stealth] Erro de conexão WebSocket: ", e.msg
    self.isConnected = false
    result = false

proc sendBinary*(self: LevelingSocketClient, data: seq[byte]): Future[bool] {.async.} =
  if self.ws == nil or not self.isConnected: return false
  var s = newStringOfCap(data.len)
  for b in data: s.add(chr(b))
  try:
    await self.ws.send(s, opcode = Opcode.Binary)
    result = true
  except CatchableError as e:
    echo "[Leveling WS] Erro ao enviar pacote binário: ", e.msg
    self.isConnected = false
    result = false

proc readBinaryMessage*(self: LevelingSocketClient): Future[seq[byte]] {.async.} =
  ## Reads WebSocket frames until a non-empty Binary message arrives.
  ## Responds to Ping frames with Pong and ignores Pong/Text/Cont control frames.
  if self.ws == nil or not self.isConnected: return @[]
  try:
    while self.ws.readyState == Open:
      let (opcode, data) = await self.ws.receivePacket()
      case opcode
      of Opcode.Binary:
        if data.len > 0:
          return @(data.toOpenArrayByte(0, data.high))
      of Opcode.Ping:
        await self.ws.send(data, Opcode.Pong)
      of Opcode.Pong, Opcode.Cont, Opcode.Text:
        discard
      of Opcode.Close:
        self.ws.readyState = Closed
        self.isConnected = false
        return @[]
  except CatchableError as e:
    echo "[Leveling WS] Conexão encerrada na leitura: ", e.msg
  self.isConnected = false
  result = @[]
