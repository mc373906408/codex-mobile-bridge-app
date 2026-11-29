import 'dart:convert';
import 'dart:io';

import 'package:bridge_mobile/ui/business/source_syntax.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final data = jsonDecode(
    File('test/fixtures/source_syntax.json').readAsStringSync(),
  );
  test('syntax grammar and fixtures use the current gateway commit', () {
    expect(
      data['commit'],
      jsonDecode(File('toolchains.json').readAsStringSync())['gateway_commit'],
    );
  });
  var index = 0;
  for (final item in data['cases'] as List) {
    test(
      'native tokenizer matches reference ${item['language']} ${index++}',
      () {
        final pieces = sourceSyntax(
          item['text'] as String,
          item['language'] as String,
        );
        expect(pieces.map((part) => part.text).join(), item['text']);
        expect(
          pieces
              .map((part) => {'text': part.text, 'classes': part.classes})
              .toList(),
          item['tokens'],
        );
      },
    );
  }
  test('reference limits and unknown grammars keep plain original text', () {
    for (final text in ['x' * 65537, 'a\r\n' * 4000, 'a\r' * 4000]) {
      final parts = sourceSyntax(text, 'python');
      expect(parts.single.text, text);
      expect(parts.single.classes, isEmpty);
    }
    expect(sourceSyntax('class Example {}', 'unknown').single.classes, isEmpty);
  });
}
