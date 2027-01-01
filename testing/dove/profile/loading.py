"""Compare two Windows x64 player DLLs loading Sleepless_Barrow on a private desktop."""
import argparse
import ctypes as c
from ctypes import wintypes as w
import hashlib
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import tempfile
import time
import zipfile

from bench import desktop

HERE = Path(__file__).resolve().parent
SETTINGS = {"settings.lua", "must_read.lua", "config.lua", "ui_settings.lua", "criket.lua",
            "plugin_manager_settings.lua", "keyset.lua"}
INVARIANTS = ("plugins", "width", "height", "cpus", "uploads", "bytes", "sources", "samples")


class StartupInfo(c.Structure):
    _fields_ = [("size", w.DWORD), ("reserved", w.LPWSTR), ("desktop", w.LPWSTR), ("title", w.LPWSTR),
                ("fields", w.DWORD * 8), ("show", w.WORD), ("cb", w.WORD), ("data", w.LPVOID),
                ("stdin", w.HANDLE), ("stdout", w.HANDLE), ("stderr", w.HANDLE)]


class ProcessInfo(c.Structure):
    _fields_ = [("process", w.HANDLE), ("thread", w.HANDLE), ("pid", w.DWORD), ("tid", w.DWORD)]


def launch(root, desk):
    """Use CreateProcessW explicitly. Some Python versions ignore STARTUPINFO.lpDesktop."""
    if not desk.startswith("KRD_") or c.sizeof(StartupInfo) != 104:
        raise RuntimeError("Expected a private desktop and 64-bit Windows Python")
    kernel = c.WinDLL("kernel32", use_last_error=True)
    info = StartupInfo(size=c.sizeof(StartupInfo), desktop="WinSta0\\" + desk)
    child = ProcessInfo()
    command = subprocess.list2cmdline([root / "love.exe", "overlay.love", "--renderers", "vulkan"])
    env = dict(os.environ, KRD_DESKTOP=desk, ALSOFT_DRIVERS="null", SDL_WINDOW_ACTIVATE_WHEN_SHOWN="0",
               SDL_WINDOW_ACTIVATE_WHEN_RAISED="0", SDL_FORCE_RAISEWINDOW="0")
    block = "\0".join(f"{k}={env[k]}" for k in sorted(env, key=str.upper)) + "\0"
    flags = subprocess.CREATE_NO_WINDOW | 0x400  # CREATE_UNICODE_ENVIRONMENT
    start = time.perf_counter()
    if not kernel.CreateProcessW(str(root / "love.exe"), c.create_unicode_buffer(command), None, None, False,
                                 flags, c.create_unicode_buffer(block), str(root), c.byref(info), c.byref(child)):
        raise c.WinError(c.get_last_error())
    kernel.CloseHandle(w.HANDLE(child.thread))
    process = w.HANDLE(child.process)
    samples = []
    try:
        # PROCESS_MEMORY_COUNTERS_EX2, x64. PrivateWorkingSetSize is at offset 80.
        counters = (c.c_uint64 * 12)()
        counters[0] = c.sizeof(counters)
        while kernel.WaitForSingleObject(process, 10) == 258:  # WAIT_TIMEOUT
            now = time.perf_counter()
            if now - start > 90:
                raise TimeoutError("Level did not finish loading")
            if kernel.K32GetProcessMemoryInfo(process, c.byref(counters), c.sizeof(counters)):
                samples.append((now, counters[10]))
        code = w.DWORD()
        if not kernel.GetExitCodeProcess(process, c.byref(code)):
            raise c.WinError(c.get_last_error())
        if code.value or not (root / "timing.tsv").exists():
            log = root / "error.log"
            message = log.read_text("utf-8", errors="replace") if log.exists() else ""
            raise RuntimeError(f"Player exited with {code.value}. {message}")
    finally:
        if kernel.WaitForSingleObject(process, 0) == 258:
            kernel.TerminateProcess(process, 91)
            kernel.WaitForSingleObject(process, 3000)
        kernel.CloseHandle(process)

    lines = (root / "timing.tsv").read_text().splitlines()
    row = {k: float(v) for k, v in (line.split() for line in lines)}
    ram = [size for stamp, size in samples if row["begin"] <= stamp <= row["ready"]]
    if not ram or not max(ram):
        raise RuntimeError("Private working set unavailable. Run on Windows 11 with 64-bit Python.")
    row["peakMiB"] = max(ram) / 1048576
    row["map"] = row.pop("mapReady") - start
    del row["begin"], row["ready"]
    return row


def stage(root, game, save, original):
    for path in (game.parent / "love.exe", *game.parent.glob("*.dll")):
        if path.name.lower() != "love.dll":
            shutil.copyfile(path, root / path.name)
    # A tiny ZIP overlay avoids adding another loose directory to every file lookup.
    version = (game / "version.lua").read_bytes()
    identity = b'"kingdom_rush_dove"'
    if version.count(identity) != 1:
        raise ValueError("Review the save identity in version.lua before running")
    with zipfile.ZipFile(root / "overlay.love", "w") as z:
        z.writestr("source.txt", game.as_posix())
        z.write(HERE / "loading.lua", "krd_loading.lua")
        z.writestr("version.lua", version.replace(identity, f'"{save.name}"'.encode()))
        z.writestr("conf.lua", b'require("krd_loading")\n' + (game / "conf.lua").read_bytes())
        z.writestr("main.lua", (game / "main.lua").read_bytes() + b'\nrequire("krd_loading")(main, G)\n')
    shutil.copytree(original / "plugins", save / "plugins", ignore=shutil.ignore_patterns(".git", ".cache"))
    seed = root / "seed"
    seed.mkdir()
    for path in original.iterdir():
        if path.name in SETTINGS:
            shutil.copyfile(path, seed / path.name)
        elif path.name.startswith("slot_") and path.is_dir():
            shutil.copytree(path, seed / path.name)


def run(args):
    if os.name != "nt" or args.blocks < 1:
        raise ValueError("Use Windows x64 and at least one block")
    home = Path(os.environ["APPDATA"]) / "LOVE"
    original = home / "kingdom_rush_dove"
    players = {"old": args.old.read_bytes(), "new": args.new.read_bytes()}
    order = ["new", "old"]  # unscored warmups, including any one-time plugin setup
    for i in range(args.blocks):
        order.extend(("old", "new", "new", "old") if i % 2 == 0 else ("new", "old", "old", "new"))
    rows = []
    with tempfile.TemporaryDirectory(prefix="KRD_load_", dir=home) as savedir, \
            tempfile.TemporaryDirectory(prefix="dove-play-") as tmp, desktop() as options, \
            args.output.open("x", encoding="utf-8") as out:
        save, root = Path(savedir), Path(tmp)
        stage(root, args.game.resolve(), save, original)
        for i, label in enumerate(order):
            for path in save.iterdir():
                if path.name != "plugins":
                    if path.is_dir():
                        shutil.rmtree(path)
                    else:
                        path.unlink()
            shutil.copytree(root / "seed", save, dirs_exist_ok=True)
            for name in ("timing.tsv", "error.log"):
                (root / name).unlink(missing_ok=True)
            (root / "love.dll").write_bytes(players[label])
            row = launch(root, options["startupinfo"].lpDesktop)
            row.update(run=i, build=label, warmup=i < 2, dll=hashlib.sha256(players[label]).hexdigest())
            print(json.dumps(row, sort_keys=True), file=out, flush=True)
            print(i, label, "warmup" if i < 2 else "scored", round(row["elapsed"] * 1000, 1), "ms",
                  round(row["peakMiB"]), "MiB", flush=True)
            if i >= 2:
                if rows and any(row[k] != rows[0][k] for k in INVARIANTS):
                    raise ValueError("Workload changed. Inspect the JSONL instead of comparing timings.")
                rows.append(row)
    for key in ("elapsed", "audio", "image", "uploadTime", "cpu", "peakMiB", "map"):
        unit = "MiB" if key == "peakMiB" else "ms"
        a, b = [statistics.median(r[key] for r in rows if r["build"] == k) * (1 if unit == "MiB" else 1000)
                for k in ("old", "new")]
        print(f"{key} median {a:.2f} -> {b:.2f} {unit} ({b/a-1:+.1%})")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game", type=Path, help="Installed game directory containing main.lua")
    parser.add_argument("old", type=Path, help="Baseline love.dll")
    parser.add_argument("new", type=Path, help="Candidate love.dll")
    parser.add_argument("output", type=Path, help="New .jsonl file")
    parser.add_argument("--blocks", type=int, default=4, help="Four timed runs per block")
    run(parser.parse_args())
