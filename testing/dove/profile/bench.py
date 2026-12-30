"""Run the same KR1 wave in isolated Windows or Linux player processes."""
import argparse
from collections import Counter
from contextlib import contextmanager
import csv
import json
import os
from pathlib import Path
import shutil
from statistics import mean, median
import subprocess
import tempfile
import uuid

from run import stage


@contextmanager
def desktop():
    """Keep Windows fullscreen sessions undisturbed, even if the game fails."""
    if os.name != "nt":
        yield {}
        return
    import ctypes
    from ctypes import wintypes as t

    user = ctypes.WinDLL("user32", use_last_error=True)
    user.CreateDesktopW.argtypes = [t.LPCWSTR, t.LPCWSTR, t.LPVOID, t.DWORD, t.DWORD, t.LPVOID]
    user.CreateDesktopW.restype = t.HANDLE
    user.CloseDesktop.argtypes = [t.HANDLE]
    startup = subprocess.STARTUPINFO()
    startup.lpDesktop = "KRD_" + uuid.uuid4().hex
    handle = user.CreateDesktopW(startup.lpDesktop, None, None, 0, 0x1FF, None)
    if not handle:
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        # CPython 3.12 ignores lpDesktop. Windows uses the inherited desktop
        # handle when STARTUPINFO has no explicit desktop name.
        os.set_handle_inheritable(handle, True)
        startup.lpAttributeList = {"handle_list": [handle]}
        yield dict(startupinfo=startup, creationflags=subprocess.CREATE_NO_WINDOW)
    finally:
        user.CloseDesktop(handle)


def defer_towers(game):
    """Exercise the game's existing deferred I:i path in the scratch copy only."""
    path = game / "lib/klove/image_db.lua"
    text = path.read_text(encoding="utf-8")
    marker = "\t\t\t\tlocal insert_index = #self.image_name_queue + 1"
    end = "self.queue_load_total_images = self.queue_load_total_images + 1"
    if text.count(marker) != 1 or "load_image_file(self, i[4], i[5])" not in text:
        raise RuntimeError("Check image_db.lua before running the lazy loading experiment")
    start = text.index(marker)
    finish = text.index(end, start) + len(end)
    text = text[:start] + """                local key = remove_extension_fast(n)
                if not item[4] and item[3]:match("^go_towers_") and key:match("^go_towers_")
                    and not os.getenv("KRD_PRELOAD"):find("," .. key .. ",", 1, true) then
                    self.db_images[key] = self.db_images[key] or {nil, nil, nil, n, item[2]}
                else
                    """ + text[start:finish] + """
                end""" + text[finish:]
    path.write_text(text, encoding="utf-8")


def diagnostics(rows):
    counts = Counter()
    snapshots, misses = {}, {}
    for _, key, *values in rows:
        if key == "sample":
            counts[" ".join(values[1:])] += int(values[0])
        elif key == "memory":
            snapshots[values[0]] = dict(zip(("resident", "private_or_anon", "lua", "texture", "buffer",
                                               "textures", "fonts"), map(float, values[1:])))
        elif key == "frames":
            snapshots[values[0]]["slots"] = int(values[1])
        elif key == "miss":
            name, ms = values
            misses[name] = misses.get(name, 0) + float(ms)
    if misses:
        print("Synchronous tower loads (ms)", round(sum(misses.values()), 2), *misses)
    for trace, n in counts.most_common(6):
        print(n, trace)
    if "gc1" in snapshots:
        for phase, stats in snapshots.items():
            mib = " ".join(f"{k}={stats[k]/2**20:.1f}" for k in ("resident", "private_or_anon", "lua", "texture"))
            print(phase, "MiB", mib, "slots", stats["slots"])
    return dict(memory=snapshots, misses=misses, samples=counts)


def slowest_frames(path, count):
    with path.open(newline="") as file:
        frames = list(csv.DictReader(file))
    if len(frames) != count:
        raise RuntimeError(f"Expected {count} frames in {path}")
    frames.sort(key=lambda row: float(row["frame"]), reverse=True)
    tail = frames[:(count + 99) // 100]
    return {col: mean(float(row[col]) for row in tail) for col in tail[0] if col != "index"}


def measure(game, version, engine, output, options, args):
    key = "KRD_" + uuid.uuid4().hex
    (game / "version.lua").write_bytes(version.replace(b'"kingdom_rush_dove"', f'"{key}"'.encode()))
    save = Path(os.environ["APPDATA"]) / "LOVE" / key if os.name == "nt" else None
    log = game / "measure.log"
    log.unlink(missing_ok=True)
    frames = game / "frames.csv"
    frames.unlink(missing_ok=True)
    if save and save.exists():
        raise FileExistsError(save)
    env = dict(os.environ, KRD_TEST_RESOLUTION=f"{args.width}x{args.height}", KRD_PROFILE="wave",
               KRD_FRAMES=str(args.frames), KRD_HUD=str(int(args.hud)), KRD_SAMPLE=str(int(args.sample)),
               KRD_MEMORY=str(args.memory), KRD_MULTIPLIER=str(args.multiplier), ALSOFT_DRIVERS="null",
               SDL_WINDOW_ACTIVATE_WHEN_SHOWN="0", SDL_WINDOW_ACTIVATE_WHEN_RAISED="0", SDL_FORCE_RAISEWINDOW="0",
               XDG_DATA_HOME=str(game.parent / key), XDG_CONFIG_HOME=str(game.parent / key))
    env.pop("KRD_BATCH_PROFILE", None)
    env["KRD_EVENTS"] = str(int(args.events))
    if args.lazy_towers:
        env["KRD_PRELOAD"] = "," + ",".join(args.preload) + ","
    else:
        env.pop("KRD_PRELOAD", None)
    if os.name != "nt":
        env.setdefault("SDL_VIDEODRIVER", "offscreen")
    try:
        with output.with_suffix(".console").open("wb") as console:
            subprocess.run([engine, ".", "-test", "--renderers", args.renderer], env=env, cwd=game,
                           stdin=subprocess.DEVNULL, stdout=console, stderr=subprocess.STDOUT,
                           timeout=240, check=True, **options)
    finally:
        if log.exists():
            shutil.move(log, output)
        if frames.exists():
            shutil.move(frames, output.with_suffix(".csv"))
        if save and save.is_dir():
            shutil.rmtree(save)
    lines = output.read_text(encoding="utf-8").splitlines()
    if not lines or lines[-1] != "KRD done 1":
        raise RuntimeError(f"Incomplete benchmark in {output}")
    fields = [line.split() for line in lines if line.startswith("KRD ")]
    timings = {k: list(map(float, v)) for _, k, *v in fields
               if k in ("update", "draw", "hud", "present", "frame", "other", "drawcalls")}
    timings["cpu"] = [float(next(row[-1] for row in fields if row[1] == "range"))]
    scene = [line for line in lines if line.startswith(("KRD scene ", "KRD dimensions ", "KRD renderer "))]
    if args.renderer != next(row[2] for row in fields if row[1] == "renderer").lower():
        raise RuntimeError(f"Unexpected graphics backend in {output}")
    print(output.name, " ".join(f"{k}={v[0]:.3f}" for k, v in timings.items()), flush=True)
    slow = slowest_frames(output.with_suffix(".csv"), args.frames)
    return dict(timings=timings, scene=scene, slowest_percent=slow, **diagnostics(fields))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game", type=Path)
    parser.add_argument("engine", type=Path, help="Path to the baseline love executable")
    parser.add_argument("--compare", type=Path, help="Second executable, alternating AB and BA")
    parser.add_argument("--output", type=Path, required=True, help="New directory for logs and summary")
    parser.add_argument("--renderer", choices=("opengl", "vulkan"), default="opengl")
    parser.add_argument("--width", type=int, default=2560)
    parser.add_argument("--height", type=int, default=1440)
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--frames", type=int, default=1440)
    parser.add_argument("--multiplier", type=int, default=100)
    parser.add_argument("--hud", action="store_true", help="Enable perf and draw perf_ui")
    diag = parser.add_mutually_exclusive_group()
    diag.add_argument("--sample", action="store_true", help="Sample LuaJIT stacks, affects timings")
    diag.add_argument("--events", action="store_true", help="Trace sound processing and entity bursts by frame")
    diag.add_argument("--memory", type=int, default=0, metavar="N", help="Trace textures and return to map N times")
    parser.add_argument("--lazy-towers", action="store_true", help="Test loading tower textures on first use")
    parser.add_argument("--preload", nargs="+", default=[], metavar="PAGE", help="Tower pages to keep eager")
    args = parser.parse_args()
    if args.preload and not args.lazy_towers:
        parser.error("--preload requires --lazy-towers")
    if args.lazy_towers and not args.memory:
        parser.error("Use --memory to record first-use costs with --lazy-towers")
    if min(args.repeat, args.frames, args.width, args.height, args.multiplier) < 1 or args.memory < 0:
        parser.error("Expected positive dimensions and counts")
    engines = {"A": args.engine.resolve(strict=True)}
    if args.compare:
        engines["B"] = args.compare.resolve(strict=True)
    dest = args.output.resolve()
    dest.mkdir(parents=True)
    results = {label: [] for label in engines}
    reference = None
    with tempfile.TemporaryDirectory(dir=dest) as tmp, desktop() as options:
        game = Path(tmp) / "game"
        stage(args.game, game, args.width, args.height)
        if args.lazy_towers:
            defer_towers(game)
        version = (game / "version.lua").read_bytes()
        if version.count(b'"kingdom_rush_dove"') != 1:
            raise RuntimeError("Check save identity in version.lua before running")
        for i in range(args.repeat):
            for label in (reversed(engines) if i % 2 else engines):
                run = measure(game, version, engines[label], dest / f"{label}-{i+1}.log", options, args)
                if reference is None:
                    reference = run["scene"]
                if run["scene"] != reference:
                    raise RuntimeError(f"Scene or device mismatch. Check {dest}")
                results[label].append(run)
    summary = {}
    for label, runs in results.items():
        summary[label] = {k: [median(values) for values in zip(*(r["timings"][k] for r in runs))]
                          for k in runs[0]["timings"]}
        print(label, "median of run means (ms, drawcalls per frame)", " ".join(f"{k}={v[0]:.3f}" for k, v in summary[label].items()))
    report = dict(options=vars(args), runs=results, medians=summary)
    (dest / "summary.json").write_text(json.dumps(report, default=str, indent=2), encoding="utf-8")


if __name__ == "__main__":
    main()
