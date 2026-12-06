"""啟動看板的伺服器。`stockwatch dashboard` 用這支取代 `python -m streamlit`，參數完全相同。

多做的一件事：在 Streamlit 啟動之前，關掉它查這台電腦 IP 位址的兩個功能。
Streamlit 遇到別的網站嘗試連看板時，會查這台電腦的對外 IP（向 checkip.amazonaws.com 詢問，
那是行情以外的主機，設計方案第 12 節不准連）與區網 IP，拿來判斷要不要接受那個連線：
來自區網 IP 的網頁會被當成自己人。關掉之後，這種連線一律拒絕，看板本身照常運作。
"""

from __future__ import annotations

import sys

from streamlit import net_util
from streamlit.web import cli as streamlit_cli


def disable_external_ip_lookup() -> None:
    """把 Streamlit 查對外 IP 與區網 IP 的函式換成「查不到」，不連任何外部主機。"""
    net_util.get_external_ip = _no_ip
    net_util.get_internal_ip = _no_ip


def _no_ip() -> None:
    return None


def main() -> None:
    disable_external_ip_lookup()
    sys.argv = ["streamlit", *sys.argv[1:]]
    streamlit_cli.main()


if __name__ == "__main__":
    main()
