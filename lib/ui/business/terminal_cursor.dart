import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:xterm/xterm.dart';

/// xterm's native view outlines an unfocused caret. The Bridge terminal keeps
/// a solid caret when the draft field owns focus, without opening a keyboard.
class TerminalCursorOverlay extends SingleChildRenderObjectWidget {
  const TerminalCursorOverlay({
    super.key,
    required this.viewKey,
    required this.terminal,
    required this.focus,
    required this.scroll,
    required this.enabled,
    required this.color,
    required super.child,
  });
  final GlobalKey<TerminalViewState> viewKey;
  final Terminal terminal;
  final FocusNode focus;
  final ScrollController scroll;
  final bool enabled;
  final Color color;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderTerminalCursor(viewKey, terminal, focus, scroll, enabled, color);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderTerminalCursor renderObject,
  ) {
    renderObject
      ..enabled = enabled
      ..color = color
      ..markNeedsPaint();
  }
}

class RenderTerminalCursor extends RenderProxyBox {
  RenderTerminalCursor(
    this.viewKey,
    this.terminal,
    this.focus,
    this.scroll,
    this.enabled,
    this.color,
  );
  final GlobalKey<TerminalViewState> viewKey;
  final Terminal terminal;
  final FocusNode focus;
  final ScrollController scroll;
  bool enabled;
  Color color;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    terminal.addListener(markNeedsPaint);
    focus.addListener(markNeedsPaint);
    scroll.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    terminal.removeListener(markNeedsPaint);
    focus.removeListener(markNeedsPaint);
    scroll.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (!enabled || focus.hasFocus || !terminal.cursorVisibleMode) return;
    final view = viewKey.currentState;
    if (view == null) return;
    final caret = view.globalCursorRect;
    final rect = (globalToLocal(caret.topLeft) & caret.size).intersect(
      Offset.zero & size,
    );
    if (rect.isEmpty) return;
    context.canvas.drawRect(rect.shift(offset), Paint()..color = color);
  }
}
