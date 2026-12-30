import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' as common;
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_wallpaper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

class _RecordingTransport implements DeskLinkHttpTransport {
  final List<Map<String, dynamic>> recordedBodies = <Map<String, dynamic>>[];
  final Future<DeskLinkHttpResponse> Function(
    DeskLinkHttpRequest req,
    Map<String, dynamic> body,
  ) handler;

  _RecordingTransport(this.handler);

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) async {
    final body = (request.body != null && request.body!.trim().isNotEmpty)
        ? Map<String, dynamic>.from(jsonDecode(request.body!) as Map)
        : <String, dynamic>{};
    recordedBodies.add(<String, dynamic>{
      'method': request.method,
      'path': request.uri.path,
      'body': body,
    });
    return handler(request, body);
  }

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

  Map<String, String> options = <String, String>{};
  final Map<String, String> localOptions = <String, String>{};
  List<String> favs = <String>[];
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
  Future<String> getPeerOption(String id, String key) async => '';

  @override
  Future<void> setPeerAlias(String id, String alias) async {}

  @override
  Future<void> forgetPassword(String id) async {}

  @override
  Future<void> removePeer(String id) async {}

  @override
  Future<String> getLastRemoteId() async => lastRemoteId;

  @override
  Future<void> clearRemoteId() async {
    lastRemoteId = '';
  }

  @override
  Future<String> getMyId() async => '100200300';

  @override
  Future<String> getUuid() async => 'uuid-wallpaper-host-1';

  @override
  Future<String> getHostname() async => 'WALLPAPER-HOST';

  @override
  Future<bool> isUnattendedEnabled() async => true;
}

Uint8List _makeSolidPng(int width, int height, {int r = 36, int g = 112, int b = 224}) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(
        x,
        y,
        (r + (x * 17) % 40) & 0xff,
        (g + (y * 13) % 40) & 0xff,
        b,
      );
    }
  }
  return img.encodePng(image);
}

Uint8List _makeHighEntropyPng(int width, int height) {
  final image = img.Image(width: width, height: height);
  final rng = math.Random(42);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (y < (height * 3) ~/ 4) {
        image.setPixelRgb(
          x,
          y,
          rng.nextInt(256),
          rng.nextInt(256),
          rng.nextInt(256),
        );
      } else {
        image.setPixelRgb(x, y, 20, 40, 80);
      }
    }
  }
  return img.encodePng(image);
}

void main() {
  group('DeskLinkWallpaper encoding & decoding', () {
    test('encodeDeskLinkWallpaperThumbnailBytes rejects empty/invalid bytes', () {
      expect(encodeDeskLinkWallpaperThumbnailBytes(Uint8List(0)), isNull);
      expect(
        encodeDeskLinkWallpaperThumbnailBytes(
          Uint8List.fromList(utf8.encode('not-an-image')),
        ),
        isNull,
      );
    });

    test('encodeDeskLinkWallpaperThumbnailBytes downscales landscape & portrait to <=480x300 JPEG', () {
      final landscape = _makeSolidPng(1920, 1080);
      final encodedLandscape = encodeDeskLinkWallpaperThumbnailBytes(landscape);
      expect(encodedLandscape, isNotNull);
      expect(encodedLandscape!.length, lessThanOrEqualTo(90 * 1024));
      expect(encodedLandscape.sublist(0, 3), [0xff, 0xd8, 0xff]);
      final decodedLandscape = img.decodeJpg(encodedLandscape);
      expect(decodedLandscape, isNotNull);
      expect(decodedLandscape!.width, 480);
      expect(decodedLandscape.height, 270);

      final portrait = _makeSolidPng(1080, 1920);
      final encodedPortrait = encodeDeskLinkWallpaperThumbnailBytes(portrait);
      expect(encodedPortrait, isNotNull);
      final decodedPortrait = img.decodeJpg(encodedPortrait!);
      expect(decodedPortrait, isNotNull);
      expect(decodedPortrait!.width, lessThanOrEqualTo(480));
      expect(decodedPortrait.height, 300);

      final small = _makeSolidPng(200, 100);
      final encodedSmall = encodeDeskLinkWallpaperThumbnailBytes(small);
      expect(encodedSmall, isNotNull);
      final decodedSmall = img.decodeJpg(encodedSmall!);
      expect(decodedSmall, isNotNull);
      expect(decodedSmall!.width, 200);
      expect(decodedSmall.height, 100);
    });

    test('encodeDeskLinkWallpaperThumbnailBytes falls back to 360x225 quality 62 when primary exceeds 90KB', () {
      final noisy = _makeHighEntropyPng(960, 600);
      final decodedNoisy = img.decodePng(noisy)!;
      final primary480 = img.copyResize(decodedNoisy, width: 480, height: 300);
      final primaryJpg = img.encodeJpg(primary480, quality: 74);
      expect(primaryJpg.length, greaterThan(90 * 1024));

      final encoded = encodeDeskLinkWallpaperThumbnailBytes(noisy);
      expect(encoded, isNotNull);
      expect(encoded!.length, lessThanOrEqualTo(128 * 1024));
      final out = img.decodeJpg(encoded);
      expect(out, isNotNull);
      expect(out!.width, 360);
      expect(out.height, 225);
    });

    test('decodeDeskLinkWallpaper handles empty/malformed input and enforces 32-entry LRU cache', () {
      expect(decodeDeskLinkWallpaper(''), isNull);
      expect(decodeDeskLinkWallpaper('   \n '), isNull);
      expect(decodeDeskLinkWallpaper('not!valid!base64'), isNull);
      expect(decodeDeskLinkWallpaper('A' * 180001), isNull);

      final entries = List<String>.generate(
        34,
        (i) => base64Encode(<int>[0xff, 0xd8, 0xff, 0xe0, i, i + 1]),
      );

      final firstE0 = decodeDeskLinkWallpaper('  ${entries[0]} \n');
      expect(firstE0, isNotNull);
      expect(identical(decodeDeskLinkWallpaper(entries[0]), firstE0), isTrue);

      final firstE1 = decodeDeskLinkWallpaper(entries[1]);
      expect(firstE1, isNotNull);

      // Insert entries 2..33 -> cache holds 32 items; e0 (oldest) gets evicted.
      for (var i = 2; i < entries.length; i++) {
        expect(decodeDeskLinkWallpaper(entries[i]), isNotNull);
      }

      // Touching e1 before e0 check? Wait: with 2..33 (32 entries), e1 was also evicted!
      // Instead check e33 (most recent) is still cached while e0 was evicted.
      final afterEvictE0 = decodeDeskLinkWallpaper(entries[0]);
      expect(afterEvictE0, isNotNull);
      expect(identical(afterEvictE0, firstE0), isFalse);

      final cachedE33 = decodeDeskLinkWallpaper(entries[33]);
      expect(cachedE33, isNotNull);
      expect(identical(decodeDeskLinkWallpaper(entries[33]), cachedE33), isTrue);
    });

    test('captureLocalDesktopWallpaper safely returns null during tests', () async {
      final prev = common.isTest;
      common.isTest = true;
      try {
        expect(await captureLocalDesktopWallpaper(), isNull);
      } finally {
        common.isTest = prev;
      }
      expect(await captureLocalDesktopWallpaper(), isNull);
    });
  });

  group('DeskLinkDeviceInfo & DeskLinkAccountClient wallpaper sync', () {
    test('DeskLinkDeviceInfo JSON roundtrip, copyWith, and equality include wallpaperB64', () {
      final d1 = DeskLinkDeviceInfo.fromJson(<String, dynamic>{
        'peer_id': '100200300',
        'hostname': 'WIN-DEV',
        'alias': '主力机',
        'os': 'windows',
        'online': true,
        'last_seen_at': 1765000000,
        'unattended_enabled': true,
        'bound_at': 1764000000,
        'tailscale_ip': '100.64.0.10',
        'wallpaper_b64': '  /9j/4AAQ  ',
      });
      expect(d1.wallpaperB64, '/9j/4AAQ');
      expect(d1.hasWallpaper, isTrue);
      expect(d1.toJson()['wallpaper_b64'], '/9j/4AAQ');

      final roundtrip = DeskLinkDeviceInfo.fromJson(d1.toJson());
      expect(roundtrip, d1);
      expect(roundtrip.hashCode, d1.hashCode);

      final cleared = d1.copyWith(wallpaperB64: '');
      expect(cleared.wallpaperB64, '');
      expect(cleared.hasWallpaper, isFalse);
      expect(cleared == d1, isFalse);

      final withoutField = DeskLinkDeviceInfo.fromJson(<String, dynamic>{
        'peer_id': '100200300',
        'hostname': 'WIN-DEV',
        'alias': '',
        'os': 'windows',
        'online': false,
        'last_seen_at': 0,
        'unattended_enabled': false,
        'bound_at': 1,
      });
      expect(withoutField.wallpaperB64, '');
      expect(withoutField.hasWallpaper, isFalse);
    });

    test('bindDevice and sendHeartbeat omit wallpaper_b64 when null and include it when set', () async {
      final transport = _RecordingTransport((req, body) async {
        final now = 1765000000;
        return DeskLinkHttpResponse(
          statusCode: 200,
          body: jsonEncode(<String, dynamic>{
            'ok': true,
            'device': <String, dynamic>{
              'peer_id': body['peer_id'] ?? '100200300',
              'hostname': body['hostname'] ?? 'WIN-DEV',
              'alias': body['alias'] ?? '',
              'os': 'windows',
              'online': true,
              'last_seen_at': now,
              'unattended_enabled': body['unattended_enabled'] ?? true,
              'bound_at': now,
              'wallpaper_b64': body['wallpaper_b64'] ?? '',
            },
          }),
        );
      });
      final client = DeskLinkAccountClient(
        baseUrl: 'https://auth.desklink.internal:18443',
        transport: transport,
      );
      addTearDown(client.close);

      await client.bindDevice(
        'tok-1',
        peerId: '100200300',
        deviceUuid: 'uuid-1',
        hostname: 'WIN-DEV',
      );
      expect(transport.recordedBodies[0]['body'].containsKey('wallpaper_b64'), isFalse);

      await client.bindDevice(
        'tok-1',
        peerId: '100200300',
        deviceUuid: 'uuid-1',
        hostname: 'WIN-DEV',
        wallpaperB64: '/9j/4AAQ',
      );
      expect(transport.recordedBodies[1]['body']['wallpaper_b64'], '/9j/4AAQ');

      await client.sendHeartbeat(
        'tok-1',
        peerId: '100200300',
        deviceUuid: 'uuid-1',
        hostname: 'WIN-DEV',
        unattendedEnabled: true,
      );
      expect(transport.recordedBodies[2]['body'].containsKey('wallpaper_b64'), isFalse);

      await client.sendHeartbeat(
        'tok-1',
        peerId: '100200300',
        deviceUuid: 'uuid-1',
        hostname: 'WIN-DEV',
        unattendedEnabled: true,
        wallpaperB64: 'iVBORw0KGgo=',
      );
      expect(transport.recordedBodies[3]['body']['wallpaper_b64'], 'iVBORw0KGgo=');
    });
  });

  group('DeskLinkAccountStore wallpaper fingerprint dedup & fault tolerance', () {
    test('deduplicates unchanged wallpaper, uploads on fingerprint change, resets on unbind/logout, and tolerates failures', () async {
      final serverDevices = <String, Map<String, dynamic>>{};
      final bindBodies = <Map<String, dynamic>>[];
      final heartbeatBodies = <Map<String, dynamic>>[];
      var failNextBind = false;

      final serverKey = base64Encode(List<int>.generate(32, (i) => i + 1));
      final serverCfg = <String, dynamic>{
        'id_server': '192.0.2.10',
        'relay_server': '',
        'key': serverKey,
        'api_server': '',
      };

      final transport = _RecordingTransport((req, body) async {
        final path = req.uri.path;
        if (path == '/api/v1/auth/login') {
          return DeskLinkHttpResponse(
            statusCode: 200,
            body: jsonEncode(<String, dynamic>{
              'access_token': 'tok_wp_1',
              'user': <String, dynamic>{'id': 1, 'username': 'alice'},
              'server_config': serverCfg,
              'device_access_key': 'ak_1',
            }),
          );
        }
        if (path == '/api/v1/bootstrap') {
          return DeskLinkHttpResponse(
            statusCode: 200,
            body: jsonEncode(<String, dynamic>{
              'user': <String, dynamic>{'id': 1, 'username': 'alice'},
              'server_config': serverCfg,
              'devices': serverDevices.values.toList(),
              'device_access_key': 'ak_1',
            }),
          );
        }
        if (path == '/api/v1/auth/logout') {
          return DeskLinkHttpResponse(statusCode: 200, body: '{"ok":true}');
        }
        if (path == '/api/v1/devices/offline') {
          return DeskLinkHttpResponse(statusCode: 200, body: '{"ok":true}');
        }
        if (path == '/api/v1/devices/unbind') {
          serverDevices.remove(body['peer_id']);
          return DeskLinkHttpResponse(
            statusCode: 200,
            body: '{"ok":true,"deleted":true}',
          );
        }
        if (path == '/api/v1/devices/bind') {
          bindBodies.add(Map<String, dynamic>.from(body));
          if (failNextBind) {
            return DeskLinkHttpResponse(
              statusCode: 500,
              body: jsonEncode(<String, dynamic>{
                'error': 'SERVER_ERROR',
                'message': 'boom',
              }),
            );
          }
          final peerId = body['peer_id'] as String;
          final existing = serverDevices[peerId];
          final wp = body.containsKey('wallpaper_b64')
              ? (body['wallpaper_b64'] as String? ?? '')
              : (existing?['wallpaper_b64'] as String? ?? '');
          final record = <String, dynamic>{
            'peer_id': peerId,
            'hostname': body['hostname'] ?? 'HOST',
            'alias': body['alias'] ?? '',
            'os': 'windows',
            'online': true,
            'last_seen_at': 1765000000,
            'unattended_enabled': body['unattended_enabled'] ?? true,
            'bound_at': 1765000000,
            'tailscale_ip': body['tailscale_ip'] ?? '',
            'wallpaper_b64': wp,
          };
          serverDevices[peerId] = record;
          return DeskLinkHttpResponse(
            statusCode: 200,
            body: jsonEncode(<String, dynamic>{'ok': true, 'device': record}),
          );
        }
        if (path == '/api/v1/devices/heartbeat') {
          heartbeatBodies.add(Map<String, dynamic>.from(body));
          final peerId = body['peer_id'] as String;
          final existing = serverDevices[peerId]!;
          final wp = body.containsKey('wallpaper_b64')
              ? (body['wallpaper_b64'] as String? ?? '')
              : (existing['wallpaper_b64'] as String? ?? '');
          final updated = Map<String, dynamic>.from(existing)
            ..['wallpaper_b64'] = wp
            ..['last_seen_at'] = 1765000010;
          serverDevices[peerId] = updated;
          return DeskLinkHttpResponse(
            statusCode: 200,
            body: jsonEncode(<String, dynamic>{'ok': true, 'device': updated}),
          );
        }
        return DeskLinkHttpResponse(statusCode: 404, body: '{"error":"NOT_FOUND"}');
      });

      final wp1 = base64Encode(_makeSolidPng(32, 32, r: 10));
      final wp2 = base64Encode(_makeSolidPng(32, 32, r: 200));

      DeskLinkWallpaperSnapshot? currentSnapshot = DeskLinkWallpaperSnapshot(
        base64Data: wp1,
        fingerprint: '100:1000',
      );
      var shouldThrowCapture = false;

      final store = DeskLinkAccountStore(
        client: DeskLinkAccountClient(
          baseUrl: 'https://auth.desklink.internal:18443',
          transport: transport,
        ),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: _FakeBridge(),
        heartbeatInterval: const Duration(hours: 1),
        wallpaperProvider: () async {
          if (shouldThrowCapture) {
            throw StateError('simulated Win32 capture failure');
          }
          return currentSnapshot;
        },
      );
      addTearDown(store.dispose);

      await store.login(username: 'alice', password: 'pw');

      // Failed bind must not cache fingerprint.
      failNextBind = true;
      await expectLater(
        () => store.bindCurrentHost(),
        throwsA(isA<DeskLinkApiException>()),
      );
      expect(bindBodies.last['wallpaper_b64'], wp1);

      // Successful bind uploads wp1 and caches fingerprint.
      failNextBind = false;
      final bound = await store.bindCurrentHost();
      expect(bound.wallpaperB64, wp1);
      expect(bindBodies.last['wallpaper_b64'], wp1);

      // Subsequent heartbeat with same fingerprint omits wallpaper_b64.
      await store.sendHeartbeatNow();
      expect(heartbeatBodies.last.containsKey('wallpaper_b64'), isFalse);
      expect(store.currentDeviceBinding?.wallpaperB64, wp1);

      // Wallpaper capture throwing or returning null never fails heartbeat.
      shouldThrowCapture = true;
      await store.sendHeartbeatNow();
      expect(heartbeatBodies.last.containsKey('wallpaper_b64'), isFalse);
      expect(store.currentDeviceBinding?.wallpaperB64, wp1);

      shouldThrowCapture = false;
      currentSnapshot = null;
      await store.sendHeartbeatNow();
      expect(heartbeatBodies.last.containsKey('wallpaper_b64'), isFalse);

      // Empty base64 snapshot is also omitted safely.
      currentSnapshot = const DeskLinkWallpaperSnapshot(
        base64Data: '',
        fingerprint: '0:0',
      );
      await store.sendHeartbeatNow();
      expect(heartbeatBodies.last.containsKey('wallpaper_b64'), isFalse);

      // Changing fingerprint triggers new wallpaper upload on heartbeat.
      currentSnapshot = DeskLinkWallpaperSnapshot(
        base64Data: wp2,
        fingerprint: '200:2000',
      );
      await store.sendHeartbeatNow();
      expect(heartbeatBodies.last['wallpaper_b64'], wp2);
      expect(store.currentDeviceBinding?.wallpaperB64, wp2);

      // Repeat heartbeat with new fingerprint omits wallpaper_b64 again.
      await store.sendHeartbeatNow();
      expect(heartbeatBodies.last.containsKey('wallpaper_b64'), isFalse);

      // Unbinding clears cached fingerprint so re-binding uploads again.
      await store.unbindDevice('100200300');
      await store.bindCurrentHost();
      expect(bindBodies.last['wallpaper_b64'], wp2);

      // Logout clears cached fingerprint too.
      await store.logout();
      await store.login(username: 'alice', password: 'pw');
      await store.bindCurrentHost();
      expect(bindBodies.last['wallpaper_b64'], wp2);
    });
  });

  group('DeskLinkWallpaperBackdrop widget', () {
    testWidgets('renders fallback when empty or malformed, and Image.memory when valid', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                SizedBox(
                  width: 120,
                  height: 80,
                  child: DeskLinkWallpaperBackdrop(
                    wallpaperB64: '',
                    fallback: Text('fallback-empty'),
                  ),
                ),
                SizedBox(
                  width: 120,
                  height: 80,
                  child: DeskLinkWallpaperBackdrop(
                    wallpaperB64: '!!!invalid-b64!!!',
                    fallback: Text('fallback-bad'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.text('fallback-empty'), findsOneWidget);
      expect(find.text('fallback-bad'), findsOneWidget);
      expect(find.byType(Image), findsNothing);

      final validJpg = encodeDeskLinkWallpaperThumbnailBytes(_makeSolidPng(64, 48))!;
      final validB64 = base64Encode(validJpg);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                SizedBox(
                  width: 120,
                  height: 80,
                  child: DeskLinkWallpaperBackdrop(
                    wallpaperB64: validB64,
                    dimmed: false,
                    fit: BoxFit.contain,
                    fallback: const Text('fallback-unused-1'),
                  ),
                ),
                SizedBox(
                  width: 120,
                  height: 80,
                  child: DeskLinkWallpaperBackdrop(
                    wallpaperB64: validB64,
                    dimmed: true,
                    fit: BoxFit.cover,
                    fallback: const Text('fallback-unused-2'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(images, hasLength(2));

      expect(images[0].fit, BoxFit.contain);
      expect(images[0].gaplessPlayback, isTrue);
      expect(images[0].filterQuality, FilterQuality.medium);
      expect(images[0].color, isNull);
      expect(images[0].colorBlendMode, isNull);

      expect(images[1].fit, BoxFit.cover);
      expect(images[1].gaplessPlayback, isTrue);
      expect(images[1].filterQuality, FilterQuality.medium);
      expect(images[1].color, isNotNull);
      expect(images[1].colorBlendMode, BlendMode.darken);
      expect(find.text('fallback-unused-1'), findsNothing);
      expect(find.text('fallback-unused-2'), findsNothing);
    });

    testWidgets('falls back via Image.memory errorBuilder when bytes are not a valid image', (tester) async {
      final badImageB64 = base64Encode(utf8.encode('not-a-real-image-stream'));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 120,
              height: 80,
              child: DeskLinkWallpaperBackdrop(
                wallpaperB64: badImageB64,
                fallback: const Text('fallback-corrupt-image'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('fallback-corrupt-image'), findsOneWidget);
    });
  });
}
