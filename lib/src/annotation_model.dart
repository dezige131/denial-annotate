import 'dart:math' as math;

/// Active drawing tool in the screen annotation overlay.
enum AnnotationTool {
  pen,
  highlighter,
  eraser,
}

/// Eraser behavior: partial pixel clearing vs whole-stroke removal.
enum EraserMode {
  pixel,
  stroke,
}

/// A single sampled point along an annotation stroke.
final class StrokePoint {
  const StrokePoint(this.x, this.y, {this.pressure = 0.5});

  final double x;
  final double y;

  /// Normalized pen pressure in `[0.0, 1.0]`. Defaults to `0.5` for mouse/touch.
  final double pressure;
}

/// Immutable finished or in-progress stroke.
final class AnnotationStroke {
  const AnnotationStroke({
    required this.tool,
    required this.colorValue,
    required this.baseWidth,
    required this.points,
    this.pressureSensitive = false,
    this.minX,
    this.minY,
    this.maxX,
    this.maxY,
  });

  /// Creates an immutable committed stroke with precomputed AABB bounds for
  /// O(1) stroke-eraser rejection.
  factory AnnotationStroke.withBounds({
    required AnnotationTool tool,
    required int colorValue,
    required double baseWidth,
    required List<StrokePoint> points,
    bool pressureSensitive = false,
  }) {
    if (points.isEmpty) {
      return AnnotationStroke(
        tool: tool,
        colorValue: colorValue,
        baseWidth: baseWidth,
        points: const <StrokePoint>[],
        pressureSensitive: pressureSensitive,
      );
    }
    var minX = points.first.x;
    var maxX = minX;
    var minY = points.first.y;
    var maxY = minY;
    for (var i = 1; i < points.length; i++) {
      final p = points[i];
      if (p.x < minX) minX = p.x;
      if (p.x > maxX) maxX = p.x;
      if (p.y < minY) minY = p.y;
      if (p.y > maxY) maxY = p.y;
    }
    return AnnotationStroke(
      tool: tool,
      colorValue: colorValue,
      baseWidth: baseWidth,
      points: List<StrokePoint>.unmodifiable(points),
      pressureSensitive: pressureSensitive,
      minX: minX,
      minY: minY,
      maxX: maxX,
      maxY: maxY,
    );
  }

  final AnnotationTool tool;

  /// 32-bit ARGB color value (`0xAARRGGBB`), kept UI-independent for pure-Dart tests.
  final int colorValue;

  /// Base logical stroke width in logical pixels.
  final double baseWidth;

  /// Sampled points along the path.
  final List<StrokePoint> points;

  /// Whether per-point pressure modulates the drawn stroke width.
  final bool pressureSensitive;

  /// Optional precomputed bounding box for fast hit-testing.
  final double? minX;
  final double? minY;
  final double? maxX;
  final double? maxY;

  bool get isPixelEraser => tool == AnnotationTool.eraser;

  /// Minimum squared distance from point `(px, py)` to any segment in this stroke.
  bool hitTest(double px, double py, double hitRadius) {
    if (points.isEmpty) return false;
    final effectiveRadius = hitRadius + baseWidth * 0.5;
    final bMinX = minX;
    if (bMinX != null) {
      if (px < bMinX - effectiveRadius ||
          px > maxX! + effectiveRadius ||
          py < minY! - effectiveRadius ||
          py > maxY! + effectiveRadius) {
        return false;
      }
    }
    final r2 = effectiveRadius * effectiveRadius;
    if (points.length == 1) {
      final dx = px - points.first.x;
      final dy = py - points.first.y;
      return dx * dx + dy * dy <= r2;
    }
    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i];
      final b = points[i + 1];
      if (_distSquaredToSegment(px, py, a.x, a.y, b.x, b.y) <= r2) {
        return true;
      }
    }
    return false;
  }

  static double _distSquaredToSegment(
    double px,
    double py,
    double ax,
    double ay,
    double bx,
    double by,
  ) {
    final abx = bx - ax;
    final aby = by - ay;
    final apx = px - ax;
    final apy = py - ay;
    final abLen2 = abx * abx + aby * aby;
    if (abLen2 <= 1e-6) {
      return apx * apx + apy * apy;
    }
    final t = ((apx * abx + apy * aby) / abLen2).clamp(0.0, 1.0);
    final cx = ax + abx * t;
    final cy = ay + aby * t;
    final dx = px - cx;
    final dy = py - cy;
    return dx * dx + dy * dy;
  }
}

/// Curated palette of vibrant, high-contrast annotation inks (ARGB).
const List<int> kAnnotationPalette = <int>[
  0xFFFF3B30, // Annotation Red (default)
  0xFFFF9500, // Amber Orange
  0xFFFFD60A, // Luminous Yellow
  0xFF30D158, // Emerald Green
  0xFF0A84FF, // Azure Blue
  0xFFBF5AF2, // Violet
  0xFFFFFFFF, // Pure White (dark backgrounds)
  0xFF1C1C1E, // Ink Black (light backgrounds)
];

/// Default color for the 9th (arbitrary custom) palette slot.
const int kDefaultCustomColorValue = 0xFF00C7BE;

/// Curated initial shades shown in the custom color picker's quick/recent strip.
const List<int> kDefaultRecentCustomColors = <int>[
  0xFF00C7BE, // Teal Cyan
  0xFFFF2D55, // Rose Pink
  0xFF5856D6, // Indigo
  0xFF64D2FF, // Sky Blue
  0xFFA2845E, // Warm Brown
  0xFF8E8E93, // Neutral Gray
];

/// Pure-Dart HSV color representation (`hue` in `[0, 360)`, `saturation` and
/// `value` in `[0, 1]`) for stable custom color picker manipulation and tests.
final class HsvColorValue {
  const HsvColorValue(this.hue, this.saturation, this.value);

  /// Converts an ARGB integer to HSV while preserving [fallbackHue] for
  /// achromatic (gray/white/black) colors so dragging S/V to 0 never snaps Hue.
  factory HsvColorValue.fromArgb(int argb, {double fallbackHue = 0.0}) {
    final r = ((argb >> 16) & 0xFF) / 255.0;
    final g = ((argb >> 8) & 0xFF) / 255.0;
    final b = (argb & 0xFF) / 255.0;
    final cMax = math.max(r, math.max(g, b));
    final cMin = math.min(r, math.min(g, b));
    final delta = cMax - cMin;

    double h;
    if (delta <= 1e-6) {
      h = fallbackHue % 360.0;
      if (h < 0) h += 360.0;
    } else if (cMax == r) {
      h = 60.0 * (((g - b) / delta) % 6.0);
      if (h < 0) h += 360.0;
    } else if (cMax == g) {
      h = 60.0 * (((b - r) / delta) + 2.0);
    } else {
      h = 60.0 * (((r - g) / delta) + 4.0);
    }
    final s = cMax <= 1e-6 ? 0.0 : delta / cMax;
    return HsvColorValue(h.clamp(0.0, 360.0), s.clamp(0.0, 1.0), cMax.clamp(0.0, 1.0));
  }

  final double hue;
  final double saturation;
  final double value;

  HsvColorValue copyWith({double? hue, double? saturation, double? value}) =>
      HsvColorValue(
        (hue ?? this.hue).clamp(0.0, 360.0),
        (saturation ?? this.saturation).clamp(0.0, 1.0),
        (value ?? this.value).clamp(0.0, 1.0),
      );

  /// Converts this HSV color to an opaque `0xFFRRGGBB` ARGB integer.
  int toArgb() {
    final h = ((hue % 360.0) + 360.0) % 360.0;
    final s = saturation.clamp(0.0, 1.0);
    final v = value.clamp(0.0, 1.0);
    final c = v * s;
    final x = c * (1.0 - (((h / 60.0) % 2.0) - 1.0).abs());
    final m = v - c;

    double r1, g1, b1;
    if (h < 60.0) {
      r1 = c;
      g1 = x;
      b1 = 0.0;
    } else if (h < 120.0) {
      r1 = x;
      g1 = c;
      b1 = 0.0;
    } else if (h < 180.0) {
      r1 = 0.0;
      g1 = c;
      b1 = x;
    } else if (h < 240.0) {
      r1 = 0.0;
      g1 = x;
      b1 = c;
    } else if (h < 300.0) {
      r1 = x;
      g1 = 0.0;
      b1 = c;
    } else {
      r1 = c;
      g1 = 0.0;
      b1 = x;
    }

    final r = ((r1 + m) * 255.0).round().clamp(0, 255);
    final g = ((g1 + m) * 255.0).round().clamp(0, 255);
    final b = ((b1 + m) * 255.0).round().clamp(0, 255);
    return 0xFF000000 | (r << 16) | (g << 8) | b;
  }

  /// Formats an ARGB integer as `#RRGGBB` uppercase hex.
  static String formatHexRgb(int argb) {
    final rgb = argb & 0x00FFFFFF;
    return '#${rgb.toRadixString(16).toUpperCase().padLeft(6, '0')}';
  }
}

/// Inserts [argb] (normalized opaque) at the front of [recent], deduplicated
/// and capped at [maxCount] entries.
List<int> pushRecentCustomColor(
  List<int> recent,
  int argb, {
  int maxCount = 6,
}) {
  final opaque = argb | 0xFF000000;
  final next = <int>[
    opaque,
    for (final c in recent)
      if ((c | 0xFF000000) != opaque) c | 0xFF000000,
  ];
  if (next.length > maxCount) {
    return List<int>.unmodifiable(next.sublist(0, maxCount));
  }
  return List<int>.unmodifiable(next);
}

/// Four quick pen thickness presets in logical pixels.
const List<double> kPenWidths = <double>[2.5, 4.5, 8.0, 14.0];

/// Three quick eraser diameters in logical pixels.
const List<double> kEraserWidths = <double>[22.0, 38.0, 60.0];

/// Pure-Dart document model managing strokes with full undo/redo history,
/// stroke-level erasing, and clear recovery.
final class AnnotationDocument {
  AnnotationDocument({List<AnnotationStroke>? initialStrokes})
    : _strokes = List<AnnotationStroke>.of(initialStrokes ?? const []) {
    _unmodifiableStrokes = List<AnnotationStroke>.unmodifiable(_strokes);
  }

  static const int maxHistory = 64;

  List<AnnotationStroke> _strokes;
  late List<AnnotationStroke> _unmodifiableStrokes;
  final List<List<AnnotationStroke>> _undoStack = <List<AnnotationStroke>>[];
  final List<List<AnnotationStroke>> _redoStack = <List<AnnotationStroke>>[];

  int _revision = 0;
  int _fullRebuildRevision = 0;

  List<AnnotationStroke> get strokes => _unmodifiableStrokes;

  /// Monotonically incremented on every committed document mutation.
  int get revision => _revision;

  /// Matches [revision] whenever a non-append mutation (`undo`, `redo`,
  /// `clear`, or `eraseStrokesAt`) requires a full offscreen raster rebuild.
  /// Remains unchanged on `addStroke`, allowing O(1) incremental ink baking.
  int get fullRebuildRevision => _fullRebuildRevision;

  bool get isEmpty => _strokes.isEmpty;
  bool get hasInk => _strokes.any((s) => !s.isPixelEraser);
  bool get hasPixelEraser => _strokes.any((s) => s.isPixelEraser);
  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;

  void _pushUndoSnapshot() {
    _undoStack.add(_unmodifiableStrokes);
    if (_undoStack.length > maxHistory) {
      _undoStack.removeAt(0);
    }
    _redoStack.clear();
  }

  void _setStrokes(
    List<AnnotationStroke> next, {
    required bool fullRebuild,
  }) {
    _strokes = next;
    _unmodifiableStrokes = List<AnnotationStroke>.unmodifiable(_strokes);
    _revision++;
    if (fullRebuild) {
      _fullRebuildRevision = _revision;
    }
  }

  void addStroke(AnnotationStroke stroke) {
    if (stroke.points.isEmpty) return;
    _pushUndoSnapshot();
    _setStrokes(<AnnotationStroke>[..._strokes, stroke], fullRebuild: false);
  }

  /// Removes all non-eraser strokes touched by `(x, y)` within [radius].
  /// Returns `true` if at least one stroke was removed.
  ///
  /// Pass [recordUndo] = `false` when continuing an already-snapshotted scrub
  /// gesture so one continuous erase swipe undoes in a single step.
  bool eraseStrokesAt(
    double x,
    double y,
    double radius, {
    required bool recordUndo,
  }) {
    var hitAny = false;
    final remaining = <AnnotationStroke>[];
    for (final stroke in _strokes) {
      if (!stroke.isPixelEraser && stroke.hitTest(x, y, radius)) {
        hitAny = true;
      } else {
        remaining.add(stroke);
      }
    }
    if (!hitAny) return false;
    if (recordUndo) {
      _pushUndoSnapshot();
    }
    // If all ink strokes are gone, drop orphaned pixel-eraser masks too.
    if (!remaining.any((s) => !s.isPixelEraser)) {
      _setStrokes(<AnnotationStroke>[], fullRebuild: true);
    } else {
      _setStrokes(remaining, fullRebuild: true);
    }
    return true;
  }

  bool clear() {
    if (_strokes.isEmpty) return false;
    _pushUndoSnapshot();
    _setStrokes(<AnnotationStroke>[], fullRebuild: true);
    return true;
  }

  bool undo() {
    if (_undoStack.isEmpty) return false;
    _redoStack.add(_unmodifiableStrokes);
    _setStrokes(
      List<AnnotationStroke>.of(_undoStack.removeLast()),
      fullRebuild: true,
    );
    return true;
  }

  bool redo() {
    if (_redoStack.isEmpty) return false;
    _undoStack.add(_unmodifiableStrokes);
    _setStrokes(
      List<AnnotationStroke>.of(_redoStack.removeLast()),
      fullRebuild: true,
    );
    return true;
  }

  /// Computes pressure-modulated stroke radius for a point on a pen stroke.
  static double effectiveWidth(
    double baseWidth,
    double pressure, {
    required bool pressureSensitive,
  }) {
    if (!pressureSensitive) return baseWidth;
    final p = pressure.clamp(0.0, 1.0);
    // Smooth perceptual curve: light touch = 0.42x, normal = 1.0x, heavy = 1.55x.
    final factor = 0.42 + 1.13 * math.pow(p, 0.78).toDouble();
    return baseWidth * factor;
  }
}
