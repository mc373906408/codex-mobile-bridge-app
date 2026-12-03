import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Finder composerButton(String tool) => find.descendant(
  of: find.byKey(ValueKey('composer-$tool')),
  matching: find.byType(TextButton),
);

Future<void> selectDestination(WidgetTester tester, String destination) async {
  if (find.byKey(const Key('tab-computers')).hitTestable().evaluate().isEmpty) {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }
  final target = destination == 'inbox' ? 'computers' : destination;
  await tester.tap(find.byKey(ValueKey('tab-$target')).hitTestable());
  await tester.pumpAndSettle();
  if (destination == 'inbox') {
    await tester.tap(find.byKey(const Key('computer-inbox')));
    await tester.pumpAndSettle();
  }
}

Future<void> openComposerTool(WidgetTester tester, String label) async {
  await tester.tap(find.byKey(const Key('composer-panel')));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}
