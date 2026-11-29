import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

enum ViewportPanelObstacle { composer, clientNavigation }

/// UI-only geometry; coordinates never enter connection or task state.
class ViewportPanelGeometry extends ChangeNotifier {
  final viewportKey = GlobalKey();
  final _rects = <Object, (ViewportPanelObstacle, Rect)>{};
  bool _disposed = false;

  Iterable<Rect> obstacles({required bool narrow, required bool chat}) sync* {
    for (final entry in _rects.values) {
      if (entry.$1 == ViewportPanelObstacle.composer && chat ||
          entry.$1 == ViewportPanelObstacle.clientNavigation &&
              narrow &&
              !chat) {
        yield entry.$2;
      }
    }
  }

  void _report(Object owner, ViewportPanelObstacle kind, Rect? rect) {
    if (_disposed) return;
    if (rect == null) {
      if (_rects.remove(owner) == null) return;
    } else {
      if (_rects[owner] == (kind, rect)) return;
      _rects[owner] = (kind, rect);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _rects.clear();
    super.dispose();
  }
}

class ViewportPanelScope extends InheritedWidget {
  const ViewportPanelScope({
    super.key,
    required this.geometry,
    required super.child,
  });
  final ViewportPanelGeometry geometry;

  static ViewportPanelGeometry? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ViewportPanelScope>()
      ?.geometry;

  @override
  bool updateShouldNotify(ViewportPanelScope oldWidget) =>
      geometry != oldWidget.geometry;
}

class ViewportPanelAnchor extends StatelessWidget {
  const ViewportPanelAnchor({
    super.key,
    required this.kind,
    required this.child,
  });
  final ViewportPanelObstacle kind;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final geometry = ViewportPanelScope.maybeOf(context);
    return geometry == null
        ? child
        : _GeometryReporter(
            geometry: geometry,
            kind: kind,
            active: TickerMode.valuesOf(context).enabled,
            child: child,
          );
  }
}

class _GeometryReporter extends SingleChildRenderObjectWidget {
  const _GeometryReporter({
    required this.geometry,
    required this.kind,
    required this.active,
    required super.child,
  });
  final ViewportPanelGeometry geometry;
  final ViewportPanelObstacle kind;
  final bool active;

  @override
  _RenderGeometryReporter createRenderObject(BuildContext context) =>
      _RenderGeometryReporter(geometry, kind, active);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderGeometryReporter renderObject,
  ) => renderObject.update(geometry, kind, active);
}

class _RenderGeometryReporter extends RenderProxyBox {
  _RenderGeometryReporter(this._geometry, this._kind, this._active);
  ViewportPanelGeometry _geometry;
  ViewportPanelObstacle _kind;
  bool _active;
  bool _scheduled = false;
  final _owner = Object();

  void update(
    ViewportPanelGeometry geometry,
    ViewportPanelObstacle kind,
    bool active,
  ) {
    if (geometry != _geometry) {
      final previous = _geometry;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => previous._report(_owner, _kind, null),
      );
    }
    _geometry = geometry;
    _kind = kind;
    _active = active;
    _scheduleReport();
  }

  void _scheduleReport() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!attached || !_active || _geometry._disposed) {
        _geometry._report(_owner, _kind, null);
        return;
      }
      final viewport = _geometry.viewportKey.currentContext?.findRenderObject();
      Rect? rect;
      if (attached &&
          _active &&
          hasSize &&
          viewport is RenderBox &&
          viewport.attached &&
          viewport.hasSize) {
        final start = viewport.globalToLocal(localToGlobal(Offset.zero));
        final end = viewport.globalToLocal(
          localToGlobal(Offset(size.width, size.height)),
        );
        rect = Rect.fromPoints(start, end);
      }
      _geometry._report(_owner, _kind, rect);
    });
  }

  @override
  void performLayout() {
    super.performLayout();
    _scheduleReport();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    _scheduleReport();
  }

  @override
  void detach() {
    super.detach();
    _scheduleReport();
  }
}
