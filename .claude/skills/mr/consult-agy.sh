#!/usr/bin/env bash
# consult-agy.sh：請外部模型（agy）在唯讀模式下出方案或審查一段提交範圍，把回覆寫成文字檔。
#
# 用法（在版本庫裡任何位置執行，作用在目前的 HEAD）：
#   consult-agy.sh plan   <提示檔> <輸出檔>
#   consult-agy.sh review <基準提交> <輸出檔> [補充說明檔]
#
# 設定：.claude/mr.conf 的 AGY_MODEL（必填）。環境變數 AGY_TIMEOUT 是 agy 的時限，單位秒，預設 1800。
#
# 送出去的內容：只有「已提交」的檔案。用 git archive 匯出 HEAD 到暫存資料夾，agy 在那裡讀檔；
# .env、data/、沒追蹤的檔案與 .git 都不在場。agy 以唯讀的 plan 模式執行。
#
# 成功的判斷不能只看結束碼：唯讀模式下 agy 一碰到被擋的動作，這一輪就以 SUCCESS 結束，
# 回覆是空的或只有一句開場白，並在結果裡列出 denied_actions。所以要逐項檢查，
# 任何一項不成立都失敗並寫明原因。失敗時不會留下輸出檔（舊的也會先刪掉，免得被誤當成這次的結果）。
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

outdir=$(dirname "$outfile")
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
rm -f "$outfile"

if [ "$mode" = plan ]; then
  [ -f "$prompt_file" ] || die "找不到提示檔：${prompt_file}"
  LC_ALL=C grep -q '[^[:space:]]' "$prompt_file" || die "提示檔是空的：${prompt_file}"
elif [ -n "$extra_file" ]; then
  [ -f "$extra_file" ] || die "找不到補充說明檔：${extra_file}"
fi

# ---------------------------------------------------------------- 1. 版本庫、設定、工具
root=$(git rev-parse --show-toplevel 2>/dev/null) || die "這裡不在 git 版本庫裡，沒有可以匯出的已提交檔案。"
git -C "$root" rev-parse --verify --quiet 'HEAD^{commit}' >/dev/null 2>&1 \
  || die "版本庫還沒有任何提交，沒有可以匯出的內容。"

conf="$root/.claude/mr.conf"
[ -f "$conf" ] || die "找不到 ${conf}，讀不到 AGY_MODEL。"
# 在子殼層讀設定，只取 AGY_MODEL，設定檔裡的其他變數不會蓋掉這支腳本的變數。環境裡原有的 AGY_MODEL 不算數。
model=$( unset AGY_MODEL; . "$conf" >/dev/null; printf '%s' "${AGY_MODEL:-}" ) \
  || die "讀取 ${conf} 失敗。"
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

command -v agy >/dev/null 2>&1 || die "找不到 agy，PATH 上沒有這個指令。"
command -v python3 >/dev/null 2>&1 || die "找不到 python3，無法解析 agy 的輸出。"
command -v tar >/dev/null 2>&1 || die "找不到 tar，無法匯出已提交的檔案。"

if [ "$mode" = review ]; then
  base=$second
  # 後面接了 ^{commit}，所以長得像選項的基準也只會被當成提交名稱去解析，解不出來就失敗。
  base_sha=$(git -C "$root" rev-parse --verify --quiet "${base}^{commit}" 2>/dev/null) \
    || die "基準「${base}」不是有效的提交。"
  git -C "$root" merge-base --is-ancestor "$base_sha" HEAD \
    || die "基準「${base}」不是目前 HEAD 的祖先，兩者之間的差異不是一段提交範圍。"
fi

# ---------------------------------------------------------------- 2. 暫存資料夾與匯出
work=""
cleanup() { [ -z "$work" ] || rm -rf "$work"; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
work=$(mktemp -d "${TMPDIR:-/tmp}/consult-agy.XXXXXX") || die "建不了暫存資料夾。"
tree="$work/tree"      # agy 的工作資料夾，只放匯出的檔案
stream="$work/agy.out" # agy 的標準輸出，放在 tree 外面，agy 讀不到
errlog="$work/agy.err"
mkdir "$tree"

git -C "$root" archive HEAD | tar -x -C "$tree" || die "匯出已提交的檔案失敗。"

# ---------------------------------------------------------------- 3. 組提示
restriction='你在唯讀模式下執行：不能執行任何終端機指令（會被拒絕，這一輪會中斷），也不能寫檔。只用讀檔、列目錄、搜尋檔案內容的工具。'

if [ "$mode" = plan ]; then
  prompt=$(cat "$prompt_file")
else
  git -C "$root" diff --no-color --no-ext-diff --no-textconv "${base_sha}..HEAD" -- > "$tree/REVIEW-DIFF.patch" \
    || die "產生差異失敗：${base_sha}..HEAD"
  [ -s "$tree/REVIEW-DIFF.patch" ] || die "基準「${base}」與 HEAD 之間沒有任何差異，沒有東西可審。"
  prompt='你是這個專案的程式審查員。工作資料夾裡是 HEAD 提交時的完整檔案（不含 .git）。要審的差異在 REVIEW-DIFF.patch，內容是 git diff '"${base_sha}"'..HEAD。

做法：
1. 先讀 REVIEW.md，依它的標準審查；需要時再讀 CLAUDE.md 與 VERIFY.md。
2. 只審 REVIEW-DIFF.patch 裡的變更。需要脈絡時可以讀其他檔案，但差異以外的問題只能歸為「既有問題」。
3. 每個發現都要附：檔案與行號、在什麼輸入或情境下會出錯、嚴重度（重要／小問題／既有問題）、屬於 REVIEW.md 的哪一類。不接受只從命名猜測的發現。
4. 回覆的第一句先寫發現的數量；沒有發現就直說「沒有發現」。
5. 不要回報純風格問題。'
  if [ -n "$extra_file" ]; then
    prompt="${prompt}"$'\n\n'"補充說明："$'\n'"$(cat "$extra_file")"
  fi
fi
prompt="${prompt}"$'\n\n'"${restriction}"

# ---------------------------------------------------------------- 4. 執行 agy
# 代理設定（HTTP_PROXY、HTTPS_PROXY）照環境沿用；只補上「本機位址不經過代理」，
# 與使用者殼層裡包 agy 的函式做法一致，否則 agy 連本機的程序也會被送去代理。
no_proxy_local="localhost,.localhost,127.0.0.1,::1"
agy_code=0
( cd "$tree" && NO_PROXY="${NO_PROXY:+${NO_PROXY},}${no_proxy_local}" agy -p "$prompt" --model "$model" --mode plan --output-format stream-json \
    --print-timeout "${agy_timeout}s" ) </dev/null >"$stream" 2>"$errlog" || agy_code=$?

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

# ---------------------------------------------------------------- 5、6. 解析輸出，成功才寫輸出檔
python3 -I - "$stream" "$outfile" "$model" <<'PY'
import json
import sys

stream_path, out_path, model = sys.argv[1:4]
READ_TOOLS = {"read_file", "view_file"}

lines = 0
not_json = 0
seen_result = False
result = None
tool_total = 0   # 完成（DONE）的工具步驟。同一步會先後送出 ACTIVE 與 DONE，只算 DONE；出錯（ERROR）的不算
read_total = 0

with open(stream_path, encoding="utf-8", errors="replace") as handle:
    for raw in handle:
        raw = raw.strip()
        if not raw:
            continue
        lines += 1
        try:
            event = json.loads(raw)
        except ValueError:
            not_json += 1
            continue
        if not isinstance(event, dict):
            continue
        kind = event.get("event")
        if kind == "result":
            seen_result = True
            result = event.get("result")
        elif kind == "step_update":
            step = event.get("step_update")
            if not isinstance(step, dict):
                continue
            if step.get("step_type") == "tool" and step.get("state") == "DONE":
                tool_total += 1
                if step.get("tool_name") in READ_TOOLS:
                    read_total += 1


def fail(problems):
    print("錯誤：agy 有回應，但結果不能用：", file=sys.stderr)
    for problem in problems:
        print(f"  - {problem}", file=sys.stderr)
    sys.exit(1)


if not seen_result:
    fail([f"沒有 result 事件，輸出可能到一半就斷了（共 {lines} 行，其中 {not_json} 行不是 JSON）"])
if not isinstance(result, dict):
    fail(["result 事件裡沒有可用的 result 內容"])

problems = []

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

if problems:
    fail(problems)

text = response if response.endswith("\n") else response + "\n"
try:
    with open(out_path, "w", encoding="utf-8") as handle:
        handle.write(text)
except OSError as error:
    print(f"錯誤：寫不進輸出檔 {out_path}：{error.strerror}", file=sys.stderr)
    sys.exit(1)

duration = result.get("duration_seconds")
if isinstance(duration, (int, float)) and not isinstance(duration, bool):
    seconds = f"{duration:.1f} 秒"
else:
    seconds = "時間不明"
print(
    f"agy 完成：模型 {model}，工具呼叫 {tool_total} 次（讀檔 {read_total} 次），花了 {seconds}；"
    f"回覆 {len(response.strip())} 字，已寫入 {out_path}"
)
PY
