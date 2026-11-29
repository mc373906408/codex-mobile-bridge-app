import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../data/bridge_repository.dart';
import '../../viewmodels/bridge_view_model.dart';
import '../provider_name.dart';

/// Local archives use the same gesture without changing the online selection.
class LocalClientNavigation {
  const LocalClientNavigation({
    required this.scope,
    required this.enabled,
    required this.clients,
    required this.provider,
    required this.entry,
    required this.select,
    required this.titles,
  });
  final Object scope;
  final bool enabled;
  final List<ClientInfo> clients;
  final Provider? provider;
  final String entry;
  final ValueChanged<ClientInfo> select;
  final List<String> Function(ClientInfo) titles;
}

/// Dragging only uses already-painted pixels or passively cached titles. It
/// never starts a request or makes the preview interactive.
class ClientListSwipe extends StatefulWidget {
  const ClientListSwipe({
    super.key,
    required this.model,
    required this.child,
    this.local,
  });
  final BridgeViewModel model;
  final Widget child;
  final LocalClientNavigation? local;

  @override
  State<ClientListSwipe> createState() => _ClientListSwipeState();
}

class _ClientListSwipeState extends State<ClientListSwipe>
    with SingleTickerProviderStateMixin {
  final _paint = GlobalKey();
  final _previews = <String, ui.Image>{};
  late final _animation = AnimationController(vsync: this)
    ..addListener(() {
      if (mounted) setState(() {});
    });
  Object? _scope;
  String? _active;
  double _offset = 0, _from = 0, _to = 0;
  ClientInfo? _next;
  bool _dragging = false;
  Timer? _clickTimer;
  bool _suppressClick = false;
  int _gesture = 0;

  BridgeViewModel get model => widget.model;
  List<ClientInfo> get clients => (widget.local?.clients ?? model.clients)
      .where((client) => client.enabled)
      .toList();
  Provider? get provider => widget.local?.provider ?? model.provider;
  String get entry => widget.local?.entry ?? model.entry;
  bool get enabled =>
      model.foreground &&
      (widget.local?.enabled ??
          (model.authenticated && !model.busy && model.selected == null)) &&
      model.clientNavigationPreference('swipe') &&
      clients.length > 1 &&
      ModalRoute.isCurrentOf(context) != false;

  void _clearPreviews() {
    for (final image in _previews.values) {
      image.dispose();
    }
    _previews.clear();
  }

  void _cancel() {
    ++_gesture;
    _animation.stop();
    _dragging = false;
    _offset = 0;
    _next = null;
  }

  @override
  void dispose() {
    _clickTimer?.cancel();
    _animation.dispose();
    _clearPreviews();
    super.dispose();
  }

  Future<void> _remember() async {
    final source = _paint.currentContext?.findRenderObject();
    final scope = _scope, active = _active;
    if (source is! RenderRepaintBoundary || active == null) return;
    try {
      final image = await source.toImage(
        pixelRatio: math.min(2, MediaQuery.devicePixelRatioOf(context)),
      );
      if (!mounted || scope != _scope || active != _active || !enabled) {
        image.dispose();
        return;
      }
      _previews.remove(active)?.dispose();
      _previews[active] = image;
      while (_previews.length > 6) {
        _previews.remove(_previews.keys.first)?.dispose();
      }
    } catch (_) {
      // A frame still being painted has no preview; switching remains usable.
    }
  }

  void _move(double dx, double width) {
    if (!enabled) {
      setState(_cancel);
      return;
    }
    final index = clients.indexWhere(
      (client) => client.provider == provider && client.entry == entry,
    );
    final next = index + (dx < 0 ? 1 : -1);
    setState(() {
      _dragging = true;
      _next = index >= 0 && next >= 0 && next < clients.length
          ? clients[next]
          : null;
      _offset = _next == null
          ? dx.sign * math.min(52, dx.abs() * .22)
          : dx.clamp(-width, width);
    });
  }

  Future<void> _finish(double dx, double width) async {
    if (!enabled || !_dragging) {
      setState(_cancel);
      return;
    }
    final target = dx.abs() >= 60 ? _next : null;
    _suppressClick = true;
    _clickTimer?.cancel();
    _clickTimer = Timer(const Duration(milliseconds: 400), () {
      if (mounted) setState(() => _suppressClick = false);
    });
    final scope = _scope, active = _active, generation = ++_gesture;
    _from = _offset;
    _to = target == null ? 0 : dx.sign * width;
    _animation.duration = Duration(milliseconds: target == null ? 180 : 210);
    if (!MediaQuery.disableAnimationsOf(context)) {
      try {
        await _animation.forward(from: 0).orCancel;
      } on TickerCanceled {
        return;
      }
    }
    if (!mounted || generation != _gesture) return;
    final commit = enabled && scope == _scope && active == _active;
    setState(_cancel);
    if (commit && target != null) {
      if (widget.local case final local?) {
        local.select(target);
      } else {
        unawaited(model.selectClient(target));
      }
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scope = (
        widget.local?.scope,
        model.connectionGeneration,
        model.listPreviewGeneration,
        model.authenticated,
        model.foreground,
        Localizations.localeOf(context),
        Theme.of(context).brightness,
        MediaQuery.textScalerOf(context),
        constraints.biggest,
      );
      final active = '${provider?.name}/$entry';
      if (_scope != scope) {
        _cancel();
        _clearPreviews();
        _scope = scope;
      } else if (_active != active || !enabled) {
        _cancel();
      }
      _active = active;
      final width = constraints.maxWidth;
      final offset = _animation.isAnimating
          ? _from +
                (_to - _from) *
                    const Cubic(.22, .7, .22, 1).transform(_animation.value)
          : _offset;
      final next = _next;
      final image = next == null
          ? null
          : _previews['${next.provider.name}/${next.entry}'];
      return RawGestureDetector(
        key: const Key('client-list-swipe'),
        behavior: HitTestBehavior.translucent,
        gestures: {
          _ClientSwipeRecognizer:
              GestureRecognizerFactoryWithHandlers<_ClientSwipeRecognizer>(
                _ClientSwipeRecognizer.new,
                (recognizer) {
                  recognizer.allowed = (event) =>
                      enabled &&
                      event.position.dx >= 28 &&
                      event.position.dx <=
                          MediaQuery.sizeOf(context).width - 28;
                  recognizer.begin = () {
                    setState(_cancel);
                    unawaited(_remember());
                  };
                  recognizer.move = (dx) => _move(dx, width);
                  recognizer.finish = (dx) => unawaited(_finish(dx, width));
                  recognizer.cancel = () {
                    if (mounted) setState(_cancel);
                  };
                },
              ),
        },
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Transform.translate(
                offset: Offset(offset, 0),
                child: IgnorePointer(
                  ignoring: _dragging || _suppressClick,
                  child: RepaintBoundary(key: _paint, child: widget.child),
                ),
              ),
              if (_dragging && next != null)
                Transform.translate(
                  offset: Offset(offset + (_offset < 0 ? width : -width), 0),
                  child: ExcludeSemantics(
                    child: IgnorePointer(
                      child: ColoredBox(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerLow,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 10,
                              ),
                              child: Row(
                                spacing: 8,
                                children: [
                                  Image.asset(
                                    'assets/client-icons/${next.provider.name}.png',
                                    width: 23,
                                    height: 23,
                                  ),
                                  Flexible(
                                    child: Text(
                                      next.name.isEmpty
                                          ? providerName(next.provider)
                                          : next.name,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (image != null)
                              Expanded(
                                child: ClipRect(
                                  child: OverflowBox(
                                    alignment: Alignment.topCenter,
                                    maxHeight: constraints.maxHeight,
                                    child: RawImage(
                                      image: image,
                                      width: width,
                                      height: constraints.maxHeight,
                                      fit: BoxFit.fill,
                                    ),
                                  ),
                                ),
                              ),
                            if (image == null)
                              Expanded(
                                child: ListView(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                  physics: const NeverScrollableScrollPhysics(),
                                  children: [
                                    for (final title
                                        in (widget.local?.titles(next) ??
                                            model.clientListPreviewTitles(
                                              next,
                                            )))
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 14,
                                        ),
                                        child: Text(
                                          title.isEmpty
                                              ? (Localizations.localeOf(context)
                                                            .languageCode ==
                                                        'zh'
                                                    ? '新会话'
                                                    : 'New chat')
                                              : title,
                                          style: const TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                          ),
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
            ],
          ),
        ),
      );
    },
  );
}

class _ClientSwipeRecognizer extends OneSequenceGestureRecognizer {
  _ClientSwipeRecognizer() : super(supportedDevices: {PointerDeviceKind.touch});
  late bool Function(PointerDownEvent) allowed;
  late VoidCallback begin, cancel;
  late ValueChanged<double> move, finish;
  int? _pointer;
  Offset _origin = Offset.zero;
  bool _horizontal = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_pointer != null || !allowed(event)) {
      resolve(GestureDisposition.rejected);
      if (_pointer != null) stopTrackingPointer(_pointer!);
      _pointer = null;
      cancel();
      return;
    }
    startTrackingPointer(event.pointer, event.transform);
    _pointer = event.pointer;
    _origin = event.position;
    _horizontal = false;
    begin();
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    final delta = event.position - _origin;
    if (event is PointerMoveEvent) {
      if (!_horizontal) {
        if (delta.dy.abs() > 10 && delta.dy.abs() >= delta.dx.abs() / 1.5) {
          resolve(GestureDisposition.rejected);
          return;
        }
        if (delta.dx.abs() <= 12 || delta.dx.abs() <= delta.dy.abs() * 1.5) {
          return;
        }
        _horizontal = true;
        resolve(GestureDisposition.accepted);
      }
      move(delta.dx);
    } else if (event is PointerUpEvent) {
      if (_horizontal) {
        finish(delta.dx);
      } else {
        resolve(GestureDisposition.rejected);
      }
      stopTrackingPointer(event.pointer);
      _pointer = null;
    } else if (event is PointerCancelEvent) {
      resolve(GestureDisposition.rejected);
      cancel();
      stopTrackingPointer(event.pointer);
      _pointer = null;
    }
  }

  @override
  void rejectGesture(int pointer) {
    if (pointer != _pointer) return;
    stopTrackingPointer(pointer);
    _pointer = null;
    cancel();
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}
  @override
  String get debugDescription => 'client list swipe';
}
