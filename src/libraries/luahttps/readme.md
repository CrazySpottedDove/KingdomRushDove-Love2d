# Dove 版 lua-https

引擎直接维护本目录的源码。来源为 [love2d/lua-https](https://github.com/love2d/lua-https)，本次合入 Dove 的 `feat/keepalive` 分支本地提交 `9c48386` 及当时工作区中的超时、取消和进度回调修改。完整源码以引擎仓库的版本为准。原始许可见 [license.txt](license.txt)。

三端由引擎根目录的 CMakeLists.txt 编译，Android 的 Gradle 同时引用 `src/android/java`。更新时同步 C++、JNI 和 Java 的签名。LÖVE 预注册 `https`，游戏与工作线程均可直接 `require("https")`。

`https.request(url, options)` 返回状态码、响应体和响应头。除请求方法、数据和请求头外，Dove 的选项还包括以下字段。

- `progress(transferred, total)` 在发送请求体时报告上传进度，否则报告下载进度。Range 请求的总量可以是完整资源大小。总量未知时为零。
- `timeout_ms` 按正整数毫秒指定超时。省略时使用后端默认设置。
- `cancelled()` 返回真时请求停止。回调在请求线程执行，不能挂起。

curl、WinINet 和 Android 后端在传输过程中检查取消。阻塞的系统调用可能延迟返回。其他后端仅在请求开始前检查。传输失败时请检查状态码和诊断信息。

在仓库根目录运行 `python testing/dove/https/run.py <love 可执行文件路径>`。测试仅连接本机临时 HTTP 服务。
