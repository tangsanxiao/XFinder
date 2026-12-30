# XFinder 本机签名、公证与发布手册

证书和公证基线：2026-10-22 的 v0.7.1。2026-10-23 增补 Sparkle 发布链路；Debug/Release 构建、开发包和 220 项完整测试通过，正式候选包签名公证和真实升级验收待完成，见[验证记录](update-validation-2026-10-23.md)。后续版本按新版本号执行，不覆盖公开版本。

## 固定配置与边界

| 项目 | 当前约定 |
| --- | --- |
| 仓库 / 分支 | `tangsanxiao/XFinder` / `main` |
| Bundle ID | `local.xfinder.app`，更新时保持不变 |
| 签名类型 / Team ID | Developer ID Application / `RZF2KD932G` |
| 公证钥匙串配置名称 | `XFinder-notary` |
| 分发目标 | macOS 13+、Apple Silicon；当前 Release workflow 只验证 arm64 包 |
| 正式包 | `release/XFinder-<version>-macOS-arm64.zip`、同名 `.sha256`、`appcast.xml` |
| 构建脚本 | `scripts/build-app.sh`：只构建 App；未配置签名时默认 ad-hoc |
| 公证脚本 | `scripts/release.sh`：构建、签名、公证、装订、压缩、更新签名与 appcast；不提交或发布 GitHub |
| 远端发布 | `.github/workflows/release.yml`：下载并验证草稿包，通过后公开，不重建 |

必须按顺序：最终提交 -> 本机签名公证 -> 验证最终 ZIP -> 推送 main 并通过 CI -> 上传 Release 草稿 -> 推标签 -> 远端验证并发布。

在自己的正常 macOS 终端操作。Codex 的受限会话可能看不到钥匙串、无法写 `.git`，或得到与正常终端不同的签名检查结果。不要通过关闭 Gatekeeper、强制信任或跳过检查来解决权限问题。

`dist/publish-0.7.1.sh` 是本次发布的临时辅助文件，被 gitignore 排除，包含固定版本、基线提交及源文件校验值。**它不是可复用的发布入口，不要用于后续版本，也不要把删除这些保护当作升级步骤。**

## 一次性配置

### 在本机申请证书

已有该团队的有效签名身份可以复用，不必每次发布重新申请。若不从其他 Mac 迁移：

1. 登录 [Apple Developer](https://developer.apple.com/account/)，确认有效会员及团队 `RZF2KD932G`。手动创建 Developer ID 证书需要 Account Holder 权限；达到证书上限时不要随意撤销旧证书。
2. 本机打开「钥匙串访问」，解锁「登录」钥匙串。菜单选择「证书助理 -> 从证书颁发机构请求证书」。填写邮箱、便于辨认的常用名称，CA 邮箱留空，选择「存储到磁盘」。保存 `.certSigningRequest` 到项目目录之外。
3. 这一步在本机生成私钥；不要删除该私钥，不要上传其他 Mac 的 CSR。Apple 不提供私钥下载。
4. 在 Certificates, Identifiers & Profiles 新增 **Developer ID Application**，选 **G2 Sub-CA**，上传本次 CSR，生成并下载 `.cer`。不要选 Apple Distribution、Mac App Distribution 或 Developer ID Installer。
5. 双击 `.cer` 导入「登录」钥匙串。在「我的证书」展开新证书，应看到对应私钥。若存在同名证书，用序列号/有效期对照 Apple 页面确认是哪一张。
6. 若显示不受信任，先检查原因。本次实际问题是缺少中间证书：从 [Apple PKI](https://www.apple.com/certificateauthority/) 的 Apple Intermediate Certificates 下载 **Developer ID - G2** 并导入后恢复。它不是 Apple Root CA - G2，也不是 WWDR - G2。保持系统默认信任，不设置“始终信任”。

验证：

```bash
security find-identity -v -p codesigning
```

必须至少有一个有效的 `Developer ID Application: ... (RZF2KD932G)`。`0 valid identities found` 不能靠填写环境变量解决；需检查私钥、信任链、有效期、钥匙串解锁和搜索列表。

将证书及对应私钥一起导出成带强密码的 `.p12` 做加密备份。`.cer` 不含私钥，不能替代备份。私钥、`.p12`、密码和 API token 不进仓库、不上传 Release、不发到聊天。保留旧机器需要的旧证书，不因本次配置撤销它们。

参考：[Apple CSR 步骤](https://developer.apple.com/help/account/certificates/create-a-certificate-signing-request/)、[Developer ID 证书](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)、[中间证书说明](https://developer.apple.com/support/developer-id-intermediate-certificate/)。

### 配置 Apple 公证

在 [Apple 账户管理](https://account.apple.com/) 为具备该团队公证权限的账户生成 App 专用密码。不要使用 Apple 登录密码，也不要把密码写进命令行或日志。替换邮箱后运行，在安全交互提示中输入 App 专用密码：

```bash
xcrun notarytool store-credentials XFinder-notary \
  --apple-id "你的开发者账户邮箱" \
  --team-id RZF2KD932G
xcrun notarytool history --keychain-profile XFinder-notary
```

保存时默认验证凭据；history 能正常返回记录或空列表即通过。不要用 `--no-validate` 绕过认证问题。凭据保存在本机钥匙串，与签名私钥相互独立。更改或重置 Apple 账户主密码会撤销 App 专用密码，届时重新配置。[Apple App 专用密码说明](https://support.apple.com/en-us/102654)

### 配置 GitHub CLI

```bash
gh auth status
```

未登录时执行 `gh auth login`，选择 GitHub.com、HTTPS、浏览器登录，使用具有仓库写入权限的账户。Codex GitHub 插件授权不等于本机 `gh` 已登录。确认本机可运行 `swift --version`、`xcrun notarytool --version`；签名证书配置不要求安装完整 Xcode。

### 配置 Sparkle 更新密钥

在正常终端运行：

~~~bash
bash scripts/setup-updates.sh
~~~

下载固定版本依赖、在钥匙串创建/复用账户 XFinder 的 EdDSA 密钥，并只把公钥保存至 Config/sparkle-public-key.txt。审查并提交公钥与 Package.resolved；不导出私钥到仓库。已有公钥不一致时停止，不把重新生成密钥作为修复方式。参见[自动升级说明](automatic-updates.md)。

## 每次发布

### 媒体工具

带有媒体下载功能的版本只在 Apple Silicon 上打包。首次打包由 `scripts/bundle-media-tools.sh` 下载并校验固定版本的 yt-dlp 展开包、Node.js 和 FFmpeg 源码，缓存到 `.build/media-deps/`。FFmpeg/ffprobe 由 `scripts/build-media-ffmpeg.sh` 从源码编译。不要用本机其他软件的 FFmpeg 替换，尤其不要分发启用了 nonfree 的版本。工具、许可证和 FFmpeg 对应源码在 `Contents/Resources/MediaTools`。

开发包与正式包都使用校验过的 2026.12.12 展开包。签名构建必须逐层签名 Python 模块及框架、yt-dlp、ffmpeg、ffprobe 和 Node，只有 Node 使用 JIT entitlement。更新任何依赖时同时更新校验、许可证及版本检查，核对最低 macOS 版本与对应源码的分发要求。

在没有外部工具的环境从最终 ZIP 测试公开且允许下载的链接，至少各测一次 YouTube 和 B 站，核对选集、目录、取消与重试，并验证默认视频、限定清晰度、仅音频的输出流。用包内 ffprobe 检查流、时长，再用 ffmpeg 完整读取文件。发布检查会在 Gatekeeper 通过后运行 `scripts/verify-media-tools.sh`，不能以开发包的验证代替正式验收。

以下命令在同一个正常终端会话中分段执行。每段成功后再执行下一段，任何错误都停止发布。版本 `0.8.0` 只是下一版示例，先确认未被使用。

### 1. 同步与选择版本

```bash
cd /Users/kevin/Documents/Project/XFinder
git status --short --branch
git remote get-url origin
git branch --show-current
```

确认是目标仓库及 `main`。有本地改动时先审查并妥善保存，不覆盖、不重置。工作区适合更新后执行：

```bash
git pull --ff-only origin main
git fetch origin --tags
export VERSION=0.8.0
export XFINDER_BUILD_NUMBER=1000
export TAG="v$VERSION"
export REPO=tangsanxiao/XFinder
export XFINDER_NOTARY_PROFILE=XFinder-notary
security find-identity -v -p codesigning
export XFINDER_SIGNING_IDENTITY="替换为选定证书的完整指纹"
gh release list --repo "$REPO" --limit 30
git tag --list "$TAG"
```

正式构建必须显式设置递增的 XFINDER_BUILD_NUMBER，示例 1000 需先核对高于所有既有正式包；不要依赖 Git 提交数量推导。明确选择该团队的 Developer ID Application 指纹，避免同名证书歧义。检查 `gh release view "$TAG" --repo "$REPO"`：若已有公开 Release，换新版本号；若是草稿，按恢复章节核对。网络/认证错误不能当成“版本不存在”。标签已存在时不要删除或强推，先查它对应的提交和 workflow。

### 2. 验证并提交最终源码

更新 `CHANGELOG.md`，代码改动按 AGENTS.md 自测。修改 Swift 后先格式化，再检查：

```bash
swift format format -i --recursive Sources Tests
swift format lint --strict --recursive Sources Tests
git diff --check
swift build
```

使用完整 Xcode 时运行 `swift test`。只有 Command Line Tools、需要指定 swift-testing 路径时使用本项目已验证的命令：

```bash
swift test --disable-xctest --enable-swift-testing \
  -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/usr/lib
```

审查 `git diff`、`git status`，用 `git add -- <逐个确认过的文件路径>` 暂存发布相关文件，不使用未审查的全量暂存。然后：

```bash
git diff --cached --check
git diff --cached --stat
git commit -m "Release XFinder $VERSION"
git status --porcelain
export COMMIT="$(git rev-parse HEAD)"
```

工作区必须干净，包括非忽略的未跟踪源文件。若相关改动已经提交，不创建空提交；确认最终提交后设置 COMMIT。测试不通过不得发布；远端测试不能替代本机失败原因的调查。

开发验证时可使用 `XFINDER_VERSION=0.8.0-dev bash scripts/build-app.sh --development`，输出到 `dist/development/XFinder.app`，不覆盖 `dist/XFinder.app`。该模式拒绝正式签名身份，且禁用更新器。若当前终端已设置 `XFINDER_SIGNING_IDENTITY`，使用 `env -u XFINDER_SIGNING_IDENTITY XFINDER_VERSION=0.8.0-dev bash scripts/build-app.sh --development`。

受管执行环境若报告嵌套 SwiftPM sandbox 初始化失败，可显式设置 `XFINDER_SWIFTPM_DISABLE_SANDBOX=1`，仅关闭 SwiftPM 的内层构建沙箱；不会解除宿主权限限制。正常终端保持默认。此设置不能解决钥匙串、系统服务或 `.git` 权限问题，也不能用于跳过发布验收。

### 3. 构建、签名、公证

运行前把仍需保留的旧 `release/` 产物归档到安全位置，脚本会重建该目录并替换 `dist/XFinder.app`。确认 `XFINDER_NOTARY_RESUME_ID` 没有遗留旧值：

```bash
unset XFINDER_NOTARY_RESUME_ID
xcrun notarytool history --keychain-profile "$XFINDER_NOTARY_PROFILE"
XFINDER_VERSION="$VERSION" ./scripts/release.sh
echo "EXIT=$?"
```

仅 EXIT=0 且看到最终产物路径才可继续。直接运行脚本，不要接 `| tail`、`| head` 或会掩盖退出码的管道。确认由本次构建触发后再授权 `codesign` 访问私钥。

脚本顺序是 Developer ID + Hardened Runtime + 时间戳 + Apple Events entitlement -> Apple 公证 Accepted -> staple -> validate -> Gatekeeper -> **重新压缩最终 App** -> SHA-256 -> Sparkle EdDSA 归档签名 -> appcast 自校验。`dist/notarization-upload.zip` 是送审文件，不是对外分发包。五分钟超时按恢复章节处理，不要重建或重复送审。

签名后不要修改 App 内的 Info.plist、CHANGELOG、资源或二进制；也不要运行无正式签名配置的 build-app.sh 覆盖它。源码有修复则重新测试、提交、签名和公证，不复用旧包。

### 4. 本机验收最终 ZIP

```bash
export ZIP="XFinder-$VERSION-macOS-arm64.zip"
ls -la dist/XFinder.app/Contents/MacOS/XFinder
/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' dist/XFinder.app/Contents/Info.plist
(cd release && shasum -a 256 -c "$ZIP.sha256")
export VERIFY_DIR="$(mktemp -d /private/tmp/xfinder-release-check.XXXXXX)"
ditto -x -k "release/$ZIP" "$VERIFY_DIR"
codesign --verify --deep --strict --verbose=2 "$VERIFY_DIR/XFinder.app"
codesign -dv --verbose=4 "$VERIFY_DIR/XFinder.app"
codesign -d --xml --entitlements - "$VERIFY_DIR/XFinder.app"
xcrun stapler validate "$VERIFY_DIR/XFinder.app"
spctl --assess --type execute --verbose=4 "$VERIFY_DIR/XFinder.app"
```

核对版本、arm64、二进制更新时间、Team ID、runtime、时间戳、`com.apple.security.automation.apple-events=true`。要求校验和 OK、签名 valid on disk / satisfies its Designated Requirement、装订验证成功、Gatekeeper accepted / Notarized Developer ID。签名有效不等于 GUI 功能已验证。

保存现有文档并正常退出旧 App，用解压出来的正式 App 启动测试；不要强杀正在编辑的窗口。实际验收：启动、Finder 窗口导入及自动化授权、列表/图标/分栏三种视图、多面板的顶部 + 和右键新建目标目录、空 Markdown 打开编辑保存、目录刷新后展开与选中状态。记录结果，未测的项目如实标注。测试数据用临时目录，不修改用户工作文件。

### 5. 完成真实升级验收

~~~bash
bash scripts/verify-release.sh "$VERSION" "$COMMIT"
~~~

按[升级验收手册](upgrade-acceptance.md)准备签名公证的 A、隔离 HTTPS feed，验证 A -> 精确候选 B。使用临时文件和隔离账户，完成未保存 Markdown、外部冲突、文件任务、取消、断网、损坏归档、授权、系统/架构、Finder、工作区与性能检查。

真实结果保存为 release/upgrade-acceptance.json，含 COMMIT、最终 ZIP 哈希与逐项结果。没有实际测试不得填 true。未测项或失败项禁止发布；源码修复后需重新提交、签名公证并验收新的产物。不可复用旧哈希记录。

### 6. 推送、CI、草稿和标签

准备发布说明，例如 dist/release-notes-$VERSION.md；首个更新器版本需说明 v0.7.1 用户手动安装一次。执行统一入口：

~~~bash
bash scripts/publish-release.sh "$VERSION" "dist/release-notes-$VERSION.md"
~~~

脚本要求 main、正确 origin、干净工作区、版本/标签未使用；验证包、递增 build、真实验收记录，再检查格式、构建与测试。推 main 后等待**该提交**的 CI 成功，上传 ZIP、校验文件和 appcast 至草稿，之后创建/推送标签，等待 Release workflow 验证同一产物后公开。

不使用旧的 dist/publish-0.7.1.sh；不要手工跳过验收门禁创建正式标签。推送因远端前进失败时不强推；整合后新提交需重新验证和签名。草稿或标签已存在时按恢复章节处理，统一入口不会悄悄覆盖附件。

### 7. 验证公开结果

```bash
gh release view "$TAG" --repo "$REPO" --json url,isDraft,isPrerelease,targetCommitish,assets
git status --short --branch
export DOWNLOAD_DIR="$(mktemp -d /private/tmp/xfinder-download-check.XXXXXX)"
gh release download "$TAG" --repo "$REPO" --dir "$DOWNLOAD_DIR" \
  --pattern "$ZIP" --pattern "$ZIP.sha256" --pattern appcast.xml
(cd "$DOWNLOAD_DIR" && shasum -a 256 -c "$ZIP.sha256")
shasum -a 256 "release/$ZIP" "$DOWNLOAD_DIR/$ZIP"
bash scripts/verify-release.sh "$VERSION" "$COMMIT" "$DOWNLOAD_DIR"
ditto -x -k "$DOWNLOAD_DIR/$ZIP" "$DOWNLOAD_DIR/unpacked"
codesign --verify --deep --strict --verbose=2 "$DOWNLOAD_DIR/unpacked/XFinder.app"
xcrun stapler validate "$DOWNLOAD_DIR/unpacked/XFinder.app"
spctl --assess --type execute --verbose=4 "$DOWNLOAD_DIR/unpacked/XFinder.app"
```

必须是正式公开版本（isDraft=false、isPrerelease=false），main/标签/发布目标指向同一提交，两条 workflow 成功，两份 ZIP 哈希一致，下载解压包再次通过验证。另做从浏览器下载、移入 Applications、首次启动的真实用户路径检查，终端下载不能代替浏览器隔离属性下的启动验收。

另用无登录凭据的请求获取 https://github.com/tangsanxiao/XFinder/releases/latest/download/appcast.xml ，确认与该 Release 的 appcast 一致，并从已安装的新版本手动检查更新，验证正式源可用。若 GitHub 缓存延迟，等待后复核，不能直接声称成功。

记录版本、提交、CI/Release 链接、公证 ID 与 Accepted 状态、ZIP SHA-256、二进制 mtime、实际 GUI 验收范围。不要仅凭“脚本返回提示符”或“已重启”宣告成功。

## 失败与恢复

| 现象 | 操作 |
| --- | --- |
| 0 valid identities | 在正常终端检查证书、私钥、G2 信任链和钥匙串；环境变量不能创造签名身份 |
| 同名或多个有效身份 | 显式指定正确证书指纹，不删除其他仍在使用的证书 |
| 证书不受信任 | 检查有效期、系统时间和匹配的 Apple 中间证书；不改为始终信任 |
| 公证认证失败 | 检查团队、App 专用密码、会员/协议及钥匙串 profile；不跳过认证 |
| 文件哈希不符 / Unexpected HEAD | 不再复用固定版本临时脚本，审查新改动并按本文重新准备最终提交 |
| 正常终端通过，受限工具却报签名无效 | 比较同一 ZIP 的哈希、正常终端验证和 GitHub 下载验证；记录环境差异，不忽略真实环境中的失败 |
| main 已推送但 CI 失败 | 保留本机产物，诊断 CI；代码需改则新提交、新签名公证，不能把旧包冒充新提交 |
| 草稿上传失败，尚未推标签 | 核对草稿目标与 COMMIT，重传缺失的附件；只可在核实后的草稿中使用 `gh release upload ... --clobber` |
| 标签已存在，Release 失败 | 不删除/强推标签；读取该 run 日志，修复非源码原因后可 `gh run rerun <RUN_ID> --failed --repo "$REPO"`；源码改变则使用新版本 |
| 已公开版本有问题 | 不替换公开附件，发更高版本修复；保证既有校验和和下载内容不变 |

### 公证超时续跑

超时不等于拒绝。保留同一提交、签名 App、submission/result JSON；不要运行会重建 App 的命令。读取原请求：

```bash
export SUBMISSION_ID="$(plutil -extract id raw dist/notarization-submission.json)"
xcrun notarytool info "$SUBMISSION_ID" --keychain-profile "$XFINDER_NOTARY_PROFILE"
```

若仍为 In Progress，等待后续跑；若 Accepted，可立即续跑。确保 VERSION、签名指纹、profile 和原提交不变，执行：

```bash
XFINDER_VERSION="$VERSION" XFINDER_NOTARY_RESUME_ID="$SUBMISSION_ID" ./scripts/release.sh
echo "EXIT=$?"
```

续跑会跳过构建和再次上传，继续等待、装订、验证及生成最终 ZIP，成功后从本机验收步骤继续。若状态 Invalid，先执行 `xcrun notarytool log "$SUBMISSION_ID" --keychain-profile "$XFINDER_NOTARY_PROFILE"` 查原因；修复后按新提交重新送审，不能复用失败请求。

若原 App 已被替换/修改，就不能续跑旧公证任务。重新构建并创建新请求，即使原任务后来 Accepted 也不能套用到不同二进制。

## v0.7.1 验证记录

- 提交：[`361154eccf4e9f5e6282dc7bdbc708217cfa1055`](https://github.com/tangsanxiao/XFinder/commit/361154eccf4e9f5e6282dc7bdbc708217cfa1055)，标签 `v0.7.1`。
- [CI](https://github.com/tangsanxiao/XFinder/actions/runs/39794360485)：lint、构建、208 项测试、打包通过。
- [Release workflow](https://github.com/tangsanxiao/XFinder/actions/runs/39795390333)：下载 ZIP、校验和、版本、签名、Team ID、装订票据、Gatekeeper 全通过。
- 公证 ID：`88f1ec96-892f-49ef-ab92-af0a972b9e93`，本机结果 `Accepted`。
- ZIP SHA-256：`ab0cc1fffa660deceed02f7d2f9a3e247d27e0c73d66bff36c6afb006a78423a`，本地与 GitHub 附件一致。
- 用户正常终端确认 `valid on disk`、`satisfies its Designated Requirement`、`accepted`；此前受限会话的失败未在正常终端复现。
- [公开版本](https://github.com/tangsanxiao/XFinder/releases/tag/v0.7.1)发布于北京时间 2026-10-22 22:24:38。此记录不声称已完成下载后全部 GUI 路径验收。

Sparkle 新增脚本与实现见[自动升级说明](automatic-updates.md)，真实 A -> B 验收见[升级验收手册](upgrade-acceptance.md)。v0.7.1 的历史验证记录不证明新更新器已通过验收。
