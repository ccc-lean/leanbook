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

/-- 把 `uptoIdx`（含）之前的 code cell 串成一個 Lean 檔：
    `import` 行 hoist 到檔頭去重（原位置留空行），每 cell 前插 marker。 -/
def assemble (doc : ColabDoc) (uptoIdx : Nat) : Assembled := Id.run do
  let included := doc.cells.toList.take (uptoIdx + 1)
    |>.filter (·.kind == .code)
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


end Leanbook
