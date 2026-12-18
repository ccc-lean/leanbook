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

private def leanbookCss : String := "
:root{--fg:#1a1a2e;--muted:#6b7280;--accent:#4C72B0;--border:#e5e7eb;--bg:#fff;--side:#f7f8fa;--err:#b91c1c;--errbg:#fef2f2}
*{box-sizing:border-box}body{margin:0;font-family:-apple-system,'Segoe UI','Noto Sans TC',sans-serif;color:var(--fg);background:var(--bg)}
.nb-wrap{max-width:920px;margin:0 auto;padding:20px 24px 80px}
.nb-toolbar{position:sticky;top:0;background:var(--bg);border-bottom:1px solid var(--border);padding:10px 0;display:flex;gap:8px;flex-wrap:wrap;align-items:center;z-index:10}
.nb-toolbar .sp{flex:1}
button,.nb-btn{background:var(--accent);color:#fff;border:none;border-radius:6px;padding:7px 14px;font-size:.92rem;cursor:pointer;text-decoration:none}
button.ghost{background:#fff;color:var(--fg);border:1px solid var(--border)}
button:hover,.nb-btn:hover{filter:brightness(1.1)}
.nb-toolbar input[type=text]{padding:7px 10px;border:1px solid var(--border);border-radius:6px;font-size:.92rem;width:260px}
.cell{border:1px solid var(--border);border-radius:8px;margin:16px 0;overflow:hidden}
.cell-head{display:flex;gap:6px;align-items:center;background:var(--side);padding:6px 10px;border-bottom:1px solid var(--border)}
.cell-head .kind{font-size:.82rem;color:var(--muted);font-weight:600;margin-right:auto}
.cell-head button{padding:3px 10px;font-size:.85rem}
.cell textarea{width:100%;border:none;outline:none;resize:vertical;padding:12px 14px;font-size:.95rem;line-height:1.55}
.cell textarea.code{font-family:ui-monospace,'SF Mono',Menlo,Consolas,monospace;background:#fbfbfc}
.cell .preview{padding:6px 18px;cursor:text}
.cell .preview:empty::after{content:'（空白 markdown，點「編輯」撰寫）';color:var(--muted)}
.out{border-top:1px dashed var(--border);padding:10px 14px;background:#fff}
.out pre{margin:0;white-space:pre-wrap;font-family:ui-monospace,Menlo,Consolas,monospace;font-size:.9rem}
.out.err{background:var(--errbg);color:var(--err)}
.out svg{max-width:100%;height:auto}
.math.display{text-align:center;margin:14px 0;overflow-x:auto}
.nb-code{background:#f3f4f6;border-radius:8px;padding:12px 14px;overflow-x:auto}
.nb-table-wrap{overflow-x:auto}.nb-table{border-collapse:collapse}
.nb-table th,.nb-table td{border:1px solid var(--border);padding:6px 12px}
code{background:#f3f4f6;padding:1px 5px;border-radius:4px}
blockquote{border-left:3px solid var(--border);margin:10px 0;padding:2px 14px;color:var(--muted)}
.msg{background:#ecfdf5;border:1px solid #a7f3d0;border-radius:6px;padding:8px 12px;margin:12px 0}
.nb-layout{display:flex;gap:20px;align-items:flex-start;max-width:1280px;margin:0 auto;padding:0 24px}
.nb-layout .nb-wrap{flex:1;min-width:0;padding:20px 0 80px}
#tex-panel{width:340px;flex:none;position:sticky;top:20px;margin-top:20px;border:1px solid var(--border);border-radius:8px;background:var(--side);padding:14px}
#tex-panel h3{margin:0 0 8px;font-size:.95rem}
#tex-panel .hint{color:var(--muted);font-size:.85rem;line-height:1.5}
#tex-render{overflow-x:auto;padding:10px 4px;font-size:1.05rem}
#tex-source{white-space:pre-wrap;word-break:break-all;background:#fff;border:1px solid var(--border);border-radius:6px;padding:8px;font-family:ui-monospace,Menlo,monospace;font-size:.82rem}
#tex-panel .row{display:flex;gap:8px;margin-top:10px;flex-wrap:wrap}
.mermaid{text-align:center;margin:14px 0;overflow-x:auto}
@media(max-width:900px){.nb-layout{flex-direction:column}#tex-panel{width:auto;position:static}}
"

private def leanbookJs : String := "
function leanbookSaveScroll(submitter){
  try{
    sessionStorage.setItem('leanbook-scroll',window.scrollY);
    var a=document.activeElement;
    if(a&&a.id)sessionStorage.setItem('leanbook-focus',a.id);
    else sessionStorage.removeItem('leanbook-focus');
    if(submitter&&submitter.value)
      sessionStorage.setItem('leanbook-action',submitter.value);
    else sessionStorage.removeItem('leanbook-action');
    var editing=[];
    document.querySelectorAll('textarea[id^=src-]').forEach(function(ta){
      var pv=document.getElementById('pv-'+ta.id.slice(4));
      if(pv&&ta.style.display!=='none')editing.push(ta.id.slice(4));
    });
    sessionStorage.setItem('leanbook-editing',editing.join(','));
  }catch(e){}
}
function leanbookRestoreScroll(){
  try{
    var ed=sessionStorage.getItem('leanbook-editing');
    if(ed){ed.split(',').forEach(function(id){
      if(!id)return;
      var ta=document.getElementById('src-'+id),pv=document.getElementById('pv-'+id);
      if(ta&&pv){ta.style.display='block';pv.style.display='none';}
    });}
    var y=sessionStorage.getItem('leanbook-scroll');
    if(y!==null)window.scrollTo(0,parseFloat(y));
    var fid=sessionStorage.getItem('leanbook-focus'),el=null;
    if(fid)el=document.getElementById(fid);
    if(!el){
      var act=sessionStorage.getItem('leanbook-action');
      if(act)el=document.querySelector(
        'button[name=action][value=\"'+act.replace(/\"/g,'')+'\"]');
    }
    if(el&&el.focus)el.focus({preventScroll:true});
  }catch(e){}
}
document.addEventListener('submit',function(e){
  leanbookSaveScroll(e.submitter);
},true);
function toggleEdit(id){
  var ta=document.getElementById('src-'+id),pv=document.getElementById('pv-'+id);
  if(!ta||!pv)return;
  var editing=ta.style.display!=='none';
  ta.style.display=editing?'none':'block';
  pv.style.display=editing?'block':'none';
  if(!editing)ta.focus();
}
function importFile(input){
  var f=input.files[0];if(!f)return;
  var r=new FileReader();
  r.onload=function(){
    document.getElementById('import-data').value=r.result;
    document.getElementById('import-name').value=f.name;
    input.form.requestSubmit(document.getElementById('import-btn'));
  };
  r.readAsText(f);
}
leanbookRestoreScroll();
requestAnimationFrame(leanbookRestoreScroll);
document.addEventListener('DOMContentLoaded',function(){
  if(window.renderMathInElement){
    renderMathInElement(document.body,{delimiters:[
      {left:'\\\\[',right:'\\\\]',display:true},
      {left:'\\\\(',right:'\\\\)',display:false}],throwOnError:false});
    leanbookRestoreScroll();
  }
});
// Mermaid 渲染（離線或語法錯誤時保留原始碼）
document.addEventListener('DOMContentLoaded',function(){
  if(window.mermaid){
    try{
      mermaid.initialize({startOnLoad:false,securityLevel:'strict'});
      var p=mermaid.run({querySelector:'.mermaid'});
      if(p&&p.catch)p.catch(function(e){console.warn('mermaid',e);});
    }catch(e){console.warn('mermaid',e);}
  }
});
// 框選 code → TeX 面板
var texTimer=null,lastTexSel='';
function showTex(tex,cellId){
  var render=document.getElementById('tex-render');
  var source=document.getElementById('tex-source');
  var data=document.getElementById('tex-data');
  var copy=document.getElementById('tex-copy');
  var insert=document.getElementById('tex-insert');
  if(!render)return;
  data.value=tex;
  source.textContent=tex;
  source.style.display='block';
  copy.style.display='';
  insert.style.display='';
  insert.value='inserttex:'+cellId;
  if(window.katex){
    try{katex.render(tex,render,{displayMode:true,throwOnError:false});}
    catch(e){render.textContent=tex;}
  }else{render.textContent=tex;}
}
function copyTex(){
  var data=document.getElementById('tex-data');
  if(data&&navigator.clipboard)navigator.clipboard.writeText(data.value);
}
function checkSelection(){
  var ta=document.activeElement;
  if(!ta||ta.tagName!=='TEXTAREA'||!ta.classList.contains('code'))return;
  if(ta.selectionStart===ta.selectionEnd)return;
  var sel=ta.value.substring(ta.selectionStart,ta.selectionEnd).trim();
  if(!sel||sel===lastTexSel)return;
  lastTexSel=sel;
  var cellId=ta.id.replace('src-','');
  clearTimeout(texTimer);
  texTimer=setTimeout(function(){
    fetch('/api/tex',{method:'POST',
      headers:{'Content-Type':'application/x-www-form-urlencoded'},
      body:'text='+encodeURIComponent(sel)})
    .then(function(r){return r.json();})
    .then(function(j){if(j.tex)showTex(j.tex,cellId);})
    .catch(function(e){console.warn('tex',e);});
  },250);
}
document.addEventListener('mouseup',checkSelection);
document.addEventListener('keyup',function(e){
  if(e.shiftKey||e.key==='Shift')checkSelection();
});
// Unicode 輸入：\\名稱 + Tab
var unicodeMap={forall:'∀',exists:'∃',alpha:'α',beta:'β',gamma:'γ',delta:'δ',
epsilon:'ε',theta:'θ',lambda:'λ',mu:'μ',pi:'π',sigma:'σ',tau:'τ',phi:'φ',
omega:'ω',Gamma:'Γ',Delta:'Δ',Lambda:'Λ',Sigma:'Σ',Omega:'Ω',to:'→',
leftarrow:'←',iff:'↔',Rightarrow:'⇒',mapsto:'↦',and:'∧',or:'∨',not:'¬',
in:'∈',notin:'∉',subseteq:'⊆',subset:'⊂',cap:'∩',cup:'∪',emptyset:'∅',
le:'≤',ge:'≥',ne:'≠',approx:'≈',equiv:'≡',vdash:'⊢',bot:'⊥',top:'⊤',
circ:'∘',cdot:'·',times:'×',pm:'±',mid:'∣',langle:'⟨',rangle:'⟩',
sum:'∑',prod:'∏',int:'∫',sqrt:'√',infty:'∞',partial:'∂',nabla:'∇',
oplus:'⊕',otimes:'⊗',ell:'ℓ',N:'ℕ',Z:'ℤ',Q:'ℚ',R:'ℝ',C:'ℂ'};
document.addEventListener('keydown',function(e){
  if(e.key!=='Tab')return;
  var ta=document.activeElement;
  if(!ta||ta.tagName!=='TEXTAREA')return;
  var before=ta.value.substring(0,ta.selectionStart);
  var m=before.match(/\\\\([A-Za-z]+)$/);
  if(!m||!unicodeMap[m[1]])return;
  e.preventDefault();
  var start=ta.selectionStart-m[0].length;
  ta.setRangeText(unicodeMap[m[1]],start,ta.selectionStart,'end');
  ta.dispatchEvent(new Event('input',{bubbles:true}));
});
"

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
      match extractRplotHtml rest with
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
    else if (extractRplotHtml c.outText).isSome then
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
         | some n => s!" [{n}]" | none => "")
     | .markdown => "Markdown / TeX") ++ "</span>" ++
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
      s!"<textarea class=\"code\" id=\"src-{c.id}\" name=\"src_{c.id}\" rows=\"{rows}\" spellcheck=\"false\">{escapeHtml c.source}</textarea>"
    | .markdown =>
      s!"<div class=\"preview\" id=\"pv-{c.id}\" ondblclick=\"toggleEdit({c.id})\">{renderMarkdownTex c.source}</div>" ++
      s!"<textarea id=\"src-{c.id}\" name=\"src_{c.id}\" rows=\"{rows}\" style=\"display:none\" spellcheck=\"false\">{escapeHtml c.source}</textarea>"
  "<section class=\"cell\">" ++ head ++ body ++ renderOutput c ++ "</section>"


/-- 框選轉 TeX 面板（右側 sticky；JS 框選 code 後填入）。 -/
private def texPanelHtml : String :=
  "<aside id=\"tex-panel\"><h3>框選 → TeX</h3>" ++
  "<div class=\"hint\">在 code cell 框選一段 Lean（定理敘述、型別、表達式），" ++
  "這裡會顯示對應的數學 TeX。輸入 <code>\\forall</code> 後按 Tab 可轉成 ∀。</div>" ++
  "<div id=\"tex-render\"></div>" ++
  "<pre id=\"tex-source\" style=\"display:none\"></pre>" ++
  "<input type=\"hidden\" id=\"tex-data\" name=\"tex_data\" value=\"\">" ++
  "<div class=\"row\">" ++
  "<button type=\"button\" class=\"ghost\" id=\"tex-copy\" style=\"display:none\" onclick=\"copyTex()\">複製 TeX</button>" ++
  "<button class=\"ghost\" id=\"tex-insert\" name=\"action\" value=\"inserttex:0\" style=\"display:none\">插入 Markdown cell</button>" ++
  "</div></aside>"

/-- 整頁 HTML（KaTeX 經 CDN，離線時顯示原始 TeX）。 -/
def renderLeanbookPage (doc : ColabDoc) (path : String) (msg : String := "")
    (kernelStatus : String := "") (browseBase : Option String := none) : String :=
  let msgHtml := if msg.isEmpty then ""
    else "<div class=\"msg\">" ++ escapeHtml msg ++ "</div>"
  "<!DOCTYPE html>\n<html lang=\"zh-Hant\"><head><meta charset=\"utf-8\">" ++
  "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">" ++
  "<title>leanbook</title>" ++
  "<link rel=\"stylesheet\" href=\"https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.css\">" ++
  "<script defer src=\"https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.js\"></script>" ++
  "<script defer src=\"https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/contrib/auto-render.min.js\"></script>" ++
  "<script defer src=\"https://cdn.jsdelivr.net/npm/mermaid@10.9.3/dist/mermaid.min.js\"></script>" ++
  s!"<style>{leanbookCss}</style></head><body>" ++
  "<form method=\"post\" action=\"/\"><div class=\"nb-layout\"><div class=\"nb-wrap\">" ++
  "<div class=\"nb-toolbar\"><strong>leanbook</strong>" ++
  (if browseBase.isSome then
    "<a class=\"nb-btn\" href=\"/browse\" style=\"text-decoration:none\">目錄</a>"
  else "") ++
  "<button name=\"action\" value=\"runall\">▶▶ 全部執行</button>" ++
  "<button name=\"action\" value=\"addcode:0\" class=\"ghost\">+ Code</button>" ++
  "<button name=\"action\" value=\"addmd:0\" class=\"ghost\">+ Markdown</button>" ++
  "<button name=\"action\" value=\"clear\" class=\"ghost\">清除輸出</button>" ++
  "<button name=\"action\" value=\"restart\" class=\"ghost\" title=\"狀態清空\">重啟 kernel</button>" ++
  "<button name=\"action\" value=\"interrupt\" class=\"ghost\" title=\"中斷目前執行（下次執行自動恢復狀態）\">中斷</button>" ++
  (if kernelStatus.isEmpty then "" else
    "<span style=\"color:var(--muted);font-size:.85rem\">" ++
    escapeHtml kernelStatus ++ "</span>") ++
  "<span class=\"sp\"></span>" ++
  s!"<input type=\"text\" name=\"path\" value=\"{escapeHtml path}\" placeholder=\"檔案路徑 .ipynb\">" ++
  "<button name=\"action\" value=\"save\" class=\"ghost\">儲存</button>" ++
  "<button name=\"action\" value=\"open\" class=\"ghost\">開啟</button>" ++
  "<a class=\"nb-btn\" href=\"/export.ipynb\">匯出 .ipynb</a>" ++
  "<label class=\"nb-btn\">匯入<input type=\"file\" accept=\".ipynb\" style=\"display:none\" onchange=\"importFile(this)\"></label>" ++
  "<input type=\"hidden\" id=\"import-data\" name=\"import_data\" value=\"\">" ++
  "<input type=\"hidden\" id=\"import-name\" name=\"import_name\" value=\"\">" ++
  "<button id=\"import-btn\" name=\"action\" value=\"import\" style=\"display:none\"></button>" ++
  "</div>" ++ msgHtml ++
  "".intercalate (doc.cells.map renderCell).toList ++
  "</div>" ++ texPanelHtml ++ "</div></form>" ++
  s!"<script>{leanbookJs}</script></body></html>"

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
    if c.kind == .code then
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
    if cell.kind != .code then return (doc, "")
    match ← session.execCell cell.source with
    | .ok r => return (applyKernelResult doc idx r, "")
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
      if d.cells[i]!.kind == .code then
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

private def pageReply (st : ServerState) (msg : String := "") : IO Reply := do
  let (doc, p) ← st.doc.get
  match doc with
  | some d =>
    return htmlReply (renderLeanbookPage d p msg
      (← st.session.status) (← st.browseDir.get))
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
    let (doc', msg) ← runCellKernel st.session doc (idxOf doc argId) st.root
    st.doc.set (some doc', path); pageReply st msg
  | "runall" =>
    let (doc', msg) ← runAllKernel st.session doc st.root
    st.doc.set (some doc', path); pageReply st msg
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
          pure (jsonReply (Json.mkObj
            [("tex", Json.str (leanToTex text))]).compress)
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
