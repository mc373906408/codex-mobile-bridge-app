part of 'bridge_repository.dart';

mixin _NativeConnections on _NativeBridgeState {
  @override
  Future<RelayTransportStatus?> relayTransportStatus(Computer computer) async =>
      _clients[computer.id]?.relayTransportStatus();

  @override
  Stream<String> connectionStates(Computer computer) {
    native.BridgeClient? client;
    StreamSubscription<String>? subscription;
    var cancelled = false;
    final started = Completer<void>();
    late StreamController<String> controller;
    controller = StreamController<String>(
      onListen: () async {
        try {
          if (computer.relay == null) {
            await controller.close();
            return;
          }
          final opened = await _open(computer);
          if (cancelled) return;
          client = opened;
          subscription = opened.watchConnection().listen(
            (state) {
              if (const {
                'login_required',
                'entitlement_required',
                'access_denied',
              }.contains(state)) {
                _invalidateArchiveAccess(computer.id);
              }
              if (!started.isCompleted) started.complete();
              if (!cancelled) controller.add(state);
            },
            onError: (Object error, StackTrace stack) {
              if (!started.isCompleted) started.complete();
              if (!cancelled) controller.addError(error, stack);
            },
            onDone: () {
              if (!started.isCompleted) started.complete();
              if (!cancelled) unawaited(controller.close());
            },
          );
        } catch (error, stack) {
          if (!cancelled) {
            controller.addError(error, stack);
            await controller.close();
          }
        }
      },
      onCancel: () async {
        cancelled = true;
        // Wait for the native observer to register before cancelling its token.
        if (client != null) await started.future;
        await client?.cancelConnectionWatch();
        await subscription?.cancel();
      },
    );
    return controller.stream;
  }

  @override
  Future<native.BridgeClient> _open(
    Computer computer, {
    bool verificationOnly = false,
  }) async {
    if (_closed ||
        _removing.contains(computer.id) ||
        (!verificationOnly && _blocked.contains(computer.id))) {
      throw StateError('Connection is closed');
    }
    if (_clients[computer.id] case final client?) return client;
    if (_opening[computer.id] case final opening?) return opening;
    final opening = _openOnce(computer, verificationOnly: verificationOnly);
    _opening[computer.id] = opening;
    try {
      return await opening;
    } finally {
      if (identical(_opening[computer.id], opening)) {
        _opening.remove(computer.id);
      }
    }
  }

  Future<native.BridgeClient> _openOnce(
    Computer computer, {
    required bool verificationOnly,
  }) async {
    final generation = _clientGenerations[computer.id] ?? 0;
    final relay = computer.relay;
    if (relay != null &&
        !await cloudAccounts.enabled(relay.origin, relay.accountId)) {
      throw StateError('Sign in to this cloud server again');
    }
    final saved = await _secure.read(key: _credentialKey(computer.id));
    var credentials = saved;
    if (relay != null) {
      if (saved == null) {
        throw StateError('Saved cloud pairing keys are unavailable');
      }
      credentials = await cloudAccounts.currentBindingCredentials(relay, saved);
      if (credentials == null) {
        throw StateError(
          'This connection belongs to a previous cloud device registration',
        );
      }
    }
    final client = await native.BridgeClient.open(
      computer: computer,
      databasePath: _databasePath,
      platform: Platform.isIOS ? 'iOS' : 'Android',
      credentials: credentials,
    );
    if (_closed ||
        _removing.contains(computer.id) ||
        (!verificationOnly && _blocked.contains(computer.id)) ||
        generation != (_clientGenerations[computer.id] ?? 0)) {
      await client.pause();
      throw StateError('Connection is closed');
    }
    _clients[computer.id] = client;
    _saved[computer.id] = saved;
    return client;
  }

  @override
  Future<void> _saveCredentials(String id, {bool verificationOnly = false}) {
    final previous = _credentialWrites[id] ?? Future<void>.value();
    final next = previous.catchError((Object _) {}).then((_) async {
      final client = _clients[id];
      if (client == null ||
          _removing.contains(id) ||
          (!verificationOnly && _blocked.contains(id))) {
        return;
      }
      final generation = _clientGenerations[id] ?? 0;
      // Read inside the queue, never persist a credential snapshot captured before a logout.
      final value = await client.credentials();
      if (!identical(_clients[id], client) ||
          generation != (_clientGenerations[id] ?? 0)) {
        return;
      }
      if (_saved[id] == value) return;
      String? identity(String? raw) {
        if (raw == null) return null;
        final data = jsonDecode(raw);
        return data is Map && data['draft_identity'] is String
            ? data['draft_identity'] as String
            : null;
      }

      if (identity(_saved[id]) != identity(value)) {
        _invalidateArchiveAccess(id);
      }
      if (value == null) {
        _invalidateArchiveAccess(id);
        await _secure.delete(key: _credentialKey(id));
      } else {
        await _secure.write(key: _credentialKey(id), value: value);
      }
      _saved[id] = value;
      _storageWarning = null;
    });
    _credentialWrites[id] = next;
    return next;
  }

  @override
  Future<T> _call<T>(
    String id,
    Future<T> Function(native.BridgeClient) work,
  ) async {
    if (_closed || _removing.contains(id) || _blocked.contains(id)) {
      throw StateError('Connection is closed');
    }
    T result;
    try {
      result = await work(_client(id));
    } catch (_) {
      try {
        await _saveCredentials(id);
      } catch (_) {
        _storageWarning = 'Secure credential storage is unavailable';
      }
      rethrow;
    }
    try {
      await _saveCredentials(id);
    } catch (_) {
      _storageWarning = 'Secure credential storage is unavailable; sign in again after restarting';
      // Do not turn an acknowledged submission into a retryable storage error.
      if (result is! OperationOutcome) rethrow;
    }
    return result;
  }

  @override
  Future<AuthStatus> connect(Computer computer) async {
    await _open(computer);
    final status = await _call(computer.id, (client) => client.authenticate());
    if (status.authenticated && computer.relay != null) {
      await _savePreview(computer, _client(computer.id));
    }
    return status;
  }

  @override
  Future<void> removeComputer(Computer computer) async {
    await unlinkComputer(computer, eraseArchive: true);
  }

  @override
  Future<void> unlinkComputer(
    Computer computer, {
    bool eraseArchive = false,
  }) async {
    if (computer.connectionType == ConnectionType.relay) {
      throw StateError(
        'Cloud devices are managed by desktop connection permissions',
      );
    }
    final id = computer.id;
    _removing.add(id);
    _invalidateArchiveAccess(id);
    try {
      try {
        await _opening[id];
      } catch (_) {
        /* A cancelled opening must not recreate credentials. */
      }
      final client = _clients[id];
      if (client != null) {
        await client.pause();
        try {
          await client.logout();
        } catch (_) {
          /* Local removal still succeeds offline. */
        }
      }
      try {
        await _credentialWrites[id];
      } catch (_) {
        /* Deletion is still attempted. */
      }
      await _secure.delete(key: _credentialKey(id));
      if (computer.relay != null) await _previewStorage.remove(id);
      await _database.unlinkComputer(id: id, eraseArchive: eraseArchive);
      _clients.remove(id);
      _saved.remove(id);
      _credentialWrites.remove(id);
      _blocked.remove(id);
    } finally {
      _removing.remove(id);
    }
  }
}
