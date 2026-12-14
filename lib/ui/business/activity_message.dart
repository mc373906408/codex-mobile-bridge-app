import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/bridge_repository.dart';
import '../activity_summary.dart';
import 'appearance_settings.dart';
import 'common.dart';

class ActivityMessage extends StatefulWidget {
  const ActivityMessage({
    super.key,
    required this.message,
    required this.model,
    required this.attachments,
  });
  final ChatMessage message;
  final BridgeViewModel? model;
  final List<Widget> attachments;
  @override
  State<ActivityMessage> createState() => _ActivityMessageState();
}

class _ActivityMessageState extends State<ActivityMessage> {
  bool? _expanded;
  bool _loading = false, _failed = false;
  String? _body;
  int? _next = 0;
  Object? _request;
  final _sections = <String, bool>{};
  final _wrap = <String, bool>{};

  @override
  void didUpdateWidget(covariant ActivityMessage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.id != widget.message.id) {
      _expanded = null;
      _sections.clear();
      _wrap.clear();
    }
    if (oldWidget.message.id != widget.message.id ||
        jsonObject(oldWidget.message.metadata)['version'] !=
            jsonObject(widget.message.metadata)['version']) {
      _request = null;
      _body = null;
      _next = 0;
      _loading = false;
      _failed = false;
    }
  }

  Future<void> _load() async {
    final model = widget.model, snapshot = widget.model?.snapshot;
    if (_loading || model == null || snapshot == null || !model.fresh) return;
    final data = jsonObject(widget.message.metadata), version = data['version'];
    final sync = data['bridgeSync'] == true,
        request = _request = Object(),
        offset = _body == null ? 0 : _next;
    if (offset == null) return;
    final scope = SessionBusiness(model, snapshot);
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final result = await scope.read(
        sync ? SessionResource.historySync : SessionResource.messageDetail,
        {
          if (sync) 'mode': 'body',
          'key': sync
              ? data['detailCursor'] ?? widget.message.id
              : '${model.historyEpoch}.${widget.message.id}',
          'offset': offset,
          'version': version,
        },
      );
      if (!mounted ||
          !identical(request, _request) ||
          model.snapshot?.accountIdentity != snapshot.accountIdentity ||
          model.selected != snapshot.session ||
          jsonObject(widget.message.metadata)['version'] != version) {
        return;
      }
      if (result['key'] != widget.message.id ||
          result['version'] != version ||
          result['offset'] != offset ||
          result['text'] is! String ||
          result['next'] != null &&
              (result['next'] is! int || (result['next'] as int) <= offset)) {
        throw StateError('Message changed; reopen it');
      }
      setState(() {
        _body = '${offset == 0 ? '' : _body ?? ''}${result['text']}';
        _next = result['next'] as int?;
      });
    } catch (_) {
      if (mounted && identical(request, _request)) {
        setState(() => _failed = true);
      }
    } finally {
      scope.dispose();
      if (mounted && identical(request, _request)) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme,
        appearance = ChatAppearanceScope.of(context),
        message = widget.message;
    final more = _body == null ? message.truncated : _next != null;
    final layout = appearance.layout;
    final open = _expanded ?? layout.expandProcessGroups;
    final text =
        _body ??
        [
          message.text,
          message.output,
        ].where((value) => value.isNotEmpty).join('\n\n');
    final metadata = jsonObject(message.metadata);
    final parts = open
        ? activityParts(text, metadata)
        : const <String, String>{};
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            expanded: open,
            button: true,
            child: InkWell(
              onTap: () {
                setState(() => _expanded = !open);
                if (!open && _body == null && message.truncated) _load();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    CustomPaint(
                      size: const Size(8, 8),
                      painter: _DisclosureTriangle(
                        open,
                        colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 3),
                    Expanded(
                      child: Text(
                        activityDetailLabel(context, message),
                        style: TextStyle(
                          fontFamily: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.fontFamily,
                          fontSize: 12,
                          height: 1.2666667,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (open) ...[
            if (text.isNotEmpty)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: layout.processHeight == 0
                      ? double.infinity
                      : MediaQuery.sizeOf(context).height *
                            layout.processHeight /
                            100,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final entry in parts.entries)
                        _card(
                          context,
                          appearance,
                          entry.key,
                          entry.value,
                          metadata['kind'] == 'commandExecution',
                          more,
                        ),
                    ],
                  ),
                ),
              ),
            if (more || _failed)
              TextButton(
                onPressed: _loading || widget.model == null ? null : _load,
                child: Text(
                  _loading
                      ? words(context, '正在读取…', 'Loading…')
                      : _failed
                      ? words(
                          context,
                          '读取失败，点击重试',
                          'Could not load. Click to retry',
                        )
                      : _body == null
                      ? words(context, '展开完整内容', 'Show full content')
                      : words(context, '继续加载正文', 'Load more text'),
                ),
              ),
            ...widget.attachments,
          ],
        ],
      ),
    );
  }

  Widget _card(
    BuildContext context,
    ChatAppearance appearance,
    String part,
    String value,
    bool command,
    bool more,
  ) {
    final layout = appearance.layout;
    final name = switch (part) {
      'input' =>
        command
            ? words(context, '命令', 'Command')
            : words(context, '输入', 'Input'),
      'output' => words(context, '输出', 'Output'),
      _ => words(context, '内容', 'Content'),
    };
    final expanded =
        _sections[part] ??
        switch (part) {
          'input' => layout.inputOpen,
          'output' => layout.outputOpen,
          _ => true,
        };
    final wrap = _wrap[part] ?? layout.codeWrap;
    final body = SelectableText(
      value,
      style: TextStyle(
        fontFamily: appearance.codeFamily,
        fontSize: appearance.codeSize,
        height: 1.65,
      ),
    );
    return Container(
      key: ValueKey(('activity', widget.message.id, part)),
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(12, 0, 8, 8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: part == 'body'
                    ? Text(name)
                    : TextButton.icon(
                        style: TextButton.styleFrom(
                          alignment: Alignment.centerLeft,
                          padding: EdgeInsets.zero,
                        ),
                        icon: Icon(
                          expanded ? Icons.expand_less : Icons.expand_more,
                        ),
                        onPressed: () =>
                            setState(() => _sections[part] = !expanded),
                        label: Text(name),
                      ),
              ),
              IconButton(
                tooltip: wrap
                    ? words(context, '取消自动换行', 'Disable wrapping')
                    : words(context, '自动换行', 'Wrap code'),
                isSelected: wrap,
                icon: const Icon(Icons.wrap_text, size: 18),
                onPressed: () => setState(() => _wrap[part] = !wrap),
              ),
              IconButton(
                tooltip: more
                    ? words(
                        context,
                        '加载完整内容后复制',
                        'Load all content before copying',
                      )
                    : words(context, '复制$name', 'Copy $name'),
                icon: const Icon(Icons.copy_outlined, size: 18),
                onPressed: more || value.isEmpty
                    ? null
                    : () async {
                        try {
                          await Clipboard.setData(ClipboardData(text: value));
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(words(context, '已复制', 'Copied')),
                              ),
                            );
                          }
                        } catch (error) {
                          if (context.mounted) showFailure(context, error);
                        }
                      },
              ),
            ],
          ),
          if (expanded)
            wrap
                ? body
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: body,
                  ),
        ],
      ),
    );
  }
}

Map<String, String> activityParts(String text, Json metadata) {
  final length = metadata['activityInputLength'],
      offset = metadata['activityOutputOffset'];
  if (length is! int ||
      offset is! int ||
      length < 0 ||
      offset < length ||
      offset > text.length) {
    return {'body': text};
  }
  final characters = text.runes;
  if (offset > characters.length) return {'body': text};
  return {
    if (length > 0) 'input': String.fromCharCodes(characters.take(length)),
    'output': String.fromCharCodes(characters.skip(offset)),
  };
}

class _DisclosureTriangle extends CustomPainter {
  const _DisclosureTriangle(this.open, this.color);
  final bool open;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    if (open) {
      path.moveTo(0, 1);
      path.lineTo(size.width, 1);
      path.lineTo(size.width / 2, size.height - 1);
    } else {
      path.moveTo(1, 0);
      path.lineTo(size.width - 1, size.height / 2);
      path.lineTo(1, size.height);
    }
    canvas.drawPath(path..close(), Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _DisclosureTriangle old) =>
      old.open != open || old.color != color;
}
