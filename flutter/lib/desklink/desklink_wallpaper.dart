import 'dart:collection';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' show isTest;
import 'package:image/image.dart' as img;

const int _spiGetDeskWallpaper = 0x0073;
const int _maxWallpaperPathChars = 260;
const int _maxSourceWallpaperBytes = 32 * 1024 * 1024;
const int _primaryMaxWidth = 480;
const int _primaryMaxHeight = 300;
const int _primaryJpegQuality = 74;
const int _primaryMaxEncodedBytes = 90 * 1024;
const int _fallbackMaxWidth = 360;
const int _fallbackMaxHeight = 225;
const int _fallbackJpegQuality = 62;
const int _serverMaxDecodedBytes = 128 * 1024;
const int _maxDecodeCacheEntries = 32;
const int _maxEncodedBase64Chars = 180000;

typedef _SystemParametersInfoWNative = Int32 Function(
  Uint32 uiAction,
  Uint32 uiParam,
  Pointer<Uint16> pvParam,
  Uint32 fWinIni,
);

typedef _SystemParametersInfoWDart = int Function(
  int uiAction,
  int uiParam,
  Pointer<Uint16> pvParam,
  int fWinIni,
);

/// Captured desktop wallpaper thumbnail and change-detection fingerprint.
class DeskLinkWallpaperSnapshot {
  final String base64Data;
  final String fingerprint;

  const DeskLinkWallpaperSnapshot({
    required this.base64Data,
    required this.fingerprint,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DeskLinkWallpaperSnapshot &&
          runtimeType == other.runtimeType &&
          base64Data == other.base64Data &&
          fingerprint == other.fingerprint;

  @override
  int get hashCode => Object.hash(base64Data, fingerprint);
}

final LinkedHashMap<String, Uint8List> _decodedWallpaperCache =
    LinkedHashMap<String, Uint8List>();

String _wallpaperCacheKey(String cleaned) {
  var h1 = 0x811c9dc5;
  var h2 = 0x9e3779b9;
  final len = cleaned.length;
  for (var i = 0; i < len; i++) {
    final c = cleaned.codeUnitAt(i);
    h1 = ((h1 ^ c) * 0x01000193) & 0xffffffff;
    h2 = ((h2 + c) * 0x85ebca6b) & 0xffffffff;
    h2 = (h2 ^ (h2 >>> 13)) & 0xffffffff;
  }
  final prefix = len <= 16 ? cleaned : cleaned.substring(0, 16);
  final suffix = len <= 16 ? '' : cleaned.substring(len - 16);
  return '$len:${h1.toRadixString(16)}:${h2.toRadixString(16)}:$prefix:$suffix';
}

bool _hasValidWallpaperMagicBytes(Uint8List bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return true;
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return true;
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return true;
  }
  return false;
}

/// Clears all decoded wallpaper byte buffers from the in-memory LRU cache.
void clearDeskLinkWallpaperCache() {
  _decodedWallpaperCache.clear();
}

String? _cachedCapturePath;
String? _cachedCaptureFingerprint;
String? _cachedCaptureBase64;
DynamicLibrary? _user32Lib;
_SystemParametersInfoWDart? _systemParametersInfoW;

String? _readWindowsWallpaperPathSync() {
  if (!Platform.isWindows) return null;
  try {
    _user32Lib ??= DynamicLibrary.open('user32.dll');
    _systemParametersInfoW ??= _user32Lib!
        .lookupFunction<_SystemParametersInfoWNative, _SystemParametersInfoWDart>(
      'SystemParametersInfoW',
    );
    final buf = calloc<Uint16>(_maxWallpaperPathChars);
    try {
      final ok = _systemParametersInfoW!(
        _spiGetDeskWallpaper,
        _maxWallpaperPathChars,
        buf,
        0,
      );
      if (ok != 0) {
        final units = buf.asTypedList(_maxWallpaperPathChars);
        var len = 0;
        while (len < units.length && units[len] != 0) {
          len++;
        }
        if (len > 0) {
          final spiPath = String.fromCharCodes(units.sublist(0, len)).trim();
          if (spiPath.isNotEmpty && File(spiPath).existsSync()) {
            return spiPath;
          }
        }
      }
    } finally {
      calloc.free(buf);
    }
  } catch (_) {
    // Fall through to Windows TranscodedWallpaper fallback.
  }

  try {
    final appData = (Platform.environment['APPDATA'] ?? '').trim();
    if (appData.isNotEmpty) {
      final transcoded =
          '$appData\\Microsoft\\Windows\\Themes\\TranscodedWallpaper';
      if (File(transcoded).existsSync()) {
        return transcoded;
      }
    }
  } catch (_) {}
  return null;
}

img.Image _resizeWithinBounds(img.Image src, int maxWidth, int maxHeight) {
  final w = src.width;
  final h = src.height;
  if (w <= maxWidth && h <= maxHeight) {
    return src;
  }
  final scaleW = maxWidth / w;
  final scaleH = maxHeight / h;
  final scale = scaleW < scaleH ? scaleW : scaleH;
  final targetW = math.max(1, (w * scale).round());
  final targetH = math.max(1, (h * scale).round());
  return img.copyResize(
    src,
    width: targetW,
    height: targetH,
    interpolation: img.Interpolation.linear,
  );
}

/// Decodes raw image bytes and encodes a compact JPEG thumbnail bounded to
/// `480x300` (quality 74), falling back to `360x225` (quality 62) when larger
/// than 90 KB. Returns `null` on invalid or oversized input.
@visibleForTesting
Uint8List? encodeDeskLinkWallpaperThumbnailBytes(Uint8List rawBytes) {
  if (rawBytes.isEmpty || rawBytes.length > _maxSourceWallpaperBytes) {
    return null;
  }
  try {
    var decoded = img.decodeImage(rawBytes);
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      return null;
    }
    if (decoded.numFrames > 1) {
      decoded = decoded.frames.first;
    }
    if (decoded.exif.imageIfd.hasOrientation &&
        decoded.exif.imageIfd.orientation != 1) {
      decoded = img.bakeOrientation(decoded);
    }

    final primary = _resizeWithinBounds(
      decoded,
      _primaryMaxWidth,
      _primaryMaxHeight,
    );
    final primaryJpg = img.encodeJpg(primary, quality: _primaryJpegQuality);
    if (primaryJpg.isNotEmpty && primaryJpg.length <= _primaryMaxEncodedBytes) {
      return primaryJpg;
    }

    final fallback = _resizeWithinBounds(
      decoded,
      _fallbackMaxWidth,
      _fallbackMaxHeight,
    );
    final fallbackJpg = img.encodeJpg(fallback, quality: _fallbackJpegQuality);
    if (fallbackJpg.isNotEmpty &&
        fallbackJpg.length <= _serverMaxDecodedBytes) {
      return fallbackJpg;
    }
    return null;
  } catch (_) {
    return null;
  }
}

/// Captures the active local Windows desktop wallpaper as a downscaled JPEG
/// thumbnail and `length:mtimeMs` fingerprint. Returns `null` on unsupported
/// platforms, during tests, when absent, or on error; never throws.
Future<DeskLinkWallpaperSnapshot?> captureLocalDesktopWallpaper() async {
  if (kIsWeb ||
      isTest ||
      Platform.environment['FLUTTER_TEST'] == 'true' ||
      !Platform.isWindows) {
    return null;
  }
  try {
    final resolvedPath = _readWindowsWallpaperPathSync();
    if (resolvedPath == null || resolvedPath.isEmpty) {
      return null;
    }

    final file = File(resolvedPath);
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file) {
      return null;
    }
    if (stat.size <= 0 || stat.size > _maxSourceWallpaperBytes) {
      return null;
    }

    final fingerprint =
        '${stat.size}:${stat.modified.millisecondsSinceEpoch}';
    if (_cachedCapturePath == resolvedPath &&
        _cachedCaptureFingerprint == fingerprint &&
        _cachedCaptureBase64 != null) {
      return DeskLinkWallpaperSnapshot(
        base64Data: _cachedCaptureBase64!,
        fingerprint: fingerprint,
      );
    }

    final rawBytes = await file.readAsBytes();
    if (rawBytes.isEmpty || rawBytes.length > _maxSourceWallpaperBytes) {
      return null;
    }

    final encodedBytes = await Isolate.run(
      () => encodeDeskLinkWallpaperThumbnailBytes(rawBytes),
    );
    if (encodedBytes == null || encodedBytes.isEmpty) {
      return null;
    }

    final b64 = base64Encode(encodedBytes);
    _cachedCapturePath = resolvedPath;
    _cachedCaptureFingerprint = fingerprint;
    _cachedCaptureBase64 = b64;
    return DeskLinkWallpaperSnapshot(
      base64Data: b64,
      fingerprint: fingerprint,
    );
  } catch (_) {
    return null;
  }
}

/// Decodes a Base64-encoded wallpaper image into bytes with a bounded 32-entry
/// LRU cache. Returns `null` when empty, oversized, invalid Base64, or
/// missing JPEG/PNG/WebP magic bytes.
Uint8List? decodeDeskLinkWallpaper(String base64Data) {
  final cleaned = base64Data.trim();
  if (cleaned.isEmpty || cleaned.length > _maxEncodedBase64Chars) {
    return null;
  }

  final cacheKey = _wallpaperCacheKey(cleaned);
  final cached = _decodedWallpaperCache.remove(cacheKey);
  if (cached != null) {
    _decodedWallpaperCache[cacheKey] = cached;
    return cached;
  }

  try {
    final bytes = base64Decode(cleaned);
    if (bytes.isEmpty ||
        bytes.length > _serverMaxDecodedBytes ||
        !_hasValidWallpaperMagicBytes(bytes)) {
      return null;
    }
    if (_decodedWallpaperCache.length >= _maxDecodeCacheEntries) {
      _decodedWallpaperCache.remove(_decodedWallpaperCache.keys.first);
    }
    _decodedWallpaperCache[cacheKey] = bytes;
    return bytes;
  } catch (_) {
    return null;
  }
}

/// Displays a synced desktop wallpaper thumbnail when valid, or [fallback]
/// when missing or undecodable.
class DeskLinkWallpaperBackdrop extends StatelessWidget {
  final String wallpaperB64;
  final Widget fallback;
  final bool dimmed;
  final BoxFit fit;

  const DeskLinkWallpaperBackdrop({
    super.key,
    required this.wallpaperB64,
    required this.fallback,
    this.dimmed = false,
    this.fit = BoxFit.cover,
  });

  @override
  Widget build(BuildContext context) {
    final bytes = decodeDeskLinkWallpaper(wallpaperB64);
    if (bytes == null || bytes.isEmpty) {
      return fallback;
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        int? cacheWidth;
        int? cacheHeight;
        if (constraints.hasBoundedWidth && constraints.maxWidth > 0) {
          cacheWidth = math.max(1, (constraints.maxWidth * dpr).round());
        } else if (constraints.hasBoundedHeight && constraints.maxHeight > 0) {
          cacheHeight = math.max(1, (constraints.maxHeight * dpr).round());
        }
        return Image.memory(
          bytes,
          fit: fit,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          cacheWidth: cacheWidth,
          cacheHeight: cacheHeight,
          color: dimmed ? Colors.black.withOpacity(0.28) : null,
          colorBlendMode: dimmed ? BlendMode.darken : null,
          errorBuilder: (_, __, ___) => fallback,
        );
      },
    );
  }
}
