import 'package:flutter/material.dart';

import 'common.dart';
import 'source_code_view.dart';

class GitDiffLine {
  const GitDiffLine(this.text, this.kind, this.oldLine, this.newLine);
  final String text, kind;
  final int? oldLine, newLine;
}

List<GitDiffLine> parseGitDiff(String text, {bool turnPatch = false}) {
  var old = 0, next = 0;
  var inHunk = false;
  final lines = text.split('\n');
  if (lines.last.isEmpty) lines.removeLast();
  final unlocated =
      turnPatch &&
      !lines.any((line) => line.startsWith('@@ ')) &&
      lines.every((line) => line.isEmpty || ' +-\\'.contains(line[0]));
  return [
    for (final line in lines)
      (() {
        final hunk = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@')
            .firstMatch(line);
        if (hunk != null) {
          old = int.tryParse(hunk[1]!) ?? 0;
          next = int.tryParse(hunk[2]!) ?? 0;
          inHunk = true;
          return GitDiffLine(line, 'hunk', null, null);
        }
        if (line.startsWith('diff --git ')) inHunk = false;
        if (unlocated && line.startsWith('+') && !line.startsWith('+++ ')) {
          return GitDiffLine(line, 'added', null, null);
        }
        if (unlocated && line.startsWith('-') && !line.startsWith('--- ')) {
          return GitDiffLine(line, 'removed', null, null);
        }
        if (inHunk && line.startsWith('+')) {
          return GitDiffLine(line, 'added', null, next++);
        }
        if (inHunk && line.startsWith('-')) {
          return GitDiffLine(line, 'removed', old++, null);
        }
        if (inHunk && line.startsWith(' ')) {
          return GitDiffLine(line, 'context', old++, next++);
        }
        return GitDiffLine(line, 'meta', null, null);
      })(),
  ];
}

class GitDiffView extends StatefulWidget {
  const GitDiffView({
    super.key,
    required this.scope,
    required this.data,
    this.path,
    this.section = '',
  });
  final SessionBusiness scope;
  final Json data;
  final String? path;
  final String section;
  @override
  State<GitDiffView> createState() => _GitDiffViewState();
}

class _GitDiffViewState extends State<GitDiffView> {
  bool reading = false;
  final collapsedHunks = <int>{};
  final vertical = ScrollController(), horizontal = ScrollController();

  Widget patchLine(
    BuildContext context,
    GitDiffLine line,
    TextStyle style,
    String path,
  ) {
    final raw = line.text.replaceAll('\t', '    ');
    if (raw.isEmpty || raw.length > 2048 || line.kind == 'meta') {
      return Text(raw, style: style);
    }
    final source = SourceDocument(raw.substring(1));
    return Text.rich(
      TextSpan(
        text: raw[0],
        children: source.syntax(
          path,
          Theme.of(context).brightness == Brightness.dark,
        ),
      ),
      style: style,
    );
  }

  @override
  void dispose() {
    vertical.dispose();
    horizontal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final data = widget.data;
    final text = textValue(data['text']);
    final turnPatch = data['kind'] == 'turnPatch';
    final lines = parseGitDiff(text, turnPatch: turnPatch);
    final visible = <int>[];
    if (turnPatch) {
      var folded = false;
      for (final (index, line) in lines.indexed) {
        if (line.kind == 'hunk') {
          folded = collapsedHunks.contains(index);
        } else if (folded) {
          continue;
        }
        visible.add(index);
      }
    }
    final model = widget.scope.model;
    final narrow = MediaQuery.sizeOf(context).width <= 720;
    final wrapped =
        model.presentation['gitWrap'] == true ||
        turnPatch && narrow && model.presentation['gitWrap'] == null;
    final font =
        (model.presentation['fileFontSize'] as num?)
            ?.toDouble()
            .clamp(6.0, 24.0)
            .toDouble() ??
        14.0;
    final message = switch (data['kind']) {
      'binary' => words(
        context,
        '二进制或非 UTF-8 文件，暂不提供文本差异。',
        'Text diff unavailable for binary or non-UTF-8 files.',
      ),
      'large' => words(
        context,
        '文件超过差异预览限制，请在电脑上查看。',
        'File exceeds the diff preview limit. View it on your computer.',
      ),
      'submodule' => words(
        context,
        '此项为子模块，请在电脑上查看子模块内部的改动。',
        'View changes inside this submodule on your computer.',
      ),
      _ =>
        text.isEmpty
            ? words(
                context,
                '没有文本差异，可能是权限变化、重命名或空文件。',
                'No text diff. This may be a permission change, rename or empty file.',
              )
            : null,
    };
    final description = switch (widget.section) {
      'staged' => words(context, '已暂存 · HEAD → 暂存区', 'Staged · HEAD → Index'),
      'unstaged' => words(
        context,
        '未暂存 · 暂存区 → 工作区',
        'Unstaged · Index → Working tree',
      ),
      'untracked' => words(context, '未跟踪 · 新文件', 'Untracked · New file'),
      'conflict' => words(
        context,
        '冲突 · 当前工作区内容',
        'Conflict · Working tree contents',
      ),
      _ => '',
    };
    final family = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    final smallStyle = TextButton.styleFrom(
      minimumSize: const Size(0, 32),
      padding: EdgeInsets.zero,
      foregroundColor: colors.onSurfaceVariant,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: TextStyle(
        fontFamily: family,
        fontSize: 12,
        height: 14 / 12,
        letterSpacing: 0,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: EdgeInsets.symmetric(
            horizontal: 12,
            vertical: widget.path == null ? 4 : 10,
          ),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: colors.outlineVariant)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              if (widget.path != null)
                Text(
                  widget.path!,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              if (description.isNotEmpty)
                Text(
                  description,
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    onPressed: () => setState(() => reading = !reading),
                    style: smallStyle,
                    child: Text(words(context, '阅读设置', 'Reading settings')),
                  ),
                  if (message == null && data['kind'] != 'conflict')
                    Text(
                      '+${lines.where((line) => line.kind == 'added').length} / −${lines.where((line) => line.kind == 'removed').length}',
                      style: TextStyle(
                        fontFamily: 'PlexMono',
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
              if (reading)
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Semantics(
                      label: words(
                        context,
                        '所有文件字号',
                        'Text size for all files',
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton(
                            style: smallStyle,
                            onPressed: font <= 6
                                ? null
                                : () => setState(
                                    () => model.setPresentation(
                                      'fileFontSize',
                                      font.toInt() - 1,
                                    ),
                                  ),
                            child: const Text('−'),
                          ),
                          Text(
                            '${font.toInt()}px',
                            style: const TextStyle(fontSize: 12),
                          ),
                          TextButton(
                            style: smallStyle,
                            onPressed: font >= 24
                                ? null
                                : () => setState(
                                    () => model.setPresentation(
                                      'fileFontSize',
                                      font.toInt() + 1,
                                    ),
                                  ),
                            child: const Text('+'),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      style: smallStyle,
                      onPressed: () => setState(
                        () => model.setPresentation('gitWrap', !wrapped),
                      ),
                      child: Text(
                        words(
                          context,
                          wrapped ? '原始行宽' : '自动换行',
                          wrapped ? 'Original line width' : 'Wrap lines',
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
        Expanded(
          child: message != null
              ? SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    message,
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                )
              : data['kind'] == 'conflict'
              ? SingleChildScrollView(
                  controller: vertical,
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(
                    text,
                    style: TextStyle(
                      fontFamily: 'PlexMono',
                      fontSize: font,
                      height: 1.8,
                    ),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, bounds) {
                    final numberWidth = narrow ? 32.0 : 38.0;
                    final textStyle = TextStyle(
                      fontFamily: 'PlexMono',
                      fontSize: font,
                      height: 1.8,
                      letterSpacing: 0,
                    );
                    var width = bounds.maxWidth;
                    if (!wrapped) {
                      for (final line in lines) {
                        final painter = TextPainter(
                          text: TextSpan(
                            text: line.text.replaceAll('\t', '    '),
                            style: textStyle,
                          ),
                          textDirection: TextDirection.ltr,
                          textScaler: MediaQuery.textScalerOf(context),
                        )..layout();
                        final needed = painter.width + 2 * numberWidth + 22;
                        if (needed > width) width = needed;
                        painter.dispose();
                      }
                    }
                    final list = SizedBox(
                      width: width,
                      child: SelectionArea(
                        child: ListView.builder(
                          controller: vertical,
                          padding: const EdgeInsets.only(top: 8, bottom: 12),
                          itemCount: turnPatch ? visible.length : lines.length,
                          itemBuilder: (context, position) {
                            final index = turnPatch
                                ? visible[position]
                                : position;
                            final line = lines[index];
                            if (turnPatch && line.kind == 'hunk') {
                              final folded = collapsedHunks.contains(index);
                              return TextButton.icon(
                                style: TextButton.styleFrom(
                                  alignment: Alignment.centerLeft,
                                ),
                                onPressed: () => setState(() {
                                  if (folded) {
                                    collapsedHunks.remove(index);
                                  } else {
                                    collapsedHunks.add(index);
                                  }
                                }),
                                icon: Icon(
                                  folded
                                      ? Icons.chevron_right
                                      : Icons.expand_more,
                                ),
                                label: Text(line.text, style: textStyle),
                              );
                            }
                            final background = switch (line.kind) {
                              'added' => const Color(0x1624834b),
                              'removed' => const Color(0x16bd3636),
                              'hunk' => const Color(0x1a4c74d5),
                              _ => Colors.transparent,
                            };
                            return Padding(
                              padding: EdgeInsets.only(
                                top: line.kind == 'hunk' ? 8 : 0,
                              ),
                              child: ColoredBox(
                                color: background,
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    for (final number in [
                                      line.oldLine,
                                      line.newLine,
                                    ])
                                      SizedBox(
                                        width: numberWidth,
                                        child: Padding(
                                          padding: const EdgeInsets.only(
                                            left: 2,
                                            right: 8,
                                          ),
                                          child: ExcludeSemantics(
                                            child: Text(
                                              number?.toString() ?? '',
                                              textAlign: TextAlign.right,
                                              style: textStyle.copyWith(
                                                fontSize: narrow ? 10 : font,
                                                height:
                                                    font *
                                                    1.8 /
                                                    (narrow ? 10 : font),
                                                color: colors.onSurfaceVariant,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    Expanded(
                                      child: Padding(
                                        padding: const EdgeInsets.only(
                                          left: 8,
                                          right: 14,
                                        ),
                                        child: turnPatch
                                            ? patchLine(
                                                context,
                                                line,
                                                textStyle,
                                                textValue(data['patchPath']),
                                              )
                                            : Text(
                                                line.text.replaceAll(
                                                  '\t',
                                                  '    ',
                                                ),
                                                style: textStyle.copyWith(
                                                  color: line.kind == 'hunk'
                                                      ? colors.primary
                                                      : line.kind == 'meta'
                                                      ? colors.onSurfaceVariant
                                                      : colors.onSurface,
                                                ),
                                              ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    );
                    return wrapped
                        ? list
                        : SingleChildScrollView(
                            controller: horizontal,
                            scrollDirection: Axis.horizontal,
                            child: list,
                          );
                  },
                ),
        ),
      ],
    );
  }
}
