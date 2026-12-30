import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/android_home_panel.dart';
import 'package:flutter_hbb/desklink/android_profile_page.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_auth_config.dart';
import 'package:flutter_hbb/desklink/desklink_build_config.dart';
import 'package:flutter_hbb/desklink/desklink_desktop_home.dart';
import 'package:flutter_hbb/desklink/desklink_github_update.dart';
import 'package:flutter_hbb/desklink/desklink_outgoing_session_tracker.dart';
import 'package:flutter_hbb/desklink/desklink_settings_view.dart';
import 'package:flutter_hbb/desklink/desklink_sha256.dart';
import 'package:flutter_hbb/desklink/desklink_tailscale.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desklink/desklink_update_dialog.dart';
import 'package:flutter_hbb/desklink/desklink_update_service.dart';
import 'package:flutter_hbb/desktop/pages/desktop_tab_page.dart'
    show DesktopMainHeaderActions;
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart'
    show DesktopTab, DesktopTabController, DesktopTabType, TabInfo;
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeUpdateInstaller implements DeskLinkUpdateInstaller {
  bool installedWindows = false;
  bool canRequestUnknownSources = true;
  bool openSettingsResult = true;
  bool openFolderResult = true;
  DeskLinkInstallOutcome nextWindowsOutcome =
      const DeskLinkInstallOutcome(DeskLinkInstallStatus.launched);
  DeskLinkInstallOutcome nextAndroidOutcome =
      const DeskLinkInstallOutcome(DeskLinkInstallStatus.launched);

  final List<({String path, bool isInstalled, String? sha256, int? size})>
      windowsInstallCalls =
      <({String path, bool isInstalled, String? sha256, int? size})>[];
  final List<String> androidInstallCalls = <String>[];
  final List<String> openedFolders = <String>[];
  int canRequestCalls = 0;
  int openUnknownSourcesCalls = 0;

  @override
  Future<bool> isInstalledWindows() async => installedWindows;

  @override
  Future<DeskLinkInstallOutcome> installWindows(
    String filePath, {
    required bool isInstalled,
    String? expectedSha256,
    int? expectedSize,
  }) async {
    windowsInstallCalls.add((
      path: filePath,
      isInstalled: isInstalled,
      sha256: expectedSha256,
      size: expectedSize,
    ));
    return nextWindowsOutcome;
  }

  @override
  Future<bool> canRequestAndroidPackageInstalls() async {
    canRequestCalls++;
    return canRequestUnknownSources;
  }

  @override
  Future<bool> openAndroidUnknownSourcesSettings() async {
    openUnknownSourcesCalls++;
    return openSettingsResult;
  }

  @override
  Future<DeskLinkInstallOutcome> installAndroidApk(String filePath) async {
    androidInstallCalls.add(filePath);
    return nextAndroidOutcome;
  }

  @override
  Future<bool> openFolderAndSelectFile(String filePath) async {
    openedFolders.add(filePath);
    return openFolderResult;
  }
}

class _UpdateTestBinding extends Fake implements RustdeskImpl {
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
  String mainGetUserDefaultOption({required String key, dynamic hint}) => '';
}

class _FakeLocalBridge
    implements DeskLinkLocalBridge, DeskLinkPeerOptionBridge {
  @override
  final bool isWindows;
  @override
  final bool isAndroid;
  @override
  final String platformName;

  final Map<String, String> localOptions = <String, String>{};
  Map<String, String> options = <String, String>{};

  _FakeLocalBridge({this.isWindows = true, this.isAndroid = false})
      : platformName = isWindows ? 'windows' : 'android';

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
  Future<void> setPeerOption(String id, String key, String value) async {}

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
  Future<String> getUuid() async => 'uuid-test-001';

  @override
  Future<String> getHostname() async => 'TEST-PC';

  @override
  Future<bool> isUnattendedEnabled() async => true;
}

class _FakeBackendTransport implements DeskLinkHttpTransport {
  final List<DeskLinkDeviceInfo> devices;

  _FakeBackendTransport(this.devices);

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) async {
    final serverConfig = <String, dynamic>{
      'id_server': '192.0.2.10',
      'relay_server': '',
      'key': base64Encode(List<int>.generate(32, (i) => i + 1)),
      'api_server': '',
    };
    if (request.uri.path == '/api/v1/auth/login') {
      return DeskLinkHttpResponse(
        statusCode: 200,
        body: jsonEncode(<String, dynamic>{
          'access_token': 'tok_update_test',
          'user': <String, dynamic>{'id': 1, 'username': 'alice'},
          'server_config': serverConfig,
        }),
      );
    }
    if (request.uri.path == '/api/v1/bootstrap') {
      return DeskLinkHttpResponse(
        statusCode: 200,
        body: jsonEncode(<String, dynamic>{
          'user': <String, dynamic>{'id': 1, 'username': 'alice'},
          'server_config': serverConfig,
          'devices': devices.map((d) => d.toJson()).toList(),
        }),
      );
    }
    return const DeskLinkHttpResponse(statusCode: 200, body: '{}');
  }

  @override
  void close() {}
}

class _FakeServerFFI extends Fake implements FFI {}

class _RealHttpOverrides extends HttpOverrides {}

T _withRealHttp<T>(T Function() body) =>
    HttpOverrides.runWithHttpOverrides(body, _RealHttpOverrides());

Future<DeskLinkAccountStore> _loggedInStore({
  bool isWindows = true,
  bool isAndroid = false,
  List<DeskLinkDeviceInfo> devices = const <DeskLinkDeviceInfo>[],
}) async {
  final client = DeskLinkAccountClient(
    baseUrl: 'https://auth.desklink.internal:18443',
    transport: _FakeBackendTransport(devices),
  );
  final store = DeskLinkAccountStore(
    client: client,
    sessionCodec: const FallbackSecureSessionCodec(),
    bridge: _FakeLocalBridge(isWindows: isWindows, isAndroid: isAndroid),
    tailscaleDetector: DeskLinkTailscaleDetector(detectOverride: () async => ''),
    heartbeatInterval: const Duration(hours: 1),
  );
  await store.login(username: 'alice', password: 'pw');
  return store;
}

DeskLinkReleaseInfo _sampleRelease({
  String platform = 'windows',
  String arch = 'x64',
  String version = '1.5.4',
  int buildNumber = 72,
  String downloadUrl = '/releases/DeskLink-1.5.4-windows-x64-setup.exe',
  String? sha256,
  int fileSize = 73400320,
  String releaseNotes = '1. 优化远程桌面稳定性\n2. 新增应用内增量更新体验',
  bool mandatory = false,
}) {
  return DeskLinkReleaseInfo(
    platform: platform,
    arch: arch,
    channel: 'stable',
    version: version,
    buildNumber: buildNumber,
    downloadUrl: downloadUrl,
    sha256: sha256 ?? deskLinkSha256Hex(utf8.encode('sample-release-binary')),
    fileSize: fileSize,
    releaseNotes: releaseNotes,
    mandatory: mandatory,
    minSupportedVersion: '1.5.0',
    publishedAt: 1765600000,
  );
}

void main() {
  const appName = DeskLinkBuildConfig.appName;
  TestWidgetsFlutterBinding.ensureInitialized();

  late String savedVersion;

  setUp(() {
    isTest = true;
    savedVersion = version;
    version = '1.5.3';
    platformFFI.setBindingForTesting(_UpdateTestBinding());
  });

  tearDown(() {
    version = savedVersion;
    DeskLinkOutgoingSessionTracker.resetInstanceForTesting();
    DeskLinkUpdateService.resetInstanceForTesting();
  });

  if (DeskLinkBuildConfig.updateBaseUrl.isEmpty) {
    test('an unconfigured updater stays idle on manual and background checks', () async {
      final service = DeskLinkUpdateService(
        httpClientFactory: () => fail('unexpected network request'),
      );
      addTearDown(service.dispose);
      expect(service.enabled, isFalse);
      expect((await service.checkForUpdates()).phase, DeskLinkUpdatePhase.idle);
      expect((await service.checkForUpdates(manual: true)).phase, DeskLinkUpdatePhase.idle);
    });
  }

  if (!DeskLinkBuildConfig.isOfficial) {
    test('skipping an automatically downloaded GitHub release hides the banner',
        () async {
      var skipped = '';
      final service = DeskLinkUpdateService(
        config: DeskLinkAuthConfig.fromEnvironment(
          baseUrl: DeskLinkGithubUpdate.repository,
        ),
        writeSkippedVersion: (value) async { skipped = value; },
      );
      addTearDown(service.dispose);
      final release = _sampleRelease();
      service.setSnapshotForTesting(DeskLinkUpdateSnapshot(
        phase: DeskLinkUpdatePhase.readyToInstall,
        availableRelease: release,
        localFilePath: 'already-verified.exe',
      ));
      await service.skipCurrentVersion();
      expect(skipped, release.versionKey);
      expect(service.snapshot.shouldShowBanner, isFalse);
      expect(service.snapshot.availableRelease, release);
    });
  }

  test('updates reject a release for another distribution, platform or architecture', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final release = _sampleRelease().toJson();
    final channel = DeskLinkBuildConfig.updateChannel;
    server.listen((request) async {
      expect(request.uri.queryParameters['channel'], channel);
      request.response.write(jsonEncode({'has_update': true, 'latest': release}));
      await request.response.close();
    });
    final config = DeskLinkAuthConfig.fromEnvironment(
      baseUrl: 'http://127.0.0.1:${server.port}',
    );
    final service = DeskLinkUpdateService(
      config: config,
      httpClientFactory: () => _withRealHttp(() => config.newHttpClient()),
      installer: _FakeUpdateInstaller(),
      platformOverride: 'windows',
      archOverride: 'x64',
      packageInfoLoader: () async => (version: '1.5.3', buildNumber: 71),
    );
    addTearDown(service.dispose);
    release['channel'] = channel;
    for (final mismatch in {'channel': 'other', 'platform': 'android', 'arch': 'arm64'}.entries) {
      final original = release[mismatch.key];
      release[mismatch.key] = mismatch.value;
      final status = await service.checkForUpdates(manual: true);
      expect(status.phase, DeskLinkUpdatePhase.error);
      expect(status.availableRelease, isNull);
      release[mismatch.key] = original;
    }
    expect((await service.checkForUpdates(manual: true)).hasUpdate, isTrue);
  });

  group('deskLinkSha256 & constant-time compare', () {
    test('matches RFC 6234 / NIST test vectors', () {
      expect(
        deskLinkSha256Hex(const <int>[]),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        deskLinkSha256Hex(utf8.encode('abc')),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        deskLinkSha256Hex(
          utf8.encode('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
        ),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
      expect(
        deskLinkSha256Hex(
          utf8.encode(
            'abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu',
          ),
        ),
        'cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1',
      );
    });

    test('streaming irregular chunks equals single-shot digest and compare works',
        () {
      final payload = Uint8List.fromList(
        List<int>.generate(200 * 1024 + 17, (i) => (i * 31 + 7) & 0xFF),
      );
      final singleShot = deskLinkSha256Hex(payload);

      final sink = DeskLinkSha256Sink();
      var offset = 0;
      var step = 1;
      while (offset < payload.length) {
        final end = (offset + step).clamp(0, payload.length);
        sink.add(payload.sublist(offset, end));
        offset = end;
        step = (step * 3) % 199 + 1;
      }
      sink.close();
      expect(sink.digestHex(), singleShot);
      expect(() => sink.add(const [1]), throwsStateError);

      expect(
        deskLinkConstantTimeHexEquals(singleShot.toUpperCase(), singleShot),
        isTrue,
      );
      expect(
        deskLinkConstantTimeHexEquals(
          singleShot,
          '0${singleShot.substring(1)}',
        ),
        isFalse,
      );
      expect(deskLinkConstantTimeHexEquals('', ''), isFalse);
      expect(deskLinkConstantTimeHexEquals('abc', 'abcd'), isFalse);
    });
  });

  group('compareDeskLinkVersions & URL/JSON contracts', () {
    test('compares semver segments, prerelease tags, and build numbers', () {
      expect(compareDeskLinkVersions('1.5.3', 71, 'v1.5.3', 71), 0);
      expect(compareDeskLinkVersions('1.5', 0, '1.5.0', 0), 0);
      expect(compareDeskLinkVersions('1.5.4', 72, '1.5.3', 71), greaterThan(0));
      expect(compareDeskLinkVersions('1.10.0', 1, '1.9.9', 999), greaterThan(0));
      expect(compareDeskLinkVersions('2.0.0', 1, '1.99.99', 999), greaterThan(0));
      expect(compareDeskLinkVersions('1.5.4', 72, '1.5.4', 71), greaterThan(0));
      expect(compareDeskLinkVersions('1.5.4-rc.1', 72, '1.5.4', 72), lessThan(0));
      expect(
        compareDeskLinkVersions('1.5.4-rc.2', 72, '1.5.4-rc.1', 72),
        greaterThan(0),
      );
    });

    test('parses latest API envelope and resolves relative download_url', () {
      final config = DeskLinkAuthConfig.fromEnvironment(
        baseUrl: 'https://updates.example.org/xx-link',
      );
      final sha = deskLinkSha256Hex(utf8.encode('installer-bytes'));
      final parsed = DeskLinkUpdateCheckResponse.fromJson(<String, dynamic>{
        'has_update': true,
        'current_version': '1.5.3',
        'current_build': 71,
        'latest': <String, dynamic>{
          'platform': 'windows',
          'arch': 'x64',
          'channel': 'stable',
          'version': '1.5.4',
          'build_number': 72,
          'download_url': '/releases/DeskLink-1.5.4-windows-x64-setup.exe',
          'sha256': sha,
          'file_size': 15,
          'release_notes': 'Bug fixes',
          'mandatory': false,
          'min_supported_version': '1.5.0',
          'published_at': 1765600000,
        },
      });

      expect(parsed.hasUpdate, isTrue);
      expect(parsed.latest, isNotNull);
      expect(
        DeskLinkUpdateService.resolveDownloadUri(
          config,
          parsed.latest!.downloadUrl,
        ).toString(),
        'https://updates.example.org/xx-link/releases/DeskLink-1.5.4-windows-x64-setup.exe',
      );

      final noUpdate = DeskLinkUpdateCheckResponse.fromJson(<String, dynamic>{
        'has_update': false,
        'current_version': '1.5.4',
        'current_build': 72,
        'latest': null,
      });
      expect(noUpdate.hasUpdate, isFalse);
      expect(noUpdate.latest, isNull);
    });

    test('rejects non-loopback HTTP for check URL, download_url, and redirects',
        () async {
      expect(
        () => DeskLinkAuthConfig.fromEnvironment(
          baseUrl: 'http://updates.example.com/xx-link',
        ),
        throwsA(isA<DeskLinkAuthConfigException>()),
      );
      expect(
        () => DeskLinkUpdateService.validateUpdateUri(
          Uri.parse('http://updates.example.com/api/v1/updates/latest'),
        ),
        throwsA(isA<DeskLinkAuthConfigException>()),
      );

      final remoteConfig = DeskLinkAuthConfig.fromEnvironment(
        baseUrl: 'https://updates.example.org/xx-link',
      );
      expect(
        () => DeskLinkUpdateService.resolveDownloadUri(
          remoteConfig,
          'http://cdn.example.com/DeskLink.exe',
        ),
        throwsA(isA<DeskLinkAuthConfigException>()),
      );

      // Local loopback server attempting to redirect to non-loopback http://
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final payload = Uint8List.fromList(utf8.encode('good-payload'));
      final payloadSha = deskLinkSha256Hex(payload);

      server.listen((req) async {
        if (req.uri.path == '/check-redirect/api/v1/updates/latest') {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(
            HttpHeaders.locationHeader,
            'http://evil.example.com/api/v1/updates/latest',
          );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/v1/updates/latest') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'has_update': true,
            'current_version': '1.5.3',
            'current_build': 71,
            'latest': <String, dynamic>{
              'platform': 'windows',
              'arch': 'x64',
              'channel': 'stable',
              'version': '1.5.4',
              'build_number': 72,
              'download_url': '/redirect-downgrade',
              'sha256': payloadSha,
              'file_size': payload.length,
              'release_notes': 'notes',
              'mandatory': false,
              'min_supported_version': '1.5.0',
              'published_at': 1765600000,
            },
          }));
          await req.response.close();
          return;
        }
        if (req.uri.path == '/redirect-downgrade') {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(
            HttpHeaders.locationHeader,
            'http://evil-cdn.example.com/DeskLink.exe',
          );
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final tempUpdates = await Directory.systemTemp.createTemp('dl_redir_');
      addTearDown(() async {
        if (await tempUpdates.exists()) {
          await tempUpdates.delete(recursive: true);
        }
      });

      final checkRedirectConfig = DeskLinkAuthConfig.fromEnvironment(
        baseUrl: 'http://127.0.0.1:${server.port}/check-redirect',
      );
      final checkRedirectService = DeskLinkUpdateService(
        config: checkRedirectConfig,
        channel: 'stable',
        httpClientFactory: () =>
            _withRealHttp(() => checkRedirectConfig.newHttpClient()),
        updatesDirectoryProvider: () async => tempUpdates,
        packageInfoLoader: () async => (version: '1.5.3', buildNumber: 71),
        platformOverride: 'windows',
        archOverride: 'x64',
      );
      addTearDown(checkRedirectService.dispose);
      final checkRedirSnap =
          await checkRedirectService.checkForUpdates(manual: true);
      expect(checkRedirSnap.phase, DeskLinkUpdatePhase.error);
      expect(checkRedirSnap.errorMessage, contains('https://'));

      final localConfig = DeskLinkAuthConfig.fromEnvironment(
        baseUrl: 'http://127.0.0.1:${server.port}',
      );
      final service = DeskLinkUpdateService(
        config: localConfig,
        channel: 'stable',
        httpClientFactory: () =>
            _withRealHttp(() => localConfig.newHttpClient()),
        updatesDirectoryProvider: () async => tempUpdates,
        packageInfoLoader: () async => (version: '1.5.3', buildNumber: 71),
        platformOverride: 'windows',
        archOverride: 'x64',
      );
      addTearDown(service.dispose);

      final checked = await service.checkForUpdates(manual: true);
      expect(checked.phase, DeskLinkUpdatePhase.available);

      // Download redirect to http://evil-cdn.example.com is rejected.
      final downloaded = await service.downloadUpdate();
      expect(downloaded.phase, DeskLinkUpdatePhase.error);
      expect(downloaded.errorMessage, contains('https://'));
      expect(downloaded.localFilePath, isNull);
    });
  });

  group('Streaming download, verification, cache hit, cancel, and skip', () {
    test(
        'streams chunks, reports throttled progress, cleans stale files, and reuses verified cache',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final tempUpdates = await Directory.systemTemp.createTemp('dl_stream_');
      addTearDown(() async {
        if (await tempUpdates.exists()) {
          await tempUpdates.delete(recursive: true);
        }
      });

      // Plant a stale older installer file to confirm cleanup.
      final staleFile = File(p.join(tempUpdates.path, 'DeskLink-1.5.2-69-x64.exe'));
      await staleFile.writeAsBytes(const [1, 2, 3]);

      final binary = Uint8List.fromList(
        List<int>.generate(64 * 1024, (i) => (i * 17 + 3) & 0xFF),
      );
      final expectedSha = deskLinkSha256Hex(binary);

      var checkRequests = 0;
      var downloadRequests = 0;
      late Map<String, String> capturedQuery;

      server.listen((req) async {
        if (req.uri.path == '/api/v1/updates/latest') {
          checkRequests++;
          capturedQuery = Map<String, String>.from(req.uri.queryParameters);
          await Future<void>.delayed(const Duration(milliseconds: 25));
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'has_update': true,
            'current_version': '1.5.3',
            'current_build': 71,
            'latest': <String, dynamic>{
              'platform': 'windows',
              'arch': 'x64',
              'channel': 'stable',
              'version': '1.5.4',
              'build_number': 72,
              'download_url': '/releases/DeskLink-1.5.4-72-x64.exe',
              'sha256': expectedSha,
              'file_size': binary.length,
              'release_notes': 'Release 1.5.4 notes',
              'mandatory': false,
              'min_supported_version': '1.5.0',
              'published_at': 1765600000,
            },
          }));
          await req.response.close();
          return;
        }
        if (req.uri.path == '/releases/DeskLink-1.5.4-72-x64.exe') {
          downloadRequests++;
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = binary.length;
          const chunkSize = 16 * 1024;
          for (var i = 0; i < binary.length; i += chunkSize) {
            final end = (i + chunkSize).clamp(0, binary.length);
            req.response.add(binary.sublist(i, end));
            await req.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      var fakeClock = DateTime(2026, 12, 14, 12, 0, 0);
      final config = DeskLinkAuthConfig.fromEnvironment(
        baseUrl: 'http://127.0.0.1:${server.port}',
      );
      final installer = _FakeUpdateInstaller();
      var persistedSkip = '';

      final service = DeskLinkUpdateService(
        config: config,
        channel: 'stable',
        installer: installer,
        httpClientFactory: () => _withRealHttp(() => config.newHttpClient()),
        updatesDirectoryProvider: () async => tempUpdates,
        packageInfoLoader: () async => (version: '1.5.3', buildNumber: 71),
        platformOverride: 'windows',
        archOverride: 'x64',
        readSkippedVersion: () => persistedSkip,
        writeSkippedVersion: (v) async => persistedSkip = v,
        now: () {
          fakeClock = fakeClock.add(const Duration(milliseconds: 200));
          return fakeClock;
        },
        progressNotifyInterval: const Duration(milliseconds: 150),
      );
      addTearDown(service.dispose);

      final phases = <DeskLinkUpdatePhase>[];
      final progresses = <double>[];
      service.addListener(() {
        phases.add(service.snapshot.phase);
        if (service.snapshot.phase == DeskLinkUpdatePhase.downloading &&
            service.snapshot.progress != null) {
          progresses.add(service.snapshot.progress!);
        }
      });

      // Concurrent check calls dedupe into 1 HTTP request.
      final results = await Future.wait([
        service.checkForUpdates(manual: true),
        service.checkForUpdates(manual: true),
      ]);
      expect(checkRequests, 1);
      expect(results[0].phase, DeskLinkUpdatePhase.available);
      expect(results[1].phase, DeskLinkUpdatePhase.available);
      expect(capturedQuery, <String, String>{
        'platform': 'windows',
        'arch': 'x64',
        'current_version': '1.5.3',
        'current_build': '71',
        'channel': 'stable',
      });

      final doneSnap = await service.downloadUpdate();
      expect(downloadRequests, 1);
      expect(doneSnap.phase, DeskLinkUpdatePhase.readyToInstall);
      expect(doneSnap.progress, 1.0);
      expect(doneSnap.localFilePath, isNotNull);
      expect(
        p.basename(doneSnap.localFilePath!),
        '${DeskLinkBuildConfig.appName}-1.5.4-72-${expectedSha.substring(0, 8)}-windows-x64-setup.exe',
      );
      expect(await File(doneSnap.localFilePath!).readAsBytes(), binary);
      expect(await File('${doneSnap.localFilePath!}.part').exists(), isFalse);
      expect(await staleFile.exists(), isFalse);
      expect(phases, contains(DeskLinkUpdatePhase.verifying));
      expect(progresses.any((p) => p > 0 && p < 1.0), isTrue);

      // Re-clicking download hits local verified cache with 0 extra HTTP requests.
      final cachedSnap = await service.downloadUpdate();
      expect(downloadRequests, 1);
      expect(cachedSnap.phase, DeskLinkUpdatePhase.readyToInstall);
      expect(cachedSnap.localFilePath, doneSnap.localFilePath);

      // Skip persistence checks.
      await service.skipCurrentVersion();
      expect(persistedSkip, '1.5.4+72');
      expect(service.snapshot.isVersionSkipped, isTrue);
      expect(service.snapshot.shouldShowBanner, isTrue); // readyToInstall stays visible!

      // On available phase, skipped hides banner.
      service.setSnapshotForTesting(
        service.snapshot.copyWith(
          phase: DeskLinkUpdatePhase.available,
          clearLocalFilePath: true,
        ),
      );
      expect(service.snapshot.isVersionSkipped, isTrue);
      expect(service.snapshot.shouldShowBanner, isFalse);

      // Mandatory update ignores skip.
      service.setSnapshotForTesting(
        service.snapshot.copyWith(
          availableRelease: _sampleRelease(mandatory: true),
        ),
      );
      expect(service.snapshot.isVersionSkipped, isFalse);
      expect(service.snapshot.shouldShowBanner, isTrue);
    });

    test('resumes a truncated package and verifies the complete file', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final dir = await Directory.systemTemp.createTemp('dl_resume_');
      addTearDown(() => dir.delete(recursive: true));
      final bytes = utf8.encode('complete-package');
      final ranges = <String?>[];
      server.listen((req) async {
        ranges.add(req.headers.value(HttpHeaders.rangeHeader));
        if (ranges.length == 1) {
          req.response.add(bytes.sublist(0, 5));
        } else {
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 5-15/16');
          req.response.add(bytes.sublist(5));
        }
        await req.response.close();
      });
      final config = DeskLinkAuthConfig.fromEnvironment(
        baseUrl: 'http://127.0.0.1:${server.port}',
      );
      final service = DeskLinkUpdateService(
        config: config,
        httpClientFactory: () => _withRealHttp(() => config.newHttpClient()),
        updatesDirectoryProvider: () async => dir,
        platformOverride: 'windows',
      );
      addTearDown(service.dispose);
      service.setSnapshotForTesting(DeskLinkUpdateSnapshot(
        phase: DeskLinkUpdatePhase.available,
        availableRelease: _sampleRelease(
          sha256: deskLinkSha256Hex(bytes),
          fileSize: bytes.length,
        ),
      ));
      final done = await service.downloadUpdate();
      expect(done.phase, DeskLinkUpdatePhase.readyToInstall);
      expect(ranges, [null, 'bytes=5-']);
      expect(await File(done.localFilePath!).readAsBytes(), bytes);
    });

    test('resumes a saved .part after relaunch without truncating it', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final dir = await Directory.systemTemp.createTemp('dl_saved_resume_');
      addTearDown(() => dir.delete(recursive: true));
      final bytes = utf8.encode('complete-package');
      final sha = deskLinkSha256Hex(bytes);
      final partial = File(p.join(
        dir.path,
        '${DeskLinkBuildConfig.appName}-1.5.4-72-${sha.substring(0, 8)}-windows-x64-setup.exe.part',
      ));
      await partial.writeAsBytes(bytes.sublist(0, 5));
      String? requestedRange;
      server.listen((req) async {
        requestedRange = req.headers.value(HttpHeaders.rangeHeader);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 5-15/16');
        req.response.add(bytes.sublist(5));
        await req.response.close();
      });
      final config = DeskLinkAuthConfig.fromEnvironment(
        baseUrl: 'http://127.0.0.1:${server.port}',
      );
      final service = DeskLinkUpdateService(
        config: config,
        httpClientFactory: () => _withRealHttp(() => config.newHttpClient()),
        updatesDirectoryProvider: () async => dir,
        platformOverride: 'windows',
      );
      addTearDown(service.dispose);
      service.setSnapshotForTesting(DeskLinkUpdateSnapshot(
        phase: DeskLinkUpdatePhase.available,
        availableRelease: _sampleRelease(
          sha256: deskLinkSha256Hex(bytes),
          fileSize: bytes.length,
        ),
      ));
      final done = await service.downloadUpdate();
      expect(done.phase, DeskLinkUpdatePhase.readyToInstall);
      expect(requestedRange, 'bytes=5-');
      expect(await File(done.localFilePath!).readAsBytes(), bytes);
      expect(await partial.exists(), isFalse);
    });

    test('deletes .part on SHA-256 mismatch and supports cancelDownload cleanup',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final tempUpdates = await Directory.systemTemp.createTemp('dl_fail_');
      addTearDown(() async {
        if (await tempUpdates.exists()) {
          await tempUpdates.delete(recursive: true);
        }
      });

      final realBytes = Uint8List.fromList(utf8.encode('expected-binary-data'));
      final wrongBytes = Uint8List.fromList(utf8.encode('tampered-binary-data'));
      final expectedSha = deskLinkSha256Hex(realBytes);
      final slowDownloadGate = Completer<void>();

      server.listen((req) async {
        if (req.uri.path == '/bad-hash') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = wrongBytes.length;
          req.response.add(wrongBytes);
          await req.response.close();
          return;
        }
        if (req.uri.path == '/slow-cancel') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = 1024;
          req.response.add(List<int>.filled(64, 0x41));
          await req.response.flush();
          await slowDownloadGate.future.timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          );
          try {
            await req.response.close();
          } catch (_) {}
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final config = DeskLinkAuthConfig.fromEnvironment(
        baseUrl: 'http://127.0.0.1:${server.port}',
      );
      final service = DeskLinkUpdateService(
        config: config,
        httpClientFactory: () => _withRealHttp(() => config.newHttpClient()),
        updatesDirectoryProvider: () async => tempUpdates,
        platformOverride: 'windows',
        archOverride: 'x64',
      );
      addTearDown(() {
        if (!slowDownloadGate.isCompleted) slowDownloadGate.complete();
        service.dispose();
      });

      // 1) SHA-256 mismatch -> error and .part deleted.
      service.setSnapshotForTesting(
        DeskLinkUpdateSnapshot(
          phase: DeskLinkUpdatePhase.available,
          currentVersion: '1.5.3',
          currentBuild: 71,
          availableRelease: _sampleRelease(
            downloadUrl: '/bad-hash',
            sha256: expectedSha,
            fileSize: realBytes.length,
          ),
        ),
      );

      final mismatchSnap = await service.downloadUpdate();
      expect(mismatchSnap.phase, DeskLinkUpdatePhase.error);
      expect(mismatchSnap.errorMessage, contains('SHA-256'));
      expect(mismatchSnap.localFilePath, isNull);
      expect(tempUpdates.listSync(), isEmpty);

      // 2) Cancel mid-stream -> clean return to available and .part deleted.
      service.setSnapshotForTesting(
        DeskLinkUpdateSnapshot(
          phase: DeskLinkUpdatePhase.available,
          currentVersion: '1.5.3',
          currentBuild: 71,
          availableRelease: _sampleRelease(
            downloadUrl: '/slow-cancel',
            sha256: expectedSha,
            fileSize: 1024,
          ),
        ),
      );

      final dlFuture = service.downloadUpdate();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await service.cancelDownload();
      if (!slowDownloadGate.isCompleted) slowDownloadGate.complete();
      final cancelledSnap = await dlFuture;

      expect(cancelledSnap.phase, DeskLinkUpdatePhase.available);
      expect(cancelledSnap.downloadedBytes, 0);
      expect(cancelledSnap.localFilePath, isNull);
      expect(tempUpdates.listSync(), isEmpty);
    });
  });

  group('Windows & Android installers and platform channels', () {
    test('detectInstalledWindows distinguishes installed vs portable paths',
        () {
      expect(
        DeskLinkPlatformUpdateInstaller.detectInstalledWindows(
          resolvedExecutable: 'C:/Program Files/$appName/$appName.exe',
          environment: const {'ProgramFiles': r'C:\Program Files'},
          fileExists: (path) =>
              path.toLowerCase() == 'c:\\program files\\$appName\\$appName.exe'.toLowerCase(),
        ),
        isTrue,
      );
      expect(
        DeskLinkPlatformUpdateInstaller.detectInstalledWindows(
          resolvedExecutable: 'D:/Tools/$appName-portable/$appName.exe',
          environment: const {'ProgramFiles': r'C:\Program Files'},
          fileExists: (path) =>
              path.toLowerCase() == 'c:\\program files\\$appName\\$appName.exe'.toLowerCase(),
        ),
        isFalse,
      );
      expect(
        DeskLinkPlatformUpdateInstaller.detectInstalledWindows(
          resolvedExecutable: 'D:/Apps/$appName/$appName.exe',
          environment: const {'ProgramFiles': r'C:\Program Files'},
          fileExists: (_) => false,
          isInstalledBridge: () => true,
        ),
        isTrue,
      );
      expect(
        DeskLinkPlatformUpdateInstaller.detectInstalledWindows(
          resolvedExecutable: 'D:/Tools/$appName-portable/$appName.exe',
          environment: const {'ProgramFiles': r'C:\Program Files'},
          fileExists: (_) => false,
          isInstalledBridge: () => true,
        ),
        isFalse,
      );
    });

    test('verified Windows bridge handles success, cancel, error, and timeout',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('dl_vbridge_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final bytes = const [77, 90, 144, 0];
      final sha = deskLinkSha256Hex(bytes);
      final exeFile = File(p.join(
        tempDir.path,
        '${DeskLinkBuildConfig.appName}-1.5.4-72-${sha.substring(0, 8)}-windows-x64-setup.exe',
      ));
      await exeFile.writeAsBytes(bytes);

      Future<void> Function(Map<String, dynamic> evt)? registered;
      var unregisteredCount = 0;
      Map<String, dynamic>? sentPayload;

      DeskLinkPlatformUpdateInstaller makeInstaller({
        required Map<String, dynamic>? eventToPush,
        Duration timeout = const Duration(seconds: 2),
      }) {
        return DeskLinkPlatformUpdateInstaller(
          verifiedUpdateTimeout: timeout,
          registerEventHandlerOverride: (eventName, handlerName, handler,
              {bool replace = false}) {
            expect(eventName, kDeskLinkUpdateToVerifiedResEvent);
            registered = handler;
            return true;
          },
          unregisterEventHandlerOverride: (eventName, handlerName) {
            expect(eventName, kDeskLinkUpdateToVerifiedResEvent);
            unregisteredCount++;
          },
          setCommonOverride: (key, value) async {
            expect(key, kDeskLinkUpdateToVerifiedKey);
            sentPayload =
                Map<String, dynamic>.from(jsonDecode(value) as Map);
            if (eventToPush != null) {
              await registered!(eventToPush);
            }
          },
        );
      }

      final okRes = await makeInstaller(eventToPush: <String, dynamic>{
        'name': kDeskLinkUpdateToVerifiedResEvent,
        'success': true,
        'cancelled': false,
        'error': '',
      }).installWindows(
        exeFile.path,
        isInstalled: true,
        expectedSha256: sha,
        expectedSize: bytes.length,
      );
      expect(okRes.status, DeskLinkInstallStatus.launched);
      expect(sentPayload?['sha256'], sha);
      expect(sentPayload?['size'], bytes.length);

      final cancelRes = await makeInstaller(eventToPush: <String, dynamic>{
        'name': kDeskLinkUpdateToVerifiedResEvent,
        'success': false,
        'cancelled': true,
        'error': 'cancelled',
      }).installWindows(
        exeFile.path,
        isInstalled: true,
        expectedSha256: sha,
        expectedSize: bytes.length,
      );
      expect(cancelRes.status, DeskLinkInstallStatus.uacCancelled);

      final failRes = await makeInstaller(eventToPush: <String, dynamic>{
        'name': kDeskLinkUpdateToVerifiedResEvent,
        'success': false,
        'cancelled': false,
        'error': 'signature mismatch',
      }).installWindows(
        exeFile.path,
        isInstalled: true,
        expectedSha256: sha,
        expectedSize: bytes.length,
      );
      expect(failRes.status, DeskLinkInstallStatus.failed);
      expect(failRes.message, contains('signature mismatch'));

      final timeoutRes = await makeInstaller(
        eventToPush: null,
        timeout: const Duration(milliseconds: 50),
      ).installWindows(
        exeFile.path,
        isInstalled: true,
        expectedSha256: sha,
        expectedSize: bytes.length,
      );
      expect(timeoutRes.status, DeskLinkInstallStatus.failed);
      expect(unregisteredCount, 4);
    });

    test('Windows UAC cancel keeps verified file and allows clean retry',
        () async {
      final tempUpdates = await Directory.systemTemp.createTemp('dl_win_');
      addTearDown(() async {
        if (await tempUpdates.exists()) {
          await tempUpdates.delete(recursive: true);
        }
      });
      const exeBytes = [77, 90, 144, 0];
      final exeSha = deskLinkSha256Hex(exeBytes);
      final exeFile = File(p.join(
        tempUpdates.path,
        '${DeskLinkBuildConfig.appName}-1.5.4-72-${exeSha.substring(0, 8)}-windows-x64-setup.exe',
      ));
      await exeFile.writeAsBytes(exeBytes);

      final installer = _FakeUpdateInstaller()
        ..installedWindows = true
        ..nextWindowsOutcome = const DeskLinkInstallOutcome(
          DeskLinkInstallStatus.uacCancelled,
          nativeCode: 5,
          message: '已取消管理员权限授权',
        );

      var closeSubWindowsCalls = 0;
      final service = DeskLinkUpdateService(
        installer: installer,
        updatesDirectoryProvider: () async => tempUpdates,
        platformOverride: 'windows',
        archOverride: 'x64',
        closeSubWindowsBeforeUpdate: () async => closeSubWindowsCalls++,
      );
      addTearDown(service.dispose);

      service.setSnapshotForTesting(
        DeskLinkUpdateSnapshot(
          phase: DeskLinkUpdatePhase.readyToInstall,
          currentVersion: '1.5.3',
          currentBuild: 71,
          availableRelease: _sampleRelease(
            sha256: exeSha,
            fileSize: exeBytes.length,
          ),
          localFilePath: exeFile.path,
          isInstalledWindows: true,
        ),
      );

      final afterCancel = await service.installDownloadedUpdate();
      expect(afterCancel.phase, DeskLinkUpdatePhase.readyToInstall);
      expect(afterCancel.localFilePath, exeFile.path);
      expect(await exeFile.exists(), isTrue);
      expect(afterCancel.statusMessage, contains('已取消'));
      expect(closeSubWindowsCalls, 1);
      expect(installer.windowsInstallCalls.single.isInstalled, isTrue);
      expect(installer.windowsInstallCalls.single.sha256, exeSha);
      expect(installer.windowsInstallCalls.single.size, exeBytes.length);

      installer.nextWindowsOutcome =
          const DeskLinkInstallOutcome(DeskLinkInstallStatus.launched);
      final afterRetry = await service.installDownloadedUpdate();
      expect(afterRetry.phase, DeskLinkUpdatePhase.readyToInstall);
      expect(installer.windowsInstallCalls, hasLength(2));

      await service.openDownloadedFolder();
      expect(installer.openedFolders, [exeFile.path]);

      // Tampered file fails re-verification, is deleted, and never launches installer.
      await exeFile.writeAsBytes(const [0, 0, 0, 0]);
      final tampered = await service.installDownloadedUpdate();
      expect(tampered.phase, DeskLinkUpdatePhase.error);
      expect(tampered.localFilePath, isNull);
      expect(await exeFile.exists(), isFalse);
      expect(installer.windowsInstallCalls, hasLength(2));
    });

    test(
        'restarts cleanly on HTTP 200 size mismatch, compares real build numbers, '
        'and enforces min_supported_version as mandatory', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final dir = await Directory.systemTemp.createTemp('dl_p22_p23_');
      addTearDown(() => dir.delete(recursive: true));

      final payload = utf8.encode('hotfix-v2'); // 9 bytes, smaller than stale .part!
      final payloadSha = deskLinkSha256Hex(payload);
      final sha8 = payloadSha.substring(0, 8);
      final stalePart = File(p.join(
        dir.path,
        '${DeskLinkBuildConfig.appName}-1.5.4-73-$sha8-windows-x64-setup.exe.part',
      ));
      // Write 12 bytes (> 9 bytes) to trigger mismatch restart if size unknown,
      // and also test exact mismatch against expected fileSize with smaller .part.
      await stalePart.writeAsBytes(utf8.encode('old-pre'));
      var downloadHits = 0;
      Map<String, dynamic> checkPayload = <String, dynamic>{};

      server.listen((req) async {
        if (req.uri.path == '/api/v1/updates/latest') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(checkPayload));
          await req.response.close();
          return;
        }
        downloadHits++;
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (downloadHits == 1) {
          expect(range, 'bytes=7-');
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = payload.length;
          req.response.add(payload);
        } else {
          expect(range, isNull);
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = payload.length;
          req.response.add(payload);
        }
        await req.response.close();
      });

      final config = DeskLinkAuthConfig.fromEnvironment(
        baseUrl: 'http://127.0.0.1:${server.port}',
      );
      final service = DeskLinkUpdateService(
        config: config,
        channel: 'stable',
        httpClientFactory: () => _withRealHttp(() => config.newHttpClient()),
        updatesDirectoryProvider: () async => dir,
        packageInfoLoader: () async => (version: '1.5.4', buildNumber: 72),
        platformOverride: 'windows',
        archOverride: 'x64',
      );
      addTearDown(service.dispose);

      // 1) Same version & same build -> upToDate even if has_update is true.
      checkPayload = <String, dynamic>{
        'has_update': true,
        'current_version': '1.5.4',
        'current_build': 72,
        'latest': _sampleRelease(
          version: '1.5.4',
          buildNumber: 72,
          sha256: payloadSha,
          fileSize: payload.length,
        ).toJson(),
      };
      final sameSnap = await service.checkForUpdates(manual: true);
      expect(sameSnap.phase, DeskLinkUpdatePhase.upToDate);

      // 2) Same version, higher build -> available.
      checkPayload = <String, dynamic>{
        'has_update': true,
        'current_version': '1.5.4',
        'current_build': 72,
        'latest': _sampleRelease(
          version: '1.5.4',
          buildNumber: 73,
          sha256: payloadSha,
          fileSize: payload.length,
        ).toJson(),
      };
      final hotfixSnap = await service.checkForUpdates(manual: true);
      expect(hotfixSnap.phase, DeskLinkUpdatePhase.available);

      // 3) P2-2: HTTP 200 with contentLength != expected restarts from byte 0 once.
      // Force unknown expected size on first check? Override release with fileSize=0
      // and stale .part larger than new contentLength (9 bytes).
      await stalePart.writeAsBytes(utf8.encode('longer-old-part-123'));
      service.setSnapshotForTesting(
        DeskLinkUpdateSnapshot(
          phase: DeskLinkUpdatePhase.available,
          currentVersion: '1.5.4',
          currentBuild: 72,
          availableRelease: DeskLinkReleaseInfo(
            platform: 'windows',
            arch: 'x64',
            channel: 'stable',
            version: '1.5.4',
            buildNumber: 73,
            downloadUrl: '/releases/hotfix.exe',
            sha256: payloadSha,
            fileSize: 0,
            releaseNotes: '',
            mandatory: false,
            minSupportedVersion: '',
            publishedAt: 1765600000,
          ),
        ),
      );
      downloadHits = 0;
      server.close(force: true);
      final server2 = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server2.close(force: true));
      final hits2 = <String?>[];
      server2.listen((req) async {
        if (req.uri.path == '/api/v1/updates/latest') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(checkPayload));
          await req.response.close();
          return;
        }
        hits2.add(req.headers.value(HttpHeaders.rangeHeader));
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentLength = payload.length;
        req.response.add(payload);
        await req.response.close();
      });
      final cfg2 = DeskLinkAuthConfig.fromEnvironment(
        baseUrl: 'http://127.0.0.1:${server2.port}',
      );
      final svc2 = DeskLinkUpdateService(
        config: cfg2,
        channel: 'stable',
        httpClientFactory: () => _withRealHttp(() => cfg2.newHttpClient()),
        updatesDirectoryProvider: () async => dir,
        packageInfoLoader: () async => (version: '1.4.0', buildNumber: 10),
        platformOverride: 'windows',
        archOverride: 'x64',
      );
      addTearDown(svc2.dispose);
      svc2.setSnapshotForTesting(
        DeskLinkUpdateSnapshot(
          phase: DeskLinkUpdatePhase.available,
          currentVersion: '1.4.0',
          currentBuild: 10,
          availableRelease: DeskLinkReleaseInfo(
            platform: 'windows',
            arch: 'x64',
            channel: 'stable',
            version: '1.5.4',
            buildNumber: 73,
            downloadUrl: '/releases/hotfix.exe',
            sha256: payloadSha,
            fileSize: 0,
            releaseNotes: '',
            mandatory: false,
            minSupportedVersion: '1.5.0',
            publishedAt: 1765600000,
          ),
        ),
      );
      final dlSnap = await svc2.downloadUpdate();
      expect(dlSnap.phase, DeskLinkUpdatePhase.readyToInstall);
      expect(hits2, ['bytes=19-', null]);
      expect(await File(dlSnap.localFilePath!).readAsBytes(), payload);

      // 4) P2-3: min_supported_version forces mandatory=true and hasUpdate=true
      // even when backend says has_update=false & mandatory=false.
      checkPayload = <String, dynamic>{
        'has_update': false,
        'current_version': '1.4.0',
        'current_build': 10,
        'latest': DeskLinkReleaseInfo(
          platform: 'windows',
          arch: 'x64',
          channel: 'stable',
          version: '1.5.4',
          buildNumber: 73,
          downloadUrl: '/releases/hotfix.exe',
          sha256: payloadSha,
          fileSize: payload.length,
          releaseNotes: 'sec fix',
          mandatory: false,
          minSupportedVersion: '1.5.0',
          publishedAt: 1765600000,
        ).toJson(),
      };
      // Tamper cached file first -> sameExistingReady must NOT keep readyToInstall.
      await File(dlSnap.localFilePath!).writeAsBytes(utf8.encode('tampered'));
      final minSnap = await svc2.checkForUpdates(manual: true);
      expect(minSnap.phase, DeskLinkUpdatePhase.available);
      expect(minSnap.availableRelease?.mandatory, isTrue);
      expect(minSnap.localFilePath, isNull);
    });

    test(
        'Android permission gating & APK path under updates/ plus MethodChannel contract',
        () async {
      final tempRoot = await Directory.systemTemp.createTemp('dl_and_');
      addTearDown(() async {
        if (await tempRoot.exists()) {
          await tempRoot.delete(recursive: true);
        }
      });
      final updatesDir = Directory(p.join(tempRoot.path, 'updates'));
      await updatesDir.create(recursive: true);
      final apkBytes = Uint8List.fromList(utf8.encode('PK\x03\x04fake-apk'));
      final apkFile =
          File(p.join(updatesDir.path, 'DeskLink-1.5.4-72-arm64-v8a.apk'));
      await apkFile.writeAsBytes(apkBytes);

      final installer = _FakeUpdateInstaller()
        ..canRequestUnknownSources = false;
      final service = DeskLinkUpdateService(
        installer: installer,
        updatesDirectoryProvider: () async => updatesDir,
        platformOverride: 'android',
        archOverride: 'arm64-v8a',
      );
      addTearDown(service.dispose);

      service.setSnapshotForTesting(
        DeskLinkUpdateSnapshot(
          phase: DeskLinkUpdatePhase.readyToInstall,
          currentVersion: '1.5.3',
          currentBuild: 71,
          availableRelease: _sampleRelease(
            platform: 'android',
            arch: 'arm64-v8a',
            downloadUrl: '/releases/DeskLink-1.5.4-arm64-v8a-release.apk',
            sha256: deskLinkSha256Hex(apkBytes),
            fileSize: apkBytes.length,
          ),
          localFilePath: apkFile.path,
        ),
      );

      final permSnap = await service.installDownloadedUpdate();
      expect(permSnap.phase, DeskLinkUpdatePhase.needsUnknownSourcesPermission);
      expect(installer.androidInstallCalls, isEmpty);

      await service.openUnknownSourcesSettings();
      expect(installer.openUnknownSourcesCalls, 1);

      installer.canRequestUnknownSources = true;
      final installedSnap = await service.installDownloadedUpdate();
      expect(installedSnap.phase, DeskLinkUpdatePhase.readyToInstall);
      expect(installer.androidInstallCalls, [apkFile.path]);

      // Also verify production MethodChannel payload names against com.desklink.app/network.
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kDeskLinkNetworkChannel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(kDeskLinkNetworkChannel, null),
      );

      // Direct channel verification on kDeskLinkNetworkChannel
      expect(
        await kDeskLinkNetworkChannel
            .invokeMethod<bool>('canRequestPackageInstalls'),
        isTrue,
      );
      expect(
        await kDeskLinkNetworkChannel
            .invokeMethod<bool>('openUnknownSourcesSettings'),
        isTrue,
      );
      expect(
        await kDeskLinkNetworkChannel
            .invokeMethod<bool>('installApk', <String, dynamic>{'path': apkFile.path}),
        isTrue,
      );
      expect(calls.map((c) => c.method).toList(), [
        'canRequestPackageInstalls',
        'openUnknownSourcesSettings',
        'installApk',
      ]);
      expect(calls[2].arguments, {'path': apkFile.path});
    });
  });

  group('Widget tests: Banner, Dialog & UI integration hooks', () {
    testWidgets(
        'DeskLinkUpdateBanner shows update, dismisses non-mandatory, hides dismiss on mandatory, and renders progress',
        (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var skipped = '';
      final service = DeskLinkUpdateService(
        readSkippedVersion: () => skipped,
        writeSkippedVersion: (v) async => skipped = v,
      );
      addTearDown(service.dispose);

      service.setSnapshotForTesting(
        DeskLinkUpdateSnapshot(
          phase: DeskLinkUpdatePhase.available,
          currentVersion: '1.5.3',
          currentBuild: 71,
          availableRelease: _sampleRelease(fileSize: 73400320),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.darkTheme,
          home: Scaffold(
            body: DeskLinkUpdateBanner(service: service, compact: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('发现新版本 v1.5.4'), findsOneWidget);
      expect(find.text('立即更新'), findsOneWidget);
      expect(find.byTooltip('跳过此版本'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);

      // Dismiss hides banner and persists skip.
      await tester.tap(find.byTooltip('跳过此版本'));
      await tester.pumpAndSettle();
      expect(skipped, '1.5.4+72');
      expect(find.textContaining('发现新版本'), findsNothing);

      // Downloading state shows progress and hides dismiss icon.
      service.setSnapshotForTesting(
        service.snapshot.copyWith(
          phase: DeskLinkUpdatePhase.downloading,
          downloadedBytes: 36700160,
          totalBytes: 73400320,
          progress: 0.5,
        ),
      );
      await tester.pump();
      expect(find.textContaining('50%'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byTooltip('跳过此版本'), findsNothing);

      // Mandatory update cannot be dismissed.
      service.setSnapshotForTesting(
        DeskLinkUpdateSnapshot(
          phase: DeskLinkUpdatePhase.available,
          currentVersion: '1.5.3',
          currentBuild: 71,
          availableRelease: _sampleRelease(mandatory: true),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('跳过此版本'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'DeskLinkUpdateDialog handles version jump, download progress, active-session install confirm, and Android resume auto-install',
        (tester) async {
      final installer = _FakeUpdateInstaller()
        ..canRequestUnknownSources = false;
      final tempDir = Directory.systemTemp.createTempSync('dl_dlg_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });
      final apkBytes = const [1, 2, 3, 4];
      final apkSha = deskLinkSha256Hex(apkBytes);
      final apkFile = File(p.join(
        tempDir.path,
        '${DeskLinkBuildConfig.appName}-1.5.4-72-${apkSha.substring(0, 8)}-arm64-v8a.apk',
      ));
      apkFile.writeAsBytesSync(apkBytes);

      final service = DeskLinkUpdateService(
        installer: installer,
        platformOverride: 'android',
        archOverride: 'arm64-v8a',
      );
      addTearDown(service.dispose);

      service.setSnapshotForTesting(
        DeskLinkUpdateSnapshot(
          phase: DeskLinkUpdatePhase.available,
          currentVersion: '1.5.3',
          currentBuild: 71,
          availableRelease: _sampleRelease(
            platform: 'android',
            arch: 'arm64-v8a',
            sha256: apkSha,
            fileSize: apkBytes.length,
          ),
        ),
      );

      var hasActiveSession = true;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDeskLinkUpdateDialog(
                  context,
                  service: service,
                  hasActiveRemoteSession: () => hasActiveSession,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('v1.5.3 → v1.5.4'), findsOneWidget);
      expect(find.textContaining('优化远程桌面稳定性'), findsOneWidget);

      // Downloading progress view
      service.setSnapshotForTesting(
        service.snapshot.copyWith(
          phase: DeskLinkUpdatePhase.downloading,
          downloadedBytes: 26214400,
          totalBytes: 52428800,
          progress: 0.5,
          speedBytesPerSec: 5 * 1024 * 1024,
          etaSeconds: 5,
        ),
      );
      await tester.pump();
      expect(find.textContaining('50%'), findsOneWidget);
      expect(find.textContaining('5.0 MB/s'), findsOneWidget);
      expect(find.text('取消下载'), findsOneWidget);

      // Ready to install with active session confirmation
      service.setSnapshotForTesting(
        service.snapshot.copyWith(
          phase: DeskLinkUpdatePhase.readyToInstall,
          localFilePath: apkFile.path,
          progress: 1.0,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('立即安装'));
      await tester.pumpAndSettle();
      expect(find.text('当前有进行中的远程会话'), findsOneWidget);
      await tester.tap(find.text('确认安装'));
      await tester.pump();
      for (var i = 0;
          i < 200 &&
              service.snapshot.phase == DeskLinkUpdatePhase.readyToInstall;
          i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      // Unknown sources permission required -> shows guidance, then lifecycle resume installs APK
      expect(
        service.snapshot.phase,
        DeskLinkUpdatePhase.needsUnknownSourcesPermission,
      );
      expect(find.text('前往设置授权'), findsOneWidget);
      await tester.tap(find.text('前往设置授权'));
      await tester.pump();
      expect(installer.openUnknownSourcesCalls, 1);

      installer.canRequestUnknownSources = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      for (var i = 0; i < 200 && installer.androidInstallCalls.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(installer.androidInstallCalls, [apkFile.path]);

      // Windows readyToInstall shows 打开所在目录 + UAC notice, and error state supports retry.
      final winInstaller = _FakeUpdateInstaller()..installedWindows = true;
      final winExe = File(p.join(tempDir.path, 'DeskLink-1.5.4-72-x64.exe'));
      winExe.writeAsBytesSync(const [77, 90, 144, 0]);
      final winService = DeskLinkUpdateService(
        installer: winInstaller,
        platformOverride: 'windows',
        archOverride: 'x64',
      );
      addTearDown(winService.dispose);
      winService.setSnapshotForTesting(
        DeskLinkUpdateSnapshot(
          phase: DeskLinkUpdatePhase.readyToInstall,
          currentVersion: '1.5.3',
          currentBuild: 71,
          availableRelease: _sampleRelease(),
          localFilePath: winExe.path,
          isInstalledWindows: true,
          statusMessage: '已取消管理员权限授权，可重试',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('win-dialog-test'),
          home: Scaffold(
            body: DeskLinkUpdateDialog(service: winService),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('打开所在目录'), findsOneWidget);
      expect(find.textContaining('已取消管理员权限授权'), findsOneWidget);
      await tester.tap(find.text('打开所在目录'));
      await tester.pump();
      expect(winInstaller.openedFolders, [winExe.path]);

      winService.setSnapshotForTesting(
        winService.snapshot.copyWith(
          phase: DeskLinkUpdatePhase.error,
          errorMessage: '模拟更新失败',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('模拟更新失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'Settings, DesktopHome, HeaderActions, AndroidHomePanel & AndroidProfilePage update hooks render and open dialog cleanly',
        (tester) async {
      final service = DeskLinkUpdateService(
        platformOverride: 'windows',
        config: DeskLinkAuthConfig.fromEnvironment(baseUrl: 'https://updates.example.org'),
      );
      addTearDown(service.dispose);
      service.setSnapshotForTesting(
        DeskLinkUpdateSnapshot(
          phase: DeskLinkUpdatePhase.available,
          currentVersion: '1.5.3',
          currentBuild: 71,
          availableRelease: _sampleRelease(),
        ),
      );

      final store = await _loggedInStore(
        devices: const <DeskLinkDeviceInfo>[
          DeskLinkDeviceInfo(
            peerId: '200000002',
            hostname: 'WORK-PC',
            alias: '主力开发机',
            os: 'windows',
            online: true,
            lastSeenAt: 1765600000,
            unattendedEnabled: true,
            boundAt: 1765500000,
          ),
        ],
      );
      addTearDown(store.dispose);

      // 1) DeskLinkSettingsView hook
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskLinkSettingsView(
              accountStore: store,
              isAndroidPureController: true,
              updateService: service,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('可更新'), findsOneWidget);
      expect(find.text('立即更新 v1.5.4'), findsOneWidget);
      await tester.tap(find.text('立即更新 v1.5.4'));
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkUpdateDialog), findsOneWidget);
      await tester.tap(find.text('稍后再说'));
      await tester.pumpAndSettle();

      // 2) DeskLinkDesktopHome + DesktopMainHeaderActions hooks
      final serverModel = ServerModel(WeakReference(_FakeServerFFI()));
      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);
      final tabController = DesktopTabController(tabType: DesktopTabType.main);
      tabController.add(
        TabInfo(
          key: kTabLabelHomePage,
          label: kTabLabelHomePage,
          closable: false,
          page: DeskLinkDesktopHome(
            accountStore: store,
            serverModel: serverModel,
            sessionTracker: tracker,
            overrideHbbsOnlineStates: const {'200000002': true},
            overrideServiceStopped: false,
            overrideVideoConnCount: 0,
            overridePermanentPasswordSet: true,
            updateService: service,
          ),
        ),
      );

      tester.view.physicalSize = const Size(980, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DesktopTab(
              controller: tabController,
              showLogo: true,
              showTitle: true,
              showMaximize: false,
              tail: DesktopMainHeaderActions(
                accountStore: store,
                updateService: service,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(DeskLinkUpdateBanner), findsOneWidget);
      expect(find.textContaining('发现新版本 v1.5.4'), findsOneWidget);

      // Notification bell displays subtle blue update indicator dot.
      final bellStack = find.ancestor(
        of: find.byIcon(Icons.notifications_none_rounded),
        matching: find.byType(Stack),
      );
      final bellDots = tester
          .widgetList<Container>(
            find.descendant(of: bellStack, matching: find.byType(Container)),
          )
          .where((c) =>
              c.decoration is BoxDecoration &&
              (c.decoration as BoxDecoration).shape == BoxShape.circle &&
              (c.decoration as BoxDecoration).color ==
                  DeskLinkTheme.uuPrimaryBlue);
      expect(bellDots, isNotEmpty);

      await tester.tap(find.byTooltip('运行状态'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 v1.5.4'), findsNWidgets(2));
      await tester.tap(find.text('发现新版本 v1.5.4').last);
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkUpdateDialog), findsOneWidget);
      await tester.tap(find.text('稍后再说'));
      await tester.pumpAndSettle();

      // 3) AndroidHomePanel + AndroidProfilePage hooks
      tester.view.physicalSize = const Size(412, 915);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidHomePanel(
              accountStore: store,
              updateService: service,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkUpdateBanner), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidProfilePage(
              accountStore: store,
              updateService: service,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('检查更新'), findsOneWidget);
      expect(find.text('NEW'), findsOneWidget);

      // About dialog includes 检查更新 button and opens update dialog.
      await tester.tap(find.text('关于 ${DeskLinkLabels.appDisplayName}'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('检查更新').last);
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkUpdateDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
