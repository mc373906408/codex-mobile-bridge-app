import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../../l10n/strings.dart';
import '../design/bridge_theme.dart';
import '../dialogs.dart';
import '../provider_name.dart';
import '../business/common.dart';

class SessionListHeader extends StatelessWidget {
  const SessionListHeader({
    super.key,
    required this.model,
    required this.strings,
    required this.onInbox,
    required this.onCancelConnection,
    this.inboxUnreadCount,
    this.menu,
  });

  final BridgeViewModel model;
  final Strings strings;
  final VoidCallback onInbox;
  final VoidCallback onCancelConnection;
  final int? inboxUnreadCount;
  final Widget? menu;
  static const _referenceTextSize = 16.0;
  static const _inlineTextLimit = 20.0;

  bool get _canInteract =>
      model.authenticated && !model.busy && model.foreground;

  @override
  Widget build(BuildContext context) => Padding(
    key: const Key('session-list-header'),
    padding: EdgeInsets.fromLTRB(16, menu == null ? 12 : 4, 16, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _topBar(context),
        SizedBox(height: menu == null ? 12 : 8),
        if (menu == null) _search(context) else _inlineFilters(context),
      ],
    ),
  );

  Widget _topBar(BuildContext context) {
    final picker = _providerPicker(context, _canInteract);
    if (menu case final mobileMenu?) {
      return SizedBox(
        height: 48,
        child: Row(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth:
                    MediaQuery.sizeOf(context).width *
                    (MediaQuery.textScalerOf(context).scale(14) > 20
                        ? .30
                        : .38),
              ),
              child: picker,
            ),
            const SizedBox(width: 6),
            if (model.presentation['showComputer'] != false)
              Expanded(
                child: LayoutBuilder(
                  builder: (context, bounds) => Row(
                    spacing: 4,
                    children: [
                      if (bounds.maxWidth >= 24)
                        const Icon(Icons.desktop_windows_outlined, size: 12),
                      Flexible(
                        child: Text(
                          model.computer == null
                              ? ''
                              : model.computerName(model.computer!),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 10),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              const Spacer(),
            TextButton.icon(
              key: const Key('new-chat'),
              onPressed: !_canInteract
                  ? null
                  : () => newChatDialog(context, model, strings),
              icon: const Icon(Icons.add, size: 20),
              label: Text(words(context, '新建', 'New'), maxLines: 1),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.primary,
                padding: const EdgeInsets.symmetric(horizontal: 5),
                textStyle: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(fontSize: 14),
              ),
            ),
            mobileMenu,
          ],
        ),
      );
    }
    final actions = _actions(context);
    final largeText =
        MediaQuery.textScalerOf(context).scale(_referenceTextSize) >
        _inlineTextLimit;
    if (largeText) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(alignment: Alignment.centerLeft, child: picker),
          const SizedBox(height: 8),
          Align(alignment: Alignment.centerRight, child: actions),
        ],
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [picker, const SizedBox(width: 12), actions],
    );
  }

  Widget _inlineFilters(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget picker(
      String label,
      String value,
      Map<String, String> options,
      ValueChanged<String> onChange,
    ) => PopupMenuButton<String>(
      tooltip: label,
      enabled: _canInteract,
      onSelected: onChange,
      itemBuilder: (_) => [
        for (final option in options.entries)
          CheckedPopupMenuItem(
            value: option.key,
            checked: option.key == value,
            child: Text(option.value),
          ),
      ],
      child: Container(
        height: 36,
        constraints: const BoxConstraints(maxWidth: 105),
        padding: const EdgeInsets.symmetric(horizontal: 5),
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border.all(color: colors.outlineVariant),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                options[value] ?? options.values.first,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ),
            const Icon(Icons.unfold_more, size: 15),
          ],
        ),
      ),
    );
    final search = TextFormField(
      key: ValueKey((
        'session-search',
        model.computer?.id,
        model.provider,
        model.entry,
      )),
      initialValue: model.query,
      enabled: model.authenticated,
      onChanged: model.search,
      style: const TextStyle(fontSize: 16),
      decoration: InputDecoration(
        hintText: words(context, '搜索', 'Search'),
        hintStyle: const TextStyle(fontSize: 12),
        isDense: true,
        fillColor: colors.surface,
        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      ),
    );
    final filters = Wrap(
      spacing: 3,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (model.availableSources.isNotEmpty)
          picker(words(context, '会话类型', 'Conversation type'), model.source, {
            'all': words(context, '全部会话', 'All'),
            for (final source in model.availableSources.where(
              (source) => source != 'all',
            ))
              source: source,
          }, (source) => model.filterSessions(source: source)),
        picker(
          words(context, '显示方式', 'Display'),
          model.groupByProject ? 'project' : 'recent',
          {
            'recent': words(context, '最近交互', 'Recent'),
            'project': words(context, '按项目', 'Project'),
          },
          (value) => model.filterSessions(groupByProject: value == 'project'),
        ),
        Semantics(
          checked: model.archived,
          child: InkWell(
            onTap: _canInteract
                ? () => model.filterSessions(archived: !model.archived)
                : null,
            child: SizedBox(
              height: 36,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    model.archived
                        ? Icons.check_box
                        : Icons.check_box_outline_blank,
                    size: 15,
                    color: colors.onSurfaceVariant,
                  ),
                  Text(
                    words(context, '已归档', 'Archived'),
                    style: const TextStyle(fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, bounds) =>
          bounds.maxWidth < 326 ||
              MediaQuery.textScalerOf(context).scale(12) > 15
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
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
    );
  }

  Widget _actions(BuildContext context) {
    final s = strings;
    final unreadCount = inboxUnreadCount ?? 0;
    return BridgeGlass(
      style: BridgeGlassStyle.regular,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (model.authenticated)
            IconButton(
              tooltip: s.t('Inbox'),
              onPressed: onInbox,
              icon: Badge(
                isLabelVisible: unreadCount > 0,
                label: Text('$unreadCount'),
                child: const Icon(CupertinoIcons.tray),
              ),
            ),
          IconButton(
            onPressed: _canInteract
                ? () => newChatDialog(context, model, s)
                : null,
            tooltip: s.t('New chat'),
            icon: const Icon(CupertinoIcons.square_pencil),
          ),
          IconButton(
            onPressed: model.loading || !_canInteract
                ? null
                : model.refreshSessions,
            tooltip: s.t('Refresh'),
            icon: const Icon(CupertinoIcons.arrow_clockwise),
          ),
          if (model.loading && !model.authenticated)
            IconButton(
              key: const Key('cancel-connection'),
              tooltip: s.t('Cancel connection'),
              onPressed: model.busy ? null : onCancelConnection,
              icon: const Icon(CupertinoIcons.xmark, size: 18),
            ),
        ],
      ),
    );
  }

  Widget _search(BuildContext context) => TextFormField(
    key: ValueKey((
      'session-search',
      model.computer?.id,
      model.provider,
      model.entry,
    )),
    initialValue: model.query,
    enabled: model.authenticated,
    onChanged: model.search,
    style: Theme.of(context).textTheme.bodyMedium,
    decoration: InputDecoration(
      hintText: strings.t('Search chats'),
      prefixIcon: const Icon(CupertinoIcons.search, size: 18),
      prefixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 48),
      suffixIcon: PopupMenuButton<String>(
        key: const Key('session-filters'),
        enabled: _canInteract,
        tooltip: words(context, '筛选与分组', 'Filter & group'),
        icon: Badge(
          isLabelVisible:
              model.archived || model.source != 'all' || model.groupByProject,
          child: const Icon(Icons.filter_list),
        ),
        onSelected: (value) {
          if (!_canInteract) return;
          if (value == 'archived') {
            model.filterSessions(archived: !model.archived);
          } else if (value == 'list:recent') {
            model.filterSessions(groupByProject: false);
          } else if (value == 'list:project') {
            model.filterSessions(groupByProject: true);
          } else {
            model.filterSessions(source: value.substring(7));
          }
        },
        itemBuilder: (_) => [
          CheckedPopupMenuItem(
            value: 'list:recent',
            checked: !model.groupByProject,
            child: Text(words(context, '最近聊天', 'Recent chats')),
          ),
          CheckedPopupMenuItem(
            value: 'list:project',
            checked: model.groupByProject,
            child: Text(words(context, '按项目分组', 'Group by project')),
          ),
          const PopupMenuDivider(),
          CheckedPopupMenuItem(
            value: 'archived',
            checked: model.archived,
            child: Text(words(context, '已归档', 'Archived')),
          ),
          const PopupMenuDivider(),
          for (final source in {'all', ...model.availableSources})
            CheckedPopupMenuItem(
              value: 'source:$source',
              checked: model.source == source,
              child: Text(
                source == 'all'
                    ? words(context, '全部来源', 'All sources')
                    : source,
              ),
            ),
        ],
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      isDense: true,
    ),
  );

  Widget _providerPicker(BuildContext context, bool enabled) {
    final clients = model.clients.isNotEmpty
        ? model.clients
        : Provider.values
              .map(
                (p) => ClientInfo(
                  provider: p,
                  enabled: true,
                  connected: false,
                  readable: true,
                  reason: '',
                ),
              )
              .toList();
    return PopupMenuButton<ClientInfo>(
      key: const Key('provider-picker'),
      tooltip: strings.t('Switch agent'),
      enabled: enabled,
      useRootNavigator: true,
      requestFocus: true,
      position: PopupMenuPosition.under,
      offset: const Offset(0, 8),
      popUpAnimationStyle: AnimationStyle(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        reverseDuration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 120),
      ),
      itemBuilder: (context) => [
        for (final client in clients)
          CheckedPopupMenuItem<ClientInfo>(
            key: ValueKey(
              'provider-option-${client.provider.name}${client.entry.isEmpty ? '' : '-${client.entry}'}',
            ),
            value: client,
            checked:
                model.provider == client.provider &&
                model.entry == client.entry,
            height: bridgeChoiceMenuItemHeight,
            child: Text(
              client.name.isEmpty ? providerName(client.provider) : client.name,
            ),
          ),
      ],
      onSelected: (client) {
        if (model.authenticated && !model.busy && model.foreground) {
          model.selectClient(client);
        }
      },
      child: _providerLabel(context, enabled),
    );
  }

  Widget _providerLabel(BuildContext context, bool enabled) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 24),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset(
              'assets/client-icons/${model.provider.name}.png',
              width: 18,
              height: 18,
              errorBuilder: (_, _, _) => const Icon(Icons.apps, size: 18),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                model.clients
                            .where(
                              (c) =>
                                  c.provider == model.provider &&
                                  c.entry == model.entry,
                            )
                            .firstOrNull
                            ?.name
                            .isNotEmpty ==
                        true
                    ? model.clients
                          .firstWhere(
                            (c) =>
                                c.provider == model.provider &&
                                c.entry == model.entry,
                          )
                          .name
                    : providerName(model.provider),
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: enabled
                      ? theme.colorScheme.onSurface
                      : theme.colorScheme.onSurfaceVariant,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              CupertinoIcons.chevron_down,
              size: 12,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}
