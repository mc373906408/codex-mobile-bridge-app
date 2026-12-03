import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() async {
  final directory =
      Platform.environment['NAVIGATION_EVIDENCE'] ??
      'build/reports/navigation-stability';
  await Directory(directory).create(recursive: true);
  await integrationDriver(
    onScreenshot: (name, bytes, [args]) async {
      if (!RegExp(r'^[a-z0-9-]+$').hasMatch(name)) {
        throw ArgumentError.value(name, 'screenshot name');
      }
      await File('$directory/$name.png').writeAsBytes(bytes);
      return true;
    },
    writeResponseOnFailure: true,
    responseDataCallback: (data) async {
      await writeResponseData(
        {...?data}..remove('screenshots'),
        destinationDirectory: directory,
      );
    },
  );
}
