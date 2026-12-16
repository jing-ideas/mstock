#!/usr/bin/env bash
# consult-agy.sh 的自我測試：不連網，不呼叫真的 agy。
# 在暫存資料夾建幾個版本庫，PATH 最前面放一個假的 agy：它把收到的參數、環境變數、所在資料夾、
# 所在資料夾的檔案清單記下來，再吐出預錄的 stream-json。逐一演練各種情境，
# 確認該成功的成功、該失敗的失敗，而且失敗的理由寫對了。修改 consult-agy.sh 之後必須執行。
#
# 提示檔與補充說明檔只能放在專用的提示資料夾（<TMPDIR 的實體路徑>/consult-agy-prompts，consult-agy.sh 的規則），
# 所以這份測試把 $scratch 當成餵給被測腳本的 TMPDIR，先用 consult-agy.sh prompt-dir 建出專用資料夾，
# 輸入檔都放在裡面；版本庫一律另外放在別處。
#
# 預錄的輸出有兩種：手寫的最小範例，以及 testdata/agy/ 底下兩份真實的 agy 輸出
# （確認解析程式認得真實的格式）。
set -u

here="$(cd "$(dirname "$0")" && pwd)"
script="$here/consult-agy.sh"
[ -f "$script" ] || { echo "找不到 ${script}"; exit 1; }

# 呼叫者的環境不能影響結果。
unset AGY_TIMEOUT NO_PROXY no_proxy AGY_MODEL http_proxy https_proxy ALL_PROXY all_proxy GIT_DIR GIT_WORK_TREE GIT_ATTR_NOSYSTEM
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
nl=$'\n'; tab=$'\t'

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

# $scratch 是「餵給被測腳本的 TMPDIR」。被測腳本在裡面只該有一樣長住的東西：專用提示資料夾
# consult-agy-prompts（測試的輸入檔放在裡面）。每次執行之後，$scratch 裡除了它不能有任何東西
# （工作資料夾、agy 的輸出暫存檔、寫到資料夾外面的檔案都算），而且被測腳本不能增減專用資料夾裡的檔案。
pdir=$(env TMPDIR="$scratch" "$BASH" "$script" prompt-dir 2>"$tmp/prompt-dir.err")
pdir_expected="$(cd -P -- "$scratch" && pwd -P)/consult-agy-prompts"
if [ "$pdir" != "$pdir_expected" ]; then
  mismatch "prompt-dir 印出的路徑" "是 ${pdir}（預期 ${pdir_expected}）"
  echo "後面的情境都靠這個資料夾放輸入檔，不繼續了。"; exit 1
fi
pdir_snapshot() { LC_ALL=C ls -A "$pdir" 2>/dev/null; }
pdir_before=""   # 每次執行被測腳本之前記下專用資料夾裡的檔案
scratch_allow="" # 測試故意放在 $scratch 裡的一個檔案名（用來測「提示檔在暫存資料夾裡、卻不在專用資料夾裡」）
scratch_clean() {
  local leftover
  leftover=$(ls -A "$scratch" 2>/dev/null | grep -vxF -e 'consult-agy-prompts' ${scratch_allow:+-e "$scratch_allow"})
  if [ -n "$leftover" ]; then
    mismatch "暫存資料夾要刪掉" "殘留：$(printf '%s' "$leftover" | head -n 3 | tr '\n' ' ')"
    printf '%s\n' "$leftover" | while IFS= read -r d; do rm -rf -- "${scratch:?}/$d"; done
  else
    pass=$((pass + 1))
  fi
  if [ -n "$pdir_before" ] && [ "$(pdir_snapshot)" != "$pdir_before" ]; then
    mismatch "專用提示資料夾裡的檔案不能被增減" "之前：$(printf '%s' "$pdir_before" | tr '\n' ' ')之後：$(pdir_snapshot | tr '\n' ' ')"
  fi
}

prompt="$pdir/prompt.txt"
extra="$pdir/extra.txt"
blank="$pdir/blank.txt"
selfp="$pdir/self.txt"
selfextra="$pdir/self-extra.txt"
nosuch_prompt="$pdir/no-such-prompt.txt"
nosuch_extra="$pdir/no-such-extra.txt"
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
find . -print0 | LC_ALL=C sort -z > "$log/files0"                              # 名字可能含換行，用 NUL 分隔才逐位元組比得準
find . -type f -print0 | LC_ALL=C sort -z | xargs -0 cat | cksum > "$log/content-cksum"   # 全部檔案內容（依名字排序）的指紋
find . -type f -perm -u+x | LC_ALL=C sort > "$log/executables"
[ ! -f README.md ] || cp README.md "$log/README.seen"
[ ! -f REVIEW.md ] || cp REVIEW.md "$log/REVIEW.seen"
[ ! -f REVIEW-DIFF.patch ] || cp REVIEW-DIFF.patch "$log/diff.seen"
[ ! -d _rules-from-main ] || cp -R _rules-from-main "$log/rules.seen"
[ ! -f .claude/skills/mr/verification-ladder.md ] || cp .claude/skills/mr/verification-ladder.md "$log/ladder.seen"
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
  exec sleep 30   # 子程序被殺之後 agy 還活著（睡覺的 sleep 同樣忽略 TERM）：只有直接對 agy 送 KILL 才結束得了它
fi
if [ "$mode" = leftover ]; then
  # 正常跑完，但留下一個忽略 TERM、在背景睡覺的子程序
  ( trap '' TERM; exec sleep 30 ) </dev/null >/dev/null 2>&1 &
  echo $! > "$log/leftpid"
  cat "$fixtures/ok.jsonl"
  exit 0
fi
if [ "$mode" = polite ]; then
  # agy 收到 TERM 就結束；它的子程序與子程序底下的孫程序都聽得懂 TERM，各自花 0.5 秒收尾、留下記號再結束：
  # 確認 TERM 真的送到、而且有給收尾的時間（不只是被 KILL）。孫程序只有「對整個群組送 TERM」才收得到，
  # 直接對 agy 的子程序送 TERM 碰不到它。迴圈都有上限（20 秒）：被測腳本壞掉、沒送訊號時，agy 的 wait 才不會永遠等下去。
  echo $$ > "$log/pid"
  (
    trap 'sleep 0.5; echo got-term > "$log/child-term"; exit 0' TERM
    ( trap 'sleep 0.5; echo got-term > "$log/grand-term"; exit 0' TERM; echo ready > "$log/grandready"; i=0; while [ "$i" -lt 20 ]; do sleep 1; i=$((i + 1)); done ) &
    echo $! > "$log/grandpid"
    until [ -s "$log/grandready" ]; do sleep 0.02; done
    echo ready > "$log/childready"
    i=0; while [ "$i" -lt 20 ]; do sleep 1; i=$((i + 1)); done
  ) &
  echo $! > "$log/childpid"
  trap 'echo got-term > "$log/agy-term"; exit 0' TERM
  wait
  exit 0
fi
if [ "$mode" = sidechild ] || [ "$mode" = sidestubborn ]; then
  # agy 的直接子程序自己另開工作階段（setsid）：它不在 agy 的程序群組裡，對群組送訊號碰不到它，
  # 只有直接對 agy 的子程序送訊號才殺得到。子程序是 python（macOS 沒有 setsid 指令），開好工作階段才寫 childready。
  #   sidechild    agy 收到 TERM 就結束；子程序忽略 TERM 以外的所有訊號（只有 TERM 殺得到它）。
  #   sidestubborn agy 與子程序都忽略 TERM（群組在 TERM 之後還活著，會進到 KILL 那一步）；子程序連 TERM 都忽略。
  echo $$ > "$log/pid"
  python3 -I - "$log" "$mode" <<'PYCHILD' &
import os
import signal
import sys

log, mode = sys.argv[1:3]
os.setsid()
for number in range(1, signal.NSIG):
    if number in (signal.SIGKILL, signal.SIGSTOP):
        continue
    if number == signal.SIGTERM and mode == "sidechild":
        continue
    try:
        signal.signal(number, signal.SIG_IGN)
    except (OSError, ValueError, RuntimeError):
        pass
with open(log + "/childsid", "w") as handle:
    handle.write("own-session" if os.getsid(0) == os.getpid() else "same-session")
with open(log + "/childready", "w") as handle:
    handle.write("ready")
signal.pause()
PYCHILD
  echo $! > "$log/childpid"
  if [ "$mode" = sidestubborn ]; then trap '' TERM; else trap 'exit 0' TERM; fi
  wait
  exit 0
fi
if [ "$mode" = tree ]; then
  # agy 自己一收到 TERM 就結束，但它的子程序忽略 TERM，子程序底下還有一個也忽略 TERM 的孫程序：
  # agy 一死，這兩個就被掛到 PID 1 底下，只有「對整個群組送訊號」才殺得到。
  echo $$ > "$log/pid"
  ( trap '' TERM; sleep 31 & until [ -s "$log/childpid" ]; do sleep 0.02; done; echo $! > "$log/grandpid"; exec sleep 30 ) &
  echo $! > "$log/childpid"
  trap 'exit 0' TERM
  wait
  exit 0
fi
echo "fake-agy-stderr-line" >&2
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
# init 事件不合規定：沒有、不是物件、沒有 model、model 是 null／數字／空字串、有兩個。
init_result='{"event":"result","result":{"conversation_id":"c1","status":"SUCCESS","response":"共 1 個發現。\n【回覆結束】","duration_seconds":3.0,"num_turns":1}}'
init_fixture() {  # init_fixture <名稱> <init 事件那一行（沒有就給空字串）>…；結尾都是同一個正常的 result
  local name=$1 line
  shift
  { for line in "$@"; do printf '%s\n' "$line"; done; printf '%s\n' "$init_result"; } > "$fixtures/$name.jsonl"
}
init_fixture init-missing
init_fixture init-not-object  '{"event":"init","conversation_id":"c1","init":"gemini-test-model"}'
init_fixture init-null        '{"event":"init","conversation_id":"c1","init":null}'
init_fixture init-no-field    '{"event":"init","conversation_id":"c1"}'
init_fixture model-missing    '{"event":"init","conversation_id":"c1","init":{"cwd":"/x"}}'
init_fixture model-null       '{"event":"init","conversation_id":"c1","init":{"model":null}}'
init_fixture model-number     '{"event":"init","conversation_id":"c1","init":{"model":5}}'
init_fixture model-empty      '{"event":"init","conversation_id":"c1","init":{"model":""}}'
init_fixture two-inits        '{"event":"init","conversation_id":"c1","init":{"model":"gemini-test-model"}}' \
                              '{"event":"init","conversation_id":"c1","init":{"model":"gemini-test-model"}}'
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
for tool in git python3 mktemp ls; do
  PATH="$nopath" command -v "$tool" >/dev/null 2>&1 \
    || mismatch "測試環境" "拿掉有 agy 的資料夾之後，PATH 上找不到 ${tool}，無法測相關情境"
done

# 沒有 git／沒有 python3 的 PATH：這台機器的 git 另外還裝在系統內建的資料夾（跟 dirname 等
# 腳本需要的工具擠在一起），整個資料夾拿掉會連 dirname 都找不到。改用「只放需要的工具的替身
# 資料夾」：把腳本用到的外部指令（除了要拿掉的那個）都用符號連結收進一個乾淨的資料夾，
# PATH 就只有這個資料夾，找不到也找不到放錯地方的其他版本。
shadow_tools="cat chmod cut dirname env git grep head kill ls mkdir mktemp pkill printf python3 rm sed sleep tail tr"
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
nopkill="$tmp/shadow-nopkill"; mkshadow "$nopkill" pkill
if PATH="$nogit" command -v git >/dev/null 2>&1; then
  mismatch "測試環境" "拿掉 git 之後，PATH 上還是找得到 git"
fi
if PATH="$nopython3" command -v python3 >/dev/null 2>&1; then
  mismatch "測試環境" "拿掉 python3 之後，PATH 上還是找得到 python3"
fi
if PATH="$nopkill" command -v pkill >/dev/null 2>&1; then
  mismatch "測試環境" "拿掉 pkill 之後，PATH 上還是找得到 pkill"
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
  if [ "$stale" = 1 ]; then
    printf '舊內容\n' > "$out"
    printf '上一次的原始輸出 STALE_RAW\n' > "$out.agy-raw.jsonl"; printf '上一次的原始錯誤 STALE_RAW\n' > "$out.agy-raw.err"
  fi
  pdir_before=$(pdir_snapshot)
  ( cd "$dir" && export OLDPWD && env TMPDIR="$scratch" PATH="$path" $extra_env "$BASH" "$script" "$@" ) \
    >"$tmp/stdout" 2>"$tmp/stderr"
  code=$?
  scratch_clean
}

expect_ok() {  # expect_ok <情境說明>
  if [ "$code" -ne 0 ]; then mismatch "$1" "預期成功，實際結束碼 ${code}：$(head -n 3 "$tmp/stderr" | tr '\n' ' ')"
  else pass=$((pass + 1)); fi
  # 成功時不留原始輸出，上一次留下的也要被刪掉
  if [ "$stale" = 1 ] && { [ -e "$out.agy-raw.jsonl" ] || [ -e "$out.agy-raw.err" ]; }; then
    mismatch "$1" "成功了卻留著 .agy-raw.* 檔"
  fi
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
  # 上一次留下的原始輸出不能留到這次：要嘛已被刪掉，要嘛已被這次的取代
  if [ -z "$why" ] && [ "$stale" = 1 ] && { grep -qs STALE_RAW "$out.agy-raw.jsonl" || grep -qs STALE_RAW "$out.agy-raw.err"; }; then
    why="失敗之後還留著上一次的原始輸出"
  fi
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
check "plan：提示要求不要啟動子代理"             has "$log/prompt" "不要啟動子代理（subagent），所有工作自己用讀檔、列目錄、搜尋的工具完成。"
check "plan：成功時沒有留下 .agy-raw.jsonl"      gone "$out.agy-raw.jsonl"
check "plan：成功時沒有留下 .agy-raw.err"        gone "$out.agy-raw.err"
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
check "review：提示要求不要啟動子代理"           has "$log/prompt" "不要啟動子代理（subagent），所有工作自己用讀檔、列目錄、搜尋的工具完成。"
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
echo "MAIN_SPEC_MARKER" > "$rules/設計方案 v2.md"        # 檔名有空白與中文
mkdir -p "$rules/.claude/skills/mr" "$rules/docs"
echo "MAIN_LADDER_MARKER" > "$rules/.claude/skills/mr/verification-ladder.md"   # REVIEW 規則引用的文件在 .claude/ 底下
echo "不是規則" > "$rules/.claude/skills/mr/notes.txt"
echo "NOT_A_RULE_MARKER" > "$rules/docs/guide.md"       # 不在根目錄、也不在 .claude/ 底下的 .md，不收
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
echo "BRANCH_LADDER_MARKER" > "$rules/.claude/skills/mr/verification-ladder.md"   # 被審的提交改了 .claude/ 底下的規則文件
echo "BRANCH_SPEC_MARKER" > "$rules/設計方案 v2.md"
echo a2 > "$rules/a.txt"
commit_all "$rules" feat-1

consult ok "$rules" review main "$out"
expect_ok "被審的提交改了 REVIEW.md：review 正常"
check "規則：_rules-from-main/REVIEW.md 是主分支的版本"   has "$log/rules.seen/REVIEW.md" "MAIN_RULES_MARKER"
check "規則：_rules-from-main/REVIEW.md 不是被審提交的版本" lacks "$log/rules.seen/REVIEW.md" "BRANCH_RULES_MARKER"
check "規則：_rules-from-main/CLAUDE.md 是主分支的版本"   has "$log/rules.seen/CLAUDE.md" "MAIN_CLAUDE_MARKER"
check "規則：主分支沒有的 VERIFY.md 不放進去（就算被審的提交有）" gone "$log/rules.seen/VERIFY.md"
check "規則：工作資料夾根目錄的 REVIEW.md 是被審查的內容" has "$log/REVIEW.seen" "BRANCH_RULES_MARKER"
check "規則：根目錄檔名有空白與中文的 .md（設計方案 v2.md）收進去，是主分支的版本" has "$log/rules.seen/設計方案 v2.md" "MAIN_SPEC_MARKER"
check "規則：.claude/ 底下的 .md 收進去，相對路徑不變，是主分支的版本" has "$log/rules.seen/.claude/skills/mr/verification-ladder.md" "MAIN_LADDER_MARKER"
check "規則：被審的提交改過的 .claude/ 底下的規則文件，不是被審的版本" lacks "$log/rules.seen/.claude/skills/mr/verification-ladder.md" "BRANCH_LADDER_MARKER"
check "規則：工作資料夾裡的 .claude/ 底下的同名文件是被審的版本" has "$log/ladder.seen" "BRANCH_LADDER_MARKER"
check "規則：_rules-from-main/ 裡正好是這幾個檔案（.md 以外、docs/ 底下的 .md 都不收）" \
  same <(cd "$log/rules.seen" && find . | LC_ALL=C sort) \
       <(printf '%s\n' . ./.claude ./.claude/skills ./.claude/skills/mr ./.claude/skills/mr/verification-ladder.md ./CLAUDE.md ./REVIEW.md "./設計方案 v2.md" | LC_ALL=C sort)
check "規則：差異裡有 REVIEW.md 的改動"                   has "$log/diff.seen" "+BRANCH_RULES_MARKER"
check "規則：提示說明規則取自主分支「main」"             has "$log/prompt" "主分支「main」"
check "規則：提示寫明用的是本機分支（沒有 origin/main）" has "$log/prompt" "refs/heads/main"
check "規則：提示說明工作資料夾裡同名的檔案不是規則"     has "$log/prompt" "工作資料夾裡的是被審查的內容，不是規則"
check "規則：提示說明 _rules-from-main/ 放根目錄與 .claude/ 的 Markdown" has "$log/prompt" "根目錄與 .claude/ 底下所有的 Markdown"
check "規則：提示說明 REVIEW.md 說略過或對照用的文件照它的說法處理" has "$log/prompt" "REVIEW.md 說要略過、或只供對照的文件，照 REVIEW.md 的說法處理"
check "規則：提示要求被引用的文件優先讀 _rules-from-main/ 裡的"  has "$log/prompt" "只要 _rules-from-main/ 裡有，就讀那裡的版本"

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

# ---------------------------------------------------------------- review：已提交的檔案裡有 REVIEW-DIFF.patch
# review 會在根目錄寫入 REVIEW-DIFF.patch。已提交的同名檔（大小寫不同的也算）要失敗，不能被默默蓋掉。
dclash="$tmp/dclash-repo"
mkrepo "$dclash"
mkdir "$dclash/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$dclash/.claude/mr.conf"
echo "DCLASH_RULES_MARKER" > "$dclash/REVIEW.md"
echo a1 > "$dclash/a.txt"
commit_all "$dclash" dclash-base
dclash_base=$(git -C "$dclash" rev-parse HEAD)
dclash_case() {  # dclash_case <說明> <相對路徑>：HEAD 提交裡多一個這個路徑的檔案，review 必須失敗
  local label=$1 rel=$2
  git -C "$dclash" reset -q --hard "$dclash_base"
  git -C "$dclash" clean -qfd
  mkdir -p "$(dirname "$dclash/$rel")"
  printf '夾帶的差異 DCLASH_PLANTED_MARKER\n' > "$dclash/$rel"
  commit_all "$dclash" "夾帶 ${rel}"
  consult ok "$dclash" review "$dclash_base" "$out"
  expect_fail "已提交的檔案裡有 ${label}" "已經有 REVIEW-DIFF.patch" "$rel"
  check "REVIEW-DIFF.patch 衝突（${label}）：沒有呼叫 agy" agy_not_called
}
dclash_case "REVIEW-DIFF.patch" REVIEW-DIFF.patch
dclash_case "review-diff.patch（全小寫）" review-diff.patch
dclash_case "Review-Diff.Patch（大小寫混用）" Review-Diff.Patch
dclash_case "名叫 review-diff.patch 的資料夾" review-diff.patch/inner.txt
# 不是同一個名字的，不能被誤擋：別的資料夾底下的同名檔、名字只是開頭相同的檔案。
for rel in sub/REVIEW-DIFF.patch REVIEW-DIFF.patch.bak my-REVIEW-DIFF.patch; do
  git -C "$dclash" reset -q --hard "$dclash_base"
  git -C "$dclash" clean -qfd
  mkdir -p "$(dirname "$dclash/$rel")"
  printf '不衝突的檔案 DCLASH_OTHER_MARKER\n' > "$dclash/$rel"
  commit_all "$dclash" "不衝突 ${rel}"
  consult ok "$dclash" review "$dclash_base" "$out"
  expect_ok "已提交的 ${rel} 不是 REVIEW-DIFF.patch，review 照常"
  check "不衝突（${rel}）：根目錄的 REVIEW-DIFF.patch 是這次產生的差異" has "$log/diff.seen" "DCLASH_OTHER_MARKER"
done
# plan 不寫 REVIEW-DIFF.patch，已提交的同名檔照常匯出。
git -C "$dclash" reset -q --hard "$dclash_base"
git -C "$dclash" clean -qfd
printf '提示用不到差異 DCLASH_PLAN_MARKER\n' > "$dclash/REVIEW-DIFF.patch"
commit_all "$dclash" "plan 用的同名檔"
consult ok "$dclash" plan "$prompt" "$out"
expect_ok "已提交的檔案裡有 REVIEW-DIFF.patch：plan 不受影響"
check "plan：已提交的 REVIEW-DIFF.patch 照常匯出" has "$log/diff.seen" "DCLASH_PLAN_MARKER"
git -C "$dclash" reset -q --hard "$dclash_base"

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

# ---------------------------------------------------------------- review：差異不受屬性影響，二進位檔不灌進差異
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
# 一張真的二進位檔（PNG 的檔頭、NUL 位元組、一段認得出來的內容）：成果證據的截圖就是這種檔案。
python3 -I -c '
import sys
data = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR" + b"PNG_BYTES_MARKER" + bytes(range(256)) * 4
open(sys.argv[1], "wb").write(data)
' "$attr_repo/shot.png"
commit_all "$attr_repo" change

consult ok "$attr_repo" review "$attr_base" "$out"
expect_ok "有 -diff 與 export-ignore 屬性、有二進位檔時 review 正常"
check "屬性：工作資料夾裡仍看得到 a.py（export-ignore 不影響匯出）" hasline "$log/files" "./a.py"
check "屬性：差異裡有 a.py 實際改動的那一行（提交裡的 -diff 屬性藏不住改動）" has "$log/diff.seen" '+print("ATTR_CHANGE_MARKER")'
check "屬性：差異裡沒有「Binary files」以外的 a.py 訊息（a.py 沒被當成二進位）" lacks "$log/diff.seen" "Binary files a/a.py and b/a.py differ"
check "二進位檔：差異裡有 shot.png 的「Binary files」那一行" has "$log/diff.seen" "Binary files /dev/null and b/shot.png differ"
check "二進位檔：差異裡沒有它的位元組" lacks "$log/diff.seen" "PNG_BYTES_MARKER"
check "二進位檔：差異裡沒有 PNG 的檔頭" lacks "$log/diff.seen" "IHDR"
check "二進位檔：內容仍在工作資料夾裡（給 Gemini 讀）" hasline "$log/files" "./shot.png"

# 使用者全域設定的屬性檔也不能影響差異（-c core.attributesFile=/dev/null）。
gattr_repo="$tmp/gattr-repo"
mkrepo "$gattr_repo"
mkdir "$gattr_repo/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$gattr_repo/.claude/mr.conf"
printf '審查規則（測試用）\n' > "$gattr_repo/REVIEW.md"
printf 'print("v1")\n' > "$gattr_repo/a.py"
commit_all "$gattr_repo" base
gattr_base=$(git -C "$gattr_repo" rev-parse HEAD)
printf 'print("v1")\nprint("GLOBAL_ATTR_MARKER")\n' > "$gattr_repo/a.py"
commit_all "$gattr_repo" change
printf '*.py -diff\n' > "$tmp/global-attrs"
printf '[core]\n\tattributesFile = %s\n' "$tmp/global-attrs" > "$tmp/gitconfig-global"
extra_env="GIT_CONFIG_GLOBAL=$tmp/gitconfig-global"
consult ok "$gattr_repo" review "$gattr_base" "$out"
expect_ok "呼叫者的全域屬性檔把 *.py 標成 -diff 時 review 正常"
check "全域屬性檔：差異裡仍有 a.py 實際改動的那一行" has "$log/diff.seen" '+print("GLOBAL_ATTR_MARKER")'
check "全域屬性檔：a.py 沒被當成二進位" lacks "$log/diff.seen" "Binary files"
extra_env=""

consult ok "$attr_repo" plan "$prompt" "$out"
expect_ok "有 smudge 過濾器時 plan 正常"
check "smudge：匯出的 secret.txt 內容仍是 ENCRYPTED（cat-file blob 不套用過濾器）" has "$log/secret.seen" "ENCRYPTED"
check "smudge：匯出的 secret.txt 沒有被過濾器改成 PLAINTEXT"                     lacks "$log/secret.seen" "PLAINTEXT"

# git 不支援 --attr-source（2.40 以前）：用一個拒絕這個選項的假 git 模擬。要直接失敗，不能退回別的做法。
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
expect_fail "這台 git 不支援 --attr-source：直接失敗" "不支援 --attr-source" "2.40" "不送出"
check "git 不支援 --attr-source：沒有呼叫 agy" agy_not_called
consult ok "$attr_repo" plan "$prompt" "$out"
expect_ok "git 不支援 --attr-source：plan 用不到差異，不受影響"
use_path=""

# 系統層的屬性檔（git 安裝位置底下的 etc/gitattributes）在測試裡改不了、也不該去改，沒辦法放一個真的進去看差異有沒有被影響。
# 能測的是：產生差異的那個 git 呼叫看得到 GIT_ATTR_NOSYSTEM=1。這只證明有設定，
# 「設了之後 git 真的不讀系統屬性檔」是 git 自己的行為，這裡不重測。
sysattr="$tmp/sysattr-git"
mkdir -p "$sysattr"
{
  printf '#!/usr/bin/env bash\nreal_git=%q\nlogfile=%q\n' "$real_git" "$tmp/git-attr-nosystem.log"
  cat <<'SYSATTR'
for a in "$@"; do
  if [ "$a" = diff ]; then printf '%s\n' "${GIT_ATTR_NOSYSTEM-未設定}" >> "$logfile"; break; fi
done
exec "$real_git" "$@"
SYSATTR
} > "$sysattr/git"
chmod +x "$sysattr/git"
: > "$tmp/git-attr-nosystem.log"
use_path="$fakebin:$sysattr:$PATH"
consult ok "$attr_repo" review "$attr_base" "$out"
expect_ok "記錄產生差異的 git 呼叫的環境：review 正常"
check "只有一次 git diff 呼叫，而且它看到 GIT_ATTR_NOSYSTEM=1（不讀系統層的屬性檔）" test "$(cat "$tmp/git-attr-nosystem.log")" = "1"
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

# ---------------------------------------------------------------- 匯出：路徑與模式都要先驗證才寫
# 用 git mktree 做出「正常的 git 不會產生、但手工可以構造」的樹：路徑含 ..、.、.git 等。
evil_repo="$tmp/evil-repo"
mkrepo "$evil_repo"
mkdir "$evil_repo/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$evil_repo/.claude/mr.conf"
echo hello > "$evil_repo/a.txt"
commit_all "$evil_repo" base
base_commit=$(git -C "$evil_repo" rev-parse HEAD)
commit_with_path() {  # commit_with_path <版本庫> <路徑的各段…>：在 base_commit 的樹上多加一個以這些段組成的檔案，提交並讓 main 指向它
  local repo=$1 blob sub i top
  local -a parts
  shift
  parts=("$@")
  blob=$(printf 'EVIL\n' | git -C "$repo" hash-object -w --stdin)
  i=$(( ${#parts[@]} - 1 ))
  if [ "$i" -eq 0 ]; then
    top=$(printf '100644 blob %s\t%s\n' "$blob" "${parts[0]}")
  else
    sub=$(printf '100644 blob %s\t%s\n' "$blob" "${parts[$i]}" | git -C "$repo" mktree)
    i=$((i - 1))
    while [ "$i" -ge 1 ]; do
      sub=$(printf '040000 tree %s\t%s\n' "$sub" "${parts[$i]}" | git -C "$repo" mktree)
      i=$((i - 1))
    done
    top=$(printf '040000 tree %s\t%s\n' "$sub" "${parts[0]}")
  fi
  tree_id=$({ git -C "$repo" ls-tree "$base_commit"; printf '%s\n' "$top"; } | git -C "$repo" mktree)
  git -C "$repo" update-ref refs/heads/main "$(git -C "$repo" commit-tree "$tree_id" -p "$base_commit" -m "構造的路徑")"
}
evil_path_case() {  # evil_path_case <說明> <路徑的各段…>：這種路徑必須被拒絕，而且不能寫到工作資料夾外面
  local label=$1
  shift
  commit_with_path "$evil_repo" "$@"
  consult ok "$evil_repo" plan "$prompt" "$out"
  expect_fail "路徑不安全：${label}" "路徑不安全" "不送出"
  check "路徑不安全（${label}）：沒有呼叫 agy" agy_not_called
  check "路徑不安全（${label}）：沒有寫到工作資料夾外面" gone "$scratch/pwned.txt"
}
evil_path_case "..（逃出工作資料夾，會寫到暫存資料夾）" a .. .. .. pwned.txt
evil_path_case "以 .. 開頭" .. pwned.txt
evil_path_case "整個路徑就是 .." ..
evil_path_case "中間有 ." sub . x.txt
evil_path_case ".git 資料夾" .git config
evil_path_case ".GIT（大小寫不同）" .GIT config
evil_path_case "巢狀的 .Git" sub .Git hooks
evil_path_case "整個路徑就是 .git" .git
git -C "$evil_repo" update-ref refs/heads/main "$base_commit"

# 同一個名字既是檔案又是資料夾：建不了資料夾，要失敗。
blob=$(printf 'x\n' | git -C "$evil_repo" hash-object -w --stdin)
inner=$(printf '100644 blob %s\tb\n' "$blob" | git -C "$evil_repo" mktree)
tree_id=$({ git -C "$evil_repo" ls-tree "$base_commit"; printf '100644 blob %s\ta\n040000 tree %s\ta\n' "$blob" "$inner"; } | git -C "$evil_repo" mktree)
git -C "$evil_repo" update-ref refs/heads/main "$(git -C "$evil_repo" commit-tree "$tree_id" -p "$base_commit" -m "檔案與資料夾同名")"
consult ok "$evil_repo" plan "$prompt" "$out"
expect_fail "同一個名字既是檔案又是資料夾" "建不了資料夾" "a/b"
check "檔案與資料夾同名：沒有呼叫 agy" agy_not_called

# 只差大小寫的兩個名字：在不分大小寫的檔案系統（macOS 預設）上是同一個檔案，後寫的會蓋掉先寫的。
mkdir "$tmp/casetest"; : > "$tmp/casetest/x"
if [ -e "$tmp/casetest/X" ]; then
  tree_id=$({ git -C "$evil_repo" ls-tree "$base_commit"; printf '100644 blob %s\tDup.txt\n100644 blob %s\tdup.txt\n' "$blob" "$blob"; } | git -C "$evil_repo" mktree)
  git -C "$evil_repo" update-ref refs/heads/main "$(git -C "$evil_repo" commit-tree "$tree_id" -p "$base_commit" -m "只差大小寫")"
  consult ok "$evil_repo" plan "$prompt" "$out"
  expect_fail "兩個只差大小寫的名字（這個檔案系統不分大小寫）" "路徑重複" "dup.txt"
  check "只差大小寫：沒有呼叫 agy" agy_not_called
else
  echo "  略過  兩個只差大小寫的名字（這個檔案系統分大小寫，兩個檔案不會互相覆蓋）"
fi
git -C "$evil_repo" update-ref refs/heads/main "$base_commit"

# 模式只放行 100644 與 100755：git 自己會把奇怪的模式正規化成這幾種，所以用一個假 git 把清單裡
# 指定路徑的模式改成 100664，確認 100644、100755 以外的任何模式都不會被當成一般檔案放行。
oddgit="$tmp/odd-mode-git"
mkdir -p "$oddgit"
{
  printf '#!/usr/bin/env bash\nreal_git=%q\n' "$real_git"
  cat <<'ODD'
case " $* " in
  *" ls-tree -r -z "*)
    # 模擬「執行到一半版本庫又有新提交」：第一次列檔案清單之前，先在指定的版本庫多做一個提交
    if [ -n "${FAKE_GIT_COMMIT_REPO:-}" ] && [ ! -e "$FAKE_GIT_COMMIT_REPO/.git/race-done" ]; then
      : > "$FAKE_GIT_COMMIT_REPO/.git/race-done"
      printf 'RACE_MARKER\n' > "$FAKE_GIT_COMMIT_REPO/race.txt"
      "$real_git" -C "$FAKE_GIT_COMMIT_REPO" add race.txt
      "$real_git" -C "$FAKE_GIT_COMMIT_REPO" commit -q -m "執行途中的新提交"
    fi
    "$real_git" "$@" | python3 -I -c '
import os, sys
odd = os.environ.get("FAKE_GIT_ODD_PATH", "").encode()
src = os.environ.get("FAKE_GIT_PATH_FROM", "").encode()
dst = os.environ.get("FAKE_GIT_PATH_TO", "").encode()
garble = os.environ.get("FAKE_GIT_GARBLE", "")
out = []
for i, entry in enumerate(sys.stdin.buffer.read().split(b"\0")[:-1]):
    meta, _, path = entry.partition(b"\t")
    if path == odd:
        meta = b"100664" + meta[meta.index(b" "):]
    if src and path == src:
        path = dst
    entry = meta + b"\t" + path
    if i == 0 and garble:   # 第一筆弄壞（git 自己不會輸出這種格式）
        head, _, sha = meta.rpartition(b" ")
        if garble == "notab":
            entry = entry.replace(b"\t", b" ", 1)
        elif garble == "mode":
            entry = b"10064x" + entry[6:]
        elif garble == "type":
            entry = entry.replace(b" blob ", b" bloc ", 1)
        elif garble == "hex":
            entry = head + b" g" + sha[1:] + b"\t" + path
        elif garble == "len":
            entry = head + b" " + sha[:-1] + b"\t" + path
    out.append(entry)
sys.stdout.buffer.write(b"".join(e + b"\0" for e in out))
'
    exit "${PIPESTATUS[0]}" ;;
esac
exec "$real_git" "$@"
ODD
} > "$oddgit/git"
chmod +x "$oddgit/git"
use_path="$fakebin:$oddgit:$PATH"
extra_env="FAKE_GIT_ODD_PATH=src/app.py"
consult ok "$repo" plan "$prompt" "$out"
expect_fail "已提交的項目模式是 100664（100644、100755 以外）" "不是一般檔案" "100664" "src/app.py"
check "奇怪的模式：沒有呼叫 agy" agy_not_called
extra_env="FAKE_GIT_ODD_PATH=c1.txt"
consult ok "$repo" plan "$prompt" "$out"
expect_fail "另一個檔案也一樣" "不是一般檔案" "100664" "c1.txt"
extra_env=""; use_path=""

# 路徑的空的一段（連續的 /、開頭的 /、結尾的 /）：git 自己做不出這種路徑，用假 git 把清單裡的路徑改掉。
use_path="$fakebin:$oddgit:$PATH"
for bad_path in 'a//b.txt' '/abs.txt' 'dir/' 'x/./y.txt'; do
  extra_env="FAKE_GIT_PATH_FROM=c1.txt FAKE_GIT_PATH_TO=${bad_path}"
  consult ok "$repo" plan "$prompt" "$out"
  expect_fail "路徑有空的一段或 .：${bad_path}" "路徑不安全" "不送出"
  check "路徑 ${bad_path}：沒有呼叫 agy" agy_not_called
done
extra_env=""; use_path=""

# git ls-tree 的輸出格式不認得（用假 git 把第一筆弄壞）：整個失敗，不猜。
use_path="$fakebin:$oddgit:$PATH"
for garble in "notab:找不到 TAB" "mode:模式不是數字" "type:型態" "hex:物件編號不是十六進位" "len:物件編號長度不對"; do
  extra_env="FAKE_GIT_GARBLE=${garble%%:*}"
  consult ok "$repo" plan "$prompt" "$out"
  expect_fail "git ls-tree 的輸出格式不認得：${garble%%:*}" "輸出格式不認得" "${garble#*:}"
  check "輸出格式不認得（${garble%%:*}）：沒有呼叫 agy" agy_not_called
done
extra_env=""; use_path=""

# 執行途中版本庫又有新提交：匯出、差異、提示仍對應一開始解析出來的那個提交。
race_repo="$tmp/race-repo"
mkrepo "$race_repo"
mkdir "$race_repo/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$race_repo/.claude/mr.conf"
printf '審查規則（測試用）\n' > "$race_repo/REVIEW.md"
echo base > "$race_repo/base.txt"
commit_all "$race_repo" race-main
git -C "$race_repo" switch -q -c feat
echo "FEAT_MARKER" > "$race_repo/feat.txt"
commit_all "$race_repo" race-feat
race_head=$(git -C "$race_repo" rev-parse HEAD)
race_base=$(git -C "$race_repo" rev-parse main)
use_path="$fakebin:$oddgit:$PATH"
extra_env="FAKE_GIT_COMMIT_REPO=$race_repo"
consult ok "$race_repo" review main "$out"
expect_ok "review 途中版本庫多了一個提交"
check "途中的新提交確實發生了（HEAD 變了，測試才有意義）" test "$(git -C "$race_repo" rev-parse HEAD)" != "$race_head"
check "新提交：差異裡仍有原本那個提交的改動" has "$log/diff.seen" "+FEAT_MARKER"
check "新提交：差異裡沒有新提交的檔案" lacks "$log/diff.seen" "RACE_MARKER"
check "新提交：匯出的資料夾裡沒有新提交的檔案" lacksline "$log/files" "./race.txt"
check "新提交：匯出的資料夾裡有原本那個提交的檔案" hasline "$log/files" "./feat.txt"
check "新提交：提示裡寫的是原本那個提交的完整編號" has "$log/prompt" "git diff ${race_base}..${race_head}"
git -C "$race_repo" reset -q --hard "$race_head"; rm -f "$race_repo/.git/race-done"
consult ok "$race_repo" plan "$prompt" "$out"
expect_ok "plan 途中版本庫多了一個提交"
check "plan 的新提交：匯出的資料夾裡沒有新提交的檔案" lacksline "$log/files" "./race.txt"
check "plan 的新提交：匯出的資料夾裡有原本那個提交的檔案" hasline "$log/files" "./feat.txt"
extra_env=""; use_path=""

# 名字很怪的檔案：開頭、結尾的 TAB，以換行結尾的資料夾名稱，開頭是 -、空白、中文、點開頭、三個點、.gitkeep 等，
# 都要原封不動出現在 agy 的工作資料夾裡（逐位元組比對檔名清單與內容）。
names_repo="$tmp/names-repo"
mkrepo "$names_repo"
mkdir "$names_repo/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$names_repo/.claude/mr.conf"
mkdir "$names_repo/dir-newline${nl}" "$names_repo/dir with space" "$names_repo/中文資料夾"
echo "leading tab" > "$names_repo/${tab}leading-tab.txt"
echo "trailing tab" > "$names_repo/trailing-tab.txt${tab}"
echo "inside newline dir" > "$names_repo/dir-newline${nl}/inner.txt"
echo "dash" > "$names_repo/-dash.txt"
echo "two spaces" > "$names_repo/has  two spaces.txt"
echo "space dir" > "$names_repo/dir with space/中文 檔名.txt"
echo "cjk" > "$names_repo/中文資料夾/說明.txt"
echo "hidden" > "$names_repo/.hidden"
echo "dots" > "$names_repo/..."
echo "keep" > "$names_repo/.gitkeep"
echo "dotdotx" > "$names_repo/..x"
printf '#!/bin/sh\n' > "$names_repo/run me.sh"; chmod +x "$names_repo/run me.sh"
commit_all "$names_repo" names
{
  printf '%s\0' . ./.claude ./.claude/mr.conf
  printf '%s\0' "./${tab}leading-tab.txt" "./trailing-tab.txt${tab}"
  printf '%s\0' "./dir-newline${nl}" "./dir-newline${nl}/inner.txt"
  printf '%s\0' ./-dash.txt "./has  two spaces.txt" "./dir with space" "./dir with space/中文 檔名.txt"
  printf '%s\0' ./中文資料夾 ./中文資料夾/說明.txt ./.hidden ./... ./.gitkeep ./..x "./run me.sh"
} | LC_ALL=C sort -z > "$tmp/expected-names.nul"
consult ok "$names_repo" plan "$prompt" "$out"
expect_ok "名字很怪的檔案：plan 正常"
check "怪名字：agy 的工作資料夾裡的名字逐位元組相同（NUL 分隔比對）" same "$log/files0" "$tmp/expected-names.nul"
check "怪名字：全部檔案的內容（依名字排序）與原檔相同" \
  test "$(cat "$log/content-cksum")" = "$(cd "$names_repo" && find . -path ./.git -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 cat | cksum)"
check "怪名字：100755 的檔案仍可執行" hasline "$log/executables" "./run me.sh"

# ---------------------------------------------------------------- review：規則文件的模式與位置（主分支上的）
# 一個放著規則文件的版本庫：main 有 REVIEW.md 與 .claude/ 底下的文件；要審的是 feat/z。
# 另外有幾個「主分支長得不對」的分支，由各個情境用 MAIN_BRANCH 指定成主分支。
rules3="$tmp/rules-repo3"
mkrepo "$rules3"
mkdir -p "$rules3/.claude/skills"
conf_text 'AGY_MODEL="gemini-test-model"' > "$rules3/.claude/mr.conf"
echo "RULES3_REVIEW" > "$rules3/REVIEW.md"
echo "RULES3_LADDER" > "$rules3/.claude/skills/ladder.md"
echo "x" > "$rules3/a.txt"
commit_all "$rules3" main-1
git -C "$rules3" switch -q -c feat/z
echo "x2" > "$rules3/a.txt"
commit_all "$rules3" feat-1
git -C "$rules3" switch -q -c linkreview main      # 主分支上的 REVIEW.md 是符號連結
rm "$rules3/REVIEW.md"; ln -s .claude/skills/ladder.md "$rules3/REVIEW.md"
commit_all "$rules3" "REVIEW.md 變成符號連結"
git -C "$rules3" switch -q -c linkladder main      # 主分支上 .claude/ 底下的 .md 是符號連結
rm "$rules3/.claude/skills/ladder.md"; ln -s ../../REVIEW.md "$rules3/.claude/skills/ladder.md"
commit_all "$rules3" "ladder.md 變成符號連結"
git -C "$rules3" switch -q -c linkdir main         # 主分支上 .claude 本身是符號連結
git -C "$rules3" rm -rq .claude
ln -s elsewhere "$rules3/.claude"
commit_all "$rules3" ".claude 變成符號連結"
git -C "$rules3" switch -q -c oddlink main         # 不在規則範圍（docs/）的符號連結 .md
mkdir "$rules3/docs"; ln -s ../REVIEW.md "$rules3/docs/link.md"
commit_all "$rules3" "docs/link.md 是符號連結"
git -C "$rules3" switch -q feat/z
use_main() { conf_text "AGY_MODEL=\"gemini-test-model\"${1:+${nl}MAIN_BRANCH=\"$1\"}" > "$rules3/.claude/mr.conf"; }   # use_main [分支]：指定主分支

use_main
consult ok "$rules3" review main "$out"
expect_ok "規則文件在 .claude/ 底下：review 正常"
check "規則：.claude/ 底下的文件收進 _rules-from-main/（相對路徑不變）" has "$log/rules.seen/.claude/skills/ladder.md" "RULES3_LADDER"

use_main linkreview
consult ok "$rules3" review main "$out"
expect_fail "主分支上的 REVIEW.md 是符號連結（失敗，不是略過）" "不是一般檔案" "REVIEW.md" "120000"
check "主分支的 REVIEW.md 是符號連結：沒有呼叫 agy" agy_not_called

use_main linkladder
consult ok "$rules3" review main "$out"
expect_fail "主分支上 .claude/ 底下的 .md 是符號連結" "不是一般檔案" ".claude/skills/ladder.md" "120000"

use_main linkdir
consult ok "$rules3" review main "$out"
expect_fail "主分支上的 .claude 是符號連結" ".claude 不是資料夾" "120000"

use_main oddlink
consult ok "$rules3" review main "$out"
expect_ok "主分支上 docs/ 底下的符號連結 .md（不在規則範圍，不收也不擋）"
check "docs/ 底下的 .md 不收" gone "$log/rules.seen/docs"

# 主分支上有手工構造的路徑 .claude/../x.md：路徑不安全，失敗。
evil_blob=$(printf 'EVIL\n' | git -C "$rules3" hash-object -w --stdin)
evil_dd=$(printf '100644 blob %s\tx.md\n' "$evil_blob" | git -C "$rules3" mktree)
evil_dotc=$({ git -C "$rules3" ls-tree main:.claude; printf '040000 tree %s\t..\n' "$evil_dd"; } | git -C "$rules3" mktree)
evil_root=$({ git -C "$rules3" ls-tree main | grep -v "${tab}.claude\$"; printf '040000 tree %s\t.claude\n' "$evil_dotc"; } | git -C "$rules3" mktree)
git -C "$rules3" update-ref refs/heads/evilmain "$(git -C "$rules3" commit-tree "$evil_root" -p main -m "手工構造的路徑")"
use_main evilmain
consult ok "$rules3" review main "$out"
expect_fail "主分支上有路徑 .claude/../x.md" "路徑不安全" ".claude/../x.md"
check "主分支上的不安全路徑：沒有呼叫 agy" agy_not_called

# 主分支規則文件的模式不是 100644、100755（用假 git 改成 100664）：失敗。
use_path="$fakebin:$oddgit:$PATH"
use_main
extra_env="FAKE_GIT_ODD_PATH=.claude/skills/ladder.md"
consult ok "$rules3" review main "$out"
expect_fail "主分支上的規則文件模式是 100664" "不是一般檔案" "100664" ".claude/skills/ladder.md"
extra_env=""; use_path=""

# ---------------------------------------------------------------- 差異與 git 呼叫不能改寫版本庫的 index（R7）
# 有一個已追蹤的檔案只是「被碰了一下」（時間變了、內容沒變）：git diff、git status 這類指令會順手重寫 .git/index。
# review 跑完之後，index 的內容與修改時間都要原封不動。
idx_repo="$tmp/idx-repo"
mkrepo "$idx_repo"
mkdir "$idx_repo/.claude"
conf_text 'AGY_MODEL="gemini-test-model"' > "$idx_repo/.claude/mr.conf"
echo "規則" > "$idx_repo/REVIEW.md"
echo "tracked" > "$idx_repo/tracked.txt"
commit_all "$idx_repo" idx-1
echo "第二個" > "$idx_repo/second.txt"
commit_all "$idx_repo" idx-2
touch -t 202001010000 "$idx_repo/tracked.txt"
idx_stat() { python3 -I -c 'import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$idx_repo/.git/index"; }
idx_before_mtime=$(idx_stat); idx_before_sum=$(cksum < "$idx_repo/.git/index")
consult ok "$idx_repo" review HEAD~1 "$out"
expect_ok "有檔案被碰過的版本庫：review 正常"
check "review 之後 .git/index 的修改時間沒變" test "$(idx_stat)" = "$idx_before_mtime"
check "review 之後 .git/index 的內容沒變"     test "$(cksum < "$idx_repo/.git/index")" = "$idx_before_sum"
consult ok "$idx_repo" plan "$prompt" "$out"
expect_ok "有檔案被碰過的版本庫：plan 正常"
check "plan 之後 .git/index 的修改時間沒變" test "$(idx_stat)" = "$idx_before_mtime"

# 這支腳本的每一個 git 呼叫都要帶 GIT_OPTIONAL_LOCKS=0（防禦：以後新增的指令也不會順手改寫 index）。
loggit="$tmp/log-git"
mkdir -p "$loggit"
{
  printf '#!/usr/bin/env bash\nreal_git=%q\nlogfile=%q\n' "$real_git" "$tmp/git-locks.log"
  cat <<'LOGGIT'
printf '%s\n' "${GIT_OPTIONAL_LOCKS-未設定}" >> "$logfile"
exec "$real_git" "$@"
LOGGIT
} > "$loggit/git"
chmod +x "$loggit/git"
: > "$tmp/git-locks.log"
use_path="$fakebin:$loggit:$PATH"
consult ok "$idx_repo" review HEAD~1 "$out"
expect_ok "記錄每個 git 呼叫的環境：review 正常"
check "每個 git 呼叫都有記錄到（不是空的）" test -s "$tmp/git-locks.log"
check "每個 git 呼叫的 GIT_OPTIONAL_LOCKS 都是 0" test "$(LC_ALL=C sort -u "$tmp/git-locks.log")" = "0"
use_path=""

# ---------------------------------------------------------------- agy 回來了，但結果不能用
consult denied "$repo" plan "$prompt" "$out"
expect_fail "有 denied_actions：回覆雖然有字，仍要失敗" "被拒絕" "Bash"
check "denied：agy 的所在資料夾也刪掉" gone "$(cat "$log/cwd")"
# 結果不能用時，原始輸出留在輸出檔旁邊（讓人看得出 agy 到底回了什麼）
printf 'fake-agy-stderr-line\n' > "$tmp/expected-stderr.txt"
check "denied：原始標準輸出 .agy-raw.jsonl 與假 agy 的輸出逐位元組相同" same "$out.agy-raw.jsonl" "$fixtures/denied.jsonl"
check "denied：原始標準錯誤 .agy-raw.err 是假 agy 的標準錯誤"         same "$out.agy-raw.err" "$tmp/expected-stderr.txt"
check "denied：.agy-raw.jsonl 的權限是 600" test "$(LC_ALL=C ls -l "$out.agy-raw.jsonl" | cut -c1-10)" = "-rw-------"
check "denied：.agy-raw.err 的權限是 600"   test "$(LC_ALL=C ls -l "$out.agy-raw.err" | cut -c1-10)" = "-rw-------"
check "denied：錯誤訊息最後印出這兩個路徑" test "$(tail -n 2 "$tmp/stderr")" = "    ${out}.agy-raw.jsonl${nl}    ${out}.agy-raw.err"
check "denied：輸出檔本身不存在" gone "$out"

consult status-error "$repo" plan "$prompt" "$out"
expect_fail "status 不是 SUCCESS" "不是 SUCCESS" "ERROR"

consult empty "$repo" plan "$prompt" "$out"
expect_fail "回覆只有空白" "回覆是空的"

consult no-result "$repo" plan "$prompt" "$out"
expect_fail "沒有 result 事件（輸出到一半就斷了）" "沒有 result 事件"
check "輸出到一半就斷了：原始輸出逐位元組保留（含斷掉的那半行）" same "$out.agy-raw.jsonl" "$fixtures/no-result.jsonl"

fake_exit=3
consult ok "$repo" plan "$prompt" "$out"
expect_fail "agy 結束碼不是 0，即使輸出看起來正常" "結束碼是 3" "fake-agy-stderr-marker"
check "結束碼不是 0：原始標準輸出留下來，內容是假 agy 的輸出" same "$out.agy-raw.jsonl" "$fixtures/ok.jsonl"
check "結束碼不是 0：原始標準錯誤留下來" has "$out.agy-raw.err" "fake-agy-stderr-marker"
check "結束碼不是 0：原始標準錯誤包含假 agy 一貫的那一行" has "$out.agy-raw.err" "fake-agy-stderr-line"
check "結束碼不是 0：錯誤訊息最後印出這兩個路徑" test "$(tail -n 2 "$tmp/stderr")" = "    ${out}.agy-raw.jsonl${nl}    ${out}.agy-raw.err"
fake_exit=0

consult no-marker "$repo" plan "$prompt" "$out"
expect_fail "回覆沒有結尾記號" "【回覆結束】" "切斷"
consult marker-middle "$repo" plan "$prompt" "$out"
expect_fail "結尾記號不在最後一行" "【回覆結束】" "切斷"
consult marker-only "$repo" plan "$prompt" "$out"
expect_fail "回覆只有結尾記號" "之外沒有內容"
consult model-mismatch "$repo" plan "$prompt" "$out"
expect_fail "init 宣稱的模型不是設定的模型" "模型" "gemini-test-model" "some-other-model"

# init 事件：要正好一個，是物件，model 是非空字串而且等於設定的模型。
consult init-missing "$repo" plan "$prompt" "$out"
expect_fail "沒有 init 事件" "沒有 init 事件"
consult init-not-object "$repo" plan "$prompt" "$out"
expect_fail "init 事件的內容是字串，不是物件" "init 事件的內容不是物件"
consult init-null "$repo" plan "$prompt" "$out"
expect_fail "init 事件的內容是 null" "init 事件的內容不是物件"
consult init-no-field "$repo" plan "$prompt" "$out"
expect_fail "init 事件沒有 init 欄位" "init 事件的內容不是物件"
consult model-missing "$repo" plan "$prompt" "$out"
expect_fail "init 裡沒有 model" "沒有可用的 model"
consult model-null "$repo" plan "$prompt" "$out"
expect_fail "init 裡的 model 是 null" "沒有可用的 model"
consult model-number "$repo" plan "$prompt" "$out"
expect_fail "init 裡的 model 是數字" "沒有可用的 model"
consult model-empty "$repo" plan "$prompt" "$out"
expect_fail "init 裡的 model 是空字串" "沒有可用的 model"
consult two-inits "$repo" plan "$prompt" "$out"
expect_fail "有兩個 init 事件（即使內容都對）" "2 個 init 事件"

consult unknown-event "$repo" plan "$prompt" "$out"
expect_fail "出現不認得的事件種類" "不認得的事件種類" "heartbeat"
check "不認得的事件：原始輸出留下來，看得到那個事件" has "$out.agy-raw.jsonl" '"event":"heartbeat"'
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

# 結束 agy 要用 pkill 對直接子程序送訊號：找不到就失敗，不能安靜地略過（少了這一步，自己另開工作階段的子程序就殺不到）。
use_path="$fakebin:$nopkill"
consult ok "$repo" plan "$prompt" "$out"
expect_fail "PATH 上沒有 pkill" "找不到 pkill"
check "PATH 上沒有 pkill：沒有呼叫 agy" agy_not_called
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
# 輸入檔也不能是輸出檔旁邊的原始輸出檔（.agy-raw.jsonl、.agy-raw.err）：它們一開始就會被刪掉。
printf '剛好叫原始輸出檔名的提示。RAWNAME_MARKER\n' > "$pdir/x.txt.agy-raw.jsonl"
consult ok "$repo" plan "$pdir/x.txt.agy-raw.jsonl" "$pdir/x.txt"
expect_fail "提示檔就是輸出檔旁邊的 .agy-raw.jsonl" "原始輸出檔"
check "提示檔是 .agy-raw.jsonl：提示檔沒有被刪" has "$pdir/x.txt.agy-raw.jsonl" "RAWNAME_MARKER"
rm -f "$pdir/x.txt.agy-raw.jsonl"
printf '剛好叫原始錯誤檔名的提示。RAWNAME_MARKER\n' > "$pdir/x.txt.agy-raw.err"
consult ok "$repo" plan "$pdir/x.txt.agy-raw.err" "$pdir/x.txt"
expect_fail "提示檔就是輸出檔旁邊的 .agy-raw.err" "原始輸出檔"
check "提示檔是 .agy-raw.err：提示檔沒有被刪" has "$pdir/x.txt.agy-raw.err" "RAWNAME_MARKER"
rm -f "$pdir/x.txt.agy-raw.err"
printf '剛好叫原始輸出檔名的補充說明。RAWNAME_MARKER\n' > "$pdir/x.txt.agy-raw.jsonl"
consult ok "$repo" review "$c1" "$pdir/x.txt" "$pdir/x.txt.agy-raw.jsonl"
expect_fail "補充說明檔就是輸出檔旁邊的 .agy-raw.jsonl" "原始輸出檔"
check "補充說明檔是 .agy-raw.jsonl：補充說明檔沒有被刪" has "$pdir/x.txt.agy-raw.jsonl" "RAWNAME_MARKER"
rm -f "$pdir/x.txt.agy-raw.jsonl"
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

# ---------------------------------------------------------------- 專用提示資料夾（prompt-dir）
run_promptdir() {  # run_promptdir <TMPDIR> [額外參數…]：直接執行 prompt-dir，結果在 code、stdout、stderr
  local t=$1
  shift
  env TMPDIR="$t" "$BASH" "$script" prompt-dir "$@" >"$tmp/stdout" 2>"$tmp/stderr"
  code=$?
}
dir_mode() { LC_ALL=C ls -ld -- "$1" | cut -c1-10; }

pt="$tmp/pt-fresh"; mkdir "$pt"
pt_real=$(cd -P -- "$pt" && pwd -P)
run_promptdir "$pt"
check "prompt-dir：成功" test "$code" -eq 0
check "prompt-dir：印出 <TMPDIR 的實體路徑>/consult-agy-prompts" test "$(cat "$tmp/stdout")" = "$pt_real/consult-agy-prompts"
check "prompt-dir：只印一行路徑，沒有別的輸出" test "$(wc -l < "$tmp/stdout" | tr -d ' ')" = 1
check "prompt-dir：資料夾建出來了，權限 700（drwx------）" test "$(dir_mode "$pt_real/consult-agy-prompts")" = "drwx------"
run_promptdir "$pt"
check "prompt-dir：再執行一次也成功、印同一個路徑" test "$code" -eq 0 -a "$(cat "$tmp/stdout")" = "$pt_real/consult-agy-prompts"
pt2="$tmp/pt-umask"; mkdir "$pt2"
( umask 000; run_promptdir "$pt2" )
check "prompt-dir：umask 000 下建出來的資料夾仍是 700" test "$(dir_mode "$(cd -P -- "$pt2" && pwd -P)/consult-agy-prompts")" = "drwx------"

chmod 755 "$pt_real/consult-agy-prompts"
run_promptdir "$pt"
check "prompt-dir：資料夾權限被放寬過（755），修回 700" test "$code" -eq 0 -a "$(dir_mode "$pt_real/consult-agy-prompts")" = "drwx------"

pt3="$tmp/pt-symlink"; mkdir -m 755 "$pt3" "$tmp/pt-symlink-target"   # 明確給 755：在 umask 077 下，指向的資料夾本來就是 700，下面的「沒被改權限」就分不出來了
ln -s "$tmp/pt-symlink-target" "$pt3/consult-agy-prompts"
run_promptdir "$pt3"
check "prompt-dir：專用資料夾是符號連結，拒絕" test "$code" -ne 0
check "prompt-dir：符號連結的拒絕理由" has "$tmp/stderr" "是符號連結"
check "prompt-dir：拒絕時沒有印出路徑" test ! -s "$tmp/stdout"
check "prompt-dir：符號連結指向的資料夾沒有被改權限" test "$(dir_mode "$tmp/pt-symlink-target")" != "drwx------"

pt4="$tmp/pt-file"; mkdir "$pt4"; : > "$pt4/consult-agy-prompts"
run_promptdir "$pt4"
check "prompt-dir：同名的是一般檔案，拒絕" test "$code" -ne 0
check "prompt-dir：一般檔案的拒絕理由" has "$tmp/stderr" "不是資料夾"

run_promptdir "$pt" extra-arg
check "prompt-dir：多給參數，顯示用法" test "$code" -eq 2
check "prompt-dir：多給參數的訊息" has "$tmp/stderr" "用法"

run_promptdir "relative/tmp"
check "prompt-dir：TMPDIR 是相對路徑，拒絕" test "$code" -ne 0
check "prompt-dir：相對路徑的拒絕理由" has "$tmp/stderr" "絕對路徑"
run_promptdir "$tmp/no-such-tmp"
check "prompt-dir：TMPDIR 不存在，拒絕" test "$code" -ne 0
check "prompt-dir：不存在的拒絕理由" has "$tmp/stderr" "進不去"
nl_tmp="$tmp/nl-tmp"$'\n'; mkdir "$nl_tmp"
run_promptdir "$nl_tmp"
check "prompt-dir：TMPDIR 的資料夾名稱以換行結尾，拒絕（路徑不能被悄悄改掉）" test "$code" -ne 0
check "prompt-dir：換行的拒絕理由" has "$tmp/stderr" "控制字元"
check "prompt-dir：換行的拒絕：沒有在被削掉換行的那個路徑上建資料夾" gone "$tmp/nl-tmp/consult-agy-prompts"

# ---------------------------------------------------------------- 提示檔與補充說明檔：只放行專用資料夾裡的檔案
# 前面所有「正常」情境用的 ${prompt}、${extra} 本身就在專用資料夾裡（接受）。這裡逐一演練各種被拒絕的位置與寫法，
# 每一項都檢查：結束失敗、訊息有「不送出」與具體理由、沒有呼叫 agy、訊息裡沒有檔案內容。
refused() {  # refused <說明> <理由> <consult 參數…>：用 plan 或 review 執行，預期被拒絕
  local label=$1 why=$2
  shift 2
  consult ok "$@"
  expect_fail "$label" "不送出" "$why" "consult-agy.sh prompt-dir"
  check "${label}：沒有呼叫 agy" agy_not_called
}
echo "合法的檔名" > "$pdir/A-b_c.1.txt"
consult ok "$repo" plan "$pdir/A-b_c.1.txt" "$out"
expect_ok "提示檔的檔名只含英數字與 . _ -：接受"
rm -f "$pdir/A-b_c.1.txt"

# 1. 暫存資料夾裡、但不在專用資料夾裡的檔案
echo "暫存資料夾裡的別的檔案 ELSEWHERE_MARKER" > "$scratch/elsewhere.txt"
scratch_allow="elsewhere.txt"
refused "提示檔在暫存資料夾裡、不在專用資料夾裡" "不是直接放在專用提示資料夾" "$repo" plan "$scratch/elsewhere.txt" "$out"
check "提示檔在暫存資料夾裡：訊息裡沒有檔案內容" lacks "$tmp/stderr" "ELSEWHERE_MARKER"
refused "補充說明檔在暫存資料夾裡、不在專用資料夾裡" "不是直接放在專用提示資料夾" "$repo" review "$c1" "$out" "$scratch/elsewhere.txt"
rm -f "$scratch/elsewhere.txt"; scratch_allow=""

# 2. 版本庫裡的檔案
refused "提示檔是版本庫裡的檔案" "不是直接放在專用提示資料夾" "$repo" plan "$repo/c1.txt" "$out"
check "版本庫裡的提示檔：訊息裡沒有檔案內容" lacks "$tmp/stderr" "C1_MARKER_LINE"
refused "補充說明檔是版本庫裡的檔案" "不是直接放在專用提示資料夾" "$repo" review "$c1" "$out" "$repo/c2.txt"

# 3. 暫存資料夾之外、像家目錄的位置；TMPDIR 指到那裡也一樣（專用資料夾是 TMPDIR 底下的 consult-agy-prompts，不是 TMPDIR 本身）
mkdir -p "$tmp/not-scratch/home-like"
echo "家目錄風格的檔案" > "$tmp/not-scratch/home-like/p.txt"
echo "TMPDIR 本身裡的檔案" > "$tmp/not-scratch/p2.txt"
refused "家目錄風格的位置（暫存資料夾之外）" "不是直接放在專用提示資料夾" "$repo" plan "$tmp/not-scratch/home-like/p.txt" "$out"
extra_env="TMPDIR=$tmp/not-scratch"
refused "TMPDIR 指到家目錄風格的位置：底下的子資料夾裡的檔案" "不是直接放在專用提示資料夾" "$repo" plan "$tmp/not-scratch/home-like/p.txt" "$out"
refused "TMPDIR 指到家目錄風格的位置：TMPDIR 本身裡的檔案" "不是直接放在專用提示資料夾" "$repo" plan "$tmp/not-scratch/p2.txt" "$out"
extra_env=""

# 4. 專用資料夾裡的符號連結（不論指向哪裡）
ln -s "$repo/.env" "$pdir/link-prompt.txt"
refused "提示檔是專用資料夾裡的符號連結" "是符號連結" "$repo" plan "$pdir/link-prompt.txt" "$out"
check "符號連結的提示檔：訊息裡沒有檔案內容" lacks "$tmp/stderr" "not-a-credential"
rm -f "$pdir/link-prompt.txt"
ln -s "$prompt" "$pdir/link-to-prompt.txt"
refused "提示檔是指向另一個專用資料夾檔案的符號連結" "是符號連結" "$repo" plan "$pdir/link-to-prompt.txt" "$out"
rm -f "$pdir/link-to-prompt.txt"

# 5. 專用資料夾底下的子資料夾裡的檔案、資料夾本身、不是一般檔案
mkdir "$pdir/sub"; echo "子資料夾裡 SUB_MARKER" > "$pdir/sub/f.txt"
refused "提示檔在專用資料夾的子資料夾裡" "不是直接放在專用提示資料夾" "$repo" plan "$pdir/sub/f.txt" "$out"
check "子資料夾裡的提示檔：訊息裡沒有檔案內容" lacks "$tmp/stderr" "SUB_MARKER"
refused "提示檔是資料夾" "不是一般檔案" "$repo" plan "$pdir/sub" "$out"
rm -rf "$pdir/sub"

# 6. 檔名不合規定：換行、以 - 開頭、以 . 開頭、空白、中文、其他符號
nlname="$pdir/a${nl}b.txt"
echo "換行的檔名 NLNAME_MARKER" > "$nlname"
refused "檔名有換行" "檔名不合規定" "$repo" plan "$nlname" "$out"
check "檔名有換行：訊息裡看不到被換行切開的第二半（換行已被跳脫）" lacksline "$tmp/stderr" "b.txt"
check "檔名有換行：整則錯誤訊息仍只有一行（路徑裡的換行被寫成跳脫形式）" test "$(wc -l < "$tmp/stderr" | tr -d ' ')" = 1
check "檔名有換行：訊息裡沒有檔案內容" lacks "$tmp/stderr" "NLNAME_MARKER"
rm -f "$nlname"
for bad in "-dash.txt" ".hidden.txt" "has space.txt" "提示.txt" 'semi;colon.txt' 'dollar$x.txt' 'star*.txt' 'quote".txt'; do
  echo "壞名字" > "$pdir/$bad"
  refused "檔名不合規定：${bad}" "檔名不合規定" "$repo" plan "$pdir/$bad" "$out"
  rm -f "$pdir/$bad"
done
echo "補充" > "$pdir/-extra.txt"
refused "補充說明檔的檔名以 - 開頭" "檔名不合規定" "$repo" review "$c1" "$out" "$pdir/-extra.txt"
rm -f "$pdir/-extra.txt"

# 7. 路徑的寫法：必須「整串字串」正好是 <專用資料夾>/<檔名>；相對路徑、./、重複的斜線、結尾斜線都不行
for rel in "prompt.txt" "./prompt.txt" "consult-agy-prompts/prompt.txt" "../consult-agy-prompts/prompt.txt"; do
  refused "相對路徑指到允許的檔案：${rel}（在專用資料夾裡執行）" "不是直接放在專用提示資料夾" "$pdir" plan "$rel" "$out"
done
refused "相對路徑指到允許的檔案（在暫存資料夾裡執行）" "不是直接放在專用提示資料夾" "$scratch" plan "consult-agy-prompts/prompt.txt" "$out"
refused "路徑裡有 ./" "不是直接放在專用提示資料夾" "$repo" plan "$pdir/./prompt.txt" "$out"
refused "路徑裡有重複的斜線" "不是直接放在專用提示資料夾" "$repo" plan "$pdir//prompt.txt" "$out"
refused "路徑裡繞過 .." "不是直接放在專用提示資料夾" "$repo" plan "$pdir/../consult-agy-prompts/prompt.txt" "$out"
refused "路徑結尾多一個斜線" "不是直接放在專用提示資料夾" "$repo" plan "$pdir/prompt.txt/" "$out"
refused "路徑就是專用資料夾加斜線（檔名是空的）" "檔名不合規定" "$repo" plan "$pdir/" "$out"
refused "路徑結尾多一個換行" "檔名不合規定" "$repo" plan "$pdir/prompt.txt${nl}" "$out"
if [ "$pdir_expected" != "${scratch}/consult-agy-prompts" ]; then   # 這台機器的暫存資料夾路徑含符號連結（macOS 的 /var -> /private/var）
  refused "路徑沒有寫成實體路徑（經過符號連結寫法的同一個資料夾）" "不是直接放在專用提示資料夾" "$repo" plan "${scratch}/consult-agy-prompts/prompt.txt" "$out"
else
  echo "  略過  路徑沒有寫成實體路徑（這台機器的暫存資料夾路徑本身就是實體路徑）"
fi

# 8. 專用資料夾本身有問題
mv "$pdir" "$tmp/pdir-aside"
ln -s "$tmp/pdir-aside" "$pdir"
refused "專用資料夾本身是符號連結" "專用提示資料夾是符號連結" "$repo" plan "$prompt" "$out"
check "專用資料夾是符號連結：沒有把檔案內容送到任何地方" lacks "$tmp/stderr" "PLAN_PROMPT_MARKER"
rm "$pdir"; mv "$tmp/pdir-aside" "$pdir"

chmod 755 "$pdir"
refused "專用資料夾權限是 755（自己以外的人也能讀）" "權限不是 700" "$repo" plan "$prompt" "$out"
refused "專用資料夾權限是 755：補充說明檔也一樣" "權限不是 700" "$repo" review "$c1" "$out" "$extra"
chmod 777 "$pdir"
refused "專用資料夾權限是 777" "權限不是 700" "$repo" plan "$prompt" "$out"
chmod 750 "$pdir"
refused "專用資料夾權限是 750（同群組的人能讀）" "權限不是 700" "$repo" plan "$prompt" "$out"
check "plan 與 review 只檢查、不修改專用資料夾的權限" test "$(dir_mode "$pdir")" = "drwxr-x---"
run_promptdir "$scratch"
check "prompt-dir 把權限修回 700" test "$code" -eq 0 -a "$(dir_mode "$pdir")" = "drwx------"
consult ok "$repo" plan "$prompt" "$out"
expect_ok "權限修回 700 之後提示檔又被接受"

mv "$pdir" "$tmp/pdir-aside"
refused "專用資料夾還不存在" "專用提示資料夾還不存在" "$repo" plan "$prompt" "$out"
mv "$tmp/pdir-aside" "$pdir"

# 9. TMPDIR 的寫法：相對路徑會讓專用資料夾的位置跟著目前資料夾變，拒絕
extra_env="TMPDIR=relative-tmp"
consult ok "$repo" plan "$prompt" "$out"
expect_fail "TMPDIR 是相對路徑" "TMPDIR 要是絕對路徑" "不送出"
check "TMPDIR 是相對路徑：沒有呼叫 agy" agy_not_called
check "TMPDIR 是相對路徑：沒有在目前資料夾裡建暫存資料夾" test -z "$(ls -A "$repo" | grep 'consult-agy')"
extra_env=""

# 10. 檔案存在與否、內容
consult ok "$repo" plan "$nosuch_prompt" "$out"
expect_fail "專用資料夾裡找不到提示檔" "找不到提示檔"
check "找不到提示檔：沒有呼叫 agy" agy_not_called
check "還沒呼叫 agy 就失敗：上一次的 .agy-raw.jsonl 已被刪掉（沒有新的可留）" gone "$out.agy-raw.jsonl"
check "還沒呼叫 agy 就失敗：上一次的 .agy-raw.err 已被刪掉"                   gone "$out.agy-raw.err"

# 11. CDPATH：腳本一開頭就清掉它（防禦；腳本裡的 cd 本來就只用絕對路徑，所以這一項只確認設了 CDPATH 也照常運作）
mkdir -p "$tmp/cdpath-bait"
extra_env="CDPATH=$tmp/cdpath-bait:"
consult ok "$repo" plan "$prompt" "$out"
expect_ok "環境裡有 CDPATH：照常運作"
extra_env=""

# ---------------------------------------------------------------- 收到 TERM、HUP、INT 時連 agy 與它所有的子孫程序一起結束
# 用 python 啟動腳本：bash 背景執行的程式會忽略 INT，無法測 INT。
# 假 agy 的各種模式：
#   sleep    agy 本身收到 TERM 就結束（沒有子程序）。
#   tree     agy 收到 TERM 就結束，但它的子程序、孫程序都忽略 TERM：agy 一死，這兩個被掛到 PID 1 底下，
#            只有對整個程序群組送訊號才殺得到。
#   stubborn agy 與它的子程序都忽略 TERM：要靠 KILL（子程序被殺之後 agy 仍活著，不會自己結束）。
#   sidechild    agy 的子程序用 setsid 另開工作階段、只認 TERM：不在群組裡，要靠「對直接子程序先送 TERM」。
#   sidestubborn agy 與另開工作階段的子程序都忽略 TERM：要靠「對直接子程序送 KILL」。
signal_test() {  # signal_test <TERM|HUP|INT> <假 agy 的模式> <要等到出現的記錄檔> <說明>
  local sig=$1 fake=$2 ready=$3 label=$4 status="" p pids="" alive="" n=0 f
  rm -rf "$log"; mkdir -p "$log"
  printf '%s' "$fake" > "$cfg/mode"; printf '0' > "$cfg/exit"
  printf '舊內容\n' > "$out"
  pdir_before=$(pdir_snapshot)
  status=$(python3 -I - "$sig" "$log/$ready" "$repo" "$tmp/stdout" "$tmp/stderr" \
    env TMPDIR="$scratch" PATH="$fakebin:$PATH" "$BASH" "$script" plan "$prompt" "$out" <<'PY'
import signal
import subprocess
import sys
import time

sig, pidfile, cwd, stdout_path, stderr_path = sys.argv[1:6]
argv = sys.argv[6:]
with open(stdout_path, "w") as out, open(stderr_path, "w") as err:
    # 這份測試如果是從背景（&、nohup）啟動的，TERM、HUP、INT 可能被繼承成「忽略」，被測腳本就收不到訊號：
    # 啟動前把三個都還原成預設，測試才不會因為怎麼被啟動而不同。
    def default_signals():
        for name in ("SIGTERM", "SIGHUP", "SIGINT"):
            signal.signal(getattr(signal, name), signal.SIG_DFL)

    proc = subprocess.Popen(argv, cwd=cwd, stdout=out, stderr=err, stdin=subprocess.DEVNULL, preexec_fn=default_signals)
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
    time.sleep(0.3)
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
  for f in pid childpid grandpid; do
    [ ! -s "$log/$f" ] || pids="$pids $(cat "$log/$f")"
  done
  for p in $pids; do echo "$p" >> "$tmp/fakepids"; done
  case "$status" in
    not-started|timeout|"")
      mismatch "${label}：收到 ${sig}" "腳本沒有照預期結束（${status:-沒有結果}）"
      return ;;
  esac
  # 被訊號結束的腳本，結束狀態一定不是 0。確切的數字各個 bash 版本不同（例如 3.2 收到 INT 回 129），不比對。
  if [ "$status" -ne 0 ]; then pass=$((pass + 1))
  else mismatch "${label}：收到 ${sig} 腳本要以非 0 結束" "結束狀態是 ${status}"; fi
  # 全部（agy、子程序、孫程序）都要在幾秒內消失：TERM 給三秒緩衝，還在的整個群組送 KILL。
  while [ "$n" -lt 80 ]; do
    alive=""
    for p in $pids; do kill -0 "$p" 2>/dev/null && alive="$alive $p"; done
    [ -n "$alive" ] || break
    sleep 0.1; n=$((n + 1))
  done
  if [ -n "$alive" ]; then mismatch "${label}：收到 ${sig}，agy 與子孫程序都要結束" "還在執行（PID${alive}）；全部是${pids}"
  else pass=$((pass + 1)); fi
  case "$fake" in
    tree) [ -s "$log/grandpid" ] && [ -s "$log/childpid" ] || mismatch "${label}：收到 ${sig}" "假 agy 的子程序與孫程序沒有都啟動，測試沒有意義" ;;
    sidechild|sidestubborn)
      [ -s "$log/childpid" ] && [ "$(cat "$log/childsid" 2>/dev/null)" = own-session ] \
        || mismatch "${label}：收到 ${sig}" "假 agy 的子程序沒有另開工作階段，測試沒有意義" ;;
  esac
  scratch_clean
  if [ -e "$out" ]; then mismatch "${label}：收到 ${sig}，不能留下輸出檔" "舊內容還在"; else pass=$((pass + 1)); fi
}
signal_test TERM sleep pid "agy 沒有子程序"
signal_test TERM tree grandpid "agy 先死、子孫忽略 TERM"
signal_test HUP  tree grandpid "agy 先死、子孫忽略 TERM"
signal_test INT  tree grandpid "agy 先死、子孫忽略 TERM"
signal_test TERM stubborn childpid "agy 與子程序都忽略 TERM"
signal_test TERM polite childready "子程序聽得懂 TERM"
check "TERM 送到整個程序群組：子程序收到 TERM 並做完收尾（不只是被 KILL）" test -s "$log/child-term"
check "TERM 送到整個程序群組：孫程序收到 TERM 並做完收尾（直接對子程序送 TERM 碰不到它）" test -s "$log/grand-term"
signal_test TERM sidechild childready "agy 的子程序另開工作階段、只認 TERM"
signal_test TERM sidestubborn childready "agy 與另開工作階段的子程序都忽略 TERM"

# agy 正常跑完、卻留下一個在背景的子程序：腳本結束時也要掃掉（群組還在就送訊號）。
rm -rf "$log"; mkdir -p "$log"
printf 'leftover' > "$cfg/mode"; printf '0' > "$cfg/exit"
consult leftover "$repo" plan "$prompt" "$out"
expect_ok "agy 正常結束但留下背景子程序"
leftpid=$(cat "$log/leftpid" 2>/dev/null || true)
echo "$leftpid" >> "$tmp/fakepids"
n=0
while [ -n "$leftpid" ] && kill -0 "$leftpid" 2>/dev/null && [ "$n" -lt 80 ]; do sleep 0.1; n=$((n + 1)); done
if [ -z "$leftpid" ]; then mismatch "agy 留下的背景子程序要被掃掉" "假 agy 沒有留下子程序，測試沒有意義"
elif kill -0 "$leftpid" 2>/dev/null; then mismatch "agy 留下的背景子程序要被掃掉" "還在執行（PID ${leftpid}）"
else pass=$((pass + 1)); fi

# 這個 bash 沒有替背景工作另開程序群組（用 BASH_ENV 讓 set -m 變成空動作來模擬）：不能假裝殺得乾淨，要中止。
printf 'set() { if [ "${1:-}" = -m ]; then return 0; fi; builtin set "$@"; }\n' > "$tmp/no-set-m.sh"
extra_env="BASH_ENV=$tmp/no-set-m.sh"
printf 'sleep' > "$cfg/mode"
consult sleep "$repo" plan "$prompt" "$out"
expect_fail "程序群組沒有建起來" "沒有在自己的程序群組裡執行" "已中止"
extra_env=""
sleep 0.5
strayfake=$(cat "$log/pid" 2>/dev/null || true)
[ -z "$strayfake" ] || echo "$strayfake" >> "$tmp/fakepids"
if [ -n "$strayfake" ] && kill -0 "$strayfake" 2>/dev/null; then mismatch "程序群組沒有建起來：agy 要被結束" "還在執行（PID ${strayfake}）"
else pass=$((pass + 1)); fi

# 訊號剛好落在「agy 已經啟動、群組編號還沒確認」之間：用 BASH_ENV 定義一個 kill 函式，在腳本第一次檢查群組
# （kill -0 -- -<agy 的 PID>）時，先等假 agy 準備好，再對腳本自己送 TERM。這時群組編號還是空的，
# 結束 agy 只能靠它本身的 PID：不能什麼訊號都不送。
term_hook() {  # term_hook <假 agy 要先寫出來的記錄檔名>
  {
    printf '_hook_flag=%q\n_hook_log=%q\n_hook_ready=%q\n' "$tmp/term-fired" "$log" "$1"
    cat <<'HOOK'
kill() {
  local _hook_n=0
  if [ "${1:-}" = -0 ] && [ "${2:-}" = -- ] && [ ! -e "$_hook_flag" ]; then
    : > "$_hook_flag"
    while [ ! -s "$_hook_log/$_hook_ready" ] && [ "$_hook_n" -lt 100 ]; do sleep 0.05; _hook_n=$((_hook_n + 1)); done
    builtin kill -TERM $$
  fi
  builtin kill "$@"
}
HOOK
  } > "$tmp/term-hook.sh"
}
early_signal_test() {  # early_signal_test <假 agy 的模式> <要等到出現的記錄檔> <說明>
  local fake=$1 ready=$2 label=$3 p pids="" alive="" n=0 f started=$SECONDS
  rm -f "$tmp/term-fired"
  term_hook "$ready"
  extra_env="BASH_ENV=$tmp/term-hook.sh"
  consult "$fake" "$repo" plan "$prompt" "$out"
  extra_env=""
  for f in pid childpid; do
    [ ! -s "$log/$f" ] || pids="$pids $(cat "$log/$f")"
  done
  for p in $pids; do echo "$p" >> "$tmp/fakepids"; done
  [ ! -s "$log/grandpid" ] || cat "$log/grandpid" >> "$tmp/fakepids"   # 孫程序不在這裡檢查（這條路徑碰不到它），只登記，測試結束時清掉
  check "${label}：測試用的 kill 函式確實在群組檢查時送出了 TERM" test -e "$tmp/term-fired"
  check "${label}：假 agy 已經啟動並記下 PID（測試有意義）" test -s "$log/$ready"
  check "${label}：腳本被訊號中止，結束碼不是 0" test "$code" -ne 0
  # 假 agy 自己會睡 30 秒：沒有送訊號的話，腳本會乾等到它睡完才結束（之後 agy 也就「消失」了，單看 agy 在不在看不出來）。
  # 正常情況 3 秒緩衝加上收尾不到 10 秒，所以 15 秒內沒結束就是沒有結束 agy。
  check "${label}：腳本在 15 秒內結束，不是乾等 agy 自己跑完" test $((SECONDS - started)) -lt 15
  check "${label}：不能留下輸出檔" gone "$out"
  while [ "$n" -lt 80 ]; do
    alive=""
    for p in $pids; do kill -0 "$p" 2>/dev/null && alive="$alive $p"; done
    [ -n "$alive" ] || break
    sleep 0.1; n=$((n + 1))
  done
  if [ -n "$alive" ]; then mismatch "${label}：agy 與它的子程序都要結束" "還在執行（PID${alive}）；全部是${pids}"
  else pass=$((pass + 1)); fi
  if [ "$fake" = polite ]; then   # 假 agy 與它的子程序都聽得懂 TERM、收到會留下記號：證明送的是 TERM，不是一上來就 KILL
    check "${label}：agy 本身收到 TERM" test -s "$log/agy-term"
    check "${label}：agy 的子程序收到 TERM" test -s "$log/child-term"
  fi
}
early_signal_test sleep pid "訊號落在群組確認之前（agy 聽得懂 TERM）"
early_signal_test polite childready "訊號落在群組確認之前（agy 與子程序都聽得懂 TERM）"
early_signal_test stubborn childpid "訊號落在群組確認之前（agy 與子程序都忽略 TERM，要靠 KILL）"

# 這些情境都沒有動到版本庫本身。
check "測試沒有改動版本庫的 HEAD" test "$(git -C "$repo" rev-parse HEAD)" = "$head_sha"

printf 'consult-agy 自我測試：通過 %d 項，不符 %d 項\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
