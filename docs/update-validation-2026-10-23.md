# Sparkle 接入验证记录：2026-10-23

候选包准备前结论：**完全访问生效后，220 项完整测试全部通过；开发包 GUI 退出保护预验收通过，正式 ZIP 的升级和性能验收仍待执行。** 本文保留各阶段的对照结果，不替代最终提交和正式 ZIP 的升级验收记录。

## GUI 预验收

### 第二轮候选与退出确认修复

8137e3d188a5443839068207ecbdfc6abdc84817 的 0.8.0 / build 1001 已通过 CI 39925613989、签名、公证（39afd906-693f-4331-bfc3-6c6620db4854）及真实 HTTPS 下载、替换、自动重启。最终 ZIP SHA-256 为 8cacc78b1172d0557269688ff2cbaf8bdb0c56d9e1a6cebedf7414468b1d4ec7；安装后逐文件哈希与候选一致，签名、装订和 Gatekeeper 复验通过。未保存 Markdown、只读保存失败、错误弹窗后的恢复安装、篡改归档拒绝、最低系统 99.0.0 拒绝均完成实测。

在该精确安装包补测外部冲突：退出时 Save All and Continue 出现冲突提示，取消后编辑缓冲区 59 字符仍在，磁盘外部内容未覆盖，原进程未退出。朗读按钮启动后再次点击恢复停止状态；导出 PDF 得到可解析的一页文件，包含预期测试文本。列表/图标/分栏与双面板新建已做部分回归，但完整状态恢复和性能门禁仍未通过。

压缩期间立即退出的后续测试发现同步 `NSAlert.runModal` 留在 MainActor 调用栈，真实 zip 进程结束后界面仍显示任务进行中，工具无法访问退出确认框。采样保存在忽略目录 dist/update-validation/compression-quit-build1001.sample.txt。确认仅有临时 fixture、无未保存文档、zip 已结束后终止了该测试进程。修复为异步窗口 sheet：已有模态窗口时保留阻挡状态供重试，等待期间不占用 MainActor，确认后仍复查实时状态。新增取消/重试、等待期间任务完成及重复请求、确认期间新增任务三项测试。build 1001 不满足完整发布验收，不发布正式标签；修复后的候选必须重新签名、公证和验证，不能沿用旧哈希结果。

用户明确决定本次不恢复 Import Finder Windows 菜单入口，finderAutomation 记录为未验证，不改成通过，也不因此绕过发布门禁。当前仅有这台 Mac 和当前账户，Intel/旧系统、独立干净机器、授权拒绝、断网及完整性能验收仍需如实保留未完成状态。完整局部记录见 dist/update-validation/acceptance-build1001.md 及 QA 预发布说明；私人配置备份不可上传。

异步确认修复后完整 226 项测试和严格格式检查通过；开发包二进制时间为 2026-10-23 17:08:51 +0800、12,175,616 字节。用 2 GB 随机临时文件实测：压缩中退出显示 Quit or Update Paused sheet，取消退出后任务继续；点击任务取消后 zip 真实进程消失，界面给出终止反馈，关闭反馈后可正常退出。窗口选择包含失去 key/main 焦点时的可见主窗口兜底。以上是开发包回归证据，仍须对新签名候选复验。

02b4d4543f6a8cfcaba8ad6d8c1025fa1eeb399d / build 1002 完成 CI 39929968747、公证 Accepted（5dcad310-21c0-408d-b39c-352c998a394f）和签名校验，ZIP SHA-256 为 82045bafe6a3ad2f95d8a49bfbc41073715f6534ddc9976c0c9909eaa7494d6d。QA 基线的保存失败保护已实测。安装复验发现设置弹窗仍开着时异步保存确认无法显示，因此调整为先关闭设置并等待消失，再执行保存确认；确认完成后再次等待并复查实时安全状态。旧候选不公开为稳定版，新修复继续使用递增 build 和独立验收记录。

### 首轮签名候选与真实升级发现

候选提交 71ba138f47a65b15aeeaf8053589585150d24385 已推送，CI 39924075189 全部通过。0.8.0 / build 1000 已签名、公证 Accepted（532305bd-f149-4560-be84-1e1db56b1191）、装订并通过 Gatekeeper；原 ZIP SHA-256 为 bdfdfdd697548fc78b6999fcd948c0fd782780fd014064190526c2b586d5629d。QA 基线的公证 ID 为 52dfeaf4-f887-4bfc-b421-e592e9650d81。QA 预发布 qa-upgrade-0.8.0-71ba138f47a6 不设为 latest；正式最新版本仍是 v0.7.1。

当前账户的独立安装目录 ~/Applications/XFinder-Acceptance 用于预验收，不能冒充独立账户或干净机器。实际 HTTPS 检查发现 0.8.0、关闭后可重新检查、下载及 EdDSA 校验成功，退出时替换后的包通过签名验证。512 MB 临时文件压缩期间退出被拦截。未保存 MD 和只读目录下的保存失败可暂缓安装，恢复权限后测试编辑完整写入磁盘。

真实安装同时发现缺陷：从设置弹窗恢复安装时，AppKit 日志显示 App termination blocked by modal sheet；原候选需要手动关闭弹窗并退出才完成重启，因此不能发布。修复为在显式安装流程内关闭设置并最多等待约两秒，重新检查实时数据安全与错误状态后才消费安装回调；若仍有弹窗则保留重试。等待只在安装时运行，不增加常驻轮询。新增三项回归测试后完整 223 项通过（tests-modal-fix.log），需对修复后的新提交重新签名、公证和真实升级。

首轮空闲采样：同一两千文件目录，60 个间隔样本，v0.7.1 平均 CPU 0.037%、末尾内存 110 MB，候选平均 CPU 0.05%、末尾内存 80 MB。旧版采样时另一个旧实例仍驻留，后已正常退出；窗口尺寸和进程环境未完全归一，因此仅作诊断，不作为性能门禁通过依据。未完成三次冷启动、多面板刷新、下载峰值以及完整性能比较。原始日志位于 dist/update-validation/perf-v0.7.1-idle.txt 和 perf-v0.8.0-idle.txt。

用户确认目前只有当前账户和这一台 Mac；隔离账户、Intel/旧系统与干净机器测试尚不可执行，不得填为通过。原候选与日志保留在忽略目录 dist/update-validation/candidate-71ba138 和对应 QA 目录中，未修改公开正式包。

重启 Codex 后 Finder 与 XFinder 的 Computer Use 授权已生效。现有三个用户 Markdown 窗口均显示 Saved 后才正常退出旧 App，未修改用户文档。配置备份存于忽略目录 dist/update-validation/private-state-backup，含个人配置，不得上传。

开发包使用临时目录 /private/tmp/xfinder-acceptance-20261023 和独立新增的 Workspace 10 完成预验收：空 MD 正常打开；编辑后立即退出出现保护提示，取消后文字保留；临时目录只读时保存失败，Save All and Continue 不会退出；恢复测试目录权限并从外部修改文件后保存出现冲突提示，磁盘外部内容保持不变；单独关闭未保存文档会显示 Save and Close/Cancel，保存成功才关闭。测试目录权限已恢复。这些是开发包预验收，不代表正式候选 B 的真实升级或性能验收已通过。

## 完全访问复核

- 2026-10-23 用户启用完全访问后，git fetch 成功，HEAD 与 origin/main 均为 361154e，双方无领先提交。最新公开版本仍为 v0.7.1。
- Developer ID Application 有效身份 1 个，Team ID RZF2KD932G；GitHub CLI 认证和 XFinder-notary 公证 history 查询成功。Sparkle 钥匙串账户 XFinder 的公钥与 Config/sparkle-public-key.txt 完全一致，未导出私钥。
- 独立 Foundation 探针恢复正常：大小为 5，类型为 Plain Text Document。
- 不关闭 SwiftPM 沙箱，以正常 swift test 运行全部 220 项，全部通过，测试执行时间 0.742 秒（不含编译）。日志：dist/update-validation/tests-full-access.log。该时间不是应用启动或 GUI 性能数据。
- Release 构建、隔离开发打包、严格格式检查、shell 语法检查和 git diff --check 全部通过。开发包二进制 mtime 更新为 2026-10-23 15:15:47 +0800，大小 12,150,336 字节；旧正式包未覆盖。
- 更新清单正常案例、9 个反例和 Sparkle 官方 sign_update 互操作验证再次通过。日志：dist/update-validation/manifest-full-access.log；构建日志分别为 build-release-full-access.log 和 package-full-access.log。
- Computer Use 曾返回 `Computer Use was not approved to use XFinder`；重启 Codex 后访问恢复。命令执行完全访问与电脑界面操作授权是两层权限，没有改用其他方式绕过拒绝。

下一道门禁为真实 GUI 升级、用户状态回归和性能对比。不能将本次自动化测试通过视为它们已经完成。

## 已完成

- 用户运行 setup-updates.sh 后，Sparkle 2.10.0 及 Package.resolved 已就位；配置公钥为有效的 32 字节 Base64 编码。早期受限会话无法读取钥匙串公钥；后续完全访问复核已确认匹配。
- 完整 Debug、Release 构建成功；严格 Swift 格式检查通过。
- 隔离开发包：dist/development/XFinder.app，版本 0.8.0-dev、build 73；二进制大小 12,150,336 字节，mtime 为 2026-10-23 14:37:28 +0800。这是 ad-hoc 开发包，不是可发布产物。
- 嵌套代码的 deep/strict 签名验证通过；Sparkle 框架已嵌入，链接中无绝对 .build 依赖。开发包更新器关闭。
- 退出保护等 12 项专项测试通过，涵盖实时状态、保存后再检查、失败保存、外部 Markdown 冲突不覆盖、真实压缩进程结束前禁止退出及创建失败后释放保护。补测空 Markdown 编辑保存、保存期间新注册的编辑文档，以及取消压缩后保持保护直到终止回调。
- 修复既有 singleFlightSharesOneOperation 测试的调度假设：不再依赖 async let 的启动顺序或固定 80ms 等待，改用显式启动信号和 actor 内排队释放，确保两个请求真实重叠。没有修改生产合并逻辑。单独连续执行 25 次全部通过，日志为 dist/update-validation/singleflight-repeated.log。
- 更新清单验证通过正常案例与 9 个反例；固定版本 Sparkle 官方 sign_update 用一次性测试密钥生成的签名可被验证器正确验证。测试未访问或导出正式私钥。
- 旧 dist/XFinder.app 和 v0.7.1 分发 ZIP 保留，未用开发包覆盖。

## 早期受限环境记录

首次完整串行测试执行 217 项，报告 24 个失败断言或错误。补测后曾复现上述并发测试的调度问题；修复后最终执行 **220 项，206 项通过、14 项失败，24 个失败断言或错误**，11.595 秒结束，退出码 1。原始日志位于忽略目录 dist/update-validation/tests-serial.log；修复前日志另存为 tests-before-synchronization-fix.log。专项测试日志为 tests-safety.log，不含发布凭据。

失败涉及 FSEvents 超时、文件类型元数据、目录读取及其排序/搜索测试、废纸篓操作。独立 Foundation 探针（不链接 XFinder 或 Sparkle）可读取文件大小，但读取 localizedTypeDescriptionKey 同样得到 kLSDataUnavailableErr (-10813)，源码和日志保存在 dist/update-validation/system-services-probe.swift 与 system-services-probe.log。这是系统服务访问异常的证据，不足以证明所有失败都与改动无关；必须在正常终端复核完整测试，不修改预期或跳过测试来放行。

早期受限会话另有以下限制：.git 只读；签名身份查询返回 0；Sparkle 钥匙串查询返回 -50；GitHub CLI 授权检查失败。这些结果不证明用户正常终端配置失效。后续完全访问复核已恢复；未重新生成密钥、调整信任或绕过权限。

未完成：正式候选包签名公证、真实 A -> B 安装重启、取消/断网/损坏包/授权回归、干净机器运行、Finder 自动化、三视图多面板 GUI 回归，以及冷启动/空闲 CPU/内存/滚动刷新性能采样。没有生成通过的 upgrade-acceptance.json。

## 下一步

完整测试和开发包 GUI 预验收已由代理完成。以下命令保留作复现参考，无需用户重复运行；下一步固定候选提交、签名公证，之后继续正式归档的真实升级验收。

```bash
cd /Users/kevin/Documents/Project/XFinder
swift test --disable-xctest --enable-swift-testing \
  -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/usr/lib \
  > dist/update-validation/tests-normal-terminal.log 2>&1
echo "TEST_EXIT=$?"
```

该命令不签名、不发布、不修改 Git。不要把日志管道接到 tail/head 后再读退出码。正常终端仍失败则先调查并修复；通过后再按[发布手册](releasing.md)审查提交、签名公证候选包，并按[真实升级验收](upgrade-acceptance.md)执行完整用户路径和性能对比。最终记录必须绑定最终提交和精确 ZIP 哈希，不能使用本开发包替代。
