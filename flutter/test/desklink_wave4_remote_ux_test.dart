import 'dart:async' show Timer;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/desklink/desklink_control_center.dart';
import 'package:flutter_hbb/desklink/desklink_display_fit.dart';
import 'package:flutter_hbb/desklink/desklink_remote_session_bar.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desklink/session_metrics_hud.dart';
import 'package:flutter_hbb/desktop/pages/remote_tab_page.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/mobile/pages/remote_page.dart'
    show
        AndroidGestureHintCapsule,
        buildAndroidSupportedResolutions,
        resolveAndroidCurrentResolution,
        resolveAndroidFitLocalResolution,
        resolveAndroidGestureHintText,
        resolveAndroidOriginalResolution;
import 'package:flutter_hbb/models/file_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-0000-0000-000000000042');

class _Wave4FakeBinding extends Fake implements RustdeskImpl {
  @override
  Future<String?> sessionGetOption({
    required UuidValue sessionId,
    required String arg,
    dynamic hint,
  }) async =>
      '60';
}

class _Wave4FakeFFI implements FFI {
  @override
  UuidValue get sessionId => _testSessionId;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Wave 4A DeskLinkControlCenterPanel', () {
    test('isPointInHoverSafeTriangle validates diagonal aim vs vertical move',
        () {
      const subRect = Rect.fromLTWH(600, 120, 220, 260);
      const apexLeft = Offset(860, 150);

      // Diagonal cursor travel toward left-cascading submenu stays inside triangle.
      expect(
        DeskLinkControlCenterPanel.isPointInHoverSafeTriangle(
          point: const Offset(840, 190),
          apex: apexLeft,
          submenuRect: subRect,
          submenuOnRight: false,
        ),
        isTrue,
      );
      expect(
        DeskLinkControlCenterPanel.isPointInHoverSafeTriangle(
          point: const Offset(825, 290),
          apex: apexLeft,
          submenuRect: subRect,
          submenuOnRight: false,
        ),
        isTrue,
      );

      // Straight vertical downward move (no horizontal progress toward submenu) returns false.
      expect(
        DeskLinkControlCenterPanel.isPointInHoverSafeTriangle(
          point: const Offset(860, 200),
          apex: apexLeft,
          submenuRect: subRect,
          submenuOnRight: false,
        ),
        isFalse,
      );

      // Point far below triangle returns false.
      expect(
        DeskLinkControlCenterPanel.isPointInHoverSafeTriangle(
          point: const Offset(840, 480),
          apex: apexLeft,
          submenuRect: subRect,
          submenuOnRight: false,
        ),
        isFalse,
      );

      // Right-cascading submenu geometry works symmetrically.
      const rightSubRect = Rect.fromLTWH(280, 100, 220, 260);
      const apexRight = Offset(240, 140);
      expect(
        DeskLinkControlCenterPanel.isPointInHoverSafeTriangle(
          point: const Offset(265, 220),
          apex: apexRight,
          submenuRect: rightSubRect,
          submenuOnRight: true,
        ),
        isTrue,
      );
      expect(
        DeskLinkControlCenterPanel.isPointInHoverSafeTriangle(
          point: const Offset(240, 220),
          apex: apexRight,
          submenuRect: rightSubRect,
          submenuOnRight: true,
        ),
        isFalse,
      );
    });

    testWidgets(
        'keeps submenu open during diagonal hover travel, animates switch in 140ms, and highlights checkmark on tap',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var quality = kRemoteImageQualityBalanced;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return Stack(
                  children: [
                    Positioned(
                      top: 44,
                      right: 12,
                      child: DeskLinkControlCenterPanel(
                        deviceName: '研发工作站',
                        imageQuality: quality,
                        onSelectQuality: (q) => setState(() => quality = q),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(20, 20));
      await tester.pump();

      // Hover 画质 row -> opens quality submenu.
      final qualityCenter = tester.getCenter(find.text('画质'));
      await mouse.moveTo(qualityCenter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(
        find.byKey(const ValueKey('desklink-cc-submenu-quality')),
        findsOneWidget,
      );

      // Diagonal move across 窗口 row toward quality submenu stays inside Safe Triangle
      // for <180ms grace without closing quality submenu.
      final windowBox = tester.getRect(find.text('窗口'));
      final diagonalPoint = Offset(qualityCenter.dx - 24, windowBox.center.dy);
      await mouse.moveTo(diagonalPoint);
      await tester.pump(const Duration(milliseconds: 80));
      expect(
        find.byKey(const ValueKey('desklink-cc-submenu-quality')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('desklink-cc-submenu-window')),
        findsNothing,
      );

      // Moving directly into quality submenu cancels grace timer and keeps it open.
      final subQualityRect =
          tester.getRect(find.byKey(const ValueKey('desklink-cc-submenu-quality')));
      await mouse.moveTo(subQualityRect.center);
      await tester.pump(const Duration(milliseconds: 220));
      expect(
        find.byKey(const ValueKey('desklink-cc-submenu-quality')),
        findsOneWidget,
      );

      // Tap 原画（高画质）-> instant checkmark highlight feedback.
      await tester.tap(find.text('原画（高画质）'));
      await tester.pump();
      expect(quality, kRemoteImageQualityBest);
      expect(find.byIcon(Icons.check_rounded), findsWidgets);

      // Tap 窗口 -> 140ms fade+slide transition opens window submenu cleanly.
      await tester.tap(find.text('窗口'));
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        find.byKey(const ValueKey('desklink-cc-submenu-window')),
        findsOneWidget,
      );
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets(
        'renders proportional multi-display layout preview with custom displayBounds and grid fallback',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var currentDisplay = 0;

      // 1) Custom displayBounds: monitor 1 (1920x1080) on left, monitor 2 (3840x2160) on right.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return Stack(
                  children: [
                    Positioned(
                      top: 44,
                      right: 12,
                      child: DeskLinkControlCenterPanel(
                        displayCount: 2,
                        currentDisplay: currentDisplay,
                        displayLabels: const [
                          '显示器 1 (1920×1080)',
                          '显示器 2 (3840×2160)',
                        ],
                        displayBounds: const [
                          Rect.fromLTWH(0, 0, 1920, 1080),
                          Rect.fromLTWH(1920, 0, 3840, 2160),
                        ],
                        onSelectDisplay: (idx) =>
                            setState(() => currentDisplay = idx),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('显示器 1'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('desklink-cc-display-layout-preview')),
        findsOneWidget,
      );
      final box0Finder =
          find.byKey(const ValueKey('desklink-cc-display-preview-box-0'));
      final box1Finder =
          find.byKey(const ValueKey('desklink-cc-display-preview-box-1'));
      expect(box0Finder, findsOneWidget);
      expect(box1Finder, findsOneWidget);

      final rect0 = tester.getRect(box0Finder);
      final rect1 = tester.getRect(box1Finder);
      expect(rect1.width, greaterThan(rect0.width * 1.5));
      expect(rect1.left, greaterThan(rect0.right - 1.0));

      // Tapping preview box 2 switches display to index 1.
      await tester.tap(box1Finder);
      await tester.pumpAndSettle();
      expect(currentDisplay, 1);

      // 2) Graceful grid fallback when displayBounds is omitted.
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  top: 44,
                  right: 12,
                  child: DeskLinkControlCenterPanel(
                    displayCount: 2,
                    currentDisplay: 0,
                    displayLabels: [
                      '显示器 1 (1920×1080)',
                      '显示器 2 (2560×1440)',
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('显示器 1'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('desklink-cc-display-layout-preview')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('desklink-cc-display-preview-box-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('desklink-cc-display-preview-box-1')),
        findsOneWidget,
      );
    });
  });

  group('Wave 4A DeskLinkRemoteSessionBar', () {
    testWidgets(
        'renders semantic link dot colors, tabular latency & duration, and 0 BackdropFilter',
        (tester) async {
      tester.view.physicalSize = const Size(1100, 480);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Future<Color> pumpAndReadDotColor(
        DeskLinkConnectionMode mode, {
        required int latencyMs,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
            home: Scaffold(
              body: DeskLinkRemoteSessionBar(
                deviceName: '桌面工作站',
                isConnected: true,
                connectedDuration: const Duration(minutes: 1, seconds: 5),
                connectionMode: mode,
                latencyMs: latencyMs,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.text('${latencyMs}ms'), findsOneWidget);
        expect(find.text('00:01:05'), findsOneWidget);

        final latencyText = tester.widget<Text>(find.text('${latencyMs}ms'));
        expect(
          latencyText.style?.fontFeatures,
          contains(const FontFeature.tabularFigures()),
        );
        final durationText = tester.widget<Text>(find.text('00:01:05'));
        expect(
          durationText.style?.fontFeatures,
          contains(const FontFeature.tabularFigures()),
        );

        final dotContainer = tester.widget<Container>(
          find.byKey(const ValueKey('desklink-session-link-dot')),
        );
        final dec = dotContainer.decoration! as BoxDecoration;
        return dec.color!;
      }

      expect(
        await pumpAndReadDotColor(DeskLinkConnectionMode.direct, latencyMs: 12),
        DeskLinkTheme.onlineColor,
      );
      expect(
        await pumpAndReadDotColor(
          DeskLinkConnectionMode.tailscale,
          latencyMs: 28,
        ),
        DeskLinkTheme.darkAccent,
      );
      expect(
        await pumpAndReadDotColor(DeskLinkConnectionMode.relay, latencyMs: 84),
        DeskLinkTheme.warningColor,
      );
    });

    testWidgets(
        'supports opt-in autoHide collapse to 32x4px pill, 200ms slide-out on tap/hover, and pin toggle',
        (tester) async {
      tester.view.physicalSize = const Size(1100, 480);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      bool? lastPinValue;
      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: Scaffold(
            body: Column(
              children: [
                DeskLinkRemoteSessionBar(
                  deviceName: '桌面工作站',
                  isConnected: true,
                  connectedDuration: const Duration(seconds: 30),
                  connectionMode: DeskLinkConnectionMode.direct,
                  autoHide: true,
                  autoHideDelay: const Duration(milliseconds: 500),
                  onTogglePin: (pinned) => lastPinValue = pinned,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        tester.getSize(find.byType(DeskLinkRemoteSessionBar)).height,
        kDeskLinkRemoteBarHeight,
      );
      expect(
        find.byKey(const ValueKey('desklink-session-bar-pin-toggle')),
        findsOneWidget,
      );

      // Collapses after autoHideDelay to top-center 32x4px pill.
      await tester.pump(const Duration(milliseconds: 550));
      await tester.pump(const Duration(milliseconds: 220));

      final collapsedPillFinder =
          find.byKey(const ValueKey('desklink-session-bar-collapsed-pill'));
      expect(collapsedPillFinder, findsOneWidget);
      expect(tester.getSize(collapsedPillFinder), const Size(32.0, 4.0));
      expect(
        tester
            .widget<IgnorePointer>(
              find.byKey(const ValueKey('desklink-session-bar-pointer-guard')),
            )
            .ignoring,
        isTrue,
      );

      // Tapping top sensor reveals bar over 200ms without layout overflow.
      await tester.tap(
        find.byKey(const ValueKey('desklink-session-bar-top-sensor')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 210));
      expect(
        tester.getSize(find.byType(DeskLinkRemoteSessionBar)).height,
        kDeskLinkRemoteBarHeight,
      );
      expect(
        tester
            .widget<IgnorePointer>(
              find.byKey(const ValueKey('desklink-session-bar-pointer-guard')),
            )
            .ignoring,
        isFalse,
      );

      // Tapping pin toggle pins bar open so autoHideDelay no longer hides it.
      await tester.tap(
        find.byKey(const ValueKey('desklink-session-bar-pin-toggle')),
      );
      await tester.pump();
      expect(lastPinValue, isTrue);

      await tester.pump(const Duration(milliseconds: 700));
      expect(
        find.byKey(const ValueKey('desklink-session-bar-collapsed-pill')),
        findsNothing,
      );
      expect(
        tester.getSize(find.byType(DeskLinkRemoteSessionBar)).height,
        kDeskLinkRemoteBarHeight,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('Wave 4A SessionMetricsHud & CodingToolbar', () {
    testWidgets(
        'toggles expanded diagnostic card when onToggleExpanded is provided while default compact HUD stays click-through with 3-tier colors',
        (tester) async {
      platformFFI.setBindingForTesting(_Wave4FakeBinding());
      final ffi = _Wave4FakeFFI();
      ffi.ffiModel.setConnectionType('peer1', true, true, 'UDP');
      ffi.qualityMonitorModel.updateQualityStatus({
        'fps': '{"0":60}',
        'speed': '300',
        'delay': '24',
        'frame_interval_p95_ms': 18,
        'video_width': '2560',
        'video_height': '1440',
        'loss_rate': 0.5,
        'decoder_impl': '硬解 (VRAM)',
        'codec_format': 'H265',
      });

      var expanded = false;
      var canvasTapCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => canvasTapCount++,
                      child: const SizedBox.expand(),
                    ),
                    Positioned(
                      right: 12,
                      bottom: 12,
                      child: SessionMetricsHud(
                        qualityMonitorModel: ffi.qualityMonitorModel,
                        ffiModel: ffi.ffiModel,
                        connectedAt: DateTime.now(),
                        expanded: expanded,
                        onToggleExpanded: (next) =>
                            setState(() => expanded = next),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();

      // Healthy tier (<50ms RTT, 0.5% loss) uses green DeskLinkTheme.onlineColor.
      expect(
        tester.widget<Text>(find.text('24 ms')).style?.color,
        DeskLinkTheme.onlineColor,
      );
      expect(
        tester.widget<Text>(find.text('0.5% drop')).style?.color,
        DeskLinkTheme.onlineColor,
      );

      // Expand into diagnostic card.
      await tester.tap(find.byKey(const ValueKey('desklink-hud-expand-toggle')));
      await tester.pump();
      expect(expanded, isTrue);
      expect(
        find.byKey(const ValueKey('desklink-hud-diagnostic-card')),
        findsOneWidget,
      );
      ffi.qualityMonitorModel.updateQualityStatus({
        'speed': '300',
        'auto_fps': '45',
        'capture_us': '7300',
        'encode_us': '12300',
        'decode_us': '4100',
        'submit_us': '500',
        'frame_gap_ms': '317',
      });
      await tester.pump();
      expect(find.text('45 fps'), findsOneWidget);
      expect(find.text('7.3 / 12.3 ms'), findsOneWidget);
      expect(find.text('4.1 / 0.5 ms'), findsOneWidget);
      expect(find.text('317 ms'), findsOneWidget);
      ffi.qualityMonitorModel.updateQualityStatus({'speed': '0', 'fps': '{}'});
      await tester.pump();
      expect(find.text('317 ms'), findsNothing);
      expect(find.text('实时链路诊断 · UDP 直连'), findsOneWidget);
      expect(find.text('硬解 (VRAM)'), findsOneWidget);

      // Amber and Red tiers update inside diagnostic card cleanly.
      ffi.qualityMonitorModel.updateQualityStatus({
        'delay': '85',
        'loss_rate': 4.5,
      });
      await tester.pump();
      expect(
        tester.widget<Text>(find.text('85 ms')).style?.color,
        const Color(0xFFF59E0B),
      );
      expect(
        tester.widget<Text>(find.text('4.5%')).style?.color,
        const Color(0xFFF59E0B),
      );

      ffi.qualityMonitorModel.updateQualityStatus({
        'delay': '180',
        'loss_rate': 12.0,
      });
      await tester.pump();
      expect(
        tester.widget<Text>(find.text('180 ms')).style?.color,
        const Color(0xFFFF5A5F),
      );
      expect(
        tester.widget<Text>(find.text('12.0%')).style?.color,
        const Color(0xFFFF5A5F),
      );

      // Default compact HUD (onToggleExpanded == null) stays 100% click-through.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => canvasTapCount++,
                  child: const SizedBox.expand(),
                ),
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: SessionMetricsHud(
                    qualityMonitorModel: ffi.qualityMonitorModel,
                    ffiModel: ffi.ffiModel,
                    connectedAt: DateTime.now(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tapAt(tester.getCenter(find.byType(SessionMetricsHud)));
      await tester.pump();
      expect(canvasTapCount, 1);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('CodingToolbar renders neutral matte surface with 0 BackdropFilter',
        (tester) async {
      final mods = CodingModifierController();
      addTearDown(mods.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned.fill(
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
                    onToggleMetrics: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsNothing);
    });
  });

  group('Wave 4A RemoteTabPage UX pills & weak-network helper', () {
    test('isWeakNetworkSample ignores frame stalls without high RTT or loss',
        () {
      expect(
        ConnectionTabPage.isWeakNetworkSample(
          const SessionMetricsSnapshot(lossRate: 3.5, fps: '30'),
        ),
        isTrue,
      );
      expect(
        ConnectionTabPage.isWeakNetworkSample(
          const SessionMetricsSnapshot(
            lossRate: 0.2,
            fps: '20',
            targetFps: 60,
            frameIntervalP95Ms: 85,
          ),
        ),
        isFalse,
      );
      // Idle 0..1 fps desktop must not trigger false weak-network alert.
      expect(
        ConnectionTabPage.isWeakNetworkSample(
          const SessionMetricsSnapshot(
            lossRate: 0.0,
            fps: '0',
            targetFps: 60,
            frameIntervalP95Ms: 120,
          ),
        ),
        isFalse,
      );
      expect(
        ConnectionTabPage.isWeakNetworkSample(
          const SessionMetricsSnapshot(
            lossRate: 0.5,
            fps: '60',
            targetFps: 60,
            frameIntervalP95Ms: 20,
          ),
        ),
        isFalse,
      );
    });

    testWidgets(
        'renders DeskLinkSwitchStatusCapsule, DeskLinkDropCanvasOverlay, DeskLinkDropTransferPill, and DeskLinkWeakNetworkPill without BackdropFilter or stealing focus',
        (tester) async {
      final canvasFocusNode = FocusNode();
      addTearDown(canvasFocusNode.dispose);

      var cancelled = false;
      var switchedSmooth = false;
      var dismissed = false;

      final job = JobProgress()
        ..id = 1
        ..type = JobType.transfer
        ..state = JobState.inProgress
        ..fileName = 'release.zip'
        ..totalSize = 1000
        ..finishedSize = 420
        ..speed = 204800.0;

      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                Focus(
                  focusNode: canvasFocusNode,
                  autofocus: true,
                  child: const SizedBox.expand(),
                ),
                const Positioned.fill(
                  child: DeskLinkDropCanvasOverlay(),
                ),
                const Positioned(
                  top: 16,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: DeskLinkSwitchStatusCapsule(
                      key: ValueKey('desklink-switch-status-capsule'),
                      label: '正在切换至 显示器 2…',
                    ),
                  ),
                ),
                Positioned(
                  bottom: 68,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: DeskLinkDropTransferPill(
                      jobs: [job],
                      onCancel: () => cancelled = true,
                    ),
                  ),
                ),
                Positioned(
                  left: 16,
                  bottom: 16,
                  child: DeskLinkWeakNetworkPill(
                    onSwitchSmooth: () => switchedSmooth = true,
                    onDismiss: () => dismissed = true,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BackdropFilter), findsNothing);
      expect(
        find.byKey(const ValueKey('desklink-switch-status-capsule')),
        findsOneWidget,
      );
      expect(find.text('正在切换至 显示器 2…'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('desklink-drop-canvas-overlay')),
        findsOneWidget,
      );
      expect(find.text('释放鼠标即可发送至远程主机'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('desklink-drop-transfer-pill')),
        findsOneWidget,
      );
      expect(find.text('release.zip'), findsOneWidget);
      expect(find.textContaining('42%'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('desklink-drop-transfer-cancel')),
      );
      await tester.pump();
      expect(cancelled, isTrue);

      expect(canvasFocusNode.hasPrimaryFocus, isTrue);
      await tester.tap(
        find.byKey(const ValueKey('desklink-weak-network-switch-btn')),
      );
      await tester.pump();
      expect(switchedSmooth, isTrue);
      expect(canvasFocusNode.hasPrimaryFocus, isTrue);

      await tester.tap(
        find.byKey(const ValueKey('desklink-weak-network-dismiss')),
      );
      await tester.pump();
      expect(dismissed, isTrue);
      expect(canvasFocusNode.hasPrimaryFocus, isTrue);
    });
  });

  group('Wave 4B Android resolution & gesture hint helpers', () {
    test('resolveAndroidCurrentResolution handles rect, display, and all-display', () {
      expect(
        resolveAndroidCurrentResolution(
          currentDisplay: kAllDisplayValue,
          displayRect: const Rect.fromLTWH(0, 0, 1920, 1080),
          display: Display()
            ..width = 1920
            ..height = 1080,
        ),
        isNull,
      );

      final fromRect = resolveAndroidCurrentResolution(
        currentDisplay: 0,
        displayRect: const Rect.fromLTWH(0, 0, 3840, 2160),
        display: Display()
          ..width = 1280
          ..height = 720,
        displayScale: 1.5,
      );
      expect(fromRect, const DeskLinkResolutionOption(2560, 1440));

      final fromInvalidScaleRect = resolveAndroidCurrentResolution(
        currentDisplay: 0,
        displayRect: const Rect.fromLTWH(0, 0, 1920, 1080),
        display: null,
        displayScale: 0,
      );
      expect(fromInvalidScaleRect, const DeskLinkResolutionOption(1920, 1080));

      final fromDisplayFallback = resolveAndroidCurrentResolution(
        currentDisplay: 0,
        displayRect: null,
        display: Display()
          ..width = 2560
          ..height = 1440,
      );
      expect(fromDisplayFallback, const DeskLinkResolutionOption(2560, 1440));
    });

    test('resolveAndroidOriginalResolution and buildAndroidSupportedResolutions filter valid options', () {
      final supported = <Resolution>[
        Resolution(0, 1080),
        Resolution(1920, -1),
        Resolution(1920, 1080),
        Resolution(2560, 1440),
      ];
      expect(
        buildAndroidSupportedResolutions(supported),
        const [
          DeskLinkResolutionOption(1920, 1080),
          DeskLinkResolutionOption(2560, 1440),
        ],
      );

      expect(
        resolveAndroidOriginalResolution(
          currentDisplay: kAllDisplayValue,
          display: Display()
            ..originalWidth = 1920
            ..originalHeight = 1080,
          supportedResolutions: supported,
        ),
        isNull,
      );

      expect(
        resolveAndroidOriginalResolution(
          currentDisplay: 0,
          display: Display(),
          supportedResolutions: supported,
        ),
        isNull,
      );

      expect(
        resolveAndroidOriginalResolution(
          currentDisplay: 0,
          display: Display()
            ..originalWidth = 1280
            ..originalHeight = 720,
          supportedResolutions: supported,
        ),
        isNull,
      );

      expect(
        resolveAndroidOriginalResolution(
          currentDisplay: 0,
          display: Display()
            ..originalWidth = 1920
            ..originalHeight = 1080,
          supportedResolutions: supported,
        ),
        const DeskLinkResolutionOption(1920, 1080),
      );
    });

    test('display matching respects physical pixels and incompatible modes', () {
      final modes = [Resolution(1920, 1080), Resolution(1600, 900)];
      DeskLinkResolutionOption? fit(Size size, {bool virtual = false}) =>
          matchRemoteDisplay(
            viewport: size,
            devicePixelRatio: 1.25,
            virtual: virtual,
            supported: modes,
          );
      expect(fit(const Size(1280, 720)), const DeskLinkResolutionOption(1600, 900));
      expect(fit(const Size(720, 1280)), isNull);
      expect(fit(Size.zero), isNull);
      expect(fit(const Size(1001, 701), virtual: true),
          const DeskLinkResolutionOption(1250, 876));
    });

    test('mode confirmation requires the requested display and a matching new frame', () {
      bool confirm({int display = 1, int frameDisplay = 1,
          bool fresh = true, int frameWidth = 3840}) =>
          remoteModeConfirmed(
            width: 1920,
            height: 1080,
            requestedDisplay: 1,
            frameDisplay: frameDisplay,
            currentDisplay: display,
            currentMode: const DeskLinkResolutionOption(1920, 1080),
            scale: 2,
            frameWidth: frameWidth,
            frameHeight: 2160,
            newFrame: fresh,
          );
      expect(confirm(fresh: false), isFalse);
      expect(confirm(display: 0), isFalse);
      expect(confirm(frameDisplay: 0), isFalse);
      expect(confirm(frameWidth: 1920), isFalse);
      expect(confirm(), isTrue);
      expect(displaySwitchTimeout(const DeskLinkResolutionOption(1280, 720)),
          contains('当前 1280×720'));
    });

    test('resolveAndroidFitLocalResolution handles virtual and host resolution matching', () {
      final supported = <Resolution>[
        Resolution(1600, 1200),
        Resolution(1920, 1080),
        Resolution(2560, 1440),
      ];

      expect(
        resolveAndroidFitLocalResolution(
          currentDisplay: kAllDisplayValue,
          localLogicalSize: const Size(960, 540),
          devicePixelRatio: 2.0,
          isVirtualDisplayResolution: true,
          supportedResolutions: supported,
        ),
        isNull,
      );

      final virtualFit = resolveAndroidFitLocalResolution(
        currentDisplay: 0,
        localLogicalSize: const Size(401, 701),
        devicePixelRatio: 2.0,
        isVirtualDisplayResolution: true,
        supportedResolutions: const [],
      );
      expect(virtualFit, isNotNull);
      expect(virtualFit!.width % 2, 0);
      expect(virtualFit.height % 2, 0);
      expect(virtualFit.width, lessThanOrEqualTo(3840));
      expect(virtualFit.height, lessThanOrEqualTo(2160));

      final virtualCapped = resolveAndroidFitLocalResolution(
        currentDisplay: 0,
        localLogicalSize: const Size(1600, 900),
        devicePixelRatio: 3.0,
        isVirtualDisplayResolution: true,
        supportedResolutions: const [],
      );
      expect(virtualCapped, isNotNull);
      expect(virtualCapped!.width, lessThanOrEqualTo(3840));
      expect(virtualCapped.height, lessThanOrEqualTo(2160));

      final exactHostFit = resolveAndroidFitLocalResolution(
        currentDisplay: 0,
        localLogicalSize: const Size(960, 540),
        devicePixelRatio: 2.0,
        isVirtualDisplayResolution: false,
        supportedResolutions: supported,
      );
      expect(exactHostFit, const DeskLinkResolutionOption(1920, 1080));

      final closestAspectFit = resolveAndroidFitLocalResolution(
        currentDisplay: 0,
        localLogicalSize: const Size(1000, 560),
        devicePixelRatio: 2.0,
        isVirtualDisplayResolution: false,
        supportedResolutions: [
          Resolution(1600, 1200),
          Resolution(1920, 1080),
        ],
      );
      expect(closestAspectFit, const DeskLinkResolutionOption(1920, 1080));

      expect(
        resolveAndroidFitLocalResolution(
          currentDisplay: 0,
          localLogicalSize: const Size(800, 600),
          devicePixelRatio: 2.0,
          isVirtualDisplayResolution: false,
          supportedResolutions: const [],
        ),
        isNull,
      );
    });

    testWidgets('AndroidGestureHintCapsule renders text, blocks zero taps, and auto-hides cleanly', (tester) async {
      expect(
        resolveAndroidGestureHintText(touchMode: false),
        '单指滑动移光标 · 轻点左键 · 长按拖拽 · 双指右键/滚轮',
      );
      expect(
        resolveAndroidGestureHintText(touchMode: true),
        '轻点点击 · 长按右键 · 单指拖动 · 双指缩放',
      );

      var canvasTaps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: _TestAndroidGestureHintHost(
              touchMode: false,
              onCanvasTap: () => canvasTaps += 1,
            ),
          ),
        ),
      );

      final capsuleFinder = find.byKey(AndroidGestureHintCapsule.capsuleKey);
      expect(capsuleFinder, findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byIcon(Icons.mouse_rounded), findsOneWidget);
      expect(find.text(resolveAndroidGestureHintText(touchMode: false)), findsOneWidget);

      final ignorePointer = tester.widget<IgnorePointer>(
        find.descendant(
          of: find.byType(AndroidGestureHintCapsule),
          matching: find.byType(IgnorePointer),
        ),
      );
      expect(ignorePointer.ignoring, isTrue);

      await tester.tapAt(tester.getCenter(capsuleFinder));
      await tester.pump();
      expect(canvasTaps, 1);

      await tester.pump(const Duration(milliseconds: 2600));
      await tester.pumpAndSettle();
      expect(capsuleFinder, findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: _TestAndroidGestureHintHost(
              key: const ValueKey('touch-host'),
              touchMode: true,
              onCanvasTap: () {},
            ),
          ),
        ),
      );
      expect(capsuleFinder, findsOneWidget);
      expect(find.byIcon(Icons.touch_app_rounded), findsOneWidget);
      expect(find.text(resolveAndroidGestureHintText(touchMode: true)), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}

class _TestAndroidGestureHintHost extends StatefulWidget {
  final bool touchMode;
  final VoidCallback onCanvasTap;

  const _TestAndroidGestureHintHost({
    super.key,
    required this.touchMode,
    required this.onCanvasTap,
  });

  @override
  State<_TestAndroidGestureHintHost> createState() =>
      _TestAndroidGestureHintHostState();
}

class _TestAndroidGestureHintHostState extends State<_TestAndroidGestureHintHost> {
  bool _visible = true;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) {
        setState(() => _visible = false);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          child: GestureDetector(
            onTap: widget.onCanvasTap,
            child: const ColoredBox(color: Colors.black),
          ),
        ),
        if (_visible)
          AndroidGestureHintCapsule(
            text: resolveAndroidGestureHintText(touchMode: widget.touchMode),
            touchMode: widget.touchMode,
          ),
      ],
    );
  }
}
