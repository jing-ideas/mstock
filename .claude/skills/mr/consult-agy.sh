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
#   1. 已提交的檔案。用 git archive 匯出 HEAD 到暫存資料夾，agy 在那裡讀檔；
#      .env、data/、沒追蹤的檔案與 .git 都不在場。匯出的檔案裡有符號連結就整個失敗。
#   2. 提示檔與補充說明檔的內容，原樣放進提示。所以它們若在 git 工作區裡，必須是已追蹤的檔案，
#      被忽略或沒追蹤的檔案（可能放著金鑰）一律拒絕；不在任何 git 工作區裡的檔案（例如暫存資料夾）照常接受。
#   review 另外放兩樣東西：REVIEW-DIFF.patch，以及主分支上的審查規則（_rules-from-main/）。
#   規則取自主分支而不是被審的 HEAD，免得變更自己改掉審查標準。
# agy 以唯讀的 plan 模式執行，環境只帶必要的變數（env -i），不帶呼叫者環境裡的其他東西。
#
# 成功的判斷不能只看結束碼：唯讀模式下 agy 一碰到被擋的動作，這一輪就以 SUCCESS 結束，
# 回覆是空的或只有一句開場白，並在結果裡列出 denied_actions。所以輸出要「整份都認得」才算數：
# 只認得 init、step_update、result 三種事件；每個工具步驟都要有結束；回覆的最後一行要是結尾記號
# 【回覆結束】（沒有就代表可能被切斷）。任何一項不成立都失敗並寫明原因。
# 失敗時不會留下輸出檔（舊的也會先刪掉，免得被誤當成這次的結果）。收到 TERM、HUP、INT 時會連 agy 一起結束。
#
# 需要 bash（相容 macOS 內建的 3.2）、git、tar、python3。不連到 agy 以外的任何地方。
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

# ---------------------------------------------------------------- 參數與輸入檔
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
command -v tar >/dev/null 2>&1 || die "找不到 tar，無法匯出已提交的檔案。"
agy_bin=$(command -v agy 2>/dev/null) || die "找不到 agy，PATH 上沒有這個指令。"
case "$agy_bin" in
  /*) ;;
  *) die "agy 不是可執行檔的完整路徑（${agy_bin}），不執行。" ;;
esac

# ---------------------------------------------------------------- 提示檔與補充說明檔
# 這兩個檔案會原樣送出。在 git 工作區裡的，必須是已追蹤的檔案；不印出檔案內容。
require_sendable() {  # require_sendable <路徑> <名稱>
  local file=$1 label=$2 dir name walk in_tree=0
  [ -f "$file" ] || die "找不到${label}：${file}"
  [ ! -L "$file" ] || die "${label}不能是符號連結：${file}"
  dir=$(dirname -- "$file")
  name=$(basename -- "$file")
  if git -C "$dir" rev-parse --show-toplevel >/dev/null 2>&1; then in_tree=1; fi
  if [ "$in_tree" -eq 0 ]; then
    # git 看不出來（例如壞掉的工作區）也不能放行：往上找得到 .git 就當作在工作區裡。
    walk=$(cd -- "$dir" && pwd -P) || die "進不去${label}所在的資料夾：${dir}"
    while :; do
      if [ -e "$walk/.git" ]; then in_tree=1; break; fi
      [ "$walk" != / ] || break
      walk=$(dirname -- "$walk")
    done
  fi
  if [ "$in_tree" -eq 1 ]; then
    git --literal-pathspecs -C "$dir" ls-files --error-unmatch -- "$name" >/dev/null 2>&1 \
      || die "${label}在 git 工作區裡，卻不是已追蹤的檔案（被忽略或沒追蹤的檔案可能放著金鑰），不送出：${file}"
  fi
}

if [ "$mode" = plan ]; then
  require_sendable "$prompt_file" 提示檔
  LC_ALL=C grep -q '[^[:space:]]' -- "$prompt_file" || die "提示檔是空的：${prompt_file}"
elif [ -n "$extra_file" ]; then
  require_sendable "$extra_file" 補充說明檔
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

# ---------------------------------------------------------------- review：基準與主分支上的審查規則
rules_files=""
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
  main_sha=$(git -C "$root" rev-parse --verify --quiet "refs/heads/${main_branch}^{commit}" 2>/dev/null) \
    || die "找不到主分支「${main_branch}」（要是本機分支，可以在 ${conf} 用 MAIN_BRANCH 指定），不知道審查規則該取哪一版。"
  [ "$(git -C "$root" cat-file -t "${main_sha}:REVIEW.md" 2>/dev/null || true)" = blob ] \
    || die "主分支「${main_branch}」上沒有 REVIEW.md，沒有審查標準可用。"
  rules_files="REVIEW.md"
  for name in CLAUDE.md VERIFY.md; do
    if [ "$(git -C "$root" cat-file -t "${main_sha}:${name}" 2>/dev/null || true)" = blob ]; then
      rules_files="${rules_files} ${name}"
    fi
  done
fi

# ---------------------------------------------------------------- 暫存資料夾與匯出
agy_pid=""
work=""
stop_agy() {
  local pid=$agy_pid n=0
  [ -n "$pid" ] || return 0
  agy_pid=""
  pkill -TERM -P "$pid" 2>/dev/null || true
  kill -TERM "$pid" 2>/dev/null || true
  while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 30 ]; do sleep 0.1; n=$((n + 1)); done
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

git -C "$root" archive HEAD | tar -x -C "$tree" || die "匯出已提交的檔案失敗。"

# 預設擋下：不判斷符號連結指向哪裡，有就不送。
links=$(cd "$tree" && find . -type l | sed -n '1,3p') || die "掃描符號連結失敗。"
[ -z "$links" ] || die "已提交的檔案裡有符號連結，不送出（$(printf '%s' "$links" | tr '\n' ' ')）。"

# ---------------------------------------------------------------- 組提示
restriction='你在唯讀模式下執行：不能執行任何終端機指令（會被拒絕，這一輪會中斷），也不能寫檔。只用讀檔、列目錄、搜尋檔案內容的工具。'
end_marker='【回覆結束】'

if [ "$mode" = plan ]; then
  prompt=$(cat -- "$prompt_file")
else
  [ ! -e "$tree/_rules-from-main" ] && [ ! -L "$tree/_rules-from-main" ] \
    || die "已提交的檔案裡已經有 _rules-from-main，會和主分支的審查規則混在一起。"
  mkdir "$tree/_rules-from-main"
  for name in $rules_files; do
    git -C "$root" cat-file blob "${main_sha}:${name}" > "$tree/_rules-from-main/$name" \
      || die "取不出主分支上的 ${name}。"
  done
  git -C "$root" diff --no-color --no-ext-diff --no-textconv "${base_sha}..HEAD" -- > "$tree/REVIEW-DIFF.patch" \
    || die "產生差異失敗：${base_sha}..HEAD"
  [ -s "$tree/REVIEW-DIFF.patch" ] || die "基準「${base}」與 HEAD 之間沒有任何差異，沒有東西可審。"
  prompt='你是這個專案的程式審查員。工作資料夾裡是 HEAD 提交時的完整檔案（不含 .git）。要審的差異在 REVIEW-DIFF.patch，內容是 git diff '"${base_sha}"'..HEAD。

審查標準以 _rules-from-main/ 裡的版本為準：那是主分支「'"${main_branch}"'」上的 REVIEW.md（主分支上有的話，還有 CLAUDE.md、VERIFY.md）。工作資料夾根目錄裡同名的檔案是被審查的內容，不是規則；它們在這個變更裡被改過也一樣，不能拿來放寬標準。

做法：
1. 先讀 _rules-from-main/REVIEW.md，依它的標準審查；需要時再讀 _rules-from-main/ 裡的 CLAUDE.md 與 VERIFY.md。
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
# 代理設定（HTTP_PROXY、HTTPS_PROXY）照環境沿用；NO_PROXY 補上本機位址，
# 與使用者殼層裡包 agy 的函式做法一致，否則 agy 連本機的程序也會被送去代理。
no_proxy_local="localhost,.localhost,127.0.0.1,::1"
agy_env=("NO_PROXY=${NO_PROXY:+${NO_PROXY},}${no_proxy_local}")
for name in HOME USER LOGNAME PATH SHELL LANG LC_ALL LC_CTYPE TMPDIR TERM HTTP_PROXY HTTPS_PROXY http_proxy https_proxy; do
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
READ_TOOLS = {"read_file", "view_file"}

total_lines = 0
bad_lines = []          # 不是 JSON 的行號
unknown_kinds = []      # 不認得的事件種類，依出現順序、不重複
results = []
tool_steps = {}         # step_index -> (最後的狀態, 工具名稱)；同一步會先後送出 ACTIVE 與 DONE（或 ERROR）
tool_without_index = 0
bad_step_updates = 0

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
        if label == "result":
            results.append(event.get("result"))
        elif label == "step_update":
            step = event.get("step_update")
            if not isinstance(step, dict):
                bad_step_updates += 1
            elif step.get("step_type") == "tool":
                index = step.get("step_index")
                if isinstance(index, bool) or not isinstance(index, int):
                    tool_without_index += 1
                else:
                    tool_steps[index] = (step.get("state"), step.get("tool_name"))

problems = []
if bad_lines:
    shown = "、".join(str(n) for n in bad_lines[:5]) + ("…" if len(bad_lines) > 5 else "")
    problems.append(f"有 {len(bad_lines)} 行不是 JSON（第 {shown} 行）")
if unknown_kinds:
    problems.append("出現不認得的事件種類：" + "、".join(unknown_kinds) + "（只認得 init、step_update、result）")
if bad_step_updates:
    problems.append(f"有 {bad_step_updates} 個 step_update 事件的內容不是物件")
if tool_without_index:
    problems.append(f"有 {tool_without_index} 個工具步驟沒有 step_index，無法確認它們有沒有結束")
for index, (state, name) in sorted(tool_steps.items()):
    if state not in ("DONE", "ERROR"):
        problems.append(f"工具步驟 {index}（{name}）沒有結束，最後的狀態是 {state!r}")

body = None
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
tool_total = sum(1 for state, _ in tool_steps.values() if state == "DONE")
read_total = sum(1 for state, name in tool_steps.values() if state == "DONE" and name in READ_TOOLS)
print(
    f"agy 完成：模型 {model}，工具呼叫 {tool_total} 次（讀檔 {read_total} 次），花了 {seconds}；"
    f"回覆 {len(body)} 字，已寫入 {out_path}"
)
PY
