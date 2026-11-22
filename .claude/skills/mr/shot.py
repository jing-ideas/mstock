# /// script
# requires-python = ">=3.10"
# dependencies = ["playwright>=1.45"]
# ///
"""把網頁拍成 PNG，作為 MR 的成果證據。

用法：
    uv run .claude/skills/mr/shot.py <網址> <輸出.png> [選項]

這支工具與專案無關。它讓截圖不只是一張圖，而是有鑑別力的證據：

1. 等頁面真的畫完才拍。加上 --streamlit 會等 Streamlit 執行完畢。
2. 頁面上有未處理的錯誤就拒絕拍攝。
3. --expect-text 指定的文字必須出現在畫面上，否則失敗。
   功能沒做出來，就拍不出證據。
4. 失敗時不留下圖檔，原本的舊圖也會被移除，避免過時的圖被當成證據。

限制：畫在畫布（canvas）上的內容不是文字，--expect-text 看不到，只能靠看圖。
多數圖表與 Streamlit 的資料表格都是這樣。

需要本機安裝 Google Chrome。相依套件由 uv 依檔頭的宣告自動安裝。
"""

from __future__ import annotations

import argparse
import sys
import time
from pathlib import Path

from playwright.sync_api import Error as PlaywrightError
from playwright.sync_api import Page, sync_playwright

# Streamlit 把執行狀態寫在最外層元素的屬性上。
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
# Streamlit 的內容在自己的捲動容器裡，整份文件不會變長。量出被捲走的高度，用來展開畫面。
STREAMLIT_OVERFLOW_JS = """
() => {
  let extra = 0;
  for (const el of document.querySelectorAll('[data-testid="stMain"], [data-testid="stSidebarContent"], section.main')) {
    extra = Math.max(extra, el.scrollHeight - el.clientHeight);
  }
  return extra;
}
"""
STREAMLIT_ERROR = '[data-testid="stException"]'


class ShotError(Exception):
    """拍攝條件不成立。訊息會直接顯示給使用者。"""


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="把網頁拍成 PNG，作為 MR 的成果證據。")
    parser.add_argument("url", help="要拍的網址")
    parser.add_argument("out", help="輸出的 PNG 路徑")
    parser.add_argument("--streamlit", action="store_true", help="頁面是 Streamlit：等它執行完、展開整頁、有例外就失敗")
    parser.add_argument("--expect-text", action="append", default=[], metavar="文字", help="畫面上必須看得到這段文字，可重複指定")
    parser.add_argument("--fail-on-text", action="append", default=[], metavar="文字", help="畫面上出現這段文字就失敗，可重複指定")
    parser.add_argument("--wait-for", action="append", default=[], metavar="選擇器", help="等這個 CSS 選擇器出現才拍，可重複指定")
    parser.add_argument("--click", action="append", default=[], metavar="文字", help="拍之前先點一下這段文字（例如分頁標籤），可重複指定，依序執行")
    parser.add_argument("--width", type=int, default=1440, help="畫面寬度，預設 1440")
    parser.add_argument("--height", type=int, default=900, help="起始畫面高度，預設 900。整頁會自動展開")
    parser.add_argument("--scale", type=float, default=1.0, help="像素倍率，預設 1。調高會讓圖檔變大")
    parser.add_argument("--viewport-only", action="store_true", help="只拍起始畫面的範圍，不展開整頁")
    parser.add_argument("--timeout", type=float, default=30.0, help="每個等待步驟的秒數上限，預設 30")
    parser.add_argument("--settle", type=float, default=1.0, help="一切就緒後再等幾秒才拍，讓圖表畫完，預設 1")
    parser.add_argument("--max-height", type=int, default=12000, help="展開整頁時的高度上限，預設 12000")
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
        "uv run --with playwright playwright install chromium\n  " + "\n  ".join(errors)
    )


def wait_streamlit(page: Page, timeout: float) -> None:
    """等 Streamlit 執行完畢，而且維持不動一小段時間。"""
    page.wait_for_selector(STREAMLIT_APP, state="visible", timeout=timeout * 1000)
    deadline = time.monotonic() + timeout
    idle_since = None
    while time.monotonic() < deadline:
        if page.evaluate(STREAMLIT_BUSY_JS):
            idle_since = None
        else:
            idle_since = idle_since or time.monotonic()
            if time.monotonic() - idle_since >= 0.8:
                return
        page.wait_for_timeout(100)
    raise ShotError(f"等了 {timeout:g} 秒，Streamlit 頁面仍在執行或尚未連線。")


def expand_streamlit(page: Page, args: argparse.Namespace) -> None:
    """把畫面拉高到內容的全長。拉高後版面可能重排，所以最多重複幾次。"""
    height = args.height
    for _ in range(4):
        extra = page.evaluate(STREAMLIT_OVERFLOW_JS)
        if extra <= 0:
            return
        height = min(height + extra, args.max_height)
        page.set_viewport_size({"width": args.width, "height": height})
        wait_streamlit(page, args.timeout)
        if height >= args.max_height:
            print(f"注意：頁面超過高度上限 {args.max_height}，截圖只到這個高度。", file=sys.stderr)
            return


def check_page(page: Page, args: argparse.Namespace) -> list[str]:
    """回傳畫面不符合拍攝條件的理由。空的代表可以拍。"""
    problems = []
    if args.streamlit:
        for box in page.locator(STREAMLIT_ERROR).all():
            first_line = (box.inner_text().strip().splitlines() or ["（沒有訊息）"])[0]
            problems.append(f"頁面上有未處理的錯誤：{first_line[:200]}")
    body = page.locator("body").inner_text()
    for text in args.fail_on_text:
        if text in body:
            problems.append(f"畫面上出現了不該有的文字：{text}")
    for text in args.expect_text:
        matches = page.get_by_text(text)
        if not any(m.is_visible() for m in matches.all()):
            problems.append(f"畫面上看不到預期的文字：{text}")
    return problems


def shoot(args: argparse.Namespace, part: Path) -> str:
    """開瀏覽器、等頁面就緒、檢查拍攝條件，然後把圖存到 part。回傳頁面標題。"""
    with sync_playwright() as playwright:
        browser = launch(playwright)
        try:
            context = browser.new_context(
                viewport={"width": args.width, "height": args.height},
                device_scale_factor=args.scale,
                locale="zh-TW",
                reduced_motion="reduce",
            )
            page = context.new_page()
            page.set_default_timeout(args.timeout * 1000)
            page.goto(args.url, wait_until="load")
            if args.streamlit:
                wait_streamlit(page, args.timeout)
            for selector in args.wait_for:
                page.wait_for_selector(selector, state="visible")
            for text in args.click:
                page.get_by_text(text, exact=True).first.click()
                if args.streamlit:
                    wait_streamlit(page, args.timeout)
            if args.streamlit and not args.viewport_only:
                expand_streamlit(page, args)
            page.wait_for_timeout(args.settle * 1000)

            problems = check_page(page, args)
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
    checked = "、".join(args.expect_text) if args.expect_text else "（未指定）"
    print(f"已截圖：{out}｜頁面標題：{title}｜{out.stat().st_size // 1024} KB｜畫面上確認有：{checked}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
