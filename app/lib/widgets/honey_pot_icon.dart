// Vector icon widget representing a traditional ceramic honey pot.
// Designed to remain crisp even at small 18-20 px map-marker sizes by using
// high-contrast negative-space cutouts for the rim drip and central drop.

import 'package:flutter/material.dart';

/// Custom-painted vector honey pot icon featuring a rounded rim, bulbous body,
/// dual side handles ("ears"), dripping honey wave, and a centered honey drop.
class HoneyPotIcon extends StatelessWidget {
  /// Icon width and height in logical pixels.
  final double size;

  /// Optional foreground color; falls back to [IconTheme] or white.
  final Color? color;

  /// Creates a [HoneyPotIcon] with the given [size] and optional [color].
  const HoneyPotIcon({
    super.key,
    this.size = 22.0,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    // Resolve the effective paint color from explicit prop, theme, or white.
    final Color effectiveColor =
        color ?? IconTheme.of(context).color ?? Colors.white;

    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        size: Size(size, size),
        painter: _HoneyPotPainter(color: effectiveColor),
      ),
    );
  }
}

/// [CustomPainter] that constructs the honey pot silhouette on a 48x48 grid
/// via constructive solid geometry (path unions and differences).
class _HoneyPotPainter extends CustomPainter {
  final Color color;

  _HoneyPotPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    // Scale the 48x48 design coordinate system uniformly to widget width.
    final double scale = size.width / 48.0;
    canvas.save();
    canvas.scale(scale, scale);

    final Paint paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    // 1. Base pot shape: rounded top rim + bulbous ceramic belly.
    Path pot = Path();

    // Thick rounded top rim.
    pot.addRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(10.5, 5.5, 27.0, 6.8),
        const Radius.circular(3.4),
      ),
    );

    // Rounded, bulbous pot body formed with symmetric cubic/quadratic curves.
    final Path belly = Path()
      ..moveTo(13.5, 11.5)
      ..cubicTo(5.8, 17.5, 5.8, 36.8, 14.5, 43.2)
      ..quadraticBezierTo(24.0, 44.8, 33.5, 43.2)
      ..cubicTo(42.2, 36.8, 42.2, 17.5, 34.5, 11.5)
      ..close();
    pot = Path.combine(PathOperation.union, pot, belly);

    // Two small traditional side ear handles on the shoulder of the pot.
    final Path leftEarOuter = Path()
      ..addOval(
        Rect.fromCenter(
          center: const Offset(7.2, 22.0),
          width: 7.6,
          height: 10.6,
        ),
      );
    final Path leftEarHole = Path()
      ..addOval(
        Rect.fromCenter(
          center: const Offset(6.3, 22.0),
          width: 3.0,
          height: 4.8,
        ),
      );
    final Path rightEarOuter = Path()
      ..addOval(
        Rect.fromCenter(
          center: const Offset(40.8, 22.0),
          width: 7.6,
          height: 10.6,
        ),
      );
    final Path rightEarHole = Path()
      ..addOval(
        Rect.fromCenter(
          center: const Offset(41.7, 22.0),
          width: 3.0,
          height: 4.8,
        ),
      );

    pot = Path.combine(PathOperation.union, pot, leftEarOuter);
    pot = Path.combine(PathOperation.union, pot, rightEarOuter);
    pot = Path.combine(PathOperation.difference, pot, leftEarHole);
    pot = Path.combine(PathOperation.difference, pot, rightEarHole);

    // 2. Wavy honey-drip contour cut out below the rim (negative space, 3.0 units thick).
    final Path dripCutout = Path()
      ..moveTo(11.8, 14.8)
      ..quadraticBezierTo(14.5, 15.0, 16.0, 18.8)
      ..quadraticBezierTo(17.8, 22.5, 19.8, 18.2)
      ..quadraticBezierTo(21.8, 14.8, 24.5, 19.5)
      ..quadraticBezierTo(27.2, 24.5, 29.8, 18.5)
      ..quadraticBezierTo(31.8, 14.8, 36.2, 14.8)
      ..lineTo(36.2, 17.8)
      ..quadraticBezierTo(32.8, 17.8, 31.2, 21.2)
      ..quadraticBezierTo(27.2, 28.2, 23.2, 21.8)
      ..quadraticBezierTo(21.8, 18.5, 20.4, 21.2)
      ..quadraticBezierTo(17.8, 25.8, 14.6, 20.8)
      ..quadraticBezierTo(13.5, 17.8, 11.8, 17.8)
      ..close();
    pot = Path.combine(PathOperation.difference, pot, dripCutout);

    // 3. Centered teardrop cutout on the belly representing a honey drop.
    final Path honeyDrop = Path()
      ..moveTo(24.0, 27.2)
      ..cubicTo(24.0, 27.2, 28.4, 32.4, 28.4, 35.4)
      ..arcToPoint(
        const Offset(19.6, 35.4),
        radius: const Radius.circular(4.4),
        clockwise: true,
      )
      ..cubicTo(19.6, 32.4, 24.0, 27.2, 24.0, 27.2)
      ..close();
    pot = Path.combine(PathOperation.difference, pot, honeyDrop);

    canvas.drawPath(pot, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _HoneyPotPainter oldDelegate) =>
      oldDelegate.color != color;
}
