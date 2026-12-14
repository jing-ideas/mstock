# 驗證配方

這個專案「怎麼證明一項變更是對的」的目錄。寫驗證計畫時先查這裡。找不到合適的配方時，依 `.claude/skills/mr/verification-ladder.md` 的方法設計一個，並把它加進這份文件。

這份文件會隨開發持續增長。它是專案特有的；選擇驗證方式的通用方法在上面那份文件裡。

## 成果驗收：這個專案的成果在哪裡

每個 MR 都要從使用者實際會看的地方拿出證據。看板上新增或改動了什麼，就要有那一頁的截圖。

| 成果在哪裡 | 怎麼取得證據 | 狀態 |
| --- | --- | --- |
| 看板的各個頁面 | 在驗收腳本裡 `. scripts/demo-dashboard.sh`，用 `demo_dashboard_start` 以示範資料啟動看板，再用 `demo_shot <網址路徑> <輸出.png> --expect-text …` 逐頁截圖。`--expect-text` 指定這次新增、且該頁專有的內容。個股頁用網址指定股票：`stock?symbol=DEMA` | 已建立。`demo_shot` 一律加 `--streamlit`，並擋下 `NaN`、`nan`、`None` |
| `stockwatch` 各指令 | 用 `fake` 資料源實際執行，輸出存成文字檔 | 階段 1 建立 |
| 日報與週報 | 用示範資料產出，報告檔本身就是證據 | 階段 1 建立 |
| 資料庫裡的資料 | 各表列數與抽樣幾列的查詢結果，存成文字檔 | 階段 1 建立 |

這個專案的規則：

- **通用的積木**在 `.claude/skills/mr/`：`shot.py` 截圖，`serve.sh` 啟動本機服務。`serve.sh` 保證兩件事：就緒時確認在那個連接埠聆聽的是自己啟動的程式，停止時收掉整個程序群組（所以啟動指令必須是外部程式，不能是殼層函式）。
- **只用示範資料。** 截圖與輸出會進版本庫並上傳到 GitHub，所以一律用 `fake` 資料源與暫時的資料庫產生。啟動看板的積木不得接受真實資料庫的路徑。持倉頁用虛構的持倉。
- **看板的每個新功能都要截圖。** 驗收標準寫明在哪一頁、哪個位置、看到什麼，並對照設計方案第 7 節。
- **改動既有頁面要附前後對照。** 改動前的畫面從主分支取得，指令裡寫完整的名字 `refs/remotes/origin/main`（同名的 tag 會頂替短名字，見 `mr` 技能開頭的定義）。
- **畫面上的數字要對得回測試。** 示範資料與手算對照測試用同一份，MR 說明裡指出截圖上的哪個數字對應哪個測試。
- **看板要能用網址直接開到指定的頁面與個股**，截圖才不需要模擬點擊。
- 截圖寬度固定 1440。
- `--expect-text` 是不分大小寫的子字串比對，Plotly 圖表的標題與座標軸也算在內。要挑這次新增、而且夠獨特的文字，例如新卡片的標題。互動式資料表格（`st.dataframe`）是畫出來的，裡面的字比對不到，要靠看圖。
- 一段 `--expect-text` 要對應畫面上連續的一段字。卡片的標題與數值在網頁裡是分開的兩段：寫成「量比 1.8」比對不到；寫成「量比1.8」比對得到，但位置檢查會退回去量整張卡片，不準。標題與數值各寫一個 `--expect-text`。
- 截圖工具本身預設不擋 `NaN`、`None` 這類算不出來的數字；透過 `demo_shot` 截圖時會擋（`--fail-on-text` 區分大小寫，所以 `NaN` 與 `nan` 都列了）。
- 報告樣板等程式目錄裡的 Markdown 改過之後，成果證據要重新取得。不算程式變更的路徑列在 `.claude/mr.conf`。
- 設計方案第 11 節的每一條驗收標準，都要在某個 MR 的成果驗收裡出現。

真實資料下的樣子，由使用者在自己的電腦上看，列在 MR 說明的「需要你親自看或驗證的」。

## 全域不變量

每一次變更都必須成立。能自動檢查的都放進 `scripts/verify.sh`，一個指令跑完。

| 不變量 | 如何檢查 | 狀態 |
| --- | --- | --- |
| 審查關卡沒有被拿掉或弄壞 | `verify.sh`：設定檔掛有關卡，關卡自我測試通過 | 已建立 |
| 基線檢查用到的工具出錯時，結果是失敗而不是通過 | `verify.sh` 檢查 git 指令的結束碼；`verify.test.sh` 有對應情境 | 已建立 |
| `.env`、資料庫、報告、執行紀錄不進版本庫 | `verify.sh` | 已建立 |
| 檔案裡沒有寫死的金鑰 | `verify.sh`（基本防線），高風險變更另跑安全審查 | 已建立 |
| Shell 腳本裡，變數名後面不直接接中文字 | `verify.sh`。macOS 內建的 bash 會把那個字誤當成變數名的一部分 | 已建立 |
| 沒有下單程式碼，不連交易主機 | `verify.sh` | 已生效 |
| 看板不連到行情以外的主機 | 驗收腳本實測：啟動看板時把 `HTTP_PROXY`、`HTTPS_PROXY` 指向本機一個只記錄、不轉送的程式，觸發可能連外的情境（例如別的網站嘗試連看板），確認沒有記錄到請求；同時先確認那個程式記得到請求，否則檢查沒有意義。做法見 `docs/mr/feat-dashboard-skeleton/accept.sh`。Streamlit 已知會連外的三個地方（使用統計、電子郵件提示、查 IP）由 `stockwatch dashboard` 的啟動參數與 `serve.py` 關掉 | 已建立。新頁面若可能連外，驗收腳本要比照實測 |
| 廠商名稱只出現在 `providers/` | `verify.sh` | 已建立，有 `src/` 後生效 |
| 靜態檢查與格式 | `verify.sh`：ruff（不含 `.claude/` 與 Markdown） | 已生效 |
| 測試全數通過 | `verify.sh`：pytest | 已生效 |
| 測試不需要網路或金鑰 | `tests/conftest.py` 在每個測試裡封鎖連到本機以外的連線；`test_network_is_blocked_during_tests` 確認封鎖有效 | 已建立 |
| 用 `fake` 資料源能跑完整流程 | 端到端測試 | 階段 1 建立 |
| 同一天執行 `daily` 兩次，資料不重複也不遺失 | 端到端測試，比對各資料表列數 | 階段 1 建立 |
| 累積的端到端案例都通過 | `scripts/e2e.sh`，蓋章時由 `scripts/verify-full.sh` 執行（見下面「端到端（e2e）檢查」） | 已建立 |
| 審查機制自己的自我測試都通過 | `scripts/verify-full.sh`，蓋章時執行（見下面「蓋章時跑的完整檢查」） | 已建立 |
| 同樣的資料與設定，重跑得到同樣的信號 | 回放兩次，比對結果 | 階段 2 建立 |
| 金鑰與持倉不出現在執行紀錄 | 端到端測試後搜尋 `logs/` | 階段 1 建立 |

修改 `verify.sh` 之後要執行 `scripts/verify.test.sh`。它會故意放入違規，確認守衛真的會失敗。

## 蓋章時跑的完整檢查

平常開發跑 `scripts/verify.sh`。蓋章時（`.claude/mr.conf` 的 `BASELINE_CMD`）跑 `scripts/verify-full.sh`，它依序執行：

1. `scripts/verify.sh`，其中包含關卡的自我測試 `.claude/hooks/mr-gate.test.sh`。
2. 審查機制的自我測試，目前是 `.claude/skills/mr/consult-agy.test.sh`、`mutate.test.sh`、`serve.test.sh`、`shot.test.sh`，以及 `scripts/e2e.test.sh`、`verify-full.test.sh`、`verify.test.sh`。**清單以 `scripts/verify-full.sh` 的 `SELF_TESTS` 為準**，其他文件指到這裡，不另抄。清單是明列的：清單裡找不到檔案算失敗；版本庫裡有沒列進清單的 `*.test.sh` 也算失敗，所以新增這類測試時要加進清單。
3. `scripts/e2e.sh`。

每一步都在清空的環境裡執行，只傳 `verify-full.sh` 的 `ALLOWED_ENV` 明列的變數，所以呼叫者設的略過變數（例如 `VERIFY_SKIP_GATE_TEST`、`SHOT_TEST_SKIP_STREAMLIT`）傳不進去，蓋章的檢查不會被悄悄削弱。輸出裡含「略過」的行，一律印出來。

反向檢查清單（`*.mutations.json`）不在其中，不會自動跑，要自己跑：`python3 .claude/skills/mr/mutate.py <清單>`。清單有八份：`.claude/hooks/mr-gate.mutations.json`、`.claude/skills/mr/consult-agy.mutations.json`、`mutate.mutations.json`、`serve.mutations.json`、`shot.mutations.json`（後四份都在 `.claude/skills/mr/`），以及 `scripts/e2e.mutations.json`、`verify-full.mutations.json`、`verify.mutations.json`。用 `git ls-files '*.mutations.json'` 可以列出全部。

## 端到端（e2e）檢查

把「從使用者實際用的指令跑一遍」的檢查累積起來。手動執行：`scripts/e2e.sh`；蓋章時由 `scripts/verify-full.sh` 執行。

怎麼加案例：

- 能用 pytest 跑的端到端，例如 `stockwatch` 指令配 `fake` 資料源跑完整流程，放進 `tests/`，跟著 `verify.sh` 每天跑。
- 要啟動看板與瀏覽器的，才放 `tests/e2e/<名稱>.sh`。介面是 `bash tests/e2e/<名稱>.sh <暫存資料夾>`，結束碼 0 是通過；截圖與紀錄放進暫存資料夾，啟動的背景程式要用 `trap` 自己關掉。範本是 `tests/e2e/dashboard-demo.sh`，它用的積木是 `scripts/demo-dashboard.sh`。
- 每個 MR 收尾時，把以後仍要成立的檢查收進來。
- 案例要有鑑別力：在暫存副本裡弄壞對應的功能，`scripts/e2e.sh` 要失敗。
- 修改 `scripts/e2e.sh` 之後要執行 `scripts/e2e.test.sh`。

## 第二意見：`consult-agy.sh`

`.claude/skills/mr/consult-agy.sh` 請 Gemini（agy）在唯讀模式下出方案（`plan`），回覆寫成文字檔。用法與流程見 `mr` 技能。腳本還有審一段提交的 `review`，但流程已不用：審查只用 Claude。

- 回覆被擋下、不完整或是空的，結果是「失敗」，不能當成「沒意見」。
- 送出去的只有已提交的檔案與提示。提示裡不放金鑰、持倉或真實資料。
- 修改它之後要執行 `bash .claude/skills/mr/consult-agy.test.sh`（用假的 agy，不連網），並跑它的反向檢查清單。
- 用真的 agy 跑需要網路，結果也不固定，所以不放進驗收腳本或 e2e。實跑的指令與結果記在 MR 說明。

## 在 worktree 裡做驗證

- `.env` 只在主資料夾，worktree 沒有。worktree 裡一律用示範資料與 `fake` 資料源；需要真實資料的驗證，列進 MR 說明的「需要你親自看或驗證的」，由使用者在主資料夾做。
- 兩個 worktree 的看板可以同時開：`stockwatch dashboard` 沒指定 `--port` 時，Streamlit 從 8501 開始自動找空的連接埠，網址以終端機印出的為準。驗收腳本裡要先知道網址時，用 `serve_free_port` 取得連接埠再加 `--port`（`scripts/demo-dashboard.sh` 就是這樣做）。
- 每個 worktree 有自己的 `.venv`（`wtp add` 建好後由 `.wtp.yml` 執行 `uv sync`）。新建的 `.venv` 第一次載入套件很慢（實測約 27 秒，macOS 要先檢查剛寫入的檔案），啟動看板之前先在前景載入一次，`tests/e2e/dashboard-demo.sh` 已經這樣做。
- 反向檢查的暫存位置依版本庫的路徑區分，兩個 worktree 可以同時跑；子代理的暫存位置一律用 `mktemp -d`，用法見各子代理的定義（`mutate.py` 的暫存位置是固定的，不用 `mktemp`）。

## 依變更範圍的配方

| 變更範圍 | 至少要做的驗證 | 證據 |
| --- | --- | --- |
| `providers/` 轉接器 | 用錄製的回應測試格式轉換；速率限制與重試用假時鐘測試；用真實金鑰執行一次 `check` | 測試輸出；`check` 的輸出（遮蔽金鑰） |
| `storage/`、`migrations/` | 從空資料庫完整遷移；用既有資料庫的副本升級；同一筆資料寫兩次不重複 | 測試輸出；遷移前後各表的列數 |
| `engine/metrics` 指標 | 手算對照：小型固定資料，預期值的算式寫在測試註解裡；邊界：歷史不足、零成交量、拆股日。屬高風險，做反向檢查：每個公式在反向檢查清單裡至少一項，用 `mutate.py` 跑 | 測試名稱與輸出；反向檢查結果 |
| `engine/rules_*` 規則 | 每條規則三種案例：剛好觸發、剛好不觸發、資料不足；改門檻或規則時附 `replay --summary` 的前後對比 | 測試輸出；前後對比表 |
| `pipeline/` 每日流程 | 用 `fake` 資料源跑完整流程；跑兩次不重複；跳過兩天後自動補齊；單一資料源失敗時流程不中斷 | 指令輸出；各表列數 |
| 時間與交易日曆 | 夏令時間切換日、提早收盤日、休市日各一個案例 | 測試輸出 |
| `attribution/` 歸因 | 每種歸因結論各一個案例；查無資料時明確顯示「查無」；新聞標示在信號之前或之後 | 測試輸出 |
| `portfolio/` 持倉 | 兩買一賣的手算對照；拆股換算；組合報酬的手算對照。屬高風險，做反向檢查 | 測試輸出；反向檢查結果 |
| `dashboard/` 看板 | 依上面的成果驗收逐頁截圖；頁首有資料來源與延遲；漲跌附異常倍數，成交量以量比呈現；頁面邏輯另外用 Streamlit 的 `AppTest` 測試，不靠截圖驗數字 | 截圖；測試輸出；啟動紀錄沒有錯誤 |
| `report/` 報告 | 用固定資料產出日報，與預期檔案比對 | 比對結果無差異 |
| 設定檔驗證 | 寫錯的設定檔會得到中文錯誤訊息，並指出位置 | 指令輸出 |
| 相依套件 | 說明為什麼需要；確認維護狀況與授權。升級 Streamlit 時，用專案的版本重跑截圖工具的測試：`SHOT_TEST_UV_ARGS="--project ." bash .claude/skills/mr/shot.test.sh` | 寫在 MR 說明；測試輸出 |
| 看板與指令的程式（反向檢查） | 高風險的程式（金額、指標、規則、對外連線）要做反向檢查。沒有反向檢查清單時，可以就地改壞再跑 `pytest`，但要避開兩個坑：先全部提交，改壞的檔案用執行前存下的內容還原，不要用 `git checkout` 還原（會蓋掉還沒提交的修改）；每次跑測試都設定全新、空的 `PYTHONPYCACHEPREFIX`（改壞前後檔案大小相同又在同一秒內寫入時，Python 會沿用舊的編譯結果）。驗收腳本的檢查也要有鑑別力：在 git worktree 副本裡改壞，跑完整的驗收腳本，確認它失敗；會等待的步驟要設時限，否則程式卡住時驗收腳本會一直等而不是失敗 | 每一處改壞是被哪個測試或檢查抓到的 |
| 審查機制本身 | `scripts/verify.sh` 全過（含 `mr-gate.test.sh`）；改了哪支腳本，就跑它旁邊同名的 `*.test.sh`（`serve.sh` 也被 `shot.test.sh` 用到，兩個都跑）；`scripts/demo-dashboard.sh`、`tests/e2e/` 旁邊沒有同名測試，跑 `scripts/verify-full.sh`（含 e2e）；`.claude/mr.conf`、`.wtp.yml`、`.claude/settings.json` 沒有任何測試檢查內容對不對（`verify-full.sh` 不讀 `.wtp.yml`，`mr-gate.test.sh` 用自己寫的 `mr.conf`，`verify.sh` 只檢查 `settings.json` 有沒有掛上關卡），所以改了要在 MR 說明逐項寫出改了什麼並人工核對（例如 `BASELINE_CMD` 仍是 `scripts/verify-full.sh`、`NEUTRAL_PATHS` 沒有包到 `src/`），`.wtp.yml` 另外要在複本上演練 `wtp add`、`wtp remove`（做法見 `docs/mr/feat-workflow-v2/accept.sh` 的 wtp 段）；新增的規則要有對應情境，被拒絕的情境要檢查拒絕的理由；在對應的反向檢查清單加一項（一項只弄壞一處；測試與清單的名單見上面「蓋章時跑的完整檢查」），並用 `python3 .claude/skills/mr/mutate.py` 跑過，不刪除、不放寬既有的項目。這些自我測試蓋章時由 `scripts/verify-full.sh` 執行，反向檢查清單不會自動跑。改了說明文件（`CLAUDE.md`、`REVIEW.md`、`VERIFY.md`、技能與子代理的說明）要逐一核對：文件裡提到的每個檔案、指令、子代理都存在。改了 `.claude/agents/` 的定義，要在啟動時請它先回報自己的模型與工具，確認是新版（新定義不一定立刻生效，見 `docs/review/log.md` 待辦） | 指令輸出；子代理的回報 |

## 需要使用者親自驗證的事

代理做不到或不該代替判斷的項目。出現時列在 MR 說明的「需要你親自看或驗證的」，附步驟與預期結果。

- 金鑰由使用者自己填入 `.env`。填好後代理可以代為執行 `stockwatch check`。
- 看板的版面與用詞是否順手。截圖能證明功能出現了，好不好用要你自己判斷。
- 看板在真實資料下的樣子。截圖一律用示範資料。
- 信號是否合理：挑一檔熟悉的股票，看被記下的信號是否符合對那天的印象。
- 收盤價與慣用的行情網站是否一致。

## 規格對照

各階段的驗收標準在設計方案 v2 第 11 節，硬性約束在第 12 節。每個 MR 的驗收標準與驗證計畫要寫明對應哪一條。
