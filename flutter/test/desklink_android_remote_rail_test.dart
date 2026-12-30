import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/android_remote_rail.dart';
import 'package:flutter_hbb/desklink/android_shortcut_bar.dart';
import 'package:flutter_hbb/desklink/android_virtual_mouse_bar.dart';
import 'package:flutter_hbb/desklink/android_virtual_pc_keyboard.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/desklink/desklink_control_center.dart'
    show DeskLinkResolutionOption;
import 'package:flutter_hbb/mobile/pages/remote_page.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

class _TestFFI extends Fake implements FFI {
  @override
  final UuidValue sessionId = const Uuid().v4obj();

  @override
  final String id = 'peer-android-rail-test';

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
  late final ImageModel imageModel = ImageModel(WeakReference(this));
}

void _expectNoBorderOrDividerIn(WidgetTester tester, Finder root) {
  expect(
    find.descendant(of: root, matching: find.byType(BackdropFilter)),
    findsNothing,
  );
  expect(
    find.descendant(of: root, matching: find.byType(Divider)),
    findsNothing,
  );
  final containers = tester.widgetList<Container>(
    find.descendant(of: root, matching: find.byType(Container)),
  );
  for (final c in containers) {
    final dec = c.decoration;
    if (dec is BoxDecoration) {
      expect(dec.border, isNull, reason: 'No wireframe borders allowed');
    }
  }
}

void _expectNoEngineeringJargon(WidgetTester tester) {
  for (final forbidden in const ['16dp', '22dp', '30dp', 'IME', 'Trackpad']) {
    expect(find.textContaining(forbidden), findsNothing,
        reason: 'Forbidden jargon "$forbidden" found in UI');
  }
}

void main() {
  group('AndroidRemoteRail & Win+D / Win+Tab helpers', () {
    test('sendWinD and sendWinTab clear armed/upstream modifiers before Meta combos',
        () {
      final mods = CodingModifierController();
      addTearDown(mods.dispose);
      final events = <String>[];
      var upstreamClears = 0;

      void dispatch({
        required String name,
        required bool down,
        required bool press,
        required bool alt,
        required bool ctrl,
        required bool shift,
        required bool command,
      }) {
        events.add(
          '$name:$down:$press:ctrl=$ctrl:alt=$alt:shift=$shift:cmd=$command',
        );
      }

      mods.doubleTap(CodingModifier.ctrl);
      mods.tap(CodingModifier.shift);
      sendWinD(
        dispatch,
        modifierController: mods,
        clearUpstreamModifiers: () => upstreamClears++,
      );
      expect(upstreamClears, 1);
      expect(mods.hasArmedModifiers, isFalse);
      expect(events, [
        'Meta:true:false:ctrl=false:alt=false:shift=false:cmd=true',
        'VK_D:false:true:ctrl=false:alt=false:shift=false:cmd=true',
        'Meta:false:false:ctrl=false:alt=false:shift=false:cmd=false',
      ]);

      events.clear();
      mods.doubleTap(CodingModifier.alt);
      sendWinTab(
        dispatch,
        modifierController: mods,
        clearUpstreamModifiers: () => upstreamClears++,
      );
      expect(upstreamClears, 2);
      expect(mods.hasArmedModifiers, isFalse);
      expect(events, [
        'Meta:true:false:ctrl=false:alt=false:shift=false:cmd=true',
        'VK_TAB:false:true:ctrl=false:alt=false:shift=false:cmd=true',
        'Meta:false:false:ctrl=false:alt=false:shift=false:cmd=false',
      ]);
    });

    testWidgets(
        'renders #000000 borderless 4-item rail without floating white pill, collapses to subtle matte pull tab',
        (tester) async {
      tester.view.physicalSize = const Size(915, 412);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mods = CodingModifierController();
      addTearDown(mods.dispose);
      final keyLog = <String>[];
      var collapsed = false;
      var operationsTaps = 0;
      var keyboardTaps = 0;

      void dispatch({
        required String name,
        required bool down,
        required bool press,
        required bool alt,
        required bool ctrl,
        required bool shift,
        required bool command,
      }) {
        if (press) keyLog.add('$name:cmd=$command');
      }

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  const ColoredBox(color: Colors.black),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    child: AndroidRemoteRail(
                      collapsed: collapsed,
                      onCollapsedChanged: (v) => setState(() => collapsed = v),
                      touchMode: false,
                      onOpenOperations: () => operationsTaps++,
                      onToggleKeyboard: () => keyboardTaps++,
                      onShowDesktop: () =>
                          sendWinD(dispatch, modifierController: mods),
                      onShowAllWindows: () =>
                          sendWinTab(dispatch, modifierController: mods),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final railFinder = find.byKey(AndroidRemoteRail.railContainerKey);
      _expectNoBorderOrDividerIn(tester, find.byType(AndroidRemoteRail));
      final railContainer = tester.widget<Container>(railFinder);
      expect(railContainer.color, const Color(0xFF000000));
      expect(railContainer.decoration, isNull);

      final railRect = tester.getRect(railFinder);
      expect(railRect.width, closeTo(kAndroidRemoteRailWidth, 0.5));
      expect(railRect.right, closeTo(915.0, 0.5));

      // No floating white edge pill.
      expect(
        find.byKey(const ValueKey('android-remote-rail-edge-pill')),
        findsNothing,
      );
      expect(find.byIcon(Icons.touch_app_outlined), findsNothing);

      // All 4 items exist and meet >=56dp height.
      for (final label in ['操作', '键盘', '显示桌面', '展示所有\n窗口']) {
        final itemFinder = find.ancestor(
          of: find.text(label),
          matching: find.byType(InkWell),
        );
        expect(itemFinder, findsOneWidget);
        expect(tester.getSize(itemFinder).height,
            greaterThanOrEqualTo(kAndroidRailItemMinHeight));
      }

      await tester.tap(find.text('操作'));
      await tester.tap(find.text('键盘'));
      await tester.tap(find.text('显示桌面'));
      await tester.tap(find.text('展示所有\n窗口'));
      await tester.pump();

      expect(operationsTaps, 1);
      expect(keyboardTaps, 1);
      expect(keyLog, ['VK_D:cmd=true', 'VK_TAB:cmd=true']);

      // Swipe right on rail collapses to subtle matte pull tab.
      expect(find.byKey(AndroidRemoteRail.expandTabKey), findsNothing);
      await tester.drag(railFinder, const Offset(45, 0));
      await tester.pumpAndSettle();
      expect(collapsed, isTrue);

      final expandTab = find.byKey(AndroidRemoteRail.expandTabKey);
      expect(expandTab, findsOneWidget);
      final tabSize = tester.getSize(expandTab);
      expect(tabSize.width, greaterThanOrEqualTo(44.0));
      expect(tabSize.height, greaterThanOrEqualTo(56.0));
      _expectNoBorderOrDividerIn(tester, expandTab);

      // Tap pull tab restores rail; collapse again and restore via swipe left.
      await tester.tap(expandTab);
      await tester.pumpAndSettle();
      expect(collapsed, isFalse);

      await tester.drag(railFinder, const Offset(45, 0));
      await tester.pumpAndSettle();
      expect(collapsed, isTrue);

      await tester.drag(expandTab, const Offset(-40, 0));
      await tester.pumpAndSettle();
      expect(collapsed, isFalse);
    });
  });

  group('AndroidOperationsDrawer (UU matte rebuild)', () {
    testWidgets(
        'renders UU matte hierarchy, 5 quick tiles, [A] card, Touch 2-row & Pointer 3-row + subpage, zero jargon/borders',
        (tester) async {
      tester.view.physicalSize = const Size(1024, 460);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mods = CodingModifierController();
      addTearDown(mods.dispose);

      var operationsOpen = true;
      var closed = 0;
      String? selectedQuality;
      int? selectedCustomQuality;
      int? selectedFps;
      bool? selectedTrueColor;
      String? selectedStyle;
      var resetZoomCount = 0;
      int? selectedDisplay;
      var toggleMetricsCount = 0;
      var touchMode = true;
      var audioToggleCount = 0;
      var toggleOrientationCount = 0;
      bool? canvasLockedValue;
      bool? viewOnlyValue;
      var refreshVideoCount = 0;
      var lockScreenCount = 0;
      var ctrlAltDelCount = 0;
      var disconnectCount = 0;
      var pointerSensitivity = 1.0;
      var enablePointerAccel = true;
      var wheelSensitivity = 1.0;
      var invertWheel = false;
      var cursorSizeDp = 22.0;
      var cursorHalo = false;
      var tapRipple = true;
      var virtualMouseBarVisible = false;
      var touchSingleFingerPanOnly = false;
      var touchTwoFingerPanOnly = false;
      var shortcutBarVisible = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Stack(
                fit: StackFit.expand,
                children: [
                  const ColoredBox(color: Colors.black),
                  if (operationsOpen)
                    Positioned(
                      top: 0,
                      bottom: 0,
                      left: 0,
                      right: kAndroidRemoteRailWidth,
                      child: AndroidOperationsDrawer(
                        deviceName: '主力开发机',
                        trafficLabel: '0.43 MB',
                        securityLabel: '隐私安全状态良好 · 直连',
                        modifierController: mods,
                        imageQuality: kRemoteImageQualityBalanced,
                        customImageQuality: 80,
                        targetFps: 60,
                        trueColor: false,
                        trueColorSupported: true,
                        viewStyle: kRemoteViewStyleAdaptive,
                        isZoomed: true,
                        displayCount: 2,
                        currentDisplay: 0,
                        displayLabels: const ['屏幕 1', '屏幕 2'],
                        metricsVisible: false,
                        touchMode: touchMode,
                        audioMuted: false,
                        orientationLocked: true,
                        canvasLocked: false,
                        canLockScreen: true,
                        canSendCtrlAltDel: true,
                        pointerSensitivity: pointerSensitivity,
                        onPointerSensitivityChanged: (v) =>
                            setState(() => pointerSensitivity = v),
                        enablePointerAcceleration: enablePointerAccel,
                        onEnablePointerAccelerationChanged: (v) =>
                            setState(() => enablePointerAccel = v),
                        wheelSensitivity: wheelSensitivity,
                        onWheelSensitivityChanged: (v) =>
                            setState(() => wheelSensitivity = v),
                        invertWheel: invertWheel,
                        onInvertWheelChanged: (v) =>
                            setState(() => invertWheel = v),
                        cursorSizeDp: cursorSizeDp,
                        onCursorSizeChanged: (v) =>
                            setState(() => cursorSizeDp = v),
                        cursorHaloEnabled: cursorHalo,
                        onCursorHaloChanged: (v) =>
                            setState(() => cursorHalo = v),
                        tapRippleEnabled: tapRipple,
                        onTapRippleChanged: (v) =>
                            setState(() => tapRipple = v),
                        virtualMouseBarVisible: virtualMouseBarVisible,
                        onVirtualMouseBarVisibleChanged: (v) =>
                            setState(() => virtualMouseBarVisible = v),
                        touchSingleFingerPanOnly: touchSingleFingerPanOnly,
                        onTouchSingleFingerPanOnlyChanged: (v) =>
                            setState(() => touchSingleFingerPanOnly = v),
                        touchTwoFingerPanOnly: touchTwoFingerPanOnly,
                        onTouchTwoFingerPanOnlyChanged: (v) =>
                            setState(() => touchTwoFingerPanOnly = v),
                        shortcutBarVisible: shortcutBarVisible,
                        onToggleShortcutBar: (v) =>
                            setState(() => shortcutBarVisible = v),
                        onClose: () {
                          closed++;
                          setState(() => operationsOpen = false);
                        },
                        onCollapseRail: () {},
                        onSelectQuality: (q) => selectedQuality = q,
                        onSelectCustomQuality: (q) => selectedCustomQuality = q,
                        onSelectTargetFps: (f) => selectedFps = f,
                        onToggleTrueColor: (v) => selectedTrueColor = v,
                        onSelectViewStyle: (s) => selectedStyle = s,
                        onResetZoom: () => resetZoomCount++,
                        onSelectDisplay: (idx) => selectedDisplay = idx,
                        onToggleMetrics: () => toggleMetricsCount++,
                        onSelectTouchMode: (v) => setState(() => touchMode = v),
                        onToggleAudio: () => audioToggleCount++,
                        onToggleOrientation: () => toggleOrientationCount++,
                        onToggleCanvasLocked: (v) => canvasLockedValue = v,
                        onToggleViewOnly: (v) => viewOnlyValue = v,
                        onRefreshVideo: () => refreshVideoCount++,
                        onLockScreen: () => lockScreenCount++,
                        onSendCtrlAltDel: () => ctrlAltDelCount++,
                        onDisconnect: () => disconnectCount++,
                      ),
                    ),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    child: AndroidRemoteRail(
                      collapsed: false,
                      operationsOpen: operationsOpen,
                      touchMode: touchMode,
                      onCollapsedChanged: (_) {},
                      onOpenOperations: () =>
                          setState(() => operationsOpen = !operationsOpen),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final panelFinder = find.byKey(AndroidOperationsDrawer.panelKey);
      _expectNoBorderOrDividerIn(tester, panelFinder);
      _expectNoEngineeringJargon(tester);

      // Header + removed legacy cards check.
      expect(find.text('本次连接已使用数据流量'), findsOneWidget);
      expect(find.text('0.43 MB'), findsOneWidget);
      expect(find.text('隐私安全状态良好 · 直连'), findsOneWidget);
      expect(find.text('主力开发机'), findsOneWidget);
      expect(find.text('键盘与快捷键'), findsNothing);
      expect(find.text('操控栏样式'), findsNothing);

      // Strictly 5 quick tiles; legacy strip items removed.
      for (final label in ['退出远控', '旋转屏幕', '声音', '仅观看', '锁定缩放']) {
        expect(find.text(label), findsOneWidget);
      }
      for (final removed in ['发送文本', '粘贴', 'Ctrl+C', 'Alt+Tab', '收起栏']) {
        expect(find.text(removed), findsNothing);
      }

      // Drawer sits strictly left of the 68px black rail.
      final panelRect = tester.getRect(panelFinder);
      final railRect =
          tester.getRect(find.byKey(AndroidRemoteRail.railContainerKey));
      expect(panelRect.width, closeTo(332.0, 0.5));
      expect(railRect.width, closeTo(kAndroidRemoteRailWidth, 0.5));
      expect(panelRect.right, lessThanOrEqualTo(railRect.left + 0.5));

      Rect inkWellRect(String label) {
        final finder = find.ancestor(
          of: find.text(label),
          matching: find.byType(InkWell),
        );
        return tester.getRect(finder.first);
      }

      for (final label in ['退出远控', '旋转屏幕', '声音', '仅观看', '锁定缩放']) {
        final r = inkWellRect(label);
        expect(r.height, greaterThanOrEqualTo(44.0), reason: '$label height');
        expect(r.width, greaterThanOrEqualTo(44.0), reason: '$label width');
      }

      await tester.tap(find.text('退出远控'));
      await tester.tap(find.text('旋转屏幕'));
      await tester.tap(find.text('声音'));
      await tester.tap(find.text('仅观看'));
      await tester.ensureVisible(find.text('锁定缩放'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('锁定缩放'));
      await tester.pump();
      expect(toggleOrientationCount, 1);
      expect(audioToggleCount, 1);
      expect(viewOnlyValue, isTrue);
      expect(canvasLockedValue, isTrue);
      expect(disconnectCount, 1);

      // Standalone [A] 快捷组合键 card.
      expect(find.byKey(AndroidOperationsDrawer.shortcutCardKey), findsOneWidget);
      expect(find.text('快捷组合键'), findsOneWidget);
      await tester.ensureVisible(find.text('快捷组合键'));
      await tester.tap(find.text('快捷组合键'));
      await tester.pump();
      expect(shortcutBarVisible, isTrue);

      // Touch mode: ONLY 2 clean rows (单指直触拖动画面 + 虚拟鼠标, enabled in Touch mode too).
      expect(find.text('屏幕触控'), findsOneWidget);
      expect(find.text('鼠标指针'), findsOneWidget);
      expect(find.text('单指直触拖动画面'), findsOneWidget);
      expect(find.text('虚拟鼠标'), findsOneWidget);
      expect(find.text('指针灵敏度'), findsNothing);
      expect(find.byKey(AndroidOperationsDrawer.moreMouseKeyboardRowKey),
          findsNothing);

      await tester.ensureVisible(find.text('单指直触拖动画面'));
      await tester.tap(find.text('单指直触拖动画面'));
      await tester.ensureVisible(find.text('虚拟鼠标'));
      await tester.tap(find.text('虚拟鼠标'));
      await tester.pump();
      expect(touchSingleFingerPanOnly, isTrue);
      expect(virtualMouseBarVisible, isTrue);

      // Switch to 鼠标指针 mode: ONLY 3 rows on home page (虚拟鼠标, 指针灵敏度, 更多键鼠设置).
      await tester.ensureVisible(find.text('鼠标指针'));
      await tester.tap(find.text('鼠标指针'));
      await tester.pumpAndSettle();
      expect(touchMode, isFalse);
      expect(find.text('单指直触拖动画面'), findsNothing);
      expect(find.text('虚拟鼠标'), findsOneWidget);
      expect(find.text('指针灵敏度'), findsOneWidget);
      expect(find.byKey(AndroidOperationsDrawer.moreMouseKeyboardRowKey),
          findsOneWidget);
      expect(find.text('指针加速曲线'), findsNothing);

      // Navigate into 更多键鼠设置 subpage.
      await tester.ensureVisible(
          find.byKey(AndroidOperationsDrawer.moreMouseKeyboardRowKey));
      await tester.tap(
          find.byKey(AndroidOperationsDrawer.moreMouseKeyboardRowKey));
      await tester.pumpAndSettle();

      expect(find.byKey(AndroidOperationsDrawer.subpageTitleKey), findsOneWidget);
      expect(find.text('键鼠设置'), findsOneWidget);
      _expectNoBorderOrDividerIn(tester, panelFinder);
      _expectNoEngineeringJargon(tester);

      for (final expected in [
        '指针加速曲线',
        '滚轮灵敏度',
        '反转滚轮方向',
        '指针大小',
        '小',
        '中',
        '大',
        '点击微反馈',
        '高对比光标轮廓',
        '双指操作模式',
        '手势指南',
      ]) {
        expect(find.text(expected), findsOneWidget);
      }

      await tester.ensureVisible(find.text('大'));
      await tester.tap(find.text('大'));
      await tester.ensureVisible(find.text('高对比光标轮廓'));
      await tester.tap(find.text('高对比光标轮廓'));
      await tester.ensureVisible(find.text('缩放平移'));
      await tester.tap(find.text('缩放平移'));
      await tester.pump();
      expect(cursorSizeDp, 30.0);
      expect(cursorHalo, isTrue);
      expect(touchTwoFingerPanOnly, isTrue);

      // Navigate back to drawer home.
      await tester.tap(find.byKey(AndroidOperationsDrawer.subpageBackKey));
      await tester.pumpAndSettle();
      expect(find.byKey(AndroidOperationsDrawer.subpageTitleKey), findsNothing);
      expect(find.text('画面与显示'), findsOneWidget);

      // Display card controls.
      await tester.ensureVisible(find.text('屏幕 1'));
      await tester.pumpAndSettle();
      final screen1Rect = inkWellRect('屏幕 1');
      final screen2Rect = inkWellRect('屏幕 2');
      expect(screen1Rect.top, closeTo(screen2Rect.top, 0.5));
      expect(screen2Rect.left, greaterThan(screen1Rect.right));
      expect(screen1Rect.height, greaterThanOrEqualTo(44.0));

      for (final label in [
        '原画',
        '30 帧',
        '90 帧',
        '120 帧',
        '真彩',
        '常规色彩',
        '原始比例',
        '重置缩放',
        '屏幕 2',
        '连接统计',
        '刷新画面',
        '锁定电脑',
        'Ctrl+Alt+Del',
      ]) {
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
      }
      await tester.pump();
      expect(selectedQuality, kRemoteImageQualityBest);
      expect(selectedFps, 120);
      expect(selectedTrueColor, isFalse);
      expect(selectedStyle, kRemoteViewStyleOriginal);
      expect(resetZoomCount, 1);
      expect(selectedDisplay, 1);
      expect(toggleMetricsCount, 1);
      expect(refreshVideoCount, 1);
      expect(lockScreenCount, 1);
      expect(ctrlAltDelCount, 1);

      // Inline custom quality slider.
      await tester.ensureVisible(find.text('自定义'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('自定义'));
      await tester.pumpAndSettle();
      expect(selectedQuality, kRemoteImageQualityCustom);
      final customSliderFinder = find.byWidgetPredicate(
        (w) => w is Slider && w.min == 10.0 && w.max == 100.0,
      );
      expect(customSliderFinder, findsOneWidget);
      await tester.ensureVisible(customSliderFinder);
      await tester.pumpAndSettle();
      final slider = tester.widget<Slider>(customSliderFinder);
      expect(slider.divisions, 18);
      slider.onChanged?.call(65.0);
      await tester.pump();
      expect(selectedCustomQuality, isNull);
      expect(find.text('65%'), findsOneWidget);
      slider.onChangeEnd?.call(65.0);
      await tester.pump();
      expect(selectedCustomQuality, 65);
      slider.onChanged?.call(220.0);
      await tester.pump();
      expect(find.text('100%'), findsOneWidget);
      slider.onChangeEnd?.call(220.0);
      await tester.pump();
      expect(selectedCustomQuality, 100);

      // Tap scrim on left to close drawer.
      await tester.tapAt(const Offset(40, 200));
      await tester.pumpAndSettle();
      expect(closed, 1);
      expect(operationsOpen, isFalse);
    });

    testWidgets(
        'animates 220ms rail collapse/expand, drawer open/close, and subpage horizontal slide + swipe-back',
        (tester) async {
      tester.view.physicalSize = const Size(915, 460);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mods = CodingModifierController();
      addTearDown(mods.dispose);
      var railCollapsed = false;
      var drawerOpen = true;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Stack(
                fit: StackFit.expand,
                children: [
                  const ColoredBox(color: Colors.black),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    left: 0,
                    right: kAndroidRemoteRailWidth,
                    child: AndroidOperationsDrawer(
                      isOpen: drawerOpen,
                      deviceName: '主力开发机',
                      modifierController: mods,
                      touchMode: false,
                      onClose: () => setState(() => drawerOpen = false),
                      onCollapseRail: () =>
                          setState(() => railCollapsed = true),
                      onSelectQuality: (_) {},
                      onSelectViewStyle: (_) {},
                      onToggleMetrics: () {},
                      onToggleCanvasLocked: (_) {},
                      onDisconnect: () {},
                    ),
                  ),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    child: AndroidRemoteRail(
                      collapsed: railCollapsed,
                      operationsOpen: drawerOpen,
                      onCollapsedChanged: (v) =>
                          setState(() => railCollapsed = v),
                      onOpenOperations: () =>
                          setState(() => drawerOpen = !drawerOpen),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // Drawer starts mid-slide and reaches rest at 220ms.
      await tester.pump();
      final panelFinder = find.byKey(AndroidOperationsDrawer.panelKey);
      final initialPanelLeft = tester.getRect(panelFinder).left;
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump();
      final settledPanelLeft = tester.getRect(panelFinder).left;
      expect(settledPanelLeft, lessThan(initialPanelLeft));

      // Navigate into 更多键鼠设置 subpage and swipe right to return.
      await tester.ensureVisible(
        find.byKey(AndroidOperationsDrawer.moreMouseKeyboardRowKey),
      );
      await tester.tap(
        find.byKey(AndroidOperationsDrawer.moreMouseKeyboardRowKey),
      );
      await tester.pump(const Duration(milliseconds: 110));
      expect(
        find.byKey(AndroidOperationsDrawer.subpageTitleKey),
        findsOneWidget,
      );
      await tester.pumpAndSettle();

      await tester.drag(
        find.byKey(AndroidOperationsDrawer.subpageTitleKey),
        const Offset(120, 0),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(AndroidOperationsDrawer.subpageTitleKey),
        findsNothing,
      );
      expect(find.text('画面与显示'), findsOneWidget);

      // Toggle drawer closed via isOpen -> animates 220ms and unmounts overlay.
      final railFinder = find.byKey(AndroidRemoteRail.railContainerKey);
      await tester.tap(
        find.descendant(of: railFinder, matching: find.text('操作')),
      );
      await tester.pump(const Duration(milliseconds: 110));
      expect(panelFinder, findsOneWidget);
      await tester.pumpAndSettle();
      expect(drawerOpen, isFalse);
      expect(panelFinder, findsNothing);

      // Collapse rail -> 220ms slide + press feedback on collapsed pull tab.
      final initialRailLeft = tester.getRect(railFinder).left;
      await tester.drag(railFinder, const Offset(45, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      expect(tester.getRect(railFinder).left, greaterThan(initialRailLeft));
      await tester.pumpAndSettle();
      expect(railCollapsed, isTrue);

      final expandTab = find.byKey(AndroidRemoteRail.expandTabKey);
      expect(expandTab, findsOneWidget);
      final pressGesture =
          await tester.startGesture(tester.getCenter(expandTab));
      await tester.pump(const Duration(milliseconds: 80));
      await pressGesture.up();
      await tester.pumpAndSettle();
      expect(railCollapsed, isFalse);
      _expectNoEngineeringJargon(tester);
    });

    testWidgets(
        'renders compact borderless 远程分辨率 quick-switch with tabular figures, #3B82F6 active highlight, and onSelectResolution callbacks',
        (tester) async {
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mods = CodingModifierController();
      addTearDown(mods.dispose);
      final selectedCalls = <(int, int)>[];
      var currentResolution = const DeskLinkResolutionOption(1920, 1080);
      var currentDisplay = 0;
      late StateSetter hostSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                hostSetState = setState;
                return Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    top: 0,
                    bottom: 0,
                    left: 0,
                    right: kAndroidRemoteRailWidth,
                    child: AndroidOperationsDrawer(
                      deviceName: 'Portrait-Dev-Box',
                      modifierController: mods,
                      displayCount: 2,
                      currentDisplay: currentDisplay,
                      currentResolution: currentResolution,
                      originalResolution:
                          const DeskLinkResolutionOption(3840, 2160),
                      fitLocalResolution:
                          const DeskLinkResolutionOption(2400, 1080),
                      supportedResolutions: const [
                        DeskLinkResolutionOption(1920, 1080),
                        DeskLinkResolutionOption(2560, 1440),
                        DeskLinkResolutionOption(2560, 1440),
                        DeskLinkResolutionOption(1600, 900),
                      ],
                      onSelectResolution: (w, h) {
                        selectedCalls.add((w, h));
                        setState(() {
                          currentResolution = DeskLinkResolutionOption(w, h);
                        });
                      },
                      onClose: () {},
                      onCollapseRail: () {},
                      onSelectQuality: (_) {},
                      onSelectViewStyle: (_) {},
                      onToggleMetrics: () {},
                      onToggleCanvasLocked: (_) {},
                      onDisconnect: () {},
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

      final panelFinder = find.byKey(AndroidOperationsDrawer.panelKey);
      _expectNoBorderOrDividerIn(tester, panelFinder);
      _expectNoEngineeringJargon(tester);
      expect(tester.takeException(), isNull);

      final sectionFinder =
          find.byKey(AndroidOperationsDrawer.resolutionSectionKey);
      expect(sectionFinder, findsOneWidget);
      expect(find.text('远程分辨率'), findsOneWidget);
      expect(find.text('匹配手机'), findsOneWidget);
      expect(find.text('2400x1080'), findsOneWidget);
      expect(find.text('原始分辨率'), findsOneWidget);
      expect(find.text('3840x2160'), findsOneWidget);
      expect(find.text('2K'), findsOneWidget);
      expect(find.text('2560x1440'), findsOneWidget);
      expect(find.text('1080P'), findsOneWidget);
      expect(find.text('1600x900'), findsOneWidget);

      // Tabular figures on resolution dimension text.
      final dimText = tester.widget<Text>(find.text('2400x1080'));
      expect(
        dimText.style?.fontFeatures,
        contains(const FontFeature.tabularFigures()),
      );

      // Active highlight (#3B82F6) matches 1080P initially, inactive chip uses #383A40.
      Color chipColorFor(Finder chipChild) {
        final animated = tester.widget<AnimatedContainer>(
          find.ancestor(
            of: chipChild,
            matching: find.byType(AnimatedContainer),
          ).first,
        );
        return (animated.decoration! as BoxDecoration).color!;
      }

      expect(chipColorFor(find.text('1080P')), const Color(0xFF3B82F6));
      expect(chipColorFor(find.text('匹配手机')), const Color(0xFF383A40));

      // Tap 匹配手机 -> calls onSelectResolution(2400, 1080) & moves #3B82F6 highlight.
      await tester.ensureVisible(
        find.byKey(AndroidOperationsDrawer.resolutionFitLocalChipKey),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(AndroidOperationsDrawer.resolutionFitLocalChipKey),
      );
      await tester.pumpAndSettle();
      expect(selectedCalls.last, (2400, 1080));
      expect(chipColorFor(find.text('匹配手机')), const Color(0xFF3B82F6));
      expect(chipColorFor(find.text('1080P')), const Color(0xFF383A40));

      // Tap 2K preset -> (2560, 1440).
      await tester.ensureVisible(find.text('2K'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2K'));
      await tester.pumpAndSettle();
      expect(selectedCalls.last, (2560, 1440));
      expect(chipColorFor(find.text('2K')), const Color(0xFF3B82F6));

      // Tap 原始分辨率 -> (3840, 2160).
      await tester.ensureVisible(
        find.byKey(AndroidOperationsDrawer.resolutionOriginalChipKey),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(AndroidOperationsDrawer.resolutionOriginalChipKey),
      );
      await tester.pumpAndSettle();
      expect(selectedCalls.last, (3840, 2160));
      expect(chipColorFor(find.text('原始分辨率')), const Color(0xFF3B82F6));

      // Tap 1600x900 custom preset -> (1600, 900).
      await tester.ensureVisible(find.text('1600x900'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1600x900'));
      await tester.pumpAndSettle();
      expect(selectedCalls.last, (1600, 900));

      // All-displays mode hides resolution quick-switch cleanly.
      hostSetState(() => currentDisplay = kAllDisplayValue);
      await tester.pumpAndSettle();
      expect(sectionFinder, findsNothing);
    });

    testWidgets(
        'floating mouse bar, shortcut bar, and PC keyboard animate 180ms appear/disappear without breaking blockedRect or height callbacks',
        (tester) async {
      tester.view.physicalSize = const Size(844, 420);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      var showMouseBar = true;
      var showShortcutBar = true;
      var showPcKeyboard = true;
      final mouseRects = <Rect?>[];
      final shortcutRects = <Rect?>[];
      final keyboardHeights = <double>[];
      late StateSetter hostSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                hostSetState = setState;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    AndroidVirtualMouseBar(
                      visible: showMouseBar,
                      onSendMouse: (_, __) {},
                      onScroll: (_) {},
                      onBlockedRectChanged: mouseRects.add,
                    ),
                    AndroidShortcutFloatingBar(
                      visible: showShortcutBar,
                      onBlockedRectChanged: shortcutRects.add,
                      onDispatchKey: ({
                        required String name,
                        required bool down,
                        required bool press,
                        required bool alt,
                        required bool ctrl,
                        required bool shift,
                        required bool command,
                      }) {},
                    ),
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: AndroidVirtualPcKeyboard(
                        visible: showPcKeyboard,
                        onHeightChanged: keyboardHeights.add,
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

      expect(find.byType(BackdropFilter), findsNothing);
      _expectNoEngineeringJargon(tester);
      expect(mouseRects.last, isNotNull);
      expect(shortcutRects.last, isNotNull);
      expect(keyboardHeights.last, greaterThan(100.0));

      hostSetState(() {
        showMouseBar = false;
        showShortcutBar = false;
        showPcKeyboard = false;
      });
      await tester.pump(const Duration(milliseconds: 90));
      expect(mouseRects.last, isNull);
      expect(shortcutRects.last, isNull);
      expect(keyboardHeights.last, 0.0);
      expect(find.byKey(AndroidVirtualMouseBar.barKey), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.byKey(AndroidVirtualMouseBar.barKey), findsNothing);
      expect(find.byKey(AndroidShortcutFloatingBar.rootKey), findsNothing);
      expect(find.byKey(AndroidVirtualPcKeyboard.rootKey), findsNothing);

      hostSetState(() {
        showMouseBar = true;
        showShortcutBar = true;
        showPcKeyboard = true;
      });
      await tester.pumpAndSettle();
      expect(mouseRects.last, isNotNull);
      expect(shortcutRects.last, isNotNull);
      expect(keyboardHeights.last, greaterThan(100.0));
    });
  });

  group('AndroidKeyboardAccessoryBar & IME rebuild isolation', () {
    testWidgets(
        'renders borderless #1A1C20 accessory bar in priority order and triggers 0 extra ImagePaint rebuilds',
        (tester) async {
      final ffi = _TestFFI();
      final mods = CodingModifierController();
      addTearDown(mods.dispose);

      tester.view.physicalSize = const Size(915, 412);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetViewInsets();
      });

      var imagePaintBuilds = 0;
      var bottomInset = 0.0;
      var keyboardVisible = false;
      var promptSheetOpen = false;
      var hideKeyboardCalls = 0;
      var switchToPcKeyboardCalls = 0;
      var openPromptCalls = 0;
      var interruptCalls = 0;
      var pasteCalls = 0;
      final sentKeys = <String>[];
      final directCombos = <String>[];
      late StateSetter outerSetState;
      late StateSetter innerSetState;

      final cachedVideoLayer = RepaintBoundary(
        key: const ValueKey('desklink-video-rail-ime-test'),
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
            home: StatefulBuilder(
              builder: (context, setState) {
                innerSetState = setState;
                return Scaffold(
                  resizeToAvoidBottomInset: false,
                  body: Stack(
                    fit: StackFit.expand,
                    children: [
                      cachedVideoLayer,
                      if (keyboardVisible && !promptSheetOpen)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: DeskLinkImeInsetPadding(
                            child: AndroidKeyboardAccessoryBar(
                              modifierController: mods,
                              onHideKeyboard: () => hideKeyboardCalls++,
                              onSwitchToPcKeyboard: () =>
                                  switchToPcKeyboardCalls++,
                              onOpenPromptComposer: () => openPromptCalls++,
                              onDispatchKey: ({
                                required String name,
                                required bool down,
                                required bool press,
                                required bool alt,
                                required bool ctrl,
                                required bool shift,
                                required bool command,
                              }) {
                                if (press) {
                                  sentKeys.add('$name:shift=$shift');
                                }
                              },
                              onDirectCombo: (
                                String keyName, {
                                bool ctrl = false,
                                bool alt = false,
                                bool shift = false,
                                bool command = false,
                              }) {
                                directCombos.add(
                                  '$keyName:ctrl=$ctrl:alt=$alt:shift=$shift:cmd=$command',
                                );
                              },
                              onInterrupt: () => interruptCalls++,
                              onPaste: () async => pasteCalls++,
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );

      expect(imagePaintBuilds, 1);
      expect(find.byType(AndroidKeyboardAccessoryBar), findsNothing);

      // Show IME -> accessory bar mounts cleanly above IME inset.
      innerSetState(() => keyboardVisible = true);
      outerSetState(() => bottomInset = 180.0);
      await tester.pump();
      expect(find.byType(AndroidKeyboardAccessoryBar), findsOneWidget);
      expect(imagePaintBuilds, 1);
      _expectNoBorderOrDividerIn(
        tester,
        find.byType(AndroidKeyboardAccessoryBar),
      );

      // Animate viewInsets across multiple frames -> 0 extra ImagePaint rebuilds.
      for (final inset in [210.0, 250.0, 190.0, 140.0, 180.0]) {
        outerSetState(() => bottomInset = inset);
        await tester.pump();
      }
      expect(imagePaintBuilds, 1);

      // Verify left-to-right priority order:
      // [PC全键盘] [多行] [Esc] [Tab] [Ctrl] [Alt] [Shift] [Win] [←↑↓→] [粘贴] [收起]
      final priorityFinders = <Finder>[
        find.byKey(AndroidKeyboardAccessoryBar.pcKeyboardKey),
        find.byKey(AndroidKeyboardAccessoryBar.multilineInputKey),
        find.text('Esc'),
        find.text('Tab'),
        find.text('Ctrl'),
        find.text('Alt'),
        find.text('Shift'),
        find.text('Win'),
        find.byTooltip('←'),
        find.byTooltip('↑'),
        find.byTooltip('↓'),
        find.byTooltip('→'),
        find.byKey(AndroidKeyboardAccessoryBar.pasteKey),
        find.byKey(AndroidKeyboardAccessoryBar.hideKeyboardKey),
      ];
      double prevLeft = -1.0;
      for (final f in priorityFinders) {
        final left = tester.getRect(f).left;
        expect(left, greaterThan(prevLeft));
        prevLeft = left;
      }

      // Verify >=44dp touch height on keycaps.
      for (final f in [
        find.byKey(AndroidKeyboardAccessoryBar.pcKeyboardKey),
        find.byKey(AndroidKeyboardAccessoryBar.multilineInputKey),
        find.byKey(AndroidKeyboardAccessoryBar.pasteKey),
        find.byKey(AndroidKeyboardAccessoryBar.hideKeyboardKey),
      ]) {
        final rect = tester.getRect(f);
        expect(rect.height, greaterThanOrEqualTo(44.0));
        expect(rect.width, greaterThanOrEqualTo(44.0));
      }

      for (final label in [
        'Esc',
        'Tab',
        'Ctrl',
        'Enter',
        '^C',
        '粘贴',
        'Ctrl+C',
        'Ctrl+V',
        'Ctrl+Z',
        'Ctrl+A',
        'Ctrl+S',
        'Del',
      ]) {
        await tester.ensureVisible(find.text(label));
        final rect = tester.getRect(
          find.ancestor(of: find.text(label), matching: find.byType(InkWell)).first,
        );
        expect(rect.height, greaterThanOrEqualTo(44.0), reason: '$label height');
        expect(rect.width, greaterThanOrEqualTo(44.0), reason: '$label width');
      }

      final backspaceFinder = find.byIcon(Icons.backspace_outlined);
      expect(backspaceFinder, findsOneWidget);
      await tester.ensureVisible(backspaceFinder);
      final backRect = tester.getRect(
        find.ancestor(of: backspaceFinder, matching: find.byType(InkWell)).first,
      );
      final ctrlCRect = tester.getRect(
        find.ancestor(of: find.text('^C'), matching: find.byType(InkWell)).first,
      );
      expect(ctrlCRect.left - backRect.right, greaterThanOrEqualTo(10.0));

      // Verify interactions + sticky modifier integration + PC全键盘 + secondary combos.
      await tester.ensureVisible(
          find.byKey(AndroidKeyboardAccessoryBar.pcKeyboardKey));
      await tester.tap(find.byKey(AndroidKeyboardAccessoryBar.pcKeyboardKey));
      await tester.ensureVisible(
          find.byKey(AndroidKeyboardAccessoryBar.hideKeyboardKey));
      await tester.tap(find.byKey(AndroidKeyboardAccessoryBar.hideKeyboardKey));
      await tester.ensureVisible(
          find.byKey(AndroidKeyboardAccessoryBar.multilineInputKey));
      await tester.tap(
          find.byKey(AndroidKeyboardAccessoryBar.multilineInputKey));
      await tester.ensureVisible(find.text('Shift'));
      await tester.tap(find.text('Shift'));
      await tester.ensureVisible(find.text('Enter'));
      await tester.tap(find.text('Enter'));
      await tester.ensureVisible(find.text('^C'));
      await tester.tap(find.text('^C'));
      await tester.ensureVisible(find.text('粘贴'));
      await tester.tap(find.text('粘贴'));
      await tester.ensureVisible(find.text('Ctrl+Z'));
      await tester.tap(find.text('Ctrl+Z'));
      await tester.ensureVisible(find.text('Del'));
      await tester.tap(find.text('Del'));
      await tester.pump();

      expect(switchToPcKeyboardCalls, 1);
      expect(hideKeyboardCalls, 1);
      expect(openPromptCalls, 1);
      expect(interruptCalls, 1);
      expect(pasteCalls, 1);
      expect(sentKeys, ['VK_RETURN:shift=true']);
      expect(directCombos, [
        'VK_Z:ctrl=true:alt=false:shift=false:cmd=false',
        'VK_DELETE:ctrl=false:alt=false:shift=false:cmd=false',
      ]);
      expect(mods.shiftArmed, isFalse);

      // Verify long-press auto-repeat (350ms initial delay, 65ms repeat interval) on ← and ⌫.
      sentKeys.clear();
      final leftArrowFinder = find.byTooltip('←');
      await tester.ensureVisible(leftArrowFinder);
      final leftGesture =
          await tester.startGesture(tester.getCenter(leftArrowFinder));
      await tester.pump(const Duration(milliseconds: 340));
      expect(sentKeys, isEmpty);
      await tester.pump(const Duration(milliseconds: 20));
      expect(sentKeys, ['VK_LEFT:shift=false']);
      await tester.pump(const Duration(milliseconds: 130));
      expect(sentKeys.length, greaterThanOrEqualTo(3));
      await leftGesture.up();
      await tester.pump();
      final countAfterUp = sentKeys.length;
      await tester.pump(const Duration(milliseconds: 150));
      expect(sentKeys.length, countAfterUp);

      sentKeys.clear();
      await tester.ensureVisible(backspaceFinder);
      final backGesture =
          await tester.startGesture(tester.getCenter(backspaceFinder));
      await tester.pump(const Duration(milliseconds: 355));
      await tester.pump(const Duration(milliseconds: 70));
      await backGesture.up();
      await tester.pump();
      expect(sentKeys.where((k) => k == 'VK_BACK:shift=false').length,
          greaterThanOrEqualTo(2));

      // Opening PromptSenderSheet hides the accessory bar immediately.
      innerSetState(() => promptSheetOpen = true);
      await tester.pump();
      expect(find.byType(AndroidKeyboardAccessoryBar), findsNothing);
      expect(imagePaintBuilds, 1);
    });
  });
}
