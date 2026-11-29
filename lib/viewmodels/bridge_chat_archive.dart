part of 'bridge_view_model.dart';

typedef _ChatArchiveScope = (int, int, SessionRef, String);

class _ChatArchive {
  _ChatArchive(this.scope, this.access);
  final _ChatArchiveScope scope;
  final ArchiveReadAccess access;
  List<ChatMessage> prefix = const [];
  bool exhausted = false;
  Future<ArchiveReadAccess?>? recheck;
}

extension BridgeChatArchive on BridgeViewModel {
  ChatArchiveRepository? get _chatArchives => switch (repository) {
    final ChatArchiveRepository archive => archive,
    _ => null,
  };

  _ChatArchiveScope? _archiveScope(SessionSnapshot? value) =>
      value != null &&
          value.session == selected &&
          value.accountIdentity.isNotEmpty
      ? (
          _connectionGeneration,
          _selectionGeneration,
          value.session,
          value.accountIdentity,
        )
      : null;

  _ChatArchive? get _currentChatArchive {
    final archive = _chatArchive;
    return foreground &&
            authenticated &&
            archive?.scope == _archiveScope(snapshot)
        ? archive
        : null;
  }

  bool get isReadingOffline => _historyOffline && _currentChatArchive != null;
  bool get refreshingSessionHistory =>
      _historyRefreshSelection == _selectionGeneration;

  DateTime? get archivedHistoryTime {
    final time = _currentChatArchive?.access.storedAt;
    return time == null || time <= 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(time);
  }

  List<ChatMessage> get transcriptMessages {
    final prefix = _currentChatArchive?.prefix;
    return projectConversation(
      prefix == null || prefix.isEmpty ? messages : [...prefix, ...messages],
    );
  }

  Set<String> get archivedHistoryKeys => {
    for (final row in _currentChatArchive?.prefix ?? const <ChatMessage>[])
      row.id,
  };

  ArchiveReadAccess? get chatArchiveReadAccess => _currentChatArchive?.access;

  void _setHistoryOffline(bool offline) {
    if (offline == _historyOffline) return;
    _historyOffline = offline;
    ++_historyRevision;
    _invalidateOlderRead();
  }

  void _discardChatArchive() {
    if (_historyOffline) _invalidateOlderRead();
    _chatArchive = null;
    _archiveProbe = null;
    ++_archiveProbeRevision;
  }

  void _observeChatArchive(SessionSnapshot value) {
    final scope = _archiveScope(value), repo = _chatArchives;
    if (scope == null || repo == null || !fresh || _archiveProbe == scope) {
      return;
    }
    _archiveProbe = scope;
    final revision = ++_archiveProbeRevision;
    unawaited(() async {
      try {
        final access = await repo.verifyArchiveRead(scope.$3, scope.$4);
        if (access == null && revision == _archiveProbeRevision) {
          // The nonblocking cache writer may still be persisting the first page.
          _archiveProbe = null;
        }
        if (!_disposed &&
            foreground &&
            authenticated &&
            revision == _archiveProbeRevision &&
            _archiveScope(snapshot) == scope &&
            access?.session == scope.$3 &&
            access?.account == scope.$4) {
          final current = _currentChatArchive;
          if (current == null || !_sameArchive(access, current.access)) {
            _chatArchive = _ChatArchive(scope, access!);
          }
          _notify();
        }
      } catch (_) {
        if (revision == _archiveProbeRevision) _archiveProbe = null;
      }
    }());
  }

  Future<ArchiveReadAccess?> _recheckChatArchive(_ChatArchive archive) async {
    try {
      return await (archive.recheck ??= _chatArchives!.verifyArchiveRead(
        archive.scope.$3,
        archive.scope.$4,
      ));
    } catch (_) {
      return null;
    }
  }

  bool _sameArchive(ArchiveReadAccess? next, ArchiveReadAccess old) =>
      next?.scope == old.scope &&
      next?.session == old.session &&
      next?.account == old.account &&
      next?.clearRevision == old.clearRevision &&
      next?.cacheEpoch == old.cacheEpoch &&
      (old.cacheEpoch.isNotEmpty || next?.storedAt == old.storedAt);

  bool get _hasArchivedOlder =>
      _currentChatArchive?.exhausted == false &&
      messages.isNotEmpty &&
      (_currentChatArchive!.prefix.isNotEmpty || hasMoreHistory);

  String? _historyRowVersion(ChatMessage? message) {
    if (message == null) return null;
    try {
      final metadata = jsonDecode(message.metadata);
      final version = metadata is Map ? metadata['version'] : null;
      return version is String && version.isNotEmpty ? version : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> _loadArchivedOlder() async {
    final archive = _currentChatArchive!, target = computer!;
    final boundary = archive.prefix.firstOrNull ?? messages.first;
    final version = _historyRowVersion(boundary);
    if (version == null) {
      archive.exhausted = true;
      _notify();
      return;
    }
    final revision = _historyRevision;
    bool current() =>
        !_disposed &&
        isReadingOffline &&
        identical(_currentChatArchive, archive) &&
        revision == _historyRevision;
    final request = _beginOlderRead();
    try {
      final page = await _chatArchives!.archivedHistoryBefore(
        target,
        archive.access,
        boundary.id,
        version,
      );
      if (!current()) return;
      if (page == null || page.reset || page.epoch != archive.access.scope) {
        archive.prefix = const [];
        archive.exhausted = true;
        return;
      }
      final known = transcriptMessages.map((row) => row.id).toSet();
      archive.prefix = [
        ...page.messages.where((row) => known.add(row.id)),
        ...archive.prefix,
      ];
      archive.exhausted =
          !page.hasMore ||
          page.before == null ||
          page.before == boundary.id ||
          archive.prefix.firstOrNull?.id != page.before;
    } catch (value) {
      if (current()) error = value;
    } finally {
      _finishOlderRead(request);
    }
  }

  void _trimArchivedPrefix(List<ChatMessage> online) {
    final archive = _currentChatArchive;
    if (archive == null || archive.prefix.isEmpty || online.isEmpty) return;
    final keys = online.map((row) => row.id).toSet();
    final overlap = archive.prefix.indexWhere((row) => keys.contains(row.id));
    archive.prefix = overlap < 0
        ? const []
        : archive.prefix.take(overlap).toList();
    archive.exhausted = false;
  }

  Future<HistoryCleanup> clearArchive(
    Computer target,
    int start,
    int end,
  ) async {
    final repo = archiveRepository;
    if (repo == null) throw StateError('Offline history unavailable');
    if (computer == target) {
      _discardChatArchive();
      _discardChatPreviews();
      _notify();
    }
    final result = await repo.clearOfflineHistory(target, start, end);
    if (computer == target) {
      _discardChatArchive();
      _discardChatPreviews();
      if (snapshot case final value?) _observeChatArchive(value);
      _notify();
    }
    return result;
  }
}
