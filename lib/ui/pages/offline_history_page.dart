import 'dart:convert';

import 'package:flutter/material.dart';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';

import '../../data/bridge_repository.dart';
import '../../data/composer_preferences.dart';
import '../../l10n/strings.dart';
import '../business/archived_attachment.dart';
import '../business/appearance_settings.dart';
import '../business/common.dart';
import '../business/history_cleanup.dart';
import '../business/offline_status.dart';
import '../business/composer_toolbar.dart';
import '../business/model_settings.dart';
import '../business/context_usage.dart';
import '../business/chat_quota.dart';
import 'session_list_tile.dart';
import '../business/turn_completion.dart';
import '../design/bridge_picker.dart';
import '../message_card.dart';
import '../provider_name.dart';
import 'chat_transcript.dart';
import 'client_list_swipe.dart';
import '../design/shared_typography.dart';

part 'retained_history_settings.dart';

class _ArchiveRoute {
  _ArchiveRoute(
    this.model,
    this.computer, {
    this.fromSettings = false,
    this.lease,
  }) : connection = model.connectionGeneration,
       access = model.repository.archiveAccessRevision(computer),
       account = _account(model, computer);

  final BridgeViewModel model;
  final Computer computer;
  final bool fromSettings;
  final LocalHistoryLease? lease;
  OfflineHistoryReader get archive => lease ?? model.archiveRepository!;
  final int connection, access;
  final (SessionRef, String)? account;

  static (SessionRef, String)? _account(
    BridgeViewModel model,
    Computer computer,
  ) {
    final value = model.snapshot;
    return value?.session.computerId == computer.id
        ? (value!.session, value.accountIdentity)
        : null;
  }

  bool get current =>
      model.foreground &&
      model.connectionGeneration == connection &&
      model.repository.archiveAccessRevision(computer) == access &&
      _account(model, computer) == account &&
      (lease != null
          ? lease!.valid
          : fromSettings
          ? model.computers.contains(computer)
          : model.computer == computer);

  Listenable get changes =>
      Listenable.merge([model, ?model.repository.archiveAccessChanges, ?lease]);
}

Future<void> openLocalHistorySettings(
  BuildContext context,
  BridgeViewModel model,
  Strings strings,
  List<Computer> computers, {
  bool clear = false,
}) async {
  if (model.repository case final RetainedHistoryRepository retained) {
    return _openRetainedHistorySettings(
      context,
      model,
      strings,
      retained,
      clear: clear,
    );
  }
  final archive = model.archiveRepository;
  if (archive == null) return;
  final routes = {
    for (final computer in computers)
      computer: _ArchiveRoute(model, computer, fromSettings: true),
  };
  bool current(Computer computer) => routes[computer]?.current == true;
  final failures = <Computer, Object>{};
  Future<Computer?> candidate(Computer computer) async {
    try {
      final chats = await archive.offlineChats(computer);
      if (chats.isNotEmpty ||
          clear && await archive.historyTransferProgress(computer) != null) {
        return computer;
      }
    } catch (error) {
      failures[computer] = error;
      return null;
    }
    return null;
  }

  final candidates = Future.wait(computers.map(candidate));
  final selected = <Computer>{};
  final picked = await showDialog<List<Computer>>(
    context: context,
    builder: (_) => ListenableBuilder(
      listenable: Listenable.merge([
        model,
        ?model.repository.archiveAccessChanges,
      ]),
      builder: (context, _) => StatefulBuilder(
        builder: (context, update) => FutureBuilder(
          future: candidates,
          builder: (context, snapshot) {
            final rows =
                snapshot.data?.whereType<Computer>().where(current).toList() ??
                <Computer>[];
            final errors = failures.entries.where(
              (entry) => current(entry.key),
            );
            return BridgePicker(
              title: clear
                  ? words(context, '选择要清除缓存的电脑', 'Select computers to clear')
                  : words(context, '保留的离线记录', 'Retained offline history'),
              actions: [
                if (clear)
                  FilledButton(
                    onPressed: !rows.any(selected.contains)
                        ? null
                        : () => Navigator.pop(
                            context,
                            rows.where(selected.contains).toList(),
                          ),
                    child: Text(words(context, '继续', 'Continue')),
                  ),
              ],
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (snapshot.connectionState != ConnectionState.done)
                    const LinearProgressIndicator(minHeight: 2)
                  else if (rows.isEmpty && errors.isEmpty)
                    Text(
                      words(
                        context,
                        '暂无保留的离线记录',
                        'No retained offline history',
                      ),
                    ),
                  for (final failure in errors)
                    ListTile(
                      title: Text(model.computerName(failure.key)),
                      subtitle: Text(
                        words(
                          context,
                          '无法读取离线缓存',
                          'Unable to read offline cache',
                        ),
                      ),
                    ),
                  for (final computer in rows)
                    if (clear)
                      CheckboxListTile(
                        key: ValueKey(('clear-offline', computer.id)),
                        contentPadding: EdgeInsets.zero,
                        title: Text(model.computerName(computer)),
                        value: selected.contains(computer),
                        onChanged: (value) => update(() {
                          if (value == true) {
                            selected.add(computer);
                          } else {
                            selected.remove(computer);
                          }
                        }),
                      )
                    else
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.desktop_windows_outlined),
                        title: Text(model.computerName(computer)),
                        onTap: () {
                          if (current(computer)) {
                            Navigator.pop(context, [computer]);
                          }
                        },
                      ),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );
  if (!context.mounted ||
      picked == null ||
      picked.isEmpty ||
      !picked.every(current)) {
    return;
  }
  if (clear) {
    await _clearHistory(context, model, picked, current);
  } else {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _OfflineChats(
          model: model,
          computer: picked.single,
          strings: strings,
          fromSettings: true,
          route: routes[picked.single]!,
        ),
      ),
    );
  }
}

Future<bool> _clearHistory(
  BuildContext context,
  BridgeViewModel model,
  List<Computer> computers,
  bool Function(Computer) current,
) async {
  final range = await showDialog<(int, int, String)>(
    context: context,
    builder: (_) => const _OfflineClearDates(),
  );
  if (range == null || !context.mounted || !computers.every(current)) {
    return false;
  }
  final (start, end, label) = range;
  final confirmed = await confirmAction(
    context,
    words(context, '清除离线缓存？', 'Clear offline cache?'),
    '$label\n\n${words(context, '选定日期内的整轮聊天会从本机缓存移除。', 'Entire turns in the selected dates will be removed from this device.')}',
    confirm: words(context, '清除', 'Clear'),
  );
  if (!confirmed || !context.mounted || !computers.every(current)) return false;
  var freed = 0;
  try {
    for (final computer in computers) {
      if (!context.mounted || !computers.every(current)) return false;
      final result = await model.clearArchive(computer, start, end);
      freed += result.freedBytes;
    }
    if (context.mounted && computers.every(current)) {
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
  } catch (failure) {
    if (context.mounted && computers.every(current)) {
      showFailure(context, failure);
    }
    return false;
  }
  return true;
}

class _OfflineClearDates extends StatefulWidget {
  const _OfflineClearDates();
  @override
  State<_OfflineClearDates> createState() => _OfflineClearDatesState();
}

class _OfflineClearDatesState extends State<_OfflineClearDates> {
  late DateTime start = DateUtils.dateOnly(DateTime.now());
  late DateTime end = start;
  bool invalid = false;

  Future<void> pick(bool first) async {
    final value = await showDatePicker(
      context: context,
      initialDate: first ? start : end,
      firstDate: DateTime(1970),
      lastDate: DateTime(2100),
    );
    if (value != null && mounted) {
      setState(() {
        if (first) {
          start = value;
        } else {
          end = value;
        }
        invalid = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final dates = MaterialLocalizations.of(context);
    return BridgePicker(
      title: words(context, '按原始提问日期清除', 'Clear by original question date'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final first in [true, false])
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                first
                    ? words(context, '开始日期', 'Start date')
                    : words(context, '结束日期', 'End date'),
              ),
              trailing: TextButton(
                key: ValueKey(
                  first ? 'offline-clear-start' : 'offline-clear-end',
                ),
                onPressed: () => pick(first),
                child: Text(dates.formatCompactDate(first ? start : end)),
              ),
            ),
          if (invalid)
            Text(
              words(
                context,
                '结束日期不能早于开始日期',
                'End date cannot be before start date',
              ),
            ),
          TextButton.icon(
            onPressed: () {
              if (end.isBefore(start)) {
                setState(() => invalid = true);
                return;
              }
              Navigator.pop(context, (
                start.millisecondsSinceEpoch,
                DateTime(
                  end.year,
                  end.month,
                  end.day + 1,
                ).millisecondsSinceEpoch,
                '${dates.formatShortDate(start)} – ${dates.formatShortDate(end)}',
              ));
            },
            icon: const Icon(Icons.calendar_today_outlined),
            label: Text(words(context, '清除选定日期', 'Clear selected dates')),
          ),
          TextButton.icon(
            onPressed: () => Navigator.pop(context, (
              -0x8000000000000000,
              0x7fffffffffffffff,
              words(context, '全部日期', 'All dates'),
            )),
            icon: const Icon(Icons.delete_outline),
            label: Text(words(context, '全部日期', 'All dates')),
          ),
        ],
      ),
    );
  }
}

class OfflineHistoryEntry extends StatefulWidget {
  const OfflineHistoryEntry({
    super.key,
    required this.model,
    required this.computer,
    required this.strings,
  });
  final BridgeViewModel model;
  final Computer computer;
  final Strings strings;

  @override
  State<OfflineHistoryEntry> createState() => _OfflineHistoryEntryState();
}

class _OfflineHistoryEntryState extends State<OfflineHistoryEntry> {
  late final route = _ArchiveRoute(widget.model, widget.computer);
  late Future<bool> chats = available();

  Future<bool> available() async {
    if (widget.model.repository case final RetainedHistoryRepository retained) {
      return (await retained.retainedHistory()).any(
        (account) => account.computerId == widget.computer.id,
      );
    }
    return (await widget.model.archiveRepository!.offlineChats(widget.computer))
        .isNotEmpty;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: route.changes,
    builder: (context, _) => FutureBuilder<bool>(
      future: chats,
      builder: (context, result) {
        if (result.data != true || !route.current) {
          return const SizedBox.shrink();
        }
        return OutlinedButton.icon(
          onPressed: () async {
            if (!route.current) return;
            if (widget.model.repository
                case final RetainedHistoryRepository retained) {
              await _openRetainedHistorySettings(
                context,
                widget.model,
                widget.strings,
                retained,
                clear: false,
                computerId: widget.computer.id,
              );
            } else {
              await Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => _OfflineChats(
                    model: widget.model,
                    computer: widget.computer,
                    strings: widget.strings,
                    route: route,
                  ),
                ),
              );
            }
            if (mounted && route.current) {
              setState(() => chats = available());
            }
          },
          icon: const Icon(Icons.inventory_2_outlined, size: 18),
          label: Text(words(context, '离线聊天', 'Offline chats')),
        );
      },
    ),
  );
}

class _OfflineChats extends StatefulWidget {
  const _OfflineChats({
    required this.model,
    required this.computer,
    required this.strings,
    this.fromSettings = false,
    required this.route,
  });
  final BridgeViewModel model;
  final Computer computer;
  final Strings strings;
  final bool fromSettings;
  final _ArchiveRoute route;

  @override
  State<_OfflineChats> createState() => _OfflineChatsState();
}

class _OfflineChatsState extends State<_OfflineChats> {
  _ArchiveRoute get route => widget.route;
  List<ArchivedChat> rows = const [];
  Provider? provider;
  String entry = '';
  bool projectCollapsed = false;
  int catalogRevision = 0;
  String filter = '';
  bool archived = false, byProject = false;
  String source = 'all';
  bool loading = true, clearing = false;
  Object? error;
  OfflineHistoryReader get archive => route.archive;
  bool get current => mounted && route.current;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (!current) return;
    try {
      final values = await archive.offlineChats(widget.computer);
      if (current) {
        setState(() {
          rows = values.toList()
            ..sort((a, b) => b.storedAt.compareTo(a.storedAt));
          if (provider == null) {
            provider = rows.firstOrNull?.session.provider;
            entry = rows.firstOrNull?.session.entry ?? '';
          }
          catalogRevision++;
          error = null;
          loading = false;
        });
      }
    } catch (failure) {
      if (current) {
        setState(() {
          rows = const [];
          error = failure;
          loading = false;
        });
      }
    }
  }

  Future<void> clear() async {
    if (!current) return;
    setState(() => clearing = true);
    try {
      final changed = route.lease != null
          ? await _clearRetainedAccounts(context, widget.model, [
              route.lease!.account,
            ], (_) => current)
          : await _clearHistory(context, widget.model, [
              widget.computer,
            ], (_) => current);
      if (current && changed) await load();
    } finally {
      if (mounted) setState(() => clearing = false);
    }
  }

  @override
  Widget build(BuildContext context) => BridgeSharedTypography(
    child: ListenableBuilder(
      listenable: route.changes,
      builder: (context, _) {
        final colors = Theme.of(context).colorScheme;
        final clientsByKey = <(Provider, String), ClientInfo>{};
        for (final row in rows) {
          final session = row.session;
          clientsByKey.putIfAbsent(
            (session.provider, session.entry),
            () => ClientInfo(
              provider: session.provider,
              entry: session.entry,
              name: providerName(session.provider),
              enabled: true,
              connected: false,
              readable: true,
              reason: '',
            ),
          );
        }
        final clients = clientsByKey.values.toList();
        void selectClient(ClientInfo client) {
          if (!current) return;
          setState(() {
            provider = client.provider;
            entry = client.entry;
          });
        }

        String clientName(ClientInfo client) =>
            client.name.isEmpty ? providerName(client.provider) : client.name;
        final activeClient = clientsByKey[(provider, entry)];
        final visible = rows
            .where(
              (row) =>
                  !archived &&
                  (provider == null ||
                      row.session.provider == provider &&
                          row.session.entry == entry) &&
                  row.title.toLowerCase().contains(filter),
            )
            .toList();
        final latest = rows.firstOrNull?.storedAt;
        Widget select<T>(
          T value,
          Map<T, String> options,
          ValueChanged<T> onChange,
        ) => Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 5),
          decoration: BoxDecoration(
            color: colors.surface,
            border: Border.all(color: colors.outlineVariant),
            borderRadius: BorderRadius.circular(6),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<T>(
              value: value,
              isDense: true,
              icon: const Icon(Icons.unfold_more, size: 15),
              style: TextStyle(
                fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
                fontSize: 12,
                color: colors.onSurface,
              ),
              items: [
                for (final item in options.entries)
                  DropdownMenuItem(value: item.key, child: Text(item.value)),
              ],
              onChanged: (value) {
                if (value != null) onChange(value);
              },
            ),
          ),
        );
        final filters = Wrap(
          spacing: 3,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            select(source, {
              'all': words(context, '全部会话', 'All'),
              'desktop': 'APP',
            }, (value) => setState(() => source = value)),
            select(byProject, {
              false: words(context, '最近交互', 'Recent'),
              true: words(context, '按项目', 'Project'),
            }, (value) => setState(() => byProject = value)),
            InkWell(
              onTap: () => setState(() => archived = !archived),
              child: SizedBox(
                height: 36,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      archived
                          ? Icons.check_box
                          : Icons.check_box_outline_blank,
                      size: 15,
                      color: colors.onSurfaceVariant,
                    ),
                    Text(
                      words(context, '已归档', 'Archived'),
                      style: TextStyle(
                        fontSize: 11,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
        final search = TextField(
          onChanged: (text) =>
              setState(() => filter = text.trim().toLowerCase()),
          style: const TextStyle(fontSize: 16),
          decoration: InputDecoration(
            hintText: words(context, '搜索', 'Search'),
            hintStyle: const TextStyle(fontSize: 12),
            isDense: true,
            fillColor: colors.surface,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 8,
              vertical: 7,
            ),
          ),
        );
        return Scaffold(
          backgroundColor: colors.surfaceContainerLow,
          body: !current
              ? const SizedBox.shrink()
              : SafeArea(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              height: 48,
                              child: Row(
                                children: [
                                  PopupMenuButton<ClientInfo>(
                                    tooltip: words(
                                      context,
                                      '切换客户端',
                                      'Switch client',
                                    ),
                                    enabled: clients.length > 1,
                                    onSelected: selectClient,
                                    itemBuilder: (_) => [
                                      for (final item in clients)
                                        CheckedPopupMenuItem(
                                          value: item,
                                          checked:
                                              item.provider == provider &&
                                              item.entry == entry,
                                          child: Text(clientName(item)),
                                        ),
                                    ],
                                    child: Padding(
                                      padding: const EdgeInsets.only(left: 8),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        spacing: 8,
                                        children: [
                                          if (provider != null)
                                            Image.asset(
                                              'assets/client-icons/${provider!.name}.png',
                                              width: 20,
                                              height: 20,
                                            ),
                                          Text(
                                            provider == null
                                                ? words(
                                                    context,
                                                    '离线聊天',
                                                    'Offline chats',
                                                  )
                                                : (activeClient == null
                                                      ? providerName(provider!)
                                                      : clientName(
                                                          activeClient,
                                                        )),
                                            style: const TextStyle(
                                              fontSize: 18,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          if (clients.length > 1)
                                            const Icon(
                                              Icons.expand_more,
                                              size: 14,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  const Spacer(),
                                  const Icon(
                                    Icons.desktop_windows_outlined,
                                    size: 12,
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: Text(
                                      widget.model.computerName(
                                        widget.computer,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                  PopupMenuButton<String>(
                                    tooltip: words(
                                      context,
                                      '手机菜单',
                                      'Phone menu',
                                    ),
                                    icon: const Icon(
                                      Icons.more_horiz,
                                      size: 20,
                                    ),
                                    onSelected: (value) {
                                      if (value == 'clear') {
                                        clear();
                                      } else {
                                        Navigator.pop(context);
                                      }
                                    },
                                    itemBuilder: (_) => [
                                      PopupMenuItem(
                                        value: 'clear',
                                        enabled: !clearing && rows.isNotEmpty,
                                        child: Text(
                                          words(
                                            context,
                                            '清理本地聊天记录',
                                            'Clear local chat history',
                                          ),
                                        ),
                                      ),
                                      PopupMenuItem(
                                        value: 'back',
                                        child: Text(
                                          words(
                                            context,
                                            '返回电脑列表',
                                            'Back to computers',
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 8),
                            LayoutBuilder(
                              builder: (context, bounds) =>
                                  bounds.maxWidth < 326 ||
                                      MediaQuery.textScalerOf(context)
                                              .scale(12) >
                                          15
                                  ? Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      spacing: 4,
                                      children: [search, filters],
                                    )
                                  : Row(
                                      spacing: 4,
                                      children: [
                                        Expanded(child: search),
                                        filters,
                                      ],
                                    ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(top: 8, bottom: 0),
                              child: Text(
                                offlineStatusText(
                                  context,
                                  editable: false,
                                  list: true,
                                  syncedAt: latest == null
                                      ? null
                                      : DateTime.fromMillisecondsSinceEpoch(
                                          latest,
                                        ),
                                ),
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.5,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (loading || clearing)
                        const LinearProgressIndicator(minHeight: 2),
                      if (error != null) Text(businessError(context, error)),
                      if (byProject && visible.isNotEmpty)
                        InkWell(
                          onTap: () => setState(
                            () => projectCollapsed = !projectCollapsed,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(29, 14, 29, 8),
                            child: Row(
                              children: [
                                Icon(
                                  projectCollapsed
                                      ? Icons.chevron_right
                                      : Icons.expand_more,
                                  size: 14,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  words(
                                    context,
                                    '未归类 · 此电脑',
                                    'Unassigned · This computer',
                                  ),
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ],
                            ),
                          ),
                        ),
                      Expanded(
                        child: ClientListSwipe(
                          model: widget.model,
                          local: LocalClientNavigation(
                            scope: (route, catalogRevision),
                            enabled: current && !clearing,
                            clients: clients,
                            provider: provider,
                            entry: entry,
                            select: selectClient,
                            titles: (client) => rows
                                .where(
                                  (row) =>
                                      row.session.provider == client.provider &&
                                      row.session.entry == client.entry,
                                )
                                .take(30)
                                .map((row) => row.title)
                                .toList(),
                          ),
                          child: ListView.builder(
                            itemCount: byProject && projectCollapsed
                                ? 0
                                : visible.isEmpty
                                ? 1
                                : visible.length,
                            itemBuilder: (context, index) {
                              if (visible.isEmpty) {
                                return Padding(
                                  padding: const EdgeInsets.all(20),
                                  child: Text(
                                    words(
                                      context,
                                      '暂无离线聊天',
                                      'No offline chats',
                                    ),
                                  ),
                                );
                              }
                              final row = visible[index];
                              return SessionListTile(
                                row: SessionSummary(
                                  session: row.session,
                                  title: row.title,
                                  cwd: '',
                                  updatedAt: '',
                                  status: 'idle',
                                  backend: 'desktop',
                                  metadata: jsonEncode({
                                    'access': {'source': 'desktop'},
                                  }),
                                ),
                                computerName: widget.model.computerName(
                                  widget.computer,
                                ),
                                selected: false,
                                onTap: clearing
                                    ? null
                                    : () async {
                                        if (!current) return;
                                        await Navigator.push<void>(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) => _OfflineReader(
                                              model: widget.model,
                                              computer: widget.computer,
                                              strings: widget.strings,
                                              chat: row,
                                              fromSettings: widget.fromSettings,
                                              route: route,
                                            ),
                                          ),
                                        );
                                        if (current) await load();
                                      },
                              );
                            },
                          ),
                        ),
                      ),
                      if (clients.length > 1 &&
                          widget.model.clientNavigationPreference('dock'))
                        Container(
                          margin: const EdgeInsets.symmetric(horizontal: 16),
                          decoration: BoxDecoration(
                            border: Border(
                              top: BorderSide(color: colors.outlineVariant),
                            ),
                          ),
                          child: Row(
                            children: [
                              for (final item in clients)
                                Expanded(
                                  child: TextButton(
                                    onPressed: () => selectClient(item),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      spacing: 4,
                                      children: [
                                        Image.asset(
                                          'assets/client-icons/${item.provider.name}.png',
                                          width: 20,
                                          height: 20,
                                        ),
                                        Text(
                                          clientName(item),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight:
                                                item.provider == provider &&
                                                    item.entry == entry
                                                ? FontWeight.w700
                                                : FontWeight.w400,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
        );
      },
    ),
  );
}

class _OfflineReader extends StatefulWidget {
  const _OfflineReader({
    required this.model,
    required this.computer,
    required this.strings,
    required this.chat,
    required this.fromSettings,
    required this.route,
  });
  final BridgeViewModel model;
  final Computer computer;
  final Strings strings;
  final ArchivedChat chat;
  final bool fromSettings;
  final _ArchiveRoute route;

  @override
  State<_OfflineReader> createState() => _OfflineReaderState();
}

class _OfflineReaderState extends State<_OfflineReader> {
  _ArchiveRoute get route => widget.route;
  final rows = <ChatMessage>[];
  final expanded = <(String, String?)>{};
  int? offset = 0;
  String? archiveScope;
  bool loading = false;
  bool composerCollapsed = false;
  late ComposerPreferences preferences;
  Object? error;
  bool get current => mounted && route.current;
  OfflineHistoryReader get archive => route.archive;
  SessionRef get session => widget.chat.session;

  @override
  void initState() {
    super.initState();
    final stored = widget.model.presentation['composerPreferences'];
    preferences = ComposerPreferences.fromJson(
      stored is Map ? stored[widget.computer.id] : null,
    );
    load();
  }

  Future<void> load() async {
    final before = offset;
    if (!current || loading || before == null) return;
    setState(() => loading = true);
    try {
      final history = await archive.offlineHistory(
        widget.computer,
        session,
        before,
      );
      if (!current) return;
      if (archiveScope != null && archiveScope != history.epoch) {
        rows.clear();
        offset = null;
        throw StateError('Archive account changed; reopen this chat');
      }
      setState(() {
        archiveScope = history.epoch;
        final known = rows.map((row) => row.id).toSet();
        rows.insertAll(
          0,
          history.messages.where((row) => !known.contains(row.id)),
        );
        offset = history.hasMore ? int.tryParse(history.before ?? '') : null;
        error = null;
      });
    } catch (failure) {
      if (current) setState(() => error = failure);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Widget attachment(ChatMessage message, Attachment file) =>
      ArchivedAttachmentTile(
        key: ValueKey((message.id, file.id, message.metadata)),
        file: file,
        message: message,
        isCurrent: () => current,
        read: (version, offset) => archive.offlineAttachment(
          widget.computer,
          session,
          version,
          offset,
        ),
      );

  Future<void> withLocalScope(
    Future<void> Function(SessionBusiness) show,
  ) async {
    if (!current) return;
    final local = SessionBusiness.local(
      widget.model,
      SessionSnapshot(
        session: session,
        title: widget.chat.title,
        cwd: '',
        connected: false,
        running: false,
        status: 'idle',
        model: '',
        effort: '',
        capabilities: const CapabilitySet(
          send: false,
          steer: false,
          stop: false,
          approve: false,
          resume: false,
          models: false,
          attachments: false,
          arbitraryFiles: false,
        ),
        approvals: const [],
        controlToken: '',
        accountIdentity: '',
        sequence: 0,
        notice: '',
        metadata: '{"readOnly":true,"access":{"source":"history"}}',
        history: HistoryPage(
          messages: rows,
          hasMore: offset != null,
          epoch: archiveScope ?? '',
          reset: false,
        ),
      ),
      () => current,
      changes: route.changes,
      inspections: () async {
        if (archive case final OfflineInspectionReader source) {
          return jsonObject(
            await source.offlineInspections(widget.computer, session),
          );
        }
        return {};
      },
    );
    try {
      await show(local);
    } finally {
      local.dispose();
    }
  }

  Widget readonlyComposer(BuildContext context) {
    final controls = <ComposerTool, ComposerControl>{};
    void control(
      ComposerTool tool,
      VoidCallback? action, {
      String? label,
      IconData? icon,
    }) {
      controls[tool] = ComposerControl(
        label: label ?? composerToolName(context, tool),
        icon: icon ?? composerToolIcon(tool),
        contextRing: tool == ComposerTool.context,
        disabledReason: tool == ComposerTool.skills
            ? 'Skill'
            : tool == ComposerTool.goal
            ? '当前客户端未提供原生目标模式'
            : null,
        action: action == null
            ? null
            : () {
                if (current) action();
              },
      );
    }

    control(
      ComposerTool.panel,
      () => showComposerTools(
        context,
        read: () => preferences,
        update: (value) {
          if (current) setState(() => preferences = value);
        },
        controls: controls,
        placeholder: words(
          context,
          '继续这条聊天 · 输入 / 查看指令',
          'Continue chat · / commands',
        ),
      ),
    );
    control(ComposerTool.permissions, null);
    control(
      ComposerTool.context,
      () => withLocalScope((scope) => contextUsageDialog(context, scope)),
      label: words(context, '上下文 · 暂未提供', 'Context · Not available'),
    );
    control(
      ComposerTool.collapse,
      () => setState(() => composerCollapsed = !composerCollapsed),
      icon: composerCollapsed
          ? Icons.keyboard_arrow_up
          : Icons.keyboard_arrow_down,
    );
    control(ComposerTool.attachments, null);
    control(
      ComposerTool.model,
      () => withLocalScope((scope) => scopedModelDialog(context, scope)),
      label: words(context, '模型', 'Model'),
    );
    control(
      ComposerTool.quota,
      () => withLocalScope((scope) => openChatQuota(context, scope)),
    );
    for (final tool in [
      ComposerTool.skills,
      ComposerTool.sendMode,
      ComposerTool.plan,
      ComposerTool.goal,
    ]) {
      control(tool, null);
    }
    final colors = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Container(
        key: const Key('offline-composer-controls'),
        margin: EdgeInsets.fromLTRB(
          MediaQuery.sizeOf(context).width <= 720
              ? 14
              : ((MediaQuery.sizeOf(context).width - 760) / 2).clamp(
                  24,
                  double.infinity,
                ),
          8,
          MediaQuery.sizeOf(context).width <= 720
              ? 14
              : ((MediaQuery.sizeOf(context).width - 760) / 2).clamp(
                  24,
                  double.infinity,
                ),
          12,
        ),
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border.all(color: colors.outlineVariant),
          borderRadius: BorderRadius.circular(22),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ComposerToolbar(
              preferences: preferences,
              controls: controls,
              collapsed: composerCollapsed,
            ),
            if (!composerCollapsed)
              ComposerToolbar(
                preferences: preferences,
                controls: controls,
                bottom: true,
              ),
          ],
        ),
      ),
    );
  }

  Future<void> reconnect() async {
    if (!current || widget.model.busy) return;
    final model = widget.model, computer = widget.computer, target = session;
    final connection = model.connectionGeneration + 1;
    final selection = model.selectionGeneration + 1;
    final retainedScope = route.lease?.account.scope;
    final expectedAccount = route.account?.$1 == target
        ? route.account?.$2
        : null;
    bool eligible() =>
        model.foreground &&
        model.authenticated &&
        !model.busy &&
        model.computer == computer &&
        model.selected == null &&
        model.connectionGeneration == connection &&
        model.selectionGeneration == selection;
    Navigator.of(context).popUntil((route) => route.isFirst);
    await model.selectComputer(computer);
    if (!eligible()) return;
    try {
      if (retainedScope != null &&
          model.repository is RetainedHistoryRepository) {
        final accounts = await (model.repository as RetainedHistoryRepository)
            .retainedHistory();
        if (!eligible() ||
            !accounts.any(
              (account) =>
                  account.scope == retainedScope && account.status == 'valid',
            )) {
          return;
        }
      }
      if (expectedAccount != null) {
        final verified = await model.repository.snapshot(target);
        if (!eligible() ||
            verified.session != target ||
            verified.accountIdentity != expectedAccount) {
          return;
        }
      }
      if (eligible()) await model.openSession(target);
    } catch (failure) {
      if (eligible()) model.reportError(failure);
    }
  }

  @override
  Widget build(BuildContext context) => BridgeSharedTypography(
    child: ListenableBuilder(
      listenable: route.changes,
      builder: (context, _) {
        final turns = TurnCompletion.project(rows);
        final hidden = {
          for (final turn in turns)
            if (turn.foldable && !expanded.contains(turn.identity))
              ...turn.process,
        };
        final entries = <({ChatMessage? row, TurnCompletion? turn, Key key})>[
          for (final row in rows) ...[
            for (final turn in turns.where(
              (turn) => turn.insertBefore && turn.process.firstOrNull == row.id,
            ))
              (
                row: null,
                turn: turn,
                key: ValueKey(('offline-turn', turn.identity)),
              ),
            if (!hidden.contains(row.id))
              (row: row, turn: null, key: ValueKey(row.id)),
            for (final turn in turns.where(
              (turn) => !turn.insertBefore && turn.anchor == row.id,
            ))
              (
                row: null,
                turn: turn,
                key: ValueKey(('offline-turn', turn.identity)),
              ),
          ],
        ];
        return Scaffold(
          appBar: AppBar(
            toolbarHeight: 52,
            leadingWidth: 48,
            leading: IconButton(
              tooltip: words(context, '返回聊天列表', 'Back to chats'),
              onPressed: () => Navigator.pop(context),
              icon: const Icon(CupertinoIcons.chevron_back, size: 20),
            ),
            titleSpacing: 6,
            title: Row(
              spacing: 6,
              children: [
                Image.asset(
                  'assets/client-icons/${session.provider.name}.png',
                  width: 16,
                  height: 16,
                ),
                Expanded(
                  child: Text(
                    current
                        ? widget.chat.title
                        : words(context, '离线聊天', 'Offline chats'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      height: 1.6,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xff332c20)
                      : const Color(0xfffff7e6),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  words(context, '离线', 'Offline'),
                  style: TextStyle(
                    fontSize: 10,
                    height: 1.4,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xffe0be79)
                        : const Color(0xff856329),
                  ),
                ),
              ),
              IconButton(
                tooltip: words(context, '设置', 'Settings'),
                icon: const Icon(Icons.more_horiz, size: 20),
                onPressed: () => openAppearanceSettings(context, widget.model),
              ),
            ],
          ),
          body: !current
              ? const SizedBox.shrink()
              : Column(
                  children: [
                    Container(
                      height: 51,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: Theme.of(context).colorScheme.outlineVariant,
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerLow,
                              border: Border.all(
                                color: Theme.of(context)
                                    .colorScheme
                                    .outlineVariant,
                              ),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              words(context, '聊天', 'Chat'),
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            tooltip: words(context, '新标签页', 'New tab'),
                            onPressed: null,
                            icon: const Icon(Icons.add, size: 22),
                          ),
                        ],
                      ),
                    ),
                    OfflineStatusNotice(
                      editable: false,
                      gaps: !widget.chat.complete,
                      syncedAt: widget.chat.storedAt > 0
                          ? DateTime.fromMillisecondsSinceEpoch(
                              widget.chat.storedAt,
                            )
                          : null,
                      reconnect:
                          widget.model.busy ||
                              !widget.model.computers.contains(widget.computer)
                          ? null
                          : reconnect,
                    ),
                    if (loading) const LinearProgressIndicator(minHeight: 2),
                    if (error != null) Text(businessError(context, error)),
                    if (rows.isEmpty && !loading && error == null)
                      Text(words(context, '没有已保存的消息', 'No saved messages')),
                    Expanded(
                      child: ChatTranscript(
                        rowKeys: entries.map((entry) => entry.key).toList(),
                        oldest: offset == null
                            ? const SizedBox(height: 8)
                            : TextButton(
                                onPressed: loading ? null : load,
                                child: Text(
                                  words(
                                    context,
                                    '加载更早的消息',
                                    'Load older messages',
                                  ),
                                ),
                              ),
                        onOlderEdge: offset == null ? null : load,
                        rowBuilder: (context, index) {
                          final entry = entries[index];
                          final turn = entry.turn;
                          if (turn != null) {
                            return TurnCompletionRow(
                              key: entry.key,
                              turn: turn,
                              expanded: expanded.contains(turn.identity),
                              toggle: () => setState(() {
                                if (!expanded.remove(turn.identity)) {
                                  expanded.add(turn.identity);
                                }
                              }),
                            );
                          }
                          final row = entry.row!;
                          return MessageCard(
                            key: entry.key,
                            message: row,
                            session: session,
                            strings: widget.strings,
                            repository: widget.model.repository,
                            compactActivity: true,
                            localAccess: () => current,
                            archivedAttachment: (file) => attachment(row, file),
                          );
                        },
                      ),
                    ),
                    readonlyComposer(context),
                  ],
                ),
        );
      },
    ),
  );
}
