import Leanbook

/-! leanbook 離線檢查：cell 操作、Markdown/TeX/Mermaid 渲染、ipynb
round-trip、TeX 轉換、prefix-rerun 真實執行、kernel session 真實執行
（kernel 用已 build 的 leanbook 執行檔，路徑以參數傳入，預設
`.lake/build/bin/leanbook`）。輸出 PASS/FAIL 計數，失敗時 exit 1。 -/
open Leanbook

def contains (s sub : String) : Bool := (s.splitOn sub).length > 1

def main (args : List String) : IO UInt32 := do
  let kernelBin := args.head?.getD ".lake/build/bin/leanbook"
  let root := (args[1]?).getD "."
  let total ← IO.mkRef 0
  let failed ← IO.mkRef 0
  let check : String → Bool → IO Unit := fun name ok => do
    total.modify (· + 1)
    if ok then IO.println s!"PASS {name}"
    else
      failed.modify (· + 1)
      IO.println s!"FAIL {name}"
  -- cell 操作
  let doc := ColabDoc.demo
  check "demo 5 cells" (doc.cells.size == 5)
  let doc2 := doc.addAfter (some 2) .code "#eval 1"
  check "addAfter 插入位置" (doc2.cells.size == 6 && doc2.cells[2]!.source == "#eval 1")
  check "delete" ((doc2.delete doc2.cells[2]!.id).cells.size == 5)
  check "move up" ((doc.move 2 (-1)).cells[0]!.id == 2)
  check "move 邊界不動" ((doc.move 1 (-1)).cells[0]!.id == 1)
  -- Markdown / TeX / Mermaid
  let html := renderMarkdownTex
    "# 標題\n\n行內 $x^2$ 與區塊：\n\n$$\\frac{a}{b}$$\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\n- 甲\n- 乙\n"
  check "md h1" (contains html "<h1>標題</h1>")
  check "md 行內 TeX" (contains html "math inline")
  check "md 區塊 TeX" (contains html "math display" && contains html "\\frac{a}{b}")
  check "md mermaid" (contains html "class=\"mermaid\"" && contains html "flowchart LR")
  check "md 清單" (contains html "<li>甲</li>")
  check "md 跳脫" (contains (renderMarkdownTex "a < b & c") "&lt;")
  check "demo 含 mermaid" (contains (renderMarkdownTex doc.cells[0]!.source) "mermaid")
  -- TeX 轉換
  check "tex forall Nat" (leanToTex "∀ (n : Nat), n + 0 = n" ==
    "\\forall (n : \\mathbb{N}), n + 0 = n")
  check "tex 定理去殼" (leanToTex
    "theorem add_comm_nat (a b : Nat) : a + b = b + a := by omega" ==
    "(a b : \\mathbb{N}) : a + b = b + a")
  check "tex epsilon-delta" (contains (leanToTex
    "∀ ε : Rat, 0 < ε → ∃ δ : Rat, 0 < δ ∧ ∀ x, x ≠ a → Near a δ x")
    "\\forall \\varepsilon : \\mathbb{Q}")
  check "tex 指數分數根號" (contains (leanToTex "x^2 + 1 / 2 ≥ Real.sqrt x")
    "x^{2} + \\frac{1}{2} \\ge \\sqrt{x}")
  check "tex lambda" (leanToTex "fun x => x + 1" == "\\lambda x \\mapsto x + 1")
  check "tex 下標" (leanToTex "a₁ + bₙ" == "a_{1} + b_{n}")
  check "tex goal aligned" (contains (leanToTex "h : x > 0\n⊢ x + 1 > 1")
    "aligned")
  -- v0.2 頁面：高亮 overlay、大綱、摺疊、dirty、快捷鍵
  let page := renderLeanbookPage doc "" "" "" none
  check "v0.2 高亮 overlay" (contains page "code-hl" && contains page "highlightLean")
  check "v0.2 文件大綱" (contains page "文件大綱" && contains page "#cell-1")
  check "v0.2 摺疊與 dirty" (contains page "foldCell" && contains page "dirty-2")
  check "v0.2 快捷鍵" (contains page "leanbook-focus")
  -- ipynb round-trip
  let ipynb := exportIpynb doc
  check "ipynb nbformat" (contains ipynb "\"nbformat\": 4")
  match importIpynb ipynb with
  | .error e => check s!"ipynb round-trip（{e}）" false
  | .ok back =>
    check "ipynb round-trip cell 數" (back.cells.size == 5)
    check "ipynb round-trip mermaid 保留"
      (contains back.cells[0]!.source "```mermaid")
  -- v0.3 匯出與自訂 TeX 對照表
  check "exportLean 註解與 code" (contains (exportLean doc) "/-" &&
    contains (exportLean doc) "def square")
  check "exportMarkdown fence" (contains (exportMarkdown doc) "```lean" &&
    contains (exportMarkdown doc) "```mermaid")
  check "exportHtml 靜態頁" (contains (exportHtml doc) "<title>leanbook</title>" &&
    contains (exportHtml doc) "mermaid" && contains (exportHtml doc) "katex")
  check "tex 自訂對照" (leanToTexWith [("MyType", "\\mathcal{M}")]
    "∀ x : MyType, x = x" == "\\forall x : \\mathcal{M}, x = x")
  check "tex 指令解析" (texDirectivesOf "%% tex: MyType = \\mathcal{M}" ==
    [("MyType", "\\mathcal{M}")])
  -- 逐行解說
  check "lineNoteOf 行尾標註" (lineNoteOf ["theorem foo : True := trivial  --@ 證明平凡"] 0 ==
    ("theorem foo : True := trivial", "證明平凡"))
  check "lineNoteOf 上一行標註" (lineNoteOf ["--@ 這是解說", "def x := 1"] 1 ==
    ("def x := 1", "這是解說"))
  let tipDoc : ColabDoc :=
    { cells := #[{ id := 1, kind := .code, source := "def x := 1  --@ 定義 x" }] }
  check "exportHtml 逐行 data-tip" (contains (exportHtml tipDoc) "data-tip=\"定義 x\"")
  check "頁面逐行解說面板" (contains page "line-explain" &&
    contains page "autoExplain")
  check "looksMath 數學敘述" (looksMath "∀ ε : Rat, 0 < ε → ∃ δ : Rat, 0 < δ")
  check "looksMath 定理敘述" (looksMath "theorem sas {A B C : Point} : TriCong A B C")
  check "looksMath 程式碼" (!looksMath "IO.println s!\"hello\"")
  check "looksMath 訓練迴圈" (!looksMath "let mut params := cfg.initParams 7")
  -- assemble
  let mkCell (id : Nat) (kind : CellKind) (source : String) : ColabCell :=
    { id := id, kind := kind, source := source }
  let docA : ColabDoc := { cells := #[
      mkCell 1 .code "import Lean\ndef x := 1",
      mkCell 2 .markdown "說明",
      mkCell 3 .code "import Lean\n#eval x"], nextId := 4 }
  let a := assemble docA 2
  check "assemble import hoist 去重"
    ((a.text.splitOn "import Lean").length == 2 && a.text.startsWith "import Lean")
  check "assemble marker" (contains a.text "%%LEANBOOK_CELL_3%%")
  -- prefix-rerun 真實執行
  let docRun : ColabDoc := { cells := #[
      mkCell 1 .code "def answer := 42",
      mkCell 2 .code "#eval answer"], nextId := 3 }
  let ran ← runCells docRun 1 root
  check "prefix-rerun 輸出" (contains ran.cells[1]!.outText "42")
  -- kernel session 真實執行（狀態跨 cell、錯誤不污染）
  let session ← KernelSession.create root kernelBin
  match ← session.execCell "def kanswer : Nat := 40 + 2" with
  | .error e => check s!"kernel 啟動（{e}）" false
  | .ok r1 =>
    check "kernel def" r1.ok
    match ← session.execCell "#eval kanswer" with
    | .error e => check s!"kernel 第二 cell（{e}）" false
    | .ok r2 => check "kernel 狀態跨 cell" (r2.ok && contains r2.outText "42")
    match ← session.execCell "#eval undefinedNameXYZ" with
    | .error e => check s!"kernel 錯誤 cell（{e}）" false
    | .ok r3 => check "kernel 錯誤回報" (!r3.ok && contains r3.errText "undefinedNameXYZ")
    match ← session.execCell "#eval kanswer + 1" with
    | .error e => check s!"kernel 錯誤後續跑（{e}）" false
    | .ok r4 => check "kernel 錯誤不污染狀態" (r4.ok && contains r4.outText "43")
  session.shutdown
  let t ← total.get
  let f ← failed.get
  IO.println s!"{t - f}/{t} PASS"
  return if f == 0 then 0 else 1
