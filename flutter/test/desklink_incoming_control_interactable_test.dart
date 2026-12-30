import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_desktop_home.dart';
import 'package:flutter_hbb/desklink/desklink_outgoing_session_tracker.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

class _IncomingBlockBinding extends Fake implements RustdeskImpl {
  int mouseTimeOffsetMs = 0;
  String incomingClientsJson = '[]';

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetAppNameSync({dynamic hint}) => 'DeskLink';

  @override
  bool mainIsInstalled({dynamic hint}) => true;

  @override
  bool mainIsInstalledLowerVersion({dynamic hint}) => false;

  @override
  bool isDisableInstallation({dynamic hint}) => false;

  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  bool isOutgoingOnly({dynamic hint}) => false;

  @override
  String mainGetEnv({required String key, dynamic hint}) => '';

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';

  @override
  String mainGetOptionSync({required String key, dynamic hint}) => '';

  @override
  Future<String> mainGetOption({required String key, dynamic hint}) async => '';

  @override
  Future<String> mainGetCommon({required String key, dynamic hint}) async {
    if (key == 'incoming-clients') return incomingClientsJson;
    if (key == 'permanent-password-set') return 'true';
    return 'false';
  }

  @override
  Future<void> mainCheckMouseTime({dynamic hint}) async {}

  @override
  Future<double> mainGetMouseTime({dynamic hint}) async =>
      (DateTime.now().millisecondsSinceEpoch - mouseTimeOffsetMs).toDouble();
}

class _FakeTransport implements DeskLinkHttpTransport {
  final Future<DeskLinkHttpResponse> Function(DeskLinkHttpRequest req) handler;

  _FakeTransport(this.handler);

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) =>
      handler(request);

  @override
  void close() {}
}

class _FakeBridge implements DeskLinkLocalBridge {
  @override
  bool isWindows = true;
  @override
  bool isAndroid = false;
  @override
  String platformName = 'windows';

  String myId = '100000001';
  Map<String, String> options = <String, String>{};
  final Map<String, String> localOptions = <String, String>{};
  List<String> favs = <String>[];
  final Map<String, Map<String, String>> peers =
      <String, Map<String, String>>{};
  String lastRemoteId = '';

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
  Future<String> getUuid() async => 'uuid-win-self';

  @override
  Future<String> getHostname() async => 'SELF-PC';

  @override
  Future<bool> isUnattendedEnabled() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _IncomingBlockBinding binding;

  setUp(() {
    isTest = true;
    binding = _IncomingBlockBinding();
    platformFFI.setBindingForTesting(binding);
  });

  tearDown(() {
    isTest = false;
  });

  testWidgets(
      'buildRemoteBlock cancels pending check on exit and auto-clears stuck overlay on local hover when d >= 120',
      (tester) async {
    final block = false.obs;
    var clicks = 0;

    // Simulate remote control mouse move (d == 0 < 120).
    binding.mouseTimeOffsetMs = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            height: 200,
            child: buildRemoteBlock(
              block: block,
              mask: true,
              use: () async => true,
              child: Center(
                child: ElevatedButton(
                  onPressed: () => clicks++,
                  child: const Text('Action'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final gesture =
        await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);

    // Move inside then exit before 120ms -> pending timer must be cancelled so block stays false.
    await gesture.moveTo(const Offset(100, 100));
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.moveTo(const Offset(500, 500));
    await tester.pump(const Duration(milliseconds: 200));
    expect(block.value, isFalse);

    // Force a stuck overlay (block.value == true), then hover locally when d >= 120ms -> auto-clears!
    block.value = true;
    await tester.pump();
    binding.mouseTimeOffsetMs = 500;
    await gesture.moveTo(const Offset(120, 120));
    await tester.pump(const Duration(milliseconds: 150));
    expect(block.value, isFalse);

    await tester.tap(find.text('Action'));
    await tester.pump();
    expect(clicks, 1);
  });

  testWidgets(
      'DeskLinkDesktopHome incoming-control disconnect button remains clickable even when settings remote block would block, refreshes incoming clients, and shows toast',
      (tester) async {
    tester.view.physicalSize = const Size(920, 680);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final devices = <DeskLinkDeviceInfo>[
      DeskLinkDeviceInfo(
        peerId: '200000002',
        hostname: 'Controller-PC',
        alias: '主控电脑',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
      ),
    ];

    final client = DeskLinkAccountClient(
      baseUrl: 'https://desklink.test',
      transport: _FakeTransport((req) async {
        final payload = <String, dynamic>{
          'access_token': 'tok-test',
          'user': <String, dynamic>{'id': 1, 'username': 'alice'},
          'server_config': <String, dynamic>{
            'id_server': '192.0.2.10',
            'relay_server': '',
            'key': base64Encode(List<int>.generate(32, (i) => i)),
            'api_server': '',
          },
          'devices': devices.map((d) => d.toJson()).toList(),
          'device_access_key': 'acct_key_test_0123456789',
        };
        return DeskLinkHttpResponse(
          statusCode: 200,
          headers: const {HttpHeaders.contentTypeHeader: 'application/json'},
          body: jsonEncode(payload),
        );
      }),
    );

    final store = DeskLinkAccountStore(
      client: client,
      sessionCodec: const FallbackSecureSessionCodec(),
      bridge: _FakeBridge(),
      heartbeatInterval: const Duration(hours: 1),
    );
    addTearDown(store.dispose);
    await store.login(username: 'alice', password: 'pw');

    final tracker = DeskLinkOutgoingSessionTracker();
    addTearDown(tracker.dispose);

    var disconnectAllCalls = 0;
    binding.incomingClientsJson = jsonEncode([
      {
        'id': 1,
        'peer_id': '200000002',
        'name': '主控电脑',
        'authorized': true,
        'disconnected': false,
        'is_file_transfer': false,
        'is_view_camera': false,
        'is_terminal': false,
      }
    ]);
    binding.mouseTimeOffsetMs = 0;

    final homeKey = GlobalKey<DeskLinkDesktopHomeState>();

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: globalKey,
        home: Scaffold(
          body: DeskLinkDesktopHome(
            key: homeKey,
            accountStore: store,
            sessionTracker: tracker,
            overrideVideoConnCount: 1,
            overridePermanentPasswordSet: true,
            overrideServiceStopped: false,
            overrideSettingsRemoteBlockUse: () async => true,
            onDisconnectIncoming: () async {
              disconnectAllCalls++;
              binding.incomingClientsJson = '[]';
            },
          ),
        ),
      ),
    );
    await homeKey.currentState!.pollIncomingClientsForTesting();
    await tester.pump();

    expect(find.text('本机被控中'), findsOneWidget);
    expect(find.text(DeskLinkLabels.disconnectAllControl), findsOneWidget);

    // Move mouse over incoming view and wait > 120ms -> must NOT block incoming view!
    final gesture =
        await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(400, 100));
    addTearDown(gesture.removePointer);
    await gesture.moveTo(const Offset(420, 100));
    await tester.pump(const Duration(milliseconds: 160));

    // Clicking disconnect-all button succeeds, refreshes incoming clients, and shows toast!
    await tester.tap(find.text(DeskLinkLabels.disconnectAllControl));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(disconnectAllCalls, 1);
    expect(find.text('已断开远程控制会话'), findsOneWidget);

    // Let 3s toast timer expire cleanly.
    await tester.pump(const Duration(seconds: 4));
  });
}
