"""指令列：stockwatch dashboard。"""

from __future__ import annotations

import subprocess

from typer.testing import CliRunner

from stockwatch.cli import APP_PATH, app

runner = CliRunner()


def test_help_lists_dashboard():
    result = runner.invoke(app, ["--help"])
    assert result.exit_code == 0
    assert "dashboard" in result.output


def test_dashboard_without_demo_explains_and_fails(monkeypatch):
    calls = []
    monkeypatch.setattr(subprocess, "call", lambda *a, **k: calls.append(a) or 0)
    result = runner.invoke(app, ["dashboard"])
    assert result.exit_code == 2
    assert "目前只有示範資料" in result.output
    assert calls == [], "沒加 --demo 時不應該啟動看板"


def test_dashboard_demo_starts_streamlit_locally(monkeypatch):
    seen = {}

    def fake_call(cmd, env):
        seen["cmd"], seen["env"] = cmd, env
        return 0

    monkeypatch.setattr(subprocess, "call", fake_call)
    result = runner.invoke(app, ["dashboard", "--demo", "--port", "8765", "--no-browser"])
    assert result.exit_code == 0
    cmd = seen["cmd"]

    def option(name):
        return cmd[cmd.index(name) + 1]

    assert cmd[1:5] == ["-m", "streamlit", "run", str(APP_PATH)]
    assert option("--server.address") == "127.0.0.1", "看板只能綁本機"
    assert option("--server.port") == "8765"
    assert option("--server.headless") == "true"
    assert option("--browser.gatherUsageStats") == "false", "不得送使用統計到外部"
    assert option("--client.toolbarMode") == "minimal"
    assert seen["env"]["STOCKWATCH_SOURCE"] == "demo"


def test_dashboard_opens_browser_by_default(monkeypatch):
    seen = {}
    monkeypatch.setattr(subprocess, "call", lambda cmd, env: seen.setdefault("cmd", cmd) and 0)
    runner.invoke(app, ["dashboard", "--demo"])
    cmd = seen["cmd"]
    assert cmd[cmd.index("--server.headless") + 1] == "false"
    assert cmd[cmd.index("--server.port") + 1] == "8501"
