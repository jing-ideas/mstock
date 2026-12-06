"""看板的入口。由 `stockwatch dashboard` 啟動，不要直接執行。

要用哪份資料，由啟動指令透過環境變數 STOCKWATCH_SOURCE 告訴這裡。目前只有示範資料。
"""

from __future__ import annotations

import os

import streamlit as st

from stockwatch.dashboard.data import DashboardData
from stockwatch.dashboard.pages import render_home, render_stock
from stockwatch.demo import DemoData

SOURCE_ENV = "STOCKWATCH_SOURCE"


def load_data() -> DashboardData | None:
    """依環境變數決定看板讀哪份資料。認不得時回傳 None。"""
    if os.environ.get(SOURCE_ENV) == "demo":
        return DemoData()
    return None


def main() -> None:
    st.set_page_config(page_title="stockwatch", layout="wide")
    data = load_data()
    if data is None:
        st.error("請用這個指令啟動看板：uv run stockwatch dashboard --demo（目前只有示範資料）")
        return

    def home() -> None:
        render_home(data, stock_page)

    def stock() -> None:
        render_stock(data)

    stock_page = st.Page(stock, title="個股", url_path="stock")
    pages = [st.Page(home, title="今日復盤", url_path="home", default=True), stock_page]
    st.navigation(pages, position="top").run()


main()
