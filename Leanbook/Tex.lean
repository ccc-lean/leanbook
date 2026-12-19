/-! # Leanbook.Tex：Lean 寫法 → 數學 TeX（語法層轉換）

框選一段 Lean（定理敘述、型別、表達式）時，把它翻成數學式 TeX：
符號（∀→\forall 等）、型別名（Nat→\mathbb{N}）、希臘字母、上下標、
簡單分數與根號、定理敘述去殼（去掉 `theorem 名稱` 與證明部分）。

誠實限制：這是語法層啟發式轉換，不是語意理解；自訂 notation 與
macro 展開後的型別不會自動變成漂亮的數學式。純函數，附單元測試。 -/
namespace Leanbook

/-- 去掉前後空白。 -/
private def trimT (s : String) : String := s.trimAscii.toString

/-- 字元是否為識別字組成（英數、底線、撇號、點；希臘字母另外處理）。 -/
private def isIdentChar (c : Char) : Bool :=
  c.isAlpha || c.isDigit || c == '_' || c == '\'' || c == '.'

private def greekTex : Char → Option String
  | 'α' => some "\\alpha" | 'β' => some "\\beta" | 'γ' => some "\\gamma"
  | 'δ' => some "\\delta" | 'ε' => some "\\varepsilon" | 'ζ' => some "\\zeta"
  | 'η' => some "\\eta" | 'θ' => some "\\theta" | 'ι' => some "\\iota"
  | 'κ' => some "\\kappa" | 'λ' => some "\\lambda" | 'μ' => some "\\mu"
  | 'ν' => some "\\nu" | 'ξ' => some "\\xi" | 'π' => some "\\pi"
  | 'ρ' => some "\\rho" | 'σ' => some "\\sigma" | 'τ' => some "\\tau"
  | 'υ' => some "\\upsilon" | 'φ' => some "\\varphi" | 'χ' => some "\\chi"
  | 'ψ' => some "\\psi" | 'ω' => some "\\omega"
  | 'Γ' => some "\\Gamma" | 'Δ' => some "\\Delta" | 'Θ' => some "\\Theta"
  | 'Λ' => some "\\Lambda" | 'Ξ' => some "\\Xi" | 'Π' => some "\\Pi"
  | 'Σ' => some "\\Sigma" | 'Φ' => some "\\Phi" | 'Ψ' => some "\\Psi"
  | 'Ω' => some "\\Omega"
  | _ => none

private def symbolTex : Char → Option String
  | '∀' => some "\\forall" | '∃' => some "\\exists"
  | '→' => some "\\to" | '←' => some "\\leftarrow"
  | '↔' => some "\\iff" | '⇒' => some "\\Rightarrow"
  | '⇐' => some "\\Leftarrow" | '⟹' => some "\\Longrightarrow"
  | '↦' => some "\\mapsto"
  | '∧' => some "\\land" | '∨' => some "\\lor" | '¬' => some "\\neg"
  | '∈' => some "\\in" | '∉' => some "\\notin"
  | '⊆' => some "\\subseteq" | '⊂' => some "\\subset"
  | '∩' => some "\\cap" | '∪' => some "\\cup" | '∅' => some "\\emptyset"
  | '≤' => some "\\le" | '≥' => some "\\ge" | '≠' => some "\\ne"
  | '≈' => some "\\approx" | '≡' => some "\\equiv" | '≃' => some "\\simeq"
  | '⊢' => some "\\vdash" | '⊥' => some "\\bot" | '⊤' => some "\\top"
  | '∘' => some "\\circ" | '·' => some "\\cdot" | '×' => some "\\times"
  | '÷' => some "\\div" | '±' => some "\\pm" | '∣' => some "\\mid"
  | '∥' => some "\\|" | '⟨' => some "\\langle" | '⟩' => some "\\rangle"
  | '⌊' => some "\\lfloor" | '⌋' => some "\\rfloor"
  | '⌈' => some "\\lceil" | '⌉' => some "\\rceil"
  | '∑' => some "\\sum" | '∏' => some "\\prod" | '∫' => some "\\int"
  | '√' => some "\\sqrt" | '∞' => some "\\infty"
  | '∂' => some "\\partial" | '∇' => some "\\nabla"
  | '⊕' => some "\\oplus" | '⊗' => some "\\otimes"
  | '↑' => some "\\uparrow" | '↓' => some "\\downarrow"
  | 'ℓ' => some "\\ell" | '′' => some "'"
  | 'ℕ' => some "\\mathbb{N}" | 'ℤ' => some "\\mathbb{Z}"
  | 'ℚ' => some "\\mathbb{Q}" | 'ℝ' => some "\\mathbb{R}"
  | 'ℂ' => some "\\mathbb{C}"
  | _ => none

private def subscriptTex : Char → Option Char
  | '₀' => some '0' | '₁' => some '1' | '₂' => some '2' | '₃' => some '3'
  | '₄' => some '4' | '₅' => some '5' | '₆' => some '6' | '₇' => some '7'
  | '₈' => some '8' | '₉' => some '9' | 'ₐ' => some 'a' | 'ₑ' => some 'e'
  | 'ₕ' => some 'h' | 'ᵢ' => some 'i' | 'ⱼ' => some 'j' | 'ₖ' => some 'k'
  | 'ₗ' => some 'l' | 'ₘ' => some 'm' | 'ₙ' => some 'n' | 'ₒ' => some 'o'
  | 'ₚ' => some 'p' | 'ᵣ' => some 'r' | 'ₛ' => some 's' | 'ₜ' => some 't'
  | 'ᵤ' => some 'u' | 'ᵥ' => some 'v' | 'ₓ' => some 'x' | '₊' => some '+'
  | '₋' => some '-'
  | _ => none

private def superscriptTex : Char → Option Char
  | '⁰' => some '0' | '¹' => some '1' | '²' => some '2' | '³' => some '3'
  | '⁴' => some '4' | '⁵' => some '5' | '⁶' => some '6' | '⁷' => some '7'
  | '⁸' => some '8' | '⁹' => some '9' | '⁺' => some '+' | '⁻' => some '-'
  | 'ⁿ' => some 'n' | 'ⁱ' => some 'i'
  | _ => none

/-- 識別字 → TeX：已知型別名、關鍵字、下標慣例、點號名稱。 -/
private def identTex (name : String) : String :=
  match name with
  | "Nat" => "\\mathbb{N}"
  | "Int" => "\\mathbb{Z}"
  | "Rat" => "\\mathbb{Q}"
  | "Real" => "\\mathbb{R}"
  | "Complex" => "\\mathbb{C}"
  | "Bool" => "\\mathbb{B}"
  | "Prop" => "\\mathrm{Prop}"
  | "Type" => "\\mathrm{Type}"
  | "Sort" => "\\mathrm{Sort}"
  | "True" => "\\top"
  | "False" => "\\bot"
  | "fun" => "\\lambda"
  | "forall" => "\\forall"
  | "exists" => "\\exists"
  | "List" => "\\mathrm{List}"
  | "Array" => "\\mathrm{Array}"
  | "Option" => "\\mathrm{Option}"
  | "String" => "\\mathrm{String}"
  | _ =>
    if name.contains '.' then
      "\\mathrm{" ++ name.replace "_" "\\_" ++ "}"
    else
      match name.splitOn "_" with
      | [base, sub] =>
        if sub.length ≤ 2 && !base.isEmpty then
          base ++ "_{" ++ sub ++ "}"
        else name.replace "_" "\\_"
      | _ => name.replace "_" "\\_"

/-- 取下一個原子（括號群組 / 識別字 / 數字 / 單字元），回傳其 TeX 與剩餘字元。
    供 `^`、`Real.sqrt` 等需要包住下一個原子的場合。 -/
private partial def takeAtomTex (cs : List Char) : String × List Char :=
  match cs with
  | [] => ("", [])
  | ' ' :: rest => takeAtomTex rest
  | '(' :: rest =>
    let (inner, rest') := takeParen rest 1 []
    -- 括號內只做型別名與常見符號的簡單替換（完整轉換由主掃描負責外層）
    (inner.replace "Nat" "\\mathbb{N}" |>.replace "Real" "\\mathbb{R}"
      |>.replace "Int" "\\mathbb{Z}" |>.replace "∀" "\\forall"
      |>.replace "∃" "\\exists" |>.replace "→" "\\to", rest')
  | c :: rest =>
    if isIdentChar c then
      let (name, rest') := spanIdent (c :: rest) []
      (identTex name, rest')
    else if c.isDigit then
      let (num, rest') := spanDigit (c :: rest) []
      (num, rest')
    else
      (String.ofList [c], rest)
where
  spanIdent : List Char → List Char → String × List Char
    | [], acc => (String.ofList acc.reverse, [])
    | c :: rest, acc =>
      if isIdentChar c then spanIdent rest (c :: acc)
      else (String.ofList acc.reverse, c :: rest)
  spanDigit : List Char → List Char → String × List Char
    | [], acc => (String.ofList acc.reverse, [])
    | c :: rest, acc =>
      if c.isDigit || c == '.' then spanDigit rest (c :: acc)
      else (String.ofList acc.reverse, c :: rest)
  takeParen : List Char → Nat → List Char → String × List Char
    | [], _, acc => (String.ofList acc.reverse, [])
    | ')' :: rest, 1, acc => (String.ofList acc.reverse, rest)
    | ')' :: rest, n + 1, acc => takeParen rest n (')' :: acc)
    | '(' :: rest, n, acc => takeParen rest (n + 1) ('(' :: acc)
    | c :: rest, n, acc => takeParen rest n (c :: acc)

/-- 主掃描：字元串列 → TeX token 串列（保留空白 token 供後處理）。 -/
private partial def scanTex (cs : List Char) (seenFun : Bool) : List String :=
  match cs with
  | [] => []
  | ' ' :: rest => " " :: scanTex rest seenFun
  | '\t' :: rest => " " :: scanTex rest seenFun
  | '\n' :: rest => " " :: scanTex rest seenFun
  | '-' :: '-' :: rest =>
    -- 行註解：跳到行尾
    scanTex (rest.dropWhile (· != '\n')) seenFun
  | '=' :: '>' :: rest =>
    (if seenFun then "\\mapsto" else "\\Rightarrow") :: scanTex rest false
  | ':' :: '=' :: rest => ":=" :: scanTex rest seenFun
  | '<' :: '=' :: rest => "\\le" :: scanTex rest seenFun
  | '>' :: '=' :: rest => "\\ge" :: scanTex rest seenFun
  | '!' :: '=' :: rest => "\\ne" :: scanTex rest seenFun
  | '-' :: '>' :: rest => "\\to" :: scanTex rest seenFun
  | '<' :: '-' :: rest => "\\leftarrow" :: scanTex rest seenFun
  | '^' :: rest =>
    let (atom, rest') := takeAtomTex rest
    ("^{" ++ atom ++ "}") :: scanTex rest' seenFun
  | '{' :: rest => "\\{" :: scanTex rest seenFun
  | '}' :: rest => "\\}" :: scanTex rest seenFun
  | '%' :: rest => "\\%" :: scanTex rest seenFun
  | '$' :: rest => "\\$" :: scanTex rest seenFun
  | '#' :: rest => "\\#" :: scanTex rest seenFun
  | '&' :: rest => "\\&" :: scanTex rest seenFun
  | '_' :: rest => "\\_" :: scanTex rest seenFun
  | '~' :: rest => "\\sim" :: scanTex rest seenFun
  | '|' :: rest => "\\mid" :: scanTex rest seenFun
  | c :: rest =>
    match greekTex c, symbolTex c, subscriptTex c, superscriptTex c with
    | some t, _, _, _ => t :: scanTex rest seenFun
    | _, some t, _, _ => t :: scanTex rest seenFun
    | _, _, some d, _ =>
      -- 連續下標合併
      let (ds, rest') := collectSub rest [d]
      ("_{" ++ String.ofList ds ++ "}") :: scanTex rest' seenFun
    | _, _, _, some d =>
      let (ds, rest') := collectSup rest [d]
      ("^{" ++ String.ofList ds ++ "}") :: scanTex rest' seenFun
    | none, none, none, none =>
      if isIdentChar c && !c.isDigit then
        let (name, rest') := spanName (c :: rest) []
        if name == "Real.sqrt" || name == "sqrt" then
          let (atom, rest'') := takeAtomTex rest'
          ("\\sqrt{" ++ atom ++ "}") :: scanTex rest'' seenFun
        else
          identTex name :: scanTex rest' (seenFun || name == "fun")
      else if c.isDigit then
        let (num, rest') := spanNum (c :: rest) []
        num :: scanTex rest' seenFun
      else
        String.ofList [c] :: scanTex rest seenFun
where
  spanName : List Char → List Char → String × List Char
    | [], acc => (String.ofList acc.reverse, [])
    | c :: rest, acc =>
      if isIdentChar c then spanName rest (c :: acc)
      else (String.ofList acc.reverse, c :: rest)
  spanNum : List Char → List Char → String × List Char
    | [], acc => (String.ofList acc.reverse, [])
    | c :: rest, acc =>
      if c.isDigit then spanNum rest (c :: acc)
      else (String.ofList acc.reverse, c :: rest)
  collectSub : List Char → List Char → List Char × List Char
    | [], acc => (acc.reverse, [])
    | c :: rest, acc =>
      match subscriptTex c with
      | some d => collectSub rest (d :: acc)
      | none => (acc.reverse, c :: rest)
  collectSup : List Char → List Char → List Char × List Char
    | [], acc => (acc.reverse, [])
    | c :: rest, acc =>
      match superscriptTex c with
      | some d => collectSup rest (d :: acc)
      | none => (acc.reverse, c :: rest)

/-- token 是否為簡單原子（可作分數分子/分母）。 -/
private def isSimpleAtom (t : String) : Bool :=
  !t.isEmpty && t.length ≤ 20 &&
    (t.toList.all fun c => c.isAlpha || c.isDigit || c == '{' || c == '}' ||
      c == '\\' || c == '_' || c == '\'')

/-- 後處理：簡單分數 `a / b` → `\frac{a}{b}`；壓掉多餘空白。 -/
private partial def fracPass : List String → List String
  | [] => []
  | [t] => [t]
  | a :: " " :: "/" :: " " :: b :: rest =>
    if isSimpleAtom a && isSimpleAtom b then
      ("\\frac{" ++ a ++ "}{" ++ b ++ "}") :: fracPass rest
    else a :: fracPass (" " :: "/" :: " " :: b :: rest)
  | a :: "/" :: b :: rest =>
    if isSimpleAtom a && isSimpleAtom b then
      ("\\frac{" ++ a ++ "}{" ++ b ++ "}") :: fracPass rest
    else a :: fracPass ("/" :: b :: rest)
  | t :: rest => t :: fracPass rest

private def joinTokens (ts : List String) : String :=
  -- 連續空白壓成一個；TeX 指令後接字母時確保有空白分隔
  let rec go : List String → String → String
    | [], acc => acc
    | " " :: rest, acc =>
      if acc.isEmpty || acc.endsWith " " then go rest acc
      else go rest (acc ++ " ")
    | t :: rest, acc => go rest (acc ++ t)
  trimT (go ts "")

/-- 定理敘述去殼：去掉 `theorem/lemma 名稱`、`example`、`#check` 等前綴，
    以及 `:=` 之後的證明/定義部分（僅 theorem/lemma/example）。 -/
private def stripShell (s : String) : String :=
  let t := trimT s
  let cutAssign (u : String) : String :=
    match u.splitOn ":=" with
    | head :: _ => trimT head
    | [] => u
  if t.startsWith "theorem " || t.startsWith "lemma " then
    let rest := trimT ((t.dropWhile (· != ' ')).toString)
    -- rest 開頭是定理名稱，去掉第一個 token（名稱可能帶 namespace 點）
    let afterName := trimT ((rest.dropWhile (· != ' ')).toString)
    cutAssign (if afterName.isEmpty then rest else afterName)
  else if t.startsWith "example " || t == "example" then
    cutAssign (trimT (t.drop 7).toString)
  else if t.startsWith "#check " then
    trimT (t.drop 7).toString
  else if t.startsWith "#eval " then
    trimT (t.drop 6).toString
  else t

/-- Lean 原始碼片段 → 數學 TeX（不含 `$` 包裹）。
    多行 goal（含 `⊢` 行）排成 aligned 環境。 -/
partial def leanToTex (src : String) : String :=
  let t := stripShell src
  let lines := (t.splitOn "\n").map trimT |>.filter (!·.isEmpty)
  if lines.length > 1 && lines.any (·.startsWith "⊢") then
    let rows := lines.map fun line =>
      "& " ++ joinTokens (fracPass (scanTex line.toList false))
    "\\begin{aligned}\n" ++ " \\\\\n".intercalate rows ++ "\n\\end{aligned}"
  else
    joinTokens (fracPass (scanTex t.toList false))

/-- 解析自訂 TeX 對照指令：文件任一 cell 寫一行
    `%% tex: MyType = \mathcal{M}`，框選轉換時 MyType 會換成該 TeX。
    回傳 (名稱, TeX) 串列。 -/
def texDirectivesOf (src : String) : List (String × String) :=
  (src.splitOn "\n").filterMap fun line =>
    let t := trimT line
    if t.startsWith "%% tex:" then
      let rest := trimT (t.drop 7).toString
      match rest.splitOn "=" with
      | name :: tex :: more =>
        let name := trimT name
        let tex := trimT ("=".intercalate (tex :: more))
        if name.isEmpty || tex.isEmpty then none else some (name, tex)
      | _ => none
    else none

/-- 帶自訂對照表的轉換：先把自訂名稱換成 placeholder，掃描後再換回
    TeX（避免 scanner 把 `\mathcal{M}` 的括號當集合符號跳脫）。 -/
def leanToTexWith (table : List (String × String)) (src : String) : String :=
  if table.isEmpty then leanToTex src
  else
    let indexed := table.zipIdx
    let replaced := indexed.foldl (init := src) fun acc (pair, i) =>
      let placeholder := s!"\uE000{i}\uE001"
      placeholder.intercalate (acc.splitOn pair.1)
    let converted := leanToTex replaced
    indexed.foldl (init := converted) fun acc (pair, i) =>
      let placeholder := s!"\uE000{i}\uE001"
      pair.2.intercalate (acc.splitOn placeholder)

/-- 數學敘述分數（軟提示用，不是正確判斷）：符號/定理開頭/型別名
    加分，程式碼特徵扣分。分數低只提示，不擋轉換。 -/
def mathScore (src : String) : Int := Id.run do
  let mut score : Int := 0
  let has (pat : String) : Bool := (src.splitOn pat).length > 1
  for pat in ["∀", "∃", "∧", "∨", "↔", "∈", "⊆", "≤", "≥", "⊢", "∑", "∫"] do
    if has pat then score := score + 2
  for pat in ["→", "≠", "α", "β", "γ", "δ", "ε", "θ", "λ", "μ", "π", "σ", "φ", "ω"] do
    if has pat then score := score + 1
  let t := trimT src
  for kw in ["theorem ", "lemma ", "example", "axiom "] do
    if t.startsWith kw then score := score + 2
  if has ": Prop" then score := score + 2
  for ty in ["Nat", "Int", "Rat", "Real", "Complex"] do
    if has ty then score := score + 1
  for pat in ["IO.", "println", "let mut", "for ", " do", "return ", "throw ",
      "←", "mut ", "IO ", "String", "Array", "List "] do
    if has pat then score := score - 2
  return score

/-- 是否「看起來像數學式」（軟提示門檻）。 -/
def looksMath (src : String) : Bool := mathScore src >= 2


end Leanbook
