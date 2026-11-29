import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../design/bridge_theme.dart';
import 'appearance_settings.dart';
import 'common.dart';
import 'content_preview.dart';
import 'source_code_view.dart';

class MarkdownCodeBuilder extends MarkdownElementBuilder {
  MarkdownCodeBuilder({this.fontSize});
  final double? fontSize;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final language = (element.attributes['class'] ?? '')
        .replaceFirst('language-', '')
        .trim()
        .split(RegExp(r'\s'))
        .first;
    if (!element.textContent.contains('\n') && language.isEmpty) return null;
    if (language == 'mermaid') {
      return OutlinedButton.icon(
        icon: const Icon(Icons.account_tree_outlined),
        label: Text(words(context, '查看 Mermaid 图', 'View Mermaid diagram')),
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              appBar: BridgeNavigationBar(title: const Text('Mermaid')),
              body: IsolatedContentPreview(
                content: element.textContent,
                mermaid: true,
              ),
            ),
          ),
        ),
      );
    }
    return MarkdownCodeBlock(
      text: element.textContent,
      language: language,
      fontSize: fontSize ?? ChatAppearanceScope.of(context).codeSize,
    );
  }
}

class MarkdownCodeBlock extends StatefulWidget {
  const MarkdownCodeBlock({
    super.key,
    required this.text,
    required this.language,
    required this.fontSize,
  });
  final String text, language;
  final double fontSize;
  @override
  State<MarkdownCodeBlock> createState() => _MarkdownCodeBlockState();
}

class _MarkdownCodeBlockState extends State<MarkdownCodeBlock> {
  Timer? feedback;
  bool copied = false;
  @override
  void dispose() {
    feedback?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), dark = theme.brightness == Brightness.dark;
    final language = const {
      'python': ('Python', 'py'),
      'py': ('Python', 'py'),
      'py3': ('Python', 'py'),
      'python3': ('Python', 'py'),
      'javascript': ('JavaScript', 'js'),
      'js': ('JavaScript', 'js'),
      'mjs': ('JavaScript', 'js'),
      'cjs': ('JavaScript', 'js'),
      'typescript': ('TypeScript', 'ts'),
      'ts': ('TypeScript', 'ts'),
      'jsx': ('JSX', 'jsx'),
      'tsx': ('TSX', 'tsx'),
      'json': ('JSON', 'json'),
      'yaml': ('YAML', 'yml'),
      'yml': ('YAML', 'yml'),
      'toml': ('TOML', 'toml'),
      'markup': ('HTML', 'html'),
      'html': ('HTML', 'html'),
      'xml': ('HTML', 'html'),
      'svg': ('HTML', 'html'),
      'css': ('CSS', 'css'),
      'bash': ('Bash', 'sh'),
      'sh': ('Bash', 'sh'),
      'shell': ('Bash', 'sh'),
      'zsh': ('Bash', 'sh'),
      'powershell': ('PowerShell', 'ps1'),
      'ps1': ('PowerShell', 'ps1'),
      'batch': ('Batch', 'bat'),
      'bat': ('Batch', 'bat'),
      'cmd': ('Batch', 'bat'),
    }[widget.language.toLowerCase()];
    final text = widget.text.replaceFirst(RegExp(r'\r?\n$'), '');
    final document = SourceDocument(text);
    final style = TextStyle(
      fontFamily: 'PlexMono',
      fontSize: widget.fontSize,
      height: 1.65,
      letterSpacing: 0,
      color: theme.colorScheme.onSurface,
    );
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: dark ? const Color(0xff202228) : const Color(0xfff3f4f7),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 40, 14, 14),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SelectableText.rich(
                TextSpan(
                  style: style,
                  children: document.syntax(
                    'code.${language?.$2 ?? "txt"}',
                    dark,
                  ),
                ),
                contextMenuBuilder: (context, editable) =>
                    AdaptiveTextSelectionToolbar.buttonItems(
                      anchors: editable.contextMenuAnchors,
                      buttonItems: editable.contextMenuButtonItems
                          .map(
                            (item) => item.type != ContextMenuButtonType.copy
                                ? item
                                : ContextMenuButtonItem(
                                    type: item.type,
                                    label: item.label,
                                    onPressed: () {
                                      Clipboard.setData(
                                        ClipboardData(
                                          text: document.selection(
                                            editable.textEditingValue.selection,
                                          ),
                                        ),
                                      );
                                      editable.hideToolbar();
                                    },
                                  ),
                          )
                          .toList(),
                    ),
              ),
            ),
          ),
          Positioned(
            top: 4,
            left: 14,
            right: 5,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    language?.$1 ?? words(context, '纯文本', 'Plain text'),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: widget.text));
                    if (!mounted) return;
                    setState(() => copied = true);
                    feedback?.cancel();
                    feedback = Timer(const Duration(seconds: 2), () {
                      if (mounted) setState(() => copied = false);
                    });
                  },
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.primary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: TextStyle(
                      fontFamily: theme.textTheme.bodyMedium?.fontFamily,
                      fontSize: 12,
                      height: 1.4,
                      letterSpacing: 0,
                    ),
                  ),
                  child: Text(
                    copied
                        ? words(context, '已复制', 'Copied')
                        : words(context, '复制代码', 'Copy code'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
