import 'dart:async';
import 'dart:convert';

import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';

class _PinsRepository extends FakeRepository {
  final writes = <Map<String, Object?>>[];
  Completer<BusinessReply>? receipt;
  bool persistFails = false;
  @override
  Future<void> savePreferences(UiPreferences value) async {
    if (persistFails) throw StateError('Disk full');
    await super.savePreferences(value);
  }

  @override
  Future<BusinessReply> sessionCommand(
    SessionSnapshot snapshot,
    String id,
    SessionCommand command,
    Map<String, Object?> parameters,
  ) async {
    expect(command, SessionCommand.pin);
    writes.add(parameters);
    return receipt?.future ??
        BusinessReply(
          outcome: OperationOutcome(
            id: id,
            kind: OutcomeKind.accepted,
            message: '',
          ),
          data: jsonEncode({
            'id': snapshot.session.id,
            'bridgePinned': parameters['pinned'],
            'clientId': parameters['clientId'],
            'revision': parameters['revision'],
          }),
        );
  }
}

Future<void> flush() async {
  for (var i = 0; i < 12; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  test('pin persists before receipt, survives restart, and unknown is not replayed', () async {
    final repo = _PinsRepository()..receipt = Completer<BusinessReply>();
    var model = BridgeViewModel(repo);
    await model.initialize();
    await model.selectComputer(computerA);
    await model.openSession(sessionA);
    await model.setSessionPinned(model.snapshot!, true);
    await flush();
    expect(repo.writes, hasLength(1));
    expect(model.pinnedValue(sessionA, 'account-a', false), isTrue);
    expect(
      (jsonDecode(repo.savedPreferences.presentation)['sessionPins'] as Map)
          .values
          .single['state'],
      'sending',
    );
    repo.receipt!.complete(
      const BusinessReply(
        outcome: OperationOutcome(
          id: 'unconfirmed',
          kind: OutcomeKind.unknown,
          message: 'Lost receipt',
        ),
        data: '{}',
      ),
    );
    await flush();
    model.dispose();
    await flush();
    model = BridgeViewModel(repo);
    await model.initialize();
    await model.selectComputer(computerA);
    await model.openSession(sessionA);
    await flush();
    expect(model.pinnedValue(sessionA, 'account-a', false), isTrue);
    expect(model.pinnedValue(sessionA, 'different-account', false), isFalse);
    expect(repo.writes, hasLength(1));
    model.dispose();
  });

  test('storage failure and account switch never submit pin', () async {
    final repo = _PinsRepository();
    final model = BridgeViewModel(repo);
    await model.initialize();
    await model.selectComputer(computerA);
    await model.openSession(sessionA);
    repo.persistFails = true;
    await expectLater(
      model.setSessionPinned(model.snapshot!, true),
      throwsStateError,
    );
    expect(model.pinnedValue(sessionA, 'account-a', false), isFalse);
    expect(repo.writes, isEmpty);
    repo.persistFails = false;
    repo.onSnapshot = (session) async =>
        snapshotFor(session, account: 'account-b');
    await model.setSessionPinned(model.snapshot!, true);
    await flush();
    expect(repo.writes, isEmpty);
    model.dispose();
  });

  test(
    'new explicit pin choice supersedes an in-flight receipt by revision',
    () async {
      final repo = _PinsRepository()..receipt = Completer<BusinessReply>();
      final model = BridgeViewModel(repo);
      await model.initialize();
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      await model.setSessionPinned(model.snapshot!, true);
      await flush();
      await model.setSessionPinned(model.snapshot!, false);
      final first = repo.writes.single;
      repo.receipt!.complete(
        BusinessReply(
          outcome: const OperationOutcome(
            id: 'first',
            kind: OutcomeKind.accepted,
            message: '',
          ),
          data: jsonEncode({
            'id': sessionA.id,
            'bridgePinned': true,
            'clientId': first['clientId'],
            'revision': first['revision'],
          }),
        ),
      );
      repo.receipt = null;
      await flush();
      expect(repo.writes, hasLength(2));
      expect(
        repo.writes.last['revision'],
        greaterThan(first['revision'] as int),
      );
      expect(repo.writes.last['pinned'], isFalse);
      expect(model.pinnedValue(sessionA, 'account-a', true), isFalse);
      model.dispose();
    },
  );
}
