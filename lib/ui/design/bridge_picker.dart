import 'package:flutter/material.dart';

import 'composer_icon.dart';

/// Shared geometry from the Bridge mobile picker. Individual forms retain their
/// actions; settings can opt into scrolling the entire dialog like the reference.
class BridgePicker extends StatelessWidget {
  const BridgePicker({
    super.key,
    required this.title,
    required this.child,
    this.subtitle,
    this.actions = const [],
    this.headerActions = const [],
    this.onClose,
    this.closeKey,
    this.closeTooltip,
    this.closeIcon,
    this.closeEnabled = true,
    this.width = 480,
    this.padding,
    this.scrollWhole = false,
    this.closeButtonSize,
    this.headerSpacing = 12,
    this.actionsSpacing = 14,
    this.maxHeight,
    this.insetPadding,
  });
  final String title;
  final String? subtitle;
  final Widget child;
  final List<Widget> actions;
  final List<Widget> headerActions;
  final VoidCallback? onClose;
  final Key? closeKey;
  final String? closeTooltip;
  final Widget? closeIcon;
  final bool closeEnabled;
  final double width;
  final double? padding;
  final bool scrollWhole;
  final Size? closeButtonSize;
  final double headerSpacing;
  final double actionsSpacing;
  final double? maxHeight;
  final EdgeInsets? insetPadding;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final colors = Theme.of(context).colorScheme;
    final inset = padding ?? (size.width <= 720 ? 20.0 : 22.0);
    Widget scroll(Widget child) =>
        scrollWhole ? SingleChildScrollView(child: child) : child;
    return Dialog(
      clipBehavior: Clip.antiAlias,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      insetPadding:
          insetPadding ??
          const EdgeInsets.symmetric(horizontal: 17, vertical: 18),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: width,
          maxHeight: maxHeight ?? size.height * (size.width <= 720 ? .9 : .85),
        ),
        child: scroll(
          Padding(
            padding: EdgeInsets.all(inset + 1),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    ...headerActions,
                    IconButton(
                      key: closeKey,
                      style: IconButton.styleFrom(
                        minimumSize: closeButtonSize ?? const Size(36, 41),
                        maximumSize: closeButtonSize ?? const Size(36, 41),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: closeEnabled
                          ? onClose ?? () => Navigator.pop(context)
                          : null,
                      tooltip:
                          closeTooltip ??
                          MaterialLocalizations.of(context).closeButtonTooltip,
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      padding: const EdgeInsets.all(6),
                      icon:
                          closeIcon ??
                          const ComposerIcon(Icons.close, size: 20),
                    ),
                  ],
                ),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 18),
                    child: Text(
                      subtitle!,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.6,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  SizedBox(height: headerSpacing),
                if (scrollWhole)
                  child
                else
                  Flexible(child: SingleChildScrollView(child: child)),
                if (actions.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(top: actionsSpacing),
                    child: OverflowBar(
                      alignment: MainAxisAlignment.end,
                      spacing: 10,
                      overflowSpacing: 8,
                      children: actions,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class BridgeField extends StatelessWidget {
  const BridgeField({super.key, required this.label, required this.child});
  final String label;
  final Widget child;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(label, style: const TextStyle(fontSize: 13)),
      const SizedBox(height: 8),
      child,
    ],
  );
}

InputDecoration bridgeFieldDecoration(
  BuildContext context, {
  String? hint,
  bool compact = false,
}) => InputDecoration(
  hintText: hint,
  counterText: '',
  isDense: true,
  fillColor: Theme.of(context).colorScheme.surface,
  contentPadding: EdgeInsets.symmetric(
    horizontal: 12,
    vertical: compact ? 0 : 12,
  ),
);
