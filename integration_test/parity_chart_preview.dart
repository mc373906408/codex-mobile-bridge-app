import 'dart:convert';
import 'dart:io';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:bridge_mobile/ui/business/appearance_color_picker.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../test/support/fake_repository.dart';
import '../test/support/mobile_parity_fixture.dart';

class _Probe extends MobileParityRepository {
  _Probe({required super.data});

  @override
  Future<String> sessionResource(
    SessionRef session,
    SessionResource resource,
    Map<String, Object?> parameters,
  ) async => resource == SessionResource.visualization
      ? jsonEncode({
          'revision': 'e' * 64,
          'text': '''<button style="min-height:44px" id="probe">Suggest fixture follow-up</button>
<div id="evidence">No chart click</div>
<script>
document.querySelector('#probe').addEventListener('click', async event => {
  const evidence = document.querySelector('#evidence');
  evidence.textContent = 'clicked ' + event.isTrusted + ' active ' + navigator.userActivation?.isActive;
  try { await window.openai.sendFollowUpMessage({prompt:'Synthetic suggested text'}); }
  catch (error) { evidence.append(' | ' + error.message); }
});
</script>''',
        })
      : super.sessionResource(session, resource, parameters);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const compressed = String.fromEnvironment('PARITY_FIXTURE_GZIP_BASE64');
  final fixture = jsonDecode(
    utf8.decode(
      compressed.isNotEmpty
          ? gzip.decode(base64Decode(compressed))
          : base64Decode(const String.fromEnvironment('PARITY_FIXTURE_BASE64')),
    ),
  ) as Map<String, dynamic>;
  (fixture['timeline']['rows'] as List).add({
    'key': 'probe-chart',
    'role': 'assistant',
    'phase': 'final_answer',
    'text': '\uE200visualize\uE202{"path":"/synthetic/chart.html","title":"Fixture chart"}\uE201',
  });
  final rows = fixture['sync']['default']['recent']['rows'] as List;
  final answer = rows.last as Map<String, dynamic>;
  answer['text'] =
      '${answer['text']}\n\n\uE200visualize\uE202{"path":"/synthetic/chart.html","title":"Fixture chart"}\uE201';
  final repo = _Probe(data: fixture);
  final model = BridgeViewModel(repo);
  await model.initialize();
  model.setAppearance(locale: 'en', theme: 'light');
  await model.selectComputer(computerA);
  await model.openSession(sessionA);
  final baseline = WebViewController();
  await baseline.setJavaScriptMode(JavaScriptMode.unrestricted);
  await baseline.loadHtmlString(
    '''<!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
<button style="min-height:44px" onclick="this.textContent = 'Plain click received: ' + event.isTrusted">Plain WebKit button</button>''',
  );
  runApp(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          appBar: AppBar(title: const Text('Isolated gesture probe')),
          body: Column(
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        BridgeApp(repository: repo, viewModel: model),
                  ),
                ),
                child: const Text('Open Flutter chat'),
              ),
              TextButton(
                onPressed: () => chooseAppearanceColor(
                  context,
                  const Color(0xff4664ed),
                  (value) => model.setPresentation('accent', value),
                ),
                child: const Text('Open system color picker'),
              ),
              ListenableBuilder(
                listenable: model,
                builder: (_, _) => Text(
                  'Selected color: ${model.presentation['accent'] ?? '#4664ed'}',
                ),
              ),
              Expanded(child: WebViewWidget(controller: baseline)),
            ],
          ),
        ),
      ),
    ),
  );
}
