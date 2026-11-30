part of 'bridge_view_model.dart';

extension BridgeInbox on BridgeViewModel {
  void markInboxRead(Iterable<String> ids) {
    readInbox.addAll(ids);
    _savePreferences();
    _notify();
  }

  Future<void> openNotification({
    required String computerId,
    required String scope,
    required String eventId,
  }) async {
    if (_disposed || busy || !foreground) return;
    final target = computers
        .where((value) => value.id == computerId)
        .firstOrNull;
    if (target == null) {
      notice = 'This notification has expired; check the inbox.';
      reportError(StateError(notice!));
      return;
    }
    final generation = _connectionGeneration + 1;
    await selectComputer(target);
    if (_disposed ||
        generation != _connectionGeneration ||
        computer?.id != target.id ||
        !foreground) {
      return;
    }
    _pendingNotification = (
      computerId: computerId,
      scope: scope,
      eventId: eventId,
    );
    await _resolveNotification();
  }

  Future<void> _resolveNotification() async {
    final route = _pendingNotification;
    final target = computer;
    if (route == null ||
        target?.id != route.computerId ||
        !authenticated ||
        busy ||
        !foreground) {
      return;
    }
    _pendingNotification = null;
    final generation = _connectionGeneration, selection = _selectionGeneration;
    try {
      final batch = await repository.notificationEvents(target!);
      if (_disposed ||
          generation != _connectionGeneration ||
          selection != _selectionGeneration ||
          !foreground) {
        return;
      }
      final event = batch.enabled && batch.scope == route.scope
          ? batch.events.where((event) => event.id == route.eventId).firstOrNull
          : null;
      if (event?.session == null) {
        notice = 'This notification has expired; check the inbox.';
        reportError(StateError(notice!));
        return;
      }
      await openInboxEntry(
        InboxEntry(id: event!.id, title: '', body: '', session: event.session),
      );
      if (generation == _connectionGeneration &&
          selected?.id == event.session?.id &&
          selected?.provider == event.session?.provider &&
          selected?.computerId == target.id) {
        readInbox.add(notificationReadKey(target.id, route.scope, event.id));
        _savePreferences();
        _notify();
      }
    } catch (value) {
      if (generation == _connectionGeneration &&
          selection == _selectionGeneration) {
        reportError(value);
      }
    }
  }

  Future<void> openInboxEntry(InboxEntry entry) async {
    var session = entry.session;
    final target = computer,
        generation = _connectionGeneration,
        selection = _selectionGeneration;
    if (session == null || target == null || busy || !foreground) return;
    try {
      if (session.provider != Provider.codex) {
        SessionRef? resolved;
        int? offset = 0;
        for (var pageIndex = 0; offset != null && pageIndex < 20; pageIndex++) {
          final page = await repository.sessionsForEntry(
            target,
            session.provider,
            session.entry,
            '',
            offset,
            'all',
            false,
          );
          resolved = page.sessions
              .where((row) => row.session.id == session!.id)
              .firstOrNull
              ?.session;
          if (resolved != null) break;
          offset = page.nextOffset;
        }
        if (resolved == null) {
          throw StateError(
            'Conversation unavailable; find it on the original computer',
          );
        }
        session = resolved;
      }
      if (_disposed ||
          generation != _connectionGeneration ||
          selection != _selectionGeneration ||
          !foreground) {
        return;
      }
      await selectProvider(session.provider);
      await openSession(session);
    } catch (value) {
      if (generation == _connectionGeneration) reportError(value);
    }
  }
}
