import Lean.Data.Json

/-! # Leanbook.Doc：notebook 文件模型（cell / Markdown+TeX / .ipynb）

自 leanai `web/notebook` 的 `Notebook.Colab` 抽出並獨立：
文件模型、Markdown+TeX 渲染、nbformat 4 匯出/匯入、prefix-rerun
備援執行。伺服器與頁面在 `Leanbook.Server`，常駐 kernel 在
`Leanbook.Kernel`，框選轉 TeX 在 `Leanbook.Tex`。 -/
namespace Leanbook

open Lean

/-- HTML 跳脫（自 leanai Notebook.App 抽出時內建，避免依賴）。 -/
def escapeHtml (s : String) : String :=
  s.replace "&" "&amp;" |>.replace "<" "&lt;" |>.replace ">" "&gt;"
    |>.replace "\"" "&quot;"


/-- cell 種類。 -/
inductive CellKind where
  | code
  | markdown
deriving Inhabited, DecidableEq, Repr

/-- 一個 cell。`outText` 為 stdout/#eval 資訊輸出，`errText` 為診斷錯誤
    （已換算成 cell 內相對行號）。 -/
structure ColabCell where
  id : Nat
  kind : CellKind
  source : String := ""
  outText : String := ""
  errText : String := ""
  execCount : Option Nat := none
deriving Inhabited

/-- 一份 notebook 文件。 -/
structure ColabDoc where
  cells : Array ColabCell := #[]
  nextId : Nat := 1
  execCounter : Nat := 0
deriving Inhabited

namespace ColabDoc

/-- 預設範例文件。 -/
def demo : ColabDoc :=
  { cells := #[
      { id := 1, kind := .markdown, source :=
        "# leanbook\n\n" ++
        "Markdown、TeX、Mermaid 與 Lean code 混寫的 ipynb 執行環境。行內公式 $e^{i\\pi} + 1 = 0$，區塊公式：\n\n" ++
        "$$\\sum_{k=1}^{n} k = \\frac{n(n+1)}{2}$$\n\n" ++
        "```mermaid\nflowchart LR\n  A[Markdown + TeX] --> B[Lean code cell]\n  B --> C[常駐 kernel 執行]\n  C --> D[輸出 / ipynb 匯出]\n```\n\n" ++
        "- 按 cell 左上的 ▶ 執行（常駐 kernel，狀態跨 cell 保留）\n" ++
        "- **框選一段 Lean**：右側 TeX 面板顯示對應的數學 TeX，可插入為 Markdown cell\n" ++
        "- 輸入 `\\forall` 後按 Tab 可轉成 ∀（Unicode 輸入）" },
      { id := 2, kind := .code, source :=
        "def square (n : Nat) : Nat := n * n\n\n#eval square 12" },
      { id := 3, kind := .markdown, source :=
        "## 證明與定理敘述\n\n" ++
        "框選下面定理的第一行（敘述部分），TeX 面板會把它轉成數學式；" ++
        "也可以框選 `∀ (n : Nat), n + 0 = n` 試試。" },
      { id := 4, kind := .code, source :=
        "theorem add_comm_nat (a b : Nat) : a + b = b + a := by\n" ++
        "  induction a with\n" ++
        "  | zero => simp\n" ++
        "  | succ n ih => omega" },
      { id := 5, kind := .code, source :=
        "example (x : Nat) (h : x > 0) : x + 1 > 1 := by\n  omega\n\n" ++
        "#check Nat.add_comm\n#check ∀ (n : Nat), n + 0 = n" }
    ], nextId := 6 }

private def fresh (doc : ColabDoc) (kind : CellKind) (source : String := "") :
    ColabDoc × ColabCell :=
  let cell : ColabCell := { id := doc.nextId, kind, source }
  ({ doc with nextId := doc.nextId + 1 }, cell)

/-- 在指定 cell 之後插入新 cell（`afterId = none` 插到最前）。 -/
def addAfter (doc : ColabDoc) (afterId : Option Nat) (kind : CellKind)
    (source : String := "") : ColabDoc :=
  let (doc, cell) := doc.fresh kind source
  match afterId with
  | none => { doc with cells := #[cell] ++ doc.cells }
  | some aid =>
    match doc.cells.findIdx? (·.id == aid) with
    | some i => { doc with cells := (doc.cells.extract 0 (i + 1) ++ #[cell] ++
        doc.cells.extract (i + 1) doc.cells.size) }
    | none => { doc with cells := doc.cells.push cell }

def delete (doc : ColabDoc) (id : Nat) : ColabDoc :=
  { doc with cells := doc.cells.filter (·.id != id) }

/-- 上移（dir = -1）或下移（dir = 1）。 -/
def move (doc : ColabDoc) (id : Nat) (dir : Int) : ColabDoc :=
  match doc.cells.findIdx? (·.id == id) with
  | none => doc
  | some i =>
    let j := (i : Int) + dir
    if j < 0 || j ≥ doc.cells.size then doc
    else
      let j := j.toNat
      { doc with cells := doc.cells.set! i doc.cells[j]! |>.set! j doc.cells[i]! }

def updateSource (doc : ColabDoc) (id : Nat) (source : String) : ColabDoc :=
  { doc with cells := doc.cells.map fun c =>
      if c.id == id then { c with source } else c }

def clearOutputs (doc : ColabDoc) : ColabDoc :=
  { doc with cells := doc.cells.map fun c =>
      { c with outText := "", errText := "", execCount := none } }

end ColabDoc

/-! ## Markdown + TeX 渲染

支援子集：標題、粗/斜體、code span、fenced code block、清單
（`-` 與 `1.`）、連結、表格、引用、分隔線、段落；TeX 行內
`$...$` 與區塊 `$$...$$` 輸出為 KaTeX auto-render 的 `\(...\)` /
`\[...\]`（CDN 載入失敗時顯示原始 TeX）。 -/

def trimS (s : String) : String :=
  String.ofList ((s.toList.dropWhile Char.isWhitespace).reverse
    |>.dropWhile Char.isWhitespace |>.reverse)

/-- 以字元切分字元串列（保留空段）。 -/
private def splitChar (cs : List Char) (sep : Char) : List (List Char) :=
  go cs []
where
  go : List Char → List Char → List (List Char)
    | [], acc => [acc.reverse]
    | c :: rest, acc =>
      if c == sep then acc.reverse :: go rest [] else go rest (c :: acc)

private def joinChar (parts : List (List Char)) (sep : Char) : List Char :=
  match parts with
  | [] => []
  | [p] => p
  | p :: rest => p ++ sep :: joinChar rest sep

/-- 行內格式掃描（在原始文字上掃，片段各自跳脫）。 -/
partial def inlineTex (chars : List Char) : String :=
  match chars with
  | [] => ""
  | '`' :: rest =>
    match splitChar rest '`' with
    | code :: after =>
      if after.isEmpty then "`" ++ inlineTex rest
      else "<code>" ++ escapeHtml (String.ofList code) ++ "</code>" ++
        inlineTex (joinChar after '`')
    | [] => "`" ++ inlineTex rest
  | '*' :: '*' :: rest =>
    match splitOnce rest ['*', '*'] with
    | some (inner, after) =>
      "<strong>" ++ inlineTex inner ++ "</strong>" ++ inlineTex after
    | none => "**" ++ inlineTex rest
  | '*' :: rest =>
    match splitChar rest '*' with
    | inner :: after =>
      if after.isEmpty then "*" ++ inlineTex rest
      else "<em>" ++ inlineTex inner ++ "</em>" ++ inlineTex (joinChar after '*')
    | [] => "*" ++ inlineTex rest
  | '$' :: rest =>
    match splitChar rest '$' with
    | inner :: after =>
      if after.isEmpty then "$" ++ inlineTex rest
      else "<span class=\"math inline\">\\(" ++
        escapeHtml (String.ofList inner) ++ "\\)</span>" ++
        inlineTex (joinChar after '$')
    | [] => "$" ++ inlineTex rest
  | '[' :: rest =>
    match splitOnce rest [']', '('] with
    | some (text, after) =>
      match splitChar after ')' with
      | url :: rest2 =>
        if rest2.isEmpty then "[" ++ inlineTex rest
        else "<a href=\"" ++ escapeHtml (String.ofList url) ++ "\">" ++
          inlineTex text ++ "</a>" ++ inlineTex (joinChar rest2 ')')
      | [] => "[" ++ inlineTex rest
    | none => "[" ++ inlineTex rest
  | c :: rest => escapeHtml (String.ofList [c]) ++ inlineTex rest
where
  /-- 在字元串列中找第一個分隔序列。 -/
  splitOnce : List Char → List Char → Option (List Char × List Char)
    | [], _ => none
    | cs@(c :: rest), sep =>
      if cs.take sep.length == sep then some ([], cs.drop sep.length)
      else (splitOnce rest sep).map fun (a, b) => (c :: a, b)

private def isTableSep (line : String) : Bool :=
  let t := trimS line
  t.startsWith "|" && t.toList.all (fun c => c == '|' || c == '-' ||
    c == ':' || c == ' ')

private def tableCells (line : String) : List String :=
  let t := trimS line
  let t := if t.startsWith "|" then (t.drop 1).toString else t
  let t := if t.endsWith "|" then (t.dropEnd 1).toString else t
  (t.splitOn "|").map trimS

/-- Markdown + TeX → HTML。 -/
partial def renderMarkdownTex (src : String) : String :=
  go (src.splitOn "\n") "" false
where
  go : List String → String → Bool → String
    | [], acc, inList => acc ++ (if inList then "</ul>" else "")
    | line :: rest, acc, inList =>
      let t := trimS line
      if t.startsWith "```" then
        let (code, rest') := collectFence rest []
        let lang := trimS (t.drop 3).toString
        if lang == "mermaid" then
          go rest' (acc ++ closeList inList ++
            "<div class=\"mermaid\">" ++ escapeHtml code ++ "</div>") false
        else
          go rest' (acc ++ closeList inList ++
            "<pre class=\"nb-code\">" ++ escapeHtml code ++ "</pre>") false
      else if t.startsWith "$$" then
        if t.length > 4 && t.endsWith "$$" then
          go rest (acc ++ closeList inList ++ mathBlock
            (trimS ((t.drop 2).dropEnd 2).toString)) false
        else
          let (tex, rest') := collectTex rest []
          go rest' (acc ++ closeList inList ++ mathBlock tex) false
      else if t.startsWith "- " || t.startsWith "* " then
        go rest (acc ++ (if inList then "" else "<ul>") ++
          "<li>" ++ inlineTex (t.drop 2).toString.toList ++ "</li>") true
      else if isNumbered t then
        go rest (acc ++ (if inList then "" else "<ul>") ++
          "<li>" ++ inlineTex (dropNumber t).toList ++ "</li>") true
      else if t.startsWith "|" then
        match rest with
        | sep :: rest' =>
          if isTableSep sep then
            let (rows, rest'') := collectRows rest' []
            go rest'' (acc ++ closeList inList ++ renderTable t rows) false
          else para line rest acc inList
        | [] => para line rest acc inList
      else if t.isEmpty then
        go rest (acc ++ closeList inList) false
      else if t == "---" || t == "***" then
        go rest (acc ++ closeList inList ++ "<hr>") false
      else if t.startsWith "### " then
        go rest (acc ++ closeList inList ++ "<h3>" ++
          inlineTex (t.drop 4).toString.toList ++ "</h3>") false
      else if t.startsWith "## " then
        go rest (acc ++ closeList inList ++ "<h2>" ++
          inlineTex (t.drop 3).toString.toList ++ "</h2>") false
      else if t.startsWith "# " then
        go rest (acc ++ closeList inList ++ "<h1>" ++
          inlineTex (t.drop 2).toString.toList ++ "</h1>") false
      else if t.startsWith "> " then
        go rest (acc ++ closeList inList ++ "<blockquote>" ++
          inlineTex (t.drop 2).toString.toList ++ "</blockquote>") false
      else para line rest acc inList
  closeList (inList : Bool) : String := if inList then "</ul>" else ""
  mathBlock (tex : String) : String :=
    "<div class=\"math display\">\\[" ++ escapeHtml tex ++ "\\]</div>"
  para (line : String) (rest : List String) (acc : String)
      (inList : Bool) : String :=
    go rest (acc ++ closeList inList ++ "<p>" ++
      inlineTex (trimS line).toList ++ "</p>") false
  collectFence : List String → List String → String × List String
    | [], acc => ("\n".intercalate acc.reverse, [])
    | line :: rest, acc =>
      if (trimS line).startsWith "```" then
        ("\n".intercalate acc.reverse, rest)
      else collectFence rest (line :: acc)
  collectTex : List String → List String → String × List String
    | [], acc => ("\n".intercalate acc.reverse, [])
    | line :: rest, acc =>
      if (trimS line).startsWith "$$" then
        ("\n".intercalate acc.reverse, rest)
      else collectTex rest (line :: acc)
  collectRows : List String → List String → List String × List String
    | [], acc => (acc.reverse, [])
    | line :: rest, acc =>
      if (trimS line).startsWith "|" then collectRows rest (line :: acc)
      else (acc.reverse, line :: rest)
  isNumbered (t : String) : Bool :=
    match t.splitOn ". " with
    | n :: _ :: _ => !n.isEmpty && n.toList.all Char.isDigit
    | _ => false
  dropNumber (t : String) : String :=
    match t.splitOn ". " with
    | _ :: rest => ". ".intercalate rest
    | [] => t
  renderTable (header : String) (rows : List String) : String :=
    let th := "".intercalate ((tableCells header).map fun c =>
      "<th>" ++ inlineTex c.toList ++ "</th>")
    let trs := "".intercalate (rows.map fun r =>
      "<tr>" ++ "".intercalate ((tableCells r).map fun c =>
        "<td>" ++ inlineTex c.toList ++ "</td>") ++ "</tr>")
    "<div class=\"nb-table-wrap\"><table class=\"nb-table\"><thead><tr>" ++
      th ++ "</tr></thead><tbody>" ++ trs ++ "</tbody></table></div>"

/-! ## .ipynb（nbformat 4）匯出 / 匯入 -/

/-- source 字串 → ipynb 的行陣列（每行保留 `\n`，最後一行除外）。 -/
def sourceLines (s : String) : Json :=
  if s.isEmpty then Json.arr #[]
  else
    let lines := s.splitOn "\n"
    Json.arr (lines.toArray.mapIdx fun i l =>
      Json.str (if i + 1 < lines.length then l ++ "\n" else l))

/-- 抽出 `<!--leanbook-html:start-->...<!--leanbook-html:end-->` HTML 區塊
    （canvas 動畫重播等），回傳（前文, 區塊含標記, 後文）。 -/
def extractLeanbookHtml (s : String) : Option (String × String × String) :=
  match s.splitOn "<!--leanbook-html:start-->" with
  | before :: rest =>
    if rest.isEmpty then none
    else
      let joined := "<!--leanbook-html:start-->".intercalate rest
      match joined.splitOn "<!--leanbook-html:end-->" with
      | body :: after =>
        if after.isEmpty then none
        else some (before,
          "<!--leanbook-html:start-->" ++ body ++ "<!--leanbook-html:end-->",
          "<!--leanbook-html:end-->".intercalate after)
      | [] => none
  | [] => none

/-- 抽出 `<!--rplot-i:start-->...<!--rplot-i:end-->` 互動圖區塊
    （`RPlot.Plot.toHtml` 的標記），回傳（前文, 區塊含標記, 後文）。 -/
def extractRplotHtml (s : String) : Option (String × String × String) :=
  match s.splitOn "<!--rplot-i:start-->" with
  | before :: rest =>
    if rest.isEmpty then none
    else
      let joined := "<!--rplot-i:start-->".intercalate rest
      match joined.splitOn "<!--rplot-i:end-->" with
      | body :: after =>
        if after.isEmpty then none
        else some (before,
          "<!--rplot-i:start-->" ++ body ++ "<!--rplot-i:end-->",
          "<!--rplot-i:end-->".intercalate after)
      | [] => none
  | [] => none

private def cellOutputsJson (c : ColabCell) : Json := Id.run do
  let mut outs : Array Json := #[]
  if !c.outText.isEmpty then
    -- 輸出含互動圖/SVG 時以 display_data 匯出（text/html）。
    -- 注意：Jupyter 可能剝除 script，屆時只剩片段內的靜態 SVG fallback。
    match extractRplotHtml c.outText with
    | some (before, block, after) =>
      if !(trimS before).isEmpty then
        outs := outs.push (streamJson before)
      outs := outs.push (Json.mkObj [
        ("output_type", Json.str "display_data"),
        ("data", Json.mkObj [("text/html", Json.str block),
                              ("text/plain", Json.str "<interactive plot>")]),
        ("metadata", Json.mkObj [])])
      if !(trimS after).isEmpty then
        outs := outs.push (streamJson after)
    | none =>
    match extractSvg c.outText with
    | some (before, svg, after) =>
      if !(trimS before).isEmpty then
        outs := outs.push (streamJson before)
      outs := outs.push (Json.mkObj [
        ("output_type", Json.str "display_data"),
        ("data", Json.mkObj [("text/html", Json.str svg),
                              ("text/plain", Json.str "<svg>")]),
        ("metadata", Json.mkObj [])])
      if !(trimS after).isEmpty then
        outs := outs.push (streamJson after)
    | none => outs := outs.push (streamJson c.outText)
  if !c.errText.isEmpty then
    outs := outs.push (Json.mkObj [
      ("output_type", Json.str "error"),
      ("ename", Json.str "LeanError"),
      ("evalue", Json.str ((c.errText.splitOn "\n").head?.getD "")),
      ("traceback", Json.arr ((c.errText.splitOn "\n").map Json.str).toArray)])
  Json.arr outs
where
  streamJson (t : String) : Json := Json.mkObj [
    ("output_type", Json.str "stream"),
    ("name", Json.str "stdout"),
    ("text", sourceLines t)]
  extractSvg (s : String) : Option (String × String × String) :=
    match s.splitOn "<svg" with
    | before :: rest =>
      if rest.isEmpty then none
      else
        let joined := "<svg".intercalate rest
        match joined.splitOn "</svg>" with
        | svgBody :: after =>
          if after.isEmpty then none
          else some (before, "<svg" ++ svgBody ++ "</svg>",
            "</svg>".intercalate after)
        | [] => none
    | [] => none

/-- 文件 → nbformat 4 JSON 字串。 -/
def exportIpynb (doc : ColabDoc) : String :=
  let cells := doc.cells.map fun c =>
    match c.kind with
    | .markdown => Json.mkObj [
        ("cell_type", Json.str "markdown"),
        ("id", Json.str s!"cell-{c.id}"),
        ("metadata", Json.mkObj []),
        ("source", sourceLines c.source)]
    | .code => Json.mkObj [
        ("cell_type", Json.str "code"),
        ("id", Json.str s!"cell-{c.id}"),
        ("metadata", Json.mkObj []),
        ("execution_count", (match c.execCount with
          | some n => toJson n | none => Json.null)),
        ("source", sourceLines c.source),
        ("outputs", cellOutputsJson c)]
  (Json.mkObj [
    ("cells", Json.arr cells),
    ("metadata", Json.mkObj [
      ("kernelspec", Json.mkObj [
        ("display_name", Json.str "Lean 4"),
        ("language", Json.str "lean"),
        ("name", Json.str "lean4")]),
      ("language_info", Json.mkObj [
        ("name", Json.str "lean"),
        ("file_extension", Json.str ".lean"),
        ("mimetype", Json.str "text/x-lean")])]),
    ("nbformat", Json.num 4),
    ("nbformat_minor", Json.num 5)]).pretty

private partial def jsonText (j : Json) : String :=
  match j with
  | .str s => s
  | .arr xs => "".intercalate (xs.toList.map jsonText)
  | _ => ""

private def outputsFromJson (j : Json) : String × String := Id.run do
  let mut out := ""
  let mut err := ""
  match j with
  | .arr outs =>
    for o in outs do
      match (o.getObjVal? "output_type").toOption with
      | some (.str "stream") =>
        out := out ++ jsonText ((o.getObjVal? "text").toOption.getD .null)
      | some (.str "error") =>
        err := err ++ jsonText ((o.getObjVal? "traceback").toOption.getD .null)
      | some (.str "display_data") | some (.str "execute_result") =>
        let data := (o.getObjVal? "data").toOption.getD .null
        let html := jsonText ((data.getObjVal? "text/html").toOption.getD .null)
        let plain := jsonText ((data.getObjVal? "text/plain").toOption.getD .null)
        out := out ++ (if html.isEmpty then plain else html)
      | _ => pure ()
  | _ => pure ()
  return (out, err)

/-- nbformat JSON 字串 → 文件（匯入；未知 cell_type 視為 markdown）。 -/
def importIpynb (s : String) : Except String ColabDoc := do
  let j ← Json.parse s
  let cellsJson ← j.getObjVal? "cells"
  let arr ← cellsJson.getArr?
  let mut cells : Array ColabCell := #[]
  let mut id := 1
  for cj in arr do
    let ctype := match (cj.getObjVal? "cell_type").toOption with
      | some (.str t) => t | _ => "markdown"
    let source := jsonText ((cj.getObjVal? "source").toOption.getD .null)
    if ctype == "code" then
      let (outS, err) := outputsFromJson
        ((cj.getObjVal? "outputs").toOption.getD .null)
      let count := (cj.getObjVal? "execution_count").toOption.bind (fun j => j.getNat?.toOption)
      cells := cells.push ({ id := id, kind := .code, source := source, outText := outS, errText := err, execCount := count } : ColabCell)
    else
      cells := cells.push ({ id := id, kind := .markdown, source := source } : ColabCell)
    id := id + 1
  return { cells := cells, nextId := id }

/-! ## 執行：串接前綴 cell → `lake env lean --json` -/

/-- 組裝結果：暫存檔內容 + 每個 code cell 在檔中的行範圍
    （cellId, 起始行, 結束行），行號 1-based。 -/
structure Assembled where
  text : String
  ranges : Array (Nat × Nat × Nat)
deriving Inhabited

/-- code cell 第一行寫 `-- leanbook: noexec`：摘錄/示意片段，
    執行與全部執行都跳過（hover 解說照常）。 -/
def isNoExec (source : String) : Bool :=
  (trimS ((source.splitOn "\n").head?.getD "")).startsWith "-- leanbook: noexec"

/-- 把 `uptoIdx`（含）之前的 code cell 串成一個 Lean 檔：
    `import` 行 hoist 到檔頭去重（原位置留空行），每 cell 前插 marker。 -/

def assemble (doc : ColabDoc) (uptoIdx : Nat) : Assembled := Id.run do
  let included := doc.cells.toList.take (uptoIdx + 1)
    |>.filter (fun c => c.kind == .code && !isNoExec c.source)
  let mut imports : List String := []
  for c in included do
    for line in c.source.splitOn "\n" do
      let t := trimS line
      if t.startsWith "import " && !imports.contains t then
        imports := imports ++ [t]
  let mut lines : List String := imports
  let mut ranges : Array (Nat × Nat × Nat) := #[]
  for c in included do
    lines := lines ++ [s!"#eval IO.println \"%%LEANBOOK_CELL_{c.id}%%\""]
    let startLine := lines.length + 1
    let body := (c.source.splitOn "\n").map fun line =>
      if (trimS line).startsWith "import " then "" else line
    lines := lines ++ body
    ranges := ranges.push (c.id, startLine, lines.length)
  return { text := "\n".intercalate lines ++ "\n", ranges }

/-- 檔中行號 → (cellId, cell 內相對行號)。 -/
def locateLine (a : Assembled) (line : Nat) : Option (Nat × Nat) :=
  (a.ranges.find? fun (_, s, e) => s ≤ line && line ≤ e).map
    fun (id, s, _) => (id, line - s + 1)

/-- 一次執行分配回各 cell 的結果。 -/
structure RunResult where
  outputs : Array (Nat × String) := #[]  -- cellId → 輸出
  errors : Array (Nat × String) := #[]   -- cellId → 錯誤
deriving Inhabited

/-- 解析 `lean --json` 輸出（每行一個訊息 JSON），依 marker 與行號分配。 -/
def parseLeanJson (a : Assembled) (stdout : String) : RunResult := Id.run do
  let mut outputs : Array (Nat × String) := #[]
  let mut errors : Array (Nat × String) := #[]
  let mut current : Option Nat := none
  let appendTo (arr : Array (Nat × String)) (id : Nat) (text : String) :
      Array (Nat × String) :=
    match arr.findIdx? (·.1 == id) with
    | some i => arr.set! i (id, arr[i]!.2 ++ text)
    | none => arr.push (id, text)
  for line in stdout.splitOn "\n" do
    if (trimS line).isEmpty then continue
    match Json.parse line with
    | .error _ =>
      -- 非 JSON 行（例如編譯期直接印出的文字）：歸給目前 cell。
      match current with
      | some id => outputs := appendTo outputs id (line ++ "\n")
      | none => pure ()
    | .ok j =>
      let data := jsonText ((j.getObjVal? "data").toOption.getD .null)
      let severity := match (j.getObjVal? "severity").toOption with
        | some (.str s) => s | _ => "information"
      let posLine := (((j.getObjVal? "pos").toOption.bind
          fun p => (p.getObjVal? "line").toOption).bind (fun j => j.getNat?.toOption)).getD 0
      if data.startsWith "%%LEANBOOK_CELL_" then
        let idStr := (((data.drop "%%LEANBOOK_CELL_".length).toString).splitOn "%%").head?.getD ""
        current := (trimS idStr).toNat?
      else if severity == "error" then
        match locateLine a posLine with
        | some (id, rel) =>
          errors := appendTo errors id s!"{rel} 行：{data}\n"
        | none =>
          match current with
          | some id => errors := appendTo errors id (data ++ "\n")
          | none => pure ()
      else
        let text := if severity == "warning" then s!"warning：{data}\n"
          else if data.endsWith "\n" then data else data ++ "\n"
        match locateLine a posLine with
        | some (id, _) => outputs := appendTo outputs id text
        | none =>
          match current with
          | some id => outputs := appendTo outputs id text
          | none => pure ()
  return { outputs, errors }

/-- 執行到第 `uptoIdx` 個 cell 為止，把輸出/錯誤寫回文件。
    `root` 為專案根目錄（`lake env` 的工作目錄）。 -/
def runCells (doc : ColabDoc) (uptoIdx : Nat) (root : String := ".")
    (timeoutSec : Nat := 120) : IO ColabDoc := do
  let a := assemble doc uptoIdx
  let dir := root ++ "/.lake/leanbook"
  IO.FS.createDirAll dir
  let stamp ← IO.monoMsNow
  let file := s!"{dir}/run-{stamp}.lean"
  IO.FS.writeFile file a.text
  let child ← IO.Process.spawn {
    cmd := "lake", args := #["env", "lean", "--json", file],
    cwd := root, stdout := .piped, stderr := .piped }
  let outTask ← IO.asTask child.stdout.readToEnd
  let errTask ← IO.asTask child.stderr.readToEnd
  let deadline := stamp + timeoutSec * 1000
  let mut timedOut := false
  repeat
    match ← child.tryWait with
    | some _ => break
    | none =>
      if (← IO.monoMsNow) > deadline then
        child.kill
        timedOut := true
        break
      IO.sleep 100
  let stdout := match ← IO.wait outTask with
    | .ok s => s | .error e => s!"（讀取輸出失敗：{e}）"
  let stderr := match ← IO.wait errTask with
    | .ok s => s | .error _ => ""
  try IO.FS.removeFile file catch _ => pure ()
  let result := parseLeanJson a stdout
  let counter := doc.execCounter + 1
  let includedIds := (a.ranges.map (·.1)).toList
  let cells := doc.cells.map fun c =>
    if includedIds.contains c.id then
      { c with
        outText := (result.outputs.find? (·.1 == c.id)).map (·.2) |>.getD "",
        errText := ((((result.errors.find? (·.1 == c.id)).map (·.2)).getD "")
          ++ (if timedOut then s!"（執行逾時 {timeoutSec} 秒，已中止）\n" else "")
          ++ (if (trimS stderr).isEmpty then "" else stderr)),
        execCount := some counter }
    else c
  return { doc with cells, execCounter := counter }


/-- 逐行解說 JS（編輯器與匯出 HTML 共用）：自動解說 pattern 與
    `--@` 作者標註解析。 -/
def explainJs : String := "// 逐行解說：自動說明（無作者標註時依 pattern 給初學者式解說）
function autoExplain(line){
  var t=line.trim();
  if(!t)return '';
  if(t.indexOf('--')===0)return '註解：作者寫給人看的說明，Lean 會忽略這一行。';
  if(/^import\\s/.test(t))return 'import：載入模組「'+t.replace(/^import\\s+/,'')+'」，把裡面的定義和定理拿來用。';
  if(/^open\\s/.test(t))return 'open：打開命名空間「'+t.replace(/^open\\s+/,'')+'」，之後寫名字不用加前綴。';
  if(/^namespace\\s/.test(t))return 'namespace：開始一個命名空間，裡面的名字會帶上這個前綴，避免撞名。';
  if(/^end\\b/.test(t))return 'end：結束目前的命名空間或區塊。';
  if(/^theorem\\s/.test(t))return 'theorem：宣告一個定理。冒號後面是結論，:= 後面是證明；Lean 會檢查證明真的成立。';
  if(/^lemma\\s/.test(t))return 'lemma：宣告一個輔助定理（引理），通常是證明大定理時的小步驟。';
  if(/^def\\s/.test(t))return 'def：定義一個新的函數或概念，:= 後面是它的內容。';
  if(/^example\\b/.test(t))return 'example：一個不取名字的範例命題，證明它成立但不留下來重用。';
  if(/^axiom\\s/.test(t))return 'axiom：直接假設存在的東西（原始概念或公理），不定義、不證明。';
  if(/^inductive\\s/.test(t))return 'inductive：定義一個歸納型別，列出它所有可能的構造方式。';
  if(/^structure\\s/.test(t))return 'structure：定義一個結構型別，把幾個欄位打包在一起。';
  if(/^#check\\b/.test(t))return '#check：請 Lean 印出後面東西的型別，檢查自己理解對不對。';
  if(/^#eval\\b/.test(t))return '#eval：請 Lean 直接計算後面的式子並印出結果。';
  if(/^\\|\\s/.test(t))return '歸納/模式分支：處理其中一種情況，=> 後面是這個情況的證明或結果。';
  if(/\\binduction\\b/.test(t))return 'induction：用數學歸納法證明——先證起點，再證「若 n 成立則 n+1 成立」。';
  if(/\\bcases\\b/.test(t))return 'cases：分情況討論，把所有可能逐一處理。';
  if(/\\bintro\\b/.test(t))return 'intro：把假設或變數拿進來，給它一個名字，之後證明裡可以用。';
  if(/\\bexact\\b/.test(t))return 'exact：直接給出證明項，宣稱它正好就是目標；Lean 會核對型別。';
  if(/\\bapply\\b/.test(t))return 'apply：套用一個定理或規則，把目標化約成它的前提。';
  if(/\\brw\\b/.test(t))return 'rw：用等式改寫目標，把左邊換成右邊（或反過來）。';
  if(/\\bsimp\\b/.test(t))return 'simp：請 Lean 用化簡規則自動化簡，常常能直接解決簡單目標。';
  if(/\\bomega\\b/.test(t))return 'omega：整數/自然數算術的自動證明器，線性不等式與等式交給它。';
  if(/\\brefine\\b/.test(t))return 'refine：給出證明的大框架，留幾個洞（?_）之後再補。';
  if(/\\bobtain\\b/.test(t))return 'obtain：把存在量詞或合取的假設拆開，取出裡面的東西並命名。';
  if(/\\bhave\\b/.test(t))return 'have：先證明一個中間事實，命名後在後面的證明裡使用。';
  if(/\\bconstructor\\b/.test(t))return 'constructor：目標是合取或結構時，分別證明每個部分。';
  if(/\\bfun\\b/.test(t)&&/=>/.test(t))return 'fun x => ...：匿名函數，讀作「把 x 送到 ...」。';
  if(/∀/.test(t))return '∀ 是「對所有」：這句話對每一個這樣的東西都成立。';
  if(/∃/.test(t))return '∃ 是「存在」：至少有一個這樣的東西滿足後面的條件。';
  if(/→/.test(t))return '→ 是「蘊含/函數箭頭」：左邊成立（或輸入）時，右邊成立（或輸出）。';
  if(/∧/.test(t))return '∧ 是「而且」：左右兩邊都要成立。';
  if(/∨/.test(t))return '∨ 是「或者」：左右至少一邊成立。';
  if(/↔/.test(t))return '↔ 是「若且唯若」：左右兩邊等價，可以互推。';
  if(/:=/.test(t))return ':= 後面是定義或證明的內容。';
  return '';
}
// 作者標註：行尾 --@ 解說，或上一行 --@ 解說（套用到下一行）
function lineNote(lines,idx){
  var line=lines[idx]||'';
  var m=line.match(/--@\\s*(.*)$/);
  if(m&&line.trim().indexOf('--@')!==0)return m[1].trim();
  if(idx>0){
    var prev=(lines[idx-1]||'').trim();
    var pm=prev.match(/^--@\\s*(.*)$/);
    if(pm)return pm[1].trim();
  }
  return '';
}
function stripLineNote(line){
  return line.replace(/\\s*--@.*$/,'');
}
"

/-- 解析一行 code 的作者解說：行尾 `--@ 解說`，或上一行 `--@ 解說`。
    回傳 (去掉標註的 code, 解說)。供匯出 HTML 逐行 data-tip 用。 -/
def lineNoteOf (lines : List String) (idx : Nat) : String × String :=
  let line := lines[idx]?.getD ""
  let trimmed := trimS line
  if trimmed.startsWith "--@" then
    (line, "")  -- 標註行本身，匯出時由呼叫端決定略過
  else
    match line.splitOn "--@" with
    | code :: note :: _ => (trimS code, trimS note)
    | _ =>
      let prevNote := match idx with
        | 0 => ""
        | i + 1 =>
          let prev := trimS (lines[i]?.getD "")
          if prev.startsWith "--@" then trimS (prev.drop 3).toString else ""
      (line, prevNote)


/-! ## 匯出：.lean / .md / 靜態 HTML（v0.3） -/

/-- 匯出 .lean：markdown cell 變成區塊註解，code cell 原樣串接
    （import hoist 去重，沿用 assemble）。 -/
def exportLean (doc : ColabDoc) : String := Id.run do
  let mut imports : List String := []
  for c in doc.cells do
    if c.kind == .code then
      for line in c.source.splitOn "\n" do
        let t := trimS line
        if t.startsWith "import " && !imports.contains t then
          imports := imports ++ [t]
  let mut out := ""
  if !imports.isEmpty then
    out := out ++ "\n".intercalate imports ++ "\n\n"
  for c in doc.cells do
    match c.kind with
    | .markdown =>
      out := out ++ "/-\n" ++ c.source ++ "\n-/\n\n"
    | .code =>
      let lines := (c.source.splitOn "\n").map fun line =>
        if (trimS line).startsWith "import " then "" else line
      out := out ++ "\n".intercalate lines ++ "\n\n"
  return out

/-- 匯出 .md：markdown 原樣（TeX/Mermaid 保留），code 用 lean fence，
    輸出用 text fence。 -/
def exportMarkdown (doc : ColabDoc) : String := Id.run do
  let mut out := ""
  for c in doc.cells do
    match c.kind with
    | .markdown => out := out ++ c.source ++ "\n\n"
    | .code =>
      out := out ++ "```lean\n" ++ c.source ++ "\n```\n\n"
      if !c.outText.isEmpty then
        out := out ++ "```text\n" ++ trimS c.outText ++ "\n```\n\n"
      if !c.errText.isEmpty then
        out := out ++ "```text\n" ++ trimS c.errText ++ "\n```\n\n"
  return out

/-- 文件標題：第一個 markdown 一級標題，否則 leanbook。 -/
def docTitle (doc : ColabDoc) : String := Id.run do
  for c in doc.cells do
    if c.kind == .markdown then
      for line in c.source.splitOn "\n" do
        let t := trimS line
        if t.startsWith "# " then
          return trimS (t.drop 2).toString
  return "leanbook"

/-- 匯出靜態 HTML：單一檔案，KaTeX/Mermaid 走 CDN（離線顯示原始碼），
    讀者不需安裝 Lean。code 以 pre 顯示，輸出原樣嵌入（SVG 渲染）。 -/
def exportHtml (doc : ColabDoc) : String :=
  let cellHtml (c : ColabCell) : String :=
    match c.kind with
    | .markdown => "<section class=\"md\">" ++ renderMarkdownTex c.source ++ "</section>"
    | .code =>
      let lines := c.source.splitOn "\n"
      let lineHtml := (lines.zipIdx.filterMap fun (line, idx) =>
        if (trimS line).startsWith "--@" then none
        else
          let (code, note) := lineNoteOf lines idx
          some ("<span class=\"code-line\" tabindex=\"0\"" ++
            (if note.isEmpty then ""
             else " data-tip=\"" ++ escapeHtml note ++ "\"") ++
            ">" ++ escapeHtml code ++ "</span>")).toArray
      "<section class=\"code-cell\"><pre class=\"nb-code\"><code>" ++
      "".intercalate lineHtml.toList ++ "</code></pre>" ++
      (if c.outText.isEmpty then ""
       else if (c.outText.splitOn "<svg").length > 1 then
         "<div class=\"out\">" ++ c.outText ++ "</div>"
       else "<div class=\"out\"><pre>" ++ escapeHtml c.outText ++ "</pre></div>") ++
      (if c.errText.isEmpty then ""
       else "<div class=\"out err\"><pre>" ++ escapeHtml c.errText ++ "</pre></div>") ++
      "</section>"
  "<!DOCTYPE html>\n<html lang=\"zh-Hant\"><head><meta charset=\"utf-8\">" ++
  "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">" ++
  "<title>" ++ escapeHtml (docTitle doc) ++ "</title>" ++
  "<link rel=\"stylesheet\" href=\"https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.css\">" ++
  "<script defer src=\"https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.js\"></script>" ++
  "<script defer src=\"https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/contrib/auto-render.min.js\"></script>" ++
  "<script defer src=\"https://cdn.jsdelivr.net/npm/mermaid@10.9.3/dist/mermaid.min.js\"></script>" ++
  "<style>body{margin:0;font-family:-apple-system,'Segoe UI','Noto Sans TC',sans-serif;color:#1a1a2e}" ++
  "main{max-width:860px;margin:0 auto;padding:24px 20px 80px;line-height:1.65}" ++
  ".nb-code{background:#fbfbfc;border:1px solid #e5e7eb;border-radius:8px;padding:12px 14px;overflow-x:auto;" ++
  "font-family:ui-monospace,Menlo,Consolas,monospace;font-size:.93rem;line-height:1.55}" ++
  ".out{border-left:3px solid #4C72B0;padding:6px 14px;margin:8px 0;background:#f7f8fa}" ++
  ".out pre{margin:0;white-space:pre-wrap;font-family:ui-monospace,Menlo,monospace;font-size:.9rem}" ++
  ".out.err{border-left-color:#b91c1c;background:#fef2f2;color:#b91c1c}" ++
  ".math.display{text-align:center;margin:14px 0;overflow-x:auto}" ++
  ".mermaid{text-align:center;margin:14px 0;overflow-x:auto}" ++
  "table{border-collapse:collapse}th,td{border:1px solid #e5e7eb;padding:6px 12px}" ++
  "footer{color:#6b7280;font-size:.85rem;margin-top:48px;border-top:1px solid #e5e7eb;padding-top:12px}" ++
  ".code-line{display:block;padding:0 6px;margin:0 -6px;border-radius:4px;min-height:1.55em;white-space:pre-wrap}" ++
  ".code-line:hover,.code-line:focus{background:#fef9c3;outline:none}" ++
  "#line-tip{position:fixed;z-index:50;max-width:420px;background:#1a1a2e;color:#fff;" ++
  "padding:10px 14px;border-radius:8px;font-size:.92rem;line-height:1.55;pointer-events:none;" ++
  "opacity:0;transition:opacity .15s;box-shadow:0 8px 24px rgba(0,0,0,.25)}" ++
  "#line-tip.show{opacity:1}</style>" ++
  "</head><body><main>" ++
  "".intercalate (doc.cells.map cellHtml).toList ++
  "<footer>由 leanbook 匯出</footer></main><div id=\"line-tip\" role=\"tooltip\"></div>" ++
  "<script>" ++ explainJs ++
  "var tip=document.getElementById('line-tip');" ++
  "document.querySelectorAll('.code-line').forEach(function(el){" ++
  "function show(){" ++
  "var note=el.getAttribute('data-tip')||autoExplain(el.textContent);" ++
  "if(!note){tip.classList.remove('show');return;}" ++
  "tip.textContent=note;tip.classList.add('show');" ++
  "var r=el.getBoundingClientRect();" ++
  "tip.style.left=Math.min(r.left,window.innerWidth-440)+'px';" ++
  "tip.style.top=(r.bottom+8)+'px';}" ++
  "el.addEventListener('mouseenter',show);" ++
  "el.addEventListener('focus',show);" ++
  "el.addEventListener('mouseleave',function(){tip.classList.remove('show');});" ++
  "el.addEventListener('blur',function(){tip.classList.remove('show');});});" ++
  "document.addEventListener('DOMContentLoaded',function(){" ++
  "if(window.renderMathInElement){renderMathInElement(document.body,{delimiters:[" ++
  "{left:'\\\\[',right:'\\\\]',display:true},{left:'\\\\(',right:'\\\\)',display:false}],throwOnError:false});}" ++
  "if(window.mermaid){try{mermaid.initialize({startOnLoad:false,securityLevel:'strict'});" ++
  "var p=mermaid.run({querySelector:'.mermaid'});if(p&&p.catch)p.catch(function(e){});}catch(e){}}" ++
  "});</script></body></html>\n"



end Leanbook
