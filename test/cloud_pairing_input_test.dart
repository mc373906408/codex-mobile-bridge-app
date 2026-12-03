import 'dart:async';

import 'package:bridge_mobile/data/bridge_types.dart';
import 'package:bridge_mobile/data/cloud_server.dart';
import 'package:bridge_mobile/l10n/strings.dart';
import 'package:bridge_mobile/ui/cloud_dialog.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:bridge_mobile/viewmodels/cloud_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_cloud.dart';

void main() {
  for (final locale in ['zh', 'en']) {
    testWidgets(
      'pairing code is editable and only explicit confirmation submits ($locale)',
      (tester) async {
        tester.view.physicalSize = const Size(320, 650);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final (repository, model, cloud) = await _pairing(tester, locale);
        try {
          final input = find.byKey(const Key('cloud-pairing-code'));
          final submit = find.byKey(const Key('submit-cloud-pairing-code'));
          final field = tester.widget<TextField>(input);
          expect(field.decoration!.enabledBorder, isA<OutlineInputBorder>());
          expect(
            field.decoration!.labelText,
            locale == 'zh' ? '配对码' : 'Pairing code',
          );
          expect(tester.widget<FilledButton>(submit).onPressed, isNull);
          await tester.enterText(input, '  \n  ');
          await tester.pumpAndSettle();
          expect(tester.widget<FilledButton>(submit).onPressed, isNull);
          await tester.enterText(
            input,
            '  synthetic-desktop-pairing-payload  ',
          );
          await tester.pumpAndSettle();
          expect(repository.pairingScans, isEmpty);
          expect(repository.connects, 0);
          repository.pairingError = StateError(
            'Invalid or expired pairing code',
          );
          await tester.ensureVisible(submit);
          await tester.tap(submit);
          await tester.pumpAndSettle();
          expect(repository.pairingScans, [
            'synthetic-desktop-pairing-payload',
          ]);
          expect(
            field.controller!.text,
            '  synthetic-desktop-pairing-payload  ',
          );
          await tester.pump(const Duration(seconds: 1));
          expect(repository.pairingScans, hasLength(1));
          expect(repository.connects, 0);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          cloud.dispose();
          model.dispose();
          await tester.pump();
        }
      },
    );
  }

  testWidgets('a late clipboard read cannot fill a dialog after sign out', (
    tester,
  ) async {
    final (repository, model, cloud) = await _pairing(tester, 'en');
    final result = Completer<Map<String, String>>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return result.future;
      return null;
    });
    try {
      final field = tester.widget<TextField>(
        find.byKey(const Key('cloud-pairing-code')),
      );
      await tester.tap(find.byKey(const Key('paste-cloud-pairing-qr')));
      await tester.pump();
      await cloud.signOut();
      await tester.pumpAndSettle();
      result.complete({'text': 'late-private-payload'});
      await tester.pumpAndSettle();
      expect(field.controller!.text, isEmpty);
      expect(find.byKey(const Key('cloud-pairing-code')), findsNothing);
      expect(repository.pairingScans, isEmpty);
      expect(repository.connects, 0);
    } finally {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      await tester.pumpWidget(const SizedBox.shrink());
      cloud.dispose();
      model.dispose();
      await tester.pump();
    }
  });
}

Future<(FakeCloudRepository, BridgeViewModel, CloudViewModel)> _pairing(
  WidgetTester tester,
  String locale,
) async {
  final repository = FakeCloudRepository();
  await repository.cloudAccounts.signIn(
    officialCloudOrigin,
    'user@example.com',
    'password',
  );
  repository.api.onDevices = (origin, _) async => [
    CloudDiscoveredDevice(
      gateway: CloudGateway(
        origin: origin,
        id: 'input-gateway',
        name: 'Studio',
        controlPublicKey: 'desktop-key',
        online: true,
      ),
      bindingId: 'input-binding',
      status: CloudDeviceStatus.pending,
      accessRevision: 0,
    ),
  ];
  final model = BridgeViewModel(repository);
  await model.initialize();
  final cloud = CloudViewModel(
    accounts: repository.cloudAccounts,
    bridge: model,
  );
  await cloud.initialize();
  await tester.pumpWidget(
    MaterialApp(
      home: CloudConnectionDialog(
        model: model,
        cloud: cloud,
        strings: Strings(Locale(locale)),
        computer: cloud.devices.single.computer,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (repository, model, cloud);
}
