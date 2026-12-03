import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../../l10n/strings.dart';
import '../../viewmodels/cloud_view_model.dart';
import '../../notifications/notification_controller.dart';
import '../cloud_home.dart';
import '../business/common.dart';
import '../business/history_transfer.dart';
import '../design/bridge_theme.dart';
import '../design/shared_typography.dart';
import '../design/viewport_panel_anchor.dart';
import '../pages/chat_page.dart';
import '../pages/connection_page.dart';
import '../pages/session_list_page.dart';
import 'app_navigation.dart';

class BridgeShell extends StatefulWidget {
  const BridgeShell({
    super.key,
    required this.model,
    required this.strings,
    required this.navigation,
    required this.cloud,
    this.notifications,
    required this.onCloud,
    required this.onComputer,
    required this.settings,
  });
  final BridgeViewModel model;
  final Strings strings;
  final AppNavigationController navigation;
  final CloudViewModel? cloud;
  final NotificationController? notifications;
  final VoidCallback onCloud;
  final ValueChanged<Computer> onComputer;
  final Widget settings;
  @override
  State<BridgeShell> createState() => _BridgeShellState();
}

class _BridgeShellState extends State<BridgeShell> {
  final _chatPage = GlobalKey<ChatPageState>();
  final _storage = PageStorageBucket();
  final _panelGeometry = ViewportPanelGeometry();

  @override
  void dispose() {
    _panelGeometry.dispose();
    super.dispose();
  }

  double _backDrag = 0;

  void _back() {
    final route = ModalRoute.of(context);
    if (route?.willHandlePopInternally == true) {
      route!.didPop(null);
      return;
    }
    final model = widget.model;
    if (widget.navigation.tab == AppTab.chats && model.selected != null) {
      if (_chatPage.currentState?.backFromWorkspace() == true) return;
      model.backToSessions();
    } else {
      widget.navigation.select(AppTab.computers);
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model, s = widget.strings;
    final tab = widget.navigation.tab;
    final connected = tab == AppTab.chats && model.authenticated;
    final listVisible =
        connected &&
        (model.selected == null || MediaQuery.sizeOf(context).width >= 1101);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        model.setPageVisibility(
          list: listVisible,
          chat: connected && model.selected != null,
        );
      }
    });
    return PopScope<Object?>(
      canPop: tab == AppTab.computers,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _back();
      },
      child: Scaffold(
        extendBody: !connected,
        bottomNavigationBar: Offstage(
          offstage:
              MediaQuery.viewInsetsOf(context).bottom > 0 ||
              tab == AppTab.chats && model.selected != null,
          child: BridgeSharedTypography.native(
            context,
            child: BridgeVisualEnvironment(
              reduceTransparency: BridgeVisualEnvironment.opaque(context),
              nativeGlass: BridgeVisualEnvironment.usesNativeGlass(context),
              child: BridgeTabBar(navigation: widget.navigation, strings: s),
            ),
          ),
        ),
        body: SafeArea(
          bottom: connected,
          child: ViewportPanelScope(
            geometry: _panelGeometry,
            child: PageStorage(
              bucket: _storage,
              child: Stack(
                key: _panelGeometry.viewportKey,
                fit: StackFit.expand,
                children: [
                  IndexedStack(
                    index: tab.index,
                    children: [
                      TickerMode(
                        enabled: tab == AppTab.computers,
                        child: CloudHome(
                          model: model,
                          cloud: widget.cloud,
                          strings: s,
                          onCloud: widget.onCloud,
                          onComputer: widget.onComputer,
                          onInbox: () => _inbox(context),
                          unreadCount:
                              widget.notifications?.inbox
                                  .where(
                                    (entry) =>
                                        !model.readInbox.contains(entry.id),
                                  )
                                  .length ??
                              0,
                        ),
                      ),
                      TickerMode(
                        enabled: tab == AppTab.chats,
                        child: BridgeVisualEnvironment(
                          reduceTransparency: BridgeVisualEnvironment.opaque(
                            context,
                          ),
                          nativeGlass: BridgeVisualEnvironment.usesNativeGlass(
                            context,
                          ),
                          flatSharedPages: model.authenticated,
                          child: BridgeSharedTypography(
                            enabled: model.authenticated,
                            child: Column(
                              children: [
                                if (model.loading)
                                  const LinearProgressIndicator(minHeight: 2),
                                if (model.relayRecovering && !model.loading)
                                  Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Row(
                                      children: [
                                        const CupertinoActivityIndicator(
                                          radius: 8,
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            s.notice(
                                              'Reconnecting to the desktop…',
                                            ),
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                Expanded(child: _chatArea(context)),
                              ],
                            ),
                          ),
                        ),
                      ),
                      TickerMode(
                        enabled: tab == AppTab.settings,
                        child: widget.settings,
                      ),
                    ],
                  ),
                  if (model.archiveProgress case final progress? when connected)
                    Positioned.fill(
                      child: ListenableBuilder(
                        listenable: _panelGeometry,
                        builder: (context, _) => HistoryTransferPanel(
                          key: ValueKey(model.computer!.id),
                          model: model,
                          computer: model.computer!,
                          progress: progress,
                          obstacles: model.selected != null
                              ? _panelGeometry.obstacles.toList()
                              : const [],
                        ),
                      ),
                    ),
                  if (model.showError)
                    Positioned(
                      left: connected && model.selected != null ? 56 : 0,
                      right: 0,
                      top: 4,
                      child: _error(context),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _error(BuildContext context) => Semantics(
    liveRegion: true,
    child: Container(
      key: const Key('connection-error'),
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.only(left: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: .18),
            blurRadius: 16,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Row(
        children: [
          const Icon(CupertinoIcons.exclamationmark_circle, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.strings.error(widget.model.error!),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
          IconButton(
            tooltip: widget.strings.t('Dismiss'),
            onPressed: widget.model.dismissError,
            icon: const Icon(CupertinoIcons.xmark, size: 18),
          ),
        ],
      ),
    ),
  );

  Widget _list(BuildContext context) {
    final model = widget.model, s = widget.strings;
    if (model.computer == null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(32, 24, 32, 120),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                CupertinoIcons.chat_bubble_2,
                size: 48,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 20),
              Text(
                s.t('Your conversations, here.'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 10),
              Text(
                s.t('Choose a computer to continue your work.'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: () => widget.navigation.select(AppTab.computers),
                child: Text(s.t('Choose computer')),
              ),
            ],
          ),
        ),
      );
    }
    if (!model.authenticated && !model.loading) {
      return ConnectionPage(
        model: model,
        cloud: widget.cloud,
        strings: s,
        onCloud: widget.onCloud,
        onComputer: widget.onComputer,
      );
    }
    return SessionListPage(
      model: model,
      strings: s,
      onInbox: () => _inbox(context),
      inboxUnreadCount:
          widget.notifications?.inbox
              .where((entry) => !model.readInbox.contains(entry.id))
              .length ??
          0,
      onCancelConnection: () async {
        await model.backToComputers();
        if (mounted && model.computer == null) {
          widget.navigation.select(AppTab.computers);
        }
      },
    );
  }

  Widget _listViewport(BuildContext context) => Scaffold(
    primary: false,
    resizeToAvoidBottomInset: false,
    body: Builder(builder: _list),
  );

  Widget _chatArea(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final model = widget.model;
      final wide = model.authenticated && bounds.maxWidth >= 1101;
      final hasChat = model.authenticated && model.selected != null;
      final showChat = wide || hasChat;
      final listVisible = wide || !showChat;
      return Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            right: wide ? bounds.maxWidth - 310 : 0,
            child: Offstage(
              offstage: !listVisible,
              child: TickerMode(
                enabled: listVisible,
                child: ExcludeFocus(
                  excluding: !listVisible,
                  child: _listViewport(context),
                ),
              ),
            ),
          ),
          if (wide)
            const Positioned(
              left: 310,
              top: 0,
              bottom: 0,
              child: VerticalDivider(width: 1),
            ),
          Positioned.fill(
            left: wide ? 311 : 0,
            child: Offstage(
              offstage: !showChat,
              child: TickerMode(
                enabled: showChat,
                child: ExcludeFocus(
                  excluding: !showChat,
                  child: ChatPage(
                    key: _chatPage,
                    model: model,
                    strings: widget.strings,
                    showBack: !wide,
                  ),
                ),
              ),
            ),
          ),
          if (!wide && hasChat)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 18,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragStart: (_) => _backDrag = 0,
                onHorizontalDragUpdate: (event) => _backDrag += event.delta.dx,
                onHorizontalDragEnd: (event) {
                  if (_backDrag > 80 ||
                      _backDrag > 24 && event.primaryVelocity! > 400) {
                    _back();
                  }
                  _backDrag = 0;
                },
              ),
            ),
        ],
      );
    },
  );

  void _inbox(BuildContext context) {
    final model = widget.model, s = widget.strings;
    final controller = widget.notifications;
    if (controller == null) return;
    unawaited(controller.pollNow());
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => ListenableBuilder(
        listenable: Listenable.merge([controller, model]),
        builder: (context, _) {
          final entries = controller.inbox;
          final dates = MaterialLocalizations.of(context);
          return SafeArea(
            top: false,
            child: SizedBox(
              height: MediaQuery.sizeOf(context).height * .65,
              child: Column(
                children: [
                  BridgePageTitle(s.t('Inbox')),
                  Expanded(
                    child: entries.isEmpty
                        ? Center(child: Text(s.t('No activity yet')))
                        : ListView.builder(
                            itemCount: entries.length,
                            itemBuilder: (context, index) {
                              final entry = entries[index];
                              final read = model.readInbox.contains(entry.id);
                              final local = entry.createdAt.toLocal();
                              return ListTile(
                                key: ValueKey(entry.id),
                                leading: Icon(
                                  read
                                      ? Icons.notifications_none
                                      : Icons.notifications_active_outlined,
                                  semanticLabel: s.t(read ? 'Read' : 'Unread'),
                                ),
                                title: Text(
                                  entry.title,
                                  style: TextStyle(
                                    fontWeight: read
                                        ? FontWeight.w400
                                        : FontWeight.w700,
                                  ),
                                ),
                                subtitle: Text(
                                  [
                                    '${entry.computerName} · ${dates.formatShortDate(local)} ${TimeOfDay.fromDateTime(local).format(context)}',
                                    entry.body,
                                  ].join('\n'),
                                ),
                                onTap: model.busy
                                    ? null
                                    : () {
                                        if (entry.session == null) {
                                          model.markInboxRead([entry.id]);
                                          return;
                                        }
                                        final target = model.computers
                                            .where(
                                              (pc) => pc.id == entry.computerId,
                                            )
                                            .firstOrNull;
                                        if (target == null ||
                                            target.relay != null &&
                                                widget.cloud?.authorized(
                                                      target,
                                                    ) !=
                                                    true) {
                                          Navigator.pop(sheetContext);
                                          model.reportError(
                                            StateError(
                                              'Access to this computer is no longer available.',
                                            ),
                                          );
                                          return;
                                        }
                                        Navigator.pop(sheetContext);
                                        widget.navigation.select(AppTab.chats);
                                        unawaited(
                                          model.openNotification(
                                            computerId: entry.computerId,
                                            scope: entry.scope,
                                            eventId: entry.eventId,
                                          ),
                                        );
                                      },
                              );
                            },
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
}
