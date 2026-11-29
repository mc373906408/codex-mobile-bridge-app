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
             return Theme(
               data: enabled
                   ? base.copyWith(
                       textTheme: base.textTheme.apply(letterSpacingFactor: 0),
                       primaryTextTheme: base.primaryTextTheme.apply(
                         letterSpacingFactor: 0,
                       ),
                     )
                   : base,
               child: MediaQuery(
                 data: MediaQuery.of(context).copyWith(
                   textScaler: enabled
                       ? TextScaler.noScaling
                       : MediaQuery.textScalerOf(context),
                 ),
                 child: child,
               ),
             );
           },
         ),
       );

  final bool enabled;

  @override
  bool updateShouldNotify(BridgeSharedTypography oldWidget) =>
      oldWidget.enabled != enabled;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      BridgeSharedTypography(enabled: enabled, child: child);
}
