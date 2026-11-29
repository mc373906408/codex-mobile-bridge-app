part of 'bridge_view_model.dart';

class _AccountQuotaRead {
  _AccountQuotaRead(this.key);

  final String key;
  QuotaJson value = const {};
  Object? error;
  DateTime? attemptedAt, loadedAt;
  Future<void>? pending;
}

extension BridgeChatQuota on BridgeViewModel {
  bool _quotaScopeCurrent(SessionSnapshot target) =>
      !_disposed &&
      foreground &&
      authenticated &&
      !_returningHome &&
      snapshot?.session == target.session &&
      _modelCatalogKey(snapshot!) == _modelCatalogKey(target);

  bool _codexQuotaAvailable(SessionSnapshot target) =>
      target.session.provider == Provider.codex &&
      computer?.relay == null &&
      (target.session.environment == 'local' && target.session.entry.isEmpty ||
          target.session.environment == target.session.entry &&
              target.session.entry.startsWith('codex:'));

  ChatQuota? chatQuota(SessionSnapshot target) {
    if (!_quotaScopeCurrent(target)) return null;
    final key = _modelCatalogKey(target);
    if (target.session.provider == Provider.codex) {
      final read = _accountQuotaRead;
      if (read?.key != key) return null;
      return ChatQuota.codex(read!.value, error: read.error);
    }
    final raw = Map<String, dynamic>.from(jsonDecode(target.metadata) as Map);
    final state = raw['session'] is Map
        ? Map<String, dynamic>.from(raw['session'] as Map)
        : raw;
    return ChatQuota.desktop(state, _modelCatalogs[key]?.value, target.model);
  }

  DateTime? quotaReadTime(SessionSnapshot target) {
    if (!_quotaScopeCurrent(target)) return null;
    return _accountQuotaRead?.key == _modelCatalogKey(target)
        ? _accountQuotaRead?.loadedAt
        : null;
  }

  void _prefetchChatQuota(SessionSnapshot target) {
    if (!_codexQuotaAvailable(target) ||
        !target.connected ||
        !_quotaScopeCurrent(target)) {
      return;
    }
    unawaited(loadChatQuota(target).catchError((Object _) {}));
  }

  Future<void> loadChatQuota(
    SessionSnapshot target, {
    bool refresh = false,
  }) async {
    if (!_quotaScopeCurrent(target) || !fresh || relayRecovering) {
      throw StateError('Account changed; reopen this page');
    }
    if (target.session.provider != Provider.codex) {
      await loadModelCatalog(target, refresh: refresh);
      return;
    }
    if (!_codexQuotaAvailable(target)) return;
    final key = _modelCatalogKey(target);
    if (_accountQuotaRead?.key != key) {
      _accountQuotaRead = _AccountQuotaRead(key);
    }
    final read = _accountQuotaRead!;
    if (read.pending case final task?) return task;
    final now = DateTime.now();
    if (!refresh &&
        read.attemptedAt != null &&
        now.difference(read.attemptedAt!) <
            Duration(minutes: read.error == null ? 5 : 1)) {
      return;
    }
    read.attemptedAt = now;
    final task = () async {
      bool current() =>
          _quotaScopeCurrent(target) && _accountQuotaRead == read && fresh;
      try {
        final raw = await repository.sessionResource(
          target.session,
          SessionResource.accountQuota,
          {'refresh': refresh},
        );
        if (!current()) return;
        final value = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        if (value['visible'] is! bool) return;
        final verified = await repository.snapshot(target.session);
        if (!current() || _modelCatalogKey(verified) != key) return;
        if (read.value['accountKey'] != value['accountKey'] ||
            value['visible'] != true ||
            value['error'] == null ||
            value['error'] == '') {
          read.value = value;
          read.loadedAt = now;
        }
        read.error = value['error'] is String && value['error'] != ''
            ? value['error']
            : null;
      } catch (error) {
        if (current()) read.error = error;
      } finally {
        read.pending = null;
        if (current() && (read.value.isNotEmpty || refresh)) _notify();
      }
    }();
    read.pending = task;
    return task;
  }
}
