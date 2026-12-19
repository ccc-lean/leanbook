import Std.Http
import Std.Async
import Lean.Data.Json
import Leanbook.Doc
import Leanbook.Kernel
import Leanbook.Tex

/-! # Leanbook.Server：頁面渲染與 HTTP 伺服器（Std.Http）

自 leanai `Notebook.Colab` 的頁面/路由部分抽出改寫：web 層由
leanai Web framework 改為 Lean toolchain 內建 `Std.Http`（零外部
依賴）。新增：Mermaid 渲染、框選轉 TeX 面板（`/api/tex`）、
Unicode 輸入（`\` + Tab）。只綁 127.0.0.1、本機單人。 -/
namespace Leanbook

open Lean

/-! ## HTML 頁面與伺服器 -/

/-- 前端 CSS：build 時由 assets/leanbook.css 嵌入（fallback 快照；
    執行時優先讀磁碟 assets，改前端不用 build）。 -/
private def leanbookCss : String := include_str "../assets/leanbook.css"

/-- 前端 JS：build 時由 assets/leanbook.js 嵌入（同上）。
    內容含主 JS + 逐行解說 autoExplain + hover。 -/
private def leanbookJs : String := include_str "../assets/leanbook.js"


/-- cell 輸出渲染：互動圖（rplot 標記區塊）與靜態 SVG 以 HTML 原樣嵌入，
    其餘文字跳脫後以 `<pre>` 顯示（圖前後的文字不再被當 HTML）。 -/
private def renderOutput (c : ColabCell) : String :=
  let pre (t : String) : String :=
    if (trimS t).isEmpty then ""
    else "<pre>" ++ escapeHtml t ++ "</pre>"
  -- 多張互動圖：逐段切出標記區塊原樣嵌入，段間文字跳脫
  let renderMixed : String → String := fun t0 => Id.run do
    let mut rest := t0
    let mut acc := ""
    let mut fuel := 64
    while fuel > 0 do
      fuel := fuel - 1
      match (extractRplotHtml rest).or (extractLeanbookHtml rest) with
      | some (before, block, after) =>
        acc := acc ++ pre before ++ block
        rest := after
      | none =>
        acc := acc ++ pre rest
        rest := ""
        fuel := 0
    return acc
  let outHtml :=
    if c.outText.isEmpty then ""
    else if (extractRplotHtml c.outText).isSome || (extractLeanbookHtml c.outText).isSome then
      "<div class=\"out\">" ++ renderMixed c.outText ++ "</div>"
    else if (c.outText.splitOn "<svg").length > 1 then
      "<div class=\"out\">" ++ c.outText ++ "</div>"
    else
      "<div class=\"out\"><pre>" ++ escapeHtml c.outText ++ "</pre></div>"
  let errHtml :=
    if c.errText.isEmpty then ""
    else "<div class=\"out err\"><pre>" ++ escapeHtml c.errText ++ "</pre></div>"
  outHtml ++ errHtml

private def renderCell (c : ColabCell) : String :=
  let rows := max 3 ((c.source.splitOn "\n").length + 1)
  let head := "<div class=\"cell-head\"><span class=\"kind\">" ++
    (match c.kind with
     | .code => "Lean" ++ (match c.execCount with
         | some n => s!" [{n}]" | none => "") ++
         (if isNoExec c.source then "（摘錄，不執行）" else "")
     | .markdown => "Markdown / TeX") ++
    s!" <span class=\"dirty\" id=\"dirty-{c.id}\" style=\"display:none\">● 已修改未執行</span></span>" ++
    s!"<button type=\"button\" class=\"ghost\" onclick=\"foldCell({c.id})\" title=\"摺疊/展開\">▾</button>" ++
    (match c.kind with
     | .code => s!"<button name=\"action\" value=\"run:{c.id}\" title=\"執行到此 cell\">▶ 執行</button>"
     | .markdown =>
       s!"<button type=\"button\" class=\"ghost\" onclick=\"toggleEdit({c.id})\">編輯/預覽</button>" ++
       "<button name=\"action\" value=\"preview\" class=\"ghost\">更新預覽</button>") ++
    s!"<button name=\"action\" value=\"up:{c.id}\" class=\"ghost\" title=\"上移\">↑</button>" ++
    s!"<button name=\"action\" value=\"down:{c.id}\" class=\"ghost\" title=\"下移\">↓</button>" ++
    s!"<button name=\"action\" value=\"addcode:{c.id}\" class=\"ghost\">+ Code</button>" ++
    s!"<button name=\"action\" value=\"addmd:{c.id}\" class=\"ghost\">+ Markdown</button>" ++
    s!"<button name=\"action\" value=\"del:{c.id}\" class=\"ghost\" title=\"刪除\">✕</button></div>"
  let body := match c.kind with
    | .code =>
      s!"<div class=\"code-wrap\"><div class=\"line-hl\" id=\"line-hl-{c.id}\"></div><pre class=\"code-hl\" id=\"hl-{c.id}\" aria-hidden=\"true\"></pre><textarea class=\"code\" id=\"src-{c.id}\" name=\"src_{c.id}\" rows=\"{rows}\" spellcheck=\"false\">{escapeHtml c.source}</textarea></div>"
    | .markdown =>
      s!"<div class=\"preview\" id=\"pv-{c.id}\" ondblclick=\"toggleEdit({c.id})\">{renderMarkdownTex c.source}</div>" ++
      s!"<textarea id=\"src-{c.id}\" name=\"src_{c.id}\" rows=\"{rows}\" style=\"display:none\" spellcheck=\"false\">{escapeHtml c.source}</textarea>"
  s!"<section class=\"cell\" id=\"cell-{c.id}\">" ++ head ++
  s!"<div class=\"cell-body\" id=\"body-{c.id}\">" ++ body ++ renderOutput c ++
  "</div></section>"


/-- 框選轉 TeX 面板（右側 sticky；JS 框選 code 後填入）。 -/
private def texPanelHtml : String :=
  "<aside id=\"tex-panel\"><h3>逐行解說</h3>" ++
  "<div class=\"hint\">滑鼠移到 code 某一行，這裡顯示該行解說。" ++
  "作者可用 <code>--@ 解說</code> 標註（行尾或上一行），沒標註的行自動說明。</div>" ++
  "<div id=\"line-explain-code\"></div>" ++
  "<div id=\"line-explain\">（把滑鼠移到 code 上）</div>" ++
  "<hr style=\"border:none;border-top:1px solid var(--border);margin:16px 0\">" ++
  "<h3>框選 → TeX</h3>" ++
  "<div id=\"tex-hint\" class=\"hint\" style=\"display:none\"></div>" ++
  "<div id=\"tex-render\"></div>" ++
  "<pre id=\"tex-source\" style=\"display:none\"></pre>" ++
  "<input type=\"hidden\" id=\"tex-data\" name=\"tex_data\" value=\"\">" ++
  "<div class=\"row\">" ++
  "<button type=\"button\" class=\"ghost\" id=\"tex-copy\" style=\"display:none\" onclick=\"copyTex()\">複製 TeX</button>" ++
  "<button class=\"ghost\" id=\"tex-insert\" name=\"action\" value=\"inserttex:0\" style=\"display:none\">插入 Markdown cell</button>" ++
  "</div></aside>"


/-- 文件大綱：markdown 標題 → cell 錨點連結。 -/
private def outlineHtml (doc : ColabDoc) : String :=
  let items := doc.cells.toList.filterMap fun c =>
    if c.kind != .markdown then none
    else
      let heads := (c.source.splitOn "\n").filterMap fun line =>
        let t := trimS line
        if t.startsWith "#" then
          let text := trimS ((t.dropWhile (· == '#')).toString)
          if text.isEmpty then none
          else some (s!"<li><a href=\"#cell-{c.id}\">{escapeHtml text}</a></li>")
        else none
      if heads.isEmpty then none else some ("".intercalate heads)
  if items.isEmpty then ""
  else "<details class=\"outline\"><summary>文件大綱</summary><ul>" ++
    "".intercalate items ++ "</ul></details>"

/-- 整頁 HTML（KaTeX 經 CDN，離線時顯示原始 TeX）。 -/
def renderLeanbookPage (doc : ColabDoc) (path : String) (msg : String := "")
    (kernelStatus : String := "") (browseBase : Option String := none)
    (css : String := leanbookCss)
    (js : String := leanbookJs) : String :=
  let msgHtml := if msg.isEmpty then ""
    else "<div class=\"msg\">" ++ escapeHtml msg ++ "</div>"
  "<!DOCTYPE html>\n<html lang=\"zh-Hant\"><head><meta charset=\"utf-8\">" ++
  "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">" ++
  "<title>leanbook</title>" ++
  "<link rel=\"stylesheet\" href=\"https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.css\">" ++
  "<script defer src=\"https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.js\"></script>" ++
  "<script defer src=\"https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/contrib/auto-render.min.js\"></script>" ++
  "<script defer src=\"https://cdn.jsdelivr.net/npm/mermaid@10.9.3/dist/mermaid.min.js\"></script>" ++
  "<style>" ++ css ++ "</style></head><body>" ++
  "<form method=\"post\" action=\"/\"><div class=\"nb-layout\"><div class=\"nb-wrap\">" ++
  "<div class=\"nb-toolbar\"><strong>leanbook</strong>" ++
  (if browseBase.isSome then
    "<a class=\"nb-btn\" href=\"/browse\" style=\"text-decoration:none\">目錄</a>"
  else "") ++
  "<button name=\"action\" value=\"runall\">▶▶ 全部執行</button>" ++
  "<button name=\"action\" value=\"addcode:0\" class=\"ghost\">+ Code</button>" ++
  "<button name=\"action\" value=\"addmd:0\" class=\"ghost\">+ Markdown</button>" ++
  (if kernelStatus.isEmpty then "" else
    "<span style=\"color:var(--muted);font-size:.8rem\">" ++
    escapeHtml kernelStatus ++ "</span>") ++
  "<span class=\"sp\"></span>" ++
  "<span class=\"menu-wrap\">" ++
  "<button type=\"button\" class=\"ghost\" onclick=\"toggleMenu(event)\">☰ 功能表</button>" ++
  "<span class=\"menu-pop\" id=\"menu-pop\" style=\"display:none\">" ++
  s!"<input type=\"text\" name=\"path\" value=\"{escapeHtml path}\" placeholder=\"檔案路徑 .ipynb\">" ++
  "<button name=\"action\" value=\"save\" class=\"ghost\">儲存</button>" ++
  "<button name=\"action\" value=\"open\" class=\"ghost\">開啟</button>" ++
  "<label class=\"nb-btn ghost\">匯入 .ipynb<input type=\"file\" accept=\".ipynb\" style=\"display:none\" onchange=\"importFile(this)\"></label>" ++
  "<a class=\"nb-btn ghost\" href=\"/export.ipynb\">匯出 .ipynb</a>" ++
  "<a class=\"nb-btn ghost\" href=\"/export.html\">匯出 HTML</a>" ++
  "<a class=\"nb-btn ghost\" href=\"/export.lean\">匯出 .lean</a>" ++
  "<a class=\"nb-btn ghost\" href=\"/export.md\">匯出 .md</a>" ++
  "<button name=\"action\" value=\"clear\" class=\"ghost\">清除輸出</button>" ++
  "<button name=\"action\" value=\"restart\" class=\"ghost\" title=\"狀態清空\">重啟 kernel</button>" ++
  "<button name=\"action\" value=\"interrupt\" class=\"ghost\" title=\"中斷目前執行（下次執行自動恢復狀態）\">中斷 kernel</button>" ++
  "</span></span>" ++
  "<input type=\"hidden\" id=\"import-data\" name=\"import_data\" value=\"\">" ++
  "<input type=\"hidden\" id=\"import-name\" name=\"import_name\" value=\"\">" ++
  "<button id=\"import-btn\" name=\"action\" value=\"import\" style=\"display:none\"></button>" ++
  "</div><div id=\"nb-main\">" ++ msgHtml ++ outlineHtml doc ++
  "".intercalate (doc.cells.map renderCell).toList ++
  "</div></div>" ++ texPanelHtml ++ "</div></form>" ++
  "<script>" ++ js ++ "</script></body></html>"

/-- 從表單同步所有 cell 原始碼回文件。 -/
def syncSources (doc : ColabDoc) (form : List (String × String)) : ColabDoc :=
  form.foldl (init := doc) fun d (k, v) =>
    if k.startsWith "src_" then
      match (k.drop 4).toString.toNat? with
      | some id => d.updateSource id v
      | none => d
    else d


/-- 文件所有 code cell 的 import 聯集（含 Init）。 -/
def docImports (doc : ColabDoc) : Array String := Id.run do
  let mut mods : Array String := #["Init"]
  for c in doc.cells do
    if c.kind == .code && !isNoExec c.source then
      for m in KernelSession.importsOf c.source do
        if !mods.contains m then mods := mods.push m
  return mods

private def applyKernelResult (doc : ColabDoc) (idx : Nat)
    (r : KernelResult) : ColabDoc :=
  let counter := doc.execCounter + 1
  let cells := doc.cells.modify idx fun c =>
    { c with outText := r.outText, errText := r.errText, execCount := some counter }
  { doc with cells := cells, execCounter := counter }

/-- 以常駐 kernel 執行單一 cell；kernel 不可用時退回 prefix-rerun。
    回傳 (文件, 訊息)。 -/
def runCellKernel (session : KernelSession) (doc : ColabDoc) (idx : Nat)
    (root : String := ".") : IO (ColabDoc × String) := do
  match doc.cells[idx]? with
  | none => return (doc, "")
  | some cell =>
    if cell.kind != .code || isNoExec cell.source then
      return (doc, "此 cell 標記 noexec（摘錄片段），已跳過")
    match ← session.execCell cell.source with
    | .ok r =>
      if (r.errText.splitOn "already been declared").length > 1 then
        -- 撞名（重跑定義 cell）：自動重啟 kernel、重播前面的 cell、再跑這一格
        match ← session.restart (docImports doc) with
        | .error e => return (applyKernelResult doc idx r,
            s!"撞名且 kernel 重啟失敗（{e}），請手動重啟")
        | .ok () =>
          let mut d := doc
          for i in [0:idx] do
            if d.cells[i]!.kind == .code && !isNoExec d.cells[i]!.source then
              match ← session.execCell d.cells[i]!.source with
              | .ok r2 => d := applyKernelResult d i r2
              | .error _ => pure ()
          match ← session.execCell cell.source with
          | .ok r3 => return (applyKernelResult d idx r3,
              "偵測到重複宣告，已自動重啟 kernel 並重播前面的 cell")
          | .error e => return (d, s!"自動重啟後執行失敗（{e}）")
      else return (applyKernelResult doc idx r, "")
    | .error e =>
      let doc' ← runCells doc idx root
      return (doc', s!"kernel 不可用（{e}），已退回 prefix-rerun 模式")

/-- 全部執行：重啟 kernel 後依序執行每個 code cell（乾淨狀態）；
    kernel 不可用時退回 prefix-rerun。 -/
def runAllKernel (session : KernelSession) (doc : ColabDoc)
    (root : String := ".") : IO (ColabDoc × String) := do
  match ← session.restart (docImports doc) with
  | .error e =>
    let doc' ← runCells doc (doc.cells.size - 1) root
    return (doc', s!"kernel 不可用（{e}），已退回 prefix-rerun 模式")
  | .ok () =>
    let mut d := doc
    for i in [0:doc.cells.size] do
      if d.cells[i]!.kind == .code && !isNoExec d.cells[i]!.source then
        match ← session.execCell d.cells[i]!.source with
        | .ok r => d := applyKernelResult d i r
        | .error e =>
          let doc' ← runCells doc (doc.cells.size - 1) root
          return (doc', s!"kernel 中途失敗（{e}），已退回 prefix-rerun 模式")
    return (d, "")

/-- 啟動 colab 伺服器（只綁 127.0.0.1 由 web 層預設；本機單人）。
    `root` 為 leanai 根目錄，cell 執行與相對路徑存檔以此為準。 -/
private def urlEncode (s : String) : String := Id.run do
  let safe (c : Char) : Bool := c.isAlpha || c.isDigit || "._-~/".contains c
  let mut out := ""
  for b in s.toUTF8 do
    if b < 0x80 && safe (Char.ofNat b.toNat) then
      out := out.push (Char.ofNat b.toNat)
    else
      let hex := String.ofList (Nat.toDigits 16 b.toNat)
      out := out ++ "%" ++ (if hex.length < 2 then "0" else "") ++ hex
  return out

/-- 目錄瀏覽頁：列出子目錄與 `.ipynb`，點擊即開啟。`dir` 必須在 `base` 之下。 -/
private def renderBrowsePage (base : String) (dir : String) (msg : String := "") :
    IO String := do
  let fp : System.FilePath := ⟨dir⟩
  let entries : Array IO.FS.DirEntry :=
    match ← fp.readDir.toBaseIO with
    | .ok es => es
    | .error _ => #[]
  let mut rows := #[]
  -- 上一層（不到 base 為止）
  if dir != base then
    let parent := (⟨dir⟩ : System.FilePath).parent.getD ⟨base⟩
    rows := rows.push s!"<tr><td>📁</td><td><a href=\"/browse?dir={urlEncode parent.toString}\">..</a></td><td></td></tr>"
  for e in entries.qsort fun a b => a.fileName < b.fileName do
    let p := fp / e.fileName
    unless ← p.pathExists do continue
    if (← p.metadata).type == .dir then
      rows := rows.push s!"<tr><td>📁</td><td><a href=\"/browse?dir={urlEncode p.toString}\">{escapeHtml e.fileName}/</a></td><td></td></tr>"
    else if e.fileName.endsWith ".ipynb" then
      rows := rows.push s!"<tr><td>📓</td><td><a href=\"/open?path={urlEncode p.toString}\">{escapeHtml e.fileName}</a></td><td></td></tr>"
  let msgHtml := if msg.isEmpty then ""
    else "<div class=\"msg\">" ++ escapeHtml msg ++ "</div>"
  let browseCss : String :=
    ".dirlist{border-collapse:collapse;width:100%;max-width:56rem;margin:1rem auto}" ++
    ".dirlist td{padding:.4rem .6rem;border-bottom:1px solid var(--border)}" ++
    ".dirlist a{color:var(--accent);text-decoration:none}" ++
    ".dirwrap{max-width:56rem;margin:1rem auto}" ++
    ".crumb{color:var(--muted);font-size:.85rem;word-break:break-all}"
  return "<!DOCTYPE html>\n<html lang=\"zh-Hant\"><head><meta charset=\"utf-8\">" ++
    "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">" ++
    "<title>leanbook — 目錄</title>" ++
    ("<style>" ++ leanbookCss ++ browseCss ++ "</style>") ++
    "</head><body><div class=\"dirwrap\"><strong>leanbook</strong> " ++
    "<span class=\"crumb\">" ++ escapeHtml dir ++ "</span>" ++ msgHtml ++ "</div>" ++
    "<table class=\"dirlist\"><tbody>" ++ String.intercalate "\n" rows.toList ++
    "</tbody></table></body></html>"


/-! ## HTTP 伺服器（Std.Http） -/

/-- 一次回應（IO 層與 Std.Http 層之間的橋）。 -/
private structure Reply where
  status : Nat := 200
  contentType : String := "text/html; charset=utf-8"
  body : String := ""
  disposition : Option String := none

private def htmlReply (body : String) : Reply := { body := body }
private def textReply (body : String) : Reply :=
  { body := body, contentType := "text/plain; charset=utf-8" }
private def jsonReply (body : String) : Reply :=
  { body := body, contentType := "application/json; charset=utf-8" }
private def notFoundReply : Reply :=
  { status := 404, body := "not found",
    contentType := "text/plain; charset=utf-8" }

/-- URL 解碼（`+` → 空格、`%XX` → byte，最後以 UTF-8 解讀）。 -/
private def urlDecode (s : String) : String := Id.run do
  let cs := s.toList
  let mut bytes : ByteArray := ByteArray.empty
  let mut rest := cs
  let hexVal (c : Char) : Option Nat :=
    if c.isDigit then some (c.toNat - '0'.toNat)
    else if 'a' ≤ c && c ≤ 'f' then some (c.toNat - 'a'.toNat + 10)
    else if 'A' ≤ c && c ≤ 'F' then some (c.toNat - 'A'.toNat + 10)
    else none
  while !rest.isEmpty do
    match rest with
    | '+' :: r => bytes := bytes.push ' '.toNat.toUInt8; rest := r
    | '%' :: a :: b :: r =>
      match hexVal a, hexVal b with
      | some hi, some lo =>
        bytes := bytes.push (hi * 16 + lo).toUInt8; rest := r
      | _, _ => bytes := bytes.push '%'.toNat.toUInt8; rest := a :: b :: r
    | c :: r =>
      bytes := bytes ++ c.toString.toUTF8; rest := r
    | [] => rest := []
  return (String.fromUTF8? bytes).getD s

/-- 解析 `application/x-www-form-urlencoded`（表單與 query 共用）。 -/
private def parseForm (body : String) : List (String × String) :=
  if body.isEmpty then []
  else (body.splitOn "&").filterMap fun pair =>
    match pair.splitOn "=" with
    | k :: v :: rest =>
      some (urlDecode k, urlDecode ("=".intercalate (v :: rest)))
    | [k] => some (urlDecode k, "")
    | [] => none

private def formGet (form : List (String × String)) (key : String) :
    Option String :=
  (form.find? (·.1 == key)).map (·.2)

/-- 伺服器狀態（單人本機，一份文件一個 kernel session）。 -/
private structure ServerState where
  doc : IO.Ref (Option ColabDoc × String)
  browseDir : IO.Ref (Option String)
  session : KernelSession
  root : String

/-- 前端資產：優先讀磁碟 assets/leanbook.css|js（改前端不用 lake build、
    不用重啟，重新整理生效），找不到用內嵌版本（單一執行檔可攜）。
    搜尋順序：目前目錄/assets、執行檔往上三層的 assets。 -/
private def loadAssets : IO (String × String) := do
  let embedded := (leanbookCss, leanbookJs)
  let cwd ← IO.currentDir
  let exe ← IO.appPath
  let candidates : List System.FilePath :=
    [cwd / "assets",
     cwd / ".." / "assets",
     cwd / ".." / ".." / "assets",
     exe.parent.getD "." / ".." / ".." / ".." / "assets",
     exe.parent.getD "." / "assets"]
  for dir in candidates do
    let cssPath := dir / "leanbook.css"
    let jsPath := dir / "leanbook.js"
    if (← cssPath.pathExists) && (← jsPath.pathExists) then
      try
        return (← IO.FS.readFile cssPath, ← IO.FS.readFile jsPath)
      catch _ => pure ()
  return embedded

private def pageReply (st : ServerState) (msg : String := "") : IO Reply := do
  let (doc, p) ← st.doc.get
  match doc with
  | some d =>
    let (css, js) ← loadAssets
    return htmlReply (renderLeanbookPage d p msg
      (← st.session.status) (← st.browseDir.get) css js)
  | none =>
    let base := (← st.browseDir.get).getD "."
    return htmlReply (← renderBrowsePage base base msg)

private def handlePost (st : ServerState) (body : String) : IO Reply := do
  let form := parseForm body
  let (doc0, path0) ← st.doc.get
  let doc := match doc0 with
    | some d => syncSources d form
    | none => ColabDoc.demo
  let path := (formGet form "path").getD path0
  let action := (formGet form "action").getD ""
  let parts := action.splitOn ":"
  let verb := parts.head?.getD ""
  let argId := (parts[1]?).bind String.toNat? |>.getD 0
  let idxOf (d : ColabDoc) (id : Nat) : Nat :=
    (d.cells.findIdx? (·.id == id)).getD 0
  match verb with
  | "run" =>
    let t0 ← IO.monoMsNow
    let (doc', msg) ← runCellKernel st.session doc (idxOf doc argId) st.root
    let dt := (← IO.monoMsNow) - t0
    st.doc.set (some doc', path)
    pageReply st (msg ++ s!"（執行耗時 {dt} ms）")
  | "runall" =>
    let t0 ← IO.monoMsNow
    let (doc', msg) ← runAllKernel st.session doc st.root
    let dt := (← IO.monoMsNow) - t0
    st.doc.set (some doc', path)
    pageReply st (msg ++ s!"（全部執行耗時 {dt} ms）")
  | "restart" =>
    match ← st.session.restart (docImports doc) with
    | .ok () =>
      st.doc.set (some doc, path); pageReply st "kernel 已重啟，狀態清空"
    | .error e =>
      st.doc.set (some doc, path)
      pageReply st s!"kernel 重啟失敗（{e}）；執行時將退回 prefix-rerun"
  | "interrupt" =>
    st.session.interrupt
    st.doc.set (some doc, path)
    pageReply st "已中斷 kernel；下次執行將自動重啟並重播已執行 cell 恢復狀態"
  | "addcode" =>
    st.doc.set (some (doc.addAfter
      (if argId == 0 then none else some argId) .code), path)
    pageReply st
  | "addmd" =>
    st.doc.set (some (doc.addAfter
      (if argId == 0 then none else some argId) .markdown), path)
    pageReply st
  | "inserttex" =>
    let tex := (formGet form "tex_data").getD ""
    if tex.isEmpty then
      st.doc.set (some doc, path); pageReply st "請先框選一段 Lean 再插入 TeX"
    else
      st.doc.set (some (doc.addAfter
        (if argId == 0 then none else some argId) .markdown
        ("$$\n" ++ tex ++ "\n$$")), path)
      pageReply st "已插入 TeX Markdown cell"
  | "del" => st.doc.set (some (doc.delete argId), path); pageReply st
  | "up" => st.doc.set (some (doc.move argId (-1)), path); pageReply st
  | "down" => st.doc.set (some (doc.move argId 1), path); pageReply st
  | "clear" => st.doc.set (some (doc.clearOutputs), path); pageReply st
  | "preview" => st.doc.set (some doc, path); pageReply st
  | "save" =>
    if path.isEmpty then
      st.doc.set (some doc, path); pageReply st "請先填檔案路徑再儲存"
    else
      try
        IO.FS.writeFile path (exportIpynb doc)
        st.doc.set (some doc, path); pageReply st s!"已儲存到 {path}"
      catch e =>
        st.doc.set (some doc, path); pageReply st s!"儲存失敗：{e}"
  | "open" =>
    try
      let content ← IO.FS.readFile path
      match importIpynb content with
      | .ok doc' => st.doc.set (some doc', path); pageReply st s!"已開啟 {path}"
      | .error e => st.doc.set (some doc, path); pageReply st s!"解析失敗：{e}"
    catch e =>
      st.doc.set (some doc, path); pageReply st s!"開啟失敗：{e}"
  | "import" =>
    let data := (formGet form "import_data").getD ""
    let name := (formGet form "import_name").getD ""
    match importIpynb data with
    | .ok doc' => st.doc.set (some doc', name); pageReply st s!"已匯入 {name}"
    | .error e => st.doc.set (some doc, path); pageReply st s!"匯入解析失敗：{e}"
  | _ => st.doc.set (some doc, path); pageReply st

private def handleGet (st : ServerState) (path : String)
    (query : List (String × String)) : IO Reply := do
  let inBase (base : String) (p : String) : Bool :=
    p == base || p.startsWith (if base.endsWith "/" then base else base ++ "/")
  match path with
  | "/" => pageReply st
  | "/healthz" => return textReply "ok"
  | "/export.ipynb" =>
    let (doc, _) ← st.doc.get
    let data := match doc with
      | some d => exportIpynb d
      | none => exportIpynb ColabDoc.demo
    return { body := data, contentType := "application/x-ipynb+json",
             disposition := some "attachment; filename=\"notebook.ipynb\"" }
  | "/export.html" =>
    let (doc, _) ← st.doc.get
    let data := match doc with
      | some d => exportHtml d
      | none => exportHtml ColabDoc.demo
    return { body := data,
             disposition := some "attachment; filename=\"notebook.html\"" }
  | "/export.lean" =>
    let (doc, _) ← st.doc.get
    let data := match doc with
      | some d => exportLean d
      | none => exportLean ColabDoc.demo
    return { body := data, contentType := "text/plain; charset=utf-8",
             disposition := some "attachment; filename=\"notebook.lean\"" }
  | "/export.md" =>
    let (doc, _) ← st.doc.get
    let data := match doc with
      | some d => exportMarkdown d
      | none => exportMarkdown ColabDoc.demo
    return { body := data, contentType := "text/markdown; charset=utf-8",
             disposition := some "attachment; filename=\"notebook.md\"" }
  | "/browse" =>
    match ← st.browseDir.get with
    | none => pageReply st
    | some base =>
      let dir := (formGet query "dir").getD base
      let dir := (System.FilePath.normalize ⟨dir⟩).toString
      if inBase base dir then
        return htmlReply (← renderBrowsePage base dir)
      else pageReply st s!"只能瀏覽 {base} 之下"
  | "/open" =>
    match ← st.browseDir.get, formGet query "path" with
    | some base, some p =>
      let p := (System.FilePath.normalize ⟨p⟩).toString
      if !(inBase base p) then
        pageReply st s!"只能開啟 {base} 之下的檔案"
      else
        try
          let content ← IO.FS.readFile p
          match importIpynb content with
          | .ok doc' => st.doc.set (some doc', p); pageReply st s!"已開啟 {p}"
          | .error e => pageReply st s!"解析失敗：{e}"
        catch e =>
          pageReply st s!"開啟失敗：{e}"
    | _, _ => pageReply st
  | _ => return notFoundReply

/-- Std.Http handler：把請求拆成 (method, path, query, body) 交給 IO 層。 -/
private structure LeanbookHandler where
  st : ServerState

instance : Std.Http.Server.Handler LeanbookHandler where
  onRequest self req := do
    let target := toString req.line.uri
    let (path, queryStr) := match target.splitOn "?" with
      | p :: q :: rest => (p, "?".intercalate (q :: rest))
      | [p] => (p, "")
      | [] => ("/", "")
    let query := parseForm queryStr
    let reply ← match req.line.method with
      | .post =>
        let body : String ← req.body.readAll
          (maximumSize := some (16 * 1024 * 1024))
        if path == "/api/tex" then
          let text := (formGet (parseForm body) "text").getD ""
          let (docOpt, _) ← self.st.doc.get
          let table := match docOpt with
            | some d => d.cells.toList.flatMap (texDirectivesOf ·.source)
            | none => []
          pure (jsonReply (Json.mkObj
            [("tex", Json.str (leanToTexWith table text)),
             ("math", Json.bool (looksMath text))]).compress)
        else if path == "/api/action" then
          let reply ← handlePost self.st body
          pure (jsonReply (Json.mkObj
            [("html", Json.str reply.body)]).compress)
        else
          handlePost self.st body
      | .get => handleGet self.st path query
      | _ => pure notFoundReply
    let builder := match reply.status with
      | 404 => Std.Http.Response.notFound
      | _ => Std.Http.Response.ok
    let builder := builder.header! "content-type" reply.contentType
    let builder := match reply.disposition with
      | some d => builder.header! "content-disposition" d
      | none => builder
    builder.bytes reply.body.toUTF8
  onFailure _ err := do
    IO.eprintln s!"leanbook: 請求處理失敗：{err}"

/-- 啟動 leanbook 伺服器（只綁 127.0.0.1；本機單人）。
    `root` 為專案根目錄（cell 執行與相對路徑存檔以此為準）。
    `browse = some base` 時一開始顯示目錄瀏覽頁。 -/
def serveLeanbook (port : Nat) (root : String := ".")
    (initial : ColabDoc := ColabDoc.demo) (path : String := "")
    (browse : Option String := none) : IO Unit := do
  let initialOpt : Option ColabDoc :=
    if browse.isSome then none else some initial
  let docRef ← IO.mkRef (initialOpt, path)
  let browseRef ← IO.mkRef browse
  let session ← KernelSession.create root
  let st : ServerState :=
    { doc := docRef, browseDir := browseRef, session, root }
  IO.println s!"leanbook: http://127.0.0.1:{port}/  (Ctrl-C 結束)"
  Std.Async.Async.block do
    let addr : Std.Net.SocketAddress :=
      .v4 ⟨.ofParts 127 0 0 1, port.toUInt16⟩
    let server ← Std.Http.Server.serve addr (LeanbookHandler.mk st)
    server.waitShutdown

end Leanbook
