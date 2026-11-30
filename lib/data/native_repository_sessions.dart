part of 'bridge_repository.dart';

mixin _NativeSessions on _NativeBridgeState {
  @override
  Future<AuthStatus> login(
    Computer computer,
    String username,
    String password,
  ) => _call(
    computer.id,
    (client) => client.login(username: username, password: password),
  );
  @override
  Future<AuthStatus> pair(Computer computer, String token) =>
      _call(computer.id, (client) => client.pair(token: token));
  @override
  Future<List<ClientInfo>> clients(Computer computer) =>
      _call(computer.id, (client) => client.clients());
  @override
  Future<SessionPage> sessions(
    Computer computer,
    Provider provider,
    String query,
    int offset,
  ) => _call(
    computer.id,
    (client) =>
        client.sessions(provider: provider, query: query, offset: offset),
  );
  @override
  Future<SessionSnapshot> snapshot(SessionRef session) =>
      _call(session.computerId, (client) => client.snapshot(session: session));
  @override
  Future<HistoryPage> history(SessionRef session, String before) => _call(
    session.computerId,
    (client) => client.history(session: session, before: before),
  );
  @override
  Stream<GatewayEvent> watch(SessionRef session, String subscriptionId) =>
      _client(session.computerId)
          .watchSession(session: session, subscriptionId: subscriptionId)
          .asyncMap((event) async {
            await _saveCredentials(session.computerId);
            return event;
          });
  @override
  Stream<String> watchUpdates(Computer computer, Map<String, Object?> spec) {
    final id = newId();
    native.BridgeClient? client;
    StreamSubscription<String>? subscription;
    var cancelled = false;
    late StreamController<String> controller;
    controller = StreamController<String>(
      onListen: () async {
        try {
          final opened = await _open(computer);
          if (cancelled) return;
          client = opened;
          subscription = opened
              .watchUpdates(spec: jsonEncode(spec), subscriptionId: id)
              .listen(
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
        await client?.cancelWatch(subscriptionId: id);
        await subscription?.cancel();
      },
    );
    return controller.stream;
  }

  @override
  Future<void> cancelWatch(String computerId, String subscriptionId) async {
    await _clients[computerId]?.cancelWatch(subscriptionId: subscriptionId);
  }

  @override
  Future<void> pause() async {
    await Future.wait(_clients.values.map((client) => client.pause()));
  }

  @override
  Future<Draft> draft(SessionRef session, String account) =>
      _database.draft(session: session, account: account);
  @override
  Future<void> saveDraft(SessionRef session, String account, Draft draft) =>
      _database.saveDraft(session: session, account: account, draft: draft);
  @override
  bool get supportsOfflineDelivery => true;
  @override
  Future<bool> verifyOfflineDelivery(SessionRef session, String account) =>
      _call(
        session.computerId,
        (client) =>
            client.verifyOfflineDelivery(session: session, account: account),
      );
  @override
  Future<List<OfflineMessage>> offlineMessages(
    SessionRef session,
    String account,
  ) => _database.offlineMessages(session: session, account: account);
  @override
  Future<int> enqueueOffline(
    SessionRef session,
    String account,
    Draft draft,
    String locale,
  ) => _database.enqueueOffline(
    session: session,
    account: account,
    draft: draft,
    locale: locale,
  );
  @override
  Future<void> changeOffline(
    SessionRef session,
    String account,
    String id,
    String? text,
  ) => _database.changeOffline(
    session: session,
    account: account,
    id: id,
    text: text,
  );
  @override
  Future<bool> flushOfflineDelivery(Computer computer) =>
      _call(computer.id, (client) => client.flushOfflineDelivery());
  @override
  Future<void> cancelOfflineDelivery(Computer computer) async {
    await _clients[computer.id]?.cancelOfflineDelivery();
  }

  @override
  Future<List<PendingOperation>> pending(SessionRef session, String account) =>
      _database.pending(session: session, account: account);
  @override
  Future<void> markReviewed(SessionRef session, String account, String id) =>
      _database.markReviewed(
        session: session,
        account: account,
        id: id,
        confirmed: true,
      );
  @override
  Future<List<PendingCreation>> pendingCreations(Computer computer) =>
      _call(computer.id, (client) => client.pendingCreations());
  @override
  Future<void> reviewCreation(Computer computer, String id, String account) =>
      _call(
        computer.id,
        (client) =>
            client.reviewCreation(id: id, account: account, confirmed: true),
      );
  @override
  Future<OperationOutcome> send(
    SessionSnapshot snapshot,
    String id,
    String text,
    List<String> attachments,
    bool steer,
  ) => _call(
    snapshot.session.computerId,
    (client) => client.send(
      session: snapshot.session,
      token: snapshot.controlToken,
      id: id,
      text: text,
      attachments: attachments,
      steer: steer,
    ),
  );
  @override
  Future<OperationOutcome> stop(SessionSnapshot snapshot, String id) => _call(
    snapshot.session.computerId,
    (client) => client.stop(
      session: snapshot.session,
      token: snapshot.controlToken,
      id: id,
    ),
  );
  @override
  Future<OperationOutcome> resume(SessionSnapshot snapshot, String id) => _call(
    snapshot.session.computerId,
    (client) => client.resume(
      session: snapshot.session,
      token: snapshot.controlToken,
      id: id,
    ),
  );
  @override
  Future<OperationOutcome> respond(
    SessionSnapshot snapshot,
    String id,
    ApprovalRequest request,
    bool accept,
    List<QuestionAnswer> answers,
  ) => _call(
    snapshot.session.computerId,
    (client) => client.respond(
      session: snapshot.session,
      token: snapshot.controlToken,
      id: id,
      requestId: request.id,
      accept: accept,
      answers: answers,
    ),
  );
  @override
  Future<List<ModelOption>> models(SessionRef session) =>
      _call(session.computerId, (client) => client.models(session: session));
  @override
  Future<OperationOutcome> settings(
    SessionSnapshot snapshot,
    String id,
    String model,
    String effort,
  ) => _call(
    snapshot.session.computerId,
    (client) => client.settings(
      session: snapshot.session,
      token: snapshot.controlToken,
      id: id,
      model: model,
      effort: effort,
    ),
  );
  @override
  Future<List<ProjectOption>> projects(
    Computer computer,
    Provider provider,
    String environment,
  ) => _call(
    computer.id,
    (client) => client.projects(provider: provider, environment: environment),
  );
  @override
  Future<OperationOutcome> create(
    Computer computer,
    ProjectOption project,
    String title,
    String text,
    String id,
  ) => _call(
    computer.id,
    (client) =>
        client.create(project: project, title: title, text: text, id: id),
  );
  @override
  Future<Attachment> upload(
    SessionSnapshot snapshot,
    String name,
    Uint8List bytes,
  ) => _call(
    snapshot.session.computerId,
    (client) => client.upload(
      session: snapshot.session,
      token: snapshot.controlToken,
      id: newId(),
      name: name,
      bytes: bytes,
    ),
  );
  @override
  Future<AttachmentImageData> image(
    SessionRef session,
    Attachment attachment, {
    required bool thumbnail,
  }) => _call(
    session.computerId,
    (client) => client.image(
      session: session,
      attachment: attachment,
      thumbnail: thumbnail,
    ),
  );
  @override
  Future<List<InboxEntry>> inbox(Computer computer) =>
      _call(computer.id, (client) => client.inbox());
  @override
  Future<NotificationFeed> notificationFeed(Computer computer) async {
    await _open(computer);
    return _call(computer.id, (client) => client.notificationFeed());
  }

  @override
  Future<NotificationBatch> notificationEvents(Computer computer) async {
    await _open(computer);
    return _call(computer.id, (client) => client.notificationEvents());
  }
}
