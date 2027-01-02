import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'corner_gesture.dart';

/// Message emitted from the background evdev isolate when the stylus performs
/// the fast top-right corner inward swipe.
final class StylusCornerTriggerEvent {
  const StylusCornerTriggerEvent();
}

/// Live stylus telemetry emitted while screen annotation is active.
final class StylusLiveTelemetryEvent {
  const StylusLiveTelemetryEvent({
    required this.pressure,
    required this.isRubber,
    required this.touching,
  });

  final double pressure;
  final bool isRubber;
  final bool touching;
}

/// Shared native int32 slots allowing zero-latency config updates from the UI
/// isolate into the blocking-`poll` evdev worker isolate.
abstract final class _CfgSlot {
  static const int stop = 0;
  static const int gestureEnabled = 1;
  static const int sensitivity = 2; // 0=relaxed, 1=normal, 2=strict
  static const int transform = 3; // StylusScreenTransform.index
  static const int widthLp = 4; // logical width * 100
  static const int heightLp = 5; // logical height * 100
  static const int annotationActive = 6;
  static const int locked = 7;
  // Worker -> UI zero-allocation shared telemetry slots (avoiding 240 Hz
  // SendPort message churn for continuous stylus pressure changes).
  static const int livePressureScaled = 8; // [0..10000]
  static const int liveHasPressure = 9; // 0/1
  static const int liveIsRubber = 10; // 0/1
  static const int liveTouching = 11; // 0/1
  static const int count = 12;
}

/// Manages a lightweight background isolate that passively observes Linux
/// `/dev/input/event*` hardware stylus devices (`BTN_TOOL_PEN` + `ABS_X/Y`)
/// without grabbing them or blocking normal touch/mouse/app input.
final class EvdevStylusWatcher {
  EvdevStylusWatcher({
    required this.onCornerSwipeTriggered,
    required this.onLiveTelemetry,
  });

  final void Function() onCornerSwipeTriggered;
  final void Function(StylusLiveTelemetryEvent event) onLiveTelemetry;

  Pointer<Int32>? _config;
  ReceivePort? _receivePort;
  StreamSubscription<dynamic>? _subscription;
  Isolate? _isolate;
  bool _started = false;
  bool _disposed = false;

  /// Latest normalized stylus pressure `[0.0, 1.0]` read synchronously from
  /// shared memory with zero isolate messaging overhead.
  double get livePressure {
    final config = _config;
    if (config == null || _disposed) return 0.5;
    return (config[_CfgSlot.livePressureScaled] / 10000.0).clamp(0.0, 1.0);
  }

  bool get hasLivePressure {
    final config = _config;
    if (config == null || _disposed) return false;
    return config[_CfgSlot.liveHasPressure] != 0;
  }

  bool get liveTouching {
    final config = _config;
    if (config == null || _disposed) return false;
    return config[_CfgSlot.liveTouching] != 0;
  }

  bool get liveIsRubber {
    final config = _config;
    if (config == null || _disposed) return false;
    return config[_CfgSlot.liveIsRubber] != 0;
  }

  Future<void> start({
    required bool gestureEnabled,
    required CornerGestureSensitivity sensitivity,
    required StylusScreenTransform transform,
    required double widthLp,
    required double heightLp,
    required bool annotationActive,
    required bool locked,
  }) async {
    if (_started || _disposed || !Platform.isLinux) return;
    _started = true;

    final config = calloc<Int32>(_CfgSlot.count);
    _config = config;
    updateConfig(
      gestureEnabled: gestureEnabled,
      sensitivity: sensitivity,
      transform: transform,
      widthLp: widthLp,
      heightLp: heightLp,
      annotationActive: annotationActive,
      locked: locked,
    );

    final port = ReceivePort();
    _receivePort = port;
    _subscription = port.listen((message) {
      if (_disposed) return;
      if (message == 'trigger') {
        onCornerSwipeTriggered();
      } else if (message is List && message.length == 4 && message[0] == 'live') {
        onLiveTelemetry(
          StylusLiveTelemetryEvent(
            pressure: (message[1] as num).toDouble(),
            isRubber: message[2] as bool,
            touching: message[3] as bool,
          ),
        );
      } else if (message == 'stopped') {
        _cleanupNativeMemory();
      }
    });

    try {
      _isolate = await Isolate.spawn<List<Object>>(
        _evdevWorkerMain,
        <Object>[port.sendPort, config.address],
        debugName: 'denial_annotate_evdev',
        errorsAreFatal: false,
      );
    } on Object {
      _cleanupNativeMemory();
      port.close();
      _receivePort = null;
      _started = false;
    }
  }

  void updateConfig({
    bool? gestureEnabled,
    CornerGestureSensitivity? sensitivity,
    StylusScreenTransform? transform,
    double? widthLp,
    double? heightLp,
    bool? annotationActive,
    bool? locked,
  }) {
    final config = _config;
    if (config == null || _disposed) return;
    if (gestureEnabled != null) {
      config[_CfgSlot.gestureEnabled] = gestureEnabled ? 1 : 0;
    }
    if (sensitivity != null) {
      config[_CfgSlot.sensitivity] = sensitivity.index;
    }
    if (transform != null) {
      config[_CfgSlot.transform] = transform.index;
    }
    if (widthLp != null && widthLp.isFinite && widthLp > 0) {
      config[_CfgSlot.widthLp] = (widthLp * 100).round();
    }
    if (heightLp != null && heightLp.isFinite && heightLp > 0) {
      config[_CfgSlot.heightLp] = (heightLp * 100).round();
    }
    if (annotationActive != null) {
      config[_CfgSlot.annotationActive] = annotationActive ? 1 : 0;
    }
    if (locked != null) {
      config[_CfgSlot.locked] = locked ? 1 : 0;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final config = _config;
    if (config != null) {
      config[_CfgSlot.stop] = 1;
    }
    unawaited(_subscription?.cancel());
    _subscription = null;
    // Allow the worker up to 400ms to finish its current poll slice and free
    // its own descriptors cleanly; fallback free avoids leaking the config buf.
    Timer(const Duration(milliseconds: 450), () {
      _isolate?.kill(priority: Isolate.immediate);
      _isolate = null;
      _receivePort?.close();
      _receivePort = null;
      _cleanupNativeMemory();
    });
  }

  void _cleanupNativeMemory() {
    final config = _config;
    if (config != null) {
      _config = null;
      calloc.free(config);
    }
  }
}

// ---- Linux libc FFI bindings (aarch64 & x86_64) ----------------------------

typedef _OpenNative = Int32 Function(Pointer<Utf8>, Int32);
typedef _OpenDart = int Function(Pointer<Utf8>, int);

typedef _CloseNative = Int32 Function(Int32);
typedef _CloseDart = int Function(int);

typedef _ReadNative = IntPtr Function(Int32, Pointer<Uint8>, Size);
typedef _ReadDart = int Function(int, Pointer<Uint8>, int);

typedef _PollNative = Int32 Function(Pointer<Uint8>, UnsignedLong, Int32);
typedef _PollDart = int Function(Pointer<Uint8>, int, int);

typedef _IoctlPtrNative =
    Int32 Function(Int32, UnsignedLong, VarArgs<(Pointer<Void>,)>);
typedef _IoctlPtrDart = int Function(int, int, Pointer<Void>);

// Linux asm-generic constants (identical on x86_64 and aarch64).
const int _oRdonly = 0;
const int _oNonblock = 0x800;
const int _oCloexec = 0x80000;
const int _pollIn = 0x0001;
const int _pollErr = 0x0008;
const int _pollHup = 0x0010;
const int _pollNval = 0x0020;

const int _evSyn = 0;
const int _evKey = 1;
const int _evAbs = 3;

const int _synReport = 0;
const int _btnToolPen = 320;
const int _btnToolRubber = 321;
const int _btnToolFinger = 325;
const int _btnTouch = 330;

const int _absX = 0;
const int _absY = 1;
const int _absPressure = 24;

// EVIOCGABS(code) = _IOR('E', 0x40 + code, struct input_absinfo[24])
int _eviocgabs(int absCode) =>
    (2 << 30) | (24 << 16) | (0x45 << 8) | (0x40 + absCode);

final class _StylusDevice {
  _StylusDevice({
    required this.path,
    required this.fd,
    required this.hasFingerCapability,
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
    required this.minPressure,
    required this.maxPressure,
  });

  final String path;
  final int fd;

  /// True for hybrid touch+stylus evdev nodes where we must require an active
  /// `BTN_TOOL_PEN` or `BTN_TOOL_RUBBER` bit to exclude finger touches.
  final bool hasFingerCapability;
  final int minX;
  final int maxX;
  final int minY;
  final int maxY;
  final int minPressure;
  final int maxPressure;

  int rawX = 0;
  int rawY = 0;
  int rawPressure = 0;
  bool touching = false;
  bool isPen = false;
  bool isRubber = false;
  double lastSentPressure = -1.0;
  bool lastSentRubber = false;
  bool lastSentTouching = false;

  final StylusCornerSwipeDetector detector = StylusCornerSwipeDetector();

  double get xNorm {
    final span = maxX - minX;
    if (span <= 0) return 0.0;
    return ((rawX - minX) / span).clamp(0.0, 1.0);
  }

  double get yNorm {
    final span = maxY - minY;
    if (span <= 0) return 0.0;
    return ((rawY - minY) / span).clamp(0.0, 1.0);
  }

  double get pressureNorm {
    final span = maxPressure - minPressure;
    if (span <= 0) return 0.5;
    return ((rawPressure - minPressure) / span).clamp(0.0, 1.0);
  }
}

/// Checks whether a sysfs space-separated hex capability mask contains [bit].
bool _sysfsMaskHasBit(String raw, int bit) {
  final words = raw
      .trim()
      .split(RegExp(r'\s+'))
      .where((part) => part.isNotEmpty)
      .toList(growable: false);
  if (words.isEmpty) return false;
  final wordBits = sizeOf<UnsignedLong>() * 8;
  final wordIndexFromLsb = bit ~/ wordBits;
  if (wordIndexFromLsb >= words.length) return false;
  final bitOffset = bit % wordBits;
  final wordStr = words[words.length - 1 - wordIndexFromLsb];
  final value = BigInt.tryParse(wordStr, radix: 16);
  if (value == null) return false;
  return ((value >> bitOffset) & BigInt.one) == BigInt.one;
}

List<({String path, bool hasFinger})> _discoverStylusDevices() {
  final inputDir = Directory('/sys/class/input');
  if (!inputDir.existsSync()) return const <({String path, bool hasFinger})>[];
  final result = <({String path, bool hasFinger})>[];
  final eventPattern = RegExp(r'^event\d+$');
  try {
    for (final entity in inputDir.listSync(followLinks: false)) {
      final name = entity.uri.pathSegments
          .where((segment) => segment.isNotEmpty)
          .lastOrNull;
      if (name == null || !eventPattern.hasMatch(name)) continue;
      final keyFile = File('/sys/class/input/$name/device/capabilities/key');
      final absFile = File('/sys/class/input/$name/device/capabilities/abs');
      if (!keyFile.existsSync() || !absFile.existsSync()) continue;
      final keyMask = keyFile.readAsStringSync();
      if (!_sysfsMaskHasBit(keyMask, _btnToolPen)) continue;
      final absMask = absFile.readAsStringSync();
      if (!_sysfsMaskHasBit(absMask, _absX) ||
          !_sysfsMaskHasBit(absMask, _absY)) {
        continue;
      }
      result.add((
        path: '/dev/input/$name',
        hasFinger: _sysfsMaskHasBit(keyMask, _btnToolFinger),
      ));
    }
  } on FileSystemException {
    // Ignore transient sysfs hotplug races.
  }
  result.sort((a, b) => a.path.compareTo(b.path));
  return result;
}

void _evdevWorkerMain(List<Object> args) {
  final sendPort = args[0] as SendPort;
  final config = Pointer<Int32>.fromAddress(args[1] as int);

  final libc = DynamicLibrary.process();
  final openFn = libc.lookupFunction<_OpenNative, _OpenDart>('open');
  final closeFn = libc.lookupFunction<_CloseNative, _CloseDart>('close');
  final readFn = libc.lookupFunction<_ReadNative, _ReadDart>('read');
  final pollFn = libc.lookupFunction<_PollNative, _PollDart>('poll');
  final ioctlPtr = libc.lookupFunction<_IoctlPtrNative, _IoctlPtrDart>('ioctl');

  const int eventSize = 24; // 64-bit Linux struct input_event
  const int batchEvents = 64;
  final readBuf = calloc<Uint8>(eventSize * batchEvents);
  final absInfoBuf = calloc<Int32>(6);
  const int maxPollFds = 16;
  final pollFds = calloc<Uint8>(maxPollFds * 8);

  final devices = <_StylusDevice>[];
  var lastScanMs = 0;

  (int min, int max, int value)? queryAbs(int fd, int code) {
    for (var i = 0; i < 6; i++) {
      absInfoBuf[i] = 0;
    }
    if (ioctlPtr(fd, _eviocgabs(code), absInfoBuf.cast<Void>()) != 0) {
      return null;
    }
    return (absInfoBuf[1], absInfoBuf[2], absInfoBuf[0]);
  }

  void scanAndOpenDevices(int nowMs) {
    lastScanMs = nowMs;
    final openPaths = {for (final d in devices) d.path};
    final foundDevices = _discoverStylusDevices();
    for (final entry in foundDevices) {
      if (openPaths.contains(entry.path) || devices.length >= maxPollFds) {
        continue;
      }
      final pathPtr = entry.path.toNativeUtf8();
      final fd = openFn(pathPtr, _oRdonly | _oNonblock | _oCloexec);
      calloc.free(pathPtr);
      if (fd < 0) continue;

      final absX = queryAbs(fd, _absX);
      final absY = queryAbs(fd, _absY);
      if (absX == null ||
          absY == null ||
          absX.$2 <= absX.$1 ||
          absY.$2 <= absY.$1) {
        closeFn(fd);
        continue;
      }
      final absP = queryAbs(fd, _absPressure);
      final dev = _StylusDevice(
        path: entry.path,
        fd: fd,
        hasFingerCapability: entry.hasFinger,
        minX: absX.$1,
        maxX: absX.$2,
        minY: absY.$1,
        maxY: absY.$2,
        minPressure: absP?.$1 ?? 0,
        maxPressure: absP?.$2 ?? 0,
      )
        ..rawX = absX.$3
        ..rawY = absY.$3
        ..rawPressure = absP?.$3 ?? 0;
      devices.add(dev);
    }
  }

  void closeAllDevices() {
    for (final d in devices) {
      closeFn(d.fd);
    }
    devices.clear();
  }

  try {
    while (config[_CfgSlot.stop] == 0) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (devices.isEmpty && nowMs - lastScanMs >= 2000) {
        scanAndOpenDevices(nowMs);
      } else if (nowMs - lastScanMs >= 6000) {
        // Periodic lightweight re-scan in case a second stylus is paired.
        scanAndOpenDevices(nowMs);
      }

      if (devices.isEmpty) {
        sleep(const Duration(milliseconds: 150));
        continue;
      }

      final pollView = ByteData.sublistView(
        pollFds.asTypedList(devices.length * 8),
      );
      for (var i = 0; i < devices.length; i++) {
        final base = i * 8;
        pollView.setInt32(base, devices[i].fd, Endian.little);
        pollView.setInt16(base + 4, _pollIn, Endian.little);
        pollView.setInt16(base + 6, 0, Endian.little);
      }

      final ready = pollFn(pollFds, devices.length, 120);
      if (config[_CfgSlot.stop] != 0) break;
      if (ready <= 0) continue;

      final gestureEnabled = config[_CfgSlot.gestureEnabled] != 0;
      final locked = config[_CfgSlot.locked] != 0;
      final active = config[_CfgSlot.annotationActive] != 0;
      final sensitivityIndex = config[_CfgSlot.sensitivity].clamp(
        0,
        CornerGestureSensitivity.values.length - 1,
      );
      final sensitivity = CornerGestureSensitivity.values[sensitivityIndex];
      final transformIndex = config[_CfgSlot.transform].clamp(
        0,
        StylusScreenTransform.values.length - 1,
      );
      final transform = StylusScreenTransform.values[transformIndex];
      final widthLp = config[_CfgSlot.widthLp] / 100.0;
      final heightLp = config[_CfgSlot.heightLp] / 100.0;

      final deadIndices = <int>[];
      for (var i = 0; i < devices.length; i++) {
        final revents = pollView.getInt16(i * 8 + 6, Endian.little);
        if ((revents & (_pollErr | _pollHup | _pollNval)) != 0) {
          deadIndices.add(i);
          continue;
        }
        if ((revents & _pollIn) == 0) continue;

        final dev = devices[i];
        dev.detector
          ..config = CornerGestureConfig.forSensitivity(sensitivity)
          ..transform = transform
          ..screenWidthLp = widthLp
          ..screenHeightLp = heightLp;

        while (true) {
          final bytes = readFn(dev.fd, readBuf, eventSize * batchEvents);
          if (bytes <= 0) break;
          final count = bytes ~/ eventSize;
          final view = ByteData.sublistView(readBuf.asTypedList(bytes));
          for (var e = 0; e < count; e++) {
            final off = e * eventSize;
            final type = view.getUint16(off + 16, Endian.little);
            final code = view.getUint16(off + 18, Endian.little);
            final value = view.getInt32(off + 20, Endian.little);

            if (type == _evAbs) {
              if (code == _absX) {
                dev.rawX = value;
              } else if (code == _absY) {
                dev.rawY = value;
              } else if (code == _absPressure) {
                dev.rawPressure = value;
              }
            } else if (type == _evKey) {
              if (code == _btnTouch) {
                dev.touching = value != 0;
              } else if (code == _btnToolPen) {
                dev.isPen = value != 0;
                if (dev.isPen) dev.isRubber = false;
              } else if (code == _btnToolRubber) {
                dev.isRubber = value != 0;
                if (dev.isRubber) dev.isPen = false;
              }
            } else if (type == _evSyn && code == _synReport) {
              final sec = view.getInt64(off, Endian.little);
              final usec = view.getInt64(off + 8, Endian.little);
              final timestampUs = sec * 1000000 + usec;

              final isStylusContact =
                  dev.touching &&
                  (!dev.hasFingerCapability || dev.isPen || dev.isRubber);
              if (active) {
                dev.detector.reset();
                final pressure = dev.pressureNorm;
                config[_CfgSlot.livePressureScaled] =
                    (pressure * 10000.0).round().clamp(0, 10000);
                config[_CfgSlot.liveHasPressure] = 1;
                config[_CfgSlot.liveIsRubber] = dev.isRubber ? 1 : 0;
                config[_CfgSlot.liveTouching] = isStylusContact ? 1 : 0;
                // Only wake the UI isolate via SendPort on discrete contact or
                // pen <-> rubber transitions; pressure is read directly from
                // shared memory on every Flutter pointer sample.
                final discreteChanged =
                    isStylusContact != dev.lastSentTouching ||
                    dev.isRubber != dev.lastSentRubber;
                if (discreteChanged) {
                  dev.lastSentPressure = pressure;
                  dev.lastSentRubber = dev.isRubber;
                  dev.lastSentTouching = isStylusContact;
                  sendPort.send(<Object>[
                    'live',
                    pressure,
                    dev.isRubber,
                    isStylusContact,
                  ]);
                }
              } else {
                final triggered = dev.detector.processSample(
                  nativeXNorm: dev.xNorm,
                  nativeYNorm: dev.yNorm,
                  touching: isStylusContact,
                  timestampUs: timestampUs,
                  enabled: gestureEnabled && !locked,
                );
                if (triggered) {
                  sendPort.send('trigger');
                }
              }
            }
          }
        }
      }

      if (deadIndices.isNotEmpty) {
        for (final idx in deadIndices.reversed) {
          closeFn(devices[idx].fd);
          devices.removeAt(idx);
        }
        lastScanMs = 0; // Trigger quick rescan on next cycle.
      }
    }
  } finally {
    closeAllDevices();
    calloc.free(readBuf);
    calloc.free(absInfoBuf);
    calloc.free(pollFds);
    sendPort.send('stopped');
  }
}
