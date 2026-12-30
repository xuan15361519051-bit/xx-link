import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/overlay.dart';
import 'package:flutter_hbb/desklink/desklink_connection_stage.dart';
import 'package:flutter_hbb/desklink/desklink_glass.dart';
import 'package:flutter_hbb/desklink/desklink_motion.dart';
import 'package:flutter_hbb/desklink/desklink_skeleton.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desklink/desklink_wallpaper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:image/image.dart' as img;

Uint8List _makeValidJpegBytes() {
  final picture = img.Image(width: 12, height: 8);
  img.fill(picture, color: img.ColorRgb8(46, 50, 58));
  return Uint8List.fromList(img.encodeJpg(picture, quality: 75));
}

void main() {
  tearDown(() {
    clearDeskLinkWallpaperCache();
  });

  group('DeskLinkSkeleton loaders', () {
    testWidgets(
        'renders all skeleton primitives & layouts with animate: false and settles cleanly in dark & light themes',
        (tester) async {
      tester.view.physicalSize = const Size(960, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final theme in <ThemeData>[
        DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
        DeskLinkTheme.applyThemeDefaults(ThemeData.light()),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey<Brightness>(theme.brightness),
            theme: theme,
            home: const Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DeskLinkSkeletonBox(
                      width: 120,
                      height: 24,
                      borderRadius: 8,
                      animate: false,
                    ),
                    SizedBox(height: 8),
                    DeskLinkSkeletonLine(width: 180, animate: false),
                    SizedBox(height: 12),
                    DeskLinkDeviceCardSkeleton(animate: false),
                    SizedBox(height: 12),
                    SizedBox(
                      height: 520,
                      child: DeskLinkDesktopHomeSkeleton(animate: false),
                    ),
                    SizedBox(height: 12),
                    DeskLinkFileListSkeleton(rowCount: 4, animate: false),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.byType(DeskLinkSkeletonBox), findsWidgets);
        expect(find.byType(DeskLinkSkeletonLine), findsWidgets);
        expect(find.byType(DeskLinkDeviceCardSkeleton), findsOneWidget);
        expect(find.byType(DeskLinkDesktopHomeSkeleton), findsOneWidget);
        expect(find.byType(DeskLinkFileListSkeleton), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets(
        'handles compact narrow width without overflow and disposes animated controllers cleanly',
        (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DeskLinkSkeletonBox(width: 96, height: 20, animate: true),
                  DeskLinkSkeletonLine(width: 140, animate: true),
                  DeskLinkDeviceCardSkeleton(animate: true),
                  DeskLinkDesktopHomeSkeleton(animate: true),
                  DeskLinkFileListSkeleton(rowCount: 3, animate: true),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 700));
      expect(tester.takeException(), isNull);

      // Reduced-motion MediaQuery stops tickers so pumpAndSettle completes.
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: MaterialApp(
            theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
            home: const Scaffold(
              body: DeskLinkDeviceCardSkeleton(animate: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('resolveDeskLinkConnectionPhase & DeskLinkConnectionPhase', () {
    test('exposes exact Chinese phase titles', () {
      expect(DeskLinkConnectionPhase.addressing.title, '正在寻址设备…');
      expect(
        DeskLinkConnectionPhase.establishingChannel.title,
        '正在建立连接通道…',
      );
      expect(DeskLinkConnectionPhase.securityCheck.title, '正在进行安全校验…');
      expect(
        DeskLinkConnectionPhase.renderingFirstFrame.title,
        '正在渲染首帧画面…',
      );
    });

    test('maps flags and status hints deterministically', () {
      expect(
        resolveDeskLinkConnectionPhase(
          hasPeerInfo: false,
          waitForFirstImage: false,
          hasTransportInfo: false,
        ),
        DeskLinkConnectionPhase.addressing,
      );
      // FfiModel.waitForFirstImage starts true before connection is ready.
      expect(
        resolveDeskLinkConnectionPhase(
          hasPeerInfo: false,
          waitForFirstImage: true,
          hasTransportInfo: false,
          statusHint: '正在连接 主力开发机...',
        ),
        DeskLinkConnectionPhase.addressing,
      );
      expect(
        resolveDeskLinkConnectionPhase(
          hasPeerInfo: false,
          waitForFirstImage: true,
          hasTransportInfo: true,
          statusHint: 'Connecting...',
        ),
        DeskLinkConnectionPhase.establishingChannel,
      );
      expect(
        resolveDeskLinkConnectionPhase(
          hasPeerInfo: false,
          waitForFirstImage: true,
          hasTransportInfo: false,
          statusHint: 'Tailscale 直连',
        ),
        DeskLinkConnectionPhase.establishingChannel,
      );
      expect(
        resolveDeskLinkConnectionPhase(
          hasPeerInfo: false,
          waitForFirstImage: true,
          hasTransportInfo: true,
          statusHint: '正在登录...',
        ),
        DeskLinkConnectionPhase.securityCheck,
      );
      expect(
        resolveDeskLinkConnectionPhase(
          hasPeerInfo: false,
          waitForFirstImage: false,
          hasTransportInfo: false,
          statusHint: 'Logging in...',
        ),
        DeskLinkConnectionPhase.securityCheck,
      );
      expect(
        resolveDeskLinkConnectionPhase(
          hasPeerInfo: false,
          waitForFirstImage: true,
          hasTransportInfo: true,
          statusHint: 'Connected, waiting for image...',
        ),
        DeskLinkConnectionPhase.renderingFirstFrame,
      );
      expect(
        resolveDeskLinkConnectionPhase(
          hasPeerInfo: false,
          waitForFirstImage: false,
          hasTransportInfo: false,
          statusHint: '已连接，等待画面传输...',
        ),
        DeskLinkConnectionPhase.renderingFirstFrame,
      );
      expect(
        resolveDeskLinkConnectionPhase(
          hasPeerInfo: false,
          waitForFirstImage: false,
          hasTransportInfo: false,
          statusHint: '等待首帧',
        ),
        DeskLinkConnectionPhase.renderingFirstFrame,
      );
      expect(
        resolveDeskLinkConnectionPhase(
          hasPeerInfo: true,
          waitForFirstImage: true,
          hasTransportInfo: true,
          statusHint: 'Connecting...',
        ),
        DeskLinkConnectionPhase.renderingFirstFrame,
      );
    });
  });

  group('DeskLinkConnectionStage', () {
    testWidgets(
        'renders wallpaper bytes with scrim, 4-step indicator, tabular peer ID, transport pill, delayed relay CTA & cancel',
        (tester) async {
      final wallpaperBytes = _makeValidJpegBytes();
      var canceled = 0;
      var retriedRelay = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.light()),
          home: Scaffold(
            body: DeskLinkConnectionStage(
              deviceName: '主力 Windows 开发机',
              peerId: '123456789',
              wallpaperBytes: wallpaperBytes,
              phase: DeskLinkConnectionPhase.securityCheck,
              transportHint: 'Tailscale',
              statusDetail: '正在校验设备访问密钥',
              slowHintDelay: const Duration(seconds: 8),
              animate: false,
              onCancel: () => canceled++,
              onRetryRelay: () => retriedRelay++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BackdropFilter), findsNothing);
      final imageWidget = tester.widget<Image>(find.byType(Image));
      expect(imageWidget.image, isA<MemoryImage>());
      expect(imageWidget.fit, BoxFit.cover);
      expect(imageWidget.gaplessPlayback, isTrue);

      expect(find.text('主力 Windows 开发机'), findsOneWidget);
      final peerIdText = tester.widget<Text>(find.text('123 456 789'));
      expect(
        peerIdText.style?.fontFeatures,
        contains(const FontFeature.tabularFigures()),
      );
      expect(find.text('Tailscale'), findsOneWidget);
      expect(find.text('正在校验设备访问密钥'), findsOneWidget);

      for (final phase in DeskLinkConnectionPhase.values) {
        expect(find.text(phase.title), findsOneWidget);
      }
      // First two steps are completed at securityCheck.
      expect(find.byIcon(Icons.check_circle_rounded), findsNWidgets(2));

      // Slow hint should not be visible before slowHintDelay elapses.
      expect(find.text('尝试中继连接'), findsNothing);

      await tester.pump(const Duration(seconds: 8));
      expect(find.text('已用 8 秒'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('尝试中继连接'), findsOneWidget);

      await tester.tap(find.text('尝试中继连接'));
      await tester.tap(find.text('取消连接'));
      await tester.pump();
      expect(retriedRelay, 1);
      expect(canceled, 1);
    });

    testWidgets(
        'renders base64 wallpaper, falls back cleanly when missing, and cancels slowHintDelay timer on early dispose',
        (tester) async {
      final b64 = base64Encode(_makeValidJpegBytes());

      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: Scaffold(
            body: DeskLinkConnectionStage(
              deviceName: 'Mac Studio',
              peerId: '987654321',
              wallpaperBase64: b64,
              phase: DeskLinkConnectionPhase.addressing,
              animate: true,
              slowHintDelay: const Duration(seconds: 8),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(Image), findsOneWidget);

      // Missing/invalid wallpaper falls back cleanly with zero Image errors.
      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: const Scaffold(
            body: DeskLinkConnectionStage(
              deviceName: 'Fallback Box',
              wallpaperBase64: 'invalid-base64',
              phase: DeskLinkConnectionPhase.renderingFirstFrame,
              animate: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(find.text('Fallback Box'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_rounded), findsNWidgets(3));

      // Dispose cleans up timer & controller without pending timer errors.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('DeskLinkReconnectingBanner', () {
    testWidgets(
        'renders 0.32 scrim, amber dot, attempt copy, tabular elapsed, and triggers retry/exit actions',
        (tester) async {
      var retries = 0;
      var exits = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: Scaffold(
            body: Stack(
              children: [
                const SizedBox.expand(),
                DeskLinkReconnectingBanner(
                  attempt: 2,
                  maxAttempts: 5,
                  elapsed: const Duration(seconds: 42),
                  animate: false,
                  onRetryNow: () => retries++,
                  onExit: () => exits++,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.text('网络波动，正在自动重连 (2/5)…'), findsOneWidget);
      final elapsedText = tester.widget<Text>(find.text('00:42'));
      expect(
        elapsedText.style?.fontFeatures,
        contains(const FontFeature.tabularFigures()),
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is ColoredBox && w.color == Colors.black.withOpacity(0.32),
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('立即重试'));
      await tester.tap(find.text('退出'));
      await tester.pump();
      expect(retries, 1);
      expect(exits, 1);

      // Zero attempt falls back to generic reconnect copy and animates cleanly.
      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: const Scaffold(
            body: DeskLinkReconnectingBanner(
              attempt: 0,
              maxAttempts: 0,
              animate: true,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('网络波动，正在尝试重连…'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('Enhanced DeskLinkConnectingOverlayCard', () {
    testWidgets(
        'renders deviceName, phaseHint, live 4-step progress when showSteps is true, and handles cancel + Esc',
        (tester) async {
      final status = ValueNotifier<String>('正在连接...');
      addTearDown(status.dispose);
      var cancels = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: Scaffold(
            body: DeskLinkConnectingOverlayCard(
              statusListenable: status,
              deviceName: '主力开发机',
              phaseHint: '已发起连接请求',
              showSteps: true,
              onCancel: () => cancels++,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.text('主力开发机'), findsOneWidget);
      expect(find.text('正在连接...'), findsOneWidget);
      expect(find.text('已发起连接请求'), findsOneWidget);
      for (final phase in DeskLinkConnectionPhase.values) {
        expect(find.text(phase.title), findsOneWidget);
      }
      expect(find.byIcon(Icons.check_circle_rounded), findsNothing);

      // Advancing status updates highlighted step reactively across all phases.
      status.value = '正在建立 Tailscale 直连...';
      await tester.pump();
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);

      status.value = 'Logging in...';
      await tester.pump();
      expect(find.byIcon(Icons.check_circle_rounded), findsNWidgets(2));

      status.value = 'Connected, waiting for image...';
      await tester.pump();
      expect(find.byIcon(Icons.check_circle_rounded), findsNWidgets(3));

      await tester.tap(find.text('取消'));
      await tester.pump();
      expect(cancels, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(cancels, 2);
    });
  });

  group('BlockableOverlay + Obx reactive fade-out regression', () {
    testWidgets(
        'DeskLinkConnectionStage inside BlockableOverlay(underlying: Obx(...)) fades out and stops intercepting taps when waitForFirstImage flips to false',
        (tester) async {
      final waitForFirstImage = true.obs;
      final stageFadeCompleted = false.obs;
      final blockableState = BlockableOverlayState();
      var underlyingTaps = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: Scaffold(
            body: BlockableOverlay(
              state: blockableState,
              underlying: Stack(
                children: [
                  Center(
                    child: GestureDetector(
                      onTap: () => underlyingTaps++,
                      child: const SizedBox(
                        width: 220,
                        height: 80,
                        child: Center(child: Text('RemoteCanvasTarget')),
                      ),
                    ),
                  ),
                  Obx(() {
                    final showStage = waitForFirstImage.isTrue;
                    final fadedOut = stageFadeCompleted.isTrue;
                    return IgnorePointer(
                      ignoring: !showStage,
                      child: AnimatedOpacity(
                        opacity: showStage ? 1.0 : 0.0,
                        duration: DeskLinkMotion.stageFadeOut,
                        curve: DeskLinkMotion.easeOut,
                        onEnd: () {
                          if (!waitForFirstImage.isTrue) {
                            stageFadeCompleted.value = true;
                          }
                        },
                        child: fadedOut
                            ? const SizedBox.shrink()
                            : const DeskLinkConnectionStage(
                                deviceName: '主力开发机',
                                phase: DeskLinkConnectionPhase.renderingFirstFrame,
                                animate: false,
                              ),
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(DeskLinkConnectionStage), findsOneWidget);
      await tester.tap(find.text('RemoteCanvasTarget'), warnIfMissed: false);
      await tester.pump();
      expect(underlyingTaps, 0);

      // Flip reactive flag after initial Overlay.initialEntries mount.
      waitForFirstImage.value = false;
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.byType(DeskLinkConnectionStage), findsNothing);
      await tester.tap(find.text('RemoteCanvasTarget'));
      await tester.pump();
      expect(underlyingTaps, 1);
    });
  });
}
