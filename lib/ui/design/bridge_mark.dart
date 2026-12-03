import 'package:flutter/material.dart';

class BridgeMark extends StatelessWidget {
  const BridgeMark({super.key});

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/branding/desktop-${Theme.of(context).brightness == Brightness.dark ? 'dark' : 'light'}.png',
    filterQuality: FilterQuality.high,
    excludeFromSemantics: true,
  );
}
