"""資料源的介面。看板只透過這個介面拿資料，所以換資料源不必改看板。"""

from __future__ import annotations

from typing import Protocol

import pandas as pd

from stockwatch.models import Stock


class DailyBarSource(Protocol):
    """提供觀察名單與日線的資料源。"""

    label: str  # 顯示在頁首的資料來源，例如「示範資料（虛構，不是真實行情）」
    delay: str  # 顯示在頁首的延遲說明

    def stocks(self) -> list[Stock]:
        """觀察名單，依顯示順序排列。"""
        ...

    def daily_bars(self, symbol: str) -> pd.DataFrame:
        """一檔股票的日線，欄位是 models.DAILY_BAR_COLUMNS，依日期由舊到新排列。

        代號不在觀察名單上時丟出 KeyError。
        """
        ...
