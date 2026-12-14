import '../design/bridge_theme.dart';

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:markdown/markdown.dart' as md;

import '../../data/bridge_repository.dart';
import 'common.dart';
import '../design/bridge_picker.dart';
import 'output_directives.dart';
import 'workspace_page.dart';
import 'appearance_settings.dart';
import 'visualization.dart';
import 'markdown_links.dart';
import 'markdown_code_block.dart';
import 'bridge_markdown.dart';

class RichMessageText extends StatelessWidget {
  const RichMessageText({
    super.key,
    required this.text,
    this.fitContent = false,
    this.fontSize,
    this.textColor,
    this.onLink,
    this.onPrompt,
    this.onFile,
    this.visualization,
  });
  final String text;
  final bool fitContent;
  final double? fontSize;
  final Color? textColor;
  final void Function(String)? onLink;
  final void Function(String)? onPrompt;
  final void Function(String, int)? onFile;
  final Widget Function(VisualizationReference)? visualization;
  @override
  Widget build(BuildContext context) => BridgeMarkdown(
    data: text,
    fitContent: fitContent,
    blockSyntaxes: [if (visualization != null) VisualizationSyntax()],
    inlineSyntaxes: [OutputDirectiveSyntax(), _MathSyntax()],
    builders: {
      'code': MarkdownCodeBuilder(),
      'latex': _MathBuilder(),
      if (visualization != null)
        'bridge-visualization': VisualizationBuilder(visualization!),
      'bridge-directive': OutputDirectiveBuilder(
        onPrompt: onPrompt,
        onFile: onFile,
      ),
    },
    imageBuilder: (uri, title, alt) =>
        markdownImageLink(context, uri, title, alt),
    onTapLink: (_, href, _) {
      if (href != null) {
        if (onLink != null) {
          onLink!(href);
        } else {
          openMarkdownLink(context, href);
        }
      }
    },
    styleSheet:
        MarkdownStyleSheet.fromTheme(
          Theme.of(context).copyWith(
            textTheme: Theme.of(context).textTheme
                .apply(bodyColor: textColor, displayColor: textColor),
          ),
        ).copyWith(
          p: Theme.of(context).textTheme.bodyLarge?.copyWith(
            color: textColor,
            height: ChatAppearanceScope.of(context).messageLeading,
            fontSize: fontSize ?? ChatAppearanceScope.of(context).fontSize,
            letterSpacing: 0,
          ),
          blockSpacing: 14,
          code: TextStyle(
            fontFamily: ChatAppearanceScope.of(context).codeFamily,
            fontSize: ChatAppearanceScope.of(context).codeSize,
          ),
        ),
  );
}

class _MathSyntax extends md.InlineSyntax {
  _MathSyntax()
    : super(
        r'\$\$([\s\S]+?)\$\$|\$([^\$\n]+?)\$|\\\(([\s\S]+?)\\\)|\\\[([\s\S]+?)\\\]',
      );
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(
      md.Element.text(
        'latex',
        match.group(1) ??
            match.group(2) ??
            match.group(3) ??
            match.group(4) ??
            '',
      ),
    );
    return true;
  }
}

class _MathBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Math.tex(
      element.textContent,
      textStyle: parentStyle,
      onErrorFallback: (e) => SelectableText(element.textContent),
    ),
  );
}

Future<String> fullMessageText(
  SessionBusiness scope,
  ChatMessage message,
  String epoch, {
  bool Function()? active,
}) async {
  final row = jsonObject(message.metadata);
  final sync = row['bridgeSync'] == true;
  if (!message.truncated || !sync && scope.session.provider != Provider.codex) {
    return [
      message.text,
      message.output,
    ].where((s) => s.isNotEmpty).join('\n\n');
  }
  if (row['fileSummary'] != null) return message.text;
  final buffer = StringBuffer();
  var offset = 0;
  var pages = 0;
  for (;;) {
    if (active != null && (!active() || ++pages > 64)) {
      throw StateError('Automatic reading stopped');
    }
    final data = await scope.read(
      sync ? SessionResource.historySync : SessionResource.messageDetail,
      {
        if (sync) 'mode': 'body',
        'key': sync
            ? row['detailCursor'] ?? row['key'] ?? message.id
            : '$epoch.${row['key'] ?? message.id}',
        'offset': offset,
        'version': row['version'],
      },
    );
    if (data['version'] != row['version'] ||
        data['offset'] != offset ||
        data['key'] != (row['key'] ?? message.id) ||
        data['text'] is! String) {
      throw StateError('Message changed; reopen it');
    }
    buffer.write(data['text']);
    if (active != null && buffer.length > 512 * 1024) {
      throw StateError('Open the full message to read more');
    }
    if (data['next'] == null) return buffer.toString();
    final next = data['next'];
    if (next is! int || next <= offset) {
      throw StateError('Invalid message continuation');
    }
    offset = next;
  }
}

Future<void> messageAction(
  BuildContext context,
  BridgeViewModel model,
  ChatMessage message,
  String action, {
  VoidCallback? onCopied,
}) async {
  final snapshot = model.snapshot;
  if (snapshot == null) return;
  final scope = SessionBusiness(model, snapshot),
      row = jsonObject(message.metadata),
      epoch = model.historyEpoch;
  try {
    if (action == 'copy' || action == 'expand' || action == 'quote') {
      final text = await fullMessageText(scope, message, epoch);
      scope.check();
      if (model.selected != scope.session ||
          model.snapshot?.accountIdentity != snapshot.accountIdentity) {
        return;
      }
      if (action == 'copy') {
        await Clipboard.setData(ClipboardData(text: text));
        if (context.mounted) onCopied?.call();
      }
      if (action == 'quote') {
        model.addQuote(text, message.id);
      }
      if (action == 'expand' && context.mounted) {
        await Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              appBar: BridgeNavigationBar(
                title: Text(
                  message.title.isEmpty
                      ? words(context, '完整内容', 'Full message')
                      : message.title,
                ),
                actions: [
                  IconButton(
                    icon: const Icon(Icons.copy),
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: text)),
                  ),
                ],
              ),
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: RichMessageText(
                  text: text,
                  onPrompt: (prompt) {
                    if (model.selected == scope.session &&
                        model.snapshot?.accountIdentity ==
                            snapshot.accountIdentity) {
                      model.editDraft(
                        '${model.draftText}${model.draftText.isEmpty ? '' : '\n\n'}$prompt',
                      );
                    }
                  },
                  onFile: (path, line) => openMessageFile(
                    context,
                    model,
                    scope.session,
                    path,
                    line,
                  ),
                ),
              ),
            ),
          ),
        );
      }
      return;
    }
    String? text;
    final expected = snapshot;
    if (action != 'fork') {
      final original = await fullMessageText(scope, message, epoch);
      if (!context.mounted) return;
      text = await promptText(
        context,
        words(context, '编辑并重新发送', 'Edit and resend'),
        initial: original,
        multiline: true,
        description: words(
          context,
          '已执行的文件修改和命令不会撤销。',
          'Previously executed file changes and commands will not be undone.',
        ),
      );
      if (text == null) return;
    } else if (!await confirmAction(
      context,
      words(context, '从此消息创建分支？', 'Fork from this message?'),
      words(
        context,
        '新聊天保留截至此处的上下文，并共享当前工作目录。',
        'The new chat keeps context up to this point and shares the working directory.',
      ),
    )) {
      return;
    }
    if (model.selected != scope.session ||
        model.snapshot?.accountIdentity != expected.accountIdentity) {
      throw StateError('Chat or account changed');
    }
    final Json data;
    if (scope.session.provider == Provider.codex) {
      data = await scope.write(SessionCommand.messageAction, {
        'action': action,
        'key': '$epoch.${row['key'] ?? message.id}',
        'version': row['version'],
        'text': text,
      });
    } else {
      data = await scope.write(
        action == 'fork' ? SessionCommand.fork : SessionCommand.editMessage,
        {
          'messageId':
              row[action == 'fork' ? 'forkMessageId' : 'editMessageId'],
          'text': ?text,
        },
      );
    }
    final id = data['id'] ?? jsonObject(data['result'])['id'];
    if (action != 'edit' && id is String) {
      await model.openSession(
        SessionRef(
          computerId: scope.session.computerId,
          provider: scope.session.provider,
          entry: scope.session.entry,
          environment: textValue(data['host'] ?? scope.session.environment),
          id: id,
        ),
      );
      if (data['draft'] is String) {
        model.setDraftOption('pendingEdit', {
          'text': data['draft'],
          'source': data['source'],
        });
        model.reportError(
          'Fork created; the edit was not sent. Review and edit the last message.',
        );
      }
    } else {
      await model.openSession(scope.session);
    }
  } catch (e) {
    if (context.mounted) showFailure(context, e);
  } finally {
    scope.dispose();
  }
}

Future<void> revertAntigravityMessage(
  BuildContext context,
  BridgeViewModel model,
  ChatMessage message,
) async {
  final snapshot = model.snapshot;
  final row = jsonObject(message.metadata);
  final step = row['revertStepIndex'];
  final anchor = row['revertMessageId'];
  if (snapshot == null ||
      snapshot.session.provider != Provider.antigravity ||
      message.role != 'user' ||
      step is! int ||
      step < 0 ||
      anchor is! String ||
      anchor.isEmpty) {
    return;
  }
  final scope = SessionBusiness(model, snapshot);
  final selection = model.selectionGeneration;
  bool current() =>
      scope.current &&
      model.selectionGeneration == selection &&
      model.selected == snapshot.session &&
      model.snapshot?.accountIdentity == snapshot.accountIdentity;
  try {
    var files = false;
    final revertFiles = await showDialog<bool>(
      context: context,
      barrierColor: const Color(0x660c1626),
      builder: (dialog) => StatefulBuilder(
        builder: (context, setState) => BridgePicker(
          title: words(context, '撤回到此消息', 'Revert to this message'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(words(context, '取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, files),
              child: Text(words(context, '确认撤回', 'Confirm revert')),
            ),
          ],
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                words(
                  context,
                  '将撤销这条消息及之后的对话内容。默认保留文件；勾选文件回退后，由原客户端撤销对应工作区改动，Bridge 无法恢复。',
                  'This removes this message and the following conversation. Files are kept by default. If selected, the original client also reverts subsequent workspace changes; Bridge cannot restore them.',
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: files,
                onChanged: (value) => setState(() => files = value == true),
                title: Text(
                  words(
                    context,
                    '同时回退这条消息之后的文件改动',
                    'Also revert file changes after this message',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (revertFiles == null ||
        !current() ||
        !model.fresh ||
        model.busy ||
        model.snapshot?.controlToken != snapshot.controlToken ||
        model.pending.isNotEmpty) {
      return;
    }
    var accepted = false;
    await model.perform((target, id) async {
      final result = await model.repository.sessionCommand(
        target,
        id,
        SessionCommand.revert,
        {
          'stepIndex': step,
          'messageId': anchor,
          'conversationOnly': !revertFiles,
        },
      );
      accepted = result.outcome.kind == OutcomeKind.accepted;
      return result.outcome;
    });
    if (!accepted || !current() || !model.fresh) return;
    if (!model.hasComposerDraft && message.text.trim().isNotEmpty) {
      model.editDraft(message.text);
      await model.flushDraft();
    }
    if (!current()) return;
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            words(
              context,
              '原客户端已接受撤回',
              'Revert accepted by the original client',
            ),
          ),
        ),
      );
    }
  } catch (error) {
    if (current() && context.mounted) showFailure(context, error);
  } finally {
    scope.dispose();
  }
}

String prettyContent(Object? value) =>
    const JsonEncoder.withIndent('  ').convert(value);

Future<void> openMessageFile(
  BuildContext context,
  BridgeViewModel model,
  SessionRef session,
  String path,
  int line,
) async {
  final snapshot = model.snapshot;
  if (snapshot == null || snapshot.session != session) return;
  final scope = SessionBusiness(model, snapshot);
  try {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            WorkspacePage(scope: scope, initialFile: path, initialLine: line),
      ),
    );
  } finally {
    scope.dispose();
  }
}
