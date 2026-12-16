"""指令列：stockwatch <指令>。"""

from __future__ import annotations

import os
import signal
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


def streamlit_command(port: int | None, open_browser: bool) -> list[str]:
    """啟動看板的指令。用 stockwatch.dashboard.serve 啟動 Streamlit，參數與 streamlit 相同。

    - 只綁本機（127.0.0.1），區域網路上的其他電腦連不到。
    - 不連到行情以外的主機：關掉使用統計；關掉第一次啟動時詢問電子郵件的提示（它會卡住啟動，
      填了還會把信箱送到外部）；查對外 IP 的功能由 serve 關掉。
    - 別的網站讀不到看板：只接受以 127.0.0.1 或 localhost 發起的連線請求（擋住改寫網域對應，
      即 DNS rebinding）；跨網站的保護（CORS、XSRF）明確打開，不受其他設定檔影響。
    - 工具列只留最少的選項：拿掉連到 Streamlit 雲端服務的「Deploy」按鈕。
    - 不監看程式檔案的變動：使用者不改程式，也省掉 Streamlit 建議安裝監看套件的提示。
    - 連接埠：使用者指定了才傳 --server.port。沒指定就不傳，讓 Streamlit 從 8501 開始自己找空的；
      一律傳 8501 的話，Streamlit 會當成使用者明確指定的，被占用時直接結束，不會改用下一個。
    """
    port_option = ["--server.port", str(port)] if port is not None else []
    return [
        sys.executable,
        "-m",
        "stockwatch.dashboard.serve",
        "run",
        str(APP_PATH),
        "--server.address",
        "127.0.0.1",
        *port_option,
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
        "--server.enableCORS",
        "true",
        "--server.enableXsrfProtection",
        "true",
        "--client.toolbarMode",
        "minimal",
        "--server.fileWatcherType",
        "none",
    ]


@app.command()
def dashboard(
    demo: bool = typer.Option(False, "--demo", help="用示範資料（虛構）打開看板。"),
    port: int | None = typer.Option(
        None, help="看板的連接埠。沒有指定時從 8501 開始，被占用就自動改用下一個空的；有指定就只用那一個。"
    ),
    open_browser: bool = typer.Option(True, "--browser/--no-browser", help="是否自動打開瀏覽器。"),
) -> None:
    """打開看板。目前只有示範資料，要加 --demo。"""
    if not demo:
        typer.echo("目前只有示範資料，請加上 --demo：uv run stockwatch dashboard --demo", err=True)
        raise typer.Exit(code=2)
    env = {**os.environ, "STOCKWATCH_SOURCE": "demo"}
    raise typer.Exit(code=run_dashboard(streamlit_command(port, open_browser), env))


# 要求結束的訊號：被別的程式要求結束（SIGTERM）、終端機關掉（SIGHUP，Windows 沒有）。
STOP_SIGNALS = [s for s in (getattr(signal, "SIGTERM", None), getattr(signal, "SIGHUP", None)) if s]


def run_dashboard(cmd: list[str], env: dict[str, str]) -> int:
    """啟動看板並等它結束，回傳結束碼。不管怎麼關，都不留下還在跑的 Streamlit。

    - 收到要求結束的訊號：轉告 Streamlit 結束，等它收尾。不處理的話，這支指令會立刻結束，
      Streamlit 卻繼續在背景占著連接埠。訊號處理在啟動 Streamlit 之前就裝好，用完還原。
    - Ctrl+C：Streamlit 自己也會收到，先讓它自己收尾；再按一次就請它結束；第三次強制結束。
    """
    running: list[subprocess.Popen] = []
    stop_requested = False

    def stop_dashboard(signum, frame) -> None:
        nonlocal stop_requested
        stop_requested = True
        for process in running:
            process.terminate()

    previous = {sig: signal.signal(sig, stop_dashboard) for sig in STOP_SIGNALS}
    try:
        process = subprocess.Popen(cmd, env=env)
        running.append(process)
        if stop_requested:  # 啟動的那一瞬間就被要求結束
            process.terminate()
        return wait_for_exit(process)
    finally:
        for sig, handler in previous.items():
            signal.signal(sig, handler)


def wait_for_exit(process: subprocess.Popen) -> int:
    """等 Streamlit 結束。按了 Ctrl+C 時印出「看板已關閉。」，被訊號結束不算錯誤。"""
    interrupts = 0
    while True:
        try:
            code = process.wait()
            break
        except KeyboardInterrupt:
            interrupts += 1
            if interrupts == 2:
                process.terminate()
            elif interrupts >= 3:
                process.kill()
    if interrupts:
        typer.echo("看板已關閉。")
        if code < 0:  # 被 Ctrl+C 或結束的訊號終止，是使用者要關的，不是錯誤
            code = 0
    return code
