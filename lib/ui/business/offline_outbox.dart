import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../design/bridge_picker.dart';
import 'common.dart';

class OfflineOutbox extends StatelessWidget {
  const OfflineOutbox({super.key, required this.model, required this.snapshot});

  final BridgeViewModel model;
  final SessionSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final rows = model.offlineMessages;
    Future<void> change(OfflineMessage row, String? text) =>
        model.changeOfflineMessage(
          snapshot.session,
          snapshot.accountIdentity,
          row,
          text,
        );
    return Semantics(
      label: words(context, '待发送', 'Pending'),
      container: true,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: math.min(180.0, MediaQuery.sizeOf(context).height * .22),
        ),
        child: ListView(
          primary: false,
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          children: [
            for (final row in rows)
              Padding(
                key: ValueKey(row.id),
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: CustomPaint(
                  painter: _QueueBorder(colors.outlineVariant),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          switch (row.state) {
                            'checking' => words(
                              context,
                              '发送结果待确认',
                              'Delivery unconfirmed',
                            ),
                            'failed' => words(
                              context,
                              '待发消息发送失败',
                              'Outbox message failed to send',
                            ),
                            _ when model.offlineComposer => words(
                              context,
                              '待发送 · 等待连接',
                              'Pending · Waiting for connection',
                            ),
                            _ => words(context, '待发送', 'Pending'),
                          },
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (row.text.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 110),
                              child: SingleChildScrollView(
                                primary: false,
                                child: Text(
                                  row.text,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                          ),
                        if (row.attachmentCount > 0)
                          Text(
                            '${words(context, '附件：', 'Attachment: ')}${row.attachmentCount}',
                            style: const TextStyle(fontSize: 11),
                          ),
                        if (row.state == 'failed' && row.error.isNotEmpty)
                          Text(
                            row.error,
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        if (row.state == 'checking')
                          Text(
                            words(
                              context,
                              '请检查原会话中的发送结果。',
                              'Check the original conversation for the delivery result.',
                            ),
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.onSurfaceVariant,
                            ),
                          )
                        else
                          Wrap(
                            spacing: 8,
                            children: [
                              OutlinedButton(
                                onPressed: () => showDialog<void>(
                                  context: context,
                                  barrierColor: const Color(0x660c1626),
                                  builder: (_) => _OutboxEditor(
                                    row: row,
                                    save: (text) => change(row, text),
                                  ),
                                ),
                                child: Text(words(context, '编辑', 'Edit')),
                              ),
                              OutlinedButton(
                                onPressed: () async {
                                  try {
                                    await change(row, null);
                                  } catch (failure) {
                                    if (context.mounted) {
                                      showFailure(context, failure);
                                    }
                                  }
                                },
                                child: Text(
                                  row.state == 'pending'
                                      ? words(context, '撤回', 'Withdraw')
                                      : words(context, '移除', 'Remove'),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _QueueBorder extends CustomPainter {
  const _QueueBorder(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(.5),
          const Radius.circular(10),
        ),
      );
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke;
    for (final metric in path.computeMetrics()) {
      for (var start = 0.0; start < metric.length; start += 6) {
        canvas.drawPath(
          metric.extractPath(start, math.min(start + 3, metric.length)),
          pen,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_QueueBorder oldDelegate) => color != oldDelegate.color;
}

class _OutboxEditor extends StatefulWidget {
  const _OutboxEditor({required this.row, required this.save});
  final OfflineMessage row;
  final Future<void> Function(String) save;
  @override
  State<_OutboxEditor> createState() => _OutboxEditorState();
}

class _OutboxEditorState extends State<_OutboxEditor> {
  late final input = TextEditingController(text: widget.row.text);
  bool saving = false, failed = false;

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> save() async {
    setState(() => saving = true);
    try {
      await widget.save(input.text);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          saving = false;
          failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = words(context, '编辑待发消息', 'Edit outbox message');
    return BridgePicker(
      title: title,
      actions: [
        OutlinedButton(
          onPressed: saving ? null : () => Navigator.pop(context),
          child: Text(words(context, '取消', 'Cancel')),
        ),
        FilledButton(
          onPressed:
              !saving &&
                  (input.text.trim().isNotEmpty ||
                      widget.row.attachmentCount > 0)
              ? save
              : null,
          child: Text(words(context, '保存', 'Save')),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            label: title,
            child: TextField(
              controller: input,
              readOnly: saving,
              maxLength: 100000,
              minLines: 4,
              maxLines: 8,
              onChanged: (_) => setState(() {}),
              decoration: bridgeFieldDecoration(context),
            ),
          ),
          if (failed)
            Text(
              words(
                context,
                '待发消息编辑失败',
                'Could not save the edited outbox message.',
              ),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    );
  }
}
