import 'package:denial_annotate/src/corner_gesture.dart';
import 'package:test/test.dart';

void main() {
  group('StylusScreenTransform', () {
    test('rotate270 maps native top-right (1,1) to logical top-right (1,0)', () {
      final (lx, ly) = StylusScreenTransform.rotate270.nativeToLogical(1.0, 1.0);
      expect(lx, closeTo(1.0, 1e-9));
      expect(ly, closeTo(0.0, 1e-9));
    });

    test('normal maps native (1,0) to logical top-right (1,0)', () {
      final (lx, ly) = StylusScreenTransform.normal.nativeToLogical(1.0, 0.0);
      expect(lx, closeTo(1.0, 1e-9));
      expect(ly, closeTo(0.0, 1e-9));
    });

    test('rotate90 maps native (0,0) to logical top-right (1,0)', () {
      final (lx, ly) = StylusScreenTransform.rotate90.nativeToLogical(0.0, 0.0);
      expect(lx, closeTo(1.0, 1e-9));
      expect(ly, closeTo(0.0, 1e-9));
    });

    test('rotate180 maps native (0,1) to logical top-right (1,0)', () {
      final (lx, ly) = StylusScreenTransform.rotate180.nativeToLogical(0.0, 1.0);
      expect(lx, closeTo(1.0, 1e-9));
      expect(ly, closeTo(0.0, 1e-9));
    });
  });

  group('StylusCornerSwipeDetector', () {
    /// Helper feeding logical coordinates by inverting [StylusScreenTransform.normal].
    bool feedLogical(
      StylusCornerSwipeDetector detector,
      double x,
      double y,
      int timeMs, {
      bool touching = true,
      bool enabled = true,
    }) {
      return detector.processSample(
        nativeXNorm: x / detector.screenWidthLp,
        nativeYNorm: y / detector.screenHeightLp,
        touching: touching,
        timestampUs: timeMs * 1000,
        enabled: enabled,
      );
    }

    test('triggers on fast diagonal inward swipe from top-right corner', () {
      final detector = StylusCornerSwipeDetector(
        screenWidthLp: 1463,
        screenHeightLp: 914,
        transform: StylusScreenTransform.normal,
      );

      expect(feedLogical(detector, 1450, 12, 1000), isFalse);
      expect(feedLogical(detector, 1420, 42, 1040), isFalse);
      expect(feedLogical(detector, 1380, 82, 1090), isTrue);
      // Must not double-trigger within the same stroke.
      expect(feedLogical(detector, 1320, 142, 1140), isFalse);
    });

    test('works identically under MateBook E Go landscape rotate270 transform', () {
      final detector = StylusCornerSwipeDetector(
        screenWidthLp: 1463,
        screenHeightLp: 914,
        transform: StylusScreenTransform.rotate270,
      );

      // Under rotate270: logical (x, y) comes from native (1 - y/H, x/W).
      bool feed270(double lx, double ly, int ms) => detector.processSample(
        nativeXNorm: 1.0 - (ly / 914.0),
        nativeYNorm: lx / 1463.0,
        touching: true,
        timestampUs: ms * 1000,
      );

      expect(feed270(1445, 18, 2000), isFalse);
      expect(feed270(1405, 58, 2045), isFalse);
      expect(feed270(1365, 98, 2090), isTrue);
    });

    test('rejects slow drag from top-right corner', () {
      final detector = StylusCornerSwipeDetector(
        screenWidthLp: 1463,
        screenHeightLp: 914,
        transform: StylusScreenTransform.normal,
      );

      expect(feedLogical(detector, 1450, 12, 1000), isFalse);
      expect(feedLogical(detector, 1410, 52, 1300), isFalse);
      expect(feedLogical(detector, 1370, 92, 1600), isFalse);
    });

    test('rejects straight vertical pull-down (Quick Settings shade gesture)', () {
      final detector = StylusCornerSwipeDetector(
        screenWidthLp: 1463,
        screenHeightLp: 914,
        transform: StylusScreenTransform.normal,
      );

      expect(feedLogical(detector, 1430, 10, 1000), isFalse);
      expect(feedLogical(detector, 1428, 60, 1040), isFalse);
      expect(feedLogical(detector, 1426, 130, 1080), isFalse);
    });

    test('rejects straight horizontal swipe-left (Back gesture)', () {
      final detector = StylusCornerSwipeDetector(
        screenWidthLp: 1463,
        screenHeightLp: 914,
        transform: StylusScreenTransform.normal,
      );

      expect(feedLogical(detector, 1455, 40, 1000), isFalse);
      expect(feedLogical(detector, 1400, 42, 1040), isFalse);
      expect(feedLogical(detector, 1330, 44, 1080), isFalse);
    });

    test('rejects swipe starting outside the top-right corner zone', () {
      final detector = StylusCornerSwipeDetector(
        screenWidthLp: 1463,
        screenHeightLp: 914,
        transform: StylusScreenTransform.normal,
      );

      expect(feedLogical(detector, 1100, 20, 1000), isFalse);
      expect(feedLogical(detector, 1020, 100, 1060), isFalse);
      expect(feedLogical(detector, 940, 180, 1110), isFalse);
    });

    test('rejects curved scribble with poor linearity', () {
      final detector = StylusCornerSwipeDetector(
        screenWidthLp: 1463,
        screenHeightLp: 914,
        transform: StylusScreenTransform.normal,
      );

      expect(feedLogical(detector, 1450, 12, 1000), isFalse);
      expect(feedLogical(detector, 1450, 90, 1030), isFalse);
      expect(feedLogical(detector, 1400, 15, 1060), isFalse);
      expect(feedLogical(detector, 1370, 95, 1090), isFalse);
    });

    test('enforces cooldown between consecutive triggers', () {
      final detector = StylusCornerSwipeDetector(
        screenWidthLp: 1463,
        screenHeightLp: 914,
        transform: StylusScreenTransform.normal,
      );

      expect(feedLogical(detector, 1450, 10, 1000), isFalse);
      expect(feedLogical(detector, 1370, 90, 1080), isTrue);
      // Lift pen.
      expect(feedLogical(detector, 1370, 90, 1100, touching: false), isFalse);
      // Immediate retry within 500ms cooldown must be ignored.
      expect(feedLogical(detector, 1450, 10, 1200), isFalse);
      expect(feedLogical(detector, 1370, 90, 1280), isFalse);
      expect(feedLogical(detector, 1370, 90, 1300, touching: false), isFalse);
      // After cooldown (> 1080 + 500 = 1580ms), triggers cleanly again.
      expect(feedLogical(detector, 1450, 10, 1700), isFalse);
      expect(feedLogical(detector, 1370, 90, 1780), isTrue);
    });
  });
}
