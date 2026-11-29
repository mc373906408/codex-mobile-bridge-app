import '../design/bridge_picker.dart';

import 'package:flutter/material.dart';

import 'common.dart';
import 'appearance_color_picker.dart';
import 'history_transfer.dart';
import 'session_controls.dart';

class ChatAppearance {
  const ChatAppearance(this.values);
  final Map<String, dynamic> values;
  bool show(String key) => values[key] != false;
  double get fontSize =>
      ((values['messageSize'] as num?)?.toDouble() ?? 16).clamp(10, 32);
  double get codeSize =>
      ((values['codeSize'] as num?)?.toDouble() ?? 13).clamp(8, 28);
  String get density => const ['compact', 'relaxed'].contains(values['density'])
      ? values['density']
      : 'standard';
  String? get fontFamily =>
      const ['PlexSans', 'PlexMono'].contains(values['fontFamily'])
      ? values['fontFamily']
      : null;
  String get codeFamily =>
      values['codeFamily'] == 'system' ? 'monospace' : 'PlexMono';
  Color? get accent {
    final value = values['accent'];
    return value is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)
        ? Color(0xff000000 | int.parse(value.substring(1), radix: 16))
        : null;
  }

  Color get actionAccent => accent ?? const Color(0xff4664ed);
  Color get actionInk {
    final luminance = actionAccent.computeLuminance();
    return 1.05 / (luminance + .05) >= (luminance + .05) / .05
        ? Colors.white
        : Colors.black;
  }

  Color readableAccent(bool dark) {
    final background = dark ? const Color(0xff17181c) : Colors.white;
    final luminance = background.computeLuminance();
    double contrast(Color color) {
      final value = color.computeLuminance();
      return value > luminance
          ? (value + .05) / (luminance + .05)
          : (luminance + .05) / (value + .05);
    }

    var color = actionAccent;
    final rgb = [color.r, color.g, color.b];
    for (var step = 1; contrast(color) < 4.5 && step <= 20; step++) {
      final channels = rgb
          .map(
            (value) =>
                (255 * (value + ((dark ? 1 : 0) - value) * step / 20)).round(),
          )
          .toList();
      color = Color.fromARGB(255, channels[0], channels[1], channels[2]);
    }
    return color;
  }

  double get messageGap => switch (density) {
    'compact' => 16,
    'relaxed' => 32,
    _ => 24,
  };
  double get messageLeading => switch (density) {
    'compact' => 1.6,
    'relaxed' => 2,
    _ => 1.8,
  };
  bool visible(String role, Map metadata) {
    if (const {
      'syncProcessPage',
      'processPage',
      'offlineProcessPage',
    }.contains(metadata['kind'])) {
      return show('showProcess') || show('showReasoning');
    }
    if (role == 'user' || role == 'error') return true;
    if (role == 'reasoning' || metadata['kind'] == 'reasoning') {
      return show('showReasoning');
    }
    if (role == 'activity' || metadata['phase'] == 'commentary') {
      return show('showProcess');
    }
    return true;
  }

  ThemeData apply(ThemeData base) {
    final dark = base.brightness == Brightness.dark;
    final readable = readableAccent(dark);
    return base.copyWith(
      colorScheme: base.colorScheme.copyWith(
        primary: readable,
        onPrimary: actionInk,
        primaryContainer: actionAccent.withAlpha(dark ? 0x29 : 0x12),
        onPrimaryContainer: readable,
        secondary: readable,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: base.filledButtonTheme.style?.copyWith(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled) ? null : actionAccent,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled) ? null : actionInk,
          ),
        ),
      ),
      textTheme: fontFamily == null
          ? base.textTheme
          : base.textTheme.apply(fontFamily: fontFamily),
    );
  }
}

class ChatAppearanceScope extends InheritedWidget {
  const ChatAppearanceScope({
    super.key,
    required this.appearance,
    required super.child,
  });
  final ChatAppearance appearance;
  static ChatAppearance of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ChatAppearanceScope>()
          ?.appearance ??
      const ChatAppearance({});
  @override
  bool updateShouldNotify(ChatAppearanceScope oldWidget) =>
      oldWidget.appearance.values != appearance.values;
}

class _AppearanceSliderThumb extends SliderComponentShape {
  const _AppearanceSliderThumb(this.border);
  final Color border;
  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => const Size(24, 16);
  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final shape = RRect.fromRectAndRadius(
      Rect.fromCenter(center: center, width: 24, height: 16),
      const Radius.circular(8),
    );
    context.canvas.drawRRect(shape, Paint()..color = Colors.white);
    context.canvas.drawRRect(
      shape,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = .5,
    );
  }
}

class _AppearanceSliderTrack extends SliderTrackShape {
  const _AppearanceSliderTrack();
  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) => Rect.fromLTWH(
    offset.dx + 13,
    offset.dy + (parentBox.size.height - 8) / 2,
    (parentBox.size.width - 26).clamp(0, double.infinity),
    8,
  );

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
    required TextDirection textDirection,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
    );
    final track = RRect.fromRectAndRadius(
      Rect.fromLTRB(rect.left - 12, rect.top, rect.right + 12, rect.bottom),
      const Radius.circular(4),
    );
    context.canvas.drawRRect(
      track,
      Paint()..color = sliderTheme.inactiveTrackColor!,
    );
    context.canvas.save();
    context.canvas.clipRRect(track);
    context.canvas.drawRect(
      Rect.fromLTRB(
        textDirection == TextDirection.ltr ? track.left : thumbCenter.dx,
        track.top,
        textDirection == TextDirection.ltr ? thumbCenter.dx : track.right,
        track.bottom,
      ),
      Paint()..color = sliderTheme.activeTrackColor!,
    );
    context.canvas.restore();
  }
}

Future<void> openAppearanceSettings(
  BuildContext context,
  BridgeViewModel model,
) => showDialog<void>(
  context: context,
  barrierColor: const Color(0x660c1626),
  builder: (_) => AppearanceSettingsPage(model: model),
);

class AppearanceSettingsPage extends StatelessWidget {
  const AppearanceSettingsPage({super.key, required this.model});
  final BridgeViewModel model;

  void reset() {
    model.setAppearance(theme: 'system');
    for (final key in [
      'messageSize',
      'codeSize',
      'fontFamily',
      'codeFamily',
      'density',
      'accent',
      'showReasoning',
      'showProcess',
      'showToolImages',
      'showActivity',
      'showComputer',
      'showFileThumbnails',
    ]) {
      model.setPresentation(key, null);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (context, _) {
      final appearance = ChatAppearance(model.presentation);
      final colors = Theme.of(context).colorScheme;
      Widget section(String title, List<Widget> children, {Key? key}) =>
          Padding(
            key: key,
            padding: const EdgeInsets.only(top: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Divider(height: 1),
                const SizedBox(height: 16),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
                ...children,
              ],
            ),
          );
      Widget option(
        String key,
        String title, [
        String? description,
        bool? selected,
        ValueChanged<bool>? change,
      ]) => InkWell(
        onTap: () => change == null
            ? model.setPresentation(key, !appearance.show(key))
            : change(!(selected ?? false)),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (description != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          description,
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.6,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              SizedBox(
                width: 20,
                height: 20,
                child: Semantics(
                  key: ValueKey('appearance-$key'),
                  checked: selected ?? appearance.show(key),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: (selected ?? appearance.show(key))
                          ? appearance.actionAccent
                          : colors.surface,
                      borderRadius: BorderRadius.circular(7),
                      border: (selected ?? appearance.show(key))
                          ? null
                          : Border.all(color: colors.outlineVariant),
                    ),
                    child: (selected ?? appearance.show(key))
                        ? const Icon(Icons.check, size: 18, color: Colors.white)
                        : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      Widget select(
        String label,
        String value,
        Map<String, String> choices,
        ValueChanged<String> change,
      ) => BridgeField(
        label: label,
        child: Container(
          height: MediaQuery.textScalerOf(context).scale(13) + 8,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            border: Border.all(color: colors.outlineVariant),
            borderRadius: BorderRadius.circular(6),
            color: colors.surface,
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              key: ValueKey(('appearance-select', label)),
              value: value,
              isExpanded: true,
              isDense: true,
              icon: const Icon(Icons.unfold_more, size: 13),
              style: TextStyle(
                fontSize: 13,
                height: 1,
                color: colors.onSurface,
                fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
              ),
              items: [
                for (final choice in choices.entries)
                  DropdownMenuItem(
                    value: choice.key,
                    child: Text(choice.value),
                  ),
              ],
              onChanged: (value) {
                if (value != null) change(value);
              },
            ),
          ),
        ),
      );
      return BridgePicker(
        title: words(context, '设置', 'Settings'),
        scrollWhole: true,
        padding: MediaQuery.sizeOf(context).width <= 360 ? 16 : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (model.computer != null)
              Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 16),
                child: Row(
                  spacing: 6,
                  children: [
                    for (final action in [
                      (
                        model.clientNavigationPreference('dock')
                            ? words(context, '隐藏底部 APP 图标', 'Hide icons')
                            : words(context, '显示底部 APP 图标', 'Show icons'),
                        () {
                          model.setClientNavigationPreference(
                            'dock',
                            !model.clientNavigationPreference('dock'),
                          );
                          Navigator.pop(context);
                        },
                      ),
                      (
                        words(context, '消息管理', 'Message management'),
                        model.selected != null &&
                                model.snapshot != null &&
                                model.authenticated
                            ? () {
                                final scope = SessionBusiness(
                                  model,
                                  model.snapshot!,
                                );
                                final navigation = Navigator.of(context);
                                navigation.pop();
                                openMessageManagement(
                                  navigation.context,
                                  scope,
                                );
                              }
                            : null,
                      ),
                    ])
                      Expanded(
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 40),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 8,
                            ),
                            textStyle: TextStyle(
                              fontSize: 12,
                              height: 1.25,
                              fontFamily: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.fontFamily,
                            ),
                            backgroundColor: colors.surfaceContainerLow,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          onPressed: action.$2,
                          child: Text(action.$1, textAlign: TextAlign.center),
                        ),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: select(words(context, '主题', 'Theme'), model.theme, {
                    'system': words(context, '跟随系统', 'System'),
                    'light': words(context, '浅色', 'Light'),
                    'dark': words(context, '深色', 'Dark'),
                  }, (value) => model.setAppearance(theme: value)),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: select(
                    words(context, '语言', 'Language'),
                    model.locale == 'zh' ? 'zh' : 'en',
                    {'zh': '简体中文', 'en': 'English'},
                    (value) => model.setAppearance(locale: value),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (model.computer case final computer?
                when model.archiveRepository != null && model.authenticated)
              HistoryTransferEntry(
                key: ValueKey((computer.id, model.connectionGeneration)),
                model: model,
                computer: computer,
              ),
            section(words(context, '对话内容', 'Conversation content'), [
              option(
                'showReasoning',
                words(context, '思考摘要', 'Reasoning summary'),
                words(
                  context,
                  '显示模型提供的思考摘要',
                  'Show reasoning summaries provided by the model',
                ),
              ),
              option(
                'showProcess',
                words(context, '执行过程', 'Activity'),
                words(
                  context,
                  '命令、工具调用、文件变更与进度说明',
                  'Commands, tool calls, file changes and progress updates',
                ),
              ),
              option(
                'showToolImages',
                words(context, '工具截图', 'Tool screenshots'),
                words(
                  context,
                  '自动显示 Computer Use 等工具返回的图片，关闭时不加载预览',
                  'Automatically show images returned by Computer Use and other tools. Previews are not loaded when off.',
                ),
              ),
              Text(
                words(
                  context,
                  '关闭思考摘要和执行过程可专注回复；错误和待确认请求仍会显示。',
                  'Turn off reasoning summaries and execution activity to focus on replies. Errors and requests for your input stay visible.',
                ),
                style: TextStyle(
                  fontSize: 11,
                  height: 1.6,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ], key: const Key('appearance-conversation')),
            section(words(context, '聊天列表', 'Chat list'), [
              option(
                'showActivity',
                words(
                  context,
                  '显示会话运行和完成标识',
                  'Show running and completed chat indicators',
                ),
                words(
                  context,
                  '绿点表示运行中，蓝点表示完成未查看；进入会话后清除完成标识。',
                  'Green means running; blue means completed and unread. Open the chat to clear the completion indicator.',
                ),
              ),
              option(
                'showComputer',
                words(context, '显示当前连接的电脑', 'Show connected computer'),
              ),
            ]),
            if (model.clients.isNotEmpty)
              section(words(context, '底部应用切换', 'Bottom app switcher'), [
                for (final client in model.clients)
                  option(
                    'switch:${model.clientNavigationKey(client)}',
                    client.name.isEmpty ? client.provider.name : client.name,
                    null,
                    model.clientNavigationPreference(
                      'switch:${model.clientNavigationKey(client)}',
                    ),
                    (value) => model.setClientNavigationPreference(
                      'switch:${model.clientNavigationKey(client)}',
                      value,
                    ),
                  ),
                Text(
                  words(
                    context,
                    '隐藏图标不关闭应用，仍可从列表标题切换应用。',
                    'Hiding an icon does not close the app. Switch apps from the chat list heading.',
                  ),
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                option(
                  'swipe-clients',
                  words(context, '左右滑动切换应用', 'Swipe to switch apps'),
                  null,
                  model.clientNavigationPreference('swipe'),
                  (value) =>
                      model.setClientNavigationPreference('swipe', value),
                ),
              ]),
            section(words(context, '项目文件', 'Project files'), [
              option(
                'showFileThumbnails',
                words(context, '显示图片缩略图', 'Show image thumbnails'),
                words(
                  context,
                  '在文件列表预览图片；关闭后显示文件类型图标。',
                  'Preview images in the file list. Turn off to show file type icons.',
                ),
              ),
            ]),
            section(words(context, '强调色', 'Accent color'), [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: MediaQuery.sizeOf(context).width <= 350 ? 8 : 10,
                    children: [
                      for (final swatch in [
                        '#4664ed',
                        '#24836b',
                        '#9565d6',
                        '#d77b37',
                      ])
                        Semantics(
                          label: switch (swatch) {
                            '#4664ed' => words(context, '蓝色', 'Blue'),
                            '#24836b' => words(context, '绿色', 'Green'),
                            '#9565d6' => words(context, '紫色', 'Purple'),
                            _ => words(context, '橙色', 'Orange'),
                          },
                          button: true,
                          selected:
                              (model.presentation['accent'] ?? '#4664ed') ==
                              swatch,
                          child: InkWell(
                            key: ValueKey('appearance-accent-$swatch'),
                            onTap: () =>
                                model.setPresentation('accent', swatch),
                            child: Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Color(
                                  0xff000000 |
                                      int.parse(swatch.substring(1), radix: 16),
                                ),
                                border: Border.all(
                                  color: Theme.of(context)
                                      .scaffoldBackgroundColor,
                                  width: 4,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color:
                                        (model.presentation['accent'] ??
                                                '#4664ed') ==
                                            swatch
                                        ? colors.primary
                                        : colors.outlineVariant,
                                    spreadRadius:
                                        (model.presentation['accent'] ??
                                                '#4664ed') ==
                                            swatch
                                        ? 2
                                        : 1,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  InkWell(
                    key: const Key('appearance-custom-color'),
                    onTap: () async {
                      await chooseAppearanceColor(
                        context,
                        appearance.actionAccent,
                        (value) => model.setPresentation('accent', value),
                      );
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: [
                        Text(
                          words(context, '自定义', 'Custom'),
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        Container(
                          width: 32,
                          height: 32,
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(color: colors.outlineVariant),
                          ),
                          child: Center(
                            child: Container(
                              width: 20,
                              height: 16,
                              decoration: BoxDecoration(
                                color: appearance.actionAccent,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ], key: const Key('appearance-accent-section')),
            for (final field in [
              (
                'messageSize',
                words(context, '正文字号', 'Text size'),
                appearance.fontSize,
                10.0,
                32.0,
              ),
              (
                'codeSize',
                words(context, '代码字号', 'Code size'),
                appearance.codeSize,
                8.0,
                28.0,
              ),
            ]) ...[
              Padding(
                padding: const EdgeInsets.only(top: 18),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        field.$2,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    Text(
                      '${field.$3.round()} px',
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              SizedBox(
                height: 28,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 8,
                    trackShape: const _AppearanceSliderTrack(),
                    activeTrackColor: appearance.actionAccent,
                    inactiveTrackColor: const Color(0xffe5e5e5),
                    thumbColor: Colors.white,
                    thumbShape: _AppearanceSliderThumb(colors.outlineVariant),
                    overlayShape: SliderComponentShape.noOverlay,
                    tickMarkShape: const RoundSliderTickMarkShape(
                      tickMarkRadius: 0,
                    ),
                  ),
                  child: Slider(
                    key: ValueKey('appearance-${field.$1}'),
                    padding: EdgeInsets.zero,
                    value: field.$3,
                    min: field.$4,
                    max: field.$5,
                    divisions: (field.$5 - field.$4).round(),
                    onChanged: (value) =>
                        model.setPresentation(field.$1, value),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            select(
              words(context, '阅读间距', 'Reading spacing'),
              appearance.density,
              {
                'compact': words(context, '紧凑', 'Compact'),
                'standard': words(context, '标准', 'Standard'),
                'relaxed': words(context, '宽松', 'Relaxed'),
              },
              (value) => model.setPresentation('density', value),
            ),
            const SizedBox(height: 16),
            Text(
              words(
                context,
                '更改即时生效，仅保存在当前设备。',
                'Changes apply immediately and are saved on this device.',
              ),
              style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
            ),
            Padding(
              key: const Key('appearance-actions'),
              padding: const EdgeInsets.only(top: 18),
              child: OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                overflowSpacing: 12,
                children: [
                  TextButton(
                    key: const Key('appearance-reset'),
                    style: TextButton.styleFrom(
                      foregroundColor: colors.primary,
                      padding: const EdgeInsets.all(8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: TextStyle(
                        fontSize: 12,
                        fontFamily: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.fontFamily,
                      ),
                    ),
                    onPressed: reset,
                    child: Text(words(context, '恢复默认设置', 'Reset settings')),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(92, 41),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      textStyle: TextStyle(
                        fontFamily: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.fontFamily,
                        fontSize: 14,
                        height: 17 / 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    onPressed: () => Navigator.pop(context),
                    child: Text(words(context, '完成', 'Done')),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}
