import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_desktop_home.dart';
import 'package:flutter_hbb/desklink/desklink_outgoing_session_tracker.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _NoopTransport implements DeskLinkHttpTransport {
  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) async {
    final path = request.uri.path;
    if (path == '/api/v1/auth/login') {
      return const DeskLinkHttpResponse(
        statusCode: 200,
        body:
            '{"access_token":"tok","user":{"id":1,"username":"alice"},"server_config":{"id_server":"192.0.2.10","relay_server":"192.0.2.10","key":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=","api_server":""}}',
      );
    }
    if (path == '/api/v1/bootstrap') {
      return const DeskLinkHttpResponse(
        statusCode: 200,
        body:
            '{"user":{"id":1,"username":"alice"},"server_config":{"id_server":"192.0.2.10","relay_server":"192.0.2.10","key":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=","api_server":""},"devices":[{"peer_id":"200000002","hostname":"TARGET-PC","alias":"工作台","os":"windows","online":true,"last_seen_at":1700000000,"unattended_enabled":true,"bound_at":1700000000}]}',
      );
    }
    return const DeskLinkHttpResponse(statusCode: 200, body: '{}');
  }

  @override
  void close() {}
}

class _FakeBridge implements DeskLinkLocalBridge {
  final Map<String, String> _local = <String, String>{};
  String _options = '{}';

  @override
  bool get isWindows => true;
  @override
  bool get isAndroid => false;
  @override
  String get platformName => 'windows';
  @override
  Future<String> getOptionsJson() async => _options;
  @override
  Future<void> setOptionsJson(String json) async => _options = json;
  @override
  String getLocalOption(String key) => _local[key] ?? '';
  @override
  Future<void> setLocalOption(String key, String value) async {
    if (value.isEmpty) {
      _local.remove(key);
    } else {
      _local[key] = value;
    }
  }

  @override
  Future<List<String>> getFav() async => const <String>[];
  @override
  Future<void> storeFav(List<String> favs) async {}
  @override
  Future<void> loadFavPeers() async {}
  @override
  Future<void> loadRecentPeers() async {}
  @override
  Future<String> loadRecentPeersJson() async => '[]';
  @override
  Future<String> getPeerOption(String id, String key) async => '';
  @override
  Future<void> setPeerAlias(String id, String alias) async {}
  @override
  Future<void> forgetPassword(String id) async {}
  @override
  Future<void> removePeer(String id) async {}
  @override
  Future<String> getLastRemoteId() async => '';
  @override
  Future<void> clearRemoteId() async {}
  @override
  Future<String> getMyId() async => '100000001';
  @override
  Future<String> getUuid() async => 'uuid-100';
  @override
  Future<String> getHostname() async => 'LOCAL-PC';
  @override
  Future<bool> isUnattendedEnabled() async => true;
}

class _FakeFFI extends Fake implements FFI {}

class _TestBinding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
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
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  bool isOutgoingOnly({dynamic hint}) => false;

  @override
  Future<bool> mainIsUsingPublicServer({dynamic hint}) async => false;

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) => '';

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';

  @override
  String mainGetOptionSync({required String key, dynamic hint}) => '';

  @override
  Future<String> mainGetOption({required String key, dynamic hint}) async => '';

  @override
  Future<String> mainGetTemporaryPassword({dynamic hint}) async => '';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    isTest = true;
    platformFFI.setBindingForTesting(_TestBinding());
  });

  tearDown(() {
    isTest = false;
  });

  testWidgets('Desktop 观看模式 button launches remote session with viewOnly: true',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = DeskLinkAccountStore(
      client: DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _NoopTransport(),
      ),
      sessionCodec: const FallbackSecureSessionCodec(),
      bridge: _FakeBridge(),
      heartbeatInterval: const Duration(hours: 1),
    );
    addTearDown(store.dispose);
    await store.login(username: 'alice', password: 'pw');

    final tracker = DeskLinkOutgoingSessionTracker();
    addTearDown(tracker.dispose);

    final calls = <({String peerId, bool viewOnly})>[];
    final serverModel = ServerModel(WeakReference<FFI>(_FakeFFI()));
    addTearDown(serverModel.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DeskLinkDesktopHome(
            accountStore: store,
            serverModel: serverModel,
            sessionTracker: tracker,
            overrideHbbsOnlineStates: const {'200000002': true},
            overrideServiceStopped: false,
            overrideVideoConnCount: 0,
            overridePermanentPasswordSet: true,
            overrideInstalled: false,
            overrideInstalledLowerVersion: false,
            onStartRemoteWithOptions: (device, {bool viewOnly = false}) {
              calls.add((peerId: device.peerId, viewOnly: viewOnly));
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('观看模式'), findsOneWidget);
    await tester.tap(find.text('观看模式'));
    await tester.pump();

    expect(calls, hasLength(1));
    expect(calls.single.peerId, '200000002');
    expect(calls.single.viewOnly, isTrue);
  });

  test('ServerModel hides CM window by default and shows only for attention clients',
      () async {
    final model = ServerModel(WeakReference<FFI>(_FakeFFI()));
    addTearDown(model.dispose);

    expect(model.hideCm, isTrue);
    expect(model.shouldHideCmWindow, isTrue);

    await model.updatePasswordModel();
    expect(model.hideCm, isTrue);
    expect(model.shouldHideCmWindow, isTrue);

    final authed = Client(1, true, false, false, 'A', '111', true, true, true);
    model.clients.add(authed);
    expect(model.shouldHideCmWindow, isTrue);

    final unauthed =
        Client(2, false, false, false, 'B', '222', false, false, false);
    model.clients.add(unauthed);
    expect(model.shouldHideCmWindow, isFalse);

    unauthed.authorized = true;
    expect(model.shouldHideCmWindow, isTrue);

    authed.inVoiceCall = true;
    expect(model.shouldHideCmWindow, isFalse);

    authed.inVoiceCall = false;
    expect(model.shouldHideCmWindow, isTrue);

    authed.incomingVoiceCall = true;
    expect(model.shouldHideCmWindow, isFalse);

    authed.incomingVoiceCall = false;
    expect(model.shouldHideCmWindow, isTrue);

    authed.inVoiceCall = true;
    authed.disconnected = true;
    expect(model.shouldHideCmWindow, isTrue);
  });
}
