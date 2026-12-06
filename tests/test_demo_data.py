"""示範資料：資料本身合理，而且讀出來的與檔案一致。"""

from __future__ import annotations

import _socket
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
    for column in ("open", "high", "low", "close"):
        assert [f"{v:.2f}" for v in bars[column]] == [row[column] for row in expected], column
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


@pytest.mark.parametrize(
    "make",
    [
        lambda: socket.socket(),
        lambda: socket.socket(socket.AF_INET, socket.SOCK_DGRAM),
        lambda: socket.socket(socket.AF_INET6, socket.SOCK_STREAM),
        lambda: socket.create_connection(("192.0.2.1", 80)),  # 文件專用的位址，不屬於任何真實的主機
    ],
    ids=["預設", "UDP", "IPv6", "create_connection"],
)
def test_network_sockets_cannot_be_created(make):
    """conftest.py 的連網封鎖：建立網路 socket 就失敗，所以不管用哪種方式都送不出去。"""
    with pytest.raises(RuntimeError, match="測試不得連網"):
        make()


@pytest.mark.parametrize(
    "lookup",
    [
        lambda: socket.getaddrinfo("example.com", 443),
        lambda: socket.gethostbyname("example.com"),
        lambda: socket.gethostbyname_ex("example.com"),
        lambda: socket.gethostbyaddr("192.0.2.1"),
        lambda: socket.getnameinfo(("192.0.2.1", 80), 0),
        lambda: _socket.getaddrinfo("example.com", 443),
    ],
    ids=["getaddrinfo", "gethostbyname", "gethostbyname_ex", "gethostbyaddr", "getnameinfo", "底層的_socket"],
)
def test_name_lookups_are_blocked(lookup):
    with pytest.raises(RuntimeError, match="測試不得連網"):
        lookup()


@pytest.mark.skipif(not hasattr(socket, "AF_ROUTE"), reason="這個系統沒有 AF_ROUTE")
def test_other_socket_families_are_blocked_too():
    """不是只擋 IPv4、IPv6：網路以外的其他種類（這裡用系統的路由 socket）也一建立就失敗。"""
    with pytest.raises(RuntimeError, match="測試不得連網"):
        socket.socket(socket.AF_ROUTE, socket.SOCK_RAW)


def test_unix_sockets_still_work():
    """擋的是網路，不是所有 socket：同一台電腦裡的程式溝通用的 Unix socket 照常可用。"""
    left, right = socket.socketpair()
    with left, right:
        left.sendall(b"ok")
        assert right.recv(2) == b"ok"
