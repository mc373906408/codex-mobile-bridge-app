import 'package:flutter/material.dart';

import 'common.dart';

class GitPanelHeader extends StatelessWidget {
  const GitPanelHeader({
    super.key,
    required this.title,
    required this.subtitle,
    required this.mode,
    required this.selectMode,
    required this.refresh,
  });
  final String title, subtitle;
  final int mode;
  final ValueChanged<int>? selectMode;
  final VoidCallback? refresh;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final viewport = MediaQuery.sizeOf(context);
    final narrow = viewport.width <= 720, short = viewport.height <= 500;
    final family = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: narrow || short ? 12 : 20,
            vertical: short ? 6 : 12,
          ),
          child: Row(
            spacing: 12,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 5,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        height: 18 / 15,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0,
                      ),
                    ),
                    if (!short)
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 14 / 12,
                          color: colors.onSurfaceVariant,
                          letterSpacing: 0,
                        ),
                      ),
                  ],
                ),
              ),
              OutlinedButton(
                onPressed: refresh,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 40),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  backgroundColor: colors.surfaceContainerLow,
                  foregroundColor: colors.onSurface,
                  side: BorderSide(color: colors.outlineVariant),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: TextStyle(
                    fontFamily: family,
                    fontSize: 14,
                    height: 17 / 14,
                    letterSpacing: 0,
                  ),
                ),
                child: Text(words(context, '刷新', 'Refresh')),
              ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            narrow ? 12 : 20,
            0,
            narrow ? 12 : 20,
            short
                ? 4
                : narrow
                ? 8
                : 10,
          ),
          child: Row(
            spacing: 4,
            children: [
              for (final (index, label) in [
                (0, words(context, '变更', 'Changes')),
                (1, words(context, '历史', 'History')),
                (2, words(context, '分支', 'Branches')),
              ])
                Expanded(
                  child: Semantics(
                    selected: mode == index,
                    child: TextButton(
                      key: ValueKey('git-mode-$index'),
                      onPressed: selectMode == null
                          ? null
                          : () => selectMode!(index),
                      style: TextButton.styleFrom(
                        foregroundColor: mode == index
                            ? colors.primary
                            : colors.onSurfaceVariant,
                        backgroundColor: mode == index
                            ? colors.primaryContainer
                            : Colors.transparent,
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: TextStyle(
                          fontFamily: family,
                          fontSize: 13,
                          letterSpacing: 0,
                          fontWeight: mode == index
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                      child: Text(label),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

class GitHistoryView extends StatelessWidget {
  const GitHistoryView({
    super.key,
    required this.commits,
    required this.selectedRef,
    this.selectedCommit,
    required this.selectRef,
    required this.openCommit,
    required this.loading,
    required this.hasMore,
    this.loadMore,
  });
  final List<Json> commits;
  final String selectedRef;
  final String? selectedCommit;
  final ValueChanged<String>? selectRef;
  final ValueChanged<Json> openCommit;
  final bool loading, hasMore;
  final VoidCallback? loadMore;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final viewport = MediaQuery.sizeOf(context);
    final graphs = _GitGraph.project(
      commits,
      Theme.of(context).scaffoldBackgroundColor,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: viewport.width <= 720 ? 12 : 16,
            vertical: viewport.height <= 500 ? 4 : 8,
          ),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                width: _scopeWidth(context),
                height:
                    MediaQuery.textScalerOf(context).scale(11) * 1.2 + 6 < 20
                    ? 20
                    : MediaQuery.textScalerOf(context).scale(11) * 1.2 + 6,
                constraints: BoxConstraints(
                  maxWidth: (viewport.width - 24).clamp(0, 300),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerLow,
                  border: Border.all(color: colors.outlineVariant),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    key: const Key('git-history-scope'),
                    isDense: true,
                    isExpanded: true,
                    iconSize: 12,
                    value: selectedRef,
                    icon: const Icon(Icons.unfold_more, size: 12),
                    style: TextStyle(
                      fontFamily: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.fontFamily,
                      fontSize: 11,
                      color: colors.onSurface,
                      letterSpacing: 0,
                    ),
                    items: [
                      for (final (value, label) in [
                        (
                          'all',
                          words(context, '所有分支与标签', 'All branches and tags'),
                        ),
                        ('current', words(context, '当前分支', 'Current branch')),
                      ])
                        DropdownMenuItem(
                          value: value,
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: selectRef == null
                        ? null
                        : (value) {
                            if (value != null) selectRef!(value);
                          },
                  ),
                ),
              ),
              Text(
                words(context, '本地提交记录', 'Local commit history'),
                style: TextStyle(
                  fontSize: 11,
                  height: 13 / 11,
                  color: colors.onSurfaceVariant,
                  letterSpacing: 0,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        for (var index = 0; index < commits.length; index++)
          _row(context, commits[index], graphs[index]),
        if (commits.isEmpty && !loading)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(words(context, '尚无提交记录', 'No commit history yet')),
          ),
        if (hasMore && loadMore != null)
          TextButton(
            onPressed: loadMore,
            child: Text(words(context, '加载更早的提交', 'Load earlier commits')),
          )
        else if (hasMore)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              words(
                context,
                '已显示最近 1,000 条提交',
                'Showing the latest 1,000 commits',
              ),
            ),
          ),
      ],
    );
  }

  double _scopeWidth(BuildContext context) {
    final painter = TextPainter(
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    );
    var width = 0.0;
    for (final text in [
      words(context, '所有分支与标签', 'All branches and tags'),
      words(context, '当前分支', 'Current branch'),
    ]) {
      painter.text = TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
          fontSize: 11,
          letterSpacing: 0,
        ),
      );
      painter.layout();
      if (painter.width > width) width = painter.width;
    }
    painter.dispose();
    return (width + 26).clamp(
      0.0,
      (MediaQuery.sizeOf(context).width - 24).clamp(0.0, 300.0),
    );
  }

  Widget _row(BuildContext context, Json commit, _GitGraph graph) {
    final colors = Theme.of(context).colorScheme;
    final id = textValue(commit['id']), date = textValue(commit['date']);
    final subject = textValue(commit['subject']),
        refs = textValue(commit['refs']);
    return Semantics(
      selected: selectedCommit == id,
      child: InkWell(
        onTap: () => openCommit(commit),
        child: ColoredBox(
          color: selectedCommit == id
              ? colors.primaryContainer
              : Colors.transparent,
          child: Padding(
            padding: const EdgeInsets.only(left: 4, right: 12),
            child: SizedBox(
              height: 76,
              child: Row(
                spacing: 8,
                children: [
                  CustomPaint(painter: graph, size: Size(graph.width, 76)),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(
                          subject.isEmpty
                              ? words(context, '(无提交标题)', '(No commit subject)')
                              : subject,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            height: 14 / 12,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0,
                          ),
                        ),
                        Text(
                          '${id.substring(0, id.length.clamp(0, 8))} · ${textValue(commit['author'])} · ${date.substring(0, date.length.clamp(0, 10))}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            height: 12 / 10,
                            color: colors.onSurfaceVariant,
                            letterSpacing: 0,
                          ),
                        ),
                        if (refs.isNotEmpty)
                          Text(
                            refs,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              height: 12 / 10,
                              color: colors.primary,
                              letterSpacing: 0,
                            ),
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
  }
}

class _GitGraph extends CustomPainter {
  const _GitGraph(this.lane, this.columns, this.merge, this.lines, this.page);
  final int lane, columns;
  final bool merge;
  final Color page;
  final List<(int, double, int, double, int)> lines;
  double get width => columns * 16.0 + 8;

  static List<_GitGraph> project(List<Json> commits, Color page) {
    final lanes = <String>[];
    return [for (final commit in commits) _project(commit, lanes, page)];
  }

  static _GitGraph _project(Json commit, List<String> lanes, Color page) {
    final id = textValue(commit['id']);
    final parents = (commit['parents'] as List? ?? [])
        .whereType<String>()
        .toList();
    var lane = lanes.indexOf(id);
    final incoming = lane >= 0;
    if (!incoming) {
      lane = lanes.length;
      lanes.add(id);
    }
    final before = [...lanes];
    lanes.removeAt(lane);
    for (var index = 0; index < parents.length; index++) {
      if (!lanes.contains(parents[index])) {
        lanes.insert(
          index == 0 ? lane.clamp(0, lanes.length) : lanes.length,
          parents[index],
        );
      }
    }
    return _GitGraph(
      lane,
      [before.length, lanes.length, 1].reduce((a, b) => a > b ? a : b),
      parents.length > 1,
      [
        for (var index = 0; index < before.length; index++)
          if (before[index] != id)
            (index, 0, lanes.indexOf(before[index]), 76, index),
        if (incoming) (lane, 0, lane, 30, lane),
        for (final parent in parents)
          (lane, 30, lanes.indexOf(parent), 76, lane),
      ],
      page,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    const colors = [
      Color(0xff7089ee),
      Color(0xffc38651),
      Color(0xff61a589),
      Color(0xffb881c8),
      Color(0xff5a9ebd),
    ];
    double x(int column) => 12 + column * 16.0;
    for (final (start, from, end, to, color) in lines) {
      final path = Path()
        ..moveTo(x(start), from)
        ..cubicTo(
          x(start),
          (from + to) / 2,
          x(end),
          (from + to) / 2,
          x(end),
          to,
        );
      canvas.drawPath(
        path,
        Paint()
          ..color = colors[color % colors.length]
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8,
      );
    }
    canvas.drawCircle(
      Offset(x(lane), 30),
      merge ? 5 : 4,
      Paint()..color = colors[lane % colors.length],
    );
    canvas.drawCircle(
      Offset(x(lane), 30),
      merge ? 5 : 4,
      Paint()
        ..color = page
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_GitGraph oldDelegate) =>
      page != oldDelegate.page ||
      lane != oldDelegate.lane ||
      columns != oldDelegate.columns ||
      merge != oldDelegate.merge ||
      lines.toString() != oldDelegate.lines.toString();
}
