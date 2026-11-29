import 'dart:async';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';
import 'support/mobile_parity_fixture.dart';

class _Repository extends MobileParityRepository {
  Completer<void>? reading;
  Completer<void>? writing;
  bool unknown = false;

  @override
  Future<String> sessionResource(
    SessionRef session,
    SessionResource resource,
    Map<String, Object?> parameters,
  ) async {
    if (resource == SessionResource.notifications) await reading?.future;
    return super.sessionResource(session, resource, parameters);
  }

  @override
  Future<BusinessReply> sessionCommand(
    SessionSnapshot snapshot,
    String id,
    SessionCommand command,
    Map<String, Object?> parameters,
  ) async {
    final result = await super.sessionCommand(
      snapshot,
      id,
      command,
      parameters,
    );
    await writing?.future;
    return unknown
        ? BusinessReply(
            outcome: OperationOutcome(
              id: id,
              kind: OutcomeKind.unknown,
              message: 'Synthetic lost reply',
            ),
            data: '{}',
          )
        : result;
  }
}

void main() {
  BridgeViewModel? active;
  Future<void> mount(WidgetTester tester, _Repository repository) async {
    active = BridgeViewModel(repository);
    await active!.initialize();
    await active!.selectComputer(computerA);
    await active!.openSession(sessionA);
    active!.editDraft('Keep original draft');
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: active),
    );
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('chat-session-menu')));
    await tester.pumpAndSettle();
    final target = find.text('Chat notification settings');
    await Scrollable.ensureVisible(tester.element(target), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  void notificationTest(String name, Future<void> Function(WidgetTester) run) {
    testWidgets(name, (tester) async {
      try {
        await run(tester);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        active?.dispose();
        active = null;
        await tester.pump();
      }
    });
  }

  notificationTest(
    'notification changes wait for save and retain the chat draft',
    (tester) async {
      final repository = _Repository();
      await mount(tester, repository);
      await open(tester);
      expect(find.text('Notification channel enabled'), findsOneWidget);
      await tester.tap(find.byKey(const Key('notification-requests')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('On').last);
      await tester.pumpAndSettle();
      expect(repository.writes, isEmpty);
      repository.writing = Completer<void>();
      await tester.tap(find.text('Save settings'));
      await tester.pumpAndSettle();
      expect(find.text('Chat notification settings'), findsOneWidget);
      expect(repository.writes.single.$1, SessionCommand.notifications);
      expect(repository.writes.single.$2, {
        'requests': 'on',
        'completion': 'off',
      });
      repository.writing!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Chat notification settings'), findsNothing);
      expect(active!.draftText, 'Keep original draft');
      expect(repository.sends, 0);
    },
  );

  notificationTest(
    'missing channel and read failure remain distinct without saving',
    (tester) async {
      final repository = _Repository()..notificationState = 'no-channel';
      await mount(tester, repository);
      await open(tester);
      expect(
        find.textContaining('No notification channel configured.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save settings'),
            )
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.byTooltip('Close notification settings'));
      await tester.pumpAndSettle();
      repository.notificationState = 'read-error';
      await open(tester);
      expect(
        find.textContaining('No notification channel configured.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save settings'),
            )
            .onPressed,
        isNull,
      );
      expect(repository.writes, isEmpty);
    },
  );

  notificationTest(
    'unknown notification save keeps fields and never repeats on rebuild',
    (tester) async {
      final repository = _Repository()..unknown = true;
      await mount(tester, repository);
      await open(tester);
      await tester.tap(find.text('Save settings'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('The operation result could not be confirmed'),
        findsOneWidget,
      );
      active!.editDraft('Changed locally');
      await tester.pumpAndSettle();
      expect(repository.writes, hasLength(1));
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save settings'),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<DropdownButton<String>>(
              find.byKey(const Key('notification-completion')),
            )
            .value,
        'off',
      );
      await tester.tap(find.byTooltip('Close notification settings'));
      await tester.pumpAndSettle();
      expect(active!.draftText, 'Changed locally');
    },
  );

  notificationTest(
    'late notification reads cannot restore a replaced account',
    (tester) async {
      final repository = _Repository()..reading = Completer<void>();
      await mount(tester, repository);
      await open(tester);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save settings'),
            )
            .onPressed,
        isNull,
      );
      repository.emit(snapshotFor(sessionA, account: 'replacement-account'));
      await tester.pumpAndSettle();
      repository.reading!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Chat notification settings'), findsNothing);
      expect(find.text('Notification channel enabled'), findsNothing);
      expect(repository.writes, isEmpty);
    },
  );
}
