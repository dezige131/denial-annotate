import 'dart:math' as math;

import 'package:denial_flutter_sdk/effects.dart';
import 'package:denial_flutter_sdk/popups.dart';
import 'package:denial_flutter_sdk/state.dart';
import 'package:denial_flutter_sdk/theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show Icons;

import 'annotate_controller.dart';
import 'annotation_model.dart';
import 'annotation_painter.dart';
import 'color_picker_popover.dart';
import 'settings.dart';

/// Full-screen transparent annotation canvas + draggable glass floating toolbar
/// hosted inside Denial's native [ShellPopupHost].
class AnnotationOverlay extends ConsumerStatefulWidget {
  const AnnotationOverlay({super.key, required this.handle});

  final ShellPopupHandle handle;

  @override
  ConsumerState<AnnotationOverlay> createState() => _AnnotationOverlayState();
}

class _AnnotationOverlayState extends ConsumerState<AnnotationOverlay>
    with TickerProviderStateMixin {
  late final AnimationController _entryController;
  late final AnimationController _rippleController;
  final FocusNode _keyboardFocus = FocusNode(debugLabel: 'denial_annotate_keys');
  final AnnotationInkCache _inkCache = AnnotationInkCache();

  /// Active drawing pointer ID so simultaneous palm/finger contacts never
  /// hijack or split an in-progress stylus stroke.
  int? _activePointerId;
  bool _activePointerIsStylus = false;

  /// Floating toolbar center-bottom anchor in screen coordinates. Null until
  /// first layout or user drag (defaults to bottom-center above home pill).
  Offset? _toolbarTopLeft;
  Size _toolbarSize = const Size(520, 96);
  bool _draggingToolbar = false;
  int _lastTriggerGeneration = -1;

  @override
  void initState() {
    super.initState();
    final reduced = WidgetsBinding
        .instance
        .platformDispatcher
        .accessibilityFeatures
        .disableAnimations;
    _entryController = MotionController(
      vsync: this,
      duration: reduced ? Duration.zero : const Duration(milliseconds: 220),
    )..forward();
    _rippleController = MotionController(
      vsync: this,
      duration: reduced ? Duration.zero : const Duration(milliseconds: 360),
    );

    final initial = ref.read(annotateControllerProvider);
    _lastTriggerGeneration = initial.triggerGeneration;
    if (initial.triggeredByCorner) {
      _rippleController.forward(from: 0);
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _keyboardFocus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _inkCache.dispose();
    _keyboardFocus.dispose();
    _entryController.dispose();
    _rippleController.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final controller = ref.read(annotateControllerProvider.notifier);
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.escape) {
      if (ref.read(annotateControllerProvider).colorPickerOpen) {
        controller.closeColorPicker();
      } else {
        controller.close();
      }
      return KeyEventResult.handled;
    }
    if (ctrl && key == LogicalKeyboardKey.keyZ) {
      if (shift) {
        controller.redo();
      } else {
        controller.undo();
      }
      return KeyEventResult.handled;
    }
    if (ctrl && key == LogicalKeyboardKey.keyY) {
      controller.redo();
      return KeyEventResult.handled;
    }
    if (!ctrl && key == LogicalKeyboardKey.keyP) {
      controller.selectTool(AnnotationTool.pen);
      return KeyEventResult.handled;
    }
    if (!ctrl && key == LogicalKeyboardKey.keyH) {
      controller.selectTool(AnnotationTool.highlighter);
      return KeyEventResult.handled;
    }
    if (!ctrl && key == LogicalKeyboardKey.keyE) {
      controller.selectTool(AnnotationTool.eraser);
      return KeyEventResult.handled;
    }
    if (!ctrl &&
        (key == LogicalKeyboardKey.keyC ||
            key == LogicalKeyboardKey.delete ||
            key == LogicalKeyboardKey.backspace)) {
      controller.clearAll();
      return KeyEventResult.handled;
    }
    if (!ctrl) {
      if (key == LogicalKeyboardKey.digit9) {
        controller.activateCustomColor();
        return KeyEventResult.handled;
      }
      final digitIndex = _digitKeyToPaletteIndex(key);
      if (digitIndex != null && digitIndex < kAnnotationPalette.length) {
        controller.selectColor(kAnnotationPalette[digitIndex]);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  static int? _digitKeyToPaletteIndex(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.digit1) return 0;
    if (key == LogicalKeyboardKey.digit2) return 1;
    if (key == LogicalKeyboardKey.digit3) return 2;
    if (key == LogicalKeyboardKey.digit4) return 3;
    if (key == LogicalKeyboardKey.digit5) return 4;
    if (key == LogicalKeyboardKey.digit6) return 5;
    if (key == LogicalKeyboardKey.digit7) return 6;
    if (key == LogicalKeyboardKey.digit8) return 7;
    return null;
  }

  void _onCanvasPointerDown(PointerDownEvent event) {
    final state = ref.read(annotateControllerProvider);
    final controller = ref.read(annotateControllerProvider.notifier);

    final isStylus =
        event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus;
    final isTouch = event.kind == PointerDeviceKind.touch;
    final isMouse = event.kind == PointerDeviceKind.mouse;

    if (isMouse && (event.buttons & kPrimaryButton) == 0) {
      return;
    }
    if (state.colorPickerOpen) {
      controller.closeColorPicker();
    }
    if (state.stylusOnly && isTouch) {
      return;
    }
    if (_activePointerId != null) {
      // Let a stylus take over if a stray palm touch started first.
      if (isStylus && !_activePointerIsStylus) {
        controller.cancelPointerStroke();
      } else {
        return;
      }
    }

    _activePointerId = event.pointer;
    _activePointerIsStylus = isStylus;
    controller.beginPointerStroke(
      event.localPosition,
      isStylus: isStylus,
      isInvertedStylus: event.kind == PointerDeviceKind.invertedStylus,
      pointerPressure: event.pressure,
    );
  }

  void _onCanvasPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId) return;
    ref
        .read(annotateControllerProvider.notifier)
        .updatePointerStroke(
          event.localPosition,
          isStylus: _activePointerIsStylus,
          pointerPressure: event.pressure,
        );
  }

  void _onCanvasPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    _activePointerId = null;
    _activePointerIsStylus = false;
    ref.read(annotateControllerProvider.notifier).finishPointerStroke();
  }

  void _onCanvasPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _activePointerId = null;
    _activePointerIsStylus = false;
    ref.read(annotateControllerProvider.notifier).cancelPointerStroke();
  }

  Offset _clampToolbarPosition(Offset raw, Size screen, Size barSize) {
    const margin = 12.0;
    final maxX = math.max(margin, screen.width - barSize.width - margin);
    final maxY = math.max(margin + 36.0, screen.height - barSize.height - margin);
    return Offset(
      raw.dx.clamp(margin, maxX).toDouble(),
      raw.dy.clamp(margin + 36.0, maxY).toDouble(),
    );
  }

  Offset _defaultToolbarPosition(Size screen, Size barSize) {
    final x = (screen.width - barSize.width) * 0.5;
    final y = screen.height - barSize.height - 34.0;
    return _clampToolbarPosition(Offset(x, y), screen, barSize);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(annotateControllerProvider);
    final controller = ref.read(annotateControllerProvider.notifier);
    final screenshotActive = ref.watch(
      screenshotSelectionProvider.select((s) => s != null),
    );

    if (state.triggerGeneration != _lastTriggerGeneration) {
      _lastTriggerGeneration = state.triggerGeneration;
      if (state.triggeredByCorner) {
        _rippleController.forward(from: 0);
      }
    }

    final theme = ShellTheme.of(context);
    final screen = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final hideToolbar = state.toolbarHiddenForScreenshot || screenshotActive;

    // Estimate compact/expanded toolbar bounds cleanly for initial placement
    // and drag clamping.
    final compact = screen.width < 600;
    final estimatedSize = state.toolbarCollapsed
        ? Size(state.strokeCount > 0 ? 164 : 124, 48)
        : Size(
            compact ? math.min(screen.width - 24, 492) : 632,
            compact ? 114 : 100,
          );
    _toolbarSize = estimatedSize;
    final pos = _toolbarTopLeft == null
        ? _defaultToolbarPosition(screen, _toolbarSize)
        : _clampToolbarPosition(_toolbarTopLeft!, screen, _toolbarSize);

    final showColorPicker =
        !hideToolbar &&
        !state.toolbarCollapsed &&
        state.colorPickerOpen &&
        state.effectiveTool != AnnotationTool.eraser;
    final pickerWidth = math.min(264.0, math.max(180.0, screen.width - 24.0));
    final pickerLeft = (pos.dx + (_toolbarSize.width - pickerWidth) * 0.5)
        .clamp(12.0, math.max(12.0, screen.width - pickerWidth - 12.0))
        .toDouble();
    final pickerAboveY = pos.dy - AnnotationColorPickerPopover.estimatedHeight - 10.0;
    final pickerBelowY = pos.dy + _toolbarSize.height + 10.0;
    final pickerTop = pickerAboveY >= 44.0
        ? pickerAboveY
        : pickerBelowY.clamp(
            44.0,
            math.max(
              44.0,
              screen.height - AnnotationColorPickerPopover.estimatedHeight - 12.0,
            ),
          ).toDouble();

    return Focus(
      focusNode: _keyboardFocus,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Full-screen transparent drawing surface.
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _onCanvasPointerDown,
              onPointerMove: _onCanvasPointerMove,
              onPointerUp: _onCanvasPointerUp,
              onPointerCancel: _onCanvasPointerCancel,
              child: RepaintBoundary(
                child: CustomPaint(
                  size: screen,
                  painter: AnnotationCanvasPainter(
                    inkCache: _inkCache,
                    devicePixelRatio: dpr,
                    committedStrokes: () => controller.committedStrokes,
                    documentRevision: () => controller.documentRevision,
                    documentFullRebuildRevision: () =>
                        controller.documentFullRebuildRevision,
                    activeStroke: () => controller.activeStroke,
                    eraserCursor: () => controller.eraserCursor,
                    eraserRadius: () =>
                        ref.read(annotateControllerProvider).eraserWidth * 0.5,
                    isStrokeEraser: () =>
                        ref.read(annotateControllerProvider).eraserMode ==
                        EraserMode.stroke,
                    accentColor: theme.accent,
                    repaint: controller.canvasRepaint,
                  ),
                ),
              ),
            ),
          ),

          // 2. Subtle active-mode frame border & corner entry ripple (hidden on screenshot).
          if (!hideToolbar)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: theme.accent.withValues(alpha: 0.42),
                      width: 2.0,
                    ),
                  ),
                ),
              ),
            ),

          if (!hideToolbar)
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: _rippleController,
                  builder: (context, _) => CustomPaint(
                    painter: CornerEntryRipplePainter(
                      progress: _rippleController.value,
                      accentColor: theme.accent,
                    ),
                  ),
                ),
              ),
            ),

          // 3. Draggable native Denial glass floating toolbar (+ optional undo-clear pill).
          if (!hideToolbar)
            Positioned(
              left: pos.dx,
              top: pos.dy,
              child: RepaintBoundary(
                child: _FloatingAnnotationToolbar(
                  state: state,
                  compact: compact,
                  entryAnimation: _entryController,
                  dragging: _draggingToolbar,
                  onDragStart: () {
                    controller.closeColorPicker();
                    setState(() {
                      _toolbarTopLeft ??= pos;
                      _draggingToolbar = true;
                    });
                  },
                  onDragUpdate: (delta) => setState(() {
                    final base = _toolbarTopLeft ?? pos;
                    _toolbarTopLeft = _clampToolbarPosition(
                      base + delta,
                      screen,
                      _toolbarSize,
                    );
                  }),
                  onDragEnd: () => setState(() => _draggingToolbar = false),
                ),
              ),
            ),

          if (showColorPicker)
            Positioned(
              left: pickerLeft,
              top: pickerTop,
              child: RepaintBoundary(
                child: AnnotationColorPickerPopover(
                  colorValue: state.customColorValue,
                  recentColors: state.recentCustomColors,
                  width: pickerWidth,
                  onColorChanged: controller.updateCustomColor,
                  onClose: controller.closeColorPicker,
                ),
              ),
            ),

          if (!hideToolbar && state.clearUndoBannerVisible && !showColorPicker)
            Positioned(
              left: 0,
              right: 0,
              top: pos.dy >= 106.0
                  ? pos.dy - 48.0
                  : pos.dy + _toolbarSize.height + 10.0,
              child: Center(
                child: _ClearUndoToast(
                  onUndo: controller.undo,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _FloatingAnnotationToolbar extends ConsumerWidget {
  const _FloatingAnnotationToolbar({
    required this.state,
    required this.compact,
    required this.entryAnimation,
    required this.dragging,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final AnnotateState state;
  final bool compact;
  final Animation<double> entryAnimation;
  final bool dragging;
  final VoidCallback onDragStart;
  final ValueChanged<Offset> onDragUpdate;
  final VoidCallback onDragEnd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(annotateControllerProvider.notifier);
    final theme = ShellTheme.of(context);
    final colors = context.shellColors;
    final radius = BorderRadius.circular(
      state.toolbarCollapsed ? 24.0 : math.min(24.0, theme.panelRadius),
    );

    final bgColor = theme.panelColor(colors.panelBackground).withValues(
      alpha: theme.transparencyMode == ShellTransparencyMode.glass ? 0.72 : 0.92,
    );
    final borderColor = dragging
        ? theme.accent.withValues(alpha: 0.75)
        : colors.hairline;

    final Widget body = state.toolbarCollapsed
        ? _CollapsedPill(
            state: state,
            onDragStart: onDragStart,
            onDragUpdate: onDragUpdate,
            onDragEnd: onDragEnd,
            onExpand: controller.toggleToolbarCollapsed,
            onClear: controller.clearAll,
            onClose: controller.close,
          )
        : _ExpandedToolbar(
            state: state,
            compact: compact,
            onDragStart: onDragStart,
            onDragUpdate: onDragUpdate,
            onDragEnd: onDragEnd,
          );

    final Widget constrainedBody = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: math.max(120.0, MediaQuery.sizeOf(context).width - 16.0),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        child: body,
      ),
    );

    // Separate-child ShellBackdropBlur lets Denial's live compositor glass
    // sample the scene behind the toolbar cleanly without extra fade layers.
    // The opaque Listener prevents taps on toolbar padding from leaking ink
    // onto the drawing canvas underneath.
    return AnimatedBuilder(
      animation: entryAnimation,
      builder: (context, child) {
        final t = Curves.easeOutCubic.transform(entryAnimation.value);
        return Transform.translate(
          offset: Offset(0, (1.0 - t) * 18.0),
          child: child,
        );
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        child: ShellBackdropBlur(
          separateChild: true,
          borderRadius: radius,
          opacity: entryAnimation,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: radius,
              border: Border.all(
                color: borderColor,
                width: dragging ? 1.5 : 1.0,
              ),
              boxShadow: const <BoxShadow>[
                BoxShadow(
                  color: Color(0x3D000000),
                  blurRadius: 24,
                  offset: Offset(0, 8),
                ),
              ],
            ),
            child: constrainedBody,
          ),
        ),
      ),
    );
  }
}

class _CollapsedPill extends StatelessWidget {
  const _CollapsedPill({
    required this.state,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onExpand,
    required this.onClear,
    required this.onClose,
  });

  final AnnotateState state;
  final VoidCallback onDragStart;
  final ValueChanged<Offset> onDragUpdate;
  final VoidCallback onDragEnd;
  final VoidCallback onExpand;
  final VoidCallback onClear;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final colors = context.shellColors;
    final activeTool = state.effectiveTool;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _DragHandle(
            onDragStart: onDragStart,
            onDragUpdate: onDragUpdate,
            onDragEnd: onDragEnd,
          ),
          _ToolButton(
            tooltip: 'Expand toolbar',
            selected: false,
            onTap: onExpand,
            child: activeTool == AnnotationTool.eraser
                ? EraserGlyph(
                    color: colors.panelText,
                    size: 18,
                    strokeMode: state.eraserMode == EraserMode.stroke,
                  )
                : Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      color: Color(state.colorValue),
                      shape: BoxShape.circle,
                      border: Border.all(color: colors.hairline, width: 1.5),
                    ),
                  ),
          ),
          if (state.strokeCount > 0)
            _ToolButton(
              tooltip: 'Clear screen',
              selected: false,
              onTap: onClear,
              child: Icon(
                Icons.cleaning_services_rounded,
                size: 17,
                color: colors.panelText,
              ),
            ),
          _ToolButton(
            tooltip: 'Close annotation',
            selected: false,
            onTap: onClose,
            child: Icon(
              Icons.close_rounded,
              size: 18,
              color: colors.panelText,
            ),
          ),
        ],
      ),
    );
  }
}

class _ExpandedToolbar extends ConsumerWidget {
  const _ExpandedToolbar({
    required this.state,
    required this.compact,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final AnnotateState state;
  final bool compact;
  final VoidCallback onDragStart;
  final ValueChanged<Offset> onDragUpdate;
  final VoidCallback onDragEnd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(annotateControllerProvider.notifier);
    final theme = ShellTheme.of(context);
    final colors = context.shellColors;
    final effectiveTool = state.effectiveTool;
    final isEraser = effectiveTool == AnnotationTool.eraser;
    final fg = colors.panelText;
    final muted = colors.textSecondary;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 7 : 8,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Row 1: Drag handle + Tools + Undo/Redo/Clear + Palm/Shot/Collapse/Close
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _DragHandle(
                onDragStart: onDragStart,
                onDragUpdate: onDragUpdate,
                onDragEnd: onDragEnd,
              ),
              _ToolButton(
                tooltip: 'Pen',
                selected: effectiveTool == AnnotationTool.pen,
                accent: theme.accent,
                onTap: () => controller.selectTool(AnnotationTool.pen),
                child: Icon(
                  Icons.edit_rounded,
                  size: 19,
                  color: effectiveTool == AnnotationTool.pen ? theme.accent : fg,
                ),
              ),
              _ToolButton(
                tooltip: 'Highlighter',
                selected: effectiveTool == AnnotationTool.highlighter,
                accent: theme.accent,
                onTap: () => controller.selectTool(AnnotationTool.highlighter),
                child: Icon(
                  Icons.border_color_rounded,
                  size: 19,
                  color: effectiveTool == AnnotationTool.highlighter
                      ? theme.accent
                      : fg,
                ),
              ),
              _ToolButton(
                tooltip: state.stylusRubberActive
                    ? 'Eraser (Stylus)'
                    : 'Eraser',
                selected: isEraser,
                accent: theme.accent,
                onTap: () => controller.selectTool(AnnotationTool.eraser),
                child: EraserGlyph(
                  color: isEraser ? theme.accent : fg,
                  size: 19,
                  strokeMode: state.eraserMode == EraserMode.stroke,
                ),
              ),
              _ToolbarDivider(color: colors.hairline),
              _ToolButton(
                tooltip: 'Undo',
                selected: false,
                enabled: state.canUndo,
                onTap: controller.undo,
                child: Icon(
                  Icons.undo_rounded,
                  size: 19,
                  color: state.canUndo ? fg : muted.withValues(alpha: 0.4),
                ),
              ),
              _ToolButton(
                tooltip: 'Redo',
                selected: false,
                enabled: state.canRedo,
                onTap: controller.redo,
                child: Icon(
                  Icons.redo_rounded,
                  size: 19,
                  color: state.canRedo ? fg : muted.withValues(alpha: 0.4),
                ),
              ),
              _ClearScreenButton(
                label: isChineseLocale(context) ? '清屏' : 'Clear',
                enabled: state.strokeCount > 0,
                fg: fg,
                muted: muted,
                hairline: colors.hairline,
                onTap: controller.clearAll,
              ),
              _ToolbarDivider(color: colors.hairline),
              _ToolButton(
                tooltip: state.stylusOnly
                    ? 'Stylus-only active (palm rejection on)'
                    : 'Allow finger & stylus drawing',
                selected: state.stylusOnly,
                accent: theme.accent,
                onTap: controller.toggleStylusOnly,
                child: Icon(
                  state.stylusOnly
                      ? Icons.do_not_touch_rounded
                      : Icons.touch_app_rounded,
                  size: 18,
                  color: state.stylusOnly ? theme.accent : fg,
                ),
              ),
              _ToolButton(
                tooltip: 'Clean screenshot',
                selected: false,
                onTap: () => controller.captureCleanScreenshot(),
                child: Icon(
                  Icons.photo_camera_rounded,
                  size: 18,
                  color: fg,
                ),
              ),
              _ToolButton(
                tooltip: 'Collapse toolbar',
                selected: false,
                onTap: controller.toggleToolbarCollapsed,
                child: Icon(
                  Icons.unfold_less_rounded,
                  size: 18,
                  color: fg,
                ),
              ),
              _ToolButton(
                tooltip: 'Close annotation (Esc)',
                selected: false,
                onTap: controller.close,
                child: Icon(
                  Icons.close_rounded,
                  size: 19,
                  color: const Color(0xFFFF453A),
                ),
              ),
            ],
          ),

          const SizedBox(height: 6),

          // Row 2: Contextual controls (Palette + Pen Widths OR Eraser Mode + Sizes)
          if (isEraser)
            _EraserOptionsRow(
              mode: state.eraserMode,
              widthIndex: state.eraserWidthIndex,
              hasStrokes: state.strokeCount > 0,
              accent: theme.accent,
              fg: fg,
              muted: muted,
              hairline: colors.hairline,
              onModeChanged: controller.setEraserMode,
              onWidthSelected: controller.selectEraserWidthIndex,
              onClearScreen: controller.clearAll,
            )
          else
            _ColorAndWidthRow(
              selectedColorValue: state.colorValue,
              customColorValue: state.customColorValue,
              usingCustomColor: state.usingCustomColor,
              colorPickerOpen: state.colorPickerOpen,
              widthIndex: state.penWidthIndex,
              compact: compact,
              accent: theme.accent,
              fg: fg,
              hairline: colors.hairline,
              onColorSelected: controller.selectColor,
              onCustomColorTap: controller.activateCustomColor,
              onWidthSelected: controller.selectPenWidthIndex,
            ),
        ],
      ),
    );
  }
}

class _ColorAndWidthRow extends StatelessWidget {
  const _ColorAndWidthRow({
    required this.selectedColorValue,
    required this.customColorValue,
    required this.usingCustomColor,
    required this.colorPickerOpen,
    required this.widthIndex,
    required this.compact,
    required this.accent,
    required this.fg,
    required this.hairline,
    required this.onColorSelected,
    required this.onCustomColorTap,
    required this.onWidthSelected,
  });

  final int selectedColorValue;
  final int customColorValue;
  final bool usingCustomColor;
  final bool colorPickerOpen;
  final int widthIndex;
  final bool compact;
  final Color accent;
  final Color fg;
  final Color hairline;
  final ValueChanged<int> onColorSelected;
  final VoidCallback onCustomColorTap;
  final ValueChanged<int> onWidthSelected;

  @override
  Widget build(BuildContext context) {
    final swatchSize = compact ? 22.0 : 24.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final colorVal in kAnnotationPalette) ...[
          _ColorSwatchButton(
            color: Color(colorVal),
            size: swatchSize,
            selected: !usingCustomColor && selectedColorValue == colorVal,
            accent: accent,
            hairline: hairline,
            onTap: () => onColorSelected(colorVal),
          ),
          SizedBox(width: compact ? 5 : 6),
        ],
        CustomColorSwatchButton(
          customColor: Color(customColorValue),
          size: swatchSize,
          selected: usingCustomColor,
          pickerOpen: colorPickerOpen,
          accent: accent,
          hairline: hairline,
          onTap: onCustomColorTap,
        ),
        SizedBox(width: compact ? 5 : 6),
        _ToolbarDivider(color: hairline),
        for (var i = 0; i < kPenWidths.length; i++) ...[
          _WidthDotButton(
            diameter: 5.0 + i * 3.2,
            selected: widthIndex == i,
            dotColor: Color(selectedColorValue),
            accent: accent,
            hairline: hairline,
            onTap: () => onWidthSelected(i),
          ),
          if (i < kPenWidths.length - 1) const SizedBox(width: 4),
        ],
      ],
    );
  }
}

class _EraserOptionsRow extends StatelessWidget {
  const _EraserOptionsRow({
    required this.mode,
    required this.widthIndex,
    required this.hasStrokes,
    required this.accent,
    required this.fg,
    required this.muted,
    required this.hairline,
    required this.onModeChanged,
    required this.onWidthSelected,
    required this.onClearScreen,
  });

  final EraserMode mode;
  final int widthIndex;
  final bool hasStrokes;
  final Color accent;
  final Color fg;
  final Color muted;
  final Color hairline;
  final ValueChanged<EraserMode> onModeChanged;
  final ValueChanged<int> onWidthSelected;
  final VoidCallback onClearScreen;

  @override
  Widget build(BuildContext context) {
    final zh = isChineseLocale(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ModeChip(
          label: zh ? '局部擦' : 'Pixel',
          selected: mode == EraserMode.pixel,
          accent: accent,
          fg: fg,
          onTap: () => onModeChanged(EraserMode.pixel),
        ),
        const SizedBox(width: 6),
        _ModeChip(
          label: zh ? '整笔擦' : 'Stroke',
          selected: mode == EraserMode.stroke,
          accent: accent,
          fg: fg,
          onTap: () => onModeChanged(EraserMode.stroke),
        ),
        _ToolbarDivider(color: hairline),
        for (var i = 0; i < kEraserWidths.length; i++) ...[
          _WidthDotButton(
            diameter: 8.0 + i * 4.5,
            selected: widthIndex == i,
            dotColor: fg.withValues(alpha: 0.78),
            accent: accent,
            hairline: hairline,
            outlined: true,
            onTap: () => onWidthSelected(i),
          ),
          if (i < kEraserWidths.length - 1) const SizedBox(width: 6),
        ],
        _ToolbarDivider(color: hairline),
        _ClearScreenButton(
          label: zh ? '一键清屏' : 'Clear all',
          enabled: hasStrokes,
          fg: fg,
          muted: muted,
          hairline: hairline,
          compact: true,
          onTap: onClearScreen,
        ),
      ],
    );
  }
}

class _ClearScreenButton extends StatelessWidget {
  const _ClearScreenButton({
    required this.label,
    required this.enabled,
    required this.fg,
    required this.muted,
    required this.hairline,
    required this.onTap,
    this.compact = false,
  });

  final String label;
  final bool enabled;
  final Color fg;
  final Color muted;
  final Color hairline;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final contentColor = enabled
        ? const Color(0xFFFF6961)
        : muted.withValues(alpha: 0.42);
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onTap : null,
          child: Container(
            height: compact ? 28 : 34,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            padding: EdgeInsets.symmetric(horizontal: compact ? 9 : 10),
            decoration: BoxDecoration(
              color: enabled
                  ? const Color(0xFFFF453A).withValues(alpha: 0.14)
                  : const Color(0x00000000),
              borderRadius: BorderRadius.circular(compact ? 14 : 11),
              border: Border.all(
                color: enabled
                    ? const Color(0xFFFF453A).withValues(alpha: 0.45)
                    : hairline.withValues(alpha: 0.5),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.cleaning_services_rounded,
                  size: compact ? 15 : 16,
                  color: contentColor,
                ),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: ShellText.base.copyWith(
                    fontSize: compact ? 12 : 12.5,
                    fontWeight: FontWeight.w500,
                    color: contentColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ClearUndoToast extends StatelessWidget {
  const _ClearUndoToast({required this.onUndo});

  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final zh = isChineseLocale(context);
    final theme = ShellTheme.of(context);
    final colors = context.shellColors;
    final radius = BorderRadius.circular(18);
    final bgColor = theme.panelColor(colors.panelBackground).withValues(
      alpha: theme.transparencyMode == ShellTransparencyMode.glass ? 0.78 : 0.94,
    );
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
                color: Color(0x33000000),
                blurRadius: 16,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.cleaning_services_rounded,
                  size: 15,
                  color: colors.textSecondary,
                ),
                const SizedBox(width: 6),
                Text(
                  zh ? '已清屏' : 'Screen cleared',
                  style: ShellText.base.copyWith(
                    fontSize: 12.5,
                    color: colors.panelText,
                  ),
                ),
                Container(
                  width: 1,
                  height: 14,
                  margin: const EdgeInsets.symmetric(horizontal: 10),
                  color: colors.hairline,
                ),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onUndo,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: Text(
                        zh ? '撤销' : 'Undo',
                        style: ShellText.base.copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: theme.accent,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    required this.label,
    required this.selected,
    required this.accent,
    required this.fg,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final Color fg;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 11),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: 0.22)
                : const Color(0x00000000),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? accent : fg.withValues(alpha: 0.18),
            ),
          ),
          child: Text(
            label,
            style: ShellText.base.copyWith(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? accent : fg,
            ),
          ),
        ),
      ),
    );
  }
}

class _ColorSwatchButton extends StatelessWidget {
  const _ColorSwatchButton({
    required this.color,
    required this.size,
    required this.selected,
    required this.accent,
    required this.hairline,
    required this.onTap,
  });

  final Color color;
  final double size;
  final bool selected;
  final Color accent;
  final Color hairline;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final luminance = color.computeLuminance();
    final checkColor = luminance > 0.55
        ? const Color(0xFF1C1C1E)
        : const Color(0xFFFFFFFF);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: size + 4,
          height: size + 4,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? accent : const Color(0x00000000),
              width: 2.0,
            ),
          ),
          child: Container(
            width: size - 2,
            height: size - 2,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: hairline, width: 0.8),
            ),
            child: selected
                ? Icon(Icons.check_rounded, size: 13, color: checkColor)
                : null,
          ),
        ),
      ),
    );
  }
}

class _WidthDotButton extends StatelessWidget {
  const _WidthDotButton({
    required this.diameter,
    required this.selected,
    required this.dotColor,
    required this.accent,
    required this.hairline,
    this.outlined = false,
    required this.onTap,
  });

  final double diameter;
  final bool selected;
  final Color dotColor;
  final Color accent;
  final Color hairline;
  final bool outlined;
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
            color: selected
                ? accent.withValues(alpha: 0.18)
                : const Color(0x00000000),
            borderRadius: BorderRadius.circular(14),
            border: selected ? Border.all(color: accent, width: 1.2) : null,
          ),
          child: Container(
            width: diameter,
            height: diameter,
            decoration: BoxDecoration(
              color: outlined ? const Color(0x00000000) : dotColor,
              shape: BoxShape.circle,
              border: Border.all(
                color: outlined ? dotColor : hairline,
                width: outlined ? 1.6 : 0.6,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.tooltip,
    required this.selected,
    required this.onTap,
    required this.child,
    this.accent,
    this.enabled = true,
  });

  final String tooltip;
  final bool selected;
  final VoidCallback onTap;
  final Widget child;
  final Color? accent;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final highlight = accent ?? ShellTheme.of(context).accent;
    return Semantics(
      button: true,
      enabled: enabled,
      label: tooltip,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onTap : null,
          child: Container(
            width: 36,
            height: 36,
            margin: const EdgeInsets.symmetric(horizontal: 1.5),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected
                  ? highlight.withValues(alpha: 0.2)
                  : const Color(0x00000000),
              borderRadius: BorderRadius.circular(11),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _DragHandle extends StatelessWidget {
  const _DragHandle({
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final VoidCallback onDragStart;
  final ValueChanged<Offset> onDragUpdate;
  final VoidCallback onDragEnd;

  @override
  Widget build(BuildContext context) {
    final colors = context.shellColors;
    return MouseRegion(
      cursor: SystemMouseCursors.grab,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (_) => onDragStart(),
        onPanUpdate: (details) => onDragUpdate(details.delta),
        onPanEnd: (_) => onDragEnd(),
        onPanCancel: onDragEnd,
        child: SizedBox(
          width: 24,
          height: 36,
          child: Center(
            child: Icon(
              Icons.drag_indicator_rounded,
              size: 18,
              color: colors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _ToolbarDivider extends StatelessWidget {
  const _ToolbarDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 20,
      margin: const EdgeInsets.symmetric(horizontal: 5),
      color: color,
    );
  }
}
