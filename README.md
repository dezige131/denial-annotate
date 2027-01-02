# denial-annotate (`denial_annotate`)

Native screen annotation plugin for the [Denial](https://github.com/denialwm/denial) Wayland desktop and tablet shell, built exclusively against Denial's public plugin SDK (`denial_sdk` / `denial_flutter_sdk`).

适用于 [Denial](https://github.com/denialwm/denial) 桌面与平板环境的原生屏幕批注插件，基于 Denial 官方公共插件 SDK 构建，适用于任意运行 Denial 的 Linux 平板、二合一与桌面设备（支持 Wacom / MPP / USI / 华为 M-Pencil 等所有标准 Linux `evdev` 主动手写笔）。

---

## Features / 功能特性

- **Stylus-Only Top-Right Corner Swipe Trigger / 手写笔专属右上角快滑触发**
  - Passively observes Linux `/dev/input/event*` hardware stylus devices (`BTN_TOOL_PEN` + `ABS_X`/`ABS_Y`) in a lightweight background isolate without grabbing the device — **finger touches, palm contacts, and mouse drags never misfire**.
  - Automatically follows Denial output rotation (`0°` / `90°` / `180°` / `270°`) and logical display geometry, while rejecting horizontal back swipes and vertical status-bar pull-downs.
  - Provides haptic tick + top-right corner glow feedback, ignores the triggering stroke until pen-up so no stray line is drawn, and automatically dismisses any nudged notification shade.
- **Multiple Entry Points / 多入口触发**
  - **Quick Settings Tile** (tablet/phone shade): auto-dismisses the shade and opens annotation.
  - **Desktop Dashboard Card**: shows saved stroke count, one-tap toggle and clear.
  - **Global Shortcut Actions** (`ShellAction`): registers `denial_annotate.toggle` and `denial_annotate.clear` under **Settings → Shortcuts → Denial actions**.
  - **Status Bar Mark** (`ShellStatusMark`): subtle indicator while annotating or holding ink.
- **Full Annotation Toolset / 完整批注工具**
  - **Multi-color Pressure-Sensitive Pen**: 8 curated high-contrast colors + 1 arbitrary custom color slot with a native glass HSV color palette (2D saturation/brightness square, hue slider, hex preview, and recent shades), 4 widths, and smooth O(1) GPU ink rendering driven by live hardware `ABS_PRESSURE`.
  - **Highlighter**: translucent wide marker without self-darkening overlaps.
  - **Dual-Mode Eraser**: **Pixel eraser** and **Whole-stroke eraser** with 3 sizes, live ring cursor, and automatic stylus rubber / side double-tap switching (`BTN_TOOL_RUBBER`).
  - **Clear Screen with Undo Toast**: prominent **Clear / 清屏** button in the main toolbar, eraser sub-bar, and collapsed pill, with a temporary **Cleared · Undo** toast to prevent accidental loss.
  - **Palm Rejection (Stylus-Only Mode)**: ignores finger/palm input on the canvas while keeping toolbar buttons finger-tappable.
  - **Clean Screenshot**: hides the floating toolbar and border briefly, triggers Denial's native screenshot, then restores the toolbar.
  - **Draggable & Collapsible Glass Toolbar**: uses Denial's native `ShellBackdropBlur`, theme accents, and corner radii; supports Chinese and English automatically.
  - **Native Settings Page**: **Settings → Plugins → Screen Annotate** (gesture toggle, sensitivity preset, pressure toggle, default palm rejection, stylus eraser switch, keep-on-exit).

### In-Overlay Keyboard Shortcuts / 批注模式键盘快捷键

| Key | Action |
| --- | --- |
| `Esc` | Close annotation / 退出批注 |
| `Ctrl+Z` | Undo / 撤销 |
| `Ctrl+Shift+Z` / `Ctrl+Y` | Redo / 重做 |
| `P` / `H` / `E` | Pen / Highlighter / Eraser（画笔 / 荧光笔 / 橡皮） |
| `1`–`8` | Select color swatch 1–8 / 快速切换 8 种预设颜色 |
| `9` | Select custom color & toggle palette / 切换任意自定义颜色并打开调色盘 |
| `C` / `Delete` / `Backspace` | Clear screen / 一键清屏 |

---

## Installation / 安装方式

Prerequisites:
- Denial with `denial-plugin-manager` enabled (on NixOS: `programs.denial.plugins.enable = true;`).
- For the stylus-only corner gesture and hardware pressure, your user should have read access to `/dev/input/event*` (membership in the `input` group). Without it, all other triggers (Quick Settings tile, Dashboard card, Shortcuts) and drawing tools still work normally.

### Via Denial Settings GUI / 通过图形界面安装

1. Open **Settings → Plugins → Add plugin**.
2. Paste `https://github.com/dezige131/denial-annotate.git` and click **Find plugins**.
3. Add **Screen Annotate** and click **Apply**.

### Via CLI / 通过命令行安装

```bash
denial-plugins add https://github.com/dezige131/denial-annotate.git
denial-plugins apply
```

Update to the latest commit:

```bash
denial-plugins apply --update
```

Uninstall:

```bash
denial-plugins remove denial_annotate
denial-plugins apply
```

---

## Development / 开发与测试

Point the local package at your prepared Denial plugin build kit (`denial-plugins prepare`) via an ignored `pubspec_overrides.yaml`:

```yaml
dependency_overrides:
  denial_sdk:
    path: /PATH/TO/DENIAL_PLUGIN_RUNTIME/packages/denial_sdk
  denial_flutter_sdk:
    path: /PATH/TO/DENIAL_PLUGIN_RUNTIME/packages/denial_flutter_sdk
```

Then run:

```bash
"$DENIAL_PLUGIN_FLUTTER" pub get
"$DENIAL_PLUGIN_DART" analyze lib test
"$DENIAL_PLUGIN_DART" --packages=.dart_tool/package_config.json test/corner_gesture_test.dart
"$DENIAL_PLUGIN_DART" --packages=.dart_tool/package_config.json test/annotation_model_test.dart
```

## License

MIT License — see [LICENSE](LICENSE).
