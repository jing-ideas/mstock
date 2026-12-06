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


@pytest.fixture
def launched(monkeypatch):
    """攔下啟動 Streamlit 的那一步，記下它收到的指令與環境變數，不真的啟動。"""
    seen = {}

    def fake_call(cmd, env):
        seen["cmd"], seen["env"] = cmd, env
        return 0

    monkeypatch.setattr(subprocess, "call", fake_call)
    return seen


def test_streamlit_runs_the_dashboard_locally_without_telemetry():
    cmd = streamlit_command(8765, open_browser=False)
    assert cmd[1:5] == ["-m", "streamlit", "run", str(APP_PATH)]
    assert option(cmd, "--server.address") == "127.0.0.1", "看板只能綁本機"
    assert option(cmd, "--server.port") == "8765"
    assert option(cmd, "--server.headless") == "true"
    assert option(cmd, "--browser.gatherUsageStats") == "false", "不得送使用統計到外部"
    assert option(cmd, "--client.toolbarMode") == "minimal"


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


def test_dashboard_defaults_to_port_8501_and_browser(launched):
    runner.invoke(app, ["dashboard", "--demo"])
    assert launched["cmd"] == streamlit_command(8501, open_browser=True)
