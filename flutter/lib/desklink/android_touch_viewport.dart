import 'dart:math' as math;

import 'package:flutter/painting.dart';

const double kAndroidPinchRubberBandFactor = 0.92;
const double kAndroidPinchSnapThresholdFactor = 1.05;
const double kAndroidPinchMaxScaleMultiplier = 5.0;
const double kAndroidPinchMinMaxScale = 3.0;
const double kAndroidTrackpadSafeZoneRatio = 0.74;
const double kAndroidTrackpadTouchSlop = 8.0;
const double kAndroidTrackpadSecondTapDragSlop = 6.0;

class AndroidPinchSnapTarget {
  final double targetScale;
  final bool shouldSnap;
  final bool snapToFit;

  const AndroidPinchSnapTarget({
    required this.targetScale,
    required this.shouldSnap,
    required this.snapToFit,
  });
}

/// Computes the scale that fits [remoteSize] inside [viewportSize].
double computeAndroidFitScale(Size viewportSize, Size remoteSize) {
  if (!viewportSize.width.isFinite ||
      !viewportSize.height.isFinite ||
      !remoteSize.width.isFinite ||
      !remoteSize.height.isFinite ||
      viewportSize.width <= 0 ||
      viewportSize.height <= 0 ||
      remoteSize.width <= 0 ||
      remoteSize.height <= 0) {
    return 1.0;
  }
  final sx = viewportSize.width / remoteSize.width;
  final sy = viewportSize.height / remoteSize.height;
  return math.min(sx, sy);
}

/// Applies smooth rubber-band resistance below [fitScale] down to
/// `fitScale * kAndroidPinchRubberBandFactor` and clamps above [maxScale].
double applyAndroidPinchRubberBand({
  required double rawScale,
  required double fitScale,
  required double maxScale,
}) {
  final safeFit = fitScale.isFinite && fitScale > 0 ? fitScale : 1.0;
  final safeMax =
      maxScale.isFinite && maxScale > safeFit ? maxScale : safeFit;
  final minRubber = safeFit * kAndroidPinchRubberBandFactor;
  if (!rawScale.isFinite || rawScale <= 0) {
    return minRubber;
  }
  if (rawScale > safeMax) {
    return safeMax;
  }
  if (rawScale >= safeFit) {
    return rawScale;
  }
  final deficit = ((safeFit - rawScale) / safeFit).clamp(0.0, 1.0);
  final maxSpan = safeFit * (1.0 - kAndroidPinchRubberBandFactor);
  final damped = maxSpan * (deficit / (deficit + 0.25));
  return (safeFit - damped).clamp(minRubber, safeFit);
}

/// Resolves whether a pinch gesture end should snap back to centered fitScale
/// or clamp down to [maxScale].
AndroidPinchSnapTarget resolveAndroidPinchSnapTarget({
  required double currentScale,
  required double fitScale,
  required double maxScale,
  bool didZoom = true,
  bool isOriginalViewStyle = false,
}) {
  final safeFit = fitScale.isFinite && fitScale > 0 ? fitScale : 1.0;
  final safeMax =
      maxScale.isFinite && maxScale > safeFit ? maxScale : safeFit;
  if (!didZoom) {
    return AndroidPinchSnapTarget(
      targetScale: currentScale.isFinite ? currentScale : safeFit,
      shouldSnap: false,
      snapToFit: false,
    );
  }
  final snapThreshold = safeFit * kAndroidPinchSnapThresholdFactor;
  if (!isOriginalViewStyle &&
      (!currentScale.isFinite || currentScale <= snapThreshold)) {
    return AndroidPinchSnapTarget(
      targetScale: safeFit,
      shouldSnap: true,
      snapToFit: true,
    );
  }
  if (currentScale.isFinite && currentScale > safeMax) {
    return AndroidPinchSnapTarget(
      targetScale: safeMax,
      shouldSnap: true,
      snapToFit: false,
    );
  }
  return AndroidPinchSnapTarget(
    targetScale: currentScale.isFinite ? currentScale : safeFit,
    shouldSnap: false,
    snapToFit: false,
  );
}

/// Computes the unscaled ImagePainter draw offset for a cursor image so its
/// hotspot `(hotX, hotY)` aligns with `(cursorX, cursorY)` under canvas
/// transform `(canvasX, canvasY, adjustY, canvasScale)` and cursor floor scale `s2`.
Offset computeAndroidCursorDrawPosition({
  required double cursorX,
  required double cursorY,
  required double hotX,
  required double hotY,
  required double canvasX,
  required double canvasY,
  required double adjustY,
  required double canvasScale,
  required double imageWidth,
  required double imageHeight,
  required double minSize,
}) {
  final maxDim = math.max(imageWidth, imageHeight);
  final mins = maxDim > 0 && minSize > 0 ? minSize / maxDim : 0.0;
  final safeScale = canvasScale.isFinite && canvasScale > 0 ? canvasScale : 1.0;
  final s2 = math.max(safeScale, mins);
  final factor = safeScale < mins && mins > 0 ? safeScale / mins : 1.0;
  final x = cursorX * factor + canvasX / s2 - hotX;
  final y = cursorY * factor + (canvasY + adjustY) / s2 - hotY;
  return Offset(x, y);
}

double _smoothstep(double edge0, double edge1, double x) {
  final t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
  return t * t * (3.0 - 2.0 * t);
}

/// Exponential moving average filter for Android trackpad pointer velocity
/// using [PointerEvent.timeStamp] deltas.
class AndroidTrackpadVelocityFilter {
  static const double defaultAlpha = 0.35;

  final double alpha;
  Duration? _lastTimeStamp;
  double? _smoothedSpeedPxPerSec;

  AndroidTrackpadVelocityFilter({this.alpha = defaultAlpha});

  double? get smoothedSpeedPxPerSec => _smoothedSpeedPxPerSec;

  ({double dtSeconds, double smoothedSpeedPxPerSec}) sample(
    Offset delta,
    Duration timeStamp,
  ) {
    final prev = _lastTimeStamp;
    _lastTimeStamp = timeStamp;
    final dtSeconds = prev == null
        ? 1.0 / 60.0
        : ((timeStamp - prev).inMicroseconds / 1000000.0).clamp(0.002, 0.1);
    if (!delta.dx.isFinite || !delta.dy.isFinite) {
      return (
        dtSeconds: dtSeconds,
        smoothedSpeedPxPerSec: _smoothedSpeedPxPerSec ?? 0.0,
      );
    }
    final instantSpeed = delta.distance / dtSeconds;
    final prevSmoothed = _smoothedSpeedPxPerSec;
    final nextSmoothed = prevSmoothed == null
        ? instantSpeed
        : alpha * instantSpeed + (1.0 - alpha) * prevSmoothed;
    _smoothedSpeedPxPerSec = nextSmoothed;
    return (dtSeconds: dtSeconds, smoothedSpeedPxPerSec: nextSmoothed);
  }

  void reset() {
    _lastTimeStamp = null;
    _smoothedSpeedPxPerSec = null;
  }
}

/// Accumulates two-finger scroll deltas with dominant-axis locking,
/// fractional remainder retention, and configurable sensitivity.
class AndroidWheelAccumulator {
  static const double defaultAxisLockRatio = 1.6;
  static const double defaultPixelsPerStep = 18.0;

  final double axisLockRatio;
  final double pixelsPerStep;
  double _remainderX = 0.0;
  double _remainderY = 0.0;

  AndroidWheelAccumulator({
    this.axisLockRatio = defaultAxisLockRatio,
    this.pixelsPerStep = defaultPixelsPerStep,
  });

  ({int dx, int dy}) accumulate(
    Offset delta, {
    double sensitivity = 1.0,
  }) {
    if (!delta.dx.isFinite || !delta.dy.isFinite || pixelsPerStep <= 0) {
      return (dx: 0, dy: 0);
    }
    final safeSensitivity =
        sensitivity.isFinite ? sensitivity.clamp(0.5, 2.5) : 1.0;
    final absDx = delta.dx.abs();
    final absDy = delta.dy.abs();
    var lockedDx = delta.dx;
    var lockedDy = delta.dy;
    if (absDy >= absDx * axisLockRatio) {
      lockedDx = 0.0;
    } else if (absDx >= absDy * axisLockRatio) {
      lockedDy = 0.0;
    }
    _remainderX += (lockedDx * safeSensitivity) / pixelsPerStep;
    _remainderY += (lockedDy * safeSensitivity) / pixelsPerStep;
    final stepX = _remainderX.truncate();
    final stepY = _remainderY.truncate();
    _remainderX -= stepX;
    _remainderY -= stepY;
    return (dx: stepX, dy: stepY);
  }

  void reset() {
    _remainderX = 0.0;
    _remainderY = 0.0;
  }
}

/// Maps screen-space finger pan delta into remote-space cursor delta using
/// smooth velocity-based acceleration (~0.7x slow, ~1.1x medium, up to ~2.3x
/// fast flick) scaled by [sensitivity] and current [canvasScale].
Offset computeTrackpadPointerDelta({
  required Offset screenDelta,
  required double dtSeconds,
  required double canvasScale,
  required double fitScale,
  double sensitivity = 1.0,
  bool enableAcceleration = true,
  double? smoothedSpeedPxPerSec,
}) {
  if (!screenDelta.dx.isFinite || !screenDelta.dy.isFinite) {
    return Offset.zero;
  }
  final dist = screenDelta.distance;
  if (dist == 0) {
    return Offset.zero;
  }
  final dt = dtSeconds.isFinite && dtSeconds > 0
      ? dtSeconds.clamp(0.002, 0.1)
      : (1.0 / 60.0);
  final safeSensitivity =
      sensitivity.isFinite ? sensitivity.clamp(0.5, 2.5) : 1.0;
  final speed = (smoothedSpeedPxPerSec != null &&
          smoothedSpeedPxPerSec.isFinite &&
          smoothedSpeedPxPerSec >= 0)
      ? smoothedSpeedPxPerSec
      : (dist / dt);

  final double gain;
  if (!enableAcceleration) {
    gain = 1.0 * safeSensitivity;
  } else {
    final double baseGain;
    if (speed <= 350.0) {
      baseGain = 0.7 + (1.1 - 0.7) * _smoothstep(60.0, 350.0, speed);
    } else {
      baseGain = 1.1 + (2.3 - 1.1) * _smoothstep(350.0, 1400.0, speed);
    }
    gain = baseGain * safeSensitivity;
  }

  final safeFit = fitScale.isFinite && fitScale > 0 ? fitScale : 1.0;
  final safeCanvas =
      canvasScale.isFinite && canvasScale > 0 ? canvasScale : safeFit;
  final effectiveScale = safeCanvas;
  final factor = gain / effectiveScale;
  return Offset(screenDelta.dx * factor, screenDelta.dy * factor);
}

double _computeAxisEdgePan({
  required double nextCursor,
  required double cursorDelta,
  required double visibleMin,
  required double visibleMax,
  required double displayMin,
  required double displayMax,
  required double safeZoneRatio,
}) {
  final visibleExtent = visibleMax - visibleMin;
  if (visibleExtent <= 0 || cursorDelta == 0) {
    return 0.0;
  }
  final clampedRatio = safeZoneRatio.clamp(0.0, 1.0);
  final edgeMargin = visibleExtent * ((1.0 - clampedRatio) * 0.5);
  final safeMin = visibleMin + edgeMargin;
  final safeMax = visibleMax - edgeMargin;

  if (cursorDelta > 0 && nextCursor > safeMax) {
    final room = displayMax - visibleMax;
    if (room <= 0) return 0.0;
    final overshoot = nextCursor - safeMax;
    final desired = math.min(cursorDelta, overshoot);
    return math.min(desired, room);
  }
  if (cursorDelta < 0 && nextCursor < safeMin) {
    final room = visibleMin - displayMin;
    if (room <= 0) return 0.0;
    final overshoot = safeMin - nextCursor;
    final desired = math.min(-cursorDelta, overshoot);
    return -math.min(desired, room);
  }
  return 0.0;
}

/// Computes remote-space viewport pan delta when the cursor enters the outer
/// edge bands (outside the central [safeZoneRatio] zone) while moving outward
/// and [displayRect] still has room on that side.
Offset computeTrackpadEdgePan({
  required double nextCursorX,
  required double nextCursorY,
  required double cursorDx,
  required double cursorDy,
  required Rect visibleRect,
  required Rect displayRect,
  double safeZoneRatio = kAndroidTrackpadSafeZoneRatio,
}) {
  final panX = _computeAxisEdgePan(
    nextCursor: nextCursorX,
    cursorDelta: cursorDx,
    visibleMin: visibleRect.left,
    visibleMax: visibleRect.right,
    displayMin: displayRect.left,
    displayMax: displayRect.right,
    safeZoneRatio: safeZoneRatio,
  );
  final panY = _computeAxisEdgePan(
    nextCursor: nextCursorY,
    cursorDelta: cursorDy,
    visibleMin: visibleRect.top,
    visibleMax: visibleRect.bottom,
    displayMin: displayRect.top,
    displayMax: displayRect.bottom,
    safeZoneRatio: safeZoneRatio,
  );
  return Offset(panX, panY);
}
