import '../design/viewport_panel_anchor.dart';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../../data/chat_attachment_preparation.dart';
import '../../data/composer_preferences.dart';
import '../../data/chat_quota.dart';
import '../../l10n/strings.dart';
import '../dialogs.dart';

import 'dart:typed_data';
import 'dart:async';

import 'package:file_picker/file_picker.dart';

import '../attachment_preview.dart';
import '../chat_photo_editor.dart';
import '../message_card.dart';
import '../activity_summary.dart';
import '../business/appearance_settings.dart';
import '../provider_name.dart';
import '../design/bridge_mark.dart';
import '../business/session_actions.dart';
import '../business/common.dart';
import '../business/approval_page.dart';
import '../business/workspace_tools.dart';
import '../business/files_panel.dart';
import '../business/message_content.dart';
import '../business/tasks_panel.dart';
import '../business/git_panel.dart';
import '../business/skill_picker.dart';
import '../business/session_permissions.dart';
import '../business/session_controls.dart';
import '../design/selection_controls.dart';
import '../business/context_usage.dart';
import '../business/composer_toolbar.dart';
import '../business/composer_quotes.dart';

import 'dart:convert';

import '../business/chat_quota.dart';
import '../business/offline_outbox.dart';
import '../business/offline_status.dart';
import '../business/archived_attachment.dart';
import '../business/turn_completion.dart';
import 'chat_transcript.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.model,
    required this.strings,
    required this.showBack,
  });
  final BridgeViewModel model;
  final Strings strings;
  final bool showBack;
  @override
  State<ChatPage> createState() => ChatPageState();
}

class ChatPageState extends State<ChatPage> {
  final _gitPanel = GlobalKey<GitPanelState>();
  final _agentsPanel = GlobalKey<TasksPanelState>();
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _workspaceScroll = ScrollController();
  (int, SessionRef?, String?, String?)? _transcriptScope;
  final _replyBodies = <(String, String), String>{};
  final _failedReplies = <(String, String)>{};
  int? _replyConnection;
  Object? _readingReply;
  SessionBusiness? _workspaceScope;
  WorkspaceTool? _activeTool;
  final _fileTabs = <String, (String, Widget)>{};
  final _sideTabs = <SessionRef, String>{};
  final _sideAccounts = <SessionRef, String>{};
  String? _activeFile;
  SessionRef? _returningParent;
  bool _preferSplit = false;
  final _workspaceTabs = <WorkspaceTool>{};
  final _mountedTools = <WorkspaceTool>{};
  String _terminalState = 'connecting';
  final _toolKeys = {
    for (final tool in WorkspaceTool.values) tool: GlobalKey(),
  };
  bool _choosingTool = false, _chatVisible = true;
  late final SessionRef? Function() _activityVisibility;
  bool _pickingAttachment = false, _composerCollapsed = false;
  final _expandedTurns = <(String, String?)>{};
  Key? _processReadingAnchor;
  Set<(String, String?)> _foldableTurns = {};
  (bool, String)? _turnLayout;
  bool _selectingMessage = false;
  String? _dismissedNotice;
  ({SessionSnapshot target, String name, bool image})? _pendingAttachment;
  @override
  void initState() {
    super.initState();
    _activityVisibility = () =>
        mounted &&
            TickerMode.valuesOf(context).enabled &&
            ModalRoute.of(context)?.isCurrent != false &&
            _chatVisible
        ? widget.model.selected
        : null;
    widget.model.visibleActivitySession = _activityVisibility;
  }

  @override
  void dispose() {
    if (identical(widget.model.visibleActivitySession, _activityVisibility)) {
      widget.model.visibleActivitySession = null;
    }
    _input.dispose();
    _inputFocus.dispose();
    _workspaceScroll.dispose();
    _workspaceScope?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => ChatAppearanceScope(
      appearance: ChatAppearanceScope.of(context)
          .forWidth(constraints.maxWidth),
      child: Builder(builder: (context) => _buildContent(context, constraints)),
    ),
  );

  ChatMessage _replyForDisplay(ChatMessage message, SessionSnapshot snapshot) {
    final model = widget.model;
    if (!message.truncated ||
        message.role != 'assistant' ||
        !model.fresh ||
        model.isReadingOffline) {
      return message;
    }
    final metadata = jsonObject(message.metadata),
        version = metadata['version'];
    if (version is! String ||
        version.isEmpty ||
        metadata['phase'] == 'commentary' ||
        metadata['turnStatus'] == 'inProgress' ||
        metadata['fileSummary'] != null ||
        metadata['bridgeSync'] != true &&
            snapshot.session.provider != Provider.codex) {
      return message;
    }
    final key = (message.id, version);
    final body = _replyBodies[key];
    if (body != null) {
      return ChatMessage(
        id: message.id,
        role: message.role,
        title: message.title,
        text: body,
        output: '',
        truncated: false,
        attachments: message.attachments,
        metadata: message.metadata,
      );
    }
    if (_readingReply != null ||
        _failedReplies.contains(key) ||
        !_chatVisible ||
        !model.chatVisible ||
        !model.foreground ||
        _selectingMessage ||
        !model.authenticated ||
        model.selected != snapshot.session ||
        snapshot.accountIdentity.isEmpty) {
      return message;
    }
    final request = _readingReply = Object();
    final scope = SessionBusiness(model, snapshot),
        epoch = model.historyEpoch,
        selection = model.selectionGeneration;
    bool active() =>
        mounted &&
        request == _readingReply &&
        scope.current &&
        model.fresh &&
        !model.isReadingOffline &&
        !_selectingMessage &&
        model.chatVisible &&
        _chatVisible &&
        model.selected == snapshot.session &&
        model.selectionGeneration == selection &&
        model.historyEpoch == epoch &&
        model.snapshot?.accountIdentity == snapshot.accountIdentity;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!active()) return;
        final text = await fullMessageText(
          scope,
          message,
          epoch,
          active: active,
        );
        if (!active()) return;
        if (text.isEmpty && message.text.isNotEmpty) {
          throw StateError('Empty reply');
        }
        _replyBodies[key] = text;
        while (_replyBodies.length > 24 ||
            _replyBodies.values.fold<int>(
                  0,
                  (total, value) => total + value.length,
                ) >
                2 * 1024 * 1024) {
          final oldest = _replyBodies.keys.first;
          _replyBodies.remove(oldest);
          _failedReplies.add(oldest);
        }
      } catch (_) {
        if (active()) _failedReplies.add(key);
      } finally {
        scope.dispose();
        if (mounted && _readingReply == request) {
          setState(() => _readingReply = null);
        }
      }
    });
    return message;
  }

  void _updateWorkspace(SessionSnapshot? snapshot) {
    final scope = _workspaceScope;
    final model = widget.model;
    if (scope?.current == true &&
        model.selected != null &&
        (_sideTabs.containsKey(model.selected) ||
            _returningParent == model.selected && snapshot == null) &&
        (snapshot == null ||
            !_sideAccounts.containsKey(snapshot.session) ||
            _sideAccounts[snapshot.session] == snapshot.accountIdentity)) {
      if (snapshot != null) {
        _sideAccounts[snapshot.session] = snapshot.accountIdentity;
      }
      return;
    }
    if (snapshot?.session == _returningParent) _returningParent = null;
    if (snapshot == null ||
        scope?.session != snapshot.session ||
        scope?.snapshot.accountIdentity != snapshot.accountIdentity ||
        scope?.connection != model.connectionGeneration) {
      scope?.dispose();
      _workspaceScope = snapshot == null
          ? null
          : SessionBusiness(model, snapshot);
      _activeTool = null;
      _activeFile = null;
      _fileTabs.clear();
      _sideTabs.clear();
      _sideAccounts.clear();
      _returningParent = null;
      _mountedTools.clear();
      _terminalState = 'connecting';
      _workspaceTabs.clear();
      if (snapshot != null) {
        final saved = jsonObject(
          model.presentation['chatToolTabs'],
        )[model.viewKey(snapshot)];
        if (saved is List) {
          for (final name in saved) {
            final tool = WorkspaceTool.values
                .where((tool) => tool.name == name)
                .firstOrNull;
            if (tool != null) _workspaceTabs.add(tool);
          }
        }
      }
    } else if (scope != null) {
      scope.snapshot = snapshot;
    }
  }

  void _rememberWorkspaceTabs(SessionBusiness scope) {
    widget.model.rememberView(
      'chatToolTabs',
      widget.model.viewKey(scope.snapshot),
      _workspaceTabs.map((tool) => tool.name).toList(),
    );
  }

  Future<void> _chooseTool(SessionBusiness scope, ChatLayout layout) async {
    if (_choosingTool || !scope.current) return;
    final generation = widget.model.selectionGeneration;
    _choosingTool = true;
    try {
      final tool = await chooseWorkspaceTool(context, scope, layout: layout);
      if (tool == null ||
          !mounted ||
          _workspaceScope != scope ||
          generation != widget.model.selectionGeneration ||
          !scope.current ||
          !tool.available(scope)) {
        return;
      }
      if (_workspaceTabs.add(tool)) _rememberWorkspaceTabs(scope);
      _selectTool(tool);
    } finally {
      _choosingTool = false;
    }
  }

  void _selectTool(WorkspaceTool? tool) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _activeTool = tool;
      _activeFile = null;
      if (tool != null) _mountedTools.add(tool);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _workspaceScroll.hasClients) _workspaceScroll.jumpTo(0);
    });
  }

  bool backFromWorkspace() {
    if (_activeTool == WorkspaceTool.subagents &&
        _agentsPanel.currentState?.closeDetail() == true) {
      return true;
    }
    if (_activeTool == WorkspaceTool.git &&
        _gitPanel.currentState?.closeDetail() == true) {
      return true;
    }
    if (_activeFile != null) {
      _selectTool(
        _workspaceTabs.contains(WorkspaceTool.files)
            ? WorkspaceTool.files
            : null,
      );
      return true;
    }
    if (_activeTool == null && _sideTabs.containsKey(widget.model.selected)) {
      unawaited(_selectParent());
      return true;
    }
    if (_activeTool == null) return false;
    _selectTool(null);
    return true;
  }

  Future<void> _selectParent() async {
    final scope = _workspaceScope;
    final model = widget.model;
    if (scope == null || !scope.current) {
      await model.backToSessions();
      return;
    }
    _selectTool(null);
    if (model.selected == scope.session) return;
    _returningParent = scope.session;
    await model.openSession(scope.session, returning: true);
    if (_returningParent == scope.session) _returningParent = null;
  }

  Future<void> _openSide(
    SessionBusiness scope,
    SessionRef target,
    String title,
  ) async {
    final model = widget.model;
    if (!scope.current ||
        _workspaceScope != scope ||
        model.busy ||
        target.environment != scope.session.environment) {
      return;
    }
    try {
      await scope.verify();
      if (!mounted ||
          !scope.current ||
          _workspaceScope != scope ||
          model.busy) {
        return;
      }
      setState(() {
        _sideTabs[target] = title;
      });
      _selectTool(null);
      if (model.selected != target) {
        await model.openSession(target, activate: true);
      }
    } catch (error) {
      if (mounted) showFailure(context, error);
    }
  }

  void _closeTool(SessionBusiness scope, WorkspaceTool tool) {
    if (_activeTool == tool) _selectTool(null);
    setState(() {
      _workspaceTabs.remove(tool);
      _mountedTools.remove(tool);
      if (tool == WorkspaceTool.terminal) _terminalState = 'connecting';
    });
    _rememberWorkspaceTabs(scope);
  }

  Widget _buildContent(BuildContext context, BoxConstraints constraints) {
    final model = widget.model,
        s = widget.strings,
        current = widget.model.snapshot;
    final preview = model.chatPreview;
    final session = model.selected;
    _updateWorkspace(
      model.authenticated && model.foreground && current?.session == session
          ? current
          : null,
    );
    final scope = _workspaceScope;
    final tools = [
      if (scope != null)
        for (final tool in _workspaceTabs)
          if (tool.available(scope)) tool,
    ];
    if (!tools.contains(_activeTool)) _activeTool = null;
    _mountedTools.retainAll(tools);
    final activeTool = _activeTool;
    final splitEligible = constraints.maxWidth >= 720;
    final split =
        (activeTool != null || _activeFile != null) &&
        splitEligible &&
        _preferSplit;
    final chatVisible = activeTool == null && _activeFile == null || split;
    _chatVisible = chatVisible;
    final syncing = current == null && model.loadingHistory;
    final colors = Theme.of(context).colorScheme;
    final viewport = MediaQuery.of(context);
    final compactInput = constraints.maxHeight < 500;
    final compactLandscape =
        compactInput && viewport.size.width > viewport.size.height;
    final preferences = model.composerPreferences;
    final composerMode = model.composerSendMode;
    final localCompose = model.offlineComposer || model.isReadingOffline;
    final composerPlaceholder = localCompose
        ? model.offlineComposer
              ? words(
                  context,
                  '离线撰写，联网后发送',
                  'Write offline, send when connected',
                )
              : words(context, '离线撰写草稿', 'Write an offline draft')
        : composerMode == 'queue'
        ? words(context, '完成后发送 · 输入 / 查看指令', 'Send when done · / commands')
        : words(context, '继续这条聊天 · 输入 / 查看指令', 'Continue chat · / commands');
    final controls = _composerControls(context, current, composerPlaceholder);
    final transcriptScope = (
      model.selectionGeneration,
      session,
      current?.accountIdentity ?? preview?.account,
      current?.history.epoch ?? preview?.epoch,
    );
    if (_transcriptScope != transcriptScope ||
        _replyConnection != model.connectionGeneration ||
        !model.authenticated) {
      _replyConnection = model.connectionGeneration;
      _readingReply = null;
      _replyBodies.clear();
      _failedReplies.clear();
    }
    if (_transcriptScope != transcriptScope) {
      _transcriptScope = transcriptScope;
      _expandedTurns.clear();
      _foldableTurns = {};
      _selectingMessage = false;
      _dismissedNotice = null;
    }
    final notice = model.notice;
    if (notice != _dismissedNotice) _dismissedNotice = null;
    final offline = model.isReadingOffline;
    final archiveKeys = model.archivedHistoryKeys;
    final messages = preview?.messages ?? model.transcriptMessages;
    final appearance = ChatAppearanceScope.of(context);
    final layout = appearance.layout;
    final turns = TurnCompletion.project(messages);
    final foldableTurns = turns
        .where((turn) => turn.canCollapse(layout.processDefault))
        .map((turn) => turn.identity)
        .toSet();
    final turnLayout = (layout.narrow, layout.processDefault);
    if (_turnLayout != turnLayout) {
      _turnLayout = turnLayout;
      _foldableTurns = {};
      if (!_selectingMessage && model.transcriptFollowing) {
        _expandedTurns.clear();
      }
    }
    if (_selectingMessage ||
        !model.transcriptFollowing ||
        layout.processDefault == 'open') {
      final newlyVisible = foldableTurns.difference(_foldableTurns);
      _expandedTurns.addAll(newlyVisible);
      if (layout.processDefault == 'open' &&
          newlyVisible.isNotEmpty &&
          preview == null &&
          model.fresh) {
        final generation = model.selectionGeneration;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              generation != model.selectionGeneration ||
              !model.fresh ||
              _turnLayout != turnLayout) {
            return;
          }
          for (final identity in newlyVisible.where(_expandedTurns.contains)) {
            model.setProcessTurnExpanded(identity.$1, true);
          }
        });
      }
    }
    _expandedTurns.retainAll(foldableTurns);
    _foldableTurns = foldableTurns;
    final hidden = {
      for (final turn in turns)
        if (turn.canCollapse(layout.processDefault) &&
            !_expandedTurns.contains(turn.identity))
          ...turn.process,
    };
    final before = <String, TurnCompletion>{},
        after = <String, TurnCompletion>{};
    final turnOutcomes = <String, String>{
      for (final turn in turns) ?turn.outcomeAnchor: ?turn.outcome,
    };
    for (final turn in turns) {
      final anchor = messages
          .where((message) {
            if (turn.insertBefore) return turn.process.contains(message.id);
            return message.id == turn.anchor;
          })
          .where(
            (message) =>
                appearance.visible(message.role, jsonObject(message.metadata)),
          )
          .firstOrNull;
      final key = anchor?.id ?? turn.answer;
      if (key != null) (turn.insertBefore ? before : after)[key] = turn;
    }
    final messageRows = groupTranscriptRows(
      messages,
      appearance,
      groupActivities: false,
    );
    final transcript =
        <
          ({
            TranscriptRow? message,
            TurnCompletion? turn,
            String? outcome,
            Key key,
          })
        >[
          for (final row in messageRows) ...[
            for (final message in row.messages)
              if (before[message.id] case final turn?)
                (
                  message: null,
                  turn: turn,
                  outcome: null,
                  key: ValueKey(('turn', turn.id)),
                ),
            if (!hidden.contains(row.messages.first.id))
              (
                message: row,
                turn: null,
                outcome: null,
                key: ValueKey(row.messages.first.id),
              ),
            for (final message in row.messages)
              if (after[message.id] case final turn?)
                (
                  message: null,
                  turn: turn,
                  outcome: null,
                  key: ValueKey(('turn', turn.id)),
                ),
            for (final message in row.messages)
              if (turnOutcomes[message.id] case final text?)
                (
                  message: null,
                  turn: null,
                  outcome: text,
                  key: ValueKey(('turn-outcome', message.id)),
                ),
          ],
        ];
    final running =
        model.foreground &&
        model.authenticated &&
        model.fresh &&
        current?.connected == true &&
        current?.running == true &&
        current!.approvals.isEmpty;
    final approvals = preview == null && current?.session == session
        ? current?.approvals ?? const <ApprovalRequest>[]
        : const <ApprovalRequest>[];
    final latest = messageRows.lastOrNull;
    final activeRetry =
        running &&
        latest?.reconnect != null &&
        latest!.belongsToRunningTurn(current);
    final nativeRunning = turns.any((turn) => turn.status == 'inProgress');
    final rawState = jsonObject(current?.metadata);
    final chatState = rawState['session'] is Map
        ? jsonObject(rawState['session'])
        : rawState;
    final activeTurn = textValue(
      chatState['activeTurnId'] ?? chatState['turnId'],
    );
    final rowKeys = transcript.map((row) => row.key).toList();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) model.acknowledgeVisibleActivity();
    });
    if (_input.text != model.draftText) {
      _input.value = TextEditingValue(
        text: model.draftText,
        selection: TextSelection.collapsed(offset: model.draftText.length),
      );
    }
    if (session == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(40),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(width: 64, height: 64, child: const BridgeMark()),
              const SizedBox(height: 24),
              Text(
                s.t('Choose a conversation'),
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 12),
              Text(
                s.t(
                  'Continue without changing its original execution environment.',
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }
    final compactHead = constraints.maxWidth <= 720;
    final menuGutter = compactHead ? 52.0 : 64.0;
    final showWorkspaceBar =
        (layout.workspaceMode == 'pinned' &&
            (!compactLandscape ||
                layout.values['workspaceMode'] == 'pinned')) ||
        tools.isNotEmpty ||
        _fileTabs.isNotEmpty ||
        _sideTabs.isNotEmpty;
    final newTab = IconButton(
      tooltip: words(context, '新标签页', 'New tab'),
      onPressed: scope == null ? null : () => _chooseTool(scope, layout),
      icon: const Icon(Icons.add),
    );
    final connected = model.fresh && current?.connected == true;
    final statusText = !model.fresh && !syncing && !model.connectingSession
        ? words(context, '离线', 'Offline')
        : !connected
        ? syncing
              ? words(context, '读取历史中', 'Loading history')
              : model.connectingSession
              ? words(context, '正在恢复会话…', 'Resuming conversation…')
              : words(context, '历史记录', 'Saved history')
        : current!.approvals.isNotEmpty ||
              jsonRows(chatState['requests']).isNotEmpty
        ? words(context, '等待回应', 'Waiting for your reply')
        : current.running
        ? words(context, '运行中', 'Running')
        : words(context, '已连接', 'Connected');
    final header = ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            key: const Key('chat-header'),
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  compactHead ? 8 : 4,
                  4,
                  menuGutter + (showWorkspaceBar ? 0 : 44),
                  4,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    spacing: 6,
                    children: [
                      if (widget.showBack)
                        IconButton(
                          key: const Key('chat-back'),
                          onPressed: () {
                            if (!backFromWorkspace()) model.backToSessions();
                          },
                          tooltip: chatVisible
                              ? s.t('Back to conversations')
                              : words(context, '返回聊天', 'Back to chat'),
                          style: IconButton.styleFrom(
                            fixedSize: Size(
                              compactHead ? 40 : 36,
                              compactHead ? 48 : 40,
                            ),
                            minimumSize: Size.zero,
                            padding: EdgeInsets.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            foregroundColor: colors.onSurfaceVariant,
                          ),
                          icon: const Icon(
                            CupertinoIcons.chevron_back,
                            size: 20,
                          ),
                        ),
                      Image.asset(
                        'assets/client-icons/${session.provider.name}.png',
                        key: const Key('chat-client-icon'),
                        width: compactHead ? 20 : 23,
                        height: compactHead ? 20 : 23,
                        errorBuilder: (_, _, _) =>
                            Icon(Icons.apps, size: compactHead ? 20 : 23),
                      ),
                      Expanded(
                        child: Builder(
                          builder: (anchorContext) => InkWell(
                            key: const Key('chat-session-menu'),
                            onTap: current == null || model.busy
                                ? null
                                : () => sessionActions(
                                    context,
                                    model,
                                    session,
                                    anchorContext: anchorContext,
                                  ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 48),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  current?.title ??
                                      preview?.title ??
                                      model.sessions
                                          .where(
                                            (row) => row.session == session,
                                          )
                                          .firstOrNull
                                          ?.title ??
                                      s.t('Reading history…'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    height: 1.6,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Semantics(
                        liveRegion: true,
                        child: Container(
                          key: const Key('chat-connection-status'),
                          constraints: const BoxConstraints(
                            minHeight: 24,
                            maxWidth: 92,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color:
                                connected ||
                                    offline ||
                                    syncing ||
                                    model.connectingSession
                                ? colors.primaryContainer
                                : colors.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Text(
                            statusText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              height: 1.4,
                              color:
                                  connected ||
                                      offline ||
                                      syncing ||
                                      model.connectingSession
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (!showWorkspaceBar)
                Positioned(
                  right: menuGutter,
                  top: 4,
                  bottom: 4,
                  width: 44,
                  child: newTab,
                ),
              if (chatVisible)
                Positioned(
                  right: menuGutter - 44,
                  top: 4,
                  bottom: 4,
                  width: 44,
                  child: IconButton(
                    tooltip: words(context, '聊天工具', 'Chat tools'),
                    icon: const Icon(Icons.more_horiz),
                    onPressed: current == null || model.busy
                        ? null
                        : () => sessionActions(context, model, session),
                  ),
                ),
              const Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Divider(height: 1),
              ),
            ],
          ),
          if (showWorkspaceBar) ...[
            SizedBox(
              height: MediaQuery.sizeOf(context).width <= 720 ? 50 : 52,
              child: Row(
                children: [
                  SizedBox(
                    width: MediaQuery.sizeOf(context).width <= 720 ? 10 : 16,
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      controller: _workspaceScroll,
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Row(
                        spacing: 4,
                        children: [
                          _chatTab(
                            words(context, '聊天', 'Chats'),
                            chatVisible && !(_sideTabs.containsKey(session)),
                            _selectParent,
                          ),
                          if (scope != null)
                            for (final tool in tools)
                              _workspaceTab(context, scope, tool),
                          for (final entry in _sideTabs.entries)
                            _extraTab(
                              context,
                              title: entry.value,
                              selected: chatVisible && session == entry.key,
                              open: () {
                                if (scope != null) {
                                  _openSide(scope, entry.key, entry.value);
                                }
                              },
                              close: () async {
                                if (model.selected == entry.key) {
                                  await _selectParent();
                                }
                                if (mounted && model.selected != entry.key) {
                                  setState(() => _sideTabs.remove(entry.key));
                                }
                              },
                            ),
                          for (final entry in _fileTabs.entries)
                            _extraTab(
                              context,
                              title: entry.value.$1,
                              selected: _activeFile == entry.key,
                              open: () => setState(() {
                                _activeTool = null;
                                _activeFile = entry.key;
                              }),
                              close: () => setState(() {
                                _fileTabs.remove(entry.key);
                                if (_activeFile == entry.key) {
                                  _activeFile = null;
                                  _activeTool = WorkspaceTool.files;
                                }
                              }),
                            ),
                        ],
                      ),
                    ),
                  ),
                  newTab,
                  if (splitEligible)
                    IconButton(
                      tooltip: split
                          ? words(context, '退出分屏', 'Exit split view')
                          : words(context, '在右侧分屏', 'Open in split view'),
                      onPressed: scope == null
                          ? null
                          : () {
                              setState(() => _preferSplit = !_preferSplit);
                              if (_preferSplit &&
                                  _activeTool == null &&
                                  _activeFile == null &&
                                  _workspaceTabs.isNotEmpty) {
                                _selectTool(_workspaceTabs.last);
                              }
                            },
                      icon: const Icon(Icons.vertical_split_outlined, size: 19),
                    ),
                  const SizedBox(width: 10),
                ],
              ),
            ),
            const Divider(height: 1),
          ],
        ],
      ),
    );
    final headerHeight =
        (showWorkspaceBar
            ? (viewport.size.width <= 720 ? 107.0 : 109.0)
            : 56.0) +
        (viewport.textScaler.scale(17) - 17).clamp(0, 24);
    final composerInset = split
        ? 16.0
        : constraints.maxWidth <= 720
        ? 14.0
        : ((constraints.maxWidth - 760) / 2).clamp(24.0, double.infinity);
    final chat = Scaffold(
      primary: false,
      resizeToAvoidBottomInset: true,
      extendBody: false,
      extendBodyBehindAppBar: false,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      bottomNavigationBar: !chatVisible
          ? null
          : ViewportPanelAnchor(
              child: SafeArea(
                top: false,
                minimum: EdgeInsets.fromLTRB(
                  composerInset,
                  compactLandscape ? 4 : 8,
                  composerInset,
                  compactLandscape ? 4 : 8,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    borderRadius: BorderRadius.circular(21),
                    border: Border.all(color: colors.outlineVariant),
                  ),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: compactLandscape ? 2 : 7,
                    ),
                    child: LayoutBuilder(
                      builder: (context, composerBounds) => Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Flexible(
                            child: SingleChildScrollView(
                              primary: false,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (model.connectingSession)
                                    Padding(
                                      padding: const EdgeInsets.all(8),
                                      child: Row(
                                        key: const Key('session-connecting'),
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          const SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              s.t('Connecting to session…'),
                                              textAlign: TextAlign.center,
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  else if (current?.connected == false &&
                                      current?.capabilities.resume == true &&
                                      !model.hasPendingSessionConnection)
                                    Padding(
                                      padding: const EdgeInsets.all(8),
                                      child: OutlinedButton.icon(
                                        key: const Key(
                                          'retry-session-connection',
                                        ),
                                        onPressed: model.canConnectSession
                                            ? model.connectSession
                                            : null,
                                        icon: const Icon(Icons.refresh),
                                        label: Text(s.t('Retry connection')),
                                      ),
                                    ),
                                  if (model.pending.isNotEmpty)
                                    Container(
                                      color: colors.secondaryContainer,
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        8,
                                        8,
                                        8,
                                      ),
                                      child: Row(
                                        children: [
                                          const Icon(
                                            Icons.help_outline,
                                            size: 18,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              s.t('Pending verification'),
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                          TextButton(
                                            onPressed:
                                                model.pending.any(
                                                  (operation) =>
                                                      operation.action !=
                                                      'send',
                                                )
                                                ? () => _pending(context)
                                                : () => _withScope(
                                                    (scope) =>
                                                        openMessageManagement(
                                                          context,
                                                          scope,
                                                        ),
                                                  ),
                                            child: Text(
                                              model.pending.any(
                                                    (operation) =>
                                                        operation.action !=
                                                        'send',
                                                  )
                                                  ? s.t('Check on the computer')
                                                  : words(
                                                      context,
                                                      '消息管理',
                                                      'Message management',
                                                    ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  if (current != null &&
                                      model.offlineMessages.isNotEmpty)
                                    OfflineOutbox(
                                      model: model,
                                      snapshot: current,
                                    ),
                                  ComposerToolbar(
                                    preferences: preferences,
                                    controls: controls,
                                    collapsed: _composerCollapsed,
                                  ),
                                  if (!_composerCollapsed)
                                    ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxHeight: constraints.maxHeight * .23,
                                      ),
                                      child: SingleChildScrollView(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            _attachmentStrip(),
                                            if (model.quotes.isNotEmpty)
                                              ConstrainedBox(
                                                constraints:
                                                    const BoxConstraints(
                                                      maxHeight: 160,
                                                    ),
                                                child: SingleChildScrollView(
                                                  child: Padding(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          vertical: 6,
                                                        ),
                                                    child: Wrap(
                                                      spacing: 6,
                                                      runSpacing: 6,
                                                      children: [
                                                        for (final (
                                                              index,
                                                              quote,
                                                            )
                                                            in model
                                                                .quotes
                                                                .indexed)
                                                          ComposerQuote(
                                                            key: ValueKey((
                                                              index,
                                                              jsonEncode(quote),
                                                            )),
                                                            quote: quote,
                                                            remove:
                                                                model.busy ||
                                                                    !model
                                                                        .draftEditable
                                                                ? null
                                                                : () {
                                                                    final values =
                                                                        model
                                                                            .quotes;
                                                                    if (index >=
                                                                            values.length ||
                                                                        jsonEncode(
                                                                              values[index],
                                                                            ) !=
                                                                            jsonEncode(
                                                                              quote,
                                                                            )) {
                                                                      return;
                                                                    }
                                                                    values
                                                                        .removeAt(
                                                                          index,
                                                                        );
                                                                    model.setDraftOption(
                                                                      'quotes',
                                                                      values,
                                                                    );
                                                                  },
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            if (model.fileReferences.isNotEmpty)
                                              ConstrainedBox(
                                                constraints: BoxConstraints(
                                                  maxHeight:
                                                      MediaQuery.viewInsetsOf(
                                                            context,
                                                          ).bottom >
                                                          0
                                                      ? 44
                                                      : 76,
                                                ),
                                                child: SingleChildScrollView(
                                                  scrollDirection:
                                                      Axis.horizontal,
                                                  child: Row(
                                                    children: [
                                                      for (final ref
                                                          in model
                                                              .fileReferences)
                                                        Padding(
                                                          padding:
                                                              const EdgeInsets.only(
                                                                right: 6,
                                                              ),
                                                          child: InputChip(
                                                            label: Text(
                                                              textValue(
                                                                ref['path'],
                                                              ),
                                                            ),
                                                            onDeleted: () => model
                                                                .setDraftOption(
                                                                  'references',
                                                                  model
                                                                      .fileReferences
                                                                      .where(
                                                                        (r) =>
                                                                            r['path'] !=
                                                                            ref['path'],
                                                                      )
                                                                      .toList(),
                                                                ),
                                                          ),
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          if (!_composerCollapsed)
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight: composerBounds.maxHeight,
                              ),
                              child: SingleChildScrollView(
                                primary: false,
                                reverse: true,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    TextField(
                                      key: const Key('composer'),
                                      controller: _input,
                                      focusNode: _inputFocus,
                                      minLines: 1,
                                      maxLines: compactInput
                                          ? (viewport.textScaler.scale(16) > 24
                                                ? 1
                                                : 2)
                                          : 5,
                                      maxLength: 100000,
                                      enabled: model.draftEditable,
                                      readOnly: model.storingOfflineMessage,
                                      onChanged: model.editDraft,
                                      style: const TextStyle(
                                        fontSize: 16,
                                        height: 1.6,
                                      ),
                                      decoration: InputDecoration(
                                        hintText: composerPlaceholder,
                                        hintStyle: const TextStyle(
                                          color: Color(0xffa9a9a9),
                                          fontSize: 16,
                                          height: 1.6,
                                          fontWeight: FontWeight.w400,
                                        ),
                                        counterText: '',
                                        isDense: true,
                                        constraints: BoxConstraints(
                                          minHeight: compactLandscape ? 44 : 60,
                                        ),
                                        filled: false,
                                        contentPadding: EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: compactLandscape ? 6 : 16,
                                        ),
                                        border: InputBorder.none,
                                        enabledBorder: InputBorder.none,
                                        focusedBorder: InputBorder.none,
                                      ),
                                    ),
                                    ComposerToolbar(
                                      bottom: true,
                                      preferences: preferences,
                                      controls: controls,
                                      submit: _submitComposer(context, current),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          Column(
            children: [
              if (offline)
                OfflineStatusNotice(
                  key: const Key('chat-offline-status'),
                  editable: model.draftEditable,
                  syncedAt: model.archivedHistoryTime,
                  reconnect: model.refreshingSessionHistory || model.busy
                      ? null
                      : model.refreshSessionHistory,
                )
              else if (notice != null && _dismissedNotice == null)
                ColoredBox(
                  key: const Key('chat-status-notice'),
                  color: colors.surfaceContainerLow,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 14, right: 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            s.notice(notice),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                        IconButton(
                          tooltip: words(context, '关闭提示', 'Dismiss notice'),
                          onPressed: () =>
                              setState(() => _dismissedNotice = notice),
                          icon: const Icon(Icons.close, size: 16),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: current == null && !syncing
                    ? Center(
                        child: OutlinedButton.icon(
                          onPressed: model.authenticated && !model.busy
                              ? () => model.openSession(session)
                              : null,
                          icon: const Icon(Icons.refresh),
                          label: Text(s.t('Retry')),
                        ),
                      )
                    : ChatTranscript(
                        split: split,
                        headerHeight: headerHeight,
                        key: ValueKey(transcriptScope),
                        onFollowingChanged: model.setTranscriptFollowing,
                        following: model.transcriptFollowing,
                        readingAnchor: _processReadingAnchor,
                        rowKeys: [
                          ...rowKeys,
                          for (final request in approvals)
                            ValueKey(('approval', request.wireId)),
                        ],
                        onSelectionChanged: (selected) => _selectingMessage =
                            selected?.plainText.isNotEmpty == true,
                        onOlderEdge: model.canLoadOlder
                            ? () {
                                if (model.selectionGeneration ==
                                        transcriptScope.$1 &&
                                    _chatVisible) {
                                  model.loadOlder();
                                }
                              }
                            : null,
                        oldest: Column(
                          children: [
                            if (!model.fresh &&
                                !model.loadingHistory &&
                                !offline)
                              Padding(
                                padding: const EdgeInsets.all(12),
                                child: Text(
                                  s.t(
                                    'History is not live control state. Refresh before taking action.',
                                  ),
                                  style: TextStyle(
                                    color: colors.secondary,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            if ((model.visibleHasMoreHistory ||
                                    model.loadingHistory) &&
                                preview == null)
                              SizedBox(
                                height: 28,
                                child: model.loadingHistory
                                    ? Center(
                                        child: SizedBox.square(
                                          dimension: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            semanticsLabel: s.t(
                                              'Reading history…',
                                            ),
                                          ),
                                        ),
                                      )
                                    : null,
                              )
                            else
                              const SizedBox(height: 8),
                          ],
                        ),
                        newest: model.fresh && approvals.isNotEmpty
                            ? Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 16,
                                ),
                                child: Semantics(
                                  liveRegion: true,
                                  child: Text(
                                    words(
                                      context,
                                      '${providerName(session.provider)} 等待你的确认',
                                      '${providerName(session.provider)} Waiting for your confirmation',
                                    ),
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 14 / 12,
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              )
                            : running && !activeRetry
                            ? Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 16,
                                ),
                                child: WorkActivityLabel(
                                  running: !nativeRunning,
                                  dot: true,
                                  label: words(
                                    context,
                                    '${providerName(session.provider)} 正在工作…',
                                    '${providerName(session.provider)} Working…',
                                  ),
                                ),
                              )
                            : null,
                        rowBuilder: (context, index) {
                          if (index >= transcript.length) {
                            final request =
                                approvals[index - transcript.length];
                            return ApprovalPage(
                              key: ValueKey(('approval', request.wireId)),
                              model: model,
                              snapshot: current!,
                              request: request,
                              inline: true,
                              followsContent: index > 0,
                            );
                          }
                          final entry = transcript[index],
                              rowKey = rowKeys[index];
                          if (entry.outcome case final outcome?) {
                            return Padding(
                              key: rowKey,
                              padding: const EdgeInsets.only(
                                top: 4,
                                bottom: 18,
                              ),
                              child: Text(
                                outcome,
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.6,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            );
                          }
                          if (entry.turn case final turn?) {
                            return TurnCompletionRow(
                              key: rowKey,
                              turn: turn,
                              live:
                                  preview == null &&
                                  chatVisible &&
                                  running &&
                                  turn.id == activeTurn,
                              expanded: _expandedTurns.contains(turn.identity),
                              processDefault: layout.processDefault,
                              toggle: () {
                                model.setTranscriptFollowing(false);
                                setState(() {
                                  _processReadingAnchor = rowKey;
                                  if (!_expandedTurns.remove(turn.identity)) {
                                    _expandedTurns.add(turn.identity);
                                  }
                                });
                                model.setProcessTurnExpanded(
                                  turn.id,
                                  _expandedTurns.contains(turn.identity),
                                );
                              },
                            );
                          }
                          final row = entry.message!;
                          if (row.reconnect != null) {
                            return ReconnectStatusRow(
                              key: rowKey,
                              status: row.reconnect!,
                              running: activeRetry && identical(row, latest),
                            );
                          }
                          final message = row.messages.single;
                          final archived = archiveKeys.contains(message.id);
                          final access = archived
                              ? model.chatArchiveReadAccess
                              : null;
                          final target = model.computer,
                              archive = model.archiveRepository;
                          return MessageCard(
                            key: rowKey,
                            message:
                                preview == null &&
                                    !archived &&
                                    current != null &&
                                    chatVisible
                                ? _replyForDisplay(message, current)
                                : message,
                            session: session,
                            repository: model.repository,
                            strings: s,
                            compactActivity: true,
                            model: preview == null && !archived ? model : null,
                            onCompose:
                                !archived && preview == null && current != null
                                ? (prompt) => _composePrompt(current, prompt)
                                : null,
                            archivedAttachment:
                                access == null ||
                                    target == null ||
                                    archive == null
                                ? null
                                : (file) => ArchivedAttachmentTile(
                                    key: ValueKey((
                                      access,
                                      message.id,
                                      file.id,
                                    )),
                                    file: file,
                                    message: message,
                                    isCurrent: () =>
                                        identical(
                                          model.chatArchiveReadAccess,
                                          access,
                                        ) &&
                                        model.archivedHistoryKeys.contains(
                                          message.id,
                                        ),
                                    read: (version, offset) =>
                                        archive.offlineAttachment(
                                          target,
                                          session,
                                          version,
                                          offset,
                                          access: access,
                                          recordKey: message.id,
                                        ),
                                  ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ],
      ),
    );

    final paneWidth = (constraints.maxWidth - 1) / 2;
    return Scaffold(
      primary: false,
      resizeToAvoidBottomInset: false,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: PreferredSize(
        preferredSize: Size.fromHeight(headerHeight),
        child: header,
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            right: split ? paneWidth + 1 : 0,
            child: Offstage(
              offstage: !chatVisible,
              child: TickerMode(
                enabled: chatVisible,
                child: ExcludeFocus(excluding: !chatVisible, child: chat),
              ),
            ),
          ),
          if (split)
            Positioned(
              left: paneWidth,
              top: 0,
              bottom: 0,
              child: const VerticalDivider(width: 1),
            ),
          if (scope != null)
            Positioned.fill(
              key: ValueKey(scope),
              left: split ? paneWidth + 1 : 0,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  for (final tool in _mountedTools)
                    Offstage(
                      key: ValueKey(tool),
                      offstage: tool != activeTool,
                      child: TickerMode(
                        enabled: tool == activeTool,
                        child: ExcludeFocus(
                          excluding: tool != activeTool,
                          child: Material(
                            color: Theme.of(context).scaffoldBackgroundColor,
                            child: tool.panel(
                              scope,
                              key: tool == WorkspaceTool.git
                                  ? _gitPanel
                                  : tool == WorkspaceTool.subagents
                                  ? _agentsPanel
                                  : null,
                              active:
                                  tool == activeTool &&
                                  TickerMode.valuesOf(context).enabled &&
                                  model.foreground,
                              onTerminalState: (value) {
                                if (!mounted ||
                                    _workspaceScope != scope ||
                                    value == _terminalState) {
                                  return;
                                }
                                setState(() => _terminalState = value);
                              },
                              onPreview: (id, title, preview) {
                                if (!mounted ||
                                    _workspaceScope != scope ||
                                    _activeTool != WorkspaceTool.files) {
                                  return;
                                }
                                if (!_fileTabs.containsKey(id) &&
                                    _fileTabs.length >= 8) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        words(
                                          context,
                                          '最多同时打开 8 个文件，请先关闭一个标签',
                                          'Up to 8 files can be open. Close a tab first.',
                                        ),
                                      ),
                                    ),
                                  );
                                  return;
                                }
                                setState(() {
                                  _fileTabs.putIfAbsent(
                                    id,
                                    () => (title, preview),
                                  );
                                  _activeFile = id;
                                  _activeTool = null;
                                });
                              },
                              onSideChat: (target, title) =>
                                  _openSide(scope, target, title),
                              onReferenceAdded: () => _selectTool(null),
                            ),
                          ),
                        ),
                      ),
                    ),
                  for (final entry in _fileTabs.entries)
                    Offstage(
                      key: ValueKey(entry.key),
                      offstage: _activeFile != entry.key,
                      child: TickerMode(
                        enabled: _activeFile == entry.key,
                        child: ExcludeFocus(
                          excluding: _activeFile != entry.key,
                          child: entry.value.$2,
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  void _composePrompt(SessionSnapshot target, String prompt) {
    final model = widget.model;
    if (!model.foreground ||
        !model.authenticated ||
        !model.draftEditable ||
        model.busy ||
        model.selected != target.session ||
        model.snapshot?.accountIdentity != target.accountIdentity) {
      return;
    }
    final draft = model.draftText;
    final next = '$draft${draft.isEmpty ? '' : '\n\n'}$prompt';
    if (next.runes.length > 100000) return;
    setState(() => _composerCollapsed = false);
    _input.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    model.editDraft(next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          model.selected == target.session &&
          model.snapshot?.accountIdentity == target.accountIdentity) {
        _inputFocus.requestFocus();
      }
    });
  }

  Widget _extraTab(
    BuildContext context, {
    required String title,
    required bool selected,
    required VoidCallback open,
    required VoidCallback close,
  }) => _closableTab(
    context,
    title: title,
    selected: selected,
    open: open,
    close: close,
  );

  Widget _workspaceTab(
    BuildContext context,
    SessionBusiness scope,
    WorkspaceTool tool,
  ) => _closableTab(
    context,
    key: _toolKeys[tool],
    title: tool == WorkspaceTool.terminal && _mountedTools.contains(tool)
        ? words(
            context,
            '终端 · ${switch (_terminalState) {
              'connected' => '已连接',
              'exited' => '已退出',
              'disconnected' => '未连接',
              _ => '连接中',
            }}',
            'Terminal · ${switch (_terminalState) {
              'connected' => 'Connected',
              'exited' => 'Exited',
              'disconnected' => 'Disconnected',
              _ => 'Connecting',
            }}',
          )
        : tool.label(context),
    closeLabel: tool.label(context),
    selected: tool == _activeTool,
    open: () => _selectTool(tool),
    close: () => _closeTool(scope, tool),
  );

  Widget _closableTab(
    BuildContext context, {
    Key? key,
    required String title,
    String? closeLabel,
    required bool selected,
    required VoidCallback open,
    required VoidCallback close,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      key: key,
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width <= 720 ? 155 : 200,
      ),
      decoration: BoxDecoration(
        color: selected ? colors.surfaceContainerLow : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: selected ? colors.outlineVariant : Colors.transparent,
        ),
      ),
      padding: const EdgeInsets.all(1),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Semantics(
              selected: selected,
              child: TextButton(
                onPressed: open,
                style: TextButton.styleFrom(
                  foregroundColor: selected
                      ? colors.onSurface
                      : colors.onSurfaceVariant,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: TextStyle(
                    fontFamily: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.fontFamily,
                    fontSize: 13,
                    height: 16 / 13,
                    letterSpacing: 0,
                  ),
                ),
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: words(
              context,
              '关闭${closeLabel ?? title}标签页',
              'Close ${closeLabel ?? title} tab',
            ),
            onPressed: close,
            style: IconButton.styleFrom(
              minimumSize: const Size(32, 36),
              maximumSize: const Size(32, 36),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: selected
                  ? colors.onSurface
                  : colors.onSurfaceVariant,
            ),
            icon: const Icon(Icons.close, size: 12),
          ),
        ],
      ),
    );
  }

  Widget _chatTab(String label, bool selected, VoidCallback onTap) {
    final colors = Theme.of(context).colorScheme;
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 38),
        padding: const EdgeInsets.symmetric(horizontal: 11),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: TextStyle(
          fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
          fontSize: 13,
          height: 16 / 13,
          letterSpacing: 0,
        ),
        foregroundColor: selected ? colors.onSurface : colors.onSurfaceVariant,
        backgroundColor: selected
            ? colors.surfaceContainerLow
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: selected
              ? BorderSide(color: colors.outlineVariant)
              : BorderSide.none,
        ),
      ),
      child: Text(label),
    );
  }

  Map<ComposerTool, ComposerControl> _composerControls(
    BuildContext context,
    SessionSnapshot? current,
    String placeholder,
  ) {
    final model = widget.model, strings = widget.strings;
    final raw = jsonObject(current?.metadata);
    final state = jsonObject(raw['session'] ?? raw);
    final caps = jsonObject(raw['capabilities'] ?? state['capabilities']);
    final access = jsonObject(state['access']);
    final ready =
        model.foreground &&
        model.authenticated &&
        model.fresh &&
        current != null &&
        !model.busy;
    final inspectOffline = current != null && model.isReadingOffline;
    final canChooseMode =
        ready && model.draftEditable && model.composerSendMode != 'steer';
    final canChooseFollowUp = ready && model.effectiveFollowUp != null;
    final workMode = model.draftOptions['workMode'];
    final computer = model.computer?.id;
    final generation = model.selectionGeneration;
    var controls = <ComposerTool, ComposerControl>{};
    void control(
      ComposerTool tool,
      VoidCallback? action, {
      String? label,
      IconData? icon,
      String? iconName,
      double? usage,
      ChatQuota? quota,
    }) {
      final guarded = action == null
          ? null
          : () {
              if (!mounted ||
                  model.selectionGeneration != generation ||
                  model.computer?.id != computer) {
                return;
              }
              action();
            };
      controls[tool] = ComposerControl(
        label: label ?? composerToolName(context, tool),
        icon: icon ?? composerToolIcon(tool),
        iconName: iconName,
        usage: usage,
        quota: quota,
        contextRing: tool == ComposerTool.context,
        action: guarded,
      );
    }

    control(
      ComposerTool.panel,
      computer == null
          ? null
          : () => showComposerTools(
              context,
              read: () => model.composerPreferences,
              update: (value) {
                if (mounted) model.setComposerPreferences(computer, value);
              },
              controls: controls,
              placeholder: placeholder,
            ),
    );
    control(
      ComposerTool.permissions,
      ready
          ? () => _withScope((scope) => sessionPermissions(context, scope))
          : null,
      label: sessionPermissionLabel(context, state),
      iconName: permissionIconName(textValue(state['permissionMode'])),
    );
    if (current != null) {
      control(
        ComposerTool.context,
        () => _withScope((scope) => contextUsageDialog(context, scope)),
        usage: contextRatio(state),
      );
    }
    control(
      ComposerTool.collapse,
      () => setState(() => _composerCollapsed = !_composerCollapsed),
      label: _composerCollapsed
          ? words(context, '展开输入区', 'Show composer')
          : words(context, '收起输入区', 'Hide composer'),
      icon: _composerCollapsed
          ? Icons.keyboard_arrow_up
          : Icons.keyboard_arrow_down,
    );
    control(
      ComposerTool.attachments,
      model.canAttach && !_pickingAttachment ? _pickFile : null,
      label: strings.t('Add attachment'),
    );
    control(
      ComposerTool.model,
      inspectOffline || ready && current.capabilities.models
          ? () => modelDialog(context, model, strings)
          : null,
      label: [
        if (current?.model.isNotEmpty == true)
          textValue(state['modelDisplayName']).isNotEmpty
              ? textValue(state['modelDisplayName'])
              : current!.model
        else
          strings.t('Model'),
        if (current?.effort.isNotEmpty == true)
          reasoningLabel(context, current!.effort),
      ].join(' · '),
    );
    final quota = current == null ? null : model.chatQuota(current);
    if (inspectOffline || quota?.visible == true) {
      control(
        ComposerTool.quota,
        () => _withScope((scope) => openChatQuota(context, scope)),
        quota: quota,
      );
    }
    control(
      ComposerTool.skills,
      ready
          ? () => _withScope((scope) => skillPickerDialog(context, scope))
          : null,
    );
    control(
      ComposerTool.sendMode,
      canChooseFollowUp ? () => _chooseFollowUp(context, current) : null,
      label: model.effectiveFollowUp == 'steer'
          ? words(context, '引导', 'Guide')
          : words(context, '排队', 'Queue'),
      icon: model.effectiveFollowUp == 'steer'
          ? Icons.turn_right
          : Icons.schedule,
    );
    control(
      ComposerTool.plan,
      canChooseMode &&
              caps['plan'] != false &&
              current.session.provider == Provider.codex
          ? () => model.setDraftOption(
              'workMode',
              workMode == 'plan' ? 'default' : 'plan',
            )
          : null,
    );
    control(
      ComposerTool.goal,
      canChooseMode &&
              (caps['goal'] == true ||
                  access['canUseGoal'] == true &&
                      state['goalRuntimeAvailable'] != false)
          ? () => model.setDraftOption(
              'workMode',
              workMode == 'goal' ? 'default' : 'goal',
            )
          : null,
    );
    return controls;
  }

  Future<void> _withScope(Future<void> Function(SessionBusiness) task) async {
    final snapshot = widget.model.snapshot;
    if (snapshot == null) return;
    final scope = SessionBusiness(widget.model, snapshot);
    try {
      await task(scope);
    } catch (error) {
      if (mounted) showFailure(context, error);
    } finally {
      scope.dispose();
    }
  }

  Future<void> _chooseFollowUp(
    BuildContext context,
    SessionSnapshot? target, {
    bool includeStop = false,
  }) async {
    final model = widget.model;
    final computer = model.computer?.id;
    final generation = model.selectionGeneration;
    final option = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(words(context, '发送方式', 'Delivery mode')),
        children: [
          for (final (id, icon, label, enabled) in [
            (
              'queue',
              Icons.schedule,
              words(context, '完成后发送', 'Send when done'),
              model.queueAvailable && !model.busy,
            ),
            (
              'steer',
              Icons.turn_right,
              words(context, '补充当前任务', 'Steer current task'),
              target?.capabilities.steer == true && !model.busy,
            ),
            if (includeStop)
              (
                'stop',
                Icons.stop,
                words(context, '停止', 'Stop'),
                model.canStopComposer,
              ),
          ])
            ListTile(
              leading: Icon(icon),
              title: Text(label),
              enabled: enabled,
              trailing: model.effectiveFollowUp == id
                  ? const Icon(Icons.check)
                  : null,
              onTap: enabled ? () => Navigator.pop(context, id) : null,
            ),
        ],
      ),
    );
    if (!mounted ||
        option == null ||
        computer == null ||
        model.selectionGeneration != generation) {
      return;
    }
    if (option == 'stop' && target != null) {
      await model.stopComposer(target);
    } else if (!model.busy &&
        (option == 'queue' ? model.queueAvailable : model.steerAvailable)) {
      model.setComposerPreferences(
        computer,
        model.composerPreferences.withFollowUp(option),
      );
    }
  }

  Widget _submitComposer(BuildContext context, SessionSnapshot? current) {
    final model = widget.model;
    final offline = model.offlineComposer || model.isReadingOffline;
    final running = !offline && current?.running == true;
    final stop = running && !model.hasComposerDraft;
    final mode = model.composerSendMode;
    final label = offline
        ? words(context, '存入待发', 'Save to outbox')
        : stop
        ? words(context, '停止', 'Stop')
        : model.sendingMessage
        ? words(context, '正在发送…', 'Sending…')
        : mode == 'steer'
        ? words(context, '引导', 'Guide')
        : running
        ? words(context, '排队', 'Queue')
        : widget.strings.t('Send');
    final choices = running && !stop;
    return ComposerToolButton(
      key: const Key('composer-submit'),
      primary: true,
      stop: stop,
      menuLabel: choices ? words(context, '发送方式', 'Delivery mode') : null,
      onMenu:
          choices &&
              (model.canStopComposer ||
                  model.fresh && !model.busy && mode != null)
          ? () => _chooseFollowUp(context, current, includeStop: true)
          : null,
      display: model.composerPreferences.style(ComposerTool.submit),
      control: ComposerControl(
        label: label,
        icon: stop
            ? Icons.stop
            : !offline && mode == 'steer'
            ? Icons.turn_right
            : running
            ? Icons.schedule
            : Icons.arrow_upward,
        action: stop
            ? model.canStopComposer
                  ? () => model.stopComposer(current!)
                  : null
            : offline
            ? model.canStoreOfflineMessage && !_pickingAttachment
                  ? model.storeOfflineMessage
                  : null
            : model.canSend && !_pickingAttachment
            ? model.send
            : null,
      ),
    );
  }

  bool _matchesPickerTarget(SessionSnapshot target) =>
      mounted && widget.model.matchesAttachmentTarget(target);

  Widget _attachmentStrip() {
    final model = widget.model, s = widget.strings;
    final selection = _pendingAttachment;
    final pending = selection != null && _matchesPickerTarget(selection.target)
        ? selection
        : null;
    if (model.attachments.isEmpty &&
        model.stagedAttachments.isEmpty &&
        pending == null) {
      return const SizedBox.shrink();
    }
    return SizedBox(
      key: ValueKey((model.selected, model.snapshot?.accountIdentity)),
      height: 108,
      child: ListView(
        key: const Key('attachment-strip'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(top: 4, bottom: 8),
        children: [
          for (final file in model.attachments)
            ComposerAttachment(
              key: ValueKey('draft-attachment-${file.id}'),
              name: file.name,
              strings: s,
              preview: file.image
                  ? GatewayImage(
                      session: model.selected!,
                      attachment: file,
                      repository: model.repository,
                      strings: s,
                      model: model,
                      width: 104,
                      height: 76,
                      decodeSize: 320,
                      compact: true,
                    )
                  : const Icon(Icons.insert_drive_file_outlined, size: 30),
              onRemove: model.busy || _pickingAttachment || !model.draftEditable
                  ? null
                  : () => model.removeAttachment(file),
            ),
          for (final file in model.stagedAttachments)
            FutureBuilder<ChatAttachmentPayload?>(
              key: ObjectKey(file),
              future: file.prepared,
              builder: (context, preparation) => ComposerAttachment(
                name: file.name,
                strings: s,
                progressLabel: model.uploadingChatAttachment == file
                    ? s.t('Uploading attachment…')
                    : file.image &&
                          preparation.connectionState != ConnectionState.done
                    ? s.t('Preparing JPG…')
                    : null,
                preview: file.image
                    ? _localPhoto(file)
                    : const Icon(Icons.insert_drive_file_outlined, size: 30),
                onRemove: model.busy || !model.draftEditable
                    ? null
                    : () => model.removeStagedAttachment(file),
              ),
            ),
          if (pending != null)
            ComposerAttachment(
              key: const Key('pending-attachment'),
              name: pending.name,
              strings: s,
              progressLabel: s.t('Adding attachment...'),
              preview: Icon(
                pending.image
                    ? Icons.photo_outlined
                    : Icons.insert_drive_file_outlined,
                size: 30,
              ),
            ),
        ],
      ),
    );
  }

  Widget _localPhoto(LocalChatAttachment file) {
    final model = widget.model;
    AttachmentImage preview(Uint8List bytes) => AttachmentImage(
      bytes: bytes,
      name: file.name,
      strings: widget.strings,
      width: 104,
      height: 76,
      decodeSize: 320,
      compact: true,
      loadOriginal: file.hasNativeThumbnail
          ? () async => (await file.prepared)?.bytes ?? bytes
          : null,
      access: (
        changes: model,
        allowed: () => model.stagedAttachments.contains(file),
      ),
      onEdit: model.busy ? null : () => _editLocalPhoto(file),
    );
    if (!file.hasNativeThumbnail) return preview(file.bytes);
    return FutureBuilder<Uint8List?>(
      future: file.nativeThumbnail,
      builder: (context, thumbnail) =>
          thumbnail.connectionState == ConnectionState.done
          ? preview(thumbnail.data ?? file.bytes)
          : const Icon(Icons.photo_outlined, size: 30),
    );
  }

  Future<void> _editLocalPhoto(LocalChatAttachment file) async {
    final model = widget.model;
    bool allowed() => !model.busy && model.stagedAttachments.contains(file);
    if (!allowed()) return;
    final edited = await Navigator.of(context, rootNavigator: true)
        .push<Uint8List>(
          MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => ChatPhotoEditor(
              file: file,
              strings: widget.strings,
              access: (changes: model, allowed: allowed),
            ),
          ),
        );
    if (!mounted || edited == null || !allowed()) return;
    try {
      model.replaceStagedPhoto(file, edited);
    } catch (error) {
      model.reportError(error);
    }
  }

  Future<void> _pickFile() async {
    final model = widget.model, s = widget.strings;
    final current = model.snapshot;
    if (current == null || _pickingAttachment || !model.canAttach) return;
    setState(() => _pickingAttachment = true);
    try {
      final selection = await showModalBottomSheet<({FileType? upload})>(
        context: context,
        useRootNavigator: true,
        showDragHandle: true,
        useSafeArea: true,
        builder: (context) => SafeArea(
          top: false,
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                key: const Key('pick-photo'),
                leading: const Icon(Icons.photo_library_outlined),
                title: Text(s.t('Photos')),
                subtitle: Text(s.t('Choose a photo or screenshot')),
                onTap: () => Navigator.pop(context, (upload: FileType.image)),
              ),
              if (current.capabilities.arbitraryFiles)
                ListTile(
                  key: const Key('pick-file'),
                  leading: const Icon(Icons.insert_drive_file_outlined),
                  title: Text(s.t('Files')),
                  subtitle: Text(s.t('Browse other files')),
                  onTap: () => Navigator.pop(context, (upload: FileType.any)),
                ),
              ListTile(
                key: const Key('pick-reference'),
                leading: const Icon(Icons.add_link),
                title: Text(
                  words(context, '引用宿主机文件', 'Reference a computer file'),
                ),
                subtitle: Text(
                  words(
                    context,
                    '选择文件或文件夹，加入聊天草稿',
                    'Add a file or folder to the draft',
                  ),
                ),
                onTap: () => Navigator.pop(context, (upload: null)),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      );
      if (selection == null || !mounted || !_matchesPickerTarget(current)) {
        return;
      }
      final type = selection.upload;
      if (type == null) {
        if (!model.canAttach) return;
        final scope = SessionBusiness(model, current);
        try {
          await Navigator.of(context, rootNavigator: true).push<void>(
            MaterialPageRoute(
              builder: (page) => Scaffold(
                appBar: AppBar(
                  title: Text(
                    words(page, '引用宿主机文件', 'Reference a computer file'),
                  ),
                ),
                body: SafeArea(
                  child: FilesPanel(
                    scope: scope,
                    pickingReference: true,
                    onReferenceAdded: () => Navigator.pop(page),
                  ),
                ),
              ),
            ),
          );
        } finally {
          scope.dispose();
        }
        return;
      }
      final file = await FilePicker.pickFile(
        type: type,
        darwinOptions: const DarwinOptions(
          assetRepresentationMode: DarwinAssetRepresentationMode.current,
        ),
      );
      if (file == null || !_matchesPickerTarget(current)) return;
      const limit = chatAttachmentMaxBytes;
      if ((file.lengthSync() ?? 0) > limit) {
        throw StateError('Attachment exceeds 20 MiB');
      }
      final image = type == FileType.image || isChatImage(file.name);
      setState(() {
        _pendingAttachment = (target: current, name: file.name, image: image);
      });
      final builder = BytesBuilder(copy: false);
      await for (final chunk in file.readAsByteStream()) {
        if (!_matchesPickerTarget(current)) return;
        if (builder.length + chunk.length > limit) {
          throw StateError('Attachment exceeds 20 MiB');
        }
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      if (!_matchesPickerTarget(current)) return;
      model.stageAttachment(
        LocalChatAttachment(name: file.name, bytes: bytes, image: image),
        target: current,
      );
    } catch (error) {
      if (_matchesPickerTarget(current)) model.reportError(error);
    } finally {
      if (mounted) {
        setState(() {
          _pickingAttachment = false;
          _pendingAttachment = null;
        });
      }
    }
  }

  Future<void> _pending(BuildContext context) async {
    final s = widget.strings, operations = [...widget.model.pending];
    final authority = widget.model.snapshot;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.t('Pending verification')),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.t(
                    'This operation may already have been submitted. It will never be replayed automatically.',
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  s.t(
                    'Only confirm after checking the original conversation. This does not resend anything or claim that the operation succeeded.',
                  ),
                ),
                for (final operation in operations)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(operation.action),
                    subtitle: Text(
                      operation.id,
                      style: const TextStyle(
                        fontFamily: 'PlexMono',
                        fontSize: 10,
                      ),
                    ),
                    trailing: IconButton(
                      tooltip: s.t('I checked on the computer'),
                      icon: const Icon(Icons.check_circle_outline),
                      onPressed: () async {
                        Navigator.pop(context);
                        try {
                          await widget.model.markReviewed(
                            operation,
                            authority: authority,
                          );
                        } catch (error) {
                          widget.model.reportError(error);
                        }
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.t('Cancel')),
          ),
        ],
      ),
    );
  }
}
