import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart'
    show
        CustomAlertDialog,
        DeskLinkToastKind,
        DeskLinkToastPill,
        MyTheme,
        OverlayDialogManager,
        OverlayKeyState,
        globalKey,
        showToast;
import 'package:flutter_hbb/desklink/desklink_components.dart';
import 'package:flutter_hbb/desklink/desklink_glass.dart';
import 'package:flutter_hbb/desklink/desklink_motion.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestThemeExt extends ThemeExtension<_TestThemeExt> {
  final int marker;
  const _TestThemeExt(this.marker);

  @override
  _TestThemeExt copyWith({int? marker}) => _TestThemeExt(marker ?? this.marker);

  @override
  _TestThemeExt lerp(ThemeExtension<_TestThemeExt>? other, double t) => this;
}

void main() {
  final coldBlueBlackDarkSurfaces = <Color>{
    Color(0xFF0B0F17),
    Color(0xFF0E121A),
    Color(0xFF11151E),
    Color(0xFF0F172A),
    Color(0xFF1E2431),
    Color(0xFF2A3140),
    Color(0xFF181D27),
    Color(0xFF1E293B),
    Color(0xFF262D3B),
    Color(0xFF17273F),
    Color(0xFF0E131D),
    Color(0xFF111622),
  };

  group('DeskLinkTheme Design System 2.0 tokens & theme defaults', () {
    testWidgets('light & neutral-graphite dark palettes avoid cold blue-black',
        (tester) async {
      late List<Color> darkSurfaces;
      late Color darkPrimaryText;
      late Color darkSecondaryText;
      late Color darkMutedText;
      late Color darkAccent;
      late Color darkWarn;
      late Color darkSuccess;
      late Color darkDanger;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder: (ctx) {
              darkSurfaces = <Color>[
                DeskLinkTheme.canvasColor(ctx),
                DeskLinkTheme.elevatedColor(ctx),
                DeskLinkTheme.subtleColor(ctx),
                DeskLinkTheme.hairlineColor(ctx),
                DeskLinkTheme.selectedColor(ctx),
                DeskLinkTheme.uuShellBgFor(ctx),
                DeskLinkTheme.uuSurfaceWhiteFor(ctx),
                DeskLinkTheme.uuCardWhiteFor(ctx),
                DeskLinkTheme.uuSidebarSelectedBgFor(ctx),
                DeskLinkTheme.uuBorderFor(ctx),
                DeskLinkTheme.uuPaneBorderFor(ctx),
                DeskLinkTheme.uuBannerBlueBgFor(ctx),
                DeskLinkTheme.canvasTop(ctx),
                DeskLinkTheme.canvasMid(ctx),
                DeskLinkTheme.canvasBottom(ctx),
                DeskLinkTheme.glassFill(ctx),
                DeskLinkTheme.glassElevatedFill(ctx),
                DeskLinkTheme.glassSidebarFill(ctx),
                DeskLinkTheme.glassSubtleFill(ctx),
                DeskLinkTheme.surfaceColor(ctx),
                DeskLinkTheme.cardColor(ctx),
                DeskLinkTheme.borderColor(ctx),
                DeskLinkTheme.railBg(ctx),
                DeskLinkTheme.sidebarBg(ctx),
                DeskLinkTheme.windowBg(ctx),
                DeskLinkTheme.selectedRowBg(ctx),
                DeskLinkTheme.activeBannerBg(ctx),
                DeskLinkTheme.stagePlaceholderBg(ctx),
              ];
              darkPrimaryText = DeskLinkTheme.textPrimary(ctx);
              darkSecondaryText = DeskLinkTheme.textSecondary(ctx);
              darkMutedText = DeskLinkTheme.textMuted(ctx);
              darkAccent = DeskLinkTheme.actionBlue(ctx);
              darkWarn = DeskLinkTheme.warnAccent(ctx);
              darkSuccess = DeskLinkTheme.successAccent(ctx);
              darkDanger = DeskLinkTheme.dangerAccent(ctx);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      for (final color in darkSurfaces) {
        expect(coldBlueBlackDarkSurfaces.contains(color), isFalse,
            reason: 'Unexpected cold blue-black dark surface: $color');
        expect(color, isNot(const Color(0xFF111827)),
            reason: '#111827 must not be used as a dark-mode surface');
      }

      expect(DeskLinkTheme.darkCanvas, const Color(0xFF141518));
      expect(DeskLinkTheme.darkCard, const Color(0xFF1C1E22));
      expect(DeskLinkTheme.darkElevated, const Color(0xFF24272D));
      expect(DeskLinkTheme.darkSidebar, const Color(0xFF181A1E));
      expect(DeskLinkTheme.darkSelected, const Color(0xFF262A33));
      expect(DeskLinkTheme.darkBorder, const Color(0xFF2E323A));
      expect(DeskLinkTheme.darkHairline, const Color(0xFF252830));
      expect(darkAccent, const Color(0xFF3B82F6));
      expect(darkPrimaryText, const Color(0xFFF3F4F6));
      expect(darkSecondaryText, const Color(0xFFD1D5DB));
      expect(darkMutedText, const Color(0xFF9CA3AF));
      expect(darkWarn, const Color(0xFFFBBF24));
      expect(darkSuccess, const Color(0xFF22C55E));
      expect(darkDanger, const Color(0xFFEF4444));
      expect(DeskLinkTheme.offlineColor, const Color(0xFF9CA3AF));
      expect(DeskLinkTheme.warningColor, const Color(0xFFF59E0B));

      expect(DeskLinkTheme.remoteRailBg, const Color(0xFF000000));
      expect(DeskLinkTheme.remoteDrawerBg, const Color(0xF025272C));
      expect(DeskLinkTheme.remoteCardBg, const Color(0xFF54565D));
      expect(DeskLinkTheme.remoteTrackBg, const Color(0xFF383A40));
      expect(DeskLinkTheme.remoteKeyboardBg, const Color(0xFF1A1C20));
      expect(DeskLinkTheme.remoteKeycapBg, const Color(0xFF34373F));
      expect(DeskLinkTheme.remoteFnKeyBg, const Color(0xFF272930));

      late Color lightCanvas;
      late Color lightCard;
      late Color lightSubtle;
      late Color lightBorder;
      late Color lightAccent;
      late Color lightWarn;
      late Color lightPrimaryText;
      late Color lightSecondaryText;
      late Color lightMutedText;

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('ds2-light-palette'),
          theme: ThemeData.light(),
          home: Builder(
            builder: (ctx) {
              lightCanvas = DeskLinkTheme.canvasColor(ctx);
              lightCard = DeskLinkTheme.cardColor(ctx);
              lightSubtle = DeskLinkTheme.subtleColor(ctx);
              lightBorder = DeskLinkTheme.borderColor(ctx);
              lightAccent = DeskLinkTheme.actionBlue(ctx);
              lightWarn = DeskLinkTheme.warnAccent(ctx);
              lightPrimaryText = DeskLinkTheme.textPrimary(ctx);
              lightSecondaryText = DeskLinkTheme.textSecondary(ctx);
              lightMutedText = DeskLinkTheme.textMuted(ctx);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(DeskLinkTheme.uuShellBg, const Color(0xFFF4F6FA));
      expect(lightCanvas, const Color(0xFFF5F6F8));
      expect(lightCard, const Color(0xFFFFFFFF));
      expect(lightSubtle, const Color(0xFFF1F3F6));
      expect(lightBorder, const Color(0xFFE6E8EE));
      expect(lightAccent, const Color(0xFF2563EB));
      expect(lightWarn, const Color(0xFFB45309));
      expect(lightPrimaryText, const Color(0xFF111827));
      expect(lightSecondaryText, const Color(0xFF374151));
      expect(lightMutedText, const Color(0xFF6B7280));
    });

    testWidgets(
        'typography scale, spacing, radii, tabular figures & applyThemeDefaults',
        (tester) async {
      expect(DeskLinkSpacing.xs, 4.0);
      expect(DeskLinkSpacing.sm, 8.0);
      expect(DeskLinkSpacing.md, 12.0);
      expect(DeskLinkSpacing.lg, 16.0);
      expect(DeskLinkSpacing.xl, 20.0);
      expect(DeskLinkSpacing.xxl, 24.0);
      expect(DeskLinkSpacing.xxxl, 32.0);

      expect(DeskLinkRadii.dialog, 16.0);
      expect(DeskLinkRadii.card, 12.0);
      expect(DeskLinkRadii.control, 10.0);
      expect(DeskLinkRadii.chip, 8.0);
      expect(DeskLinkRadii.sheetTop, 20.0);

      expect(
        DeskLinkTheme.fontFamilyFallback,
        const <String>['Microsoft YaHei UI', 'Segoe UI', 'PingFang SC'],
      );

      late List<TextStyle> scaleStyles;
      late TextStyle tabularStyle;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) {
              scaleStyles = <TextStyle>[
                DeskLinkTypeScale.display(ctx),
                DeskLinkTypeScale.headline(ctx),
                DeskLinkTypeScale.title(ctx),
                DeskLinkTypeScale.body(ctx),
                DeskLinkTypeScale.caption(ctx),
                DeskLinkTypeScale.micro(ctx),
              ];
              tabularStyle = DeskLinkTheme.tabularTextStyle(ctx);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(
        scaleStyles.map((s) => s.fontSize).toList(),
        <double>[24.0, 18.0, 15.0, 13.5, 12.0, 11.0],
      );
      for (final style in scaleStyles) {
        expect(style.fontFamilyFallback, DeskLinkTheme.fontFamilyFallback);
      }
      expect(
        tabularStyle.fontFeatures,
        contains(const FontFeature.tabularFigures()),
      );

      final baseM2Dark = ThemeData(
        useMaterial3: false,
        brightness: Brightness.dark,
        extensions: const <ThemeExtension<dynamic>>[_TestThemeExt(42)],
      );
      final appliedM2Dark = DeskLinkTheme.applyThemeDefaults(baseM2Dark);
      expect(appliedM2Dark.useMaterial3, isFalse);
      expect(appliedM2Dark.extension<_TestThemeExt>()?.marker, 42);
      expect(appliedM2Dark.scaffoldBackgroundColor, DeskLinkTheme.darkCanvas);
      expect(appliedM2Dark.cardColor, DeskLinkTheme.darkCard);
      expect(appliedM2Dark.dialogTheme.backgroundColor,
          DeskLinkTheme.darkElevated);
      expect(
        (appliedM2Dark.dialogTheme.shape as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(16),
      );
      expect(
        (appliedM2Dark.bottomSheetTheme.shape as RoundedRectangleBorder)
            .borderRadius,
        const BorderRadius.vertical(top: Radius.circular(20)),
      );
      expect(appliedM2Dark.bottomSheetTheme.dragHandleSize, const Size(36, 4));
      expect(
        (appliedM2Dark.inputDecorationTheme.focusedBorder as OutlineInputBorder)
            .borderSide,
        const BorderSide(color: DeskLinkTheme.darkAccent, width: 1.5),
      );
      expect(
        appliedM2Dark.textTheme.bodyMedium?.fontFamilyFallback,
        DeskLinkTheme.fontFamilyFallback,
      );
      expect(appliedM2Dark.elevatedButtonTheme.style, isNotNull);
      expect(appliedM2Dark.filledButtonTheme.style, isNotNull);
      expect(appliedM2Dark.outlinedButtonTheme.style, isNotNull);
      expect(appliedM2Dark.switchTheme.trackColor, isNotNull);

      final baseM3Light = ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
      );
      final appliedM3Light = DeskLinkTheme.applyThemeDefaults(baseM3Light);
      expect(appliedM3Light.useMaterial3, isTrue);
      expect(appliedM3Light.scaffoldBackgroundColor, DeskLinkTheme.lightCanvas);
    });
  });

  group('DeskLinkMotion & transitions', () {
    test('DeskLinkHaptics methods complete safely without throwing', () async {
      await DeskLinkHaptics.selection();
      await DeskLinkHaptics.light();
      await DeskLinkHaptics.medium();
    });

    testWidgets('motion tokens, haptics safety, and reduced motion',
        (tester) async {
      expect(DeskLinkMotion.fast, const Duration(milliseconds: 120));
      expect(DeskLinkMotion.standard, const Duration(milliseconds: 200));
      expect(DeskLinkMotion.emphasized, const Duration(milliseconds: 280));
      expect(DeskLinkMotion.dialogEnter, const Duration(milliseconds: 180));
      expect(DeskLinkMotion.dialogExit, const Duration(milliseconds: 130));
      expect(DeskLinkMotion.toastEnter, const Duration(milliseconds: 180));
      expect(DeskLinkMotion.toastExit, const Duration(milliseconds: 140));
      expect(DeskLinkMotion.crossFade, const Duration(milliseconds: 160));
      expect(DeskLinkMotion.stageFadeOut, const Duration(milliseconds: 220));
      expect(DeskLinkMotion.easeOut, Curves.easeOutCubic);
      expect(DeskLinkMotion.easeIn, Curves.easeInCubic);
      expect(DeskLinkMotion.easeInOut, Curves.easeInOutCubic);

      await tester.runAsync(() async {
        await DeskLinkHaptics.selection();
        await DeskLinkHaptics.light();
        await DeskLinkHaptics.medium();
      });

      late Duration normalDuration;
      late Duration reducedDuration;
      await tester.pumpWidget(
        MaterialApp(
          home: Column(
            children: [
              Builder(
                builder: (ctx) {
                  normalDuration =
                      DeskLinkMotion.effectiveDuration(ctx, DeskLinkMotion.fast);
                  return const SizedBox.shrink();
                },
              ),
              MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: Builder(
                  builder: (ctx) {
                    reducedDuration = DeskLinkMotion.effectiveDuration(
                        ctx, DeskLinkMotion.fast);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ],
          ),
        ),
      );
      expect(normalDuration, const Duration(milliseconds: 120));
      expect(reducedDuration, Duration.zero);
    });

    testWidgets(
        'DeskLinkPressScale scales on pointer down without stealing child tap',
        (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: DeskLinkPressScale(
                child: GestureDetector(
                  onTap: () => taps++,
                  child: const SizedBox(
                    width: 120,
                    height: 44,
                    child: Center(child: Text('Press me')),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final target = find.text('Press me');
      final gesture = await tester.startGesture(tester.getCenter(target));
      await tester.pump(DeskLinkMotion.fast);

      final downScale = tester.widget<AnimatedScale>(
        find.byType(AnimatedScale),
      );
      expect(downScale.scale, 0.975);

      await gesture.up();
      await tester.pumpAndSettle();

      final upScale = tester.widget<AnimatedScale>(
        find.byType(AnimatedScale),
      );
      expect(upScale.scale, 1.0);
      expect(taps, 1);
    });

    testWidgets(
        'DeskLinkSlideFadeRoute and DeskLinkDialogTransition animate cleanly',
        (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: const Scaffold(body: Text('RootPage')),
        ),
      );

      final route = DeskLinkSlideFadeRoute<void>(
        builder: (_) => const Scaffold(
          body: Center(
            child: DeskLinkDialogTransition(child: Text('SecondPage')),
          ),
        ),
      );
      expect(route.transitionDuration, const Duration(milliseconds: 240));

      navKey.currentState!.push(route);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(find.byType(SlideTransition), findsWidgets);
      expect(find.byType(FadeTransition), findsWidgets);
      expect(find.byType(ScaleTransition), findsWidgets);

      await tester.pumpAndSettle();
      expect(find.text('SecondPage'), findsOneWidget);
    });
  });

  group('DeskLinkComponents', () {
    testWidgets(
        'DeskLinkButton supports all 4 variants, disabled/loading, and hover cursor',
        (tester) async {
      var clicks = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: Scaffold(
            body: Column(
              children: [
                DeskLinkButton(
                  label: 'Primary',
                  variant: DeskLinkButtonVariant.primary,
                  onPressed: () => clicks++,
                ),
                DeskLinkButton(
                  label: 'Secondary',
                  variant: DeskLinkButtonVariant.secondary,
                  onPressed: () => clicks++,
                ),
                DeskLinkButton(
                  label: 'Ghost',
                  variant: DeskLinkButtonVariant.ghost,
                  onPressed: () => clicks++,
                ),
                DeskLinkButton(
                  label: 'Danger',
                  variant: DeskLinkButtonVariant.danger,
                  onPressed: () => clicks++,
                ),
                const DeskLinkButton(
                  label: 'Disabled',
                  onPressed: null,
                ),
                DeskLinkButton(
                  label: 'Loading',
                  loading: true,
                  onPressed: () => clicks++,
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.text('Primary'));
      await tester.tap(find.text('Secondary'));
      await tester.tap(find.text('Ghost'));
      await tester.tap(find.text('Danger'));
      await tester.tap(find.text('Disabled'));
      await tester.tap(find.text('Loading'));
      await tester.pump(const Duration(milliseconds: 250));

      expect(clicks, 4);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      final primaryRegion = tester.widget<MouseRegion>(
        find
            .descendant(
              of: find.widgetWithText(DeskLinkButton, 'Primary'),
              matching: find.byType(MouseRegion),
            )
            .first,
      );
      expect(primaryRegion.cursor, SystemMouseCursors.click);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets(
        'DeskLinkInputDecoration builds 10px rounded neutral border & 1.5px focus',
        (tester) async {
      late InputDecoration decoration;
      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                decoration = DeskLinkInputDecoration.of(
                  ctx,
                  hintText: '设备 ID',
                );
                return TextField(decoration: decoration);
              },
            ),
          ),
        ),
      );

      expect(decoration.fillColor, DeskLinkTheme.darkElevated);
      final enabled = decoration.enabledBorder as OutlineInputBorder;
      final focused = decoration.focusedBorder as OutlineInputBorder;
      expect(enabled.borderRadius, BorderRadius.circular(10));
      expect(focused.borderRadius, BorderRadius.circular(10));
      expect(focused.borderSide.width, 1.5);
      expect(focused.borderSide.color, DeskLinkTheme.darkAccent);
    });

    testWidgets(
        'showDeskLinkActionConfirmDialog handles Esc cancel & Enter submit',
        (tester) async {
      bool? lastResult;
      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Column(
                children: [
                  DeskLinkButton(
                    label: 'OpenConfirm',
                    onPressed: () async {
                      lastResult = await showDeskLinkActionConfirmDialog(
                        context: ctx,
                        title: '断开远控',
                        message: '确认断开当前远程会话？',
                        confirmLabel: '断开',
                        destructive: true,
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OpenConfirm'));
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkDialog), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(lastResult, isFalse);

      await tester.tap(find.text('OpenConfirm'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(lastResult, isTrue);
    });

    testWidgets(
        'DeskLinkBottomSheet, DeskLinkEmptyState & DeskLinkErrorCard render cleanly',
        (tester) async {
      var retryCount = 0;
      var sheetTileSelected = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ListView(
                children: [
                  DeskLinkEmptyState(
                    icon: Icons.devices_other_rounded,
                    title: '暂无设备',
                    description: '添加本机或输入设备 ID 开始连接',
                    actionLabel: '立即添加',
                    onAction: () => retryCount++,
                  ),
                  DeskLinkErrorCard(
                    title: '同步失败',
                    description: '请检查网络连接',
                    actionLabel: '重试',
                    onAction: () => retryCount++,
                  ),
                  DeskLinkButton(
                    label: 'OpenSheet',
                    onPressed: () {
                      showDeskLinkBottomSheet<void>(
                        context: ctx,
                        builder: (sheetCtx) => DeskLinkBottomSheet(
                          title: '操作菜单',
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              DeskLinkSheetActionTile(
                                icon: Icons.desktop_windows_rounded,
                                title: '进入桌面',
                                selected: true,
                                onTap: () {
                                  sheetTileSelected = true;
                                  Navigator.of(sheetCtx).pop();
                                },
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('立即添加'));
      await tester.tap(find.text('重试'));
      expect(retryCount, 2);

      await tester.tap(find.text('OpenSheet'));
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkBottomSheet), findsOneWidget);
      expect(find.byType(SafeArea), findsWidgets);

      final tileSize = tester.getSize(find.byType(DeskLinkSheetActionTile));
      expect(tileSize.height, greaterThanOrEqualTo(52.0));

      await tester.tap(find.text('进入桌面'));
      await tester.pumpAndSettle();
      expect(sheetTileSelected, isTrue);
    });
  });

  group('desklink_glass.dart matte reskin (zero BackdropFilter)', () {
    testWidgets(
        'LiquidGlassSurface, DeskLinkLiquidCanvas, dialogs & overlay use 0 BackdropFilter and matte graphite',
        (tester) async {
      final status = ValueNotifier<String>('正在建立连接...');
      addTearDown(status.dispose);
      var segValue = 'a';
      var switched = true;

      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: Scaffold(
            body: DeskLinkLiquidCanvas(
              child: ListView(
                children: [
                  for (final v in LiquidGlassVariant.values)
                    LiquidGlassSurface(
                      variant: v,
                      borderRadius: 16,
                      padding: const EdgeInsets.all(12),
                      child: Text('variant-${v.name}'),
                    ),
                  LiquidGlassButton(
                    variant: LiquidGlassButtonVariant.primary,
                    onPressed: () {},
                    child: const Text('GlassBtn'),
                  ),
                  LiquidGlassIconButton(
                    icon: Icons.refresh_rounded,
                    onPressed: () {},
                  ),
                  LiquidGlassRow(
                    selected: true,
                    onTap: () {},
                    child: const Text('RowItem'),
                  ),
                  LiquidSegmentedControl<String>(
                    value: segValue,
                    options: const [
                      LiquidSegmentOption(value: 'a', label: 'A'),
                      LiquidSegmentOption(value: 'b', label: 'B'),
                    ],
                    onChanged: (v) => segValue = v,
                  ),
                  LiquidGlassSwitch(
                    value: switched,
                    onChanged: (v) => switched = v,
                  ),
                  const LiquidGlassBadge(label: 'P2P'),
                  const DeskLinkBrandMark(size: 32),
                  DeskLinkConnectingOverlayCard(
                    statusListenable: status,
                    onCancel: () {},
                  ),
                  const DeskLinkGlassDialog(
                    title: 'Matte Glass Dialog',
                    content: Text('Body'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.byType(BackdropFilter), findsNothing);
      final canvasBox = tester.widget<ColoredBox>(
        find
            .descendant(
              of: find.byType(DeskLinkLiquidCanvas),
              matching: find.byType(ColoredBox),
            )
            .first,
      );
      expect(canvasBox.color, DeskLinkTheme.darkCanvas);
    });
  });

  group('Wave 1B dialogs & toasts (common.dart)', () {
    testWidgets(
        'OverlayDialogManager._showRaw uses DeskLinkDialogTransition and mode-aware barrier mask',
        (tester) async {
      final overlayKeyState = OverlayKeyState();
      final manager = OverlayDialogManager()..setOverlayState(overlayKeyState);

      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(MyTheme.darkTheme),
          home: Scaffold(body: Overlay(key: overlayKeyState.key)),
        ),
      );

      manager.show<void>(
        (setState, close, context) => const Center(child: Text('AnimatedDlg')),
        tag: 'anim-dlg',
        useAnimation: true,
      );
      await tester.pump();
      expect(find.byType(DeskLinkDialogTransition), findsOneWidget);
      final darkContainer = tester.widget<Container>(
        find
            .ancestor(
              of: find.byType(DeskLinkDialogTransition),
              matching: find.byType(Container),
            )
            .first,
      );
      expect(darkContainer.color, Colors.black.withOpacity(0.56));
      await tester.pumpAndSettle();

      manager.dismissAll();
      await tester.pumpAndSettle();
      expect(find.text('AnimatedDlg'), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('ds2-wave1b-light-overlay'),
          theme: DeskLinkTheme.applyThemeDefaults(MyTheme.lightTheme),
          home: Scaffold(body: Overlay(key: overlayKeyState.key)),
        ),
      );

      manager.show<void>(
        (setState, close, context) => const Center(child: Text('StaticDlg')),
        tag: 'static-dlg',
        useAnimation: false,
      );
      await tester.pump();
      expect(find.byType(DeskLinkDialogTransition), findsNothing);
      final lightContainer = tester.widget<Container>(
        find
            .ancestor(
              of: find.text('StaticDlg'),
              matching: find.byType(Container),
            )
            .first,
      );
      expect(lightContainer.color, Colors.black.withOpacity(0.24));

      manager.dismissAll();
      await tester.pumpAndSettle();
    });

    testWidgets(
        'CustomAlertDialog renders matte 16px card and handles Esc/Enter shortcuts',
        (tester) async {
      var submits = 0;
      var cancels = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(MyTheme.darkTheme),
          home: Scaffold(
            body: CustomAlertDialog(
              title: const Text('测试弹窗'),
              content: const Text('123 ms'),
              onSubmit: () => submits++,
              onCancel: () => cancels++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final cardMaterial = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(CustomAlertDialog),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(cardMaterial.color, DeskLinkTheme.darkElevated);
      final shape = cardMaterial.shape as RoundedRectangleBorder;
      expect(shape.borderRadius, BorderRadius.circular(16));
      expect(shape.side.color, DeskLinkTheme.darkBorder);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(cancels, 1);
      expect(submits, 1);
    });

    testWidgets(
        'DeskLinkToastKind renders semantic icons & action link and showToast replaces active toast without stacking',
        (tester) async {
      var actionCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(MyTheme.darkTheme),
          home: Scaffold(
            body: Column(
              children: [
                const DeskLinkToastPill(
                  text: '普通提示',
                  kind: DeskLinkToastKind.info,
                ),
                const DeskLinkToastPill(
                  text: '连接成功',
                  kind: DeskLinkToastKind.success,
                ),
                const DeskLinkToastPill(
                  text: '网络波动',
                  kind: DeskLinkToastKind.warning,
                ),
                DeskLinkToastPill(
                  text: '连接失败',
                  kind: DeskLinkToastKind.error,
                  actionLabel: '重试',
                  onAction: () => actionCalls++,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
      expect(find.byIcon(Icons.error_rounded), findsOneWidget);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.check_circle_rounded)).color,
        DeskLinkTheme.onlineColor,
      );
      expect(
        tester.widget<Icon>(find.byIcon(Icons.warning_amber_rounded)).color,
        DeskLinkTheme.warningColor,
      );
      expect(
        tester.widget<Icon>(find.byIcon(Icons.error_rounded)).color,
        DeskLinkTheme.dangerColor,
      );

      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(actionCalls, 1);

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('ds2-singleton-toast-host'),
          navigatorKey: globalKey,
          theme: DeskLinkTheme.applyThemeDefaults(MyTheme.darkTheme),
          home: const Scaffold(body: SizedBox.expand()),
        ),
      );
      await tester.pumpAndSettle();

      showToast(
        '第一条消息',
        kind: DeskLinkToastKind.info,
        timeout: const Duration(milliseconds: 200),
      );
      await tester.pump();
      expect(find.text('第一条消息'), findsOneWidget);
      expect(find.byType(DeskLinkToastPill), findsOneWidget);

      showToast(
        '第二条消息',
        kind: DeskLinkToastKind.success,
        timeout: const Duration(milliseconds: 200),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('第一条消息'), findsNothing);
      expect(find.text('第二条消息'), findsOneWidget);
      expect(find.byType(DeskLinkToastPill), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('第二条消息'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
