import 'package:flutter/material.dart';

/// Mézescsupor (Honey Pot) vektoros ikon:
/// Hasas kerámiacsupor peremmel, két kis oldalfüllel, a peremről lecsurgó mézhullámmal
/// és a csupor közepén mézcseppel – 18–20 px-es térképi méretben is tűéles sziluettel.
class HoneyPotIcon extends StatelessWidget {
  final double size;
  final Color? color;

  const HoneyPotIcon({
    super.key,
    this.size = 22.0,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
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

class _HoneyPotPainter extends CustomPainter {
  final Color color;

  _HoneyPotPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final double scale = size.width / 48.0;
    canvas.save();
    canvas.scale(scale, scale);

    final Paint paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    // 1. Csupor alapforma: felső perem + hasas bödön test
    Path pot = Path();

    // Vastag, lekerekített csuporperem
    pot.addRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(10.5, 5.5, 27.0, 6.8),
        const Radius.circular(3.4),
      ),
    );

    // Kerekded, hasas csuportest
    final Path belly = Path()
      ..moveTo(13.5, 11.5)
      ..cubicTo(5.8, 17.5, 5.8, 36.8, 14.5, 43.2)
      ..quadraticBezierTo(24.0, 44.8, 33.5, 43.2)
      ..cubicTo(42.2, 36.8, 42.2, 17.5, 34.5, 11.5)
      ..close();
    pot = Path.combine(PathOperation.union, pot, belly);

    // Két kis hagyományos oldalfül a csupor vállán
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

    // 2. Perem alól lecsurgó sűrű mézhullám kontúr-kivágás (negatív tér, 3.0 egység vastag)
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

    // 3. Középső mézcsepp szimbólum a csupor hasán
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
