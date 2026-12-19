import Std.Async
import Std.Async.TCP

/-! # Leanbook.Live：即時 canvas 模式（WebSocket）

錄影模式（幀錄製重播）之外，live 模式在 kernel 行程內啟動最小
WebSocket 伺服器，輸出 HTML 區塊內嵌 canvas 連上來，伺服器即時推幀、
瀏覽器按鈕控制回傳。WebSocket 握手/訊框實作改寫自 leanai
`web/framework/Web/WebSocket.lean` 與 `util/crypto`（SHA1/Base64），
只用 toolchain 內建 `Std.Async.TCP`，零外部依賴。

用法（notebook cell）：
```
import Leanbook.Live
#eval Leanbook.Live.serveCanvas 18765 "CartPole" drawJs nextFrame onCmd
```
`nextFrame` 回傳下一幀 JSON 字串，none 表示結束；`onCmd` 收到瀏覽器
送來的控制字串（如 "pause"、"restart"、"stop"）。 -/

namespace Leanbook.Live

open Std.Async
open Std.Net

/-! ## SHA1 + Base64（握手用，改寫自 leanai util/crypto） -/

private def rotl32 (x n : UInt32) : UInt32 := (x <<< n) ||| (x >>> (32 - n))

private def sha1 (msg : ByteArray) : ByteArray := Id.run do
  let ml : UInt64 := msg.size.toUInt64 * 8
  let mut data := msg.push 0x80
  let zeros := (56 + 64 - (msg.size + 1) % 64) % 64
  for _ in [0:zeros] do
    data := data.push 0
  for i in [0:8] do
    data := data.push (ml >>> (56 - 8 * i.toUInt64)).toUInt8
  let mut h : Array UInt32 := #[0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
  for bi in [0:data.size / 64] do
    let base := bi * 64
    let mut w : Array UInt32 := (Array.range 80).map fun _ => 0
    for i in [0:16] do
      let j := base + 4 * i
      w := w.set! i ((data[j]!.toUInt32 <<< 24) ||| (data[j + 1]!.toUInt32 <<< 16)
        ||| (data[j + 2]!.toUInt32 <<< 8) ||| data[j + 3]!.toUInt32)
    for i in [16:80] do
      w := w.set! i (rotl32 (w[i - 3]! ^^^ w[i - 8]! ^^^ w[i - 14]! ^^^ w[i - 16]!) 1)
    let mut a := h[0]!
    let mut b := h[1]!
    let mut c := h[2]!
    let mut d := h[3]!
    let mut e := h[4]!
    for i in [0:80] do
      let f : UInt32 :=
        if i < 20 then (b &&& c) ||| ((~~~b) &&& d)
        else if i < 40 then b ^^^ c ^^^ d
        else if i < 60 then (b &&& c) ||| (b &&& d) ||| (c &&& d)
        else b ^^^ c ^^^ d
      let k : UInt32 :=
        if i < 20 then 0x5A827999
        else if i < 40 then 0x6ED9EBA1
        else if i < 60 then 0x8F1BBCDC
        else 0xCA62C1D6
      let t := rotl32 a 5 + f + e + k + w[i]!
      e := d
      d := c
      c := rotl32 b 30
      b := a
      a := t
    h := h.set! 0 (h[0]! + a)
    h := h.set! 1 (h[1]! + b)
    h := h.set! 2 (h[2]! + c)
    h := h.set! 3 (h[3]! + d)
    h := h.set! 4 (h[4]! + e)
  let mut out := ByteArray.empty
  for x in h do
    out := out.push (x >>> 24).toUInt8
    out := out.push (x >>> 16).toUInt8
    out := out.push (x >>> 8).toUInt8
    out := out.push x.toUInt8
  return out

private def b64Alphabet : Array Char :=
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".toList.toArray

private def base64Encode (bs : ByteArray) : String := Id.run do
  let mut out : Array Char := #[]
  let full := bs.size / 3
  for k in [0:full] do
    let b0 := bs[3 * k]!
    let b1 := bs[3 * k + 1]!
    let b2 := bs[3 * k + 2]!
    out := out.push b64Alphabet[(b0 >>> 2).toNat]!
    out := out.push b64Alphabet[((b0 &&& 3) <<< 4 ||| (b1 >>> 4)).toNat]!
    out := out.push b64Alphabet[((b1 &&& 15) <<< 2 ||| (b2 >>> 6)).toNat]!
    out := out.push b64Alphabet[(b2 &&& 63).toNat]!
  let rem := bs.size % 3
  if rem == 1 then
    let b0 := bs[3 * full]!
    out := out.push b64Alphabet[(b0 >>> 2).toNat]!
    out := out.push b64Alphabet[((b0 &&& 3) <<< 4).toNat]!
    out := out.push '='
    out := out.push '='
  else if rem == 2 then
    let b0 := bs[3 * full]!
    let b1 := bs[3 * full + 1]!
    out := out.push b64Alphabet[(b0 >>> 2).toNat]!
    out := out.push b64Alphabet[((b0 &&& 3) <<< 4 ||| (b1 >>> 4)).toNat]!
    out := out.push b64Alphabet[((b1 &&& 15) <<< 2).toNat]!
    out := out.push '='
  return String.ofList out.toList

private def acceptKey (key : String) : String :=
  base64Encode (sha1 (key ++ "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toUTF8)

/-! ## WebSocket 連線（單一客戶端） -/

/-- 一條已握手的 WebSocket 連線，含讀取緩衝。 -/
structure Conn where
  sock : TCP.Socket.Client
  buf : IO.Ref ByteArray

private def Conn.readExact (c : Conn) (n : Nat) : IO (Option ByteArray) := do
  let mut buf ← c.buf.get
  while buf.size < n do
    match ← (c.sock.recv? 16384).block with
    | none =>
      c.buf.set buf
      return none
    | some chunk =>
      if chunk.isEmpty then
        c.buf.set buf
        return none
      buf := buf ++ chunk
  c.buf.set (buf.extract n buf.size)
  return some (buf.extract 0 n)

private def Conn.readUntil (c : Conn) (marker : String) : IO (Option String) := do
  let mut buf ← c.buf.get
  repeat
    if (match String.fromUTF8? buf with | some s => ((s.splitOn marker).length < 2) == false | none => false) then
      break
    match ← (c.sock.recv? 16384).block with
    | none => return none
    | some chunk =>
      if chunk.isEmpty then return none
      buf := buf ++ chunk
      if buf.size > 65536 then return none
  match String.fromUTF8? buf with
  | none => return none
  | some s =>
    match s.splitOn marker with
    | head :: rest =>
      c.buf.set (marker.intercalate rest).toUTF8
      return some head
    | [] => return none

private def Conn.sendRaw (c : Conn) (bs : ByteArray) : IO Unit :=
  (c.sock.sendAll #[bs]).block

/-- 送一個文字訊框（伺服器端不遮罩）。 -/
def Conn.sendText (c : Conn) (s : String) : IO Unit := do
  let payload := s.toUTF8
  let mut hdr := ByteArray.mk #[0x81]
  if payload.size < 126 then
    hdr := hdr.push payload.size.toUInt8
  else if payload.size < 65536 then
    hdr := hdr.push 126
    hdr := hdr.push (payload.size >>> 8).toUInt8
    hdr := hdr.push payload.size.toUInt8
  else
    hdr := hdr.push 127
    for i in [0:8] do
      hdr := hdr.push (payload.size.toUInt64 >>> (56 - 8 * i.toUInt64)).toUInt8
  c.sendRaw (hdr ++ payload)

/-- 收一則文字訊息（處理遮罩、ping/pong、close）；關閉回傳 none。 -/
partial def Conn.recvText (c : Conn) : IO (Option String) := do
  let some hdr ← c.readExact 2 | return none
  let opcode := hdr[0]! &&& 0x0F
  let masked := (hdr[1]! &&& 0x80) != 0
  let len7 := (hdr[1]! &&& 0x7F).toNat
  let len ← do
    if len7 == 126 then
      let some e ← c.readExact 2 | return none
      pure (e[0]!.toNat * 256 + e[1]!.toNat)
    else if len7 == 127 then
      let some e ← c.readExact 8 | return none
      pure (e.toList.foldl (fun acc x => acc * 256 + x.toNat) 0)
    else
      pure len7
  if len > 16 * 1024 * 1024 then return none
  let key ← if masked then c.readExact 4 else pure (some ByteArray.empty)
  let some key := key | return none
  let some payload0 ← c.readExact len | return none
  let payload :=
    if masked then Id.run do
      let mut out := ByteArray.empty
      for i in [0:payload0.size] do
        out := out.push (payload0[i]! ^^^ key[i % 4]!)
      return out
    else payload0
  match opcode with
  | 0x8 => return none
  | 0x9 =>
    -- ping → pong
    let mut pong := ByteArray.mk #[0x8A, payload.size.toUInt8]
    pong := pong ++ payload
    c.sendRaw pong
    c.recvText
  | 0x1 => return String.fromUTF8? payload
  | _ => c.recvText

/-- 在 port 上等一個 WebSocket 客戶端連入並完成握手。 -/
def acceptWs (port : Nat) : IO Conn := do
  let server ← TCP.Socket.Server.mk
  server.bind (.v4 ⟨.ofParts 127 0 0 1, port.toUInt16⟩)
  server.listen 4
  let client ← (server.accept).block
  let conn : Conn := { sock := client, buf := ← IO.mkRef ByteArray.empty }
  let some head ← conn.readUntil "\r\n\r\n"
    | throw (IO.userError "handshake eof")
  let key := (head.splitOn "\r\n").foldl (init := "") fun acc line =>
    match line.splitOn ":" with
    | name :: rest =>
      if name.trimAscii.toString.toLower == "sec-websocket-key" then
        (":".intercalate rest).trimAscii.toString
      else acc
    | [] => acc
  if key.isEmpty then throw (IO.userError "missing Sec-WebSocket-Key")
  conn.sendRaw ("HTTP/1.1 101 Switching Protocols\r\n" ++
    "upgrade: websocket\r\nconnection: Upgrade\r\n" ++
    s!"sec-websocket-accept: {acceptKey key}\r\n\r\n").toUTF8
  return conn

/-! ## canvas 服務 -/

/-- 產生內嵌 canvas 的 HTML 區塊（leanbook-html 標記），連到 ws://127.0.0.1:port。
    `drawJs` 需定義 `onFrame(f)`，f 為伺服器推來的 JSON 幀；
    按鈕以 `ctl('pause')` 等送控制字串。 -/
def canvasHtml (port : Nat) (title drawJs : String) : IO String := do
  let uid ← IO.monoMsNow
  return "<!--leanbook-html:start-->\n" ++
    "<div style=\"background:#0f141a;border-radius:10px;padding:12px;text-align:center;max-width:520px\">" ++
    s!"<div style=\"color:#e8e8e8;font-weight:600\">{title}（live）</div>" ++
    s!"<canvas id=\"live-canvas-{uid}\" width=\"480\" height=\"240\" style=\"background:#10151f;border-radius:8px;max-width:100%\"></canvas>" ++
    s!"<div id=\"live-stat-{uid}\" style=\"color:#9fe8b0;font-size:.95em;min-height:1.5em\">連線中…</div>" ++
    s!"<button type=\"button\" onclick=\"liveCtl{uid}('pause')\">暫停/繼續</button> " ++
    s!"<button type=\"button\" onclick=\"liveCtl{uid}('restart')\">重開</button> " ++
    s!"<button type=\"button\" onclick=\"liveCtl{uid}('stop')\">停止</button>" ++
    "<script>(function(){" ++
    s!"const cvs=document.getElementById('live-canvas-{uid}');" ++
    s!"const stat=document.getElementById('live-stat-{uid}');" ++
    drawJs ++
    s!"const ws=new WebSocket('ws://127.0.0.1:{port}/');" ++
    "ws.onmessage=e=>{try{onFrame(JSON.parse(e.data));}catch(err){}};" ++
    "ws.onclose=()=>{stat.textContent='連線結束';};" ++
    s!"window.liveCtl{uid}=cmd=>\{" ++
    "if(ws.readyState===1)ws.send(cmd);};" ++
    "})();</script></div>\n<!--leanbook-html:end-->"

partial def serveCanvasLoop (port : Nat)
    (nextFrame : IO (Option String)) (onCmd : String → IO Unit)
    (delayMs : Nat) : IO Unit := do
  let conn ← acceptWs port
  let stopped ← IO.mkRef false
  let _recvTask ← IO.asTask do
    let mut go := true
    while go do
      match ← conn.recvText with
      | none =>
        stopped.set true
        go := false
      | some cmd =>
        if cmd == "stop" then
          stopped.set true
          go := false
        else
          onCmd cmd
  let mut go := true
  while go do
    if ← stopped.get then
      go := false
    else
      match ← nextFrame with
      | none => go := false
      | some frame =>
        try
          conn.sendText frame
        catch _ =>
          go := false
        IO.sleep delayMs.toUInt32
  try
    conn.sendRaw (ByteArray.mk #[0x88, 0x00])
  catch _ =>
    pure ()
  IO.println "live canvas 結束"

/-- live 模式主迴圈：先印出 canvas HTML 區塊，再等瀏覽器連入，
    之後每 `delayMs` 推一幀（nextFrame），同時接收控制字串（onCmd）。
    nextFrame 回傳 none、收到 "stop" 或瀏覽器斷線時結束。 -/
partial def serveCanvasStart (port : Nat) (title drawJs : String)
    (nextFrame : IO (Option String)) (onCmd : String → IO Unit)
    (delayMs : Nat := 40) : IO Unit := do
  IO.println (← canvasHtml port title drawJs)
  IO.println s!"live canvas: ws://127.0.0.1:{port}/ 等待瀏覽器連線…"
  -- 背景 task 常駐推幀，cell 立即返回，輸出區 canvas 才會顯示並連上來
  let _task ← IO.asTask (prio := .dedicated) do
    serveCanvasLoop port nextFrame onCmd delayMs
  pure ()

def serveCanvas (port : Nat) (title drawJs : String)
    (nextFrame : IO (Option String)) (onCmd : String → IO Unit)
    (delayMs : Nat := 40) : IO Unit :=
  serveCanvasStart port title drawJs nextFrame onCmd delayMs

end Leanbook.Live
