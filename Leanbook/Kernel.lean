import Lean.Data.Json

/-! # Leanbook.Kernel：常駐 kernel 的 client / session 管理

kernel 本體是 leanbook 自身的 `--kernel` 模式
（`Main.lean`，自寫 REPL：同一
`Frontend.State` 增量 elaboration，狀態跨 cell 保留）。
本模組負責進程生命週期：

- **啟動**：直接 spawn leanbook 自身（`--kernel` 模式）並注入
  `LEAN_PATH`（`lake env printenv` 取得，cell 才能 import 專案
  的 lib）。直接 spawn 是為了 interrupt/timeout 的 kill 能殺掉
  kernel 本體。
- **import 集在啟動時決定**（Lean environment 無法中途加 import）：
  cell 出現新 import 時，以擴充後的 import 集重啟 kernel 並
  **重播**已執行過的 cell 原始碼重建狀態（重播的錯誤忽略；
  有副作用的 `#eval` 會再跑一次，這點與 prefix-rerun 相同）。
- **interrupt / timeout**：殺掉 kernel 進程；下一次執行自動重啟
  並重播 history，狀態盡力恢復。
- **restart**：殺掉並以目前 import 集重啟，history 清空（狀態清空）。
- kernel 啟動失敗（binary 缺失且建置失敗等）回傳錯誤，由
  `Leanbook.Server` 退回舊的 prefix-rerun 執行模式。

協定：stdin/stdout 每行一個 JSON；kernel 回覆加
`%%LEANBOOK_KERNEL%% ` 前綴，非前綴行視為使用者程式的原始 stdout。 -/
namespace Leanbook

open Lean

/-- 一次 kernel 執行的結果（已分好輸出/錯誤文字）。 -/
structure KernelResult where
  ok : Bool
  outText : String := ""
  errText : String := ""
  timedOut : Bool := false
  died : Bool := false
deriving Inhabited

private structure KernelProc where
  child : IO.Process.Child ⟨.piped, .piped, .piped⟩
  lines : IO.Ref (Array String)
  eof : IO.Ref Bool
  nextId : IO.Ref Nat

/-- 一個 notebook 的 kernel session（web server 持有一個）。 -/
structure KernelSession where
  root : String
  kernelBin : String := ""  -- 空字串 = 用目前執行檔（leanbook）自身
  proc : IO.Ref (Option KernelProc)
  imports : IO.Ref (Array String)
  history : IO.Ref (Array String)
  needsReplay : IO.Ref Bool
  leanPathCache : IO.Ref (Option String)

namespace KernelSession

def create (root : String) (kernelBin : String := "") : IO KernelSession := do
  let proc ← IO.mkRef none
  let imports ← IO.mkRef #["Init"]
  let history ← IO.mkRef #[]
  let needsReplay ← IO.mkRef false
  let leanPathCache ← IO.mkRef none
  return { root, kernelBin, proc, imports, history, needsReplay, leanPathCache }

private def protoPrefix : String := "%%LEANBOOK_KERNEL%% "

/-- 從 cell 原始碼抽出 import 的模組名。 -/
def importsOf (source : String) : Array String := Id.run do
  let mut mods : Array String := #[]
  for line in source.splitOn "\n" do
    let t := line.trimAscii.toString
    if t.startsWith "import " then
      for tok in ((t.drop 7).toString.splitOn " ") do
        let tok := tok.trimAscii.toString
        if !tok.isEmpty && !mods.contains tok then
          mods := mods.push tok
  return mods

/-- 取得 LEAN_PATH：root 專案的（`lake env printenv`）合併 rupm 全域
    註冊表的（`rupm lean-path <模組...>`，見 rupm doc/lean-global-lib.md）。
    這樣 `rupm install lean:leanai --lib` 裝好後，任何目錄開 notebook
    都能 import RStat，不必指定 --root。rupm 不存在時只用 root 的。 -/
private def leanPath (root : String) (imports : Array String) : IO String := do
  let localLp ← try
      let out ← IO.Process.output {
        cmd := "lake", args := #["env", "printenv", "LEAN_PATH"], cwd := root }
      pure out.stdout.trimAscii.toString
    catch _ => pure ""
  let mods := imports.filter (· != "Init")
  let global ← if mods.isEmpty then pure "" else try
        let out ← IO.Process.output {
          cmd := "rupm", args := #["lean-path"] ++ mods }
        pure out.stdout.trimAscii.toString
      catch _ => pure ""
  -- root 不是 Lake 專案時 localLp 為空，補 toolchain 自己的 lib（Init 等）
  let sysLib ← if localLp.isEmpty then try
        let out ← IO.Process.output { cmd := "lean", args := #["--print-prefix"] }
        pure (out.stdout.trimAscii.toString ++ "/lib/lean")
      catch _ => pure ""
    else pure ""
  let parts := (localLp.splitOn ":" ++ global.splitOn ":" ++ [sysLib]).filter (!·.isEmpty)
  let mut uniq : Array String := #[]
  for part in parts do
    if !uniq.contains part then uniq := uniq.push part
  return ":".intercalate uniq.toList

private def spawnProc (s : KernelSession) (imports : Array String)
    (lp : String) : IO (Except String KernelProc) := do
  -- kernel 就是 leanbook 自身的 --kernel 模式（單一執行檔）。
  -- 直接 spawn binary（不用 `lake env` 包裝）：kill 才能真的殺掉
  -- kernel 本體，否則只殺 wrapper、kernel 變孤兒且 pipe 不關閉。
  let bin ← if s.kernelBin.isEmpty then
      pure (← IO.appPath).toString
    else pure s.kernelBin
  let importArg := ",".intercalate imports.toList
  try
    let child ← IO.Process.spawn {
      cmd := bin, args := #["--kernel", "--imports", importArg],
      cwd := s.root,
      env := if lp.isEmpty then #[] else #[("LEAN_PATH", some lp)],
      stdin := .piped, stdout := .piped, stderr := .piped }
    let lines ← IO.mkRef #[]
    let eof ← IO.mkRef false
    let nextId ← IO.mkRef 1
    -- reader task：持續把 stdout 行塞進 queue，exec 以 deadline 輪詢。
    let _ ← IO.asTask (prio := .dedicated) do
      try
        repeat
          let line ← child.stdout.getLine
          if line.isEmpty then break
          lines.modify (·.push line)
      catch _ => pure ()
      eof.set true
    -- stderr 排空，避免 pipe 塞滿（kernel 崩潰訊息不進 cell 輸出）。
    let _ ← IO.asTask (prio := .dedicated) do
      try
        repeat
          let line ← child.stderr.getLine
          if line.isEmpty then break
      catch _ => pure ()
    return .ok { child, lines, eof, nextId }
  catch e =>
    return .error s!"kernel 啟動失敗：{e}"

/-- 等待 queue 中出現符合述詞的協定訊息；回傳 (訊息, 期間的原始 stdout)。
    `none` 表示 EOF 或逾時（以 `timedOut` 區分）。 -/
private def waitMsg (p : KernelProc) (timeoutSec : Nat)
    (pred : Json → Bool) :
    IO (Option Json × String × Bool) := do
  let deadline := (← IO.monoMsNow) + timeoutSec * 1000
  let mut rawOut := ""
  repeat
    -- 原子地取出並掃描 queue，避免與 reader task 的 append 競態遺失行。
    let (found, raw) ← p.lines.modifyGet fun queue => Id.run do
      let mut rest : Array String := #[]
      let mut found : Option Json := none
      let mut raw := ""
      for line in queue do
        if found.isSome then
          rest := rest.push line
        else if line.startsWith protoPrefix then
          match Json.parse (line.drop protoPrefix.length).toString with
          | .ok j => if pred j then found := some j else rest := rest.push line
          | .error _ => raw := raw ++ line
        else
          raw := raw ++ line
      ((found, raw), rest)
    rawOut := rawOut ++ raw
    if let some j := found then
      return (some j, rawOut, false)
    if ← p.eof.get then
      -- EOF 後 queue 可能還有最後幾行，上面已掃過一輪。
      return (none, rawOut, false)
    if (← IO.monoMsNow) > deadline then
      return (none, rawOut, true)
    IO.sleep 20

private def opOf (j : Json) : String :=
  match (j.getObjVal? "op").toOption with
  | some (.str s) => s | _ => ""

/-- 啟動 kernel 並等 ready。失敗回傳錯誤字串。 -/
private def start (s : KernelSession) (imports : Array String)
    (timeoutSec : Nat := 180) : IO (Except String Unit) := do
  let lp ← leanPath s.root imports
  match ← spawnProc s imports lp with
  | .error e => return .error e
  | .ok p =>
    let (msg, _, timedOut) ← waitMsg p timeoutSec (opOf · == "ready")
    match msg with
    | some _ =>
      s.proc.set (some p)
      s.imports.set imports
      return .ok ()
    | none =>
      try p.child.kill catch _ => pure ()
      s.proc.set none
      return .error (if timedOut then
        s!"kernel 啟動逾時（{timeoutSec} 秒，import {imports}）"
        else s!"kernel 啟動失敗（import {imports}，模組可能不存在或未建置）")

private def killProc (s : KernelSession) : IO Unit := do
  match ← s.proc.get with
  | some p =>
    try p.child.kill catch _ => pure ()
    s.proc.set none
  | none => pure ()

/-- 在目前 kernel 執行一段原始碼（假設 kernel 已啟動）。 -/
private def execRaw (s : KernelSession) (source : String)
    (timeoutSec : Nat) : IO KernelResult := do
  match ← s.proc.get with
  | none =>
    return ({ ok := false, died := true, errText := "kernel 未啟動\n" } : KernelResult)
  | some p =>
    let id ← p.nextId.modifyGet fun n => (n, n + 1)
    let req := Json.mkObj [("op", Json.str "exec"), ("id", toJson id),
      ("source", Json.str source)]
    try
      p.child.stdin.putStr (req.compress ++ "\n")
      p.child.stdin.flush
    catch e =>
      s.proc.set none
      return ({ ok := false, died := true, errText := s!"kernel 通訊失敗：{e}\n" } : KernelResult)
    let (msg, rawOut, timedOut) ← waitMsg p timeoutSec fun j =>
      opOf j == "result" &&
        ((j.getObjVal? "id").toOption.bind (·.getNat?.toOption)) == some id
    match msg with
    | none =>
      -- 逾時或 EOF：kernel 已不可信，殺掉，下次執行重啟+重播。
      try p.child.kill catch _ => pure ()
      s.proc.set none
      s.needsReplay.set true
      if timedOut then
        return ({ ok := false, timedOut := true, outText := rawOut, errText := s!"執行逾時 {timeoutSec} 秒，已中斷 kernel（下次執行將重啟並重播已執行 cell）\n" } : KernelResult)
      else
        return ({ ok := false, died := true, outText := rawOut, errText := "kernel 程序已結束（可能崩潰或被中斷；下次執行將重啟並重播已執行 cell）\n" } : KernelResult)
    | some j =>
      let ok := match (j.getObjVal? "ok").toOption with
        | some (.bool b) => b | _ => false
      let mut outText := rawOut
      let mut errText := ""
      match (j.getObjVal? "messages").toOption with
      | some (.arr msgs) =>
        for m in msgs do
          let sev := match (m.getObjVal? "severity").toOption with
            | some (.str v) => v | _ => "information"
          let line := ((m.getObjVal? "line").toOption.bind
            (·.getNat?.toOption)).getD 0
          let data := match (m.getObjVal? "data").toOption with
            | some (.str v) => v | _ => ""
          if sev == "error" then
            errText := errText ++ s!"{line} 行：{data}\n"
          else if sev == "warning" then
            outText := outText ++ s!"warning：{data}\n"
          else
            outText := outText ++ (if data.endsWith "\n" then data
              else data ++ "\n")
      | _ => pure ()
      return ({ ok, outText, errText } : KernelResult)

/-- 確保 kernel 以包含 `needed` 的 import 集運行；必要時重啟並重播
    history。啟動失敗回傳錯誤（呼叫端退回 prefix-rerun）。 -/
def ensure (s : KernelSession) (needed : Array String)
    (timeoutSec : Nat := 120) : IO (Except String Unit) := do
  let loaded ← s.imports.get
  let missing := needed.filter (!loaded.contains ·)
  let running := (← s.proc.get).isSome
  if running && missing.isEmpty then
    return .ok ()
  let imports := if missing.isEmpty then loaded
    else loaded ++ missing
  killProc s
  match ← start s imports with
  | .error e => return .error e
  | .ok () =>
    -- 重播 history 重建狀態（錯誤忽略；副作用會再跑一次）。
    let hist ← s.history.get
    if !hist.isEmpty then
      for src in hist do
        let _ ← execRaw s src timeoutSec
        if (← s.proc.get).isNone then
          -- 重播中 kernel 死亡：再啟動一次，之後不再重播避免迴圈。
          match ← start s imports with
          | .error e => return .error e
          | .ok () => break
    s.needsReplay.set false
    return .ok ()

/-- 執行一個 cell：自動處理 import 擴充 / kernel 重啟重播；
    成功或一般錯誤都記入 history（供重播重建狀態）。
    啟動失敗回傳 `.error`（呼叫端退回 prefix-rerun）。 -/
def execCell (s : KernelSession) (source : String)
    (timeoutSec : Nat := 120) : IO (Except String KernelResult) := do
  match ← ensure s (importsOf source) timeoutSec with
  | .error e => return .error e
  | .ok () =>
    let r ← execRaw s source timeoutSec
    if r.died then
      -- 執行中死亡：重啟+重播後重試一次。
      match ← ensure s #[] timeoutSec with
      | .error e => return .error e
      | .ok () =>
        let r2 ← execRaw s source timeoutSec
        if !r2.timedOut && !r2.died then
          s.history.modify (·.push source)
        return .ok r2
    if !r.timedOut then
      s.history.modify (·.push source)
    return .ok r

/-- 重啟 kernel：狀態清空。`imports` 為新 import 集
    （通常是文件目前的 import 聯集）。 -/
def restart (s : KernelSession) (imports : Array String)
    : IO (Except String Unit) := do
  killProc s
  s.history.set #[]
  s.needsReplay.set false
  let imports := if imports.contains "Init" then imports
    else #["Init"] ++ imports
  start s imports

/-- 中斷目前執行：殺掉 kernel；history 保留，下次執行重啟並重播。 -/
def interrupt (s : KernelSession) : IO Unit := do
  killProc s
  s.needsReplay.set true

/-- 結束 kernel 進程（程式結束前呼叫，否則 reader task 會讓
    程序無法退出）。 -/
def shutdown (s : KernelSession) : IO Unit := killProc s

/-- 狀態字串（toolbar 顯示）。 -/
def status (s : KernelSession) : IO String := do
  let imports ← s.imports.get
  let hist ← s.history.get
  let running := (← s.proc.get).isSome
  return s!"kernel：{if running then "運行中" else "未啟動"}（import {", ".intercalate imports.toList}；已執行 {hist.size} cell）"

end KernelSession

end Leanbook
