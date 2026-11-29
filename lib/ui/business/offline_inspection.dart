import 'package:flutter/material.dart';

import '../../data/chat_quota.dart';
import '../design/bridge_picker.dart';
import 'chat_quota.dart';
import 'common.dart';

bool inspectingOffline(SessionBusiness scope) =>
    scope.localOnly || scope.model.isReadingOffline;

DateTime? inspectionTime(Object? value) {
  if (value is String) return DateTime.tryParse(value)?.toLocal();
  if (value is! num || !value.isFinite || value <= 0) return null;
  final milliseconds = value < 1e12 ? value * 1000 : value;
  if (milliseconds > 253402300799999) return null;
  return DateTime.fromMillisecondsSinceEpoch(milliseconds.round());
}

String inspectionStatus(BuildContext context, DateTime? time) {
  if (time == null) return words(context, '本机暂无记录', 'No local record yet.');
  final local = time.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  final stamp = words(
    context,
    '${local.year}/${local.month}/${local.day} ${two(local.hour)}:${two(local.minute)}:${two(local.second)}',
    '${local.month}/${local.day}/${local.year}, ${local.hour % 12 == 0 ? 12 : local.hour % 12}:${two(local.minute)}:${two(local.second)} ${local.hour < 12 ? 'AM' : 'PM'}',
  );
  return '${words(context, '最后同步', 'Last synced')} · $stamp';
}

/// Inspection retains the account and connection that produced the reading.
/// A cold archive never borrows a currently open chat's in-memory caches.
Future<void> openOfflineInspection(
  BuildContext context,
  SessionBusiness scope, {
  required bool models,
}) {
  final readings = scope.inspections().then<AsyncSnapshot<Json>>(
    (value) => AsyncSnapshot.withData(ConnectionState.done, value),
    onError: (Object error, StackTrace stack) =>
        AsyncSnapshot<Json>.withError(ConnectionState.done, error, stack),
  );
  return showDialog<void>(
    context: context,
    barrierColor: const Color(0x66111827),
    builder: (context) => ListenableBuilder(
      listenable: scope.changes,
      builder: (context, _) {
        final current =
            scope.current &&
            (scope.localOnly ||
                inspectingOffline(scope) &&
                    scope.model.selected == scope.session &&
                    scope.model.snapshot?.accountIdentity ==
                        scope.snapshot.accountIdentity);
        if (!current) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
              Navigator.pop(context);
            }
          });
        }
        return FutureBuilder<AsyncSnapshot<Json>>(
          future: readings,
          builder: (context, result) {
            final saved = current
                ? jsonObject(result.data?.data?[models ? 'models' : 'quota'])
                : <String, dynamic>{};
            final rows = jsonRows(saved['rows']);
            final quota = models
                ? null
                : ChatQuota.saved(jsonObject(saved['value']));
            final time = inspectionTime(saved['syncedAt']);
            return BridgePicker(
              key: ValueKey(
                models ? 'offline-model-dialog' : 'offline-quota-dialog',
              ),
              title: models
                  ? words(context, '可用模型', 'Available models')
                  : words(context, '剩余额度', 'Remaining quota'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (models && saved.isNotEmpty)
                    if (rows.isEmpty)
                      Text(words(context, '暂未提供可用模型', 'No models available'))
                    else
                      Padding(
                        padding: const EdgeInsets.only(top: 2, bottom: 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final row in rows)
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const SizedBox(width: 24),
                                  const Text(
                                    '•  ',
                                    style: TextStyle(
                                      fontSize: 14,
                                      height: 17 / 14,
                                    ),
                                  ),
                                  Expanded(
                                    child: Text(
                                      textValue(row['name'] ?? row['id']),
                                      style: const TextStyle(
                                        fontSize: 14,
                                        height: 17 / 14,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                  if (quota?.visible == true) QuotaSummary(value: quota!),
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: models ? 6 : 10),
                    child: Text(
                      result.data?.hasError == true
                          ? businessError(context, result.data?.error)
                          : inspectionStatus(context, time),
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.6,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    ),
  );
}
