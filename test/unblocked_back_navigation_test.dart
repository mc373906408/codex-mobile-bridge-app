import 'dart:async';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';

const _resumable = CapabilitySet(
  send: false,
  steer: false,
  stop: false,
  approve: false,
  resume: true,
  models: false,
  attachments: false,
  arbitraryFiles: false,
);
SessionSnapshot _saved(SessionRef session) =>
    snapshotFor(session, connected: false, capabilities: _resumable);

class _SlowCancelRepository extends FakeRepository {
  final cancel = Completer<void>();
  @override
  Future<void> cancelWatch(String computerId, String subscriptionId) async {
    await cancel.future;
    await super.cancelWatch(computerId, subscriptionId);
  }
}

class _SlowCreateRepository extends FakeRepository {
  final reply = Completer<OperationOutcome>();
  @override
  Future<OperationOutcome> create(
    Computer computer,
    ProjectOption project,
    String title,
    String text,
    String id,
  ) {
    creates++;
    return reply.future;
  }
}

Future<BridgeViewModel> _model(FakeRepository repository) async {
  final model = BridgeViewModel(repository);
  await model.initialize();
  await model.selectComputer(computerA);
  return model;
}

Future<void> _tick() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'back returns before draft persistence and watch cancellation',
    () async {
      final repository = _SlowCancelRepository();
      final model = await _model(repository);
      final saving = Completer<void>();
      try {
        await model.openSession(sessionA);
        model.editDraft('Draft survives an immediate return');
        repository.onSaveDraft = (_, _, _) => saving.future;
        final leaving = model.backToSessions();
        expect(model.selected, isNull);
        await leaving.timeout(const Duration(seconds: 1));
        expect(saving.isCompleted, isFalse);
        expect(repository.cancel.isCompleted, isFalse);
        await model.openSession(sessionB);
        saving.complete();
        repository.cancel.complete();
        await _tick();
        expect(model.selected, sessionB);
        await model.backToSessions();
        await model.openSession(sessionA);
        expect(model.draftText, 'Draft survives an immediate return');
        expect(
          repository.sends +
              repository.stops +
              repository.resumedSessions.length,
          0,
        );
      } finally {
        if (!saving.isCompleted) saving.complete();
        if (!repository.cancel.isCompleted) repository.cancel.complete();
        model.dispose();
        await _tick();
      }
    },
  );

  test(
    'failed save retains draft, quotes and attachments in the original account',
    () async {
      final repository = FakeRepository();
      final model = await _model(repository);
      try {
        await model.openSession(sessionA);
        model.editDraft('Unstored original text');
        const file = Attachment(
          id: 'saved-file',
          name: 'kept.txt',
          image: false,
          source: 'upload',
        );
        model.attachments = [file];
        model.addQuote('Original quote', 'source');
        final original = model.draftOptions;
        repository.onSaveDraft = (_, _, _) async =>
            throw StateError('Disk full');
        await model.backToSessions();
        await _tick();
        expect(model.selected, isNull);
        await model.openSession(sessionA);
        expect(model.draftText, 'Unstored original text');
        expect(model.draftOptions, original);
        expect(model.attachments, [file]);
        expect(model.canSend, isFalse);
        await model.backToSessions();
        repository.onSnapshot = (session) async =>
            snapshotFor(session, account: 'other-account');
        await model.openSession(sessionA);
        expect(model.draftText, isEmpty);
        expect(model.quotes, isEmpty);
        await model.backToSessions();
        repository.onSnapshot = (session) async => snapshotFor(session);
        await model.openSession(sessionA);
        expect(model.draftText, 'Unstored original text');
        repository.onSaveDraft = null;
        await model.flushDraft();
        expect(
          (await repository.draft(sessionA, 'account-a')).text,
          'Unstored original text',
        );
      } finally {
        model.dispose();
        await _tick();
      }
    },
  );

  test('late activation stays with its session and cannot unlock or reopen another', () async {
    final repository = FakeRepository()
      ..onSnapshot = (session) async => _saved(session);
    final responses = <SessionRef, Completer<OperationOutcome>>{};
    repository.onResume = (value, _) =>
        (responses[value.session] = Completer<OperationOutcome>()).future;
    final model = await _model(repository);
    try {
      final first = model.openSession(sessionA, activate: true);
      while (!responses.containsKey(sessionA)) {
        await _tick();
      }
      await model.backToSessions();
      expect(model.busy, isFalse);
      final second = model.openSession(sessionB, activate: true);
      while (!responses.containsKey(sessionB)) {
        await _tick();
      }
      responses[sessionA]!.complete(repository.accepted('first'));
      await first;
      expect(model.selected, sessionB);
      expect(model.connectingSession, isTrue);
      expect(model.busy, isTrue);
      await model.backToSessions();
      await model.openSession(sessionB, activate: true);
      expect(repository.resumedSessions, hasLength(2));
      await model.backToSessions();
      responses[sessionB]!.complete(
        const OperationOutcome(
          id: 'second',
          kind: OutcomeKind.unknown,
          message: 'Unconfirmed',
        ),
      );
      await second;
      expect(model.selected, isNull);
      await model.openSession(sessionB, activate: true);
      expect(repository.resumedSessions, hasLength(2));
      expect(model.hasPendingSessionConnection, isTrue);
      expect(repository.stops + repository.sends, 0);
    } finally {
      model.dispose();
      await _tick();
    }
  });

  test(
    'closing creation keeps its receipt but does not open the late new chat',
    () async {
      final repository = _SlowCreateRepository();
      final model = await _model(repository);
      var visible = true;
      try {
        final project = (await repository.projects(
          computerA,
          Provider.codex,
          'local',
        )).first;
        final creating = model.createChat(
          project,
          'New chat',
          'First message',
          reveal: () => visible,
        );
        await _tick();
        expect(repository.creates, 1);
        visible = false;
        repository.reply.complete(
          const OperationOutcome(
            id: 'created',
            kind: OutcomeKind.accepted,
            message: '',
            createdSession: sessionB,
          ),
        );
        await creating;
        expect(model.selected, isNull);
        expect(repository.creates, 1);
        expect(repository.stops, 0);
      } finally {
        model.dispose();
        await _tick();
      }
    },
  );

  test('foreground reconnect cannot reopen a chat after back', () async {
    final repository = FakeRepository();
    final model = await _model(repository);
    try {
      await model.openSession(sessionA);
      await model.setForeground(false);
      final reply = Completer<AuthStatus>();
      repository.onConnect = (_) => reply.future;
      final resuming = model.setForeground(true);
      await _tick();
      await model.backToSessions();
      reply.complete(authenticatedStatus);
      await resuming;
      expect(model.selected, isNull);
      expect(repository.resumedSessions, isEmpty);
    } finally {
      model.dispose();
      await _tick();
    }
  });

  for (final kind in [OutcomeKind.accepted, OutcomeKind.unknown]) {
    test(
      'back during send preserves the $kind outcome without reopening',
      () async {
        final repository = FakeRepository();
        final model = await _model(repository);
        final started = Completer<void>(),
            reply = Completer<OperationOutcome>();
        repository.onSend = (_, _) {
          started.complete();
          return reply.future;
        };
        try {
          await model.openSession(sessionA);
          model.editDraft('Message in flight');
          final sending = model.send();
          await started.future;
          await model.backToSessions();
          expect(model.selected, isNull);
          reply.complete(
            OperationOutcome(id: 'sent', kind: kind, message: 'Unconfirmed'),
          );
          await sending;
          expect(model.selected, isNull);
          await model.openSession(sessionA);
          expect(
            model.draftText,
            kind == OutcomeKind.accepted ? '' : 'Message in flight',
          );
          expect(repository.sends, 1);
          expect(repository.stops, 0);
        } finally {
          model.dispose();
          await _tick();
        }
      },
    );
  }

  test('late accepted send cannot clear a newer reopened draft', () async {
    final repository = FakeRepository();
    final model = await _model(repository);
    final submitted = Completer<void>(), reply = Completer<OperationOutcome>();
    final draftRead = Completer<void>(), oldDraft = Completer<Draft>();
    repository.onSend = (_, _) {
      submitted.complete();
      return reply.future;
    };
    try {
      await model.openSession(sessionA);
      model.editDraft('Submitted text');
      final sending = model.send();
      await submitted.future;
      await model.backToSessions();
      await _tick();
      final saved = await repository.draft(sessionA, 'account-a');
      repository.onDraft = (_, _) {
        draftRead.complete();
        return oldDraft.future;
      };
      reply.complete(repository.accepted('sent'));
      await draftRead.future;
      repository.onDraft = null;
      await model.openSession(sessionA, returning: true);
      model.editDraft('New text after returning');
      oldDraft.complete(saved);
      await sending;
      expect(model.selected, sessionA);
      expect(model.draftText, 'New text after returning');
      await model.flushDraft();
      expect(
        (await repository.draft(sessionA, 'account-a')).text,
        'New text after returning',
      );
      expect(repository.sends, 1);
    } finally {
      model.dispose();
      await _tick();
    }
  });

  for (final action in ['arrow', 'system', 'edge']) {
    testWidgets(
      '$action returns while activation is blocked and keeps primary navigation',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final repository = FakeRepository()
          ..onSnapshot = (session) async => _saved(session);
        final reply = Completer<OperationOutcome>();
        repository.onResume = (_, _) => reply.future;
        final model = await _model(repository);
        Future<void>? opening;
        try {
          await tester.pumpWidget(
            BridgeApp(repository: repository, viewModel: model),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('bridge-mobile-menu')), findsNothing);
          opening = model.openSession(sessionA, activate: true);
          for (var i = 0; i < 12 && !model.connectingSession; i++) {
            await tester.pump(const Duration(milliseconds: 25));
          }
          expect(model.connectingSession, isTrue);
          model.reportError(StateError('Connection is still waiting'));
          await tester.pump();
          expect(
            find.byKey(const Key('tab-computers')).hitTestable(),
            findsNothing,
          );
          if (action == 'arrow') {
            expect(
              find.byKey(const Key('chat-back')).hitTestable(),
              findsOneWidget,
            );
            expect(
              tester
                  .widget<IconButton>(find.byKey(const Key('chat-back')))
                  .onPressed,
              isNotNull,
            );
            await tester.tap(find.byKey(const Key('chat-back')));
          } else if (action == 'edge') {
            await tester.dragFrom(const Offset(5, 400), const Offset(120, 0));
          } else {
            await tester.binding.handlePopRoute();
          }
          await tester.pump();
          expect(model.selected, isNull);
          expect(
            find.byKey(const Key('tab-computers')).hitTestable(),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('tab-computers')));
          await tester.pump();
          reply.complete(repository.accepted('late'));
          await tester.pumpAndSettle();
          await opening;
          expect(model.selected, isNull);
          expect(
            find.byKey(ValueKey('computer-card-${computerA.id}')),
            findsOneWidget,
          );
          expect(repository.stops + repository.sends, 0);
          expect(tester.takeException(), isNull);
        } finally {
          if (!reply.isCompleted) {
            reply.complete(repository.accepted('teardown'));
          }
          await tester.pumpWidget(const SizedBox.shrink());
          model.dispose();
          await tester.pump();
        }
      },
    );
  }
}
