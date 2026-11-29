part of 'bridge_view_model.dart';

extension BridgeHistoryArchive on BridgeViewModel {
  HistoryArchiveRepository? get archiveRepository =>
      repository is HistoryArchiveRepository
      ? repository as HistoryArchiveRepository
      : null;

  HistoryTransferProgress? get archiveProgress =>
      _archiveTarget == null ? null : _archiveProgress;
  ArchiveConditions? get archiveConditions => _archiveConditions;
  String? get archiveWait => _archiveWait;
  int get archivePanelReveal => _archivePanelReveal;
  void revealArchivePanel() {
    _archivePanelReveal++;
    _scheduleArchive();
    _notify();
  }

  void _syncArchiveLifecycle() {
    if (archiveRepository == null) return;
    final computer = this.computer;
    final target =
        foreground && authenticated && !_returningHome && computer != null
        ? (_connectionGeneration, computer)
        : null;
    if (_archiveTarget == target) return;
    _archiveTimer?.cancel();
    _archiveProgress = null;
    _archiveConditions = null;
    _archiveWait = null;
    _meteredArchiveEpoch = null;
    _archiveTarget = target;
    if (target != null) _scheduleArchive();
  }

  void _scheduleArchive([Duration delay = Duration.zero]) {
    final target = _archiveTarget;
    if (target == null || _archiveFlight == target) return;
    _archiveTimer?.cancel();
    _archiveTimer = Timer(delay, () => unawaited(_advanceArchive(target)));
  }

  Future<void> _advanceArchive((int, Computer) target) async {
    final repo = archiveRepository;
    if (_disposed ||
        _archiveTarget != target ||
        repo == null ||
        _archiveFlight == target) {
      return;
    }
    _archiveFlight = target;
    var delay = const Duration(milliseconds: 400);
    try {
      final previous = await repo.historyTransferProgress(target.$2);
      if (_disposed || _archiveTarget != target) return;
      _archiveProgress = previous;
      _notify();
      if (previous != null &&
          const {
            'running',
            'preparing',
            'ready',
            'paused',
          }.contains(previous.state)) {
        final conditions = await repo.historyTransferConditions();
        if (_disposed || _archiveTarget != target) return;
        _archiveConditions = conditions;
        if (previous.state == 'ready' || previous.state == 'paused') return;
        if (_meteredArchiveEpoch != conditions.epoch || conditions.unmetered) {
          _meteredArchiveEpoch = null;
        }
        _archiveWait = !conditions.available || relayRecovering
            ? 'offline'
            : previous.state == 'running' &&
                  !conditions.unmetered &&
                  _meteredArchiveEpoch == null
            ? 'network'
            : null;
        if (_archiveWait != null) return;
        final next = await repo.advanceHistory(
          target.$2,
          freeBytes: conditions.freeBytes,
        );
        if (_disposed || _archiveTarget != target) return;
        _archiveProgress = next;
        if (next?.state == 'completed') {
          _archiveProbe = null;
          if (snapshot case final value?) _observeChatArchive(value);
        }
        if (next?.state == 'running' &&
            (next?.processedBytes != previous.processedBytes ||
                next?.downloadedBytes != previous.downloadedBytes)) {
          delay = const Duration(milliseconds: 30);
        }
      }
    } catch (_) {
      delay = const Duration(seconds: 3);
      if (!_disposed &&
          _archiveTarget == target &&
          _archiveProgress?.state == 'running') {
        _archiveWait = 'offline';
      }
    } finally {
      if (_archiveFlight == target) _archiveFlight = null;
      if (!_disposed && _archiveTarget == target) {
        _notify();
        final state = _archiveProgress?.state;
        if (const {'running', 'preparing', 'ready', 'paused'}.contains(state)) {
          _scheduleArchive(
            state == 'ready' || state == 'paused'
                ? const Duration(seconds: 2)
                : delay,
          );
        }
      }
    }
  }

  Future<void> prepareArchive(Computer target, List<String> ids) async {
    final scope = _archiveTarget, repo = archiveRepository;
    if (scope == null || scope.$2 != target || repo == null) {
      throw StateError('Connection changed; reopen this page');
    }
    try {
      final current = snapshot;
      final result = await repo.prepareHistory(
        target,
        ids,
        selected?.id,
        readTarget:
            fresh &&
                current != null &&
                current.session == selected &&
                current.accountIdentity.isNotEmpty
            ? ArchiveReadTarget(
                session: current.session,
                account: current.accountIdentity,
              )
            : null,
      );
      if (_disposed || scope != _archiveTarget) return;
      _archiveProgress = result;
      _notify();
    } finally {
      if (!_disposed && scope == _archiveTarget) _scheduleArchive();
    }
  }

  Future<void> controlArchive(
    HistoryTransferControl action, {
    String? allowMetered,
  }) async {
    final scope = _archiveTarget, repo = archiveRepository;
    if (scope == null || repo == null) return;
    if (action == HistoryTransferControl.start ||
        action == HistoryTransferControl.resume) {
      final conditions = await repo.historyTransferConditions();
      if (_disposed || scope != _archiveTarget) return;
      _archiveConditions = conditions;
      if (!conditions.available ||
          !conditions.unmetered &&
              (conditions.epoch.isEmpty || conditions.epoch != allowMetered)) {
        _notify();
        throw StateError('Network changed; confirm the transfer again');
      }
      _meteredArchiveEpoch = conditions.unmetered ? null : allowMetered;
    } else {
      _meteredArchiveEpoch = null;
    }
    if (action != HistoryTransferControl.resume ||
        _archiveProgress?.state != 'running') {
      await repo.controlHistory(scope.$2, action);
    }
    final result = await repo.historyTransferProgress(scope.$2);
    if (_disposed || scope != _archiveTarget) return;
    _archiveWait = null;
    _archiveProgress = result;
    _notify();
    _scheduleArchive();
  }
}
