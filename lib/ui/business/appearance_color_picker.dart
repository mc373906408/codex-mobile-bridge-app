import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/bridge_picker.dart';
import 'common.dart';

const _colorChannel = MethodChannel('dev.waken.bridge_mobile/appearance_color');
int _pickerGeneration = 0;
bool _nativePickerOpen = false;

Future<void> chooseAppearanceColor(
  BuildContext context,
  Color initial,
  ValueChanged<String> onChanged,
) async {
  if (_nativePickerOpen) return;
  final generation = ++_pickerGeneration;
  bool current() => context.mounted && generation == _pickerGeneration;
  void changed(Object? value) {
    if (current() &&
        value is String &&
        RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) {
      onChanged(value);
    }
  }

  if (defaultTargetPlatform == TargetPlatform.iOS) {
    _nativePickerOpen = true;
    _colorChannel.setMethodCallHandler((call) async {
      if (call.method == 'changed') changed(call.arguments);
    });
    try {
      changed(
        await _colorChannel.invokeMethod<String>('choose', {
          'color': _hex(initial),
        }),
      );
      return;
    } on MissingPluginException {
      // Widget hosts and other platforms use the equivalent native Flutter form.
    } on PlatformException catch (error) {
      if (context.mounted && current()) showFailure(context, error);
      return;
    } finally {
      _nativePickerOpen = false;
      if (generation == _pickerGeneration) {
        _colorChannel.setMethodCallHandler(null);
      }
    }
  }
  if (!context.mounted || !current()) return;
  await showDialog<void>(
    context: context,
    barrierColor: const Color(0x660c1626),
    builder: (_) => _ColorPicker(initial: initial, onChanged: changed),
  );
}

String _hex(Color color) =>
    '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';

class _ColorPicker extends StatefulWidget {
  const _ColorPicker({required this.initial, required this.onChanged});
  final Color initial;
  final ValueChanged<String> onChanged;
  @override
  State<_ColorPicker> createState() => _ColorPickerState();
}

class _ColorPickerState extends State<_ColorPicker> {
  late HSVColor _value = HSVColor.fromColor(widget.initial);
  late final _hexInput = TextEditingController(text: _hex(widget.initial));
  @override
  void dispose() {
    _hexInput.dispose();
    super.dispose();
  }

  void _change(HSVColor color, {bool text = false}) {
    setState(() => _value = color);
    final value = _hex(color.toColor());
    if (!text) _hexInput.text = value;
    widget.onChanged(value);
  }

  @override
  Widget build(BuildContext context) => BridgePicker(
    title: words(context, '颜色', 'Colors'),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(words(context, '完成', 'Done')),
      ),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 56,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: _value.toColor(),
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
        for (final field in [
          (
            words(context, '色相', 'Hue'),
            _value.hue,
            360.0,
            (double value) => _change(_value.withHue(value)),
          ),
          (
            words(context, '饱和度', 'Saturation'),
            _value.saturation,
            1.0,
            (double value) => _change(_value.withSaturation(value)),
          ),
          (
            words(context, '亮度', 'Brightness'),
            _value.value,
            1.0,
            (double value) => _change(_value.withValue(value)),
          ),
        ]) ...[
          Text(field.$1),
          Slider(value: field.$2, max: field.$3, onChanged: field.$4),
        ],
        TextField(
          key: const Key('appearance-color-hex'),
          controller: _hexInput,
          decoration: const InputDecoration(labelText: 'Hex'),
          onChanged: (value) {
            if (RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) {
              _change(
                HSVColor.fromColor(
                  Color(0xff000000 | int.parse(value.substring(1), radix: 16)),
                ),
                text: true,
              );
            }
          },
        ),
      ],
    ),
  );
}
