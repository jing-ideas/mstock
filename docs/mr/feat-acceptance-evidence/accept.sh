#!/usr/bin/env bash
# 這個 MR 的驗收腳本：產生 MR 說明「成果驗收」一節引用的證據。
# 由 .claude/hooks/mr-gate.sh evidence 執行，第一個參數是輸出目錄。
#
# 這個 MR 改的是審查機制，所以成果有三樣：
#   1. 用示範頁面演練「看板截圖」：改動前、改動後、整頁各一張
#   2. 功能沒做出來或頁面壞掉時，截圖工具實際印出的拒絕訊息
#   3. 關卡遇到沒有證據、證據過時的 MR 時，實際印出的訊息
# 示範頁面的資料全部是寫死的假資料。
set -euo pipefail

out=${1:?用法：accept.sh <輸出目錄>}
mkdir -p "$out"
root=$(git rev-parse --show-toplevel)
mr="$root/.claude/skills/mr"
gate="$root/.claude/hooks/mr-gate.sh"
work=$(mktemp -d "${TMPDIR:-/tmp}/accept.XXXXXX")
server_pid=""
cleanup() { [ -z "$server_pid" ] || kill "$server_pid" 2>/dev/null || true; rm -rf "$work"; }
trap cleanup EXIT

shot() { uv run --quiet "$mr/shot.py" "$@"; }

# ---------------------------------------------------------------- 啟動示範頁面
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
uv run --quiet --with streamlit --with plotly --with pandas \
  streamlit run "$mr/testdata/demo_app.py" --server.headless true --server.port "$port" \
  --server.address 127.0.0.1 --server.fileWatcherType none --browser.gatherUsageStats false \
  >"$work/server.log" 2>&1 &
server_pid=$!
ready=0
for _ in $(seq 1 150); do
  if curl -s -o /dev/null --noproxy '*' "http://127.0.0.1:$port/_stcore/health"; then ready=1; break; fi
  kill -0 "$server_pid" 2>/dev/null || break
  sleep 2
done
[ "$ready" = 1 ] || { echo "示範頁面啟動不了：" >&2; cat "$work/server.log" >&2; exit 1; }
app="http://127.0.0.1:$port/"

# ---------------------------------------------------------------- 一、看板截圖
# 改動前後各拍頁面最上方的一段，方便並排比較；另外拍一張整頁。
shot "$app?case=before" "$out/demo-before.png" --streamlit --viewport-only --height 700 --expect-text 異常倍數
shot "$app?case=after"  "$out/demo-after.png"  --streamlit --viewport-only --height 700 --expect-text 量比
shot "$app?case=after"  "$out/demo-full.png"   --streamlit --expect-text 量比 --expect-text 頁尾標記

# ---------------------------------------------------------------- 二、截圖工具的拒絕訊息
# 每一段都必須真的被拒絕。如果竟然拍成功，這支腳本就失敗。
must_refuse() {  # must_refuse <說明> <顯示用的指令> <shot.py 的參數…>
  local title=$1 shown=$2; shift 2
  printf '## %s\n$ %s\n' "$title" "$shown"
  if shot "$@" 2>&1; then echo "意外：應該被拒絕，卻拍成功了" >&2; return 1; fi
  [ ! -e "$work/refused.png" ] || { echo "意外：被拒絕之後還留著圖檔" >&2; return 1; }
  printf '（結束碼不是 0，沒有產生圖檔）\n\n'
}
{
  must_refuse "功能還沒做：頁面上沒有「量比」，卻要求截圖裡要看得到量比" \
    'shot.py "<示範頁面>?case=before" 輸出.png --streamlit --expect-text 量比' \
    "$app?case=before" "$work/refused.png" --streamlit --expect-text 量比
  must_refuse "頁面壞掉：程式丟出了沒有處理的錯誤" \
    'shot.py "<示範頁面>?case=broken" 輸出.png --streamlit' \
    "$app?case=broken" "$work/refused.png" --streamlit
} | sed "s#127\\.0\\.0\\.1:$port#<示範頁面>#g; s#http://<示範頁面>/#<示範頁面>#g" > "$out/shot-refusal.txt"

# ---------------------------------------------------------------- 三、關卡的訊息
# 在暫存的版本庫裡演練。日期與作者固定，讓每次產生的內容相同。
gate_demo() {
  local repo="$work/repo"
  mkdir -p "$repo" && cd "$repo"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  export GIT_AUTHOR_NAME=示範 GIT_AUTHOR_EMAIL=demo@example.com
  export GIT_COMMITTER_NAME=示範 GIT_COMMITTER_EMAIL=demo@example.com
  export GIT_AUTHOR_DATE="2026-01-05T00:00:00Z" GIT_COMMITTER_DATE="2026-01-05T00:00:00Z"

  step() {  # step <說明> <mark|evidence> <預期：通過|拒絕>
    local rc=0
    printf '## %s\n$ mr-gate.sh %s\n' "$1" "$2"
    bash "$gate" "$2" 2>&1 | sed 's/^/  /' || rc=$?
    if [ "$3" = 通過 ] && [ "$rc" -ne 0 ]; then echo "意外：應該通過卻被拒絕" >&2; return 1; fi
    if [ "$3" = 拒絕 ] && [ "$rc" -eq 0 ]; then echo "意外：應該被拒絕卻通過了" >&2; return 1; fi
    printf '（%s）\n\n' "$3"
  }

  git init -q -b main
  echo "版本 1" > app.txt; git add -A; git commit -q -m "初始"
  git switch -q -c feat/demo
  echo "版本 2：首頁加上量比" > app.txt
  mkdir -p docs/mr/feat-demo
  cat > docs/mr/feat-demo.md <<'DOC'
# MR：首頁加上量比
- 風險等級：中　理由：示範
## 2. 成果驗收
| 1 | 首頁看得到量比 | [首頁的輸出](feat-demo/home.txt) | 第一行是「量比 1.8」 |
## 5. 正確性驗證
## 6. 這些檢查抓不到什麼
## 7. 需要你親自看或驗證的
## 8. 自審結果
沒有發現
## 9. 風險與還原
DOC
  echo 'echo "量比 1.8" > "$1/home.txt"' > docs/mr/feat-demo/accept.sh
  echo "量比 1.8" > docs/mr/feat-demo/home.txt
  git add -A; git commit -q -m "功能與 MR 說明"

  step "一、證據檔是自己放進去的，沒有經過關卡：不能蓋章" mark 拒絕
  step "二、透過關卡執行驗收腳本，取得證據" evidence 通過
  step "三、證據來自目前的程式：可以蓋章" mark 通過
  echo "版本 3：又改了程式" > app.txt; git commit -q -am "取得證據之後又改程式"
  step "四、取得證據之後程式又改過：不能蓋章，要重新取得證據" mark 拒絕
  sed -i.bak 's/^| 1 .*$/| 1 | 首頁看得到量比 | 我看過了 | 沒問題 |/' docs/mr/feat-demo.md && rm -f docs/mr/feat-demo.md.bak
  git commit -q -am "MR 說明拿掉證據連結"
  step "五、成果驗收只寫「我看過了」，沒有附證據：不能蓋章" mark 拒絕
}
( set -o pipefail; gate_demo ) > "$out/gate-demo.txt"

ls -1 "$out" | sed 's/^/已產生：/'
