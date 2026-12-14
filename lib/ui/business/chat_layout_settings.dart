part of 'appearance_settings.dart';

class ChatLayout {
  const ChatLayout(this.values, {required this.narrow});
  static const actions = ['copy', 'quote', 'edit', 'fork', 'time'];
  static const tools = ['files', 'terminal', 'git', 'sideChat', 'agents'];
  static const alignments = ['start', 'center', 'end'];
  final Json values;
  final bool narrow;
  static Json fields(Object? value) =>
      value is Map<String, dynamic> ? value : const {};

  double? number(String key, int min, int max) {
    final value = values[key];
    return value is int && value >= min && value <= max
        ? value.toDouble()
        : null;
  }

  String choice(String key, List<String> allowed, String fallback) =>
      allowed.contains(values[key]) ? values[key] as String : fallback;

  List<String> _items(String key, List<String> allowed) {
    final value = values[key];
    return value is List
        ? value.whereType<String>().where(allowed.contains).toSet().toList()
        : [];
  }

  List<String> get actionOrder =>
      {..._items('actionOrder', actions), ...actions}.toList();
  List<String> get hiddenActions => _items('hiddenActions', actions);
  List<String> get toolOrder =>
      {..._items('toolOrder', tools), ...tools}.toList();
  String get actionStyle =>
      choice('actionStyle', ['icons', 'text', 'both'], 'icons');
  double get iconSize => number('iconSize', 14, 28) ?? 18;
  String alignment(bool user) => choice(
    user ? 'userAlign' : 'assistantAlign',
    alignments,
    user ? 'end' : 'start',
  );
  WrapAlignment wrapAlignment(bool user) => switch (alignment(user)) {
    'end' => WrapAlignment.end,
    'center' => WrapAlignment.center,
    _ => WrapAlignment.start,
  };
  String get workspaceMode =>
      choice('workspaceMode', ['auto', 'pinned'], narrow ? 'auto' : 'pinned');
  String get processDefault =>
      choice('processDefault', ['auto', 'open', 'closed'], 'auto');
  double get processHeight => values['processHeight'] == 0
      ? 0
      : number('processHeight', 20, 60) ?? (narrow ? 35 : 0);
  bool get expandProcessGroups =>
      narrow && values['expandProcessGroups'] == true;
  bool get codeWrap => values['codeWrap'] != false;
  bool get inputOpen => values['inputOpen'] != false;
  bool get outputOpen => values['outputOpen'] != false;
}

class ChatActionLabel extends StatelessWidget {
  const ChatActionLabel(
    this.label,
    this.icon, {
    super.key,
    required this.layout,
  });
  final String label;
  final IconData icon;
  final ChatLayout layout;
  @override
  Widget build(BuildContext context) {
    final symbol = Icon(icon, size: layout.iconSize);
    return switch (layout.actionStyle) {
      'text' => Text(label),
      'both' => Wrap(
        spacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [symbol, Text(label)],
      ),
      _ => Tooltip(message: label, child: symbol),
    };
  }
}

class ChatLayoutSettings extends StatefulWidget {
  const ChatLayoutSettings({super.key, required this.model});
  final BridgeViewModel model;

  @override
  State<ChatLayoutSettings> createState() => _ChatLayoutSettingsState();
}

class _ChatLayoutSettingsState extends State<ChatLayoutSettings> {
  late final drafts = {
    ...ChatLayout.fields(widget.model.presentation['chatLayouts']),
  };
  String? selected;

  @override
  Widget build(BuildContext context) {
    String text(String zh, String en) => words(context, zh, en);
    final mode = selected ??= MediaQuery.sizeOf(context).width <= 720
        ? 'narrow'
        : 'wide';
    final narrow = mode == 'narrow';
    final draft = ChatLayout.fields(drafts[mode]);
    final layout = ChatLayout(draft, narrow: narrow);
    final appearance = ChatAppearance(
      widget.model.presentation,
      layout: layout,
    );
    final theme = Theme.of(context);
    final names = {
      'copy': text('复制', 'Copy'),
      'quote': text('引用', 'Quote'),
      'edit': text('编辑', 'Edit'),
      'fork': text('分支', 'Branch'),
      'time': text('时间', 'Time'),
      'files': text('文件', 'Files'),
      'terminal': text('终端', 'Terminal'),
      'git': 'Git',
      'sideChat': text('侧边聊天', 'Side chat'),
      'agents': text('子智能体', 'Subagents'),
    };
    void change(String key, Object? value) =>
        setState(() => drafts[mode] = {...draft, key: value});
    Widget slider(
      String key,
      String label,
      double value,
      int min,
      int max, {
      bool inherit = true,
    }) => Column(
      children: [
        Row(
          children: [
            Expanded(child: Text(label)),
            Text('${value.round()}${key == 'processHeight' ? '%' : ' px'}'),
            if (inherit)
              IconButton(
                tooltip: key == 'metaSize'
                    ? text('跟随正文', 'Match message text')
                    : text('跟随外观设置', 'Use appearance settings'),
                onPressed: draft[key] == null ? null : () => change(key, null),
                icon: const Icon(Icons.restart_alt, size: 20),
              ),
          ],
        ),
        Slider(
          key: ValueKey(key),
          min: min.toDouble(),
          max: max.toDouble(),
          divisions: max - min,
          value: value,
          onChanged: (next) => change(key, next.round()),
        ),
      ],
    );
    Widget choice(
      String key,
      String label,
      String selected,
      Map<String, String> choices,
    ) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<String>(
        key: ValueKey((mode, key, selected)),
        initialValue: selected,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          for (final entry in choices.entries)
            DropdownMenuItem(
              value: entry.key,
              child: Text(entry.value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (value) => change(key, value == '' ? null : value),
      ),
    );
    Widget toggle(String key, String label, bool enabled) => SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      value: enabled,
      onChanged: (value) => change(key, value),
    );
    Widget order(String key, List<String> items) {
      void move(int from, int to) {
        if (from == to) return;
        final next = [...items];
        next.insert(to, next.removeAt(from));
        change(key, next);
      }

      return ReorderableListView(
        key: PageStorageKey((mode, key)),
        shrinkWrap: true,
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.zero,
        buildDefaultDragHandles: false,
        onReorderItem: move,
        children: [
          for (final (index, item) in items.indexed)
            Row(
              key: ValueKey((key, item)),
              children: [
                ReorderableDragStartListener(
                  index: index,
                  child: Tooltip(
                    message:
                        '${text('拖动排序', 'Drag to reorder')} ${names[item]}',
                    child: const SizedBox.square(
                      dimension: 44,
                      child: Icon(Icons.drag_handle),
                    ),
                  ),
                ),
                if (key == 'actionOrder')
                  Checkbox(
                    value: !layout.hiddenActions.contains(item),
                    semanticLabel: names[item],
                    onChanged: (checked) {
                      final hidden = layout.hiddenActions;
                      if (checked == true) {
                        hidden.remove(item);
                      } else {
                        hidden.add(item);
                      }
                      change('hiddenActions', hidden);
                    },
                  ),
                Expanded(child: Text(names[item]!)),
                for (final step in [-1, 1])
                  IconButton(
                    icon: Icon(
                      step < 0 ? Icons.arrow_upward : Icons.arrow_downward,
                      size: 18,
                    ),
                    tooltip:
                        '${step < 0 ? text('上移', 'Move up') : text('下移', 'Move down')} ${names[item]}',
                    onPressed:
                        (index + step < 0 || index + step >= items.length)
                        ? null
                        : () => move(index, index + step),
                  ),
              ],
            ),
        ],
      );
    }

    final align = {
      'start': text('靠左', 'Left'),
      'center': text('居中', 'Center'),
      'end': text('靠右', 'Right'),
    };
    Widget section(String title, List<Widget> children) => ExpansionTile(
      key: PageStorageKey((mode, title)),
      tilePadding: EdgeInsets.zero,
      title: Text(title),
      childrenPadding: const EdgeInsets.symmetric(vertical: 8),
      children: children,
    );
    const symbols = {
      'copy': Icons.copy_outlined,
      'quote': Icons.format_quote,
      'edit': Icons.edit_outlined,
      'fork': Icons.call_split,
    };
    Widget actions(bool user) => Wrap(
      alignment: layout.wrapAlignment(user),
      spacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final item in layout.actionOrder)
          if (!layout.hiddenActions.contains(item) &&
              (user ? item != 'fork' : item != 'edit'))
            DefaultTextStyle.merge(
              style: TextStyle(fontSize: appearance.metaSize),
              child: item == 'time'
                  ? const Text('09:41')
                  : ChatActionLabel(
                      names[item]!,
                      symbols[item]!,
                      layout: layout,
                    ),
            ),
      ],
    );
    Widget example(String title, String value, bool expanded) {
      final sample = Text(
        value,
        style: TextStyle(
          fontFamily: appearance.codeFamily,
          fontSize: appearance.codeSize,
        ),
      );
      return ExpansionTile(
        key: ValueKey((mode, title, expanded)),
        title: Text(title),
        dense: true,
        tilePadding: EdgeInsets.zero,
        initiallyExpanded: expanded,
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          layout.codeWrap
              ? sample
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: sample,
                ),
        ],
      );
    }

    final expand =
        layout.processDefault == 'open' ||
        !narrow && layout.processDefault == 'auto';
    final preview = Card(
      margin: EdgeInsets.zero,
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: appearance.bubblePadding,
                ),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Text(
                  text('运行测试', 'Run the tests'),
                  style: TextStyle(
                    fontSize: appearance.fontSize,
                    height: appearance.messageLeading,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            actions(true),
            SizedBox(height: appearance.messageGap / 2),
            ExpansionTile(
              key: ValueKey((mode, layout.processDefault)),
              dense: true,
              tilePadding: EdgeInsets.zero,
              initiallyExpanded: expand,
              title: Text(text('已完成，用时 8 秒', 'Completed in 8s')),
              children: [
                example(text('输入', 'Input'), 'flutter test', layout.inputOpen),
                example(
                  text('输出', 'Output'),
                  '00:08 +12: All tests passed!',
                  layout.outputOpen,
                ),
              ],
            ),
            Text(
              text('所有测试通过。', 'All tests passed.'),
              style: TextStyle(
                fontSize: appearance.fontSize,
                height: appearance.messageLeading,
              ),
            ),
            const SizedBox(height: 6),
            actions(false),
          ],
        ),
      ),
    );
    final controls = ListView(
      key: PageStorageKey(mode),
      children: [
        section(text('文字与间距', 'Text and spacing'), [
          slider(
            'fontSize',
            text('正文字号', 'Message size'),
            appearance.fontSize,
            10,
            32,
          ),
          slider(
            'metaSize',
            text('操作与时间字号', 'Actions and time'),
            appearance.metaSize,
            10,
            32,
          ),
          slider(
            'codeSize',
            text('代码字号', 'Code size'),
            appearance.codeSize,
            8,
            28,
          ),
          choice(
            'density',
            text('阅读间距', 'Spacing'),
            layout.choice('density', ['compact', 'standard', 'relaxed'], ''),
            {
              '': text('跟随外观设置', 'Use appearance settings'),
              'compact': text('紧凑', 'Compact'),
              'standard': text('标准', 'Standard'),
              'relaxed': text('宽松', 'Relaxed'),
            },
          ),
          slider(
            'bubblePadding',
            text('气泡内边距', 'Bubble padding'),
            appearance.bubblePadding,
            0,
            24,
          ),
        ]),
        section(text('消息操作', 'Message actions'), [
          choice(
            'actionStyle',
            text('按钮样式', 'Button style'),
            layout.actionStyle,
            {
              'icons': text('图标', 'Icons'),
              'text': text('文字', 'Text'),
              'both': text('图标与文字', 'Icons and text'),
            },
          ),
          slider(
            'iconSize',
            text('图标大小', 'Icon size'),
            layout.iconSize,
            14,
            28,
            inherit: false,
          ),
          choice(
            'userAlign',
            text('用户操作对齐', 'Your actions'),
            layout.alignment(true),
            align,
          ),
          choice(
            'assistantAlign',
            text('回复操作对齐', 'Reply actions'),
            layout.alignment(false),
            align,
          ),
          order('actionOrder', layout.actionOrder),
        ]),
        section(text('中间过程', 'Activity'), [
          choice(
            'processDefault',
            text('默认折叠', 'Default view'),
            layout.processDefault,
            {
              'auto': text('运行中展开，完成后收起', 'Collapse when done'),
              'open': text('展开', 'Expanded'),
              'closed': text('收起', 'Collapsed'),
            },
          ),
          if (narrow)
            toggle(
              'expandProcessGroups',
              text('展开用时时，同时展开思考与执行', 'Expand activity details with the turn'),
              layout.expandProcessGroups,
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(text('限制过程区域高度', 'Limit activity height')),
            value: layout.processHeight != 0,
            onChanged: (enabled) => change('processHeight', enabled ? 35 : 0),
          ),
          if (layout.processHeight != 0)
            slider(
              'processHeight',
              text('最大高度', 'Maximum height'),
              layout.processHeight,
              20,
              60,
              inherit: false,
            ),
          toggle('inputOpen', text('默认展开输入', 'Expand input'), layout.inputOpen),
          toggle(
            'outputOpen',
            text('默认展开输出', 'Expand output'),
            layout.outputOpen,
          ),
          toggle('codeWrap', text('代码自动换行', 'Wrap code'), layout.codeWrap),
        ]),
        section(text('工作区', 'Workspace'), [
          choice(
            'workspaceMode',
            text('标签栏', 'Tab bar'),
            layout.workspaceMode,
            {
              'auto': text('按需显示', 'When needed'),
              'pinned': text('固定显示', 'Always visible'),
            },
          ),
          order('toolOrder', layout.toolOrder),
        ]),
        TextButton(
          onPressed: () => setState(() => drafts[mode] = <String, dynamic>{}),
          child: Text(text('恢复当前布局默认设置', 'Reset this layout')),
        ),
      ],
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(text('自定义界面', 'Customize chat')),
        actions: [
          TextButton(
            onPressed: () {
              widget.model.setPresentation('chatLayouts', drafts);
              Navigator.of(context).pop();
            },
            child: Text(text('保存', 'Save')),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            children: [
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(
                    value: 'narrow',
                    label: Text(text('窄屏', 'Narrow')),
                  ),
                  ButtonSegment(value: 'wide', label: Text(text('宽屏', 'Wide'))),
                ],
                selected: {mode},
                onSelectionChanged: (value) =>
                    setState(() => selected = value.single),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) => constraints.maxWidth > 720
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 24,
                          children: [
                            Expanded(child: controls),
                            Expanded(
                              child: SingleChildScrollView(child: preview),
                            ),
                          ],
                        )
                      : Column(
                          spacing: 8,
                          children: [
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight: constraints.maxHeight * .4,
                              ),
                              child: SingleChildScrollView(child: preview),
                            ),
                            Expanded(child: controls),
                          ],
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
