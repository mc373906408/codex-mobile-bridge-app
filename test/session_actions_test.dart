import 'dart:async';
import 'dart:convert';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';
import 'support/mobile_parity_fixture.dart';

void main() {
  testWidgets('back from a pending archive cannot be undone by its receipt', (
    tester,
  ) async {
    final repository = _DelayedArchiveRepository();
    final model = BridgeViewModel(repository);
    try {
      await model.initialize();
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      model.editDraft('Keep this draft');
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder target) async {
        await Scrollable.ensureVisible(tester.element(target), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.byKey(const Key('chat-session-menu')));
      await tap(find.text('Stop and archive…'));
      final confirm = find.widgetWithText(FilledButton, 'Confirm archive');
      await Scrollable.ensureVisible(tester.element(confirm), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pump(const Duration(milliseconds: 300));
      expect(repository.submissions, 1);
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Send management'), findsOneWidget);
      repository.reply.complete(
        BusinessReply(outcome: repository.accepted('archived'), data: '{}'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Send management'), findsOneWidget);
      expect(model.selected, sessionA);
      expect(model.draftText, 'Keep this draft');
      expect(repository.submissions, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Send management'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pump();
    }
  });
  for (final width in [390.0, 1024.0]) {
    testWidgets('explicit menu close and copied details exit at width $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final repository = MobileParityRepository()..cliNetworkMode = true;
      final model = BridgeViewModel(repository);
      try {
        await model.initialize();
        await model.selectComputer(computerA);
        await model.openSession(sessionA);
        model.editDraft('Keep the draft');
        await tester.pumpWidget(
          BridgeApp(repository: repository, viewModel: model),
        );
        await tester.pumpAndSettle();
        Future<void> tap(Finder target) async {
          await Scrollable.ensureVisible(tester.element(target), alignment: .5);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        await tap(find.byKey(const Key('chat-session-menu')));
        await tap(find.byTooltip('Close'));
        expect(find.text('Send management'), findsNothing);
        await tap(find.byKey(const Key('chat-session-menu')));
        await tap(find.text('Check CLI network'));
        await tap(find.text('Recover after tasks finish…'));
        expect(find.text('Recover the shared service?'), findsOneWidget);
        await tap(find.text('Back to results'));
        await tap(find.text('Review force recovery scope…'));
        expect(find.text('Synthetic affected chat'), findsOneWidget);
        await tap(find.text('Back to results'));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Send management'), findsOneWidget);
        await tap(find.text('Check CLI network'));
        await tap(find.byTooltip('Close'));
        expect(find.text('Back to chat menu'), findsNothing);
        expect(find.text('Send management'), findsNothing);
        await tap(find.byKey(const Key('chat-session-menu')));
        await tap(find.text('Chat details'));
        await tap(find.byTooltip('Copy Session ID'));
        expect(copied, sessionA.id);
        expect(find.text('Back to chat menu'), findsNothing);
        expect(model.selected, sessionA);
        expect(model.draftText, 'Keep the draft');
        expect(repository.writes, hasLength(1));
        expect(repository.writes.single.$1, SessionCommand.cliNetwork);
        expect(repository.writes.single.$2['action'], 'forcePreview');
        expect(repository.sends, 0);
        expect(repository.stops, 0);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        model.dispose();
        await tester.pump();
      }
    });
  }

  for (final delete in [false, true]) {
    testWidgets(
      'confirmed ${delete ? 'deletion' : 'archive'} closes the menu',
      (tester) async {
        final repository = MobileParityRepository();
        final model = BridgeViewModel(repository);
        try {
          await model.initialize();
          await model.selectComputer(computerA);
          await model.openSession(sessionA);
          await tester.pumpWidget(
            BridgeApp(repository: repository, viewModel: model),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('chat-session-menu')));
          await tester.pumpAndSettle();
          final entry = find.text(
            delete ? 'Delete permanently…' : 'Stop and archive…',
          );
          await Scrollable.ensureVisible(tester.element(entry), alignment: .5);
          await tester.pumpAndSettle();
          await tester.tap(entry);
          await tester.pumpAndSettle();
          final confirm = find.widgetWithText(
            FilledButton,
            delete ? 'Delete permanently' : 'Confirm archive',
          );
          await Scrollable.ensureVisible(
            tester.element(confirm),
            alignment: .5,
          );
          await tester.pumpAndSettle();
          await tester.runAsync(() async {
            await tester.tap(confirm);
          });
          await tester.pumpAndSettle();
          expect(find.text('Back to chat menu'), findsNothing);
          expect(model.selected, isNull);
          expect(
            repository.writes.single.$1,
            delete ? SessionCommand.delete : SessionCommand.archive,
          );
          expect(repository.sends, 0);
          expect(repository.stops, 0);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          model.dispose();
          await tester.pump();
        }
      },
    );
  }

  testWidgets(
    'secondary menu cancellation retains the original title and draft',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = MobileParityRepository()..deletionRetry = true;
      final model = BridgeViewModel(repository);
      await model.initialize();
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      model.editDraft('Original draft');
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chat-session-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Rename chat'));
      await tester.pumpAndSettle();
      final nameField = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(TextField),
      );
      await tester.enterText(nameField, 'Unsaved title');
      tester.testTextInput.hide();
      await tester.tap(find.text('Back to chat menu'));
      await tester.pumpAndSettle();
      expect(find.text('Unsaved title'), findsNothing);
      await tester.tap(find.byTooltip('Rename chat'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(nameField).controller!.text,
        model.snapshot!.title,
      );
      await tester.tap(find.text('Back to chat menu'));
      await tester.pumpAndSettle();
      for (final label in ['Stop and archive…', 'Delete permanently…']) {
        final target = find.text(label);
        await Scrollable.ensureVisible(tester.element(target), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
        if (label.startsWith('Delete')) {
          expect(
            tester
                .widget<FilledButton>(
                  find.widgetWithText(FilledButton, 'Delete permanently'),
                )
                .onPressed,
            isNull,
          );
          expect(
            find.textContaining('earlier deletion is unconfirmed'),
            findsOneWidget,
          );
        }
        final cancel = find.text('Cancel');
        await Scrollable.ensureVisible(tester.element(cancel), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(cancel);
        await tester.pumpAndSettle();
        expect(find.text('Send management'), findsOneWidget);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(model.draftText, 'Original draft');
      expect(repository.writes, isEmpty);
      expect(repository.sends, 0);
      expect(repository.stops, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pump();
    },
  );
  testWidgets('desktop clients retain Bridge-local naming and categories', (
    tester,
  ) async {
    final session = SessionRef(
      computerId: computerA.id,
      provider: Provider.deepseek,
      id: 'local-sidebar',
      environment: 'local',
      entry: '',
    );
    final repository = _MenuRepository();
    repository.onSnapshot = (session) async => snapshotFor(
      session,
      metadata: '{"capabilities":{"rename":false,"organization":false}}',
    );
    final model = BridgeViewModel(repository);
    await model.initialize();
    await model.selectComputer(computerA);
    await model.openSession(session);
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: model),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chat-session-menu')));
    await tester.pumpAndSettle();
    expect(find.text('Projects'), findsOneWidget);
    expect(find.text('Section'), findsOneWidget);
    await tester.tap(find.byTooltip('Rename chat'));
    await tester.pumpAndSettle();
    expect(find.text('Only applies in Bridge'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(repository.sends, 0);
    expect(repository.stops, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
    await tester.pump();
  });

  testWidgets('wide menu follows its trigger and clamps after rotation', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 768);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repository = _MenuRepository();
    repository.onSnapshot = (session) async =>
        snapshotFor(session, metadata: '{"access":{"canConfigure":true}}');
    final model = BridgeViewModel(repository);
    await model.initialize();
    await model.selectComputer(computerA);
    await model.openSession(sessionA);
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: model),
    );
    await tester.pumpAndSettle();
    final title = find.byKey(const Key('chat-session-menu'));
    final anchor = tester.getRect(title);
    await tester.tap(title);
    await tester.pumpAndSettle();
    final menu = find.byKey(const Key('session-menu-popover'));
    expect(tester.getRect(menu).left, anchor.left);
    expect(tester.getRect(menu).top, anchor.bottom + 4);
    expect(tester.getRect(menu).width, 290);
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(tester.getRect(menu).top, 8);
    expect(tester.getRect(menu).bottom, lessThanOrEqualTo(382));
    await tester.tap(find.byTooltip('Rename chat'));
    await tester.pumpAndSettle();
    expect(find.text('Back to chat menu'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Send management'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
    expect(model.selected, sessionA);
    expect(repository.sends, 0);
    expect(repository.stops, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
    await tester.pump();
  });

  for (final changedAccount in [false, true]) {
    testWidgets(
      'open chat menu before reading authority, changed account: $changedAccount',
      (tester) async {
        final repository = _MenuRepository();
        repository.onSnapshot = (session) async =>
            snapshotFor(session, metadata: '{"access":{"canConfigure":true}}');
        final model = BridgeViewModel(repository);
        await model.initialize();
        await model.selectComputer(computerA);
        await model.openSession(sessionA);
        await tester.pumpWidget(
          BridgeApp(repository: repository, viewModel: model),
        );
        await tester.pumpAndSettle();

        final delayed = Completer<SessionSnapshot>();
        var snapshotReads = 0;
        repository.onSnapshot = (session) {
          snapshotReads++;
          expect(session, sessionA);
          return delayed.future;
        };
        await tester.tap(find.byKey(const Key('chat-session-menu')));
        await tester.pumpAndSettle();
        expect(find.text('Send management'), findsOneWidget);
        expect(snapshotReads, 0);

        await tester.tap(find.byTooltip('Rename chat'));
        await tester.pumpAndSettle();
        expect(snapshotReads, 0);
        await tester.tap(find.text('Save'));
        await tester.pump();
        expect(snapshotReads, 1);
        expect(find.byType(AlertDialog), findsNothing);
        delayed.complete(
          snapshotFor(
            sessionA,
            account: changedAccount ? 'account-b' : 'account-a',
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Account changed'),
          changedAccount ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('Send management'),
          changedAccount ? findsNothing : findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        model.dispose();
        await tester.pump();
      },
    );
  }

  testWidgets('chat list follows recent order and collapses project groups', (
    tester,
  ) async {
    final repository = FakeRepository()
      ..onSessions = (_, _, _, _) async => SessionPage(
        sessions: [
          for (var index = 0; index < 60; index++)
            SessionSummary(
              session: SessionRef(
                computerId: computerA.id,
                provider: Provider.codex,
                environment: 'local',
                id: 'chat-$index',
              ),
              title: 'chat-$index',
              cwd: '/project',
              updatedAt: '${index == 19 ? 999 : 100 - index}',
              status: 'idle',
              backend: 'desktop',
              pinned: index == 2,
              metadata: jsonEncode({
                'recency': 100 - index,
                'projectKey': index.isEven ? 'project-a' : 'project-b',
                'projectName': index.isEven ? 'Project A' : 'Project B',
              }),
            ),
        ],
        notice: '',
        nextOffset: null,
      );
    final model = BridgeViewModel(repository);
    await model.initialize();
    await model.selectComputer(computerA);
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: model),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('chat-2')).dy,
      lessThan(tester.getTopLeft(find.text('chat-0')).dy),
    );
    model.setPresentation('groupByProject', true);
    await tester.pumpAndSettle();
    final group = find.byKey(const ValueKey('project-group-project-a'));
    expect(group, findsOneWidget);
    expect(find.text('chat-0'), findsOneWidget);
    await tester.tap(group);
    await tester.pumpAndSettle();
    expect(find.text('chat-0'), findsNothing);
    model.setPresentation('groupByProject', false);
    await tester.pumpAndSettle();
    expect(find.text('chat-0'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
    await tester.pump();
  });

  for (final archived in [0, 1, false, true]) {
    testWidgets('session menu accepts list archived=$archived', (tester) async {
      await _checkMenu(
        tester,
        listMetadata: {'archived': archived},
        archived: archived == 1 || archived == true,
      );
    });
  }

  testWidgets('session menu reads the gateway bridgePinned field', (
    tester,
  ) async {
    await _checkMenu(
      tester,
      listMetadata: {'bridgePinned': true},
      archived: false,
      pinned: true,
    );
  });

  testWidgets('numeric snapshot flags override list metadata', (tester) async {
    await _checkMenu(
      tester,
      listMetadata: {'archived': false},
      snapshotMetadata: {
        'session': {'archived': 1, 'pinned': 1},
      },
      archived: true,
      pinned: true,
    );
  });

  testWidgets('false snapshot flags override archived and pinned list state', (
    tester,
  ) async {
    await _checkMenu(
      tester,
      listMetadata: {'archived': 1},
      listPinned: true,
      snapshotMetadata: {
        'session': {'archived': false, 'pinned': 0},
      },
      archived: false,
    );
  });
}

Future<void> _checkMenu(
  WidgetTester tester, {
  required Map<String, Object?> listMetadata,
  Map<String, Object?> snapshotMetadata = const {},
  required bool archived,
  bool pinned = false,
  bool listPinned = false,
}) async {
  final repository = _MenuRepository();
  repository.onSessions = (_, _, _, _) async => SessionPage(
    sessions: [
      SessionSummary(
        session: sessionA,
        title: 'A quieter workspace',
        cwd: '/work/bridge',
        updatedAt: '2026-11-14',
        status: 'idle',
        backend: 'desktop',
        pinned: listPinned,
        metadata: jsonEncode(listMetadata),
      ),
    ],
    nextOffset: null,
    notice: '',
  );
  repository.onSnapshot = (session) async =>
      _snapshot(session, snapshotMetadata);
  final model = BridgeViewModel(repository);
  await model.initialize();
  await model.selectComputer(computerA);
  await tester.pumpWidget(BridgeApp(repository: repository, viewModel: model));
  await tester.pumpAndSettle();

  for (var attempt = 0; attempt < 2; attempt++) {
    await tester.longPress(find.text('A quieter workspace'));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Send management'), findsOneWidget);
    expect(find.text(pinned ? 'Unpin chat' : 'Pin chat'), findsOneWidget);
    final archiveAction = find.text(
      archived ? 'Restore chat' : 'Stop and archive…',
    );
    expect(archiveAction, findsOneWidget);
    Navigator.of(tester.element(find.text('Send management'))).pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  expect(repository.sends, 0);
  expect(repository.stops, 0);
  expect(repository.resumedSessions, isEmpty);
  await tester.pumpWidget(const SizedBox.shrink());
  model.dispose();
  await tester.pump();
}

SessionSnapshot _snapshot(SessionRef session, Map<String, Object?> metadata) {
  final base = snapshotFor(session);
  return SessionSnapshot(
    session: base.session,
    title: base.title,
    cwd: base.cwd,
    connected: base.connected,
    running: base.running,
    status: base.status,
    model: base.model,
    effort: base.effort,
    capabilities: base.capabilities,
    approvals: base.approvals,
    history: base.history,
    controlToken: base.controlToken,
    accountIdentity: base.accountIdentity,
    sequence: base.sequence,
    notice: base.notice,
    metadata: jsonEncode(metadata),
  );
}

class _MenuRepository extends FakeRepository {
  @override
  Future<BusinessReply> sessionCommand(
    SessionSnapshot snapshot,
    String id,
    SessionCommand command,
    Map<String, dynamic> parameters,
  ) async => BusinessReply(
    outcome: OperationOutcome(id: id, kind: OutcomeKind.accepted, message: ''),
    data: '{}',
  );
}

class _DelayedArchiveRepository extends MobileParityRepository {
  final reply = Completer<BusinessReply>();
  int submissions = 0;

  @override
  Future<BusinessReply> sessionCommand(
    SessionSnapshot snapshot,
    String id,
    SessionCommand command,
    Map<String, dynamic> parameters,
  ) {
    if (command == SessionCommand.archive) {
      submissions++;
      return reply.future;
    }
    return super.sessionCommand(snapshot, id, command, parameters);
  }
}
