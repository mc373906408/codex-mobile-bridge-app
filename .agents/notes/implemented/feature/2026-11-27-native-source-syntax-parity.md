# Agent Note: 用固定版语法定义统一原生源码着色

Status: implemented

## Problem

Flutter 的 highlight.js 语法与固定版 Prism 定义不同。相同 Python 在函数名、运算符和标点处出现不同颜色，修改颜色表不能消除分词规则差异。文件预览和聊天代码块必须保持原生选择、复制和字号操作。

## Decision

从固定 `173bac1f` 的 Prism 1.30.0 组件导出有序语法对象图，保留正则标志、递归引用、嵌套语法、别名和贪婪匹配。将 Prism 核心的链表分词算法移植为 Dart，以同一份语法和同一限制生成原生 TextSpan；不执行源文件内容。生成脚本核验参考提交与源文件摘要，随分词移植保留 MIT 授权。

与参考版 JavaScript 分词结果逐语言比较，包括嵌套、跨行、CRLF、Unicode、JSX、模板字符串与超限纯文本。不增加网络、原生平台插件或 JavaScript 执行环境；复制仍由现有原始字符偏移映射负责。

Markdown 段落使用原生 `Text.rich` 并复用时间线的 `SelectionArea`；独立文件预览没有上级选择区域时才自行创建。`SelectableText` 底层可编辑布局即使只读也为光标保留宽度，会让刚好装满的一行提前换行；用选择区域保留跨段落原生选择，不为阅读内容创建隐藏编辑器。代码区继续使用带原文偏移映射的独立选择实现。

## 当场审计

- [手机端交互对齐](../../implemented/feature/2026-11-25-bridge-mobile-interaction-parity.md)：部分重叠，继续持有页面、选择和复制行为；本篇替换语法分类仍不同的临时实现。
- [原生 Web 接入](../../implemented/architecture/2026-11-10-native-web-parity.md)：保留原生正文与隔离 HTML 的边界。
- [全局架构](../../implemented/architecture/2026-11-04-app-architecture-and-scope-audit.md)：不改变网络、认证及业务操作的 Rust 归属。
- 没有需要拒绝或归档的重复提案。

## Alternatives considered

- 沿用 highlight.js 并补色表改动最小，但同名语法标签不能代表相同分词，无法达到固定参考结果。
- 在 JavaScriptCore 或隐藏 WebView 运行原版 Prism 可以直接复用算法，但引入跨平台解释器生命周期和异步渲染，普通原生文本选择无需承担这些成本。

## Testing

`test/fixtures/source_syntax.json` 保存固定参考脚本的四十五个分词输出，覆盖十四种语言、重复片段、CRLF、Unicode 和不完整语法。逐段文字、嵌套类别和完整原文拼接均通过 Dart 对照；超限及未知语言保持纯文本。文件与聊天正文均使用该分词器，原始复制不受展示换行和 tab 展开影响。

`BridgeMarkdown` 按参考的顶层段落、标题、列表和水平线间距组合原生 Markdown 节点，保留选择、内联格式和受控链接。文件阅读模式继续使用原生滚动树，代码复制和阅读／源码切换保留读点。`.tmp/parity-source-capture-full-2.log` 的十五项内容回归和六组合成截图均通过；截图中的文字字形仍受平台字体渲染影响，不等同于全页一致验收。

## Consequences

Dart 与 JavaScript 的正则实现存在边缘差异，因此语法更新必须同时更新对象图和参考分词夹具。纯 Dart 保留原生选择并减少依赖，代价是维护一份带 MIT 许可的算法移植；它只分析文本，不执行源代码。
