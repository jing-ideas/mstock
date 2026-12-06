"""產生示範資料：四檔虛構股票、約一年的日線。

產出的檔案已經提交進版本庫，平常不需要執行這支腳本。要改示範資料時才執行：

    uv run python scripts/make_demo_data.py

亂數的種子固定，所以每次產出的內容完全相同，截圖與測試才能重現。
股票代號與價格都是虛構的，不對應任何真實的公司。
"""

from __future__ import annotations

import csv
from datetime import date, timedelta
from pathlib import Path

import numpy as np

OUT_DIR = Path(__file__).resolve().parent.parent / "src" / "stockwatch" / "demo_data"
SEED = 20261127
FIRST_DAY = date(2025, 12, 1)
LAST_DAY = date(2026, 11, 27)

# 比較基準（大盤）不在觀察名單上，另外列在 benchmarks.csv，之後算相對強弱時用。
BENCHMARKS = {"DIDX"}

# 代號、名稱、起始價、相對大盤的倍數、自身每日波動。順序決定亂數的取用順序，改了價格就會變。
STOCKS = [
    ("DIDX", "示範大盤", 500.0, 1.0, 0.000),
    ("DEMA", "示範甲", 120.0, 1.4, 0.016),
    ("DEMB", "示範乙", 45.0, 0.8, 0.012),
    ("DEMC", "示範丙", 210.0, 1.1, 0.021),
]
MARKET_DAILY_VOL = 0.010
BASE_VOLUME = {"DIDX": 80_000_000, "DEMA": 25_000_000, "DEMB": 6_000_000, "DEMC": 12_000_000}


def weekdays(first: date, last: date) -> list[date]:
    """週一到週五。示範資料不排除美股的休市日，交易日曆在之後的 MR 才加入。"""
    days, day = [], first
    while day <= last:
        if day.weekday() < 5:
            days.append(day)
        day += timedelta(days=1)
    return days


def main() -> None:
    rng = np.random.default_rng(SEED)
    days = weekdays(FIRST_DAY, LAST_DAY)
    market = rng.normal(0.0004, MARKET_DAILY_VOL, len(days))

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for file_name, wanted in (("stocks.csv", False), ("benchmarks.csv", True)):
        with open(OUT_DIR / file_name, "w", newline="", encoding="utf-8") as f:
            writer = csv.writer(f)
            writer.writerow(["symbol", "name"])
            for symbol, name, *_ in STOCKS:
                if (symbol in BENCHMARKS) == wanted:
                    writer.writerow([symbol, name])

    with open(OUT_DIR / "daily_bars.csv", "w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerow(["symbol", "date", "open", "high", "low", "close", "volume"])
        for symbol, _name, start, beta, own_vol in STOCKS:
            returns = beta * market + rng.normal(0.0, own_vol, len(days)) if own_vol else market
            prev_close = start
            for day, ret in zip(days, returns, strict=True):
                open_ = round(prev_close * (1 + rng.normal(0.0, 0.003)), 2)
                close = round(prev_close * (1 + ret), 2)
                wiggle = abs(rng.normal(0.0, 0.006))
                high = round(max(open_, close) * (1 + wiggle), 2)
                low = round(min(open_, close) * (1 - abs(rng.normal(0.0, 0.006))), 2)
                volume = int(BASE_VOLUME[symbol] * rng.lognormal(0.0, 0.25) * (1 + 8 * abs(ret)))
                writer.writerow(
                    [
                        symbol,
                        day.isoformat(),
                        f"{open_:.2f}",
                        f"{high:.2f}",
                        f"{low:.2f}",
                        f"{close:.2f}",
                        volume,
                    ]
                )
                prev_close = close


if __name__ == "__main__":
    main()
