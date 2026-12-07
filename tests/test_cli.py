"""指令列：stockwatch dashboard。"""

from __future__ import annotations

import subprocess

import pytest
from typer.testing import CliRunner

from stockwatch.cli import APP_PATH, app, streamlit_command

runner = CliRunner()


def option(cmd: list[str], name: str) -> str:
    """指令裡某個選項後面的值。"""
    return cmd[cmd.index(name) + 1]


class FakeStreamlit:
    """代替真的 Streamlit 行程：記下收到的指令與環境變數，不真的啟動。"""

    started: dict = {}
    interrupted = False  # True：模擬使用者在看板開著時按下 Ctrl+C

    def __init__(self, cmd, env):
        FakeStreamlit.started.update(cmd=cmd, env=env)
        self.waits = 0

    def wait(self):
        self.waits += 1
        if FakeStreamlit.interrupted and self.waits == 1:
            raise KeyboardInterrupt
        return 0


@pytest.fixture
def launched(monkeypatch):
    """攔下啟動 Streamlit 的那一步，回傳它收到的指令與環境變數。"""
    FakeStreamlit.started, FakeStreamlit.interrupted = {}, False
    monkeypatch.setattr(subprocess, "Popen", FakeStreamlit)
    return FakeStreamlit.started


def test_streamlit_runs_the_dashboard_locally_without_telemetry():
    cmd = streamlit_command(8765, open_browser=False)
    assert cmd[1:5] == ["-m", "stockwatch.dashboard.serve", "run", str(APP_PATH)]
    assert option(cmd, "--server.address") == "127.0.0.1", "看板只能綁本機"
    assert option(cmd, "--server.port") == "8765"
    assert option(cmd, "--server.headless") == "true"
    assert option(cmd, "--browser.gatherUsageStats") == "false", "不得送使用統計到外部"
    assert option(cmd, "--server.showEmailPrompt") == "false", "第一次啟動不得詢問電子郵件"
    allowed = [cmd[i + 1] for i, part in enumerate(cmd) if part == "--server.allowedHosts"]
    assert allowed == ["127.0.0.1", "localhost"], "只接受本機的主機名稱"
    assert option(cmd, "--server.enableCORS") == "true", "跨網站的保護要明確打開"
    assert option(cmd, "--server.enableXsrfProtection") == "true"
    assert option(cmd, "--client.toolbarMode") == "minimal"


def test_no_email_prompt_even_when_opening_the_browser():
    """會開瀏覽器時 Streamlit 不是無頭模式，詢問電子郵件的提示要另外關掉。"""
    assert option(streamlit_command(8501, open_browser=True), "--server.showEmailPrompt") == "false"


def test_streamlit_opens_the_browser_when_asked():
    assert option(streamlit_command(8501, open_browser=True), "--server.headless") == "false"


def test_help_lists_dashboard():
    result = runner.invoke(app, ["--help"])
    assert result.exit_code == 0
    assert "dashboard" in result.output


def test_dashboard_without_demo_explains_and_does_not_start(launched):
    result = runner.invoke(app, ["dashboard"])
    assert result.exit_code == 2
    assert "目前只有示範資料" in result.output
    assert launched == {}, "沒加 --demo 時不應該啟動看板"


def test_dashboard_demo_passes_options_and_demo_source(launched):
    result = runner.invoke(app, ["dashboard", "--demo", "--port", "8765", "--no-browser"])
    assert result.exit_code == 0
    assert launched["cmd"] == streamlit_command(8765, open_browser=False)
    assert launched["env"]["STOCKWATCH_SOURCE"] == "demo"


def test_dashboard_without_port_lets_streamlit_pick_a_free_one(launched):
    """沒指定連接埠時不傳 --server.port：Streamlit 從 8501 開始自己找空的。

    一律傳 8501 的話，Streamlit 會當成使用者明確指定的，被占用就直接結束；
    兩個工作區同時開看板時，第二個就打不開。
    """
    result = runner.invoke(app, ["dashboard", "--demo"])
    assert result.exit_code == 0
    assert "--server.port" not in launched["cmd"]
    assert option(launched["cmd"], "--server.headless") == "false", "預設會打開瀏覽器"
    assert launched["cmd"] == streamlit_command(None, open_browser=True)


def test_dashboard_with_port_passes_exactly_that_port(launched):
    runner.invoke(app, ["dashboard", "--demo", "--port", "8765"])
    assert option(launched["cmd"], "--server.port") == "8765"
    # 明確指定 8501 也照傳：使用者要的就是這一個。
    runner.invoke(app, ["dashboard", "--demo", "--port", "8501"])
    assert option(launched["cmd"], "--server.port") == "8501"


def test_streamlit_command_without_port_has_no_port_option():
    assert "--server.port" not in streamlit_command(None, open_browser=False)
    assert option(streamlit_command(8765, open_browser=False), "--server.port") == "8765"


def test_port_help_explains_the_automatic_fallback():
    result = runner.invoke(app, ["dashboard", "--help"])
    flat = "".join(result.output.split())  # 說明文字會依終端機寬度折行，先去掉空白與換行
    assert "8501" in flat and "自動改用下一個" in flat


def test_ctrl_c_closes_quietly_in_chinese(launched):
    FakeStreamlit.interrupted = True
    result = runner.invoke(app, ["dashboard", "--demo"])
    assert result.exit_code == 0
    assert "看板已關閉" in result.output
    assert "Aborted" not in result.output


def test_serve_disables_the_external_ip_lookup_before_starting_streamlit(monkeypatch):
    """看板由 serve 啟動：Streamlit 開始之前，查對外 IP 的功能就已經換成「查不到」。"""
    from streamlit import net_util
    from streamlit.web import cli as streamlit_cli

    from stockwatch.dashboard import serve

    seen = {}
    monkeypatch.setattr(net_util, "get_external_ip", lambda: "203.0.113.9")
    monkeypatch.setattr(net_util, "get_internal_ip", lambda: "192.168.1.20")

    def fake_streamlit_main():
        seen["ips"] = (net_util.get_external_ip(), net_util.get_internal_ip())

    monkeypatch.setattr(streamlit_cli, "main", fake_streamlit_main)
    monkeypatch.setattr("sys.argv", ["serve", "run", "app.py"])
    serve.main()
    assert seen["ips"] == (None, None)
