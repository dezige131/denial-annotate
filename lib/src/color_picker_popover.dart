import 'dart:ui' as ui;

import 'package:denial_flutter_sdk/effects.dart';
import 'package:denial_flutter_sdk/theme.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show Icons;

import 'annotation_model.dart';
import 'settings.dart';

/// The 9th color swatch in the annotation toolbar: shows a conic rainbow ring
/// around the currently selected custom color and opens/toggles the HSV color
/// palette popover on tap.
class CustomColorSwatchButton extends StatelessWidget {
  const CustomColorSwatchButton({
    super.key,
    required this.customColor,
    required this.size,
    required this.selected,
    required this.pickerOpen,
    required this.accent,
    required this.hairline,
    required this.onTap,
  });

  final Color customColor;
  final double size;
  final bool selected;
  final bool pickerOpen;
  final Color accent;
  final Color hairline;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final zh = isChineseLocale(context);
    final luminance = customColor.computeLuminance();
    final iconColor = luminance > 0.55
        ? const Color(0xFF1C1C1E)
        : const Color(0xFFFFFFFF);
    final outerSize = size + 4;
    final innerSize = size - 2;

    return Semantics(
      button: true,
      selected: selected,
      label: zh ? '调色盘（自定义颜色）' : 'Color palette (custom color)',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            width: outerSize,
            height: outerSize,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: selected || pickerOpen
                    ? accent
                    : const Color(0x00000000),
                width: 2.0,
              ),
            ),
            child: CustomPaint(
              size: Size.square(innerSize),
              painter: _RainbowRingSwatchPainter(
                fillColor: customColor,
                hairline: hairline,
              ),
              child: SizedBox.square(
                dimension: innerSize,
                child: Center(
                  child: Icon(
                    Icons.palette_rounded,
                    size: innerSize * 0.56,
                    color: iconColor.withValues(alpha: selected ? 0.95 : 0.88),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RainbowRingSwatchPainter extends CustomPainter {
  const _RainbowRingSwatchPainter({
    required this.fillColor,
    required this.hairline,
  });

  final Color fillColor;
  final Color hairline;

  static const List<Color> _spectrum = <Color>[
    Color(0xFFFF3B30),
    Color(0xFFFFCC00),
    Color(0xFF34C759),
    Color(0xFF00C7BE),
    Color(0xFF0A84FF),
    Color(0xFFAF52DE),
    Color(0xFFFF2D55),
    Color(0xFFFF3B30),
  ];

  static const List<double> _spectrumStops = <double>[
    0.0,
    1.0 / 7.0,
    2.0 / 7.0,
    3.0 / 7.0,
    4.0 / 7.0,
    5.0 / 7.0,
    6.0 / 7.0,
    1.0,
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final radius = size.width * 0.5;
    const ringWidth = 2.6;

    // Inner fill showing the currently selected custom ink color.
    final fillPaint = Paint()
      ..color = fillColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawCircle(center, radius - ringWidth + 0.6, fillPaint);

    // Subtle separator hairline between inner fill and rainbow ring.
    final sepPaint = Paint()
      ..color = hairline.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6
      ..isAntiAlias = true;
    canvas.drawCircle(center, radius - ringWidth + 0.4, sepPaint);

    // Conic rainbow ring (explicit colorStops required by dart:ui when colors.length > 2).
    final ringPaint = Paint()
      ..shader = ui.Gradient.sweep(center, _spectrum, _spectrumStops)
      ..style = PaintingStyle.stroke
      ..strokeWidth = ringWidth
      ..isAntiAlias = true;
    canvas.drawCircle(center, radius - ringWidth * 0.5, ringPaint);
  }

  @override
  bool shouldRepaint(covariant _RainbowRingSwatchPainter oldDelegate) =>
      oldDelegate.fillColor != fillColor || oldDelegate.hairline != hairline;
}

/// Native Denial glass HSV color palette popover with zero-slop stylus/touch
/// dragging, a 2D Saturation-Value square, a 360° Hue spectrum bar, live hex
/// preview, and recent custom color dots.
class AnnotationColorPickerPopover extends StatefulWidget {
  const AnnotationColorPickerPopover({
    super.key,
    required this.colorValue,
    required this.recentColors,
    required this.width,
    required this.onColorChanged,
    required this.onClose,
  });

  final int colorValue;
  final List<int> recentColors;
  final double width;
  final ValueChanged<int> onColorChanged;
  final VoidCallback onClose;

  static const double estimatedHeight = 266.0;

  @override
  State<AnnotationColorPickerPopover> createState() =>
      _AnnotationColorPickerPopoverState();
}

class _AnnotationColorPickerPopoverState
    extends State<AnnotationColorPickerPopover> {
  late HsvColorValue _hsv;
  int? _svPointer;
  int? _huePointer;

  @override
  void initState() {
    super.initState();
    _hsv = HsvColorValue.fromArgb(widget.colorValue);
  }

  @override
  void didUpdateWidget(covariant AnnotationColorPickerPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.colorValue != oldWidget.colorValue &&
        widget.colorValue != _hsv.toArgb()) {
      _hsv = HsvColorValue.fromArgb(
        widget.colorValue,
        fallbackHue: _hsv.hue,
      );
    }
  }

  void _updateHsv(HsvColorValue next) {
    setState(() => _hsv = next);
    widget.onColorChanged(next.toArgb());
  }

  void _pickFromSv(Offset local, Size boxSize) {
    if (boxSize.width <= 0 || boxSize.height <= 0) return;
    final s = (local.dx / boxSize.width).clamp(0.0, 1.0);
    final v = 1.0 - (local.dy / boxSize.height).clamp(0.0, 1.0);
    _updateHsv(_hsv.copyWith(saturation: s, value: v));
  }

  void _pickFromHue(Offset local, double barWidth) {
    if (barWidth <= 0) return;
    final t = (local.dx / barWidth).clamp(0.0, 1.0);
    // Keep slightly below 360 so rounding stays stable at the right edge.
    final hue = t * 359.5;
    _updateHsv(_hsv.copyWith(hue: hue));
  }

  @override
  Widget build(BuildContext context) {
    final zh = isChineseLocale(context);
    final theme = ShellTheme.of(context);
    final colors = context.shellColors;
    final radius = BorderRadius.circular(20.0);
    final bgColor = theme.panelColor(colors.panelBackground).withValues(
      alpha: theme.transparencyMode == ShellTransparencyMode.glass ? 0.78 : 0.94,
    );

    final currentArgb = _hsv.toArgb();
    final currentColor = Color(currentArgb);
    final pureHueColor = Color(
      HsvColorValue(_hsv.hue, 1.0, 1.0).toArgb(),
    );
    const horizontalPad = 12.0;
    final innerWidth = (widget.width - horizontalPad * 2).clamp(160.0, 320.0);
    const svHeight = 144.0;
    const hueHeight = 22.0;

    return Listener(
      behavior: HitTestBehavior.opaque,
      child: ShellBackdropBlur(
        separateChild: true,
        borderRadius: radius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: radius,
            border: Border.all(color: colors.hairline),
            boxShadow: const <BoxShadow>[
              BoxShadow(
                color: Color(0x40000000),
                blurRadius: 24,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: SizedBox(
            width: widget.width,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                horizontalPad,
                10,
                horizontalPad,
                12,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Header: live preview swatch + title + hex readout + Done button
                  Row(
                    children: [
                      Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: currentColor,
                          shape: BoxShape.circle,
                          border: Border.all(color: colors.hairline, width: 1.0),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          zh ? '调色盘' : 'Palette',
                          style: ShellText.base.copyWith(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: colors.panelText,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        HsvColorValue.formatHexRgb(currentArgb),
                        style: ShellText.base.copyWith(
                          fontSize: 11.5,
                          color: colors.textSecondary,
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: widget.onClose,
                          child: Container(
                            height: 26,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: theme.accent.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(13),
                              border: Border.all(
                                color: theme.accent.withValues(alpha: 0.55),
                              ),
                            ),
                            child: Text(
                              zh ? '完成' : 'Done',
                              style: ShellText.base.copyWith(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: theme.accent,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 10),

                  // 2D Saturation x Value box (zero-slop Listener for pen/touch/mouse)
                  MouseRegion(
                    cursor: SystemMouseCursors.precise,
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (event) {
                        _svPointer = event.pointer;
                        _pickFromSv(
                          event.localPosition,
                          Size(innerWidth, svHeight),
                        );
                      },
                      onPointerMove: (event) {
                        if (event.pointer != _svPointer) return;
                        _pickFromSv(
                          event.localPosition,
                          Size(innerWidth, svHeight),
                        );
                      },
                      onPointerUp: (event) {
                        if (event.pointer == _svPointer) _svPointer = null;
                      },
                      onPointerCancel: (event) {
                        if (event.pointer == _svPointer) _svPointer = null;
                      },
                      child: SizedBox(
                        width: innerWidth,
                        height: svHeight,
                        child: CustomPaint(
                          painter: _SvSquarePainter(
                            pureHueColor: pureHueColor,
                            selectedColor: currentColor,
                            saturation: _hsv.saturation,
                            value: _hsv.value,
                            hairline: colors.hairline,
                          ),
                        ),
                      ),
                    ),
                  ),

                  const SizedBox(height: 10),

                  // 360° Hue spectrum bar
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (event) {
                        _huePointer = event.pointer;
                        _pickFromHue(event.localPosition, innerWidth);
                      },
                      onPointerMove: (event) {
                        if (event.pointer != _huePointer) return;
                        _pickFromHue(event.localPosition, innerWidth);
                      },
                      onPointerUp: (event) {
                        if (event.pointer == _huePointer) _huePointer = null;
                      },
                      onPointerCancel: (event) {
                        if (event.pointer == _huePointer) _huePointer = null;
                      },
                      child: SizedBox(
                        width: innerWidth,
                        height: hueHeight,
                        child: CustomPaint(
                          painter: _HueBarPainter(
                            hue: _hsv.hue,
                            pureHueColor: pureHueColor,
                            hairline: colors.hairline,
                          ),
                        ),
                      ),
                    ),
                  ),

                  const SizedBox(height: 10),

                  // Quick / recent custom shades strip
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      for (final recentArgb in widget.recentColors)
                        _QuickShadeDot(
                          color: Color(recentArgb),
                          selected: (recentArgb | 0xFF000000) == currentArgb,
                          accent: theme.accent,
                          hairline: colors.hairline,
                          onTap: () {
                            final nextHsv = HsvColorValue.fromArgb(
                              recentArgb,
                              fallbackHue: _hsv.hue,
                            );
                            _updateHsv(nextHsv);
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickShadeDot extends StatelessWidget {
  const _QuickShadeDot({
    required this.color,
    required this.selected,
    required this.accent,
    required this.hairline,
    required this.onTap,
  });

  final Color color;
  final bool selected;
  final Color accent;
  final Color hairline;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? accent : const Color(0x00000000),
              width: 1.8,
            ),
          ),
          child: Container(
            width: 21,
            height: 21,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: hairline, width: 0.8),
            ),
          ),
        ),
      ),
    );
  }
}

class _SvSquarePainter extends CustomPainter {
  const _SvSquarePainter({
    required this.pureHueColor,
    required this.selectedColor,
    required this.saturation,
    required this.value,
    required this.hairline,
  });

  final Color pureHueColor;
  final Color selectedColor;
  final double saturation;
  final double value;
  final Color hairline;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(12.0));

    canvas.save();
    canvas.clipRRect(rrect);

    // Horizontal white -> pure hue gradient.
    final satPaint = Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(size.width, 0),
        <Color>[const Color(0xFFFFFFFF), pureHueColor],
      );
    canvas.drawRect(rect, satPaint);

    // Vertical transparent -> black gradient.
    final valPaint = Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(0, size.height),
        const <Color>[Color(0x00000000), Color(0xFF000000)],
      );
    canvas.drawRect(rect, valPaint);
    canvas.restore();

    // Subtle crisp border.
    final borderPaint = Paint()
      ..color = hairline.withValues(alpha: 0.8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..isAntiAlias = true;
    canvas.drawRRect(rrect, borderPaint);

    // Dual-contrast reticle handle at (S, 1 - V).
    final cx = (saturation.clamp(0.0, 1.0) * size.width);
    final cy = ((1.0 - value.clamp(0.0, 1.0)) * size.height);
    final center = Offset(cx, cy);

    canvas.drawCircle(
      center,
      9.0,
      Paint()
        ..color = selectedColor
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
    canvas.drawCircle(
      center,
      9.5,
      Paint()
        ..color = const Color(0xB3000000)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..isAntiAlias = true,
    );
    canvas.drawCircle(
      center,
      8.5,
      Paint()
        ..color = const Color(0xFFFFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _SvSquarePainter oldDelegate) =>
      oldDelegate.pureHueColor != pureHueColor ||
      oldDelegate.selectedColor != selectedColor ||
      oldDelegate.saturation != saturation ||
      oldDelegate.value != value ||
      oldDelegate.hairline != hairline;
}

class _HueBarPainter extends CustomPainter {
  const _HueBarPainter({
    required this.hue,
    required this.pureHueColor,
    required this.hairline,
  });

  final double hue;
  final Color pureHueColor;
  final Color hairline;

  static const List<Color> _hueStops = <Color>[
    Color(0xFFFF0000),
    Color(0xFFFFFF00),
    Color(0xFF00FF00),
    Color(0xFF00FFFF),
    Color(0xFF0000FF),
    Color(0xFFFF00FF),
    Color(0xFFFF0000),
  ];

  static const List<double> _hueColorStops = <double>[
    0.0,
    1.0 / 6.0,
    2.0 / 6.0,
    3.0 / 6.0,
    4.0 / 6.0,
    5.0 / 6.0,
    1.0,
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final trackHeight = 14.0;
    final top = (size.height - trackHeight) * 0.5;
    final trackRect = Rect.fromLTWH(0, top, size.width, trackHeight);
    final rrect = RRect.fromRectAndRadius(
      trackRect,
      Radius.circular(trackHeight * 0.5),
    );

    final trackPaint = Paint()
      ..shader = ui.Gradient.linear(
        Offset(0, top),
        Offset(size.width, top),
        _hueStops,
        _hueColorStops,
      );
    canvas.drawRRect(rrect, trackPaint);

    canvas.drawRRect(
      rrect,
      Paint()
        ..color = hairline.withValues(alpha: 0.7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..isAntiAlias = true,
    );

    final thumbRadius = size.height * 0.5 - 1.5;
    final t = (hue / 360.0).clamp(0.0, 1.0);
    final cx = (t * size.width).clamp(thumbRadius, size.width - thumbRadius);
    final center = Offset(cx, size.height * 0.5);

    canvas.drawCircle(
      center,
      thumbRadius,
      Paint()
        ..color = pureHueColor
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
    canvas.drawCircle(
      center,
      thumbRadius + 0.5,
      Paint()
        ..color = const Color(0x99000000)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..isAntiAlias = true,
    );
    canvas.drawCircle(
      center,
      thumbRadius - 0.5,
      Paint()
        ..color = const Color(0xFFFFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _HueBarPainter oldDelegate) =>
      oldDelegate.hue != hue ||
      oldDelegate.pureHueColor != pureHueColor ||
      oldDelegate.hairline != hairline;
}
