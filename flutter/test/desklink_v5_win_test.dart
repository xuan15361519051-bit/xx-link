import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_auth_widgets.dart';
import 'package:flutter_hbb/desklink/desklink_control_center.dart';
import 'package:flutter_hbb/desklink/desklink_desktop_home.dart';
import 'package:flutter_hbb/desklink/desklink_glass.dart';
import 'package:flutter_hbb/desklink/desklink_outgoing_session_tracker.dart';
import 'package:flutter_hbb/desklink/desklink_remote_session_bar.dart';
import 'package:flutter_hbb/desklink/desklink_settings_view.dart';
import 'package:flutter_hbb/desklink/desklink_tailscale.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desklink/desklink_wallpaper.dart';
import 'package:flutter_hbb/desklink/session_metrics_hud.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart'
    show setPasswordDialog;
import 'package:flutter_hbb/desktop/pages/desktop_tab_page.dart'
    show DesktopMainHeaderActions;
import 'package:flutter_hbb/desktop/pages/remote_page.dart' show RemotePage;
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart'
    show ToolbarState;
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart'
    show DesktopTab, DesktopTabController, DesktopTabType, TabInfo;
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/main.dart' show getHiddenTitleBarWindowOptions;
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _V5WinTestBinding extends Fake implements RustdeskImpl {
  final Map<String, String> localFlutterOptions = <String, String>{};
  String incomingClientsJson = '[]';

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetAppNameSync({dynamic hint}) => 'DeskLink';

  @override
  bool mainIsInstalled({dynamic hint}) => false;

  @override
  bool mainIsInstalledLowerVersion({dynamic hint}) => false;

  @override
  bool isDisableInstallation({dynamic hint}) => false;

  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  bool isOutgoingOnly({dynamic hint}) => false;

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) =>
      localFlutterOptions[k] ?? '';

  @override
  Future<void> setLocalFlutterOption(
      {required String k, required String v, dynamic hint}) async {
    localFlutterOptions[k] = v;
  }

  @override
  String mainGetEnv({required String key, dynamic hint}) => '';

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';

  @override
  String mainGetOptionSync({required String key, dynamic hint}) => '';

  @override
  String mainGetPeerOptionSync(
          {required String id, required String key, dynamic hint}) =>
      key == 'alias' ? '主力开发机' : '';

  @override
  Future<bool?> sessionGetRemember(
          {required UuidValue sessionId, dynamic hint}) async =>
      false;

  @override
  Future<String> mainGetCommon({required String key, dynamic hint}) async {
    if (key == 'incoming-clients') return incomingClientsJson;
    return 'false';
  }

  @override
  int mainMaxEncryptLen({dynamic hint}) => 64;

  @override
  Future<bool> mainSetPermanentPasswordWithResult(
          {required String password, dynamic hint}) async =>
      true;
}

class _V5FakeFFI extends Fake implements FFI {
  @override
  final UuidValue sessionId = const Uuid().v4obj();

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final ImageModel imageModel = ImageModel(WeakReference(this));

  @override
  late final CanvasModel canvasModel = CanvasModel(WeakReference(this));

  @override
  late final CursorModel cursorModel = CursorModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  void cleanup() {
    canvasModel.clear();
    canvasModel.dispose();
    cursorModel.dispose();
    ffiModel.dispose();
  }
}

class _V5RecordingTransport implements DeskLinkHttpTransport {
  final Future<DeskLinkHttpResponse> Function(DeskLinkHttpRequest req) handler;

  _V5RecordingTransport(this.handler);

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) =>
      handler(request);

  @override
  void close() {}
}

class _V5FakeLocalBridge implements DeskLinkLocalBridge {
  @override
  bool isWindows = true;
  @override
  bool isAndroid = false;
  @override
  String platformName = 'windows';

  String myId;
  final String uuid = 'uuid-win-self';
  final String hostname = 'SELF-PC';
  Map<String, String> options = <String, String>{};
  final Map<String, String> localOptions = <String, String>{};
  List<String> favs = <String>[];
  final Map<String, Map<String, String>> peers =
      <String, Map<String, String>>{};
  String lastRemoteId = '';

  _V5FakeLocalBridge({
    this.myId = '100000001',
  });

  @override
  Future<String> getOptionsJson() async => jsonEncode(options);

  @override
  Future<void> setOptionsJson(String json) async {
    final decoded = jsonDecode(json) as Map<String, dynamic>;
    options = decoded.map((k, v) => MapEntry(k, '$v'));
  }

  @override
  String getLocalOption(String key) => localOptions[key] ?? '';

  @override
  Future<void> setLocalOption(String key, String value) async {
    if (value.isEmpty) {
      localOptions.remove(key);
    } else {
      localOptions[key] = value;
    }
  }

  @override
  Future<List<String>> getFav() async => List<String>.from(favs);

  @override
  Future<void> storeFav(List<String> favs) async {
    this.favs = List<String>.from(favs);
  }

  @override
  Future<void> loadFavPeers() async {}

  @override
  Future<void> loadRecentPeers() async {}

  @override
  Future<String> loadRecentPeersJson() async => '[]';

  @override
  Future<String> getPeerOption(String id, String key) async =>
      peers[id]?[key] ?? '';

  @override
  Future<void> setPeerAlias(String id, String alias) async {
    peers.putIfAbsent(id, () => <String, String>{})['alias'] = alias;
  }

  @override
  Future<void> forgetPassword(String id) async {}

  @override
  Future<void> removePeer(String id) async => peers.remove(id);

  @override
  Future<String> getLastRemoteId() async => lastRemoteId;

  @override
  Future<void> clearRemoteId() async => lastRemoteId = '';

  @override
  Future<String> getMyId() async => myId;

  @override
  Future<String> getUuid() async => uuid;

  @override
  Future<String> getHostname() async => hostname;

  @override
  Future<bool> isUnattendedEnabled() async => true;
}

class _V5FakeBackend {
  final Map<String, DeskLinkDeviceInfo> devices =
      <String, DeskLinkDeviceInfo>{};
  String deviceAccessKey = 'acct_key_v5_passwordless_0123456789';

  final Map<String, dynamic> serverConfigJson = <String, dynamic>{
    'id_server': '192.0.2.10',
    'relay_server': '',
    'key': base64Encode(List<int>.generate(32, (i) => (i * 11 + 3) & 0xff)),
    'api_server': '',
  };

  DeskLinkAccountClient createClient() {
    return DeskLinkAccountClient(
      baseUrl: 'https://auth.desklink.internal:18443',
      transport: _V5RecordingTransport(_handle),
    );
  }

  Future<DeskLinkHttpResponse> _handle(DeskLinkHttpRequest req) async {
    final path = req.uri.path;
    if (path == '/api/v1/auth/login' && req.method == 'POST') {
      return _json(200, <String, dynamic>{
        'access_token': 'tok-v5-win',
        'user': <String, dynamic>{'id': 1, 'username': 'alice'},
        'server_config': serverConfigJson,
        'device_access_key': deviceAccessKey,
      });
    }
    if (path == '/api/v1/bootstrap' && req.method == 'GET') {
      return _json(200, <String, dynamic>{
        'user': <String, dynamic>{'id': 1, 'username': 'alice'},
        'server_config': serverConfigJson,
        'devices': devices.values.map((d) => d.toJson()).toList(),
        'device_access_key': deviceAccessKey,
      });
    }
    if (path == '/api/v1/devices' && req.method == 'GET') {
      return _json(200, <String, dynamic>{
        'devices': devices.values.map((d) => d.toJson()).toList(),
      });
    }
    if (path == '/api/v1/auth/logout' && req.method == 'POST') {
      return _json(200, <String, dynamic>{'ok': true});
    }
    return _json(200, <String, dynamic>{'ok': true});
  }

  DeskLinkHttpResponse _json(int status, Map<String, dynamic> payload) {
    return DeskLinkHttpResponse(
      statusCode: status,
      headers: const {HttpHeaders.contentTypeHeader: 'application/json'},
      body: jsonEncode(payload),
    );
  }
}

  DeskLinkDeviceInfo _winDevice({
  required String peerId,
  required String hostname,
  String alias = '',
  bool online = true,
  bool unattendedEnabled = true,
  String wallpaperB64 = '',
}) {
  return DeskLinkDeviceInfo(
    peerId: peerId,
    hostname: hostname,
    alias: alias,
    os: 'windows',
    online: online,
    lastSeenAt: 1765000000,
    unattendedEnabled: unattendedEnabled,
    boundAt: 1765000000,
    wallpaperB64: wallpaperB64,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    isTest = true;
    resetDeskLinkForceQuitForTesting();
    platformFFI.setBindingForTesting(_V5WinTestBinding());
  });

  tearDown(() {
    isTest = false;
  });

  group('Phase 1 Windows lifecycle, titles & spinner suppression', () {
    test('shouldKeepDeskLinkAliveInTray only keeps bound Windows sessions alive until force quit',
        () {
      expect(
        shouldKeepDeskLinkAliveInTray(
          isWindowsPlatform: true,
          isAuthenticated: true,
          isCurrentDeviceBound: true,
          forceQuitRequested: false,
        ),
        isTrue,
      );
      expect(
        shouldKeepDeskLinkAliveInTray(
          isWindowsPlatform: true,
          isAuthenticated: true,
          isCurrentDeviceBound: true,
          forceQuitRequested: true,
        ),
        isFalse,
      );
      expect(
        shouldKeepDeskLinkAliveInTray(
          isWindowsPlatform: true,
          isAuthenticated: true,
          isCurrentDeviceBound: false,
          forceQuitRequested: false,
        ),
        isFalse,
      );
      expect(
        shouldKeepDeskLinkAliveInTray(
          isWindowsPlatform: false,
          isAuthenticated: true,
          isCurrentDeviceBound: true,
          forceQuitRequested: false,
        ),
        isFalse,
      );
      expect(urlLinkToCmdArgs(Uri.parse('desklink://quit')), ['--quit-ui']);
    });

    test('getWindowName and getWindowNameWithId use clean Chinese/XX Link titles',
        () {
      expect(getWindowName(overrideType: WindowType.Main), DeskLinkLabels.appDisplayName);
      expect(
        getWindowName(overrideType: WindowType.RemoteDesktop),
        '远程控制 - ${DeskLinkLabels.appDisplayName}',
      );
      expect(
        getWindowNameWithId('111222333',
            overrideType: WindowType.RemoteDesktop),
        '主力开发机 - ${DeskLinkLabels.appDisplayName}',
      );
    });

    testWidgets('buildPresetPasswordWarning never flashes spinner while pending',
        (tester) async {
      final pending = Completer<bool>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: buildPresetPasswordWarning(future: pending.future),
          ),
        ),
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      pending.complete(false);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });
  });

  group('Phase 1 Windows 1-click Home, shortcuts, passwordless cue & rollback',
      () {
    testWidgets(
        'hides isSelf from left sidebar 我的设备, auto-selects first online remote PC, falls back to offline remote PC, and renders clean empty state when only self exists',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final backend = _V5FakeBackend();
      backend.devices['100000001'] = _winDevice(
        peerId: '100000001',
        hostname: 'SELF-PC',
        alias: '本机电脑',
        online: true,
      );
      backend.devices['200000002'] = _winDevice(
        peerId: '200000002',
        hostname: 'REMOTE-OFFLINE',
        alias: '离线远端机',
        online: false,
      );
      backend.devices['300000003'] = _winDevice(
        peerId: '300000003',
        hostname: 'REMOTE-ONLINE',
        alias: '在线主力机',
        online: true,
      );

      final bridge = _V5FakeLocalBridge(myId: '100000001');
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);
      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);

      await store.login(username: 'alice', password: 'pw');

      final ffi = _V5FakeFFI();
      addTearDown(ffi.cleanup);
      final serverModel = ServerModel(WeakReference(ffi));
      serverModel.serverId.text = '100 000 001';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskLinkDesktopHome(
              accountStore: store,
              serverModel: serverModel,
              sessionTracker: tracker,
              overrideHbbsOnlineStates: const {
                '100000001': true,
                '200000002': false,
                '300000003': true,
              },
              overrideServiceStopped: false,
              overrideVideoConnCount: 0,
              overridePermanentPasswordSet: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Current local machine (isSelf) is hidden from sidebar 我的设备 and auto-selects 在线主力机.
      expect(find.text('本机电脑'), findsNothing);
      expect(find.text('当前为本机'), findsNothing);
      expect(find.text(DeskLinkLabels.enterDesktop), findsOneWidget);

      // Remove online remote -> falls back to offline non-self (离线远端机), NOT self.
      backend.devices.remove('300000003');
      await store.refreshDevices();
      await tester.pumpAndSettle();
      expect(find.text('本机电脑'), findsNothing);
      expect(find.text('当前为本机'), findsNothing);
      expect(find.text('设备当前离线'), findsOneWidget);
      expect(find.text('仍尝试连接'), findsOneWidget);

      // Remove offline remote -> only self bound -> clean empty state in right pane, still visible in 全部设备.
      backend.devices.remove('200000002');
      await store.refreshDevices();
      await tester.pumpAndSettle();
      expect(find.text('本机电脑'), findsNothing);
      expect(find.text('暂无其他已绑定设备'), findsOneWidget);
      expect(find.text(DeskLinkLabels.remoteAssistTitle), findsWidgets);
      expect(find.text(DeskLinkLabels.allDevicesTitle), findsWidgets);

      await tester.tap(find.text(DeskLinkLabels.allDevicesTitle).first);
      await tester.pumpAndSettle();
      expect(find.text('共 1 台绑定设备'), findsOneWidget);
      expect(find.text('本机电脑'), findsOneWidget);

      await store.logout();
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'supports double-tap connect, keyboard shortcuts (Enter/Up/Down/Esc/F5/Ctrl+R), offline fallback connect, and in-flight guard + rollback',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final backend = _V5FakeBackend();
      backend.devices['100000001'] = _winDevice(
        peerId: '100000001',
        hostname: 'SELF-PC',
        alias: '本机电脑',
        online: true,
      );
      backend.devices['200000002'] = _winDevice(
        peerId: '200000002',
        hostname: 'DEV-ALPHA',
        alias: 'A主力机',
        online: true,
      );
      backend.devices['300000003'] = _winDevice(
        peerId: '300000003',
        hostname: 'DEV-OFFLINE',
        alias: 'Z离线机',
        online: false,
      );

      final bridge = _V5FakeLocalBridge(myId: '100000001');
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);
      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);

      await store.login(username: 'alice', password: 'pw');

      final ffi = _V5FakeFFI();
      addTearDown(ffi.cleanup);
      final serverModel = ServerModel(WeakReference(ffi));
      serverModel.serverId.text = '100 000 001';

      final startedPeers = <String>[];
      final focusedPeers = <String>[];
      var refreshCount = 0;
      var hbbsQueryCount = 0;
      Completer<void>? launchGate;
      var failNextLaunch = false;
      final homeKey = GlobalKey<DeskLinkDesktopHomeState>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskLinkDesktopHome(
              key: homeKey,
              accountStore: store,
              serverModel: serverModel,
              sessionTracker: tracker,
              overrideHbbsOnlineStates: const {
                '100000001': true,
                '200000002': true,
                '300000003': false,
              },
              overrideServiceStopped: false,
              overrideVideoConnCount: 0,
              overridePermanentPasswordSet: true,
              onStartRemote: (d) async {
                startedPeers.add(d.peerId);
                final gate = launchGate;
                if (gate != null) {
                  await gate.future;
                }
                if (failNextLaunch) {
                  failNextLaunch = false;
                  throw StateError('launch boom');
                }
              },
              onFocusRemote: (d) => focusedPeers.add(d.peerId),
              onRefreshDevices: () async => refreshCount++,
              onQueryHbbsOnlines: (_) async => hbbsQueryCount++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) In-flight re-entry guard + rollback on failure
      launchGate = Completer<void>();
      failNextLaunch = true;
      await tester.tap(find.text(DeskLinkLabels.enterDesktop));
      await tester.pump();
      expect(tracker.stateFor('200000002'),
          DeskLinkOutgoingSessionState.connecting);
      expect(startedPeers, ['200000002']);

      // Re-entry while in-flight must be ignored (e.g. Enter key while launching).
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(startedPeers, ['200000002']);

      // Failure rolls back connecting state cleanly to idle.
      launchGate.complete();
      launchGate = null;
      await tester.pumpAndSettle();
      expect(tracker.stateFor('200000002'), DeskLinkOutgoingSessionState.idle);
      expect(find.text('启动远程会话失败，请重试'), findsOneWidget);

      // 2) Enter key starts remote session on selected online PC.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(startedPeers, ['200000002', '200000002']);
      tracker.markConnected('200000002');
      await tester.pumpAndSettle();

      // Enter key on connected PC focuses existing window instead of re-launching.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(focusedPeers, ['200000002']);
      expect(startedPeers.length, 2);

      // 3) Double-tap sidebar row triggers focus (when connected) or start (when idle).
      tracker.markClosed('200000002');
      await tester.pumpAndSettle();
      final rowFinder = find.text('A主力机').first;
      await tester.tap(rowFinder);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(rowFinder);
      await tester.pump();
      expect(startedPeers.length, 3);
      tracker.markClosed('200000002');
      await tester.pumpAndSettle();

      // 4) Down/Up arrow keys navigate sidebar remote devices (A主力机 -> Z离线机, skipping hidden self).
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(find.text('设备当前离线'), findsOneWidget);
      expect(find.text('仍尝试连接'), findsOneWidget);

      // Offline secondary button "仍尝试连接" initiates connection cleanly.
      await tester.tap(find.text('仍尝试连接'));
      await tester.pump();
      expect(startedPeers.last, '300000003');
      tracker.markClosed('300000003');
      await tester.pumpAndSettle();

      // 5) F5 & Ctrl+R refresh devices + hbbs.
      final beforeRefresh = refreshCount;
      final beforeHbbs = hbbsQueryCount;
      await tester.sendKeyEvent(LogicalKeyboardKey.f5);
      await tester.pumpAndSettle();
      expect(refreshCount, beforeRefresh + 1);
      expect(hbbsQueryCount, greaterThan(beforeHbbs));

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(refreshCount, beforeRefresh + 2);

      // 6) Esc closes settings pane.
      homeKey.currentState!.openSettings();
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkSettingsView), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkSettingsView), findsNothing);

      await store.logout();
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'DeskLinkLoginCard autofocuses username, hands focus to password on Enter, and submits on Enter',
        (tester) async {
      final backend = _V5FakeBackend();
      final bridge = _V5FakeLocalBridge();
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);

      var loginOk = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: DeskLinkLoginCard(
                accountStore: store,
                onLoginSuccess: () => loginOk = true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final userField = tester.widget<TextField>(find.byType(TextField).at(0));
      final passField = tester.widget<TextField>(find.byType(TextField).at(1));
      expect(userField.autofocus, isTrue);
      expect(userField.focusNode?.hasFocus, isTrue);

      await tester.enterText(find.byType(TextField).at(0), 'alice');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pump();
      expect(passField.focusNode?.hasFocus, isTrue);

      await tester.enterText(find.byType(TextField).at(1), 'pw');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(loginOk, isTrue);
      expect(store.isAuthenticated, isTrue);
    });
  });

  group('Phase 1 Tracker, Settings copy, Remote path pill & Calm Glass dialogs',
      () {
    test('tracker reconcileActivePeers preserves connecting state for open unconfirmed windows',
        () {
      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);

      tracker.markConnecting('111 222 333');
      tracker.reconcileActivePeers({'111222333', '444555666'});
      expect(tracker.stateFor('111222333'),
          DeskLinkOutgoingSessionState.connecting);
      expect(tracker.stateFor('444555666'),
          DeskLinkOutgoingSessionState.connecting);

      tracker.reconcileActivePeers(
        {'111222333', '444555666'},
        connectedPeerIds: {'444555666'},
      );
      expect(tracker.stateFor('111222333'),
          DeskLinkOutgoingSessionState.connecting);
      expect(tracker.stateFor('444555666'),
          DeskLinkOutgoingSessionState.connected);
    });

    testWidgets(
        'DeskLinkSettingsView shows accurate non-Tailscale auto direct/relay wording',
        (tester) async {
      final backend = _V5FakeBackend();
      final bridge = _V5FakeLocalBridge();
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        tailscaleDetector: DeskLinkTailscaleDetector(
          detectOverride: () async => '',
        ),
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'pw');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskLinkSettingsView(
              accountStore: store,
              isAndroidPureController: false,
              overrideServiceStopped: false,
              overrideVideoConnCount: 0,
              overridePermanentPasswordSet: true,
              overrideInstalled: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('网络'));
      await tester.pumpAndSettle();

      expect(find.text('智能直连引擎'), findsOneWidget);
      expect(find.text('自动直连 / 中继'), findsOneWidget);
      expect(find.text('中继模式'), findsNothing);
      expect(find.textContaining('Tailscale'), findsNothing);
    });

    testWidgets(
        'DeskLinkRemoteSessionBar renders clickable signal+timer pill and DeskLinkNetworkStatsPopover shows transport modes',
        (tester) async {
      expect(
        resolveDeskLinkConnectionMode(direct: true, streamType: 'UDP'),
        DeskLinkConnectionMode.direct,
      );
      expect(
        resolveDeskLinkConnectionMode(
            direct: true, streamType: 'Tailscale TCP'),
        DeskLinkConnectionMode.tailscale,
      );
      expect(
        resolveDeskLinkConnectionMode(direct: false, streamType: 'Relay'),
        DeskLinkConnectionMode.relay,
      );

      var statsToggles = 0;
      for (final entry in const [
        (DeskLinkConnectionMode.direct, 16, 'UDP P2P'),
        (DeskLinkConnectionMode.tailscale, 28, 'Tailscale'),
        (DeskLinkConnectionMode.relay, 85, 'TCP 中继'),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DeskLinkRemoteSessionBar(
                    deviceName: '主力开发机',
                    isConnected: true,
                    connectedDuration: const Duration(seconds: 42),
                    connectionMode: entry.$1,
                    latencyMs: entry.$2,
                    showWindowControls: true,
                    onToggleNetworkStats: () => statsToggles++,
                  ),
                  DeskLinkNetworkStatsPopover(
                    latencyMs: entry.$2,
                    transportText: entry.$3,
                    remoteDeviceText: '主力开发机',
                  ),
                ],
              ),
            ),
          ),
        );
        expect(find.byType(DeskLinkSignalBarsIcon), findsNWidgets(2));
        expect(find.text('00:00:42'), findsOneWidget);
        expect(find.text(entry.$3), findsOneWidget);
        await tester.tap(find.text('00:00:42'));
        await tester.pump();
        expect(tester.takeException(), isNull);
      }
      expect(statsToggles, 3);
    });

    testWidgets(
        'OverlayDialogManager updates single Liquid Glass connecting card in-place and wrongPasswordDialog shows inline error directly',
        (tester) async {
      final overlayKeyState = OverlayKeyState();
      final dialogManager = OverlayDialogManager()
        ..setOverlayState(overlayKeyState);
      final sessionId = const Uuid().v4obj();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Overlay(key: overlayKeyState.key),
          ),
        ),
      );

      // 1) Single connecting card transitions in-place on waiting-for-image.
      dialogManager.showLoading('正在连接 主力开发机...', onCancel: () {});
      await tester.pump();
      expect(find.byType(DeskLinkConnectingOverlayCard), findsOneWidget);
      expect(find.text('正在连接 主力开发机...'), findsOneWidget);

      dialogManager.show(
        (setState, close, context) => CustomAlertDialog(
          content: const Text('legacy'),
        ),
        tag: '$sessionId-waiting-for-image',
      );
      await tester.pump();

      // Still ONE single Liquid Glass connecting card, zero legacy CustomAlertDialog flash.
      expect(find.byType(DeskLinkConnectingOverlayCard), findsOneWidget);
      expect(find.byType(CustomAlertDialog), findsNothing);
      expect(find.text(kMsgboxTextWaitingForImage), findsOneWidget);

      dialogManager.dismissByTag('$sessionId-waiting-for-image');
      await tester.pump();
      expect(find.byType(DeskLinkConnectingOverlayCard), findsNothing);

      // 2) wrongPasswordDialog opens password prompt directly with inline error (no second Retry alert).
      wrongPasswordDialog(
        sessionId,
        dialogManager,
        're-input-password',
        'Error',
        'Wrong Password',
      );
      await tester.pumpAndSettle();

      expect(find.byType(DeskLinkGlassDialog), findsOneWidget);
      expect(find.text('Wrong Password'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(find.byType(PasswordWidget), findsOneWidget);

      dialogManager.dismissAll();
      await tester.pump();
    });
  });

  group('Phase 2 Windows Liquid Glass craft, ergonomics & secondary polish', () {
    testWidgets(
        'avoids double DeskLinkLiquidCanvas seam, unifies 44px main titlebar, removes outgoing banner duplication, and enforces #B45309 light amber contrast',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const windowManagerChannel = MethodChannel('window_manager');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        windowManagerChannel,
        (call) async => false,
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(windowManagerChannel, null));

      final backend = _V5FakeBackend();
      backend.devices['200000002'] = _winDevice(
        peerId: '200000002',
        hostname: 'WORK-PC',
        alias: '开发主力机',
        online: true,
      );
      final bridge = _V5FakeLocalBridge(myId: '100000001');
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);
      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);
      await store.login(username: 'alice', password: 'pw');

      final ffi = _V5FakeFFI();
      addTearDown(ffi.cleanup);
      final serverModel = ServerModel(WeakReference(ffi));
      serverModel.serverId.text = '100 000 001';

      final tabController = DesktopTabController(tabType: DesktopTabType.main);
      tabController.add(TabInfo(
        key: kTabLabelHomePage,
        label: kTabLabelHomePage,
        closable: false,
        page: DeskLinkDesktopHome(
          accountStore: store,
          serverModel: serverModel,
          sessionTracker: tracker,
          overrideHbbsOnlineStates: const {'200000002': true},
          overrideServiceStopped: false,
          overrideVideoConnCount: 0,
          overridePermanentPasswordSet: true,
        ),
      ));

      late Color lightWarn;
      late Color darkWarn;
      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                lightWarn = DeskLinkTheme.warnAccent(ctx);
                return DesktopTab(
                  controller: tabController,
                  showLogo: true,
                  showTitle: true,
                  showMinimize: true,
                  showMaximize: false,
                  showClose: true,
                );
              },
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();

      // Light-mode amber foreground contrast is strictly #B45309.
      expect(DeskLinkTheme.warnColor, const Color(0xFFB45309));
      expect(lightWarn, const Color(0xFFB45309));

      // UU light-first main shell avoids DeskLinkLiquidCanvas seam.
      expect(find.byType(DeskLinkLiquidCanvas), findsNothing);

      // Main titlebar height is 44px for DesktopTabType.main (while remote bar is 40px).
      final homeTop = tester.getTopLeft(find.byType(DeskLinkDesktopHome)).dy;
      expect(homeTop, closeTo(44.0, 0.5));
      expect(kDeskLinkRemoteBarHeight, 40.0);

      // Connected outgoing session renders Fig 6 banner + stage CTA cleanly.
      tracker.markConnected('200000002');
      await tester.pumpAndSettle();
      expect(find.text('本机正在控制此电脑'), findsOneWidget);
      expect(find.text(DeskLinkLabels.establishedConnection), findsOneWidget);
      expect(find.text(DeskLinkLabels.showRemoteWindow), findsOneWidget);
      expect(find.text(DeskLinkLabels.disconnectAllControl), findsOneWidget);

      // LiquidGlassSurface renders neutral matte dark graphite (#1C1E22) with zero BackdropFilter and zero specular strip.
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('phase2-dark-surface-check'),
          theme: MyTheme.darkTheme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                darkWarn = DeskLinkTheme.warnAccent(ctx);
                return const Column(
                  children: [
                    LiquidGlassSurface(
                      borderRadius: 0,
                      height: 34,
                      child: Text('full-bleed'),
                    ),
                    LiquidGlassSurface(
                      borderRadius: 16,
                      height: 48,
                      child: Text('rounded'),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(darkWarn, const Color(0xFFFBBF24));
      expect(find.byType(BackdropFilter), findsNothing);
      final fullBleedSurface = find.ancestor(
        of: find.text('full-bleed'),
        matching: find.byType(LiquidGlassSurface),
      );
      expect(
        find.descendant(
          of: fullBleedSurface,
          matching: find.byType(Positioned),
        ),
        findsNothing,
      );
      final roundedSurface = find.ancestor(
        of: find.text('rounded'),
        matching: find.byType(LiquidGlassSurface),
      );
      expect(
        find.descendant(
          of: roundedSurface,
          matching: find.byType(Positioned),
        ),
        findsNothing,
      );
      final roundedDecorated = tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: roundedSurface,
              matching: find.byType(DecoratedBox),
            ),
          )
          .where((box) {
        final dec = box.decoration;
        return dec is BoxDecoration && dec.color == DeskLinkTheme.darkCard;
      });
      expect(roundedDecorated, isNotEmpty);

      await store.logout();
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'store.refreshLocalTailscaleIp updates IP cleanly while Settings 网络 tab hides Tailscale clutter',
        (tester) async {
      final backend = _V5FakeBackend();
      final bridge = _V5FakeLocalBridge();
      var currentTsIp = '';
      var detectCalls = 0;

      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        tailscaleDetector: DeskLinkTailscaleDetector(
          detectOverride: () async {
            detectCalls++;
            return currentTsIp;
          },
        ),
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'pw');
      final initialCalls = detectCalls;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskLinkSettingsView(
              accountStore: store,
              isAndroidPureController: false,
              overrideServiceStopped: false,
              overrideVideoConnCount: 0,
              overridePermanentPasswordSet: true,
              overrideInstalled: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('网络'));
      await tester.pumpAndSettle();

      expect(find.text('智能直连引擎'), findsOneWidget);
      expect(find.text('自动直连 / 中继'), findsOneWidget);
      expect(find.text('默认开启统计浮窗'), findsOneWidget);
      expect(find.text('重新检测'), findsNothing);
      expect(find.textContaining('Tailscale'), findsNothing);

      // Toggle 默认开启统计浮窗 switch cleanly.
      await tester.tap(find.text('关'));
      await tester.pump();
      expect(find.text('开'), findsOneWidget);

      currentTsIp = '100.88.77.66';
      await store.refreshLocalTailscaleIp();
      expect(detectCalls, greaterThan(initialCalls));
      expect(store.localTailscaleIp, '100.88.77.66');
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'DeskLinkRemoteSessionBar prevents narrow-width overflow, avoids duplicate multi-tab device name, and exposes 全部屏幕 (kAllDisplayValue)',
        (tester) async {
      expect(
        formatDeskLinkDisplayLabel(0, width: 1920, height: 1080),
        '显示器 1 (1920×1080)',
      );
      expect(formatDeskLinkDisplayLabel(kAllDisplayValue), '全部屏幕');

      final displayLabels = <String>[
        formatDeskLinkDisplayLabel(0, width: 1920, height: 1080),
        formatDeskLinkDisplayLabel(1, width: 2560, height: 1440),
      ];
      int? selectedDisplay;

      // Narrow widths (620px, 700px, 760px, 850px) single-tab & multi-tab with zero overflow.
      for (final width in const [620.0, 700.0, 760.0, 850.0]) {
        tester.view.physicalSize = Size(width, 400);
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DeskLinkRemoteSessionBar(
                deviceName: '超长名称研发工作站-Windows11-Workstation',
                isConnected: true,
                connectedDuration: const Duration(hours: 1, minutes: 23, seconds: 45),
                connectionMode: DeskLinkConnectionMode.tailscale,
                displayCount: 2,
                currentDisplay: 0,
                displayLabels: displayLabels,
                isRelativeMouseMode: true,
                showWindowControls: true,
                onSelectDisplay: (idx) => selectedDisplay = idx,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'single-tab width=$width');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DeskLinkRemoteSessionBar(
                deviceName: '主力工作站-Alpha',
                isConnected: true,
                connectedDuration: const Duration(minutes: 12, seconds: 5),
                connectionMode: DeskLinkConnectionMode.direct,
                displayCount: 2,
                currentDisplay: 0,
                displayLabels: displayLabels,
                tabs: const [
                  DeskLinkSessionTabItem(
                    id: '111222333',
                    label: '主力工作站-Alpha',
                    isConnected: true,
                    isSelected: true,
                  ),
                  DeskLinkSessionTabItem(
                    id: '444555666',
                    label: '测试机-Beta',
                    isConnected: true,
                    isSelected: false,
                  ),
                ],
                isRelativeMouseMode: true,
                showWindowControls: true,
                onSelectDisplay: (idx) => selectedDisplay = idx,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'multi-tab width=$width');
        // Multi-tab bar does NOT duplicate the active device name outside the tab pill.
        expect(find.text('主力工作站-Alpha'), findsOneWidget);
      }

      // Open '+' multi-display dropdown -> verify 全部屏幕 (kAllDisplayValue) & resolution labels.
      await tester.tap(find.byIcon(Icons.add_rounded));
      await tester.pumpAndSettle();
      expect(find.text('显示器 1 (1920×1080)'), findsOneWidget);
      expect(find.text('显示器 2 (2560×1440)'), findsOneWidget);
      expect(find.text('全部屏幕'), findsOneWidget);

      await tester.tap(find.text('全部屏幕'));
      await tester.pumpAndSettle();
      expect(selectedDisplay, kAllDisplayValue);

      // Control Center also exposes 全部屏幕 inside display submenu when displayCount > 1.
      int? ccSelectedDisplay;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: DeskLinkControlCenterPanel(
                deviceName: '主力工作站-Alpha',
                displayCount: 2,
                currentDisplay: 0,
                displayLabels: displayLabels,
                onSelectDisplay: (idx) => ccSelectedDisplay = idx,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('显示器 1'));
      await tester.pumpAndSettle();
      expect(find.text('全部屏幕'), findsOneWidget);
      await tester.tap(find.text('全部屏幕'));
      await tester.pump();
      expect(ccSelectedDisplay, kAllDisplayValue);

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    testWidgets(
        'DeskLinkFullscreenFloatingBar auto-hides after 2.5s inactivity, reappears on top-edge hover, and RemotePage.restoreKeyboardAfterLocalOverlay is safe',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: DeskLinkFullscreenFloatingBar(
                      deviceName: '主力开发机',
                      isFullscreen: true,
                      isConnected: true,
                      controlCenterOpen: false,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      double pillOpacity() => tester
          .widget<AnimatedOpacity>(
            find.byKey(const ValueKey('desklink-fullscreen-pill-opacity')),
          )
          .opacity;
      bool pillIgnoring() => tester
          .widget<IgnorePointer>(
            find.byKey(const ValueKey('desklink-fullscreen-pill-pointer-guard')),
          )
          .ignoring;

      expect(pillOpacity(), 1.0);
      expect(pillIgnoring(), isFalse);

      // After 2.5s of pointer inactivity, floating pill auto-hides & stops blocking clicks.
      await tester.pump(const Duration(milliseconds: 2600));
      await tester.pump(const Duration(milliseconds: 250));
      expect(pillOpacity(), 0.0);
      expect(pillIgnoring(), isTrue);

      // Moving pointer to top-center edge sensor smoothly reveals the pill again.
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: const Offset(640, 200));
      await tester.pump();
      await gesture.moveTo(
        tester.getCenter(
          find.byKey(const ValueKey('desklink-fullscreen-top-edge-sensor')),
        ),
      );
      await tester.pump();
      expect(pillOpacity(), 1.0);
      expect(pillIgnoring(), isFalse);

      // RemotePage.restoreKeyboardAfterLocalOverlay is safe on an unmounted handle.
      final remoteHandle = RemotePage(
        id: '111222333',
        toolbarState: ToolbarState(),
      );
      remoteHandle.restoreKeyboardAfterLocalOverlay();
    });

    testWidgets(
        'SessionMetricsHud stays bottom-right click-through with tabular Chinese/compact labels and DeskLinkToastPill + setPasswordDialog use Liquid Glass tokens',
        (tester) async {
      tester.view.physicalSize = const Size(640, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final ffi = _V5FakeFFI();
      addTearDown(ffi.cleanup);
      ffi.ffiModel.setConnectionType('peer1', true, true, 'Tailscale');
      ffi.qualityMonitorModel.updateQualityStatus({
        'fps': '{"0":60}',
        'speed': '300',
        'delay': '14',
        'frame_interval_p95_ms': 17,
        'video_width': '2560',
        'video_height': '1440',
        'loss_rate': 3.2,
      });

      var canvasTapCount = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.darkTheme,
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => canvasTapCount++,
                  child: const SizedBox.expand(),
                ),
                const Align(
                  alignment: Alignment.topCenter,
                  child: DeskLinkToastPill(text: '已复制到剪贴板'),
                ),
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: SessionMetricsHud(
                    qualityMonitorModel: ffi.qualityMonitorModel,
                    ffiModel: ffi.ffiModel,
                    canvasModel: ffi.canvasModel,
                    connectedAt: DateTime.now(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      final hudRect = tester.getRect(find.byType(SessionMetricsHud));
      expect(hudRect.right, closeTo(640 - 12, 1.0));
      expect(hudRect.bottom, closeTo(680 - 12, 1.0));
      expect(find.text('Tailscale'), findsOneWidget);
      expect(find.text('60 fps'), findsOneWidget);
      expect(find.text('14 ms'), findsOneWidget);
      expect(find.text('17 ms frm.'), findsOneWidget);
      expect(find.text('3.2% drop'), findsOneWidget);
      expect(find.text('1440P'), findsOneWidget);

      // Click-through verified.
      await tester.tapAt(hudRect.center);
      await tester.pump();
      expect(canvasTapCount, 1);

      // Toast pill renders as a neutral matte elevated pill with dark-mode primary text (#F3F4F6)
      // and zero BackdropFilter / LiquidGlassSurface wrapper.
      final toastText = tester.widget<Text>(find.text('已复制到剪贴板'));
      expect(toastText.style?.color, DeskLinkTheme.darkTextPrimary);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(
        find.ancestor(
          of: find.text('已复制到剪贴板'),
          matching: find.byType(LiquidGlassSurface),
        ),
        findsNothing,
      );
      final toastPillBox = tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: find.byType(DeskLinkToastPill),
              matching: find.byType(DecoratedBox),
            ),
          )
          .where((box) {
        final dec = box.decoration;
        return dec is BoxDecoration && dec.color == DeskLinkTheme.darkElevated;
      });
      expect(toastPillBox, isNotEmpty);

      // setPasswordDialog uses DeskLinkGlassDialog cleanly without narrow-window overflow.
      final overlayKeyState = OverlayKeyState();
      final passwordDialogManager = OverlayDialogManager()
        ..setOverlayState(overlayKeyState);
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('phase2-password-dialog-check'),
          theme: MyTheme.darkTheme,
          home: Scaffold(
            body: Overlay(key: overlayKeyState.key),
          ),
        ),
      );
      setPasswordDialog(dialogManager: passwordDialogManager);
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkGlassDialog), findsOneWidget);
      expect(find.byType(Chip), findsNothing);
      expect(tester.takeException(), isNull);

      passwordDialogManager.dismissAll();
      await tester.pump();
    });
  });

  group('Wave 2 Windows fixed 920x680 lock, header convergence, menus, incoming clients & wallpaper',
      () {
    test(
        'fixed 920x680 main window ignores saved oversized/maximized state, clamps screen offset, and saves 920x680 non-maximized',
        () async {
      final binding = _V5WinTestBinding();
      platformFFI.setBindingForTesting(binding);
      expect(isFixedDeskLinkMainWindow(), isTrue);

      final opts = getHiddenTitleBarWindowOptions(isMainWindow: true);
      expect(opts.size, kDeskLinkFixedMainWindowSize);
      expect(opts.minimumSize, kDeskLinkFixedMainWindowSize);
      expect(opts.maximumSize, kDeskLinkFixedMainWindowSize);

      // Save an oversized + maximized legacy window frame.
      binding.localFlutterOptions['${windowFramePrefix}Main'] =
          LastWindowPosition(1600, 1000, 1850, 900, true, false).toString();

      final calls = <MethodCall>[];
      const windowManagerChannel = MethodChannel('window_manager');
      const windowSizeChannel = MethodChannel('flutter/windowsize');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        windowManagerChannel,
        (call) async {
          calls.add(call);
          if (call.method == 'getBounds') {
            return <String, dynamic>{
              'x': 120.0,
              'y': 80.0,
              'width': 920.0,
              'height': 680.0,
            };
          }
          if (call.method == 'isMaximized') return false;
          return true;
        },
      );
      messenger.setMockMethodCallHandler(
        windowSizeChannel,
        (call) async {
          if (call.method == 'getScreenList') {
            return [
              <String, dynamic>{
                'frame': [0.0, 0.0, 1920.0, 1080.0],
                'visibleFrame': [0.0, 0.0, 1920.0, 1040.0],
                'scaleFactor': 1.0,
              },
            ];
          }
          return null;
        },
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(windowManagerChannel, null);
        messenger.setMockMethodCallHandler(windowSizeChannel, null);
      });

      final restored = await restoreWindowPosition(WindowType.Main);
      expect(restored, isTrue);

      expect(calls.any((c) => c.method == 'maximize'), isFalse);
      final minCalls = calls.where((c) => c.method == 'setMinimumSize').toList();
      final maxCalls = calls.where((c) => c.method == 'setMaximumSize').toList();
      expect(minCalls, isNotEmpty);
      expect(minCalls.last.arguments['width'], 920.0);
      expect(minCalls.last.arguments['height'], 680.0);
      expect(maxCalls.last.arguments['width'], 920.0);
      expect(maxCalls.last.arguments['height'], 680.0);
      expect(
        calls.any((c) =>
            c.method == 'setMaximizable' &&
            c.arguments['isMaximizable'] == false),
        isTrue,
      );
      expect(
        calls.any((c) =>
            c.method == 'setResizable' && c.arguments['isResizable'] == false),
        isTrue,
      );
      final posCall = calls.firstWhere(
        (c) => c.method == 'setBounds' && c.arguments['x'] != null,
      );
      // Clamped inside [0, 1920 - 920] x [0, 1040 - 680].
      expect(posCall.arguments['x'], 1000.0);
      expect(posCall.arguments['y'], 360.0);

      await saveWindowPosition(WindowType.Main, flush: true);
      final saved = LastWindowPosition.loadFromString(
        binding.localFlutterOptions['${windowFramePrefix}Main'] ?? '',
      );
      expect(saved, isNotNull);
      expect(saved!.width, 920.0);
      expect(saved.height, 680.0);
      expect(saved.isMaximized, isFalse);
    });

    testWidgets(
        'header converges to 3 icons (刷新/运行状态/账号与本机), device ⋮ menu is unsquished (>=100px wide), right pane aligns flush, and real wallpaper renders with fallback',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const windowManagerChannel = MethodChannel('window_manager');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        windowManagerChannel,
        (call) async => false,
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(windowManagerChannel, null));

      const validWallpaperB64 =
          'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEklEQVR42mP8z8AARAwMjHAAABcBAfw38+gIAAAAAElFTkSuQmCC';

      final backend = _V5FakeBackend();
      backend.devices['100000001'] = _winDevice(
        peerId: '100000001',
        hostname: 'SELF-PC',
        alias: '本机电脑',
        online: true,
      );
      backend.devices['200000002'] = _winDevice(
        peerId: '200000002',
        hostname: 'DEV-WALLPAPER',
        alias: '主力开发机',
        online: true,
        wallpaperB64: validWallpaperB64,
      );
      backend.devices['300000003'] = _winDevice(
        peerId: '300000003',
        hostname: 'DEV-FALLBACK',
        alias: '备用测试机',
        online: true,
        wallpaperB64: '',
      );

      final bridge = _V5FakeLocalBridge(myId: '100000001');
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);
      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);
      await store.login(username: 'alice', password: 'pw');

      final ffi = _V5FakeFFI();
      addTearDown(ffi.cleanup);
      final serverModel = ServerModel(WeakReference(ffi));
      serverModel.serverId.text = '100 000 001';

      final tabController = DesktopTabController(tabType: DesktopTabType.main);
      tabController.add(TabInfo(
        key: kTabLabelHomePage,
        label: kTabLabelHomePage,
        closable: false,
        page: DeskLinkDesktopHome(
          accountStore: store,
          serverModel: serverModel,
          sessionTracker: tracker,
          overrideHbbsOnlineStates: const {
            '100000001': true,
            '200000002': true,
            '300000003': true,
          },
          overrideServiceStopped: false,
          overrideVideoConnCount: 0,
          overridePermanentPasswordSet: true,
        ),
      ));

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: Scaffold(
            body: DesktopTab(
              controller: tabController,
              showLogo: true,
              showTitle: true,
              showMinimize: true,
              showMaximize: false,
              showClose: true,
              tail: DesktopMainHeaderActions(accountStore: store),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();

      // 1) Converged 3-icon header: sync, notifications, person; zero ☰ menu icon.
      expect(find.byIcon(Icons.sync_rounded), findsOneWidget);
      expect(find.byIcon(Icons.notifications_none_rounded), findsOneWidget);
      expect(find.byIcon(Icons.person_outline_rounded), findsOneWidget);
      expect(find.byIcon(Icons.menu_rounded), findsNothing);

      // 🔔 opens clean host runtime status menu without duplicates.
      await tester.tap(find.byTooltip('运行状态'));
      await tester.pumpAndSettle();
      expect(find.text('被控服务运行中'), findsOneWidget);
      expect(find.text('刷新设备状态'), findsNothing);
      expect(find.text('打开设置'), findsNothing);
      await tester.tapAt(const Offset(460, 340));
      await tester.pumpAndSettle();
      expect(find.text('被控服务运行中'), findsNothing);

      // 👤 opens account & host binding menu without duplicate 设置.
      await tester.tap(find.byTooltip('账号与本机'));
      await tester.pumpAndSettle();
      expect(find.text('alice'), findsOneWidget);
      expect(find.text('解绑本机'), findsOneWidget);
      expect(find.text(DeskLinkLabels.logoutButton), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(Material).last,
          matching: find.text('设置'),
        ),
        findsNothing,
      );
      await tester.tapAt(const Offset(460, 340));
      await tester.pumpAndSettle();
      expect(find.text('解绑本机'), findsNothing);

      // 2) Device with wallpaperB64 renders Image inside DeskLinkWallpaperBackdrop.
      expect(find.byType(DeskLinkWallpaperBackdrop), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(DeskLinkWallpaperBackdrop),
          matching: find.byType(Image),
        ),
        findsOneWidget,
      );

      // Right pane hero & 快速启动 align flush symmetrically at 920px width.
      final heroRect = tester.getRect(find.byType(AspectRatio).first);
      final quickRect = tester.getRect(
        find.ancestor(
          of: find.text(DeskLinkLabels.quickLaunchTitle),
          matching: find.byType(Column),
        ).first,
      );
      expect(heroRect.left, closeTo(quickRect.left, 1.0));
      expect(heroRect.right, closeTo(quickRect.right, 1.0));
      expect(heroRect.right, closeTo(920.0 - 28.0, 2.0));

      // 3) ⋮ PopupMenuButton opens unsquished (width >= 100) with 重命名 / 刷新状态 / 解绑.
      await tester.tap(find.byTooltip('设备操作').first);
      await tester.pumpAndSettle();
      expect(find.text('重命名'), findsOneWidget);
      expect(find.text(DeskLinkLabels.refreshStatus), findsOneWidget);
      expect(find.text('解绑'), findsOneWidget);
      final menuTextRect = tester.getRect(find.text('刷新状态'));
      final menuSurface = find.ancestor(
        of: find.text('刷新状态'),
        matching: find.byType(Material),
      ).first;
      expect(tester.getSize(menuSurface).width, greaterThanOrEqualTo(100.0));
      expect(menuTextRect.width, greaterThan(40.0));
      await tester.tapAt(const Offset(460, 340));
      await tester.pumpAndSettle();
      expect(find.text('刷新状态'), findsNothing);

      // 4) Switching to device without wallpaper falls back to procedural painter (no Image).
      await tester.tap(find.text('备用测试机'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.text('备用测试机'), findsNWidgets(2));
      expect(
        find.descendant(
          of: find.byType(DeskLinkWallpaperBackdrop),
          matching: find.byType(Image),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);

      await store.logout();
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'Image 2 本机被控中 polls incoming-clients JSON (Client.fromJson null-safe) and renders client 公司, timer, and per-client disconnect',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final binding = _V5WinTestBinding();
      binding.incomingClientsJson = jsonEncode([
        <String, dynamic>{
          'id': 42,
          'name': '公司',
          'peer_id': '777888999',
          'conn_type': 'remote',
          'is_file_transfer': false,
        },
      ]);
      platformFFI.setBindingForTesting(binding);

      final backend = _V5FakeBackend();
      final bridge = _V5FakeLocalBridge(myId: '100000001');
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'pw');

      final ffi = _V5FakeFFI();
      addTearDown(ffi.cleanup);
      final serverModel = ServerModel(WeakReference(ffi));
      serverModel.serverId.text = '100 000 001';

      final homeKey = GlobalKey<DeskLinkDesktopHomeState>();
      final disconnectedClients = <Client>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskLinkDesktopHome(
              key: homeKey,
              accountStore: store,
              serverModel: serverModel,
              overrideServiceStopped: false,
              overrideVideoConnCount: 1,
              overridePermanentPasswordSet: true,
              overrideIncomingStartedAt:
                  DateTime.now().subtract(const Duration(seconds: 75)),
              onDisconnectIncomingClient: (client) async {
                disconnectedClients.add(client);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Poll incoming-clients JSON into Image 2 with empty serverModel.clients.
      await homeKey.currentState!.pollIncomingClientsForTesting();
      await tester.pumpAndSettle();

      expect(find.text('本机被控中'), findsOneWidget);
      expect(find.text('当前有 1 台设备正在控制此电脑'), findsOneWidget);
      expect(find.text('公司'), findsOneWidget);
      expect(find.text('00:01:15'), findsOneWidget);
      expect(find.text('远程控制'), findsOneWidget);

      await tester.tap(find.text('断开远控'));
      await tester.pump();
      expect(disconnectedClients, hasLength(1));
      expect(disconnectedClients.single.id, 42);
      expect(disconnectedClients.single.name, '公司');

      await store.logout();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
