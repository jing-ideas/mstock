"""測試用：直接用標準函式庫讀示範資料的 CSV。

預期值從這裡算，不經過被測的程式（pandas 與 FakeSource），兩條路各自算出來再比對。
"""

from __future__ import annotations

import csv
from pathlib import Path

DEMO_DIR = Path(__file__).resolve().parent.parent / "src" / "stockwatch" / "providers" / "demo_data"


def rows(name: str) -> list[dict[str, str]]:
    with open(DEMO_DIR / name, encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def bars_of(symbol: str) -> list[dict[str, str]]:
    return [row for row in rows("daily_bars.csv") if row["symbol"] == symbol]
