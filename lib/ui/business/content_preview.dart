import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'common.dart';
import 'workspace_preview.dart';
import 'source_code_view.dart';
import 'markdown_links.dart';
import 'markdown_code_block.dart';
import 'bridge_markdown.dart';

String isolatedPreviewHtml(
  String content, {
  String? renderer,
  String nonce = '',
  double zoom = 1,
}) {
  const escape = HtmlEscape(HtmlEscapeMode.attribute);
  if (renderer == null && utf8.encode(content).length > 512 * 1024) {
    throw StateError('HTML preview exceeds the text size limit');
  }
  final script = renderer == null ? "'unsafe-inline'" : "'nonce-$nonce'";
  final policy =
      "default-src 'none'; script-src $script; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; media-src data:; object-src 'none'; worker-src 'none'; frame-src about: 'self'; base-uri 'none'; form-action 'none'";
  const childPolicy =
      "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; connect-src 'none'; frame-src 'none'; object-src 'none'; worker-src 'none'; base-uri 'none'; form-action 'none'";
  final guard =
      '<meta http-equiv="Content-Security-Policy" content="${escape.convert(childPolicy)}"><meta name="referrer" content="no-referrer">';
  final doctype = RegExp(
    r'^\s*<!doctype[^>]*>',
    caseSensitive: false,
  ).firstMatch(content);
  final source = doctype == null
      ? '$guard$content'
      : '${doctype[0]}$guard${content.substring(doctype.end)}';
  final body = renderer == null
      ? '<iframe id="bridge-html-frame" sandbox="allow-scripts" referrerpolicy="no-referrer" allow="camera \'none\'; microphone \'none\'; geolocation \'none\'; clipboard-read \'none\'; clipboard-write \'none\'" style="display:block;border:0;background:#fff;width:100%;height:100%;min-height:300px;zoom:${zoom.clamp(6 / 14, 24 / 14)}" srcdoc="${escape.convert(source)}"></iframe>'
      : '<pre class="mermaid">${escape.convert(content)}</pre><script nonce="$nonce">${renderer.replaceAll('</script', r'<\/script')}</script><script nonce="$nonce">mermaid.initialize({startOnLoad:true,securityLevel:"strict",maxTextSize:200000,flowchart:{htmlLabels:false},secure:["securityLevel","startOnLoad","maxTextSize"]});</script>';
  return '<!doctype html><html><head><meta http-equiv="Content-Security-Policy" content="${escape.convert(policy)}"><meta name="referrer" content="no-referrer"><meta name="viewport" content="width=device-width,initial-scale=1"><style>html,body{height:100%;margin:0;padding:${renderer == null ? 0 : 8}px;font-family:system-ui;box-sizing:border-box}svg{max-width:100%;height:auto}</style></head><body>$body</body></html>';
}

class IsolatedContentPreview extends StatefulWidget {
  const IsolatedContentPreview({
    super.key,
    required this.content,
    this.mermaid = false,
    this.zoom = 1,
  });
  final String content;
  final bool mermaid;
  final double zoom;
  @override
  State<IsolatedContentPreview> createState() => IsolatedContentPreviewState();
}

class IsolatedContentPreviewState extends State<IsolatedContentPreview> {
  WebViewController? controller;
  Object? error;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(covariant IsolatedContentPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.content != widget.content ||
        oldWidget.mermaid != widget.mermaid) {
      load();
    } else if (!widget.mermaid && oldWidget.zoom != widget.zoom) {
      applyZoom();
    }
  }

  Future<void> applyZoom() async {
    try {
      await controller?.runJavaScript(
        '{const frame=document.getElementById("bridge-html-frame");if(frame)frame.style.zoom=${widget.zoom.clamp(6 / 14, 24 / 14)};}',
      );
    } catch (failure) {
      if (mounted) setState(() => error = failure);
    }
  }

  Future<void> load() async {
    final ticket = ++generation;
    controller = null;
    error = null;
    try {
      final renderer = widget.mermaid
          ? await rootBundle.loadString('assets/preview/mermaid/mermaid.min.js')
          : null;
      final nonce = base64UrlEncode(
        List.generate(24, (_) => Random.secure().nextInt(256)),
      );
      final next = WebViewController(
        onPermissionRequest: (request) => request.deny(),
      );
      await next.setJavaScriptMode(JavaScriptMode.unrestricted);
      await next.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) =>
              const {'about:blank', 'about:srcdoc'}.contains(request.url)
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
          onPageFinished: (_) {
            if (mounted && ticket == generation && !widget.mermaid) applyZoom();
          },
        ),
      );
      await next.loadHtmlString(
        isolatedPreviewHtml(
          widget.content,
          renderer: renderer,
          nonce: nonce,
          zoom: widget.zoom,
        ),
      );
      if (mounted && ticket == generation) {
        setState(() => controller = next);
        if (!widget.mermaid) await applyZoom();
      }
    } catch (e) {
      if (mounted && ticket == generation) setState(() => error = e);
    }
  }

  @override
  Widget build(BuildContext context) => controller == null
      ? BusinessLoading(error: error, retry: load)
      : WebViewWidget(controller: controller!);
}

class SourcePreviewPage extends StatefulWidget {
  const SourcePreviewPage({
    super.key,
    required this.title,
    required this.text,
    this.line = 1,
    this.onReference,
    this.scope,
    this.size,
    this.download,
  });
  final String title, text;
  final int line;
  final int? size;
  final SessionBusiness? scope;
  final Future<void> Function()? download;
  final void Function(int line)? onReference;
  @override
  State<SourcePreviewPage> createState() => _SourcePreviewPageState();
}

class _SourcePreviewPageState extends State<SourcePreviewPage> {
  final scroll = ScrollController(), horizontal = ScrollController();
  final readingScroll = ScrollController();
  bool rendered = true, wrapped = false;
  String get extension => widget.title.split('.').last.toLowerCase();
  bool get markdown => const {'md', 'markdown'}.contains(extension);
  int selectedLine = 1, localFont = 14;
  double get font =>
      (widget.scope?.model.presentation['fileFontSize'] as num?)
          ?.toDouble()
          .clamp(6.0, 24.0)
          .toDouble() ??
      localFont.toDouble();
  double get rowHeight => MediaQuery.textScalerOf(context).scale(font) * 1.65;
  @override
  void initState() {
    super.initState();
    selectedLine = widget.line;
    rendered =
        widget.line <= 1 &&
        (!markdown ||
            widget.scope?.model.presentation['fileMarkdownMode'] != 'source');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) jumpToLine(selectedLine);
    });
  }

  void jumpToLine(int line) {
    if (scroll.hasClients) {
      scroll.jumpTo(
        ((line - 1) * rowHeight).clamp(0.0, scroll.position.maxScrollExtent),
      );
    }
  }

  @override
  void dispose() {
    scroll.dispose();
    horizontal.dispose();
    readingScroll.dispose();
    super.dispose();
  }

  void changeFont(int size) {
    final anchor = scroll.hasClients ? scroll.offset / rowHeight : 0.0;
    setState(() {
      localFont = size;
      widget.scope?.model.setPresentation('fileFontSize', size);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasClients) {
        scroll.jumpTo(
          (anchor * rowHeight).clamp(0.0, scroll.position.maxScrollExtent),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) => widget.scope == null
      ? content(context)
      : ListenableBuilder(
          listenable: widget.scope!.model,
          builder: (context, _) => content(context),
        );

  Widget content(BuildContext context) {
    final rich = [
      'md',
      'markdown',
      'html',
      'htm',
      'mmd',
      'mermaid',
    ].contains(extension);
    final html = ['html', 'htm'].contains(extension);
    final colors = Theme.of(context).colorScheme;
    Widget body;
    if (rendered && ['html', 'htm', 'mmd', 'mermaid'].contains(extension)) {
      body = IsolatedContentPreview(
        content: widget.text,
        zoom: font / 14,
        mermaid: ['mmd', 'mermaid'].contains(extension),
      );
    } else if (markdown) {
      final reading = BridgeMarkdown(
        data: widget.text,
        builders: {'code': MarkdownCodeBuilder(fontSize: font)},
        styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
          p: TextStyle(
            fontSize: font,
            height: 1.2,
            fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
            color: colors.onSurface,
            letterSpacing: 0,
          ),
          h1: TextStyle(
            fontSize: font * 1.45,
            fontWeight: FontWeight.w600,
            height: 1.45,
          ),
          h2: TextStyle(
            fontSize: font * 1.25,
            fontWeight: FontWeight.w600,
            height: 1.45,
          ),
          h3: TextStyle(
            fontSize: font * 1.1,
            fontWeight: FontWeight.w600,
            height: 1.45,
          ),
          blockSpacing: 14,
          listIndent: 24,
          code: TextStyle(
            fontSize: font * .9,
            fontFamily: 'PlexMono',
            backgroundColor: colors.surfaceContainerLow,
          ),
          blockquoteDecoration: BoxDecoration(
            border: Border(
              left: BorderSide(color: colors.outlineVariant, width: 3),
            ),
          ),
        ),
        imageBuilder: (uri, title, alt) =>
            markdownImageLink(context, uri, title, alt),
        onTapLink: (_, href, _) {
          if (href != null) openMarkdownLink(context, href);
        },
      );
      body = IndexedStack(
        index: rendered ? 0 : 1,
        children: [
          SingleChildScrollView(controller: readingScroll, child: reading),
          source(context, extension),
        ],
      );
    } else {
      body = source(context, extension);
    }
    final family = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    return WorkspacePreview(
      path: widget.title,
      name: widget.title.replaceAll('\\', '/').split('/').last,
      size: widget.size ?? utf8.encode(widget.text).length,
      model: widget.scope?.model,
      download: widget.download,
      fontSize: font,
      changeFont: changeFont,
      zoom: rendered && html,
      copy: rich && rendered && !markdown ? null : widget.text,
      modes: rich
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: colors.outlineVariant),
                ),
              ),
              child: Row(
                spacing: 4,
                children: [
                  for (final mode in [true, false])
                    TextButton(
                      onPressed: () {
                        setState(() => rendered = mode);
                        if (markdown) {
                          widget.scope?.model.setPresentation(
                            'fileMarkdownMode',
                            mode ? 'reading' : 'source',
                          );
                        }
                      },
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        backgroundColor: rendered == mode
                            ? colors.surfaceContainerLow
                            : Colors.transparent,
                        foregroundColor: rendered == mode
                            ? colors.onSurface
                            : colors.onSurfaceVariant,
                        textStyle: TextStyle(
                          fontFamily: family,
                          fontSize: 12,
                          height: 14 / 12,
                          letterSpacing: 0,
                        ),
                      ),
                      child: Text(
                        words(
                          context,
                          mode ? (markdown ? '阅读' : '预览') : '源代码',
                          mode
                              ? (markdown ? 'Reading' : 'Preview')
                              : 'Source code',
                        ),
                      ),
                    ),
                ],
              ),
            )
          : null,
      child: Padding(
        padding: EdgeInsets.all(
          MediaQuery.sizeOf(context).width <= 720 ? 12 : 20,
        ),
        child: body,
      ),
    );
  }

  Widget source(BuildContext context, String extension) => SourceCodeView(
    text: widget.text,
    path: widget.title,
    style: TextStyle(
      fontFamily: 'PlexMono',
      fontFamilyFallback: [
        Theme.of(context).textTheme.bodyMedium?.fontFamily ?? '.SF UI Text',
        'Arial',
      ],
      fontSize: font,
      height: 1.65,
      letterSpacing: 0,
    ),
    scroll: scroll,
    horizontal: horizontal,
    wrapped: wrapped,
    toggleWrap: () => setState(() => wrapped = !wrapped),
    line: widget.line > 1 ? selectedLine : null,
    onReference: widget.onReference,
  );
}
