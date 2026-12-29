"""Build the Dove fork from a single checkout on each host."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parent
MEGA = ROOT / "dependencies/megasource"
ANDROID = ROOT / "platform/android"


def run(*args, cwd=ROOT):
    subprocess.run(args, cwd=cwd, check=True)


def setup():
    run("git", "submodule", "update", "--init", "--", "dependencies/megasource")


def desktop(target, jobs):
    build = ROOT / "build" / target
    dest = ROOT / "dist" / target
    if target == "windows":
        source = MEGA
        options = [f"-DMEGA_LOVE={ROOT.as_posix()}"]
        if os.environ.get("VSCMD_ARG_TGT_ARCH") == "x64":
            options += ["-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release"]
            if os.environ.get("VSINSTALLDIR"):
                tools = Path(os.environ["VSINSTALLDIR"]) / "Common7/Tools"
                os.environ.setdefault("VS143COMNTOOLS", str(tools))
            if os.environ.get("VCToolsRedistDir"):
                redist = Path(os.environ["VCToolsRedistDir"])
                options.append(f"-DMSVC_REDIST_DIR={redist.as_posix()}")
        else:
            options += ["-G", "Visual Studio 17 2022", "-A", "x64"]
    else:
        source = ROOT
        options = ["-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release", "-DCMAKE_INSTALL_LIBDIR=lib",
                   "-DCMAKE_INSTALL_RPATH=$ORIGIN/../lib"]
    run("cmake", "-S", source, "-B", build, *options, "-DLOVE_JIT=ON",
        "-DCMAKE_POLICY_VERSION_MINIMUM=3.5", f"-DCMAKE_INSTALL_PREFIX={dest}")
    run("cmake", "--build", build, "--config", "Release", "--parallel", str(jobs),
        "--target", "install")
    exe = dest / ("lovec.exe" if target == "windows" else "bin/love")
    run(exe, "--version", cwd=dest)


def android(game, release, jobs):
    variant = ("embed" if game else "normal") + "NoRecord"
    mode = "release" if release else "debug"
    wrapper = ANDROID / ("gradlew.bat" if os.name == "nt" else "gradlew")
    task = "assemble" + variant[0].upper() + variant[1:] + mode.title()
    props = [f"-PkrdGame={game.resolve()}"] if game else []
    run(wrapper, task, f"--max-workers={jobs}", *props, cwd=ANDROID)
    out = ANDROID / "app/build/outputs/apk" / variant / mode
    metadata = json.loads((out / "output-metadata.json").read_text(encoding="utf-8"))
    apk = out / metadata["elements"][0]["outputFile"]
    with zipfile.ZipFile(apk) as archive:
        for name in ("love", "liblove", "SDL3", "openal", "oboe", "luajit", "c++_shared",
                     "render_sort_android"):
            archive.getinfo(f"lib/arm64-v8a/lib{name}.so")
        if game and archive.getinfo("assets/game.love").file_size != game.stat().st_size:
            sys.exit("Unexpected game.love size in APK")
    dest = ROOT / "dist/android" / apk.name
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(apk, dest)
    print(dest)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=("setup", "linux", "windows", "android"))
    parser.add_argument("-j", "--jobs", type=int, default=min(8, os.cpu_count() or 1))
    parser.add_argument("--game", type=Path, help="Embed a .love archive in the Android APK")
    parser.add_argument("--release", action="store_true", help="Build an unsigned release APK")
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("jobs must be positive")
    if args.target != "android" and (args.game or args.release):
        parser.error("--game and --release are Android options")
    hosts = {"linux": "linux", "windows": "win32"}
    if args.target in hosts and sys.platform != hosts[args.target]:
        parser.error(f"Run the {args.target} build on a {args.target} host")
    if args.game:
        if not zipfile.is_zipfile(args.game):
            parser.error("Expected a .love ZIP archive")
        with zipfile.ZipFile(args.game) as archive:
            if "main.lua" not in archive.namelist():
                parser.error("Expected main.lua at the root of the game archive")
    if args.target == "setup":
        setup()
        return
    if args.target != "linux" and not (MEGA / "CMakeLists.txt").is_file():
        setup()
    if args.target == "android":
        android(args.game, args.release, args.jobs)
    else:
        desktop(args.target, args.jobs)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
