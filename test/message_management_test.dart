import 'dart:async';
import 'dart:convert';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/ui/business/common.dart';
import 'package:bridge_mobile/ui/business/message_management.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';
import 'support/mobile_parity_fixture.dart';

class _Repository extends MobileParityRepository {
  _Repository() {
    queueState = 'populated';
  }
  bool unknown = false, rejected = false, failSave = false;
  Completer<void>? writeBarrier;
  Json get queue => fixture['queueStates']['populated'] as Json;
  @override
  Future<void> savePreferences(UiPreferences value) async {
    if (failSave) throw StateError('Synthetic disk failure');
    await super.savePreferences(value);
  }

  @override
  Future<BusinessReply> sessionCommand(
    SessionSnapshot snapshot,
    String id,
    SessionCommand command,
    Map<String, Object?> parameters,
  ) async {
    writes.add((command, parameters));
    await writeBarrier?.future;
    final rows = jsonRows(queue['queue']);
    if (parameters['action'] == 'edit') {
      final stored = jsonObject(
        jsonObject(savedPreferences.presentation)['queueEditors'],
      );
      expect(
        stored.values.any(
          (value) =>
              value is Map &&
              value['status'] == 'unknown' &&
              value['attempt'] == parameters['editId'],
        ),
        isTrue,
      );
      if (!unknown && !rejected) {
        final row = rows.firstWhere((row) => row['id'] == parameters['id']);
        row['text'] = parameters['text'];
        row['editId'] = parameters['editId'];
        queue['queue'] = rows;
      }
    } else if (parameters['action'] == 'reorder') {
      queue['queue'] = [
        for (final key in parameters['ids'] as List)
          rows.firstWhere((row) => row['id'] == key),
      ];
    } else if (parameters['action'] == 'withdraw') {
      queue['queue'] = rows
          .where((row) => row['id'] != parameters['id'])
          .toList();
    }
    return BusinessReply(
      outcome: OperationOutcome(
        id: id,
        kind: rejected
            ? OutcomeKind.notSubmitted
            : unknown
            ? OutcomeKind.unknown
            : OutcomeKind.accepted,
        message: unknown ? 'Synthetic lost reply' : '',
      ),
      data: jsonEncode(queue),
    );
  }
}

Future<(BridgeViewModel, SessionBusiness)> _mount(
  WidgetTester tester,
  _Repository repository,
) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final model = BridgeViewModel(repository);
  await model.initialize();
  await model.selectComputer(computerA);
  await model.openSession(sessionA);
  await tester.pumpWidget(BridgeApp(repository: repository, viewModel: model));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const Key('composer')),
    'Original chat draft',
  );
  final scope = SessionBusiness(model, model.snapshot!);
  unawaited(
    openMessageManagement(
      tester.element(find.byKey(const Key('composer'))),
      scope,
    ),
  );
  await tester.pumpAndSettle();
  activeModel = model;
  return (model, scope);
}

Future<void> tap(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

BridgeViewModel? activeModel;

void queueTest(String name, WidgetTesterCallback body) {
  testWidgets(name, (tester) async {
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      activeModel?.dispose();
      activeModel = null;
    }
  });
}

void main() {
  queueTest(
    'inline queue edit preserves the chat draft and original attachments',
    (tester) async {
      final repository = _Repository();
      final (model, _) = await _mount(tester, repository);
      await tap(tester, find.text('Edit').first);
      expect(find.byType(Dialog), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('queue-editor')),
        'Updated queued text',
      );
      await tester.pumpAndSettle();
      await tap(tester, find.text('Save'));
      expect(find.byKey(const Key('queue-editor')), findsNothing);
      final write = repository.writes.single.$2;
      expect(write, containsPair('action', 'edit'));
      expect(write, containsPair('version', 'queue-v1'));
      expect(write, containsPair('expectedAccount', 'fixture-account'));
      expect(write.containsKey('attachments'), isFalse);
      expect(jsonRows(repository.queue['queue']).first['attachments'], [
        {'name': 'retry-notes.txt'},
      ]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('composer')))
            .controller!
            .text,
        'Original chat draft',
      );
      expect(model.draftText, 'Original chat draft');
      expect(repository.sends, 0);
    },
  );

  queueTest(
    'unconfirmed edit persists across reopen and refresh never resends',
    (tester) async {
      final repository = _Repository()..unknown = true;
      final (model, scope) = await _mount(tester, repository);
      await tap(tester, find.text('Edit').first);
      await tester.enterText(
        find.byKey(const Key('queue-editor')),
        'Kept after lost reply',
      );
      await tester.pumpAndSettle();
      await tap(tester, find.text('Save'));
      expect(find.byKey(const Key('queue-editor')), findsNothing);
      expect(
        find.text(
          'This save is unconfirmed. Refresh to check; it will not be retried automatically.',
        ),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      unawaited(
        openMessageManagement(
          tester.element(find.byKey(const Key('composer'))),
          scope,
        ),
      );
      await tester.pumpAndSettle();
      await tap(tester, find.text('Refresh'));
      expect(repository.writes, hasLength(1));
      expect(find.text('Save'), findsNothing);
      final saved = jsonObject(
        jsonObject(model.presentation['queueEditors'])[model.viewKey(
          scope.snapshot,
        )],
      );
      final original = jsonRows(repository.queue['queue']).first;
      repository.queue['queue'] = [
        {
          ...original,
          'text': 'Kept after lost reply',
          'editId': saved['attempt'],
        },
      ];
      await tap(tester, find.text('Refresh'));
      expect(find.text('Close editor'), findsNothing);
      expect(repository.writes, hasLength(1));
      expect(jsonObject(model.presentation['queueEditors']), isEmpty);
    },
  );

  queueTest('refresh keeps conflicting edit but disables save and sorting', (
    tester,
  ) async {
    final repository = _Repository();
    await _mount(tester, repository);
    await tap(tester, find.text('Edit').first);
    await tester.enterText(
      find.byKey(const Key('queue-editor')),
      'My unsubmitted edit',
    );
    await tester.pumpAndSettle();
    final rows = jsonRows(repository.queue['queue']);
    rows.first['text'] = 'Changed elsewhere';
    repository.queue['queue'] = rows;
    repository.queue['version'] = 'queue-v2';
    await tap(tester, find.text('Refresh'));
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Save'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Move down').first,
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('queue-editor')))
          .controller!
          .text,
      'My unsubmitted edit',
    );
    expect(repository.writes, isEmpty);
  });

  queueTest('failed durable claim prevents gateway write', (tester) async {
    final repository = _Repository();
    await _mount(tester, repository);
    await tap(tester, find.text('Edit').first);
    await tester.enterText(
      find.byKey(const Key('queue-editor')),
      'Keep locally',
    );
    await tester.pumpAndSettle();
    repository.failSave = true;
    await tap(tester, find.text('Save'));
    expect(repository.writes, isEmpty);
    expect(repository.sends, 0);
    repository.failSave = false;
  });

  queueTest(
    'queue actions use the visible version and native messages stay read only',
    (tester) async {
      final repository = _Repository();
      await _mount(tester, repository);
      expect(find.text('Edit'), findsNWidgets(2));
      await tap(tester, find.text('Move down').first);
      expect(
        repository.writes.single.$2,
        containsPair('ids', ['fixture-queue-b', 'fixture-queue-a']),
      );
      expect(repository.writes.single.$2, containsPair('version', 'queue-v1'));
      await tap(tester, find.text('Withdraw').first);
      expect(repository.writes.last.$2, containsPair('id', 'fixture-queue-b'));
      expect(find.text('Edit'), findsOneWidget);
      expect(repository.sends, 0);
    },
  );

  queueTest(
    'explicit rejection preserves editing and requires a fresh version',
    (tester) async {
      final repository = _Repository()..rejected = true;
      final (model, scope) = await _mount(tester, repository);
      await tap(tester, find.text('Edit').first);
      await tester.enterText(
        find.byKey(const Key('queue-editor')),
        'Rejected edit kept',
      );
      await tester.pumpAndSettle();
      await tap(tester, find.text('Save'));
      expect(find.byKey(const Key('queue-editor')), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Save'))
            .onPressed,
        isNull,
      );
      final saved = jsonObject(
        jsonObject(model.presentation['queueEditors'])[model.viewKey(
          scope.snapshot,
        )],
      );
      expect(saved['status'], 'editing');
      expect(saved.containsKey('attempt'), isFalse);
      expect(repository.writes, hasLength(1));
      repository.rejected = false;
      repository.queue['version'] = 'fresh-queue-version';
      await tap(tester, find.text('Refresh'));
      expect(repository.writes, hasLength(1));
      await tap(tester, find.text('Save'));
      expect(repository.writes.last.$2['version'], 'fresh-queue-version');
      expect(repository.writes, hasLength(2));
    },
  );

  queueTest('queue drag persists one visible order after pointer release', (
    tester,
  ) async {
    final repository = _Repository()..writeBarrier = Completer<void>();
    await _mount(tester, repository);
    final handles = find.byType(ReorderableDragStartListener);
    final first = tester.getCenter(handles.first);
    final second = tester.getCenter(handles.last);
    final pointer = await tester.startGesture(first);
    await tester.pump();
    for (var step = 1; step <= 12; step++) {
      await pointer.moveTo(
        Offset.lerp(first, second + const Offset(0, 65), step / 12)!,
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(repository.writes, isEmpty);
    await pointer.up();
    await tester.pumpAndSettle();
    expect(repository.writes, hasLength(1));
    expect(repository.writes.single.$2['ids'], [
      'fixture-queue-b',
      'fixture-queue-a',
    ]);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('fixture-queue-b'))).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('fixture-queue-a'))).dy,
      ),
    );
    repository.writeBarrier!.complete();
    await tester.pumpAndSettle();
    expect(repository.writes, hasLength(1));
  });

  queueTest('persisted queue claim survives a new view model without replay', (
    tester,
  ) async {
    final repository = _Repository()..unknown = true;
    final (original, _) = await _mount(tester, repository);
    await tap(tester, find.text('Edit').first);
    await tester.enterText(
      find.byKey(const Key('queue-editor')),
      'Survives restart',
    );
    await tester.pumpAndSettle();
    await tap(tester, find.text('Save'));
    final saved = repository.savedPreferences;
    await tester.pumpWidget(const SizedBox.shrink());
    original.dispose();
    activeModel = null;
    final reopened = _Repository()..savedPreferences = saved;
    await _mount(tester, reopened);
    expect(find.text('Survives restart'), findsOneWidget);
    expect(find.byKey(const Key('queue-editor')), findsNothing);
    await tap(tester, find.text('Refresh'));
    expect(reopened.writes, isEmpty);
    expect(reopened.sends, 0);
  });

  queueTest(
    'local unknown shows the submitted content and never the later draft',
    (tester) async {
      final repository = _Repository();
      repository.onPending = (_, _) async => [
        const PendingOperation(
          id: 'local-id',
          action: 'send',
          createdAt: 1,
          message: 'Transport detail is not the submitted message',
          display: '{"text":"Original submitted content"}',
        ),
      ];
      await _mount(tester, repository);
      expect(find.text('Original submitted content'), findsOneWidget);
      expect(
        find.text('Transport detail is not the submitted message'),
        findsNothing,
      );
      expect(repository.sends, 0);
    },
  );

  queueTest(
    'receipt reads cover more than sixteen local records in bounded batches',
    (tester) async {
      final repository = _Repository();
      repository.onPending = (_, _) async => List.generate(
        33,
        (i) => PendingOperation(
          id: 'local-$i',
          action: 'send',
          createdAt: i,
          message: 'unknown',
          display: '{}',
        ),
      );
      await _mount(tester, repository);
      final reads = repository.reads
          .where((row) => row['resource'] == 'messageManagement')
          .toList();
      expect(
        reads.map(
          (row) => (jsonObject(row['parameters'])['id'] as List).length,
        ),
        [16, 16, 1],
      );
      expect(
        reads
            .expand((row) => jsonObject(row['parameters'])['id'] as List)
            .toSet(),
        hasLength(33),
      );
      expect(repository.writes, isEmpty);
    },
  );

  queueTest(
    'another editor record cannot be overwritten by an older open panel',
    (tester) async {
      final repository = _Repository();
      final (model, scope) = await _mount(tester, repository);
      await tap(tester, find.text('Edit').first);
      final key = model.viewKey(scope.snapshot);
      final saved = jsonObject(
        jsonObject(model.presentation['queueEditors'])[key],
      );
      final newer = {
        ...saved,
        'body': {...jsonObject(saved['body']), 'text': 'Edited elsewhere'},
      };
      await model.saveViewRecord('queueEditors', key, newer);
      await tester.enterText(
        find.byKey(const Key('queue-editor')),
        'Older panel content',
      );
      await tester.pumpAndSettle();
      expect(
        jsonObject(
          jsonObject(model.presentation['queueEditors'])[key],
        )['body']['text'],
        'Edited elsewhere',
      );
      await tap(tester, find.text('Save'));
      expect(repository.writes, isEmpty);
    },
  );

  queueTest('account replacement discards the visible queue editor', (
    tester,
  ) async {
    final repository = _Repository();
    await _mount(tester, repository);
    await tap(tester, find.text('Edit').first);
    repository.emit(snapshotFor(sessionA, account: 'replacement-account'));
    await tester.pumpAndSettle();
    expect(find.byType(MessageQueuePage), findsNothing);
    expect(find.byKey(const Key('queue-editor')), findsNothing);
    expect(repository.writes, isEmpty);
  });
}
