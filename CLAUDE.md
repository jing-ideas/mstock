# mstock：美股盯盤與復盤看板

個人用的美股復盤看板。規格以《美股盯盤與復盤看板：設計方案 v2.md》為準，v1 僅供對照。

使用者不寫程式，也不讀程式碼，只看 MR 說明的大方向。所以正確性要靠可重複執行的證據，不能靠人讀差異。

## 工作流程

任何程式變更都走 `mr` 技能：開工先寫方案與驗證計畫，收尾先自審再提 MR。細節在 `.claude/skills/mr/SKILL.md`，這裡只講大方向：

- **主資料夾**一直停在 main，放 `.env`，只用來開新的 worktree 與看真實資料，不在這裡寫程式。在主資料夾啟動的對話不讀 `.env` 與 `data/`。每個功能一個 worktree、一個終端機、一個對話。開新功能的兩行指令：
  - 在主資料夾：`[ "$(git branch --show-current)" = main ] && git pull --ff-only origin refs/heads/main && wtp add -b <類型>/<名稱> main`（主資料夾不在 main 就整行停下，先 `git switch main`）
  - 在新的終端機：`cd ~/git-project/mstock && d=$(command wtp cd <類型>/<名稱>) && [ -n "$d" ] && [ ! "$d" -ef . ] && cd "$d" && claude`（名稱打錯、`wtp` 沒印出路徑、或印出的是主資料夾本身，整行都會停下，不會在原地啟動 claude）
  - 已在 worktree 裡時不要 `git switch main`，main 在主資料夾檢出，git 不允許。
- **模型分工**：主對話（Opus）寫方案、拆成小批次、檢查結果、處理審查發現、寫 MR 說明；每一批交給 `batch-implementer`（Sonnet）實作。方案同時請 Gemini（`consult-agy.sh`）獨立出一份，對比後合併，寫進 `docs/plans/<slug>.md`（`<slug>` 的定義見 `mr` 技能）。
- **逐批**：一批一個提交，依檔位（deep、standard、quick）請不同的審查者審，每批最多三輪。檔位與審查者見 `REVIEW.md`。
- **收尾**：合併 origin/main（不 rebase）、補齊檢查、重新取得證據、驗證審查員做最終核對、蓋章（蓋章時跑完整檢查，含 e2e），然後推送、開 PR。
- **合併之後**：使用者在主資料夾的終端機（不是在 worktree 的對話裡 `cd` 過去）執行 `[ "$(git branch --show-current)" = main ] && git pull --ff-only origin refs/heads/main && wtp remove --with-branch <分支>`。
- 不在 main 上直接提交。合併進 main 必須由使用者明確同意，代理的審查通過不算。
- 程式碼放在 GitHub 的公開庫（遠端名稱 `origin`），推上去的任何東西（含 MR 說明、方案、截圖）誰都看得到。MR 就是 GitHub 上的 PR，由 `mr` 技能在蓋章之後建立。每個功能推到自己的分支再提 PR；合併在 GitHub 的 PR 上做，代理不推送 main。
- 成果要看得見：看板上新增或改動的功能，一律用示範資料啟動看板、截圖，放進 MR 說明。還沒有畫面的功能，附指令的實際輸出。
- 說「完成」之前要有證據：執行過的指令與輸出、測試名稱、截圖。沒驗證的要明說。
- 不影響範圍的細節自行決定並記錄。範圍或關鍵設計有疑問才問使用者。
- 合併後才發現的問題，用 `bug-retro` 技能處理。

## 指令

- 一鍵基線檢查：`scripts/verify.sh`（含 ruff 靜態檢查、格式檢查與 pytest）
- 完整檢查：`scripts/verify-full.sh`（基線檢查、審查機制的自我測試、e2e），蓋章時自動執行
- 端到端檢查：`scripts/e2e.sh`（啟動看板、用瀏覽器看頁面；案例放在 `tests/e2e/`）
- 安裝相依套件：`uv sync`
- 測試：`uv run pytest`；格式：`uv run ruff format .`
- 用示範資料打開看板：`uv run stockwatch dashboard --demo`
- 驗收腳本裡啟動看板並截圖：`. scripts/demo-dashboard.sh`，用法見檔頭

## 慣例

- 註解、錯誤訊息、文件、提交訊息一律使用繁體中文。
- 硬性約束見設計方案 v2 第 12 節。最容易踩到的三條：
  - 不得出現下單程式碼，也不得連到行情以外的主機。
  - 廠商名稱只能出現在 `providers/`。
  - 金鑰與持倉不得進入 git、執行紀錄或任何外部服務。

## 審查與驗證

- 成果證據怎麼取得、驗證配方：`VERIFY.md`。寫驗收標準與驗證計畫時查閱。
- 審查紀錄與待辦：`docs/review/log.md`。
- 審查規則在 `REVIEW.md`，內容匯入如下，讓寫程式的人與審查的人看到同一套標準。

@REVIEW.md
