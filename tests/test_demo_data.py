"""示範資料：資料本身合理，而且讀出來的與檔案一致。"""

from __future__ import annotations

import socket
from datetime import date

import pytest

from demo_csv import bars_of, rows
from stockwatch.demo import DemoData
from stockwatch.models import DAILY_BAR_COLUMNS

WATCHLIST = ["DEMA", "DEMB", "DEMC"]
ALL_SYMBOLS = ["DIDX", *WATCHLIST]  # DIDX 是虛構的大盤，不在觀察名單上


def test_watchlist_excludes_the_benchmark():
    stocks = DemoData().stocks()
    assert [s.symbol for s in stocks] == WATCHLIST
    assert [s.name for s in stocks] == ["示範甲", "示範乙", "示範丙"]
    assert [row["symbol"] for row in rows("benchmarks.csv")] == ["DIDX"]


@pytest.mark.parametrize("symbol", ALL_SYMBOLS)
def test_daily_bars_match_the_file(symbol):
    bars = DemoData().daily_bars(symbol)
    expected = bars_of(symbol)
    assert list(bars.columns) == DAILY_BAR_COLUMNS
    assert len(bars) == len(expected) == 260
    assert [d.isoformat() for d in bars["date"]] == [row["date"] for row in expected]
    assert [f"{c:.2f}" for c in bars["close"]] == [row["close"] for row in expected]
    assert list(bars["volume"]) == [int(row["volume"]) for row in expected]


@pytest.mark.parametrize("symbol", ALL_SYMBOLS)
def test_daily_bars_are_consistent(symbol):
    bars = DemoData().daily_bars(symbol)
    assert not bars.isna().any().any()
    days = list(bars["date"])
    assert days == sorted(set(days)), "日期要由舊到新，而且不重複"
    assert all(isinstance(d, date) and d.weekday() < 5 for d in days), "示範資料只有週一到週五"
    assert (bars["low"] <= bars[["open", "close"]].min(axis=1)).all()
    assert (bars["high"] >= bars[["open", "close"]].max(axis=1)).all()
    assert (bars["volume"] > 0).all()


def test_last_date_is_the_newest_day_in_the_file():
    newest = max(row["date"] for row in rows("daily_bars.csv"))
    assert DemoData().last_date().isoformat() == newest == "2026-11-27"


def test_unknown_symbol_raises():
    with pytest.raises(KeyError):
        DemoData().daily_bars("NOPE")


def test_every_listed_symbol_has_bars():
    listed = {row["symbol"] for name in ("stocks.csv", "benchmarks.csv") for row in rows(name)}
    in_bars = {row["symbol"] for row in rows("daily_bars.csv")}
    assert listed == in_bars


def test_network_is_blocked_during_tests():
    """conftest.py 的連網封鎖確實生效：每一條會連出去的路都被擋下，不會真的送出。"""
    remote = ("192.0.2.1", 80)  # 文件專用的位址，不屬於任何真實的主機
    with socket.socket() as s, pytest.raises(RuntimeError, match="測試不得連網"):
        s.connect(remote)
    with socket.socket() as s, pytest.raises(RuntimeError, match="測試不得連網"):
        s.connect_ex(remote)
    with socket.socket(type=socket.SOCK_DGRAM) as s, pytest.raises(RuntimeError, match="測試不得連網"):
        s.sendto(b"x", remote)
    with socket.socket(type=socket.SOCK_DGRAM) as s, pytest.raises(RuntimeError, match="測試不得連網"):
        s.sendmsg([b"x"], [], 0, remote)
    with pytest.raises(RuntimeError, match="測試不得連網"):
        socket.getaddrinfo("example.com", 443)
