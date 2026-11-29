import 'dart:async';
import 'dart:convert';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/ui/business/common.dart';
import 'package:bridge_mobile/ui/business/context_usage.dart';
import 'package:bridge_mobile/ui/business/offline_inspection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';
import 'support/mobile_parity_fixture.dart';

const readings = {
  'models': {
    'rows': [
      {'id': 'saved-model', 'name': 'Original account model'},
    ],
    'syncedAt': 1795564925000,
  },
  'quota': {
    'value': {
      'groups': [
        {
          'name': 'Original account quota',
          'windows': [
            {'windowDurationMins': 300, 'remainingPercent': 42},
          ],
        },
      ],
    },
    'syncedAt': 1795564925000,
  },
  'usage': {
    'contextUsage': {'usedTokens': 1500, 'contextWindow': 100000},
    'syncedAt': 1795564925000,
  },
};

class _Repository extends MobileParityCleanupRepository
    implements OfflineInspectionReader {
  Completer<String>? waiting;
  bool fail = false;
  int inspectionReads = 0;
  @override
  Future<String> offlineInspections(
    Computer computer,
    SessionRef session, {
    String? account,
  }) async {
    expect(computer, computerA);
    expect(session, sessionA);
    inspectionReads++;
    if (fail) throw StateError('Synthetic local storage failure');
    return waiting == null ? jsonEncode(readings) : await waiting!.future;
  }
}

void main() {
  testWidgets(
    'hot inspection uses original stored readings without a gateway read or draft change',
    (tester) async {
      final repository = _Repository()..showOffline = true;
      final model = BridgeViewModel(repository);
      await model.initialize();
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('composer')),
        'Unsent original draft',
      );
      repository.interruptForOffline();
      await tester.pumpAndSettle();
      expect(model.isReadingOffline, isTrue);
      final networkReads = repository.reads.length;
      await tester.tap(find.byKey(const Key('composer-model')));
      await tester.pumpAndSettle();
      expect(find.text('Available models'), findsOneWidget);
      expect(find.text('Original account model'), findsOneWidget);
      expect(find.textContaining('Last synced ·'), findsOneWidget);
      expect(find.text('Apply'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('composer-quota')));
      await tester.pumpAndSettle();
      expect(find.text('Original account quota'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('composer-context')));
      await tester.pumpAndSettle();
      expect(find.textContaining('1,500'), findsOneWidget);
      expect(find.text('Compact context'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(repository.reads.length, networkReads);
      expect(repository.writes, isEmpty);
      expect(repository.sends, 0);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('composer')))
            .controller!
            .text,
        'Unsent original draft',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    },
  );

  testWidgets('account change discards a delayed inspection', (tester) async {
    final repository = _Repository()..showOffline = true;
    final model = BridgeViewModel(repository);
    await model.initialize();
    await model.selectComputer(computerA);
    await model.openSession(sessionA);
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: model),
    );
    await tester.pumpAndSettle();
    repository.interruptForOffline();
    await tester.pumpAndSettle();
    repository.waiting = Completer<String>();
    await tester.tap(find.byKey(const Key('composer-model')));
    await tester.pumpAndSettle();
    repository.emit(snapshotFor(sessionA, account: 'replacement-account'));
    await tester.pumpAndSettle();
    repository.waiting!.complete(jsonEncode(readings));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('offline-model-dialog')), findsNothing);
    expect(find.text('Original account model'), findsNothing);
    expect(repository.writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
  });

  testWidgets('reconnecting the same account closes the offline context', (
    tester,
  ) async {
    final repository = _Repository()..showOffline = true;
    final model = BridgeViewModel(repository);
    await model.initialize();
    await model.selectComputer(computerA);
    await model.openSession(sessionA);
    final online = model.snapshot!;
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: model),
    );
    await tester.pumpAndSettle();
    repository.interruptForOffline();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('composer-context')));
    await tester.pumpAndSettle();
    expect(find.textContaining('1,500'), findsOneWidget);
    repository.emit(online);
    await tester.pumpAndSettle();
    expect(model.isReadingOffline, isFalse);
    expect(find.byKey(const Key('context-usage-dialog')), findsNothing);
    expect(repository.writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
  });

  for (final panel in ['models', 'quota', 'context']) {
    testWidgets('cold $panel closes when its archive lease is revoked', (
      tester,
    ) async {
      final model = BridgeViewModel(_Repository());
      final allowed = ValueNotifier(true);
      final scope = SessionBusiness.local(
        model,
        snapshotFor(sessionA),
        () => allowed.value,
        changes: allowed,
        inspections: () async => readings,
      );
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (value) {
              context = value;
              return const Scaffold();
            },
          ),
        ),
      );
      unawaited(
        panel == 'context'
            ? contextUsageDialog(context, scope)
            : openOfflineInspection(context, scope, models: panel == 'models'),
      );
      await tester.pumpAndSettle();
      final dialog = find.byKey(
        ValueKey(
          panel == 'context'
              ? 'context-usage-dialog'
              : panel == 'models'
              ? 'offline-model-dialog'
              : 'offline-quota-dialog',
        ),
      );
      expect(dialog, findsOneWidget);
      allowed.value = false;
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(find.text('Original account model'), findsNothing);
      expect(find.text('Original account quota'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
      allowed.dispose();
      model.dispose();
    });
  }

  testWidgets(
    'cold inspection retains no online authority and distinguishes a local read failure',
    (tester) async {
      final model = BridgeViewModel(_Repository());
      var allowed = true;
      var fail = false;
      final scope = SessionBusiness.local(
        model,
        snapshotFor(sessionA),
        () => allowed,
        inspections: () async {
          if (fail) throw StateError('Synthetic local storage failure');
          return readings;
        },
      );
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (value) {
              context = value;
              return const Scaffold();
            },
          ),
        ),
      );
      unawaited(openOfflineInspection(context, scope, models: true));
      await tester.pumpAndSettle();
      expect(find.text('Original account model'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      fail = true;
      unawaited(openOfflineInspection(context, scope, models: false));
      await tester.pumpAndSettle();
      expect(find.text('No local record yet.'), findsNothing);
      expect(find.text('Original account quota'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      fail = false;
      unawaited(contextUsageDialog(context, scope));
      await tester.pumpAndSettle();
      expect(find.textContaining('1,500'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      allowed = false;
      await expectLater(scope.inspections(), throwsStateError);
      await expectLater(
        scope.write(SessionCommand.settings, {'model': 'saved-model'}),
        throwsStateError,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
      model.dispose();
    },
  );
}
