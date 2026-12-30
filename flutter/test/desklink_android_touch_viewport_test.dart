import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_hbb/common/widgets/remote_input.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/android_touch_viewport.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/mobile/pages/remote_page.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

class _ViewportBinding extends Fake implements RustdeskImpl {
  final List<Map<String, dynamic>> mouseEvents = <Map<String, dynamic>>[];
  final List<(UuidValue, int)> nextRgbaCalls = <(UuidValue, int)>[];
  final List<UuidValue> reconnectCalls = <UuidValue>[];
  String viewStyle = kRemoteViewStyleAdaptive;
  String scrollStyle = kRemoteScrollStyleAuto;

  @override
  Future<void> sessionSendMouse(
      {required UuidValue sessionId, required String msg, dynamic hint}) async {
    mouseEvents.add(jsonDecode(msg) as Map<String, dynamic>);
  }

  @override
  void sessionNextRgba({
    required UuidValue sessionId,
    required int display,
    dynamic hint,
  }) {
    nextRgbaCalls.add((sessionId, display));
  }

  @override
  Future<void> sessionReconnect({
    required UuidValue sessionId,
    required bool forceRelay,
    dynamic hint,
  }) async {
    reconnectCalls.add(sessionId);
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
  UuidValue sessionId = const Uuid().v4obj();

  @override
  String id = 'peer-android-viewport-test';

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

  @override
  late final OverlayDialogManager dialogManager = OverlayDialogManager();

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

  group('android_touch_viewport pure math helpers', () {
    test('computeAndroidFitScale & pinch rubber band & snap target', () {
      const viewport = Size(960, 432);
      const remote = Size(1920, 1080);
      final fit = computeAndroidFitScale(viewport, remote);
      expect(fit, closeTo(0.4, 1e-6));

      final maxScale = fit * kAndroidPinchMaxScaleMultiplier;
      expect(maxScale, closeTo(2.0, 1e-6));

      // Below fitScale compresses smoothly down to fitScale * 0.92.
      final rubber1 = applyAndroidPinchRubberBand(
        rawScale: fit * 0.8,
        fitScale: fit,
        maxScale: maxScale,
      );
      final rubber2 = applyAndroidPinchRubberBand(
        rawScale: fit * 0.2,
        fitScale: fit,
        maxScale: maxScale,
      );
      expect(rubber1, lessThan(fit));
      expect(rubber1, greaterThan(rubber2));
      expect(rubber2, greaterThanOrEqualTo(fit * kAndroidPinchRubberBandFactor));

      // Above maxScale clamps to maxScale.
      expect(
        applyAndroidPinchRubberBand(
          rawScale: maxScale * 2.0,
          fitScale: fit,
          maxScale: maxScale,
        ),
        closeTo(maxScale, 1e-6),
      );

      // Snap target: <= fit * 1.05 snaps centered to fit; > max clamps to max.
      final snapFit = resolveAndroidPinchSnapTarget(
        currentScale: fit * 1.04,
        fitScale: fit,
        maxScale: maxScale,
      );
      expect(snapFit.shouldSnap, isTrue);
      expect(snapFit.snapToFit, isTrue);
      expect(snapFit.targetScale, closeTo(fit, 1e-6));

      final snapMid = resolveAndroidPinchSnapTarget(
        currentScale: fit * 1.5,
        fitScale: fit,
        maxScale: maxScale,
      );
      expect(snapMid.shouldSnap, isFalse);

      final snapMax = resolveAndroidPinchSnapTarget(
        currentScale: maxScale * 1.2,
        fitScale: fit,
        maxScale: maxScale,
      );
      expect(snapMax.shouldSnap, isTrue);
      expect(snapMax.snapToFit, isFalse);
      expect(snapMax.targetScale, closeTo(maxScale, 1e-6));
    });

    test('computeAndroidCursorDrawPosition keeps hotspot exact when floored', () {
      const cursorX = 500.0;
      const cursorY = 300.0;
      const hotX = 8.0;
      const hotY = 12.0;
      const canvasX = 96.0;
      const canvasY = 24.0;
      const canvasScale = 0.4;
      const imageW = 32.0;
      const imageH = 32.0;
      const minSize = 20.0;

      final pos = computeAndroidCursorDrawPosition(
        cursorX: cursorX,
        cursorY: cursorY,
        hotX: hotX,
        hotY: hotY,
        canvasX: canvasX,
        canvasY: canvasY,
        adjustY: 0.0,
        canvasScale: canvasScale,
        imageWidth: imageW,
        imageHeight: imageH,
        minSize: minSize,
      );
      final s2 = minSize / imageW;
      // Hotspot screen coordinate = (drawPos + hot) * s2 == cursor * canvasScale + canvasOffset.
      expect((pos.dx + hotX) * s2, closeTo(cursorX * canvasScale + canvasX, 1e-6));
      expect((pos.dy + hotY) * s2, closeTo(cursorY * canvasScale + canvasY, 1e-6));
    });

    test('computeTrackpadPointerDelta accelerates smoothly from slow to flick', () {
      const fitScale = 0.4;
      final slow = computeTrackpadPointerDelta(
        screenDelta: const Offset(0.5, 0),
        dtSeconds: 0.016,
        canvasScale: fitScale,
        fitScale: fitScale,
      );
      final medium = computeTrackpadPointerDelta(
        screenDelta: const Offset(5.6, 0),
        dtSeconds: 0.016,
        canvasScale: fitScale,
        fitScale: fitScale,
      );
      final flick = computeTrackpadPointerDelta(
        screenDelta: const Offset(25.0, 0),
        dtSeconds: 0.016,
        canvasScale: fitScale,
        fitScale: fitScale,
      );

      // Slow gain ~0.7 / fitScale.
      expect(slow.dx / 0.5, closeTo(0.7 / fitScale, 0.05));
      // Medium gain ~1.1 / fitScale.
      expect(medium.dx / 5.6, closeTo(1.1 / fitScale, 0.05));
      // Fast flick gain ~2.3 / fitScale.
      expect(flick.dx / 25.0, closeTo(2.3 / fitScale, 0.05));
    });

    test('computeTrackpadEdgePan keeps central 74% still and pans outward in 13% edge band', () {
      const displayRect = Rect.fromLTWH(0, 0, 1920, 1080);
      const visibleRect = Rect.fromLTWH(200, 100, 1000, 500);

      // Central 74%: [200 + 130, 1200 - 130] = [330, 1070].
      expect(
        computeTrackpadEdgePan(
          nextCursorX: 700,
          nextCursorY: 350,
          cursorDx: 12,
          cursorDy: 8,
          visibleRect: visibleRect,
          displayRect: displayRect,
        ),
        Offset.zero,
      );

      // Enters right 13% band moving outward -> pans right up to overshoot.
      final panRight = computeTrackpadEdgePan(
        nextCursorX: 1082,
        nextCursorY: 350,
        cursorDx: 18,
        cursorDy: 0,
        visibleRect: visibleRect,
        displayRect: displayRect,
      );
      expect(panRight.dx, closeTo(12, 1e-6));
      expect(panRight.dy, 0);

      // Moving inward from right 13% band -> does not pan.
      expect(
        computeTrackpadEdgePan(
          nextCursorX: 1090,
          nextCursorY: 350,
          cursorDx: -10,
          cursorDy: 0,
          visibleRect: visibleRect,
          displayRect: displayRect,
        ),
        Offset.zero,
      );
    });
  });

  group('Model, ImagePainter, CursorPaint, and GestureRecognizer integration', () {
    test('ImageModel minScale/maxScale and CanvasModel atomic zoom/pan/snap on Android',
        () async {
      final fakeBind = _ViewportBinding();
      platformFFI.setBindingForTesting(fakeBind);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      final img = await _makeTestImage(1920, 1080);
      addTearDown(img.dispose);
      ffi.imageModel.setImageForTest(img);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 1920
        ..height = 1080);

      final canvas = ffi.canvasModel;
      canvas.debugIsAndroid = true;
      canvas.debugIsMobile = true;
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(960, 432));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);

      final fit = canvas.fitScale;
      expect(fit, closeTo(0.4, 1e-6));
      expect(ffi.imageModel.minScale, closeTo(fit, 1e-6));
      expect(ffi.imageModel.maxScale, closeTo(3.0, 1e-6));

      // Non-Android keeps legacy bounds.
      canvas.debugIsAndroid = false;
      expect(ffi.imageModel.minScale, closeTo(fit / 1.5, 1e-6));
      expect(ffi.imageModel.maxScale, closeTo(1.5, 1e-6));
      canvas.debugIsAndroid = true;

      var notifyCount = 0;
      canvas.addListener(() => notifyCount++);

      // updateScaleAndPan emits 1 notification and allows rubber band below fit.
      canvas.updateScaleAndPan(
        targetScale: fit * 0.5,
        focalPoint: const Offset(480, 216),
        focalPointDelta: Offset.zero,
        allowRubberBand: true,
      );
      expect(notifyCount, 1);
      expect(canvas.scale, lessThan(fit));
      expect(canvas.scale, greaterThanOrEqualTo(fit * kAndroidPinchRubberBandFactor));

      // snapToScaleAndOffset emits 1 notification and resets zoom override.
      canvas.snapToScaleAndOffset(
        targetScale: fit,
        targetX: (960 - 1920 * fit) * 0.5,
        targetY: (432 - 1080 * fit) * 0.5,
        resetZoomOverride: true,
      );
      expect(notifyCount, 2);
      expect(isCanvasZoomedOrPanned(canvas), isFalse);

      // Zoom in and test panBy (1 notification) + occlusion clamp.
      canvas.updateScaleAndPan(
        targetScale: 1.5,
        focalPoint: const Offset(480, 216),
        focalPointDelta: Offset.zero,
      );
      expect(notifyCount, 3);
      canvas.updateAndroidPanOcclusion(
        imeBottomOcclusion: 120,
        rightRailOcclusion: 56,
      );
      notifyCount = 0;
      canvas.panBy(-20, -15);
      expect(notifyCount, 1);
    });

    test('Android CursorModel.updatePan uses velocity curve, safe zone, edge pan, and single panBy',
        () async {
      final fakeBind = _ViewportBinding();
      platformFFI.setBindingForTesting(fakeBind);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      final img = await _makeTestImage(1920, 1080);
      addTearDown(img.dispose);
      ffi.imageModel.setImageForTest(img);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.platform = kPeerPlatformWindows;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 1920
        ..height = 1080);

      final canvas = ffi.canvasModel;
      canvas.debugIsAndroid = true;
      canvas.debugIsMobile = true;
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(960, 480));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);

      // Zoom in so visibleRect is smaller than 1920x1080 (visible width = 960).
      canvas.update(0, 0, 1.0);
      await ffi.cursorModel.move(480, 240);

      var canvasNotifies = 0;
      canvas.addListener(() => canvasNotifies++);

      var now = DateTime(2026, 12, 9, 12);
      ffi.cursorModel.debugTrackpadClock = () => now;
      ffi.cursorModel.resetTrackpadVelocity();

      // Inside 74% safe zone -> canvas stays completely still.
      await ffi.cursorModel.updatePan(const Offset(5, 0), Offset.zero, false);
      expect(canvasNotifies, 0);
      expect(canvas.x, 0.0);

      // Move cursor into right 13% edge band (> 960 * 0.87 = 835.2) moving outward.
      await ffi.cursorModel.move(850, 240);
      now = now.add(const Duration(milliseconds: 16));
      await ffi.cursorModel.updatePan(const Offset(10, 0), Offset.zero, false);
      expect(canvasNotifies, 1);
      expect(canvas.x, lessThan(0.0));
    });

    test('ImagePainter shouldRepaint compares fields', () {
      final p1 = ImagePainter(image: null, x: 1.5, y: 2.5, scale: 1.0);
      final p2 = ImagePainter(image: null, x: 1.5, y: 2.5, scale: 1.0);
      final p3 = ImagePainter(image: null, x: 1.6, y: 2.5, scale: 1.0);
      expect(p1.shouldRepaint(p2), isFalse);
      expect(p1.shouldRepaint(p3), isTrue);
    });

    testWidgets('CursorPaint uses minSize=20 on Android and wraps cleanly',
        (tester) async {
      final fakeBind = _ViewportBinding();
      platformFFI.setBindingForTesting(fakeBind);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      await tester.runAsync(() async {
        await ffi.cursorModel.updateCursorData(
          'test-cursor',
          8,
          12,
          32,
          32,
          Uint8List.fromList(List<int>.filled(32 * 32 * 4, 255)),
        );
      });
      ffi.cursorModel.id = 'test-cursor';
      ffi.cursorModel.updateCursorId(<String, dynamic>{});

      ffi.canvasModel.debugIsAndroid = true;
      ffi.canvasModel.debugIsMobile = true;
      ffi.canvasModel.update(96.0, 24.0, 0.4);
      ffi.cursorModel.moveLocal(500.0 * 0.4 + 96.0, 300.0 * 0.4 + 24.0);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<CursorModel>.value(value: ffi.cursorModel),
            ChangeNotifierProvider<CanvasModel>.value(value: ffi.canvasModel),
            ChangeNotifierProvider<FfiModel>.value(value: ffi.ffiModel),
          ],
          child: MaterialApp(
            home: RepaintBoundary(child: CursorPaint(ffi.id)),
          ),
        ),
      );
      final paint = tester.widget<CustomPaint>(find.byType(CustomPaint).last);
      final painter = paint.painter as ImagePainter;
      expect(painter.scale, closeTo(20.0 / 32.0, 1e-6));
    });

    testWidgets(
        'Android mouse mode fires single tap immediately without 300ms delay or double-fire, and pinch end snaps back smoothly without spurious mouse up',
        (tester) async {
      final fakeBind = _ViewportBinding();
      platformFFI.setBindingForTesting(fakeBind);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      final img = await tester.runAsync(() => _makeTestImage(1920, 1080));
      addTearDown(() => img!.dispose());
      ffi.imageModel.setImageForTest(img);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 1920
        ..height = 1080);
      ffi.canvasModel.debugIsAndroid = true;
      ffi.canvasModel.debugIsMobile = true;
      ffi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(960, 432));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RawTouchGestureDetectorRegion(
              ffi: ffi,
              child: const ColoredBox(
                color: Colors.black,
                child: SizedBox(width: 960, height: 432),
              ),
            ),
          ),
        ),
      );

      // Single tap in Android mouse mode fires left click in 0ms (no 300ms wait) and only once!
      await tester.tapAt(const Offset(200, 200));
      await tester.pump();
      expect(
        fakeBind.mouseEvents
            .where((e) => e['type'] == 'down' || e['type'] == 'up')
            .length,
        2,
      );
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        fakeBind.mouseEvents
            .where((e) => e['type'] == 'down' || e['type'] == 'up')
            .length,
        2,
      );

      // Pinch slightly below fitScale (rubber-band) then release -> snaps back smoothly without mouse up!
      fakeBind.mouseEvents.clear();
      final fit = ffi.canvasModel.fitScale;
      final g1 = await tester.startGesture(const Offset(200, 216), pointer: 10);
      final g2 = await tester.startGesture(const Offset(760, 216), pointer: 11);
      await g1.moveTo(const Offset(225, 216));
      await g2.moveTo(const Offset(735, 216));
      await g1.up();
      await g2.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));

      expect(ffi.canvasModel.scale, closeTo(fit, 1e-4));
      expect(fakeBind.mouseEvents, isEmpty);
    });

    testWidgets(
        'HoldTapMoveGestureRecognizer with holdFirstTap=false allows 0ms TapGestureRecognizer and still triggers 2nd-tap drag at secondTapDragSlop',
        (tester) async {
      var tapCount = 0;
      var holdStartCount = 0;
      var holdEndCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: <Type, GestureRecognizerFactory>{
              TapGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                () => TapGestureRecognizer(),
                (instance) => instance.onTapUp = (_) => tapCount++,
              ),
              HoldTapMoveGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                      HoldTapMoveGestureRecognizer>(
                () => HoldTapMoveGestureRecognizer(
                  holdFirstTap: false,
                  secondTapDragSlop: kAndroidTrackpadSecondTapDragSlop,
                ),
                (instance) {
                  instance
                    ..onHoldDragStart = ((_) => holdStartCount++)
                    ..onHoldDragEnd = ((_) => holdEndCount++);
                },
              ),
            },
            child: const SizedBox.expand(),
          ),
        ),
      );

      // First tap resolves in 0ms.
      final t1 = await tester.startGesture(const Offset(100, 100), pointer: 30);
      await t1.up();
      await tester.pump();
      expect(tapCount, 1);

      // Quick second tap + move > 6px starts hold-drag immediately without waiting 300ms.
      await tester.pump(const Duration(milliseconds: 50));
      final t2 = await tester.startGesture(const Offset(100, 100), pointer: 31);
      await t2.moveBy(const Offset(8, 0));
      await tester.pump();
      expect(holdStartCount, 1);
      await t2.up();
      await tester.pump();
      expect(holdEndCount, 1);
    });
  });

  group('Wave 1 touch viewport & model safety enhancements', () {
    test('AndroidTrackpadVelocityFilter uses EMA alpha=0.35, clamps dt, and resets',
        () {
      final filter = AndroidTrackpadVelocityFilter();
      expect(filter.smoothedSpeedPxPerSec, isNull);

      // First sample initializes EMA at dt = 1/60s.
      final s1 = filter.sample(
        const Offset(10, 0),
        const Duration(milliseconds: 100),
      );
      expect(s1.dtSeconds, closeTo(1.0 / 60.0, 1e-6));
      expect(s1.smoothedSpeedPxPerSec, closeTo(600.0, 1e-6));

      // Second sample 10ms later with 20px -> instant 2000 px/s; EMA = 0.35*2000 + 0.65*600 = 1090.
      final s2 = filter.sample(
        const Offset(20, 0),
        const Duration(milliseconds: 110),
      );
      expect(s2.dtSeconds, closeTo(0.01, 1e-6));
      expect(s2.smoothedSpeedPxPerSec, closeTo(1090.0, 1e-6));

      // dt clamps to [0.002, 0.1].
      final sTiny = filter.sample(
        const Offset(1, 0),
        const Duration(milliseconds: 110),
      );
      expect(sTiny.dtSeconds, closeTo(0.002, 1e-6));
      final sLarge = filter.sample(
        const Offset(10, 0),
        const Duration(milliseconds: 500),
      );
      expect(sLarge.dtSeconds, closeTo(0.1, 1e-6));

      filter.reset();
      expect(filter.smoothedSpeedPxPerSec, isNull);
    });

    test(
        'computeTrackpadPointerDelta fixes zoom precision (4x zoom = 4x precision), sensitivity clamp, and enableAcceleration=false',
        () {
      const fitScale = 0.4;
      const zoom4x = fitScale * 4.0;

      // Constant speed at 1x vs 4x zoom -> 4x smaller remote delta at 4x zoom.
      final d1x = computeTrackpadPointerDelta(
        screenDelta: const Offset(10, 0),
        dtSeconds: 0.016,
        canvasScale: fitScale,
        fitScale: fitScale,
        enableAcceleration: false,
      );
      final d4x = computeTrackpadPointerDelta(
        screenDelta: const Offset(10, 0),
        dtSeconds: 0.016,
        canvasScale: zoom4x,
        fitScale: fitScale,
        enableAcceleration: false,
      );
      expect(d1x.dx, closeTo(10.0 / fitScale, 1e-6));
      expect(d4x.dx, closeTo(d1x.dx / 4.0, 1e-6));

      // Sensitivity clamps to [0.5, 2.5].
      final dMinSens = computeTrackpadPointerDelta(
        screenDelta: const Offset(10, 0),
        dtSeconds: 0.016,
        canvasScale: 1.0,
        fitScale: 1.0,
        sensitivity: 0.1,
        enableAcceleration: false,
      );
      final dMaxSens = computeTrackpadPointerDelta(
        screenDelta: const Offset(10, 0),
        dtSeconds: 0.016,
        canvasScale: 1.0,
        fitScale: 1.0,
        sensitivity: 9.0,
        enableAcceleration: false,
      );
      expect(dMinSens.dx, closeTo(5.0, 1e-6));
      expect(dMaxSens.dx, closeTo(25.0, 1e-6));

      // Explicit smoothedSpeedPxPerSec overrides instant dist/dt speed.
      final dSmoothed = computeTrackpadPointerDelta(
        screenDelta: const Offset(10, 0),
        dtSeconds: 0.016,
        canvasScale: 1.0,
        fitScale: 1.0,
        smoothedSpeedPxPerSec: 10.0,
      );
      expect(dSmoothed.dx, closeTo(7.0, 1e-6));
    });

    test(
        'resolveAndroidPinchSnapTarget respects didZoom=false (1.0x pan no-bounce) and isOriginalViewStyle=true',
        () {
      final noZoomSnap = resolveAndroidPinchSnapTarget(
        currentScale: 0.4,
        fitScale: 0.4,
        maxScale: 2.0,
        didZoom: false,
      );
      expect(noZoomSnap.shouldSnap, isFalse);
      expect(noZoomSnap.snapToFit, isFalse);

      final originalBelowFit = resolveAndroidPinchSnapTarget(
        currentScale: 1.0,
        fitScale: 1.5,
        maxScale: 3.0,
        didZoom: true,
        isOriginalViewStyle: true,
      );
      expect(originalBelowFit.shouldSnap, isFalse);
      expect(originalBelowFit.snapToFit, isFalse);

      final originalOverMax = resolveAndroidPinchSnapTarget(
        currentScale: 3.5,
        fitScale: 0.4,
        maxScale: 3.0,
        didZoom: true,
        isOriginalViewStyle: true,
      );
      expect(originalOverMax.shouldSnap, isTrue);
      expect(originalOverMax.snapToFit, isFalse);
      expect(originalOverMax.targetScale, closeTo(3.0, 1e-6));
    });

    test(
        'AndroidWheelAccumulator locks primary axis at 1.6x, preserves remainder, clamps sensitivity, and resets',
        () {
      final acc = AndroidWheelAccumulator(pixelsPerStep: 18.0);

      // Dominant Y (|dy| >= 1.6 * |dx|) zeroes X.
      final yOnly = acc.accumulate(const Offset(5.0, 18.0));
      expect(yOnly, (dx: 0, dy: 1));

      // Sub-step remainder retention: 9px + 9px = 18px -> 0 then 1.
      expect(acc.accumulate(const Offset(0, 9.0)), (dx: 0, dy: 0));
      expect(acc.accumulate(const Offset(0, 9.0)), (dx: 0, dy: 1));

      // Diagonal (< 1.6x ratio) emits both axes.
      acc.reset();
      final diag = acc.accumulate(const Offset(18.0, 18.0));
      expect(diag, (dx: 1, dy: 1));

      // Sensitivity clamps to [0.5, 2.5].
      acc.reset();
      expect(acc.accumulate(const Offset(0, 18.0), sensitivity: 10.0),
          (dx: 0, dy: 2));
      expect(acc.accumulate(const Offset(0, 18.0), sensitivity: 10.0),
          (dx: 0, dy: 3));
      acc.reset();
      expect(acc.accumulate(const Offset(0, 18.0), sensitivity: 0.1),
          (dx: 0, dy: 0));
      expect(acc.accumulate(const Offset(0, 18.0), sensitivity: 0.1),
          (dx: 0, dy: 1));
    });

    test(
        'CursorModel.getUnoccludedVisibleRect deducts Android rail and IME occlusions and drives edge pan',
        () async {
      final fakeBind = _ViewportBinding();
      platformFFI.setBindingForTesting(fakeBind);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      final img = await _makeTestImage(1920, 1080);
      addTearDown(img.dispose);
      ffi.imageModel.setImageForTest(img);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.platform = kPeerPlatformWindows;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 1920
        ..height = 1080);

      final canvas = ffi.canvasModel;
      canvas.debugIsAndroid = true;
      canvas.debugIsMobile = true;
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(960, 480));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);

      canvas.update(0, 0, 1.0);
      canvas.updateAndroidPanOcclusion(
        rightRailOcclusion: 64,
        imeBottomOcclusion: 120,
      );
      expect(
        ffi.cursorModel.getVisibleRect(),
        const Rect.fromLTWH(0, 0, 960, 480),
      );
      expect(
        ffi.cursorModel.getUnoccludedVisibleRect(),
        const Rect.fromLTWH(0, 0, 896, 360),
      );

      // Non-Android ignores Android occlusion fields.
      canvas.debugIsAndroid = false;
      expect(
        ffi.cursorModel.getUnoccludedVisibleRect(),
        const Rect.fromLTWH(0, 0, 960, 480),
      );
      canvas.debugIsAndroid = true;

      // Cursor entering right 13% of unoccluded rect (896 * 0.87 = 779.52) pans left before hitting rail.
      await ffi.cursorModel.move(775, 180);
      await ffi.cursorModel.updateAndroidTrackpadMove(const Offset(12, 0));
      expect(canvas.x, lessThan(0.0));
    });

    test(
        'CursorModel.updateDisplayOrigin centers uninitialized cursor on Android and keeps desktop at +1',
        () async {
      final fakeBind = _ViewportBinding();
      platformFFI.setBindingForTesting(fakeBind);

      // Android: uninitialized (-10000, -10000) centers to (originX + w/2, originY + h/2).
      final androidFfi = _TestFFI();
      addTearDown(androidFfi.cleanup);
      androidFfi.canvasModel.debugIsAndroid = true;
      androidFfi.canvasModel.debugIsMobile = true;
      androidFfi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(960, 480));
      androidFfi.ffiModel.pi.isSet.value = true;
      androidFfi.ffiModel.pi.displays.add(Display()
        ..x = 100
        ..y = 50
        ..width = 1920
        ..height = 1080);
      await androidFfi.ffiModel.updateCurDisplay(androidFfi.sessionId);
      androidFfi.cursorModel.updateDisplayOrigin(100, 50);
      expect(androidFfi.cursorModel.offset, const Offset(1060, 590));

      // Desktop: keeps legacy (x + 1, y + 1).
      final desktopFfi = _TestFFI();
      addTearDown(desktopFfi.cleanup);
      desktopFfi.canvasModel.debugIsAndroid = false;
      desktopFfi.canvasModel.debugIsMobile = false;
      desktopFfi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(960, 480));
      desktopFfi.ffiModel.pi.isSet.value = true;
      desktopFfi.ffiModel.pi.displays.add(Display()
        ..x = 100
        ..y = 50
        ..width = 1920
        ..height = 1080);
      await desktopFfi.ffiModel.updateCurDisplay(desktopFfi.sessionId);
      desktopFfi.cursorModel.updateDisplayOrigin(100, 50);
      expect(desktopFfi.cursorModel.offset, const Offset(101, 51));
    });

    test(
        'CanvasModel fits effectiveWidth under Android right-rail occlusion, preserves zoomed/clamped pan on snapToFit, and expands on rail collapse',
        () async {
      final fakeBind = _ViewportBinding();
      platformFFI.setBindingForTesting(fakeBind);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      final img = await _makeTestImage(1920, 1080);
      addTearDown(img.dispose);
      ffi.imageModel.setImageForTest(img);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 1920
        ..height = 1080);

      final canvas = ffi.canvasModel;
      canvas.debugIsAndroid = true;
      canvas.debugIsMobile = true;
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(960, 540));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);

      expect(canvas.androidEffectiveViewportWidth, closeTo(960.0, 1e-6));
      expect(canvas.fitScale, closeTo(0.5, 1e-6));

      // Right-rail occlusion refits unzoomed Android canvas into effectiveWidth = 960 - 56 = 904.
      canvas.updateAndroidPanOcclusion(rightRailOcclusion: 56);
      final occludedFit = (960.0 - 56.0) / 1920.0;
      expect(canvas.androidEffectiveViewportWidth, closeTo(904.0, 1e-6));
      expect(canvas.fitScale, closeTo(occludedFit, 1e-6));
      expect(canvas.scale, closeTo(occludedFit, 1e-6));
      expect(canvas.x, closeTo(0.0, 1e-6));

      // Zoom slightly above fit -> panBy(-40, 0) moves to -40 and snapToFit preserves clamped offset.
      canvas.update(0.0, 0.0, 0.6);
      canvas.panBy(-40, 0);
      expect(canvas.x, closeTo(-40.0, 1e-6));

      canvas.snapToScaleAndOffset(
        targetScale: 0.5,
        targetX: 0.0,
        targetY: 0.0,
        resetZoomOverride: true,
        snapToFit: true,
      );
      expect(canvas.scale, closeTo(0.5, 1e-6));
      expect(canvas.x, closeTo(-40.0, 1e-6));

      // At occludedFit with bottom IME occlusion, snapToFit preserves clamped vertical pan offset.
      await canvas.reset();
      canvas.updateAndroidPanOcclusion(
        imeBottomOcclusion: 80,
        rightRailOcclusion: 56,
      );
      canvas.panBy(0, -40);
      final pannedY = canvas.y;
      expect(pannedY, lessThan(0.0));
      canvas.snapToScaleAndOffset(
        targetScale: occludedFit,
        targetX: 0.0,
        targetY: 0.0,
        resetZoomOverride: true,
        snapToFit: true,
      );
      expect(canvas.scale, closeTo(occludedFit, 1e-6));
      expect(canvas.y, closeTo(pannedY, 1e-6));

      // Collapsing rail + IME occlusion expands fitScale back to full width (0.5).
      canvas.updateAndroidPanOcclusion(
        imeBottomOcclusion: 0.0,
        rightRailOcclusion: 0.0,
      );
      expect(canvas.androidEffectiveViewportWidth, closeTo(960.0, 1e-6));
      expect(canvas.fitScale, closeTo(0.5, 1e-6));
      expect(canvas.scale, closeTo(0.5, 1e-6));
      expect(canvas.x, closeTo(0.0, 1e-6));
    });

    test(
        'ImageModel.onRgba calls nextRgba with captured targetSessionId and ignores stale decode after session switch',
        () async {
      final fakeBind = _ViewportBinding();
      platformFFI.setBindingForTesting(fakeBind);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 4
        ..height = 4);

      final sessionA = ffi.sessionId;
      final sessionB = const Uuid().v4obj();
      final rgba = Uint8List(4 * 4 * 4);

      // Start decode for sessionA, then immediately switch sessionId to sessionB before await finishes.
      final future = ffi.imageModel.onRgba(0, rgba, sessionId: sessionA);
      ffi.sessionId = sessionB;
      ffi.imageModel.clearRgbaSizes();

      final updated = await future;
      expect(updated, isFalse);
      expect(ffi.imageModel.image, isNull);
      expect(fakeBind.nextRgbaCalls, [(sessionA, 0)]);
    });

    test('FfiModel silent restarting clears qualityMonitorModel', () {
      final fakeBind = _ViewportBinding();
      platformFFI.setBindingForTesting(fakeBind);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);
      final prevIsTest = isTest;
      isTest = true;
      addTearDown(() => isTest = prevIsTest);

      final beforeSeq = ffi.qualityMonitorModel.resetSeq;
      ffi.qualityMonitorModel.data.speed = '1.2 MB/s';
      ffi.ffiModel.handleMsgBox(<String, dynamic>{
        'type': 'restarting',
        'title': '',
        'text': '',
      }, ffi.sessionId, ffi.id);

      expect(ffi.qualityMonitorModel.resetSeq, beforeSeq + 1);
      expect(ffi.qualityMonitorModel.data.speed, isNull);
      expect(fakeBind.reconnectCalls, [ffi.sessionId]);
      ffi.ffiModel.resetRestartReconnectState();
    });
  });
}
