"""反向檢查工具：把程式逐處故意改壞，確認對應的測試真的會失敗。

用法：
    python3 .claude/skills/mr/mutate.py <清單.json> [--only <名稱裡的文字>] [--jobs N]

測試全部通過，只證明「程式和測試一致」。這支工具回答的是另一個問題：
程式寫錯時，測試會不會發現？做法是照清單把程式改壞一處、跑一次測試，逐處重複。
每一處都在暫存的副本裡進行，不會動到專案的檔案。只用到 Python 標準函式庫。

清單是一個 JSON 檔，路徑都相對於版本庫根目錄：

    {
      "source": "要改壞的檔案",
      "copy": ["測試需要的其他檔案或資料夾", "..."],
      "test": ["bash", "測試指令", "..."],
      "failure_marker": "不符",
      "jobs": 1,
      "mutations": [
        {"name": "這一處改壞的是哪條規則", "replace": [["原本的片段", "改壞後的片段"]]}
      ]
    }

判定方式：
- 抓到：測試以非 0 結束，而且輸出裡有 failure_marker。
- 沒抓到：測試照樣通過。代表這條規則沒有被測到。
- 當掉：測試以非 0 結束，輸出裡卻沒有 failure_marker。代表測試不是正常地回報失敗，
  而是自己出錯了，這本身就是測試的問題。
- 無法套用：原本的片段在檔案裡找不到，或不只一處。代表清單該更新了。

四種結果裡只有「抓到」算數。全部抓到時結束碼是 0。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import queue
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def repo_root() -> Path:
    out = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=True)
    return Path(out.stdout.strip())


def scratch_base(root: Path, spec: dict) -> Path:
    """暫存副本放在固定的位置並重複使用，不是每次換一個新的資料夾。

    有些工具會依檔案的路徑建立快取（uv 為每個腳本路徑各建一份執行環境）。
    每次都換新路徑，快取就會隨著反向檢查的次數無止境地增加。

    位置由「版本庫的位置」加上「被改壞的檔案」決定。只看檔案的相對路徑的話，
    同一個版本庫的兩個 worktree 同時對同一個檔案做反向檢查，會搶同一個位置，
    後開始的那個被誤判成「另一個反向檢查正在執行」。
    兩段之間用 NUL 隔開：路徑與檔名都不可能含有 NUL，所以不同的（位置，檔案）不會拼出同一個字串。
    用冒號的話，位置 /a:b 加檔案 c，與位置 /a 加檔案 b:c，拼出來是一樣的。
    """
    key = hashlib.sha1(f"{root.resolve()}\0{spec['source']}".encode("utf-8")).hexdigest()[:8]
    return Path(tempfile.gettempdir()) / f"mutate-{key}"


def claim(base: Path) -> bool:
    """佔用暫存位置。另一個反向檢查正在對同一個檔案執行時回傳 False。

    兩個反向檢查共用同一組暫存位置會互相刪掉對方的副本，測試因此莫名其妙地失敗，
    而那會被誤記成「抓到」。所以一次只讓一個執行；上一次沒收乾淨留下來的則直接接手。
    """
    mine = base.with_name(f"{base.name}.{os.getpid()}")
    shutil.rmtree(mine, ignore_errors=True)
    mine.mkdir(parents=True)
    (mine / "owner.pid").write_text(str(os.getpid()))
    for _ in range(2):
        try:
            os.rename(mine, base)  # 目的地已存在且不是空的時會失敗，所以這一步等於搶鎖
            return True
        except OSError:
            if owner_alive(base):
                shutil.rmtree(mine, ignore_errors=True)
                return False
            shutil.rmtree(base, ignore_errors=True)
    shutil.rmtree(mine, ignore_errors=True)
    return False


def owner_alive(base: Path) -> bool:
    try:
        os.kill(int((base / "owner.pid").read_text()), 0)
    except PermissionError:
        return True  # 行程存在，只是不屬於目前的使用者
    except (OSError, ValueError):
        return False
    return True


def make_copy(root: Path, spec: dict, source_text: str, scratch: Path) -> None:
    """在 scratch 建立一份只含必要檔案的副本，路徑結構與版本庫相同。"""
    shutil.rmtree(scratch, ignore_errors=True)
    scratch.mkdir(parents=True)
    for relative in spec.get("copy", []):
        src, dst = root / relative, scratch / relative
        dst.parent.mkdir(parents=True, exist_ok=True)
        if src.is_dir():
            shutil.copytree(src, dst)
        else:
            shutil.copy2(src, dst)
    target = scratch / spec["source"]
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(source_text, encoding="utf-8")
    shutil.copymode(root / spec["source"], target)


def run_test(root: Path, spec: dict, source_text: str, slots: queue.Queue) -> tuple[int, str]:
    """借一個暫存位置，放進副本，跑一次測試，再把位置還回去。"""
    scratch = slots.get()
    try:
        make_copy(root, spec, source_text, scratch)
        done = subprocess.run(spec["test"], cwd=scratch, capture_output=True, text=True, errors="replace")
        return done.returncode, done.stdout + done.stderr
    finally:
        slots.put(scratch)


def apply(source_text: str, replacements: list[list[str]]) -> str | None:
    """套用一處改壞。任何一個片段找不到、或不只一處，就回傳 None。"""
    for old, new in replacements:
        if source_text.count(old) != 1:
            return None
        source_text = source_text.replace(old, new)
    return source_text


def try_mutation(root: Path, spec: dict, source_text: str, mutation: dict, slots: queue.Queue) -> tuple[str, str]:
    """回傳（結果，補充說明）。結果是：抓到、沒抓到、當掉、無法套用。"""
    mutated = apply(source_text, mutation["replace"])
    if mutated is None:
        return "無法套用", "原本的片段在檔案裡找不到，或不只一處"
    code, output = run_test(root, spec, mutated, slots)
    marker = spec.get("failure_marker", "")
    failures = [line.strip() for line in output.splitlines() if marker and marker in line]
    if code == 0:
        return "沒抓到", "測試照樣通過"
    if marker and not failures:
        last = (output.strip().splitlines() or ["（沒有輸出）"])[-1]
        return "當掉", f"測試沒有正常回報失敗：{last[:160]}"
    return "抓到", failures[0][:160] if failures else f"結束碼 {code}"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="反向檢查：把程式逐處改壞，確認測試會失敗。")
    parser.add_argument("spec", help="清單（JSON）的路徑")
    parser.add_argument("--only", help="只跑名稱裡含有這段文字的項目")
    parser.add_argument("--jobs", type=int, help="同時跑幾個，預設用清單裡的設定")
    args = parser.parse_args(argv)

    root = repo_root()
    spec = json.loads(Path(args.spec).read_text(encoding="utf-8"))
    source_text = (root / spec["source"]).read_text(encoding="utf-8")
    mutations = [m for m in spec["mutations"] if not args.only or args.only in m["name"]]

    jobs = args.jobs or spec.get("jobs", 1)
    base = scratch_base(root, spec)
    if not claim(base):
        print(f"另一個反向檢查正在對 {spec['source']} 執行（暫存位置 {base}）。等它跑完再試。")
        return 2
    slots: queue.Queue = queue.Queue()
    for number in range(jobs):
        slots.put(base / f"slot{number}")
    try:
        code, output = run_test(root, spec, source_text, slots)
        if code != 0:
            print("還沒改壞任何東西，測試就沒有通過。先讓測試通過再做反向檢查。")
            print("\n".join("  " + line for line in output.strip().splitlines()[-10:]))
            return 2
        with ThreadPoolExecutor(max_workers=jobs) as pool:
            results = list(pool.map(lambda m: try_mutation(root, spec, source_text, m, slots), mutations))
    finally:
        shutil.rmtree(base, ignore_errors=True)

    caught = 0
    for mutation, (result, note) in zip(mutations, results):
        caught += result == "抓到"
        print(f"  {result}  {mutation['name']}\n          → {note}")
    print(f"反向檢查（{spec['source']}）：{len(mutations)} 處改壞，測試抓到 {caught} 處")
    return 0 if caught == len(mutations) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
