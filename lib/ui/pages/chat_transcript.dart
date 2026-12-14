import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

class ChatTranscript extends StatefulWidget {
  const ChatTranscript({
    super.key,
    required this.rowKeys,
    required this.rowBuilder,
    required this.oldest,
    this.onOlderEdge,
    this.newest,
    this.onSelectionChanged,
    this.onFollowingChanged,
    this.following,
    this.readingAnchor,
    this.headerHeight = 0,
    this.split = false,
  });

  final List<Key> rowKeys;
  final IndexedWidgetBuilder rowBuilder;
  final Widget oldest;
  final VoidCallback? onOlderEdge;
  final Widget? newest;
  final ValueChanged<SelectedContent?>? onSelectionChanged;
  final ValueChanged<bool>? onFollowingChanged;
  final bool? following;
  final Key? readingAnchor;
  final double headerHeight;
  final bool split;

  @override
  State<ChatTranscript> createState() => _ChatTranscriptState();
}

class _ChatTranscriptState extends State<ChatTranscript> {
  static const _olderEdgeDistance = 96.0;
  final _liveCenter = GlobalKey();
  final _historyCenter = GlobalKey();
  late final _scroll = _ChatScrollController(
    () {
      final sliver = _historyCenter.currentContext?.findRenderObject();
      return sliver is RenderSliver ? sliver.geometry?.scrollExtent : null;
    },
    () => _following,
    () => _anchorContentChanged,
    () => widget.headerHeight,
  );
  Key? _liveBoundary;
  bool _requestedOlder = false;
  double? _width;
  List<Key> _laidOutKeys = const [];
  int _laidOutBoundary = 0;
  bool _following = true;
  bool _anchorContentChanged = false;

  @override
  void initState() {
    super.initState();
    _following = widget.following ?? true;
  }

  @override
  void didUpdateWidget(covariant ChatTranscript oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.following != null && widget.following != oldWidget.following) {
      _following = widget.following!;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollUpdateNotification ||
        notification is ScrollEndNotification) {
      final following = notification.metrics.extentBefore < 2;
      if (_following != following) {
        _following = following;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            setState(() {});
            widget.onFollowingChanged?.call(_following);
          }
        });
      }
    }
    if (notification is ScrollStartNotification) _requestedOlder = false;
    final delta = switch (notification) {
      ScrollUpdateNotification(:final scrollDelta) => scrollDelta ?? 0,
      OverscrollNotification(:final overscroll) => overscroll,
      _ => 0,
    };
    if (delta > 0 &&
        !_requestedOlder &&
        widget.onOlderEdge != null &&
        _scroll.hasClients &&
        _scroll.position.userScrollDirection == ScrollDirection.reverse &&
        notification.metrics.extentAfter <= _olderEdgeDistance) {
      _requestedOlder = true;
      scheduleMicrotask(() {
        if (mounted) widget.onOlderEdge?.call();
      });
    }
    return false;
  }

  Iterable<(Key, double, RenderBox)> _laidOutRows() sync* {
    for (final (key, reversed) in [
      (_historyCenter, true),
      (_liveCenter, false),
    ]) {
      final padding = key.currentContext?.findRenderObject();
      if (padding is! RenderSliverPadding) continue;
      final sliver = padding.child;
      final viewport = RenderAbstractViewport.maybeOf(padding);
      if (sliver is! RenderSliverMultiBoxAdaptor || viewport is! RenderBox) {
        continue;
      }
      for (
        var row = sliver.firstChild;
        row != null;
        row = sliver.childAfter(row)
      ) {
        final index = sliver.indexOf(row);
        final offset = reversed
            ? _laidOutBoundary - 1 - index
            : _laidOutBoundary + index;
        if (offset < 0 || offset >= _laidOutKeys.length || !row.hasSize) {
          continue;
        }
        final origin = row.localToGlobal(Offset.zero, ancestor: viewport);
        if (origin.dy.isFinite) yield (_laidOutKeys[offset], origin.dy, row);
      }
    }
  }

  void _retainWidthAnchor(double newWidth) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    if (!position.haveDimensions ||
        position.isScrollingNotifier.value ||
        _following && (position.pixels - position.minScrollExtent).abs() < .5) {
      return;
    }
    (Key, double)? anchor;
    for (final (key, top, _) in _laidOutRows()) {
      if (key == widget.readingAnchor &&
          top >= 0 &&
          top < position.viewportDimension) {
        anchor = (key, top);
        break;
      }
      if (top < 0 || top >= position.viewportDimension) continue;
      if (anchor == null || top < anchor.$2) anchor = (key, top);
    }
    if (anchor == null) return;
    final (anchorKey, top) = anchor;
    final boundary = _liveBoundary;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _width != newWidth ||
          _liveBoundary != boundary ||
          !_scroll.hasClients ||
          !identical(position, _scroll.position) ||
          position.isScrollingNotifier.value) {
        return;
      }
      for (final (key, currentTop, row) in _laidOutRows()) {
        if (key != anchorKey) continue;
        final visibleTop = top.clamp(
          0.0,
          math.max(
            0.0,
            position.viewportDimension -
                (key == widget.readingAnchor ? 1 : row.size.height),
          ),
        );
        final offset = (position.pixels + visibleTop - currentTop).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((offset - position.pixels).abs() >= .5) position.jumpTo(offset);
        break;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final keys = widget.rowKeys;
    var boundary = _liveBoundary == null ? -1 : keys.indexOf(_liveBoundary!);
    if (boundary < 0) {
      _liveBoundary = keys.lastOrNull;
      boundary = keys.isEmpty ? 0 : keys.length - 1;
    }
    final liveCount = keys.length - boundary;
    final insets = MediaQuery.paddingOf(context);
    final content = SelectionArea(
      key: ValueKey(_liveBoundary),
      onSelectionChanged: widget.onSelectionChanged,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final horizontal =
                widget.split || MediaQuery.sizeOf(context).width <= 720
                ? 20.0
                : math.max(24.0, (constraints.maxWidth - 760) / 2);
            if (_width != null &&
                (_width != constraints.maxWidth ||
                    !_following && !listEquals(_laidOutKeys, keys))) {
              _retainWidthAnchor(constraints.maxWidth);
            }
            _width = constraints.maxWidth;
            final oldAnchor = _laidOutKeys.indexOf(
              widget.readingAnchor ?? const ValueKey('no-anchor'),
            );
            final newAnchor = keys.indexOf(
              widget.readingAnchor ?? const ValueKey('no-anchor'),
            );
            if (!_following &&
                oldAnchor >= 0 &&
                newAnchor >= 0 &&
                oldAnchor < _laidOutBoundary &&
                newAnchor < boundary &&
                !listEquals(
                  _laidOutKeys.sublist(oldAnchor, _laidOutBoundary),
                  keys.sublist(newAnchor, boundary),
                )) {
              _anchorContentChanged = true;
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => _anchorContentChanged = false,
              );
            }
            _laidOutKeys = keys;
            _laidOutBoundary = boundary;
            return CustomScrollView(
              key: const Key('chat-transcript'),
              reverse: true,
              center: _historyCenter,
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  key: _liveCenter,
                  padding: EdgeInsets.fromLTRB(
                    horizontal,
                    0,
                    horizontal,
                    insets.bottom +
                        (MediaQuery.sizeOf(context).height < 500
                            ? 4
                            : widget.split ||
                                  MediaQuery.sizeOf(context).width <= 720
                            ? 12
                            : 20),
                  ),
                  sliver: SliverList.builder(
                    itemCount: liveCount + (widget.newest == null ? 0 : 1),
                    findChildIndexCallback: (key) {
                      final index = keys.indexOf(key);
                      return index < boundary ? null : index - boundary;
                    },
                    itemBuilder: (context, index) => index == liveCount
                        ? widget.newest!
                        : widget.rowBuilder(context, boundary + index),
                  ),
                ),
                SliverPadding(
                  key: _historyCenter,
                  padding: EdgeInsets.fromLTRB(
                    horizontal,
                    insets.top +
                        (widget.split || MediaQuery.sizeOf(context).width <= 720
                            ? 28
                            : 36),
                    horizontal,
                    0,
                  ),
                  sliver: SliverList.builder(
                    itemCount: boundary + 1,
                    findChildIndexCallback: (key) {
                      final index = keys.indexOf(key);
                      return index < 0 || index >= boundary
                          ? null
                          : boundary - 1 - index;
                    },
                    itemBuilder: (context, index) => index == boundary
                        ? widget.oldest
                        : widget.rowBuilder(context, boundary - 1 - index),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        content,
        if (!_following)
          Positioned(
            right: MediaQuery.sizeOf(context).width <= 640 ? 16 : 22,
            bottom: 10,
            child: OutlinedButton(
              key: const Key('chat-return-latest'),
              style: OutlinedButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.surface,
                foregroundColor: Theme.of(context).colorScheme.primary,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                minimumSize: Size.zero,
                textStyle: TextStyle(
                  fontFamily: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.fontFamily,
                  fontSize: 12,
                  height: 1.2,
                ),
                elevation: 3,
                shadowColor: const Color(0x1818291d),
                shape: const StadiumBorder(),
              ),
              onPressed: () {
                setState(() => _following = true);
                widget.onFollowingChanged?.call(true);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && _scroll.hasClients) {
                    _scroll.jumpTo(_scroll.position.minScrollExtent);
                  }
                });
              },
              child: Text(
                Localizations.localeOf(context).languageCode == 'zh'
                    ? '回到最新'
                    : 'Back to latest',
              ),
            ),
          ),
      ],
    );
  }
}

class _ChatScrollController extends ScrollController {
  _ChatScrollController(
    this.historyExtent,
    this.following,
    this.anchorChanged,
    this.headerHeight,
  ) : super(keepScrollOffset: false);

  final double? Function() historyExtent;
  final bool Function() following;
  final bool Function() anchorChanged;
  final double Function() headerHeight;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _ChatScrollPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    historyExtent: historyExtent,
    following: following,
    anchorChanged: anchorChanged,
    headerHeight: headerHeight,
  );
}

class _ChatScrollPosition extends ScrollPositionWithSingleContext {
  _ChatScrollPosition({
    required super.physics,
    required super.context,
    required this.historyExtent,
    required this.following,
    required this.anchorChanged,
    required this.headerHeight,
    ScrollPosition? oldPosition,
  }) : super(keepScrollOffset: false, oldPosition: oldPosition) {
    if (oldPosition is _ChatScrollPosition) {
      _previousMaximum = oldPosition._previousMaximum;
      _previousViewport = oldPosition._previousViewport;
    }
  }

  final double? Function() historyExtent;
  final bool Function() following;
  final bool Function() anchorChanged;
  final double Function() headerHeight;
  double? _previousMaximum;
  double? _previousViewport;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final history = maxScrollExtent == 0 ? historyExtent() : null;
    // A short conversation starts below the header. Keep the reverse, centered
    // slivers for history/stream anchoring, but move their shared origin so that
    // fitting content does not leave a blank band above the first message.
    final topAligned = history == null ? null : history - viewportDimension;
    final minimum = topAligned == null
        ? minScrollExtent
        : math.min(minScrollExtent, topAligned);
    final maximum = topAligned == null
        ? maxScrollExtent
        : math.max(minimum, math.min(0.0, topAligned));
    final idle = !isScrollingNotifier.value;
    final previousViewport = _previousViewport;
    final viewportBottom = viewportDimension + headerHeight();
    final previousMaximum = _previousMaximum;
    final target = !idle
        ? pixels
        : anchorChanged() && previousMaximum != null
        ? (pixels + maximum - previousMaximum).clamp(minimum, maximum)
        // A lazy live row can change its estimated extent more than once.
        // Keep following the final edge until a user scroll disables following.
        : following()
        ? minimum
        : previousViewport != null && previousViewport != viewportBottom
        ? (pixels + previousViewport - viewportBottom).clamp(minimum, maximum)
        : pixels;
    _previousMaximum = maximum;
    _previousViewport = viewportBottom;
    final moved = (target - pixels).abs() >= .01;
    if (moved) correctPixels(target);
    final accepted = super.applyContentDimensions(minimum, maximum);
    return accepted && !moved;
  }
}
