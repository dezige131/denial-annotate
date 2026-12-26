import 'dart:math' as math;

/// Orientation transform matching `DenialOutputTransform` / compositor
/// `OutputTransform::native_to_logical`, kept pure-Dart so the background
/// isolate and unit tests require no `dart:ui` dependency.
enum StylusScreenTransform {
  normal,
  rotate90,
  rotate180,
  rotate270,
  flipped,
  flipped90,
  flipped180,
  flipped270;

  static StylusScreenTransform fromWireName(String wireName) =>
      switch (wireName) {
        '90' => rotate90,
        '180' => rotate180,
        '270' => rotate270,
        'flipped' => flipped,
        'flipped-90' => flipped90,
        'flipped-180' => flipped180,
        'flipped-270' => flipped270,
        _ => normal,
      };

  (double, double) nativeToLogical(double x, double y) => switch (this) {
    normal => (x, y),
    rotate90 => (1.0 - y, x),
    rotate180 => (1.0 - x, 1.0 - y),
    rotate270 => (y, 1.0 - x),
    flipped => (1.0 - x, y),
    flipped90 => (y, x),
    flipped180 => (x, 1.0 - y),
    flipped270 => (1.0 - y, 1.0 - x),
  };
}

/// Sensitivity preset for the stylus-only top-right corner inward swipe.
enum CornerGestureSensitivity {
  relaxed,
  normal,
  strict;

  static CornerGestureSensitivity fromSetting(String value) => switch (value) {
    'relaxed' => relaxed,
    'strict' => strict,
    _ => normal,
  };
}

/// Tuning parameters derived from [CornerGestureSensitivity].
final class CornerGestureConfig {
  const CornerGestureConfig({
    required this.cornerExtentLp,
    required this.minDistanceLp,
    required this.minSpeedLpPerSec,
    required this.maxDurationMs,
    this.minAngleDeg = 12.0,
    this.maxAngleDeg = 78.0,
    this.minLinearity = 0.78,
    this.cooldownMs = 500,
  });

  factory CornerGestureConfig.forSensitivity(
    CornerGestureSensitivity sensitivity,
  ) => switch (sensitivity) {
    CornerGestureSensitivity.relaxed => const CornerGestureConfig(
      cornerExtentLp: 168.0,
      minDistanceLp: 56.0,
      minSpeedLpPerSec: 200.0,
      maxDurationMs: 460,
    ),
    CornerGestureSensitivity.normal => const CornerGestureConfig(
      cornerExtentLp: 132.0,
      minDistanceLp: 72.0,
      minSpeedLpPerSec: 300.0,
      maxDurationMs: 360,
    ),
    CornerGestureSensitivity.strict => const CornerGestureConfig(
      cornerExtentLp: 96.0,
      minDistanceLp: 92.0,
      minSpeedLpPerSec: 420.0,
      maxDurationMs: 280,
    ),
  };

  /// Corner capture square size in logical pixels from the physical top-right.
  final double cornerExtentLp;

  /// Minimum inward diagonal distance (in logical pixels) to trigger.
  final double minDistanceLp;

  /// Minimum average swipe velocity (logical px / s) for a "fast" swipe.
  final double minSpeedLpPerSec;

  /// Maximum gesture duration from tip-down to trigger (ms).
  final int maxDurationMs;

  /// Allowed angle from horizontal-leftward toward center (degrees).
  /// 0 deg = straight left (back gesture), 90 deg = straight down (shade).
  final double minAngleDeg;
  final double maxAngleDeg;

  /// Minimum ratio of straight-line displacement to total path length.
  final double minLinearity;

  /// Debounce cooldown after a successful trigger (ms).
  final int cooldownMs;
}

/// Pure-Dart state machine recognizing a fast diagonal swipe starting with a
/// stylus in the top-right corner of the screen and moving toward the center.
///
/// Only fed events from hardware stylus devices (`BTN_TOOL_PEN` / `BTN_TOOL_RUBBER`),
/// so finger touches and mouse drags can never trigger it.
final class StylusCornerSwipeDetector {
  StylusCornerSwipeDetector({
    CornerGestureConfig? config,
    this.screenWidthLp = 1463.0,
    this.screenHeightLp = 914.0,
    this.transform = StylusScreenTransform.rotate270,
  }) : config =
           config ??
           CornerGestureConfig.forSensitivity(CornerGestureSensitivity.normal);

  CornerGestureConfig config;
  double screenWidthLp;
  double screenHeightLp;
  StylusScreenTransform transform;

  bool _tracking = false;
  bool _triggeredInStroke = false;
  double _startX = 0.0;
  double _startY = 0.0;
  double _lastX = 0.0;
  double _lastY = 0.0;
  double _pathLength = 0.0;
  int _startTimeUs = 0;
  int _lastTriggerTimeUs = -1000000000;

  void reset() {
    _tracking = false;
    _triggeredInStroke = false;
  }

  /// Processes one stylus sample frame with normalized native axes in `[0, 1]`.
  ///
  /// Returns `true` on the exact sample where the fast top-right corner inward
  /// swipe crosses all distance, speed, angle, and linearity criteria.
  bool processSample({
    required double nativeXNorm,
    required double nativeYNorm,
    required bool touching,
    required int timestampUs,
    bool enabled = true,
  }) {
    if (!enabled || screenWidthLp <= 0 || screenHeightLp <= 0) {
      reset();
      return false;
    }

    if (!touching) {
      reset();
      return false;
    }

    final (lxNorm, lyNorm) = transform.nativeToLogical(
      nativeXNorm.clamp(0.0, 1.0),
      nativeYNorm.clamp(0.0, 1.0),
    );
    final x = lxNorm * screenWidthLp;
    final y = lyNorm * screenHeightLp;

    if (!_tracking) {
      if (_triggeredInStroke) {
        return false;
      }
      if (timestampUs - _lastTriggerTimeUs < config.cooldownMs * 1000) {
        _triggeredInStroke = true;
        return false;
      }

      // Clamp corner zone so tiny displays never swallow more than 25% of
      // their shorter side.
      final maxCorner = math.min(screenWidthLp, screenHeightLp) * 0.25;
      final corner = math.min(config.cornerExtentLp, maxCorner);
      final inTopRight = x >= screenWidthLp - corner && y <= corner;
      if (!inTopRight) {
        _triggeredInStroke = true;
        return false;
      }

      _tracking = true;
      _startX = x;
      _startY = y;
      _lastX = x;
      _lastY = y;
      _pathLength = 0.0;
      _startTimeUs = timestampUs;
      return false;
    }

    final elapsedUs = timestampUs - _startTimeUs;
    if (elapsedUs < 0) {
      reset();
      return false;
    }
    if (elapsedUs > config.maxDurationMs * 1000) {
      // Too slow to qualify as a quick flick — stop tracking this stroke.
      _tracking = false;
      _triggeredInStroke = true;
      return false;
    }

    final segDx = x - _lastX;
    final segDy = y - _lastY;
    _pathLength += math.sqrt(segDx * segDx + segDy * segDy);
    _lastX = x;
    _lastY = y;

    final dx = x - _startX;
    final dy = y - _startY;
    final dist = math.sqrt(dx * dx + dy * dy);
    if (dist < config.minDistanceLp) {
      return false;
    }

    // Must move inward toward screen center: leftward (dx < 0) and downward
    // (dy > 0).
    if (dx >= 0 || dy <= 0) {
      _tracking = false;
      _triggeredInStroke = true;
      return false;
    }

    final angleDeg = math.atan2(dy, -dx) * (180.0 / math.pi);
    if (angleDeg < config.minAngleDeg || angleDeg > config.maxAngleDeg) {
      _tracking = false;
      _triggeredInStroke = true;
      return false;
    }

    final linearity = _pathLength > 0 ? dist / _pathLength : 1.0;
    if (linearity < config.minLinearity) {
      _tracking = false;
      _triggeredInStroke = true;
      return false;
    }

    // Guard against 0us elapsed (synthetic/coalesced packet): treat as >= 1ms.
    final elapsedSec = math.max(elapsedUs, 1000) / 1000000.0;
    final speed = dist / elapsedSec;
    if (speed < config.minSpeedLpPerSec) {
      return false;
    }

    _tracking = false;
    _triggeredInStroke = true;
    _lastTriggerTimeUs = timestampUs;
    return true;
  }
}
