"""看板讀資料的介面。看板只透過這個介面拿資料。

依設計方案第 2 節，正式的資料流是「資料源 → 每日批次 → 資料庫 → 看板」：看板讀的是資料庫，
不直接連資料源。所以之後由資料庫實作這個介面，頁面不必改。現在只有示範資料（stockwatch.demo）。
"""

from __future__ import annotations

from datetime import date
from typing import Protocol

import pandas as pd

from stockwatch.models import Stock


class DashboardData(Protocol):
    """看板需要的資料：觀察名單、日線、頁首要顯示的資料說明。"""

    label: str  # 頁首的資料來源，例如「示範資料（虛構，不是真實行情）」
    delay: str  # 頁首的延遲說明

    def stocks(self) -> list[Stock]:
        """觀察名單，依顯示順序排列。不含大盤這類比較基準。"""
        ...

    def daily_bars(self, symbol: str) -> pd.DataFrame:
        """一檔股票的日線，欄位是 models.DAILY_BAR_COLUMNS，依日期由舊到新排列。

        沒有這個代號的資料時丟出 KeyError。
        """
        ...

    def last_date(self) -> date:
        """資料裡最新的交易日，顯示在頁首。"""
        ...
