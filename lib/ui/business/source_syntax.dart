// Native port of PrismJS 1.30.0's tokenize/matchGrammar core (MIT).
// Copyright (c) 2012 Lea Verou. See third_party/prism/LICENSE.
import 'dart:convert';

import 'prism_grammar.g.dart';

class SyntaxPiece {
  const SyntaxPiece(this.text, this.classes);
  final String text;
  // Each entry describes a nested token element, including its CSS aliases.
  final List<List<String>> classes;
}

class _Token {
  _Token(this.type, this.content, this.alias, this.length);
  final String type;
  final Object content;
  final List<String> alias;
  final int length;
}

class _Node {
  _Node(this.value);
  final Object value;
  late _Node previous, next;
  int get length =>
      value is String ? (value as String).length : (value as _Token).length;
}

class _Tokens {
  _Tokens(String text) {
    head.next = tail;
    tail.previous = head;
    insert(head, text);
  }
  final head = _Node(''), tail = _Node('');
  int length = 0;
  _Node insert(_Node after, Object value) {
    final node = _Node(value)
      ..previous = after
      ..next = after.next;
    after.next.previous = node;
    after.next = node;
    length++;
    return node;
  }

  void remove(_Node after, int count) {
    var next = after.next;
    for (var i = 0; i < count && next != tail; i++) {
      next = next.next;
      length--;
    }
    after.next = next;
    next.previous = after;
  }

  List<Object> get values {
    final values = <Object>[];
    for (var node = head.next; node != tail; node = node.next) {
      values.add(node.value);
    }
    return values;
  }
}

class _Rematch {
  _Rematch(this.cause, this.reach);
  final String cause;
  int reach;
}

typedef _Grammar = Map<String, Object?>;

final _grammars = _loadGrammars();
Map<String, _Grammar> _loadGrammars() {
  final data = jsonDecode(prismGrammarJson) as Map<String, dynamic>;
  final definitions = data['graph'] as List;
  final decoded = List<Object?>.filled(definitions.length, null);
  Object? decode(Object? value) {
    if (value is! Map || value['ref'] is! int) return value;
    final id = value['ref'] as int;
    if (decoded[id] != null) return decoded[id];
    final entry = definitions[id] as Map;
    if (entry['regex'] case final String pattern) {
      final flags = entry['flags'] as String;
      return decoded[id] = RegExp(
        pattern,
        caseSensitive: !flags.contains('i'),
        multiLine: flags.contains('m'),
        unicode: flags.contains('u'),
        dotAll: flags.contains('s'),
      );
    }
    if (entry['array'] case final List values) {
      final result = <Object?>[];
      decoded[id] = result;
      result.addAll(values.map(decode));
      return result;
    }
    final result = <String, Object?>{};
    decoded[id] = result;
    for (final pair in entry['entries'] as List) {
      result[pair[0] as String] = decode(pair[1]);
    }
    return result;
  }

  return (data['languages'] as Map<String, dynamic>).map(
    (key, value) => MapEntry(key, decode(value) as _Grammar),
  );
}

(int, String)? _match(
  RegExp pattern,
  int offset,
  String text,
  bool lookbehind,
) {
  final match = pattern.allMatches(text, offset).firstOrNull;
  if (match == null) return null;
  final skip = lookbehind && match.groupCount > 0
      ? (match.group(1)?.length ?? 0)
      : 0;
  return (match.start + skip, match.group(0)!.substring(skip));
}

List<Object> _tokenize(String text, _Grammar grammar) {
  if (grammar.remove('rest') case final _Grammar rest) grammar.addAll(rest);
  final tokens = _Tokens(text);
  _matchGrammar(text, tokens, grammar, tokens.head, 0, null);
  return tokens.values;
}

void _matchGrammar(
  String text,
  _Tokens tokens,
  _Grammar grammar,
  _Node start,
  int startPosition,
  _Rematch? rematch,
) {
  for (final entry in grammar.entries.toList()) {
    final name = entry.key, value = entry.value;
    if (value == null || value == false) continue;
    final patterns = value is List ? value : [value];
    for (var index = 0; index < patterns.length; index++) {
      final cause = '$name,$index';
      if (rematch?.cause == cause) return;
      final rule = patterns[index];
      final options = rule is _Grammar ? rule : const <String, Object?>{};
      final inside = options['inside'] as _Grammar?;
      final lookbehind = options['lookbehind'] == true,
          greedy = options['greedy'] == true;
      final alias = options['alias'];
      final aliases = alias is String
          ? [alias]
          : alias is List
          ? alias.cast<String>()
          : <String>[];
      final pattern = (rule is RegExp ? rule : options['pattern']) as RegExp;
      var node = start.next, position = startPosition;
      while (node != tokens.tail &&
          !(rematch != null && position >= rematch.reach)) {
        if (tokens.length > text.length) return;
        if (node.value is _Token) {
          position += node.length;
          node = node.next;
          continue;
        }
        var fragment = node.value as String, removeCount = 1;
        (int, String)? match;
        if (greedy) {
          match = _match(pattern, position, text, lookbehind);
          if (match == null || match.$1 >= text.length) break;
          final from = match.$1, to = from + match.$2.length;
          var end = position + node.length;
          while (from >= end) {
            node = node.next;
            end += node.length;
          }
          position = end - node.length;
          if (node.value is _Token) {
            position += node.length;
            node = node.next;
            continue;
          }
          end = position;
          var scan = node;
          while (scan != tokens.tail && (end < to || scan.value is String)) {
            removeCount++;
            end += scan.length;
            scan = scan.next;
          }
          removeCount--;
          fragment = text.substring(position, end);
          match = (match.$1 - position, match.$2);
        } else {
          match = _match(pattern, 0, fragment, lookbehind);
        }
        if (match == null) {
          position += node.length;
          node = node.next;
          continue;
        }
        final from = match.$1, matched = match.$2;
        final before = fragment.substring(0, from),
            after = fragment.substring(from + matched.length);
        final reach = position + fragment.length;
        if (rematch != null && reach > rematch.reach) rematch.reach = reach;
        var removeFrom = node.previous;
        if (before.isNotEmpty) {
          removeFrom = tokens.insert(removeFrom, before);
          position += before.length;
        }
        tokens.remove(removeFrom, removeCount);
        node = tokens.insert(
          removeFrom,
          _Token(
            name,
            inside == null ? matched : _tokenize(matched, inside),
            aliases,
            matched.length,
          ),
        );
        if (after.isNotEmpty) tokens.insert(node, after);
        if (removeCount > 1) {
          final nested = _Rematch(cause, reach);
          _matchGrammar(text, tokens, grammar, node.previous, position, nested);
          if (rematch != null && nested.reach > rematch.reach) {
            rematch.reach = nested.reach;
          }
        }
        position += node.length;
        node = node.next;
      }
    }
  }
}

List<SyntaxPiece> sourceSyntax(String text, String? language) {
  List<SyntaxPiece> plain() => [SyntaxPiece(text, const [])];
  if (language == null ||
      text.length > 65536 ||
      RegExp(r'\r\n|\r|\n').allMatches(text).length >= 4000) {
    return plain();
  }
  try {
    final grammar = _grammars[language];
    if (grammar == null) return plain();
    final pieces = <SyntaxPiece>[];
    void flatten(Object token, List<List<String>> classes) {
      if (token is String) {
        pieces.add(SyntaxPiece(token, classes));
      } else if (token is List) {
        for (final part in token) {
          flatten(part, classes);
        }
      } else if (token is _Token) {
        flatten(token.content, [
          ...classes,
          [token.type, ...token.alias],
        ]);
      }
    }

    flatten(_tokenize(text, grammar), const []);
    return pieces.map((part) => part.text).join() == text ? pieces : plain();
  } catch (_) {
    return plain();
  }
}
