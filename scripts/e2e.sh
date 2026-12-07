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

root=$(cd "$(dirname "$0")/.." && pwd) || exit 1
dir=${1:-"$root/tests/e2e"}

if [ ! -d "$dir" ]; then
  echo "找不到 e2e 案例資料夾：${dir}" >&2
  exit 1
fi
dir=$(cd "$dir" && pwd) || exit 1

# 排序固定用 C 的排序規則，結果不隨使用者的語系改變。只改這一個指令的環境，不影響案例。
cases=()
while IFS= read -r f; do cases+=("$f"); done < <(
  find "$dir" -maxdepth 1 -type f -name '*.sh' | LC_ALL=C sort)

if [ "${#cases[@]}" -eq 0 ]; then
  echo "沒有任何 e2e 案例（資料夾：${dir}，找不到 *.sh）" >&2
  exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/e2e.XXXXXX") || exit 1
case_tmp=""
cleanup() {
  [ -z "$case_tmp" ] || rm -rf "$case_tmp"
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

failed=0
for f in "${cases[@]}"; do
  name=$(basename "$f")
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
