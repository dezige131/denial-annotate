import 'package:denial_annotate/src/annotation_model.dart';
import 'package:test/test.dart';

void main() {
  group('AnnotationDocument', () {
    AnnotationStroke makeStroke(
      List<(double, double)> coords, {
      AnnotationTool tool = AnnotationTool.pen,
      int color = 0xFFFF3B30,
      double width = 4.0,
    }) => AnnotationStroke(
      tool: tool,
      colorValue: color,
      baseWidth: width,
      points: [for (final (x, y) in coords) StrokePoint(x, y)],
    );

    test('supports add, undo, redo, and clear recovery', () {
      final doc = AnnotationDocument();
      expect(doc.isEmpty, isTrue);
      expect(doc.canUndo, isFalse);
      expect(doc.canRedo, isFalse);

      doc.addStroke(makeStroke([(10, 10), (100, 10)]));
      doc.addStroke(makeStroke([(10, 50), (100, 50)], color: 0xFF0A84FF));
      expect(doc.strokes.length, 2);
      expect(doc.hasInk, isTrue);
      expect(doc.canUndo, isTrue);

      expect(doc.undo(), isTrue);
      expect(doc.strokes.length, 1);
      expect(doc.canRedo, isTrue);

      expect(doc.redo(), isTrue);
      expect(doc.strokes.length, 2);

      expect(doc.clear(), isTrue);
      expect(doc.isEmpty, isTrue);
      // Clear itself is undoable.
      expect(doc.undo(), isTrue);
      expect(doc.strokes.length, 2);
    });

    test('stroke eraser removes intersected ink strokes in one undoable scrub', () {
      final doc = AnnotationDocument();
      doc.addStroke(makeStroke([(0, 0), (100, 0)]));
      doc.addStroke(makeStroke([(0, 100), (100, 100)]));
      doc.addStroke(makeStroke([(0, 200), (100, 200)]));

      // Misses everything.
      expect(doc.eraseStrokesAt(50, 50, 10, recordUndo: true), isFalse);
      expect(doc.strokes.length, 3);

      // Erase first stroke with undo snapshot, then second stroke in same scrub.
      expect(doc.eraseStrokesAt(50, 5, 10, recordUndo: true), isTrue);
      expect(doc.eraseStrokesAt(50, 96, 10, recordUndo: false), isTrue);
      expect(doc.strokes.length, 1);
      expect(doc.strokes.single.points.first.y, 200);

      // Single undo restores both strokes removed during the continuous scrub.
      expect(doc.undo(), isTrue);
      expect(doc.strokes.length, 3);
    });

    test('effectiveWidth scales monotonically with stylus pressure', () {
      final light = AnnotationDocument.effectiveWidth(
        6.0,
        0.1,
        pressureSensitive: true,
      );
      final mid = AnnotationDocument.effectiveWidth(
        6.0,
        0.5,
        pressureSensitive: true,
      );
      final heavy = AnnotationDocument.effectiveWidth(
        6.0,
        1.0,
        pressureSensitive: true,
      );
      final fixed = AnnotationDocument.effectiveWidth(
        6.0,
        0.1,
        pressureSensitive: false,
      );

      expect(light, lessThan(mid));
      expect(mid, lessThan(heavy));
      expect(fixed, equals(6.0));
    });

    test('tracks incremental vs full-rebuild revisions for offscreen caching', () {
      final doc = AnnotationDocument();
      expect(doc.revision, 0);
      expect(doc.fullRebuildRevision, 0);

      doc.addStroke(makeStroke([(0, 0), (50, 50)]));
      expect(doc.revision, 1);
      expect(doc.fullRebuildRevision, 0);

      doc.addStroke(makeStroke([(60, 0), (100, 50)]));
      expect(doc.revision, 2);
      expect(doc.fullRebuildRevision, 0);

      expect(doc.undo(), isTrue);
      expect(doc.revision, 3);
      expect(doc.fullRebuildRevision, 3);

      doc.addStroke(makeStroke([(10, 90), (80, 90)]));
      expect(doc.revision, 4);
      expect(doc.fullRebuildRevision, 3);

      expect(doc.clear(), isTrue);
      expect(doc.revision, 5);
      expect(doc.fullRebuildRevision, 5);
    });

    test('withBounds preserves exact hitTest behavior with AABB culling', () {
      final bounded = AnnotationStroke.withBounds(
        tool: AnnotationTool.pen,
        colorValue: 0xFFFF3B30,
        baseWidth: 4.0,
        points: const [
          StrokePoint(100, 200),
          StrokePoint(150, 220),
          StrokePoint(200, 240),
        ],
      );
      expect(bounded.minX, 100);
      expect(bounded.maxX, 200);
      expect(bounded.minY, 200);
      expect(bounded.maxY, 240);
      expect(bounded.hitTest(50, 200, 10), isFalse);
      expect(bounded.hitTest(150, 220, 5), isTrue);
      expect(bounded.hitTest(195, 238, 5), isTrue);
    });
  });

  group('HsvColorValue & recent custom colors', () {
    test('round-trips arbitrary RGB colors and formats uppercase hex', () {
      const samples = <int>[
        0xFFFF3B30,
        0xFF00C7BE,
        0xFF5856D6,
        0xFF30D158,
        0xFFFFD60A,
        0xFFFFFFFF,
        0xFF000000,
        0xFF7A4B2E,
      ];
      for (final sample in samples) {
        final hsv = HsvColorValue.fromArgb(sample);
        final rebuilt = hsv.toArgb();
        // Allow ±1 channel rounding across float HSV round-trip.
        for (final shift in [16, 8, 0]) {
          final a = (sample >> shift) & 0xFF;
          final b = (rebuilt >> shift) & 0xFF;
          expect((a - b).abs(), lessThanOrEqualTo(1));
        }
      }
      expect(HsvColorValue.formatHexRgb(0xFF00C7BE), '#00C7BE');
      expect(HsvColorValue.formatHexRgb(0xFF000005), '#000005');
    });

    test('preserves fallback hue for achromatic white/gray/black', () {
      final black = HsvColorValue.fromArgb(0xFF000000, fallbackHue: 215.0);
      expect(black.hue, 215.0);
      expect(black.value, 0.0);

      final white = HsvColorValue.fromArgb(0xFFFFFFFF, fallbackHue: 142.0);
      expect(white.hue, 142.0);
      expect(white.saturation, 0.0);
      expect(white.value, 1.0);
    });

    test('pushRecentCustomColor deduplicates, normalizes alpha, and caps length', () {
      final updated = pushRecentCustomColor(
        kDefaultRecentCustomColors,
        0x00123456,
        maxCount: 6,
      );
      expect(updated.length, 6);
      expect(updated.first, 0xFF123456);

      // Moving an existing item to front does not duplicate it.
      final moved = pushRecentCustomColor(updated, 0xFFFF2D55, maxCount: 6);
      expect(moved.length, 6);
      expect(moved.first, 0xFFFF2D55);
      expect(moved.where((c) => c == 0xFFFF2D55).length, 1);
    });
  });
}
