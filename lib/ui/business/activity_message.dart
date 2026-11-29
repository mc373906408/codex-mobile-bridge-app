import 'package:flutter/material.dart';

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
  bool _open = false, _loading = false, _failed = false;
  String? _body;
  int? _next = 0;
  Object? _request;

  @override
  void didUpdateWidget(covariant ActivityMessage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (jsonObject(oldWidget.message.metadata)['version'] !=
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
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            expanded: _open,
            button: true,
            child: InkWell(
              onTap: () {
                setState(() => _open = !_open);
                if (_open && _body == null && message.truncated) _load();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    CustomPaint(
                      size: const Size(8, 8),
                      painter: _DisclosureTriangle(
                        _open,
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
          if (_open) ...[
            if ((_body ?? message.text).isNotEmpty)
              Container(
                width: double.infinity,
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .6,
                ),
                padding: const EdgeInsets.all(13),
                decoration: BoxDecoration(
                  color: colors.surfaceContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    _body ??
                        [
                          message.text,
                          message.output,
                        ].where((s) => s.isNotEmpty).join('\n\n'),
                    style: TextStyle(
                      fontFamily: appearance.codeFamily,
                      fontSize: appearance.codeSize,
                      height: 1.65,
                    ),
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
