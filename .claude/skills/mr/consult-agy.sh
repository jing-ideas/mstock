#!/usr/bin/env bash
# consult-agy.sh：請外部模型（agy）在唯讀模式下出方案或審查一段提交範圍，把回覆寫成文字檔。
#
# 用法（在版本庫裡任何位置執行，作用在目前的 HEAD）：
#   consult-agy.sh plan   <提示檔> <輸出檔>
#   consult-agy.sh review <基準提交> <輸出檔> [補充說明檔]
#
# 設定：.claude/mr.conf 的 AGY_MODEL（必填）、MAIN_BRANCH（review 用，沒設就是 main）。
# 環境變數 AGY_TIMEOUT 是 agy 的時限，單位秒，預設 1800。
#
# 送出去的內容：
#   1. 提交裡存的原始內容。逐一用 git ls-tree 列出 HEAD 的每個項目、git cat-file blob 寫出內容，
#      不用 git archive：這樣 .gitattributes 的 export-ignore、export-subst、smudge 過濾器都不會作用，
#      送出去的一定是 git 物件資料庫裡的原始位元組。提交裡有符號連結或子模組就整個失敗（看不出內容）。
#   2. 提示檔與補充說明檔的內容，原樣放進提示。這兩個檔案只能放在系統的暫存資料夾
#      （${TMPDIR:-/tmp} 或 /tmp 的實體路徑）底下，而且不能在任何 git 版本庫裡
#      （裸版本庫、獨立 gitdir 也算）：這是白名單式的檢查，只放行明確認得的位置，
#      其他一律拒絕，不去判斷檔案有沒有被追蹤、有沒有被忽略。版本庫裡的檔案一律不能當提示檔，
#      要給 Gemini 看版本庫的內容，讓它在工作資料夾裡自己讀。
#   review 另外放兩樣東西：REVIEW-DIFF.patch，以及主分支上的審查規則（_rules-from-main/，
#   主分支根目錄下所有的 *.md，不只 REVIEW.md）。規則取自主分支而不是被審的 HEAD，
#   免得變更自己改掉審查標準；主分支優先用 refs/remotes/origin/<MAIN_BRANCH>，沒有才用本機分支。
# agy 以唯讀的 plan 模式執行，環境只帶必要的變數（env -i），不帶呼叫者環境裡的其他東西。
#
# 成功的判斷不能只看結束碼：唯讀模式下 agy 一碰到被擋的動作，這一輪就以 SUCCESS 結束，
# 回覆是空的或只有一句開場白，並在結果裡列出 denied_actions。所以輸出要「整份都認得」才算數：
# 只認得 init、step_update、result 三種事件；step_update 的 step_type 只認得
# user_input、agent_response、tool，state 只認得 ACTIVE、DONE、ERROR；每個步驟都要有結束
# （工具步驟可以停在 DONE 或 ERROR，其他種類必須停在 DONE）；init 宣稱的模型要是設定的模型；
# 回覆的最後一行要是結尾記號【回覆結束】（沒有就代表可能被切斷）。任何一項不成立都失敗並寫明原因。
# 失敗時不會留下輸出檔（舊的也會先刪掉，免得被誤當成這次的結果）。收到 TERM、HUP、INT 時會連 agy
# 跟它的子程序一起結束（先送 TERM，給一點時間，還在就送 KILL）。
#
# 需要 bash（相容 macOS 內建的 3.2）、git、python3。不連到 agy 以外的任何地方。
set -euo pipefail

die() { printf '錯誤：%s\n' "$*" >&2; exit 1; }

usage() {
  {
    echo "用法："
    echo "  consult-agy.sh plan   <提示檔> <輸出檔>"
    echo "  consult-agy.sh review <基準提交> <輸出檔> [補充說明檔]"
  } >&2
  exit 2
}

# ---------------------------------------------------------------- 參數與輸出檔
mode=${1:-}
case "$mode" in
  plan)   [ "$#" -eq 3 ] || usage ;;
  review) [ "$#" -eq 3 ] || [ "$#" -eq 4 ] || usage ;;
  *)      usage ;;
esac
second=$2
outfile=$3
extra_file=${4:-}

[ -n "$outfile" ] || die "輸出檔的路徑是空的。"
if [ "$mode" = plan ]; then
  [ -n "$second" ] || die "提示檔的路徑是空的。"
fi
if [ "$#" -eq 4 ]; then
  [ -n "$extra_file" ] || die "補充說明檔的路徑是空的。"
fi

outdir=$(dirname -- "$outfile")
[ -d "$outdir" ] || die "輸出檔所在的資料夾不存在：${outdir}"
[ ! -d "$outfile" ] || die "輸出檔是資料夾：${outfile}"

# 輸出檔不能就是輸入檔，否則下一步刪舊輸出時會把輸入一起刪掉。
prompt_file=""
if [ "$mode" = plan ]; then
  prompt_file=$second
  [ ! "$outfile" -ef "$prompt_file" ] || die "輸出檔不能就是提示檔，否則提示會被覆蓋：${outfile}"
elif [ -n "$extra_file" ]; then
  [ ! "$outfile" -ef "$extra_file" ] || die "輸出檔不能就是補充說明檔：${outfile}"
fi

# 從這裡開始，輸出檔只會是這一次的結果：先刪掉舊的，之後任何一步失敗都不會留下上一次的內容。
rm -f -- "$outfile"

# ---------------------------------------------------------------- 工具
command -v git >/dev/null 2>&1 || die "找不到 git。"
command -v python3 >/dev/null 2>&1 || die "找不到 python3，無法解析 agy 的輸出。"
agy_bin=$(command -v agy 2>/dev/null) || die "找不到 agy，PATH 上沒有這個指令。"
case "$agy_bin" in
  /*) ;;
  *) die "agy 不是可執行檔的完整路徑（${agy_bin}），不執行。" ;;
esac

# ---------------------------------------------------------------- 暫存資料夾
# 先建暫存資料夾、掛好清理動作：後面不管哪一步失敗，agy（與它的子程序）都會被結束，暫存資料夾都會被刪掉。
agy_pid=""
work=""
stop_agy() {
  local pid=$agy_pid n=0
  [ -n "$pid" ] || return 0
  agy_pid=""
  pkill -TERM -P "$pid" 2>/dev/null || true
  kill -TERM "$pid" 2>/dev/null || true
  while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 30 ]; do sleep 0.1; n=$((n + 1)); done
  pkill -KILL -P "$pid" 2>/dev/null || true   # TERM 殺不掉時，連子程序也要送 KILL，不能只殺 agy 本身
  kill -KILL "$pid" 2>/dev/null || true
  { wait "$pid"; } 2>/dev/null || true   # 被訊號結束的背景程式，bash 會印一行「Terminated」，不需要
  return 0
}
# 結束時（成功、失敗、被中斷）先結束 agy，再刪暫存資料夾。bash 被 TERM、HUP、INT 結束時也會執行 EXIT 的 trap
# （wait 會馬上被打斷），所以不另外攔這三個訊號；自我測試會實際送訊號確認。
cleanup() { stop_agy; [ -z "$work" ] || rm -rf -- "$work"; }
trap cleanup EXIT
work=$(mktemp -d "${TMPDIR:-/tmp}/consult-agy.XXXXXX") || die "建不了暫存資料夾。"
tree="$work/tree"      # agy 的工作資料夾，只放匯出的檔案
stream="$work/agy.out" # agy 的標準輸出，放在 tree 外面，agy 讀不到
errlog="$work/agy.err"
mkdir "$tree"

# ---------------------------------------------------------------- 提示檔與補充說明檔：只放行明確認得的位置
# 這兩個檔案會原樣送出，所以只接受「在系統暫存資料夾底下，而且不在任何 git 版本庫裡」的檔案；
# 其他一律拒絕（不去判斷有沒有被追蹤、有沒有被忽略——已追蹤但工作區有未提交修改、只 git add 過、
# skip-worktree、裸版本庫、工作區外的任意檔案都會被這個規則擋下）。
require_in_scratch() {  # require_in_scratch <路徑> <名稱>
  local file=$1 label=$2 dir real_dir cand_base real_base ok=0
  [ -f "$file" ] || die "找不到${label}：${file}"
  [ ! -L "$file" ] || die "${label}不能是符號連結，不送出：${file}"
  dir=$(dirname -- "$file")
  real_dir=$(cd -P -- "$dir" 2>/dev/null && pwd -P) || die "進不去${label}所在的資料夾：${dir}"
  for cand_base in "${TMPDIR:-/tmp}" /tmp; do
    real_base=$(cd -P -- "$cand_base" 2>/dev/null && pwd -P) || continue
    case "$real_dir" in
      "$real_base"|"$real_base"/*) ok=1; break ;;
    esac
  done
  [ "$ok" -eq 1 ] || die "${label}不在暫存資料夾裡，不送出：${file}（提示檔與補充說明檔要放在 \${TMPDIR:-/tmp} 這類系統暫存資料夾底下；版本庫裡的檔案不能當提示檔，要給 Gemini 看版本庫的內容，讓它在工作資料夾裡自己讀）"
  if git -C "$real_dir" rev-parse --git-dir >/dev/null 2>&1; then
    die "${label}所在的資料夾在 git 版本庫裡（含裸版本庫），不送出：${file}"
  fi
}

if [ "$mode" = plan ]; then
  require_in_scratch "$prompt_file" 提示檔
  LC_ALL=C grep -q '[^[:space:]]' -- "$prompt_file" || die "提示檔是空的：${prompt_file}"
elif [ -n "$extra_file" ]; then
  require_in_scratch "$extra_file" 補充說明檔
fi

# ---------------------------------------------------------------- 版本庫與設定
root=$(git rev-parse --show-toplevel 2>/dev/null) || die "這裡不在 git 版本庫裡，沒有可以匯出的已提交檔案。"
git -C "$root" rev-parse --verify --quiet 'HEAD^{commit}' >/dev/null 2>&1 \
  || die "版本庫還沒有任何提交，沒有可以匯出的內容。"

conf="$root/.claude/mr.conf"
[ -f "$conf" ] || die "找不到 ${conf}，讀不到 AGY_MODEL。"
[ -r "$conf" ] || die "沒有讀取 ${conf} 的權限。"
# 另起一個 bash -eu 去讀設定：設定檔中途有一行出錯就整個失敗，不會被當成沒事。
# 只取 AGY_MODEL 與 MAIN_BRANCH，設定檔裡的其他變數不會蓋掉這支腳本的變數；環境裡原有的值不算數。
conf_out=$("$BASH" -eu -c '
unset AGY_MODEL MAIN_BRANCH
. "$1" >/dev/null
case "${AGY_MODEL:-}${MAIN_BRANCH:-}" in *[[:cntrl:]]*) exit 1 ;; esac
printf "%s\n%s\n" "${AGY_MODEL:-}" "${MAIN_BRANCH:-}"
' _ "$conf" 2>/dev/null) \
  || die "讀取 ${conf} 失敗：設定檔執行到一半出錯、有語法錯誤，或值裡有換行等控制字元。可以自己執行 bash -eu -c '. .claude/mr.conf' 看哪一行出錯。"
model=$(printf '%s\n' "$conf_out" | sed -n 1p)
main_branch=$(printf '%s\n' "$conf_out" | sed -n 2p)

case "$model" in
  [A-Za-z0-9]*) ;;
  *) die "${conf} 沒有設定 AGY_MODEL，或它是空的、開頭不是英數字。" ;;
esac
case "$model" in
  *[!A-Za-z0-9._:/@-]*) die "${conf} 的 AGY_MODEL 含有不允許的字元：只能用英數字與 . _ : / @ -" ;;
esac

agy_timeout=${AGY_TIMEOUT:-1800}
case "$agy_timeout" in
  ''|*[!0-9]*|0|0[0-9]*) die "AGY_TIMEOUT 要是正整數（秒），現在是「${agy_timeout}」。" ;;
esac

# ---------------------------------------------------------------- review：基準、主分支，以及它根目錄下的 *.md
rules_names="$work/rules-names.nul"   # NUL 分隔的檔名清單；檔名可能含空白與中文，不能用字串接起來處理
: > "$rules_names"
main_ref_label=""
if [ "$mode" = review ]; then
  base=$second
  # 後面接了 ^{commit}，所以長得像選項的基準也只會被當成提交名稱去解析，解不出來就失敗。
  base_sha=$(git -C "$root" rev-parse --verify --quiet "${base}^{commit}" 2>/dev/null) \
    || die "基準「${base}」不是有效的提交。"
  git -C "$root" merge-base --is-ancestor "$base_sha" HEAD \
    || die "基準「${base}」不是目前 HEAD 的祖先，兩者之間的差異不是一段提交範圍。"

  main_branch=${main_branch:-main}
  case "$main_branch" in
    [A-Za-z0-9]*) ;;
    *) die "${conf} 的 MAIN_BRANCH 開頭不是英數字：「${main_branch}」" ;;
  esac
  case "$main_branch" in
    *[!A-Za-z0-9._/-]*) die "${conf} 的 MAIN_BRANCH 含有不允許的字元：「${main_branch}」" ;;
  esac
  # 主分支優先用遠端追蹤分支（refs/remotes/origin/<分支>），沒有才用本機分支；提示裡會寫明用的是哪一個。
  main_ref="refs/remotes/origin/${main_branch}"
  main_sha=$(git -C "$root" rev-parse --verify --quiet "${main_ref}^{commit}" 2>/dev/null) || {
    main_ref="refs/heads/${main_branch}"
    main_sha=$(git -C "$root" rev-parse --verify --quiet "${main_ref}^{commit}" 2>/dev/null) \
      || die "找不到主分支「${main_branch}」（找過 refs/remotes/origin/${main_branch} 與 refs/heads/${main_branch}；要是本機分支，可以在 ${conf} 用 MAIN_BRANCH 指定），不知道審查規則該取哪一版。"
  }
  main_ref_label=$main_ref

  main_root="$work/main-root.nul"
  git -C "$root" ls-tree -z "$main_sha" -- > "$main_root" \
    || die "列出主分支「${main_branch}」（${main_ref_label}）的根目錄失敗。"
  found_review=0
  while IFS=$'\t' read -r -d '' meta name; do
    objtype=${meta#* }; objtype=${objtype%% *}   # meta 是「<mode> <type> <sha>」
    case "$name" in
      *.md)
        [ "$objtype" = blob ] || continue
        printf '%s\0' "$name" >> "$rules_names"
        [ "$name" != REVIEW.md ] || found_review=1
        ;;
    esac
  done < "$main_root"
  [ "$found_review" -eq 1 ] \
    || die "主分支「${main_branch}」（${main_ref_label}）上沒有 REVIEW.md，沒有審查標準可用。"
fi

# ---------------------------------------------------------------- 匯出：逐檔寫出提交裡存的原始內容
# 不用 git archive：這樣 .gitattributes 的 export-ignore、export-subst 都不會作用，一定是原始位元組。
listing="$work/ls-tree.nul"
git -C "$root" ls-tree -r -z HEAD > "$listing" || die "列出 HEAD 的檔案清單失敗。"
while IFS=$'\t' read -r -d '' meta path; do
  entry_mode=${meta%% *}
  sha=${meta##* }
  case "$entry_mode" in
    120000) die "已提交的檔案裡有符號連結，不送出：${path}" ;;
    160000) die "已提交的內容含子模組，不支援：${path}" ;;
  esac
  dest="$tree/$path"
  mkdir -p -- "$(dirname -- "$dest")"
  git -C "$root" cat-file blob "$sha" > "$dest" || die "匯出 ${path} 失敗。"
  [ "$entry_mode" != 100755 ] || chmod -- +x "$dest"   # macOS 內建的 chmod 不認得「mode 在前、-- 在後」的寫法
done < "$listing"

# ---------------------------------------------------------------- 組提示
restriction='你在唯讀模式下執行：不能執行任何終端機指令（會被拒絕，這一輪會中斷），也不能寫檔。只用讀檔、列目錄、搜尋檔案內容的工具。'
end_marker='【回覆結束】'

if [ "$mode" = plan ]; then
  prompt=$(cat -- "$prompt_file")
else
  [ ! -e "$tree/_rules-from-main" ] && [ ! -L "$tree/_rules-from-main" ] \
    || die "已提交的檔案裡已經有 _rules-from-main，會和主分支的審查規則混在一起。"
  mkdir "$tree/_rules-from-main"
  while IFS= read -r -d '' name; do
    git -C "$root" cat-file blob "${main_sha}:${name}" > "$tree/_rules-from-main/$name" \
      || die "取不出主分支「${main_branch}」（${main_ref_label}）上的 ${name}。"
  done < "$rules_names"

  # 差異只看內容本身：-c core.attributesFile=/dev/null 不理會呼叫者個人設定的全域屬性檔；
  # --text 讓 -diff 屬性標成二進位也照樣產生文字差異；--no-textconv 不套用轉換過的內容。
  # --attr-source 指向空樹（這台 git 支援的話）：.gitattributes 本身也不讀，更乾淨。
  attr_source_opt=""
  attr_probe_err=$(LC_ALL=C git -C "$root" --attr-source=4b825dc642cb6eb9a060e54bf8d69288fbee4904 \
    diff --quiet -- 2>&1 >/dev/null) || true
  if ! printf '%s' "$attr_probe_err" | grep -qi 'attr-source'; then
    attr_source_opt='--attr-source=4b825dc642cb6eb9a060e54bf8d69288fbee4904'
  fi
  diff_opts=(-C "$root" -c core.attributesFile=/dev/null)
  [ -z "$attr_source_opt" ] || diff_opts+=("$attr_source_opt")
  git "${diff_opts[@]}" diff --text --no-color --no-ext-diff --no-textconv "${base_sha}..HEAD" -- \
    > "$tree/REVIEW-DIFF.patch" || die "產生差異失敗：${base_sha}..HEAD"
  [ -s "$tree/REVIEW-DIFF.patch" ] || die "基準「${base}」與 HEAD 之間沒有任何差異，沒有東西可審。"

  prompt='你是這個專案的程式審查員。工作資料夾裡是 HEAD 提交時的完整檔案（不含 .git）。要審的差異在 REVIEW-DIFF.patch，內容是 git diff '"${base_sha}"'..HEAD。

審查標準以 _rules-from-main/ 裡的版本為準：那是主分支「'"${main_branch}"'」（'"${main_ref_label}"'）根目錄下所有的 *.md，包括 REVIEW.md，以及它們引用的其他文件（例如設計方案）。工作資料夾根目錄裡同名的檔案是被審查的內容，不是規則；它們在這個變更裡被改過也一樣，不能拿來放寬標準。

做法：
1. 先讀 _rules-from-main/REVIEW.md，依它的標準審查；需要時再讀 _rules-from-main/ 裡的其他 *.md。
2. 只審 REVIEW-DIFF.patch 裡的變更。需要脈絡時可以讀其他檔案，但差異以外的問題只能歸為「既有問題」。
3. 每個發現都要附：檔案與行號、在什麼輸入或情境下會出錯、嚴重度（重要／小問題／既有問題）、屬於 REVIEW.md 的哪一類。不接受只從命名猜測的發現。
4. 回覆的第一句先寫發現的數量；沒有發現就直說「沒有發現」。
5. 不要回報純風格問題。'
  if [ -n "$extra_file" ]; then
    prompt="${prompt}"$'\n\n'"補充說明："$'\n'"$(cat -- "$extra_file")"
  fi
fi
prompt="${prompt}"$'\n\n'"${restriction}"$'\n\n'"回覆的最後一行只寫${end_marker}"

# ---------------------------------------------------------------- 執行 agy
# 環境只帶必要的變數（有值才帶）；呼叫者環境裡的其他變數（金鑰、OLDPWD…）一律不給 agy。
# 代理設定（HTTP_PROXY、HTTPS_PROXY 與小寫版本、ALL_PROXY）照環境沿用；agy 不一定認哪一種大小寫，
# 兩種都傳。NO_PROXY／no_proxy 先把呼叫者原有的大寫、小寫值合併，再補上本機位址，兩種大小寫都設成
# 同樣的合併結果，免得只設了小寫 no_proxy 卻被忽略——與使用者殼層裡包 agy 的函式做法一致，
# 否則 agy 連本機的程序也會被送去代理。
no_proxy_local="localhost,.localhost,127.0.0.1,::1"
no_proxy_combo=""
for value in "${NO_PROXY:-}" "${no_proxy:-}"; do
  [ -z "$value" ] || no_proxy_combo="${no_proxy_combo:+${no_proxy_combo},}${value}"
done
no_proxy_combo="${no_proxy_combo:+${no_proxy_combo},}${no_proxy_local}"
agy_env=("NO_PROXY=${no_proxy_combo}" "no_proxy=${no_proxy_combo}")
for name in HOME USER LOGNAME PATH SHELL LANG LC_ALL LC_CTYPE TMPDIR TERM \
            HTTP_PROXY HTTPS_PROXY http_proxy https_proxy ALL_PROXY all_proxy; do
  value=${!name:-}
  if [ -n "$value" ]; then agy_env+=("${name}=${value}"); fi
done

# 放在背景再 wait：收到 TERM、HUP、INT 時 wait 會馬上被打斷，EXIT 的 trap 才來得及先結束 agy 再清理暫存資料夾。
agy_code=0
( cd "$tree" && exec env -i "${agy_env[@]}" "$agy_bin" -p "$prompt" --model "$model" --mode plan --output-format stream-json \
    --print-timeout "${agy_timeout}s" ) </dev/null >"$stream" 2>"$errlog" &
agy_pid=$!
{ wait "$agy_pid"; } 2>/dev/null || agy_code=$?
agy_pid=""

if [ "$agy_code" -ne 0 ]; then
  {
    printf '錯誤：agy 的結束碼是 %s，不是 0。\n' "$agy_code"
    if [ -s "$errlog" ]; then
      echo "  agy 的錯誤輸出（最後 5 行）："
      tail -n 5 "$errlog" | cut -c1-200 | sed 's/^/    /'
    fi
  } >&2
  exit 1
fi

# ---------------------------------------------------------------- 解析輸出，成功才寫輸出檔
python3 -I - "$stream" "$outfile" "$model" "$end_marker" <<'PY'
import json
import sys

stream_path, out_path, model, marker = sys.argv[1:5]
KNOWN_EVENTS = ("init", "step_update", "result")
KNOWN_STEP_TYPES = ("user_input", "agent_response", "tool")
KNOWN_STATES = ("ACTIVE", "DONE", "ERROR")
READ_TOOLS = {"read_file", "view_file"}

total_lines = 0
bad_lines = []           # 不是 JSON 的行號
unknown_kinds = []       # 不認得的事件種類，依出現順序、不重複
bad_step_updates = 0     # step_update 的內容不是物件
bad_step_type = []       # 不認得的 step_type，依出現順序、不重複
bad_state = []           # 不認得的 state，依出現順序、不重複
no_index = 0             # 缺 step_index 的步驟
# step_index -> [step_type, state, tool_name]；同一步會先後送出 ACTIVE、DONE（或 ERROR），以最後一次為準。
steps = {}
results = []
init_model = None

with open(stream_path, encoding="utf-8", errors="replace") as handle:
    for number, raw in enumerate(handle, 1):
        if not raw.strip():
            continue
        total_lines += 1
        try:
            event = json.loads(raw)
        except ValueError:
            bad_lines.append(number)
            continue
        if not isinstance(event, dict):
            label = "（不是物件）"
        else:
            kind = event.get("event")
            label = kind if isinstance(kind, str) else "（沒有 event 欄位）"
        if label not in KNOWN_EVENTS:
            if label[:40] not in unknown_kinds:
                unknown_kinds.append(label[:40])
            continue
        if label == "init":
            init = event.get("init")
            if isinstance(init, dict) and "model" in init:
                init_model = init.get("model")
        elif label == "result":
            results.append(event.get("result"))
        elif label == "step_update":
            step = event.get("step_update")
            if not isinstance(step, dict):
                bad_step_updates += 1
                continue
            step_type = step.get("step_type")
            state = step.get("state")
            index = step.get("step_index")
            if step_type not in KNOWN_STEP_TYPES:
                text = step_type if isinstance(step_type, str) else repr(step_type)
                if text[:40] not in bad_step_type:
                    bad_step_type.append(text[:40])
                continue
            if state not in KNOWN_STATES:
                text = state if isinstance(state, str) else repr(state)
                if text[:40] not in bad_state:
                    bad_state.append(text[:40])
                continue
            if isinstance(index, bool) or not isinstance(index, int):
                no_index += 1
                continue
            steps[index] = [step_type, state, step.get("tool_name")]

problems = []
if bad_lines:
    shown = "、".join(str(n) for n in bad_lines[:5]) + ("…" if len(bad_lines) > 5 else "")
    problems.append(f"有 {len(bad_lines)} 行不是 JSON（第 {shown} 行）")
if unknown_kinds:
    problems.append("出現不認得的事件種類：" + "、".join(unknown_kinds) + "（只認得 init、step_update、result）")
if bad_step_updates:
    problems.append(f"有 {bad_step_updates} 個 step_update 事件的內容不是物件")
if bad_step_type:
    problems.append("出現不認得的 step_type：" + "、".join(bad_step_type) + "（只認得 user_input、agent_response、tool）")
if bad_state:
    problems.append("出現不認得的 state：" + "、".join(bad_state) + "（只認得 ACTIVE、DONE、ERROR）")
if no_index:
    problems.append(f"有 {no_index} 個步驟沒有 step_index，無法確認它有沒有結束")
for index, (step_type, state, _tool_name) in sorted(steps.items()):
    allowed_final = ("DONE", "ERROR") if step_type == "tool" else ("DONE",)
    if state not in allowed_final:
        problems.append(f"步驟 {index}（{step_type}）沒有正常結束，最後的狀態是 {state!r}")

if init_model is not None and init_model != model:
    problems.append(f"init 事件宣稱的模型是 {init_model!r}，不是設定的 {model!r}")

body = None
result = None
if not results:
    problems.append(f"沒有 result 事件，輸出可能到一半就斷了（共 {total_lines} 行）")
elif len(results) > 1:
    problems.append(f"有 {len(results)} 個 result 事件，只該有一個")
elif not isinstance(results[0], dict):
    problems.append("result 事件裡沒有可用的 result 內容")
else:
    result = results[0]

    status = result.get("status")
    if status != "SUCCESS":
        problems.append(f"status 是 {status!r}，不是 SUCCESS")

    denied = result.get("denied_actions")
    if denied:
        items = denied if isinstance(denied, list) else [denied]
        names = []
        for item in items:
            if isinstance(item, dict):
                label = str(item.get("display_name") or item.get("action") or "未知的動作")
                action = item.get("action")
                names.append(f"{label}（{action}）" if action and action != label else label)
            else:
                names.append(str(item))
        problems.append(
            "有動作被拒絕：" + "、".join(names) + "。唯讀模式下 agy 碰到被擋的動作，這一輪會中斷，回覆不完整"
        )

    response = result.get("response")
    if not isinstance(response, str) or not response.strip():
        problems.append("回覆是空的（result.response 沒有內容）")
    else:
        lines = response.rstrip().splitlines()
        if lines[-1].strip() != marker:
            problems.append(f"回覆的最後一行不是「{marker}」，可能到一半就被切斷了")
        else:
            body = "\n".join(lines[:-1]).rstrip()
            if not body.strip():
                problems.append(f"回覆除了「{marker}」之外沒有內容")

if problems:
    print("錯誤：agy 有回應，但結果不能用：", file=sys.stderr)
    for problem in problems:
        print(f"  - {problem}", file=sys.stderr)
    sys.exit(1)

try:
    with open(out_path, "w", encoding="utf-8") as handle:
        handle.write(body + "\n")
except OSError as error:
    print(f"錯誤：寫不進輸出檔 {out_path}：{error.strerror}", file=sys.stderr)
    sys.exit(1)

duration = result.get("duration_seconds")
if isinstance(duration, (int, float)) and not isinstance(duration, bool):
    seconds = f"{duration:.1f} 秒"
else:
    seconds = "時間不明"
# 這裡一定印設定的 model：init_model 若存在，前面已經確認過等於 model，不會是別的值。
tool_total = sum(1 for step_type, state, _name in steps.values() if step_type == "tool" and state == "DONE")
read_total = sum(
    1 for step_type, state, name in steps.values() if step_type == "tool" and state == "DONE" and name in READ_TOOLS
)
print(
    f"agy 完成：模型 {model}，工具呼叫 {tool_total} 次（讀檔 {read_total} 次），花了 {seconds}；"
    f"回覆 {len(body)} 字，已寫入 {out_path}"
)
PY
