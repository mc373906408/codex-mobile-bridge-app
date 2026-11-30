import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/change_subscription.dart';
import '../data/cloud_accounts.dart';
import '../data/cloud_server.dart';
import '../data/computer_names.dart';
import '../data/bridge_types.dart';
import 'bridge_view_model.dart';

enum CloudServiceStatus {
  checking,
  signedOut,
  active,
  unavailable,
  selfHosted,
  unknown,
}

class CloudComputerState {
  const CloudComputerState({
    required this.device,
    required this.computer,
    this.pairing,
    this.error,
  });
  final CloudDiscoveredDevice device;
  final Computer computer;
  final RelayPairingState? pairing;
  final Object? error;
  bool get verified => pairing?.safetyCode.isNotEmpty == true;
  String? get pairingId =>
      verified ? pairing!.safetyCode.split(' ').last : null;
  bool get needsRepair => _pairingKeyFailure(error);
  bool get allowed =>
      device.status == CloudDeviceStatus.active &&
      device.accessAllowed &&
      pairing?.status == 'active' &&
      verified &&
      error == null;
}

bool _pairingKeyFailure(Object? error) =>
    error.toString().toLowerCase().contains('saved cloud pairing keys');

class CloudViewModel extends ChangeNotifier {
  CloudViewModel({required this.accounts, required this.bridge});

  final CloudAccountManager accounts;
  final BridgeViewModel bridge;
  static const _selectionKey = 'bridge.cloud.selection.v1';
  String origin = officialCloudOrigin;
  CloudAccountRef? _selected;
  String? _selectedScope;
  CloudCapabilities? capabilities;
  CloudEntitlement? entitlement;
  Object? operationError, capabilityError, entitlementError, storageError;
  bool initialized = false, loading = false, busy = false;
  bool _disposed = false, _foreground = true;
  bool _selectionLoaded = false;
  int _generation = 0;
  Future<void>? _initializing, _refresh;
  Future<void>? _discovery;
  Timer? _discoveryTimer;
  ChangeSubscription? _directoryWatch;
  int _discoveryGeneration = 0, _discoveryFailures = 0;
  bool _syncRequested = false;
  List<CloudComputerState> devices = [];
  final Map<String, RelayTransportStatus> transports = {};
  final Map<String, int> _nameReads = {};
  final Set<String> _resolvedNames = {};
  bool p2pConnected(Computer computer) =>
      transports[computer.id]?.path == 'p2p' &&
      transports[computer.id]?.connected == true;
  Object? discoveryError;
  bool discovering = false;
  bool directoryChecked = false;

  CloudAccountRef? get account => _selected?.enabled == true ? _selected : null;
  String get savedLogin => _selected?.login ?? '';
  bool get signedIn => account != null;
  bool get official => origin == officialCloudOrigin;
  bool get canManage =>
      initialized &&
      storageError == null &&
      !busy &&
      bridge.initialized &&
      !bridge.busy &&
      !bridge.loading &&
      bridge.foreground;
  bool get canSignIn => canManage && capabilities != null;
  Object? get error =>
      operationError ??
      storageError ??
      capabilityError ??
      entitlementError ??
      discoveryError;

  CloudServiceStatus get serviceStatus {
    if (loading || !initialized) return CloudServiceStatus.checking;
    return _verifiedServiceStatus;
  }

  CloudServiceStatus get _verifiedServiceStatus {
    if (capabilities == null || storageError != null) {
      return CloudServiceStatus.unknown;
    }
    if (!signedIn) return CloudServiceStatus.signedOut;
    final service = entitlement;
    if (service == null) return CloudServiceStatus.unknown;
    if (!const {'hosted', 'selfhost'}.contains(capabilities?.mode)) {
      return CloudServiceStatus.unknown;
    }
    if (!service.required_ &&
        service.active &&
        capabilities?.mode == 'selfhost' &&
        capabilities?.entitlementRequired == false) {
      return CloudServiceStatus.selfHosted;
    }
    if (service.required_ != capabilities?.entitlementRequired) {
      return CloudServiceStatus.unknown;
    }
    return service.active
        ? CloudServiceStatus.active
        : CloudServiceStatus.unavailable;
  }

  String get serviceStatusText => switch (serviceStatus) {
    CloudServiceStatus.checking => 'Checking service status',
    CloudServiceStatus.signedOut => 'Sign in to check service status',
    CloudServiceStatus.active => 'Service active',
    CloudServiceStatus.unavailable => 'Service unavailable',
    CloudServiceStatus.selfHosted => 'No hosted service-day checks',
    CloudServiceStatus.unknown => 'Service status cannot be confirmed',
  };

  DateTime? get expiresAt => entitlement?.expiresAt == null
      ? null
      : DateTime.tryParse(entitlement!.expiresAt!);

  bool matches(Computer computer) =>
      account != null &&
      computer.relay?.origin == account!.origin &&
      computer.relay?.accountId == account!.accountId;

  CloudComputerState? deviceState(Computer computer) => matches(computer)
      ? devices
            .where(
              (state) =>
                  state.computer.id == computer.id &&
                  state.computer.relay?.gatewayId ==
                      computer.relay?.gatewayId &&
                  state.computer.relay?.desktopPublicKey ==
                      computer.relay?.desktopPublicKey,
            )
            .firstOrNull
      : null;

  bool authorized(Computer computer) => deviceState(computer)?.allowed == true;
  bool canConnect(Computer computer) =>
      _foreground &&
      bridge.foreground &&
      authorized(computer) &&
      (deviceState(computer)?.device.gateway.online == true ||
          p2pConnected(computer));

  Future<bool> hasVerifiedIdentity(Computer computer) async {
    if (!matches(computer)) return false;
    final state = deviceState(computer);
    if (state?.device.status == CloudDeviceStatus.pending ||
        state?.device.status == CloudDeviceStatus.unpaired ||
        state?.needsRepair == true) {
      return false;
    }
    if (state?.verified == true) return true;
    final repository = bridge.repository;
    if (repository is! CloudRepository) return false;
    final code = await (repository as CloudRepository).savedRelaySafetyCode(
      computer,
    );
    return matches(computer) && code.isNotEmpty;
  }

  Future<void> prepareConnection(Computer computer) async {
    void checkScope() {
      if (_disposed || !_foreground || !bridge.foreground) {
        throw StateError('Keep the app in the foreground for this operation');
      }
      if (!matches(computer)) {
        throw StateError('Sign in to this cloud server again');
      }
    }

    checkScope();
    if (discovering || !canConnect(computer)) {
      await syncDevices();
      checkScope();
    }
    if (!canConnect(computer)) {
      throw deviceState(computer)?.error ??
          error ??
          StateError(
            'Cloud connection is not ready. Check the desktop and cloud service.',
          );
    }
  }

  void _invalidateDiscovery({bool clear = true}) {
    ++_discoveryGeneration;
    unawaited(_directoryWatch?.cancel());
    _directoryWatch = null;
    _resolvedNames.clear();
    _discoveryTimer?.cancel();
    _discoveryTimer = null;
    _syncRequested = false;
    _discoveryFailures = 0;
    discovering = false;
    if (clear) {
      directoryChecked = false;
      devices = [];
      discoveryError = null;
    }
    final repository = bridge.repository;
    if (repository is CloudRepository) {
      unawaited((repository as CloudRepository).cancelDiscovery());
    }
  }

  Future<void> syncDevices() {
    if (_disposed ||
        !initialized ||
        !bridge.initialized ||
        busy ||
        !_foreground ||
        !bridge.foreground ||
        account == null) {
      return Future<void>.value();
    }
    _discoveryTimer?.cancel();
    _discoveryTimer = null;
    if (_discovery != null) {
      _syncRequested = true;
      return _discovery!;
    }
    final generation = _discoveryGeneration;
    final selected = account!;
    _directoryWatch ??= ChangeSubscription(
      () => accounts.directoryChanges(selected),
      () {
        if (generation == _discoveryGeneration) unawaited(syncDevices());
      },
      failed: (error) {
        if (!_disposed && generation == _discoveryGeneration) {
          discoveryError = error;
          _notify();
        }
      },
    );
    final task = _syncDevices(generation, selected);
    _discovery = task;
    return task.whenComplete(() {
      if (identical(_discovery, task)) _discovery = null;
      if (_disposed || !_foreground || !bridge.foreground || account == null) {
        return;
      }
      final immediate = _syncRequested || generation != _discoveryGeneration;
      _syncRequested = false;
      if (!immediate && (_discoveryFailures == 0 || _discoveryFailures >= 6)) {
        return;
      }
      final seconds = immediate
          ? 0
          : (3 * (1 << _discoveryFailures.clamp(0, 4))).clamp(3, 30);
      _discoveryTimer = Timer(
        Duration(seconds: seconds),
        () => unawaited(syncDevices()),
      );
    });
  }

  Future<void> _syncDevices(int generation, CloudAccountRef selected) async {
    bool current() =>
        !_disposed &&
        generation == _discoveryGeneration &&
        _foreground &&
        bridge.foreground &&
        account?.scope == selected.scope;
    final repository = bridge.repository;
    if (repository is! CloudRepository) return;
    final cloudRepository = repository as CloudRepository;
    discovering = true;
    _notify();
    try {
      final discovered = await accounts.devices(selected);
      if (!current()) return;
      final previous = {for (final state in devices) state.computer.id: state};
      final identifiers = discovered.map(_directoryId).toSet();
      for (final old in previous.values.where(
        (state) =>
            state.device.status != CloudDeviceStatus.unpaired &&
            !identifiers.contains(state.computer.id),
      )) {
        await cloudRepository.suspendRelay(old.computer);
        await bridge.cloudAccessChanged(old.computer, false);
      }
      if (!current()) return;
      final metadata = <CloudComputerState>[];
      for (final device in discovered) {
        final old = previous[_directoryId(device)];
        if (old != null && device.accessRevision < old.device.accessRevision) {
          metadata.add(old);
          continue;
        }
        final existing = bridge.computers
            .where(
              (computer) =>
                  computer.relay?.origin == selected.origin &&
                  computer.relay?.accountId == selected.accountId &&
                  computer.relay?.bindingId == device.bindingId,
            )
            .firstOrNull;
        final identityChanged =
            existing != null &&
            (existing.relay?.gatewayId != device.gateway.id ||
                existing.relay?.desktopPublicKey !=
                    device.gateway.controlPublicKey);
        metadata.add(
          CloudComputerState(
            device: device,
            computer:
                existing ??
                old?.computer ??
                Computer(
                  id: _directoryId(device),
                  name: device.gateway.name,
                  baseUrl: selected.origin,
                  connectionType: ConnectionType.relay,
                  relay: RelayConnection(
                    origin: selected.origin,
                    accountId: selected.accountId,
                    gatewayId: device.gateway.id,
                    bindingId: device.bindingId,
                    desktopPublicKey: device.gateway.controlPublicKey,
                  ),
                ),
            pairing: old?.pairing,
            error: identityChanged
                ? StateError(
                    'Cloud device identity changed. Existing keys are kept',
                  )
                : old?.device.status == device.status &&
                      old?.device.accessRevision == device.accessRevision
                ? old?.error
                : null,
          ),
        );
      }
      devices = metadata;
      discoveryError = null;
      _notify();
      final updated = await Future.wait(
        metadata.map((state) async {
          if (!current() || state.device.status == CloudDeviceStatus.unpaired) {
            return state;
          }
          try {
            final computer =
                await cloudRepository.ensureDiscovered(
                  selected,
                  state.device,
                  current: current,
                ) ??
                state.computer;
            if (!current()) return state;
            if (!_genericComputerName(state.device.gateway.name)) {
              bridge.rememberDiscoveredComputerName(
                computer,
                state.device.gateway.name,
              );
            }
            final savedCode = state.pairing?.safetyCode.isNotEmpty == true
                ? state.pairing!.safetyCode
                : await cloudRepository.savedRelaySafetyCode(computer);
            if (!current()) return state;
            final transport = await bridge.repository.relayTransportStatus(
              computer,
            );
            if (!current()) return state;
            if (transport != null) transports[computer.id] = transport;
            if ((!state.device.accessAllowed &&
                    state.device.status == CloudDeviceStatus.active) ||
                state.device.status == CloudDeviceStatus.disabled ||
                state.device.status == CloudDeviceStatus.revoked) {
              if (!state.device.accessAllowed ||
                  previous[state.device.bindingId]?.device.status !=
                      state.device.status) {
                await cloudRepository.suspendRelay(computer);
              }
              await bridge.cloudAccessChanged(computer, false);
              return CloudComputerState(
                device: state.device,
                computer: computer,
                pairing: RelayPairingState(
                  status: state.device.status.name,
                  safetyCode: savedCode,
                ),
              );
            }
            if (savedCode.isEmpty) {
              await cloudRepository.resumeRelay(computer, false);
            }
            if (!current()) return state;
            final prior = previous[state.device.bindingId];
            final verifiedUnchanged =
                prior?.pairing?.status == 'active' &&
                prior?.verified == true &&
                prior?.device.accessRevision == state.device.accessRevision &&
                prior?.device.status == state.device.status;
            final pairing = verifiedUnchanged
                ? prior!.pairing!
                : !state.device.gateway.online && !p2pConnected(computer)
                ? RelayPairingState(status: 'pending', safetyCode: savedCode)
                : await cloudRepository.relayPairingState(computer);
            if (!current()) return state;
            final result = CloudComputerState(
              device: state.device,
              computer: computer,
              pairing: pairing,
            );
            await cloudRepository.resumeRelay(computer, result.allowed);
            await bridge.cloudAccessChanged(computer, result.allowed);
            return result;
          } catch (error) {
            if (current() && _authorityFailure(error)) {
              // The account-scoped notification controller also retains disabled devices
              // for withdrawal. Revoke its business/read eligibility on failed discovery.
              try {
                await cloudRepository.suspendRelay(state.computer);
              } catch (_) {
                // Native preview cleanup can fail after the repository fenced authority.
              }
              await bridge.cloudAccessChanged(
                state.computer,
                false,
                transientFailure: true,
              );
            }
            final old = previous[state.device.bindingId];
            if (!_authorityFailure(error) &&
                old?.allowed == true &&
                old?.device.accessRevision == state.device.accessRevision &&
                old?.device.status == state.device.status) {
              return old!;
            }
            return CloudComputerState(
              device: state.device,
              computer: state.computer,
              pairing: state.pairing,
              error: error,
            );
          }
        }),
      );
      if (!current()) return;
      devices = updated;
      directoryChecked = true;
      _discoveryFailures = 0;
      await bridge.reloadComputers();
      if (!current()) return;
      for (final state in updated) {
        if (state.allowed &&
            canConnect(state.computer) &&
            _genericComputerName(state.device.gateway.name)) {
          unawaited(_resolveComputerName(state.computer, generation, selected));
        }
      }
    } catch (error) {
      if (current()) {
        discoveryError = error;
        directoryChecked = _authorityFailure(error);
        for (final state in devices) {
          final transport = await bridge.repository.relayTransportStatus(
            state.computer,
          );
          if (!current()) return;
          if (transport != null) transports[state.computer.id] = transport;
        }
        _discoveryFailures++;
        for (final state in devices.where((_) => _authorityFailure(error))) {
          try {
            await cloudRepository.suspendRelay(state.computer);
          } catch (_) {
            // The local client fence precedes optional native cleanup.
          }
          await bridge.cloudAccessChanged(
            state.computer,
            false,
            transientFailure: true,
          );
        }
      }
    } finally {
      if (current()) {
        discovering = false;
        _notify();
      }
    }
  }

  bool _genericComputerName(String name) =>
      name.trim().toLowerCase() == 'desktop';

  Future<void> _resolveComputerName(
    Computer computer,
    int generation,
    CloudAccountRef selected,
  ) async {
    final key = computerNameKey(computer);
    if (_nameReads[key] == generation || _resolvedNames.contains(key)) return;
    _nameReads[key] = generation;
    try {
      final status = await bridge.repository.connect(computer);
      final state = deviceState(computer);
      if (_disposed ||
          generation != _discoveryGeneration ||
          account?.scope != selected.scope ||
          !_foreground ||
          !bridge.foreground ||
          !canConnect(computer) ||
          state == null ||
          state.device.gateway.id != computer.relay?.gatewayId ||
          state.device.gateway.controlPublicKey !=
              computer.relay?.desktopPublicKey ||
          !_genericComputerName(state.device.gateway.name) ||
          !status.authenticated) {
        return;
      }
      bridge.rememberDiscoveredComputerName(computer, status.computerName);
      if (status.computerName.trim().isNotEmpty) _resolvedNames.add(key);
    } catch (_) {
      // Optional display metadata must not change directory or session authority.
    } finally {
      if (_nameReads[key] == generation) _nameReads.remove(key);
    }
  }

  bool _authorityFailure(Object error) {
    final text = error.toString().toLowerCase();
    return text.contains('identity changed') ||
        _pairingKeyFailure(error) ||
        text.contains('sign in') ||
        text.contains('(401)') ||
        text.contains('(403)') ||
        text.contains('access_denied') ||
        text.contains('login_required') ||
        text.contains('entitlement_required');
  }

  String canonicalInput(String value) {
    try {
      return accounts.canonicalOrigin(cloudOriginInput(value));
    } catch (_) {
      throw StateError(
        'Invalid cloud server origin. Use a canonical HTTP or HTTPS origin without a path',
      );
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  bool _current(int generation) => !_disposed && generation == _generation;

  void _invalidate() {
    transports.clear();
    ++_generation;
    _refresh = null;
    loading = false;
    capabilities = null;
    entitlement = null;
    capabilityError = null;
    entitlementError = null;
  }

  Future<void> initialize() => _initializing ??= _initialize();

  Future<void> _initialize() async {
    try {
      await _restoreSelection();
    } catch (error) {
      if (!_disposed) {
        _selected = null;
        storageError = error;
      }
    } finally {
      if (!_disposed) {
        initialized = true;
        _notify();
      }
    }
    await refresh(qualification: false);
  }

  Future<void> _restoreSelection() async {
    final refs = await accounts.accounts();
    final raw = await accounts.vault.read(_selectionKey);
    if (_disposed) return;
    if (raw == null) {
      _selected =
          refs.where((value) => value.enabled).lastOrNull ?? refs.lastOrNull;
      origin = _selected?.origin ?? officialCloudOrigin;
      _selectedScope = _selected?.scope;
    } else {
      if (raw.length > 4096) {
        throw StateError('Cloud server selection is invalid');
      }
      final value = jsonDecode(raw);
      if (value is! Map ||
          value.length != 2 ||
          value['origin'] is! String ||
          (value['accountId'] != null && value['accountId'] is! String)) {
        throw StateError('Cloud server selection is invalid');
      }
      origin = accounts.canonicalOrigin(value['origin'] as String);
      _selectedScope = value['accountId'] == null
          ? null
          : '$origin\u0000${value['accountId']}';
      _selected = refs.where((ref) => ref.scope == _selectedScope).firstOrNull;
    }
    storageError = null;
    _selectionLoaded = true;
  }

  Future<void> _saveSelection(String origin, CloudAccountRef? account) =>
      accounts.vault.write(
        _selectionKey,
        jsonEncode({'origin': origin, 'accountId': account?.accountId}),
      );

  Future<void> _readAccount() async {
    final refs = await accounts.accounts();
    if (_disposed) return;
    _selected = refs.where((ref) => ref.scope == _selectedScope).firstOrNull;
    storageError = null;
  }

  Future<void> refresh({bool qualification = true}) {
    if (_disposed ||
        !initialized ||
        busy ||
        !_foreground ||
        !bridge.foreground) {
      return Future<void>.value();
    }
    return _refresh ??= _load(++_generation, qualification: qualification);
  }

  Future<void> _load(int generation, {required bool qualification}) async {
    loading = true;
    capabilityError = null;
    entitlementError = null;
    _notify();
    try {
      // Refresh only the explicitly selected identity, never another saved account.
      if (!_selectionLoaded) await _restoreSelection();
      if (!_current(generation)) return;
      final requestedOrigin = origin;
      final refs = await accounts.accounts();
      if (!_current(generation)) return;
      _selected = refs.where((ref) => ref.scope == _selectedScope).firstOrNull;
      storageError = null;
      final requestedAccount = account;
      await Future.wait([
        () async {
          try {
            final value = await accounts.capabilities(requestedOrigin);
            if (_current(generation)) capabilities = value;
          } catch (error) {
            if (_current(generation)) {
              capabilityError = error;
            }
          }
        }(),
        if (requestedAccount != null && qualification)
          () async {
            try {
              final value = await accounts.entitlement(requestedAccount);
              if (_current(generation)) entitlement = value;
            } catch (error) {
              if (_current(generation)) {
                entitlementError = error;
              }
            }
          }(),
      ]);
    } catch (error) {
      if (_current(generation)) {
        _selected = null;
        storageError = error;
      }
    } finally {
      if (_current(generation)) {
        loading = false;
        _refresh = null;
        _notify();
        if (account != null) {
          await syncDevices();
        } else {
          _invalidateDiscovery();
        }
      }
    }
  }

  Future<bool> signIn(String login, String password) async {
    if (!canSignIn) return false;
    if (login.trim().isEmpty || password.isEmpty) {
      operationError = StateError('Enter your cloud account and password');
      _notify();
      return false;
    }
    busy = true;
    operationError = null;
    _invalidateDiscovery();
    _invalidate();
    _notify();
    var success = false;
    try {
      _selected = await bridge.cloudOperation(
        origin,
        () => accounts.signIn(origin, login.trim(), password),
        changesAccount: true,
      );
      if (_disposed) return false;
      _selectedScope = _selected?.scope;
      await _saveSelection(origin, _selected);
      success = true;
    } catch (error) {
      if (!_disposed) operationError = error;
    } finally {
      if (!_disposed) {
        try {
          await _readAccount();
        } catch (error) {
          _selected = null;
          storageError = error;
        }
        busy = false;
        _notify();
        await refresh();
      }
    }
    return success;
  }

  Future<bool> signOut() async {
    final selected = account;
    if (!canManage || selected == null) return false;
    busy = true;
    operationError = null;
    _invalidateDiscovery();
    _invalidate();
    _notify();
    var success = false;
    Object? failure;
    try {
      await bridge.cloudOperation(
        origin,
        () => accounts.signOut(selected),
        changesAccount: true,
      );
      success = true;
    } catch (error) {
      failure = error;
    } finally {
      if (!_disposed) {
        try {
          await _readAccount();
          if (failure != null) {
            operationError = signedIn
                ? failure
                : StateError(
                    'Signed out on this phone. Server logout could not be confirmed',
                  );
          }
        } catch (error) {
          _selected = null;
          storageError = error;
          success = false;
        }
        busy = false;
        _notify();
        await refresh();
      }
    }
    return success;
  }

  static String _directoryId(CloudDiscoveredDevice device) =>
      device.bindingId.isEmpty
      ? 'cloud-gateway-${device.gateway.id}'
      : device.bindingId;

  Future<bool> requestPairing(Computer computer) async {
    final selected = account;
    final target = deviceState(computer);
    final unpaired = target?.device.status == CloudDeviceStatus.unpaired;
    if (!canManage ||
        selected == null ||
        target == null ||
        !target.device.gateway.online ||
        !(unpaired || target.needsRepair)) {
      return false;
    }
    busy = true;
    operationError = null;
    _invalidateDiscovery(clear: false);
    _notify();
    try {
      await accounts.requestPairing(
        selected,
        target.device.gateway,
        replace: unpaired ? null : target.device.bindingId,
      );
      if (_disposed) return false;
      return true;
    } catch (error) {
      if (!_disposed) operationError = error;
      return false;
    } finally {
      if (!_disposed) {
        busy = false;
        _notify();
        await syncDevices();
      }
    }
  }

  Future<bool> scanPairing(Computer computer, String payload) async {
    final target = deviceState(computer);
    final repository = bridge.repository;
    if (!canManage ||
        repository is! CloudRepository ||
        target?.device.status != CloudDeviceStatus.pending ||
        target?.verified != true) {
      return false;
    }
    busy = true;
    operationError = null;
    _notify();
    try {
      await (repository as CloudRepository).relayPairingState(
        computer,
        scan: payload,
      );
      return !_disposed;
    } catch (error) {
      if (!_disposed) operationError = error;
      return false;
    } finally {
      if (!_disposed) {
        busy = false;
        _notify();
        unawaited(syncDevices());
      }
    }
  }

  Future<bool> switchServer(String input) async {
    if (!canManage) return false;
    if (signedIn) {
      operationError = StateError('Sign out before changing cloud servers');
      _notify();
      return false;
    }
    String next;
    try {
      next = canonicalInput(input);
    } catch (error) {
      operationError = error;
      _notify();
      return false;
    }
    if (next == origin) return true;
    busy = true;
    operationError = null;
    _invalidateDiscovery();
    _invalidate();
    _notify();
    var success = false;
    try {
      await bridge.cloudOperation(origin, () => _saveSelection(next, null));
      if (_disposed) return false;
      origin = next;
      _selected = null;
      _selectedScope = null;
      success = true;
    } catch (error) {
      if (!_disposed) operationError = error;
    } finally {
      if (!_disposed) {
        busy = false;
        _notify();
        await refresh();
      }
    }
    return success;
  }

  void setForeground(bool value) {
    if (_disposed || _foreground == value) return;
    _foreground = value;
    _invalidateDiscovery(clear: false);
    _notify();
    if (value) unawaited(syncDevices());
  }

  void dismissError() {
    operationError = null;
    _notify();
  }

  @override
  void dispose() {
    _invalidateDiscovery();
    _disposed = true;
    ++_generation;
    super.dispose();
  }
}
