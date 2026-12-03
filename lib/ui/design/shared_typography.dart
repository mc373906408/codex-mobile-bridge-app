import 'package:flutter/material.dart';

/// The fixed Bridge WebKit surface uses CSS pixels under Dynamic Type. Capture
/// this theme across routes so shared dialogs use the same geometry as the page.
/// Native-only screens keep the device text scaler; chat/code sizes stay editable
/// through ChatAppearance and do not depend on this system scaling override.
class BridgeSharedTypography extends InheritedTheme {
  BridgeSharedTypography({
    super.key,
    this.enabled = true,
    required Widget child,
  }) : super(
         child: Builder(
           builder: (context) {
             final base = Theme.of(context);
             final nativeScaler = MediaQuery.textScalerOf(context);
             return _NativeTypography(
               theme: base,
               textScaler: nativeScaler,
               child: Theme(
                 data: enabled
                     ? base.copyWith(
                         textTheme: base.textTheme.apply(
                           letterSpacingFactor: 0,
                         ),
                         primaryTextTheme: base.primaryTextTheme.apply(
                           letterSpacingFactor: 0,
                         ),
                       )
                     : base,
                 child: MediaQuery(
                   data: MediaQuery.of(context).copyWith(
                     textScaler: enabled ? TextScaler.noScaling : nativeScaler,
                   ),
                   child: child,
                 ),
               ),
             );
           },
         ),
       );

  final bool enabled;

  /// App-level navigation remains native even while shared chat pages use CSS
  /// typography. Restore the values captured before this inherited theme.
  static Widget native(BuildContext context, {required Widget child}) {
    final original = context
        .dependOnInheritedWidgetOfExactType<_NativeTypography>();
    return Theme(
      data: original?.theme ?? Theme.of(context),
      child: MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: original?.textScaler ?? MediaQuery.textScalerOf(context),
        ),
        child: child,
      ),
    );
  }

  @override
  bool updateShouldNotify(BridgeSharedTypography oldWidget) =>
      oldWidget.enabled != enabled;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      BridgeSharedTypography(enabled: enabled, child: child);
}

class _NativeTypography extends InheritedWidget {
  const _NativeTypography({
    required this.theme,
    required this.textScaler,
    required super.child,
  });
  final ThemeData theme;
  final TextScaler textScaler;

  @override
  bool updateShouldNotify(_NativeTypography oldWidget) =>
      oldWidget.theme != theme || oldWidget.textScaler != textScaler;
}
