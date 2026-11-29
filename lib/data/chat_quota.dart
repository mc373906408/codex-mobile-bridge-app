typedef QuotaJson = Map<String, dynamic>;

QuotaJson _object(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : const {};
List<QuotaJson> _rows(Object? value) => value is List
    ? value.whereType<Map>().map(_object).toList(growable: false)
    : const [];
num? _number(Object? value) => value is num && value.isFinite ? value : null;

class QuotaWindow {
  QuotaWindow(QuotaJson value)
    : minutes = switch (_number(value['windowDurationMins'])) {
        final duration? when duration > 0 => duration,
        _ => const {
          '5h': 300,
          'weekly': 10080,
          '7d': 10080,
          'daily': 1440,
          '1d': 1440,
        }[value['window']],
      },
      remainingPercent = switch (_number(value['remainingPercent'])) {
        final percent? when percent >= 0 && percent <= 100 =>
          (percent * 10).round() / 10,
        _ => null,
      },
      kind = (value['kind'] ?? value['window'] ?? value['id'] ?? 'quota')
          .toString(),
      reset = _date(value['resetsAt']) ?? _date(value['resetAt']),
      label = value['label'] is String ? value['label'] as String : '',
      resetNote = value['resetNote'] is String
          ? value['resetNote'] as String
          : '',
      remaining = _number(value['remaining']),
      total = _number(value['total']),
      unit = value['unit'] is String ? value['unit'] as String : '';

  final num? minutes, remainingPercent, remaining, total;
  final DateTime? reset;
  final String kind, label, resetNote, unit;

  String get column =>
      minutes == null ? kind : 'duration:${formatQuotaNumber(minutes!)}';

  static DateTime? _date(Object? value) {
    final seconds = _number(value);
    if (seconds == null || seconds <= 0 || seconds > 253402300799) return null;
    return DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round());
  }

  static List<QuotaWindow> read(Object? value) =>
      _rows(value).map(QuotaWindow.new).toList()..sort(
        (left, right) => (left.minutes ?? double.infinity).compareTo(
          right.minutes ?? double.infinity,
        ),
      );

  String get duration {
    final value = minutes;
    if (value == null) return label;
    if (value % 1440 == 0) return '${value ~/ 1440}d';
    if (value % 60 == 0) return '${value ~/ 60}h';
    return '${formatQuotaNumber(value)}m';
  }
}

String formatQuotaNumber(num value) => value == value.roundToDouble()
    ? value.toInt().toString()
    : value.toString();

class QuotaPool {
  QuotaPool(QuotaJson row)
    : name = row['name'] is String ? row['name'] as String : '',
      id = row['id'] is String ? row['id'] as String : '',
      windows = QuotaWindow.read(row['windows'] ?? row['buckets']),
      models =
          (row['models'] is List
                  ? (row['models'] as List).whereType<String>()
                  : const <String>[])
              .toList();

  final String name, id;
  final List<QuotaWindow> windows;
  final List<String> models;
}

class ChatQuota {
  factory ChatQuota.saved(QuotaJson summary) => ChatQuota._(
    summary,
    visible:
        _rows(summary['groups']).isNotEmpty ||
        _rows(summary['items']).isNotEmpty ||
        (summary['credits'] is String && summary['credits'] != ''),
    windows: const [],
  );
  ChatQuota._(
    QuotaJson summary, {
    required this.visible,
    required this.windows,
    this.error,
  }) : pools = _rows(summary['groups']).map(QuotaPool.new).toList(),
       summary = Map.unmodifiable(summary);

  factory ChatQuota.codex(QuotaJson data, {Object? error}) {
    final groups = data['visible'] == true
        ? _rows(data['limits'])
        : <QuotaJson>[];
    final selected =
        groups.where((pool) => pool['id'] == 'codex').firstOrNull ??
        (groups.length == 1 ? groups.single : null);
    return ChatQuota._(
      {
        'groups': groups,
        'checkedAt': data['updatedAt'],
        'status': data['status'],
      },
      visible: data['visible'] == true,
      windows: QuotaWindow.read(selected?['windows']),
      error:
          error ??
          (data['error'] is String && data['error'] != ''
              ? data['error']
              : null),
    );
  }

  factory ChatQuota.desktop(QuotaJson state, QuotaJson? catalog, String model) {
    final usage = _object(catalog?['usageSummary']);
    final active = _rows(catalog?['models'])
        .where((item) => item['id'] == model)
        .firstOrNull;
    final source = usage.isEmpty
        ? state['quotaWindows']
        : active?['quotaWindows'];
    final windows = QuotaWindow.read(source);
    return ChatQuota._(
      usage.isNotEmpty
          ? usage
          : {
              'status': state['quotaStatus'],
              if (windows.isNotEmpty)
                'groups': [
                  {
                    'name': state['modelDisplayName'] ?? model,
                    'windows': source,
                  },
                ],
            },
      visible:
          windows.isNotEmpty ||
          _rows(usage['groups']).isNotEmpty ||
          _rows(usage['items']).isNotEmpty ||
          (usage['credits'] is String && usage['credits'] != ''),
      windows: windows,
    );
  }

  ChatQuota withError(Object value) =>
      ChatQuota._(summary, visible: visible, windows: windows, error: value);

  final bool visible;
  final QuotaJson summary;
  final List<QuotaWindow> windows;
  final List<QuotaPool> pools;
  final Object? error;
  bool get stale => error != null || summary['status'] == 'stale';
  DateTime? get checkedAt => QuotaWindow._date(summary['checkedAt']);
  List<QuotaJson> get legacy => _rows(summary['items']);
}
