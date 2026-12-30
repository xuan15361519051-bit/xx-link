import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' show isTest;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';

import 'desklink_account_client.dart';
import 'desklink_build_config.dart';
import 'desklink_outgoing_session_tracker.dart';
import 'desklink_tailscale.dart';
import 'desklink_wallpaper.dart';
import 'server_config_tester.dart';

const String kDeskLinkAuthSessionKey = 'desklink_auth_session_v2';
const String kDeskLinkLegacyFavMigratedKey = 'desklink_legacy_fav_migrated';
const String kDeskLinkScopeFavPrefix = 'desklink_scope_fav_';
const String kDeskLinkActiveScopeUserKey = 'desklink_active_scope_user';
const String kDeskLinkSyncAbOption = 'sync-ab-with-recent-sessions';
const String kDeskLinkTailscaleIpOption = 'desklink-tailscale-ip';
const String kDeskLinkAccountAccessKeyFpKey = 'desklink-account-access-key-fp';
const String kDeskLinkQuickLaunchPrefix = 'uu_quick_launch_';
const Duration kDeskLinkDefaultHeartbeatInterval = Duration(seconds: 30);
const Duration kDeskLinkBestEffortLogoutTimeout = Duration(seconds: 3);

const int _cryptProtectUiForbidden = 0x01;

final class _CryptoApiBlob extends Struct {
  @Uint32()
  external int cbData;

  external Pointer<Uint8> pbData;
}

typedef _CryptProtectDataNative = Int32 Function(
  Pointer<_CryptoApiBlob> pDataIn,
  Pointer<Utf16> szDataDescr,
  Pointer<_CryptoApiBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_CryptoApiBlob> pDataOut,
);

typedef _CryptProtectDataDart = int Function(
  Pointer<_CryptoApiBlob> pDataIn,
  Pointer<Utf16> szDataDescr,
  Pointer<_CryptoApiBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_CryptoApiBlob> pDataOut,
);

typedef _CryptUnprotectDataNative = Int32 Function(
  Pointer<_CryptoApiBlob> pDataIn,
  Pointer<Pointer<Utf16>> ppszDataDescr,
  Pointer<_CryptoApiBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_CryptoApiBlob> pDataOut,
);

typedef _CryptUnprotectDataDart = int Function(
  Pointer<_CryptoApiBlob> pDataIn,
  Pointer<Pointer<Utf16>> ppszDataDescr,
  Pointer<_CryptoApiBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_CryptoApiBlob> pDataOut,
);

typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void> hMem);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void> hMem);

/// Codec interface used to protect persisted session payloads stored in
/// `LocalConfig` option [kDeskLinkAuthSessionKey].
abstract class DeskLinkSecureSessionCodec {
  const DeskLinkSecureSessionCodec();

  String encode(String plaintext);

  /// Returns `null` if the payload is malformed, corrupted, or cannot be
  /// decrypted by the current user/platform.
  String? decode(String encoded);

  Future<String> encodeAsync(String plaintext) async => encode(plaintext);

  Future<String?> decodeAsync(String encoded) async => decode(encoded);

  static DeskLinkSecureSessionCodec platformDefault() {
    if (Platform.isWindows) {
      return WindowsDpapiSessionCodec();
    }
    if (Platform.isAndroid) {
      return const AndroidKeystoreSessionCodec();
    }
    return const FallbackSecureSessionCodec();
  }
}

/// Windows DPAPI implementation (`CryptProtectData` / `CryptUnprotectData` via
/// `crypt32.dll`) bound to the current Windows user account.
class WindowsDpapiSessionCodec extends DeskLinkSecureSessionCodec {
  static const String _prefix = 'dpapi:v2:';

  DynamicLibrary? _crypt32;
  DynamicLibrary? _kernel32;
  _CryptProtectDataDart? _cryptProtectData;
  _CryptUnprotectDataDart? _cryptUnprotectData;
  _LocalFreeDart? _localFree;

  void _ensureLoaded() {
    if (!Platform.isWindows) {
      throw UnsupportedError('Windows DPAPI 仅支持在 Windows 平台运行');
    }
    _crypt32 ??= DynamicLibrary.open('crypt32.dll');
    _kernel32 ??= DynamicLibrary.open('kernel32.dll');
    _cryptProtectData ??= _crypt32!
        .lookupFunction<_CryptProtectDataNative, _CryptProtectDataDart>(
      'CryptProtectData',
    );
    _cryptUnprotectData ??= _crypt32!
        .lookupFunction<_CryptUnprotectDataNative, _CryptUnprotectDataDart>(
      'CryptUnprotectData',
    );
    _localFree ??=
        _kernel32!.lookupFunction<_LocalFreeNative, _LocalFreeDart>(
      'LocalFree',
    );
  }

  @override
  String encode(String plaintext) {
    if (plaintext.isEmpty) return '';
    _ensureLoaded();

    final plainBytes = Uint8List.fromList(utf8.encode(plaintext));
    final inBlob = calloc<_CryptoApiBlob>();
    final outBlob = calloc<_CryptoApiBlob>();
    final inPtr = calloc<Uint8>(plainBytes.length);

    try {
      inPtr.asTypedList(plainBytes.length).setAll(0, plainBytes);
      inBlob.ref
        ..cbData = plainBytes.length
        ..pbData = inPtr;
      outBlob.ref
        ..cbData = 0
        ..pbData = nullptr;

      final ok = _cryptProtectData!(
        inBlob,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        _cryptProtectUiForbidden,
        outBlob,
      );
      if (ok == 0 || outBlob.ref.pbData == nullptr || outBlob.ref.cbData <= 0) {
        throw StateError('Windows DPAPI CryptProtectData 加密失败');
      }

      final cipherBytes = Uint8List.fromList(
        outBlob.ref.pbData.asTypedList(outBlob.ref.cbData),
      );
      return '$_prefix${base64Encode(cipherBytes)}';
    } finally {
      plainBytes.fillRange(0, plainBytes.length, 0);
      inPtr.asTypedList(plainBytes.length).fillRange(0, plainBytes.length, 0);
      if (outBlob.ref.pbData != nullptr) {
        _localFree!(outBlob.ref.pbData.cast<Void>());
        outBlob.ref.pbData = nullptr;
      }
      calloc.free(inPtr);
      calloc.free(inBlob);
      calloc.free(outBlob);
    }
  }

  @override
  String? decode(String encoded) {
    if (!encoded.startsWith(_prefix)) return null;
    final b64 = encoded.substring(_prefix.length).trim();
    if (b64.isEmpty) return null;

    final Uint8List cipherBytes;
    try {
      cipherBytes = base64Decode(b64);
    } on FormatException {
      return null;
    }
    if (cipherBytes.isEmpty) return null;

    _ensureLoaded();

    final inBlob = calloc<_CryptoApiBlob>();
    final outBlob = calloc<_CryptoApiBlob>();
    final inPtr = calloc<Uint8>(cipherBytes.length);

    try {
      inPtr.asTypedList(cipherBytes.length).setAll(0, cipherBytes);
      inBlob.ref
        ..cbData = cipherBytes.length
        ..pbData = inPtr;
      outBlob.ref
        ..cbData = 0
        ..pbData = nullptr;

      final ok = _cryptUnprotectData!(
        inBlob,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        _cryptProtectUiForbidden,
        outBlob,
      );
      if (ok == 0 || outBlob.ref.pbData == nullptr) {
        return null;
      }
      if (outBlob.ref.cbData == 0) {
        return '';
      }

      final outView = outBlob.ref.pbData.asTypedList(outBlob.ref.cbData);
      final plainCopy = Uint8List.fromList(outView);
      outView.fillRange(0, outView.length, 0);
      try {
        return utf8.decode(plainCopy, allowMalformed: false);
      } on FormatException {
        return null;
      } finally {
        plainCopy.fillRange(0, plainCopy.length, 0);
      }
    } finally {
      if (outBlob.ref.pbData != nullptr) {
        _localFree!(outBlob.ref.pbData.cast<Void>());
        outBlob.ref.pbData = nullptr;
      }
      calloc.free(inPtr);
      calloc.free(inBlob);
      calloc.free(outBlob);
    }
  }
}

/// Safe non-DPAPI codec for POSIX app-private `LocalConfig` storage and
/// unit-test doubles.
class FallbackSecureSessionCodec extends DeskLinkSecureSessionCodec {
  static const String _prefix = 'fallback:v2:';

  const FallbackSecureSessionCodec();

  @override
  String encode(String plaintext) {
    if (plaintext.isEmpty) return '';
    return '$_prefix${base64Encode(utf8.encode(plaintext))}';
  }

  @override
  String? decode(String encoded) {
    if (!encoded.startsWith(_prefix)) return null;
    final b64 = encoded.substring(_prefix.length).trim();
    if (b64.isEmpty) return null;
    try {
      final bytes = base64Decode(b64);
      return utf8.decode(bytes, allowMalformed: false);
    } on FormatException {
      return null;
    }
  }
}

/// Android Keystore AES-GCM session codec backed by `com.desklink.app/network`
/// (`encryptSession` / `decryptSession`), backward-compatibly decoding legacy
/// `fallback:v2:` payloads for transparent migration on next persist.
class AndroidKeystoreSessionCodec extends DeskLinkSecureSessionCodec {
  final MethodChannel _networkChannel;
  final FallbackSecureSessionCodec _legacyFallback;

  const AndroidKeystoreSessionCodec({
    MethodChannel networkChannel = kDeskLinkNetworkChannel,
  })  : _networkChannel = networkChannel,
        _legacyFallback = const FallbackSecureSessionCodec();

  @override
  String encode(String plaintext) {
    throw UnsupportedError(
      'AndroidKeystoreSessionCodec requires encodeAsync()',
    );
  }

  @override
  String? decode(String encoded) => _legacyFallback.decode(encoded);

  @override
  Future<String> encodeAsync(String plaintext) async {
    if (plaintext.isEmpty) return '';
    try {
      final encrypted = await _networkChannel.invokeMethod<String>(
        'encryptSession',
        <String, dynamic>{'plaintext': plaintext},
      );
      final trimmed = (encrypted ?? '').trim();
      if (trimmed.isNotEmpty) {
        return trimmed;
      }
    } on MissingPluginException {
      if (isTest || Platform.environment['FLUTTER_TEST'] == 'true') {
        return _legacyFallback.encode(plaintext);
      }
      rethrow;
    }
    throw StateError('Android Keystore encryptSession returned empty payload');
  }

  @override
  Future<String?> decodeAsync(String encoded) async {
    final trimmed = encoded.trim();
    if (trimmed.isEmpty) return null;
    final legacy = _legacyFallback.decode(trimmed);
    if (legacy != null) {
      return legacy;
    }
    try {
      final decrypted = await _networkChannel.invokeMethod<String>(
        'decryptSession',
        <String, dynamic>{'encoded': trimmed},
      );
      return decrypted;
    } on MissingPluginException {
      rethrow;
    } on PlatformException catch (e) {
      final msg = e.message ?? '';
      if (const {
            'DECRYPT_FAILED',
            'CORRUPTED',
            'INVALID_PAYLOAD',
            'BAD_CIPHERTEXT',
          }.contains(e.code) ||
          (e.code == 'error' && msg.contains('FormatException'))) {
        return null;
      }
      rethrow;
    }
  }
}

/// Abstraction over RustDesk FFI `bind` methods for pure-Dart unit testing.
abstract class DeskLinkLocalBridge {
  bool get isWindows;
  bool get isAndroid;
  String get platformName;

  Future<String> getOptionsJson();
  Future<void> setOptionsJson(String json);

  String getLocalOption(String key);
  Future<void> setLocalOption(String key, String value);

  Future<List<String>> getFav();
  Future<void> storeFav(List<String> favs);
  Future<void> loadFavPeers();
  Future<void> loadRecentPeers();
  Future<String> loadRecentPeersJson();

  Future<String> getPeerOption(String id, String key);
  Future<void> setPeerAlias(String id, String alias);
  Future<void> forgetPassword(String id);
  Future<void> removePeer(String id);

  Future<String> getLastRemoteId();
  Future<void> clearRemoteId();

  Future<String> getMyId();
  Future<String> getUuid();
  Future<String> getHostname();
  Future<bool> isUnattendedEnabled();
}

/// Optional peer-option capability implemented by [RustDeskLocalBridge] (and
/// test doubles that opt in) without breaking existing [DeskLinkLocalBridge]
/// implementations.
abstract class DeskLinkPeerOptionBridge {
  Future<void> setPeerOption(String id, String key, String value);
}

/// Optional host-password and option capability implemented by
/// [RustDeskLocalBridge] (and test doubles that opt in) without breaking
/// existing [DeskLinkLocalBridge] implementations.
abstract class DeskLinkHostPasswordBridge {
  Future<bool> setPermanentPassword(String password);
  Future<bool> isPermanentPasswordSet();
  Future<String> getOption(String key);
  Future<void> setOption(String key, String value);
}

extension DeskLinkLocalBridgePeerOptionExtension on DeskLinkLocalBridge {
  Future<void> setPeerOption(String id, String key, String value) async {
    final Object self = this;
    if (self is DeskLinkPeerOptionBridge) {
      final DeskLinkPeerOptionBridge peerBridge = self;
      await peerBridge.setPeerOption(id, key, value);
    }
  }
}

/// Production [DeskLinkLocalBridge] backed by `flutter_rust_bridge` [bind].
class RustDeskLocalBridge
    implements
        DeskLinkLocalBridge,
        DeskLinkPeerOptionBridge,
        DeskLinkHostPasswordBridge {
  const RustDeskLocalBridge();

  @override
  bool get isWindows => Platform.isWindows;

  @override
  bool get isAndroid => Platform.isAndroid;

  @override
  String get platformName => Platform.operatingSystem;

  @override
  Future<String> getOptionsJson() => bind.mainGetOptions();

  @override
  Future<void> setOptionsJson(String json) => bind.mainSetOptions(json: json);

  @override
  String getLocalOption(String key) => bind.mainGetLocalOption(key: key);

  @override
  Future<void> setLocalOption(String key, String value) =>
      bind.mainSetLocalOption(key: key, value: value);

  @override
  Future<List<String>> getFav() => bind.mainGetFav();

  @override
  Future<void> storeFav(List<String> favs) => bind.mainStoreFav(favs: favs);

  @override
  Future<void> loadFavPeers() => bind.mainLoadFavPeers();

  @override
  Future<void> loadRecentPeers() => bind.mainLoadRecentPeers();

  @override
  Future<String> loadRecentPeersJson() =>
      bind.mainLoadRecentPeersForAb(filter: '[]');

  @override
  Future<String> getPeerOption(String id, String key) =>
      bind.mainGetPeerOption(id: id, key: key);

  @override
  Future<void> setPeerAlias(String id, String alias) =>
      bind.mainSetPeerAlias(id: id, alias: alias);

  @override
  Future<void> setPeerOption(String id, String key, String value) async {
    try {
      await bind.mainSetPeerOption(id: id, key: key, value: value);
    } catch (_) {}
  }

  @override
  Future<void> forgetPassword(String id) => bind.mainForgetPassword(id: id);

  @override
  Future<void> removePeer(String id) => bind.mainRemovePeer(id: id);

  @override
  Future<String> getLastRemoteId() => bind.mainGetLastRemoteId();

  @override
  Future<void> clearRemoteId() async {
    if (kIsWeb) return;
    try {
      await bind.mainSetCommon(key: 'remote-id', value: '');
    } catch (_) {}
  }

  @override
  Future<String> getMyId() => bind.mainGetMyId();

  @override
  Future<String> getUuid() => bind.mainGetUuid();

  @override
  Future<String> getHostname() async {
    try {
      final raw = bind.mainGetLoginDeviceInfo();
      if (raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final name = decoded['name'];
          if (name is String && name.trim().isNotEmpty) {
            return name.trim();
          }
        }
      }
    } catch (_) {}
    try {
      return Platform.localHostname;
    } catch (_) {
      return '';
    }
  }

  @override
  Future<bool> isUnattendedEnabled() async {
    try {
      final permSet = await isPermanentPasswordSet();
      if (!permSet) return false;
      final approveMode = await getOption(kOptionApproveMode);
      final verificationMethod = await getOption(kOptionVerificationMethod);
      return approveMode != 'click' &&
          verificationMethod != kUseTemporaryPassword;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> setPermanentPassword(String password) async {
    try {
      return await bind.mainSetPermanentPasswordWithResult(password: password);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> isPermanentPasswordSet() async {
    try {
      return (await bind.mainGetCommon(key: 'permanent-password-set')) ==
          'true';
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String> getOption(String key) async {
    try {
      return await bind.mainGetOption(key: key);
    } catch (_) {
      return '';
    }
  }

  @override
  Future<void> setOption(String key, String value) async {
    try {
      await bind.mainSetOption(key: key, value: value);
    } catch (_) {}
  }
}

class _StoredAuthSession {
  final String accessToken;
  final DeskLinkAuthUser user;
  final AutoServerConfig? serverConfig;
  final String authBaseUrl;
  final String deviceAccessKey;
  final List<DeskLinkDeviceInfo> cachedDevices;

  const _StoredAuthSession({
    required this.accessToken,
    required this.user,
    required this.serverConfig,
    required this.authBaseUrl,
    this.deviceAccessKey = '',
    this.cachedDevices = const <DeskLinkDeviceInfo>[],
  });

  static List<DeskLinkDeviceInfo> stripHeavyFields(
    List<DeskLinkDeviceInfo> devices,
  ) {
    if (devices.isEmpty) return const <DeskLinkDeviceInfo>[];
    return List<DeskLinkDeviceInfo>.unmodifiable(
      devices.map(
        (d) => (d.wallpaperB64.isEmpty && !d.online)
            ? d
            : d.copyWith(wallpaperB64: '', online: false),
      ),
    );
  }

  _StoredAuthSession copyWith({
    String? accessToken,
    DeskLinkAuthUser? user,
    AutoServerConfig? serverConfig,
    bool clearServerConfig = false,
    String? authBaseUrl,
    String? deviceAccessKey,
    List<DeskLinkDeviceInfo>? cachedDevices,
  }) {
    return _StoredAuthSession(
      accessToken: accessToken ?? this.accessToken,
      user: user ?? this.user,
      serverConfig:
          clearServerConfig ? null : (serverConfig ?? this.serverConfig),
      authBaseUrl: authBaseUrl ?? this.authBaseUrl,
      deviceAccessKey: deviceAccessKey ?? this.deviceAccessKey,
      cachedDevices: cachedDevices ?? this.cachedDevices,
    );
  }

  Map<String, dynamic> toJson() {
    final lightweightDevices = stripHeavyFields(cachedDevices);
    return <String, dynamic>{
      'access_token': accessToken,
      'user': user.toJson(),
      if (serverConfig != null) 'server_config': serverConfig!.toJson(),
      'auth_base_url': authBaseUrl,
      'device_access_key': deviceAccessKey,
      if (lightweightDevices.isNotEmpty)
        'cached_devices':
            lightweightDevices.map((d) => d.toJson()).toList(growable: false),
    };
  }

  static _StoredAuthSession? tryParse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      final token = map['access_token'];
      if (token is! String || token.trim().isEmpty) return null;
      final rawUser = map['user'];
      if (rawUser is! Map) return null;
      final user =
          DeskLinkAuthUser.fromJson(Map<String, dynamic>.from(rawUser));

      AutoServerConfig? serverConfig;
      final rawConfig = map['server_config'];
      if (rawConfig is Map) {
        final validation = ServerConfigValidator.validateAutoConfigPayload(
          Map<String, dynamic>.from(rawConfig),
        );
        if (validation.isValid) {
          serverConfig = validation.config;
        }
      }

      final authBaseUrl =
          map['auth_base_url'] is String ? map['auth_base_url'] as String : '';
      final deviceAccessKey = map['device_access_key'] is String
          ? (map['device_access_key'] as String).trim()
          : '';

      final cachedDevices = <DeskLinkDeviceInfo>[];
      final rawCached = map['cached_devices'];
      if (rawCached is List) {
        for (final entry in rawCached) {
          if (entry is Map) {
            try {
              final device = DeskLinkDeviceInfo.fromJson(
                Map<String, dynamic>.from(entry),
              );
              cachedDevices.add(
                (device.wallpaperB64.isEmpty && !device.online)
                    ? device
                    : device.copyWith(wallpaperB64: '', online: false),
              );
            } catch (_) {}
          }
        }
      }

      return _StoredAuthSession(
        accessToken: token.trim(),
        user: user,
        serverConfig: serverConfig,
        authBaseUrl: authBaseUrl,
        deviceAccessKey: deviceAccessKey,
        cachedDevices: List<DeskLinkDeviceInfo>.unmodifiable(cachedDevices),
      );
    } catch (_) {
      return null;
    }
  }
}

class _ScopedFavoritesData {
  final List<String> favs;
  final Map<String, String> aliases;

  const _ScopedFavoritesData({
    this.favs = const <String>[],
    this.aliases = const <String, String>{},
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'favs': favs,
        'aliases': aliases,
      };

  factory _ScopedFavoritesData.fromJson(Map<String, dynamic> json) {
    final favList = <String>[];
    final rawFavs = json['favs'];
    if (rawFavs is List) {
      for (final item in rawFavs) {
        final normalized = DeskLinkAccountStore.normalizePeerId('$item');
        if (normalized.isNotEmpty && !favList.contains(normalized)) {
          favList.add(normalized);
        }
      }
    }
    final aliasMap = <String, String>{};
    final rawAliases = json['aliases'];
    if (rawAliases is Map) {
      rawAliases.forEach((key, value) {
        final id = DeskLinkAccountStore.normalizePeerId('$key');
        final alias = value is String ? value.trim() : '';
        if (id.isNotEmpty && alias.isNotEmpty) {
          aliasMap[id] = alias;
        }
      });
    }
    return _ScopedFavoritesData(favs: favList, aliases: aliasMap);
  }
}

/// Convenience converter from backend device records to [Peer] cards.
extension DeskLinkDevicePeerExtension on DeskLinkDeviceInfo {
  Peer toPeer() {
    final peer = Peer(
      id: peerId,
      hash: '',
      password: '',
      username: '',
      hostname: hostname,
      platform: os.toLowerCase() == 'windows' ? 'Windows' : os,
      alias: alias,
      tags: const [],
      forceAlwaysRelay: false,
      rdpPort: '',
      rdpUsername: '',
      loginName: '',
      device_group_name: '',
      note: '',
      sameServer: true,
    );
    peer.online = online;
    return peer;
  }
}

/// Centralized DeskLink private account, server-config sync, multi-account
/// isolation, and Windows host binding state store.
class DeskLinkAccountStore extends ChangeNotifier {
  static DeskLinkAccountStore? _instance;

  static DeskLinkAccountStore get instance {
    _instance ??= DeskLinkAccountStore();
    return _instance!;
  }

  @visibleForTesting
  static void resetInstanceForTesting([DeskLinkAccountStore? replacement]) {
    if (!identical(_instance, replacement)) {
      _instance?.dispose();
    }
    _instance = replacement;
  }

  final DeskLinkAccountClient? _accountClient;
  DeskLinkAccountClient get _client =>
      _accountClient ?? (throw StateError('当前版本未配置账号服务'));
  bool get manualOnly => _accountClient == null;
  final bool _ownsClient;
  final DeskLinkSecureSessionCodec _sessionCodec;
  final DeskLinkLocalBridge _bridge;
  final Duration _heartbeatInterval;
  final DeskLinkTailscaleDetector _tailscaleDetector;
  final Future<void> Function(String id, String key, String value)?
      _setPeerOptionOverride;
  final Future<void> Function()? _closeSubWindowsOverride;
  final Future<DeskLinkWallpaperSnapshot?> Function() _wallpaperProvider;

  bool _initialized = false;
  bool _loading = false;
  int _sessionGeneration = 0;
  int _loadingSeq = 0;
  Future<void>? _initFuture;
  ({int generation, Future<void> future})? _deviceRefresh;
  _StoredAuthSession? _session;
  List<DeskLinkDeviceInfo> _devices = const <DeskLinkDeviceInfo>[];
  String? _configSyncError;
  String? _lastError;
  String _localPeerId = '';
  String _localDeviceUuid = '';
  String _localTailscaleIp = '';
  String _lastUploadedWallpaperFp = '';
  Set<String> _scopedFavs = const <String>{};
  Map<String, String> _scopedAliases = const <String, String>{};
  Timer? _heartbeatTimer;
  bool _heartbeatInFlight = false;
  bool _disposed = false;

  DeskLinkAccountStore({
    DeskLinkAccountClient? client,
    DeskLinkSecureSessionCodec? sessionCodec,
    DeskLinkLocalBridge? bridge,
    Duration heartbeatInterval = kDeskLinkDefaultHeartbeatInterval,
    DeskLinkTailscaleDetector? tailscaleDetector,
    Future<void> Function(String id, String key, String value)? setPeerOption,
    Future<void> Function()? closeSubWindows,
    Future<DeskLinkWallpaperSnapshot?> Function()? wallpaperProvider,
  })  : _accountClient = client ??
            (DeskLinkBuildConfig.manualOnly ? null : DeskLinkAccountClient()),
        _ownsClient = client == null,
        _sessionCodec =
            sessionCodec ?? DeskLinkSecureSessionCodec.platformDefault(),
        _bridge = bridge ?? const RustDeskLocalBridge(),
        _heartbeatInterval = heartbeatInterval,
        _tailscaleDetector =
            tailscaleDetector ?? const DeskLinkTailscaleDetector(),
        _setPeerOptionOverride = setPeerOption,
        _closeSubWindowsOverride = closeSubWindows,
        _wallpaperProvider = wallpaperProvider ?? captureLocalDesktopWallpaper;

  bool get isInitialized => _initialized;
  bool get isLoading => _loading;
  bool get isAuthenticated => _session != null;
  DeskLinkAuthUser? get currentUser => _session?.user;
  String? get accessToken => _session?.accessToken;
  String get deviceAccessKey => _session?.deviceAccessKey ?? '';
  bool get hasAccountPasswordlessAccess =>
      isAuthenticated && deviceAccessKey.isNotEmpty;
  AutoServerConfig? get activeServerConfig => _session?.serverConfig;
  bool get hasValidServerConfig =>
      activeServerConfig != null && _configSyncError == null;
  String? get configSyncError => _configSyncError;
  String? get lastError => _lastError;
  List<DeskLinkDeviceInfo> get devices => List<DeskLinkDeviceInfo>.unmodifiable(_devices);
  List<DeskLinkDeviceInfo> get windowsDevices =>
      List<DeskLinkDeviceInfo>.unmodifiable(
        _devices.where((d) => d.os.toLowerCase() == 'windows'),
      );
  String get currentDeviceId => _localPeerId;
  String get currentDeviceUuid => _localDeviceUuid;
  String get localTailscaleIp => _localTailscaleIp;
  bool get isTailscaleReady => isDeskLinkTailscaleIpv4(_localTailscaleIp);
  Set<String> get scopedFavoriteIds => Set<String>.unmodifiable(_scopedFavs);
  Map<String, String> get scopedAliases =>
      Map<String, String>.unmodifiable(_scopedAliases);
  bool get isHeartbeatActive => _heartbeatTimer?.isActive ?? false;

  DeskLinkDeviceInfo? get currentDeviceBinding {
    if (!isAuthenticated || !_bridge.isWindows || _localPeerId.isEmpty) {
      return null;
    }
    for (final device in _devices) {
      if (normalizePeerId(device.peerId) == _localPeerId) {
        return device;
      }
    }
    return null;
  }

  bool get isCurrentDeviceBound =>
      _bridge.isWindows && currentDeviceBinding != null;

  /// Resolves the per-account access key for direct passwordless connection
  /// strictly for devices owned by the currently authenticated account.
  String? resolveSameAccountConnectPassword(DeskLinkDeviceInfo device) {
    if (!isAuthenticated) return null;
    final key = deviceAccessKey.trim();
    if (key.isEmpty) return null;
    final targetId = normalizePeerId(device.peerId);
    if (targetId.isEmpty) return null;
    final ownedByCurrentAccount =
        _devices.any((d) => normalizePeerId(d.peerId) == targetId);
    if (!ownedByCurrentAccount) return null;
    return key;
  }

  /// Pure-Dart non-reversible fingerprint for tracking whether the host
  /// permanent password matches the current account's device access key
  /// without ever storing the plaintext key in unencrypted local options.
  static String computeAccountAccessKeyFingerprint({
    required String userId,
    required String accessKey,
  }) {
    final bytes = utf8.encode('desklink-ak-v1:$userId:$accessKey');
    var s0 = 0x6a09e667;
    var s1 = 0xbb67ae85;
    var s2 = 0x3c6ef372;
    var s3 = 0xa54ff53a;

    int rotl32(int v, int shift) =>
        (((v << shift) & 0xffffffff) | ((v & 0xffffffff) >>> (32 - shift))) &
        0xffffffff;

    void mixRound() {
      s0 = (s0 + s1) & 0xffffffff;
      s3 = rotl32(s3 ^ s0, 16);
      s2 = (s2 + s3) & 0xffffffff;
      s1 = rotl32(s1 ^ s2, 12);
      s0 = (s0 + s1) & 0xffffffff;
      s3 = rotl32(s3 ^ s0, 8);
      s2 = (s2 + s3) & 0xffffffff;
      s1 = rotl32(s1 ^ s2, 7);
    }

    for (var i = 0; i < bytes.length; i++) {
      final b = bytes[i];
      switch (i & 3) {
        case 0:
          s0 = (s0 ^ b) & 0xffffffff;
          s0 = (s0 * 0x01000193) & 0xffffffff;
        case 1:
          s1 = (s1 ^ b) & 0xffffffff;
          s1 = (s1 * 0x01000193) & 0xffffffff;
        case 2:
          s2 = (s2 ^ b) & 0xffffffff;
          s2 = (s2 * 0x01000193) & 0xffffffff;
        default:
          s3 = (s3 ^ b) & 0xffffffff;
          s3 = (s3 * 0x01000193) & 0xffffffff;
      }
      mixRound();
    }

    s0 = (s0 ^ bytes.length) & 0xffffffff;
    s2 = (s2 ^ (bytes.length * 0x9e3779b1)) & 0xffffffff;
    for (var r = 0; r < 16; r++) {
      mixRound();
    }

    String hex8(int v) => (v & 0xffffffff).toRadixString(16).padLeft(8, '0');
    return 'fp1:${hex8(s0)}${hex8(s1)}${hex8(s2)}${hex8(s3)}';
  }

  static String normalizePeerId(String raw) =>
      raw.replaceAll(RegExp(r'\s+'), '').trim();

  static bool isReadyDeviceId(String peerId) {
    final normalized = normalizePeerId(peerId);
    if (normalized.isEmpty || normalized == '-') return false;
    final lower = normalized.toLowerCase();
    return !lower.contains('generating') && !normalized.contains('...');
  }

  /// Deterministic, TOML-safe account key for per-user favorite/alias scoping.
  static String computeSafeUserKey(DeskLinkAuthUser user) {
    final canonical = 'id:${user.id}|u:${user.username}';
    return base64Url.encode(utf8.encode(canonical)).replaceAll('=', '');
  }

  String get currentUserScopeKey {
    final user = _session?.user;
    if (_session == null || user == null) return '';
    return computeSafeUserKey(user);
  }

  void clearLastError() {
    if (_lastError != null) {
      _lastError = null;
      _notifySafe();
    }
  }

  String _scopedQuickLaunchKey(String userKey, String peerId) {
    final normId = normalizePeerId(peerId);
    if (userKey.isEmpty || normId.isEmpty) return '';
    return '$kDeskLinkQuickLaunchPrefix${userKey}_$normId';
  }

  String _quickLaunchIndexKey(String userKey) =>
      userKey.isEmpty ? '' : '$kDeskLinkQuickLaunchPrefix${userKey}_peers';

  String readQuickLaunchPresetsRaw(String peerId) {
    final userKey = currentUserScopeKey;
    final key = _scopedQuickLaunchKey(userKey, peerId);
    if (key.isEmpty) return '';
    return _bridge.getLocalOption(key).trim();
  }

  Future<void> writeQuickLaunchPresetsRaw(String peerId, String raw) async {
    final userKey = currentUserScopeKey;
    final normId = normalizePeerId(peerId);
    final key = _scopedQuickLaunchKey(userKey, normId);
    if (key.isEmpty) return;
    await _bridge.setLocalOption(key, raw);
    final indexKey = _quickLaunchIndexKey(userKey);
    if (indexKey.isNotEmpty) {
      final indexed = _readQuickLaunchIndex(userKey);
      if (raw.trim().isEmpty) {
        indexed.remove(normId);
      } else {
        indexed.add(normId);
      }
      await _bridge.setLocalOption(
        indexKey,
        indexed.isEmpty ? '' : jsonEncode(indexed.toList(growable: false)),
      );
    }
  }

  Set<String> _readQuickLaunchIndex(String userKey) {
    final indexKey = _quickLaunchIndexKey(userKey);
    if (indexKey.isEmpty) return <String>{};
    final raw = _bridge.getLocalOption(indexKey).trim();
    if (raw.isEmpty) return <String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .map((e) => normalizePeerId('$e'))
            .where((id) => id.isNotEmpty)
            .toSet();
      }
    } catch (_) {}
    return <String>{};
  }

  /// Restores any encrypted session from `LocalConfig` at startup and syncs
  /// bootstrap/config without ever falling back to public servers.
  Future<void> initialize() {
    if (_initialized) return Future<void>.value();
    final existing = _initFuture;
    if (existing != null) return existing;
    final future = _runInitialize();
    _initFuture = future;
    return future;
  }

  Future<void> _runInitialize() async {
    try {
      await restoreSession();
      if (!_disposed) {
        _initialized = true;
        _notifySafe();
      }
    } finally {
      _initFuture = null;
    }
  }

  Future<void> restoreSession() async {
    // A missing account session must never remove manually configured servers.
    if (manualOnly) {
      await _refreshLocalHostIdentity();
      if (!_disposed) await _refreshLocalTailscaleIp();
      return;
    }
    final gen = _sessionGeneration;
    _loading = true;
    final loadingSeq = ++_loadingSeq;
    _lastError = null;
    _notifySafe();

    try {
      await _refreshLocalHostIdentity();
      if (gen != _sessionGeneration || _disposed) return;
      await _refreshLocalTailscaleIp();
      if (gen != _sessionGeneration || _disposed) return;

      final rawBlob = _bridge.getLocalOption(kDeskLinkAuthSessionKey).trim();
      if (rawBlob.isEmpty) {
        await _cleanupOrphanedActiveUserScopeIfNeeded();
        if (gen != _sessionGeneration || _disposed) return;
        _session = null;
        _devices = const <DeskLinkDeviceInfo>[];
        _configSyncError = null;
        await _clearServerConfig();
        return;
      }

      final String? decrypted;
      try {
        decrypted = await _readStoredSessionPayload(rawBlob);
      } on MissingPluginException catch (e) {
        if (gen != _sessionGeneration || _disposed) return;
        _session = null;
        _devices = const <DeskLinkDeviceInfo>[];
        _configSyncError = null;
        _lastError = e.message ?? '安全存储插件暂不可用，请重试';
        await _clearServerConfig();
        return;
      } on PlatformException catch (e) {
        if (gen != _sessionGeneration || _disposed) return;
        _session = null;
        _devices = const <DeskLinkDeviceInfo>[];
        _configSyncError = null;
        _lastError = e.message ?? '安全存储暂不可用，请重试';
        await _clearServerConfig();
        return;
      }
      if (gen != _sessionGeneration || _disposed) return;

      final restored =
          decrypted == null ? null : _StoredAuthSession.tryParse(decrypted);
      if (restored == null) {
        final isWindowsDpapiFailure = _bridge.isWindows &&
            decrypted == null &&
            rawBlob.startsWith(WindowsDpapiSessionCodec._prefix);
        await _bridge.setLocalOption(kDeskLinkAuthSessionKey, '');
        await _cleanupOrphanedActiveUserScopeIfNeeded();
        if (gen != _sessionGeneration || _disposed) return;
        _session = null;
        _devices = const <DeskLinkDeviceInfo>[];
        _configSyncError = null;
        if (isWindowsDpapiFailure) {
          _lastError = '无法解密本机登录凭据，请重新登录账号';
        } else {
          await _clearServerConfig();
        }
        return;
      }

      // If auth base URL changed at build time, fail closed rather than using a
      // token issued by a different environment.
      final currentBase = _client.config.baseUri.toString();
      if (restored.authBaseUrl.isNotEmpty &&
          restored.authBaseUrl != currentBase) {
        await _bridge.setLocalOption(kDeskLinkAuthSessionKey, '');
        await _cleanupOrphanedActiveUserScopeIfNeeded();
        if (gen != _sessionGeneration || _disposed) return;
        _session = null;
        _devices = const <DeskLinkDeviceInfo>[];
        _configSyncError = null;
        await _clearServerConfig();
        return;
      }

      _session = restored;
      _devices = List<DeskLinkDeviceInfo>.unmodifiable(
        restored.cachedDevices
            .map((d) => d.online ? d.copyWith(online: false) : d),
      );
      final userKey = computeSafeUserKey(restored.user);
      await _bridge.setLocalOption(kDeskLinkSyncAbOption, 'N');
      await _bridge.setLocalOption(kDeskLinkActiveScopeUserKey, userKey);
      await _applyScopedFavoritesForUser(userKey);
      if (gen != _sessionGeneration || _disposed) return;

      if (restored.serverConfig != null) {
        await _writeServerConfig(restored.serverConfig!);
        _configSyncError = null;
      } else {
        await _clearServerConfig();
      }
      if (gen != _sessionGeneration || _disposed) return;

      if (rawBlob.startsWith(FallbackSecureSessionCodec._prefix) &&
          _sessionCodec is AndroidKeystoreSessionCodec) {
        try {
          await _persistSession();
        } catch (_) {}
        if (gen != _sessionGeneration || _disposed) return;
      }

      // Publish local session & cached devices immediately before waiting on
      // network bootstrap so cold launch never flashes the login card.
      _notifySafe();

      await _syncBootstrapWithFallbackProtection(
        clearCachedConfigOnTransientError: restored.serverConfig == null,
        rethrowAuthErrors: false,
        expectedGeneration: gen,
      );
      if (gen != _sessionGeneration || _disposed) return;
      _syncHeartbeatTimer();
    } finally {
      if (!_disposed && _loadingSeq == loadingSeq) {
        _loading = false;
        _initialized = true;
        _notifySafe();
      }
    }
  }

  /// Signs in against `auth-backend`, runs one-time V1 migration or multi-user
  /// isolation, pulls bootstrap config/devices, and writes server options
  /// atomically.
  ///
  /// Returns `true` if login AND server-config sync both succeeded, or `false`
  /// if authentication succeeded while initial config pull failed (leaving
  /// [configSyncError] populated and stale server options cleared for retry via
  /// [retrySyncConfig]).
  ///
  /// Throws [DeskLinkApiException] if authentication itself fails (`401`, `403`,
  /// network failure, or invalid login config payload).
  Future<bool> login({
    required String username,
    required String password,
  }) async {
    if (manualOnly) return false;
    final gen = ++_sessionGeneration;
    _loading = true;
    final loadingSeq = ++_loadingSeq;
    _lastError = null;
    _notifySafe();

    try {
      await _refreshLocalHostIdentity();
      if (gen != _sessionGeneration || _disposed) return false;
      await _refreshLocalTailscaleIp();
      if (gen != _sessionGeneration || _disposed) return false;

      final loginResult = await _client.login(
        username: username,
        password: password,
        clientPlatform: _bridge.platformName,
        clientDeviceId: _localPeerId,
        clientUuid: _localDeviceUuid,
      );
      if (gen != _sessionGeneration || _disposed) return false;

      final newUserKey = computeSafeUserKey(loginResult.user);
      final previousSession = _session;
      final previousDevices = List<DeskLinkDeviceInfo>.from(_devices);
      final previousActiveScopeKey =
          _bridge.getLocalOption(kDeskLinkActiveScopeUserKey).trim();
      final hadPreviousUser =
          previousSession != null || previousActiveScopeKey.isNotEmpty;

      if (previousSession != null) {
        final previousKey = computeSafeUserKey(previousSession.user);
        final switchingUsers = previousKey != newUserKey;
        await _teardownCurrentUserData(
          sessionToTeardown: previousSession,
          devicesSnapshot: previousDevices,
          revokeOnServer: true,
          sendOfflineOnServer: switchingUsers,
          clearSessionOption: false,
        );
        if (gen != _sessionGeneration || _disposed) return false;
      } else if (previousActiveScopeKey.isNotEmpty &&
          previousActiveScopeKey != newUserKey) {
        await _revokeLocalAccountAccessKeyOnUnbindIfNeeded(_localPeerId);
        await _wipeLocalGlobalPeerState();
        if (gen != _sessionGeneration || _disposed) return false;
      }

      await _migrateLegacyV1FavoritesOnceIfNeeded(
        targetUserKey: newUserKey,
        hadPreviousLoggedInUser: hadPreviousUser,
      );
      if (gen != _sessionGeneration || _disposed) return false;

      await _bridge.setLocalOption(kDeskLinkSyncAbOption, 'N');
      await _bridge.setLocalOption(kDeskLinkActiveScopeUserKey, newUserKey);
      await _applyScopedFavoritesForUser(newUserKey);
      if (gen != _sessionGeneration || _disposed) return false;

      final nextSession = _StoredAuthSession(
        accessToken: loginResult.accessToken,
        user: loginResult.user,
        serverConfig: loginResult.serverConfig,
        authBaseUrl: _client.config.baseUri.toString(),
        deviceAccessKey: loginResult.deviceAccessKey,
      );
      try {
        await _persistSession(
          sessionOverride: nextSession,
          devicesOverride: const <DeskLinkDeviceInfo>[],
        );
      } catch (e) {
        if (gen == _sessionGeneration && !_disposed) {
          await _rollbackFailedLoginPersistence();
        }
        if (e is DeskLinkApiException) rethrow;
        throw const DeskLinkApiException(
          statusCode: null,
          errorCode: 'SESSION_PERSIST_FAILED',
          message: '登录凭据保存失败，请重试',
        );
      }
      if (gen != _sessionGeneration || _disposed) return false;

      try {
        await _writeServerConfig(loginResult.serverConfig);
      } catch (e) {
        if (gen == _sessionGeneration && !_disposed) {
          await _rollbackFailedLoginPersistence();
        }
        if (e is DeskLinkApiException) rethrow;
        throw const DeskLinkApiException(
          statusCode: null,
          errorCode: 'SERVER_CONFIG_WRITE_FAILED',
          message: '服务器配置保存失败，请重试',
        );
      }
      if (gen != _sessionGeneration || _disposed) return false;

      _session = nextSession;
      _devices = const <DeskLinkDeviceInfo>[];
      _lastUploadedWallpaperFp = '';
      _configSyncError = null;

      final syncOk = await _syncBootstrapWithFallbackProtection(
        clearCachedConfigOnTransientError: false,
        markConfigSyncErrorOnTransientError: true,
        rethrowAuthErrors: true,
        expectedGeneration: gen,
      );
      if (gen != _sessionGeneration || _disposed) return false;
      _syncHeartbeatTimer();
      return syncOk;
    } on DeskLinkApiException catch (e) {
      if (gen == _sessionGeneration && !_disposed) {
        _lastError = e.message;
      }
      rethrow;
    } finally {
      if (!_disposed && _loadingSeq == loadingSeq) {
        _loading = false;
        _initialized = true;
        _notifySafe();
      }
    }
  }

  /// Retries pulling bootstrap & server config when initial sync failed or
  /// server config has not yet been applied for the current user.
  Future<bool> retrySyncConfig() async {
    if (_session == null) return false;
    final gen = _sessionGeneration;
    _loading = true;
    final loadingSeq = ++_loadingSeq;
    _lastError = null;
    _notifySafe();

    try {
      await _refreshLocalHostIdentity();
      if (gen != _sessionGeneration || _disposed) return false;
      await _refreshLocalTailscaleIp();
      if (gen != _sessionGeneration || _disposed) return false;
      final ok = await _syncBootstrapWithFallbackProtection(
        clearCachedConfigOnTransientError: _session?.serverConfig == null,
        markConfigSyncErrorOnTransientError: true,
        rethrowAuthErrors: false,
        expectedGeneration: gen,
      );
      if (gen != _sessionGeneration || _disposed) return false;
      _syncHeartbeatTimer();
      return ok;
    } finally {
      if (!_disposed && _loadingSeq == loadingSeq) {
        _loading = false;
        _notifySafe();
      }
    }
  }

  Future<void> refreshDevices() {
    final gen = _sessionGeneration;
    final pending = _deviceRefresh;
    if (pending != null && pending.generation == gen) return pending.future;
    // Login and logout may still hold the previous account's session.
    if (_loading || _disposed) return Future<void>.value();
    final future = _refreshDevices().whenComplete(() {
      if (_deviceRefresh?.generation == gen) _deviceRefresh = null;
    });
    _deviceRefresh = (generation: gen, future: future);
    return future;
  }

  Future<void> _refreshDevices() async {
    final session = _session;
    if (session == null) return;
    final gen = _sessionGeneration;
    _loading = true;
    final loadingSeq = ++_loadingSeq;
    _lastError = null;
    _notifySafe();

    try {
      late List<DeskLinkDeviceInfo> latestDevices;
      await Future.wait<void>([
        _client.listDevices(session.accessToken).then((value) {
          latestDevices = value;
        }),
        _refreshLocalHostIdentity(),
        _refreshLocalTailscaleIp(),
      ], eagerError: true);
      if (gen != _sessionGeneration || _disposed || _loadingSeq != loadingSeq) {
        return;
      }
      _applyDeviceList(latestDevices, gen, session.accessToken);
      final active = _session;
      final summaries = _StoredAuthSession.stripHeavyFields(latestDevices);
      if (active != null && !listEquals(active.cachedDevices, summaries)) {
        await _persistSession();
        if (gen != _sessionGeneration || _disposed) return;
      }
      await _syncAccountHostAccessKeyIfNeeded();
      if (gen != _sessionGeneration || _disposed) return;
      _syncHeartbeatTimer();
    } on DeskLinkApiException catch (e) {
      if (gen != _sessionGeneration || _disposed) return;
      if (e.isUnauthorized || e.isForbidden) {
        await _handleSessionRevoked(e.message);
      } else {
        _lastError = e.message;
      }
      rethrow;
    } finally {
      if (!_disposed && _loadingSeq == loadingSeq) {
        _loading = false;
        _notifySafe();
      }
    }
  }

  Future<void> logout({
    bool revokeOnServer = true,
    bool sendOfflineOnServer = true,
  }) async {
    if (manualOnly) return;
    final gen = ++_sessionGeneration;
    _loading = true;
    final loadingSeq = ++_loadingSeq;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _notifySafe();

    try {
      final session = _session;
      final devicesSnapshot = List<DeskLinkDeviceInfo>.from(_devices);
      await _refreshLocalHostIdentity();
      if (gen != _sessionGeneration || _disposed) return;

      clearDeskLinkWallpaperCache();
      await _closeSubWindowsBestEffort();
      if (gen != _sessionGeneration || _disposed) return;

      if (session != null) {
        await _clearLocalUserData(
          sessionToTeardown: session,
          devicesSnapshot: devicesSnapshot,
          clearSessionOption: true,
        );
      } else {
        await _revokeLocalAccountAccessKeyOnUnbindIfNeeded(_localPeerId);
        await _wipeLocalGlobalPeerState();
        await _clearServerConfig();
        await _bridge.setLocalOption(kDeskLinkAuthSessionKey, '');
        await _bridge.setLocalOption(kDeskLinkActiveScopeUserKey, '');
      }
      if (gen != _sessionGeneration || _disposed) return;

      final hadBoundHost = _bridge.isWindows &&
          _localPeerId.isNotEmpty &&
          devicesSnapshot.any((d) => normalizePeerId(d.peerId) == _localPeerId);

      _session = null;
      _devices = const <DeskLinkDeviceInfo>[];
      _lastUploadedWallpaperFp = '';
      _configSyncError = null;
      _lastError = null;
      _scopedFavs = const <String>{};
      _scopedAliases = const <String, String>{};
      _notifySafe();

      if (session != null) {
        await _bestEffortServerTeardown(
          accessToken: session.accessToken,
          revokeOnServer: revokeOnServer,
          sendOfflineOnServer: sendOfflineOnServer && hadBoundHost,
          peerId: _localPeerId,
          deviceUuid: _localDeviceUuid,
        );
      }
    } finally {
      if (!_disposed && _loadingSeq == loadingSeq) {
        _loading = false;
        _notifySafe();
      }
    }
  }

  /// Binds the current Windows device to the logged-in account.
  /// Surfaces `409 DEVICE_OWNED_BY_OTHER_ACCOUNT` clearly via
  /// [DeskLinkApiException].
  Future<DeskLinkDeviceInfo> bindCurrentHost({String alias = ''}) async {
    final session = _session;
    if (session == null) {
      throw const DeskLinkApiException(
        statusCode: 401,
        errorCode: 'UNAUTHORIZED',
        message: '请先登录后再绑定本机',
      );
    }
    if (!_bridge.isWindows) {
      throw const DeskLinkApiException(
        statusCode: 400,
        errorCode: 'UNSUPPORTED_PLATFORM',
        message: '仅支持将 Windows 桌面端绑定为受控主机',
      );
    }

    final gen = _sessionGeneration;
    _loading = true;
    final loadingSeq = ++_loadingSeq;
    _lastError = null;
    _notifySafe();

    try {
      await _refreshLocalHostIdentity();
      if (gen != _sessionGeneration || _disposed) {
        throw const DeskLinkApiException(
          statusCode: 401,
          errorCode: 'UNAUTHORIZED',
          message: '登录状态已变更，请重试',
        );
      }
      await _refreshLocalTailscaleIp();
      if (gen != _sessionGeneration || _disposed) {
        throw const DeskLinkApiException(
          statusCode: 401,
          errorCode: 'UNAUTHORIZED',
          message: '登录状态已变更，请重试',
        );
      }
      if (!isReadyDeviceId(_localPeerId) || _localDeviceUuid.isEmpty) {
        throw const DeskLinkApiException(
          statusCode: 400,
          errorCode: 'HOST_NOT_READY',
          message: '本机设备 ID 尚未就绪，请稍后再试',
        );
      }

      final hostname = await _bridge.getHostname();
      final unattendedEnabled = await _bridge.isUnattendedEnabled();
      final wallpaper = await _captureWallpaperBestEffort();
      final shouldUploadWallpaper = wallpaper != null &&
          wallpaper.base64Data.isNotEmpty &&
          wallpaper.fingerprint.isNotEmpty &&
          wallpaper.fingerprint != _lastUploadedWallpaperFp;
      final bound = await _client.bindDevice(
        session.accessToken,
        peerId: _localPeerId,
        deviceUuid: _localDeviceUuid,
        hostname: hostname.isEmpty ? 'Windows' : hostname,
        os: 'windows',
        alias: alias.trim(),
        unattendedEnabled: unattendedEnabled,
        tailscaleIp: _localTailscaleIp,
        wallpaperB64: shouldUploadWallpaper ? wallpaper.base64Data : null,
      );
      if (gen != _sessionGeneration || _disposed) {
        throw const DeskLinkApiException(
          statusCode: 401,
          errorCode: 'UNAUTHORIZED',
          message: '登录状态已变更，请重试',
        );
      }
      if (shouldUploadWallpaper) {
        _lastUploadedWallpaperFp = wallpaper.fingerprint;
      }

      if (bound != null) {
        _upsertDevice(bound);
      } else {
        final listed = await _client.listDevices(session.accessToken);
        if (gen != _sessionGeneration || _disposed) {
          throw const DeskLinkApiException(
            statusCode: 401,
            errorCode: 'UNAUTHORIZED',
            message: '登录状态已变更，请重试',
          );
        }
        _applyDeviceList(listed, gen, session.accessToken);
      }
      await _persistSession();
      if (gen != _sessionGeneration || _disposed) {
        throw const DeskLinkApiException(
          statusCode: 401,
          errorCode: 'UNAUTHORIZED',
          message: '登录状态已变更，请重试',
        );
      }

      final syncedAccessKey = await _syncAccountHostAccessKeyIfNeeded();
      if (gen != _sessionGeneration || _disposed) {
        throw const DeskLinkApiException(
          statusCode: 401,
          errorCode: 'UNAUTHORIZED',
          message: '登录状态已变更，请重试',
        );
      }
      _syncHeartbeatTimer();
      if (syncedAccessKey && !unattendedEnabled) {
        await sendHeartbeatNow();
      }
      return currentDeviceBinding ??
          bound ??
          DeskLinkDeviceInfo(
            peerId: _localPeerId,
            hostname: hostname,
            alias: alias.trim(),
            os: 'windows',
            online: true,
            lastSeenAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
            unattendedEnabled: unattendedEnabled,
            boundAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
            tailscaleIp: _localTailscaleIp,
          );
    } on DeskLinkApiException catch (e) {
      if (gen == _sessionGeneration && !_disposed) {
        _lastError = e.message;
        if (e.isUnauthorized || e.isForbidden) {
          await _handleSessionRevoked(e.message);
        }
      }
      rethrow;
    } finally {
      if (!_disposed && _loadingSeq == loadingSeq) {
        _loading = false;
        _notifySafe();
      }
    }
  }

  Future<void> unbindDevice(String peerId) async {
    final session = _session;
    if (session == null) {
      throw const DeskLinkApiException(
        statusCode: 401,
        errorCode: 'UNAUTHORIZED',
        message: '请先登录账号',
      );
    }

    final gen = _sessionGeneration;
    final targetId = normalizePeerId(peerId);
    final userKey = computeSafeUserKey(session.user);
    _loading = true;
    final loadingSeq = ++_loadingSeq;
    _lastError = null;
    _notifySafe();

    try {
      await _client.unbindDevice(session.accessToken, targetId);
      if (gen != _sessionGeneration || _disposed) return;

      await _setPeerOption(targetId, kDeskLinkTailscaleIpOption, '');
      await _clearQuickLaunchKeysForPeers(userKey, <String>[targetId]);
      await _revokeLocalAccountAccessKeyOnUnbindIfNeeded(targetId);
      if (gen != _sessionGeneration || _disposed) return;

      _devices = List<DeskLinkDeviceInfo>.unmodifiable(
        _devices.where((d) => normalizePeerId(d.peerId) != targetId),
      );
      await _persistSession();
      if (gen != _sessionGeneration || _disposed) return;
      if (targetId == _localPeerId || !isCurrentDeviceBound) {
        _lastUploadedWallpaperFp = '';
      }
      _syncHeartbeatTimer();
    } on DeskLinkApiException catch (e) {
      if (gen != _sessionGeneration || _disposed) return;
      _lastError = e.message;
      if (e.isUnauthorized || e.isForbidden) {
        await _handleSessionRevoked(e.message);
      }
      rethrow;
    } finally {
      if (!_disposed && _loadingSeq == loadingSeq) {
        _loading = false;
        _notifySafe();
      }
    }
  }

  Future<void> renameDevice(String peerId, String alias) async {
    final session = _session;
    if (session == null) {
      throw const DeskLinkApiException(
        statusCode: 401,
        errorCode: 'UNAUTHORIZED',
        message: '请先登录账号',
      );
    }

    final gen = _sessionGeneration;
    final targetId = normalizePeerId(peerId);
    final trimmedAlias = alias.trim();
    _loading = true;
    final loadingSeq = ++_loadingSeq;
    _lastError = null;
    _notifySafe();

    try {
      final updated = await _client.updateDeviceAlias(
        session.accessToken,
        targetId,
        trimmedAlias,
      );
      if (gen != _sessionGeneration || _disposed) return;

      if (updated != null) {
        _upsertDevice(updated);
      } else {
        _devices = List<DeskLinkDeviceInfo>.unmodifiable(
          _devices.map(
            (d) => normalizePeerId(d.peerId) == targetId
                ? d.copyWith(alias: trimmedAlias)
                : d,
          ),
        );
      }
      await _persistSession();
      if (gen != _sessionGeneration || _disposed) return;

      if (_scopedFavs.contains(targetId) ||
          _scopedAliases.containsKey(targetId)) {
        await _bridge.setPeerAlias(targetId, trimmedAlias);
        if (gen != _sessionGeneration || _disposed) return;
        final nextAliases = Map<String, String>.from(_scopedAliases);
        if (trimmedAlias.isEmpty) {
          nextAliases.remove(targetId);
        } else {
          nextAliases[targetId] = trimmedAlias;
        }
        _scopedAliases = Map<String, String>.unmodifiable(nextAliases);
        await _saveScopedFavorites(
          computeSafeUserKey(session.user),
          _ScopedFavoritesData(
            favs: _scopedFavs.toList(growable: false),
            aliases: nextAliases,
          ),
        );
      }
    } on DeskLinkApiException catch (e) {
      if (gen != _sessionGeneration || _disposed) return;
      _lastError = e.message;
      if (e.isUnauthorized || e.isForbidden) {
        await _handleSessionRevoked(e.message);
      }
      rethrow;
    } finally {
      if (!_disposed && _loadingSeq == loadingSeq) {
        _loading = false;
        _notifySafe();
      }
    }
  }

  /// Captures current `mainGetFav()` and local aliases into the logged-in
  /// user's scoped local storage so favorites never bleed across accounts.
  Future<void> syncCurrentScopeFavorites() async {
    final session = _session;
    if (session == null) return;
    final userKey = computeSafeUserKey(session.user);
    final data = await _captureCurrentScopeFavorites(
      existingAliases: _scopedAliases,
    );
    _scopedFavs = Set<String>.unmodifiable(data.favs);
    _scopedAliases = Map<String, String>.unmodifiable(data.aliases);
    await _saveScopedFavorites(userKey, data);
    _notifySafe();
  }

  /// Re-detects the local Tailscale `100.64.0.0/10` IPv4 address (e.g. when
  /// resuming from Android VPN settings or re-checking in Settings).
  ///
  /// Notifies listeners when the detected IP changes and [notify] is `true`,
  /// and sends a host heartbeat when authenticated and bound on Windows.
  Future<String> refreshLocalTailscaleIp({bool notify = true}) async {
    final prevTs = _localTailscaleIp;
    final nextTs = await _refreshLocalTailscaleIp();
    final changed = prevTs != nextTs;
    if (changed && notify) {
      _notifySafe();
    }
    final boundIpDiffers = isCurrentDeviceBound &&
        (currentDeviceBinding?.tailscaleIp.trim() ?? '') != nextTs;
    if (!_disposed &&
        isAuthenticated &&
        isCurrentDeviceBound &&
        (changed || boundIpDiffers)) {
      await sendHeartbeatNow();
    }
    return nextTs;
  }

  /// Configures or clears `desklink-tailscale-ip` for [device] before starting
  /// a remote session so native P2P uses Tailscale direct routing only when
  /// both local and target devices have a valid `100.64.0.0/10` IPv4 address.
  Future<void> preparePeerDirectRoute(DeskLinkDeviceInfo device) async {
    final targetId = normalizePeerId(device.peerId);
    if (targetId.isEmpty) return;

    final prevTs = _localTailscaleIp;
    await _refreshLocalTailscaleIp();
    final routeIp =
        (isTailscaleReady && device.hasTailscaleIp)
            ? device.tailscaleIp.trim()
            : '';
    await _setPeerOption(targetId, kDeskLinkTailscaleIpOption, routeIp);
    if (prevTs != _localTailscaleIp) {
      _notifySafe();
    }
  }

  /// Clears any stale cached `desklink-tailscale-ip` for an unmatched or
  /// non-account peer before connecting.
  Future<void> clearPeerDirectRoute(String peerId) async {
    final targetId = normalizePeerId(peerId);
    if (targetId.isEmpty) return;
    await _setPeerOption(targetId, kDeskLinkTailscaleIpOption, '');
  }

  @visibleForTesting
  Future<void> sendHeartbeatNow() async {
    if (_heartbeatInFlight) return;
    final session = _session;
    final gen = _sessionGeneration;
    if (session == null || !_bridge.isWindows || !isCurrentDeviceBound) {
      return;
    }
    _heartbeatInFlight = true;
    try {
      final prevTs = _localTailscaleIp;
      await _refreshLocalHostIdentity();
      if (gen != _sessionGeneration || _disposed) return;
      await _refreshLocalTailscaleIp();
      if (gen != _sessionGeneration || _disposed) return;
      if (!isReadyDeviceId(_localPeerId) || _localDeviceUuid.isEmpty) return;
      await _syncAccountHostAccessKeyIfNeeded();
      if (gen != _sessionGeneration || _disposed) return;
      final hostname = await _bridge.getHostname();
      final unattendedEnabled = await _bridge.isUnattendedEnabled();
      final wallpaper = await _captureWallpaperBestEffort();
      final shouldUploadWallpaper = wallpaper != null &&
          wallpaper.base64Data.isNotEmpty &&
          wallpaper.fingerprint.isNotEmpty &&
          wallpaper.fingerprint != _lastUploadedWallpaperFp;
      final updated = await _client.sendHeartbeat(
        session.accessToken,
        peerId: _localPeerId,
        deviceUuid: _localDeviceUuid,
        hostname: hostname.isEmpty ? 'Windows' : hostname,
        unattendedEnabled: unattendedEnabled,
        tailscaleIp: _localTailscaleIp,
        wallpaperB64: shouldUploadWallpaper ? wallpaper.base64Data : null,
      );
      if (!_isCurrentDeviceSession(gen, session.accessToken)) return;
      if (shouldUploadWallpaper) {
        _lastUploadedWallpaperFp = wallpaper.fingerprint;
      }
      if (updated != null) {
        final merged = shouldUploadWallpaper && updated.wallpaperRevision.isNotEmpty
            ? updated.copyWith(wallpaperB64: wallpaper.base64Data)
            : _reuseWallpaper(updated, _devices);
        _upsertDevice(merged);
        if (merged.wallpaperRevision.isNotEmpty && !merged.hasWallpaper) {
          unawaited(_loadWallpapers([merged], gen, session.accessToken));
        }
        _notifySafe();
      } else if (prevTs != _localTailscaleIp) {
        _notifySafe();
      }
    } on DeskLinkApiException catch (e) {
      if (!_isCurrentDeviceSession(gen, session.accessToken)) return;
      if (e.isUnauthorized || e.isForbidden) {
        await _handleSessionRevoked(e.message);
      } else if (e.isNotFound) {
        await _revokeLocalAccountAccessKeyOnUnbindIfNeeded(_localPeerId);
        if (!_isCurrentDeviceSession(gen, session.accessToken)) return;
        final targetId = _localPeerId;
        _devices = List<DeskLinkDeviceInfo>.unmodifiable(
          _devices.where((d) => normalizePeerId(d.peerId) != targetId),
        );
        _lastUploadedWallpaperFp = '';
        _syncHeartbeatTimer();
        await _persistSession();
        _notifySafe();
      }
    } catch (_) {
      // Keep periodic heartbeat resilient across transient network drops.
    } finally {
      _heartbeatInFlight = false;
    }
  }

  Future<bool> _syncBootstrapWithFallbackProtection({
    required bool clearCachedConfigOnTransientError,
    bool markConfigSyncErrorOnTransientError = false,
    required bool rethrowAuthErrors,
    int? expectedGeneration,
  }) async {
    final gen = expectedGeneration ?? _sessionGeneration;
    final session = _session;
    if (session == null || gen != _sessionGeneration || _disposed) return false;

    try {
      final boot = await _client.bootstrap(session.accessToken);
      if (gen != _sessionGeneration || _disposed) return false;

      await _writeServerConfig(boot.serverConfig);
      if (gen != _sessionGeneration || _disposed) return false;

      final effectiveAccessKey = boot.deviceAccessKey.isNotEmpty
          ? boot.deviceAccessKey
          : session.deviceAccessKey;
      _applyDeviceList(boot.devices, gen, session.accessToken);
      _session = session.copyWith(
        user: boot.user,
        serverConfig: boot.serverConfig,
        deviceAccessKey: effectiveAccessKey,
        cachedDevices: _StoredAuthSession.stripHeavyFields(boot.devices),
      );
      _configSyncError = null;
      await _persistSession();
      if (gen != _sessionGeneration || _disposed) return false;
      await _syncAccountHostAccessKeyIfNeeded();
      if (gen != _sessionGeneration || _disposed) return false;
      await _bridge.loadFavPeers();
      await _bridge.loadRecentPeers();
      return true;
    } on DeskLinkApiException catch (e) {
      if (gen != _sessionGeneration || _disposed) return false;
      if (e.isUnauthorized || e.isForbidden) {
        try {
          await _handleSessionRevoked(e.message);
        } catch (_) {}
        if (rethrowAuthErrors) rethrow;
        return false;
      }

      final mustClear = clearCachedConfigOnTransientError ||
          e.isInvalidServerConfig ||
          session.serverConfig == null;
      if (mustClear) {
        try {
          await _clearServerConfig();
        } catch (_) {}
        if (gen != _sessionGeneration || _disposed) return false;
        _session = session.copyWith(
          clearServerConfig: true,
          cachedDevices: const <DeskLinkDeviceInfo>[],
        );
        _devices = const <DeskLinkDeviceInfo>[];
        _configSyncError = e.message;
        try {
          await _persistSession();
        } catch (_) {}
      } else {
        if (markConfigSyncErrorOnTransientError) {
          _configSyncError = e.message;
        }
        _lastError = e.message;
      }
      return false;
    } catch (_) {
      if (gen != _sessionGeneration || _disposed) return false;
      final mustClear =
          clearCachedConfigOnTransientError || session.serverConfig == null;
      if (mustClear) {
        try {
          await _clearServerConfig();
        } catch (_) {}
        if (gen != _sessionGeneration || _disposed) return false;
        _session = session.copyWith(
          clearServerConfig: true,
          cachedDevices: const <DeskLinkDeviceInfo>[],
        );
        _devices = const <DeskLinkDeviceInfo>[];
        _configSyncError = '同步服务器配置失败，请重试';
        try {
          await _persistSession();
        } catch (_) {}
      } else {
        if (markConfigSyncErrorOnTransientError) {
          _configSyncError = '同步服务器配置失败，请重试';
        }
        _lastError = '同步服务器配置失败，请重试';
      }
      return false;
    }
  }

  Future<void> _rollbackFailedLoginPersistence() async {
    _session = null;
    _devices = const <DeskLinkDeviceInfo>[];
    _lastUploadedWallpaperFp = '';
    _configSyncError = null;
    _scopedFavs = const <String>{};
    _scopedAliases = const <String, String>{};
    try {
      await _bridge.setLocalOption(kDeskLinkAuthSessionKey, '');
      await _bridge.setLocalOption(kDeskLinkActiveScopeUserKey, '');
    } catch (_) {}
    try {
      await _clearServerConfig();
    } catch (_) {}
    _syncHeartbeatTimer();
    _notifySafe();
  }

  Future<void> _handleSessionRevoked(String message) async {
    _sessionGeneration++;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    clearDeskLinkWallpaperCache();
    await _closeSubWindowsBestEffort();
    final session = _session;
    final devicesSnapshot = List<DeskLinkDeviceInfo>.from(_devices);
    if (session != null) {
      await _clearLocalUserData(
        sessionToTeardown: session,
        devicesSnapshot: devicesSnapshot,
        clearSessionOption: true,
      );
    } else {
      await _revokeLocalAccountAccessKeyOnUnbindIfNeeded(_localPeerId);
      await _wipeLocalGlobalPeerState();
      await _clearServerConfig();
      await _bridge.setLocalOption(kDeskLinkAuthSessionKey, '');
      await _bridge.setLocalOption(kDeskLinkActiveScopeUserKey, '');
    }
    _session = null;
    _devices = const <DeskLinkDeviceInfo>[];
    _lastUploadedWallpaperFp = '';
    _configSyncError = null;
    _lastError = message;
    _scopedFavs = const <String>{};
    _scopedAliases = const <String, String>{};
    _notifySafe();
  }

  Future<void> _clearLocalUserData({
    required _StoredAuthSession sessionToTeardown,
    required List<DeskLinkDeviceInfo> devicesSnapshot,
    required bool clearSessionOption,
  }) async {
    final userKey = computeSafeUserKey(sessionToTeardown.user);
    final captured = await _captureCurrentScopeFavorites(
      existingAliases: _scopedAliases,
    );
    await _saveScopedFavorites(userKey, captured);

    await _revokeLocalAccountAccessKeyOnUnbindIfNeeded(_localPeerId);

    final extraPeerIds = <String>{
      ...captured.favs,
      ...devicesSnapshot.map((d) => normalizePeerId(d.peerId)),
      ..._readQuickLaunchIndex(userKey),
    };
    await _clearQuickLaunchKeysForPeers(userKey, extraPeerIds);
    await _wipeLocalGlobalPeerState(extraPeerIds: extraPeerIds);
    await _clearServerConfig();
    if (clearSessionOption) {
      await _bridge.setLocalOption(kDeskLinkAuthSessionKey, '');
      await _bridge.setLocalOption(kDeskLinkActiveScopeUserKey, '');
    }
  }

  Future<void> _bestEffortServerTeardown({
    required String accessToken,
    required bool revokeOnServer,
    required bool sendOfflineOnServer,
    required String peerId,
    required String deviceUuid,
  }) async {
    if (sendOfflineOnServer &&
        peerId.isNotEmpty &&
        deviceUuid.isNotEmpty) {
      try {
        await _client
            .sendOffline(
              accessToken,
              peerId,
              deviceUuid,
              timeout: kDeskLinkBestEffortLogoutTimeout,
            )
            .timeout(kDeskLinkBestEffortLogoutTimeout);
      } catch (_) {}
    }

    if (revokeOnServer) {
      try {
        await _client
            .logout(
              accessToken,
              timeout: kDeskLinkBestEffortLogoutTimeout,
            )
            .timeout(kDeskLinkBestEffortLogoutTimeout);
      } catch (_) {}
    }
  }

  Future<void> _teardownCurrentUserData({
    required _StoredAuthSession sessionToTeardown,
    required List<DeskLinkDeviceInfo> devicesSnapshot,
    required bool revokeOnServer,
    required bool sendOfflineOnServer,
    required bool clearSessionOption,
  }) async {
    final hadBoundHost = _bridge.isWindows &&
        _localPeerId.isNotEmpty &&
        devicesSnapshot.any((d) => normalizePeerId(d.peerId) == _localPeerId);

    await _closeSubWindowsBestEffort();
    await _clearLocalUserData(
      sessionToTeardown: sessionToTeardown,
      devicesSnapshot: devicesSnapshot,
      clearSessionOption: clearSessionOption,
    );

    await _bestEffortServerTeardown(
      accessToken: sessionToTeardown.accessToken,
      revokeOnServer: revokeOnServer,
      sendOfflineOnServer: sendOfflineOnServer && hadBoundHost,
      peerId: _localPeerId,
      deviceUuid: _localDeviceUuid,
    );
  }

  Future<void> _clearQuickLaunchKeysForPeers(
    String userKey,
    Iterable<String> peerIds,
  ) async {
    final normalized = <String>{
      for (final id in peerIds)
        if (normalizePeerId(id).isNotEmpty) normalizePeerId(id),
    };
    for (final id in normalized) {
      final scoped = _scopedQuickLaunchKey(userKey, id);
      if (scoped.isNotEmpty) {
        await _bridge.setLocalOption(scoped, '');
      }
      final legacyKey = '$kDeskLinkQuickLaunchPrefix$id';
      await _bridge.setLocalOption(legacyKey, '');
      if (!isTest) {
        try {
          await bind.setLocalFlutterOption(k: legacyKey, v: '');
        } catch (_) {}
      }
    }
    final indexKey = _quickLaunchIndexKey(userKey);
    if (indexKey.isNotEmpty) {
      final remaining = _readQuickLaunchIndex(userKey)..removeAll(normalized);
      await _bridge.setLocalOption(
        indexKey,
        remaining.isEmpty ? '' : jsonEncode(remaining.toList(growable: false)),
      );
    }
  }

  Future<void> _cleanupOrphanedActiveUserScopeIfNeeded() async {
    final orphanedUserKey =
        _bridge.getLocalOption(kDeskLinkActiveScopeUserKey).trim();
    if (orphanedUserKey.isEmpty) return;
    await _revokeLocalAccountAccessKeyOnUnbindIfNeeded(_localPeerId);
    final captured = await _captureCurrentScopeFavorites();
    await _saveScopedFavorites(orphanedUserKey, captured);
    await _wipeLocalGlobalPeerState(extraPeerIds: captured.favs.toSet());
    await _bridge.setLocalOption(kDeskLinkActiveScopeUserKey, '');
  }

  Future<void> _wipeLocalGlobalPeerState({
    Set<String> extraPeerIds = const <String>{},
  }) async {
    final peersToClean = <String>{
      for (final id in extraPeerIds)
        if (normalizePeerId(id).isNotEmpty) normalizePeerId(id),
    };

    try {
      for (final fav in await _bridge.getFav()) {
        final id = normalizePeerId(fav);
        if (id.isNotEmpty) peersToClean.add(id);
      }
    } catch (_) {}

    try {
      final recentPeers = await _readRecentPeersFromBridge();
      for (final peer in recentPeers) {
        final id = normalizePeerId(peer['id']?.toString() ?? '');
        if (id.isNotEmpty) peersToClean.add(id);
      }
    } catch (_) {}

    try {
      final lastRemoteId = normalizePeerId(await _bridge.getLastRemoteId());
      if (lastRemoteId.isNotEmpty) peersToClean.add(lastRemoteId);
    } catch (_) {}

    await _bridge.storeFav(const <String>[]);
    await _bridge.clearRemoteId();

    for (final peerId in peersToClean) {
      await _setPeerOption(peerId, kDeskLinkTailscaleIpOption, '');
      await _bridge.forgetPassword(peerId);
      await _bridge.removePeer(peerId);
    }

    await _bridge.setLocalOption(kDeskLinkSyncAbOption, 'N');
    await _bridge.loadFavPeers();
    await _bridge.loadRecentPeers();
  }

  Future<void> _migrateLegacyV1FavoritesOnceIfNeeded({
    required String targetUserKey,
    required bool hadPreviousLoggedInUser,
  }) async {
    final migratedFlag =
        _bridge.getLocalOption(kDeskLinkLegacyFavMigratedKey).trim();
    if (migratedFlag == 'Y') return;

    if (!hadPreviousLoggedInUser) {
      final existingScope = _readScopedFavorites(targetUserKey);
      final legacy = await _captureCurrentScopeFavorites();
      if (legacy.favs.isNotEmpty || legacy.aliases.isNotEmpty) {
        final mergedFavs = <String>[
          ...existingScope.favs,
          for (final id in legacy.favs)
            if (!existingScope.favs.contains(id)) id,
        ];
        final mergedAliases = <String, String>{
          ...legacy.aliases,
          ...existingScope.aliases,
        };
        await _saveScopedFavorites(
          targetUserKey,
          _ScopedFavoritesData(favs: mergedFavs, aliases: mergedAliases),
        );
      }
    }

    await _bridge.setLocalOption(kDeskLinkLegacyFavMigratedKey, 'Y');
  }

  Future<void> _applyScopedFavoritesForUser(String userKey) async {
    final scoped = _readScopedFavorites(userKey);
    _scopedFavs = Set<String>.unmodifiable(scoped.favs);
    _scopedAliases = Map<String, String>.unmodifiable(scoped.aliases);

    await _bridge.storeFav(scoped.favs);
    for (final entry in scoped.aliases.entries) {
      await _bridge.setPeerAlias(entry.key, entry.value);
    }
    await _bridge.loadFavPeers();
    await _bridge.loadRecentPeers();
  }

  Future<_ScopedFavoritesData> _captureCurrentScopeFavorites({
    Map<String, String> existingAliases = const <String, String>{},
  }) async {
    final favs = <String>[];
    for (final rawId in await _bridge.getFav()) {
      final id = normalizePeerId(rawId);
      if (id.isNotEmpty && !favs.contains(id)) {
        favs.add(id);
      }
    }

    final aliases = <String, String>{
      for (final id in favs)
        if (existingAliases.containsKey(id)) id: existingAliases[id]!,
    };
    final favSet = favs.toSet();
    final recentPeers = await _readRecentPeersFromBridge();
    for (final peer in recentPeers) {
      final id = normalizePeerId(peer['id']?.toString() ?? '');
      if (id.isEmpty || !favSet.contains(id)) continue;
      final alias =
          peer['alias'] is String ? (peer['alias'] as String).trim() : '';
      if (alias.isNotEmpty) {
        aliases[id] = alias;
      } else {
        aliases.remove(id);
      }
    }

    for (final id in favs) {
      if (!aliases.containsKey(id)) {
        try {
          final alias = (await _bridge.getPeerOption(id, 'alias')).trim();
          if (alias.isNotEmpty) {
            aliases[id] = alias;
          }
        } catch (_) {}
      }
    }

    return _ScopedFavoritesData(favs: favs, aliases: aliases);
  }

  _ScopedFavoritesData _readScopedFavorites(String userKey) {
    final raw =
        _bridge.getLocalOption('$kDeskLinkScopeFavPrefix$userKey').trim();
    if (raw.isEmpty) return const _ScopedFavoritesData();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return _ScopedFavoritesData.fromJson(
          Map<String, dynamic>.from(decoded),
        );
      }
    } catch (_) {}
    return const _ScopedFavoritesData();
  }

  Future<void> _saveScopedFavorites(
    String userKey,
    _ScopedFavoritesData data,
  ) async {
    await _bridge.setLocalOption(
      '$kDeskLinkScopeFavPrefix$userKey',
      jsonEncode(data.toJson()),
    );
  }

  Future<List<Map<String, dynamic>>> _readRecentPeersFromBridge() async {
    try {
      final raw = await _bridge.loadRecentPeersJson();
      if (raw.trim().isEmpty) return const <Map<String, dynamic>>[];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <Map<String, dynamic>>[];
      return decoded
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
    } catch (_) {
      return const <Map<String, dynamic>>[];
    }
  }

  Future<void> _writeServerConfig(AutoServerConfig cfg) {
    return _writeRawServerOptions(
      idServer: cfg.idServer,
      relayServer: cfg.relayServer,
      key: cfg.key,
      apiServer: cfg.apiServer,
    );
  }

  Future<void> _clearServerConfig() {
    return _writeRawServerOptions(
      idServer: '',
      relayServer: '',
      key: '',
      apiServer: '',
    );
  }

  Future<void> _writeRawServerOptions({
    required String idServer,
    required String relayServer,
    required String key,
    required String apiServer,
  }) async {
    final merged = <String, String>{};
    try {
      final existingRaw = await _bridge.getOptionsJson();
      if (existingRaw.trim().isNotEmpty) {
        final decoded = jsonDecode(existingRaw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (k is String && v != null) {
              merged[k] = v.toString();
            }
          });
        }
      }
    } catch (_) {}

    merged['custom-rendezvous-server'] = idServer;
    merged['relay-server'] = relayServer;
    merged['key'] = key;
    merged['api-server'] = apiServer;
    await _bridge.setOptionsJson(jsonEncode(merged));
  }

  Future<String?> _readStoredSessionPayload(String rawBlob) async {
    Object? transientError;
    StackTrace? transientStackTrace;
    try {
      final decoded = await _sessionCodec.decodeAsync(rawBlob);
      if (decoded != null) {
        return decoded;
      }
    } on MissingPluginException catch (e, st) {
      transientError = e;
      transientStackTrace = st;
    } on PlatformException catch (e, st) {
      transientError = e;
      transientStackTrace = st;
    } catch (_) {}
    final inTestEnv =
        isTest || Platform.environment['FLUTTER_TEST'] == 'true';
    if ((!Platform.isAndroid && !Platform.isWindows) || inTestEnv) {
      try {
        final fallback = const FallbackSecureSessionCodec().decode(rawBlob);
        if (fallback != null) {
          return fallback;
        }
      } catch (_) {}
    }
    if (transientError != null) {
      Error.throwWithStackTrace(
        transientError,
        transientStackTrace ?? StackTrace.current,
      );
    }
    return null;
  }

  Future<String> _writeStoredSessionPayload(String plaintext) async {
    try {
      return await _sessionCodec.encodeAsync(plaintext);
    } on MissingPluginException {
      if (!Platform.isAndroid ||
          isTest ||
          Platform.environment['FLUTTER_TEST'] == 'true') {
        return const FallbackSecureSessionCodec().encode(plaintext);
      }
      rethrow;
    }
  }

  Future<void> _persistSession({
    _StoredAuthSession? sessionOverride,
    List<DeskLinkDeviceInfo>? devicesOverride,
  }) async {
    final session = sessionOverride ?? _session;
    if (session == null) {
      await _bridge.setLocalOption(kDeskLinkAuthSessionKey, '');
      return;
    }
    final devicesList = devicesOverride ?? _devices;
    final snapshot = session.copyWith(
      cachedDevices: _StoredAuthSession.stripHeavyFields(devicesList),
    );
    final payload = jsonEncode(snapshot.toJson());
    final generation = _sessionGeneration;
    final encoded = await _writeStoredSessionPayload(payload);
    if (_disposed || generation != _sessionGeneration) return;
    await _bridge.setLocalOption(kDeskLinkAuthSessionKey, encoded);
    if (!_disposed &&
        generation == _sessionGeneration &&
        identical(_session, session)) {
      _session = snapshot;
    }
  }

  Future<void> _refreshLocalHostIdentity() async {
    try {
      final rawId = await _bridge.getMyId();
      final normalized = normalizePeerId(rawId);
      if (isReadyDeviceId(normalized)) {
        _localPeerId = normalized;
      } else {
        _localPeerId = '';
      }
    } catch (_) {}

    try {
      _localDeviceUuid = (await _bridge.getUuid()).trim();
    } catch (_) {}
  }

  Future<DeskLinkWallpaperSnapshot?> _captureWallpaperBestEffort() async {
    try {
      return await _wallpaperProvider();
    } catch (_) {
      return null;
    }
  }

  Future<String> _refreshLocalTailscaleIp() async {
    final detected = await _tailscaleDetector.detectLocalIpv4();
    final normalized = isDeskLinkTailscaleIpv4(detected) ? detected.trim() : '';
    _localTailscaleIp = normalized;
    return normalized;
  }

  Future<void> _setPeerOption(String id, String key, String value) async {
    final targetId = normalizePeerId(id);
    if (targetId.isEmpty) return;
    try {
      final overrideFn = _setPeerOptionOverride;
      if (overrideFn != null) {
        await overrideFn(targetId, key, value);
        return;
      }
      final Object bridge = _bridge;
      if (bridge is DeskLinkPeerOptionBridge) {
        final DeskLinkPeerOptionBridge peerBridge = bridge;
        await peerBridge.setPeerOption(targetId, key, value);
      }
    } catch (_) {}
  }

  Future<void> _closeSubWindowsBestEffort() async {
    final overrideFn = _closeSubWindowsOverride;
    if (overrideFn != null) {
      try {
        await overrideFn();
      } catch (_) {}
      return;
    }
    if (isTest || kIsWeb || Platform.environment['FLUTTER_TEST'] == 'true') {
      return;
    }
    if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) {
      return;
    }
    try {
      DeskLinkOutgoingSessionTracker.instance.clearAll();
    } catch (_) {}
    try {
      await rustDeskWinManager.closeAllSubWindows();
    } catch (_) {}
  }

  Future<bool> _syncAccountHostAccessKeyIfNeeded() async {
    final session = _session;
    final key = session?.deviceAccessKey.trim() ?? '';
    if (!_bridge.isWindows) {
      return false;
    }
    if (_localPeerId.isNotEmpty && !isCurrentDeviceBound) {
      if (_bridge
          .getLocalOption(kDeskLinkAccountAccessKeyFpKey)
          .trim()
          .isNotEmpty) {
        await _revokeLocalAccountAccessKeyOnUnbindIfNeeded(_localPeerId);
      }
      return false;
    }
    if (session == null || !isCurrentDeviceBound || key.isEmpty) {
      return false;
    }
    final Object bridge = _bridge;
    if (bridge is! DeskLinkHostPasswordBridge) {
      return false;
    }
    final DeskLinkHostPasswordBridge hostBridge = bridge;

    try {
      var changed = false;
      final approveMode =
          (await hostBridge.getOption(kOptionApproveMode)).trim();
      if (approveMode == 'click') {
        await hostBridge.setOption(kOptionApproveMode, '');
        changed = true;
      }
      final verificationMethod =
          (await hostBridge.getOption(kOptionVerificationMethod)).trim();
      if (verificationMethod == kUseTemporaryPassword) {
        await hostBridge.setOption(
          kOptionVerificationMethod,
          kUseBothPasswords,
        );
        changed = true;
      }

      final currentFp = computeAccountAccessKeyFingerprint(
        userId: session.user.id,
        accessKey: key,
      );
      final storedFp =
          _bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey).trim();
      final passwordSet = await hostBridge.isPermanentPasswordSet();
      if (storedFp != currentFp || !passwordSet) {
        final applied = await hostBridge.setPermanentPassword(key);
        if (!applied) {
          return false;
        }
        await _bridge.setLocalOption(kDeskLinkAccountAccessKeyFpKey, currentFp);
        return true;
      }
      return changed;
    } catch (_) {
      return false;
    }
  }

  Future<void> _revokeLocalAccountAccessKeyOnUnbindIfNeeded(
    String targetPeerId,
  ) async {
    if (!_bridge.isWindows) {
      return;
    }
    final storedFp =
        _bridge.getLocalOption(kDeskLinkAccountAccessKeyFpKey).trim();
    if (storedFp.isEmpty) {
      return;
    }
    if (targetPeerId.isNotEmpty && _localPeerId != targetPeerId) {
      return;
    }
    final Object bridge = _bridge;
    if (bridge is DeskLinkHostPasswordBridge) {
      bool cleared = false;
      try {
        cleared = await bridge.setPermanentPassword('');
      } catch (_) {
        cleared = false;
      }
      if (!cleared) {
        return;
      }
    }
    await _bridge.setLocalOption(kDeskLinkAccountAccessKeyFpKey, '');
  }

  bool _isCurrentDeviceSession(int gen, String token) =>
      !_disposed && gen == _sessionGeneration && accessToken == token;

  DeskLinkDeviceInfo _reuseWallpaper(
    DeskLinkDeviceInfo device,
    Iterable<DeskLinkDeviceInfo> previous,
  ) {
    if (device.hasWallpaper || device.wallpaperRevision.isEmpty) return device;
    for (final old in previous) {
      if (old.peerId == device.peerId &&
          old.wallpaperRevision == device.wallpaperRevision &&
          old.hasWallpaper) {
        return device.copyWith(wallpaperB64: old.wallpaperB64);
      }
    }
    return device;
  }

  void _applyDeviceList(List<DeskLinkDeviceInfo> devices, int gen, String token) {
    final previous = {for (final device in _devices) device.peerId: device};
    final next = <DeskLinkDeviceInfo>[];
    final missing = <DeskLinkDeviceInfo>[];
    for (final device in devices) {
      final old = previous[device.peerId];
      final merged = old == null ? device : _reuseWallpaper(device, [old]);
      next.add(merged);
      if (merged.wallpaperRevision.isNotEmpty && !merged.hasWallpaper) {
        missing.add(merged);
      }
    }
    if (!listEquals(_devices, next)) {
      _devices = List<DeskLinkDeviceInfo>.unmodifiable(next);
    }
    if (missing.isNotEmpty) unawaited(_loadWallpapers(missing, gen, token));
  }

  Future<void> _loadWallpapers(
    List<DeskLinkDeviceInfo> missing,
    int gen,
    String token,
  ) async {
    // Keep thumbnails outside the login and device-list critical path.
    for (var start = 0; start < missing.length; start += 8) {
      if (!_isCurrentDeviceSession(gen, token)) return;
      final revisions = {
        for (final d in missing.skip(start).take(8)) d.peerId: d.wallpaperRevision,
      };
      try {
        final images = await _client.fetchWallpapers(token, revisions);
        if (!_isCurrentDeviceSession(gen, token)) return;
        if (images.isEmpty) continue;
        final next = _devices.map((d) {
          final image = images[d.peerId];
          if (image == null || revisions[d.peerId] != d.wallpaperRevision) {
            return d;
          }
          return d.copyWith(wallpaperB64: image);
        }).toList(growable: false);
        if (!listEquals(_devices, next)) {
          _devices = List<DeskLinkDeviceInfo>.unmodifiable(next);
          _notifySafe();
        }
      } on DeskLinkApiException catch (error) {
        if (!_isCurrentDeviceSession(gen, token)) return;
        if (error.isUnauthorized || error.isForbidden) {
          await _handleSessionRevoked(error.message);
        }
        // A later refresh can re-request missing thumbnails.
        return;
      }
    }
  }

  void _upsertDevice(DeskLinkDeviceInfo device) {
    final targetId = normalizePeerId(device.peerId);
    final updated = <DeskLinkDeviceInfo>[];
    var replaced = false;
    for (final item in _devices) {
      if (normalizePeerId(item.peerId) == targetId) {
        updated.add(device);
        replaced = true;
      } else {
        updated.add(item);
      }
    }
    if (!replaced) {
      updated.add(device);
    }
    _devices = List<DeskLinkDeviceInfo>.unmodifiable(updated);
  }

  void _syncHeartbeatTimer() {
    if (_disposed) return;
    if (_bridge.isWindows && isAuthenticated && isCurrentDeviceBound) {
      _heartbeatTimer ??= Timer.periodic(
        _heartbeatInterval,
        (_) => unawaited(sendHeartbeatNow()),
      );
    } else {
      _heartbeatTimer?.cancel();
      _heartbeatTimer = null;
    }
  }

  void _notifySafe() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    if (_ownsClient) {
      _accountClient?.close();
    }
    super.dispose();
  }
}
