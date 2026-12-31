// Custom vector candy icon and 5-level syrup feeder status color/label helpers.
// Used across hive cards, tower views, and feeder detail panels to visualize
// syrup reservoir status (including blinking red emergency pump lockout).

import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Returns the semantic color corresponding to a 5-level syrup feeder [status]
/// (`green`, `yellow`, `orange`, `red`, `blinking_red`, or `off`).
Color getSyrupStatusColor(String status) {
  switch (status.toLowerCase()) {
    case 'green':
      return const Color(0xFF00E676); // Bright green (OK, level > 50%)
    case 'yellow':
      return const Color(0xFFFFD600); // Yellow (Warning, 20-50%)
    case 'orange':
      return const Color(0xFFFF9100); // Orange (Low < 20% / SZTOJ waiting)
    case 'red':
      return const Color(0xFFFF1744); // Red (Empty feeder / Ready for refill)
    case 'blinking_red':
      return const Color(0xFFFF0033); // Blinking red (Emergency stop, timeout, pump disabled)
    case 'off':
      return Colors.blueGrey; // Disabled / off
    default:
      return const Color(0xFF00E676);
  }
}

/// Returns a human-readable Hungarian status label for the given syrup feeder [status].
String getSyrupStatusLabel(String status) {
  switch (status.toLowerCase()) {
    case 'green':
      return 'Zöld: Normál (OK)';
    case 'yellow':
      return 'Sárga: Alacsony szint';
    case 'orange':
      return 'Narancs: Utántöltésre vár / SZTOJ';
    case 'red':
      return 'Piros: Üres etető (Töltésre kész)';
    case 'blinking_red':
      return 'VILLOGÓ PIROS: Szivattyú TILTVA!';
    case 'off':
      return 'Kikapcsolva';
    default:
      return 'Normál';
  }
}

/// Vector wrapped-candy icon representing the syrup feeder.
/// Automatically resolves status color from [status] (unless [color] is explicitly set)
/// and blinks when [status] is `'blinking_red'` and [animateBlink] is true.
class CandyIcon extends StatefulWidget {
  /// Width and height of the square icon canvas.
  final double size;

  /// Explicit override color; if null, falls back to [status] color or amberAccent.
  final Color? color;

  /// Optional feeder status string (`green`, `yellow`, `orange`, `red`, `blinking_red`, `off`).
  final String? status;

  /// Whether `'blinking_red'` should animate opacity continuously.
  final bool animateBlink;

  const CandyIcon({
    super.key,
    this.size = 24.0,
    this.color,
    this.status,
    this.animateBlink = true,
  });

  @override
  State<CandyIcon> createState() => _CandyIconState();
}

class _CandyIconState extends State<CandyIcon>
    with SingleTickerProviderStateMixin {
  AnimationController? _blinkController;
  Animation<double>? _blinkAnimation;

  @override
  void initState() {
    super.initState();
    _checkBlinkState();
  }

  @override
  void didUpdateWidget(covariant CandyIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Start or stop blinking whenever the status prop changes.
    if (oldWidget.status != widget.status) {
      _checkBlinkState();
    }
  }

  /// Synchronizes the repeating opacity animation controller with the current blink state.
  void _checkBlinkState() {
    final bool isBlinkingRed = (widget.status == 'blinking_red');
    if (isBlinkingRed && widget.animateBlink) {
      if (_blinkController == null) {
        _blinkController = AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 380),
        )..repeat(reverse: true);
        _blinkAnimation = Tween<double>(begin: 0.15, end: 1.0).animate(
          CurvedAnimation(parent: _blinkController!, curve: Curves.easeInOut),
        );
      }
    } else {
      _blinkController?.dispose();
      _blinkController = null;
      _blinkAnimation = null;
    }
  }

  @override
  void dispose() {
    _blinkController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final baseColor = widget.color ??
        (widget.status != null ? getSyrupStatusColor(widget.status!) : Colors.amberAccent);

    if (_blinkAnimation != null) {
      return AnimatedBuilder(
        animation: _blinkAnimation!,
        builder: (context, child) {
          return Opacity(
            opacity: _blinkAnimation!.value,
            child: child,
          );
        },
        child: CustomPaint(
          size: Size(widget.size, widget.size),
          painter: _CandyPainter(color: baseColor),
        ),
      );
    }

    return CustomPaint(
      size: Size(widget.size, widget.size),
      painter: _CandyPainter(color: baseColor),
    );
  }
}

/// CustomPainter that draws a tilted wrapped candy with pleated side wrappers,
/// diagonal white stripes, highlight sheen, and twist-knot accents.
class _CandyPainter extends CustomPainter {
  final Color color;

  _CandyPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final double cx = w / 2.0;
    final double cy = h / 2.0;

    canvas.save();
    // Apply a slight 15-degree counter-clockwise tilt for a playful wrapped-candy look.
    canvas.translate(cx, cy);
    canvas.rotate(-math.pi / 12.0);
    canvas.translate(-cx, -cy);

    // Configure fill, outline, fold, stripe, and knot paints scaled to icon size.
    final Paint fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final Paint darkOutline = Paint()
      ..color = Colors.black.withAlpha(90)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.0, w * 0.04)
      ..strokeJoin = StrokeJoin.round;

    final Paint wrapperFoldPaint = Paint()
      ..color = Colors.black.withAlpha(45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(0.8, w * 0.03);

    final Paint whiteStripePaint = Paint()
      ..color = Colors.white.withAlpha(220)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = math.max(1.5, w * 0.08);

    final Paint knotPaint = Paint()
      ..color = Colors.white.withAlpha(180)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.0, w * 0.04);

    // 1. Left wrapper wing (classic pleated / twisted tail).
    final double leftKnotX = cx - w * 0.22;
    final Path leftWrapper = Path();
    leftWrapper.moveTo(leftKnotX, cy - h * 0.08);
    leftWrapper.lineTo(cx - w * 0.46, cy - h * 0.32); // top peak
    leftWrapper.lineTo(cx - w * 0.40, cy - h * 0.16); // upper wave
    leftWrapper.lineTo(cx - w * 0.48, cy);             // center peak
    leftWrapper.lineTo(cx - w * 0.40, cy + h * 0.16); // lower wave
    leftWrapper.lineTo(cx - w * 0.46, cy + h * 0.32); // bottom peak
    leftWrapper.lineTo(leftKnotX, cy + h * 0.08);
    leftWrapper.close();

    canvas.drawPath(leftWrapper, fillPaint);
    canvas.drawPath(leftWrapper, darkOutline);
    // Draw crease lines radiating from the left twist knot.
    canvas.drawLine(Offset(leftKnotX, cy), Offset(cx - w * 0.42, cy - h * 0.14), wrapperFoldPaint);
    canvas.drawLine(Offset(leftKnotX, cy), Offset(cx - w * 0.44, cy), wrapperFoldPaint);
    canvas.drawLine(Offset(leftKnotX, cy), Offset(cx - w * 0.42, cy + h * 0.14), wrapperFoldPaint);

    // 2. Right wrapper wing (mirrored pleated tail).
    final double rightKnotX = cx + w * 0.22;
    final Path rightWrapper = Path();
    rightWrapper.moveTo(rightKnotX, cy - h * 0.08);
    rightWrapper.lineTo(cx + w * 0.46, cy - h * 0.32); // top peak
    rightWrapper.lineTo(cx + w * 0.40, cy - h * 0.16); // upper wave
    rightWrapper.lineTo(cx + w * 0.48, cy);             // center peak
    rightWrapper.lineTo(cx + w * 0.40, cy + h * 0.16); // lower wave
    rightWrapper.lineTo(cx + w * 0.46, cy + h * 0.32); // bottom peak
    rightWrapper.lineTo(rightKnotX, cy + h * 0.08);
    rightWrapper.close();

    canvas.drawPath(rightWrapper, fillPaint);
    canvas.drawPath(rightWrapper, darkOutline);
    // Draw crease lines radiating from the right twist knot.
    canvas.drawLine(Offset(rightKnotX, cy), Offset(cx + w * 0.42, cy - h * 0.14), wrapperFoldPaint);
    canvas.drawLine(Offset(rightKnotX, cy), Offset(cx + w * 0.44, cy), wrapperFoldPaint);
    canvas.drawLine(Offset(rightKnotX, cy), Offset(cx + w * 0.42, cy + h * 0.14), wrapperFoldPaint);

    // 3. Center candy body (rounded pill-shaped bonbon).
    final Rect bodyRect = Rect.fromCenter(
      center: Offset(cx, cy),
      width: w * 0.50,
      height: h * 0.48,
    );
    final RRect bodyRRect = RRect.fromRectAndRadius(
      bodyRect,
      Radius.circular(h * 0.24),
    );

    canvas.drawRRect(bodyRRect, fillPaint);

    // 4. Bold diagonal white stripes clipped to the candy body.
    canvas.save();
    canvas.clipRRect(bodyRRect);

    // Three diagonal stripes across the candy body.
    canvas.drawLine(
      Offset(cx - w * 0.16, cy + h * 0.30),
      Offset(cx - w * 0.02, cy - h * 0.30),
      whiteStripePaint,
    );
    canvas.drawLine(
      Offset(cx - w * 0.04, cy + h * 0.30),
      Offset(cx + w * 0.10, cy - h * 0.30),
      whiteStripePaint,
    );
    canvas.drawLine(
      Offset(cx + w * 0.08, cy + h * 0.30),
      Offset(cx + w * 0.22, cy - h * 0.30),
      whiteStripePaint,
    );

    // Top specular highlight line.
    final Paint shinePaint = Paint()
      ..color = Colors.white.withAlpha(140)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = math.max(1.0, w * 0.04);
    canvas.drawLine(
      Offset(cx - w * 0.15, cy - h * 0.15),
      Offset(cx + w * 0.15, cy - h * 0.15),
      shinePaint,
    );

    canvas.restore();

    // Candy body outline.
    canvas.drawRRect(bodyRRect, darkOutline);

    // 5. Twist-knot accents at both ends of the body.
    canvas.drawLine(
      Offset(leftKnotX, cy - h * 0.12),
      Offset(leftKnotX, cy + h * 0.12),
      knotPaint,
    );
    canvas.drawLine(
      Offset(rightKnotX, cy - h * 0.12),
      Offset(rightKnotX, cy + h * 0.12),
      knotPaint,
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CandyPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}
