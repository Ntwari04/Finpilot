import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/design_tokens.dart';

class ChartSeries {
  const ChartSeries({
    required this.label,
    required this.values,
    required this.color,
    this.filled = true,
  });

  final String label;
  final List<double> values;
  final Color color;
  final bool filled;
}

/// Smooth line-and-area chart with a legend. The figures are also listed as text near the chart, and [summary]
/// is what a screen reader hears.
class TrendLineChart extends StatelessWidget {
  const TrendLineChart({
    super.key,
    required this.series,
    required this.labels,
    required this.summary,
    this.height = 170,
  });

  final List<ChartSeries> series;
  final List<String> labels;
  final String summary;
  final double height;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(
      context,
    ).textTheme.labelSmall?.copyWith(color: AppColors.textMuted);
    return Semantics(
      label: summary,
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 16,
            children: [
              for (final s in series)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 14,
                      height: s.filled ? 4 : 2,
                      color: s.color,
                    ),
                    const SizedBox(width: 6),
                    Text(s.label, style: style),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: height,
            width: double.infinity,
            child: CustomPaint(painter: _LinePainter(series)),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [for (final l in labels) Text(l, style: style)],
          ),
        ],
      ),
    );
  }
}

class _LinePainter extends CustomPainter {
  _LinePainter(this.series);

  final List<ChartSeries> series;

  @override
  void paint(Canvas canvas, Size size) {
    var most = 0.0;
    for (final s in series) {
      for (final v in s.values) {
        most = math.max(most, v);
      }
    }
    final grid = Paint()
      ..color = const Color(0x22FFFFFF)
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final y = 4 + (size.height - 8) * i / 4;
      for (var x = 0.0; x < size.width; x += 7) {
        canvas.drawLine(Offset(x, y), Offset(x + 2, y), grid);
      }
    }
    if (most <= 0) return;
    for (final s in series) {
      if (s.values.isEmpty) continue;
      final points = [
        for (var i = 0; i < s.values.length; i++)
          Offset(
            s.values.length == 1
                ? size.width / 2
                : 3 + (size.width - 6) * i / (s.values.length - 1),
            size.height -
                4 -
                (size.height - 8) * (math.max(0, s.values[i]) / most),
          ),
      ];
      final path = Path()..moveTo(points.first.dx, points.first.dy);
      for (var i = 1; i < points.length; i++) {
        final a = points[i - 1];
        final b = points[i];
        final mid = (a.dx + b.dx) / 2;
        // Horizontal control points keep the curve from dipping below zero between two months.
        path.cubicTo(mid, a.dy, mid, b.dy, b.dx, b.dy);
      }
      if (s.filled) {
        final area = Path.from(path)
          ..lineTo(points.last.dx, size.height)
          ..lineTo(points.first.dx, size.height)
          ..close();
        canvas.drawPath(
          area,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                s.color.withValues(alpha: 0.30),
                s.color.withValues(alpha: 0),
              ],
            ).createShader(Offset.zero & size),
        );
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round
          ..color = s.color,
      );
      canvas.drawCircle(points.last, 5, Paint()..color = s.color);
      canvas.drawCircle(points.last, 2.2, Paint()..color = AppColors.text);
    }
  }

  @override
  bool shouldRepaint(_LinePainter old) => old.series != series;
}

/// A ring showing [fraction] of a whole, with a figure in the middle.
class RingGauge extends StatelessWidget {
  const RingGauge({
    super.key,
    required this.fraction,
    required this.center,
    required this.summary,
    this.color = AppColors.primary,
    this.size = 92,
  });

  final double fraction;
  final String center;
  final String summary;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: summary,
    excludeSemantics: true,
    child: SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _RingPainter(fraction.clamp(0.0, 1.0), color),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: FittedBox(
              child: Text(
                center,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.fraction, this.color);

  final double fraction;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width * 0.095;
    final rect = (Offset.zero & size).deflate(stroke / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      rect,
      0,
      math.pi * 2,
      false,
      paint..color = const Color(0xFF243029),
    );
    if (fraction > 0) {
      canvas.drawArc(
        rect,
        -math.pi / 2,
        math.pi * 2 * fraction,
        false,
        paint..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.fraction != fraction || old.color != color;
}
