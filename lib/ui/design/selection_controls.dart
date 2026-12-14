import 'package:flutter/material.dart';

class BridgeSwitch extends StatelessWidget {
  const BridgeSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    required this.activeColor,
  });
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color activeColor;
  @override
  Widget build(BuildContext context) => Semantics(
    toggled: value,
    enabled: onChanged != null,
    onTap: onChanged == null ? null : () => onChanged!(!value),
    child: GestureDetector(
      excludeFromSemantics: true,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: Opacity(
        opacity: onChanged == null ? .45 : 1,
        child: Container(
          width: 38,
          height: 22,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            color: value
                ? activeColor
                : Theme.of(context).colorScheme.onSurfaceVariant,
            borderRadius: BorderRadius.circular(20),
          ),
          child: AnimatedAlign(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 150),
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 18,
              height: 18,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Color(0x33000000),
                    offset: Offset(0, 1),
                    blurRadius: 3,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class BridgeCheckbox extends StatelessWidget {
  const BridgeCheckbox({
    super.key,
    required this.value,
    required this.onChanged,
    required this.activeColor,
    this.size = 20,
    this.borderColor,
  });
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color activeColor;
  final double size;
  final Color? borderColor;
  @override
  Widget build(BuildContext context) => Semantics(
    checked: value,
    enabled: onChanged != null,
    onTap: onChanged == null ? null : () => onChanged!(!value),
    child: GestureDetector(
      excludeFromSemantics: true,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: value ? activeColor : Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(size == 20 ? 7 : 3),
          border: value
              ? null
              : Border.all(
                  color:
                      borderColor ??
                      Theme.of(context).colorScheme.outlineVariant,
                ),
        ),
        child: value
            ? Icon(Icons.check, color: Colors.white, size: size - 2)
            : null,
      ),
    ),
  );
}

/// Mirrors the web client's model-options list without a second popup menu.
class BridgeOptionList extends StatefulWidget {
  const BridgeOptionList({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.height = 173,
    this.trailing,
    this.headings = const {},
  });
  final Map<String, String> options;
  final Map<String, String> headings;
  final String value;
  final ValueChanged<String>? onChanged;
  final double height;
  final Widget? Function(String)? trailing;
  @override
  State<BridgeOptionList> createState() => _BridgeOptionListState();
}

class _BridgeOptionListState extends State<BridgeOptionList> {
  final scroll = ScrollController();
  bool hasMore = false;
  void _updateFade() {
    if (!mounted || !scroll.hasClients) return;
    final more = scroll.position.extentAfter > 2;
    if (more != hasMore) setState(() => hasMore = more);
  }

  @override
  void initState() {
    super.initState();
    scroll.addListener(_updateFade);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      final index = widget.options.keys.toList().indexOf(widget.value);
      if (index > 0) {
        scroll.jumpTo(
          (index * 45.0 - widget.height / 2 + 22).clamp(
            0,
            scroll.position.maxScrollExtent,
          ),
        );
      }
      _updateFade();
    });
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      constraints: BoxConstraints(maxHeight: widget.height),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(14),
      ),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (_) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _updateFade());
          return false;
        },
        child: Stack(
          children: [
            Scrollbar(
              controller: scroll,
              child: ListView.separated(
                key: const Key('model-options'),
                controller: scroll,
                shrinkWrap: true,
                padding: const EdgeInsets.all(5),
                itemCount: widget.options.length,
                separatorBuilder: (_, _) => const SizedBox(height: 3),
                itemBuilder: (context, index) {
                  final entry = widget.options.entries.elementAt(index),
                      selected = entry.key == widget.value;
                  final trailing = widget.trailing?.call(entry.key);
                  final option = Semantics(
                    selected: selected,
                    button: true,
                    child: Material(
                      color: selected
                          ? colors.primaryContainer
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        onTap: widget.onChanged == null
                            ? null
                            : () => widget.onChanged!(entry.key),
                        borderRadius: BorderRadius.circular(10),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 42),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Tooltip(
                                    message: entry.value,
                                    child: Text(
                                      entry.value,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: selected
                                            ? colors.primary
                                            : colors.onSurface,
                                        fontWeight: selected
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                if (trailing != null) Flexible(child: trailing),
                                if (selected)
                                  Icon(
                                    Icons.check,
                                    size: 19,
                                    color: colors.primary,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                  final heading = widget.headings[entry.key];
                  if (heading == null) return option;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Semantics(
                        header: true,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                          child: Text(
                            heading,
                            style: Theme.of(context).textTheme.labelMedium,
                          ),
                        ),
                      ),
                      option,
                    ],
                  );
                },
              ),
            ),
            if (hasMore)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 24,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(13),
                      ),
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          colors.surfaceContainerLow.withValues(alpha: 0),
                          colors.surfaceContainerLow,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class BridgeChoiceGrid extends StatelessWidget {
  const BridgeChoiceGrid({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  });
  final Map<String, String> options;
  final String value;
  final ValueChanged<String>? onChanged;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final count = options.length;
        var columns = count <= 4
            ? count
            : count <= 6
            ? 3
            : 4;
        if (MediaQuery.textScalerOf(context).scale(12) > 19 ||
            constraints.maxWidth < 240) {
          columns = columns.clamp(1, 2);
        }
        if (columns == 0) return const SizedBox.shrink();
        final width = (constraints.maxWidth - 10 - (columns - 1) * 4) / columns;
        return Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.outlineVariant),
          ),
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final entry in options.entries)
                SizedBox(
                  width: width,
                  child: Semantics(
                    selected: value == entry.key,
                    button: true,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(9),
                        color: value == entry.key
                            ? colors.surface
                            : Colors.transparent,
                        boxShadow: value == entry.key
                            ? const [
                                BoxShadow(
                                  color: Color(0x14000000),
                                  offset: Offset(0, 1),
                                  blurRadius: 5,
                                ),
                              ]
                            : null,
                      ),
                      child: Material(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(9),
                        child: InkWell(
                          onTap: onChanged == null
                              ? null
                              : () => onChanged!(entry.key),
                          borderRadius: BorderRadius.circular(9),
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 38),
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 3,
                              vertical: 9,
                            ),
                            child: Text(
                              entry.value,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: value == entry.key
                                    ? colors.primary
                                    : colors.onSurface,
                                fontWeight: value == entry.key
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

String reasoningLabel(BuildContext context, String value) {
  final chinese = Localizations.localeOf(context).languageCode == 'zh';
  return switch (value) {
    'none' => chinese ? '无' : 'None',
    'minimal' => chinese ? '最低' : 'Minimal',
    'low' => chinese ? '低' : 'Low',
    'medium' => chinese ? '中' : 'Medium',
    'high' => chinese ? '高' : 'High',
    'xhigh' => chinese ? '极高' : 'Extra high',
    'max' => 'Max',
    'ultra' => 'Ultra',
    _ => value,
  };
}
