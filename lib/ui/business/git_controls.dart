import 'package:flutter/material.dart';

import 'appearance_settings.dart';
import 'common.dart';

class GitActionButton extends StatelessWidget {
  const GitActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.primary = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final bool primary;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appearance = ChatAppearanceScope.of(context);
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        backgroundColor: primary
            ? appearance.actionAccent
            : colors.surfaceContainerLow,
        foregroundColor: primary ? appearance.actionInk : colors.onSurface,
        disabledForegroundColor: colors.onSurfaceVariant.withValues(alpha: .45),
        minimumSize: Size(0, MediaQuery.sizeOf(context).width <= 720 ? 40 : 36),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        side: BorderSide(
          color: primary ? appearance.actionAccent : colors.outlineVariant,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: TextStyle(
          fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
          fontWeight: primary ? FontWeight.w600 : FontWeight.w400,
          fontSize: 12,
          letterSpacing: 0,
          height: 1.25,
        ),
      ),
      child: Text(label),
    );
  }
}

class GitChangeRow extends StatelessWidget {
  const GitChangeRow({
    super.key,
    required this.entry,
    required this.section,
    required this.onOpen,
    required this.onStage,
    this.selected = false,
  });
  final Json entry;
  final String section;
  final VoidCallback? onOpen, onStage;
  final bool selected;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final folder = entry['directory'] == true;
    final code = section == 'conflict'
        ? 'U'
        : section == 'untracked'
        ? '?'
        : textValue(entry[section == 'staged' ? 'index' : 'worktree']);
    final narrow = MediaQuery.sizeOf(context).width <= 720;
    return Row(
      children: [
        Expanded(
          child: Material(
            color: selected ? colors.primaryContainer : Colors.transparent,
            child: InkWell(
              onTap: onOpen,
              child: Container(
                constraints: BoxConstraints(minHeight: narrow ? 44 : 48),
                padding: EdgeInsets.symmetric(
                  horizontal: narrow ? 12 : 16,
                  vertical: narrow ? 8 : 10,
                ),
                decoration: selected
                    ? BoxDecoration(
                        border: Border(
                          left: BorderSide(color: colors.primary, width: 3),
                        ),
                      )
                    : null,
                child: Row(
                  spacing: 10,
                  children: [
                    Container(
                      width: 24,
                      height: 24,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        code,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: switch (code) {
                            'A' || '?' => const Color(0xff26784e),
                            'D' || 'U' => const Color(0xffbc4545),
                            'M' => const Color(0xffa27318),
                            _ => colors.onSurfaceVariant,
                          },
                        ),
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 4,
                        children: [
                          Text(
                            textValue(entry['path']),
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              height: 1.25,
                              letterSpacing: 0,
                            ),
                          ),
                          if (folder || entry['oldPath'] != null)
                            Text(
                              folder
                                  ? "${entry['count']} · ${words(context, '展开未跟踪目录', 'Expand untracked directory')}"
                                  : '${words(context, '原路径：', 'Original path: ')}${entry['oldPath']}',
                              style: TextStyle(
                                fontSize: 11,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: SizedBox(
            height: 44,
            width: folder ? null : 40,
            child: Tooltip(
              message: words(
                context,
                folder
                    ? '展开未跟踪目录'
                    : section == 'staged'
                    ? '取消暂存'
                    : '暂存',
                folder
                    ? 'Expand untracked folder'
                    : section == 'staged'
                    ? 'Unstage'
                    : 'Stage',
              ),
              child: TextButton(
                onPressed: folder ? onOpen : onStage,
                style: TextButton.styleFrom(
                  minimumSize: const Size(40, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  foregroundColor: colors.onSurfaceVariant,
                  textStyle: TextStyle(fontSize: folder ? 12 : 22),
                ),
                child: folder
                    ? Text(words(context, '展开', 'Expand'))
                    : Icon(
                        section == 'staged' ? Icons.remove : Icons.add,
                        size: 22,
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The final primary action takes the remaining inline space. On narrow or
/// enlarged layouts the same rows wrap without squeezing the button labels.
class GitActionBar extends StatelessWidget {
  const GitActionBar({super.key, required this.children, this.primaryIndex});
  final List<Widget> children;
  final int? primaryIndex;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final narrow = MediaQuery.sizeOf(context).width <= 720;
      final spacing = narrow ? 6.0 : 8.0;
      final theme = Theme.of(context);
      final widths = children.map((child) {
        final button = child as GitActionButton;
        final painter = TextPainter(
          text: TextSpan(
            text: button.label,
            style: TextStyle(
              fontFamily: theme.textTheme.bodyMedium?.fontFamily,
              fontSize: 12,
              fontWeight: button.primary ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        return painter.width + 22;
      }).toList();
      final rows = <List<int>>[[]];
      var width = 0.0;
      for (var i = 0; i < children.length; i++) {
        if (rows.last.isNotEmpty &&
            width + spacing + widths[i] > constraints.maxWidth) {
          rows.add([]);
          width = 0;
        }
        width += (rows.last.isEmpty ? 0 : spacing) + widths[i];
        rows.last.add(i);
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: spacing,
        children: [
          for (final row in rows)
            Row(
              spacing: spacing,
              children: [
                for (final i in row) ...[
                  if (i == primaryIndex) const Spacer(),
                  Flexible(flex: 0, child: children[i]),
                ],
              ],
            ),
        ],
      );
    },
  );
}
