import 'dart:convert';

import 'bridge_types.dart';

Map<String, dynamic> conversationRow(ChatMessage row) =>
    Map<String, dynamic>.from(jsonDecode(row.metadata) as Map);

ChatMessage syncChatMessage(Map<String, dynamic> row) => ChatMessage(
  id: (row['key'] ?? row['id']).toString(),
  role: row['role'] as String? ?? '',
  title: row['title'] as String? ?? '',
  text: row['text'] as String? ?? '',
  output: row['output'] as String? ?? '',
  truncated: (row['truncated'] ?? row['hasDetail']) == true,
  attachments: [
    for (final item
        in (row['attachments'] as List? ?? const []).whereType<Map>())
      if (_attachmentIdentity(item) case final identity?)
        Attachment(
          id: identity.$1,
          name: item['name'] as String? ?? '',
          image:
              item['image'] == true ||
              (item['mime'] as String? ?? '').startsWith('image/') ||
              const {'image', 'localImage', 'toolImage'}.contains(item['type']),
          source: identity.$2,
          hasThumbnail:
              identity.$2 == 'upload' &&
              (item['thumb'] as String? ?? '').startsWith('image/'),
        ),
  ],
  metadata: jsonEncode(row),
);

(String, String)? _attachmentIdentity(Map item) {
  final upload = item['uploadId'] ?? item['id'];
  if (upload is String &&
      RegExp(
        r'^(?:[0-9a-fA-F]{32}|[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})$',
      ).hasMatch(upload)) {
    return (upload, 'upload');
  }
  final desktop = item['desktopId'];
  if (desktop is String && RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(desktop)) {
    return (desktop, 'desktop');
  }
  return null;
}

/// Stable native identities join windows whose native order may have shifted
/// after a long process grew. Only explicit deletion evidence removes a row.
List<ChatMessage> mergeConversationRows(
  List<ChatMessage> loaded,
  List<ChatMessage> incoming, {
  bool older = false,
  bool range = false,
  Set<String> deleted = const {},
}) {
  final prior = loaded.where((row) => !deleted.contains(row.id)).toList();
  final fresh = incoming.where((row) => !deleted.contains(row.id)).toList();
  final positions = {for (final (i, row) in prior.indexed) row.id: i};
  final keys = fresh.map((row) => row.id).toSet();
  Iterable<ChatMessage> retained(int start, [int? end]) =>
      prior.sublist(start, end).where((row) => !keys.contains(row.id));
  final merged = <ChatMessage>[], pending = <ChatMessage>[];
  var boundary = 0;
  for (final row in fresh) {
    final position = positions[row.id];
    if (position == null) {
      pending.add(row);
      continue;
    }
    if (position >= boundary) {
      merged.addAll(retained(boundary, position));
      boundary = position + 1;
    }
    merged.addAll([...pending, row]);
    pending.clear();
  }
  if (boundary == 0 && range && prior.isNotEmpty) return prior;
  if (boundary == 0 && !older) {
    merged.addAll([...prior, ...pending]);
  } else {
    merged.addAll([...pending, ...retained(boundary)]);
  }
  return merged;
}
