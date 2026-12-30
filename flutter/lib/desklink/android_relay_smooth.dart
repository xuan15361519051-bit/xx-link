import 'package:flutter_hbb/consts.dart';

const String kAndroidRelayAutoSmoothToast =
    '当前为中继连接，已自动切换为流畅 30 帧（可随时在右侧栏手动调高）';
const String kAndroidDirectUpgradeRestoredToast =
    '已自动切换为直连，已恢复原画质';
const String kAndroidDirectUpgradeToast = '已自动切换为直连';

/// Returns whether an Android session should apply ephemeral relay smooth
/// settings based on its current transport and active quality profile.
bool shouldApplyAndroidRelaySmooth({
  required bool isAndroidPlatform,
  required bool? direct,
  required String imageQuality,
  required int targetFps,
  required bool trueColor,
}) {
  if (!isAndroidPlatform || direct != false || targetFps < 30) {
    return false;
  }
  return imageQuality != kRemoteImageQualityLow || targetFps > 30 || trueColor;
}

/// Keeps automatic relay quality changes local to the current session.
class AndroidRelaySmoothController {
  bool _evaluated = false;
  bool _applied = false;
  bool _inFlight = false;
  bool _userManuallyOverrode = false;
  bool _seenRelay = false;
  bool _directUpgradeNotified = false;
  int _epoch = 0;
  int _transportGeneration = 0;
  bool _canRecover = false;
  int _lastSample = 0;
  int _streak = 0;
  int _minHealthy = 8;

  bool get evaluated => _evaluated;
  bool get applied => _applied;
  bool get userManuallyOverrode => _userManuallyOverrode;
  bool get seenRelay => _seenRelay;
  bool get directUpgradeNotified => _directUpgradeNotified;

  /// Clears per-session state when switching peers or reconnecting.
  void reset() {
    _epoch++;
    _transportGeneration++;
    _evaluated = false;
    _applied = false;
    _inFlight = false;
    _userManuallyOverrode = false;
    _seenRelay = false;
    _directUpgradeNotified = false;
    _canRecover = false;
    _lastSample = 0;
    _streak = 0;
    _minHealthy = 8;
  }

  /// Marks that the user manually changed quality/FPS/TrueColor in this session.
  void markUserManualOverride() {
    _userManuallyOverrode = true;
    _evaluated = true;
  }

  Future<String?> adaptRelayQuality({
    required bool? direct,
    required String quality,
    required int sampleSeq,
    required int? rttMs,
    required int? fps,
    required double? dropRate,
    required int? queueFrames,
    required double? receivedKBps,
    required Future<String?> Function(String value) applyQuality,
  }) async {
    if (!_applied || !_canRecover || _userManuallyOverrode || _inFlight ||
        direct != false || sampleSeq <= _lastSample) {
      return null;
    }
    if (sampleSeq != _lastSample + 1) _streak = 0;
    _lastSample = sampleSeq;
    final low = quality == kRemoteImageQualityLow;
    // Static refresh can deliver many tiny frames even on an idle desktop.
    final healthy = (fps ?? 0) >= 20 && (receivedKBps ?? 0) >= 64 &&
        rttMs != null && rttMs >= 0 && rttMs <= 80 &&
        dropRate != null && dropRate >= 0 && dropRate < 1 && queueFrames == 0;
    final congested = (rttMs ?? 0) >= 150 || (dropRate ?? 0) >= 3 ||
        (queueFrames ?? 0) >= 2;
    final eligible = low ? healthy : quality == kRemoteImageQualityBalanced && congested;
    _streak = eligible ? _streak + 1 : 0;
    if (_streak < (low ? _minHealthy : 2)) return null;
    _streak = 0;
    final epoch = _epoch;
    final next = low ? kRemoteImageQualityBalanced : kRemoteImageQualityLow;
    _inFlight = true;
    try {
      final applied = await applyQuality(next);
      if (epoch != _epoch || !_applied || _userManuallyOverrode || applied != next) {
        return null;
      }
      if (!low) {
        _minHealthy = (_minHealthy * 3).clamp(8, 72);
      }
      return next;
    } catch (_) {
      return null;
    } finally {
      if (epoch == _epoch) _inFlight = false;
    }
  }

  /// Notifies once when an Android session upgrades from relay to direct UDP,
  /// always syncing the host-restored quality/FPS/TrueColor profile into UI state
  /// so manual overrides and host auto-restore never desync.
  Future<bool> handleDirectTransportUpgrade({
    required bool isAndroidPlatform,
    required bool? direct,
    required Future<void> Function() syncRestoredProfile,
    required void Function(String message) onToast,
  }) async {
    if (!isAndroidPlatform || direct == null) {
      return false;
    }
    if (direct == false) {
      _seenRelay = true;
      return false;
    }
    if (!_seenRelay || _directUpgradeNotified) {
      return false;
    }

    final epoch = _epoch;
    final hadAutoSmooth = _applied && !_userManuallyOverrode;
    _directUpgradeNotified = true;
    _transportGeneration++;
    _applied = false;

    var syncSucceeded = false;
    try {
      await syncRestoredProfile();
      syncSucceeded = true;
    } catch (_) {
      syncSucceeded = false;
    }
    if (epoch != _epoch) {
      return false;
    }
    if (hadAutoSmooth && syncSucceeded) {
      onToast(kAndroidDirectUpgradeRestoredToast);
    } else {
      onToast(kAndroidDirectUpgradeToast);
    }
    return true;
  }

  /// Evaluates transport/profile once per session and applies ephemeral smooth
  /// settings if the session is running over an Android relay above 30fps/low.
  Future<bool> evaluateAndApply({
    required bool isAndroidPlatform,
    required bool? direct,
    required String imageQuality,
    required int targetFps,
    required bool trueColor,
    required Future<void> Function() applyEphemeralSmooth,
    required void Function(String message) onToast,
  }) async {
    if (isAndroidPlatform && direct == false) {
      _seenRelay = true;
    }
    if (!isAndroidPlatform ||
        direct == null ||
        _evaluated ||
        _inFlight ||
        _userManuallyOverrode ||
        _directUpgradeNotified) {
      return false;
    }
    if (direct == true) {
      _evaluated = true;
      return false;
    }
    if (!shouldApplyAndroidRelaySmooth(
      isAndroidPlatform: isAndroidPlatform,
      direct: direct,
      imageQuality: imageQuality,
      targetFps: targetFps,
      trueColor: trueColor,
    )) {
      _evaluated = true;
      return false;
    }

    final epoch = _epoch;
    final transportGen = _transportGeneration;
    _inFlight = true;
    try {
      await applyEphemeralSmooth();
      if (epoch != _epoch ||
          transportGen != _transportGeneration ||
          _userManuallyOverrode ||
          _directUpgradeNotified) {
        return false;
      }
      _applied = true;
      _canRecover = imageQuality == kRemoteImageQualityBalanced ||
          imageQuality == kRemoteImageQualityBest;
      _evaluated = true;
      onToast(kAndroidRelayAutoSmoothToast);
      return true;
    } catch (_) {
      return false;
    } finally {
      if (epoch == _epoch) {
        _inFlight = false;
      }
    }
  }
}
