import 'dart:async';
import 'dart:io';

import 'package:denial_flutter_sdk/input.dart';
import 'package:denial_flutter_sdk/models.dart';
import 'package:denial_flutter_sdk/popups.dart';
import 'package:denial_flutter_sdk/settings.dart';
import 'package:denial_flutter_sdk/state.dart';
import 'package:denial_flutter_sdk/system_services.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'annotation_model.dart';
import 'annotation_overlay.dart';
import 'corner_gesture.dart';
import 'evdev_stylus.dart';
import 'settings.dart';

/// Immutable UI state of the screen annotation session.
@immutable
final class AnnotateState {
  const AnnotateState({
    this.active = false,
    this.tool = AnnotationTool.pen,
    this.eraserMode = EraserMode.pixel,
    this.colorValue = 0xFFFF3B30,
    this.customColorValue = kDefaultCustomColorValue,
    this.usingCustomColor = false,
    this.colorPickerOpen = false,
    this.recentCustomColors = kDefaultRecentCustomColors,
    this.penWidthIndex = 1,
    this.eraserWidthIndex = 1,
    this.stylusOnly = false,
    this.toolbarCollapsed = false,
    this.toolbarHiddenForScreenshot = false,
    this.canUndo = false,
    this.canRedo = false,
    this.strokeCount = 0,
    this.hasInk = false,
    this.triggerGeneration = 0,
    this.triggeredByCorner = false,
    this.stylusRubberActive = false,
    this.clearUndoBannerVisible = false,
  });

  final bool active;
  final AnnotationTool tool;
  final EraserMode eraserMode;
  final int colorValue;
  final int customColorValue;
  final bool usingCustomColor;
  final bool colorPickerOpen;
  final List<int> recentCustomColors;
  final int penWidthIndex;
  final int eraserWidthIndex;
  final bool stylusOnly;
  final bool toolbarCollapsed;
  final bool toolbarHiddenForScreenshot;
  final bool canUndo;
  final bool canRedo;
  final int strokeCount;
  final bool hasInk;

  /// Incremented each time annotation opens, allowing the entry animation to
  /// replay cleanly on subsequent activations.
  final int triggerGeneration;
  final bool triggeredByCorner;

  /// True while the hardware stylus is currently reporting `BTN_TOOL_RUBBER`
  /// (e.g. Huawei M-Pencil side double-tap eraser mode).
  final bool stylusRubberActive;

  /// Briefly shown after tapping Clear Screen so accidental clears can be
  /// restored with a single tap on Undo.
  final bool clearUndoBannerVisible;

  double get penWidth => kPenWidths[penWidthIndex.clamp(0, kPenWidths.length - 1)];
  double get eraserWidth =>
      kEraserWidths[eraserWidthIndex.clamp(0, kEraserWidths.length - 1)];

  /// Effective drawing tool accounting for hardware stylus rubber override.
  AnnotationTool get effectiveTool =>
      stylusRubberActive ? AnnotationTool.eraser : tool;

  AnnotateState copyWith({
    bool? active,
    AnnotationTool? tool,
    EraserMode? eraserMode,
    int? colorValue,
    int? customColorValue,
    bool? usingCustomColor,
    bool? colorPickerOpen,
    List<int>? recentCustomColors,
    int? penWidthIndex,
    int? eraserWidthIndex,
    bool? stylusOnly,
    bool? toolbarCollapsed,
    bool? toolbarHiddenForScreenshot,
    bool? canUndo,
    bool? canRedo,
    int? strokeCount,
    bool? hasInk,
    int? triggerGeneration,
    bool? triggeredByCorner,
    bool? stylusRubberActive,
    bool? clearUndoBannerVisible,
  }) => AnnotateState(
    active: active ?? this.active,
    tool: tool ?? this.tool,
    eraserMode: eraserMode ?? this.eraserMode,
    colorValue: colorValue ?? this.colorValue,
    customColorValue: customColorValue ?? this.customColorValue,
    usingCustomColor: usingCustomColor ?? this.usingCustomColor,
    colorPickerOpen: colorPickerOpen ?? this.colorPickerOpen,
    recentCustomColors: recentCustomColors ?? this.recentCustomColors,
    penWidthIndex: penWidthIndex ?? this.penWidthIndex,
    eraserWidthIndex: eraserWidthIndex ?? this.eraserWidthIndex,
    stylusOnly: stylusOnly ?? this.stylusOnly,
    toolbarCollapsed: toolbarCollapsed ?? this.toolbarCollapsed,
    toolbarHiddenForScreenshot:
        toolbarHiddenForScreenshot ?? this.toolbarHiddenForScreenshot,
    canUndo: canUndo ?? this.canUndo,
    canRedo: canRedo ?? this.canRedo,
    strokeCount: strokeCount ?? this.strokeCount,
    hasInk: hasInk ?? this.hasInk,
    triggerGeneration: triggerGeneration ?? this.triggerGeneration,
    triggeredByCorner: triggeredByCorner ?? this.triggeredByCorner,
    stylusRubberActive: stylusRubberActive ?? this.stylusRubberActive,
    clearUndoBannerVisible:
        clearUndoBannerVisible ?? this.clearUndoBannerVisible,
  );
}

final annotateControllerProvider =
    NotifierProvider<AnnotateController, AnnotateState>(
      AnnotateController.new,
    );

/// Keeps the global stylus corner-swipe watcher alive for the shell's lifetime
/// (wired through [AnnotateRuntimeHook] in `ShellWindowRulesBinding`).
final annotateWatcherKeepAliveProvider = Provider<void>((ref) {
  ref.read(annotateControllerProvider.notifier).ensureWatcherStarted();
  AnnotateActionBridge.bind(ref);
  ref.onDispose(() => AnnotateActionBridge.unbind(ref));
});

/// Lightweight bridge letting `ShellAction.invoke` (which does not receive a
/// `WidgetRef`) invoke the live `AnnotateController` safely across shell reloads.
abstract final class AnnotateActionBridge {
  static Ref? _ref;

  static void bind(Ref ref) {
    _ref = ref;
  }

  static void unbind(Ref ref) {
    if (identical(_ref, ref)) {
      _ref = null;
    }
  }

  static void toggle() {
    final ref = _ref;
    if (ref == null || !ref.mounted) return;
    ref.read(annotateControllerProvider.notifier).toggle();
  }

  static void clear() {
    final ref = _ref;
    if (ref == null || !ref.mounted) return;
    ref.read(annotateControllerProvider.notifier).clearAll();
  }
}

final class AnnotateController extends Notifier<AnnotateState> {
  static const String _popupKeyName = 'denial_annotate.overlay';

  final AnnotationDocument _document = AnnotationDocument();
  final ChangeNotifier canvasRepaint = _CanvasRepaintNotifier();

  AnnotationStroke? _activeStroke;
  List<StrokePoint>? _activePoints;
  Offset? _eraserCursor;
  bool _strokeEraseSnapshotTaken = false;

  ShellPopupHandle? _popupHandle;
  EvdevStylusWatcher? _watcher;
  Timer? _delayedOpenTimer;
  Timer? _screenshotRestoreTimer;
  Timer? _cornerLiftFallbackTimer;
  Timer? _shadeDismissTimer;
  Timer? _clearBannerTimer;

  /// True between a stylus corner swipe trigger and the moment the pen lifts
  /// from that triggering gesture so the swipe never leaves a stray line.
  bool _awaitingCornerStrokeLift = false;

  /// Latest normalized hardware stylus pressure `[0, 1]` from evdev.
  double _liveStylusPressure = 0.5;
  bool _liveStylusTouching = false;
  bool _liveStylusHasPressure = false;

  /// Cached screen geometry pushed to the evdev worker isolate.
  StylusScreenTransform _screenTransform = StylusScreenTransform.normal;
  double _screenWidthLp = 1463.0;
  double _screenHeightLp = 914.0;
  int _outputRefreshSerial = 0;

  @override
  AnnotateState build() {
    final settings = ref.read(shellSettingsProvider);

    ref.listen<bool>(
      shellControllerProvider.select((s) => s.locked),
      (_, locked) {
        _syncWatcherConfig(locked: locked);
        if (locked && state.active) {
          _onExternallyClosed(resetCanvasIfConfigured: true);
        }
      },
    );

    ref.listen<List<ManagedShellPopup>>(shellPopupControllerProvider, (
      previous,
      next,
    ) {
      if (!state.active) return;
      final stillMounted = next.any(
        (popup) => popup.keyName == _popupKeyName && !popup.closing,
      );
      if (!stillMounted) {
        _onExternallyClosed(resetCanvasIfConfigured: true);
      }
    });

    ref.listen<DisplayLayout?>(displayLayoutProvider, (_, layout) {
      if (layout != null) {
        _applyDisplayLayoutFallback(layout);
        unawaited(_refreshOutputTransform());
      }
    });

    ref.listen<ShellSettings>(shellSettingsProvider, (_, next) {
      _syncWatcherConfig(settings: next);
    });

    ref.onDispose(() {
      _delayedOpenTimer?.cancel();
      _screenshotRestoreTimer?.cancel();
      _cornerLiftFallbackTimer?.cancel();
      _shadeDismissTimer?.cancel();
      _clearBannerTimer?.cancel();
      _watcher?.dispose();
      _watcher = null;
      canvasRepaint.dispose();
    });

    final initialLayout = ref.read(displayLayoutProvider);
    if (initialLayout != null) {
      _applyDisplayLayoutFallback(initialLayout);
    }

    return AnnotateState(
      stylusOnly: stylusOnlyDefaultOption.read(settings),
    );
  }

  List<AnnotationStroke> get committedStrokes => _document.strokes;
  int get documentRevision => _document.revision;
  int get documentFullRebuildRevision => _document.fullRebuildRevision;
  AnnotationStroke? get activeStroke => _activeStroke;
  Offset? get eraserCursor => _eraserCursor;
  bool get awaitingCornerStrokeLift => _awaitingCornerStrokeLift;

  double get liveStylusPressure =>
      _watcher?.hasLivePressure == true ? _watcher!.livePressure : _liveStylusPressure;
  bool get hasLiveStylusPressure =>
      (_watcher?.hasLivePressure ?? false) || _liveStylusHasPressure;

  void ensureWatcherStarted() {
    if (_watcher != null || !Platform.isLinux) return;
    final watcher = EvdevStylusWatcher(
      onCornerSwipeTriggered: _handleCornerSwipeTriggered,
      onLiveTelemetry: _handleLiveStylusTelemetry,
    );
    _watcher = watcher;

    final settings = ref.read(shellSettingsProvider);
    final locked = ref.read(shellControllerProvider).locked;
    unawaited(
      watcher.start(
        gestureEnabled: cornerGestureOption.read(settings),
        sensitivity: CornerGestureSensitivity.fromSetting(
          gestureSensitivityOption.read(settings),
        ),
        transform: _screenTransform,
        widthLp: _screenWidthLp,
        heightLp: _screenHeightLp,
        annotationActive: state.active,
        locked: locked,
      ),
    );
    unawaited(_refreshOutputTransform());
  }

  void _applyDisplayLayoutFallback(DisplayLayout layout) {
    final target = _pickStylusDisplayOutput(layout.outputs);
    if (target == null) return;
    _screenWidthLp = target.logicalRect.width;
    _screenHeightLp = target.logicalRect.height;
    _syncWatcherConfig();
  }

  static DisplayOutput? _pickStylusDisplayOutput(List<DisplayOutput> outputs) {
    if (outputs.isEmpty) return null;
    for (final output in outputs) {
      if (!output.inputOnly &&
          (output.name.startsWith('DSI-') ||
              output.name.startsWith('eDP-') ||
              output.name.startsWith('LVDS-'))) {
        return output;
      }
    }
    for (final output in outputs) {
      if (!output.inputOnly) return output;
    }
    return outputs.first;
  }

  static DenialOutput? _pickStylusConfiguredOutput(
    DenialOutputConfiguration config,
  ) {
    final enabled = config.outputs
        .where((o) => o.enabled)
        .toList(growable: false);
    if (enabled.isEmpty) return null;
    for (final output in enabled) {
      if (output.name.startsWith('DSI-') ||
          output.name.startsWith('eDP-') ||
          output.name.startsWith('LVDS-')) {
        return output;
      }
    }
    final primaryName = config.primaryOutput;
    if (primaryName != null) {
      for (final output in enabled) {
        if (output.name == primaryName) return output;
      }
    }
    return enabled.first;
  }

  Future<void> _refreshOutputTransform() async {
    final serial = ++_outputRefreshSerial;
    try {
      final config = await ref
          .read(denialBridgeProvider)
          .readOutputConfiguration();
      if (!ref.mounted || serial != _outputRefreshSerial) return;
      final output = _pickStylusConfiguredOutput(config);
      if (output == null) return;
      _screenTransform = StylusScreenTransform.fromWireName(
        output.transform.wireName,
      );
      _screenWidthLp = output.logicalWidth.toDouble();
      _screenHeightLp = output.logicalHeight.toDouble();
      _syncWatcherConfig();
    } on Object {
      // Output configuration may not be ready during early boot; retry on next
      // DisplayLayout snapshot.
    }
  }

  void _syncWatcherConfig({
    ShellSettings? settings,
    bool? locked,
    bool? active,
  }) {
    final watcher = _watcher;
    if (watcher == null) return;
    final ShellSettings currentSettings =
        settings ?? ref.read(shellSettingsProvider);
    watcher.updateConfig(
      gestureEnabled: cornerGestureOption.read(currentSettings),
      sensitivity: CornerGestureSensitivity.fromSetting(
        gestureSensitivityOption.read(currentSettings),
      ),
      transform: _screenTransform,
      widthLp: _screenWidthLp,
      heightLp: _screenHeightLp,
      annotationActive: active ?? state.active,
      locked: locked ?? ref.read(shellControllerProvider).locked,
    );
  }

  void _handleCornerSwipeTriggered() {
    if (!ref.mounted) return;
    if (ref.read(shellControllerProvider).locked || state.active) return;

    // Provide immediate tactile confirmation that the stylus corner swipe won.
    try {
      ref.read(hapticsServiceProvider).tick();
    } on Object {
      // Haptics hardware may be absent on desktop monitors.
    }

    _awaitingCornerStrokeLift = true;
    _cornerLiftFallbackTimer?.cancel();
    _cornerLiftFallbackTimer = Timer(const Duration(milliseconds: 420), () {
      _awaitingCornerStrokeLift = false;
    });

    open(fromCornerGesture: true);

    // If the fast top-right corner swipe started inside the status bar strip,
    // immediately dismiss any shade pull-down that was nudged along the way.
    _dismissShadeIfOpen();
    _shadeDismissTimer?.cancel();
    _shadeDismissTimer = Timer(const Duration(milliseconds: 140), () {
      if (ref.mounted && state.active) {
        _dismissShadeIfOpen();
      }
    });
  }

  void _handleLiveStylusTelemetry(StylusLiveTelemetryEvent event) {
    if (!ref.mounted) return;
    _liveStylusPressure = event.pressure;
    _liveStylusHasPressure = true;
    final wasTouching = _liveStylusTouching;
    _liveStylusTouching = event.touching;

    if (_awaitingCornerStrokeLift && !event.touching) {
      _awaitingCornerStrokeLift = false;
      _cornerLiftFallbackTimer?.cancel();
      // Dismiss again right after tip-up in case status bar drag-end flicked open.
      _dismissShadeIfOpen();
      Timer(const Duration(milliseconds: 60), () {
        if (ref.mounted && state.active) {
          _dismissShadeIfOpen();
        }
      });
    }

    if (!state.active) return;

    final autoRubber = penDoubleTapEraserOption.read(
      ref.read(shellSettingsProvider),
    );
    final nextRubber = autoRubber && event.isRubber;
    if (nextRubber != state.stylusRubberActive) {
      // End any in-progress stroke cleanly when hardware flips pen <-> rubber.
      if (wasTouching && _activeStroke != null) {
        finishPointerStroke();
      }
      state = state.copyWith(
        stylusRubberActive: nextRubber,
        colorPickerOpen: nextRubber ? false : state.colorPickerOpen,
      );
    }
  }

  /// Opens screen annotation immediately, optionally after dismissing the
  /// host's Quick Settings shade or Desktop Dashboard.
  void open({
    bool fromCornerGesture = false,
    bool dismissShadeFirst = false,
    BuildContext? dismissDashboardFromContext,
  }) {
    if (ref.read(shellControllerProvider).locked) return;
    _delayedOpenTimer?.cancel();

    if (dismissDashboardFromContext != null) {
      _dismissFocusPanelViaEscape(dismissDashboardFromContext);
      _delayedOpenTimer = Timer(const Duration(milliseconds: 180), () {
        if (ref.mounted) _mountOverlay(fromCornerGesture: false);
      });
      return;
    }

    if (dismissShadeFirst) {
      _dismissShadeIfOpen();
      _delayedOpenTimer = Timer(const Duration(milliseconds: 220), () {
        if (ref.mounted) _mountOverlay(fromCornerGesture: false);
      });
      return;
    }

    _mountOverlay(fromCornerGesture: fromCornerGesture);
  }

  void _mountOverlay({required bool fromCornerGesture}) {
    if (state.active || ref.read(shellControllerProvider).locked) return;
    final settings = ref.read(shellSettingsProvider);
    final defaultStylusOnly = stylusOnlyDefaultOption.read(settings);

    final handle = ref
        .read(shellPopupControllerProvider.notifier)
        .show(
          keyName: _popupKeyName,
          debugLabel: 'Screen Annotation',
          pointerPolicy: ShellPointerPolicy.fullScene,
          keyboardPolicy: ShellKeyboardPolicy.capture,
          dismissPolicy: ShellDismissPolicy.none,
          barrierColor: const Color(0x00000000),
          transitionDuration: const Duration(milliseconds: 180),
          reverseTransitionDuration: const Duration(milliseconds: 140),
          transitionBuilder: (context, progress, child) => child,
          builder: (context, handle) => AnnotationOverlay(handle: handle),
        );

    _popupHandle = handle;
    state = state.copyWith(
      active: true,
      stylusOnly: defaultStylusOnly,
      toolbarCollapsed: false,
      toolbarHiddenForScreenshot: false,
      colorPickerOpen: false,
      triggerGeneration: state.triggerGeneration + 1,
      triggeredByCorner: fromCornerGesture,
      stylusRubberActive: false,
    );
    _syncWatcherConfig(active: true);
    // Re-sync output transform in the background so subsequent strokes/gestures
    // always reflect the latest orientation.
    unawaited(_refreshOutputTransform());
  }

  void close() {
    _delayedOpenTimer?.cancel();
    _screenshotRestoreTimer?.cancel();
    _cornerLiftFallbackTimer?.cancel();
    _shadeDismissTimer?.cancel();
    _clearBannerTimer?.cancel();
    _awaitingCornerStrokeLift = false;
    _cancelActiveStroke();

    final handle = _popupHandle;
    _popupHandle = null;
    if (handle != null) {
      handle.close();
    }
    _onExternallyClosed(resetCanvasIfConfigured: true);
  }

  void toggle({
    bool dismissShadeFirst = false,
    BuildContext? dismissDashboardFromContext,
  }) {
    if (state.active) {
      close();
    } else {
      open(
        dismissShadeFirst: dismissShadeFirst,
        dismissDashboardFromContext: dismissDashboardFromContext,
      );
    }
  }

  void _onExternallyClosed({required bool resetCanvasIfConfigured}) {
    _popupHandle = null;
    _cancelActiveStroke();
    _awaitingCornerStrokeLift = false;

    final keep = keepOnExitOption.read(ref.read(shellSettingsProvider));
    if (resetCanvasIfConfigured && !keep && !_document.isEmpty) {
      _document.clear();
    }

    state = state.copyWith(
      active: false,
      toolbarHiddenForScreenshot: false,
      colorPickerOpen: false,
      stylusRubberActive: false,
      clearUndoBannerVisible: false,
      canUndo: _document.canUndo,
      canRedo: _document.canRedo,
      strokeCount: _document.strokes.length,
      hasInk: _document.hasInk,
    );
    _syncWatcherConfig(active: false);
    _notifyCanvas();
  }

  // ---- Tool selection & editing -------------------------------------------

  void selectTool(AnnotationTool tool) {
    if (state.tool == tool && !state.stylusRubberActive) return;
    _cancelActiveStroke();
    final closePicker = tool == AnnotationTool.eraser && state.colorPickerOpen;
    state = state.copyWith(
      tool: tool,
      stylusRubberActive: false,
      colorPickerOpen: closePicker ? false : state.colorPickerOpen,
      recentCustomColors: closePicker
          ? pushRecentCustomColor(
              state.recentCustomColors,
              state.customColorValue,
            )
          : state.recentCustomColors,
    );
  }

  void setEraserMode(EraserMode mode) {
    if (state.eraserMode == mode) return;
    _cancelActiveStroke();
    state = state.copyWith(eraserMode: mode);
  }

  void selectColor(int colorValue) {
    final nextTool = state.effectiveTool == AnnotationTool.eraser
        ? AnnotationTool.pen
        : state.tool;
    final wasOpen = state.colorPickerOpen;
    state = state.copyWith(
      colorValue: colorValue,
      usingCustomColor: false,
      colorPickerOpen: false,
      recentCustomColors: wasOpen
          ? pushRecentCustomColor(
              state.recentCustomColors,
              state.customColorValue,
            )
          : state.recentCustomColors,
      tool: nextTool,
      stylusRubberActive: false,
    );
  }

  /// Selects the arbitrary custom color slot and opens (or toggles) the HSV
  /// palette popover.
  void activateCustomColor({bool togglePicker = true}) {
    final nextTool = state.effectiveTool == AnnotationTool.eraser
        ? AnnotationTool.pen
        : state.tool;
    if (!state.usingCustomColor || state.effectiveTool == AnnotationTool.eraser) {
      _clearBannerTimer?.cancel();
      state = state.copyWith(
        colorValue: state.customColorValue,
        usingCustomColor: true,
        colorPickerOpen: true,
        tool: nextTool,
        stylusRubberActive: false,
        clearUndoBannerVisible: false,
      );
      return;
    }
    if (!togglePicker) return;
    final nextOpen = !state.colorPickerOpen;
    _clearBannerTimer?.cancel();
    state = state.copyWith(
      colorPickerOpen: nextOpen,
      clearUndoBannerVisible: nextOpen ? false : state.clearUndoBannerVisible,
      recentCustomColors: nextOpen
          ? state.recentCustomColors
          : pushRecentCustomColor(
              state.recentCustomColors,
              state.customColorValue,
            ),
    );
  }

  /// Live update while dragging inside the HSV palette popover.
  void updateCustomColor(int colorValue) {
    final opaque = colorValue | 0xFF000000;
    final nextTool = state.effectiveTool == AnnotationTool.eraser
        ? AnnotationTool.pen
        : state.tool;
    state = state.copyWith(
      colorValue: opaque,
      customColorValue: opaque,
      usingCustomColor: true,
      tool: nextTool,
      stylusRubberActive: false,
    );
  }

  /// Closes the HSV palette popover and commits the current custom shade to
  /// the recent history strip.
  void closeColorPicker() {
    if (!state.colorPickerOpen) return;
    state = state.copyWith(
      colorPickerOpen: false,
      recentCustomColors: pushRecentCustomColor(
        state.recentCustomColors,
        state.customColorValue,
      ),
    );
  }

  void selectPenWidthIndex(int index) {
    final clamped = index.clamp(0, kPenWidths.length - 1);
    state = state.copyWith(penWidthIndex: clamped);
  }

  void selectEraserWidthIndex(int index) {
    final clamped = index.clamp(0, kEraserWidths.length - 1);
    state = state.copyWith(eraserWidthIndex: clamped);
  }

  void toggleStylusOnly() {
    state = state.copyWith(stylusOnly: !state.stylusOnly);
  }

  void toggleToolbarCollapsed() {
    final nextCollapsed = !state.toolbarCollapsed;
    final closePicker = nextCollapsed && state.colorPickerOpen;
    state = state.copyWith(
      toolbarCollapsed: nextCollapsed,
      colorPickerOpen: closePicker ? false : state.colorPickerOpen,
      recentCustomColors: closePicker
          ? pushRecentCustomColor(
              state.recentCustomColors,
              state.customColorValue,
            )
          : state.recentCustomColors,
    );
  }

  void undo() {
    _cancelActiveStroke();
    _clearBannerTimer?.cancel();
    if (!_document.undo()) return;
    _syncDocumentFlags(clearUndoBannerVisible: false);
    _notifyCanvas();
  }

  void redo() {
    _cancelActiveStroke();
    _clearBannerTimer?.cancel();
    if (!_document.redo()) return;
    _syncDocumentFlags(clearUndoBannerVisible: false);
    _notifyCanvas();
  }

  void clearAll() {
    final hadActive = _activeStroke != null;
    _cancelActiveStroke();
    final clearedDoc = _document.clear();
    if (!clearedDoc && !hadActive) return;

    try {
      ref.read(hapticsServiceProvider).tick();
    } on Object {
      // Haptics hardware may be absent on desktop monitors.
    }

    _clearBannerTimer?.cancel();
    if (clearedDoc && state.active) {
      _clearBannerTimer = Timer(const Duration(milliseconds: 2600), () {
        if (ref.mounted && state.clearUndoBannerVisible) {
          state = state.copyWith(clearUndoBannerVisible: false);
        }
      });
    }
    _syncDocumentFlags(clearUndoBannerVisible: clearedDoc && state.active);
    if (state.colorPickerOpen) {
      closeColorPicker();
    }
    _notifyCanvas();
  }

  void dismissClearUndoBanner() {
    _clearBannerTimer?.cancel();
    if (state.clearUndoBannerVisible) {
      state = state.copyWith(clearUndoBannerVisible: false);
    }
  }

  /// Captures a clean Denial screenshot containing all drawn annotations while
  /// hiding the floating toolbar so it never obscures the captured image.
  Future<void> captureCleanScreenshot() async {
    if (!state.active || state.toolbarHiddenForScreenshot) return;
    _screenshotRestoreTimer?.cancel();
    state = state.copyWith(
      toolbarHiddenForScreenshot: true,
      colorPickerOpen: false,
    );
    // Give Flutter two frames to repaint without the floating toolbar before
    // asking the compositor to snapshot the scene.
    await Future<void>.delayed(const Duration(milliseconds: 90));
    if (!ref.mounted || !state.active) return;
    ref.read(denialBridgeProvider).takeScreenshot();
    _screenshotRestoreTimer = Timer(const Duration(milliseconds: 420), () {
      if (ref.mounted && state.active) {
        state = state.copyWith(toolbarHiddenForScreenshot: false);
      }
    });
  }

  // ---- Drawing pointer lifecycle ------------------------------------------

  void beginPointerStroke(
    Offset position, {
    required bool isStylus,
    required bool isInvertedStylus,
    required double pointerPressure,
  }) {
    if (!state.active) return;
    if (_awaitingCornerStrokeLift && isStylus) return;
    if (state.clearUndoBannerVisible) {
      dismissClearUndoBanner();
    }

    final autoRubber = penDoubleTapEraserOption.read(
      ref.read(shellSettingsProvider),
    );
    final useEraser =
        state.effectiveTool == AnnotationTool.eraser ||
        (autoRubber && isInvertedStylus);

    if (useEraser) {
      _eraserCursor = position;
      if (state.eraserMode == EraserMode.stroke) {
        _strokeEraseSnapshotTaken = false;
        _applyStrokeErase(position);
        _notifyCanvas();
        return;
      }
      _activePoints = <StrokePoint>[StrokePoint(position.dx, position.dy)];
      _activeStroke = AnnotationStroke(
        tool: AnnotationTool.eraser,
        colorValue: 0x00000000,
        baseWidth: state.eraserWidth,
        points: _activePoints!,
      );
      _notifyCanvas();
      return;
    }

    _eraserCursor = null;
    final pressureEnabled =
        isStylus &&
        pressureSensitiveOption.read(ref.read(shellSettingsProvider));
    final pressure = _resolvePressure(
      isStylus: isStylus,
      pointerPressure: pointerPressure,
    );

    _activePoints = <StrokePoint>[
      StrokePoint(position.dx, position.dy, pressure: pressure),
    ];
    _activeStroke = AnnotationStroke(
      tool: state.tool,
      colorValue: state.colorValue,
      baseWidth: state.penWidth,
      points: _activePoints!,
      pressureSensitive: pressureEnabled && state.tool == AnnotationTool.pen,
    );
    _notifyCanvas();
  }

  void updatePointerStroke(
    Offset position, {
    required bool isStylus,
    required double pointerPressure,
  }) {
    if (!state.active) return;
    if (_awaitingCornerStrokeLift && isStylus) return;
    if (state.clearUndoBannerVisible) {
      dismissClearUndoBanner();
    }

    if (state.effectiveTool == AnnotationTool.eraser &&
        state.eraserMode == EraserMode.stroke &&
        _eraserCursor != null) {
      _eraserCursor = position;
      _applyStrokeErase(position);
      _notifyCanvas();
      return;
    }

    final points = _activePoints;
    final stroke = _activeStroke;
    if (points == null || stroke == null) return;

    if (stroke.tool == AnnotationTool.eraser) {
      _eraserCursor = position;
    }

    // Coalesce micro-jitter below 1.2 logical pixels so paths stay buttery smooth.
    final last = points.last;
    final dx = position.dx - last.x;
    final dy = position.dy - last.y;
    if (dx * dx + dy * dy < 1.44) return;

    final pressure = _resolvePressure(
      isStylus: isStylus,
      pointerPressure: pointerPressure,
    );
    points.add(StrokePoint(position.dx, position.dy, pressure: pressure));
    _notifyCanvas();
  }

  void finishPointerStroke() {
    if (_awaitingCornerStrokeLift) {
      _awaitingCornerStrokeLift = false;
      _cornerLiftFallbackTimer?.cancel();
    }
    _eraserCursor = null;
    _strokeEraseSnapshotTaken = false;
    final stroke = _activeStroke;
    final points = _activePoints;
    _activeStroke = null;
    _activePoints = null;

    if (stroke != null && points != null && points.isNotEmpty) {
      _document.addStroke(
        AnnotationStroke.withBounds(
          tool: stroke.tool,
          colorValue: stroke.colorValue,
          baseWidth: stroke.baseWidth,
          points: points,
          pressureSensitive: stroke.pressureSensitive,
        ),
      );
      _syncDocumentFlags();
    }
    _notifyCanvas();
  }

  void cancelPointerStroke() {
    _cancelActiveStroke();
    _notifyCanvas();
  }

  void _cancelActiveStroke() {
    _activeStroke = null;
    _activePoints = null;
    _eraserCursor = null;
    _strokeEraseSnapshotTaken = false;
  }

  void _applyStrokeErase(Offset position) {
    final removed = _document.eraseStrokesAt(
      position.dx,
      position.dy,
      state.eraserWidth * 0.5,
      recordUndo: !_strokeEraseSnapshotTaken,
    );
    if (removed) {
      _strokeEraseSnapshotTaken = true;
      _syncDocumentFlags();
    }
  }

  double _resolvePressure({
    required bool isStylus,
    required double pointerPressure,
  }) {
    if (isStylus) {
      final watcher = _watcher;
      if (watcher != null && watcher.hasLivePressure) {
        return watcher.livePressure;
      }
      if (_liveStylusHasPressure) {
        return _liveStylusPressure.clamp(0.0, 1.0);
      }
    }
    if (pointerPressure.isFinite && pointerPressure > 0.0) {
      return pointerPressure.clamp(0.0, 1.0);
    }
    return 0.5;
  }

  void _syncDocumentFlags({bool? clearUndoBannerVisible}) {
    state = state.copyWith(
      canUndo: _document.canUndo,
      canRedo: _document.canRedo,
      strokeCount: _document.strokes.length,
      hasInk: _document.hasInk,
      clearUndoBannerVisible: clearUndoBannerVisible,
    );
  }

  void _notifyCanvas() {
    (canvasRepaint as _CanvasRepaintNotifier).bump();
  }

  // ---- Host shade/dashboard dismissal via public Flutter Focus API --------

  static KeyDownEvent _syntheticEscapeEvent() => KeyDownEvent(
    physicalKey: PhysicalKeyboardKey.escape,
    logicalKey: LogicalKeyboardKey.escape,
    timeStamp: Duration(microseconds: DateTime.now().microsecondsSinceEpoch),
  );

  /// Dismisses Denial's mobile Quick Settings shade if open/dragging, using
  /// only public Flutter Focus tree APIs (`FocusNode.onKeyEvent`).
  static void _dismissShadeIfOpen() {
    const shadeKey = ValueKey<String>('shade-pages');
    final event = _syntheticEscapeEvent();
    for (final node in FocusManager.instance.rootScope.descendants) {
      final handler = node.onKeyEvent;
      if (handler == null) continue;
      if (node.context?.widget.key == shadeKey) {
        handler(node, event);
        return;
      }
    }
  }

  /// Dismisses the enclosing focusable host panel (e.g. Desktop Dashboard)
  /// using only public Flutter `Focus.maybeOf` ancestor traversal.
  static void _dismissFocusPanelViaEscape(BuildContext context) {
    final event = _syntheticEscapeEvent();
    FocusNode? node = Focus.maybeOf(context);
    while (node != null) {
      final handler = node.onKeyEvent;
      if (handler != null) {
        if (handler(node, event) == KeyEventResult.handled) {
          return;
        }
      }
      node = node.parent;
    }
  }
}

final class _CanvasRepaintNotifier extends ChangeNotifier {
  void bump() => notifyListeners();
}
