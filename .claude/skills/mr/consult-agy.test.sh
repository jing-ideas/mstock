#!/usr/bin/env bash
# consult-agy.sh 的自我測試：不連網，不呼叫真的 agy。
# 在暫存資料夾建一個版本庫，PATH 最前面放一個假的 agy：它把收到的參數、所在資料夾、
# 所在資料夾的檔案清單記下來，再吐出預錄的 stream-json。逐一演練各種情境，
# 確認該成功的成功、該失敗的失敗，而且失敗的理由寫對了。修改 consult-agy.sh 之後必須執行。
set -u

script="$(cd "$(dirname "$0")" && pwd)/consult-agy.sh"
[ -f "$script" ] || { echo "找不到 ${script}"; exit 1; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/consult-agy-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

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
has()      { grep -qF -- "$2" "$1"; }                       # has <檔案> <文字>：檔案裡有這段文字
lacks()    { ! grep -qF -- "$2" "$1"; }                     # 檔案裡沒有這段文字
hasline()  { grep -qxF -- "$2" "$1"; }                      # 檔案裡有整行等於這段文字的一行
lacksline() { ! grep -qxF -- "$2" "$1"; }
same()     { cmp -s "$1" "$2"; }                            # 兩個檔案內容完全相同
gone()     { [ ! -e "$1" ]; }                               # 這個路徑不存在
nonempty() { [ -s "$1" ]; }

# ---------------------------------------------------------------- 測試環境
fakebin="$tmp/fakebin"; fixtures="$tmp/fixtures"; scratch="$tmp/scratch"; log="$tmp/log"
mkdir -p "$fakebin" "$fixtures" "$scratch" "$tmp/out" "$tmp/outside"
out="$tmp/out/result.txt"

# 假的 agy：記錄收到的東西，再吐出 $FAKE_AGY 指定的預錄輸出。
cat > "$fakebin/agy" <<'FAKE'
#!/usr/bin/env bash
log=${FAKE_AGY_LOG:?}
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
printf '%s' "${NO_PROXY:-}" > "$log/no_proxy"
find . | sort > "$log/files"
[ ! -f README.md ] || cp README.md "$log/README.seen"
[ ! -f REVIEW-DIFF.patch ] || cp REVIEW-DIFF.patch "$log/diff.seen"
cat "${FAKE_AGY_FIXTURES:?}/${FAKE_AGY:?}.jsonl"
if [ "${FAKE_AGY_EXIT:-0}" != 0 ]; then
  echo "fake-agy-stderr-marker" >&2
  exit "$FAKE_AGY_EXIT"
fi
FAKE
chmod +x "$fakebin/agy"

# 預錄的輸出。ok 裡完成的工具步驟有兩個（read_file 與 list_dir），另有只出現 ACTIVE 的、
# 出錯的、不是工具的步驟，都不能算進去。
cat > "$fixtures/ok.jsonl" <<'JSON'
{"event":"init","conversation_id":"c1","init":{"model":"gemini-test-model","cwd":"/x"}}
{"event":"step_update","step_update":{"step_index":0,"state":"DONE","step_type":"user_input"}}
{"event":"step_update","step_update":{"step_index":1,"state":"ACTIVE","step_type":"tool","tool_name":"read_file"}}
{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"tool","tool_name":"read_file"}}
{"event":"step_update","step_update":{"step_index":2,"state":"ACTIVE","step_type":"tool","tool_name":"list_dir"}}
{"event":"step_update","step_update":{"step_index":2,"state":"DONE","step_type":"tool","tool_name":"list_dir"}}
{"event":"step_update","step_update":{"step_index":3,"state":"ERROR","step_type":"tool","tool_name":"read_file"}}
{"event":"step_update","step_update":{"step_index":4,"state":"ACTIVE","step_type":"tool","tool_name":"read_file"}}
{"event":"step_update","step_update":{"step_index":5,"state":"DONE","step_type":"agent_response"}}
{"event":"result","result":{"conversation_id":"c1","status":"SUCCESS","response":"共 2 個發現。\n第二行","duration_seconds":18.5,"num_turns":1,"usage":{"total_tokens":10}}}
JSON
printf '共 2 個發現。\n第二行\n' > "$tmp/expected-response.txt"

# 唯讀模式下碰到被擋的動作：這一輪照樣 SUCCESS，回覆只有一句開場白，另外列出 denied_actions。
cat > "$fixtures/denied.jsonl" <<'JSON'
{"event":"init","conversation_id":"c1","init":{"model":"gemini-test-model"}}
{"event":"result","result":{"conversation_id":"c1","status":"SUCCESS","response":"我先看一下專案結構。","duration_seconds":3.0,"num_turns":1,"denied_actions":[{"action":"command","display_name":"Bash"}]}}
JSON
cat > "$fixtures/status-error.jsonl" <<'JSON'
{"event":"init","conversation_id":"c1","init":{"model":"gemini-test-model"}}
{"event":"result","result":{"conversation_id":"c1","status":"ERROR","response":"共 0 個發現。","duration_seconds":3.0,"num_turns":1}}
JSON
cat > "$fixtures/empty.jsonl" <<'JSON'
{"event":"init","conversation_id":"c1","init":{"model":"gemini-test-model"}}
{"event":"result","result":{"conversation_id":"c1","status":"SUCCESS","response":"  \n ","duration_seconds":3.0,"num_turns":1}}
JSON
# 輸出到一半就斷了：result 那一行只有前半。
cat > "$fixtures/no-result.jsonl" <<'JSON'
{"event":"init","conversation_id":"c1","init":{"model":"gemini-test-model"}}
{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"tool","tool_name":"read_file"}}
{"event":"result","result":{"conversation_id":"c1","status":"SUCCESS","resp
JSON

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

# 測試用的版本庫：已提交的檔案、被忽略的 .env 與 data/、沒追蹤的 notes.txt、自己的 mr.conf。
repo="$tmp/repo"
mkdir -p "$repo" && cd "$repo" || exit 1
git init -q -b main
git config user.email test@example.com
git config user.name test
git config commit.gpgsign false
printf '.env\ndata/\n' > .gitignore
printf '# 範例專案\n' > README.md
printf '審查規則（測試用）\n' > REVIEW.md
mkdir src .claude
printf 'print("app")\n' > src/app.py
write_conf() { printf '# 測試用設定\n%s\nNEUTRAL_PATHS="docs/**"\n' "$1" > "$repo/.claude/mr.conf"; }
write_conf 'AGY_MODEL="gemini-test-model"'
git add -A && git commit -q -m C0
echo C1_MARKER_LINE > c1.txt; git add -A && git commit -q -m C1
echo C2_MARKER_LINE > c2.txt; git add -A && git commit -q -m C2
echo C3_MARKER_LINE > c3.txt; git add -A && git commit -q -m C3
c1=$(git rev-parse HEAD~2)   # review 的基準：C1。要審的是 C2 與 C3
head_sha=$(git rev-parse HEAD)
orphan=$(git commit-tree "$(git rev-parse 'HEAD^{tree}')" -m orphan)   # 不是 HEAD 祖先的提交
echo "not-a-credential" > .env
mkdir data && echo "資料庫內容" > data/x.db
echo "沒追蹤的筆記" > notes.txt
echo DIRTY_MARKER >> README.md   # 已提交的檔案在工作區被改過：送出去的必須是提交的版本
repo_real=$(pwd -P)

printf '請寫一份方案。PLAN_PROMPT_MARKER\n' > "$tmp/prompt.txt"
printf '這一批的方案段落。EXTRA_NOTE_MARKER\n' > "$tmp/extra.txt"

# ---------------------------------------------------------------- 執行被測腳本
# 每次執行前先在輸出檔放一份舊內容（stale=1）：成功時必須被覆蓋，失敗時必須被刪掉。
stale=1
extra_env=""   # 額外的環境變數，例如 AGY_TIMEOUT=45
use_path=""    # 空的就是「假 agy 在最前面」
consult() {  # consult <假 agy 的輸出名稱> <執行的資料夾> <consult-agy.sh 的參數…>
  local fake=$1 dir=$2 path
  shift 2
  path=${use_path:-$fakebin:$PATH}
  rm -rf "$log"; mkdir -p "$log"
  [ "$stale" != 1  ] || printf '舊內容\n' > "$out"
  ( cd "$dir" && env TMPDIR="$scratch" PATH="$path" FAKE_AGY="$fake" FAKE_AGY_LOG="$log" \
      FAKE_AGY_FIXTURES="$fixtures" $extra_env "$BASH" "$script" "$@" ) >"$tmp/stdout" 2>"$tmp/stderr"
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

# 被拒絕的情境一律要指定理由：標準錯誤裡必須有這段文字，標準輸出不能有成功的摘要，輸出檔不能存在。
# 只看結束碼不夠，因為同一份輸入可能被另一條規則擋下，原本要測的那條規則壞了也看不出來。
expect_fail() {  # expect_fail <情境說明> <理由> [第二個理由]
  local why=""
  if [ "$code" -eq 0 ]; then why="預期失敗，實際結束碼 0"
  elif ! grep -qF -- "$2" "$tmp/stderr"; then why="失敗了，但理由不是「${2}」：$(head -n 3 "$tmp/stderr" | tr '\n' ' ')"
  elif [ -n "${3:-}" ] && ! grep -qF -- "$3" "$tmp/stderr"; then why="理由裡沒有「${3}」：$(head -n 3 "$tmp/stderr" | tr '\n' ' ')"
  elif grep -qF -- "agy 完成" "$tmp/stdout"; then why="失敗了卻印出成功的摘要"
  elif [ -e "$out" ] && [ "$stale" = 1 ]; then why="失敗之後輸出檔還在：$(head -c 60 "$out")"
  fi
  if [ -z "$why" ]; then pass=$((pass + 1)); else mismatch "$1" "$why"; fi
}

# ---------------------------------------------------------------- 1. plan 正常
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_ok "plan 正常"
check "plan：輸出檔就是預錄的回覆（舊內容被蓋掉）" same "$out" "$tmp/expected-response.txt"
args_line=$(tr '\n' ' ' < "$log/args")
check "plan：第一個參數是 -p"                  test "${args_line%% *}" = "-p"
check "plan：參數有 --mode plan"               has <(printf '%s' "$args_line") "--mode plan "
check "plan：參數有 --model 設定的模型"        has <(printf '%s' "$args_line") "--model gemini-test-model "
check "plan：參數有 --output-format stream-json" has <(printf '%s' "$args_line") "--output-format stream-json "
check "plan：預設時限是 1800 秒"               has <(printf '%s' "$args_line") "--print-timeout 1800s "
check "plan：本機位址不經過代理（127.0.0.1）"   has "$log/no_proxy" "127.0.0.1"
check "plan：本機位址不經過代理（localhost）"   has "$log/no_proxy" "localhost"
check "plan：提示有提示檔的內容"               has "$log/prompt" "PLAN_PROMPT_MARKER"
check "plan：提示有工具限制（不能執行終端機指令）" has "$log/prompt" "不能執行任何終端機指令"
check "plan：提示有工具限制（唯讀模式）"       has "$log/prompt" "你在唯讀模式下執行"
agy_cwd=$(cat "$log/cwd")
case "$agy_cwd" in
  "$repo_real"|"$repo_real"/*) mismatch "plan：agy 的所在資料夾不是版本庫本身" "是 ${agy_cwd}" ;;
  *) pass=$((pass + 1)) ;;
esac
check "plan：agy 的所在資料夾用完就刪掉"       gone "$agy_cwd"
check "plan：檔案清單有已提交的 README.md"     hasline "$log/files" "./README.md"
check "plan：檔案清單有已提交的 src/app.py"    hasline "$log/files" "./src/app.py"
check "plan：檔案清單有已提交的 REVIEW.md"     hasline "$log/files" "./REVIEW.md"
check "plan：檔案清單有已提交的 mr.conf"       hasline "$log/files" "./.claude/mr.conf"
check "plan：檔案清單有最新一次提交的 c3.txt"  hasline "$log/files" "./c3.txt"
check "plan：檔案清單沒有被忽略的 .env"        lacksline "$log/files" "./.env"
check "plan：檔案清單沒有被忽略的 data/"       lacksline "$log/files" "./data"
check "plan：檔案清單沒有 data/x.db"           lacksline "$log/files" "./data/x.db"
check "plan：檔案清單沒有沒追蹤的 notes.txt"   lacksline "$log/files" "./notes.txt"
check "plan：檔案清單沒有 .git"                lacksline "$log/files" "./.git"
check "plan：送出去的是提交的版本，不是工作區改過的" has "$log/README.seen" "範例專案"
check "plan：工作區改過的內容沒有送出去"       lacks "$log/README.seen" "DIRTY_MARKER"
check "plan：摘要有模型"                       has "$tmp/stdout" "模型 gemini-test-model"
check "plan：摘要有花的秒數"                   has "$tmp/stdout" "18.5 秒"
check "plan：摘要只算完成的工具步驟"           has "$tmp/stdout" "工具呼叫 2 次"
check "plan：摘要有讀檔次數"                   has "$tmp/stdout" "讀檔 1 次"

# ---------------------------------------------------------------- 2. review 正常
consult ok "$repo" review "$c1" "$out" "$tmp/extra.txt"
expect_ok "review 正常"
check "review：輸出檔就是預錄的回覆"           same "$out" "$tmp/expected-response.txt"
check "review：差異有 C2 的改動"               has "$log/diff.seen" "+C2_MARKER_LINE"
check "review：差異有 C3 的改動"               has "$log/diff.seen" "+C3_MARKER_LINE"
check "review：差異沒有 C1 的改動"             lacks "$log/diff.seen" "C1_MARKER_LINE"
check "review：差異不含工作區未提交的修改"     lacks "$log/diff.seen" "DIRTY_MARKER"
check "review：檔案清單有 REVIEW-DIFF.patch"   hasline "$log/files" "./REVIEW-DIFF.patch"
check "review：檔案清單沒有 .env"              lacksline "$log/files" "./.env"
check "review：檔案清單沒有 notes.txt"         lacksline "$log/files" "./notes.txt"
check "review：參數有 --mode plan"             has <(tr '\n' ' ' < "$log/args") "--mode plan "
check "review：提示指向差異檔"                 has "$log/prompt" "REVIEW-DIFF.patch"
check "review：提示要求依 REVIEW.md 審查"      has "$log/prompt" "REVIEW.md"
check "review：提示要求第一句先寫數量"         has "$log/prompt" "第一句先寫發現的數量"
check "review：提示要求寫明嚴重度"             has "$log/prompt" "重要／小問題／既有問題"
check "review：提示有基準提交的完整編號"       has "$log/prompt" "$c1"
check "review：提示有補充說明檔的內容"         has "$log/prompt" "EXTRA_NOTE_MARKER"
check "review：提示有工具限制"                 has "$log/prompt" "不能執行任何終端機指令"
check "review：摘要有模型"                     has "$tmp/stdout" "模型 gemini-test-model"
agy_cwd=$(cat "$log/cwd")
check "review：agy 的所在資料夾用完就刪掉"     gone "$agy_cwd"

consult ok "$repo" review HEAD~2 "$out"
expect_ok "review 不給補充說明檔，基準用相對寫法"
check "review（無補充說明）：提示沒有補充說明" lacks "$log/prompt" "補充說明"
check "review（無補充說明）：提示有工具限制"   has "$log/prompt" "不能執行任何終端機指令"
check "review（無補充說明）：差異有 C2 的改動" has "$log/diff.seen" "+C2_MARKER_LINE"

# 在子資料夾裡執行也行：腳本自己找版本庫根目錄。
consult ok "$repo/src" plan "$tmp/prompt.txt" "$out"
expect_ok "在版本庫的子資料夾裡執行"
check "子資料夾：檔案清單有根目錄的 REVIEW.md" hasline "$log/files" "./REVIEW.md"

# ---------------------------------------------------------------- 3 到 7. agy 回來了，但結果不能用
consult denied "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "有 denied_actions：回覆雖然有字，仍要失敗" "被拒絕" "Bash"
check "denied：agy 的所在資料夾也刪掉" gone "$(cat "$log/cwd")"

consult status-error "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "status 不是 SUCCESS" "不是 SUCCESS" "ERROR"

consult empty "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "回覆只有空白" "回覆是空的"

consult no-result "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "沒有 result 事件（輸出到一半就斷了）" "沒有 result 事件"

extra_env="FAKE_AGY_EXIT=3"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "agy 結束碼不是 0，即使輸出看起來正常" "結束碼是 3" "fake-agy-stderr-marker"
extra_env=""

# ---------------------------------------------------------------- 8 到 11. 前提不成立
use_path=$nopath
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "PATH 上沒有 agy" "找不到 agy"
use_path=""

write_conf '# 沒有 AGY_MODEL'
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "mr.conf 沒有 AGY_MODEL" "AGY_MODEL"
check "沒有 AGY_MODEL：沒有呼叫 agy" gone "$log/cwd"

write_conf 'AGY_MODEL=""'
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "AGY_MODEL 是空的" "AGY_MODEL"
check "AGY_MODEL 是空的：沒有呼叫 agy" gone "$log/cwd"

write_conf '# 沒有 AGY_MODEL'
extra_env="AGY_MODEL=model-from-env"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "只有環境變數有 AGY_MODEL、mr.conf 沒有：不算" "AGY_MODEL"
extra_env=""

write_conf 'AGY_MODEL="a b"'
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "AGY_MODEL 含有空白" "不允許的字元"

rm "$repo/.claude/mr.conf"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "沒有 mr.conf" "找不到" "mr.conf"
write_conf 'AGY_MODEL="gemini-test-model"'

consult ok "$tmp/outside" plan "$tmp/prompt.txt" "$out"
expect_fail "不在版本庫裡執行" "不在 git 版本庫裡"
check "不在版本庫：沒有呼叫 agy" gone "$log/cwd"

consult ok "$repo" review no-such-ref "$out"
expect_fail "review 的基準不存在" "不是有效的提交"
check "基準不存在：沒有呼叫 agy" gone "$log/cwd"
consult ok "$repo" review 'HEAD^{tree}' "$out"
expect_fail "review 的基準是樹而不是提交" "不是有效的提交"
consult ok "$repo" review -x "$out"
expect_fail "review 的基準長得像選項" "不是有效的提交"
consult ok "$repo" review "$orphan" "$out"
expect_fail "review 的基準不是 HEAD 的祖先" "不是目前 HEAD 的祖先"
consult ok "$repo" review HEAD "$out"
expect_fail "review 的基準就是 HEAD，沒有差異" "沒有任何差異"
check "沒有差異：沒有呼叫 agy" gone "$log/cwd"

# ---------------------------------------------------------------- 輸入檔與參數
consult ok "$repo" plan "$tmp/no-such-prompt.txt" "$out"
expect_fail "找不到提示檔" "找不到提示檔"
: > "$tmp/blank.txt"; printf '  \n\n' >> "$tmp/blank.txt"
consult ok "$repo" plan "$tmp/blank.txt" "$out"
expect_fail "提示檔只有空白" "提示檔是空的"
consult ok "$repo" review "$c1" "$out" "$tmp/no-such-extra.txt"
expect_fail "找不到補充說明檔" "找不到補充說明檔"
stale=0
consult ok "$repo" plan "$tmp/prompt.txt" "$tmp/no-such-dir/result.txt"
expect_fail "輸出檔所在的資料夾不存在" "輸出檔所在的資料夾不存在"
stale=1

# 輸出檔不能就是提示檔：否則會把提示刪掉。
cp "$tmp/prompt.txt" "$tmp/self.txt"
stale=0
consult ok "$repo" plan "$tmp/self.txt" "$tmp/self.txt"
expect_fail "輸出檔就是提示檔" "不能就是提示檔"
check "輸出檔就是提示檔：提示檔沒有被刪" same "$tmp/self.txt" "$tmp/prompt.txt"
stale=1

# 參數不對時連輸出檔是哪個都不知道，所以不動它。
stale=0
consult ok "$repo" bogus "$tmp/prompt.txt" "$out"
expect_fail "不認得的子指令" "用法"
check "不認得的子指令：結束碼是 2" test "$code" -eq 2
consult ok "$repo" plan "$tmp/prompt.txt"
expect_fail "少給一個參數" "用法"
stale=1

extra_env="AGY_TIMEOUT=45"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_ok "AGY_TIMEOUT 指定時限"
check "AGY_TIMEOUT 傳給 agy 的 --print-timeout" has <(tr '\n' ' ' < "$log/args") "--print-timeout 45s "
extra_env="NO_PROXY=corp.example"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_ok "環境裡原有 NO_PROXY"
check "原有的 NO_PROXY 保留" has "$log/no_proxy" "corp.example"
check "原有的 NO_PROXY 之外再補上本機位址" has "$log/no_proxy" "127.0.0.1"
extra_env="AGY_TIMEOUT=abc"
consult ok "$repo" plan "$tmp/prompt.txt" "$out"
expect_fail "AGY_TIMEOUT 不是數字" "AGY_TIMEOUT"
check "AGY_TIMEOUT 不是數字：沒有呼叫 agy" gone "$log/cwd"
extra_env=""

# 這些情境都沒有動到版本庫本身。
check "測試沒有改動版本庫的 HEAD" test "$(git rev-parse HEAD)" = "$head_sha"

printf 'consult-agy 自我測試：通過 %d 項，不符 %d 項\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
