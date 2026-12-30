# KingdomRushDove-Love2d

这是 KingdomRushDove 使用的 LÖVE 12.0 定制引擎。三端共用根目录的 `src/`，游戏代码和素材保留在游戏仓库。

## 开发与发布

日常提交放在 `dev`，本地 `release` 记录通过构建与回归测试的候选版本。确认候选提交后可在 `release` 分支执行 `git merge --ff-only <已验证的提交>`。切换分支不会改变本地构建参数，也不会自动签名、推送或发布。CI 在 `release` 分支及面向它的 PR 上检查玩家包，其他分支默认检查开发版。手动运行 CI 可勾选 `player`。

默认的桌面开发版保留优化，方便测量真实性能。Linux 保留未剥离的二进制文件，Windows 带控制台启动器 `lovec.exe`，Android 使用可调试的应用包和优化过的原生库。开发产物在 `dist/<平台>/`。

在任一分支添加 `--release` 或 `RELEASE=1` 构建玩家版。桌面构建缓存位于 `build/release/`，Gradle 独立管理 Android 的构建变体。发布时取下表列出的归档文件，桌面归档只包含启动程序、运行库和许可证。Linux 依赖宿主系统的动态库。

| 目标 | 命令 | 玩家包 |
| --- | --- | --- |
| Windows x64 | `make windows RELEASE=1` | `dist/release/windows.zip` |
| Linux | `make linux RELEASE=1` | `dist/release/linux.tar.gz` |
| Android arm64 启动器 | `make android RELEASE=1` | `dist/release/android/*normal*unsigned.apk` |
| Android arm64 内嵌游戏 | `make android-package GAME=/path/game.love RELEASE=1` | `dist/release/android/*embed*unsigned.apk` |

玩家版对桌面引擎启用链接时优化和无用代码剔除，Linux 仅在安装阶段剥离符号。Android 保留 LTO、R8 和资源压缩，同时在链接时合并可安全合并的相同函数。沿用原有模块集合、LuaJIT 和 FFI，不要求玩家 CPU 支持构建机器的特有指令集。

## 从根目录构建

需要 Git、Python 3.9+ 和 CMake。首次克隆可加 `--recurse-submodules`，也可运行 `python build.py setup` 初始化锁定的 megasource 和 LuaJIT 子模块。

| 目标 | 命令 | 产物 |
| --- | --- | --- |
| Linux | `python3 build.py linux` | `dist/linux/bin/love` 和 `dist/linux/lib/` |
| Windows x64 | `python build.py windows` | `dist/windows/love.exe`、`lovec.exe` 和运行库 |
| Android arm64 调试启动器 | `python3 build.py android` | `dist/android/*.apk` |
| Android 内嵌游戏 | `python3 build.py android --game /path/to/game.love` | `dist/android/*embed*.apk` |

也可以用 `make linux`、`make windows`、`make android` 或 `make android-package GAME=/path/to/game.love`。用 `-j 4` 或 `JOBS=4` 限制构建并发。桌面端构建在对应系统上执行。三端的持续集成配置见 [Dove 工作流](.github/workflows/dove.yml)。

- Linux 需要 GCC、GNU Make、Ninja、pkg-config、SDL3、FreeType、HarfBuzz、OpenAL、ModPlug、Theora、Vorbis、Ogg、zlib 和开发头文件。运行 `dist/linux/bin/love testing/dove` 验证启动，或把最后一个参数换成游戏目录。安装目录依赖系统动态库。
- Windows 使用 Visual Studio 2022 的 C++ 桌面工具和 Windows SDK。在 x64 开发者命令行中使用 Ninja，普通终端使用 VS 生成器。WSL 中用 `make windows` 自动同步到 Windows 临时目录，复用编译缓存并将产物复制回来。如果 VS 未注册，用 `git config --local dove.vsDevCmd 'D:\路径\Common7\Tools\VsDevCmd.bat'` 指定入口。
- Android 在 Linux 上使用宿主 C 编译器、GNU Make、JDK 17、SDK 35、NDK 27.1.12297006 和 SDK CMake 3.22.1。设置 `ANDROID_HOME`，或在 `platform/android/local.properties` 中配置 `sdk.dir`。Gradle 包装器、Java 和清单均在 `platform/android/`。调试包使用 `.debug` 包名后缀。存档仍沿用 Dove 的公共目录。
- Android 的 `librender_sort_android.so` 由 [render_sort.c](platform/android/app/src/main/cpp/render_sort.c) 随引擎构建。同步游戏仓库的 `all/render_sort.c` 时需要保持 `ffi_sort` 的签名和结构体布局一致。CI 检查 APK 内原生库的 ZIP 对齐和 ELF 加载段对齐。
- 嵌入的 ZIP 必须在根目录包含 `main.lua`。构建只把它复制到生成目录。附加 `--release` 或 `RELEASE=1` 默认生成未签名 APK，版本由 `platform/android/gradle.properties` 控制。游戏打包脚本用 `python3 build.py android --release --game /path/game.love`，通过 `--version-code` 和 `--version-name` 指定版本，通过 `--signing` 传入仓库外的本机属性文件路径。该文件使用 UTF-8，包含 `storeFile`（绝对路径）、`storePassword`、`keyAlias` 和 `keyPassword`，只允许当前用户读取。

## LuaJIT

三端都从 [dependencies/LuaJIT](dependencies/LuaJIT) 构建。LuaJIT 和 [lua-https](src/libraries/luahttps) 静态链接进引擎库（Windows 的 `love.dll`、Linux 的 `liblove-*.so` 和 Android 的 `libliblove.so`）。启动器和引擎共享同一份 Lua API，脚本直接使用 `require("ffi")` 和 `require("https")`。请配套更新启动器和引擎库，移除旧的独立 LuaJIT 和 HTTPS 库。更新时在子模块检出上游提交，检查开发补丁能否应用，再在本仓库提交子模块指针。构建过程只在各平台的构建目录里生成文件。

开发版应用 [luajit-dev.patch](dependencies/luajit-dev.patch)。调用 `jit.dovestats(true)` 开启统计，`jit.dovestats()` 读数，`jit.dovestats(false)` 停止计数。计数器在同一虚拟机的协程之间共享，开关不会清零。玩家版不包含这个补丁。

按返回顺序，前三项是 GC、GC 原子阶段、JIT 录制及编译的累计时钟计数。原子阶段已包含在 GC 中，JIT 耗时扣除了内部 GC。随后是分配增长字节数、增量 GC 步数、原子阶段次数、成功编译数、中止数、全局 trace 清空次数、完整 GC 次数和时钟频率。两次读数之差除以频率得到秒数。分配量包含扩容，不扣除释放。计时包含线程被挂起的时间。

## 多纹理 SpriteBatch

本分支新增 `love.graphics.newMultiSpriteBatch([size], [usage])`，返回普通的 `SpriteBatch` 对象。默认初始容量为 1000 个精灵，默认用法为 `"dynamic"`。容量不足时自动扩容。原有 `newSpriteBatch(texture, ...)` 和数组纹理接口保持原样。

```lua
local G = love.graphics
local batch = G.newMultiSpriteBatch(256, "stream")

local function drawSprites(atlasA, atlasB, quadA, quadB)
    batch:clear()
    batch:add(atlasA, quadA, 10, 20)
    batch:add(atlasB, quadB, 30, 20)
    batch:add(atlasA, quadA, 50, 20)
    G.draw(batch)
end
```

| 多纹理批次方法 | 行为 |
| --- | --- |
| `batch:add(texture, [quad,] ...)` | 返回从 1 开始的精灵编号。省略 Quad 时绘制整张纹理。后续参数支持原有位置、旋转、缩放等参数或 Transform。 |
| `batch:registerFrame(texture, quad)` | 注册一对纹理和 Quad，返回当前批次内从 1 开始的帧编号。批次持有这两个对象。 |
| `batch:addBuffer(byteData, count)` | 依次追加前 count 条指令。调用返回后可以立即复用 ByteData。批次的当前颜色保持不变。 |
| `batch:clearFrames()` | 清空注册表并释放对应引用。旧编号失效，后续注册可以复用编号。已经追加的精灵仍然有效。 |
| `batch:set(id, texture, [quad,] ...)` | 重写已有精灵的纹理、几何、颜色和变换。 |
| `batch:getTexture(id)` | 读取指定精灵的纹理。 |
| `batch:setTexture(texture, id)` | 仅替换纹理，保持原来的顶点位置和归一化 UV。尺寸改变时可用 `set` 重建几何。 |
| `batch:isMultiTexture()` | 新构造器返回的批次为 true，单纹理和数组纹理批次为 false。 |

默认着色器每次最多采样 8 张不同的可读 2D 纹理，可混合尺寸。第 9 张会触发内部分批，保持添加顺序和透明混合顺序。只支持普通 Image 采样，整数纹理、深度比较采样和数组纹理不能混入。批次保留精灵使用的纹理引用，`clear()` 释放这些引用。纹理槽使用 `VertexTexCoord.z`，不能替换该顶点属性。

自定义 Shader 下按连续同纹理的精灵分组，继续使用原有的 `MainTex` 和二维 UV。改变 Shader、混合模式、裁剪区域、Canvas 或其他绘制状态前，先绘制当前批次。批次不会保存每个精灵的图形状态。跨版本插件可以通过 `if love.graphics.newMultiSpriteBatch then ... end` 探测支持。

### 批量提交精灵

游戏的 `all/render_utils.lua` 通过 LuaJIT FFI 写入可复用的 `love.data.newByteData`。每条指令采用本机字节序，长度为 56 字节。使用 `getFFIPointer()` 时必须保留 ByteData 对象的强引用。

```c
struct SpriteCommand {
    uint32_t frame;
    float x, y, angle, sx, sy, ox, oy, kx, ky;
    float r, g, b, a;
};
```

`frame` 来自 `registerFrame`。变换参数顺序与 `add` 相同，角度用弧度，颜色分量范围为 0 到 1。所有字段都需要赋值，原始大小和原色对应 `sx = sy = r = g = b = a = 1`。提交时读取 Quad 的当前视口。指令数量超出缓冲区或帧编号无效时，整次追加失败。

缓冲区写满时可继续调用 `addBuffer`，中途无需绘制。绘制后调用 `clear()` 可以复用注册表。图集卸载或替换后调用 `clearFrames()` 并丢弃缓存的编号。

使用 `dist/linux/bin/love testing/dove/multisprite --renderers opengl` 验证像素、绘制次数、指令校验和资源释放，也可指定 `vulkan`。

### Vulkan 顶点上传与 Android 支持

每帧重建的批次建议显式传 `"stream"`。Vulkan 后端为单纹理、数组纹理和多纹理批次共享一块按帧轮换的顶点缓冲区。`flush()` 或首次绘制时只复制已添加的精灵，重复绘制未修改的批次会复用当前帧的切片。修改后重新绘制会追加一个完整快照，因此较少变化、跨帧复用的大批次宜保留 `"dynamic"` 或 `"static"`。调用方无需改变上传或绘制的顺序。

Android 版本包含 Vulkan 和 OpenGL ES。Vulkan 需要设备至少支持 1.1 并通过引擎的设备检查。默认配置下，无法创建 Vulkan 后端时引擎会尝试 OpenGL ES。两个后端都支持多纹理接口，着色器使用 8 个常量采样器下标。OpenGL ES 保留自己的缓冲区上传方式。可用 `love.graphics.getRendererInfo()` 确认实际后端。

用调试启动器打开打包为 `.love` 的 [SpriteBatch 自检](testing/dove/multisprite/main.lua)，可以在手机屏幕查看后端、GPU、像素和分批测试结果。若要单独测 GLES，在测试包的 `conf.lua` 内设置 `t.graphics.renderers = {"opengl"}`。

## 战斗性能测试

Windows x64 和 Linux 可以用 [第一关百倍出怪测试](testing/dove/profile/wave.md) 交替运行两个引擎，记录每帧耗时、LuaJIT 调用栈、纹理占用和关卡往返后的图集帧数。

Linux 构建完成后，用 `python3 testing/dove/profile/run.py ~/KingdomRushDove --repeat 2` 采集主线程运行数据。加 `--batches` 单独统计精灵批次拆分原因。测试使用临时游戏副本。详见[测试方法和实测结果](testing/dove/profile/README.md)。

## 同步官方更新

本项目从 Dove 定制提交 `640dba246` 起步，初始分叉点为 `5670df13b`。合并提交 `435a8b977` 已纳入官方 main 至 `cd273035e`。Android 外壳来自原工程 `476ccee9` 及本地构建参数，保留了安卓排序库，移除了本地签名配置。物理、手柄、视频模块沿用原来的裁剪设置。

`make upstream` 获取 [LÖVE 的 main 分支](https://github.com/love2d/love/commits/main/) 并列出差异，不会合并。手动操作时可使用以下命令。

```sh
git fetch upstream main
git log --oneline HEAD..upstream/main
git merge-tree --write-tree HEAD upstream/main
```

`merge-tree` 只检查已提交的树。合入前先在独立分支测试三端，并用实际游戏验证插件、存档和渲染。Windows 和 Android 共用 [megasource](https://github.com/love2d/megasource) 的固定提交，单独评估其中的 SDL3 更新。合并引擎时不会自动更新 Android 外壳。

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
