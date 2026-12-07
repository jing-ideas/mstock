#!/usr/bin/env bash
# 完整檢查：蓋章時（.claude/mr.conf 的 BASELINE_CMD）執行。平常開發跑 scripts/verify.sh 就好。
# 依序執行，每一步一行結果，任何一步失敗整體就失敗（失敗後仍會跑完其餘步驟，讓一次看到全部問題）：
#   一、scripts/verify.sh：每天的基線檢查。
#   二、審查機制自己的自我測試：每日基線不跑，因為它們慢、有的要開瀏覽器。清單是明列的，
#       清單裡的檔案找不到算失敗，不是略過；新增這類測試時要加進下面的清單。
#   三、scripts/e2e.sh：端到端檢查（啟動看板、用瀏覽器看頁面）。
# 需相容 macOS 內建的 bash 3.2。
set -u
cd "$(dirname "$0")/.." || exit 1

# 審查機制的自我測試。關卡的自我測試（mr-gate.test.sh）已在 verify.sh 裡跑，這裡不重複。
SELF_TESTS=(
  .claude/skills/mr/consult-agy.test.sh
  .claude/skills/mr/mutate.test.sh
  .claude/skills/mr/shot.test.sh
  scripts/e2e.test.sh
  scripts/verify.test.sh
)

fail=0
steps=0

# 執行一步：run_step <名稱> <顯示輸出的行數（0 是全部）> <指令…>
# 成功印一行（名稱加指令輸出的最後一行），失敗印出輸出的最後幾行。
run_step() {
  local name=$1 keep=$2 out rc=0
  shift 2
  steps=$((steps + 1))
  out=$("$@" 2>&1 </dev/null) || rc=$?
  if [ "$rc" -eq 0 ]; then
    printf '  通過  %s：%s\n' "$name" "$(printf '%s\n' "$out" | tail -n 1)"
  else
    fail=$((fail + 1))
    printf '  失敗  %s（結束碼 %s）\n' "$name" "$rc"
    if [ "$keep" -gt 0 ]; then printf '%s\n' "$out" | tail -n "$keep"; else printf '%s\n' "$out"; fi | sed 's/^/          /'
  fi
}

run_step "基線檢查 scripts/verify.sh" 0 bash scripts/verify.sh

for t in "${SELF_TESTS[@]}"; do
  if [ -f "$t" ]; then
    run_step "$t" 20 bash "$t"
  else
    steps=$((steps + 1)); fail=$((fail + 1))
    printf '  失敗  %s：找不到這個自我測試。清單是明列的，缺檔不能略過；檔案被改名或刪除時，請同步修改 scripts/verify-full.sh。\n' "$t"
  fi
done

run_step "端到端檢查 scripts/e2e.sh" 0 bash scripts/e2e.sh

if [ "$fail" -eq 0 ]; then
  echo "完整檢查：${steps} 個步驟全部通過"
else
  echo "完整檢查：${steps} 個步驟中有 ${fail} 個失敗"
  exit 1
fi
