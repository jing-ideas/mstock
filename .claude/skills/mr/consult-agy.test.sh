#!/usr/bin/env bash
# consult-agy.sh 的自我測試：不連網，不呼叫真的 agy。
# 在暫存資料夾建幾個版本庫，PATH 最前面放一個假的 agy：它把收到的參數、環境變數、所在資料夾、
# 所在資料夾的檔案清單記下來，再吐出預錄的 stream-json。逐一演練各種情境，
# 確認該成功的成功、該失敗的失敗，而且失敗的理由寫對了。修改 consult-agy.sh 之後必須執行。
#
# 提示檔與補充說明檔只能放在系統暫存資料夾底下（consult-agy.sh 的規則），所以這份測試的輸入檔
# 固定放在 $scratch 裡（也是餵給被測腳本當 TMPDIR 的那個資料夾）；版本庫一律另外放在別處。
#
# 預錄的輸出有兩種：手寫的最小範例，以及 testdata/agy/ 底下兩份真實的 agy 輸出
# （確認解析程式認得真實的格式）。
set -u

here="$(cd "$(dirname "$0")" && pwd)"
script="$here/consult-agy.sh"
[ -f "$script" ] || { echo "找不到 ${script}"; exit 1; }

# 呼叫者的環境不能影響結果。
unset AGY_TIMEOUT NO_PROXY no_proxy AGY_MODEL http_proxy https_proxy ALL_PROXY all_proxy GIT_DIR GIT_WORK_TREE
for v in $(compgen -v FAKE_); do unset "$v"; done
export HTTP_PROXY=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9   # 用不到的本機位址：確認代理設定有傳給 agy
export SECRET_TEST_VAR=not-a-real-secret                              # 呼叫者環境裡的其他變數，agy 不該看到

tmp=$(mktemp -d "${TMPDIR:-/tmp}/consult-agy-test.XXXXXX")
cleanup_test() {
  if [ -f "$tmp/fakepids" ]; then
    for p in $(cat "$tmp/fakepids"); do kill -KILL "$p" 2>/dev/null; done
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
lacksline() { ! grep -qxF -- "$2" "$1"; } # 檔案裡沒有整行等於這段文字的一行
same()      { cmp -s "$1" "$2"; }         # 兩個檔案內容完全相同
gone()      { [ ! -e "$1" ]; }            # 這個路徑不存在

# ---------------------------------------------------------------- 測試環境
fakebin="$tmp/fakebin"; fixtures="$tmp/fixtures"; scratch="$tmp/scratch"; log="$tmp/log"; cfg="$tmp/fake"
mkdir -p "$fakebin" "$fixtures" "$scratch" "$cfg" "$tmp/out" "$tmp/outside"
out="$tmp/out/result.txt"

# $scratch 同時是「餵給被測腳本的 TMPDIR」與「這份測試自己放提示檔、補充說明檔的地方」：
# consult-agy.sh 只接受放在系統暫存資料夾底下的提示檔／補充說明檔，所以兩者必須是同一個資料夾，
# 這樣「預設情境」的提示檔才會被接受。清理乾淨與否只檢查有沒有留下被測腳本自己建立的
# consult-agy.* 工作資料夾，不要求整個 $scratch 空無一物（裡面本來就長住著提示檔等固定資料）。
scratch_clean() {
  local leftover
  leftover=$(find "$scratch" -mindepth 1 -maxdepth 1 -name 'consult-agy.*' 2>/dev/null)
  if [ -n "$leftover" ]; then
    mismatch "暫存資料夾要刪掉" "殘留：$(printf '%s' "$leftover" | head -n 3 | tr '\n' ' ')"
    printf '%s\n' "$leftover" | while IFS= read -r d; do rm -rf -- "$d"; done
  else
    pass=$((pass + 1))
  fi
}

prompt="$scratch/prompt.txt"
extra="$scratch/extra.txt"
blank="$scratch/blank.txt"
selfp="$scratch/self.txt"
selfextra="$scratch/self-extra.txt"
nosuch_prompt="$scratch/no-such-prompt.txt"
nosuch_extra="$scratch/no-such-extra.txt"
printf '請寫一份方案。PLAN_PROMPT_MARKER\n' > "$prompt"
printf '這一批的方案段落。EXTRA_NOTE_MARKER\n' > "$extra"
: > "$blank"; printf '  \n\n' >> "$blank"
printf '會被自己蓋掉的提示。SELF_MARKER\n' > "$selfp"
printf '會被自己蓋掉的補充說明。SELF_EXTRA_MARKER\n' > "$selfextra"

# 假的 agy。agy 是在 env -i 的乾淨環境裡執行的，所以它的設定（路徑、要吐出哪一份輸出）不能靠環境變數，
# 路徑直接寫進腳本，要吐出哪一份、結束碼多少，寫在 $cfg/mode、$cfg/exit。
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
env > "$log/envfull"
printf '%s' "${NO_PROXY:-}" > "$log/no_proxy"
find . | LC_ALL=C sort > "$log/files"
find . -type f -perm -u+x | LC_ALL=C sort > "$log/executables"
[ ! -f README.md ] || cp README.md "$log/README.seen"
[ ! -f REVIEW.md ] || cp REVIEW.md "$log/REVIEW.seen"
[ ! -f REVIEW-DIFF.patch ] || cp REVIEW-DIFF.patch "$log/diff.seen"
[ ! -d _rules-from-main ] || cp -R _rules-from-main "$log/rules.seen"
[ ! -f secret.txt ] || cp secret.txt "$log/secret.seen"
mode=$(cat "$cfg/mode")
if [ "$mode" = sleep ]; then
  echo $$ > "$log/pid"
  exec sleep 30
fi
if [ "$mode" = stubborn ]; then
  trap '' TERM
  echo $$ > "$log/pid"
  ( trap '' TERM; exec sleep 30 ) &
  childpid=$!
  echo "$childpid" > "$log/childpid"
  wait "$childpid"
  exit 0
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
# init 宣稱的模型跟設定的不一樣。
cat > "$fixtures/model-mismatch.jsonl" <<'JSON'
{"event":"init","conversation_id":"c1","init":{"model":"some-other-model"}}
{"event":"result","result":{"conversation_id":"c1","status":"SUCCESS","response":"共 1 個發現。\n【回覆結束】","duration_seconds":3.0,"num_turns":1}}
JSON
# 輸出到一半就斷了：result 那一行只有前半。
{ head -n 3 "$fixtures/ok.jsonl"; printf '{"event":"result","result":{"conversation_id":"c1","status":"SUCCESS","resp'; } > "$fixtures/no-result.jsonl"
# 認得的輸出再插進各種不該有的東西。
{ head -n 1 "$fixtures/ok.jsonl"; echo '{"event":"heartbeat","n":1}'; tail -n +2 "$fixtures/ok.jsonl"; } > "$fixtures/unknown-event.jsonl"
{ head -n 1 "$fixtures/ok.jsonl"; echo 'this is not json'; tail -n +2 "$fixtures/ok.jsonl"; } > "$fixtures/not-json.jsonl"
cat "$fixtures/ok.jsonl" > "$fixtures/two-results.jsonl"; tail -n 1 "$fixtures/ok.jsonl" >> "$fixtures/two-results.jsonl"
insert_before_result() {  # insert_before_result <輸出名稱> <要插入的那一行 JSON>
  { sed '$d' "$fixtures/ok.jsonl"; printf '%s\n' "$2"; tail -n 1 "$fixtures/ok.jsonl"; } > "$fixtures/$1.jsonl"
}
insert_before_result tool-active      '{"event":"step_update","step_update":{"step_index":6,"state":"ACTIVE","step_type":"tool","tool_name":"read_file"}}'
insert_before_result tool-noindex     '{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"read_file"}}'
insert_before_result bad-step-type    '{"event":"step_update","step_update":{"step_index":7,"state":"DONE","step_type":"heartbeat"}}'
insert_before_result bad-state        '{"event":"step_update","step_update":{"step_index":7,"state":"PENDING","step_type":"tool","tool_name":"read_file"}}'
insert_before_result agent-error      '{"event":"step_update","step_update":{"step_index":7,"state":"ERROR","step_type":"agent_response"}}'
insert_before_result user-input-active '{"event":"step_update","step_update":{"step_index":7,"state":"ACTIVE","step_type":"user_input"}}'
insert_before_result step-not-object  '{"event":"step_update","step_update":"oops"}'
# 真實的 agy 輸出（路徑已換成假的）：確認解析程式認得真實的格式。
cp "$here/testdata/agy/denied-real.jsonl" "$fixtures/real-denied.jsonl"
cp "$here/testdata/agy/success-real.jsonl" "$fixtures/real-success.jsonl"

# 沒有 agy 的 PATH：把 PATH 裡有 agy 的資料夾拿掉，其餘照舊（git、python3 還要找得到）。
nopath=""
oldifs=$IFS; IFS=:
for d in $PATH; do [ -x "$d/agy" ] || nopath="${nopath:+$nopath:}$d"; done
IFS=$oldifs
if PATH="$nopath" command -v agy >/dev/null 2>&1; then
  mismatch "測試環境" "拿掉有 agy 的資料夾之後，PATH 上還是找得到 agy"
fi
for tool in git python3 mktemp pkill; do
  PATH="$nopath" command -v "$tool" >/dev/null 2>&1 \
    || mismatch "測試環境" "拿掉有 agy 的資料夾之後，PATH 上找不到 ${tool}，無法測相關情境"
done

# 沒有 git／沒有 python3 的 PATH：這台機器的 git 另外還裝在系統內建的資料夾（跟 dirname 等
# 腳本需要的工具擠在一起），整個資料夾拿掉會連 dirname 都找不到。改用「只放需要的工具的替身
# 資料夾」：把腳本用到的外部指令（除了要拿掉的那個）都用符號連結收進一個乾淨的資料夾，
# PATH 就只有這個資料夾，找不到也找不到放錯地方的其他版本。
shadow_tools="cat chmod cut dirname env git grep kill mkdir mktemp pkill printf python3 rm sed sleep tail"
mkshadow() {  # mkshadow <目錄> <要拿掉的工具>
  local dir=$1 skip=$2 name p
  mkdir -p "$dir"
  for name in $shadow_tools; do
    [ "$name" != "$skip" ] || continue
    p=$(command -v "$name" 2>/dev/null) || continue
    ln -s "$p" "$dir/$name"
  done
}
nogit="$tmp/shadow-nogit"; mkshadow "$nogit" git
nopython3="$tmp/shadow-nopython3"; mkshadow "$nopython3" python3
if PATH="$nogit" command -v git >/dev/null 2>&1; then
  mismatch "測試環境" "拿掉 git 之後，PATH 上還是找得到 git"
fi
if PATH="$nopython3" command -v python3 >/dev/null 2>&1; then
  mismatch "測試環境" "拿掉 python3 之後，PATH 上還是找得到 python3"
fi

# ---------------------------------------------------------------- 測試用的版本庫
mkrepo() {  # mkrepo <資料夾>：建立還沒有提交的版本庫
  mkdir -p "$1"
  git -C "$1" init -q -b main
  git -C "$1" config user.email test@example.com
  git -C "$1" config user.name test
  git -C "$1" config commit.gpgsign false
}
commit_all() { git -C "$1" add -A && git -C "$1" commit -q -m "$2"; }   # commit_all <資料夾> <訊息>
conf_text() { printf '# 測試用設定\n%s\nNEUTRAL_PATHS="docs/**"\n' "$1"; }   # conf_text <內容>

# 主要的版本庫：已提交的檔案、被忽略的 .env 與 data/、沒追蹤的 notes.txt、自己的 mr.conf。
repo="$tmp/repo"
mkrepo "$repo"
printf '.env\ndata/\n' > "$repo/.gitignore"
printf '# 範例專案\n' > "$repo/README.md"
printf '審查規則（測試用）\n' > "$repo/REVIEW.md"
printf '專案說明（測試用）\n' > "$repo/CLAUDE.md"
mkdir "$repo/src" "$repo/.claude"
printf 'print("app")\n' > "$repo/src/app.py"
chmod +x "$repo/src/app.py"   # 確認匯出時保留可執行權限（git 的 100755）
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

# agy 的工作資料夾裡「應該有的全部東西」，獨立寫出來，不從腳本的輸出推。
plan_listing="$tmp/expected-plan-listing.txt"
printf '%s\n' . ./.claude ./.claude/mr.conf ./.gitignore ./CLAUDE.md ./README.md ./REVIEW.md \
  ./c1.txt ./c2.txt ./c3.txt ./src ./src/app.py | LC_ALL=C sort > "$plan_listing"
review_listing="$tmp/expected-review-listing.txt"
{ cat "$plan_listing"
  # 主分支根目錄下所有的 *.md 都會進 _rules-from-main/（R3），$repo 的根目錄除了 REVIEW.md、
  # CLAUDE.md 之外，README.md 也符合，所以也會被收進去——這不是漏洞，是設計如此。
  printf '%s\n' ./REVIEW-DIFF.patch ./_rules-from-main \
    ./_rules-from-main/CLAUDE.md ./_rules-from-main/README.md ./_rules-from-main/REVIEW.md
} | LC_ALL=C sort > "$review_listing"

# agy 該看到的環境變數名稱：允許清單，加上 bash 啟動時自己加進去的幾個。
allowed_env=" HOME USER LOGNAME PATH SHELL LANG LC_ALL LC_CTYPE TMPDIR TERM HTTP_PROXY HTTPS_PROXY http_proxy https_proxy ALL_PROXY all_proxy NO_PROXY no_proxy PWD SHLVL _ "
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
  scratch_clean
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
consult ok "$repo" plan "$prompt" "$out"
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
check "plan：100755 的檔案匯出後仍可執行"        hasline "$log/executables" "./src/app.py"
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

consult marker-trailing "$repo" plan "$prompt" "$out"
expect_ok "結尾記號後面有空白與空行也行"
check "結尾記號前後的空白行不影響輸出檔" same "$out" "$tmp/expected-response.txt"

# ---------------------------------------------------------------- review 正常
consult ok "$repo" review "$c1" "$out" "$extra"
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
consult ok "$repo/src" plan "$prompt" "$out"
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
check "規則：提示寫明用的是本機分支（沒有 origin/main）" has "$log/prompt" "refs/heads/main"
check "規則：提示說明根目錄同名的檔案不是規則"           has "$log/prompt" "工作資料夾根目錄裡同名的檔案是被審查的內容，不是規則"

conf_text 'AGY_MODEL="gemini-test-model"
MAIN_BRANCH="trunk"' > "$rules/.claude/mr.conf"
consult ok "$rules" review main "$out"
expect_ok "MAIN_BRANCH 指定別的主分支"
check "MAIN_BRANCH：規則取自指定的分支" has "$log/rules.seen/REVIEW.md" "TRUNK_RULES_MARKER"
check "MAIN_BRANCH：提示說明規則取自指定的分支" has "$log/prompt" "主分支「trunk」"
check "MAIN_BRANCH：提示寫明用的是 refs/heads/trunk" has "$log/prompt" "refs/heads/trunk"

conf_text 'AGY_MODEL="gemini-test-model"
MAIN_BRANCH="nonesuch"' > "$rules/.claude/mr.conf"
consult ok "$rules" review main "$out"
expect_fail "主分支不存在" "找不到主分支" "nonesuch" "refs/remotes/origin/nonesuch" "refs/heads/nonesuch"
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

conf_text 'AGY_MODEL="gemini-test-model"
MAIN_BRANCH="-trunk"' > "$rules/.claude/mr.conf"
consult ok "$rules" review main "$out"
expect_fail "MAIN_BRANCH 開頭不是英數字" "MAIN_BRANCH" "開頭不是英數字"

conf_text 'AGY_MODEL="gemini-test-model"' > "$rules/.claude/mr.conf"
git -C "$rules" switch -q -c feat/clash
mkdir "$rules/_rules-from-main" && echo "夾帶的規則" > "$rules/_rules-from-main/REVIEW.md"
commit_all "$rules" clash
consult ok "$rules" review main "$out"
expect_fail "已提交的檔案裡已經有 _rules-from-main" "已經有 _rules-from-main"
check "_rules-from-main 衝突：沒有呼叫 agy" agy_not_called

# ---------------------------------------------------------------- review：主分支根目錄下所有 .md，且優先用 origin 的
rules2="$tmp/rules-repo2"
mkrepo "$rules2"
mkdir "$rules2/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$rules2/.claude/mr.conf"
echo "LOCAL_MAIN_MARKER" > "$rules2/REVIEW.md"
echo "SPEC body" > "$rules2/SPEC.md"
echo a1 > "$rules2/a.txt"
mkdir "$rules2/FOLDER.md"; echo "不是規則檔，是資料夾" > "$rules2/FOLDER.md/inner.txt"   # 名字像規則，其實是目錄
commit_all "$rules2" local-main-1
local_main_sha=$(git -C "$rules2" rev-parse HEAD)
echo "ORIGIN_MAIN_MARKER" > "$rules2/REVIEW.md"
commit_all "$rules2" pretend-origin-commit
origin_main_sha=$(git -C "$rules2" rev-parse HEAD)
git -C "$rules2" update-ref refs/remotes/origin/main "$origin_main_sha"   # 不需要真的設定 remote，模擬「有 origin/main」就夠
git -C "$rules2" reset -q --hard "$local_main_sha"   # 撥回本機 main，讓本機與 origin 的內容不同，用來驗證真的優先讀 origin
git -C "$rules2" switch -q -c feat/y
echo a2 > "$rules2/a.txt"
commit_all "$rules2" feat-1

consult ok "$rules2" review "$local_main_sha" "$out"
expect_ok "有 origin/main 時優先使用它的規則"
check "origin 優先：規則用的是 origin/main 上的 REVIEW.md" has "$log/rules.seen/REVIEW.md" "ORIGIN_MAIN_MARKER"
check "origin 優先：不是本機 main 的版本"                 lacks "$log/rules.seen/REVIEW.md" "LOCAL_MAIN_MARKER"
check "origin 優先：提示裡寫明用的是 origin/main"         has "$log/prompt" "refs/remotes/origin/main"
check "origin 優先：根目錄的另一個 .md（SPEC.md）也收進去" has "$log/rules.seen/SPEC.md" "SPEC body"
check "origin 優先：根目錄下名字像規則的目錄（FOLDER.md）不當成規則檔" gone "$log/rules.seen/FOLDER.md"

git -C "$rules2" switch -q feat/y
echo "BRANCH_SPEC_MARKER" > "$rules2/SPEC.md"
commit_all "$rules2" feat-touches-spec
consult ok "$rules2" review "$local_main_sha" "$out"
expect_ok "被審的提交改了根目錄的另一個 .md（SPEC.md）"
check "其他 .md：_rules-from-main/SPEC.md 是主分支（origin）的版本" has "$log/rules.seen/SPEC.md" "SPEC body"
check "其他 .md：不是被審提交修改過的版本"                         lacks "$log/rules.seen/SPEC.md" "BRANCH_SPEC_MARKER"
check "其他 .md：工作資料夾根目錄仍有被審的 SPEC.md（不是規則）"   hasline "$log/files" "./SPEC.md"

# ---------------------------------------------------------------- review：.gitattributes 擋不住內容，smudge 過濾器不會被套用
attr_repo="$tmp/attr-repo"
mkrepo "$attr_repo"
mkdir "$attr_repo/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$attr_repo/.claude/mr.conf"
printf '審查規則（測試用）\n' > "$attr_repo/REVIEW.md"
printf 'print("v1")\n' > "$attr_repo/a.py"
commit_all "$attr_repo" base
git -C "$attr_repo" config filter.dec.smudge 'sed s/ENCRYPTED/PLAINTEXT/'
git -C "$attr_repo" config filter.dec.clean cat
printf '*.py -diff\na.py export-ignore\nsecret.txt filter=dec\n' > "$attr_repo/.gitattributes"
printf 'ENCRYPTED\n' > "$attr_repo/secret.txt"
commit_all "$attr_repo" attrs-and-secret
attr_base=$(git -C "$attr_repo" rev-parse HEAD)
printf 'print("v1")\nprint("ATTR_CHANGE_MARKER")\n' > "$attr_repo/a.py"
commit_all "$attr_repo" change

consult ok "$attr_repo" review "$attr_base" "$out"
expect_ok "有 -diff 與 export-ignore 屬性時 review 正常"
check "屬性：工作資料夾裡仍看得到 a.py（export-ignore 不影響匯出）" hasline "$log/files" "./a.py"
check "屬性：差異裡有 a.py 實際改動的那一行（-diff 擋不住 --text）" has "$log/diff.seen" '+print("ATTR_CHANGE_MARKER")'

consult ok "$attr_repo" plan "$prompt" "$out"
expect_ok "有 smudge 過濾器時 plan 正常"
check "smudge：匯出的 secret.txt 內容仍是 ENCRYPTED（cat-file blob 不套用過濾器）" has "$log/secret.seen" "ENCRYPTED"
check "smudge：匯出的 secret.txt 沒有被過濾器改成 PLAINTEXT"                     lacks "$log/secret.seen" "PLAINTEXT"

# 這台機器的 git 支援 --attr-source，所以上面兩項單獨拿掉 --text 或 --attr-source 探測都測不出差別
# （--attr-source 已經讓 .gitattributes 本身不被讀取，--text 變成備援）。用一個會拒絕 --attr-source
# 的假 git 擋在 PATH 最前面，模擬「這台 git 不支援 --attr-source」，逼腳本走備援路徑，
# 這樣才能單獨驗證 --text 真的擋住了 -diff 屬性。
noattrsrc="$tmp/no-attr-source-git"
mkdir -p "$noattrsrc"
real_git=$(command -v git)
{
  printf '#!/usr/bin/env bash\nreal_git=%q\n' "$real_git"
  cat <<'NOATTR'
for a in "$@"; do
  case "$a" in
    --attr-source=*) echo "錯誤：這個 git 不認得 attr-source 這個選項（測試用的假 git）" >&2; exit 129 ;;
  esac
done
exec "$real_git" "$@"
NOATTR
} > "$noattrsrc/git"
chmod +x "$noattrsrc/git"

use_path="$fakebin:$noattrsrc:$PATH"
consult ok "$attr_repo" review "$attr_base" "$out"
expect_ok "屬性：這台 git 不支援 --attr-source 時 review 仍正常"
check "屬性：--attr-source 不支援時，--text 仍讓 -diff 屬性照樣產生文字差異" has "$log/diff.seen" '+print("ATTR_CHANGE_MARKER")'
use_path=""

# ---------------------------------------------------------------- 匯出：提交裡的符號連結、子模組一律失敗
link_repo="$tmp/link-repo"
mkrepo "$link_repo"
mkdir "$link_repo/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$link_repo/.claude/mr.conf"
echo hello > "$link_repo/a.txt"
ln -s ../outside-secret "$link_repo/link-out"
commit_all "$link_repo" with-symlink
consult ok "$link_repo" plan "$prompt" "$out"
expect_fail "已提交的檔案裡有符號連結" "符號連結" "link-out"
check "符號連結：沒有呼叫 agy" agy_not_called

sub_repo="$tmp/sub-repo"
mkrepo "$sub_repo"
mkdir "$sub_repo/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$sub_repo/.claude/mr.conf"
echo x > "$sub_repo/a.txt"
commit_all "$sub_repo" base
git -C "$sub_repo" update-index --add --cacheinfo 160000,1234567890abcdef1234567890abcdef12345678,fakesub
git -C "$sub_repo" commit -q -m "加入假的子模組項目"
consult ok "$sub_repo" plan "$prompt" "$out"
expect_fail "已提交的內容含子模組" "子模組" "fakesub"
check "子模組：沒有呼叫 agy" agy_not_called

# ---------------------------------------------------------------- agy 回來了，但結果不能用
consult denied "$repo" plan "$prompt" "$out"
expect_fail "有 denied_actions：回覆雖然有字，仍要失敗" "被拒絕" "Bash"
check "denied：agy 的所在資料夾也刪掉" gone "$(cat "$log/cwd")"

consult status-error "$repo" plan "$prompt" "$out"
expect_fail "status 不是 SUCCESS" "不是 SUCCESS" "ERROR"

consult empty "$repo" plan "$prompt" "$out"
expect_fail "回覆只有空白" "回覆是空的"

consult no-result "$repo" plan "$prompt" "$out"
expect_fail "沒有 result 事件（輸出到一半就斷了）" "沒有 result 事件"

fake_exit=3
consult ok "$repo" plan "$prompt" "$out"
expect_fail "agy 結束碼不是 0，即使輸出看起來正常" "結束碼是 3" "fake-agy-stderr-marker"
fake_exit=0

consult no-marker "$repo" plan "$prompt" "$out"
expect_fail "回覆沒有結尾記號" "【回覆結束】" "切斷"
consult marker-middle "$repo" plan "$prompt" "$out"
expect_fail "結尾記號不在最後一行" "【回覆結束】" "切斷"
consult marker-only "$repo" plan "$prompt" "$out"
expect_fail "回覆只有結尾記號" "之外沒有內容"
consult model-mismatch "$repo" plan "$prompt" "$out"
expect_fail "init 宣稱的模型不是設定的模型" "模型" "gemini-test-model" "some-other-model"

consult unknown-event "$repo" plan "$prompt" "$out"
expect_fail "出現不認得的事件種類" "不認得的事件種類" "heartbeat"
consult not-json "$repo" plan "$prompt" "$out"
expect_fail "有一行不是 JSON" "不是 JSON" "第 2 行"
consult two-results "$repo" plan "$prompt" "$out"
expect_fail "有兩個 result 事件" "2 個 result 事件"
consult tool-active "$repo" plan "$prompt" "$out"
expect_fail "工具步驟停在 ACTIVE" "沒有正常結束" "ACTIVE"
consult tool-noindex "$repo" plan "$prompt" "$out"
expect_fail "工具步驟沒有 step_index" "沒有 step_index"
consult bad-step-type "$repo" plan "$prompt" "$out"
expect_fail "不認得的 step_type" "step_type" "heartbeat"
consult bad-state "$repo" plan "$prompt" "$out"
expect_fail "不認得的 state" "state" "PENDING"
consult agent-error "$repo" plan "$prompt" "$out"
expect_fail "非工具步驟以 ERROR 結束" "沒有正常結束" "agent_response"
consult user-input-active "$repo" plan "$prompt" "$out"
expect_fail "user_input 步驟停在 ACTIVE" "沒有正常結束" "user_input"
consult step-not-object "$repo" plan "$prompt" "$out"
expect_fail "step_update 的內容不是物件" "不是物件"

# 真實的 agy 輸出：先配合它們錄製時用的模型，才能確認「只有缺結尾記號」這一項問題，
# 證明 R4 新增的這些規則不會誤擋真實輸出。
write_conf 'AGY_MODEL="gemini-4-neon-xhigh"'
consult real-denied "$repo" plan "$prompt" "$out"
expect_fail "真實輸出：讀資料夾外的檔案被擋下" "被拒絕" "ReadFile"
consult real-success "$repo" plan "$prompt" "$out"
expect_fail "真實輸出：成功的那份缺少結尾記號" "【回覆結束】" "切斷"
check "真實輸出：成功的那份唯一的失敗理由是缺少結尾記號（其餘事件全都認得）" \
  test "$(grep -c '^  - ' "$tmp/stderr")" = 1
write_conf 'AGY_MODEL="gemini-test-model"'

# ---------------------------------------------------------------- agy 必須是完整路徑
mkdir -p "$repo/bin"
cp "$fakebin/agy" "$repo/bin/agy"; chmod +x "$repo/bin/agy"
use_path="bin:$PATH"
consult ok "$repo" plan "$prompt" "$out"
expect_fail "agy 只在 PATH 裡用相對路徑找到" "完整路徑"
check "相對路徑的 agy：沒有呼叫 agy" agy_not_called
use_path=""
rm -rf "$repo/bin"

# ---------------------------------------------------------------- 前提不成立
use_path=$nopath
consult ok "$repo" plan "$prompt" "$out"
expect_fail "PATH 上沒有 agy" "找不到 agy"
use_path=""

use_path="$fakebin:$nogit"
consult ok "$repo" plan "$prompt" "$out"
expect_fail "PATH 上沒有 git" "找不到 git"
use_path=""

use_path="$fakebin:$nopython3"
consult ok "$repo" plan "$prompt" "$out"
expect_fail "PATH 上沒有 python3" "找不到 python3"
use_path=""

write_conf '# 沒有 AGY_MODEL'
consult ok "$repo" plan "$prompt" "$out"
expect_fail "mr.conf 沒有 AGY_MODEL" "AGY_MODEL"
check "沒有 AGY_MODEL：沒有呼叫 agy" agy_not_called

write_conf 'AGY_MODEL=""'
consult ok "$repo" plan "$prompt" "$out"
expect_fail "AGY_MODEL 是空的" "AGY_MODEL"
check "AGY_MODEL 是空的：沒有呼叫 agy" agy_not_called

write_conf '# 沒有 AGY_MODEL'
extra_env="AGY_MODEL=model-from-env"
consult ok "$repo" plan "$prompt" "$out"
expect_fail "只有環境變數有 AGY_MODEL、mr.conf 沒有：不算" "AGY_MODEL"
extra_env=""

write_conf 'AGY_MODEL="a b"'
consult ok "$repo" plan "$prompt" "$out"
expect_fail "AGY_MODEL 含有空白" "不允許的字元"

write_conf 'AGY_MODEL="--mode=agent"'
consult ok "$repo" plan "$prompt" "$out"
expect_fail "AGY_MODEL 長得像選項（--mode=agent）" "AGY_MODEL"
check "選項形狀的 AGY_MODEL：沒有呼叫 agy" agy_not_called

write_conf 'AGY_MODEL="-fast"'
consult ok "$repo" plan "$prompt" "$out"
expect_fail "AGY_MODEL 以 - 開頭，其餘字元都合法" "開頭不是英數字"
check "以 - 開頭的 AGY_MODEL：沒有呼叫 agy" agy_not_called

printf 'false\nAGY_MODEL="gemini-test-model"\n' > "$repo/.claude/mr.conf"
consult ok "$repo" plan "$prompt" "$out"
expect_fail "mr.conf 中途有一行會失敗的指令" "讀取" "mr.conf"
check "mr.conf 中途出錯：沒有呼叫 agy" agy_not_called

newline_model=$'gemini-test-model\nfoo'
printf '# 測試用設定\nAGY_MODEL="%s"\nNEUTRAL_PATHS="docs/**"\n' "$newline_model" > "$repo/.claude/mr.conf"
consult ok "$repo" plan "$prompt" "$out"
expect_fail "mr.conf 的值裡有換行" "讀取" "控制字元"
check "值裡有換行：沒有呼叫 agy" agy_not_called

write_conf 'AGY_MODEL="gemini-test-model"'
chmod 000 "$repo/.claude/mr.conf"
if [ -r "$repo/.claude/mr.conf" ]; then
  echo "  略過  mr.conf 沒有讀取權限（目前的使用者不受檔案權限限制）"
else
  consult ok "$repo" plan "$prompt" "$out"
  expect_fail "mr.conf 沒有讀取權限" "沒有讀取" "mr.conf"
  check "mr.conf 沒有讀取權限：沒有呼叫 agy" agy_not_called
fi
chmod 644 "$repo/.claude/mr.conf"

rm "$repo/.claude/mr.conf"
consult ok "$repo" plan "$prompt" "$out"
expect_fail "沒有 mr.conf" "找不到" "mr.conf"
write_conf 'AGY_MODEL="gemini-test-model"'

consult ok "$tmp/outside" plan "$prompt" "$out"
expect_fail "不在版本庫裡執行" "不在 git 版本庫裡"
check "不在版本庫：沒有呼叫 agy" agy_not_called

empty_repo="$tmp/empty-repo"
mkrepo "$empty_repo"
mkdir "$empty_repo/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$empty_repo/.claude/mr.conf"
consult ok "$empty_repo" plan "$prompt" "$out"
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
consult ok "$repo" plan "$nosuch_prompt" "$out"
expect_fail "找不到提示檔" "找不到提示檔"
consult ok "$repo" plan "$blank" "$out"
expect_fail "提示檔只有空白" "提示檔是空的"
consult ok "$repo" review "$c1" "$out" "$nosuch_extra"
expect_fail "找不到補充說明檔" "找不到補充說明檔"

# 參數寫錯時，輸出檔是哪個還不確定，所以不動它。
stale=0
consult ok "$repo" plan "$prompt" "$tmp/no-such-dir/result.txt"
expect_fail "輸出檔所在的資料夾不存在" "輸出檔所在的資料夾不存在"
consult ok "$repo" plan "$prompt" "$tmp/out"
expect_fail "輸出檔是資料夾" "輸出檔是資料夾"
check "輸出檔是資料夾：資料夾還在" test -d "$tmp/out"
consult ok "$repo" plan "" "$out"
expect_fail "提示檔的路徑是空字串" "提示檔的路徑是空的"
consult ok "$repo" plan "$prompt" ""
expect_fail "輸出檔的路徑是空字串" "輸出檔的路徑是空的"
consult ok "$repo" review "$c1" "$out" ""
expect_fail "補充說明檔的路徑是空字串" "補充說明檔的路徑是空的"
consult ok "$repo" bogus "$prompt" "$out"
expect_fail "不認得的子指令" "用法"
check "不認得的子指令：結束碼是 2" test "$code" -eq 2
consult ok "$repo" plan "$prompt"
expect_fail "少給一個參數" "用法"

# 輸出檔不能就是輸入檔：否則會把輸入刪掉。
consult ok "$repo" plan "$selfp" "$selfp"
expect_fail "輸出檔就是提示檔" "不能就是提示檔"
check "輸出檔就是提示檔：提示檔沒有被刪" has "$selfp" "SELF_MARKER"
consult ok "$repo" review "$c1" "$selfextra" "$selfextra"
expect_fail "輸出檔就是補充說明檔" "不能就是補充說明檔"
check "輸出檔就是補充說明檔：補充說明檔沒有被刪" has "$selfextra" "SELF_EXTRA_MARKER"
stale=1

extra_env="AGY_TIMEOUT=45"
consult ok "$repo" plan "$prompt" "$out"
expect_ok "AGY_TIMEOUT 指定時限"
line=$(args_line)
check "AGY_TIMEOUT 傳給 agy 的 --print-timeout" test "${line#*--print-timeout 45s }" != "$line"
extra_env=""

# ---------------------------------------------------------------- 代理設定：大小寫合併、ALL_PROXY 照傳
extra_env="NO_PROXY=upper.example"
consult ok "$repo" plan "$prompt" "$out"
expect_ok "環境裡原有大寫 NO_PROXY"
check "原有的 NO_PROXY 保留"              has "$log/no_proxy" "upper.example"
check "原有的 NO_PROXY 之外再補上本機位址" has "$log/no_proxy" "127.0.0.1"
extra_env="no_proxy=lower.example"
consult ok "$repo" plan "$prompt" "$out"
expect_ok "環境裡只有小寫 no_proxy"
check "小寫 no_proxy 併入大寫 NO_PROXY"   hasline "$log/envfull" "NO_PROXY=lower.example,localhost,.localhost,127.0.0.1,::1"
check "小寫 no_proxy 自己也照樣傳"        hasline "$log/envfull" "no_proxy=lower.example,localhost,.localhost,127.0.0.1,::1"
extra_env="NO_PROXY=upper.example no_proxy=lower.example"
consult ok "$repo" plan "$prompt" "$out"
expect_ok "大寫、小寫 NO_PROXY／no_proxy 同時存在"
check "大寫、小寫合併成一份（大寫在前）" hasline "$log/envfull" "NO_PROXY=upper.example,lower.example,localhost,.localhost,127.0.0.1,::1"
extra_env="ALL_PROXY=socks5://127.0.0.1:9999"
consult ok "$repo" plan "$prompt" "$out"
expect_ok "環境裡原有 ALL_PROXY"
check "ALL_PROXY 照傳給 agy" hasline "$log/envfull" "ALL_PROXY=socks5://127.0.0.1:9999"
extra_env="all_proxy=socks5://127.0.0.1:8888"
consult ok "$repo" plan "$prompt" "$out"
expect_ok "環境裡原有小寫 all_proxy"
check "all_proxy 照傳給 agy（小寫）" hasline "$log/envfull" "all_proxy=socks5://127.0.0.1:8888"
extra_env="AGY_TIMEOUT=abc"
consult ok "$repo" plan "$prompt" "$out"
expect_fail "AGY_TIMEOUT 不是數字" "AGY_TIMEOUT"
check "AGY_TIMEOUT 不是數字：沒有呼叫 agy" agy_not_called
extra_env=""

# ---------------------------------------------------------------- 提示檔與補充說明檔：只放行明確認得的位置
# 1. 暫存資料夾裡的檔案：接受（前面所有「正常」情境用的 ${prompt}、${extra} 本身就在 ${scratch} 裡）。
consult ok "$repo" plan "$prompt" "$out"
expect_ok "提示檔在暫存資料夾裡：接受"

# 2. 版本庫裡已追蹤的檔案：拒絕（工作區有沒有改過、有沒有追蹤都不重要，在版本庫裡就拒絕）。
consult ok "$repo" plan "$repo/c1.txt" "$out"
expect_fail "提示檔是版本庫裡已追蹤的檔案" "不送出"
check "版本庫裡的提示檔：沒有呼叫 agy" agy_not_called
check "版本庫裡的提示檔：訊息裡沒有檔案內容" lacks "$tmp/stderr" "C1_MARKER_LINE"
consult ok "$repo" review "$c1" "$out" "$repo/c2.txt"
expect_fail "補充說明檔是版本庫裡已追蹤的檔案" "不送出"
check "版本庫裡的補充說明檔：沒有呼叫 agy" agy_not_called

# 3. 家目錄下（不在暫存資料夾）的檔案：拒絕。用 $tmp 底下、但不在 $scratch 裡的位置模擬：
#    被測腳本執行時 TMPDIR 固定指向 ${scratch}，而 ${tmp} 本身不在系統的 /tmp 底下（下面先確認這個前提）。
real_slash_tmp=$(cd -P -- /tmp 2>/dev/null && pwd -P) || real_slash_tmp=""
case "$tmp" in
  "$real_slash_tmp"|"$real_slash_tmp"/*)
    mismatch "測試環境" "這次測試的暫存資料夾本身就在系統的 /tmp 底下，沒辦法用它模擬「不在暫存資料夾」的情境" ;;
  *) pass=$((pass + 1)) ;;
esac
mkdir -p "$tmp/not-scratch/home-like"
echo "家目錄風格的檔案" > "$tmp/not-scratch/home-like/p.txt"
consult ok "$repo" plan "$tmp/not-scratch/home-like/p.txt" "$out"
expect_fail "家目錄下（不在暫存資料夾）的檔案" "不在暫存資料夾" "不送出"
check "不在暫存資料夾：沒有呼叫 agy" agy_not_called

# 4. 暫存資料夾裡的 git 版本庫（含裸版本庫）裡的檔案：拒絕。
inscratch_repo="$scratch/inscratch-repo"
mkrepo "$inscratch_repo"
echo content > "$inscratch_repo/f.txt"
commit_all "$inscratch_repo" c
consult ok "$repo" plan "$inscratch_repo/f.txt" "$out"
expect_fail "暫存資料夾裡的一般版本庫裡的檔案" "不送出"
check "暫存資料夾裡的版本庫：沒有呼叫 agy" agy_not_called

bare_dir="$scratch/bare.git"
git init -q --bare "$bare_dir"
echo content > "$bare_dir/stray.txt"   # 有人在裸版本庫資料夾裡多放的檔案
consult ok "$repo" plan "$bare_dir/stray.txt" "$out"
expect_fail "暫存資料夾裡的裸版本庫裡的檔案" "不送出"
check "裸版本庫裡的檔案：沒有呼叫 agy" agy_not_called

# 5. 透過符號連結的上層路徑（link/../x）指到版本庫裡的檔案：拒絕。
#    evil 連到 $repo/src；evil/../c1.txt 實際（物理）會落在 $repo/c1.txt，必須用 cd -P 才能看穿。
ln -s "$repo/src" "$scratch/evil"
consult ok "$repo" plan "$scratch/evil/../c1.txt" "$out"
expect_fail "透過符號連結的上層路徑（link/../x）指到版本庫裡的檔案" "不送出"
check "symlink 上層路徑：沒有呼叫 agy" agy_not_called
check "symlink 上層路徑：訊息裡沒有檔案內容" lacks "$tmp/stderr" "C1_MARKER_LINE"

# 符號連結本身一律拒絕（不論指向哪裡）。
ln -s "$repo/.env" "$scratch/link-prompt.txt"
consult ok "$repo" plan "$scratch/link-prompt.txt" "$out"
expect_fail "提示檔是符號連結" "符號連結"
check "符號連結的提示檔：沒有呼叫 agy" agy_not_called
check "符號連結的提示檔：訊息裡沒有檔案內容" lacks "$tmp/stderr" "not-a-credential"

# ---------------------------------------------------------------- R6：KILL 要連子程序一起送，不能只殺 agy 本身
rm -rf "$log"; mkdir -p "$log"
printf 'stubborn' > "$cfg/mode"; printf '0' > "$cfg/exit"
printf '舊內容\n' > "$out"
( cd "$repo" && export OLDPWD && exec env TMPDIR="$scratch" PATH="$fakebin:$PATH" "$BASH" "$script" plan "$prompt" "$out" ) \
  >"$tmp/stdout" 2>"$tmp/stderr" &
spid=$!
n=0
while [ ! -s "$log/childpid" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
fakepid=$(cat "$log/pid" 2>/dev/null || true)
childpid=$(cat "$log/childpid" 2>/dev/null || true)
if [ -z "$fakepid" ] || [ -z "$childpid" ]; then
  mismatch "KILL 連子程序一起送" "等不到假 agy 與它的子程序啟動"
  kill -KILL "$spid" 2>/dev/null; wait "$spid" 2>/dev/null
else
  echo "$fakepid" >> "$tmp/fakepids"; echo "$childpid" >> "$tmp/fakepids"
  kill -TERM "$spid"
  wait "$spid" 2>/dev/null; sigcode=$?
  n=0
  while { kill -0 "$fakepid" 2>/dev/null || kill -0 "$childpid" 2>/dev/null; } && [ "$n" -lt 80 ]; do sleep 0.1; n=$((n + 1)); done
  if kill -0 "$fakepid" 2>/dev/null; then mismatch "KILL 連子程序一起送" "agy 本身還在執行（PID ${fakepid}），TERM 跟 KILL 都殺不掉它表示測試本身有問題"
  elif kill -0 "$childpid" 2>/dev/null; then mismatch "KILL 連子程序一起送" "agy 的子程序還在執行（PID ${childpid}）：KILL 沒有送到子程序"
  else pass=$((pass + 1)); fi
  [ "$sigcode" -ne 0 ] || mismatch "KILL 連子程序一起送：腳本要以非 0 結束" "結束碼是 0"
  [ "$sigcode" -eq 0 ] || pass=$((pass + 1))
fi
scratch_clean
[ ! -e "$out" ] || mismatch "KILL 連子程序一起送：不能留下輸出檔" "舊內容還在"
[ -e "$out" ] || pass=$((pass + 1))

# ---------------------------------------------------------------- 收到 TERM、HUP、INT 時連 agy 一起結束
# 用 python 啟動腳本：bash 背景執行的程式會忽略 INT，無法測 INT。
signal_test() {  # signal_test <TERM|HUP|INT>
  local sig=$1 fakepid="" n=0 status
  rm -rf "$log"; mkdir -p "$log"
  printf 'sleep' > "$cfg/mode"; printf '0' > "$cfg/exit"   # 假 agy 的這個模式：把自己的 PID 寫進記錄檔，然後睡 30 秒
  printf '舊內容\n' > "$out"
  status=$(python3 -I - "$sig" "$log/pid" "$repo" "$tmp/stdout" "$tmp/stderr" \
    env TMPDIR="$scratch" PATH="$fakebin:$PATH" "$BASH" "$script" plan "$prompt" "$out" <<'PY'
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
  scratch_clean
  if [ -e "$out" ]; then mismatch "收到 ${sig}：不能留下輸出檔" "舊內容還在"; else pass=$((pass + 1)); fi
}
signal_test TERM
signal_test HUP
signal_test INT

# 這些情境都沒有動到版本庫本身。
check "測試沒有改動版本庫的 HEAD" test "$(git -C "$repo" rev-parse HEAD)" = "$head_sha"

printf 'consult-agy 自我測試：通過 %d 項，不符 %d 項\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
