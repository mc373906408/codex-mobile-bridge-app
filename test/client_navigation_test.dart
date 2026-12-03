import 'dart:async';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/ui/business/appearance_settings.dart';
import 'package:bridge_mobile/ui/navigation/app_navigation.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';

class _Clients extends FakeRepository {
  final reads = <Provider>[];
  @override
  Future<SessionPage> sessions(
    Computer computer,
    Provider provider,
    String query,
    int offset,
  ) {
    reads.add(provider);
    return super.sessions(computer, provider, query, offset);
  }
}

class _PrefetchedClients extends _Clients {
  Completer<SessionPage>? pendingTitles;
  @override
  Future<SessionPage> sessions(
    Computer computer,
    Provider provider,
    String query,
    int offset,
  ) async {
    reads.add(provider);
    if (provider == Provider.deepseek && pendingTitles != null) {
      return pendingTitles!.future;
    }
    return page(computer, provider);
  }

  SessionPage page(Computer computer, Provider provider) => SessionPage(
    sessions: [
      for (var i = 0; i < 35; i++)
        SessionSummary(
          session: SessionRef(
            computerId: computer.id,
            provider: provider,
            environment: 'local',
            id: '$i',
          ),
          title: '${provider.name} prefetched $i',
          cwd: '/fixture',
          updatedAt: '',
          status: 'idle',
          backend: 'desktop',
          metadata: i == 0 ? '{"archived":true}' : '{}',
        ),
    ],
    notice: '',
    nextOffset: null,
  );
}

Future<BridgeViewModel> _open(WidgetTester tester, _Clients repository) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final model = BridgeViewModel(repository);
  await model.initialize();
  await model.selectComputer(computerA);
  await tester.pumpWidget(BridgeApp(repository: repository, viewModel: model));
  await tester.pumpAndSettle();
  return model;
}

Future<void> _close(WidgetTester tester, BridgeViewModel model) async {
  await tester.pumpWidget(const SizedBox.shrink());
  model.dispose();
  await tester.pump();
}

void main() {
  testWidgets('client swipes preview locally and commit only beyond 60px', (
    tester,
  ) async {
    final repository = _Clients();
    final model = await _open(tester, repository);
    final initial = model.provider, reads = repository.reads.length;
    final start =
        tester.getTopLeft(find.byKey(const Key('client-list-swipe'))) +
        const Offset(195, 180);
    final heading = tester.getTopLeft(
      find.byKey(const Key('session-list-header')),
    );
    final short = await tester.startGesture(start);
    await short.moveBy(const Offset(-45, 0));
    await tester.pump();
    expect(repository.reads.length, reads);
    expect(model.provider, initial);
    expect(
      tester.getTopLeft(find.byKey(const Key('session-list-header'))),
      heading,
    );
    await short.up();
    await tester.pumpAndSettle();
    expect(model.provider, initial);
    expect(repository.reads.length, reads);
    final swipe = await tester.startGesture(start);
    await swipe.moveBy(const Offset(-90, 0));
    await tester.pump();
    expect(repository.reads.length, reads);
    await swipe.up();
    await tester.pumpAndSettle();
    expect(model.provider, Provider.claude);
    expect(repository.reads.skip(reads).first, Provider.claude);
    expect(
      repository.reads
          .skip(reads)
          .where((value) => value == Provider.claude)
          .length,
      1,
    );
    await tester.dragFrom(start, const Offset(90, 0));
    await tester.pumpAndSettle();
    expect(model.provider, initial);
    final edgeReads = repository.reads.length;
    await tester.dragFrom(start, const Offset(90, 0));
    await tester.pumpAndSettle();
    expect(model.provider, initial);
    expect(repository.reads.length, edgeReads);
    await _close(tester, model);
  });

  testWidgets(
    'inactive client title previews are bounded, passive and invalidated',
    (tester) async {
      final repository = _PrefetchedClients();
      final model = await _open(tester, repository);
      final claude = model.clients.firstWhere(
        (client) => client.provider == Provider.claude,
      );
      final deepseek = model.clients.firstWhere(
        (client) => client.provider == Provider.deepseek,
      );
      await model.selectClient(claude);
      await tester.pumpAndSettle();
      final titles = model.clientListPreviewTitles(deepseek);
      expect(titles.length, 30);
      expect(titles.first, 'deepseek prefetched 1');
      expect(titles.last, 'deepseek prefetched 30');
      final reads = repository.reads.length;
      final start =
          tester.getTopLeft(find.byKey(const Key('client-list-swipe'))) +
          const Offset(195, 180);
      final drag = await tester.startGesture(start);
      await drag.moveBy(const Offset(-45, 0));
      await tester.pump();
      expect(find.text('deepseek prefetched 1'), findsOneWidget);
      expect(repository.reads.length, reads);
      await drag.up();
      await tester.pumpAndSettle();
      expect(repository.reads.length, reads);
      model.clearChatCaches();
      expect(model.clientListPreviewTitles(deepseek), isEmpty);
      repository.pendingTitles = Completer<SessionPage>();
      await model.refreshSessions();
      await tester.pump();
      await model.setForeground(false);
      repository.pendingTitles!.complete(
        repository.page(computerA, Provider.deepseek),
      );
      await tester.pumpAndSettle();
      expect(model.clientListPreviewTitles(deepseek), isEmpty);
      await _close(tester, model);
    },
  );

  testWidgets(
    'client swipes yield to scrolling, screen edges, settings and multiple fingers',
    (tester) async {
      final repository = _Clients();
      final model = await _open(tester, repository);
      final initial = model.provider;
      final top = tester.getTopLeft(find.byKey(const Key('client-list-swipe')));
      await tester.dragFrom(
        top + const Offset(195, 180),
        const Offset(-35, -95),
      );
      await tester.pumpAndSettle();
      await tester.dragFrom(
        top + const Offset(380, 180),
        const Offset(-120, 0),
      );
      await tester.pumpAndSettle();
      final first = await tester.startGesture(
        top + const Offset(195, 180),
        pointer: 1,
      );
      await first.moveBy(const Offset(-25, 0));
      final second = await tester.startGesture(
        top + const Offset(180, 220),
        pointer: 2,
      );
      await first.moveBy(const Offset(-100, 0));
      await first.up();
      await second.up();
      await tester.pumpAndSettle();
      expect(model.provider, initial);
      model.setClientNavigationPreference('swipe', false);
      await tester.pump();
      await tester.dragFrom(
        top + const Offset(195, 180),
        const Offset(-120, 0),
      );
      await tester.pumpAndSettle();
      expect(model.provider, initial);
      expect(repository.reads, [initial]);
      await _close(tester, model);
    },
  );

  testWidgets(
    'header switches the client without crowding the primary navigation',
    (tester) async {
      final repository = _Clients();
      final model = await _open(tester, repository);
      expect(
        tester.getRect(find.byKey(const Key('client-list-swipe'))).bottom,
        closeTo(tester.getRect(find.byType(BridgeTabBar)).top, .01),
      );
      for (final tab in ['computers', 'chats', 'settings']) {
        expect(find.byKey(ValueKey('tab-$tab')).hitTestable(), findsOneWidget);
      }
      await tester.tap(find.byKey(const Key('provider-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('provider-option-claude')));
      await tester.pumpAndSettle();
      expect(model.provider, Provider.claude);
      expect(
        repository.reads.where((value) => value == Provider.claude),
        hasLength(1),
      );
      expect(
        find.byKey(const ValueKey('tab-chats')).hitTestable(),
        findsOneWidget,
      );

      final navigatorContext = tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .context;
      final dialog = openAppearanceSettings(navigatorContext, model);
      await tester.pumpAndSettle();
      expect(find.text('Hide icons'), findsNothing);
      expect(find.text('Show icons'), findsNothing);
      expect(find.text('Bottom app switcher'), findsNothing);
      const key = 'swipe';
      final checkbox = find.byKey(const ValueKey('appearance-swipe-clients'));
      await tester.ensureVisible(checkbox);
      await tester.tap(checkbox);
      await tester.pumpAndSettle();
      expect(model.clientNavigationPreference(key), isFalse);
      await tester.binding.handlePopRoute();
      await dialog;
      await tester.pumpAndSettle();
      await model.selectComputer(computerB);
      expect(model.clientNavigationPreference(key), isTrue);
      await model.selectComputer(computerA);
      expect(model.clientNavigationPreference(key), isFalse);
      await _close(tester, model);
      final restored = BridgeViewModel(repository);
      await restored.initialize();
      await restored.selectComputer(computerA);
      expect(restored.clientNavigationPreference(key), isFalse);
      restored.dispose();
      await tester.pump(const Duration(milliseconds: 1));
    },
  );
}
