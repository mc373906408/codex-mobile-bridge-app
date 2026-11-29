enum ComposerTool {
  panel,
  permissions,
  context,
  collapse,
  attachments,
  model,
  quota,
  skills,
  sendMode,
  plan,
  goal,
  submit,
}

enum ComposerZone { topLeft, topRight, bottomLeft, bottomRight, panel }

enum ComposerDisplay { hidden, icon, text, both }

const _doubleRow = <ComposerZone, List<ComposerTool>>{
  ComposerZone.topLeft: [ComposerTool.panel, ComposerTool.permissions],
  ComposerZone.topRight: [ComposerTool.context, ComposerTool.collapse],
  ComposerZone.bottomLeft: [
    ComposerTool.attachments,
    ComposerTool.model,
    ComposerTool.quota,
  ],
  ComposerZone.bottomRight: [],
  ComposerZone.panel: [
    ComposerTool.skills,
    ComposerTool.sendMode,
    ComposerTool.plan,
    ComposerTool.goal,
  ],
};

const _singleRow = <ComposerZone, List<ComposerTool>>{
  ComposerZone.topLeft: [],
  ComposerZone.topRight: [],
  ComposerZone.bottomLeft: [
    ComposerTool.panel,
    ComposerTool.model,
    ComposerTool.quota,
  ],
  ComposerZone.bottomRight: [ComposerTool.context, ComposerTool.attachments],
  ComposerZone.panel: [
    ComposerTool.permissions,
    ComposerTool.collapse,
    ComposerTool.skills,
    ComposerTool.sendMode,
    ComposerTool.plan,
    ComposerTool.goal,
  ],
};

class ComposerPreferences {
  ComposerPreferences._(
    Map<ComposerZone, List<ComposerTool>> layout,
    Map<ComposerTool, ComposerDisplay> styles,
    this.followUp,
  ) : layout = Map.unmodifiable(
        layout.map(
          (zone, tools) =>
              MapEntry(zone, List<ComposerTool>.unmodifiable(tools)),
        ),
      ),
      styles = Map.unmodifiable(styles);

  factory ComposerPreferences.fromJson(Object? value) {
    final data = value is Map ? value : const {};
    final display = data['display'];
    final styles = <ComposerTool, ComposerDisplay>{};
    if (display is Map) {
      for (final tool in ComposerTool.values) {
        final style = ComposerDisplay.values
            .where((style) => style.name == display[tool.name])
            .firstOrNull;
        if (style != null &&
            (style != ComposerDisplay.hidden || canHide(tool))) {
          styles[tool] = style;
        }
      }
    }
    final stored = data['layout'];
    final seen = <ComposerTool>{};
    final layout =
        stored is Map &&
            ComposerZone.values.every((zone) => stored[zone.name] is List)
        ? {
            for (final zone in ComposerZone.values)
              zone: [
                for (final id in stored[zone.name] as List)
                  if (ComposerTool.values
                          .where((tool) => tool.name == id)
                          .firstOrNull
                      case final tool?)
                    if (tool != ComposerTool.submit &&
                        (tool != ComposerTool.panel ||
                            zone != ComposerZone.panel) &&
                        seen.add(tool))
                      tool,
              ],
          }
        : _doubleRow.map((zone, tools) => MapEntry(zone, [...tools]));
    if (stored is Map &&
        ComposerZone.values.every((zone) => stored[zone.name] is List)) {
      if (!seen.contains(ComposerTool.panel)) {
        layout[ComposerZone.topLeft]!.insert(0, ComposerTool.panel);
      }
      for (final tool in ComposerTool.values) {
        if (canHide(tool) && !seen.contains(tool)) {
          if (tool == ComposerTool.quota) {
            final row =
                layout.values
                    .where((tools) => tools.contains(ComposerTool.model))
                    .firstOrNull ??
                layout[ComposerZone.bottomLeft]!;
            row.insert(row.indexOf(ComposerTool.model) + 1, tool);
          } else {
            layout[ComposerZone.panel]!.add(tool);
          }
        }
      }
    }
    for (final tool in ComposerTool.values.where(
      (tool) => styles[tool] == ComposerDisplay.hidden,
    )) {
      for (final zone in ComposerZone.values.where(
        (zone) => zone != ComposerZone.panel,
      )) {
        layout[zone]!.remove(tool);
      }
      if (!layout[ComposerZone.panel]!.contains(tool)) {
        layout[ComposerZone.panel]!.add(tool);
      }
    }
    return ComposerPreferences._(
      layout,
      styles,
      data['followUpMode'] == 'steer' ? 'steer' : 'queue',
    );
  }

  final Map<ComposerZone, List<ComposerTool>> layout;
  final Map<ComposerTool, ComposerDisplay> styles;
  final String followUp;

  static bool canHide(ComposerTool tool) =>
      tool != ComposerTool.panel && tool != ComposerTool.submit;
  static ComposerDisplay defaultStyle(ComposerTool tool) => switch (tool) {
    ComposerTool.model || ComposerTool.sendMode => ComposerDisplay.text,
    ComposerTool.quota || ComposerTool.submit => ComposerDisplay.both,
    _ => ComposerDisplay.icon,
  };
  ComposerDisplay style(ComposerTool tool) =>
      styles[tool] ?? defaultStyle(tool);
  ComposerZone? zoneOf(ComposerTool tool) => layout.entries
      .where((entry) => entry.value.contains(tool))
      .firstOrNull
      ?.key;
  List<ComposerTool> visible(ComposerZone zone) => layout[zone]!
      .where((tool) => style(tool) != ComposerDisplay.hidden)
      .toList();

  ComposerPreferences preset({required bool single}) => ComposerPreferences._(
    single ? _singleRow : _doubleRow,
    single ? {ComposerTool.collapse: ComposerDisplay.hidden} : {},
    followUp,
  );

  ComposerPreferences withFollowUp(String mode) =>
      const {'queue', 'steer'}.contains(mode)
      ? ComposerPreferences._(layout, styles, mode)
      : this;

  ComposerPreferences display(ComposerTool tool, ComposerDisplay style) {
    if (style == ComposerDisplay.hidden && !canHide(tool)) return this;
    final target =
        style == ComposerDisplay.hidden && zoneOf(tool) != ComposerZone.panel
        ? move(tool, ComposerZone.panel)
        : this;
    return ComposerPreferences._(target.layout, {
      ...target.styles,
      tool: style,
    }, followUp);
  }

  ComposerPreferences move(ComposerTool tool, ComposerZone zone, [int? index]) {
    if (tool == ComposerTool.submit ||
        tool == ComposerTool.panel && zone == ComposerZone.panel) {
      return this;
    }
    final next = layout.map(
      (key, tools) => MapEntry(key, [...tools]..remove(tool)),
    );
    final target = next[zone]!;
    target.insert((index ?? target.length).clamp(0, target.length), tool);
    return ComposerPreferences._(next, {
      ...styles,
      if (zone != ComposerZone.panel && style(tool) == ComposerDisplay.hidden)
        tool: defaultStyle(tool),
    }, followUp);
  }

  Map<String, Object> toJson() => {
    'layout': {
      for (final entry in layout.entries)
        entry.key.name: entry.value.map((tool) => tool.name).toList(),
    },
    'display': {
      for (final entry in styles.entries) entry.key.name: entry.value.name,
    },
    'followUpMode': followUp,
  };
}

String? composerFollowUp(
  String preferred, {
  required bool queue,
  required bool steer,
}) {
  if (preferred == 'steer' && steer) return 'steer';
  if (queue) return 'queue';
  return steer ? 'steer' : null;
}
