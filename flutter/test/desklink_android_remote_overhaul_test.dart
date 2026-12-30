import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/android_pointer_engine.dart';
import 'package:flutter_hbb/desklink/android_remote_rail.dart';
import 'package:flutter_hbb/desklink/android_virtual_mouse_bar.dart';
import 'package:flutter_hbb/desklink/android_virtual_pc_keyboard.dart';
import 'package:flutter_hbb/desklink/desklink_connection_stage.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desktop/pages/remote_tab_page.dart';
import 'package:flutter_hbb/generated_bridge.dart' show EventToUI, RustdeskImpl;
import 'package:flutter_hbb/mobile/pages/remote_page.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/image.dart';
import 'package:flutter_keyboard_visibility/flutter_keyboard_visibility.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

class _OverhaulBinding extends Fake implements RustdeskImpl {
  final List<Map<String, dynamic>> mouseEvents = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> pointerEvents = <Map<String, dynamic>>[];
  final List<String> imageQualityCalls = <String>[];
  final List<String> closedSessions = <String>[];
  final Map<String, String> localOptions = <String, String>{};
  final Map<String, String> localFlutterOptions = <String, String>{};
  final Map<String, bool> toggleOptions = <String, bool>{};

  String viewStyle = kRemoteViewStyleAdaptive;
  String scrollStyle = kRemoteScrollStyleAuto;
  String imageQuality = kRemoteImageQualityBalanced;
  int customImageQuality = 80;
  int targetFps = 60;

  @override
  String translate({
    required String name,
    required String locale,
    dynamic hint,
  }) =>
      name;

  @override
  bool isDisableAb({dynamic hint}) => false;

  @override
  bool isDisableAccount({dynamic hint}) => false;

  @override
  bool isDisableGroupPanel({dynamic hint}) => false;

  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  bool isOutgoingOnly({dynamic hint}) => false;

  @override
  String mainGetAppNameSync({dynamic hint}) => 'XX Link';

  @override
  int versionToNumber({required String v, dynamic hint}) {
    final parts = v.split('.');
    if (parts.length < 3) return 10408;
    final major = int.tryParse(parts[0]) ?? 1;
    final minor = int.tryParse(parts[1]) ?? 4;
    final patch = int.tryParse(parts[2]) ?? 8;
    return major * 10000 + minor * 100 + patch;
  }

  @override
  String mainGetLocalOption({required String key, dynamic hint}) {
    if (key == kOptionKeepAwakeDuringOutgoingSessions) {
      return 'N';
    }
    return localOptions[key] ?? '';
  }

  @override
  Future<void> mainSetLocalOption({
    required String key,
    required String value,
    dynamic hint,
  }) async {
    localOptions[key] = value;
  }

  @override
  Future<void> mainSetOption({
    required String key,
    required String value,
    dynamic hint,
  }) async {}

  @override
  String mainGetCommonSync({required String key, dynamic hint}) => '0';

  @override
  String mainGetOptionSync({required String key, dynamic hint}) => '';

  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';

  @override
  String mainGetUserDefaultOption({required String key, dynamic hint}) => '';

  @override
  String mainGetPeerOptionSync({
    required String id,
    required String key,
    dynamic hint,
  }) =>
      '';

  @override
  Future<void> mainSetPeerOption({
    required String id,
    required String key,
    required String value,
    dynamic hint,
  }) async {}

  @override
  String mainGetPeerFlutterOptionSync({
    required String id,
    required String k,
    dynamic hint,
  }) =>
      '';

  @override
  void mainSetPeerFlutterOptionSync({
    required String id,
    required String k,
    required String v,
    dynamic hint,
  }) {}

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) =>
      localFlutterOptions[k] ?? '';

  @override
  Future<void> setLocalFlutterOption({
    required String k,
    required String v,
    dynamic hint,
  }) async {
    localFlutterOptions[k] = v;
  }

  @override
  bool mainGetUseTextureRender({dynamic hint}) => false;

  @override
  bool mainHasGpuTextureRender({dynamic hint}) => false;

  @override
  bool mainHasFileClipboard({dynamic hint}) => false;

  @override
  bool mainCurrentIsWayland({dynamic hint}) => false;

  @override
  String mainGetDisplays({dynamic hint}) => '[]';

  @override
  int getNextTextureKey({dynamic hint}) => 1;

  @override
  void sessionRegisterPixelbufferTexture({
    required UuidValue sessionId,
    required int display,
    required int ptr,
    dynamic hint,
  }) {}

  @override
  Future<String> mainGetConnectStatus({dynamic hint}) async =>
      '{"status_num":0}';

  @override
  Future<String> mainGetTemporaryPassword({dynamic hint}) async => '';

  @override
  Future<String> mainGetOption({required String key, dynamic hint}) async => '';

  @override
  String mainGetDefaultKeyboardShortcuts({dynamic hint}) => '[]';

  @override
  void mainReloadKeyboardShortcuts({dynamic hint}) {}

  @override
  int peerGetSessionsCount({
    required String id,
    required int connType,
    dynamic hint,
  }) =>
      1;

  @override
  String sessionAddSync({
    required UuidValue sessionId,
    required String id,
    required bool isFileTransfer,
    required bool isViewCamera,
    required bool isPortForward,
    required bool isRdp,
    required bool isTerminal,
    required String switchUuid,
    required bool forceRelay,
    required String password,
    required bool isSharedPassword,
    String? connToken,
    required String loginMethod,
    dynamic hint,
  }) =>
      '';

  @override
  Stream<EventToUI> sessionStart({
    required UuidValue sessionId,
    required String id,
    dynamic hint,
  }) =>
      const Stream<EventToUI>.empty();

  @override
  Stream<EventToUI> sessionStartWithDisplays({
    required UuidValue sessionId,
    required String id,
    required Int32List displays,
    dynamic hint,
  }) =>
      const Stream<EventToUI>.empty();

  @override
  Future<void> sessionClose({
    required UuidValue sessionId,
    dynamic hint,
  }) async {
    closedSessions.add(sessionId.uuid);
  }

  @override
  Future<void> sessionSetSize({
    required UuidValue sessionId,
    required int display,
    required int width,
    required int height,
    dynamic hint,
  }) async {}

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
  Future<String?> sessionGetImageQuality({
    required UuidValue sessionId,
    dynamic hint,
  }) async =>
      imageQuality;

  @override
  Future<void> sessionSetImageQuality({
    required UuidValue sessionId,
    required String value,
    dynamic hint,
  }) async {
    imageQuality = value;
    imageQualityCalls.add(value);
  }

  @override
  Future<Int32List?> sessionGetCustomImageQuality({
    required UuidValue sessionId,
    dynamic hint,
  }) async =>
      Int32List.fromList(<int>[customImageQuality]);

  @override
  Future<void> sessionSetCustomImageQuality({
    required UuidValue sessionId,
    required int value,
    dynamic hint,
  }) async {
    customImageQuality = value;
  }

  @override
  Future<String?> sessionGetOption({
    required UuidValue sessionId,
    required String arg,
    dynamic hint,
  }) async {
    if (arg == 'custom-fps') return '$targetFps';
    return null;
  }

  @override
  Future<void> sessionSetCustomFps({
    required UuidValue sessionId,
    required int fps,
    dynamic hint,
  }) async {
    targetFps = fps;
  }

  @override
  Future<bool?> sessionGetToggleOption({
    required UuidValue sessionId,
    required String arg,
    dynamic hint,
  }) async =>
      toggleOptions[arg] ?? false;

  @override
  bool sessionGetToggleOptionSync({
    required UuidValue sessionId,
    required String arg,
    dynamic hint,
  }) =>
      toggleOptions[arg] ?? false;

  @override
  Future<void> sessionToggleOption({
    required UuidValue sessionId,
    required String value,
    dynamic hint,
  }) async {
    toggleOptions[value] = !(toggleOptions[value] ?? false);
  }

  @override
  Future<void> sessionPeerOption({
    required UuidValue sessionId,
    required String name,
    required String value,
    dynamic hint,
  }) async {}

  @override
  Future<void> sessionChangePreferCodec({
    required UuidValue sessionId,
    dynamic hint,
  }) async {}

  @override
  Future<String> sessionAlternativeCodecs({
    required UuidValue sessionId,
    dynamic hint,
  }) async =>
      '{}';

  @override
  bool sessionGetIsRecording({
    required UuidValue sessionId,
    dynamic hint,
  }) =>
      false;

  @override
  String? sessionGetCommonSync({
    required UuidValue sessionId,
    required String key,
    required String param,
    dynamic hint,
  }) =>
      null;

  @override
  String? sessionGetConnToken({
    required UuidValue sessionId,
    dynamic hint,
  }) =>
      null;

  @override
  String? sessionGetReverseMouseWheelSync({
    required UuidValue sessionId,
    dynamic hint,
  }) =>
      '';

  @override
  Future<void> sessionSetReverseMouseWheel({
    required UuidValue sessionId,
    required String value,
    dynamic hint,
  }) async {}

  @override
  bool sessionIsMultiUiSession({
    required UuidValue sessionId,
    dynamic hint,
  }) =>
      false;

  @override
  bool sessionIsKeyboardModeSupported({
    required UuidValue sessionId,
    required String mode,
    dynamic hint,
  }) =>
      false;

  @override
  String sessionGetDisplaysAsIndividualWindows({
    required UuidValue sessionId,
    dynamic hint,
  }) =>
      'N';

  @override
  String sessionGetUseAllMyDisplaysForTheRemoteSession({
    required UuidValue sessionId,
    dynamic hint,
  }) =>
      'N';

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
  Future<int?> sessionGetTrackpadSpeed({
    required UuidValue sessionId,
    dynamic hint,
  }) async =>
      null;

  @override
  Future<String?> sessionGetKeyboardMode({
    required UuidValue sessionId,
    dynamic hint,
  }) async =>
      'legacy';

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
  }) async {
    pointerEvents.add(jsonDecode(msg) as Map<String, dynamic>);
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
  }) async {}

  @override
  Future<void> sessionInputString({
    required UuidValue sessionId,
    required String value,
    dynamic hint,
  }) async {}

  @override
  Future<void> sessionHandleFlutterKeyEvent({
    required UuidValue sessionId,
    required String character,
    required int usbHid,
    required int lockModes,
    required bool downOrUp,
    dynamic hint,
  }) async {}

  @override
  Future<void> sessionHandleFlutterRawKeyEvent({
    required UuidValue sessionId,
    required String name,
    required int platformCode,
    required int positionCode,
    required int lockModes,
    required bool downOrUp,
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
  Future<void> sessionRefresh({
    required UuidValue sessionId,
    required int display,
    dynamic hint,
  }) async {}

  @override
  Future<void> sessionLockScreen({
    required UuidValue sessionId,
    dynamic hint,
  }) async {}

  @override
  Future<void> sessionCtrlAltDel({
    required UuidValue sessionId,
    dynamic hint,
  }) async {}

  @override
  Future<void> sessionRequestVoiceCall({
    required UuidValue sessionId,
    dynamic hint,
  }) async {}

  @override
  Future<void> sessionCloseVoiceCall({
    required UuidValue sessionId,
    dynamic hint,
  }) async {}

  @override
  Future<void> sessionChangeResolution({
    required UuidValue sessionId,
    required int display,
    required int width,
    required int height,
    dynamic hint,
  }) async {}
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

class _LocalTestFFI extends Fake implements FFI {
  @override
  final UuidValue sessionId = const Uuid().v4obj();

  @override
  final String id = 'peer-overhaul-unit';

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
    imageModel.dispose();
    qualityMonitorModel.dispose();
  }
}

class _SpyDrawImageCall {
  final Offset offset;
  final FilterQuality filterQuality;
  const _SpyDrawImageCall(this.offset, this.filterQuality);
}

class _SpyImageCanvas extends Fake implements Canvas {
  final List<_SpyDrawImageCall> draws = <_SpyDrawImageCall>[];

  @override
  void scale(double sx, [double? sy]) {}

  @override
  void drawImage(ui.Image image, Offset offset, Paint paint) {
    draws.add(_SpyDrawImageCall(offset, paint.filterQuality));
  }
}

Future<ui.Image> _makeTestImage(int width, int height) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFF141518),
  );
  final picture = recorder.endRecording();
  return picture.toImage(width, height);
}

Future<_OverhaulBinding> _installAndroidRemoteEnv(WidgetTester tester) async {
  final prevIsTest = isTest;
  final prevIsMobile = isMobile;
  final prevOverrideIsAndroid = debugOverrideIsAndroid;

  final binding = _OverhaulBinding();
  platformFFI.setBindingForTesting(binding);
  isTest = true;
  isMobile = true;
  debugOverrideIsAndroid = true;
  KeyboardVisibilityTesting.setVisibilityForTesting(false);

  const channels = <String>[
    'mChannel',
    'texture_rgba_renderer',
    'org.rustdesk.rustdesk/side_buttons',
    'org.rustdesk.rustdesk/host',
    'com.desklink.app/network',
  ];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in channels) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
      if (name == 'texture_rgba_renderer') return -1;
      if (name == 'mChannel') return false;
      return null;
    });
  }

  tester.view.physicalSize = const Size(915, 412);
  tester.view.devicePixelRatio = 1.0;

  if (Get.isRegistered<FFI>()) {
    await Get.find<FFI>().close();
    Get.delete<FFI>(force: true);
  }
  await initGlobalFFI();

  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    KeyboardVisibilityTesting.setVisibilityForTesting(false);
    if (Get.isRegistered<FFI>()) {
      await Get.find<FFI>().close();
      Get.delete<FFI>(force: true);
    }
    for (final name in channels) {
      messenger.setMockMethodCallHandler(MethodChannel(name), null);
    }
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.view.resetViewInsets();
    debugOverrideIsAndroid = prevOverrideIsAndroid;
    isMobile = prevIsMobile;
    isTest = prevIsTest;
  });

  return binding;
}

Widget _wrapRemotePage(Widget child) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<FfiModel>.value(value: gFFI.ffiModel),
      ChangeNotifierProvider<ImageModel>.value(value: gFFI.imageModel),
      ChangeNotifierProvider<CursorModel>.value(value: gFFI.cursorModel),
      ChangeNotifierProvider<CanvasModel>.value(value: gFFI.canvasModel),
      ChangeNotifierProvider<PeerTabModel>.value(value: gFFI.peerTabModel),
    ],
    child: MaterialApp(
      navigatorKey: globalKey,
      theme: DeskLinkTheme.applyThemeDefaults(MyTheme.darkTheme),
      home: child,
    ),
  );
}

Future<void> _connectSessionWithFirstFrame(
  WidgetTester tester,
  ui.Image img, {
  int width = 1920,
  int height = 1080,
}) async {
  gFFI.ffiModel.pi.platform = kPeerPlatformWindows;
  gFFI.ffiModel.pi.version = '1.4.8';
  gFFI.ffiModel.pi.displays.clear();
  gFFI.ffiModel.pi.displays.add(Display()
    ..width = width
    ..height = height);
  gFFI.ffiModel.pi.isSet.value = true;
  await gFFI.imageModel.update(img);
  await gFFI.ffiModel.updateCurDisplay(gFFI.sessionId);
  await gFFI.onEvent2UIRgba();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. P0 Android Gray-Screen Regression (RemotePage)', () {
    testWidgets(
        'renders DeskLinkConnectionStage with null bottomNavigationBar, transitions to #000000 canvas + AndroidRemoteRail, handles controls/reconnecting, and disposes cleanly',
        (tester) async {
      await _installAndroidRemoteEnv(tester);

      await tester.pumpWidget(
        _wrapRemotePage(RemotePage(id: '123456789')),
      );
      await tester.pump();
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.byType(DeskLinkConnectionStage), findsOneWidget);

      final scaffold = tester.widget<Scaffold>(
        find.descendant(
          of: find.byType(RemotePage),
          matching: find.byType(Scaffold),
        ),
      );
      expect(scaffold.bottomNavigationBar, isNull);
      expect(scaffold.backgroundColor, const Color(0xFF000000));

      // Transition to connected with first decoded frame.
      final img = (await tester.runAsync(() => _makeTestImage(1920, 1080)))!;
      await _connectSessionWithFirstFrame(tester, img);

      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.byType(DeskLinkConnectionStage), findsNothing);
      expect(find.byType(AndroidRemoteRail), findsOneWidget);

      // Remote canvas uses pure OLED #000000 containers (not legacy #212121).
      expect(
        find.descendant(
          of: find.byType(RemotePage),
          matching: find.byWidgetPredicate(
            (w) => w is Container && w.color == const Color(0xFF000000),
          ),
        ),
        findsWidgets,
      );
      expect(
        find.descendant(
          of: find.byType(RemotePage),
          matching: find.byWidgetPredicate(
            (w) => w is Container && w.color == MyTheme.canvasColor,
          ),
        ),
        findsNothing,
      );

      // Open & interact inside AndroidOperationsDrawer.
      await tester.tap(find.text('操作'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 280));
      expect(find.byKey(AndroidOperationsDrawer.panelKey), findsOneWidget);

      // Toggle AndroidVirtualMouseBar on & off.
      await tester.tap(find.text('虚拟鼠标'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(find.byKey(AndroidVirtualMouseBar.barKey), findsOneWidget);

      await tester.tap(find.text('虚拟鼠标'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(find.byKey(AndroidVirtualMouseBar.barKey), findsNothing);

      // Toggle touch mode -> screen touch -> mouse pointer.
      expect(gFFI.ffiModel.touchMode, isFalse);
      await tester.tap(find.text('屏幕触控'));
      await tester.pump();
      expect(gFFI.ffiModel.touchMode, isTrue);
      await tester.tap(find.text('鼠标指针'));
      await tester.pump();
      expect(gFFI.ffiModel.touchMode, isFalse);

      // Close operations drawer via scrim tap.
      await tester.tapAt(const Offset(40, 200));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 280));
      expect(find.byKey(AndroidOperationsDrawer.panelKey), findsNothing);

      // Toggle AndroidVirtualPcKeyboard via keyboard rail -> IME accessory -> PC keyboard.
      await tester.tap(find.text('键盘'));
      await tester.pump(const Duration(milliseconds: 80));
      KeyboardVisibilityTesting.setVisibilityForTesting(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        find.byKey(AndroidKeyboardAccessoryBar.pcKeyboardKey),
        findsOneWidget,
      );
      await tester.tap(find.byKey(AndroidKeyboardAccessoryBar.pcKeyboardKey));
      KeyboardVisibilityTesting.setVisibilityForTesting(false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      expect(find.byKey(AndroidVirtualPcKeyboard.rootKey), findsOneWidget);

      // Close & re-open virtual PC keyboard cleanly.
      await tester.tap(find.byKey(AndroidVirtualPcKeyboard.closeKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      expect(find.byKey(AndroidVirtualPcKeyboard.rootKey), findsNothing);

      await tester.tap(find.text('键盘'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      expect(find.byKey(AndroidVirtualPcKeyboard.rootKey), findsOneWidget);

      await tester.tap(find.byKey(AndroidVirtualPcKeyboard.closeKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      expect(find.byKey(AndroidVirtualPcKeyboard.rootKey), findsNothing);

      // Enter & exit reconnecting cleanly.
      gFFI.ffiModel.waitForFirstImage.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(DeskLinkReconnectingBanner), findsOneWidget);

      gFFI.ffiModel.waitForFirstImage.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(DeskLinkReconnectingBanner), findsNothing);

      // Drain any active 3s toast / 2.5s gesture-hint timers before teardown.
      await tester.pump(const Duration(seconds: 3));

      // Dispose cleanly with 0 exceptions.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('2. Landscape DeskLinkConnectionStage (800x360)', () {
    testWidgets(
        'renders all 4 phases and tappable Cancel button inside 800x360 viewport with 0 overflow or scroll',
        (tester) async {
      tester.view.physicalSize = const Size(800, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      var cancels = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
          home: Scaffold(
            body: DeskLinkConnectionStage(
              deviceName: '研发工作站',
              peerId: '123456789',
              phase: DeskLinkConnectionPhase.establishingChannel,
              transportHint: 'Tailscale',
              statusDetail: '正在与远程设备完成握手确认',
              slowHintDelay: Duration.zero,
              animate: false,
              onCancel: () => cancels++,
              onRetryRelay: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      for (final phase in DeskLinkConnectionPhase.values) {
        expect(find.text(phase.title), findsOneWidget);
      }

      final cancelFinder = find.text(DeskLinkLabels.cancelConnect);
      expect(cancelFinder, findsOneWidget);
      final cancelRect = tester.getRect(cancelFinder);
      expect(cancelRect.left, greaterThanOrEqualTo(0.0));
      expect(cancelRect.top, greaterThanOrEqualTo(0.0));
      expect(cancelRect.right, lessThanOrEqualTo(800.0));
      expect(cancelRect.bottom, lessThanOrEqualTo(360.0));

      await tester.tap(cancelFinder);
      await tester.pump();
      expect(cancels, 1);
      expect(tester.takeException(), isNull);
    });
  });

  group('3. Right-Rail-Aware Android CanvasModel Fit & CursorModel Center Init',
      () {
    test(
        'CanvasModel fits/centers inside androidEffectiveViewportWidth (892.0) and expands when occlusion returns to 0.0',
        () async {
      final binding = _OverhaulBinding();
      platformFFI.setBindingForTesting(binding);

      final ffi = _LocalTestFFI();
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
      expect(canvas.scale, closeTo(0.5, 1e-6));

      // Apply 68px right-rail occlusion -> effectiveWidth = 892.0.
      canvas.updateAndroidPanOcclusion(rightRailOcclusion: 68.0);
      expect(canvas.androidRightRailOcclusion, closeTo(68.0, 1e-6));
      expect(canvas.androidEffectiveViewportWidth, closeTo(892.0, 1e-6));
      expect(canvas.fitScale, closeTo(892.0 / 1920.0, 1e-6));
      expect(canvas.scale, closeTo(892.0 / 1920.0, 1e-6));
      expect(canvas.x, closeTo(0.0, 1e-6));
      expect(canvas.x + 1920.0 * canvas.scale, lessThanOrEqualTo(892.0 + 1e-6));

      // Narrower remote aspect ratio (1280x1024): centers horizontally inside 0..892.
      ffi.ffiModel.pi.displays[0] = Display()
        ..width = 1280
        ..height = 1024;
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);
      final narrowScale = 540.0 / 1024.0;
      final narrowWidth = 1280.0 * narrowScale; // 675.0
      expect(canvas.scale, closeTo(narrowScale, 1e-6));
      expect(canvas.x, closeTo((892.0 - narrowWidth) * 0.5, 1e-6));
      expect(canvas.x + narrowWidth, lessThanOrEqualTo(892.0 + 1e-6));

      // Restore 1920x1080 and collapse rail occlusion -> expands back to 960.0 / 0.5.
      ffi.ffiModel.pi.displays[0] = Display()
        ..width = 1920
        ..height = 1080;
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);
      canvas.updateAndroidPanOcclusion(rightRailOcclusion: 0.0);
      expect(canvas.androidEffectiveViewportWidth, closeTo(960.0, 1e-6));
      expect(canvas.fitScale, closeTo(0.5, 1e-6));
      expect(canvas.scale, closeTo(0.5, 1e-6));
      expect(canvas.x, closeTo(0.0, 1e-6));
    });

    test(
        'CursorModel initializes to displayRect.center from (-10000, -10000) on Android while Desktop stays unchanged',
        () async {
      final binding = _OverhaulBinding();
      platformFFI.setBindingForTesting(binding);

      final androidFfi = _LocalTestFFI();
      addTearDown(androidFfi.cleanup);
      androidFfi.canvasModel.debugIsAndroid = true;
      androidFfi.canvasModel.debugIsMobile = true;
      androidFfi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(960, 540));
      androidFfi.ffiModel.pi.isSet.value = true;
      androidFfi.ffiModel.pi.displays.add(Display()
        ..x = 100
        ..y = 200
        ..width = 1920
        ..height = 1080);

      expect(androidFfi.cursorModel.offset, const Offset(-10000, -10000));
      await androidFfi.ffiModel.updateCurDisplay(androidFfi.sessionId);
      expect(androidFfi.cursorModel.offset, const Offset(1060, 740));

      // Desktop (debugIsAndroid = false) keeps legacy updateCurDisplay / updateDisplayOrigin behavior.
      final desktopFfi = _LocalTestFFI();
      addTearDown(desktopFfi.cleanup);
      desktopFfi.canvasModel.debugIsAndroid = false;
      desktopFfi.canvasModel.debugIsMobile = false;
      desktopFfi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(960, 540));
      desktopFfi.ffiModel.pi.isSet.value = true;
      desktopFfi.ffiModel.pi.displays.add(Display()
        ..x = 100
        ..y = 200
        ..width = 1920
        ..height = 1080);

      expect(desktopFfi.cursorModel.offset, const Offset(-10000, -10000));
      await desktopFfi.ffiModel.updateCurDisplay(desktopFfi.sessionId);
      expect(desktopFfi.cursorModel.offset, const Offset(-10000, -10000));
      desktopFfi.cursorModel.updateDisplayOrigin(100, 200);
      expect(desktopFfi.cursorModel.offset, const Offset(101, 201));

      // Android preserves centered cursor when origin is unchanged.
      androidFfi.cursorModel.updateDisplayOrigin(100, 200);
      expect(androidFfi.cursorModel.offset, const Offset(1060, 740));
    });
  });

  group('4. AndroidPointerEngine Cursor-Anchored Ripple & Pinch Zoom Callback',
      () {
    testWidgets(
        'Mouse mode anchors tap ripple & long-press halo to getCursorScreenPosition, Touch mode uses finger coordinates, and pinch emits live scale then null on lift/cancel',
        (tester) async {
      final binding = _OverhaulBinding();
      platformFFI.setBindingForTesting(binding);
      final ffi = _LocalTestFFI();
      addTearDown(ffi.cleanup);

      final img = (await tester.runAsync(() => _makeTestImage(1920, 960)))!;
      addTearDown(img.dispose);
      ffi.imageModel.setImageForTest(img);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.platform = kPeerPlatformWindows;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 1920
        ..height = 960);
      ffi.canvasModel.debugIsAndroid = true;
      ffi.canvasModel.debugIsMobile = true;
      ffi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(960, 480));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);

      var cursorScreenPos = const Offset(520, 260);
      var touchMode = false;
      final ripples = <Offset>[];
      final halos = <(Offset, bool)>[];
      final pinchScales = <double?>[];
      late StateSetter hostSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                hostSetState = setState;
                return AndroidPointerEngine(
                  ffi: ffi,
                  config: AndroidPointerEngineConfig(touchMode: touchMode),
                  onTapRipple: ripples.add,
                  onLongPressHalo: (pos, active) => halos.add((pos, active)),
                  getCursorScreenPosition: () => cursorScreenPos,
                  onPinchZoomScaleChanged: pinchScales.add,
                  child: const SizedBox(width: 960, height: 480),
                );
              },
            ),
          ),
        ),
      );

      // Mouse mode single tap -> ripple at cursorScreenPos, NOT finger (120, 140).
      final tap1 = await tester.startGesture(const Offset(120, 140), pointer: 1);
      await tap1.up();
      await tester.pump();
      expect(ripples, [const Offset(520, 260)]);

      // Mouse mode long-press -> halo activates & drags at cursorScreenPos, then clears.
      final hold = await tester.startGesture(const Offset(140, 160), pointer: 2);
      await tester.pump(const Duration(milliseconds: 260));
      expect(halos, [(const Offset(520, 260), true)]);

      cursorScreenPos = const Offset(540, 275);
      await hold.moveBy(const Offset(20, 15));
      await tester.pump();
      expect(halos.last, (const Offset(540, 275), true));

      await hold.up();
      await tester.pump();
      expect(halos.last, (const Offset(540, 275), false));

      // Touch mode -> tap ripple and long-press right-click use finger coordinates.
      ripples.clear();
      hostSetState(() => touchMode = true);
      await tester.pump();

      final touchTap =
          await tester.startGesture(const Offset(210, 190), pointer: 3);
      await touchTap.up();
      await tester.pump();
      expect(ripples, [const Offset(210, 190)]);

      ripples.clear();
      final touchHold =
          await tester.startGesture(const Offset(230, 200), pointer: 4);
      await tester.pump(const Duration(milliseconds: 410));
      await touchHold.up();
      await tester.pump();
      expect(ripples, [const Offset(230, 200)]);

      // Pinch zoom emits live scales during pinch and null on lift.
      pinchScales.clear();
      final z1 = await tester.startGesture(const Offset(260, 240), pointer: 5);
      final z2 = await tester.startGesture(const Offset(660, 240), pointer: 6);
      await z1.moveTo(const Offset(244, 240));
      await z2.moveTo(const Offset(676, 240));
      await z1.moveTo(const Offset(228, 240));
      await z2.moveTo(const Offset(692, 240));
      await z1.moveTo(const Offset(220, 240));
      await z2.moveTo(const Offset(700, 240));
      await tester.pump();
      expect(pinchScales, isNotEmpty);
      expect(pinchScales.last, closeTo(ffi.canvasModel.scale, 1e-6));
      expect(pinchScales.last, greaterThan(ffi.canvasModel.fitScale));

      await z1.up();
      await z2.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      expect(pinchScales.last, isNull);

      // Pinch zoom also emits null on pointer cancel.
      pinchScales.clear();
      final c1 = await tester.startGesture(const Offset(260, 240), pointer: 7);
      final c2 = await tester.startGesture(const Offset(660, 240), pointer: 8);
      await c1.moveTo(const Offset(244, 240));
      await c2.moveTo(const Offset(676, 240));
      await c1.moveTo(const Offset(228, 240));
      await c2.moveTo(const Offset(692, 240));
      await c1.moveTo(const Offset(210, 240));
      await c2.moveTo(const Offset(710, 240));
      await tester.pump();
      expect(pinchScales.whereType<double>(), isNotEmpty);

      await c1.cancel();
      await c2.cancel();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      expect(pinchScales.last, isNull);
    });
  });

  group('5. Android ImagePaint Adaptive Motion Sampling', () {
    testWidgets(
        'enters motion FilterQuality.low on rapid frame pulses / interaction and settles to medium after 180ms',
        (tester) async {
      final prevIsMobile = isMobile;
      isMobile = true;
      addTearDown(() => isMobile = prevIsMobile);

      final binding = _OverhaulBinding();
      platformFFI.setBindingForTesting(binding);
      final ffi = _LocalTestFFI();
      addTearDown(ffi.cleanup);

      final img = (await tester.runAsync(() => _makeTestImage(1920, 1080)))!;
      addTearDown(img.dispose);
      ffi.imageModel.setImageForTest(img);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 1920
        ..height = 1080);
      ffi.canvasModel.debugIsAndroid = true;
      ffi.canvasModel.debugIsMobile = true;
      ffi.canvasModel.debugMediaQueryData =
          const MediaQueryData(size: Size(960, 540));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);

      var now = DateTime(2026, 12, 14, 10);
      final sampling = DesktopRemoteSamplingController(clock: () => now);
      addTearDown(sampling.dispose);
      ffi.imageModel.videoFrameArrivalPulse
          .addListener(sampling.onVideoFrameArrived);
      addTearDown(() => ffi.imageModel.videoFrameArrivalPulse
          .removeListener(sampling.onVideoFrameArrived));

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ImageModel>.value(value: ffi.imageModel),
            ChangeNotifierProvider<CanvasModel>.value(value: ffi.canvasModel),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ImagePaint(
                ffiModel: ffi.ffiModel,
                isInMotionListenable: sampling.isInMotionListenable,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      ImagePainter currentPainter() {
        final cp = tester.widget<CustomPaint>(
          find.descendant(
            of: find.byType(ImagePaint),
            matching: find.byType(CustomPaint),
          ),
        );
        return cp.painter! as ImagePainter;
      }

      expect(sampling.isInMotion, isFalse);
      expect(currentPainter().isInMotion, isFalse);

      final staticCanvas = _SpyImageCanvas();
      currentPainter().paint(staticCanvas, const Size(960, 540));
      expect(staticCanvas.draws.single.filterQuality, FilterQuality.medium);

      // Rapid frame pulses within 40ms enter motion mode.
      ffi.imageModel.notifyVideoFrameArrived();
      now = now.add(const Duration(milliseconds: 40));
      await tester.pump(const Duration(milliseconds: 40));
      ffi.imageModel.notifyVideoFrameArrived();
      await tester.pump();

      expect(sampling.isInMotion, isTrue);
      expect(currentPainter().isInMotion, isTrue);
      final motionCanvas = _SpyImageCanvas();
      currentPainter().paint(motionCanvas, const Size(960, 540));
      expect(motionCanvas.draws.single.filterQuality, FilterQuality.low);

      // Settles cleanly back after 180ms idle.
      now = now.add(const Duration(milliseconds: 180));
      await tester.pump(const Duration(milliseconds: 180));
      expect(sampling.isInMotion, isFalse);
      expect(currentPainter().isInMotion, isFalse);

      final settledCanvas = _SpyImageCanvas();
      currentPainter().paint(settledCanvas, const Size(960, 540));
      expect(settledCanvas.draws.single.filterQuality, FilterQuality.medium);

      // Interaction motion enters motion mode immediately and settles after 180ms.
      sampling.onInteractionMotion();
      await tester.pump();
      expect(sampling.isInMotion, isTrue);
      expect(currentPainter().isInMotion, isTrue);

      now = now.add(const Duration(milliseconds: 180));
      await tester.pump(const Duration(milliseconds: 180));
      expect(sampling.isInMotion, isFalse);
      expect(currentPainter().isInMotion, isFalse);
    });
  });

  group(
      '6. Android Quick Zoom Reset Pill, Weak-Network Pill & Desktop Obx/Positioned Smoke',
      () {
    testWidgets(
        'zoomed Android RemotePage displays top-left reset pill and tapping resets viewport cleanly',
        (tester) async {
      await _installAndroidRemoteEnv(tester);

      await tester.pumpWidget(
        _wrapRemotePage(RemotePage(id: '123456789')),
      );
      await tester.pump();
      final img = (await tester.runAsync(() => _makeTestImage(1920, 1080)))!;
      await _connectSessionWithFirstFrame(tester, img);

      final resetPillFinder =
          find.byKey(const ValueKey('android-quick-zoom-reset-pill'));
      expect(resetPillFinder, findsNothing);

      final fit = gFFI.canvasModel.fitScale;
      gFFI.canvasModel.update(-80.0, -40.0, fit * 1.5);
      await tester.pump();

      expect(resetPillFinder, findsOneWidget);
      expect(find.text('150% · 还原'), findsOneWidget);
      final pillRect = tester.getRect(resetPillFinder);
      expect(pillRect.top, lessThan(80.0));
      expect(pillRect.left, lessThan(80.0));

      await tester.tap(resetPillFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      expect(gFFI.canvasModel.scale, closeTo(fit, 1e-4));
      expect(resetPillFinder, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'sustained weak network (>=4s) shows 画面卡顿 · 切流畅档 quick pill, tap switches to low quality, and dismiss hides pill',
        (tester) async {
      final binding = await _installAndroidRemoteEnv(tester);

      await tester.pumpWidget(
        _wrapRemotePage(RemotePage(id: '123456789')),
      );
      await tester.pump();
      final img = (await tester.runAsync(() => _makeTestImage(1920, 1080)))!;
      await _connectSessionWithFirstFrame(tester, img);

      final pillFinder = find.byKey(const ValueKey('android-weak-network-pill'));
      expect(pillFinder, findsNothing);

      // First weak-network sample starts 4s window; pill stays hidden initially.
      gFFI.qualityMonitorModel.updateQualityStatus(<String, dynamic>{
        'delay': '220',
        'loss_rate': '6.0',
      });
      await tester.pump();
      expect(pillFinder, findsNothing);

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 4050)),
      );
      gFFI.qualityMonitorModel.updateQualityStatus(<String, dynamic>{
        'delay': '230',
        'loss_rate': '6.5',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));

      expect(pillFinder, findsOneWidget);
      expect(find.text('画面卡顿 · 切流畅档'), findsOneWidget);

      // Tapping action lowers quality to kRemoteImageQualityLow and hides pill.
      await tester.tap(
        find.byKey(const ValueKey('android-weak-network-switch-action')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(binding.imageQuality, kRemoteImageQualityLow);
      expect(pillFinder, findsNothing);

      // Fresh session ID (new Key resets _weakNetworkPillDismissed & quality): test dismiss button.
      binding.imageQuality = kRemoteImageQualityBalanced;
      await tester.pumpWidget(
        _wrapRemotePage(
          RemotePage(
            key: const ValueKey('peer-2'),
            id: '987654321',
          ),
        ),
      );
      await tester.pump();
      final img2 = (await tester.runAsync(() => _makeTestImage(1920, 1080)))!;
      await _connectSessionWithFirstFrame(tester, img2);

      gFFI.qualityMonitorModel.updateQualityStatus(<String, dynamic>{
        'delay': '210',
        'loss_rate': '5.5',
      });
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 4050)),
      );
      gFFI.qualityMonitorModel.updateQualityStatus(<String, dynamic>{
        'delay': '215',
        'loss_rate': '5.5',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(pillFinder, findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('android-weak-network-dismiss')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(pillFinder, findsNothing);

      // Subsequent weak-network sample remains hidden after dismiss.
      gFFI.qualityMonitorModel.updateQualityStatus(<String, dynamic>{
        'delay': '260',
        'loss_rate': '8.0',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(pillFinder, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'Desktop DropTarget / auto-hide Obx + Positioned structure toggles _isDragOverCanvas and _sessionBarAutoHide with 0 ParentDataWidget errors',
        (tester) async {
      final showTabBar = true.obs;
      final isFullscreen = false.obs;
      final sessionBarAutoHide = false.obs;
      final isDragOverCanvas = false.obs;

      await tester.pumpWidget(
        MaterialApp(
          theme: DeskLinkTheme.applyThemeDefaults(MyTheme.darkTheme),
          home: Scaffold(
            body: Stack(
              children: [
                Column(
                  children: [
                    Obx(() {
                      final showBar =
                          !isFullscreen.isTrue && showTabBar.isTrue;
                      if (!showBar || sessionBarAutoHide.isTrue) {
                        return const SizedBox.shrink();
                      }
                      return const SizedBox(
                        key: ValueKey('docked-session-bar'),
                        height: 40,
                        child: Text('DockedSessionBar'),
                      );
                    }),
                    Expanded(
                      child: DropTarget(
                        enable: true,
                        onDragEntered: (_) => isDragOverCanvas.value = true,
                        onDragExited: (_) => isDragOverCanvas.value = false,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            const ColoredBox(color: Colors.black),
                            Positioned.fill(
                              child: IgnorePointer(
                                ignoring: true,
                                child: Obx(() {
                                  if (!isDragOverCanvas.isTrue) {
                                    return const SizedBox.shrink();
                                  }
                                  return const DeskLinkDropCanvasOverlay();
                                }),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: Obx(() {
                    final showBar = !isFullscreen.isTrue && showTabBar.isTrue;
                    if (!showBar || !sessionBarAutoHide.isTrue) {
                      return const SizedBox.shrink();
                    }
                    return const SizedBox(
                      key: ValueKey('floating-session-bar'),
                      height: 40,
                      child: Text('FloatingSessionBar'),
                    );
                  }),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('docked-session-bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('floating-session-bar')), findsNothing);
      expect(find.byType(DeskLinkDropCanvasOverlay), findsNothing);

      isDragOverCanvas.value = true;
      sessionBarAutoHide.value = true;
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('docked-session-bar')), findsNothing);
      expect(
        find.byKey(const ValueKey('floating-session-bar')),
        findsOneWidget,
      );
      expect(find.byType(DeskLinkDropCanvasOverlay), findsOneWidget);

      isDragOverCanvas.value = false;
      sessionBarAutoHide.value = false;
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('docked-session-bar')), findsOneWidget);
      expect(find.byType(DeskLinkDropCanvasOverlay), findsNothing);
    });
  });
}
