part of 'bridge_view_model.dart';

typedef _ProcessScope = (int, int, SessionRef, String);

class _ProcessGroup {
  _ProcessGroup(this.descriptor);
  ChatMessage descriptor;
  List<ChatMessage> rows = [];
  String? previous, next, loadedVersion, errorDirection;
  bool open = false, userOpen = false, runningWindow = false;
  Object? request, filling;
  String get version => conversationRow(descriptor)['version'] as String? ?? '';
  String get turn => conversationRow(descriptor)['turnId'] as String? ?? '';
  String get status =>
      conversationRow(descriptor)['turnStatus'] as String? ?? '';
}

extension BridgeConversationSync on BridgeViewModel {
  void setTranscriptFollowing(bool following) {
    if (transcriptFollowing == following) return;
    transcriptFollowing = following;
    final deferred = _deferredConversation;
    if (following &&
        deferred != null &&
        _canReadHistory &&
        selected == deferred.session) {
      _deferredConversation = null;
      unawaited(
        _applySnapshot(deferred, _selectionGeneration, forceLatest: true),
      );
    }
  }

  _ProcessScope? get _currentProcessScope =>
      snapshot == null || selected == null
      ? null
      : (
          _connectionGeneration,
          _selectionGeneration,
          selected!,
          snapshot!.accountIdentity,
        );

  bool get nativeConversationSync => _historyEpoch == 'sync-v1';

  void _resetProcesses() {
    for (final group in _processes.values) {
      group.request = null;
      group.filling = null;
    }
    _processes.clear();
    _processScope = null;
    _deferredConversation = null;
    _syncRanges.clear();
    _syncRangeRequest = null;
  }

  void _rememberConversationRange(List<ChatMessage> rows) {
    for (var offset = 0; offset < rows.length; offset += 80) {
      final slice = rows.skip(offset).take(80).toList();
      if (slice.isNotEmpty) {
        _syncRanges[slice.first.id] = (slice.first.id, slice.last.id);
      }
    }
  }

  Future<void> _reconcileConversationRanges() async {
    final scope = _processScope;
    if (scope == null ||
        _syncRanges.isEmpty ||
        _syncRangeRequest != null ||
        !_canReadHistory) {
      return;
    }
    final request = _syncRangeRequest = Object(),
        revision = _snapshotGeneration;
    bool current() =>
        !_disposed &&
        _canReadHistory &&
        scope == _currentProcessScope &&
        identical(_syncRangeRequest, request) &&
        revision == _snapshotGeneration;
    try {
      for (final range in _syncRanges.values.toList()) {
        final start = messages.indexWhere((row) => row.id == range.$1),
            end = messages.indexWhere((row) => row.id == range.$2);
        final known = start < 0 || end < start
            ? <ChatMessage>[]
            : messages.sublist(start, end + 1);
        final data = jsonDecode(
          await repository.sessionResource(
            scope.$3,
            SessionResource.historySync,
            {
              'mode': 'range',
              'start': range.$1,
              'end': range.$2,
              'limit': 100,
              'known': [
                for (final row in known.take(100))
                  '${row.id}:${conversationRow(row)['version']}',
              ],
            },
          ),
        ) as Map;
        if (!current()) return;
        final returned = (data['rows'] as List).cast<Map>(),
            retained = {for (final row in messages) row.id: row};
        final incoming = <ChatMessage>[];
        for (final item in (data['index'] as List).cast<Map>()) {
          final row = returned
              .where(
                (row) =>
                    row['key'] == item['key'] &&
                    row['version'] == item['version'],
              )
              .firstOrNull;
          final cached = retained[item['key']];
          if (row != null) {
            incoming.add(
              syncChatMessage({
                ...Map<String, dynamic>.from(row),
                'bridgeSync': true,
              }),
            );
          } else if (cached != null &&
              conversationRow(cached)['version'] == item['version']) {
            incoming.add(cached);
          } else {
            throw StateError('History changed; refresh the chat');
          }
        }
        final recent = snapshot!.history.messages.map((row) => row.id).toSet();
        messages = mergeConversationRows(
          messages,
          incoming.where((row) => !recent.contains(row.id)).toList(),
          range: true,
          deleted: (data['deleted'] as List? ?? const [])
              .whereType<String>()
              .where((key) => !recent.contains(key))
              .toSet(),
        );
        if (data['reset'] == true) _syncRanges.remove(range.$1);
        _observeProcesses();
        _notify();
      }
    } catch (_) {
      // Keep the readable interval; a failed reconciliation is never an empty page.
    } finally {
      if (identical(_syncRangeRequest, request)) {
        _syncRangeRequest = null;
        if (scope == _currentProcessScope &&
            revision != _snapshotGeneration &&
            _canReadHistory) {
          unawaited(_reconcileConversationRanges());
        }
      }
    }
  }

  void _observeProcesses() {
    if (!nativeConversationSync) {
      _resetProcesses();
      return;
    }
    if (_processScope != _currentProcessScope) {
      _resetProcesses();
      _processScope = _currentProcessScope;
    }
    final descriptors = messages.where(
      (row) => conversationRow(row)['kind'] == 'processPage',
    );
    final keys = descriptors.map((row) => row.id).toSet();
    _processes.removeWhere((key, group) {
      if (keys.contains(key)) return false;
      group.request = null;
      group.filling = null;
      return true;
    });
    for (final descriptor in descriptors) {
      final group = _processes.putIfAbsent(
        descriptor.id,
        () => _ProcessGroup(descriptor),
      );
      final changed = group.version != conversationRow(descriptor)['version'];
      final wasRunning = group.status == 'inProgress';
      group.descriptor = descriptor;
      if (wasRunning && group.status != 'inProgress' && !transcriptFollowing) {
        group.userOpen = true;
      }
      if (changed) {
        group.request = null;
        group.filling = null;
        group.errorDirection = null;
      }
      final finalAnswer = messages.any((row) {
        final data = conversationRow(row);
        return data['turnId'] == group.turn &&
            row.role == 'assistant' &&
            (data['phase'] == 'final_answer' ||
                data['forkable'] == true && data['phase'] != 'commentary') &&
            (row.text.trim().isNotEmpty ||
                row.attachments.isNotEmpty ||
                row.truncated);
      });
      final complete =
          group.status == 'completed' &&
          finalAnswer &&
          conversationRow(descriptor)['turnCompletionKnown'] != false;
      group.open = group.userOpen || !complete;
      if (group.open && group.errorDirection == null) {
        unawaited(_fillProcess(descriptor.id));
      }
    }
  }

  List<ChatMessage> projectConversation(List<ChatMessage> rows) {
    if (_processScope != _currentProcessScope) return rows;
    return [
      for (final row in rows)
        if (_processes[row.id] case final group?)
          ..._projectProcess(row, group)
        else
          row,
    ];
  }

  List<ChatMessage> _projectProcess(
    ChatMessage descriptor,
    _ProcessGroup group,
  ) {
    final data = conversationRow(descriptor);
    final filling =
        group.open &&
        group.errorDirection == null &&
        (group.request != null || group.filling != null);
    ChatMessage marker(String direction, bool visible) => syncChatMessage({
      ...data,
      'key': 'process-$direction:${descriptor.id}',
      'kind': 'syncProcessPage',
      'processKey': descriptor.id,
      'pageDirection': direction,
      'pageVisible': visible,
      'pageError': group.errorDirection != null,
      'pageLoading': filling,
      'pageOffline': !_canReadHistory,
    });
    return [
      marker('earlier', group.previous != null && !filling),
      for (final row in group.rows)
        syncChatMessage({
          ...conversationRow(row),
          for (final field in [
            'turnId',
            'turnStatus',
            'turnStartedAt',
            'turnCompletedAt',
            'turnCompletionKnown',
            'turnError',
          ])
            if (data.containsKey(field)) field: data[field],
        }),
      marker(
        'later',
        group.next != null ||
            group.errorDirection != null ||
            filling ||
            group.loadedVersion == null && !_canReadHistory,
      ),
    ];
  }

  void setProcessTurnExpanded(String turn, bool expanded) {
    for (final entry in _processes.entries) {
      final group = entry.value;
      if (group.turn != turn) continue;
      group.userOpen = expanded;
      group.open = expanded;
      if (!expanded) {
        group.filling = null;
        // A closed completed process must not accept the old running request.
        if (group.status == 'completed' &&
            (group.runningWindow || group.request != null)) {
          group.request = null;
          group.rows = [];
          group.loadedVersion = null;
          group.previous = null;
          group.next = null;
          group.runningWindow = false;
        }
      } else {
        unawaited(_fillProcess(entry.key));
      }
    }
    _notify();
  }

  Future<void> retryProcess(String key, String direction) async {
    final group = _processes[key];
    if (group == null) return;
    direction = group.errorDirection ?? direction;
    group.errorDirection = null;
    group.open = true;
    group.userOpen = true;
    await _readProcess(key, direction);
    await _fillProcess(key);
  }

  Future<void> _fillProcess(String key) async {
    final group = _processes[key];
    if (group == null ||
        group.filling != null ||
        group.request != null ||
        group.errorDirection != null ||
        !_canReadHistory) {
      return;
    }
    final filling = group.filling = Object();
    _notify();
    try {
      while (group.open &&
          identical(group.filling, filling) &&
          identical(_processes[key], group) &&
          _canReadHistory) {
        final direction = group.loadedVersion != group.version
            ? 'recent'
            : group.previous != null
            ? 'earlier'
            : group.next != null
            ? 'later'
            : null;
        if (direction == null ||
            group.errorDirection != null ||
            group.request != null) {
          break;
        }
        final before = (group.loadedVersion, group.previous, group.next);
        await _readProcess(key, direction);
        if (before == (group.loadedVersion, group.previous, group.next)) break;
      }
    } finally {
      if (identical(group.filling, filling)) {
        group.filling = null;
        _notify();
      }
    }
  }

  Future<void> _readProcess(String key, String direction) async {
    final group = _processes[key], scope = _processScope;
    if (group == null ||
        scope == null ||
        group.request != null ||
        !_canReadHistory) {
      return;
    }
    final version = group.version, request = group.request = Object();
    bool current() =>
        !_disposed &&
        _canReadHistory &&
        scope == _currentProcessScope &&
        identical(_processes[key], group) &&
        identical(group.request, request) &&
        group.version == version;
    final running =
        group.status == 'inProgress' ||
        group.runningWindow &&
            const {
              'failed',
              'interrupted',
              'cancelled',
              'canceled',
            }.contains(group.status);
    final query = <String, Object?>{
      'mode': 'process',
      'key': key,
      'groupVersion': version,
      'limit': 20,
      if (direction == 'earlier' && group.previous != null)
        'before': group.previous,
      if (direction == 'later' && group.next != null) 'after': group.next,
      if (direction == 'recent' && running) 'after': 'latest',
    };
    _notify();
    try {
      final value = jsonDecode(
        await repository.sessionResource(
          scope.$3,
          SessionResource.historySync,
          query,
        ),
      ) as Map;
      if (!current()) return;
      final index = (value['index'] as List).cast<Map>();
      final data = (value['rows'] as List).cast<Map>();
      final incoming = <ChatMessage>[];
      for (final item in index) {
        final row = data
            .where(
              (row) =>
                  row['key'] == item['key'] &&
                  row['version'] == item['version'],
            )
            .firstOrNull;
        if (row == null || row['turnId'] != group.turn) {
          throw StateError('Process changed; refresh the chat');
        }
        incoming.add(
          syncChatMessage({
            ...Map<String, dynamic>.from(row),
            'bridgeSync': true,
          }),
        );
      }
      group.rows = mergeConversationRows(
        group.rows,
        incoming,
        older: direction == 'earlier',
        deleted: (value['deleted'] as List? ?? const [])
            .whereType<String>()
            .toSet(),
      );
      if (direction != 'later') group.previous = value['previous'] as String?;
      if (direction != 'earlier') group.next = value['next'] as String?;
      group.loadedVersion = version;
      group.runningWindow |= query['after'] == 'latest';
      group.errorDirection = null;
    } catch (_) {
      if (current()) group.errorDirection = direction;
    } finally {
      if (identical(group.request, request)) {
        group.request = null;
        _notify();
      }
    }
  }
}
