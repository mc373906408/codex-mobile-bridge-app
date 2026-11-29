import 'dart:convert';
import 'dart:io';

import 'package:bridge_mobile/ui/business/appearance_settings.dart';
import 'package:bridge_mobile/ui/business/message_content.dart';
import 'package:bridge_mobile/ui/design/shared_typography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webview_flutter/webview_flutter.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('iOS fixed reference typography under system text sizes', (
    tester,
  ) async {
    const source = String.fromEnvironment('PARITY_REFERENCE_CSS_GZIP_BASE64');
    expect(
      source,
      isNotEmpty,
      reason: 'Load the CSS from the pinned reference checkout.',
    );
    final css = utf8.decode(gzip.decode(base64Decode(source)));
    Map<String, dynamic>? metrics;
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'Metrics',
        onMessageReceived: (event) {
          metrics = jsonDecode(event.message) as Map<String, dynamic>;
        },
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) async {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            await controllerMetrics();
          },
        ),
      );
    probeController = controller;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: WebViewWidget(controller: controller)),
      ),
    );
    await controller.loadHtmlString('''<!doctype html><html><head>
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>$css</style></head><body class="bridge-mobile">
<div class="message user"><div class="message-body"><div class="markdown-body"><p id="probe">同一段正文 Synthetic text</p></div></div></div>
</body></html>''');
    for (var n = 0; n < 80 && metrics == null; n++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(metrics, isNotNull);
    debugPrint(
      'PARITY_SYSTEM_TYPOGRAPHY ${jsonEncode({'flutterScale': tester.binding.platformDispatcher.textScaleFactor, 'web': metrics})}',
    );
    expect(metrics!['bodyFont'], '16px');
    expect(metrics!['rootFont'], '14px');
    double? nativeScale, sharedScale, dialogScale;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) {
          nativeScale = MediaQuery.textScalerOf(context).scale(1);
          return BridgeSharedTypography(
            child: ChatAppearanceScope(
              appearance: const ChatAppearance({'messageSize': 24}),
              child: child!,
            ),
          );
        },
        home: Scaffold(
          body: Builder(
            builder: (context) {
              sharedScale = MediaQuery.textScalerOf(context).scale(1);
              return Column(
                children: [
                  const RichMessageText(text: 'Shared text'),
                  TextButton(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (context) {
                        dialogScale = MediaQuery.textScalerOf(context).scale(1);
                        return const Dialog(child: Text('Shared dialog'));
                      },
                    ),
                    child: const Text('Open'),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(nativeScale, tester.binding.platformDispatcher.textScaleFactor);
    expect(sharedScale, 1);
    expect(tester.getSize(find.text('Shared text')).height, closeTo(43.2, 1));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(dialogScale, 1);
    debugPrint(
      'PARITY_APP_TYPOGRAPHY ${jsonEncode({'nativeScale': nativeScale, 'sharedScale': sharedScale, 'dialogScale': dialogScale, 'messageSize': 24})}',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    probeController = null;
  });
}

WebViewController? probeController;
Future<void> controllerMetrics() => probeController!.runJavaScript('''
Metrics.postMessage(JSON.stringify({
  bodyFont:getComputedStyle(document.getElementById('probe')).fontSize,
  rootFont:getComputedStyle(document.documentElement).fontSize,
  lineHeight:getComputedStyle(document.getElementById('probe')).lineHeight,
  rect:document.getElementById('probe').getBoundingClientRect().toJSON(),
  viewport:{width:innerWidth,height:innerHeight,scale:visualViewport.scale}
}));
''');
