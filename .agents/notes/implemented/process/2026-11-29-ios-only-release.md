# Agent Note: 0.3 系列仅 iOS 的本机发布

Status: implemented

## Problem

用户在要求 IPA 后明确要求在 GitHub 发布 0.3，同时保留这台 Mac 不构建或验收 Android、不默认转远程构建的边界。现有 tag 工作流会同时构建 Android、普通和 cloud iOS，并等待两平台后发布；直接推 tag 会越过本次授权范围。工作区还保留已验证的官方云地址改动，若包来自工作区而 tag 只指向旧源码，就无法由公开源码复现。

## Decision

初始版本为 `0.3.0+3`，tag 为 `v0.3.0`；图标及主导航修正使用 `0.3.1+4`、`v0.3.1`，保留已公开0.3.0附件与标签。两版均只发布普通 ARM64 iOS 未签名 IPA、对应源码、构建报告和 SHA-256 清单。使用现有审定依赖、`build_ios.py --compile-only` 与 `package_release.py ios`；不升级依赖，不改普通包身份，不启用 APNs 扩展。

版本提交纳入工作区已有的六处官方云地址、说明和对应测试改动，内容先审阅、验证再提交。新 origin 不接收旧 origin 的登录凭据，不代用户退出或重配。构建前后核对源码、锁文件与生成绑定，包、源码附件和报告绑定同一提交。

本轮通过 GitHub CLI 上传已验证的本机产物：先创建草稿、上传，再下载全部附件核对摘要与 tag，最后公开 Release。提交和注释 tag 均带 `[skip ci]`，检查没有触发远程构建；不调度双平台工作流，也不重用旧 Android 附件冒充 0.3.0。公开发布是本轮用户新授权，不改变其他任务默认不发布的边界。

## 当场审计

- [双平台公开发布](../process/2026-11-04-github-mobile-release.md)：部分重叠；保留其签名、Payload、回执及双平台工作流决定，本篇仅取代这次0.3系列iOS交付的双平台齐备要求，双方互链。
- [本机不构建 Android](../process/2026-11-20-no-android-builds-on-this-mac.md)：继续适用，不借发布请求推定 Android 或远程构建授权。
- [云状态和依赖快照](../bug-fix/2026-11-04-cloud-state-boundaries-and-legacy-removal.md)：沿用构建与升级分离，无替代。
- [官方 origin 与服务器选择](../bug-fix/2026-11-04-server-selection-only-when-signed-out.md)：沿用已有工作区决定，本次只纳入公开源码。
- [手机共用交互](../feature/2026-11-25-bridge-mobile-interaction-parity.md)：沿用 v2.2.2 对照及验证；IPA 发布不扩大为真机验收。

未发现同题过时提案或可完全吸收的笔记，不归档现有决定。

## Alternatives considered

- 使用既有 tag 工作流可自动汇总全部平台，但会启动本次未获授权的 Android 和远程构建，因此本轮使用现成打包器生成 iOS 附件并手动发布。
- 只发布旧提交的源码可继续把云改动留在工作区，但与用户即将下载的实际二进制不一致，因此先纳入经过验证的已有改动。
- 直接公开附件操作更少，但上传缺失、错误 tag 或传输损坏在公开后才发现，因此先草稿上传并回读核验。

## Testing

0.3.0的共用交互基线为 Flutter793项通过／6条件跳过、Rust119项通过／1忽略、实际FFI12项及1项生产HTTP契约、iOS模拟器16项和系统字号2项通过。发布准备另核对既有官方云预设的测试、Note门禁和版本一致性。0.3.1针对图标、主题身份与原生主导航重跑受影响的Flutter和模拟器验证，结果见[稳定主导航](../bug-fix/2026-11-29-stable-primary-navigation.md)，不把0.3.0结果冒充补丁全量。

IPA构建检查、源码快照、归档文件字节与权限、设备架构、CRC和AppleDouble拒绝由现有脚本执行。最终产物、来源提交、工具链和SHA-256记录在公开Release的`ios-build.json`、`ios-verification.json`和`SHA256SUMS.txt`，GitHub下载附件必须再次核对。这些检查不写成Apple签名或真机安装通过。

## Consequences

用户可下载与公开源码对应的0.3系列普通iOS包，保留已有云地址更新且不启动未获授权的平台构建。代价是本轮不提供Android附件，发布核验需在本机与GitHub草稿间完成，不能声称双平台自动发布工作流通过。未签名IPA仍需外部签名后安装，当前没有真机安装或APNs验收；未来双平台版本继续使用原有门禁。
