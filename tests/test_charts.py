"""日線圖：畫的是傳進去的資料，顏色是紅漲綠跌。"""

from __future__ import annotations

from demo_csv import bars_of
from stockwatch.dashboard.charts import DOWN_COLOR, UP_COLOR, daily_chart
from stockwatch.providers.fake import FakeSource


def test_chart_draws_every_bar_of_the_year():
    fig = daily_chart(FakeSource().daily_bars("DEMA"), "DEMA")
    candle, volume = fig.data
    expected = bars_of("DEMA")
    assert candle.type == "candlestick" and volume.type == "bar"
    assert len(candle.x) == len(volume.x) == len(expected)
    assert [f"{c:.2f}" for c in candle.close] == [row["close"] for row in expected]
    assert list(volume.y) == [int(row["volume"]) for row in expected]
    assert fig.layout.title.text == "DEMA 日線（近一年）"


def test_red_up_green_down():
    fig = daily_chart(FakeSource().daily_bars("DEMA"), "DEMA")
    candle, volume = fig.data
    assert candle.increasing.line.color == UP_COLOR == "#d93025"
    assert candle.decreasing.line.color == DOWN_COLOR == "#1e8e3e"
    expected = bars_of("DEMA")
    colors = [UP_COLOR if float(r["close"]) >= float(r["open"]) else DOWN_COLOR for r in expected]
    assert list(volume.marker.color) == colors
