// Vector icon widget representing a multi-story bee hive tower.
// Used in hive detail headers, map markers, and tower summary cards to visually
// indicate stacked brood, super, and bottom-board components.

import 'package:flutter/material.dart';

/// Custom-painted vector icon depicting a classic stacked hive tower:
/// overhanging roof, honey super with recessed handle, deeper brood box with
/// recessed handle, and bottom board with landing/entrance slit.
class HiveTowerIcon extends StatelessWidget {
  /// Icon width and height in logical pixels.
  final double size;

  /// Optional foreground color; falls back to the ambient [IconTheme] or amber.
  final Color? color;

  /// Creates a [HiveTowerIcon] with the given [size] and optional [color].
  const HiveTowerIcon({
    super.key,
    this.size = 24.0,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    // Resolve the effective paint color from explicit prop, theme, or default.
    final effectiveColor =
        color ?? IconTheme.of(context).color ?? Colors.amberAccent;

    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        size: Size(size, size),
        painter: _HiveTowerPainter(color: effectiveColor),
      ),
    );
  }
}

/// [CustomPainter] that renders the hive tower silhouette on a 48x48 logical grid.
class _HiveTowerPainter extends CustomPainter {
  final Color color;

  _HiveTowerPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    // Scale the 48x48 design coordinate space uniformly to match widget width.
    final double scale = size.width / 48.0;
    canvas.save();
    canvas.scale(scale, scale);

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final path = Path();

    // 1. Overhanging hive roof lid at the top of the stack.
    path.addRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(5, 4, 38, 6.5),
        const Radius.circular(2),
      ),
    );

    // 2. Upper honey super box with a subtracted recessed handhold cutout.
    var superPath = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(8, 12.5, 32, 10),
          const Radius.circular(2),
        ),
      );
    final superHandle = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(20, 16.5, 8, 2.5),
          const Radius.circular(1),
        ),
      );
    superPath = Path.combine(PathOperation.difference, superPath, superHandle);
    path.addPath(superPath, Offset.zero);

    // 3. Lower, deeper brood box with a subtracted recessed handhold cutout.
    var broodPath = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(8, 24.5, 32, 12),
          const Radius.circular(2),
        ),
      );
    final broodHandle = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(19, 29.5, 10, 2.5),
          const Radius.circular(1),
        ),
      );
    broodPath = Path.combine(PathOperation.difference, broodPath, broodHandle);
    path.addPath(broodPath, Offset.zero);

    // 4. Bottom board and landing board with a subtracted entrance slit.
    var bottomPath = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(4, 38.5, 40, 5.5),
          const Radius.circular(2),
        ),
      );
    final entranceSlit = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(14, 39.5, 20, 2),
          const Radius.circular(1),
        ),
      );
    bottomPath = Path.combine(PathOperation.difference, bottomPath, entranceSlit);
    path.addPath(bottomPath, Offset.zero);

    canvas.drawPath(path, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _HiveTowerPainter oldDelegate) =>
      oldDelegate.color != color;
}
