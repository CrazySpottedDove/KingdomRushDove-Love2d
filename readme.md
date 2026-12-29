# KingdomRushDove-Love2d

这是 KingdomRushDove 使用的 LÖVE 12.0 定制开发版。三端共用根目录的 `src/`，游戏代码和素材保留在游戏仓库。

## 从根目录构建

需要 Git、Python 3.9+ 和 CMake。首次克隆可加 `--recurse-submodules`，也可运行 `python build.py setup` 初始化锁定的 megasource 依赖。Linux 直接使用系统库。

| 目标 | 命令 | 产物 |
| --- | --- | --- |
| Linux | `python3 build.py linux` | `dist/linux/bin/love` 和 `dist/linux/lib/` |
| Windows x64 | `python build.py windows` | `dist/windows/love.exe`、`lovec.exe` 和运行库 |
| Android arm64 调试启动器 | `python3 build.py android` | `dist/android/*.apk` |
| Android 内嵌游戏 | `python3 build.py android --game /path/to/game.love` | `dist/android/*embed*.apk` |

也可以用 `make linux`、`make windows`、`make android` 或 `make android-package GAME=/path/to/game.love`。用 `-j 4` 或 `JOBS=4` 限制构建并发。桌面端构建在对应系统上执行。三端的持续集成配置见 [Dove 工作流](.github/workflows/dove.yml)。

- Linux 需要 Ninja、pkg-config、SDL3、LuaJIT、FreeType、HarfBuzz、OpenAL、ModPlug、Theora、Vorbis、Ogg、zlib 和开发头文件。运行 `dist/linux/bin/love testing/dove` 验证启动，或把最后一个参数换成游戏目录。安装目录依赖系统动态库。
- Windows 使用 Visual Studio 2022 的 C++ 桌面工具和 Windows SDK。在 x64 开发者命令行中使用 Ninja，普通终端使用 VS 生成器。WSL 中用 `make windows` 自动同步到 Windows 临时目录，复用编译缓存并将产物复制回来。如果 VS 未注册，用 `git config --local dove.vsDevCmd 'D:\路径\Common7\Tools\VsDevCmd.bat'` 指定入口。
- Android 使用 JDK 17、SDK 35、NDK 27.1.12297006 和 SDK CMake 3.22.1。设置 `ANDROID_HOME`，或在 `platform/android/local.properties` 中配置 `sdk.dir`。Gradle 包装器、Java 和清单均在 `platform/android/`。调试包使用 `.debug` 包名后缀。存档仍沿用 Dove 的公共目录。
- 嵌入的 ZIP 必须在根目录包含 `main.lua`。构建只把它复制到生成目录。附加 `--release` 或 `RELEASE=1` 生成未签名 APK，版本由 `platform/android/gradle.properties` 控制。发布签名和游戏仓库原有的打包流程独立管理。

## 同步官方更新

本项目从 Dove 定制提交 `640dba246` 起步，初始分叉点为 `5670df13b`。合并提交 `435a8b977` 已纳入官方 main 至 `cd273035e`。Android 外壳来自原工程 `476ccee9` 及本地构建参数，保留了安卓排序库，移除了本地签名配置。物理、手柄、视频模块沿用原来的裁剪设置。

`make upstream` 获取 [LÖVE 的 main 分支](https://github.com/love2d/love/commits/main/) 并列出差异，不会合并。手动操作时可使用以下命令。

```sh
git fetch upstream main
git log --oneline HEAD..upstream/main
git merge-tree --write-tree HEAD upstream/main
```

`merge-tree` 只检查已提交的树。合入前先在独立分支测试三端，并用实际游戏验证插件、存档和渲染。Windows 和 Android 共用 [megasource](https://github.com/love2d/megasource) 的固定提交，单独评估其中的 SDL3 和 LuaJIT 更新。合并引擎时不会自动更新 Android 外壳。

## 上游说明

LÖVE is an *awesome* framework you can use to make 2D games in Lua. It's free, open-source, and works on Windows, macOS, Linux, Android, and iOS.

[![Build Status: Github CI](https://github.com/love2d/love/workflows/continuous-integration/badge.svg)](https://github.com/love2d/love/actions?query=workflow%3Acontinuous-integration)

Documentation
-------------

We use our [wiki][wiki] for documentation.
If you need further help, feel free to ask on our [forums][forums], our [Discord server][discord], or our [subreddit][subreddit].

Repository
----------

We use the 'main' branch for development of the next major release, and therefore it should not be considered stable.

There are also branches for currently released major versions, which may have fixes and changes meant for upcoming patch releases within that major version.

We tag all our releases (since we started using mercurial and git), and have binary downloads available for them.

Experimental changes are sometimes developed in a separate [love-experiments][love-experiments] repository.

Builds
------

Files for releases are in the [releases][releases] section on GitHub. [The site][site] has links to files and additional platform content for the latest release.

There are also unstable/nightly builds:

- Builds for some platforms are automatically created after each commit and are available through GitHub's CI interfaces.
- For ubuntu linux they are in [ppa:bartbes/love-unstable][unstableppa]
- For arch linux there's [love-git][aur] in the AUR.

Test Suite
----------

The test suite in `testing/` covers all the LÖVE APIs, and tests them the same way developers use them. You can view current test coverage from any [action][workflows].  
You can run the suite locally like you would run a normal LÖVE project, e.g.:  
`love testing`

See the [readme][testsuite] in the testing folder for more info.  

Contributing
------------

The best places to contribute are through the issue tracker and the official Discord server.

For code contributions, pull requests and patches are welcome. Be sure to read the [source code style guide][codestyle].
Changes and new features typically get discussed in the issue tracker or on Discord or the forums before a pull request is made.

> [!NOTE] 
> Pull requests, bug reports, and other contributions made with LLM / generative AI technology will not be accepted.

Compilation
-----------

### Windows
Follow the instructions at the [megasource][megasource] repository page.

### *nix
Because in-tree builds are not allowed, the Makefiles needs to be generated in a separate build directory. In this example, folder named `build` is used:

	$ cmake -B build -S. --install-prefix $PWD/prefix # this will create the directory `build/`.
	$ cmake --build build --target install -j$(nproc) # this will build with all cores and put the files in `prefix/`.

> [!NOTE]  
> CMake 3.15 and earlier doesn't support `--install-prefix`. In that case, use `-DCMAKE_INSTALL_PREFIX=` instead.

### macOS
Download or clone [this repository][dependencies-apple] and copy, move, or symlink the `macOS/Frameworks` subfolder into love's `platform/xcode/macosx` folder and the `shared` subfolder into love's `platform/xcode` folder.

Then use the Xcode project found at `platform/xcode/love.xcodeproj` to build the `love-macosx` target.

### iOS
Building for iOS requires macOS and Xcode.

Download the `love-apple-dependencies` zip file corresponding to the LÖVE version being used from the [Releases page][dependencies-ios],
unzip it, and place the `iOS/libraries` subfolder into love's `platform/xcode/ios` folder and the `shared` subfolder into love's `platform/xcode` folder.

Or, download or clone [this repository][dependencies-apple] and copy, move, or symlink the `iOS/libraries` subfolder into love's `platform/xcode/ios` folder and the `shared` subfolder into love's `platform/xcode` folder.

Then use the Xcode project found at `platform/xcode/love.xcodeproj` to build the `love-ios` target.

See `readme-iOS.rtf` for more information.

### Android
Visit the [Android build repository][android-repository] for build instructions.

Dependencies
------------

- SDL3
- OpenGL 3.3+ / OpenGL ES 3.0+ / Vulkan / Metal
- OpenAL
- Lua / LuaJIT / LLVM-lua
- FreeType
- harfbuzz
- ModPlug
- Vorbisfile
- Theora

[site]: https://love2d.org
[wiki]: https://love2d.org/wiki
[forums]: https://love2d.org/forums
[discord]: https://discord.gg/rhUets9
[subreddit]: https://www.reddit.com/r/love2d
[dependencies-apple]: https://github.com/love2d/love-apple-dependencies
[dependencies-ios]: https://github.com/love2d/love/releases
[megasource]: https://github.com/love2d/megasource
[unstableppa]: https://launchpad.net/~bartbes/+archive/love-unstable
[aur]: https://aur.archlinux.org/packages/love-git
[love-experiments]: https://github.com/slime73/love-experiments
[codestyle]: https://love2d.org/wiki/Code_Style
[android-repository]: https://github.com/love2d/love-android
[releases]: https://github.com/love2d/love/releases
[testsuite]: https://github.com/love2d/love/tree/main/testing
[workflows]: https://github.com/love2d/love/actions/workflows/main.yml?query=branch%3Amain
