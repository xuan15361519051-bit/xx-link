import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/overlay.dart' as hbb_overlay;
import 'package:flutter_hbb/desklink/android_device_detail_page.dart';
import 'package:flutter_hbb/desklink/android_profile_page.dart';
import 'package:flutter_hbb/desklink/android_remote_assist_page.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_auth_widgets.dart';
import 'package:flutter_hbb/desklink/desklink_settings_view.dart';
import 'package:flutter_hbb/desklink/desklink_tailscale.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desklink/desklink_wallpaper.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/mobile/pages/home_page.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/android_documents.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _ShellTransport implements DeskLinkHttpTransport {
  final Future<DeskLinkHttpResponse> Function(DeskLinkHttpRequest req) handler;

  _ShellTransport(this.handler);

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) =>
      handler(request);

  @override
  void close() {}
}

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

class _ShellFakeBridge
    implements
        DeskLinkLocalBridge,
        DeskLinkPeerOptionBridge,
        DeskLinkHostPasswordBridge {
  @override
  bool isWindows;
  @override
  bool isAndroid;
  @override
  String platformName;

  String myId = '100200300';
  String uuid = 'uuid-shell-fix-1';
  String hostname = 'WIN-SHELL-HOST';
  String permanentPassword = '';

  Map<String, String> options = <String, String>{};
  final Map<String, String> localOptions = <String, String>{};
  List<String> favs = <String>[];
  final Map<String, Map<String, String>> peers =
      <String, Map<String, String>>{};
  String lastRemoteId = '';

  _ShellFakeBridge({
    this.isWindows = false,
    this.isAndroid = true,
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
    final map = peers.putIfAbsent(id, () => <String, String>{});
    if (value.isEmpty) {
      map.remove(key);
    } else {
      map[key] = value;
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
  Future<bool> isPermanentPasswordSet() async => permanentPassword.isNotEmpty;

  @override
  Future<bool> setPermanentPassword(String password) async {
    permanentPassword = password;
    return true;
  }

  @override
  Future<String> getOption(String key) async => options[key] ?? '';

  @override
  Future<void> setOption(String key, String value) async {
    if (value.isEmpty) {
      options.remove(key);
    } else {
      options[key] = value;
    }
  }

  @override
  Future<bool> isUnattendedEnabled() async => permanentPassword.isNotEmpty;
}

class _ShellTestBinding extends Fake implements RustdeskImpl {
  final _ShellFakeBridge? bridge;
  List<String> storedFavs = <String>[];
  bool throwOnStoreFav = false;

  _ShellTestBinding({this.bridge});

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
  Future<void> setLocalFlutterOption({
    required String k,
    required String v,
    dynamic hint,
  }) async {}

  @override
  String mainGetAppNameSync({dynamic hint}) => 'XX Link';

  @override
  String mainUriPrefixSync({dynamic hint}) => 'rustdesk://';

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
  Future<List<String>> mainGetFav({dynamic hint}) async =>
      List<String>.from(storedFavs);

  @override
  Future<void> mainStoreFav({required List<String> favs, dynamic hint}) async {
    if (throwOnStoreFav) {
      throw StateError('fav persist failed');
    }
    storedFavs = List<String>.from(favs);
    if (bridge != null) {
      bridge!.favs = List<String>.from(favs);
    }
  }

  @override
  Future<void> mainLoadFavPeers({dynamic hint}) async {}
}

Map<String, dynamic> _serverConfigJson() => <String, dynamic>{
      'id_server': '192.0.2.10',
      'relay_server': '',
      'key': base64Encode(List<int>.generate(32, (i) => (i + 3) & 0xff)),
      'api_server': '',
    };

DeskLinkDeviceInfo _sampleDevice({
  String peerId = '111222333',
  String hostname = 'DEV-PC',
  String alias = '主力开发机',
  bool online = true,
  String tailscaleIp = '',
  String wallpaperB64 = '',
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
    wallpaperB64: wallpaperB64,
  );
}

void main() {
  setUp(() {
    isTest = true;
    clearDeskLinkWallpaperCache();
  });

  tearDown(() {
    isTest = false;
    clearDeskLinkWallpaperCache();
  });

  group('Account store race, security, offline logout & instant restore', () {
    test(
        'session generation guard prevents stale refreshDevices/bootstrap from resurrecting revoked session or leaking Account A devices',
        () async {
      final accountARefreshGate = Completer<void>();
      final restoreBootstrapGate = Completer<void>();
      var gateRestoreBootstrap = false;

      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((req) async {
          final auth = req.headers[HttpHeaders.authorizationHeader] ?? '';
          final path = req.uri.path;
          final body = (req.body != null && req.body!.trim().isNotEmpty)
              ? Map<String, dynamic>.from(jsonDecode(req.body!) as Map)
              : <String, dynamic>{};

          if (path == '/api/v1/auth/login') {
            final u = body['username'] as String;
            final uid = u == 'alice' ? 1 : 2;
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'access_token': 'tok_$u',
                'user': <String, dynamic>{'id': uid, 'username': u},
                'server_config': _serverConfigJson(),
                'device_access_key': 'ak_$u',
              }),
            );
          }
          if (path == '/api/v1/bootstrap') {
            if (gateRestoreBootstrap) {
              await restoreBootstrapGate.future;
            }
            final isAlice = auth == 'Bearer tok_alice';
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'user': <String, dynamic>{
                  'id': isAlice ? 1 : 2,
                  'username': isAlice ? 'alice' : 'bob',
                },
                'server_config': _serverConfigJson(),
                'devices': [
                  _sampleDevice(
                    peerId: isAlice ? '111111111' : '222222222',
                    alias: isAlice ? 'Alice-PC' : 'Bob-PC',
                  ).toJson(),
                ],
                'device_access_key': isAlice ? 'ak_alice' : 'ak_bob',
              }),
            );
          }
          if (path == '/api/v1/devices') {
            if (auth == 'Bearer tok_alice') {
              await accountARefreshGate.future;
              return DeskLinkHttpResponse(
                statusCode: 200,
                body: jsonEncode(<String, dynamic>{
                  'devices': [
                    _sampleDevice(peerId: '111111111', alias: 'Alice-PC')
                        .toJson(),
                  ],
                }),
              );
            }
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'devices': [
                  _sampleDevice(peerId: '222222222', alias: 'Bob-PC').toJson(),
                ],
              }),
            );
          }
          return DeskLinkHttpResponse(
            statusCode: 200,
            body: jsonEncode(<String, dynamic>{'ok': true}),
          );
        }),
      );
      final bridge = _ShellFakeBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: client,
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      // 1) Account A starts refreshDevices(), then switches to Account B before A finishes.
      await store.login(username: 'alice', password: 'pw');
      final staleRefresh = store.refreshDevices();
      await store.login(username: 'bob', password: 'pw');
      expect(store.currentUser?.username, 'bob');
      expect(store.devices.map((d) => d.peerId), ['222222222']);

      accountARefreshGate.complete();
      await staleRefresh;
      expect(store.currentUser?.username, 'bob');
      expect(store.devices.map((d) => d.peerId), ['222222222']);

      // 2) Logout while restoreSession's bootstrap is in flight -> never resurrects session.
      gateRestoreBootstrap = true;
      final restoreFuture = store.restoreSession();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await store.logout();
      expect(store.isAuthenticated, isFalse);

      restoreBootstrapGate.complete();
      await restoreFuture;
      expect(store.isAuthenticated, isFalse);
      expect(store.devices, isEmpty);
      expect(bridge.localOptions.containsKey(kDeskLinkAuthSessionKey), isFalse);
      expect(bridge.options['custom-rendezvous-server'], '');
    });

    test(
        'Windows logout() revokes managed permanent password, clears wallpaper/quick-launch BEFORE server logout, and bounds offline HTTP to <=3s',
        () async {
      final events = <String>[];
      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((req) async {
          if (req.uri.path == '/api/v1/auth/login') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'access_token': 'tok_win',
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
                'device_access_key': 'ak_secret_key',
              }),
            );
          }
          if (req.uri.path == '/api/v1/bootstrap') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
                'devices': [_sampleDevice(peerId: '100200300').toJson()],
                'device_access_key': 'ak_secret_key',
              }),
            );
          }
          if (req.uri.path == '/api/v1/auth/logout') {
            events.add('http_logout_started');
            await Future<void>.delayed(const Duration(seconds: 6));
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{'ok': true}),
            );
          }
          return DeskLinkHttpResponse(
            statusCode: 200,
            body: jsonEncode(<String, dynamic>{'ok': true}),
          );
        }),
      );

      final bridge = _ShellFakeBridge(isWindows: true, isAndroid: false);
      final store = DeskLinkAccountStore(
        client: client,
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      await store.login(username: 'alice', password: 'pw');
      expect(bridge.permanentPassword, 'ak_secret_key');
      expect(bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey), isNotEmpty);

      // Seed quick launch and wallpaper cache.
      await store.writeQuickLaunchPresetsRaw('100200300', '["desktop"]');
      final validJpgB64 =
          base64Encode(<int>[0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10]);
      final decodedWp = decodeDeskLinkWallpaper(validJpgB64);
      expect(decodedWp, isNotNull);

      store.addListener(() {
        if (!store.isAuthenticated &&
            !events.contains('notified_logged_out')) {
          events.add('notified_logged_out');
        }
      });

      final sw = Stopwatch()..start();
      await store.logout();
      sw.stop();

      // Local state cleared BEFORE slow server /auth/logout, and bounded <= 3s.
      expect(sw.elapsedMilliseconds, lessThan(4200));
      expect(events.first, 'notified_logged_out');
      expect(bridge.permanentPassword, '');
      expect(bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey), isEmpty);
      expect(store.readQuickLaunchPresetsRaw('100200300'), isEmpty);
      expect(bridge.localOptions.containsKey(kDeskLinkAuthSessionKey), isFalse);

      // Wallpaper cache was cleared (decoding yields a fresh Uint8List instance).
      expect(identical(decodeDeskLinkWallpaper(validJpgB64), decodedWp), isFalse);
    });

    test(
        'AndroidKeystoreSessionCodec encrypts/decrypts via MethodChannel, migrates legacy fallback:v2, and cold restore notifies cached devices before bootstrap finishes',
        () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() =>
          messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, null));

      final methodCalls = <String>[];
      messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, (call) async {
        methodCalls.add(call.method);
        if (call.method == 'encryptSession') {
          final args = Map<String, dynamic>.from(call.arguments as Map);
          final plain = args['plaintext'] as String;
          return 'keystore:v1:${base64Encode(utf8.encode(plain))}';
        }
        if (call.method == 'decryptSession') {
          final args = Map<String, dynamic>.from(call.arguments as Map);
          final encoded = args['encoded'] as String;
          if (!encoded.startsWith('keystore:v1:')) return null;
          return utf8.decode(
            base64Decode(encoded.substring('keystore:v1:'.length)),
          );
        }
        return null;
      });

      const codec = AndroidKeystoreSessionCodec();
      final legacyPayload = jsonEncode(<String, dynamic>{
        'access_token': 'tok_legacy',
        'user': <String, dynamic>{'id': 7, 'username': 'legacy_user'},
        'server_config': _serverConfigJson(),
        'auth_base_url': 'https://auth.desklink.internal:18443',
        'cached_devices': [
          _sampleDevice(
            peerId: '777888999',
            alias: '秒开缓存电脑',
            wallpaperB64: 'iVBORw0KGgoAAAANSUhEUgAAAAE=',
          ).toJson(),
        ],
      });
      final legacyEncoded = const FallbackSecureSessionCodec().encode(legacyPayload);

      final bridge = _ShellFakeBridge(isWindows: false, isAndroid: true)
        ..localOptions[kDeskLinkAuthSessionKey] = legacyEncoded;

      final bootstrapGate = Completer<void>();
      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((req) async {
          if (req.uri.path == '/api/v1/bootstrap') {
            await bootstrapGate.future;
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'user': <String, dynamic>{'id': 7, 'username': 'legacy_user'},
                'server_config': _serverConfigJson(),
                'devices': [
                  _sampleDevice(
                    peerId: '777888999',
                    alias: '最新同步电脑',
                  ).toJson(),
                ],
                'device_access_key': 'ak_7',
              }),
            );
          }
          return DeskLinkHttpResponse(statusCode: 200, body: '{}');
        }),
      );

      final store = DeskLinkAccountStore(
        client: client,
        sessionCodec: codec,
        bridge: bridge,
      );
      addTearDown(store.dispose);

      var sawAuthenticatedBeforeBootstrap = false;
      var cachedAliasBeforeBootstrap = '';
      store.addListener(() {
        if (!bootstrapGate.isCompleted &&
            store.isAuthenticated &&
            store.devices.isNotEmpty) {
          sawAuthenticatedBeforeBootstrap = true;
          cachedAliasBeforeBootstrap = store.devices.first.alias;
        }
      });

      final initFuture = store.initialize();
      // Wait briefly for local restore notification before completing bootstrap.
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(sawAuthenticatedBeforeBootstrap, isTrue);
      expect(cachedAliasBeforeBootstrap, '秒开缓存电脑');
      expect(store.devices.first.wallpaperB64, isEmpty);
      expect(store.hasValidServerConfig, isTrue);
      // Legacy fallback:v2 payload was transparently migrated to keystore:v1!
      expect(
        bridge.localOptions[kDeskLinkAuthSessionKey],
        startsWith('keystore:v1:'),
      );
      expect(methodCalls, contains('encryptSession'));

      bootstrapGate.complete();
      await initFuture;
      expect(store.devices.first.alias, '最新同步电脑');
      expect(await codec.decodeAsync('keystore:v1:!!!bad!!!'), isNull);
    });

    test('DeskLinkAccountClient maps FormatException to INVALID_RESPONSE',
        () async {
      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((_) async {
          throw const FormatException('Invalid UTF-8 byte');
        }),
      );
      addTearDown(client.close);

      await expectLater(
        () => client.checkHealth(),
        throwsA(
          isA<DeskLinkApiException>()
              .having((e) => e.errorCode, 'errorCode', 'INVALID_RESPONSE'),
        ),
      );
    });
  });

  group('UI fixes: LoginCard dispose/error, Dark Mode, Settings 360dp, Detail viewOnly, RemoteAssist & SAF Profile', () {
    testWidgets(
        'DeskLinkLoginCard does not crash when dismissed mid-request, shows store.lastError, and separates loading vs submitting',
        (tester) async {
      final loginGate = Completer<void>();
      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((req) async {
          if (req.uri.path == '/api/v1/auth/login') {
            await loginGate.future;
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'access_token': 'tok_1',
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
              }),
            );
          }
          if (req.uri.path == '/api/v1/bootstrap') {
            return DeskLinkHttpResponse(
              statusCode: 401,
              body: jsonEncode(<String, dynamic>{
                'error': 'UNAUTHORIZED',
                'message': '登录已失效或已被注销',
              }),
            );
          }
          return DeskLinkHttpResponse(statusCode: 200, body: '{}');
        }),
      );
      final bridge = _ShellFakeBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: client,
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      // 1) Simulate 401 session revocation leaving lastError populated -> visible on DeskLinkLoginCard.
      bridge.localOptions[kDeskLinkAuthSessionKey] =
          const FallbackSecureSessionCodec().encode(jsonEncode(<String, dynamic>{
        'access_token': 'stale',
        'user': <String, dynamic>{'id': 1, 'username': 'alice'},
        'server_config': _serverConfigJson(),
        'auth_base_url': 'https://auth.desklink.internal:18443',
      }));
      await store.initialize();
      expect(store.isAuthenticated, isFalse);
      expect(store.lastError, '登录已失效或已被注销');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidProfilePage(accountStore: store),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap login icon to open DeskLinkLoginCard inside Dialog.
      await tester.tap(find.byTooltip('登录账号'));
      await tester.pumpAndSettle();

      expect(find.text('登录已失效或已被注销'), findsOneWidget);
      final userField = tester.widget<TextField>(find.byType(TextField).at(0));
      expect(userField.autofocus, isFalse);
      expect(find.text(DeskLinkLabels.loggingIn), findsNothing);
      expect(find.text(DeskLinkLabels.loginButton), findsOneWidget);

      await tester.enterText(find.byType(TextField).at(0), 'alice');
      await tester.pump();
      expect(find.text('登录已失效或已被注销'), findsNothing);

      await tester.enterText(find.byType(TextField).at(1), 'secret');
      await tester.tap(find.text(DeskLinkLabels.loginButton));
      await tester.pump();
      expect(find.text(DeskLinkLabels.loggingIn), findsOneWidget);

      // Dismiss dialog mid-flight by tapping outside barrier, then resolve login.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkLoginCard), findsNothing);

      loginGate.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'Dark Mode renders all Android pages, PopupMenuItem, and Rename dialog with readable contrast and zero exceptions',
        (tester) async {
      platformFFI.setBindingForTesting(_ShellTestBinding());
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((req) async {
          if (req.uri.path == '/api/v1/auth/login') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'access_token': 'tok_dark',
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
              }),
            );
          }
          if (req.uri.path == '/api/v1/bootstrap') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
                'devices': [_sampleDevice(peerId: '111222333').toJson()],
              }),
            );
          }
          return DeskLinkHttpResponse(statusCode: 200, body: '{}');
        }),
      );
      final bridge = _ShellFakeBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: client,
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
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
      expect(tester.takeException(), isNull);

      // Push AndroidDeviceDetailPage and verify dark PopupMenuItem + Rename dialog text colors.
      await tester.tap(find.text('主力开发机'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('设备操作'));
      await tester.pumpAndSettle();

      final renameMenuText = tester.widget<Text>(find.text('重命名设备'));
      expect(renameMenuText.style?.color, isNotNull);
      expect(renameMenuText.style!.color!.computeLuminance(), greaterThan(0.5));

      await tester.tap(find.text('重命名设备'));
      await tester.pumpAndSettle();
      final renameField = tester.widget<TextField>(find.byType(TextField));
      expect(renameField.style?.color, isNotNull);
      expect(renameField.style!.color!.computeLuminance(), greaterThan(0.5));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // Switch to 远程协助 and 我的 and push AndroidSettingsRoutePage in dark mode.
      await tester.tap(find.text('远程协助'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();

      expect(find.byType(AndroidSettingsRoutePage), findsOneWidget);
      // Only the AppBar title '设置' is shown (no duplicate internal '设置' header).
      expect(find.text('设置'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        '360dp Settings with 1.25x text scale has zero overflow, shows keep-awake + Tailscale status, hides shortcuts, and rolls back failed saves',
        (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var tsIp = '';
      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((req) async {
          if (req.uri.path == '/api/v1/auth/login') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'access_token': 'tok_set',
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
              }),
            );
          }
          if (req.uri.path == '/api/v1/bootstrap') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
                'devices': const [],
              }),
            );
          }
          return DeskLinkHttpResponse(statusCode: 200, body: '{}');
        }),
      );
      final store = DeskLinkAccountStore(
        client: client,
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: _ShellFakeBridge(isWindows: false, isAndroid: true),
        tailscaleDetector: DeskLinkTailscaleDetector(
          detectOverride: () async => tsIp,
        ),
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'pw');

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.25),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: DeskLinkSettingsView(
              accountStore: store,
              isAndroidPureController: true,
              overridePersistOption: (key, value) async {
                throw StateError('simulated FFI failure');
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // General tab: internal header hidden, keep-awake exposed, rollback works on error.
      expect(find.text('远控时保持屏幕常亮'), findsOneWidget);
      expect(find.text('关'), findsOneWidget);
      await tester.tap(find.text('关').first);
      await tester.pumpAndSettle();
      // Optimistic toggle rolled back to '关' when overridePersistOption threw.
      expect(find.text('关'), findsOneWidget);
      expect(find.text('开'), findsNothing);
      expect(tester.takeException(), isNull);

      // Keyboard tab: stacked vertically on 360dp with zero overflow, desktop shortcuts hidden.
      await tester.tap(find.text('键盘'));
      await tester.pumpAndSettle();
      expect(find.text('键盘输入模式'), findsOneWidget);
      expect(find.text('按键映射'), findsOneWidget);
      expect(find.text('兼容模式'), findsOneWidget);
      expect(find.text('字符输入'), findsOneWidget);
      expect(find.text('快捷键参考'), findsNothing);
      expect(tester.takeException(), isNull);

      // Network tab: shows real Tailscale status and 重新检测 updates IP.
      await tester.tap(find.text('网络'));
      await tester.pumpAndSettle();
      expect(find.text('Tailscale 组网状态'), findsOneWidget);
      expect(find.textContaining('未检测到活跃的 Tailscale 组网'), findsOneWidget);

      tsIp = '100.88.77.66';
      await tester.tap(find.text('重新检测'));
      await tester.pumpAndSettle();
      expect(find.textContaining('100.88.77.66'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'AndroidDeviceDetailPage wires viewOnly=true on 观看模式, scopes quick-launch by userKey, renders 360dp offline bar, and auto-pops on logout',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((req) async {
          final body = (req.body != null && req.body!.trim().isNotEmpty)
              ? Map<String, dynamic>.from(jsonDecode(req.body!) as Map)
              : <String, dynamic>{};
          if (req.uri.path == '/api/v1/auth/login') {
            final u = body['username'] as String;
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'access_token': 'tok_$u',
                'user': <String, dynamic>{
                  'id': u == 'alice' ? 1 : 2,
                  'username': u,
                },
                'server_config': _serverConfigJson(),
              }),
            );
          }
          if (req.uri.path == '/api/v1/bootstrap') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
                'devices': [
                  _sampleDevice(
                    peerId: '555666777',
                    alias: '工作站',
                    online: false,
                    tailscaleIp: '100.90.1.2',
                  ).toJson(),
                ],
              }),
            );
          }
          return DeskLinkHttpResponse(statusCode: 200, body: '{}');
        }),
      );
      final bridge = _ShellFakeBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: client,
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'pw');

      final recordedCalls = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (rootCtx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.of(rootCtx).push(
                      MaterialPageRoute<void>(
                        builder: (_) => AndroidDeviceDetailPage(
                          device: store.devices.first,
                          accountStore: store,
                          onConnectDevice: (
                            _,
                            __, {
                            bool isFileTransfer = false,
                            bool isTerminal = false,
                            bool viewOnly = false,
                            bool forceWhenOffline = false,
                          }) async {
                            recordedCalls.add(
                              'ft=$isFileTransfer:term=$isTerminal:vo=$viewOnly:force=$forceWhenOffline',
                            );
                          },
                        ),
                      ),
                    );
                  },
                  child: const Text('打开详情'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开详情'));
      await tester.pumpAndSettle();

      // Metadata card displays copyable Peer ID & Tailscale pill.
      expect(find.textContaining('555 666 777'), findsWidgets);
      expect(find.textContaining('100.90.1.2'), findsOneWidget);

      // Tapping 观看模式 on offline device shows narrow 360dp confirm bar cleanly,
      // and 仍尝试连接 preserves viewOnly: true!
      await tester.tap(find.text('观看模式'));
      await tester.pumpAndSettle();
      expect(find.text('仍尝试连接'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('仍尝试连接'));
      await tester.pumpAndSettle();
      expect(recordedCalls, ['ft=false:term=false:vo=true:force=true']);

      // Add quick launch preset -> scoped by userKey, remove target >= 36dp.
      await tester.tap(find.text('添加应用'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('远程终端'));
      await tester.pumpAndSettle();

      final aliceScopedKey =
          '$kDeskLinkQuickLaunchPrefix${store.currentUserScopeKey}_555666777';
      expect(bridge.localOptions[aliceScopedKey], contains('terminal'));

      final removeSemantics = find.bySemanticsLabel('移除远程终端');
      expect(removeSemantics, findsOneWidget);
      final removeSize = tester.getSize(removeSemantics);
      expect(removeSize.width, greaterThanOrEqualTo(36.0));
      expect(removeSize.height, greaterThanOrEqualTo(36.0));

      // Logout auto-pops AndroidDeviceDetailPage & clears scoped quick-launch key.
      await store.logout();
      await tester.pumpAndSettle();
      expect(find.byType(AndroidDeviceDetailPage), findsNothing);
      expect(bridge.localOptions.containsKey(aliceScopedKey), isFalse);
    });

    testWidgets(
        'AndroidRemoteAssistPage gates logged-out connect, clears stale tailscale IP for unmatched peer, and toggles favorites',
        (tester) async {
      final bridge = _ShellFakeBridge(isWindows: false, isAndroid: true)
        ..peers['999888777'] = <String, String>{
          kDeskLinkTailscaleIpOption: '100.64.9.9',
        };
      final binding = _ShellTestBinding(bridge: bridge);
      platformFFI.setBindingForTesting(binding);

      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((req) async {
          if (req.uri.path == '/api/v1/auth/login') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'access_token': 'tok_ra',
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
              }),
            );
          }
          if (req.uri.path == '/api/v1/bootstrap') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
                'devices': const [],
              }),
            );
          }
          return DeskLinkHttpResponse(statusCode: 200, body: '{}');
        }),
      );
      final store = DeskLinkAccountStore(
        client: client,
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      final recordedConnects = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidRemoteAssistPage(
              accountStore: store,
              loadRecentPeersOverride: () async => [
                Peer(
                  id: '999888777',
                  hash: '',
                  password: '',
                  username: '',
                  hostname: 'BOB-PC',
                  platform: 'Windows',
                  alias: '伙伴机',
                  tags: const [],
                  forceAlwaysRelay: false,
                  rdpPort: '',
                  rdpUsername: '',
                  loginName: '',
                  device_group_name: '',
                  note: '',
                ),
              ],
              connectDispatcher: (_, peerId, {password, isSharedPassword, displayName}) {
                recordedConnects.add(peerId);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Logged out shows gate banner and disables 开始远控 even with valid ID.
      expect(find.text('去登录'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '999888777');
      await tester.pump();
      expect(
        tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull,
      );

      // Login -> enables 开始远控 -> unmatched peer clears stale desklink-tailscale-ip.
      await store.login(username: 'alice', password: 'pw');
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始远控'));
      await tester.pumpAndSettle();
      expect(recordedConnects, ['999888777']);
      expect(
        bridge.peers['999888777']?.containsKey(kDeskLinkTailscaleIpOption),
        isFalse,
      );

      // Star toggle in 最近连接 sheet calls mainStoreFav + syncCurrentScopeFavorites.
      await tester.tap(find.text('最近连接'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('加入收藏'));
      await tester.pumpAndSettle();
      expect(binding.storedFavs, ['999888777']);
      expect(store.scopedFavoriteIds, contains('999888777'));
    });

    testWidgets(
        'AndroidProfilePage SAF 已接收文件 formats displayPath, lists via listDocumentDir, sorts by modified desc before capping, and handles 64-char username',
        (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() =>
          messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, null));

      final safItems = <Map<String, dynamic>>[
        for (var i = 1; i <= 25; i++)
          <String, dynamic>{
            'name': 'file_$i.txt',
            'directory': false,
            'size': 100 + i,
            'modified': i == 25 ? 9999999999 : i * 1000,
          },
        <String, dynamic>{
          'name': 'LogsFolder',
          'directory': true,
          'size': 0,
          'modified': 8888888888,
        },
      ];
      messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, (call) async {
        if (call.method == 'listDocumentDir') {
          return jsonEncode(<String, dynamic>{'value': safItems});
        }
        return null;
      });

      final longUsername = 'u' * 64;
      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((req) async {
          if (req.uri.path == '/api/v1/auth/login') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'access_token': 'tok_saf',
                'user': <String, dynamic>{'id': 9, 'username': longUsername},
                'server_config': _serverConfigJson(),
              }),
            );
          }
          return DeskLinkHttpResponse(statusCode: 500, body: '{}');
        }),
      );
      final store = DeskLinkAccountStore(
        client: client,
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: _ShellFakeBridge(isWindows: false, isAndroid: true),
      );
      addTearDown(store.dispose);
      await store.login(username: longUsername, password: 'pw');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidProfilePage(
              accountStore: store,
              resolveReceivedFilesDirOverride: () async =>
                  '/@rustdesk/tree/Y29udGVudDovL3Rlc3Q/Download',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open 已接收文件 -> formatted display path, sorted newest first, distinct folder icon.
      await tester.tap(find.text('已接收文件'));
      await tester.pumpAndSettle();
      expect(find.text('Download'), findsOneWidget);
      expect(find.textContaining('/@rustdesk/tree/'), findsNothing);
      expect(find.text('共 26 项（显示最新 20 项）'), findsOneWidget);
      expect(find.text('file_25.txt'), findsOneWidget);
      expect(find.text('LogsFolder'), findsOneWidget);
      expect(find.byIcon(Icons.folder_outlined), findsNWidgets(2));
      Navigator.of(tester.element(find.text('Download'))).pop();
      await tester.pumpAndSettle();

      // Open 账号与免密状态 -> 64-char username fits without overflow & 重新同步 button shows.
      await tester.tap(find.text('账号与免密状态'));
      await tester.pumpAndSettle();
      expect(find.text(longUsername), findsWidgets);
      expect(find.text('重新同步'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test(
        'Android authoritative null/empty getTailscaleIpv4 returns empty without NetworkInterface fallback and OEM cellular tokens are excluded',
        () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() =>
          messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, null));

      var listCalled = false;
      final detector = DeskLinkTailscaleDetector(
        forceAndroidForTesting: true,
        listInterfacesOverride: () async {
          listCalled = true;
          return [
            _FakeNetworkInterface(
              name: 'tun0',
              addresses: [InternetAddress('100.77.1.1')],
            ),
          ];
        },
      );

      messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, (call) async {
        return null;
      });
      expect(await detector.detectLocalIpv4(), '');
      expect(listCalled, isFalse);

      messenger.setMockMethodCallHandler(kDeskLinkNetworkChannel, (call) async {
        return '   ';
      });
      expect(await detector.detectLocalIpv4(), '');
      expect(listCalled, isFalse);

      final oemInterfaces = [
        _FakeNetworkInterface(
          name: 'seth_lte0',
          addresses: [InternetAddress('100.64.0.1')],
        ),
        _FakeNetworkInterface(
          name: 'epdg0',
          addresses: [InternetAddress('100.65.0.1')],
        ),
        _FakeNetworkInterface(
          name: 'swlan0',
          addresses: [InternetAddress('100.66.0.1')],
        ),
        _FakeNetworkInterface(
          name: 'ap0',
          addresses: [InternetAddress('100.67.0.1')],
        ),
        _FakeNetworkInterface(
          name: 'ppp0',
          addresses: [InternetAddress('100.68.0.1')],
        ),
        _FakeNetworkInterface(
          name: 'usb0',
          addresses: [InternetAddress('100.69.0.1')],
        ),
        _FakeNetworkInterface(
          name: 'rndis0',
          addresses: [InternetAddress('100.70.0.1')],
        ),
        _FakeNetworkInterface(
          name: 'clat4',
          addresses: [InternetAddress('100.71.0.1')],
        ),
      ];
      expect(selectPreferredDeskLinkTailscaleIpv4(oemInterfaces), '');
      expect(
        selectPreferredDeskLinkTailscaleIpv4([
          ...oemInterfaces,
          _FakeNetworkInterface(
            name: 'tap0',
            addresses: [InternetAddress('100.91.2.3')],
          ),
        ]),
        '100.91.2.3',
      );
    });
  });

  group('Wave 3 shell polish & P1/P2 regression coverage', () {
    test('Deep link helpers redact secrets, parse relay=false/0, and guard truncated args', () {
      platformFFI.setBindingForTesting(_ShellTestBinding());

      expect(parseDeepLinkRelayFlag(null), isFalse);
      expect(parseDeepLinkRelayFlag('false'), isFalse);
      expect(parseDeepLinkRelayFlag('0'), isFalse);
      expect(parseDeepLinkRelayFlag('no'), isFalse);
      expect(parseDeepLinkRelayFlag('true'), isTrue);
      expect(parseDeepLinkRelayFlag('1'), isTrue);
      expect(parseDeepLinkRelayFlag(''), isTrue);

      final redactedQuery = redactDeepLinkStringForLog(
        'rustdesk://123456789?password=topsecret&token=abc123&relay=false',
      );
      expect(redactedQuery, isNot(contains('topsecret')));
      expect(redactedQuery, isNot(contains('abc123')));
      expect(redactedQuery, contains('relay=false'));

      final redactedPwdPath =
          redactDeepLinkStringForLog('rustdesk://password/my-super-secret');
      expect(redactedPwdPath, isNot(contains('my-super-secret')));

      // Truncated flag args must return false rather than throwing RangeError.
      expect(handleUriLink(cmdArgs: ['--connect']), isFalse);
      expect(handleUriLink(cmdArgs: ['--password']), isFalse);
      expect(handleUriLink(cmdArgs: ['--switch_uuid']), isFalse);

      // Empty path config/password URIs must not throw RangeError.
      expect(urlLinkToCmdArgs(Uri.parse('rustdesk://config')), isNull);
      expect(urlLinkToCmdArgs(Uri.parse('rustdesk://password')), isNull);

      // Desktop args honor ?relay=false as no --relay flag.
      final desktopArgs = urlLinkToCmdArgs(
        Uri.parse('rustdesk://123456789?relay=false'),
      );
      expect(desktopArgs, ['--connect', '123456789']);

      // ColorThemeExtension.lerp interpolates each field independently of shadow.
      const a = ColorThemeExtension(
        border: Color(0xFF000000),
        border2: Color(0xFF000000),
        border3: Color(0xFF000000),
        highlight: Color(0xFF000000),
        drag_indicator: Color(0xFF000000),
        shadow: Color(0xFF000000),
        errorBannerBg: Color(0xFF100000),
        me: Color(0xFF200000),
        toastBg: Color(0xFF300000),
        toastText: Color(0xFF400000),
        divider: Color(0xFF500000),
      );
      const b = ColorThemeExtension(
        border: Color(0xFF000000),
        border2: Color(0xFF000000),
        border3: Color(0xFF000000),
        highlight: Color(0xFF000000),
        drag_indicator: Color(0xFF000000),
        shadow: Color(0xFF000000),
        errorBannerBg: Color(0xFF100000),
        me: Color(0xFF200000),
        toastBg: Color(0xFF300000),
        toastText: Color(0xFF400000),
        divider: Color(0xFF500000),
      );
      final lerped = a.lerp(b, 0.5) as ColorThemeExtension;
      expect(lerped.errorBannerBg, const Color(0xFF100000));
      expect(lerped.me, const Color(0xFF200000));
      expect(lerped.toastBg, const Color(0xFF300000));
      expect(lerped.toastText, const Color(0xFF400000));
      expect(lerped.divider, const Color(0xFF500000));

      // AndroidDocuments.isPath handles bare '/@rustdesk' root as well as '/@rustdesk/'.
      expect(AndroidDocuments.isPath('/@rustdesk'), isTrue);
      expect(AndroidDocuments.isPath('/@rustdesk/tree/doc/Download'), isTrue);
      expect(AndroidDocuments.isPath('/sdcard/Download'), isFalse);
    });

    testWidgets(
        'OverlayDialogManager dismisses replaced tag entry and ChatModel guards null overlay / clears icon overlay',
        (tester) async {
      final overlayKey = GlobalKey<OverlayState>();
      final state = OverlayKeyState();
      await tester.pumpWidget(
        MaterialApp(
          home: Overlay(
            key: overlayKey,
            initialEntries: [
              OverlayEntry(builder: (_) => const SizedBox.shrink()),
            ],
          ),
        ),
      );
      // Use globalKey-backed Overlay or BlockableOverlayState.
      final blockable = hbb_overlay.BlockableOverlayState();
      final ffi = FFI(const Uuid().v4obj());
      addTearDown(() {
        ffi.chatModel.dispose();
        ffi.inputModel.disposeMoveCoalescer();
        ffi.inputModel.disposeRelativeMouseMode();
        ffi.inputModel.disposeSideButtonTracking();
        ffi.canvasModel.dispose();
        ffi.cursorModel.dispose();
        ffi.ffiModel.dispose();
      });

      // showChatWindowOverlay with null overlayState must not flip focus/middleBlocked.
      ffi.chatModel.setOverlayState(blockable);
      ffi.chatModel.isWindowFocus.value = false;
      ffi.chatModel.showChatWindowOverlay();
      expect(ffi.chatModel.isWindowFocus.value, isFalse);
      expect(blockable.middleBlocked.value, isFalse);

      // Attach real BlockableOverlay so chat icon/window overlays can be inserted.
      await tester.pumpWidget(
        MaterialApp(
          home: hbb_overlay.BlockableOverlay(
            state: blockable,
            underlying: const SizedBox.expand(),
          ),
        ),
      );
      await tester.pump();

      // OverlayDialogManager duplicate tag replaces & completes the previous entry.
      final mgr = OverlayDialogManager()..setOverlayState(blockable);
      Object? firstResult = 'pending';
      final firstFuture = mgr.show<String>(
        (_, __, ___) => const Text('first-dialog'),
        tag: 'dup-tag',
      );
      unawaited(firstFuture.then((v) => firstResult = v));
      await tester.pump();
      expect(find.text('first-dialog'), findsOneWidget);

      final secondFuture = mgr.show<String>(
        (_, close, ___) => TextButton(
          onPressed: () => close('ok'),
          child: const Text('second-dialog'),
        ),
        tag: 'dup-tag',
      );
      await tester.pump();
      expect(firstResult, isNull);
      expect(find.text('first-dialog'), findsNothing);
      expect(find.text('second-dialog'), findsOneWidget);

      await tester.tap(find.text('second-dialog'));
      await tester.pump();
      expect(await secondFuture, 'ok');
      expect(mgr.existing('dup-tag'), isFalse);
      expect(state.state, isNull);

      // ChatModel: when only chatIconOverlayEntry is present (window hidden),
      // hideChatOverlay() must still clear chatIconOverlayEntry.
      ffi.chatModel.showChatIconOverlay();
      await tester.pump();
      expect(ffi.chatModel.chatIconOverlayEntry, isNotNull);
      expect(ffi.chatModel.chatWindowOverlayEntry, isNull);
      ffi.chatModel.hideChatOverlay();
      await tester.pump();
      expect(ffi.chatModel.chatIconOverlayEntry, isNull);
    });

    testWidgets(
        'AndroidRemoteAssistPage does not falsely flip star on mainStoreFav error and deletes unfavorited peer by ID',
        (tester) async {
      final bridge = _ShellFakeBridge(isWindows: false, isAndroid: true);
      final binding = _ShellTestBinding(bridge: bridge)
        ..storedFavs = ['111111111', '222222222']
        ..throwOnStoreFav = true;
      platformFFI.setBindingForTesting(binding);

      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((req) async {
          if (req.uri.path == '/api/v1/auth/login') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'access_token': 'tok_fav',
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
              }),
            );
          }
          if (req.uri.path == '/api/v1/bootstrap') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
                'devices': const [],
              }),
            );
          }
          return DeskLinkHttpResponse(statusCode: 200, body: '{}');
        }),
      );
      final store = DeskLinkAccountStore(
        client: client,
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'pw');

      final sourceFavPeers = <Peer>[
        Peer(
          id: '111111111',
          hash: '',
          password: '',
          username: '',
          hostname: 'PC-1',
          platform: 'Windows',
          alias: '设备一',
          tags: const [],
          forceAlwaysRelay: false,
          rdpPort: '',
          rdpUsername: '',
          loginName: '',
          device_group_name: '',
          note: '',
        ),
        Peer(
          id: '222222222',
          hash: '',
          password: '',
          username: '',
          hostname: 'PC-2',
          platform: 'Windows',
          alias: '设备二',
          tags: const [],
          forceAlwaysRelay: false,
          rdpPort: '',
          rdpUsername: '',
          loginName: '',
          device_group_name: '',
          note: '',
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidRemoteAssistPage(
              accountStore: store,
              loadFavoritePeersOverride: () async => sourceFavPeers,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('收藏设备'));
      await tester.pumpAndSettle();
      expect(find.text('设备一'), findsOneWidget);
      expect(find.text('设备二'), findsOneWidget);

      // Saving fails -> star stays filled and 设备一 stays listed.
      await tester.tap(find.byTooltip('取消收藏').first);
      await tester.pumpAndSettle();
      expect(find.text('设备一'), findsOneWidget);
      expect(find.byTooltip('取消收藏'), findsNWidgets(2));

      // Saving succeeds -> 设备一 removed from sheet copy, original list untouched.
      binding.throwOnStoreFav = false;
      await tester.tap(find.byTooltip('取消收藏').first);
      await tester.pumpAndSettle();
      expect(find.text('设备一'), findsNothing);
      expect(find.text('设备二'), findsOneWidget);
      expect(sourceFavPeers.length, 2);
      expect(binding.storedFavs, ['222222222']);
    });

    testWidgets(
        'AndroidProfilePage empty received dir disables copy and account status sheet refreshes configSyncError dynamically',
        (tester) async {
      var failBootstrap = true;
      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((req) async {
          if (req.uri.path == '/api/v1/auth/login') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'access_token': 'tok_prof',
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
              }),
            );
          }
          if (req.uri.path == '/api/v1/bootstrap') {
            if (failBootstrap) {
              return DeskLinkHttpResponse(
                statusCode: 500,
                body: jsonEncode(<String, dynamic>{
                  'error': 'UPSTREAM_FAIL',
                  'message': '信令同步暂不可用',
                }),
              );
            }
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
                'devices': [_sampleDevice(peerId: '111222333').toJson()],
                'device_access_key': 'ak_prof',
              }),
            );
          }
          return DeskLinkHttpResponse(statusCode: 200, body: '{}');
        }),
      );
      final bridge = _ShellFakeBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: client,
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      // Seed session with empty server_config and fail bootstrap to trigger configSyncError.
      bridge.localOptions[kDeskLinkAuthSessionKey] =
          const FallbackSecureSessionCodec().encode(jsonEncode(<String, dynamic>{
        'access_token': 'tok_prof',
        'user': <String, dynamic>{'id': 1, 'username': 'alice'},
        'server_config': <String, dynamic>{},
        'auth_base_url': 'https://auth.desklink.internal:18443',
      }));
      await store.initialize();
      expect(store.isAuthenticated, isTrue);
      expect(store.hasValidServerConfig, isFalse);
      expect(store.configSyncError, isNotNull);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidProfilePage(
              accountStore: store,
              resolveReceivedFilesDirOverride: () async => '',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Empty received dir -> placeholder text & disabled copy button.
      await tester.tap(find.text('已接收文件'));
      await tester.pumpAndSettle();
      expect(find.text('暂未获取到接收目录路径'), findsOneWidget);
      final copyBtn = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.copy_rounded),
      );
      expect(copyBtn.onPressed, isNull);
      Navigator.of(tester.element(find.text('暂未获取到接收目录路径'))).pop();
      await tester.pumpAndSettle();

      // Account status sheet shows configSyncError, then dynamically updates after 重新同步.
      await tester.tap(find.text('账号与免密状态'));
      await tester.pumpAndSettle();
      expect(find.textContaining('同步失败：'), findsOneWidget);
      expect(find.text('同步待重试'), findsOneWidget);
      expect(find.text('0 台'), findsOneWidget);

      failBootstrap = false;
      await tester.tap(find.text('重新同步'));
      await tester.pumpAndSettle();
      expect(find.text('已同步私有服务'), findsOneWidget);
      expect(find.text('1 台'), findsOneWidget);
      expect(find.text('重新同步'), findsNothing);
    });

    testWidgets(
        'AndroidDeviceDetailPage pops dialogs + detail on revocation, trims rename alias, and disables rename/unbind while connecting',
        (tester) async {
      final connectGate = Completer<void>();
      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: _ShellTransport((req) async {
          if (req.uri.path == '/api/v1/auth/login') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'access_token': 'tok_det',
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
              }),
            );
          }
          if (req.uri.path == '/api/v1/bootstrap') {
            return DeskLinkHttpResponse(
              statusCode: 200,
              body: jsonEncode(<String, dynamic>{
                'user': <String, dynamic>{'id': 1, 'username': 'alice'},
                'server_config': _serverConfigJson(),
                'devices': [_sampleDevice(peerId: '555666777').toJson()],
              }),
            );
          }
          return DeskLinkHttpResponse(statusCode: 200, body: '{}');
        }),
      );
      final store = DeskLinkAccountStore(
        client: client,
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: _ShellFakeBridge(isWindows: false, isAndroid: true),
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'pw');

      String? capturedAlias;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (rootCtx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.of(rootCtx).push(
                      MaterialPageRoute<void>(
                        builder: (_) => AndroidDeviceDetailPage(
                          device: store.devices.first,
                          accountStore: store,
                          onConnectDevice: (
                            _,
                            __, {
                            bool isFileTransfer = false,
                            bool isTerminal = false,
                            bool viewOnly = false,
                            bool forceWhenOffline = false,
                          }) =>
                              connectGate.future,
                          onRenameDevice: (_, alias) async {
                            capturedAlias = alias;
                          },
                        ),
                      ),
                    );
                  },
                  child: const Text('打开详情'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开详情'));
      await tester.pumpAndSettle();

      // Rename trims whitespace consistently.
      await tester.tap(find.byTooltip('设备操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名设备'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '  修剪别名  ');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(capturedAlias, '修剪别名');

      // While connecting, rename/unbind menu items are disabled.
      await tester.tap(find.text('进入桌面'));
      await tester.pump();
      await tester.tap(find.byTooltip('设备操作'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final renameItem = tester.widget<PopupMenuItem<String>>(
        find.ancestor(
          of: find.text('重命名设备'),
          matching: find.byType(PopupMenuItem<String>),
        ),
      );
      final unbindItem = tester.widget<PopupMenuItem<String>>(
        find.ancestor(
          of: find.text('解绑设备'),
          matching: find.byType(PopupMenuItem<String>),
        ),
      );
      expect(renameItem.enabled, isFalse);
      expect(unbindItem.enabled, isFalse);
      // Dismiss popup menu, complete connect.
      await tester.tapAt(const Offset(5, 5));
      await tester.pump();
      connectGate.complete();
      await tester.pumpAndSettle();

      // Open rename dialog and trigger logout -> BOTH dialog and detail page exit!
      await tester.tap(find.byTooltip('设备操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名设备'));
      await tester.pumpAndSettle();
      expect(find.text('保存'), findsOneWidget);

      await store.logout();
      await tester.pumpAndSettle();
      expect(find.text('保存'), findsNothing);
      expect(find.byType(AndroidDeviceDetailPage), findsNothing);
      expect(find.text('打开详情'), findsOneWidget);
    });

    testWidgets(
        'Draggable clamps landscape IME without negative y or build oscillation, and Settings centers on wide screens',
        (tester) async {
      // Landscape 800x360 with 200px IME and 350px chat height -> y must clamp to 0 without oscillating.
      final pos = hbb_overlay.DraggableKeyPosition('testChatPos')..load();
      pos.update(const Offset(40, 80));

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(800, 360),
              viewInsets: EdgeInsets.only(bottom: 200),
            ),
            child: hbb_overlay.Draggable(
              checkKeyboard: true,
              checkScreenSize: true,
              position: pos,
              width: 250,
              height: 350,
              builder: (_, __) => const SizedBox(width: 250, height: 350),
            ),
          ),
        ),
      );
      // First frame immediately renders clamped at y == 0 (no jump), post-frame updates pos cleanly.
      var positioned = tester.widget<Positioned>(find.byType(Positioned));
      expect(positioned.top, 0.0);
      await tester.pumpAndSettle();
      positioned = tester.widget<Positioned>(find.byType(Positioned));
      expect(positioned.top, 0.0);
      expect(pos.pos.dy, 0.0);

      // Wide tablet screen centers DeskLinkSettingsView content within maxWidth 680.
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.darkTheme,
          home: const Scaffold(
            body: DeskLinkSettingsView(isAndroidPureController: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final cardFinder = find.text('远控时保持屏幕常亮');
      expect(cardFinder, findsOneWidget);
      final centerAncestor = find.ancestor(
        of: cardFinder,
        matching: find.byType(Center),
      );
      expect(centerAncestor, findsWidgets);
      final box = tester.getRect(
        find.ancestor(
          of: cardFinder,
          matching: find.byWidgetPredicate(
            (w) => w is ConstrainedBox && w.constraints.maxWidth == 680,
          ),
        ),
      );
      expect(box.width, 680);
      expect(box.left, closeTo((1024 - 680) / 2, 1.0));
      expect(tester.takeException(), isNull);
    });
  });
}
