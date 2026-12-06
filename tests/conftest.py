"""所有測試共用的設定。"""

from __future__ import annotations

import socket

import pytest

LOCAL_HOSTS = {"127.0.0.1", "::1", "localhost"}


def _refuse_if_remote(address) -> None:
    """位址是本機以外的地方就丟出錯誤。Unix socket（位址是字串）屬於本機。"""
    host = address[0] if isinstance(address, tuple) else None
    if host is not None and host not in LOCAL_HOSTS:
        raise RuntimeError(f"測試不得連網，卻試圖連到 {address}")


@pytest.fixture(autouse=True)
def no_network(monkeypatch):
    """測試不得連網（設計方案第 11 節）。

    擋住所有會把東西送到本機以外的路：建立連線（connect、connect_ex）、送出 UDP 封包
    （sendto、sendmsg），以及查網域名稱（查詢本身就會把名稱送出去）。
    """
    real_connect = socket.socket.connect
    real_connect_ex = socket.socket.connect_ex
    real_sendto = socket.socket.sendto
    real_sendmsg = socket.socket.sendmsg
    real_getaddrinfo = socket.getaddrinfo

    def connect(self, address):
        _refuse_if_remote(address)
        return real_connect(self, address)

    def connect_ex(self, address):
        _refuse_if_remote(address)
        return real_connect_ex(self, address)

    def sendto(self, data, *rest):
        _refuse_if_remote(rest[-1])  # sendto(資料, 位址) 或 sendto(資料, 旗標, 位址)
        return real_sendto(self, data, *rest)

    def sendmsg(self, buffers, *rest):
        if len(rest) >= 3:  # sendmsg(資料, 附加資料, 旗標, 位址)；沒有位址時是已連線的 socket
            _refuse_if_remote(rest[2])
        return real_sendmsg(self, buffers, *rest)

    def getaddrinfo(host, *args, **kwargs):
        if host is not None and host not in LOCAL_HOSTS:
            raise RuntimeError(f"測試不得連網，卻試圖查詢網域名稱 {host}")
        return real_getaddrinfo(host, *args, **kwargs)

    monkeypatch.setattr(socket.socket, "connect", connect)
    monkeypatch.setattr(socket.socket, "connect_ex", connect_ex)
    monkeypatch.setattr(socket.socket, "sendto", sendto)
    monkeypatch.setattr(socket.socket, "sendmsg", sendmsg)
    monkeypatch.setattr(socket, "getaddrinfo", getaddrinfo)
