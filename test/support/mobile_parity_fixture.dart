import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/data/conversation_sync.dart';

import 'fake_repository.dart';

/// The same native-shaped JSON drives the production Bridge WebKit capture.
class MobileParityRepository extends FakeRepository {
  MobileParityRepository({Map<String, dynamic>? data})
    : fixture =
          data ??
          jsonDecode(
            File('test/fixtures/mobile_parity.json').readAsStringSync(),
          ) as Map<String, dynamic>;
  final Map<String, dynamic> fixture;
  final writes = <(SessionCommand, Map<String, Object?>)>[];
  final reads = <Map<String, Object?>>[];
  bool showQuota = false;
  bool showFastCatalog = false;
  String? chatState;
  Map<String, dynamic> get state =>
      fixture['chatStates']?[chatState] as Map<String, dynamic>? ?? {};
  Map<String, dynamic> get sync =>
      fixture['sync'][chatState ?? 'default'] as Map<String, dynamic>;
  bool cliNetworkMode = false;
  Map<String, dynamic> get meta {
    final value = sync['recent']['meta'] as Map<String, dynamic>;
    return cliNetworkMode
        ? {
            ...value,
            'access': {...value['access'] as Map, 'source': 'cli'},
          }
        : value;
  }

  @override
  Future<List<ClientInfo>> clients(Computer computer) async => [
    for (final row in fixture['clients']['clients'])
      ClientInfo(
        provider: Provider.values.byName(row['id']),
        name: row['name'],
        enabled: true,
        connected: true,
        readable: true,
        reason: '',
      ),
  ];
  @override
  Future<SessionPage> sessions(
    Computer computer,
    Provider provider,
    String query,
    int offset,
  ) async => SessionPage(
    sessions: [
      SessionSummary(
        session: sessionA,
        title: meta['title'],
        cwd: meta['cwd'],
        updatedAt: '2026-11-25T00:02:05Z',
        status: 'idle',
        backend: 'desktop',
        metadata: jsonEncode(fixture['list']['sessions'][0]),
      ),
    ],
    notice: '',
    nextOffset: null,
    availableSources: const ['desktop'],
  );
  @override
  Future<SessionSnapshot> snapshot(SessionRef session) async => SessionSnapshot(
    session: session,
    title: meta['title'],
    cwd: meta['cwd'],
    connected: true,
    running: meta['status'] == 'active',
    status: meta['status'],
    model: meta['model'],
    effort: meta['effort'],
    capabilities: meta['status'] == 'active'
        ? const CapabilitySet(
            send: true,
            steer: true,
            stop: true,
            approve: true,
            resume: false,
            models: true,
            attachments: true,
            arbitraryFiles: true,
          )
        : writable,
    approvals: [
      for (final request in meta['requests'] as List)
        ApprovalRequest(
          id: '${request['id']}',
          wireId: jsonEncode(request['id']),
          fingerprint: '$chatState-${request['id']}',
          kind: ApprovalKind.structured,
          title: request['method'],
          detail: '',
          supported: request['supported'] == true,
          canAccept: true,
          canDecline: true,
          questions: const [],
          metadata: jsonEncode(request),
        ),
    ],
    controlToken: 'fixture-control',
    accountIdentity: 'fixture-account',
    sequence: 1,
    notice: '',
    metadata: jsonEncode(meta),
    history: HistoryPage(
      before: '',
      hasMore: false,
      epoch: 'sync-v1',
      reset: false,
      messages: [
        for (final row in [...sync['recent']['rows'] as List])
          syncChatMessage({
            ...Map<String, dynamic>.from(row),
            'bridgeSync': true,
          }),
      ],
    ),
  );
  String? queueState;
  String? notificationState;
  bool bridgeOrganization = false;
  bool deletionRetry = false;

  @override
  Future<String> sessionResource(
    SessionRef session,
    SessionResource resource,
    Map<String, Object?> parameters,
  ) async {
    reads.add({'resource': resource.name, 'parameters': parameters});
    if (resource == SessionResource.messageManagement &&
        queueState == 'read-error') {
      throw StateError('Gateway error (400): 消息队列已变化，请刷新后重试');
    }
    if (resource == SessionResource.notifications &&
        notificationState == 'read-error') {
      throw StateError('Gateway error (400): 请求失败');
    }
    return jsonEncode(switch (resource) {
      SessionResource.historySync =>
        parameters['mode'] == 'process'
            ? sync['processes'][parameters['key']][parameters['before'] != null
                  ? 'before:${parameters['before']}'
                  : parameters['after'] == 'latest'
                  ? 'latest'
                  : parameters['after'] != null
                  ? 'after:${parameters['after']}'
                  : '']
            : sync['recent'],
      SessionResource.messageManagement =>
        queueState == null
            ? fixture['queue']
            : fixture['queueStates'][queueState],
      SessionResource.notifications => {
        ...fixture['notifications'] as Map,
        'available': notificationState != 'no-channel',
      },
      SessionResource.organization =>
        fixture[bridgeOrganization ? 'organizationBridge' : 'organization'],
      SessionResource.deletePreview =>
        fixture[deletionRetry ? 'deletePreviewRetry' : 'deletePreview'],
      SessionResource.cliNetwork => fixture['cliNetwork'],
      SessionResource.files => _files(parameters),
      SessionResource.downloadInfo || SessionResource.filePreview =>
        (fixture['previewFiles'] as Map?)?['${parameters['path']}'
                .split('/')
                .last] ??
            fixture['filePreview'],
      SessionResource.gitHistory => fixture['gitHistory'],
      SessionResource.gitStatus => _gitStatus(parameters),
      SessionResource.gitBranches => fixture['gitBranches'],
      SessionResource.gitCommit => fixture['gitCommit'],
      SessionResource.gitHistoryDiff =>
        (fixture['gitHistoryDiff'] as Map)[parameters['path']],
      SessionResource.accountQuota =>
        showQuota ? fixture['quota'] : {'visible': false},
      SessionResource.catalog =>
        fixture[showFastCatalog ? 'catalogFast' : 'catalog'],
      SessionResource.terminal =>
        parameters.containsKey('id')
            ? {
                ...fixture['terminalState'] as Map,
                'id': parameters['id'],
                'output': '',
              }
            : fixture['terminalInfo'],
      SessionResource.sideChats => fixture['sideChats'],
      SessionResource.subagents =>
        parameters.containsKey('id')
            ? fixture['subagentDetail']
            : fixture['subagents'],
      _ => <String, Object?>{},
    });
  }

  Map<String, Object?> _gitStatus(Map<String, Object?> parameters) {
    final status = Map<String, Object?>.from(fixture['gitStatus'] as Map);
    final section = parameters['section'] ?? 'all';
    final entries = (status['entries'] as List)
        .cast<Map>()
        .where(
          (row) =>
              section != 'staged' ||
              row['conflict'] != true &&
                  row['untracked'] != true &&
                  row['index'] != '.',
        )
        .toList();
    final offset = parameters['offset'] as int? ?? 0;
    return {
      ...status,
      'section': section,
      'offset': offset,
      'total': entries.length,
      'entries': entries.skip(offset).take(200).toList(),
      'nextOffset': entries.length > offset + 200 ? offset + 200 : null,
    };
  }

  Map<String, Object?> _files(Map<String, Object?> parameters) {
    final files = Map<String, Object?>.from(fixture['files'] as Map);
    if ('${parameters['path']}'.endsWith('/notes') ||
        parameters['path'] == 'notes') {
      final entries = (fixture['previewFiles'] as Map).values
          .cast<Map>()
          .map(
            (preview) => {
              'name': preview['name'],
              'path': '/synthetic/mobile-bridge/notes/${preview['name']}',
              'projectPath': preview['projectPath'],
              'kind': 'file',
              'size': preview['size'],
            },
          )
          .toList();
      return {
        ...files,
        'path': '/synthetic/mobile-bridge/notes',
        'parentPath': '/synthetic/mobile-bridge',
        'entries': entries,
        'total': entries.length,
      };
    }
    final entries = (files['entries'] as List).cast<Map>();
    final host = parameters['scope'] == 'host';
    final sort = parameters['sort'] ?? 'name-asc';
    return {
      ...files,
      'sort': sort,
      'entries': [
        for (final row
            in sort == 'size-desc'
                ? [entries[0], entries[2], entries[1]]
                : entries)
          {...row, if (!host) 'path': row['projectPath']},
      ],
    };
  }

  @override
  Future<DownloadChunk> previewFileChunk(
    SessionSnapshot snapshot,
    String path,
    int offset,
    String etag, {
    required bool hostScope,
  }) async {
    final value = fixture['previewFiles'][path.split('/').last] as Map;
    final bytes = base64Decode(value['data'] as String);
    reads.add({
      'resource': 'previewFileChunk',
      'path': path,
      'scope': hostScope ? 'host' : 'project',
      'offset': offset,
    });
    return DownloadChunk(
      data: bytes.sublist(offset),
      offset: offset,
      total: bytes.length,
      etag: 'fixture-pdf',
      contentType: 'application/pdf',
    );
  }

  @override
  Future<BusinessReply> sessionCommand(
    SessionSnapshot snapshot,
    String id,
    SessionCommand command,
    Map<String, Object?> parameters,
  ) async {
    writes.add((command, parameters));
    return BusinessReply(
      outcome: OperationOutcome(
        id: id,
        kind: OutcomeKind.accepted,
        message: '',
      ),
      data: jsonEncode(
        command == SessionCommand.cliNetwork
            ? fixture[parameters['action'] == 'forcePreview'
                  ? 'cliForcePreview'
                  : 'cliNetwork']
            : command == SessionCommand.terminal
            ? parameters['action'] == 'complete'
                  ? fixture['terminalCompletion']
                  : parameters['action'] == 'open'
                  ? {...fixture['terminalState'] as Map, 'id': parameters['id']}
                  : {'status': 'resized'}
            : {},
      ),
    );
  }

  @override
  Future<GatewayState> gatewayResource(
    Computer computer,
    Provider provider,
    String entry,
    GatewayResource resource,
    Map<String, Object?> parameters,
  ) async => GatewayState(
    identity: 'fixture-management',
    data: jsonEncode(
      resource == GatewayResource.projects
          ? fixture['projects']
          : <String, Object?>{},
    ),
  );
}

class MobileParityArchiveRepository extends MobileParityRepository
    implements
        HistoryArchiveRepository,
        ChatArchiveRepository,
        OfflineInspectionReader {
  MobileParityArchiveRepository({super.data});
  bool showArchive = false, meteredArchive = false;
  bool showOffline = false;
  bool savedInspections = false;
  @override
  Future<String> offlineInspections(
    Computer computer,
    SessionRef session, {
    String? account,
  }) async => jsonEncode(
    savedInspections ? fixture['inspectionReadings'] : <String, Object?>{},
  );
  String? transferState;
  String transferReason = '', transferError = '';
  final preparedSelections = <List<String>>[];
  final transferControls = <HistoryTransferControl>[];
  @override
  Future<ArchiveConditions> historyTransferConditions() async => (
    available: true,
    unmetered: !meteredArchive,
    epoch: 'fixture-network',
    freeBytes: 10485760,
  );
  @override
  Future<String?> historyCatalog(Computer computer, String cursor) async =>
      showArchive ? jsonEncode(fixture['historyCatalog']) : null;
  @override
  Future<String> historyTransferUsage(Computer computer) async =>
      jsonEncode(fixture['historyUsage']);
  @override
  Future<HistoryTransferProgress> prepareHistory(
    Computer computer,
    List<String> ids,
    String? priority, {
    ArchiveReadTarget? readTarget,
  }) async {
    preparedSelections.add(List.of(ids));
    transferState = 'ready';
    return (await historyTransferProgress(computer))!;
  }

  @override
  Future<HistoryTransferProgress?> historyTransferProgress(
    Computer computer,
  ) async => transferState == null
      ? null
      : HistoryTransferProgress(
          state: transferState!,
          title: '检查连接流程',
          error: transferError,
          pauseReason: transferReason,
          selectedCount: 2,
          selection: preparedSelections.lastOrNull ?? const [],
          preparedCount: transferState == 'preparing' ? 1 : 2,
          failedSessions: 0,
          incompleteSessions: 0,
          expectedBytes: 3145728,
          processedBytes:
              transferState == 'ready' || transferState == 'preparing'
              ? 0
              : transferState == 'completed'
              ? 3145728
              : 1572864,
          downloadedBytes: 1048576,
          clearedItems: 0,
        );
  @override
  Future<HistoryTransferProgress?> advanceHistory(
    Computer computer, {
    int? freeBytes,
  }) => historyTransferProgress(computer);
  @override
  Future<void> controlHistory(
    Computer computer,
    HistoryTransferControl control,
  ) async {
    transferControls.add(control);
    if (control == HistoryTransferControl.adjust) transferState = 'selecting';
  }

  @override
  Future<List<ArchivedChat>> offlineChats(Computer computer) async =>
      !showOffline
      ? []
      : [
          ArchivedChat(
            session: sessionA,
            title: meta['title'],
            storedAt: 1795564925000,
            complete: true,
          ),
        ];

  @override
  Future<ArchiveReadAccess?> verifyArchiveRead(
    SessionRef session,
    String account,
  ) async => showOffline
      ? ArchiveReadAccess(
          scope: 'fixture-offline',
          session: session,
          account: account,
          clearRevision: 1,
          storedAt: 1795564925000,
        )
      : null;

  @override
  Future<HistoryPage?> archivedHistoryBefore(
    Computer computer,
    ArchiveReadAccess access,
    String key,
    String version,
  ) async => HistoryPage(
    messages: const [],
    hasMore: false,
    epoch: 'fixture-offline',
    reset: false,
  );

  void interruptForOffline() {
    for (final entry in streams.entries) {
      if (!entry.value.isClosed) {
        entry.value.add(
          GatewayEvent(
            subscriptionId: entry.key,
            authenticationRequired: false,
            message: 'Network interrupted',
            offline: true,
          ),
        );
      }
    }
  }

  @override
  Future<HistoryPage> offlineHistory(
    Computer computer,
    SessionRef session,
    int offset,
  ) async => HistoryPage(
    messages: (await snapshot(session)).history.messages,
    hasMore: false,
    epoch: 'fixture-offline',
    reset: false,
  );
  @override
  Future<DownloadChunk> offlineAttachment(
    Computer computer,
    SessionRef session,
    String version,
    int offset, {
    ArchiveReadAccess? access,
    String? recordKey,
  }) => throw StateError('No offline attachment in this visual fixture');
  @override
  Future<HistoryCleanup> clearOfflineHistory(
    Computer computer,
    int start,
    int end,
  ) => throw StateError('Visual capture must not clear history');
}

class MobileParityCleanupRepository extends MobileParityArchiveRepository
    implements RetainedHistoryRepository, HistoryCleanupRepository {
  MobileParityCleanupRepository({super.data});
  final archiveChanges = ChangeNotifier();
  final clearedDateRanges = <(LocalArchiveAccount, List<ArchiveDateRange>)>[];
  Future<List<int>>? pendingInventory;
  Object? cleanupFailure;
  @override
  Listenable get archiveAccessChanges => archiveChanges;
  @override
  Future<List<LocalArchiveAccount>> retainedHistory({
    bool includePartial = false,
  }) async => showOffline
      ? [
          LocalArchiveAccount(
            scope: 'fixture-offline',
            computerId: computerA.id,
            name: computerA.name,
            status: 'valid',
            epoch: 1,
            clearRevision: 0,
          ),
        ]
      : [
          for (final row in fixture['historyCleanup'] as List)
            LocalArchiveAccount(
              scope: row['scope'],
              computerId: row['computerId'],
              name: row['name'],
              status: 'valid',
              epoch: 1,
              clearRevision: 0,
            ),
        ];
  @override
  Future<List<int>> retainedQuestionTimes(LocalArchiveAccount account) async =>
      pendingInventory ??
      [
        for (final day
            in ((fixture['historyCleanup'] as List).firstWhere(
                  (row) => row['scope'] == account.scope,
                )['dates']
                as List))
          DateTime.parse('${day}T12:00:00').millisecondsSinceEpoch,
      ];
  @override
  Future<HistoryCleanup> clearRetainedDates(
    LocalArchiveAccount account,
    List<ArchiveDateRange> ranges,
  ) async {
    clearedDateRanges.add((account, List.of(ranges)));
    if (cleanupFailure != null) throw cleanupFailure!;
    archiveChanges.notifyListeners();
    return const HistoryCleanup(turns: 1, freedBytes: 1024);
  }

  @override
  Future<LocalHistoryLease?> authorizeHistory(
    LocalArchiveAccount account, {
    required String reason,
    required bool Function() current,
  }) async {
    if (!showOffline || !current()) return null;
    return _ParityHistoryLease(this, account);
  }

  @override
  Future<HistoryCleanup> clearRetainedHistory(
    LocalArchiveAccount account,
    int start,
    int end,
  ) => throw StateError('Use the exact selected dates');
}

class _ParityHistoryLease extends LocalHistoryLease
    implements OfflineInspectionReader {
  @override
  Future<String> offlineInspections(
    Computer computer,
    SessionRef session, {
    String? account,
  }) => repository.offlineInspections(computer, session, account: account);
  _ParityHistoryLease(this.repository, this.account);
  final MobileParityArchiveRepository repository;
  @override
  final LocalArchiveAccount account;
  bool _valid = true;
  @override
  bool get valid => _valid;
  @override
  Future<void> close() async {
    _valid = false;
    notifyListeners();
  }

  @override
  Future<List<ArchivedChat>> offlineChats(Computer computer) =>
      repository.offlineChats(computer);
  @override
  Future<HistoryPage> offlineHistory(
    Computer computer,
    SessionRef session,
    int offset,
  ) => repository.offlineHistory(computer, session, offset);
  @override
  Future<DownloadChunk> offlineAttachment(
    Computer computer,
    SessionRef session,
    String version,
    int offset, {
    ArchiveReadAccess? access,
    String? recordKey,
  }) => repository.offlineAttachment(
    computer,
    session,
    version,
    offset,
    access: access,
    recordKey: recordKey,
  );
  @override
  Future<HistoryCleanup> clearOfflineHistory(
    Computer computer,
    int start,
    int end,
  ) => throw StateError('Capture must not clear history');
}
