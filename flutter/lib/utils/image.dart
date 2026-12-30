import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'package:flutter_hbb/common.dart';

/// Idle duration required before switching desktop remote sampling from dynamic
/// [FilterQuality.low] back to static text refinement ([FilterQuality.medium] /
/// [FilterQuality.high]).
const Duration kDesktopRemoteStaticSettleDuration = Duration(milliseconds: 180);

/// Adaptive two-tier [FilterQuality] resolver for remote desktop frames:
/// - 1:1 physical pixel alignment uses [FilterQuality.none];
/// - Dynamic motion period (continuous frame arrivals or scroll/zoom) uses
///   [FilterQuality.low] to avoid per-frame 2560x1440 Mipmap regeneration and
///   16-tap Bicubic raster thread stalls;
/// - Static rest (>= 180ms idle) switches once to [FilterQuality.medium] when
///   downscaling or [FilterQuality.high] when upscaling to refine static text.
FilterQuality resolveAdaptiveRemoteFilterQuality({
  required double physicalScale,
  required bool isInMotion,
  bool isViewOriginal = false,
}) {
  final safeScale =
      (physicalScale.isFinite && physicalScale > 0) ? physicalScale : 1.0;
  if (isViewOriginal && (safeScale - 1.0).abs() <= 0.01) {
    return FilterQuality.none;
  }
  if ((safeScale - 1.0).abs() <= 0.005) {
    return FilterQuality.none;
  }
  if (isInMotion) {
    return FilterQuality.low;
  }
  if (safeScale < 1.0) {
    return FilterQuality.medium;
  }
  return FilterQuality.high;
}

/// Tracks dynamic vs. static sampling state for desktop remote video surfaces.
///
/// Enters dynamic mode ([isInMotion] = true) either immediately on scroll/zoom
/// interaction or when consecutive video frames arrive within
/// [continuousFrameWindow] (ignoring isolated 500ms+ cursor blinks), and exits
/// dynamic mode once after [staticSettleDuration] (180ms) of stillness.
class DesktopRemoteSamplingController {
  DesktopRemoteSamplingController({
    this.staticSettleDuration = kDesktopRemoteStaticSettleDuration,
    this.continuousFrameWindow = kDesktopRemoteStaticSettleDuration,
    DateTime Function()? clock,
    Timer Function(Duration, void Function())? timerFactory,
  })  : _clock = clock ?? DateTime.now,
        _timerFactory = timerFactory ?? Timer.new;

  final Duration staticSettleDuration;
  final Duration continuousFrameWindow;
  final DateTime Function() _clock;
  final Timer Function(Duration, void Function()) _timerFactory;

  final ValueNotifier<bool> _isInMotion = ValueNotifier<bool>(false);
  DateTime? _lastFrameAt;
  Timer? _settleTimer;
  bool _disposed = false;

  ValueListenable<bool> get isInMotionListenable => _isInMotion;
  bool get isInMotion => _isInMotion.value;

  void onVideoFrameArrived() {
    if (_disposed) return;
    final now = _clock();
    final prev = _lastFrameAt;
    _lastFrameAt = now;
    if (_isInMotion.value) {
      _armSettleTimer();
      return;
    }
    if (prev != null && now.difference(prev) <= continuousFrameWindow) {
      _isInMotion.value = true;
      _armSettleTimer();
    }
  }

  void onInteractionMotion() {
    if (_disposed) return;
    _lastFrameAt = _clock();
    if (!_isInMotion.value) {
      _isInMotion.value = true;
    }
    _armSettleTimer();
  }

  void _armSettleTimer() {
    _settleTimer?.cancel();
    _settleTimer = _timerFactory(staticSettleDuration, () {
      _settleTimer = null;
      if (!_disposed && _isInMotion.value) {
        _isInMotion.value = false;
      }
    });
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _settleTimer?.cancel();
    _settleTimer = null;
    _isInMotion.dispose();
  }
}

Future<ui.Image?> decodeImageFromPixels(
  Uint8List pixels,
  int width,
  int height,
  ui.PixelFormat format, {
  int? rowBytes,
  int? targetWidth,
  int? targetHeight,
  bool allowUpscaling = true,
}) async {
  if (targetWidth != null) {
    assert(allowUpscaling || targetWidth <= width);
    if (!(allowUpscaling || targetWidth <= width)) {
      print("not allow upscaling but targetWidth > width");
      return null;
    }
  }
  if (targetHeight != null) {
    assert(allowUpscaling || targetHeight <= height);
    if (!(allowUpscaling || targetHeight <= height)) {
      print("not allow upscaling but targetHeight > height");
      return null;
    }
  }

  final ui.ImmutableBuffer buffer;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
  } catch (e) {
    return null;
  }

  final ui.ImageDescriptor descriptor;
  try {
    descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: width,
      height: height,
      rowBytes: rowBytes,
      pixelFormat: format,
    );
    if (!allowUpscaling) {
      if (targetWidth != null && targetWidth > descriptor.width) {
        targetWidth = descriptor.width;
      }
      if (targetHeight != null && targetHeight > descriptor.height) {
        targetHeight = descriptor.height;
      }
    }
  } catch (e) {
    print("ImageDescriptor.raw failed: $e");
    buffer.dispose();
    return null;
  }

  final ui.Codec codec;
  try {
    codec = await descriptor.instantiateCodec(
      targetWidth: targetWidth,
      targetHeight: targetHeight,
    );
  } catch (e) {
    print("instantiateCodec failed: $e");
    buffer.dispose();
    descriptor.dispose();
    return null;
  }

  final ui.FrameInfo frameInfo;
  try {
    frameInfo = await codec.getNextFrame();
  } catch (e) {
    print("getNextFrame failed: $e");
    codec.dispose();
    buffer.dispose();
    descriptor.dispose();
    return null;
  }

  codec.dispose();
  buffer.dispose();
  descriptor.dispose();
  return frameInfo.image;
}

class ImagePainter extends CustomPainter {
  ImagePainter({
    required this.image,
    required this.x,
    required this.y,
    required this.scale,
    this.isInMotion = false,
  });

  ui.Image? image;
  double x;
  double y;
  double scale;
  bool isInMotion;

  @override
  void paint(Canvas canvas, Size size) {
    if (image == null) return;
    if (!x.isFinite || !y.isFinite || !scale.isFinite || scale <= 0) return;
    canvas.scale(scale, scale);
    // https://github.com/flutter/flutter/issues/76187#issuecomment-784628161
    // https://api.flutter-io.cn/flutter/dart-ui/FilterQuality.html
    var paint = Paint()
      ..filterQuality = resolveAdaptiveRemoteFilterQuality(
        physicalScale: scale,
        isInMotion: isInMotion,
      );
    // It's strange that if (scale < 0.5 && paint.filterQuality == FilterQuality.medium)
    // The canvas.drawImage will not work on web
    if (isWeb) {
      paint.filterQuality = FilterQuality.high;
    }
    final drawOffset = isMobile
        ? Offset(x, y)
        : Offset(x.toInt().toDouble(), y.toInt().toDouble());
    canvas.drawImage(image!, drawOffset, paint);
  }

  @override
  bool shouldRepaint(CustomPainter oldDelegate) {
    if (oldDelegate is! ImagePainter) return true;
    return oldDelegate.image != image ||
        oldDelegate.x != x ||
        oldDelegate.y != y ||
        oldDelegate.scale != scale ||
        oldDelegate.isInMotion != isInMotion;
  }
}
