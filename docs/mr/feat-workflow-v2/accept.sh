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
work=$(mktemp -d "${TMPDIR:-/tmp}/accept.XXXXXX")
cleanup() { rm -rf "$work"; }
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
echo '{"event":"init","init":{"model":"fake"}}'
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
    echo '{"event":"result","result":{"status":"SUCCESS","response":"我先看一下專案結構。","duration_seconds":2}}'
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
printf '請為「新增一頁」寫一份方案。\n' > "$work/prompt.md"

run_consult() {  # run_consult <FAKE_AGY 模式> <記錄檔> <consult-agy.sh 的參數…>；結果在 said 與 rc
  local mode=$1 log=$2
  shift 2
  printf '%s' "$mode" > "$fake_ctl/mode"
  printf '%s' "$log" > "$fake_ctl/log"
  rc=0
  said=$(cd "$demo" && PATH="$fake_bin:$PATH" bash "$consult" "$@" 2>&1) || rc=$?
}

{
  echo "## 一、請 Gemini 出方案時，它看得到什麼"
  echo "示範版本庫裡有：已提交的 README.md、src/app.py；被忽略的 .env（假的金鑰）、data/holdings.csv（假的持倉）；"
  echo "還沒提交的 notes.txt；README.md 在工作區裡另有一份還沒提交的修改。"
  echo "用一個假的 agy 代替 Gemini，記下它被放在哪裡、看得到哪些檔案、讀到的 README.md 是哪個版本。"
  echo
  echo "\$ consult-agy.sh plan prompt.md plan.md"
  run_consult ok "$work/seen.txt" plan "$work/prompt.md" "$work/plan.md"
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
  for case_ in denied cut; do
    case "$case_" in
      denied)
        echo "情境：這一輪結束了，但 Gemini 想執行終端機指令而被擋下，回覆只有一句開場白。"
        expect_said="被拒絕" ;;
      cut)
        echo "情境：沒有任何動作被擋下，但回覆只有一句開場白，沒有結尾記號（回覆到一半被切斷）。"
        expect_said="$end_mark" ;;
    esac
    printf '上一次留下的舊內容\n' > "$work/plan-${case_}.md"
    echo "輸出檔 plan-${case_}.md 事先放了一份上一次的舊內容。"
    echo "\$ consult-agy.sh plan prompt.md plan-${case_}.md"
    run_consult "$case_" "$work/seen-${case_}.txt" plan "$work/prompt.md" "$work/plan-${case_}.md"
    printf '%s\n結束碼：%s\n' "$said" "$rc" | tidy
    must_contain "結果不能用時的訊息（${case_}）" "$said" "$expect_said"
    [ "$rc" -ne 0 ] || { echo "意外：結果不能用時結束碼是 0（${case_}）" >&2; exit 1; }
    [ ! -e "$work/plan-${case_}.md" ] || { echo "意外：失敗後 plan-${case_}.md 還在，可能被誤當成 Gemini 的回答" >&2; exit 1; }
    echo "輸出檔 plan-${case_}.md：已不存在（舊內容先刪掉，失敗時也不寫出新的）"
    echo
  done
  echo "## 三、提示檔是版本庫裡沒提交的檔案時"
  echo "情境：不小心把示範版本庫裡被忽略的 .env 當成提示檔。它的內容會原樣送出，所以要擋下。"
  echo "\$ consult-agy.sh plan .env plan-env.md"
  run_consult ok "$work/seen-env.txt" plan "$demo/.env" "$work/plan-env.md"
  printf '%s\n結束碼：%s\n' "$said" "$rc" | tidy
  [ "$rc" -ne 0 ] || { echo "意外：提示檔是 .env 時結束碼是 0" >&2; exit 1; }
  [ ! -e "$work/seen-env.txt" ] || { echo "意外：提示檔是 .env 時仍呼叫了 agy" >&2; exit 1; }
  must_not_contain "提示檔是 .env 時的訊息" "$said" "fake-not-real"
  echo "agy 沒有被呼叫。"
  echo
  echo "## 四、請 Gemini 審查一段提交"
  echo "情境：在功能分支上提交了一個修改，同一個提交也把 REVIEW.md 改寬鬆。審查時 Gemini 要拿 main 上的規則來看，"
  echo "而且只看這段提交的差異。"
  git -C "$demo" stash -q --include-untracked
  git -C "$demo" switch -q -c feat/demo
  printf 'print("hello, world")\n' > "$demo/src/app.py"
  printf '# 審查規則（被這個提交改寬鬆了）\n' > "$demo/REVIEW.md"
  commit_all "$demo" "改了問候語，也改了規則"
  git -C "$demo" stash pop -q
  echo "\$ consult-agy.sh review main review.md"
  run_consult review-ok "$work/seen-review.txt" review main "$work/review.md"
  printf '%s\n結束碼：%s\n' "$said" "$rc" | tidy
  must_be "審查的結束碼" "$rc" 0
  patch=$(sed -n 's/^patch: //p' "$work/seen-review.txt")
  rules=$(sed -n 's/^rules: //p' "$work/seen-review.txt")
  must_contain "Gemini 看到的差異" "$patch" '+print("hello, world")'
  must_be "Gemini 拿到的審查規則" "$rules" "# 審查規則（main 上的版本）"
  echo "Gemini 看到的差異（REVIEW-DIFF.patch）裡，與程式有關的兩行："
  printf '%s\n' "$patch" | grep -E '^[-+]print' | sed 's/^/  /'
  echo "它拿到的審查規則（_rules-from-main/REVIEW.md）：${rules}"
  echo
  echo "寫進 review.md 的回覆："
  sed 's/^/  /' "$work/review.md"
  must_be "寫進輸出檔的審查" "$(cat "$work/review.md")" "共 1 個發現：重要 1。
src/app.py:1 印出的字不對。"
} > "$out/consult-agy.txt"
