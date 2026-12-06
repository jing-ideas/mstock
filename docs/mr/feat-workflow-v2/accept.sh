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
fake_bin="$work/fake-bin"
mkdir -p "$fake_bin"
cat > "$fake_bin/agy" <<'FAKE'
#!/usr/bin/env bash
{
  echo "args: $*"
  echo "cwd: $PWD"
  find . -mindepth 1 -not -path './.git' -not -path './.git/*' | sed 's|^\./||' | LC_ALL=C sort | sed 's/^/file: /'
} > "$FAKE_AGY_LOG"
echo '{"event":"init","init":{"model":"fake"}}'
case "${FAKE_AGY:-ok}" in
  ok)
    echo '{"event":"step_update","step_update":{"step_type":"tool","state":"DONE","tool_name":"read_file"}}'
    echo '{"event":"result","result":{"status":"SUCCESS","response":"示範方案：先做 A，再做 B。","duration_seconds":3}}'
    ;;
  denied)
    echo '{"event":"result","result":{"status":"SUCCESS","response":"我先看一下檔案。","duration_seconds":2,"denied_actions":[{"action":"command","display_name":"Bash"}]}}'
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
commit_all "$demo" "示範專案"
# 不該被 Gemini 看到的東西：被忽略的金鑰檔與資料、還沒提交的檔案
printf 'ALPACA_KEY=fake-not-real\n' > "$demo/.env"
mkdir -p "$demo/data"
printf 'symbol,shares\nDEMA,10\n' > "$demo/data/holdings.csv"
printf '還沒提交的筆記\n' > "$demo/notes.txt"
printf '請為「新增一頁」寫一份方案。\n' > "$work/prompt.md"

{
  echo "## 一、請 Gemini 出方案時，它看得到什麼"
  echo "示範版本庫裡有：已提交的 README.md、src/app.py；被忽略的 .env（假的金鑰）、data/holdings.csv（假的持倉）；還沒提交的 notes.txt。"
  echo "用一個假的 agy 代替 Gemini，記下它被放在哪裡、看得到哪些檔案。"
  echo
  echo "\$ consult-agy.sh plan prompt.md plan.md"
  rc=0
  said=$(cd "$demo" && PATH="$fake_bin:$PATH" FAKE_AGY=ok FAKE_AGY_LOG="$work/seen.txt" \
         bash "$consult" plan "$work/prompt.md" "$work/plan.md" 2>&1) || rc=$?
  printf '%s\n結束碼：%s\n\n' "$said" "$rc" | tidy
  must_be "出方案的結束碼" "$rc" 0
  seen=$(cat "$work/seen.txt")
  seen_dir=$(sed -n 's/^cwd: //p' "$work/seen.txt")
  files=$(sed -n 's/^file: //p' "$work/seen.txt")
  case "$seen_dir" in "$demo"|"$demo"/*) echo "意外：Gemini 被放在版本庫裡：${seen_dir}" >&2; exit 1 ;; esac
  must_contain "Gemini 收到的參數" "$seen" "--mode plan"
  must_contain "Gemini 看得到的檔案" "$files" "src/app.py"
  must_not_contain "Gemini 看得到的檔案" "$files" ".env"
  must_not_contain "Gemini 看得到的檔案" "$files" "holdings.csv"
  must_not_contain "Gemini 看得到的檔案" "$files" "notes.txt"
  [ ! -e "$seen_dir" ] || { echo "意外：用完之後暫存資料夾還在：${seen_dir}" >&2; exit 1; }
  echo "Gemini 被放在版本庫以外的暫存資料夾（用完已刪除），那裡的檔案："
  printf '%s\n' "$files" | sed 's/^/  /'
  echo "以唯讀模式執行：$(printf '%s\n' "$seen" | grep -o -- '--mode plan')"
  echo
  echo "寫進 plan.md 的回覆："
  sed 's/^/  /' "$work/plan.md"
  must_be "寫進輸出檔的回覆" "$(cat "$work/plan.md")" "示範方案：先做 A，再做 B。"
  echo
  echo "## 二、Gemini 的動作被擋下時"
  echo "假的 agy 回報：這一輪結束了，但它想執行終端機指令而被擋下，回覆只有一句開場白。"
  echo
  echo "\$ consult-agy.sh plan prompt.md plan2.md"
  rc=0
  said=$(cd "$demo" && PATH="$fake_bin:$PATH" FAKE_AGY=denied FAKE_AGY_LOG="$work/seen2.txt" \
         bash "$consult" plan "$work/prompt.md" "$work/plan2.md" 2>&1) || rc=$?
  printf '%s\n結束碼：%s\n' "$said" "$rc" | tidy
  must_contain "動作被擋下時的訊息" "$said" "被拒絕"
  [ "$rc" -ne 0 ] || { echo "意外：動作被擋下時結束碼是 0" >&2; exit 1; }
  [ ! -s "$work/plan2.md" ] || { echo "意外：失敗時仍寫出了 plan2.md，可能被誤當成 Gemini 的回答" >&2; exit 1; }
  echo "輸出檔 plan2.md：沒有寫出（失敗時不留下可能被誤當成回答的檔案）"
} > "$out/consult-agy.txt"
