import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_settings_view.dart';
import 'package:flutter_hbb/desklink/desklink_tailscale.dart';
import 'package:flutter_test/flutter_test.dart';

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

class _TailscaleRecordingTransport implements DeskLinkHttpTransport {
  final Future<DeskLinkHttpResponse> Function(DeskLinkHttpRequest req) handler;

  _TailscaleRecordingTransport(this.handler);

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) =>
      handler(request);

  @override
  void close() {}
}

class _TailscaleFakeBridge
    implements DeskLinkLocalBridge, DeskLinkPeerOptionBridge {
  @override
  bool isWindows;
  @override
  bool isAndroid;
  @override
  String platformName;

  String myId = '100200300';
  String uuid = 'uuid-ts-host-001';
  String hostname = 'TS-WIN-HOST';
  bool unattendedEnabled = true;

  Map<String, String> options = <String, String>{};
  final Map<String, String> localOptions = <String, String>{};
  List<String> favs = <String>[];
  final Map<String, Map<String, String>> peers =
      <String, Map<String, String>>{};
  String lastRemoteId = '';

  final List<({String id, String key, String value})> setPeerOptionCalls =
      <({String id, String key, String value})>[];

  _TailscaleFakeBridge({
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
    final entry = peers.putIfAbsent(id, () => <String, String>{});
    if (alias.isEmpty) {
      entry.remove('alias');
    } else {
      entry['alias'] = alias;
    }
  }

  @override
  Future<void> setPeerOption(String id, String key, String value) async {
    setPeerOptionCalls.add((id: id, key: key, value: value));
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

class _TailscaleFakeBackend {
  final Map<String, DeskLinkDeviceInfo> devices =
      <String, DeskLinkDeviceInfo>{};
  final List<String> recordedBindTailscaleIps = <String>[];
  final List<String> recordedHeartbeatTailscaleIps = <String>[];

  final Map<String, dynamic> serverConfigJson = <String, dynamic>{
    'id_server': '192.0.2.10',
    'relay_server': '',
    'key': base64Encode(List<int>.generate(32, (i) => (i * 5 + 7) & 0xff)),
    'api_server': '',
  };

  DeskLinkAccountClient createClient() {
    return DeskLinkAccountClient(
      baseUrl: 'https://auth.desklink.internal:18443',
      transport: _TailscaleRecordingTransport(_handle),
    );
  }

  Future<DeskLinkHttpResponse> _handle(DeskLinkHttpRequest req) async {
    final path = req.uri.path;
    final body = (req.body != null && req.body!.trim().isNotEmpty)
        ? Map<String, dynamic>.from(jsonDecode(req.body!) as Map)
        : <String, dynamic>{};

    if (path == '/api/v1/auth/login' && req.method == 'POST') {
      return _json(200, {
        'access_token': 'tok_ts_alice',
        'user': {'id': 1, 'username': 'alice'},
        'server_config': serverConfigJson,
      });
    }

    if (path == '/api/v1/auth/logout' && req.method == 'POST') {
      return _json(200, {'ok': true});
    }

    if (path == '/api/v1/bootstrap' && req.method == 'GET') {
      return _json(200, {
        'user': {'id': 1, 'username': 'alice'},
        'server_config': serverConfigJson,
        'devices': devices.values.map((d) => d.toJson()).toList(),
      });
    }

    if (path == '/api/v1/devices' && req.method == 'GET') {
      return _json(200, {
        'devices': devices.values.map((d) => d.toJson()).toList(),
      });
    }

    if (path == '/api/v1/devices/bind' && req.method == 'POST') {
      final peerId = (body['peer_id'] as String? ?? '').trim();
      final hostname = (body['hostname'] as String? ?? '').trim();
      final alias = (body['alias'] as String? ?? '').trim();
      final tsIp = (body['tailscale_ip'] as String? ?? '').trim();
      recordedBindTailscaleIps.add(tsIp);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final info = DeskLinkDeviceInfo(
        peerId: peerId,
        hostname: hostname,
        alias: alias,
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
      final prev = devices[peerId];
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final updated = (prev ??
              DeskLinkDeviceInfo(
                peerId: peerId,
                hostname: 'TS-WIN-HOST',
                alias: '',
                os: 'windows',
                online: true,
                lastSeenAt: now,
                unattendedEnabled: true,
                boundAt: now,
              ))
          .copyWith(
        online: true,
        lastSeenAt: now,
        tailscaleIp: tsIp,
      );
      devices[peerId] = updated;
      return _json(200, {'ok': true, 'device': updated.toJson()});
    }

    if (path == '/api/v1/devices/offline' && req.method == 'POST') {
      return _json(200, {'ok': true});
    }

    if (path == '/api/v1/devices/unbind' && req.method == 'POST') {
      devices.remove((body['peer_id'] as String? ?? '').trim());
      return _json(200, {'ok': true, 'deleted': true});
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

void main() {
  setUp(() {
    isTest = true;
  });

  tearDown(() {
    isTest = false;
  });

  group('isDeskLinkTailscaleIpv4 & detector', () {
    test('accepts 100.64.0.0/10 CGNAT addresses and rejects others', () {
      for (final valid in const [
        '100.64.0.0',
        '100.64.0.1',
        '100.99.42.17',
        '100.127.255.255',
        ' 100.88.1.2 ',
      ]) {
        expect(
          isDeskLinkTailscaleIpv4(valid),
          isTrue,
          reason: 'Expected $valid to be accepted as Tailscale IPv4',
        );
      }

      for (final invalid in const [
        '',
        '   ',
        '100.63.255.255',
        '100.128.0.0',
        '192.168.1.10',
        '10.0.0.5',
        '172.16.0.1',
        '100.064.0.1',
        '100.64.0',
        '100.64.0.256',
        '100.64.-1.1',
        '100.64.0.1.2',
        'fd7a:115c:a1e0::1',
      ]) {
        expect(
          isDeskLinkTailscaleIpv4(invalid),
          isFalse,
          reason: 'Expected $invalid to be rejected',
        );
      }
    });

    test('selectPreferredDeskLinkTailscaleIpv4 prioritizes tailscale/tunnel adapters',
        () {
      final genericFirst = [
        _FakeNetworkInterface(
          name: 'eth0',
          addresses: [
            InternetAddress('192.168.1.12'),
            InternetAddress('100.80.1.1'),
          ],
        ),
        _FakeNetworkInterface(
          name: 'utun4',
          addresses: [InternetAddress('100.90.2.2')],
        ),
        _FakeNetworkInterface(
          name: 'Tailscale Tunnel',
          addresses: [InternetAddress('100.101.3.3')],
        ),
      ];
      expect(selectPreferredDeskLinkTailscaleIpv4(genericFirst), '100.101.3.3');

      final tunnelFallback = [
        _FakeNetworkInterface(
          name: 'wlan0',
          addresses: [InternetAddress('100.80.1.1')],
        ),
        _FakeNetworkInterface(
          name: 'wg0',
          addresses: [InternetAddress('100.91.2.2')],
        ),
      ];
      expect(selectPreferredDeskLinkTailscaleIpv4(tunnelFallback), '100.91.2.2');
    });

    test('DeskLinkTailscaleDetector validates override and never throws',
        () async {
      const validDetector = DeskLinkTailscaleDetector(
        detectOverride: _returnValidTailscaleIp,
      );
      expect(await validDetector.detectLocalIpv4(), '100.72.11.5');

      final invalidDetector = DeskLinkTailscaleDetector(
        detectOverride: () async => '192.168.50.1',
      );
      expect(await invalidDetector.detectLocalIpv4(), '');

      final throwingDetector = DeskLinkTailscaleDetector(
        detectOverride: () async => throw StateError('probe failure'),
      );
      expect(await throwingDetector.detectLocalIpv4(), '');
    });
  });

  group('DeskLinkDeviceInfo tailscaleIp JSON roundtrip', () {
    test('roundtrips tailscale_ip and evaluates hasTailscaleIp strictly', () {
      final parsed = DeskLinkDeviceInfo.fromJson(const {
        'peer_id': '111222333',
        'hostname': 'WORKSTATION',
        'alias': '主力机',
        'os': 'windows',
        'online': true,
        'last_seen_at': 1765000100,
        'unattended_enabled': true,
        'bound_at': 1765000000,
        'tailscale_ip': ' 100.105.22.8 ',
      });

      expect(parsed.tailscaleIp, '100.105.22.8');
      expect(parsed.hasTailscaleIp, isTrue);

      final encoded = parsed.toJson();
      expect(encoded['tailscale_ip'], '100.105.22.8');
      final reparsed = DeskLinkDeviceInfo.fromJson(encoded);
      expect(reparsed, parsed);
      expect(reparsed.hashCode, parsed.hashCode);

      final nonTailscale = parsed.copyWith(tailscaleIp: '192.168.1.8');
      expect(nonTailscale.hasTailscaleIp, isFalse);
      expect(nonTailscale == parsed, isFalse);

      final omitted = DeskLinkDeviceInfo.fromJson(const {
        'peer_id': '222333444',
        'hostname': 'NO-TS',
        'os': 'windows',
      });
      expect(omitted.tailscaleIp, '');
      expect(omitted.hasTailscaleIp, isFalse);
    });
  });

  group('DeskLinkAccountStore Tailscale routing & logout cleanup', () {
    test(
        'preparePeerDirectRoute writes and clears desklink-tailscale-ip and clears on logout',
        () async {
      final backend = _TailscaleFakeBackend();
      final bridge = _TailscaleFakeBridge(isWindows: true, isAndroid: false);
      var currentLocalTsIp = '100.64.10.2';

      backend.devices['111222333'] = const DeskLinkDeviceInfo(
        peerId: '111222333',
        hostname: 'DEV-TS',
        alias: '加速主机',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
        tailscaleIp: '100.99.8.7',
      );
      backend.devices['222333444'] = const DeskLinkDeviceInfo(
        peerId: '222333444',
        hostname: 'DEV-RELAY',
        alias: '中继主机',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
        tailscaleIp: '',
      );

      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        tailscaleDetector: DeskLinkTailscaleDetector(
          detectOverride: () async => currentLocalTsIp,
        ),
      );
      addTearDown(store.dispose);

      await store.login(username: 'alice', password: 'alice-secret');
      expect(store.isTailscaleReady, isTrue);
      expect(store.localTailscaleIp, '100.64.10.2');

      // Bind & heartbeat report detected Tailscale IP.
      await store.bindCurrentHost(alias: '本机');
      expect(backend.recordedBindTailscaleIps, ['100.64.10.2']);
      currentLocalTsIp = '100.64.10.9';
      await store.sendHeartbeatNow();
      expect(backend.recordedHeartbeatTailscaleIps, ['100.64.10.9']);

      // 1) Peer with valid Tailscale IP -> writes desklink-tailscale-ip.
      await store.preparePeerDirectRoute(const DeskLinkDeviceInfo(
        peerId: '111 222 333',
        hostname: 'DEV-TS',
        alias: '',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
        tailscaleIp: '100.99.8.7',
      ));
      expect(bridge.peers['111222333']?[kDeskLinkTailscaleIpOption],
          '100.99.8.7');

      // 2) Peer without Tailscale IP -> clears stale peer option.
      await store.preparePeerDirectRoute(const DeskLinkDeviceInfo(
        peerId: '111222333',
        hostname: 'DEV-TS',
        alias: '',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
        tailscaleIp: '',
      ));
      expect(
        bridge.peers['111222333']?.containsKey(kDeskLinkTailscaleIpOption),
        isFalse,
      );

      // 3) Local Tailscale drops offline -> clears peer option even when peer has IP.
      await store.preparePeerDirectRoute(const DeskLinkDeviceInfo(
        peerId: '111222333',
        hostname: 'DEV-TS',
        alias: '',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
        tailscaleIp: '100.99.8.7',
      ));
      expect(bridge.peers['111222333']?[kDeskLinkTailscaleIpOption],
          '100.99.8.7');

      currentLocalTsIp = '';
      await store.preparePeerDirectRoute(const DeskLinkDeviceInfo(
        peerId: '111222333',
        hostname: 'DEV-TS',
        alias: '',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
        tailscaleIp: '100.99.8.7',
      ));
      expect(store.isTailscaleReady, isFalse);
      expect(
        bridge.peers['111222333']?.containsKey(kDeskLinkTailscaleIpOption),
        isFalse,
      );

      // 4) Logout clears desklink-tailscale-ip for all bound/known peers.
      currentLocalTsIp = '100.64.10.9';
      await store.preparePeerDirectRoute(const DeskLinkDeviceInfo(
        peerId: '111222333',
        hostname: 'DEV-TS',
        alias: '',
        os: 'windows',
        online: true,
        lastSeenAt: 1765000000,
        unattendedEnabled: true,
        boundAt: 1765000000,
        tailscaleIp: '100.99.8.7',
      ));
      bridge.setPeerOptionCalls.clear();
      await store.logout();
      expect(
        bridge.setPeerOptionCalls.any(
          (c) =>
              c.id == '111222333' &&
              c.key == kDeskLinkTailscaleIpOption &&
              c.value == '',
        ),
        isTrue,
      );
      expect(
        bridge.peers['111222333']?[kDeskLinkTailscaleIpOption],
        isNull,
      );
    });
  });

  group('Settings 网络 tab hides raw Tailscale/IP inputs in Windows and Android modes',
      () {
    testWidgets(
        'renders 智能直连引擎 (自动直连 / 中继) and zero Tailscale/TextField inputs in Windows and Android modes',
        (tester) async {
      Future<void> pumpSettings({
        required String localTsIp,
        required bool isAndroidPureController,
      }) async {
        final backend = _TailscaleFakeBackend();
        final bridge = _TailscaleFakeBridge(
          isWindows: !isAndroidPureController,
          isAndroid: isAndroidPureController,
        );
        final store = DeskLinkAccountStore(
          client: backend.createClient(),
          sessionCodec: const FallbackSecureSessionCodec(),
          bridge: bridge,
          tailscaleDetector: DeskLinkTailscaleDetector(
            detectOverride: () async => localTsIp,
          ),
        );
        addTearDown(store.dispose);
        await store.login(username: 'alice', password: 'alice-secret');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DeskLinkSettingsView(
                accountStore: store,
                isAndroidPureController: isAndroidPureController,
                overrideServiceStopped: false,
                overrideVideoConnCount: 0,
                overridePermanentPasswordSet: true,
                overrideInstalled: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('网络'));
        await tester.pumpAndSettle();
      }

      // Windows - Network tab shows auto direct/relay summary without Tailscale/IP clutter
      await pumpSettings(
        localTsIp: '100.77.88.99',
        isAndroidPureController: false,
      );
      expect(find.text('智能直连引擎'), findsOneWidget);
      expect(find.text('自动直连 / 中继'), findsOneWidget);
      expect(find.text('默认开启统计浮窗'), findsOneWidget);
      expect(find.textContaining('Tailscale'), findsNothing);
      expect(find.textContaining('100.77.88.99'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(tester.takeException(), isNull);

      // Android pure controller - Network tab shows real Tailscale status + 重新检测 and zero inputs
      await pumpSettings(
        localTsIp: '100.77.88.99',
        isAndroidPureController: true,
      );
      expect(find.text('智能直连引擎'), findsOneWidget);
      expect(find.text('自动直连 / 中继'), findsOneWidget);
      expect(find.text('Tailscale 组网状态'), findsOneWidget);
      expect(find.textContaining('100.77.88.99'), findsOneWidget);
      expect(find.text('重新检测'), findsOneWidget);
      expect(find.text('默认开启统计浮窗'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

Future<String> _returnValidTailscaleIp() async => '100.72.11.5';
