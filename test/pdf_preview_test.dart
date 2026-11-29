import 'dart:convert';
import 'dart:io';

import 'package:bridge_mobile/ui/business/pdf_preview.dart';
import 'package:bridge_mobile/ui/business/workspace_preview.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';

import 'support/native_pdf.dart';

void main() {
  testWidgets('PDF limit does not read bytes without a verified allowance', (
    tester,
  ) async {
    var reads = 0;
    for (final value in [
      (21 * 1024 * 1024, 50),
      (2 * 1024 * 1024, 1),
      (10, null),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WorkspacePdfPreview(
              key: UniqueKey(),
              size: value.$1,
              clickDownloadMiB: value.$2,
              load: (_) async {
                reads++;
                throw StateError('Unexpected file read');
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          'This PDF exceeds the preview or current download limit. Download it to open it.',
        ),
        findsOneWidget,
      );
    }
    expect(reads, 0);
  });

  testWidgets('native PDF keeps page and zoom across full screen and resize', (
    tester,
  ) async {
    await tester.runAsync(initializeNativePdf);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final data = jsonDecode(
      File('test/fixtures/mobile_parity.json').readAsStringSync(),
    ) as Map;
    final bytes = base64Decode(
      data['previewFiles']['sample.pdf']['data'] as String,
    );
    final directory = Directory.systemTemp.createTempSync('bridge-pdf-parity-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/sample.pdf')..writeAsBytesSync(bytes);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkspacePreview(
            path: 'sample.pdf',
            name: 'sample.pdf',
            size: bytes.length,
            child: WorkspacePdfPreview(
              size: bytes.length,
              clickDownloadMiB: 50,
              load: (_) async => file,
            ),
          ),
        ),
      ),
    );
    final state = tester.state<WorkspacePdfPreviewState>(
      find.byType(WorkspacePdfPreview),
    );
    for (var i = 0; i < 100 && !state.controller.isReady; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();
    }
    expect(state.controller.isReady, isTrue);
    await tester.pumpAndSettle();
    expect(
      find.text('1 / 2'),
      findsOneWidget,
      reason:
          'page ${state.controller.pageNumber}, zoom ${state.controller.currentZoom}, texts ${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).toList()}',
    );
    expect(find.text('100%'), findsOneWidget);
    await state.controller.setZoom(
      state.controller.centerPosition,
      1.5,
      duration: Duration.zero,
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(PdfViewer), const Offset(0, -650));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.text('150%'), findsOneWidget);
    await tester.tap(find.byTooltip('Full screen preview'));
    await tester.pumpAndSettle();
    expect(
      identical(tester.state(find.byType(WorkspacePdfPreview)), state),
      isTrue,
    );
    expect(find.text('150%'), findsOneWidget);
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.text('150%'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(WorkspacePdfPreview), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Full screen preview'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
