import 'dart:convert';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';

const _session = SessionRef(
  computerId: 'computer-a',
  provider: Provider.antigravity,
  environment: 'local',
  id: 'synthetic-antigravity',
);

void main() {
  for (final files in [false, true]) {
    testWidgets(
      'Antigravity revert ${files ? 'includes files only when checked' : 'keeps files by default'}',
      (tester) async {
        final repo = _RevertFixture();
        final model = BridgeViewModel(repo);
        await model.initialize();
        await model.selectComputer(computerA);
        await model.openSession(_session);
        await tester.pumpWidget(BridgeApp(repository: repo, viewModel: model));
        await tester.pumpAndSettle();
        if (files) {
          model.editDraft('Leave an existing draft alone');
          await tester.pump();
        }
        final revert = find.widgetWithText(TextButton, 'Withdraw');
        await tester.tap(revert);
        await tester.pumpAndSettle();
        expect(repo.requests, isEmpty);
        expect(
          tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
          isFalse,
        );
        if (files) {
          await tester.tap(find.byType(CheckboxListTile));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.widgetWithText(FilledButton, 'Confirm revert'));
        await tester.pumpAndSettle();
        expect(repo.requests, [
          {'stepIndex': 2, 'messageId': 'a' * 64, 'conversationOnly': !files},
        ]);
        expect(
          model.draftText,
          files ? 'Leave an existing draft alone' : 'Original message',
        );
        expect(repo.sends, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        model.dispose();
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'a stale revert confirmation cannot mutate a different coding account',
    (tester) async {
      final repo = _RevertFixture();
      final model = BridgeViewModel(repo);
      await model.initialize();
      await model.selectComputer(computerA);
      await model.openSession(_session);
      await tester.pumpWidget(BridgeApp(repository: repo, viewModel: model));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Withdraw'));
      await tester.pumpAndSettle();
      repo.account = 'changed-account';
      repo.emit(await repo.snapshot(_session));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm revert'));
      await tester.pumpAndSettle();
      expect(repo.requests, isEmpty);
      expect(model.draftText, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pumpAndSettle();
    },
  );
}

class _RevertFixture extends FakeRepository {
  final requests = <Map<String, Object?>>[];
  String account = 'account-a';

  @override
  Future<SessionSnapshot> snapshot(SessionRef session) async => snapshotFor(
    session,
    account: account,
    metadata: '{"capabilities":{"revert":true}}',
    messages: requests.isEmpty
        ? [
            ChatMessage(
              id: 'revert-anchor',
              role: 'user',
              title: '',
              text: 'Original message',
              output: '',
              truncated: false,
              attachments: const [],
              metadata: jsonEncode({
                'revertStepIndex': 2,
                'revertMessageId': 'a' * 64,
              }),
            ),
          ]
        : [],
  );

  @override
  Future<BusinessReply> sessionCommand(
    SessionSnapshot snapshot,
    String id,
    SessionCommand command,
    Map<String, Object?> parameters,
  ) async {
    expect(command, SessionCommand.revert);
    expect(snapshot.accountIdentity, account);
    requests.add(parameters);
    return BusinessReply(
      outcome: OperationOutcome(
        id: id,
        kind: OutcomeKind.accepted,
        message: '',
      ),
      data: '{}',
    );
  }
}
