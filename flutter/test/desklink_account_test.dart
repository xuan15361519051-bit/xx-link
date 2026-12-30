import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_auth_config.dart';
import 'package:flutter_hbb/desklink/desklink_build_config.dart';
import 'package:flutter_hbb/desklink/desklink_tailscale.dart';
import 'package:flutter_hbb/desklink/server_config_tester.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingTransport implements DeskLinkHttpTransport {
  final List<DeskLinkHttpRequest> requests = <DeskLinkHttpRequest>[];
  final Future<DeskLinkHttpResponse> Function(DeskLinkHttpRequest req) handler;

  _RecordingTransport(this.handler);

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) async {
    requests.add(request);
    return handler(request);
  }

  @override
  void close() {}
}

class _FakeLocalBridge implements DeskLinkLocalBridge {
  @override
  bool isWindows;
  @override
  bool isAndroid;
  @override
  String platformName;

  String myId;
  String uuid;
  String hostname;
  bool unattendedEnabled;

  // Simulates untouched DeskLink.toml host identity & permanent password.
  String hostPermanentPasswordHash = 'perm_hash_v1_preserved';

  Map<String, String> options = <String, String>{};
  final Map<String, String> localOptions = <String, String>{};
  List<String> favs = <String>[];
  final Map<String, Map<String, String>> peers =
      <String, Map<String, String>>{};
  final Set<String> peersWithPassword = <String>{};
  String lastRemoteId = '';

  final List<String> setOptionsCalls = <String>[];
  final List<String> forgottenPasswordIds = <String>[];
  final List<String> removedPeerIds = <String>[];
  int clearRemoteIdCalls = 0;

  _FakeLocalBridge({
    this.isWindows = true,
    this.isAndroid = false,
    this.platformName = 'windows',
    this.myId = '100200300',
    this.uuid = 'uuid-host-001',
    this.hostname = 'DEV-WORKSTATION',
    this.unattendedEnabled = true,
  });

  @override
  Future<String> getOptionsJson() async => jsonEncode(options);

  @override
  Future<void> setOptionsJson(String json) async {
    setOptionsCalls.add(json);
    final decoded = jsonDecode(json) as Map<String, dynamic>;
    options = decoded.map((k, v) => MapEntry(k, '$v'));
  }

  @override
  String getLocalOption(String key) => localOptions[key] ?? '';

  int sessionWrites = 0;

  @override
  Future<void> setLocalOption(String key, String value) async {
    if (key == kDeskLinkAuthSessionKey) sessionWrites++;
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
  Future<String> loadRecentPeersJson() async {
    final list = peers.entries
        .map((e) => <String, String>{
              'id': e.key,
              'alias': e.value['alias'] ?? '',
              'hostname': e.value['hostname'] ?? '',
              'username': e.value['username'] ?? '',
              'platform': e.value['platform'] ?? 'Windows',
            })
        .toList(growable: false);
    return jsonEncode(list);
  }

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
  Future<void> forgetPassword(String id) async {
    forgottenPasswordIds.add(id);
    peersWithPassword.remove(id);
  }

  @override
  Future<void> removePeer(String id) async {
    removedPeerIds.add(id);
    peers.remove(id);
  }

  @override
  Future<String> getLastRemoteId() async => lastRemoteId;

  @override
  Future<void> clearRemoteId() async {
    clearRemoteIdCalls++;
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

class _FakeAuthBackend {
  final Map<String, ({int id, String username, String password})> users = {
    'alice': (id: 1, username: 'alice', password: 'alice-secret-password'),
    'bob': (id: 2, username: 'bob', password: 'bob-secret-password'),
  };

  final Map<String, String> tokens = <String, String>{};
  final Set<String> revokedTokens = <String>{};
  final Map<String, ({int ownerId, String deviceUuid, DeskLinkDeviceInfo info})>
      devices =
      <String, ({int ownerId, String deviceUuid, DeskLinkDeviceInfo info})>{};

  Map<String, dynamic> serverConfigJson = <String, dynamic>{
    'id_server': '192.0.2.10',
    'relay_server': '',
    'key': base64Encode(List<int>.generate(32, (i) => (i * 11 + 5) & 0xff)),
    'api_server': '',
  };

  bool failBootstrapWith500 = false;
  int bootstrapCalls = 0;
  final firstHeartbeat = Completer<void>();
  final List<({String token, String peerId, String deviceUuid})> offlineCalls =
      [];
  final List<String> logoutTokens = <String>[];
  int _tokenCounter = 0;

  DeskLinkAccountClient createClient({
    String baseUrl = 'https://auth.desklink.internal:18443',
  }) {
    return DeskLinkAccountClient(
      baseUrl: baseUrl,
      transport: _RecordingTransport(handle),
    );
  }

  Future<DeskLinkHttpResponse> handle(DeskLinkHttpRequest req) async {
    final path = req.uri.path;
    final body = (req.body != null && req.body!.trim().isNotEmpty)
        ? Map<String, dynamic>.from(jsonDecode(req.body!) as Map)
        : <String, dynamic>{};

    if (path == '/api/v1/health' && req.method == 'GET') {
      return _json(200, <String, dynamic>{'ok': true, 'version': '2.0.0'});
    }

    if (path == '/api/v1/auth/login' && req.method == 'POST') {
      final username = (body['username'] as String? ?? '').trim();
      final password = body['password'] as String? ?? '';
      final user = users[username];
      if (user == null || user.password != password) {
        return _json(401, <String, dynamic>{
          'error': 'INVALID_CREDENTIALS',
          'message': '用户名或密码错误',
        });
      }
      final token = 'tok_${user.username}_${++_tokenCounter}';
      tokens[token] = user.username;
      return _json(200, <String, dynamic>{
        'access_token': token,
        'user': <String, dynamic>{'id': user.id, 'username': user.username},
        'server_config': serverConfigJson,
      });
    }

    final authHeader = req.headers[HttpHeaders.authorizationHeader] ?? '';
    if (!authHeader.startsWith('Bearer ')) {
      return _json(401, <String, dynamic>{
        'error': 'UNAUTHORIZED',
        'message': '缺少访问令牌',
      });
    }
    final token = authHeader.substring('Bearer '.length).trim();
    final username = tokens[token];
    if (username == null || revokedTokens.contains(token)) {
      return _json(401, <String, dynamic>{
        'error': 'UNAUTHORIZED',
        'message': '会话已失效',
      });
    }
    final user = users[username]!;

    if (path == '/api/v1/auth/logout' && req.method == 'POST') {
      logoutTokens.add(token);
      revokedTokens.add(token);
      tokens.remove(token);
      return _json(200, <String, dynamic>{'ok': true});
    }

    if (path == '/api/v1/bootstrap' && req.method == 'GET') {
      bootstrapCalls++;
      if (failBootstrapWith500) {
        return _json(500, <String, dynamic>{
          'error': 'BOOTSTRAP_UNAVAILABLE',
          'message': '配置中心暂不可用',
        });
      }
      return _json(200, <String, dynamic>{
        'user': <String, dynamic>{'id': user.id, 'username': user.username},
        'server_config': serverConfigJson,
        'devices': _devicesForUser(user.id).map((d) => d.toJson()).toList(),
      });
    }

    if (path == '/api/v1/config' && req.method == 'GET') {
      return _json(200, <String, dynamic>{
        ...serverConfigJson,
        'updated_at': 1765000000,
      });
    }

    if (path == '/api/v1/devices' && req.method == 'GET') {
      return _json(200, <String, dynamic>{
        'devices': _devicesForUser(user.id).map((d) => d.toJson()).toList(),
      });
    }

    if (path == '/api/v1/devices/bind' && req.method == 'POST') {
      final peerId = (body['peer_id'] as String? ?? '').trim();
      final deviceUuid = (body['device_uuid'] as String? ?? '').trim();
      final hostname = (body['hostname'] as String? ?? '').trim();
      final os = (body['os'] as String? ?? '').trim();
      final alias = (body['alias'] as String? ?? '').trim();
      final unattended = body['unattended_enabled'] == true;

      if (os.toLowerCase() != 'windows' || peerId.isEmpty || deviceUuid.isEmpty) {
        return _json(400, <String, dynamic>{
          'error': 'INVALID_BIND_REQUEST',
          'message': '仅支持绑定有效 Windows 设备',
        });
      }

      for (final entry in devices.entries) {
        if ((entry.key == peerId || entry.value.deviceUuid == deviceUuid) &&
            entry.value.ownerId != user.id) {
          return _json(409, <String, dynamic>{
            'error': 'DEVICE_OWNED_BY_OTHER_ACCOUNT',
            'message': '该设备已绑定至其他账号，无法占用',
          });
        }
      }

      final existing = devices[peerId];
      final effectiveAlias = alias.isNotEmpty
          ? alias
          : (existing != null ? existing.info.alias : '');
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final info = DeskLinkDeviceInfo(
        peerId: peerId,
        hostname: hostname,
        alias: effectiveAlias,
        os: 'windows',
        online: true,
        lastSeenAt: now,
        unattendedEnabled: unattended,
        boundAt: existing?.info.boundAt ?? now,
      );
      devices[peerId] = (ownerId: user.id, deviceUuid: deviceUuid, info: info);
      return _json(200, <String, dynamic>{'ok': true, 'device': info.toJson()});
    }

    if (path == '/api/v1/devices/unbind' && req.method == 'POST') {
      final peerId = (body['peer_id'] as String? ?? '').trim();
      final existing = devices[peerId];
      if (existing != null && existing.ownerId != user.id) {
        return _json(403, <String, dynamic>{
          'error': 'FORBIDDEN',
          'message': '无权解绑其他账号的设备',
        });
      }
      final removed = devices.remove(peerId) != null;
      return _json(200, <String, dynamic>{'ok': true, 'deleted': removed});
    }

    if (path.startsWith('/api/v1/devices/') && req.method == 'PATCH') {
      final peerId = Uri.decodeComponent(
        path.substring('/api/v1/devices/'.length),
      );
      final existing = devices[peerId];
      if (existing == null || existing.ownerId != user.id) {
        return _json(404, <String, dynamic>{
          'error': 'DEVICE_NOT_FOUND',
          'message': '未找到设备',
        });
      }
      final newAlias = (body['alias'] as String? ?? '').trim();
      final updated = existing.info.copyWith(alias: newAlias);
      devices[peerId] = (
        ownerId: existing.ownerId,
        deviceUuid: existing.deviceUuid,
        info: updated,
      );
      return _json(
          200, <String, dynamic>{'ok': true, 'device': updated.toJson()});
    }

    if (path == '/api/v1/devices/heartbeat' && req.method == 'POST') {
      if (!firstHeartbeat.isCompleted) firstHeartbeat.complete();
      final peerId = (body['peer_id'] as String? ?? '').trim();
      final deviceUuid = (body['device_uuid'] as String? ?? '').trim();
      final hostname = (body['hostname'] as String? ?? '').trim();
      final unattended = body['unattended_enabled'] == true;
      final existing = devices[peerId];
      if (existing == null ||
          existing.ownerId != user.id ||
          existing.deviceUuid != deviceUuid) {
        return _json(404, <String, dynamic>{
          'error': 'DEVICE_NOT_FOUND',
          'message': '未找到绑定设备',
        });
      }
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final updated = existing.info.copyWith(
        hostname: hostname.isNotEmpty ? hostname : existing.info.hostname,
        online: true,
        lastSeenAt: now,
        unattendedEnabled: unattended,
      );
      devices[peerId] = (
        ownerId: existing.ownerId,
        deviceUuid: existing.deviceUuid,
        info: updated,
      );
      return _json(
          200, <String, dynamic>{'ok': true, 'device': updated.toJson()});
    }

    if (path == '/api/v1/devices/offline' && req.method == 'POST') {
      final peerId = (body['peer_id'] as String? ?? '').trim();
      final deviceUuid = (body['device_uuid'] as String? ?? '').trim();
      offlineCalls.add((token: token, peerId: peerId, deviceUuid: deviceUuid));
      final existing = devices[peerId];
      if (existing != null &&
          existing.ownerId == user.id &&
          existing.deviceUuid == deviceUuid) {
        devices[peerId] = (
          ownerId: existing.ownerId,
          deviceUuid: existing.deviceUuid,
          info: existing.info.copyWith(online: false, lastSeenAt: 0),
        );
      }
      return _json(200, <String, dynamic>{'ok': true});
    }

    return _json(404, <String, dynamic>{'error': 'NOT_FOUND'});
  }

  List<DeskLinkDeviceInfo> _devicesForUser(int ownerId) => devices.values
      .where((e) => e.ownerId == ownerId)
      .map((e) => e.info)
      .toList(growable: false);

  DeskLinkHttpResponse _json(int status, Map<String, dynamic> payload) {
    return DeskLinkHttpResponse(
      statusCode: status,
      headers: const <String, String>{
        HttpHeaders.contentTypeHeader: 'application/json',
      },
      body: jsonEncode(payload),
    );
  }
}

void main() {
  final validKey =
      base64Encode(List<int>.generate(32, (index) => (index * 13 + 7) & 0xff));

  group('DeskLinkAuthConfig', () {
    test('exposes secure defaults and enforces HTTPS on non-loopback hosts', () {
      expect(kDeskLinkAuthBaseUrl, const String.fromEnvironment('DESKLINK_AUTH_BASE_URL'));
      expect(kDeskLinkAllowLocalSelfSignedTls, isFalse);

      expect(
        DeskLinkAuthConfig.validateBaseUrl('https://auth.example.com:18443/'),
        Uri.parse('https://auth.example.com:18443'),
      );
      expect(
        DeskLinkAuthConfig.validateBaseUrl('http://127.0.0.1:18443/'),
        Uri.parse('http://127.0.0.1:18443'),
      );
      expect(
        DeskLinkAuthConfig.validateBaseUrl('http://localhost:18443'),
        Uri.parse('http://localhost:18443'),
      );
      expect(
        DeskLinkAuthConfig.validateBaseUrl('http://[::1]:18443'),
        Uri.parse('http://[::1]:18443'),
      );

      for (final badUrl in [
        'http://192.0.2.10:18443',
        'http://auth.desklink.example.com',
        'http://127.0.0.2:18443',
        'ftp://127.0.0.1:18443',
        '',
      ]) {
        expect(
          () => DeskLinkAuthConfig.validateBaseUrl(badUrl),
          throwsA(isA<DeskLinkAuthConfigException>()),
          reason: 'Expected $badUrl to be rejected',
        );
      }
    });

    test('resolves subpath endpoints from a configured auth server',
        () {
      final config = DeskLinkAuthConfig.fromEnvironment(
        baseUrl: 'https://auth.example.org/xx-link',
      );
      expect(config.allowLocalSelfSignedTls, isFalse);
      expect(
        config.resolveEndpoint('/api/v1/auth/login'),
        Uri.parse('https://auth.example.org/xx-link/api/v1/auth/login'),
      );
    });

    if (DeskLinkBuildConfig.manualOnly) {
      test('manual connections keep explicitly saved servers across restart', () async {
        final bridge = _FakeLocalBridge();
        final saved = <String, String>{
          'custom-rendezvous-server': 'id.example.org',
          'relay-server': 'relay.example.org',
          'key': validKey,
        };
        bridge.options = Map.of(saved);
        for (var launch = 0; launch < 2; launch++) {
          final store = DeskLinkAccountStore(bridge: bridge);
          await store.initialize();
          expect(store.isInitialized, isTrue);
          expect(store.isAuthenticated, isFalse);
          expect(store.isHeartbeatActive, isFalse);
          await store.logout();
          expect(bridge.options, saved);
          store.dispose();
        }
      });
    }

    test('only accepts self-signed certs for loopback hosts when opted in', () {
      expect(
        DeskLinkAuthConfig.shouldAcceptBadCertificate(
          host: '127.0.0.1',
          allowLocalSelfSignedTls: false,
        ),
        isFalse,
      );
      expect(
        DeskLinkAuthConfig.shouldAcceptBadCertificate(
          host: 'localhost',
          allowLocalSelfSignedTls: false,
        ),
        isFalse,
      );
      expect(
        DeskLinkAuthConfig.shouldAcceptBadCertificate(
          host: '::1',
          allowLocalSelfSignedTls: false,
        ),
        isFalse,
      );

      expect(
        DeskLinkAuthConfig.shouldAcceptBadCertificate(
          host: '127.0.0.1',
          allowLocalSelfSignedTls: true,
        ),
        isTrue,
      );
      expect(
        DeskLinkAuthConfig.shouldAcceptBadCertificate(
          host: 'localhost',
          allowLocalSelfSignedTls: true,
        ),
        isTrue,
      );
      expect(
        DeskLinkAuthConfig.shouldAcceptBadCertificate(
          host: '[::1]',
          allowLocalSelfSignedTls: true,
        ),
        isTrue,
      );
      expect(
        DeskLinkAuthConfig.shouldAcceptBadCertificate(
          host: '192.0.2.10',
          allowLocalSelfSignedTls: true,
        ),
        isFalse,
      );
      expect(
        DeskLinkAuthConfig.shouldAcceptBadCertificate(
          host: 'auth.example.com',
          allowLocalSelfSignedTls: true,
        ),
        isFalse,
      );
    });
  });

  group('AutoServerConfig validation & probing', () {
    test('rejects missing, null, or non-String relay_server without deriving 21117',
        () {
      final missingRelay = ServerConfigValidator.validateAutoConfigPayload({
        'id_server': '192.0.2.10',
        'key': validKey,
        'api_server': '',
      });
      expect(missingRelay.isValid, isFalse);
      expect(missingRelay.config, isNull);
      expect(missingRelay.relayEndpoint, isNull);
      expect(missingRelay.error, contains('relay_server'));

      final nullRelay = ServerConfigValidator.validateAutoConfigPayload({
        'id_server': '192.0.2.10',
        'relay_server': null,
        'key': validKey,
        'api_server': '',
      });
      expect(nullRelay.isValid, isFalse);
      expect(nullRelay.config, isNull);
      expect(nullRelay.relayEndpoint, isNull);
      expect(nullRelay.error, contains('null'));

      final nonStringRelay = ServerConfigValidator.validateAutoConfigPayload({
        'id_server': '192.0.2.10',
        'relay_server': 21117,
        'key': validKey,
        'api_server': '',
      });
      expect(nonStringRelay.isValid, isFalse);
      expect(nonStringRelay.config, isNull);
      expect(nonStringRelay.relayEndpoint, isNull);

      final missingId = ServerConfigValidator.validateAutoConfigPayload({
        'relay_server': '',
        'key': validKey,
        'api_server': '',
      });
      expect(missingId.isValid, isFalse);
      expect(missingId.error, contains('id_server'));

      final nonEmptyApi = ServerConfigValidator.validateAutoConfigPayload({
        'id_server': '192.0.2.10',
        'relay_server': '',
        'key': validKey,
        'api_server': 'https://admin.rustdesk.com',
      });
      expect(nonEmptyApi.isValid, isFalse);
      expect(nonEmptyApi.error, contains('api_server'));
    });

    test('accepts explicit empty relay_server "" and skips probing relay port',
        () async {
      final validated = ServerConfigValidator.validateAutoConfigPayload({
        'id_server': '192.0.2.10',
        'relay_server': '',
        'key': validKey,
        'api_server': '',
      });
      expect(validated.isValid, isTrue);
      expect(validated.config, isNotNull);
      expect(validated.config!.explicitEmptyRelay, isTrue);
      expect(validated.config!.relayServer, '');
      expect(validated.config!.apiServer, '');
      expect(validated.relayEndpoint, isNull);

      final probedTargets = <String>[];
      final summary = await ServerConfigTester.testAutoConfig(
        validated.config!,
        socketProbe: (host, port, {Duration timeout = Duration.zero}) async {
          probedTargets.add('$host:$port');
        },
      );

      expect(probedTargets, ['192.0.2.10:21116']);
      expect(summary.idProbe?.ok, isTrue);
      expect(summary.relayProbe, isNull);
      expect(summary.isRelayDeferredToIdServer, isTrue);
      expect(summary.relayStatusLabel, contains('交给 ID 服务器下发'));
      expect(summary.allValidAndConnected, isTrue);
    });

    test('probes explicit relay_server and preserves Windows errno 1225/121',
        () async {
      final validated = ServerConfigValidator.validateAutoConfigPayload({
        'id_server': '192.0.2.10',
        'relay_server': '192.0.2.10',
        'key': validKey,
        'api_server': '',
      });
      expect(validated.isValid, isTrue);
      expect(validated.config!.explicitEmptyRelay, isFalse);
      expect(validated.relayEndpoint?.formatted, '192.0.2.10:21117');

      final summary = await ServerConfigTester.testAutoConfig(
        validated.config!,
        socketProbe: (host, port, {Duration timeout = Duration.zero}) async {
          if (port == 21116) {
            throw const SocketException(
              '信号灯超时时间已到',
              osError: OSError('信号灯超时时间已到', 121),
            );
          }
          throw const SocketException(
            '远程计算机拒绝网络连接。',
            osError: OSError('远程计算机拒绝网络连接。', 1225),
          );
        },
      );

      expect(summary.idProbe?.ok, isFalse);
      expect(summary.idProbe?.errorKind, 'timeout');
      expect(summary.relayProbe?.ok, isFalse);
      expect(summary.relayProbe?.errorKind, 'refused');
      expect(summary.allValidAndConnected, isFalse);
    });
  });

  group('DeskLinkAccountClient', () {
    test('speaks real HTTP JSON against loopback server and never leaks secrets',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));

      final backend = _FakeAuthBackend();
      server.listen((HttpRequest request) async {
        final reqBody = await utf8.decoder.bind(request).join();
        final headers = <String, String>{};
        request.headers.forEach((name, values) {
          headers[name.toLowerCase()] = values.join(', ');
        });
        final resp = await backend.handle(DeskLinkHttpRequest(
          method: request.method,
          uri: request.requestedUri,
          headers: headers,
          body: reqBody,
        ));
        request.response.statusCode = resp.statusCode;
        request.response.headers.contentType = ContentType.json;
        request.response.write(resp.body);
        await request.response.close();
      });

      final client = DeskLinkAccountClient(
        baseUrl: 'http://127.0.0.1:${server.port}',
      );
      addTearDown(client.close);

      expect(await client.checkHealth(), isTrue);

      final login = await client.login(
        username: 'alice',
        password: 'alice-secret-password',
        clientPlatform: 'windows',
        clientDeviceId: '100200300',
        clientUuid: 'uuid-host-001',
      );
      expect(login.user.username, 'alice');
      expect(login.serverConfig.explicitEmptyRelay, isTrue);
      expect(login.toString(), isNot(contains(login.accessToken)));
      expect(login.toString(), isNot(contains('alice-secret-password')));

      final bound = await client.bindDevice(
        login.accessToken,
        peerId: '100200300',
        deviceUuid: 'uuid-host-001',
        hostname: 'DEV-PC',
        alias: '主力机',
        unattendedEnabled: true,
      );
      expect(bound?.peerId, '100200300');
      expect(bound?.alias, '主力机');

      final renamed = await client.updateDeviceAlias(
        login.accessToken,
        '100200300',
        '代码工作站',
      );
      expect(renamed?.alias, '代码工作站');

      final cfg = await client.fetchConfig(login.accessToken);
      expect(cfg.updatedAt, 1765000000);
      expect(cfg.explicitEmptyRelay, isTrue);

      await client.logout(login.accessToken);
      expect(backend.logoutTokens, [login.accessToken]);
    });

    test('rejects login when server_config omits relay_server', () async {
      final backend = _FakeAuthBackend()
        ..serverConfigJson = <String, dynamic>{
          'id_server': '192.0.2.10',
          'key': validKey,
          'api_server': '',
        };
      final client = backend.createClient();

      await expectLater(
        () => client.login(
          username: 'alice',
          password: 'alice-secret-password',
        ),
        throwsA(
          isA<DeskLinkApiException>()
              .having((e) => e.isInvalidServerConfig, 'isInvalidServerConfig',
                  isTrue)
              .having((e) => e.message, 'message', contains('relay_server')),
        ),
      );
    });
  });

  group('DeskLinkAccountStore', () {
    test('device refresh joins callers, reuses images and ignores stale downloads',
        () async {
      final backend = _FakeAuthBackend();
      final bridge = _FakeLocalBridge(myId: '123456789');
      var revision = 'a' * 64;
      var image = Completer<String>();
      var lists = 0;
      var downloads = 0;
      final transport = _RecordingTransport((request) async {
        if (request.uri.path == '/api/v1/devices/wallpapers') {
          downloads++;
          final data = await image.future;
          return backend._json(200, {
            'wallpapers': {'123456789': data},
          });
        }
        if (request.uri.path == '/api/v1/devices/heartbeat') {
          return backend._json(200, {
            'device': {'peer_id': bridge.myId, 'wallpaper_rev': revision},
          });
        }
        final original = await backend.handle(request);
        if (request.uri.path == '/api/v1/devices' ||
            request.uri.path == '/api/v1/bootstrap') {
          expect(request.headers['X-DeskLink-Wallpapers'], 'revisions');
          lists++;
          return backend._json(200, {
            ...jsonDecode(original.body) as Map<String, dynamic>,
            'devices': [
              {
                'peer_id': '123456789',
                'hostname': 'Office',
                'os': 'windows',
                'wallpaper_rev': revision,
              },
            ],
          });
        }
        return original;
      });
      final store = DeskLinkAccountStore(
        client: DeskLinkAccountClient(
          baseUrl: 'https://auth.desklink.internal:18443',
          transport: transport,
        ),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        wallpaperProvider: () async => null,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'alice-secret-password');
      expect(store.devices.single.hostname, 'Office');
      expect(store.devices.single.hasWallpaper, isFalse);
      image.complete('YWJj');
      await pumpEventQueue();
      expect(store.devices.single.wallpaperB64, 'YWJj');
      final writes = bridge.sessionWrites;
      await Future.wait([store.refreshDevices(), store.refreshDevices()]);
      expect(lists, 2);
      expect(downloads, 1);
      expect(bridge.sessionWrites, writes);
      expect(store.devices.single.wallpaperB64, 'YWJj');

      image = Completer<String>();
      revision = 'b' * 64;
      await store.sendHeartbeatNow();
      expect(downloads, 2);
      image.complete('ZGVm');
      await pumpEventQueue();
      expect(store.devices.single.wallpaperB64, 'ZGVm');

      image = Completer<String>();
      revision = 'c' * 64;
      await store.refreshDevices();
      expect(downloads, 3);
      expect(store.devices.single.hasWallpaper, isFalse);
      await store.logout();
      image.complete('Z2hp');
      await pumpEventQueue();
      expect(store.devices, isEmpty);
    });

    test('refresh during account switch cannot replace the new device list',
        () async {
      final backend = _FakeAuthBackend();
      final oldList = Completer<DeskLinkHttpResponse>();
      final store = DeskLinkAccountStore(
        client: DeskLinkAccountClient(
          baseUrl: 'https://auth.desklink.internal:18443',
          transport: _RecordingTransport((request) =>
              request.uri.path == '/api/v1/devices'
                  ? oldList.future
                  : backend.handle(request)),
        ),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: _FakeLocalBridge(),
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'alice-secret-password');
      final switched = store.login(username: 'bob', password: 'bob-secret-password');
      final refresh = store.refreshDevices();
      await switched;
      oldList.complete(backend._json(200, {
        'devices': [
          {'peer_id': '123456789', 'hostname': 'Alice'},
        ],
      }));
      await refresh;
      expect(store.currentUser?.username, 'bob');
      expect(store.devices, isEmpty);
    });

    test('refresh persists a remote rename back to the original alias', () async {
      final backend = _FakeAuthBackend();
      final bridge = _FakeLocalBridge();
      const codec = FallbackSecureSessionCodec();
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: codec,
        bridge: bridge,
        wallpaperProvider: () async => null,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'alice-secret-password');
      await store.bindCurrentHost(alias: 'Office');
      await store.refreshDevices();
      final original = backend.devices[bridge.myId]!;
      await store.renameDevice(bridge.myId, 'Home');
      backend.devices[bridge.myId] = original;
      await store.refreshDevices();
      final saved = codec.decode(bridge.getLocalOption(kDeskLinkAuthSessionKey));
      expect(jsonDecode(saved!)['cached_devices'].single['alias'], 'Office');
    });

    test('initial config pull failure clears stale options without public fallback and retries cleanly',
        () async {
      final backend = _FakeAuthBackend()..failBootstrapWith500 = true;
      final bridge = _FakeLocalBridge()
        ..options = <String, String>{
          'custom-rendezvous-server': 'rs-ny.rustdesk.com',
          'relay-server': 'rs-ny.rustdesk.com:21117',
          'key': 'stale_public_key',
          'api-server': 'https://admin.rustdesk.com',
          'verification-method': 'use-both-passwords',
        };
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      final synced = await store.login(
        username: 'alice',
        password: 'alice-secret-password',
      );

      expect(synced, isFalse);
      expect(store.isAuthenticated, isTrue);
      expect(store.configSyncError, isNotNull);
      expect(store.hasValidServerConfig, isFalse);
      expect(store.activeServerConfig?.idServer, '192.0.2.10');
      expect(bridge.options['custom-rendezvous-server'], '192.0.2.10');
      expect(bridge.options['relay-server'], '');
      expect(bridge.options['key'], backend.serverConfigJson['key']);
      expect(bridge.options['api-server'], '');
      // Unrelated RustDesk options must be preserved during mainSetOptions writes.
      expect(bridge.options['verification-method'], 'use-both-passwords');

      backend.failBootstrapWith500 = false;
      final retried = await store.retrySyncConfig();

      expect(retried, isTrue);
      expect(store.configSyncError, isNull);
      expect(store.hasValidServerConfig, isTrue);
      expect(bridge.options['custom-rendezvous-server'], '192.0.2.10');
      expect(bridge.options['relay-server'], '');
      expect(bridge.options['key'], backend.serverConfigJson['key']);
      expect(bridge.options['api-server'], '');
      expect(bridge.options['verification-method'], 'use-both-passwords');
    });

    test('migrates V1 favorites once into first account and keeps DeskLink.toml untouched',
        () async {
      final backend = _FakeAuthBackend();
      final bridge = _FakeLocalBridge(
        isWindows: false,
        isAndroid: true,
        platformName: 'android',
        myId: '999000111',
        uuid: 'uuid-android-1',
      )
        ..favs = <String>['111222333']
        ..peers['111222333'] = <String, String>{
          'alias': '我的 V1 主机',
          'hostname': 'V1-HOST',
        };

      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      final aliceOk = await store.login(
        username: 'alice',
        password: 'alice-secret-password',
      );
      expect(aliceOk, isTrue);
      expect(bridge.localOptions[kDeskLinkLegacyFavMigratedKey], 'Y');
      expect(bridge.favs, ['111222333']);
      expect(bridge.peers['111222333']?['alias'], '我的 V1 主机');
      expect(bridge.myId, '999000111');
      expect(bridge.hostPermanentPasswordHash, 'perm_hash_v1_preserved');

      final aliceKey = DeskLinkAccountStore.computeSafeUserKey(
        const DeskLinkAuthUser(id: '1', username: 'alice'),
      );
      expect(
        bridge.localOptions['$kDeskLinkScopeFavPrefix$aliceKey'],
        contains('我的 V1 主机'),
      );

      // Switching to Bob must NOT re-run legacy migration or leak Alice's favorites.
      await store.login(
        username: 'bob',
        password: 'bob-secret-password',
      );
      expect(bridge.favs, isEmpty);
      expect(bridge.peers.containsKey('111222333'), isFalse);
    });

    test('isolates User A -> User B favorites, recent peers, remote_id, passwords, and offline state',
        () async {
      final backend = _FakeAuthBackend();
      backend.devices['444555666'] = (
        ownerId: 2, // owned by bob
        deviceUuid: 'uuid-bob-host',
        info: const DeskLinkDeviceInfo(
          peerId: '444555666',
          hostname: 'BOB-HOST',
          alias: 'Bob Windows',
          os: 'windows',
          online: true,
          lastSeenAt: 1765000100,
          unattendedEnabled: true,
          boundAt: 1765000000,
        ),
      );

      final bridge = _FakeLocalBridge(
        isWindows: true,
        myId: '100200300',
        uuid: 'uuid-host-001',
      )
        ..favs = <String>['888777666']
        ..peers['888777666'] = <String, String>{
          'alias': 'Alice Favorite PC',
          'hostname': 'ALICE-REMOTE',
        }
        ..peers['777666555'] = <String, String>{
          'alias': '',
          'hostname': 'ALICE-RECENT',
        }
        ..peersWithPassword.addAll(['888777666', '777666555'])
        ..lastRemoteId = '777666555';

      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      // Alice logs in and binds current Windows host.
      await store.login(
        username: 'alice',
        password: 'alice-secret-password',
      );
      final aliceToken = store.accessToken!;
      await store.bindCurrentHost(alias: 'Alice Local PC');
      expect(store.isCurrentDeviceBound, isTrue);

      // Switch directly Alice -> Bob.
      await store.login(
        username: 'bob',
        password: 'bob-secret-password',
      );

      expect(store.currentUser?.username, 'bob');
      expect(store.isCurrentDeviceBound, isFalse);
      expect(store.devices.map((d) => d.peerId), ['444555666']);

      // Verify Alice's local artifacts were wiped and server offline + revoke fired.
      expect(bridge.favs, isEmpty);
      expect(bridge.lastRemoteId, '');
      expect(bridge.clearRemoteIdCalls, greaterThanOrEqualTo(1));
      expect(bridge.localOptions[kDeskLinkSyncAbOption], 'N');
      expect(bridge.forgottenPasswordIds, containsAll(['888777666', '777666555']));
      expect(bridge.removedPeerIds, containsAll(['888777666', '777666555']));
      expect(bridge.peersWithPassword, isEmpty);
      expect(backend.logoutTokens, contains(aliceToken));
      expect(
        backend.offlineCalls.any((c) =>
            c.token == aliceToken &&
            c.peerId == '100200300' &&
            c.deviceUuid == 'uuid-host-001'),
        isTrue,
      );

      // Switching back to Alice restores Alice's scoped favorites & alias.
      await store.login(
        username: 'alice',
        password: 'alice-secret-password',
      );
      expect(bridge.favs, ['888777666']);
      expect(bridge.peers['888777666']?['alias'], 'Alice Favorite PC');
      expect(bridge.peers.containsKey('777666555'), isFalse);

      // Explicit logout wipes global state and server config.
      await store.logout();
      expect(store.isAuthenticated, isFalse);
      expect(bridge.favs, isEmpty);
      expect(bridge.lastRemoteId, '');
      expect(bridge.options['custom-rendezvous-server'], '');
      expect(bridge.options['api-server'], '');
      expect(bridge.localOptions.containsKey(kDeskLinkAuthSessionKey), isFalse);
    });

    test('handles Windows host binding, idempotent rebind, 409 hijack rejection, rename, unbind, and live heartbeat',
        () async {
      final backend = _FakeAuthBackend();
      final bridge = _FakeLocalBridge(
        isWindows: true,
        myId: '100200300',
        uuid: 'uuid-host-001',
        hostname: 'G1060-RIG',
        unattendedEnabled: false,
      );

      final aliceStore = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        heartbeatInterval: const Duration(milliseconds: 25),
      );
      addTearDown(aliceStore.dispose);

      await aliceStore.login(
        username: 'alice',
        password: 'alice-secret-password',
      );

      final firstBind = await aliceStore.bindCurrentHost(alias: '主开发机');
      expect(firstBind.peerId, '100200300');
      expect(firstBind.alias, '主开发机');
      expect(firstBind.unattendedEnabled, isFalse);
      expect(aliceStore.isCurrentDeviceBound, isTrue);
      expect(aliceStore.isHeartbeatActive, isTrue);

      // Enable permanent password and confirm heartbeat propagates unattendedEnabled.
      bridge.unattendedEnabled = true;

      // Idempotent re-bind with empty alias preserves existing alias without duplicates.
      final secondBind = await aliceStore.bindCurrentHost(alias: '');
      expect(secondBind.alias, '主开发机');
      expect(secondBind.unattendedEnabled, isTrue);
      expect(aliceStore.devices.length, 1);

      // Wait for delivery, including when the two editions are built under load.
      await backend.firstHeartbeat.future.timeout(const Duration(seconds: 3));

      // Separate Bob client attempts to hijack Alice's already-bound Windows host.
      final bobStore = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: _FakeLocalBridge(
          isWindows: true,
          myId: '100200300',
          uuid: 'uuid-host-001',
        ),
      );
      addTearDown(bobStore.dispose);
      await bobStore.login(
        username: 'bob',
        password: 'bob-secret-password',
      );

      await expectLater(
        () => bobStore.bindCurrentHost(alias: 'Hijack Attempt'),
        throwsA(
          isA<DeskLinkApiException>()
              .having((e) => e.statusCode, 'statusCode', 409)
              .having(
                (e) => e.isDeviceOwnedByOtherAccount,
                'isDeviceOwnedByOtherAccount',
                isTrue,
              )
              .having((e) => e.message, 'message', '该设备已绑定至其他账号，无法占用'),
        ),
      );
      expect(bobStore.isCurrentDeviceBound, isFalse);

      // Rename and unbind on Alice's store.
      await aliceStore.renameDevice('100200300', '新名称');
      expect(aliceStore.currentDeviceBinding?.alias, '新名称');

      await aliceStore.unbindDevice('100200300');
      expect(aliceStore.isCurrentDeviceBound, isFalse);
      expect(aliceStore.isHeartbeatActive, isFalse);
    });
  });

  group('Session encryption codec & restoreSession', () {
    test('FallbackSecureSessionCodec round-trips and rejects corrupt blobs', () {
      const codec = FallbackSecureSessionCodec();
      const raw = '{"access_token":"secret_tok","user":{"id":"1","username":"a"}}';
      final encoded = codec.encode(raw);
      expect(encoded, startsWith('fallback:v2:'));
      expect(encoded, isNot(contains('secret_tok')));
      expect(codec.decode(encoded), raw);
      expect(codec.decode('corrupt:blob'), isNull);
      expect(codec.decode('fallback:v2:!!!badbase64!!!'), isNull);
    });

    test('Windows DPAPI codec encrypts, decrypts, and fails closed on corruption',
        () async {
      if (!Platform.isWindows) return;

      final codec = WindowsDpapiSessionCodec();
      const payload =
          '{"access_token":"dpapi_super_secret_token","user":{"id":"1","username":"alice"}}';
      final encrypted = codec.encode(payload);
      expect(encrypted, startsWith('dpapi:v2:'));
      expect(encrypted, isNot(contains('dpapi_super_secret_token')));
      expect(codec.decode(encrypted), payload);

      // Corrupt the base64 ciphertext byte -> CryptUnprotectData must fail closed.
      final cipherBytes =
          base64Decode(encrypted.substring('dpapi:v2:'.length));
      cipherBytes[cipherBytes.length ~/ 2] ^= 0xff;
      final tampered = 'dpapi:v2:${base64Encode(cipherBytes)}';
      expect(codec.decode(tampered), isNull);

      // Full store restore round-trip using real Windows DPAPI + LocalConfig.
      final backend = _FakeAuthBackend();
      final bridge = _FakeLocalBridge(isWindows: true);
      final store1 = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: codec,
        bridge: bridge,
      );
      addTearDown(store1.dispose);

      await store1.login(
        username: 'alice',
        password: 'alice-secret-password',
      );
      await store1.bindCurrentHost(alias: 'DPAPI-Host');
      final savedBlob = bridge.localOptions[kDeskLinkAuthSessionKey] ?? '';
      expect(savedBlob, startsWith('dpapi:v2:'));
      expect(savedBlob, isNot(contains('tok_alice')));

      final store2 = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: codec,
        bridge: bridge,
      );
      addTearDown(store2.dispose);
      await store2.initialize();

      expect(store2.isAuthenticated, isTrue);
      expect(store2.currentUser?.username, 'alice');
      expect(store2.isCurrentDeviceBound, isTrue);
      expect(store2.activeServerConfig?.idServer, '192.0.2.10');
      expect(store2.activeServerConfig?.explicitEmptyRelay, isTrue);
    });

    test('restoreSession fails closed on corrupt blob or revoked token', () async {
      final backend = _FakeAuthBackend();
      final bridge = _FakeLocalBridge(isWindows: true)
        ..localOptions[kDeskLinkAuthSessionKey] = 'dpapi:v2:corrupted'
        ..localOptions[kDeskLinkActiveScopeUserKey] = 'stale_user'
        ..favs = <String>['123123123']
        ..lastRemoteId = '123123123'
        ..options = <String, String>{
          'custom-rendezvous-server': 'stale.server',
        };

      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      await store.initialize();
      expect(store.isAuthenticated, isFalse);
      expect(bridge.localOptions.containsKey(kDeskLinkAuthSessionKey), isFalse);
      expect(bridge.favs, isEmpty);
      expect(bridge.lastRemoteId, '');
      // Windows DPAPI decryption failure preserves managed hbbs server config.
      expect(bridge.options['custom-rendezvous-server'], 'stale.server');
      expect(store.lastError, isNotNull);

      // Corrupt non-DPAPI blob still fails closed and clears server config.
      bridge.localOptions[kDeskLinkAuthSessionKey] =
          const FallbackSecureSessionCodec().encode('{not-valid-json');
      await store.restoreSession();
      expect(store.isAuthenticated, isFalse);
      expect(bridge.localOptions.containsKey(kDeskLinkAuthSessionKey), isFalse);
      expect(bridge.options['custom-rendezvous-server'], '');
    });

    test('DeskLinkApiException.isNotFound and closeSubWindows lifecycle hooks',
        () async {
      expect(
        const DeskLinkApiException(
          statusCode: 404,
          errorCode: 'OTHER',
          message: 'missing',
        ).isNotFound,
        isTrue,
      );
      expect(
        const DeskLinkApiException(
          statusCode: 400,
          errorCode: 'DEVICE_NOT_FOUND',
          message: 'missing',
        ).isNotFound,
        isTrue,
      );
      expect(
        const DeskLinkApiException(
          statusCode: 500,
          errorCode: 'INTERNAL',
          message: 'err',
        ).isNotFound,
        isFalse,
      );

      final backend = _FakeAuthBackend();
      final bridge = _FakeLocalBridge(isWindows: true);
      var closeCount = 0;
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        closeSubWindows: () async => closeCount++,
      );
      addTearDown(store.dispose);

      await store.login(username: 'alice', password: 'alice-secret-password');
      await store.bindCurrentHost(alias: 'Host');
      expect(closeCount, 0);

      // Re-login / user switch invokes closeSubWindows via _teardownCurrentUserData.
      await store.login(username: 'alice', password: 'alice-secret-password');
      expect(closeCount, 1);

      // Heartbeat 401 invokes closeSubWindows via _handleSessionRevoked.
      backend.revokedTokens.add(store.accessToken!);
      await store.sendHeartbeatNow();
      expect(closeCount, 2);

      // Explicit logout invokes closeSubWindows.
      await store.login(username: 'alice', password: 'alice-secret-password');
      await store.logout();
      expect(closeCount, 3);
    });

    test('login() Keystore persistence failure rolls back _session and serverConfig cleanly',
        () async {
      final backend = _FakeAuthBackend();
      final bridge = _FakeLocalBridge(isWindows: false, isAndroid: true)
        ..options = <String, String>{
          'custom-rendezvous-server': 'stale.server',
          'relay-server': 'stale.relay',
          'key': 'stale_key',
          'api-server': 'https://stale.api',
        };
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const _FailingEncodeSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      var notifications = 0;
      store.addListener(() => notifications++);

      await expectLater(
        () => store.login(
          username: 'alice',
          password: 'alice-secret-password',
        ),
        throwsA(
          isA<DeskLinkApiException>().having(
            (e) => e.errorCode,
            'errorCode',
            'SESSION_PERSIST_FAILED',
          ),
        ),
      );

      expect(store.isAuthenticated, isFalse);
      expect(store.activeServerConfig, isNull);
      expect(store.devices, isEmpty);
      expect(store.lastError, isNotNull);
      expect(bridge.localOptions.containsKey(kDeskLinkAuthSessionKey), isFalse);
      expect(bridge.options['custom-rendezvous-server'], '');
      expect(bridge.options['relay-server'], '');
      expect(bridge.options['key'], '');
      expect(bridge.options['api-server'], '');
      expect(notifications, greaterThan(0));
    });

    test('_handleSessionRevoked notifies listeners immediately on heartbeat 401',
        () async {
      final backend = _FakeAuthBackend();
      final bridge = _FakeLocalBridge(
        isWindows: true,
        myId: '100200300',
        uuid: 'uuid-host-001',
      );
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      await store.login(
        username: 'alice',
        password: 'alice-secret-password',
      );
      await store.bindCurrentHost(alias: 'MyHost');
      expect(store.isAuthenticated, isTrue);

      final tok = store.accessToken!;
      backend.revokedTokens.add(tok);

      var notifiedUnauth = false;
      var notifyCount = 0;
      store.addListener(() {
        notifyCount++;
        if (!store.isAuthenticated) {
          notifiedUnauth = true;
        }
      });

      await store.sendHeartbeatNow();

      expect(notifyCount, greaterThanOrEqualTo(1));
      expect(notifiedUnauth, isTrue);
      expect(store.isAuthenticated, isFalse);
      expect(store.devices, isEmpty);
      expect(store.lastError, isNotNull);
    });

    test('cold-start offline cached devices default to online: false until bootstrap confirms live status',
        () async {
      final backend = _FakeAuthBackend()..failBootstrapWith500 = true;
      backend.devices['555666777'] = (
        ownerId: 1,
        deviceUuid: 'uuid-cached-pc',
        info: const DeskLinkDeviceInfo(
          peerId: '555666777',
          hostname: 'CACHED-PC',
          alias: '缓存主机',
          os: 'windows',
          online: true,
          lastSeenAt: 1765000000,
          unattendedEnabled: true,
          boundAt: 1765000000,
        ),
      );
      final cachedPayload = jsonEncode(<String, dynamic>{
        'access_token': 'tok_cached_1',
        'user': <String, dynamic>{'id': 1, 'username': 'alice'},
        'server_config': backend.serverConfigJson,
        'auth_base_url': 'https://auth.desklink.internal:18443',
        'cached_devices': [
          backend.devices['555666777']!.info.toJson(),
        ],
      });
      backend.tokens['tok_cached_1'] = 'alice';

      final bridge = _FakeLocalBridge(isWindows: false, isAndroid: true)
        ..localOptions[kDeskLinkAuthSessionKey] =
            const FallbackSecureSessionCodec().encode(cachedPayload);

      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      await store.initialize();
      expect(store.isAuthenticated, isTrue);
      expect(store.devices.length, 1);
      expect(store.devices.first.peerId, '555666777');
      expect(store.devices.first.online, isFalse);

      backend.failBootstrapWith500 = false;
      final ok = await store.retrySyncConfig();
      expect(ok, isTrue);
      expect(store.devices.first.online, isTrue);
    });

    test('AndroidKeystoreSessionCodec.decodeAsync distinguishes transient plugin errors from corrupt payloads',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const codec = AndroidKeystoreSessionCodec();
      await expectLater(
        () => codec.decodeAsync('keystore:v1:dGVzdA=='),
        throwsA(isA<MissingPluginException>()),
      );

      final backend = _FakeAuthBackend();
      final bridge = _FakeLocalBridge(isWindows: false, isAndroid: true)
        ..localOptions[kDeskLinkAuthSessionKey] = 'keystore:v1:dGVzdA==';
      final store = DeskLinkAccountStore(
        client: backend.createClient(),
        sessionCodec: codec,
        bridge: bridge,
      );
      addTearDown(store.dispose);

      await store.initialize();
      expect(store.isAuthenticated, isFalse);
      expect(bridge.localOptions[kDeskLinkAuthSessionKey],
          'keystore:v1:dGVzdA==');

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() =>
          messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, null));

      messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, (call) async {
        throw PlatformException(code: 'UNAVAILABLE', message: 'Keystore busy');
      });
      await expectLater(
        () => codec.decodeAsync('keystore:v1:dGVzdA=='),
        throwsA(isA<PlatformException>()),
      );
      await store.restoreSession();
      expect(bridge.localOptions[kDeskLinkAuthSessionKey],
          'keystore:v1:dGVzdA==');

      messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, (call) async {
        throw PlatformException(code: 'DECRYPT_FAILED', message: 'Bad key');
      });
      expect(await codec.decodeAsync('keystore:v1:dGVzdA=='), isNull);
      await store.restoreSession();
      expect(bridge.localOptions.containsKey(kDeskLinkAuthSessionKey), isFalse);
    });
  });
}

class _FailingEncodeSessionCodec extends DeskLinkSecureSessionCodec {
  const _FailingEncodeSessionCodec();

  @override
  String encode(String plaintext) {
    throw StateError('Android Keystore encryptSession failed');
  }

  @override
  String? decode(String encoded) => null;
}
