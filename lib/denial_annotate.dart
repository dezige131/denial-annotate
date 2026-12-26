@Plugin()
library;

import 'package:denial_flutter_sdk/actions.dart';
import 'package:denial_flutter_sdk/dashboard.dart';
import 'package:denial_flutter_sdk/plugin_settings.dart';
import 'package:denial_flutter_sdk/status_bar.dart';
import 'package:denial_flutter_sdk/theme.dart';
import 'package:denial_flutter_sdk/window_rules.dart';
import 'package:denial_sdk/composition.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show Icons;

import 'src/annotate_controller.dart';
import 'src/settings.dart';

export 'src/annotation_model.dart';
export 'src/corner_gesture.dart';
export 'src/settings.dart';

/// Mounts the passive stylus evdev watcher at the shell root across both
/// mobile/tablet and desktop presentations without injecting any window rules.
@Provides(ShellWindowRules)
final class AnnotateRuntimeHook implements ShellWindowRules {
  const AnnotateRuntimeHook();

  @override
  List<WindowRule> watch(WidgetRef ref) {
    ref.watch(annotateWatcherKeepAliveProvider);
    return const <WindowRule>[];
  }
}

/// Settings page exposed under Denial Settings → Plugins → Screen Annotate.
@Provides(ShellSettingsPage)
final class ScreenAnnotateSettings implements ShellSettingsPage {
  const ScreenAnnotateSettings();

  @override
  String get id => 'denial_annotate.settings';

  @override
  String title(BuildContext context) =>
      isChineseLocale(context) ? '屏幕批注' : 'Screen Annotate';

  @override
  List<SettingsEntry> rows(BuildContext context) =>
      buildAnnotateSettingsRows(context);
}

/// Quick Settings tile for tablet/phone mode.
@Provides(ShellQuickTile)
final class AnnotateQuickTile implements ShellQuickTile {
  const AnnotateQuickTile();

  @override
  String get id => 'denial_annotate.tile';

  @override
  QuickTileState watch(BuildContext context, WidgetRef ref) {
    final zh = isChineseLocale(context);
    final state = ref.watch(annotateControllerProvider);
    final subtitle = state.active
        ? (zh ? '批注中' : 'Active')
        : state.hasInk
        ? (zh ? '${state.strokeCount} 笔迹' : '${state.strokeCount} strokes')
        : (zh ? '笔右上角 ↙' : 'Stylus ↙');
    return QuickTileState(
      icon: Icons.draw_rounded,
      title: zh ? '屏幕批注' : 'Annotate',
      subtitle: subtitle,
      active: state.active,
    );
  }

  @override
  void activate(WidgetRef ref) {
    ref
        .read(annotateControllerProvider.notifier)
        .toggle(dismissShadeFirst: true);
  }
}

/// Dashboard card for desktop mode.
@Provides(ShellDashboardCard)
final class AnnotateDashboardCard implements ShellDashboardCard {
  const AnnotateDashboardCard();

  @override
  String get id => 'denial_annotate.card';

  @override
  Widget build(BuildContext context) => const _AnnotateCardBody();
}

class _AnnotateCardBody extends ConsumerWidget {
  const _AnnotateCardBody();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = isChineseLocale(context);
    final state = ref.watch(annotateControllerProvider);
    final controller = ref.read(annotateControllerProvider.notifier);
    final colors = context.shellColors;
    final accent = context.shellTheme.accentPalette.primary;

    return Row(
      children: [
        Expanded(
          child: Semantics(
            button: true,
            label: state.active
                ? (zh ? '关闭屏幕批注' : 'Close screen annotation')
                : (zh ? '开启屏幕批注' : 'Start screen annotation'),
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => controller.toggle(
                  dismissDashboardFromContext: context,
                ),
                child: Row(
                  children: [
                    Icon(
                      state.active ? Icons.close_rounded : Icons.draw_rounded,
                      color: accent,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            zh ? '屏幕批注' : 'Screen Annotate',
                            style: ShellText.base.copyWith(
                              color: colors.panelText,
                            ),
                          ),
                          Text(
                            state.active
                                ? (zh
                                      ? '批注中 · Esc 退出'
                                      : 'Drawing active · Esc to close')
                                : state.hasInk
                                ? (zh
                                      ? '保留 ${state.strokeCount} 条笔迹'
                                      : '${state.strokeCount} saved strokes')
                                : (zh
                                      ? '手写笔从右上角快滑触发'
                                      : 'Stylus swipe from top-right corner'),
                            style: ShellText.base.copyWith(
                              fontSize: 12,
                              color: colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (state.hasInk) ...[
          const SizedBox(width: 8),
          Semantics(
            button: true,
            label: zh ? '清空批注' : 'Clear annotations',
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: controller.clearAll,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Icon(
                    Icons.delete_outline_rounded,
                    size: 18,
                    color: colors.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Subtle status bar mark shown while annotation mode is active or ink remains.
@Provides(ShellStatusMark)
final class AnnotateStatusMark implements ShellStatusMark {
  const AnnotateStatusMark();

  @override
  String get id => 'denial_annotate.status';

  @override
  StatusMarkState? watch(BuildContext context, WidgetRef ref) {
    final active = ref.watch(
      annotateControllerProvider.select((s) => s.active || s.hasInk),
    );
    if (!active) return null;
    return StatusMarkState(
      icon: Icons.draw_rounded,
      label: isChineseLocale(context) ? '屏幕批注已开启' : 'Screen annotation active',
      private: true,
    );
  }
}

/// Global keyboard/shortcut action to toggle screen annotation.
@Provides(ShellAction)
final class ToggleAnnotateAction implements ShellAction {
  const ToggleAnnotateAction();

  @override
  String get id => 'denial_annotate.toggle';

  @override
  String get provider => 'Screen Annotate';

  @override
  String label(BuildContext context) =>
      isChineseLocale(context) ? '开关屏幕批注' : 'Toggle screen annotation';

  @override
  String description(BuildContext context) => isChineseLocale(context)
      ? '开启或关闭透明屏幕批注画板'
      : 'Open or close the transparent screen annotation overlay';

  @override
  void invoke(ShellActionContext context) {
    AnnotateActionBridge.toggle();
  }
}

/// Global keyboard/shortcut action to clear all strokes on the annotation layer.
@Provides(ShellAction)
final class ClearAnnotateAction implements ShellAction {
  const ClearAnnotateAction();

  @override
  String get id => 'denial_annotate.clear';

  @override
  String get provider => 'Screen Annotate';

  @override
  String label(BuildContext context) =>
      isChineseLocale(context) ? '清空屏幕批注' : 'Clear screen annotations';

  @override
  String description(BuildContext context) => isChineseLocale(context)
      ? '清空屏幕批注画布上的所有笔迹'
      : 'Erase all drawn strokes from the screen annotation canvas';

  @override
  void invoke(ShellActionContext context) {
    AnnotateActionBridge.clear();
  }
}
