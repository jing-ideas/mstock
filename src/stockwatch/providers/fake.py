"""示範資料源：讀取套件內附的虛構資料，供示範、測試與截圖使用。

資料由 scripts/make_demo_data.py 產生，股票代號與價格都是虛構的。
"""

from __future__ import annotations

from functools import cache
from importlib import resources

import pandas as pd

from stockwatch.models import DAILY_BAR_COLUMNS, Stock

_DATA = resources.files("stockwatch.providers") / "demo_data"


class FakeSource:
    """實作 providers.base.DailyBarSource。"""

    label = "示範資料（虛構，不是真實行情）"
    delay = "不適用"

    def stocks(self) -> list[Stock]:
        table = _read_csv("stocks.csv")
        return [Stock(symbol=row.symbol, name=row.name) for row in table.itertuples(index=False)]

    def daily_bars(self, symbol: str) -> pd.DataFrame:
        bars = _read_csv("daily_bars.csv")
        rows = bars[bars["symbol"] == symbol]
        if rows.empty:
            raise KeyError(symbol)
        rows = rows.assign(date=pd.to_datetime(rows["date"]).dt.date)
        return rows[DAILY_BAR_COLUMNS].sort_values("date").reset_index(drop=True)


@cache
def _read_csv(name: str) -> pd.DataFrame:
    with (_DATA / name).open(encoding="utf-8") as f:
        return pd.read_csv(f)
