import 'dart:math' as math;
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'business/common.dart';

Future<void> savePreviewImage(
  String name,
  Uint8List bytes,
  bool Function() allowed,
) async {
  if (!allowed()) return;
  final support = await getApplicationSupportDirectory();
  final random = math.Random.secure();
  final key = List.generate(
    32,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final directory = Directory('${support.path}/downloads/$key');
  if (await directory.exists()) throw StateError('Image export already exists');
  final ready = await Directory('${directory.path}/ready')
      .create(recursive: true);
  try {
    final candidate = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    final safeName = {'', '.', '..'}.contains(candidate)
        ? 'image.png'
        : candidate;
    final file = File(
      '${ready.path}/${safeName.isEmpty ? 'image.png' : safeName}',
    );
    await file.writeAsBytes(bytes, flush: true);
    if (!allowed()) return;
    await const MethodChannel('dev.waken.bridge_mobile/files')
        .invokeMethod<bool>('save', {'path': file.path});
  } finally {
    await directory.delete(recursive: true);
  }
}

/// Shared image viewer controls and gestures, with native save/edit callbacks.
class BridgeImagePreview extends StatefulWidget {
  const BridgeImagePreview({
    super.key,
    required this.name,
    required this.image,
    required this.close,
    this.allowed = true,
    this.onEdit,
    this.loadFailed = false,
    this.onReuse,
    this.onSave,
    this.status = '',
  });
  final String name, status;
  final ImageProvider image;
  final bool allowed, loadFailed;
  final VoidCallback close;
  final VoidCallback? onEdit;
  final Future<void> Function()? onReuse, onSave;
  @override
  State<BridgeImagePreview> createState() => _BridgeImagePreviewState();
}

class _BridgeImagePreviewState extends State<BridgeImagePreview> {
  ImageStream? _stream;
  late final _listener = ImageStreamListener(
    (info, _) {
      if (mounted) {
        setState(
          () => _natural = Size(
            info.image.width.toDouble(),
            info.image.height.toDouble(),
          ),
        );
      }
    },
    onError: (Object error, StackTrace? stack) {
      if (mounted) setState(() => _failed = true);
    },
  );
  Size? _natural;
  double zoom = 1, _startZoom = 1;
  Offset pan = Offset.zero, _startPan = Offset.zero, _startFocus = Offset.zero;
  Size _viewport = Size.zero, _fitted = Size.zero;
  Offset? _doubleTap;
  bool _failed = false, busy = false;
  String error = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(BridgeImagePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image != widget.image) _resolve();
  }

  void _resolve() {
    _stream?.removeListener(_listener);
    _failed = false;
    _stream = widget.image.resolve(createLocalImageConfiguration(context))
      ..addListener(_listener);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  void _clamp() {
    final x = math.max(0.0, (_fitted.width * zoom - _viewport.width + 24) / 2);
    final y = math.max(
      0.0,
      (_fitted.height * zoom - _viewport.height + 24) / 2,
    );
    pan = Offset(pan.dx.clamp(-x, x), pan.dy.clamp(-y, y));
  }

  void _zoom(double next, [Offset focus = Offset.zero]) => setState(() {
    final value = next.clamp(1.0, 8.0);
    pan = focus - (focus - pan) * (value / zoom);
    zoom = value;
    _clamp();
  });
  Future<void> _action(Future<void> Function() callback) async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      await callback();
      if (mounted && widget.allowed) widget.close();
    } catch (e) {
      if (mounted) setState(() => error = businessError(context, e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width <= 640;
    final failed = _failed || widget.loadFailed;
    final ready = widget.allowed && _natural != null && !failed;
    final family = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    Widget button(
      String label,
      Widget child,
      VoidCallback? action, {
      double font = 16,
      double radius = 10,
      double minWidth = 44,
      double horizontal = 12,
      bool autofocus = false,
    }) => _ImagePreviewFocus(
      autofocus: autofocus,
      radius: radius,
      builder: (focus) => Opacity(
        opacity: action == null ? .4 : 1,
        child: Tooltip(
          message: label,
          child: TextButton(
            focusNode: focus,
            autofocus: autofocus,
            onPressed: action,
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              disabledForegroundColor: Colors.white,
              backgroundColor: const Color(0x12ffffff),
              minimumSize: Size(minWidth, 44),
              padding: EdgeInsets.symmetric(
                horizontal: horizontal,
                vertical: 8,
              ),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radius),
                side: const BorderSide(color: Color(0x30ffffff)),
              ),
              textStyle: TextStyle(
                fontFamily: family,
                fontSize: font,
                height: 1.5,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
    final message = !widget.allowed
        ? words(context, '图片不可用', 'Image unavailable')
        : error.isNotEmpty
        ? error
        : failed
        ? words(
            context,
            '图片加载失败，请关闭后重试。',
            'Could not load the image. Close and try again.',
          )
        : widget.status;
    return Dialog.fullscreen(
      key: const Key('image-preview-dialog'),
      backgroundColor: const Color(0xff15171b),
      child: SafeArea(
        child: DefaultTextStyle(
          style: TextStyle(
            fontFamily: family,
            fontSize: 14,
            height: 1.5,
            color: Colors.white,
          ),
          child: Column(
            children: [
              Container(
                padding: EdgeInsets.fromLTRB(12, 8, narrow ? 12 : 64, 8),
                decoration: const BoxDecoration(
                  border: Border(bottom: BorderSide(color: Color(0x20ffffff))),
                ),
                child: Row(
                  spacing: 12,
                  children: [
                    button(
                      MaterialLocalizations.of(context).closeButtonTooltip,
                      Text('× ${words(context, '关闭', 'Close')}'),
                      widget.close,
                      radius: 12,
                      minWidth: 72,
                      autofocus: true,
                    ),
                    Expanded(
                      child: Text(
                        widget.allowed ? widget.name : '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (widget.allowed && widget.onEdit != null)
                      button(
                        words(context, '编辑图片', 'Edit image'),
                        const Icon(Icons.edit_outlined, size: 20),
                        widget.onEdit,
                      ),
                    if (widget.allowed && widget.onReuse != null)
                      button(
                        words(context, '引用', 'Quote'),
                        Text(words(context, '引用', 'Quote')),
                        busy ? null : () => _action(widget.onReuse!),
                        font: 14,
                        radius: 12,
                      ),
                  ],
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, bounds) {
                    _viewport = bounds.biggest;
                    final natural = _natural ?? bounds.biggest;
                    final ratio = math.min(
                      1.0,
                      math.min(
                        math.max(1, _viewport.width - 24) / natural.width,
                        math.max(1, _viewport.height - 24) / natural.height,
                      ),
                    );
                    final fitted = natural * ratio;
                    if (_fitted != Size.zero && fitted != _fitted) {
                      pan = Offset(
                        pan.dx * fitted.width / _fitted.width,
                        pan.dy * fitted.height / _fitted.height,
                      );
                    }
                    _fitted = fitted;
                    _clamp();
                    return Listener(
                      onPointerSignal: (event) {
                        if (event is PointerScrollEvent && ready) {
                          GestureBinding.instance.pointerSignalResolver
                              .register(
                                event,
                                (_) => _zoom(
                                  zoom *
                                      math.exp(
                                        -event.scrollDelta.dy.clamp(
                                              -1000,
                                              1000,
                                            ) *
                                            .002,
                                      ),
                                  event.localPosition -
                                      _viewport.center(Offset.zero),
                                ),
                              );
                        }
                      },
                      child: GestureDetector(
                        key: const Key('image-preview-content'),
                        behavior: HitTestBehavior.opaque,
                        onDoubleTapDown: ready
                            ? (details) => _doubleTap = details.localPosition
                            : null,
                        onDoubleTap: ready
                            ? () => _zoom(
                                zoom == 1 ? 2 : 1,
                                (_doubleTap ?? _viewport.center(Offset.zero)) -
                                    _viewport.center(Offset.zero),
                              )
                            : null,
                        onScaleStart: ready
                            ? (details) {
                                _startZoom = zoom;
                                _startPan = pan;
                                _startFocus =
                                    details.localFocalPoint -
                                    _viewport.center(Offset.zero);
                              }
                            : null,
                        onScaleUpdate: ready
                            ? (details) => setState(() {
                                zoom = (_startZoom * details.scale).clamp(
                                  1.0,
                                  8.0,
                                );
                                final focus =
                                    details.localFocalPoint -
                                    _viewport.center(Offset.zero);
                                pan =
                                    focus -
                                    (_startFocus - _startPan) *
                                        (zoom / _startZoom);
                                _clamp();
                              })
                            : null,
                        child: ClipRect(
                          child: SizedBox.expand(
                            child: Center(
                              child: widget.allowed && !failed
                                  ? Transform.translate(
                                      offset: pan,
                                      child: Transform.scale(
                                        scale: zoom,
                                        child: Image(
                                          image: widget.image,
                                          width: fitted.width,
                                          height: fitted.height,
                                          fit: BoxFit.contain,
                                          semanticLabel: widget.name,
                                          errorBuilder: (_, _, _) =>
                                              const SizedBox.shrink(),
                                        ),
                                      ),
                                    )
                                  : const SizedBox.shrink(),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: Row(
                  spacing: narrow ? 4 : 8,
                  children: [
                    const Spacer(),
                    button(
                      words(context, '缩小图片', 'Zoom out'),
                      const Text('−'),
                      !ready || zoom <= 1 ? null : () => _zoom(zoom / 1.25),
                    ),
                    SizedBox(
                      width: narrow ? 36 : 52,
                      child: Text(
                        '${(zoom * 100).round()}%',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    button(
                      words(context, '放大图片', 'Zoom in'),
                      const Text('+'),
                      !ready || zoom >= 8 ? null : () => _zoom(zoom * 1.25),
                    ),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: math.max(
                          44,
                          MediaQuery.sizeOf(context).width -
                              (narrow ? 228 : 264),
                        ),
                      ),
                      child: button(
                        words(context, '适应屏幕', 'Fit to screen'),
                        Text(
                          words(context, '适应屏幕', 'Fit to screen'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        !ready || zoom == 1
                            ? null
                            : () => setState(() {
                                zoom = 1;
                                pan = Offset.zero;
                              }),
                        font: narrow ? 14 : 16,
                        horizontal: narrow ? 8 : 12,
                      ),
                    ),
                    if (widget.onSave != null && widget.allowed) ...[
                      const Spacer(),
                      button(
                        words(context, '保存到本地', 'Save locally'),
                        SvgPicture.string(
                          '<svg viewBox="0 0 24 24" fill="none" stroke="white" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3v12m-5-5 5 5 5-5M4 16v4h16v-4"/></svg>',
                          width: 20,
                          height: 20,
                        ),
                        busy ? null : () => _action(widget.onSave!),
                      ),
                    ] else
                      const Spacer(),
                  ],
                ),
              ),
              if (message.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                  child: message.isEmpty
                      ? const SizedBox.shrink()
                      : Text(
                          message,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Color(0xffd1d5db),
                            fontSize: 14,
                            height: 1.5,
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

class _ImagePreviewFocus extends StatefulWidget {
  const _ImagePreviewFocus({
    required this.autofocus,
    required this.radius,
    required this.builder,
  });
  final bool autofocus;
  final double radius;
  final Widget Function(FocusNode) builder;

  @override
  State<_ImagePreviewFocus> createState() => _ImagePreviewFocusState();
}

class _ImagePreviewFocusState extends State<_ImagePreviewFocus> {
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_changed);
    FocusManager.instance.addHighlightModeListener(_highlightChanged);
  }

  void _changed() => setState(() {});
  void _highlightChanged(FocusHighlightMode _) => _changed();

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_highlightChanged);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    foregroundPainter:
        _focus.hasFocus &&
            FocusManager.instance.highlightMode ==
                FocusHighlightMode.traditional
        ? _ImageFocusOutline(widget.radius)
        : null,
    child: widget.builder(_focus),
  );
}

class _ImageFocusOutline extends CustomPainter {
  const _ImageFocusOutline(this.radius);
  final double radius;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawRRect(
    RRect.fromRectAndRadius(
      (Offset.zero & size).inflate(4),
      Radius.circular(radius + 4),
    ),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = const Color(0xff8bb5ff),
  );
  @override
  bool shouldRepaint(_ImageFocusOutline oldDelegate) =>
      radius != oldDelegate.radius;
}
