import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/bridge_repository.dart';
import '../data/change_subscription.dart';
import 'notification_bridge.dart';

class NotificationInboxItem {
  const NotificationInboxItem({
    required this.id,
    required this.computerId,
    required this.computerName,
    required this.title,
    required this.body,
    required this.createdAt,
    required this.scope,
    required this.eventId,
    this.session,
  });

  final String id;
  final String computerId;
  final String computerName;
  final String title;
  final String body;
  final DateTime createdAt;
  final String scope;
  final String eventId;
  final SessionRef? session;
}

class NotificationController extends ChangeNotifier {
  NotificationController(
    this.repository,
    this.bridge, {
    this.pollInterval = const Duration(seconds: 12),
  });

  final BridgeRepository repository;
  final NotificationBridge bridge;
  final Duration? pollInterval;
  Future<void> Function(Computer, NotificationBatch)? deliverRelayBatch;
  NotificationState state = const NotificationState(supported: false);
  bool ready = false;
  bool busy = false;
  int online = 0;
  bool checked = false;
  String? message;
  NotificationTap? pendingTap;
  List<NotificationInboxItem> inbox = [];
  List<Computer> _computers = [];
  String _locale = 'zh';
  Map<String, String> _computerNames = const {};
  Set<String> _mutedComputerIds = const {};
  bool _notificationsEnabled = true;
  bool _foreground = true;
  final Map<String, _Cursor> _ledger = {};
  Future<void> _writes = Future.value();
  Future<void> _configuration = Future.value();
  Timer? _timer;
  final Map<Computer, ChangeSubscription> _subscriptions = {};
  final Set<String> _pendingReads = {}, _onlineComputers = {};
  String? _inboxSignature, _persistedLedger;
  final Map<String, Timer> _readRetries = {};
  final Map<String, int> _readFailures = {};
  int _generation = 0;
  int _stateRevision = 0;
  bool _polling = false;
  bool _disposed = false;

  bool get _canPoll =>
      ready &&
      !_disposed &&
      (_foreground ||
          (bridge.backgroundListening && state.allowed && state.running));
  int get total => _computers.length;
  String get statusText {
    if (!bridge.backgroundListening) {
      return state.allowed
          ? 'Direct alerts while Bridge is open'
          : 'System notification permission is required';
    }
    if (!state.allowed) return 'Allow notifications in Android settings';
    if (!state.running) return 'Open the app to restart background listening';
    if (_computers.isEmpty) return 'Add a gateway to receive notifications';
    if (!checked) return 'Connecting to gateways...';
    if (online == 0) {
      return 'No gateway is reachable or notifications are disabled';
    }
    return 'Listening to saved gateways';
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> initialize() async {
    if (ready || _disposed) return;
    state = NotificationState(supported: bridge.supported);
    if (!bridge.supported) {
      ready = true;
      _notify();
      _schedule(immediate: true);
      return;
    }
    bridge.bind(
      onChanged: () => unawaited(refreshState()),
      onTap: () => unawaited(_takeTap()),
    );
    try {
      final saved = await bridge.readLedger();
      if (saved != null) {
        try {
          final value = jsonDecode(saved);
          if (value is Map) {
            for (final entry in value.entries.take(100)) {
              final cursor = _Cursor.parse(entry.value);
              if (entry.key is String && cursor != null) {
                _ledger[entry.key as String] = cursor;
              }
            }
          }
        } on FormatException {
          // Corrupt local cursors establish a fresh baseline, never replay history.
        }
      }
      await refreshState();
      ready = true;
      _configuration = _configure();
      await _configuration;
      await resume();
      await _takeTap();
      _schedule(immediate: true);
    } catch (_) {
      ready = true;
      message = 'Notification setup failed. Reopen the app and try again.';
    }
    _notify();
  }

  Future<void> updateConfiguration(
    List<Computer> computers,
    String locale, {
    Map<String, String> computerNames = const {},
    Set<String> mutedComputerIds = const {},
    bool notificationsEnabled = true,
  }) {
    final nextMuted = {
      ...mutedComputerIds,
      if (!notificationsEnabled) ...computers.map((c) => c.id),
    };
    if (listEquals(_computers, computers) &&
        _locale == locale &&
        mapEquals(_computerNames, computerNames) &&
        setEquals(_mutedComputerIds, nextMuted) &&
        _notificationsEnabled == notificationsEnabled) {
      return _configuration;
    }
    for (final computer in computers) {
      final previouslyMuted =
          !_notificationsEnabled || _mutedComputerIds.contains(computer.id);
      if (previouslyMuted &&
          notificationsEnabled &&
          !nextMuted.contains(computer.id)) {
        _ledger.remove(computer.id);
      }
    }
    _computers = List.of(computers);
    _locale = locale;
    _computerNames = Map.of(computerNames);
    _mutedComputerIds = nextMuted;
    _notificationsEnabled = notificationsEnabled;
    final ids = _computers.map((computer) => computer.id).toSet();
    inbox = inbox.where((item) => ids.contains(item.computerId)).toList();
    ++_generation;
    checked = false;
    if (ready) {
      _configuration = _configuration
          .catchError((Object _) {})
          .then((_) => _configure())
          .catchError((Object _) {
            message =
                'Notification setup failed. Reopen the app and try again.';
            _notify();
          });
      _schedule(immediate: true);
    }
    return _configuration;
  }

  Future<void> _configure() async {
    final ids = _computers.map((computer) => computer.id).toSet();
    _ledger.removeWhere((id, _) => !ids.contains(id));
    if (bridge.supported) {
      await bridge.configure(
        _computers
            .where(
              (computer) => computer.connectionType == ConnectionType.direct,
            )
            .map((computer) => computer.id)
            .toList(),
        _locale,
        mutedComputers: _mutedComputerIds.toList(),
      );
      if (!bridge.backgroundListening &&
          _foreground &&
          _notificationsEnabled &&
          _computers.any(
            (c) => c.relay == null && !_mutedComputerIds.contains(c.id),
          )) {
        await bridge.ensureListening();
        await refreshState();
      }
      await _persist();
    }
  }

  Future<void> _persist() {
    final value = jsonEncode({
      for (final entry in _ledger.entries) entry.key: entry.value.toJson(),
    });
    return _writes = _writes.catchError((Object _) {}).then((_) async {
      if (_persistedLedger == value) return;
      await bridge.writeLedger(value);
      _persistedLedger = value;
    });
  }

  Future<void> refreshState() async {
    if (_disposed || !bridge.supported) return;
    final revision = ++_stateRevision;
    try {
      final next = await bridge.state();
      if (_disposed || revision != _stateRevision) return;
      final changed =
          next.allowed != state.allowed || next.running != state.running;
      state = next;
      if ((next.allowed &&
              message == 'Allow notifications in Android settings') ||
          (next.running &&
              message ==
                  'Could not start notifications. Check Android permissions and try again.')) {
        message = null;
      }
      if (changed) {
        ++_generation;
        checked = false;
      }
      if (_disposed || revision != _stateRevision) return;
      _schedule(immediate: true);
      await _takeTap();
      _notify();
    } catch (_) {
      message = 'Notification setup failed. Reopen the app and try again.';
      _notify();
    }
  }

  Future<void> resume() async {
    if (!ready || _disposed) return;
    if (!bridge.supported) {
      _schedule(immediate: true);
      return;
    }
    try {
      await _configuration;
      if (_disposed) return;
      // Native code starts only from a visible Activity and prompts automatically at most once.
      if (bridge.backgroundListening ||
          _notificationsEnabled &&
              _computers.any(
                (c) => c.relay == null && !_mutedComputerIds.contains(c.id),
              )) {
        await bridge.ensureListening();
      }
      await refreshState();
    } catch (_) {
      message = 'Could not start notifications. Check Android permissions and try again.';
      _notify();
    }
  }

  void _syncSubscriptions() {
    final wanted = _canPoll && _foreground
        ? {
            for (final computer in _computers.where((c) => c.relay != null))
              computer.id: computer,
          }
        : <String, Computer>{};
    for (final id in _subscriptions.keys.toList()) {
      if (!wanted.values.contains(id)) {
        unawaited(_subscriptions.remove(id)!.cancel());
      }
    }
    for (final computer in wanted.values) {
      _subscriptions.putIfAbsent(
        computer,
        () => ChangeSubscription(
          () => repository.watchUpdates(computer, {'kind': 'notifications'}),
          () {
            if (!_canPoll || !_foreground || !_computers.contains(computer)) {
              return;
            }
            _pendingReads.add(computer.id);
            _schedule();
          },
        ),
      );
    }
  }

  void _schedule({bool immediate = false}) {
    _timer?.cancel();
    _syncSubscriptions();
    for (final id in _readRetries.keys.toList()) {
      if (!_foreground || !_canPoll || !_computers.any((c) => c.id == id)) {
        _readRetries.remove(id)!.cancel();
        _readFailures.remove(id);
      }
    }
    if (!_canPoll) return;
    if (immediate) _pendingReads.addAll(_computers.map((c) => c.id));
    if (_polling) return;
    if (_pendingReads.isNotEmpty) {
      _timer = Timer(const Duration(milliseconds: 100), () {
        final ids = Set<String>.of(_pendingReads);
        _pendingReads.clear();
        unawaited(pollNow(computerIds: ids));
      });
      return;
    }
    // Direct listeners follow upstream; cloud subscriptions never fall back to polling.
    final direct = _computers
        .where((c) => c.relay == null)
        .map((c) => c.id)
        .toSet();
    if (direct.isNotEmpty && pollInterval != null) {
      _timer = Timer(
        pollInterval!,
        () => unawaited(pollNow(computerIds: direct)),
      );
    }
  }

  Future<void> pollNow({Set<String>? computerIds}) async {
    if (!_canPoll) return;
    if (_polling) {
      _pendingReads.addAll(computerIds ?? _computers.map((c) => c.id));
      return;
    }
    _timer?.cancel();
    _polling = true;
    final generation = _generation;
    final computers = _computers
        .where((c) => computerIds == null || computerIds.contains(c.id))
        .toList();
    try {
      await _configuration;
      _onlineComputers.retainAll(_computers.map((c) => c.id));
      // Each available worker immediately takes the next gateway.
      final remaining = computers.iterator;
      Future<void> pollWorker() async {
        while (_current(generation) && remaining.moveNext()) {
          final computer = remaining.current;
          final success = await _pollComputer(computer, generation);
          if (!_current(generation)) return;
          if (success != null) {
            _readRetries.remove(computer.id)?.cancel();
            _readFailures.remove(computer.id);
          }
          if (success == true) {
            _onlineComputers.add(computer.id);
          } else {
            _onlineComputers.remove(computer.id);
            if (success == null && computer.relay != null && _foreground) {
              final failures = (_readFailures[computer.id] ?? 0) + 1;
              _readFailures[computer.id] = failures;
              _readRetries.remove(computer.id)?.cancel();
              if (failures <= 6) {
                _readRetries[computer.id] = Timer(
                  Duration(seconds: (1 << failures).clamp(2, 30)),
                  () {
                    _readRetries.remove(computer.id);
                    if (_canPoll &&
                        _foreground &&
                        _computers.contains(computer)) {
                      _pendingReads.add(computer.id);
                      _schedule();
                    }
                  },
                );
              }
            }
          }
        }
      }

      await Future.wait([
        for (var i = 0; i < computers.length && i < 4; i++) pollWorker(),
      ]);
      if (!_current(generation)) return;
      if (bridge.supported) await _persist();
      if (!_current(generation)) return;
      final changed = !checked || online != _onlineComputers.length;
      online = _onlineComputers.length;
      checked = true;
      if (changed && bridge.supported) {
        await bridge.updateStatus(online, _computers.length);
      }
      if (changed) _notify();
    } catch (_) {
      if (_current(generation)) {
        message =
            'Notification state could not be saved. Check device storage.';
        _notify();
      }
    } finally {
      _polling = false;
      _schedule(immediate: generation != _generation);
    }
  }

  bool _current(int generation) => _canPoll && generation == _generation;

  Future<bool?> _pollComputer(Computer computer, int generation) async {
    try {
      final feed = await repository.notificationFeed(computer);
      final batch = feed.batch;
      if (!_current(generation)) return false;
      if (!batch.enabled || batch.scope.isEmpty) {
        _ledger.remove(computer.id);
        inbox = inbox.where((item) => item.computerId != computer.id).toList();
        if (bridge.supported &&
            computer.connectionType == ConnectionType.direct) {
          await bridge.clearComputer(computer.id);
        }
        _notify();
        return false;
      }
      _mergeInbox(computer, feed.inbox, batch);
      if (computer.connectionType == ConnectionType.relay) {
        if (_foreground && _current(generation)) {
          await deliverRelayBatch?.call(computer, batch);
        }
        return true;
      }
      // Reading the foreground inbox does not require system notification permission.
      if (!bridge.supported ||
          !state.allowed ||
          (bridge.backgroundListening && !state.running)) {
        return true;
      }
      final previous = _ledger[computer.id];
      if (previous == null || previous.scope != batch.scope) {
        await bridge.clearComputer(computer.id);
        if (!_current(generation)) return false;
        _ledger[computer.id] = _Cursor(
          batch.scope,
          batch.events.map((event) => event.id).take(200).toSet(),
        );
        return true;
      }
      final unseen =
          batch.events
              .where((event) => !previous.seen.contains(event.id))
              .toList()
            ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      final shouldNotify =
          _notificationsEnabled && !_mutedComputerIds.contains(computer.id);
      // Catch up with at most ten recent alerts, rather than flooding the shade after an outage.
      for (final event in unseen.take(10).toList().reversed) {
        if (!_current(generation)) return false;
        if (shouldNotify) {
          final delivered = await bridge.showEvent(
            computerId: computer.id,
            computerName: _computerNames[computer.id] ?? computer.name,
            scope: batch.scope,
            eventId: event.id,
            kind: event.kind,
          );
          if (!delivered || !_current(generation)) return false;
        }
      }
      _ledger[computer.id] = _Cursor(
        batch.scope,
        {
          ...batch.events.map((event) => event.id),
          ...previous.seen,
        }.take(200).toSet(),
      );
      return true;
    } catch (_) {
      // Never turn a failed background read into a write, login prompt, or a synthetic alert.
      return null;
    }
  }

  void _mergeInbox(
    Computer computer,
    List<InboxEntry> entries,
    NotificationBatch batch,
  ) {
    final events = {for (final event in batch.events) event.id: event};
    final seen = <String>{};
    final next = inbox.where((item) => item.computerId != computer.id).toList();
    for (final entry in entries) {
      final event = events[entry.id];
      if (event == null || !seen.add(entry.id)) continue;
      next.add(
        NotificationInboxItem(
          id: notificationReadKey(computer.id, batch.scope, entry.id),
          computerId: computer.id,
          computerName: _computerNames[computer.id] ?? computer.name,
          title: entry.title,
          body: entry.body,
          createdAt: DateTime.fromMillisecondsSinceEpoch(
            (event.createdAt * 1000).round(),
          ),
          scope: batch.scope,
          eventId: event.id,
          session: event.session,
        ),
      );
    }
    inbox = next
      ..sort((a, b) {
        final newest = b.createdAt.compareTo(a.createdAt);
        return newest != 0 ? newest : b.id.compareTo(a.id);
      });
    if (inbox.length > 500) inbox = inbox.take(500).toList();
    final signature = jsonEncode(
      inbox
          .map(
            (item) => [
              item.id,
              item.computerName,
              item.title,
              item.body,
              item.createdAt.millisecondsSinceEpoch,
              item.session?.id,
              item.session?.environment,
            ],
          )
          .toList(),
    );
    if (_inboxSignature != signature) {
      _inboxSignature = signature;
      _notify();
    }
  }

  Future<void> setForeground(bool value) async {
    if (_foreground == value) return;
    _foreground = value;
    ++_generation;
    _schedule(immediate: value);
  }

  Future<void> sendTest() async {
    if (busy || !bridge.supported) return;
    busy = true;
    _notify();
    try {
      final allowed = await bridge.requestPermission();
      message = allowed && await bridge.testNotification()
          ? 'Test notification sent. Check the notification shade.'
          : 'Allow notifications in Android settings';
      await resume();
    } catch (_) {
      message = 'Could not start notifications. Check Android permissions and try again.';
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<void> openSettings({bool battery = false}) async {
    try {
      await bridge.openSettings(battery: battery);
    } catch (_) {
      message = 'Open Bridge permissions from Android app settings.';
      _notify();
    }
  }

  Future<void> _takeTap() async {
    try {
      final tap = await bridge.takeTap();
      if (tap != null && !_disposed) {
        pendingTap = tap;
        _notify();
      }
    } catch (_) {
      message = 'Notification setup failed. Reopen the app and try again.';
      _notify();
    }
  }

  NotificationTap? consumeTap() {
    final tap = pendingTap;
    pendingTap = null;
    return tap;
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    _timer?.cancel();
    for (final subscription in _subscriptions.values) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    for (final retry in _readRetries.values) {
      retry.cancel();
    }
    bridge.dispose();
    super.dispose();
  }
}

class _Cursor {
  _Cursor(this.scope, this.seen);
  final String scope;
  final Set<String> seen;

  static _Cursor? parse(Object? value) {
    if (value is! Map || value['scope'] is! String || value['seen'] is! List) {
      return null;
    }
    final scope = value['scope'] as String;
    if (scope.isEmpty || scope.length > 256) return null;
    return _Cursor(
      scope,
      (value['seen'] as List)
          .whereType<String>()
          .where((id) => id.isNotEmpty && id.length <= 256)
          .take(200)
          .toSet(),
    );
  }

  Map<String, Object> toJson() => {'scope': scope, 'seen': seen.toList()};
}
