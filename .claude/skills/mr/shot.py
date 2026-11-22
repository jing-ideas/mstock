# /// script
# requires-python = ">=3.10"
# dependencies = ["playwright>=1.45"]
# ///
"""把網頁拍成 PNG，作為 MR 的成果證據。

用法：
    uv run .claude/skills/mr/shot.py <網址> <輸出.png> --expect-text <文字> [選項]

這支工具與專案無關。它讓截圖不只是一張圖，而是有鑑別力的證據。以下幾點不需要
呼叫者記得加任何選項：

1. 至少要指定一段「圖上必須看得到的文字」（--expect-text）。功能沒做出來，就拍不出證據。
   文字要落在拍下來的範圍裡才算：捲在畫面外、或被捲動框裁掉的不算。
2. 網頁回應錯誤（HTTP 400 以上）、頁面的程式丟出未處理的錯誤，一律拒絕拍攝。
3. 整頁展開才拍，包含把內容放在自己捲動區塊裡的頁面。展開不完就失敗，不會給一張截斷的圖。
   固定高度的捲動框是設計上就要捲動的，保持原樣。
4. 自動認出 Streamlit 應用：等它執行完畢才拍，頁面上有例外訊息就拒絕。
5. 失敗時不留下圖檔，原本的舊圖也會移除，避免過時的圖被當成證據。

--expect-text 的比對方式是「不分大小寫的子字串」，對象是網頁上的文字，包含圖表的標題與
座標軸（例如 Plotly 的圖）。所以要挑夠獨特的文字：只寫「收盤」的話，圖表標題「收盤價」
就能滿足，卡片沒做出來也拍得出證據。

限制：
- 畫在畫布（canvas）上的內容不是文字，--expect-text 看不到，只能靠看圖。
  Streamlit 的互動式資料表格（st.dataframe）是這樣畫的；st.table 與 Plotly 的圖不是。
- Streamlit 遇到不存在的頁面網址會顯示首頁而不是報錯，所以 --expect-text 要指定
  那一頁才有的內容。
- 「文字在不在圖上」是依版面位置推算的，不是真的去讀圖。被別的東西蓋住、透明、
  顏色與背景相同這類情況推算不出來。所以拍完一定要有人打開圖來看。

需要本機安裝 Google Chrome。相依套件由 uv 依檔頭的宣告自動安裝。
"""

from __future__ import annotations

import argparse
import sys
import time
from pathlib import Path

from playwright.sync_api import Error as PlaywrightError
from playwright.sync_api import Page, sync_playwright

WIDTH = 1440  # 截圖寬度固定，不同 MR 的圖才能互相比較
MAX_HEIGHT = 12000  # 展開整頁時的高度上限
SETTLE_SECONDS = 0.3  # 一般網頁就緒後再等這麼久才拍
QUIET_SECONDS = 1.0  # Streamlit 執行完畢後要維持不動這麼久才算就緒，讓圖表畫完

# Streamlit 的伺服器固定提供這個健康檢查路徑，用它來認出 Streamlit，比看頁面結構可靠。
IS_STREAMLIT_JS = """
async () => {
  try {
    const response = await fetch(new URL('_stcore/health', location.href));
    return response.ok && (await response.text()).trim() === 'ok';
  } catch (error) {
    return false;
  }
}
"""
# Streamlit 把執行狀態寫在最外層元素的屬性上。屬性不存在也算「還沒好」，
# 所以 Streamlit 日後若改了名稱，這裡會逾時失敗，而不是悄悄放行。
STREAMLIT_APP = '[data-testid="stApp"]'
STREAMLIT_BUSY_JS = """
() => {
  const app = document.querySelector('[data-testid="stApp"]');
  if (!app) return true;
  if (app.getAttribute('data-test-script-state') !== 'notRunning') return true;
  if (app.getAttribute('data-test-connection-state') !== 'CONNECTED') return true;
  return document.querySelector('[data-testid="stSkeleton"], [data-stale="true"]') !== null;
}
"""
STREAMLIT_ERROR = '[data-testid="stException"]'
# 有些頁面把內容放在自己的捲動區塊裡，整份文件不會變長。要把畫面拉高，內容才會全部露出來。
# 這一步找出候選的捲動區塊：占起始畫面一半以上高度、而且還有內容捲在外面。
# 回傳每一個被捲走的高度，並在元素上記下當時的高度，供下一步判斷它會不會跟著畫面變高。
MEASURE_SCROLLERS_JS = """
(baseHeight) => {
  const hidden = [];
  for (const el of document.querySelectorAll('body, body *')) {
    if (el.dataset.shotFixed || el.clientHeight < baseHeight * 0.5) continue;
    const extra = el.scrollHeight - el.clientHeight;
    if (extra <= 0) continue;
    const overflow = getComputedStyle(el).overflowY;
    if (overflow !== 'auto' && overflow !== 'scroll') continue;
    el.dataset.shotHeight = String(el.clientHeight);
    hidden.push(extra);
  }
  return hidden;
}
"""
# 畫面拉高之後，高度沒有跟著變的區塊是固定高度的捲動框（設計上就是要捲動的），標記起來不再理它。
# 回傳每個區塊是否跟著變高，順序與上一步相同。
MARK_FIXED_SCROLLERS_JS = """
() => {
  const grew = [];
  for (const el of document.querySelectorAll('[data-shot-height]')) {
    const taller = el.clientHeight > Number(el.dataset.shotHeight);
    if (!taller) el.dataset.shotFixed = '1';
    delete el.dataset.shotHeight;
    grew.push(taller);
  }
  return grew;
}
"""
# 這段文字有沒有落在會被拍下來的範圍裡。瀏覽器把捲到畫面外、或被捲動框裁掉的內容仍然算
# 「可見」，但圖上看不到。這裡量的是文字本身的位置，不是包住它的整個元素：一個很高的元素
# 可能只有上半截在畫面裡，文字卻在下半截。
# 做法：取出文字的每一小塊範圍，與每一層會裁切的祖先取交集，最後與拍攝範圍取交集。
IN_SHOT_JS = """
(el, [text, viewportOnly]) => {
  const rects = [];
  const needle = text.toLowerCase();
  const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const at = node.data.toLowerCase().indexOf(needle);
    if (at < 0) continue;
    const range = document.createRange();
    range.setStart(node, at);
    range.setEnd(node, at + text.length);
    rects.push(...range.getClientRects());
  }
  // 文字跨了好幾個節點時，找不到單一節點，退而用整個元素的範圍。
  if (rects.length === 0) rects.push(el.getBoundingClientRect());

  const clips = [];
  for (let parent = el.parentElement; parent; parent = parent.parentElement) {
    // html 與 body 的 overflow 會轉給整個視窗，不會裁掉截圖的內容。
    if (parent === document.body || parent === document.documentElement) continue;
    const style = getComputedStyle(parent);
    if (style.overflowX !== 'visible' || style.overflowY !== 'visible') clips.push(parent.getBoundingClientRect());
  }
  // 拍攝範圍：只拍起始畫面時是視窗；整頁時是整份文件。座標都以視窗左上角為原點。
  const page = document.documentElement;
  clips.push(viewportOnly
    ? { top: 0, left: 0, bottom: window.innerHeight, right: window.innerWidth }
    : { top: -window.scrollY, left: -window.scrollX,
        bottom: page.scrollHeight - window.scrollY, right: page.scrollWidth - window.scrollX });

  return rects.some((rect) => {
    let { top, bottom, left, right } = rect;
    for (const clip of clips) {
      top = Math.max(top, clip.top);
      bottom = Math.min(bottom, clip.bottom);
      left = Math.max(left, clip.left);
      right = Math.min(right, clip.right);
    }
    return right - left >= 1 && bottom - top >= 1;
  });
}
"""


class ShotError(Exception):
    """拍攝條件不成立。訊息會直接顯示給使用者。"""


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="把網頁拍成 PNG，作為 MR 的成果證據。")
    parser.add_argument("url", help="要拍的網址")
    parser.add_argument("out", help="輸出的 PNG 路徑")
    parser.add_argument("--expect-text", action="append", required=True, metavar="文字", help="畫面上必須看得到這段文字。至少指定一個，可重複")
    parser.add_argument("--fail-on-text", action="append", default=[], metavar="文字", help="畫面上出現這段文字就失敗，可重複")
    parser.add_argument("--click", action="append", default=[], metavar="文字", help="拍之前先點一下這段文字（例如分頁標籤），可重複，依序執行")
    parser.add_argument("--streamlit", action="store_true", help="聲明這一頁是 Streamlit。平常會自動認出來；加上這個選項，認不出來時就失敗")
    parser.add_argument("--height", type=int, default=900, help="起始畫面高度，預設 900。整頁會自動展開")
    parser.add_argument("--viewport-only", action="store_true", help="只拍起始畫面的範圍，不展開整頁")
    parser.add_argument("--timeout", type=float, default=30.0, help="每個等待步驟的秒數上限，預設 30")
    return parser.parse_args(argv)


def launch(playwright):
    """優先用本機的 Google Chrome，沒有才用 Playwright 自己下載的瀏覽器。"""
    errors = []
    for options in ({"channel": "chrome"}, {}):
        try:
            return playwright.chromium.launch(headless=True, **options)
        except PlaywrightError as exc:
            errors.append(str(exc).splitlines()[0])
    raise ShotError(
        "找不到可用的瀏覽器。請安裝 Google Chrome，或執行："
        "uv run --with playwright playwright install chromium\n" + "\n".join(errors)
    )


def settle(page: Page, streamlit: bool, timeout: float) -> None:
    """等頁面畫完。Streamlit 要等它執行完畢並維持不動一小段時間；其他網頁短暫等一下。"""
    if not streamlit:
        page.wait_for_timeout(SETTLE_SECONDS * 1000)
        return
    page.wait_for_selector(STREAMLIT_APP, state="visible", timeout=timeout * 1000)
    deadline = time.monotonic() + timeout
    idle_since = None
    while time.monotonic() < deadline:
        if page.evaluate(STREAMLIT_BUSY_JS):
            idle_since = None
        else:
            idle_since = idle_since or time.monotonic()
            if time.monotonic() - idle_since >= QUIET_SECONDS:
                return
        page.wait_for_timeout(100)
    raise ShotError(f"等了 {timeout:g} 秒，Streamlit 頁面仍在執行或尚未連線。")


def expand(page: Page, start: int, streamlit: bool, timeout: float) -> None:
    """把畫面拉高，讓頁面層級的捲動區塊露出全部內容。

    固定高度的捲動框（例如一個 600 像素高的清單）不會跟著畫面變高。那是設計上就要捲動的，
    保持原樣；它裡面捲在外面的文字，--expect-text 不會算數。
    展開不完就失敗：寧可沒有圖，也不要一張少了下半段、看起來卻像整頁的圖。
    """
    height = start
    for _ in range(5):
        hidden = page.evaluate(MEASURE_SCROLLERS_JS, start)
        if not hidden:
            return
        if height >= MAX_HEIGHT:
            break
        trial = min(height + max(hidden), MAX_HEIGHT)
        page.set_viewport_size({"width": WIDTH, "height": trial})
        settle(page, streamlit, timeout)
        grew = page.evaluate(MARK_FIXED_SCROLLERS_JS)
        # 高度只依「會跟著變高」的區塊決定。全都是固定高度的捲動框時，退回原本的高度。
        needed = [extra for extra, taller in zip(hidden, grew) if taller]
        target = min(height + max(needed), MAX_HEIGHT) if needed else height
        if target != trial:
            page.set_viewport_size({"width": WIDTH, "height": target})
            settle(page, streamlit, timeout)
        height = target
    raise ShotError(
        f"頁面無法完全展開：還有內容捲在畫面外，或超過高度上限 {MAX_HEIGHT}。"
        "請改用 --viewport-only 拍局部，或分成幾張來拍。"
    )


def find_problems(page: Page, args: argparse.Namespace, streamlit: bool, script_errors: list[str]) -> list[str]:
    """回傳畫面不符合拍攝條件的理由。空的代表可以拍。"""
    problems = [f"頁面的程式丟出未處理的錯誤：{error.splitlines()[0][:200]}" for error in script_errors if error]
    if streamlit:
        for box in page.locator(STREAMLIT_ERROR).all():
            first_line = (box.inner_text().strip().splitlines() or ["（沒有訊息）"])[0]
            problems.append(f"頁面上有未處理的錯誤：{first_line[:200]}")
    body = page.locator("body").inner_text()
    for text in args.fail_on_text:
        if text in body:
            problems.append(f"畫面上出現了不該有的文字：{text}")
    for text in args.expect_text:
        visible = [match for match in page.get_by_text(text).all() if match.is_visible()]
        if not visible:
            problems.append(f"畫面上看不到預期的文字：{text}")
        elif not any(match.evaluate(IN_SHOT_JS, [text, args.viewport_only]) for match in visible):
            problems.append(f"畫面上看不到預期的文字：{text}（它在頁面上，但不在拍下來的範圍裡）")
    return problems


def shoot(args: argparse.Namespace, part: Path) -> str:
    """開瀏覽器、等頁面就緒、檢查拍攝條件，然後把圖存到 part。回傳頁面標題。"""
    with sync_playwright() as playwright:
        browser = launch(playwright)
        try:
            context = browser.new_context(
                viewport={"width": WIDTH, "height": args.height},
                locale="zh-TW",
                reduced_motion="reduce",
            )
            page = context.new_page()
            page.set_default_timeout(args.timeout * 1000)
            script_errors: list[str] = []
            page.on("pageerror", lambda error: script_errors.append(str(error) or "（沒有訊息）"))

            response = page.goto(args.url, wait_until="load")
            if response is not None and response.status >= 400:
                raise ShotError(f"網頁回應錯誤：HTTP {response.status}")
            streamlit = bool(page.evaluate(IS_STREAMLIT_JS))
            if args.streamlit and not streamlit:
                raise ShotError("指定了 --streamlit，但這個網址不是 Streamlit 應用（健康檢查路徑沒有回應）。")

            settle(page, streamlit, args.timeout)
            for text in args.click:
                page.get_by_text(text, exact=True).first.click()
                settle(page, streamlit, args.timeout)
            if not args.viewport_only:
                expand(page, args.height, streamlit, args.timeout)

            problems = find_problems(page, args, streamlit, script_errors)
            if problems:
                raise ShotError("\n".join(problems))
            page.screenshot(path=str(part), full_page=not args.viewport_only, animations="disabled", type="png")
            return page.title()
        finally:
            browser.close()


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    out = Path(args.out)
    part = out.with_name(out.name + ".part")
    out.parent.mkdir(parents=True, exist_ok=True)
    # 先移除舊圖：這次拍不成，就不該有圖留在原地被當成證據。
    out.unlink(missing_ok=True)
    try:
        title = shoot(args, part)
    except (ShotError, PlaywrightError) as exc:
        part.unlink(missing_ok=True)
        print(f"截圖失敗：{args.url}", file=sys.stderr)
        for line in str(exc).splitlines():
            print(f"  {line}", file=sys.stderr)
        return 1
    part.replace(out)
    print(f"已截圖：{out}｜頁面標題：{title}｜{out.stat().st_size // 1024} KB｜畫面上確認有：{'、'.join(args.expect_text)}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
