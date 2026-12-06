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
    assert [f"{c:.2f}" for c in decode(candle["close"])] == [row["close"] for row in expected]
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


def test_stock_page_unknown_symbol_says_so():
    at = AppTest.from_function(stock_script)
    at.query_params["symbol"] = "NOPE"
    at.run()
    assert not at.exception
    assert at.title[0].value == "個股"
    assert at.caption[0].value == HEADER
    assert "觀察名單裡沒有代號 NOPE" in at.error[0].value
    assert not at.get("plotly_chart")


def test_app_without_source_tells_how_to_start(monkeypatch):
    monkeypatch.delenv("STOCKWATCH_SOURCE", raising=False)
    at = AppTest.from_file(str(APP_PATH)).run()
    assert not at.exception
    assert "uv run stockwatch dashboard --demo" in at.error[0].value
