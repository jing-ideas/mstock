"""所有測試共用的設定。"""

from __future__ import annotations

import socket

import pytest

LOCAL_HOSTS = {"127.0.0.1", "::1", "localhost"}


@pytest.fixture(autouse=True)
def no_network(monkeypatch):
    """測試不得連網（設計方案第 11 節）：連到本機以外的位址一律丟出錯誤。"""
    real_connect = socket.socket.connect

    def guarded_connect(self, address):
        host = address[0] if isinstance(address, tuple) else None
        if host is not None and host not in LOCAL_HOSTS:
            raise RuntimeError(f"測試不得連網，卻試圖連到 {address}")
        return real_connect(self, address)

    monkeypatch.setattr(socket.socket, "connect", guarded_connect)
