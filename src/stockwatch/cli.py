"""指令列：stockwatch <指令>。"""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

import typer

# 說明用純文字排版：預設的方框排版在窄的終端機會把中文說明截斷，而且不會提示。
app = typer.Typer(
    help="美股盯盤與復盤看板。", no_args_is_help=True, add_completion=False, rich_markup_mode=None
)

APP_PATH = Path(__file__).resolve().parent / "dashboard" / "app.py"


@app.callback()
def main() -> None:
    """美股盯盤與復盤看板。"""


def streamlit_command(port: int, open_browser: bool) -> list[str]:
    """啟動看板的 Streamlit 指令。

    - 只綁本機（127.0.0.1），區域網路上的其他電腦連不到。
    - 關掉 Streamlit 的使用統計，看板不連到行情以外的主機。
    - 關掉 Streamlit 第一次啟動時詢問電子郵件的提示：它會卡住啟動，填了還會把信箱送到外部。
    - 只接受以 127.0.0.1 或 localhost 來的連線請求。別的網站透過改寫網域對應
      （DNS rebinding）來讀看板時，請求裡的主機名稱對不上，會被拒絕。
    - 工具列只留最少的選項：拿掉連到 Streamlit 雲端服務的「Deploy」按鈕。
    - 不監看程式檔案的變動：使用者不改程式，也省掉 Streamlit 建議安裝監看套件的提示。
    """
    return [
        sys.executable,
        "-m",
        "streamlit",
        "run",
        str(APP_PATH),
        "--server.address",
        "127.0.0.1",
        "--server.port",
        str(port),
        "--server.headless",
        "false" if open_browser else "true",
        "--browser.gatherUsageStats",
        "false",
        "--server.showEmailPrompt",
        "false",
        "--server.allowedHosts",
        "127.0.0.1",
        "--server.allowedHosts",
        "localhost",
        "--client.toolbarMode",
        "minimal",
        "--server.fileWatcherType",
        "none",
    ]


@app.command()
def dashboard(
    demo: bool = typer.Option(False, "--demo", help="用示範資料（虛構）打開看板。"),
    port: int = typer.Option(8501, help="看板的連接埠。"),
    open_browser: bool = typer.Option(True, "--browser/--no-browser", help="是否自動打開瀏覽器。"),
) -> None:
    """打開看板。目前只有示範資料，要加 --demo。"""
    if not demo:
        typer.echo("目前只有示範資料，請加上 --demo：uv run stockwatch dashboard --demo", err=True)
        raise typer.Exit(code=2)
    env = {**os.environ, "STOCKWATCH_SOURCE": "demo"}
    process = subprocess.Popen(streamlit_command(port, open_browser), env=env)
    try:
        code = process.wait()
    except KeyboardInterrupt:
        # 按下 Ctrl+C 時 Streamlit 自己也會收到，讓它自己收尾，不要強制結束。
        process.wait()
        typer.echo("看板已關閉。")
        code = 0
    raise typer.Exit(code=code)
