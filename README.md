# leanbook
An ipynb IDE for lean.

Markdown（含 TeX、Mermaid）與 Lean code cell 混寫的 ipynb 執行環境：
逐 cell 執行（常駐 kernel，狀態跨 cell 保留）、框選 Lean 轉數學 TeX、
Unicode 輸入、匯出/匯入 `.ipynb`。獨立 Lean 專案，零外部依賴
（web 層用 toolchain 內建 `Std.Http`），單一執行檔 `leanbook`。

由 leanai `web/notebook` 的 Colab 模式抽出強化；規劃見
[doc/roadmap.md](doc/roadmap.md)。

## 安裝

用 [rupm](https://rupm.rucloud.cc) 安裝：

```bash
rupm install lean:leanbook --bin   # 裝執行檔到 ~/.local/bin，任何目錄可打 leanbook
```

（不加 `--bin` 是把 leanbook 加成目前專案的 Lake 依賴，不是裝執行檔；
`~/.local/bin` 需在 PATH 裡。）

或從 GitHub clone：

```bash
git clone https://github.com/ccc-lean/leanbook.git
cd leanbook
lake build
```

範例 notebook 在 `examples/`：`demo.ipynb`、`minimath.ipynb`
（ε–δ 極限 + Hilbert 邏輯）、`geometry-book.ipynb`（幾何公理系統
互動電子書，含 6.5 畢氏定理 anim 動畫示範，動畫 cell 需 leanai 的
`Anim` 模組）、`irnn-gpt.ipynb`（irnn GPT 程式逐行解說）、
`prob-stat.ipynb`（機率統計教材，rstat + rplot，需 leanai 的
`RStat`/`RPlot` 模組）、`cartpole.ipynb`（小車倒立擺 canvas
動畫教材，幀錄製重播，需 leanai 的 `World` 模組，輸出已預嵌、
打開就能播）。這些外部模組不用指定 `--root`，先用 rupm
註冊全域模組即可（見下「全域模組」）。

## 建置與執行

需要 Lean `v4.37.0`（`lean-toolchain` 指定；以 minimath 為 root 時，minimath 需以同版 toolchain 建置，kernel 才能 import 其 olean）。

```bash
lake build
./.lake/build/bin/leanbook --port 8765
# 瀏覽器開啟 http://127.0.0.1:8765/
```

參數：

- `--port N`：監聽 port（只綁 127.0.0.1，預設 8765）
- `--root DIR`：cell 執行的工作目錄（Lake 專案根，cell 可 import
  該專案的 lib；預設目前目錄）。已用 rupm 註冊的全域模組不需
  `--root`，任何目錄都能 import（見下）
- `--file PATH`：開啟的 `.ipynb` 檔，或目錄（瀏覽模式，點選載入）；
  省略則用內建範例

數學呈現測試（minimath ε–δ 極限 + Hilbert 邏輯）：

```bash
./.lake/build/bin/leanbook \
  --root /Users/Shared/ccc/project/muse/lean/minimath \
  --file examples/minimath.ipynb
```

（minimath 需先在該目錄 `lake build`，cell 才能 import 其模組。）

## 全域模組（rupm 註冊，免 --root）

像 Python 的 site-packages：用 rupm 把套件的 lib 註冊成全域模組，
leanbook 啟動 kernel 前自動查 `rupm lean-path` 合併 LEAN_PATH，
notebook 在任何目錄都能直接 `import`，不用 `--root`、不用改專案
lakefile。

```bash
rupm install lean:leanai --lib RStat,RPlot,Anim,World  # 一次：clone + build + 註冊
rupm list --lib                                   # 看已註冊模組
cd 任何目錄
leanbook --file prob-stat.ipynb                   # import RStat 直接可用
```

本機專案（還沒 push、或要用本機版）直接註冊路徑：
`rupm lean-register <專案路徑> <模組...>`（加 `--no-build` 用現有
olean 不重建）。移除：`rupm remove lean:<套件> --lib`。同名模組
衝突需 `--force`。注意註冊模組的 toolchain 需與 leanbook 一致
（v4.37.0），不一致時 `rupm lean-path` 會在 stderr 警告、import
可能失敗。

## 操作

- cell 左上 ▶ 執行該 cell；上方 toolbar 只留全部執行、新增
  code/markdown cell 與 kernel 狀態，其餘（儲存/開啟/匯入、
  匯出、清除輸出、重啟/中斷 kernel）收在 ☰ popup 功能表，
  正文不被功能表擠壓。cell 標題列在捲動時 sticky 在 toolbar
  下方，長程式捲到中段也能直接按 ▶ 執行。
- **Responsive**：窄螢幕（≤900px）單欄版面，逐行解說/TeX 面板
  移到正文下方，表格/公式/Mermaid 可橫向捲動；手機（≤480px）
  再縮 toolbar 與 code 字體。
- **匯出（v0.3）**：☰ 功能表可匯出 `.ipynb`、靜態 HTML（單一檔案，
  KaTeX/Mermaid 走 CDN，讀者不需安裝 Lean）、`.lean`（markdown 變
  區塊註解、import hoist）、`.md`（TeX/Mermaid 保留、code fence）。
- **逐行解說**：滑鼠移到 code 某一行，該行高亮、右側面板顯示
  解說。作者在行尾或上一行寫 `--@ 解說` 標註；沒標註的行依
  pattern 自動說明（theorem/def/induction/simp/omega/#check 等
  初學者式解說）。匯出 HTML 時 code 逐行帶解說，hover 浮現
  解說框（同 geometry 電子書），標註不顯示在 code 裡。
- **TeX 自訂對照表（v0.3）**：任一 cell 寫一行
  `%% tex: MyType = \mathcal{M}`，框選轉換時 MyType 會換成該 TeX。
- **框選轉 TeX**：在 code cell 框選一段 Lean（定理敘述、型別、
  表達式），右側面板最上方先顯示啟發式判斷「這段看起來是/不是
  數學式」（只提示、不擋轉換），再顯示 KaTeX 渲染的數學式與
  TeX 原始碼，可複製，或一鍵插入為下方 Markdown cell
  （`$$...$$`）。
- **摘錄 cell（noexec）**：code cell 第一行寫 `-- leanbook: noexec`，
  執行/全部執行都跳過（標題顯示「Lean（摘錄，不執行）」），
  hover 逐行解說照常。教材摘錄片段（如 geometry-book 的
  Hilbert/Tarski 交錯片段）用這個標記，全部執行不會報錯。
- **Mermaid**：Markdown cell 的 ```` ```mermaid ```` 區塊渲染成圖。
- **Unicode 輸入**：輸入 `\forall`、`\alpha`、`\to`、`\in` 等後按
  Tab 轉成 ∀、α、→、∈。
- **編輯體驗（v0.2）**：code 語法高亮、Shift+Enter 執行並跳下一
  cell、Ctrl/Cmd+Enter 執行本 cell、cell 摺疊（▾ 按鈕）、文件
  大綱（markdown 標題連結）、已修改未執行提示、執行耗時顯示。
- Markdown 支援標題/粗斜/code/清單/連結/表格/引用/分隔線與
  `$...$`、`$$...$$` TeX（KaTeX CDN；離線顯示原始 TeX）。

## 執行語意

- 常駐 kernel（`leanbook --kernel` 子行程）同一 environment 增量
  elaboration，def/namespace/open 跨 cell 保留；Jupyter 語意：
  改前面的 cell 不自動失效後面狀態。Lean 的 def 是永久宣告、
  不能像 Python 覆蓋，單一 cell 重跑撞到 `already been declared`
  時，leanbook 自動重啟 kernel、重播前面的 cell、再執行這一格
  （頁面會顯示提示），接近 Colab「改了重跑」的體驗；「全部
  執行」一樣先重啟 kernel 回到乾淨狀態。
- cell 新增 import 時自動以擴充 import 集重啟 kernel 並重播已執行
  cell（`#eval` 副作用會再跑一次）。
- 中斷或 120 秒逾時會殺掉 kernel，下次執行自動重啟並重播恢復。
- kernel 無法啟動時退回 prefix-rerun（串接前綴 cell 跑
  `lake env lean --json`）並顯示原因。
- 輸出含 `<svg>` 直接渲染（含 SMIL 動畫 SVG，如 geometry-book
  6.5 的畢氏定理動畫；rplot 圖表以 `renderSvg` 印出即可顯示，
  見 prob-stat 教材）。
- **HTML 輸出區塊**：cell 印出
  `<!--leanbook-html:start-->...<!--leanbook-html:end-->` 之間的
  HTML 會原樣嵌入輸出區，canvas 動畫、互動圖都可用（見
  cartpole 教材：執行時錄製狀態幀、輸出 canvas + 播放控制，
  瀏覽器端重播，是重播不是即時互動）。AJAX 原地更新後輸出區
  的 `<script>` 會自動重跑（包 IIFE 避免 const 重複宣告）、
  舊動畫計時器會先清掉。寫 HTML 輸出時注意：按鈕要寫
  `type="button"`，否則在 cell 的 form 裡預設 submit 會觸發
  重新渲染、canvas 被清空；多個動畫 cell 各自要用唯一元素 id。
- **Live 模式（`Leanbook.Live`）**：錄影重播之外，cell 可
  `import Leanbook.Live` 後呼叫
  `Leanbook.Live.serveCanvas port title drawJs nextFrame onCmd`，
  在 kernel 行程內啟動最小 WebSocket 伺服器（只用 toolchain
  內建 `Std.Async.TCP`，零外部依賴，只綁 127.0.0.1），輸出區
  canvas 即時收幀、按鈕控制（pause/restart/stop 等字串）回傳
  `onCmd`。`nextFrame` 回傳下一幀 JSON、`none` 結束；伺服器在
  背景 task 常駐、cell 立即返回（cell 輸出要執行完才顯示，
  常駐不返回 canvas 永遠出不來）。使用前先把 Leanbook 註冊成
  全域模組（`rupm install lean:leanbook --lib` 或
  `rupm lean-register <leanbook 路徑> Leanbook`）。見 cartpole
  教材第 4 節；錄影（第 2、3 節）與 live 兩種模式並存，
  「全部執行」會啟動 live cell，教材預設錄影、live 單獨執行。

## 限制（誠實標示）

- 框選轉 TeX 是**語法層**啟發式轉換（符號/型別名/上下標/簡單
  分數/定理去殼），不是語意理解；自訂 notation 可能轉得不漂亮，
  面板同時顯示 TeX 原始碼供修正。
- KaTeX 與 Mermaid 經 CDN 載入（pin 0.16.11 / 10.9.3），離線時
  顯示原始碼，執行不受影響。
- 本機單人工具：會執行 notebook 內的任意 Lean 程式碼，只綁
  127.0.0.1，不要對外開放 port，也不要開啟來路不明的 .ipynb
  後直接全部執行。
- 不含 infoview/LSP（決策見 roadmap D1）。

## 測試

```bash
lake build
lake env lean tests/LeanbookCheck.lean   # 或編譯後執行，見下
```

檢查涵蓋 cell 操作、Markdown/TeX/Mermaid 渲染、TeX 轉換、
ipynb round-trip、prefix-rerun 與 kernel 真實執行，輸出
PASS/FAIL 計數。kernel 檢查需要已 build 的 `leanbook` 執行檔
（預設路徑 `.lake/build/bin/leanbook`，可用參數覆寫）。

## 前端資產（改前端不用 build）

CSS/JS 在 `assets/leanbook.css`、`assets/leanbook.js`；server 每次
請求優先讀磁碟上的 assets（目前目錄或執行檔往上三層的 `assets/`），
改完重新整理頁面就生效，不用 `lake build`、不用重啟。找不到 assets
時用內嵌版本，單一執行檔仍可攜。操作（執行/新增/刪除/儲存等）走
AJAX 原地更新，不整頁重載。

assets 是唯一 source of truth：`Leanbook/Server.lean` 用
`include_str` 在 build 時把 assets 嵌入當 fallback，不需手動同步。

## 結構

```
Leanbook/Doc.lean     cell 模型 / Markdown+TeX+Mermaid / ipynb / prefix-rerun
Leanbook/Kernel.lean  常駐 kernel client
Leanbook/Live.lean    WebSocket 即時 canvas 伺服器（serveCanvas）
Leanbook/Tex.lean     Lean → 數學 TeX 轉換
Leanbook/Server.lean  Std.Http 伺服器 + 頁面 + /api/tex
Main.lean             入口（伺服器模式 / --kernel 模式）
examples/             demo、minimath、geometry-book、irnn-gpt、
                      prob-stat、cartpole（.ipynb 教材）
tests/                LeanbookCheck.lean
doc/roadmap.md        規劃與決策紀錄
```
