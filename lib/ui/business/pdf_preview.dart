import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import 'common.dart';

bool pdfPreviewAllowed(int? size, int? clickDownloadMiB) =>
    size != null &&
    size >= 0 &&
    clickDownloadMiB != null &&
    clickDownloadMiB > 0 &&
    size <= math.min(20, clickDownloadMiB) * 1024 * 1024;

class WorkspacePdfPreview extends StatefulWidget {
  const WorkspacePdfPreview({
    super.key,
    required this.size,
    required this.clickDownloadMiB,
    required this.load,
  });
  final int? size, clickDownloadMiB;
  final Future<File> Function(bool Function() active) load;
  @override
  State<WorkspacePdfPreview> createState() => WorkspacePdfPreviewState();
}

class WorkspacePdfPreviewState extends State<WorkspacePdfPreview> {
  final controller = PdfViewerController();
  File? _file;
  Object? _error;
  bool _ready = false, _updateScheduled = false;

  @override
  void initState() {
    super.initState();
    controller.addListener(_changed);
    if (pdfPreviewAllowed(widget.size, widget.clickDownloadMiB)) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    try {
      final file = await widget.load(() => mounted);
      if (mounted) setState(() => _file = file);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  void _changed() {
    if (_updateScheduled || !mounted) return;
    _updateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateScheduled = false;
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    controller.removeListener(_changed);
    super.dispose();
  }

  String errorText(Object? error) => error is PdfPasswordException
      ? words(
          context,
          '此 PDF 已加密，请下载后使用其他应用打开。',
          'This PDF is encrypted. Download it and open it in another app.',
        )
      : error is PdfException && error.errorCode == 3
      ? words(
          context,
          'PDF 文件已损坏或格式无效，请下载后检查。',
          'This PDF is damaged or invalid. Download it to inspect the file.',
        )
      : words(
          context,
          'PDF 预览失败，请下载后使用其他应用打开。',
          'PDF preview failed. Download it and open it in another app.',
        );

  Widget status(String text, {bool error = false}) => Align(
    alignment: Alignment.topLeft,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          height: 1.5,
          color: error
              ? Theme.of(context).colorScheme.error
              : Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    ),
  );

  void _step(int delta) {
    if (!_ready) return;
    final page = ((controller.pageNumber ?? 1) + delta).clamp(
      1,
      controller.pageCount,
    );
    final top = controller.layout.pageLayouts[page - 1].top - 16;
    unawaited(
      controller.goTo(
        controller.calcMatrixFor(
          Offset(
            controller.centerPosition.dx,
            top + controller.viewSize.height / (2 * controller.currentZoom),
          ),
        ),
        duration: Duration.zero,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final allowed = pdfPreviewAllowed(widget.size, widget.clickDownloadMiB);
    final zoom = _ready ? controller.currentZoom : 1.0;
    return Column(
      children: [
        Container(
          key: const Key('pdf-preview-toolbar'),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: colors.outlineVariant)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 48,
                child: Text(
                  _ready
                      ? '${controller.pageNumber ?? 1} / ${controller.pageCount}'
                      : '',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12, height: 1.25),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 48,
                child: Text(
                  '${(zoom * 100).round()}%',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12, height: 1.25),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: !allowed
              ? status(
                  words(
                    context,
                    'PDF 超过在线预览或当前下载限额，请下载后打开。',
                    'This PDF exceeds the preview or current download limit. Download it to open it.',
                  ),
                  error: true,
                )
              : _error != null
              ? status(errorText(_error), error: true)
              : _file == null
              ? status(words(context, '正在打开 PDF…', 'Opening PDF…'))
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final width = math.max(1.0, constraints.maxWidth - 32);
                    return Focus(
                      onKeyEvent: (_, event) {
                        if (!_ready || event is! KeyDownEvent) {
                          return KeyEventResult.ignored;
                        }
                        final key = event.logicalKey;
                        if (key == LogicalKeyboardKey.pageDown ||
                            key == LogicalKeyboardKey.arrowRight) {
                          _step(1);
                        } else if (key == LogicalKeyboardKey.pageUp ||
                            key == LogicalKeyboardKey.arrowLeft) {
                          _step(-1);
                        } else if (key == LogicalKeyboardKey.minus ||
                            key == LogicalKeyboardKey.equal ||
                            key == LogicalKeyboardKey.add) {
                          unawaited(
                            controller.setZoom(
                              controller.centerPosition,
                              (zoom +
                                      (key == LogicalKeyboardKey.minus
                                          ? -.25
                                          : .25))
                                  .clamp(.5, 2),
                              duration: Duration.zero,
                            ),
                          );
                        } else {
                          return KeyEventResult.ignored;
                        }
                        return KeyEventResult.handled;
                      },
                      child: PdfViewer.file(
                        _file!.path,
                        controller: controller,
                        params: PdfViewerParams(
                          margin: 16,
                          backgroundColor: Theme.of(context)
                              .scaffoldBackgroundColor,
                          enableKeyboardNavigation: false,
                          maxImageBytesCachedOnMemory: 12 * 1024 * 1024 * 4,
                          pageDropShadow: const BoxShadow(
                            color: Color(0x22000000),
                            blurRadius: 12,
                            offset: Offset(0, 2),
                          ),
                          sizeDelegateProvider: const _PdfSizeProvider(),
                          layoutPages: (pages, _) {
                            var top = 16.0;
                            final rects = <Rect>[];
                            for (final page in pages) {
                              final height = width * page.height / page.width;
                              rects.add(Rect.fromLTWH(16, top, width, height));
                              top += height + 16;
                            }
                            return PdfPageLayout(
                              pageLayouts: rects,
                              documentSize: Size(width + 32, top),
                            );
                          },
                          calculateCurrentPageNumber:
                              (visible, pages, control) {
                                final y =
                                    visible.top +
                                    math.min(80, control.viewSize.height / 4) /
                                        control.currentZoom;
                                final index = pages.indexWhere(
                                  (page) => y < page.bottom + 16,
                                );
                                return index < 0 ? pages.length : index + 1;
                              },
                          onViewerReady: (_, _) {
                            _ready = true;
                            _changed();
                          },
                          onPageChanged: (_) => _changed(),
                          loadingBannerBuilder: (_, _, _) => status(
                            words(context, '正在打开 PDF…', 'Opening PDF…'),
                          ),
                          errorBannerBuilder: (_, error, _, _) =>
                              status(errorText(error), error: true),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _PdfSizeProvider extends PdfViewerSizeDelegateProvider {
  const _PdfSizeProvider();
  @override
  PdfViewerSizeDelegate create() => _PdfSizeDelegate();
  @override
  bool operator ==(Object other) => other is _PdfSizeProvider;
  @override
  int get hashCode => runtimeType.hashCode;
}

class _PdfSizeDelegate extends PdfViewerSizeDelegate {
  late PdfViewerController controller;
  @override
  void init(PdfViewerController value) => controller = value;
  @override
  void dispose() {}
  @override
  double get onePassRenderingScaleThreshold => 2;
  @override
  PdfViewerLayoutMetrics calculateMetrics({
    required Size viewSize,
    required PdfPageLayout? layout,
    required int? pageNumber,
    required double pageMargin,
    required EdgeInsets? boundaryMargin,
  }) => const PdfViewerLayoutMetrics(minScale: .5, maxScale: 2, coverScale: 1);
  @override
  void onLayoutInitialized({
    required PdfViewerLayoutSnapshot state,
    required int initialPageNumber,
    required double coverScale,
    required double? alternativeFitScale,
    required PdfPageLayout layout,
    required PdfDocument document,
  }) {
    unawaited(
      controller.goTo(
        controller.calcMatrixFor(
          Offset(layout.documentSize.width / 2, state.viewSize.height / 2),
          zoom: 1,
        ),
        duration: Duration.zero,
      ),
    );
  }

  @override
  void onLayoutUpdate({
    required PdfViewerLayoutSnapshot oldState,
    required PdfViewerLayoutSnapshot newState,
    required double currentZoom,
    required Rect oldVisibleRect,
    required int? anchorPageNumber,
    required bool isLayoutChanged,
    required bool isViewSizeChanged,
  }) {
    if (!isLayoutChanged && !isViewSizeChanged) return;
    final previous = oldState.layout, next = newState.layout;
    if (previous == null || next == null || next.pageLayouts.isEmpty) return;
    final index = (anchorPageNumber ?? 1).clamp(1, next.pageLayouts.length) - 1;
    final oldPage = previous.pageLayouts[index],
        newPage = next.pageLayouts[index];
    final fraction = (oldVisibleRect.top - oldPage.top) / oldPage.height;
    final top = newPage.top + fraction * newPage.height;
    unawaited(
      controller.goTo(
        controller.calcMatrixFor(
          Offset(
            newPage.center.dx,
            top + newState.viewSize.height / (2 * currentZoom),
          ),
          zoom: currentZoom,
        ),
        duration: Duration.zero,
      ),
    );
  }
}
