import 'dart:math' as math;
import 'dart:ui' show Size;

import '../models/model.dart' show Resolution;
import 'desklink_control_center.dart' show DeskLinkResolutionOption;

DeskLinkResolutionOption? matchRemoteDisplay({
  required Size viewport,
  required double devicePixelRatio,
  required bool virtual,
  required List<Resolution> supported,
  bool limitTo4k = false,
}) {
  if (!viewport.isFinite || viewport.isEmpty) return null;
  final dpr = devicePixelRatio.isFinite && devicePixelRatio > 0
      ? devicePixelRatio
      : 1.0;
  final target = viewport * dpr;
  if (!target.isFinite) return null;
  final width = target.width.round();
  final height = target.height.round();
  if (width < 2 || height < 2) return null;

  if (virtual) {
    final scale = limitTo4k
        ? math.min(
            1.0,
            math.min(
                3840 / math.max(width, height), 2160 / math.min(width, height)))
        : 1.0;
    int even(int pixels) => math.max(2, (pixels * scale).round() & ~1);
    return DeskLinkResolutionOption(even(width), even(height));
  }

  Resolution? best;
  var bestScore = double.infinity;
  for (final mode in supported) {
    final w = mode.width;
    final h = mode.height;
    if (w <= 0 || h <= 0) continue;
    if (w == width && h == height) return DeskLinkResolutionOption(w, h);
    // Do not rotate a physical desktop or suggest a mostly letterboxed mode.
    final aspectRatio = (w * height) / (h * width);
    final coverage = math.min(aspectRatio, 1 / aspectRatio);
    if (coverage < 0.66) continue;
    final scale = math.min(width / w, height / h);
    final sizePenalty = 1 - math.min(scale, 1 / scale);
    final score = 1 - coverage + 0.35 * sizePenalty;
    if (score < bestScore ||
        (score == bestScore &&
            best != null &&
            w * h < best.width * best.height)) {
      best = mode;
      bestScore = score;
    }
  }
  return best == null
      ? null
      : DeskLinkResolutionOption(best.width, best.height);
}

bool remoteModeConfirmed({
  required int width,
  required int height,
  required int? requestedDisplay,
  required int? frameDisplay,
  required int currentDisplay,
  required DeskLinkResolutionOption? currentMode,
  required double scale,
  required int? frameWidth,
  required int? frameHeight,
  required bool newFrame,
}) {
  if (!newFrame ||
      frameDisplay != requestedDisplay ||
      currentDisplay != requestedDisplay ||
      currentMode?.matches(width, height) != true) {
    return false;
  }
  return (frameWidth == width && frameHeight == height) ||
      (scale.isFinite &&
          scale > 1 &&
          frameWidth == (width * scale).round() &&
          frameHeight == (height * scale).round());
}

String displaySwitchTimeout(DeskLinkResolutionOption? mode) {
  final size = mode == null ? '' : '，当前 ${mode.width}×${mode.height}';
  return '切换尚未确认$size。可重试或恢复原始分辨率';
}
