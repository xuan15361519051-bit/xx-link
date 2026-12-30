import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desklink/android_device_detail_page.dart';
import 'package:flutter_hbb/desklink/android_home_panel.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_auth_widgets.dart';
import 'package:flutter_hbb/desklink/desklink_glass.dart';
import 'package:flutter_hbb/desklink/desklink_tailscale.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desklink/host_status_card.dart';
import 'package:flutter_hbb/desklink/server_config_tester.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart' show WindowType;
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-0000-0000-000000000001');

class _TestBinding extends Fake implements RustdeskImpl {
  String appName = 'DeskLink';

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetAppNameSync({dynamic hint}) => appName;
}

class _FakeFFI implements FFI {
  @override
  UuidValue get sessionId => _testSessionId;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Peer _makePeer({
  required String id,
  String alias = '',
  String username = '',
  String hostname = '',
  bool online = false,
}) {
  return Peer(
    id: id,
    hash: '',
    password: '',
    username: username,
    hostname: hostname,
    platform: 'Windows',
    alias: alias,
    tags: const [],
    forceAlwaysRelay: false,
    rdpPort: '',
    rdpUsername: '',
    loginName: '',
    device_group_name: '',
    note: '',
  )..online = online;
}

Client _makeClient({
  int id = 1,
  String name = '',
  String peerId = '',
  bool disconnected = false,
}) {
  return Client(id, true, false, false, name, peerId, true, true, false)
    ..disconnected = disconnected;
}

void main() {
  final validEd25519Key =
      base64Encode(List<int>.generate(32, (index) => (index * 7 + 3) & 0xff));

  group('ServerConfigValidator', () {
    test('parses hostnames, explicit ports, IPv6 brackets, and trailing slashes',
        () {
      final bare = ServerConfigValidator.parseServerEndpoint(
        '  hbbs.desklink.internal/ ',
        defaultPort: kDefaultIdServerPort,
        label: DeskLinkLabels.idServerLabel,
      );
      expect(bare.isValid, isTrue);
      expect(bare.endpoint!.host, 'hbbs.desklink.internal');
      expect(bare.endpoint!.port, 21116);
      expect(bare.endpoint!.formatted, 'hbbs.desklink.internal:21116');

      final withPort = ServerConfigValidator.parseServerEndpoint(
        '10.0.0.8:22116',
        defaultPort: kDefaultIdServerPort,
        label: DeskLinkLabels.idServerLabel,
      );
      expect(withPort.isValid, isTrue);
      expect(withPort.endpoint!.host, '10.0.0.8');
      expect(withPort.endpoint!.port, 22116);

      final ipv6 = ServerConfigValidator.parseServerEndpoint(
        '[2001:db8::1]:21117',
        defaultPort: kDefaultRelayServerPort,
        label: DeskLinkLabels.relayServerLabel,
      );
      expect(ipv6.isValid, isTrue);
      expect(ipv6.endpoint!.host, '2001:db8::1');
      expect(ipv6.endpoint!.port, 21117);
      expect(ipv6.endpoint!.formatted, '[2001:db8::1]:21117');
    });

    test('rejects scheme prefixes, invalid ports, spaces, and empty host', () {
      expect(
        ServerConfigValidator.parseServerEndpoint(
          '',
          defaultPort: 21116,
          label: 'ID',
        ).isValid,
        isFalse,
      );
      expect(
        ServerConfigValidator.parseServerEndpoint(
          'https://hbbs.example.com',
          defaultPort: 21116,
          label: 'ID',
        ).isValid,
        isFalse,
      );
      expect(
        ServerConfigValidator.parseServerEndpoint(
          'hbbs.example.com/path',
          defaultPort: 21116,
          label: 'ID',
        ).isValid,
        isFalse,
      );
      expect(
        ServerConfigValidator.parseServerEndpoint(
          'hbbs.example.com:70000',
          defaultPort: 21116,
          label: 'ID',
        ).isValid,
        isFalse,
      );
      expect(
        ServerConfigValidator.parseServerEndpoint(
          ':21116',
          defaultPort: 21116,
          label: 'ID',
        ).isValid,
        isFalse,
      );
    });

    test('validates Ed25519 32-byte Base64 public key strictly', () {
      final valid = ServerConfigValidator.validatePublicKey(' $validEd25519Key ');
      expect(valid.isValid, isTrue);
      expect(valid.byteLength, 32);
      expect(valid.error, isNull);

      final empty = ServerConfigValidator.validatePublicKey('   ');
      expect(empty.isValid, isFalse);

      final withSpace =
          ServerConfigValidator.validatePublicKey('AAAA BBBB CCCC');
      expect(withSpace.isValid, isFalse);

      final badBase64 = ServerConfigValidator.validatePublicKey('not-valid-b64!');
      expect(badBase64.isValid, isFalse);

      final shortKey = ServerConfigValidator.validatePublicKey(
        base64Encode(List<int>.filled(16, 1)),
      );
      expect(shortKey.isValid, isFalse);
      expect(shortKey.byteLength, 16);

      final longKey = ServerConfigValidator.validatePublicKey(
        base64Encode(List<int>.filled(33, 1)),
      );
      expect(longKey.isValid, isFalse);
      expect(longKey.byteLength, 33);
    });

    test('auto-derives relay host:21117 when relayServer is blank', () {
      final derived = ServerConfigValidator.validateConfig(
        idServer: '192.168.50.10:21116',
        relayServer: '',
        key: validEd25519Key,
      );
      expect(derived.isConfigValid, isTrue);
      expect(derived.idEndpoint,
          const ServerEndpointSpec(host: '192.168.50.10', port: 21116));
      expect(
        derived.relayEndpoint,
        const ServerEndpointSpec(
          host: '192.168.50.10',
          port: 21117,
          autoDerived: true,
        ),
      );

      final explicit = ServerConfigValidator.validateConfig(
        idServer: 'id.example.com',
        relayServer: 'relay.example.com:21127',
        key: validEd25519Key,
      );
      expect(explicit.isConfigValid, isTrue);
      expect(explicit.relayEndpoint!.autoDerived, isFalse);
      expect(explicit.relayEndpoint!.formatted, 'relay.example.com:21127');
    });
  });

  group('ServerConfigTester', () {
    test('succeeds against real loopback ServerSockets and fails on closed port',
        () async {
      final idSocket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => idSocket.close());

      final relaySocket =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => relaySocket.close());

      final okSummary = await ServerConfigTester.testConnection(
        idServer: '127.0.0.1:${idSocket.port}',
        relayServer: '127.0.0.1:${relaySocket.port}',
        key: validEd25519Key,
        timeout: const Duration(seconds: 3),
      );

      expect(okSummary.validation.isConfigValid, isTrue);
      expect(okSummary.allConnected, isTrue);
      expect(okSummary.allValidAndConnected, isTrue);
      expect(okSummary.idProbe?.ok, isTrue);
      expect(okSummary.idProbe?.latencyMs, isNotNull);
      expect(okSummary.relayProbe?.ok, isTrue);
      expect(okSummary.relayProbe?.latencyMs, isNotNull);

      // Reserve an ephemeral port then close it to get a closed loopback port.
      final tempClosed =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final closedPort = tempClosed.port;
      await tempClosed.close();

      final failSummary = await ServerConfigTester.testConnection(
        idServer: '127.0.0.1:${idSocket.port}',
        relayServer: '127.0.0.1:$closedPort',
        key: validEd25519Key,
        timeout: const Duration(seconds: 4),
      );

      expect(failSummary.idProbe?.ok, isTrue);
      expect(failSummary.relayProbe?.ok, isFalse);
      expect(failSummary.relayProbe?.latencyMs, isNull);
      expect(failSummary.relayProbe?.errorKind, 'refused');
      expect(failSummary.allConnected, isFalse);
      expect(failSummary.allValidAndConnected, isFalse);
    });

    test('validates Ed25519 key independently of reachable TCP sockets',
        () async {
      final idSocket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => idSocket.close());
      final relaySocket =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => relaySocket.close());

      final badKeySummary = await ServerConfigTester.testConnection(
        idServer: '127.0.0.1:${idSocket.port}',
        relayServer: '127.0.0.1:${relaySocket.port}',
        key: base64Encode(List<int>.filled(16, 9)),
        timeout: const Duration(seconds: 3),
      );

      expect(badKeySummary.allConnected, isTrue);
      expect(badKeySummary.validation.keyResult.isValid, isFalse);
      expect(badKeySummary.validation.keyResult.byteLength, 16);
      expect(badKeySummary.allValidAndConnected, isFalse);
    });

    test('classifies timeout, DNS, and refused errors cleanly', () {
      expect(
        ServerConfigTester.classifyError(TimeoutException('timed out')).kind,
        'timeout',
      );
      expect(
        ServerConfigTester.classifyError(
          const SocketException('Failed host lookup: hbbs.invalid'),
        ).kind,
        'dns',
      );
      expect(
        ServerConfigTester.classifyError(
          const SocketException('Connection refused'),
        ).kind,
        'refused',
      );
      expect(
        ServerConfigTester.classifyError(
          const SocketException(
            '远程计算机拒绝网络连接。',
            osError: OSError('远程计算机拒绝网络连接。', 1225),
          ),
        ).kind,
        'refused',
      );
      expect(
        ServerConfigTester.classifyError(
          const SocketException(
            '信号灯超时时间已到',
            osError: OSError('信号灯超时时间已到', 121),
          ),
        ).kind,
        'timeout',
      );
    });
  });

  group('HostControlStatusSnapshot', () {
    setUp(() {
      isTest = true;
      platformFFI.setBindingForTesting(_TestBinding());
    });
    tearDown(() {
      isTest = false;
    });

    test('evaluates readiness, unattended status, and active sessions', () {
      const idle = HostControlStatusSnapshot(
        deviceId: '123 456 789',
        serviceStopped: false,
        connectStatus: 1,
        permanentPasswordSet: true,
        approveMode: 'password',
        verificationMethod: kUseBothPasswords,
        clients: [],
        videoConnCount: 0,
      );
      expect(idle.isDeviceIdReady, isTrue);
      expect(idle.isServiceReady, isTrue);
      expect(idle.serviceStatusLabel, DeskLinkLabels.serviceReady);
      expect(idle.isUnattendedEnabled, isTrue);
      expect(idle.unattendedStatusLabel, DeskLinkLabels.unattendedEnabled);
      expect(idle.isUnderRemoteControl, isFalse);
      expect(idle.controlBannerTitle, DeskLinkLabels.noActiveControl);

      final controlled = HostControlStatusSnapshot(
        deviceId: 'Generating ...',
        serviceStopped: false,
        connectStatus: 0,
        permanentPasswordSet: false,
        approveMode: 'password',
        verificationMethod: kUseBothPasswords,
        clients: [
          _makeClient(id: 1, name: 'OldPhone', peerId: '111222333', disconnected: true),
          _makeClient(id: 2, name: 'Xiaomi15', peerId: '987654321'),
        ],
      );
      expect(controlled.isDeviceIdReady, isFalse);
      expect(controlled.serviceStatusLabel, DeskLinkLabels.serviceConnecting);
      expect(controlled.isUnattendedEnabled, isFalse);
      expect(controlled.unattendedStatusLabel, DeskLinkLabels.unattendedDisabled);
      expect(controlled.activeSessionCount, 1);
      expect(controlled.isUnderRemoteControl, isTrue);
      expect(controlled.controlBannerTitle, '当前正在被远程控制（1 个会话）');
      expect(controlled.activePeerLabels, ['Xiaomi15 (987 654 321)']);

      const cmManaged = HostControlStatusSnapshot(
        deviceId: '123 456 789',
        serviceStopped: false,
        connectStatus: 1,
        permanentPasswordSet: true,
        approveMode: 'click',
        verificationMethod: kUseTemporaryPassword,
        clients: [],
        videoConnCount: 2,
      );
      expect(cmManaged.isUnattendedEnabled, isFalse);
      expect(cmManaged.unattendedStatusLabel,
          DeskLinkLabels.unattendedPolicyBlocked);
      expect(cmManaged.activeSessionCount, 2);
      expect(cmManaged.isUnderRemoteControl, isTrue);
      expect(cmManaged.controlBannerTitle, '当前正在被远程控制（2 个会话）');
    });

    test('builds cleanly from ServerModel and renders HostStatusCard', () {
      final serverModel = ServerModel(WeakReference(_FakeFFI()));
      serverModel.serverId.text = '999 888 777';
      final snapshot = HostControlStatusSnapshot.fromServerModel(
        serverModel,
        serviceStopped: true,
        permanentPasswordSet: true,
        videoConnCount: 1,
      );
      expect(snapshot.deviceId, '999 888 777');
      expect(snapshot.serviceStatusLabel, DeskLinkLabels.serviceStopped);
      expect(snapshot.activeSessionCount, 1);
    });

    testWidgets('HostStatusCard shows active warning banner & disconnect button',
        (tester) async {
      final serverModel = ServerModel(WeakReference(_FakeFFI()));
      serverModel.serverId.text = '123 456 789';
      var disconnected = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HostStatusCard(
              serverModel: serverModel,
              initialPermanentPasswordSet: true,
              overrideServiceStopped: false,
              overrideVideoConnCount: 1,
              onDisconnectAll: () async {
                disconnected = true;
              },
            ),
          ),
        ),
      );

      expect(find.text('123 456 789'), findsOneWidget);
      expect(find.text(DeskLinkLabels.unattendedEnabled), findsOneWidget);
      expect(find.text('当前正在被远程控制（1 个会话）'), findsOneWidget);
      await tester.tap(find.text(DeskLinkLabels.disconnectAll));
      await tester.pump();
      expect(disconnected, isTrue);
    });
  });

  group('AndroidHomePanel helpers & widget', () {
    setUp(() {
      isTest = true;
      platformFFI.setBindingForTesting(_TestBinding());
    });
    tearDown(() {
      isTest = false;
    });

    test('formatPeerDisplayName and formatPeerSubtitle format peers cleanly',
        () {
      final aliased = _makePeer(
        id: '123456789',
        alias: '主力开发机',
        username: 'dev',
        hostname: 'WIN-WORK',
      );
      expect(formatPeerDisplayName(aliased), '主力开发机');
      expect(formatPeerSubtitle(aliased), '123 456 789 · dev@WIN-WORK');

      final unaliased = _makePeer(
        id: '987654321',
        alias: '   ',
        username: 'alice',
        hostname: '',
      );
      expect(formatPeerDisplayName(unaliased), '987 654 321');
      expect(formatPeerSubtitle(unaliased), 'alice');
    });

    test('sanitizePastedPeerId strips spaces, tabs, and newlines', () {
      expect(sanitizePastedPeerId(' 123 456\t789\r\n '), '123456789');
      expect(sanitizePastedPeerId('999 000 111'), '999000111');
      expect(sanitizePastedPeerId('   '), '');
    });

    testWidgets('connects to bound Windows PC and omits V2 manual/recent sections on AndroidHomePanel',
        (tester) async {
      final server = _WidgetFakeAuthBackend();
      server.seedDevice(
        ownerUsername: 'alice',
        device: const DeskLinkDeviceInfo(
          peerId: '111222333',
          hostname: 'DEV-PC',
          alias: '工作站',
          os: 'windows',
          online: true,
          lastSeenAt: 1765000000,
          unattendedEnabled: true,
          boundAt: 1765000000,
        ),
      );
      final bridge = _WidgetFakeLocalBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'alice-secret');

      String? connectedId;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidHomePanel(
              accountStore: store,
              overrideHbbsOnlineStates: const {'111222333': true},
              onConnectPeer: (id) => connectedId = id,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('工作站'), findsOneWidget);
      expect(find.text('可控设备'), findsOneWidget);
      expect(find.text('全部设备'), findsOneWidget);
      expect(find.text(DeskLinkLabels.connectOtherDevice), findsNothing);
      expect(find.text(DeskLinkLabels.favoritesTitle), findsNothing);
      expect(find.text(DeskLinkLabels.recentSessionsTitle), findsNothing);
      expect(find.text(DeskLinkLabels.selfHostedServer), findsNothing);
      expect(find.text(DeskLinkLabels.pasteId), findsNothing);

      await tester.tap(find.text('工作站'));
      await tester.pumpAndSettle();
      expect(find.byType(AndroidDeviceDetailPage), findsOneWidget);

      await tester.tap(find.text('进入桌面'));
      await tester.pump();

      expect(connectedId, '111222333');
    });
  });

  group('DeskLink Auth Widgets, HostStatusCard & Android Account Flow', () {
    setUp(() {
      isTest = true;
      platformFFI.setBindingForTesting(_TestBinding());
    });
    tearDown(() {
      isTest = false;
    });

    test('resolveDeskLinkDeviceStatus combines heartbeat and hbbs state', () {
      const onlineDevice = DeskLinkDeviceInfo(
        peerId: '100200300',
        hostname: 'DEV-PC',
        alias: '主力机',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
      );
      const offlineDevice = DeskLinkDeviceInfo(
        peerId: '100200301',
        hostname: 'LAB-PC',
        alias: '',
        os: 'windows',
        online: false,
        lastSeenAt: 0,
        unattendedEnabled: false,
        boundAt: 1765000000,
      );

      expect(resolveDeskLinkDeviceStatus(onlineDevice).isOnline, isTrue);
      expect(
        resolveDeskLinkDeviceStatus(onlineDevice, hbbsOnline: false).isOnline,
        isFalse,
      );
      expect(
        resolveDeskLinkDeviceStatus(onlineDevice, hbbsOnline: false).label,
        '服务未就绪',
      );
      expect(
        resolveDeskLinkDeviceStatus(offlineDevice, hbbsOnline: true).isOnline,
        isTrue,
      );
      expect(resolveDeskLinkDeviceStatus(offlineDevice).isOnline, isFalse);
    });

    testWidgets(
        'DeskLinkLoginCard handles login errors, zero registration UI, and zero manual fallback',
        (tester) async {
      final server = _WidgetFakeAuthBackend();
      final bridge = _WidgetFakeLocalBridge();
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      var loginSuccessCalled = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: DeskLinkLoginCard(
                accountStore: store,
                onLoginSuccess: () => loginSuccessCalled = true,
              ),
            ),
          ),
        ),
      );

      expect(find.textContaining('注册'), findsNothing);
      expect(find.textContaining('Register'), findsNothing);
      expect(find.textContaining('Sign up'), findsNothing);
      expect(find.textContaining('手动服务器'), findsNothing);
      expect(find.textContaining('按 ID'), findsNothing);
      expect(find.byType(TextField), findsNWidgets(2));

      // Wrong password surfaces inline error.
      await tester.enterText(find.byType(TextField).at(0), 'alice');
      await tester.enterText(find.byType(TextField).at(1), 'wrong-pass');
      await tester.tap(find.text(DeskLinkLabels.loginButton));
      await tester.pumpAndSettle();

      expect(store.isAuthenticated, isFalse);
      expect(loginSuccessCalled, isFalse);
      expect(find.text('用户名或密码错误'), findsOneWidget);

      // Correct password logs in cleanly.
      await tester.enterText(find.byType(TextField).at(1), 'alice-secret');
      await tester.tap(find.text(DeskLinkLabels.loginButton));
      await tester.pumpAndSettle();

      expect(store.isAuthenticated, isTrue);
      expect(loginSuccessCalled, isTrue);
      expect(store.currentUser?.username, 'alice');
    });

    testWidgets(
        'DeskLinkAccountHeaderBar retries config sync and DeskLinkMyDevicesSection manages devices cleanly',
        (tester) async {
      final server = _WidgetFakeAuthBackend();
      server.failBootstrapOnce = true;
      server.seedDevice(
        ownerUsername: 'alice',
        device: const DeskLinkDeviceInfo(
          peerId: '111222333',
          hostname: 'WORK-WIN11',
          alias: '主力开发机',
          os: 'windows',
          online: true,
          lastSeenAt: 1765000000,
          unattendedEnabled: true,
          boundAt: 1765000000,
        ),
      );
      server.seedDevice(
        ownerUsername: 'alice',
        device: const DeskLinkDeviceInfo(
          peerId: '222333444',
          hostname: 'HBBS-OFFLINE-PC',
          alias: '',
          os: 'windows',
          online: true,
          lastSeenAt: 1765000000,
          unattendedEnabled: false,
          boundAt: 1765000000,
        ),
      );
      server.seedDevice(
        ownerUsername: 'bob',
        device: const DeskLinkDeviceInfo(
          peerId: '999888777',
          hostname: 'BOB-SECRET-PC',
          alias: 'Bob专属',
          os: 'windows',
          online: true,
          lastSeenAt: 1765000000,
          unattendedEnabled: true,
          boundAt: 1765000000,
        ),
      );

      final bridge = _WidgetFakeLocalBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      final syncOk =
          await store.login(username: 'alice', password: 'alice-secret');
      expect(syncOk, isFalse);
      expect(store.configSyncError, isNotNull);

      String? connectedPeerId;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  DeskLinkAccountHeaderBar(accountStore: store),
                  const SizedBox(height: 10),
                  DeskLinkMyDevicesSection(
                    accountStore: store,
                    overrideHbbsOnlineStates: const {
                      '111222333': true,
                      '222333444': false,
                    },
                    onConnectDevice: (d) => connectedPeerId = d.peerId,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Must show retry + relogin buttons on initial sync failure and must never show bob's PC.
      expect(find.text('alice'), findsOneWidget);
      expect(find.text(DeskLinkLabels.retryLabel), findsOneWidget);
      expect(find.text(DeskLinkLabels.reloginLabel), findsOneWidget);
      expect(find.text('Bob专属'), findsNothing);

      await tester.tap(find.text(DeskLinkLabels.retryLabel));
      await tester.pumpAndSettle();

      expect(store.configSyncError, isNull);
      expect(store.hasValidServerConfig, isTrue);
      expect(find.text('192.0.2.10'), findsNothing);
      expect(find.text('主力开发机'), findsOneWidget);
      expect(find.text('HBBS-OFFLINE-PC'), findsOneWidget);
      expect(find.text('服务未就绪'), findsOneWidget);

      // Tapping connect on hbbs-offline device shows inline feedback instead of hanging.
      await tester.tap(find.text(DeskLinkLabels.connectNow).last);
      await tester.pump();
      expect(find.textContaining('当前离线'), findsOneWidget);
      expect(connectedPeerId, isNull);

      // Tapping connect on online device connects immediately.
      await tester.tap(find.text(DeskLinkLabels.connectNow).first);
      await tester.pump();
      expect(connectedPeerId, '111222333');

      // Rename first device via 备注 dialog.
      await tester.tap(find.text(DeskLinkLabels.editAlias).first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '客厅代码机');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('客厅代码机'), findsOneWidget);

      // Unbind second device with confirmation dialog.
      await tester.tap(find.text(DeskLinkLabels.unbindButton).last);
      await tester.pumpAndSettle();
      expect(find.text('确认解绑设备'), findsOneWidget);
      await tester.tap(find.widgetWithText(ElevatedButton, DeskLinkLabels.unbindButton));
      await tester.pumpAndSettle();
      expect(find.text('HBBS-OFFLINE-PC'), findsNothing);
    });

    testWidgets(
        'HostStatusCard handles bind, 409 conflict, alias badge, unbind, and close-all-incoming',
        (tester) async {
      final server = _WidgetFakeAuthBackend();
      final bridge = _WidgetFakeLocalBridge(
        isWindows: true,
        isAndroid: false,
        myId: '555666777',
        uuid: 'uuid-win-555',
        hostname: 'DEV-HOST',
      );
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      // Pre-own this machine under bob to trigger 409 first.
      server.seedDevice(
        ownerUsername: 'bob',
        deviceUuid: 'uuid-win-555',
        device: const DeskLinkDeviceInfo(
          peerId: '555666777',
          hostname: 'DEV-HOST',
          alias: 'Bob主机',
          os: 'windows',
          online: true,
          lastSeenAt: 1765000000,
          unattendedEnabled: true,
          boundAt: 1765000000,
        ),
      );

      await store.login(username: 'alice', password: 'alice-secret');

      final serverModel = ServerModel(WeakReference(_FakeFFI()));
      serverModel.serverId.text = '555 666 777';
      var closeAllIncomingCalled = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HostStatusCard(
              serverModel: serverModel,
              accountStore: store,
              initialPermanentPasswordSet: true,
              overrideServiceStopped: false,
              overrideVideoConnCount: 1,
              closeAllIncoming: () async {
                closeAllIncomingCalled = true;
                return 'ok';
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 409 conflict surfaced clearly.
      await tester.tap(find.text(DeskLinkLabels.bindCurrentDevice));
      await tester.pumpAndSettle();
      expect(find.textContaining('DEVICE_OWNED_BY_OTHER_ACCOUNT'), findsOneWidget);
      expect(store.isCurrentDeviceBound, isFalse);

      // Release bob's ownership and bind as alice, then set alias badge.
      server.devices.remove('555666777');
      await tester.tap(find.text(DeskLinkLabels.bindCurrentDevice));
      await tester.pumpAndSettle();
      expect(store.isCurrentDeviceBound, isTrue);
      expect(find.text(DeskLinkLabels.boundCurrentDeviceUnbind), findsOneWidget);

      await store.renameDevice('555666777', '主力工作站');
      await tester.pumpAndSettle();
      expect(find.text('备注：主力工作站'), findsOneWidget);

      // Disconnect all uses close-all-incoming on Windows without falling back to --cm dialog.
      await tester.tap(find.text(DeskLinkLabels.disconnectAll));
      await tester.pumpAndSettle();
      expect(closeAllIncomingCalled, isTrue);
      expect(find.text('断开远程控制会话'), findsNothing);

      // Unbind from HostStatusCard with confirmation.
      await tester.tap(find.text(DeskLinkLabels.boundCurrentDeviceUnbind));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ElevatedButton, DeskLinkLabels.unbindButton));
      await tester.pumpAndSettle();
      expect(store.isCurrentDeviceBound, isFalse);
    });

    testWidgets(
        'AndroidHomePanel renders logged-out login card then logged-in My Devices flow in portrait & landscape',
        (tester) async {
      final server = _WidgetFakeAuthBackend();
      server.seedDevice(
        ownerUsername: 'alice',
        device: const DeskLinkDeviceInfo(
          peerId: '333444555',
          hostname: 'OFFICE-PC',
          alias: '公司台式机',
          os: 'windows',
          online: true,
          lastSeenAt: 1765000000,
          unattendedEnabled: true,
          boundAt: 1765000000,
        ),
      );
      final bridge = _WidgetFakeLocalBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      String? connectedId;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidHomePanel(
              accountStore: store,
              onConnectPeer: (id) => connectedId = id,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Logged out shows DeskLinkLoginCard upfront.
      expect(find.text(DeskLinkLabels.loginTitle), findsOneWidget);

      await tester.enterText(find.byType(TextField).at(0), 'alice');
      await tester.enterText(find.byType(TextField).at(1), 'alice-secret');
      await tester.tap(find.text(DeskLinkLabels.loginButton));
      await tester.pumpAndSettle();

      // Logged in shows Fig 1 可控设备 list only (no raw IP or V2 manual/favorites/recent sections).
      expect(find.text('可控设备'), findsOneWidget);
      expect(find.text('192.0.2.10'), findsNothing);
      expect(find.text('在线设备 1'), findsOneWidget);
      expect(find.text('公司台式机'), findsOneWidget);
      expect(find.text(DeskLinkLabels.connectOtherDevice), findsNothing);
      expect(find.text(DeskLinkLabels.favoritesTitle), findsNothing);
      expect(find.text(DeskLinkLabels.recentSessionsTitle), findsNothing);
      expect(find.text(DeskLinkLabels.selfHostedServer), findsNothing);

      // Card tap -> Fig 2 detail -> 进入桌面 connects.
      await tester.tap(find.text('公司台式机'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('进入桌面'));
      await tester.pump();
      expect(connectedId, '333444555');

      // Pop back to Fig 1 list, switch to landscape viewport and ensure zero overflow errors.
      Navigator.of(tester.element(find.byType(AndroidDeviceDetailPage))).pop();
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'XX Link labels, getWindowName mapping, Tailscale P2P badge & route prep, and light/dark zero overflow',
        (tester) async {
      expect(DeskLinkLabels.appDisplayName, const String.fromEnvironment('DESKLINK_EDITION') == 'official' ? 'XX Link' : 'XX Link Community');
      expect(DeskLinkLabels.loginTitle, '登录 ${DeskLinkLabels.appDisplayName}');
      expect(
        DeskLinkLabels.metricsHudSubtitle,
        '在右下角精简显示帧率与延迟，不遮挡操作',
      );

      final binding = _TestBinding();
      platformFFI.setBindingForTesting(binding);
      binding.appName = 'DeskLink';
      expect(getWindowName(overrideType: WindowType.Main), DeskLinkLabels.appDisplayName);
      binding.appName = 'XX Link';
      expect(getWindowName(overrideType: WindowType.Main), DeskLinkLabels.appDisplayName);

      final server = _WidgetFakeAuthBackend();
      server.seedDevice(
        ownerUsername: 'alice',
        device: const DeskLinkDeviceInfo(
          peerId: '333444555',
          hostname: 'OFFICE-PC',
          alias: '公司台式机',
          os: 'windows',
          online: true,
          lastSeenAt: 1765000000,
          unattendedEnabled: true,
          boundAt: 1765000000,
          tailscaleIp: '100.88.9.10',
        ),
      );
      final bridge = _WidgetFakeLocalBridge(isWindows: false, isAndroid: true);
      final preparedRoutes = <(String, String, String)>[];
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        tailscaleDetector: DeskLinkTailscaleDetector(
          detectOverride: () async => '100.64.5.5',
        ),
        setPeerOption: (id, key, value) async =>
            preparedRoutes.add((id, key, value)),
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'alice-secret');

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      String? connectedId;
      for (final theme in [MyTheme.lightTheme, MyTheme.darkTheme]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: AndroidHomePanel(
                accountStore: store,
                overrideHbbsOnlineStates: const {'333444555': true},
                onConnectPeer: (id) => connectedId = id,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(DeskLinkLiquidCanvas), findsNothing);
        expect(find.text('可控设备'), findsOneWidget);
        expect(find.text('公司台式机'), findsOneWidget);
        expect(find.text('Tailscale P2P'), findsNothing);
        expect(tester.takeException(), isNull);
      }

      await tester.tap(find.text('公司台式机'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('进入桌面'));
      await tester.pumpAndSettle();
      expect(
        preparedRoutes,
        contains(('333444555', kDeskLinkTailscaleIpOption, '100.88.9.10')),
      );
      expect(connectedId, '333444555');
    });
  });
}

class _WidgetRecordingTransport implements DeskLinkHttpTransport {
  final Future<DeskLinkHttpResponse> Function(DeskLinkHttpRequest req) handler;

  _WidgetRecordingTransport(this.handler);

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) => handler(request);

  @override
  void close() {}
}

class _WidgetFakeLocalBridge implements DeskLinkLocalBridge {
  @override
  bool isWindows;
  @override
  bool isAndroid;
  @override
  String platformName;

  String myId;
  String uuid;
  String hostname;
  final bool unattendedEnabled = true;

  Map<String, String> options = <String, String>{};
  final Map<String, String> localOptions = <String, String>{};
  List<String> favs = <String>[];
  final Map<String, Map<String, String>> peers =
      <String, Map<String, String>>{};
  String lastRemoteId = '';

  _WidgetFakeLocalBridge({
    this.isWindows = true,
    this.isAndroid = false,
    String? platformName,
    this.myId = '100200300',
    this.uuid = 'uuid-host-001',
    this.hostname = 'DEV-WORKSTATION',
  }) : platformName = platformName ?? (isWindows ? 'windows' : 'android');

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
    final entry = peers.putIfAbsent(id, () => <String, String>{});
    if (alias.isEmpty) {
      entry.remove('alias');
    } else {
      entry['alias'] = alias;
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

class _WidgetFakeAuthBackend {
  final Map<String, ({int id, String username, String password})> users = {
    'alice': (id: 1, username: 'alice', password: 'alice-secret'),
    'bob': (id: 2, username: 'bob', password: 'bob-secret'),
  };
  final Map<String, String> tokens = <String, String>{};
  final Map<String, ({int ownerId, String deviceUuid, DeskLinkDeviceInfo info})>
      devices =
      <String, ({int ownerId, String deviceUuid, DeskLinkDeviceInfo info})>{};

  final Map<String, dynamic> serverConfigJson = <String, dynamic>{
    'id_server': '192.0.2.10',
    'relay_server': '',
    'key': base64Encode(List<int>.generate(32, (i) => (i * 9 + 1) & 0xff)),
    'api_server': '',
  };

  bool failBootstrapOnce = false;
  int _tokenSeq = 0;

  void seedDevice({
    required String ownerUsername,
    required DeskLinkDeviceInfo device,
    String? deviceUuid,
  }) {
    final user = users[ownerUsername]!;
    devices[device.peerId] = (
      ownerId: user.id,
      deviceUuid: deviceUuid ?? 'uuid-${device.peerId}',
      info: device,
    );
  }

  DeskLinkAccountClient createClient() {
    return DeskLinkAccountClient(
      baseUrl: 'https://auth.desklink.internal:18443',
      transport: _WidgetRecordingTransport(_handle),
    );
  }

  Future<DeskLinkHttpResponse> _handle(DeskLinkHttpRequest req) async {
    final path = req.uri.path;
    final body = (req.body != null && req.body!.trim().isNotEmpty)
        ? Map<String, dynamic>.from(jsonDecode(req.body!) as Map)
        : <String, dynamic>{};

    if (path == '/api/v1/auth/login' && req.method == 'POST') {
      final username = (body['username'] as String? ?? '').trim();
      final password = body['password'] as String? ?? '';
      final user = users[username];
      if (user == null || user.password != password) {
        return _json(401, {
          'error': 'INVALID_CREDENTIALS',
          'message': '用户名或密码错误',
        });
      }
      final tok = 'tok_${user.username}_${++_tokenSeq}';
      tokens[tok] = user.username;
      return _json(200, {
        'access_token': tok,
        'user': {'id': user.id, 'username': user.username},
        'server_config': serverConfigJson,
      });
    }

    final authHeader = req.headers[HttpHeaders.authorizationHeader] ?? '';
    if (!authHeader.startsWith('Bearer ')) {
      return _json(401, {'error': 'UNAUTHORIZED', 'message': '未登录'});
    }
    final tok = authHeader.substring('Bearer '.length).trim();
    final username = tokens[tok];
    if (username == null) {
      return _json(401, {'error': 'UNAUTHORIZED', 'message': '会话失效'});
    }
    final user = users[username]!;

    if (path == '/api/v1/auth/logout' && req.method == 'POST') {
      tokens.remove(tok);
      return _json(200, {'ok': true});
    }

    if (path == '/api/v1/bootstrap' && req.method == 'GET') {
      if (failBootstrapOnce) {
        failBootstrapOnce = false;
        return _json(503, {
          'error': 'BOOTSTRAP_UNAVAILABLE',
          'message': '配置同步失败，请稍后重试',
        });
      }
      return _json(200, {
        'user': {'id': user.id, 'username': user.username},
        'server_config': serverConfigJson,
        'devices': _forUser(user.id).map((d) => d.toJson()).toList(),
      });
    }

    if (path == '/api/v1/devices' && req.method == 'GET') {
      return _json(200, {
        'devices': _forUser(user.id).map((d) => d.toJson()).toList(),
      });
    }

    if (path == '/api/v1/devices/bind' && req.method == 'POST') {
      final peerId = (body['peer_id'] as String? ?? '').trim();
      final deviceUuid = (body['device_uuid'] as String? ?? '').trim();
      final hostname = (body['hostname'] as String? ?? '').trim();
      final alias = (body['alias'] as String? ?? '').trim();
      final unattended = body['unattended_enabled'] == true;

      for (final entry in devices.entries) {
        if ((entry.key == peerId || entry.value.deviceUuid == deviceUuid) &&
            entry.value.ownerId != user.id) {
          return _json(409, {
            'error': 'DEVICE_OWNED_BY_OTHER_ACCOUNT',
            'message': '该设备已绑定至其他账号，无法占用',
          });
        }
      }

      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final info = DeskLinkDeviceInfo(
        peerId: peerId,
        hostname: hostname,
        alias: alias,
        os: 'windows',
        online: true,
        lastSeenAt: now,
        unattendedEnabled: unattended,
        boundAt: now,
      );
      devices[peerId] = (ownerId: user.id, deviceUuid: deviceUuid, info: info);
      return _json(200, {'ok': true, 'device': info.toJson()});
    }

    if (path == '/api/v1/devices/unbind' && req.method == 'POST') {
      final peerId = (body['peer_id'] as String? ?? '').trim();
      devices.remove(peerId);
      return _json(200, {'ok': true, 'deleted': true});
    }

    if (path.startsWith('/api/v1/devices/') && req.method == 'PATCH') {
      final peerId =
          Uri.decodeComponent(path.substring('/api/v1/devices/'.length));
      final existing = devices[peerId]!;
      final updated =
          existing.info.copyWith(alias: (body['alias'] as String? ?? '').trim());
      devices[peerId] = (
        ownerId: existing.ownerId,
        deviceUuid: existing.deviceUuid,
        info: updated,
      );
      return _json(200, {'ok': true, 'device': updated.toJson()});
    }

    if (path == '/api/v1/devices/offline' && req.method == 'POST') {
      return _json(200, {'ok': true});
    }

    return _json(404, {'error': 'NOT_FOUND', 'message': 'not found'});
  }

  List<DeskLinkDeviceInfo> _forUser(int ownerId) => devices.values
      .where((e) => e.ownerId == ownerId)
      .map((e) => e.info)
      .toList(growable: false);

  DeskLinkHttpResponse _json(int status, Map<String, dynamic> payload) =>
      DeskLinkHttpResponse(
        statusCode: status,
        headers: const {HttpHeaders.contentTypeHeader: 'application/json'},
        body: jsonEncode(payload),
      );
}
