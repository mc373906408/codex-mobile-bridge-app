import 'dart:async';
import 'dart:convert';

import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/data/chat_quota.dart';
import 'package:bridge_mobile/data/composer_preferences.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';

void main() {
  test(
    'quota preserves zero, rejects missing or invalid numbers, sorts windows',
    () {
      final quota = ChatQuota.codex({
        'visible': true,
        'limits': [
          {
            'id': 'codex',
            'windows': [
              {'window': '7d', 'remainingPercent': 40.97},
              {'window': '5h', 'remainingPercent': 0},
              {'windowDurationMins': 60, 'remainingPercent': '100'},
              {'windowDurationMins': 15, 'remainingPercent': 110},
            ],
          },
        ],
      }).withError('Unavailable');
      expect(quota.windows.map((window) => window.duration), [
        '15m',
        '1h',
        '5h',
        '7d',
      ]);
      expect(quota.windows.map((window) => window.remainingPercent), [
        null,
        null,
        0,
        41,
      ]);
      expect(quota.stale, isTrue);
      expect(quota.pools.single.id, 'codex');
    },
  );

  test('existing toolbar inserts quota after the moved model without changing prefs', () {
    final original = ComposerPreferences.fromJson(null)
        .move(ComposerTool.model, ComposerZone.topRight)
        .withFollowUp('steer')
        .toJson();
    final layout = original['layout'] as Map;
    for (final row in layout.values) {
      (row as List).remove('quota');
    }
    final upgraded = ComposerPreferences.fromJson(original);
    expect(upgraded.followUp, 'steer');
    expect(upgraded.visible(ComposerZone.topRight).sublist(2), [
      ComposerTool.model,
      ComposerTool.quota,
    ]);
    expect(upgraded.preset(single: true).visible(ComposerZone.bottomLeft), [
      ComposerTool.panel,
      ComposerTool.model,
      ComposerTool.quota,
    ]);
  });

  test(
    'quota is discarded when a late result belongs to the previous account',
    () async {
      final repo = _QuotaRepository();
      final model = BridgeViewModel(repo);
      addTearDown(model.dispose);
      await model.initialize();
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      final first = model.snapshot!;
      final read = model.loadChatQuota(first);
      repo.account = 'account-b';
      await model.openSession(sessionA);
      repo.first.complete(
        jsonEncode({'visible': true, 'accountKey': 'first', 'limits': []}),
      );
      await read;
      await model.loadChatQuota(model.snapshot!);
      expect(model.chatQuota(first), isNull);
      expect(model.chatQuota(model.snapshot!)?.visible, isFalse);
    },
  );
}

class _QuotaRepository extends FakeRepository {
  final first = Completer<String>();
  String account = 'account-a';

  @override
  Future<SessionSnapshot> snapshot(SessionRef session) async =>
      snapshotFor(session, account: account);

  @override
  Future<String> sessionResource(
    SessionRef session,
    SessionResource resource,
    Map<String, Object?> parameters,
  ) => resource != SessionResource.accountQuota
      ? super.sessionResource(session, resource, parameters)
      : account == 'account-a'
      ? first.future
      : Future.value('{"visible":false}');
}
