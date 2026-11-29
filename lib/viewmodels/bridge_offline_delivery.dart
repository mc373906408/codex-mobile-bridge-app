part of 'bridge_view_model.dart';

typedef _OfflineScope = (int, int, SessionRef, String);

extension BridgeOfflineDelivery on BridgeViewModel {
  _OfflineScope? get _offlineScope {
    final session = selected;
    return repository.supportsOfflineDelivery &&
            authenticated &&
            _draftReady &&
            _draftAccount.isNotEmpty &&
            session != null
        ? (_connectionGeneration, _selectionGeneration, session, _draftAccount)
        : null;
  }

  List<OfflineMessage> get offlineMessages =>
      _offlineRowsScope != null && _offlineScope == _offlineRowsScope
      ? _offlineRows
      : const [];

  bool get offlineComposer =>
      _offlineVerified != null &&
      _offlineScope == _offlineVerified &&
      !loadingHistory &&
      (!fresh || relayRecovering);

  bool get canStoreOfflineMessage =>
      offlineComposer &&
      foreground &&
      draftEditable &&
      !busy &&
      !_draftFailed &&
      !stoppingMessage &&
      stagedAttachments.isEmpty &&
      _attachmentCount <= 10 &&
      draftOptions['workMode'] != 'goal' &&
      hasComposerDraft &&
      !pending.any((operation) => operation.action == 'send');

  void _observeOfflineDelivery(SessionSnapshot value) {
    final scope = _offlineScope;
    if (scope == null ||
        scope.$3 != value.session ||
        scope.$4 != value.accountIdentity) {
      return;
    }
    if (_offlineRowsScope != scope) {
      unawaited(_loadOfflineMessages(scope).catchError((Object _) {}));
    }
    if (!value.capabilities.send) {
      if (_offlineVerified == scope) _offlineVerified = null;
      if (_offlineProbed == scope) _offlineProbed = null;
      return;
    }
    if (_offlineProbed == scope) return;
    _offlineProbed = scope;
    unawaited(() async {
      try {
        final supported = await repository.verifyOfflineDelivery(
          scope.$3,
          scope.$4,
        );
        if (!_disposed &&
            foreground &&
            _offlineScope == scope &&
            snapshot?.capabilities.send == true) {
          _offlineVerified = supported ? scope : null;
          _notify();
        }
      } catch (_) {
        if (_offlineProbed == scope) _offlineProbed = null;
      }
    }());
  }

  Future<void> _loadOfflineMessages(_OfflineScope scope) async {
    final request = ++_offlineReadRevision;
    final rows = await repository.offlineMessages(scope.$3, scope.$4);
    if (_disposed ||
        _offlineScope != scope ||
        request != _offlineReadRevision) {
      return;
    }
    _offlineRowsScope = scope;
    _offlineRows = rows;
    _notify();
  }

  void _syncOfflineDeliveryLifecycle() {
    if (!repository.supportsOfflineDelivery) return;
    final computer = this.computer;
    final target =
        foreground && authenticated && !_returningHome && computer != null
        ? (_connectionGeneration, computer)
        : null;
    if (_offlineTarget == target) return;
    _offlineTimer?.cancel();
    if (_offlineTarget case (_, final previous)) {
      unawaited(repository.cancelOfflineDelivery(previous));
    }
    _offlineTarget = target;
    if (target != null) _wakeOfflineDelivery();
  }

  void _wakeOfflineDelivery([
    Duration delay = const Duration(milliseconds: 150),
  ]) {
    final target = _offlineTarget;
    if (target == null) return;
    if (_offlineRunning == target) {
      _offlineWakeAgain = target;
      return;
    }
    _offlineTimer?.cancel();
    _offlineTimer = Timer(
      delay,
      () => unawaited(_flushOfflineDelivery(target)),
    );
  }

  Future<void> _flushOfflineDelivery((int, Computer) target) async {
    if (_disposed || _offlineTarget != target || !foreground) return;
    _offlineRunning = target;
    var remaining = true;
    try {
      remaining = await repository.flushOfflineDelivery(target.$2);
      if (_offlineTarget == target) {
        if (_offlineScope case final scope?) await _loadOfflineMessages(scope);
      }
    } catch (_) {
    } finally {
      if (_offlineRunning == target) _offlineRunning = null;
      final added = _offlineWakeAgain == target;
      if (added) _offlineWakeAgain = null;
      if (!_disposed && _offlineTarget == target) {
        if (added) {
          _wakeOfflineDelivery();
        } else if (remaining) {
          _wakeOfflineDelivery(const Duration(seconds: 3));
        }
      }
    }
  }

  Future<void> storeOfflineMessage() async {
    final scope = _offlineScope;
    if (scope == null || !canStoreOfflineMessage) return;
    busy = true;
    storingOfflineMessage = true;
    error = null;
    _notify();
    try {
      await flushDraft();
      if (_disposed || _offlineScope != scope || _draftFailed || !foreground) {
        return;
      }
      final revision = await repository.enqueueOffline(
        scope.$3,
        scope.$4,
        Draft(
          text: draftText,
          attachments: [...attachments],
          revision: _draftRevision,
          options: jsonEncode(draftOptions),
        ),
        locale == 'zh' ? 'zh-CN' : 'en-US',
      );
      if (_disposed || selected != scope.$3 || _draftAccount != scope.$4) {
        return;
      }
      draftText = '';
      draftOptions = {};
      attachments = [];
      _draftRevision = revision;
      _wakeOfflineDelivery();
      await _loadOfflineMessages(scope);
    } catch (failure) {
      if (_offlineScope == scope) error = failure;
    } finally {
      storingOfflineMessage = false;
      busy = false;
      _notify();
    }
  }

  Future<void> changeOfflineMessage(
    SessionRef session,
    String account,
    OfflineMessage row,
    String? text,
  ) async {
    final scope = _offlineScope;
    if (_disposed ||
        !foreground ||
        scope == null ||
        scope.$3 != session ||
        scope.$4 != account ||
        !offlineMessages.any(
          (item) => item.id == row.id && item.state != 'checking',
        )) {
      throw StateError('Offline outbox message changed');
    }
    await repository.changeOffline(session, account, row.id, text);
    _wakeOfflineDelivery();
    await _loadOfflineMessages(scope);
  }
}
