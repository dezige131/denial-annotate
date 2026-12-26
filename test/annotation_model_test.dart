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
  });
}
