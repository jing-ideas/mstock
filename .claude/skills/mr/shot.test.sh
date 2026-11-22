#!/usr/bin/env bash
# 截圖工具 shot.py 的自我測試：確認它拍得出來，而且該拒絕的時候會拒絕。
# 修改 shot.py 之後必須執行。因為要開瀏覽器、第一次還要下載套件，所以沒有放進基線檢查。
# 需要 uv 與 Google Chrome。設定 SHOT_TEST_SKIP_STREAMLIT=1 可略過 Streamlit 的情境。
set -u

here="$(cd "$(dirname "$0")" && pwd)"
command -v uv >/dev/null 2>&1 || { echo "需要 uv 才能執行這個測試"; exit 1; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/shot-test.XXXXXX")
server_pid=""
cleanup() { [ -z "$server_pid" ] || kill "$server_pid" 2>/dev/null; rm -rf "$tmp"; }
trap cleanup EXIT

pass=0; failed=0
out="$tmp/out.png"; log="$tmp/shot.log"

shot() { uv run --quiet "$here/shot.py" "$@" >"$log" 2>&1; }

ok()  { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); printf '  不符  %s\n' "$1"; sed 's/^/        /' "$log" | head -n 6; }

# PNG 檔頭的第 17 到 24 個位元組是寬與高。
png_size() { python3 -c 'import struct,sys; d=open(sys.argv[1],"rb").read(24); assert d[:8]==b"\x89PNG\r\n\x1a\n"; print(*struct.unpack(">II", d[16:24]))' "$1" 2>/dev/null; }

expect_shot() {  # expect_shot <情境說明> <shot.py 的參數…>：應該拍成功
  local name=$1; shift
  rm -f "$out"
  if shot "$@" && [ -s "$out" ] && [ -n "$(png_size "$out")" ]; then ok; else bad "$name"; fi
}
expect_refusal() {  # expect_refusal <情境說明> <訊息應包含的文字> <shot.py 的參數…>：應該拒絕，且不留下圖檔
  local name=$1 needle=$2; shift 2
  echo "舊圖" > "$out"
  if shot "$@"; then bad "${name}（應該失敗卻成功了）"
  elif [ -e "$out" ] || [ -e "$out.part" ]; then bad "${name}（失敗後還留著圖檔）"
  elif ! grep -qF -- "$needle" "$log"; then bad "${name}（訊息裡沒有「${needle}」）"
  else ok; fi
}
expect_height() {  # expect_height <情境說明> <比較：-eq|-gt|-lt> <高度>：檢查剛拍的圖
  local h; h=$(png_size "$out" | cut -d' ' -f2)
  if [ -n "$h" ] && [ "$h" "$2" "$3" ]; then ok; else bad "$1（實際高度 ${h:-讀不到}）"; fi
}
expect_width() {
  local w; w=$(png_size "$out" | cut -d' ' -f1)
  if [ "$w" = "$2" ]; then ok; else bad "$1（實際寬度 ${w:-讀不到}）"; fi
}

# --- 靜態網頁
cat > "$tmp/page.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>測試頁</title>
<h1>成果甲</h1>
<p style="display:none">藏起來的字</p>
<button onclick="document.getElementById('r').textContent='點過了'">點我</button><p id="r"></p>
<div style="height:3000px"></div><p>頁尾</p>
HTML
page="file://$tmp/page.html"

expect_shot    "有預期的文字時拍得出來"            "$page" "$out" --expect-text 成果甲
expect_width   "寬度是預設的 1440"                 1440
expect_height  "長頁面會整頁展開"                  -gt 3000
expect_shot    "只拍起始畫面時不展開"              "$page" "$out" --viewport-only
expect_height  "只拍起始畫面時高度是 900"          -eq 900
expect_refusal "看不到預期的文字時拒絕"            "看不到預期的文字" "$page" "$out" --expect-text 成果乙
expect_refusal "文字被藏起來不算看得到"            "看不到預期的文字" "$page" "$out" --expect-text 藏起來的字
expect_refusal "出現不該有的文字時拒絕"            "不該有的文字"     "$page" "$out" --fail-on-text 成果甲
expect_refusal "沒點按鈕時看不到點擊後的文字"      "看不到預期的文字" "$page" "$out" --expect-text 點過了
expect_shot    "先點按鈕再拍，看得到點擊後的文字"  "$page" "$out" --click 點我 --expect-text 點過了
expect_refusal "網址打不開時拒絕"                  "截圖失敗"         "file://$tmp/沒有這個檔.html" "$out"

# --- Streamlit 頁面
if [ "${SHOT_TEST_SKIP_STREAMLIT:-0}" = 1 ]; then
  echo "  略過  Streamlit 的情境（SHOT_TEST_SKIP_STREAMLIT=1）"
else
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  uv run --quiet --with streamlit --with plotly --with pandas \
    streamlit run "$here/testdata/demo_app.py" --server.headless true --server.port "$port" \
    --server.address 127.0.0.1 --server.fileWatcherType none --browser.gatherUsageStats false \
    >"$tmp/server.log" 2>&1 &
  server_pid=$!
  ready=0
  for _ in $(seq 1 150); do
    if curl -s -o /dev/null --noproxy '*' "http://127.0.0.1:$port/_stcore/health"; then ready=1; break; fi
    kill -0 "$server_pid" 2>/dev/null || break
    sleep 2
  done
  if [ "$ready" != 1 ]; then
    cp "$tmp/server.log" "$log"; bad "示範頁面啟動不了"
  else
    app="http://127.0.0.1:$port/"
    expect_shot    "Streamlit 頁面拍得出來，新功能的文字在畫面上" "$app?case=after" "$out" --streamlit --expect-text 量比 --expect-text 頁尾標記
    expect_height  "Streamlit 長頁面會整頁展開"                   -gt 1500
    expect_refusal "功能還沒做（沒有量比）時拍不出證據"           "看不到預期的文字：量比" "$app?case=before" "$out" --streamlit --expect-text 量比
    expect_refusal "頁面丟出例外時拒絕"                           "未處理的錯誤"           "$app?case=broken" "$out" --streamlit
    expect_shot    "會等慢的頁面跑完才拍"                         "$app?case=slow"  "$out" --streamlit --expect-text 慢慢出現
  fi
fi

printf '截圖工具自我測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
