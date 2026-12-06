"""程式內部共用的資料格式。看板與流程只認得這裡的格式，不認得任何廠商的格式。"""

from __future__ import annotations

from dataclasses import dataclass

# 日線資料表的欄位。日期是美東的交易日；價格是美元；成交量是股數。
DAILY_BAR_COLUMNS = ["date", "open", "high", "low", "close", "volume"]


@dataclass(frozen=True)
class Stock:
    """觀察名單上的一檔股票。"""

    symbol: str  # 代號，例如 DEMA
    name: str  # 顯示用的名稱
