import 'dart:async';

import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/notifications/notification_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_cloud.dart';
import 'support/fake_notifications.dart';
import 'support/fake_repository.dart';

class EventRepository extends FakeRepository {
  final changes = <String, StreamController<String>>{};
  final reads = <String, int>{};
  final failing = <String>{};
  bool enabled = true;
  int cancelled = 0;
  @override
  Stream<String> watchUpdates(Computer computer, Map<String, Object?> spec) {
    expect(spec, {'kind': 'notifications'});
    final controller = StreamController<String>(
      onCancel: () {
        cancelled++;
      },
    );
    changes[computer.id] = controller;
    controller.add('changed');
    return controller.stream;
  }

  @override
  Future<NotificationFeed> notificationFeed(Computer computer) async {
    reads.update(computer.id, (n) => n + 1, ifAbsent: () => 1);
    if (failing.contains(computer.id)) throw StateError('offline');
    return NotificationFeed(
      batch: NotificationBatch(enabled: enabled, scope: 'fixture', events: []),
      inbox: [],
    );
  }
}

void main() {
  testWidgets(
    'failed cloud reads retry finitely and recover on a later event',
    (tester) async {
      final repository = EventRepository()..failing.add('b');
      final controller = NotificationController(
        repository,
        FakeNotificationBridge()..supported = false,
      );
      await controller.updateConfiguration([
        cloudComputer(id: 'a'),
        cloudComputer(id: 'b'),
      ], 'en');
      await controller.initialize();
      await tester.pump(const Duration(milliseconds: 150));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 31));
        await tester.pump(const Duration(milliseconds: 150));
      }
      expect(repository.reads, {'a': 1, 'b': 7});
      repository.failing.clear();
      repository.changes['b']!.add('changed');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(repository.reads, {'a': 1, 'b': 8});
      expect(controller.online, 2);
      await tester.pump(const Duration(minutes: 2));
      expect(repository.reads, {'a': 1, 'b': 8});
      controller.dispose();
      await tester.pump();
    },
  );

  testWidgets('a disabled cloud feed does not schedule read retries', (
    tester,
  ) async {
    final repository = EventRepository()..enabled = false;
    final controller = NotificationController(
      repository,
      FakeNotificationBridge()..supported = false,
    );
    await controller.updateConfiguration([cloudComputer(id: 'a')], 'en');
    await controller.initialize();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(minutes: 2));
    expect(repository.reads, {'a': 1});
    expect(controller.online, 0);
    controller.dispose();
    await tester.pump();
  });

  testWidgets(
    'cloud inbox is silent when idle, coalesces by computer and cancels in background',
    (tester) async {
      final repository = EventRepository();
      final controller = NotificationController(
        repository,
        (FakeNotificationBridge()..supported = false),
      );
      final a = cloudComputer(id: 'a'), b = cloudComputer(id: 'b');
      await controller.updateConfiguration([a, b], 'en');
      await controller.initialize();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(repository.reads, {'a': 1, 'b': 1});
      await tester.pump(const Duration(minutes: 2));
      expect(repository.reads, {'a': 1, 'b': 1});
      for (var i = 0; i < 100; i++) {
        repository.changes['b']!.add('changed');
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(repository.reads, {'a': 1, 'b': 2});
      await controller.setForeground(false);
      expect(repository.cancelled, 2);
      await tester.pump(const Duration(minutes: 1));
      expect(repository.reads, {'a': 1, 'b': 2});
      await controller.setForeground(true);
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(repository.reads, {'a': 2, 'b': 3});
      controller.dispose();
      await tester.pump();
      expect(repository.cancelled, 4);
    },
  );
}
