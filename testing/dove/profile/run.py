"""Capture Linux user CPU samples during simulated gameplay. Run from any directory."""
import argparse
from bisect import bisect_right
from collections import Counter
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
CASES = ("normal", "notices", "dense", "logic")


def stage(source, game, width=1920, height=1080):
    game.mkdir()
    for folder in ("all", "all-desktop", "kr1", "kr1-desktop", "dove_modules", "lib", "plugin", "patches", "_assets"):
        shutil.copytree(source / folder, game / folder)
    for pattern in ("*.lua", "*.so", "*.dll", "current_version_commit_hash.txt"):
        for path in source.glob(pattern):
            if path.name != "args.lua":
                shutil.copyfile(path, game / path.name)
    main = (game / "main.lua").read_text(encoding="utf-8").replace("love.window.minimize()", "")
    (game / "main.lua").write_text(main + "\n" + (HERE / "scene.lua").read_text(encoding="utf-8"), encoding="utf-8")
    conf = (game / "conf.lua").read_text(encoding="utf-8")
    conf = conf.replace("t.window.width = 320", f"t.window.width = {width}")
    conf = conf.replace("t.window.height = 240", f"t.window.height = {height}")
    (game / "conf.lua").write_text(conf.replace("t.console = true", "t.console = false"), encoding="utf-8")


def capture(work, prefix, case, engine):
    home = work / prefix.name
    home.mkdir()
    env = dict(os.environ, XDG_DATA_HOME=str(home), XDG_CACHE_HOME=str(work / "cache"),
               XDG_CONFIG_HOME=str(home), KRD_TEST_RESOLUTION="1920x1080",
               KRD_PROFILE=case, KRD_BOUNDS=str(prefix.with_suffix(".times")),
               SDL_VIDEODRIVER="offscreen", ALSOFT_DRIVERS="null")
    cmd = ["perf", "record", "--clockid", "mono", "-e", "cpu-clock:u", "-F", "997",
           "-o", prefix.with_suffix(".data"), "--", engine, "game", "-test", "-fps", "144",
           "--renderers", "opengl"]
    log = prefix.with_suffix(".log")
    print("Recording", log, flush=True)
    with log.open("w") as out:
        subprocess.run(["timeout", "-k", "3", "180", *cmd], cwd=work, env=env, check=True,
                       stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT)


def group(lib):
    if lib.startswith("liblove-"):
        return "liblove"
    if lib.startswith(("libgallium", "libGL", "libEGL", "libnvwgf", "libd3d12", "libdxcore")):
        return "driver"
    if lib.startswith("libluajit"):
        return "luajit"
    if lib.startswith("perf-") and lib.endswith(".map"):
        return "jit-map"
    if lib.startswith("libharfbuzz"):
        return "harfbuzz"
    return "other"


def report(prefix):
    lines = prefix.with_suffix(".log").read_text().splitlines()
    data = {k: v for _, k, *v in (line.split() for line in lines if line.startswith("KRD "))}
    start, end, frames, cpu = data["range"]
    for line in lines:
        if line.startswith(("KRD renderer", "KRD scene", "KRD drawcalls")):
            print(line)
    print("Frame ms (mean, median, p95)", *data["frame"])
    bounds = list(map(float, prefix.with_suffix(".times").read_text().split()))
    if len(bounds) != 4 * int(frames):
        raise RuntimeError("Missing frame boundaries")
    cmd = ["perf", "script", "-i", prefix.with_suffix(".data"), "--ns", "--time", start + "," + end,
           "--tid", data["pid"][0], "-F", "tid,time,ip,sym,dso,period"]
    samples = subprocess.check_output(cmd, text=True).splitlines()
    phases = {name: Counter() for name in ("other", "update", "draw", "present")}
    symbols = Counter()
    for line in samples:
        tid, timestamp, weight, ip, rest = line.split(maxsplit=4)
        if tid != data["pid"][0]:
            raise RuntimeError("Unexpected thread in profile")
        phase = tuple(phases)[bisect_right(bounds, float(timestamp.rstrip(":"))) % 4]
        sym, _, dso = rest.rpartition(" (")
        key = group(Path(dso.rstrip(")")).name)
        phases[phase][key] += int(weight)
        if key == "liblove":
            symbols[sym.split("(")[0]] += int(weight)
    totals = sum(phases.values(), Counter())
    total = sum(totals.values())
    if not total:
        raise RuntimeError("No user CPU samples during gameplay")
    print(f"Main thread {float(cpu):.3f} ms/frame, {len(samples)} user CPU samples")
    print(" ".join(f"{k}={100*v/total:.2f}%" for k, v in totals.most_common()))
    for name, phase in phases.items():
        print(name, "estimated ms/frame", " ".join(f"{k}={v/1e6/int(frames):.3f}" for k, v in phase.most_common()))
    for sym, weight in symbols.most_common(6):
        print(f"{100*weight/total:.2f}%  {sym}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game", type=Path)
    parser.add_argument("--case", choices=CASES, action="append")
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--release", action="store_true", help="Measure the packaged Linux player")
    args = parser.parse_args()
    if args.repeat < 1:
        parser.error("--repeat must be positive")
    engine = ROOT / ("dist/release" if args.release else "dist") / "linux/bin/love"
    if not engine.is_file():
        parser.error(f"Build the engine first. Missing {engine}")
    print("Engine", engine, flush=True)
    os.environ["DEBUGINFOD_URLS"] = ""
    dest = ROOT / "build/profile"
    dest.mkdir(parents=True, exist_ok=True)
    results = Path(tempfile.mkdtemp(prefix="run-", dir=dest))
    print("Output", results, flush=True)
    with tempfile.TemporaryDirectory(dir=results) as tmp:
        work = Path(tmp)
        stage(args.game, work / "game")
        for i in range(args.repeat):
            for case in args.case or CASES:
                prefix = results / f"{case}-{i+1}"
                capture(work, prefix, case, engine)
                report(prefix)


if __name__ == "__main__":
    main()
