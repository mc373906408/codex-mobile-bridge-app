import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

/// Native inline rendering with the reference's block margins. Lists use their
/// own item spacing instead of inheriting the gap between top-level paragraphs.
class BridgeMarkdown extends StatefulWidget {
  const BridgeMarkdown({
    super.key,
    required this.data,
    required this.styleSheet,
    required this.onTapLink,
    this.fitContent = false,
    this.builders = const {},
    this.blockSyntaxes = const [],
    this.inlineSyntaxes = const [],
    this.imageBuilder,
  });
  final String data;
  final bool fitContent;
  final MarkdownStyleSheet styleSheet;
  final MarkdownTapLinkCallback onTapLink;
  final Map<String, MarkdownElementBuilder> builders;
  final List<md.BlockSyntax> blockSyntaxes;
  final List<md.InlineSyntax> inlineSyntaxes;
  final MarkdownImageBuilder? imageBuilder;
  @override
  State<BridgeMarkdown> createState() => _BridgeMarkdownState();
}

class _BridgeMarkdownState extends State<BridgeMarkdown>
    implements MarkdownBuilderDelegate {
  final recognizers = <GestureRecognizer>[];

  void clearRecognizers() {
    for (final recognizer in recognizers) {
      recognizer.dispose();
    }
    recognizers.clear();
  }

  @override
  void dispose() {
    clearRecognizers();
    super.dispose();
  }

  @override
  GestureRecognizer createLink(String text, String? href, String title) {
    final recognizer = TapGestureRecognizer()
      ..onTap = () => widget.onTapLink(text, href, title);
    recognizers.add(recognizer);
    return recognizer;
  }

  @override
  TextSpan formatText(MarkdownStyleSheet styleSheet, String code) =>
      TextSpan(text: code, style: styleSheet.code);

  @override
  Widget build(BuildContext context) {
    clearRecognizers();
    final document = md.Document(
      blockSyntaxes: widget.blockSyntaxes,
      inlineSyntaxes: widget.inlineSyntaxes,
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    );
    final nodes = document.parseLines(
      widget.data.replaceAll('\r\n', '\n').split('\n'),
    );
    final p = widget.styleSheet.p ?? Theme.of(context).textTheme.bodyMedium!;
    TextStyle heading(double scale) => p.copyWith(
      fontSize: (p.fontSize ?? 14) * scale,
      fontWeight: FontWeight.w600,
      fontVariations: const [FontVariation('wght', 650)],
      height: 1.45,
      letterSpacing: 0,
    );
    final sheet = widget.styleSheet.copyWith(
      pPadding: EdgeInsets.zero,
      a: const TextStyle(
        color: Color(0xff0000ee),
        decoration: TextDecoration.underline,
      ),
      h1: heading(1.45),
      h2: heading(1.25),
      h3: heading(1.1),
      h4: heading(1),
      h5: heading(1),
      h6: heading(1),
      h1Padding: EdgeInsets.zero,
      h2Padding: EdgeInsets.zero,
      h3Padding: EdgeInsets.zero,
      h4Padding: EdgeInsets.zero,
      h5Padding: EdgeInsets.zero,
      h6Padding: EdgeInsets.zero,
      listIndent: 24,
      listBullet: p,
      listBulletPadding: EdgeInsets.zero,
      codeblockPadding: EdgeInsets.zero,
      codeblockDecoration: const BoxDecoration(),
    );
    final children = <Widget>[];
    var previousMargin = 0.0;
    for (final node in nodes) {
      final tag = node is md.Element ? node.tag : 'p';
      final heading = RegExp(r'^h[1-6]$').hasMatch(tag);
      final top = heading
          ? 24.0
          : tag == 'hr'
          ? 22.0
          : 0.0;
      final bottom = heading
          ? 12.0
          : tag == 'hr'
          ? 22.0
          : 14.0;
      if (children.isNotEmpty) {
        children.add(SizedBox(height: math.max(previousMargin, top)));
      }
      final builder = MarkdownBuilder(
        delegate: this,
        fitContent: widget.fitContent,
        selectable: false,
        styleSheet: sheet.copyWith(
          blockSpacing: tag == 'ul' || tag == 'ol' ? 5 : 14,
        ),
        imageDirectory: null,
        imageBuilder: widget.imageBuilder,
        checkboxBuilder: null,
        bulletBuilder: null,
        builders: widget.builders,
        paddingBuilders: const {},
        listItemCrossAxisAlignment: MarkdownListItemCrossAxisAlignment.baseline,
      );
      children.addAll(builder.build([node]));
      previousMargin = bottom;
    }
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: widget.fitContent
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.stretch,
      children: children,
    );
    // Reuse the transcript's selection region. Read-only EditableText reserves
    // cursor width and wraps an exactly fitting line before the web renderer.
    return SelectionContainer.maybeOf(context) == null
        ? SelectionArea(child: content)
        : content;
  }
}
