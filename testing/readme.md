# 引擎测试

## Dove 自检

在引擎仓库根目录运行。以下命令使用 Linux 开发版，玩家版把路径换为 `dist/release/linux/bin/love`。Windows 使用对应目录里的 `love.exe`。

```sh
dist/linux/bin/love testing/dove --renderers vulkan
dist/linux/bin/love testing/dove/multisprite --renderers vulkan
python3 testing/dove/https/run.py dist/linux/bin/love
```

- [基础自检](dove/main.lua)验证协程、LuaJIT 扩展和绘制接口。
- [多纹理自检](dove/multisprite/main.lua)验证像素、绘制次数、指令校验和资源释放。可将后端换为 `opengl`。
- [HTTP 自检](dove/https/run.py)使用本机临时服务。
- [性能测试](dove/profile/README.md)包含战斗场景、启动、渲染和内存的测试方法及历史数据。

[构建工作流](../.github/workflows/dove.yml)列出各平台自动执行的检查。

## 上游模块测试

测试入口为 [main.lua](main.lua)。模块名用空格分隔。Dove 的构建会裁剪部分模块，测试时应选择当前构建启用的模块。

```sh
dist/linux/bin/love testing --modules filesystem audio
dist/linux/bin/love testing --method filesystem read
```

测试方法位于 [tests](tests)。测试框架见 [TestMethod](classes/TestMethod.lua)，支持在协程中等待帧或时间，使用 `test:skipTest(reason)` 跳过依赖特定硬件的检查。

图形测试使用 [output/expected](output/expected) 作为像素基准。运行生成的报告、实测图和差异图保存在 `output/` 下。排查差异时记录系统、渲染后端和驱动。自动化环境的 `--isRunner` 会影响部分项目的容差和跳过条件。
