import 'dart:async';
import 'dart:typed_data';

import 'package:bridge_mobile/data/bridge_repository.dart';

const computerA = Computer(
  id: 'computer-a',
  name: 'Studio',
  baseUrl: 'https://studio.example',
);
const computerB = Computer(
  id: 'computer-b',
  name: 'Workshop',
  baseUrl: 'https://workshop.example',
);
const sessionA = SessionRef(
  computerId: 'computer-a',
  provider: Provider.codex,
  environment: 'local',
  id: '11111111-1111-4111-8111-111111111111',
);
const sessionB = SessionRef(
  computerId: 'computer-a',
  provider: Provider.claude,
  environment: 'ssh:lab',
  id: 'opaque-claude-session',
);
const authenticatedStatus = AuthStatus(
  authenticated: true,
  computerName: 'Studio',
  platform: 'Windows',
  passwordless: false,
  notifications: true,
  transport: 'poll',
);
const writable = CapabilitySet(
  send: true,
  steer: false,
  stop: false,
  approve: true,
  resume: false,
  models: true,
  attachments: true,
  arbitraryFiles: true,
);

ChatMessage message(String id, String text, {String role = 'assistant'}) =>
    ChatMessage(
      id: id,
      role: role,
      title: '',
      text: text,
      output: '',
      truncated: false,
      attachments: const [],
    );

SessionSnapshot snapshotFor(
  SessionRef session, {
  String account = 'account-a',
  String token = 'control-a',
  List<ChatMessage>? messages,
  List<ApprovalRequest> approvals = const [],
  CapabilitySet capabilities = writable,
  bool connected = true,
  bool running = false,
  bool reset = false,
  String notice = '',
  String metadata = '{}',
  String model = 'model-a',
  String effort = 'high',
}) => SessionSnapshot(
  session: session,
  title: 'A quieter workspace',
  cwd: '/work/bridge',
  connected: connected,
  running: running,
  status: running ? 'active' : 'idle',
  model: model,
  effort: effort,
  capabilities: capabilities,
  approvals: approvals,
  history: HistoryPage(
    messages:
        messages ??
        [
          message('user-a', 'Review the connection flow.', role: 'user'),
          message(
            'answer-a',
            'The client keeps your computer and execution environment together.\n\n```rust\nlet connection = gateway.connect().await?;\n```',
          ),
        ],
    before: 'older',
    hasMore: true,
    epoch: 'epoch-a',
    reset: reset,
  ),
  controlToken: token,
  accountIdentity: account,
  sequence: 1,
  notice: notice,
  metadata: metadata,
);

class FakeRepository extends BridgeRepository {
  List<Computer> savedComputers = [computerA, computerB];
  UiPreferences savedPreferences = const UiPreferences(
    theme: 'system',
    locale: 'en',
    readInbox: [],
  );
  final Map<String, Draft> drafts = {};
  Map<String, String> savedComputerNames = {};
  Future<void> Function(Map<String, String>)? onSaveComputerNames;
  final Map<String, StreamController<GatewayEvent>> streams = {};
  final Map<String, SessionRef> watched = {};
  final Map<String, List<PendingOperation>> operations = {};
  List<PendingCreation> creations = [];
  Future<AuthStatus> Function(Computer)? onConnect;
  Future<void> Function(Computer)? onRemoveComputer;
  final List<String> removedComputerIds = [];
  Future<SessionSnapshot> Function(SessionRef)? onSnapshot;
  Future<HistoryPage> Function(SessionRef, String)? onHistory;
  Future<Draft> Function(SessionRef, String)? onDraft;
  Future<void> Function(SessionRef, String, Draft)? onSaveDraft;
  Future<OperationOutcome> Function(SessionSnapshot, String)? onSend;
  Future<OperationOutcome> Function(SessionSnapshot, String)? onResume;
  Future<List<PendingOperation>> Function(SessionRef, String)? onPending;
  Future<SessionPage> Function(Computer, Provider, String, int)? onSessions;
  Future<List<PendingCreation>> Function(Computer)? onPendingCreations;
  Future<NotificationBatch> Function(Computer)? onNotificationEvents;
  Future<Attachment> Function(SessionSnapshot, String, Uint8List)? onUpload;
  Future<Uint8List> Function(SessionRef, Attachment)? onImage;
  Future<AttachmentImageData> Function(SessionRef, Attachment, bool)?
  onImageVariant;
  int sends = 0, stops = 0, pauses = 0, cancels = 0, creates = 0, connects = 0;
  int uploads = 0, imageReads = 0;
  final List<SessionSnapshot> resumedSessions = [];
  List<String> sentAttachments = [];
  int _id = 0;
  String scope(SessionRef session, String account) =>
      '${session.computerId}/${session.provider.name}/${session.environment}/${session.id}/$account';

  @override
  Future<void> initialize() async {}
  @override
  String newId() => 'operation-${++_id}';
  @override
  Future<UiPreferences> preferences() async => savedPreferences;
  @override
  Future<Map<String, String>> computerNames() async => {...savedComputerNames};
  @override
  Future<void> saveComputerNames(Map<String, String> names) async {
    await onSaveComputerNames?.call(names);
    savedComputerNames = {...names};
  }

  @override
  Future<void> savePreferences(UiPreferences value) async {
    savedPreferences = value;
  }

  @override
  Future<ConnectionInput> parseConnection(String value) async =>
      ConnectionInput(baseUrl: value, pairingToken: null);
  @override
  Future<List<Computer>> computers() async => savedComputers;
  @override
  Future<void> saveComputer(Computer computer) async {
    savedComputers = [
      ...savedComputers.where((value) => value.id != computer.id),
      computer,
    ];
  }

  @override
  Future<void> removeComputer(Computer computer) async {
    removedComputerIds.add(computer.id);
    await onRemoveComputer?.call(computer);
    savedComputers = savedComputers
        .where((value) => value.id != computer.id)
        .toList();
  }

  @override
  Future<AuthStatus> connect(Computer computer) async {
    connects++;
    return onConnect == null ? authenticatedStatus : onConnect!(computer);
  }

  @override
  Future<AuthStatus> login(
    Computer computer,
    String username,
    String password,
  ) async => authenticatedStatus;
  @override
  Future<AuthStatus> pair(Computer computer, String token) async =>
      authenticatedStatus;
  @override
  Future<List<ClientInfo>> clients(Computer computer) async => [
    for (final value in Provider.values)
      ClientInfo(
        provider: value,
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
  ) async {
    if (onSessions != null) {
      return onSessions!(computer, provider, query, offset);
    }
    final session = provider == Provider.claude ? sessionB : sessionA;
    return SessionPage(
      sessions: [
        SessionSummary(
          session: session,
          title: 'A quieter workspace',
          cwd: '/work/bridge',
          updatedAt: '2026-10-28',
          status: 'idle',
          backend: 'desktop',
        ),
      ],
      notice: '',
      nextOffset: null,
    );
  }

  @override
  Future<SessionSnapshot> snapshot(SessionRef session) async =>
      onSnapshot == null ? snapshotFor(session) : onSnapshot!(session);
  @override
  Future<HistoryPage> history(SessionRef session, String before) async =>
      onHistory == null
      ? HistoryPage(
          messages: [message('older-a', 'Earlier context')],
          before: null,
          hasMore: false,
          epoch: 'epoch-a',
          reset: false,
        )
      : onHistory!(session, before);
  @override
  Stream<GatewayEvent> watch(SessionRef session, String subscriptionId) {
    final controller = StreamController<GatewayEvent>.broadcast();
    streams[subscriptionId] = controller;
    watched[subscriptionId] = session;
    return controller.stream;
  }

  void emit(SessionSnapshot value) {
    for (final entry in streams.entries) {
      if (!entry.value.isClosed && watched[entry.key] == value.session) {
        entry.value.add(
          GatewayEvent(
            subscriptionId: entry.key,
            snapshot: value,
            authenticationRequired: false,
            message: '',
          ),
        );
      }
    }
  }

  @override
  Future<void> cancelWatch(String computerId, String subscriptionId) async {
    cancels++;
    await streams[subscriptionId]?.close();
  }

  @override
  Future<void> pause() async {
    pauses++;
    for (final controller in streams.values) {
      await controller.close();
    }
  }

  @override
  Future<Draft> draft(SessionRef session, String account) async =>
      onDraft == null
      ? drafts[scope(session, account)] ??
            const Draft(text: '', attachments: [], revision: 0)
      : onDraft!(session, account);
  @override
  Future<void> saveDraft(
    SessionRef session,
    String account,
    Draft draft,
  ) async {
    if (onSaveDraft != null) await onSaveDraft!(session, account, draft);
    final key = scope(session, account);
    if ((drafts[key]?.revision ?? -1) <= draft.revision) drafts[key] = draft;
  }

  @override
  Future<List<PendingOperation>> pending(
    SessionRef session,
    String account,
  ) async => onPending == null
      ? operations[scope(session, account)] ?? []
      : onPending!(session, account);
  @override
  Future<void> markReviewed(
    SessionRef session,
    String account,
    String id,
  ) async {
    operations[scope(session, account)]?.removeWhere((value) => value.id == id);
  }

  @override
  Future<List<PendingCreation>> pendingCreations(Computer computer) async =>
      onPendingCreations == null ? creations : onPendingCreations!(computer);
  @override
  Future<void> reviewCreation(
    Computer computer,
    String id,
    String account,
  ) async {
    creations.removeWhere((value) => value.operation.id == id);
  }

  @override
  Future<OperationOutcome> send(
    SessionSnapshot snapshot,
    String id,
    String text,
    List<String> attachments,
    bool steer,
  ) async {
    sends++;
    sentAttachments = [...attachments];
    final result = onSend == null
        ? OperationOutcome(
            id: id,
            kind: OutcomeKind.accepted,
            message: '',
            createdSession: null,
          )
        : await onSend!(snapshot, id);
    if (result.kind == OutcomeKind.unknown) {
      operations[scope(snapshot.session, snapshot.accountIdentity)] = [
        PendingOperation(
          id: id,
          action: 'send',
          createdAt: 0,
          message: result.message,
        ),
      ];
    }
    return result;
  }

  OperationOutcome accepted(String id) => OperationOutcome(
    id: id,
    kind: OutcomeKind.accepted,
    message: '',
    createdSession: null,
  );
  @override
  Future<OperationOutcome> stop(SessionSnapshot snapshot, String id) async {
    stops++;
    return accepted(id);
  }

  @override
  Future<OperationOutcome> resume(SessionSnapshot snapshot, String id) async {
    resumedSessions.add(snapshot);
    final result = onResume == null
        ? accepted(id)
        : await onResume!(snapshot, id);
    if (result.kind == OutcomeKind.unknown) {
      operations
          .putIfAbsent(
            scope(snapshot.session, snapshot.accountIdentity),
            () => [],
          )
          .add(
            PendingOperation(
              id: id,
              action: snapshot.session.provider == Provider.codex
                  ? 'reconnect'
                  : 'resume',
              createdAt: 0,
              message: result.message,
            ),
          );
    }
    return result;
  }

  @override
  Future<OperationOutcome> respond(
    SessionSnapshot snapshot,
    String id,
    ApprovalRequest request,
    bool accept,
    List<QuestionAnswer> answers,
  ) async => accepted(id);
  @override
  Future<List<ModelOption>> models(SessionRef session) async => const [
    ModelOption(
      id: 'model-a',
      name: 'Model A',
      efforts: ['high'],
      defaultEffort: 'high',
    ),
  ];
  @override
  Future<OperationOutcome> settings(
    SessionSnapshot snapshot,
    String id,
    String model,
    String effort,
  ) async => accepted(id);
  @override
  Future<List<ProjectOption>> projects(
    Computer computer,
    Provider provider,
    String environment,
  ) async => [
    ProjectOption(
      key: 'project-a',
      name: 'Bridge',
      cwd: '/work/bridge',
      environment: 'local',
      requiresMessage: false,
      provider: provider,
    ),
  ];
  @override
  Future<OperationOutcome> create(
    Computer computer,
    ProjectOption project,
    String title,
    String text,
    String id,
  ) async {
    creates++;
    return accepted(id);
  }

  @override
  Future<Attachment> upload(
    SessionSnapshot snapshot,
    String name,
    Uint8List bytes,
  ) async {
    uploads++;
    return onUpload == null
        ? Attachment(id: newId(), name: name, image: false, source: 'upload')
        : onUpload!(snapshot, name, bytes);
  }

  @override
  Future<AttachmentImageData> image(
    SessionRef session,
    Attachment attachment, {
    required bool thumbnail,
  }) async {
    imageReads++;
    final read = onImageVariant;
    if (read != null) return read(session, attachment, thumbnail);
    return AttachmentImageData(
      bytes: await onImage?.call(session, attachment) ?? Uint8List(0),
      isOriginal: true,
    );
  }

  @override
  Future<NotificationFeed> notificationFeed(Computer computer) async =>
      NotificationFeed(
        batch: await notificationEvents(computer),
        inbox: await inbox(computer),
      );

  @override
  Future<List<InboxEntry>> inbox(Computer computer) async => [];
  @override
  Future<NotificationBatch> notificationEvents(Computer computer) async =>
      onNotificationEvents == null
      ? const NotificationBatch(enabled: true, scope: 'test-scope', events: [])
      : onNotificationEvents!(computer);
  @override
  Future<void> close() => pause();
}
