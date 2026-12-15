---
name: mr
description: 程式變更的完整流程：在自己的 worktree 開工、雙方案與拆批、逐批實作與分檔審查、收尾取得成果證據、寫 MR 說明並通過關卡，最後開 PR 交給使用者決定是否合併。使用者要求實作功能、修 bug、重構、提 MR 或準備合併時使用。
argument-hint: "[start <任務說明> | finish]"
---

# MR 自審流程

目的：讓使用者只需要看 MR 說明的大方向。交付與正確性由看得見的成果、可重複執行的證據與獨立審查來保證，而不是靠人讀程式碼。

這份流程與專案無關。專案特有的內容放在三個檔案：

- `CLAUDE.md`：專案是什麼、慣例、指令。
- `REVIEW.md`：在這個專案裡「失敗」長什麼樣、高風險路徑與檔位、略過路徑。
- `VERIFY.md`：這個專案的成果在哪裡、怎麼取得證據、驗證配方與全域不變量。

四條原則：

1. 成果要看得見。功能做完，必須在使用者會看的地方（畫面、指令輸出、報告）實際出現，並留下截圖或實際輸出。測試通過不等於交付。
2. 沒有證據，就不能說「完成」或「已驗證」。證據是執行過的指令與它的原始輸出、測試名稱、截圖。
3. 驗證要有鑑別力：程式寫錯或功能沒做出來時，這個檢查必須會失敗。
4. 審查深度看變更本身的風險，不看作者有多大把握。

成果驗收與正確性驗證的做法都在 [verification-ladder.md](verification-ladder.md)，開工前先讀。

## 約定

- `<slug>`：分支名把斜線換成連字號，例如 `feat/foo` 的 `<slug>` 是 `feat-foo`。方案放在 `docs/plans/<slug>.md`，MR 說明放在 `docs/mr/<slug>.md`，成果證據放在 `docs/mr/<slug>/`。
- `refs/remotes/origin/main`：主分支在遠端的版本（主分支不叫 `main` 時，換成 `.claude/mr.conf` 的 `MAIN_BRANCH`）。所有「對主分支比較」都用它，不用本機的 `main`；還沒有遠端時才改用本機的 `refs/heads/main`。指令裡一律寫完整的名字，不寫 `origin/main` 或 `main`：git 找名字時 tag 排在前面，名叫 `origin/main` 或 `main` 的 tag 會頂替它，代管平台保護主分支的規則管不到 tag。
- 殼層變數不會帶到下一次 Bash 呼叫。需要路徑時，執行一次、把印出的絕對路徑直接寫進之後的每個指令；不要寫成「這次存進變數、下次再用」。

## 分工與審查檔位

- **主對話**（Opus）：出方案、拆批、檢查實作者交回的東西、處理審查發現、寫 MR 說明。
- **`batch-implementer`**（Sonnet）：實作每一批，修正也交給它。
- **審查者**依每一批的檔位決定。哪些改動是哪一檔、每一檔由誰審、什麼情況加跑 `security-review`、MR 說明的風險等級怎麼判，都以 `REVIEW.md` 的「高風險路徑」與「檔位與審查者」兩節為準，這裡不另抄。
- `consult-agy.sh` 在 `.claude/skills/mr/`：把已提交的內容送給 Gemini（agy），請它在唯讀模式下出方案。只用在階段 A 的雙方案；審查只用 Claude，不用它的 `review`。
- 不要自動使用 `max` 或 `ultra` 等級。不單獨跑 `simplify`，整理類的意見併在 `code-review` 裡。
- 審查者必須是全新脈絡，不能是寫這段程式的同一段對話。

## 階段 A：開工（寫程式之前）

1. **在自己的 worktree 開工。** 主資料夾一直停在 main，放 `.env`，只用來開新的 worktree 與看真實資料，不在裡面寫程式。一個功能一個 worktree、一個終端機、一個對話。在主資料夾（工作區要乾淨）執行下面這行。類型用 feat、fix、refactor、docs、chore；開頭先確認主資料夾停在 main，不在 main 就整行停下（先 `git switch main`），免得從舊的 main 開工。拉取寫 `refs/heads/main` 而不是 `main`：遠端若有名叫 main 的 tag，寫 `main` 會拉到那個 tag，代管平台保護主分支的規則管不到 tag：

   ```bash
   [ "$(git branch --show-current)" = main ] && git pull --ff-only origin refs/heads/main && wtp add -b <類型>/<名稱> main
   ```

   接著把下面這行交給使用者，在新的終端機執行（先把 `<主資料夾>` 換成實際路徑），並把使用者的原話帶過去，新的對話從第 2 步接手。用 `command wtp`，因為裝了 wtp 的殼層設定之後，`wtp` 是殼層函式，放在 `$(…)` 裡什麼都不印、結束碼還是 0。名稱打錯、沒印出路徑、或印出的就是主資料夾本身，整行都會停下，不會在原地啟動 claude。`-ef` 比的是兩個資料夾是不是同一個，所以從不同大小寫或符號連結進主資料夾，也擋得住（bash 內建的 `pwd -P` 會保留打進去的大小寫，不能拿來比）：

   ```bash
   cd <主資料夾> && d=$(command wtp cd <類型>/<名稱>) && [ -n "$d" ] && [ ! "$d" -ef . ] && cd "$d" && claude
   ```

   worktree 沒有 `.env`，一律用示範資料開發。已經在 worktree 裡時不要 `git switch main`：main 已在主資料夾檢出，git 不允許。在 worktree 的對話裡，git 指令直接在自己的資料夾執行；`cd <別處> && git commit`、`git -C <別處> commit` 這類換資料夾的提交、合併、開 PR，關卡一律要求使用者確認。

2. **雙方案。** 把使用者的原話加上要讀的檔案，寫成一份提示，不加自己的偏好，兩份方案才是獨立的。原話裡有金鑰、帳號、持倉（代號加股數、成本、損益）或其他真實資料，先換成虛構的值或「〔已刪去：持倉〕」再寫進提示與方案，並告訴使用者改了哪裡：提示會送到 Gemini，方案會提交、推到 GitHub。提示檔一定要放進專用資料夾，放在其他位置 `consult-agy.sh` 會拒絕。輸出檔腳本不限位置，但也放在同一個資料夾，這樣輸出與失敗時留下的 `<輸出檔>.agy-raw.*` 就不會落進版本庫。先執行一次取得資料夾的絕對路徑，之後下文的 `<prompt-dir>` 就寫這個路徑：

   ```bash
   .claude/skills/mr/consult-agy.sh prompt-dir
   ```

   用 Write 工具把提示寫成 `<prompt-dir>/<slug>-plan.md`（檔名帶 `<slug>`，免得多個對話撞名），再用 Bash 的 `run_in_background` 執行，不要在前景等：

   ```bash
   .claude/skills/mr/consult-agy.sh plan <prompt-dir>/<slug>-plan.md <prompt-dir>/<slug>-gemini-plan.md
   ```

   - `plan` 約 2–5 分鐘，超過前景指令的時限，一律背景執行，等完成通知，不要輪詢。
   - Gemini 跑的時候，Claude 先寫完自己的方案，才讀 Gemini 的，免得被它帶著走。
   - 取兩份之長，合併寫進 `docs/plans/<slug>.md`（樣板 [plan-template.md](plan-template.md)）。目標是功能正常、架構合理、不過度設計。「兩份方案的取捨」寫明採用誰的哪一部分、不採用什麼、為什麼。兩份原稿不進 git。方案不要放進證據資料夾，關卡會把它當成多餘的檔案擋下。
   - 腳本失敗（動作被拒絕、回覆不完整、沒有回覆、逾時）不算「沒意見」：看錯誤訊息修正後重跑。結果不能用時，agy 的原始輸出留在 `<輸出檔>.agy-raw.jsonl` 與 `<輸出檔>.agy-raw.err`，可以看出它實際回了什麼。仍然失敗就在 MR 說明寫明這一步沒做成，並告訴使用者。

3. **拆批。** 每批只做一件事，在方案裡寫明檔案、做法、驗證、檔位，寫到實作者只看這一段加上它列出的檔案就能做完。非測試程式碼每批以 150–300 行為目標；一批有什麼後面的批次要用到的，就排在前面。一個 MR 只做一件說得清楚的事，非測試程式碼以 500 行內為目標；超過就想想能不能拆成兩個 MR，拆法要告訴使用者，不拆就在方案寫明理由。

4. **MR 說明、驗收腳本與驗證計畫。** 把 [mr-template.md](mr-template.md) 複製成 `docs/mr/<slug>.md`：
   - 先填頭部（含方案路徑）、「這次做了什麼」「範圍」「結構變化」，以及「批次」表的批、內容、檔位。
   - **驗收標準**是「成果驗收」表格的第一欄，用使用者的話寫：做完之後，在哪裡會看到什麼。來源是規格的驗收項。
   - **驗收腳本** `docs/mr/<slug>/accept.sh` 的初稿：怎麼用示範資料啟動產品、要拍哪些畫面或存哪些輸出。通用的積木是 [shot.py](shot.py)（截圖）與 [serve.sh](serve.sh)（啟動本機服務）；專案的積木查 `VERIFY.md`。缺積木就在這個 MR 裡做出來並登記。
   - **正確性驗證計畫**是「正確性驗證」表格的前四欄。每一條先查 `VERIFY.md` 有沒有對應的配方；沒有就依 [verification-ladder.md](verification-ladder.md) 設計一個，並在這個 MR 裡把它加進 `VERIFY.md`。代理做不到的驗證（需要真實帳號、主觀判斷）直接列到「需要你親自看或驗證的」，寫清楚步驟與預期結果。
   - 方案、MR 說明與驗收腳本的草稿一起提交（一個提交）。
   - 只有範圍或關鍵設計有疑問時才問使用者。細節自行決定，記在 MR 說明裡。

## 階段 B：逐批實作與審查

照方案的順序，一批做完、審完，再做下一批。每一批：

1. **實作。** 用 Agent 工具啟動 `batch-implementer`，交給它方案路徑、批號與這個 worktree 的絕對路徑（`git rev-parse --show-toplevel` 的結果）。它回來後，主對話：
   - 對照方案看差異，確認只做了這一批。
   - 執行 `scripts/verify.sh`。實作者回報「沒跑、由主對話執行」的驗證，逐項執行；跑不了的移到 MR 說明的「需要你親自看或驗證的」。
   - 差異若碰到 `*.mutations.json`，比對前後的項目名稱：任何被刪掉或放寬的項目都要有理由。實作者重寫清單時曾悄悄掉了約 14 項，回報卻寫「淨減 3 項」。實作者回報建議拿掉但保留不動的項目，由主對話決定，並記進 MR 說明的「自審結果」。
   - 提交這一批。一批一個提交，修正另外提交。
   - 測試與程式一起寫，預期值要獨立算出來，不要拿程式的輸出回填。中途發現方案不對，就改方案並在 MR 說明留下原因，不要悄悄縮小驗證範圍或拿掉驗收標準。

2. **成果證據。** 這一批有看得見的變化，就擴充驗收腳本，執行 `.claude/hooks/mr-gate.sh evidence`，用 Read 打開每張截圖與輸出，確認畫面與驗收標準對得上，再把證據提交。收尾時會重新取得一次。

3. **審查。** 範圍是 `<起點>..HEAD`，`<起點>` 一律寫完整的 40 字元 SHA：短的 SHA 會被同名的 tag 或分支頂替，範圍就變了。每批提交之後就用 `git rev-parse HEAD` 記下完整的 SHA；手上只有短的 SHA 時，`git rev-parse --verify <短 SHA>^{commit} 2>&1` 的輸出必須正好是一行 40 字元的 SHA，多了警告（`ambiguous`）或是錯誤就停下來告訴使用者：這一步本身也會被同名的 tag 或分支頂替，只是會多印一行警告。審查前所有變更（含證據）都要已提交，沒有例外。起點：第一批是草稿提交（方案、MR 說明、驗收腳本初稿）之前的那個提交，草稿也要被審；之後每批是前一批最後的提交。依檔位啟動 `REVIEW.md`「檔位與審查者」一節列的審查者（含表格下面的加跑條件），能同時的就同時。啟動之前先執行 `git rev-parse --symbolic-full-name origin/HEAD origin/main main 2>&1`（主分支不叫 main 時照換；還沒有 `origin/HEAD` 時，先照下面 `security-review` 那一項建好）。輸出必須正好是三行：`refs/remotes/origin/main`、`refs/remotes/origin/main`、`refs/heads/main`（`origin/HEAD` 指向遠端的 main）。還沒有遠端時改執行 `git rev-parse --symbolic-full-name origin/HEAD main 2>&1`，輸出必須正好是兩行 `refs/heads/main`。多了警告（例如 `ambiguous`）、少了一行、或任何一行不同，就停下來告訴使用者，不要審查：同名的 tag 或分支會頂替這些名字，內建的 `security-review` 用短名字 `origin/HEAD` 比對，範圍會被縮小：
   - `code-review xhigh <範圍>`：用 Skill 工具呼叫。
   - `security-review`：用 Skill 工具呼叫。它拿 `origin/HEAD` 比對整條分支，前面批次已有結論的發現不再重提。`origin/HEAD` 不存在時它會直接報錯：有遠端就執行一次 `git remote set-head origin -a`（所有 worktree 共用，不要刪）；還沒有遠端就暫時建立 `git symbolic-ref refs/remotes/origin/HEAD refs/heads/<主分支>`，審查完用 `git symbolic-ref --delete refs/remotes/origin/HEAD` 移除。
   - `verification-auditor`：用 Agent 工具啟動，進批次模式。交給它提交範圍、這一批的驗收項（方案裡這一批的段落）、MR 說明的路徑、你判的檔位，以及有沒有加跑 `security-review`（沒說它就當作沒有），其餘讓它自己讀；它只核對這一批。它會自己用檔案清單加差異內容判一次檔位（deep 時做反向檢查），回報「檔位判低」或「該加跑 `security-review`」是「重要」發現：你就補跑缺的審查者，再繼續。它的反向檢查在暫存副本裡做，回來後仍執行一次 `git status --porcelain` 確認是空的；不是空的就先看清楚多了什麼。
   - `quick-reviewer`：主分支的 `REVIEW.md` 還沒有檔位表時不能用 quick，這一批改判 deep（驗證審查員在這種情況也一律當 deep）。它沒有 Bash，要先在一次呼叫裡把兩個檔案存好，再把印出的資料夾路徑與兩個檔名交給它：

     ```bash
     d=$(mktemp -d) && git diff <起點>..HEAD > "$d/review.diff" && git show refs/remotes/origin/main:REVIEW.md > "$d/REVIEW.main.md" && echo "$d"
     ```

   並行（選用，預設照順序做）：下一批與正在審查的批次不碰同一個檔案時，可以同時實作。
   - 建一個不帶分支的臨時 worktree：`git worktree add --detach <臨時路徑> HEAD`（`<臨時路徑>` 是 wtp 放 worktree 的資料夾（`.wtp.yml` 的 `base_dir`，相對於主資料夾）底下一個新資料夾的絕對路徑，名字用 `<slug>-b<批號>`）。再執行 `(cd <臨時路徑> && uv sync --frozen --quiet)` 裝好它自己的 `.venv`（這是 `.wtp.yml` 的 `post_create`，直接用 `git worktree add` 不會執行；其他專案照那裡寫的）。然後把這個絕對路徑當成工作區交給 `batch-implementer`。
   - 等功能分支上正在審查的那一批，審查與修正都提交完，才把臨時 worktree 的改動帶回來。在功能 worktree 執行下面這行，再比照階段 B 第 1 步：用 `git diff --cached --stat` 確認差異、重跑 `scripts/verify.sh`、對照方案、比對 `*.mutations.json` 的項目名稱，都沒問題才在功能 worktree 提交：

     ```bash
     git -C <臨時路徑> add -A && git -C <臨時路徑> diff --cached --binary | git apply --index
     ```

   - 用完 `git worktree remove --force <臨時路徑>`。修正也可以這樣做。

4. **處理發現。** 審查者的發現先去重、歸類，再一次交給 `batch-implementer`，不要每個審查者回來就送一次。每個發現都要有結論，當場寫進 MR 說明的「自審結果」，並填上「批次」表的審查結果與「驗證審查員核對通過的提交」：

   | 處置 | 意思 |
   | --- | --- |
   | 已修 | 改了程式，並補上會抓到這個問題的測試 |
   | 誤報 | 審查者看錯了。附理由 |
   | 有意為之 | 是刻意的設計。附理由 |
   | 既有問題 | 不是這次造成的。收尾時記到 `docs/review/log.md` 的待辦，不在這個 MR 處理 |
   | 略過的小問題 | 小問題，不值得修。附理由 |

   - 「重要」等級必須修，或有站得住腳的理由。小問題順手能修就修，不值得就略過。
   - 發現一個問題時，找出它屬於哪一類，修正以「換掉整類問題的做法」為原則，不要逐個補洞：逐個補洞會讓下一輪找到同類的另一個洞。
   - 修完提交、重跑 `scripts/verify.sh`，只審查新的差異：起點換成修正前的提交，其餘照第 3 步。已有結論的發現不再重提。
   - 程式一有改動，成果證據就過時了。重新執行 `.claude/hooks/mr-gate.sh evidence`，重新親眼檢查，並請 `verification-auditor` 只看有變動的證據。關卡會擋下過時的、或被動過的證據。
   - **每批最多三輪。** 三輪後仍有未解決的「重要」發現，就停下來問使用者：講清楚是「第幾批的程式碼審查」到了上限（不是方案審查）、這幾輪的發現怎麼變化（例如從基本錯誤變成罕見情況），卡在哪裡，再給選項。不要無止境地循環。

## 階段 C：收尾（提 MR 之前）

順序是：先把所有會改動檔案的事做完，再取得證據，再做最終審查。程式一有改動，證據就過時了。

1. **同步 main。** 依序做，每個指令單獨執行（不要用 `&&` 串起來）：
   1. `git rev-parse HEAD`：記下輸出，下面叫 `<合併前>`。要在 fetch 之前記。事後才想起來也能補救：合併提交的第一個父提交 `<合併提交>^1` 就是合併前的提交。
   2. `git fetch --no-tags origin`（不把遠端的 tag 帶進本機）
   3. `git merge refs/remotes/origin/main`（不 rebase，推送時才不需要強制推送；寫完整的名字的原因見開頭的定義）。有衝突先解，解完跑 `scripts/verify.sh`。
   4. 看合併有沒有碰到這個 MR 改過的檔案，兩份清單有重疊的檔案就算碰到：
      - 這個 MR 改的：`git diff --name-only refs/remotes/origin/main...<合併前>`
      - main 這段期間改的：`git diff --name-only <合併前>...refs/remotes/origin/main`

   有衝突，或有重疊，就把合併提交與它之後的提交（例如合併後才發現的語意衝突的修正）當成一個小批次，用相關批次裡最高的檔位審查一次。要審的是衝突的解法（`git show --remerge-diff <合併提交>`）、兩份清單重疊的那些檔案，以及 `<合併提交>..HEAD`，不是 main 上已經審過的全部改動。交給審查者時，範圍的起點用 `<合併前>`，並把這三樣寫進補充說明，請它只審這些。

2. **補齊檢查。**
   - 以實際的差異（`git diff --name-status refs/remotes/origin/main...HEAD` 加上差異內容，只看檔名不夠）對照 `REVIEW.md` 的高風險路徑與檔位表，判法同 `verification-auditor.md` 的「檔位自己判斷」，判斷不了就當 deep。哪一批的檔位判得太低，就補審：範圍是那一批，改用正確的檔位。
   - 以後仍要成立的檢查收進測試：能用 pytest 跑的放 `tests/`；要啟動看板與瀏覽器的放 `tests/e2e/<案例>.sh`（介面見 `scripts/e2e.sh` 檔頭）。
   - **回饋到機制。** 同一類發現出現第二次，或這次的發現其實可以由機器擋下，就在源頭修：改基線檢查、加測試，或寫進 `REVIEW.md`、`VERIFY.md`、`CLAUDE.md`。判斷「出現第二次」：用 `docs/mr/*.md` 搜尋各 MR 說明的「自審結果」（每個 MR 的發現都寫在那裡），再對照 `docs/review/log.md` 的「反覆出現的問題」。這次寫的驗收積木若下次用得到，登記到 `VERIFY.md`。
   - 這一步的改動都當成小批次，提交後依檔位審查（照階段 B）。

3. **重新取得成果證據，跑驗證。**
   - 所有程式變更提交之後，執行 `.claude/hooks/mr-gate.sh evidence`。它會跑驗收腳本，把證據換進 `docs/mr/<slug>/`，並記下證據對應的提交與資料夾的內容。之後不要手動修改或增減那個資料夾裡的檔案。
   - **親眼檢查每一份證據**：用 Read 打開每張截圖、每份輸出，把實際看到的內容寫進「成果驗收」表格的最後一欄。與驗收標準對不上、畫面上有錯誤或空白，就是 bug，回到階段 B。
   - 逐項執行正確性驗證計畫，把指令與關鍵輸出填進表格，輸出用原文摘錄，不要改寫。跑不了的項目移到「需要你親自看或驗證的」，不要寫成已驗證。

4. **完成 MR 說明。** 填完所有章節，包含「批次」表的提交範圍、核對通過的提交與審查結果。讀者不讀程式碼，所以先給他看成果，再講結構，最後講需要他決定的事。「這些檢查抓不到什麼」要誠實寫。高風險的變更，在「結構變化」用白話解釋碰到高風險路徑的那一段改了什麼、為什麼；對審查機制本身的修改列在「機制變更」。「自審結果」最後加一行審查統計（樣板裡有格式），它取代原本 `docs/review/log.md` 表格裡每個 MR 的那一列。既有問題記到 `docs/review/log.md` 的待辦（純紀錄，可以留到最後）。

5. **最終審查。** 所有變更先提交，再用 Agent 工具啟動 `verification-auditor`，進最終模式：交給它 MR 說明的路徑。它從「批次」表的「驗證審查員核對通過的提交」欄知道哪些批次可以不整批重做；沒有的批次，以及核對之後又改過 MR 說明、證據資料夾、`docs/review/log.md` 以外任何檔案的批次，它會整批重做。發現照階段 B 第 4 步處理，一樣最多三輪。最終審查之後 MR 說明又有改動，就請它重新核對改動的部分。

6. **蓋章並提 MR。**
   1. 全部提交後執行 `.claude/hooks/mr-gate.sh mark`。它會檢查 MR 說明沒有留白、成果證據是在目前的程式上取得的，執行 `.claude/mr.conf` 設定的基線檢查（這個專案是 `scripts/verify-full.sh`，包含 e2e），然後為目前提交蓋章。之後只要有新提交，章就失效，需要審查新的差異後重新蓋。
   2. 向使用者提 MR。訊息開頭是一句話摘要與風險等級，接著是成果（看得到什麼、證據在哪）、需要他親自看或決定的事，最後附上 MR 說明的路徑。不要貼程式碼差異。
   3. 若 `.claude/mr.conf` 設定了代管平台（`MR_HOST=github` 或 `MR_HOST=gitlab`），用 `git push -u origin <分支>` 推送分支，再用 `gh pr create` 或 `glab mr create` 建立 MR。關卡把提交訊息與 MR 內文也當成指令的一部分來判斷，內文提到換資料夾的字樣會多問一次；所以內文先寫進暫存檔，用 `gh pr create --body-file <檔案>`、提交訊息用 `git commit -F <檔案>`。內文使用 MR 說明，開頭放 MR 說明檔在該分支上的網址，因為截圖在那個頁面上一定能正常顯示。沒有設定代管平台時，MR 說明檔加上對話中的摘要就是 MR。PR 開出之後又有新的提交（例如加了批次、改了 MR 說明）：新的批次照階段 B 審查；再照階段 C 第 3 到 5 步重新取得證據、請 `verification-auditor` 以最終模式重新核對；然後重新蓋章、推送，最後用 `gh pr edit <編號> --body-file <檔案>`（`glab mr update <編號> --description "$(cat <檔案>)"`）照同樣的做法從 MR 說明重寫內文，PR 頁面才不會停在舊的說法。
   4. 等使用者決定。代理的審查通過不等於使用者同意。
   5. 有代管平台時，合併在平台上做。代理不在本機合併進主分支，也不推送主分支。使用者在平台的 MR 頁面按合併；或使用者明確說合併後，代理執行 `gh pr merge <編號> --merge`（`glab mr merge <編號>`），關卡會請使用者確認。
   6. 沒有代管平台時，只有使用者明確說合併才合併。這要在主資料夾的終端機做（使用者自己，或在主資料夾啟動的對話），單獨執行 `git merge --no-ff <分支>`，關卡會請使用者確認。不要在 worktree 的對話裡 `cd <主資料夾> && git merge`。

7. **合併之後。** 這個 worktree 的對話先結束，由使用者在主資料夾的終端機執行下面這行（不要在 worktree 的對話裡 `cd` 過去）。主資料夾不在 main 就整行停下；`wtp remove --with-branch` 把 worktree 與分支一起刪掉，分支還沒合併時不會刪：

   ```bash
   [ "$(git branch --show-current)" = main ] && git pull --ff-only origin refs/heads/main && wtp remove --with-branch <分支>
   ```

## 合併之後發現問題

使用 `bug-retro` 技能。重點不只是修掉，而是找出哪一層應該攔住它，並把那一層補起來。

## 在新專案啟用

1. 複製 `.claude/` 底下的技能、子代理、關卡腳本與設定，以及 `.wtp.yml`（`base_dir` 依專案改）、`scripts/e2e.sh`、`scripts/e2e.test.sh`、`scripts/verify-full.sh`、`scripts/verify-full.test.sh`。`scripts/verify-full.sh` 的 `SELF_TESTS` 清單要與實際有的檔案對得上，缺檔算失敗；`scripts/verify-full.test.sh` 有一段拿真的 `scripts/verify.sh` 當被測對象，要跟著新專案的 `verify.sh` 改。需要安裝 `wtp` 與 `agy`。
2. 建立 `CLAUDE.md`、`REVIEW.md`、`VERIFY.md`，以及一鍵基線檢查 `scripts/verify.sh` 與它的自我測試 `scripts/verify.test.sh`（守衛檢查的路徑與規則是專案特有的，參考這個專案的版本改寫，不要直接複製）。`REVIEW.md` 一定要有「檔位與審查者」的檔位表，流程與審查者都依它判。可以先讀專案文件起草，再問使用者兩個問題：「在這個專案裡，最糟的失敗長什麼樣？」「做完一個功能，你會去哪裡看它？」
3. 準備取得成果證據的積木（例如用示範資料啟動產品的指令），登記在 `VERIFY.md`。`tests/e2e/` 至少要有一個案例，沒有案例 `scripts/e2e.sh` 會失敗。
4. `.claude/mr.conf`：`AGY_MODEL` 必填（沒設 `consult-agy.sh` 會失敗）。主分支名稱、MR 說明位置、基線指令若與預設不同也寫在這裡。哪些路徑的改動不會讓成果證據過時（`NEUTRAL_PATHS`）也在這裡明列，寧可少列。
5. 關卡不檢查推送。有代管平台時，在平台上把主分支設成只能經由 MR 合併。
6. 執行 `.claude/hooks/mr-gate.test.sh` 確認關卡正常，再執行 `scripts/verify-full.sh`。
