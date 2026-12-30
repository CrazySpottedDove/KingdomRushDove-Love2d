"""Measure Windows Vulkan startup on a private desktop, with an isolated save."""
import argparse
from collections import Counter
import ctypes
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import uuid

from bench import desktop

HERE = Path(__file__).resolve().parent
LAUNCHER = "KingdomRushDove版启动器.exe"


def stage(source, player, root, save, identity):
    game = root / "KingdomRushDove"
    game.mkdir()
    for path in [player, *player.parent.glob("*.dll")]:
        shutil.copyfile(path, root / path.name)
    for folder in ("all", "all-desktop", "kr1", "kr1-desktop", "dove_modules", "lib", "plugin", "patches", "_assets"):
        shutil.copytree(source / folder, game / folder)
    for path in source.iterdir():
        if (path.suffix == ".lua" and path.name != "args.lua") or path.name in {
                LAUNCHER, "launch.bat", "current_version_commit_hash.txt"}:
            shutil.copyfile(path, game / path.name)
    path = game / "version.lua"
    version = path.read_bytes()
    if version.count(b'"kingdom_rush_dove"') != 1:
        raise ValueError("Unexpected game identity")
    path.write_bytes(version.replace(b'"kingdom_rush_dove"', f'"{identity}"'.encode()))
    path = game / "conf.lua"
    path.write_bytes(path.read_bytes() + b"\n" + (HERE / "startup.lua").read_bytes())
    path = game / "plugin/plugin_main.lua"
    text = path.read_text(encoding="utf-8")
    for label, line in (("load", "local plugin, load_err = load_plugin_module(plugin_data)"),
                        ("init", "local ok, err = xpcall(loaded_plugin.init, plugin_error_handler, loaded_plugin, plugin_data)")):
        if text.count(line) != 1:
            raise ValueError("Review the plugin timing points in plugin_main.lua")
        error = "load_err" if label == "load" else "err"
        failed = 'type(plugin) ~= "table"' if label == "load" else "not ok"
        text = text.replace(line, f'love._startupMark("plugin.{label}." .. plugin_data.config.entry)\n'
                            + line + f'\nlove._startupMark("plugin.{label}.end")'
                            + f'\nif {failed} then love._startupMark("plugin.{label}.failed." .. plugin_data.config.entry'
                            + f""" .. "." .. (tostring({error}):match("module '([%w._-]+)' not found") or "unknown")) end""")
    path.write_text(text, encoding="utf-8")
    original = save.parent / "kingdom_rush_dove"
    for src in original.iterdir():
        if src.name == "plugins" or src.name.startswith("slot_") and src.is_dir():
            shutil.copytree(src, save / src.name)
        elif src.name in {"settings.lua", "must_read.lua", "config.lua", "ui_settings.lua", "criket.lua",
                          "plugin_manager_settings.lua", "keyset.lua"}:
            shutil.copyfile(src, save / src.name)
    return game


def measure(game, save, options, output, launcher, details):
    log = save / "startup.tsv"
    log.unlink(missing_ok=True)
    env = dict(os.environ, KRD_DESKTOP=options["startupinfo"].lpDesktop,
               SDL_WINDOW_ACTIVATE_WHEN_SHOWN="0", SDL_WINDOW_ACTIVATE_WHEN_RAISED="0", SDL_FORCE_RAISEWINDOW="0")
    if details:
        env["KRD_DETAILS"] = "1"
    argv = [game / LAUNCHER] if launcher else [game.parent / "love.exe", ".", "--renderers", "vulkan"]
    counter = ctypes.c_longlong()
    with output.with_suffix(".console").open("wb") as console:
        deadline = time.monotonic() + 40
        ctypes.windll.kernel32.QueryPerformanceCounter(ctypes.byref(counter))
        with subprocess.Popen(argv, cwd=game, env=env, stdin=subprocess.DEVNULL,
                              stdout=console, stderr=subprocess.STDOUT, **options) as proc:
            while not log.exists() and time.monotonic() < deadline:
                if not launcher and proc.poll() is not None:
                    break
                time.sleep(.05)
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                raise
    if not log.is_file():
        raise RuntimeError(f"Startup did not finish (exit {proc.returncode}), inspect {output.with_suffix('.console')}")
    if launcher:
        time.sleep(.35)  # Some launcher versions exit before the game does.
    lines = log.read_text(encoding="utf-8").splitlines()
    frequency = int(lines[0])
    events = []
    costs = []
    reads, parses = [], []
    searches = Counter()
    main_started = False
    for line in lines[1:]:
        if line.startswith("cost\t"):
            costs.append(line)
            continue
        ticks, label = line.split("\t", 1)
        ms = (int(ticks) - counter.value) * 1000 / frequency
        if label == "main.lua.begin":
            main_started = True
        if label.startswith("search."):
            if main_started:
                searches[label] += 1
        elif label.startswith("load."):
            if not main_started:
                continue
            if label == "load.begin":
                start = ms
            elif label == "load.read":
                reads.append(ms - start)
                start = ms
            elif label == "load.compiled":
                parses.append(ms - start)
        elif label.startswith("age."):
            events.append((ms - int(label[4:]) / 10000, "process.created"))
        else:
            events.append((ms, label))
    for name, samples in (("load.read", reads), ("load.compile", parses)):
        if samples:
            costs.append(f"cost\t{name}\t{len(samples)}\t{sum(samples):.3f}")
    events.sort()
    with output.open("w", encoding="utf-8") as f:
        last = 0
        for ms, label in events:
            print(f"{ms:.3f}\t{ms - last:.3f}\t{label}", file=f)
            last = ms
        for label, count in sorted(searches.items()):
            print(f"count\t{label}\t{count}", file=f)
        for row in costs:
            print(row, file=f)
    times = {label: ms for ms, label in events}
    failures = [label for _, label in events if label.startswith(("plugin.load.failed.", "plugin.init.failed."))]
    if failures:
        raise ValueError(f"Plugin errors in {output}: " + ", ".join(failures))
    if "renderer.Vulkan" not in times or "map.present.end" not in times:
        raise ValueError(f"Incomplete Vulkan trace: {output}")
    print(output.name, *(f"{label}={times[label]:.1f}" for label in
          ("process.created", "main", "window.shown", "first.present.end", "map.present.end")), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game", type=Path)
    parser.add_argument("player", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--launcher", action="store_true", help="Include the installed outer launcher")
    parser.add_argument("--details", action="store_true", help="Count file lookups, loads, shaders and individual requires")
    parser.add_argument("--repeat", type=int, default=1)
    args = parser.parse_args()
    if os.name != "nt" or args.repeat < 1:
        parser.error("Requires Windows and a positive repeat count")
    if b"love_startupMark" not in (args.player.parent / "love.dll").read_bytes():
        parser.error("Use the Windows --profile-startup build")
    args.output.mkdir(parents=True, exist_ok=False)
    identity = "KRD_" + uuid.uuid4().hex
    save = Path(os.environ["APPDATA"]) / "LOVE" / identity
    save.mkdir(parents=True)
    try:
        with tempfile.TemporaryDirectory(dir=args.output) as scratch, desktop() as options:
            game = stage(args.game, args.player, Path(scratch).resolve(), save, identity)
            for i in range(args.repeat):
                path = args.output / f"{i+1}.tsv"
                measure(game, save, options, path, args.launcher, args.details)
    finally:
        shutil.rmtree(save)


if __name__ == "__main__":
    main()
