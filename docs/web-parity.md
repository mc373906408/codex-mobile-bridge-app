# 固定版业务与验证矩阵

## 开发版新增行为

聊天附件菜单可以选择电脑文件或文件夹并加入草稿。项目内继续使用原项目引用。项目外要求宿主机列表和文件信息都声明 `hostReferences: true`，且文件信息明确返回 `projectPath: null`。只支持浏览的旧网关仍可添加项目内引用。此能力需要配套更新网关。

普通截断回复按需读取全文。自动读取仅限在线聊天，分页失败时保留预览和手动展开。布局偏好保存在本机。测试范围及与网关的差异详见[聊天布局与引用记录](../.agents/notes/implemented/feature/2026-12-13-chat-layout-and-references.md)。

展开“文件变更”后，点文件名按需读取该轮保存的补丁，点右侧图标打开当前工作区文件。阅读页右上角可切换本轮文件，点差异块标题可单独折叠和展开。支持的代码文件显示语法高亮。补丁未保存或网关不支持该请求时，客户端不会用当前工作区差异替代。离线保留摘要。

模型设置和新建聊天根据网关目录显示 Orchestrator 分组。模型设置刷新时保留手选项，选择已失效时需重新确认可用模型或思考强度。

## 历史验证矩阵

视觉、文案及语法对照固定为 `4fff15109d6a67d88e42c9577a76db5f843e0ea8`（`v2.2.2`）；当前 HTTP 契约独立固定为 fork 的 `a4c1b6ef8ed5305a34c62bc7f1b4bda9aa4e3e54`，包含直连与云共用事件订阅。选择理由和验证边界见[HTTP 事件基线](../.agents/notes/implemented/testing/2026-12-03-native-http-event-baseline.md)。桌面 fork 已本地合并 `b2dcb4e5`；发布、部署和推送不等同于本机验收。[视觉矩阵](ui-parity.md)记录同数据页面，[主 Note](../.agents/notes/implemented/feature/2026-11-25-bridge-mobile-interaction-parity.md)持有决定与取舍。

0.3.1在聊天列表显示原生主导航、具体会话隐藏，并修复相同外观通知引起的主题动画；用户明确要求的导航差异见[视觉矩阵](ui-parity.md)。下列0.3.0证据保持原版本来源，补丁验证另记于[稳定主导航 Note](../.agents/notes/implemented/bug-fix/2026-11-29-stable-primary-navigation.md)。

0.3.1补丁：Flutter全量797项通过／6条件跳过，六组各110态。默认及最大辅助字号的真实UIKit导航分别通过，浅深色连续刷新像素最大差0；本轮使用已连接的硬件键盘，屏幕键盘弹出仍列为独立未验证项。可复现证据见[navigation-v0.3.1.json](evidence/navigation-v0.3.1.json)。

## 业务契约

| 模块 | 已验证的边界 | 证据层级 |
| --- | --- | --- |
| 账号与连接 | 电脑/客户端/实例/编码账号隔离，过期控制令牌拒写；未知写入不自动重放 | Widget、Rust、真实 FFI |
| 发送/停止/队列 | 停止越过挂起发送；原始未确认正文保存在原操作记录；丢回执后只查询 queued/accepted 状态；队列编辑 editId 匹配，最多查询16个回执；排序、撤回携带显示版本 | 生产 Bridge 队列事务与真实 HTTP Handler |
| 原生同步 | recent/older/process/body/range + SSE 初始/变化/取消；迟到旧页、原生回合状态、历史与附件授权；仅404/405/501退回旧接口，缺少 index 的成功响应按协议错误处理 | 原生夹具、Rust/FFI、Widget读点回归 |
| 历史与离线 | 随读及显式归档、manifest/摘要、断点、空间、清理、设备授权与撤权；模型/额度/上下文持久检查记录绑定原账号，不能借当前在线账号读取 | Rust、真实 FFI、iOS授权边界 |
| 文件与预览 | host scope、排序回执、下载信息与预览限额、原图、分段/摘要、上传幂等与身份拒写；PDF preview 不等于 explicit download | 生产 Handler、真实文件、PDFium、iOS系统入口 |
| Git | 真临时仓库200+1分页、未跟踪目录、旧版本拒写、分支/提交/差异；原位确认保留版本与未确认输入 | 真实 Git HTTP契约、Widget、iOS |
| 终端 | 实际 POSIX PTY、UTF-8、输入编号去重、尺寸、补全、长轮询、明确关闭；关闭标签不提交关闭请求 | 生产 Handler、限定输入的临时PTY、iOS |
| 模型/权限/Skill/审批 | Fast与模型设置应用才写；无能力禁用；类型及指纹核验；MCP枚举/布尔/整数不丢类型；Skill选择与附件引用不发送 | Widget及同数据页面 |
| Antigravity | 实际适配器读取列表/快照/合成发送/原生撤回；文件回退须单独选择且有核验能力 | Rust到固定版 Handler；未操作真实客户端 |
| 图表/HTML | opaque sandbox、CSP、origin/source/nonce、状态及全屏；自动建议被拒，合法建议经第二次点击进入草稿 | 实际 WKWebView自动用例与普通运行模式点击证据 |

## 0.3.0 发布基线

| 检查 | 最近完成结果 | 对应本机日志与边界 |
| --- | --- | --- |
| Flutter分析 | 无问题 | `.tmp/parity-stable-analyze-final.log` |
| Flutter全量 | 793通过、6条件跳过 | `.tmp/parity-stable-flutter-final.log`；六组110态与全部Widget回归 |
| Rust | 119通过、1忽略 | `.tmp/parity-menu-rust.log`；正式版切换后没有Rust代码变化 |
| 真实FFI | 12项及1项生产HTTP契约通过 | `.tmp/parity-stable-ffi.log`；精确正式版HTTP Handler |
| iOS模拟器 | 16项通过 | `.tmp/parity-stable-ios-final.log`；只使用专用模拟器 |
| 系统字号 | 默认、最大辅助字号各1项通过 | `.tmp/parity-stable-typography-large.log`、`.tmp/parity-stable-typography-max.log`；正式CSS与Flutter共用作用域 |
| 固定版WebKit | 六组各110态，错误/缺失请求均为空 | `.tmp/parity-stable-reference-final-2.log`；正式样式nonce、可信触摸 |

[可机读证据](evidence/mobile-parity-v2.2.2.json)记录基准、夹具及完整报告摘要和校验值；本机原始日志不代替源码内可复现的夹具及脚本。桌面正式版合并为 `b2dcb4e5`，后端4817通过/51跳过，Node2063通过/1跳过，云面板188通过，桌面主题8通过。桌面Note格式和归档校验通过，树校验仅保留上游原样的“本机路径”示例链接错误，未改上游文档规避门禁。

FFI由 `scripts/web_parity_fixture.py` 启动固定版真实 HTTP Handler，编码客户端和身份使用合成替身，文件/Git/PTY在独立临时目录执行，不触碰真实会话。普通Flutter测试会条件跳过真实FFI，不能用其全绿替代单独的原生验证。

唯一专用模拟器是 iOS27.2 的 `Bridge Parity iPhone`。16项覆盖草稿与光标、消息管理关闭重开、热/冷读、模型/额度/上下文持久记录、设备授权、PDF/图片、传输浮窗、工作台、终端、子智能体、长过程阅读锚点及WebKit隔离。测试运行器会卸载专用模拟器内测试App；没有据此声称真实账号覆盖升级或真机验收。

系统字号实测：默认 Flutter 原生倍率为1，最大辅助字号为3.117647；固定版 WebKit 正文仍16px、根字号14px，共用 Flutter 正文与弹窗倍率均为1，外观正文24px仍按设置生效。测试后恢复系统 `large`，仅保留一台专用模拟器。

普通运行模式已实测图表 HTML 按钮产生可信用户建议，点「放入输入框」后才进入草稿并打开键盘，未发送；iOS系统颜色选择器选择绿色返回`#32c759`并可再次打开。关闭手势未验证的路径不记作通过。

## 复现

视觉参考 checkout 必须匹配 `toolchains.json` 的 `gateway_commit`，HTTP 参考匹配 `gateway_http_commit`；CI 使用对应 repository 和 commit，不接受当前分支 tip 替代。Flutter analyze/test/build/FFI串行，避免共享生成文件互相覆盖。Rust loopback验证保留两种代理绕过变量。

```sh
BRIDGE_DESKTOP_ROOT=../codex-mobile-bridge/.tmp/upstream-v2.2.2-20261129/reference node scripts/capture_mobile_reference.cjs
flutter analyze --no-pub
flutter test --no-pub --dart-define=PARITY_CAPTURE=true
PATH="$HOME/.cargo/bin:$PATH" NO_PROXY=localhost,127.0.0.1,::1 no_proxy=localhost,127.0.0.1,::1 cargo +stable test --manifest-path rust/Cargo.toml --locked
PATH="$PWD/.tmp/parity-tools:$HOME/.cargo/bin:$PATH" NO_PROXY=localhost,127.0.0.1,::1 no_proxy=localhost,127.0.0.1,::1 BRIDGE_DESKTOP_ROOT=../codex-mobile-bridge/.tmp/http-reference python3 -B -u scripts/test_native.py
```

HTTP 示例中的 `.tmp/http-reference` 需预先 checkout `gateway_http_commit`；它与视觉截图命令的 reference 是两个目录。

`.tmp/parity-tools/python`仅提供本机夹具所需的python3命令别名。诊断字体可用`--dart-define=PARITY_NATIVE_FONTS=.tmp/parity-fonts`，不提交字体二进制。iOS的完整JSON使用gzip Base64避免Xcode命令行长度限制：

```sh
python3 scripts/prepare_parity_defines.py --reference ../codex-mobile-bridge/.tmp/upstream-v2.2.2-20261129/reference
flutter test --no-pub integration_test/mobile_parity_test.dart -d A3BDB6A0-CEA2-4B78-A02A-268E87D7A2CD --dart-define-from-file=.tmp/parity-integration-defines.json
flutter test --no-pub integration_test/reference_typography_test.dart -d A3BDB6A0-CEA2-4B78-A02A-268E87D7A2CD --dart-define-from-file=.tmp/parity-integration-defines.json
```

0.3.0发布提交已纳入审阅和验证过的六处云服务工作区改动。0.3系列通过本机iOS构建、草稿附件回读后发布，提交和明确版本标签使用`[skip ci]`，不触发Android或远程构建；详见[仅iOS发布](../.agents/notes/implemented/process/2026-11-29-ios-only-release.md)。

这些结果分别证明固定夹具下的样式、请求与设备交互，不能互相替代。真实推送、真实账号升级、实际Antigravity文件回退及所有生产网络组合未由上述合成验收证明。本机不构建或验收Android，不转交远程构建。

## 历史基线索引

以下首轮矩阵对应桌面 `6057778a`，2026-11-20 工作台对照对应 `bda81a5c`。其中的电脑管理入口、终端确认流程、玻璃样式及文件范围均不是当前实现。

| 模块 | Web/HTTP 来源 | App 交付与验证 |
| --- | --- | --- |
| 客户端与独立实例 | clients、family + entry | 手机读取实例与会话来源，电脑管理客户端配置；实际四客户端组合待验 |
| 会话与项目 | sessions、projects、organization、delete | 列表、创建、管理与账号隔离状态已实现；真实客户端管理待验 |
| 输入与任务 | send、queue、catalog、settings、goal、compact | 结构化发送、引用、设置与控制已实现；实时任务组合待验 |
| 审批与问答 | respond、权限、async questions、skip | 可选决定完整回传、计划确认和跳过已实现；真实请求种类待验 |
| 完整消息与引用 | timeline/detail、message-action、审查和文件链接 | 分页详情、原生卡片、代码/公式、引用；打开定位到最新消息 |
| 文件工作台 | workspace、preview、download、upload | 文件与预览入口、分段续传、ZIP、平台保存已实现；设备恢复/预览待验 |
| Git | workspace/git-* | 原生面板与真实临时仓库 HTTP＋FFI 契约通过 |
| 终端及派生任务 | terminal、side-chat、subagents | 原生终端与任务入口已实现；真实 PTY、IME 与后台恢复待验 |
| 通知与本机设置 | notifications、设备偏好 | 手机设置系统提醒和显示偏好，任务页保留单会话通知控制 |

这些历史记录仅解释已取代的决定，不是当前待办或本版验收证据。工作台变更的旧理由保留在[工作台 Note](../.agents/notes/implemented/bug-fix/2026-11-20-chat-workspace-tabs.md)，当前行为以本页及[主 Note](../.agents/notes/implemented/feature/2026-11-25-bridge-mobile-interaction-parity.md)为准。
