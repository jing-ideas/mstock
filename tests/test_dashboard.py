"""看板的頁面：用 Streamlit 的 AppTest 在記憶體裡執行，不開瀏覽器。"""

from __future__ import annotations

import base64
import json

import numpy as np
import pytest
from streamlit.testing.v1 import AppTest

from demo_csv import bars_of, rows
from stockwatch.cli import APP_PATH

HEADER = "資料：示範資料（虛構，不是真實行情）｜延遲：不適用｜資料最後日期：2026-11-27（五）"


@pytest.fixture
def demo_app(monkeypatch):
    """用示範資料啟動的完整看板，和 stockwatch dashboard --demo 跑的是同一個檔案。"""
    monkeypatch.setenv("STOCKWATCH_SOURCE", "demo")
    return AppTest.from_file(str(APP_PATH))


def stock_script():
    from stockwatch.dashboard.pages import render_stock
    from stockwatch.demo import DemoData

    render_stock(DemoData())


def chart_of(at):
    """頁面上的圖表，還原成 Plotly 的 JSON。"""
    return json.loads(at.get("plotly_chart")[0].proto.spec)


def decode(array):
    """Plotly 把數值陣列寫成 {"dtype": ..., "bdata": base64}，還原成數字。"""
    if isinstance(array, dict):
        return np.frombuffer(base64.b64decode(array["bdata"]), dtype=array["dtype"]).tolist()
    return array


def test_home_shows_header_and_watchlist(demo_app):
    at = demo_app.run()
    assert not at.exception
    assert at.title[0].value == "今日復盤"
    assert at.caption[0].value == HEADER
    table = at.table[0].value
    assert list(table.index) == [row["symbol"] for row in rows("stocks.csv")]
    for row in rows("stocks.csv"):
        last = bars_of(row["symbol"])[-1]
        assert table.loc[row["symbol"], "名稱"] == row["name"]
        assert table.loc[row["symbol"], "最後收盤（美元）"] == last["close"]
        assert table.loc[row["symbol"], "日期"].startswith(last["date"])
    assert "DIDX" not in table.index, "大盤是比較基準，不在觀察名單上"
    links = at.get("page_link")
    listed = rows("stocks.csv")
    assert [link.proto.label for link in links] == [f"{r['symbol']} {r['name']}" for r in listed]
    assert [link.proto.query_string for link in links] == [f"symbol={r['symbol']}" for r in listed]
    assert all(link.proto.page.endswith("stock") for link in links), "連結要通往個股頁"


def test_stock_page_shows_the_chosen_stock():
    at = AppTest.from_function(stock_script)
    at.query_params["symbol"] = "DEMB"
    at.run()
    assert not at.exception
    assert at.title[0].value == "DEMB 示範乙"
    assert at.caption[0].value == HEADER
    figure = chart_of(at)
    candle = figure["data"][0]
    expected = bars_of("DEMB")
    assert len(candle["x"]) == len(expected)
    for column in ("open", "high", "low", "close"):
        drawn = decode(candle[column])
        assert [f"{v:.2f}" for v in drawn] == [row[column] for row in expected], column
    assert figure["layout"]["title"]["text"] == "DEMB 日線（近一年）"


def test_stock_page_defaults_to_first_stock():
    at = AppTest.from_function(stock_script).run()
    assert not at.exception
    assert at.title[0].value == "DEMA 示範甲"


def test_switching_stock_in_the_menu_updates_page_and_url():
    at = AppTest.from_function(stock_script)
    at.query_params["symbol"] = "DEMA"
    at.run()
    at.selectbox[0].select("DEMC").run()
    assert not at.exception
    assert at.title[0].value == "DEMC 示範丙"
    assert chart_of(at)["layout"]["title"]["text"] == "DEMC 日線（近一年）"
    assert at.query_params["symbol"] == "DEMC"


def test_menu_follows_the_url_even_when_the_url_changed_elsewhere():
    """網址不是經由選單改的（例如按了上一頁）時，選單也要跟著顯示網址指定的那一檔。"""
    at = AppTest.from_function(stock_script)
    at.query_params["symbol"] = "DEMA"
    at.run()
    at.selectbox[0].select("DEMC").run()
    at.query_params["symbol"] = "DEMB"
    at.run()
    assert not at.exception
    assert at.title[0].value == "DEMB 示範乙"
    assert at.selectbox[0].value == "DEMB"
    at.selectbox[0].select("DEMC").run()
    assert at.title[0].value == "DEMC 示範丙", "選單要能再換回剛才選過的那一檔"


def empty_home_script():
    import streamlit as st

    from stockwatch.dashboard.pages import render_home, render_stock
    from stockwatch.demo import DemoData

    class EmptyWatchlist(DemoData):
        def stocks(self):
            return []

    def stock():
        render_stock(EmptyWatchlist())

    stock_page = st.Page(stock, title="個股", url_path="stock")
    render_home(EmptyWatchlist(), stock_page)


def empty_stock_script():
    from stockwatch.dashboard.pages import render_stock
    from stockwatch.demo import DemoData

    class EmptyWatchlist(DemoData):
        def stocks(self):
            return []

    render_stock(EmptyWatchlist())


def test_empty_watchlist_says_so_instead_of_crashing():
    for script in (empty_home_script, empty_stock_script):
        at = AppTest.from_function(script).run()
        assert not at.exception
        assert at.warning[0].value == "觀察名單是空的。"


def test_unknown_symbol_is_not_echoed_into_the_page():
    """網址裡的代號藏著 Markdown 的圖片與連結語法時，這些內容不會出現在頁面上。"""
    at = AppTest.from_function(stock_script)
    at.query_params["symbol"] = "![x](http://198.51.100.7/a.png)www.example.com"
    at.run()
    assert not at.exception
    message = at.error[0].value
    assert message == "網址指定的代號不在觀察名單上。可以看的有：DEMA、DEMB、DEMC"
    page_text = " ".join(str(e.value) for e in at.main if hasattr(e, "value"))
    for dangerous in ("198.51.100.7", "example.com", "]("):
        assert dangerous not in page_text


def test_stock_page_unknown_symbol_says_so():
    at = AppTest.from_function(stock_script)
    at.query_params["symbol"] = "NOPE"
    at.run()
    assert not at.exception
    assert at.title[0].value == "個股"
    assert at.caption[0].value == HEADER
    assert "網址指定的代號不在觀察名單上" in at.error[0].value
    assert not at.get("plotly_chart")


def test_app_without_source_tells_how_to_start(monkeypatch):
    monkeypatch.delenv("STOCKWATCH_SOURCE", raising=False)
    at = AppTest.from_file(str(APP_PATH)).run()
    assert not at.exception
    assert "uv run stockwatch dashboard --demo" in at.error[0].value


def no_bars_home_script():
    import pandas as pd
    import streamlit as st

    from stockwatch.dashboard.pages import render_home
    from stockwatch.demo import DemoData
    from stockwatch.models import DAILY_BAR_COLUMNS

    class NoBarsForDemb(DemoData):
        def daily_bars(self, symbol):
            if symbol == "DEMB":
                return pd.DataFrame(columns=DAILY_BAR_COLUMNS)
            return super().daily_bars(symbol)

    stock_page = st.Page(lambda: None, title="個股", url_path="stock")
    render_home(NoBarsForDemb(), stock_page)


def no_bars_stock_script():
    import pandas as pd

    from stockwatch.dashboard.pages import render_stock
    from stockwatch.demo import DemoData
    from stockwatch.models import DAILY_BAR_COLUMNS

    class NoBars(DemoData):
        def daily_bars(self, symbol):
            return pd.DataFrame(columns=DAILY_BAR_COLUMNS)

    render_stock(NoBars())


def test_stock_without_bars_says_so_instead_of_crashing():
    at = AppTest.from_function(no_bars_home_script).run()
    assert not at.exception
    table = at.table[0].value
    assert table.loc["DEMB", "最後收盤（美元）"] == "還沒有資料"
    assert table.loc["DEMA", "最後收盤（美元）"] == bars_of("DEMA")[-1]["close"]

    at = AppTest.from_function(no_bars_stock_script)
    at.query_params["symbol"] = "DEMC"
    at.run()
    assert not at.exception
    assert at.info[0].value == "DEMC 還沒有日線資料。"
    assert not at.get("plotly_chart")
