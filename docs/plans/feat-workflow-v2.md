# 方案：工作流 v2

- 分支：`feat/workflow-v2`　MR 說明：`docs/mr/feat-workflow-v2.md`
- 需求來源：使用者 2026-12-06 在對話中描述的七步工作流，以及後續的決定（見 MR 說明「範圍」）。

這份是給實作者看的技術方案，每一批的段落要寫到「只看這一段加上它列出的檔案就能做完」。給使用者看的大方向在 MR 說明。

## 兩份方案的取捨

同一段需求，Claude（Opus 5.5）與 Gemini（agy `gemini-4-neon-xhigh`，唯讀模式）各自寫了一份方案，Claude 先寫完才讀 Gemini 的。

採用 Gemini 的：

- 送給 Gemini 的內容是已提交的檔案，逐一從 git 取出提交裡存的原始內容，寫到暫存資料夾，在那裡讓它讀（原本用 `git archive`，審查後改掉，原因見批次 1 末尾）。Gemini 的工作資料夾裡只有進了 git 的檔案，`.env`、`data/` 不在那裡。它能不能讀工作資料夾以外的檔案，由 agy 自己的權限規則決定。實測三種位置：工作資料夾旁的暫存檔，被擋下；使用者真正的版本庫（在 agy 設定裡列為信任的資料夾），用絕對路徑讀，也被擋下；agy 自己安裝資料夾裡的說明檔，讀得到。比 Claude 原本的「檢查工作區乾淨才放行」更直接，也不受工作區狀態影響。
- 包裝腳本分兩個子指令：`plan`（出方案）與 `review`（審一段提交範圍的差異）。
- 技術方案另放 `docs/plans/<slug>.md`，MR 說明只放批次摘要，免得使用者被技術細節淹沒。方案也不能放進證據資料夾，關卡會把它當成多餘的檔案擋下。
- 兩處多個 worktree 同時跑會互撞的地方：`mutate.py` 的暫存位置只依檔案的相對路徑決定；驗證審查員的說明寫死了 `$TMPDIR/recheck` 與 `$TMPDIR/audit`。
- worktree 裡不能 `git switch main`（main 已經在主資料夾檢出）。開工與合併後的步驟要改寫。
- 驗收腳本實測兩個 worktree：各有自己的 `.venv`、都沒有 `.env`、兩個看板同時開在不同連接埠。
- 子代理定義：實作者固定用 Sonnet 5.5 xhigh。Claude Code 的子代理定義支援 `model` 與 `effort` 欄位（官方文件確認）。
- 審查機制的可執行腳本與設定算 deep，工作流的說明文件算 standard。

採用 Claude 的：

- 關卡判斷分支時改看指令所在的資料夾。官方文件寫明：桌面版的 worktree 對話與中途切換 worktree 時，`CLAUDE_PROJECT_DIR` 指向主資料夾，只有 hook 輸入的 `cwd` 跟著 worktree 走。Gemini 方案只在文件裡禁止跨資料夾操作。
- 判斷 Gemini 有沒有成功，不能只看結束碼與輸出是否為空。實測過：唯讀模式下它一碰到被擋的動作，這一輪就以 `SUCCESS` 結束，回覆是空的或只有一句開場白，並在結果裡列出 `denied_actions`。要檢查這一欄。提示裡也要明說它不能執行終端機指令。
- e2e 在蓋章時強制執行：`BASELINE_CMD` 指向 `scripts/verify-full.sh`（`verify.sh` 加 `e2e.sh`），只改設定，關卡程式不用改。
- 每個 MR 的審查統計寫在自己的 MR 說明裡，不再在 `docs/review/log.md` 的同一張表尾端加列。同時開發時，每個 MR 都在同一處加一列，幾乎必定衝突；PR 頁面出現衝突時，使用者沒辦法自己解。
- 同步 main 用合併（`git merge origin/main`），不用 rebase，推送時才不需要強制推送。

兩份都不做的：

- 不讓關卡檢查「有沒有做雙方案、每批審查檔位」。這些靠 MR 說明與驗證審查員把關。
- 不寫包裝 wtp 的第二層指令，不另建記憶系統。
- 不單獨跑 `simplify`，併進 Opus 的審查。
- 原始的兩份方案不進 git，這裡只留取捨。

沒採用的 Gemini 提議：

- 在 `mr.conf` 集中設定 Claude 的模型名稱：沒有程式會讀它，模型由子代理定義與 `mr` 技能指定。只有 agy 的模型放進 `mr.conf`，因為腳本會讀。
- `tests/e2e/` 用 Streamlit 的 `AppTest` 寫一份快速 e2e：頁面邏輯已經在 `tests/test_dashboard.py` 用 `AppTest` 測了，再寫一份是重複。這裡的 e2e 專指從使用者實際用的指令啟動、用瀏覽器看頁面。
- 匯出後再掃一次金鑰：只匯出已提交的檔案，而 `verify.sh` 已經擋下金鑰與 `.env` 進 git。重複的掃描不加。
- 新增通用的 `code-reviewer` 子代理：Opus 的角度沿用內建的 `code-review` 技能；只為 quick 檔位定義一個唯讀的 Sonnet 審查員。

## 共同規則（每一批的實作者都要遵守）

- 先讀 `CLAUDE.md`、`REVIEW.md`、`VERIFY.md`。註解、錯誤訊息、文件一律繁體中文。
- Shell 腳本要相容 macOS 內建的 bash 3.2（沒有關聯陣列、沒有 `${var,,}`、`mapfile`）。變數名後面不要直接接中文字，寫成 `${var}中文`。
- 防護規則的預設方向是擋下：前提不成立（工具不存在、設定缺漏、輸入看不懂）一律失敗並說明，不安靜略過。
- 測試裡「應該被拒絕」的情境，一律檢查拒絕的理由文字，不只看結束碼。
- 反向檢查清單一項只弄壞一處，用 `python3 .claude/skills/mr/mutate.py <清單>` 跑過，每一項都要被抓到。
- 這台電腦設了 `HTTP_PROXY`、`HTTPS_PROXY`（127.0.0.1:7890）。測試不得連到外面；本機的連線檢查用 `curl --noproxy '*'`。
- 啟動的背景程式（看板、記錄器）結束時一定要關掉。
- 做完跑 `scripts/verify.sh`，全部通過才算完成。不要推送，不要切換分支。

## 批次

| 批 | 內容 | 檔位 |
| --- | --- | --- |
| 1 | Gemini 的唯讀包裝 `consult-agy.sh` | deep |
| 2 | 既有機制在多個 worktree 下正常運作：關卡改看指令所在的資料夾、反向檢查的暫存位置 | deep |
| 3 | wtp 設定、累積的 e2e、蓋章時跑 e2e | deep |
| 4 | `mr` 技能：新流程、MR 說明樣板、方案樣板 | standard（照規則應為 deep：主分支的 `REVIEW.md` 還沒有檔位表，每一批都當 deep） |
| 5 | 子代理與規則文件：實作者、quick 審查員、驗證審查員的批次模式、REVIEW／VERIFY／CLAUDE、審查紀錄 | standard（照規則應為 deep，理由同上） |
| 6 | 審查只用 Claude：檔位表與 `mr` 技能拿掉 Gemini 審查（開 PR 之後照使用者的決定加的） | deep |
| 7 | 拿掉本機關卡的推送檢查：GitHub 已擋下直接推送與強制推送 main（開 PR 之後照使用者的決定加的） | deep |

先做批次 1，後面的批次就能用它請 Gemini 審查。批次 6 起審查只用 Claude，不再送 Gemini 審查。

### 批次 1：`consult-agy.sh`

新增 `.claude/skills/mr/consult-agy.sh`、`.claude/skills/mr/consult-agy.test.sh`、`.claude/skills/mr/consult-agy.mutations.json`；修改 `.claude/mr.conf`。

用法：

```
consult-agy.sh plan   <提示檔> <輸出檔>
consult-agy.sh review <基準提交> <輸出檔> [補充說明檔]
```

在版本庫裡任何位置執行，作用在目前的 `HEAD`。

步驟：

1. 找到版本庫根目錄（不在版本庫裡就失敗），載入 `.claude/mr.conf`。`AGY_MODEL` 沒設或是空的就失敗。`agy` 找不到就失敗，訊息裡寫「找不到 agy」。
2. 用 `mktemp -d` 建暫存資料夾，`trap` 在結束時（成功或失敗）刪掉。匯出已提交的檔案：不複製工作區、不帶 `.git`（做法在審查後改過，見批次 1 末尾）。
3. 組提示：
   - `plan`：提示檔的內容。
   - `review`：基準提交要是有效的提交，否則失敗。把 `git diff <基準>..HEAD` 存成暫存資料夾裡的 `REVIEW-DIFF.patch`。提示是固定的審查指示：依 `REVIEW.md` 的標準只審這段差異；每個發現附檔案、行號、在什麼情境下出錯、嚴重度（重要／小問題／既有問題）；第一句先寫數量，沒有發現就說「沒有發現」。有補充說明檔就接在後面（例如這一批的方案段落）。
   - 兩種都在最後加上固定的工具限制：「你在唯讀模式下執行：不能執行任何終端機指令（會被拒絕，這一輪會中斷），也不能寫檔。只用讀檔、列目錄、搜尋檔案內容的工具。」
4. 在暫存資料夾裡執行：`agy -p "<提示>" --model "$AGY_MODEL" --mode plan --output-format stream-json --print-timeout "${AGY_TIMEOUT:-1800}s"`。標準輸出存進暫存資料夾外的另一個暫存檔。
5. 用 `python3 -I` 解析輸出（每行一個 JSON 事件）。以下任何一項不成立就失敗，並寫明是哪一項：
   - `agy` 的結束碼是 0。
   - 有一個 `"event": "result"` 的事件。
   - 它的 `result.status` 是 `SUCCESS`。
   - `result.denied_actions` 不存在或是空的。有的話列出被擋的動作名稱，訊息裡寫「被拒絕」。
   - `result.response` 去掉空白後不是空的。
6. 成功時把 `result.response` 寫進輸出檔，印一行摘要（模型、讀了幾個檔案、花了幾秒）。

`.claude/mr.conf` 加上：

```
# 第二意見用的外部模型（agy）。consult-agy.sh 讀取。
AGY_MODEL="gemini-4-neon-xhigh"
```

測試 `consult-agy.test.sh`（不連網）：在暫存資料夾建一個版本庫，裡面有已提交的檔案、被忽略的 `.env` 與 `data/x.db`、沒追蹤的 `notes.txt`，以及自己的 `.claude/mr.conf`。在 `PATH` 最前面放一個假的 `agy`：把收到的參數、所在資料夾、所在資料夾的檔案清單寫進記錄檔，再依環境變數 `FAKE_AGY` 吐出預錄的 stream-json。情境：

1. `plan` 正常：結束碼 0，輸出檔就是預錄的回覆；參數含 `--mode plan`、`--model <設定的模型>`、`--output-format stream-json`；所在資料夾不是版本庫本身；檔案清單有已提交的檔案，沒有 `.env`、`data/`、`notes.txt`、`.git`。
2. `review` 正常：提交 C1、C2 之後 `review C1`，假 agy 看到的 `REVIEW-DIFF.patch` 有 C2 的改動、沒有 C1 的改動。
3. 有 `denied_actions`：失敗，理由含「被拒絕」與動作名稱。
4. `status` 不是 `SUCCESS`：失敗並寫明。
5. 回覆是空的：失敗並寫明。
6. 沒有 `result` 事件（輸出到一半就斷了）：失敗並寫明。
7. 假 agy 結束碼不是 0：失敗並寫明。
8. `PATH` 上沒有 agy：失敗，理由含「找不到 agy」。
9. `mr.conf` 沒有 `AGY_MODEL`：失敗並寫明。
10. 不在版本庫裡執行：失敗並寫明。
11. `review` 的基準不是有效的提交：失敗並寫明。
12. 成功與失敗之後，暫存資料夾都被刪掉。做法：假 agy 把自己所在的資料夾路徑寫進記錄檔，事後檢查它不存在。

輸出格式比照 `.claude/hooks/mr-gate.test.sh`：每項不符印一行含「不符」的說明，最後一行是「通過 N 項，不符 M 項」之類的總結，有不符就以非 0 結束。

反向檢查清單 `consult-agy.mutations.json`（格式照 `.claude/skills/mr/mutate.mutations.json`），至少：拿掉 `--mode plan`；不檢查 `denied_actions`；不檢查 `status`；不檢查回覆是否為空；不檢查 `agy` 的結束碼；改成複製整個工作區而不是 `git archive`；不刪暫存資料夾；`AGY_MODEL` 空的也放行。

**審查後的修改（第 1、2 輪）**。原方案有四處被審查推翻，改成「整類問題一次擋掉」的做法：

- 提示檔與補充說明檔：原本「在版本庫裡就必須已追蹤」，但送出去的是工作區裡的內容，已追蹤檔案上沒提交的修改、只 `git add` 過的檔案、版本庫外的任意檔案（例如家目錄裡存著權杖的設定檔）都會被送出。改成只接受系統暫存資料夾裡、不在任何版本庫裡的檔案，其他一律拒絕。
- 匯出：`git archive` 會套用 `.gitattributes`（`export-ignore` 讓被審的檔案消失、smudge 過濾器會把加密的內容解開）。改成用 `git ls-tree` 列出每個檔案、`git cat-file blob` 寫出原始內容；符號連結與子模組一律失敗。差異加上 `--text` 並不讀屬性檔，`-diff` 屬性藏不住改動。
- 審查規則：原本只從 main 取 `REVIEW.md`、`CLAUDE.md`、`VERIFY.md`，但規則引用的設計方案仍讀到被審的版本。改成主分支根目錄的所有 `.md`；主分支優先用 `origin/main`。
- 解析：原本只認得事件名稱，步驟的種類與狀態沒有全部核對。改成步驟種類、狀態都要認得，每個步驟都要結束；`init` 事件宣稱的模型要等於設定的模型。

驗證：`bash .claude/skills/mr/consult-agy.test.sh` 全過；反向檢查每項都被抓到；用真的 agy 跑一次 `plan` 和一次 `review`（需要網路，結果不固定，只記在 MR 說明，不放進驗收腳本）。

### 批次 2：既有機制在多個 worktree 下正常運作

修改 `.claude/hooks/mr-gate.sh`、`.claude/hooks/mr-gate.test.sh`、`.claude/hooks/mr-gate.mutations.json`、`.claude/skills/mr/mutate.py`、`.claude/skills/mr/mutate.test.sh`、`.claude/skills/mr/mutate.mutations.json`。

1. 關卡 `hook()` 目前是 `enter_repo "${CLAUDE_PROJECT_DIR:-${cwd:-$PWD}}" || exit 0`。改成先用 hook 輸入的 `cwd`；`cwd` 是空的或不在任何版本庫裡，才退回 `CLAUDE_PROJECT_DIR`，再退回 `$PWD`。加註解說明原因：桌面版的 worktree 對話與中途切換 worktree 時，`CLAUDE_PROJECT_DIR` 仍指向主資料夾，只有 `cwd` 跟著指令走。
   測試新增一個可以分別指定 `cwd` 與 `CLAUDE_PROJECT_DIR` 的 `decide` 版本，並在測試用的版本庫建一個連結的 worktree（分支 `feat/wt`）。情境：
   - 對話在主資料夾（在 main 上）啟動，指令在 worktree 執行 `git commit -m x`：放行。
   - 同上，執行 `gh pr create`，`feat/wt` 沒蓋章：擋下，理由含「feat/wt」。
   - 在 worktree 裡蓋章之後，同上的 `gh pr create`：放行（蓋章紀錄在各 worktree 共用的位置）。
   - 對話在 worktree 啟動，指令在主資料夾（main）執行 `git commit -m x`：擋下，理由含「不要直接在 main 上提交」。
   - `cwd` 不在任何版本庫裡、`CLAUDE_PROJECT_DIR` 是主資料夾（main）：`git commit -m x` 擋下。
   反向檢查清單加一項：改回 `CLAUDE_PROJECT_DIR` 優先。
2. `mutate.py` 的 `scratch_base(spec)` 只拿 `spec["source"]` 算雜湊，兩個 worktree 同時對同一個檔案跑反向檢查時會搶同一個鎖，第二個會說「另一個反向檢查正在對…執行」並結束。改成 `scratch_base(root, spec)`，雜湊 `f"{root.resolve()}:{spec['source']}"`；呼叫處傳入 `root`。保留「同一個位置重複使用」的設計（docstring 有說明原因）。
   測試：兩份不同位置的版本庫副本，同時對同名的檔案跑 `mutate.py`（測試指令會停 2 秒，確保時間重疊），兩個都要成功。反向檢查清單加一項：雜湊不含 `root`。

#### 審查後的修正（第 1–3 輪，以及第 3 輪修正後 Opus 的檢查）

上面第 1 點「先用 cwd」的做法被審查推翻：cwd 指到外部版本庫時，關卡會載入那裡的設定檔，等於讓別的版本庫改寫規則。最後的做法：

- 版本庫以 `CLAUDE_PROJECT_DIR`（專案）為準。cwd 是同一個版本庫的 worktree（git common dir 相同）才改用 cwd；設定檔只從專案載入。
- cwd 在別的版本庫（另一份複本、巢狀版本庫）時，要判斷的指令一律詢問，不拿專案的分支頂替（第 2 輪找到：頂替時，外部複本設了 `remote.origin.push` 就能推到遠端的 main）。
- 先跑 deny 規則（在 main 上提交、合併未蓋章分支、未蓋章開 PR），之後才看「換資料夾」：指令裡有 `cd`、`chdir`、`git -C`、`--git-dir`、`--work-tree`、`env --chdir`、`GIT_DIR` 這類寫法就詢問。提交訊息、PR 標題與內文裡的文字也算（第 3 輪：第 2 輪曾把這些文字拿掉再判斷，四位審查員都證明拿掉的方式看錯引號，會把真的 `cd <主資料夾> && git commit` 藏起來；使用者決定拿掉這一步，接受多問）。
- 認得是要判斷的指令（提交、合併、改寫歷史、推送、開或合併 PR），卻不是標準寫法時詢問（例如 `command gh pr create`、`LANG=C git commit` 在 main 上、`GH_REPO=…`）。
- 找不到版本庫、專案錨點失效、沒有 `jq`：要判斷的指令詢問。
- 判斷「是不是要判斷的指令」時，選項的值可以有引號包住的 `;`、`&`、`|`，也可以從字中間開始加引號（`git -c user.name="A B" push`）。第 3 輪安全審查實測：舊版認不出這種推送，真的推到了遠端 main。
- `gh pr new`（`gh pr create` 的內建別名）比照 `gh pr create`。
- 第 3 輪修正後 Opus 的檢查：重導向裡的 `&`（`2>&1`、`>&2`）與指令替換 `$(…)` 裡的 `|` 不是指令的分隔；`git … push` 的形狀認不出時一律當成推送詢問，只放行明確知道不是推送的 `git stash push` 與 `git log`、`grep`、`show`、`diff` 後面的 push；`glab mr accept`（合併的別名）比照合併；推送的參數到換行為止。收尾時驗證審查員找到：例外命中時不能把整段比對結果拿掉（裡面可能跨過換行或 `$( )` 還有真的推送），只拿掉開頭的 `git` 再從那裡接著比對；備用的偵測不跨引號外的換行（換行和 `;` 一樣是指令的分隔），否則長指令會慢到超過 hook 的時限。
- 使用者決定：刻意偽裝的寫法（引號拆字、別名、`eval`、包一層直譯器）不再列舉追，記成已知限制，另開 MR 改成在 git 端檢查。
- `mutate.py` 的雜湊改成版本庫實體路徑與檔名以 NUL 分隔（冒號會撞名）。

驗證：`bash .claude/hooks/mr-gate.test.sh`、`bash .claude/skills/mr/mutate.test.sh` 全過；兩份反向檢查清單全部被抓到。

### 批次 3：wtp、e2e、蓋章時跑 e2e

新增 `.wtp.yml`、`scripts/e2e.sh`、`scripts/e2e.test.sh`、`tests/e2e/dashboard-demo.sh`、`scripts/verify-full.sh`；修改 `.claude/mr.conf`。

1. `.wtp.yml`：

   ```yaml
   version: "1.0"
   defaults:
     base_dir: "../mstock-worktrees"
   hooks:
     post_create:
       - type: command
         command: "uv sync --frozen --quiet"
   ```

   檔頭註解說明：不複製也不連結任何檔案。`.env` 與真實資料只留在主資料夾，worktree 一律用示範資料開發。已實測：v2.11.1 用這份設定建立的 worktree 有 `.venv`、沒有 `.env`，`wtp remove --with-branch` 會一併刪掉分支。
2. `tests/e2e/dashboard-demo.sh`：第一個 e2e 案例，介面是 `bash tests/e2e/<案例>.sh <暫存資料夾>`。內容取自 `docs/mr/feat-dashboard-skeleton/accept.sh` 第三、四段：載入 `scripts/demo-dashboard.sh`，用 `demo_dashboard_start` 啟動示範看板，`demo_shot` 拍首頁與個股頁，`--expect-text` 用同樣的文字；然後關掉看板，確認紀錄裡沒有 `Traceback`、`Error`、`Exception`。截圖寫進暫存資料夾。
3. `scripts/e2e.sh [案例資料夾]`（預設 `tests/e2e`）：依檔名排序逐一執行 `*.sh`，每個給一個新的 `mktemp -d`，結束後刪掉。每個案例印「通過」或「失敗」與名稱；失敗時印出該案例最後 20 行輸出。一個案例都沒有就失敗（「沒有任何 e2e 案例」）。全部通過時最後一行是「e2e：N 個案例全部通過」。
4. `scripts/e2e.test.sh`：用暫存的案例資料夾測 `e2e.sh`：沒有案例時失敗且理由正確；一個會失敗的案例讓整體失敗，輸出有它的名稱；兩個都通過時成功，最後一行正確；資料夾不存在時失敗。
5. `scripts/verify-full.sh`：先跑 `scripts/verify.sh`，再跑 `scripts/e2e.sh`，任何一個失敗就失敗。檔頭寫明：這是蓋章時跑的完整檢查；平常開發跑 `verify.sh` 就好。
6. `.claude/mr.conf`：`BASELINE_CMD="scripts/verify-full.sh"`，附註解。

驗證：`bash scripts/e2e.test.sh` 全過；`scripts/e2e.sh` 通過；在暫存副本裡把首頁的「觀察名單」改掉，`scripts/e2e.sh` 要失敗；在暫存的複本裡用 `wtp` 建兩個 worktree，各有 `.venv`、都沒有 `.env`，兩個看板同時啟動在不同連接埠（寫進驗收腳本）。

**第 1 輪審查後的修正**（Opus、驗證審查員；安全審查沒有發現；Gemini 這一輪因為 agy 輸出了腳本不認得的步驟種類而失敗，批次 1 的修正提交後重跑）：

- 完整檢查不能被安靜削弱：`verify.sh` 在關卡自我測試缺檔時失敗；`verify-full.sh` 每一步在清空的環境（明列的允許清單）裡執行，呼叫者設的略過變數傳不進去，輸出裡的「略過」一律印出；版本庫裡沒列進清單的 `*.test.sh` 算失敗。新增 `verify-full.test.sh` 與反向檢查清單。
- `serve.sh`：服務在自己的程序群組裡啟動，停止時收掉整個群組；就緒後用 `lsof` 確認在連接埠聆聽的是自己的程序樹，避免多個工作區搶到同一個連接埠時打到別人的看板。新增 `serve.test.sh` 與反向檢查清單。
- 看板的連接埠（產品程式，範圍只限 `cli.py` 的一處）：審查員實測兩個工作區用平常的指令同時開看板時，第二個因為 8501 被占用而結束。原因是我們一律把連接埠傳給 Streamlit，它就不會自動往後找。改成沒指定 `--port` 時不傳。這是主對話自行決定的細節，記在 MR 說明。
- 不做：e2e 案例沒有整體時限，記為已知限制。

### 批次 4：`mr` 技能

修改 `.claude/skills/mr/SKILL.md`、`.claude/skills/mr/mr-template.md`；新增 `.claude/skills/mr/plan-template.md`。

`SKILL.md` 改成下面的流程，其餘既有的原則與細節（證據、關卡、處置分類、三輪上限、合併規則）保留：

- **角色**：主對話（Opus）負責方案、拆批、檢查實作者的結果、處理發現、寫 MR 說明；`batch-implementer`（Sonnet）負責每一批的實作；審查者見 `REVIEW.md` 的檔位表。`<slug>`（分支名把斜線換成連字號）在 `SKILL.md` 定義一次，方案與 MR 說明的路徑統一寫 `docs/plans/<slug>.md`、`docs/mr/<slug>.md`。
- **A 開工**：
  - 主資料夾一直停在 main，放 `.env`，只用來開新的 worktree 與看真實資料；不在主資料夾寫程式。
  - 開新功能：在主資料夾 `[ "$(git branch --show-current)" = main ] && git pull --ff-only origin main && wtp add -b <類型>/<名稱> main`（不在 main 就停下），再到新的終端機 `cd <主資料夾> && d=$(command wtp cd <類型>/<名稱>) && [ -n "$d" ] && [ ! "$d" -ef . ] && cd "$d" && claude`（名稱打錯、沒印出路徑、或印出的是主資料夾本身，整行都會停下；比對用 `pwd -P` 取實際路徑）。一個 worktree 一個對話。
  - 已經在 worktree 裡時，不要 `git switch main`（main 在主資料夾檢出，git 不允許）。
  - **雙方案**：把使用者的原話加上要讀的檔案，寫成一份提示；Claude 寫自己的方案，同時用 `consult-agy.sh plan` 請 Gemini 出一份。Claude 先寫完自己的再讀 Gemini 的。合併寫進 `docs/plans/<slug>.md`（樣板 `plan-template.md`），含「兩份方案的取捨」。原始的兩份不進 git。
  - **拆批**：每批一件事，寫明檔案、做法、驗證、檔位。每批的段落要讓實作者只看它就能做完。非測試程式碼每批以 150–300 行為目標。
  - MR 說明、驗收腳本、驗證計畫照舊，MR 說明多一節「批次」摘要。
- **B 逐批**：
  1. 用 `batch-implementer` 實作這一批（交給它方案路徑、批號與工作區的絕對路徑）。回來後主對話對照方案看差異、跑 `scripts/verify.sh`，提交這一批（一批一個提交，修正另外提交）。
  2. 這一批有看得見的變化，就擴充驗收腳本，執行 `.claude/hooks/mr-gate.sh evidence`，用 Read 打開每張截圖與輸出。
  3. 依檔位審查，範圍是 `<這批的起點>..HEAD`（第一批的起點是草稿提交之前的提交），審查前全部變更都已提交；審查者同時啟動。檔位、審查者與加跑 `security-review` 的條件，以 `REVIEW.md` 的「檔位與審查者」為準，不在這裡另抄。
  4. 處理發現（分類照舊），修正後只審新的差異。每批最多三輪。
- **C 收尾**（順序：先做完會改動檔案的事，再取證據、最終審查）：1 同步 `origin/main`（有衝突，或合併進來的改動碰到任何一批改過的檔案，就把合併提交用相關批次裡最高的檔位審查一次）；2 補齊檢查（對照實際差異補審檔位判低的批次、把以後仍要成立的檢查收進測試或 `tests/e2e/`、回饋到機制；這些改動照檔位審查）；3 重新取得證據；4 完成 MR 說明；5 `verification-auditor` 最終模式；6 `mark`（會跑 `verify-full.sh`，包含 e2e）、推送、開 PR。比對範圍一律用 `origin/main`。
- **合併之後**：在主資料夾的終端機（不是在 worktree 的對話裡 `cd` 過去）`git pull --ff-only origin main`、`wtp remove --with-branch <分支>`。
- `security-review` 需要 `origin/HEAD`：執行一次 `git remote set-head origin -a`。這個參照所有 worktree 共用，不要刪。
- MR 說明的「風險等級」照填低／中／高（關卡要檢查），判法寫在 `REVIEW.md`：碰到任何一層高風險路徑就是高，否則有 standard 的批次是中，只有 quick 是低。

`mr-template.md`：頭部加「方案：`docs/plans/<slug>.md`」；新增「批次」一節（批｜內容｜檔位｜提交範圍｜驗證審查員核對通過的提交｜審查結果）；「自審結果」最後加一行審查統計（原本寫在 `docs/review/log.md` 的那一列：輪數、發現數、處置、寫回機制的改進）。關卡要求的章節名稱不能改。

`plan-template.md`：需求來源、兩份方案的取捨、共同規則、批次表與每批段落（檔案、做法、驗證、檔位）。

驗證：這個 MR 自己的 MR 說明照新樣板寫，最後由關卡的 `mark` 檢查；文件裡提到的每個檔案與指令都存在。

**批次 4 補充：開發這個 MR 時學到的，要寫進 `SKILL.md`**

（批次 6 起審查不再送 Gemini：下面關於 `consult-agy.sh review` 的那一條不再適用，「三個審查者」也少了 Gemini。）

- `consult-agy.sh` 的提示檔與補充說明檔，一律寫進 `consult-agy.sh prompt-dir` 印出的專用資料夾（批次 1 第 3 輪改成這樣，其他位置的檔案會被拒絕；腳本不限制輸出檔的位置，但輸出檔也放那裡，輸出與失敗時的 `.agy-raw.*` 才不會落進版本庫）。`plan` 約 2–5 分鐘，`review` 約 10–20 分鐘，超過前景指令的時限，一律在背景執行，等完成通知，不要輪詢。
- `consult-agy.sh review <起點>` 審的是 `<起點>..HEAD`，審查前全部變更都要已提交，沒有例外。同一條分支上，下一批提交之前先送審這一批；如果下一批已經提交了，在臨時的 detached worktree（`git worktree add --detach <臨時路徑> <這批最後的提交>`）裡執行，用完移除。二進位檔在差異裡只有一行，不必顧慮截圖撐大差異。
- 並行（選用）：下一批與正在審查的批次不碰同一個檔案時，可以在不帶分支的臨時 worktree（`git worktree add --detach <臨時路徑> HEAD`）裡同時實作；等功能分支上那一批的審查與修正都提交完，才用 `git -C <臨時路徑> add -A && git -C <臨時路徑> diff --cached --binary | git apply --index` 帶回功能 worktree，確認差異後在功能 worktree 提交，再 `git worktree remove --force <臨時路徑>`。建好臨時 worktree 後先執行 `uv sync --frozen --quiet`；帶回之後重跑 `scripts/verify.sh`、對照方案、比對反向檢查清單的名稱才提交。不需要跨資料夾提交。修正也可以這樣做。預設照順序做。
- 實作者回來後，主對話除了看差異，還要比對反向檢查清單前後的項目名稱；任何被刪掉或放寬的項目都要有理由。這個 MR 裡有一次實作者重寫清單時掉了約 14 項，回報卻寫「淨減 3 項」。
- 三個審查者的發現先去重、歸類，再一次交給實作者，不要每個審查者回來就送一次。
- 每批的修正以「換掉整類問題的做法」為原則，不要逐個補洞；逐個補洞會讓下一輪找到同類的另一個洞。
- 在 worktree 的對話裡，git 指令直接在自己的資料夾執行。`cd <別處> && git commit`、`git -C <別處> commit` 這類換資料夾的提交、合併、推送、開 PR，關卡一律要求使用者確認。
- 到了三輪上限問使用者時，講清楚是「第幾批的程式碼審查」到了上限（不是方案審查），以及這幾輪的發現怎麼變化（例如從基本錯誤變成罕見情況），再給選項。

### 批次 5：子代理與規則文件

新增 `.claude/agents/batch-implementer.md`、`.claude/agents/quick-reviewer.md`；修改 `.claude/agents/verification-auditor.md`、`REVIEW.md`、`VERIFY.md`、`CLAUDE.md`、`docs/review/log.md`。

- `batch-implementer.md`：`model: sonnet`、`effort: xhigh`。輸入是方案路徑、批號與工作區的絕對路徑（開始時確認 `git rev-parse --show-toplevel` 等於它、分支不是 main（detached 可以）、而且它是另外建的 worktree，不是主資料夾：`--absolute-git-dir` 與 `--git-common-dir` 不一樣）。只做這一批；遵守方案的「共同規則」；測試的預期值要獨立算出來；做完跑 `scripts/verify.sh`；不提交、不推送、不切換分支、不碰主資料夾；回報改了哪些檔案、跑了哪些驗證與結果、沒做到的事。
- `quick-reviewer.md`：`model: sonnet`、`effort: xhigh`、`tools: Read, Grep, Glob`（不給 Bash，確保不會改檔）。輸入是提交範圍；呼叫者把 `git diff` 與主分支版本的 `REVIEW.md`（`git show origin/main:REVIEW.md`）存成檔案交給它。依主分支版本的 `REVIEW.md` 回報，並逐檔做兩個檢查（不在第一、二層、在 quick 放行清單上），任何一項不成立就回報擋下性的「不符合 quick」；每個檔案也對照 `security-review` 的加跑條件。主分支版本沒有檔位表時一律回報不符合 quick。
- `verification-auditor.md`：加兩種模式。批次模式：呼叫者給提交範圍與這一批的驗收項，只核對這些。批次模式自己判檔位（看檔案清單加差異內容，對照主分支版本的 `REVIEW.md`，和呼叫者給的取較高者，判不了就當 deep，主分支版本沒有檔位表時每一批都當 deep；判出 deep 就做反向檢查，檔位判低與該加跑 `security-review` 都列為重要發現；呼叫者要告知有沒有加跑 `security-review`）。最終模式：只看整份 MR 說明的聲明、範圍與「這些檢查抓不到什麼」；驗收腳本一律在最終 HEAD 重跑，其他耗時檢查只有「該批的『驗證審查員核對通過的提交』欄有值，而且那個提交到 HEAD 之間只改了 MR 說明、它的證據資料夾、`docs/review/log.md`」才可以不重做（不借用 `NEUTRAL_PATHS`），並檢查 MR 說明有交代雙方案、各批檔位與實際差異相符。暫存位置一律用 `mktemp -d`，把印出的路徑寫進之後的指令（殼層變數不會帶到下一次呼叫），不要用固定的 `$TMPDIR/recheck`、`$TMPDIR/audit`，因為同時有好幾個對話在跑。
- `REVIEW.md`：「高風險路徑」拆成兩層，第一層預設擋下：`src/`、`tests/`、`docs/` 以外的所有檔案都是 deep（例外只有說明文件：根目錄的 `*.md`、`.claude/skills/**/*.md`、`.claude/agents/*.md`；這些的 frontmatter 只有 `name`、`description` 的文字改動算第二層，其他欄位改到就是 deep；`tools` 含 Bash、Edit 或 Write 的子代理定義整份都是 deep，因為正文的可執行清單就是它實際的權限），`src/`、`tests/`、`docs/` 裡另外列入 deep 的有金鑰與任何對外請求與主機設定、`migrations/`、`engine/metrics*`、`engine/rules*`、`portfolio/`、任何 `conftest.py`、`tests/e2e/`、`*.mutations.json`（驗收腳本不一律算 deep：它會啟動程式，依加跑條件一定加跑 `security-review`；碰到金鑰、對外請求、刪改資料時照上面算 deep）；工作流的說明文件（含 `docs/plans/` 與代理會自動載入的指示檔 `CLAUDE.md` 等）至少 standard，不能用 quick。加一張檔位與審查者的對照表，quick 只放行清單上的項目（新增的單元測試、`docs/` 說明文件、工具產生的純格式調整），而且批次裡的每個檔案都不在第一、二層；程式碼的註解與 docstring 不放行。
- `VERIFY.md`：登記 `consult-agy.sh`、`scripts/e2e.sh` 與 `tests/e2e/`（怎麼加案例；能用 pytest 跑的端到端，例如指令配 `fake` 資料源，放進 `tests/` 跟著 `verify.sh` 跑；要啟動看板與瀏覽器的才放 `tests/e2e/*.sh`）、`verify-full.sh` 在蓋章時跑、worktree 的注意事項（`.env` 只在主資料夾、連接埠自動挑選、各 worktree 有自己的 `.venv`）。「審查機制本身」那一列加上新的測試與反向檢查清單。
- `CLAUDE.md`：工作流程一節改成新流程的摘要（開新功能的兩行指令、主資料夾的角色、模型分工、合併後清理）；指令一節加 `scripts/e2e.sh`、`scripts/verify-full.sh`。
- `docs/review/log.md`：說明每個 MR 的審查統計改寫在 MR 說明的「自審結果」，這張表保留舊紀錄、不再新增；跨 MR 的「反覆出現的問題」「逃逸問題」「待辦」照舊。待辦加上這次新增的已知限制。

驗證：文件裡提到的每個檔案、指令、子代理都存在；改過子代理定義後，啟動時先請它回報自己的模型與工具，確認是新版。

**批次 5 補充**

- `batch-implementer.md` 加一條：一律不刪除、不放寬既有的反向檢查項；程式改動讓某一項的比對字串失效時，更新那一項；認為某項該拿掉就保留不動、回報給主對話決定。可以執行的指令改成正面列出（唯讀的 git、測試與檢查、`mktemp -d`），不可以的是改變 git 狀態或歷史的指令、`mr-gate.sh` 的 `evidence` 與 `mark`、`gh`、`wtp`；禁止清單永遠優先，方案「驗證」段的指令不在清單上就不跑、回報由主對話執行。
- `VERIFY.md` 目前寫著「這些測試與清單不在基線檢查裡，蓋章時不會自動跑」，批次 3 之後不再成立：改成蓋章時由 `scripts/verify-full.sh` 執行，並列出它跑的自我測試清單。也登記 `scripts/e2e.mutations.json`。
- `docs/review/log.md` 的待辦加上這個 MR 的已知限制（收尾時由主對話補齊清單）。

### 批次 6：審查只用 Claude（開 PR 之後加的）

使用者在 PR #3 開出之後決定：「審核把 gemini 去了吧，以後只需要 Claude 來進行審核」；問到要不要順便放寬其他審查規則時，選了都不放寬。

修改 `REVIEW.md`、`.claude/skills/mr/SKILL.md`、`VERIFY.md`。

- `REVIEW.md`：檔位表 deep、standard 兩列拿掉 `consult-agy.sh review`（Gemini），加一句「審查只用 Claude」。其他審查者、quick、加跑 `security-review` 的條件不動。
- `SKILL.md`：拿掉送 Gemini 審查的步驟；`consult-agy.sh` 只用在階段 A 的雙方案。被拿掉那一步裡定義的臨時 worktree 路徑，搬到並行一段。
- `VERIFY.md`：`consult-agy.sh` 只登記 `plan`，註明 `review` 留著不用。
- `consult-agy.sh` 本身、它的測試與反向檢查清單不動（改它是第一層，留待下次改這支腳本時拿掉 `review`）。
- 審查後加：`SKILL.md` 的蓋章並提 MR 一步補上「PR 開出之後又有新提交：新批次照階段 B 審查，重取證據、以最終模式重新核對，再蓋章、推送，最後用 `gh pr edit` 從 MR 說明重寫內文」。

驗證：檔位表只拿掉了 Gemini、其他規則一字未動；`SKILL.md` 有 PR 開出之後又有新批次時的步驟，而且包含重做最終核對；`SKILL.md` 沒有送 Gemini 審查的步驟；沒有指向已刪內容的引用；各文件對「誰審查」說法一致；`scripts/verify.sh` 通過。

檔位：deep。只改說明文件，本來是第二層；但主分支的 `REVIEW.md` 還沒有檔位表，照規則每一批都當 deep。

### 批次 7：拿掉本機關卡的推送檢查（開 PR 之後加的）

背景：使用者 2026-12-13 把庫改成公開。main 的規則（GitHub ruleset）照使用者同意改成：禁止刪除、禁止強制推送、合併前必須經過 PR，不設可以略過的名單（`gh api repos/jing-ideas/mstock/rulesets/28822324`；有管理權限的帳號仍能改掉或刪掉規則）。直接推送與強制推送 main 由 GitHub 擋下。本機關卡的推送檢查當初是因為 GitHub 沒有保護才做的，使用者要求「把所有相關的分支保護的都刪了，保持工作流簡潔」，選了把它一起拿掉。

修改（交給實作者）：

- `.claude/hooks/mr-gate.sh`：
  - 拿掉推送的整段：`ROUTINE_PUSH`、`routine_branch`、`GATED_PUSH`、`SEGSPAN`、`LOOSE_PUSH`、`NOT_PUSH`、`LINE_GIT`，以及 hook 結尾「推送：只放行一種標準寫法」之後的全部檢查。只被推送用到的片段（例如 `GOPT`、`GVAL`、`WCH`、`WFIRST`、`ARGSPAN`）一併拿掉；仍被別處用到的保留。
  - `GATED_GIT` 不再含 push（與 `GATED_GIT_NOPUSH` 合併成一個）；`is_gated` 不再看推送。推送不是關卡要判斷的指令：換了資料夾、在別的版本庫執行的推送也不問。
  - 檔頭的規則說明改成：不在 main 上提交；沒蓋章不能開 MR，也不能合併進 main；合併交給使用者確認。寫明推送不檢查，遠端主分支由代管平台的規則保護。
  - 其他規則（提交、合併、改寫歷史、開 MR、合併 MR、換資料夾、別的版本庫、沒有 jq）的行為不變。
- `.claude/hooks/mr-gate.test.sh`：拿掉只測推送的情境。以推送當例子測其他規則的（換資料夾、別的版本庫等），改用 commit 或 gh pr create 測同一條規則，不能讓那條規則少了測試。加幾條「推送一律放行」的情境（`git push --force origin main`、換資料夾再推送、`-c` 的值是指令替換再推送）。
- `.claude/hooks/mr-gate.mutations.json`：拿掉弄壞推送檢查的項目。其他項目的比對文字因為程式改寫而失效時，更新比對文字，要弄壞的事不變。不得刪除或放寬與推送無關的項目。
- `docs/mr/feat-workflow-v2/accept.sh`：情境六的「git push -u origin main（在外部版本庫裡）」改成另一個關卡要判斷的指令（例如 `git merge feat/x`），其餘不動。

主對話同時改文件：`CLAUDE.md`、`.claude/mr.conf` 的「私有庫」改成「公開庫」；`SKILL.md` 拿掉「推送只有這一種寫法會直接放行」與「主分支在平台上要設分支保護」；`docs/review/log.md` 刪掉分支保護、本機推送關卡的已知限制與重做關卡的待辦；MR 說明跟著改。

驗證：`bash .claude/hooks/mr-gate.test.sh` 全過；`python3 .claude/skills/mr/mutate.py .claude/hooks/mr-gate.mutations.json` 全部抓到；`scripts/verify.sh` 通過。主對話另外用拿掉前後的關卡比對一組不是推送的指令（提交、合併、開 MR、合併 MR、換資料夾、別的版本庫），結果要相同。

檔位：deep（第一層：關卡、測試、反向檢查清單、驗收腳本）。

#### 審查後的修正（3 輪，以及之後 Opus 的兩次檢查與最終核對）

範圍比原本寫的大，細節與每一項發現在 MR 說明第 8 節批次 7（7-1～7-34、F-13～F-17）：

- **同名的 tag 會頂替主分支的短名字**（GitHub 的規則不管 tag）：流程裡指主分支的指令都改寫完整的名字（`CLAUDE.md`、`SKILL.md`、`VERIFY.md`、`verification-auditor.md`、`quick-reviewer.md`：拉取用 `refs/heads/main`，比較與讀規則用 `refs/remotes/origin/main`），收尾的 fetch 加 `--no-tags`。啟動審查者之前先確認 `origin/HEAD`、`origin/main`、`main` 解析成預期的完整名字（內建的 `security-review` 用短名字 `origin/HEAD`）。審查範圍的起點寫完整的 SHA，只有短的 SHA 時換成完整的那一步多了警告就停下。
- **關卡判斷目前分支**：新增 `head_branch`，用完整的名字，只拿掉 `refs/heads/` 前綴（`git symbolic-ref --short` 在有同名 tag 時會印 `heads/main`）；hook、`evidence`、`mark`、`status` 都改用它。替目前分支找章時解析 `refs/heads/<分支>`；合併的參數照使用者寫的名字找章，和 `git merge` 實際合併的對象一致。
- **批次實作者確認不在 main 上**：改用清單內的 `git rev-parse --symbolic-full-name HEAD` 比 `refs/heads/main`。
- **測試**：關卡的每一條擋下與詢問都有一項推送在前面的測試（推送遮不住別的規則）；有同名 tag 時照樣認得分支、照樣對得上章；已蓋章的分支加上沒蓋章的提交一起合併要擋下。每一項都有對應的反向檢查。
- **待辦補回與補充**：批次 7 一度把與推送無關的關卡漏洞連同重做關卡的待辦刪掉，補回成「關卡已知、還沒修的寫法」，並補上審查實測到的同類寫法。
