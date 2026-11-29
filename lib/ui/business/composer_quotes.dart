import 'package:flutter/material.dart';

import 'common.dart';

class ComposerQuote extends StatefulWidget {
  const ComposerQuote({super.key, required this.quote, required this.remove});
  final Json quote;
  final VoidCallback? remove;
  @override
  State<ComposerQuote> createState() => _ComposerQuoteState();
}

class _ComposerQuoteState extends State<ComposerQuote> {
  bool expanded = false;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = textValue(widget.quote['text']);
    final title = [
      widget.quote['provider'],
      widget.quote['source'],
    ].where((part) => part is String && part.isNotEmpty).join(' · ');
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        border: Border(left: BorderSide(color: colors.primary, width: 3)),
        borderRadius: BorderRadius.circular(4),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: IntrinsicWidth(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Tooltip(
                    message: title,
                    child: Semantics(
                      expanded: expanded,
                      button: true,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() => expanded = !expanded),
                        child: Row(
                          children: [
                            Icon(
                              expanded
                                  ? Icons.arrow_drop_down
                                  : Icons.arrow_right,
                              size: 13,
                            ),
                            Expanded(
                              child: Text(
                                text.length > 160
                                    ? text.substring(0, 160)
                                    : text,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  height: 1.2,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (expanded)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 240),
                        child: SingleChildScrollView(
                          child: SelectableText(
                            text,
                            style: const TextStyle(fontSize: 12, height: 1.2),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: words(context, '移除引用', 'Remove quote'),
              child: SizedBox(
                width: 20,
                height: 22,
                child: IconButton(
                  onPressed: widget.remove,
                  style: IconButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(20, 22),
                    maximumSize: const Size(20, 22),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Text(
                    '×',
                    style: TextStyle(
                      fontSize: 18,
                      height: 1,
                      color: colors.onSurface,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
