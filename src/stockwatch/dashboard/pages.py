"""看板的各個頁面。每個函式畫出一頁，資料一律從傳進來的 DashboardData 拿。"""

from __future__ import annotations

from datetime import date

import pandas as pd
import streamlit as st

from stockwatch.dashboard.charts import daily_chart
from stockwatch.dashboard.data import DashboardData

WEEKDAYS = "一二三四五六日"


def format_day(day: date) -> str:
    """2026-11-27（五）"""
    return f"{day.isoformat()}（{WEEKDAYS[day.weekday()]}）"


def bars_or_none(data: DashboardData, symbol: str) -> pd.DataFrame | None:
    """一檔股票的日線；還沒有任何日線時回傳 None（例如剛加進名單、每日批次還沒跑過）。

    介面約定沒有資料時丟出 KeyError；空的表格也一併當成沒有資料。
    """
    try:
        bars = data.daily_bars(symbol)
    except KeyError:
        return None
    return None if bars.empty else bars


def render_header(data: DashboardData) -> None:
    """每一頁的頁首：資料來源、延遲、資料最後日期（設計方案第 7 節、第 12 節第 8 條）。"""
    st.caption(f"資料：{data.label}｜延遲：{data.delay}｜資料最後日期：{format_day(data.last_date())}")


def render_home(data: DashboardData, stock_page: st.Page) -> None:
    """首頁「今日復盤」的雛形：觀察名單與最後收盤價，以及到各檔個股頁的連結。"""
    st.title("今日復盤")
    render_header(data)
    st.info("雛形：目前只有日線圖。漲跌、異常倍數、量比等數字會在之後的版本加入。")

    st.subheader("觀察名單")
    stocks = data.stocks()
    if not stocks:
        st.warning("觀察名單是空的。")
        return
    rows = []
    for stock in stocks:
        bars = bars_or_none(data, stock.symbol)
        if bars is None:
            rows.append(
                {"代號": stock.symbol, "名稱": stock.name, "最後收盤（美元）": "還沒有資料", "日期": ""}
            )
            continue
        last = bars.iloc[-1]
        rows.append(
            {
                "代號": stock.symbol,
                "名稱": stock.name,
                "最後收盤（美元）": f"{last['close']:.2f}",
                "日期": format_day(last["date"]),
            }
        )
    st.table(pd.DataFrame(rows).set_index("代號"))

    st.markdown("**看個股的日線圖**")
    for column, stock in zip(st.columns(len(stocks)), stocks, strict=True):
        with column:
            label = f"{stock.symbol} {stock.name}"
            st.page_link(stock_page, label=label, query_params={"symbol": stock.symbol})


def render_stock(data: DashboardData) -> None:
    """個股頁：一年日線圖與成交量。要看哪一檔由網址的 symbol 參數決定。"""
    names = {stock.symbol: stock.name for stock in data.stocks()}
    symbols = list(names)
    symbol = st.query_params.get("symbol", symbols[0] if symbols else "")

    st.title(f"{symbol} {names[symbol]}" if symbol in names else "個股")
    render_header(data)
    if not symbols:
        st.warning("觀察名單是空的。")
        return
    if symbol not in names:
        # 不把網址裡的代號原樣寫進訊息：訊息框會把 Markdown 排版，網址裡若藏著連結或圖片，
        # 畫面上就會出現連到外部的東西（載入圖片會洩漏使用者的網路位址）。代號在網址列上看得到。
        st.error(f"網址指定的代號不在觀察名單上。可以看的有：{'、'.join(symbols)}")
        return

    # 選單一律顯示網址指定的那一檔。網址可能不是經由選單改的（例如按了上一頁），
    # 選單若沿用上一次的選擇，就會和下面的圖對不上。
    st.session_state["chosen_symbol"] = symbol
    st.selectbox(
        "換一檔股票",
        symbols,
        format_func=lambda s: f"{s} {names[s]}",
        key="chosen_symbol",
        on_change=_follow_chosen_symbol,
    )
    bars = bars_or_none(data, symbol)
    if bars is None:
        st.info(f"{symbol} 還沒有日線資料。")
        return
    st.plotly_chart(daily_chart(bars, symbol), width="stretch")


def _follow_chosen_symbol() -> None:
    """選單換了股票：把新的代號寫進網址。Streamlit 接著重畫一次頁面，就會畫新的那一檔。"""
    st.query_params["symbol"] = st.session_state["chosen_symbol"]
