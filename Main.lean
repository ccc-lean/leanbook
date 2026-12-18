import Lean
import Leanbook

/-! # leanbook 入口（單一執行檔）

一般模式：`leanbook [--port 8765] [--root 專案目錄] [--file book.ipynb|目錄]`
開啟 notebook 伺服器（http://127.0.0.1:8765/）。`--file` 給目錄時為
瀏覽模式（點選 .ipynb 載入）；省略則用內建範例。`--root` 是 cell 執行
的工作目錄（Lake 專案根，cell 可 import 該專案的 lib），預設目前目錄。

`--kernel` 模式（內部使用）：常駐 kernel 子行程，由伺服器以
`leanbook --kernel --imports Init,...` 啟動。stdin/stdout 行協定
（每行一個 JSON，回覆加 `%%LEANBOOK_KERNEL%% ` 前綴，讓使用者
`#eval IO.println` 的原始 stdout 能與協定訊息區分）：

- 請求 `{"op":"exec","id":N,"source":"..."}`：在同一 `Frontend.State`
  （environment + scopes）上增量 elaboration，狀態跨 cell 保留
  （def / namespace / open / set_option）。source 中的 `import` 行換成
  空行（行號不變），因為 import 已在啟動時以 `--imports` 載入；
  cell 新增 import 時 client 會以擴充 import 集重啟並重播。
- 回覆 `{"op":"result","id":N,"ok":bool,"messages":[...]}`，messages
  為 `{severity,line,column,data}`，line 為 cell 內相對行號（1-based）。
- `{"op":"ping"}` → `{"op":"pong"}`；`{"op":"shutdown"}` 結束。
- 啟動完成先送 `{"op":"ready","imports":[...]}`。

錯誤 cell 不污染 environment：elaboration 錯誤以 message 回報；
若 elaboration 拋出例外，保留執行前的 state 並回報錯誤。 -/

open Lean Leanbook

/-! ## kernel 模式 -/

private def protoPrefix : String := "%%LEANBOOK_KERNEL%% "

private def sendJson (j : Json) : IO Unit := do
  IO.println (protoPrefix ++ j.compress)
  (← IO.getStdout).flush

private def severityStr : MessageSeverity → String
  | .information => "information"
  | .warning => "warning"
  | .error => "error"

/-- import 行換成空行（保持行號）。 -/
private def stripImports (src : String) : String :=
  "\n".intercalate ((src.splitOn "\n").map fun line =>
    if (line.trimAscii).startsWith "import " then "" else line)

private unsafe def kernelMain (args : List String) : IO UInt32 := do
  let importsArg := match args with
    | "--imports" :: v :: _ => v
    | _ => "Init"
  let importNames := (importsArg.splitOn ",").filter (!·.isEmpty)
  enableInitializersExecution
  -- findSysroot 需要 PATH 上有 lean；找不到時從 LEAN_PATH 推 sysroot
  -- （client 以 lake env 取得 LEAN_PATH 傳入）。
  let sysroot ← try
      findSysroot
    catch _ => do
      let leanPath := (← IO.getEnv "LEAN_PATH").getD ""
      let first := (leanPath.splitOn ":").head?.getD ""
      pure ⟨if first.endsWith "/lib/lean" then (first.dropEnd 9).toString
            else first⟩
  initSearchPath sysroot
  let imports := importNames.toArray.map fun n =>
    ({ module := n.toName } : Import)
  let env ← importModules imports {} (loadExts := true)
  let stateRef ← IO.mkRef ({
    commandState := Elab.Command.mkState env
    parserState := {}
    cmdPos := 0 } : Elab.Frontend.State)
  sendJson (Json.mkObj [
    ("op", Json.str "ready"),
    ("imports", Json.arr (importNames.toArray.map Json.str))])
  let stdin ← IO.getStdin
  repeat
    let line ← stdin.getLine
    if line.isEmpty then break  -- EOF：client 已結束
    let line := line.trimAscii.toString
    if line.isEmpty then continue
    match Json.parse line with
    | .error e =>
      sendJson (Json.mkObj [("op", Json.str "error"),
        ("data", Json.str s!"協定 JSON 解析失敗：{e}")])
    | .ok j =>
      let op := match (j.getObjVal? "op").toOption with
        | some (.str s) => s | _ => ""
      match op with
      | "ping" => sendJson (Json.mkObj [("op", Json.str "pong")])
      | "shutdown" => break
      | "exec" =>
        let id := ((j.getObjVal? "id").toOption.bind (·.getNat?.toOption)).getD 0
        let source := match (j.getObjVal? "source").toOption with
          | some (.str s) => s | _ => ""
        let st ← stateRef.get
        try
          let ictx := Parser.mkInputContext (stripImports source) "<cell>"
          let st' ← Elab.IO.processCommands ictx {}
            { st.commandState with messages := {} }
          stateRef.set st'
          let mut msgs : Array Json := #[]
          let mut ok := true
          for m in st'.commandState.messages.toList do
            if m.severity == .error then ok := false
            msgs := msgs.push (Json.mkObj [
              ("severity", Json.str (severityStr m.severity)),
              ("line", toJson m.pos.line),
              ("column", toJson m.pos.column),
              ("data", Json.str (← m.data.toString))])
          sendJson (Json.mkObj [
            ("op", Json.str "result"), ("id", toJson id),
            ("ok", Json.bool ok), ("messages", Json.arr msgs)])
        catch e =>
          -- 保留執行前 state，environment 不被半成品污染。
          sendJson (Json.mkObj [
            ("op", Json.str "result"), ("id", toJson id),
            ("ok", Json.bool false),
            ("messages", Json.arr #[Json.mkObj [
              ("severity", Json.str "error"), ("line", toJson 1),
              ("column", toJson 0),
              ("data", Json.str s!"kernel 例外（state 已保留）：{e}")]])])
      | _ =>
        sendJson (Json.mkObj [("op", Json.str "error"),
          ("data", Json.str s!"未知 op：{op}")])
  return 0

/-! ## 一般模式（伺服器） -/

private def usage : String :=
  "leanbook — ipynb 式 Lean 執行環境（Markdown/TeX/Mermaid + Lean cell）\n" ++
  "用法：leanbook [--port 8765] [--root 專案目錄] [--file book.ipynb|目錄]\n" ++
  "  --port N     監聽 port（只綁 127.0.0.1，預設 8765）\n" ++
  "  --root DIR   cell 執行的工作目錄（Lake 專案根，預設目前目錄）\n" ++
  "  --file PATH  開啟的 .ipynb 檔或目錄（目錄 = 瀏覽模式；省略用內建範例）\n" ++
  "  --help       顯示說明"

private structure CliOptions where
  port : Nat := 8765
  root : String := "."
  file : Option String := none

private def parseArgs : List String → CliOptions → Except String CliOptions
  | [], o => .ok o
  | "--port" :: v :: rest, o =>
    match v.toNat? with
    | some n => parseArgs rest { o with port := n }
    | none => .error s!"--port 需要數字，收到：{v}"
  | "--root" :: v :: rest, o => parseArgs rest { o with root := v }
  | "--file" :: v :: rest, o => parseArgs rest { o with file := some v }
  | "--help" :: _, _ => .error ""
  | arg :: _, _ => .error s!"未知參數：{arg}"

unsafe def main (args : List String) : IO UInt32 := do
  if args.head? == some "--kernel" then
    kernelMain args.tail
  else
    match parseArgs args ({} : CliOptions) with
    | .error "" =>
      IO.println usage
      return 0
    | .error e =>
      IO.eprintln e
      IO.eprintln usage
      return 2
    | .ok opts =>
      IO.eprintln s!"\x1b[2mroot：{opts.root}\x1b[0m"
      match opts.file with
      | some file =>
        let isDir : Bool ← try
            pure ((← (⟨file⟩ : System.FilePath).metadata).type ==
              IO.FS.FileType.dir)
          catch _ => pure false
        if isDir then
          let base := (System.FilePath.normalize ⟨file⟩).toString
          IO.eprintln s!"\x1b[2m瀏覽目錄：{base}（點選 .ipynb 開啟）\x1b[0m"
          serveLeanbook opts.port opts.root (browse := some base)
        else
          try
            let content ← IO.FS.readFile file
            match importIpynb content with
            | .ok doc => serveLeanbook opts.port opts.root doc file
            | .error e =>
              IO.eprintln s!"解析 {file} 失敗：{e}，改用內建範例"
              serveLeanbook opts.port opts.root ColabDoc.demo file
          catch e =>
            IO.eprintln s!"讀取 {file} 失敗：{e}，改用內建範例"
            serveLeanbook opts.port opts.root ColabDoc.demo file
      | none => serveLeanbook opts.port opts.root
      return 0
