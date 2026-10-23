# 自动升级验收

这是执行步骤，不是已完成记录。**禁止预填通过结果或用单测代替真实安装。** 使用隔离的 macOS 测试账户/测试机和临时文件，不修改用户工作文档。

## 准备候选包

开始本节前必须满足以下条件（不是当前状态声明）：Sparkle 依赖已解析，完整构建、swift-testing、格式检查通过；最终源码已提交，候选 B 已签名公证装订，release/ 内有 ZIP、SHA-256 和 appcast。正常终端可使用 XFINDER_SIGNING_IDENTITY 和 XFINDER_NOTARY_PROFILE。

以下以未使用的 0.8.0 为例，build 必须大于 1 且高于历次正式版。首个更新器版本可考虑 build 1000，执行前核对尚未使用。

```bash
export VERSION=0.8.0
export COMMIT="$(git rev-parse HEAD)"
bash scripts/verify-release.sh "$VERSION" "$COMMIT"
bash scripts/prepare-upgrade-test.sh "$VERSION"
```

脚本不修改 B：从最终 ZIP 复制基线 A，将 A 的展示版本改为 0.0.0、build 改为 B-1、feed 改为独立 QA 地址，然后重新签名公证装订。A/B 的 Bundle ID、Team ID、公钥相同。它验证实际替换与重启，不替代未来不同功能版本的数据兼容测试。

输出在 dist/qa-upgrade-版本-提交前12位/：baseline ZIP、测试 appcast、公证记录和解压包。feed 指向**原始候选 B ZIP**，使用正式公钥，不能重打一个相似的 B 代替。

QA 公证超时应保留目录及 submission.json，查询 notarytool info/log；Accepted 前不上传 baseline。可将失败目录移至项目外归档后重新运行准备脚本；不要覆盖原证据或把超时当成功。候选 B 不需因此重建。

## HTTPS 测试源

先推最终源码，等待该提交 CI 成功。QA 标签不以 v 开头，不触发正式发布；以下只创建明确标记的预发布，不改变 latest：

```bash
git push origin main
gh run list --repo tangsanxiao/XFinder --workflow CI --commit "$COMMIT" --event push
# 用返回的实际 run ID 执行 gh run watch <ID> --exit-status。
export QA_TAG="qa-upgrade-$VERSION-${COMMIT:0:12}"
export QA_DIR="$PWD/dist/$QA_TAG"
export ZIP="XFinder-$VERSION-macOS-arm64.zip"
gh release create "$QA_TAG" "release/$ZIP" "release/$ZIP.sha256" \
  "$QA_DIR/appcast.xml" "$QA_DIR/XFinder-QA-baseline.zip" \
  --repo tangsanxiao/XFinder --target "$COMMIT" --prerelease --latest=false \
  --title "QA only: XFinder $VERSION upgrade acceptance" \
  --notes "Testing only. Baseline 0.0.0 upgrades to the exact signed candidate. Not a stable release."
```

同名 QA 标签已存在时先核对目标提交和附件哈希，不重建或强推。正式附件不可使用 --clobber。

测试账户通过浏览器下载 baseline，放入该账户 ~/Applications/XFinder.app 或测试机 /Applications，再启动。不要同时运行开发包或其他副本。检查更新应发现 B；安装重启后验证版本、build、签名、状态，以及不存在源码目录/.build 依赖。

## 必测项目

| 记录键 | 操作及通过条件 |
| --- | --- |
| upgradeAndRelaunch | A 通过 HTTPS 下载精确 B、安装重启；版本/build/签名正确，继续浏览文件 |
| unsavedMarkdown | 自动保存前安装/退出；取消保留文字，保存并继续后磁盘内容完整；保存失败不退出 |
| externalConflict | 临时 MD 有编辑时外部改写同一文件，再安装/退出；不覆盖外部内容、不丢缓冲区 |
| inFlightFileOperation | 长压缩和异步创建期间安装/退出；完成前不得退出；取消任务须等进程真实结束 |
| cancelledInstall | 取消下载/安装/保存提示后 A 仍可用，稍后能重新升级 |
| offline | 断网手动检查有反馈，后台不反复弹窗/忙循环；恢复后可重试 |
| downloadRecovery | 下载中断后重试成功；重复检查不产生并行安装或多次重启 |
| tamperedArchive | 独立 QA 附件的 ZIP 被改动、保留原签名时 Sparkle 拒绝且不替换 A；恢复 QA 原件及哈希后再测成功路径。绝不修改正式 release/ 原件 |
| installAuthorization | 测试机只读/需授权的安装位置、拒绝授权时旧 App 仍可启动且反馈明确，不绕过权限 |
| platformFiltering | Intel 或不满足最低系统的环境不得收到此更新；静态 XML 检查不是实际框架筛选测试 |
| finderAutomation | 升级后正式 App 实际执行 Import Finder Windows，授权及结果正常 |
| stateRestored | 多工作区/面板/三视图的持久化行为不回退；顶部 +、右键新建、复制/移动/重命名、空 MD、朗读、PDF 导出回归正常 |
| cleanMachine | 无源码/构建缓存的 Mac 浏览器下载后能启动，Gatekeeper、票据、嵌套签名正常，没有绝对 .build 动态库依赖 |
| performanceRegression | 同机同大目录 fixture，比较 v0.7.1 与 B 的三次冷启动、60 秒空闲 CPU/内存、目录滚动和多面板刷新，保留原始采样 |

性能默认门槛：冷启动中位数增加不超过 max(100ms, 10%)、空闲 CPU 增加不超过 1 个百分点，无新增持续扫描/重复下载/无界内存增长，滚动刷新无明显卡顿。内存增量单独报告，包含框架加载与下载峰值。超出门槛先调查，不靠改结果或放宽门槛凑通过。

B 未公开时正式 feed 仍可能指向没有 appcast 的 v0.7.1，所以 B 的正式源检查需要公开后再验证。QA A 成功仅证明独立测试源到 B 的安装路径。

## 记录证据

在 release/upgrade-acceptance.json 保存记录，每项实际完成才改为 true。它被 gitignore，发布脚本核对源码提交、最终 ZIP 哈希和所有键。另将去除个人信息的摘要写入发布说明。

```json
{
  "sourceCommit": "实际完整提交SHA",
  "candidateSHA256": "实际最终ZIP的SHA256",
  "testedAt": "实际测试时间",
  "environment": "实际硬件与macOS版本",
  "evidence": "日志、录屏、性能采样位置",
  "checks": {
    "upgradeAndRelaunch": false,
    "unsavedMarkdown": false,
    "externalConflict": false,
    "inFlightFileOperation": false,
    "cancelledInstall": false,
    "offline": false,
    "downloadRecovery": false,
    "tamperedArchive": false,
    "installAuthorization": false,
    "platformFiltering": false,
    "finderAutomation": false,
    "stateRestored": false,
    "cleanMachine": false,
    "performanceRegression": false
  }
}
```

任何源码修复都需新提交、重建、签名公证，并重新验收对应候选包；旧记录不能套给新哈希。JSON 是证据索引，不是自动证明 GUI 通过的机制。

## 发布后

按[发布手册](releasing.md)使用 publish-release.sh。公开后重下载三份附件并运行 verify-release.sh，再以无登录凭据的稳定 feed 核对同一版本。QA 预发布保持测试标记，不设为 latest。
