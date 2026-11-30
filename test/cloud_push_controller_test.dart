import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bridge_mobile/notifications/cloud_push_bridge.dart';
import 'package:bridge_mobile/notifications/cloud_push_controller.dart';
import 'package:bridge_mobile/notifications/notification_bridge.dart';
import 'package:bridge_mobile/data/bridge_types.dart';

class _Repository implements CloudPushRepository {
  final List<String> calls = [];
  bool enabled = true;
  bool accessAllowed = true;
  bool failRegistration = false;
  Completer<void>? registrationCompleted;

  @override
  Future<bool> cloudAccountEnabled(Computer computer) async => enabled;

  @override
  Future<bool> cloudEnabled(Computer computer) async =>
      enabled && accessAllowed;

  @override
  Future<void> registerCloudPush(
    Computer computer,
    CloudPushState state,
  ) async {
    calls.add('register:${state.enabled}');
    if (failRegistration) throw StateError('provider unavailable');
    if (registrationCompleted?.isCompleted == false) {
      registrationCompleted!.complete();
    }
  }

  @override
  Future<void> acknowledgeCloudPush(Computer computer, List<String> ids) async {
    calls.add(ids.isEmpty ? 'heartbeat' : 'ack:${ids.join(',')}');
  }
}

class _Bridge implements CloudPushBridge {
  _Bridge(this.calls);
  final List<String> calls;
  List<String> receipts = [];
  bool failCommit = false;
  bool failConsent = false;
  int permissionRequests = 0;
  Completer<CloudPushState>? pendingConsent;
  int batches = 0;
  Set<String> muted = {};
  VoidCallback? changed;
  CloudPushState current = const CloudPushState(
    configured: true,
    allowed: true,
    consent: true,
    interactive: true,
    platform: 'apns',
    appId: 'test.app',
    token: 'local-test-token',
  );

  @override
  bool get supported => true;
  @override
  void bind(VoidCallback changed) {
    this.changed = changed;
  }

  @override
  Future<CloudPushState> state() async => current;
  @override
  Future<bool> requestPermission() async {
    permissionRequests++;
    return false;
  }

  @override
  Future<CloudPushState> setConsent(bool enabled, String noticeVersion) async {
    calls.add('consent:$enabled:$noticeVersion');
    if (failConsent) throw StateError('native storage unavailable');
    if (pendingConsent != null) return pendingConsent!.future;
    current = CloudPushState(
      configured: current.configured,
      allowed: current.allowed,
      consent: enabled,
      interactive: true,
      platform: current.platform,
      appId: current.appId,
      token: current.token,
      noticeVersion: noticeVersion,
    );
    changed?.call();
    return current;
  }

  @override
  Future<void> setMutedComputers(Set<String> computerIds) async {
    muted = {...computerIds};
  }

  @override
  Future<void> directBatch(String computerId, NotificationBatch batch) async {
    calls.add('commit');
    if (failCommit) throw StateError('storage unavailable');
    batches++;
    receipts = ['durable-receipt'];
  }

  @override
  Future<List<String>> pendingReceipts(String computerId) async => receipts;
  @override
  Future<void> markAcknowledged(String computerId, List<String> ids) async {
    calls.add('mark');
    receipts.removeWhere(ids.contains);
  }

  @override
  Future<NotificationTap?> takeTap() async => null;
  @override
  void dispose() {}
}

Computer _computer(String id, {ConnectionType type = ConnectionType.relay}) =>
    Computer(
      id: id,
      name: 'Local test',
      baseUrl: 'https://relay.example.test',
      connectionType: type,
    );

void main() {
  testWidgets('healthy push maintenance only renews the foreground lease', (
    tester,
  ) async {
    final repository = _Repository();
    final bridge = _Bridge(repository.calls);
    final controller = CloudPushController(repository, bridge);
    final computer = _computer('relay');
    controller.configureAccount('fixture', foreground: true);
    controller.configure([computer]);
    await controller.initialize();
    await controller.deliverBatch(
      computer,
      const NotificationBatch(scope: 'scope', enabled: true, events: []),
    );
    repository.calls.clear();
    await tester.pump(const Duration(seconds: 30));
    expect(repository.calls, ['heartbeat']);
    controller.configureAccount('fixture', foreground: false);
    await tester.pump();
    repository.calls.clear();
    await tester.pump(const Duration(minutes: 1));
    expect(repository.calls, isEmpty);
    controller.dispose();
    await tester.pump();
  });

  test(
    'a host mute withdraws its cloud registration and reuses the shared feed',
    () async {
      final repository = _Repository();
      final bridge = _Bridge(repository.calls);
      final controller = CloudPushController(
        repository,
        bridge,
        interval: null,
      );
      addTearDown(controller.dispose);
      final computer = _computer('relay');
      controller.configure([computer], mutedComputerIds: {computer.id});
      await controller.initialize();
      expect(bridge.muted, {computer.id});
      expect(repository.calls, contains('register:false'));
      expect(repository.calls, isNot(contains('read')));
      controller.configure([computer]);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.muted, isEmpty);
      expect(repository.calls, contains('register:true'));
      await controller.deliverBatch(
        computer,
        const NotificationBatch(enabled: true, scope: 'scope', events: []),
      );
      expect(bridge.batches, 1);
      expect(repository.calls, isNot(contains('read')));
    },
  );

  test('account default waits for the foreground native window', () async {
    final repository = _Repository();
    final bridge = _Bridge(repository.calls)
      ..current = const CloudPushState(allowed: true, interactive: true);
    final controller = CloudPushController(repository, bridge, interval: null);
    addTearDown(controller.dispose);
    await controller.initialize();
    expect(repository.calls, isEmpty);
    controller.configureAccount('account', foreground: false);
    await Future<void>.delayed(Duration.zero);
    expect(repository.calls, isEmpty);
    bridge.current = const CloudPushState(allowed: true, interactive: false);
    controller.configureAccount('account', foreground: true);
    await Future<void>.delayed(Duration.zero);
    expect(repository.calls, isEmpty);
    bridge.current = const CloudPushState(allowed: true, interactive: true);
    await controller.resume();
    await Future<void>.delayed(Duration.zero);
    expect(bridge.current.consent, true);
    expect(
      repository.calls.where((call) => call.startsWith('consent:')),
      hasLength(1),
    );
    expect(bridge.permissionRequests, 0);
  });

  test(
    'system permission denial is not requested again on each poll',
    () async {
      final repository = _Repository();
      final bridge = _Bridge(repository.calls)
        ..current = const CloudPushState(interactive: true);
      final controller = CloudPushController(
        repository,
        bridge,
        interval: null,
      );
      addTearDown(controller.dispose);
      controller.configureAccount('account', foreground: true);
      await controller.initialize();
      await Future<void>.delayed(Duration.zero);
      for (var i = 0; i < 3; i++) {
        await controller.resume();
      }
      expect(bridge.current.consent, true);
      expect(bridge.permissionRequests, 1);
      expect(
        repository.calls.where((call) => call.startsWith('consent:')),
        hasLength(1),
      );
    },
  );

  test(
    'logout during default initialization cannot request permission or read',
    () async {
      final repository = _Repository();
      final bridge = _Bridge(repository.calls)
        ..current = const CloudPushState(interactive: true)
        ..pendingConsent = Completer<CloudPushState>();
      final controller = CloudPushController(
        repository,
        bridge,
        interval: null,
      );
      addTearDown(controller.dispose);
      controller.configureAccount('account', foreground: true);
      controller.configure([_computer('relay')]);
      final initialization = controller.initialize();
      while (repository.calls.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      repository.enabled = false;
      controller.configureAccount(null, foreground: true);
      controller.configure([]);
      bridge.pendingConsent!.complete(
        const CloudPushState(consent: true, interactive: true),
      );
      await initialization;
      await Future<void>.delayed(Duration.zero);
      expect(bridge.permissionRequests, 0);
      expect(repository.calls, ['consent:true:cloud-notifications-v1']);
    },
  );

  test(
    'native activation failure is bounded and retries for a new login',
    () async {
      final repository = _Repository();
      final bridge = _Bridge(repository.calls)
        ..current = const CloudPushState(allowed: true, interactive: true)
        ..failConsent = true;
      final controller = CloudPushController(
        repository,
        bridge,
        interval: null,
      );
      addTearDown(controller.dispose);
      controller.configureAccount('account', foreground: true);
      await controller.initialize();
      for (var i = 0; i < 10; i++) {
        await controller.resume();
      }
      expect(repository.calls, hasLength(6));
      expect(bridge.current.consent, false);
      expect(bridge.permissionRequests, 0);
      bridge.failConsent = false;
      controller.configureAccount('another-account', foreground: true);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.current.consent, true);
      expect(controller.message, isNull);
    },
  );

  test(
    'consent and permission are independent revisions even before registration',
    () {
      const off = CloudPushState(allowed: true);
      const accepted = CloudPushState(allowed: true, consent: true);
      expect(off.enabled, false);
      expect(accepted.enabled, false);
      expect(off.revision, isNot(accepted.revision));
      expect(accepted.directAllowed, true);
    },
  );

  test(
    'explicit opt-out rejects a late shared batch and removes the endpoint',
    () async {
      final repository = _Repository();
      final bridge = _Bridge(repository.calls);
      final controller = CloudPushController(
        repository,
        bridge,
        interval: null,
      );
      addTearDown(controller.dispose);
      final computer = _computer('relay');
      controller.configure([computer]);
      await controller.initialize();
      await controller.setConsent(false, 'cloud-notifications-v1');
      await controller.deliverBatch(
        computer,
        NotificationBatch(scope: 'scope', enabled: true, events: const []),
      );
      await Future<void>.delayed(Duration.zero);
      expect(bridge.batches, 0);
      expect(repository.calls, contains('register:false'));
      expect(repository.calls, isNot(contains('heartbeat')));
    },
  );

  test('system permission alone never enables cloud reads', () async {
    final repository = _Repository();
    final bridge = _Bridge(repository.calls)
      ..current = const CloudPushState(allowed: true);
    final controller = CloudPushController(repository, bridge, interval: null);
    addTearDown(controller.dispose);
    controller.configure([_computer('relay')]);
    await controller.initialize();
    expect(repository.calls, ['register:false']);
  });

  test(
    'SDK-free builds can explicitly allow generic direct cloud updates',
    () async {
      final repository = _Repository();
      final bridge = _Bridge(repository.calls)
        ..current = const CloudPushState(allowed: true, consent: true);
      final controller = CloudPushController(
        repository,
        bridge,
        interval: null,
      );
      addTearDown(controller.dispose);
      controller.configure([_computer('relay')]);
      await controller.initialize();
      expect(repository.calls.first, 'register:false');
      await controller.deliverBatch(
        _computer('relay'),
        const NotificationBatch(scope: 'scope', enabled: true, events: []),
      );
      expect(repository.calls, contains('commit'));
      expect(repository.calls.last, 'heartbeat');
    },
  );

  test(
    'durable receipt commit precedes ACK and the direct lease heartbeat',
    () async {
      final repository = _Repository();
      final bridge = _Bridge(repository.calls);
      final controller = CloudPushController(
        repository,
        bridge,
        interval: null,
      );
      addTearDown(controller.dispose);
      controller.configure([
        _computer('relay'),
        _computer('direct', type: ConnectionType.direct),
      ]);
      await controller.initialize();
      await controller.deliverBatch(
        _computer('relay'),
        const NotificationBatch(scope: 'scope', enabled: true, events: []),
      );
      expect(repository.calls, [
        'register:true',
        'commit',
        'ack:durable-receipt',
        'mark',
        'heartbeat',
      ]);
    },
  );

  test(
    'a failed durable commit cannot ACK or renew the direct lease',
    () async {
      final repository = _Repository();
      final bridge = _Bridge(repository.calls)..failCommit = true;
      final controller = CloudPushController(
        repository,
        bridge,
        interval: null,
      );
      addTearDown(controller.dispose);
      controller.configure([_computer('relay')]);
      await controller.initialize();
      await expectLater(
        controller.deliverBatch(
          _computer('relay'),
          const NotificationBatch(scope: 'scope', enabled: true, events: []),
        ),
        throwsStateError,
      );
      expect(repository.calls, ['register:true', 'commit']);
    },
  );

  test('registration retries are bounded but never block durable receipt reconciliation', () async {
    final repository = _Repository()..failRegistration = true;
    final bridge = _Bridge(repository.calls)..receipts = ['extension-receipt'];
    final controller = CloudPushController(repository, bridge, interval: null);
    addTearDown(controller.dispose);
    controller.configure([_computer('relay')]);
    await controller.initialize();
    for (var i = 0; i < 9; i++) {
      await controller.resume();
    }
    expect(
      repository.calls.where((call) => call.startsWith('register:')),
      hasLength(6),
    );
    expect(repository.calls, contains('ack:extension-receipt'));
    expect(repository.calls, isNot(contains('heartbeat')));
  });

  test(
    'permission withdrawal disables the endpoint and does not renew its lease',
    () async {
      final repository = _Repository();
      final bridge = _Bridge(repository.calls);
      final controller = CloudPushController(
        repository,
        bridge,
        interval: null,
      );
      addTearDown(controller.dispose);
      controller.configure([_computer('relay')]);
      await controller.initialize();
      repository.calls.clear();
      bridge.current = const CloudPushState(
        configured: true,
        platform: 'apns',
        appId: 'test.app',
      );
      bridge.receipts = ['already-durable'];
      await controller.resume();
      expect(repository.calls, [
        'register:false',
        'ack:already-durable',
        'mark',
      ]);
    },
  );

  test('disabled accounts are fenced and must register again after an explicit login', () async {
    final repository = _Repository()..enabled = false;
    final bridge = _Bridge(repository.calls);
    final controller = CloudPushController(repository, bridge, interval: null);
    addTearDown(controller.dispose);
    controller.configure([_computer('relay')]);
    await controller.initialize();
    expect(repository.calls, isEmpty);
    repository.enabled = true;
    await controller.resume();
    expect(repository.calls.first, 'register:true');
    repository.enabled = false;
    await controller.resume();
    repository.enabled = true;
    repository.calls.clear();
    await controller.resume();
    expect(repository.calls.first, 'register:true');
  });

  test('withdrawal remains eligible after only desktop access is disabled', () async {
    final repository = _Repository();
    final bridge = _Bridge(repository.calls);
    final controller = CloudPushController(repository, bridge, interval: null);
    addTearDown(controller.dispose);
    controller.configure([_computer('relay')]);
    await controller.initialize();
    repository.accessAllowed = false;
    repository.calls.clear();
    repository.registrationCompleted = Completer<void>();
    await controller.setConsent(false, 'cloud-notifications-v1');
    // Native state-change callbacks can already be polling. Withdrawal is
    // asynchronous; wait for the actual endpoint call, not just local consent.
    await repository.registrationCompleted!.future.timeout(
      const Duration(seconds: 1),
    );
    expect(repository.calls, contains('register:false'));
    expect(repository.calls, isNot(contains('read')));
    expect(repository.calls, isNot(contains('heartbeat')));
    expect(controller.message, isNull);
  });

  test(
    'failed withdrawal stays visibly unconfirmed with bounded retries',
    () async {
      final repository = _Repository()
        ..accessAllowed = false
        ..failRegistration = true;
      final bridge = _Bridge(repository.calls)
        ..current = const CloudPushState(allowed: true);
      final controller = CloudPushController(
        repository,
        bridge,
        interval: null,
      );
      addTearDown(controller.dispose);
      controller.configure([_computer('relay')]);
      await controller.initialize();
      for (var attempt = 0; attempt < 8; attempt++) {
        await controller.resume();
      }
      expect(
        repository.calls.where((call) => call == 'register:false'),
        hasLength(6),
      );
      expect(
        controller.message,
        'Server notification settings could not be confirmed',
      );
    },
  );

  test('removed computers cannot deliver a late shared batch', () async {
    final repository = _Repository();
    final bridge = _Bridge(repository.calls);
    final controller = CloudPushController(repository, bridge, interval: null);
    addTearDown(controller.dispose);
    controller.configure([_computer('relay')]);
    await controller.initialize();
    controller.configure([]);
    await controller.deliverBatch(
      _computer('relay'),
      NotificationBatch(scope: 'scope', enabled: true, events: const []),
    );
    await Future<void>.delayed(Duration.zero);
    expect(bridge.batches, 0);
    expect(repository.calls, isNot(contains('heartbeat')));
  });
}
