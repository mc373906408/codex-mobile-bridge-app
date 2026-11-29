import 'dart:convert';

import 'bridge_types.dart';

Map<String, dynamic> decodeSessionMetadata(String encoded) {
  try {
    final value = jsonDecode(encoded);
    if (value is Map<String, dynamic>) return value;
  } on FormatException {
    return const {};
  }
  return const {};
}

DateTime? parseNativeChatTime(Object? value) {
  if (value is num &&
      value.isFinite &&
      value > 0 &&
      value <= 8640000000000000) {
    return DateTime.fromMillisecondsSinceEpoch(value.toInt());
  }
  if (value is String &&
      RegExp(r'^\d{4}-\d\d-\d\dT.*(?:Z|[+-]\d\d:\d\d)$').hasMatch(value)) {
    return DateTime.tryParse(value)?.toLocal();
  }
  return null;
}

String chatClock(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

String chatListTime(DateTime time) =>
    '${chatClock(time)} ${time.month.toString().padLeft(2, '0')}/${time.day.toString().padLeft(2, '0')}';

DateTime? lastSnapshotUserInputTime(SessionSnapshot snapshot) {
  for (final message in snapshot.history.messages.reversed) {
    if (message.role != 'user') continue;
    final metadata = decodeSessionMetadata(message.metadata);
    if (metadata['interaction'] == 'response' ||
        metadata['synthetic'] == true) {
      continue;
    }
    return parseNativeChatTime(metadata['timestamp']);
  }
  return null;
}

String sessionListRevision(SessionSummary session) {
  if (session.updatedAt.isNotEmpty && session.updatedAt != 'null') {
    return session.updatedAt;
  }
  final data = decodeSessionMetadata(session.metadata);
  return (data['updated_at_ms'] ?? data['updated_at'] ?? data['recency'])
          ?.toString() ??
      '';
}
