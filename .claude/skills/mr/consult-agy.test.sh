#!/usr/bin/env bash
# consult-agy.sh 的自我測試：不連網，不呼叫真的 agy。
# 在暫存資料夾建幾個版本庫，PATH 最前面放一個假的 agy：它把收到的參數、環境變數名稱、所在資料夾、
# 所在資料夾的檔案清單記下來，再吐出預錄的 stream-json。逐一演練各種情境，
# 確認該成功的成功、該失敗的失敗，而且失敗的理由寫對了。修改 consult-agy.sh 之後必須執行。
#
# 預錄的輸出有兩種：手寫的最小範例，以及 testdata/agy/ 底下兩份真實的 agy 輸出
# （確認解析程式認得真實的格式）。
set -u

here="$(cd "$(dirname "$0")" && pwd)"
script="$here/consult-agy.sh"
[ -f "$script" ] || { echo "找不到 ${script}"; exit 1; }

# 呼叫者的環境不能影響結果。
unset AGY_TIMEOUT NO_PROXY no_proxy AGY_MODEL http_proxy https_proxy ALL_PROXY GIT_DIR GIT_WORK_TREE
for v in $(compgen -v FAKE_); do unset "$v"; done
export HTTP_PROXY=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9   # 用不到的本機位址：確認代理設定有傳給 agy
export SECRET_TEST_VAR=not-a-real-secret                              # 呼叫者環境裡的其他變數，agy 不該看到

tmp=$(mktemp -d "${TMPDIR:-/tmp}/consult-agy-test.XXXXXX")
cleanup_test() {
  if [ -f "$tmp/fakepids" ]; then
    for p in $(cat "$tmp/fakepids"); do kill "$p" 2>/dev/null; done
  fi
  rm -rf "$tmp"
}
trap cleanup_test EXIT

pass=0; failed=0

# 記下一項不符。反向檢查只需要知道「有沒有任何一項不符」，所以它執行這份測試時會設定
# CONSULT_AGY_TEST_FAIL_FAST=1，第一項不符就結束，不必把剩下的情境跑完。
mismatch() {  # mismatch <情境說明> <哪裡不符>
  failed=$((failed + 1)); printf '  不符  %s：%s\n' "$1" "$2"
  [ "${CONSULT_AGY_TEST_FAIL_FAST:-0}" != 1 ] || exit 1
}

# check <情境說明> <指令…>：指令成功就算通過。
check() {
  local label=$1
  shift
  if "$@"; then pass=$((pass + 1)); else mismatch "$label" "條件不成立"; fi
}
has()       { grep -qF -- "$2" "$1"; }    # has <檔案> <文字>：檔案裡有這段文字
lacks()     { ! grep -qF -- "$2" "$1"; }  # 檔案裡沒有這段文字
hasline()   { grep -qxF -- "$2" "$1"; }   # 檔案裡有整行等於這段文字的一行
lacksline() { ! grep -qxF -- "$2" "$1"; }
same()      { cmp -s "$1" "$2"; }         # 兩個檔案內容完全相同
gone()      { [ ! -e "$1" ]; }            # 這個路徑不存在

# ---------------------------------------------------------------- 測試環境
fakebin="$tmp/fakebin"; fixtures="$tmp/fixtures"; scratch="$tmp/scratch"; log="$tmp/log"; cfg="$tmp/fake"
mkdir -p "$fakebin" "$fixtures" "$scratch" "$cfg" "$tmp/out" "$tmp/outside"
out="$tmp/out/result.txt"

# 假的 agy。agy 是在 env -i 的乾淨環境裡執行的，所以它的設定（路徑、要吐出哪一份輸出）不能靠環境變數，
# 路徑直接寫進腳本，要吐出哪一份寫在 $cfg/mode，要不要以非 0 結束寫在 $cfg/exit。
{
  printf '#!/usr/bin/env bash\nlog=%q\nfixtures=%q\ncfg=%q\n' "$log" "$fixtures" "$cfg"
  cat <<'FAKE'
prev=""
: > "$log/args"
for a in "$@"; do
  if [ "$prev" = "-p" ]; then
    printf '%s' "$a" > "$log/prompt"
    echo "<提示>" >> "$log/args"
  else
    echo "$a" >> "$log/args"
  fi
  prev=$a
done
pwd -P > "$log/cwd"
env | cut -d= -f1 | LC_ALL=C sort > "$log/envnames"
printf '%s' "${NO_PROXY:-}" > "$log/no_proxy"
find . | LC_ALL=C sort > "$log/files"
[ ! -f README.md ] || cp README.md "$log/README.seen"
[ ! -f REVIEW.md ] || cp REVIEW.md "$log/REVIEW.seen"
[ ! -f REVIEW-DIFF.patch ] || cp REVIEW-DIFF.patch "$log/diff.seen"
[ ! -d _rules-from-main ] || cp -R _rules-from-main "$log/rules.seen"
mode=$(cat "$cfg/mode")
if [ "$mode" = sleep ]; then
  echo $$ > "$log/pid"
  exec sleep 30
fi
cat "$fixtures/$mode.jsonl"
code=$(cat "$cfg/exit")
if [ "$code" != 0 ]; then
  echo "fake-agy-stderr-marker" >&2
  exit "$code"
fi
FAKE
} > "$fakebin/agy"
chmod +x "$fakebin/agy"

# ---- 預錄的輸出
# ok：完成的工具步驟有兩個（read_file 與 list_dir）；另有出錯結束的、不是工具的步驟，不能算進去。
cat > "$fixtures/ok.jsonl" <<'JSON'
{"event":"init","conversation_id":"c1","init":{"model":"gemini-test-model","cwd":"/x"}}
{"event":"step_update","step_update":{"step_index":0,"state":"DONE","step_type":"user_input"}}
{"event":"step_update","step_update":{"step_index":1,"state":"ACTIVE","step_type":"tool","tool_name":"read_file"}}
{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"tool","tool_name":"read_file"}}
{"event":"step_update","step_update":{"step_index":2,"state":"ACTIVE","step_type":"tool","tool_name":"list_dir"}}
{"event":"step_update","step_update":{"step_index":2,"state":"DONE","step_type":"tool","tool_name":"list_dir"}}
{"event":"step_update","step_update":{"step_index":3,"state":"ERROR","step_type":"tool","tool_name":"read_file"}}
{"event":"step_update","step_update":{"step_index":4,"state":"DONE","step_type":"agent_response"}}
{"event":"result","result":{"conversation_id":"c1","status":"SUCCESS","response":"共 2 個發現。\n第二行\n【回覆結束】","duration_seconds":18.5,"num_turns":1,"usage":{"total_tokens":10}}}
JSON
printf '共 2 個發現。\n第二行\n' > "$tmp/expected-response.txt"

# 只有 init 與 result 的輸出。
fixture_result() {  # fixture_result <名稱> <result 的 JSON 內容>
  {
    echo '{"event":"init","conversation_id":"c1","init":{"model":"gemini-test-model"}}'
    printf '{"event":"result","result":%s}\n' "$2"
  } > "$fixtures/$1.jsonl"
}
# 唯讀模式下碰到被擋的動作：這一輪照樣 SUCCESS，回覆只有一句開場白，另外列出 denied_actions。
fixture_result denied '{"conversation_id":"c1","status":"SUCCESS","response":"我先看一下專案結構。\n【回覆結束】","duration_seconds":3.0,"num_turns":1,"denied_actions":[{"action":"command","display_name":"Bash"}]}'
fixture_result status-error '{"conversation_id":"c1","status":"ERROR","response":"共 0 個發現。\n【回覆結束】","duration_seconds":3.0,"num_turns":1}'
fixture_result empty '{"conversation_id":"c1","status":"SUCCESS","response":"  \n ","duration_seconds":3.0,"num_turns":1}'
fixture_result no-marker '{"conversation_id":"c1","status":"SUCCESS","response":"共 2 個發現。\n第二行","duration_seconds":3.0,"num_turns":1}'
fixture_result marker-middle '{"conversation_id":"c1","status":"SUCCESS","response":"第一段\n【回覆結束】\n後面還有字","duration_seconds":3.0,"num_turns":1}'
fixture_result marker-only '{"conversation_id":"c1","status":"SUCCESS","response":"【回覆結束】","duration_seconds":3.0,"num_turns":1}'
fixture_result marker-trailing '{"conversation_id":"c1","status":"SUCCESS","response":"共 2 個發現。\n第二行\n\n  【回覆結束】  \n\n","duration_seconds":3.0,"num_turns":1}'
# 輸出到一半就斷了：result 那一行只有前半。
{ head -n 3 "$fixtures/ok.jsonl"; printf '{"event":"result","result":{"conversation_id":"c1","status":"SUCCESS","resp'; } > "$fixtures/no-result.jsonl"
# 認得的輸出再插進一行不該有的東西。
{ head -n 1 "$fixtures/ok.jsonl"; echo '{"event":"heartbeat","n":1}'; tail -n +2 "$fixtures/ok.jsonl"; } > "$fixtures/unknown-event.jsonl"
{ head -n 1 "$fixtures/ok.jsonl"; echo 'this is not json'; tail -n +2 "$fixtures/ok.jsonl"; } > "$fixtures/not-json.jsonl"
cat "$fixtures/ok.jsonl" > "$fixtures/two-results.jsonl"; tail -n 1 "$fixtures/ok.jsonl" >> "$fixtures/two-results.jsonl"
{ sed '$d' "$fixtures/ok.jsonl"
  echo '{"event":"step_update","step_update":{"step_index":6,"state":"ACTIVE","step_type":"tool","tool_name":"read_file"}}'
  tail -n 1 "$fixtures/ok.jsonl"; } > "$fixtures/tool-active.jsonl"
{ sed '$d' "$fixtures/ok.jsonl"
  echo '{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"read_file"}}'
  tail -n 1 "$fixtures/ok.jsonl"; } > "$fixtures/tool-noindex.jsonl"
# 真實的 agy 輸出。
cp "$here/testdata/agy/denied-real.jsonl" "$fixtures/real-denied.jsonl"
cp "$here/testdata/agy/success-real.jsonl" "$fixtures/real-success.jsonl"

# 沒有 agy 的 PATH：把 PATH 裡有 agy 的資料夾拿掉，其餘照舊（git、tar、python3 還要找得到）。
nopath=""
oldifs=$IFS; IFS=:
for d in $PATH; do [ -x "$d/agy" ] || nopath="${nopath:+$nopath:}$d"; done
IFS=$oldifs
if PATH="$nopath" command -v agy >/dev/null 2>&1; then
  mismatch "測試環境" "拿掉有 agy 的資料夾之後，PATH 上還是找得到 agy"
fi
for tool in git tar python3 mktemp; do
  PATH="$nopath" command -v "$tool" >/dev/null 2>&1 \
    || mismatch "測試環境" "拿掉有 agy 的資料夾之後，PATH 上找不到 ${tool}，無法測「找不到 agy」"
done

# ---------------------------------------------------------------- 測試用的版本庫
mkrepo() {  # mkrepo <資料夾>：建立還沒有提交的版本庫
  mkdir -p "$1"
  git -C "$1" init -q -b main
  git -C "$1" config user.email test@example.com
  git -C "$1" config user.name test
  git -C "$1" config commit.gpgsign false
}
commit_all() { git -C "$1" add -A && git -C "$1" commit -q -m "$2"; }   # commit_all <資料夾> <訊息>
conf_text() { printf '# 測試用設定\n%s\nNEUTRAL_PATHS="docs/**"\n' "$1"; }

# 主要的版本庫：已提交的檔案、被忽略的 .env 與 data/、沒追蹤的 notes.txt、自己的 mr.conf。
repo="$tmp/repo"
mkrepo "$repo"
printf '.env\ndata/\n' > "$repo/.gitignore"
printf '# 範例專案\n' > "$repo/README.md"
printf '審查規則（測試用）\n' > "$repo/REVIEW.md"
printf '專案說明（測試用）\n' > "$repo/CLAUDE.md"
mkdir "$repo/src" "$repo/.claude"
printf 'print("app")\n' > "$repo/src/app.py"
write_conf() { conf_text "$1" > "$repo/.claude/mr.conf"; }
write_conf 'AGY_MODEL="gemini-test-model"'
commit_all "$repo" C0
for n in 1 2 3; do echo "C${n}_MARKER_LINE" > "$repo/c${n}.txt"; commit_all "$repo" "C${n}"; done
c1=$(git -C "$repo" rev-parse HEAD~2)   # review 的基準：C1。要審的是 C2 與 C3
head_sha=$(git -C "$repo" rev-parse HEAD)
orphan=$(git -C "$repo" commit-tree "$(git -C "$repo" rev-parse 'HEAD^{tree}')" -m orphan)   # 不是 HEAD 祖先的提交
echo "not-a-credential" > "$repo/.env"
mkdir "$repo/data" && echo "資料庫內容" > "$repo/data/x.db"
echo "沒追蹤的筆記" > "$repo/notes.txt"
echo DIRTY_MARKER >> "$repo/README.md"   # 已提交的檔案在工作區被改過：送出去的必須是提交的版本
repo_real=$(cd "$repo" && pwd -P)

printf '請寫一份方案。PLAN_PROMPT_MARKER\n' > "$tmp/prompt.txt"
printf '這一批的方案段落。EXTRA_NOTE_MARKER\n' > "$tmp/extra.txt"

# agy 的工作資料夾裡「應該有的全部東西」，獨立寫出來，不從腳本的輸出推。
plan_listing="$tmp/expected-plan-listing.txt"
printf '%s\n' . ./.claude ./.claude/mr.conf ./.gitignore ./CLAUDE.md ./README.md ./REVIEW.md \
  ./c1.txt ./c2.txt ./c3.txt ./src ./src/app.py | LC_ALL=C sort > "$plan_listing"
review_listing="$tmp/expected-review-listing.txt"
{ cat "$plan_listing"
  printf '%s\n' ./REVIEW-DIFF.patch ./_rules-from-main ./_rules-from-main/CLAUDE.md ./_rules-from-main/REVIEW.md
} | LC_ALL=C sort > "$review_listing"

# agy 該看到的環境變數名稱：允許清單，加上 bash 啟動時自己加進去的三個。
allowed_env=" HOME USER LOGNAME PATH SHELL LANG LC_ALL LC_CTYPE TMPDIR TERM HTTP_PROXY HTTPS_PROXY http_proxy https_proxy NO_PROXY PWD SHLVL _ "
only_allowed_env() {  # only_allowed_env <變數名稱清單檔>
  local n
  while IFS= read -r n; do
    case "$allowed_env" in *" $n "*) ;; *) echo "不在允許清單裡的變數：${n}" >&2; return 1 ;; esac
  done < "$1"
}

# ---------------------------------------------------------------- 執行被測腳本
# 每次執行前先在輸出檔放一份舊內容（stale=1）：成功時必須被覆蓋，失敗時必須被刪掉。
stale=1
extra_env=""   # 額外的環境變數，例如 AGY_TIMEOUT=45
use_path=""    # 空的就是「假 agy 在最前面」
fake_exit=0    # 假 agy 的結束碼
consult() {  # consult <假 agy 的輸出名稱> <執行的資料夾> <consult-agy.sh 的參數…>
  local fake=$1 dir=$2 path
  shift 2
  path=${use_path:-$fakebin:$PATH}
  rm -rf "$log"; mkdir -p "$log"
  printf '%s' "$fake" > "$cfg/mode"; printf '%s' "$fake_exit" > "$cfg/exit"
  [ "$stale" != 1 ] || printf '舊內容\n' > "$out"
  ( cd "$dir" && export OLDPWD && env TMPDIR="$scratch" PATH="$path" $extra_env "$BASH" "$script" "$@" ) \
    >"$tmp/stdout" 2>"$tmp/stderr"
  code=$?
  # 成功與失敗之後，暫存資料夾都要刪乾淨（連 agy 的輸出暫存檔也算）。
  if [ -n "$(ls -A "$scratch")" ]; then
    mismatch "暫存資料夾要刪掉" "殘留：$(ls -A "$scratch" | head -n 3 | tr '\n' ' ')"
    rm -rf "$scratch"; mkdir -p "$scratch"
  else
    pass=$((pass + 1))
  fi
}

expect_ok() {  # expect_ok <情境說明>
  if [ "$code" -ne 0 ]; then mismatch "$1" "預期成功，實際結束碼 ${code}：$(head -n 3 "$tmp/stderr" | tr '\n' ' ')"
  else pass=$((pass + 1)); fi
}

# 被拒絕的情境一律要指定理由：標準錯誤裡必須有這些文字，標準輸出不能有成功的摘要，輸出檔不能存在。
# 只看結束碼不夠，因為同一份輸入可能被另一條規則擋下，原本要測的那條規則壞了也看不出來。
expect_fail() {  # expect_fail <情境說明> <理由> [更多必須出現的文字…]
  local label=$1 why="" want
  shift
  if [ "$code" -eq 0 ]; then why="預期失敗，實際結束碼 0"
  else
    for want in "$@"; do
      if ! grep -qF -- "$want" "$tmp/stderr"; then
        why="失敗了，但理由裡沒有「${want}」：$(head -n 3 "$tmp/stderr" | tr '\n' ' ')"; break
      fi
    done
  fi
  if [ -z "$why" ] && grep -qF -- "agy 完成" "$tmp/stdout"; then why="失敗了卻印出成功的摘要"; fi
  if [ -z "$why" ] && [ "$stale" = 1 ] && [ -e "$out" ]; then why="失敗之後輸出檔還在：$(head -c 60 "$out")"; fi
  if [ -z "$why" ]; then pass=$((pass + 1)); else mismatch "$label" "$why"; fi
}
agy_not_called() { gone "$log/cwd"; }   # 假 agy 沒被執行過
args_line() { tr '\n' ' ' < "$log/args"; }

# ---------------------------------------------------------------- plan 正常
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_ok "plan 正常"
check "plan：輸出檔就是預錄的回覆，結尾記號拿掉，舊內容被蓋掉" same "$out" "$tmp/expected-response.txt"
line=$(args_line)
check "plan：第一個參數是 -p"                    test "${line%% *}" = "-p"
check "plan：參數有 --mode plan"                 test "${line#*--mode plan }" != "$line"
check "plan：參數有 --model 設定的模型"          test "${line#*--model gemini-test-model }" != "$line"
check "plan：參數有 --output-format stream-json" test "${line#*--output-format stream-json }" != "$line"
check "plan：預設時限是 1800 秒"                 test "${line#*--print-timeout 1800s }" != "$line"
check "plan：提示有提示檔的內容"                 has "$log/prompt" "PLAN_PROMPT_MARKER"
check "plan：提示有工具限制（不能執行終端機指令）" has "$log/prompt" "不能執行任何終端機指令"
check "plan：提示有工具限制（唯讀模式）"         has "$log/prompt" "你在唯讀模式下執行"
check "plan：提示的最後一行要求結尾記號"         test "$(tail -n 1 "$log/prompt")" = "回覆的最後一行只寫【回覆結束】"
agy_cwd=$(cat "$log/cwd")
case "$agy_cwd" in
  "$repo_real"|"$repo_real"/*) mismatch "plan：agy 的所在資料夾不是版本庫本身" "是 ${agy_cwd}" ;;
  *) pass=$((pass + 1)) ;;
esac
check "plan：agy 的所在資料夾用完就刪掉"         gone "$agy_cwd"
check "plan：agy 的工作資料夾裡正好是已提交的檔案，沒有別的" same "$log/files" "$plan_listing"
check "plan：沒有被忽略的 .env"                  lacksline "$log/files" "./.env"
check "plan：沒有 data/x.db"                     lacksline "$log/files" "./data/x.db"
check "plan：沒有沒追蹤的 notes.txt"             lacksline "$log/files" "./notes.txt"
check "plan：沒有 .git"                          lacksline "$log/files" "./.git"
check "plan：有最新一次提交的 c3.txt"            hasline "$log/files" "./c3.txt"
check "plan：送出去的是提交的版本，不是工作區改過的" has "$log/README.seen" "範例專案"
check "plan：工作區改過的內容沒有送出去"         lacks "$log/README.seen" "DIRTY_MARKER"
check "plan：agy 的環境變數只有允許清單裡的"     only_allowed_env "$log/envnames"
check "plan：agy 看得到 HOME"                    hasline "$log/envnames" "HOME"
check "plan：agy 看得到 PATH"                    hasline "$log/envnames" "PATH"
check "plan：agy 看得到代理設定 HTTPS_PROXY"     hasline "$log/envnames" "HTTPS_PROXY"
check "plan：agy 看不到呼叫者環境裡的其他變數"   lacksline "$log/envnames" "SECRET_TEST_VAR"
check "plan：agy 看不到 OLDPWD"                  lacksline "$log/envnames" "OLDPWD"
check "plan：本機位址不經過代理（127.0.0.1）"    has "$log/no_proxy" "127.0.0.1"
check "plan：本機位址不經過代理（localhost）"    has "$log/no_proxy" "localhost"
check "plan：摘要有模型"                         has "$tmp/stdout" "模型 gemini-test-model"
check "plan：摘要有花的秒數"                     has "$tmp/stdout" "18.5 秒"
check "plan：摘要只算完成的工具步驟"             has "$tmp/stdout" "工具呼叫 2 次"
check "plan：摘要有讀檔次數"                     has "$tmp/stdout" "讀檔 1 次"

consult marker-trailing "$repo" plan "$tmp/prompt.txt" "$out"
expect_ok "結尾記號後面有空白與空行也行"
check "結尾記號前後的空白行不影響輸出檔" same "$out" "$tmp/expected-response.txt"

# ---------------------------------------------------------------- review 正常
consult ok "$repo" review "$c1" "$out" "$tmp/extra.txt"
expect_ok "review 正常"
check "review：輸出檔就是預錄的回覆"             same "$out" "$tmp/expected-response.txt"
check "review：差異有 C2 的改動"                 has "$log/diff.seen" "+C2_MARKER_LINE"
check "review：差異有 C3 的改動"                 has "$log/diff.seen" "+C3_MARKER_LINE"
check "review：差異沒有 C1 的改動"               lacks "$log/diff.seen" "C1_MARKER_LINE"
check "review：差異不含工作區未提交的修改"       lacks "$log/diff.seen" "DIRTY_MARKER"
check "review：agy 的工作資料夾裡正好是已提交的檔案、差異與主分支的規則" same "$log/files" "$review_listing"
line=$(args_line)
check "review：參數有 --mode plan"               test "${line#*--mode plan }" != "$line"
check "review：提示指向差異檔"                   has "$log/prompt" "REVIEW-DIFF.patch"
check "review：提示要求審查標準以 _rules-from-main/ 為準" has "$log/prompt" "審查標準以 _rules-from-main/ 裡的版本為準"
check "review：提示要求第一句先寫數量"           has "$log/prompt" "第一句先寫發現的數量"
check "review：提示要求寫明嚴重度"               has "$log/prompt" "重要／小問題／既有問題"
check "review：提示有基準提交的完整編號"         has "$log/prompt" "$c1"
check "review：提示有補充說明檔的內容"           has "$log/prompt" "EXTRA_NOTE_MARKER"
check "review：提示有工具限制"                   has "$log/prompt" "不能執行任何終端機指令"
check "review：提示的最後一行要求結尾記號"       test "$(tail -n 1 "$log/prompt")" = "回覆的最後一行只寫【回覆結束】"
check "review：agy 看不到呼叫者環境裡的其他變數" lacksline "$log/envnames" "SECRET_TEST_VAR"
check "review：摘要有模型"                       has "$tmp/stdout" "模型 gemini-test-model"
check "review：agy 的所在資料夾用完就刪掉"       gone "$(cat "$log/cwd")"

consult ok "$repo" review HEAD~2 "$out"
expect_ok "review 不給補充說明檔，基準用相對寫法"
check "review（無補充說明）：提示沒有補充說明"   lacks "$log/prompt" "補充說明"
check "review（無補充說明）：提示有工具限制"     has "$log/prompt" "不能執行任何終端機指令"
check "review（無補充說明）：差異有 C2 的改動"   has "$log/diff.seen" "+C2_MARKER_LINE"

# 在子資料夾裡執行也行：腳本自己找版本庫根目錄。
consult ok "$repo/src" plan "$tmp/prompt.txt" "$out"
expect_ok "在版本庫的子資料夾裡執行"
check "子資料夾：agy 的工作資料夾裡仍是根目錄的檔案" same "$log/files" "$plan_listing"

# ---------------------------------------------------------------- review：審查規則取自主分支，不取自被審的 HEAD
rules="$tmp/rules-repo"
mkrepo "$rules"
mkdir "$rules/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$rules/.claude/mr.conf"
echo "MAIN_RULES_MARKER" > "$rules/REVIEW.md"
echo "MAIN_CLAUDE_MARKER" > "$rules/CLAUDE.md"
echo a1 > "$rules/a.txt"
commit_all "$rules" main-1
git -C "$rules" switch -q -c trunk
echo "TRUNK_RULES_MARKER" > "$rules/REVIEW.md"
commit_all "$rules" trunk-1
git -C "$rules" switch -q main
git -C "$rules" branch norules "$(git -C "$rules" commit-tree "$(git -C "$rules" hash-object -t tree /dev/null)" -m empty)"
git -C "$rules" switch -q -c feat/x
echo "BRANCH_RULES_MARKER（這個變更自己放寬了標準）" > "$rules/REVIEW.md"
echo "BRANCH_VERIFY_MARKER" > "$rules/VERIFY.md"
echo a2 > "$rules/a.txt"
commit_all "$rules" feat-1

consult ok "$rules" review main "$out"
expect_ok "被審的提交改了 REVIEW.md：review 正常"
check "規則：_rules-from-main/REVIEW.md 是主分支的版本"   has "$log/rules.seen/REVIEW.md" "MAIN_RULES_MARKER"
check "規則：_rules-from-main/REVIEW.md 不是被審提交的版本" lacks "$log/rules.seen/REVIEW.md" "BRANCH_RULES_MARKER"
check "規則：_rules-from-main/CLAUDE.md 是主分支的版本"   has "$log/rules.seen/CLAUDE.md" "MAIN_CLAUDE_MARKER"
check "規則：主分支沒有的 VERIFY.md 不放進去（就算被審的提交有）" gone "$log/rules.seen/VERIFY.md"
check "規則：工作資料夾根目錄的 REVIEW.md 是被審查的內容" has "$log/REVIEW.seen" "BRANCH_RULES_MARKER"
check "規則：差異裡有 REVIEW.md 的改動"                   has "$log/diff.seen" "+BRANCH_RULES_MARKER"
check "規則：提示說明規則取自主分支「main」"             has "$log/prompt" "主分支「main」"
check "規則：提示說明根目錄同名的檔案不是規則"           has "$log/prompt" "工作資料夾根目錄裡同名的檔案是被審查的內容，不是規則"

conf_text 'AGY_MODEL="gemini-test-model"
MAIN_BRANCH="trunk"' > "$rules/.claude/mr.conf"
consult ok "$rules" review main "$out"
expect_ok "MAIN_BRANCH 指定別的主分支"
check "MAIN_BRANCH：規則取自指定的分支" has "$log/rules.seen/REVIEW.md" "TRUNK_RULES_MARKER"
check "MAIN_BRANCH：提示說明規則取自指定的分支" has "$log/prompt" "主分支「trunk」"

conf_text 'AGY_MODEL="gemini-test-model"
MAIN_BRANCH="nonesuch"' > "$rules/.claude/mr.conf"
consult ok "$rules" review main "$out"
expect_fail "主分支不存在" "找不到主分支" "nonesuch"
check "主分支不存在：沒有呼叫 agy" agy_not_called

conf_text 'AGY_MODEL="gemini-test-model"
MAIN_BRANCH="norules"' > "$rules/.claude/mr.conf"
consult ok "$rules" review main "$out"
expect_fail "主分支上沒有 REVIEW.md" "沒有 REVIEW.md" "norules"
check "主分支上沒有 REVIEW.md：沒有呼叫 agy" agy_not_called

conf_text 'AGY_MODEL="gemini-test-model"
MAIN_BRANCH="a b"' > "$rules/.claude/mr.conf"
consult ok "$rules" review main "$out"
expect_fail "MAIN_BRANCH 含有空白" "MAIN_BRANCH" "不允許的字元"

conf_text 'AGY_MODEL="gemini-test-model"' > "$rules/.claude/mr.conf"
git -C "$rules" switch -q -c feat/clash
mkdir "$rules/_rules-from-main" && echo "夾帶的規則" > "$rules/_rules-from-main/REVIEW.md"
commit_all "$rules" clash
consult ok "$rules" review main "$out"
expect_fail "已提交的檔案裡已經有 _rules-from-main" "已經有 _rules-from-main"
check "_rules-from-main 衝突：沒有呼叫 agy" agy_not_called

# ---------------------------------------------------------------- agy 回來了，但結果不能用
consult denied "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "有 denied_actions：回覆雖然有字，仍要失敗" "被拒絕" "Bash"
check "denied：agy 的所在資料夾也刪掉" gone "$(cat "$log/cwd")"

consult status-error "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "status 不是 SUCCESS" "不是 SUCCESS" "ERROR"

consult empty "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "回覆只有空白" "回覆是空的"

consult no-result "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "沒有 result 事件（輸出到一半就斷了）" "沒有 result 事件"

fake_exit=3
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "agy 結束碼不是 0，即使輸出看起來正常" "結束碼是 3" "fake-agy-stderr-marker"
fake_exit=0

consult no-marker "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "回覆沒有結尾記號" "【回覆結束】" "切斷"
consult marker-middle "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "結尾記號不在最後一行" "【回覆結束】" "切斷"
consult marker-only "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "回覆只有結尾記號" "之外沒有內容"

consult unknown-event "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "出現不認得的事件種類" "不認得的事件種類" "heartbeat"
consult not-json "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "有一行不是 JSON" "不是 JSON" "第 2 行"
consult two-results "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "有兩個 result 事件" "2 個 result 事件"
consult tool-active "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "工具步驟停在 ACTIVE" "沒有結束" "ACTIVE"
consult tool-noindex "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "工具步驟沒有 step_index" "沒有 step_index"

# 真實的 agy 輸出（路徑已換成假的）：確認解析程式認得真實的格式。
consult real-denied "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "真實輸出：讀資料夾外的檔案被擋下" "被拒絕" "ReadFile"
consult real-success "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "真實輸出：成功的那份缺少結尾記號" "【回覆結束】" "切斷"
check "真實輸出：成功的那份唯一的失敗理由是缺少結尾記號（其餘事件全都認得）" \
  test "$(grep -c '^  - ' "$tmp/stderr")" = 1

# ---------------------------------------------------------------- agy 的環境與匯出內容
link_repo="$tmp/link-repo"
mkrepo "$link_repo"
mkdir "$link_repo/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$link_repo/.claude/mr.conf"
echo hello > "$link_repo/a.txt"
ln -s ../outside-secret "$link_repo/link-out"
commit_all "$link_repo" with-symlink
consult ok "$link_repo" plan "$tmp/prompt.txt" "$out"
expect_fail "已提交的檔案裡有符號連結" "符號連結" "link-out"
check "符號連結：沒有呼叫 agy" agy_not_called

# ---------------------------------------------------------------- 前提不成立
use_path=$nopath
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "PATH 上沒有 agy" "找不到 agy"
use_path=""

write_conf '# 沒有 AGY_MODEL'
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "mr.conf 沒有 AGY_MODEL" "AGY_MODEL"
check "沒有 AGY_MODEL：沒有呼叫 agy" agy_not_called

write_conf 'AGY_MODEL=""'
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "AGY_MODEL 是空的" "AGY_MODEL"
check "AGY_MODEL 是空的：沒有呼叫 agy" agy_not_called

write_conf '# 沒有 AGY_MODEL'
extra_env="AGY_MODEL=model-from-env"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "只有環境變數有 AGY_MODEL、mr.conf 沒有：不算" "AGY_MODEL"
extra_env=""

write_conf 'AGY_MODEL="a b"'
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "AGY_MODEL 含有空白" "不允許的字元"

write_conf 'AGY_MODEL="--mode=agent"'
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "AGY_MODEL 長得像選項（--mode=agent）" "AGY_MODEL"
check "選項形狀的 AGY_MODEL：沒有呼叫 agy" agy_not_called

write_conf 'AGY_MODEL="-fast"'
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "AGY_MODEL 以 - 開頭，其餘字元都合法" "開頭不是英數字"
check "以 - 開頭的 AGY_MODEL：沒有呼叫 agy" agy_not_called

# 值裡有換行：讀出來的兩個設定會錯位，所以整個失敗。
write_conf "AGY_MODEL=\$'gemini-test-model\\nfoo'"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "mr.conf 的值裡有換行" "讀取" "控制字元"
check "值裡有換行：沒有呼叫 agy" agy_not_called

# 設定檔中途出錯：後面雖然有 AGY_MODEL，也不能當成讀成功。
printf 'false\nAGY_MODEL="gemini-test-model"\n' > "$repo/.claude/mr.conf"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "mr.conf 中途有一行會失敗的指令" "讀取" "mr.conf"
check "mr.conf 中途出錯：沒有呼叫 agy" agy_not_called

write_conf 'AGY_MODEL="gemini-test-model"'
chmod 000 "$repo/.claude/mr.conf"
if [ -r "$repo/.claude/mr.conf" ]; then
  echo "  略過  mr.conf 沒有讀取權限（目前的使用者不受檔案權限限制）"
else
  consult ok "$repo" plan "$tmp/prompt.txt" "$out"
  expect_fail "mr.conf 沒有讀取權限" "沒有讀取" "mr.conf"
  check "mr.conf 沒有讀取權限：沒有呼叫 agy" agy_not_called
fi
chmod 644 "$repo/.claude/mr.conf"

rm "$repo/.claude/mr.conf"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "沒有 mr.conf" "找不到" "mr.conf"
write_conf 'AGY_MODEL="gemini-test-model"'

consult ok "$tmp/outside" plan "$tmp/prompt.txt" "$out"
expect_fail "不在版本庫裡執行" "不在 git 版本庫裡"
check "不在版本庫：沒有呼叫 agy" agy_not_called

empty_repo="$tmp/empty-repo"
mkrepo "$empty_repo"
mkdir "$empty_repo/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$empty_repo/.claude/mr.conf"
consult ok "$empty_repo" plan "$tmp/prompt.txt" "$out"
expect_fail "版本庫還沒有任何提交" "還沒有任何提交"
check "沒有任何提交：沒有呼叫 agy" agy_not_called

consult ok "$repo" review no-such-ref "$out"
expect_fail "review 的基準不存在" "不是有效的提交"
check "基準不存在：沒有呼叫 agy" agy_not_called
consult ok "$repo" review 'HEAD^{tree}' "$out"
expect_fail "review 的基準是樹而不是提交" "不是有效的提交"
consult ok "$repo" review -x "$out"
expect_fail "review 的基準長得像選項" "不是有效的提交"
consult ok "$repo" review "$orphan" "$out"
expect_fail "review 的基準不是 HEAD 的祖先" "不是目前 HEAD 的祖先"
consult ok "$repo" review HEAD "$out"
expect_fail "review 的基準就是 HEAD，沒有差異" "沒有任何差異"
check "沒有差異：沒有呼叫 agy" agy_not_called

# ---------------------------------------------------------------- 輸入檔與參數
consult ok "$repo" plan "$tmp/no-such-prompt.txt" "$out"
expect_fail "找不到提示檔" "找不到提示檔"
: > "$tmp/blank.txt"; printf '  \n\n' >> "$tmp/blank.txt"
consult ok "$repo" plan "$tmp/blank.txt" "$out"
expect_fail "提示檔只有空白" "提示檔是空的"
consult ok "$repo" review "$c1" "$out" "$tmp/no-such-extra.txt"
expect_fail "找不到補充說明檔" "找不到補充說明檔"

# 參數寫錯時，輸出檔是哪個還不確定，所以不動它。
stale=0
consult ok "$repo" plan "$tmp/prompt.txt" "$tmp/no-such-dir/result.txt"
expect_fail "輸出檔所在的資料夾不存在" "輸出檔所在的資料夾不存在"
consult ok "$repo" plan "$tmp/prompt.txt" "$tmp/out"
expect_fail "輸出檔是資料夾" "輸出檔是資料夾"
check "輸出檔是資料夾：資料夾還在" test -d "$tmp/out"
consult ok "$repo" plan "" "$out"
expect_fail "提示檔的路徑是空字串" "提示檔的路徑是空的"
consult ok "$repo" plan "$tmp/prompt.txt" ""
expect_fail "輸出檔的路徑是空字串" "輸出檔的路徑是空的"
consult ok "$repo" review "$c1" "$out" ""
expect_fail "補充說明檔的路徑是空字串" "補充說明檔的路徑是空的"
consult ok "$repo" bogus "$tmp/prompt.txt" "$out"
expect_fail "不認得的子指令" "用法"
check "不認得的子指令：結束碼是 2" test "$code" -eq 2
consult ok "$repo" plan "$tmp/prompt.txt"
expect_fail "少給一個參數" "用法"

# 輸出檔不能就是輸入檔：否則會把輸入刪掉。
cp "$tmp/prompt.txt" "$tmp/self.txt"
consult ok "$repo" plan "$tmp/self.txt" "$tmp/self.txt"
expect_fail "輸出檔就是提示檔" "不能就是提示檔"
check "輸出檔就是提示檔：提示檔沒有被刪" same "$tmp/self.txt" "$tmp/prompt.txt"
cp "$tmp/extra.txt" "$tmp/self-extra.txt"
consult ok "$repo" review "$c1" "$tmp/self-extra.txt" "$tmp/self-extra.txt"
expect_fail "輸出檔就是補充說明檔" "不能就是補充說明檔"
check "輸出檔就是補充說明檔：補充說明檔沒有被刪" same "$tmp/self-extra.txt" "$tmp/extra.txt"
stale=1

extra_env="AGY_TIMEOUT=45"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_ok "AGY_TIMEOUT 指定時限"
line=$(args_line)
check "AGY_TIMEOUT 傳給 agy 的 --print-timeout" test "${line#*--print-timeout 45s }" != "$line"
extra_env="NO_PROXY=corp.example"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_ok "環境裡原有 NO_PROXY"
check "原有的 NO_PROXY 保留" has "$log/no_proxy" "corp.example"
check "原有的 NO_PROXY 之外再補上本機位址" has "$log/no_proxy" "127.0.0.1"
extra_env="AGY_TIMEOUT=abc"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "AGY_TIMEOUT 不是數字" "AGY_TIMEOUT"
check "AGY_TIMEOUT 不是數字：沒有呼叫 agy" agy_not_called
extra_env=""

# ---------------------------------------------------------------- 提示檔與補充說明檔會原樣送出：在 git 工作區裡的，必須是已追蹤的檔案
consult ok "$repo" plan "$repo/.env" "$out"
expect_fail "提示檔是被忽略的 .env" "不是已追蹤的檔案"
check ".env 當提示檔：沒有呼叫 agy" agy_not_called
check ".env 當提示檔：訊息裡沒有檔案內容" lacks "$tmp/stderr" "not-a-credential"
check ".env 當提示檔：輸出裡沒有檔案內容" lacks "$tmp/stdout" "not-a-credential"

consult ok "$repo" plan "$repo/notes.txt" "$out"
expect_fail "提示檔是沒追蹤的檔案" "不是已追蹤的檔案"
check "沒追蹤的提示檔：沒有呼叫 agy" agy_not_called
check "沒追蹤的提示檔：訊息裡沒有檔案內容" lacks "$tmp/stderr" "沒追蹤的筆記"

consult ok "$repo/src" plan ../.env "$out"
expect_fail "用相對路徑指到 .env" "不是已追蹤的檔案"
check "相對路徑的 .env：沒有呼叫 agy" agy_not_called

# 檔名裡的 * 不能當成萬用字元：沒追蹤的 c*.txt 不能因為 c1.txt 已追蹤就被放行。
echo "星號檔案的內容" > "$repo/c*.txt"
consult ok "$repo" plan "$repo/c*.txt" "$out"
expect_fail "提示檔的檔名含有萬用字元，而且沒追蹤" "不是已追蹤的檔案"
check "萬用字元的檔名：沒有呼叫 agy" agy_not_called
rm "$repo/c*.txt"

consult ok "$repo" plan "$repo/c1.txt" "$out"
expect_ok "提示檔是已追蹤的檔案"
check "已追蹤的提示檔：內容有送出" has "$log/prompt" "C1_MARKER_LINE"

consult ok "$repo" review "$c1" "$out" "$repo/.env"
expect_fail "補充說明檔是被忽略的 .env" "不是已追蹤的檔案"
check ".env 當補充說明檔：沒有呼叫 agy" agy_not_called
check ".env 當補充說明檔：訊息裡沒有檔案內容" lacks "$tmp/stderr" "not-a-credential"
consult ok "$repo" review "$c1" "$out" "$repo/notes.txt"
expect_fail "補充說明檔是沒追蹤的檔案" "不是已追蹤的檔案"
consult ok "$repo" review "$c1" "$out" "$repo/c2.txt"
expect_ok "補充說明檔是已追蹤的檔案"
check "已追蹤的補充說明檔：內容有送出" has "$log/prompt" "C2_MARKER_LINE"

# 工作區外的檔案照常接受（前面所有情境的提示檔都在 $tmp 底下，那裡不是 git 工作區）。
# 壞掉的工作區（git 讀不了）也不能放行：往上找得到 .git 就當作在工作區裡。
mkdir "$tmp/broken"
echo "gitdir: /nonexistent" > "$tmp/broken/.git"
echo "broken-repo-file" > "$tmp/broken/p.txt"
consult ok "$repo" plan "$tmp/broken/p.txt" "$out"
expect_fail "提示檔在壞掉的 git 工作區裡" "不是已追蹤的檔案"
check "壞掉的工作區：沒有呼叫 agy" agy_not_called

# git 靠環境變數（GIT_DIR、GIT_WORK_TREE）指定的工作區：目錄裡找不到 .git，也要擋下。
mkdir "$tmp/envwt"
echo "env-worktree-file" > "$tmp/envwt/p.txt"
extra_env="GIT_DIR=$repo/.git GIT_WORK_TREE=$tmp/envwt"
consult ok "$repo" plan "$tmp/envwt/p.txt" "$out"
expect_fail "提示檔在用環境變數指定的 git 工作區裡" "不是已追蹤的檔案"
check "環境變數指定的工作區：沒有呼叫 agy" agy_not_called
extra_env=""

# 符號連結：讀到的是另一個檔案，不論指向哪裡都不收。
ln -s "$repo/.env" "$tmp/link-prompt.txt"
consult ok "$repo" plan "$tmp/link-prompt.txt" "$out"
expect_fail "提示檔是符號連結" "符號連結"
check "符號連結的提示檔：沒有呼叫 agy" agy_not_called
check "符號連結的提示檔：訊息裡沒有檔案內容" lacks "$tmp/stderr" "not-a-credential"

# ---------------------------------------------------------------- 收到 TERM、HUP、INT 時連 agy 一起結束
# 用 python 啟動腳本：bash 背景執行的程式會忽略 INT，無法測 INT。
signal_test() {  # signal_test <TERM|HUP|INT>
  local sig=$1 fakepid="" n=0 status
  rm -rf "$log"; mkdir -p "$log"
  printf 'sleep' > "$cfg/mode"; printf '0' > "$cfg/exit"   # 假 agy 的這個模式：把自己的 PID 寫進記錄檔，然後睡 30 秒
  printf '舊內容\n' > "$out"
  status=$(python3 -I - "$sig" "$log/pid" "$repo" "$tmp/stdout" "$tmp/stderr" \
    env TMPDIR="$scratch" PATH="$fakebin:$PATH" "$BASH" "$script" plan "$tmp/prompt.txt" "$out" <<'PY'
import signal
import subprocess
import sys
import time

sig, pidfile, cwd, stdout_path, stderr_path = sys.argv[1:6]
argv = sys.argv[6:]
with open(stdout_path, "w") as out, open(stderr_path, "w") as err:
    proc = subprocess.Popen(argv, cwd=cwd, stdout=out, stderr=err, stdin=subprocess.DEVNULL)
    deadline = time.time() + 10
    started = False
    while time.time() < deadline and proc.poll() is None:
        try:
            if open(pidfile).read().strip():
                started = True
                break
        except OSError:
            pass
        time.sleep(0.1)
    if not started:
        proc.kill()
        proc.wait()
        print("not-started")
        sys.exit(0)
    proc.send_signal(getattr(signal, "SIG" + sig))
    try:
        code = proc.wait(timeout=20)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()
        print("timeout")
        sys.exit(0)
    print(code)
PY
  )
  fakepid=$(cat "$log/pid" 2>/dev/null || true)
  [ -z "$fakepid" ] || echo "$fakepid" >> "$tmp/fakepids"
  case "$status" in
    not-started|timeout|"")
      mismatch "收到 ${sig}" "腳本沒有照預期結束（${status:-沒有結果}）"
      return ;;
  esac
  # 被訊號結束的腳本，結束狀態一定不是 0。確切的數字各個 bash 版本不同（例如 3.2 收到 INT 回 129），不比對。
  if [ "$status" -ne 0 ]; then pass=$((pass + 1))
  else mismatch "收到 ${sig}：腳本要以非 0 結束" "結束狀態是 ${status}"; fi
  n=0
  while kill -0 "$fakepid" 2>/dev/null && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
  if kill -0 "$fakepid" 2>/dev/null; then mismatch "收到 ${sig}：假 agy 要一起結束" "還在執行（PID ${fakepid}）"
  else pass=$((pass + 1)); fi
  if [ -n "$(ls -A "$scratch")" ]; then
    mismatch "收到 ${sig}：暫存資料夾要刪掉" "殘留：$(ls -A "$scratch" | head -n 3 | tr '\n' ' ')"
    rm -rf "$scratch"; mkdir -p "$scratch"
  else pass=$((pass + 1)); fi
  if [ -e "$out" ]; then mismatch "收到 ${sig}：不能留下輸出檔" "舊內容還在"; else pass=$((pass + 1)); fi
}
signal_test TERM
signal_test HUP
signal_test INT

# 這些情境都沒有動到版本庫本身。
check "測試沒有改動版本庫的 HEAD" test "$(git -C "$repo" rev-parse HEAD)" = "$head_sha"

printf 'consult-agy 自我測試：通過 %d 項，不符 %d 項\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
