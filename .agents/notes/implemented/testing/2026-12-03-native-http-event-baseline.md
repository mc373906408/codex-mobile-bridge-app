# Agent Note: 原生 HTTP 契约使用事件订阅基线

Status: implemented

## Problem

手机的直连和云接入已经共用 `POST /api/cloud/events`，但原生 HTTP 夹具仍固定到没有该入口的桌面 `v2.2.2`，并等待 `sync?mode=watch`。旧 Handler 在拒绝不支持的 POST 后留下未消费正文，复用连接上的后续 GET 被拼成未知方法并返回 501；这不是 VNT 数据损坏，也不能靠重新启用轮询解决。

## Decision

`toolchains.json` 分开固定视觉和 HTTP 基线。`gateway_repository` / `gateway_commit` 继续保存 `try2love/codex-mobile-bridge` 的 `4fff15109d6a67d88e42c9577a76db5f843e0ea8`，用于已审阅的手机外观、文案、图标与语法投影；`gateway_http_repository` / `gateway_http_commit` 固定到 `mc373906408/codex-mobile-bridge` 的 `a4c1b6ef8ed5305a34c62bc7f1b4bda9aa4e3e54`，用于当前真实 Rust FFI 与生产 HTTP Handler。CI checkout 和本机夹具都核验精确提交，不能静默接受漂移的工作树。

合成编码客户端提供可变的历史源，使用生产 UpdateBroker、认证 HTTP Handler 和 SSE 生命周期。测试断言一个订阅先返回初始快照、空闲期间不读取新快照、源变化经原订阅刷新内容；取消后服务器订阅和共享源都释放，后来变化不再回调。分页、过程、Unicode 全文、缓存和账号授权继续经过生产实现；旧 `watch` 请求必须缺席。fixture 只观察生产 broker 的 acquire/release，不代替认证或流处理。

工作台测试提供有取消语义的终端事件流，并等待真实事件循环处理异步清理；关闭标签只取消观察，不关闭远端 shell。视觉录制返回列表再打开聊天后重新取得当前 composer 的 BuildContext，避免引用卸载页面。

## 当场审计

- [手机交互对照](../feature/2026-11-25-bridge-mobile-interaction-parity.md)：部分取代所有验证共用单一固定版的决定，保留原视觉来源、原生界面和写入隔离理由，互链本篇。
- [直连与云共用订阅](../architecture/2026-11-30-shared-gateway-subscriptions.md)：继续持有运行时协议；本篇只定义可复现验证及测试取消边界。
- [原生同步](../feature/2026-11-27-native-conversation-sync.md)：旧六模式验证保留为历史证据，当前变化通知由事件订阅取代；有界读取与离线语义不变。
- 未发现需要归档或拒绝的同义提案。

## Alternatives considered

- 保留一个固定基线方便复制命令，但旧版本不能证明当前事件协议。只删 `watch` 断言会让订阅失败仍被当成通过，因此改用生产 SSE 的刷新和释放证据。
- 将所有视觉资源一起升级到 fork 可以统一提交，但会无端改变已审阅截图和语法来源；HTTP 与视觉各自固定，升级时分别核验。
- 恢复轮询可兼容旧网关，但违反三端同步升级及取消轮询的已确认决定，不采用。

## Testing

2026-12-03 当前工作区 Flutter 全量 817 项通过、7 项条件跳过，分析无问题；基于已发布 HEAD 加本轮测试改动的干净候选为 798 项通过、7 项条件跳过。两者数量差异来自保留的其他未提交工作，不混用结果。真实 Rust 动态库的 14 项 FFI 检查通过，另有 1 项生产 HTTP 契约在工作区及干净候选均通过；后者实际验证 SSE 初始/变化、空闲不刷新、取消释放和无 `watch` 回退。日志位于私有 `.tmp/vnt-followup-20261203/`。

当前工作区另有十张已审查黄金图差异，各为菜单 88 个像素；这些随既有 UI 工作保留在工作区，不包含在本轮干净发布候选。本轮没有构建 Android、安装手机或发布版本，普通 Flutter 的条件跳过不当作原生验证成功。

## Consequences

当前 HTTP 回归能捕获缺失事件入口、错误作用域和取消泄漏；代价是维护两组明确标注用途的固定提交。命令和 CI 必须选择相应字段，不能把视觉参考目录直接用于 HTTP 验证。合成源证明协议和生命周期，不证明真实历史恢复或原生编码客户端的执行连接。
