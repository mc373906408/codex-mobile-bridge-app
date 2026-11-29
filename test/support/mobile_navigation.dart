import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Finder composerButton(String tool) => find.descendant(
  of: find.byKey(ValueKey('composer-$tool')),
  matching: find.byType(TextButton),
);

Future<void> selectDestination(WidgetTester tester, String destination) async {
  final tab = find.byKey(ValueKey('tab-$destination')).hitTestable();
  if (tab.evaluate().isNotEmpty) {
    await tester.tap(tab);
  } else {
    var menu = find.byKey(const Key('bridge-mobile-menu')).hitTestable();
    if (menu.evaluate().isEmpty) {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      menu = find.byKey(const Key('bridge-mobile-menu')).hitTestable();
    }
    if (destination == 'chats' && menu.evaluate().isNotEmpty) return;
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('mobile-menu-$destination')));
  }
  await tester.pumpAndSettle();
}

Future<void> openComposerTool(WidgetTester tester, String label) async {
  await tester.tap(find.byKey(const Key('composer-panel')));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}
