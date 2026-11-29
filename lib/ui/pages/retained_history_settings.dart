part of 'offline_history_page.dart';

Future<void> _openRetainedHistorySettings(
  BuildContext context,
  BridgeViewModel model,
  Strings strings,
  RetainedHistoryRepository repository, {
  required bool clear,
  String? computerId,
}) async {
  if (clear && repository is HistoryCleanupRepository) {
    await openHistoryCleanup(context, model, computerId: computerId);
    return;
  }
  final guard = _RetainedSettingsGuard(model);
  try {
    await _showRetainedHistorySettings(
      context,
      model,
      strings,
      repository,
      guard,
      clear: clear,
      computerId: computerId,
    );
  } finally {
    guard.dispose();
  }
}

class _RetainedSettingsGuard {
  _RetainedSettingsGuard(this.model) : generation = model.connectionGeneration {
    model.addListener(changed);
    model.repository.archiveAccessChanges?.addListener(invalidate);
  }
  final BridgeViewModel model;
  final int generation;
  bool valid = true;
  void invalidate() {
    valid = false;
  }

  void changed() {
    if (!model.foreground || model.connectionGeneration != generation) {
      invalidate();
    }
  }

  void dispose() {
    model.removeListener(changed);
    model.repository.archiveAccessChanges?.removeListener(invalidate);
  }
}

Future<void> _showRetainedHistorySettings(
  BuildContext context,
  BridgeViewModel model,
  Strings strings,
  RetainedHistoryRepository repository,
  _RetainedSettingsGuard guard, {
  required bool clear,
  String? computerId,
}) async {
  final generation = model.connectionGeneration;
  final revisions = <String, int>{};
  Computer computer(LocalArchiveAccount account) =>
      model.computers
          .where((computer) => computer.id == account.computerId)
          .firstOrNull ??
      Computer(
        id: account.computerId,
        name: account.name,
        baseUrl: '',
        connectionType: ConnectionType.direct,
      );
  bool current(LocalArchiveAccount account) =>
      guard.valid &&
      context.mounted &&
      model.foreground &&
      model.connectionGeneration == generation &&
      revisions[account.scope] ==
          model.repository.archiveAccessRevision(computer(account));
  final accounts = repository.retainedHistory(includePartial: clear).then((
    accounts,
  ) {
    for (final account in accounts) {
      revisions[account.scope] = model.repository.archiveAccessRevision(
        computer(account),
      );
    }
    return accounts
        .where(
          (account) => computerId == null || account.computerId == computerId,
        )
        .toList();
  });
  final selected = <String>{};
  List<LocalArchiveAccount>? picked;
  if (computerId != null && !clear) {
    try {
      final rows = await accounts;
      if (rows.length == 1 && current(rows.single)) picked = rows;
    } catch (_) {
      // The selector below presents the read failure and cleanup action.
    }
  }
  if (!context.mounted || !guard.valid) return;
  picked ??= await showDialog<List<LocalArchiveAccount>>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: Listenable.merge([
        model,
        ?model.repository.archiveAccessChanges,
      ]),
      builder: (context, _) => StatefulBuilder(
        builder: (context, update) => FutureBuilder(
          future: accounts,
          builder: (context, snapshot) {
            final rows =
                snapshot.data?.where(current).toList() ??
                <LocalArchiveAccount>[];
            return BridgePicker(
              title: clear
                  ? words(context, '选择要清除缓存的电脑', 'Select computers to clear')
                  : words(context, '保留的离线记录', 'Retained offline history'),
              actions: [
                if (clear)
                  FilledButton(
                    onPressed:
                        rows.any((account) => selected.contains(account.scope))
                        ? () => Navigator.pop(
                            context,
                            rows
                                .where(
                                  (account) => selected.contains(account.scope),
                                )
                                .toList(),
                          )
                        : null,
                    child: Text(words(context, '继续', 'Continue')),
                  ),
              ],
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (snapshot.connectionState != ConnectionState.done)
                    const LinearProgressIndicator(minHeight: 2)
                  else if (snapshot.hasError)
                    Text(
                      words(
                        context,
                        '无法读取离线缓存',
                        'Unable to read offline cache',
                      ),
                    )
                  else if (rows.isEmpty)
                    Text(
                      words(
                        context,
                        '暂无保留的离线记录',
                        'No retained offline history',
                      ),
                    ),
                  for (final account in rows)
                    if (clear)
                      CheckboxListTile(
                        key: ValueKey(('clear-retained', account.scope)),
                        contentPadding: EdgeInsets.zero,
                        title: Text(account.name),
                        value: selected.contains(account.scope),
                        onChanged: (value) => update(() {
                          if (value == true) {
                            selected.add(account.scope);
                          } else {
                            selected.remove(account.scope);
                          }
                        }),
                      )
                    else
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.desktop_windows_outlined),
                        title: Text(account.name),
                        onTap: () {
                          if (current(account)) {
                            Navigator.pop(context, [account]);
                          }
                        },
                      ),
                  if (!clear)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.delete_outline),
                      title: Text(
                        words(context, '清除离线缓存', 'Clear offline cache'),
                      ),
                      onTap: () =>
                          Navigator.pop(context, <LocalArchiveAccount>[]),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );
  if (context.mounted && guard.valid && picked?.isEmpty == true && !clear) {
    await _openRetainedHistorySettings(
      context,
      model,
      strings,
      repository,
      clear: true,
    );
    return;
  }
  if (!context.mounted ||
      picked == null ||
      picked.isEmpty ||
      !picked.every(current)) {
    return;
  }
  if (clear) {
    await _clearRetainedAccounts(context, model, picked, current);
    return;
  }
  final account = picked.single;
  if (const {'revoked', 'unknownRejected'}.contains(account.status)) {
    final cleanup = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(account.name),
        content: Text(
          words(
            context,
            '登录状态需要验证。请使用原账号重新连接并打开要恢复的会话。',
            'Sign-in needs verification. Reconnect with the original account and open the chat to restore.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(words(context, '关闭', 'Close')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(words(context, '清除缓存', 'Clear cache')),
          ),
        ],
      ),
    );
    if (cleanup == true && context.mounted && current(account)) {
      await _clearRetainedAccounts(context, model, [account], current);
    }
    return;
  }
  LocalHistoryLease? lease;
  var cancelled = false;
  void changed() {
    if (!current(account)) cancelled = true;
  }

  model.addListener(changed);
  model.repository.archiveAccessChanges?.addListener(changed);
  try {
    lease = await repository.authorizeHistory(
      account,
      reason: words(
        context,
        '使用设备屏幕锁验证身份',
        'Verify with your device screen lock',
      ),
      current: () => !cancelled && current(account),
    );
    if (lease == null ||
        !context.mounted ||
        cancelled ||
        !current(account) ||
        !lease.valid) {
      return;
    }
    final target = computer(account);
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _OfflineChats(
          model: model,
          computer: target,
          strings: strings,
          fromSettings: true,
          route: _ArchiveRoute(model, target, fromSettings: true, lease: lease),
        ),
      ),
    );
  } on PlatformException catch (failure) {
    if (context.mounted && current(account)) {
      showFailure(
        context,
        failure.code == 'screen_lock_unavailable'
            ? words(context, '请先设置系统屏幕锁', 'Set up a system screen lock first')
            : failure,
      );
    }
  } catch (failure) {
    if (context.mounted && current(account)) showFailure(context, failure);
  } finally {
    model.removeListener(changed);
    model.repository.archiveAccessChanges?.removeListener(changed);
    await lease?.close();
  }
}

Future<bool> _clearRetainedAccounts(
  BuildContext context,
  BridgeViewModel model,
  List<LocalArchiveAccount> accounts,
  bool Function(LocalArchiveAccount) current,
) async {
  if (model.repository is! RetainedHistoryRepository) return false;
  final repository = model.repository as RetainedHistoryRepository;
  if (repository is HistoryCleanupRepository) {
    return await openHistoryCleanup(
          context,
          model,
          initialScopes: accounts.map((account) => account.scope).toSet(),
        ) ==
        true;
  }
  final range = await showDialog<(int, int, String)>(
    context: context,
    builder: (_) => const _OfflineClearDates(),
  );
  if (range == null || !context.mounted || !accounts.every(current)) {
    return false;
  }
  final confirmed = await confirmAction(
    context,
    words(context, '清除离线缓存？', 'Clear offline cache?'),
    '${range.$3}\n\n${words(context, '选定日期内的整轮聊天会从本机缓存移除。', 'Entire turns in the selected dates will be removed from this device.')}',
    confirm: words(context, '清除', 'Clear'),
  );
  if (!confirmed || !context.mounted || !accounts.every(current)) return false;
  var freed = 0;
  final connection = model.connectionGeneration;
  try {
    for (final account in accounts) {
      // Each native cleanup checks the selected account epoch and clear revision
      // in its transaction. A preceding cleanup intentionally invalidates readers.
      if (!context.mounted ||
          !model.foreground ||
          model.connectionGeneration != connection) {
        return false;
      }
      final result = await repository.clearRetainedHistory(
        account,
        range.$1,
        range.$2,
      );
      freed += result.freedBytes;
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            words(
              context,
              '清理完成，已释放 ${(freed / 1000000).toStringAsFixed(2)} MB',
              'Cleanup complete, freed ${(freed / 1000000).toStringAsFixed(2)} MB',
            ),
          ),
        ),
      );
    }
    return true;
  } catch (failure) {
    if (context.mounted) showFailure(context, failure);
    return false;
  }
}
