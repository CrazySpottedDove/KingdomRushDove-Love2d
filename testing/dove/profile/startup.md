# Windows Vulkan 启动分析

在 WSL 的引擎根目录运行以下命令。把游戏路径改成安装目录下包含 `main.lua` 的文件夹，输出路径须尚不存在。

```bash
bash platform/windows/build-wsl.sh 12 --profile-startup
python.exe -B -X utf8 "$(wslpath -w "$PWD/testing/dove/profile/startup.py")" \
  'D:\Local-App\王国保卫战Dove版\KingdomRushDove' \
  "$(wslpath -w "$PWD/build/startup/windows/love.exe")" \
  'D:\Tmp\krd-startup-sample' --launcher --details --repeat 2
```

计时版单独构建到 `build/startup/windows`，使用玩家版编译选项。常规开发版和分发包均不包含计时接口。探针复制游戏、设置、插件和存档到临时目录，使用独立的 LÖVE 标识和 Windows 桌面。沿用跳过启动器、进入地图的配置，打开正常音频设备后将音量归零。首次地图提交后退出并清理副本。输出文件名按启动顺序编号。

- `--launcher` 从副本的启动器 EXE 进入游戏。省略时直接运行 `love.exe . --renderers vulkan`。两种方式都会核对实际渲染器。
- `--details` 统计 Lua 侧文件查询、加载、着色器和各个模块的耗时，包装函数本身也有少量开销。
- `--repeat` 在同一份副本上重复启动。首次复制后启动和后续启动应分别分析，文件缓存、系统扫描、后台任务及驱动状态都可能影响耗时。

## 时间口径

TSV 的前三列是从创建外层进程前开始的累计毫秒数、与上一标记的间隔以及标记名。原生与 Lua 标记共用 Windows 性能计数器，主线程与 OpenAL 工作线程的时间点会交错。跨越多条标记的阶段用结束时间减开始时间。

| 标记 | 含义 |
| --- | --- |
| `process.created` | 根据进程创建时间和系统时间估算的 love.exe 创建时刻 |
| `main` | 进入引擎 main，前一段包括系统加载器和运行库初始化 |
| `openal.begin` 到 `openal.context` | 工作线程打开设备及创建上下文 |
| `openal.wait` 到 `openal.ready` | 主线程等待音频工作线程结束 |
| `window.shown` | SDL_ShowWindow 返回 |
| `first.present.end` | 加载画面首次 present 返回 |
| `map.present.end` | director 已切到地图时的首次 present 返回 |

独立桌面上的提交时间无法直接代表物理屏幕亮起或首次点击响应的时间。末尾 `cost` 行依次给出项目、次数和累计毫秒数。未缓存的 `require` 耗时扣除了嵌套的模块加载。文件查询和读取仍包含在调用者的耗时中。原生 `load.read` 与 `load.compile` 覆盖从 main.lua 开始的主线程 w_load 调用，包含由引擎搜索器直接加载的文件。Lua 包装的 `fs.load` 只统计经过该 Lua 接口的调用。不同层次的数据有重叠。

## 2026-12-30 样本

通过安装版启动器的副本进入 2560 × 1440 地图，加载 24 个插件。下表为同一份副本、同一计时引擎连续启动两次的结果，单位为毫秒。采样时已实验性延迟 LuaSocket 脚本编译，仍有传感器初始化。这组数据用于定位耗时，不能据此推断裁剪后玩家版的加速幅度。

| 里程碑或阶段 | 复制后首次 | 再启动 |
| --- | ---: | ---: |
| 启动至 love.exe 创建 | 1704 | 163 |
| 启动至显示窗口 | 3448 | 1268 |
| 启动至加载画面提交 | 4716 | 2206 |
| 启动至地图提交 | 15139 | 4734 |
| OpenAL 设备及上下文 | 165 | 162 |
| SDL 建窗至显示 | 362 | 443 |
| vkCreateSwapchainKHR | 729 | 577 |
| 默认着色器 | 107 | 104 |
| 英雄注册 | 1545 | 526 |
| 世代注册 | 365 | 70 |
| 插件扫描、加载及初始化 | 1281 | 423 |
| 实体模板加载 | 4870 | 579 |
| getInfo 共 5037 次 | 3486 | 817 |
| 其中未命中 4184 次 | 2748 | 639 |
| 读取 636 个 Lua 块 | 4843 | 466 |
| 编译这些 Lua 块 | 391 | 372 |

再启动时，显示窗口到加载画面提交相隔 938 毫秒，创建交换链占约 61%。地图加载期间，路径探测和脚本读取值得优先处理。游戏的 main.lua 会按顺序查找 12 个根目录下的 `?.lua` 与 `?/init.lua`。若做路径索引，需要保留同名文件优先级、插件覆盖及挂载变化的语义。上述未命中统计也包含模块查找以外的查询。

传感器模块在三次启用它的启动中耗时 22 至 29 毫秒。原引擎每次创建 Lua 状态时都编译 10 个 LuaSocket 脚本。独立 Windows 测量中，原版和按需加载实验版各新建 9 个状态，luaopen_love 耗时中位数分别为 3.24 和 0.35 毫秒，调用前后 Lua 堆增量中位数分别为 150 和 40 KiB。这个差值针对单个 Lua 状态，多个工作线程可以重叠执行。

## 目录缓存与并行音频初始化

游戏用 `love.filesystem.setRequireDirectoryCache(true)` 在加载 director 和插件期间开启缓存，完成后传入 `false` 关闭并清空。缓存默认关闭。它只记住嵌套模块名首段对应的路径是否存在，按原顺序查找文件。更换搜索路径、挂载或卸载、通过 LÖVE 创建目录或删除文件时会清空缓存。外部程序直接创建目录时需要重新开关缓存。

从 main.lua 开始，TSV 的 `count` 行统计主线程的原生模块查找。一次 Windows Vulkan 隔离副本启动中，`search.directory` 探测了 141 次目录，`search.skipped` 跳过了 2996 次候选文件查询，`search.hit` 和 `search.miss` 分别为 538 次和 530 次。Lua 层 `fs.getInfo` 单独统计。引擎改用原生搜索器后，不能只比较 Lua 层的计数。

这次从 love.exe 直接启动，OpenAL 准备耗时 450.9 毫秒，主线程等待 78.6 毫秒。两者之差表示与其他初始化重叠的时间。文件缓存和启动入口与前一组样本不同，无法据此推算端到端加速幅度。

这次 24 个已启用插件全部完成初始化。移除 `plugin/all/?.lua` 时，游戏仍能进地图，但这 24 个插件都找不到 `hook_utils`。探针会在 TSV 写入 `plugin.load.failed.<入口>.<模块>` 或 `plugin.init.failed.<入口>.<模块>` 并报告失败。检查加载结果时也应核对预期插件列表。

## 玩家版模块

Windows、Linux 和 Android 的 `DOVE_PLAYER` 构建已去除 `love.sensor`、LuaSocket 及其附带的 MIME 和 LTN12 等模块，开发版仍保留。请在插件发布前检查依赖。更新器可继续使用原有的 `require("https").request`。触摸、鼠标和键盘的事件分发独立于传感器模块。

Windows x64 的 love.dll 从 8,152,576 字节减至 7,976,960 字节。无窗口启动检查验证了玩家版的模块列表和本机 HTTP 测试，包括分段读取、上传、进度、取消与超时。未在最终玩家版内启用启动计时。

## Windows Vulkan 首帧

在同一台机器的隔离桌面上，使用带启动计时的玩家配置，以桌面全屏模式创建窗口。以下是一次变更前后的引擎测量，单位为毫秒。探针先绘制并提交一帧，再加载游戏的 12 个着色器，不经过启动器、实体库和插件。

| 区间 | 变更前 | 变更后 |
| --- | ---: | ---: |
| `window.refresh.begin` 至 `window.refresh.end` | 162.76 | < 0.01 |
| `vk.createSwapchain.begin` 至 `vk.createSwapchain.end` | 641.51 | 643.09 |
| `vk.shader.begin` 至 `vk.shader` | 102.29 | 13.86 |
| `window.shown` 至首次 present 返回 | 1024.46 | 783.68 |

Windows 窗口和桌面全屏直接读取桌面刷新率。两次均读到 144 Hz。独占全屏仍查询当前显示模式。交换链始终在窗口线程创建，glslang 的两套符号表在工作线程初始化。本次 `vk.warmup.begin` 到 `vk.warmup.end` 的 91.54 毫秒全部落在交换链创建期间。含有工作线程标记的区间要用两端的累计时间相减。若工作线程未能启动，默认着色器会自行完成初始化。

这个样本只说明各阶段的时间和重叠情况。实际启动过程中还有音频、磁盘、驱动缓存等变量。
