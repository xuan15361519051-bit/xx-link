import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/desktop/pages/remote_page.dart'
    as desktop_remote_page;
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/mobile/pages/remote_page.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

class _MouseBinding extends Fake implements RustdeskImpl {
  final List<Map<String, dynamic>> mouseEvents = [];
  final List<Map<String, dynamic>> pointerEvents = [];
  final List<String> keyEvents = [];
  String viewStyle = kRemoteViewStyleAdaptive;
  String scrollStyle = kRemoteScrollStyleAuto;
  Future<void> Function()? onSendMouseHook;

  @override
  Future<void> sessionSendMouse(
      {required UuidValue sessionId, required String msg, dynamic hint}) async {
    mouseEvents.add(jsonDecode(msg) as Map<String, dynamic>);
    if (onSendMouseHook != null) {
      await onSendMouseHook!();
    }
  }

  @override
  Future<void> sessionSendPointer(
      {required UuidValue sessionId, required String msg, dynamic hint}) async {
    pointerEvents.add(jsonDecode(msg) as Map<String, dynamic>);
  }

  @override
  Future<String?> sessionGetViewStyle(
          {required UuidValue sessionId, dynamic hint}) async =>
      viewStyle;

  @override
  Future<void> sessionSetViewStyle(
      {required UuidValue sessionId,
      required String value,
      dynamic hint}) async {
    viewStyle = value;
  }

  @override
  Future<String?> sessionGetScrollStyle(
          {required UuidValue sessionId, dynamic hint}) async =>
      scrollStyle;

  @override
  Future<int?> sessionGetEdgeScrollEdgeThickness(
          {required UuidValue sessionId, dynamic hint}) async =>
      100;

  @override
  Future<void> sessionSetSize(
      {required UuidValue sessionId,
      required int display,
      required int width,
      required int height,
      dynamic hint}) async {}

  @override
  Future<String?> sessionGetFlutterOption(
          {required UuidValue sessionId,
          required String k,
          dynamic hint}) async =>
      null;

  @override
  Future<void> sessionSetFlutterOption(
      {required UuidValue sessionId,
      required String k,
      required String v,
      dynamic hint}) async {}

  @override
  Future<bool?> sessionGetToggleOption(
          {required UuidValue sessionId,
          required String arg,
          dynamic hint}) async =>
      false;

  @override
  String mainGetInputSource({dynamic hint}) => 'Input source 2';

  @override
  Future<void> sessionHandleFlutterKeyEvent({
    required UuidValue sessionId,
    required String character,
    required int usbHid,
    required int lockModes,
    required bool downOrUp,
    dynamic hint,
  }) async {
    keyEvents.add('hid:$usbHid:${downOrUp ? "down" : "up"}');
  }

  @override
  Future<void> sessionInputKey({
    required UuidValue sessionId,
    required String name,
    required bool down,
    required bool press,
    required bool alt,
    required bool ctrl,
    required bool shift,
    required bool command,
    dynamic hint,
  }) async {
    keyEvents.add('key:$name:${down ? "down" : "up"}');
  }
}

class _TestImageModel extends ImageModel {
  ui.Image? _overrideImage;

  _TestImageModel(super.parent);

  void setImageForTest(ui.Image? image) {
    _overrideImage = image;
    notifyListeners();
  }

  @override
  ui.Image? get image => _overrideImage;
}

class _TestFFI extends Fake implements FFI {
  @override
  final UuidValue sessionId = const Uuid().v4obj();

  @override
  final String id = 'peer-motion-test';

  @override
  bool closed = false;

  @override
  ConnType get connType => ConnType.defaultConn;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final CanvasModel canvasModel = CanvasModel(WeakReference(this));

  @override
  late final CursorModel cursorModel = CursorModel(WeakReference(this));

  @override
  late final InputModel inputModel = InputModel(WeakReference(this));

  @override
  late final _TestImageModel imageModel = _TestImageModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  void cleanup() {
    closed = true;
    inputModel.disposeMoveCoalescer();
    inputModel.disposeRelativeMouseMode();
    inputModel.disposeSideButtonTracking();
    canvasModel.clear();
    canvasModel.dispose();
    cursorModel.dispose();
    ffiModel.dispose();
  }
}

Future<ui.Image> _makeTestImage(int width, int height) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFF0F172A),
  );
  final picture = recorder.endRecording();
  return picture.toImage(width, height);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TouchpadMoveCoalescer & Scenario A ordering', () {
    testWidgets(
        'micro-benchmark: 240Hz 1s drag coalesces burst, caps in-flight <= 1, and leaves 0 trailing events',
        (tester) async {
      var simulatedNow = DateTime(2026, 12, 7, 12);
      final sent = <Point<int>>[];
      var currentInFlight = 0;
      var maxInFlight = 0;

      final coalescer = TouchpadMoveCoalescer(
        minInterval: const Duration(milliseconds: 8),
        clock: () => simulatedNow,
        dispatchMove: (x, y) {
          currentInFlight++;
          if (currentInFlight > maxInFlight) {
            maxInFlight = currentInFlight;
          }
          sent.add(Point<int>(x, y));
          // Simulate realistic ~12ms FFI/channel round-trip latency under load.
          return Future<void>.delayed(const Duration(milliseconds: 12), () {
            currentInFlight--;
          });
        },
      );

      // V1 baseline: uncoalesced 240Hz 1s drag emits 240 separate FFI mouse sends.
      const totalSamples = 240;
      const v1UncoalescedPackets = totalSamples;
      const step = Duration(microseconds: 4167); // 240Hz

      var accumX = 100.0;
      var accumY = 200.0;
      for (var i = 0; i < totalSamples; i++) {
        accumX += 1.65;
        accumY += 0.85;
        unawaited(coalescer.enqueue(accumX.toInt(), accumY.toInt()));
        simulatedNow = simulatedNow.add(step);
        await tester.pump(step);
      }

      // Let the single pending/in-flight final coordinate drain after finger stop.
      simulatedNow = simulatedNow.add(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      final countAtStop = sent.length;

      // Wait an extended idle window to prove 0 trailing events fire after stop.
      simulatedNow = simulatedNow.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));

      final expectedFinal = Point<int>(accumX.toInt(), accumY.toInt());
      expect(maxInFlight, 1);
      expect(currentInFlight, 0);
      expect(sent.last, expectedFinal);
      expect(sent.length, countAtStop);
      expect(sent.length, lessThan(v1UncoalescedPackets ~/ 2));

      // ignore: avoid_print
      print(
        '[BENCH][TouchpadMoveCoalescer] 240Hz 1s drag: '
        'V1=$v1UncoalescedPackets packets vs '
        'V2=${sent.length} packets '
        '(reduction=${((1 - sent.length / v1UncoalescedPackets) * 100).toStringAsFixed(1)}%, '
        'maxInFlight=$maxInFlight, final=$expectedFinal)',
      );
      coalescer.dispose();
    });

    test(
        'preserves fractional deltas in CursorModel and skips duplicate integer moves',
        () async {
      final binding = _MouseBinding();
      platformFFI.setBindingForTesting(binding);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      final img = await _makeTestImage(2560, 1440);
      addTearDown(img.dispose);
      ffi.imageModel.setImageForTest(img);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.platform = kPeerPlatformWindows;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 2560
        ..height = 1440);
      ffi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(960, 432));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);
      ffi.canvasModel.update(0, 0, 1.0);

      await ffi.cursorModel.move(10.0, 20.0);
      expect(binding.mouseEvents, hasLength(1));
      expect(binding.mouseEvents.single, {'x': '10', 'y': '20'});

      // Sub-pixel deltas accumulate in CursorModel without emitting duplicate (10,20) moves.
      await ffi.cursorModel.updatePan(const Offset(0.4, 0.0), Offset.zero, false);
      await ffi.cursorModel.updatePan(const Offset(0.4, 0.0), Offset.zero, false);
      expect(ffi.cursorModel.x, closeTo(10.8, 1e-6));
      expect(binding.mouseEvents, hasLength(1));

      // Crossing integer boundary (11.2) emits once when flushed/dispatched.
      await ffi.cursorModel.updatePan(const Offset(0.4, 0.0), Offset.zero, false);
      await ffi.inputModel.flushPendingMouseMoves();
      expect(ffi.cursorModel.x, closeTo(11.2, 1e-6));
      expect(binding.mouseEvents, hasLength(2));
      expect(binding.mouseEvents.last, {'x': '11', 'y': '20'});
    });

    test(
        'synchronously flushes pending move before down/up/click/wheel in strict order',
        () async {
      final binding = _MouseBinding();
      platformFFI.setBindingForTesting(binding);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      // Rapid move -> coalesced pending move -> press -> drag -> coalesced move -> release -> move -> wheel.
      await ffi.inputModel.moveMouse(10, 10);
      unawaited(ffi.inputModel.moveMouse(45, 60));
      expect(ffi.inputModel.moveCoalescer.hasPending, isTrue);

      await ffi.inputModel.tapDown(MouseButtons.left);
      expect(ffi.inputModel.moveCoalescer.hasPending, isFalse);

      unawaited(ffi.inputModel.moveMouse(120, 80));
      unawaited(ffi.inputModel.moveMouse(200, 150));
      expect(ffi.inputModel.moveCoalescer.hasPending, isTrue);

      await ffi.inputModel.tapUp(MouseButtons.left);
      expect(ffi.inputModel.moveCoalescer.hasPending, isFalse);

      unawaited(ffi.inputModel.moveMouse(220, 160));
      expect(ffi.inputModel.moveCoalescer.hasPending, isTrue);
      await ffi.inputModel.scroll(-1);

      expect(
        binding.mouseEvents.map((e) {
          if (e.containsKey('type')) {
            return e['type'] == 'wheel'
                ? 'wheel:${e['y']}'
                : '${e['type']}:${e['buttons']}';
          }
          return 'move:${e['x']},${e['y']}';
        }).toList(),
        [
          'move:10,10',
          'move:45,60',
          'down:left',
          'move:200,150',
          'up:left',
          'move:220,160',
          'wheel:-1',
        ],
      );
    });

    test(
        'onPointerSignalImage and handleMouse button events flush pending moves first',
        () async {
      final binding = _MouseBinding();
      platformFFI.setBindingForTesting(binding);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.platform = kPeerPlatformWindows;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 2560
        ..height = 1440);
      ffi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(960, 432));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);

      // Enqueue move(10,10) then coalesced move(80,90) followed immediately by wheel signal.
      await ffi.inputModel.moveMouse(10, 10);
      unawaited(ffi.inputModel.moveMouse(80, 90));
      expect(ffi.inputModel.moveCoalescer.hasPending, isTrue);

      ffi.inputModel.onPointerSignalImage(const PointerScrollEvent(
        position: Offset(100, 100),
        scrollDelta: Offset(0, 120),
      ));
      await pumpEventQueue();
      expect(ffi.inputModel.moveCoalescer.hasPending, isFalse);
      expect(
        binding.mouseEvents.map((e) {
          if (e.containsKey('type')) {
            return e['type'] == 'wheel'
                ? 'wheel:${e['y']}'
                : '${e['type']}:${e['buttons']}';
          }
          return 'move:${e['x']},${e['y']}';
        }).toList(),
        [
          'move:10,10',
          'move:80,90',
          'wheel:-1',
        ],
      );

      // Establish pointer inside visible desktop area, then test move -> handleMouse(mousedown).
      ffi.inputModel.handleMouse(
        {'type': 'mousemove', 'buttons': 0},
        const Offset(300, 200),
      );
      await pumpEventQueue();
      binding.mouseEvents.clear();

      // Enqueue move(110,120) then handleMouse button down -> must flush move(110,120) before down:left.
      unawaited(ffi.inputModel.moveMouse(110, 120));
      expect(ffi.inputModel.moveCoalescer.hasPending, isTrue);
      final downEvt = ffi.inputModel.handleMouse(
        {'type': 'mousedown', 'buttons': kPrimaryMouseButton},
        const Offset(300, 200),
      );
      expect(downEvt, isNotNull);
      await pumpEventQueue();

      expect(
        binding.mouseEvents.map((e) {
          if (e.containsKey('type')) {
            return e['type'] == 'wheel'
                ? 'wheel:${e['y']}'
                : '${e['type']}:${e['buttons']}';
          }
          return 'move:${e['x']},${e['y']}';
        }).toList(),
        [
          'move:110,120',
          'down:left',
        ],
      );
    });

    test('CursorModel._isInCurrentWindow checks height instead of width', () {
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);
      ffi.cursorModel.setWindowRectForTesting(
        const Rect.fromLTWH(0, 0, 400, 800),
      );

      // y=600 exceeds width (400) but is strictly inside height (800).
      expect(ffi.cursorModel.debugIsInCurrentWindow(100, 600), isTrue);
      expect(ffi.cursorModel.debugIsInCurrentWindow(500, 100), isFalse);
      expect(ffi.cursorModel.debugIsInCurrentWindow(100, 850), isFalse);
    });
  });

  group('CanvasModel viewport, IME, and rotation retention', () {
    test(
        'preserves user zoom and viewport-center remote coordinate across IME insets and 960x432 <-> 432x960 rotation',
        () async {
      final binding = _MouseBinding();
      platformFFI.setBindingForTesting(binding);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      final img = await _makeTestImage(2560, 1440);
      addTearDown(img.dispose);
      ffi.imageModel.setImageForTest(img);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 2560
        ..height = 1440);

      final canvas = ffi.canvasModel;
      canvas.debugIsAndroid = true;
      canvas.debugIsMobile = true;
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(960, 432));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);

      // Zoom to 1.5x and pan so remote coordinate (1600, 820) sits at viewport center (480, 216).
      const targetScale = 1.5;
      const targetCenter = Offset(1600, 820);
      canvas.update(
        480 - targetCenter.dx * targetScale,
        216 - targetCenter.dy * targetScale,
        targetScale,
      );
      canvas.isMobileCanvasChanged = false;

      // Simulated soft keyboard insets on Android must NOT shrink canvas or reset offset.
      canvas.saveMobileOffsetBeforeSoftKeyboard();
      canvas.debugMediaQueryData = const MediaQueryData(
        size: Size(960, 432),
        viewInsets: EdgeInsets.only(bottom: 240),
      );
      expect(canvas.getSize(), const Size(960, 432));
      canvas.mobileFocusCanvasCursor();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(canvas.scale, closeTo(targetScale, 1e-6));
      expect(canvas.x, closeTo(480 - targetCenter.dx * targetScale, 1e-6));
      expect(canvas.y, closeTo(216 - targetCenter.dy * targetScale, 1e-6));

      // User pans while keyboard is open -> restoreMobileOffsetAfterSoftKeyboard must honor isMobileCanvasChanged.
      canvas.panX(-60);
      expect(canvas.isMobileCanvasChanged, isTrue);
      final pannedX = canvas.x;
      canvas.restoreMobileOffsetAfterSoftKeyboard();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(canvas.x, closeTo(pannedX, 1e-6));

      // Reset center back to (1600, 820) and test 960x432 -> 432x960 rotation.
      canvas.update(
        480 - targetCenter.dx * targetScale,
        216 - targetCenter.dy * targetScale,
        targetScale,
      );
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(432, 960));
      await canvas.updateViewStyle();

      expect(canvas.scale, closeTo(targetScale, 1e-6));
      final portraitCenterRemoteX = (432 * 0.5 - canvas.x) / canvas.scale;
      final portraitCenterRemoteY = (960 * 0.5 - canvas.y) / canvas.scale;
      expect(portraitCenterRemoteX, closeTo(targetCenter.dx, 1e-4));
      expect(portraitCenterRemoteY, closeTo(targetCenter.dy, 1e-4));

      // Rotate back 432x960 -> 960x432: scale & center coordinate remain intact.
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(960, 432));
      await canvas.updateViewStyle();
      expect(canvas.scale, closeTo(targetScale, 1e-6));
      final landscapeCenterRemoteX = (960 * 0.5 - canvas.x) / canvas.scale;
      final landscapeCenterRemoteY = (432 * 0.5 - canvas.y) / canvas.scale;
      expect(landscapeCenterRemoteX, closeTo(targetCenter.dx, 1e-4));
      expect(landscapeCenterRemoteY, closeTo(targetCenter.dy, 1e-4));

      // Near-edge viewport center clamps cleanly to display bounds without black void.
      canvas.update(0, 0, targetScale); // top-left corner at (0,0), center=(160, 72)
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(432, 960));
      await canvas.updateViewStyle();
      expect(canvas.x, lessThanOrEqualTo(0.0));
      expect(canvas.y, lessThanOrEqualTo(0.0));
      expect(canvas.x, greaterThanOrEqualTo(432 - 2560 * targetScale));
      expect(canvas.y, greaterThanOrEqualTo(960 - 1440 * targetScale));
    });
  });

  group('ImagePaint rebuild isolation under CodingToolbar & IME viewInsets',
      () {
    testWidgets(
        'toggling CodingToolbar and animating IME viewInsets triggers 0 extra ImagePaint rebuilds',
        (tester) async {
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);
      final mods = CodingModifierController();
      addTearDown(mods.dispose);

      var imagePaintBuilds = 0;
      var orientationChanges = 0;
      Orientation? lastOrientation;
      var bottomInset = 0.0;
      late StateSetter outerSetState;

      tester.view.physicalSize = const Size(960, 432);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetViewInsets();
      });

      final cachedVideoLayer = RepaintBoundary(
        key: const ValueKey('desklink-video-peer-motion-test'),
        child: ImagePaint(
          ffiModel: ffi.ffiModel,
          onBuild: () => imagePaintBuilds++,
        ),
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ImageModel>.value(value: ffi.imageModel),
            ChangeNotifierProvider<CanvasModel>.value(value: ffi.canvasModel),
          ],
          child: MaterialApp(
            builder: (context, child) {
              return StatefulBuilder(
                builder: (context, setState) {
                  outerSetState = setState;
                  final base = MediaQuery.of(context);
                  return MediaQuery(
                    data: base.copyWith(
                      viewInsets: EdgeInsets.only(bottom: bottomInset),
                    ),
                    child: child!,
                  );
                },
              );
            },
            home: Scaffold(
              resizeToAvoidBottomInset: false,
              body: OrientationBuilder(
                builder: (context, orientation) {
                  if (lastOrientation != null &&
                      lastOrientation != orientation) {
                    orientationChanges++;
                  }
                  lastOrientation = orientation;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      cachedVideoLayer,
                      Positioned.fill(
                        child: DeskLinkImeInsetPadding(
                          child: CodingToolbar(
                            modifierController: mods,
                            onDispatchKey: ({
                              required String name,
                              required bool down,
                              required bool press,
                              required bool alt,
                              required bool ctrl,
                              required bool shift,
                              required bool command,
                            }) {},
                            onOpenPromptComposer: () {},
                            onPaste: () async {},
                            onInterrupt: () {},
                            onSwitchWindow: () {},
                            onToggleMetrics: () {},
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('desklink-video-peer-motion-test')),
        findsOneWidget,
      );
      expect(imagePaintBuilds, 1);

      // 1. Toggle CodingToolbar collapsed <-> expanded.
      await tester.tap(find.byTooltip('收起快捷栏'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('快捷栏'));
      await tester.pumpAndSettle();
      expect(imagePaintBuilds, 1);

      // 2. Animate IME viewInsets.bottom across multiple frames (even exceeding half height!).
      for (final inset in [80.0, 180.0, 280.0, 140.0, 0.0]) {
        outerSetState(() => bottomInset = inset);
        await tester.pump();
      }
      expect(imagePaintBuilds, 1);
      expect(orientationChanges, 0);

      // 3. Actual canvas pan/zoom update still rebuilds ImagePaint normally.
      ffi.canvasModel.panX(-20);
      await tester.pump();
      expect(imagePaintBuilds, 2);
    });
  });

  group('Desktop two-tier adaptive texture sampling & 8ms wheel/zoom coalescer',
      () {
    test(
        'resolveDesktopRemoteTextureFilterQuality uses none at 1:1, low during motion, and medium/high when static',
        () {
      // Exact 1:1 physical mapping always uses FilterQuality.none.
      expect(
        desktop_remote_page.ImagePaint.resolveDesktopRemoteTextureFilterQuality(
          isViewOriginal: true,
          logicalScale: 1.0,
          devicePixelRatio: 1.0,
          isInMotion: false,
        ),
        FilterQuality.none,
      );
      expect(
        desktop_remote_page.ImagePaint.resolveDesktopRemoteTextureFilterQuality(
          isViewOriginal: false,
          logicalScale: 0.8,
          devicePixelRatio: 1.25,
          isInMotion: true,
        ),
        FilterQuality.none,
      );

      // Dynamic motion period uses FilterQuality.low for both downscale and upscale.
      expect(
        desktop_remote_page.ImagePaint.resolveDesktopRemoteTextureFilterQuality(
          isViewOriginal: false,
          logicalScale: 0.75,
          devicePixelRatio: 1.0,
          isInMotion: true,
        ),
        FilterQuality.low,
      );
      expect(
        desktop_remote_page.ImagePaint.resolveDesktopRemoteTextureFilterQuality(
          isViewOriginal: false,
          logicalScale: 1.0,
          devicePixelRatio: 1.5,
          isInMotion: true,
        ),
        FilterQuality.low,
      );

      // Static (>=180ms idle) switches to FilterQuality.medium (downscale) / FilterQuality.high (upscale).
      expect(
        desktop_remote_page.ImagePaint.resolveDesktopRemoteTextureFilterQuality(
          isViewOriginal: false,
          logicalScale: 0.75,
          devicePixelRatio: 1.0,
          isInMotion: false,
        ),
        FilterQuality.medium,
      );
      expect(
        desktop_remote_page.ImagePaint.resolveDesktopRemoteTextureFilterQuality(
          isViewOriginal: false,
          logicalScale: 0.92,
          devicePixelRatio: 1.0,
          isInMotion: false,
        ),
        FilterQuality.medium,
      );
      expect(
        desktop_remote_page.ImagePaint.resolveDesktopRemoteTextureFilterQuality(
          isViewOriginal: false,
          logicalScale: 1.0,
          devicePixelRatio: 1.25,
          isInMotion: false,
        ),
        FilterQuality.high,
      );
    });

    testWidgets(
        'DesktopRemoteSamplingController ignores isolated cursor blinks and settles once after 180ms idle',
        (tester) async {
      var now = DateTime(2026, 12, 11, 12);
      var transitions = 0;
      final controller = DesktopRemoteSamplingController(
        clock: () => now,
      );
      addTearDown(controller.dispose);
      controller.isInMotionListenable.addListener(() => transitions++);

      // Single frame + 530ms cursor blink gap does NOT enter motion blur.
      controller.onVideoFrameArrived();
      expect(controller.isInMotion, isFalse);
      now = now.add(const Duration(milliseconds: 530));
      await tester.pump(const Duration(milliseconds: 530));
      controller.onVideoFrameArrived();
      expect(controller.isInMotion, isFalse);
      expect(transitions, 0);

      // Continuous frames (e.g. 45ms pulse intervals) enter motion once with zero extra transitions.
      for (var i = 0; i < 6; i++) {
        now = now.add(const Duration(milliseconds: 45));
        await tester.pump(const Duration(milliseconds: 45));
        controller.onVideoFrameArrived();
      }
      expect(controller.isInMotion, isTrue);
      expect(transitions, 1);

      // Still in motion at 179ms after last frame, then settles once at 180ms.
      now = now.add(const Duration(milliseconds: 179));
      await tester.pump(const Duration(milliseconds: 179));
      expect(controller.isInMotion, isTrue);
      expect(transitions, 1);

      now = now.add(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.isInMotion, isFalse);
      expect(transitions, 2);

      // Scroll/zoom interaction enters motion immediately on frame 0 and settles after 180ms.
      controller.onInteractionMotion();
      expect(controller.isInMotion, isTrue);
      expect(transitions, 3);
      now = now.add(const Duration(milliseconds: 180));
      await tester.pump(const Duration(milliseconds: 180));
      expect(controller.isInMotion, isFalse);
      expect(transitions, 4);
    });

    testWidgets(
        'DesktopWheelZoomCoalescer merges 8ms wheel/zoom bursts while keyboard remains zero-buffer pass-through',
        (tester) async {
      var simulatedNow = DateTime(2026, 12, 11, 12);
      final dispatchedWheels = <String>[];
      final dispatchedScales = <int>[];

      final coalescer = DesktopWheelZoomCoalescer(
        clock: () => simulatedNow,
        dispatchWheel: (dx, dy, mods) async {
          final ctrlTag = mods['ctrl'] == 'true' ? ':ctrl' : '';
          dispatchedWheels.add('$dx,$dy$ctrlTag');
        },
        dispatchTrackpad: (dx, dy) async {
          dispatchedWheels.add('tp:$dx,$dy');
        },
        dispatchScale: (scale) async {
          dispatchedScales.add(scale);
        },
      );
      addTearDown(coalescer.dispose);

      // 5 wheel notches within 6ms -> leading notch at 0ms + accumulated 4 notches at 8ms.
      for (var i = 0; i < 5; i++) {
        coalescer.enqueueWheel(dx: 0, dy: -1);
        if (i < 4) {
          simulatedNow = simulatedNow.add(const Duration(milliseconds: 1));
          await tester.pump(const Duration(milliseconds: 1));
        }
      }
      expect(dispatchedWheels, ['0,-1']);

      simulatedNow = simulatedNow.add(const Duration(milliseconds: 4));
      await tester.pump(const Duration(milliseconds: 4));
      expect(dispatchedWheels, ['0,-1', '0,-4']);

      // Modifier change (plain scroll -> Ctrl+wheel zoom) inside 8ms flushes boundary cleanly.
      coalescer.enqueueWheel(dx: 0, dy: -1); // inside 8ms of t=8ms -> pending
      simulatedNow = simulatedNow.add(const Duration(milliseconds: 2));
      await tester.pump(const Duration(milliseconds: 2));
      coalescer.enqueueWheel(
        dx: 0,
        dy: 2,
        modifiers: const {'ctrl': 'true'},
      );
      expect(dispatchedWheels, ['0,-1', '0,-4', '0,-1']);
      simulatedNow = simulatedNow.add(const Duration(milliseconds: 8));
      await tester.pump(const Duration(milliseconds: 8));
      expect(dispatchedWheels, ['0,-1', '0,-4', '0,-1', '0,2:ctrl']);

      // Pinch zoom coalesces 8ms burst and preserves total scale delta.
      simulatedNow = simulatedNow.add(const Duration(milliseconds: 20));
      coalescer.enqueueScale(12);
      simulatedNow = simulatedNow.add(const Duration(milliseconds: 2));
      await tester.pump(const Duration(milliseconds: 2));
      coalescer.enqueueScale(15);
      coalescer.enqueueScale(23);
      expect(dispatchedScales, [12]);
      simulatedNow = simulatedNow.add(const Duration(milliseconds: 8));
      await tester.pump(const Duration(milliseconds: 8));
      expect(dispatchedScales, [12, 38]);

      // Verify InputModel keyboard event is zero-buffer direct pass-through (0ms delay).
      final binding = _MouseBinding();
      platformFFI.setBindingForTesting(binding);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);
      ffi.ffiModel.permissions['keyboard'] = true;
      stateGlobal.getInputSource(force: true);

      var motionPulses = 0;
      ffi.inputModel.desktopViewportMotionPulse
          .addListener(() => motionPulses++);

      ffi.inputModel.handleKeyEvent(const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.pageDown,
        logicalKey: LogicalKeyboardKey.pageDown,
        timeStamp: Duration(milliseconds: 1),
      ));
      // Dispatched synchronously in the same frame without pumping any timer!
      expect(binding.keyEvents, isNotEmpty);
      expect(motionPulses, 1);
    });
  });
}
