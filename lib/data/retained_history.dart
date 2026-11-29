import 'package:flutter/foundation.dart';

import 'bridge_types.dart';

abstract interface class OfflineInspectionReader {
  Future<String> offlineInspections(
    Computer computer,
    SessionRef session, {
    String? account,
  });
}

abstract interface class OfflineHistoryReader {
  Future<List<ArchivedChat>> offlineChats(Computer computer);
  Future<HistoryPage> offlineHistory(
    Computer computer,
    SessionRef session,
    int offset,
  );
  Future<DownloadChunk> offlineAttachment(
    Computer computer,
    SessionRef session,
    String version,
    int offset, {
    ArchiveReadAccess? access,
    String? recordKey,
  });
  Future<HistoryCleanup> clearOfflineHistory(
    Computer computer,
    int start,
    int end,
  );
}

abstract interface class RetainedHistoryRepository {
  Future<List<LocalArchiveAccount>> retainedHistory({
    bool includePartial = false,
  });
  Future<LocalHistoryLease?> authorizeHistory(
    LocalArchiveAccount account, {
    required String reason,
    required bool Function() current,
  });
  Future<HistoryCleanup> clearRetainedHistory(
    LocalArchiveAccount account,
    int start,
    int end,
  );
}

/// A cleanup inventory contains original question times, not message bodies.
abstract interface class HistoryCleanupRepository {
  Future<List<int>> retainedQuestionTimes(LocalArchiveAccount account);
  Future<HistoryCleanup> clearRetainedDates(
    LocalArchiveAccount account,
    List<ArchiveDateRange> ranges,
  );
}

abstract class LocalHistoryLease extends ChangeNotifier
    implements OfflineHistoryReader {
  LocalArchiveAccount get account;
  bool get valid;
  Future<void> close();
}
