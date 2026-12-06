"""看板的各個頁面。每個函式畫出一頁，資料一律從傳進來的資料源拿。"""

from __future__ import annotations

from datetime import date

import pandas as pd
import streamlit as st

from stockwatch.dashboard.charts import daily_chart
from stockwatch.providers.base import DailyBarSource

WEEKDAYS = "一二三四五六日"


def format_day(day: date) -> str:
    """2026-11-27（五）"""
    return f"{day.isoformat()}（{WEEKDAYS[day.weekday()]}）"


def last_data_day(source: DailyBarSource) -> date:
    """觀察名單裡最新的一個交易日。"""
    return max(source.daily_bars(stock.symbol)["date"].iloc[-1] for stock in source.stocks())


def render_header(source: DailyBarSource) -> None:
    """每一頁的頁首：資料來源、延遲、資料最後日期（設計方案第 7 節、第 12 節第 8 條）。"""
    st.caption(
        f"資料：{source.label}｜延遲：{source.delay}｜資料最後日期：{format_day(last_data_day(source))}"
    )


def render_home(source: DailyBarSource, stock_page: st.Page | None = None) -> None:
    """首頁「今日復盤」的雛形：觀察名單與最後收盤價。"""
    st.title("今日復盤")
    render_header(source)
    st.info("雛形：目前只有日線圖。漲跌、異常倍數、量比等數字會在之後的版本加入。")

    st.subheader("觀察名單")
    rows = []
    for stock in source.stocks():
        last = source.daily_bars(stock.symbol).iloc[-1]
        rows.append(
            {
                "代號": stock.symbol,
                "名稱": stock.name,
                "最後收盤（美元）": f"{last['close']:.2f}",
                "日期": format_day(last["date"]),
            }
        )
    st.table(pd.DataFrame(rows).set_index("代號"))

    if stock_page is not None:
        st.markdown("**看個股的日線圖**")
        columns = st.columns(len(rows))
        for column, row in zip(columns, rows, strict=True):
            with column:
                st.page_link(
                    stock_page,
                    label=f"{row['代號']} {row['名稱']}",
                    query_params={"symbol": row["代號"]},
                )


def render_stock(source: DailyBarSource) -> None:
    """個股頁：一年日線圖與成交量。要看哪一檔由網址的 symbol 參數決定。"""
    stocks = source.stocks()
    symbols = [stock.symbol for stock in stocks]
    symbol = st.query_params.get("symbol", symbols[0])
    if symbol not in symbols:
        st.title("個股")
        render_header(source)
        st.error(f"觀察名單裡沒有代號 {symbol}。可以看的有：{'、'.join(symbols)}")
        return

    st.title(f"{symbol} {stocks[symbols.index(symbol)].name}")
    render_header(source)
    chosen = st.selectbox(
        "換一檔股票",
        symbols,
        index=symbols.index(symbol),
        format_func=lambda s: f"{s} {stocks[symbols.index(s)].name}",
    )
    if chosen != symbol:
        st.query_params["symbol"] = chosen
        st.rerun()
    st.plotly_chart(daily_chart(source.daily_bars(symbol), symbol), width="stretch")
