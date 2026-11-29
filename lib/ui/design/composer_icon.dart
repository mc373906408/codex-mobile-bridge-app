import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Paths copied from the fixed Bridge reference, with Flutter-owned interaction.
class ComposerIcon extends StatelessWidget {
  const ComposerIcon(this.icon, {super.key, this.size = 18, this.name});
  final IconData icon;
  final double size;
  final String? name;

  @override
  Widget build(BuildContext context) {
    final asset =
        name ??
        switch (icon) {
          Icons.grid_view_outlined => 'more',
          Icons.shield_outlined => 'permission-custom',
          Icons.speed_outlined => 'context',
          Icons.keyboard_arrow_down || Icons.keyboard_arrow_up => 'collapse',
          Icons.add => 'attachments',
          Icons.psychology_outlined => 'model',
          Icons.pie_chart_outline => 'quota',
          Icons.view_in_ar_outlined => 'skills',
          Icons.schedule => 'queue',
          Icons.lightbulb_outline => 'plan',
          Icons.adjust_outlined => 'goal',
          Icons.arrow_upward => 'send',
          Icons.stop => 'stop',
          Icons.turn_right => 'steer',
          Icons.edit_outlined => 'edit',
          Icons.close => 'close',
          Icons.check => 'check',
          _ => null,
        };
    if (asset == null) return Icon(icon, size: size);
    final image = SvgPicture.asset(
      'assets/composer-icons/$asset.svg',
      width: size,
      height: size,
      colorFilter: ColorFilter.mode(
        IconTheme.of(context).color ??
            Theme.of(context).colorScheme.onSurfaceVariant,
        BlendMode.srcIn,
      ),
    );
    return icon == Icons.keyboard_arrow_up
        ? RotatedBox(quarterTurns: 2, child: image)
        : image;
  }
}

class ContextUsageGlyph extends StatelessWidget {
  const ContextUsageGlyph({super.key, this.value});
  final double? value;
  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(17, 17),
    painter: _ContextRing(
      value,
      Theme.of(context).colorScheme.primary,
      Theme.of(context).colorScheme.outlineVariant,
      Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );
}

class _ContextRing extends CustomPainter {
  _ContextRing(this.value, this.color, this.track, this.muted);
  final double? value;
  final Color color, track, muted;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final stroke = Paint()
      ..color = track
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * .19;
    final ring = rect.deflate(stroke.strokeWidth / 2);
    if (value == null) {
      stroke.color = muted.withValues(alpha: .65);
      for (var i = 0; i < 6; i++) {
        canvas.drawArc(
          ring,
          -math.pi / 2 + math.pi / 18 + i * math.pi / 3,
          2 * math.pi / 9,
          false,
          stroke,
        );
      }
    } else {
      canvas.drawOval(ring, stroke);
      canvas.drawArc(
        ring,
        -math.pi / 2,
        2 * math.pi * value!.clamp(0, 1),
        false,
        stroke..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_ContextRing old) =>
      old.value != value ||
      old.color != color ||
      old.track != track ||
      old.muted != muted;
}
