"""示範資料：讀取套件內附的虛構資料，供示範、測試與截圖使用。

資料由 scripts/make_demo_data.py 產生，股票代號與價格都是虛構的。

現在看板直接讀這份資料。資料庫做好之後，示範模式會改成先把這份資料寫進暫時的資料庫，
看板一律讀資料庫，示範與正式資料走同一條路。
"""

from __future__ import annotations

from datetime import date
from functools import cache
from importlib import resources

import pandas as pd

from stockwatch.models import DAILY_BAR_COLUMNS, Stock

_DATA = resources.files("stockwatch") / "demo_data"


class DemoData:
    """實作 dashboard.data.DashboardData。"""

    label = "示範資料（虛構，不是真實行情）"
    delay = "不適用"

    def stocks(self) -> list[Stock]:
        table = _read_csv("stocks.csv")
        return [Stock(symbol=row.symbol, name=row.name) for row in table.itertuples(index=False)]

    def daily_bars(self, symbol: str) -> pd.DataFrame:
        bars = _bars()
        rows = bars[bars["symbol"] == symbol]
        if rows.empty:
            raise KeyError(symbol)
        return rows[DAILY_BAR_COLUMNS].reset_index(drop=True)

    def last_date(self) -> date:
        return _bars()["date"].max()


@cache
def _bars() -> pd.DataFrame:
    """全部的日線，日期轉成日期型別，依代號與日期排好。只讀一次。"""
    bars = _read_csv("daily_bars.csv")
    bars["date"] = pd.to_datetime(bars["date"]).dt.date
    return bars.sort_values(["symbol", "date"]).reset_index(drop=True)


@cache
def _read_csv(name: str) -> pd.DataFrame:
    with (_DATA / name).open(encoding="utf-8") as f:
        return pd.read_csv(f)
