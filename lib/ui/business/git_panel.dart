import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../design/bridge_picker.dart';
import 'common.dart';
import 'git_detail_view.dart';
import 'workspace_floating_panel.dart';
import 'git_history_view.dart';
import 'git_controls.dart';
import 'appearance_settings.dart';

const _gitPageSize = 200;

Json _statusPage({
  int offset = 0,
  String path = '',
  String? version,
  String? section,
}) => {
  'limit': _gitPageSize,
  'offset': offset,
  'collapseUntracked': true,
  'section': section ?? (path.isEmpty ? 'all' : 'untracked'),
  if (path.isNotEmpty) 'untrackedPath': path,
  'version': ?version,
};

class GitPanel extends StatefulWidget {
  const GitPanel({super.key, required this.scope});
  final SessionBusiness scope;
  @override
  State<GitPanel> createState() => GitPanelState();
}

class GitPanelState extends State<GitPanel> with AutomaticKeepAliveClientMixin {
  Json? state, content;
  Widget? detail;
  String detailTitle = '';
  String? selectedChange;
  String? selectedCommit;
  final windows = <int, WorkspaceWindowState>{};
  bool closeDetail() {
    if (detail == null) return false;
    setState(() {
      detail = null;
      selectedCommit = null;
      selectedChange = null;
    });
    return true;
  }

  Object? error;
  String actionError = '';
  bool busy = false, loading = false;
  bool get locked => busy || loading || error != null;
  int mode = 1, limit = 40, generation = 0;
  String historyRef = 'all';
  String untrackedPath = '';
  @override
  bool get wantKeepAlive => true;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({int offset = 0, String? path, String? version}) async {
    final request = ++generation;
    final selected = mode;
    final directory = path ?? untrackedPath;
    setState(() {
      loading = true;
      error = null;
      detail = null;
      selectedCommit = null;
      selectedChange = null;
    });
    try {
      if (selected == 1) {
        final history = await widget.scope.read(SessionResource.gitHistory, {
          'limit': limit,
          'ref': historyRef,
        });
        if (mounted && generation == request) {
          setState(() {
            state = null;
            content = history;
            error = null;
          });
        }
        return;
      }
      final status = await widget.scope.read(
        SessionResource.gitStatus,
        _statusPage(offset: offset, path: directory, version: version),
      );
      if (version != null &&
          (status['version'] != version || status['offset'] != offset)) {
        throw StateError('Git status changed; refresh and review it again');
      }
      final data = selected == 2 && status['available'] != false
          ? await widget.scope.read(SessionResource.gitBranches)
          : null;
      if (mounted && generation == request) {
        setState(() {
          state = status;
          untrackedPath = directory;
          content = data;
          error = null;
        });
      }
    } catch (e) {
      if (mounted && generation == request) setState(() => error = e);
    } finally {
      if (mounted && generation == request) setState(() => loading = false);
    }
  }

  Future<void> execute(Json params) async {
    if (locked || state == null) return;
    final version = state!['version'] as String?;
    if (version == null) return;
    if (!mounted) return;
    setState(() => busy = true);
    try {
      await _write({...params, 'version': version, 'limit': _gitPageSize});
    } catch (e) {
      if (mounted) showFailure(context, e);
    } finally {
      if (mounted) {
        setState(() => busy = false);
        await load();
      }
    }
  }

  void _receipt(Json result) {
    if (!mounted) return;
    final message = textValue(result['message']);
    setState(
      () => actionError =
          result['outcome'] != null && result['outcome'] != 'success'
          ? message
          : '',
    );
    if (message.isNotEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<Json> _write(Json parameters) async {
    setState(() => actionError = '');
    try {
      final result = await widget.scope.write(SessionCommand.git, parameters);
      _receipt(result);
      return result;
    } catch (failure) {
      if (mounted) {
        setState(() => actionError = businessError(context, failure));
      }
      rethrow;
    }
  }

  Future<void> reviewCommit(Json data, List<Json> entries) async {
    final version = data['version'] as String?;
    if (version == null) return;
    var attempted = false;
    await showDialog<void>(
      context: context,
      barrierColor: const Color(0x660c1626),
      builder: (_) => _GitCommitDialog(
        scope: widget.scope,
        data: data,
        version: version,
        onWrite: () => attempted = true,
        apply: _write,
        legacyStaged: entries
            .where((row) => _inSection(row, 'staged'))
            .toList(),
      ),
    );
    if (mounted && attempted) await load();
  }

  Future<void> _branchDialog(
    Json data, {
    bool create = false,
    bool merge = false,
    String branch = '',
  }) async {
    final version = textValue(data['version']);
    if (version.isEmpty || locked) return;
    var attempted = false;
    await showDialog<void>(
      context: context,
      barrierColor: const Color(0x660c1626),
      builder: (_) => _GitWriteDialog(
        title: words(
          context,
          create
              ? '创建并切换分支'
              : merge
              ? '合并分支'
              : '切换分支',
          create
              ? 'Create and switch branch'
              : merge
              ? 'Merge branches'
              : 'Switch branch',
        ),
        description: create
            ? words(
                context,
                '新分支从当前提交开始。',
                'The new branch starts at the current commit.',
              )
            : merge
            ? words(
                context,
                '将 $branch 合并到 ${data['branch']}。可能产生合并提交或需要处理冲突。',
                'Merge $branch into ${data['branch']}. This may create a merge commit or require conflict resolution.',
              )
            : words(
                context,
                '从 ${data['branch']} 切换到 $branch。工作区文件会更新为目标分支的内容。',
                'Switch from ${data['branch']} to $branch. Working files will be updated to match the target branch.',
              ),
        label: words(
          context,
          create
              ? '创建并切换'
              : merge
              ? '开始合并'
              : '确认切换',
          create
              ? 'Create and switch'
              : merge
              ? 'Start merge'
              : 'Confirm switch',
        ),
        needsName: create,
        apply: (name) {
          attempted = true;
          return _write({
            'action': create
                ? 'create-branch'
                : merge
                ? 'merge'
                : 'switch-branch',
            'branch': create ? name : branch,
            'version': version,
            'limit': _gitPageSize,
          });
        },
      ),
    );
    if (mounted && attempted) await load();
  }

  Future<void> _abortMerge(Json data) async {
    final version = textValue(data['version']);
    if (version.isEmpty || locked) return;
    var attempted = false;
    await showDialog<void>(
      context: context,
      barrierColor: const Color(0x660c1626),
      builder: (_) => _GitWriteDialog(
        title: words(context, '中止本次合并', 'Abort this merge'),
        description: words(
          context,
          '将恢复合并前的状态，本次合并中的冲突处理也会被撤销。',
          'Restore the pre-merge state. Conflict resolutions from this merge will be discarded.',
        ),
        label: words(context, '中止合并', 'Abort merge'),
        apply: (_) {
          attempted = true;
          return _write({
            'action': 'abort-merge',
            'version': version,
            'limit': _gitPageSize,
          });
        },
      ),
    );
    if (mounted && attempted) await load();
  }

  void diff(String path, String section, {String? revision}) {
    setState(() {
      selectedChange = '$section:$path';
      detailTitle = path;
      detail = GitFileDetail(
        key: UniqueKey(),
        scope: widget.scope,
        path: path,
        section: section,
        revision: revision,
      );
    });
  }

  void commitDetail(Json commit) {
    final revision = textValue(commit['id']);
    if (revision.isEmpty) return;
    setState(() {
      selectedCommit = revision;
      detailTitle =
          '${words(context, '提交 · ', 'Commit · ')}${revision.substring(0, revision.length.clamp(0, 8))}';
      detail = GitCommitDetail(
        key: UniqueKey(),
        scope: widget.scope,
        revision: revision,
        openParent: (id) => commitDetail({'id': id}),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final data = mode == 1
        ? content ?? const <String, dynamic>{}
        : state ?? const <String, dynamic>{};
    final entries = jsonRows(data['entries']);
    final counts = jsonObject(data['counts']);
    final viewCounts = jsonObject(data['viewCounts']);
    int count(String section) =>
        counts[section] as int? ??
        entries.where((row) => _inSection(row, section)).length;
    final enabled = !locked && data['available'] != false;
    final offset = data['offset'] as int? ?? 0;
    final next = data['nextOffset'] as int?;
    final version = data['version'] as String?;
    final notes = <String>[
      if (textValue(data['operation']).isNotEmpty)
        data['operation'] == 'merge'
            ? words(
                context,
                '合并进行中：解决冲突后暂存并提交，或中止合并',
                'Merge in progress: resolve conflicts, stage and commit, or abort the merge',
              )
            : words(
                context,
                '仓库正在变基或拣选，请在电脑上完成',
                'Rebase or cherry-pick in progress. Finish it on your computer.',
              ),
      if (data['commit'] == '(initial)')
        words(context, '尚无提交', 'No commits yet'),
      if (data['scope'] != null && data['scope'] != '.')
        words(
          context,
          '文件差异仅限当前项目目录',
          'Diffs are limited to the current project directory',
        ),
      if (textValue(data['upstream']).isNotEmpty)
        '${data['upstream']}${data['ahead'] == null ? '' : words(context, ' · 领先 ${data['ahead']} / 落后 ${data['behind']}', ' · ahead ${data['ahead']} / behind ${data['behind']}')}${words(context, '（本地记录）', ' (local records)')}',
    ];
    return Stack(
      fit: StackFit.expand,
      children: [
        Column(
          children: [
            GitPanelHeader(
              title: mode == 1 || textValue(data['branch']).isEmpty
                  ? 'Git'
                  : data['branch'] == '(detached)'
                  ? '${words(context, '分离 HEAD · ', 'Detached HEAD · ')}${textValue(data['commit']).substring(0, textValue(data['commit']).length.clamp(0, 8))}'
                  : textValue(data['branch']),
              subtitle: mode == 1
                  ? words(context, '提交历史', 'Commit history')
                  : '${data['project'] ?? ''} · ${widget.scope.session.environment == 'local' ? words(context, '此电脑', 'This computer') : 'SSH'}',
              mode: mode,
              refresh: busy || loading ? null : load,
              selectMode: busy
                  ? null
                  : (value) {
                      setState(() {
                        mode = value;
                        state = null;
                        content = null;
                        error = null;
                        untrackedPath = '';
                      });
                      load();
                    },
            ),
            Expanded(
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  if (busy || loading) const LinearProgressIndicator(),
                  if (error != null)
                    SelectableText(businessError(context, error)),
                  if (data['available'] == false)
                    Text(textValue(data['message'])),
                  if (actionError.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Text(
                        actionError,
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  if (notes.isNotEmpty)
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        MediaQuery.sizeOf(context).width <= 720 ? 12 : 20,
                        8,
                        12,
                        12,
                      ),
                      child: Text(
                        notes.join(' · '),
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.2,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  if (mode == 0 &&
                      state != null &&
                      data['available'] != false) ...[
                    if (untrackedPath.isNotEmpty) ...[
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: enabled && version != null
                              ? () => load(path: '', version: version)
                              : null,
                          child: Text(
                            words(context, '返回项目变更', 'Back to project changes'),
                          ),
                        ),
                      ),
                      Text(untrackedPath),
                    ],
                    if (offset != 0 ||
                        next != null ||
                        untrackedPath.isNotEmpty ||
                        entries.any((entry) => entry['directory'] == true))
                      Text(
                        words(
                          context,
                          '全部暂存、取消暂存和提交作用于整个项目',
                          'Stage all, unstage all and commit apply to the entire project',
                        ),
                      ),
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: MediaQuery.sizeOf(context).width <= 720
                            ? 12
                            : 16,
                        vertical: 8,
                      ),
                      child: GitActionBar(
                        primaryIndex: 2,
                        children: [
                          GitActionButton(
                            onPressed:
                                !enabled ||
                                    count('untracked') +
                                            count('unstaged') +
                                            count('conflict') ==
                                        0
                                ? null
                                : () => execute({'action': 'stage-all'}),
                            label: words(context, '全部暂存', 'Stage all'),
                          ),
                          GitActionButton(
                            onPressed: !enabled || count('staged') == 0
                                ? null
                                : () => execute({'action': 'unstage-all'}),
                            label: words(context, '全部取消暂存', 'Unstage all'),
                          ),
                          GitActionButton(
                            primary: true,
                            onPressed:
                                !enabled ||
                                    data['scope'] != '.' ||
                                    count('conflict') > 0 ||
                                    (count('staged') == 0 &&
                                        data['operation'] != 'merge') ||
                                    data['branch'] == '(detached)'
                                ? null
                                : () => reviewCommit(data, entries),
                            label:
                                '${data['operation'] == 'merge' ? words(context, '完成合并', 'Complete merge') : words(context, '提交', 'Commit')}'
                                "${count('staged') > 0 ? " · ${count('staged')}" : ''}",
                          ),
                          if (data['operation'] == 'merge')
                            GitActionButton(
                              onPressed: !enabled
                                  ? null
                                  : () => _abortMerge(data),
                              label: words(context, '中止合并', 'Abort merge'),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    for (final section in [
                      'conflict',
                      'unstaged',
                      'staged',
                      'untracked',
                    ]) ...[
                      if (entries.any((e) => _inSection(e, section)))
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            MediaQuery.sizeOf(context).width <= 720 ? 12 : 16,
                            9,
                            12,
                            3,
                          ),
                          child: Text(
                            '${words(context, {'conflict': '冲突', 'unstaged': '未暂存', 'staged': '已暂存', 'untracked': '未跟踪'}[section]!, const {'conflict': 'Conflicts', 'unstaged': 'Unstaged', 'staged': 'Staged', 'untracked': 'Untracked'}[section]!)} · ${viewCounts[section] ?? count(section)}',
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.25,
                              fontWeight: FontWeight.w600,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                          ),
                        ),
                      for (final row in entries.where(
                        (e) => _inSection(e, section),
                      ))
                        GitChangeRow(
                          entry: row,
                          section: section,
                          selected: selectedChange == '$section:${row['path']}',
                          onOpen: !enabled
                              ? null
                              : row['directory'] == true
                              ? () => load(
                                  path: textValue(row['path']),
                                  version: version,
                                )
                              : () => diff(textValue(row['path']), section),
                          onStage: !enabled || row['submodule'] == true
                              ? null
                              : () => execute({
                                  'action': section == 'staged'
                                      ? 'unstage'
                                      : 'stage',
                                  'path': row['path'],
                                }),
                        ),
                    ],
                    if (entries.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          words(
                            context,
                            '当前项目没有未提交的改动',
                            'No uncommitted changes in this project',
                          ),
                        ),
                      ),
                    if (offset != 0 || next != null)
                      Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        children: [
                          TextButton(
                            onPressed: enabled && offset > 0 && version != null
                                ? () => load(
                                    offset: (offset - _gitPageSize).clamp(
                                      0,
                                      offset,
                                    ),
                                    version: version,
                                  )
                                : null,
                            child: Text(words(context, '上一页', 'Previous page')),
                          ),
                          Text(
                            '${offset + 1}–${offset + entries.length} / ${data['total']}',
                          ),
                          TextButton(
                            key: const Key('git-next-page'),
                            onPressed:
                                enabled && next != null && version != null
                                ? () => load(offset: next, version: version)
                                : null,
                            child: Text(words(context, '下一页', 'Next page')),
                          ),
                        ],
                      ),
                  ],
                  if (mode == 1)
                    GitHistoryView(
                      commits: jsonRows(content?['commits']),
                      selectedRef: historyRef,
                      selectedCommit: selectedCommit,
                      selectRef: loading
                          ? null
                          : (value) {
                              historyRef = value;
                              limit = 40;
                              load();
                            },
                      openCommit: commitDetail,
                      loading: loading || error != null,
                      hasMore: content?['hasMore'] == true,
                      loadMore: limit >= 1000
                          ? null
                          : () {
                              limit += 40;
                              load();
                            },
                    ),
                  if (mode == 2 && state != null && content != null) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: GitActionButton(
                          label: words(context, '创建分支', 'Create branch'),
                          onPressed:
                              !enabled ||
                                  data['scope'] != '.' ||
                                  textValue(data['operation']).isNotEmpty
                              ? null
                              : () => _branchDialog(data, create: true),
                        ),
                      ),
                    ),
                    if ((counts['total'] as int? ?? entries.length) > 0)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 28,
                          vertical: 8,
                        ),
                        child: Text(
                          words(
                            context,
                            '切换和合并前，请先提交或在电脑上保存未提交的改动。',
                            'Commit or save uncommitted changes on your computer before switching or merging.',
                          ),
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                        ),
                      ),
                    for (final branch in jsonRows(content?['branches']))
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: Theme.of(context)
                                    .colorScheme
                                    .outlineVariant,
                              ),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                textValue(branch['name']),
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '${branch['current'] == true ? words(context, '当前分支 · ', 'Current branch · ') : ''}${textValue(branch['id']).substring(0, textValue(branch['id']).length.clamp(0, 8))}${textValue(branch['upstream']).isNotEmpty ? ' · ${branch['upstream']}' : ''}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 10),
                              if (branch['current'] != true)
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final merge in [false, true])
                                      GitActionButton(
                                        label: words(
                                          context,
                                          merge ? '合并到当前分支' : '切换',
                                          merge
                                              ? 'Merge into current branch'
                                              : 'Switch',
                                        ),
                                        onPressed:
                                            !enabled ||
                                                data['scope'] != '.' ||
                                                textValue(data['operation'])
                                                    .isNotEmpty
                                            ? null
                                            : () => _branchDialog(
                                                data,
                                                branch: textValue(
                                                  branch['name'],
                                                ),
                                                merge: merge,
                                              ),
                                      ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      ),
                    if (jsonRows(content?['branches']).isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          words(
                            context,
                            '首次提交后会显示分支记录',
                            'Branches appear after the first commit',
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
        if (detail != null)
          WorkspaceFloatingPanel(
            title: detailTitle,
            window: windows.putIfAbsent(mode, WorkspaceWindowState.new),
            close: closeDetail,
            child: detail!,
          ),
      ],
    );
  }

  bool _inSection(Json row, String section) => switch (section) {
    'conflict' => row['conflict'] == true,
    'untracked' => row['untracked'] == true,
    'staged' =>
      row['conflict'] != true &&
          row['untracked'] != true &&
          row['index'] != '.',
    _ =>
      row['conflict'] != true &&
          row['untracked'] != true &&
          row['worktree'] != '.',
  };
}

class _GitCommitDialog extends StatefulWidget {
  const _GitCommitDialog({
    required this.scope,
    required this.data,
    required this.version,
    required this.onWrite,
    required this.apply,
    required this.legacyStaged,
  });

  final SessionBusiness scope;
  final Json data;
  final String version;
  final VoidCallback onWrite;
  final Future<Json> Function(Json) apply;
  final List<Json> legacyStaged;

  @override
  State<_GitCommitDialog> createState() => _GitCommitDialogState();
}

class _GitCommitDialogState extends State<_GitCommitDialog> {
  final _message = TextEditingController();
  final _entries = <Json>[];
  int? _next = 0;
  int _total = 0;
  bool _ready = false, _loading = false, _submitting = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    if (widget.data.containsKey('offset')) {
      _load();
    } else {
      _entries.addAll(widget.legacyStaged);
      _total = _entries.length;
      _next = null;
      _ready = true;
    }
  }

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final offset = _next;
    if (_loading || offset == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.scope.read(
        SessionResource.gitStatus,
        _statusPage(offset: offset, version: widget.version, section: 'staged'),
      );
      if (!mounted) return;
      if (result['version'] != widget.version ||
          result['offset'] != offset ||
          result['section'] != 'staged') {
        throw StateError('Git status changed; refresh and review it again');
      }
      setState(() {
        _entries.addAll(jsonRows(result['entries']));
        _next = result['nextOffset'] as int?;
        _total = result['total'] as int;
        _ready = true;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _submit() async {
    if (!_ready ||
        _loading ||
        _submitting ||
        _error != null ||
        _message.text.trim().isEmpty) {
      return;
    }
    setState(() => _submitting = true);
    try {
      widget.onWrite();
      await widget.apply({
        'action': 'commit',
        'message': _message.text,
        'version': widget.version,
        'limit': _gitPageSize,
      });
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: true,
    child: _GitDialog(
      title: '${words(context, '提交到', 'Commit to')} ${widget.data['branch']}',
      closeEnabled: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          Text(
            '${words(context, '提交整个项目全部已暂存内容，保留未暂存改动。', 'Commit all staged changes in the project and keep unstaged changes.')} ${jsonObject(widget.data['counts'])['staged'] ?? _total} ${words(context, '个文件', 'files')}',
            style: TextStyle(
              fontSize: 13,
              height: 1.6,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          if (_entries.isNotEmpty || _loading)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .22,
              ),
              child: ListView.builder(
                itemCount: _entries.length,
                shrinkWrap: true,
                itemBuilder: (_, index) => Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(
                        width: 16,
                        child: Text(
                          '•',
                          style: TextStyle(fontSize: 12, height: 1.8),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          textValue(_entries[index]['path']),
                          style: const TextStyle(fontSize: 12, height: 1.8),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (_loading) const LinearProgressIndicator(),
          if (_ready)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Text(
                '${_entries.length} / $_total',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.6,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          if (_next != null)
            TextButton(
              onPressed: _loading || _submitting ? null : _load,
              child: Text(words(context, '加载更多', 'Load more')),
            ),
          SizedBox(
            height: 28 + 4 * MediaQuery.textScalerOf(context).scale(18),
            child: TextField(
              controller: _message,
              enabled: !_submitting,
              onChanged: (_) => setState(() {}),
              minLines: null,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              style: const TextStyle(fontSize: 16, height: 18 / 16),
              decoration:
                  bridgeFieldDecoration(
                    context,
                    hint: words(context, '提交说明', 'Commit message'),
                  ).copyWith(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 13,
                    ),
                  ),
            ),
          ),
          if (_submitting)
            Text(
              words(context, '正在执行…', 'Working…'),
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          if (_error != null)
            Text(
              businessError(context, _error),
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          _gitSubmit(
            context,
            words(context, '确认提交', 'Confirm commit'),
            _ready && !_loading && !_submitting && _error == null
                ? _submit
                : null,
          ),
        ],
      ),
    ),
  );
}

Widget _gitSubmit(BuildContext context, String label, VoidCallback? apply) {
  final appearance = ChatAppearanceScope.of(context);
  return FilledButton(
    onPressed: apply,
    style: FilledButton.styleFrom(
      backgroundColor: appearance.actionAccent,
      foregroundColor: appearance.actionInk,
      minimumSize: Size.fromHeight(
        MediaQuery.sizeOf(context).width <= 720 ? 44 : 0,
      ),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      textStyle: TextStyle(
        fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        height: 1.2,
      ),
    ),
    child: Text(label),
  );
}

class _GitWriteDialog extends StatefulWidget {
  const _GitWriteDialog({
    required this.title,
    required this.description,
    required this.label,
    required this.apply,
    this.needsName = false,
  });
  final String title, description, label;
  final Future<Json> Function(String) apply;
  final bool needsName;
  @override
  State<_GitWriteDialog> createState() => _GitWriteDialogState();
}

class _GitWriteDialogState extends State<_GitWriteDialog> {
  final name = TextEditingController();
  bool pending = false;
  Object? error;
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (pending ||
        error != null ||
        widget.needsName && name.text.trim().isEmpty) {
      return;
    }
    setState(() => pending = true);
    try {
      await widget.apply(name.text.trim());
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (failure) {
      if (mounted) setState(() => error = failure);
    } finally {
      if (mounted) setState(() => pending = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: true,
    child: _GitDialog(
      title: widget.title,
      closeEnabled: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          Text(
            widget.description,
            style: TextStyle(
              fontSize: 13,
              height: 1.6,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          if (widget.needsName)
            TextField(
              controller: name,
              enabled: !pending,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(fontSize: 16, height: 18 / 16),
              decoration:
                  bridgeFieldDecoration(
                    context,
                    hint: words(
                      context,
                      '例如 feature/new-work',
                      'For example, feature/new-work',
                    ),
                  ).copyWith(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 13,
                    ),
                  ),
            ),
          if (pending)
            Text(
              words(context, '正在执行…', 'Working…'),
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          if (error != null)
            Text(
              businessError(context, error),
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          _gitSubmit(
            context,
            widget.label,
            pending || error != null ? null : submit,
          ),
        ],
      ),
    ),
  );
}

class _GitDialog extends StatelessWidget {
  const _GitDialog({
    required this.title,
    required this.child,
    required this.closeEnabled,
  });
  final String title;
  final Widget child;
  final bool closeEnabled;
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
          maxWidth: 480,
          maxHeight:
              MediaQuery.sizeOf(context).height *
              (MediaQuery.sizeOf(context).width <= 720 ? .9 : .85),
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: EdgeInsets.all(
              MediaQuery.sizeOf(context).width <= 720 ? 19 : 23,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  spacing: 12,
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 40,
                      height: 40,
                      child: Tooltip(
                        message: MaterialLocalizations.of(context)
                            .closeButtonTooltip,
                        child: OutlinedButton(
                          onPressed: closeEnabled
                              ? () => Navigator.pop(context)
                              : null,
                          style: ButtonStyle(
                            backgroundColor: WidgetStatePropertyAll(
                              colors.surfaceContainerLow,
                            ),
                            foregroundColor: WidgetStatePropertyAll(
                              colors.onSurface,
                            ),
                            padding: const WidgetStatePropertyAll(
                              EdgeInsets.zero,
                            ),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            shape: WidgetStatePropertyAll(
                              RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            side: WidgetStateProperty.resolveWith(
                              (states) => states.contains(WidgetState.focused)
                                  ? BorderSide(
                                      color: colors.onSurfaceVariant,
                                      width: 2,
                                    )
                                  : BorderSide.none,
                            ),
                          ),
                          child: const Icon(Icons.close, size: 14),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 26),
                child,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
