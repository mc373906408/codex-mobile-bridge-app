import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../../data/session_time.dart';
import 'common.dart';

class TurnCompletion {
  TurnCompletion({
    required this.id,
    required this.status,
    required this.anchor,
    required this.process,
    this.answer,
    this.elapsed,
    this.startedAt,
    this.answerAt,
    this.outcome,
    this.outcomeAnchor,
  });

  final String id, status, anchor;
  final String? answer;
  final String? outcome, outcomeAnchor;
  final List<String> process;
  final Duration? elapsed;
  final DateTime? startedAt, answerAt;
  bool get foldable =>
      status == 'completed' && answer != null && process.isNotEmpty;
  bool canCollapse(String preference) =>
      foldable ||
      preference == 'closed' && status == 'inProgress' && process.isNotEmpty;
  (String, String?) get identity => (id, answer);
  bool get insertBefore => process.isNotEmpty;

  static List<TurnCompletion> project(List<ChatMessage> messages) {
    final grouped = <String, List<(ChatMessage, Json)>>{};
    for (final message in messages) {
      final meta = jsonObject(message.metadata);
      final id = textValue(meta['turnId']);
      if (id.isEmpty ||
          id == 'history' ||
          (meta['turnCompletionKnown'] == false &&
              meta['turnStatus'] != 'inProgress')) {
        continue;
      }
      grouped.putIfAbsent(id, () => []).add((message, meta));
    }
    final result = <TurnCompletion>[];
    for (final entry in grouped.entries) {
      final rows = entry.value;
      var status = '', nativeError = '';
      Object? start, end;
      int? answer;
      for (final (index, (message, meta)) in rows.indexed) {
        if (textValue(meta['turnStatus']).isNotEmpty) {
          status = textValue(meta['turnStatus']);
        }
        if (meta.containsKey('turnStartedAt')) start = meta['turnStartedAt'];
        if (meta.containsKey('turnCompletedAt')) end = meta['turnCompletedAt'];
        if (textValue(meta['turnError']).trim().isNotEmpty) {
          nativeError = textValue(meta['turnError']).trim();
        }
        if (message.role == 'assistant' &&
            (message.text.trim().isNotEmpty ||
                message.attachments.isNotEmpty ||
                message.truncated) &&
            (meta['phase'] == 'final_answer' ||
                meta['forkable'] == true && meta['phase'] != 'commentary')) {
          answer = index;
        }
      }
      final process = [
        for (final (message, meta) in rows.take(answer ?? rows.length))
          if (meta['fileSummary'] == null &&
              (const {'activity', 'reasoning'}.contains(message.role) ||
                  message.role == 'assistant' && meta['phase'] == 'commentary'))
            message.id,
      ];
      if (status == 'completed' && process.isEmpty) continue;
      if (!const {
            'completed',
            'interrupted',
            'failed',
            'canceled',
            'cancelled',
          }.contains(status) &&
          (status != 'inProgress' || process.isEmpty)) {
        continue;
      }
      final startTime = parseNativeChatTime(start),
          endTime = parseNativeChatTime(end);
      final showOutcome =
          answer == null &&
          nativeError.isNotEmpty &&
          const {
            'failed',
            'interrupted',
            'canceled',
            'cancelled',
          }.contains(status) &&
          !rows.any(
            (row) =>
                row.$1.role == 'error' && row.$1.text.trim() == nativeError,
          );
      result.add(
        TurnCompletion(
          id: entry.key,
          status: status,
          anchor: process.firstOrNull ?? rows.last.$1.id,
          process: process,
          answer: answer == null ? null : rows[answer].$1.id,
          startedAt: startTime,
          answerAt: answer == null
              ? null
              : parseNativeChatTime(rows[answer].$2['timestamp']),
          outcome: showOutcome ? nativeError : null,
          outcomeAnchor: showOutcome ? rows.last.$1.id : null,
          elapsed:
              status == 'completed' &&
                  startTime != null &&
                  endTime != null &&
                  !endTime.isBefore(startTime)
              ? endTime.difference(startTime)
              : null,
        ),
      );
    }
    return result;
  }
}

class TurnCompletionRow extends StatefulWidget {
  const TurnCompletionRow({
    super.key,
    required this.turn,
    required this.expanded,
    required this.toggle,
    this.live = false,
    this.processDefault = 'auto',
  });

  final TurnCompletion turn;
  final bool expanded;
  final VoidCallback toggle;
  final bool live;
  final String processDefault;

  @override
  State<TurnCompletionRow> createState() => _TurnCompletionRowState();
}

class _TurnCompletionRowState extends State<TurnCompletionRow> {
  Timer? _clock;
  bool _active = false;
  TurnCompletion get turn => widget.turn;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _active = TickerMode.valuesOf(context).enabled;
    _updateClock();
  }

  @override
  void didUpdateWidget(TurnCompletionRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateClock();
  }

  void _updateClock() {
    if (_active &&
        widget.live &&
        turn.status == 'inProgress' &&
        turn.startedAt != null) {
      _clock ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    } else {
      _clock?.cancel();
      _clock = null;
    }
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  String label(BuildContext context) {
    final start = turn.startedAt;
    final end = widget.live && _active ? DateTime.now() : turn.answerAt;
    final liveDuration = start != null && end != null && !end.isBefore(start)
        ? end.difference(start)
        : null;
    if (turn.status == 'inProgress') {
      return liveDuration == null
          ? words(context, '正在思考与执行…', 'Thinking and working…')
          : _duration(context, liveDuration, completed: false);
    }
    final elapsed = turn.elapsed;
    return switch (turn.status) {
      'failed' => words(context, '运行失败', 'Failed'),
      'interrupted' ||
      'canceled' ||
      'cancelled' => words(context, '已停止', 'Stopped'),
      _ when elapsed == null => words(context, '已完成', 'Completed'),
      _ => _duration(context, elapsed, completed: true),
    };
  }

  String _duration(
    BuildContext context,
    Duration elapsed, {
    required bool completed,
  }) {
    final hours = elapsed.inHours,
        minutes = elapsed.inMinutes % 60,
        seconds = elapsed.inSeconds % 60;
    final chinese =
        '${hours == 0 ? '' : '$hours 小时 '}${hours == 0 && minutes == 0 ? '' : '$minutes 分钟 '}$seconds 秒';
    final english =
        '${hours == 0 ? '' : '$hours hr '}${hours == 0 && minutes == 0 ? '' : '$minutes min '}$seconds sec';
    return words(
      context,
      '${completed ? '已完成，' : ''}用时 $chinese',
      '${completed ? 'Completed in' : 'Took'} $english',
    );
  }

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 12,
      height: 1.6,
      letterSpacing: 0,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: turn.canCollapse(widget.processDefault)
          ? Padding(
              padding: EdgeInsets.only(bottom: widget.expanded ? 18 : 24),
              child: Semantics(
                expanded: widget.expanded,
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    minimumSize: const Size(0, 27),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: widget.toggle,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 4,
                    children: [
                      Flexible(child: Text(label(context), style: style)),
                      Icon(
                        widget.expanded
                            ? Icons.arrow_drop_up
                            : Icons.arrow_drop_down,
                        size: 12,
                      ),
                    ],
                  ),
                ),
              ),
            )
          : Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 22),
              child: Text(label(context), style: style),
            ),
    );
  }
}
