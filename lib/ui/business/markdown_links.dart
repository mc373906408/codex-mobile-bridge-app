import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'common.dart';

Uri? markdownWebLink(String? target) {
  final uri = target == null ? null : Uri.tryParse(target);
  return uri != null &&
          const {'http', 'https'}.contains(uri.scheme.toLowerCase()) &&
          uri.host.isNotEmpty
      ? uri
      : null;
}

Future<void> openMarkdownLink(BuildContext context, String target) async {
  final uri = markdownWebLink(target);
  if (uri == null) return;
  final confirmed = await showAdaptiveDialog<bool>(
    context: context,
    builder: (context) => AlertDialog.adaptive(
      title: Text(
        words(context, '在浏览器打开外部链接？', 'Open external link in browser?'),
      ),
      content: Text(uri.host),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(words(context, '取消', 'Cancel')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(words(context, '打开', 'Open')),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;
  var opened = false;
  try {
    opened =
        await const MethodChannel('dev.waken.bridge_mobile/links')
            .invokeMethod<bool>('open', {'url': uri.toString()}) ==
        true;
  } on PlatformException {
    /* Present the same recoverable fallback below. */
  } on MissingPluginException {
    /* Desktop widget tests have no platform opener. */
  }
  if (opened || !context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(words(context, '无法打开链接', 'Unable to open link')),
      content: SelectableText(target),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(words(context, '关闭', 'Close')),
        ),
        TextButton(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: target));
            Navigator.pop(context);
          },
          child: Text(words(context, '复制链接', 'Copy link')),
        ),
      ],
    ),
  );
}

Widget markdownImageLink(
  BuildContext context,
  Uri uri,
  String? title,
  String? alt,
) {
  final label = alt?.isNotEmpty == true ? alt! : words(context, '图片', 'Image');
  if (markdownWebLink(uri.toString()) == null) return Text(label);
  return Semantics(
    link: true,
    child: GestureDetector(
      onTap: () => openMarkdownLink(context, uri.toString()),
      child: Text(
        label,
        style: TextStyle(
          color: Theme.of(context).colorScheme.primary,
          decoration: TextDecoration.underline,
        ),
      ),
    ),
  );
}
