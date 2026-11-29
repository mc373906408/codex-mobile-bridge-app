import 'package:flutter/material.dart';

import 'common.dart';

String offlineStatusText(
  BuildContext context, {
  required bool editable,
  DateTime? syncedAt,
  bool gaps = false,
  bool list = false,
}) {
  final zh = Localizations.localeOf(context).languageCode == 'zh';
  String two(int value) => value.toString().padLeft(2, '0');
  String stamp(DateTime value) {
    final t = value.toLocal();
    return zh
        ? '${t.year}/${t.month}/${t.day} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}'
        : '${t.month}/${t.day}/${t.year}, ${t.hour % 12 == 0 ? 12 : t.hour % 12}:${two(t.minute)}:${two(t.second)} ${t.hour < 12 ? 'AM' : 'PM'}';
  }

  return [
    if (list) words(context, '离线', 'Offline'),
    editable
        ? words(context, '可编辑草稿', 'Drafts are editable')
        : words(context, '只读', 'Read only'),
    if (syncedAt != null)
      '${words(context, '最后同步', 'Last synced')} ${stamp(syncedAt)}',
    if (gaps)
      words(
        context,
        '本机缓存可能缺少部分聊天记录',
        'Some chat history may be missing from this device',
      ),
  ].join(' · ');
}

class OfflineStatusNotice extends StatefulWidget {
  const OfflineStatusNotice({
    super.key,
    required this.editable,
    this.syncedAt,
    this.gaps = false,
    this.reconnect,
  });
  final bool editable, gaps;
  final DateTime? syncedAt;
  final VoidCallback? reconnect;
  @override
  State<OfflineStatusNotice> createState() => _OfflineStatusNoticeState();
}

class _OfflineStatusNoticeState extends State<OfflineStatusNotice> {
  bool dismissed = false;

  @override
  void didUpdateWidget(OfflineStatusNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.editable != widget.editable ||
        oldWidget.syncedAt != widget.syncedAt ||
        oldWidget.gaps != widget.gaps) {
      dismissed = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (dismissed) return const SizedBox.shrink();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final color = dark ? const Color(0xffe0be79) : const Color(0xff856329);
    return ColoredBox(
      color: dark ? const Color(0xff332c20) : const Color(0xfffff7e6),
      child: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(17, 10, 44, 10),
            child: Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Text(
                    offlineStatusText(
                      context,
                      editable: widget.editable,
                      syncedAt: widget.syncedAt,
                      gaps: widget.gaps,
                    ),
                    style: TextStyle(fontSize: 12, height: 1.6, color: color),
                  ),
                ),
                TextButton(
                  key: const Key('chat-offline-reconnect'),
                  onPressed: widget.reconnect,
                  style: TextButton.styleFrom(
                    foregroundColor: color,
                    minimumSize: const Size(0, 35),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.all(8),
                    textStyle: TextStyle(
                      fontFamily: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.fontFamily,
                      fontSize: 12,
                      height: 1.6,
                    ),
                  ),
                  child: Text(words(context, '重新连接', 'Reconnect')),
                ),
              ],
            ),
          ),
          Positioned(
            right: 6,
            top: 0,
            bottom: 0,
            child: Center(
              child: IconButton(
                tooltip: words(context, '关闭提示', 'Dismiss notice'),
                onPressed: () => setState(() => dismissed = true),
                style: IconButton.styleFrom(
                  minimumSize: const Size(32, 32),
                  maximumSize: const Size(32, 32),
                  padding: EdgeInsets.zero,
                  foregroundColor: color,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: Text(
                  '×',
                  style: TextStyle(fontSize: 20, height: 1, color: color),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
