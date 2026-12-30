import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/android_remote_rail.dart';
import 'package:flutter_hbb/desklink/android_virtual_mouse_bar.dart';
import 'package:flutter_hbb/desklink/android_virtual_pc_keyboard.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/mobile/pages/remote_page.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

class _TestBinding extends Fake implements RustdeskImpl {
  @override
  Future<void> sessionSetSize({
    required sessionId,
    required int display,
    required int width,
    required int height,
    dynamic hint,
  }) async {}

  @override
  Future<void> sessionSendMouse({
    required sessionId,
    required String msg,
    dynamic hint,
  }) async {}

  @override
  Future<String?> sessionGetViewStyle({
    required sessionId,
    dynamic hint,
  }) async =>
      kRemoteViewStyleAdaptive;

  @override
  Future<String?> sessionGetScrollStyle({
    required sessionId,
    dynamic hint,
  }) async =>
      kRemoteScrollStyleAuto;

  @override
  Future<int?> sessionGetEdgeScrollEdgeThickness({
    required sessionId,
    dynamic hint,
  }) async =>
      100;
}

class _TestFFI extends Fake implements FFI {
  @override
  UuidValue sessionId = const Uuid().v4obj();

  @override
  String id = 'android-ime-cursor-test';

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

class _SpyDrawImageCall {
  final Offset offset;
  final Paint paint;
  const _SpyDrawImageCall(this.offset, this.paint);
}

class _SpyDrawCircleCall {
  final Offset center;
  final double radius;
  final Paint paint;
  const _SpyDrawCircleCall(this.center, this.radius, this.paint);
}

class _SpyCanvas extends Fake implements Canvas {
  final List<_SpyDrawImageCall> drawImageCalls = [];
  final List<_SpyDrawCircleCall> drawCircleCalls = [];

  @override
  void save() {}

  @override
  void scale(double sx, [double? sy]) {}

  @override
  void restore() {}

  @override
  void drawImage(ui.Image image, Offset offset, Paint paint) {
    drawImageCalls.add(_SpyDrawImageCall(offset, paint));
  }

  @override
  void drawCircle(Offset c, double radius, Paint paint) {
    drawCircleCalls.add(_SpyDrawCircleCall(c, radius, paint));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('computeAndroidImeFocusTargetY & CanvasModel.mobileFocusCanvasCursor',
      () {
    test('pushes canvas up to keep cursor 32dp above occluded bottom area', () {
      final targetY = computeAndroidImeFocusTargetY(
        cursorY: 750.0,
        canvasScale: 0.4, // cursorScreenY = 300 + 25 = 325
        currentCanvasY: 25.0,
        viewportHeight: 400.0,
        imeBottomOcclusion: 220.0, // safeLineY = 400 - 220 - 32 = 148
        clampedMinY: -170.0,
        clampedMaxY: 50.0,
      );
      expect(targetY, closeTo(-152.0, 1e-6));
      expect(750.0 * 0.4 + targetY, closeTo(148.0, 1e-6));
    });

    test('returns currentCanvasY unchanged when cursor is above safe line', () {
      final targetY = computeAndroidImeFocusTargetY(
        cursorY: 200.0,
        canvasScale: 0.4, // cursorScreenY = 80 + 25 = 105 <= 148
        currentCanvasY: 25.0,
        viewportHeight: 400.0,
        imeBottomOcclusion: 220.0,
        clampedMinY: -170.0,
        clampedMaxY: 50.0,
      );
      expect(targetY, closeTo(25.0, 1e-6));
    });

    test('clamps target Y to clampedMinY and clampedMaxY bounds', () {
      final bottomClamped = computeAndroidImeFocusTargetY(
        cursorY: 950.0,
        canvasScale: 0.4, // desired = 148 - 380 = -232
        currentCanvasY: 25.0,
        viewportHeight: 400.0,
        imeBottomOcclusion: 220.0,
        clampedMinY: -170.0,
        clampedMaxY: 50.0,
      );
      expect(bottomClamped, closeTo(-170.0, 1e-6));

      final topClamped = computeAndroidImeFocusTargetY(
        cursorY: 100.0,
        canvasScale: 0.4,
        currentCanvasY: 80.0,
        viewportHeight: 400.0,
        imeBottomOcclusion: 220.0,
        clampedMinY: -170.0,
        clampedMaxY: 50.0,
      );
      expect(topClamped, closeTo(50.0, 1e-6));
    });

    test('CanvasModel.mobileFocusCanvasCursor pans occluded Android cursor',
        () async {
      platformFFI.setBindingForTesting(_TestBinding());
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.add(
        Display()
          ..width = 1920
          ..height = 1080,
      );
      ffi.canvasModel.debugIsAndroid = true;
      ffi.canvasModel.debugIsMobile = true;
      ffi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(960, 432));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);
      ffi.canvasModel.updateSize();
      ffi.canvasModel.update(96.0, 0.0, 0.4); // scaledH = 432
      // Place cursor near bottom of remote desktop: y = 900 -> screenY = 360
      ffi.cursorModel.moveLocal(500.0 * 0.4 + 96.0, 900.0 * 0.4);

      ffi.canvasModel.updateAndroidPanOcclusion(imeBottomOcclusion: 220.0);
      ffi.canvasModel.mobileFocusCanvasCursor();

      // safeLineY = 432 - 220 - 32 = 180; targetY = 180 - 360 = -180
      expect(ffi.canvasModel.y, closeTo(-180.0, 1e-6));
    });
  });

  group('AndroidImeInputGuard', () {
    test('guards sentinel reset races with synchronous flag & generation', () {
      final guard = AndroidImeInputGuard();
      expect(guard.isResettingImeBuffer, isFalse);

      var sawFlagInside = false;
      final genDuring = guard.runBufferReset(() {
        sawFlagInside = guard.isResettingImeBuffer;
        return guard.resetGeneration;
      });
      expect(sawFlagInside, isTrue);
      expect(genDuring, 1);
      expect(guard.isResettingImeBuffer, isFalse);

      // Stale generation endBufferReset does not prematurely clear newer reset.
      final g1 = guard.beginBufferReset();
      final g2 = guard.beginBufferReset();
      expect(guard.isResettingImeBuffer, isTrue);
      guard.endBufferReset(g1);
      expect(guard.isResettingImeBuffer, isTrue);
      guard.endBufferReset(g2);
      expect(guard.isResettingImeBuffer, isFalse);
    });

    test('deduplicates Backspace and Enter within 40ms in both directions', () {
      var now = DateTime(2026, 1, 1, 12, 0, 0, 0);
      final guard = AndroidImeInputGuard(clock: () => now);

      // Direction 1: hardware onKeyEvent -> IME onChanged within 40ms.
      guard.recordHardwareKey('VK_BACK');
      now = now.add(const Duration(milliseconds: 25));
      expect(guard.shouldSuppressImeKey('VK_BACK'), isTrue);
      // Consumed once; another IME backspace immediately after is allowed.
      expect(guard.shouldSuppressImeKey('VK_BACK'), isFalse);

      // Outside 40ms window -> not suppressed.
      guard.recordHardwareKey('VK_RETURN');
      now = now.add(const Duration(milliseconds: 41));
      expect(guard.shouldSuppressImeKey('VK_RETURN'), isFalse);

      // Direction 2: IME onChanged -> hardware onKeyEvent within 40ms.
      guard.recordImeKey('VK_RETURN');
      now = now.add(const Duration(milliseconds: 40));
      expect(guard.shouldSuppressHardwareKey('VK_RETURN'), isTrue);
      expect(guard.shouldSuppressHardwareKey('VK_RETURN'), isFalse);

      guard.recordImeKey('VK_BACK');
      now = now.add(const Duration(milliseconds: 45));
      expect(guard.shouldSuppressHardwareKey('VK_BACK'), isFalse);
    });
  });

  group('CursorPaint minSize and halo', () {
    Future<void> pumpCursor(
      WidgetTester tester, {
      double? minSize,
      bool haloEnabled = false,
    }) async {
      platformFFI.setBindingForTesting(_TestBinding());
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      await tester.runAsync(() async {
        await ffi.cursorModel.updateCursorData(
          'test-cursor',
          4,
          10,
          32,
          32,
          Uint8List.fromList(List<int>.filled(32 * 32 * 4, 255)),
        );
      });
      ffi.cursorModel.id = 'test-cursor';
      ffi.cursorModel.updateCursorId(<String, dynamic>{});
      ffi.canvasModel.debugIsAndroid = true;
      ffi.canvasModel.debugIsMobile = true;
      ffi.canvasModel.update(40.0, 20.0, 0.25);
      ffi.cursorModel.moveLocal(100.0, 80.0);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<CursorModel>.value(value: ffi.cursorModel),
            ChangeNotifierProvider<CanvasModel>.value(value: ffi.canvasModel),
            ChangeNotifierProvider<FfiModel>.value(value: ffi.ffiModel),
          ],
          child: MaterialApp(
            home: SizedBox(
              width: 400,
              height: 300,
              child: CursorPaint(
                ffi.id,
                minSize: minSize,
                haloEnabled: haloEnabled,
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('honors configurable minSize (16 / 22 / 30) and draws halo',
        (tester) async {
      for (final size in const <double>[16.0, 22.0, 30.0]) {
        await pumpCursor(tester, minSize: size, haloEnabled: false);
        final paints =
            tester.widgetList<CustomPaint>(find.byType(CustomPaint)).toList();
        expect(paints.last.painter, isA<ImagePainter>());
        final imagePainter = paints.last.painter! as ImagePainter;
        expect(imagePainter.scale, closeTo(size / 32.0, 1e-6));
        expect(
          paints.where((p) => p.painter is AndroidCursorHaloPainter),
          isEmpty,
        );
      }

      await pumpCursor(tester, minSize: 22.0, haloEnabled: true);
      final paints =
          tester.widgetList<CustomPaint>(find.byType(CustomPaint)).toList();
      final haloPaints =
          paints.where((p) => p.painter is AndroidCursorHaloPainter).toList();
      expect(haloPaints, hasLength(1));
      final haloPainter = haloPaints.first.painter! as AndroidCursorHaloPainter;
      expect(haloPainter.scale, closeTo(22.0 / 32.0, 1e-6));
      expect(paints.last.painter, isA<ImagePainter>());
      expect(tester.takeException(), isNull);
    });
  });

  group('UU Remote Phase B visual & interaction regressions', () {
    testWidgets(
        '1. default uses pure-black right rail with zero white protruding pill',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  top: 0,
                  bottom: 0,
                  right: 0,
                  child: AndroidRemoteRail(
                    collapsed: false,
                    onCollapsedChanged: (_) {},
                    onOpenOperations: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final railContainer = tester.widget<Container>(
        find.byKey(AndroidRemoteRail.railContainerKey),
      );
      expect(railContainer.color, const Color(0xFF000000));
      expect(
        find.byKey(const ValueKey('android-remote-rail-edge-pill')),
        findsNothing,
      );
      expect(find.text('操作'), findsOneWidget);
      expect(find.text('键盘'), findsOneWidget);
      expect(find.text('显示桌面'), findsOneWidget);
      expect(find.text('展示所有\n窗口'), findsOneWidget);
    });

    testWidgets(
        '2. operations drawer home has 5 quick tiles, [A] card, 2-row Touch / 3-row Pointer + subpage, zero dp labels',
        (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mods = CodingModifierController();
      addTearDown(mods.dispose);
      var touchMode = true;
      var virtualMouseVisible = false;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: AndroidOperationsDrawer(
                deviceName: 'Dev-Workstation',
                modifierController: mods,
                touchMode: touchMode,
                virtualMouseBarVisible: virtualMouseVisible,
                onVirtualMouseBarVisibleChanged: (v) =>
                    setState(() => virtualMouseVisible = v),
                onSelectTouchMode: (v) => setState(() => touchMode = v),
                onClose: () {},
                onCollapseRail: () {},
                onSelectQuality: (_) {},
                onSelectViewStyle: (_) {},
                onToggleMetrics: () {},
                onToggleCanvasLocked: (_) {},
                onDisconnect: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 5 quick tiles + [A] standalone card
      for (final tile in const ['退出远控', '旋转屏幕', '声音', '仅观看', '锁定缩放']) {
        expect(find.text(tile), findsOneWidget);
      }
      expect(
        find.byKey(AndroidOperationsDrawer.shortcutCardKey),
        findsOneWidget,
      );

      // Touch mode: 2 rows (单指直触拖动画面 + 虚拟鼠标), no Pointer-only rows.
      expect(find.text('单指直触拖动画面'), findsOneWidget);
      expect(find.text('虚拟鼠标'), findsOneWidget);
      expect(find.text('指针灵敏度'), findsNothing);
      expect(
        find.byKey(AndroidOperationsDrawer.moreMouseKeyboardRowKey),
        findsNothing,
      );

      // Tapping 虚拟鼠标 in Touch mode MUST work (Bug 1).
      await tester.tap(find.text('虚拟鼠标'));
      await tester.pump();
      expect(virtualMouseVisible, isTrue);

      // Switch to 鼠标指针 tab: 3 rows + navigate to 更多键鼠设置 subpage.
      await tester.tap(find.text('鼠标指针'));
      await tester.pumpAndSettle();
      expect(find.text('虚拟鼠标'), findsOneWidget);
      expect(find.text('指针灵敏度'), findsOneWidget);
      expect(
        find.byKey(AndroidOperationsDrawer.moreMouseKeyboardRowKey),
        findsOneWidget,
      );
      for (final forbidden in const ['16dp', '22dp', '30dp']) {
        expect(find.textContaining(forbidden), findsNothing);
      }

      await tester.ensureVisible(
        find.byKey(AndroidOperationsDrawer.moreMouseKeyboardRowKey),
      );
      await tester.tap(
        find.byKey(AndroidOperationsDrawer.moreMouseKeyboardRowKey),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(AndroidOperationsDrawer.subpageTitleKey),
        findsOneWidget,
      );
      for (final forbidden in const ['16dp', '22dp', '30dp']) {
        expect(find.textContaining(forbidden), findsNothing);
      }
    });

    testWidgets(
        '3. virtual mouse renders in both Touch & Pointer modes, avoids rail, and honors invertScroll',
        (tester) async {
      final scrollDeltas = <int>[];
      var invertScroll = false;

      Widget buildMouseBar(bool invert) {
        return MaterialApp(
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                AndroidVirtualMouseBar(
                  onSendMouse: (_, __) {},
                  onScroll: scrollDeltas.add,
                  invertScroll: invert,
                  rightEdgeAvoidance: kAndroidRemoteRailWidth,
                  initialPosition: const Offset(500, 100),
                ),
              ],
            ),
          ),
        );
      }

      tester.view.physicalSize = const Size(480, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(buildMouseBar(invertScroll));
      await tester.pumpAndSettle();

      final barRect =
          tester.getRect(find.byKey(AndroidVirtualMouseBar.barKey));
      expect(
        barRect.right,
        lessThanOrEqualTo(480.0 - kAndroidRemoteRailWidth),
      );

      // Drag scroll strip down with invertScroll = false -> positive delta.
      final stripCenter =
          tester.getCenter(find.byKey(AndroidVirtualMouseBar.scrollStripKey));
      final g1 = await tester.startGesture(stripCenter, pointer: 101);
      await g1.moveBy(const Offset(0, 32));
      await g1.up();
      await tester.pump();
      expect(scrollDeltas, isNotEmpty);
      expect(scrollDeltas.first, greaterThan(0));

      // Rebuild with invertScroll = true -> negative delta (Bug 2).
      scrollDeltas.clear();
      invertScroll = true;
      await tester.pumpWidget(buildMouseBar(invertScroll));
      await tester.pumpAndSettle();

      final g2 = await tester.startGesture(stripCenter, pointer: 102);
      await g2.moveBy(const Offset(0, 32));
      await g2.up();
      await tester.pump();
      expect(scrollDeltas, isNotEmpty);
      expect(scrollDeltas.first, lessThan(0));
    });

    testWidgets(
        '4. PC virtual keyboard hides right rail and its height feeds imeBottomOcclusion for auto-pan & restore',
        (tester) async {
      platformFFI.setBindingForTesting(_TestBinding());
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.add(
        Display()
          ..width = 1920
          ..height = 1080,
      );
      ffi.canvasModel.debugIsAndroid = true;
      ffi.canvasModel.debugIsMobile = true;
      ffi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(960, 432));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);
      ffi.canvasModel.updateSize();
      ffi.canvasModel.update(96.0, 0.0, 0.4); // scaledH = 432
      // Cursor near bottom input box: y = 950 -> screenY = 380.
      ffi.cursorModel.moveLocal(500.0 * 0.4 + 96.0, 950.0 * 0.4);

      expect(
        resolveAndroidBottomOcclusion(
          systemImeVisible: false,
          systemImeInset: 0.0,
          promptSheetOpen: false,
          pcKeyboardVisible: true,
          pcKeyboardHeight: 190.0,
        ),
        190.0,
      );
      expect(
        resolveAndroidBottomOcclusion(
          systemImeVisible: true,
          systemImeInset: 240.0,
          promptSheetOpen: false,
          pcKeyboardVisible: false,
          pcKeyboardHeight: 0.0,
        ),
        240.0 + kAndroidKeyboardAccessoryHeight,
      );

      tester.view.physicalSize = const Size(960, 432);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      var pcKeyboardVisible = false;
      var pcKeyboardHeight = 0.0;
      double? savedPreY;

      void syncOcclusion() {
        final occlusion = resolveAndroidBottomOcclusion(
          systemImeVisible: false,
          systemImeInset: 0.0,
          promptSheetOpen: false,
          pcKeyboardVisible: pcKeyboardVisible,
          pcKeyboardHeight: pcKeyboardHeight,
        );
        final railOcclusion =
            !pcKeyboardVisible ? kAndroidRemoteRailWidth : 0.0;
        if (occlusion > 0 && savedPreY == null) {
          savedPreY = ffi.canvasModel.y;
        }
        ffi.canvasModel.updateAndroidPanOcclusion(
          imeBottomOcclusion: occlusion,
          rightRailOcclusion: railOcclusion,
        );
        if (occlusion > 0) {
          final targetY = ffi.canvasModel.computeAndroidImeTargetY(
            imeBottomOcclusion: occlusion,
          );
          if (targetY != null) {
            ffi.canvasModel.setAndroidImeFocusY(targetY);
          }
        } else if (savedPreY != null && !pcKeyboardVisible) {
          ffi.canvasModel.setAndroidImeFocusY(savedPreY!);
          savedPreY = null;
        }
      }

      late StateSetter outerSetState;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              outerSetState = setState;
              return Scaffold(
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (pcKeyboardVisible)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: AndroidVirtualPcKeyboard(
                          onDispatchKey: ({
                            required String name,
                            required bool down,
                            required bool press,
                            required bool alt,
                            required bool ctrl,
                            required bool shift,
                            required bool command,
                          }) {},
                          onHeightChanged: (h) {
                            pcKeyboardHeight = h;
                            syncOcclusion();
                          },
                          onClose: () {
                            setState(() {
                              pcKeyboardVisible = false;
                              pcKeyboardHeight = 0.0;
                            });
                            syncOcclusion();
                          },
                        ),
                      ),
                    if (!pcKeyboardVisible)
                      Positioned(
                        top: 0,
                        bottom: 0,
                        right: 0,
                        child: AndroidRemoteRail(
                          collapsed: false,
                          onCollapsedChanged: (_) {},
                          onOpenOperations: () {},
                          onToggleKeyboard: () {
                            setState(() => pcKeyboardVisible = true);
                          },
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(AndroidRemoteRail.railContainerKey), findsOneWidget);
      expect(ffi.canvasModel.y, closeTo(0.0, 1e-6));

      // Open PC virtual keyboard -> rail disappears, occlusion pans canvas up.
      outerSetState(() => pcKeyboardVisible = true);
      await tester.pumpAndSettle();

      expect(find.byKey(AndroidRemoteRail.railContainerKey), findsNothing);
      expect(find.byKey(AndroidVirtualPcKeyboard.rootKey), findsOneWidget);
      expect(pcKeyboardHeight, greaterThan(100.0));
      expect(ffi.canvasModel.y, lessThan(-100.0));
      // Cursor remains above keyboard + 32dp clearance.
      expect(
        950.0 * 0.4 + ffi.canvasModel.y,
        lessThanOrEqualTo(432.0 - pcKeyboardHeight - 32.0 + 1e-4),
      );

      // User can still finger-drag down to view original bottom/top area while open.
      final pannedY = ffi.canvasModel.y;
      ffi.canvasModel.panBy(0.0, 40.0);
      expect(ffi.canvasModel.y, closeTo(pannedY + 40.0, 1e-4));

      // Close PC virtual keyboard -> rail returns & canvas restores to pre-open Y.
      await tester.tap(find.byKey(AndroidVirtualPcKeyboard.closeKey));
      await tester.pumpAndSettle();

      expect(find.byKey(AndroidRemoteRail.railContainerKey), findsOneWidget);
      expect(find.byKey(AndroidVirtualPcKeyboard.rootKey), findsNothing);
      expect(pcKeyboardHeight, 0.0);
      expect(ffi.canvasModel.y, closeTo(0.0, 1e-4));
    });

    test(
        '5. cursor halo defaults to false, draws crisp 1px shadow without blur blob, and tap ripple <= 14dp stroke only',
        () async {
      expect(defaultAndroidCursorHaloEnabled, isFalse);

      // Verify AndroidCursorHaloPainter draws single 1px shadow with FilterQuality.none.
      final recorder = ui.PictureRecorder();
      final imgCanvas = Canvas(recorder);
      imgCanvas.drawRect(
        const Rect.fromLTWH(0, 0, 16, 16),
        Paint()..color = Colors.white,
      );
      final picture = recorder.endRecording();
      final testImage = await picture.toImage(16, 16);
      addTearDown(testImage.dispose);
      picture.dispose();

      final spyHaloCanvas = _SpyCanvas();
      AndroidCursorHaloPainter(
        image: testImage,
        x: 10.0,
        y: 20.0,
        scale: 1.0,
      ).paint(spyHaloCanvas, const Size(100, 100));
      expect(spyHaloCanvas.drawImageCalls, hasLength(1));
      expect(spyHaloCanvas.drawImageCalls.single.offset, const Offset(11.0, 21.0));
      expect(
        spyHaloCanvas.drawImageCalls.single.paint.filterQuality,
        FilterQuality.none,
      );

      // Verify AndroidPointerFeedbackPainter tap ripple <= 14dp stroke only, no fill.
      final spyTapCanvas = _SpyCanvas();
      const AndroidPointerFeedbackPainter(
        ripplePos: Offset(50, 50),
        rippleT: 1.0,
        longPressHaloPos: null,
        touchProgressPos: null,
        touchProgress: 0.0,
      ).paint(spyTapCanvas, const Size(200, 200));
      expect(spyTapCanvas.drawCircleCalls, hasLength(1));
      expect(spyTapCanvas.drawCircleCalls.single.radius, lessThanOrEqualTo(14.0));
      expect(
        spyTapCanvas.drawCircleCalls.single.paint.style,
        PaintingStyle.stroke,
      );

      // Verify long-press feedback draws 14dp ring with no radial shader glow.
      final spyLongPressCanvas = _SpyCanvas();
      const AndroidPointerFeedbackPainter(
        ripplePos: null,
        rippleT: 0.0,
        longPressHaloPos: Offset(50, 50),
        touchProgressPos: null,
        touchProgress: 0.0,
      ).paint(spyLongPressCanvas, const Size(200, 200));
      expect(spyLongPressCanvas.drawCircleCalls, hasLength(1));
      expect(spyLongPressCanvas.drawCircleCalls.single.radius, 14.0);
      expect(spyLongPressCanvas.drawCircleCalls.single.paint.shader, isNull);
    });
  });

  group('Android soft keyboard sentinel & hidden host regression', () {
    testWidgets(
        'buildHiddenSoftKeyboardPositioned stays 0x0 inside StackFit.expand, stays transparent/non-blocking, and can focus',
        (tester) async {
      final focusNode = FocusNode();
      final controller = TextEditingController(text: androidImeInitText);
      addTearDown(() {
        controller.dispose();
        focusNode.dispose();
      });
      var buttonTaps = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                Center(
                  child: ElevatedButton(
                    onPressed: () => buttonTaps++,
                    child: const Text('CanvasButton'),
                  ),
                ),
                buildHiddenSoftKeyboardPositioned(
                  visible: true,
                  focusNode: focusNode,
                  controller: controller,
                  onKeyEvent: (_, __) => KeyEventResult.ignored,
                  onChanged: (_) {},
                ),
              ],
            ),
          ),
        ),
      );

      final textFieldFinder = find.byType(TextFormField);
      expect(textFieldFinder, findsOneWidget);
      expect(tester.getSize(textFieldFinder), Size.zero);

      final opacity = tester.widget<Opacity>(
        find.ancestor(of: textFieldFinder, matching: find.byType(Opacity)).first,
      );
      expect(opacity.opacity, 0.0);
      expect(
        find.ancestor(
          of: textFieldFinder,
          matching: find.byType(IgnorePointer),
        ),
        findsWidgets,
      );

      await tester.tap(find.text('CanvasButton'));
      await tester.pump();
      expect(buttonTaps, 1);

      focusNode.requestFocus();
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    });

    test(
        'androidImeInitText uses invisible zero-width sentinel and handles edge cases without leaking 1s or U+200B',
        () {
      expect(androidImeInitText.contains('1'), isFalse);
      expect(androidImeInitText.length, 128);
      expect(
        androidImeInitText.runes.every(
          (r) => r == kAndroidImeSentinelChar.codeUnitAt(0),
        ),
        isTrue,
      );

      // Single backspace deleting a sentinel emits 1 backspace without reset.
      final singleBackspace = computeNonIOSSoftKeyboardDiff(
        oldValue: androidImeInitText,
        newValue: kAndroidImeSentinelChar * 127,
      );
      expect(singleBackspace, isNotNull);
      expect(singleBackspace!.backspaceCount, 1);
      expect(singleBackspace.insertedText, isEmpty);
      expect(singleBackspace.resetBuffer, isFalse);

      // Low watermark (< 32) triggers resetBuffer back to androidImeInitText.
      final lowWatermark = computeNonIOSSoftKeyboardDiff(
        oldValue: kAndroidImeSentinelChar * 32,
        newValue: kAndroidImeSentinelChar * 31,
      );
      expect(lowWatermark, isNotNull);
      expect(lowWatermark!.backspaceCount, 1);
      expect(lowWatermark.insertedText, isEmpty);
      expect(lowWatermark.resetBuffer, isTrue);
      expect(lowWatermark.nextValue, androidImeInitText);

      // Clearing all 128 sentinels at once emits 0 backspaces and refills buffer.
      final bulkClear = computeNonIOSSoftKeyboardDiff(
        oldValue: androidImeInitText,
        newValue: '',
      );
      expect(bulkClear, isNotNull);
      expect(bulkClear!.backspaceCount, 0);
      expect(bulkClear.insertedText, isEmpty);
      expect(bulkClear.resetBuffer, isTrue);
      expect(bulkClear.nextValue, androidImeInitText);

      // Deleting the last remaining sentinel emits 1 backspace and resets buffer.
      final lastSentinel = computeNonIOSSoftKeyboardDiff(
        oldValue: kAndroidImeSentinelChar,
        newValue: '',
      );
      expect(lastSentinel, isNotNull);
      expect(lastSentinel!.backspaceCount, 1);
      expect(lastSentinel.insertedText, isEmpty);
      expect(lastSentinel.resetBuffer, isTrue);
      expect(lastSentinel.nextValue, androidImeInitText);

      // Async reset race does not leak sentinel characters or send bogus backspaces.
      final asyncRace = computeNonIOSSoftKeyboardDiff(
        oldValue: 'hello',
        newValue: '${androidImeInitText}a',
      );
      expect(asyncRace, isNotNull);
      expect(asyncRace!.backspaceCount, 0);
      expect(asyncRace.insertedText, 'a');
      expect(asyncRace.insertedText.contains(kAndroidImeSentinelChar), isFalse);

      // Typing normal '1' and '1111' does not conflict with sentinel.
      final typeOne = computeNonIOSSoftKeyboardDiff(
        oldValue: androidImeInitText,
        newValue: '${androidImeInitText}1',
      );
      expect(typeOne, isNotNull);
      expect(typeOne!.backspaceCount, 0);
      expect(typeOne.insertedText, '1');
      expect(typeOne.resetBuffer, isFalse);

      final typeFourOnes = computeNonIOSSoftKeyboardDiff(
        oldValue: '${androidImeInitText}111',
        newValue: '${androidImeInitText}1111',
      );
      expect(typeFourOnes, isNotNull);
      expect(typeFourOnes!.backspaceCount, 0);
      expect(typeFourOnes.insertedText, '1');
      expect(typeFourOnes.resetBuffer, isFalse);

      // IME whole-buffer replacement emits inserted text, 0 backspaces, and resets buffer.
      final wholeReplace = computeNonIOSSoftKeyboardDiff(
        oldValue: androidImeInitText,
        newValue: '你好',
      );
      expect(wholeReplace, isNotNull);
      expect(wholeReplace!.backspaceCount, 0);
      expect(wholeReplace.insertedText, '你好');
      expect(wholeReplace.resetBuffer, isTrue);
      expect(wholeReplace.nextValue, androidImeInitText);
    });
  });
}
