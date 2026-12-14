import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/bridge_repository.dart';
import '../design/bridge_picker.dart';
import '../design/selection_controls.dart';
import 'appearance_settings.dart';
import '../provider_name.dart';
import 'common.dart';

String historyBytes(num bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var amount = bytes.toDouble(), unit = 0;
  while (amount >= 1024 && unit + 1 < units.length) {
    amount /= 1024;
    unit++;
  }
  final number = amount
      .toStringAsFixed(unit == 0 ? 0 : 1)
      .replaceFirst(RegExp(r'\.0$'), '');
  return '$number ${units[unit]}';
}

String _title(BuildContext context) =>
    words(context, '本地数据传输', 'Local data transfer');

String _state(BuildContext context, String value) => switch (value) {
  'preparing' => words(context, '正在准备会话', 'Preparing chats'),
  'prepare-error' => words(context, '准备失败', 'Preparation failed'),
  'ready' => words(context, '准备完成，等待开始', 'Ready to transfer'),
  'running' => words(context, '正在传输', 'Transferring'),
  'paused' => words(context, '已暂停', 'Paused'),
  'completed' => words(context, '传输完成', 'Transfer complete'),
  _ => '',
};

class HistoryTransferEntry extends StatefulWidget {
  const HistoryTransferEntry({
    super.key,
    required this.model,
    required this.computer,
  });
  final BridgeViewModel model;
  final Computer computer;

  @override
  State<HistoryTransferEntry> createState() => _HistoryTransferEntryState();
}

class _HistoryTransferEntryState extends State<HistoryTransferEntry> {
  late final first = widget.model.archiveRepository!.historyCatalog(
    widget.computer,
    '',
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: first,
    builder: (context, snapshot) {
      if (!snapshot.hasData ||
          !widget.model.authenticated ||
          widget.model.computer != widget.computer) {
        return const SizedBox.shrink();
      }
      final colors = Theme.of(context).colorScheme;
      final buttonStyle = TextButton.styleFrom(
        foregroundColor: colors.onSurfaceVariant,
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 8),
      );
      return Padding(
        padding: const EdgeInsets.only(top: 18),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 12,
          runSpacing: 6,
          children: [
            TextButton(
              style: buttonStyle,
              child: Text(_title(context)),
              onPressed: () {
                final navigator = Navigator.of(context, rootNavigator: true);
                navigator.pop();
                unawaited(
                  openHistoryTransfer(
                    navigator.context,
                    widget.model,
                    widget.computer,
                    first: snapshot.data,
                  ),
                );
              },
            ),
            TextButton(
              style: buttonStyle,
              onPressed: () => showHistoryTransferUsage(
                context,
                widget.model,
                widget.computer,
              ),
              child: Text(words(context, '传输用量', 'Transfer usage')),
            ),
          ],
        ),
      );
    },
  );
}

Future<void> showHistoryTransferUsage(
  BuildContext context,
  BridgeViewModel model,
  Computer computer,
) => showDialog<void>(
  context: context,
  barrierColor: const Color(0x660c1626),
  builder: (_) => _TransferUsage(model: model, computer: computer),
);

class _TransferUsage extends StatefulWidget {
  const _TransferUsage({required this.model, required this.computer});
  final BridgeViewModel model;
  final Computer computer;

  @override
  State<_TransferUsage> createState() => _TransferUsageState();
}

class _TransferUsageState extends State<_TransferUsage> {
  late final connection = widget.model.connectionGeneration;
  late final usage = widget.model.archiveRepository!.historyTransferUsage(
    widget.computer,
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.model,
    builder: (context, _) => BridgePicker(
      title: words(context, '传输用量', 'Transfer usage'),
      width: 480,
      child:
          widget.model.connectionGeneration != connection ||
              !widget.model.authenticated
          ? const SizedBox.shrink()
          : FutureBuilder(
              future: usage,
              builder: (context, result) {
                if (result.hasError) {
                  return Text(businessError(context, result.error));
                }
                if (!result.hasData) {
                  return Text(words(context, '正在读取…', 'Loading…'));
                }
                final value = jsonObject(result.data);
                final rows = jsonRows(value['sessions']);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    Text(
                      '${words(context, '合计', 'Total')} ${historyBytes((value['totalBytes'] as num?) ?? 0)}',
                      style: const TextStyle(fontSize: 12, height: 1.6),
                    ),
                    if (value['totalReusedBytes'] case final num reused)
                      Text(
                        '${words(context, '缓存复用', 'Cache reuse')} ${historyBytes(reused)}',
                        style: const TextStyle(fontSize: 12, height: 1.6),
                      ),
                    if (rows.isEmpty)
                      Text(
                        words(context, '暂无会话传输记录。', 'No chat transfers yet.'),
                      )
                    else
                      _UsageTable(rows: rows),
                  ],
                );
              },
            ),
    ),
  );
}

class _UsageTable extends StatelessWidget {
  const _UsageTable({required this.rows});
  final List<Json> rows;

  String _source(BuildContext context, Json row) {
    final family = textValue(row['provider']).split(':').first;
    final provider = Provider.values
        .where((item) => item.name == family)
        .firstOrNull;
    final host = textValue(row['hostLabel']).isNotEmpty
        ? textValue(row['hostLabel'])
        : textValue(row['host']);
    return [
      provider == null ? family : providerName(provider),
      switch (row['method']) {
        'app' => 'APP',
        'cli' => 'CLI',
        'ide' => 'IDE',
        'code' => 'Code',
        'cowork' => 'Cowork',
        _ => '',
      },
      host == 'local' ? words(context, '此电脑', 'This computer') : host,
    ].where((value) => value.isNotEmpty).join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget line(
      List<String> values, {
      bool header = false,
      String? bytes,
    }) => Container(
      decoration: BoxDecoration(
        color: header ? colors.surfaceContainerLow : null,
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      child: Row(
        children: [
          for (var index = 0; index < values.length; index++)
            Expanded(
              flex: const [35, 27, 38][index],
              child: Tooltip(
                message: index == 1 && bytes != null ? bytes : values[index],
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 10,
                  ),
                  child: Text(
                    values[index],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: index == 1 ? TextAlign.right : TextAlign.left,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.25,
                      fontWeight: header ? FontWeight.w700 : FontWeight.w400,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(9),
      ),
      constraints: BoxConstraints(
        maxHeight: (MediaQuery.sizeOf(context).height * .5).clamp(0, 360),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          line([
            words(context, 'Agent 平台与连接方式', 'Agent and connection'),
            words(context, '已同步数据量', 'Data synced'),
            words(context, '聊天名称', 'Chat name'),
          ], header: true),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  for (final row in rows)
                    line([
                      _source(context, row),
                      historyBytes((row['bytes'] as num?) ?? 0),
                      textValue(row['title']).isNotEmpty
                          ? textValue(row['title'])
                          : textValue(row['sessionId']),
                    ], bytes: '${row['bytes'] ?? 0} B'),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> openHistoryTransfer(
  BuildContext context,
  BridgeViewModel model,
  Computer computer, {
  String? first,
}) async {
  if (const {'running', 'paused'}.contains(model.archiveProgress?.state)) {
    model.revealArchivePanel();
    return;
  }
  await showDialog<void>(
    context: context,
    barrierColor: const Color(0x660c1626),
    builder: (_) =>
        _TransferPicker(model: model, computer: computer, first: first),
  );
}

class _TransferPicker extends StatefulWidget {
  const _TransferPicker({
    required this.model,
    required this.computer,
    this.first,
  });
  final BridgeViewModel model;
  final Computer computer;
  final String? first;

  @override
  State<_TransferPicker> createState() => _TransferPickerState();
}

class _TransferPickerState extends State<_TransferPicker> {
  final sessions = <String, Json>{};
  final selected = <String>{};
  List<Json> unavailable = [];
  Provider provider = Provider.codex;
  bool loading = true, applying = false, adjusting = false;
  Object? error;
  late final connection = widget.model.connectionGeneration;

  BridgeViewModel get model => widget.model;
  bool get current =>
      mounted &&
      connection == model.connectionGeneration &&
      model.authenticated &&
      model.foreground &&
      model.computer == widget.computer;

  @override
  void initState() {
    super.initState();
    selected.addAll(widget.model.archiveProgress?.selection ?? const []);
    load(first: widget.first);
  }

  Future<void> load({String? first}) async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      var cursor = '';
      final pages = <String>{};
      do {
        final raw =
            first ??
            await model.archiveRepository!.historyCatalog(
              widget.computer,
              cursor,
            );
        first = null;
        if (!current) return;
        if (raw == null) throw StateError('History transfer is unavailable');
        final page = jsonObject(raw);
        cursor = textValue(page['nextCursor']);
        if (cursor.isNotEmpty && !pages.add(cursor)) {
          throw StateError('History transfer catalog changed');
        }
        setState(() {
          unavailable = jsonRows(page['unavailable']);
          for (final row in jsonRows(page['sessions'])) {
            final id = textValue(row['id']);
            if (RegExp(r'^[a-f0-9]{64}$').hasMatch(id)) sessions[id] = row;
          }
        });
      } while (cursor.isNotEmpty && current);
    } catch (failure) {
      if (current) error = failure;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> apply(
    Future<void> Function() action, {
    bool close = false,
  }) async {
    if (applying || !current) return;
    setState(() {
      applying = true;
      error = null;
    });
    try {
      await action();
      if (mounted &&
          close &&
          current &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (failure) {
      if (mounted) error = failure;
    } finally {
      if (mounted) setState(() => applying = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (context, _) {
      final progress = current ? model.archiveProgress : null;
      final state = progress?.state;
      final preparing = state == 'preparing' && !adjusting;
      final ready = state == 'ready' && !adjusting;
      final active = state == 'running' || state == 'paused';
      final conditions = model.archiveConditions;
      final metered = conditions?.unmetered == false;
      final freeBytes = conditions?.freeBytes;
      final shortage =
          ready && freeBytes != null && freeBytes < progress!.expectedBytes
          ? progress.expectedBytes - freeBytes
          : 0;
      final rows = sessions.entries
          .where((row) => row.value['client'] == provider.name)
          .toList();
      final title = _title(context);
      final status = !current
          ? words(context, '请重新连接网关', 'Reconnect to the gateway')
          : error != null
          ? businessError(context, error)
          : preparing
          ? '${_state(context, 'preparing')} ${progress!.preparedCount}/${progress.selectedCount}'
          : state == 'prepare-error'
          ? progress!.error
          : !ready && !active && loading
          ? words(context, '正在读取全部会话…', 'Loading all chats…')
          : !ready &&
                !active &&
                unavailable.any((row) => row['client'] == provider.name)
          ? words(
              context,
              '部分接入读取失败，请稍后重试',
              'Some connections could not be read. Please retry.',
            )
          : !ready && !active && rows.isEmpty
          ? words(context, '暂无可传输的会话', 'No chats available to transfer')
          : '';
      final colors = Theme.of(context).colorScheme;
      final accent = ChatAppearanceScope.of(context).actionAccent;
      Widget plain(String label, VoidCallback? onTap) => TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          foregroundColor: colors.primary,
          padding: const EdgeInsets.all(8),
          minimumSize: const Size(0, 31),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: TextStyle(
            fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
            fontSize: 12,
            height: 1.25,
          ),
        ),
        child: Text(label),
      );
      Widget primary(String label, VoidCallback? onTap) => SizedBox(
        width: double.infinity,
        child: FilledButton(
          onPressed: onTap,
          style: FilledButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: ChatAppearanceScope.of(context).actionInk,
            disabledBackgroundColor: accent.withValues(alpha: .45),
            disabledForegroundColor: Colors.white,
            minimumSize: const Size.fromHeight(41),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(9),
            ),
            textStyle: TextStyle(
              fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
              fontSize: 14,
              fontWeight: FontWeight.w600,
              height: 1.5,
            ),
          ),
          child: Text(label, textAlign: TextAlign.center),
        ),
      );
      return _TransferDialog(
        title: title,
        minimize: preparing || ready || active
            ? () => Navigator.pop(context)
            : null,
        ready: ready,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (preparing)
              Text(
                words(
                  context,
                  '正在准备会话，可以最小化后继续聊天',
                  'Preparing chats. Minimize this window to continue chatting.',
                ),
              ),
            if (ready) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      words(context, '预计最多下载', 'Maximum download size'),
                      style: const TextStyle(fontSize: 14, height: 1.2),
                    ),
                  ),
                  Text(
                    historyBytes(progress!.expectedBytes),
                    style: const TextStyle(fontSize: 14, height: 1.2),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Text(
                words(
                  context,
                  '已完整保存的内容会自动跳过，实际下载量可能更少。',
                  'Fully saved content is skipped automatically, so the actual download may be smaller.',
                ),
                style: const TextStyle(fontSize: 12, height: 1.6),
              ),
              if (shortage > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    words(
                      context,
                      '空间还差 ${historyBytes(shortage)}',
                      '${historyBytes(shortage)} more space needed',
                    ),
                    style: const TextStyle(fontSize: 12, height: 1.6),
                  ),
                ),
            ] else if (active) ...[
              Text(_state(context, state!)),
              Text(
                '${historyBytes(progress!.processedBytes)} / ${historyBytes(progress.expectedBytes)}',
              ),
            ] else if (!preparing && current) ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: colors.outlineVariant),
                  ),
                ),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    spacing: 6,
                    children: [
                      for (final client in Provider.values)
                        Semantics(
                          selected: provider == client,
                          child: TextButton(
                            onPressed: applying
                                ? null
                                : () => setState(() => provider = client),
                            style: TextButton.styleFrom(
                              backgroundColor: provider == client
                                  ? colors.primaryContainer
                                  : Colors.transparent,
                              foregroundColor: provider == client
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                              minimumSize: const Size(0, 36),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 7,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                              textStyle: TextStyle(
                                fontFamily: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.fontFamily,
                                fontSize: 13,
                                height: 1.2,
                              ),
                            ),
                            child: Text(
                              '${providerName(client)} (${sessions.values.where((row) => row['client'] == client.name).length})',
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  words(
                    context,
                    '已选择 ${selected.length} 个',
                    '${selected.length} selected',
                  ),
                  style: const TextStyle(fontSize: 12, height: 1.6),
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: plain(
                  words(context, '全选当前 Agent', 'Select all in this Agent'),
                  loading || applying || rows.isEmpty
                      ? null
                      : () => setState(
                          () => selected.addAll(rows.map((row) => row.key)),
                        ),
                ),
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .45,
                ),
                child: ListView(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  children: [
                    for (final row in rows)
                      InkWell(
                        key: ValueKey(('transfer-session', row.key)),
                        onTap: applying
                            ? null
                            : () => setState(() {
                                if (!selected.add(row.key)) {
                                  selected.remove(row.key);
                                }
                              }),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            vertical: 12,
                            horizontal: 2,
                          ),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(color: colors.outlineVariant),
                            ),
                          ),
                          child: Row(
                            spacing: 12,
                            children: [
                              BridgeCheckbox(
                                value: selected.contains(row.key),
                                onChanged: applying
                                    ? null
                                    : (value) => setState(() {
                                        if (value) {
                                          selected.add(row.key);
                                        } else {
                                          selected.remove(row.key);
                                        }
                                      }),
                                activeColor: accent,
                                size: 18,
                              ),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  spacing: 4,
                                  children: [
                                    Text(
                                      textValue(row.value['title']),
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                        height: 16 / 13,
                                      ),
                                    ),
                                    Text(
                                      '${providerName(provider)} · ${row.value['host'] == 'local' ? words(context, '此电脑', 'This computer') : textValue(row.value['host'])}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        height: 13 / 11,
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (error != null)
                plain(
                  words(context, '重试读取', 'Retry loading'),
                  loading ? null : () => load(),
                ),
            ],
            if (ready && progress!.failedSessions > 0)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  '${words(context, '部分会话读取失败', 'Some chats could not be read')} · ${progress.failedSessions}',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            if (ready && progress!.incompleteSessions > 0)
              Text(
                '${words(context, '当前回合有未同步内容，稍后可补传', 'This turn has unsynced content. Transfer it again later.')} (${progress.incompleteSessions})',
                style: const TextStyle(fontSize: 12),
              ),
            if (status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  status,
                  style: const TextStyle(fontSize: 12, height: 1.6),
                ),
              ),
            if (!preparing && !active) ...[
              const SizedBox(height: 16),
              if (ready) ...[
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: applying
                        ? null
                        : () => apply(() async {
                            await model.controlArchive(
                              HistoryTransferControl.adjust,
                            );
                            if (current) setState(() => adjusting = true);
                          }),
                    style: TextButton.styleFrom(
                      backgroundColor: colors.surfaceContainerHighest,
                      foregroundColor: colors.onSurface,
                      minimumSize: const Size(0, 22),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: TextStyle(
                        fontFamily: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.fontFamily,
                        fontSize: 13,
                        height: 18 / 13,
                      ),
                    ),
                    child: Text(words(context, '调整选择', 'Adjust selection')),
                  ),
                ),
                const SizedBox(height: 8),
                primary(
                  shortage > 0
                      ? metered
                            ? words(
                                context,
                                '使用当前网络先传一部分',
                                'Transfer what fits using this network',
                              )
                            : words(context, '先传一部分', 'Transfer what fits')
                      : metered
                      ? words(context, '使用当前网络开始传输', 'Start using this network')
                      : words(context, '开始传输', 'Start transfer'),
                  applying || !current || conditions?.available != true
                      ? null
                      : () => apply(
                          () => model.controlArchive(
                            HistoryTransferControl.start,
                            allowMetered: metered ? conditions!.epoch : null,
                          ),
                          close: true,
                        ),
                ),
              ] else
                primary(
                  words(context, '查看下载量', 'Review download size'),
                  !current || loading || applying || selected.isEmpty
                      ? null
                      : () {
                          setState(() => adjusting = false);
                          unawaited(
                            apply(
                              () => model.prepareArchive(
                                widget.computer,
                                selected.toList(),
                              ),
                            ),
                          );
                        },
                ),
            ],
          ],
        ),
      );
    },
  );
}

class HistoryTransferPanel extends StatefulWidget {
  const HistoryTransferPanel({
    super.key,
    required this.model,
    required this.computer,
    required this.progress,
    this.obstacles = const [],
  });
  final List<Rect> obstacles;
  final BridgeViewModel model;
  final Computer computer;
  final HistoryTransferProgress progress;

  @override
  State<HistoryTransferPanel> createState() => _HistoryTransferPanelState();
}

class _HistoryTransferPanelState extends State<HistoryTransferPanel> {
  bool collapsed = false, busy = false;
  Offset? _dragged;
  final _viewportKey = GlobalKey();
  final _panelKey = GlobalKey();
  double _expandedHeight = 0;

  Offset _currentPosition() {
    final panel = _panelKey.currentContext!.findRenderObject()! as RenderBox;
    final viewport =
        _viewportKey.currentContext!.findRenderObject()! as RenderBox;
    return panel.localToGlobal(Offset.zero, ancestor: viewport);
  }

  KeyEventResult _moveWithKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final delta = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => const Offset(-16, 0),
      LogicalKeyboardKey.arrowRight => const Offset(16, 0),
      LogicalKeyboardKey.arrowUp => const Offset(0, -16),
      LogicalKeyboardKey.arrowDown => const Offset(0, 16),
      _ => null,
    };
    if (delta == null) return KeyEventResult.ignored;
    setState(() => _dragged = _currentPosition() + delta);
    return KeyEventResult.handled;
  }

  DateTime? _sampleAt;
  int _sampleBytes = 0;
  double _rate = 0;
  late int _revealVersion = widget.model.archivePanelReveal;
  @override
  void didUpdateWidget(covariant HistoryTransferPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_revealVersion != widget.model.archivePanelReveal) {
      _revealVersion = widget.model.archivePanelReveal;
      collapsed = false;
    }
    final now = DateTime.now();
    if (widget.progress.state != 'running' ||
        oldWidget.progress.state != 'running') {
      _rate = 0;
      _sampleAt = now;
      _sampleBytes = widget.progress.downloadedBytes;
    } else if (_sampleAt == null ||
        now.difference(_sampleAt!).inMilliseconds >= 500) {
      _rate = _sampleAt == null
          ? 0
          : ((widget.progress.downloadedBytes - _sampleBytes) *
                    1000 /
                    now.difference(_sampleAt!).inMilliseconds)
                .clamp(0, double.infinity);
      _sampleAt = now;
      _sampleBytes = widget.progress.downloadedBytes;
    }
  }

  Future<void> control(
    HistoryTransferControl action, {
    String? allowMetered,
  }) async {
    setState(() => busy = true);
    try {
      await widget.model.controlArchive(action, allowMetered: allowMetered);
    } catch (error) {
      if (mounted) showFailure(context, error);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final progress = widget.progress, state = progress.state;
    if (_state(context, state).isEmpty) return const SizedBox.shrink();
    final waiting = widget.model.archiveWait;
    final conditions = widget.model.archiveConditions;
    final status = switch (waiting) {
      'offline' => words(context, '等待连接网关', 'Waiting for the gateway'),
      'network' => words(context, '等待 Wi-Fi', 'Waiting for Wi-Fi'),
      _ =>
        state == 'paused' && progress.pauseReason == 'space'
            ? words(context, '空间不足，已暂停', 'Paused, not enough space')
            : state == 'paused' && progress.pauseReason == 'error'
            ? words(context, '传输中断，点击继续', 'Transfer interrupted, tap Continue')
            : _state(context, state),
    };
    final preparing = state == 'preparing',
        ready = state == 'ready',
        finished = state == 'completed';
    final total = preparing || ready ? 0 : progress.expectedBytes;
    final done = progress.processedBytes.clamp(0, total);
    final fraction = total > 0 ? done / total : 0.0;
    final colors = Theme.of(context).colorScheme;
    final family = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    final narrow = MediaQuery.sizeOf(context).width <= 720;
    Widget button(
      String label,
      VoidCallback? action, {
      bool accent = false,
      double font = 12,
    }) => TextButton(
      onPressed: busy ? null : action,
      style: TextButton.styleFrom(
        foregroundColor: accent ? colors.primary : colors.onSurface,
        minimumSize: Size(0, narrow ? 40 : 36),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle: TextStyle(fontFamily: family, fontSize: font, height: 1.5),
      ),
      child: Text(label),
    );
    final note = state == 'prepare-error'
        ? progress.error
        : preparing
        ? words(
            context,
            '准备期间可以返回聊天，完成后在这里继续',
            'You can return to your chat while preparation continues.',
          )
        : ready
        ? words(
            context,
            '已准备就绪，查看下载量后开始传输',
            'Ready. Review the download size to start.',
          )
        : finished
        ? words(context, '已保存到手机', 'Saved to phone')
        : '${words(context, '待处理', 'Remaining')} ${historyBytes(total - done)}';
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.max(
          0.0,
          math.min(constraints.maxWidth - 24, collapsed ? 230.0 : 340.0),
        );
        final panelLeft = constraints.maxWidth - width - 12;
        var bottom = constraints.maxHeight - 12;
        for (final rect in widget.obstacles) {
          if (!rect.isEmpty &&
              rect.right > panelLeft &&
              rect.bottom > 0 &&
              rect.top > 0) {
            bottom = math.min(bottom, rect.top - 10);
          }
        }
        final compact =
            collapsed ||
            narrow &&
                _dragged == null &&
                bottom < math.max(215, _expandedHeight + 8);
        if (narrow && !compact && _dragged == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final height = _panelKey.currentContext?.size?.height;
            if (!mounted || height == null || height == _expandedHeight) return;
            _expandedHeight = height;
            if (bottom < height + 8) setState(() {});
          });
        }
        return CustomSingleChildLayout(
          key: _viewportKey,
          delegate: _TransferPanelLayout(
            width: width,
            bottom: bottom,
            dragged: _dragged,
          ),
          child: SizedBox(
            key: _panelKey,
            width: width,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(narrow ? 12 : 14),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x22000000),
                    offset: Offset(0, 8),
                    blurRadius: 32,
                  ),
                ],
              ),
              child: Material(
                key: const Key('history-transfer-card'),
                color: Theme.of(context).scaffoldBackgroundColor,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(narrow ? 12 : 14),
                  side: BorderSide(color: colors.outlineVariant),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(1),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerLow,
                          border: compact
                              ? null
                              : Border(
                                  bottom: BorderSide(
                                    color: colors.outlineVariant,
                                  ),
                                ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Focus(
                                onKeyEvent: _moveWithKey,
                                child: GestureDetector(
                                  key: const Key('history-transfer-drag'),
                                  behavior: HitTestBehavior.opaque,
                                  onPanStart: (_) =>
                                      _dragged = _currentPosition(),
                                  onPanUpdate: (event) => setState(
                                    () => _dragged = _dragged! + event.delta,
                                  ),
                                  onTap: () =>
                                      setState(() => collapsed = !collapsed),
                                  child: Container(
                                    constraints: BoxConstraints(
                                      minHeight: narrow ? 40 : 36,
                                    ),
                                    alignment: Alignment.centerLeft,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(8),
                                      gradient: LinearGradient(
                                        colors: [
                                          colors.primaryContainer,
                                          colors.primaryContainer,
                                          Colors.transparent,
                                          Colors.transparent,
                                        ],
                                        stops: [0, fraction, fraction, 1],
                                      ),
                                    ),
                                    child: Text(
                                      '↓ $status${preparing
                                          ? ' · ${progress.preparedCount}/${progress.selectedCount}'
                                          : total > 0
                                          ? ' · ${(fraction * 100).floor()}%'
                                          : ''}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontFamily: family,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        height: 1.5,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 36,
                              child: Tooltip(
                                message: words(
                                  context,
                                  compact ? '展开下载浮窗' : '收起下载浮窗',
                                  compact
                                      ? 'Expand download panel'
                                      : 'Collapse download panel',
                                ),
                                child: button(
                                  compact ? '+' : '−',
                                  () => setState(() => collapsed = !collapsed),
                                  font: 18,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!compact)
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            narrow ? 14 : 16,
                            narrow ? 11 : 13,
                            narrow ? 14 : 16,
                            narrow ? 9 : 11,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                progress.title.isEmpty || ready
                                    ? _title(context)
                                    : progress.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  height: 1.5,
                                  color: colors.onSurface,
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: 13,
                                  bottom: 8,
                                ),
                                child: Text(
                                  status,
                                  style: TextStyle(
                                    fontSize: 11,
                                    height: 1.5,
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: LinearProgressIndicator(
                                  minHeight: 5,
                                  value: preparing
                                      ? null
                                      : finished
                                      ? 1
                                      : fraction.clamp(0, .99),
                                  backgroundColor: colors.outlineVariant,
                                  color: ChatAppearanceScope.of(context)
                                      .actionAccent,
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.only(top: 7),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        preparing
                                            ? '${progress.preparedCount} / ${progress.selectedCount} ${words(context, '个会话', 'chats')}'
                                            : '${historyBytes(done)} / ${historyBytes(total)}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          height: 1.5,
                                          color: colors.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                    if (state == 'running')
                                      Text(
                                        '${historyBytes(_rate)}/s',
                                        style: TextStyle(
                                          fontSize: 11,
                                          height: 1.5,
                                          color: colors.onSurfaceVariant,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
                                child: Text(
                                  [
                                    note,
                                    if (progress.clearedItems > 0)
                                      words(
                                        context,
                                        '部分内容已手动清理',
                                        'Some content was manually cleared',
                                      ),
                                    if (progress.failedSessions > 0)
                                      words(
                                        context,
                                        '部分会话读取失败',
                                        'Some chats could not be read',
                                      ),
                                    if (progress.incompleteSessions > 0)
                                      words(
                                        context,
                                        '当前回合有未同步内容，稍后可补传',
                                        'This turn has unsynced content. Transfer it again later.',
                                      ),
                                  ].join(' · '),
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.5,
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              Wrap(
                                alignment: WrapAlignment.end,
                                spacing: 4,
                                children: [
                                  if (preparing ||
                                      ready ||
                                      state == 'prepare-error')
                                    button(
                                      words(context, '查看任务', 'View task'),
                                      () => openHistoryTransfer(
                                        context,
                                        widget.model,
                                        widget.computer,
                                      ),
                                      accent: true,
                                    ),
                                  if (state == 'running' && waiting == null)
                                    button(
                                      words(context, '暂停', 'Pause'),
                                      () =>
                                          control(HistoryTransferControl.pause),
                                      accent: true,
                                    ),
                                  if (state == 'paused' || waiting != null)
                                    button(
                                      waiting == 'network'
                                          ? words(
                                              context,
                                              '使用当前网络继续',
                                              'Continue using this network',
                                            )
                                          : words(context, '继续', 'Continue'),
                                      conditions?.available != true
                                          ? null
                                          : () => control(
                                              HistoryTransferControl.resume,
                                              allowMetered:
                                                  conditions?.unmetered == false
                                                  ? conditions?.epoch
                                                  : null,
                                            ),
                                    ),
                                  if (state == 'paused' || state == 'running')
                                    button(
                                      words(context, '取消传输', 'Cancel transfer'),
                                      () => control(
                                        HistoryTransferControl.cancel,
                                      ),
                                    ),
                                  if (finished || state == 'prepare-error')
                                    button(
                                      words(context, '关闭', 'Close'),
                                      () => control(
                                        HistoryTransferControl.dismiss,
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TransferPanelLayout extends SingleChildLayoutDelegate {
  const _TransferPanelLayout({
    required this.width,
    required this.bottom,
    this.dragged,
  });
  final double width, bottom;
  final Offset? dragged;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: width,
        maxHeight: math.max(0, constraints.maxHeight - 16),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    (dragged?.dx ?? size.width - childSize.width - 12).clamp(
      12.0,
      math.max(12.0, size.width - childSize.width - 12),
    ),
    (dragged?.dy ?? bottom - childSize.height).clamp(
      8.0,
      math.max(8.0, size.height - childSize.height - 8),
    ),
  );

  @override
  bool shouldRelayout(_TransferPanelLayout oldDelegate) =>
      width != oldDelegate.width ||
      bottom != oldDelegate.bottom ||
      dragged != oldDelegate.dragged;
}

class _TransferDialog extends StatelessWidget {
  const _TransferDialog({
    required this.title,
    required this.child,
    required this.minimize,
    required this.ready,
  });
  final String title;
  final Widget child;
  final VoidCallback? minimize;
  final bool ready;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 17, vertical: 18),
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 550,
          maxHeight: MediaQuery.sizeOf(context).height * .85,
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: EdgeInsets.all(
              MediaQuery.sizeOf(context).width <= 720 ? 21 : 23,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: minimize,
                      style: TextButton.styleFrom(
                        foregroundColor: colors.primary,
                        disabledForegroundColor: colors.primary.withValues(
                          alpha: .45,
                        ),
                        padding: const EdgeInsets.all(8),
                        minimumSize: const Size(0, 36),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: TextStyle(
                          fontFamily: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.fontFamily,
                          fontSize: 12,
                        ),
                      ),
                      child: Text(words(context, '最小化', 'Minimize')),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      tooltip: MaterialLocalizations.of(context)
                          .closeButtonTooltip,
                      icon: const Icon(Icons.close, size: 22),
                      style: IconButton.styleFrom(
                        minimumSize: const Size(36, 40),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      padding: const EdgeInsets.all(8),
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 40,
                      ),
                    ),
                  ],
                ),
                SizedBox(height: ready ? 20 : 13),
                child,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
