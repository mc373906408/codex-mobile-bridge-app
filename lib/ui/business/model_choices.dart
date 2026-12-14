import 'package:flutter/material.dart';

import '../design/selection_controls.dart';
import 'common.dart';

class ModelChoices {
  ModelChoices(BuildContext context, List<Json> models) {
    for (final grouped in [false, true]) {
      for (final row in models) {
        if ((row['orchestrator'] == true) != grouped) continue;
        final id = textValue(row['id']);
        if (id.isEmpty) continue;
        if (grouped && headings.isEmpty) {
          headings[id] = words(
            context,
            'Orchestrator · 规划 + 执行',
            'Orchestrator · Plan + execute',
          );
        }
        final planner = grouped ? textValue(row['plannerName']) : '';
        options[id] = planner.isNotEmpty
            ? planner
            : textValue(row['name'] ?? row['displayName'] ?? id);
      }
    }
  }

  final options = <String, String>{};
  final headings = <String, String>{};
}

Map<String, String> modelEfforts(Json model) {
  final result = <String, String>{};
  for (final item in model['efforts'] as List? ?? const []) {
    final id = item is Map ? textValue(item['id']) : textValue(item);
    if (id.isNotEmpty) result[id] = item is Map ? textValue(item['name']) : '';
  }
  return result;
}

String effortLabel(
  BuildContext context,
  Map<String, String> labels,
  String id,
) {
  final label = labels[id];
  if (label != null && label.isNotEmpty && label != id) return label;
  if (id == 'auto') return words(context, '自动（模型默认）', 'Auto (model default)');
  return reasoningLabel(context, id);
}
