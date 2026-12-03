import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';
import 'support/mobile_navigation.dart';
import 'support/fake_notifications.dart';

import 'package:bridge_mobile/notifications/notification_controller.dart';

class _InboxRepository extends FakeRepository {
  @override
  Future<List<InboxEntry>> inbox(Computer computer) async => const [
    InboxEntry(id: 'compact-inbox', title: 'Ready', body: 'Review complete'),
  ];
}

Future<void> closeApp(WidgetTester tester, BridgeViewModel model) async {
  await tester.pumpWidget(const SizedBox.shrink());
  model.dispose();
  await tester.pump();
}

void main() {
  for (final width in [320.0, 390.0]) {
    for (final locale in ['zh', 'en']) {
      testWidgets('compact chat header groups controls at $width in $locale', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final repository = FakeRepository();
        final model = BridgeViewModel(repository);
        await model.initialize();
        model.setAppearance(locale: locale);
        await model.selectComputer(computerA);
        await tester.pumpWidget(
          BridgeApp(repository: repository, viewModel: model),
        );
        await tester.pumpAndSettle();
        final header = tester.getRect(
          find.byKey(const Key('session-list-header')),
        );
        final picker = tester.getRect(find.byKey(const Key('provider-picker')));
        final search = tester.getRect(find.byType(TextFormField));
        expect(header.height, lessThan(170));
        expect(picker.top, header.top + 10);
        expect(search.top, greaterThan(picker.bottom));
        expect(search.left, picker.left);
        expect(search.right, lessThanOrEqualTo(header.right - 16));
        for (final key in ['new-chat']) {
          final button = find.byKey(ValueKey(key));
          expect(header.contains(tester.getCenter(button)), isTrue);
          expect(tester.getCenter(button).dy, picker.center.dy);
        }
        expect(find.byKey(const Key('chats-title')), findsNothing);
        expect(find.text('Studio'), findsOneWidget);
        expect(find.byKey(const Key('home-button')), findsNothing);
        expect(tester.takeException(), isNull);
        await closeApp(tester, model);
      });
    }
  }

  testWidgets(
    'agent dropdown overlays the list and back preserves its search',
    (tester) async {
      final repository = FakeRepository();
      final model = BridgeViewModel(repository);
      await model.initialize();
      await model.selectComputer(computerA);
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'review');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      final rowBefore = tester.getRect(find.text('A quieter workspace'));
      final picker = find.byKey(const Key('provider-picker'));
      final pickerBefore = tester.getRect(picker);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('provider-option-claude')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('provider-option-deepseek')),
        findsOneWidget,
      );
      expect(tester.getRect(picker), pickerBefore);
      expect(tester.getRect(find.text('A quieter workspace')), rowBefore);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('provider-option-claude')),
        findsNothing,
      );
      expect(model.computer, computerA);
      expect(model.provider, Provider.codex);
      expect(model.query, 'review');
      expect(picker, findsOneWidget);

      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('provider-option-codex')));
      await tester.pumpAndSettle();
      expect(model.query, 'review');

      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('provider-option-claude')));
      await tester.pumpAndSettle();
      expect(model.provider, Provider.claude);
      expect(model.computer, computerA);
      expect(model.query, isEmpty);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(
        find.byKey(const ValueKey('provider-option-claude')),
        findsNothing,
      );
      expect(repository.sends + repository.creates + repository.stops, 0);
      expect(tester.takeException(), isNull);
      await closeApp(tester, model);
    },
  );

  testWidgets('an open agent dropdown cannot switch during a write', (
    tester,
  ) async {
    final repository = FakeRepository();
    final model = BridgeViewModel(repository);
    await model.initialize();
    await model.selectComputer(computerA);
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: model),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('provider-picker')));
    await tester.pumpAndSettle();
    model.busy = true;
    await tester.tap(find.byKey(const ValueKey('provider-option-claude')));
    await tester.pumpAndSettle();
    expect(model.provider, Provider.codex);
    expect(model.computer, computerA);
    expect(repository.sends + repository.creates + repository.stops, 0);
    expect(tester.takeException(), isNull);
    await closeApp(tester, model);
  });

  testWidgets('the inbox keeps unread entries until an event is opened', (
    tester,
  ) async {
    final repository = _InboxRepository();
    repository.onNotificationEvents = (_) async => const NotificationBatch(
      enabled: true,
      scope: 'account',
      events: [
        NotificationEvent(id: 'compact-inbox', kind: 'request', createdAt: 100),
      ],
    );
    final model = BridgeViewModel(repository);
    await model.initialize();
    await model.selectComputer(computerA);
    final notifications = NotificationController(
      repository,
      FakeNotificationBridge(),
    );
    await tester.pumpWidget(
      BridgeApp(
        repository: repository,
        viewModel: model,
        notifications: notifications,
      ),
    );
    await tester.pumpAndSettle();
    await notifications.pollNow();
    await tester.pumpAndSettle();
    expect(
      notifications.inbox.any((entry) => !model.readInbox.contains(entry.id)),
      isTrue,
    );
    await selectDestination(tester, 'inbox');
    expect(find.textContaining('Review complete'), findsNWidgets(2));
    expect(model.readInbox, isEmpty);
    await tester.tap(
      find.byKey(
        ValueKey(notificationReadKey(computerA.id, 'account', 'compact-inbox')),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      repository.savedPreferences.readInbox,
      contains(notificationReadKey(computerA.id, 'account', 'compact-inbox')),
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(model.computer, computerA);
    expect(find.byKey(const Key('computer-inbox')), findsOneWidget);
    await selectDestination(tester, 'chats');
    expect(find.byKey(const Key('provider-picker')), findsOneWidget);
    expect(repository.sends + repository.creates + repository.stops, 0);
    await closeApp(tester, model);
  });

  for (final locale in ['zh', 'en']) {
    testWidgets('agent dropdown fits large text on a narrow phone in $locale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repository = FakeRepository();
      final model = BridgeViewModel(repository);
      await model.initialize();
      model.setAppearance(locale: locale);
      await model.selectComputer(computerA);
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('provider-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('provider-option-deepseek')));
      await tester.pumpAndSettle();
      expect(model.provider, Provider.deepseek);
      final picker = tester.getRect(find.byKey(const Key('provider-picker')));
      expect(
        picker.bottom,
        lessThan(tester.getRect(find.byType(TextFormField)).top),
      );
      expect(
        tester.getRect(find.byKey(const Key('new-chat'))).center.dy,
        picker.center.dy,
      );
      expect(tester.takeException(), isNull);
      await closeApp(tester, model);
    });
  }
}
