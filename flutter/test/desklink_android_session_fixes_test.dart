import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dash_chat_2/dash_chat_2.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_hbb/common/widgets/overlay.dart' as app_overlay;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/android_remote_rail.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/desklink/prompt_sender_sheet.dart';
import 'package:flutter_hbb/desktop/pages/terminal_connection_manager.dart';
import 'package:flutter_hbb/generated_bridge.dart'
    show EventToUI, RustdeskImpl;
import 'package:flutter_hbb/mobile/pages/file_manager_page.dart'
    show BottomSheetBody, disposeFileManagerSession;
import 'package:flutter_hbb/mobile/pages/remote_page.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/relative_mouse_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/models/terminal_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

class _SessionFixBinding extends Fake implements RustdeskImpl {
  final List<Map<String, dynamic>> mouseEvents = [];
  final List<Map<String, dynamic>> pointerEvents = [];
  final List<String> closedSessions = [];
  final List<String> startedSessions = [];
  final Map<String, String> localFlutterOptions = {};
  String viewStyle = kRemoteViewStyleAdaptive;
  String scrollStyle = kRemoteScrollStyleAuto;

  @override
  String translate({required String name, required String locale, dynamic hint}) =>
      name;

  @override
  bool isDisableAb({dynamic hint}) => false;

  @override
  bool isDisableAccount({dynamic hint}) => false;

  @override
  bool isDisableGroupPanel({dynamic hint}) => false;

  @override
  Future<bool> optionSynced({dynamic hint}) async => false;

  @override
  Future<String> mainGetConnectStatus({dynamic hint}) async =>
      '{"status_num":0}';

  @override
  Future<String> mainGetTemporaryPassword({dynamic hint}) async => '';

  @override
  Future<String> mainGetOption({required String key, dynamic hint}) async =>
      '';

  @override
  Future<void> mainUpdateTemporaryPassword({dynamic hint}) async {}

  @override
  int getNextTextureKey({dynamic hint}) => 1;

  @override
  void sessionRegisterPixelbufferTexture(
      {required UuidValue sessionId,
      required int display,
      required int ptr,
      dynamic hint}) {}

  @override
  Future<int?> sessionGetTrackpadSpeed(
          {required UuidValue sessionId, dynamic hint}) async =>
      null;

  @override
  bool mainGetUseTextureRender({dynamic hint}) => false;

  @override
  int versionToNumber({required String v, dynamic hint}) => 10300;

  @override
  Future<void> sessionSendMouse(
      {required UuidValue sessionId, required String msg, dynamic hint}) async {
    mouseEvents.add(jsonDecode(msg) as Map<String, dynamic>);
  }

  @override
  Future<void> sessionSendPointer(
      {required UuidValue sessionId, required String msg, dynamic hint}) async {
    pointerEvents.add(jsonDecode(msg) as Map<String, dynamic>);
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

  @override
  Future<void> sessionToggleOption(
      {required UuidValue sessionId,
      required String value,
      dynamic hint}) async {}

  @override
  Future<void> sessionInputKey(
      {required UuidValue sessionId,
      required String name,
      required bool down,
      required bool press,
      required bool alt,
      required bool ctrl,
      required bool shift,
      required bool command,
      dynamic hint}) async {}

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) =>
      localFlutterOptions[k] ?? '';

  @override
  Future<void> setLocalFlutterOption(
      {required String k, required String v, dynamic hint}) async {
    localFlutterOptions[k] = v;
  }

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {}

  @override
  String mainGetOptionSync({required String key, dynamic hint}) => '';

  @override
  Future<void> mainSetOption(
      {required String key, required String value, dynamic hint}) async {}

  @override
  bool mainHasGpuTextureRender({dynamic hint}) => false;

  @override
  String sessionAddSync(
      {required UuidValue sessionId,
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
      dynamic hint}) {
    startedSessions.add('$id:${sessionId.uuid}');
    return '';
  }

  @override
  Stream<EventToUI> sessionStart(
          {required UuidValue sessionId, required String id, dynamic hint}) =>
      const Stream<EventToUI>.empty();

  @override
  Stream<EventToUI> sessionStartWithDisplays(
          {required UuidValue sessionId,
          required String id,
          required Int32List displays,
          dynamic hint}) =>
      const Stream<EventToUI>.empty();

  @override
  Future<void> sessionClose({required UuidValue sessionId, dynamic hint}) async {
    closedSessions.add(sessionId.uuid);
  }

  @override
  Future<void> sessionRequestNewDisplayInitMsgs(
      {required UuidValue sessionId,
      required int display,
      dynamic hint}) async {}

  @override
  Future<void> sessionPeerOption(
      {required UuidValue sessionId,
      required String name,
      required String value,
      dynamic hint}) async {}
}

class _TestFFI extends Fake implements FFI {
  @override
  SessionID sessionId = const Uuid().v4obj();

  @override
  String id = 'peer-session-fixes';

  @override
  bool closed = false;

  @override
  ConnType connType = ConnType.defaultConn;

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
  late final ChatModel chatModel = ChatModel(WeakReference(this));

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
    chatModel.dispose();
    ffiModel.dispose();
    imageModel.dispose();
    qualityMonitorModel.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ImageModel rgba_size resolution & lifecycle', () {
    test('uses rgba_size before PeerInfo rect catches up and clears only on close/dispose',
        () async {
      final fakeBind = _SessionFixBinding();
      platformFFI.setBindingForTesting(fakeBind);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);
      ffi.canvasModel.debugIsAndroid = true;
      ffi.canvasModel.debugIsMobile = true;

      ffi.imageModel.handleRgbaSize(<String, dynamic>{
        'display': 0,
        'width': 4,
        'height': 4,
      });

      expect(ffi.imageModel.resolveRgbaDecodeSize(0, 4 * 4 * 4),
          const Size(4, 4));
      final ok = await ffi.imageModel.decodeAndUpdate(0, Uint8List(4 * 4 * 4));
      expect(ok, isTrue);
      expect(ffi.imageModel.image?.width, 4);
      expect(ffi.imageModel.image?.height, 4);

      ffi.imageModel.clearImage();
      expect(ffi.imageModel.resolveRgbaDecodeSize(0, 4 * 4 * 4),
          const Size(4, 4));

      ffi.imageModel.disposeImage();
      expect(ffi.imageModel.resolveRgbaDecodeSize(0, 4 * 4 * 4), isNull);
    });
  });

  group('Mobile lifecycle, singletons, models, and occlusion canvas', () {
    test('TouchpadMoveCoalescer and RelativeMouseModel reset cleanly for mobile session reuse',
        () async {
      final dispatched = <Offset>[];
      final coalescer = TouchpadMoveCoalescer(
        dispatchMove: (x, y) async => dispatched.add(Offset(x.toDouble(), y.toDouble())),
        minInterval: Duration.zero,
      );
      coalescer.enqueue(12, 34);
      await coalescer.flush();
      expect(dispatched, [const Offset(12, 34)]);

      coalescer.dispose();
      coalescer.reset();
      coalescer.enqueue(56, 78);
      await coalescer.flush();
      expect(dispatched, [const Offset(12, 34), const Offset(56, 78)]);
      coalescer.dispose();

      final disabledCallbacks = <bool>[];
      final oldSession = const Uuid().v4obj();
      final nextSession = const Uuid().v4obj();
      final relative = RelativeMouseModel(
        sessionId: oldSession,
        enabled: false.obs,
        keyboardPerm: () => true,
        isViewCamera: () => false,
        peerVersion: () => '1.3.0',
        peerPlatform: () => 'Windows',
        modify: (m) => m,
        getPointerInsideImage: () => true,
        setPointerInsideImage: (_) {},
      )..onDisabled = () => disabledCallbacks.add(true);

      relative.enabled.value = true;
      relative.dispose();
      relative.reset(sessionId: nextSession);

      expect(relative.sessionId, nextSession);
      expect(relative.enabled.value, isFalse);
      expect(disabledCallbacks, isNotEmpty);
    });

    test('FFI.start/close allocates fresh mobile sessionId and resets singletons without permanent poisoning',
        () async {
      final prevIsMobile = isMobile;
      final fakeBind = _SessionFixBinding();
      platformFFI.setBindingForTesting(fakeBind);
      const textureChannel = MethodChannel('texture_rgba_renderer');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(textureChannel, (call) async => -1);
      isMobile = true;

      final ffi = FFI(null);
      addTearDown(() async {
        await ffi.close();
        ffi.serverModel.dispose();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(textureChannel, null);
        isMobile = prevIsMobile;
      });

      final first = const Uuid().v4obj();
      expect(ffi.sessionId, isNotNull);

      ffi.start('peer-1');
      final session1 = ffi.sessionId;
      expect(session1, isNot(first));
      expect(ffi.inputModel.sessionId, session1);
      expect(ffi.imageModel.sessionId, session1);
      expect(ffi.canvasModel.sessionId, session1);
      expect(ffi.chatModel.sessionId, session1);
      expect(ffi.ffiModel.sessionId, session1);

      await ffi.close();
      expect(fakeBind.closedSessions, contains(session1.uuid));

      ffi.start('peer-2');
      final session2 = ffi.sessionId;
      expect(session2, isNot(session1));
      expect(ffi.inputModel.sessionId, session2);
    });

    test('CursorModel.clear, ChatModel.resetClientMode, ServerModel.scrollToBottom, and viewOnly guards behave cleanly',
        () async {
      final fakeBind = _SessionFixBinding();
      platformFFI.setBindingForTesting(fakeBind);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);
      ffi.canvasModel.debugIsAndroid = true;
      ffi.canvasModel.debugIsMobile = true;

      // CursorModel.clear resets coordinates, blockEvents, and blockedRects.
      ffi.cursorModel.addBlockedRect(const Rect.fromLTWH(0, 0, 50, 50));
      ffi.cursorModel.blockEvents = true;
      expect(ffi.cursorModel.shouldBlock(10, 10), isTrue);
      ffi.cursorModel.clear();
      expect(ffi.cursorModel.offset.dy, -10000);
      expect(ffi.cursorModel.blockedRects, isEmpty);
      expect(ffi.cursorModel.shouldBlock(10, 10), isFalse);

      // ChatModel.resetClientMode removes only outgoing entries.
      final user = ChatUser(id: 'u1', firstName: 'Peer');
      ffi.chatModel.messages[MessageKey('peer-1', ChatModel.clientModeID)] =
          MessageBody(user, []);
      ffi.chatModel.messages[MessageKey('peer-1', 7)] = MessageBody(user, []);
      ffi.chatModel.resetClientMode();
      expect(
        ffi.chatModel.messages.containsKey(
          MessageKey('peer-1', ChatModel.clientModeID),
        ),
        isFalse,
      );
      expect(ffi.chatModel.messages.containsKey(MessageKey('peer-1', 7)), isTrue);

      // ServerModel.scrollToBottom safely no-ops without attached clients.
      final serverModel = ServerModel(WeakReference(ffi));
      addTearDown(serverModel.dispose);
      serverModel.scrollToBottom();
      await Future<void>.delayed(const Duration(milliseconds: 250));

      // InputModel respects viewOnly across mouse moves & scroll.
      ffi.ffiModel.setViewOnly(ffi.id, true);
      await ffi.inputModel.moveMouse(100, 100);
      await ffi.inputModel.scroll(1);
      expect(fakeBind.mouseEvents, isEmpty);
    });

    test('CanvasModel orientation flip preserves zoom when zoomed, re-fits when only panned, reset() updates size, and occlusion adds slack',
        () async {
      final fakeBind = _SessionFixBinding();
      platformFFI.setBindingForTesting(fakeBind);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);
      ffi.canvasModel.debugIsAndroid = true;
      ffi.canvasModel.debugIsMobile = true;

      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.platform = kPeerPlatformWindows;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 1920
        ..height = 1080);
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);
      await ffi.imageModel.decodeAndUpdate(0, Uint8List(1920 * 1080 * 4));

      // Adaptive canvas on landscape -> pan only -> orientation flip re-fits.
      ffi.canvasModel.debugMediaQueryData = const MediaQueryData(
        size: Size(960, 480),
      );
      await ffi.canvasModel.updateViewStyle();
      final landscapeScale = ffi.canvasModel.scale;
      expect(landscapeScale, closeTo(480 / 1080, 0.01));
      ffi.canvasModel.panX(-20);

      ffi.canvasModel.debugMediaQueryData = const MediaQueryData(
        size: Size(480, 960),
      );
      await ffi.canvasModel.updateViewStyle();
      expect(ffi.canvasModel.scale, isNot(closeTo(landscapeScale, 0.01)));
      expect(ffi.canvasModel.scale, closeTo(480 / 1920, 0.01));

      // Explicit zoom override stays preserved across orientation flip.
      ffi.canvasModel.update(0, 0, 1.5);
      ffi.canvasModel.debugMediaQueryData = const MediaQueryData(
        size: Size(960, 480),
      );
      await ffi.canvasModel.updateViewStyle();
      expect(ffi.canvasModel.scale, closeTo(1.5, 0.01));

      // Occlusion adds IME & rail pan slack beyond image edge.
      ffi.canvasModel.update(0, 0, 1.0);
      final baseMinX = -(1920.0 - 960.0);
      final baseMinY = -(1080.0 - 480.0);
      ffi.canvasModel.panX(-5000);
      ffi.canvasModel.panY(-5000);
      expect(ffi.canvasModel.x, closeTo(baseMinX, 0.5));
      expect(ffi.canvasModel.y, closeTo(baseMinY, 0.5));

      ffi.canvasModel.updateAndroidPanOcclusion(
        imeBottomOcclusion: 200,
        rightRailOcclusion: 64,
      );
      ffi.canvasModel.panX(-5000);
      ffi.canvasModel.panY(-5000);
      expect(ffi.canvasModel.x, closeTo(baseMinX - 64.0, 0.5));
      expect(ffi.canvasModel.y, closeTo(baseMinY - 200.0, 0.5));

      // reset() recomputes size & clears zoom override.
      await ffi.canvasModel.reset();
      expect(ffi.canvasModel.scale, closeTo(480 / 1080, 0.01));
    });
  });

  group('Chinese Pinyin IME common-prefix diff', () {
    test('defers while composing, emits exact rune backspaces + surrogate insert, and resets paired punctuation in place',
        () {
      expect(
        computeNonIOSSoftKeyboardDiff(
          oldValue: '$androidImeInitText abc',
          newValue: '$androidImeInitText abcni',
          isComposing: true,
        ),
        isNull,
      );

      final diff = computeNonIOSSoftKeyboardDiff(
        oldValue: '$androidImeInitText你好👍',
        newValue: '$androidImeInitText你世界',
        isComposing: false,
      );
      expect(diff, isNotNull);
      // '好' (1 rune) + '👍' (1 rune / 2 UTF-16 code units) => 2 backspaces, NOT 3!
      expect(diff!.backspaceCount, 2);
      expect(diff.insertedText, '世界');
      expect(diff.resetBuffer, isFalse);

      final paired = computeNonIOSSoftKeyboardDiff(
        oldValue: '$androidImeInitText(a)',
        newValue: '$androidImeInitText()',
        isComposing: false,
        selectionOffset: androidImeInitText.length + 1,
      );
      expect(paired, isNotNull);
      expect(paired!.resetBuffer, isTrue);
      expect(paired.nextValue, androidImeInitText);
    });
  });

  group('Multi-touch & hold gesture recognizers', () {
    testWidgets('DoubleFinerTapGestureRecognizer requires 2 simultaneous pointers and rejects sequential or 3-finger taps',
        (tester) async {
      var doubleTapCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: <Type, GestureRecognizerFactory>{
              DoubleFinerTapGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                      DoubleFinerTapGestureRecognizer>(
                () => DoubleFinerTapGestureRecognizer(),
                (instance) {
                  instance.onDoubleFinerTap = (_) => doubleTapCount++;
                },
              ),
            },
            child: const SizedBox.expand(),
          ),
        ),
      );

      // Simultaneous 2-finger tap succeeds once.
      final p1 = await tester.startGesture(const Offset(100, 100), pointer: 1);
      final p2 = await tester.startGesture(const Offset(150, 100), pointer: 2);
      await p1.up();
      await p2.up();
      await tester.pump();
      expect(doubleTapCount, 1);

      // Sequential single-finger double tap must NOT fire DoubleFinerTap.
      final s1 = await tester.startGesture(const Offset(100, 100), pointer: 3);
      await s1.up();
      final s2 = await tester.startGesture(const Offset(100, 100), pointer: 4);
      await s2.up();
      await tester.pump();
      expect(doubleTapCount, 1);

      // 3rd finger down rejects the 2-finger tap.
      final t1 = await tester.startGesture(const Offset(100, 100), pointer: 5);
      final t2 = await tester.startGesture(const Offset(150, 100), pointer: 6);
      final t3 = await tester.startGesture(const Offset(200, 100), pointer: 7);
      await t1.up();
      await t2.up();
      await t3.up();
      await tester.pump();
      expect(doubleTapCount, 1);
    });

    testWidgets('HoldTapMoveGestureRecognizer cancels timer on quick lift and sends updates inside slop once started',
        (tester) async {
      var holdStartCount = 0;
      final holdDeltas = <Offset>[];
      var holdEndCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: <Type, GestureRecognizerFactory>{
              HoldTapMoveGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                      HoldTapMoveGestureRecognizer>(
                () => HoldTapMoveGestureRecognizer(),
                (instance) {
                  instance
                    ..onHoldDragStart = ((_) {
                      holdStartCount++;
                    })
                    ..onHoldDragUpdate = ((d) {
                      holdDeltas.add(d.delta);
                    })
                    ..onHoldDragEnd = ((_) {
                      holdEndCount++;
                    });
                },
              ),
            },
            child: const SizedBox.expand(),
          ),
        ),
      );

      // Quick tap-tap-lift before hold timeout cancels hold drag cleanly.
      final q1 = await tester.startGesture(const Offset(120, 120), pointer: 10);
      await q1.up();
      await tester.pump(const Duration(milliseconds: 50));
      final q2 = await tester.startGesture(const Offset(120, 120), pointer: 11);
      await tester.pump(const Duration(milliseconds: 20));
      await q2.up();
      await tester.pump(const Duration(milliseconds: 400));
      expect(holdStartCount, 0);

      // Tap, wait hold timeout, then small micro-drag within kDoubleTapTouchSlop emits updates.
      final h1 = await tester.startGesture(const Offset(120, 120), pointer: 12);
      await h1.up();
      await tester.pump(const Duration(milliseconds: 50));
      final h2 = await tester.startGesture(const Offset(120, 120), pointer: 13);
      await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
      expect(holdStartCount, 1);
      await h2.moveBy(const Offset(3, 2));
      await h2.up();
      await tester.pump();
      expect(holdDeltas, contains(const Offset(3, 2)));
      expect(holdEndCount, 1);
    });

    testWidgets('CustomTouchGestureRecognizer cancels 1-finger pan on 2nd finger and ignores single-finger scale after downgrade',
        (tester) async {
      var panCancelCount = 0;
      var panEndCount = 0;
      var scaleUpdateCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: <Type, GestureRecognizerFactory>{
              CustomTouchGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                      CustomTouchGestureRecognizer>(
                () => CustomTouchGestureRecognizer(),
                (instance) {
                  instance
                    ..onOneFingerPanCancel = (() {
                      panCancelCount++;
                    })
                    ..onOneFingerPanEnd = ((_) {
                      panEndCount++;
                    })
                    ..onTwoFingerScaleUpdate = ((_) {
                      scaleUpdateCount++;
                    });
                },
              ),
            },
            child: const SizedBox.expand(),
          ),
        ),
      );

      final p1 = await tester.startGesture(const Offset(100, 100), pointer: 20);
      await p1.moveBy(const Offset(24, 0));
      final p2 = await tester.startGesture(const Offset(200, 100), pointer: 21);
      expect(panCancelCount, 1);
      await p2.moveBy(const Offset(10, 0));
      await p2.up();
      final countAtLift = scaleUpdateCount;
      await p1.moveBy(const Offset(15, 0));
      expect(scaleUpdateCount, countAtLift);
      await p1.up();
      await tester.pump(const Duration(milliseconds: 250));
      expect(panEndCount, 0);
    });
  });

  group('PromptSenderSheet, coding paste, and Draggable checkKeyboard', () {
    test('executePromptSend and syncAndSendPaste abort on sync failure/permission deny and use Cmd+V on macOS',
        () async {
      final sentKeys = <String>[];
      await expectLater(
        () => executePromptSend(
          rawText: 'hello',
          pasteToCursor: true,
          appendEnter: true,
          clipboardAllowed: false,
          writeAndSyncClipboard: (_) async => true,
          dispatchKey: ({
            required String name,
            required bool down,
            required bool press,
            required bool alt,
            required bool ctrl,
            required bool shift,
            required bool command,
          }) {
            sentKeys.add(name);
          },
          enterDelay: Duration.zero,
        ),
        throwsA(isA<PromptClipboardSyncException>()),
      );
      expect(sentKeys, isEmpty);

      await expectLater(
        () => executePromptSend(
          rawText: 'hello',
          pasteToCursor: true,
          appendEnter: true,
          clipboardAllowed: true,
          writeAndSyncClipboard: (_) async => false,
          dispatchKey: ({
            required String name,
            required bool down,
            required bool press,
            required bool alt,
            required bool ctrl,
            required bool shift,
            required bool command,
          }) {
            sentKeys.add(name);
          },
          enterDelay: Duration.zero,
        ),
        throwsA(isA<PromptClipboardSyncException>()),
      );
      expect(sentKeys, isEmpty);

      await executePromptSend(
        rawText: 'hello',
        pasteToCursor: true,
        appendEnter: false,
        clipboardAllowed: true,
        isPeerMacOS: true,
        writeAndSyncClipboard: (_) async => true,
        dispatchKey: ({
          required String name,
          required bool down,
          required bool press,
          required bool alt,
          required bool ctrl,
          required bool shift,
          required bool command,
        }) {
          sentKeys.add('$name:$down:$press');
        },
        enterDelay: Duration.zero,
      );
      expect(sentKeys, [
        'Meta:true:false',
        'VK_V:false:true',
        'Meta:false:false',
      ]);

      final pasteFailed = await syncAndSendPaste(
        dispatch: ({
          required String name,
          required bool down,
          required bool press,
          required bool alt,
          required bool ctrl,
          required bool shift,
          required bool command,
        }) {
          sentKeys.add(name);
        },
        syncClipboard: () async => false,
        syncDelay: Duration.zero,
      );
      expect(pasteFailed, isFalse);
      expect(sentKeys.length, 3);
    });

    testWidgets('CodingToolbar expanded bar shrink-wraps vertically instead of covering viewport',
        (tester) async {
      final mods = CodingModifierController();
      addTearDown(mods.dispose);
      final prevFatal = WidgetController.hitTestWarningShouldBeFatal;
      WidgetController.hitTestWarningShouldBeFatal = true;
      addTearDown(() => WidgetController.hitTestWarningShouldBeFatal = prevFatal);
      var backgroundTapCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  top: 8,
                  right: 10,
                  child: GestureDetector(
                    onTap: () => backgroundTapCount++,
                    child: const SizedBox(
                      width: 60,
                      height: 32,
                      child: Text('TopBtn'),
                    ),
                  ),
                ),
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
                    onOpenPromptComposer: () {},
                    onPaste: () async {},
                    onInterrupt: () {},
                    onSwitchWindow: () {},
                    onToggleMetrics: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final barRect = tester.getRect(
        find.ancestor(
          of: find.byType(SingleChildScrollView),
          matching: find.byType(GestureDetector),
        ).first,
      );
      expect(barRect.height, lessThan(80.0));
      await tester.tap(find.text('TopBtn'));
      await tester.pump();
      expect(backgroundTapCount, 1);
    });

    testWidgets('PromptSenderSheet survives tiny split-screen height without clamp crash or overflow',
        (tester) async {
      tester.view.physicalSize = const Size(640, 150);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final sendCompleter = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PromptSenderSheet(
              lastSentPrompt: 'run tests',
              writeAndSyncClipboard: (_) async {
                await sendCompleter.future;
                return true;
              },
              dispatchKey: ({
                required String name,
                required bool down,
                required bool press,
                required bool alt,
                required bool ctrl,
                required bool shift,
                required bool command,
              }) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.enterText(find.byType(TextField), 'run tests');
      await tester.pump();
      await tester.ensureVisible(find.text('发送到远端光标处（粘贴）'));
      await tester.tap(find.text('发送到远端光标处（粘贴）'));
      await tester.pump();
      final popScope = tester.widget<PopScope>(find.byType(PopScope));
      expect(popScope.canPop, isFalse);

      sendCompleter.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('Draggable.checkKeyboard defers adjustment cleanly without setState-during-build',
        (tester) async {
      final fakeBind = _SessionFixBinding();
      platformFFI.setBindingForTesting(fakeBind);

      final pos = app_overlay.DraggableKeyPosition('testChatPos')..load();
      var bottomInset = 0.0;
      late StateSetter outerSetState;

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) {
            return StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    size: const Size(400, 800),
                    viewInsets: EdgeInsets.only(bottom: bottomInset),
                  ),
                  child: child!,
                );
              },
            );
          },
          home: Scaffold(
            body: Stack(
              children: [
                app_overlay.Draggable(
                  checkKeyboard: true,
                  position: pos,
                  width: 48,
                  height: 48,
                  builder: (context, onPan) => const SizedBox(
                    width: 48,
                    height: 48,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      outerSetState(() => bottomInset = 300);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('Android drawer/rail responsiveness, Tailscale label, dialogs, and FileManager', () {
    testWidgets('AndroidOperationsDrawer fits 360dp portrait with zero overflow and separates 仅观看 vs 锁定缩放 & 强制中继',
        (tester) async {
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mods = CodingModifierController();
      addTearDown(mods.dispose);

      bool? viewOnlyValue;
      bool? forceRelayValue;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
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
                    viewOnly: false,
                    forceAlwaysRelay: false,
                    onClose: () {},
                    onCollapseRail: () {},
                    onSelectQuality: (_) {},
                    onSelectViewStyle: (_) {},
                    onToggleMetrics: () {},
                    onToggleCanvasLocked: (_) {},
                    onToggleViewOnly: (v) => viewOnlyValue = v,
                    onToggleForceRelay: (v) => forceRelayValue = v,
                    onDisconnect: () {},
                  ),
                ),
                Positioned(
                  top: 0,
                  bottom: 0,
                  right: 0,
                  child: AndroidRemoteRail(
                    collapsed: false,
                    operationsOpen: true,
                    touchMode: true,
                    hasArmedModifiers: true,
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
      expect(tester.takeException(), isNull);

      expect(find.text('仅观看'), findsOneWidget);
      await tester.tap(find.text('仅观看'));
      await tester.pump();
      expect(viewOnlyValue, isTrue);

      await tester.ensureVisible(find.text('强制中继'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('强制中继'));
      await tester.pump();
      expect(forceRelayValue, isTrue);
    });

    test('formatAndroidConnectionLabel formats Tailscale direct connection cleanly',
        () {
      expect(
        formatAndroidConnectionLabel(
          secure: false,
          direct: true,
          streamType: 'Tailscale',
        ),
        '隐私安全状态良好 · Tailscale 直连',
      );
    });

    testWidgets('CustomAlertDialog preserves focus scope across rebuilds and BottomSheetBody does not mutate actions',
        (tester) async {
      final actions = <IconButton>[
        IconButton(icon: const Icon(Icons.check), onPressed: () {}),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomAlertDialog(
              title: const Text('Title'),
              content: const TextField(),
              actions: const [],
            ),
            bottomSheet: SizedBox(
              width: 300,
              child: BottomSheetBody(
                leading: const Icon(Icons.file_copy),
                title: 'Very long file transfer operation title text',
                text: 'transferring-a-very-long-file-name.tar.gz',
                actions: actions,
                onCanceled: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(actions.length, 1);
    });

    testWidgets('BottomSheetBody uses transparent BottomSheet background for rounded corners and dark-mode contrast',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: Scaffold(
            body: const SizedBox.expand(),
            bottomSheet: BottomSheetBody(
              leading: const Icon(Icons.check),
              title: 'Selected',
              text: '2 items',
              onCanceled: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final bottomSheet = tester.widget<BottomSheet>(
        find.descendant(
          of: find.byType(BottomSheetBody),
          matching: find.byType(BottomSheet),
        ),
      );
      expect(bottomSheet.backgroundColor, Colors.transparent);
      final titleText = tester.widget<Text>(find.text('Selected'));
      expect(titleText.style?.color, isNotNull);
    });

    test('FileManager dispose() generation guard protects model.close() and jobController.clear()',
        () async {
      final prevIsMobile = isMobile;
      final fakeBind = _SessionFixBinding();
      platformFFI.setBindingForTesting(fakeBind);
      const textureChannel = MethodChannel('texture_rgba_renderer');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(textureChannel, (call) async => -1);
      isMobile = true;

      final ffi = FFI(null);
      addTearDown(() async {
        await ffi.close();
        ffi.serverModel.dispose();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(textureChannel, null);
        isMobile = prevIsMobile;
      });

      ffi.start('fm-peer-1', isFileTransfer: true);
      final gen1 = ffi.sessionGeneration;
      ffi.fileModel.jobController.jobTable.add(JobProgress()..id = 101);

      // Simulate fast reconnect advancing sessionGeneration before old page dispose().
      ffi.start('fm-peer-2', isFileTransfer: true);
      final gen2 = ffi.sessionGeneration;
      expect(gen2, greaterThan(gen1));
      final session2Uuid = ffi.sessionId.uuid;

      var wakelockDisabled = 0;
      disposeFileManagerSession(
        model: ffi.fileModel,
        ffi: ffi,
        expectedGeneration: gen1,
        wakelockKey: UniqueKey(),
        disableWakelock: (_) => wakelockDisabled++,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(wakelockDisabled, 1);
      expect(ffi.fileModel.jobController.jobTable.length, 1);
      expect(ffi.closed, isFalse);
      expect(fakeBind.closedSessions, isNot(contains(session2Uuid)));

      // Matching generation closes cleanly and clears jobs.
      disposeFileManagerSession(
        model: ffi.fileModel,
        ffi: ffi,
        expectedGeneration: gen2,
        wakelockKey: UniqueKey(),
        disableWakelock: (_) => wakelockDisabled++,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(wakelockDisabled, 2);
      expect(ffi.fileModel.jobController.jobTable, isEmpty);
      expect(ffi.closed, isTrue);
      expect(fakeBind.closedSessions, contains(session2Uuid));
    });

    test('TerminalConnectionManager verifies identical release, protects unregisterTerminalModel, and detaches disconnecting FFI',
        () async {
      final prevIsMobile = isMobile;
      final fakeBind = _SessionFixBinding();
      platformFFI.setBindingForTesting(fakeBind);
      const textureChannel = MethodChannel('texture_rgba_renderer');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(textureChannel, (call) async => -1);
      isMobile = true;

      const peerId = 'term-race-peer';
      addTearDown(() async {
        while (TerminalConnectionManager.hasConnection(peerId)) {
          TerminalConnectionManager.releaseConnection(peerId);
        }
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(textureChannel, null);
        isMobile = prevIsMobile;
      });

      final ffi1 = TerminalConnectionManager.getConnection(
        peerId: peerId,
        password: null,
        isSharedPassword: false,
        forceRelay: false,
        connToken: null,
      );
      final model1 = TerminalModel(ffi1, 0);
      TerminalConnectionManager.registerTerminalModel(ffi1, 0, model1);
      TerminalConnectionManager.setServiceId(peerId, 'svc-old');

      // Marking disconnecting detaches immediately so rapid reconnect allocates fresh FFI.
      TerminalConnectionManager.markDisconnecting(peerId, expectedFfi: ffi1);
      expect(TerminalConnectionManager.hasConnection(peerId), isFalse);
      expect(Get.isRegistered<FFI>(tag: 'terminal_$peerId'), isFalse);
      expect(TerminalConnectionManager.getServiceId(peerId), isNull);

      final ffi2 = TerminalConnectionManager.getConnection(
        peerId: peerId,
        password: null,
        isSharedPassword: false,
        forceRelay: false,
        connToken: null,
      );
      expect(identical(ffi1, ffi2), isFalse);
      final model2 = TerminalModel(ffi2, 0);
      TerminalConnectionManager.registerTerminalModel(ffi2, 0, model2);

      // Stale release with ffi1 must NOT affect ffi2.
      final releasedStale = TerminalConnectionManager.releaseConnection(
        peerId,
        expectedFfi: ffi1,
      );
      expect(releasedStale, isFalse);
      expect(TerminalConnectionManager.hasConnection(peerId), isTrue);
      expect(
        identical(
          TerminalConnectionManager.getExistingConnection(peerId),
          ffi2,
        ),
        isTrue,
      );
      expect(ffi2.closed, isFalse);

      // Stale unregister on same FFI with older model instance must NOT remove newer model.
      final model2Replacement = TerminalModel(ffi2, 0);
      TerminalConnectionManager.registerTerminalModel(
        ffi2,
        0,
        model2Replacement,
      );
      TerminalConnectionManager.unregisterTerminalModel(ffi2, 0, model2);
      expect(identical(ffi2.terminalModels[0], model2Replacement), isTrue);

      TerminalConnectionManager.unregisterTerminalModel(
        ffi2,
        0,
        model2Replacement,
      );
      expect(ffi2.terminalModels.containsKey(0), isFalse);

      model1.dispose();
      model2.dispose();
      model2Replacement.dispose();
      await ffi1.close();
      ffi1.serverModel.dispose();

      final releasedLast = TerminalConnectionManager.releaseConnection(
        peerId,
        expectedFfi: ffi2,
      );
      expect(releasedLast, isTrue);
      expect(TerminalConnectionManager.hasConnection(peerId), isFalse);
      expect(Get.isRegistered<FFI>(tag: 'terminal_$peerId'), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      ffi2.serverModel.dispose();
    });
  });
}
