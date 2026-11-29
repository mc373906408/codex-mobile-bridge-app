import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/bridge_repository.dart';
import 'common.dart';
import '../design/selection_controls.dart';
import 'message_content.dart';
import 'session_actions.dart';
import 'workspace_floating_panel.dart';
import '../../data/session_time.dart';

List<Json> subagentTree(List<Json> agents, String parent) {
  final children = <String, List<Json>>{};
  for (final row in agents) {
    children.putIfAbsent(textValue(row['parentId']), () => []).add(row);
  }
  final visited = <String>{};
  final ordered = <Json>[];
  void draw(String id, int depth) {
    for (final row in children[id] ?? <Json>[]) {
      final key = textValue(row['id']);
      if (key.isEmpty || !visited.add(key)) continue;
      ordered.add({...row, '_depth': depth.clamp(0, 6)});
      if (depth < 128) draw(key, depth + 1);
    }
  }

  draw(parent, 0);
  // Incomplete saved trees still expose orphan records without inventing parents.
  for (final row in agents) {
    final id = textValue(row['id']);
    if (visited.add(id)) {
      ordered.add({...row, '_depth': 0});
      draw(id, 1);
    }
  }
  return ordered;
}

enum WorkspaceTaskKind { sideChats, subagents, background }

class TasksPanel extends StatefulWidget {
  const TasksPanel({
    super.key,
    required this.scope,
    this.kind,
    this.active = true,
    this.onSideChat,
    this.onReferenceAdded,
  });
  final SessionBusiness scope;
  final WorkspaceTaskKind? kind;
  final bool active;
  final void Function(SessionRef target, String title)? onSideChat;
  final VoidCallback? onReferenceAdded;
  @override
  State<TasksPanel> createState() => TasksPanelState();
}

class TasksPanelState extends State<TasksPanel>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  Json data = {};
  Json? selectedAgent, detail;
  Object? detailError;
  final window = WorkspaceWindowState();
  final detailScroll = ScrollController();
  int detailRevision = 0;
  bool loading = false;

  bool closeDetail() {
    if (selectedAgent == null) return false;
    detailRevision++;
    setState(() {
      selectedAgent = null;
      detail = null;
      detailError = null;
    });
    return true;
  }

  Object? error;
  late WorkspaceTaskKind mode;
  bool busy = false;
  bool creationUnconfirmed = false;
  int revision = 0;
  Timer? timer;
  bool get codex => widget.scope.session.provider == Provider.codex;
  @override
  bool get wantKeepAlive => true;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    mode =
        widget.kind ??
        (codex ? WorkspaceTaskKind.sideChats : WorkspaceTaskKind.background);
    load();
  }

  @override
  void didUpdateWidget(TasksPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active == oldWidget.active) return;
    timer?.cancel();
    revision++;
    detailRevision++;
    if (widget.active) load();
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    detailScroll.dispose();
    detailRevision++;
    revision++;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    timer?.cancel();
    revision++;
    detailRevision++;
    if (state == AppLifecycleState.resumed && widget.active) {
      timer = Timer(const Duration(seconds: 1), load);
    }
  }

  Future<void> load() async {
    timer?.cancel();
    if (!widget.active || !widget.scope.current) return;
    final request = ++revision, requestedMode = mode;
    setState(() => loading = true);
    try {
      final value = await widget.scope.read(
        switch (requestedMode) {
          WorkspaceTaskKind.sideChats => SessionResource.sideChats,
          WorkspaceTaskKind.subagents => SessionResource.subagents,
          WorkspaceTaskKind.background => SessionResource.tasks,
        },
        requestedMode == WorkspaceTaskKind.sideChats ? {'view': 'native'} : {},
      );
      if (mounted && request == revision) {
        setState(() {
          data = value;
          error = null;
        });
        if (selectedAgent != null) await readDetail();
      }
    } catch (e) {
      if (mounted && request == revision) setState(() => error = e);
    } finally {
      if (mounted && request == revision) setState(() => loading = false);
      if (mounted &&
          request == revision &&
          requestedMode != WorkspaceTaskKind.sideChats) {
        timer = Timer(const Duration(seconds: 10), load);
      }
    }
  }

  SessionRef reference(Json row) => SessionRef(
    computerId: widget.scope.session.computerId,
    provider: widget.scope.session.provider,
    entry: widget.scope.session.entry,
    environment: textValue(row['host'] ?? widget.scope.session.environment),
    id: textValue(row['id']),
  );

  Future<void> open(Json row) async {
    if (!widget.active || !widget.scope.current) return;
    if (mode == WorkspaceTaskKind.sideChats) {
      final target = reference(row);
      if (target.id.isEmpty) return;
      if (widget.onSideChat case final openChild?) {
        openChild(
          target,
          textValue(
            row['title'] ?? (row['temporary'] == true ? '临时侧边聊天' : '侧边聊天'),
          ),
        );
        return;
      }
      await widget.scope.model.openSession(target, activate: true);
      if (widget.kind == null &&
          mounted &&
          widget.scope.model.selected == target &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
      return;
    }
    if (mode != WorkspaceTaskKind.subagents) return;
    setState(() {
      selectedAgent = row;
      detail = null;
      detailError = null;
    });
    await readDetail();
  }

  Future<void> readDetail() async {
    final agent = selectedAgent;
    if (agent == null || !widget.active || !widget.scope.current) return;
    final request = ++detailRevision;
    try {
      final value = await widget.scope.read(SessionResource.subagents, {
        'id': agent['id'],
      });
      if (!mounted ||
          request != detailRevision ||
          selectedAgent != agent ||
          !widget.active ||
          !widget.scope.current) {
        return;
      }
      if (jsonEncode(detail) == jsonEncode(value)) return;
      final follow =
          !detailScroll.hasClients || detailScroll.position.extentAfter < 60;
      setState(() {
        detail = value;
        detailError = null;
      });
      if (follow) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && request == detailRevision && detailScroll.hasClients) {
            detailScroll.jumpTo(detailScroll.position.maxScrollExtent);
          }
        });
      }
    } catch (error) {
      if (mounted && request == detailRevision && selectedAgent == agent) {
        setState(() => detailError = error);
      }
    }
  }

  void quoteMessage(Json agent, Json turn, Json message) {
    final model = widget.scope.model;
    if (!widget.active ||
        !widget.scope.current ||
        selectedAgent != agent ||
        model.selected != widget.scope.session ||
        !model.draftEditable) {
      return;
    }
    final text = textValue(message['text']);
    if (text.trim().isEmpty) return;
    model.addQuote(
      text,
      'agent:${textValue(agent['id'])}:${textValue(turn['id'])}:${textValue(message['id'])}',
    );
    widget.onReferenceAdded?.call();
  }

  Future<void> create({bool temporary = false}) async {
    if (busy ||
        creationUnconfirmed ||
        !widget.active ||
        !widget.scope.current) {
      return;
    }
    final pending = await widget.scope.model.repository.pending(
      widget.scope.session,
      widget.scope.snapshot.accountIdentity,
    );
    if (!mounted || busy || !widget.active || !widget.scope.current) return;
    if (pending.any((operation) => operation.action.startsWith('side-chat/'))) {
      setState(() => creationUnconfirmed = true);
      return;
    }
    setState(() => busy = true);
    try {
      final created = await widget.scope.write(SessionCommand.sideChat, {
        'action': temporary ? 'create-temporary' : 'create',
        'creationId': widget.scope.model.repository.newId(),
      });
      if (mounted) {
        if (widget.active && mode == WorkspaceTaskKind.sideChats) {
          await open(created);
        }
        await load();
      }
    } catch (e) {
      if (mounted) showFailure(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> endTemporary(Json row) async {
    if (busy || !widget.scope.current || row['temporary'] != true) return;
    if (!await confirmAction(
          context,
          words(context, '结束临时侧聊', 'End temporary side chat'),
          words(
            context,
            '结束临时侧聊并清除内容？主聊天不受影响。',
            'End this temporary side chat and clear its contents? The main chat will not be affected.',
          ),
        ) ||
        !mounted) {
      return;
    }
    setState(() => busy = true);
    try {
      await widget.scope.write(SessionCommand.sideChat, {
        'action': 'close',
        'id': row['id'],
      });
      await load();
    } catch (error) {
      if (mounted) showFailure(context, error);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget action(String label, VoidCallback? onPressed, {String? tooltip}) {
    final colors = Theme.of(context).colorScheme;
    final button = OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.onSurface,
        backgroundColor: colors.surface,
        minimumSize: const Size(0, 38),
        padding: EdgeInsets.symmetric(
          horizontal: MediaQuery.sizeOf(context).width <= 720 ? 10 : 12,
          vertical: 5,
        ),
        side: BorderSide(color: colors.outlineVariant),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: TextStyle(
          fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
          fontSize: 13,
          fontWeight: FontWeight.w400,
        ),
      ),
      child: label == '↻' ? const Icon(Icons.refresh, size: 15) : Text(label),
    );
    return tooltip == null ? button : Tooltip(message: tooltip, child: button);
  }

  Widget status(String text, {EdgeInsets? padding}) => Padding(
    padding:
        padding ??
        EdgeInsets.fromLTRB(
          MediaQuery.sizeOf(context).width <= 720 ? 12 : 20,
          8,
          MediaQuery.sizeOf(context).width <= 720 ? 12 : 20,
          12,
        ),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          height: 1.2,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    ),
  );

  Widget agentDetail(Json agent) {
    if (detailError != null) {
      return ListView(
        children: [
          status(businessError(context, detailError)),
          action(words(context, '重试', 'Retry'), readDetail),
        ],
      );
    }
    final data = detail;
    if (data == null) {
      return status(words(context, '正在读取任务记录…', 'Loading task records…'));
    }
    final turns = jsonRows(data['turns']);
    final state = switch (turns.lastOrNull?['status']) {
      'inProgress' => words(
        context,
        '最近记录：运行中（非实时确认）',
        'Last recorded: running (not live)',
      ),
      'completed' => words(context, '最近记录：已完成', 'Last recorded: completed'),
      'interrupted' => words(context, '最近记录：已中断', 'Last recorded: interrupted'),
      'failed' => words(context, '最近记录：失败', 'Last recorded: failed'),
      _ => words(context, '尚无任务状态记录', 'No recorded task status'),
    };
    return ListView(
      controller: detailScroll,
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      children: [
        status(state),
        if (data['historyComplete'] != true)
          status(
            words(
              context,
              '仅展示最近 10 轮记录。',
              'Showing the latest 10 turns only.',
            ),
          ),
        for (final turn in turns)
          for (final (index, message) in jsonRows(turn['messages']).indexed)
            _AgentRecord(
              key: ValueKey((agent['id'], turn['id'], message['id'], index)),
              message: message,
              quote:
                  widget.scope.model.selected == widget.scope.session &&
                      widget.scope.model.draftEditable
                  ? () => quoteMessage(agent, turn, message)
                  : null,
            ),
        if (turns.isEmpty)
          status(
            words(
              context,
              '任务尚未写入聊天记录。',
              'This task has not been saved to chat history yet.',
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final colors = Theme.of(context).colorScheme;
    final rawRows = jsonRows(
      data[switch (mode) {
        WorkspaceTaskKind.sideChats => 'chats',
        WorkspaceTaskKind.subagents => 'agents',
        WorkspaceTaskKind.background => 'tasks',
      }],
    );
    final rows = mode == WorkspaceTaskKind.subagents
        ? subagentTree(rawRows, widget.scope.session.id)
        : rawRows;
    final side = mode == WorkspaceTaskKind.sideChats;
    return LayoutBuilder(
      builder: (context, bounds) => Stack(
        fit: StackFit.expand,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: bounds.maxHeight * .68),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.kind == null && codex)
                        BridgeChoiceGrid(
                          options: {
                            '0': words(context, '侧边聊天', 'Side chat'),
                            '1': words(context, '子智能体', 'Subagents'),
                          },
                          value: side ? '0' : '1',
                          onChanged: (value) {
                            closeDetail();
                            setState(() {
                              mode = value == '0'
                                  ? WorkspaceTaskKind.sideChats
                                  : WorkspaceTaskKind.subagents;
                              data = {};
                              error = null;
                            });
                            load();
                          },
                        ),
                      Padding(
                        padding: side
                            ? (MediaQuery.sizeOf(context).width <= 720
                                  ? const EdgeInsets.fromLTRB(12, 12, 12, 6)
                                  : const EdgeInsets.fromLTRB(20, 14, 20, 8))
                            : MediaQuery.sizeOf(context).width <= 720
                            ? const EdgeInsets.all(12)
                            : const EdgeInsets.fromLTRB(20, 14, 20, 10),
                        child: side
                            ? Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  action(
                                    words(context, '新建侧边聊天', 'New side chat'),
                                    busy || creationUnconfirmed ? null : create,
                                  ),
                                  if (widget.onSideChat != null)
                                    action(
                                      words(
                                        context,
                                        '新建临时侧聊',
                                        'New temporary side chat',
                                      ),
                                      busy || creationUnconfirmed
                                          ? null
                                          : () => create(temporary: true),
                                    ),
                                  action(
                                    '↻',
                                    loading ? null : load,
                                    tooltip: words(context, '刷新', 'Refresh'),
                                  ),
                                ],
                              )
                            : Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      words(context, '子智能体', 'Subagents'),
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  action(
                                    words(context, '刷新', 'Refresh'),
                                    loading ? null : load,
                                  ),
                                ],
                              ),
                      ),
                      if (side)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                          child: Text(
                            words(
                              context,
                              '侧边聊天使用 Codex App 原生方案；临时侧聊在结束或网关重启后清除。',
                              'Side chats use the native Codex App implementation; temporary side chats are cleared when ended or when the gateway restarts.',
                            ),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11,
                              height: 1.2,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      if (creationUnconfirmed)
                        status(
                          words(
                            context,
                            '上次侧聊操作尚未确认，请先核对。',
                            'Verify the previous side chat operation before continuing.',
                          ),
                        ),
                      if (error != null)
                        status(businessError(context, error))
                      else if (side && loading)
                        status(words(context, '正在读取聊天…', 'Loading chat…'))
                      else if (side)
                        const SizedBox(height: 10)
                      else
                        status(
                          mode == WorkspaceTaskKind.background
                              ? words(
                                  context,
                                  '当前会话的后台任务',
                                  'Background tasks for this chat',
                                )
                              : words(
                                      context,
                                      '当前聊天派生的任务 · 已保存记录',
                                      'Tasks derived from this chat · Saved records',
                                    ) +
                                    (data['limited'] == true
                                        ? words(
                                            context,
                                            ' · 显示前 128 项',
                                            ' · Showing the first 128 items',
                                          )
                                        : ''),
                        ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  key: PageStorageKey((mode, widget.scope.session)),
                  padding: EdgeInsets.zero,
                  children: [
                    for (final row in rows)
                      Container(
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(color: colors.outlineVariant),
                          ),
                        ),
                        child: InkWell(
                          onTap: mode == WorkspaceTaskKind.background
                              ? null
                              : () => open(row),
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              12 + (row['_depth'] as int? ?? 0) * 16,
                              14,
                              12,
                              14,
                            ),
                            child: side
                                ? Row(
                                    children: [
                                      Expanded(
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                          ),
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              minHeight: 44,
                                            ),
                                            child: Align(
                                              alignment: Alignment.centerLeft,
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                mainAxisSize: MainAxisSize.min,
                                                spacing: 6,
                                                children: [
                                                  Text(
                                                    textValue(
                                                      row['title'] ??
                                                          words(
                                                            context,
                                                            '未命名聊天',
                                                            'Untitled chat',
                                                          ),
                                                    ),
                                                    style: const TextStyle(
                                                      fontSize: 14,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                  if (row['archived'] == true)
                                                    Text(
                                                      words(
                                                        context,
                                                        '已归档',
                                                        'Archived',
                                                      ),
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        color: colors
                                                            .onSurfaceVariant,
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: row['temporary'] == true
                                            ? busy
                                                  ? null
                                                  : () => endTemporary(row)
                                            : () => sessionActions(
                                                context,
                                                widget.scope.model,
                                                reference(row),
                                              ),
                                        style: TextButton.styleFrom(
                                          foregroundColor: colors.onSurface,
                                          minimumSize: const Size(40, 44),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                          ),
                                          textStyle: TextStyle(
                                            fontFamily: Theme.of(context)
                                                .textTheme
                                                .bodyMedium
                                                ?.fontFamily,
                                            fontSize: 14,
                                          ),
                                        ),
                                        child: Text(
                                          row['temporary'] == true
                                              ? words(context, '结束', 'End')
                                              : '⋯',
                                        ),
                                      ),
                                    ],
                                  )
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    spacing: 6,
                                    children: [
                                      Text(
                                        textValue(
                                          row['nickname'] ??
                                              row['title'] ??
                                              row['name'] ??
                                              row['id'],
                                        ),
                                        style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      if (mode ==
                                          WorkspaceTaskKind.subagents) ...[
                                        Text(
                                          textValue(row['title']),
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                        Text(
                                          [
                                                row['role'],
                                                row['path'],
                                                words(
                                                  context,
                                                  row['archived'] == true
                                                      ? '已归档'
                                                      : '已保存',
                                                  row['archived'] == true
                                                      ? 'Archived'
                                                      : 'Saved',
                                                ),
                                                textValue(row['id']).substring(
                                                  0,
                                                  textValue(row['id']).length
                                                      .clamp(0, 8),
                                                ),
                                              ]
                                              .where(
                                                (v) => v != null && v != '',
                                              )
                                              .join(' · '),
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: colors.onSurfaceVariant,
                                          ),
                                        ),
                                      ] else ...[
                                        Text(
                                          taskStatus(
                                            context,
                                            textValue(row['status']),
                                          ),
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: colors.onSurfaceVariant,
                                          ),
                                        ),
                                        if (row['cancellable'] == true)
                                          action(
                                            words(
                                              context,
                                              '停止此任务',
                                              'Stop this task',
                                            ),
                                            busy ? null : () => stopTask(row),
                                          ),
                                      ],
                                    ],
                                  ),
                          ),
                        ),
                      ),
                    if (rows.isEmpty && error == null && !loading)
                      Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(
                          words(
                            context,
                            side
                                ? '此聊天还没有侧边聊天。'
                                : mode == WorkspaceTaskKind.background
                                ? '当前会话没有后台任务。'
                                : '此聊天还没有已保存的子智能体任务。',
                            side
                                ? 'This chat has no side chats yet.'
                                : mode == WorkspaceTaskKind.background
                                ? 'This session has no background tasks.'
                                : 'This chat has no saved subagent tasks yet.',
                          ),
                          style: TextStyle(
                            fontSize: 13,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (selectedAgent case final agent?)
            WorkspaceFloatingPanel(
              title: textValue(
                agent['nickname'] ?? agent['title'] ?? agent['name'],
              ),
              window: window,
              close: closeDetail,
              child: agentDetail(agent),
            ),
        ],
      ),
    );
  }

  Future<void> stopTask(Json row) async {
    if (busy || !widget.scope.current || row['cancellable'] != true) return;
    setState(() => busy = true);
    try {
      await widget.scope.write(SessionCommand.stopTask, {'taskId': row['id']});
      await load();
    } catch (error) {
      if (mounted) showFailure(context, error);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
}

String taskStatus(BuildContext context, String status) => switch (status) {
  'running' => words(context, '运行中', 'Running'),
  'stopping' => words(context, '正在停止', 'Stopping'),
  'completed' => words(context, '已完成', 'Completed'),
  'resultPending' => words(context, '等待交付结果', 'Result pending'),
  'failed' => words(context, '失败', 'Failed'),
  'cancelled' => words(context, '已取消', 'Cancelled'),
  'killed' => words(context, '已停止', 'Stopped'),
  'idle' => words(context, '空闲', 'Idle'),
  _ => words(context, '状态未知', 'Unknown state'),
};

class _AgentRecord extends StatefulWidget {
  const _AgentRecord({super.key, required this.message, this.quote});
  final Json message;
  final VoidCallback? quote;
  @override
  State<_AgentRecord> createState() => _AgentRecordState();
}

class _AgentRecordState extends State<_AgentRecord> {
  bool copied = false, expanded = false;
  Timer? timer;
  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message, colors = Theme.of(context).colorScheme;
    final text = textValue(message['text']);
    final time = parseNativeChatTime(message['timestamp']);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      child: const {'user', 'assistant'}.contains(message['role'])
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  words(
                    context,
                    message['role'] == 'user' ? '任务输入' : '回复',
                    message['role'] == 'user' ? 'Task input' : 'Reply',
                  ),
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                DefaultTextStyle.merge(
                  style: const TextStyle(fontSize: 13),
                  child: RichMessageText(text: text, fontSize: 13),
                ),
                Wrap(
                  spacing: 14,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final entry in <(String, VoidCallback?)>[
                      (
                        words(
                          context,
                          copied ? '已复制' : '复制',
                          copied ? 'Copied' : 'Copy',
                        ),
                        () async {
                          await Clipboard.setData(ClipboardData(text: text));
                          if (!mounted) return;
                          setState(() => copied = true);
                          timer?.cancel();
                          timer = Timer(const Duration(seconds: 2), () {
                            if (mounted) setState(() => copied = false);
                          });
                        },
                      ),
                      (words(context, '引用', 'Quote'), widget.quote),
                    ])
                      TextButton(
                        onPressed: entry.$2,
                        style: TextButton.styleFrom(
                          foregroundColor: colors.onSurfaceVariant,
                          minimumSize: const Size(0, 24),
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: TextStyle(
                            fontFamily: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.fontFamily,
                            fontSize: 12,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                        child: Text(entry.$1),
                      ),
                    if (time != null)
                      Text(
                        chatClock(time),
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextButton(
                  onPressed: () => setState(() => expanded = !expanded),
                  style: TextButton.styleFrom(
                    foregroundColor: colors.onSurface,
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 20),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: TextStyle(
                      fontFamily: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.fontFamily,
                      fontSize: 13,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        expanded ? Icons.arrow_drop_down : Icons.arrow_right,
                        size: 13,
                      ),
                      Flexible(
                        child: Text(
                          textValue(
                            message['name'] ??
                                message['kind'] ??
                                words(context, '工具记录', 'Tool records'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (expanded)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: SelectableText(
                      textValue(message['output'] ?? message['text']),
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
