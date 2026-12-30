import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/desklink_control_center.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('exposes cursor scaling in the current window submenu',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var zoomCursor = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Stack(
              children: [
                Positioned(
                  top: 44,
                  right: 12,
                  child: DeskLinkControlCenterPanel(
                    zoomCursor: zoomCursor,
                    onToggleZoomCursor: (value) =>
                        setState(() => zoomCursor = value),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('窗口'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('desklink-cc-submenu-window')),
      findsOneWidget,
    );
    expect(find.text('指针随画面缩放'), findsOneWidget);

    await tester.tap(find.text('指针随画面缩放'));
    await tester.pump();
    expect(zoomCursor, isTrue);
    expect(tester.takeException(), isNull);
  });

  group('DeskLinkControlCenterPanel quality submenu', () {
    testWidgets(
        'renders grouped quality, fps, color, relay controls with no fake UI labels',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var imageQuality = kRemoteImageQualityBalanced;
      var customImageQuality = 80;
      var targetFps = 60;
      var trueColor = false;
      var forceAlwaysRelay = false;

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
                        deviceName: '主力开发机',
                        imageQuality: imageQuality,
                        customImageQuality: customImageQuality,
                        targetFps: targetFps,
                        trueColor: trueColor,
                        trueColorSupported: true,
                        forceAlwaysRelay: forceAlwaysRelay,
                        onSelectQuality: (q) =>
                            setState(() => imageQuality = q),
                        onSelectCustomQuality: (q) => setState(() {
                          customImageQuality = q;
                          imageQuality = kRemoteImageQualityCustom;
                        }),
                        onSelectTargetFps: (fps) =>
                            setState(() => targetFps = fps),
                        onToggleTrueColor: (v) =>
                            setState(() => trueColor = v),
                        onToggleForceRelay: (v) =>
                            setState(() => forceAlwaysRelay = v),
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

      await tester.tap(find.text('画质'));
      await tester.pumpAndSettle();

      final submenuFinder =
          find.byKey(const ValueKey('desklink-cc-submenu-quality'));
      expect(submenuFinder, findsOneWidget);
      expect(tester.getSize(submenuFinder).width, 232.0);

      // Zero fake UI tags or unsupported items.
      for (final forbidden in const [
        'VIP',
        '144 帧',
        'HDR',
        '30M',
        '14M',
        '8M',
        '安全中转',
      ]) {
        expect(find.textContaining(forbidden), findsNothing);
      }

      await tester.tap(find.byKey(const ValueKey('desklink-scene-办公')));
      await tester.pump();
      expect((imageQuality, targetFps, trueColor),
          (kRemoteImageQualityBest, 30, true));
      await tester.tap(find.byKey(const ValueKey('desklink-scene-省流')));
      await tester.pump();
      expect((imageQuality, targetFps, trueColor),
          (kRemoteImageQualityLow, 30, false));
      await tester.tap(find.byKey(const ValueKey('desklink-scene-动态')));
      await tester.pump();
      expect((imageQuality, targetFps, trueColor),
          (kRemoteImageQualityLow, 60, false));
      await tester.tap(find.byKey(const ValueKey('desklink-scene-自动')));
      await tester.pump();
      expect((imageQuality, targetFps, trueColor),
          (kRemoteImageQualityBalanced, 60, false));

      // Section 1: Quality presets + custom trigger.
      expect(find.text('自动（均衡）'), findsOneWidget);
      expect(find.text('原画（高画质）'), findsOneWidget);
      expect(find.text('流畅（低延迟）'), findsOneWidget);
      expect(find.text('自定义'), findsOneWidget);
      expect(find.text('80%'), findsOneWidget);

      await tester.tap(find.text('原画（高画质）'));
      await tester.pump();
      expect(imageQuality, kRemoteImageQualityBest);

      await tester.tap(find.text('流畅（低延迟）'));
      await tester.pump();
      expect(imageQuality, kRemoteImageQualityLow);

      await tester.tap(find.text('自动（均衡）'));
      await tester.pump();
      expect(imageQuality, kRemoteImageQualityBalanced);

      // Tapping 自定义 activates custom quality and expands slider + preset chips.
      await tester.tap(find.text('自定义'));
      await tester.pumpAndSettle();
      expect(imageQuality, kRemoteImageQualityCustom);
      final sliderFinder = find.byType(Slider);
      expect(sliderFinder, findsOneWidget);
      final slider = tester.widget<Slider>(sliderFinder);
      expect(slider.min, 10.0);
      expect(slider.max, 100.0);
      expect(slider.divisions, 18);

      for (final preset in const [50, 75, 100]) {
        await tester.tap(find.text('$preset%'));
        await tester.pump();
        expect(customImageQuality, preset);
        expect(find.text('$preset%'), findsNWidgets(2));
      }

      slider.onChanged?.call(65.0);
      await tester.pump();
      expect(customImageQuality, 65);
      expect(find.text('65%'), findsOneWidget);

      slider.onChanged?.call(220.0);
      await tester.pump();
      expect(customImageQuality, 100);
      expect(find.text('100%'), findsNWidgets(2));

      // Section 2: Supported FPS options (120 / 90 / 60 / 30).
      for (final fps in const [120, 90, 60, 30]) {
        await tester.tap(find.text('$fps 帧'));
        await tester.pump();
        expect(targetFps, fps);
      }

      // Section 3: Color mode.
      await tester.tap(find.text('真彩 (4:4:4)'));
      await tester.pump();
      expect(trueColor, isTrue);

      await tester.tap(find.text('常规色彩'));
      await tester.pump();
      expect(trueColor, isFalse);

      // Section 4: Transport relay toggle.
      expect(find.text('使用中继连接'), findsOneWidget);
      expect(find.text('画面卡顿或直连受限时启用，重连后生效'), findsOneWidget);
      await tester.tap(find.text('使用中继连接'));
      await tester.pump();
      expect(forceAlwaysRelay, isTrue);

      // Submenu stays completely inside 1280x720 bounds even with slider expanded.
      final rect = tester.getRect(submenuFinder);
      expect(rect.left, greaterThanOrEqualTo(0.0));
      expect(rect.top, greaterThanOrEqualTo(0.0));
      expect(rect.right, lessThanOrEqualTo(1280.0));
      expect(rect.bottom, lessThanOrEqualTo(720.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'disables trueColor when unsupported, omits relay if unset, and auto-expands custom quality inside 720px viewport',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      bool? trueColorCalledWith;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  top: 260,
                  right: 12,
                  child: DeskLinkControlCenterPanel(
                    deviceName: '低位锚点主机',
                    imageQuality: kRemoteImageQualityCustom,
                    customImageQuality: 70,
                    targetFps: 90,
                    trueColor: false,
                    trueColorSupported: false,
                    onSelectQuality: (_) {},
                    onSelectCustomQuality: (_) {},
                    onSelectTargetFps: (_) {},
                    onToggleTrueColor: (v) => trueColorCalledWith = v,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('画质'));
      await tester.pumpAndSettle();

      // Auto-expanded because imageQuality == kRemoteImageQualityCustom.
      expect(find.byType(Slider), findsOneWidget);
      expect(find.text('70%'), findsOneWidget);
      expect(find.text('使用中继连接'), findsNothing);

      // True color is disabled when trueColorSupported == false.
      await tester.tap(find.text('真彩 (4:4:4)'));
      await tester.pump();
      expect(trueColorCalledWith, isNull);

      await tester.tap(find.text('常规色彩'));
      await tester.pump();
      expect(trueColorCalledWith, isFalse);

      final rect = tester
          .getRect(find.byKey(const ValueKey('desklink-cc-submenu-quality')));
      expect(rect.top, greaterThanOrEqualTo(0.0));
      expect(rect.bottom, lessThanOrEqualTo(720.0));
      expect(tester.takeException(), isNull);
    });
  });

  group('DeskLinkControlCenterPanel remote resolution submenu', () {
    testWidgets(
        'switches fit-local, original, and 4K/2K/1080P peer-supported presets',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var currentRes = const DeskLinkResolutionOption(1920, 1080);
      final calls = <(int, int)>[];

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
                        deviceName: '2K 远程工作站',
                        currentDisplay: 0,
                        currentResolution: currentRes,
                        originalResolution:
                            const DeskLinkResolutionOption(3840, 2160),
                        fitLocalResolution:
                            const DeskLinkResolutionOption(2560, 1440),
                        supportedResolutions: const [
                          DeskLinkResolutionOption(1920, 1080),
                          DeskLinkResolutionOption(3840, 2160),
                          DeskLinkResolutionOption(2560, 1440),
                          DeskLinkResolutionOption(2560, 1440),
                          DeskLinkResolutionOption(1600, 900),
                        ],
                        onSelectResolution: (w, h) {
                          calls.add((w, h));
                          setState(() {
                            currentRes = DeskLinkResolutionOption(w, h);
                          });
                        },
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

      expect(find.text('远程分辨率'), findsOneWidget);
      await tester.tap(find.text('远程分辨率'));
      await tester.pumpAndSettle();

      final submenuFinder =
          find.byKey(const ValueKey('desklink-cc-submenu-resolution'));
      expect(submenuFinder, findsOneWidget);

      expect(find.text('匹配本机窗口/屏幕分辨率'), findsOneWidget);
      expect(find.text('2560x1440'), findsOneWidget);
      expect(find.text('恢复初始分辨率'), findsOneWidget);
      expect(find.text('3840x2160'), findsOneWidget);
      expect(find.text('4K (3840x2160)'), findsOneWidget);
      expect(find.text('2K (2560x1440)'), findsOneWidget);
      expect(find.text('1080P (1920x1080)'), findsOneWidget);
      expect(find.text('1600x900'), findsOneWidget);

      // Fit local resolution -> 2560x1440.
      await tester.tap(find.text('匹配本机窗口/屏幕分辨率'));
      await tester.pump();
      expect(calls.last, (2560, 1440));

      // Switch to 4K preset -> 3840x2160.
      await tester.tap(find.text('4K (3840x2160)'));
      await tester.pump();
      expect(calls.last, (3840, 2160));

      // Switch to 1080P preset -> 1920x1080.
      await tester.tap(find.text('1080P (1920x1080)'));
      await tester.pump();
      expect(calls.last, (1920, 1080));

      // Switch to 2K preset -> 2560x1440.
      await tester.tap(find.text('2K (2560x1440)'));
      await tester.pump();
      expect(calls.last, (2560, 1440));

      // Restore original resolution -> 3840x2160.
      await tester.tap(find.text('恢复初始分辨率'));
      await tester.pump();
      expect(calls.last, (3840, 2160));

      final rect = tester.getRect(submenuFinder);
      expect(rect.left, greaterThanOrEqualTo(0.0));
      expect(rect.top, greaterThanOrEqualTo(0.0));
      expect(rect.right, lessThanOrEqualTo(1280.0));
      expect(rect.bottom, lessThanOrEqualTo(720.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('disables resolution submenu in all-displays mode',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  top: 44,
                  right: 12,
                  child: DeskLinkControlCenterPanel(
                    currentDisplay: kAllDisplayValue,
                    displayCount: 2,
                    supportedResolutions: const [
                      DeskLinkResolutionOption(2560, 1440),
                      DeskLinkResolutionOption(1920, 1080),
                    ],
                    onSelectResolution: (_, __) {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('远程分辨率'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('desklink-cc-submenu-resolution')),
        findsNothing,
      );
    });
  });
}
