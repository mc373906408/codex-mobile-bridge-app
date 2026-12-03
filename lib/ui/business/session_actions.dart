import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/services.dart';

import '../../data/bridge_repository.dart';
import '../provider_name.dart';
import 'common.dart';
import 'appearance_settings.dart';
import '../design/composer_icon.dart';
import '../design/selection_controls.dart';
import 'session_controls.dart';
import 'message_content.dart';
import 'cli_network.dart';

// Native Codex list metadata may retain SQLite's numeric flags.
bool? _sessionFlag(Object? value) => switch (value) {
  bool flag => flag,
  int flag when flag == 0 || flag == 1 => flag == 1,
  _ => null,
};

Future<void> sessionActions(
  BuildContext context,
  BridgeViewModel model,
  SessionRef session, {
  SessionSummary? row,
  BuildContext? anchorContext,
}) async {
  SessionBusiness? scope;
  try {
    final navigationContext = Navigator.of(context).context;
    final generation = model.connectionGeneration;
    final inView = model.snapshot;
    final displayed = model.selected == session && inView?.session == session
        ? inView
        : null;
    final snapshot = displayed ?? await model.repository.snapshot(session);
    if (!context.mounted ||
        generation != model.connectionGeneration ||
        !model.foreground ||
        !model.authenticated ||
        model.computer?.id != session.computerId ||
        snapshot.session != session) {
      return;
    }
    scope = SessionBusiness(model, snapshot);
    final summary =
        row ??
        model.sessions.where((item) => item.session == session).firstOrNull;
    final body = _SessionMenu(
      scope: scope,
      row: summary,
      selected: displayed != null,
    );
    final mobile = MediaQuery.sizeOf(context).width <= 640;
    final action = mobile
        ? await showModalBottomSheet<String>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            showDragHandle: false,
            barrierColor: const Color(0x55000000),
            backgroundColor: Theme.of(context).colorScheme.surface,
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(23)),
            ),
            builder: (_) => body,
          )
        : await showDialog<String>(
            context: context,
            barrierColor: Colors.transparent,
            builder: (dialogContext) {
              Rect? anchor;
              final source = anchorContext ?? context;
              final target = source.mounted ? source.findRenderObject() : null;
              final overlay = Navigator.of(dialogContext).overlay?.context
                  .findRenderObject();
              if (target is RenderBox &&
                  target.hasSize &&
                  overlay is RenderBox) {
                anchor =
                    target.localToGlobal(Offset.zero, ancestor: overlay) &
                    target.size;
              }
              return CustomSingleChildLayout(
                delegate: _SessionMenuPosition(anchor),
                child: Material(
                  key: const Key('session-menu-popover'),
                  color: Theme.of(context).colorScheme.surface,
                  elevation: 12,
                  shadowColor: const Color(0x22000000),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: body,
                ),
              );
            },
          );
    if (action == null || !context.mounted) return;
    scope.check();
    if (displayed != null && model.selected != session) return;
    if (model.selected != session) await model.openSession(session);
    if (!navigationContext.mounted ||
        model.selected != session ||
        model.snapshot?.accountIdentity != snapshot.accountIdentity) {
      return;
    }
    await scope.refresh();
    if (!navigationContext.mounted || model.selected != session) return;
    switch (action) {
      case 'messages':
        await openMessageManagement(navigationContext, scope);
      case 'notifications':
        await openSessionNotifications(navigationContext, scope);
      case 'fork':
        final messages = model.messages.where((row) {
          final raw = jsonObject(row.metadata);
          return raw['forkable'] == true || raw['forkMessageId'] != null;
        }).toList();
        if (messages.isEmpty) {
          throw StateError(
            words(
              navigationContext,
              '当前聊天暂无可创建分支的消息',
              'No forkable message is available',
            ),
          );
        }
        await messageAction(navigationContext, model, messages.last, 'fork');
    }
  } catch (error) {
    if (context.mounted) showFailure(context, error);
  } finally {
    scope?.dispose();
  }
}

class _SessionMenu extends StatefulWidget {
  const _SessionMenu({
    required this.scope,
    required this.row,
    required this.selected,
  });
  final SessionBusiness scope;
  final SessionSummary? row;
  final bool selected;
  @override
  State<_SessionMenu> createState() => _SessionMenuState();
}

class _SessionMenuState extends State<_SessionMenu> {
  SessionBusiness get scope => widget.scope;
  final title = TextEditingController();
  late String savedTitle;
  final categoryTitle = TextEditingController();
  final scroll = ScrollController();
  String view = 'main';
  int viewRevision = 0;
  bool busy = false, retryVerified = false, closing = false;
  Object? error;
  Json? data;
  late bool pinned, archived;
  Json get caps => scope.capabilities;
  Json get state => scope.state;
  Json get access => jsonObject(state['access']);
  bool get codex => scope.session.provider == Provider.codex;
  bool get canRename => !codex || access['canConfigure'] == true;
  bool get canFork =>
      codex ? access['canEditMessages'] == true : caps['fork'] == true;
  bool get canArchive =>
      codex || caps[archived ? 'unarchive' : 'archive'] == true;
  String get subtitle =>
      '${providerName(scope.session.provider)} · ${textValue(state['hostLabel']).isNotEmpty ? state['hostLabel'] : words(context, '此电脑', 'This computer')}';
  String? get link {
    final session = scope.session;
    if (!codex ||
        session.environment.startsWith('wsl:') ||
        access['runtime'] == 'wsl' ||
        !RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
          caseSensitive: false,
        ).hasMatch(session.id)) {
      return null;
    }
    return 'codex://threads/${session.id}${session.environment == 'local' ? '' : '?hostId=${Uri.encodeComponent(session.environment)}'}';
  }

  @override
  void initState() {
    super.initState();
    savedTitle = title.text = scope.snapshot.title;
    final row = jsonObject(widget.row?.metadata);
    pinned =
        _sessionFlag(state['bridgePinned']) ??
        _sessionFlag(state['pinned']) ??
        _sessionFlag(row['bridgePinned']) ??
        _sessionFlag(row['pinned']) ??
        widget.row?.pinned ??
        false;
    archived =
        _sessionFlag(state['archived']) ??
        _sessionFlag(row['archived']) ??
        scope.model.archived;
    pinned = scope.model.pinnedValue(
      scope.session,
      scope.snapshot.accountIdentity,
      pinned,
    );
  }

  @override
  void dispose() {
    title.dispose();
    categoryTitle.dispose();
    scroll.dispose();
    super.dispose();
  }

  void check() {
    scope.check();
    if (widget.selected && scope.model.selected != scope.session) {
      throw StateError('Chat changed; reopen this page');
    }
    if (widget.selected &&
        scope.model.snapshot?.accountIdentity !=
            scope.snapshot.accountIdentity) {
      throw StateError('Account changed; reopen this page');
    }
  }

  Future<void> run(
    Future<void> Function(bool Function() visible) action,
  ) async {
    if (busy) return;
    final revision = viewRevision;
    bool visible() =>
        mounted &&
        !closing &&
        revision == viewRevision &&
        ModalRoute.of(context)?.isCurrent == true;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      check();
      await scope.refresh();
      check();
      if (!visible()) return;
      await action(visible);
    } catch (e) {
      if (visible()) setState(() => error = e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void closeMenu([String? result]) {
    if (!mounted || closing || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    setState(() => closing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(result);
      }
    });
  }

  void changeView(String next) {
    if (busy && next != 'main') return;
    setState(() {
      ++viewRevision;
      view = next;
      error = null;
      data = null;
      retryVerified = false;
      categoryTitle.clear();
    });
    if (next == 'rename') {
      title.text = savedTitle;
      title.selection = TextSelection(
        baseOffset: 0,
        extentOffset: title.text.length,
      );
    }
    if (scroll.hasClients) scroll.jumpTo(0);
    if (next == 'project' || next == 'section' || next == 'delete') {
      run((visible) async {
        final value = await scope.read(
          next == 'delete'
              ? SessionResource.deletePreview
              : SessionResource.organization,
        );
        if (visible()) setState(() => data = value);
      });
    }
  }

  Future<void> write(SessionCommand command, Json body) async {
    await scope.write(command, body);
    check();
    await scope.model.refreshSessions();
  }

  Future<void> copy(String text) async {
    try {
      check();
      await Clipboard.setData(ClipboardData(text: text));
      check();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(words(context, '已复制', 'Copied'))),
        );
        closeMenu();
      }
    } catch (error) {
      if (mounted) showFailure(context, error);
    }
  }

  Widget row(
    String zh,
    String en,
    IconData icon,
    VoidCallback action, {
    bool danger = false,
    bool end = false,
    bool disabled = false,
    bool selected = false,
    bool navigation = false,
  }) {
    final mobile = MediaQuery.sizeOf(context).width <= 640;
    final color = danger
        ? Theme.of(context).colorScheme.error
        : Theme.of(context).colorScheme.onSurface;
    return TextButton(
      style: TextButton.styleFrom(
        foregroundColor: color,
        disabledForegroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
        minimumSize: Size(0, mobile ? 46 : 38),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: EdgeInsets.symmetric(
          horizontal: mobile ? 12 : 10,
          vertical: mobile ? 11 : 9,
        ),
        alignment: Alignment.centerLeft,
        textStyle: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(fontSize: 14, height: 1.25, fontWeight: FontWeight.w400),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      onPressed: (!navigation && busy) || disabled ? null : action,
      child: Row(
        children: [
          _SessionIcon(
            icon,
            size: 17,
            color: danger
                ? color
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 11),
          Expanded(child: Text(words(context, zh, en))),
          if (end) const _SessionIcon(Icons.chevron_right, size: 17),
          if (selected)
            Text(
              '✓',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
            ),
        ],
      ),
    );
  }

  Widget _headButton(String label, IconData icon, VoidCallback? action) {
    final mobile = MediaQuery.sizeOf(context).width <= 640;
    return SizedBox(
      width: mobile ? 44 : 30,
      height: mobile ? 44 : 32,
      child: IconButton(
        tooltip: label,
        onPressed: action,
        style: IconButton.styleFrom(
          padding: const EdgeInsets.all(5),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: _SessionIcon(icon),
      ),
    );
  }

  Widget divider() => const Padding(
    padding: EdgeInsets.symmetric(horizontal: 7, vertical: 5),
    child: Divider(height: 1),
  );
  @override
  Widget build(BuildContext context) {
    final mobile = MediaQuery.sizeOf(context).width <= 640;
    return PopScope(
      canPop: closing || view == 'main',
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !closing) changeView('main');
      },
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            mobile ? 12 : 7,
            mobile ? 6 : 7,
            mobile ? 12 : 7,
            (mobile ? 14 : 7) + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight:
                  MediaQuery.sizeOf(context).height -
                  MediaQuery.paddingOf(context).top -
                  MediaQuery.viewInsetsOf(context).bottom -
                  (mobile ? 44 : 30),
            ),
            child: SingleChildScrollView(
              controller: scroll,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (mobile)
                    Center(
                      child: Container(
                        width: 32,
                        height: 4,
                        margin: const EdgeInsets.fromLTRB(0, 7, 0, 7),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.outlineVariant,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                  if (view != 'main')
                    row(
                      '返回会话菜单',
                      'Back to chat menu',
                      Icons.chevron_left,
                      () => changeView('main'),
                      navigation: true,
                    )
                  else ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 5),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: Theme.of(context).colorScheme.outlineVariant,
                          ),
                        ),
                      ),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                              10,
                              9,
                              mobile ? 44 : 34,
                              12,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  spacing: 5,
                                  children: [
                                    Flexible(
                                      child: Text(
                                        savedTitle,
                                        style: TextStyle(
                                          fontSize: mobile ? 16 : 14,
                                          height: 1.2,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    if (canRename)
                                      _headButton(
                                        words(context, '修改聊天名称', 'Rename chat'),
                                        Icons.edit_outlined,
                                        busy
                                            ? null
                                            : () => changeView('rename'),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 5),
                                Text(
                                  subtitle,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 14 / 12,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Positioned(
                            top: mobile ? 8 : 7,
                            right: 0,
                            child: _headButton(
                              words(context, '关闭', 'Close'),
                              Icons.close,
                              () => closeMenu(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (busy) const LinearProgressIndicator(minHeight: 2),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.all(10),
                      child: Text(
                        businessError(context, error),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ...content(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  TextStyle get menuExplanationStyle => TextStyle(
    fontSize: 13,
    height: 1.7,
    color: Theme.of(context).colorScheme.onSurfaceVariant,
  );

  Widget explanation(String text, {bool followsParagraph = false}) => Padding(
    padding: EdgeInsets.fromLTRB(10, followsParagraph ? 0 : 12, 10, 12),
    child: Text(text, style: menuExplanationStyle),
  );

  Widget heading(String text) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 16,
        height: 1.2,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  InputDecoration menuInput({String? hint}) => InputDecoration(
    hintText: hint,
    counterText: '',
    isDense: true,
    filled: true,
    fillColor: Theme.of(context).colorScheme.surface,
    contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(
        color: Theme.of(context).colorScheme.outlineVariant,
      ),
    ),
  );

  ButtonStyle get menuPrimaryStyle => FilledButton.styleFrom(
    backgroundColor: ChatAppearanceScope.of(context).actionAccent,
    foregroundColor: ChatAppearanceScope.of(context).actionInk,
    disabledBackgroundColor: Color.alphaBlend(
      ChatAppearanceScope.of(context).actionAccent.withValues(alpha: .45),
      Theme.of(context).colorScheme.surface,
    ),
    disabledForegroundColor: Color.alphaBlend(
      ChatAppearanceScope.of(context).actionInk.withValues(alpha: .45),
      Theme.of(context).colorScheme.surface,
    ),
    minimumSize: const Size(0, 44),
    padding: const EdgeInsets.all(10),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    textStyle: TextStyle(
      fontSize: 14,
      height: 1.2,
      fontWeight: FontWeight.w600,
      fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
    ),
  );

  Widget primary(String label, VoidCallback? apply) => FilledButton(
    onPressed: apply,
    style: menuPrimaryStyle,
    child: Text(label),
  );

  Widget detailLabel(String label) {
    final mobile = MediaQuery.sizeOf(context).width <= 640;
    final style = TextStyle(
      fontSize: mobile ? 13 : 12,
      height: mobile ? 16 / 13 : 15 / 12,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final resolved = DefaultTextStyle.of(context).style.merge(style);
    var width = 68.0;
    for (final word in label.split(RegExp(r'\s+'))) {
      final painter = TextPainter(
        text: TextSpan(text: word, style: resolved),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      if (painter.width > width) width = painter.width;
      painter.dispose();
    }
    // CSS labels wrap at spaces; a long word may extend into the grid gap.
    return OverflowBox(
      alignment: Alignment.topLeft,
      minWidth: width,
      maxWidth: width,
      fit: OverflowBoxFit.deferToChild,
      child: Text(label, style: style),
    );
  }

  List<Widget> content() {
    if (view == 'cli-network') {
      return [
        CliNetworkPanel(scope: scope, title: savedTitle, onClose: closeMenu),
      ];
    }
    if (view == 'rename') {
      return [
        if (!codex && caps['rename'] != true)
          explanation(
            words(context, '仅在 Bridge 中生效', 'Only applies in Bridge'),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Semantics(
                label: words(context, '聊天名称', 'Chat name'),
                child: TextField(
                  controller: title,
                  autofocus: true,
                  maxLength: 120,
                  style: const TextStyle(fontSize: 16, height: 18 / 16),
                  decoration: menuInput(),
                ),
              ),
              primary(
                words(context, '保存', 'Save'),
                busy
                    ? null
                    : () => run((visible) async {
                        final submittedTitle = title.text.trim();
                        if (submittedTitle.isEmpty) return;
                        await write(SessionCommand.rename, {
                          'title': submittedTitle,
                        });
                        if (visible()) {
                          setState(() {
                            savedTitle = submittedTitle;
                            view = 'main';
                          });
                        }
                      }),
              ),
            ],
          ),
        ),
      ];
    }
    if (view == 'details') {
      return [
        Padding(
          padding: const EdgeInsets.fromLTRB(9, 5, 9, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (zh, en, value, copyable) in [
                ('客户端', 'Client', providerName(scope.session.provider), false),
                (
                  '会话 ID',
                  'Session ID',
                  textValue(
                    state['nativeId'] ??
                        (scope.session.provider == Provider.claude
                            ? null
                            : scope.session.id),
                  ),
                  true,
                ),
                (
                  '运行位置',
                  'Run location',
                  textValue(state['hostLabel']).isEmpty
                      ? words(context, '此电脑', 'This computer')
                      : textValue(state['hostLabel']),
                  false,
                ),
                (
                  '会话类型',
                  'Conversation type',
                  codex
                      ? switch (access['runtime'] == 'wsl'
                            ? 'wsl'
                            : access['source']) {
                          'wsl' => 'WSL',
                          'cli' => 'CLI',
                          'ide' => 'VS Code',
                          'unknown' => words(context, '其他来源', 'Other source'),
                          _ => 'APP',
                        }
                      : textValue(
                          state['backend'] ?? state['runtime'] ?? 'Desktop',
                        ),
                  false,
                ),
                ('工作目录', 'Working directory', scope.snapshot.cwd, true),
                (
                  '模型',
                  'Model',
                  [
                    scope.snapshot.model,
                    scope.snapshot.effort,
                  ].where((v) => v.isNotEmpty).join(' · '),
                  false,
                ),
                ('提供商', 'Provider', textValue(state['provider']), false),
                (
                  '项目',
                  'Projects',
                  textValue(
                    state['projectName'] ??
                        jsonObject(widget.row?.metadata)['projectName'],
                  ),
                  false,
                ),
              ])
                if (value.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 68,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 5),
                            child: detailLabel(words(context, zh, en)),
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 5),
                            child: SelectionArea(
                              child: Text(
                                value,
                                style: TextStyle(
                                  fontSize:
                                      MediaQuery.sizeOf(context).width <= 640
                                      ? 13
                                      : 12,
                                  height:
                                      MediaQuery.sizeOf(context).width <= 640
                                      ? 16 / 13
                                      : 15 / 12,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 7),
                        SizedBox(
                          width: MediaQuery.sizeOf(context).width <= 640
                              ? 44
                              : 30,
                          child: copyable
                              ? _headButton(
                                  '${words(context, '复制', 'Copy')} ${words(context, zh, en)}',
                                  Icons.copy_outlined,
                                  () => copy(value),
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ),
      ];
    }
    if (view == 'project' || view == 'section') {
      final kind = view, value = data;
      return [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
          child: Text(
            words(
              context,
              kind == 'project' ? '项目' : '分区',
              kind == 'project' ? 'Projects' : 'Section',
            ),
            style: const TextStyle(
              fontSize: 16,
              height: 1.2,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        if (value != null) ...[
          if ((value['${kind}Scope'] ?? value['scope']) == 'bridge')
            explanation(
              words(context, '仅在 Bridge 中生效', 'Only applies in Bridge'),
              followsParagraph: true,
            ),
          for (final choice in [
            <String, dynamic>{
              'id': null,
              'name': words(
                context,
                kind == 'project' ? '移出项目' : '移出分区',
                kind == 'project'
                    ? 'Remove from project'
                    : 'Remove from section',
              ),
            },
            ...jsonRows(value[kind == 'project' ? 'projects' : 'sections']),
          ])
            row(
              textValue(choice['title'] ?? choice['name']),
              textValue(choice['title'] ?? choice['name']),
              kind == 'project'
                  ? Icons.folder_outlined
                  : Icons.view_agenda_outlined,
              () => run((visible) async {
                await write(SessionCommand.organization, {
                  'id': scope.model.repository.newId(),
                  'kind': kind,
                  'targetId': choice['id'],
                  'expectedId': value['${kind}Id'],
                });
                if (visible()) closeMenu();
              }),
              disabled: choice['id'] == value['${kind}Id'],
              selected: choice['id'] == value['${kind}Id'],
            ),
          if ((value['${kind}Scope'] ?? value['scope']) == 'bridge')
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  TextField(
                    controller: categoryTitle,
                    maxLength: 120,
                    style: const TextStyle(fontSize: 16, height: 18 / 16),
                    decoration: menuInput(
                      hint: words(
                        context,
                        kind == 'project' ? '新项目名称' : '新分区名称',
                        kind == 'project'
                            ? 'New project name'
                            : 'New section name',
                      ),
                    ),
                  ),
                  FilledButton(
                    style: menuPrimaryStyle,
                    onPressed: busy
                        ? null
                        : () => run((visible) async {
                            final name = categoryTitle.text.trim();
                            if (name.isEmpty) return;
                            await write(SessionCommand.organization, {
                              'id': scope.model.repository.newId(),
                              'kind': 'create-$kind',
                              'title': name,
                            });
                            if (visible()) closeMenu();
                          }),
                    child: Text(words(context, '添加', '添加')),
                  ),
                ],
              ),
            )
          else if (jsonRows(value[kind == 'project' ? 'projects' : 'sections'])
              .isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
              child: Text(
                words(
                  context,
                  kind == 'project' ? '暂无原生项目，请先在原客户端中创建' : '暂无原生分区，请先在原客户端中创建',
                  kind == 'project'
                      ? 'No native projects. Create one in the original client first.'
                      : 'No native sections. Create one in the original client first.',
                ),
              ),
            ),
        ],
      ];
    }
    if (view == 'archive' || view == 'delete') {
      final deleting = view == 'delete', value = data;
      final retry = value?['retry'];
      final mustVerify = deleting && retry is List && retry.isNotEmpty;
      return [
        heading(
          words(
            context,
            deleting ? '永久删除聊天？' : '停止任务并归档？',
            deleting ? 'Permanently delete these chats?' : 'Stop and archive?',
          ),
        ),
        if (!deleting) explanation(savedTitle, followsParagraph: true),
        explanation(subtitle, followsParagraph: true),
        explanation(
          words(
            context,
            deleting
                ? '以下聊天及其子任务的历史与原生关联内容将永久删除，无法撤销。正在运行的任务须先停止。'
                : '将停止此聊天及其子任务，并在确认停止后归档。聊天记录会保留，未完成任务需要手动继续。',
            deleting
                ? 'These chats, their subtasks, history and native associated content will be permanently deleted. This cannot be undone. Stop running tasks first.'
                : 'Stop this chat and its subtasks, then archive once they have stopped. History is retained; unfinished tasks need to be continued manually.',
          ),
          followsParagraph: true,
        ),
        if (deleting && value != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(34, 0, 10, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final item in jsonRows(value['sessions']))
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 16,
                        child: Text('•', style: menuExplanationStyle),
                      ),
                      Expanded(
                        child: Text(
                          textValue(item['title']),
                          style: menuExplanationStyle,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        if (deleting && (value?['subagentCount'] as num? ?? 0) > 0)
          explanation(
            '${words(context, '包含子任务：', 'Included subtasks: ')}${value!['subagentCount']}',
            followsParagraph: true,
          ),
        if (mustVerify)
          explanation(
            words(
              context,
              '此前删除未确认，以上为仍存在的聊天。不会自动重试；请先在原客户端核对，再决定是否重新删除。',
              'The earlier deletion is unconfirmed. These chats still exist. Check the original client before deciding whether to delete them again; there is no automatic retry.',
            ),
            followsParagraph: true,
          ),
        if (mustVerify)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: GestureDetector(
              onTap: busy
                  ? null
                  : () => setState(() => retryVerified = !retryVerified),
              child: Text.rich(
                TextSpan(
                  children: [
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: BridgeCheckbox(
                          value: retryVerified,
                          size: 13,
                          activeColor: ChatAppearanceScope.of(context)
                              .actionAccent,
                          onChanged: busy
                              ? null
                              : (v) => setState(() => retryVerified = v),
                        ),
                      ),
                    ),
                    TextSpan(
                      text: words(
                        context,
                        '已核对，重新删除以上仍存在的聊天',
                        'I have checked; delete the remaining chats listed above again',
                      ),
                    ),
                  ],
                ),
                style: menuExplanationStyle,
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            spacing: 10,
            children: [
              Expanded(
                child: FilledButton(
                  style: menuPrimaryStyle,
                  onPressed:
                      busy ||
                          deleting &&
                              (value == null || mustVerify && !retryVerified)
                      ? null
                      : () => run((visible) async {
                          final selection = scope.model.selectionGeneration;
                          if (deleting) {
                            await scope.write(SessionCommand.delete, {
                              'scope': value!['scope'],
                              'confirmed': true,
                              if (mustVerify) 'retry': retry,
                            });
                          } else {
                            await scope.write(SessionCommand.archive, {
                              'archived': true,
                              'disconnect': true,
                            });
                          }
                          if (visible() &&
                              selection == scope.model.selectionGeneration &&
                              scope.model.selected == scope.session) {
                            await scope.model.backToSessions();
                          }
                          await scope.model.refreshSessions();
                          if (visible()) closeMenu();
                        }),
                  child: Text(
                    words(
                      context,
                      deleting ? '确认永久删除' : '确认归档',
                      deleting ? 'Delete permanently' : 'Confirm archive',
                    ),
                  ),
                ),
              ),
              Expanded(
                child: FilledButton(
                  style: menuPrimaryStyle,
                  onPressed: () => changeView('main'),
                  child: Text(words(context, '取消', 'Cancel')),
                ),
              ),
            ],
          ),
        ),
      ];
    }
    return [
      row(
        pinned ? '取消置顶' : '置顶会话',
        pinned ? 'Unpin chat' : 'Pin chat',
        Icons.push_pin_outlined,
        () async {
          if (busy) return;
          setState(() => busy = true);
          try {
            check();
            await scope.model.setSessionPinned(scope.snapshot, !pinned);
            if (mounted) {
              setState(() => pinned = !pinned);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    words(
                      context,
                      '已在此设备保存，等待同步',
                      'Saved on this device; waiting to sync',
                    ),
                  ),
                ),
              );
            }
          } catch (e) {
            if (mounted) setState(() => error = e);
          } finally {
            if (mounted) setState(() => busy = false);
          }
        },
      ),
      if (!codex || caps['organization'] != false) ...[
        row(
          '项目',
          'Projects',
          Icons.folder_outlined,
          () => changeView('project'),
          end: true,
        ),
        row(
          '分区',
          'Section',
          Icons.view_agenda_outlined,
          () => changeView('section'),
          end: true,
        ),
      ],
      divider(),
      if (link != null)
        row('复制深度链接', 'Copy deep link', Icons.link, () => copy(link!))
      else if (scope.session.provider != Provider.claude ||
          state['nativeId'] != null)
        row(
          '复制 Session ID',
          'Copy Session ID',
          Icons.copy_outlined,
          () => copy(textValue(state['nativeId'] ?? scope.session.id)),
        ),
      if (canFork)
        row(
          '创建聊天分支',
          'Create chat branch',
          Icons.fork_right,
          () => closeMenu('fork'),
        ),
      divider(),
      row('发送管理', 'Send management', Icons.list, () => closeMenu('messages')),
      if (caps['notifications'] != false)
        row(
          '聊天通知设置',
          'Chat notification settings',
          Icons.info_outline,
          () => closeMenu('notifications'),
        ),
      if (codex &&
          const {'cli', 'ide'}.contains(access['source']) &&
          (scope.session.environment == 'local' ||
              scope.session.environment.startsWith('codex:')))
        row(
          '检查 CLI 网络',
          'Check CLI network',
          Icons.link,
          () => changeView('cli-network'),
        ),
      row(
        '会话详情',
        'Chat details',
        Icons.info_outline,
        () => changeView('details'),
        end: true,
      ),
      if (canArchive) ...[
        divider(),
        row(
          archived ? '恢复会话' : '停止任务并归档…',
          archived ? 'Restore chat' : 'Stop and archive…',
          Icons.archive_outlined,
          archived
              ? () => run((visible) async {
                  await write(SessionCommand.archive, {'archived': false});
                  if (visible()) closeMenu();
                })
              : () => changeView('archive'),
          danger: !archived,
        ),
      ],
      if (codex &&
          caps['delete'] != false &&
          (scope.session.environment == 'local' ||
              scope.session.environment.startsWith('codex:')))
        row(
          '永久删除…',
          'Delete permanently…',
          Icons.close,
          () => changeView('delete'),
          danger: true,
        ),
    ];
  }
}

class _SessionIcon extends StatelessWidget {
  const _SessionIcon(this.icon, {this.size = 17, this.color});
  final IconData icon;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => IconTheme.merge(
    data: IconThemeData(color: color),
    child: ComposerIcon(
      icon,
      size: size,
      name:
          'session-${switch (icon) {
            Icons.push_pin_outlined => 'pin',
            Icons.edit_outlined => 'pencil',
            Icons.link => 'link',
            Icons.folder_outlined => 'folder',
            Icons.view_agenda_outlined => 'section',
            Icons.fork_right => 'fork',
            Icons.list => 'list',
            Icons.archive_outlined => 'archive',
            Icons.copy_outlined => 'copy',
            Icons.chevron_left => 'back',
            Icons.chevron_right => 'chevron',
            Icons.close => 'close',
            _ => 'info',
          }}',
    ),
  );
}

class _SessionMenuPosition extends SingleChildLayoutDelegate {
  const _SessionMenuPosition(this.anchor);
  final Rect? anchor;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        minWidth: 290,
        maxWidth: 290,
        maxHeight: (constraints.maxHeight - 16).clamp(0, double.infinity),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    (anchor?.left ?? (size.width - childSize.width) / 2).clamp(
      8,
      (size.width - childSize.width - 8).clamp(8, double.infinity),
    ),
    ((anchor?.bottom ?? 32) + 4).clamp(
      8,
      (size.height - childSize.height - 8).clamp(8, double.infinity),
    ),
  );

  @override
  bool shouldRelayout(_SessionMenuPosition oldDelegate) =>
      oldDelegate.anchor != anchor;
}
