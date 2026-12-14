import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import 'common.dart';
import 'git_diff.dart';

class TurnPatchPage extends StatefulWidget {
  const TurnPatchPage({
    super.key,
    required this.scope,
    required this.message,
    required this.fileIndex,
    required this.files,
    required this.selection,
  });

  final SessionBusiness scope;
  final ChatMessage message;
  final int fileIndex, selection;
  final List<Json> files;

  @override
  State<TurnPatchPage> createState() => _TurnPatchPageState();
}

class _TurnPatchPageState extends State<TurnPatchPage> {
  late final row = jsonObject(widget.message.metadata);
  late int file = widget.fileIndex;
  int revision = 0;
  String text = '';
  int? next = 0;
  bool loading = false, failed = false;

  bool get current {
    final scope = widget.scope, model = scope.model;
    if (!scope.current ||
        scope.localOnly ||
        model.isReadingOffline ||
        model.selectionGeneration != widget.selection ||
        model.selected != scope.session ||
        model.snapshot?.accountIdentity != scope.snapshot.accountIdentity) {
      return false;
    }
    final message = model.messages
        .where((item) => item.id == widget.message.id)
        .firstOrNull;
    if (message == null) return false;
    final active = jsonObject(message.metadata);
    return active['version'] == row['version'] &&
        active['detailCursor'] == row['detailCursor'];
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final offset = next;
    if (loading || offset == null || !current) return;
    final request = ++revision;
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final page = await widget.scope.read(SessionResource.historySync, {
        'mode': 'body',
        'key': row['detailCursor'],
        'version': row['version'],
        'fileIndex': file,
        'offset': offset,
      });
      if (!mounted || request != revision || !current) return;
      final chunk = page['text'], cursor = page['next'];
      if (page['key'] != (row['key'] ?? widget.message.id) ||
          page['version'] != row['version'] ||
          page['fileIndex'] != file ||
          page['offset'] != offset ||
          chunk is! String ||
          page['available'] != chunk.isNotEmpty ||
          cursor != null &&
              (cursor is! int ||
                  chunk.isEmpty ||
                  cursor != offset + chunk.runes.length)) {
        throw StateError('File changes updated; reopen the turn');
      }
      text += chunk;
      next = cursor as int?;
    } catch (_) {
      if (request == revision) failed = true;
    } finally {
      if (mounted && request == revision) setState(() => loading = false);
    }
  }

  void selectFile(int index) {
    if (index == file || !current) return;
    file = index;
    text = '';
    next = 0;
    loading = false;
    load();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.scope.model,
    builder: (context, _) {
      final valid = current;
      final path = textValue(widget.files[file]['path']);
      return Scaffold(
        appBar: AppBar(
          title: Text(words(context, '本轮文件变更', 'Changes in this turn')),
          actions: [
            if (valid && widget.files.length > 1)
              PopupMenuButton<int>(
                tooltip: words(context, '切换变更文件', 'Switch changed file'),
                icon: const Icon(Icons.list_alt),
                initialValue: file,
                onSelected: selectFile,
                itemBuilder: (_) => [
                  for (final (index, item) in widget.files.indexed)
                    PopupMenuItem(
                      value: index,
                      child: Text(
                        '${item['path']}  +${item['added'] ?? 0} −${item['removed'] ?? 0}',
                      ),
                    ),
                ],
              ),
          ],
        ),
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (valid)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 6,
                  ),
                  child: Text(
                    path,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              if (!valid)
                Expanded(
                  child: Center(
                    child: Text(
                      words(
                        context,
                        '请重新打开聊天查看变更',
                        'Reopen the chat to view changes',
                      ),
                    ),
                  ),
                )
              else ...[
                if (text.isNotEmpty)
                  Expanded(
                    child: GitDiffView(
                      key: ValueKey(file),
                      scope: widget.scope,
                      data: {
                        'kind': 'turnPatch',
                        'text': text,
                        'patchPath': path,
                      },
                    ),
                  )
                else if (next == null)
                  Expanded(
                    child: Center(
                      child: Text(
                        words(context, '此记录未保存补丁', 'No patch was recorded'),
                      ),
                    ),
                  ),
                if (loading)
                  const LinearProgressIndicator()
                else if (next != null)
                  TextButton(
                    onPressed: load,
                    child: Text(
                      failed
                          ? words(
                              context,
                              '补丁读取失败，点击重试',
                              'Could not read patch. Retry',
                            )
                          : words(context, '加载后续补丁', 'Load more changes'),
                    ),
                  ),
              ],
            ],
          ),
        ),
      );
    },
  );
}
