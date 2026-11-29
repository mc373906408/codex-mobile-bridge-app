import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';

void main() {
  testWidgets(
    'offline submit replaces only its saved draft; pending messages stay editable',
    (tester) async {
      final repository = _OutboxFixture();
      final model = BridgeViewModel(repository);
      await model.initialize();
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      final composer = find.byKey(const Key('composer'));
      await tester.enterText(composer, 'Compose without a connection');
      await tester.pump();
      repository.goOffline();
      await tester.pumpAndSettle();

      expect(model.canStoreOfflineMessage, isTrue);
      expect(
        tester.widget<TextField>(composer).decoration!.hintText,
        'Write offline, send when connected',
      );
      expect(find.text('Save to outbox'), findsOneWidget);
      await tester.tap(find.byKey(const Key('composer-submit')));
      await tester.pumpAndSettle();
      expect(repository.rows.single.text, 'Compose without a connection');
      expect(find.text('Pending · Waiting for connection'), findsOneWidget);
      expect(tester.widget<TextField>(composer).controller!.text, isEmpty);
      expect(repository.sends, 0);

      await tester.enterText(composer, 'Another draft');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(OutlinedButton, 'Edit'));
      await tester.pumpAndSettle();
      expect(find.text('Edit outbox message'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'Edit saved message');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(repository.rows.single.text, 'Edit saved message');
      expect(model.draftText, 'Another draft');
      await tester.tap(find.widgetWithText(OutlinedButton, 'Withdraw'));
      await tester.pumpAndSettle();
      expect(repository.rows, isEmpty);
      expect(model.draftText, 'Another draft');
      expect(repository.sends, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pumpAndSettle();
    },
  );

  testWidgets('a checking item never exposes edit or withdrawal', (
    tester,
  ) async {
    final repository = _OutboxFixture()
      ..rows.add(
        const OfflineMessage(
          id: 'checking-1',
          text: 'Original send',
          state: 'checking',
          createdAt: 1,
          error: '',
          attachmentCount: 0,
        ),
      );
    final model = BridgeViewModel(repository);
    await model.initialize();
    await model.selectComputer(computerA);
    await model.openSession(sessionA);
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: model),
    );
    await tester.pumpAndSettle();
    expect(find.text('Delivery unconfirmed'), findsOneWidget);
    expect(
      find.text('Check the original conversation for the delivery result.'),
      findsOneWidget,
    );
    expect(find.widgetWithText(OutlinedButton, 'Edit'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, 'Withdraw'), findsNothing);
    repository.emit(snapshotFor(sessionA, account: 'another-coding-account'));
    await tester.pumpAndSettle();
    expect(find.text('Original send'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
    await tester.pumpAndSettle();
  });
}

class _OutboxFixture extends FakeRepository {
  final rows = <OfflineMessage>[];

  @override
  bool get supportsOfflineDelivery => true;

  @override
  Future<bool> verifyOfflineDelivery(
    SessionRef session,
    String account,
  ) async => account == 'account-a';

  @override
  Future<List<OfflineMessage>> offlineMessages(
    SessionRef session,
    String account,
  ) async => account == 'account-a' ? [...rows] : [];

  @override
  Future<int> enqueueOffline(
    SessionRef session,
    String account,
    Draft draft,
    String locale,
  ) async {
    expect((await this.draft(session, account)).text, draft.text);
    rows.add(
      OfflineMessage(
        id: newId(),
        text: draft.text,
        state: 'pending',
        createdAt: 1,
        error: '',
        attachmentCount: 0,
      ),
    );
    final next = draft.revision + 1;
    await saveDraft(
      session,
      account,
      Draft(text: '', attachments: const [], revision: next),
    );
    return next;
  }

  @override
  Future<void> changeOffline(
    SessionRef session,
    String account,
    String id,
    String? text,
  ) async {
    final index = rows.indexWhere((row) => row.id == id);
    final previous = rows[index];
    if (text == null) {
      rows.removeAt(index);
    } else {
      rows[index] = OfflineMessage(
        id: id,
        text: text,
        state: previous.state,
        createdAt: previous.createdAt,
        error: '',
        attachmentCount: previous.attachmentCount,
      );
    }
  }

  void goOffline() {
    for (final entry in streams.entries) {
      entry.value.add(
        GatewayEvent(
          subscriptionId: entry.key,
          message: 'Connection interrupted',
          authenticationRequired: false,
        ),
      );
    }
  }
}
