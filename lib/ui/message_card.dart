import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/bridge_repository.dart';
import '../data/chat_attachment_preparation.dart';
import '../data/chat_attachment_cache.dart';
import '../data/session_time.dart';
import '../l10n/strings.dart';
import 'attachment_preview.dart';
import 'image_preview_dialog.dart';
import 'activity_summary.dart';
import 'business/common.dart';
import 'business/message_content.dart';
import 'business/turn_patch.dart';
import 'business/workspace_page.dart';
import 'business/appearance_settings.dart';
import 'business/visualization.dart';
import 'business/activity_message.dart';

class MessageCard extends StatelessWidget {
  const MessageCard({
    super.key,
    required this.message,
    required this.session,
    required this.repository,
    required this.strings,
    this.model,
    this.compactActivity = false,
    this.onCompose,
    this.archivedAttachment,
    this.localAccess,
  });
  final ChatMessage message;
  final SessionRef session;
  final BridgeRepository repository;
  final Strings strings;
  final BridgeViewModel? model;
  final bool compactActivity;
  final ValueChanged<String>? onCompose;
  final Widget Function(Attachment)? archivedAttachment;
  final bool Function()? localAccess;

  Future<void> _copy(BuildContext context, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(strings.t('Copied')),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = Theme.of(context).colorScheme;
    final appearance = ChatAppearanceScope.of(context);
    if (!appearance.visible(message.role, jsonObject(message.metadata))) {
      return const SizedBox.shrink();
    }
    final process = jsonObject(message.metadata);
    if (const {
      'syncProcessPage',
      'offlineProcessPage',
      'processPage',
    }.contains(process['kind'])) {
      if (process['pageVisible'] != true && process['kind'] != 'processPage') {
        return const SizedBox.shrink();
      }
      final offline =
          process['pageOffline'] == true ||
          process['kind'] != 'syncProcessPage';
      final loading = !offline && process['pageLoading'] == true;
      final label = offline
          ? words(
              context,
              '本机仅保存了部分内容',
              'Only part of this content is saved on this device',
            )
          : loading
          ? words(context, '正在读取中间过程…', 'Loading intermediate steps…')
          : process['pageError'] == true
          ? words(context, '读取失败，点击重试', 'Could not load. Click to retry')
          : process['pageDirection'] == 'earlier'
          ? words(context, '加载更早过程', 'Load earlier activity')
          : words(context, '加载后续过程', 'Load later activity');
      return Align(
        alignment: Alignment.centerLeft,
        child: loading || offline || model == null
            ? Text(
                label,
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              )
            : TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  minimumSize: const Size(0, 28),
                  textStyle: const TextStyle(fontSize: 12),
                ),
                onPressed: () => model!.retryProcess(
                  textValue(process['processKey']),
                  textValue(process['pageDirection']),
                ),
                child: Text(label),
              ),
      );
    }
    final summary = jsonObject(jsonObject(message.metadata)['fileSummary']);
    if (summary.isNotEmpty) {
      final files = jsonRows(summary['files']);
      final online =
          model != null && !model!.isReadingOffline && localAccess == null;
      final canReview =
          online &&
          process['bridgeSync'] == true &&
          textValue(process['detailCursor']).isNotEmpty &&
          textValue(process['version']).isNotEmpty &&
          summary['files'] is List &&
          (summary['files'] as List).length == files.length;
      Future<void> openFile(int index, {required bool patch}) async {
        final snapshot = model?.snapshot;
        if (snapshot == null ||
            snapshot.session != session ||
            model!.selected != session ||
            model!.isReadingOffline) {
          return;
        }
        final scope = SessionBusiness(model!, snapshot);
        final selection = model!.selectionGeneration;
        final path = textValue(files[index]['path']);
        try {
          await Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => patch
                  ? TurnPatchPage(
                      scope: scope,
                      message: message,
                      fileIndex: index,
                      files: files,
                      selection: selection,
                    )
                  : WorkspacePage(scope: scope, initialFile: path),
            ),
          );
        } finally {
          scope.dispose();
        }
      }

      return Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(
            '${words(context, '文件变更', 'File changes')} · ${summary['count'] ?? jsonRows(summary['files']).length} '
            '+${summary['added'] ?? 0} −${summary['removed'] ?? 0}',
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          ),
          children: [
            for (final (index, file) in files.indexed)
              ListTile(
                dense: true,
                leading: const Icon(Icons.description_outlined, size: 17),
                title: Text(textValue(file['path'])),
                subtitle: Text(
                  '+${file['added'] ?? 0} −${file['removed'] ?? 0}',
                ),
                onTap: canReview ? () => openFile(index, patch: true) : null,
                trailing: online
                    ? IconButton(
                        tooltip: words(context, '打开当前文件', 'Open current file'),
                        icon: const Icon(Icons.open_in_new, size: 18),
                        onPressed: () => openFile(index, patch: false),
                      )
                    : null,
              ),
            TextButton.icon(
              onPressed: () => _copy(
                context,
                jsonRows(summary['files'])
                    .map(
                      (r) =>
                          '${r['path']} +${r['added'] ?? 0} −${r['removed'] ?? 0}',
                    )
                    .join('\n'),
              ),
              icon: const Icon(Icons.copy, size: 16),
              label: Text(words(context, '复制变更摘要', 'Copy change summary')),
            ),
          ],
        ),
      );
    }

    final activity = !['assistant', 'user', 'error'].contains(message.role);
    if (activity && compactActivity) {
      return ActivityMessage(
        message: message,
        model: model,
        attachments: [
          for (final attachment in message.attachments)
            if (archivedAttachment != null &&
                (!attachment.image || appearance.show('showToolImages')))
              archivedAttachment!(attachment)
            else if (archivedAttachment == null &&
                attachment.image &&
                appearance.show('showToolImages'))
              GatewayImage(
                session: session,
                attachment: attachment,
                repository: repository,
                strings: strings,
                model: model,
              ),
        ],
      );
    }
    if (activity) {
      return Padding(
        padding: EdgeInsets.only(bottom: compactActivity ? 0 : 8),
        child: Theme(
          data: theme.copyWith(
            dividerColor: Colors.transparent,
            listTileTheme: compactActivity
                ? theme.listTileTheme.copyWith(
                    minLeadingWidth: 17,
                    horizontalTitleGap: 8,
                    minVerticalPadding: 4,
                  )
                : theme.listTileTheme,
          ),
          child: ExpansionTile(
            tilePadding: EdgeInsets.zero,
            dense: true,
            minTileHeight: compactActivity ? 32 : 28,
            visualDensity: const VisualDensity(horizontal: -2, vertical: -4),
            controlAffinity: compactActivity
                ? ListTileControlAffinity.trailing
                : ListTileControlAffinity.leading,
            showTrailingIcon: !compactActivity,
            leading: compactActivity
                ? Icon(
                    workActivityIcon(workActivityKind(message)),
                    size: 17,
                    color: colors.onSurfaceVariant,
                  )
                : null,
            collapsedIconColor: colors.onSurfaceVariant,
            iconColor: colors.onSurfaceVariant,
            title: Text(
              compactActivity
                  ? activityDetailLabel(context, message)
                  : message.title.isEmpty
                  ? strings.t('Tool activity')
                  : message.title,
              maxLines: compactActivity ? 1 : null,
              overflow: compactActivity ? TextOverflow.ellipsis : null,
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
            childrenPadding: const EdgeInsets.fromLTRB(12, 8, 0, 8),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(
                [
                  message.text,
                  message.output,
                ].where((value) => value.isNotEmpty).join('\n\n'),
                style: TextStyle(
                  fontFamily: appearance.codeFamily,
                  fontSize: appearance.codeSize,
                  height: 1.65,
                ),
              ),
              for (final attachment in message.attachments)
                if (archivedAttachment != null &&
                    (!attachment.image || appearance.show('showToolImages')))
                  archivedAttachment!(attachment)
                else if (archivedAttachment == null &&
                    attachment.image &&
                    appearance.show('showToolImages'))
                  GatewayImage(
                    session: session,
                    attachment: attachment,
                    repository: repository,
                    strings: strings,
                    model: model,
                  ),
              _actions(context),
            ],
          ),
        ),
      );
    }
    final user = message.role == 'user';
    final error = message.role == 'error';
    final snapshot = model?.snapshot;
    final visualize =
        message.role == 'assistant' &&
        session.provider == Provider.codex &&
        snapshot?.session == session &&
        snapshot!.accountIdentity.isNotEmpty;
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: user ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          width: double.infinity,
          margin: EdgeInsets.only(bottom: appearance.messageGap),
          color: Colors.transparent,
          child: Column(
            key: ValueKey(('message-content', message.id)),
            crossAxisAlignment: user
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              if (!user)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    error
                        ? words(context, '执行错误', 'Execution error')
                        : _assistantLabel(),
                    style: TextStyle(
                      fontSize: 10,
                      height: 1.8,
                      fontWeight: FontWeight.w400,
                      letterSpacing: 1.1,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              Container(
                padding: user
                    ? EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: appearance.bubblePadding,
                      )
                    : null,
                decoration: user
                    ? BoxDecoration(
                        color: colors.surfaceContainer,
                        borderRadius: BorderRadius.circular(18),
                      )
                    : null,
                child: RichMessageText(
                  text: message.text,
                  fitContent: user,
                  textColor: error ? colors.error : null,
                  visualization: !visualize
                      ? null
                      : (reference) => VisualizationCard(
                          key: ValueKey((
                            session,
                            snapshot.accountIdentity,
                            message.id,
                            reference.id,
                          )),
                          model: model!,
                          snapshot: snapshot,
                          messageId: message.id,
                          reference: reference,
                          onPrompt: onCompose,
                        ),
                  onPrompt:
                      onCompose ??
                      (model == null
                          ? null
                          : (prompt) {
                              if (model!.selected == session &&
                                  model!.draftEditable) {
                                model!.editDraft(
                                  '${model!.draftText}${model!.draftText.isEmpty ? '' : '\n\n'}$prompt',
                                );
                              }
                            }),
                  onFile: model == null
                      ? null
                      : (path, line) => openMessageFile(
                          context,
                          model!,
                          session,
                          path,
                          line,
                        ),
                ),
              ),
              for (final attachment in message.attachments)
                if (archivedAttachment != null)
                  archivedAttachment!(attachment)
                else if (attachment.image)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: GatewayImage(
                      session: session,
                      attachment: attachment,
                      repository: repository,
                      strings: strings,
                      model: model,
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Chip(
                      avatar: const Icon(Icons.attach_file, size: 16),
                      label: Text(attachment.name),
                    ),
                  ),
              if (user || message.role == 'assistant') _actions(context),
            ],
          ),
        ),
      ),
    );
  }

  String _assistantLabel() {
    final row = jsonObject(message.metadata);
    final model = row['model'] is String ? (row['model'] as String).trim() : '';
    final effort = row['effort'] is String
        ? (row['effort'] as String).trim()
        : '';
    final visibleEffort = !const {
      '',
      'none',
      'off',
      'disabled',
      'false',
      '0',
      '关闭',
      '无',
    }.contains(effort.toLowerCase());
    return [
      session.provider.name.toUpperCase(),
      if (model.isNotEmpty) '$model${visibleEffort ? ' $effort' : ''}',
    ].join(' · ');
  }

  String _messageTime(BuildContext context, DateTime date) {
    final now = DateTime.now();
    final time = chatClock(date);
    if (DateUtils.isSameDay(date, now)) return time;
    if (strings.zh) {
      return '${date.year == now.year ? '' : '${date.year}年'}${date.month}月${date.day}日 $time';
    }
    final prefix = date.year == now.year
        ? '${date.month}/${date.day}'
        : MaterialLocalizations.of(context).formatCompactDate(date);
    return '$prefix $time';
  }

  Widget _actions(BuildContext context) {
    if (model == null && localAccess == null) return const SizedBox.shrink();
    final row = jsonObject(message.metadata),
        state = jsonObject(model?.snapshot?.metadata);
    final current = state['session'] is Map
        ? jsonObject(state['session'])
        : state;
    final caps = state['capabilities'] is Map
        ? jsonObject(state['capabilities'])
        : jsonObject(current['capabilities']);
    final canEdit = model?.fresh == true && model?.busy == false;
    final edit =
        row['editable'] == true && session.provider == Provider.codex ||
        row['editMessageId'] != null && caps['editMessage'] == true;
    final fork =
        row['forkable'] == true && session.provider == Provider.codex ||
        row['forkMessageId'] != null && caps['fork'] == true;
    final step = row['revertStepIndex'];
    final revert =
        session.provider == Provider.antigravity &&
        message.role == 'user' &&
        caps['revert'] == true &&
        step is int &&
        step >= 0 &&
        row['revertMessageId'] is String;
    final time = parseNativeChatTime(row['timestamp']);
    final colors = Theme.of(context).colorScheme;
    final appearance = ChatAppearanceScope.of(context);
    final layout = appearance.layout;
    final actions = <String, Widget>{
      'copy': _MessageCopyButton(
        key: ValueKey((session, model?.snapshot?.accountIdentity, message.id)),
        message: message,
        model: model,
        localAccess: localAccess,
      ),
      'quote': TextButton(
        onPressed: model == null
            ? null
            : () => messageAction(context, model!, message, 'quote'),
        child: ChatActionLabel(
          words(context, '引用', 'Quote'),
          Icons.format_quote,
          layout: layout,
        ),
      ),
      if (edit && model != null)
        'edit': TextButton(
          onPressed: canEdit
              ? () => messageAction(
                  context,
                  model!,
                  message,
                  session.provider == Provider.codex &&
                          current['latestUserTurnId'] != row['turnId']
                      ? 'edit-fork'
                      : 'edit',
                )
              : null,
          child: ChatActionLabel(
            words(context, '编辑并重新发送', 'Edit and resend'),
            Icons.edit_outlined,
            layout: layout,
          ),
        ),
      if (fork && model != null)
        'fork': TextButton(
          onPressed: canEdit
              ? () => messageAction(context, model!, message, 'fork')
              : null,
          child: ChatActionLabel(
            words(context, '从这里分支', 'Branch from here'),
            Icons.call_split,
            layout: layout,
          ),
        ),
      if (time != null &&
          (message.role == 'user' || message.role == 'assistant'))
        'time': Tooltip(
          message:
              '${MaterialLocalizations.of(context).formatCompactDate(time)} ${chatClock(time)}:${time.second.toString().padLeft(2, '0')}',
          child: Text(
            _messageTime(context, time),
            style: TextStyle(
              fontSize: appearance.metaSize,
              height: 1.8,
              letterSpacing: 0,
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
    };
    final hidden = layout.hiddenActions;
    final buttons = <Widget>[
      if (message.truncated && model != null)
        TextButton(
          onPressed: () => messageAction(context, model!, message, 'expand'),
          child: Text(words(context, '展开完整内容', 'Show full content')),
        ),
      for (final key in layout.actionOrder)
        if (!hidden.contains(key) && actions.containsKey(key)) actions[key]!,
      if (revert && model != null)
        TextButton(
          onPressed:
              canEdit &&
                  model!.snapshot?.connected == true &&
                  model!.snapshot?.running == false &&
                  model!.snapshot!.approvals.isEmpty &&
                  model!.pending.isEmpty
              ? () => revertAntigravityMessage(context, model!, message)
              : null,
          child: Text(words(context, '撤回', 'Withdraw')),
        ),
      if (row['review'] != null)
        TextButton(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => DetailTextPage(
                title: message.title,
                text: prettyContent(row['review']),
              ),
            ),
          ),
          child: Text(words(context, '变更详情', 'Change details')),
        ),
    ];
    if (buttons.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.only(top: 8),
      child: TextButtonTheme(
        data: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: colors.onSurfaceVariant,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            minimumSize: const Size(40, 40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: TextStyle(
              fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
              fontSize: appearance.metaSize,
              letterSpacing: 0,
              fontWeight: FontWeight.w400,
            ),
          ),
        ),
        child: Wrap(
          alignment: layout.wrapAlignment(message.role == 'user'),
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          runSpacing: 4,
          children: buttons,
        ),
      ),
    );
  }
}

class _MessageCopyButton extends StatefulWidget {
  const _MessageCopyButton({
    super.key,
    required this.message,
    required this.model,
    this.localAccess,
  });
  final ChatMessage message;
  final BridgeViewModel? model;
  final bool Function()? localAccess;
  @override
  State<_MessageCopyButton> createState() => _MessageCopyButtonState();
}

class _MessageCopyButtonState extends State<_MessageCopyButton> {
  bool copied = false, copying = false;
  Timer? reset;

  @override
  void dispose() {
    reset?.cancel();
    super.dispose();
  }

  Future<void> copy() async {
    if (copying || widget.localAccess?.call() == false) return;
    reset?.cancel();
    setState(() {
      copying = true;
      copied = false;
    });
    try {
      void copied() {
        if (!mounted) return;
        reset?.cancel();
        setState(() => this.copied = true);
        reset = Timer(const Duration(seconds: 2), () {
          if (mounted) setState(() => this.copied = false);
        });
      }

      if (widget.model case final model?) {
        await messageAction(
          context,
          model,
          widget.message,
          'copy',
          onCopied: copied,
        );
      } else if (widget.localAccess?.call() == true) {
        await Clipboard.setData(ClipboardData(text: widget.message.text));
        if (widget.localAccess?.call() == true) copied();
      }
    } finally {
      if (mounted) setState(() => copying = false);
    }
  }

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: copied,
    child: TextButton(
      onPressed: copying ? null : copy,
      child: ChatActionLabel(
        words(context, copied ? '已复制' : '复制', copied ? 'Copied' : 'Copy'),
        copied ? Icons.check : Icons.copy_outlined,
        layout: ChatAppearanceScope.of(context).layout,
      ),
    ),
  );
}

class GatewayImage extends StatefulWidget {
  GatewayImage({
    super.key,
    required this.session,
    required this.attachment,
    required this.repository,
    required this.strings,
    this.model,
    this.width,
    this.height = 240,
    this.decodeSize = 1200,
    this.compact = false,
  }) : scope = model?.attachmentReadScope;
  final SessionRef session;
  final Attachment attachment;
  final BridgeRepository repository;
  final Strings strings;
  final BridgeViewModel? model;
  final AttachmentReadScope? scope;
  final double? width;
  final double height;
  final int decodeSize;
  final bool compact;

  bool get canView =>
      model == null ||
      (scope?.session == session && model!.attachmentReadScope == scope);

  Future<AttachmentImageData> load({required bool thumbnail}) {
    final model = this.model;
    return model == null
        ? repository.image(session, attachment, thumbnail: thumbnail)
        : model.readAttachmentImage(scope!, attachment, thumbnail: thumbnail);
  }

  @override
  State<GatewayImage> createState() => _GatewayImageState();
}

class _GatewayImageState extends State<GatewayImage> {
  Future<AttachmentImageData>? _image;
  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _image = widget.canView ? widget.load(thumbnail: true) : null;
  }

  @override
  void didUpdateWidget(covariant GatewayImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session ||
        oldWidget.attachment != widget.attachment ||
        oldWidget.model != widget.model ||
        oldWidget.scope != widget.scope ||
        oldWidget.repository != widget.repository) {
      _load();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<AttachmentImageData>(
    key: ObjectKey(_image),
    future: _image,
    builder: (context, state) {
      if (_image == null) return const SizedBox.shrink();
      if (state.hasError) {
        return SizedBox(
          width: widget.width,
          height: widget.height,
          child: Center(
            child: widget.compact
                ? Tooltip(
                    message: widget.strings.t('Image unavailable'),
                    child: const Icon(Icons.broken_image_outlined),
                  )
                : Text(widget.strings.t('Image unavailable')),
          ),
        );
      }
      if (!state.hasData) {
        return SizedBox(
          width: widget.width,
          height: widget.height,
          child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        );
      }
      final source = widget;
      final data = state.data!;
      final target = source.model?.snapshot;
      return AttachmentImage(
        bytes: data.bytes,
        name: widget.attachment.name,
        strings: widget.strings,
        width: widget.width,
        height: widget.height,
        decodeSize: widget.decodeSize,
        compact: widget.compact,
        loadOriginal: data.isOriginal
            ? null
            : () async => (await source.load(thumbnail: false)).bytes,
        access: source.model == null
            ? null
            : (changes: source.model!, allowed: () => source.canView),
        onSave: (bytes) => savePreviewImage(
          source.attachment.name,
          bytes,
          () => source.canView,
        ),
        onReuse:
            target != null &&
                source.model!.draftEditable &&
                target.capabilities.attachments
            ? (bytes) async {
                if (!source.canView ||
                    !source.model!.matchesAttachmentTarget(target)) {
                  return;
                }
                source.model!.stageAttachment(
                  LocalChatAttachment(
                    name: source.attachment.name,
                    bytes: bytes,
                    image: true,
                  ),
                  target: target,
                );
              }
            : null,
      );
    },
  );
}
