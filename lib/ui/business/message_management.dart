import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';

import '../../data/bridge_repository.dart';
import '../../data/change_subscription.dart';
import 'common.dart';

Future<void> openMessageManagement(
  BuildContext context,
  SessionBusiness scope,
) => showDialog<void>(
  context: context,
  barrierColor: const Color(0x660c1626),
  builder: (context) => Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 17, vertical: 12),
    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(22),
      side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
    ),
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: 720,
        maxHeight: MediaQuery.sizeOf(context).height * .9,
      ),
      child: MessageQueuePage(scope: scope),
    ),
  ),
);

class MessageQueuePage extends StatefulWidget {
  const MessageQueuePage({super.key, required this.scope});
  final SessionBusiness scope;
  @override
  State<MessageQueuePage> createState() => _MessageQueueState();
}

class _MessageQueueState extends State<MessageQueuePage> {
  late final selection = widget.scope.model.selectionGeneration;
  late final editorKey = widget.scope.model.viewKey(widget.scope.snapshot);
  final text = TextEditingController();
  final scroll = ScrollController();
  final editSection = GlobalKey();
  Json? data, editor;
  Object? persistedEditor;
  Object? error;
  bool busy = false, dragging = false, reading = false, reloadAfterRead = false;
  ChangeSubscription? nativeRefresh;
  DateTime? lastScroll;
  int generation = 0;
  SessionBusiness get scope => widget.scope;
  bool get current =>
      mounted &&
      scope.current &&
      scope.model.selectionGeneration == selection &&
      scope.model.selected == scope.session &&
      scope.model.snapshot?.accountIdentity == scope.snapshot.accountIdentity;

  @override
  void initState() {
    super.initState();
    final saved = jsonObject(
      scope.model.presentation['queueEditors'],
    )[editorKey];
    persistedEditor = saved;
    if (saved is Map) {
      editor = jsonObject(jsonDecode(jsonEncode(saved)));
      text.text = textValue(jsonObject(editor?['body'])['text']);
    }
    load();
  }

  @override
  void dispose() {
    generation++;
    unawaited(nativeRefresh?.cancel());
    text.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> persist(Json? value) async {
    if (!current) throw StateError('Account changed; reopen this page');
    final copy = value == null
        ? null
        : jsonObject(jsonDecode(jsonEncode(value)));
    final stored = jsonObject(
      scope.model.presentation['queueEditors'],
    )[editorKey];
    if (jsonEncode(stored) != jsonEncode(persistedEditor)) {
      throw StateError('编辑记录已在另一页面更新，请重新打开消息管理');
    }
    editor = copy;
    final write = scope.model.saveViewRecord('queueEditors', editorKey, copy);
    persistedEditor = copy;
    await write;
    if (!current) throw StateError('Account changed; reopen this page');
  }

  bool editApplied(Json value, Json candidate) {
    if (candidate['attempt'] == null) return false;
    final body = jsonObject(candidate['body']);
    return jsonRows(value['queue']).any(
          (row) =>
              row['id'] == candidate['sourceId'] &&
              row['editId'] == candidate['attempt'] &&
              row['text'] == body['text'],
        ) ||
        jsonRows(value['receipts']).any((row) {
          final receipt = jsonObject(row['edit']);
          return row['id'] == candidate['sourceId'] &&
              receipt['status'] == 'applied' &&
              receipt['id'] == candidate['attempt'] &&
              receipt['text'] == body['text'];
        });
  }

  Future<void> load({bool passive = false, bool afterWrite = false}) async {
    if (reading && afterWrite) reloadAfterRead = true;
    if (reading || dragging || busy || !current) return;
    if (passive &&
        (editor != null ||
            ModalRoute.of(context)?.isCurrent != true ||
            lastScroll != null &&
                DateTime.now().difference(lastScroll!) <
                    const Duration(milliseconds: 500))) {
      return;
    }
    final request = ++generation;
    reading = true;
    try {
      final ids = {
        if (editor?['sourceId'] case final String id) id,
        ...scope.model.pending
            .where((operation) => operation.action == 'send')
            .map((operation) => operation.id),
      }.toList();
      Json result = {};
      for (var start = 0; start < (ids.isEmpty ? 1 : ids.length); start += 16) {
        final end = (start + 16).clamp(0, ids.length);
        final response = await scope.read(SessionResource.messageManagement, {
          'id': ids.sublist(start, end),
        });
        if (!current || request != generation || dragging || busy) return;
        final account = scope.wireAccount;
        if (account.isNotEmpty && response['draftAccountIdentity'] != account) {
          throw StateError(
            'Queue account is unconfirmed; refresh before retrying',
          );
        }
        result = {
          ...response,
          'receipts': [
            ...jsonRows(result['receipts']),
            ...jsonRows(response['receipts']),
          ],
        };
      }
      await scope.model.refreshPending(scope.snapshot);
      if (!current || request != generation || dragging || busy) return;
      final computer = scope.model.computer;
      if (result.containsKey('nativeQueue') && computer != null) {
        final session = scope.session;
        nativeRefresh ??= ChangeSubscription(
          () => scope.model.repository.watchUpdates(computer, {
            'kind': 'queue',
            'provider': session.provider.name,
            'entry': session.entry,
            'host': session.environment,
            'id': session.id,
          }),
          () {
            if (reading) {
              reloadAfterRead = true;
            } else {
              unawaited(load(passive: true));
            }
          },
        );
      } else {
        unawaited(nativeRefresh?.cancel());
        nativeRefresh = null;
      }
      if (editor case final saved?) {
        if (saved['status'] == 'unknown' && editApplied(result, saved)) {
          await persist(null);
        } else if (saved['status'] == 'editing') {
          final row = jsonRows(result['queue'])
              .where((row) => row['id'] == saved['sourceId'])
              .firstOrNull;
          final reason = row == null
              ? 'notQueued'
              : row['text'] != saved['originalText']
              ? 'conflict'
              : null;
          await persist({
            ...saved,
            'blockedReason': reason,
            if (reason == null) 'baseVersion': result['version'],
          });
        }
      }
      if (!current || request != generation) return;
      setState(() {
        data = result;
        error = null;
      });
    } catch (failure) {
      if (current && request == generation) setState(() => error = failure);
    } finally {
      reading = false;
      if (reloadAfterRead && current && !busy) {
        reloadAfterRead = false;
        await load(passive: !afterWrite);
      }
    }
  }

  Future<bool> action(Future<void> Function() apply) async {
    if (busy || dragging || !current) return false;
    ++generation;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await apply();
      return current;
    } catch (failure) {
      if (current) setState(() => error = failure);
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> change(String operation, Json fields) async {
    if (data == null) return;
    final version = data!['version'], account = data!['draftAccountIdentity'];
    final ok = await action(() async {
      await scope.write(SessionCommand.messageManagement, {
        'action': operation,
        'version': version,
        'expectedAccount': account,
        ...fields,
      });
    });
    if (ok) await load(afterWrite: true);
  }

  Future<void> beginEdit(Json row) async {
    if (editor != null) {
      setState(
        () => error = StateError(
          words(
            context,
            '请先完成或放弃当前编辑',
            'Finish or discard the current edit first',
          ),
        ),
      );
      return;
    }
    final legacy = jsonObject(
      scope.model.presentation['queueEditors'],
    )['$editorKey:${row['id']}'];
    final ok = await action(() async {
      await persist({
        'id': row['id'],
        'sourceId': row['id'],
        'baseVersion': data!['version'],
        'originalText': row['text'] ?? '',
        'body': {...row, if (legacy is String) 'text': legacy},
        'status': 'editing',
        'operation': 'edit',
      });
      text.text = textValue(jsonObject(editor!['body'])['text']);
    });
    if (ok) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (current && editSection.currentContext != null) {
          Scrollable.ensureVisible(editSection.currentContext!, alignment: 1);
        }
      });
    }
  }

  void editText(String value) {
    final saved = editor;
    if (saved == null || busy || saved['status'] != 'editing') return;
    unawaited(
      persist({
        ...saved,
        'body': {...jsonObject(saved['body']), 'text': value},
      }).catchError((Object failure) {
        if (current) setState(() => error = failure);
      }),
    );
  }

  Future<void> submitEdit() async {
    final saved = editor;
    if (saved == null ||
        saved['status'] != 'editing' ||
        saved['blockedReason'] != null ||
        data == null) {
      return;
    }
    final ok = await action(() async {
      final claimed = {
        ...saved,
        'status': 'unknown',
        'attempt': scope.model.repository.newId(),
      };
      await persist(claimed);
      Json result;
      try {
        result = await scope.write(SessionCommand.messageManagement, {
          'action': 'edit',
          'id': claimed['sourceId'],
          'version': claimed['baseVersion'],
          'expectedAccount': data!['draftAccountIdentity'],
          'text': jsonObject(claimed['body'])['text'],
          'editId': claimed['attempt'],
        });
      } on BusinessWriteFailure catch (failure) {
        if (failure.kind == OutcomeKind.notSubmitted) {
          await persist(
            {...saved, 'status': 'editing', 'blockedReason': 'refreshRequired'}
              ..remove('attempt'),
          );
        }
        rethrow;
      }
      if (!mounted) return;
      if (!editApplied(result, claimed)) {
        throw StateError(
          words(
            context,
            '保存结果尚未确认，编辑内容已保留',
            'Save unconfirmed. Your edit has been kept.',
          ),
        );
      }
      await persist(null);
    });
    if (ok) await load(afterWrite: true);
  }

  String get ignoreHelp => words(
    context,
    '消息可能已经送达。忽略仅移除此记录，不会撤销或重新发送消息。',
    'This message may have arrived. Dismissing only clears this record; it does not undo or resend the message.',
  );

  Future<bool> confirmIgnore() => confirmAction(
    context,
    words(context, '忽略此记录', 'Dismiss this record'),
    ignoreHelp,
  );

  Future<void> discardEdit() async {
    final saved = editor;
    if (saved?['status'] == 'unknown' && !await confirmIgnore()) return;
    if (await action(() async {
      if (saved?['status'] == 'unknown') {
        await scope.verify();
        final pending = await scope.model.repository.pending(
          scope.session,
          scope.snapshot.accountIdentity,
        );
        if (!current) return;
        for (final operation in pending) {
          final display = jsonObject(operation.display);
          if (operation.action == 'message-management' &&
              display['sourceId'] == saved!['sourceId'] &&
              display['editId'] == saved['attempt'] &&
              display['text'] == jsonObject(saved['body'])['text']) {
            await scope.model.markReviewed(
              operation,
              authority: scope.snapshot,
            );
          }
        }
      }
      await persist(null);
    })) {
      await load(afterWrite: true);
    }
  }

  Future<void> reorder(int from, int to) async {
    if (from == to || editor != null || busy || dragging || data == null) {
      return;
    }
    final rows = jsonRows(data!['queue']);
    if (to < 0 || to >= rows.length) return;
    final ordered = [...rows];
    ordered.insert(to, ordered.removeAt(from));
    final version = data!['version'], account = data!['draftAccountIdentity'];
    setState(() => data = {...data!, 'queue': ordered});
    final ok = await action(() async {
      await scope.write(SessionCommand.messageManagement, {
        'action': 'reorder',
        'version': version,
        'expectedAccount': account,
        'ids': ordered.map((row) => row['id']).toList(),
      });
    });
    if (ok) {
      await load(afterWrite: true);
    } else if (current) {
      setState(() => data = {...data!, 'queue': rows});
    }
  }

  Widget button(String label, VoidCallback? callback, {Key? key}) =>
      OutlinedButton(
        key: key,
        onPressed: busy || dragging ? null : callback,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 32),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
          foregroundColor: Theme.of(context).colorScheme.onSurface,
          side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          textStyle: TextStyle(
            fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
            fontSize: 13,
            height: 16 / 13,
            fontWeight: FontWeight.w400,
          ),
        ),
        child: Text(label),
      );

  Widget note(String value) => Text(
    value,
    style: TextStyle(
      fontSize: 13,
      height: 1.5,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );
  Widget small(String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Text(
      value,
      style: TextStyle(
        fontSize: 11.67,
        height: 13 / 11.67,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
  Widget heading(String value, {bool separate = false}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (separate)
        const Padding(
          padding: EdgeInsets.only(top: 18, bottom: 4),
          child: Divider(height: 1, thickness: 1),
        ),
      Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 10),
        child: Text(
          value,
          style: const TextStyle(
            fontSize: 15,
            height: 1.2,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    ],
  );

  Widget copy(Json row) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 160),
        child: SingleChildScrollView(
          child: SelectionArea(
            child: Text(
              textValue(row['text']),
              style: const TextStyle(fontSize: 14, height: 17 / 14),
            ),
          ),
        ),
      ),
      if (row['attachments'] case final List files when files.isNotEmpty)
        small(
          files
              .map((file) => textValue(file is Map ? file['name'] : file))
              .join(' · '),
        ),
    ],
  );

  Widget queueRow(Json row, {int? index}) {
    final caps = jsonObject(data?['capabilities']);
    final canMove = caps['reorder'] != false;
    final count = jsonRows(data?['queue']).length;
    final enabled = !busy && editor == null;
    final controls = index == null
        ? <Widget>[]
        : [
            if (canMove) ...[
              button(
                words(context, '上移', 'Move up'),
                enabled && index > 0 ? () => reorder(index, index - 1) : null,
              ),
              button(
                words(context, '下移', 'Move down'),
                enabled && index < count - 1
                    ? () => reorder(index, index + 1)
                    : null,
              ),
            ],
            if (caps['edit'] != false)
              button(words(context, '编辑', 'Edit'), () => beginEdit(row)),
            if (caps['withdraw'] != false)
              button(
                words(context, '撤回', 'Withdraw'),
                () => change('withdraw', {'id': row['id']}),
              ),
          ];
    Widget handle = Semantics(
      label: words(context, '拖动排序', 'Drag to reorder'),
      button: true,
      child: SizedBox(
        width: 26,
        height: 34,
        child: CustomPaint(
          painter: _QueueGrip(
            Theme.of(context).colorScheme.onSurface
                .withValues(alpha: enabled && canMove ? 1 : .45),
          ),
        ),
      ),
    );
    if (index != null && enabled && canMove) {
      handle = ReorderableDragStartListener(index: index, child: handle);
    }
    return Container(
      key: ValueKey<String>(
        index == null ? 'native-${row['id']}' : textValue(row['id']),
      ),
      margin: EdgeInsets.only(
        bottom: index != null && index < count - 1 ? 8 : 0,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: MediaQuery.sizeOf(context).width <= 720 || index == null
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: index == null ? 0 : 10,
                  children: [
                    if (index != null) handle,
                    Expanded(child: copy(row)),
                  ],
                ),
                if (controls.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 6,
                      runSpacing: 6,
                      children: controls,
                    ),
                  ),
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [
                handle,
                Expanded(child: copy(row)),
                SizedBox(
                  width: 138,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    alignment: WrapAlignment.end,
                    children: controls,
                  ),
                ),
              ],
            ),
    );
  }

  Widget pendingRow(String source, String body, VoidCallback ignore) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        small(source),
        copy({'text': body}),
        note(ignoreHelp),
        const SizedBox(height: 13),
        button(words(context, '忽略此记录', 'Dismiss this record'), ignore),
      ],
    ),
  );

  Widget editorView() {
    final saved = editor!;
    final unknown = saved['status'] != 'editing';
    final reason = saved['blockedReason'];
    final body = jsonObject(saved['body']);
    return Column(
      key: editSection,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading(
          words(context, '编辑待发送消息', 'Edit queued message'),
          separate: true,
        ),
        note(
          words(
            context,
            '保存后原位更新消息，原附件、Skill 和发送设置保持不变。',
            'Save in place, keeping attachments, skills and send settings.',
          ),
        ),
        const SizedBox(height: 13),
        if (unknown) ...[
          note(
            words(
              context,
              '这次保存的结果尚未确认，请刷新检查；不会自动再次保存。',
              'This save is unconfirmed. Refresh to check; it will not be retried automatically.',
            ),
          ),
          copy(body),
          Align(
            alignment: Alignment.centerLeft,
            child: button(words(context, '结束编辑', 'Close editor'), discardEdit),
          ),
        ] else ...[
          if (reason != null)
            note(switch (reason) {
              'notQueued' => words(
                context,
                '这条消息已开始发送或不在队列中，编辑内容已保留。',
                'This message is sending or no longer queued. Your edit has been kept.',
              ),
              'conflict' => words(
                context,
                '原消息已在其他页面修改，编辑内容已保留，请结束编辑后重新选择消息。',
                'Another page changed this message. Your edit has been kept. Close the editor and select the message again.',
              ),
              _ => words(
                context,
                '请刷新消息队列后再保存，编辑内容已保留。',
                'Refresh the queue before saving. Your edit has been kept.',
              ),
            }),
          if (body['attachments'] case final List files when files.isNotEmpty)
            small(switch (body['attachmentNames']) {
              final List names when names.isNotEmpty => names.join(' · '),
              _ => words(context, '已保留原附件', 'Original attachments retained'),
            }),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: TextField(
              key: const Key('queue-editor'),
              controller: text,
              enabled: !busy,
              minLines: 7,
              maxLines: 17,
              maxLength: 100000,
              onChanged: editText,
              style: const TextStyle(fontSize: 14, height: 17 / 14),
              decoration: InputDecoration(
                constraints: const BoxConstraints(
                  minHeight: 140,
                  maxHeight: 320,
                ),
                counterText: '',
                filled: true,
                fillColor: Theme.of(context).colorScheme.surfaceContainerLow,
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    width: 2,
                  ),
                ),
                isDense: true,
                hintText: words(context, '编辑待发送消息', 'Edit queued message'),
                contentPadding: const EdgeInsets.all(11),
              ),
            ),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              button(
                words(context, '保存', 'Save'),
                reason == null ? submitEdit : null,
              ),
              button(words(context, '放弃编辑', 'Discard edit'), discardEdit),
            ],
          ),
        ],
      ],
    );
  }

  String errorText(Object value) {
    final raw = switch (value) {
      StateError(:final message) => message,
      AnyhowException(:final message) => message,
      _ => '',
    };
    final message = raw.replaceFirst(
      RegExp(r'^Gateway error \(\d{3}\):\s*'),
      '',
    );
    const known = {
      '消息队列已变化，请刷新后重试': 'The queue changed. Refresh and try again.',
      '账号接入已变化，请刷新会话后重试':
          'The account connection changed. Refresh the chat and try again.',
      '此消息已离开队列或状态不可操作':
          'This message is no longer queued or cannot be changed.',
      '请输入 1–100000 字的消息': 'Enter a message of 1–100000 characters',
      '保存结果尚未确认，编辑内容已保留': 'Save unconfirmed. Your edit has been kept.',
      '编辑记录已在另一页面更新，请重新打开消息管理':
          'This edit changed on another page. Reopen message management.',
    };
    if (known[message] case final english?) {
      return words(context, message, english);
    }
    if (known.containsValue(message)) return message;
    return businessError(context, value);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: scope.changes,
    builder: (context, _) {
      if (!current) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              !current &&
              ModalRoute.of(context)?.isCurrent == true) {
            Navigator.pop(context);
          }
        });
        return const SizedBox.shrink();
      }
      final rows = jsonRows(data?['queue']), native = data?['nativeQueue'];
      final nativeRows = jsonRows(native);
      final nativeUnavailable =
          data?.containsKey('nativeQueue') == true && native == null;
      final showNative = nativeUnavailable || nativeRows.isNotEmpty;
      final remote = jsonRows(data?['unknown']);
      final local = scope.model.pending
          .where((operation) => operation.action == 'send')
          .toList();
      final reason =
          data?['reason'] ?? jsonObject(data?['capabilities'])['reason'];
      return PopScope(
        canPop: !busy && !dragging,
        child: Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: EdgeInsets.all(
              MediaQuery.sizeOf(context).width <= 720 ? 21 : 23,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LayoutBuilder(
                  builder: (context, bounds) {
                    final title = Text(
                      words(context, '消息管理', 'Message management'),
                      style: const TextStyle(
                        fontSize: 19,
                        height: 22 / 19,
                        fontWeight: FontWeight.w700,
                      ),
                    );
                    final controls = [
                      button(words(context, '刷新', 'Refresh'), () => load()),
                      button(
                        words(context, '关闭', 'Close'),
                        () => Navigator.pop(context),
                      ),
                    ];
                    if (bounds.maxWidth < 360 &&
                        MediaQuery.textScalerOf(context).scale(19) > 25) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 8,
                        children: [
                          title,
                          Wrap(
                            alignment: WrapAlignment.end,
                            spacing: 8,
                            runSpacing: 8,
                            children: controls,
                          ),
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      spacing: 12,
                      children: [
                        Expanded(child: title),
                        Row(spacing: 8, children: controls),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 12),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      errorText(error!),
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.6,
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                Flexible(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight:
                          (MediaQuery.sizeOf(context).height -
                                  (MediaQuery.sizeOf(context).width <= 720
                                      ? 165
                                      : 180))
                              .clamp(0.0, double.infinity),
                    ),
                    child: NotificationListener<ScrollNotification>(
                      onNotification: (_) {
                        lastScroll = DateTime.now();
                        return false;
                      },
                      child: SingleChildScrollView(
                        controller: scroll,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (data == null && error == null)
                              note(
                                words(context, '正在读取消息…', 'Loading messages…'),
                              ),
                            if (data != null) ...[
                              heading(
                                showNative
                                    ? words(context, '网关待发送队列', 'Gateway queue')
                                    : words(context, '待发送队列', 'Send queue'),
                              ),
                              if (rows.isEmpty)
                                note(
                                  words(
                                    context,
                                    '当前没有待发送消息',
                                    'No queued messages',
                                  ),
                                ),
                              ReorderableListView(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                buildDefaultDragHandles: false,
                                padding: EdgeInsets.zero,
                                onReorderStart: (_) =>
                                    setState(() => dragging = true),
                                onReorderEnd: (_) =>
                                    setState(() => dragging = false),
                                onReorderItem: reorder,
                                children: [
                                  for (var i = 0; i < rows.length; i++)
                                    queueRow(rows[i], index: i),
                                ],
                              ),
                              if (textValue(reason).isNotEmpty)
                                note(textValue(reason)),
                              if (showNative) ...[
                                heading(
                                  words(
                                    context,
                                    'Codex 中待发送',
                                    'Queued in Codex',
                                  ),
                                  separate: true,
                                ),
                                note(
                                  nativeUnavailable
                                      ? words(
                                          context,
                                          '暂时无法读取 Codex 的待发送消息。',
                                          'The Codex queue is temporarily unavailable.',
                                        )
                                      : words(
                                          context,
                                          '这些消息由 Codex 发送。请在电脑上的 Codex 中编辑、排序或撤回。',
                                          'Codex sends these messages. To edit, reorder, or withdraw them, use Codex on your computer.',
                                        ),
                                ),
                                if (nativeRows.isNotEmpty)
                                  const SizedBox(height: 13),
                                for (var i = 0; i < nativeRows.length; i++) ...[
                                  if (i > 0) const SizedBox(height: 8),
                                  queueRow(nativeRows[i]),
                                ],
                              ],
                              heading(
                                words(
                                  context,
                                  '发送结果未确认',
                                  'Send result unknown',
                                ),
                                separate: true,
                              ),
                              if (remote.isEmpty && local.isEmpty)
                                note(
                                  words(
                                    context,
                                    '当前没有未确认消息',
                                    'No unconfirmed sends',
                                  ),
                                ),
                              for (final row in remote)
                                pendingRow(
                                  local.any((item) => item.id == row['id'])
                                      ? words(
                                          context,
                                          '服务端及此设备记录',
                                          'Gateway and device record',
                                        )
                                      : words(
                                          context,
                                          '服务端记录',
                                          'Gateway record',
                                        ),
                                  textValue(
                                    row['text'] ??
                                        jsonObject(row['body'])['text'],
                                  ),
                                  () async {
                                    if (await confirmIgnore()) {
                                      await change('ignore', {'id': row['id']});
                                    }
                                  },
                                ),
                              for (final item in local.where(
                                (item) =>
                                    !remote.any((row) => row['id'] == item.id),
                              ))
                                pendingRow(
                                  words(context, '此设备记录', 'On this device'),
                                  textValue(jsonObject(item.display)['text'])
                                          .isNotEmpty
                                      ? textValue(
                                          jsonObject(item.display)['text'],
                                        )
                                      : words(
                                          context,
                                          '本机未保存原消息内容',
                                          'Original message unavailable on this device',
                                        ),
                                  () async {
                                    if (await confirmIgnore()) {
                                      await action(
                                        () => scope.model.markReviewed(
                                          item,
                                          authority: scope.snapshot,
                                        ),
                                      );
                                    }
                                  },
                                ),
                              if (editor != null) editorView(),
                              if (editor != null)
                                const SizedBox(height: 6)
                              else if (remote.isEmpty && local.isEmpty)
                                const SizedBox(height: 13),
                            ],
                          ],
                        ),
                      ),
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

class _QueueGrip extends CustomPainter {
  const _QueueGrip(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (final x in [10.0, 15.0]) {
      for (final y in [12.0, 17.0, 22.0]) {
        canvas.drawCircle(Offset(x, y), 1.5, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_QueueGrip oldDelegate) => oldDelegate.color != color;
}
