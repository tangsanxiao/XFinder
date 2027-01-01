# XFinder Media CLI

面向 macOS 本地自动化。仅下载有权保存的内容。需要带 CLI 的构建，v0.8.4 及之前的正式包不支持。不要向旧版二进制传递链接。

## 安装

正式版 v0.8.5 起，先把 XFinder.app 放在「应用程序」，然后执行一次：

```sh
mkdir -p "$HOME/.local/bin"
ln -s "/Applications/XFinder.app/Contents/Resources/xfinder" "$HOME/.local/bin/xfinder"
xfinder media doctor
```

链接指向应用内的启动器，随 Sparkle 升级，不依赖源码。已有同名命令时先用 `ls -l "$HOME/.local/bin/xfinder"` 核对，不覆盖未知文件。

开发版本可在仓库根目录执行：

```sh
./scripts/build-app.sh --development
mkdir -p "$HOME/.local/bin"
ln -s "$PWD/scripts/xfinder" "$HOME/.local/bin/xfinder"
xfinder media doctor
```

本机已配置时不用重复创建链接。`~/.local/bin` 不在 PATH 时用完整路径。仓库的开发启动器使用 `dist/development/XFinder.app`；也可以直接执行包内的 `Contents/MacOS/XFinder media ...`。不要在独立下载运行时替换工具。独立命令不启动窗口、工作区、语音或更新器。开发包不会自动升级。

## 独立任务（默认建议）

```sh
xfinder media probe "$URL"
xfinder media download "$URL" --dest "$HOME/Downloads" --job demo --jsonl
xfinder media download --input urls.txt --dest "$HOME/Downloads" --quality 1080p --job batch --jsonl
xfinder media download "$URL" --type audio --dest "$HOME/Downloads" --job audio
```

- `probe` 联网识别单条 URL，不保存媒体。返回可用的 ID、标题、高度、时长；直链可能只返回 ID 和标题。
- 多个 URL 按参数顺序传入，或使用 UTF-8 文件，每行一个。支持 `--input -` 从标准输入读取到 EOF。最多 100 条、64 KiB；只接受 HTTP(S)，不接受内嵌用户名和密码。相同 YouTube 视频的时间戳链接只下载一次完整视频；其他站点保留分集参数。
- 目录必须已存在且可写。视频默认 best，可指定 480p、720p、1080p、1440p、2160p 上限。音频与画质互斥。使用内置工具时独立任务在保存前检查媒体流和可用的时长信息，不能代替完整解码或源文件校验。
- 每个 `--job` 是一个独立、持久的队列和历史空间（1–48 个小写字母、数字、下划线或连字符）。省略时为 default。目录为 `~/Library/Application Support/XFinderCLI/<job>/MediaDownloads`。同一 job 只有一个执行进程。新批次不会替换未完成任务；先继续、重试或另起 job。同一任务空间才会复用历史；不要让不同 job 和 GUI 同时下载同一目标。
- 下载是前台命令。在另一个终端进行控制；`--standalone` 等于选择 default 任务。Ctrl+C 或 cancel 保留断点；进程退出后的 resume/retry 再次以前台方式执行。实际续传取决于服务端和媒体格式。跳过不等于失败，retry 不重试已跳过或已完成项。

```sh
xfinder media status --job batch
xfinder media pause --job batch
xfinder media resume --job batch
xfinder media skip --job batch
xfinder media cancel --job batch
xfinder media retry --failed --job batch
```

## 交给 XFinder 界面

先在旧版完成文件操作、保存文档，正常退出旧版，执行 `xfinder open`，等待主窗口出现。**不要同时运行两个版本抢占队列**。新版使用真实 XFinder 用户目录。没有启动对应版本时返回 `appNotRunning`，不会回退到另一个队列。

```sh
xfinder media enqueue --input urls.txt --dest "$HOME/Downloads" --quality 1080p
xfinder media status --json
xfinder media pause
xfinder media resume
xfinder media skip
xfinder media cancel
xfinder media retry --failed
```

- 不指定 job 的 enqueue/status/控制命令访问当前 GUI 进程；download 始终独立。enqueue 持久化后返回，不等待下载结束。界面可反向操作。重复提交相同媒体会合并，返回 added 和 duplicates。任务行 id 在恢复后保留。
- 同一批共用目录、类型、清晰度和分片设置。设置不匹配、超过上限或界面有未提交输入时拒绝追加。需要切换时先处理旧队列，在界面选择“新下载”。正在运行时追加到末尾；暂停或未完成的队列不会因追加自动恢复。空队列或已全部完成的队列可直接开始新任务。
- pause 只在实际传输期间可用，skip 用于多项队列，cancel 停止整批。切换、保存和处理中可能暂时返回 busy；检查状态确认操作结果。终止和跳过是异步请求，以随后的状态为准。
- 本地 Unix 套接字按用户、主目录、程序路径和 job 隔离，双方核对 UID 与进程可执行文件路径。无 TCP 监听；同用户有权调用该程序的进程可以发起操作。只有应用写 GUI 队列，不要从脚本编辑 queue.json、锁或暂存文件。
- 当前队列含恢复所需的 URL，JSON 状态包含成品路径；不要把原始输入和输出上传到公开日志。建议敏感链接用标准输入传入。不会自动读取浏览器凭据。

## Codex 接入

传递独立参数，不拼接 shell。默认 stdout 是 JSON，`--jsonl` 为前台运行额外输出开始状态和限频的进度行。按 version=1、event=status/progress/finished/doctor/probe/error 解析。current、number 从 1 开始，progress.fraction 对应当前媒体流，不是整批百分比。items 包含状态、错误分类、文件路径和 reused。GUI 返回 0 只表示命令被接受，完成情况以 status 为准。超时后先检查队列，再决定是否重试。

退出码：0 成功，2 参数或输入错误，3 工具缺失，4 存储或持久化错误，5 探测或下载失败，6 通信或队列冲突，7 部分完成，130 已取消。
