"""Capture Linux user CPU samples during simulated gameplay. Run from any directory."""
import argparse
from bisect import bisect_right
from collections import Counter
import os
from pathlib import Path
import re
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


def enable_multi(game):
    """Adapt the disposable copy only. Keep capacity and shader boundaries."""
    path = game / "all/render_utils.lua"
    source = path.read_text()
    if "G.newMultiSpriteBatch(" in source:
        return
    edits = [
        (2, r"G\.newSpriteBatch\(temp_canvas, ", "G.newMultiSpriteBatch("),
        (6, r"if last_texture then\s+batch:setTexture\(last_texture\)\s+end", ""),
        (4, r"if ss\.atlas then\s+current_atlas = ss\.atlas\s+last_texture = I:i\(ss\.atlas\)\s+end", ""),
        (4, r"if batch_count == BATCH_SIZE or f\._shader ~= current_shader or ss\.atlas and ss\.atlas ~= current_atlas then",
         """if ss.atlas and ss.atlas ~= current_atlas then
            current_atlas = ss.atlas
            last_texture = I:i(ss.atlas)
        end
        if batch_count == BATCH_SIZE or f._shader ~= current_shader then"""),
        (4, r"batch:add\(ss\.quad,", "batch:add(last_texture, ss.quad,"),
    ]
    for expected, pattern, replacement in edits:
        source, count = re.subn(pattern, replacement, source)
        if count != expected:
            raise RuntimeError("Check multi-texture adapter against all/render_utils.lua")
    path.write_text(source)


def count_batches(game):
    # Only instrument the disposable copy. Refuse to count if the loop has changed.
    path = game / "all/render_utils.lua"
    source = path.read_text()
    if "G.newMultiSpriteBatch(" in source:
        draw = "G.draw(batch)"
        if source.count(draw) != 1 or source.count("flush()") != 3:
            raise RuntimeError("Check the shared flush function in all/render_utils.lua")
        path.write_text(source.replace("local function flush()", "local function flush(shaderChange)")
                        .replace("flush()\n", "flush(true)\n", 1)
                        .replace(draw, """
            local profile = _G.krdBatchCounts
            if profile then
                if shaderChange then profile.shader = profile.shader + 1 end
                profile.total = profile.total + 1
                profile.sprites = profile.sprites + batch:getCount()
            end
            G.draw(batch)"""))
        return
    split = "if batch_count == BATCH_SIZE or f._shader ~= current_shader or ss.atlas and ss.atlas ~= current_atlas then"
    if source.count(split) != 4 or source.count("G.draw(batch)") != 6:
        raise RuntimeError("Check the batch split conditions in all/render_utils.lua")
    source = source.replace(split, split + """
        local profile = _G.krdBatchCounts
        if profile and batch_count > 0 then
            if f._shader ~= current_shader then profile.shader = profile.shader + 1
            elseif ss.atlas and ss.atlas ~= current_atlas then profile.atlas = profile.atlas + 1
            else profile.capacity = profile.capacity + 1 end
        end
    """)
    path.write_text(source.replace("G.draw(batch)", """
        if _G.krdBatchCounts then
            krdBatchCounts.total = krdBatchCounts.total + 1
            krdBatchCounts.sprites = krdBatchCounts.sprites + batch_count
        end
        G.draw(batch)
    """))


def capture(work, prefix, case, batches, engine):
    home = work / prefix.name
    home.mkdir()
    env = dict(os.environ, XDG_DATA_HOME=str(home), XDG_CACHE_HOME=str(work / "cache"),
               XDG_CONFIG_HOME=str(home), KRD_TEST_RESOLUTION="1920x1080",
               KRD_PROFILE=case, KRD_BOUNDS=str(prefix.with_suffix(".times")),
               SDL_VIDEODRIVER="offscreen", ALSOFT_DRIVERS="null")
    cmd = [engine, "game", "-test", "--renderers", "opengl"]
    if batches:
        env["KRD_BATCH_PROFILE"] = "1"
    else:
        env.pop("KRD_BATCH_PROFILE", None)
        cmd = ["perf", "record", "--clockid", "mono", "-e", "cpu-clock:u", "-F", "997",
               "-o", prefix.with_suffix(".data"), "--", *cmd]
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


def report(prefix, batches):
    lines = prefix.with_suffix(".log").read_text().splitlines()
    data = {k: v for _, k, *v in (line.split() for line in lines if line.startswith("KRD "))}
    start, end, frames, cpu = data["range"]
    for line in lines:
        if line.startswith(("KRD renderer", "KRD scene", "KRD drawcalls", "KRD batch")):
            print(line)
    if batches:
        return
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
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--batches", action="store_true", help="Count sprite batch splits instead of sampling CPU")
    mode.add_argument("--multi", action="store_true", help="Use multi-texture SpriteBatches in the temporary game")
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
        if args.batches:
            count_batches(work / "game")
        if args.multi:
            enable_multi(work / "game")
        cases = args.case or (("normal", "dense") if args.batches else CASES)
        for i in range(args.repeat):
            for case in cases:
                prefix = results / f"{case}-{i+1}"
                capture(work, prefix, case, args.batches, engine)
                report(prefix, args.batches)


if __name__ == "__main__":
    main()
