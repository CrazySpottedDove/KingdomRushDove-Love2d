#!/usr/bin/env bash
set -euo pipefail

mkdir -p build
exec 9>build/windows.lock
flock 9

if [[ ! -f dependencies/megasource/CMakeLists.txt || ! -f dependencies/LuaJIT/src/lj_obj.h ]]; then
    python3 build.py setup
fi

sources=(src extra dependencies/megasource dependencies/LuaJIT)
inputs=(build.py CMakeLists.txt license.txt readme.md changes.txt "${sources[@]}" dependencies/luajit-*.patch)
relver=$(git -C dependencies/LuaJIT log -1 --format=%ct)
devcmd=$(git config --local --get dove.vsDevCmd || true)
if [[ ${2:-} == --release ]]; then
    stamp=build/windows-release.inputs
    archive=dist/release/windows.zip
    fingerprint=$({
        find "${inputs[@]}" Makefile "$0" -name .git -prune -o \( -type f -o -type l \) -printf '%p %s %T@ %C@\0' | LC_ALL=C sort -z
        printf '%s\n' "$relver" "$devcmd"
    } | sha256sum)
    if [[ -f "$stamp" && -f "$archive" && "$(<"$stamp")" == "$fingerprint $(sha256sum "$archive")" ]]; then
        echo "Windows Release is up to date."
        exit 0
    fi
fi

# MSVC and the LuaJIT batch build need a drive-letter working directory.
cache=$(git config --local --get dove.windowsBuildDir || true)
if [[ -z "$cache" || ! -d "$cache" ]]; then
    temp=$(cd /mnt/c && cmd.exe /d /c 'echo %TEMP%' | tr -d '\r')
    cache=$(mktemp -d "$(wslpath -u "$temp")/krd.XXXXXX")
    git config --local dove.windowsBuildDir "$cache"
fi

echo "Windows build directory: $cache"
# Remove stale files from the source mirror, including after an interrupted copy.
find "${inputs[@]}" -name .git -prune -o \( -type f -o -type l \) -print0 |
    (cd "$cache" && python.exe -c '
from pathlib import Path
import sys
active = set(sys.stdin.buffer.read().decode("utf-8").split("\0"))
active.add("dependencies/LuaJIT/.relver")
for root in map(Path, sys.argv[1:]):
    for path in root.rglob("*"):
        if path.as_posix() not in active and ".git" not in path.parts and path.is_file():
            path.unlink()
for path in Path("dependencies").glob("luajit-*.patch"):
    if path.as_posix() not in active:
        path.unlink()
' "${sources[@]}")
tar --exclude=.git -cf - "${inputs[@]}" |
    (cd "$cache" && tar.exe -xf -)
printf '%s\n' "$relver" > "$cache/dependencies/LuaJIT/.relver"

(
    cd "$cache"
    if [[ -n "$devcmd" ]]; then
        cmd.exe /d /c call "$devcmd" -arch=amd64 -host_arch=amd64 '&&' python build.py windows -j "$@"
    else
        python.exe build.py windows -j "$@"
    fi
)
if [[ ${2:-} == --profile-* ]]; then
    profile=build/${2#--profile-}/windows
    mkdir -p "$profile"
    cp "$cache/$profile"/stage/*.{exe,dll} "$profile/"
elif [[ ${2:-} == --release ]]; then
    mkdir -p dist/release
    cp "$cache/dist/release/windows.zip" dist/release/
    rm -f dist/release/windows/lua51.dll
    python3 -m zipfile -e "$archive" dist/release/windows
    printf '%s %s\n' "$fingerprint" "$(sha256sum "$archive")" > "$stamp"
else
    mkdir -p dist/windows
    rm -f dist/windows/lua51.dll
    cp -r "$cache/dist/windows/." dist/windows/
fi
