import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/chat_quota.dart';
import '../../data/bridge_repository.dart';
import 'common.dart';
import 'offline_inspection.dart';

String _percent(QuotaWindow row) => row.remainingPercent == null
    ? '—'
    : '${formatQuotaNumber(row.remainingPercent!)}%';

String _duration(BuildContext context, QuotaWindow row) =>
    row.duration.isNotEmpty
    ? row.duration
    : words(context, '额度窗口', 'Usage window');

String _time(BuildContext context, DateTime value) {
  final format = MaterialLocalizations.of(context);
  return '${format.formatCompactDate(value)} ${format.formatTimeOfDay(TimeOfDay.fromDateTime(value))}';
}

String _countdown(BuildContext context, QuotaWindow row) {
  final reset = row.reset;
  if (reset == null) return '';
  final minutes = (reset.difference(DateTime.now()).inSeconds / 60).ceil();
  if (minutes <= 0) return words(context, '等待刷新', 'Waiting for refresh');
  final duration = [
    if (minutes >= 1440) '${minutes ~/ 1440}d',
    if (minutes % 1440 >= 60) '${minutes % 1440 ~/ 60}h',
    if (minutes % 60 > 0) '${minutes % 60}m',
  ].join(' ');
  return words(context, '约 $duration后恢复', 'About $duration until reset');
}

String _quantity(BuildContext context, QuotaWindow row) {
  final remaining = row.remaining;
  if (remaining == null) return '';
  final format = MaterialLocalizations.of(context);
  String number(num value) => value == value.roundToDouble()
      ? format.formatDecimal(value.toInt())
      : formatQuotaNumber(value);
  return [
    number(remaining),
    if (row.total case final total?) '/ ${number(total)}',
    row.unit,
  ].where((part) => part.isNotEmpty).join(' ');
}

String _resetDescription(BuildContext context, QuotaWindow row) {
  final reset = row.reset;
  if (reset == null && row.resetNote.isNotEmpty) return row.resetNote;
  final label = words(context, '恢复时间：', 'Resets at: ');
  return reset == null
      ? '$label${words(context, '暂未提供', 'Not available')}'
      : '$label${_time(context, reset)} · ${_countdown(context, row)}';
}

String quotaBadgeLabel(BuildContext context, QuotaWindow row) => [
  _duration(context, row),
  row.remainingPercent == null
      ? words(context, '暂未提供', 'Not available')
      : words(context, '剩余 ${_percent(row)}', '${_percent(row)} remaining'),
  _quantity(context, row),
  if (row.reset case final reset?)
    words(
      context,
      '恢复时间：${_time(context, reset)}',
      'Resets: ${_time(context, reset)}',
    )
  else
    row.resetNote,
].where((part) => part.isNotEmpty).join(' · ');

class QuotaBadges extends StatelessWidget {
  const QuotaBadges(
    this.rows, {
    super.key,
    this.stale = false,
    this.icons = true,
    this.labels = true,
    this.columns,
  });
  final List<QuotaWindow> rows;
  final bool stale, icons, labels;
  final List<String>? columns;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final tight = MediaQuery.sizeOf(context).width <= 420;
    final slots = columns;
    final widths = slots == null
        ? null
        : tight
        ? 68.0
        : 76.0;
    final size = tight ? 10.0 : 11.0;
    final byColumn = {for (final row in rows) row.column: row};
    final values = slots?.map((column) => byColumn[column]) ?? rows;
    return Opacity(
      opacity: stale ? .6 : 1,
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: slots == null
            ? 7
            : tight
            ? 4
            : 6,
        runSpacing: 4,
        children: [
          for (final row in values)
            if (row == null)
              SizedBox(
                width: MediaQuery.textScalerOf(context).scale(widths!),
                height: 14,
              )
            else
              Tooltip(
                message: quotaBadgeLabel(context, row),
                child: SizedBox(
                  width: widths == null
                      ? null
                      : MediaQuery.textScalerOf(context).scale(widths),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.end,
                    spacing: tight || slots == null ? 3 : 4,
                    children: [
                      if (icons)
                        CustomPaint(
                          size: const Size.square(14),
                          painter: _QuotaRing(row.remainingPercent, colors),
                        ),
                      if (labels) ...[
                        Flexible(
                          child: Text(
                            _duration(context, row),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: size,
                              height: 1.4,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Text(
                          _percent(row),
                          style: TextStyle(
                            fontSize: size,
                            height: 1.4,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

class _QuotaRing extends CustomPainter {
  const _QuotaRing(this.percentage, this.colors);
  final num? percentage;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final value = percentage;
    final stroke = Paint()..style = PaintingStyle.stroke;
    if (value == null) {
      stroke
        ..color = colors.onSurfaceVariant
        ..strokeWidth = 1;
      for (var segment = 0; segment < 8; segment++) {
        canvas.drawArc(
          rect.deflate(.5),
          math.pi * segment / 4,
          math.pi / 9,
          false,
          stroke,
        );
      }
      return;
    }
    stroke
      ..color = colors.outlineVariant
      ..strokeWidth = 2.7;
    canvas.drawCircle(rect.center, size.width / 2 - 1.35, stroke);
    if (value > 0) {
      stroke.color = value < 20 ? const Color(0xffb7791f) : colors.primary;
      canvas.drawArc(
        rect.deflate(1.35),
        -math.pi / 2,
        math.pi * value / 50,
        false,
        stroke,
      );
    }
  }

  @override
  bool shouldRepaint(_QuotaRing oldDelegate) =>
      oldDelegate.percentage != percentage || oldDelegate.colors != colors;
}

class _QuotaDash extends CustomPainter {
  const _QuotaDash(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (var x = 0.0; x < size.width; x += 6) {
      canvas.drawRect(
        Rect.fromLTWH(x, 0, math.min(3, size.width - x), 1),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_QuotaDash oldDelegate) => oldDelegate.color != color;
}

class QuotaSummary extends StatelessWidget {
  const QuotaSummary({super.key, required this.value, this.models = const []});
  final ChatQuota value;
  final List<Json> models;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final tier = textValue(value.summary['tier']);
    final credit = textValue(value.summary['credits']);
    final pools = value.pools;
    final windows =
        {
          for (final pool in pools)
            for (final row in pool.windows) row.column: row,
        }.values.toList()..sort(
          (first, second) => (first.minutes ?? double.infinity).compareTo(
            second.minutes ?? double.infinity,
          ),
        );
    final columns = windows.map((window) => window.column).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        if (tier.isNotEmpty)
          Text(
            tier,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        if (pools.isNotEmpty)
          Column(
            spacing: 7,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, pool) in pools.indexed)
                _QuotaPoolCard(
                  key: ValueKey((pool.id.isEmpty ? pool.name : pool.id, index)),
                  pool: pool,
                  columns: columns,
                  stale: value.stale,
                ),
            ],
          ),
        if (pools.isEmpty) ...[
          for (final item in value.legacy)
            if (!models.any(
              (model) =>
                  model['name'] == item['name'] &&
                  textValue(model['quotaTag']).isNotEmpty,
            ))
              Text(
                [item['name'], item['val'], item['note']]
                    .whereType<String>()
                    .where((part) => part.isNotEmpty)
                    .join(' · '),
                style: const TextStyle(fontSize: 12),
              ),
          if (credit.isNotEmpty)
            Text(credit, style: const TextStyle(fontSize: 12)),
        ],
        if (value.stale && value.visible)
          Text(
            words(
              context,
              '保留上次结果，数据尚未更新',
              'Showing the last result; data has not been updated',
            ),
            style: const TextStyle(fontSize: 12),
          ),
        if (value.checkedAt case final checked?)
          Text(
            '${words(context, '额度更新于：', 'Quota updated: ')}${_time(context, checked)}',
            style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
          ),
      ],
    );
  }
}

class _QuotaPoolCard extends StatefulWidget {
  const _QuotaPoolCard({
    super.key,
    required this.pool,
    required this.columns,
    required this.stale,
  });

  final QuotaPool pool;
  final List<String> columns;
  final bool stale;

  @override
  State<_QuotaPoolCard> createState() => _QuotaPoolCardState();
}

class _QuotaPoolCardState extends State<_QuotaPoolCard> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final pool = widget.pool;
    final tight = MediaQuery.sizeOf(context).width <= 420;
    final padding = EdgeInsets.all(tight ? 8 : 10);
    final shape = RoundedRectangleBorder(
      side: BorderSide(color: colors.outlineVariant),
      borderRadius: BorderRadius.circular(10),
    );
    return Material(
      color: colors.surface,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: expanded,
            child: InkWell(
              onTap: () => setState(() => expanded = !expanded),
              child: Padding(
                padding: padding.add(const EdgeInsets.all(1)),
                child: Column(
                  spacing: 5,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    LayoutBuilder(
                      builder: (context, bounds) => Row(
                        spacing: tight ? 7 : 10,
                        children: [
                          Expanded(
                            child: Row(
                              spacing: 6,
                              children: [
                                Transform.rotate(
                                  angle: expanded ? math.pi / 2 : 0,
                                  child: const Text(
                                    '›',
                                    style: TextStyle(
                                      fontSize: 13,
                                      height: 16 / 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    pool.name.isEmpty
                                        ? words(
                                            context,
                                            '官方账号额度',
                                            'Official account quota',
                                          )
                                        : pool.name,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      height: 16 / 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: bounds.maxWidth * .66,
                            ),
                            child: QuotaBadges(
                              pool.windows,
                              stale: widget.stale,
                              columns: widget.columns,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (pool.windows.isNotEmpty)
                      Text(
                        pool.windows
                            .map(
                              (window) => [
                                _duration(context, window),
                                _countdown(context, window),
                              ].where((part) => part.isNotEmpty).join(' '),
                            )
                            .join(' · '),
                        style: TextStyle(
                          fontSize: 11,
                          height: 13 / 11,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (expanded)
            Padding(
              padding: (padding + const EdgeInsets.all(1)).copyWith(
                top: 10 - padding.top,
              ),
              child: Column(
                spacing: 8,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: double.infinity,
                    height: 1,
                    child: CustomPaint(
                      painter: _QuotaDash(colors.outlineVariant),
                    ),
                  ),
                  for (final row in pool.windows)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Wrap(
                          spacing: 10,
                          runSpacing: 4,
                          children: [
                            Text(
                              '${_duration(context, row)} · ${row.remainingPercent == null ? words(context, '暂未提供', 'Not available') : words(context, '剩余 ${_percent(row)}', '${_percent(row)} remaining')}',
                              style: const TextStyle(
                                fontSize: 12,
                                height: 15 / 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (row.remainingPercent case final percent?)
                              Text(
                                '${words(context, '已用', 'Used')} ${formatQuotaNumber((1000 - (percent * 10).round()) / 10)}%',
                                style: const TextStyle(
                                  fontSize: 12,
                                  height: 15 / 12,
                                ),
                              ),
                            if (_quantity(context, row) case final quantity
                                when quantity.isNotEmpty)
                              Text(
                                quantity,
                                style: const TextStyle(
                                  fontSize: 12,
                                  height: 15 / 12,
                                ),
                              ),
                          ],
                        ),
                        Text(
                          _resetDescription(context, row),
                          style: TextStyle(
                            fontSize: 10,
                            height: 1.2,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  if (pool.models.isNotEmpty)
                    Padding(
                      padding: EdgeInsets.zero,
                      child: Text(
                        '${words(context, '共用模型：', 'Shared models: ')}${pool.models.join('、')}',
                        style: const TextStyle(fontSize: 12, height: 1.6),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

Future<void> openChatQuota(BuildContext context, SessionBusiness scope) =>
    inspectingOffline(scope)
    ? openOfflineInspection(context, scope, models: false)
    : showDialog<void>(
        context: context,
        barrierColor: const Color(0x660c1626),
        builder: (_) => _QuotaDialog(scope: scope),
      );

class _QuotaDialog extends StatefulWidget {
  const _QuotaDialog({required this.scope});
  final SessionBusiness scope;

  @override
  State<_QuotaDialog> createState() => _QuotaDialogState();
}

class _QuotaDialogState extends State<_QuotaDialog> {
  bool loading = false;
  Object? error;
  SessionBusiness get scope => widget.scope;

  @override
  void initState() {
    super.initState();
    load(false);
  }

  Future<void> load(bool refresh) async {
    if (loading || !scope.current) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      if (scope.localOnly) {
        await scope.read(SessionResource.accountQuota);
      } else {
        await scope.model.loadChatQuota(scope.snapshot, refresh: refresh);
      }
    } catch (failure) {
      if (mounted) error = failure;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: scope.model,
    builder: (context, _) {
      final value = scope.localOnly
          ? null
          : scope.model.chatQuota(scope.snapshot);
      final warning = error ?? value?.error;
      final size = MediaQuery.sizeOf(context);
      final narrow = size.width <= 720;
      final colors = Theme.of(context).colorScheme;
      return Dialog(
        key: const Key('quota-dialog'),
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        insetPadding: const EdgeInsets.symmetric(horizontal: 17, vertical: 16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: colors.outlineVariant),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 520,
            maxHeight: size.height * (narrow ? .9 : .85),
          ),
          child: Padding(
            padding: EdgeInsets.all(narrow ? 21 : 23),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        words(context, '剩余额度', 'Remaining quota'),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: MaterialLocalizations.of(context)
                          .closeButtonTooltip,
                      onPressed: () => Navigator.pop(context),
                      style: IconButton.styleFrom(
                        minimumSize: const Size(36, 40),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      constraints: const BoxConstraints.tightFor(
                        width: 36,
                        height: 40,
                      ),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.close, size: 18),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (value?.visible == true)
                          QuotaSummary(
                            value: error != null
                                ? value!.withError(error!)
                                : value!,
                          )
                        else
                          Text(
                            loading
                                ? words(context, '正在读取额度…', 'Loading usage…')
                                : words(
                                    context,
                                    '暂未提供额度信息',
                                    'Usage limits are not available yet',
                                  ),
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        if (warning != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              businessError(context, warning),
                              style: TextStyle(color: colors.error),
                            ),
                          ),
                        const SizedBox(height: 18),
                        OutlinedButton(
                          onPressed: !scope.current || loading
                              ? null
                              : () => load(true),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: colors.onSurfaceVariant,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 7,
                            ),
                            minimumSize: const Size(0, 32),
                            side: BorderSide(color: colors.outlineVariant),
                            textStyle: TextStyle(
                              fontFamily: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.fontFamily,
                              fontSize: 11,
                              height: 1.4,
                            ),
                          ),
                          child: Text(words(context, '刷新额度', 'Refresh quota')),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
