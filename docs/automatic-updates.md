# XFinder 自动升级

本说明涵盖 Sparkle 更新行为和发布门禁。当前可下载版本以 GitHub Releases 为准；候选包必须完成[真实升级验收](upgrade-acceptance.md)后才能公开。[开发验证记录](update-validation-2026-10-23.md)只描述对应日期已实际执行的检查，不替代最终 ZIP 的验收记录。

## 使用方式

采用 SwiftPM 精确锁定的 Sparkle 2.10.0，不自行实现覆盖 App 的安装器。

- XFinder 菜单和设置提供“检查更新”。
- Sparkle 标准授权流程询问是否自动检查；同意后按每日周期调度，不强制每次启动检查。
- 自动下载默认关闭，可在设置开启；偏好由 Sparkle 保存，不在启动时重置。
- 未保存 Markdown、保存冲突、保存中或进行中的文件任务会暂缓退出/安装。保存成功且状态重新检查安全后才能继续；失败或取消保留原窗口。
- 安装被暂缓后，可在菜单或设置选择“安装更新并重启”。
- 开发/ad-hoc 包不启用更新器；系统分析数据上传默认关闭，不读取项目内容用于更新。

**v0.7.1 没有更新器，必须手动安装首个带 Sparkle 的正式版本一次。以后才能在 App 内完成更新。**

## 实现边界

| 位置 | 职责 |
| --- | --- |
| AppUpdateController | 应用级唯一更新器、KVO 状态、手动检查、延后安装回调 |
| AppLifecycleSafety | 在退出边界读取文档实时状态和文件操作计数，不逐字订阅或轮询 |
| XFinderApplicationDelegate | 普通退出与更新退出共用保护；异步保存后再次检查 |
| MarkdownWindowCloseGuard | 单独关闭文档也保护编辑，保留原窗口代理行为 |
| MarkdownDocumentController | 保存失败/冲突/保存期间的新编辑不得误报完成；保存期间禁止换文档 |
| WorkspaceStore | 同步操作计数，以及异步创建和压缩的完整执行生命周期 |
| build-app.sh | 框架/helper 嵌入、rpath、公钥/feed、由内到外签名 |
| release.sh | 公证并装订后才制作 ZIP，再签归档、生成 appcast |
| verify-release.sh | 验证真实解压产物及归档签名，不读取 Sparkle 私钥 |
| publish-release.sh | 干净提交、验收记录、CI、草稿附件、标签、Release 门禁 |

没有新增目录扫描、递归、文件监听或主线程文件 IO。下载、校验、解压交给 Sparkle。安全检查仅在退出/安装时遍历已打开文档和活跃任务；保存沿用后台文件服务。框架加载、网络调度与下载仍有资源成本，必须按[验收手册](upgrade-acceptance.md)实测，不宣称零开销。

## 更新源

正式 feed：

~~~text
https://github.com/tangsanxiao/XFinder/releases/latest/download/appcast.xml
~~~

使用 GitHub 官方 latest/download 附件入口，无需 Pages 或客户端 GitHub token。每个正式 Release 同时包含完整 ZIP、SHA-256 和 appcast.xml。归档链接固定到该版本，不用 latest ZIP 链接。Release 公布后附件一起对外可用；短时缓存只应延后发现，不应导致安装未经签名的归档。

Release workflow 串行验证后才设为 latest；版本和 build number 均须递增。恢复旧功能应发布更高 build 的修复版本，不静默降级、不替换公开归档。当前只支持 macOS 13+ / arm64，appcast 使用对应要求；首次不做差分或灰度。

## 一次性密钥配置

在本机正常终端：

~~~bash
cd /Users/kevin/Documents/Project/XFinder
bash scripts/setup-updates.sh
~~~

解析固定版本依赖，在钥匙串的 Sparkle 账户 XFinder 创建/复用 EdDSA 密钥，将**公钥**写入 Config/sparkle-public-key.txt。审查并提交公钥和 SwiftPM 生成的 Package.resolved。私钥留在钥匙串，不进入仓库、日志、聊天或 Release；脚本拒绝覆盖不同的已有公钥。

三类凭据不可混淆：Developer ID 私钥签 App；XFinder-notary 向 Apple 公证；Sparkle EdDSA 私钥签最终 ZIP。SHA-256 不替代签名。私钥备份/迁移使用固定版本官方工具，在安全位置加密保管；不可重新生成并覆盖已分发 App 的公钥。轮换需要单独验证旧版到新版信任链。

本实现强制归档 EdDSA 签名及 HTTPS；暂未启用可选 feed 签名，不能声称 XML 本身具备密码学认证。发布前验证 XML 版本、URL、长度、公钥、硬件/系统要求与归档签名。未来增加 feed 签名必须考虑旧客户端兼容性。

## 每次发版

完整步骤见[签名发布手册](releasing.md)：

1. 审查并提交最终源码、公钥、依赖锁文件和文档；选择未使用的版本号与递增的 XFINDER_BUILD_NUMBER。
2. 正常终端配置 Developer ID / 公证 profile，运行 release.sh。签名嵌套代码，再签主 App；Accepted 后装订、验证、压缩、签更新归档。
3. 用 verify-release.sh 验证最终 ZIP；按[升级验收](upgrade-acceptance.md)完成 A -> 候选 B，保存对应提交和 ZIP 哈希的记录。
4. publish-release.sh VERSION NOTES_FILE 推送并等待本次提交 CI，先上传草稿三份附件，再推标签。
5. Release workflow 重新验证上传包、更新签名与版本顺序后公开；失败不降级、不重建、不放行。
6. 公开后重下载验证，核对 latest feed 指向同一版本。首版说明提醒 v0.7.1 用户手动安装一次。

客户端自动升级不等于维护者自动发版。维护者仍需签名、公证和验收。

## 官方参考

- [Sparkle 程序化集成](https://sparkle-project.org/documentation/programmatic-setup/)
- [设置与调度](https://sparkle-project.org/documentation/customization/)
- [更新归档与发布](https://sparkle-project.org/documentation/publishing/)
- [嵌套代码签名](https://sparkle-project.org/documentation/sandboxing/)
- [GitHub latest 附件链接](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases)
