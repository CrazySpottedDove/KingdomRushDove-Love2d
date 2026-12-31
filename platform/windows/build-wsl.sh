#!/usr/bin/env bash
set -euo pipefail

if [[ ! -f dependencies/megasource/CMakeLists.txt || ! -f dependencies/LuaJIT/src/lj_obj.h ]]; then
    python3 build.py setup
fi

# MSVC and the LuaJIT batch build need a drive-letter working directory.
cache=$(git config --local --get dove.windowsBuildDir || true)
if [[ -z "$cache" || ! -d "$cache" ]]; then
    temp=$(cd /mnt/c && cmd.exe /d /c 'echo %TEMP%' | tr -d '\r')
    cache=$(mktemp -d "$(wslpath -u "$temp")/krd.XXXXXX")
    git config --local dove.windowsBuildDir "$cache"
fi

devcmd=$(git config --local --get dove.vsDevCmd || true)
echo "Windows build directory: $cache"
tar --exclude=.git -cf - build.py CMakeLists.txt src extra license.txt readme.md changes.txt dependencies/megasource dependencies/LuaJIT dependencies/luajit-*.patch |
    (cd "$cache" && tar.exe -xf -)
git -C dependencies/LuaJIT log -1 --format=%ct > "$cache/dependencies/LuaJIT/.relver"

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
    python3 -m zipfile -e dist/release/windows.zip dist/release/windows
else
    mkdir -p dist/windows
    rm -f dist/windows/lua51.dll
    cp -r "$cache/dist/windows/." dist/windows/
fi
