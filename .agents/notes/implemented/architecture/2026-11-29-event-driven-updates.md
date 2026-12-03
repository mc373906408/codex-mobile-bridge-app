# Agent Note: 手机按需订阅变化并停止无效刷新

Status: implemented

## Problem

目录、活动、收件箱、推送维护及会话分别定时运行。隐藏页面仍读取数据，数据未变也触发界面通知。用户要求保留多电脑提醒，采用现有 WebSocket 的事件驱动方案，桌面限定云接入，1024 连接上限不调整。

## Decision

云目录使用每个前台安装一条 `bridge-directory-v1` WebSocket；云电脑的通知、活动及可见会话使用 `/api/cloud/events` 失效流，经既有 Noise 加密逻辑流复用 WebSocket/P2P 连接。事件只触发已认证的权威读取，不携带操作许可。页面可见性与 App 前后台共同控制订阅，返回时重新同步。目录订阅不占用账号凭据串行队列。

删除旧会话 watch 的 `/changes`、定时快照回退及相应兼容分支；删除目录成功后的持续定时刷新、云通知定时读取和云活动轮询入口。云推送控制器不再拥有独立通知读取分支或 `sharedFeed` 开关，只处理登记、原生投递、回执和租约；App 先初始化它，再启动共用通知数据源。旧有界历史页的解析不属于本次更新触发机制的替换。

终端重建和清除已核对的记录时，先调用统一 `stopOutput()` 取消旧终端的事件订阅；不再引用已删除的轮询定时器。新终端建立后按可见性订阅新 ID，旧终端的迟到事件不驱动新终端读取。

通知变化按电脑合并 100 毫秒，最多四个读取并行；相同收件箱内容不通知界面，相同账本不重复落盘。目录和通知读取失败最多重试六次，新事件仍可恢复读取。订阅断线按 1–30 秒退避并加入抖动，只重建订阅，不代换为业务轮询。

推送登记由原生回调、配置变化及有界失败重试触发。前台成功接收后每 30 秒以空 ACK 延长既有 45 秒直接投递租约，只续租，不读取通知、目录或原生状态；后台、注销、撤回同意时停止。后台通知沿用 APNs，普通 iOS 构建和已配置 APNs 的 cloud 构建仍有区别。

[直连与云共用订阅](2026-11-30-shared-gateway-subscriptions.md)取代直连原有的 `sync-v1` watch、五秒活动查询和通知查询，沿用本篇定义的授权、通知去重和无旧轮询回退原则。

## 当场审计

- [多主机通知](../bug-fix/2026-11-18-multi-host-notifications.md)、[活动状态](../bug-fix/2026-11-14-session-activity-indicators.md)：部分取代周期读取，保留提醒和已读语义。
- [原生同步](../feature/2026-11-27-native-conversation-sync.md)、[持久中继](2026-11-05-persistent-relay-v2.md)：部分扩展更新触发方式，保留有界快照、认证、流控与取消。
- [隐藏工具标签](../bug-fix/2026-11-20-chat-workspace-tabs.md)：补全主导航与工具的共同可见性。
- [云读取恢复](../../proposed/bug-fix/2026-11-05-cloud-chat-recovery-and-notice-scope.md)、[设备身份恢复](../bug-fix/2026-11-19-cloud-device-identity-recovery.md)继续持有恢复与身份约束；本篇不接管其剩余提案或凭据修复。
- 无重复或失效提案需要拒绝或归档。

## Alternatives considered

- HTTP/3/QUIC 可改善部分弱网传输，但不消除空闲业务读取；本次不迁移传输。
- 只延长间隔能降低负载，但牺牲变化响应速度；优先事件通知，当前云链路不保留旧版回退。

- MQTT 提供主题分发，但已有 WebSocket 足以承载失效信号；新增 Broker 和连接不能证明更省资源，用户选择复用现有通道。

## Testing

Rust `cargo test --manifest-path rust/Cargo.toml --lib` 为 120 项通过、1 项忽略。真实动态库 FFI 的 `native_change_subscription_test.dart` 与 `native_bridge_test.dart` 共 3 项通过，覆盖 SSE 分块/心跳、变化、取消以及目录 WebSocket 认证和子协议；不等于真实公网端到端测试。

Flutter 七份核心回归共 86 项通过；七份云入口、通知设置及推送回归共 49 项通过，两组有重叠，不相加。新增夹具验证两分钟空闲没有重复业务读取、100 个事件只刷新变化电脑一次、失败最多重试六次且新事件可恢复、禁用来源无失败重试、隐藏列表释放订阅、后台取消与返回重读、前台仅续租。`flutter analyze --no-pub` 无问题。运行日志分别为 `/tmp/bridge-event-flutter-final.log`、`/tmp/bridge-cloud-widgets-final.log`、`/tmp/bridge-event-native.log`、`/tmp/bridge-events-rust.log`。

## Consequences

云 App 空闲时不再持续读取目录、通知和活动内容；代价是新增订阅连接、取消、重连和三端协议协作。服务端目录增加一条控制 WebSocket并计入现有 1024 总连接预算，电脑数据只增加加密逻辑流。桌面无原生事件的来源仍有共享版本探测和五秒活动读取，不能宣称整个系统零轮询或代码总量减少。

没有构建、安装、推送或生产部署，没有真机耗电、APNs 投递、200 人多设备并发或公网带宽验收；连接上限不调整。容量判断必须以实际每人连接数、带宽与压测为依据。后续若共享探测或长期逻辑流成为实测瓶颈，再重审来源合并粒度与上游事件接口。

## VNT 传输归属

云连接的承载、固定入口和代次由 [VNT 统一云传输](2026-12-02-vnt-cloud-transport.md)持有。事件订阅保持有效，后续 VNT 部署与模拟器验收见新记录。
