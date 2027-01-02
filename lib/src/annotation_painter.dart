import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'annotation_model.dart';

/// Precomputed unit-circle table for smooth round ink caps and ribbon joints
/// without per-frame trigonometry overhead.
const int _kCapSegments = 12;
final Float64List _kCapCos = _buildCapTable(isSin: false);
final Float64List _kCapSin = _buildCapTable(isSin: true);

Float64List _buildCapTable({required bool isSin}) {
  final table = Float64List(_kCapSegments + 1);
  for (var i = 0; i <= _kCapSegments; i++) {
    final angle = (2.0 * math.pi * i) / _kCapSegments;
    table[i] = isSin ? math.sin(angle) : math.cos(angle);
  }
  return table;
}

/// Paints a list of [AnnotationStroke]s onto [canvas] directly (used by
/// stateless callers or tests without an offscreen [AnnotationInkCache]).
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
    _paintSingleStrokeFast(canvas, stroke);
  }
  if (hasActive) {
    _paintSingleStrokeFast(canvas, activeStroke);
  }

  if (needsLayer) {
    canvas.restore();
  }
}

/// Paints a single stroke using at most ONE GPU draw call (either a single
/// stroked [Path] or a single pre-triangulated [ui.Vertices] mesh).
void _paintSingleStrokeFast(Canvas canvas, AnnotationStroke stroke) {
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

  final mesh = _VariableWidthStrokeMesh(baseWidth: stroke.baseWidth);
  try {
    mesh.sync(pts);
    mesh.paint(canvas, color);
  } finally {
    mesh.dispose();
  }
}

Path _buildSmoothPath(List<StrokePoint> pts) {
  final path = Path()..moveTo(pts.first.x, pts.first.y);
  if (pts.length == 2) {
    path.lineTo(pts[1].x, pts[1].y);
  } else if (pts.length > 2) {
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
  return path;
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
  canvas.drawPath(_buildSmoothPath(pts), paint);
}

/// Incremental single-mesh triangle builder for pressure-sensitive variable-width
/// pen strokes.
///
/// Instead of allocating hundreds of `Path` objects and issuing thousands of
/// `drawPath` + `drawCircle` calls per frame, this appends only the newly
/// arrived quadratic midpoint ribbon segment into a reusable [Float32List] and
/// renders the entire stroke in ONE `canvas.drawVertices` call with zero CPU
/// path tessellation.
final class _VariableWidthStrokeMesh {
  _VariableWidthStrokeMesh({required this.baseWidth});

  final double baseWidth;

  Float32List _buf = Float32List(1024);
  int _floatCount = 0;

  /// Float offset at the end of all finalized midpoint segments up through
  /// `pts[_finalizedIndex]` (exclusive of the provisional tail to `pts.last`).
  int _committedFloatCount = 0;

  /// Index of the last point whose incoming midpoint segment is finalized.
  int _finalizedCount = 0;
  double _committedX = 0.0;
  double _committedY = 0.0;
  double _committedR = 0.0;

  int _syncedPointCount = 0;
  ui.Vertices? _vertices;

  double _radiusAt(double pressure) =>
      AnnotationDocument.effectiveWidth(
        baseWidth,
        pressure,
        pressureSensitive: true,
      ) *
      0.5;

  void _ensureCapacity(int additionalFloats) {
    final needed = _floatCount + additionalFloats;
    if (needed <= _buf.length) return;
    var nextCap = _buf.length;
    while (nextCap < needed) {
      nextCap <<= 1;
    }
    final next = Float32List(nextCap);
    next.setRange(0, _floatCount, _buf);
    _buf = next;
  }

  void _emitCircle(double cx, double cy, double r) {
    if (r <= 0.05) return;
    // _kCapSegments triangles * 3 vertices * 2 floats = 6 * _kCapSegments floats.
    _ensureCapacity(_kCapSegments * 6);
    var o = _floatCount;
    final b = _buf;
    for (var i = 0; i < _kCapSegments; i++) {
      b[o++] = cx;
      b[o++] = cy;
      b[o++] = cx + _kCapCos[i] * r;
      b[o++] = cy + _kCapSin[i] * r;
      b[o++] = cx + _kCapCos[i + 1] * r;
      b[o++] = cy + _kCapSin[i + 1] * r;
    }
    _floatCount = o;
  }

  void _emitRibbonSegment(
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
        _emitCircle(x1, y1, r1);
      }
      return;
    }
    final nx = -dy / dist;
    final ny = dx / dist;
    final ax = x0 + nx * r0;
    final ay = y0 + ny * r0;
    final bx = x1 + nx * r1;
    final by = y1 + ny * r1;
    final cx = x1 - nx * r1;
    final cy = y1 - ny * r1;
    final dx0 = x0 - nx * r0;
    final dy0 = y0 - ny * r0;

    // 2 triangles for quad = 12 floats.
    _ensureCapacity(12);
    var o = _floatCount;
    final b = _buf;
    b[o++] = ax;
    b[o++] = ay;
    b[o++] = bx;
    b[o++] = by;
    b[o++] = cx;
    b[o++] = cy;
    b[o++] = ax;
    b[o++] = ay;
    b[o++] = cx;
    b[o++] = cy;
    b[o++] = dx0;
    b[o++] = dy0;
    _floatCount = o;

    _emitCircle(x1, y1, r1);
  }

  void _emitQuadraticCurve(
    double x0,
    double y0,
    double r0,
    double ctrlX,
    double ctrlY,
    double ctrlR,
    double x1,
    double y1,
    double r1,
  ) {
    final chord = math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
    final steps = math.max(1, math.min(6, (chord / 4.0).ceil()));
    var sx0 = x0;
    var sy0 = y0;
    var sr0 = r0;
    for (var s = 1; s <= steps; s++) {
      final t = s / steps;
      final inv = 1.0 - t;
      final sx1 = inv * inv * x0 + 2.0 * inv * t * ctrlX + t * t * x1;
      final sy1 = inv * inv * y0 + 2.0 * inv * t * ctrlY + t * t * y1;
      final sr1 = inv * inv * r0 + 2.0 * inv * t * ctrlR + t * t * r1;
      _emitRibbonSegment(sx0, sy0, sr0, sx1, sy1, sr1);
      sx0 = sx1;
      sy0 = sy1;
      sr0 = sr1;
    }
  }

  /// Synchronizes triangle geometry incrementally with [pts].
  void sync(List<StrokePoint> pts) {
    final len = pts.length;
    if (len == 0) return;
    if (len == _syncedPointCount && _vertices != null) return;

    // If points were replaced/shortened unexpectedly, rebuild from scratch.
    if (len < _syncedPointCount) {
      _floatCount = 0;
      _committedFloatCount = 0;
      _finalizedCount = 0;
      _syncedPointCount = 0;
    }

    if (_finalizedCount == 0) {
      final first = pts.first;
      _committedX = first.x;
      _committedY = first.y;
      _committedR = _radiusAt(first.pressure);
      _floatCount = 0;
      _emitCircle(_committedX, _committedY, _committedR);
      _committedFloatCount = _floatCount;
      _finalizedCount = 1;
    } else {
      // Discard only the previous provisional tail segment (O(1) rewind).
      _floatCount = _committedFloatCount;
    }

    // Finalize all newly stabilized midpoint curves `i = _finalizedCount .. len - 2`.
    while (_finalizedCount < len - 1) {
      final curr = pts[_finalizedCount];
      final next = pts[_finalizedCount + 1];
      final targetX = (curr.x + next.x) * 0.5;
      final targetY = (curr.y + next.y) * 0.5;
      final targetR = _radiusAt((curr.pressure + next.pressure) * 0.5);
      final ctrlR = _radiusAt(curr.pressure);
      _emitQuadraticCurve(
        _committedX,
        _committedY,
        _committedR,
        curr.x,
        curr.y,
        ctrlR,
        targetX,
        targetY,
        targetR,
      );
      _committedX = targetX;
      _committedY = targetY;
      _committedR = targetR;
      _committedFloatCount = _floatCount;
      _finalizedCount++;
    }

    // Emit the provisional tail segment to `pts.last` without advancing
    // `_committedFloatCount`, so the next pointer sample rewinds cleanly.
    if (len >= 2) {
      final last = pts[len - 1];
      final lastR = _radiusAt(last.pressure);
      _emitQuadraticCurve(
        _committedX,
        _committedY,
        _committedR,
        last.x,
        last.y,
        lastR,
        last.x,
        last.y,
        lastR,
      );
    }

    _syncedPointCount = len;
    _vertices?.dispose();
    _vertices = _floatCount >= 6
        ? ui.Vertices.raw(
            ui.VertexMode.triangles,
            Float32List.sublistView(_buf, 0, _floatCount),
          )
        : null;
  }

  void paint(Canvas canvas, Color color) {
    final vertices = _vertices;
    if (vertices == null) return;
    final fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawVertices(vertices, ui.BlendMode.src, fillPaint);
  }

  void dispose() {
    _vertices?.dispose();
    _vertices = null;
  }
}

/// Incremental render cache for the single currently active in-progress stroke.
final class _ActiveStrokeRenderCache {
  AnnotationStroke? _stroke;
  _VariableWidthStrokeMesh? _mesh;
  Path? _uniformPath;
  int _uniformPathPointCount = 0;

  void paint(Canvas canvas, AnnotationStroke stroke) {
    final pts = stroke.points;
    if (pts.isEmpty) return;

    if (!identical(_stroke, stroke)) {
      clear();
      _stroke = stroke;
    }

    if (stroke.tool == AnnotationTool.pen &&
        stroke.pressureSensitive &&
        pts.length >= 2) {
      final mesh = _mesh ??= _VariableWidthStrokeMesh(
        baseWidth: stroke.baseWidth,
      );
      mesh.sync(pts);
      mesh.paint(canvas, Color(stroke.colorValue));
      return;
    }

    // Uniform-width strokes (highlighter, pixel eraser, non-pressure pen,
    // or single-point tap).
    if (pts.length == 1) {
      final Paint fill;
      final double width;
      if (stroke.tool == AnnotationTool.eraser) {
        width = stroke.baseWidth;
        fill = Paint()
          ..blendMode = BlendMode.clear
          ..style = PaintingStyle.fill
          ..isAntiAlias = true;
      } else if (stroke.tool == AnnotationTool.highlighter) {
        width = stroke.baseWidth * 3.1;
        fill = Paint()
          ..color = Color(stroke.colorValue).withValues(alpha: 0.36)
          ..style = PaintingStyle.fill
          ..isAntiAlias = true;
      } else {
        width = AnnotationDocument.effectiveWidth(
          stroke.baseWidth,
          pts.first.pressure,
          pressureSensitive: stroke.pressureSensitive,
        );
        fill = Paint()
          ..color = Color(stroke.colorValue)
          ..style = PaintingStyle.fill
          ..isAntiAlias = true;
      }
      canvas.drawCircle(Offset(pts.first.x, pts.first.y), width * 0.5, fill);
      return;
    }

    if (_uniformPath == null || _uniformPathPointCount != pts.length) {
      _uniformPath = _buildSmoothPath(pts);
      _uniformPathPointCount = pts.length;
    }

    final Paint paint;
    if (stroke.tool == AnnotationTool.eraser) {
      paint = Paint()
        ..blendMode = BlendMode.clear
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke.baseWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true;
    } else if (stroke.tool == AnnotationTool.highlighter) {
      paint = Paint()
        ..color = Color(stroke.colorValue).withValues(alpha: 0.36)
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke.baseWidth * 3.1
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true;
    } else {
      final width = AnnotationDocument.effectiveWidth(
        stroke.baseWidth,
        pts.first.pressure,
        pressureSensitive: stroke.pressureSensitive,
      );
      paint = Paint()
        ..color = Color(stroke.colorValue)
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true;
    }
    canvas.drawPath(_uniformPath!, paint);
  }

  void clear() {
    _mesh?.dispose();
    _mesh = null;
    _uniformPath = null;
    _uniformPathPointCount = 0;
    _stroke = null;
  }

  void dispose() => clear();
}

/// Persistent physical-resolution offscreen GPU raster cache for committed
/// strokes plus an incremental active-stroke cache.
///
/// Reduces per-frame drawing cost to O(1) — just 1 texture blit for all
/// committed strokes + 1 draw call for the active stroke — regardless of
/// whether the canvas holds 5 strokes or 5,000 strokes.
final class AnnotationInkCache {
  ui.Image? _bakedImage;
  int _bakedWidthPx = 0;
  int _bakedHeightPx = 0;
  double _bakedDpr = 0.0;
  int _bakedRevision = -1;
  int _bakedFullRebuildRevision = -1;
  int _bakedStrokeCount = 0;

  final _ActiveStrokeRenderCache _activeCache = _ActiveStrokeRenderCache();

  static final Paint _copyPaint = Paint()
    ..blendMode = BlendMode.src
    ..filterQuality = FilterQuality.none
    ..isAntiAlias = false;

  static final Paint _blitPaint = Paint()
    ..blendMode = BlendMode.srcOver
    ..filterQuality = FilterQuality.none
    ..isAntiAlias = false;

  static final Paint _layerPaint = Paint();

  void _syncCommitted({
    required List<AnnotationStroke> strokes,
    required int revision,
    required int fullRebuildRevision,
    required Size logicalSize,
    required double dpr,
  }) {
    final safeDpr = dpr.isFinite && dpr > 0.0 ? dpr : 1.0;
    final physW = (logicalSize.width * safeDpr).round();
    final physH = (logicalSize.height * safeDpr).round();
    if (physW <= 0 || physH <= 0) return;

    if (strokes.isEmpty) {
      _bakedImage?.dispose();
      _bakedImage = null;
      _bakedWidthPx = physW;
      _bakedHeightPx = physH;
      _bakedDpr = safeDpr;
      _bakedRevision = revision;
      _bakedFullRebuildRevision = fullRebuildRevision;
      _bakedStrokeCount = 0;
      return;
    }

    final sameSurface =
        _bakedWidthPx == physW &&
        _bakedHeightPx == physH &&
        (_bakedDpr - safeDpr).abs() < 0.001;

    if (sameSurface && _bakedImage != null && _bakedRevision == revision) {
      return;
    }

    final canIncrementalAppend =
        sameSurface &&
        _bakedImage != null &&
        _bakedFullRebuildRevision == fullRebuildRevision &&
        strokes.length > _bakedStrokeCount;

    final recorder = ui.PictureRecorder();
    final offscreen = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, physW.toDouble(), physH.toDouble()),
    );

    if (canIncrementalAppend) {
      // Exact 1:1 physical-pixel copy of prior baked ink (zero blur drift),
      // then paint ONLY the newly committed stroke(s) — even pixel erasers
      // apply directly via BlendMode.clear so future frames need no saveLayer.
      offscreen.drawImage(_bakedImage!, Offset.zero, _copyPaint);
      offscreen.scale(safeDpr, safeDpr);
      for (var i = _bakedStrokeCount; i < strokes.length; i++) {
        _paintSingleStrokeFast(offscreen, strokes[i]);
      }
    } else {
      offscreen.scale(safeDpr, safeDpr);
      for (final stroke in strokes) {
        _paintSingleStrokeFast(offscreen, stroke);
      }
    }

    final picture = recorder.endRecording();
    final nextImage = picture.toImageSync(physW, physH);
    picture.dispose();

    _bakedImage?.dispose();
    _bakedImage = nextImage;
    _bakedWidthPx = physW;
    _bakedHeightPx = physH;
    _bakedDpr = safeDpr;
    _bakedRevision = revision;
    _bakedFullRebuildRevision = fullRebuildRevision;
    _bakedStrokeCount = strokes.length;
  }

  void paint(
    Canvas canvas,
    Size size, {
    required double dpr,
    required List<AnnotationStroke> committedStrokes,
    required int revision,
    required int fullRebuildRevision,
    AnnotationStroke? activeStroke,
  }) {
    _syncCommitted(
      strokes: committedStrokes,
      revision: revision,
      fullRebuildRevision: fullRebuildRevision,
      logicalSize: size,
      dpr: dpr,
    );

    final hasActive = activeStroke != null && activeStroke.points.isNotEmpty;
    if (!hasActive) {
      _activeCache.clear();
    }

    final baked = _bakedImage;
    if (baked == null && !hasActive) return;

    final dstRect = Offset.zero & size;
    final srcRect = baked == null
        ? Rect.zero
        : Rect.fromLTWH(
            0,
            0,
            baked.width.toDouble(),
            baked.height.toDouble(),
          );

    if (hasActive && activeStroke.isPixelEraser) {
      // Only allocate a live saveLayer while actively dragging the pixel
      // eraser; once lifted it bakes directly into `_bakedImage`.
      canvas.saveLayer(dstRect, _layerPaint);
      if (baked != null) {
        canvas.drawImageRect(baked, srcRect, dstRect, _blitPaint);
      }
      _activeCache.paint(canvas, activeStroke);
      canvas.restore();
      return;
    }

    if (baked != null) {
      canvas.drawImageRect(baked, srcRect, dstRect, _blitPaint);
    }
    if (hasActive) {
      _activeCache.paint(canvas, activeStroke);
    }
  }

  void dispose() {
    _bakedImage?.dispose();
    _bakedImage = null;
    _bakedWidthPx = 0;
    _bakedHeightPx = 0;
    _bakedDpr = 0.0;
    _bakedRevision = -1;
    _bakedFullRebuildRevision = -1;
    _bakedStrokeCount = 0;
    _activeCache.dispose();
  }
}

/// Renders the entire canvas (committed strokes + active stroke + optional
/// eraser ring cursor) in constant O(1) time per 120Hz pen move sample via
/// [AnnotationInkCache], without rebuilding the Flutter widget tree.
class AnnotationCanvasPainter extends CustomPainter {
  AnnotationCanvasPainter({
    required this.inkCache,
    required this.devicePixelRatio,
    required this.committedStrokes,
    required this.documentRevision,
    required this.documentFullRebuildRevision,
    required this.activeStroke,
    required this.eraserCursor,
    required this.eraserRadius,
    required this.isStrokeEraser,
    required this.accentColor,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final AnnotationInkCache inkCache;
  final double devicePixelRatio;
  final List<AnnotationStroke> Function() committedStrokes;
  final int Function() documentRevision;
  final int Function() documentFullRebuildRevision;
  final AnnotationStroke? Function() activeStroke;
  final Offset? Function() eraserCursor;
  final double Function() eraserRadius;
  final bool Function() isStrokeEraser;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    inkCache.paint(
      canvas,
      size,
      dpr: devicePixelRatio,
      committedStrokes: committedStrokes(),
      revision: documentRevision(),
      fullRebuildRevision: documentFullRebuildRevision(),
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
      oldDelegate.accentColor != accentColor ||
      oldDelegate.devicePixelRatio != devicePixelRatio ||
      !identical(oldDelegate.inkCache, inkCache);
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
