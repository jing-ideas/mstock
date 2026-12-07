#!/usr/bin/env bash
# 一鍵基線檢查。提 MR 之前必須全部通過；MR 關卡蓋章時也會執行。
# 這裡只放「每一次變更都必須成立」的檢查。新增檢查時，同步更新 VERIFY.md 的「全域不變量」表。
set -u
cd "$(dirname "$0")/.." || exit 1

fail=0
section() { printf '\n[%s]\n' "$1"; }
ok()      { printf '  通過  %s\n' "$1"; }
bad()     { printf '  失敗  %s\n' "$1"; fail=1; }
skip()    { printf '  略過  %s（%s）\n' "$1" "$2"; }
show()    { LC_ALL=C sed 's/^/          /' | head -n 20; }   # 路徑裡可能有不是合法 UTF-8 的位元組，用 C 才不會出錯

# ------------------------------------------------------------ 審查機制本身
section "審查機制"

if [ -x .claude/hooks/mr-gate.sh ]; then ok "關卡腳本存在且可執行"
else bad "找不到可執行的 .claude/hooks/mr-gate.sh"; fi

if [ -f .claude/settings.json ] && command -v jq >/dev/null 2>&1; then
  if jq -e '[.hooks.PreToolUse[]?.hooks[]?.command // empty] | any(test("mr-gate\\.sh"))' \
        .claude/settings.json >/dev/null 2>&1; then ok "關卡已掛在 .claude/settings.json"
  else bad ".claude/settings.json 格式錯誤，或沒有掛上 mr-gate.sh"; fi
elif grep -q 'mr-gate.sh' .claude/settings.json 2>/dev/null; then ok "關卡已掛在 .claude/settings.json"
else bad ".claude/settings.json 不存在，或沒有掛上 mr-gate.sh"; fi

# 預設擋下：測試檔不在就是失敗。只有明確要求略過（verify.test.sh 用它避免遞迴）才略過，而且會印出「略過」。
# 蓋章用的 scripts/verify-full.sh 一律清掉環境變數，所以蓋章時不可能被這個變數略過。
if [ "${VERIFY_SKIP_GATE_TEST:-0}" = 1 ]; then
  skip "關卡自我測試" "已要求略過"
elif [ -f .claude/hooks/mr-gate.test.sh ]; then
  if out=$(bash .claude/hooks/mr-gate.test.sh 2>&1); then ok "$(printf '%s\n' "$out" | tail -n 1)"
  else bad "關卡自我測試沒有通過"; printf '%s\n' "$out" | show; fi
else
  bad "找不到關卡自我測試 .claude/hooks/mr-gate.test.sh（沒有這個測試，就不知道關卡有沒有被弄壞）"
fi

# ------------------------------------------------------------ Shell 腳本的寫法
section "Shell 腳本"

# macOS 內建的 bash 3.2 會把緊接在變數名後面的中文字（的第一個位元組）當成變數名的一部分，
# 於是變數名後面緊接全形括號或中文字時，會變成讀取一個不存在的變數。這種錯只有走到那一行
# 才會發作，而那一行通常是平常走不到的錯誤處理，所以用機器擋。正確寫法是 "${name}（…"。
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  hits=$(LC_ALL=C git grep --untracked -nIE -e '\$[A-Za-z_][A-Za-z0-9_]*[^ -~[:space:]]' \
           -- '*.sh' '.claude/mr.conf' 2>&1); rc=$?
  # git grep 的結束碼：0 是找到了，1 是沒找到，其他是搜尋本身出錯。出錯不能當成沒找到。
  if [ "$rc" -eq 1 ]; then ok "變數名後面沒有直接接中文字"
  elif [ "$rc" -eq 0 ]; then bad "變數名後面直接接了中文字，請改用 \${名稱} 的寫法"; printf '%s\n' "$hits" | cut -c1-120 | show
  else bad "Shell 腳本檢查本身執行失敗"; printf '%s\n' "$hits" | show; fi
else
  # 預設擋下：前提不成立（不在版本庫裡、找不到 git）時不能安靜地略過，不然這個檢查就等於沒有。
  bad "Shell 腳本檢查：這裡不是 git 版本庫（或找不到 git），無法執行這項檢查"
fi

# ------------------------------------------------------------ 機密與私人資料
section "機密與私人資料"

if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  # 列不出檔案時，下面的檢查會因為清單是空的而全部「通過」，所以要先確認這一步成功。
  # 路徑一律用 -z（以 NUL 分隔）列出，並關掉 core.quotePath：不然含中文或引號的路徑，git 會加上引號與
  # 跳脫字元輸出（例如 "data/\350\263\207.db"），下面的比對就認不得它，被 git add -f 的資料庫就漏過去了。
  # 錯誤訊息另外存，不混進清單。
  files=""
  if ! lsdir=$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX") || [ ! -d "$lsdir" ]; then
    bad "無法建立暫存資料夾，列不出版本庫的檔案"
  elif ! git -c core.quotePath=false ls-files -z --cached --others --exclude-standard >"$lsdir/files" 2>"$lsdir/err"; then
    bad "無法列出版本庫的檔案"; show < "$lsdir/err"
  else
    files=$(LC_ALL=C tr '\0' '\n' < "$lsdir/files")
  fi
  [ -z "${lsdir:-}" ] || rm -rf "$lsdir"

  hits=$(printf '%s\n' "$files" | LC_ALL=C grep -E '(^|/)\.env($|\.)' | LC_ALL=C grep -Ev '\.env\.example$')
  if [ -z "$hits" ]; then ok "沒有 .env 檔會進版本庫"
  else bad ".env 檔會進版本庫"; printf '%s\n' "$hits" | show; fi

  # 任何一層的 data/、logs/、reports/ 都算，不只根目錄。
  hits=$(printf '%s\n' "$files" | LC_ALL=C grep -E '(^|/)(data|logs|reports)/')
  if [ -z "$hits" ]; then ok "資料庫、執行紀錄、報告不會進版本庫"
  else bad "data/、logs/ 或 reports/ 底下的檔案會進版本庫"; printf '%s\n' "$hits" | show; fi

  # 基本防線：環境變數式的金鑰，以及寫死在常數裡的金鑰。這不是完整的掃描，高風險變更另有安全審查。
  P_ENV='^[[:space:]]*(export[[:space:]]+)?[A-Z0-9_]*(KEY|SECRET|TOKEN|PASSWORD)[A-Z0-9_]*=[A-Za-z0-9/+_.-]{12,}[[:space:]]*$'
  P_LIT="[A-Z0-9_]*(KEY|SECRET|TOKEN|PASSWORD)[A-Z0-9_]*[[:space:]]*=[[:space:]]*[\"'][A-Za-z0-9/+_-]{16,}[\"']"
  hits=$(git grep --untracked -nIE -e "$P_ENV" -e "$P_LIT" -- . ':(exclude)*.example' 2>&1); rc=$?
  if [ "$rc" -eq 1 ]; then ok "沒有發現寫死的金鑰"
  # 只列出檔案與行號。把那一行印出來，金鑰就進了執行紀錄。
  elif [ "$rc" -eq 0 ]; then bad "疑似有金鑰寫在檔案裡（只列出位置，不顯示內容）"; printf '%s\n' "$hits" | cut -d: -f1,2 | show
  else bad "金鑰掃描本身執行失敗"; printf '%s\n' "$hits" | show; fi
else
  bad "機密檢查：這裡不是 git 版本庫（或找不到 git），無法確認有沒有金鑰、.env 或資料庫進版本庫"
fi

# ------------------------------------------------------------ 範圍邊界
section "範圍邊界"

# grep 的結束碼：0 是找到了，1 是沒找到，其他是搜尋本身出錯（例如目錄讀不了）。出錯不能當成沒找到。
if [ -d src ]; then
  hits=$(grep -rnEI 'paper-api\.alpaca|//api\.alpaca\.markets|broker-api\.alpaca|TradingClient|alpaca\.trading|submit_order|place_order|cancel_order' src 2>&1); rc=$?
  if [ "$rc" -eq 1 ]; then ok "沒有下單相關程式碼，也沒有連到交易主機"
  elif [ "$rc" -eq 0 ]; then bad "出現下單相關程式碼或交易主機"; printf '%s\n' "$hits" | show
  else bad "下單程式碼檢查本身執行失敗"; printf '%s\n' "$hits" | show; fi

  hits=$(grep -rlEiI 'alpaca|finnhub|edgar|sec\.gov|stlouisfed|benzinga|polygon\.io|massive\.com' src 2>&1); rc=$?
  if [ "$rc" -eq 1 ]; then ok "廠商名稱只出現在 providers/ 裡"
  elif [ "$rc" -eq 0 ]; then
    hits=$(printf '%s\n' "$hits" | grep -v '/providers/')
    if [ -z "$hits" ]; then ok "廠商名稱只出現在 providers/ 裡"
    else bad "廠商名稱出現在 providers/ 以外"; printf '%s\n' "$hits" | show; fi
  else bad "廠商名稱檢查本身執行失敗"; printf '%s\n' "$hits" | show; fi
else
  bad "找不到 src/ 目錄，無法檢查下單程式碼與廠商名稱（這個專案一定有 src/）"
fi

# ------------------------------------------------------------ 程式檢查
section "程式檢查"

if [ -f pyproject.toml ]; then
  if command -v uv >/dev/null 2>&1; then
    if out=$(uv run ruff check . 2>&1); then ok "ruff 靜態檢查"
    else bad "ruff 靜態檢查"; printf '%s\n' "$out" | show; fi
    if out=$(uv run ruff format --check . 2>&1); then ok "程式碼格式"
    else bad "程式碼格式（執行 uv run ruff format . 修正）"; printf '%s\n' "$out" | show; fi
    if out=$(uv run pytest -q 2>&1); then ok "測試：$(printf '%s\n' "$out" | tail -n 1)"
    else bad "測試沒有全部通過"; printf '%s\n' "$out" | tail -n 30 | show; fi
  else
    bad "找不到 uv，無法執行靜態檢查與測試"
  fi
else
  bad "找不到 pyproject.toml，無法執行 ruff 與 pytest（這個專案一定有）"
fi

printf '\n'
if [ "$fail" -eq 0 ]; then echo "基線檢查：全部通過"; else echo "基線檢查：有失敗項目"; fi
exit "$fail"
