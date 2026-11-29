import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'common.dart';
import 'source_syntax.dart';

/// One selection surface, with display offsets mapped back to the original file.
class SourceDocument {
  SourceDocument(this.original) {
    final output = StringBuffer();
    var column = 0;
    offsets.add(0);
    displayOffsets.add(0);
    for (var index = 0; index < original.length; index++) {
      final unit = original.codeUnitAt(index);
      if (unit == 13 || unit == 10) {
        if (unit == 13 &&
            index + 1 < original.length &&
            original.codeUnitAt(index + 1) == 10) {
          displayOffsets.add(output.length);
          index++;
        }
        output.write('\n');
        offsets.add(index + 1);
        column = 0;
      } else if (unit == 9) {
        final count = 4 - column % 4;
        for (var space = 1; space <= count; space++) {
          output.write(' ');
          offsets.add(space * 2 < count ? index : index + 1);
        }
        column += count;
      } else {
        output.writeCharCode(unit);
        offsets.add(index + 1);
        column++;
      }
      displayOffsets.add(output.length);
    }
    text = output.toString();
  }

  final String original;
  late final String text;
  final offsets = <int>[];
  final displayOffsets = <int>[];

  String selection(TextSelection selection) => original.substring(
    offsets[selection.start.clamp(0, text.length)],
    offsets[selection.end.clamp(0, text.length)],
  );

  List<TextSpan> syntax(String path, bool dark) {
    final extension = path.toLowerCase().split('.').last;
    final language = const {
      'py': 'python',
      'pyw': 'python',
      'js': 'javascript',
      'mjs': 'javascript',
      'cjs': 'javascript',
      'jsx': 'jsx',
      'ts': 'typescript',
      'mts': 'typescript',
      'cts': 'typescript',
      'tsx': 'tsx',
      'json': 'json',
      'jsonc': 'json',
      'yaml': 'yaml',
      'yml': 'yaml',
      'toml': 'toml',
      'html': 'markup',
      'htm': 'markup',
      'xml': 'markup',
      'svg': 'markup',
      'css': 'css',
      'sh': 'bash',
      'bash': 'bash',
      'zsh': 'bash',
      'ps1': 'powershell',
      'psm1': 'powershell',
      'cmd': 'batch',
      'bat': 'batch',
    }[extension];
    Color color(int light, int night) => Color(dark ? night : light);
    // CSS order matters when a Prism token has multiple aliases. A nested
    // element inherits its parent's color unless its own class overrides it.
    final rules = <(Set<String>, Color)>[
      ({'comment', 'prolog', 'doctype'}, color(0xff687787, 0xff9aa9ba)),
      ({'punctuation'}, color(0xff667081, 0xffb5c0ce)),
      ({'keyword', 'tag', 'atrule'}, color(0xff8a42aa, 0xffd7a6f7)),
      ({'string', 'attr-value', 'char'}, color(0xff176d50, 0xff8fdfb7)),
      ({'number', 'boolean', 'constant'}, color(0xffad5317, 0xfff0b380)),
      ({'function', 'class-name'}, color(0xff1c65a0, 0xff8bc8ff)),
      ({'operator', 'entity', 'url'}, color(0xff8b4b80, 0xffe7a5d4)),
      ({'property', 'attr-name', 'selector'}, color(0xff1b6691, 0xff8fd3e8)),
    ];
    var offset = 0;
    return sourceSyntax(original, language).map((part) {
      Color? foreground;
      for (final classes in part.classes) {
        for (final rule in rules) {
          if (classes.any(rule.$1.contains)) foreground = rule.$2;
        }
      }
      final start = displayOffsets[offset];
      offset += part.text.length;
      return TextSpan(
        text: text.substring(start, displayOffsets[offset]),
        style: foreground == null ? null : TextStyle(color: foreground),
      );
    }).toList();
  }
}

class SourceCodeView extends StatefulWidget {
  const SourceCodeView({
    super.key,
    required this.text,
    required this.path,
    required this.style,
    required this.scroll,
    required this.horizontal,
    required this.wrapped,
    required this.toggleWrap,
    this.line,
    this.onReference,
  });
  final String text, path;
  final TextStyle style;
  final ScrollController scroll, horizontal;
  final bool wrapped;
  final VoidCallback toggleWrap;
  final int? line;
  final void Function(int)? onReference;

  @override
  State<SourceCodeView> createState() => _SourceCodeViewState();
}

class _SourceCodeViewState extends State<SourceCodeView> {
  late SourceDocument document;
  List<TextSpan>? spans;
  Brightness? brightness;
  TextSelection selection = const TextSelection.collapsed(offset: 0);
  @override
  void initState() {
    super.initState();
    document = SourceDocument(widget.text);
  }

  @override
  void didUpdateWidget(covariant SourceCodeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text || oldWidget.path != widget.path) {
      document = SourceDocument(widget.text);
      spans = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scaler = MediaQuery.textScalerOf(context);
    if (brightness != theme.brightness || spans == null) {
      brightness = theme.brightness;
      spans = document.syntax(widget.path, brightness == Brightness.dark);
    }
    final style = widget.style.copyWith(color: theme.colorScheme.onSurface);
    final strut = StrutStyle.fromTextStyle(style, forceStrutHeight: true);
    final span = TextSpan(style: style, children: spans);
    final lines = document.text.split('\n');
    final background = brightness == Brightness.dark
        ? const Color(0xff202228)
        : const Color(0xfff3f4f7);
    return LayoutBuilder(
      builder: (context, bounds) {
        final gutter = lines.length > 10000
            ? 0.0
            : scaler.scale(style.fontSize!) * 3.5;
        final available = max(1.0, bounds.maxWidth - gutter - 24);
        final painter = TextPainter(
          text: span,
          textDirection: TextDirection.ltr,
          textScaler: scaler,
          strutStyle: strut,
        )..layout(maxWidth: widget.wrapped ? available : double.infinity);
        final width = widget.wrapped
            ? available
            : max(available, painter.maxIntrinsicWidth.ceilToDouble() + 4);
        final height = painter.height;
        final rowHeight = scaler.scale(style.fontSize!) * style.height!;
        final heights = <double>[];
        if (gutter > 0) {
          if (!widget.wrapped) {
            heights.addAll(List.filled(lines.length, rowHeight));
          } else {
            for (final line in lines) {
              painter.text = TextSpan(
                text: line.isEmpty ? ' ' : line,
                style: style,
              );
              painter.layout(maxWidth: available);
              heights.add(painter.height);
            }
          }
        }
        painter.dispose();
        final code = SizedBox(
          width: width + 24,
          height: height,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Stack(
              children: [
                if (widget.line case final line?
                    when line >= 1 && line <= heights.length)
                  Positioned(
                    top: heights
                        .take(line - 1)
                        .fold<double>(0.0, (a, b) => a + b),
                    left: 0,
                    right: 0,
                    height: heights[line - 1],
                    child: ColoredBox(
                      color: theme.colorScheme.primary.withValues(alpha: .18),
                    ),
                  ),
                CallbackShortcuts(
                  bindings: {
                    const SingleActivator(
                      LogicalKeyboardKey.keyC,
                      control: true,
                    ): copySelection,
                    const SingleActivator(LogicalKeyboardKey.keyC, meta: true):
                        copySelection,
                  },
                  child: SelectableText.rich(
                    span,
                    key: const Key('source-selection'),
                    strutStyle: strut,
                    textScaler: scaler,
                    scrollPhysics: const NeverScrollableScrollPhysics(),
                    onSelectionChanged: (value, _) => selection = value,
                    contextMenuBuilder: (context, editable) =>
                        AdaptiveTextSelectionToolbar.buttonItems(
                          anchors: editable.contextMenuAnchors,
                          buttonItems: editable.contextMenuButtonItems.map((
                            item,
                          ) {
                            if (item.type != ContextMenuButtonType.copy) {
                              return item;
                            }
                            return ContextMenuButtonItem(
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
                            );
                          }).toList(),
                        ),
                  ),
                ),
              ],
            ),
          ),
        );
        return Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: min(bounds.maxHeight, height + rowHeight + 36),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: TextButton(
                        onPressed: widget.toggleWrap,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: style,
                          foregroundColor: theme.colorScheme.primary,
                        ),
                        child: Text(
                          words(
                            context,
                            widget.wrapped ? '原始行宽' : '自动换行',
                            widget.wrapped
                                ? 'Original line width'
                                : 'Wrap lines',
                          ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      controller: widget.scroll,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (gutter > 0)
                            SizedBox(
                              width: gutter,
                              child: Column(
                                children: [
                                  for (var i = 0; i < heights.length; i++)
                                    GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onLongPress: widget.onReference == null
                                          ? null
                                          : () async {
                                              final action = await chooseValue(
                                                context,
                                                '${widget.path}:${i + 1}',
                                                {
                                                  'reference': words(
                                                    context,
                                                    '引用到草稿',
                                                    'Reference in draft',
                                                  ),
                                                },
                                              );
                                              if (mounted &&
                                                  action == 'reference') {
                                                widget.onReference!(i + 1);
                                              }
                                            },
                                      child: Container(
                                        height: heights[i],
                                        width: gutter,
                                        padding: const EdgeInsets.only(
                                          left: 8,
                                          right: 10,
                                        ),
                                        decoration: BoxDecoration(
                                          color: widget.line == i + 1
                                              ? theme.colorScheme.primary
                                                    .withValues(alpha: .18)
                                              : null,
                                          border: Border(
                                            right: BorderSide(
                                              color: theme
                                                  .colorScheme
                                                  .outlineVariant,
                                            ),
                                          ),
                                        ),
                                        child: ExcludeSemantics(
                                          child: Text(
                                            '${i + 1}',
                                            textAlign: TextAlign.right,
                                            style: style.copyWith(
                                              color: theme
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                            strutStyle: strut,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          Expanded(
                            child: widget.wrapped
                                ? code
                                : SingleChildScrollView(
                                    controller: widget.horizontal,
                                    scrollDirection: Axis.horizontal,
                                    child: code,
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void copySelection() {
    if (selection.isValid && !selection.isCollapsed) {
      Clipboard.setData(ClipboardData(text: document.selection(selection)));
    }
  }
}
