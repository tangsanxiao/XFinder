# XFinder

A high-performance, minimal macOS multi-pane file manager — built to make working alongside coding agents (like Claude Code) and managing what they produce smooth and fast.

**[English](#english) · [中文](#中文)**

---

## English

XFinder keeps several folders visible in one window so you can view, compare, move, rename, and organize files across directories at once — without juggling Finder windows. On top of solid file management, it adds an agent-aware layer: see what an agent just changed, review the diff, and hand context to the local Claude CLI — all without leaving the app.

Designed and implemented with help from an LLM. It doesn't try to replace Finder; it's a focused workspace for multi-directory, agent-driven workflows.

### Basic file management

- Group multiple folders into one **workspace**; show them as independent panes in one window.
- Per-pane navigation: back / forward / parent folder / breadcrumb path.
- List, icon, and column views — chosen **per pane**.
- Workspace layouts: Single, Two/Three Columns, Three Rows, Grid, and Main + Stack; the layout auto-fits as panes are added or closed.
- **Keyboard navigation** in the focused pane: ↑/↓ move (Shift extends), →/← expand/collapse folders, Return renames, Cmd+↓ open, Cmd+↑ parent, Cmd+Delete trash. Selection follows you across folder jumps.
- **Cmd+F** filter the current folder; **Cmd+Option+F** recursively search the focused folder; **Cmd+Shift+G** go to a path; double-click empty space to go up.
- **Category quick-filter**: narrow a pane to documents / code / data / images / archives / logs / build-and-dependency noise (rule-based, no LLM).
- Multi-selection with Shift / Cmd / Cmd+A; context-menu copy/move to another pane, duplicate, compress to zip (collision-safe), move to Trash — all act on the whole selection.
- Drag files onto a folder row to move them (multi-file aware); inline rename; create folders and Markdown files; undo/redo common file operations.
- Double-click a Markdown file to open the built-in lightweight reader/editor. Preview, source, and split modes support headings, links, task lists, tables, code blocks, and local images; saves detect external changes before overwriting.
- Finder-style essentials: Space Quick Look, Cmd+I Get Info, app menu commands for common File/Edit actions, and a cancellable file-task overlay for long compression jobs.
- Read Aloud for selected Markdown, text/code/data files, HTML/RTF, and searchable PDFs. Optional Doubao Speech provides a more natural voice; configuration/network failures automatically fall back to the local macOS voice.
- Real Finder system icons; Name / Modified / Size / Kind sorting; resizable columns; relative modified dates; zebra striping.
- Live auto-refresh via FSEvents; reveal in Finder; open Terminal at a folder.
- Starred folders and system bookmarks (Desktop, Downloads, Documents, …) in the sidebar.
- Pane locations, sort order, view mode, and settings persist across launches; bilingual UI (English / 中文, follows the system by default).

### Media download

For local automation and the shared GUI queue, see [Media CLI](docs/media-cli.md) (requires a build with CLI support, not v0.8.4).

**Download Log** shows up to 200 recent attempts across queues, including stage, timestamp, HTTP status when available and available space at the start. The info icon on a task with failures filters the log to that task. Diagnostic entries contain no raw tool output, paths or URLs. The active queue itself still stores URLs for recovery. After the downloader's own retries, XFinder retries transient network failures after 3 and 10 seconds in the same working folder. It does not automatically retry login, rate limiting, processing or storage failures. A low-space warning appears below 8 GiB or if the estimated remaining stream exceeds available space minus a 256 MiB reserve. Below 256 MiB, new transfers stop until space is freed or the folder is changed.

The last queue is stored locally in Application Support/XFinder/MediaDownloads (including its URLs). Open Media Download to restore it; nothing restarts automatically. Stop Queue retains partial files for supported servers; Pause after this item waits for a safe task boundary. Resume is best effort if a server rejects byte ranges or changes streams. Existing downloads are reused by media identity, type and resolution while the recorded file, size and modification date still match. New Download replaces the active queue, not the completion history.

Use the download button next to Layout, or choose **+ > Download Media Here** in a pane. Paste an HTTP(S) URL, confirm the folder, and click Download. The site is detected automatically. Choose audio only or video (best available by default, with optional height limits of 480p, 720p, 1080p, 1440p or 2160p). The window can be closed and reopened during the transfer. One item is downloaded at a time; existing files are preserved. Only download media you have permission to save.

For a batch, paste up to 100 URLs (64 KB total), one per line. XFinder merges duplicate URLs and downloads the full YouTube video once even if the timestamps differ. Tasks run in first-seen order with the same settings. A failed download does not block the next one. Retry individual items or all unfinished tasks; a retained file only needs to be saved again.

Pause and resume an active transfer in the same session. A paused job still blocks app updates. Skip stops only the current download and advances to the next item; skipped items require individual retry. Queue progress counts saved, failed and skipped tasks, not bytes. The separate byte counter is for the current stream and may restart when audio follows video. Supported fragmented DASH/HLS downloads use four parallel fragments by default (choose 1, 4 or 8). Direct streams may not benefit. Apple Music and some album links show an advisory without a network preflight.

The Apple Silicon app bundles yt-dlp, Node.js, FFmpeg and ffprobe. No separate installation is needed. Source-only SwiftPM runs can use [local tools](https://github.com/yt-dlp/yt-dlp/wiki/Installation). XFinder does not import browser cookies, plugins or yt-dlp configuration files. Sites may limit access or require login.

The first app build fetches pinned tool archives and compiles standalone [FFmpeg](https://ffmpeg.org/) under LGPL v2.1 or later. The corresponding FFmpeg source and build script are included in `Contents/Resources/MediaTools`. See [third-party notices](THIRD_PARTY_NOTICES.md).

### AI agent workflow

- **Agent Center**: one sidebar entry with Inbox and Sessions views. Inbox is a cached project-level review workbench for Claude / Codex activity, git changes, risks, decisions / todos, and commit drafts; Sessions is the transcript catalog. They share a persistent metadata-only catalog and link directly between a project and its sessions.
- **Network Status**: endpoint reachability, latency and stability checks, egress information, and on-demand bandwidth testing. Leaving the page stops monitoring and traffic sampling.
- **Git awareness**: changed files show a status badge (modified / untracked / added / …) inline; folders mark when their contents changed.
- **Project status card** (per repo): current branch, uncommitted-change count, and recent commits.
- **Recent changes**: the files git reports as changed, newest-first by modification time — the fast answer to "what did the agent just touch?" Click one to jump to it.
- **Diff viewer**: open any changed file's `git diff` in-app with add/delete coloring (no editor or terminal needed).
- **Sessions**: read bounded local Claude / Codex transcripts with Codex's canonical display titles, selectable text, and rendered Markdown. Consecutive fragments are grouped into IM-style turns (user right, assistant left). Group by project, search titles/projects/transcript text, and copy a conversation as Markdown. Reopening the view reuses the shared metadata catalog instead of rereading unchanged transcript heads.
- **Claude bridge** (opt-in, no API keys — it reuses your installed `claude` CLI):
  - *Explain with Claude* from the diff viewer — sends that file's diff as context so the explanation is about the actual edit (what changed, intent, risks).
  - *Analyze* / *Ask Claude…* / *Ask About Selection* against a folder.
  - *Open in Claude Code* — launch the interactive CLI in Terminal at the pane's directory.

### Settings

Open from the gear at the bottom of the sidebar:

- **Language** — System / 中文 / English.
- **Read Aloud** — optional Doubao Speech API key, resource, and voice; off by default with system-voice fallback.
- **Debug mode** — shows Restart App in the layout menu.
- **Feature Overview** — a concise overview of file management, Agent Center, Markdown/read-aloud, and network diagnostics, with the GitHub repository link.

### Build & run

```bash
swift run XFinder              # run from source
./scripts/build-app.sh         # build dist/XFinder.app
open dist/XFinder.app
swift test                     # run the test suite
```

### Distribution

See the [release runbook](docs/releasing.md) for signing, notarization and repeatable releases, and [automatic updates](docs/automatic-updates.md) for the Sparkle integration and its release acceptance requirements. Existing v0.7.1 users must manually install the first updater-enabled release once.

`scripts/release.sh` builds, signs, notarizes, staples, and creates the final ZIP, SHA-256 and signed-archive appcast in `release/`. Download `XFinder-*-macOS-*.zip` from Releases, unzip, and move `XFinder.app` to `/Applications`.

Local builds without signing configuration are **ad-hoc signed**. The GitHub release workflow publishes only a verified signed draft; it does not have access to your local signing keychain.

For a local notarized release, configure Developer ID and the XFinder-notary profile, run `bash scripts/setup-updates.sh`, and commit reviewed sources, the public key and dependency lockfile. Then run:

```bash
XFINDER_VERSION="<next-version>" \
XFINDER_BUILD_NUMBER="<increasing-positive-integer>" \
XFINDER_SIGNING_IDENTITY="Developer ID Application: Your Name (TEAM_ID)" \
XFINDER_NOTARY_PROFILE=XFinder-notary ./scripts/release.sh
```

Replace `<next-version>` before running this artifact-build command; it does not commit, push, or publish a Release. The script enables Hardened Runtime with Apple Events permission, signs with a secure timestamp, submits to Apple, staples and verifies the ticket, and only then creates the final ZIP and checksum. Submission results are in `dist/notarization-result.json`; use its submission ID with `xcrun notarytool log` for failures. Keep signing private keys and notarization credentials in the local Keychain, never Git; the current GitHub workflow only verifies artifacts. Keep the bundle identifier stable across updates.

The wait is limited to five minutes; Apple continues processing after a timeout. Keep `dist/XFinder.app` unchanged and rerun the same release command with `XFINDER_NOTARY_RESUME_ID=<submission-id>` to finish without rebuilding or uploading again. The submission ID is printed and stored in `dist/notarization-submission.json`.

After [real upgrade acceptance](docs/upgrade-acceptance.md), use `bash scripts/publish-release.sh <version> <notes-file>`. It verifies the acceptance receipt, pushes main, waits for CI, uploads ZIP/checksum/appcast to a draft, and then pushes the tag. The workflow verifies the exact signed, notarized archive and update signature before publishing. Missing or invalid assets fail closed. Do not modify bundled resources after signing.

### Limitations

- Packaged build targets Apple Silicon; Intel Macs are not supported by the distributed binary.
- Not full Finder parity (no tags, smart folders, server browsing, rich metadata editing).
- Automated tests cover pure / file-operation / git-parsing logic; GUI behavior is verified manually.

### License

MIT — see `LICENSE`. Bundled dependency licenses are listed in `THIRD_PARTY_NOTICES.md`.

---

## 中文

XFinder 把多个文件夹放进同一个窗口,让你在多个目录之间同时查看、对比、移动、重命名和整理文件,无需在 Finder 窗口间来回切换。在扎实的文件管理之上,它加了一层"Agent 感知"能力:看清 agent 刚改了什么、直接看 diff、把上下文交给本机 Claude CLI——全程不离开应用。

本工具在 LLM 辅助下设计与实现。它不追求替代 Finder,而是为"多目录 + agent 驱动"的工作流提供一个聚焦的工作区。

### 基础文件管理

- 把多个文件夹组织进一个**工作区**,以独立面板在同一窗口展示。
- 每个面板独立导航:后退 / 前进 / 上级目录 / 面包屑路径。
- 列表、图标、Column 三种视图,**按面板**各自选择。
- 工作区布局:单面板、双列 / 三列、三行、网格、主面板+堆叠;增删面板时布局自动适配。
- 聚焦面板的**键盘导航**:↑/↓ 移动(Shift 扩选)、→/← 展开折叠、Return 重命名、Cmd+↓ 打开、Cmd+↑ 上级、Cmd+Delete 删除;导航跨目录时选中态自动衔接。
- **Cmd+F** 过滤当前目录;**Cmd+Option+F** 递归搜索当前面板目录;**Cmd+Shift+G** 前往路径;双击空白返回上级。
- **类型快速过滤**:把面板收窄到文档 / 代码 / 数据 / 图片 / 压缩包 / 日志 / 构建依赖噪音(纯规则,不用 LLM)。
- Shift / Cmd / Cmd+A 多选;右键复制/移动到另一面板、复制副本、压缩为 zip(自动避免重名)、移到废纸篓——均对整组选中生效。
- 把文件拖到文件夹行即移动(支持多选);内联重命名;新建文件夹和 Markdown 文件;常见文件操作支持撤销/重做。
- 双击 Markdown 文件可进入内置轻量阅读器/编辑器;支持阅读、源码、分屏模式以及标题、链接、任务列表、表格、代码块和本地图片,保存前会检测外部修改,避免静默覆盖。
- Finder 基础体验:空格 Quick Look、Cmd+I 查看信息、菜单栏常用 File/Edit 命令,以及可取消的压缩任务浮层。
- 朗读所选 Markdown、文本/代码/数据文件、HTML/RTF 和可搜索 PDF;可选豆包语音获得更自然的效果,未配置、断网或请求失败时自动切回 macOS 系统语音。
- 真实 Finder 系统图标;名称 / 修改时间 / 大小 / 类型均可排序;列宽可调;相对修改时间;斑马纹。
- 基于 FSEvents 的实时自动刷新;在 Finder 中显示;在目录打开终端。
- 侧边栏收藏夹与系统书签(桌面、下载、文稿……)。
- 面板位置、排序、视图模式与设置跨启动持久化;中英双语界面(默认跟随系统)。

### 媒体下载

终端或 Codex 调用请看 [媒体下载 CLI](docs/media-cli.md)。需要包含 CLI 的新版构建，v0.8.4 不含此入口。

「下载诊断」保留最近 200 条尝试记录，包含时间、阶段、可识别的 HTTP 状态码和开始时的磁盘空间。点击有过失败记录的任务旁的信息图标可筛选该项。诊断记录不保存原始报错、路径或链接；当前队列仍需保存链接以便恢复。工具自身重试后若仍遇到临时网络错误，XFinder 会在 3 秒、10 秒后各重试一次，复用同一工作目录。登录限制、限流、媒体处理和存储错误不会自动重试。可用空间不足 8 GiB 或当前流预计剩余量超过可用空间减去 256 MiB 时显示预警；低于 256 MiB 时停止启动新任务，请释放空间或更换目录。

最后一批任务（含链接）保存在本机 Application Support/XFinder/MediaDownloads 中。重新打开媒体下载窗口会恢复队列，不会自动联网。停止队列会保留未完成文件；也可以选择完成当前项后暂停。服务器不支持断点或更换媒体流时，续传不能保证。历史按媒体标识、类型和画质匹配，原文件存在且大小和修改时间一致才会复用。「新下载」会替换当前队列，保留完成记录。

点击布局按钮旁的下载图标，或在面板「＋」菜单选择「下载媒体到此处」。粘贴 HTTP(S) 链接，确认保存目录后点击下载。自动识别站点，默认下载最佳可用画质的视频，也可选择仅音频，或将视频高度限制在 480p、720p、1080p、1440p、2160p 以内。关闭窗口不影响正在进行的下载，可重新打开查看或取消。一次下载一项，同名文件自动编号。请只下载有权保存的媒体。

批量下载时，每行粘贴一个链接，最多 100 条、合计 64 KB。相同链接自动合并；同一 YouTube 视频即使起播时间不同，也只下载一次完整视频。任务按首次出现的顺序执行，共用下载设置。单项失败不影响后续任务，可以单独重试，也可以重试全部未完成项。已下载但保存失败的文件仅重试保存。

传输期间可以暂停，在本次运行中继续。暂停时仍会阻止应用升级。跳过只停止当前下载，随后执行下一项；跳过的项目只能单独重试。队列进度按已处理项（成功、失败、跳过）计算，字节数只对应当前流，视频切换到音频时可能重新计数。支持分片的 DASH/HLS 流默认并行下载 4 个分片，可选 1、4 或 8 路；普通直连不一定受益。对 Apple Music 和部分专辑页会在本地提示可能不支持，不提前联网探测。

Apple Silicon 应用内置 yt-dlp、Node.js、FFmpeg 和 ffprobe，无需单独安装。直接用 SwiftPM 运行源码时仍可使用本机工具。不会导入浏览器 Cookie、插件或 yt-dlp 配置文件，部分站点可能限制访问或要求登录。首次打包会下载并校验固定版本依赖，随包附带 FFmpeg 源码和构建脚本。

### AI Agent 工作流

- **Agent Center**: 一个侧边栏入口,通过 Inbox / 会话两个视图分别承载项目审查和 transcript 阅读。两者共享持久化的纯元数据目录,并支持从项目直接进入会话、从会话返回项目。
- **Git 感知**:变更文件行内显示状态徽标(修改 / 未跟踪 / 新增 / …);文件夹在内容有变化时标记。
- **项目状态卡片**(每个仓库):当前分支、未提交变更数、最近提交。
- **最近变更**:git 报告的变更文件,按修改时间最新在前——快速回答"agent 刚动了什么?",点击即跳转。
- **Diff 速览**:在应用内打开任意变更文件的 `git diff`,加/删行着色(无需编辑器或终端)。
- **会话**: 有界读取本机 Claude / Codex transcript,Codex 会话名称与其本地 canonical display title 保持一致;连续片段聚合为 IM 式对话轮次(用户居右、Assistant 居左),并支持按项目归组、文本选择、Markdown 渲染/复制和标题/项目/正文搜索;再次打开时不会重读未变化的会话文件头部。
- **Claude 桥接**(默认关闭,不存任何 API key——复用你已安装的 `claude` CLI):
  - diff 里的 *用 Claude 解释* —— 把该文件 diff 作为上下文,解释这次改动(改了什么、意图、风险)。
  - 针对目录的 *分析* / *向 Claude 提问* / *针对选中提问*。
  - *在 Claude Code 中打开* —— 在终端于该目录启动交互式 CLI。

### 设置

从侧边栏底部的齿轮进入:

- **语言** —— 跟随系统 / 中文 / English。
- **文件朗读** —— 可选配置豆包语音 API Key、资源和音色;默认关闭并始终保留系统语音兜底。
- **Debug 模式** —— 在布局菜单中显示重启应用入口。
- **功能简介** —— 文件管理、Agent 中心、Markdown/朗读及网络测试简介,附 GitHub 仓库链接。

### 构建与运行

```bash
swift run XFinder              # 从源码运行
./scripts/build-app.sh         # 构建 dist/XFinder.app
open dist/XFinder.app
swift test                     # 运行测试
```

### 分发

完整步骤见[本机签名、公证与发布手册](docs/releasing.md)、[自动升级说明](docs/automatic-updates.md)和[真实升级验收](docs/upgrade-acceptance.md)。每次正式发布均须通过完整升级验收；v0.7.1 用户需要手动安装首个内置更新器的版本一次。

`scripts/release.sh` 签名、公证、装订后生成 ZIP、SHA-256 和 appcast 到 `release/`。验收后通过 `scripts/publish-release.sh` 推送和发布，远端重新验证同一份归档。从 Releases 下载 ZIP，解压后把 XFinder.app 移到 /Applications。

正式发布使用 Developer ID、Apple 公证和 Sparkle 更新签名；需要显式递增的 build number、公钥及真实升级验收记录。未配置签名身份的本地构建仍为 ad-hoc 测试版，自动更新关闭。

### 局限

- 打包版本面向 Apple Silicon,不支持 Intel Mac。
- 不追求完整 Finder 对齐(无标签、智能文件夹、服务器浏览、丰富元数据编辑)。
- 自动化测试覆盖纯逻辑 / 文件操作 / git 解析;GUI 行为人工验证。

### 许可

MIT — 见 `LICENSE`;随应用分发的依赖许可见 `THIRD_PARTY_NOTICES.md`。

### 许可证

MIT —— 详见 `LICENSE`。
