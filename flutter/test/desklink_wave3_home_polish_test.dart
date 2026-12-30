import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desklink/android_device_detail_page.dart';
import 'package:flutter_hbb/desklink/android_home_panel.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_components.dart';
import 'package:flutter_hbb/desklink/desklink_desktop_home.dart';
import 'package:flutter_hbb/desklink/desklink_outgoing_session_tracker.dart';
import 'package:flutter_hbb/desklink/desklink_skeleton.dart';
import 'package:flutter_hbb/desklink/desklink_tailscale.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/mobile/pages/home_page.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _Wave3RecordingTransport implements DeskLinkHttpTransport {
  final Future<DeskLinkHttpResponse> Function(DeskLinkHttpRequest req) handler;

  _Wave3RecordingTransport(this.handler);

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) =>
      handler(request);

  @override
  void close() {}
}

class _Wave3FakeTestBinding extends Fake implements RustdeskImpl {
  final Map<String, String> localFlutterOptions = <String, String>{};

  @override
  String translate({
    required String name,
    required String locale,
    dynamic hint,
  }) =>
      name;

  @override
  String mainGetAppNameSync({dynamic hint}) => 'XX Link';

  @override
  bool mainIsInstalled({dynamic hint}) => false;

  @override
  bool mainIsInstalledLowerVersion({dynamic hint}) => false;

  @override
  bool isDisableInstallation({dynamic hint}) => false;

  @override
  bool isDisableAb({dynamic hint}) => false;

  @override
  bool isDisableSettings({dynamic hint}) => false;

  @override
  bool isDisableAccount({dynamic hint}) => false;

  @override
  bool isDisableGroupPanel({dynamic hint}) => false;

  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  bool isOutgoingOnly({dynamic hint}) => false;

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
  String mainGetEnv({required String key, dynamic hint}) => '';

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';

  @override
  String mainGetOptionSync({required String key, dynamic hint}) => '';

  @override
  String mainGetPeerOptionSync({
    required String id,
    required String key,
    dynamic hint,
  }) =>
      '';

  @override
  Future<String> mainGetCommon({required String key, dynamic hint}) async =>
      key == 'incoming-clients' ? '[]' : 'false';

  @override
  int mainMaxEncryptLen({dynamic hint}) => 64;

  @override
  Future<bool> mainSetPermanentPasswordWithResult({
    required String password,
    dynamic hint,
  }) async =>
      true;
}

class _Wave3FakeFFI extends Fake implements FFI {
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

class _Wave3FakeLocalBridge implements DeskLinkLocalBridge {
  @override
  bool isWindows;
  @override
  bool isAndroid;
  @override
  String platformName;

  String myId;
  final String uuid = 'uuid-wave3-host';
  final String hostname = 'WAVE3-SELF-PC';
  Map<String, String> options = <String, String>{};
  final Map<String, String> localOptions = <String, String>{};
  List<String> favs = <String>[];
  final Map<String, Map<String, String>> peers =
      <String, Map<String, String>>{};

  _Wave3FakeLocalBridge({
    this.isWindows = true,
    this.isAndroid = false,
    this.myId = '100000001',
  }) : platformName = isWindows ? 'windows' : 'android';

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
  Future<String> getLastRemoteId() async => '';

  @override
  Future<void> clearRemoteId() async {}

  @override
  Future<String> getMyId() async => myId;

  @override
  Future<String> getUuid() async => uuid;

  @override
  Future<String> getHostname() async => hostname;

  @override
  Future<bool> isUnattendedEnabled() async => true;
}

class _Wave3FakeBackend {
  final Map<String, DeskLinkDeviceInfo> devices =
      <String, DeskLinkDeviceInfo>{};
  String deviceAccessKey = 'acct_key_wave3_0123456789';

  final Map<String, dynamic> serverConfigJson = <String, dynamic>{
    'id_server': '192.0.2.10',
    'relay_server': '',
    'key': base64Encode(List<int>.generate(32, (i) => (i * 7 + 5) & 0xff)),
    'api_server': '',
  };

  DeskLinkAccountClient createClient() {
    return DeskLinkAccountClient(
      baseUrl: 'https://auth.desklink.internal:18443',
      transport: _Wave3RecordingTransport(_handle),
    );
  }

  Future<DeskLinkHttpResponse> _handle(DeskLinkHttpRequest req) async {
    final path = req.uri.path;
    if (path == '/api/v1/auth/login' && req.method == 'POST') {
      return _json(200, <String, dynamic>{
        'access_token': 'tok-wave3',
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
    if (path == '/api/v1/devices/unbind' && req.method == 'POST') {
      final body = jsonDecode(req.body ?? '{}') as Map<String, dynamic>;
      final peerId = '${body['peer_id'] ?? ''}'.trim();
      devices.remove(peerId);
      return _json(200, <String, dynamic>{'ok': true});
    }
    if (path.startsWith('/api/v1/devices/') && req.method == 'PATCH') {
      final peerId = Uri.decodeComponent(path.split('/').last);
      final body = jsonDecode(req.body ?? '{}') as Map<String, dynamic>;
      final existing = devices[peerId];
      if (existing != null) {
        final updated = existing.copyWith(alias: '${body['alias'] ?? ''}');
        devices[peerId] = updated;
        return _json(200, <String, dynamic>{
          'ok': true,
          'device': updated.toJson(),
        });
      }
      return _json(404, <String, dynamic>{'error': 'NOT_FOUND'});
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

DeskLinkDeviceInfo _makeDevice({
  required String peerId,
  required String hostname,
  String alias = '',
  bool online = true,
  String tailscaleIp = '',
}) {
  return DeskLinkDeviceInfo(
    peerId: peerId,
    hostname: hostname,
    alias: alias,
    os: 'windows',
    online: online,
    lastSeenAt: 1765000000,
    unattendedEnabled: true,
    boundAt: 1765000000,
    tailscaleIp: tailscaleIp,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    isTest = true;
    platformFFI.setBindingForTesting(_Wave3FakeTestBinding());
  });

  tearDown(() {
    isTest = false;
  });

  group('Wave 3 Desktop Home polish, skeleton, Ctrl+K & DS2.0 dialogs', () {
    testWidgets(
        'renders DeskLinkDesktopHomeSkeleton while uninitialized/loading and settles cleanly once initialized',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final backend = _Wave3FakeBackend();
      final bridge = _Wave3FakeLocalBridge(myId: '100000001');
      final initGate = Completer<String>();
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
        tailscaleDetector: DeskLinkTailscaleDetector(
          detectOverride: () => initGate.future,
        ),
      );
      addTearDown(store.dispose);

      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);

      unawaited(store.initialize());
      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.darkTheme,
          home: Scaffold(
            body: DeskLinkDesktopHome(
              accountStore: store,
              sessionTracker: tracker,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(store.isInitialized, isFalse);
      expect(store.isLoading, isTrue);
      expect(find.byType(DeskLinkDesktopHomeSkeleton), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      initGate.complete('');
      await tester.pumpAndSettle();

      expect(store.isInitialized, isTrue);
      expect(store.isLoading, isFalse);
      expect(find.byType(DeskLinkDesktopHomeSkeleton), findsNothing);
      expect(find.text(DeskLinkLabels.loginButton), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'supports Ctrl+K quick search filtering, empty state, ArrowDown/Enter connect, Esc dismiss, sidebar direct tag, and DS2.0 rename/unbind dialogs',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final backend = _Wave3FakeBackend();
      backend.devices['100000001'] = _makeDevice(
        peerId: '100000001',
        hostname: 'SELF-PC',
        alias: '本机电脑',
        online: true,
      );
      backend.devices['200000002'] = _makeDevice(
        peerId: '200000002',
        hostname: 'DEV-MAIN',
        alias: '主力开发机',
        online: true,
        tailscaleIp: '100.88.12.34',
      );
      backend.devices['300000003'] = _makeDevice(
        peerId: '300000003',
        hostname: 'DEV-BACKUP',
        alias: '备用测试机',
        online: true,
      );

      final bridge = _Wave3FakeLocalBridge(myId: '100000001');
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
        tailscaleDetector: DeskLinkTailscaleDetector(
          detectOverride: () async => '100.64.20.1',
        ),
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'pw');

      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);

      final ffi = _Wave3FakeFFI();
      addTearDown(ffi.cleanup);
      final serverModel = ServerModel(WeakReference(ffi));
      serverModel.serverId.text = '100 000 001';

      final startedIds = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.darkTheme,
          home: Scaffold(
            body: DeskLinkDesktopHome(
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
              onStartRemote: (device) async {
                startedIds.add(device.peerId);
                tracker.markClosed(device.peerId);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Sidebar shows concise '直连' badge when direct route is ready, zero 'Tailscale'.
      expect(find.text('直连'), findsOneWidget);
      expect(find.textContaining('Tailscale'), findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);

      // Ctrl+K opens quick search palette.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(find.byKey(DeskLinkDesktopHome.quickSearchKey), findsOneWidget);
      expect(
        find.byKey(DeskLinkDesktopHome.quickSearchInputKey),
        findsOneWidget,
      );

      // Typing narrows devices; unknown query shows DeskLinkEmptyState.
      await tester.enterText(
        find.byKey(DeskLinkDesktopHome.quickSearchInputKey),
        '备用',
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(DeskLinkDesktopHome.quickSearchKey),
          matching: find.text('备用测试机'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(DeskLinkDesktopHome.quickSearchKey),
          matching: find.text('主力开发机'),
        ),
        findsNothing,
      );

      await tester.enterText(
        find.byKey(DeskLinkDesktopHome.quickSearchInputKey),
        '不存在设备xyz',
      );
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkEmptyState), findsOneWidget);

      // Esc dismisses quick search palette.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(DeskLinkDesktopHome.quickSearchKey), findsNothing);

      // Re-open with Ctrl+K, ArrowDown + Enter connects to second device.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.byKey(DeskLinkDesktopHome.quickSearchKey), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.byKey(DeskLinkDesktopHome.quickSearchKey), findsNothing);
      expect(startedIds, ['300000003']);

      // Rename dialog uses DeskLinkDialog without BackdropFilter.
      await tester.tap(find.byTooltip('设备操作').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();

      expect(find.byType(DeskLinkDialog), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      await tester.enterText(
        find.descendant(
          of: find.byType(DeskLinkDialog),
          matching: find.byType(TextField),
        ),
        '备用工作站',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(find.byType(DeskLinkDialog), findsNothing);
      expect(find.text('备用工作站'), findsNWidgets(2));

      // Unbind dialog uses DeskLinkDialog without BackdropFilter.
      await tester.tap(find.byTooltip('设备操作').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('解绑'));
      await tester.pumpAndSettle();

      expect(find.byType(DeskLinkDialog), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      await tester.tap(find.text('解绑设备').last);
      await tester.pumpAndSettle();

      expect(find.byType(DeskLinkDialog), findsNothing);
      expect(find.text('备用工作站'), findsNothing);
      expect(tester.takeException(), isNull);

      await store.logout();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('Wave 3 Android UuAndroidColors neutral graphite & light tokens', () {
    testWidgets(
        'returns neutral graphite tokens in dark mode while preserving static light constants',
        (tester) async {
      // Static light-mode constants remain intact for existing consumers.
      expect(UuAndroidColors.pageBg, const Color(0xFFF4F6FA));
      expect(UuAndroidColors.cardBg, const Color(0xFFFFFFFF));
      expect(UuAndroidColors.primaryBlue, const Color(0xFF2563EB));
      expect(UuAndroidColors.textPrimary, const Color(0xFF111827));
      expect(UuAndroidColors.border, const Color(0xFFE5E7EB));
      expect(UuAndroidColors.cardShadow, const Color(0x0A0F172A));

      late Color darkPageBg;
      late Color darkCardBg;
      late Color darkBorder;
      late Color darkChipBg;
      late Color darkInputFill;
      late Color darkTextPrimary;
      late Color darkAccent;
      late Color lightPageBg;
      late Color lightCardBg;

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('uu-colors-dark'),
          theme: ThemeData.dark(useMaterial3: true),
          home: Builder(
            builder: (ctx) {
              darkPageBg = UuAndroidColors.pageBgOf(ctx);
              darkCardBg = UuAndroidColors.cardBgOf(ctx);
              darkBorder = UuAndroidColors.borderOf(ctx);
              darkChipBg = UuAndroidColors.chipBgOf(ctx);
              darkInputFill = UuAndroidColors.inputFillOf(ctx);
              darkTextPrimary = UuAndroidColors.textPrimaryOf(ctx);
              darkAccent = UuAndroidColors.primaryBlueOf(ctx);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(darkPageBg, const Color(0xFF141518));
      expect(darkCardBg, const Color(0xFF1C1E22));
      expect(darkBorder, const Color(0xFF2E323A));
      expect(darkChipBg, const Color(0xFF24272D));
      expect(darkInputFill, const Color(0xFF24272D));
      expect(darkTextPrimary, const Color(0xFFF3F4F6));
      expect(darkAccent, const Color(0xFF3B82F6));

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('uu-colors-light'),
          theme: ThemeData.light(useMaterial3: true),
          home: Builder(
            builder: (ctx) {
              lightPageBg = UuAndroidColors.pageBgOf(ctx);
              lightCardBg = UuAndroidColors.cardBgOf(ctx);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(lightPageBg, UuAndroidColors.pageBg);
      expect(lightCardBg, UuAndroidColors.cardBg);
    });
  });

  group('Wave 3 Android HomePage & AndroidHomePanel polish', () {
    testWidgets(
        'shows DeskLinkDeviceCardSkeleton while uninitialized/loading and settles cleanly',
        (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final backend = _Wave3FakeBackend();
      final bridge = _Wave3FakeLocalBridge(
        isWindows: false,
        isAndroid: true,
        myId: '900000001',
      );
      final initGate = Completer<String>();
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
        tailscaleDetector: DeskLinkTailscaleDetector(
          detectOverride: () => initGate.future,
        ),
      );
      addTearDown(store.dispose);

      unawaited(store.initialize());
      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.darkTheme,
          home: Scaffold(
            body: AndroidHomePanel(accountStore: store),
          ),
        ),
      );
      await tester.pump();

      expect(store.isInitialized, isFalse);
      expect(store.isLoading, isTrue);
      expect(find.byType(DeskLinkDeviceCardSkeleton), findsNWidgets(3));
      expect(find.byType(BackdropFilter), findsNothing);

      initGate.complete('');
      await tester.pumpAndSettle();

      expect(store.isInitialized, isTrue);
      expect(find.byType(DeskLinkDeviceCardSkeleton), findsNothing);
      expect(find.text(DeskLinkLabels.loginButton), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'supports AnimatedSize group collapse, DeskLinkBottomSheet filter, and HomePage tab state preservation without BackdropFilter',
        (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final backend = _Wave3FakeBackend();
      backend.devices['200000002'] = _makeDevice(
        peerId: '200000002',
        hostname: 'DEV-ONLINE',
        alias: '主力开发机',
        online: true,
        tailscaleIp: '100.88.12.34',
      );
      backend.devices['300000003'] = _makeDevice(
        peerId: '300000003',
        hostname: 'DEV-OFFLINE',
        alias: '离线笔记本',
        online: false,
      );

      final bridge = _Wave3FakeLocalBridge(
        isWindows: false,
        isAndroid: true,
        myId: '900000001',
      );
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'pw');

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.darkTheme,
          home: HomePage(
            overrideIsAndroid: true,
            accountStore: store,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // AnimatedSize group collapse/expand.
      expect(find.byType(AnimatedSize), findsAtLeastNWidgets(1));
      expect(find.text('主力开发机'), findsOneWidget);
      expect(find.text('离线笔记本'), findsOneWidget);

      await tester.tap(find.text('在线设备 1'));
      await tester.pumpAndSettle();
      expect(find.text('主力开发机'), findsNothing);

      await tester.tap(find.text('在线设备 1'));
      await tester.pumpAndSettle();
      expect(find.text('主力开发机'), findsOneWidget);

      // Filter action opens DeskLinkBottomSheet and switches to 仅看在线.
      await tester.tap(find.text('全部设备'));
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkBottomSheet), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.tap(find.text('仅看在线 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('仅看在线'), findsOneWidget);
      expect(find.text('主力开发机'), findsOneWidget);
      expect(find.text('离线笔记本'), findsNothing);

      // Tab switching preserves IndexedStack state across 远程协助 and 我的.
      await tester.tap(find.text('远程协助'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '987654321');
      await tester.pumpAndSettle();

      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      expect(find.text('alice'), findsOneWidget);
      expect(find.text('我的账号'), findsOneWidget);

      await tester.tap(find.text('我的设备'));
      await tester.pumpAndSettle();
      expect(find.text('仅看在线'), findsOneWidget);
      expect(find.text('离线笔记本'), findsNothing);

      await tester.tap(find.text('远程协助'));
      await tester.pumpAndSettle();
      final controllerText =
          tester.widget<TextField>(find.byType(TextField)).controller?.text ??
              '';
      expect(controllerText.replaceAll(RegExp(r'\s+'), ''), '987654321');

      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);

      await store.logout();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
