part of 'bridge_view_model.dart';

extension BridgeSessionWrites on BridgeViewModel {
  _ApprovalScope _approvalScope(
    SessionSnapshot value,
    ApprovalRequest request,
  ) => (
    value.session,
    value.accountIdentity,
    request.wireId,
    request.fingerprint,
  );

  OperationOutcome? approvalReceipt(
    SessionSnapshot value,
    ApprovalRequest request,
  ) => _approvalReceipts[_approvalScope(value, request)];

  bool canRespond(SessionSnapshot expected, ApprovalRequest request) {
    final current = snapshot;
    final key = _approvalScope(expected, request);
    return !_disposed &&
        foreground &&
        authenticated &&
        fresh &&
        !busy &&
        !relayRecovering &&
        current != null &&
        selected == expected.session &&
        current.session == expected.session &&
        current.accountIdentity.isNotEmpty &&
        current.accountIdentity == expected.accountIdentity &&
        current.connected &&
        current.capabilities.approve &&
        !_approvalWrites.contains(key) &&
        !_approvalReceipts.containsKey(key) &&
        !pending.any((operation) => operation.action == 'respond') &&
        current.approvals.any(
          (item) =>
              item.supported &&
              item.wireId == request.wireId &&
              item.fingerprint == request.fingerprint &&
              item.fingerprint.isNotEmpty,
        );
  }

  Future<BusinessReply> respondToApproval(
    SessionSnapshot expected,
    ApprovalRequest request,
    Map<String, Object?> response,
  ) async {
    if (!canRespond(expected, request)) {
      throw StateError('Approval changed; read the current request');
    }
    final current = snapshot!, generation = _selectionGeneration;
    final key = _approvalScope(current, request);
    _approvalWrites.add(key);
    _notify();
    try {
      var reply = await repository.sessionCommand(
        current,
        repository.newId(),
        SessionCommand.respond,
        {
          'requestId': jsonDecode(request.wireId),
          'expectedRequestFingerprint': request.fingerprint,
          if (current.session.provider == Provider.codex)
            'response': response
          else
            ...response,
        },
      );
      final action = response['action'];
      if (action == 'skip' && reply.outcome.kind == OutcomeKind.accepted) {
        final result = jsonDecode(reply.data);
        if (result is! Map || result['status'] != 'skipped') {
          reply = BusinessReply(
            outcome: OperationOutcome(
              id: reply.outcome.id,
              kind: OutcomeKind.unknown,
              message: 'Skip result is unconfirmed; refresh the request before continuing',
            ),
            data: reply.data,
          );
        }
      }
      if (reply.outcome.kind != OutcomeKind.notSubmitted && !_disposed) {
        _approvalReceipts[key] = reply.outcome;
        if (_approvalReceipts.length > 100) {
          _approvalReceipts.remove(_approvalReceipts.keys.first);
        }
      }
      if (reply.outcome.kind == OutcomeKind.accepted &&
          (action == 'implement' || action == 'revise') &&
          _current(generation, current.session) &&
          foreground &&
          authenticated &&
          snapshot?.accountIdentity == current.accountIdentity &&
          (jsonDecode(request.metadata) as Map)['method'] ==
              'item/plan/requestImplementation') {
        setDraftOption('workMode', action == 'implement' ? 'default' : 'plan');
      }
      return reply;
    } finally {
      await _reloadPending(current);
      _approvalWrites.remove(key);
      _notify();
      if (_current(generation, current.session)) {
        unawaited(refreshSessionHistory());
      }
    }
  }

  void addQuote(String text, String source) {
    if (!draftEditable || busy || text.trim().isEmpty) return;
    if (quotes.length >= 8 || text.length > 100000) {
      reportError('At most 8 quotes, each up to 100000 characters');
      return;
    }
    setDraftOption('quotes', [
      ...quotes,
      {'text': text, 'source': source, 'provider': selected?.provider.name},
    ]);
  }

  void setDraftOption(String key, Object? value) {
    if (!draftEditable || busy) return;
    draftOptions = {...draftOptions, key: value};
    editDraft(draftText);
  }

  Future<bool> addFileReference(
    String path,
    int line, {
    bool host = false,
    bool Function()? active,
  }) async {
    final current = snapshot, generation = _selectionGeneration;
    final connection = connectionGeneration;
    if (current == null || current.accountIdentity.isEmpty) return false;
    bool eligible() =>
        _current(generation, current.session) &&
        connection == connectionGeneration &&
        snapshot?.accountIdentity == current.accountIdentity &&
        foreground &&
        authenticated &&
        draftEditable &&
        fresh &&
        !busy &&
        (active?.call() ?? true);
    if (!eligible()) return false;
    try {
      if (_attachmentCount >= 10) {
        throw StateError('At most 10 attachments and references');
      }
      final data = jsonDecode(
        await repository.sessionResource(
          current.session,
          SessionResource.fileInfo,
          {'path': path, if (host) 'scope': 'host'},
        ),
      ) as Map;
      if (!eligible()) return false;
      final verified = await repository.snapshot(current.session);
      if (!eligible() ||
          verified.session != current.session ||
          verified.accountIdentity != current.accountIdentity) {
        return false;
      }
      final absolute = data['absolutePath'];
      if (absolute is! String ||
          absolute.isEmpty ||
          path.isEmpty ||
          data['path'] != path ||
          !const ['directory', 'file'].contains(data['kind']) ||
          (host &&
              (data['hostReferences'] != true ||
                  absolute != path ||
                  !data.containsKey('projectPath') ||
                  data['projectPath'] != null))) {
        throw StateError('File reference is unavailable');
      }
      final refs = fileReferences;
      if (!refs.any((reference) => reference['absolutePath'] == absolute)) {
        if (_attachmentCount >= 10) {
          throw StateError('At most 10 attachments and references');
        }
        refs.add({
          'path': path,
          'absolutePath': absolute,
          if (host) 'scope': 'host',
        });
      }
      setDraftOption('references', refs);
      if (line > 1) {
        editDraft(
          '$draftText${draftText.isEmpty ? '' : '\n'}${data['path']}:$line',
        );
      }
      return true;
    } catch (value) {
      if (!eligible()) return false;
      reportError(value);
      rethrow;
    }
  }

  void editDraft(String value) {
    if (!_draftReady || _returningHome || storingOfflineMessage) return;
    draftText = value;
    ++_draftRevision;
    _draftTimer?.cancel();
    _draftTimer = Timer(
      const Duration(milliseconds: 250),
      () => unawaited(flushDraft()),
    );
    _notify();
  }

  Future<void> flushDraft() async {
    _draftTimer?.cancel();
    final session = selected, account = _draftAccount;
    if (session == null || account.isEmpty || !_draftReady) return;
    final draft = Draft(
      text: draftText,
      attachments: [...attachments],
      revision: _draftRevision,
      options: jsonEncode(draftOptions),
    );
    await _saveDraftFor(session, account, draft);
  }

  Future<void> _saveDraftFor(
    SessionRef session,
    String account,
    Draft draft,
  ) async {
    final key = (session, account);
    final previous = _retainedDrafts[key];
    if (previous == null || previous.revision <= draft.revision) {
      _retainedDrafts[key] = draft;
    }
    try {
      await repository.saveDraft(session, account, draft);
      if (identical(_retainedDrafts[key], draft)) {
        _retainedDrafts.remove(key);
        _draftSaveFailures.remove(key);
      }
      if (!_disposed &&
          selected == session &&
          _draftAccount == account &&
          _draftRevision == draft.revision) {
        _draftFailed = false;
        _notify();
      }
    } catch (value) {
      if (identical(_retainedDrafts[key], draft)) _draftSaveFailures.add(key);
      if (!_disposed &&
          selected == session &&
          _draftAccount == account &&
          _draftRevision == draft.revision) {
        _draftFailed = true;
        error = value;
        _notify();
      }
    }
  }

  Future<void> _clearSubmittedDraft(
    SessionSnapshot current,
    int revision,
  ) async {
    final key = (current.session, current.accountIdentity);
    var saved =
        _retainedDrafts[key] ??
        await repository.draft(current.session, current.accountIdentity);
    final retained = _retainedDrafts[key];
    if (retained != null && retained.revision >= saved.revision) {
      saved = retained;
    }
    if (saved.revision != revision) return;
    if (_draftReady &&
        selected == current.session &&
        _draftAccount == current.accountIdentity) {
      if (_draftRevision != revision) return;
      draftText = '';
      attachments = [];
      draftOptions = {};
      ++_draftRevision;
      await flushDraft();
      return;
    }
    await _saveDraftFor(
      current.session,
      current.accountIdentity,
      Draft(text: '', attachments: const [], revision: revision + 1),
    );
  }

  Future<void> send() async {
    final mode = composerSendMode;
    if (mode == null || !canSubmitMode(mode)) return;
    final current = snapshot!, local = stagedAttachments;
    final scope = (current.session, current.accountIdentity);
    final generation = _selectionGeneration;
    final stopRevision = _composerStopRevision;
    var revision = _draftRevision;
    final text = composedText, options = draftOptions;
    final references = fileReferences;
    final files = attachments.map((item) => item.id).toList();
    bool sameDraft() => !_disposed && _attachmentDraftScope == scope;
    bool canContinue() {
      if (!sameDraft() ||
          stopRevision != _composerStopRevision ||
          stoppingMessage ||
          _draftFailed ||
          !foreground ||
          !authenticated ||
          !fresh ||
          !_current(generation, current.session)) {
        return false;
      }
      if (snapshot?.controlToken != current.controlToken) {
        throw StateError(
          'Session state or account changed. Refresh before trying again',
        );
      }
      return !pending.any(
        (operation) =>
            operation.action == 'send' ||
            operation.action == 'upload' && local.isNotEmpty,
      );
    }

    busy = true;
    sendingMessage = true;
    sendingChatAttachments = local.isNotEmpty;
    error = null;
    _notify();
    try {
      if (text.runes.length > 100000) {
        throw StateError('Message including quotes exceeds 100000 characters');
      }
      await flushDraft();
      if (!canContinue()) return;
      for (final file in local) {
        final payload = await file.prepared;
        if (!canContinue()) return;
        if (payload == null) {
          throw StateError('Could not convert the image to JPG');
        }
        uploadingChatAttachment = file;
        _notify();
        final uploaded = await repository.upload(
          current,
          payload.name,
          payload.bytes,
        );
        uploadingChatAttachment = null;
        if (!sameDraft() || !stagedAttachments.contains(file)) return;
        _forgetStagedAttachment(scope, file);
        files.add(uploaded.id);
        attachments = [...attachments, uploaded];
        if (revision == _draftRevision) ++revision;
        ++_draftRevision;
        await flushDraft();
        if (!canContinue()) return;
      }
      final OperationOutcome result;
      if (mode != 'send' || options.keys.any((key) => key != 'mode')) {
        final body = <String, Object?>{
          'text': text,
          'attachments': files,
          'mode': mode,
          'workMode': mode == 'steer' ? null : options['workMode'] ?? 'default',
          'skills': options['skills'] ?? [],
          'references': references,
          'uiLocale': locale == 'zh' ? 'zh-CN' : 'en-US',
        };
        result = (await repository.sessionCommand(
          current,
          repository.newId(),
          SessionCommand.send,
          body,
        )).outcome;
      } else {
        result = await repository.send(
          current,
          repository.newId(),
          text,
          files,
          mode == 'steer',
        );
      }
      // A background transition invalidates read generations, not an acknowledged write.
      if (!sameDraft()) {
        if (result.kind == OutcomeKind.accepted) {
          await _clearSubmittedDraft(current, revision);
        }
        return;
      }
      if (result.kind == OutcomeKind.accepted && _draftRevision == revision) {
        draftText = '';
        attachments = [];
        draftOptions = {};
        ++_draftRevision;
        await flushDraft();
      }
      if (result.kind != OutcomeKind.accepted) error = result.message;
      if (repository.storageWarning case final warning?) notice = warning;
    } catch (value) {
      if (sameDraft()) error = value;
    } finally {
      await _reloadPending(current);
      sendingChatAttachments = false;
      sendingMessage = false;
      uploadingChatAttachment = null;
      busy = false;
      _notify();
      await _resumeAfterWrite(current.session);
    }
  }

  Future<void> stopComposer(SessionSnapshot expected) async {
    final current = snapshot;
    if (!canStopComposer ||
        current == null ||
        current.session != expected.session ||
        current.accountIdentity != expected.accountIdentity ||
        current.controlToken != expected.controlToken) {
      return;
    }
    final generation = _selectionGeneration;
    ++_composerStopRevision;
    stoppingMessage = true;
    error = null;
    _notify();
    try {
      final result = await repository.stop(current, repository.newId());
      if (!_current(generation, current.session)) return;
      if (result.kind != OutcomeKind.accepted) error = result.message;
      await _applySnapshot(
        await repository.snapshot(current.session),
        generation,
      );
    } catch (value) {
      if (_current(generation, current.session)) error = value;
    } finally {
      await _reloadPending(current);
      stoppingMessage = false;
      _notify();
    }
  }

  Future<void> _reloadPending(SessionSnapshot current) async {
    try {
      final values = await repository.pending(
        current.session,
        current.accountIdentity,
      );
      if (!_disposed &&
          selected == current.session &&
          _draftAccount == current.accountIdentity) {
        pending = values;
      }
    } catch (value) {
      if (!_disposed &&
          selected == current.session &&
          _draftAccount == current.accountIdentity) {
        _draftFailed = true;
        error = value;
      }
    }
  }

  Future<void> _resumeAfterWrite(SessionRef session) async {
    if (!_disposed &&
        foreground &&
        authenticated &&
        selected == session &&
        !fresh) {
      await openSession(session);
    }
  }

  Future<void> perform(
    Future<OperationOutcome> Function(SessionSnapshot value, String id) action,
  ) async {
    if (busy || !foreground || !authenticated || !fresh || snapshot == null) {
      return;
    }
    final current = snapshot!, generation = _selectionGeneration;
    busy = true;
    error = null;
    _notify();
    try {
      final result = await action(current, repository.newId());
      if (!_current(generation, current.session)) return;
      if (result.kind != OutcomeKind.accepted) error = result.message;
      await _applySnapshot(
        await repository.snapshot(current.session),
        generation,
      );
    } catch (value) {
      if (_current(generation, current.session)) error = value;
    } finally {
      await _reloadPending(current);
      busy = false;
      _notify();
      await _resumeAfterWrite(current.session);
    }
  }

  Future<void> connectSession() async {
    if (!canConnectSession) return;
    final current = snapshot!, generation = _selectionGeneration;
    final key = (current.session, current.accountIdentity);
    if (!_sessionConnections.add(key)) return;
    error = null;
    _notify();
    try {
      final unresolved = await repository.pending(
        current.session,
        current.accountIdentity,
      );
      if (!_current(generation, current.session) ||
          !foreground ||
          !authenticated) {
        return;
      }
      if (!fresh || snapshot?.accountIdentity != current.accountIdentity) {
        throw StateError(
          'Session state or account changed. Refresh before trying again',
        );
      }
      if (unresolved.any(
        (operation) => const {'resume', 'reconnect'}.contains(operation.action),
      )) {
        throw StateError(
          'Previous submission is unresolved; it was not replayed',
        );
      }
      final result = await repository.resume(current, repository.newId());
      if (!_current(generation, current.session)) return;
      if (result.kind != OutcomeKind.accepted) error = result.message;
      await _applySnapshot(
        await repository.snapshot(current.session),
        generation,
      );
    } catch (value) {
      if (_current(generation, current.session)) error = value;
    } finally {
      await _reloadPending(current);
      _sessionConnections.remove(key);
      _notify();
      if (_current(generation, current.session)) {
        await _resumeAfterWrite(current.session);
      }
    }
  }

  Future<void> refreshPending(SessionSnapshot authority) async {
    if (!foreground ||
        !authenticated ||
        selected != authority.session ||
        snapshot?.accountIdentity != authority.accountIdentity) {
      return;
    }
    await _reloadPending(authority);
    _notify();
  }

  Future<void> markReviewed(
    PendingOperation operation, {
    SessionSnapshot? authority,
  }) async {
    final current = authority ?? snapshot;
    if (current == null || busy) return;
    await repository.markReviewed(
      current.session,
      current.accountIdentity,
      operation.id,
    );
    await _reloadPending(current);
    _notify();
  }

  Future<void> createChat(
    ProjectOption project,
    String title,
    String text, {
    int? expectedConnection,
    bool Function()? reveal,
    Map<String, Object?> options = const {},
  }) async {
    final target = computer;
    if (target == null || busy || !foreground || !authenticated) return;
    if ((expectedConnection != null &&
            expectedConnection != _connectionGeneration) ||
        project.provider != provider ||
        project.entry != entry) {
      reportError('Connection changed; reopen the new chat dialog');
      return;
    }
    final generation = _connectionGeneration, selection = _selectionGeneration;
    busy = true;
    _notify();
    try {
      final result = options.isNotEmpty
          ? await repository.createWithOptions(
              target,
              project,
              title,
              text,
              repository.newId(),
              options,
            )
          : await repository.create(
              target,
              project,
              title,
              text,
              repository.newId(),
            );
      if (_disposed || generation != _connectionGeneration || !foreground) {
        return;
      }
      if (result.kind != OutcomeKind.accepted) {
        error = result.message;
        return;
      }
      archived = false;
      await refreshSessions();
      busy = false;
      if (selection == _selectionGeneration && (reveal?.call() ?? true)) {
        if (result.createdSession case final session?) {
          await openSession(session);
        }
      }
    } catch (value) {
      if (computer?.id == target.id) error = value;
    } finally {
      await refreshPendingCreations();
      busy = false;
      _notify();
    }
  }

  Future<void> refreshPendingCreations() async {
    final target = computer;
    if (target == null) return;
    final generation = _connectionGeneration;
    final previousError = _creationReadErrorRevision;
    try {
      final values = await repository.pendingCreations(target);
      if (!_disposed && generation == _connectionGeneration) {
        pendingCreations = values;
        _clearRecoveredReadError(previousError);
        if (_creationReadErrorRevision == previousError) {
          _creationReadErrorRevision = null;
        }
        _notify();
      }
    } catch (value) {
      if (generation == _connectionGeneration) {
        error = value;
        _creationReadErrorRevision = _errorRevision;
        _notify();
      }
    }
  }

  Future<void> reviewCreation(Computer target, PendingCreation value) async {
    await repository.reviewCreation(
      target,
      value.operation.id,
      value.accountIdentity,
    );
    await refreshPendingCreations();
    _notify();
  }
}
