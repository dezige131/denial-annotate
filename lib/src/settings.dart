import 'package:denial_flutter_sdk/plugin_settings.dart';
import 'package:flutter/widgets.dart';

/// Whether the stylus-only top-right corner inward swipe triggers annotation.
const cornerGestureOption = SwitchOption(
  'denial_annotate.cornerGesture',
  initial: true,
);

/// Sensitivity preset for the top-right stylus swipe (`relaxed` / `normal` / `strict`).
const gestureSensitivityOption = ChoiceOption(
  'denial_annotate.gestureSensitivity',
  initial: 'normal',
);

/// Whether hardware stylus pressure modulates pen stroke thickness.
const pressureSensitiveOption = SwitchOption(
  'denial_annotate.pressureSensitive',
  initial: true,
);

/// Default palm-rejection state when entering annotation mode (stylus-only draw).
const stylusOnlyDefaultOption = SwitchOption(
  'denial_annotate.stylusOnlyDefault',
  initial: false,
);

/// Whether exiting annotation keeps strokes on canvas for the next session.
const keepOnExitOption = SwitchOption(
  'denial_annotate.keepOnExit',
  initial: false,
);

/// Whether stylus rubber / M-Pencil side double-tap auto-switches to eraser.
const penDoubleTapEraserOption = SwitchOption(
  'denial_annotate.penDoubleTapEraser',
  initial: true,
);

bool isChineseLocale(BuildContext context) {
  final locale = Localizations.maybeLocaleOf(context);
  return locale?.languageCode == 'zh';
}

List<SettingsEntry> buildAnnotateSettingsRows(BuildContext context) {
  final zh = isChineseLocale(context);
  return <SettingsEntry>[
    SettingsRow(
      cornerGestureOption,
      label: zh ? '手写笔右上角快滑触发' : 'Top-right stylus corner swipe',
      description: zh
          ? '使用手写笔从屏幕右上角向中间较快滑动即可开启屏幕批注（仅响应手写笔）'
          : 'Swipe quickly inward from the top-right corner with a stylus to open screen annotation',
    ),
    SettingsRow(
      gestureSensitivityOption,
      label: zh ? '右上角手势灵敏度' : 'Corner swipe sensitivity',
      description: zh
          ? '调整角落热区大小与触发滑动速度'
          : 'Adjust corner zone size and required flick speed',
      choices: zh
          ? const {'relaxed': '宽松', 'normal': '标准', 'strict': '严格'}
          : const {
              'relaxed': 'Relaxed',
              'normal': 'Standard',
              'strict': 'Strict',
            },
    ),
    SettingsRow(
      pressureSensitiveOption,
      label: zh ? '画笔压感粗细' : 'Pressure-sensitive pen strokes',
      description: zh
          ? '根据手写笔压感动态调节笔锋粗细'
          : 'Use stylus pressure levels to vary pen width naturally',
    ),
    SettingsRow(
      stylusOnlyDefaultOption,
      label: zh ? '默认开启仅笔书写（防误触）' : 'Stylus-only drawing by default',
      description: zh
          ? '画布忽略手指与手掌触摸，仅允许手写笔书写（工具栏仍支持手指点击）'
          : 'Ignore finger touches on the canvas to prevent palm input (toolbar still accepts touch)',
    ),
    SettingsRow(
      penDoubleTapEraserOption,
      label: zh ? '手写笔自动切橡皮' : 'Stylus eraser switch',
      description: zh
          ? '响应笔尾橡皮或 M-Pencil 双击笔身自动切换橡皮擦'
          : 'Automatically switch between pen and eraser on stylus rubber / M-Pencil double-tap',
    ),
    SettingsRow(
      keepOnExitOption,
      label: zh ? '退出时保留笔迹' : 'Keep strokes after closing',
      description: zh
          ? '关闭批注后保留画布笔迹，下次进入继续编辑；关闭则每次退出自动清屏'
          : 'Preserve drawings when exiting annotation instead of starting with a clean canvas',
    ),
  ];
}
