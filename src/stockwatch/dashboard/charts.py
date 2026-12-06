"""看板上的圖表。只負責把資料畫成圖，不計算任何指標。"""

from __future__ import annotations

import pandas as pd
import plotly.graph_objects as go
from plotly.subplots import make_subplots

# 預設紅漲綠跌（設計方案第 7 節）。
UP_COLOR = "#d93025"
DOWN_COLOR = "#1e8e3e"


def daily_chart(bars: pd.DataFrame, symbol: str) -> go.Figure:
    """日線圖：上面是 K 線，下面是成交量。bars 的欄位是 models.DAILY_BAR_COLUMNS。

    日期欄是日期或時間戳記都可以。一律只取日期來畫：時間戳記帶著幾點幾分時，
    跳過沒資料的日子會留下零碎的空隙。
    """
    days = trading_days(bars)
    fig = make_subplots(rows=2, cols=1, shared_xaxes=True, row_heights=[0.75, 0.25], vertical_spacing=0.03)
    fig.add_trace(
        go.Candlestick(
            x=days,
            open=bars["open"],
            high=bars["high"],
            low=bars["low"],
            close=bars["close"],
            name="日線",
            increasing={"line": {"color": UP_COLOR}, "fillcolor": UP_COLOR},
            decreasing={"line": {"color": DOWN_COLOR}, "fillcolor": DOWN_COLOR},
        ),
        row=1,
        col=1,
    )
    up = candle_directions(bars)
    fig.add_trace(
        go.Bar(
            x=days,
            y=bars["volume"],
            name="成交量",
            marker_color=[UP_COLOR if is_up else DOWN_COLOR for is_up in up],
        ),
        row=2,
        col=1,
    )
    fig.update_layout(
        title=f"{symbol} 日線（近一年）",
        showlegend=False,
        xaxis_rangeslider_visible=False,
        height=620,
        margin={"l": 40, "r": 20, "t": 60, "b": 30},
    )
    fig.update_yaxes(title_text="價格（美元）", row=1, col=1)
    fig.update_yaxes(title_text="成交量（股）", row=2, col=1)
    # 沒有資料的日子（週末與休市日）不留空白。座標軸的日期寫成 2026-01，不用英文月份；
    # 滑鼠移到 K 線上時顯示完整的日期，才知道是哪一天。
    fig.update_xaxes(
        rangebreaks=[{"values": days_without_bars(bars)}], tickformat="%Y-%m", hoverformat="%Y-%m-%d"
    )
    return fig


def candle_directions(bars: pd.DataFrame) -> list[bool]:
    """每一根 K 線算漲（True）還是跌，讓成交量的顏色和 K 線一致。

    規則和 Plotly 畫 K 線時一樣：收盤高於開盤是漲，低於是跌。開盤等於收盤時，和前一天的收盤比；
    也等於前一天的收盤時，沿用前一天的方向。第一根就開盤等於收盤時算漲。
    開盤或收盤缺漏的日子 Plotly 不畫 K 線，這裡沿用前一天的方向上色，
    也不拿它當下一天比較的「前一天」。bars 要依日期由舊到新排列。
    """
    directions: list[bool] = []
    previous_close = None  # 最近一個價格完整的日子的收盤
    previous_up = True  # 最近一個價格完整的日子的方向
    for open_, close in zip(bars["open"], bars["close"], strict=True):
        if pd.isna(open_) or pd.isna(close):
            directions.append(previous_up)
            continue
        if close != open_:
            up = close > open_
        elif previous_close is None:
            up = True
        elif close != previous_close:
            up = close > previous_close
        else:
            up = previous_up
        directions.append(up)
        previous_close, previous_up = close, up
    return directions


def trading_days(bars: pd.DataFrame) -> pd.Series:
    """日線的日期欄，一律換成日期（不帶幾點幾分）。"""
    return pd.to_datetime(bars["date"]).dt.date


def days_without_bars(bars: pd.DataFrame) -> list[str]:
    """最早一根到最新一根之間，沒有日線的日子。直接看資料，不需要知道哪天休市。

    不假設資料依日期排好：範圍用最早與最新的日期，不用第一列與最後一列。
    """
    days = trading_days(bars)
    have = set(days)
    every_day = pd.date_range(days.min(), days.max(), freq="D").date
    return [day.isoformat() for day in every_day if day not in have]
