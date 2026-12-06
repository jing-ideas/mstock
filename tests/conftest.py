"""所有測試共用的設定。"""

from __future__ import annotations

import _socket
import socket

import pytest

# 唯一准許的 socket 種類：同一台電腦裡程式之間的溝通。其餘種類（IPv4、IPv6 與其他網路）一律不准。
ALLOWED_FAMILIES = {socket.AF_UNIX}

# socket 模組查網域名稱的函式，這五個就是它全部的查詢函式。
# 查詢本身就會把名稱送到外面的 DNS 伺服器，所以全部擋下。
RESOLVERS = ["getaddrinfo", "gethostbyname", "gethostbyname_ex", "gethostbyaddr", "getnameinfo"]


def _refuse(*args, **kwargs):
    raise RuntimeError(f"測試不得連網，卻試圖查詢網域名稱：{args[:1]}")


@pytest.fixture(autouse=True)
def no_network(monkeypatch):
    """測試不得連網（設計方案第 11 節）。

    預設不准：不是去攔各種連線的方式（connect、sendto……），而是建立 socket 時只准 Unix socket，
    其他種類一建立就失敗，所以不管後來用哪一種方式送資料都送不出去。查網域名稱的函式另外全部擋下。
    連本機也一樣擋：目前沒有測試需要網路 socket，真的需要時再明確開放。
    擋不到的：直接用底層的 _socket.socket 建立連線。一般的程式與套件都透過 socket.socket，
    而底層那個類別不能替換（socket.socket 建立時要用到它）。
    """
    real_init = socket.socket.__init__

    def guarded_init(self, family=-1, type=-1, proto=-1, fileno=None):
        if fileno is None and (socket.AF_INET if family == -1 else family) not in ALLOWED_FAMILIES:
            raise RuntimeError("測試不得連網，卻試圖建立網路連線")
        real_init(self, family, type, proto, fileno)

    monkeypatch.setattr(socket.socket, "__init__", guarded_init)
    for name in RESOLVERS:
        monkeypatch.setattr(socket, name, _refuse)
        monkeypatch.setattr(_socket, name, _refuse)
