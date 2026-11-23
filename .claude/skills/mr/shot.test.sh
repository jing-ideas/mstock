#!/usr/bin/env bash
# 截圖工具 shot.py 與服務積木 serve.sh 的自我測試：確認拍得出來，而且該拒絕的時候會拒絕。
# 修改這兩個檔案之後必須執行。因為要開瀏覽器、第一次還要下載套件，所以沒有放進基線檢查。
# 需要 uv 與 Google Chrome。
#   SHOT_TEST_SKIP_STREAMLIT=1   略過 Streamlit 的情境
#   SHOT_TEST_UV_ARGS="…"        啟動示範頁面時交給 uv run 的參數，預設用 testdata/requirements.txt
#                                釘住的版本。專案有自己釘住的 Streamlit 版本後，用它讓這份測試跑在專案的版本上
set -u

here="$(cd "$(dirname "$0")" && pwd)"
command -v uv >/dev/null 2>&1 || { echo "需要 uv 才能執行這個測試"; exit 1; }
# shellcheck source=serve.sh
. "$here/serve.sh"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/shot-test.XXXXXX")
trap 'serve_stop; rm -rf "$tmp"' EXIT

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

# --- 一般網頁
mkdir -p "$tmp/site"
cat > "$tmp/site/page.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>測試頁</title>
<h1>成果甲</h1>
<p style="visibility:hidden">藏起來的字</p>
<button onclick="document.getElementById('r').textContent='點過了'">點我</button><p id="r"></p>
<div style="height:3000px"></div><p>頁尾</p>
HTML
cat > "$tmp/site/jserror.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>程式出錯的頁</title>
<h1>看起來正常</h1><script>throw new Error("示範的程式錯誤")</script>
HTML
cat > "$tmp/site/inner.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>內層捲動</title><body style="margin:0">
<div style="height:100vh;overflow:auto"><h1>內層捲動</h1><div style="height:3000px"></div><p>內層頁尾</p></div>
HTML
cat > "$tmp/site/smallbox.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>小捲動框</title>
<h1>小捲動框</h1><div style="height:200px;overflow:auto"><div style="height:5000px"></div><p>框底的字</p></div>
HTML
cat > "$tmp/site/fixedbox.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>固定高度的捲動框</title>
<h1>固定高度的捲動框</h1><div style="height:600px;overflow:auto"><div style="height:5000px"></div><p>大框底的字</p></div>
HTML
{
  echo '<!doctype html><meta charset="utf-8"><title>很高的元素</title><h1>很高的元素</h1>'
  echo '<div style="height:300px;overflow:auto"><pre>'
  for n in $(seq 1 400); do echo "第 $n 行"; done
  echo '最後一行的字</pre></div>'
} > "$tmp/site/tallpre.html"
cat > "$tmp/site/reset.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>常見的版面重設</title>
<style>html,body{height:100%;margin:0} body{overflow-x:hidden}</style>
<h1>常見的版面重設</h1><div style="height:3000px"></div><p>重設頁的頁尾</p>
HTML
cat > "$tmp/site/rootscroll.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>根元素固定顯示捲軸</title>
<style>html{height:100%;overflow-y:scroll}</style>
<h1>根元素固定顯示捲軸</h1><div style="height:3000px"></div><p>捲軸頁的頁尾</p>
HTML
cat > "$tmp/site/bodyscroll.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>由 body 負責捲動</title>
<style>html{height:100%;overflow:hidden} body{height:100%;margin:0;overflow:auto}</style>
<h1>由 body 負責捲動</h1><div style="height:3000px"></div><p>外殼頁的頁尾</p>
HTML
cat > "$tmp/site/offscreen.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>畫面外的字</title>
<h1>看得到的標題</h1><p style="position:absolute;left:-9999px">移到畫面外的字</p>
HTML
# 長頁面上方有一個小捲動框：框裡捲在外面的字，位置仍在整份文件的範圍內，只有「被框裁掉」這條規則擋得住。
cat > "$tmp/site/boxinlong.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>長頁裡的小框</title>
<h1>長頁裡的小框</h1>
<div style="height:200px;overflow:auto"><div style="height:1000px"></div><p>長頁小框底的字</p></div>
<div style="height:3000px"></div><p>長頁的頁尾</p>
HTML
# 高度跟著畫面變、但不到畫面一半的捲動框：它是頁面上的一個小元件，不該為了它把畫面拉長。
cat > "$tmp/site/vhbox.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>跟著畫面變高的小框</title>
<h1>跟著畫面變高的小框</h1><div style="height:30vh;overflow:auto"><div style="height:2000px"></div></div>
HTML
cat > "$tmp/site/canvas.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>畫布</title><h1>畫布頁</h1>
<canvas id="c" width="600" height="100"></canvas>
<script>
  const pen = document.getElementById('c').getContext('2d');
  pen.font = '24px sans-serif';
  pen.fillText('畫在畫布' + '上的字', 10, 50);
</script>
HTML
cat > "$tmp/site/grow.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>越拉越長</title><body style="margin:0">
<div style="height:100vh;overflow:auto"><h1>越拉越長</h1><div style="height:300vh"></div></div>
HTML

port=$(serve_free_port)
if ! serve_start "http://127.0.0.1:$port/page.html" "$tmp/site.log" \
     python3 -m http.server "$port" --bind 127.0.0.1 --directory "$tmp/site"; then
  cp "$tmp/site.log" "$log"; bad "測試用的網頁伺服器啟動不了"
else
  site="http://127.0.0.1:$port"
  expect_shot    "有預期的文字時拍得出來"            "$site/page.html" "$out" --expect-text 成果甲
  expect_width   "寬度固定是 1440"                   1440
  expect_height  "長頁面會整頁展開"                  -gt 3000
  expect_shot    "只拍起始畫面時不展開"              "$site/page.html" "$out" --expect-text 成果甲 --viewport-only
  expect_height  "只拍起始畫面時高度是 900"          -eq 900
  expect_shot    "整頁拍攝時，頁尾的字算看得到"      "$site/page.html" "$out" --expect-text 頁尾
  expect_refusal "只拍起始畫面時，畫面以下的字不算看得到" "不在拍下來的範圍裡" "$site/page.html" "$out" --expect-text 頁尾 --viewport-only
  expect_refusal "捲動框裡捲在外面的字不算看得到"    "不在拍下來的範圍裡" "$site/smallbox.html" "$out" --expect-text 框底的字
  expect_refusal "頁面展開不完時拒絕，不給截斷的圖"  "無法完全展開"     "$site/grow.html" "$out" --expect-text 越拉越長
  expect_shot    "有固定高度捲動框的頁面拍得出來"    "$site/fixedbox.html" "$out" --expect-text 固定高度的捲動框
  expect_height  "固定高度的捲動框不會把畫面拉長"    -eq 900
  expect_refusal "固定高度捲動框裡捲在外面的字不算看得到" "不在拍下來的範圍裡" "$site/fixedbox.html" "$out" --expect-text 大框底的字
  expect_refusal "很高的元素只露出上半截時，下半截的字不算看得到" "不在拍下來的範圍裡" "$site/tallpre.html" "$out" --expect-text 最後一行的字
  expect_shot    "常見的版面重設寫法下，頁尾的字算看得到" "$site/reset.html" "$out" --expect-text 重設頁的頁尾
  expect_height  "常見的版面重設寫法下，整頁都拍到"  -gt 3000
  expect_shot    "根元素固定顯示捲軸時，頁尾的字算看得到" "$site/rootscroll.html" "$out" --expect-text 捲軸頁的頁尾
  expect_shot    "由 body 負責捲動的頁面，頁尾的字算看得到" "$site/bodyscroll.html" "$out" --expect-text 外殼頁的頁尾
  expect_height  "由 body 負責捲動的頁面，整頁都拍到" -gt 3000
  expect_refusal "移到畫面外的字不算看得到"          "不在拍下來的範圍裡" "$site/offscreen.html" "$out" --expect-text 移到畫面外的字
  expect_refusal "長頁面裡，小捲動框捲在外面的字不算看得到" "不在拍下來的範圍裡" "$site/boxinlong.html" "$out" --expect-text 長頁小框底的字
  expect_shot    "有跟著畫面變高的小框的頁面拍得出來" "$site/vhbox.html" "$out" --expect-text 跟著畫面變高的小框
  expect_height  "不到畫面一半高的捲動框不會把畫面拉長" -eq 900
  expect_refusal "看不到預期的文字時拒絕"            "看不到預期的文字" "$site/page.html" "$out" --expect-text 成果乙
  expect_refusal "畫在畫布上的字讀不到（已知的限制）" "看不到預期的文字" "$site/canvas.html" "$out" --expect-text 畫在畫布上的字
  expect_shot    "預期的文字是不分大小寫的子字串比對" "$site/page.html" "$out" --expect-text 成果
  expect_refusal "文字被藏起來不算看得到"            "看不到預期的文字" "$site/page.html" "$out" --expect-text 藏起來的字
  expect_refusal "出現不該有的文字時拒絕"            "不該有的文字"     "$site/page.html" "$out" --expect-text 成果甲 --fail-on-text 頁尾
  expect_refusal "沒點按鈕時看不到點擊後的文字"      "看不到預期的文字" "$site/page.html" "$out" --expect-text 點過了
  expect_shot    "先點按鈕再拍，看得到點擊後的文字"  "$site/page.html" "$out" --click 點我 --expect-text 點過了
  expect_refusal "網頁回應 404 時拒絕"               "HTTP 404"         "$site/沒有這一頁.html" "$out" --expect-text 成果甲
  expect_refusal "頁面的程式出錯時拒絕"              "未處理的錯誤"     "$site/jserror.html" "$out" --expect-text 看起來正常
  expect_shot    "內容在自己的捲動區塊裡也拍得出來"  "$site/inner.html" "$out" --expect-text 內層頁尾
  expect_height  "內層捲動的頁面會整頁展開"          -gt 3000
  expect_shot    "有小捲動框的頁面拍得出來"          "$site/smallbox.html" "$out" --expect-text 小捲動框
  expect_height  "小捲動框不會把畫面拉長"            -eq 900
  expect_refusal "聲明是 Streamlit 但其實不是時拒絕" "不是 Streamlit"   "$site/page.html" "$out" --expect-text 成果甲 --streamlit
fi
serve_stop

expect_shot    "本機的檔案也拍得出來"                "file://$tmp/site/page.html" "$out" --expect-text 成果甲
expect_refusal "網址打不開時拒絕"                    "截圖失敗"         "file://$tmp/site/沒有這個檔.html" "$out" --expect-text 成果甲

rm -f "$out"
if shot "$site/page.html" "$out"; then bad "沒有指定 --expect-text 卻拍成功了"
elif [ -e "$out" ] || ! grep -qF -- "--expect-text" "$log"; then bad "沒有指定 --expect-text 時，應該說明缺了這個選項"
else ok; fi

# --- Streamlit 頁面
if [ "${SHOT_TEST_SKIP_STREAMLIT:-0}" = 1 ]; then
  echo "  略過  Streamlit 的情境（SHOT_TEST_SKIP_STREAMLIT=1）"
else
  # shellcheck disable=SC2086
  if ! serve_streamlit "$here/testdata/demo_app.py" "$tmp/server.log" ${SHOT_TEST_UV_ARGS:---with-requirements "$here/testdata/requirements.txt"}; then
    cp "$tmp/server.log" "$log"; bad "示範頁面啟動不了"
  else
    app=$SERVE_URL
    expect_shot    "Streamlit 頁面不加任何旗標就拍得出來"         "$app?case=after"  "$out" --expect-text 量比 --expect-text 頁尾標記
    expect_height  "Streamlit 長頁面會整頁展開"                   -gt 1500
    expect_shot    "聲明是 Streamlit 時也拍得出來"                "$app?case=after"  "$out" --expect-text 量比 --streamlit --viewport-only
    expect_refusal "功能還沒做（沒有量比）時拍不出證據"           "看不到預期的文字：量比" "$app?case=before" "$out" --expect-text 量比
    expect_refusal "Streamlit 只拍起始畫面時，頁尾的字不算看得到" "不在拍下來的範圍裡"     "$app?case=after"  "$out" --expect-text 頁尾標記 --viewport-only
    expect_refusal "頁面丟出例外時拒絕，不需要加旗標"             "未處理的錯誤"           "$app?case=broken" "$out" --expect-text 示範錯誤
    expect_shot    "會等慢的頁面跑完才拍"                         "$app?case=slow"   "$out" --expect-text 慢慢出現
  fi
  serve_stop
fi

printf '截圖工具自我測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
