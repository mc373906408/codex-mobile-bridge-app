import 'dart:async';
import 'dart:convert';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/l10n/strings.dart';
import 'package:bridge_mobile/ui/business/appearance_settings.dart';
import 'package:bridge_mobile/ui/business/common.dart';
import 'package:bridge_mobile/ui/message_card.dart';
import 'package:bridge_mobile/ui/pages/offline_history_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';
import 'support/mobile_navigation.dart';

void main() {
  test('local business scope rejects network resources and writes', () async {
    final model = BridgeViewModel(_ArchiveFixture());
    var allowed = true;
    final scope = SessionBusiness.local(
      model,
      snapshotFor(sessionA),
      () => allowed,
    );
    expect(await scope.read(SessionResource.catalog), isEmpty);
    expect(await scope.read(SessionResource.accountQuota), isEmpty);
    await expectLater(scope.read(SessionResource.files), throwsStateError);
    await expectLater(
      scope.write(SessionCommand.settings, {'model': 'synthetic'}),
      throwsStateError,
    );
    allowed = false;
    await expectLater(scope.read(SessionResource.catalog), throwsStateError);
    model.dispose();
  });

  testWidgets(
    'single computer archive enters the reader without another account picker',
    (tester) async {
      final repository = _RetainedFixture('expired', computerId: computerA.id);
      final model = BridgeViewModel(repository);
      await model.initialize();
      await model.selectComputer(computerA);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: OfflineHistoryEntry(
              model: model,
              computer: computerA,
              strings: const Strings(Locale('en')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Offline chats'));
      await tester.pumpAndSettle();
      expect(find.text('Retained offline history'), findsNothing);
      expect(find.text('Saved synthetic chat'), findsOneWidget);
      expect(repository.authorizations, 1);
      expect(repository.connects, 1);
      expect(repository.sends, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pump();
    },
  );

  for (final status in ['valid', 'loggedOut', 'expired', 'unlinked']) {
    testWidgets('retained $status account reads without a saved computer', (
      tester,
    ) async {
      final repository = _RetainedFixture(status);
      final model = await _settingsModel(tester, repository);
      _settingsPicker(tester, model);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Removed computer'));
      await tester.pumpAndSettle();
      expect(repository.authorizations, 1);
      expect(repository.connects, 1);
      await tester.tap(find.text('Saved synthetic chat'));
      await tester.pumpAndSettle();
      expect(find.text('Offline record'), findsOneWidget);
      expect(find.byKey(const Key('composer')), findsNothing);
      repository.lease!.invalidate();
      await tester.pumpAndSettle();
      expect(find.text('Offline record'), findsNothing);
      expect(find.text('Saved synthetic chat'), findsNothing);
      expect(repository.sends, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pump();
    });
  }
  for (final status in ['revoked', 'unknownRejected']) {
    testWidgets(
      'retained $status account cannot prompt for device authorization',
      (tester) async {
        final repository = _RetainedFixture(status);
        final model = await _settingsModel(tester, repository);
        _settingsPicker(tester, model);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Removed computer'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Reconnect with the original account'),
          findsOneWidget,
        );
        expect(repository.authorizations, 0);
        expect(repository.offlineReads, 0);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        model.dispose();
        await tester.pump();
      },
    );
  }
  for (final outcome in ['cancel', 'background', 'revoked']) {
    testWidgets('retained authorization $outcome never exposes a late result', (
      tester,
    ) async {
      final repository = _RetainedFixture('unlinked');
      final pending = Completer<bool>();
      repository.authenticate = pending.future;
      final model = await _settingsModel(tester, repository);
      _settingsPicker(tester, model);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Removed computer'));
      await tester.pumpAndSettle();
      if (outcome == 'background') {
        await model.setForeground(false);
        await tester.pump();
        await model.setForeground(true);
      } else if (outcome == 'revoked') {
        repository.invalidate(
          const Computer(id: 'removed-computer', name: '', baseUrl: ''),
        );
      }
      pending.complete(outcome != 'cancel');
      await tester.pumpAndSettle();
      expect(find.text('Saved synthetic chat'), findsNothing);
      expect(repository.offlineReads, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pump();
    });
  }

  testWidgets('settings reads another computer without connecting or writing', (
    tester,
  ) async {
    final repository = _ArchiveFixture();
    final model = await _settingsModel(tester, repository);
    await selectDestination(tester, 'settings');
    await tester.tap(find.text('Retained offline history'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Workshop'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Saved synthetic chat'));
    await tester.pumpAndSettle();
    expect(find.text('Offline record'), findsOneWidget);
    expect(find.byKey(const Key('composer')), findsNothing);
    expect(model.computer, computerA);
    expect(repository.historyComputers, [computerB]);
    expect(repository.connects, 1);
    expect(repository.sends, 0);
    expect(repository.clears, isEmpty);
    repository.invalidate(computerB);
    await tester.pumpAndSettle();
    expect(find.text('Offline record'), findsNothing);
    expect(find.text('Saved synthetic chat'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
    await tester.pump();
  });

  testWidgets('late local history cannot restore a revoked reader', (
    tester,
  ) async {
    final repository = _ArchiveFixture();
    final pending = Completer<HistoryPage>();
    repository.localRead = (_, _, _) => pending.future;
    final model = await _settingsModel(tester, repository);
    _settingsPicker(tester, model);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Workshop'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Saved synthetic chat'));
    await tester.pump();
    repository.invalidate(computerB);
    pending.complete(
      HistoryPage(
        messages: [message('late', 'Private old account')],
        hasMore: false,
        epoch: 'old',
        reset: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Private old account'), findsNothing);
    expect(find.text('Saved synthetic chat'), findsNothing);
    expect(repository.connects, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
    await tester.pump();
  });

  testWidgets(
    'clear selects computers and cancellation never changes storage',
    (tester) async {
      final repository = _ArchiveFixture();
      final model = await _settingsModel(tester, repository);
      _settingsPicker(tester, model, clear: true);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Continue'))
            .onPressed,
        isNull,
      );
      await tester.tap(
        find.byKey(const ValueKey(('clear-offline', 'computer-b'))),
      );
      await tester.pump();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('All dates'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(repository.clears, isEmpty);

      _settingsPicker(tester, model, clear: true);
      await tester.pumpAndSettle();
      for (final computer in [computerA, computerB]) {
        await tester.tap(find.byKey(ValueKey(('clear-offline', computer.id))));
      }
      await tester.pump();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('All dates'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();
      expect(repository.clears, [
        (computerA, -0x8000000000000000, 0x7fffffffffffffff),
        (computerB, -0x8000000000000000, 0x7fffffffffffffff),
      ]);
      expect(repository.connects, 1);
      expect(model.computer, computerA);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pump();
    },
  );

  testWidgets('date cleanup uses local midnight and the next exclusive day', (
    tester,
  ) async {
    final repository = _ArchiveFixture();
    final model = await _settingsModel(tester, repository);
    final today = DateUtils.dateOnly(DateTime.now());
    _settingsPicker(tester, model, clear: true);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey(('clear-offline', 'computer-b'))),
    );
    await tester.pump();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear selected dates'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(repository.clears, [
      (
        computerB,
        today.millisecondsSinceEpoch,
        DateTime(today.year, today.month, today.day + 1).millisecondsSinceEpoch,
      ),
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
    await tester.pump();
  });

  testWidgets('changed authority rejects the pending multi computer cleanup', (
    tester,
  ) async {
    final repository = _ArchiveFixture();
    final model = await _settingsModel(tester, repository);
    _settingsPicker(tester, model, clear: true);
    await tester.pumpAndSettle();
    for (final computer in [computerA, computerB]) {
      await tester.tap(find.byKey(ValueKey(('clear-offline', computer.id))));
    }
    await tester.pump();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All dates'));
    await tester.pumpAndSettle();
    repository.invalidate(computerB);
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(repository.clears, isEmpty);
    expect(repository.connects, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
    await tester.pump();
  });

  testWidgets('failed local reads are shown separately from empty history', (
    tester,
  ) async {
    final repository = _ArchiveFixture()
      ..localList = (_) async => throw StateError('archive denied');
    final model = await _settingsModel(tester, repository);
    _settingsPicker(tester, model);
    await tester.pumpAndSettle();
    expect(find.text('Unable to read offline cache'), findsNWidgets(2));
    expect(find.text('No retained offline history'), findsNothing);
    expect(repository.clears, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
    await tester.pump();
  });

  testWidgets(
    'appearance exposes one transfer entry and reads its catalog once',
    (tester) async {
      final repository = _ArchiveFixture()..catalogSupported = true;
      final model = BridgeViewModel(repository);
      await model.initialize();
      await model.selectComputer(computerA);
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      openAppearanceSettings(tester.element(find.byType(Scaffold).last), model);
      await tester.pumpAndSettle();
      expect(find.text('Local data transfer'), findsOneWidget);
      expect(find.text('Transfer usage'), findsOneWidget);
      expect(repository.catalogReads, 1);
      expect(
        tester.getTopLeft(find.text('Local data transfer')).dy,
        lessThan(tester.getTopLeft(find.text('Conversation content')).dy),
      );
      await tester.tap(find.text('Local data transfer'));
      await tester.pumpAndSettle();
      expect(find.text('Local data transfer'), findsOneWidget);
      expect(find.text('Conversation content'), findsNothing);
      expect(repository.catalogReads, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pump();
    },
  );

  testWidgets('metered consent only authorizes the network the user selected', (
    tester,
  ) async {
    final repository = _ArchiveFixture()..state = 'ready';
    final model = BridgeViewModel(repository);
    await model.initialize();
    await model.selectComputer(computerA);
    await tester.pump(const Duration(milliseconds: 1));
    expect(model.archiveConditions?.epoch, 'network-one');
    await expectLater(
      model.controlArchive(HistoryTransferControl.start),
      throwsStateError,
    );
    expect(repository.state, 'ready');
    await model.controlArchive(
      HistoryTransferControl.start,
      allowMetered: 'network-one',
    );
    await tester.pump(const Duration(milliseconds: 1));
    expect(repository.state, 'running');
    expect(repository.advances, 1);
    repository.conditions = (
      available: true,
      unmetered: false,
      epoch: 'network-two',
      freeBytes: 9999,
    );
    await tester.pump(const Duration(seconds: 3));
    expect(model.archiveWait, 'network');
    expect(repository.advances, 1);
    await expectLater(
      model.controlArchive(
        HistoryTransferControl.resume,
        allowMetered: 'network-one',
      ),
      throwsStateError,
    );
    await model.controlArchive(
      HistoryTransferControl.resume,
      allowMetered: 'network-two',
    );
    await tester.pump(const Duration(milliseconds: 1));
    expect(repository.advances, 2);
    expect(repository.lastFreeBytes, 9999);
    model.dispose();
    await tester.pump();
  });

  testWidgets(
    'saved chat opens from a failed connection without online writes or reads',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repository = _ArchiveFixture()
        ..onConnect = ((_) async => throw StateError('Connection interrupted'))
        ..onSnapshot = ((_) async =>
            throw StateError('Unexpected online snapshot'));
      final model = BridgeViewModel(repository);
      await model.initialize();
      await model.selectComputer(computerA);
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      expect(model.authenticated, isFalse);
      final entry = find.widgetWithText(OutlinedButton, 'Offline chats');
      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Saved synthetic chat'));
      await tester.pumpAndSettle();
      expect(find.text('Offline record'), findsOneWidget);
      expect(find.byKey(const Key('composer')), findsNothing);
      expect(repository.offlineReads, 1);
      expect(repository.sends, 0);
      expect(repository.connects, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pump();
    },
  );

  testWidgets(
    'offline clients, search and copied text stay local after dismissal',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _ArchiveFixture();
      repository.localList = (computer) async => [
        for (final provider in [Provider.codex, Provider.claude])
          ArchivedChat(
            session: SessionRef(
              computerId: computer.id,
              provider: provider,
              environment: 'local',
              id: provider.name,
            ),
            title: '${provider.name} saved chat',
            storedAt: 1795564925000,
            complete: true,
          ),
      ];
      final model = await _settingsModel(tester, repository);
      _settingsPicker(tester, model);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Studio'));
      await tester.pumpAndSettle();
      final onlineProvider = model.provider;
      final connects = repository.connects;
      final start =
          tester.getTopLeft(find.byKey(const Key('client-list-swipe'))) +
          const Offset(180, 90);
      expect(find.widgetWithText(TextButton, 'Claude'), findsNothing);
      expect(find.widgetWithText(TextButton, 'Codex'), findsNothing);
      await tester.tap(find.byTooltip('Switch client'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<ClientInfo>, 'Claude'),
      );
      await tester.pumpAndSettle();
      expect(find.text('claude saved chat'), findsOneWidget);
      await tester.dragFrom(start, const Offset(90, 0));
      await tester.pumpAndSettle();
      expect(find.text('codex saved chat'), findsOneWidget);
      await tester.dragFrom(start, const Offset(-90, 0));
      await tester.pumpAndSettle();
      expect(find.text('claude saved chat'), findsOneWidget);
      expect(find.text('codex saved chat'), findsNothing);
      expect(model.provider, onlineProvider);
      await tester.enterText(find.byType(TextField).last, 'missing');
      await tester.pumpAndSettle();
      expect(find.text('No offline chats'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'saved');
      await tester.pumpAndSettle();
      await tester.tap(find.text('claude saved chat'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('composer')), findsNothing);
      expect(
        tester
            .widget<TextButton>(
              find.ancestor(
                of: find.byTooltip('Quote'),
                matching: find.byType(TextButton),
              ),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const Key('composer-model')));
      await tester.pumpAndSettle();
      expect(find.text('Available models'), findsOneWidget);
      expect(find.text('No local record yet.'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('composer-context')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('context-usage-dialog')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('composer-quota')));
      await tester.pumpAndSettle();
      expect(find.text('No local record yet.'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Dismiss notice'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Read only'), findsNothing);
      expect(find.text('Offline record'), findsOneWidget);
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
      await tester.tap(find.byTooltip('Copy'));
      await tester.pumpAndSettle();
      expect(copied, 'Offline record');
      expect(find.byTooltip('Copied'), findsOneWidget);
      expect(repository.connects, connects);
      expect(repository.sends, 0);
      repository.invalidate(computerA);
      await tester.pumpAndSettle();
      expect(find.text('Offline record'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pump();
    },
  );

  testWidgets(
    'a late offline reconnect cannot replace a newer computer selection',
    (tester) async {
      final repository = _ArchiveFixture();
      final model = await _settingsModel(tester, repository);
      _settingsPicker(tester, model);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Workshop'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Saved synthetic chat'));
      await tester.pumpAndSettle();
      final connection = Completer<AuthStatus>();
      final reads = <SessionRef>[];
      repository.onConnect = (computer) => computer == computerB
          ? connection.future
          : Future.value(authenticatedStatus);
      repository.onSnapshot = (session) async {
        reads.add(session);
        return snapshotFor(session);
      };
      await tester.tap(find.byKey(const Key('chat-offline-reconnect')));
      await tester.pump(const Duration(milliseconds: 300));
      await model.selectComputer(computerA);
      connection.complete(authenticatedStatus);
      await tester.pumpAndSettle();
      expect(model.computer, computerA);
      expect(model.selected, isNull);
      expect(
        reads.where((session) => session.computerId == computerB.id),
        isEmpty,
      );
      expect(repository.sends, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pump();
    },
  );

  testWidgets('hot archive keeps the reading window and draft on reconnect', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repository = _HotHistoryFixture();
    final model = await _openHotChat(repository);
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: model),
    );
    await tester.pumpAndSettle();
    final editor = find.descendant(
      of: find.byKey(const Key('composer')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(editor, 'Unsent draft');
    final controller = tester.widget<EditableText>(editor).controller;
    controller.selection = const TextSelection.collapsed(offset: 3);
    await tester.pumpAndSettle();

    final generation = model.selectionGeneration;
    repository.interrupt();
    await tester.pumpAndSettle();
    expect(model.fresh, isFalse);
    expect(model.canSend, isFalse);
    expect(find.byKey(const Key('chat-offline-status')), findsOneWidget);
    expect(model.canLoadOlder, isTrue);
    final scroll = find.byKey(const Key('chat-transcript'));
    await tester.drag(scroll, const Offset(0, 410));
    await tester.pumpAndSettle();
    final anchor = find.byType(MessageCard).hitTestable().first;
    final anchorKey = find.byKey(tester.widget(anchor).key!);
    final position = tester.getCenter(anchorKey);
    await model.loadOlder();
    await tester.pumpAndSettle();
    expect(model.transcriptMessages.first.id, 'archive-one');
    expect(tester.getCenter(anchorKey).dy, closeTo(position.dy, 1));
    expect(repository.localRequests, [('live-0', 'version-live-0')]);

    final verify = Completer<ArchiveReadAccess?>();
    repository.verify = () => verify.future;
    final reconnect = find.byKey(const Key('chat-offline-reconnect'));
    await tester.tap(reconnect);
    await tester.pump();
    expect(model.isReadingOffline, isTrue);
    expect(model.fresh, isFalse);
    verify.complete(repository.access);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-offline-status')), findsNothing);
    expect(model.selectionGeneration, generation);
    expect(model.fresh, isTrue);
    expect(anchorKey.hitTestable(), findsOneWidget);
    expect(
      identical(tester.widget<EditableText>(editor).controller, controller),
      isTrue,
    );
    expect(controller.text, 'Unsent draft');
    expect(controller.selection.baseOffset, 3);
    expect(model.archivedHistoryKeys, {'archive-one', 'archive-two'});

    await model.loadOlder();
    expect(repository.onlineRequests, ['older']);
    expect(
      model.transcriptMessages.where((row) => row.id == 'archive-two').length,
      1,
    );
    expect(model.transcriptMessages[1].text, 'Online copy wins');
    expect(repository.sends, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
    await tester.pump();
  });

  testWidgets(
    'stale online and archived pages cannot cross an account change',
    (tester) async {
      final repository = _HotHistoryFixture();
      final model = await _openHotChat(repository);
      final older = Completer<HistoryPage>();
      repository.onHistory = (_, cursor) => older.future;
      final oldRead = model.loadOlder();
      expect(model.loadingHistory, isTrue);
      repository.interrupt();
      await tester.pump();
      expect(model.canLoadOlder, isTrue);
      final archived = Completer<HistoryPage?>();
      repository.read = () => archived.future;
      final localRead = model.loadOlder();
      older.complete(
        HistoryPage(
          messages: [_versioned('late-online', 'Old online account')],
          hasMore: false,
          epoch: 'epoch-a',
          reset: false,
        ),
      );
      await oldRead;
      expect(model.loadingHistory, isTrue);
      repository.emit(
        snapshotFor(
          sessionA,
          account: 'account-b',
          messages: [_versioned('current', 'New account')],
        ),
      );
      await tester.pump();
      archived.complete(repository.page);
      await localRead;
      await tester.pump();
      expect(model.transcriptMessages.map((row) => row.id), ['current']);
      expect(model.archivedHistoryKeys, isEmpty);
      expect(model.snapshot?.accountIdentity, 'account-b');
      expect(model.loadingHistory, isFalse);
      expect(repository.sends, 0);
      model.dispose();
      await tester.pump();
    },
  );

  testWidgets('read denial and cleanup invalidate the hot archive', (
    tester,
  ) async {
    final repository = _HotHistoryFixture();
    final model = await _openHotChat(repository);
    repository.interrupt();
    await tester.pump();
    await model.loadOlder();
    expect(model.archivedHistoryKeys, isNotEmpty);
    repository.interrupt(offline: false);
    await tester.pump();
    expect(model.archivedHistoryKeys, isEmpty);
    expect(model.isReadingOffline, isFalse);
    repository.emit(repository.online);
    await tester.pump();
    repository.interrupt();
    await tester.pump();
    final delayed = Completer<HistoryPage?>();
    repository.read = () => delayed.future;
    final pending = model.loadOlder();
    await model.clearArchive(computerA, 0, 1);
    delayed.complete(repository.page);
    await pending;
    expect(model.archivedHistoryKeys, isEmpty);
    expect(model.transcriptMessages.first.id, 'live-0');
    expect(model.canLoadOlder, isFalse);
    model.dispose();
    await tester.pump();
  });
}

Future<BridgeViewModel> _settingsModel(
  WidgetTester tester,
  _ArchiveFixture repository,
) async {
  final model = BridgeViewModel(repository);
  await model.initialize();
  await model.selectComputer(computerA);
  await tester.pumpWidget(BridgeApp(repository: repository, viewModel: model));
  await tester.pumpAndSettle();
  return model;
}

void _settingsPicker(
  WidgetTester tester,
  BridgeViewModel model, {
  bool clear = false,
}) {
  unawaited(
    openLocalHistorySettings(
      tester.element(find.byType(Scaffold).last),
      model,
      Strings(const Locale('en')),
      model.computers,
      clear: clear,
    ),
  );
}

Future<BridgeViewModel> _openHotChat(_HotHistoryFixture repository) async {
  final model = BridgeViewModel(repository);
  await model.initialize();
  await model.selectComputer(computerA);
  await model.openSession(sessionA);
  return model;
}

ChatMessage _versioned(String id, String text) => ChatMessage(
  id: id,
  role: 'assistant',
  title: '',
  text: text,
  output: '',
  truncated: false,
  attachments: const [],
  metadata: jsonEncode({'version': 'version-$id'}),
);

class _HotHistoryFixture extends _ArchiveFixture
    implements ChatArchiveRepository {
  _HotHistoryFixture() {
    onSnapshot = (_) async => online;
    onHistory = (_, cursor) async {
      onlineRequests.add(cursor);
      return HistoryPage(
        messages: [_versioned('archive-two', 'Online copy wins')],
        hasMore: false,
        epoch: 'epoch-a',
        reset: false,
      );
    };
  }

  final access = const ArchiveReadAccess(
    scope: 'archive-owner',
    session: sessionA,
    account: 'account-a',
    clearRevision: 1,
    storedAt: 1764122400000,
  );
  late final online = snapshotFor(
    sessionA,
    messages: [
      for (var index = 0; index < 24; index++)
        _versioned('live-$index', 'Live message $index\n\nBody $index'),
    ],
  );
  late final page = HistoryPage(
    messages: [
      _versioned('archive-one', 'Saved earlier reply'),
      _versioned('archive-two', 'Saved recent reply'),
    ],
    hasMore: false,
    epoch: access.scope,
    reset: false,
  );
  final onlineRequests = <String>[];
  final localRequests = <(String, String)>[];
  Future<ArchiveReadAccess?> Function()? verify;
  Future<HistoryPage?> Function()? read;

  void interrupt({bool offline = true}) {
    for (final entry in streams.entries) {
      if (!entry.value.isClosed) {
        entry.value.add(
          GatewayEvent(
            subscriptionId: entry.key,
            authenticationRequired: false,
            message: offline ? 'Network interrupted' : 'Session access denied',
            offline: offline,
          ),
        );
      }
    }
  }

  @override
  Future<ArchiveReadAccess?> verifyArchiveRead(
    SessionRef session,
    String account,
  ) async => session == sessionA && account == 'account-a'
      ? (verify == null ? access : await verify!())
      : null;

  @override
  Future<HistoryPage?> archivedHistoryBefore(
    Computer computer,
    ArchiveReadAccess access,
    String key,
    String version,
  ) async {
    expect(computer, computerA);
    expect(access, this.access);
    localRequests.add((key, version));
    return read == null ? page : read!();
  }

  @override
  Future<HistoryCleanup> clearOfflineHistory(
    Computer computer,
    int start,
    int end,
  ) async => const HistoryCleanup(turns: 1, freedBytes: 0);
}

class _ArchiveFixture extends FakeRepository
    implements HistoryArchiveRepository {
  String? state;
  bool catalogSupported = false;
  int advances = 0, offlineReads = 0, catalogReads = 0;
  int? lastFreeBytes;
  final _archiveChanges = ValueNotifier<int>(0);
  final _archiveRevisions = <String, int>{};
  final historyComputers = <Computer>[];
  final clears = <(Computer, int, int)>[];
  Future<List<ArchivedChat>> Function(Computer)? localList;
  Future<HistoryPage> Function(Computer, SessionRef, int)? localRead;

  @override
  Listenable get archiveAccessChanges => _archiveChanges;
  @override
  int archiveAccessRevision(Computer computer) =>
      _archiveRevisions[computer.id] ?? 0;
  void invalidate(Computer computer) {
    _archiveRevisions[computer.id] = archiveAccessRevision(computer) + 1;
    _archiveChanges.value++;
  }

  ArchiveConditions conditions = (
    available: true,
    unmetered: false,
    epoch: 'network-one',
    freeBytes: 10000,
  );

  @override
  Future<ArchiveConditions> historyTransferConditions() async => conditions;

  @override
  Future<String?> historyCatalog(Computer computer, String cursor) async {
    catalogReads++;
    return catalogSupported ? '{"sessions":[],"cursor":""}' : null;
  }

  @override
  Future<String> historyTransferUsage(Computer computer) async =>
      '{"totalBytes":0,"sessions":[]}';

  @override
  Future<HistoryTransferProgress> prepareHistory(
    Computer computer,
    List<String> ids,
    String? priority, {
    ArchiveReadTarget? readTarget,
  }) => throw UnsupportedError('Not used in the fixture');

  @override
  Future<HistoryTransferProgress?> historyTransferProgress(
    Computer computer,
  ) async => state == null
      ? null
      : HistoryTransferProgress(
          state: state!,
          title: 'Saved synthetic chat',
          error: '',
          selectedCount: 1,
          preparedCount: 1,
          failedSessions: 0,
          incompleteSessions: 0,
          expectedBytes: 5000000,
          processedBytes: 0,
          downloadedBytes: 0,
          clearedItems: 0,
        );

  @override
  Future<HistoryTransferProgress?> advanceHistory(
    Computer computer, {
    int? freeBytes,
  }) async {
    advances++;
    lastFreeBytes = freeBytes;
    return historyTransferProgress(computer);
  }

  @override
  Future<void> controlHistory(
    Computer computer,
    HistoryTransferControl control,
  ) async {
    expect(control, HistoryTransferControl.start);
    state = 'running';
  }

  @override
  Future<List<ArchivedChat>> offlineChats(Computer computer) async =>
      localList != null
      ? localList!(computer)
      : [
          ArchivedChat(
            session: SessionRef(
              computerId: computer.id,
              provider: Provider.codex,
              environment: 'local',
              id: sessionA.id,
            ),
            title: 'Saved synthetic chat',
            storedAt: 1,
            complete: true,
          ),
        ];

  @override
  Future<HistoryPage> offlineHistory(
    Computer computer,
    SessionRef session,
    int offset,
  ) async {
    offlineReads++;
    historyComputers.add(computer);
    if (localRead != null) return localRead!(computer, session, offset);
    return HistoryPage(
      messages: [message('archived', 'Offline record', role: 'user')],
      hasMore: false,
      epoch: 'archive-local',
      reset: false,
    );
  }

  @override
  Future<DownloadChunk> offlineAttachment(
    Computer computer,
    SessionRef session,
    String version,
    int offset, {
    ArchiveReadAccess? access,
    String? recordKey,
  }) => throw UnsupportedError('Not used in the fixture');

  @override
  Future<HistoryCleanup> clearOfflineHistory(
    Computer computer,
    int start,
    int end,
  ) async {
    clears.add((computer, start, end));
    return const HistoryCleanup(turns: 2, freedBytes: 1_000_000);
  }
}

class _RetainedFixture extends _ArchiveFixture
    implements RetainedHistoryRepository {
  _RetainedFixture(String status, {String computerId = 'removed-computer'})
    : account = LocalArchiveAccount(
        scope: 'retained-account',
        computerId: computerId,
        name: 'Removed computer',
        status: status,
        epoch: 4,
        clearRevision: 0,
      );
  final LocalArchiveAccount account;
  Future<bool>? authenticate;
  int authorizations = 0;
  _FixtureLease? lease;
  @override
  Future<List<LocalArchiveAccount>> retainedHistory({
    bool includePartial = false,
  }) async => [account];
  @override
  Future<LocalHistoryLease?> authorizeHistory(
    LocalArchiveAccount account, {
    required String reason,
    required bool Function() current,
  }) async {
    authorizations++;
    if (authenticate != null && !await authenticate! || !current()) return null;
    return lease = _FixtureLease(this, account, current);
  }

  @override
  Future<HistoryCleanup> clearRetainedHistory(
    LocalArchiveAccount account,
    int start,
    int end,
  ) async {
    lease?.invalidate();
    return const HistoryCleanup(turns: 1, freedBytes: 24);
  }
}

class _FixtureLease extends LocalHistoryLease {
  _FixtureLease(this.repository, this.account, this.current);
  final _ArchiveFixture repository;
  @override
  final LocalArchiveAccount account;
  final bool Function() current;
  bool active = true;
  @override
  bool get valid => active && current();
  void invalidate() {
    active = false;
    notifyListeners();
  }

  @override
  Future<void> close() async {
    if (active) invalidate();
  }

  @override
  Future<List<ArchivedChat>> offlineChats(Computer computer) =>
      repository.offlineChats(computer);
  @override
  Future<HistoryPage> offlineHistory(
    Computer computer,
    SessionRef session,
    int offset,
  ) => repository.offlineHistory(computer, session, offset);
  @override
  Future<DownloadChunk> offlineAttachment(
    Computer computer,
    SessionRef session,
    String version,
    int offset, {
    ArchiveReadAccess? access,
    String? recordKey,
  }) => repository.offlineAttachment(computer, session, version, offset);
  @override
  Future<HistoryCleanup> clearOfflineHistory(
    Computer computer,
    int start,
    int end,
  ) => repository.clearOfflineHistory(computer, start, end);
}
