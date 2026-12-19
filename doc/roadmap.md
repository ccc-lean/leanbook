# leanbook roadmap

> 狀態：決策已定案，v0.1 執行中。
> 位置：`/Users/Shared/ccc/project/muse/lean/leanbook/`
> 執行檔名稱：**`leanbook`**（單一執行檔，kernel 為其 `--kernel` 子行程模式）
> 定案（2026-12-19）：**不要 infoview，也不要 LSP**（見 D1）。

## 1. 目標

把 leanai `web/notebook` 的 Colab 式 notebook 獨立成專案 **leanbook**，並強化成
「為 Lean 設計的 ipynb 執行環境」：

1. **ipynb 執行環境**：Markdown（含 TeX、Mermaid）與 Lean code cell 混寫、
   逐 cell 或全部執行、輸出顯示在 cell 下方、匯出/匯入 `.ipynb`（nbformat 4）。
2. **框選轉 TeX**：框選一段 Lean（定理敘述、型別），顯示對應的數學 TeX
   並以 KaTeX 渲染，可複製 TeX 原始碼、可插入為 Markdown cell。
3. **Mermaid 圖**：Markdown cell 的 ```` ```mermaid ```` 區塊渲染成圖
   （流程圖、狀態圖、序列圖等），與 TeX 並列為文件表達工具。
4. **Unicode 輸入**：`\forall` + Tab → ∀（VS Code Lean 慣例的常用符號表）。

不在範圍：infoview / LSP（D1 定案不做）、Streamlit 模式、多人/遠端使用。

## 2. 現況盤點（leanai/web/notebook，2026-12-19 實讀）

| 檔案 | 大小 | 內容 | 抽取方式 |
|---|---|---|---|
| `Notebook/Colab.lean` | 46,783 B / 1,028 行 | cell 文件模型、Markdown+TeX 渲染、ipynb 匯出/匯入、prefix-rerun 備援、HTML 頁面與伺服器路由 | 文件/渲染/ipynb 搬入 `Leanbook/Doc.lean`；頁面與路由改寫到 `Leanbook/Server.lean` |
| `Notebook/Kernel.lean` | 13,318 B / 330 行 | 常駐 kernel client：啟動/重啟/中斷、import 擴充時重啟+重播、逾時恢復 | 搬入 `Leanbook/Kernel.lean`，改 spawn `leanbook --kernel` |
| `examples/ColabKernel.lean` | 4,857 B | kernel 本體：同一 `Frontend.State` 增量 elaboration 的自寫 REPL，JSON 行協定 | 併入 `Main.lean` 的 `--kernel` 模式（單一執行檔） |
| `examples/ColabApp.lean` | 3,379 B | 入口 CLI（port/file/root 偵測，含 leanai 專屬 rupm 路徑偵測） | 改寫為 `Main.lean`，拿掉 leanai/rupm 偵測，改 `--root` 指向任意 Lake 專案 |
| `examples/demo.ipynb` | 1,402 B | 範例（引用 leanai `Data.DataFrame`） | 改寫為不依賴 leanai 的範例（含 Mermaid 圖與定理敘述） |
| `tests/ColabCheck.lean` | 9,939 B | 離線檢查：cell、Markdown、ipynb round-trip、真實執行、kernel | 適配為 `tests/LeanbookCheck.lean`，再加 TeX/Mermaid 檢查 |
| `Notebook/App.lean`（Streamlit 模式） | 21,720 B | widget 資料頁面模式 | **不抽取**（D7）；Colab 只用到它的 `escapeHtml`，內建到 Doc |

既有功能（抽取後保留，作為 v0.1 等價性驗收基準）：

- cell 新增/刪除/上移/下移，markdown 編輯/預覽切換，執行後捲動與焦點還原；
- Markdown 子集（標題/粗斜/code/清單/連結/表格/引用/分隔線）+ `$...$`、`$$...$$`
  KaTeX 渲染（CDN pin 0.16.11，離線顯示原始 TeX）；
- 常駐 kernel 逐 cell 執行、狀態跨 cell 保留（def/namespace/open）、新 import
  自動重啟+重播、中斷/逾時（120 秒）後自動恢復、kernel 不可用時退回
  prefix-rerun 並顯示原因；
- ipynb 匯出/匯入（含 outputs、execution_count、kernelspec `lean4`）、
  伺服器端路徑儲存/開啟、目錄瀏覽模式；
- 輸出含 `<svg>` 直接渲染（rplot 互動圖標記區塊原樣嵌入的邏輯保留，
  但 leanbook 本身不內建繪圖 lib）；
- 只綁 127.0.0.1、本機單人（會執行任意 Lean 程式碼）。

依賴問題與解法：

- `Colab.lean` import leanai 的 `Web.App` / `Web.Framework` / `Web.Http`
  （web/framework 共 30 個 .lean 檔，還牽連 TLS FFI/Rust shim）。整包搬
  等於把 leanai web framework 一起獨立，範圍過大且 leanbook 用不到 TLS。
  → 改用 Lean toolchain 內建的 **`Std.Http`**（VM 實查 v4.36.0 / v4.37.0 /
  v4.37.1 都有；`Server.serve` + `Handler` 類別，純 Lean、零外部依賴）。
- `ColabApp` 用 leanai 的 `Cli` 套件 → 改手寫參數解析
  （`--port/--file/--root/--kernel/--imports`）。
- demo 與測試引用 leanai lib → 改純 Lean 範例；cell 要 import 什麼由
  `--root` 指向的 Lake 專案決定（D5）。

## 3. 既有工具審計（不重造輪子原則）

| 工具 | 有什麼 | 與 leanbook 的關係 |
|---|---|---|
| lean4_jupyter（utensil） | Jupyter kernel（經 repl） | 最後支援 toolchain v4.11（2024），已停滯；leanbook 自有 kernel 沿用 leanai 已驗證實作 |
| xeus-lean | Jupyter kernel，含瀏覽器 WASM 版 | 定位為 playground；leanbook 是本機文件工具，含 TeX/Mermaid/框選轉 TeX |
| Verso / SubVerso | Lean 文件產生互動 HTML | 靜態輸出、不可編輯執行；v0.3 匯出 HTML 時再評估借鏡 |
| vscode-lean4 infoview | 完整 infoview | D1 定案不做 infoview，不引入 LSP |
| leanai web/notebook（現況） | cell 執行、Markdown+TeX、ipynb、常駐 kernel | leanbook 的直接前身；差異是獨立、Mermaid、框選 TeX、Unicode 輸入 |

## 4. 架構（v0.1）

```
leanbook/                       （獨立 Lake 專案，零外部依賴）
├── lean-toolchain              leanprover/lean4:v4.37.0
├── lakefile.lean               lean_lib Leanbook + lean_exe leanbook
├── Leanbook.lean
├── Leanbook/
│   ├── Doc.lean                cell 模型 / Markdown+TeX+Mermaid / ipynb / prefix-rerun 備援
│   ├── Kernel.lean             常駐 kernel client（spawn leanbook --kernel）
│   ├── Tex.lean                Lean → 數學 TeX 轉換（新）
│   └── Server.lean             Std.Http 伺服器 + 頁面 + /api/tex
├── Main.lean                   入口：一般模式開伺服器；--kernel 模式跑 kernel REPL
├── examples/demo.ipynb         範例（TeX、Mermaid、定理敘述框選）
├── tests/LeanbookCheck.lean    離線檢查 + 真實 kernel 整合檢查
├── README.md
└── doc/roadmap.md              本文件
```

單引擎執行模型（D1）：

- **執行引擎只有常駐 kernel**：Jupyter 語意，逐 cell 執行、狀態跨 cell
  保留、可亂序執行；改前面的 cell 不自動失效後面狀態，用「重啟 kernel」
  或「全部執行」回到乾淨狀態。kernel 不可用時退回 prefix-rerun。
- **不引入 LSP**：LSP 在原規劃中只為了 infoview（plainGoal/hover/即時
  診斷/completion 等編輯智慧）；不要 infoview 就完全不需要 LSP，省下
  第二個 Lean 程序與雙份 import 成本。（2026-12-19 已實測 LSP
  plainGoal 可行，紀錄保留在對話中；日後若重啟 infoview 再評估。）
- 框選 TeX 與 Mermaid 都不需要 LSP：前者是純語法轉換，後者是前端渲染。

前端（D3）：沿用伺服器渲染頁面 + form 動作（執行/增刪 cell 等行為不變），
新增 JS：

- 框選 code 文字（`mouseup`/`keyup` 偵測 selection）→ POST `/api/tex` →
  TeX 面板顯示 KaTeX 渲染 + TeX 原始碼（可複製），並可一鍵把
  `$$...$$` 插入為下方 Markdown cell（寫書時把定理敘述變成數學式）。
- Mermaid：頁面載入後對 `.mermaid` 區塊呼叫 `mermaid.run()`
  （CDN pin 10.9.3，與 geometry 電子書同版；`securityLevel: strict`；
  離線或語法錯誤顯示原始碼）。匯出 ipynb 保留 fence。
- Unicode 輸入：code/markdown textarea 內 `\` + 名稱 + Tab 轉符號。

TeX 轉換（D4，`Leanbook/Tex.lean`，純函數、可單元測試）：

- 符號：∀∃→↔∧∨¬∈∉⊆≤≥≠⊢∘∑∏∫√∞∅∩∪×·⟨⟩⊥⊤ 與希臘字母 → 對應 TeX 指令；
- 型別名：`Nat→\mathbb{N}`、`Int→\mathbb{Z}`、`Rat→\mathbb{Q}`、
  `Real→\mathbb{R}`、`Bool→\mathbb{B}`；
- 結構：`x^2`/`x^(n+1)` → `x^{2}`/`x^{n+1}`，下標（₁、ₙ）→ `_{1}`/`_{n}`，
  `fun x =>` → `\lambda x \mapsto`，簡單分數 `a / b` → `\frac{a}{b}`
  （僅簡單原子，複雜式不猜），`Real.sqrt x` → `\sqrt{x}`；
- 定理敘述：框選 `theorem foo (a b : Nat) : a + b = b + a` 時，
  去掉 `theorem foo` 與證明部分，binders 與結論組成數學式；
- 誠實限制：這是**語法層**轉換，不是語意理解；自訂 notation、macro
  展開後的型別不會自動變成漂亮的數學式。面板同時顯示原始 Lean 與
  TeX 原始碼，讓使用者判斷與修正。

## 5. 版本規劃

### v0.1 — 獨立 + Mermaid + 框選 TeX（執行中）

範圍：

1. 抽取：Doc/Kernel 搬移改名（`Notebook.*` → `Leanbook.*`）、kernel 併入
   `leanbook --kernel`、Std.Http 取代 Web framework、手寫 CLI、
   demo/測試去 leanai 化；行為與 leanai 版等價（第 2 節清單逐項驗收）。
2. Mermaid：Markdown ```` ```mermaid ```` 區塊渲染，demo 含證明流程圖。
3. 框選 TeX：`Tex.lean` 轉換、`/api/tex`、TeX 面板（KaTeX 渲染 +
   複製原始碼 + 插入 Markdown cell）。
4. Unicode 輸入（`\` + Tab）。

驗收：

- `lake build` 成功，產出單一執行檔 `leanbook`（`.lake/build/bin/leanbook`）；
- `tests/LeanbookCheck.lean` 全過（cell/Markdown/Mermaid/ipynb/TeX 單元
  檢查 + 真實 kernel 執行，計數報告）；
- VM 實跑 server：curl 驗證 `/`、執行 cell、`POST /api/tex` 對
  `∀ (n : Nat), n + 0 = n` 回傳含 `\forall` 與 `\mathbb{N}` 的 TeX；
- 瀏覽器截圖檢查：Mermaid 圖、框選 TeX 面板渲染；
- 同步到 Mac `lean/leanbook/` 逐檔驗證大小，給完整執行 script
  （cccuser：`lake build && ./.lake/build/bin/leanbook --port 8765`）；
- leanai 原目錄不動（抽取是複製，不是搬移刪除）。

### v0.2 — 編輯體驗強化（已完成，2026-12-19）

- code cell 語法高亮（overlay 渲染，維持 textarea 編輯）；
- 鍵盤：Shift+Enter 執行並跳下一 cell、Ctrl+Enter 執行；
- cell 摺疊、文件大綱（依 markdown 標題）、最近開啟清單；
- 執行時間顯示、cell 執行狀態標記（已改未跑的 dirty 提示）。

### v0.3 — 匯出強化（已完成，2026-12-19）

- 匯出靜態 HTML：Markdown+TeX+Mermaid+code+輸出烘焙成單一 HTML
  （讀者不需安裝 Lean；與 Verso 的差異是來源為 ipynb 文件模型）；
- 匯出 `.lean`（組裝後文件）與 `.md`（Markdown+TeX+Mermaid+code fence）；
- TeX 轉換擴充：更多 notation 對照表可由使用者在文件內自訂
  （如 `%% tex: MyType = \mathcal{M}`）。

### v0.4 — 生態整合（評估後決定）

- Mathlib 專案使用量測（`--root` 指向 Mathlib 專案時的 kernel 啟動
  時間/記憶體）與範本；
- rupm 發布（`rupm install lean:leanbook`）與 GitHub repo 整理；
- Jupyter kernel protocol 相容層評估。

## 6. 決策紀錄

- **D1 不要 infoview、不要 LSP**（2026-12-19 使用者定案）：LSP 只為了
  infoview；拿掉後單引擎（常駐 kernel），架構最簡單。框選 TeX 與
  Mermaid 不受影響。
- **D2 伺服器與 toolchain**：`Std.Http` 取代 leanai Web framework；
  `lean-toolchain` pin `v4.37.0`（使用者 Mac 已安裝的 stable；minimath 無 lean-toolchain、用預設 toolchain 建置，kernel import 其 olean 需同版；VM 實測 4.36/4.37 皆可 build）。
- **D3 前端**：沿用伺服器渲染頁面 + 新增 fetch API，不引入前端框架；
  編輯器升級留 v0.2 評估。
- **D4 TeX 轉換層級**：語法層啟發式轉換（純函數、附單元測試、誠實
  標示限制）。
- **D5 專案根目錄**：`--root` 指定 Lake 專案（cell import 工作目錄），
  預設目前目錄；拿掉 leanai 專屬偵測。
- **D6 執行檔**：單一執行檔 `leanbook`，kernel 為 `--kernel` 隱藏模式。
- **D7 範圍排除**：不抽取 Streamlit 模式、不內建繪圖 lib（SVG 輸出
  渲染保留）、不做多人/遠端（只綁 127.0.0.1）。
- **D8 Mermaid**：Markdown ```` ```mermaid ```` 渲染（CDN pin 10.9.3、
  strict、離線顯示原始碼）；code cell 輸出 Mermaid 不在 v0.1 範圍。

## 7. 風險與誠實限制

- **TeX 轉換是啟發式**：複雜表達式、自訂 notation 可能轉得不漂亮；
  面板同時顯示原始 Lean 與 TeX 原始碼。
- **CDN 依賴**：KaTeX 與 Mermaid 經 CDN 載入，離線時 TeX 顯示原始碼、
  Mermaid 顯示原始碼，文件與執行不受影響。v0.3 匯出 HTML 時評估內嵌。
- **Mac 端未驗證項**：Std.Http 在 Mac toolchain 的可用性、CDN 載入、
  瀏覽器體感，需使用者在 Mac 實跑後回報；VM 驗證不代替。
- **安全**：leanbook 會執行 notebook 內的任意 Lean 程式碼，等同本機
  執行程式；只綁 127.0.0.1，不要把 port 對外開放，也不要開啟來路不明
  的 .ipynb 後直接全部執行。

## 8. 目前進度

- 已完成：leanai/web/notebook 盤點、既有工具審計、決策 D1–D8 定案；
  v0.1 全部模組（Doc/Kernel/Tex/Server/Main）完成並同步 Mac。
- VM 驗證（2026-12-19）：`lake build` 成功產出單一執行檔 `leanbook`；
  `tests/LeanbookCheck.lean` 29/29 PASS；以 minimath（calculus +
  logic 模組）為 root 實跑 `examples/minimath.ipynb` 全部執行無錯誤，
  Mermaid 與 KaTeX 渲染截圖驗證（VM 內 CDN 受 proxy 限制，截圖以
  本機下載的同版本 KaTeX/Mermaid 檔案驗證渲染邏輯；Mac 上走 CDN）。
- Mac 驗證（2026-12-19）：使用者實跑成功，Mermaid/KaTeX CDN 渲染
  正常，框選 TeX 面板與插入 Markdown cell 可用；v0.1 已 commit。
  過程中移除 minimath lakefile 的過期 mathlib require（manifest
  packages 為空、模組不依賴 Mathlib），使用者 lake update/build 後
  minimath notebook 可執行。
- v0.2 完成（2026-12-19）：語法高亮 overlay、Shift/Ctrl+Enter、
  cell 摺疊、文件大綱、dirty 提示、執行耗時；檢查 33/33 PASS，
  截圖驗證高亮/大綱/耗時。使用者 Mac 實跑正常，已 commit+push。
- v0.3 完成（2026-12-19）：靜態 HTML/.lean/.md 匯出（toolbar +
  /export.html|.lean|.md）、TeX 自訂對照表（%% tex: 指令）；
  檢查 38/38 PASS，minimath 匯出 HTML 截圖驗證渲染。
  使用者完成 v0.3（2026-12-19）。
- 逐行解說完成（2026-12-19）：編輯器 hover 高亮行 + 右側解說
  面板；作者標註 `--@ 解說`（行尾/上一行），無標註自動 pattern
  解說；匯出 HTML 逐行 data-tip 浮現框（同 geometry2 電子書）。
  demo/minimath 範例加標註；檢查 42/42 PASS，編輯器與匯出
  hover 截圖驗證。
- 教材範例（2026-12-19）：geometry-book.ipynb（geometry2 電子書
  轉 ipynb，`tools/book2ipynb.py`，data-tip 轉 `--@`）、
  irnn-gpt.ipynb（IrnnGptMain 逐行解說）、prob-stat.ipynb
  （rstat + rplot 機率統計教材，SVG 圖，Mac 以 leanai 為 root
  實跑正常顯示）。
- 框選數學式判斷（2026-12-19）：`Tex.mathScore/looksMath`
  啟發式軟提示，面板最上方顯示「看起來是/不是數學式」，
  不擋轉換；檢查 46/46 PASS。
- 前端中間路線（2026-12-19）：assets 外部化（CSS/JS 唯一
  source of truth，磁碟優先、`include_str` 內嵌 fallback，
  改前端重新整理生效）+ AJAX `/api/action` 原地更新不整頁
  重載；未做完整 SPA。version 0.4.0，README 加 rupm 安裝段。
- 介面簡潔化（2026-12-19）：toolbar 瘦身、其餘收進 ☰ popup
  功能表；responsive（≤900px 單欄、面板下移，≤480px 手機
  再縮）；cell 標題列 sticky，長程式捲動中執行鈕常駐。
- 動畫與摘錄（2026-12-19）：geometry-book 6.5 畢氏定理 anim
  動畫（SMIL SVG 預嵌輸出，以 leanai 為 root 可重跑）；
  `-- leanbook: noexec` 摘錄 cell 標記，13 個摘錄 cell 全部
  執行自動跳過，只跑動畫 cell。
- 撞名自動重啟重播（2026-12-19，使用者選 A）：單一 cell 重跑
  遇 `already been declared` 時自動重啟 kernel、重播前面
  cell、再執行這一格，接近 Colab 改了重跑。
- rupm 發布與全域模組（2026-12-19）：leanbook 已發布 rupm
  `lean:leanbook`（`rupm install lean:leanbook --bin` 裝執行檔，
  search API 驗證）；rupm 2.16.0 新增全域函式庫註冊
  （`rupm install lean:<套件> --lib [模組]`、`lean-register`、
  `list --lib`、`lean-path`），leanbook kernel 啟動前合併
  `rupm lean-path` 進 LEAN_PATH，註冊過的模組任何目錄直接
  import、免 `--root`；Mac 驗收通過（prob-stat 無 `--root`
  執行正常），leanbook 34b359b、rupm 910e9a9 已 push。
- cartpole canvas 動畫（2026-12-19，使用者選 A 幀錄製重播）：
  leanbook 新增 HTML 輸出區塊
  （`<!--leanbook-html:start-->...<!--leanbook-html:end-->`
  原樣嵌入輸出區），AJAX 更新後重跑輸出區 script 並清舊
  計時器，assets 搜尋加上層目錄（examples/ 啟動也找得到）；
  `examples/cartpole.ipynb`（9 cells，平衡策略存活 353 步，
  輸出預嵌打開就能播，需 leanai `World` 模組）。Mac 實跑
  正常，commit 8dd407a 已 push，rupm `lean:leanbook` 已
  重新發布並以 search API 驗證。
- cartpole live 模式（2026-12-19，使用者選 B）：新增
  `Leanbook/Live.lean` 最小 WebSocket 伺服器（握手/訊框改寫自
  leanai WebSocket 與 SHA1/Base64，只用 `Std.Async.TCP`，
  零外部依賴；不整包搬 leanai Web framework 以免帶入 TLS FFI）。
  `serveCanvas port title drawJs nextFrame onCmd` 在 kernel 內
  背景 task 常駐推幀、cell 立即返回，輸出區 canvas 即時收幀、
  控制回傳。cartpole.ipynb 第 4 節 live 與第 2、3 節錄影並存
  （11 cells）。Mac 實跑兩種模式都正常，commit f491a7b 已
  push，rupm `lean:leanbook` 已重新發布並驗證。未做 C
  （server 內建 /ws 端點、kernel 串流協定），有需要再演進。
- 待辦：minimath repo 的 geometry-book.ipynb 另行 commit
  （未確認）。
