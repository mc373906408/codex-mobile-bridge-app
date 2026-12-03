import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';

/// Uses the library produced by Flutter's native-assets hook, never a mock renderer.
Future<void> initializeNativePdf() async {
  final library = switch (Platform.operatingSystem) {
    'macos' => 'build/native_assets/macos/libpdfium.dylib',
    'linux' => 'build/native_assets/linux/libpdfium.so',
    'windows' => 'build/native_assets/windows/pdfium.dll',
    _ => null,
  };
  if (library != null && File(library).existsSync()) {
    Pdfrx.pdfiumModulePath = File(library).absolute.path;
  }
  await pdfrxInitialize();
}

/// Both native decoding and rasterization must finish before accepting a capture.
/// The shared fixture has a pale blue rectangle covering the center of page one.
Future<void> waitForPdfFixturePaint(
  WidgetTester tester,
  Finder boundary,
) async {
  final viewer = tester.state(find.byType(PdfViewer));
  final control = (viewer.widget as PdfViewer).controller!;
  final render = tester.renderObject<RenderRepaintBoundary>(boundary);
  String lastPaint = '';
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump();
    if (!control.isReady) continue;
    final origin =
        tester.getTopLeft(find.byType(PdfViewer)) -
        render.localToGlobal(Offset.zero);
    final page = control.layout.pageLayouts.first;
    final visible = control.visibleRect;
    // The fixture rectangle starts 32 PDF points below the top of a 560pt page.
    // In a short viewport its white margin can occupy more than half the view.
    final paintedArea = ui.Rect.fromLTRB(
      page.left + page.width * (32 / 400),
      page.top + page.height * (32 / 560),
      page.right - page.width * (32 / 400),
      page.bottom - page.height * (32 / 560),
    ).intersect(visible);
    if (paintedArea.isEmpty) continue;
    final point =
        origin +
        Offset(
          (paintedArea.left + paintedArea.width * .8 - visible.left) *
              control.currentZoom,
          (paintedArea.center.dy - visible.top) * control.currentZoom,
        );
    final painted = await tester.runAsync(() async {
      final image = await render.toImage();
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (data == null ||
            point.dx < 0 ||
            point.dy < 0 ||
            point.dx >= image.width ||
            point.dy >= image.height) {
          return false;
        }
        final offset = (point.dy.floor() * image.width + point.dx.floor()) * 4;
        final r = data.getUint8(offset),
            g = data.getUint8(offset + 1),
            b = data.getUint8(offset + 2);
        lastPaint =
            'point=$point rgb=$r,$g,$b page=$page visible=$visible origin=$origin view=${control.viewSize}';
        return r < 245 && g > r && b > g && b > 248;
      } finally {
        image.dispose();
      }
    });
    if (painted == true) return;
  }
  fail('The first PDF page did not paint its fixture content: $lastPaint');
}
