import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:webview_flutter/webview_flutter.dart';

import '../../data/bridge_repository.dart';
import 'common.dart';

class VisualizationReference {
  const VisualizationReference(this.id, this.title);
  final String id;
  final String? title;
}

class VisualizationSyntax extends md.BlockSyntax {
  @override
  RegExp get pattern =>
      RegExp(r'^ {0,3}\uE200visualize\uE202([^\r\n]+)\uE201[\t ]*$');

  @override
  md.Node parse(md.BlockParser parser) {
    final line = parser.current.content;
    parser.advance();
    return md.Element.text('bridge-visualization', line.trimLeft());
  }

  static VisualizationReference? reference(String marker) {
    if (marker.length > 8192) return null;
    final match = VisualizationSyntax().pattern.firstMatch(marker);
    if (match == null) return null;
    final Json data;
    try {
      data = jsonObject(match[1]);
    } on FormatException {
      return null;
    }
    final path = data['path'], title = data['title'], mode = data['mode'];
    if (data.keys.any(
          (key) => !const {'path', 'title', 'mode'}.contains(key),
        ) ||
        path is! String ||
        path.length > 4096 ||
        !RegExp(r'^(?:/|[A-Za-z]:[/\\]|\\\\)').hasMatch(path) ||
        !RegExp(r'\.html?$', caseSensitive: false).hasMatch(path) ||
        path.codeUnits.any((unit) => unit < 32) ||
        title != null && (title is! String || title.length > 200) ||
        mode != null && mode != 'regular' && mode != 'wide') {
      return null;
    }
    return VisualizationReference(
      sha256.convert(utf8.encode('visualize:$path')).toString(),
      title as String?,
    );
  }
}

class VisualizationBuilder extends MarkdownElementBuilder {
  VisualizationBuilder(this.load);
  final Widget Function(VisualizationReference) load;

  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final reference = VisualizationSyntax.reference(element.textContent);
    return reference == null ? Text(element.textContent) : load(reference);
  }
}

const _cdn =
    'https://cdnjs.cloudflare.com https://esm.sh https://cdn.jsdelivr.net https://unpkg.com https://persistent.oaistatic.com/plugins/visualize/';
const _visualizationPolicy =
    "default-src 'none'; script-src 'unsafe-inline' $_cdn; "
    "style-src 'unsafe-inline' $_cdn https://fonts.googleapis.com https://fonts.bunny.net; "
    "font-src data: https://fonts.gstatic.com https://fonts.bunny.net; img-src data: blob:; "
    "media-src data: blob:; connect-src 'none'; object-src 'none'; worker-src 'none'; "
    "frame-src about: 'self'; base-uri 'none'; form-action 'none'";

String isolatedVisualizationHtml({
  required String content,
  required String styles,
  required String runtime,
  required String instance,
  required String theme,
  required Object? state,
}) {
  const escape = HtmlEscape(HtmlEscapeMode.attribute);
  String js(Object? value) => jsonEncode(value).replaceAll('<', r'\u003c');
  final config = js({
    'instance': instance,
    'sourceOrigin': 'null',
    'targetOrigin': '*',
    'theme': theme,
    'state': state,
  });
  final child =
      '<!doctype html><html><head><meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '<meta http-equiv="Content-Security-Policy" content="${escape.convert(_visualizationPolicy.replaceFirst("frame-src about: 'self'", "frame-src 'none'"))}">'
      '<meta name="referrer" content="no-referrer"><style>$styles</style></head><body>'
      '<script>window.__bridgeVisualization=$config;${runtime.replaceAll('</script', r'<\/script')}</script>'
      '<main id="bridge-visualize-root">$content</main></body></html>';
  return '''<!doctype html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="${escape.convert(_visualizationPolicy)}">
<meta name="referrer" content="no-referrer"><meta name="viewport" content="width=device-width,initial-scale=1">
<style>html,body,iframe{border:0;margin:0;width:100%;height:100%;background:transparent}</style></head><body>
<iframe sandbox="allow-scripts" referrerpolicy="no-referrer" allow="camera 'none'; microphone 'none'; geolocation 'none'; clipboard-read 'none'; clipboard-write 'none'"></iframe>
<script>(()=>{
  const frame=document.querySelector('iframe'), instance=${js(instance)};
  let mounted=false, height=300, prompt=null, state=null, escape=false;
  const post=(value)=>frame.contentWindow.postMessage({instance,...value},'*');
  window.addEventListener('message',event=>{
    const value=event.data;
    if(event.source!==frame.contentWindow||event.origin!=='null'||value?.instance!==instance)return;
    if(value.type==='bridge-visualize-mounted')mounted=true;
    else if(value.type==='bridge-visualize-escape')escape=true;
    else if(value.type==='bridge-visualize-resize'&&Number.isFinite(value.height))height=Math.max(80,Math.min(12000,Math.ceil(value.height)));
    else if(value.type==='bridge-visualize-followup'&&typeof value.prompt==='string'&&value.prompt.trim()&&value.prompt.length<=10000)prompt=value.prompt;
    else if(value.type==='bridge-visualize-state'&&Number.isSafeInteger(value.requestId)&&value.state&&typeof value.state==='object'&&!Array.isArray(value.state)){
      const valid=new TextEncoder().encode(JSON.stringify(value.state)).length<=16384;
      if(valid)state=value.state;
      post({type:'bridge-visualize-state-result',requestId:value.requestId,ok:valid});
    }
  });
  Object.defineProperty(window,'bridgeVisualization',{value:Object.freeze({
    drain:()=>{const result=JSON.stringify({mounted,height,prompt,state,escape});state=null;escape=false;return result;},
    clear:()=>{prompt=null;},
    theme:theme=>post({type:'bridge-visualize-theme',theme})
  })});
  frame.srcdoc=${js(child)};
})();</script></body></html>''';
}

class VisualizationCard extends StatefulWidget {
  const VisualizationCard({
    super.key,
    required this.model,
    required this.snapshot,
    required this.messageId,
    required this.reference,
    required this.onPrompt,
  });

  final BridgeViewModel model;
  final SessionSnapshot snapshot;
  final String messageId;
  final VisualizationReference reference;
  final ValueChanged<String>? onPrompt;

  @override
  State<VisualizationCard> createState() => _VisualizationCardState();
}

class _VisualizationCardState extends State<VisualizationCard> {
  late final _scope = SessionBusiness(widget.model, widget.snapshot);
  late final int _selection = widget.model.selectionGeneration;
  final _webKey = GlobalKey();
  WebViewController? _controller;
  Timer? _timer;
  Object? _error;
  bool _ready = false,
      _full = false,
      _loading = false,
      _reading = false,
      _visible = true;
  DateTime? _started;
  double _height = 300;
  String? _prompt, _stateKey, _theme;
  bool _autoOpened = false;

  bool get _current =>
      mounted &&
      _scope.current &&
      widget.model.selected == _scope.session &&
      widget.model.snapshot?.accountIdentity ==
          widget.snapshot.accountIdentity &&
      widget.model.selectionGeneration == _selection;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    if (_visible && !_autoOpened) {
      _autoOpened = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_current) unawaited(_open());
      });
    }
    final theme = Theme.of(context).brightness.name;
    if (theme != _theme) {
      _theme = theme;
      final controller = _controller;
      if (controller != null) unawaited(_setTheme(controller, theme));
    }
  }

  Future<void> _setTheme(WebViewController controller, String theme) async {
    try {
      await controller.runJavaScript(
        'window.bridgeVisualization?.theme(${jsonEncode(theme)})',
      );
    } on PlatformException {
      return;
    }
  }

  Future<void> _open() async {
    if (!_current || _loading) return;
    _timer?.cancel();
    setState(() {
      _error = null;
      _loading = true;
      _ready = false;
    });
    try {
      final data = await _scope.read(SessionResource.visualization, {
        'id': widget.reference.id,
      });
      if (!_current) return;
      final text = data['text'], revision = data['revision'];
      if (text is! String ||
          utf8.encode(text).length > 1024 * 1024 ||
          revision is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(revision)) {
        throw StateError('Invalid visualization');
      }
      final assets = await Future.wait([
        rootBundle.loadString('assets/preview/visualize/visualize-runtime.css'),
        rootBundle.loadString('assets/preview/visualize/visualize-runtime.js'),
      ]);
      if (!_current) return;
      final cookieFree = WebViewController(
        onPermissionRequest: (request) => request.deny(),
      );
      await cookieFree.setJavaScriptMode(JavaScriptMode.unrestricted);
      await cookieFree.setBackgroundColor(Colors.transparent);
      await cookieFree.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) =>
              const {'about:blank', 'about:srcdoc'}.contains(request.url)
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
        ),
      );
      final secure = Random.secure();
      final instance = base64UrlEncode(
        List.generate(24, (_) => secure.nextInt(256)),
      );
      final key = jsonEncode([
        widget.model.viewKey(widget.snapshot),
        widget.messageId,
        widget.reference.id,
        revision,
      ]);
      final saved = jsonObject(
        widget.model.presentation['visualizationState'],
      )[key];
      await cookieFree.loadHtmlString(
        isolatedVisualizationHtml(
          content: text,
          styles: assets[0],
          runtime: assets[1],
          instance: instance,
          theme: _theme ?? 'light',
          state: saved,
        ),
      );
      if (!_current) return;
      _stateKey = key;
      _started = DateTime.now();
      setState(() => _controller = cookieFree);
      _timer = Timer.periodic(
        const Duration(milliseconds: 400),
        (_) => _read(),
      );
    } catch (error) {
      if (_current) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _read() async {
    if (!_current || !_visible && !_full || _reading) return;
    final controller = _controller;
    if (controller == null) return;
    _reading = true;
    try {
      final result = await controller.runJavaScriptReturningResult(
        'window.bridgeVisualization?.drain() ?? "{}"',
      );
      if (!_current || controller != _controller) return;
      final decoded = result is String && result.startsWith('"')
          ? jsonDecode(result)
          : result;
      final data = jsonObject(decoded);
      if (data['escape'] == true && _full) _closeFull();
      final height = data['height'],
          prompt = data['prompt'],
          state = data['state'];
      if (state is Map &&
          utf8.encode(jsonEncode(state)).length <= 16384 &&
          _stateKey != null) {
        widget.model.rememberView(
          'visualizationState',
          _stateKey!,
          state,
          maxEntries: 99,
        );
      }
      final nextHeight = height is num && height.isFinite
          ? height.toDouble().clamp(80.0, 12000.0)
          : _height;
      final nextPrompt =
          prompt is String && prompt.trim().isNotEmpty && prompt.length <= 10000
          ? prompt
          : null;
      final ready = data['mounted'] == true;
      if (ready != _ready || nextHeight != _height || nextPrompt != _prompt) {
        setState(() {
          _height = nextHeight;
          _prompt = nextPrompt;
          _ready = ready;
        });
      }
    } on PlatformException catch (_) {
      return;
    } on FormatException catch (_) {
      return;
    } finally {
      _reading = false;
      if (_current &&
          !_ready &&
          _started != null &&
          DateTime.now().difference(_started!) > const Duration(seconds: 15)) {
        _timer?.cancel();
        setState(() {
          _controller = null;
          _error = StateError('Visualization did not load');
        });
      }
    }
  }

  void _fullscreen() {
    if (!_current || !_ready || _full) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _full = true);
  }

  Future<void> _insertPrompt() async {
    final prompt = _prompt, callback = widget.onPrompt;
    if (!_current ||
        prompt == null ||
        callback == null ||
        !widget.model.draftEditable ||
        widget.model.busy) {
      return;
    }
    try {
      await _scope.verify();
      if (!_current || !widget.model.draftEditable || widget.model.busy) return;
      callback(prompt);
      await _controller?.runJavaScript('window.bridgeVisualization?.clear()');
      if (!_current) return;
      setState(() {
        _prompt = null;
        _full = false;
      });
    } catch (error) {
      if (mounted) showFailure(context, error);
    }
  }

  @override
  void dispose() {
    _scope.dispose();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title =
        widget.reference.title ??
        words(context, '交互图表', 'Interactive visualization');
    final controller = _controller;
    return OverlayPortal(
      overlayLocation: OverlayChildLocation.rootOverlay,
      controller: _overlay,
      overlayChildBuilder: (context) => Positioned.fill(
        child: Material(
          color: Theme.of(context).scaffoldBackgroundColor,
          child: SafeArea(
            child: Column(
              children: [
                ListTile(
                  title: Text(title),
                  trailing: CloseButton(onPressed: _closeFull),
                ),
                if (controller != null)
                  Expanded(
                    child: WebViewWidget(key: _webKey, controller: controller),
                  ),
                if (_prompt != null) _followUp(context),
              ],
            ),
          ),
        ),
      ),
      child: PopScope(
        canPop: !_full,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && _full) _closeFull();
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (!_ready)
                  TextButton(
                    onPressed: _loading || controller != null ? null : _open,
                    child: Text(
                      _error != null
                          ? words(context, '重试', 'Retry')
                          : words(context, '加载', 'Load'),
                    ),
                  ),
                TextButton(
                  onPressed: _ready && !_full
                      ? () {
                          _fullscreen();
                          if (_full) _overlay.show();
                        }
                      : null,
                  child: Text(words(context, '全屏查看', 'Full screen')),
                ),
              ],
            ),
            if (_loading || controller != null && !_ready)
              const LinearProgressIndicator(),
            if (_error != null) Text(businessError(context, _error)),
            if (controller != null && !_full)
              SizedBox(
                height: _height,
                child: WebViewWidget(key: _webKey, controller: controller),
              ),
            if (!_full && _prompt != null) _followUp(context),
          ],
        ),
      ),
    );
  }

  final _overlay = OverlayPortalController();

  void _closeFull() {
    _overlay.hide();
    setState(() => _full = false);
  }

  Widget _followUp(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(_prompt ?? '', maxLines: 6, overflow: TextOverflow.ellipsis),
      TextButton(
        onPressed: widget.onPrompt == null
            ? null
            : () async {
                await _insertPrompt();
                if (mounted && !_full) _overlay.hide();
              },
        child: Text(words(context, '放入输入框', 'Add to message')),
      ),
    ],
  );
}
