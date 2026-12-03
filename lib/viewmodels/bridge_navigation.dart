part of 'bridge_view_model.dart';

extension BridgeNavigation on BridgeViewModel {
  Future<void> backToComputers() async {
    if (_disposed || computer == null) return;
    final saving = flushDraft();
    final watch = _takeWatch();
    _clearConnectionState();
    _notify();
    unawaited(saving);
    unawaited(_stopWatch(watch).catchError((Object _) {}));
  }

  void _clearConnectionState() {
    unawaited(_connectionWatch?.cancel());
    _connectionWatch = null;
    _cloudRecoveryComputer = null;
    _snapshotNotice = null;
    // Invalidate reads started before or during draft persistence.
    ++_connectionGeneration;
    ++_selectionGeneration;
    ++_listGeneration;
    _pendingNotification = null;
    _draftTimer?.cancel();
    _searchTimer?.cancel();
    _invalidateOlderRead();
    _setHistoryOffline(false);
    _discardChatArchive();
    computer = null;
    _syncActivitySubscription();
    selected = null;
    snapshot = null;
    auth = null;
    clients = [];
    sessions = [];
    environmentIssues = const [];
    messages = [];
    pending = [];
    pendingCreations = [];
    draftText = '';
    attachments = [];
    _draftReady = false;
    _draftFailed = false;
    _draftAccount = '';
    _draftRevision = 0;
    nextOffset = null;
    hasMoreHistory = false;
    _before = null;
    _historyEpoch = '';
    query = '';
    notice = null;
    error = null;
    fresh = false;
    loading = false;
    loadingHistory = false;
  }

  Future<void> backToSessions() async {
    if (_disposed) return;
    ++_selectionGeneration;
    final saving = flushDraft();
    final watch = _takeWatch();
    _clearRecoveredReadError(_watchErrorRevision);
    _watchErrorRevision = null;
    _invalidateOlderRead();
    _setHistoryOffline(false);
    _discardChatArchive();
    _clearSnapshotNotice();
    selected = null;
    snapshot = null;
    _chatPreview = null;
    fresh = false;
    loadingHistory = false;
    _draftReady = false;
    _draftAccount = '';
    _draftRevision = 0;
    _draftFailed = false;
    draftText = '';
    draftOptions = {};
    attachments = [];
    messages = [];
    pending = [];
    _notify();
    unawaited(saving);
    unawaited(_stopWatch(watch).catchError((Object _) {}));
  }

  void _clearSnapshotNotice() {
    if (_snapshotNotice != null && notice == _snapshotNotice) notice = null;
    _snapshotNotice = null;
  }

  _SessionWatch _takeWatch() {
    final watch = (
      subscription: _watch,
      id: _subscriptionId,
      computerId: _subscriptionComputer,
    );
    _watch = null;
    _subscriptionId = null;
    _subscriptionComputer = null;
    return watch;
  }

  Future<void> _stopWatch([_SessionWatch? target]) async {
    final watch = target ?? _takeWatch();
    await Future.wait([
      if (watch.id != null && watch.computerId != null)
        repository.cancelWatch(watch.computerId!, watch.id!),
      if (watch.subscription != null) watch.subscription!.cancel(),
    ]);
  }

  Future<void> setForeground(bool value) async {
    if (foreground == value) return;
    foreground = value;
    _syncActivitySubscription();
    final lifecycle = ++_lifecycleGeneration;
    final generation = ++_connectionGeneration;
    ++_listGeneration;
    ++_selectionGeneration;
    _invalidateOlderRead();
    _setHistoryOffline(false);
    _discardChatArchive();
    if (!value) {
      await _connectionWatch?.cancel();
      _connectionWatch = null;
      fresh = false;
      loading = false;
      loadingHistory = false;
      _notify();
      await Future.wait([flushDraft(), _stopWatch(), repository.pause()]);
      return;
    }
    final target = computer, session = selected;
    final selection = _selectionGeneration;
    // Refresh foreground controls even when no gateway needs reconnecting.
    _notify();
    if (target == null || _returningHome) return;
    try {
      await _observeConnection(target);
      final status = await repository.connect(target);
      if (_disposed ||
          lifecycle != _lifecycleGeneration ||
          generation != _connectionGeneration ||
          !foreground) {
        return;
      }
      auth = status;
      if (!authenticated) {
        fresh = false;
        _notify();
        return;
      }
      await _loadConnected(generation);
      if (_disposed ||
          lifecycle != _lifecycleGeneration ||
          generation != _connectionGeneration ||
          !foreground) {
        return;
      }
      if (session != null &&
          !busy &&
          selection == _selectionGeneration &&
          selected == session) {
        await openSession(session);
      }
      await _resolveNotification();
    } catch (value) {
      if (generation == _connectionGeneration) {
        fresh = false;
        error = value;
        _connectionReadErrorRevision = _errorRevision;
        _notify();
      }
    }
  }
}
