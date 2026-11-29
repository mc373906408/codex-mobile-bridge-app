import 'dart:async';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/ui/business/history_cleanup.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';
import 'support/mobile_parity_fixture.dart';

Future<BridgeViewModel> open(
  WidgetTester tester,
  MobileParityCleanupRepository repository,
) async {
  final model = BridgeViewModel(repository);
  await model.initialize();
  model.setAppearance(locale: 'en');
  await model.selectComputer(computerA);
  await tester.pumpWidget(BridgeApp(repository: repository, viewModel: model));
  await tester.pumpAndSettle();
  unawaited(
    openHistoryCleanup(tester.element(find.byType(Scaffold).first), model),
  );
  await tester.pumpAndSettle();
  return model;
}

Future<void> close(WidgetTester tester, BridgeViewModel model) async {
  await tester.pumpWidget(const SizedBox.shrink());
  model.dispose();
  await tester.pump();
}

Future<void> select(WidgetTester tester) async {
  final dialog = find.byType(Dialog);
  await tester.tap(find.descendant(of: dialog, matching: find.text('Studio')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('2026-11-25'));
  await tester.tap(find.text('2026-11-22'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Next'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'cleanup confirms exact disjoint local days without connecting or reading bodies',
    (tester) async {
      final repository = MobileParityCleanupRepository();
      final model = await open(tester, repository);
      await select(tester);
      expect(repository.clearedDateRanges, isEmpty);
      expect(find.text('Studio · 2026-11-22、2026-11-25'), findsOneWidget);
      await tester.tap(find.text('Confirm cleanup'));
      await tester.pumpAndSettle();
      final (account, ranges) = repository.clearedDateRanges.single;
      expect(account.scope, 'fixture-studio');
      expect(ranges.map((range) => (range.start, range.end)), [
        (
          DateTime(2026, 11, 22).millisecondsSinceEpoch,
          DateTime(2026, 11, 23).millisecondsSinceEpoch,
        ),
        (
          DateTime(2026, 11, 25).millisecondsSinceEpoch,
          DateTime(2026, 11, 26).millisecondsSinceEpoch,
        ),
      ]);
      expect(repository.connects, 1);
      expect(repository.sends, 0);
      expect(find.byType(Dialog), findsNothing);
      await close(tester, model);
    },
  );
  testWidgets('cleanup cancellation does not change records', (tester) async {
    final repository = MobileParityCleanupRepository();
    final model = await open(tester, repository);
    await select(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(repository.clearedDateRanges, isEmpty);
    await close(tester, model);
  });
  testWidgets('late cleanup inventory is hidden after authority changes', (
    tester,
  ) async {
    final pending = Completer<List<int>>();
    final repository = MobileParityCleanupRepository()
      ..pendingInventory = pending.future;
    final model = await open(tester, repository);
    repository.archiveChanges.notifyListeners();
    pending.complete([DateTime(2026, 11, 25).millisecondsSinceEpoch]);
    await tester.pumpAndSettle();
    expect(find.text('Cache changed; reopen this dialog'), findsOneWidget);
    expect(find.text('2026-11-25'), findsNothing);
    expect(find.text('Next'), findsNothing);
    expect(repository.clearedDateRanges, isEmpty);
    await close(tester, model);
  });
  testWidgets('cleanup confirmation does not survive a connection change', (
    tester,
  ) async {
    final repository = MobileParityCleanupRepository();
    final model = await open(tester, repository);
    await select(tester);
    await model.selectComputer(computerB);
    await tester.pumpAndSettle();
    expect(find.text('Confirm cleanup'), findsNothing);
    expect(repository.clearedDateRanges, isEmpty);
    await close(tester, model);
  });
  testWidgets(
    'cleanup errors retain the dialog and prevent repeating stale cleanup',
    (tester) async {
      final repository = MobileParityCleanupRepository()
        ..cleanupFailure = StateError('Fixture cleanup interrupted');
      final model = await open(tester, repository);
      await select(tester);
      await tester.tap(find.text('Confirm cleanup'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(
        find.textContaining('The operation result could not be confirmed.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Confirm cleanup'),
            )
            .onPressed,
        isNull,
      );
      expect(repository.clearedDateRanges, hasLength(1));
      await close(tester, model);
    },
  );
}
