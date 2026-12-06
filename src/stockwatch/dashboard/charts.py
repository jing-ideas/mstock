"""看板上的圖表。只負責把資料畫成圖，不計算任何指標。"""

from __future__ import annotations

import pandas as pd
import plotly.graph_objects as go
from plotly.subplots import make_subplots

# 預設紅漲綠跌（設計方案第 7 節）。
UP_COLOR = "#d93025"
DOWN_COLOR = "#1e8e3e"


def daily_chart(bars: pd.DataFrame, symbol: str) -> go.Figure:
    """日線圖：上面是 K 線，下面是成交量。bars 的欄位是 models.DAILY_BAR_COLUMNS。"""
    fig = make_subplots(rows=2, cols=1, shared_xaxes=True, row_heights=[0.75, 0.25], vertical_spacing=0.03)
    fig.add_trace(
        go.Candlestick(
            x=bars["date"],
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
    up = bars["close"] >= bars["open"]
    fig.add_trace(
        go.Bar(
            x=bars["date"],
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
    # 沒有資料的日子（週末與休市日）不留空白。日期寫成 2026-01，不用英文月份。
    fig.update_xaxes(rangebreaks=[{"values": days_without_bars(bars)}], tickformat="%Y-%m")
    return fig


def days_without_bars(bars: pd.DataFrame) -> list[str]:
    """第一根到最後一根之間，沒有日線的日子。直接看資料，不需要知道哪天休市。"""
    have = set(bars["date"])
    every_day = pd.date_range(bars["date"].iloc[0], bars["date"].iloc[-1], freq="D").date
    return [day.isoformat() for day in every_day if day not in have]
