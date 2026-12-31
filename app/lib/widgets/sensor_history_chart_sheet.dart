// Full-screen telemetry history view for a single hive, offering metric cards,
// time-window filters, summary statistics, and a custom-painted line chart.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../hive_model.dart';
import '../services/hive_repository.dart';

/// Selectable hive sensor metrics supported by [SensorHistoryChartSheet].
enum SensorChartMetric {
  /// Internal hive temperature in degrees Celsius.
  temp('Hőm.', '°C', Icons.thermostat, Colors.amber),

  /// Internal hive relative humidity percentage.
  humidity('Pára', '%', Icons.water_drop, Colors.lightBlueAccent),

  /// Hive scale weight in kilograms.
  weight('Súly', 'kg', Icons.scale, Colors.greenAccent),

  /// Acoustic zero-crossing rate (buzz frequency) in Hertz.
  zcr('Hang', 'Hz', Icons.mic, Colors.purpleAccent),

  /// Hive node battery voltage in Volts.
  battery('Akku', 'V', Icons.battery_charging_full, Colors.tealAccent);

  /// Short localized display label for the metric.
  final String label;

  /// Measurement unit string appended to formatted values.
  final String unit;

  /// Icon representing the metric on selector cards.
  final IconData icon;

  /// Accent color used for selection highlights and chart rendering.
  final Color color;

  const SensorChartMetric(this.label, this.unit, this.icon, this.color);

  /// Extracts the numeric value corresponding to this metric from a history point.
  double? extractValue(SensorHistoryPoint p) {
    switch (this) {
      case SensorChartMetric.temp:
        return p.temp;
      case SensorChartMetric.humidity:
        return p.humidity;
      case SensorChartMetric.weight:
        return p.weight;
      case SensorChartMetric.zcr:
        return p.zcr;
      case SensorChartMetric.battery:
        return p.batteryVoltage;
    }
  }

  /// Formats a numeric value using metric-specific precision and [unit].
  String formatValue(double v) {
    switch (this) {
      case SensorChartMetric.temp:
      case SensorChartMetric.weight:
        return '${v.toStringAsFixed(1)} $unit';
      case SensorChartMetric.humidity:
      case SensorChartMetric.zcr:
        return '${v.toStringAsFixed(0)} $unit';
      case SensorChartMetric.battery:
        return '${v.toStringAsFixed(2)} $unit';
    }
  }

  /// Formats the current live sensor reading directly from [hive].
  String formatLiveValue(HiveData hive) {
    switch (this) {
      case SensorChartMetric.temp:
        return '${hive.temp.toStringAsFixed(1)} °C';
      case SensorChartMetric.humidity:
        return '${hive.humidity.toStringAsFixed(0)} %';
      case SensorChartMetric.weight:
        return '${hive.weight.toStringAsFixed(1)} kg';
      case SensorChartMetric.zcr:
        return '${hive.zcr.toStringAsFixed(0)} Hz';
      case SensorChartMetric.battery:
        return '${hive.batteryVoltage.toStringAsFixed(2)} V';
    }
  }
}

/// Interactive chart page showing historical and live telemetry for a [HiveData].
class SensorHistoryChartSheet extends StatefulWidget {
  /// Target hive whose telemetry history is plotted.
  final HiveData hive;

  /// Repository supplying stored sensor history points and change notifications.
  final HiveRepository repository;

  /// Metric selected when the sheet first opens.
  final SensorChartMetric initialMetric;

  /// Creates a [SensorHistoryChartSheet] for [hive] backed by [repository].
  const SensorHistoryChartSheet({
    super.key,
    required this.hive,
    required this.repository,
    this.initialMetric = SensorChartMetric.temp,
  });

  /// Pushes [SensorHistoryChartSheet] onto the current [Navigator] stack.
  static Future<void> open(
    BuildContext context,
    HiveData hive,
    HiveRepository repository, {
    SensorChartMetric initialMetric = SensorChartMetric.temp,
  }) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SensorHistoryChartSheet(
          hive: hive,
          repository: repository,
          initialMetric: initialMetric,
        ),
      ),
    );
  }

  @override
  State<SensorHistoryChartSheet> createState() =>
      _SensorHistoryChartSheetState();
}

// Manages the active metric selection and time-window filter state.
class _SensorHistoryChartSheetState extends State<SensorHistoryChartSheet> {
  late SensorChartMetric _selectedMetric;
  // Time window in hours (24 | 168 | 720 | 8760 | 0 for all); defaults to 7 days.
  int _selectedRangeHours = 168;

  @override
  void initState() {
    super.initState();
    _selectedMetric = widget.initialMetric;
  }

  // Filters stored sensor history by the selected time range, appends the live
  // reading if significantly newer than the latest sample, and sorts ascending.
  List<({DateTime time, double value})> _buildSeries() {
    final allPoints = widget.repository.getSensorHistoryForHive(widget.hive.id);
    final DateTime now = DateTime.now();
    final DateTime? cutoff = _selectedRangeHours > 0
        ? now.subtract(Duration(hours: _selectedRangeHours))
        : null;

    // Collect valid, finite points within the active time cutoff.
    final List<({DateTime time, double value})> series = [];
    for (final p in allPoints) {
      if (cutoff != null && p.timestamp.isBefore(cutoff)) continue;
      final val = _selectedMetric.extractValue(p);
      if (val != null && val.isFinite) {
        series.add((time: p.timestamp, value: val));
      }
    }

    // Include the live hive reading if non-zero (except temp != 0) and at least 5 min newer.
    final double? liveVal = switch (_selectedMetric) {
      SensorChartMetric.temp =>
        widget.hive.temp != 0 ? widget.hive.temp : null,
      SensorChartMetric.humidity =>
        widget.hive.humidity > 0 ? widget.hive.humidity : null,
      SensorChartMetric.weight =>
        widget.hive.weight > 0 ? widget.hive.weight : null,
      SensorChartMetric.zcr => widget.hive.zcr > 0 ? widget.hive.zcr : null,
      SensorChartMetric.battery =>
        widget.hive.batteryVoltage > 0 ? widget.hive.batteryVoltage : null,
    };
    if (liveVal != null &&
        (series.isEmpty || now.difference(series.last.time).inMinutes >= 5)) {
      series.add((time: now, value: liveVal));
    }

    // Ensure chronological ordering from oldest to newest before plotting.
    series.sort((a, b) => a.time.compareTo(b.time));
    return series;
  }

  @override
  Widget build(BuildContext context) {
    // Rebuild automatically whenever new sensor points arrive in the repository.
    return ListenableBuilder(
      listenable: widget.repository,
      builder: (context, _) {
        final series = _buildSeries();
        final metric = _selectedMetric;

        // Compute min, max, and average statistics across the visible series.
        double? minV;
        double? maxV;
        double avgV = 0;
        if (series.isNotEmpty) {
          minV = series.first.value;
          maxV = series.first.value;
          double sum = 0;
          for (final s in series) {
            if (s.value < minV!) minV = s.value;
            if (s.value > maxV!) maxV = s.value;
            sum += s.value;
          }
          avgV = sum / series.length;
        }

        return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF111827),
        foregroundColor: Colors.white,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${widget.hive.name} – ${metric.label}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              'Tárolt mérési pontok: ${series.length} db',
              style: const TextStyle(color: Colors.white54, fontSize: 11.5),
            ),
          ],
        ),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Responsive 2-column sensor selector cards so nothing overflows horizontally.
              LayoutBuilder(
                builder: (context, constraints) {
                  const double spacing = 8;
                  final double cardWidth = (constraints.maxWidth - spacing) / 2;
                  return Wrap(
                    spacing: spacing,
                    runSpacing: spacing,
                    children: SensorChartMetric.values.map((m) {
                      final bool selected = m == _selectedMetric;
                      return SizedBox(
                        width: cardWidth,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => setState(() => _selectedMetric = m),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: selected
                                  ? m.color.withAlpha(42)
                                  : const Color(0xFF1E293B),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: selected ? m.color : Colors.white12,
                                width: selected ? 1.8 : 1.0,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(m.icon, color: m.color, size: 20),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        m.label,
                                        style: TextStyle(
                                          color: selected
                                              ? m.color
                                              : Colors.white60,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      FittedBox(
                                        fit: BoxFit.scaleDown,
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          m.formatLiveValue(widget.hive),
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 14,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  );
                },
              ),
              const SizedBox(height: 12),

              // Time-range selector row (Daily / Weekly / Monthly / Yearly / All).
              Row(
                children: [
                  _rangeChip(24, 'Napi'),
                  const SizedBox(width: 6),
                  _rangeChip(168, 'Heti'),
                  const SizedBox(width: 6),
                  _rangeChip(720, 'Havi'),
                  const SizedBox(width: 6),
                  _rangeChip(8760, 'Éves'),
                  const SizedBox(width: 6),
                  _rangeChip(0, 'Összes'),
                ],
              ),
              const SizedBox(height: 12),

              // Summary statistics strip (Min, Avg, Max, Latest).
              if (series.isNotEmpty) ...[
                Row(
                  children: [
                    _statTile('Min', metric.formatValue(minV!), Colors.white70),
                    const SizedBox(width: 8),
                    _statTile('Átlag', metric.formatValue(avgV), metric.color),
                    const SizedBox(width: 8),
                    _statTile('Max', metric.formatValue(maxV!), Colors.white70),
                    const SizedBox(width: 8),
                    _statTile(
                      'Aktuális',
                      metric.formatValue(series.last.value),
                      metric.color,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],

              // Line chart container filling the remaining vertical space.
              Expanded(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 16, 14, 14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: series.isEmpty
                      ? const Center(
                          child: Text(
                            'Még nincs tárolt szenzoradat ebben az időszakban.\nA kaptármonitor és a szinkronizálás automatikusan gyűjti a méréseket.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white54,
                              fontSize: 13,
                            ),
                          ),
                        )
                      : CustomPaint(
                          painter: _SensorLineChartPainter(
                            series: series,
                            color: metric.color,
                            formatValue: metric.formatValue,
                          ),
                          child: const SizedBox.expand(),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
      },
    );
  }

  // Builds a single selectable time-range chip updating `_selectedRangeHours`.
  Widget _rangeChip(int hours, String label) {
    final bool selected = _selectedRangeHours == hours;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => setState(() => _selectedRangeHours = hours),
        child: Container(
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? Colors.amberAccent.withAlpha(45)
                : const Color(0xFF1E293B),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? Colors.amberAccent : Colors.white24,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? Colors.amberAccent : Colors.white70,
              fontWeight: FontWeight.bold,
              fontSize: 12,
            ),
          ),
        ),
      ),
    );
  }

  // Builds a compact summary metric tile (e.g., Min, Avg, Max, Current).
  Widget _statTile(String title, String value, Color valueColor) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white12),
        ),
        child: Column(
          children: [
            Text(
              title,
              style: const TextStyle(color: Colors.white54, fontSize: 10.5),
            ),
            const SizedBox(height: 3),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                style: TextStyle(
                  color: valueColor,
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// CustomPainter rendering a padded, gradient-filled time-series line chart
// with horizontal gridlines, Y-axis value labels, and boundary timestamps.
class _SensorLineChartPainter extends CustomPainter {
  final List<({DateTime time, double value})> series;
  final Color color;
  final String Function(double) formatValue;

  _SensorLineChartPainter({
    required this.series,
    required this.color,
    required this.formatValue,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const double leftPad = 52;
    const double bottomPad = 24;
    const double topPad = 10;
    const double rightPad = 10;

    // Inner plotting rectangle reserving space for Y-axis labels and X-axis timestamps.
    final Rect plot = Rect.fromLTWH(
      leftPad,
      topPad,
      math.max(1, size.width - leftPad - rightPad),
      math.max(1, size.height - topPad - bottomPad),
    );

    // Determine Y bounds and pad flat or narrow ranges to prevent zero-division.
    double minV = series.first.value;
    double maxV = series.first.value;
    for (final s in series) {
      if (s.value < minV) minV = s.value;
      if (s.value > maxV) maxV = s.value;
    }
    if ((maxV - minV).abs() < 0.001) {
      minV -= 1.0;
      maxV += 1.0;
    } else {
      final double pad = (maxV - minV) * 0.12;
      minV -= pad;
      maxV += pad;
    }

    // Draw 5 horizontal gridlines with right-aligned Y-axis value labels.
    final Paint gridPaint = Paint()
      ..color = Colors.white12
      ..strokeWidth = 1;

    const textStyle = TextStyle(color: Colors.white54, fontSize: 10);
    for (int i = 0; i <= 4; i++) {
      final double frac = i / 4.0;
      final double y = plot.bottom - frac * plot.height;
      canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), gridPaint);
      final double v = minV + frac * (maxV - minV);
      final tp = TextPainter(
        text: TextSpan(text: formatValue(v), style: textStyle),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: leftPad - 4);
      tp.paint(canvas, Offset(leftPad - tp.width - 6, y - tp.height / 2));
    }

    // Project (timestamp, value) samples into plot coordinates.
    final int startMs = series.first.time.millisecondsSinceEpoch;
    final int endMs = series.last.time.millisecondsSinceEpoch;
    final int spanMs = math.max(1, endMs - startMs);

    final List<Offset> pts = series.map((s) {
      final double x = series.length == 1
          ? plot.center.dx
          : plot.left +
              ((s.time.millisecondsSinceEpoch - startMs) / spanMs) * plot.width;
      final double y =
          plot.bottom - ((s.value - minV) / (maxV - minV)) * plot.height;
      return Offset(x, y);
    }).toList();

    // Render vertical gradient area fill beneath the series polyline.
    if (pts.length > 1) {
      final Path fillPath = Path()..moveTo(pts.first.dx, plot.bottom);
      for (final p in pts) {
        fillPath.lineTo(p.dx, p.dy);
      }
      fillPath
        ..lineTo(pts.last.dx, plot.bottom)
        ..close();

      final Paint fillPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withAlpha(80), color.withAlpha(8)],
        ).createShader(plot);
      canvas.drawPath(fillPath, fillPaint);

      final Path linePath = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (int i = 1; i < pts.length; i++) {
        linePath.lineTo(pts[i].dx, pts[i].dy);
      }
      canvas.drawPath(
        linePath,
        Paint()
          ..color = color
          ..strokeWidth = 2.4
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    // Draw sample markers, downsampling to at most ~40 dots while always keeping the last point.
    final Paint dotPaint = Paint()..color = color;
    final Paint dotBorder = Paint()
      ..color = const Color(0xFF0F172A)
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;

    final int step = pts.length > 40 ? (pts.length / 40).ceil() : 1;
    for (int i = 0; i < pts.length; i += step) {
      canvas.drawCircle(pts[i], pts.length == 1 ? 5.5 : 3.5, dotPaint);
      canvas.drawCircle(pts[i], pts.length == 1 ? 5.5 : 3.5, dotBorder);
    }
    if (pts.length > 1 && (pts.length - 1) % step != 0) {
      canvas.drawCircle(pts.last, 3.5, dotPaint);
      canvas.drawCircle(pts.last, 3.5, dotBorder);
    }

    // Paint start and end timestamps along the bottom axis.
    String fmtTime(DateTime dt) =>
        '${dt.month.toString().padLeft(2, '0')}.${dt.day.toString().padLeft(2, '0')} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

    final tpStart = TextPainter(
      text: TextSpan(text: fmtTime(series.first.time), style: textStyle),
      textDirection: TextDirection.ltr,
    )..layout();
    tpStart.paint(canvas, Offset(plot.left, plot.bottom + 6));

    if (series.length > 1) {
      final tpEnd = TextPainter(
        text: TextSpan(text: fmtTime(series.last.time), style: textStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      tpEnd.paint(canvas, Offset(plot.right - tpEnd.width, plot.bottom + 6));
    }
  }

  @override
  bool shouldRepaint(covariant _SensorLineChartPainter oldDelegate) {
    if (oldDelegate.color != color) return true;
    if (oldDelegate.series.length != series.length) return true;
    if (series.isEmpty) return false;
    return oldDelegate.series.first.time != series.first.time ||
        oldDelegate.series.last.time != series.last.time ||
        oldDelegate.series.last.value != series.last.value;
  }
}
