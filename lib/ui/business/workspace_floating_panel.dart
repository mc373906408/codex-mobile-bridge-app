import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import 'common.dart';

class WorkspaceWindowState {
  Rect? rect;
  bool maximized = false;
}

/// Lives inside a tool's bounds; it does not block the chat or tab strip.
class WorkspaceFloatingPanel extends StatefulWidget {
  const WorkspaceFloatingPanel({
    super.key,
    required this.title,
    required this.window,
    required this.close,
    required this.child,
  });
  final String title;
  final WorkspaceWindowState window;
  final VoidCallback close;
  final Widget child;
  @override
  State<WorkspaceFloatingPanel> createState() => _WorkspaceFloatingPanelState();
}

class _WorkspaceFloatingPanelState extends State<WorkspaceFloatingPanel> {
  Rect? _dragRect;
  Offset? _dragOrigin;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final window = widget.window;
      final width = math.max(0.0, bounds.maxWidth - 12);
      final space = math.max(0.0, bounds.maxHeight - 12);
      final minimum = math.min(280.0, space);
      final height = window.maximized
          ? space
          : (window.rect?.height ?? math.max(minimum, bounds.maxHeight * .72))
                .clamp(minimum, space)
                .toDouble();
      final top = window.maximized
          ? 6.0
          : (window.rect?.top ?? bounds.maxHeight * .25)
                .clamp(6.0, math.max(6.0, bounds.maxHeight - height - 6))
                .toDouble();
      void adjust(bool upper, double dy, {Rect? start}) {
        if (window.maximized) return;
        final originTop = start?.top ?? top;
        final originHeight = start?.height ?? height;
        setState(() {
          if (upper) {
            final y = (originTop + dy).clamp(
              6.0,
              originTop + originHeight - minimum,
            );
            window.rect = Rect.fromLTWH(
              6,
              y,
              width,
              originTop + originHeight - y,
            );
          } else {
            window.rect = Rect.fromLTWH(
              6,
              originTop,
              width,
              (originHeight + dy).clamp(
                minimum,
                bounds.maxHeight - 6 - originTop,
              ),
            );
          }
        });
      }

      final colors = Theme.of(context).colorScheme;
      Widget grip(bool upper, Widget child) => Semantics(
        label: upper
            ? words(
                context,
                '调整上边缘高度；上下方向键调整',
                'Resize from top; use Up and Down arrows',
              )
            : words(
                context,
                '调整下边缘高度；上下方向键调整',
                'Resize from bottom; use Up and Down arrows',
              ),
        child: Focus(
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent) return KeyEventResult.ignored;
            if (event.logicalKey == LogicalKeyboardKey.escape) {
              widget.close();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowUp ||
                event.logicalKey == LogicalKeyboardKey.arrowDown) {
              adjust(
                upper,
                event.logicalKey == LogicalKeyboardKey.arrowUp ? -16 : 16,
              );
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: GestureDetector(
            dragStartBehavior: DragStartBehavior.down,
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: (event) {
              _dragRect = Rect.fromLTWH(6, top, width, height);
              _dragOrigin = event.globalPosition;
            },
            onVerticalDragUpdate: (event) => adjust(
              upper,
              event.globalPosition.dy -
                  (_dragOrigin?.dy ?? event.globalPosition.dy),
              start: _dragRect,
            ),
            child: child,
          ),
        ),
      );
      Widget handle() => Container(
        width: 18,
        height: 7,
        decoration: BoxDecoration(
          border: Border.symmetric(
            horizontal: BorderSide(
              color: colors.onSurfaceVariant.withValues(alpha: .65),
              width: 2,
            ),
          ),
        ),
      );
      Widget button(String label, String glyph, VoidCallback action) => Tooltip(
        message: label,
        child: TextButton(
          onPressed: action,
          style: TextButton.styleFrom(
            minimumSize: const Size(40, 40),
            maximumSize: const Size(40, 40),
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: colors.onSurfaceVariant,
            textStyle: TextStyle(
              fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
              fontSize: 20,
            ),
          ),
          child: glyph == '↺'
              ? const Icon(Icons.restart_alt, size: 20)
              : Text(glyph),
        ),
      );
      return Stack(
        children: [
          Positioned(
            left: 6,
            top: top,
            width: width,
            height: height,
            child: Semantics(
              label: widget.title,
              container: true,
              child: Container(
                key: const Key('workspace-floating-window'),
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: colors.outlineVariant),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x33000000),
                      offset: Offset(0, 12),
                      blurRadius: 40,
                    ),
                  ],
                ),
                child: Padding(
                  padding: const EdgeInsets.all(1),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerLow,
                          border: Border(
                            bottom: BorderSide(color: colors.outlineVariant),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(6, 4, 6, 5),
                          child: Row(
                            spacing: 2,
                            children: [
                              Expanded(
                                child: grip(
                                  true,
                                  Container(
                                    key: const Key('workspace-window-top'),
                                    height: 40,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                    child: Row(
                                      spacing: 10,
                                      children: [
                                        handle(),
                                        Expanded(
                                          child: Text(
                                            widget.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              height: 14 / 12,
                                              fontWeight: FontWeight.w600,
                                              letterSpacing: 0,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              button(
                                words(context, '恢复默认高度', 'Reset height'),
                                '↺',
                                () => setState(() {
                                  window.rect = null;
                                  window.maximized = false;
                                }),
                              ),
                              button(
                                words(
                                  context,
                                  window.maximized ? '还原高度' : '展开至完整高度',
                                  window.maximized
                                      ? 'Restore height'
                                      : 'Expand to full height',
                                ),
                                window.maximized ? '❐' : '□',
                                () => setState(
                                  () => window.maximized = !window.maximized,
                                ),
                              ),
                              button(
                                words(context, '关闭详情', 'Close details'),
                                '×',
                                widget.close,
                              ),
                            ],
                          ),
                        ),
                      ),
                      Expanded(child: widget.child),
                      if (!window.maximized)
                        grip(
                          false,
                          Container(
                            key: const Key('workspace-window-bottom'),
                            height: 36,
                            decoration: BoxDecoration(
                              color: colors.surfaceContainerLow,
                              border: Border(
                                top: BorderSide(color: colors.outlineVariant),
                              ),
                            ),
                            child: Center(child: handle()),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}
