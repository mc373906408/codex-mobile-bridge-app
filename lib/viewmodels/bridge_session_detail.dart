part of 'bridge_view_model.dart';

extension BridgeSessionDetail on BridgeViewModel {
  Future<void> openSession(
    SessionRef session, {
    bool activate = false,
    bool returning = false,
  }) async {
    if ((!returning && busy) ||
        !foreground ||
        !authenticated ||
        session.computerId != computer?.id) {
      return;
    }
    final generation = ++_selectionGeneration;
    final scope = _listSnapshotScope(session);
    final prefetch = _listSnapshotReads[scope];
    final watch = _takeWatch();
    if (returning) {
      unawaited(flushDraft());
      unawaited(_stopWatch(watch).catchError((Object _) {}));
    } else {
      await Future.wait([flushDraft(), _stopWatch(watch)]);
    }
    if (_disposed ||
        generation != _selectionGeneration ||
        !foreground ||
        !authenticated) {
      return;
    }
    if (_draftFailed && !returning) {
      fresh = false;
      _notify();
      return;
    }
    selected = session;
    _invalidateOlderRead();
    _setHistoryOffline(false);
    _discardChatArchive();
    _clearSnapshotNotice();
    snapshot = null;
    _resetProcesses();
    _deferredConversation = null;
    transcriptFollowing = true;
    _chatPreview = relayRecovering ? null : _chatPreviews.read(session);
    messages = [];
    pending = [];
    attachments = [];
    draftText = '';
    draftOptions = {};
    _draftAccount = '';
    _draftReady = false;
    _draftRevision = 0;
    _draftFailed = false;
    fresh = false;
    loadingHistory = true;
    error = null;
    hasMoreHistory = false;
    _before = null;
    _historyEpoch = '';
    _notify();
    if (_chatPreview == null && !relayRecovering) {
      unawaited(_readPersistentChatPreview(session, generation));
    }
    try {
      SessionSnapshot? value;
      if (prefetch != null && _currentListSnapshotScope(scope)) {
        try {
          final preloaded = await prefetch;
          if (_currentListSnapshotScope(scope) &&
              preloaded.session == session &&
              preloaded.accountIdentity.isNotEmpty) {
            value = preloaded;
          }
        } catch (_) {}
        if (!_current(generation, session) || !foreground || !authenticated) {
          return;
        }
      }
      value ??= await repository.snapshot(session);
      if (!_current(generation, session) || !foreground || !authenticated) {
        return;
      }
      if (value.session != session) {
        throw StateError(
          'Session state or account changed. Refresh before trying again',
        );
      }
      await _applySnapshot(value, generation);
      if (!_current(generation, session) || !foreground || !authenticated) {
        return;
      }
      _watchSession(session, generation);
      if (activate && _current(generation, session)) {
        loadingHistory = false;
        await connectSession();
      }
    } catch (value) {
      if (_current(generation, session)) {
        if (snapshot == null) _discardChatPreviews();
        error = value;
      }
    } finally {
      if (_current(generation, session)) {
        loadingHistory = false;
        _notify();
      }
    }
  }

  Future<void> _readPersistentChatPreview(
    SessionRef session,
    int generation,
  ) async {
    final account = _readAccounts[sessionKey(session)];
    if (account == null || account.isEmpty) return;
    final revision = _chatPreviewGeneration;
    try {
      final stored = await repository.cachedChatPreview(session, account);
      if (!_current(generation, session) ||
          !foreground ||
          !authenticated ||
          relayRecovering ||
          !loadingHistory ||
          snapshot != null ||
          revision != _chatPreviewGeneration ||
          _readAccounts[sessionKey(session)] != account ||
          stored == null ||
          stored.account != account ||
          stored.history.messages.isEmpty ||
          stored.history.reset) {
        return;
      }
      _chatPreview = ChatPreview(
        session: session,
        account: stored.account,
        epoch: stored.history.epoch,
        title: stored.title,
        messages: stored.history.messages,
      );
      _notify();
    } catch (_) {
      return;
    }
  }

  bool _current(int generation, SessionRef session) =>
      !_disposed && generation == _selectionGeneration && selected == session;

  void _watchSession(SessionRef session, int generation) {
    if (_watch != null || !chatVisible || !foreground) return;
    final id = repository.newId();
    _subscriptionId = id;
    _subscriptionComputer = session.computerId;
    bool current() =>
        _current(generation, session) &&
        foreground &&
        chatVisible &&
        _subscriptionId == id;
    _watch = repository
        .watch(session, id)
        .listen(
          (event) {
            if (!current() || event.subscriptionId != id) return;
            if (event.snapshot case final value?) {
              unawaited(
                _applySnapshot(value, generation).catchError((Object value) {
                  if (current()) _watchReadFailed(value);
                }),
              );
            } else {
              if (event.authenticationRequired) auth = null;
              _watchReadFailed(
                event.message,
                offline: event.offline && authenticated,
              );
            }
          },
          onError: (Object value) {
            if (current()) _watchReadFailed(value);
          },
          onDone: () {
            if (!current()) return;
            _takeWatch();
            fresh = false;
            _notify();
          },
        );
  }

  void _watchReadFailed(Object failure, {bool offline = false}) {
    ++_snapshotGeneration;
    fresh = false;
    _setHistoryOffline(offline);
    if (offline) {
      _chatArchive?.recheck = null;
    } else {
      ++_historyRevision;
      _invalidateOlderRead();
      _discardChatArchive();
    }
    error = failure;
    _watchErrorRevision = _errorRevision;
    _notify();
  }

  Future<void> refreshSessionHistory() async {
    final session = selected;
    if (session == null ||
        !foreground ||
        !authenticated ||
        busy ||
        refreshingSessionHistory) {
      return;
    }
    if (snapshot == null) {
      await openSession(session);
      return;
    }
    final generation = _selectionGeneration, revision = _snapshotGeneration;
    _historyRefreshSelection = generation;
    _notify();
    try {
      final value = await repository.snapshot(session);
      if (!_current(generation, session) || !foreground || !authenticated) {
        return;
      }
      if (revision == _snapshotGeneration) {
        await _applySnapshot(value, generation);
      }
      if (_current(generation, session) && foreground && authenticated) {
        _watchSession(session, generation);
      }
    } catch (value) {
      if (_current(generation, session) && revision == _snapshotGeneration) {
        error = value;
        _watchErrorRevision = _errorRevision;
      }
    } finally {
      if (_historyRefreshSelection == generation) {
        _historyRefreshSelection = null;
      }
      if (_current(generation, session)) _notify();
    }
  }

  void _observeSessionIdentity(SessionSnapshot value) {
    _observePins(value);
    _readAccounts[sessionKey(value.session)] = value.accountIdentity;
    _rememberListMessageTime(value);
    _chatPreviews.discardMismatch(value);
    if (_chatPreview case final preview?) {
      if (preview.session == value.session && !preview.matches(value)) {
        _chatPreview = null;
      }
    }
  }

  Future<void> _applySnapshot(
    SessionSnapshot value,
    int generation, {
    bool forceLatest = false,
  }) async {
    if (!_current(generation, value.session) || !foreground || !authenticated) {
      return;
    }
    final previousError = _watchErrorRevision;
    final update = ++_snapshotGeneration;
    final accountChanged = _draftAccount != value.accountIdentity;
    final archive = _currentChatArchive;
    var archiveMismatch = false;
    if (_historyOffline && archive != null && !accountChanged) {
      final verified = await _recheckChatArchive(archive);
      if (!_current(generation, value.session) ||
          !foreground ||
          !authenticated ||
          update != _snapshotGeneration ||
          !identical(_currentChatArchive, archive)) {
        return;
      }
      archive.recheck = null;
      archiveMismatch = !_sameArchive(verified, archive.access);
    }
    _setHistoryOffline(false);
    if (accountChanged ||
        archiveMismatch ||
        value.history.reset ||
        snapshot != null && _historyEpoch != value.history.epoch) {
      _discardChatArchive();
    }
    var incoming = value.history.messages;
    final sync = value.history.epoch == 'sync-v1';
    if (!forceLatest &&
        sync &&
        !accountChanged &&
        !archiveMismatch &&
        _historyEpoch == value.history.epoch &&
        !value.history.reset &&
        incoming.isNotEmpty &&
        messages.isNotEmpty &&
        value.history.before != null &&
        !incoming.any((row) => messages.any((old) => old.id == row.id))) {
      try {
        final bridge = await repository.history(
          value.session,
          value.history.before!,
        );
        if (!_current(generation, value.session) ||
            update != _snapshotGeneration ||
            !_canReadHistory) {
          return;
        }
        if (!bridge.reset &&
            bridge.epoch == value.history.epoch &&
            bridge.messages.any(
              (row) => messages.any((old) => old.id == row.id),
            )) {
          incoming = mergeConversationRows(bridge.messages, incoming);
        }
      } catch (_) {
        if (!_current(generation, value.session) ||
            update != _snapshotGeneration) {
          return;
        }
      }
      if (!transcriptFollowing &&
          !incoming.any((row) => messages.any((old) => old.id == row.id))) {
        _deferredConversation = value;
        incoming = messages;
      } else {
        _deferredConversation = null;
      }
    }
    final overlap = incoming.isEmpty
        ? -1
        : messages.indexWhere(
            (message) => sync
                ? incoming.any((row) => row.id == message.id)
                : message.id == incoming.first.id,
          );
    final deferred = identical(_deferredConversation, value);
    final preserve =
        !accountChanged &&
        !archiveMismatch &&
        !value.history.reset &&
        _historyEpoch == value.history.epoch &&
        (sync ? overlap >= 0 || deferred : overlap > 0);
    if (preserve && sync) {
      _rememberConversationRange(messages.take(overlap).toList());
    }
    if (!preserve &&
        (accountChanged ||
            archiveMismatch ||
            value.history.reset ||
            _historyEpoch != value.history.epoch ||
            messages.firstOrNull?.id != incoming.firstOrNull?.id ||
            _before != value.history.before ||
            hasMoreHistory != value.history.hasMore)) {
      ++_historyRevision;
      _invalidateOlderRead();
    }
    if (!preserve &&
        (messages.firstOrNull?.id != incoming.firstOrNull?.id ||
            _historyRowVersion(messages.firstOrNull) !=
                _historyRowVersion(incoming.firstOrNull))) {
      _currentChatArchive?.prefix = const [];
      _currentChatArchive?.exhausted = false;
    }
    messages = preserve
        ? sync
              ? mergeConversationRows(messages, incoming)
              : [...messages.take(overlap), ...incoming]
        : [...incoming];
    if (!preserve || sync && _before == null && !deferred) {
      _before = value.history.before;
      hasMoreHistory = value.history.hasMore;
    }
    final previous = snapshot;
    if (archiveMismatch ||
        value.history.reset ||
        (previous != null &&
            (previous.accountIdentity != value.accountIdentity ||
                previous.history.epoch != value.history.epoch))) {
      _resetAttachmentScope();
    }
    _historyEpoch = value.history.epoch;
    snapshot = value;
    if (value.connected && value.accountIdentity.isNotEmpty) {
      final raw = jsonDecode(value.metadata) as Map;
      final metadata = raw['session'] is Map ? raw['session'] as Map : raw;
      if (metadata['contextUsage'] is Map ||
          metadata['lastPromptContextUsage'] is Map ||
          metadata['contextUsageStatus'] == 'unsupported') {
        _contextReading = (viewKey(value), DateTime.now());
      }
    }
    final imageScope = attachmentReadScope;
    if (previous == null && imageScope != null) {
      _attachmentImages.discardOtherScopes(imageScope);
    }
    _observeSessionIdentity(value);
    _chatPreview = null;
    if (!relayRecovering) {
      final row = sessions
          .where((row) => row.session == value.session)
          .firstOrNull;
      _chatPreviews.remember(
        value,
        listRevision: row == null ? null : sessionListRevision(row),
      );
    }
    fresh = true;
    if (value.notice.isNotEmpty) {
      notice = value.notice;
      _snapshotNotice = value.notice;
    } else {
      _clearSnapshotNotice();
    }
    if (accountChanged && _draftReady) {
      // Persist the old scope before discarding its editor, never migrate across accounts.
      final oldDraft = Draft(
        text: draftText,
        attachments: [...attachments],
        revision: _draftRevision,
        options: jsonEncode(draftOptions),
      );
      final oldAccount = _draftAccount;
      unawaited(_saveDraftFor(value.session, oldAccount, oldDraft));
    }
    if (accountChanged || value.accountIdentity.isEmpty) {
      _draftTimer?.cancel();
      _draftReady = false;
      _draftAccount = value.accountIdentity;
      draftText = '';
      draftOptions = {};
      attachments = [];
      _draftRevision = 0;
      pending = [];
      _notify();
    }
    if (value.accountIdentity.isEmpty) {
      _clearRecoveredReadError(previousError);
      if (_watchErrorRevision == previousError) _watchErrorRevision = null;
      _notify();
      return;
    }
    if (!_draftReady) {
      final draftKey = (value.session, value.accountIdentity);
      var restored =
          _retainedDrafts[draftKey] ??
          await repository.draft(value.session, value.accountIdentity);
      if (!_current(generation, value.session) ||
          update != _snapshotGeneration ||
          _draftAccount != value.accountIdentity) {
        return;
      }
      final retained = _retainedDrafts[draftKey];
      if (retained != null && retained.revision >= restored.revision) {
        restored = retained;
      }
      draftText = restored.text;
      draftOptions = Map<String, dynamic>.from(
        jsonDecode(restored.options) as Map,
      );
      attachments = restored.attachments;
      _draftRevision = restored.revision;
      _draftReady = true;
      _draftFailed = _draftSaveFailures.contains(draftKey);
    }
    if (!value.capabilities.steer && steer) {
      draftOptions = {...draftOptions, 'mode': 'send'};
    }
    final unresolved = await repository.pending(
      value.session,
      value.accountIdentity,
    );
    if (!_current(generation, value.session) ||
        update != _snapshotGeneration ||
        _draftAccount != value.accountIdentity) {
      return;
    }
    pending = unresolved;
    _observeOfflineDelivery(value);
    _observeChatArchive(value);
    _observeProcesses();
    unawaited(_reconcileConversationRanges());
    _prefetchModelCatalog(value);
    _prefetchChatQuota(value);
    _clearRecoveredReadError(previousError);
    if (_watchErrorRevision == previousError) _watchErrorRevision = null;
    _notify();
  }

  DateTime? contextReadTime(SessionSnapshot target) =>
      !_disposed &&
          foreground &&
          authenticated &&
          computer?.id == target.session.computerId &&
          snapshot?.accountIdentity == target.accountIdentity &&
          _contextReading?.$1 == viewKey(target)
      ? _contextReading?.$2
      : null;

  Map<String, dynamic>? notificationSettingsReading(SessionSnapshot target) {
    final reading = _notificationSettingsReading;
    if (_disposed ||
        !foreground ||
        !authenticated ||
        computer?.id != target.session.computerId ||
        reading == null ||
        reading.$1 != viewKey(target) ||
        reading.$2 != _connectionGeneration) {
      return null;
    }
    return Map<String, dynamic>.from(reading.$3);
  }

  void rememberNotificationSettings(
    SessionSnapshot target,
    Map<String, dynamic> value,
  ) {
    if (_disposed ||
        !foreground ||
        !authenticated ||
        computer?.id != target.session.computerId ||
        selected == target.session &&
            snapshot?.accountIdentity != target.accountIdentity) {
      return;
    }
    _notificationSettingsReading = (
      viewKey(target),
      _connectionGeneration,
      Map<String, dynamic>.from(value),
    );
  }

  bool get _canReadHistory =>
      foreground &&
      authenticated &&
      fresh &&
      !relayRecovering &&
      !_historyOffline;

  bool get visibleHasMoreHistory =>
      _historyOffline ? _hasArchivedOlder : hasMoreHistory;

  bool get canLoadOlder =>
      snapshot != null &&
      selected != null &&
      !loadingHistory &&
      (_historyOffline
          ? _hasArchivedOlder
          : _canReadHistory && _before != null && hasMoreHistory);

  Object _beginOlderRead() {
    final request = _olderRead = Object();
    loadingHistory = true;
    _notify();
    return request;
  }

  void _invalidateOlderRead() {
    if (_olderRead == null) return;
    _olderRead = null;
    loadingHistory = false;
  }

  void _finishOlderRead(Object request) {
    if (!identical(_olderRead, request)) return;
    _invalidateOlderRead();
    _notify();
  }

  Future<void> loadOlder() async {
    if (!canLoadOlder) return;
    if (_historyOffline) return _loadArchivedOlder();
    final session = selected!, cursor = _before!;
    final generation = _selectionGeneration, revision = _historyRevision;
    bool current() =>
        _current(generation, session) &&
        revision == _historyRevision &&
        _canReadHistory;
    final request = _beginOlderRead();
    try {
      final page = await repository.history(session, cursor);
      if (!current()) return;
      if (page.reset || page.epoch != _historyEpoch) {
        _before = null;
        hasMoreHistory = false;
        _discardChatArchive();
        notice = 'History changed; refresh the latest view';
        return;
      }
      final known = messages.map((message) => message.id).toSet();
      final older = page.messages
          .where((message) => known.add(message.id))
          .toList();
      _trimArchivedPrefix(older);
      messages = nativeConversationSync
          ? mergeConversationRows(messages, page.messages, older: true)
          : [...older, ...messages];
      hasMoreHistory =
          page.hasMore && page.before != null && page.before != cursor;
      _before = hasMoreHistory ? page.before : null;
      _observeProcesses();
      if (nativeConversationSync) _rememberConversationRange(page.messages);
    } catch (value) {
      if (current()) error = value;
    } finally {
      _finishOlderRead(request);
    }
  }
}
