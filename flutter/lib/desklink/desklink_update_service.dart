import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' show isTest, version;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'desklink_auth_config.dart';
import 'desklink_build_config.dart';
import 'desklink_github_update.dart';
import 'desklink_outgoing_session_tracker.dart';
import 'desklink_sha256.dart';
import 'desklink_tailscale.dart';
import 'desklink_windows_package.dart';

const kDeskLinkFallbackVersion =
    String.fromEnvironment('DESKLINK_BUILD_VERSION', defaultValue: '1.6.3');
const String kOptionDeskLinkUpdateSkippedVersion =
    'desklink-update-skipped-version';
const String kDeskLinkUpdateToVerifiedKey = 'desklink-update-to-verified';
const String kDeskLinkUpdateToVerifiedResEvent =
    'desklink-update-to-verified-res';

typedef DeskLinkRegisterEventHandler = bool Function(
  String eventName,
  String handlerName,
  Future<void> Function(Map<String, dynamic> evt) handler, {
  bool replace,
});
typedef DeskLinkUnregisterEventHandler = void Function(
  String eventName,
  String handlerName,
);

class _RestartDownloadFromZero implements Exception {
  const _RestartDownloadFromZero();
}

class _InterruptedDownload extends DeskLinkAuthConfigException {
  const _InterruptedDownload() : super('更新包下载中断，已重试 3 次，可再次点击续传');
}

/// Lifecycle phase of [DeskLinkUpdateService].
enum DeskLinkUpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  readyToInstall,
  installing,
  needsUnknownSourcesPermission,
  error,
}

/// Result status returned by a platform update installer implementation.
enum DeskLinkInstallStatus {
  launched,
  needsUnknownSourcesPermission,
  uacCancelled,
  failed,
}

class DeskLinkInstallOutcome {
  final DeskLinkInstallStatus status;
  final String? message;
  final int? nativeCode;

  const DeskLinkInstallOutcome(
    this.status, {
    this.message,
    this.nativeCode,
  });
}

/// Release metadata returned by `GET /api/v1/updates/latest`.
class DeskLinkReleaseInfo {
  final String platform;
  final String arch;
  final String channel;
  final String version;
  final int buildNumber;
  final String downloadUrl;
  final String sha256;
  final int fileSize;
  final String releaseNotes;
  final bool mandatory;
  final String minSupportedVersion;
  final int publishedAt;

  const DeskLinkReleaseInfo({
    required this.platform,
    required this.arch,
    required this.channel,
    required this.version,
    required this.buildNumber,
    required this.downloadUrl,
    required this.sha256,
    required this.fileSize,
    required this.releaseNotes,
    required this.mandatory,
    required this.minSupportedVersion,
    required this.publishedAt,
  });

  String get versionKey =>
      buildNumber > 0 ? '${version.trim()}+$buildNumber' : version.trim();

  factory DeskLinkReleaseInfo.fromJson(Map<String, dynamic> json) {
    final version = _readString(json['version']);
    final downloadUrl = _readString(json['download_url']);
    final sha256 = _readString(json['sha256']).toLowerCase();
    if (version.isEmpty) {
      throw const FormatException('更新响应缺少有效的版本号');
    }
    if (downloadUrl.isEmpty) {
      throw const FormatException('更新响应缺少有效的下载地址');
    }
    if (!deskLinkIsValidSha256Hex(sha256)) {
      throw const FormatException('更新响应缺少有效的 SHA-256 校验值');
    }

    return DeskLinkReleaseInfo(
      platform: _readString(json['platform']),
      arch: _readString(json['arch']),
      channel: _readString(json['channel'], fallback: 'stable'),
      version: version,
      buildNumber: _readInt(json['build_number']),
      downloadUrl: downloadUrl,
      sha256: sha256,
      fileSize: _readInt(json['file_size']),
      releaseNotes: _readRawString(json['release_notes']),
      mandatory: _readBool(json['mandatory']),
      minSupportedVersion: _readString(json['min_supported_version']),
      publishedAt: _readInt(json['published_at']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'platform': platform,
        'arch': arch,
        'channel': channel,
        'version': version,
        'build_number': buildNumber,
        'download_url': downloadUrl,
        'sha256': sha256,
        'file_size': fileSize,
        'release_notes': releaseNotes,
        'mandatory': mandatory,
        'min_supported_version': minSupportedVersion,
        'published_at': publishedAt,
      };
}

/// Top-level JSON envelope returned by `GET /api/v1/updates/latest`.
class DeskLinkUpdateCheckResponse {
  final bool hasUpdate;
  final String currentVersion;
  final int currentBuild;
  final DeskLinkReleaseInfo? latest;

  const DeskLinkUpdateCheckResponse({
    required this.hasUpdate,
    required this.currentVersion,
    required this.currentBuild,
    required this.latest,
  });

  factory DeskLinkUpdateCheckResponse.fromJson(Map<String, dynamic> json) {
    final rawLatest = json['latest'];
    DeskLinkReleaseInfo? parsedLatest;
    if (rawLatest is Map) {
      parsedLatest =
          DeskLinkReleaseInfo.fromJson(Map<String, dynamic>.from(rawLatest));
    }
    return DeskLinkUpdateCheckResponse(
      hasUpdate: _readBool(json['has_update']),
      currentVersion: _readString(json['current_version']),
      currentBuild: _readInt(json['current_build']),
      latest: parsedLatest,
    );
  }
}

/// Immutable state snapshot exposed by [DeskLinkUpdateService].
class DeskLinkUpdateSnapshot {
  final DeskLinkUpdatePhase phase;
  final String currentVersion;
  final int currentBuild;
  final DeskLinkReleaseInfo? availableRelease;
  final int downloadedBytes;
  final int totalBytes;
  final double? progress;
  final double speedBytesPerSec;
  final int? etaSeconds;
  final String? localFilePath;
  final String? errorMessage;
  final String? statusMessage;
  final String? skippedVersion;
  final bool isInstalledWindows;
  final DateTime? lastCheckedAt;

  const DeskLinkUpdateSnapshot({
    this.phase = DeskLinkUpdatePhase.idle,
    this.currentVersion = kDeskLinkFallbackVersion,
    this.currentBuild = 0,
    this.availableRelease,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.progress,
    this.speedBytesPerSec = 0.0,
    this.etaSeconds,
    this.localFilePath,
    this.errorMessage,
    this.statusMessage,
    this.skippedVersion,
    this.isInstalledWindows = false,
    this.lastCheckedAt,
  });

  bool get hasUpdate => availableRelease != null;

  bool get isVersionSkipped {
    final release = availableRelease;
    if (release == null || release.mandatory) return false;
    final skipped = skippedVersion?.trim() ?? '';
    if (skipped.isEmpty) return false;
    return skipped == release.version.trim() || skipped == release.versionKey;
  }

  bool get isActiveTransferOrInstall =>
      phase == DeskLinkUpdatePhase.downloading ||
      phase == DeskLinkUpdatePhase.verifying ||
      phase == DeskLinkUpdatePhase.readyToInstall ||
      phase == DeskLinkUpdatePhase.installing ||
      phase == DeskLinkUpdatePhase.needsUnknownSourcesPermission;

  bool get shouldShowBanner =>
      hasUpdate && (!isVersionSkipped || isActiveTransferOrInstall);

  bool get isBusy =>
      phase == DeskLinkUpdatePhase.checking ||
      phase == DeskLinkUpdatePhase.downloading ||
      phase == DeskLinkUpdatePhase.verifying ||
      phase == DeskLinkUpdatePhase.installing;

  String get currentVersionLabel {
    final cleaned = _stripLeadingV(currentVersion);
    return cleaned.isEmpty ? 'v$kDeskLinkFallbackVersion' : 'v$cleaned';
  }

  DeskLinkUpdateSnapshot copyWith({
    DeskLinkUpdatePhase? phase,
    String? currentVersion,
    int? currentBuild,
    DeskLinkReleaseInfo? availableRelease,
    bool clearAvailableRelease = false,
    int? downloadedBytes,
    int? totalBytes,
    double? progress,
    bool clearProgress = false,
    double? speedBytesPerSec,
    int? etaSeconds,
    bool clearEta = false,
    String? localFilePath,
    bool clearLocalFilePath = false,
    String? errorMessage,
    bool clearErrorMessage = false,
    String? statusMessage,
    bool clearStatusMessage = false,
    String? skippedVersion,
    bool clearSkippedVersion = false,
    bool? isInstalledWindows,
    DateTime? lastCheckedAt,
  }) {
    return DeskLinkUpdateSnapshot(
      phase: phase ?? this.phase,
      currentVersion: currentVersion ?? this.currentVersion,
      currentBuild: currentBuild ?? this.currentBuild,
      availableRelease: clearAvailableRelease
          ? null
          : (availableRelease ?? this.availableRelease),
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      progress: clearProgress ? null : (progress ?? this.progress),
      speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
      etaSeconds: clearEta ? null : (etaSeconds ?? this.etaSeconds),
      localFilePath:
          clearLocalFilePath ? null : (localFilePath ?? this.localFilePath),
      errorMessage:
          clearErrorMessage ? null : (errorMessage ?? this.errorMessage),
      statusMessage:
          clearStatusMessage ? null : (statusMessage ?? this.statusMessage),
      skippedVersion:
          clearSkippedVersion ? null : (skippedVersion ?? this.skippedVersion),
      isInstalledWindows: isInstalledWindows ?? this.isInstalledWindows,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
    );
  }
}

/// Compares semantic versions (`aVer`, `aBuild`) against (`bVer`, `bBuild`).
///
/// Returns `< 0` when `a < b`, `0` when equal, `> 0` when `a > b`.
int compareDeskLinkVersions(
  String aVer,
  int aBuild,
  String bVer,
  int bBuild,
) {
  final parsedA = _ParsedVersion.parse(aVer);
  final parsedB = _ParsedVersion.parse(bVer);

  final maxLen = parsedA.numbers.length > parsedB.numbers.length
      ? parsedA.numbers.length
      : parsedB.numbers.length;
  for (var i = 0; i < maxLen; i++) {
    final segA = i < parsedA.numbers.length ? parsedA.numbers[i] : 0;
    final segB = i < parsedB.numbers.length ? parsedB.numbers[i] : 0;
    if (segA != segB) return segA.compareTo(segB);
  }

  final preCmp =
      _comparePrerelease(parsedA.prerelease, parsedB.prerelease);
  if (preCmp != 0) return preCmp;

  return aBuild.compareTo(bBuild);
}

int _comparePrerelease(List<String> a, List<String> b) {
  if (a.isEmpty && b.isEmpty) return 0;
  if (a.isEmpty) return 1;
  if (b.isEmpty) return -1;
  final minLen = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < minLen; i++) {
    final sa = a[i];
    final sb = b[i];
    final na = int.tryParse(sa);
    final nb = int.tryParse(sb);
    if (na != null && nb != null) {
      if (na != nb) return na.compareTo(nb);
    } else if (na != null) {
      return -1;
    } else if (nb != null) {
      return 1;
    } else {
      final cmp = sa.compareTo(sb);
      if (cmp != 0) return cmp;
    }
  }
  return a.length.compareTo(b.length);
}

class _ParsedVersion {
  final List<int> numbers;
  final List<String> prerelease;

  const _ParsedVersion(this.numbers, this.prerelease);

  factory _ParsedVersion.parse(String raw) {
    var s = _stripLeadingV(raw);
    final plusIdx = s.indexOf('+');
    if (plusIdx >= 0) {
      s = s.substring(0, plusIdx);
    }
    String mainPart = s;
    List<String> pre = const <String>[];
    final dashIdx = s.indexOf('-');
    if (dashIdx >= 0) {
      mainPart = s.substring(0, dashIdx);
      final preRaw = s.substring(dashIdx + 1).trim();
      if (preRaw.isNotEmpty) {
        pre = preRaw.split('.');
      }
    }
    final numbers = mainPart
        .split('.')
        .where((part) => part.trim().isNotEmpty)
        .map((part) {
          final match = RegExp(r'^\d+').firstMatch(part.trim());
          return match == null ? 0 : (int.tryParse(match.group(0)!) ?? 0);
        })
        .toList(growable: false);
    return _ParsedVersion(
      numbers.isEmpty ? const <int>[0] : numbers,
      pre,
    );
  }
}

/// Platform installer abstraction for Windows UAC/portable launch and Android
/// unknown-sources permission + `FileProvider` APK install.
abstract class DeskLinkUpdateInstaller {
  Future<bool> isInstalledWindows();

  Future<DeskLinkInstallOutcome> installWindows(
    String filePath, {
    required bool isInstalled,
    String? expectedSha256,
    int? expectedSize,
  });

  Future<bool> canRequestAndroidPackageInstalls();

  Future<bool> openAndroidUnknownSourcesSettings();

  Future<DeskLinkInstallOutcome> installAndroidApk(String filePath);

  Future<bool> openFolderAndSelectFile(String filePath);
}

typedef _ShellExecuteWNative = IntPtr Function(
  IntPtr hwnd,
  Pointer<Utf16> lpOperation,
  Pointer<Utf16> lpFile,
  Pointer<Utf16> lpParameters,
  Pointer<Utf16> lpDirectory,
  Int32 nShowCmd,
);
typedef _ShellExecuteWDart = int Function(
  int hwnd,
  Pointer<Utf16> lpOperation,
  Pointer<Utf16> lpFile,
  Pointer<Utf16> lpParameters,
  Pointer<Utf16> lpDirectory,
  int nShowCmd,
);
typedef _GetLastErrorNative = Uint32 Function();
typedef _GetLastErrorDart = int Function();

/// Default production [DeskLinkUpdateInstaller] using `shell32.dll` `ShellExecuteW`
/// on Windows and [kDeskLinkNetworkChannel] on Android.
class DeskLinkPlatformUpdateInstaller implements DeskLinkUpdateInstaller {
  static const int _swShownormal = 1;
  static const int _seErrAccessDenied = 5;
  static const int _errorCancelled = 1223;

  final MethodChannel _networkChannel;
  final String? _resolvedExecutableOverride;
  final Map<String, String>? _environmentOverride;
  final bool Function(String path)? _fileExistsOverride;
  final bool Function()? _isInstalledBridgeOverride;
  final Future<void> Function(String key, String value)? _setCommonOverride;
  final DeskLinkRegisterEventHandler? _registerEventHandlerOverride;
  final DeskLinkUnregisterEventHandler? _unregisterEventHandlerOverride;
  final Duration _verifiedUpdateTimeout;

  DynamicLibrary? _shell32;
  DynamicLibrary? _kernel32;
  _ShellExecuteWDart? _shellExecuteW;
  _GetLastErrorDart? _getLastError;

  DeskLinkPlatformUpdateInstaller({
    MethodChannel networkChannel = kDeskLinkNetworkChannel,
    String? resolvedExecutableOverride,
    Map<String, String>? environmentOverride,
    bool Function(String path)? fileExistsOverride,
    bool Function()? isInstalledBridgeOverride,
    Future<void> Function(String key, String value)? setCommonOverride,
    DeskLinkRegisterEventHandler? registerEventHandlerOverride,
    DeskLinkUnregisterEventHandler? unregisterEventHandlerOverride,
    Duration verifiedUpdateTimeout = const Duration(seconds: 120),
  })  : _networkChannel = networkChannel,
        _resolvedExecutableOverride = resolvedExecutableOverride,
        _environmentOverride = environmentOverride,
        _fileExistsOverride = fileExistsOverride,
        _isInstalledBridgeOverride = isInstalledBridgeOverride,
        _setCommonOverride = setCommonOverride,
        _registerEventHandlerOverride = registerEventHandlerOverride,
        _unregisterEventHandlerOverride = unregisterEventHandlerOverride,
        _verifiedUpdateTimeout = verifiedUpdateTimeout;

  /// Checks this edition's executable under Program Files, optional
  /// `bind.mainIsInstalled()` bridge, and the running executable's path to
  /// distinguish an installed build (including custom directories) from portable mode.
  static bool detectInstalledWindows({
    String? resolvedExecutable,
    Map<String, String>? environment,
    bool Function(String path)? fileExists,
    bool Function()? isInstalledBridge,
  }) {
    final env = environment ?? Platform.environment;
    final exists = fileExists ?? ((path) => File(path).existsSync());
    final exe = (resolvedExecutable ?? Platform.resolvedExecutable).trim();
    const appName = DeskLinkBuildConfig.appName;
    const exeName = '$appName.exe';

    final programFileRoots = <String>[
      if ((env['ProgramFiles'] ?? '').trim().isNotEmpty)
        env['ProgramFiles']!.trim(),
      if ((env['PROGRAMFILES'] ?? '').trim().isNotEmpty)
        env['PROGRAMFILES']!.trim(),
      if ((env['ProgramW6432'] ?? '').trim().isNotEmpty)
        env['ProgramW6432']!.trim(),
      if ((env['ProgramFiles(x86)'] ?? '').trim().isNotEmpty)
        env['ProgramFiles(x86)']!.trim(),
    ];
    if (programFileRoots.isEmpty) {
      programFileRoots.add(r'C:\Program Files');
    }

    String normWin(String input) =>
        input.replaceAll('/', '\\').replaceAll(RegExp(r'\\+$'), '').toLowerCase();

    final normalizedRoots = programFileRoots.map(normWin).toSet();
    final exeNorm = normWin(exe);
    final exeDirNorm = exe.isEmpty ? '' : normWin(p.windows.dirname(exe));

    final isRunningFromProgramFiles = exeDirNorm.isNotEmpty &&
        normalizedRoots.any(
          (root) => exeDirNorm == root || exeDirNorm.startsWith('$root\\'),
        );

    if (isRunningFromProgramFiles) {
      final dir = p.windows.dirname(exe);
      final siblingExe = p.windows.join(dir, exeName);
      final parentDir = p.windows.dirname(dir);
      final parentExe = p.windows.join(parentDir, exeName);
      if (exists(siblingExe) || exists(parentExe)) {
        return true;
      }
    }

    // Running a portable DeskLink.exe outside Program Files stays portable even
    // if an installed copy also exists on the same machine, while honoring
    // bind.mainIsInstalled() for custom install directories.
    final isExternalPortableExe = p.windows.basename(exeNorm) == exeName.toLowerCase() &&
        !isRunningFromProgramFiles;
    if (isExternalPortableExe) {
      if (isInstalledBridge != null &&
          !exeNorm.contains('portable') &&
          !exists(p.windows.join(p.windows.dirname(exe), 'portable'))) {
        try {
          if (isInstalledBridge()) {
            return true;
          }
        } catch (_) {}
      }
      return false;
    }

    if (isInstalledBridge != null) {
      try {
        if (isInstalledBridge()) {
          return true;
        }
      } catch (_) {}
    }

    for (final root in programFileRoots) {
      final installedExe = p.windows.join(root, appName, exeName);
      if (exists(installedExe)) {
        return true;
      }
    }
    return false;
  }

  void _ensureWindowsShellLoaded() {
    _shell32 ??= DynamicLibrary.open('shell32.dll');
    _kernel32 ??= DynamicLibrary.open('kernel32.dll');
    _shellExecuteW ??=
        _shell32!.lookupFunction<_ShellExecuteWNative, _ShellExecuteWDart>(
      'ShellExecuteW',
    );
    _getLastError ??=
        _kernel32!.lookupFunction<_GetLastErrorNative, _GetLastErrorDart>(
      'GetLastError',
    );
  }

  @override
  Future<bool> isInstalledWindows() async {
    if (!Platform.isWindows) return false;
    return detectInstalledWindows(
      resolvedExecutable: _resolvedExecutableOverride,
      environment: _environmentOverride,
      fileExists: _fileExistsOverride,
      isInstalledBridge: _isInstalledBridgeOverride ??
          (isTest ? null : () => bind.mainIsInstalled()),
    );
  }

  Future<DeskLinkInstallOutcome> _installWindowsViaVerifiedBridge(
    String filePath, {
    String? expectedSha256,
    int? expectedSize,
  }) async {
    final sha = (expectedSha256 ?? '').trim().toLowerCase();
    if (!deskLinkIsValidSha256Hex(sha)) {
      return const DeskLinkInstallOutcome(
        DeskLinkInstallStatus.failed,
        message: '缺少有效的安装包校验信息，请重新下载',
      );
    }
    var size = expectedSize ?? 0;
    if (size <= 0) {
      try {
        size = await File(filePath).length();
      } catch (_) {
        size = 0;
      }
    }
    if (size <= 0) {
      return const DeskLinkInstallOutcome(
        DeskLinkInstallStatus.failed,
        message: '无法确认安装包大小，请重新下载',
      );
    }

    final registerHandler =
        _registerEventHandlerOverride ?? platformFFI.registerEventHandler;
    final unregisterHandler =
        _unregisterEventHandlerOverride ?? platformFFI.unregisterEventHandler;
    final setCommon = _setCommonOverride ??
        (String key, String value) =>
            bind.mainSetCommon(key: key, value: value);

    final winPath = filePath.replaceAll('/', '\\');
    final handlerName =
        'desklink-update-${DateTime.now().microsecondsSinceEpoch}';
    final completer = Completer<Map<String, dynamic>>();

    registerHandler(
      kDeskLinkUpdateToVerifiedResEvent,
      handlerName,
      (Map<String, dynamic> evt) async {
        if (!completer.isCompleted) {
          completer.complete(evt);
        }
      },
      replace: true,
    );
    try {
      await setCommon(
        kDeskLinkUpdateToVerifiedKey,
        jsonEncode(<String, dynamic>{
          'path': winPath,
          'sha256': sha,
          'size': size,
        }),
      );
      final evt = await completer.future.timeout(_verifiedUpdateTimeout);
      if (evt['success'] == true) {
        return const DeskLinkInstallOutcome(DeskLinkInstallStatus.launched);
      }
      if (evt['cancelled'] == true) {
        return const DeskLinkInstallOutcome(
          DeskLinkInstallStatus.uacCancelled,
          message: '已取消管理员权限授权，可点击“立即安装”重试或打开所在目录手动安装',
        );
      }
      final err = (evt['error']?.toString() ?? '').trim();
      return DeskLinkInstallOutcome(
        DeskLinkInstallStatus.failed,
        message: err.isEmpty ? '启动更新程序失败，请打开所在目录手动安装' : '启动更新程序失败：$err',
      );
    } on TimeoutException {
      return const DeskLinkInstallOutcome(
        DeskLinkInstallStatus.failed,
        message: '等待系统安装确认超时，请点击“立即安装”重试或打开所在目录手动安装',
      );
    } catch (e) {
      return DeskLinkInstallOutcome(
        DeskLinkInstallStatus.failed,
        message: '启动更新程序失败：$e',
      );
    } finally {
      unregisterHandler(kDeskLinkUpdateToVerifiedResEvent, handlerName);
    }
  }

  @override
  Future<DeskLinkInstallOutcome> installWindows(
    String filePath, {
    required bool isInstalled,
    String? expectedSha256,
    int? expectedSize,
  }) async {
    if (!Platform.isWindows && _setCommonOverride == null) {
      return const DeskLinkInstallOutcome(
        DeskLinkInstallStatus.failed,
        message: '当前平台不支持 Windows 安装程序',
      );
    }
    if (isInstalled) {
      return _installWindowsViaVerifiedBridge(
        filePath,
        expectedSha256: expectedSha256,
        expectedSize: expectedSize,
      );
    }
    try {
      _ensureWindowsShellLoaded();
      final winPath = filePath.replaceAll('/', '\\');
      final parentDir = p.windows.dirname(winPath);
      const operation = 'open';
      final params = winPath.toLowerCase().endsWith('-setup.exe')
          ? '--install'
          : null;

      return using((arena) {
        final opPtr = operation.toNativeUtf16(allocator: arena);
        final filePtr = winPath.toNativeUtf16(allocator: arena);
        final paramPtr = params == null
            ? nullptr.cast<Utf16>()
            : params.toNativeUtf16(allocator: arena);
        final dirPtr = parentDir.isEmpty
            ? nullptr.cast<Utf16>()
            : parentDir.toNativeUtf16(allocator: arena);

        final ret = _shellExecuteW!(
          0,
          opPtr,
          filePtr,
          paramPtr,
          dirPtr,
          _swShownormal,
        );
        if (ret > 32) {
          return DeskLinkInstallOutcome(
            DeskLinkInstallStatus.launched,
            nativeCode: ret,
          );
        }
        final lastError = _getLastError?.call() ?? 0;
        if (isInstalled &&
            (ret == _seErrAccessDenied || lastError == _errorCancelled)) {
          return DeskLinkInstallOutcome(
            DeskLinkInstallStatus.uacCancelled,
            nativeCode: ret,
            message: '已取消管理员权限授权，可点击“立即安装”重试或打开所在目录手动安装',
          );
        }
        return DeskLinkInstallOutcome(
          DeskLinkInstallStatus.failed,
          nativeCode: ret,
          message: '无法启动安装程序 (错误码 $ret)',
        );
      });
    } catch (e) {
      return DeskLinkInstallOutcome(
        DeskLinkInstallStatus.failed,
        message: '启动安装程序失败：$e',
      );
    }
  }

  @override
  Future<bool> canRequestAndroidPackageInstalls() async {
    if (!Platform.isAndroid) return false;
    try {
      final allowed = await _networkChannel
          .invokeMethod<bool>('canRequestPackageInstalls');
      return allowed ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> openAndroidUnknownSourcesSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      final opened = await _networkChannel
          .invokeMethod<bool>('openUnknownSourcesSettings');
      return opened ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<DeskLinkInstallOutcome> installAndroidApk(String filePath) async {
    if (!Platform.isAndroid) {
      return const DeskLinkInstallOutcome(
        DeskLinkInstallStatus.failed,
        message: '当前平台不支持 APK 安装',
      );
    }
    try {
      final started = await _networkChannel.invokeMethod<bool>(
        'installApk',
        <String, dynamic>{'path': filePath},
      );
      if (started == true) {
        return const DeskLinkInstallOutcome(DeskLinkInstallStatus.launched);
      }
      return const DeskLinkInstallOutcome(
        DeskLinkInstallStatus.failed,
        message: '无法拉起系统安装界面，请检查安装包是否有效',
      );
    } catch (e) {
      return DeskLinkInstallOutcome(
        DeskLinkInstallStatus.failed,
        message: '启动系统安装界面失败：$e',
      );
    }
  }

  @override
  Future<bool> openFolderAndSelectFile(String filePath) async {
    if (!Platform.isWindows) return false;
    try {
      final winPath = filePath.replaceAll('/', '\\');
      if (File(winPath).existsSync()) {
        await Process.start(
          'explorer.exe',
          <String>['/select,$winPath'],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
      final parentDir = Directory(p.windows.dirname(winPath));
      if (parentDir.existsSync()) {
        await Process.start(
          'explorer.exe',
          <String>[parentDir.path],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }
}

/// Manages version checks, TLS-enforced streaming downloads with SHA-256
/// verification, cached artifact reuse, skipped-version persistence, and
/// Windows/Android installation handoff.
class DeskLinkUpdateService extends ChangeNotifier {
  static const int _maxRedirects = 5;

  static DeskLinkUpdateService? _instance;

  static DeskLinkUpdateService get instance {
    _instance ??= DeskLinkUpdateService();
    return _instance!;
  }

  @visibleForTesting
  static void resetInstanceForTesting([DeskLinkUpdateService? replacement]) {
    if (!identical(_instance, replacement)) {
      _instance?.dispose();
    }
    _instance = replacement;
  }

  final DeskLinkAuthConfig? _configOverride;
  bool get _usesGithub =>
      !DeskLinkBuildConfig.isOfficial &&
      (_configOverride?.baseUri.toString() ?? DeskLinkBuildConfig.updateBaseUrl) ==
          DeskLinkGithubUpdate.repository;
  bool get enabled => _configOverride != null ||
      DeskLinkBuildConfig.updateBaseUrl.trim().isNotEmpty;
  final DeskLinkUpdateInstaller _installer;
  final HttpClient Function()? _httpClientFactory;
  final Future<Directory> Function()? _updatesDirectoryProvider;
  final Future<({String version, int buildNumber})> Function()?
      _packageInfoLoader;
  final String? _platformOverride;
  final String? _archOverride;
  final String _channel;
  final String Function()? _readSkippedVersion;
  final Future<void> Function(String value)? _writeSkippedVersion;
  final DateTime Function() _now;
  final Duration _autoCheckInitialDelay;
  final Duration _autoCheckInterval;
  final Duration _progressNotifyInterval;
  final Future<void> Function()? _closeSubWindowsBeforeUpdate;

  DeskLinkUpdateSnapshot _snapshot = const DeskLinkUpdateSnapshot();
  DeskLinkUpdateSnapshot get snapshot => _snapshot;

  Future<DeskLinkUpdateSnapshot>? _inFlightCheck;
  Completer<DeskLinkUpdateSnapshot>? _activeDownloadCompleter;
  Completer<void>? _activeStreamCompleter;
  StreamSubscription<List<int>>? _activeDownloadSub;
  HttpClient? _activeDownloadClient;
  IOSink? _activeDownloadSink;
  bool _downloadCancelRequested = false;

  Timer? _autoCheckInitialTimer;
  Timer? _autoCheckPeriodicTimer;
  bool _autoCheckStarted = false;
  bool _disposed = false;

  DeskLinkUpdateService({
    DeskLinkAuthConfig? config,
    DeskLinkUpdateInstaller? installer,
    HttpClient Function()? httpClientFactory,
    Future<Directory> Function()? updatesDirectoryProvider,
    Future<({String version, int buildNumber})> Function()? packageInfoLoader,
    String? platformOverride,
    String? archOverride,
    String channel = DeskLinkBuildConfig.updateChannel,
    String Function()? readSkippedVersion,
    Future<void> Function(String value)? writeSkippedVersion,
    DateTime Function()? now,
    Duration autoCheckInitialDelay = const Duration(seconds: 4),
    Duration autoCheckInterval = const Duration(hours: 6),
    Duration progressNotifyInterval = const Duration(milliseconds: 150),
    Future<void> Function()? closeSubWindowsBeforeUpdate,
  })  : _configOverride = config,
        _installer = installer ?? DeskLinkPlatformUpdateInstaller(),
        _httpClientFactory = httpClientFactory,
        _updatesDirectoryProvider = updatesDirectoryProvider,
        _packageInfoLoader = packageInfoLoader,
        _platformOverride = platformOverride,
        _archOverride = archOverride,
        _channel = channel.trim().isEmpty
            ? DeskLinkBuildConfig.updateChannel
            : channel.trim(),
        _readSkippedVersion = readSkippedVersion,
        _writeSkippedVersion = writeSkippedVersion,
        _now = now ?? DateTime.now,
        _autoCheckInitialDelay = autoCheckInitialDelay,
        _autoCheckInterval = autoCheckInterval,
        _progressNotifyInterval = progressNotifyInterval,
        _closeSubWindowsBeforeUpdate = closeSubWindowsBeforeUpdate;

  String get effectivePlatform {
    final override = _platformOverride?.trim().toLowerCase() ?? '';
    if (override.isNotEmpty) return override;
    if (Platform.isAndroid) return 'android';
    if (Platform.isWindows) return 'windows';
    return Platform.operatingSystem.toLowerCase();
  }

  String get effectiveArch {
    final override = _archOverride?.trim() ?? '';
    if (override.isNotEmpty) return override;
    final platform = effectivePlatform;
    try {
      final abi = Abi.current();
      if (platform == 'android') {
        if (abi == Abi.androidArm64) return 'arm64-v8a';
        if (abi == Abi.androidArm) return 'armeabi-v7a';
        if (abi == Abi.androidX64) return 'x64';
        return 'arm64-v8a';
      }
      if (abi == Abi.windowsArm64) return 'arm64';
      if (abi == Abi.windowsX64) return 'x64';
    } catch (_) {}
    return platform == 'android' ? 'arm64-v8a' : 'x64';
  }

  /// Validates that [uri] uses `https://` for any non-loopback host.
  static void validateUpdateUri(Uri uri) {
    if (!uri.hasScheme || uri.host.trim().isEmpty) {
      throw DeskLinkAuthConfigException('更新地址格式无效：$uri');
    }
    if (uri.userInfo.isNotEmpty) {
      throw const DeskLinkAuthConfigException('更新地址不能包含用户名或密码');
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https' && scheme != 'http') {
      throw DeskLinkAuthConfigException(
        '更新服务仅支持 https://（本机回环调试允许 http://）：$uri',
      );
    }
    if (scheme == 'http' && !DeskLinkAuthConfig.isLoopbackHost(uri.host)) {
      throw DeskLinkAuthConfigException(
        '非本机更新服务必须使用 https:// 协议：$uri',
      );
    }
  }

  /// Resolves relative `/...` download paths via [DeskLinkAuthConfig.resolveEndpoint]
  /// and enforces [validateUpdateUri].
  static Uri resolveDownloadUri(
    DeskLinkAuthConfig config,
    String rawDownloadUrl,
  ) {
    final trimmed = rawDownloadUrl.trim();
    if (trimmed.isEmpty) {
      throw const DeskLinkAuthConfigException('更新包下载地址不能为空');
    }
    final Uri resolved;
    if (trimmed.startsWith('/')) {
      final rel = Uri.parse(trimmed);
      var endpoint = config.resolveEndpoint(rel.path);
      if (rel.hasQuery) {
        endpoint = endpoint.replace(query: rel.query);
      }
      resolved = endpoint;
    } else {
      final parsed = Uri.tryParse(trimmed);
      if (parsed == null) {
        throw DeskLinkAuthConfigException('更新包下载地址格式无效：$trimmed');
      }
      resolved = parsed;
    }
    validateUpdateUri(resolved);
    return resolved;
  }

  DeskLinkAuthConfig _resolveConfig() =>
      _configOverride ?? DeskLinkAuthConfig.fromEnvironment(
        baseUrl: DeskLinkBuildConfig.updateBaseUrl,
      );

  HttpClient _createHttpClient(DeskLinkAuthConfig config) {
    if (_httpClientFactory != null) {
      return _httpClientFactory!();
    }
    return config.newHttpClient();
  }

  Future<Directory> _resolveUpdatesDirectory() async {
    if (_updatesDirectoryProvider != null) {
      return _updatesDirectoryProvider!();
    }
    final tempDir = await getTemporaryDirectory();
    // Android's FileProvider exposes only cacheDir/updates for each app ID.
    final separateCache = effectivePlatform == 'windows' &&
        !DeskLinkBuildConfig.isOfficial;
    return Directory(p.join(tempDir.path,
        separateCache ? 'community-updates' : 'updates'));
  }

  Future<({String version, int buildNumber})> _resolveCurrentVersion() async {
    if (_packageInfoLoader != null) {
      return _packageInfoLoader!();
    }
    try {
      final info = await PackageInfo.fromPlatform();
      final parsedVer = _splitVersionAndBuild(info.version, info.buildNumber);
      if (parsedVer.version.isNotEmpty) {
        return parsedVer;
      }
    } catch (_) {}
    final fallback = _splitVersionAndBuild(version, '');
    if (_usesGithub && fallback.version.isEmpty) {
      return (
        version: const String.fromEnvironment('DESKLINK_BUILD_VERSION'),
        buildNumber: 0,
      );
    }
    return (
      version: fallback.version.isEmpty ? kDeskLinkFallbackVersion : fallback.version,
      buildNumber: fallback.buildNumber,
    );
  }

  static ({String version, int buildNumber}) _splitVersionAndBuild(
    String rawVersion,
    String rawBuild,
  ) {
    var ver = _stripLeadingV(rawVersion);
    var build = int.tryParse(rawBuild.trim()) ?? 0;
    final plusIdx = ver.indexOf('+');
    if (plusIdx >= 0) {
      final suffix = ver.substring(plusIdx + 1).trim();
      ver = ver.substring(0, plusIdx).trim();
      if (build <= 0) {
        build = int.tryParse(suffix) ?? 0;
      }
    }
    return (version: ver, buildNumber: build);
  }

  String _loadSkippedVersionSync() {
    if (_readSkippedVersion != null) {
      return _readSkippedVersion!().trim();
    }
    if (isTest) return '';
    try {
      return bind
          .getLocalFlutterOption(k: kOptionDeskLinkUpdateSkippedVersion)
          .trim();
    } catch (_) {
      return '';
    }
  }

  Future<void> _persistSkippedVersion(String value) async {
    if (_writeSkippedVersion != null) {
      await _writeSkippedVersion!(value);
      return;
    }
    if (isTest) return;
    try {
      await bind.setLocalFlutterOption(
        k: kOptionDeskLinkUpdateSkippedVersion,
        v: value,
      );
    } catch (_) {}
  }

  /// Starts periodic background checks (`4s` after boot, then every `6h`).
  /// Strictly a no-op during automated widget/unit tests (`isTest == true`).
  void ensureAutoCheckStarted() {
    if (!enabled || !DeskLinkBuildConfig.autoUpdate) return;
    if (isTest || _disposed || _autoCheckStarted) return;
    _autoCheckStarted = true;
    _autoCheckInitialTimer = Timer(_autoCheckInitialDelay, () {
      if (_disposed) return;
      unawaited(checkForUpdates(manual: false));
    });
    _autoCheckPeriodicTimer = Timer.periodic(_autoCheckInterval, (_) {
      if (_disposed) return;
      unawaited(checkForUpdates(manual: false));
    });
  }

  /// Deduplicates concurrent checks against the configured distribution.
  Future<DeskLinkUpdateSnapshot> checkForUpdates({bool manual = false}) {
    if (!enabled) return Future.value(_snapshot);
    if (_snapshot.phase == DeskLinkUpdatePhase.downloading ||
        _snapshot.phase == DeskLinkUpdatePhase.verifying ||
        _snapshot.phase == DeskLinkUpdatePhase.installing) {
      return Future<DeskLinkUpdateSnapshot>.value(_snapshot);
    }
    final existing = _inFlightCheck;
    if (existing != null) return existing;

    final future = _performCheck(manual: manual).whenComplete(() {
      _inFlightCheck = null;
    });
    _inFlightCheck = future;
    return future;
  }

  Future<DeskLinkUpdateSnapshot> _performCheck({required bool manual}) async {
    final current = await _resolveCurrentVersion();
    final skipped = _loadSkippedVersionSync();
    final installedWin = effectivePlatform == 'windows'
        ? await _installer.isInstalledWindows()
        : false;

    final previousRelease = _snapshot.availableRelease;
    final previousPhase = _snapshot.phase;

    _updateSnapshot(
      _snapshot.copyWith(
        phase: DeskLinkUpdatePhase.checking,
        currentVersion: current.version,
        currentBuild: current.buildNumber,
        skippedVersion: skipped,
        isInstalledWindows: installedWin,
        clearErrorMessage: true,
        clearStatusMessage: true,
      ),
    );

    HttpClient? client;
    try {
      final config = _resolveConfig();
      final github = _usesGithub;
      if (github && current.version.isEmpty) {
        throw const FormatException('未能读取当前版本，请重新打开应用后重试');
      }
      final checkUri = github
          ? DeskLinkGithubUpdate.manifestUri
          : config.resolveEndpoint('/api/v1/updates/latest').replace(
              queryParameters: <String, String>{
                'platform': effectivePlatform,
                'arch': effectiveArch,
                'current_version': current.version,
                'current_build': '${current.buildNumber}',
                'channel': _channel,
              },
            );
      validateUpdateUri(checkUri);

      client = _createHttpClient(config);
      final response = await _getWithValidatedRedirects(
        client,
        checkUri,
        timeout: config.requestTimeout,
      );

      final bodyText = github
          ? await _readGithubManifest(response).timeout(config.requestTimeout)
          : await utf8.decodeStream(response.timeout(config.requestTimeout));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw DeskLinkAuthConfigException(
          '检查更新失败 (HTTP ${response.statusCode})',
        );
      }
      final rawJson = jsonDecode(bodyText);
      if (rawJson is! Map) {
        throw const FormatException('更新服务返回了无效的 JSON 数据');
      }
      final data = Map<String, dynamic>.from(rawJson);
      final parsed = DeskLinkUpdateCheckResponse.fromJson(
        github
            ? DeskLinkGithubUpdate.parse(data,
                platform: effectivePlatform, arch: effectiveArch)
            : data,
      );
      final checkedAt = _now();
      final latest = parsed.latest;
      if (latest != null &&
          (latest.platform != effectivePlatform ||
              latest.arch != effectiveArch ||
              latest.channel != _channel)) {
        throw const FormatException('更新包的平台、架构或发布通道与当前应用不匹配');
      }
      // Each GitHub tag identifies a single version, even if the local build
      // number could not be read from the platform.
      final isNewerVersion = latest != null &&
          (!github || effectivePlatform != 'android' ||
              latest.buildNumber > current.buildNumber) &&
          compareDeskLinkVersions(
                latest.version,
                github ? 0 : latest.buildNumber,
                current.version,
                github ? 0 : current.buildNumber,
              ) >
              0;
      var isBelowMinSupported = false;
      if (latest != null && latest.minSupportedVersion.trim().isNotEmpty) {
        final belowMin = compareDeskLinkVersions(
              current.version,
              0,
              latest.minSupportedVersion,
              0,
            ) <
            0;
        final latestSatisfiesMin = compareDeskLinkVersions(
              latest.version,
              0,
              latest.minSupportedVersion,
              0,
            ) >=
            0;
        isBelowMinSupported = belowMin && latestSatisfiesMin;
      }
      final effectiveHasUpdate = latest != null &&
          ((parsed.hasUpdate && isNewerVersion) || isBelowMinSupported);
      final effectiveRelease = latest == null
          ? null
          : (isBelowMinSupported && !latest.mandatory
              ? DeskLinkReleaseInfo(
                  platform: latest.platform,
                  arch: latest.arch,
                  channel: latest.channel,
                  version: latest.version,
                  buildNumber: latest.buildNumber,
                  downloadUrl: latest.downloadUrl,
                  sha256: latest.sha256,
                  fileSize: latest.fileSize,
                  releaseNotes: latest.releaseNotes,
                  mandatory: true,
                  minSupportedVersion: latest.minSupportedVersion,
                  publishedAt: latest.publishedAt,
                )
              : latest);

      if (!effectiveHasUpdate || effectiveRelease == null) {
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.upToDate,
            clearAvailableRelease: true,
            downloadedBytes: 0,
            totalBytes: 0,
            clearProgress: true,
            speedBytesPerSec: 0,
            clearEta: true,
            clearLocalFilePath: true,
            clearErrorMessage: true,
            clearStatusMessage: true,
            lastCheckedAt: checkedAt,
          ),
        );
        return _snapshot;
      }

      // Preserve readyToInstall if the exact same release is already verified.
      final existingPath = _snapshot.localFilePath?.trim() ?? '';
      final sameExistingReady = previousRelease != null &&
          previousRelease.versionKey == effectiveRelease.versionKey &&
          previousRelease.sha256 == effectiveRelease.sha256 &&
          existingPath.isNotEmpty &&
          (previousPhase == DeskLinkUpdatePhase.readyToInstall ||
              previousPhase ==
                  DeskLinkUpdatePhase.needsUnknownSourcesPermission) &&
          await _isVerifiedArtifact(File(existingPath), effectiveRelease);

      _updateSnapshot(
        _snapshot.copyWith(
          phase: sameExistingReady
              ? previousPhase
              : DeskLinkUpdatePhase.available,
          availableRelease: effectiveRelease,
          totalBytes: effectiveRelease.fileSize > 0 ? effectiveRelease.fileSize : 0,
          downloadedBytes: sameExistingReady ? _snapshot.downloadedBytes : 0,
          progress: sameExistingReady ? 1.0 : null,
          clearProgress: !sameExistingReady,
          clearLocalFilePath: !sameExistingReady,
          clearErrorMessage: true,
          clearStatusMessage: true,
          lastCheckedAt: checkedAt,
        ),
      );
      if (github && DeskLinkBuildConfig.autoUpdate && !manual && !_disposed &&
          _snapshot.phase == DeskLinkUpdatePhase.available &&
          !_snapshot.isVersionSkipped) {
        return downloadUpdate();
      }
      return _snapshot;
    } catch (e) {
      final msg = _formatErrorMessage(e, fallback: '检查更新失败，请检查网络后重试');
      if (!manual && previousRelease == null) {
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.idle,
            clearErrorMessage: true,
          ),
        );
      } else if (!manual && previousRelease != null) {
        _updateSnapshot(
          _snapshot.copyWith(
            phase: previousPhase == DeskLinkUpdatePhase.checking
                ? DeskLinkUpdatePhase.available
                : previousPhase,
            clearErrorMessage: true,
          ),
        );
      } else {
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.error,
            clearAvailableRelease: true,
            clearLocalFilePath: true,
            errorMessage: msg,
          ),
        );
      }
      return _snapshot;
    } finally {
      client?.close(force: true);
    }
  }

  /// Downloads and SHA-256 verifies the currently available release.
  /// Reuses an existing verified artifact on disk without re-downloading.
  Future<DeskLinkUpdateSnapshot> downloadUpdate() {
    final existing = _activeDownloadCompleter;
    if (existing != null) return existing.future;

    final release = _snapshot.availableRelease;
    if (release == null) {
      return Future<DeskLinkUpdateSnapshot>.value(_snapshot);
    }

    final completer = Completer<DeskLinkUpdateSnapshot>();
    _activeDownloadCompleter = completer;
    _downloadCancelRequested = false;

    unawaited(
      _performDownload(release).then((snap) {
        if (!completer.isCompleted) {
          completer.complete(snap);
        }
      }).catchError((Object err, StackTrace st) {
        if (!completer.isCompleted) {
          completer.complete(_snapshot);
        }
      }).whenComplete(() {
        _activeDownloadCompleter = null;
      }),
    );

    return completer.future;
  }

  Future<DeskLinkUpdateSnapshot> _performDownload(
    DeskLinkReleaseInfo release,
  ) async {
    File? partFile;
    HttpClient? client;
    IOSink? sink;
    try {
      final config = _resolveConfig();
      final downloadUri = resolveDownloadUri(config, release.downloadUrl);

      final updatesDir = await _resolveUpdatesDirectory();
      await updatesDir.create(recursive: true);

      final fileName = _artifactFileName(release);
      final finalFile = File(p.join(updatesDir.path, fileName));
      partFile = File('${finalFile.path}.part');

      // Reuse already-verified artifact if present and valid.
      if (await _isVerifiedArtifact(finalFile, release)) {
        await _cleanupStaleFiles(updatesDir, keepPath: finalFile.path);
        final verifiedSize = await finalFile.length();
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.readyToInstall,
            downloadedBytes: verifiedSize,
            totalBytes: verifiedSize,
            progress: 1.0,
            speedBytesPerSec: 0,
            etaSeconds: 0,
            localFilePath: finalFile.path,
            clearErrorMessage: true,
            clearStatusMessage: true,
          ),
        );
        return _snapshot;
      }

      if (await finalFile.exists()) {
        await _safeDelete(finalFile);
      }
      final expectedInitialTotal = release.fileSize > 0 ? release.fileSize : 0;
      for (var restart = 0; restart < 2; restart++) {
        var existingBytes = 0;
        if (restart == 0 && await partFile.exists()) {
          existingBytes = await partFile.length();
          if (existingBytes <= 0 ||
              (expectedInitialTotal > 0 &&
                  existingBytes >= expectedInitialTotal)) {
            await _safeDelete(partFile);
            existingBytes = 0;
          }
        }
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.downloading,
            downloadedBytes: existingBytes,
            totalBytes: expectedInitialTotal,
            progress: expectedInitialTotal > 0
                ? existingBytes / expectedInitialTotal
                : null,
            clearProgress: expectedInitialTotal <= 0,
            speedBytesPerSec: 0,
            clearEta: true,
            clearLocalFilePath: true,
            clearErrorMessage: true,
            clearStatusMessage: true,
          ),
        );

        client?.close(force: true);
        client = _createHttpClient(config);
        _activeDownloadClient = client;

        final totalBytes = expectedInitialTotal;
        final response = _downloadBytes(
          client,
          downloadUri,
          totalBytes,
          offset: existingBytes,
        );

        final sha256Sink = DeskLinkSha256Sink();
        if (existingBytes > 0) {
          await for (final chunk in partFile.openRead()) {
            sha256Sink.add(chunk);
          }
        }
        sink = partFile.openWrite(
          mode: existingBytes > 0 ? FileMode.append : FileMode.write,
        );
        _activeDownloadSink = sink;

        var downloaded = existingBytes;
        final startedAt = _now();
        var windowStart = startedAt;
        var windowBytes = 0;
        var lastNotifyAt = startedAt;
        var currentSpeed = 0.0;

        final streamCompleter = Completer<void>();
        _activeStreamCompleter = streamCompleter;
        _activeDownloadSub = response.listen(
          (chunk) {
            if (_downloadCancelRequested || _disposed) {
              return;
            }
            sink!.add(chunk);
            sha256Sink.add(chunk);
            downloaded += chunk.length;
            windowBytes += chunk.length;

            final now = _now();
            final windowMs = now.difference(windowStart).inMilliseconds;
            if (windowMs >= 300) {
              currentSpeed = windowBytes * 1000.0 / windowMs;
              windowStart = now;
              windowBytes = 0;
            } else if (currentSpeed <= 0) {
              final elapsedMs = now.difference(startedAt).inMilliseconds;
              if (elapsedMs > 0) {
                currentSpeed = (downloaded - existingBytes) * 1000.0 / elapsedMs;
              }
            }

            if (now.difference(lastNotifyAt) >= _progressNotifyInterval) {
              lastNotifyAt = now;
              final progress = totalBytes > 0
                  ? (downloaded / totalBytes).clamp(0.0, 1.0)
                  : null;
              final eta = (totalBytes > 0 && currentSpeed > 1)
                  ? ((totalBytes - downloaded) / currentSpeed)
                      .ceil()
                      .clamp(0, 86400)
                  : null;
              _updateSnapshot(
                _snapshot.copyWith(
                  phase: DeskLinkUpdatePhase.downloading,
                  downloadedBytes: downloaded,
                  totalBytes: totalBytes,
                  progress: progress,
                  clearProgress: progress == null,
                  speedBytesPerSec: currentSpeed,
                  etaSeconds: eta,
                  clearEta: eta == null,
                ),
              );
            }
          },
          onError: (Object err, StackTrace st) {
            if (!streamCompleter.isCompleted) {
              streamCompleter.completeError(err, st);
            }
          },
          onDone: () {
            if (!streamCompleter.isCompleted) {
              streamCompleter.complete();
            }
          },
          cancelOnError: true,
        );

        try {
          await streamCompleter.future;
        } on _RestartDownloadFromZero {
          _activeStreamCompleter = null;
          await _activeDownloadSub?.cancel().catchError((_) {});
          _activeDownloadSub = null;
          await _closeActiveSink();
          sink = null;
          await _safeDelete(partFile);
          if (restart == 0 && !_downloadCancelRequested && !_disposed) {
            continue;
          }
          throw const FormatException('服务器文件大小已变更，请重试下载');
        }

        if (_downloadCancelRequested || _disposed) {
          return await _finishCancelledDownload(partFile);
        }

        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.verifying,
            downloadedBytes: downloaded,
            totalBytes: totalBytes > 0 ? totalBytes : downloaded,
            progress: 1.0,
            speedBytesPerSec: 0,
            clearEta: true,
          ),
        );

        await sink.flush();
        await sink.close();
        _activeDownloadSink = null;
        sink = null;
        sha256Sink.close();

        if (release.fileSize > 0 && downloaded != release.fileSize) {
          await _safeDelete(partFile);
          throw FormatException(
            '安装包大小校验失败（期望 ${release.fileSize} 字节，实际 $downloaded 字节）',
          );
        }

        final digestHex = sha256Sink.digestHex();
        if (!deskLinkConstantTimeHexEquals(digestHex, release.sha256)) {
          await _safeDelete(partFile);
          throw const FormatException('安装包完整性校验失败 (SHA-256 不匹配)，请重试下载');
        }

        if (await finalFile.exists()) {
          await _safeDelete(finalFile);
        }
        await partFile.rename(finalFile.path);
        await _cleanupStaleFiles(updatesDir, keepPath: finalFile.path);

        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.readyToInstall,
            downloadedBytes: downloaded,
            totalBytes: totalBytes > 0 ? totalBytes : downloaded,
            progress: 1.0,
            speedBytesPerSec: 0,
            etaSeconds: 0,
            localFilePath: finalFile.path,
            clearErrorMessage: true,
            clearStatusMessage: true,
          ),
        );
        return _snapshot;
      }
      throw const FormatException('服务器文件大小已变更，请重试下载');
    } catch (e) {
      if (_downloadCancelRequested || _disposed) {
        return _finishCancelledDownload(partFile);
      }
      await _closeActiveSink();
      if (e is! _InterruptedDownload) {
        await _safeDelete(partFile);
      }
      _updateSnapshot(
        _snapshot.copyWith(
          phase: DeskLinkUpdatePhase.error,
          downloadedBytes: 0,
          clearProgress: true,
          speedBytesPerSec: 0,
          clearEta: true,
          clearLocalFilePath: true,
          errorMessage: _formatErrorMessage(e, fallback: '下载更新失败，请重试'),
        ),
      );
      return _snapshot;
    } finally {
      _activeStreamCompleter = null;
      await _activeDownloadSub?.cancel().catchError((_) {});
      _activeDownloadSub = null;
      await _closeActiveSink();
      _activeDownloadClient?.close(force: true);
      _activeDownloadClient = null;
      client?.close(force: true);
    }
  }

  /// Cancels an active download, cleans up `.part` files, and restores
  /// [DeskLinkUpdatePhase.available].
  Future<void> cancelDownload() async {
    final activeCompleter = _activeDownloadCompleter;
    if (activeCompleter == null &&
        _snapshot.phase != DeskLinkUpdatePhase.downloading) {
      return;
    }
    _downloadCancelRequested = true;
    final streamCompleter = _activeStreamCompleter;
    if (streamCompleter != null && !streamCompleter.isCompleted) {
      streamCompleter.complete();
    }
    _activeDownloadClient?.close(force: true);
    await _activeDownloadSub?.cancel().catchError((_) {});
    _activeDownloadSub = null;
    await _closeActiveSink();
    _activeDownloadClient = null;
    if (activeCompleter != null) {
      await activeCompleter.future;
    } else {
      await _finishCancelledDownload(null);
    }
  }

  Future<DeskLinkUpdateSnapshot> _finishCancelledDownload(
    File? partFile,
  ) async {
    await _closeActiveSink();
    await _safeDelete(partFile);
    final release = _snapshot.availableRelease;
    if (release != null) {
      try {
        final updatesDir = await _resolveUpdatesDirectory();
        final partial = File(
          '${p.join(updatesDir.path, _artifactFileName(release))}.part',
        );
        await _safeDelete(partial);
      } catch (_) {}
    }
    _updateSnapshot(
      _snapshot.copyWith(
        phase: release != null
            ? DeskLinkUpdatePhase.available
            : DeskLinkUpdatePhase.idle,
        downloadedBytes: 0,
        clearProgress: true,
        speedBytesPerSec: 0,
        clearEta: true,
        clearLocalFilePath: true,
        clearErrorMessage: true,
        clearStatusMessage: true,
      ),
    );
    return _snapshot;
  }

  /// Launches the verified installer on Windows or APK installer on Android.
  Future<DeskLinkUpdateSnapshot> installDownloadedUpdate() async {
    final filePath = _snapshot.localFilePath?.trim() ?? '';
    if (filePath.isEmpty || !File(filePath).existsSync()) {
      _updateSnapshot(
        _snapshot.copyWith(
          phase: DeskLinkUpdatePhase.error,
          clearLocalFilePath: true,
          errorMessage: '未找到已校验的安装包，请重新下载',
        ),
      );
      return _snapshot;
    }

    final release = _snapshot.availableRelease;
    if (release != null) {
      final verified = await _isVerifiedArtifact(File(filePath), release);
      if (!verified) {
        await _safeDelete(File(filePath));
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.error,
            clearLocalFilePath: true,
            errorMessage: '安装包完整性校验失败，请重新下载',
          ),
        );
        return _snapshot;
      }
    }

    final platform = effectivePlatform;
    if (platform == 'android') {
      final canInstall = await _installer.canRequestAndroidPackageInstalls();
      if (!canInstall) {
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.needsUnknownSourcesPermission,
            statusMessage: '需要开启“允许安装未知应用”权限后才能继续安装',
            clearErrorMessage: true,
          ),
        );
        return _snapshot;
      }

      _updateSnapshot(
        _snapshot.copyWith(
          phase: DeskLinkUpdatePhase.installing,
          clearErrorMessage: true,
          clearStatusMessage: true,
        ),
      );

      final outcome = await _installer.installAndroidApk(filePath);
      if (outcome.status == DeskLinkInstallStatus.launched) {
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.readyToInstall,
            statusMessage: '已打开系统安装界面，请按提示完成安装',
            clearErrorMessage: true,
          ),
        );
      } else {
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.error,
            errorMessage: outcome.message ?? '无法打开系统安装界面，请重试',
          ),
        );
      }
      return _snapshot;
    }

    if (platform == 'windows') {
      if (!DeskLinkBuildConfig.isOfficial &&
          _installer is DeskLinkPlatformUpdateInstaller &&
          !isCommunityWindowsPackage(filePath)) {
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.error,
            clearLocalFilePath: true,
            errorMessage: '安装包与社区版不匹配，已停止安装，请检查更新源',
          ),
        );
        return _snapshot;
      }
      final installed = await _installer.isInstalledWindows();
      _updateSnapshot(
        _snapshot.copyWith(
          phase: DeskLinkUpdatePhase.installing,
          isInstalledWindows: installed,
          clearErrorMessage: true,
          clearStatusMessage: true,
        ),
      );

      if (installed) {
        await _closeSubWindowsIfNeeded();
      }
      final outcome = await _installer.installWindows(
        filePath,
        isInstalled: installed,
        expectedSha256: release?.sha256,
        expectedSize: release?.fileSize,
      );
      if (outcome.status == DeskLinkInstallStatus.launched) {
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.readyToInstall,
            statusMessage: installed
                ? '已启动更新程序，请确认系统权限提示，应用将在更新完成后自动重启'
                : '已启动新版安装程序，请按提示完成安装',
            clearErrorMessage: true,
          ),
        );
      } else if (outcome.status == DeskLinkInstallStatus.uacCancelled) {
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.readyToInstall,
            statusMessage: outcome.message ??
                '已取消系统权限授权，可点击“立即安装”重试或打开所在目录手动安装',
            clearErrorMessage: true,
          ),
        );
      } else {
        _updateSnapshot(
          _snapshot.copyWith(
            phase: DeskLinkUpdatePhase.error,
            errorMessage: outcome.message ?? '启动安装程序失败，请打开所在目录手动安装',
          ),
        );
      }
      return _snapshot;
    }

    _updateSnapshot(
      _snapshot.copyWith(
        phase: DeskLinkUpdatePhase.error,
        errorMessage: '当前平台暂不支持自动安装',
      ),
    );
    return _snapshot;
  }

  Future<bool> openUnknownSourcesSettings() {
    return _installer.openAndroidUnknownSourcesSettings();
  }

  Future<bool> openDownloadedFolder() async {
    final path = _snapshot.localFilePath?.trim() ?? '';
    if (path.isEmpty) return false;
    return _installer.openFolderAndSelectFile(path);
  }

  /// Persists the currently available release as skipped (no-op if mandatory).
  Future<void> skipCurrentVersion() async {
    final release = _snapshot.availableRelease;
    if (release == null || release.mandatory) return;
    final key = release.versionKey;
    await _persistSkippedVersion(key);
    // A background download can finish before the user dismisses its banner.
    if (_usesGithub &&
        _snapshot.availableRelease == release &&
        (_snapshot.phase == DeskLinkUpdatePhase.readyToInstall ||
            _snapshot.phase == DeskLinkUpdatePhase.needsUnknownSourcesPermission)) {
      _updateSnapshot(_snapshot.copyWith(
        phase: DeskLinkUpdatePhase.available,
        skippedVersion: key,
        clearLocalFilePath: true,
        clearProgress: true,
        clearStatusMessage: true,
      ));
      return;
    }
    _updateSnapshot(_snapshot.copyWith(skippedVersion: key));
  }

  Future<void> clearSkippedVersion() async {
    await _persistSkippedVersion('');
    _updateSnapshot(_snapshot.copyWith(clearSkippedVersion: true));
  }

  Stream<List<int>> _downloadBytes(
    HttpClient client,
    Uri uri,
    int size, {
    int offset = 0,
  }) async* {
    const timeout = Duration(seconds: 30);
    var received = offset;
    var expected = size;
    for (var attempt = 0; attempt < 4; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(Duration(milliseconds: 400 << (attempt - 1)));
      }
      if (_downloadCancelRequested || _disposed) return;
      try {
        final response = await _getWithValidatedRedirects(
          client, uri, timeout: timeout, offset: received,
        );
        final code = response.statusCode;
        var skip = 0;
        if (code == HttpStatus.partialContent) {
          final range = response.headers.value(HttpHeaders.contentRangeHeader);
          if (expected <= 0 || range != 'bytes $received-${expected - 1}/$expected') {
            throw const FormatException('更新包续传范围不匹配，请重新下载');
          }
        } else if (code == HttpStatus.ok) {
          final contentLength = response.contentLength;
          final knownLength = contentLength >= 0;
          if (received > 0 &&
              knownLength &&
              ((expected > 0 && contentLength != expected) ||
                  contentLength < received)) {
            await response.drain<void>().timeout(timeout);
            throw const _RestartDownloadFromZero();
          }
          // Some CDN edges ignore Range. Skip the prefix already hashed on disk.
          skip = received;
          if (expected <= 0 && knownLength) expected = contentLength;
        } else if ((code == 408 || code == 429 || code >= 500) && attempt < 3) {
          await response.drain<void>().timeout(timeout);
          continue;
        } else {
          throw DeskLinkAuthConfigException('下载更新包失败 (HTTP $code)');
        }
        await for (final chunk in response.timeout(timeout)) {
          if (_downloadCancelRequested || _disposed) return;
          if (skip >= chunk.length) {
            skip -= chunk.length;
            continue;
          }
          final bytes = skip == 0 ? chunk : chunk.sublist(skip);
          skip = 0;
          if (expected > 0 && received + bytes.length > expected) {
            throw const FormatException('安装包大小超过发布记录，已停止下载');
          }
          received += bytes.length;
          yield bytes;
        }
        if (expected <= 0 || received == expected) return;
      } catch (e) {
        if (e is! SocketException && e is! HttpException && e is! TimeoutException) {
          rethrow;
        }
        if (received > 0 && expected <= 0) rethrow;
        if (received == expected && expected > 0) return;
      }
    }
    throw const _InterruptedDownload();
  }

  static Future<String> _readGithubManifest(HttpClientResponse response) async {
    if (response.statusCode != HttpStatus.ok) {
      throw DeskLinkAuthConfigException(
        '检查 GitHub 更新失败 (HTTP ${response.statusCode})',
      );
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 32 * 1024) {
        throw const FormatException('社区版更新清单过大');
      }
      bytes.add(chunk);
    }
    return utf8.decode(bytes.takeBytes());
  }

  Future<HttpClientResponse> _getWithValidatedRedirects(
    HttpClient client,
    Uri initialUri, {
    required Duration timeout,
    int offset = 0,
  }) async {
    var currentUri = initialUri;
    for (var hop = 0; hop <= _maxRedirects; hop++) {
      if (_usesGithub) DeskLinkGithubUpdate.validateUri(currentUri);
      validateUpdateUri(currentUri);
      final request = await client.getUrl(currentUri).timeout(timeout);
      request.followRedirects = false;
      if (offset > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
      }
      request.headers.set(HttpHeaders.acceptHeader, 'application/json, */*');
      final response = await request.close().timeout(timeout);

      final code = response.statusCode;
      if (code == HttpStatus.movedPermanently ||
          code == HttpStatus.found ||
          code == HttpStatus.seeOther ||
          code == HttpStatus.temporaryRedirect ||
          code == HttpStatus.permanentRedirect) {
        final location =
            response.headers.value(HttpHeaders.locationHeader)?.trim() ?? '';
        await response.drain<void>().timeout(timeout);
        if (location.isEmpty) {
          throw const DeskLinkAuthConfigException('更新服务重定向缺少目标地址');
        }
        if (hop >= _maxRedirects) {
          throw const DeskLinkAuthConfigException('更新服务重定向次数过多');
        }
        currentUri = currentUri.resolve(location);
        continue;
      }
      return response;
    }
    throw const DeskLinkAuthConfigException('更新服务重定向次数过多');
  }

  Future<void> _closeSubWindowsIfNeeded() async {
    final overrideFn = _closeSubWindowsBeforeUpdate;
    if (overrideFn != null) {
      try {
        await overrideFn();
      } catch (_) {}
      return;
    }
    if (isTest || kIsWeb || !Platform.isWindows) {
      return;
    }
    try {
      DeskLinkOutgoingSessionTracker.instance.clearAll();
    } catch (_) {}
    try {
      await rustDeskWinManager.closeAllSubWindows();
    } catch (_) {}
  }

  String _artifactFileName(DeskLinkReleaseInfo release) {
    final ver = _sanitizeSegment(release.version);
    final arch = _sanitizeSegment(
      release.arch.trim().isEmpty ? effectiveArch : release.arch,
    );
    final shaPrefix = release.sha256.trim().toLowerCase();
    final sha8 = shaPrefix.length >= 8
        ? _sanitizeSegment(shaPrefix.substring(0, 8))
        : 'nosha';
    if (effectivePlatform == 'android') {
      return '${DeskLinkBuildConfig.appName}-$ver-${release.buildNumber}-$sha8-$arch.apk';
    }
    return '${DeskLinkBuildConfig.appName}-$ver-${release.buildNumber}-$sha8-windows-$arch-setup.exe';
  }

  static String _sanitizeSegment(String input) {
    final cleaned = input.trim().replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return cleaned.isEmpty ? 'unknown' : cleaned;
  }

  Future<bool> _isVerifiedArtifact(
    File file,
    DeskLinkReleaseInfo release,
  ) async {
    try {
      if (!await file.exists()) return false;
      final length = await file.length();
      if (length <= 0) return false;
      if (release.fileSize > 0 && length != release.fileSize) return false;

      final sink = DeskLinkSha256Sink();
      await for (final chunk in file.openRead()) {
        sink.add(chunk);
      }
      sink.close();
      return deskLinkConstantTimeHexEquals(sink.digestHex(), release.sha256);
    } catch (_) {
      return false;
    }
  }

  Future<void> _cleanupStaleFiles(
    Directory updatesDir, {
    required String keepPath,
  }) async {
    try {
      final keepNorm = p.normalize(keepPath);
      await for (final entity in updatesDir.list(followLinks: false)) {
        if (entity is File && p.normalize(entity.path) != keepNorm) {
          await _safeDelete(entity);
        }
      }
    } catch (_) {}
  }

  Future<void> _closeActiveSink() async {
    final sink = _activeDownloadSink;
    _activeDownloadSink = null;
    if (sink != null) {
      try {
        await sink.close();
      } catch (_) {}
    }
  }

  Future<void> _safeDelete(File? file) async {
    if (file == null) return;
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  void _updateSnapshot(DeskLinkUpdateSnapshot next) {
    if (_disposed) return;
    _snapshot = next;
    notifyListeners();
  }

  @visibleForTesting
  void setSnapshotForTesting(DeskLinkUpdateSnapshot next) {
    _updateSnapshot(next);
  }

  @override
  void dispose() {
    _disposed = true;
    _autoCheckInitialTimer?.cancel();
    _autoCheckInitialTimer = null;
    _autoCheckPeriodicTimer?.cancel();
    _autoCheckPeriodicTimer = null;
    _downloadCancelRequested = true;
    final streamCompleter = _activeStreamCompleter;
    if (streamCompleter != null && !streamCompleter.isCompleted) {
      streamCompleter.complete();
    }
    unawaited(_activeDownloadSub?.cancel().catchError((_) {}));
    _activeDownloadSub = null;
    _activeDownloadClient?.close(force: true);
    _activeDownloadClient = null;
    super.dispose();
  }
}

String _stripLeadingV(String raw) {
  var s = raw.trim();
  while (s.startsWith('v') || s.startsWith('V')) {
    s = s.substring(1).trim();
  }
  return s;
}

String _readRawString(dynamic value) => value is String ? value : '';

String _readString(dynamic value, {String fallback = ''}) {
  if (value is String) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? fallback : trimmed;
  }
  return fallback;
}

int _readInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? 0;
  return 0;
}

bool _readBool(dynamic value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    return lower == 'true' || lower == '1' || lower == 'y';
  }
  return false;
}

String _formatErrorMessage(Object error, {required String fallback}) {
  if (error is DeskLinkAuthConfigException) return error.message;
  if (error is FormatException) return error.message;
  if (error is TimeoutException) return '连接更新服务器超时，请检查网络后重试';
  if (error is HandshakeException || error is TlsException) {
    return 'HTTPS 证书校验失败，已拒绝不安全连接';
  }
  if (error is SocketException) return '无法连接更新服务器，请检查网络连接';
  return fallback;
}
