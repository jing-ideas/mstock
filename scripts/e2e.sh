#!/usr/bin/env bash
# 端到端（e2e）檢查：從使用者實際用的指令啟動看板，用瀏覽器看頁面。
# 用法：scripts/e2e.sh [案例資料夾]      預設是 tests/e2e
#
# 案例是資料夾裡的 *.sh，依檔名排序逐一執行。介面是：
#   bash <案例>.sh <暫存資料夾>
# 每個案例拿到一個全新、空的暫存資料夾（截圖、啟動紀錄放這裡），結束後整個刪掉。
# 案例以結束碼 0 表示通過；其他都算失敗。失敗時印出該案例輸出的最後 20 行。
# 案例必須自己關掉啟動的背景程式（用 trap），這裡不代為收拾。
#
# 蓋章時由 scripts/verify-full.sh 執行；平常開發跑 scripts/verify.sh 就好。
# 需相容 macOS 內建的 bash 3.2。
set -u

# CDPATH= ：環境裡匯出了 CDPATH 時，相對路徑的 cd 會跑到別的資料夾，還會把路徑印出來。
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd) || exit 1

# 參數只認得「沒有」或「一個非空的案例資料夾」。多餘的參數、空字串都不能安靜地忽略或退回預設：
# 那樣會讓人以為檢查的是自己指定的資料夾，其實跑的是別的（或什麼都沒檢查）。
if [ "$#" -gt 1 ]; then
  echo "用法：scripts/e2e.sh [案例資料夾]（收到 $# 個參數，只能給一個）" >&2
  exit 2
elif [ "$#" -eq 1 ]; then
  if [ -z "$1" ]; then
    echo "用法：scripts/e2e.sh [案例資料夾]（案例資料夾的參數是空字串；要用預設的 tests/e2e 就不要給參數）" >&2
    exit 2
  fi
  dir=$1
else
  dir="$root/tests/e2e"
fi

if [ ! -d "$dir" ]; then
  echo "找不到 e2e 案例資料夾：${dir}" >&2
  exit 1
fi
# 取實體路徑：資料夾是符號連結時，find 不會進去找，會誤報「沒有任何案例」。
dir=$(CDPATH= cd -- "$dir" && pwd -P) || exit 1

work=$(mktemp -d "${TMPDIR:-/tmp}/e2e.XXXXXX") || exit 1
case_tmp=""
cleanup() {
  [ -z "$case_tmp" ] || rm -rf "$case_tmp"
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# 列出案例。路徑一律以 NUL 分隔（-print0、sort -z、read -d ''）：檔名可以含換行，一行一行讀的話，
# $'ok\nprobe.sh' 會被拆成 ok 與 probe.sh 兩筆，後者會變成去執行版本庫根目錄裡的 probe.sh。
# 每個工具的結束碼都要看：find 或 sort 出錯時案例會少，不能當成「只有這幾個」。
# 排序固定用 C 的排序規則，結果不隨使用者的語系改變。只改這一個指令的環境，不影響案例。
# 不限 -type f：*.sh 若不是一般檔案（符號連結、資料夾…），要在下面明說失敗，不能被安靜地漏掉。
if ! find "$dir" -maxdepth 1 -name '*.sh' -print0 >"$work/found" 2>"$work/err"; then
  echo "列不出案例資料夾裡的檔案（find 失敗）：${dir}" >&2
  head -n 5 "$work/err" | sed 's/^/  /' >&2
  exit 1
fi
if ! LC_ALL=C sort -z <"$work/found" >"$work/sorted" 2>"$work/err"; then
  echo "案例排序失敗（sort 失敗）：${dir}" >&2
  head -n 5 "$work/err" | sed 's/^/  /' >&2
  exit 1
fi
cases=()
while IFS= read -r -d '' f; do cases+=("$f"); done < "$work/sorted"

if [ "${#cases[@]}" -eq 0 ]; then
  echo "沒有任何 e2e 案例（資料夾：${dir}，找不到 *.sh）" >&2
  exit 1
fi

failed=0
for f in "${cases[@]}"; do
  name=${f##*/}
  name=${name//[[:cntrl:]]/?}   # 名稱只用來顯示：控制字元換成問號，免得弄亂輸出
  if [ -L "$f" ] || [ ! -f "$f" ]; then
    failed=$((failed + 1)); printf '  失敗  %s：不是一般檔案（符號連結、資料夾或其他），e2e 不執行它；請改成一般的 *.sh 檔案或移出這個資料夾\n' "$name"
    continue
  fi
  case_tmp=$(mktemp -d "${TMPDIR:-/tmp}/e2e-case.XXXXXX") || exit 1
  log="$work/case.log"
  rc=0
  (cd "$root" && bash "$f" "$case_tmp") >"$log" 2>&1 </dev/null || rc=$?
  rm -rf "$case_tmp"; case_tmp=""
  if [ "$rc" -eq 0 ]; then
    printf '  通過  %s\n' "$name"
  else
    failed=$((failed + 1))
    printf '  失敗  %s（結束碼 %s）\n' "$name" "$rc"
    if [ -s "$log" ]; then tail -n 20 "$log" | sed 's/^/          /'; else echo "          （沒有任何輸出）"; fi
  fi
done

if [ "$failed" -eq 0 ]; then
  echo "e2e：${#cases[@]} 個案例全部通過"
else
  echo "e2e：${#cases[@]} 個案例中有 ${failed} 個失敗"
  exit 1
fi
