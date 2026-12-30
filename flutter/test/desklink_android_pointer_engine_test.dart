import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/remote_input.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/android_pointer_engine.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _EngineBinding extends Fake implements RustdeskImpl {
  final List<Map<String, dynamic>> mouseEvents = <Map<String, dynamic>>[];
  String viewStyle = kRemoteViewStyleAdaptive;
  String scrollStyle = kRemoteScrollStyleAuto;

  @override
  Future<void> sessionSendMouse({
    required UuidValue sessionId,
    required String msg,
    dynamic hint,
  }) async {
    mouseEvents.add(jsonDecode(msg) as Map<String, dynamic>);
  }

  @override
  Future<String?> sessionGetViewStyle({
    required UuidValue sessionId,
    dynamic hint,
  }) async =>
      viewStyle;

  @override
  Future<void> sessionSetViewStyle({
    required UuidValue sessionId,
    required String value,
    dynamic hint,
  }) async {
    viewStyle = value;
  }

  @override
  Future<String?> sessionGetScrollStyle({
    required UuidValue sessionId,
    dynamic hint,
  }) async =>
      scrollStyle;

  @override
  Future<int?> sessionGetEdgeScrollEdgeThickness({
    required UuidValue sessionId,
    dynamic hint,
  }) async =>
      100;

  @override
  Future<void> sessionSetSize({
    required UuidValue sessionId,
    required int display,
    required int width,
    required int height,
    dynamic hint,
  }) async {}

  @override
  Future<String?> sessionGetFlutterOption({
    required UuidValue sessionId,
    required String k,
    dynamic hint,
  }) async =>
      null;

  @override
  Future<void> sessionSetFlutterOption({
    required UuidValue sessionId,
    required String k,
    required String v,
    dynamic hint,
  }) async {}

  @override
  Future<bool?> sessionGetToggleOption({
    required UuidValue sessionId,
    required String arg,
    dynamic hint,
  }) async =>
      false;
}

class _TestImageModel extends ImageModel {
  ui.Image? _overrideImage;

  _TestImageModel(super.parent);

  void setImageForTest(ui.Image? image) {
    _overrideImage = image;
    notifyListeners();
  }

  @override
  ui.Image? get image => _overrideImage ?? super.image;
}

class _TestFFI extends Fake implements FFI {
  @override
  final UuidValue sessionId = const Uuid().v4obj();

  @override
  final String id = 'peer-android-pointer-engine-test';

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

Future<_TestFFI> _createConfiguredFfi(_EngineBinding binding,
    {Size viewport = const Size(960, 480),
    Size remote = const Size(1920, 960)}) async {
  platformFFI.setBindingForTesting(binding);
  final ffi = _TestFFI();
  final img = await _makeTestImage(remote.width.toInt(), remote.height.toInt());
  ffi.imageModel.setImageForTest(img);
  ffi.ffiModel.pi.isSet.value = true;
  ffi.ffiModel.pi.platform = kPeerPlatformWindows;
  ffi.ffiModel.pi.displays.add(Display()
    ..width = remote.width.toInt()
    ..height = remote.height.toInt());
  ffi.canvasModel.debugIsAndroid = true;
  ffi.canvasModel.debugIsMobile = true;
  ffi.canvasModel.debugMediaQueryData = MediaQueryData(size: viewport);
  await ffi.ffiModel.updateCurDisplay(ffi.sessionId);
  return ffi;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AndroidPointerEngine Mouse Pointer mode', () {
    testWidgets(
        '0ms single tap and fast double-tap emit immediate left clicks with ripple (no 300ms delay or double-tap-drag)',
        (tester) async {
      final binding = _EngineBinding();
      final ffi = (await tester.runAsync(() => _createConfiguredFfi(binding)))!;
      addTearDown(() async {
        ffi.imageModel.image?.dispose();
        ffi.cleanup();
      });

      final ripples = <Offset>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidPointerEngine(
              ffi: ffi,
              config: const AndroidPointerEngineConfig(touchMode: false),
              onTapRipple: ripples.add,
              child: const SizedBox(width: 960, height: 480),
            ),
          ),
        ),
      );

      // Single tap resolves in 0ms.
      final g1 = await tester.startGesture(const Offset(200, 200), pointer: 1);
      await g1.up();
      await tester.pump();
      await ffi.inputModel.flushPendingMouseMoves();
      await tester.pump();

      expect(
        binding.mouseEvents
            .map((e) => '${e['type']}:${e['buttons']}')
            .toList(),
        ['down:left', 'up:left'],
      );
      expect(ripples, [const Offset(200, 200)]);

      // Fast second tap + drag does NOT hijack into double-tap-drag; rapid second tap = native double click.
      binding.mouseEvents.clear();
      final g2 = await tester.startGesture(const Offset(202, 202), pointer: 2);
      await tester.pump(const Duration(milliseconds: 40));
      await g2.up();
      await tester.pump();
      expect(
        binding.mouseEvents
            .map((e) => '${e['type']}:${e['buttons']}')
            .toList(),
        ['down:left', 'up:left'],
      );
    });

    testWidgets(
        'long-press 250ms activates blue drag halo, sends down:left, drags with edge follow, and releases up:left',
        (tester) async {
      final binding = _EngineBinding();
      final ffi = (await tester.runAsync(() => _createConfiguredFfi(binding)))!;
      addTearDown(() async {
        ffi.imageModel.image?.dispose();
        ffi.cleanup();
      });

      final haloEvents = <(Offset, bool)>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidPointerEngine(
              ffi: ffi,
              config: const AndroidPointerEngineConfig(touchMode: false),
              onLongPressHalo: (pos, active) => haloEvents.add((pos, active)),
              child: const SizedBox(width: 960, height: 480),
            ),
          ),
        ),
      );

      final g = await tester.startGesture(const Offset(300, 240), pointer: 3);
      await tester.pump(const Duration(milliseconds: 260));

      expect(haloEvents, [(const Offset(300, 240), true)]);
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'down' && e['buttons'] == 'left'),
        hasLength(1),
      );

      await g.moveBy(const Offset(40, 20));
      await tester.pump(const Duration(milliseconds: 20));
      await g.up();
      await tester.pump();

      expect(haloEvents.last.$2, isFalse);
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'up' && e['buttons'] == 'left'),
        hasLength(1),
      );
    });

    testWidgets(
        '2-finger tap fires right click + ripple and enters strict drained lock until all pointers lift',
        (tester) async {
      final binding = _EngineBinding();
      final ffi = (await tester.runAsync(() => _createConfiguredFfi(binding)))!;
      addTearDown(() async {
        ffi.imageModel.image?.dispose();
        ffi.cleanup();
      });

      final ripples = <Offset>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidPointerEngine(
              ffi: ffi,
              config: const AndroidPointerEngineConfig(touchMode: false),
              onTapRipple: ripples.add,
              child: const SizedBox(width: 960, height: 480),
            ),
          ),
        ),
      );

      final f1 = await tester.startGesture(const Offset(300, 200), pointer: 10);
      final f2 = await tester.startGesture(const Offset(360, 220), pointer: 11);
      await tester.pump(const Duration(milliseconds: 40));

      // Lift first finger -> fires right click at midpoint and locks remaining finger in drained.
      await f1.up();
      await tester.pump();
      expect(
        binding.mouseEvents
            .map((e) => '${e['type']}:${e['buttons']}')
            .toList(),
        ['down:right', 'up:right'],
      );
      expect(ripples, [const Offset(330, 210)]);

      // Moving the remaining finger while drained must emit ZERO mouse events.
      binding.mouseEvents.clear();
      await f2.moveBy(const Offset(50, 0));
      await tester.pump(const Duration(milliseconds: 20));
      await f2.up();
      await tester.pump();
      expect(binding.mouseEvents, isEmpty);
    });

    testWidgets(
        '2-finger parallel move sends dual-axis wheel scrollXY while 2-finger pinch zooms and snaps preserving occlusion',
        (tester) async {
      final binding = _EngineBinding();
      final ffi = (await tester.runAsync(() => _createConfiguredFfi(binding)))!;
      addTearDown(() async {
        ffi.imageModel.image?.dispose();
        ffi.cleanup();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidPointerEngine(
              ffi: ffi,
              config: const AndroidPointerEngineConfig(touchMode: false),
              child: const SizedBox(width: 960, height: 480),
            ),
          ),
        ),
      );

      // 1) Parallel move -> twoFingerScroll -> scrollXY.
      final s1 = await tester.startGesture(const Offset(300, 200), pointer: 20);
      final s2 = await tester.startGesture(const Offset(380, 200), pointer: 21);
      await s1.moveBy(const Offset(0, 24));
      await s2.moveBy(const Offset(0, 24));
      await tester.pump(const Duration(milliseconds: 16));
      await s1.moveBy(const Offset(0, 24));
      await s2.moveBy(const Offset(0, 24));
      await tester.pump(const Duration(milliseconds: 16));
      await s1.up();
      await s2.up();
      await tester.pump();

      final wheels = binding.mouseEvents
          .where((e) => e['type'] == 'wheel')
          .toList(growable: false);
      expect(wheels, isNotEmpty);
      expect(wheels.first['x'], '0');
      expect(int.parse('${wheels.first['y']}'), greaterThan(0));

      // 2) Pinch with Android occlusion refits effectiveWidth, pans while zoomed, and preserves clamped offset when snapping back to fit.
      binding.mouseEvents.clear();
      final initialFit = ffi.canvasModel.fitScale;
      expect(initialFit, closeTo(0.5, 1e-6));
      expect(ffi.canvasModel.androidEffectiveViewportWidth, closeTo(960.0, 1e-6));

      ffi.canvasModel.updateAndroidPanOcclusion(rightRailOcclusion: 56);
      final occludedFit = ffi.canvasModel.fitScale;
      expect(occludedFit, closeTo((960.0 - 56.0) / 1920.0, 1e-6));
      expect(ffi.canvasModel.androidEffectiveViewportWidth, closeTo(904.0, 1e-6));
      expect(ffi.canvasModel.scale, closeTo(occludedFit, 1e-6));
      expect(ffi.canvasModel.x, closeTo(0.0, 1e-6));

      // Zoom above fit so horizontal pan has headroom -> panBy(-40, 0) yields -40.0.
      ffi.canvasModel.update(0.0, 0.0, occludedFit * 1.2);
      ffi.canvasModel.panBy(-40, 0);
      expect(ffi.canvasModel.x, closeTo(-40.0, 1e-6));
      await ffi.canvasModel.reset();
      expect(ffi.canvasModel.scale, closeTo(occludedFit, 1e-6));

      // With IME + rail occlusion active, pan vertically and pinch near fit -> snaps to occludedFit while preserving clamped offset.
      ffi.canvasModel.updateAndroidPanOcclusion(
        imeBottomOcclusion: 60,
        rightRailOcclusion: 56,
      );
      ffi.canvasModel.panBy(0, -30);
      expect(ffi.canvasModel.y, closeTo(-16.0, 1e-6));

      // Pinch slightly above occludedFit (<= occludedFit * 1.05) -> snaps to occludedFit while preserving clamped Y offset.
      final z1 = await tester.startGesture(const Offset(250, 240), pointer: 22);
      final z2 = await tester.startGesture(const Offset(650, 240), pointer: 23);
      // Alternating 16px steps keep midpoint drift <= 8dp (< 12dp scroll slop):
      // 400 -> 464 (+16% triggers pinch), then back to 412 (1.03x occludedFit).
      await z1.moveTo(const Offset(234, 240));
      await z2.moveTo(const Offset(666, 240));
      await z1.moveTo(const Offset(218, 240));
      await z2.moveTo(const Offset(682, 240));
      await tester.pump();
      expect(ffi.canvasModel.scale, closeTo(occludedFit * 1.16, 1e-4));
      await z1.moveTo(const Offset(234, 240));
      await z2.moveTo(const Offset(666, 240));
      await z1.moveTo(const Offset(244, 240));
      await z2.moveTo(const Offset(656, 240));
      await tester.pump();
      await z1.up();
      await z2.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));

      expect(ffi.canvasModel.scale, closeTo(occludedFit, 1e-4));
      expect(ffi.canvasModel.x, closeTo(0.0, 1e-4));
      expect(ffi.canvasModel.y, closeTo(-23.68, 1e-2));

      // Pinch inward into rubber band below occludedFit -> snaps back to occludedFit and keeps non-zero clamped offset.
      final p1 = await tester.startGesture(const Offset(250, 240), pointer: 24);
      final p2 = await tester.startGesture(const Offset(650, 240), pointer: 25);
      await p1.moveTo(const Offset(300, 240));
      await p2.moveTo(const Offset(600, 240));
      await tester.pump();
      expect(ffi.canvasModel.scale, lessThan(occludedFit));

      await p1.up();
      await p2.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));

      expect(ffi.canvasModel.scale, closeTo(occludedFit, 1e-4));
      expect(ffi.canvasModel.y, lessThan(0.0));
      expect(binding.mouseEvents, isEmpty);

      // Collapsing rail & IME occlusion restores full-width fitScale = 0.5.
      ffi.canvasModel.updateAndroidPanOcclusion(
        imeBottomOcclusion: 0,
        rightRailOcclusion: 0,
      );
      expect(ffi.canvasModel.androidEffectiveViewportWidth, closeTo(960.0, 1e-6));
      expect(ffi.canvasModel.fitScale, closeTo(0.5, 1e-6));
      expect(ffi.canvasModel.scale, closeTo(0.5, 1e-6));
    });

    testWidgets(
        'trackpad zoom precision uses effectiveScale = canvasScale (4x zoom = 4x finer move)',
        (tester) async {
      final binding = _EngineBinding();
      final ffi = (await tester.runAsync(() => _createConfiguredFfi(binding)))!;
      addTearDown(() async {
        ffi.imageModel.image?.dispose();
        ffi.cleanup();
      });

      final fit = ffi.canvasModel.fitScale;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidPointerEngine(
              ffi: ffi,
              config: const AndroidPointerEngineConfig(
                touchMode: false,
                enablePointerAcceleration: false,
              ),
              child: const SizedBox(width: 960, height: 480),
            ),
          ),
        ),
      );

      // 1x fitScale: move 20dp after passing 8dp slop.
      unawaited(ffi.cursorModel.moveToRemotePos(200, 150));
      await ffi.inputModel.flushPendingMouseMoves();
      final g1 = await tester.startGesture(const Offset(200, 200), pointer: 30);
      await g1.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await g1.moveBy(const Offset(20, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await g1.up();
      await tester.pump();
      final delta1x = ffi.cursorModel.x - 200.0;

      // 4x zoom: same screen gestures produce 4x smaller remote delta.
      ffi.canvasModel.update(0, 0, fit * 4.0);
      unawaited(ffi.cursorModel.moveToRemotePos(200, 150));
      await ffi.inputModel.flushPendingMouseMoves();
      final g2 = await tester.startGesture(const Offset(200, 200), pointer: 31);
      await g2.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await g2.moveBy(const Offset(20, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await g2.up();
      await tester.pump(const Duration(milliseconds: 20));
      await ffi.inputModel.flushPendingMouseMoves();
      final delta4x = ffi.cursorModel.x - 200.0;

      expect(delta1x, greaterThan(0));
      expect(delta4x, closeTo(delta1x / 4.0, 0.05));
    });
  });

  group('AndroidPointerEngine Screen Touch mode, mode switch & safety releases',
      () {
    testWidgets(
        'touchMode handles 0ms tap, 400ms radial long-press right click, 1:1 zero-drift drag, and 1.0x pan no-bounce',
        (tester) async {
      final binding = _EngineBinding();
      final ffi = (await tester.runAsync(() => _createConfiguredFfi(binding)))!;
      addTearDown(() async {
        ffi.imageModel.image?.dispose();
        ffi.cleanup();
      });

      final ripples = <Offset>[];
      final progressValues = <double>[];

      Widget buildEngine({
        required bool touchMode,
        bool touchSingleFingerPanOnly = false,
        bool touchTwoFingerPanOnly = false,
        bool isOriginalViewStyle = false,
      }) {
        return MaterialApp(
          home: Scaffold(
            body: AndroidPointerEngine(
              ffi: ffi,
              config: AndroidPointerEngineConfig(
                touchMode: touchMode,
                touchSingleFingerPanOnly: touchSingleFingerPanOnly,
                touchTwoFingerPanOnly: touchTwoFingerPanOnly,
                isOriginalViewStyle: isOriginalViewStyle,
              ),
              onTapRipple: ripples.add,
              onTouchLongPressProgress: (_, p) => progressValues.add(p),
              child: const SizedBox(width: 960, height: 480),
            ),
          ),
        );
      }

      // Start in Mouse mode, then switch reactively to Touch mode (P0-3).
      await tester.pumpWidget(buildEngine(touchMode: false));
      await tester.pumpWidget(buildEngine(touchMode: true));

      // 1) Touch tap moves to absolute remote pos and fires 0ms left click.
      final tap = await tester.startGesture(const Offset(240, 120), pointer: 40);
      await tap.up();
      await tester.pump();
      await ffi.inputModel.flushPendingMouseMoves();
      await tester.pump();

      // fitScale = 0.5, so screen (240, 120) -> remote (480, 240).
      expect(ffi.cursorModel.x, closeTo(480.0, 1e-6));
      expect(ffi.cursorModel.y, closeTo(240.0, 1e-6));
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'down' || e['type'] == 'up')
            .map((e) => '${e['type']}:${e['buttons']}')
            .toList(),
        ['down:left', 'up:left'],
      );
      expect(ripples, [const Offset(240, 120)]);

      // 2) 400ms long-press emits radial progress and fires right click.
      binding.mouseEvents.clear();
      progressValues.clear();
      final lp = await tester.startGesture(const Offset(150, 100), pointer: 41);
      await tester.pump(const Duration(milliseconds: 200));
      expect(progressValues, isNotEmpty);
      await tester.pump(const Duration(milliseconds: 220));
      await lp.up();
      await tester.pump();
      await ffi.inputModel.flushPendingMouseMoves();
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'down' || e['type'] == 'up')
            .map((e) => '${e['type']}:${e['buttons']}')
            .toList(),
        ['down:right', 'up:right'],
      );

      // 3) 1:1 absolute left-drag (zero drift).
      binding.mouseEvents.clear();
      final drag =
          await tester.startGesture(const Offset(100, 100), pointer: 42);
      await drag.moveTo(const Offset(200, 150));
      await tester.pump();
      await drag.moveTo(const Offset(350, 220));
      await tester.pump();
      await drag.up();
      await tester.pump();
      await ffi.inputModel.flushPendingMouseMoves();

      expect(ffi.cursorModel.x, closeTo(700.0, 1e-6));
      expect(ffi.cursorModel.y, closeTo(440.0, 1e-6));
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'down' || e['type'] == 'up')
            .map((e) => '${e['type']}:${e['buttons']}')
            .toList(),
        ['down:left', 'up:left'],
      );

      // 4) 1.0x Original view style + touchTwoFingerPanOnly parallel pan does NOT bounce back!
      binding.mouseEvents.clear();
      ffi.canvasModel.update(0, 0, 1.0);
      ffi.canvasModel.updateAndroidPanOcclusion(rightRailOcclusion: 56);
      await tester.pumpWidget(buildEngine(
        touchMode: true,
        touchTwoFingerPanOnly: true,
        isOriginalViewStyle: true,
      ));
      final p1 = await tester.startGesture(const Offset(300, 200), pointer: 43);
      final p2 = await tester.startGesture(const Offset(420, 200), pointer: 44);
      await p1.moveBy(const Offset(-30, 0));
      await p2.moveBy(const Offset(-30, 0));
      await tester.pump();
      await p1.up();
      await p2.up();
      await tester.pump(const Duration(milliseconds: 200));

      expect(ffi.canvasModel.scale, closeTo(1.0, 1e-6));
      expect(ffi.canvasModel.x, closeTo(-30.0, 1e-6));
      expect(binding.mouseEvents, isEmpty);
    });

    testWidgets(
        'unconditionally releases held left button and clears halo on touchMode change, cancel, lifecycle pause, and dispose',
        (tester) async {
      final binding = _EngineBinding();
      final ffi = (await tester.runAsync(() => _createConfiguredFfi(binding)))!;
      addTearDown(() async {
        ffi.imageModel.image?.dispose();
        ffi.cleanup();
      });

      final haloEvents = <(Offset, bool)>[];
      Widget buildEngine(bool touchMode) {
        return MaterialApp(
          home: Scaffold(
            body: AndroidPointerEngine(
              ffi: ffi,
              config: AndroidPointerEngineConfig(touchMode: touchMode),
              onLongPressHalo: (p, active) => haloEvents.add((p, active)),
              child: const SizedBox(width: 960, height: 480),
            ),
          ),
        );
      }

      // Case A: touchMode change mid-drag releases held left button and clears halo.
      await tester.pumpWidget(buildEngine(false));
      final g1 = await tester.startGesture(const Offset(200, 200), pointer: 50);
      await tester.pump(const Duration(milliseconds: 260));
      expect(haloEvents.last.$2, isTrue);

      await tester.pumpWidget(buildEngine(true));
      await tester.pump();
      expect(haloEvents.last.$2, isFalse);
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'up' && e['buttons'] == 'left'),
        hasLength(1),
      );
      await g1.up();
      await tester.pump();

      // Case B: PointerCancelEvent releases held left button and clears halo.
      binding.mouseEvents.clear();
      haloEvents.clear();
      await tester.pumpWidget(buildEngine(false));
      final g2 = await tester.startGesture(const Offset(200, 200), pointer: 51);
      await tester.pump(const Duration(milliseconds: 260));
      expect(haloEvents.last.$2, isTrue);
      await g2.cancel();
      await tester.pump();
      expect(haloEvents.last.$2, isFalse);
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'up' && e['buttons'] == 'left'),
        hasLength(1),
      );

      // Case C: AppLifecycleState.paused releases held left button.
      binding.mouseEvents.clear();
      haloEvents.clear();
      final g3 = await tester.startGesture(const Offset(200, 200), pointer: 52);
      await tester.pump(const Duration(milliseconds: 260));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(haloEvents.last.$2, isFalse);
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'up' && e['buttons'] == 'left'),
        hasLength(1),
      );
      await g3.up();
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      // Case D: dispose releases held left button.
      binding.mouseEvents.clear();
      final g4 = await tester.startGesture(const Offset(200, 200), pointer: 53);
      await tester.pump(const Duration(milliseconds: 260));
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'down' && e['buttons'] == 'left'),
        hasLength(1),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'up' && e['buttons'] == 'left'),
        hasLength(1),
      );
      await g4.up();
    });

    test(
        'InputModel P1-6: scrollXY, no sticky modifiers on move, wheel modify/skip(0,0), and Android physical mouse edge pan',
        () async {
      final binding = _EngineBinding();
      final ffi = await _createConfiguredFfi(binding);
      addTearDown(() {
        ffi.imageModel.image?.dispose();
        ffi.cleanup();
      });

      final mods = CodingModifierController();
      addTearDown(mods.dispose);
      ffi.inputModel.codingModifierController = mods;
      mods.tap(CodingModifier.ctrl);

      // Move does NOT attach sticky ctrl modifier.
      await ffi.inputModel.moveMouse(100, 200);
      await ffi.inputModel.flushPendingMouseMoves();
      expect(binding.mouseEvents.single, {'x': '100', 'y': '200'});
      expect(mods.ctrlArmed, isTrue);

      // scrollXY skips (0,0) and sends wheel with modifiers when non-zero.
      binding.mouseEvents.clear();
      await ffi.inputModel.scrollXY(0, 0);
      expect(binding.mouseEvents, isEmpty);
      await ffi.inputModel.scrollXY(2, -3);
      expect(binding.mouseEvents.single['type'], 'wheel');
      expect(binding.mouseEvents.single['x'], '2');
      expect(binding.mouseEvents.single['y'], '-3');
      expect(binding.mouseEvents.single['ctrl'], 'true');

      // Physical mouse onPointerSignalImage skips (0,0) and calls modify().
      binding.mouseEvents.clear();
      ffi.inputModel.onPointerSignalImage(const PointerScrollEvent(
        position: Offset(50, 50),
        scrollDelta: Offset(0.2, 0.2),
      ));
      await pumpEventQueue();
      expect(binding.mouseEvents, isEmpty);

      ffi.inputModel.onPointerSignalImage(const PointerScrollEvent(
        position: Offset(50, 50),
        scrollDelta: Offset(0, 120),
      ));
      await pumpEventQueue();
      expect(binding.mouseEvents.single['type'], 'wheel');
      expect(binding.mouseEvents.single['y'], '-1');
      expect(binding.mouseEvents.single['ctrl'], 'true');

      // Android physical mouse move uses occlusion-aware computeTrackpadEdgePan instead of moveDesktopMouse.
      ffi.canvasModel.update(0, 0, 1.0);
      ffi.canvasModel.updateAndroidPanOcclusion(rightRailOcclusion: 64);
      ffi.inputModel.isPhysicalMouse.value = true;
      // Unoccluded width is 960 - 64 = 896; right 13% starts at 779.52.
      // Moving inward from 400 -> 500 stays inside safe zone so canvas.x remains 0.
      ffi.inputModel.handleMouse(
        {'type': 'mousemove', 'buttons': 0},
        const Offset(400, 200),
      );
      ffi.inputModel.handleMouse(
        {'type': 'mousemove', 'buttons': 0},
        const Offset(500, 200),
      );
      expect(ffi.canvasModel.x, closeTo(0.0, 1e-6));

      // Moving into right 13% band (820 > 779.52) pans canvas left.
      ffi.inputModel.handleMouse(
        {'type': 'mousemove', 'buttons': 0},
        const Offset(820, 200),
      );
      expect(ffi.canvasModel.x, lessThan(0.0));
    });

    testWidgets(
        'RawPointerMouseRegion onPointerCancel releases pressed physical mouse button and passes mouse through AndroidPointerEngine',
        (tester) async {
      final binding = _EngineBinding();
      final ffi = (await tester.runAsync(() => _createConfiguredFfi(binding)))!;
      addTearDown(() async {
        ffi.imageModel.image?.dispose();
        ffi.cleanup();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RawPointerMouseRegion(
              safeAreaLocal: true,
              inputModel: ffi.inputModel,
              child: AndroidPointerEngine(
                ffi: ffi,
                config: const AndroidPointerEngineConfig(touchMode: false),
                child: const SizedBox(width: 960, height: 480),
              ),
            ),
          ),
        ),
      );

      final mouse = await tester.startGesture(
        const Offset(200, 150),
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryMouseButton,
        pointer: 60,
      );
      await tester.pump();
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'down' && e['buttons'] == 'left'),
        hasLength(1),
      );

      await mouse.cancel();
      await tester.pump();
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'up' && e['buttons'] == 'left'),
        hasLength(1),
      );
    });

    testWidgets(
        'touchMode supports touchSingleFingerPanOnly, 2-finger tap, 2-finger scroll, and isExternalLeftHoldActive',
        (tester) async {
      final binding = _EngineBinding();
      final ffi = (await tester.runAsync(() => _createConfiguredFfi(binding)))!;
      addTearDown(() async {
        ffi.imageModel.image?.dispose();
        ffi.cleanup();
      });

      var externalHold = false;
      final ripples = <Offset>[];

      Widget buildEngine({
        required bool touchMode,
        bool touchSingleFingerPanOnly = false,
        bool touchTwoFingerPanOnly = false,
      }) {
        return MaterialApp(
          home: Scaffold(
            body: AndroidPointerEngine(
              ffi: ffi,
              config: AndroidPointerEngineConfig(
                touchMode: touchMode,
                touchSingleFingerPanOnly: touchSingleFingerPanOnly,
                touchTwoFingerPanOnly: touchTwoFingerPanOnly,
              ),
              isExternalLeftHoldActive: () => externalHold,
              onTapRipple: ripples.add,
              child: const SizedBox(width: 960, height: 480),
            ),
          ),
        );
      }

      // 1) touchSingleFingerPanOnly pans canvas without mouse events.
      ffi.canvasModel.update(0, 0, 1.0);
      await tester.pumpWidget(
          buildEngine(touchMode: true, touchSingleFingerPanOnly: true));
      final pan1 = await tester.startGesture(const Offset(300, 200), pointer: 70);
      await pan1.moveBy(const Offset(-20, 0));
      await tester.pump();
      await pan1.moveBy(const Offset(-25, 0));
      await tester.pump();
      await pan1.up();
      await tester.pump();
      expect(ffi.canvasModel.x, closeTo(-45.0, 1e-6));
      expect(binding.mouseEvents, isEmpty);

      // 2) Touch mode 2-finger tap fires right click at midpoint + ripple.
      final t1 = await tester.startGesture(const Offset(200, 100), pointer: 71);
      final t2 = await tester.startGesture(const Offset(260, 140), pointer: 72);
      await tester.pump(const Duration(milliseconds: 30));
      await t1.up();
      await t2.up();
      await tester.pump();
      await ffi.inputModel.flushPendingMouseMoves();
      expect(
        binding.mouseEvents
            .where((e) => e['type'] == 'down' || e['type'] == 'up')
            .map((e) => '${e['type']}:${e['buttons']}')
            .toList(),
        ['down:right', 'up:right'],
      );
      expect(ripples, [const Offset(230, 120)]);

      // 3) Touch mode with touchTwoFingerPanOnly=false uses twoFingerScroll.
      binding.mouseEvents.clear();
      final s1 = await tester.startGesture(const Offset(300, 200), pointer: 73);
      final s2 = await tester.startGesture(const Offset(380, 200), pointer: 74);
      await s1.moveBy(const Offset(0, 24));
      await s2.moveBy(const Offset(0, 24));
      await tester.pump(const Duration(milliseconds: 16));
      await s1.moveBy(const Offset(0, 24));
      await s2.moveBy(const Offset(0, 24));
      await tester.pump(const Duration(milliseconds: 16));
      await s1.up();
      await s2.up();
      await tester.pump();
      expect(binding.mouseEvents.where((e) => e['type'] == 'wheel'), isNotEmpty);

      // 4) isExternalLeftHoldActive suppresses 250ms long-press drag and makes 2-finger pan instead of pinch.
      binding.mouseEvents.clear();
      externalHold = true;
      await tester.pumpWidget(buildEngine(touchMode: false));
      final ext1 = await tester.startGesture(const Offset(300, 200), pointer: 75);
      await tester.pump(const Duration(milliseconds: 280));
      expect(binding.mouseEvents, isEmpty);

      final ext2 = await tester.startGesture(const Offset(400, 200), pointer: 76);
      final beforeScale = ffi.canvasModel.scale;
      final beforeX = ffi.canvasModel.x;
      await ext1.moveBy(const Offset(-25, 0));
      await ext2.moveBy(const Offset(-25, 0));
      await tester.pump();
      await ext1.up();
      await ext2.up();
      await tester.pump();
      expect(ffi.canvasModel.scale, closeTo(beforeScale, 1e-6));
      expect(ffi.canvasModel.x, lessThan(beforeX));
      expect(binding.mouseEvents, isEmpty);
    });
  });
}
