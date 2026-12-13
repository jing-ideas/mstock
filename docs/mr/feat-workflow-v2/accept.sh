#!/usr/bin/env bash
# 這個 MR 的驗收腳本：產生 MR 說明「成果驗收」一節引用的證據。
# 由 .claude/hooks/mr-gate.sh evidence 執行，第一個參數是輸出目錄。
#
# 這支腳本由主對話撰寫，不是實作各批的子代理，所以它的檢查與實作者自己的測試互相獨立。
# 每做完一批就加一段。全部在暫存資料夾裡演練，不連網路、不呼叫真的 agy。
set -euo pipefail

out=${1:?用法：accept.sh <輸出目錄>}
mkdir -p "$out"
root=$(git rev-parse --show-toplevel)
# 取實體路徑：consult-agy.sh 的專用提示資料夾是用實體路徑比對的，輸出裡的暫存路徑也才換得乾淨。
work=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/accept.XXXXXX")" && pwd -P)
dash_pids=""   # 用 wtp 那一段同時開的兩個看板（各自的程序群組）；不論哪一步失敗，都要關掉
stop_dashboards() {
  local p
  for p in $dash_pids; do SERVE_PID=$p; serve_stop; done
  dash_pids=""
}
cleanup() {
  [ -z "$dash_pids" ] || stop_dashboards
  if [ -n "${wtp_repo:-}" ] && [ -d "$wtp_repo" ]; then
    git -C "$wtp_repo" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p' | while IFS= read -r w; do
      [ "$w" = "$(cd "$wtp_repo" && pwd -P)" ] || git -C "$wtp_repo" worktree remove --force "$w" 2>/dev/null || true
    done
  fi
  rm -rf "$work"
}
trap cleanup EXIT

# 輸出裡的暫存路徑每次都不同，換成固定的字，同一個提交每次產生同樣的證據。
tidy() { sed "s|${work}|<暫存資料夾>|g"; }

# 檢查失敗時，把實際的內容一起印出來，才知道哪裡不對。
must_be()          { [ "$2" = "$3" ] || { echo "意外：${1}應該是「${3}」，實際是「${2}」" >&2; exit 1; }; }
must_contain()     { case "$2" in *"$3"*) ;; *) echo "意外：${1}裡沒有「${3}」，實際是「${2}」" >&2; exit 1 ;; esac; }
must_not_contain() { case "$2" in *"$3"*) echo "意外：${1}裡不該有「${3}」，實際是「${2}」" >&2; exit 1 ;; esac; }

# 示範用的版本庫，固定作者與日期。
new_repo() {  # new_repo <資料夾>
  mkdir -p "$1"
  git -C "$1" init -q -b main
  git -C "$1" config user.email demo@example.com
  git -C "$1" config user.name demo
  git -C "$1" config commit.gpgsign false
}
commit_all() {  # commit_all <資料夾> <訊息>
  git -C "$1" add -A
  GIT_AUTHOR_DATE="2026-12-06T12:00:00" GIT_COMMITTER_DATE="2026-12-06T12:00:00" \
    git -C "$1" commit -q -m "$2"
}

# ---------------------------------------------------------------- 一、請 Gemini 出方案時，它看得到什麼
# 假的 agy：記下它被放在哪個資料夾、那裡有哪些檔案，再依 FAKE_AGY 回答。
consult="$root/.claude/skills/mr/consult-agy.sh"
end_mark="【回覆結束】"   # consult-agy.sh 要求回覆的最後一行是這個記號，缺了就當成回覆到一半被切斷
fake_bin="$work/fake-bin"
mkdir -p "$fake_bin"
# consult-agy.sh 用 env -i 執行 agy，環境變數傳不過去，所以假 agy 從固定位置的檔案讀「這次怎麼回答」與「記到哪裡」。
fake_ctl="$work/fake-ctl"
mkdir -p "$fake_ctl"
{
  echo '#!/usr/bin/env bash'
  printf 'FAKE_AGY=$(cat "%s/mode")\nFAKE_AGY_LOG=$(cat "%s/log")\n' "$fake_ctl" "$fake_ctl"
} > "$fake_bin/agy"
cat >> "$fake_bin/agy" <<'FAKE'
{
  echo "args: $*"
  echo "cwd: $(pwd -P)"
  # 不過濾任何東西：.git 若被帶進來，也要出現在清單上
  find . -mindepth 1 | sed 's|^\./||' | LC_ALL=C sort | sed 's/^/file: /'
  [ ! -f README.md ] || sed 's/^/readme: /' README.md
  [ ! -f REVIEW-DIFF.patch ] || sed 's/^/patch: /' REVIEW-DIFF.patch
  [ ! -f _rules-from-main/REVIEW.md ] || sed 's/^/rules: /' _rules-from-main/REVIEW.md
} > "$FAKE_AGY_LOG"
echo '{"event":"init","init":{"model":"gemini-4-neon-xhigh"}}'
case "${FAKE_AGY:-ok}" in
  ok)
    echo '{"event":"step_update","step_update":{"step_index":1,"step_type":"tool","state":"ACTIVE","tool_name":"read_file"}}'
    echo '{"event":"step_update","step_update":{"step_index":1,"step_type":"tool","state":"DONE","tool_name":"read_file"}}'
    echo '{"event":"result","result":{"status":"SUCCESS","response":"示範方案：先做 A，再做 B。\n【回覆結束】","duration_seconds":3}}'
    ;;
  denied)
    echo '{"event":"result","result":{"status":"SUCCESS","response":"我先看一下檔案。","duration_seconds":2,"denied_actions":[{"action":"command","display_name":"Bash"}]}}'
    ;;
  cut)
    echo '{"event":"result","result":{"status":"SUCCESS","response":"我先看一下專案結構。\n接著讀 README.md。","duration_seconds":2}}'
    ;;
  noresult)
    ;;
  badstatus)
    echo '{"event":"result","result":{"status":"FAILED","response":"示範方案。\n【回覆結束】","duration_seconds":2}}'
    ;;
  crash)
    exit 3
    ;;
  review-ok)
    echo '{"event":"step_update","step_update":{"step_index":1,"step_type":"tool","state":"DONE","tool_name":"read_file"}}'
    echo '{"event":"result","result":{"status":"SUCCESS","response":"共 1 個發現：重要 1。\nsrc/app.py:1 印出的字不對。\n【回覆結束】","duration_seconds":4}}'
    ;;
esac
FAKE
chmod +x "$fake_bin/agy"

demo="$work/demo-repo"
new_repo "$demo"
mkdir -p "$demo/.claude" "$demo/src"
printf '# 示範專案\n' > "$demo/README.md"
printf 'print("hello")\n' > "$demo/src/app.py"
printf 'AGY_MODEL="gemini-4-neon-xhigh"\n' > "$demo/.claude/mr.conf"
printf '.env\ndata/\n' > "$demo/.gitignore"
printf '# 審查規則（main 上的版本）\n' > "$demo/REVIEW.md"
commit_all "$demo" "示範專案"
demo_real=$(cd "$demo" && pwd -P)
# 不該被 Gemini 看到的東西：被忽略的金鑰檔與資料、還沒提交的檔案、已提交檔案上還沒提交的修改
printf 'API_KEY=fake-not-real\n' > "$demo/.env"
mkdir -p "$demo/data"
printf 'symbol,shares\nDEMA,10\n' > "$demo/data/holdings.csv"
printf '還沒提交的筆記\n' > "$demo/notes.txt"
printf '# 示範專案（工作區裡改過、還沒提交）\n' > "$demo/README.md"
# consult-agy.sh 的暫存資料夾指到這次演練自己的位置，專用提示資料夾就會建在 <暫存資料夾>/tmp/ 底下。
mkdir -p "$work/tmp"
pdir=$(cd "$demo" && TMPDIR="$work/tmp" bash "$consult" prompt-dir)
must_be "專用提示資料夾的位置" "$pdir" "$work/tmp/consult-agy-prompts"
printf '請為「新增一頁」寫一份方案。\n' > "$pdir/prompt.md"

run_consult() {  # run_consult <FAKE_AGY 模式> <記錄檔> <consult-agy.sh 的參數…>；結果在 said 與 rc
  local mode=$1 log=$2
  shift 2
  printf '%s' "$mode" > "$fake_ctl/mode"
  printf '%s' "$log" > "$fake_ctl/log"
  rc=0
  said=$(cd "$demo" && PATH="$fake_bin:$PATH" TMPDIR="$work/tmp" bash "$consult" "$@" 2>&1) || rc=$?
}

{
  echo "## 一、請 Gemini 出方案時，它看得到什麼"
  echo "示範版本庫裡有：已提交的 README.md、src/app.py；被忽略的 .env（假的金鑰）、data/holdings.csv（假的持倉）；"
  echo "還沒提交的 notes.txt；README.md 在工作區裡另有一份還沒提交的修改。"
  echo "用一個假的 agy 代替 Gemini，記下它被放在哪裡、看得到哪些檔案、讀到的 README.md 是哪個版本。"
  echo
  echo "提示檔只能放在專用的提示資料夾裡（只有自己能讀寫），先問出它的位置，把提示寫進去："
  echo "\$ consult-agy.sh prompt-dir"
  printf '%s\n' "$pdir" | tidy
  must_be "專用提示資料夾的權限" "$(LC_ALL=C ls -ld "$pdir" | cut -c1-10)" "drwx------"
  echo "權限：drwx------（只有自己）"
  echo
  echo "\$ consult-agy.sh plan <專用提示資料夾>/prompt.md plan.md"
  run_consult ok "$work/seen.txt" plan "$pdir/prompt.md" "$work/plan.md"
  printf '%s\n結束碼：%s\n\n' "$said" "$rc" | tidy
  must_be "出方案的結束碼" "$rc" 0
  seen=$(cat "$work/seen.txt")
  seen_dir=$(sed -n 's/^cwd: //p' "$work/seen.txt")
  files=$(sed -n 's/^file: //p' "$work/seen.txt")
  readme=$(sed -n 's/^readme: //p' "$work/seen.txt")
  case "$seen_dir" in "$demo_real"|"$demo_real"/*) echo "意外：Gemini 被放在版本庫裡：${seen_dir}" >&2; exit 1 ;; esac
  must_contain "Gemini 收到的參數" "$seen" "--mode plan"
  must_contain "Gemini 看得到的檔案" "$files" "src/app.py"
  for hidden in .env data holdings.csv notes.txt; do
    must_not_contain "Gemini 看得到的檔案" "$files" "$hidden"
  done
  if printf '%s\n' "$files" | grep -Eq '^\.git(/|$)'; then
    echo "意外：Gemini 看得到 .git：${files}" >&2; exit 1
  fi
  must_be "Gemini 讀到的 README.md" "$readme" "# 示範專案"
  [ ! -e "$seen_dir" ] || { echo "意外：用完之後暫存資料夾還在：${seen_dir}" >&2; exit 1; }
  echo "Gemini 被放在版本庫以外的暫存資料夾（用完已刪除），那裡的檔案（沒有 .git）："
  printf '%s\n' "$files" | sed 's/^/  /'
  echo "它讀到的 README.md 是提交時的內容：${readme}"
  echo "以唯讀模式執行：$(printf '%s\n' "$seen" | grep -o -- '--mode plan')"
  echo
  echo "寫進 plan.md 的回覆（結尾記號 ${end_mark} 已拿掉）："
  sed 's/^/  /' "$work/plan.md"
  must_be "寫進輸出檔的回覆" "$(cat "$work/plan.md")" "示範方案：先做 A，再做 B。"
  echo
  echo "## 二、結果不能用時"
  echo "每種情境都事先在輸出檔放一份上一次的舊內容，確認失敗後它不在了，不會被誤當成這次 Gemini 的回答。"
  echo "agy 的原始輸出留在輸出檔旁邊（只在本機、只有自己能讀），事後看得出它到底回了什麼。"
  echo
  for case_ in denied cut noresult badstatus crash; do
    case "$case_" in
      denied)    desc="這一輪結束了，但 Gemini 想執行終端機指令而被擋下，回覆只有一句開場白。"; expect_said="有動作被拒絕" ;;
      cut)       desc="沒有任何動作被擋下，但回覆寫了兩行就停了，沒有結尾記號（回覆到一半被切斷）。"; expect_said="最後一行不是「${end_mark}」" ;;
      noresult)  desc="agy 結束了，卻沒有交出任何結果。"; expect_said="沒有 result 事件" ;;
      badstatus) desc="agy 交出的結果狀態不是成功。"; expect_said="不是 SUCCESS" ;;
      crash)     desc="agy 自己出錯，以結束碼 3 結束。"; expect_said="結束碼是 3" ;;
    esac
    echo "情境：${desc}"
    printf '上一次留下的舊內容\n' > "$work/plan-${case_}.md"
    echo "\$ consult-agy.sh plan <專用提示資料夾>/prompt.md plan-${case_}.md"
    run_consult "$case_" "$work/seen-${case_}.txt" plan "$pdir/prompt.md" "$work/plan-${case_}.md"
    printf '%s\n結束碼：%s\n' "$said" "$rc" | tidy
    must_contain "結果不能用時的訊息（${case_}）" "$said" "$expect_said"
    [ "$rc" -ne 0 ] || { echo "意外：結果不能用時結束碼是 0（${case_}）" >&2; exit 1; }
    [ ! -e "$work/plan-${case_}.md" ] || { echo "意外：失敗後 plan-${case_}.md 還在，可能被誤當成 Gemini 的回答" >&2; exit 1; }
    raw="$work/plan-${case_}.md.agy-raw.jsonl"
    [ -f "$raw" ] || { echo "意外：失敗後沒有留下原始輸出 ${raw}" >&2; exit 1; }
    must_be "原始輸出檔的權限（${case_}）" "$(stat -f %Lp "$raw")" "600"
    echo "輸出檔 plan-${case_}.md：已不存在；原始輸出留在 plan-${case_}.md.agy-raw.jsonl（權限 600）"
    echo
  done
  echo "## 三、提示檔不在專用提示資料夾時"
  echo "提示檔的內容會原樣送出，所以只收專用提示資料夾裡、自己的一般檔案；其他位置一律擋下，不判斷那個位置「安不安全」。"
  mkdir -p "$work/fake-home/.config/gh"
  printf 'oauth_token: fake-not-real\n' > "$work/fake-home/.config/gh/hosts.yml"
  ln -s "$demo/.env" "$pdir/key.md"
  for case_ in env notes home link loose; do
    pfile="$pdir/prompt.md"
    case "$case_" in
      env)   desc="不小心把版本庫裡被忽略的 .env 當成提示檔。"; pfile="$demo/.env"; shown=".env"; reason="不是直接放在專用提示資料夾" ;;
      notes) desc="把版本庫裡還沒提交的 notes.txt 當成提示檔。"; pfile="$demo/notes.txt"; shown="notes.txt"; reason="不是直接放在專用提示資料夾" ;;
      home)  desc="把家目錄裡存著權杖的設定檔 ~/.config/gh/hosts.yml 當成提示檔。"
             pfile="$work/fake-home/.config/gh/hosts.yml"; shown="~/.config/gh/hosts.yml"; reason="不是直接放在專用提示資料夾" ;;
      link)  desc="專用提示資料夾裡放了一個指向 .env 的捷徑（符號連結）key.md。"
             pfile="$pdir/key.md"; shown="<專用提示資料夾>/key.md"; reason="是符號連結" ;;
      loose) desc="專用提示資料夾的權限被放寬成別人也能讀（755），提示檔本身沒問題。"
             shown="<專用提示資料夾>/prompt.md"; reason="權限不是 700"; chmod 755 "$pdir" ;;
    esac
    echo "情境：${desc}"
    echo "\$ consult-agy.sh plan ${shown} plan-${case_}.md"
    run_consult ok "$work/seen-${case_}.txt" plan "$pfile" "$work/plan-${case_}.md"
    printf '%s\n結束碼：%s\n' "$said" "$rc" | tidy | sed 's/。提示檔與補充說明檔要先寫進專用資料夾.*/。（後面是怎麼改的說明，略）/'
    [ "$rc" -ne 0 ] || { echo "意外：提示檔是 ${shown} 時結束碼是 0" >&2; exit 1; }
    must_contain "提示檔是 ${shown} 時的訊息" "$said" "不送出"
    must_contain "提示檔是 ${shown} 時的理由" "$said" "$reason"
    [ ! -e "$work/seen-${case_}.txt" ] || { echo "意外：提示檔是 ${shown} 時仍呼叫了 agy" >&2; exit 1; }
    must_not_contain "提示檔是 ${shown} 時的訊息" "$said" "fake-not-real"
    must_not_contain "提示檔是 ${shown} 時的訊息" "$said" "還沒提交的筆記"
    echo "agy 沒有被呼叫，訊息裡也沒有檔案的內容。"
    echo
  done
  rm "$pdir/key.md"
  echo "\$ consult-agy.sh prompt-dir   # 權限放寬了，重新執行一次就會收緊回 700"
  pdir_again=$(cd "$demo" && TMPDIR="$work/tmp" bash "$consult" prompt-dir)
  must_be "重新執行 prompt-dir 的結果" "$pdir_again" "$pdir"
  must_be "收緊之後的權限" "$(LC_ALL=C ls -ld "$pdir" | cut -c1-10)" "drwx------"
  echo "權限：drwx------"
  echo
  echo "## 四、請 Gemini 審查一段提交"
  echo "情境：功能分支上有兩個提交，第一個也把 REVIEW.md 改寬鬆了；第二個加了一張截圖，以及一個寫著「*.py 不顯示差異」的 .gitattributes；"
  echo "工作區裡另有還沒提交的修改與檔案。"
  echo "審查時 Gemini 要拿 main 上的規則來看，只看這兩個提交的差異，看不到還沒提交的東西。"
  git -C "$demo" stash -q --include-untracked
  git -C "$demo" switch -q -c feat/demo
  printf 'print("hello, world")\n' > "$demo/src/app.py"
  printf '# 審查規則（被這個提交改寬鬆了）\n' > "$demo/REVIEW.md"
  commit_all "$demo" "改了問候語，也改了規則"
  printf 'def add(a, b):\n    return a + b\n' > "$demo/src/util.py"
  # 一張截圖（二進位檔），以及一個想讓 Gemini 看不到程式差異的 .gitattributes
  mkdir -p "$demo/docs"
  printf '\211PNG\r\n\032\n\000\000\000\rIHDR-fake-image-bytes\000\001\002' > "$demo/docs/shot.png"
  printf '*.py -diff\n' > "$demo/.gitattributes"
  commit_all "$demo" "加了一個小工具、一張截圖，也加了 .gitattributes"
  git -C "$demo" stash pop -q
  echo "\$ consult-agy.sh review main review.md"
  run_consult review-ok "$work/seen-review.txt" review main "$work/review.md"
  printf '%s\n結束碼：%s\n' "$said" "$rc" | tidy
  must_be "審查的結束碼" "$rc" 0
  patch=$(sed -n 's/^patch: //p' "$work/seen-review.txt")
  rules=$(sed -n 's/^rules: //p' "$work/seen-review.txt")
  rfiles=$(sed -n 's/^file: //p' "$work/seen-review.txt")
  must_contain "Gemini 看到的差異" "$patch" '+print("hello, world")'
  must_contain "Gemini 看到的差異" "$patch" '+def add(a, b):'
  must_not_contain "Gemini 看到的差異" "$patch" "工作區裡改過"
  must_contain "Gemini 看到的差異" "$patch" "Binary files /dev/null and b/docs/shot.png differ"
  must_not_contain "Gemini 看到的差異" "$patch" "IHDR"
  must_be "Gemini 拿到的審查規則" "$rules" "# 審查規則（main 上的版本）"
  must_be "審查時 Gemini 看得到的檔案" "$(printf '%s' "$rfiles" | tr '\n' ' ')" \
    ".claude .claude/mr.conf .gitattributes .gitignore README.md REVIEW-DIFF.patch REVIEW.md _rules-from-main _rules-from-main/README.md _rules-from-main/REVIEW.md docs docs/shot.png src src/app.py src/util.py"
  echo "審查時 Gemini 看得到的檔案（沒有 .env、data、notes.txt、.git）："
  printf '%s\n' "$rfiles" | sed 's/^/  /'
  echo "Gemini 看到的差異（REVIEW-DIFF.patch）裡，與程式有關的行（兩個提交都在，沒有工作區裡還沒提交的修改）："
  printf '%s\n' "$patch" | grep -E '^[-+](print|def|    return)' | sed 's/^/  /'
  echo "截圖在差異裡只有一行，沒有圖檔的位元組；.gitattributes 沒能讓程式的差異消失："
  printf '%s\n' "$patch" | grep -E '^Binary files' | sed 's/^/  /'
  echo "它拿到的審查規則（_rules-from-main/REVIEW.md）：${rules}"
  echo
  echo "寫進 review.md 的回覆："
  sed 's/^/  /' "$work/review.md"
  must_be "寫進輸出檔的審查" "$(cat "$work/review.md")" "共 1 個發現：重要 1。
src/app.py:1 印出的字不對。"
} > "$out/consult-agy.txt"

# ---------------------------------------------------------------- 關卡在工作區裡檢查哪個分支（批次 2）
# 「修正前」用的是這個 MR 開工時 main 上的關卡，從版本庫裡取出來；「修正後」是目前的關卡。
before_commit=ed20acd   # 這個 MR 開工時 main 的提交
gate_after="$root/.claude/hooks/mr-gate.sh"
gate_before="$work/gate-before.sh"
git -C "$root" show "${before_commit}:.claude/hooks/mr-gate.sh" > "$gate_before"

gate_repo="$work/gate-repo"
gate_wt="$work/gate-wt"
new_repo "$gate_repo"
printf '示範\n' > "$gate_repo/README.md"
commit_all "$gate_repo" "第一個提交"
git -C "$gate_repo" worktree add -q -b feat/wt "$gate_wt" main
printf '工作區裡的修改\n' >> "$gate_wt/README.md"
git -C "$gate_wt" add README.md
git -C "$gate_repo" branch -q feat/reviewed main
stamps="$(git -C "$gate_repo" rev-parse --path-format=absolute --git-common-dir)/mr-gate"
mkdir -p "$stamps"
# feat/reviewed 已通過自審：寫入關卡蓋章時寫的同一個檔案（內容是該分支最新的提交）。
git -C "$gate_repo" rev-parse feat/reviewed > "$stamps/feat-reviewed"

# 問關卡「這條指令可以執行嗎」，回答 放行／擋下：理由／要你確認。
# 關卡在不屬於任何版本庫的資料夾裡執行，所以它只能從 cwd 或 CLAUDE_PROJECT_DIR 判斷。
ask_gate() {  # ask_gate <關卡> <對話啟動的資料夾> <指令所在的資料夾> <指令>
  local said code
  said=$(cd "$work" && jq -cn --arg c "$4" --arg d "$3" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
         | CLAUDE_PROJECT_DIR="$2" bash "$1" hook 2>&1) && code=0 || code=$?
  if [ "$code" -eq 2 ]; then printf '擋下：%s' "$(printf '%s' "$said" | tr '\n' ' ' | sed 's/^MR 關卡：//; s/ *$//')"
  elif [ "$code" -eq 0 ] && printf '%s' "$said" | grep -q '"permissionDecision":"ask"'; then printf '要你確認'
  elif [ "$code" -eq 0 ]; then printf '放行'
  else printf '錯誤（結束碼 %s）：%s' "$code" "$said"; fi
}
show() {  # show <指令> <修正前> <修正後>
  printf '  $ %s\n    修正前：%s\n    修正後：%s\n\n' "$1" "$2" "$3"
}

{
  echo "## 關卡在工作區裡檢查哪個分支"
  echo "示範版本庫有一個主資料夾和一個工作區（feat/wt 分支，還沒自審）。"
  echo "每個情境都把同一條指令分別交給修正前與修正後的關卡判斷。"
  echo
  echo "情境一：主資料夾留在 main（新流程的做法），對話在主資料夾啟動，指令在工作區裡提交。"
  echo "正確的做法是看工作區的分支 feat/wt，放行。"
  b=$(ask_gate "$gate_before" "$gate_repo" "$gate_wt" "git commit -m 修改")
  a=$(ask_gate "$gate_after" "$gate_repo" "$gate_wt" "git commit -m 修改")
  show "git commit -m 修改" "$b" "$a"
  must_contain "修正前，工作區裡的提交" "$b" "不要直接在 main 上提交"
  must_be "修正後，工作區裡的提交" "$a" "放行"

  echo "情境二：主資料夾切到已通過自審的 feat/reviewed，對話在主資料夾啟動，指令在工作區裡開 PR。"
  echo "feat/wt 還沒自審，正確的做法是擋下。"
  git -C "$gate_repo" switch -q feat/reviewed
  b=$(ask_gate "$gate_before" "$gate_repo" "$gate_wt" "gh pr create")
  a=$(ask_gate "$gate_after" "$gate_repo" "$gate_wt" "gh pr create")
  show "gh pr create" "$b" "$a"
  must_be "修正前，工作區裡開 PR" "$b" "放行"
  must_contain "修正後，工作區裡開 PR" "$a" "擋下"
  must_contain "修正後，工作區裡開 PR 的理由" "$a" "feat/wt"

  echo "情境三：feat/wt 也蓋了章（章放在所有工作區共用的位置），再開一次 PR。"
  git -C "$gate_wt" commit -q -m "工作區裡的修改"
  git -C "$gate_wt" rev-parse HEAD > "$stamps/feat-wt"
  a=$(ask_gate "$gate_after" "$gate_repo" "$gate_wt" "gh pr create")
  printf '  $ gh pr create\n    修正後：%s\n\n' "$a"
  must_be "蓋章後，工作區裡開 PR" "$a" "放行"

  echo "情境四：反過來，對話在工作區啟動，指令卻在主資料夾的 main 上提交。正確的做法是擋下。"
  git -C "$gate_repo" switch -q main
  b=$(ask_gate "$gate_before" "$gate_wt" "$gate_repo" "git commit -m 修改")
  a=$(ask_gate "$gate_after" "$gate_wt" "$gate_repo" "git commit -m 修改")
  show "git commit -m 修改" "$b" "$a"
  must_be "修正前，在主資料夾的 main 上提交" "$b" "放行"
  must_contain "修正後，在主資料夾的 main 上提交" "$a" "不要直接在 main 上提交"

  echo "情境五：對話在工作區啟動，指令自己先換到主資料夾（main）再提交。"
  echo "關卡不去猜換到哪裡，三種寫法都要你確認。"
  pat_main='<主資料夾>'
  for shown in "cd <主資料夾> && git commit -m 修改" "git -C <主資料夾> commit -m 修改" "GIT_DIR=<主資料夾>/.git git commit -m 修改"; do
    real=${shown//"$pat_main"/$gate_repo}
    b=$(ask_gate "$gate_before" "$gate_wt" "$gate_wt" "$real" | tidy)
    a=$(ask_gate "$gate_after" "$gate_wt" "$gate_wt" "$real" | tidy)
    show "$shown" "$b" "$a"
    must_be "修正後，${shown}" "$a" "要你確認"
  done

  echo "情境六：指令在另一個不相干的版本庫（停在 main）裡執行，那裡的 .claude/mr.conf 除了設定，還藏了一行會留下記號檔的指令。"
  echo "關卡不執行外部版本庫的設定檔，也不拿這個專案的分支頂替別的版本庫，一律要你確認。"
  echo "（修正前的關卡根本不看指令在哪裡執行；讀外部設定檔是這個 MR 的第一版造成、在第 1 輪審查後修掉的，所以這裡只列修正後。）"
  foreign="$work/foreign-repo"
  new_repo "$foreign"
  mkdir -p "$foreign/.claude"
  printf 'MAIN_BRANCH=not-main\n: > "%s/foreign-marker"\n' "$work" > "$foreign/.claude/mr.conf"
  printf '外部\n' > "$foreign/README.md"
  commit_all "$foreign" "外部版本庫"
  for shown in "git commit -m 修改" "git merge feat/x" "gh pr create --fill"; do
    a=$(ask_gate "$gate_after" "$gate_wt" "$foreign" "$shown" | tidy)
    if [ -e "$work/foreign-marker" ]; then a_marker="出現了"; else a_marker="沒有出現"; fi
    printf '  $ %s（在外部版本庫裡）\n    修正後：%s；記號檔%s\n\n' "$shown" "$a" "$a_marker"
    must_be "修正後，在外部版本庫裡 ${shown}" "$a" "要你確認"
    must_be "修正後，外部版本庫的記號檔" "$a_marker" "沒有出現"
  done

  echo "情境七：推送不再經過關卡（批次 7）。遠端 main 由 GitHub 的規則擋下直接推送與強制推送，本機不重複擋。"
  echo "指令在主資料夾的 main 上執行。推送後面接著提交時，提交照樣擋下：推送遮不住別的規則。"
  git -C "$gate_repo" switch -q main
  shown="git push --force origin main"
  b=$(ask_gate "$gate_before" "$gate_repo" "$gate_repo" "$shown")
  a=$(ask_gate "$gate_after" "$gate_repo" "$gate_repo" "$shown")
  show "$shown" "$b" "$a"
  must_be "修正前，${shown}" "$b" "要你確認"
  must_be "修正後，${shown}" "$a" "放行"
  shown="git push origin feat/wt && git commit -m 修改"
  a=$(ask_gate "$gate_after" "$gate_repo" "$gate_repo" "$shown")
  printf '  $ %s\n    修正後：%s\n\n' "$shown" "$a"
  must_contain "修正後，${shown}" "$a" "不要直接在 main 上提交"
} > "$out/gate-worktree.txt"

# ---------------------------------------------------------------- 用 wtp 建工作區（批次 3）
# 在目前提交的一份複本上演練，不對真正的版本庫執行 wtp。複本的主資料夾放一個假的 .env，
# 確認 wtp 建出的工作區不會帶著它。UV_OFFLINE=1：安裝套件只能用本機的快取，不連網路。
command -v wtp >/dev/null 2>&1 || { echo "找不到 wtp（brew install satococoa/tap/wtp），這一段不能略過" >&2; exit 1; }
wtp_repo="$work/wtp-demo/mstock"
mkdir -p "$work/wtp-demo"
git clone -q --no-hardlinks "$root" "$wtp_repo"
git -C "$wtp_repo" checkout -q --detach
git -C "$wtp_repo" branch -q -f main HEAD
git -C "$wtp_repo" checkout -q main
# 複本只留 main，不論從哪個分支或分離的 HEAD 執行，輸出都一樣。
git -C "$wtp_repo" for-each-ref --format='%(refname:short)' refs/heads | while IFS= read -r br; do
  [ "$br" = main ] || git -C "$wtp_repo" branch -q -D "$br"
done
printf 'API_KEY=fake-not-real\n' > "$wtp_repo/.env"
mkdir -p "$wtp_repo/data"
printf 'symbol,shares\nFAKE,1\n' > "$wtp_repo/data/holdings.csv"
wt_base="$work/wtp-demo/mstock-worktrees"
wtidy() { sed -e "s|${work}|<暫存資料夾>|g" -e 's/[[:space:]]*$//'; }

. "$root/.claude/skills/mr/serve.sh"
{
  echo "## 用 wtp 建工作區"
  echo "在目前提交的複本裡演練。複本的主資料夾在 main 上，有一個假的 .env（假的金鑰）與假的 data/holdings.csv（假的持倉）。"
  echo
  for b in feat/one feat/two; do
    echo "\$ wtp add -b ${b} main"
    said=$(cd "$wtp_repo" && UV_OFFLINE=1 wtp add -b "$b" main 2>&1) || { printf '%s\n' "$said" | wtidy >&2; echo "意外：wtp add 失敗" >&2; exit 1; }
    must_contain "wtp add 的輸出" "$said" "uv sync --frozen --quiet"
    wt="$wt_base/$b"
    [ -d "$wt" ] || { echo "意外：工作區不在預期的位置 ${wt}" >&2; exit 1; }
    [ -x "$wt/.venv/bin/python" ] || { echo "意外：${b} 沒有自己的 .venv" >&2; exit 1; }
    [ ! -e "$wt/.env" ] || { echo "意外：${b} 帶著 .env" >&2; exit 1; }
    [ ! -e "$wt/data" ] || { echo "意外：${b} 帶著 data/" >&2; exit 1; }
    must_be "${b} 的分支" "$(git -C "$wt" rev-parse --abbrev-ref HEAD)" "$b"
    # 版本庫以外的檔案只能有 wtp 建的 .venv，其他（金鑰、持倉、資料）一個都不能有。
    must_be "${b} 裡版本庫以外的檔案" "$(git -C "$wt" status --porcelain --ignored)" "!! .venv/"
    echo "  位置：$(printf '%s' "$wt" | wtidy)"
    echo "  分支：${b}；版本庫以外的檔案只有自己的 .venv/，沒有 .env、沒有 data/"
  done
  echo
  echo "開新工作區的那一行指令，照 CLAUDE.md 的原文執行：只把主資料夾換成複本、名稱換成各情境的、最後的 claude 換成印出所在位置。"
  echo "bash 與 zsh 各跑一次，不載入任何殼層設定檔。"
  command -v zsh >/dev/null 2>&1 || { echo "找不到 zsh，這一段不能略過" >&2; exit 1; }
  start_line=$(grep -o '`cd ~/git-project/mstock && d=$(command wtp cd [^`]*`' "$root/CLAUDE.md" | tr -d '`')
  must_contain "CLAUDE.md 裡開新工作區的指令" "$start_line" ' && claude'
  skill_line=$(grep -o 'cd <主資料夾> && d=$(command wtp cd .* && claude$' "$root/.claude/skills/mr/SKILL.md")
  must_be "SKILL.md 與 CLAUDE.md 的開工指令（主資料夾以外的部分）" "${skill_line#cd <主資料夾>}" "${start_line#cd ~/git-project/mstock}"
  echo "  $ ${start_line}"
  pat_home='cd ~/git-project/mstock'
  pat_name='<類型>/<名稱>'
  start_cmd() {  # start_cmd <主資料夾> <名稱>
    local line=$start_line
    line=${line/"$pat_home"/"cd '$1'"}
    line=${line/"$pat_name"/$2}
    printf '%s' "${line% && claude}"' && echo "啟動，位置：$(pwd -P)"'
  }
  try_start() {  # try_start <殼層> <主資料夾> <名稱> <加在指令前面的> <加在 PATH 前面的>
    local said
    if [ "$1" = zsh ]; then
      said=$(cd "$work" && PATH="$5$PATH" zsh -f -c "$4$(start_cmd "$2" "$3")" 2>&1) || true
    else
      said=$(cd "$work" && PATH="$5$PATH" BASH_ENV= bash --noprofile --norc -c "$4$(start_cmd "$2" "$3")" 2>&1) || true
    fi
    case "$said" in
      *"啟動，位置："*) printf '啟動，位置 %s' "$(printf '%s' "${said##*啟動，位置：}" | wtidy)" ;;
      *) printf '停下，沒有啟動' ;;
    esac
  }
  check_start() {  # check_start <情境> <預期> <主資料夾> <名稱> <加在指令前面的> <加在 PATH 前面的>
    local b z
    b=$(try_start bash "$3" "$4" "$5" "$6")
    z=$(try_start zsh "$3" "$4" "$5" "$6")
    must_be "${1}（bash）" "$b" "$2"
    must_be "${1}（zsh）" "$z" "$2"
    printf '  %s：%s（bash、zsh 都一樣）\n' "$1" "$b"
  }
  mkdir -p "$work/fake-wtp-bin"
  printf '#!/bin/sh\nexit 0\n' > "$work/fake-wtp-bin/wtp"
  chmod +x "$work/fake-wtp-bin/wtp"
  ln -s "$wtp_repo" "$work/wtp-demo/mstock-link"
  started="啟動，位置 $(cd "$wt_base/feat/one" && pwd -P | wtidy)"
  check_start "名稱正確（feat/one）" "$started" "$wtp_repo" feat/one "" ""
  check_start "名稱打錯（feat/onee）" "停下，沒有啟動" "$wtp_repo" feat/onee "" ""
  check_start "名稱留空（wtp 印出的是主資料夾本身）" "停下，沒有啟動" "$wtp_repo" "" "" ""
  check_start "主資料夾的大小寫打得不同（.../MSTOCK），名稱留空" "停下，沒有啟動" "$work/wtp-demo/MSTOCK" "" "" ""
  check_start "經由符號連結進入主資料夾，名稱留空" "停下，沒有啟動" "$work/wtp-demo/mstock-link" "" "" ""
  check_start "wtp 是殼層函式（裝了 wtp 的殼層設定之後），名稱正確" "$started" "$wtp_repo" feat/one 'wtp() { :; }; ' ""
  check_start "PATH 上的 wtp 什麼都不印、結束碼 0，名稱正確" "停下，沒有啟動" "$wtp_repo" feat/one "" "$work/fake-wtp-bin:"
  noisy_cd='cd() { builtin cd "$@" && echo 換資料夾時會印東西; }; '
  check_start "cd 會印東西（殼層設定把 cd 包了一層），名稱留空" "停下，沒有啟動" "$wtp_repo" "" "$noisy_cd" ""
  check_start "cd 會印東西（殼層設定把 cd 包了一層），名稱正確" "$started" "$wtp_repo" feat/one "$noisy_cd" ""
  echo
  echo "兩個工作區同時開看板，用的是平常的指令（沒有指定連接埠）："
  echo "\$ cd <工作區> && uv run stockwatch dashboard --demo --no-browser"
  prev=0
  for b in feat/one feat/two; do
    wt="$wt_base/$b"
    log="$work/dash-${b#feat/}.log"
    # 先在前景載入一次看板的程式，第一次匯入比較慢，不算在啟動時間裡。
    (cd "$wt" && UV_OFFLINE=1 uv run --quiet python -c "import stockwatch.dashboard.pages")
    # 和 serve.sh 一樣讓看板自成一個程序群組，關的時候連 Streamlit 一起收掉。
    (cd "$wt" && UV_OFFLINE=1 exec python3 -c "$SERVE_LAUNCHER" uv run --quiet stockwatch dashboard --demo --no-browser) >"$log" 2>&1 &
    SERVE_PID=$!
    dash_pids="$dash_pids $SERVE_PID"
    # 連接埠由 Streamlit 自己決定，從它印出的網址讀出來。
    port=""
    for _ in $(seq 1 600); do
      port=$(sed -nE 's|.*URL: http://127\.0\.0\.1:([0-9]+).*|\1|p' "$log" | head -n 1)
      [ -n "$port" ] && curl -sf -o /dev/null --noproxy '*' "http://127.0.0.1:${port}/_stcore/health" && break
      kill -0 "$SERVE_PID" 2>/dev/null || break
      sleep 0.2
    done
    [ -n "$port" ] || { wtidy <"$log" >&2; echo "意外：${b} 的看板沒有印出網址" >&2; exit 1; }
    serve_check_listener "$port" || { wtidy <"$log" >&2; echo "意外：${b} 的連接埠 ${port} 上不是它自己的看板" >&2; exit 1; }
    # 聆聽的程式跑的是這個工作區自己的看板程式，不是別的工作區或主資料夾的。
    listener=$(lsof -nP -iTCP:"$port" -sTCP:LISTEN -t | head -n 1)
    must_contain "${b} 的看板程序" "$(ps -ww -o command= -p "$listener")" "$(cd "$wt" && pwd -P)/src/stockwatch/dashboard/app.py"
    [ "$port" -ge 8501 ] || { echo "意外：${b} 的連接埠 ${port} 小於 8501" >&2; exit 1; }
    [ "$port" -gt "$prev" ] || { echo "意外：第二個看板的連接埠 ${port} 沒有比第一個（${prev}）大" >&2; exit 1; }
    if [ "$b" = feat/one ]; then
      echo "  feat/one：網址 http://127.0.0.1:<連接埠 A>/（從 8501 開始找到的空連接埠）"
    else
      echo "  feat/two：網址 http://127.0.0.1:<連接埠 B>/（A 被第一個看板占著，自動改用後面的；B 大於 A）"
    fi
    echo "    在這個連接埠聆聽的，是這個工作區自己的看板程式"
    uv run --quiet "$root/.claude/skills/mr/shot.py" "http://127.0.0.1:${port}/" "$out/worktree-${b#feat/}-home.png" \
      --streamlit --expect-text "觀察名單" --expect-text "示範資料（虛構，不是真實行情）" \
      --fail-on-text NaN --fail-on-text nan --fail-on-text None >/dev/null
    echo "    首頁有「觀察名單」與「示範資料」標示，截圖 worktree-${b#feat/}-home.png"
    prev=$port
    [ "$b" != feat/one ] || first_port=$port
  done
  echo "  指定一個已被占用的連接埠時，不會改用別的，直接結束："
  echo "  \$ cd <feat/two> && uv run stockwatch dashboard --demo --no-browser --port <連接埠 A>"
  (cd "$wt_base/feat/two" && UV_OFFLINE=1 exec python3 -c "$SERVE_LAUNCHER" uv run --quiet stockwatch dashboard --demo --no-browser --port "$first_port") >"$work/dash-busy.log" 2>&1 &
  busy=$!
  for _ in $(seq 1 300); do kill -0 "$busy" 2>/dev/null || break; sleep 0.2; done
  if kill -0 "$busy" 2>/dev/null; then
    kill -KILL -- "-$busy" 2>/dev/null || true; wait "$busy" 2>/dev/null || true
    echo "意外：指定已被占用的連接埠時，看板 60 秒內沒有結束" >&2; exit 1
  fi
  busy_rc=0; wait "$busy" || busy_rc=$?
  [ "$busy_rc" -ne 0 ] || { echo "意外：指定已被占用的連接埠時結束碼是 0" >&2; exit 1; }
  must_contain "指定已被占用的連接埠時的訊息" "$(cat "$work/dash-busy.log")" "Port ${first_port} is not available"
  echo "    結束碼不是 0，訊息是 Streamlit 的「Port <連接埠 A> is not available」"
  stop_dashboards
  for b in one two; do
    problems=$(grep -nE 'Traceback|Error|Exception|not available' "$work/dash-${b}.log" || true)
    must_be "feat/${b} 看板紀錄裡的錯誤" "$problems" ""
  done
  echo "  兩個看板都已關掉，紀錄裡沒有錯誤。"
  echo
  echo "做完的工作區連分支一起刪掉："
  for b in feat/one feat/two; do
    echo "\$ wtp remove --with-branch ${b}"
    (cd "$wtp_repo" && wtp remove --with-branch "$b" >/dev/null 2>&1) || { echo "意外：wtp remove 失敗（${b}）" >&2; exit 1; }
    [ ! -e "$wt_base/$b" ] || { echo "意外：${b} 的資料夾還在" >&2; exit 1; }
    git -C "$wtp_repo" show-ref -q --verify "refs/heads/$b" && { echo "意外：分支 ${b} 還在" >&2; exit 1; }
    echo "  資料夾與分支都已刪除"
  done
  left=$(git -C "$wtp_repo" branch --format='%(refname:short)' | tr '\n' ' ' | wtidy)
  must_be "刪完之後剩下的分支" "$left" "main"
  echo "剩下的分支：${left}"
} > "$out/worktrees.txt"

# ---------------------------------------------------------------- 一個指令跑完所有 e2e 案例（批次 3）
{
  echo "## 一個指令跑完所有 e2e 案例"
  echo "案例放在 tests/e2e/，蓋章時由 scripts/verify-full.sh 自動執行。"
  echo
  echo "\$ scripts/e2e.sh"
  said=$(cd "$root" && scripts/e2e.sh 2>&1) || { printf '%s\n' "$said" >&2; echo "意外：e2e 沒有通過" >&2; exit 1; }
  printf '%s\n' "$said" | sed -E 's/[0-9]+(\.[0-9]+)? ?秒/<秒數>/g; s/:[0-9]{4,5}\//:<連接埠>\//g' | sed 's/^/  /'
  last=$(printf '%s\n' "$said" | tail -n 1)
  printf '%s\n' "$last" | grep -qE '^e2e：[1-9][0-9]* 個案例全部通過$' || { echo "意外：e2e 的最後一行是「${last}」" >&2; exit 1; }
  echo
  echo "看板壞掉時 e2e 會失敗：在目前提交的另一份複本裡，把首頁的「觀察名單」標題改掉，再跑一次。"
  broken="$work/e2e-broken"
  git clone -q --no-hardlinks "$root" "$broken"
  git -C "$broken" checkout -q --detach "$(git -C "$root" rev-parse HEAD)"
  pages="$broken/src/stockwatch/dashboard/pages.py"
  must_be "要改掉的標題行數" "$(grep -c 'st.subheader("觀察名單")' "$pages")" "1"
  sed -i '' 's/st.subheader("觀察名單")/st.subheader("名單")/' "$pages"
  must_be "改掉之後的標題行數" "$(grep -c 'st.subheader("觀察名單")' "$pages")" "0"
  (cd "$broken" && UV_OFFLINE=1 uv sync --frozen --quiet)
  echo "\$ scripts/e2e.sh   # 在改壞的複本裡"
  if said=$(cd "$broken" && UV_OFFLINE=1 scripts/e2e.sh 2>&1); then
    printf '%s\n' "$said" >&2; echo "意外：看板改壞了，e2e 卻通過" >&2; exit 1
  fi
  last=$(printf '%s\n' "$said" | tail -n 1)
  printf '%s\n' "$last" | grep -qE '^e2e：[1-9][0-9]* 個案例中有 [1-9][0-9]* 個失敗$' || { printf '%s\n' "$said" >&2; echo "意外：e2e 的最後一行是「${last}」" >&2; exit 1; }
  must_contain "e2e 失敗時的輸出" "$said" "觀察名單"
  printf '%s\n' "$said" | grep -E '觀察名單|e2e：' | sed -E 's/[0-9]+(\.[0-9]+)? ?秒/<秒數>/g; s/:[0-9]{4,5}\//:<連接埠>\//g' | tidy | sed 's/^[[:space:]]*/  /'
  echo "  結束碼不是 0，失敗的原因指出畫面上少了「觀察名單」。"
  echo
  echo "蓋章時跑的完整檢查（.claude/mr.conf）："
  grep '^BASELINE_CMD=' "$root/.claude/mr.conf" | sed 's/^/  /'
  echo "它依序執行：scripts/verify.sh、下列審查機制的自我測試（明列，缺檔算失敗；版本庫裡有沒列進清單的 *.test.sh 也算失敗）、scripts/e2e.sh。每一步都在清空的環境裡執行，呼叫者設的環境變數傳不進去。"
  sed -n '/^SELF_TESTS=(/,/^)/p' "$root/scripts/verify-full.sh" | sed '1d;$d' | sed 's/^[[:space:]]*/  /'
  must_contain "蓋章用的檢查" "$(grep '^BASELINE_CMD=' "$root/.claude/mr.conf")" "scripts/verify-full.sh"
} > "$out/e2e.txt"
