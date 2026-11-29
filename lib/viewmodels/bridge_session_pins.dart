part of 'bridge_view_model.dart';

extension BridgeSessionPins on BridgeViewModel {
  bool _hasLocalPin(SessionRef session) => _pinRecords.keys.any((key) {
    try {
      return (jsonDecode(key) as List).first == sessionKey(session);
    } catch (_) {
      return false;
    }
  });
  Map<String, dynamic> get _pinRecords => Map<String, dynamic>.from(
    presentation['sessionPins'] as Map? ?? const {},
  );

  bool isSessionPinned(SessionSummary row) {
    final identity = _pinAccounts[sessionKey(row.session)];
    if (identity?.$1 != connectionGeneration) return row.pinned;
    return pinnedValue(row.session, identity!.$2, row.pinned);
  }

  bool pinnedValue(SessionRef session, String account, bool server) {
    if (account.isEmpty) return server;
    final record = _pinRecords[jsonEncode([sessionKey(session), account])];
    return record is Map && record['pinned'] is bool
        ? record['pinned'] as bool
        : server;
  }

  Future<void> _persistPins(Map<String, dynamic> records) {
    presentation = {...presentation, 'sessionPins': records};
    final preferences = UiPreferences(
      theme: theme,
      locale: locale,
      readInbox: readInbox.take(1000).toList(),
      presentation: jsonEncode(presentation),
    );
    final write = _preferenceWrites.then(
      (_) => repository.savePreferences(preferences),
    );
    _preferenceWrites = write.catchError((Object error) => reportError(error));
    return write;
  }

  Future<void> setSessionPinned(SessionSnapshot authority, bool pinned) async {
    if (_disposed ||
        !foreground ||
        !authenticated ||
        authority.session.computerId != computer?.id ||
        authority.accountIdentity.isEmpty) {
      throw StateError('Connection changed; reopen this page');
    }
    final connection = connectionGeneration;
    final key = viewKey(authority);
    final before = _pinRecords;
    final clientId =
        presentation['sessionPinClient'] as String? ?? repository.newId();
    final revision = (presentation['sessionPinClock'] as int? ?? 0) + 1;
    presentation = {
      ...presentation,
      'sessionPinClient': clientId,
      'sessionPinClock': revision,
    };
    final record = <String, Object?>{
      'pinned': pinned,
      'clientId': clientId,
      'revision': revision,
      'operationId': repository.newId(),
      'state': 'pending',
    };
    try {
      await _persistPins({...before, key: record});
    } catch (_) {
      presentation = {...presentation, 'sessionPins': before};
      rethrow;
    }
    if (_disposed || connection != connectionGeneration) return;
    _pinAccounts[sessionKey(authority.session)] = (
      connection,
      authority.accountIdentity,
    );
    _notify();
    unawaited(_syncPin(authority));
  }

  void _observePins(SessionSnapshot authority) {
    _pinAccounts[sessionKey(authority.session)] = (
      connectionGeneration,
      authority.accountIdentity,
    );
    final record = _pinRecords[viewKey(authority)];
    if (record is Map && record['state'] == 'confirmed') {
      final metadata = decodeSessionMetadata(authority.metadata);
      final state = metadata['session'] is Map
          ? metadata['session'] as Map
          : metadata;
      if (state['bridgePinned'] == record['pinned']) {
        final records = _pinRecords..remove(viewKey(authority));
        unawaited(
          _persistPins(records)
              .catchError((Object error) => reportError(error)),
        );
      }
    }
    if (record is Map && record['state'] == 'pending') {
      unawaited(_syncPin(authority));
    }
  }

  Future<void> _syncPin(SessionSnapshot authority) async {
    final key = viewKey(authority), connection = connectionGeneration;
    if (!_pinFlights.add(key)) return;
    final record = _pinRecords[key];
    bool current() =>
        !_disposed &&
        foreground &&
        authenticated &&
        connection == connectionGeneration &&
        computer?.id == authority.session.computerId;
    bool sameRevision() =>
        (_pinRecords[key] as Map?)?['revision'] == record['revision'];
    try {
      if (record is! Map || record['state'] != 'pending' || !current()) return;
      final fresh = await repository.snapshot(authority.session);
      if (!current() ||
          fresh.accountIdentity != authority.accountIdentity ||
          !sameRevision()) {
        return;
      }
      // Persist intent before writing. A crash/unknown receipt never replays it.
      await _persistPins({
        ..._pinRecords,
        key: {...record, 'state': 'sending'},
      });
      if (!current()) return;
      final reply = await repository.sessionCommand(
        fresh,
        record['operationId'],
        SessionCommand.pin,
        {
          'pinned': record['pinned'],
          'clientId': record['clientId'],
          'revision': record['revision'],
        },
      );
      if (!current() || !sameRevision()) return;
      final data = jsonDecode(reply.data);
      final confirmed =
          reply.outcome.kind == OutcomeKind.accepted &&
          data is Map &&
          data['id'] == authority.session.id &&
          data['clientId'] == record['clientId'] &&
          data['revision'] == record['revision'] &&
          data['bridgePinned'] == record['pinned'];
      await _persistPins({
        ..._pinRecords,
        key: {...record, 'state': confirmed ? 'confirmed' : 'unknown'},
      });
      _notify();
    } catch (_) {
      // Pending (preflight failed) may sync on the next observed connection.
      // Once submitted, only a new explicit user choice creates a new revision.
      if (current() &&
          record is Map &&
          sameRevision() &&
          (_pinRecords[key] as Map?)?['state'] == 'sending') {
        try {
          await _persistPins({
            ..._pinRecords,
            key: {...record, 'state': 'unknown'},
          });
        } catch (_) {
          /* The persisted sending state also forbids replay. */
        }
      }
    } finally {
      _pinFlights.remove(key);
      if (current() && record is Map && !sameRevision()) {
        unawaited(_syncPin(authority));
      }
    }
  }
}
