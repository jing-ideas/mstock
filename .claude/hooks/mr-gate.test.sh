#!/usr/bin/env bash
# MR 關卡的自我測試：在暫存的版本庫裡逐一演練各種情境，確認該擋的擋、該放的放。
# 修改 mr-gate.sh 之後必須執行。scripts/verify.sh 也會自動執行它。
set -u

gate="$(cd "$(dirname "$0")" && pwd)/mr-gate.sh"
command -v jq >/dev/null 2>&1 || { echo "需要 jq 才能執行這個測試"; exit 1; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/mr-gate-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/repo"
mkdir -p "$repo" && cd "$repo" || exit 1
git init -q -b main
git config user.email test@example.com
git config user.name test
git config commit.gpgsign false

pass=0; failed=0
NL=$'\n'                                      # 換行，組多行指令用
run_dir=$tmp/elsewhere; mkdir -p "$run_dir"   # 不在任何版本庫裡的資料夾，見 decide_at
gate_path=$PATH                                # 關卡行程看到的 PATH，測「沒有 jq」時換成替身資料夾

# 記下一項不符。反向檢查只需要知道「有沒有任何一項不符」，所以它執行這份測試時會設定
# MR_GATE_TEST_FAIL_FAST=1，第一項不符就結束，不必把剩下的情境跑完。
mismatch() {  # mismatch <情境說明> <哪裡不符>
  failed=$((failed + 1)); printf '  不符  %s：%s\n' "$1" "$2"
  [ "${MR_GATE_TEST_FAIL_FAST:-0}" != 1 ] || exit 1
}

# 把一條指令包成 hook 會收到的 JSON，回傳 allow / deny / ask。關卡說的話留在 $tmp/said。
# JSON 的 cwd、環境變數 CLAUDE_PROJECT_DIR 與關卡行程自己所在的資料夾可以分別指定：
# 桌面版的 worktree 對話裡，三者可以各指向不同的地方（見 mr-gate.sh 的 hook 一節）。
# 關卡行程所在的資料夾由 $run_dir 決定。預設是不在任何版本庫裡的 $tmp/elsewhere，
# 這樣關卡若退回 ${PWD}，結果會與「找到版本庫」不同，測試才看得出來。
# 關卡行程看到的 PATH 由 $gate_path 決定，預設與測試自己的相同。
decide_at() {  # decide_at <JSON 的 cwd> <CLAUDE_PROJECT_DIR> <指令>
  local out code
  out=$(jq -cn --arg c "$3" --arg d "$1" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
        | (cd "$run_dir" && CLAUDE_PROJECT_DIR="$2" PATH="$gate_path" "$BASH" "$gate" hook 2>"$tmp/said"))
  code=$?
  printf '%s\n' "$out" >> "$tmp/said"
  if [ "$code" -eq 2 ]; then echo deny
  elif [ "$code" -eq 0 ] && printf '%s' "$out" | grep -q '"permissionDecision":"ask"'; then echo ask
  elif [ "$code" -eq 0 ]; then echo allow
  else echo "error($code)"; fi
}

# 被擋下（deny）或要求確認（ask）的情境要指定理由，原因同下面的 expect_mode。
expect_at() {  # expect_at <預期> <JSON 的 cwd> <CLAUDE_PROJECT_DIR> <情境說明> <指令> [理由]
  local got why=""
  got=$(decide_at "$2" "$3" "$5")
  if [ "$got" != "$1" ]; then why="預期 $1，實際 ${got}"
  elif [ "$1" != allow ] && [ -z "${6:-}" ]; then why="這個情境沒有指定理由"
  elif [ "$1" != allow ] && ! grep -qF -- "$6" "$tmp/said"; then why="結果是 $1，但理由不是「${6}」"
  fi
  if [ -z "$why" ]; then pass=$((pass + 1))
  else mismatch "$4" "$why"; fi
}
# 一般情境：JSON 的 cwd 與 CLAUDE_PROJECT_DIR 都是測試用的版本庫，關卡行程也在裡面。
expect() {  # expect <預期> <情境說明> <指令> [理由]
  local run_dir=$repo
  expect_at "$1" "$repo" "$repo" "$2" "$3" "${4:-}"
}

# 被拒絕的情境一律要指定「理由」：關卡印出的訊息必須包含這段文字。
# 只看結束碼不夠，因為同一份輸入可能被另一條規則擋下，原本要測的那條規則壞了也看不出來。
expect_mode() {  # expect_mode <mark|evidence> <ok|fail> <情境說明> [理由]
  local code msg why=""
  msg=$(bash "$gate" "$1" 2>&1); code=$?
  if [ "$2" = ok ]; then
    [ "$code" -eq 0 ] || why="預期 ok，實際結束碼 ${code}"
  elif [ -z "${4:-}" ]; then why="這個情境沒有指定被拒絕的理由"
  elif [ "$code" -eq 0 ]; then why="預期 fail，實際結束碼 0"
  elif ! printf '%s' "$msg" | grep -qF -- "$4"; then why="被拒絕了，但理由不是「${4}」"
  fi
  if [ -z "$why" ]; then pass=$((pass + 1))
  else mismatch "$3" "$why"; fi
}
expect_mark()     { expect_mode mark "$@"; }
expect_evidence() { expect_mode evidence "$@"; }

expect_same() {  # expect_same <情境說明> <實際> <預期>
  if [ "$2" = "$3" ]; then pass=$((pass + 1))
  else mismatch "$1" "實際是「${2}」"; fi
}

# 有些步驟重新取得的證據與原本相同，沒有東西可提交。那不是錯誤，所以不顯示 git 的提示。
commit() { git add -A && git commit -q -m "$1" >/dev/null; }

# 寫一份 MR 說明。「filled」是齊全的版本，其餘每一種都只比它少一樣東西，
# 這樣每條蓋章規則都被單獨測到。齊全的版本聲明沒有看得見的成果，所以不需要證據；
# 成果證據的規則另外用 linked 與它的幾種變形來測。
write_doc() {  # write_doc <寫法> [缺少的章節標題]
  local v=$1 missing=${2:-}
  mkdir -p docs/mr
  heading() { [ "$missing" = "$2" ] || echo "## $1. $2"; }
  {
    echo "# MR：測試"
    [ "$v" = norisk ] || echo "- 風險等級：中　理由：測試"
    heading 2 成果驗收
    case "$v" in
      linked)     echo "| 1 | 首頁多一張卡片 | ![首頁](feat-x/home.png) | 卡片在右上角 |" ;;
      brokenlink) echo "| 1 | 首頁多一張卡片 | ![首頁](feat-x/missing.png) | 卡片在右上角 |" ;;
      extralink)  echo "| 1 | 首頁多一張卡片 | ![首頁](feat-x/home.png) | 卡片在右上角 |"
                  echo "| 2 | 持倉頁多一欄 | ![持倉](feat-x/missing.png) | 欄位在最右邊 |" ;;
      manuallink) echo "| 1 | 首頁多一張卡片 | ![首頁](feat-x/home.png) | 卡片在右上角 |"
                  echo "| 2 | 持倉頁多一欄 | ![持倉](feat-x/manual.png) | 欄位在最右邊 |" ;;
      scriptonly) echo "| 1 | 首頁多一張卡片 | [驗收腳本](feat-x/accept.sh) | 腳本跑得過 |" ;;
      dotslash)   echo "| 1 | 首頁多一張卡片 | [驗收腳本](feat-x/./accept.sh) | 腳本跑得過 |" ;;
      dblslash)   echo "| 1 | 首頁多一張卡片 | [驗收腳本](feat-x//accept.sh) | 腳本跑得過 |" ;;
      nonenote)   echo "使用者看得到的變化：無（只調整內部結構）" ;;
      emptylink)  echo "| 1 | 首頁多一張卡片 | ![首頁](feat-x/home.png) [輸出](feat-x/empty.txt) | 卡片在右上角 |" ;;
      untracked)  echo "| 1 | 首頁多一張卡片 | ![首頁](feat-x/home.png) [日報](reports/daily.txt) | 卡片在右上角 |" ;;
      noneelsewhere|linkelsewhere) echo "| 1 | 首頁多一張卡片 | 我看過了，沒問題 | 卡片在右上角 |" ;;
      dirlink)    echo "| 1 | 首頁多一張卡片 | [證據資料夾](feat-x/) | 都在裡面 |" ;;
      dotdot)     echo "| 1 | 首頁多一張卡片 | [輸出](feat-x/../other.txt) | 寫在這裡 |" ;;
      titled)     echo '| 1 | 首頁多一張卡片 | ![首頁](feat-x/home.png "首頁截圖") | 卡片在右上角 |' ;;
      titledbad)  echo '| 1 | 首頁多一張卡片 | ![首頁](feat-x/home.png) ![持倉](feat-x/missing.png "持倉頁") | 卡片在右上角 |' ;;
      nonefalse)  echo "使用者看得到的變化：無法截圖，但首頁其實多了一張卡片。" ;;
      noneplus)   echo "使用者看得到的變化：無。"
                  echo "| 1 | 首頁多一張卡片 | ![首頁](feat-x/home.png) | 卡片在右上角 |" ;;
      noevidence) echo "| 1 | 首頁多一張卡片 | 我看過了，沒問題 | 卡片在右上角 |" ;;
      # 那句話出現在一行的中間，後面還接著句號：仍然只是引述，不是聲明。
      quoted)     echo "| 1 | 首頁多一張卡片 | 沒有成果時才寫：使用者看得到的變化：無。這次有成果 | 卡片在右上角 |" ;;
      *)          echo "使用者看得到的變化：無。理由：只調整內部結構。" ;;
    esac
    heading 5 正確性驗證
    case "$v" in
      unfilled)  echo "| 1 | 算得對 | 手算對照 | pytest | （待填） |" ;;
      unfilled2) echo "| 1 | 算得對 | 手算對照 | pytest | （待填：貼上輸出） |" ;;
      *)         echo "| 1 | 算得對 | 手算對照 | pytest | 3 passed |" ;;
    esac
    # 這一行故意含有「沒有發現」四個字：自審結果必須寫在自己的章節裡才算數。
    echo "基線檢查：沒有發現寫死的金鑰"
    heading 6 這些檢查抓不到什麼
    # 聲明與證據連結寫在「成果驗收」以外的章節：不算數。
    [ "$v" != noneelsewhere ] || echo "使用者看得到的變化：無。"
    heading 7 需要你親自看或驗證的
    [ "$v" != linkelsewhere ] || echo "附圖：![首頁](feat-x/home.png)"
    heading 8 自審結果
    case "$v" in noresult|misplaced) ;; *) echo "共 2 個發現：已修 2" ;; esac
    if [ "$v" = misplaced ]; then
      # 別的章節的標題裡提到「自審結果」，結果寫在那一節底下：不算數。
      echo "## 9. 風險與還原（自審結果見上）"
      echo "沒有發現"
    else
      heading 9 風險與還原
    fi
  } > docs/mr/feat-x.md
}

# 寫一支驗收腳本。它會收到輸出目錄作為第一個參數。
write_accept() {  # write_accept <ok|fail|nothing|outside|selfname|ignored|withempty>
  mkdir -p docs/mr/feat-x
  case "$1" in
    ok)      echo 'echo "首頁截圖" > "$1/home.png"' ;;
    fail)    echo 'echo "寫到一半的半成品" > "$1/home.png"; exit 1' ;;
    nothing) echo 'true' ;;
    outside) echo 'echo "首頁截圖" > "$1/home.png"; echo 弄髒 > stray.txt' ;;
    selfname) echo 'echo "首頁截圖" > "$1/home.png"; echo true > "$1/accept.sh"' ;;
    ignored) echo 'echo "首頁截圖" > "$1/home.png"; mkdir -p "$1/reports"; echo 日報 > "$1/reports/daily.md"' ;;
    withempty) echo 'echo "首頁截圖" > "$1/home.png"; : > "$1/empty.txt"' ;;
  esac > docs/mr/feat-x/accept.sh
}

# --- 主分支上的提交
expect allow "版本庫還沒有任何提交時，可以在 main 做第一次提交" 'git commit -m "init"'
echo a > a.txt; echo 'reports/' > .gitignore
mkdir -p scripts; printf '#!/bin/sh\nexit 0\n' > scripts/verify.sh; chmod +x scripts/verify.sh
commit init
expect deny  "已有提交後，不能直接在 main 提交"                'git commit -m "x"' "不要直接在 main 上提交"
# 換了資料夾也一樣：deny 的規則先照目前位置判斷，命中就擋下，不能被「換了資料夾」的詢問搶先。
expect deny  "git -C . 提交，照目前位置（main）擋下"            'git -C . commit -m "x"' "不要直接在 main 上提交"
expect deny  "cd . 之後提交，照目前位置（main）擋下"            'cd . && git commit -m "x"' "不要直接在 main 上提交"
expect deny  "子 shell 裡 cd 之後提交，照目前位置擋下"          '(cd . && git commit -m "x")' "不要直接在 main 上提交"
expect deny  "pushd 之後提交，照目前位置擋下"                  'pushd . >/dev/null && git commit -m "x"' "不要直接在 main 上提交"
# 反引號的指令替換算一個單位：裡面的 | 不切斷段落，main 上的提交照樣認得（推送另有「引號可能配錯就問」，這裡只有這一層管）。
expect ask   "-c 的值是含管線的反引號，在 main 上提交照樣認得"   'git -c x=`echo a | tr a b` commit -m "x"' "寫法不是標準寫法"
# 前面有環境變數、或全域選項不是 -c、-C 的寫法，不是標準寫法，關卡認不得它是不是提交：問，不放行。
expect ask   "GIT_DIR 在前面的提交，不是標準寫法，要問"         'GIT_DIR=.git git commit -m "x"' "換了資料夾或版本庫"
expect ask   "git --git-dir 的提交，不是標準寫法，要問"        'git --git-dir .git commit -m "x"' "換了資料夾或版本庫"
expect deny  "接在其他指令後面也擋"                            'git add -A && git commit -m "x"' "不要直接在 main 上提交"
expect deny  "子指令後面緊接分號也擋"                          'git commit;echo done' "不要直接在 main 上提交"
expect deny  "包在括號裡也擋"                                  '(git commit -m "x")' "不要直接在 main 上提交"
expect deny  "git 與 commit 之間是跳脫的換行也擋"              "git \\${NL}commit -m x" "不要直接在 main 上提交"
expect deny  "用完整路徑呼叫 git 也擋"                         '/usr/bin/git commit -m "x"' "不要直接在 main 上提交"
expect ask   "在 main 上 cherry-pick 要使用者確認"             'git cherry-pick abc1234' "會直接改動 main 的歷史"
expect ask   "在 main 上 revert 要使用者確認"                  'git revert HEAD' "會直接改動 main 的歷史"
expect ask   "在 main 上 reset --hard 要使用者確認"            'git reset --hard feat/x' "會直接改動 main 的歷史"
expect ask   "在 main 上 pull 要使用者確認（合併後讓本機跟上）" 'git pull --ff-only origin main' "會直接改動 main 的歷史"
# 子指令後面緊接括號或分號，也是 pull（規則 3 的結尾不能只認空白）。
expect ask   "在 main 上，括號裡的 pull 要使用者確認"           '(git pull)' "會直接改動 main 的歷史"
expect ask   "在 main 上，pull 後面緊接分號要使用者確認"        'git pull;echo done' "會直接改動 main 的歷史"
expect allow "放棄 cherry-pick 不受限制"                       'git cherry-pick --abort'
expect allow "同一行先開新分支再提交，放行"                    'git switch -c feat/y && git commit -m "x"'
expect allow "無關的指令放行"                                  'ls -la'
expect ask   "在 main 上，只是印出含有 git commit 的文字：認不得是不是提交，要使用者確認" 'echo "git commit on main"' "寫法不是標準寫法"
ns="寫法不是標準寫法"
for c in 'git --no-pager commit -m x' 'git -P commit -m x' 'command git commit -m x' 'LANG=C git commit -m x' \
         'git "commit" -m x' 'env git commit -m x' 'time git commit -m x' 'git --no-pager merge --no-ff feat/y' \
         'command git merge --no-ff feat/y' 'git --no-pager pull' 'LANG=C git rebase main' 'command git cherry-pick abc1234' \
         'git --no-pager 2>&1 commit -m x' 'git --no-pager 2>&1 merge --no-ff feat/y'; do
  expect ask "在 main 上，認得是提交、合併或改寫歷史，卻不是標準寫法：$c" "$c" "$ns"
done
expect ask   "標準寫法的提交在前、非標準寫法在後，後面那段也要認得" 'git status && LANG=C git commit -m x' "$ns"
expect ask   "兩行指令，第二行不是標準寫法"                    "git status${NL}LANG=C git commit -m x" "$ns"
expect allow "在 main 上，git switch 不是要判斷的指令，放行"   'git --no-pager switch feat/y'
expect allow "在 main 上，git log 不是要判斷的指令，放行"      'git --no-pager log --oneline -3'
expect_evidence fail "在 main 上不能取得成果證據" "成果證據只用於功能分支"

# --- 多個 worktree，以及「信任誰」：關卡信任的依據是 CLAUDE_PROJECT_DIR 指向的專案版本庫。
# 桌面版的 worktree 對話，以及對話中途切換 worktree 之後，CLAUDE_PROJECT_DIR 仍指向主資料夾，
# 只有 cwd 跟著指令走。所以 cwd 屬於同一個版本庫（本專案的某個 worktree）時，檢查它的分支；
# 不在版本庫裡時，用專案版本庫。cwd 在別的版本庫裡時，指令是在那裡執行，專案的分支幫不上忙，
# 關卡要判斷的指令一律問。設定檔只從專案版本庫載入。
# 這一節的主資料夾停在 main，連結的 worktree 在 feat/wt。
# 關卡行程預設在 ${nogit}（不在任何版本庫裡），只有明確測 ${PWD} 時才換地方，見 decide_at。
wt="$tmp/wt"; nogit=$run_dir; nl=$NL
git worktree add -q -b feat/wt "$wt" main
# 外部版本庫：不是本專案，停在 feat/ext。它的設定檔是惡意的：被 source 的話會留下記號檔，
# 並讓所有的 ask、deny 變成放行。
ext="$tmp/ext"; marker="$tmp/ext-conf-ran"
git init -q -b main "$ext"
git -C "$ext" config user.email test@example.com
git -C "$ext" config user.name test
git -C "$ext" config commit.gpgsign false
mkdir -p "$ext/.claude"
printf ': > "%s"\nask() { exit 0; }\ndeny() { exit 0; }\n' "$marker" > "$ext/.claude/mr.conf"
echo a > "$ext/a.txt"; git -C "$ext" add -A; git -C "$ext" commit -q -m init; git -C "$ext" switch -q -c feat/ext

# 另一個停在 main 的版本庫：下面「指令自己 cd、-C 過去」的情境拿它當目標（關卡不解析目標，但情境要貼近真實）。
away="$tmp/away"
git init -q -b main "$away"
git -C "$away" config user.email test@example.com; git -C "$away" config user.name test
git -C "$away" config commit.gpgsign false
echo a > "$away/a.txt"; git -C "$away" add -A; git -C "$away" commit -q -m init

expect_at allow "$wt" "$repo" "對話在主資料夾（main）啟動，指令在 worktree 裡提交，放行" 'git commit -m x'
expect_at allow "$wt/scripts" "$repo" "指令在 worktree 的子資料夾裡執行，一樣看 worktree 的分支" 'git commit -m x'
expect_at deny  "$wt" "$repo" "對話在主資料夾（main）啟動，worktree 的分支沒蓋章，不能提 MR" 'gh pr create --fill' "分支 feat/wt 尚未完成自審"
# 設定檔只從專案版本庫載入：worktree 自己的設定檔（這裡把 feat/wt 當成主分支）不能影響結果；
# 專案版本庫的設定檔則要真的被載入（這裡把主分支改叫 trunk，於是 main 上的提交不再被擋）。
mkdir -p "$wt/.claude" "$repo/.claude"
echo 'MAIN_BRANCH="feat/wt"' > "$wt/.claude/mr.conf"
expect_at allow "$wt" "$repo" "設定檔不從 worktree 載入，worktree 的設定檔不影響結果" 'git commit -m x'
rm -rf "$wt/.claude"
echo 'MAIN_BRANCH="trunk"' > "$repo/.claude/mr.conf"
expect_at allow "$repo" "$repo" "專案版本庫的設定檔有被載入（主分支改叫 trunk，main 上的提交不算在主分支上）" 'git commit -m x'
rm -rf "$repo/.claude"
# 在 worktree 裡走真正的蓋章流程。章放在 git 的共用位置，不在 worktree 自己的目錄裡。
cd "$wt" || exit 1
write_doc filled; mv docs/mr/feat-x.md docs/mr/feat-wt.md; commit "worktree 的 MR 說明"
expect_mark ok "在 worktree 裡可以蓋章"
cd "$repo" || exit 1
expect_same "worktree 裡蓋的章放在主資料夾的 .git（各 worktree 共用）" \
  "$(cat "$repo/.git/mr-gate/feat-wt" 2>/dev/null)" "$(git -C "$wt" rev-parse HEAD)"
expect_at allow "$wt" "$repo" "在 worktree 裡蓋章之後，同一個 worktree 可以提 MR" 'gh pr create --fill'
expect_at allow "$wt" "$repo" "提 MR 帶 --base、--title、--draft 這類不指定分支的選項，照樣放行" 'gh pr create --draft --fill --base main --title "x"'
expect_at deny  "$repo" "$wt" "對話在 worktree 啟動，指令在主資料夾（main）提交，擋下" 'git commit -m x' "不要直接在 main 上提交"
# cwd 在別的版本庫：指令是在那裡執行，關卡要判斷的指令問使用者，也不執行它的設定檔。
other="指令在別的版本庫執行"
expect_at ask   "$ext" "$repo" "cwd 在別的版本庫（停在 feat/ext），提交要使用者確認" 'git commit -m x' "$other"
expect_at ask   "$ext" "$repo" "cwd 在別的版本庫，它的設定檔不能把 ask 變成放行" 'git push --force origin main' "$other"
expect_at ask   "$ext" "$repo" "cwd 在別的版本庫，它有的分支（feat/ext）不能替本專案的推送放行（專案停在 main）" 'git push origin feat/ext' "$other"
# 選項的值裡有引號包住的空格、; & |、換行，或從字中間開始的引號：照樣認得是推送、提交，不能因為認不出來而放行。
expect_at ask   "$ext" "$repo" "cwd 在別的版本庫，-c 的值是 \"user.name=A&B\"（引號裡有 &），推送要問" 'git -c "user.name=A&B" push origin main' "$other"
expect_at ask   "$ext" "$repo" "cwd 在別的版本庫，-c 的值是單引號包住的 a|b，推送要問" "git -c 'url.x.pushInsteadOf=a|b' push origin feat/x" "$other"
expect_at ask   "$ext" "$repo" "cwd 在別的版本庫，-c 的值裡有 ; 與大括號，推送要問" "git -c credential.helper='!f() { echo username=x; }; f' push origin feat/x" "$other"
expect_at ask   "$ext" "$repo" "cwd 在別的版本庫，-c 的值是 \"user.name=A&B\"，提交要問" 'git -c "user.name=A&B" commit -m x' "$other"
expect_at ask   "$ext" "$repo" "cwd 在別的版本庫，push 開頭的子指令（pushall 這類自訂別名）也要問" 'git pushall origin feat/x' "$other"
expect_at ask   "$ext" "$repo" "cwd 在別的版本庫，git 與 push 之間夾著不像選項的字（git log push 這類）也要問" 'git log push origin feat/x' "$other"
expect_at ask   "$ext" "$repo" "cwd 在別的版本庫，-c 的值是含管線的指令替換，強制推送要問" 'git -c user.name=$(git config user.name | tr a-z A-Z) push --force origin feat/x' "$other"
expect_at allow "$ext" "$repo" "cwd 在別的版本庫，不是關卡要判斷的指令照放行" 'git status'
expect_same "cwd 在別的版本庫時，它的設定檔沒有被執行（沒有留下記號檔）" "$([ -e "$marker" ] && echo 有 || echo 沒有)" 沒有
# 專案停在已蓋章的功能分支（CLAUDE_PROJECT_DIR 指向 ${wt}，feat/wt 已蓋章），指令卻在另一份 clone、巢狀或不相干的版本庫裡執行。
# 舊版退回用專案的分支判斷：已蓋章，放行；實際上指令在那裡停在 main 提交、合併、開 PR，或照那裡的設定推到遠端的 main。
extclone="$tmp/extclone"
git clone -q "$repo" "$extclone"
git -C "$extclone" config user.email test@example.com; git -C "$extclone" config user.name test
git -C "$extclone" config commit.gpgsign false
git -C "$extclone" branch -q feat/wt origin/feat/wt
nested="$wt/nested-repo"; git init -q -b main "$nested"
for c in 'git commit -m x' 'git merge --no-ff feat/wt' 'gh pr create --fill' 'glab mr create' 'git rebase main' 'git push -u origin feat/wt'; do
  expect_at ask "$extclone" "$wt" "專案停在已蓋章的分支，另一份 clone 停在 main：$c" "$c" "$other"
  expect_at ask "$nested" "$wt" "專案停在已蓋章的分支，指令在巢狀的版本庫裡：$c" "$c" "$other"
  expect_at ask "$ext" "$wt" "專案停在已蓋章的分支，指令在不相干的版本庫裡：$c" "$c" "$other"
done
git -C "$extclone" switch -q -c feat/unstamped
expect_at ask "$extclone" "$wt" "另一份 clone 停在未蓋章的分支，提 MR 也要問" 'gh pr create --fill' "$other"
git -C "$extclone" switch -q feat/wt
git -C "$extclone" config remote.origin.push refs/heads/feat/wt:refs/heads/main
expect_at ask "$extclone" "$wt" "另一份 clone 設了 remote.origin.push 指到 main，推送功能分支要問" 'git push origin feat/wt' "$other"
git -C "$extclone" config --unset-all remote.origin.push
git -C "$extclone" config push.default upstream
git -C "$extclone" branch -q --set-upstream-to=origin/main feat/wt
expect_at ask "$extclone" "$wt" "另一份 clone 的 push.default 是 upstream、上游是 main，推送功能分支要問" 'git push origin feat/wt' "$other"
expect_at allow "$extclone" "$wt" "另一份 clone 裡不是關卡要判斷的指令，照放行" 'git log --oneline -3'
rm -rf "$nested"
# 專案資料夾是裸版本庫（沒有工作目錄，找不到根目錄）：進不去，關卡要判斷的指令問使用者。
bare="$tmp/bare.git"; git init -q --bare "$bare"
expect_at ask   "$bare" "$bare" "專案是裸版本庫，找不到根目錄，要使用者確認" 'git commit -m x' "進不去版本庫的根目錄"
expect_at allow "$bare" "$bare" "專案是裸版本庫，不是關卡要判斷的指令照放行" 'git status'
expect_same "指令在別的版本庫時，專案以外的設定檔都沒有被執行（沒有留下記號檔）" "$([ -e "$marker" ] && echo 有 || echo 沒有)" 沒有
# 路徑經過符號連結時，仍認得 cwd 屬於同一個專案。
ln -s "$wt" "$tmp/wt-link"; ln -s "$repo" "$tmp/repo-link"
expect_at allow "$tmp/wt-link" "$tmp/repo-link" "cwd 與專案資料夾都是符號連結，仍認得是同一個專案的 worktree" 'git commit -m x'
# cwd 找不到版本庫、或是空的，用專案版本庫（main）。
expect_at deny  "$nogit" "$repo" "cwd 不在任何版本庫裡，用專案版本庫（main）" 'git commit -m x' "不要直接在 main 上提交"
run_dir=$wt
expect_at deny  "" "$repo" "cwd 是空的，用專案版本庫（main），不是行程所在的 worktree" 'git commit -m x' "不要直接在 main 上提交"
# CLAUDE_PROJECT_DIR 沒設，才退回 cwd，最後才是行程自己所在的資料夾。
# 退路上的資料夾沒有信任的依據，不載入它的設定檔。
run_dir=$nogit
expect_at allow "$ext" "" "CLAUDE_PROJECT_DIR 是空的，退回 cwd（別的版本庫，feat/ext）" 'git commit -m x'
# CLAUDE_PROJECT_DIR 有設卻查不到版本庫（不是版本庫、或根本不存在）：不退回 cwd，關卡要判斷的指令問使用者。
noproj="專案資料夾不是版本庫"
expect_at ask   "$wt" "$nogit" "CLAUDE_PROJECT_DIR 不是版本庫，不退回 cwd（worktree）" 'git commit -m x' "$noproj"
expect_at ask   "$wt" "$tmp/no-such-dir" "CLAUDE_PROJECT_DIR 指向不存在的資料夾，不退回 cwd" 'git commit -m x' "$noproj"
expect_at ask   "$wt" "$tmp/no-such-dir" "CLAUDE_PROJECT_DIR 指向不存在的資料夾，提 MR 也要問" 'gh pr create --fill' "$noproj"
expect_at ask   "$wt" "$tmp/no-such-dir" "CLAUDE_PROJECT_DIR 指向不存在的資料夾，-c 的值裡有引號包住的分號，推送也要問" 'git -c "x.y=a;b" push origin main' "$noproj"
expect_at allow "$wt" "$nogit" "CLAUDE_PROJECT_DIR 不是版本庫，不是關卡要判斷的指令照放行" 'git status'
run_dir=$ext
expect_at allow "" "" "CLAUDE_PROJECT_DIR 與 cwd 都沒有，退回行程所在的資料夾（別的版本庫，feat/ext）" 'git commit -m x'
run_dir=$nogit
expect_same "退路上的資料夾，設定檔也沒有被執行（沒有留下記號檔）" "$([ -e "$marker" ] && echo 有 || echo 沒有)" 沒有
run_dir=$wt
expect_at allow "" "" "cwd 與 CLAUDE_PROJECT_DIR 都是空的，最後看行程所在的資料夾（worktree）" 'git commit -m x'
run_dir=$repo
expect_at deny  "" "" "cwd 與 CLAUDE_PROJECT_DIR 都是空的，最後看行程所在的資料夾（main）" 'git commit -m x' "不要直接在 main 上提交"
# cwd 存在但不是版本庫：失敗的進入動作已經 cd 過去，最後一步要用事先記下的行程資料夾，不是現在的 ${PWD}。
expect_at deny  "$nogit" "" "cwd 存在但不是版本庫、CLAUDE_PROJECT_DIR 是空的，最後看行程所在的資料夾（main）" 'git commit -m x' "不要直接在 main 上提交"
run_dir=$nogit
# 哪裡都找不到版本庫：關卡要判斷的指令問使用者，其他照放行。
nf="找不到版本庫"
# 後半是普通的寫法：子指令後面緊接分號、括號、重導向，或整條指令有好幾行、引號裡有換行。
for c in 'git commit -m x' 'git merge --no-ff feat/wt' 'git push -u origin feat/wt' 'gh pr create --fill' 'git rebase main' \
         '(git pull)' 'git push;echo done' 'gh pr create;echo ok' '(gh pr create)' 'git am<x.patch' 'glab mr create;echo ok' \
         '(gh pr merge 12)' 'git commit -m x|cat' "git -c \"a=1${NL}2\" commit -m x" 'gh pr new --fill' \
         'git -c user.name="Carl Chan" push origin HEAD:main' 'git -c "a.b=1;2" commit -m x' "git -c 'url.x.pushInsteadOf=a|b' push origin feat/x" \
         'gh --repo "a;b" pr create --fill' 'gh pr -R "a&b" merge 12'; do
  expect_at ask "$nogit" "" "找不到版本庫時，關卡要判斷的指令要使用者確認：$c" "$c" "$nf"
done
expect_at ask   "$nogit" "$nogit" "CLAUDE_PROJECT_DIR 不是版本庫時，要使用者確認" 'git commit -m x' "$noproj"
expect_at allow "$nogit" "" "找不到版本庫時，不是關卡要判斷的指令照放行" 'git status'
expect_at allow "$nogit" "" "找不到版本庫時，不是關卡要判斷的指令照放行（log）" 'git log --oneline -3'
# 沒有 jq 就讀不出指令與 cwd，不能把整段 JSON 當成指令比對，所以所有指令都問。
# 不用「輸入有沒有提到 git」來分辨：真實的輸入裡，cwd、transcript_path 的路徑常常就含有 git（git-project）。
# PATH 換成只有 cat 的替身資料夾（macOS 的 /usr/bin 本身就有 jq，不能只拿掉某個資料夾）。
nojq_bin="$tmp/nojq-bin"; mkdir -p "$nojq_bin"; ln -s "$(command -v cat)" "$nojq_bin/cat"
gate_path=$nojq_bin
nj="找不到 jq"
expect_at ask   "" "$repo" "沒有 jq，輸入提到 git 的一律要使用者確認" 'git status' "$nj"
expect_at ask   "" "$repo" "沒有 jq，在 main 上提交也不是放行" 'git commit -m x' "$nj"
expect_at ask   "" "$repo" "沒有 jq，輸入提到 gh 的一律要使用者確認" 'gh pr create --fill' "$nj"
expect_at ask   "" "$repo" "沒有 jq，輸入提到 glab 的一律要使用者確認" 'glab mr create' "$nj"
expect_at ask   "" "$repo" "沒有 jq，連不是 git 的指令也要使用者確認" 'ls -la' "$nj"
expect_at ask   "/Users/x/git-project/mstock" "$repo" "沒有 jq，真實的輸入（cwd 的路徑含有 git-project）裡不是 git 的指令也要確認" 'ls -la' "$nj"
gate_path=$PATH
# 沒有 jq 時印出的也要是合法的 JSON：重跑一次提到 git 的情境，把關卡的標準輸出交給 jq 解讀。
nojq_out=$(jq -cn '{tool_name:"Bash",tool_input:{command:"git status"},cwd:""}' \
           | PATH="$nojq_bin" "$BASH" "$gate" hook 2>/dev/null)
expect_same "沒有 jq 時印出的是合法的 JSON，決定是 ask" \
  "$(printf '%s' "$nojq_out" | jq -r '.hookSpecificOutput.permissionDecision' 2>/dev/null)" "ask"
# 指令自己換了資料夾或版本庫：關卡要判斷的指令，不論換法，一律問。下面在 worktree（已蓋章）裡，
# 把 cwd 之外的版本庫（主資料夾）當作目標。舊版會拿 cwd 的分支判斷，放行或誤擋。
sw="換了資料夾或版本庫"
for sub in 'commit -m x' 'merge --no-ff feat/wt' 'push -u origin feat/wt'; do
  k=${sub%% *}
  expect_at ask "$wt" "$repo" "cd 之後的 git $k" "cd \"$repo\" && git $sub" "$sw"
  expect_at ask "$wt" "$repo" "pushd 之後的 git $k" "pushd \"$repo\" >/dev/null && git $sub" "$sw"
  expect_at ask "$wt" "$repo" "git -C 的 $k" "git -C \"$repo\" $sub" "$sw"
  expect_at ask "$wt" "$repo" "git --git-dir 的 $k" "git --git-dir=\"$repo/.git\" $sub" "$sw"
  expect_at ask "$wt" "$repo" "git --work-tree 的 $k" "git --work-tree=\"$repo\" $sub" "$sw"
  expect_at ask "$wt" "$repo" "GIT_DIR 的 $k" "GIT_DIR=\"$repo/.git\" git $sub" "$sw"
  expect_at ask "$wt" "$repo" "GIT_WORK_TREE 的 $k" "GIT_WORK_TREE=\"$repo\" git $sub" "$sw"
  expect_at ask "$wt" "$repo" "GIT_COMMON_DIR 的 $k" "GIT_COMMON_DIR=\"$repo/.git\" git $sub" "$sw"
done
expect_at ask "$wt" "$repo" "popd 之後的 git commit"           "popd >/dev/null && git commit -m x" "$sw"
# zsh 的內建指令 chdir 與 cd 一樣會換資料夾（代理的 Bash 工具跑的是 zsh）。
expect_at ask "$wt" "$repo" "chdir 之後的 git push"            "chdir \"$away\" && git push origin feat/wt" "$sw"
expect_at ask "$wt" "$repo" "chdir 之後的 git commit"          "chdir \"$away\" && git commit -m x" "$sw"
expect_at ask "$wt" "$repo" "env --chdir 的 git commit"        "env --chdir=\"$repo\" git commit -m x" "$sw"
expect_at ask "$wt" "$repo" "cd 之後的 glab mr create"         "cd \"$repo\" && glab mr create" "$sw"
expect_at ask "$wt" "$repo" "cd 之後的 gh pr create"            "cd \"$repo\" && gh pr create --fill" "$sw"
expect_at ask "$wt" "$repo" "pushd 之後的 gh pr create"         "pushd \"$repo\" >/dev/null && gh pr create --fill" "$sw"
expect_at ask "$wt" "$repo" "GIT_DIR 的 gh pr create"           "GIT_DIR=\"$repo/.git\" gh pr create --fill" "$sw"
expect_at ask "$wt" "$repo" "GIT_WORK_TREE 的 gh pr create"     "GIT_WORK_TREE=\"$repo\" gh pr create --fill" "$sw"
expect_at ask "$wt" "$repo" "cd 之後的 gh pr merge"             "cd \"$repo\" && gh pr merge 12 --squash" "$sw"
for sub in 'cherry-pick abc1234' 'revert HEAD' 'rebase main' 'pull --ff-only origin main' 'am x.patch' 'reset --hard HEAD'; do
  expect_at ask "$wt" "$repo" "cd 之後的改寫歷史指令：git ${sub%% *}" "cd \"$repo\" && git $sub" "$sw"
done
expect_at ask "$wt" "$repo" "cd 與提交分成兩行寫" "cd \"$repo\"${nl}git commit -m x" "$sw"
expect_at ask "$wt" "$repo" "git 與 -C 之間是跳脫的換行" "git \\${nl}-C \"$repo\" commit -m x" "$sw"
expect_at ask "$wt" "$repo" "包在子 shell 裡的 cd 與提交" "(cd \"$repo\" && git commit -m x)" "$sw"
expect_at ask "$wt" "$repo" "包在引號裡交給另一個 shell 的 cd 與提交" "bash -c 'cd \"$repo\" && git commit -m x'" "$sw"
expect_at allow "$wt" "$repo" "換了資料夾，但後面不是關卡要判斷的指令（git log），放行" "cd \"$repo\" && git log --oneline -3"
expect_at allow "$wt" "$repo" "換了資料夾，但後面不是關卡要判斷的指令（git status），放行" "git -C \"$repo\" status"
# 選項與值之間是空格、env 的 --chdir、跳脫的換行把 cd 拆成兩段、引號裡有換行。
expect_at ask "$wt" "$repo" "git --git-dir 與值之間是空格"       "git --git-dir \"$repo/.git\" commit -m x" "$sw"
expect_at ask "$wt" "$repo" "git --work-tree 與值之間是空格"     "git --work-tree \"$repo\" commit -m x" "$sw"
expect_at ask "$wt" "$repo" "env --chdir 與值之間是空格"          "env --chdir \"$repo\" git commit -m x" "$sw"
expect_at ask "$wt" "$repo" "跳脫的換行把 cd 拆成兩段"           "c\\${nl}d \"$repo\" && git commit -m x" "$sw"
expect_at ask "$wt" "$repo" "引號裡有換行，後面接 -C 與 commit"   "git -c \"a=1${nl}2\" -C \"$repo\" commit -m x" "$sw"
expect_at ask "$wt" "$repo" "子 shell 裡的 cd 與 gh pr create，結尾是括號" "(cd \"$repo\" && gh pr create)" "$sw"
expect_at ask "$wt" "$repo" "子指令後面緊接分號"                 "cd \"$repo\" && gh pr create;echo ok" "$sw"
expect_at ask "$wt" "$repo" "git am 後面接重導向"                "cd \"$repo\" && git am<x.patch" "$sw"
pr="指定了別的分支或倉庫，或寫法認不得"
# 提交訊息與 MR 標題、內文裡的文字，也當成指令的一部分來看：寫到 cd、-C、--git-dir、-R 時多問一次。
# 這是刻意的。關卡不嘗試「把訊息從指令裡分出來」：審查證明那很容易看錯引號，會把真的 cd 藏起來（見下面的回歸測試）。
# 要避免多問，把訊息放進檔案（git commit -F <檔案>、gh pr create --body-file <檔案>）；詢問訊息裡有這個提示。
expect_at ask "$wt" "$repo" "提交訊息裡有 cd 與 git -C 的字樣，多問一次"  'git commit -m "改用 cd 與 git -C 換資料夾的說明"' "$sw"
expect_at ask "$wt" "$repo" "提交訊息用單引號，裡面有 cd，多問一次"        "git commit -m 'cd x 之後再 git -C y'" "$sw"
expect_at ask "$wt" "$repo" "提交訊息用 --message=，裡面有 --git-dir，多問一次" 'git commit --message="說明 --git-dir 與 cd"' "$sw"
expect_at ask "$wt" "$repo" "-am 加訊息，裡面有 -C，多問一次"             'git commit -am "說明 cd 與 -C"' "$sw"
expect_at ask "$wt" "$repo" "訊息用 cat 的 heredoc，裡面有 cd，多問一次"    "git commit -m \"\$(cat <<'EOF'${nl}說明 cd、git -C、--git-dir、-R 都只是文字${nl}EOF${nl})\"" "$sw"
expect_at ask "$wt" "$repo" "MR 標題與內文裡有 -R 的字樣，多問一次"        'gh pr create --fill --title "Fix -R handling" --body "all good"' "$pr"
expect_at ask "$wt" "$repo" "MR 內文裡有 --head 的字樣，多問一次"          'gh pr create --fill --body "之後用 --head 指定分支"' "$pr"
expect_at ask "$wt" "$repo" "MR 內文裡提到 gh pr create，多問一次"         'gh pr create --fill --body "之後用 gh pr create 與 git commit 說明流程"' "$pr"
expect_at ask "$wt" "$repo" "提交訊息之後真的 cd"                 'git commit -m "x" && cd /tmp' "$sw"
expect_at ask "$wt" "$repo" "訊息有指令替換，裡面的 cd 要看到"    "git commit -m \"\$(cd \"$repo\" && echo x)\"" "$sw"
expect_at ask "$wt" "$repo" "訊息的定界字沒有加引號，內文會被展開，裡面的 cd 要看到" "git commit -m \"\$(cat <<EOF${nl}\$(cd \"$repo\")${nl}EOF${nl})\"" "$sw"
expect_at ask "$wt" "$repo" "bash -c 的引號裡的 cd 也看得到" "bash -c \"cd \\\"$repo\\\" && git commit -m x\"" "$sw"
# 詢問訊息裡要有「改用檔案」的提示。
expect_at ask "$wt" "$repo" "換資料夾的詢問訊息提示可以改用 git commit -F"   'git commit -m "說明 cd"' "git commit -F <檔案>"
expect_at ask "$wt" "$repo" "提 MR 的詢問訊息提示可以改用 --body-file"      'gh pr create --fill --body "說明 --head"' "gh pr create --body-file <檔案>"
# 回歸：文字裡有選項的樣子、引號不成對、heredoc 的結尾字不對，都不能把真的 cd、git -C、--head 藏起來。
# 舊版把「選項後面的引號文字」拿掉，這些寫法都讓拿掉的範圍跨過了真的指令，結果放行。
expect_at ask "$wt" "$repo" "-d 的值是引號包住的 \"--head\"，要看到"            'gh pr create --fill -d "--head" feat/other' "$pr"
expect_at ask "$wt" "$repo" "-am 的值是 \"--head=…\"，要看到"                  'gh pr create --fill -am "--head=feat/other"' "$pr"
expect_at ask "$wt" "$repo" "內文用 heredoc，後面接真的 gh pr create --head"   "gh pr create --fill --body \"\$(cat <<'EOF'${nl}msg${nl}EOF${nl}gh pr create --fill --head feat/other${nl}true${nl})\"" "$pr"
# 提 MR 時指定了別的分支或倉庫，或寫法認不得：蓋章是蓋在目前分支上的，不能當根據，一律問。
# 下面的 worktree 已蓋章，舊版會看章放行。
expect_at ask "$wt" "$repo" "gh pr create --head"            'gh pr create --fill --head feat/other' "$pr"
expect_at ask "$wt" "$repo" "gh pr create --head=…"          'gh pr create --fill --head=feat/other' "$pr"
expect_at ask "$wt" "$repo" "gh pr create -H"                'gh pr create --fill -H feat/other' "$pr"
expect_at ask "$wt" "$repo" "gh pr create -H 與別的短選項合在一起" 'gh pr create -fH feat/other' "$pr"
expect_at ask "$wt" "$repo" "gh pr create --repo"            'gh pr create --fill --repo owner/other' "$pr"
expect_at ask "$wt" "$repo" "gh pr create -R"                'gh pr create --fill -R owner/other' "$pr"
expect_at ask "$wt" "$repo" "gh pr create -R 黏著值"          'gh pr create --fill -Rowner/other' "$pr"
expect_at ask "$wt" "$repo" "gh -R … pr create"              'gh -R owner/other pr create --fill' "$pr"
expect_at ask "$wt" "$repo" "gh --repo … pr create"          'gh --repo owner/other pr create --fill' "$pr"
expect_at ask "$wt" "$repo" "gh pr -R … create"              'gh pr -R owner/other create --fill' "$pr"
expect_at ask "$wt" "$repo" "帶路徑的 gh 不是標準寫法"        '/opt/homebrew/bin/gh pr create --fill' "$pr"
expect_at ask "$wt" "$repo" "glab mr create --source-branch" 'glab mr create --source-branch feat/other' "$pr"
expect_at ask "$wt" "$repo" "glab mr create -s"              'glab mr create -s feat/other' "$pr"
expect_at ask "$wt" "$repo" "glab mr create --repo"          'glab mr create --repo owner/other' "$pr"
expect_at ask "$wt" "$repo" "接在別的指令後面的 gh pr create --head" 'git status && gh pr create --fill --head feat/other' "$pr"
expect_at ask "$wt" "$repo" "標題之後真的接了 -R"                'gh pr create --fill --title "x" -R owner/other' "$pr"
expect_at ask   "$wt" "$repo" "MR 內文有指令替換，裡面的 gh pr create 要看到" "gh pr create --fill --body \"\$(gh pr create --fill --head feat/other)\"" "$pr"
# 認得是提 MR，卻不是標準寫法：不放行（這個 worktree 已蓋章，舊版會看章放行）。
for c in 'time gh pr create --fill' 'command gh pr create --fill' 'env gh pr create --fill' 'FOO=1 gh pr create --fill' \
         'if true; then gh pr create --fill; fi' 'gh pr create --fill && /opt/homebrew/bin/gh pr create --fill' \
         'gh pr create --fill && FOO=1 gh pr create --fill' "gh pr create --fill${nl}command gh pr create --fill" \
         'echo x | gh pr create --fill --head feat/other' 'command glab mr create' 'env FOO=1 glab mr create'; do
  expect_at ask "$wt" "$repo" "提 MR 的寫法不是標準寫法：$c" "$c" "$pr"
done
for c in 'GH_REPO=owner/other gh pr create --fill' 'export GH_REPO=owner/other && gh pr create --fill' \
         'GH_HOST=example.com gh pr create --fill' 'GITLAB_HOST=example.com glab mr create' \
         'env GH_REPO=owner/other gh pr create --fill' 'export GH_HOST=example.com && gh pr create --fill' \
         'GH_CONFIG_DIR=/tmp/other gh pr create --fill' 'GITLAB_TOKEN=x glab mr create' 'export GLAB_CONFIG_DIR=/tmp/other; glab mr create'; do
  expect_at ask "$wt" "$repo" "用環境變數指定平台或倉庫：$c" "$c" "$pr"
done
expect_at ask "$wt" "$repo" "選項加了單引號：'--head'"           "gh pr create --fill '--head' feat/other" "$pr"
expect_at ask "$wt" "$repo" "選項加了雙引號：\"-R\""             'gh pr create --fill "-R" owner/other' "$pr"
expect_at ask "$wt" "$repo" "選項裡有反斜線：--head\\=x"          'gh pr create --fill --head\=feat/other' "$pr"
expect_at ask "$wt" "$repo" "選項與引號黏在一起：-R\"x\""         'gh pr create --fill -R"owner/other"' "$pr"
expect_at allow "$wt" "$repo" "標準寫法加上純文字選項，放行"      'gh pr create --fill --title "新增首頁卡片" --body "說明"'
expect_at allow "$wt" "$repo" "glab 的標準寫法，放行"             'glab mr create --fill'
# gh pr new 是 gh pr create 的內建別名（glab mr new 也是），照 create 處理。
expect_at allow "$wt" "$repo" "已蓋章，gh pr new 的標準寫法放行"      'gh pr new --fill'
expect_at allow "$wt" "$repo" "已蓋章，glab mr new 的標準寫法放行"    'glab mr new'
expect_at ask   "$wt" "$repo" "gh pr new 加了 --head 要問"            'gh pr new --fill --head feat/other' "$pr"
expect_at ask   "$wt" "$repo" "command gh pr new 不是標準寫法"        'command gh pr new --fill' "$pr"
# gh 與 pr 之間、pr 與 create 之間的選項值裡有引號包住的 ; & |，照樣認得是提 MR 與合併 MR。
expect_at ask   "$wt" "$repo" "gh 與 pr 之間的選項值裡有分號（提 MR）"   'gh --repo "a;b" pr create --fill' "$pr"
expect_at ask   "$wt" "$repo" "pr 與 create 之間的選項值裡有分號"        'gh pr --repo "a;b" create --fill' "$pr"
expect_at allow "$wt" "$repo" "兩段都是標準寫法，放行"            'gh pr create --fill && gh pr create --fill'
expect_at allow "$wt" "$repo" "兩行都是標準寫法，放行"            "gh pr create --fill${nl}gh pr create --draft"
expect_at ask   "$wt" "$repo" "-Rm 這種黏在一起的選項，R 要看得到"  'gh pr create --fill -Rm "msg" owner/other' "$pr"
# 合併 MR：任何寫法都要問。
mg="在代管平台上合併 MR 需要你本人確認"
for c in 'gh pr merge 12' 'command gh pr merge 12' 'env gh pr merge 12' 'gh -R owner/other pr merge 12' \
         'gh -R "a&b" pr merge 12' 'gh pr -R "a|b" merge 12' \
         '/opt/homebrew/bin/gh pr merge 12' 'FOO=1 gh pr merge 12' 'glab mr merge 12' 'time glab mr merge 12' '(gh pr merge 12)' 'gh pr merge 12;echo ok' \
         'glab mr accept 12'; do
  expect_at ask "$wt" "$repo" "合併 MR 一律要問：$c" "$c" "$mg"
done
run_dir=$nogit

# --- 功能分支
git switch -q -c feat/x
expect allow "在功能分支上提交，放行"                          'git commit -m "x"'
expect deny  "同一行先切回 main 再提交，擋下"                  'git switch main && git commit -m "x"' "不要直接在 main 上提交"
# 不在 main 上，提交、合併本來就不受限制：寫法認不認得都不影響結果，不能多問。
for c in 'LANG=C git commit -m x' 'git --no-pager commit -m x' 'command git commit -m x' 'git "commit" -m x' \
         '(git commit -m x);echo ok' 'git commit -m x;echo ok' 'echo "git commit on main"'; do
  expect allow "在功能分支上，寫法不論標準與否都放行：$c" "$c"
done
expect ask   "在功能分支上，提交訊息裡有 cd 與 git -C 的字樣，也多問一次" 'git commit -m "改用 cd 與 git -C 說明"' "$sw"
# 回歸（使用者決定拿掉「引號文字不算」那一步）：下面每一條都有真的 cd、git -C 或沒蓋章的提 MR，
# 前面接著長得像選項的文字（' -m '、" -t "）、不成對的引號（don't）、結尾字不對的 heredoc、包住指令的引號。
# 舊版把「選項後面的引號文字」拿掉，拿掉的範圍跨過真的指令，結果放行。這裡要全部問到。
expect ask   "前面有 grep ' -m '，後面真的 cd 再提交" "grep -n ' -m ' a && cd \"$away\" && git commit -m 'x'" "$sw"
expect ask   "前面有 grep \" -t \"，後面真的 git -C 提交" "grep -n \" -t \" a && git -C \"$away\" commit -m \"x\"" "$sw"
expect ask   "heredoc 的結尾字不對，後面真的 cd 再提交" "git commit -m \"\$(cat <<'EOF'${NL}msg${NL}EOF${NL}cd \"$away\" && git commit -m y${NL}X${NL})\"" "$sw"
expect ask   "tmux 的引號裡包著 cd 與提交" "tmux new-session -d \"cd $away && git commit -m x\"" "$sw"
expect ask   "引號不成對（don't），後面真的 cd 再推送" "echo \"don't use -m 'x\" && cd \"$away\" && git push origin feat/x && echo \"it's done\"" "$sw"
expect ask   "註解裡的引號沒有結束，下一行真的 cd 再提交" "git status # -m \"${NL}cd \"$away\" && git commit -m x${NL}\"" "$sw"
# 沒蓋章的分支：前面有 grep " -t "，後面的 command gh pr create 不能放行（不是標準寫法的第一個字，所以不是 deny，要問）。
expect ask   "沒蓋章，前面有 grep \" -t \"，後面是 command gh pr create" "grep -n \" -t \" a && command gh pr create --title \"x\"" "$pr"
# 引號包住的 ; & |，或從字中間開始的引號，也要認得是換資料夾後的提交。
expect ask   "cd 之後的提交，-c 的值是 \"user.name=A&B\"" "cd \"$away\" && git -c \"user.name=A&B\" commit -m x" "$sw"
expect ask   "-c 的值有引號包住的分號，後面接 -C" "git -c \"a.b=1;2\" -C \"$away\" commit -m x" "$sw"
expect ask   "-c 的值裡的 & 用反斜線跳脫，後面接 -C" "git -c user.name=A\\&B -C \"$away\" commit -m x" "$sw"
echo b > b.txt; commit work

# --- 推送：只放行標準寫法「git push [-u] <遠端> <已存在的本機功能分支>」，其餘都要使用者確認。
# 下面「要確認」的情境是抽樣，不是清單：規則不靠列舉危險的寫法，認不得的一律問。
# 另外建幾個名字特別的本機分支，讓「分支存在」這個條件不會碰巧替別的條件擋下來：
# 與遠端同名的 origin，以及名字本身就以加號開頭的 +feat/x（git 建得出來）。
git branch feat/main-page; git branch origin; git branch '+feat/x'
odd="不是標準寫法"; tomain="推送 main 到遠端需要你本人確認"
expect allow "推送功能分支，放行"                              'git push -u origin feat/x'
expect allow "不帶 -u 也放行"                                  'git push origin feat/x'
expect allow "選項寫成 --set-upstream 也放行"                  'git push --set-upstream origin feat/x'
expect allow "後面接輸出重導向與其他指令，放行"                'git push -u origin feat/x 2>&1 | tail -3'
expect allow "提交之後接著推送功能分支，放行"                  'git add -A && git commit -m "x" && git push -u origin feat/x'
expect allow "名字裡含有 main 的功能分支，放行"                'git push origin feat/main-page'
expect ask   "從功能分支推送 main 要使用者確認"                'git push origin main' "$tomain"
expect ask   "主分支名稱後面緊接著分號"                        'git push origin main;echo 完成' "$tomain"
expect ask   "一行裡第二次推送的是 main，也要確認"             'git push -u origin feat/x && git push origin main' "$tomain"
expect ask   "把目前的提交推到遠端的 main"                     'git push origin HEAD:main' "$odd"
expect ask   "用完整的參照名稱推到遠端的 main"                 'git push origin HEAD:refs/heads/main' "$odd"
expect ask   "單獨寫完整的參照名稱"                            'git push origin refs/heads/main' "$odd"
expect ask   "省略前半段的參照名稱"                            'git push origin heads/main' "$odd"
expect ask   "主分支名稱包在引號裡"                            'git push origin "main"' "$odd"
expect ask   "一次推送所有分支"                                'git push --all origin' "$odd"
expect ask   "一次推送所有分支，後面緊接著分號"                'git push origin --branches;echo 完成' "$odd"
expect ask   "強制推送"                                        'git push --force origin feat/x' "$odd"
expect ask   "強制推送的短選項"                                'git push -f origin feat/x' "$odd"
expect ask   "強制推送的短選項和別的選項黏在一起"              'git push -uf origin feat/x' "$odd"
expect ask   "有條件的強制推送"                                'git push --force-with-lease origin feat/x' "$odd"
expect ask   "參照前面加上加號的強制推送"                      'git push origin +feat/x' "$odd"
expect ask   "加號和參照一起包在引號裡"                        'git push origin "+feat/x"' "$odd"
expect ask   "包在括號裡的鏡像推送"                            '(git push --mirror)' "$odd"
expect ask   "選項佔了遠端的位置，即使剛好有同名的本機分支"    'git push --force origin' "$odd"
expect ask   "不帶任何參數的推送"                              'git push' "$odd"
expect ask   "只寫遠端、不寫分支"                              'git push origin' "$odd"
expect ask   "用 HEAD 代替分支名稱"                            'git push origin HEAD' "$odd"
expect ask   "分支名稱放在變數裡"                              'git push origin "$b"' "$odd"
expect ask   "不存在的分支"                                    'git push origin maintenance' "$odd"
expect ask   "推到遠端的另一個名字"                            'git push origin feat/x:feat/y' "$odd"
expect ask   "刪除遠端的分支"                                  'git push origin --delete feat/x' "$odd"
expect ask   "一次推送兩個分支"                                'git push origin feat/x feat/main-page' "$odd"
expect ask   "遠端寫成網址，不是遠端的名字"                    'git push https://example.com/x.git feat/x' "$odd"
# 推送的偵測刻意放寬：git 前面帶著別的東西、中間夾著全域選項，都還是推送。
expect ask   "前面帶環境變數的推送"                            'HTTPS_PROXY=http://proxy.example:8080 git push origin main' "$tomain"
expect ask   "寫在 if 裡面的推送"                              'if true; then git push origin main; fi' "$tomain"
expect ask   "前面加上 time 的推送"                            'time git push origin HEAD:main' "$odd"
expect ask   "git 與 push 之間有全域選項"                      'git --no-pager push origin main' "$tomain"
expect ask   "git 與 push 之間的全域選項後面隔著空格接值"      'git --namespace ns push --force origin main' "$tomain"
expect ask   "全域選項的值包在引號裡，中間有空格"              'git -c "user.name=示範 用" push origin main' "$tomain"
expect ask   "包在引號裡交給另一個 shell 執行的推送"           "bash -c 'git push origin main'" "$odd"
expect ask   "提交訊息裡提到 git push 會多問一次，寧可多問"    'git commit -m "說明 git push 的規則"' "$odd"
# 選項的值裡有空格、引號包住的 ; & |、換行，或從字中間開始的引號（key="a b"）：照樣認得這是推送。
# 舊版的偵測跨不過這些，標準寫法又不認 -c，結果整條放行，真的推到遠端的 main。
expect ask   "-c 的值從字中間開始有引號，推送到 HEAD:main"          'git -c user.name="Carl Chan" push origin HEAD:main' "$odd"
expect ask   "-c 的值是帶空格的標頭，推送到 feat/x:main"           'git -c http.extraHeader="Authorization: Bearer $TOKEN" push origin feat/x:main' "$odd"
expect ask   "兩個 -c，值是空的與單引號包住的，強制推送 main"      "git -c credential.helper= -c credential.helper='!gh auth git-credential' push --force origin main" "$tomain"
expect ask   "-c 的值是引號包住、中間換行的"                        "git -c \"a=1${NL}2\" push origin main" "$tomain"
expect ask   "-c 的值裡有引號包住的 &"                              'git -c "user.name=A & B" push origin main' "$tomain"
expect ask   "-c 的值裡有雙引號包住的跳脫引號"                      'git -c "user.name=A \"B & C\" D" push origin main' "$tomain"
expect ask   "-c 的值裡的 & 用反斜線跳脫"                           'git -c user.name=A\&B push origin main' "$tomain"
# git 與 push 之間有含 & 的重導向（2>&1、>&2）：重導向不是指令的分隔，照樣認得是推送。
expect ask   "git 與 push 之間有 2>&1，強制推送 main"               'git --no-pager 2>&1 push --force origin main' "$tomain"
expect ask   "-c 的值後面黏著 >&2，強制推送 main"                    'git -c x=1>&2 push --force origin main' "$tomain"
expect ask   "全域選項後面黏著 >&2，強制推送 main"                   'git --no-pager>&2 push --force origin main' "$tomain"
# 預設詢問：git 與 push 之間的東西認不出形狀（重導向、指令替換裡又夾著引號），只要同一段看得到 git … push 就當成推送。
expect ask   "git 與 push 之間只有重導向，強制推送 main"             'git 2>/dev/null push --force origin main' "$tomain"
expect ask   "-c 的值是指令替換，推送 main"                          'git -c http.extraHeader=$(cat hdr.txt) push origin main' "$tomain"
expect ask   "-c 的值是指令替換，裡面又有引號"                       'git -c x="$(echo "a b")" push --force origin main' "$tomain"
expect ask   "-c 的值是指令替換，裡面的引號包著空格"                 'git -c user.name="$(git log -1 --format="%an %ae")" push origin main' "$tomain"
expect ask   "前面一段是 git stash push（例外），後面那段的推送照樣要問" 'git stash push && git 2>/dev/null push origin main' "$tomain"
# 例外的比對結果可以跨過換行、$( )、反引號：例外只拿掉開頭的 git，裡面另一個真的推送照樣要問（驗證審查員實測曾放行）。
expect ask   "git log 那一行之後換行接推送"                           "git log -1${NL}git 2>/dev/null push --force origin main" "$tomain"
expect ask   "git log 的參數是含推送的指令替換"                       'git log -1 $(git 2>/dev/null push --force origin main)' "$tomain"
expect ask   "git log 的參數是含推送的反引號"                         'git log -1 `git 2>/dev/null push --force origin main`' "$odd"
# 程序替換 <( ) 不在「引號可能配錯就問」的寫法裡，只有「例外只拿掉開頭的 git」這一層管。
expect ask   "git log 的參數是含推送的程序替換"                       'git log -1 <(git 2>/dev/null push --force origin main)' "$tomain"
expect ask   "git stash list 那一行之後換行接推送到 HEAD:main"        "git stash list${NL}git 2>/dev/null push origin HEAD:main )" "$odd"
# 多行指令看得到 git 與 push 就問，例外（git stash push）也不放行：引號配錯時，換行可能其實在字裡（F-7 的根本修法）。
expect ask   "git log 那一行之後換行接 git stash push（多行一律問）"  "git log -1${NL}git stash push" "$odd"
# 指令替換裡又有一層引號，換行落在裡層的引號裡：引號的判斷會把它當成在引號外。曾因此放行（驗證審查員實測，e87788d 之後）。
expect ask   "-c 的值是指令替換，裡層引號裡換行，強制推送 main"      "git -c x=\"\$(echo \"a${NL}b\")\" push --force origin main" "$tomain"
expect ask   "-c 的值是指令替換，裡層引號裡換行，推送到 HEAD:main"   "git -c user.name=\"\$(printf \"%s\" \"Carl${NL}Chan\")\" push origin HEAD:main" "$odd"
expect ask   "-c 的值是反引號，裡層引號裡換行，強制推送 main"        "git -c x=\"\`echo \"a${NL}b\"\`\" push --force origin main" "$tomain"
expect allow "對照：有換行與指令替換，但沒有推送"                    "d=\$(mktemp -d)${NL}git status"
# 引號可能配錯的寫法：${ }、<( ) 跨行，$( )、反引號、${ } 裡的引號又夾著 ; ' 等字元，$'…' 裡跳脫的單引號。
# 看得到 git 與 push 就問，git 不在開頭也一樣（Opus 看 F-7 修正時實測曾放行）。
expect ask   "git 不在開頭，指令替換的裡層引號裡換行"               "x=1; git -c x=\"\$(echo \"a${NL}b\")\" push --force origin main" "$tomain"
expect ask   "\${ } 的裡層引號裡換行，強制推送 main"                 "git -c user.name=\"\${n:-\"Carl${NL}Chan\"}\" push --force origin main" "$tomain"
expect ask   "<( ) 裡換行，強制推送 main"                             "git -c core.hooksPath=<(echo a${NL}echo b) push --force origin main" "$tomain"
expect ask   "單行：指令替換的裡層引號裡有分號"                       'git -c user.name="$(echo "Carl;Chan")" push --force origin main' "$tomain"
expect ask   "單行：反引號的裡層引號裡有分號"                         'git -c x="`echo "a;b"`" push --force origin main' "$tomain"
expect ask   '單行：${ } 的裡層引號裡有分號'                          'git -c user.name="${n:-"a;b"}" push --force origin main' "$tomain"
expect ask   "單行：$'…' 裡跳脫的單引號"                             "git -c x=\$'it\\'s' push --force origin main" "$tomain"
expect allow "對照：單行的指令替換，沒有推送"                         'git log -1 --format=%H "$(cat ref.txt)"'
# 很長的指令也要在 hook 的時限（15 秒）內判斷完：一行一個例外形狀的 git log … push，最後接一個真的推送。
# 曾經比對會跨行一路延伸到最後一個 push，又每命中一次例外就從頭重掃，170 行要 48 秒（驗證審查員實測）；
# 只修掉從頭重掃、比對仍跨行時，400 行要 37 秒、300 行約 15 秒。
long=""; for i in $(seq 1 300); do long+="git log --grep push -${i}${NL}"; done
started=$SECONDS
expect ask   "300 行例外形狀的 git log 之後接強制推送 main"           "${long}git 2>/dev/null push --force origin main" "$tomain"
if [ $((SECONDS - started)) -le 5 ]; then pass=$((pass + 1))
else mismatch "300 行的指令要在 5 秒內判斷完" "花了 $((SECONDS - started)) 秒"; fi
# 重導向 <& 與反引號的指令替換：都不是指令的分隔。
expect ask   "git 與 push 之間有 <&0，強制推送 main"                  'git <&0 push --force origin main' "$tomain"
expect ask   "-c 的值是含管線的反引號，強制推送 main"                 'git -c x=`echo a | tr a b` push --force origin main' "$tomain"
expect allow "對照：git stash push 加重導向，不是推送"              'git stash push 2>&1'
expect allow "對照：git log --grep push 加重導向，不是推送"         'git log --grep push 2>&1'
expect allow "對照：標準寫法的推送加 2>&1，放行"                    'git push -u origin feat/x 2>&1'
# push 的參數到換行為止：下一行的 main 不是這次推送的參數，理由要寫「不是標準寫法」。
expect ask   "強制推送，下一行才有 main"                             "git push -f origin feat/x${NL}echo main" "$odd"
# push 開頭的子指令（自訂別名 pushall 這類）：備用的偵測只認完整的 push，這種寫法靠精確的偵測認出來。
# 每一種前置寫法各一條：環境變數、全域選項、選項隔著空格的值、引號包住的值。
expect ask   "push 開頭的自訂別名"                                   'git pushall origin feat/x' "$odd"
expect ask   "前面帶環境變數的 push 開頭別名"                        'HTTPS_PROXY=http://proxy.example:8080 git pushall origin feat/x' "$odd"
expect ask   "git 與 push 開頭別名之間有全域選項"                     'git --no-pager pushall origin feat/x' "$odd"
expect ask   "全域選項隔著空格接值，再接 push 開頭別名"               'git --namespace ns pushall origin feat/x' "$odd"
expect ask   "全域選項的值包在引號裡，再接 push 開頭別名"             'git -c "user.name=示範 用" pushall origin feat/x' "$odd"
# 對照組：標準寫法與不是推送的指令照樣放行。
expect allow "對照：標準寫法的推送，放行"                          'git push -u origin feat/x'
expect allow "對照：git status 放行"                               'git status'
expect allow "對照：git log --oneline 放行"                        'git log --oneline'
# push 後面的參數遇到右括號就結束：括號外的 main 不是這次推送的參數，理由要寫「不是標準寫法」。
expect ask   "括號裡的推送，後面另一行才有 main"                    "(git --no-pager push origin feat/x)${NL}echo main" "$odd"
expect allow "git stash push 不是推送，放行"                   'git stash push -m 暫存'
expect allow "在紀錄裡搜尋 push 這個字不是推送，放行"          'git log --grep push'
# 標準寫法必須是一個完整的指令。只檢查其中一段的話，夾在前後的東西會被漏看。
# 前七個是安全審查找到的：關卡曾經只看到第一個重導向為止，或從最後一個 push 開始看。
expect ask   "重導向後面接著強制推送的選項"                    'git push origin feat/x 2>&1 --force' "$odd"
expect ask   "重導向後面接著有條件的強制推送，再接管線"        'git push origin feat/x 2>&1 --force-with-lease | tail -3' "$odd"
expect ask   "&> 重導向後面接著強制推送的選項"                 'git push origin feat/x &>/dev/null --force' "$odd"
expect ask   "重導向後面又點名 main"                           'git push origin feat/x >/dev/null main' "$tomain"
expect ask   "重導向後面接著推到遠端 main 的寫法"              'git push origin feat/x 2>&1 feat/x:main' "$odd"
expect ask   "選項的值剛好是 push 這個字"                      'git push -f -o push origin feat/x' "$odd"
expect ask   "重導向後面接著加號參照"                          'git push origin feat/x 2>/dev/null +main' "$odd"
# git 的設定可以改掉推送的目的地：remote.origin.push 會讓 git push origin feat/x 推到 main。
# 設定可以寫在 git 與 push 之間、寫在前面的環境變數裡，或寫在版本庫的設定檔裡。
cfg='remote.origin.push=refs/heads/feat/x:refs/heads/main'
expect ask   "git 與 push 之間用 -c 設定推送目的地"            "git -c $cfg push origin feat/x" "$odd"
expect ask   "前面用環境變數設定推送目的地"                    "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=remote.origin.push GIT_CONFIG_VALUE_0=refs/heads/feat/x:refs/heads/main git push origin feat/x" "$odd"
git config remote.origin.push refs/heads/feat/x:refs/heads/main
expect ask   "版本庫的設定檔裡有 remote.origin.push 時，標準寫法也要確認" 'git push origin feat/x' "設定了 remote.origin.push"
git config --unset remote.origin.push
git config remote.upstream.push refs/heads/feat/x:refs/heads/main
expect ask   "遠端不叫 origin 時，它的 remote.<遠端>.push 一樣要確認"     'git push upstream feat/x' "設定了 remote.upstream.push"
git config --unset remote.upstream.push
# push.default 是 upstream（舊名 tracking），而且分支設了上游時，git push origin feat/x 會推到 feat/x 的上游。
git config branch.feat/x.remote origin; git config branch.feat/x.merge refs/heads/main
expect allow "分支的上游是 main，但 push.default 沒設成 upstream，放行"    'git push origin feat/x'
git config push.default upstream
expect ask   "push.default 是 upstream，分支的上游是 main，標準寫法也要確認" 'git push origin feat/x' "上游是 refs/heads/main"
git config push.default tracking
expect ask   "push.default 是舊名 tracking，也一樣要確認"                     'git push origin feat/x' "上游是 refs/heads/main"
git config branch.feat/x.merge refs/heads/feat/x
expect allow "push.default 是 tracking，分支的上游就是同名的分支，放行"   'git push origin feat/x'
git config --unset branch.feat/x.remote; git config --unset branch.feat/x.merge; git config --unset push.default
# 換行在 shell 裡是指令的分隔，不是空白：下面第一條其實是兩個指令，git push origin 會照設定推送目前的分支。
# 被反斜線跳脫的換行則會被 shell 接起來，前後是同一個指令。
NL=$'\n'
expect ask   "遠端與分支之間換行"                              "git push origin${NL}feat/x" "$odd"
expect ask   "git 與 push 之間是跳脫的換行"                    "git \\${NL}push origin main" "$tomain"
expect ask   "跳脫的換行把全域選項接到推送前面"                "git -c $cfg \\${NL}push origin feat/x" "$odd"
expect ask   "跳脫的換行把環境變數接到標準寫法前面"            "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=remote.origin.push GIT_CONFIG_VALUE_0=refs/heads/feat/x:refs/heads/main \\${NL}git push origin feat/x" "$odd"
# 被反斜線跳脫的分號、>& 與 >| 重導向都不是指令的開頭：後面的 git push 其實是前一個指令的參數。
expect ask   "標準寫法接在跳脫的分號後面"                      "git -c $cfg \\; git push origin feat/x" "$odd"
expect ask   "標準寫法接在 >& 重導向後面"                      "git -c $cfg >&git push origin feat/x" "$odd"
expect ask   "標準寫法接在 >| 重導向後面"                      "git -c $cfg >|git push origin feat/x" "$odd"
# 分支是否存在要比對完整的名字。macOS 的檔案系統不分大小寫，show-ref 會把 Feat/X 當成 feat/x。
expect ask   "分支名稱只是大小寫不同"                          'git push origin Feat/X' "$odd"
expect ask   "主分支名稱只是大小寫不同"                        'git push origin MAIN' "$odd"
expect ask   "分支名稱只寫了前半段"                            'git push origin feat' "$odd"
# git update-ref 建得出名字以連字號開頭的分支，但 git push 會把 -f 當成強制推送的選項。
git update-ref refs/heads/-f HEAD
expect ask   "分支名稱以連字號開頭，即使真的有這個分支"        'git push origin -f' "$odd"
git update-ref -d refs/heads/-f
# 標準寫法拿掉之後，前面那個推送多出來的參數必須還留在原處被看到。
# 比對到的文字包含指令開頭符號的前一個字，所以兩處的分號前面都要是 e（done; 與 --force;）才會一字不差。
expect ask   "前一個推送的開頭與後一個標準寫法一字不差"        'echo done; git push origin feat/x 2>&1 --force; git push origin feat/x' "$odd"
expect allow "一行裡推送兩個功能分支，逐一檢查後放行"          'git push origin feat/x && git push origin feat/main-page'
expect allow "接在分號後面的標準寫法，放行"                    'git status; git push -u origin feat/x'
expect allow "寫在括號裡的標準寫法，放行"                      '(git push -u origin feat/x)'
expect allow "標準寫法的前後各有一行別的指令，放行"            "echo 開始${NL}git push -u origin feat/x${NL}echo 完成"

# --- 未蓋章時的合併與提 MR
expect deny  "未蓋章不能提 MR"                                 'gh pr create --fill' "尚未完成自審"
# deny 先判斷：標題裡的 -R、換了資料夾、指定了別的分支，都不能讓未蓋章的 MR 從 deny 變成 ask。
expect deny  "標題裡有 -R 的字樣，仍是標準寫法，未蓋章照樣擋"   'gh pr create --title "Fix -R handling"' "尚未完成自審"
expect deny  "內文裡有 cd 與 --head 的字樣，未蓋章照樣擋"       'gh pr create --title "x" --body "cd 與 --head 只是文字"' "尚未完成自審"
expect deny  "cd . 之後提 MR，未蓋章照樣擋"                    'cd . && gh pr create --fill' "尚未完成自審"
expect deny  "標準寫法加了 --head，未蓋章照樣擋"                'gh pr create --fill --head feat/other' "尚未完成自審"
expect deny  "括號與分號結尾的標準寫法，未蓋章照樣擋"          '(gh pr create --fill);echo ok' "尚未完成自審"
expect deny  "glab 未蓋章也擋"                                 'glab mr create;echo ok' "尚未完成自審"
expect deny  "gh pr new 是 gh pr create 的別名，未蓋章也擋"     'gh pr new --fill' "尚未完成自審"
expect deny  "glab mr new 未蓋章也擋"                          'glab mr new' "尚未完成自審"
git switch -q main
expect deny  "未蓋章的分支不能合併進 main"                     'git merge --no-ff feat/x' "尚未完成自審"
expect deny  "git -C . 合併未蓋章的分支，照目前位置擋下"        'git -C . merge --no-ff feat/x' "尚未完成自審"
expect deny  "cd . 之後合併未蓋章的分支，照目前位置擋下"        'cd . && git merge --no-ff feat/x' "尚未完成自審"
expect deny  "括號與分號結尾的合併，未蓋章照樣擋"               '(git merge --no-ff feat/x);echo ok' "尚未完成自審"
expect allow "放棄合併不受限制"                                'git merge --abort'
expect_mark fail "在 main 上不能蓋章" "蓋章只用於功能分支"
git switch -q feat/x

# --- 蓋章的條件：MR 說明的內容
expect_mark fail "沒有 MR 說明不能蓋章" "找不到已提交的 MR 說明"
write_doc unfilled; commit "doc 未填"
expect_mark fail "MR 說明還有（待填）不能蓋章" "還有沒填的地方"
write_doc unfilled2; commit "doc 未填，帶說明文字"
expect_mark fail "MR 說明還有（待填：…）不能蓋章" "還有沒填的地方"
write_doc norisk; commit "doc 沒寫風險等級"
expect_mark fail "MR 說明沒寫風險等級不能蓋章" "沒有寫明風險等級"
for title in 正確性驗證 這些檢查抓不到什麼 需要你親自看或驗證的 風險與還原; do
  write_doc filled "$title"; commit "doc 缺章節 $title"
  expect_mark fail "MR 說明缺少「${title}」一節不能蓋章" "缺少章節：${title}"
done
write_doc noresult; commit "doc 沒寫自審結果"
expect_mark fail "自審結果沒寫在自己的章節裡不能蓋章" "沒有寫結果"
write_doc misplaced; commit "doc 把結果寫在別的章節"
expect_mark fail "結果寫在標題提到「自審結果」的別的章節裡，不能蓋章" "沒有寫結果"
write_doc filled
expect_mark fail "有未提交的變更不能蓋章" "還有未提交的變更"
commit "doc 填好"
expect_mark ok   "內容齊全，且聲明沒有看得見的成果時，可以蓋章"
write_doc nonenote; commit "doc 的聲明後面用括號說明理由"
expect_mark ok   "聲明後面接括號說明理由，也算聲明"

# --- 蓋章的條件：基線檢查。找不到或不能執行都要拒絕，不能當成沒有基線檢查而略過。
printf '#!/bin/sh\nexit 1\n' > scripts/verify.sh; commit "基線檢查會失敗"
expect_mark fail "基線檢查沒有通過時不能蓋章" "基線檢查沒有通過"
chmod -x scripts/verify.sh; commit "基線檢查沒有執行權限"
expect_mark fail "基線檢查沒有執行權限時不能蓋章" "沒有執行權限"
git mv scripts/verify.sh scripts/verify.off; commit "基線檢查不見了"
expect_mark fail "找不到基線檢查時不能蓋章" "找不到基線檢查"
mkdir -p .claude; echo 'BASELINE_CMD=""' > .claude/mr.conf; commit "專案設定：沒有基線檢查"
expect_mark ok   "專案在設定裡明確表示沒有基線檢查時，可以蓋章"
git rm -q .claude/mr.conf; git mv scripts/verify.off scripts/verify.sh
printf '#!/bin/sh\nexit 0\n' > scripts/verify.sh; chmod +x scripts/verify.sh; commit "基線檢查會通過"
expect_mark ok   "基線檢查通過後可以蓋章"

write_doc noneelsewhere; commit "doc 把無成果的聲明寫在別的章節"
expect_mark fail "「使用者看得到的變化：無」寫在別的章節不算聲明，不能蓋章" "沒有附上成果證據"

# --- 蓋章的條件：成果驗收一節要附證據
write_doc noevidence; commit "doc 沒附證據"
expect_mark fail "成果驗收沒有附證據，也沒有聲明無成果，不能蓋章" "沒有附上成果證據"
write_doc quoted; commit "doc 只是引述了無成果的那句話"
expect_mark fail "在句子裡引述「使用者看得到的變化：無」不算聲明，不能蓋章" "沒有附上成果證據"
write_doc nonefalse; commit "doc 的句子只是以那幾個字開頭"
expect_mark fail "「使用者看得到的變化：無法截圖…」說的是別件事，不算聲明，不能蓋章" "沒有附上成果證據"
write_doc brokenlink; commit "doc 連到不存在的檔案"
expect_mark fail "證據連結指向不存在的檔案不能蓋章" "連結指向不存在"

# --- 取得證據的條件
write_doc linked
expect_evidence fail "沒有驗收腳本不能取得證據" "找不到驗收腳本"
write_accept fail
expect_evidence fail "驗收腳本失敗時不記錄證據" "驗收腳本執行失敗"
write_accept nothing
expect_evidence fail "驗收腳本沒有產生任何檔案時不記錄證據" "沒有產生任何檔案"
write_accept outside
expect_evidence fail "驗收腳本改動了別處的檔案時不記錄證據" "以外的檔案"
rm -f stray.txt
write_accept selfname
expect_evidence fail "驗收腳本產生了會蓋掉自己的檔案時不記錄證據" "與自己同名"
write_accept ignored
expect_evidence fail "證據檔會被 .gitignore 忽略時不記錄證據" "會被 .gitignore 忽略"
write_accept ok
echo 改到一半 >> b.txt
expect_evidence fail "程式還有未提交的變更時不能取得證據" "請先提交"
git checkout -q -- b.txt

echo "自己放進去的圖" > docs/mr/feat-x/home.png; commit "證據不是由關卡取得"
expect_mark fail "證據檔存在，但不是透過關卡取得的，不能蓋章" "不是透過關卡取得"

echo "舊圖" > docs/mr/feat-x/old.png
expect_evidence fail "證據資料夾裡有這次沒產出的檔案時不記錄證據" "不是這次驗收腳本產生的"
rm -f docs/mr/feat-x/old.png
echo "手放的圖" > docs/mr/feat-x/.manual.png
expect_evidence fail "手放的檔案即使檔名以點開頭，也不記錄證據" "不是這次驗收腳本產生的"
rm -f docs/mr/feat-x/.manual.png
mkdir -p docs/mr/feat-x/sub; echo "手放的" > docs/mr/feat-x/sub/accept.sh
expect_evidence fail "手放在子資料夾裡、與驗收腳本同名的檔案，也不記錄證據" "不是這次驗收腳本產生的"
rm -rf docs/mr/feat-x/sub

expect_evidence ok "條件齊全時可以取得證據"
expect_same "取得證據後，證據檔的內容是驗收腳本這次產出的" "$(cat docs/mr/feat-x/home.png)" "首頁截圖"
commit "取得證據"
expect_mark ok   "證據來自目前的程式時可以蓋章"

write_accept fail
expect_evidence fail "驗收腳本後來壞了，再次取得證據失敗" "驗收腳本執行失敗"
expect_same "驗收腳本中途失敗時，原有的證據原封不動" "$(cat docs/mr/feat-x/home.png)" "首頁截圖"
write_accept ok

# --- 證據資料夾的內容必須與關卡取得時相同
echo "偷改過的圖" > docs/mr/feat-x/home.png; commit "手改證據檔"
expect_mark fail "取得證據之後手改了證據檔，不能蓋章" "內容與關卡取得證據時不同"
expect_evidence ok "重新取得證據，蓋掉手改的內容"
commit "重新取得證據"
expect_mark ok   "重新取得之後可以蓋章"

echo "手放的圖" > docs/mr/feat-x/manual.png; write_doc manuallink; commit "手放一個檔案並連過去"
expect_mark fail "連到手放進去、驗收腳本從未產生的檔案，不能蓋章" "內容與關卡取得證據時不同"
rm -f docs/mr/feat-x/manual.png
write_doc extralink; commit "doc 多了一個壞掉的連結"
expect_mark fail "證據齊全，但說明裡另有一個連結指向不存在的檔案，不能蓋章" "連結指向不存在"
write_doc scriptonly; commit "doc 只連到驗收腳本"
expect_mark fail "只連到驗收腳本本身不算附了證據，不能蓋章" "沒有附上成果證據"
write_doc dotslash; commit "doc 用 /./ 的寫法連到驗收腳本"
expect_mark fail "換一種路徑寫法（/./）連到驗收腳本，也不算附了證據" "沒有附上成果證據"
write_doc dblslash; commit "doc 用兩個斜線的寫法連到驗收腳本"
expect_mark fail "換一種路徑寫法（兩個斜線）連到驗收腳本，也不算附了證據" "沒有附上成果證據"
write_doc dirlink; commit "doc 只連到證據資料夾本身"
expect_mark fail "只連到證據資料夾本身，沒有指出任何一份證據，不能蓋章" "連結指向不存在"
echo "手寫的輸出" > docs/mr/other.txt; write_doc dotdot; commit "doc 的連結跳出了證據資料夾"
expect_mark fail "連結經過證據資料夾再跳出去，不算附了證據，不能蓋章" "沒有附上成果證據"
rm -f docs/mr/other.txt
write_doc titledbad; commit "doc 有一個帶標題的壞連結"
expect_mark fail "帶標題的連結指向不存在的檔案，不能蓋章" "連結指向不存在"
write_doc noneplus; commit "doc 既聲明無成果又附證據"
expect_mark fail "聲明沒有變化卻又附了證據，互相矛盾，不能蓋章" "請二選一"
write_doc linkelsewhere; commit "doc 把證據連結寫在別的章節"
expect_mark fail "證據連結寫在別的章節，成果驗收裡沒有，不能蓋章" "沒有附上成果證據"
mkdir -p docs/mr/reports; echo "被忽略的日報" > docs/mr/reports/daily.txt
write_doc untracked; commit "doc 連到沒進版本庫的檔案"
expect_mark fail "連結指向存在、但沒進版本庫的檔案，不能蓋章" "連結指向不存在"
rm -rf docs/mr/reports
write_doc titled; commit "doc 的連結帶標題"
expect_mark ok   "帶標題的連結指向關卡取得的證據，可以蓋章"

stamp="$(git rev-parse --git-common-dir)/mr-gate-evidence/feat-x"; saved=$(cat "$stamp")
printf '%s\n%s\n' 1111111111111111111111111111111111111111 "$(sed -n 2p "$stamp")" > "$stamp"
expect_mark fail "證據紀錄裡的提交不存在時，不能蓋章" "找不到取得成果證據時的提交"
printf '%s\n' "$saved" > "$stamp"
expect_mark ok   "紀錄復原之後可以蓋章"

write_accept withempty; write_doc emptylink; commit "驗收腳本產生了一個空白的證據檔"
expect_evidence ok "取得含有空白檔的證據"
commit "含有空白檔的證據"
expect_mark fail "連結指向空白的證據檔，不能蓋章" "空白的檔案"
write_accept ok; rm -f docs/mr/feat-x/empty.txt; write_doc linked; commit "拿掉空白的證據檔"
expect_evidence ok "重新取得證據"
write_doc linked; commit "doc 改回來"
expect_mark ok   "改回正確的連結之後可以蓋章"

echo '# 多拍一頁' >> docs/mr/feat-x/accept.sh; commit "改了驗收腳本"
expect_mark fail "驗收腳本在取得證據之後改過，不能蓋章" "內容與關卡取得證據時不同"
expect_evidence ok "驗收腳本改過之後重新取得證據"
expect_mark ok   "重新取得之後可以蓋章"

# --- 取得證據之後程式不能再改；哪些路徑不算程式，由專案明列
echo "補充說明" >> docs/mr/feat-x.md; commit "只改 MR 說明"
expect_mark ok   "取得證據之後只改 MR 說明，證據仍然有效"

mkdir -p docs/review; echo 紀錄 >> docs/review/log.md; commit "改了別的文件"
expect_mark fail "預設設定下，MR 說明目錄以外的文件改過也算過時" "又改過"

mkdir -p .claude; echo 'NEUTRAL_PATHS="docs/** *.md"' > .claude/mr.conf; commit "專案設定：列出不影響產品的路徑"
expect_evidence ok "加上專案設定後重新取得證據"
echo 紀錄 >> docs/review/log.md; echo 說明 > README.md; commit "只改專案列出的文件"
expect_mark ok   "專案設定列出的路徑改過，證據仍然有效"
mkdir -p src/report; echo 樣板 > src/report/daily.md; commit "改了程式目錄裡的 Markdown"
expect_mark fail "程式目錄裡的 Markdown 不在專案列出的路徑內，改過就算過時" "又改過"

expect_evidence ok "程式改過之後重新取得證據"
expect_mark ok   "重新取得證據之後可以蓋章"
echo c > c.txt; commit "取得證據之後又改程式"
expect_mark fail "取得證據之後程式又改過，不能蓋章" "又改過"
expect_evidence ok "程式改過之後重新取得證據"

git commit -q --amend -m "只改寫提交訊息"
expect_mark ok   "只改寫提交訊息、內容沒變時，證據仍然有效"
echo e > e.txt; git add -A; git commit -q --amend -m "改寫提交並夾帶程式變更"
expect_mark fail "改寫提交時夾帶了程式變更，不能蓋章" "又改過"
expect_evidence ok "提交被改寫之後重新取得證據"

# --- 蓋章後
expect_mark ok "條件齊全時可以蓋章"
expect allow "已蓋章可以提 MR"                                 'gh pr create --fill'
expect allow "已蓋章可以用 gh pr new 提 MR"                    'gh pr new --fill'
expect allow "把 main 合併進功能分支（同步），放行"            'git merge main'
expect allow "在功能分支上 rebase 到 main，放行"               'git rebase main'
expect allow "推送之後接著提 MR，放行，不會說成推送 main"      'git push -u origin feat/x && gh pr create --base main --fill'
expect ask   "同一行先切回 main 再合併已蓋章分支，要使用者確認" 'git switch main && git merge --no-ff feat/x' "合併到 main 需要你本人確認"
git switch -q main
expect ask   "已蓋章的分支合併進 main，要使用者確認"           'git merge --no-ff feat/x' "合併到 main 需要你本人確認"
expect ask   "合併訊息裡的文字不影響判斷"                      'git merge --no-ff -m "merge main things" feat/x' "合併到 main 需要你本人確認"
expect deny  "看不出合併對象時擋下"                            'git merge --no-ff "$BRANCH"' "看不出要合併哪個分支"
expect ask   "推送 main 要使用者確認"                          'git push origin main' "推送 main 到遠端需要你本人確認"
expect ask   "人在 main 上、不帶參數的推送，說明是在推送 main"    'git push' "推送 main 到遠端需要你本人確認"
expect allow "人在 main 上，用標準寫法推送功能分支，放行"      'git push -u origin feat/x'
expect ask   "人在 main 上，-c 的值有引號包住的 &，提交認不得"    'git -c "user.name=A & B" commit -m x' "$ns"
expect ask   "人在 main 上，-c 的值有引號包住的分號與空格，提交認不得" 'git -c "a.b=x;y z" commit -m x' "$ns"
expect ask   "在代管平台上合併要使用者確認"                    'gh pr merge 12 --squash' "在代管平台上合併 MR 需要你本人確認"

# --- 蓋章後又有新提交：章失效
git switch -q feat/x
echo d > d.txt; commit "蓋章後的新提交"
expect deny  "蓋章後有新提交，不能提 MR"                       'gh pr create --fill' "尚未完成自審"
git switch -q main
expect deny  "蓋章後有新提交，不能合併"                        'git merge --no-ff feat/x' "尚未完成自審"

# --- 真的合併時：合併提交可以落在 main
git switch -q feat/x && bash "$gate" evidence >/dev/null 2>&1 && bash "$gate" mark >/dev/null 2>&1
git switch -q main
expect ask   "重新取得證據並蓋章之後，又可以合併"              'git merge --no-ff feat/x' "合併到 main 需要你本人確認"
git merge -q --no-ff --no-commit feat/x 2>/dev/null
expect allow "合併進行中，完成合併的提交放行"                  'git commit -m "merge feat/x"'

printf 'MR 關卡自我測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
