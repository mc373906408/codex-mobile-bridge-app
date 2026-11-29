part of 'bridge_repository.dart';

mixin _NativeHistoryArchive on _NativeBridgeState
    implements
        HistoryArchiveRepository,
        ChatArchiveRepository,
        RetainedHistoryRepository,
        HistoryCleanupRepository,
        OfflineInspectionReader {
  @override
  Future<String> offlineInspections(
    Computer computer,
    SessionRef session, {
    String? account,
  }) => _withLocalArchive(
    computer,
    (client) =>
        client.offlineInspections(session: session, account: account ?? ''),
  );
  @override
  Future<List<int>> retainedQuestionTimes(LocalArchiveAccount account) async {
    final revision = _archiveRevisions[account.computerId] ?? 0;
    if (_closed) throw StateError('Connection is closed');
    final times = await _database.retainedQuestionTimes(account: account);
    if (_closed || (_archiveRevisions[account.computerId] ?? 0) != revision) {
      throw StateError('Archive changed; reopen the cleanup dialog');
    }
    return times.map((time) => time.toInt()).toList();
  }

  @override
  Future<HistoryCleanup> clearRetainedDates(
    LocalArchiveAccount account,
    List<ArchiveDateRange> ranges,
  ) async {
    if (_closed) throw StateError('Connection is closed');
    final result = await _database.clearRetainedDates(
      account: account,
      ranges: ranges,
    );
    _invalidateArchiveAccess(account.computerId);
    return result;
  }

  @override
  Future<List<LocalArchiveAccount>> retainedHistory({
    bool includePartial = false,
  }) async {
    if (_closed) throw StateError('Connection is closed');
    final accounts = await _database.archiveAccounts(
      includePartial: includePartial,
    );
    if (_closed) throw StateError('Connection is closed');
    return accounts;
  }

  @override
  Future<LocalHistoryLease?> authorizeHistory(
    LocalArchiveAccount account, {
    required String reason,
    required bool Function() current,
  }) async {
    final revision = _archiveRevisions[account.computerId] ?? 0;
    bool eligible() =>
        !_closed &&
        current() &&
        (_archiveRevisions[account.computerId] ?? 0) == revision;
    if (!eligible()) return null;
    final latest = await _database.archiveAccounts(includePartial: true);
    if (!eligible() || !latest.contains(account)) return null;
    if (const {'revoked', 'unknownRejected'}.contains(account.status) ||
        account.status == 'valid' && _blocked.contains(account.computerId)) {
      throw StateError('Reconnect with the original account');
    }
    var authenticated = false;
    if (account.status != 'valid') {
      const channel = MethodChannel('dev.waken.bridge_mobile/history_transfer');
      final attempt = _ArchiveAuthorizationAttempt();
      WidgetsBinding.instance.addObserver(attempt);
      try {
        final result = await channel.invokeMethod<String>('authorizeArchive', {
          'reason': reason,
        });
        if (result != 'authorized' || !attempt.current || !eligible()) {
          return null;
        }
        authenticated = true;
      } finally {
        WidgetsBinding.instance.removeObserver(attempt);
      }
    }
    final reader = await _database.openArchiveReader(
      account: account,
      deviceAuthenticated: authenticated,
    );
    if (!eligible()) {
      await reader.close();
      return null;
    }
    return _NativeLocalHistoryLease(
      reader: reader,
      account: account,
      changes: _archiveChanges,
      current: eligible,
      clear: (start, end) => clearRetainedHistory(account, start, end),
    );
  }

  @override
  Future<HistoryCleanup> clearRetainedHistory(
    LocalArchiveAccount account,
    int start,
    int end,
  ) async {
    if (_closed) throw StateError('Connection is closed');
    final result = await _database.clearRetainedArchive(
      account: account,
      start: start,
      end: end,
    );
    _invalidateArchiveAccess(account.computerId);
    return result;
  }

  @override
  Future<CachedChatPreview?> cachedChatPreview(
    SessionRef session,
    String account,
  ) async {
    final client = _clients[session.computerId];
    final generation = _clientGenerations[session.computerId];
    if (client == null || _closed || _blocked.contains(session.computerId)) {
      return null;
    }
    final preview = await client.cachedChatPreview(
      session: session,
      account: account,
    );
    return !_closed &&
            !_blocked.contains(session.computerId) &&
            !_removing.contains(session.computerId) &&
            identical(_clients[session.computerId], client) &&
            _clientGenerations[session.computerId] == generation
        ? preview
        : null;
  }

  @override
  Future<ArchiveConditions> historyTransferConditions() async {
    const channel = MethodChannel('dev.waken.bridge_mobile/history_transfer');
    final value = await channel.invokeMapMethod<String, Object?>('conditions');
    return (
      available: value?['available'] == true,
      unmetered: value?['unmetered'] == true,
      epoch: value?['epoch'] is String ? value!['epoch'] as String : '',
      freeBytes: value?['freeBytes'] is int ? value!['freeBytes'] as int : null,
    );
  }

  Future<T> _withLocalArchive<T>(
    Computer computer,
    Future<T> Function(native.BridgeClient) read,
  ) async {
    final epoch = _clientGenerations[computer.id] ?? 0;
    final access = archiveAccessRevision(computer);
    bool current() =>
        !_closed &&
        !_removing.contains(computer.id) &&
        !_blocked.contains(computer.id) &&
        access == archiveAccessRevision(computer) &&
        epoch == (_clientGenerations[computer.id] ?? 0);
    if (!current()) throw StateError('Connection is closed');
    final relay = computer.relay;
    if (relay != null &&
        !await cloudAccounts.enabled(relay.origin, relay.accountId)) {
      throw StateError('Sign in to this cloud server again');
    }
    final client = await _open(computer);
    if (!current()) throw StateError('Connection is closed');
    final value = await read(client);
    if (!current() || !identical(_clients[computer.id], client)) {
      throw StateError('Connection is closed');
    }
    return value;
  }

  @override
  Future<String?> historyCatalog(Computer computer, String cursor) =>
      _call(computer.id, (client) => client.historyCatalog(cursor: cursor));
  @override
  Future<String> historyTransferUsage(Computer computer) =>
      _call(computer.id, (client) => client.historyTransferUsage());
  @override
  Future<HistoryTransferProgress> prepareHistory(
    Computer computer,
    List<String> ids,
    String? priority, {
    ArchiveReadTarget? readTarget,
  }) => _call(
    computer.id,
    (client) => client.prepareHistory(
      ids: ids,
      priority: priority,
      readTarget: readTarget,
    ),
  );
  @override
  Future<HistoryTransferProgress?> historyTransferProgress(Computer computer) =>
      _withLocalArchive(computer, (client) => client.historyProgress());
  @override
  Future<HistoryTransferProgress?> advanceHistory(
    Computer computer, {
    int? freeBytes,
  }) => _call(
    computer.id,
    (client) => client.advanceHistory(freeBytes: freeBytes),
  );
  @override
  Future<void> controlHistory(
    Computer computer,
    HistoryTransferControl control,
  ) => _withLocalArchive(
    computer,
    (client) => client.controlHistory(control: control),
  );
  @override
  Future<List<ArchivedChat>> offlineChats(Computer computer) =>
      _withLocalArchive(computer, (client) => client.offlineChats());

  @override
  Future<ArchiveReadAccess?> verifyArchiveRead(
    SessionRef session,
    String account,
  ) => _call(
    session.computerId,
    (client) => client.verifyArchiveRead(session: session, account: account),
  );

  @override
  Future<HistoryPage?> archivedHistoryBefore(
    Computer computer,
    ArchiveReadAccess access,
    String key,
    String version,
  ) => _withLocalArchive(
    computer,
    (client) => client.archivedHistoryBefore(
      session: access.session,
      access: access,
      key: key,
      version: version,
    ),
  );

  @override
  Future<HistoryPage> offlineHistory(
    Computer computer,
    SessionRef session,
    int offset,
  ) => _withLocalArchive(
    computer,
    (client) => client.offlineHistory(session: session, offset: offset),
  );
  @override
  Future<DownloadChunk> offlineAttachment(
    Computer computer,
    SessionRef session,
    String version,
    int offset, {
    ArchiveReadAccess? access,
    String? recordKey,
  }) => _withLocalArchive(
    computer,
    (client) => client.offlineAttachment(
      session: session,
      version: version,
      offset: offset,
      access: access,
      recordKey: recordKey,
    ),
  );
  @override
  Future<HistoryCleanup> clearOfflineHistory(
    Computer computer,
    int start,
    int end,
  ) => _withLocalArchive(
    computer,
    (client) => client.clearOfflineHistory(start: start, end: end),
  );
}

class _ArchiveAuthorizationAttempt with WidgetsBindingObserver {
  bool current = true;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (const {
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.detached,
    }.contains(state)) {
      current = false;
      unawaited(
        const MethodChannel('dev.waken.bridge_mobile/history_transfer')
            .invokeMethod<void>('cancelArchiveAuthorization')
            .catchError((Object _) {}),
      );
    }
  }
}

class _NativeLocalHistoryLease extends LocalHistoryLease
    with WidgetsBindingObserver
    implements OfflineInspectionReader {
  _NativeLocalHistoryLease({
    required this.reader,
    required this.account,
    required this.changes,
    required this.current,
    required this.clear,
  }) {
    changes.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
  }
  final LocalArchiveReader reader;
  @override
  Future<String> offlineInspections(
    Computer computer,
    SessionRef session, {
    String? account,
  }) => _read(computer, () => reader.inspections(session: session));
  @override
  final LocalArchiveAccount account;
  final Listenable changes;
  final bool Function() current;
  final Future<HistoryCleanup> Function(int, int) clear;
  bool _active = true;
  @override
  bool get valid => _active && current();
  void _changed() {
    if (!valid) unawaited(close());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (const {
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.detached,
    }.contains(state)) {
      unawaited(close());
    }
  }

  Future<T> _read<T>(Computer computer, Future<T> Function() work) async {
    if (!valid || computer.id != account.computerId) {
      throw StateError('Offline authorization expired');
    }
    try {
      final value = await work();
      if (!valid) throw StateError('Offline authorization expired');
      return value;
    } catch (_) {
      await close();
      rethrow;
    }
  }

  @override
  Future<List<ArchivedChat>> offlineChats(Computer computer) =>
      _read(computer, reader.chats);
  @override
  Future<HistoryPage> offlineHistory(
    Computer computer,
    SessionRef session,
    int offset,
  ) => _read(computer, () => reader.history(session: session, offset: offset));
  @override
  Future<DownloadChunk> offlineAttachment(
    Computer computer,
    SessionRef session,
    String version,
    int offset, {
    ArchiveReadAccess? access,
    String? recordKey,
  }) => _read(
    computer,
    () => reader.attachment(session: session, version: version, offset: offset),
  );
  @override
  Future<HistoryCleanup> clearOfflineHistory(
    Computer computer,
    int start,
    int end,
  ) async {
    if (!valid || computer.id != account.computerId) {
      throw StateError('Offline authorization expired');
    }
    return clear(start, end);
  }

  @override
  Future<void> close() async {
    if (!_active) return;
    _active = false;
    changes.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    notifyListeners();
    await reader.close();
  }
}
