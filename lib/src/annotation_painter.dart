import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'annotation_model.dart';

/// Paints a list of [AnnotationStroke]s onto [canvas].
///
/// Uses conditional `saveLayer` only when pixel-eraser strokes are present so
/// normal pen/highlighter drawing incurs zero offscreen GPU texture cost.
void paintAnnotationStrokes(
  Canvas canvas,
  Size size,
  List<AnnotationStroke> strokes, {
  AnnotationStroke? activeStroke,
}) {
  final hasActive = activeStroke != null && activeStroke.points.isNotEmpty;
  if (strokes.isEmpty && !hasActive) return;

  final needsLayer =
      strokes.any((s) => s.isPixelEraser) ||
      (hasActive && activeStroke.isPixelEraser);

  if (needsLayer) {
    canvas.saveLayer(Offset.zero & size, Paint());
  }

  for (final stroke in strokes) {
    _paintSingleStroke(canvas, stroke);
  }
  if (hasActive) {
    _paintSingleStroke(canvas, activeStroke);
  }

  if (needsLayer) {
    canvas.restore();
  }
}

void _paintSingleStroke(Canvas canvas, AnnotationStroke stroke) {
  final pts = stroke.points;
  if (pts.isEmpty) return;

  if (stroke.tool == AnnotationTool.eraser) {
    final paint = Paint()
      ..blendMode = BlendMode.clear
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke.baseWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    _drawSmoothUniformPath(canvas, pts, paint, stroke.baseWidth);
    return;
  }

  if (stroke.tool == AnnotationTool.highlighter) {
    final color = Color(stroke.colorValue).withValues(alpha: 0.36);
    final width = stroke.baseWidth * 3.1;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    // Drawing a single smooth path prevents overlapping self-darkening along
    // the same translucent highlighter stroke.
    _drawSmoothUniformPath(canvas, pts, paint, width);
    return;
  }

  // Pen tool.
  final color = Color(stroke.colorValue);
  if (!stroke.pressureSensitive || pts.length < 2) {
    final width = AnnotationDocument.effectiveWidth(
      stroke.baseWidth,
      pts.first.pressure,
      pressureSensitive: stroke.pressureSensitive,
    );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    _drawSmoothUniformPath(canvas, pts, paint, width);
    return;
  }

  _drawVariableWidthPenStroke(canvas, pts, color, stroke.baseWidth);
}

void _drawSmoothUniformPath(
  Canvas canvas,
  List<StrokePoint> pts,
  Paint paint,
  double width,
) {
  if (pts.length == 1) {
    final fill = Paint()
      ..color = paint.color
      ..blendMode = paint.blendMode
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawCircle(Offset(pts.first.x, pts.first.y), width * 0.5, fill);
    return;
  }

  final path = Path()..moveTo(pts.first.x, pts.first.y);
  if (pts.length == 2) {
    path.lineTo(pts[1].x, pts[1].y);
  } else {
    for (var i = 1; i < pts.length - 1; i++) {
      final curr = pts[i];
      final next = pts[i + 1];
      final midX = (curr.x + next.x) * 0.5;
      final midY = (curr.y + next.y) * 0.5;
      path.quadraticBezierTo(curr.x, curr.y, midX, midY);
    }
    final last = pts.last;
    path.lineTo(last.x, last.y);
  }
  canvas.drawPath(path, paint);
}

/// Draws a smooth pressure-sensitive ink ribbon using quadratic midpoint
/// subdivision with tapered capsule segments so thickness transitions feel
/// natural and fluid at 120Hz.
void _drawVariableWidthPenStroke(
  Canvas canvas,
  List<StrokePoint> pts,
  Color color,
  double baseWidth,
) {
  final fillPaint = Paint()
    ..color = color
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;

  double radiusAt(double pressure) =>
      AnnotationDocument.effectiveWidth(
        baseWidth,
        pressure,
        pressureSensitive: true,
      ) *
      0.5;

  // Draw start cap.
  var prevX = pts.first.x;
  var prevY = pts.first.y;
  var prevR = radiusAt(pts.first.pressure);
  canvas.drawCircle(Offset(prevX, prevY), prevR, fillPaint);

  void emitRibbonSegment(
    double x0,
    double y0,
    double r0,
    double x1,
    double y1,
    double r1,
  ) {
    final dx = x1 - x0;
    final dy = y1 - y0;
    final dist = math.sqrt(dx * dx + dy * dy);
    if (dist < 0.05) {
      if (r1 > r0) {
        canvas.drawCircle(Offset(x1, y1), r1, fillPaint);
      }
      return;
    }
    final nx = -dy / dist;
    final ny = dx / dist;
    final quad = Path()
      ..moveTo(x0 + nx * r0, y0 + ny * r0)
      ..lineTo(x1 + nx * r1, y1 + ny * r1)
      ..lineTo(x1 - nx * r1, y1 - ny * r1)
      ..lineTo(x0 - nx * r0, y0 - ny * r0)
      ..close();
    canvas.drawPath(quad, fillPaint);
    canvas.drawCircle(Offset(x1, y1), r1, fillPaint);
  }

  for (var i = 1; i < pts.length; i++) {
    final targetX = i < pts.length - 1
        ? (pts[i].x + pts[i + 1].x) * 0.5
        : pts[i].x;
    final targetY = i < pts.length - 1
        ? (pts[i].y + pts[i + 1].y) * 0.5
        : pts[i].y;
    final targetP = i < pts.length - 1
        ? (pts[i].pressure + pts[i + 1].pressure) * 0.5
        : pts[i].pressure;
    final targetR = radiusAt(targetP);
    final ctrlX = pts[i].x;
    final ctrlY = pts[i].y;
    final ctrlR = radiusAt(pts[i].pressure);

    final chord = math.sqrt(
      (targetX - prevX) * (targetX - prevX) +
          (targetY - prevY) * (targetY - prevY),
    );
    final steps = math.max(1, math.min(6, (chord / 4.0).ceil()));
    var sx0 = prevX;
    var sy0 = prevY;
    var sr0 = prevR;
    for (var s = 1; s <= steps; s++) {
      final t = s / steps;
      final inv = 1.0 - t;
      final sx1 = inv * inv * prevX + 2 * inv * t * ctrlX + t * t * targetX;
      final sy1 = inv * inv * prevY + 2 * inv * t * ctrlY + t * t * targetY;
      final sr1 = inv * inv * prevR + 2 * inv * t * ctrlR + t * t * targetR;
      emitRibbonSegment(sx0, sy0, sr0, sx1, sy1, sr1);
      sx0 = sx1;
      sy0 = sy1;
      sr0 = sr1;
    }
    prevX = targetX;
    prevY = targetY;
    prevR = targetR;
  }
}

/// Renders the entire canvas (committed strokes + active stroke + optional
/// eraser ring cursor) efficiently driven by a [Listenable] without rebuilding
/// the Flutter widget tree on every 120Hz pen move sample.
class AnnotationCanvasPainter extends CustomPainter {
  AnnotationCanvasPainter({
    required this.committedStrokes,
    required this.activeStroke,
    required this.eraserCursor,
    required this.eraserRadius,
    required this.isStrokeEraser,
    required this.accentColor,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final List<AnnotationStroke> Function() committedStrokes;
  final AnnotationStroke? Function() activeStroke;
  final Offset? Function() eraserCursor;
  final double Function() eraserRadius;
  final bool Function() isStrokeEraser;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    paintAnnotationStrokes(
      canvas,
      size,
      committedStrokes(),
      activeStroke: activeStroke(),
    );

    final cursor = eraserCursor();
    if (cursor != null) {
      final radius = eraserRadius();
      final fill = Paint()
        ..color = (isStrokeEraser()
            ? accentColor.withValues(alpha: 0.14)
            : const Color(0x22FFFFFF))
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      final outerRing = Paint()
        ..color = const Color(0xAA000000)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..isAntiAlias = true;
      final innerRing = Paint()
        ..color = isStrokeEraser() ? accentColor : const Color(0xF0FFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..isAntiAlias = true;
      canvas.drawCircle(cursor, radius, fill);
      canvas.drawCircle(cursor, radius, outerRing);
      canvas.drawCircle(cursor, radius, innerRing);
    }
  }

  @override
  bool shouldRepaint(covariant AnnotationCanvasPainter oldDelegate) =>
      oldDelegate.accentColor != accentColor;
}

/// Crisp custom vector eraser icon so the toolbar stays sharp at any DPR.
class EraserGlyph extends StatelessWidget {
  const EraserGlyph({
    super.key,
    required this.color,
    this.size = 20,
    this.strokeMode = false,
  });

  final Color color;
  final double size;
  final bool strokeMode;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _EraserGlyphPainter(color: color, strokeMode: strokeMode),
    );
  }
}

class _EraserGlyphPainter extends CustomPainter {
  const _EraserGlyphPainter({required this.color, required this.strokeMode});

  final Color color;
  final bool strokeMode;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.085
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    canvas.save();
    canvas.translate(s * 0.5, s * 0.48);
    canvas.rotate(-math.pi / 4);
    final body = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset.zero, width: s * 0.66, height: s * 0.38),
      Radius.circular(s * 0.09),
    );
    canvas.drawRRect(body, stroke);
    // Split line separating grip and rubber tip.
    canvas.drawLine(
      Offset(-s * 0.06, -s * 0.19),
      Offset(-s * 0.06, s * 0.19),
      stroke,
    );
    if (strokeMode) {
      // Fill the rubber half to visually differentiate whole-stroke eraser.
      final tipFill = Paint()
        ..color = color.withValues(alpha: 0.35)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      canvas.save();
      canvas.clipRRect(body);
      canvas.drawRect(
        Rect.fromLTRB(-s * 0.36, -s * 0.22, -s * 0.06, s * 0.22),
        tipFill,
      );
      canvas.restore();
    }
    canvas.restore();

    // Baseline under the eraser.
    canvas.drawLine(
      Offset(s * 0.20, s * 0.84),
      Offset(s * 0.84, s * 0.84),
      stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _EraserGlyphPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.strokeMode != strokeMode;
}

/// Brief, lightweight radial corner glow painted directly with alpha (no
/// `Opacity` layer allocations) when triggered by the top-right stylus swipe.
class CornerEntryRipplePainter extends CustomPainter {
  const CornerEntryRipplePainter({
    required this.progress,
    required this.accentColor,
  });

  final double progress;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0.0 || progress >= 1.0) return;
    final eased = Curves.easeOutCubic.transform(progress);
    final alpha = (1.0 - eased) * 0.55;
    final center = Offset(size.width, 0);
    final radius = 40.0 + 180.0 * eased;
    final paint = Paint()
      ..shader = ui.Gradient.radial(
        center,
        radius,
        <Color>[
          accentColor.withValues(alpha: alpha),
          accentColor.withValues(alpha: 0.0),
        ],
      );
    canvas.drawCircle(center, radius, paint);
  }

  @override
  bool shouldRepaint(covariant CornerEntryRipplePainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.accentColor != accentColor;
}
