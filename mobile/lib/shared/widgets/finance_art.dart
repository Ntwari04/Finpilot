import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/design_tokens.dart';

/// Decorative illustrations, drawn in code so they stay sharp on any screen and add no image assets.
enum FinanceArtKind { coins, ledger, shield }

class FinanceArt extends StatelessWidget {
  const FinanceArt(this.kind, {super.key});

  final FinanceArtKind kind;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(
      child: CustomPaint(painter: _ArtPainter(kind), size: Size.infinite),
    ),
  );
}

class _ArtPainter extends CustomPainter {
  _ArtPainter(this.kind);

  final FinanceArtKind kind;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    _strips(canvas, size);
    final s = math.min(size.width, size.height);
    final c = size.center(Offset.zero);
    switch (kind) {
      case FinanceArtKind.coins:
        _coin(canvas, c + Offset(s * 0.12, -s * 0.08), s * 0.34, -0.22);
        _coin(canvas, c + Offset(-s * 0.30, s * 0.28), s * 0.15, 0.30);
        _coin(canvas, c + Offset(s * 0.34, s * 0.34), s * 0.09, -0.45);
      case FinanceArtKind.ledger:
        _cardStack(canvas, c, s);
        _coin(canvas, c + Offset(s * 0.29, -s * 0.27), s * 0.17, -0.3);
      case FinanceArtKind.shield:
        _shield(canvas, c, s);
        _coin(canvas, c + Offset(-s * 0.31, s * 0.27), s * 0.14, 0.35);
    }
  }

  /// Vertical green light strips behind the subject.
  void _strips(Canvas canvas, Size size) {
    final start = size.width * 0.66;
    final step = size.width * 0.085;
    // The strips are drawn on their own layer and faded out at the top and bottom, so they never end in an edge.
    canvas.saveLayer(Offset.zero & size, Paint());
    for (var i = 0; i < 4; i++) {
      final x = start + step * i;
      final rect = Rect.fromLTWH(x, 0, step, size.height);
      canvas.drawRect(
        rect,
        Paint()
          ..shader = const LinearGradient(
            colors: [Color(0x1800C878), Color(0x0000C878)],
          ).createShader(rect),
      );
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, size.height),
        Paint()
          ..strokeWidth = 1
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x0000C878), Color(0x6600C878), Color(0x0000C878)],
          ).createShader(rect),
      );
    }
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0x00000000),
            Color(0xFF000000),
            Color(0xFF000000),
            Color(0x00000000),
          ],
          stops: [0, 0.3, 0.6, 1],
        ).createShader(Offset.zero & size),
    );
    canvas.restore();
  }

  void _glow(Canvas canvas, Offset centre, double radius, Color color) {
    canvas.drawCircle(
      centre,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: [color, color.withValues(alpha: 0)],
        ).createShader(Rect.fromCircle(center: centre, radius: radius)),
    );
  }

  /// A thick gold coin seen slightly from the side, stamped "RF" for the Rwandan franc.
  void _coin(Canvas canvas, Offset centre, double r, double tilt) {
    _glow(canvas, centre, r * 1.7, const Color(0x33F2B325));
    canvas.save();
    canvas.translate(centre.dx, centre.dy);
    canvas.rotate(tilt);
    Rect oval(double dx, double scale) => Rect.fromCenter(
      center: Offset(dx, 0),
      width: r * 1.72 * scale,
      height: r * 2 * scale,
    );
    Paint gold(Rect rect, List<Color> colors) => Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: colors,
      ).createShader(rect);

    final depth = r * 0.26;
    for (var i = 8; i >= 1; i--) {
      final rect = oval(depth * i / 8, 1);
      canvas.drawOval(
        rect,
        gold(rect, const [AppColors.gold, AppColors.goldDeep]),
      );
    }
    final face = oval(0, 1);
    canvas.drawOval(
      face,
      gold(face, const [
        AppColors.goldLight,
        AppColors.gold,
        Color(0xFFB87C0E),
      ]),
    );
    final ring = oval(0, 0.74);
    canvas.drawOval(
      ring,
      gold(ring, const [Color(0xFFC98A12), AppColors.goldLight]),
    );
    final inner = oval(0, 0.66);
    canvas.drawOval(
      inner,
      gold(inner, const [Color(0xFFFFD35C), Color(0xFFD99A16)]),
    );
    for (final (offset, color) in [
      (const Offset(1.5, 2), AppColors.goldDeep),
      (Offset.zero, const Color(0xFFFFF0BF)),
    ]) {
      final mark = TextPainter(
        text: TextSpan(
          text: 'RF',
          style: TextStyle(
            fontFamily: 'Outfit',
            fontSize: r * 0.62,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      mark.paint(canvas, Offset(-mark.width / 2, -mark.height / 2) + offset);
    }
    canvas.restore();
  }

  void _cardStack(Canvas canvas, Offset c, double s) {
    _glow(canvas, c, s * 0.6, const Color(0x3300C878));
    void card(Offset offset, double angle, List<Color> colors, bool detail) {
      canvas.save();
      canvas.translate(c.dx + offset.dx, c.dy + offset.dy);
      canvas.rotate(angle);
      final rect = Rect.fromCenter(
        center: Offset.zero,
        width: s * 0.68,
        height: s * 0.44,
      );
      final shape = RRect.fromRectAndRadius(rect, Radius.circular(s * 0.06));
      canvas.drawRRect(
        shape,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: colors,
          ).createShader(rect),
      );
      canvas.drawRRect(
        shape,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = const Color(0x5500C878),
      );
      if (detail) {
        final line = Paint()
          ..strokeCap = StrokeCap.round
          ..strokeWidth = s * 0.022
          ..color = const Color(0x66FFFFFF);
        final left = rect.left + s * 0.07;
        canvas.drawLine(
          Offset(left, rect.top + s * 0.09),
          Offset(left + s * 0.22, rect.top + s * 0.09),
          line,
        );
        final path = Path()..moveTo(left, rect.bottom - s * 0.09);
        const heights = [0.10, 0.07, 0.17, 0.13, 0.24];
        for (var i = 0; i < heights.length; i++) {
          path.lineTo(left + s * 0.135 * i, rect.bottom - s * heights[i]);
        }
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = s * 0.016
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.round
            ..color = AppColors.primary,
        );
      }
      canvas.restore();
    }

    card(Offset(-s * 0.06, -s * 0.14), -0.22, const [
      Color(0xFF12301F),
      Color(0xFF0A130D),
    ], false);
    card(Offset(0, s * 0.02), -0.10, const [
      Color(0xFF1B4A2F),
      Color(0xFF101A14),
    ], true);
  }

  void _shield(Canvas canvas, Offset c, double s) {
    _glow(canvas, c, s * 0.6, const Color(0x4000C878));
    Path shield(double scale, Offset o) {
      final w = s * 0.56 * scale;
      final h = s * 0.66 * scale;
      final x = c.dx + o.dx;
      final y = c.dy + o.dy;
      return Path()
        ..moveTo(x, y - h / 2)
        ..lineTo(x + w / 2, y - h * 0.32)
        ..lineTo(x + w / 2, y + h * 0.04)
        ..cubicTo(
          x + w / 2,
          y + h * 0.28,
          x + w * 0.24,
          y + h * 0.42,
          x,
          y + h / 2,
        )
        ..cubicTo(
          x - w * 0.24,
          y + h * 0.42,
          x - w / 2,
          y + h * 0.28,
          x - w / 2,
          y + h * 0.04,
        )
        ..lineTo(x - w / 2, y - h * 0.32)
        ..close();
    }

    Paint fill(List<Color> colors) => Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: colors,
      ).createShader(Rect.fromCircle(center: c, radius: s * 0.4));

    canvas.drawPath(
      shield(1, Offset(s * 0.035, s * 0.02)),
      fill(const [Color(0xFF0E5C36), Color(0xFF04180E)]),
    );
    canvas.drawPath(
      shield(1, Offset.zero),
      fill(const [Color(0xFF35E39D), AppColors.secondary, Color(0xFF0B3D25)]),
    );
    canvas.drawPath(
      shield(0.76, Offset.zero),
      fill(const [Color(0xFF12301F), Color(0xFF07100B)]),
    );
    canvas.drawPath(
      Path()
        ..moveTo(c.dx - s * 0.11, c.dy)
        ..lineTo(c.dx - s * 0.025, c.dy + s * 0.085)
        ..lineTo(c.dx + s * 0.13, c.dy - s * 0.085),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.045
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = AppColors.primary,
    );
  }

  @override
  bool shouldRepaint(_ArtPainter old) => old.kind != kind;
}
