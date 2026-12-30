import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/remote_page.dart';
import 'package:flutter_hbb/desktop/pages/remote_tab_page.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

class _MouseAlignmentBinding extends Fake implements RustdeskImpl {
  final List<Map<String, dynamic>> mouseEvents = [];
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
  Future<void> sessionSendPointer({
    required UuidValue sessionId,
    required String msg,
    dynamic hint,
  }) async {}

  @override
  void sessionEnterOrLeave({
    required UuidValue sessionId,
    required bool enter,
    dynamic hint,
  }) {}

  @override
  Future<void> setCurSessionId({
    required UuidValue sessionId,
    dynamic hint,
  }) async {}

  @override
  Future<String?> sessionGetViewStyle({
    required UuidValue sessionId,
    dynamic hint,
  }) async =>
      viewStyle;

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

  @override
  bool sessionGetToggleOptionSync({
    required UuidValue sessionId,
    required String arg,
    dynamic hint,
  }) =>
      false;

  @override
  String mainGetInputSource({dynamic hint}) => '';

  @override
  String mainGetPeerOptionSync({
    required String id,
    required String key,
    dynamic hint,
  }) =>
      '';

  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  bool isOutgoingOnly({dynamic hint}) => false;
}

class _TestFFI extends Fake implements FFI {
  @override
  final UuidValue sessionId = const Uuid().v4obj();

  @override
  final String id = 'peer-mouse-align-test';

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
  late final ImageModel imageModel = ImageModel(WeakReference(this));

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

class _TestCursorModel extends CursorModel {
  _TestCursorModel(
    FFI ffi, {
    required this.testX,
    required this.testY,
    required this.testHotX,
    required this.testHotY,
    this.testImage,
  }) : super(WeakReference(ffi));

  double testX;
  double testY;
  double testHotX;
  double testHotY;
  ui.Image? testImage;

  @override
  double get x => testX;

  @override
  double get y => testY;

  @override
  double get hotx => testHotX;

  @override
  double get hoty => testHotY;

  @override
  ui.Image? get image => testImage;
}

Future<ui.Image> _makeTestCursorImage(int width, int height) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFFFFFFFF),
  );
  final picture = recorder.endRecording();
  return picture.toImage(width, height);
}

void _restoreStateGlobal() {
  stateGlobal.setFullscreen(false, procWnd: false);
  stateGlobal.showTabBar.value = true;
  stateGlobal.setRemoteTopBarHeight(kDesktopRemoteTabBarHeight);
}

Future<_TestFFI> _setupDesktopFfi(_MouseAlignmentBinding binding) async {
  platformFFI.setBindingForTesting(binding);
  final ffi = _TestFFI();
  ffi.ffiModel.pi.isSet.value = true;
  ffi.ffiModel.pi.platform = kPeerPlatformWindows;
  ffi.ffiModel.pi.displays.add(
    Display()
      ..width = 1920
      ..height = 1080,
  );
  ffi.canvasModel.debugIsMobile = false;
  ffi.canvasModel.debugIsAndroid = false;
  ffi.canvasModel.debugMediaQueryData =
      const MediaQueryData(size: Size(1280, 720));
  await ffi.ffiModel.updateCurDisplay(ffi.sessionId);
  return ffi;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('StateGlobal.tabBarHeight and desktop coordinate roundtrip', () {
    test('transitions cleanly between docked 40px, auto-hide 0px, and fullscreen 0px',
        () {
      addTearDown(_restoreStateGlobal);

      expect(stateGlobal.tabBarHeight, kDesktopRemoteTabBarHeight);

      expect(
        ConnectionTabPage.resolveRemoteTopBarHeight(
          isFullscreen: false,
          showTabBar: true,
          autoHide: false,
        ),
        kDeskLinkRemoteBarHeight,
      );
      expect(
        ConnectionTabPage.resolveRemoteTopBarHeight(
          isFullscreen: false,
          showTabBar: true,
          autoHide: true,
        ),
        0.0,
      );
      expect(
        ConnectionTabPage.resolveRemoteTopBarHeight(
          isFullscreen: false,
          showTabBar: false,
          autoHide: false,
        ),
        0.0,
      );
      expect(
        ConnectionTabPage.resolveRemoteTopBarHeight(
          isFullscreen: true,
          showTabBar: true,
          autoHide: false,
        ),
        0.0,
      );

      stateGlobal.setRemoteTopBarHeight(-12.0);
      expect(stateGlobal.tabBarHeight, 0.0);

      stateGlobal.setRemoteTopBarHeight(double.nan);
      expect(stateGlobal.tabBarHeight, 0.0);

      stateGlobal.setRemoteTopBarHeight(kDeskLinkRemoteBarHeight);
      expect(stateGlobal.tabBarHeight, 40.0);

      stateGlobal.setRemoteTopBarHeight(0.0);
      expect(stateGlobal.tabBarHeight, 0.0);

      stateGlobal.setRemoteTopBarHeight(kDeskLinkRemoteBarHeight);
      stateGlobal.setFullscreen(true, procWnd: false);
      expect(stateGlobal.tabBarHeight, 0.0);

      stateGlobal.setFullscreen(false, procWnd: false);
      expect(stateGlobal.tabBarHeight, 40.0);
    });

    test(
        'CanvasModel.topToEdge, getSize, and InputModel roundtrip match at docked 40px and auto-hide 0px',
        () async {
      addTearDown(_restoreStateGlobal);
      final binding = _MouseAlignmentBinding();
      final ffi = await _setupDesktopFfi(binding);
      addTearDown(ffi.cleanup);

      const windowSize = Size(1280, 720);
      final baseTopChrome =
          CanvasModel.windowBorderWidth + kDragToResizeAreaPadding.top;
      final baseVerticalChrome = baseTopChrome + CanvasModel.bottomToEdge;
      final baseHorizontalChrome =
          CanvasModel.leftToEdge + CanvasModel.rightToEdge;

      // Docked bar: 40 logical px.
      stateGlobal.setRemoteTopBarHeight(kDeskLinkRemoteBarHeight);
      await ffi.canvasModel.updateViewStyle(refreshMousePos: false);
      expect(CanvasModel.topToEdge, kDeskLinkRemoteBarHeight + baseTopChrome);
      expect(
        ffi.canvasModel.getSize(),
        Size(
          windowSize.width - baseHorizontalChrome,
          windowSize.height - (kDeskLinkRemoteBarHeight + baseVerticalChrome),
        ),
      );

      const targetPoints = <Point<int>>[
        Point<int>(960, 540),
        Point<int>(320, 180),
      ];
      for (final target in targetPoints) {
        final globalPos = Offset(
          CanvasModel.leftToEdge +
              ffi.canvasModel.x +
              target.x * ffi.canvasModel.scale,
          CanvasModel.topToEdge +
              ffi.canvasModel.y +
              target.y * ffi.canvasModel.scale,
        );
        ffi.inputModel.handleMouse(
          {'type': 'mousemove', 'buttons': 0},
          globalPos,
        );
        await pumpEventQueue();
        expect(binding.mouseEvents.last['x'], '${target.x}');
        expect(binding.mouseEvents.last['y'], '${target.y}');
      }

      // Auto-hide bar: 0 logical px.
      binding.mouseEvents.clear();
      stateGlobal.setRemoteTopBarHeight(0.0);
      await ffi.canvasModel.updateViewStyle(refreshMousePos: false);
      expect(CanvasModel.topToEdge, baseTopChrome);
      expect(
        ffi.canvasModel.getSize(),
        Size(
          windowSize.width - baseHorizontalChrome,
          windowSize.height - baseVerticalChrome,
        ),
      );

      for (final target in targetPoints) {
        final globalPos = Offset(
          CanvasModel.leftToEdge +
              ffi.canvasModel.x +
              target.x * ffi.canvasModel.scale,
          CanvasModel.topToEdge +
              ffi.canvasModel.y +
              target.y * ffi.canvasModel.scale,
        );
        ffi.inputModel.handleMouse(
          {'type': 'mousemove', 'buttons': 0},
          globalPos,
        );
        await pumpEventQueue();
        expect(binding.mouseEvents.last['x'], '${target.x}');
        expect(binding.mouseEvents.last['y'], '${target.y}');
      }
    });
  });

  group('Desktop CursorPaint hotspot alignment', () {
    test('computeDesktopCursorPaintOrigin aligns hotspot at canvasScale = 0.5',
        () {
      const cursorX = 400.0;
      const cursorY = 300.0;
      const hotX = 12.0;
      const hotY = 18.0;
      const canvasX = 40.0;
      const canvasY = 20.0;
      const canvasScale = 0.5;

      final unscaledCursorOrigin = computeDesktopCursorPaintOrigin(
        cursorX: cursorX,
        cursorY: cursorY,
        hotX: hotX,
        hotY: hotY,
        canvasX: canvasX,
        canvasY: canvasY,
        canvasScale: canvasScale,
        scaleHotspot: false,
      );
      expect(unscaledCursorOrigin, const Offset(228.0, 152.0));
      expect(unscaledCursorOrigin.dx + hotX, cursorX * canvasScale + canvasX);
      expect(unscaledCursorOrigin.dy + hotY, cursorY * canvasScale + canvasY);

      final scaledCursorOrigin = computeDesktopCursorPaintOrigin(
        cursorX: cursorX,
        cursorY: cursorY,
        hotX: hotX,
        hotY: hotY,
        canvasX: canvasX,
        canvasY: canvasY,
        canvasScale: canvasScale,
        scaleHotspot: true,
      );
      expect(scaledCursorOrigin, const Offset(468.0, 322.0));
      expect(
        (scaledCursorOrigin.dx + hotX) * canvasScale,
        cursorX * canvasScale + canvasX,
      );
      expect(
        (scaledCursorOrigin.dy + hotY) * canvasScale,
        cursorY * canvasScale + canvasY,
      );
    });

    testWidgets(
        'CursorPaint wires ImagePainter origin and scale with zoomCursor false and true',
        (tester) async {
      addTearDown(_restoreStateGlobal);
      final binding = _MouseAlignmentBinding();
      final ffi = await _setupDesktopFfi(binding);
      addTearDown(ffi.cleanup);

      await ffi.canvasModel.updateViewStyle(refreshMousePos: false);
      ffi.canvasModel.update(40.0, 20.0, 0.5);

      final cursorImage = await _makeTestCursorImage(32, 32);
      addTearDown(cursorImage.dispose);
      final cursorModel = _TestCursorModel(
        ffi,
        testX: 400.0,
        testY: 300.0,
        testHotX: 12.0,
        testHotY: 18.0,
        testImage: cursorImage,
      );
      addTearDown(cursorModel.dispose);

      final zoomCursor = false.obs;
      late StateSetter rebuildCursorPaint;
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<CursorModel>.value(value: cursorModel),
            ChangeNotifierProvider<CanvasModel>.value(value: ffi.canvasModel),
          ],
          child: StatefulBuilder(
            builder: (context, setState) {
              rebuildCursorPaint = setState;
              return CursorPaint(
                id: ffi.id,
                zoomCursor: zoomCursor,
              );
            },
          ),
        ),
      );

      final unscaledPainter =
          tester.widget<CustomPaint>(find.byType(CustomPaint)).painter
              as ImagePainter;
      expect(unscaledPainter.scale, 1.0);
      expect(unscaledPainter.x, 228.0);
      expect(unscaledPainter.y, 152.0);

      rebuildCursorPaint(() => zoomCursor.value = true);
      await tester.pump();

      final scaledPainter =
          tester.widget<CustomPaint>(find.byType(CustomPaint)).painter
              as ImagePainter;
      expect(scaledPainter.scale, 0.5);
      expect(scaledPainter.x, 468.0);
      expect(scaledPainter.y, 322.0);
    });
  });

  group('InputModel rounding and pre-click move synchronization', () {
    test('display switch blocks new clicks but allows releases', () async {
      addTearDown(_restoreStateGlobal);
      final binding = _MouseAlignmentBinding();
      final ffi = await _setupDesktopFfi(binding);
      addTearDown(ffi.cleanup);
      await ffi.inputModel.sendMouse('down', MouseButtons.left);
      ffi.inputModel.displaySwitchPending = true;
      await ffi.inputModel.sendMouse('up', MouseButtons.left);
      await ffi.inputModel.sendMouse('down', MouseButtons.left);
      ffi.inputModel.handleMouse(
        {'type': 'mousedown', 'buttons': 1},
        const Offset(120, 180),
      );
      ffi.inputModel.relativeMouseMode.value = true;
      ffi.inputModel.onPointDownImage(const PointerDownEvent(
        kind: ui.PointerDeviceKind.mouse,
        buttons: kPrimaryMouseButton,
      ));
      ffi.inputModel.relativeMouseMode.value = false;
      await pumpEventQueue();
      expect(binding.mouseEvents.map((e) => e['type']), ['down', 'up']);
      ffi.inputModel.displaySwitchPending = false;
      await ffi.inputModel.sendMouse('down', MouseButtons.left);
      expect(binding.mouseEvents.last['type'], 'down');
    });

    test('rounds fractional remote coordinates instead of truncating',
        () async {
      addTearDown(_restoreStateGlobal);
      final binding = _MouseAlignmentBinding();
      final ffi = await _setupDesktopFfi(binding);
      addTearDown(ffi.cleanup);

      ffi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(1920, 1080));
      stateGlobal.setRemoteTopBarHeight(0.0);
      await ffi.canvasModel.updateViewStyle(refreshMousePos: false);
      ffi.canvasModel.update(0.0, 0.0, 1.0);

      ffi.inputModel.handleMouse(
        {'type': 'mousemove', 'buttons': 0},
        Offset(CanvasModel.leftToEdge + 100.8, CanvasModel.topToEdge + 200.7),
      );
      await pumpEventQueue();
      expect(binding.mouseEvents.last['x'], '101');
      expect(binding.mouseEvents.last['y'], '201');

      ffi.inputModel.handleMouse(
        {'type': 'mousemove', 'buttons': 0},
        Offset(CanvasModel.leftToEdge + 100.4, CanvasModel.topToEdge + 200.4),
      );
      await pumpEventQueue();
      expect(binding.mouseEvents.last['x'], '100');
      expect(binding.mouseEvents.last['y'], '200');
    });

    test(
        'syncs pre-click move before down when PointerDownEvent lands at an offset after pointerMovedAfterEnter',
        () async {
      addTearDown(_restoreStateGlobal);
      final binding = _MouseAlignmentBinding();
      final ffi = await _setupDesktopFfi(binding);
      addTearDown(ffi.cleanup);

      stateGlobal.setRemoteTopBarHeight(kDeskLinkRemoteBarHeight);
      ffi.canvasModel.debugMediaQueryData = MediaQueryData(
        size: Size(
          1920 + CanvasModel.leftToEdge + CanvasModel.rightToEdge,
          1080 + CanvasModel.topToEdge + CanvasModel.bottomToEdge,
        ),
      );
      await ffi.canvasModel.updateViewStyle(refreshMousePos: false);
      ffi.canvasModel.update(0.0, 0.0, 1.0);

      // Hover at (300.2, 200.2) -> sets _pointerMovedAfterEnter = true and sends (300, 200).
      ffi.inputModel.onPointHoverImage(
        PointerHoverEvent(
          position: Offset(
            CanvasModel.leftToEdge + 300.2,
            CanvasModel.topToEdge + 200.2,
          ),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await pumpEventQueue();
      expect(binding.mouseEvents, hasLength(1));
      expect(binding.mouseEvents.single['type'], '');
      expect(binding.mouseEvents.single['x'], '300');
      expect(binding.mouseEvents.single['y'], '200');

      // PointerDownEvent at slightly offset (300.9, 200.9) must send move(301, 201) before down.
      binding.mouseEvents.clear();
      ffi.inputModel.onPointDownImage(
        PointerDownEvent(
          position: Offset(
            CanvasModel.leftToEdge + 300.9,
            CanvasModel.topToEdge + 200.9,
          ),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        ),
      );
      await pumpEventQueue();

      expect(binding.mouseEvents, hasLength(2));
      expect(binding.mouseEvents[0]['type'], '');
      expect(binding.mouseEvents[0]['x'], '301');
      expect(binding.mouseEvents[0]['y'], '201');
      expect(binding.mouseEvents[1]['type'], 'down');
      expect(binding.mouseEvents[1]['buttons'], 'left');
      expect(binding.mouseEvents[1]['x'], '0');
      expect(binding.mouseEvents[1]['y'], '0');

      // Release, then click again at (301.1, 201.2) which rounds to the same (301, 201): no redundant move.
      ffi.inputModel.onPointUpImage(
        PointerUpEvent(
          position: Offset(
            CanvasModel.leftToEdge + 300.9,
            CanvasModel.topToEdge + 200.9,
          ),
          kind: PointerDeviceKind.mouse,
          buttons: 0,
        ),
      );
      await pumpEventQueue();

      binding.mouseEvents.clear();
      ffi.inputModel.onPointDownImage(
        PointerDownEvent(
          position: Offset(
            CanvasModel.leftToEdge + 301.1,
            CanvasModel.topToEdge + 201.2,
          ),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        ),
      );
      await pumpEventQueue();
      expect(binding.mouseEvents, hasLength(1));
      expect(binding.mouseEvents.single['type'], 'down');
      expect(binding.mouseEvents.single['buttons'], 'left');

      // Release, invalidate (simulating peer cursor movement or leave), then click at same local pixel:
      // must re-sync move(301, 201) before down.
      ffi.inputModel.onPointUpImage(
        PointerUpEvent(
          position: Offset(
            CanvasModel.leftToEdge + 301.1,
            CanvasModel.topToEdge + 201.2,
          ),
          kind: PointerDeviceKind.mouse,
          buttons: 0,
        ),
      );
      await pumpEventQueue();

      ffi.inputModel.invalidateMoveCoalescer();
      binding.mouseEvents.clear();
      ffi.inputModel.onPointDownImage(
        PointerDownEvent(
          position: Offset(
            CanvasModel.leftToEdge + 301.1,
            CanvasModel.topToEdge + 201.2,
          ),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        ),
      );
      await pumpEventQueue();
      expect(binding.mouseEvents, hasLength(2));
      expect(binding.mouseEvents[0]['type'], '');
      expect(binding.mouseEvents[0]['x'], '301');
      expect(binding.mouseEvents[0]['y'], '201');
      expect(binding.mouseEvents[1]['type'], 'down');
      expect(binding.mouseEvents[1]['buttons'], 'left');
    });

    test(
        'ScrollStyle.scrollauto overflow keeps hover and pre-click move aligned without jumping',
        () async {
      addTearDown(_restoreStateGlobal);
      final binding = _MouseAlignmentBinding();
      final ffi = await _setupDesktopFfi(binding);
      addTearDown(ffi.cleanup);

      stateGlobal.setRemoteTopBarHeight(kDeskLinkRemoteBarHeight);
      ffi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(1920, 1080));
      await ffi.canvasModel.updateViewStyle(refreshMousePos: false);
      ffi.canvasModel.update(0.0, 0.0, 1.0);

      // Docked 40px bar leaves canvas height < 1080, so hover triggers moveDesktopMouse().
      ffi.inputModel.onPointHoverImage(
        PointerHoverEvent(
          position: Offset(
            CanvasModel.leftToEdge + 300.2,
            CanvasModel.topToEdge + 200.2,
          ),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await pumpEventQueue();
      expect(ffi.canvasModel.y, lessThan(0.0));
      final scrolledHoverY = (200.2 - ffi.canvasModel.y).round();
      expect(binding.mouseEvents, hasLength(1));
      expect(binding.mouseEvents.single['type'], '');
      expect(binding.mouseEvents.single['x'], '300');
      expect(binding.mouseEvents.single['y'], '$scrolledHoverY');

      // Clicking at the exact hovered coordinate emits down directly without a jump.
      binding.mouseEvents.clear();
      ffi.inputModel.onPointDownImage(
        PointerDownEvent(
          position: Offset(
            CanvasModel.leftToEdge + 300.2,
            CanvasModel.topToEdge + 200.2,
          ),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        ),
      );
      await pumpEventQueue();
      expect(binding.mouseEvents, hasLength(1));
      expect(binding.mouseEvents.single['type'], 'down');
      expect(binding.mouseEvents.single['buttons'], 'left');

      ffi.inputModel.onPointUpImage(
        PointerUpEvent(
          position: Offset(
            CanvasModel.leftToEdge + 300.2,
            CanvasModel.topToEdge + 200.2,
          ),
          kind: PointerDeviceKind.mouse,
          buttons: 0,
        ),
      );
      await pumpEventQueue();

      // Clicking at an offset coordinate syncs only the +1px offset under the scrolled canvas.
      binding.mouseEvents.clear();
      ffi.inputModel.onPointDownImage(
        PointerDownEvent(
          position: Offset(
            CanvasModel.leftToEdge + 300.9,
            CanvasModel.topToEdge + 200.9,
          ),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        ),
      );
      await pumpEventQueue();
      final scrolledClickY = (200.9 - ffi.canvasModel.y).round();
      expect(scrolledClickY - scrolledHoverY, 1);
      expect(binding.mouseEvents, hasLength(2));
      expect(binding.mouseEvents[0]['type'], '');
      expect(binding.mouseEvents[0]['x'], '301');
      expect(binding.mouseEvents[0]['y'], '$scrolledClickY');
      expect(binding.mouseEvents[1]['type'], 'down');
      expect(binding.mouseEvents[1]['buttons'], 'left');
    });
  });
}
