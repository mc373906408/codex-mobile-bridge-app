import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../design/bridge_picker.dart';
import 'common.dart';
import 'offline_inspection.dart';

String _usageTitle(BuildContext context) =>
    words(context, '上下文使用量', 'Context usage');

Future<bool> confirmContextCompaction(BuildContext context) => confirmAction(
  context,
  words(context, '压缩上下文？', 'Compact context?'),
  words(
    context,
    '由当前客户端压缩此聊天的上下文。',
    'Ask the current client to compact this conversation.',
  ),
);

double? contextRatio(Json state) {
  final usage = jsonObject(state['contextUsage']);
  final used = usage['usedTokens'], total = usage['contextWindow'];
  return usage['measurement'] != 'lastPrompt' &&
          used is num &&
          used.isFinite &&
          used >= 0 &&
          total is num &&
          total.isFinite &&
          total > 0
      ? (used / total).clamp(0, 1).toDouble()
      : null;
}

Future<void> contextUsageDialog(
  BuildContext context,
  SessionBusiness scope,
) async {
  final offline = inspectingOffline(scope);
  Json? usage;
  Object? failure;
  if (offline) {
    try {
      usage = jsonObject((await scope.inspections())['usage']);
    } catch (error) {
      failure = error;
    }
  }
  if (!context.mounted ||
      !scope.current ||
      offline != inspectingOffline(scope)) {
    return;
  }
  return showDialog<void>(
    context: context,
    barrierColor: const Color(0x66111827),
    builder: (_) => _ContextUsageDialog(
      scope: scope,
      openedOffline: offline,
      offlineUsage: usage,
      readError: failure,
    ),
  );
}

class _ContextUsageDialog extends StatefulWidget {
  const _ContextUsageDialog({
    required this.scope,
    this.offlineUsage,
    this.readError,
    required this.openedOffline,
  });

  final bool openedOffline;
  final Json? offlineUsage;
  final Object? readError;

  final SessionBusiness scope;

  @override
  State<_ContextUsageDialog> createState() => _ContextUsageDialogState();
}

class _ContextUsageDialogState extends State<_ContextUsageDialog> {
  bool _submitting = false;
  Object? _error;
  SessionBusiness get scope => widget.scope;

  SessionSnapshot? get _current {
    if (scope.localOnly) return scope.current ? scope.snapshot : null;
    final current = scope.model.snapshot;
    if (widget.openedOffline && !inspectingOffline(scope)) return null;
    return scope.current &&
            scope.model.selected == scope.session &&
            current?.session == scope.session &&
            current?.accountIdentity == scope.snapshot.accountIdentity &&
            scope.snapshot.accountIdentity.isNotEmpty
        ? current
        : null;
  }

  Json _state(Json metadata) =>
      metadata['session'] is Map ? jsonObject(metadata['session']) : metadata;

  bool _supports(SessionSnapshot current) {
    final metadata = jsonObject(current.metadata);
    final state = _state(metadata);
    return state['readOnly'] != true &&
        jsonObject(state['access'])['readOnly'] != true &&
        jsonObject(
              metadata['capabilities'] ?? state['capabilities'],
            )['compact'] ==
            true;
  }

  String? _unavailable(BuildContext context, SessionSnapshot? current) {
    if (current == null) {
      return words(
        context,
        '会话状态已变更，请重新打开。',
        'The chat changed. Reopen this panel.',
      );
    }
    if (!scope.model.fresh || !current.connected) {
      return words(
        context,
        '连接原会话后可压缩。',
        'Connect this chat before compacting.',
      );
    }
    if (scope.model.pending.any((operation) => operation.action == 'compact')) {
      return words(
        context,
        '请先在电脑上核对上次压缩。',
        'Check the previous compaction on your computer.',
      );
    }
    final metadata = jsonObject(current.metadata);
    final state = _state(metadata);
    if (scope.model.busy ||
        current.running ||
        current.approvals.isNotEmpty ||
        jsonRows(state['requests']).isNotEmpty) {
      return words(context, '会话空闲后可压缩。', 'Wait for this chat to become idle.');
    }
    if (current.status != 'idle') {
      return words(context, '尚未确认会话空闲。', 'The chat is not confirmed idle.');
    }
    if (!_supports(current)) {
      return words(
        context,
        '当前会话暂不支持手动压缩。',
        'Manual compaction is unavailable for this chat.',
      );
    }
    return null;
  }

  Future<void> _compact() async {
    final current = _current;
    if (_submitting ||
        _error != null ||
        current == null ||
        !_supports(current) ||
        _unavailable(context, current) != null) {
      return;
    }
    setState(() => _submitting = true);
    try {
      scope.snapshot = current;
      await scope.write(SessionCommand.compact, const {});
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              words(context, '已提交上下文压缩', 'Context compaction submitted'),
            ),
          ),
        );
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: scope.changes,
    builder: (context, _) {
      final current = _current;
      if (current == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              _current == null &&
              ModalRoute.of(context)?.isCurrent == true) {
            Navigator.pop(context);
          }
        });
      }
      final supported =
          current != null && !inspectingOffline(scope) && _supports(current);
      final unavailable = supported ? _unavailable(context, current) : null;
      final colors = Theme.of(context).colorScheme;
      return PopScope(
        canPop: !_submitting,
        child: BridgePicker(
          key: const Key('context-usage-dialog'),
          title: _usageTitle(context),
          closeEnabled: !_submitting,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.readError != null)
                Text(businessError(context, widget.readError)),
              if (current != null && widget.readError == null)
                _ContextUsageDetails(
                  state: {
                    ...widget.offlineUsage ??
                        _state(jsonObject(current.metadata)),
                    if (inspectingOffline(scope)) ...{'readOnlyPreview': true},
                    if (!scope.model.fresh || !current.connected)
                      'connected': false,
                  },
                ),
              if (supported)
                OutlinedButton(
                  onPressed:
                      _submitting || _error != null || unavailable != null
                      ? null
                      : _compact,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 22),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    foregroundColor: colors.onSurface,
                    backgroundColor: colors.surfaceContainerHighest,
                    side: BorderSide.none,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                    textStyle: TextStyle(
                      fontFamily: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.fontFamily,
                      fontSize: 14,
                      height: 1.35,
                    ),
                  ),
                  child: Text(
                    _submitting
                        ? words(context, '正在提交…', 'Submitting…')
                        : words(context, '压缩上下文', 'Compact context'),
                  ),
                ),
              if (_error != null)
                Text(
                  businessError(context, _error),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class ContextUsageCard extends StatelessWidget {
  const ContextUsageCard({super.key, required this.state});
  final Json state;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _usageTitle(context),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 10),
          _ContextUsageDetails(state: state),
        ],
      ),
    ),
  );
}

class _ContextUsageDetails extends StatelessWidget {
  const _ContextUsageDetails({required this.state});

  final Json state;

  @override
  Widget build(BuildContext context) {
    final usage = jsonObject(state['contextUsage']);
    final previous = jsonObject(state['lastPromptContextUsage']);
    final used = usage['usedTokens'], capacity = usage['contextWindow'];
    final lastPrompt = usage['measurement'] == 'lastPrompt';
    bool finite(Object? value) => value is num && value.isFinite;
    String number(Object? value) => value is num && value.isFinite && value >= 0
        ? MaterialLocalizations.of(context).formatDecimal(value.round())
        : words(context, '暂未提供', 'Not available');
    String line(String zh, String en, [String? value]) =>
        '${words(context, zh, en)}${value == null ? '' : ' · $value'}';
    final rawRatio =
        !lastPrompt &&
            used is num &&
            used.isFinite &&
            used >= 0 &&
            capacity is num &&
            capacity.isFinite &&
            capacity > 0
        ? used / capacity
        : null;
    final cache = jsonObject(usage['cache']);
    final latestNote = line(
      '统计最近一次请求的输入与缓存 Token；不包含尚未发送的内容。',
      'Latest request input and cached tokens; unsent content is not included.',
    );
    final empty = switch (state['contextUsageStatus']) {
      'unsupported' => line(
        '当前客户端或会话模式未提供上下文用量接口。',
        'This client or session mode does not expose context usage.',
      ),
      'unavailable' => line(
        '当前会话尚未提供上下文用量；有可用数据时会自动更新。',
        'This chat has not supplied context usage yet; it updates when data becomes available.',
      ),
      _ => line(
        '当前客户端尚未提供此会话的上下文用量。',
        'The current client has not provided context usage for this chat.',
      ),
    };
    final lines = <String>[
      if (usage.isEmpty &&
          (state['readOnlyPreview'] != true ||
              state['contextUsageStatus'] == 'unsupported'))
        empty,
      if (usage.isNotEmpty) ...[
        lastPrompt
            ? line('最近一次模型输入', 'Latest model input', number(used))
            : line('已用 Token', 'Tokens used', number(used)),
        line('上下文容量', 'Context capacity', number(capacity)),
        if (rawRatio != null)
          line(
            '使用占比',
            'Context used',
            '${(rawRatio * 100).toStringAsFixed(1)}%',
          ),
        if (textValue(usage['model']).isNotEmpty)
          line('模型', 'Model', textValue(usage['model'])),
        if (finite(usage['autoCompactThresholdTokens']))
          line(
            '自动压缩阈值',
            'Auto-compaction threshold',
            number(usage['autoCompactThresholdTokens']),
          ),
        if (finite(usage['pressureTokens']) && usage['pressureTokens'] != used)
          line(
            '已确认上下文 Token',
            'Confirmed context tokens',
            number(usage['pressureTokens']),
          ),
        for (final item in const {
          'inputTokens': ['最近输入 Token', 'Recent input tokens'],
          'cacheReadTokens': ['缓存读取 Token', 'Cache read tokens'],
          'cacheWriteTokens': ['缓存写入 Token', 'Cache write tokens'],
        }.entries)
          if (finite(cache[item.key]))
            line(item.value[0], item.value[1], number(cache[item.key])),
        if (usage['compacted'] == true)
          line('最近一次压缩后统计。', 'Measured after the latest compaction.'),
        if (lastPrompt) latestNote,
        if (usage['estimated'] == true)
          line(
            '包含客户端对尚未发送内容的估算。',
            'Includes the client estimate of content not yet sent.',
          ),
      ],
      if (usage.isEmpty && previous.isNotEmpty) ...[
        line('最近一次模型输入', 'Latest model input', number(previous['usedTokens'])),
        latestNote,
      ],
      if (state['readOnlyPreview'] == true)
        inspectionStatus(context, inspectionTime(state['syncedAt']))
      else if (usage.isNotEmpty || previous.isNotEmpty)
        if (state['offline'] == true || state['connected'] == false)
          line(
            '当前为缓存数据，连接恢复后更新。',
            'Showing cached data until the connection recovers.',
          )
        else if (state['preview'] == true ||
            usage['cached'] == true ||
            usage.isEmpty)
          line(
            '显示最近一次可用的上下文读数。',
            'Showing the last available context reading.',
          ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final value in lines)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              value,
              style: const TextStyle(fontSize: 12, height: 1.6),
            ),
          ),
      ],
    );
  }
}
