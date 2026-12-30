import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/android_device_detail_page.dart';
import 'package:flutter_hbb/desklink/android_home_panel.dart';
import 'package:flutter_hbb/desklink/android_profile_page.dart';
import 'package:flutter_hbb/desklink/android_remote_assist_page.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_glass.dart';
import 'package:flutter_hbb/desklink/desklink_settings_view.dart';
import 'package:flutter_hbb/desklink/desklink_tailscale.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desklink/desklink_wallpaper.dart';
import 'package:flutter_hbb/desklink/prompt_sender_sheet.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/mobile/pages/home_page.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart';
import 'package:flutter_hbb/mobile/pages/settings_page.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _FakeNetworkInterface extends Fake implements NetworkInterface {
  @override
  final String name;
  @override
  final List<InternetAddress> addresses;
  @override
  int get index => 1;

  _FakeNetworkInterface({
    required this.name,
    required this.addresses,
  });
}

class _RecordingTransport implements DeskLinkHttpTransport {
  final Future<DeskLinkHttpResponse> Function(DeskLinkHttpRequest req) handler;

  _RecordingTransport(this.handler);

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) =>
      handler(request);

  @override
  void close() {}
}

class _V5FakeBridge
    implements DeskLinkLocalBridge, DeskLinkPeerOptionBridge {
  @override
  bool isWindows;
  @override
  bool isAndroid;
  @override
  String platformName;

  String myId = '100200300';
  String uuid = 'uuid-v5-host-001';
  String hostname = 'V5-WIN-HOST';
  bool unattendedEnabled = true;

  Map<String, String> options = <String, String>{};
  final Map<String, String> localOptions = <String, String>{};
  List<String> favs = <String>[];
  final Map<String, Map<String, String>> peers =
      <String, Map<String, String>>{};
  String lastRemoteId = '';

  _V5FakeBridge({
    this.isWindows = true,
    this.isAndroid = false,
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
  Future<void> setPeerOption(String id, String key, String value) async {
    final entry = peers.putIfAbsent(id, () => <String, String>{});
    if (value.isEmpty) {
      entry.remove(key);
    } else {
      entry[key] = value;
    }
  }

  @override
  Future<void> forgetPassword(String id) async {}

  @override
  Future<void> removePeer(String id) async {
    peers.remove(id);
  }

  @override
  Future<String> getLastRemoteId() async => lastRemoteId;

  @override
  Future<void> clearRemoteId() async {
    lastRemoteId = '';
  }

  @override
  Future<String> getMyId() async => myId;

  @override
  Future<String> getUuid() async => uuid;

  @override
  Future<String> getHostname() async => hostname;

  @override
  Future<bool> isUnattendedEnabled() async => unattendedEnabled;
}

class _V5FakeBackend {
  final Map<String, DeskLinkDeviceInfo> devices =
      <String, DeskLinkDeviceInfo>{};
  final List<String> recordedHeartbeatTailscaleIps = <String>[];

  final Map<String, dynamic> serverConfigJson = <String, dynamic>{
    'id_server': '192.0.2.10',
    'relay_server': '',
    'key': base64Encode(List<int>.generate(32, (i) => (i * 3 + 11) & 0xff)),
    'api_server': '',
  };

  DeskLinkAccountClient createClient() {
    return DeskLinkAccountClient(
      baseUrl: 'https://auth.desklink.internal:18443',
      transport: _RecordingTransport(_handle),
    );
  }

  Future<DeskLinkHttpResponse> _handle(DeskLinkHttpRequest req) async {
    final path = req.uri.path;
    final body = (req.body != null && req.body!.trim().isNotEmpty)
        ? Map<String, dynamic>.from(jsonDecode(req.body!) as Map)
        : <String, dynamic>{};

    if (path == '/api/v1/auth/login' && req.method == 'POST') {
      return _json(200, {
        'access_token': 'tok_v5_alice',
        'user': {'id': 1, 'username': 'alice'},
        'server_config': serverConfigJson,
        'device_access_key': 'v5-shared-access-key',
      });
    }
    if (path == '/api/v1/bootstrap' && req.method == 'GET') {
      return _json(200, {
        'user': {'id': 1, 'username': 'alice'},
        'server_config': serverConfigJson,
        'devices': devices.values.map((d) => d.toJson()).toList(),
        'device_access_key': 'v5-shared-access-key',
      });
    }
    if (path == '/api/v1/devices/bind' && req.method == 'POST') {
      final peerId = (body['peer_id'] as String? ?? '').trim();
      final tsIp = (body['tailscale_ip'] as String? ?? '').trim();
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final info = DeskLinkDeviceInfo(
        peerId: peerId,
        hostname: (body['hostname'] as String? ?? 'V5-WIN-HOST').trim(),
        alias: (body['alias'] as String? ?? '').trim(),
        os: 'windows',
        online: true,
        lastSeenAt: now,
        unattendedEnabled: body['unattended_enabled'] == true,
        boundAt: now,
        tailscaleIp: tsIp,
      );
      devices[peerId] = info;
      return _json(200, {'ok': true, 'device': info.toJson()});
    }
    if (path == '/api/v1/devices/heartbeat' && req.method == 'POST') {
      final peerId = (body['peer_id'] as String? ?? '').trim();
      final tsIp = (body['tailscale_ip'] as String? ?? '').trim();
      recordedHeartbeatTailscaleIps.add(tsIp);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final prev = devices[peerId];
      final updated = (prev ??
              DeskLinkDeviceInfo(
                peerId: peerId,
                hostname: 'V5-WIN-HOST',
                alias: '',
                os: 'windows',
                online: true,
                lastSeenAt: now,
                unattendedEnabled: true,
                boundAt: now,
              ))
          .copyWith(online: true, lastSeenAt: now, tailscaleIp: tsIp);
      devices[peerId] = updated;
      return _json(200, {'ok': true, 'device': updated.toJson()});
    }
    if (path == '/api/v1/auth/logout' && req.method == 'POST') {
      return _json(200, {'ok': true});
    }
    if (path == '/api/v1/devices/offline' && req.method == 'POST') {
      return _json(200, {'ok': true});
    }
    return _json(404, {'error': 'NOT_FOUND', 'message': 'not found'});
  }

  DeskLinkHttpResponse _json(int status, Map<String, dynamic> payload) =>
      DeskLinkHttpResponse(
        statusCode: status,
        headers: const {HttpHeaders.contentTypeHeader: 'application/json'},
        body: jsonEncode(payload),
      );
}

class _V5SessionBinding extends Fake implements RustdeskImpl {
  final List<Map<String, dynamic>> mouseEvents = <Map<String, dynamic>>[];
  int sessionCloseCalls = 0;
  String viewStyle = kRemoteViewStyleAdaptive;
  String scrollStyle = kRemoteScrollStyleAuto;

  @override
  String translate({
    required String name,
    required String locale,
    dynamic hint,
  }) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  String mainGetOptionSync({required String key, dynamic hint}) => '';

  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) => '';

  @override
  String mainGetAppNameSync({dynamic hint}) => 'XX Link';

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
  Future<void> sessionToggleOption({
    required UuidValue sessionId,
    required String value,
    dynamic hint,
  }) async {}

  @override
  Future<void> sessionSendMouse({
    required UuidValue sessionId,
    required String msg,
    dynamic hint,
  }) async {
    mouseEvents.add(jsonDecode(msg) as Map<String, dynamic>);
  }

  @override
  Future<void> sessionClose({required UuidValue sessionId, dynamic hint}) async {
    sessionCloseCalls++;
  }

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
  Future<void> sessionSetSize({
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
  ui.Image? get image => _overrideImage;
}

class _TestFFI extends Fake implements FFI {
  @override
  final UuidValue sessionId = const Uuid().v4obj();

  @override
  String id = 'peer-v5-android';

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

Future<ui.Image> _makeTestImage(int width, int height) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFF0F172A),
  );
  return recorder.endRecording().toImage(width, height);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    isTest = true;
  });

  tearDown(() {
    isTest = false;
  });

  group('Android 11+ Tailscale VPN detection & CGNAT exclusion', () {
    test('excludes cellular/LAN CGNAT adapters and selects tun0/tailscale0', () {
      final carrierOnly = [
        _FakeNetworkInterface(
          name: 'rmnet_data0',
          addresses: [InternetAddress('100.64.12.34')],
        ),
        _FakeNetworkInterface(
          name: 'ccmni1',
          addresses: [InternetAddress('100.65.1.2')],
        ),
        _FakeNetworkInterface(
          name: 'pdp_ip0',
          addresses: [InternetAddress('100.66.2.3')],
        ),
        _FakeNetworkInterface(
          name: 'wlan0',
          addresses: [InternetAddress('100.67.3.4')],
        ),
        _FakeNetworkInterface(
          name: 'eth0',
          addresses: [InternetAddress('100.68.4.5')],
        ),
        _FakeNetworkInterface(
          name: 'wwan0',
          addresses: [InternetAddress('100.69.5.6')],
        ),
        _FakeNetworkInterface(
          name: 'Ethernet 2',
          addresses: [InternetAddress('100.70.6.7')],
        ),
        _FakeNetworkInterface(
          name: 'Wi-Fi',
          addresses: [InternetAddress('100.71.7.8')],
        ),
      ];
      expect(selectPreferredDeskLinkTailscaleIpv4(carrierOnly), '');

      final withTun = [
        ...carrierOnly,
        _FakeNetworkInterface(
          name: 'tun0',
          addresses: [InternetAddress('100.88.9.10')],
        ),
      ];
      expect(selectPreferredDeskLinkTailscaleIpv4(withTun), '100.88.9.10');

      final withTailscale = [
        ...withTun,
        _FakeNetworkInterface(
          name: 'tailscale0',
          addresses: [InternetAddress('100.100.20.30')],
        ),
      ];
      expect(
        selectPreferredDeskLinkTailscaleIpv4(withTailscale),
        '100.100.20.30',
      );
    });

    test(
        'queries MethodChannel com.desklink.app/network first on Android and falls back safely',
        () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() =>
          messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, null));

      // 1) Native ConnectivityManager channel returns valid Tailscale IPv4.
      messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, (call) async {
        if (call.method == 'getTailscaleIpv4') {
          return '100.92.14.8';
        }
        return null;
      });
      final nativeDetector = DeskLinkTailscaleDetector(
        forceAndroidForTesting: true,
        listInterfacesOverride: () async => [
          _FakeNetworkInterface(
            name: 'tun0',
            addresses: [InternetAddress('100.77.1.1')],
          ),
        ],
      );
      expect(await nativeDetector.detectLocalIpv4(), '100.92.14.8');

      // 2) Channel throws MissingPluginException -> falls back to NetworkInterface list.
      messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, (call) async {
        throw MissingPluginException('not registered');
      });
      expect(await nativeDetector.detectLocalIpv4(), '100.77.1.1');

      // 3) Channel returns non-CGNAT IP -> rejected and falls back cleanly.
      messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, (call) async {
        return '192.168.1.50';
      });
      expect(await nativeDetector.detectLocalIpv4(), '100.77.1.1');
    });

    test(
        'refreshLocalTailscaleIp notifies on change, triggers bound Windows heartbeat, and updates preparePeerDirectRoute',
        () async {
      final backend = _V5FakeBackend();
      final bridge = _V5FakeBridge(isWindows: true, isAndroid: false);
      var currentTsIp = '';

      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        tailscaleDetector: DeskLinkTailscaleDetector(
          detectOverride: () async => currentTsIp,
        ),
      );
      addTearDown(store.dispose);

      await store.login(username: 'alice', password: 'alice-secret');
      await store.bindCurrentHost(alias: '主机');
      expect(store.isTailscaleReady, isFalse);

      var notifications = 0;
      store.addListener(() => notifications++);

      // No change -> no notification, no extra heartbeat.
      expect(await store.refreshLocalTailscaleIp(), '');
      expect(notifications, 0);
      expect(backend.recordedHeartbeatTailscaleIps, isEmpty);

      // VPN turns on -> notifies and triggers heartbeat with new IP.
      currentTsIp = '100.81.22.33';
      expect(await store.refreshLocalTailscaleIp(), '100.81.22.33');
      expect(store.isTailscaleReady, isTrue);
      expect(notifications, greaterThanOrEqualTo(1));
      expect(backend.recordedHeartbeatTailscaleIps, ['100.81.22.33']);

      // Fresh connect on Android when local IP starts empty refreshes on demand.
      final androidBridge = _V5FakeBridge(isWindows: false, isAndroid: true);
      var androidTsIp = '';
      final androidStore = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: androidBridge,
        tailscaleDetector: DeskLinkTailscaleDetector(
          detectOverride: () async => androidTsIp,
        ),
      );
      addTearDown(androidStore.dispose);
      await androidStore.login(username: 'alice', password: 'alice-secret');
      expect(androidStore.isTailscaleReady, isFalse);

      androidTsIp = '100.95.4.5';
      await androidStore.preparePeerDirectRoute(const DeskLinkDeviceInfo(
        peerId: '222333444',
        hostname: 'DEV-2K',
        alias: '',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
        tailscaleIp: '100.99.8.7',
      ));
      expect(androidStore.isTailscaleReady, isTrue);
      expect(
        androidBridge.peers['222333444']?[kDeskLinkTailscaleIpOption],
        '100.99.8.7',
      );
    });
  });

  group('CanvasModel 2K rotation auto-fit, SafeArea alignment & pan clamping',
      () {
    test(
        're-fits unzoomed 2K desktop on portrait -> landscape rotation and preserves manual user zoom',
        () async {
      final binding = _V5SessionBinding();
      platformFFI.setBindingForTesting(binding);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      final img = await _makeTestImage(2560, 1440);
      addTearDown(img.dispose);
      ffi.imageModel.setImageForTest(img);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 2560
        ..height = 1440);

      final canvas = ffi.canvasModel;
      canvas.debugIsAndroid = true;
      canvas.debugIsMobile = true;

      // 1) Initial layout while Activity is still portrait (412x915).
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(412, 915));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);
      final portraitScale = canvas.scale;
      expect(portraitScale, closeTo(412 / 2560, 1e-4));

      // 2) Auto-rotate to landscape (915x412) with NO manual zoom -> must re-fit cleanly!
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(915, 412));
      await canvas.updateViewStyle();
      final landscapeFitScale = canvas.scale;
      expect(landscapeFitScale, closeTo(412 / 1440, 1e-4));
      expect(landscapeFitScale, greaterThan(portraitScale * 1.5));

      // 3) User manually zooms to 1.25x -> rotating back to portrait preserves manual scale!
      canvas.update(0, 0, 1.25);
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(412, 915));
      await canvas.updateViewStyle();
      expect(canvas.scale, closeTo(1.25, 1e-6));
    });

    test('aligns Android CanvasModel.getSize() with SafeArea 4-edge insets', () {
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      final canvas = ffi.canvasModel;
      canvas.debugIsAndroid = true;
      canvas.debugIsMobile = true;
      canvas.debugMediaQueryData = const MediaQueryData(
        size: Size(915, 412),
        padding: EdgeInsets.fromLTRB(36, 10, 12, 16),
      );
      expect(canvas.getSize(), const Size(915 - 36 - 12, 412 - 10 - 16));
    });

    test('clamps panX and panY so 2K desktop cannot be pushed off-screen',
        () async {
      final binding = _V5SessionBinding();
      platformFFI.setBindingForTesting(binding);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      final img = await _makeTestImage(2560, 1440);
      addTearDown(img.dispose);
      ffi.imageModel.setImageForTest(img);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 2560
        ..height = 1440);

      final canvas = ffi.canvasModel;
      canvas.debugIsAndroid = true;
      canvas.debugIsMobile = true;
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(915, 412));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);

      // Zoomed in (1.0x -> 2560x1440 inside 915x412 viewport).
      canvas.update(-500, -300, 1.0);
      canvas.panX(5000);
      canvas.panY(5000);
      expect(canvas.x, closeTo(0.0, 1e-6));
      expect(canvas.y, closeTo(0.0, 1e-6));

      canvas.panX(-9999);
      canvas.panY(-9999);
      expect(canvas.x, closeTo(915 - 2560, 1e-6));
      expect(canvas.y, closeTo(412 - 1440, 1e-6));

      // Fitted letterbox (scaledWidth < viewport width) keeps desktop inside screen.
      canvas.reset();
      await canvas.updateViewStyle();
      final scaledW = 2560 * canvas.scale;
      expect(scaledW, lessThan(915));
      canvas.panX(-5000);
      expect(canvas.x, closeTo(0.0, 1e-6));
      canvas.panX(5000);
      expect(canvas.x, closeTo(915 - scaledW, 1e-6));
    });
  });

  group('FFI session generation guard & clipboard force-sync', () {
    test('stale FFI.close(expectedGeneration) does not close a newer session',
        () async {
      final binding = _V5SessionBinding();
      platformFFI.setBindingForTesting(binding);
      final ffi = FFI(const Uuid().v4obj());
      addTearDown(() {
        ffi.inputModel.disposeMoveCoalescer();
        ffi.inputModel.disposeRelativeMouseMode();
        ffi.inputModel.disposeSideButtonTracking();
      });

      final gen1 = ffi.advanceSessionGenerationForTesting();
      final gen2 = ffi.advanceSessionGenerationForTesting();
      expect(gen2, greaterThan(gen1));

      ffi.id = 'new-session-peer';
      ffi.closed = false;

      // Old session dispose attempting to close with gen1 must be a complete no-op.
      await ffi.close(expectedGeneration: gen1);
      expect(ffi.closed, isFalse);
      expect(ffi.id, 'new-session-peer');
      expect(binding.sessionCloseCalls, 0);

      // Closing with current gen2 tears down normally.
      await ffi.close(expectedGeneration: gen2);
      expect(ffi.closed, isTrue);
      expect(ffi.id, '');
      expect(binding.sessionCloseCalls, 1);
    });

    test(
        'forceSyncDeskLinkClipboard invokes com.desklink.app/network forceSyncClipboard and falls back on MissingPluginException',
        () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() =>
          messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, null));

      final recordedCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, (call) async {
        recordedCalls.add(call);
        if (call.method == 'forceSyncClipboard') {
          return true;
        }
        return null;
      });

      var fallbackWritten = '';
      var fallbackSynced = false;
      final ok = await forceSyncDeskLinkClipboard(
        text: '你好，中文提示词',
        isAndroidOverride: true,
        fallbackSetClipboard: (t) async => fallbackWritten = t,
        fallbackSyncClipboard: () async => fallbackSynced = true,
      );
      expect(ok, isTrue);
      expect(recordedCalls.single.method, 'forceSyncClipboard');
      expect(recordedCalls.single.arguments, {'text': '你好，中文提示词'});
      expect(fallbackWritten, '');
      expect(fallbackSynced, isFalse);

      // When native channel is absent, cleanly fall back to Clipboard.setData + sync.
      messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, (call) async {
        throw MissingPluginException('missing');
      });
      final fellBack = await forceSyncDeskLinkClipboard(
        text: '回退剪贴板内容',
        isAndroidOverride: true,
        fallbackSetClipboard: (t) async => fallbackWritten = t,
        fallbackSyncClipboard: () async => fallbackSynced = true,
      );
      expect(fellBack, isFalse);
      expect(fallbackWritten, '回退剪贴板内容');
      expect(fallbackSynced, isTrue);
    });
  });

  group('Modifier-click, sendAltTab cleanup & CodingToolbar V5 controls', () {
    test(
        'applies armed CodingModifierController to pointer clicks and consumes only one-shot modifiers',
        () async {
      final binding = _V5SessionBinding();
      platformFFI.setBindingForTesting(binding);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      final mods = CodingModifierController();
      addTearDown(mods.dispose);
      ffi.inputModel.codingModifierController = mods;

      // Arm Ctrl (one-shot) + Shift (locked), then perform Ctrl+Shift+Click.
      mods.tap(CodingModifier.ctrl);
      mods.doubleTap(CodingModifier.shift);

      await ffi.inputModel.tap(MouseButtons.left);

      expect(binding.mouseEvents, hasLength(2));
      expect(binding.mouseEvents[0]['type'], 'down');
      expect(binding.mouseEvents[0]['ctrl'], 'true');
      expect(binding.mouseEvents[0]['shift'], 'true');
      expect(binding.mouseEvents[1]['type'], 'up');
      expect(binding.mouseEvents[1]['ctrl'], 'true');
      expect(binding.mouseEvents[1]['shift'], 'true');

      // One-shot Ctrl consumed; locked Shift preserved.
      expect(mods.ctrlArmed, isFalse);
      expect(mods.isLocked(CodingModifier.shift), isTrue);

      // Unpaired mouse-up (e.g. end of pinch zoom) must NOT clear armed one-shot Ctrl.
      mods.tap(CodingModifier.ctrl);
      await ffi.inputModel.sendMouse('up', MouseButtons.left);
      expect(mods.ctrlArmed, isTrue);
    });

    test('sendAltTab clears sticky & upstream modifiers before sending Alt+Tab',
        () {
      final mods = CodingModifierController();
      addTearDown(mods.dispose);
      mods.doubleTap(CodingModifier.ctrl);
      mods.tap(CodingModifier.shift);
      var upstreamCleared = false;
      final events = <String>[];

      sendAltTab(
        ({
          required String name,
          required bool down,
          required bool press,
          required bool alt,
          required bool ctrl,
          required bool shift,
          required bool command,
        }) {
          events.add('$name:$down:$press:alt=$alt:ctrl=$ctrl:shift=$shift');
        },
        modifierController: mods,
        clearUpstreamModifiers: () => upstreamCleared = true,
      );

      expect(upstreamCleared, isTrue);
      expect(mods.hasArmedModifiers, isFalse);
      expect(events, [
        'VK_MENU:true:false:alt=true:ctrl=false:shift=false',
        'VK_TAB:false:true:alt=true:ctrl=false:shift=false',
        'VK_MENU:false:false:alt=false:ctrl=false:shift=false',
      ]);
    });

    testWidgets(
        'CodingToolbar exposes keyboard-hide chip, Enter/⌫ keys, and scroll up/down controls',
        (tester) async {
      final mods = CodingModifierController();
      addTearDown(mods.dispose);
      final sentKeys = <String>[];
      final scrollDeltas = <int>[];
      var hideKeyboardCalls = 0;

      Widget buildToolbar({required bool keyboardVisible}) {
        return MaterialApp(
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
                    }) {
                      sentKeys.add('$name:$down:$press:shift=$shift');
                    },
                    onOpenPromptComposer: () {},
                    onPaste: () async {},
                    onInterrupt: () {},
                    onSwitchWindow: () {},
                    onToggleMetrics: () {},
                    keyboardVisible: keyboardVisible,
                    onHideKeyboard:
                        keyboardVisible ? () => hideKeyboardCalls++ : null,
                    onScroll: (delta) => scrollDeltas.add(delta),
                  ),
                ),
              ],
            ),
          ),
        );
      }

      // Keyboard closed -> hide-keyboard chip absent.
      await tester.pumpWidget(buildToolbar(keyboardVisible: false));
      expect(find.byTooltip('收起键盘'), findsNothing);

      // Keyboard open -> hide-keyboard chip visible & fires callback.
      await tester.pumpWidget(buildToolbar(keyboardVisible: true));
      await tester.pump();
      expect(find.byTooltip('收起键盘'), findsOneWidget);
      await tester.tap(find.byTooltip('收起键盘'));
      await tester.pump();
      expect(hideKeyboardCalls, 1);

      // Scroll up/down controls dispatch positive / negative wheel deltas.
      await tester.ensureVisible(find.byTooltip('向上滚动'));
      await tester.tap(find.byTooltip('向上滚动'));
      await tester.ensureVisible(find.byTooltip('向下滚动'));
      await tester.tap(find.byTooltip('向下滚动'));
      await tester.pump();
      expect(scrollDeltas, [3, -3]);

      // Enter & ⌫ chips dispatch VK_RETURN & VK_BACK (honoring armed Shift).
      mods.tap(CodingModifier.shift);
      await tester.ensureVisible(find.text('Enter'));
      await tester.tap(find.text('Enter'));
      await tester.ensureVisible(find.text('⌫'));
      await tester.tap(find.text('⌫'));
      await tester.pump();
      expect(sentKeys, contains('VK_RETURN:false:true:shift=true'));
      expect(sentKeys, contains('VK_BACK:false:true:shift=false'));
    });

    testWidgets(
        'HomePage & AndroidHomePanel render Fig 1 pure #F4F6FA canvas without DeskLinkLiquidCanvas or password/Tailscale clutter',
        (tester) async {
      platformFFI.setBindingForTesting(_V5SessionBinding());
      tester.view.physicalSize = const Size(460, 1024);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final backend = _V5FakeBackend();
      backend.devices['444555666'] = const DeskLinkDeviceInfo(
        peerId: '444555666',
        hostname: 'NO-PW-PC',
        alias: '待设密主机',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: false,
        boundAt: 1765000000,
      );
      final bridge = _V5FakeBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'alice-secret');

      await tester.pumpWidget(
        MaterialApp(
          home: HomePage(
            overrideIsAndroid: true,
            accountStore: store,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(DeskLinkLiquidCanvas), findsNothing);
      expect(find.text('我的设备'), findsOneWidget);
      expect(find.text('远程协助'), findsOneWidget);
      expect(find.text('我的'), findsOneWidget);
      expect(find.text('可控设备'), findsOneWidget);
      expect(find.text('全部设备'), findsOneWidget);
      expect(find.text('待设密主机'), findsOneWidget);
      expect(find.text('未设固定密码'), findsNothing);
      expect(find.text('Tailscale P2P'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('Phase 2 Android touch ergonomics, craft, recall & zoom reset', () {
    testWidgets(
        'AndroidHomePanel & Fig 2 detail enforce >=44dp touch targets and remove neon status dot glow',
        (tester) async {
      tester.view.physicalSize = const Size(460, 1024);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final backend = _V5FakeBackend();
      backend.devices['100200300'] = const DeskLinkDeviceInfo(
        peerId: '100200300',
        hostname: 'DEV-ONLINE',
        alias: '主力开发机',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
      );
      backend.devices['900800700'] = const DeskLinkDeviceInfo(
        peerId: '900800700',
        hostname: 'DEV-OFFLINE',
        alias: '离线备用机',
        os: 'windows',
        online: false,
        lastSeenAt: 0,
        unattendedEnabled: true,
        boundAt: 1765000000,
      );
      final bridge = _V5FakeBridge(isWindows: false, isAndroid: true)
        ..myId = '111222333';
      final connected = <String>[];
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'alice-secret');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidHomePanel(
              accountStore: store,
              onConnectPeer: connected.add,
              overrideHbbsOnlineStates: const {
                '100200300': true,
                '900800700': false,
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Collapsible group headers + filter sheet work cleanly.
      expect(find.text('在线设备 1'), findsOneWidget);
      expect(find.text('离线设备 1'), findsOneWidget);
      await tester.tap(find.text('全部设备'));
      await tester.pumpAndSettle();
      expect(find.text('仅看在线 (1)'), findsOneWidget);
      await tester.tap(find.text('仅看在线 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('离线备用机'), findsNothing);
      await tester.tap(find.text('仅看在线'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部设备 (2)'));
      await tester.pumpAndSettle();
      expect(find.text('离线备用机'), findsOneWidget);

      tester.view.physicalSize = const Size(320, 720);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('搜索设备'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '900 800');
      await tester.pumpAndSettle();
      expect(find.text('主力开发机'), findsNothing);
      expect(find.text('离线备用机'), findsOneWidget);
      expect(find.byTooltip('连接 离线备用机'), findsNothing);
      await tester.enterText(find.byType(TextField), '不存在的主机');
      await tester.pumpAndSettle();
      expect(find.text('没有找到匹配的设备'), findsOneWidget);
      await tester.tap(find.text('清空搜索'));
      await tester.pumpAndSettle();
      expect(find.text('离线备用机'), findsOneWidget);
      await tester.tap(find.byTooltip('连接 主力开发机'));
      await tester.pumpAndSettle();
      expect(connected, ['100200300']);
      expect(find.byType(AndroidDeviceDetailPage), findsNothing);
      await tester.tap(find.byTooltip('关闭搜索'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(tester.takeException(), isNull);
      tester.view.physicalSize = const Size(460, 1024);
      await tester.pumpAndSettle();

      // Horizontal device cards meet >=44dp touch height.
      for (final name in ['主力开发机', '离线备用机']) {
        final cardSize = tester.getSize(
          find.ancestor(of: find.text(name), matching: find.byType(InkWell)).first,
        );
        expect(cardSize.height, greaterThanOrEqualTo(44.0));
      }

      // Calm status dot: zero neon BoxShadow glow behind 6dp circular status dot.
      final dotContainers = tester.widgetList<Container>(find.byType(Container));
      final statusDots = dotContainers.where((c) {
        final dec = c.decoration;
        return dec is BoxDecoration &&
            dec.shape == BoxShape.circle &&
            c.constraints?.maxWidth == 6 &&
            c.constraints?.maxHeight == 6;
      }).toList();
      expect(statusDots, isNotEmpty);
      for (final dot in statusDots) {
        final dec = dot.decoration as BoxDecoration;
        expect(dec.boxShadow, isNull);
      }

      // Tap offline device -> Fig 2 detail -> tap 进入桌面 -> inline confirm banner >=44dp close icon.
      await tester.tap(find.text('离线备用机'));
      await tester.pumpAndSettle();
      expect(find.byType(AndroidDeviceDetailPage), findsOneWidget);
      expect(find.text('离线'), findsOneWidget);

      await tester.tap(find.text('进入桌面'));
      await tester.pumpAndSettle();
      expect(find.text('仍尝试连接'), findsOneWidget);
      expect(find.byTooltip('关闭提示'), findsOneWidget);
      final closeBtnFinder = find.ancestor(
        of: find.byTooltip('关闭提示'),
        matching: find.byType(IconButton),
      );
      final closeSize = tester.getSize(closeBtnFinder);
      expect(closeSize.width, greaterThanOrEqualTo(44.0));
      expect(closeSize.height, greaterThanOrEqualTo(44.0));
    });

    testWidgets(
        'CodingToolbar enforces >=44dp hit targets, >=8dp ^C guard gap, and 1-tap 重置缩放',
        (tester) async {
      final mods = CodingModifierController();
      addTearDown(mods.dispose);
      var resetZoomCalls = 0;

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
                    onOpenPromptComposer: () {},
                    onPaste: () async {},
                    onInterrupt: () {},
                    onSwitchWindow: () {},
                    onToggleMetrics: () {},
                    keyboardVisible: true,
                    onHideKeyboard: () {},
                    isZoomed: true,
                    onResetZoom: () => resetZoomCalls++,
                    onScroll: (_) {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Rect inkWellRectForLabel(String label) {
        final finder = find.ancestor(
          of: find.text(label),
          matching: find.byType(InkWell),
        );
        return tester.getRect(finder.first);
      }

      // Verify >=44dp height and width on core action, icon, scroll, and key targets.
      for (final label in ['重置缩放', '发送文本', '粘贴', '^C 中断', '切窗', '2K/状态', 'Esc', 'Ctrl']) {
        await tester.ensureVisible(find.text(label));
        final rect = inkWellRectForLabel(label);
        expect(rect.width, greaterThanOrEqualTo(44.0), reason: '$label width');
        expect(rect.height, greaterThanOrEqualTo(44.0), reason: '$label height');
      }
      for (final tip in ['收起快捷栏', '收起键盘', '向上滚动', '向下滚动']) {
        await tester.ensureVisible(find.byTooltip(tip));
        final size = tester.getSize(find.byTooltip(tip));
        expect(size.width, greaterThanOrEqualTo(44.0), reason: '$tip width');
        expect(size.height, greaterThanOrEqualTo(44.0), reason: '$tip height');
      }

      // Anti-misclick guard: >=8dp separation on both sides of ^C 中断.
      await tester.ensureVisible(find.text('粘贴'));
      await tester.ensureVisible(find.text('^C 中断'));
      final pasteRect = inkWellRectForLabel('粘贴');
      final interruptRect = inkWellRectForLabel('^C 中断');
      final switchRect = inkWellRectForLabel('切窗');
      expect(interruptRect.left - pasteRect.right, greaterThanOrEqualTo(8.0));
      expect(switchRect.left - interruptRect.right, greaterThanOrEqualTo(8.0));

      // 1-tap 重置缩放 callback fires.
      await tester.ensureVisible(find.text('重置缩放'));
      await tester.tap(find.text('重置缩放'));
      await tester.pump();
      expect(resetZoomCalls, 1);

      // Collapsed chip also meets >=44dp touch ergonomics.
      await tester.ensureVisible(find.byTooltip('收起快捷栏'));
      await tester.tap(find.byTooltip('收起快捷栏'));
      await tester.pumpAndSettle();
      final chipTouch = tester.getSize(
        find.ancestor(
          of: find.text('快捷栏'),
          matching: find.byType(GestureDetector),
        ).first,
      );
      expect(chipTouch.width, greaterThanOrEqualTo(44.0));
      expect(chipTouch.height, greaterThanOrEqualTo(44.0));
    });

    testWidgets(
        'PromptSenderSheet enforces >=44dp buttons and recalls previous prompt via 重发上次',
        (tester) async {
      String? syncedText;
      String? savedPrompt;
      final keys = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PromptSenderSheet(
              writeAndSyncClipboard: (text) async => syncedText = text,
              dispatchKey: ({
                required String name,
                required bool down,
                required bool press,
                required bool alt,
                required bool ctrl,
                required bool shift,
                required bool command,
              }) {
                keys.add(name);
              },
              lastSentPrompt: '请修复构建告警\n  保留缩进',
              onPromptSent: (text) => savedPrompt = text,
              pasteDelay: Duration.zero,
              enterDelay: Duration.zero,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Check >=44dp targets on header & action buttons.
      final recallSize = tester.getSize(
        find.ancestor(of: find.text('重发上次'), matching: find.byType(InkWell)),
      );
      expect(recallSize.width, greaterThanOrEqualTo(44.0));
      expect(recallSize.height, greaterThanOrEqualTo(44.0));

      final clearSize = tester.getSize(
        find.ancestor(of: find.text('清空'), matching: find.byType(TextButton)),
      );
      expect(clearSize.width, greaterThanOrEqualTo(44.0));
      expect(clearSize.height, greaterThanOrEqualTo(44.0));

      final closeSize = tester.getSize(
        find.ancestor(
          of: find.byTooltip('关闭'),
          matching: find.byType(IconButton),
        ),
      );
      expect(closeSize.width, greaterThanOrEqualTo(44.0));
      expect(closeSize.height, greaterThanOrEqualTo(44.0));

      final copyBtnSize = tester.getSize(find.ancestor(
        of: find.text('仅写入电脑剪贴板'),
        matching: find.byWidgetPredicate((w) => w is OutlinedButton),
      ));
      expect(copyBtnSize.height, greaterThanOrEqualTo(44.0));

      final sendBtnSize = tester.getSize(find.ancestor(
        of: find.text('发送到远端光标处（粘贴）'),
        matching: find.byWidgetPredicate((w) => w is ElevatedButton),
      ));
      expect(sendBtnSize.height, greaterThanOrEqualTo(44.0));

      // Tap 重发上次 -> recalls lastSentPrompt verbatim into TextField.
      await tester.tap(find.text('重发上次'));
      await tester.pump();
      final textField = tester.widget<TextField>(find.byType(TextField));
      expect(textField.controller?.text, '请修复构建告警\n  保留缩进');

      // Send -> pastes via Ctrl+V and notifies onPromptSent.
      await tester.tap(find.text('发送到远端光标处（粘贴）'));
      await tester.pumpAndSettle();
      expect(syncedText, '请修复构建告警\n  保留缩进');
      expect(savedPrompt, '请修复构建告警\n  保留缩进');
      expect(keys, ['VK_CONTROL', 'VK_V', 'VK_CONTROL']);
    });

    test(
        'isCanvasZoomedOrPanned & resetCanvasViewportToFit snap back to full 2K view',
        () async {
      final binding = _V5SessionBinding();
      platformFFI.setBindingForTesting(binding);
      final ffi = _TestFFI();
      addTearDown(ffi.cleanup);

      final img = await _makeTestImage(2560, 1440);
      addTearDown(img.dispose);
      ffi.imageModel.setImageForTest(img);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 2560
        ..height = 1440);

      final canvas = ffi.canvasModel;
      canvas.debugIsAndroid = true;
      canvas.debugIsMobile = true;
      canvas.debugMediaQueryData = const MediaQueryData(size: Size(915, 412));
      await ffi.ffiModel.updateCurDisplay(ffi.sessionId);

      // Clean fit state -> not zoomed/panned.
      final fitScale = computeCanvasFitScale(canvas);
      expect(fitScale, closeTo(412 / 1440, 1e-4));
      expect(isCanvasZoomedOrPanned(canvas), isFalse);

      // Pinch zoom -> detected as zoomed; 1-tap reset restores full 2K fit.
      canvas.updateScale(2.0, const Offset(450, 200));
      expect(isCanvasZoomedOrPanned(canvas), isTrue);
      expect(canvas.scale, greaterThan(fitScale * 1.5));

      resetCanvasViewportToFit(canvas);
      expect(canvas.scale, closeTo(fitScale, 1e-4));
      expect(canvas.isMobileCanvasChanged, isFalse);
      expect(isCanvasZoomedOrPanned(canvas), isFalse);

      // Pan in letterbox fit -> detected as panned; reset restores centered fit.
      canvas.panX(80);
      expect(isCanvasZoomedOrPanned(canvas), isTrue);
      resetCanvasViewportToFit(canvas);
      expect(isCanvasZoomedOrPanned(canvas), isFalse);
    });

    testWidgets(
        'computeAnchoredMenuPosition anchors to button bounds and formatAndroidConnectionLabel localizes Tailscale',
        (tester) async {
      final anchorKey = GlobalKey();
      RelativeRect? computed;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  right: 20,
                  bottom: 10,
                  child: Builder(
                    builder: (ctx) => SizedBox(
                      key: anchorKey,
                      width: 48,
                      height: 48,
                      child: ElevatedButton(
                        onPressed: () {
                          computed = computeAnchoredMenuPosition(ctx, anchorKey);
                        },
                        child: const Icon(Icons.more_vert),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(anchorKey));
      await tester.pump();
      expect(computed, isNotNull);
      // Button is anchored at right: 20, bottom: 10 (not hardcoded x=120).
      expect(computed!.right, closeTo(20.0, 1.0));
      expect(computed!.bottom, closeTo(10.0, 1.0));
      expect(computed!.left, greaterThan(500.0));

      expect(
        formatAndroidConnectionLabel(
          secure: false,
          direct: true,
          streamType: 'Tailscale',
        ),
        '隐私安全状态良好 · Tailscale 直连',
      );
      expect(
        formatAndroidConnectionLabel(
          secure: true,
          direct: true,
          streamType: 'TCP',
        ),
        '已加密 · 点对点直连',
      );
      expect(
        formatAndroidConnectionLabel(
          secure: true,
          direct: false,
          streamType: 'Relay',
        ),
        '已加密 · 中继转发',
      );
    });

    testWidgets(
        'Android Settings scroll padding clears floating glass dock with zero clipped edge',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(412, 915),
              padding: EdgeInsets.only(top: 32, bottom: 78),
            ),
            child: const Scaffold(
              body: SafeArea(
                bottom: false,
                child: DeskLinkSettingsView(
                  isAndroidPureController: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scroll = tester.widget<SingleChildScrollView>(
        find.byType(SingleChildScrollView).first,
      );
      final padding = scroll.padding as EdgeInsets;
      expect(padding.bottom, greaterThanOrEqualTo(78.0 + 24.0));
      expect(tester.takeException(), isNull);
    });
  });

  group('Android UU Fig 2, Fig 4 & Fig 5 coverage', () {
    testWidgets(
        'Fig 2 AndroidDeviceDetailPage wires actions, rename/unbind, and 快速启动 presets',
        (tester) async {
      tester.view.physicalSize = const Size(460, 1024);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const device = DeskLinkDeviceInfo(
        peerId: '111222333',
        hostname: 'DEV-PC',
        alias: '主力开发机',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
      );
      final calls = <String>[];
      String? renamedAlias;
      var refreshed = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: AndroidDeviceDetailPage(
            device: device,
            onConnectDevice: (
              context,
              target, {
              bool isFileTransfer = false,
              bool isTerminal = false,
              bool viewOnly = false,
              bool forceWhenOffline = false,
            }) async {
              calls.add('ft=$isFileTransfer:term=$isTerminal:vo=$viewOnly');
            },
            onRefreshStatus: () async => refreshed++,
            onRenameDevice: (_, alias) async => renamedAlias = alias,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('在线'), findsOneWidget);
      expect(find.text('主力开发机'), findsOneWidget);
      expect(find.text('进入桌面'), findsOneWidget);
      expect(find.text('限免'), findsNothing);
      expect(find.text('快速启动'), findsOneWidget);

      await tester.tap(find.text('文件传输'));
      await tester.tap(find.text('观看模式'));
      await tester.tap(find.text('终端'));
      await tester.pumpAndSettle();
      expect(calls, [
        'ft=true:term=false:vo=false',
        'ft=false:term=false:vo=true',
        'ft=false:term=true:vo=false',
      ]);

      // 更多 sheet -> 刷新状态 & 重命名设备
      await tester.tap(find.text('更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('刷新状态'));
      await tester.pumpAndSettle();
      expect(refreshed, 1);

      await tester.tap(find.byTooltip('设备操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名设备'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '工作站二号');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(renamedAlias, '工作站二号');

      // 快速启动 -> 添加应用 -> 远程终端 -> launch
      await tester.tap(find.text('添加应用'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('远程终端'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('远程终端'));
      await tester.pumpAndSettle();
      expect(calls.last, 'ft=false:term=true:vo=false');
    });

    testWidgets(
        'UuDesktopPreview, AndroidHomePanel, and AndroidDeviceDetailPage render real wallpaper Image when wallpaperB64 is present and fall back when empty',
        (tester) async {
      tester.view.physicalSize = const Size(460, 1024);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Valid 1x1 PNG encoded cleanly for in-memory wallpaper rendering.
      const validWallpaperB64 =
          'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEklEQVR42mP8z8AARAwMjHAAABcBAfw38+gIAAAAAElFTkSuQmCC';

      // 1) Direct UuDesktopPreview: non-empty renders Image, empty falls back to CustomPaint.
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                SizedBox(
                  width: 140,
                  height: 90,
                  child: UuDesktopPreview(
                    online: true,
                    wallpaperB64: validWallpaperB64,
                  ),
                ),
                SizedBox(
                  width: 140,
                  height: 90,
                  child: UuDesktopPreview(
                    online: true,
                    wallpaperB64: '',
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(DeskLinkWallpaperBackdrop), findsNWidgets(2));
      expect(find.byType(Image), findsOneWidget);

      // 2) AndroidHomePanel (Fig 1) & AndroidDeviceDetailPage (Fig 2) pass device.wallpaperB64.
      final backend = _V5FakeBackend();
      backend.devices['100200300'] = const DeskLinkDeviceInfo(
        peerId: '100200300',
        hostname: 'DEV-WALLPAPER',
        alias: '带壁纸主力机',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
        wallpaperB64: validWallpaperB64,
      );
      backend.devices['200300400'] = const DeskLinkDeviceInfo(
        peerId: '200300400',
        hostname: 'DEV-FALLBACK',
        alias: '无壁纸电脑',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
        wallpaperB64: '',
      );
      final bridge = _V5FakeBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'alice-secret');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidHomePanel(
              accountStore: store,
              overrideHbbsOnlineStates: const {
                '100200300': true,
                '200300400': true,
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Only the device with wallpaperB64 renders an Image in Fig 1; the other uses fallback.
      expect(find.byType(Image), findsOneWidget);

      await tester.tap(find.text('带壁纸主力机'));
      await tester.pumpAndSettle();
      expect(find.byType(AndroidDeviceDetailPage), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets(
        'Fig 4 AndroidRemoteAssistPage connects own peer passwordlessly, drops password for foreign peer, and opens 最近连接/收藏设备',
        (tester) async {
      platformFFI.setBindingForTesting(_V5SessionBinding());
      tester.view.physicalSize = const Size(460, 1024);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final backend = _V5FakeBackend();
      backend.devices['555666777'] = const DeskLinkDeviceInfo(
        peerId: '555666777',
        hostname: 'OWN-WIN',
        alias: '我的主力机',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
      );
      final bridge = _V5FakeBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'pw');

      final recorded = <({
        String id,
        String? password,
        bool? isSharedPassword,
      })>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidRemoteAssistPage(
              accountStore: store,
              loadRecentPeersOverride: () async => [
                Peer(
                  id: '999000111',
                  hash: '',
                  password: '',
                  username: 'bob',
                  hostname: 'BOB-LAPTOP',
                  platform: 'Windows',
                  alias: '伙伴电脑',
                  tags: const [],
                  forceAlwaysRelay: false,
                  rdpPort: '',
                  rdpUsername: '',
                  loginName: '',
                  device_group_name: '',
                  note: '',
                ),
              ],
              loadFavoritePeersOverride: () async => [
                Peer(
                  id: '555666777',
                  hash: '',
                  password: '',
                  username: 'alice',
                  hostname: 'OWN-WIN',
                  platform: 'Windows',
                  alias: '我的主力机',
                  tags: const [],
                  forceAlwaysRelay: false,
                  rdpPort: '',
                  rdpUsername: '',
                  loginName: '',
                  device_group_name: '',
                  note: '',
                ),
              ],
              connectDispatcher: (
                context,
                peerId, {
                password,
                isSharedPassword,
                displayName,
              }) {
                recorded.add((
                  id: peerId,
                  password: password,
                  isSharedPassword: isSharedPassword,
                ));
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('远程协助'), findsOneWidget);
      expect(find.text('远控伙伴设备'), findsOneWidget);
      expect(find.text('伙伴的设备ID'), findsOneWidget);
      expect(
        tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull,
      );

      // Own bound device -> receives password + isSharedPassword: true.
      await tester.enterText(find.byType(TextField), '555666777');
      await tester.pump();
      await tester.tap(find.text('开始远控'));
      await tester.pumpAndSettle();
      expect(recorded.last.id, '555666777');
      expect(recorded.last.password, isNotEmpty);
      expect(recorded.last.isSharedPassword, isTrue);

      // 最近连接 sheet -> foreign peer -> password is null.
      await tester.tap(find.text('最近连接'));
      await tester.pumpAndSettle();
      expect(find.text('伙伴电脑'), findsOneWidget);
      await tester.tap(find.text('远控'));
      await tester.pumpAndSettle();
      expect(recorded.last.id, '999000111');
      expect(recorded.last.password, isNull);
      expect(recorded.last.isSharedPassword, isNull);

      // 收藏设备 sheet renders saved peer.
      await tester.tap(find.text('收藏设备'));
      await tester.pumpAndSettle();
      expect(find.text('我的主力机'), findsOneWidget);
    });

    testWidgets(
        'Fig 5 AndroidProfilePage & SettingsPage render clean profile, modals, and pure controller settings route',
        (tester) async {
      platformFFI.setBindingForTesting(_V5SessionBinding());
      tester.view.physicalSize = const Size(460, 1024);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final backend = _V5FakeBackend();
      final bridge = _V5FakeBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'pw');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidProfilePage(
              accountStore: store,
              resolveReceivedFilesDirOverride: () async => '/sdcard/Download',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('alice'), findsOneWidget);
      expect(find.text('我的账号'), findsOneWidget);
      expect(find.textContaining('VIP'), findsNothing);
      expect(find.textContaining('开通会员'), findsNothing);

      // 已接收文件 sheet
      await tester.tap(find.text('已接收文件'));
      await tester.pumpAndSettle();
      expect(find.text('/sdcard/Download'), findsOneWidget);
      Navigator.of(tester.element(find.text('/sdcard/Download'))).pop();
      await tester.pumpAndSettle();

      // 关于 XX Link dialog
      await tester.tap(find.text('关于 ${DeskLinkLabels.appDisplayName}'));
      await tester.pumpAndSettle();
      expect(find.text('${DeskLinkLabels.appDisplayName} © 2026'), findsOneWidget);
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();

      // 设置 -> pushes AndroidSettingsRoutePage (< 设置 + DeskLinkSettingsView)
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(find.byType(AndroidSettingsRoutePage), findsOneWidget);
      expect(find.byType(DeskLinkSettingsView), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // 账号与免密状态 sheet -> logout confirmation
      await tester.tap(find.text('账号与免密状态'));
      await tester.pumpAndSettle();
      expect(find.text('当前账号'), findsOneWidget);
      await tester.tap(find.text(DeskLinkLabels.logoutButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text(DeskLinkLabels.logoutButton).last);
      await tester.pumpAndSettle();
      expect(store.isAuthenticated, isFalse);
      expect(find.text('未登录'), findsOneWidget);

      // SettingsPage Android branch renders cleanly without DeskLinkLiquidCanvas
      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPage(
            overrideIsAndroid: true,
            accountStore: store,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkLiquidCanvas), findsNothing);
      expect(find.byType(DeskLinkSettingsView), findsOneWidget);
    });

    testWidgets(
        'AndroidDeviceDetailPage syncs fallbackDevice and quickPresets on didUpdateWidget, and dark mode Settings switch enforces >=48x40 touch target',
        (tester) async {
      platformFFI.setBindingForTesting(_V5SessionBinding());
      tester.view.physicalSize = const Size(460, 1024);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final backend = _V5FakeBackend();
      final bridge = _V5FakeBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'pw');
      await store.writeQuickLaunchPresetsRaw('111222333', '["desktop"]');
      await store.writeQuickLaunchPresetsRaw('444555666', '["terminal"]');

      const devA = DeskLinkDeviceInfo(
        peerId: '111222333',
        hostname: 'HOST-A',
        alias: '机器甲',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
      );
      const devB = DeskLinkDeviceInfo(
        peerId: '444555666',
        hostname: 'HOST-B',
        alias: '机器乙',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
      );

      final deviceNotifier = ValueNotifier<DeskLinkDeviceInfo>(devA);
      addTearDown(deviceNotifier.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder<DeskLinkDeviceInfo>(
            valueListenable: deviceNotifier,
            builder: (_, d, __) => AndroidDeviceDetailPage(
              device: d,
              accountStore: store,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('机器甲'), findsOneWidget);
      expect(find.text('桌面直连'), findsOneWidget);
      expect(find.text('远程终端'), findsNothing);

      deviceNotifier.value = devB;
      await tester.pumpAndSettle();
      expect(find.text('机器乙'), findsOneWidget);
      expect(find.text('远程终端'), findsOneWidget);
      expect(find.text('桌面直连'), findsNothing);

      // Dark mode Settings: switch hit area >= 48x40 and segmented bar renders cleanly.
      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.darkTheme,
          home: const Scaffold(
            body: DeskLinkSettingsView(isAndroidPureController: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final switchBox = tester.getSize(
        find.ancestor(
          of: find.byWidgetPredicate(
            (w) =>
                w is AnimatedContainer &&
                w.constraints?.minWidth == 44.0,
          ),
          matching: find.byType(GestureDetector),
        ).first,
      );
      expect(switchBox.width, greaterThanOrEqualTo(48.0));
      expect(switchBox.height, greaterThanOrEqualTo(40.0));
      expect(tester.takeException(), isNull);
    });
  });
}
