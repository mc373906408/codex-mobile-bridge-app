import '../design/bridge_theme.dart';

import 'dart:convert';

import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../../l10n/user_messages.dart';
import '../../viewmodels/bridge_view_model.dart';
export '../../viewmodels/bridge_view_model.dart';

typedef Json = Map<String, dynamic>;

class BusinessWriteFailure extends StateError {
  BusinessWriteFailure(OperationOutcome outcome)
    : kind = outcome.kind,
      super(outcome.message);
  final OutcomeKind kind;
}

Json jsonObject(Object? value) {
  if (value is String) value = jsonDecode(value);
  return value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
}

List<Json> jsonRows(Object? value) =>
    value is List ? value.whereType<Map>().map(jsonObject).toList() : [];
String textValue(Object? value) => value == null ? '' : value.toString();
String words(BuildContext context, String zh, String en) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;
String businessError(BuildContext context, Object? error) => localizedError(
  error ?? StateError('The operation result could not be confirmed'),
  chinese: Localizations.localeOf(context).languageCode == 'zh',
);

/// A page retains the identity that authorized opening it. Reads and writes
/// from an old connection/account are discarded, including after backgrounding.
class SessionBusiness {
  SessionBusiness(this.model, this.snapshot)
    : connection = model.connectionGeneration,
      _localAccess = null,
      _localInspections = null,
      _localChanges = null;
  SessionBusiness.local(
    this.model,
    this.snapshot,
    bool Function() access, {
    Future<Json> Function()? inspections,
    Listenable? changes,
  }) : connection = model.connectionGeneration,
       _localAccess = access,
       _localInspections = inspections,
       _localChanges = changes;
  final BridgeViewModel model;
  final bool Function()? _localAccess;
  final Future<Json> Function()? _localInspections;
  final Listenable? _localChanges;
  Listenable get changes => _localChanges ?? model;
  bool get localOnly => _localAccess != null;
  final int connection;
  SessionSnapshot snapshot;
  bool disposed = false;
  bool busy = false;
  SessionRef get session => snapshot.session;
  Json get metadata => jsonObject(snapshot.metadata);
  Json get state =>
      metadata['session'] is Map ? jsonObject(metadata['session']) : metadata;
  Json get capabilities => metadata['capabilities'] is Map
      ? jsonObject(metadata['capabilities'])
      : jsonObject(state['capabilities']);
  String get wireAccount => textValue(
    metadata['draftAccountIdentity'] ?? state['draftAccountIdentity'],
  );
  bool get current =>
      !disposed &&
      model.foreground &&
      (localOnly
          ? _localAccess!()
          : (model.authenticated &&
                model.connectionGeneration == connection &&
                model.computer?.id == session.computerId));
  void check() {
    if (!current) throw StateError('Connection changed; reopen this page');
  }

  Future<Json> inspections() async {
    void verify() {
      check();
      if (!localOnly &&
          (!model.isReadingOffline ||
              model.selected != session ||
              model.snapshot?.accountIdentity != snapshot.accountIdentity)) {
        throw StateError('Account changed; reopen this page');
      }
    }

    verify();
    final Json readings;
    if (localOnly) {
      readings = await _localInspections?.call() ?? {};
    } else if (model.repository case final OfflineInspectionReader source) {
      readings = jsonObject(
        await source.offlineInspections(
          model.computer!,
          session,
          account: snapshot.accountIdentity,
        ),
      );
    } else {
      // Non-native hosts retain only readings already verified in this process.
      final catalog = model.cachedModelCatalog(snapshot);
      final quota = model.chatQuota(snapshot);
      readings = {
        if (catalog != null &&
            catalog['modelError'] == null &&
            jsonObject(catalog['cache'])['state'] != 'legacy')
          'models': {
            'rows': jsonRows(catalog['models']),
            'syncedAt':
                jsonObject(catalog['cache'])['updatedAt'] ??
                model.modelCatalogReadTime(snapshot)?.millisecondsSinceEpoch,
          },
        if (quota?.visible == true && quota?.error == null)
          'quota': {
            'value': quota!.summary,
            'syncedAt':
                quota.summary['checkedAt'] ??
                model.quotaReadTime(snapshot)?.millisecondsSinceEpoch,
          },
        if (model.contextReadTime(snapshot) case final stamp?)
          'usage': {...state, 'syncedAt': stamp.millisecondsSinceEpoch},
      };
    }
    verify();
    return readings;
  }

  Future<SessionSnapshot> _authority() async {
    check();
    if (localOnly) return snapshot;
    final value = await model.repository.snapshot(session);
    check();
    if (value.accountIdentity.isEmpty ||
        value.accountIdentity != snapshot.accountIdentity) {
      throw StateError('Account changed; reopen this page');
    }
    return value;
  }

  Future<void> verify() async {
    await _authority();
  }

  Future<void> refresh() async {
    snapshot = await _authority();
  }

  Future<Json> read(
    SessionResource resource, [
    Json parameters = const {},
  ]) async {
    if (localOnly) {
      check();
      // The native offline shell exposes no live catalog or account quota.
      if (resource == SessionResource.catalog ||
          resource == SessionResource.accountQuota) {
        return {};
      }
      throw StateError('Offline resource unavailable');
    }
    await _authority();
    final data = await model.repository.sessionResource(
      session,
      resource,
      parameters,
    );
    await _authority();
    return jsonObject(data);
  }

  Future<Json> write(SessionCommand command, Json parameters) async {
    check();
    if (localOnly) throw StateError('Offline · Read only');
    if (busy) throw StateError('An operation is still in progress');
    busy = true;
    try {
      final result = await model.repository.sessionCommand(
        snapshot,
        model.repository.newId(),
        command,
        parameters,
      );
      check();
      if (result.outcome.kind != OutcomeKind.accepted) {
        throw BusinessWriteFailure(result.outcome);
      }
      if (command != SessionCommand.delete) snapshot = await _authority();
      return jsonObject(result.data);
    } finally {
      busy = false;
    }
  }

  void dispose() {
    disposed = true;
  }
}

class GatewayBusiness {
  GatewayBusiness(this.model)
    : computer = model.computer!,
      connection = model.connectionGeneration,
      provider = model.provider,
      entry = model.entry;
  final BridgeViewModel model;
  final Computer computer;
  final int connection;
  final Provider provider;
  final String entry;
  String? _identity;
  String? get identity => _identity;
  bool disposed = false, busy = false;
  void check() {
    if (disposed ||
        !model.authenticated ||
        !model.foreground ||
        model.connectionGeneration != connection ||
        model.computer?.id != computer.id) {
      throw StateError('Connection changed; reopen this page');
    }
  }

  Future<Json> read(
    GatewayResource resource, [
    Json parameters = const {},
  ]) async {
    check();
    final value = await model.repository.gatewayResource(
      computer,
      provider,
      entry,
      resource,
      parameters,
    );
    check();
    if (_identity != null && _identity != value.identity) {
      throw StateError('Account changed; reopen this page');
    }
    _identity = value.identity;
    return jsonObject(value.data);
  }

  Future<Json> write(GatewayCommand command, Json parameters) async {
    check();
    if (busy) throw StateError('An operation is still in progress');
    busy = true;
    try {
      if (_identity == null) await read(GatewayResource.projects);
      final value = await model.repository.gatewayCommand(
        computer,
        provider,
        entry,
        _identity!,
        model.repository.newId(),
        command,
        parameters,
      );
      check();
      if (value.outcome.kind != OutcomeKind.accepted) {
        throw StateError(value.outcome.message);
      }
      return jsonObject(value.data);
    } finally {
      busy = false;
    }
  }

  Future<void> markProjectOperationReviewed(String id, String account) async {
    check();
    await model.repository.markReviewed(
      SessionRef(
        computerId: computer.id,
        provider: provider,
        entry: entry,
        environment: 'local',
        id: 'management',
      ),
      account,
      id,
    );
    check();
  }

  void dispose() {
    disposed = true;
  }
}

Future<bool> confirmAction(
  BuildContext context,
  String title,
  String explanation, {
  String? confirm,
  bool danger = false,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: SelectableText(explanation)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(words(context, '取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            style: danger
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.error,
                  )
                : null,
            child: Text(confirm ?? words(context, '确认', 'Confirm')),
          ),
        ],
      ),
    ) ??
    false;

Future<String?> promptText(
  BuildContext context,
  String title, {
  String initial = '',
  String? description,
  bool multiline = false,
}) async {
  final controller = TextEditingController(text: initial);
  final result = await showDialog<String>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (description != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(description),
              ),
            TextField(
              controller: controller,
              autofocus: true,
              minLines: multiline ? 3 : 1,
              maxLines: multiline ? 8 : 1,
              decoration: InputDecoration(labelText: title),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: Text(words(context, '取消', 'Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, controller.text),
          child: Text(words(context, '确认', 'Confirm')),
        ),
      ],
    ),
  );
  // Dialog animations can retain the field briefly after the route completes.
  Future<void>.delayed(const Duration(milliseconds: 500), controller.dispose);
  return result;
}

Future<T?> chooseValue<T>(
  BuildContext context,
  String title,
  Map<T, String> choices,
) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (dialog) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: .5,
    builder: (_, scroll) => ListView(
      controller: scroll,
      children: [
        ListTile(
          title: Text(title, style: Theme.of(context).textTheme.titleLarge),
        ),
        for (final entry in choices.entries)
          ListTile(
            title: Text(entry.value),
            onTap: () => Navigator.pop(dialog, entry.key),
          ),
      ],
    ),
  ),
);

void showFailure(BuildContext context, Object error) {
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(businessError(context, error))));
  }
}

class BusinessLoading extends StatelessWidget {
  const BusinessLoading({super.key, this.error, required this.retry});
  final Object? error;
  final VoidCallback retry;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: error == null
          ? const CircularProgressIndicator()
          : SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SelectableText(businessError(context, error)),
                  TextButton(
                    onPressed: retry,
                    child: Text(words(context, '重新读取', 'Reload')),
                  ),
                ],
              ),
            ),
    ),
  );
}

class DetailTextPage extends StatelessWidget {
  const DetailTextPage({super.key, required this.title, required this.text});
  final String title, text;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: BridgeNavigationBar(title: Text(title)),
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: SelectableText(
        text,
        style: const TextStyle(fontFamily: 'PlexMono', height: 1.5),
      ),
    ),
  );
}
