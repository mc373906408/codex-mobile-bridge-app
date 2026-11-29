import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/composer_preferences.dart';
import '../../data/chat_quota.dart';
import 'appearance_settings.dart';
import 'chat_quota.dart';
import 'common.dart';
import '../design/composer_icon.dart';

class ComposerControl {
  const ComposerControl({
    required this.label,
    required this.icon,
    required this.action,
    this.iconName,
    this.usage,
    this.contextRing = false,
    this.quota,
    this.disabledReason,
  });
  final String label;
  final IconData icon;
  final VoidCallback? action;
  final String? iconName;
  final double? usage;
  final bool contextRing;
  final ChatQuota? quota;
  final String? disabledReason;
}

String composerToolName(BuildContext context, ComposerTool tool) =>
    switch (tool) {
      ComposerTool.panel => words(context, '工具面板', 'Tools panel'),
      ComposerTool.permissions => words(context, '权限', 'Permissions'),
      ComposerTool.context => words(context, '上下文用量', 'Context usage'),
      ComposerTool.collapse => words(context, '收起', 'Collapse'),
      ComposerTool.attachments => words(context, '附件', 'Attach'),
      ComposerTool.model => words(context, '模型·强度', 'Model · Effort'),
      ComposerTool.quota => words(context, '剩余额度', 'Remaining quota'),
      ComposerTool.skills => 'Skill',
      ComposerTool.sendMode => words(context, '发送方式', 'Delivery mode'),
      ComposerTool.plan => words(context, '计划模式', 'Plan mode'),
      ComposerTool.goal => words(context, '目标模式', 'Goal mode'),
      ComposerTool.submit => words(context, '发送按钮', 'Send button'),
    };

IconData composerToolIcon(ComposerTool tool) => switch (tool) {
  ComposerTool.panel => Icons.grid_view_outlined,
  ComposerTool.permissions => Icons.shield_outlined,
  ComposerTool.context => Icons.speed_outlined,
  ComposerTool.collapse => Icons.keyboard_arrow_down,
  ComposerTool.attachments => Icons.add,
  ComposerTool.model => Icons.psychology_outlined,
  ComposerTool.quota => Icons.pie_chart_outline,
  ComposerTool.skills => Icons.view_in_ar_outlined,
  ComposerTool.sendMode => Icons.schedule,
  ComposerTool.plan => Icons.lightbulb_outline,
  ComposerTool.goal => Icons.adjust_outlined,
  ComposerTool.submit => Icons.arrow_upward,
};

class ComposerToolButton extends StatelessWidget {
  const ComposerToolButton({
    super.key,
    required this.control,
    required this.display,
    this.primary = false,
    this.stop = false,
    this.menuLabel,
    this.onMenu,
  });

  final ComposerControl control;
  final ComposerDisplay display;
  final bool primary;
  final bool stop;
  final String? menuLabel;
  final VoidCallback? onMenu;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appearance = ChatAppearanceScope.of(context);
    final icon =
        display == ComposerDisplay.icon || display == ComposerDisplay.both;
    final label =
        display == ComposerDisplay.text || display == ComposerDisplay.both;
    final quota = control.quota;
    final child = quota != null && quota.windows.isNotEmpty
        ? QuotaBadges(
            quota.windows,
            stale: quota.stale,
            icons: icon,
            labels: label,
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              if (icon && !primary)
                control.contextRing
                    ? ContextUsageGlyph(value: control.usage)
                    : ComposerIcon(control.icon, name: control.iconName),
              if (label)
                Flexible(
                  child: Text(
                    control.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              if (icon &&
                  primary &&
                  !(label && control.icon == Icons.turn_right))
                control.contextRing
                    ? ContextUsageGlyph(value: control.usage)
                    : ComposerIcon(control.icon, name: control.iconName),
            ],
          );
    final enabled = control.action != null;
    final foreground = stop
        ? colors.onSurface
        : enabled
        ? appearance.actionInk
        : colors.onSurfaceVariant;
    final style = TextButton.styleFrom(
      minimumSize: const Size(44, 44),
      padding: EdgeInsets.symmetric(
        horizontal: primary
            ? 8
            : label
            ? 10
            : 6,
      ),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      foregroundColor: primary
          ? foreground
          : label
          ? colors.onSurface
          : colors.onSurfaceVariant,
      disabledForegroundColor: primary
          ? foreground.withValues(alpha: .72)
          : null,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      textStyle: Theme.of(context).textTheme.bodySmall?.copyWith(
        fontSize: primary ? 13 : 12,
        fontWeight: primary ? FontWeight.w600 : FontWeight.w400,
      ),
    );
    final button = Semantics(
      label: label ? null : control.label,
      child: Tooltip(
        message: control.label,
        excludeFromSemantics: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 160),
          child: TextButton(
            onPressed: control.action,
            style: style,
            child: child,
          ),
        ),
      ),
    );
    if (!primary) return button;
    return Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          top: 6,
          bottom: 6,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: stop
                  ? colors.surfaceContainerLow
                  : appearance.actionAccent.withValues(
                      alpha: enabled ? 1 : .08,
                    ),
              border: stop ? Border.all(color: colors.outlineVariant) : null,
            ),
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            button,
            if (menuLabel case final caption?) ...[
              SizedBox(
                width: 1,
                height: 20,
                child: ColoredBox(color: foreground.withValues(alpha: .18)),
              ),
              IconButton(
                tooltip: caption,
                constraints: const BoxConstraints.tightFor(
                  width: 43,
                  height: 44,
                ),
                padding: EdgeInsets.zero,
                color: foreground,
                onPressed: onMenu,
                icon: const ComposerIcon(Icons.keyboard_arrow_down, size: 17),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class ComposerToolbar extends StatelessWidget {
  const ComposerToolbar({
    super.key,
    required this.preferences,
    required this.controls,
    this.bottom = false,
    this.collapsed = false,
    this.submit,
  });

  final ComposerPreferences preferences;
  final Map<ComposerTool, ComposerControl> controls;
  final bool bottom, collapsed;
  final Widget? submit;

  @override
  Widget build(BuildContext context) {
    List<ComposerTool> tools(ComposerZone zone) =>
        preferences.visible(zone).where(controls.containsKey).toList();
    final left = tools(bottom ? ComposerZone.bottomLeft : ComposerZone.topLeft);
    final right = tools(
      bottom ? ComposerZone.bottomRight : ComposerZone.topRight,
    );
    if (collapsed && !bottom) {
      if (!left.contains(ComposerTool.panel) &&
          !right.contains(ComposerTool.panel)) {
        left.insert(0, ComposerTool.panel);
      }
      if (!left.contains(ComposerTool.collapse) &&
          !right.contains(ComposerTool.collapse)) {
        right.add(ComposerTool.collapse);
      }
    }
    if (left.isEmpty && right.isEmpty && submit == null) {
      return const SizedBox.shrink();
    }
    Widget button(ComposerTool tool) {
      final display = collapsed && tool == ComposerTool.collapse
          ? ComposerDisplay.icon
          : preferences.style(tool);
      final child = ComposerToolButton(
        key: tool == ComposerTool.collapse
            ? const Key('composer-toggle')
            : ValueKey('composer-${tool.name}'),
        control: controls[tool]!,
        display: display,
      );
      return tool == ComposerTool.model && display != ComposerDisplay.icon
          ? ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 80),
              child: Align(
                alignment: Alignment.centerLeft,
                widthFactor: 1,
                heightFactor: 1,
                child: child,
              ),
            )
          : child;
    }

    final pinned = bottom && left.isNotEmpty ? button(left.removeAt(0)) : null;
    return Padding(
      padding: EdgeInsets.only(top: bottom ? 4 : 0),
      child: Row(
        key: ValueKey(bottom ? 'composer-bottom' : 'composer-top'),
        children: [
          ?pinned,
          Expanded(
            child: LayoutBuilder(
              builder: (context, bounds) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minWidth: bounds.maxWidth),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(spacing: 2, children: left.map(button).toList()),
                      Row(spacing: 2, children: right.map(button).toList()),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ?submit,
        ],
      ),
    );
  }
}

Future<void> showComposerTools(
  BuildContext context, {
  required ComposerPreferences Function() read,
  required ValueChanged<ComposerPreferences> update,
  required Map<ComposerTool, ComposerControl> controls,
  required String placeholder,
}) async {
  final choice = await showDialog<ComposerTool>(
    context: context,
    barrierColor: const Color(0x660C1626),
    builder: (dialog) => _ComposerDialog(
      title: words(dialog, '工具面板', 'Tools panel'),
      actions: [
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            minimumSize: const Size(0, 44),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: Theme.of(dialog).textTheme.bodyMedium
                ?.copyWith(fontSize: 13),
          ),
          onPressed: () => Navigator.pop(dialog, ComposerTool.panel),
          icon: const ComposerIcon(Icons.edit_outlined, size: 16),
          label: Text(words(dialog, '定制', 'Customize')),
        ),
      ],
      body: LayoutBuilder(
        builder: (context, bounds) {
          const count = 3;
          final colors = Theme.of(context).colorScheme;
          final tools = read().visible(ComposerZone.panel).toList();
          Widget tile(ComposerTool tool) {
            final enabled = controls[tool]?.action != null;
            final reason = enabled
                ? null
                : controls[tool]?.disabledReason ??
                      words(
                        context,
                        '当前接入不支持此功能',
                        'This connection does not support this feature',
                      );
            return Opacity(
              opacity: enabled ? 1 : .45,
              child: TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 76),
                  foregroundColor: colors.onSurface,
                  disabledForegroundColor: colors.onSurface,
                  backgroundColor: colors.surfaceContainerLow,
                  disabledBackgroundColor: colors.surfaceContainerLow,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 10,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: enabled ? () => Navigator.pop(dialog, tool) : null,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: 9,
                  children: [
                    ComposerIcon(
                      controls[tool]?.icon ?? composerToolIcon(tool),
                      size: 22,
                    ),
                    Text(
                      composerToolName(context, tool),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12, height: 1.25),
                    ),
                    if (reason != null)
                      Text(
                        reason,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 10,
                          height: 1.2,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            );
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              for (var start = 0; start < tools.length; start += count)
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [
                      for (var column = 0; column < count; column++)
                        Expanded(
                          child: start + column < tools.length
                              ? tile(tools[start + column])
                              : const SizedBox.shrink(),
                        ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
  if (!context.mounted || choice == null) return;
  if (choice == ComposerTool.panel) {
    await showDialog<void>(
      context: context,
      barrierColor: const Color(0x660C1626),
      builder: (_) => _ComposerEditor(
        read: read,
        update: update,
        placeholder: placeholder,
        controls: controls,
      ),
    );
  } else {
    controls[choice]?.action?.call();
  }
}

class _ComposerDialog extends StatelessWidget {
  const _ComposerDialog({
    required this.title,
    required this.actions,
    required this.body,
  });

  final String title;
  final List<Widget> actions;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.sizeOf(context).width <= 720 ? 20.0 : 22.0;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 17, vertical: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: SizedBox(
        width: 420,
        child: Padding(
          padding: const EdgeInsets.all(1),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(inset, inset, inset, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                    ...actions,
                    IconButton(
                      style: IconButton.styleFrom(
                        minimumSize: const Size(44, 44),
                        maximumSize: const Size(44, 44),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      tooltip: MaterialLocalizations.of(context)
                          .closeButtonTooltip,
                      onPressed: () => Navigator.pop(context),
                      icon: const ComposerIcon(Icons.close, size: 24),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(inset, 12, inset, inset + 12),
                  child: body,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ComposerEditor extends StatefulWidget {
  const _ComposerEditor({
    required this.read,
    required this.update,
    required this.placeholder,
    required this.controls,
  });

  final ComposerPreferences Function() read;
  final ValueChanged<ComposerPreferences> update;
  final String placeholder;
  final Map<ComposerTool, ComposerControl> controls;

  @override
  State<_ComposerEditor> createState() => _ComposerEditorState();
}

class _ComposerEditorState extends State<_ComposerEditor> {
  ComposerTool selected = ComposerTool.model;
  ComposerTool? dragging;
  String? status;
  ComposerPreferences get value => widget.read();
  ColorScheme get colors => Theme.of(context).colorScheme;
  Color get page => Theme.of(context).scaffoldBackgroundColor;

  void update(ComposerPreferences next, {String? message}) {
    widget.update(next);
    setState(() => status = message);
  }

  String zoneName(ComposerZone zone) => switch (zone) {
    ComposerZone.topLeft => words(context, '上左', 'Top left'),
    ComposerZone.topRight => words(context, '上右', 'Top right'),
    ComposerZone.bottomLeft => words(context, '下左', 'Bottom left'),
    ComposerZone.bottomRight => words(context, '下右', 'Bottom right'),
    ComposerZone.panel => words(context, '工具面板', 'Tools panel'),
  };

  String caption(ComposerTool tool) => switch (tool) {
    ComposerTool.panel => zoneName(ComposerZone.panel),
    ComposerTool.context => words(context, '上下文', 'Context'),
    ComposerTool.attachments => words(context, '附件', 'Attach'),
    ComposerTool.model => words(context, '模型', 'Model'),
    ComposerTool.plan => words(context, '计划', 'Plan'),
    ComposerTool.goal => words(context, '目标', 'Goal'),
    ComposerTool.submit => words(context, '发送', 'Send'),
    _ => composerToolName(context, tool),
  };

  String presetLabel(bool single) => single
      ? words(context, '单栏默认', 'Single-row defaults')
      : words(context, '双栏默认', 'Dual-row defaults');

  Future<void> preset(bool single) async {
    if (await confirmAction(
          context,
          presetLabel(single),
          single
              ? words(
                  context,
                  '恢复单栏默认布局和显示方式？',
                  'Restore the single-row default layout and display styles?',
                )
              : words(
                  context,
                  '恢复默认工具栏布局和显示方式？',
                  'Restore the default toolbar layout and display styles?',
                ),
        ) &&
        mounted) {
      update(
        value.preset(single: single),
        message: single
            ? words(context, '已应用单栏布局', 'Single toolbar layout applied')
            : words(context, '已恢复默认工具栏', 'Default toolbar restored'),
      );
    }
  }

  Color get selectedFill => colors.primaryContainer;

  Widget toolIcon(ComposerTool tool, double size) {
    final control = widget.controls[tool];
    return ComposerIcon(
      control?.icon ?? composerToolIcon(tool),
      name: control?.iconName,
      size: size,
    );
  }

  bool canMove(ComposerTool tool, ComposerZone zone) =>
      tool != ComposerTool.submit &&
      !(tool == ComposerTool.panel && zone == ComposerZone.panel);

  void relocate(ComposerTool tool, ComposerZone zone, {int? insertBefore}) {
    if (!canMove(tool, zone)) return;
    final previous = value.layout[zone]!.indexOf(tool);
    selected = tool;
    update(
      value.move(
        tool,
        zone,
        insertBefore != null && previous >= 0 && previous < insertBefore
            ? insertBefore - 1
            : insertBefore,
      ),
      message: '${words(context, '已移动到', 'Moved to')} ${zoneName(zone)}',
    );
  }

  KeyEventResult handleToolKey(ComposerTool tool, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final zone = value.zoneOf(tool);
    if (zone == null) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final right =
        zone == ComposerZone.topRight || zone == ComposerZone.bottomRight;
    final bottom =
        zone == ComposerZone.bottomLeft || zone == ComposerZone.bottomRight;
    if (key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.delete) {
      relocate(tool, ComposerZone.panel);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      relocate(tool, right ? ComposerZone.topRight : ComposerZone.topLeft);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      relocate(
        tool,
        right ? ComposerZone.bottomRight : ComposerZone.bottomLeft,
      );
    } else if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      final forward = key == LogicalKeyboardKey.arrowRight;
      if (HardwareKeyboard.instance.isShiftPressed) {
        relocate(
          tool,
          bottom
              ? (forward ? ComposerZone.bottomRight : ComposerZone.bottomLeft)
              : (forward ? ComposerZone.topRight : ComposerZone.topLeft),
        );
      } else {
        final index = value.layout[zone]!.indexOf(tool);
        final next = index + (forward ? 2 : -1);
        relocate(tool, zone, insertBefore: next);
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget tile(ComposerTool tool, {required bool library}) {
    final active = tool == selected;
    final hidden = value.style(tool) == ComposerDisplay.hidden;
    final label = caption(tool);
    final toolLabel = composerToolName(context, tool);
    final compact = MediaQuery.sizeOf(context).width <= 350;
    final foreground = active ? colors.primary : colors.onSurfaceVariant;
    return Focus(
      key: ValueKey(('editor-tool-focus', tool)),
      canRequestFocus: false,
      onKeyEvent: (_, event) => handleToolKey(tool, event),
      child: Semantics(
        selected: active,
        child: TextButton(
          key: ValueKey('customize-tool-${tool.name}'),
          onPressed: () => setState(() => selected = tool),
          style: TextButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: library && !active ? colors.onSurface : foreground,
            backgroundColor: active || tool == ComposerTool.submit
                ? selectedFill
                : null,
            padding: library
                ? const EdgeInsets.symmetric(horizontal: 2, vertical: 8)
                : EdgeInsets.zero,
            minimumSize: Size(44, library ? 68 : 44),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(library ? 11 : 12),
            ),
            side: (active && tool == ComposerTool.submit) || hidden
                ? BorderSide(
                    color: active ? colors.primary : colors.outlineVariant,
                  )
                : null,
          ),
          child: Tooltip(
            message: hidden
                ? '$toolLabel · ${words(context, '隐藏', 'Hidden')}'
                : toolLabel,
            excludeFromSemantics: true,
            child: library
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 9,
                    children: [
                      IconTheme.merge(
                        data: IconThemeData(color: foreground),
                        child: toolIcon(tool, 20),
                      ),
                      Text(
                        hidden
                            ? '$label · ${words(context, '隐藏', 'Hidden')}'
                            : label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11, height: 1.4),
                      ),
                    ],
                  )
                : SizedBox(
                    width: 44,
                    height: 44,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        IconTheme.merge(
                          data: IconThemeData(color: foreground),
                          child: toolIcon(tool, compact ? 18 : 20),
                        ),
                        Positioned(
                          bottom: 0,
                          left: 0,
                          right: 0,
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 9,
                              height: 1.22,
                              color: colors.onSurfaceVariant.withValues(
                                alpha: .7,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget target(
    ComposerZone zone, {
    Key? key,
    int? index,
    required Widget child,
  }) => Builder(
    key: key,
    builder: (targetContext) => DragTarget<ComposerTool>(
      onWillAcceptWithDetails: (details) => canMove(details.data, zone),
      onAcceptWithDetails: (details) {
        final box = targetContext.findRenderObject() as RenderBox;
        final after = box.globalToLocal(details.offset).dx > box.size.width / 2;
        relocate(
          details.data,
          zone,
          insertBefore: index == null ? null : index + (after ? 1 : 0),
        );
      },
      builder: (context, candidates, _) => DecoratedBox(
        decoration: BoxDecoration(
          color: candidates.isEmpty ? null : selectedFill,
          border: index != null || dragging == null
              ? null
              : Border.all(
                  color: candidates.isEmpty
                      ? colors.outlineVariant
                      : colors.primary,
                ),
          borderRadius: BorderRadius.circular(10),
        ),
        child: child,
      ),
    ),
  );

  void endDrag() {
    if (mounted) setState(() => dragging = null);
  }

  Widget draggable(ComposerZone zone, int index, ComposerTool tool) => target(
    zone,
    key: ValueKey(tool),
    index: index,
    child: LongPressDraggable<ComposerTool>(
      delay: const Duration(milliseconds: 320),
      maxSimultaneousDrags: dragging == null || dragging == tool ? 1 : 0,
      data: tool,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragStarted: () => setState(() {
        dragging = tool;
        selected = tool;
      }),
      onDragCompleted: endDrag,
      onDraggableCanceled: (_, _) => endDrag(),
      feedback: Material(
        color: colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: colors.primary),
          borderRadius: BorderRadius.circular(10),
        ),
        elevation: 3,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              toolIcon(tool, 16),
              Text(caption(tool), style: const TextStyle(fontSize: 12)),
            ],
          ),
        ),
      ),
      child: Opacity(
        opacity: dragging == tool ? .25 : 1,
        child: tile(tool, library: zone == ComposerZone.panel),
      ),
    ),
  );

  Widget zone(ComposerZone zone, {bool trailing = false}) {
    final items = [
      for (final (index, tool) in value.layout[zone]!.indexed)
        draggable(zone, index, tool),
    ];
    final library = zone == ComposerZone.panel;
    return Semantics(
      label: zoneName(zone),
      child: target(
        zone,
        child: Padding(
          padding: const EdgeInsets.all(1),
          child: library
              ? LayoutBuilder(
                  builder: (context, box) {
                    final width = (box.maxWidth - 24) / 4;
                    return ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 62),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final item in items)
                            SizedBox(key: item.key, width: width, child: item),
                        ],
                      ),
                    );
                  },
                )
              : SizedBox(
                  height: 44,
                  width: double.infinity,
                  child: Align(
                    alignment: trailing
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 2,
                        children: items,
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget previewRow(
    ComposerZone left,
    ComposerZone right, {
    bool submit = false,
  }) {
    final count = value.layout[right]!.length;
    return LayoutBuilder(
      builder: (context, bounds) => Row(
        spacing: 4,
        children: [
          Expanded(child: zone(left)),
          if (dragging != null || count != 0)
            SizedBox(
              width: dragging != null
                  ? (bounds.maxWidth - (submit ? 52 : 4)) / 2
                  : (count * 46.0).clamp(0.0, bounds.maxWidth * .51),
              child: zone(right, trailing: true),
            ),
          if (submit) tile(ComposerTool.submit, library: false),
        ],
      ),
    );
  }

  Widget choice({
    Key? key,
    required String label,
    required bool active,
    required VoidCallback? press,
    bool move = false,
  }) => Expanded(
    child: Semantics(
      selected: active,
      child: TextButton(
        key: key,
        onPressed: press,
        style: TextButton.styleFrom(
          minimumSize: Size(0, move ? 48 : 44),
          padding: EdgeInsets.symmetric(horizontal: move ? 2 : 4, vertical: 5),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: active
              ? (move ? colors.primary : colors.onSurface)
              : colors.onSurfaceVariant,
          backgroundColor: active ? (move ? selectedFill : page) : null,
          side: move
              ? BorderSide(
                  color: active ? colors.primary : colors.outlineVariant,
                )
              : null,
          textStyle: TextStyle(
            fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
            fontSize: move ? 10 : 11,
            height: 1.4,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(move ? 8 : 10),
          ),
        ),
        child: Text(label, textAlign: TextAlign.center),
      ),
    ),
  );

  Widget inspector(double inset) {
    final selectedZone = value.zoneOf(selected);
    final display = value.style(selected);
    final control = widget.controls[selected];
    final previewLabel = switch (selected) {
      ComposerTool.model ||
      ComposerTool.permissions ||
      ComposerTool.sendMode => control?.label ?? caption(selected),
      _ => composerToolName(context, selected),
    };
    final info = display == ComposerDisplay.hidden
        ? words(context, '已隐藏，可在此恢复显示。', 'Hidden. Restore its display here.')
        : control?.action == null && selected != ComposerTool.submit
        ? words(
            context,
            '当前接入不支持此功能',
            'This connection does not support this feature',
          )
        : null;
    final settingStyle = TextStyle(
      fontSize: 12,
      height: 1.6,
      color: colors.onSurfaceVariant,
    );
    return Container(
      key: const Key('composer-editor-inspector'),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      padding: EdgeInsets.fromLTRB(inset, 18, inset, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, box) => Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Text(
                    composerToolName(context, selected),
                    style: const TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Container(
                  constraints: BoxConstraints(
                    minHeight: 28,
                    minWidth: 28,
                    maxWidth: box.maxWidth * .60,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    border: Border.all(color: colors.outlineVariant),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 5,
                    children: [
                      if (display == ComposerDisplay.icon ||
                          display == ComposerDisplay.both)
                        toolIcon(selected, 15),
                      if (display != ComposerDisplay.icon)
                        Flexible(
                          child: Text(
                            display == ComposerDisplay.hidden
                                ? words(context, '隐藏', 'Hidden')
                                : previewLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 10, height: 1.4),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Text(words(context, '显示方式', 'Display'), style: settingStyle),
          const SizedBox(height: 7),
          Container(
            padding: const EdgeInsets.all(1),
            decoration: BoxDecoration(
              color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              spacing: 3,
              children: [
                for (final style in ComposerDisplay.values)
                  if (style != ComposerDisplay.hidden ||
                      ComposerPreferences.canHide(selected))
                    choice(
                      key: ValueKey('composer-display-${style.name}'),
                      label: switch (style) {
                        ComposerDisplay.hidden => words(
                          context,
                          '隐藏',
                          'Hidden',
                        ),
                        ComposerDisplay.icon => words(
                          context,
                          '仅图标',
                          'Icon only',
                        ),
                        ComposerDisplay.text => words(
                          context,
                          '仅文字',
                          'Text only',
                        ),
                        ComposerDisplay.both => words(
                          context,
                          '图标＋文字',
                          'Icon + text',
                        ),
                      },
                      active: display == style,
                      press: () => update(value.display(selected, style)),
                    ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Visibility(
            visible: selectedZone != null,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(words(context, '移动到', 'Move to'), style: settingStyle),
                const SizedBox(height: 7),
                Row(
                  spacing: 4,
                  children: [
                    for (final destination in ComposerZone.values)
                      choice(
                        key: ValueKey(('composer-move', destination)),
                        label: zoneName(destination),
                        active: selectedZone == destination,
                        press: canMove(selected, destination)
                            ? () => relocate(selected, destination)
                            : null,
                        move: true,
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (info != null) ...[
            const SizedBox(height: 8),
            Text(info, style: settingStyle.copyWith(fontSize: 11, height: 1.5)),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = words(context, '定制工具栏', 'Customize toolbars');
    final inset = MediaQuery.sizeOf(context).width <= 350 ? 12.0 : 16.0;
    final pagePadding = EdgeInsets.symmetric(horizontal: inset);
    return Dialog(
      key: const Key('composer-editor'),
      backgroundColor: page,
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.symmetric(horizontal: 17, vertical: 16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: SizedBox(
        width: 560,
        child: Padding(
          padding: const EdgeInsets.all(1),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                child: Row(
                  spacing: 6,
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          height: 1.35,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    for (final single in [true, false])
                      Flexible(
                        child: TextButton(
                          onPressed: () => preset(single),
                          style: TextButton.styleFrom(
                            foregroundColor: colors.onSurfaceVariant,
                            minimumSize: const Size(44, 44),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.all(6),
                            textStyle: TextStyle(
                              fontFamily: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.fontFamily,
                              fontSize: 11,
                              height: 1.4,
                            ),
                          ),
                          child: Text(
                            presetLabel(single),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    IconButton(
                      tooltip: MaterialLocalizations.of(context)
                          .closeButtonTooltip,
                      onPressed: () => Navigator.pop(context),
                      style: IconButton.styleFrom(
                        foregroundColor: colors.onSurface,
                        backgroundColor: colors.surfaceContainerLow,
                        minimumSize: const Size(44, 44),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const ComposerIcon(Icons.close, size: 20),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: pagePadding.add(
                          const EdgeInsets.only(top: 4, bottom: 8),
                        ),
                        child: Container(
                          key: const Key('composer-editor-preview'),
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            border: Border.all(color: colors.outlineVariant),
                            borderRadius: BorderRadius.circular(17),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (dragging != null ||
                                  value
                                      .layout[ComposerZone.topLeft]!
                                      .isNotEmpty ||
                                  value
                                      .layout[ComposerZone.topRight]!
                                      .isNotEmpty)
                                previewRow(
                                  ComposerZone.topLeft,
                                  ComposerZone.topRight,
                                ),
                              Container(
                                alignment: Alignment.centerLeft,
                                constraints: const BoxConstraints(
                                  minHeight: 44,
                                ),
                                margin: const EdgeInsets.symmetric(vertical: 4),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                child: Text(
                                  widget.placeholder,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.4,
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              previewRow(
                                ComposerZone.bottomLeft,
                                ComposerZone.bottomRight,
                                submit: true,
                              ),
                            ],
                          ),
                        ),
                      ),
                      Padding(
                        key: const Key('composer-editor-library'),
                        padding: pagePadding.add(
                          const EdgeInsets.only(top: 8, bottom: 16),
                        ),
                        child: zone(ComposerZone.panel),
                      ),
                      inspector(inset),
                    ],
                  ),
                ),
              ),
              if (status case final notice?)
                Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    border: Border(
                      top: BorderSide(color: colors.outlineVariant),
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      notice,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.5,
                        color: colors.onSurfaceVariant,
                      ),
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
