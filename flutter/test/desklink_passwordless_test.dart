import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/android_home_panel.dart';
import 'package:flutter_hbb/desklink/android_device_detail_page.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_settings_view.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/mobile/pages/connection_page.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _PasswordlessTestTransport implements DeskLinkHttpTransport {
  final Future<DeskLinkHttpResponse> Function(DeskLinkHttpRequest req) handler;

  _PasswordlessTestTransport(this.handler);

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) =>
      handler(request);

  @override
  void close() {}
}

class _HostPasswordFakeBridge
    implements DeskLinkLocalBridge, DeskLinkHostPasswordBridge {
  @override
  bool isWindows;
  @override
  bool isAndroid;
  @override
  String platformName;

  String myId = '111222333';
  String uuid = 'uuid-win-host-01';
  String hostname = 'DEV-PC-01';

  Map<String, String> options = <String, String>{};
  final Map<String, String> localOptions = <String, String>{};
  List<String> favs = <String>[];
  final Map<String, Map<String, String>> peers =
      <String, Map<String, String>>{};
  String lastRemoteId = '';

  String currentPermanentPassword = '';
  bool failNextSetPermanentPassword = false;
  final List<String> setPermanentPasswordCalls = <String>[];
  final List<({String key, String value})> setOptionCalls =
      <({String key, String value})>[];

  _HostPasswordFakeBridge({
    this.isWindows = true,
    this.isAndroid = false,
    this.platformName = 'windows',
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
  Future<bool> isPermanentPasswordSet() async =>
      currentPermanentPassword.isNotEmpty;

  @override
  Future<bool> setPermanentPassword(String password) async {
    setPermanentPasswordCalls.add(password);
    if (failNextSetPermanentPassword) {
      failNextSetPermanentPassword = false;
      return false;
    }
    currentPermanentPassword = password;
    return true;
  }

  @override
  Future<String> getOption(String key) async => options[key] ?? '';

  @override
  Future<void> setOption(String key, String value) async {
    setOptionCalls.add((key: key, value: value));
    if (value.isEmpty) {
      options.remove(key);
    } else {
      options[key] = value;
    }
  }

  @override
  Future<bool> isUnattendedEnabled() async {
    if (currentPermanentPassword.isEmpty) return false;
    final approveMode = options[kOptionApproveMode] ?? '';
    final verificationMethod = options[kOptionVerificationMethod] ?? '';
    return approveMode != 'click' &&
        verificationMethod != kUseTemporaryPassword;
  }
}

class _PasswordlessFakeBackend {
  String accessKey = 'acct_key_alice_0123456789abcdef';
  final Map<String, DeskLinkDeviceInfo> devices =
      <String, DeskLinkDeviceInfo>{};
  int heartbeatCalls = 0;
  bool? lastHeartbeatUnattended;
  bool return404OnHeartbeat = false;
  final List<String> unbindCalls = <String>[];

  final Map<String, dynamic> serverConfigJson = <String, dynamic>{
    'id_server': '192.0.2.10',
    'relay_server': '192.0.2.10',
    'key': base64Encode(List<int>.generate(32, (i) => (i * 7 + 3) & 0xff)),
    'api_server': '',
  };

  _PasswordlessFakeBackend();

  DeskLinkAccountClient createClient() {
    return DeskLinkAccountClient(
      baseUrl: 'https://auth.desklink.internal:18443',
      transport: _PasswordlessTestTransport(_handle),
    );
  }

  Future<DeskLinkHttpResponse> _handle(DeskLinkHttpRequest req) async {
    final path = req.uri.path;
    final body = (req.body != null && req.body!.trim().isNotEmpty)
        ? Map<String, dynamic>.from(jsonDecode(req.body!) as Map)
        : <String, dynamic>{};

    if (path == '/api/v1/auth/login' && req.method == 'POST') {
      return _json(200, <String, dynamic>{
        'access_token': 'tok-alice-001',
        'user': <String, dynamic>{'id': 1, 'username': 'alice'},
        'server_config': serverConfigJson,
        'device_access_key': accessKey,
      });
    }

    final auth = req.headers[HttpHeaders.authorizationHeader] ?? '';
    if (auth != 'Bearer tok-alice-001') {
      return _json(401, <String, dynamic>{
        'error': 'UNAUTHORIZED',
        'message': '未授权',
      });
    }

    if (path == '/api/v1/bootstrap' && req.method == 'GET') {
      return _json(200, <String, dynamic>{
        'user': <String, dynamic>{'id': 1, 'username': 'alice'},
        'server_config': serverConfigJson,
        'devices': devices.values.map((d) => d.toJson()).toList(),
        'device_access_key': accessKey,
      });
    }

    if (path == '/api/v1/devices' && req.method == 'GET') {
      return _json(200, <String, dynamic>{
        'devices': devices.values.map((d) => d.toJson()).toList(),
      });
    }

    if (path == '/api/v1/devices/bind' && req.method == 'POST') {
      final peerId = (body['peer_id'] as String? ?? '').trim();
      final info = DeskLinkDeviceInfo(
        peerId: peerId,
        hostname: body['hostname'] as String? ?? 'Windows',
        alias: body['alias'] as String? ?? '',
        os: body['os'] as String? ?? 'windows',
        online: true,
        lastSeenAt: 1700000100,
        unattendedEnabled: body['unattended_enabled'] == true,
        boundAt: 1700000100,
        tailscaleIp: body['tailscale_ip'] as String? ?? '',
      );
      devices[peerId] = info;
      return _json(200, <String, dynamic>{'device': info.toJson()});
    }

    if (path == '/api/v1/devices/heartbeat' && req.method == 'POST') {
      heartbeatCalls++;
      if (return404OnHeartbeat) {
        return _json(404, <String, dynamic>{
          'error': 'DEVICE_NOT_FOUND',
          'message': '设备已被解绑',
        });
      }
      lastHeartbeatUnattended = body['unattended_enabled'] == true;
      final peerId = (body['peer_id'] as String? ?? '').trim();
      final existing = devices[peerId];
      final updated = (existing ??
              DeskLinkDeviceInfo(
                peerId: peerId,
                hostname: body['hostname'] as String? ?? 'Windows',
                alias: '',
                os: 'windows',
                online: true,
                lastSeenAt: 1700000200,
                unattendedEnabled: false,
                boundAt: 1700000100,
              ))
          .copyWith(
        online: true,
        unattendedEnabled: body['unattended_enabled'] == true,
        lastSeenAt: 1700000200,
      );
      devices[peerId] = updated;
      return _json(200, <String, dynamic>{'device': updated.toJson()});
    }

    if (path == '/api/v1/devices/unbind' && req.method == 'POST') {
      final peerId = (body['peer_id'] as String? ?? '').trim();
      unbindCalls.add(peerId);
      devices.remove(peerId);
      return _json(200, <String, dynamic>{'ok': true});
    }

    if (path == '/api/v1/auth/logout' && req.method == 'POST') {
      return _json(200, <String, dynamic>{'ok': true});
    }

    return _json(404, <String, dynamic>{'error': 'NOT_FOUND'});
  }

  DeskLinkHttpResponse _json(int status, Map<String, dynamic> data) {
    return DeskLinkHttpResponse(
      statusCode: status,
      headers: const <String, String>{'content-type': 'application/json'},
      body: jsonEncode(data),
    );
  }
}

void main() {
  group('Same-account passwordless access provisioning & lifecycle', () {
    test('login/bootstrap parse device_access_key without exposing in toString',
        () async {
      final backend = _PasswordlessFakeBackend();
      final client = backend.createClient();
      addTearDown(client.close);

      final loginRes = await client.login(username: 'alice', password: 'pw');
      expect(loginRes.deviceAccessKey, backend.accessKey);
      expect(loginRes.toString(), isNot(contains(backend.accessKey)));

      final bootRes = await client.bootstrap(loginRes.accessToken);
      expect(bootRes.deviceAccessKey, backend.accessKey);
      expect(bootRes.toString(), isNot(contains(backend.accessKey)));
    });

    test(
        'auto-provisions permanent password on bind, triggers heartbeat when '
        'unattended flips true, and stores non-reversible fingerprint only',
        () async {
      final backend = _PasswordlessFakeBackend();
      final bridge = _HostPasswordFakeBridge();
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);

      await store.login(username: 'alice', password: 'pw');
      expect(store.hasAccountPasswordlessAccess, isTrue);
      expect(store.deviceAccessKey, backend.accessKey);
      // Not bound yet -> host password must not be provisioned.
      expect(bridge.setPermanentPasswordCalls, isEmpty);
      expect(bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey), isEmpty);

      final bound = await store.bindCurrentHost(alias: 'My Workstation');
      expect(bridge.setPermanentPasswordCalls, <String>[backend.accessKey]);
      expect(bridge.currentPermanentPassword, backend.accessKey);
      expect(backend.heartbeatCalls, 1);
      expect(backend.lastHeartbeatUnattended, isTrue);
      expect(bound.unattendedEnabled, isTrue);

      final storedFp = bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey);
      expect(storedFp, isNotEmpty);
      expect(storedFp, isNot(contains(backend.accessKey)));
      expect(
        storedFp,
        DeskLinkAccountStore.computeAccountAccessKeyFingerprint(
          userId: '1',
          accessKey: backend.accessKey,
        ),
      );
    });

    test(
        'repairs approve-mode=click and verification-method=use-temporary-password '
        'during provisioning', () async {
      final backend = _PasswordlessFakeBackend();
      final bridge = _HostPasswordFakeBridge()
        ..options[kOptionApproveMode] = 'click'
        ..options[kOptionVerificationMethod] = kUseTemporaryPassword;
      backend.devices[bridge.myId] = DeskLinkDeviceInfo(
        peerId: bridge.myId,
        hostname: bridge.hostname,
        alias: 'Already Bound',
        os: 'windows',
        online: true,
        lastSeenAt: 1700000000,
        unattendedEnabled: false,
        boundAt: 1700000000,
      );

      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);

      await store.login(username: 'alice', password: 'pw');

      expect(bridge.options[kOptionApproveMode], isNull);
      expect(bridge.options[kOptionVerificationMethod], kUseBothPasswords);
      expect(bridge.currentPermanentPassword, backend.accessKey);
      expect(await bridge.isUnattendedEnabled(), isTrue);
    });

    test(
        'retries automatically on transient IPC failure without saving stale '
        'fingerprint, then skips once synced', () async {
      final backend = _PasswordlessFakeBackend();
      final bridge = _HostPasswordFakeBridge()
        ..failNextSetPermanentPassword = true;
      backend.devices[bridge.myId] = DeskLinkDeviceInfo(
        peerId: bridge.myId,
        hostname: bridge.hostname,
        alias: 'Retry PC',
        os: 'windows',
        online: true,
        lastSeenAt: 1700000000,
        unattendedEnabled: false,
        boundAt: 1700000000,
      );

      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);

      // Initial bootstrap attempts setPermanentPassword -> returns false.
      await store.login(username: 'alice', password: 'pw');
      expect(bridge.setPermanentPasswordCalls, <String>[backend.accessKey]);
      expect(bridge.currentPermanentPassword, isEmpty);
      expect(bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey), isEmpty);

      // Next heartbeat retries BEFORE reading isUnattendedEnabled().
      await store.sendHeartbeatNow();
      expect(bridge.setPermanentPasswordCalls.length, 2);
      expect(bridge.currentPermanentPassword, backend.accessKey);
      expect(bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey), isNotEmpty);
      expect(backend.lastHeartbeatUnattended, isTrue);

      // Subsequent refresh & heartbeat skip setPermanentPassword when synced.
      await store.refreshDevices();
      await store.sendHeartbeatNow();
      expect(bridge.setPermanentPasswordCalls.length, 2);

      // If permanent password is wiped externally, next refresh re-provisions.
      bridge.currentPermanentPassword = '';
      await store.refreshDevices();
      expect(bridge.setPermanentPasswordCalls.length, 3);
      expect(bridge.currentPermanentPassword, backend.accessKey);
    });

    test(
        'unbind revokes local permanent password and fingerprint only for '
        'local host managed by account access key', () async {
      final backend = _PasswordlessFakeBackend();
      final bridge = _HostPasswordFakeBridge();
      backend.devices['999888777'] = const DeskLinkDeviceInfo(
        peerId: '999888777',
        hostname: 'OTHER-PC',
        alias: 'Office PC',
        os: 'windows',
        online: true,
        lastSeenAt: 1700000000,
        unattendedEnabled: true,
        boundAt: 1700000000,
      );

      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);

      await store.login(username: 'alice', password: 'pw');
      await store.bindCurrentHost();
      expect(bridge.currentPermanentPassword, backend.accessKey);
      expect(bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey), isNotEmpty);

      // Unbinding a different device must NOT touch local host password.
      await store.unbindDevice('999888777');
      expect(bridge.currentPermanentPassword, backend.accessKey);
      expect(bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey), isNotEmpty);

      // Unbinding local host clears permanent password and fingerprint.
      await store.unbindDevice(bridge.myId);
      expect(bridge.currentPermanentPassword, isEmpty);
      expect(bridge.setPermanentPasswordCalls.last, '');
      expect(bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey), isEmpty);
      expect(store.isCurrentDeviceBound, isFalse);

      // If local host had a manual password (no fp stored), unbind preserves it.
      await store.logout();
      bridge.currentPermanentPassword = 'manual-user-pw';
      backend.accessKey = '';
      await store.login(username: 'alice', password: 'pw');
      await store.bindCurrentHost();
      expect(bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey), isEmpty);
      await store.unbindDevice(bridge.myId);
      expect(bridge.currentPermanentPassword, 'manual-user-pw');
    });

    test(
        'revokes account access key on heartbeat 404, remote unbind sync, '
        'orphaned scope cleanup, and preserves fingerprint if clear fails',
        () async {
      final backend = _PasswordlessFakeBackend();
      final bridge = _HostPasswordFakeBridge();
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(milliseconds: 50),
      );
      addTearDown(store.dispose);

      await store.login(username: 'alice', password: 'pw');
      await store.bindCurrentHost();
      expect(bridge.currentPermanentPassword, backend.accessKey);
      expect(store.isHeartbeatActive, isTrue);

      // 1) If setPermanentPassword('') fails, keep fingerprint so retry runs.
      bridge.failNextSetPermanentPassword = true;
      backend.return404OnHeartbeat = true;
      backend.devices.remove(bridge.myId);
      var notifyCount = 0;
      store.addListener(() => notifyCount++);
      await store.sendHeartbeatNow();
      expect(bridge.currentPermanentPassword, backend.accessKey);
      expect(bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey), isNotEmpty);
      expect(store.isCurrentDeviceBound, isFalse);
      expect(store.isHeartbeatActive, isFalse);
      expect(notifyCount, greaterThan(0));

      // 2) Re-sync after failure: !isCurrentDeviceBound + leftover fp revokes it.
      await store.refreshDevices();
      expect(bridge.currentPermanentPassword, isEmpty);
      expect(bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey), isEmpty);

      // 3) Orphaned scope cleanup during restoreSession with empty localPeerId.
      final orphanBridge = _HostPasswordFakeBridge()
        ..myId = ''
        ..currentPermanentPassword = 'stale-account-key'
        ..localOptions[kDeskLinkActiveScopeUserKey] = 'stale_user_scope'
        ..localOptions[kDeskLinkAccountAccessKeyFpKey] = 'fp1:deadbeef';
      final orphanStore = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: orphanBridge,
      );
      addTearDown(orphanStore.dispose);
      await orphanStore.initialize();
      expect(orphanBridge.currentPermanentPassword, isEmpty);
      expect(
        orphanBridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey),
        isEmpty,
      );

      // 4) login() switching away from orphaned scope with previousSession == null.
      final switchBridge = _HostPasswordFakeBridge()
        ..myId = ''
        ..currentPermanentPassword = 'stale-account-key-2'
        ..localOptions[kDeskLinkActiveScopeUserKey] = 'other_user_scope'
        ..localOptions[kDeskLinkAccountAccessKeyFpKey] = 'fp1:cafebabe';
      final switchStore = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: switchBridge,
      );
      addTearDown(switchStore.dispose);
      await switchStore.login(username: 'alice', password: 'pw');
      expect(switchBridge.currentPermanentPassword, isEmpty);
      expect(
        switchBridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey),
        isEmpty,
      );
    });

    test('resolveSameAccountConnectPassword enforces strict account isolation',
        () async {
      final backend = _PasswordlessFakeBackend();
      final ownedDevice = const DeskLinkDeviceInfo(
        peerId: '555666777',
        hostname: 'STUDIO-PC',
        alias: 'Studio',
        os: 'windows',
        online: true,
        lastSeenAt: 1700000000,
        unattendedEnabled: true,
        boundAt: 1700000000,
      );
      final foreignDevice = const DeskLinkDeviceInfo(
        peerId: '888999000',
        hostname: 'BOB-PC',
        alias: 'Bob',
        os: 'windows',
        online: true,
        lastSeenAt: 1700000000,
        unattendedEnabled: true,
        boundAt: 1700000000,
      );
      backend.devices[ownedDevice.peerId] = ownedDevice;

      // Test on Android controller as well: never sets host password locally,
      // but resolves same-account password for owned Windows devices.
      final bridge = _HostPasswordFakeBridge(
        isWindows: false,
        isAndroid: true,
        platformName: 'android',
      );
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);

      expect(store.resolveSameAccountConnectPassword(ownedDevice), isNull);

      await store.login(username: 'alice', password: 'pw');
      expect(bridge.setPermanentPasswordCalls, isEmpty);

      expect(
        store.resolveSameAccountConnectPassword(ownedDevice),
        backend.accessKey,
      );
      // Normalized peerId lookup works with whitespace too.
      expect(
        store.resolveSameAccountConnectPassword(
          ownedDevice.copyWith(peerId: '555 666 777'),
        ),
        backend.accessKey,
      );
      // Cross-account / unbound device strictly denied.
      expect(store.resolveSameAccountConnectPassword(foreignDevice), isNull);

      // Revoked immediately after unbind or logout.
      await store.unbindDevice(ownedDevice.peerId);
      expect(store.resolveSameAccountConnectPassword(ownedDevice), isNull);

      await store.logout();
      expect(store.hasAccountPasswordlessAccess, isFalse);
      expect(store.resolveSameAccountConnectPassword(ownedDevice), isNull);
    });

    test('persists deviceAccessKey across restoreSession and supports legacy blobs',
        () async {
      final backend = _PasswordlessFakeBackend();
      final bridge = _HostPasswordFakeBridge();
      const codec = FallbackSecureSessionCodec();

      // Legacy session blob without `device_access_key` field.
      final legacyPayload = jsonEncode(<String, dynamic>{
        'access_token': 'tok-alice-001',
        'user': <String, dynamic>{'id': 1, 'username': 'alice'},
        'server_config': backend.serverConfigJson,
        'auth_base_url': 'https://auth.desklink.internal:18443',
      });
      await bridge.setLocalOption(
        kDeskLinkAuthSessionKey,
        codec.encode(legacyPayload),
      );

      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: codec,
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );
      addTearDown(store.dispose);

      await store.initialize();
      expect(store.isAuthenticated, isTrue);
      // Backfilled from bootstrap and persisted.
      expect(store.deviceAccessKey, backend.accessKey);
      final encodedSession = bridge.getLocalOption(kDeskLinkAuthSessionKey);
      final decoded = jsonDecode(codec.decode(encodedSession)!) as Map;
      expect(decoded['device_access_key'], backend.accessKey);
    });
  });

  group('DeskLinkSettingsView passwordless badge UI', () {
    setUp(() {
      isTest = true;
    });

    tearDown(() {
      isTest = false;
    });

    testWidgets(
        'shows green passwordless badge and hides manual password button when '
        'bound with account access key and password set', (tester) async {
      final backend = _PasswordlessFakeBackend();
      final bridge = _HostPasswordFakeBridge();
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );

      try {
        await store.login(username: 'alice', password: 'pw');
        await store.bindCurrentHost(alias: 'Main PC');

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
                overrideInstalledLowerVersion: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('安全'));
        await tester.pumpAndSettle();

        expect(find.text('同账号免密直连'), findsOneWidget);
        expect(
          find.text('同一账号下的全部设备互相远控自动免密直连，无需输入密码'),
          findsOneWidget,
        );
        expect(find.text('已启用'), findsOneWidget);
        expect(find.text('无人值守访问密码'), findsOneWidget);
        expect(find.text('已设置访问密码'), findsOneWidget);
        expect(find.text('绑定后自动启用'), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        store.dispose();
      }
    });

    testWidgets(
        'keeps legacy manual password controls when unbound or password unset',
        (tester) async {
      final backend = _PasswordlessFakeBackend();
      final bridge = _HostPasswordFakeBridge();
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
      );

      try {
        await store.login(username: 'alice', password: 'pw');
        // Still unbound.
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
                overrideInstalledLowerVersion: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('安全'));
        await tester.pumpAndSettle();

        expect(find.text('已启用'), findsNothing);
        expect(find.text('绑定后自动启用'), findsOneWidget);
        expect(find.text('设置 / 修改密码'), findsOneWidget);
        expect(find.text('已设置访问密码'), findsOneWidget);

        // Bound, but permanent password not yet set on daemon.
        await store.bindCurrentHost(alias: 'Main PC');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DeskLinkSettingsView(
                accountStore: store,
                isAndroidPureController: false,
                overrideServiceStopped: false,
                overrideVideoConnCount: 0,
                overridePermanentPasswordSet: false,
                overrideInstalled: true,
                overrideInstalledLowerVersion: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('安全'));
        await tester.pumpAndSettle();

        expect(find.text('已启用'), findsNothing);
        expect(find.text('绑定后自动启用'), findsOneWidget);
        expect(find.text('未设置访问密码'), findsOneWidget);
        expect(find.text('设置 / 修改密码'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        store.dispose();
      }
    });
  });

  group('V6 Bug A — Android ConnectionPage / AndroidHomePanel passwordless connect',
      () {
    setUp(() {
      isTest = true;
    });

    tearDown(() {
      isTest = false;
    });

    testWidgets(
        'ConnectionPage Android home panel passes same-account deviceAccessKey '
        'and isSharedPassword=true on tap, and drops password for unbound/foreign peers',
        (tester) async {
      final backend = _PasswordlessFakeBackend();
      const ownedDevice = DeskLinkDeviceInfo(
        peerId: '555666777',
        hostname: 'STUDIO-PC',
        alias: 'Studio',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
      );
      const foreignDevice = DeskLinkDeviceInfo(
        peerId: '888999000',
        hostname: 'BOB-PC',
        alias: 'Bob',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
      );
      backend.devices[ownedDevice.peerId] = ownedDevice;

      var unbindDuringRoutePrep = false;
      late DeskLinkAccountStore store;
      final bridge = _HostPasswordFakeBridge(
        isWindows: false,
        isAndroid: true,
        platformName: 'android',
      );
      store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(hours: 1),
        setPeerOption: (id, key, value) async {
          if (unbindDuringRoutePrep) {
            unbindDuringRoutePrep = false;
            await store.unbindDevice(ownedDevice.peerId);
          }
        },
      );

      final recordedConnects = <({
        String peerId,
        String? password,
        bool? isSharedPassword,
        String? displayName,
      })>[];

      try {
        await store.login(username: 'alice', password: 'pw');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ConnectionPage.buildAndroidHomePanel(
                accountStore: store,
                overrideHbbsOnlineStates: const {'555666777': true},
                connectDispatcher: (
                  context,
                  peerId, {
                  password,
                  isSharedPassword,
                  displayName,
                }) {
                  recordedConnects.add((
                    peerId: peerId,
                    password: password,
                    isSharedPassword: isSharedPassword,
                    displayName: displayName,
                  ));
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // ConnectionPage must NOT override onConnectPeer with a password-dropping closure.
        final panel = tester.widget<AndroidHomePanel>(
          find.byType(AndroidHomePanel),
        );
        expect(panel.onConnectPeer, isNull);

        // 1) Same-account bound Windows PC -> card tap -> AndroidDeviceDetailPage -> 进入桌面
        // receives deviceAccessKey + isSharedPassword: true.
        await tester.tap(find.text('Studio'));
        await tester.pumpAndSettle();
        expect(find.byType(AndroidDeviceDetailPage), findsOneWidget);

        await tester.tap(find.text('进入桌面'));
        await tester.pumpAndSettle();

        expect(recordedConnects, hasLength(1));
        expect(recordedConnects.first.peerId, '555666777');
        expect(recordedConnects.first.password, backend.accessKey);
        expect(recordedConnects.first.isSharedPassword, isTrue);
        expect(recordedConnects.first.displayName, 'Studio');

        // 2) Cross-account / foreign device is strictly denied passwordless auth.
        expect(store.resolveSameAccountConnectPassword(foreignDevice), isNull);

        // 3) If peer becomes unbound before connect dispatch, password & isSharedPassword are null.
        unbindDuringRoutePrep = true;
        await tester.tap(find.text('进入桌面'));
        await tester.pumpAndSettle();

        expect(recordedConnects, hasLength(2));
        expect(recordedConnects.last.peerId, '555666777');
        expect(recordedConnects.last.password, isNull);
        expect(recordedConnects.last.isSharedPassword, isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        store.dispose();
      }
    });
  });

  group('V6 Bug B defense-in-depth — ImageModel RGBA validation & waitForFirstImage guard',
      () {
    setUp(() {
      isTest = true;
    });

    tearDown(() {
      isTest = false;
    });

    test(
        'rejects mismatched RGBA buffer lengths without crashing, preserves '
        'existing image, and only clears waitForFirstImage after a valid frame',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final binding = _RgbaGuardTestBinding();
      platformFFI.setBindingForTesting(binding);

      final ffi = FFI(const Uuid().v4obj());
      ffi.id = 'peer-rgba-guard';
      ffi.ffiModel.waitForFirstImage.value = true;
      ffi.ffiModel.waitForImageDialogShow.value = false;
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.add(
        Display()
          ..width = 2560
          ..height = 1440,
      );
      addTearDown(() {
        ffi.imageModel.disposeImage();
        ffi.inputModel.disposeMoveCoalescer();
        ffi.inputModel.disposeRelativeMouseMode();
        ffi.inputModel.disposeSideButtonTracking();
      });

      // Exact Bug B scenario: host display is 2560x1440 but decoder emits 1920x1080 RGBA.
      final mismatched1080p = Uint8List(1920 * 1080 * 4);
      final updatedMismatch = await ffi.handleRgbaFrame(0, mismatched1080p);
      expect(updatedMismatch, isFalse);
      expect(ffi.imageModel.image, isNull);
      expect(ffi.ffiModel.waitForFirstImage.value, isTrue);
      expect(binding.nextRgbaCalls, 1);

      // Missing/invalid display index must also reject cleanly.
      final updatedMissingDisplay = await ffi.handleRgbaFrame(1, Uint8List(16));
      expect(updatedMissingDisplay, isFalse);
      expect(ffi.imageModel.image, isNull);
      expect(ffi.ffiModel.waitForFirstImage.value, isTrue);
      expect(binding.nextRgbaCalls, 2);

      // Valid matching RGBA buffer decodes ui.Image and clears waitForFirstImage.
      ffi.ffiModel.pi.displays[0]
        ..width = 4
        ..height = 4;
      final valid4x4 = Uint8List(4 * 4 * 4);
      final updatedValid = await ffi.handleRgbaFrame(0, valid4x4);
      expect(updatedValid, isTrue);
      expect(ffi.imageModel.image, isNotNull);
      expect(ffi.imageModel.image!.width, 4);
      expect(ffi.imageModel.image!.height, 4);
      expect(ffi.ffiModel.waitForFirstImage.value, isFalse);
      expect(binding.nextRgbaCalls, 3);

      // Subsequent mismatched buffer must NOT corrupt or wipe the existing valid image.
      final existingImage = ffi.imageModel.image;
      final subsequentMismatch = Uint8List(2 * 2 * 4);
      final updatedSubsequentMismatch =
          await ffi.handleRgbaFrame(0, subsequentMismatch);
      expect(updatedSubsequentMismatch, isFalse);
      expect(ffi.imageModel.image, same(existingImage));
      expect(binding.nextRgbaCalls, 4);
    });
  });
}

class _RgbaGuardTestBinding extends Fake implements RustdeskImpl {
  int nextRgbaCalls = 0;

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
  bool isDisableAccount({dynamic hint}) => false;

  @override
  bool isDisableGroupPanel({dynamic hint}) => false;

  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  bool isOutgoingOnly({dynamic hint}) => false;

  @override
  Future<void> sessionSendMouse({
    required UuidValue sessionId,
    required String msg,
    dynamic hint,
  }) async {}

  @override
  void sessionNextRgba({
    required UuidValue sessionId,
    required int display,
    dynamic hint,
  }) {
    nextRgbaCalls++;
  }

  @override
  Future<String?> sessionGetViewStyle({
    required UuidValue sessionId,
    dynamic hint,
  }) async =>
      kRemoteViewStyleAdaptive;

  @override
  Future<String?> sessionGetScrollStyle({
    required UuidValue sessionId,
    dynamic hint,
  }) async =>
      kRemoteScrollStyleAuto;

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
      '';
}
