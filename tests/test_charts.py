"""日線圖：畫的是傳進去的資料，顏色是紅漲綠跌，沒有資料的日子不留空白。"""

from __future__ import annotations

from datetime import date, timedelta

import pandas as pd

from demo_csv import bars_of
from stockwatch.dashboard.charts import DOWN_COLOR, UP_COLOR, daily_chart, days_without_bars
from stockwatch.demo import DemoData


def test_chart_draws_every_bar_of_the_year():
    fig = daily_chart(DemoData().daily_bars("DEMA"), "DEMA")
    candle, volume = fig.data
    expected = bars_of("DEMA")
    assert candle.type == "candlestick" and volume.type == "bar"
    assert len(candle.x) == len(volume.x) == len(expected)
    assert [f"{c:.2f}" for c in candle.close] == [row["close"] for row in expected]
    assert list(volume.y) == [int(row["volume"]) for row in expected]
    assert fig.layout.title.text == "DEMA 日線（近一年）"


def test_red_up_green_down():
    fig = daily_chart(DemoData().daily_bars("DEMA"), "DEMA")
    candle, volume = fig.data
    assert candle.increasing.line.color == UP_COLOR == "#d93025"
    assert candle.decreasing.line.color == DOWN_COLOR == "#1e8e3e"
    expected = bars_of("DEMA")
    colors = [UP_COLOR if float(r["close"]) >= float(r["open"]) else DOWN_COLOR for r in expected]
    assert list(volume.marker.color) == colors


def test_days_without_bars_are_skipped():
    """示範資料只有週一到週五，所以要跳過的正好是其間所有的週六與週日。"""
    fig = daily_chart(DemoData().daily_bars("DEMA"), "DEMA")
    skipped = list(fig.layout.xaxis.rangebreaks[0]["values"])
    first, last = date(2025, 12, 1), date(2026, 11, 27)
    weekends = [first + timedelta(days=n) for n in range((last - first).days + 1)]
    assert skipped == [d.isoformat() for d in weekends if d.weekday() >= 5]


def test_hover_shows_the_full_date():
    """座標軸只寫到月，滑鼠移到 K 線上時要看得到是哪一天。"""
    fig = daily_chart(DemoData().daily_bars("DEMA"), "DEMA")
    assert fig.layout.xaxis.tickformat == "%Y-%m"
    assert fig.layout.xaxis.hoverformat == "%Y-%m-%d"


def test_timestamp_dates_give_the_same_skipped_days():
    """日期欄是時間戳記時，要跳過的日子和日期欄是日期時一樣，不會把每一天都跳過。"""
    bars = DemoData().daily_bars("DEMA")
    as_dates = days_without_bars(bars)
    as_timestamps = days_without_bars(bars.assign(date=pd.to_datetime(bars["date"])))
    assert as_timestamps == as_dates
    calendar_days = (date(2026, 11, 27) - date(2025, 12, 1)).days + 1
    assert len(as_dates) == calendar_days - len(bars)  # 其間的每一天，扣掉有日線的 260 天


def test_a_holiday_is_skipped_too():
    """休市日也沒有日線，一樣跳過：圖表直接看資料，不需要知道哪天休市。"""
    days = [date(2026, 11, 25), date(2026, 11, 27)]  # 11-26 感恩節沒有資料
    bars = pd.DataFrame(
        {
            "date": days,
            "open": [1.0, 1.0],
            "high": [2.0, 2.0],
            "low": [0.5, 0.5],
            "close": [1.5, 1.5],
            "volume": [10, 10],
        }
    )
    fig = daily_chart(bars, "TEST")
    assert list(fig.layout.xaxis.rangebreaks[0]["values"]) == ["2026-11-26"]


def test_unsorted_bars_give_the_same_skipped_days():
    """資料沒有依日期排好（例如新的在前面）時，要跳過的日子一樣。"""
    bars = DemoData().daily_bars("DEMA")
    newest_first = bars.iloc[::-1].reset_index(drop=True)
    assert days_without_bars(newest_first) == days_without_bars(bars)


def test_timestamps_with_time_of_day_are_drawn_as_dates():
    """日期欄帶著幾點幾分（例如美東下午四點收盤）時，圖上一律只畫日期，跳過的日子才會整天對齊。"""
    bars = DemoData().daily_bars("DEMA")
    stamped = bars.assign(date=pd.to_datetime(bars["date"]) + pd.Timedelta(hours=16))
    candle, volume = daily_chart(stamped, "DEMA").data
    expected = [d.isoformat() for d in bars["date"]]
    assert [pd.Timestamp(x).date().isoformat() for x in candle.x] == expected
    assert all(pd.Timestamp(x) == pd.Timestamp(x).normalize() for x in candle.x), "不帶幾點幾分"
    assert len(volume.x) == len(expected)
