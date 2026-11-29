import 'dart:convert';

import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/data/composer_preferences.dart';
import 'package:bridge_mobile/ui/business/git_diff.dart';
import 'package:bridge_mobile/ui/business/turn_completion.dart';
import 'package:bridge_mobile/ui/business/visualization.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';

void main() {
  test(
    'composer persists complete layouts and never loses mandatory controls',
    () {
      final defaults = ComposerPreferences.fromJson(null);
      expect(defaults.followUp, 'queue');
      expect(defaults.visible(ComposerZone.topLeft), [
        ComposerTool.panel,
        ComposerTool.permissions,
      ]);
      final single = defaults.withFollowUp('steer').preset(single: true);
      expect(single.visible(ComposerZone.topLeft), isEmpty);
      expect(single.followUp, 'steer');
      final restored = ComposerPreferences.fromJson(
        single.move(ComposerTool.model, ComposerZone.topRight).toJson(),
      );
      expect(restored.zoneOf(ComposerTool.model), ComposerZone.topRight);
      expect(
        restored
            .display(ComposerTool.panel, ComposerDisplay.hidden)
            .style(ComposerTool.panel),
        isNot(ComposerDisplay.hidden),
      );
      final malformed = ComposerPreferences.fromJson({
        'layout': {
          for (final zone in ComposerZone.values)
            zone.name: ['unknown', 'model', 'model', 'submit'],
        },
        'display': {'panel': 'hidden'},
        'followUpMode': 'send',
      });
      final tools = malformed.layout.values.expand((value) => value).toList();
      expect(tools.toSet().length, tools.length);
      expect(tools, contains(ComposerTool.panel));
      expect(tools, isNot(contains(ComposerTool.submit)));
      expect(malformed.followUp, 'queue');
    },
  );
  test('live runtime chooses supported follow-up without replacing saved preference', () async {
    final repo = FakeRepository();
    final model = BridgeViewModel(repo);
    await model.initialize();
    await model.selectComputer(computerA);
    await model.openSession(sessionA);
    model.editDraft('keep text');
    model.setComposerPreferences(
      computerA.id,
      model.composerPreferences.withFollowUp('steer'),
    );
    model.snapshot = snapshotFor(sessionA, running: true);
    expect(
      model.queueAvailable,
      isTrue,
      reason: 'Codex established canSend protocol',
    );
    expect(model.composerSendMode, 'queue');
    expect(model.composerPreferences.followUp, 'steer');
    model.snapshot = snapshotFor(
      sessionA,
      running: true,
      metadata: '{"capabilities":{"queue":false}}',
    );
    expect(model.composerSendMode, isNull);
    expect(model.canSend, isFalse);
    model.snapshot = snapshotFor(
      sessionA,
      metadata: '{"capabilities":{"sendModes":{"send":false}}}',
    );
    expect(model.canSend, isFalse);
    expect(model.draftText, 'keep text');
    expect(repo.sends, 0);
    await model.openSession(sessionB);
    expect(model.composerPreferences.followUp, 'steer');
    expect(
      model.queueAvailable,
      isFalse,
      reason: 'other clients require explicit queue support',
    );
    await model.selectComputer(computerB);
    expect(model.composerPreferences.followUp, 'queue');
    model.dispose();
  });
  ChatMessage row(
    String id,
    String role,
    Map<String, Object?> metadata, {
    String text = 'text',
  }) => ChatMessage(
    id: id,
    role: role,
    title: '',
    text: text,
    output: '',
    truncated: false,
    attachments: const [],
    metadata: jsonEncode({
      'turnId': 'turn',
      'turnStatus': 'completed',
      ...metadata,
    }),
  );
  test(
    'only successful native turns with final answer fold intermediate rows',
    () {
      final rows = [
        row('question', 'user', {}),
        row('tool', 'activity', {'turnStartedAt': 1700000000000}),
        row('supplement', 'user', {}),
        row('files', 'activity', {
          'fileSummary': {'count': 1},
        }),
        row('final', 'assistant', {
          'phase': 'final_answer',
          'turnCompletedAt': 1700000125000,
        }),
      ];
      final turn = TurnCompletion.project(rows).single;
      expect(turn.foldable, isTrue);
      expect(turn.process, ['tool']);
      expect(turn.elapsed, const Duration(seconds: 125));
      for (final status in ['failed', 'interrupted', 'inProgress']) {
        final result = TurnCompletion.project([
          row('tool', 'activity', {'turnStatus': status}),
          row('final', 'assistant', {
            'turnStatus': status,
            'phase': 'final_answer',
          }),
        ]).single;
        expect(result.foldable, isFalse);
        expect(result.elapsed, isNull);
      }
      expect(
        TurnCompletion.project([
          row('tool', 'activity', {}),
          row('plain', 'assistant', {}),
        ]).single.foldable,
        isFalse,
      );
      expect(
        TurnCompletion.project([
          row('tool', 'activity', {'turnCompletionKnown': false}),
          row('final', 'assistant', {
            'phase': 'final_answer',
            'turnCompletionKnown': false,
          }),
        ]),
        isEmpty,
      );
      expect(
        TurnCompletion.project([
          row('tool', 'activity', {'turnStartedAt': '2026-11-25 12:00'}),
          row('final', 'assistant', {
            'phase': 'final_answer',
            'turnCompletedAt': 1700000125000,
          }),
        ]).single.elapsed,
        isNull,
      );
    },
  );
  test('diff keeps independent counters through multiple hunks and no-newline markers', () {
    final lines = parseGitDiff(
      'diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -7,2 +7,2 @@\n same\n-old\n+new\n\\ No newline at end of file\n@@ -20,0 +21,1 @@\n+extra\n',
    );
    expect(lines.where((line) => line.kind == 'removed').single.oldLine, 8);
    expect(
      lines.where((line) => line.kind == 'added').map((line) => line.newLine),
      [8, 21],
    );
    expect(
      lines.where((line) => line.text.startsWith('+++')).single.kind,
      'meta',
    );
  });
  test('visualization marker rejects malformed data and requires an absolute HTML artifact', () {
    String marker(Object data) =>
        '\uE200visualize\uE202${jsonEncode(data)}\uE201';
    expect(
      VisualizationSyntax.reference(
        marker({'path': '/tmp/chart.html', 'title': 'Chart'}),
      )?.id,
      hasLength(64),
    );
    for (final path in [
      'relative.html',
      'https://example.test/chart.html',
      '/tmp/file.txt',
      '/tmp/\nchart.html',
    ]) {
      expect(VisualizationSyntax.reference(marker({'path': path})), isNull);
    }
    expect(
      VisualizationSyntax.reference('\uE200visualize\uE202bad json\uE201'),
      isNull,
    );
    final html = isolatedVisualizationHtml(
      content: '<button>suggest</button>',
      styles: '',
      runtime: '',
      instance: 'fixture',
      theme: 'light',
      state: null,
    );
    expect(html, contains('sandbox="allow-scripts"'));
    expect(html, contains("connect-src 'none'"));
    expect(html, contains("event.source!==frame.contentWindow"));
    expect(html, contains("event.origin!=='null'"));
  });
}
