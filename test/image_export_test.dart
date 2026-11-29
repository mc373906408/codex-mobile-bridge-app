import 'dart:io';

import 'package:bridge_mobile/ui/image_preview_dialog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final outcome in ['saved', 'cancelled', 'failed']) {
    testWidgets(
      'image export uses the authorized path and cleans up when $outcome',
      (tester) async {
        final directory = Directory.systemTemp.createTempSync(
          'bridge-image-export-',
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        final messenger = tester.binding.defaultBinaryMessenger;
        const paths = MethodChannel('plugins.flutter.io/path_provider');
        const files = MethodChannel('dev.waken.bridge_mobile/files');
        messenger.setMockMethodCallHandler(paths, (_) async => directory.path);
        final bytes = Uint8List.fromList([137, 80, 78, 71]);
        var calls = 0;
        String? path;
        messenger.setMockMethodCallHandler(files, (call) async {
          expect(call.method, 'save');
          calls++;
          path = (call.arguments as Map)['path'] as String;
          expect(
            path,
            matches(
              RegExp(
                '${RegExp.escape(directory.path)}/downloads/[0-9a-f]{64}/ready/_sample.png',
              ),
            ),
          );
          expect(await File(path!).readAsBytes(), bytes);
          if (outcome == 'failed') throw PlatformException(code: 'cancel-test');
          return outcome == 'saved';
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(paths, null);
          messenger.setMockMethodCallHandler(files, null);
        });
        Object? error;
        await tester.runAsync(() async {
          try {
            await savePreviewImage('/sample.png', bytes, () => true);
          } catch (e) {
            error = e;
          }
        });
        expect(calls, 1);
        expect(File(path!).existsSync(), isFalse);
        expect(Directory('${directory.path}/downloads').listSync(), isEmpty);
        expect(error, outcome == 'failed' ? isA<PlatformException>() : isNull);
      },
    );
  }

  testWidgets(
    'image export rechecks access before presenting the native save sheet',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'bridge-image-revoked-',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final messenger = tester.binding.defaultBinaryMessenger;
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      const files = MethodChannel('dev.waken.bridge_mobile/files');
      var allowed = true, calls = 0;
      messenger.setMockMethodCallHandler(paths, (_) async {
        allowed = false;
        return directory.path;
      });
      messenger.setMockMethodCallHandler(files, (_) async {
        calls++;
        return true;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(paths, null);
        messenger.setMockMethodCallHandler(files, null);
      });
      await tester.runAsync(
        () => savePreviewImage('image.png', Uint8List(4), () => allowed),
      );
      expect(calls, 0);
      expect(Directory('${directory.path}/downloads').listSync(), isEmpty);
    },
  );
}
