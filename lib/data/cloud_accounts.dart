import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../src/rust/api/cloud.dart' as native;
import 'bridge_types.dart';

class CloudAccountRef {
  const CloudAccountRef({
    required this.origin,
    required this.accountId,
    required this.login,
    required this.enabled,
  });
  final String origin;
  final String accountId;
  final String login;
  final bool enabled;

  String get scope => '$origin\u0000$accountId';
  CloudAccountRef withEnabled(bool value) => CloudAccountRef(
    origin: origin,
    accountId: accountId,
    login: login,
    enabled: value,
  );
  Map<String, Object> toJson() => {
    'origin': origin,
    'accountId': accountId,
    'login': login,
    'enabled': enabled,
  };
}

abstract interface class CloudVault {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

class SecureCloudVault implements CloudVault {
  SecureCloudVault(this.storage);
  final FlutterSecureStorage storage;
  @override
  Future<String?> read(String key) => storage.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      storage.write(key: key, value: value);
}

abstract interface class CloudApi {
  String canonicalOrigin(String origin);
  Future<CloudCapabilities> capabilities(String origin);
  Future<CloudLogin> login(
    String origin,
    String login,
    String password,
    String? saved,
  );
  Future<CloudCredentialState> credentialState(
    String raw,
    String origin,
    String accountId,
  );
  Future<String> refresh(String raw, String origin, String accountId);
  Future<CloudDiscoveredDevice> requestPairing(
    String raw,
    CloudAccountRef account,
    CloudGateway gateway,
    String? replace,
  );
  Future<String> signedOut(String raw, String origin, String accountId);
  Future<void> logout(String raw, String origin, String accountId);
  Future<CloudEntitlement> entitlement(
    String raw,
    String origin,
    String accountId,
  );
  Future<List<CloudDiscoveredDevice>> devices(
    String raw,
    String origin,
    String accountId,
  );
  Stream<String> directoryChanges(String raw, String origin, String accountId);
  Future<void> cancelDeviceReads();
  Future<RelayEnrollment> prepareDiscovered(
    CloudDiscoveredDevice device,
    String raw,
    String deviceName,
  );
}

class NativeCloudApi implements CloudApi {
  int _directoryEpoch = 0;
  final Set<native.CloudDiscoveryClient> _directoryClients = {};
  @override
  String canonicalOrigin(String origin) => native.cloudOrigin(origin: origin);
  @override
  Future<CloudCapabilities> capabilities(String origin) =>
      native.cloudCapabilities(origin: origin);
  @override
  Future<CloudLogin> login(
    String origin,
    String login,
    String password,
    String? saved,
  ) => native.cloudLogin(
    origin: origin,
    login: login,
    password: password,
    saved: saved,
  );
  @override
  Future<CloudCredentialState> credentialState(
    String raw,
    String origin,
    String accountId,
  ) => native.cloudCredentialState(
    credentials: raw,
    origin: origin,
    accountId: accountId,
  );
  @override
  Future<String> refresh(String raw, String origin, String accountId) => native
      .cloudRefresh(credentials: raw, origin: origin, accountId: accountId);
  @override
  Future<CloudDiscoveredDevice> requestPairing(
    String raw,
    CloudAccountRef account,
    CloudGateway gateway,
    String? replace,
  ) => native.cloudRequestPairing(
    credentials: raw,
    gateway: gateway,
    accountId: account.accountId,
    replace: replace,
  );
  @override
  Future<String> signedOut(String raw, String origin, String accountId) =>
      native.cloudSignedOutCredentials(
        credentials: raw,
        origin: origin,
        accountId: accountId,
      );
  @override
  Future<void> logout(String raw, String origin, String accountId) => native
      .cloudLogout(credentials: raw, origin: origin, accountId: accountId);
  @override
  Future<CloudEntitlement> entitlement(
    String raw,
    String origin,
    String accountId,
  ) => native.cloudEntitlement(
    credentials: raw,
    origin: origin,
    accountId: accountId,
  );
  @override
  Future<List<CloudDiscoveredDevice>> devices(
    String raw,
    String origin,
    String accountId,
  ) async {
    final epoch = _directoryEpoch;
    final client = await native.CloudDiscoveryClient.open(
      credentials: raw,
      origin: origin,
      accountId: accountId,
    );
    if (epoch != _directoryEpoch) {
      client.dispose();
      throw StateError('Operation cancelled');
    }
    _directoryClients.add(client);
    try {
      return await client.devices();
    } finally {
      _directoryClients.remove(client);
      client.dispose();
    }
  }

  @override
  Stream<String> directoryChanges(String raw, String origin, String accountId) {
    native.CloudDiscoveryClient? client;
    StreamSubscription<String>? subscription;
    var cancelled = false;
    final epoch = _directoryEpoch;
    late StreamController<String> controller;
    controller = StreamController<String>(
      onListen: () async {
        try {
          final opened = await native.CloudDiscoveryClient.open(
            credentials: raw,
            origin: origin,
            accountId: accountId,
          );
          if (cancelled || epoch != _directoryEpoch) {
            await opened.cancel();
            opened.dispose();
            if (!cancelled) await controller.close();
            return;
          }
          client = opened;
          _directoryClients.add(opened);
          subscription = opened.watchChanges().listen(
            controller.add,
            onError: controller.addError,
            onDone: controller.close,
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
        final active = client;
        await active?.cancel();
        await subscription?.cancel();
        if (active != null) {
          _directoryClients.remove(active);
          active.dispose();
        }
      },
    );
    return controller.stream;
  }

  @override
  Future<void> cancelDeviceReads() async {
    _directoryEpoch++;
    await Future.wait(
      _directoryClients.toList().map((client) => client.cancel()),
    );
  }

  @override
  Future<RelayEnrollment> prepareDiscovered(
    CloudDiscoveredDevice device,
    String raw,
    String deviceName,
  ) => native.prepareRelayDiscovery(
    device: device,
    credentials: raw,
    deviceName: deviceName,
  );
}

abstract interface class CloudRepository {
  CloudAccountManager get cloudAccounts;
  Future<RelayPairingState> relayPairingState(
    Computer computer, {
    String? scan,
  });
  Future<Computer?> ensureDiscovered(
    CloudAccountRef account,
    CloudDiscoveredDevice device, {
    required bool Function() current,
  });
  Future<void> suspendRelay(Computer computer);
  Future<void> resumeRelay(Computer computer, bool allowed);
  Future<void> cancelDiscovery();
  Future<String> savedRelaySafetyCode(Computer computer);
}

/// Account writes and token rotation are serialized; directory GETs use scoped leases.
class CloudAccountManager {
  CloudAccountManager({
    required this.vault,
    required this.api,
    this.onDisabled,
    this.onCredentialsChanged,
  });
  final CloudVault vault;
  final CloudApi api;
  final Future<void> Function(CloudAccountRef)? onDisabled;
  final Future<void> Function(CloudAccountRef, String)? onCredentialsChanged;
  static const _indexKey = 'bridge.cloud.accounts.v1';
  Future<void> _tail = Future<void>.value();
  final Map<String, int> _epochs = {};
  int _directoryEpoch = 0;

  Future<T> _run<T>(Future<T> Function() work) async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    await previous;
    try {
      return await work();
    } finally {
      done.complete();
    }
  }

  String canonicalOrigin(String origin) => api.canonicalOrigin(origin);
  Future<CloudCapabilities> capabilities(String origin) =>
      api.capabilities(canonicalOrigin(origin));

  String credentialKey(CloudAccountRef account) =>
      'bridge.cloud.credentials.v1.${base64Url.encode(utf8.encode(account.scope)).replaceAll('=', '')}';

  Future<List<CloudAccountRef>> _refs() async {
    final raw = await vault.read(_indexKey);
    if (raw == null) return [];
    if (raw.length > 65536) {
      throw StateError('Cloud account storage is invalid');
    }
    final value = jsonDecode(raw);
    if (value is! List || value.length > 32) {
      throw StateError('Cloud account storage is invalid');
    }
    final result = <CloudAccountRef>[];
    final scopes = <String>{};
    for (final item in value) {
      if (item is! Map ||
          item.length != 4 ||
          item['origin'] is! String ||
          item['accountId'] is! String ||
          item['login'] is! String ||
          item['enabled'] is! bool) {
        throw StateError('Cloud account storage is invalid');
      }
      final account = CloudAccountRef(
        origin: canonicalOrigin(item['origin'] as String),
        accountId: item['accountId'] as String,
        login: item['login'] as String,
        enabled: item['enabled'] as bool,
      );
      if (!RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
          ).hasMatch(account.accountId) ||
          account.login.isEmpty ||
          account.login.length > 320 ||
          !scopes.add(account.scope)) {
        throw StateError('Cloud account storage is invalid');
      }
      result.add(account);
    }
    return result;
  }

  Future<void> _saveRefs(List<CloudAccountRef> accounts) => vault.write(
    _indexKey,
    jsonEncode(accounts.map((value) => value.toJson()).toList()),
  );

  Future<List<CloudAccountRef>> accounts() => _run(_refs);

  Future<bool> enabled(String origin, String accountId) => _run(
    () async => (await _refs()).any(
      (value) =>
          value.origin == origin &&
          value.accountId == accountId &&
          value.enabled,
    ),
  );

  Future<CloudAccountRef> _current(CloudAccountRef requested) async {
    canonicalOrigin(requested.origin);
    final account = (await _refs())
        .where((value) => value.scope == requested.scope)
        .firstOrNull;
    if (account == null ||
        !account.enabled ||
        account.login != requested.login) {
      throw StateError('Sign in to this cloud server again');
    }
    return account;
  }

  Future<void> _disable(
    CloudAccountRef account,
    List<CloudAccountRef> accounts,
  ) async {
    _epochs[account.scope] = (_epochs[account.scope] ?? 0) + 1;
    await _saveRefs(
      accounts
          .map(
            (value) =>
                value.scope == account.scope ? value.withEnabled(false) : value,
          )
          .toList(),
    );
    await onDisabled?.call(account);
  }

  Future<CloudAccountRef> signIn(
    String origin,
    String login,
    String password,
  ) => _run(() async {
    origin = canonicalOrigin(origin);
    final refs = await _refs();
    final prior = refs
        .where(
          (value) =>
              value.origin == origin &&
              value.login.toLowerCase() == login.toLowerCase(),
        )
        .firstOrNull;
    final saved = prior == null ? null : await vault.read(credentialKey(prior));
    // Enrollment rotates an installation token. Close all old clients first;
    // a lost login response must not leave them appearing authenticated.
    if (prior != null) await _disable(prior, refs);
    final result = await api.login(origin, login, password, saved);
    final account = CloudAccountRef(
      origin: origin,
      accountId: result.accountId,
      login: result.login,
      enabled: false,
    );
    final state = await api.credentialState(
      result.credentials,
      origin,
      result.accountId,
    );
    if (state.login != result.login || state.consumedCredentials != null) {
      throw StateError('Cloud login response is invalid');
    }
    await vault.write(credentialKey(account), result.credentials);
    final current = (await _refs())
        .where((value) => value.scope != account.scope)
        .toList();
    if (current.length >= 32) throw StateError('Too many cloud accounts');
    await _saveRefs([...current, account]);
    await onCredentialsChanged?.call(account, result.credentials);
    final enabled = account.withEnabled(true);
    await _saveRefs([...current, enabled]);
    return enabled;
  });

  Future<String> _credentials(CloudAccountRef account) async {
    final raw = await vault.read(credentialKey(account));
    if (raw == null) throw StateError('Sign in to this cloud server again');
    final state = await api.credentialState(
      raw,
      account.origin,
      account.accountId,
    );
    if (state.login != account.login) {
      throw StateError('Cloud credential identity changed');
    }
    final consumed = state.consumedCredentials;
    if (consumed == null) return raw;
    // Persist the attempt before sending. Lost responses retry the same rotation ID.
    await vault.write(credentialKey(account), consumed);
    final refreshed = await api.refresh(
      consumed,
      account.origin,
      account.accountId,
    );
    await vault.write(credentialKey(account), refreshed);
    return refreshed;
  }

  Future<CloudEntitlement> entitlement(CloudAccountRef account) =>
      _run(() async {
        final current = await _current(account);
        return api.entitlement(
          await _credentials(current),
          current.origin,
          current.accountId,
        );
      });

  Future<List<CloudDiscoveredDevice>> devices(CloudAccountRef account) async {
    final epoch = _directoryEpoch;
    final lease = await _run(() async {
      final current = await _current(account);
      return (
        account: current,
        credentials: await _credentials(current),
        epoch: _epochs[current.scope] ?? 0,
      );
    });
    if (epoch != _directoryEpoch) throw StateError('Operation cancelled');
    // A slow directory read must not hold up local logout or account replacement.
    final result = await api.devices(
      lease.credentials,
      lease.account.origin,
      lease.account.accountId,
    );
    await _run(() async {
      await _current(lease.account);
      if ((_epochs[lease.account.scope] ?? 0) != lease.epoch) {
        throw StateError('Cloud credential identity changed');
      }
    });
    if (result.any((item) => item.gateway.origin != lease.account.origin)) {
      throw StateError('Cloud computer list belongs to another server');
    }
    return result;
  }

  Stream<String> directoryChanges(CloudAccountRef account) async* {
    final epoch = _directoryEpoch;
    final lease = await _run(() async {
      final current = await _current(account);
      return (
        account: current,
        credentials: await _credentials(current),
        epoch: _epochs[current.scope] ?? 0,
      );
    });
    if (epoch != _directoryEpoch) return;
    // Credential queue is released before entering this long-lived stream.
    await for (final event in api.directoryChanges(
      lease.credentials,
      lease.account.origin,
      lease.account.accountId,
    )) {
      if (epoch != _directoryEpoch ||
          (_epochs[lease.account.scope] ?? 0) != lease.epoch) {
        return;
      }
      yield event;
    }
  }

  Future<void> cancelDeviceReads() {
    _directoryEpoch++;
    return api.cancelDeviceReads();
  }

  Future<RelayEnrollment> prepareDiscovered(
    CloudAccountRef account,
    CloudDiscoveredDevice device,
    String deviceName,
  ) => _run(() async {
    if (device.gateway.origin != account.origin) {
      throw StateError('The computer belongs to a different cloud server');
    }
    final current = await _current(account);
    final credentials = await _credentials(current);
    final result = await api.prepareDiscovered(device, credentials, deviceName);
    final connection = result.computer.relay;
    if (connection == null ||
        connection.origin != current.origin ||
        connection.accountId != current.accountId ||
        connection.gatewayId != device.gateway.id ||
        connection.bindingId != device.bindingId ||
        connection.desktopPublicKey != device.gateway.controlPublicKey ||
        result.accountCredentials != credentials) {
      throw StateError('Cloud discovery response is invalid');
    }
    return result;
  });

  Future<String> restoreDiscovered(
    CloudAccountRef account,
    RelayConnection connection,
    String saved,
  ) => _run(() async {
    if (connection.origin != account.origin ||
        connection.accountId != account.accountId) {
      throw StateError('Cloud device identity changed. Existing keys are kept');
    }
    final current = await _current(account);
    final updated = await native.cloudBindingCredentials(
      binding: saved,
      account: await _credentials(current),
    );
    if (updated == null) {
      throw StateError(
        'This connection belongs to a previous cloud device registration',
      );
    }
    await native.cloudRelaySafetyCode(
      connection: connection,
      credentials: updated,
    );
    return updated;
  });

  Future<String?> currentBindingCredentials(
    RelayConnection connection,
    String saved,
  ) => _run(() async {
    final account = (await _refs())
        .where(
          (account) =>
              account.enabled &&
              account.origin == connection.origin &&
              account.accountId == connection.accountId,
        )
        .firstOrNull;
    if (account == null) return null;
    final credentials = await vault.read(credentialKey(account));
    if (credentials == null) return null;
    return native.cloudBindingCredentials(binding: saved, account: credentials);
  });

  Future<CloudDiscoveredDevice> requestPairing(
    CloudAccountRef account,
    CloudGateway gateway, {
    String? replace,
  }) => _run(() async {
    final current = await _current(account);
    if (gateway.origin != current.origin) {
      throw StateError('The computer belongs to a different cloud server');
    }
    return api.requestPairing(
      await _credentials(current),
      current,
      gateway,
      replace,
    );
  });

  Future<void> signOut(CloudAccountRef account) => _run(() async {
    final refs = await _refs();
    final current = refs
        .where((value) => value.scope == account.scope)
        .firstOrNull;
    if (current == null) return;
    final raw = await vault.read(credentialKey(current));
    await _disable(current, refs);
    if (raw == null) return;
    final scrubbed = await api.signedOut(
      raw,
      current.origin,
      current.accountId,
    );
    await vault.write(credentialKey(current), scrubbed);
    await api.logout(raw, current.origin, current.accountId);
  });
}
