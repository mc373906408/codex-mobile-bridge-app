import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import 'common.dart';
import 'git_diff.dart';

class GitFileDetail extends StatefulWidget {
  const GitFileDetail({
    super.key,
    required this.scope,
    required this.path,
    this.section = '',
    this.revision,
  });
  final SessionBusiness scope;
  final String path, section;
  final String? revision;
  @override
  State<GitFileDetail> createState() => _GitFileDetailState();
}

class _GitFileDetailState extends State<GitFileDetail> {
  Json? data;
  Object? error;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(GitFileDetail old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path ||
        old.revision != widget.revision ||
        old.section != widget.section ||
        old.scope != widget.scope) {
      load();
    }
  }

  Future<void> load() async {
    final request = ++generation;
    setState(() {
      data = null;
      error = null;
    });
    try {
      final result = await widget.scope.read(
        widget.revision == null
            ? SessionResource.gitDiff
            : SessionResource.gitHistoryDiff,
        {
          'path': widget.path,
          if (widget.revision == null) 'section': widget.section,
          'revision': ?widget.revision,
        },
      );
      if (mounted && request == generation) setState(() => data = result);
    } catch (e) {
      if (mounted && request == generation) setState(() => error = e);
    }
  }

  @override
  Widget build(BuildContext context) => data != null
      ? GitDiffView(
          scope: widget.scope,
          data: data!,
          path: widget.revision == null ? widget.path : null,
          section: widget.section,
        )
      : _DetailStatus(
          error: error,
          message: words(context, '正在读取差异…', 'Loading diff…'),
          retry: load,
        );
}

class GitCommitDetail extends StatefulWidget {
  const GitCommitDetail({
    super.key,
    required this.scope,
    required this.revision,
    required this.openParent,
  });
  final SessionBusiness scope;
  final String revision;
  final ValueChanged<String> openParent;
  @override
  State<GitCommitDetail> createState() => _GitCommitDetailState();
}

class _GitCommitDetailState extends State<GitCommitDetail> {
  Json? data;
  Object? error;
  String? path;
  bool expanded = false;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(GitCommitDetail old) {
    super.didUpdateWidget(old);
    if (old.revision != widget.revision || old.scope != widget.scope) load();
  }

  Future<void> load() async {
    final request = ++generation;
    setState(() {
      data = null;
      error = null;
      expanded = false;
      path = null;
    });
    try {
      final result = await widget.scope.read(SessionResource.gitCommit, {
        'revision': widget.revision,
      });
      if (mounted && request == generation) {
        setState(() {
          data = result;
          final entries = jsonRows(result['entries']);
          path = entries.isEmpty ? null : textValue(entries.first['path']);
        });
      }
    } catch (e) {
      if (mounted && request == generation) setState(() => error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = data;
    if (current == null) {
      return _DetailStatus(
        error: error,
        message: words(context, '正在读取提交…', 'Loading commit…'),
        retry: load,
      );
    }
    final entries = jsonRows(current['entries']);
    final parents = (current['parents'] as List? ?? [])
        .whereType<String>()
        .toList();
    final colors = Theme.of(context).colorScheme;
    final message = textValue(current['message']);
    final family = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    return LayoutBuilder(
      builder: (context, bounds) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: bounds.maxHeight * .35),
            child: SingleChildScrollView(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: colors.outlineVariant),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    InkWell(
                      onTap: () => setState(() => expanded = !expanded),
                      child: Row(
                        children: [
                          Icon(
                            expanded
                                ? Icons.arrow_drop_down
                                : Icons.arrow_right,
                            size: 12,
                          ),
                          Expanded(
                            child: Text(
                              message.isEmpty
                                  ? widget.revision.substring(
                                      0,
                                      widget.revision.length.clamp(0, 8),
                                    )
                                  : message.split('\n').first,
                              style: const TextStyle(
                                fontSize: 12,
                                height: 14 / 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (expanded) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: SelectableText(
                          message,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      Text(
                        '${current['author']} · ${current['date']}',
                        style: TextStyle(
                          fontSize: 10,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: SelectableText(
                          textValue(current['id']),
                          style: TextStyle(
                            fontFamily: 'PlexMono',
                            fontSize: 10,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final parent in parents)
                            OutlinedButton(
                              onPressed: () => widget.openParent(parent),
                              child: Text(
                                '${words(context, '父提交 ', 'Parent commit ')}${parent.substring(0, parent.length.clamp(0, 8))}',
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Text(
              '${entries.length}${words(context, ' 个文件', ' files')}${parents.length > 1 ? words(context, ' · 与第一父提交比较', ' · compared with first parent') : ''}',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ),
          if (path != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerLow,
                  border: Border.all(color: colors.outlineVariant),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    key: const Key('git-commit-file'),
                    value: path,
                    isExpanded: true,
                    isDense: true,
                    style: TextStyle(
                      fontFamily: family,
                      fontSize: MediaQuery.sizeOf(context).width <= 720
                          ? 16
                          : 12,
                      color: colors.onSurface,
                      letterSpacing: 0,
                    ),
                    items: [
                      for (final entry in entries)
                        DropdownMenuItem(
                          value: textValue(entry['path']),
                          child: Text(
                            '${entry['change']} · ${entry['path']}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) setState(() => path = value);
                    },
                  ),
                ),
              ),
            ),
            Expanded(
              child: GitFileDetail(
                scope: widget.scope,
                path: path!,
                revision: widget.revision,
              ),
            ),
          ] else
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  words(
                    context,
                    '此提交没有当前项目范围内的文件变更',
                    'No changes in this project for this commit',
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DetailStatus extends StatelessWidget {
  const _DetailStatus({this.error, required this.message, required this.retry});
  final Object? error;
  final String message;
  final VoidCallback retry;
  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.all(12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          error == null ? message : businessError(context, error),
          style: TextStyle(
            fontSize: 12,
            color: error == null
                ? Theme.of(context).colorScheme.onSurfaceVariant
                : Theme.of(context).colorScheme.error,
          ),
        ),
        if (error != null)
          TextButton(
            onPressed: retry,
            child: Text(words(context, '重试', 'Retry')),
          ),
      ],
    ),
  );
}
