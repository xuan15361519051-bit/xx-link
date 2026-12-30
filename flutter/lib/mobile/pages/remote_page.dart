import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/widgets/floating_mouse.dart';
import 'package:flutter_hbb/mobile/widgets/floating_mouse_widgets.dart';
import 'package:flutter_hbb/mobile/widgets/gesture_help.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_keyboard_visibility/flutter_keyboard_visibility.dart';
import 'package:flutter_svg/svg.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../common.dart';
import '../../common/widgets/overlay.dart';
import '../../common/widgets/dialog.dart';
import '../../common/widgets/remote_input.dart';
import '../../models/input_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../models/shortcut_model.dart';
import '../../utils/image.dart';
import '../widgets/dialog.dart';
import '../widgets/custom_scale_widget.dart';
import '../../desklink/android_pointer_engine.dart';
import '../../desklink/android_relay_smooth.dart';
import '../../desklink/android_remote_rail.dart';
import '../../desklink/android_shortcut_bar.dart';
import '../../desklink/android_touch_viewport.dart';
import '../../desklink/android_virtual_mouse_bar.dart';
import '../../desklink/android_virtual_pc_keyboard.dart';
import '../../desklink/coding_toolbar.dart';
import '../../desklink/desklink_account_store.dart';
import '../../desklink/desklink_connection_stage.dart';
import '../../desklink/desklink_display_fit.dart';
import '../../desklink/desklink_relay_notice.dart';
import '../../desklink/desklink_control_center.dart'
    show DeskLinkResolutionOption;
import '../../desklink/desklink_glass.dart';
import '../../desklink/desklink_motion.dart';
import '../../desklink/desklink_tailscale.dart';
import '../../desklink/desklink_theme.dart';
import '../../desklink/prompt_sender_sheet.dart';
import '../../desklink/android_viewport_map.dart';
import '../../desklink/session_metrics_hud.dart';
import '../../desktop/pages/remote_tab_page.dart'
    show DeskLinkSwitchStatusCapsule;

final initText = '1' * 1024;
const String kAndroidImeSentinelChar = '\u200B';
final String androidImeInitText = kAndroidImeSentinelChar * 128;

// Workaround for Android (default input method, Microsoft SwiftKey keyboard) when using physical keyboard.
// When connecting a physical keyboard, `KeyEvent.physicalKey.usbHidUsage` are wrong is using Microsoft SwiftKey keyboard.
// https://github.com/flutter/flutter/issues/159384
// https://github.com/flutter/flutter/issues/159383
void _disableAndroidSoftKeyboard({bool? isKeyboardVisible}) {
  if (isAndroid) {
    if (isKeyboardVisible != true) {
      // `enable_soft_keyboard` will be set to `true` when clicking the keyboard icon, in `openKeyboard()`.
      gFFI.invokeMethod("enable_soft_keyboard", false);
    }
  }
}

bool handleMobileLocalKeyEvent(KeyEvent event,
    {required bool remoteFocused, required InputModel inputModel}) {
  if (event is KeyUpEvent && inputModel.isViewOnly) {
    // View-only skips normal modifier cleanup; stale physical keys would
    // otherwise look like touch selections in the input helper.
    inputModel.handleKeyUpEventModifiers(event);
  }
  if (!remoteFocused &&
      event is KeyUpEvent &&
      const [
        PhysicalKeyboardKey.controlLeft,
        PhysicalKeyboardKey.controlRight,
        PhysicalKeyboardKey.altLeft,
        PhysicalKeyboardKey.altRight,
        PhysicalKeyboardKey.shiftLeft,
        PhysicalKeyboardKey.shiftRight,
        PhysicalKeyboardKey.metaLeft,
        PhysicalKeyboardKey.metaRight,
      ].contains(event.physicalKey)) {
    // Local UI may consume key-ups while the remote input path still owns
    // the modifiers pressed before focus moved.
    inputModel.handleKeyEvent(event);
  }
  return false;
}

/// Computes the baseline scale that fits the remote display inside [canvas].
double computeCanvasFitScale(CanvasModel canvas) {
  final style = canvas.viewStyle.style;
  if (style == kRemoteViewStyleOriginal) {
    return kIgnoreDpi && canvas.devicePixelRatio > 0
        ? 1.0 / canvas.devicePixelRatio
        : 1.0;
  }
  final dw = canvas.getDisplayWidth();
  final dh = canvas.getDisplayHeight();
  final effectiveWidth = canvas.androidEffectiveViewportWidth;
  if (effectiveWidth > 0 &&
      canvas.size.height > 0 &&
      dw > 0 &&
      dh > 0) {
    final sx = effectiveWidth / dw;
    final sy = canvas.size.height / dh;
    return sx < sy ? sx : sy;
  }
  final viewScale = canvas.viewStyle.scale;
  if (style == kRemoteViewStyleAdaptive &&
      viewScale > 0 &&
      viewScale.isFinite) {
    return viewScale;
  }
  return 1.0;
}

/// Returns true when [canvas] has been zoomed or panned away from its fit view.
bool isCanvasZoomedOrPanned(CanvasModel canvas) {
  final dw = canvas.getDisplayWidth();
  final dh = canvas.getDisplayHeight();
  final effectiveWidth = canvas.androidEffectiveViewportWidth;
  if (effectiveWidth <= 0 ||
      canvas.size.height <= 0 ||
      dw <= 0 ||
      dh <= 0 ||
      canvas.scale <= 0 ||
      !canvas.scale.isFinite) {
    return false;
  }
  final fitScale = computeCanvasFitScale(canvas);
  if ((canvas.scale - fitScale).abs() > 0.015) {
    return true;
  }
  final scaledW = dw * canvas.scale;
  final scaledH = dh * canvas.scale;
  if (scaledW <= effectiveWidth + 1.0 &&
      scaledH <= canvas.size.height + 1.0) {
    final expectedX = (effectiveWidth - scaledW) / 2;
    final expectedY = (canvas.size.height - scaledH) / 2;
    if ((canvas.x - expectedX).abs() > 4.0 ||
        (canvas.y - expectedY).abs() > 4.0) {
      return true;
    }
  } else if (canvas.isMobileCanvasChanged) {
    return true;
  }
  return false;
}

/// Snaps [canvas] cleanly back to the full fit view and clears mobile pan state.
void resetCanvasViewportToFit(CanvasModel canvas) {
  canvas.isMobileCanvasChanged = false;
  canvas.reset();
}

/// Computes a popup menu anchor [RelativeRect] from [anchorKey]'s rendered bounds.
RelativeRect computeAnchoredMenuPosition(
  BuildContext context,
  GlobalKey? anchorKey,
) {
  final overlay =
      Overlay.maybeOf(context)?.context.findRenderObject() as RenderBox?;
  final anchor =
      anchorKey?.currentContext?.findRenderObject() as RenderBox?;
  if (overlay != null &&
      overlay.hasSize &&
      anchor != null &&
      anchor.hasSize) {
    final topLeft = anchor.localToGlobal(Offset.zero, ancestor: overlay);
    final bottomRight = anchor.localToGlobal(
      anchor.size.bottomRight(Offset.zero),
      ancestor: overlay,
    );
    return RelativeRect.fromRect(
      Rect.fromPoints(topLeft, bottomRight),
      Offset.zero & overlay.size,
    );
  }
  final size = MediaQuery.of(context).size;
  return RelativeRect.fromLTRB(
    (size.width - 200).clamp(16.0, size.width),
    (size.height - 64).clamp(16.0, size.height),
    16.0,
    56.0,
  );
}

class NonIOSSoftKeyboardDiff {
  final int backspaceCount;
  final String insertedText;
  final String nextValue;
  final bool resetBuffer;

  const NonIOSSoftKeyboardDiff({
    required this.backspaceCount,
    required this.insertedText,
    required this.nextValue,
    this.resetBuffer = false,
  });
}

/// Computes surrogate-safe common-prefix edits for non-iOS soft keyboard input.
///
/// Returns `null` while an IME composing range is active so pinyin/kana
/// candidates are committed cleanly instead of sending intermediate keystrokes.
NonIOSSoftKeyboardDiff? computeNonIOSSoftKeyboardDiff({
  required String oldValue,
  required String newValue,
  bool isComposing = false,
  int selectionOffset = -1,
}) {
  if (isComposing) {
    return null;
  }
  final oldHasSentinel = oldValue.startsWith(kAndroidImeSentinelChar);
  final newHasSentinel = newValue.startsWith(kAndroidImeSentinelChar);
  if (!oldHasSentinel && newHasSentinel) {
    return NonIOSSoftKeyboardDiff(
      backspaceCount: 0,
      insertedText: newValue.replaceAll(kAndroidImeSentinelChar, ''),
      nextValue: newValue,
      resetBuffer: false,
    );
  }

  var effectiveOld = oldValue;
  if (oldHasSentinel && !newHasSentinel) {
    var sentinelPrefixLen = 0;
    while (sentinelPrefixLen < oldValue.length &&
        oldValue[sentinelPrefixLen] == kAndroidImeSentinelChar) {
      sentinelPrefixLen++;
    }
    final realOld = oldValue.substring(sentinelPrefixLen);
    if (newValue.isEmpty && realOld.isEmpty) {
      return NonIOSSoftKeyboardDiff(
        backspaceCount: sentinelPrefixLen >= 16 ? 0 : sentinelPrefixLen,
        insertedText: '',
        nextValue: androidImeInitText,
        resetBuffer: true,
      );
    }
    effectiveOld = realOld;
  }

  var common = 0;
  final minLen = effectiveOld.length < newValue.length
      ? effectiveOld.length
      : newValue.length;
  while (common < minLen &&
      effectiveOld.codeUnitAt(common) == newValue.codeUnitAt(common)) {
    common++;
  }
  if (common > 0 && common < effectiveOld.length && common < newValue.length) {
    final prevUnit = effectiveOld.codeUnitAt(common - 1);
    if (prevUnit >= 0xD800 && prevUnit <= 0xDBFF) {
      common--;
    }
  }

  final deleted = effectiveOld.substring(common);
  final inserted =
      newValue.substring(common).replaceAll(kAndroidImeSentinelChar, '');
  var backspaces = deleted.runes.length;
  if (inserted.isEmpty &&
      deleted.length >= 16 &&
      deleted.replaceAll(kAndroidImeSentinelChar, '').isEmpty) {
    backspaces = 0;
  }

  const pairedPunctuations = <String>{
    '""',
    '()',
    '[]',
    '<>',
    '{}',
    '”“',
    '《》',
    '（）',
    '【】',
  };
  final isPairedInsert = effectiveOld.isNotEmpty &&
      inserted.length == 2 &&
      pairedPunctuations.contains(inserted);
  final caretInsideText =
      selectionOffset >= 0 && selectionOffset < newValue.length;
  final lowSentinel = !newHasSentinel || newValue.length < 32;
  final resetBuffer = isPairedInsert || caretInsideText || lowSentinel;

  return NonIOSSoftKeyboardDiff(
    backspaceCount: backspaces,
    insertedText: inserted,
    nextValue: resetBuffer ? androidImeInitText : newValue,
    resetBuffer: resetBuffer,
  );
}

/// Formats localized Chinese Android connection transport copy without raw suffixes.
String formatAndroidConnectionLabel({
  required bool secure,
  required bool direct,
  required String streamType,
}) {
  final isTailscale = streamType.toLowerCase().contains('tailscale');
  if (direct && isTailscale) {
    return secure ? '已加密 · Tailscale 直连' : '隐私安全状态良好 · Tailscale 直连';
  }
  final securityLabel = secure ? '已加密' : '未加密';
  if (direct) {
    return '$securityLabel · 点对点直连';
  }
  return '$securityLabel · 中继转发';
}

/// Returns concise localized gesture instructions for Android [touchMode].
@visibleForTesting
String resolveAndroidGestureHintText({required bool touchMode}) {
  return touchMode
      ? '轻点点击 · 长按右键 · 单指拖动 · 双指缩放'
      : '单指滑动移光标 · 轻点左键 · 长按拖拽 · 双指右键/滚轮';
}

/// Resolves the current remote display resolution for Android drawer controls.
@visibleForTesting
DeskLinkResolutionOption? resolveAndroidCurrentResolution({
  required int currentDisplay,
  required Rect? displayRect,
  required Display? display,
  double displayScale = 1.0,
}) {
  if (currentDisplay == kAllDisplayValue) return null;
  if (displayRect != null) {
    final safeScale =
        displayScale > 0 && displayScale.isFinite ? displayScale : 1.0;
    final w = (displayRect.width / safeScale).round();
    final h = (displayRect.height / safeScale).round();
    if (w > 0 && h > 0) {
      return DeskLinkResolutionOption(w, h);
    }
  }
  if (display != null && display.width > 0 && display.height > 0) {
    final safeScale = display.scale > 0 && display.scale.isFinite
        ? display.scale
        : (displayScale > 0 && displayScale.isFinite ? displayScale : 1.0);
    final w = (display.width / safeScale).round();
    final h = (display.height / safeScale).round();
    if (w > 0 && h > 0) {
      return DeskLinkResolutionOption(w, h);
    }
  }
  return null;
}

/// Resolves the host display's original resolution if available and supported.
@visibleForTesting
DeskLinkResolutionOption? resolveAndroidOriginalResolution({
  required int currentDisplay,
  required Display? display,
  required List<Resolution> supportedResolutions,
}) {
  if (currentDisplay == kAllDisplayValue || display == null) return null;
  if (!display.isOriginalResolutionSet) return null;
  if (display.originalWidth <= 0 || display.originalHeight <= 0) return null;
  if (!display.isVirtualDisplayResolution &&
      !supportedResolutions.any((r) =>
          r.width == display.originalWidth &&
          r.height == display.originalHeight)) {
    return null;
  }
  return DeskLinkResolutionOption(
    display.originalWidth,
    display.originalHeight,
  );
}

/// Converts peer-reported [resolutions] into valid [DeskLinkResolutionOption] entries.
@visibleForTesting
List<DeskLinkResolutionOption> buildAndroidSupportedResolutions(
  List<Resolution> resolutions,
) {
  if (resolutions.isEmpty) {
    return const <DeskLinkResolutionOption>[];
  }
  return <DeskLinkResolutionOption>[
    for (final r in resolutions)
      if (r.width > 0 && r.height > 0)
        DeskLinkResolutionOption(r.width, r.height),
  ];
}

/// Resolves the best remote resolution matching the Android viewport aspect
/// ratio and physical pixel density within host display capabilities.
@visibleForTesting
DeskLinkResolutionOption? resolveAndroidFitLocalResolution({
  required int currentDisplay,
  required Size localLogicalSize,
  required double devicePixelRatio,
  required bool isVirtualDisplayResolution,
  required List<Resolution> supportedResolutions,
}) {
  if (currentDisplay == kAllDisplayValue) return null;
  return matchRemoteDisplay(
    viewport: localLogicalSize,
    devicePixelRatio: devicePixelRatio,
    virtual: isVirtualDisplayResolution,
    supported: supportedResolutions,
    limitTo4k: true,
  );
}

/// Non-intrusive top-center matte dark gesture hint capsule for Android
/// remote sessions.
class AndroidGestureHintCapsule extends StatelessWidget {
  static const Key capsuleKey = ValueKey('android-gesture-hint-capsule');

  final String text;
  final bool touchMode;

  const AndroidGestureHintCapsule({
    super.key,
    required this.text,
    this.touchMode = false,
  });

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: true,
      child: Container(
        key: key == capsuleKey ? null : capsuleKey,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: const Color(0xE622242A),
          borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
          boxShadow: const [
            BoxShadow(
              color: Color(0x40000000),
              blurRadius: 10,
              offset: Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              touchMode ? Icons.touch_app_rounded : Icons.mouse_rounded,
              size: 14,
              color: const Color(0xFF3B82F6),
            ),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: DeskLinkTypeScale.caption(
                  context,
                  color: DeskLinkTheme.darkTextPrimary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AndroidPinchZoomBadge extends StatelessWidget {
  final String label;

  const _AndroidPinchZoomBadge({
    super.key,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6.5),
      decoration: BoxDecoration(
        color: const Color(0xE622242A),
        borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
        boxShadow: const [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.zoom_in_rounded,
            size: 14,
            color: Color(0xFF3B82F6),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: DeskLinkTypeScale.caption(
              context,
              color: DeskLinkTheme.darkTextPrimary,
              fontWeight: FontWeight.w600,
              tabular: true,
            ),
          ),
        ],
      ),
    );
  }
}

class _AndroidWeakNetworkQuickPill extends StatelessWidget {
  final VoidCallback onSwitchToLow;
  final VoidCallback onDismiss;

  const _AndroidWeakNetworkQuickPill({
    super.key,
    required this.onSwitchToLow,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.only(left: 12, right: 6, top: 5.5, bottom: 5.5),
      decoration: BoxDecoration(
        color: const Color(0xE622242A),
        borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
        boxShadow: const [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            key: const ValueKey('android-weak-network-switch-action'),
            behavior: HitTestBehavior.opaque,
            onTap: onSwitchToLow,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 1.5, horizontal: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.network_check_rounded,
                    size: 14,
                    color: DeskLinkTheme.warningColor,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '画面卡顿 · 切流畅档',
                    style: DeskLinkTypeScale.caption(
                      context,
                      color: DeskLinkTheme.darkTextPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            key: const ValueKey('android-weak-network-dismiss'),
            behavior: HitTestBehavior.opaque,
            onTap: onDismiss,
            child: const Padding(
              padding: EdgeInsets.all(4),
              child: Icon(
                Icons.close_rounded,
                size: 14,
                color: DeskLinkTheme.darkTextMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

const String kAndroidLastKeyboardWasPcOptionKey = 'android-last-kbd-pc';
const bool defaultAndroidCursorHaloEnabled = false;

/// Resolves the effective bottom occlusion across Android system IME and the
/// floating PC virtual keyboard so pan clamping and auto-pan stay unified.
double resolveAndroidBottomOcclusion({
  required bool systemImeVisible,
  required double systemImeInset,
  required bool promptSheetOpen,
  required bool pcKeyboardVisible,
  required double pcKeyboardHeight,
}) {
  final systemImeOcclusion = (systemImeVisible &&
          !promptSheetOpen &&
          systemImeInset.isFinite &&
          systemImeInset > 0)
      ? systemImeInset + kAndroidKeyboardAccessoryHeight
      : 0.0;
  final pcKbdOcclusion = (pcKeyboardVisible &&
          pcKeyboardHeight.isFinite &&
          pcKeyboardHeight > 0)
      ? pcKeyboardHeight
      : 0.0;
  return math.max(systemImeOcclusion, pcKbdOcclusion);
}
const String kAndroidPointerSensitivityOptionKey = 'android-pointer-sensitivity';
const String kAndroidPointerAccelerationOptionKey =
    'android-pointer-acceleration';
const String kAndroidWheelSensitivityOptionKey = 'android-wheel-sensitivity';
const String kAndroidCursorSizeOptionKey = 'android-cursor-size';
const String kAndroidCursorHaloOptionKey = 'android-cursor-halo';
const String kAndroidTapRippleOptionKey = 'android-tap-ripple';
const String kAndroidTouchSingleModeOptionKey =
    'android-touch-single-finger-mode';
const String kAndroidTouchTwoModeOptionKey = 'android-touch-two-finger-mode';

/// Guards non-iOS soft-keyboard sentinel resets and deduplicates Backspace / Enter
/// events that fire on both `onKeyEvent` and `onChanged` within 40ms.
class AndroidImeInputGuard {
  static const Duration kDeduplicationWindow = Duration(milliseconds: 40);

  final DateTime Function() _clock;
  int _resetGeneration = 0;
  bool _isResettingImeBuffer = false;
  DateTime? _lastHardwareBackspaceAt;
  DateTime? _lastHardwareEnterAt;
  DateTime? _lastImeBackspaceAt;
  DateTime? _lastImeEnterAt;

  AndroidImeInputGuard({DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  bool get isResettingImeBuffer => _isResettingImeBuffer;
  int get resetGeneration => _resetGeneration;

  int beginBufferReset() {
    _resetGeneration++;
    _isResettingImeBuffer = true;
    return _resetGeneration;
  }

  void endBufferReset(int generation) {
    if (_resetGeneration == generation) {
      _isResettingImeBuffer = false;
    }
  }

  T runBufferReset<T>(T Function() action) {
    final gen = beginBufferReset();
    try {
      return action();
    } finally {
      endBufferReset(gen);
    }
  }

  bool _isWithinWindow(DateTime? recordedAt, DateTime now) {
    if (recordedAt == null) return false;
    final delta = now.difference(recordedAt);
    return !delta.isNegative && delta <= kDeduplicationWindow;
  }

  void recordHardwareKey(String keyName) {
    final now = _clock();
    if (keyName == 'VK_BACK') {
      _lastHardwareBackspaceAt = now;
    } else if (keyName == 'VK_RETURN') {
      _lastHardwareEnterAt = now;
    }
  }

  void recordImeKey(String keyName) {
    final now = _clock();
    if (keyName == 'VK_BACK') {
      _lastImeBackspaceAt = now;
    } else if (keyName == 'VK_RETURN') {
      _lastImeEnterAt = now;
    }
  }

  bool shouldSuppressImeKey(String keyName) {
    final now = _clock();
    if (keyName == 'VK_BACK') {
      if (_isWithinWindow(_lastHardwareBackspaceAt, now)) {
        _lastHardwareBackspaceAt = null;
        return true;
      }
      _lastHardwareBackspaceAt = null;
    } else if (keyName == 'VK_RETURN') {
      if (_isWithinWindow(_lastHardwareEnterAt, now)) {
        _lastHardwareEnterAt = null;
        return true;
      }
      _lastHardwareEnterAt = null;
    }
    return false;
  }

  bool shouldSuppressHardwareKey(String keyName) {
    final now = _clock();
    if (keyName == 'VK_BACK') {
      if (_isWithinWindow(_lastImeBackspaceAt, now)) {
        _lastImeBackspaceAt = null;
        return true;
      }
      _lastImeBackspaceAt = null;
    } else if (keyName == 'VK_RETURN') {
      if (_isWithinWindow(_lastImeEnterAt, now)) {
        _lastImeEnterAt = null;
        return true;
      }
      _lastImeEnterAt = null;
    }
    return false;
  }

  void reset() {
    _resetGeneration++;
    _isResettingImeBuffer = false;
    _lastHardwareBackspaceAt = null;
    _lastHardwareEnterAt = null;
    _lastImeBackspaceAt = null;
    _lastImeEnterAt = null;
  }
}

/// Builds the hidden soft-keyboard host constrained inside a `0x0` [Positioned]
/// so an enclosing `StackFit.expand` never stretches the `TextFormField` over
/// the remote viewport.
Widget buildHiddenSoftKeyboardPositioned({
  required bool visible,
  required FocusNode focusNode,
  required TextEditingController controller,
  required FocusOnKeyEventCallback onKeyEvent,
  required ValueChanged<String> onChanged,
}) {
  return Positioned(
    left: 0,
    top: 0,
    width: 0,
    height: 0,
    child: ExcludeSemantics(
      child: IgnorePointer(
        child: Opacity(
          opacity: 0,
          child: !visible
              ? const SizedBox.shrink()
              : Focus(
                  canRequestFocus: false,
                  onKeyEvent: onKeyEvent,
                  child: TextFormField(
                    textInputAction: TextInputAction.newline,
                    autocorrect: false,
                    // Flutter 3.16.9 Android.
                    // `enableSuggestions` causes secure keyboard to be shown.
                    // https://github.com/flutter/flutter/issues/139143
                    // https://github.com/flutter/flutter/issues/146540
                    // enableSuggestions: false,
                    autofocus: true,
                    focusNode: focusNode,
                    maxLines: null,
                    controller: controller,
                    enableInteractiveSelection: false,
                    showCursor: false,
                    decoration: const InputDecoration.collapsed(hintText: null),
                    // trick way to make backspace work always
                    keyboardType: TextInputType.multiline,
                    // `onChanged` may be called depending on the input method if this widget is wrapped in
                    // `Focus(onKeyEvent: ..., child: ...)`
                    // For `Backspace` button in the soft keyboard:
                    // en/fr input method:
                    //      1. The button will not trigger `onKeyEvent` if the text field is not empty.
                    //      2. The button will trigger `onKeyEvent` if the text field is empty.
                    // ko/zh/ja input method: the button will trigger `onKeyEvent`
                    //                     and the event will not popup if `KeyEventResult.handled` is returned.
                    onChanged: onChanged,
                  ).workaroundFreezeLinuxMint(),
                ),
        ),
      ),
    ),
  );
}

class _AndroidImeInsetObserver extends StatelessWidget {
  final ValueChanged<double> onBottomInsetChanged;

  const _AndroidImeInsetObserver({required this.onBottomInsetChanged});

  @override
  Widget build(BuildContext context) {
    onBottomInsetChanged(MediaQuery.viewInsetsOf(context).bottom);
    return const SizedBox.shrink();
  }
}

class _AndroidPointerFeedbackState {
  Offset? ripplePos;
  int rippleToken = 0;
  Offset? longPressHaloPos;
  Offset? touchProgressPos;
  double touchProgress = 0.0;
}

class _AndroidPointerFeedbackController extends ChangeNotifier {
  final _AndroidPointerFeedbackState state = _AndroidPointerFeedbackState();

  void triggerTapRipple(Offset localPos) {
    state.ripplePos = localPos;
    state.rippleToken++;
    notifyListeners();
  }

  void setLongPressHalo(Offset localPos, bool active) {
    state.longPressHaloPos = active ? localPos : null;
    notifyListeners();
  }

  void setTouchLongPressProgress(Offset localPos, double progress) {
    if (progress <= 0.0) {
      if (state.touchProgressPos == null && state.touchProgress == 0.0) {
        return;
      }
      state.touchProgressPos = null;
      state.touchProgress = 0.0;
    } else {
      state.touchProgressPos = localPos;
      state.touchProgress = progress.clamp(0.0, 1.0).toDouble();
    }
    notifyListeners();
  }

  void clear() {
    state.ripplePos = null;
    state.longPressHaloPos = null;
    state.touchProgressPos = null;
    state.touchProgress = 0.0;
    notifyListeners();
  }
}

class _AndroidPointerFeedbackOverlay extends StatefulWidget {
  final _AndroidPointerFeedbackController controller;

  const _AndroidPointerFeedbackOverlay({required this.controller});

  @override
  State<_AndroidPointerFeedbackOverlay> createState() =>
      _AndroidPointerFeedbackOverlayState();
}

class _AndroidPointerFeedbackOverlayState
    extends State<_AndroidPointerFeedbackOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _rippleAnim;
  int _lastRippleToken = 0;

  @override
  void initState() {
    super.initState();
    _rippleAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    );
    widget.controller.addListener(_onFeedbackChanged);
  }

  @override
  void didUpdateWidget(covariant _AndroidPointerFeedbackOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onFeedbackChanged);
      widget.controller.addListener(_onFeedbackChanged);
    }
  }

  void _onFeedbackChanged() {
    if (!mounted) return;
    final token = widget.controller.state.rippleToken;
    if (token != _lastRippleToken) {
      _lastRippleToken = token;
      _rippleAnim.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onFeedbackChanged);
    _rippleAnim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([widget.controller, _rippleAnim]),
      builder: (context, _) {
        final s = widget.controller.state;
        final showRipple = s.ripplePos != null && _rippleAnim.isAnimating;
        final showHalo = s.longPressHaloPos != null;
        final showTouchProgress =
            s.touchProgressPos != null && s.touchProgress > 0.0;
        if (!showRipple && !showHalo && !showTouchProgress) {
          return const SizedBox.shrink();
        }
        return CustomPaint(
          painter: AndroidPointerFeedbackPainter(
            ripplePos: showRipple ? s.ripplePos : null,
            rippleT: _rippleAnim.value,
            longPressHaloPos: s.longPressHaloPos,
            touchProgressPos: showTouchProgress ? s.touchProgressPos : null,
            touchProgress: s.touchProgress,
          ),
        );
      },
    );
  }
}

class AndroidPointerFeedbackPainter extends CustomPainter {
  final Offset? ripplePos;
  final double rippleT;
  final Offset? longPressHaloPos;
  final Offset? touchProgressPos;
  final double touchProgress;

  const AndroidPointerFeedbackPainter({
    required this.ripplePos,
    required this.rippleT,
    required this.longPressHaloPos,
    required this.touchProgressPos,
    required this.touchProgress,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (ripplePos != null) {
      final t = Curves.easeOutCubic.transform(rippleT.clamp(0.0, 1.0));
      final radius = ui.lerpDouble(4.0, 14.0, t)!;
      final alpha = (1.0 - t).clamp(0.0, 1.0);
      final stroke = Paint()
        ..color = Colors.white.withOpacity(0.35 * alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2;
      canvas.drawCircle(ripplePos!, radius, stroke);
    }

    if (longPressHaloPos != null) {
      final center = longPressHaloPos!;
      final ringPaint = Paint()
        ..color = const Color(0x8060A5FA)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4;
      canvas.drawCircle(center, 14.0, ringPaint);
    }

    if (touchProgressPos != null && touchProgress > 0.0) {
      final center = touchProgressPos!;
      final arcPaint = Paint()
        ..color = const Color(0xCC3B82F6)
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 1.8;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: 16.0),
        -math.pi / 2,
        2 * math.pi * touchProgress.clamp(0.0, 1.0),
        false,
        arcPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant AndroidPointerFeedbackPainter oldDelegate) {
    return oldDelegate.ripplePos != ripplePos ||
        oldDelegate.rippleT != rippleT ||
        oldDelegate.longPressHaloPos != longPressHaloPos ||
        oldDelegate.touchProgressPos != touchProgressPos ||
        oldDelegate.touchProgress != touchProgress;
  }
}

class RemotePage extends StatefulWidget {
  RemotePage(
      {Key? key,
      required this.id,
      this.loginMethod = '',
      this.password,
      this.isSharedPassword,
      this.forceRelay,
      this.viewOnly = false})
      : super(key: key);

  final String id;
  final String loginMethod;
  final String? password;
  final bool? isSharedPassword;
  final bool? forceRelay;
  final bool viewOnly;

  @override
  State<RemotePage> createState() => _RemotePageState(id);
}

class _RemotePageState extends State<RemotePage>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  Timer? _timer;
  Timer? _orientationTimer;
  bool _showBar = !isAndroid && !isWebDesktop;
  bool _showGestureHelp = false;
  String _value = isIOS ? initText : androidImeInitText;
  Orientation? _currentOrientation;
  final _uniqueKey = UniqueKey();
  Timer? _iosKeyboardWorkaroundTimer;
  Widget? _cachedMobileVideoLayer;
  Widget? _cachedDesktopVideoLayer;

  final _blockableOverlayState = BlockableOverlayState();

  final keyboardVisibilityController = KeyboardVisibilityController();
  late final StreamSubscription<bool> keyboardSubscription;
  final FocusNode _mobileFocusNode = FocusNode();
  final FocusNode _physicalFocusNode = FocusNode();
  var _showEdit = false; // use soft keyboard

  final CodingModifierController _codingModifierController =
      CodingModifierController();
  final GlobalKey _mobileBodyStackKey = GlobalKey();
  final GlobalKey _moreActionsButtonKey = GlobalKey();
  bool _landscapeLocked = isAndroid;
  bool _railCollapsed = false;
  bool _operationsDrawerOpen = false;
  bool _androidAudioMuted = false;
  String _androidImageQuality = kRemoteImageQualityBalanced;
  int _androidCustomImageQuality = 80;
  bool _androidTrueColor = false;
  bool _androidForceRelay = false;
  bool _codingKeyboardExpanded = false;
  String _androidViewStyle = kRemoteViewStyleAdaptive;
  double _sessionTrafficBytes = 0.0;
  DateTime? _lastTrafficSampleAt;
  String? _lastTrafficSpeedText;
  bool _promptSheetOpen = false;
  bool _closeDialogOpen = false;
  String? _lastSentPrompt;
  Rect? _codingToolbarBlockedRect;
  DateTime? _connectedAt;
  final Set<LogicalKeyboardKey> _interceptedArmedKeys = {};
  late final int _sessionGeneration;
  int _lastQualityResetSeq = 0;
  bool _forcedViewOnlyByLaunch = false;
  bool _openingKeyboard = false;
  int _openKeyboardToken = 0;
  double _lastScheduledImeOcclusion = 0.0;
  double _lastScheduledRailOcclusion = 0.0;
  bool _panOcclusionSyncScheduled = false;

  OverlayEntry? _bodyOverlayEntry;
  final GlobalKey<OverlayState> _bodyOverlayKey = GlobalKey<OverlayState>();
  bool _bodyOverlayAttached = false;

  final ValueNotifier<double> _androidImeBottomInset = ValueNotifier<double>(0.0);
  double _lastObservedImeBottomInset = 0.0;
  double _androidPcKeyboardHeight = 0.0;
  double _lastEffectiveBottomOcclusion = 0.0;
  bool _imeInsetPostFrameScheduled = false;
  double? _preImeCanvasY;
  double? _preImeCanvasScale;
  AnimationController? _imePanController;
  VoidCallback? _imePanListener;

  final AndroidImeInputGuard _imeInputGuard = AndroidImeInputGuard();
  final Set<LogicalKeyboardKey> _suppressedHardwareKeys = <LogicalKeyboardKey>{};

  bool _androidLastKeyboardWasPc = false;
  double _androidPointerSensitivity = 1.0;
  bool _androidPointerAcceleration = true;
  double _androidWheelSensitivity = 1.0;
  bool _androidInvertWheel = false;
  double _androidCursorSizeDp = 22.0;
  bool _androidCursorHaloEnabled = defaultAndroidCursorHaloEnabled;
  bool _androidTapRippleEnabled = true;
  bool _androidTouchSingleFingerPanOnly = false;
  bool _androidTouchTwoFingerPanOnly = false;
  double _androidPcKeyboardOpacity = 0.78;
  List<AndroidCustomShortcut> _androidCustomShortcuts =
      const <AndroidCustomShortcut>[];
  bool _pcKeyboardVisible = false;
  bool _virtualMouseBarVisible = false;
  bool _virtualMouseLeftHeld = false;
  bool _shortcutBarVisible = false;
  Rect? _virtualMouseBlockedRect;
  Rect? _shortcutBarBlockedRect;
  Rect? _pcKeyboardBlockedRect;
  final _AndroidPointerFeedbackController _pointerFeedbackController =
      _AndroidPointerFeedbackController();

  bool get _isCurrentSessionGeneration =>
      gFFI.sessionGeneration == _sessionGeneration;
  bool get _isPeerMacOS => gFFI.ffiModel.pi.platform == kPeerPlatformMacOS;
  bool get _canSendControl =>
      !gFFI.ffiModel.viewOnly && gFFI.ffiModel.keyboard;

  Worker? _waylandKeyboardGateWorker;
  bool _waylandKeyboardGateInitialized = false;
  final AndroidRelaySmoothController _relaySmoothController =
      AndroidRelaySmoothController();
  bool _androidSessionOptionsSynced = false;
  Worker? _androidConnectionDirectWorker;
  Worker? _connectionPiWorker;
  Worker? _connectionWaitWorker;
  final RxBool _hasReceivedFirstImage = false.obs;
  final RxBool _stageFadeCompleted = false.obs;
  final RxBool _relayRetryRequested = false.obs;
  final RxBool _isReconnecting = false.obs;
  final RxInt _reconnectAttempt = 0.obs;
  final RxInt _reconnectTick = 0.obs;
  bool _userClosing = false;
  DateTime? _reconnectStartedAt;
  Timer? _reconnectElapsedTimer;
  final RxnString _switchStatusLabel = RxnString();
  Timer? _switchCapsuleTimer;
  int? _switchExpectedWidth;
  int? _switchExpectedHeight;
  int? _switchExpectedDisplay;
  int? _switchBaselineFramePulse;
  final RxnString _gestureHintText = RxnString();
  Timer? _gestureHintTimer;
  bool _initialGestureHintShown = false;
  bool _pendingGestureHintOnOverlayClose = false;
  bool _gestureHintTouchMode = false;

  late final DesktopRemoteSamplingController _samplingController;
  double? _lastSamplingCanvasX;
  double? _lastSamplingCanvasY;
  double? _lastSamplingCanvasScale;
  final RxnString _pinchZoomBadgeLabel = RxnString();
  Timer? _pinchZoomBadgeTimer;
  DateTime? _weakNetworkConditionStartedAt;
  bool _weakNetworkPillDismissed = false;
  final RxBool _showWeakNetworkQuickPill = false.obs;

  InputModel get inputModel => gFFI.inputModel;
  SessionID get sessionId => gFFI.sessionId;

  final TextEditingController _textController =
      TextEditingController(text: isIOS ? initText : androidImeInitText);

  _RemotePageState(String id) {
    initSharedStates(id);
    gFFI.chatModel.voiceCallStatus.value = VoiceCallStatus.notStarted;
    gFFI.dialogManager.loadMobileActionsOverlayVisible();
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    if (_bodyOverlayEntry?.mounted == true &&
        SchedulerBinding.instance.schedulerPhase !=
            SchedulerPhase.persistentCallbacks) {
      _bodyOverlayEntry!.markNeedsBuild();
    }
  }

  @override
  void initState() {
    super.initState();
    if (isAndroid) {
      _loadAndroidPreferences();
      if (!isTest) {
        try {
          unawaited(
            kDeskLinkNetworkChannel
                .invokeMethod('setRemoteSessionActive', {'active': true})
                .catchError((_) {}),
          );
        } catch (_) {}
      }
      unawaited(_applyOrientationPreference());
      try {
        _androidConnectionDirectWorker = ever(
          ConnectionTypeState.find(widget.id).direct,
          (_) {
            if (!mounted || !_isCurrentSessionGeneration) return;
            unawaited(_maybeApplyAndroidRelayAutoSmooth());
          },
        );
      } catch (_) {}
    }
    gFFI.start(
      widget.id,
      loginMethod: widget.loginMethod,
      password: widget.password,
      isSharedPassword: widget.isSharedPassword,
      forceRelay: widget.forceRelay,
    );
    _sessionGeneration = gFFI.sessionGeneration;
    _lastQualityResetSeq = gFFI.qualityMonitorModel.resetSeq;
    gFFI.ffiModel.updateEventListener(sessionId, widget.id);
    inputModel.codingModifierController = _codingModifierController;
    gFFI.dialogManager.setConnectingStageHosted(true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isCurrentSessionGeneration) return;
      _enterRemoteFullscreenUi();
      gFFI.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);
    });
    WakelockManager.enable(_uniqueKey);
    _physicalFocusNode.requestFocus();
    HardwareKeyboard.instance.addHandler(_handleLocalKeyEvent);
    gFFI.inputModel.listenToMouse(true);
    gFFI.ffiModel.addListener(_onFfiModelUpdated);
    gFFI.qualityMonitorModel.addListener(_onQualityMonitorUpdated);
    gFFI.imageModel.videoFrameArrivalPulse.addListener(_onVideoFrameArrived);
    _samplingController = DesktopRemoteSamplingController();
    _lastSamplingCanvasX = gFFI.canvasModel.x;
    _lastSamplingCanvasY = gFFI.canvasModel.y;
    _lastSamplingCanvasScale = gFFI.canvasModel.scale;
    gFFI.canvasModel.addListener(_onCanvasModelUpdatedForSampling);
    gFFI.qualityMonitorModel.checkShowQualityMonitor(sessionId);
    keyboardSubscription =
        keyboardVisibilityController.onChange.listen(onSoftKeyboardChanged);
    gFFI.chatModel
        .changeCurrentKey(MessageKey(widget.id, ChatModel.clientModeID));
    _blockableOverlayState.applyFfi(gFFI);
    _connectionPiWorker = ever(
      gFFI.ffiModel.pi.isSet,
      (_) => _syncFirstFrameReadyState(),
    );
    _connectionWaitWorker = ever(
      gFFI.ffiModel.waitForFirstImage,
      (_) => _syncFirstFrameReadyState(),
    );
    _syncFirstFrameReadyState(fromInit: true);
    gFFI.imageModel.addCallbackOnFirstImage((String peerId) {
      if (!mounted || !_isCurrentSessionGeneration) return;
      _handleFirstImageArrived();
      gFFI.recordingModel
          .updateStatus(bind.sessionGetIsRecording(sessionId: gFFI.sessionId));
      if (gFFI.recordingModel.start) {
        showToast(translate('Automatically record outgoing sessions'));
      }
      _disableAndroidSoftKeyboard(
          isKeyboardVisible: keyboardVisibilityController.isVisible);
      // Seed shortcut action callbacks once the session is ready, so that
      // global keyboard shortcuts work even if the user never opens the
      // toolbar menu. The returned list is intentionally discarded — the
      // side effect of registering callbacks (inside toolbarControls) is
      // what we want here.
      if (mounted) {
        if (_connectedAt == null) {
          setState(() {
            _connectedAt = DateTime.now();
          });
        }
        gFFI.ffiModel.tryShowAndroidActionsOverlay();
        if (widget.viewOnly) {
          unawaited(_applyLaunchViewOnly());
        }
        if (isAndroid) {
          unawaited(_syncAndroidSessionOptions());
        }
        toolbarControls(context, widget.id, gFFI);
        // Mobile has no DesktopTabController, so tab-switch shortcuts will
        // log a no-handler debug line if a user binds one.
        registerSessionShortcutActions(gFFI);
        if (!isAndroid) {
          _registerMobileChatShortcut();
        }
        registerToolbarShortcuts(context, widget.id, gFFI);
      }
    });
    WidgetsBinding.instance.addObserver(this);

    inputModel.keyboardInputAllowed = true;

    // Wayland sessions may use clipboard-based text input on the controlled side.
    // Require explicit user confirmation before allowing soft-keyboard and
    // clipboard-assisted text input. Physical keyboard events are not gated here.
    _waylandKeyboardGateWorker = ever(gFFI.ffiModel.pi.isSet, (bool isSet) {
      if (isSet) {
        _initWaylandKeyboardGateIfNeeded();
        if (widget.viewOnly) {
          unawaited(_applyLaunchViewOnly());
        }
      }
    });
    if (gFFI.ffiModel.pi.isSet.value) {
      _initWaylandKeyboardGateIfNeeded();
      if (widget.viewOnly) {
        unawaited(_applyLaunchViewOnly());
      }
    }
  }

  Future<void> _applyLaunchViewOnly() async {
    if (!widget.viewOnly || !mounted || !_isCurrentSessionGeneration) return;
    try {
      final current = bind.sessionGetToggleOptionSync(
        sessionId: sessionId,
        arg: kOptionToggleViewOnly,
      );
      if (!current) {
        await bind.sessionToggleOption(
          sessionId: sessionId,
          value: kOptionToggleViewOnly,
        );
        _forcedViewOnlyByLaunch = true;
      }
      gFFI.ffiModel.setViewOnly(widget.id, true);
      _clearAllModifiersAndArmedKeys();
      if (mounted) setState(() {});
    } catch (_) {}
  }

  void _clearAllModifiersAndArmedKeys() {
    inputModel.toReleaseKeys.release(inputModel.handleKeyEvent);
    inputModel.resetModifiers();
    _codingModifierController.clearAll();
    _interceptedArmedKeys.clear();
  }

  @override
  Future<void> dispose() async {
    _userClosing = true;
    _reconnectElapsedTimer?.cancel();
    _reconnectElapsedTimer = null;
    _switchCapsuleTimer?.cancel();
    _switchCapsuleTimer = null;
    if (_isCurrentSessionGeneration) gFFI.inputModel.displaySwitchPending = false;
    _gestureHintTimer?.cancel();
    _gestureHintTimer = null;
    _pinchZoomBadgeTimer?.cancel();
    _pinchZoomBadgeTimer = null;
    gFFI.ffiModel.removeListener(_onFfiModelUpdated);
    gFFI.qualityMonitorModel.removeListener(_onQualityMonitorUpdated);
    gFFI.imageModel.videoFrameArrivalPulse.removeListener(_onVideoFrameArrived);
    gFFI.canvasModel.removeListener(_onCanvasModelUpdatedForSampling);
    _samplingController.dispose();
    if (_isCurrentSessionGeneration) {
      gFFI.dialogManager.setConnectingStageHosted(false);
    }
    HardwareKeyboard.instance.removeHandler(_handleLocalKeyEvent);
    WidgetsBinding.instance.removeObserver(this);
    _cancelOpeningKeyboard();
    _cancelImePanAnimation();
    _imePanController?.dispose();
    _imePanController = null;
    _orientationTimer?.cancel();
    _iosKeyboardWorkaroundTimer?.cancel();
    _waylandKeyboardGateWorker?.dispose();
    _androidConnectionDirectWorker?.dispose();
    _connectionPiWorker?.dispose();
    _connectionPiWorker = null;
    _connectionWaitWorker?.dispose();
    _connectionWaitWorker = null;
    if (identical(
        inputModel.codingModifierController, _codingModifierController)) {
      inputModel.codingModifierController = null;
    }
    _clearAllModifiersAndArmedKeys();
    if (_bodyOverlayEntry != null) {
      if (_bodyOverlayAttached) {
        _bodyOverlayEntry!.remove();
        _bodyOverlayAttached = false;
      }
      _bodyOverlayEntry!.dispose();
      _bodyOverlayEntry = null;
    }
    final ownsSessionAtStart = _isCurrentSessionGeneration;
    // https://github.com/flutter/flutter/issues/64935
    super.dispose();
    if (_codingToolbarBlockedRect != null) {
      gFFI.cursorModel.removeBlockedRect(_codingToolbarBlockedRect!);
      _codingToolbarBlockedRect = null;
    }
    if (_virtualMouseBlockedRect != null) {
      gFFI.cursorModel.removeBlockedRect(_virtualMouseBlockedRect!);
      _virtualMouseBlockedRect = null;
    }
    if (_shortcutBarBlockedRect != null) {
      gFFI.cursorModel.removeBlockedRect(_shortcutBarBlockedRect!);
      _shortcutBarBlockedRect = null;
    }
    if (_pcKeyboardBlockedRect != null) {
      gFFI.cursorModel.removeBlockedRect(_pcKeyboardBlockedRect!);
      _pcKeyboardBlockedRect = null;
    }
    _androidImeBottomInset.dispose();
    _pointerFeedbackController.dispose();
    _codingModifierController.dispose();
    _textController.dispose();
    _mobileFocusNode.dispose();
    _physicalFocusNode.dispose();
    WakelockManager.disable(_uniqueKey);
    await keyboardSubscription.cancel();
    if (isAndroid) {
      if (!isTest) {
        try {
          unawaited(
            kDeskLinkNetworkChannel
                .invokeMethod('setRemoteSessionActive', {'active': false})
                .catchError((_) {}),
          );
        } catch (_) {}
      }
      unawaited(gFFI.invokeMethod("enable_soft_keyboard", true));
    }
    if (!ownsSessionAtStart || !_isCurrentSessionGeneration) {
      if (widget.id != gFFI.id) {
        removeSharedStates(widget.id);
      }
      return;
    }
    if (_forcedViewOnlyByLaunch) {
      _forcedViewOnlyByLaunch = false;
      try {
        if (bind.sessionGetToggleOptionSync(
            sessionId: sessionId, arg: kOptionToggleViewOnly)) {
          await bind.sessionToggleOption(
              sessionId: sessionId, value: kOptionToggleViewOnly);
        }
      } catch (_) {}
    }
    if (isAndroid) {
      unawaited(SystemChrome.setPreferredOrientations([]));
    }
    gFFI.dialogManager.hideMobileActionsOverlay(store: false);
    gFFI.inputModel.listenToMouse(false);
    gFFI.cursorModel.disposeImages();
    clearWaylandKeyboardPromptSuppressedForConnection(sessionId.toString());
    inputModel.keyboardInputAllowed = true;
    await gFFI.close(expectedGeneration: _sessionGeneration);
    if (!_isCurrentSessionGeneration) {
      if (widget.id != gFFI.id) {
        removeSharedStates(widget.id);
      }
      return;
    }
    gFFI.imageModel.disposeImage();
    gFFI.dialogManager.dismissAll();
    if (isAndroid) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
          overlays: SystemUiOverlay.values);
    }
    if (!_isCurrentSessionGeneration) {
      if (widget.id != gFFI.id) {
        removeSharedStates(widget.id);
      }
      return;
    }
    removeSharedStates(widget.id);
    // `on_voice_call_closed` should be called when the connection is ended.
    // The inner logic of `on_voice_call_closed` will check if the voice call is active.
    // Only one client is considered here for now.
    gFFI.chatModel.onVoiceCallClosed("End connection");
  }

  @override
  void didUpdateWidget(covariant RemotePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      _cachedMobileVideoLayer = null;
      _cachedDesktopVideoLayer = null;
      _connectedAt = null;
      _lastSentPrompt = null;
      _operationsDrawerOpen = false;
      _railCollapsed = false;
      _androidAudioMuted = false;
      _androidForceRelay = false;
      _codingKeyboardExpanded = false;
      _forcedViewOnlyByLaunch = false;
      _sessionTrafficBytes = 0.0;
      _lastTrafficSampleAt = null;
      _lastTrafficSpeedText = null;
      _lastScheduledImeOcclusion = 0.0;
      _lastScheduledRailOcclusion = 0.0;
      _lastObservedImeBottomInset = 0.0;
      _androidPcKeyboardHeight = 0.0;
      _lastEffectiveBottomOcclusion = 0.0;
      _androidImeBottomInset.value = 0.0;
      _preImeCanvasY = null;
      _preImeCanvasScale = null;
      _pcKeyboardVisible = false;
      _virtualMouseBarVisible = false;
      _virtualMouseLeftHeld = false;
      _shortcutBarVisible = false;
      _cancelOpeningKeyboard();
      _cancelImePanAnimation();
      _imeInputGuard.reset();
      _suppressedHardwareKeys.clear();
      _pointerFeedbackController.clear();
      _updateVirtualMouseBlockedRect(null);
      _updateShortcutBarBlockedRect(null);
      _updatePcKeyboardBlockedRect(null);
      _relaySmoothController.reset();
      _androidSessionOptionsSynced = false;
      _userClosing = false;
      _initialGestureHintShown = false;
      _clearAndroidSwitchCapsule();
      _clearAndroidGestureHint(clearPending: true);
      _pinchZoomBadgeTimer?.cancel();
      _pinchZoomBadgeTimer = null;
      _pinchZoomBadgeLabel.value = null;
      _weakNetworkConditionStartedAt = null;
      _weakNetworkPillDismissed = false;
      _showWeakNetworkQuickPill.value = false;
      _lastSamplingCanvasX = gFFI.canvasModel.x;
      _lastSamplingCanvasY = gFFI.canvasModel.y;
      _lastSamplingCanvasScale = gFFI.canvasModel.scale;
      _lastQualityResetSeq = gFFI.qualityMonitorModel.resetSeq;
      _clearAllModifiersAndArmedKeys();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_isCurrentSessionGeneration) return;
        _hasReceivedFirstImage.value = false;
        _stageFadeCompleted.value = false;
        _relayRetryRequested.value = false;
        _exitReconnectingState();
        gFFI.dialogManager.setConnectingStageHosted(true);
        _syncFirstFrameReadyState(fromInit: true);
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _clearAllModifiersAndArmedKeys();
    } else if (state == AppLifecycleState.resumed) {
      trySyncClipboard();
      _enterRemoteFullscreenUi();
      if (isAndroid && !_showEdit && !_promptSheetOpen) {
        _disableAndroidSoftKeyboard(
            isKeyboardVisible: keyboardVisibilityController.isVisible);
      }
    }
  }

  // For client side
  // When swithing from other app to this app, try to sync clipboard.
  void trySyncClipboard() {
    gFFI.invokeMethod("try_sync_clipboard");
  }

  bool _shouldGateKeyboardForWayland() {
    if (!(isAndroid || isIOS)) return false;
    final pi = gFFI.ffiModel.pi;
    return pi.platform == kPeerPlatformLinux && pi.isWayland;
  }

  void _initWaylandKeyboardGateIfNeeded() {
    if (!mounted) return;
    if (_waylandKeyboardGateInitialized) return;
    if (!_shouldGateKeyboardForWayland()) return;

    _waylandKeyboardGateInitialized = true;

    final allowWaylandKeyboard =
        mainGetPeerBoolOptionSync(widget.id, kPeerOptionAllowWaylandKeyboard);
    if (!shouldShowWaylandKeyboardPrompt(
      connectionId: sessionId.toString(),
      isWaylandPeer: _shouldGateKeyboardForWayland(),
      allowWaylandKeyboardRemembered: allowWaylandKeyboard,
    )) {
      inputModel.keyboardInputAllowed = true;
      return;
    }

    inputModel.keyboardInputAllowed = false;

    // Ensure soft keyboard is not active before user confirms.
    _showEdit = false;
    gFFI.invokeMethod("enable_soft_keyboard", false);
    _mobileFocusNode.unfocus();
    _physicalFocusNode.requestFocus();
    setState(() {});
  }

  ({String deviceName, String? wallpaperB64}) _resolveConnectingDeviceMeta() {
    final normId = DeskLinkAccountStore.normalizePeerId(
      widget.id.split('?').first.split('/').first,
    );
    String cachedName = '';
    String? cachedWallpaperB64;

    if (!isTest && normId.isNotEmpty) {
      try {
        final store = DeskLinkAccountStore.instance;
        for (final device in store.devices) {
          if (DeskLinkAccountStore.normalizePeerId(device.peerId) == normId) {
            final alias = device.alias.trim();
            final host = device.hostname.trim();
            cachedName = alias.isNotEmpty ? alias : host;
            final wp = device.wallpaperB64.trim();
            if (wp.isNotEmpty) {
              cachedWallpaperB64 = wp;
            }
            break;
          }
        }
        if (cachedName.isEmpty) {
          final scopedAlias = store.scopedAliases[normId]?.trim() ?? '';
          if (scopedAlias.isNotEmpty) {
            cachedName = scopedAlias;
          }
        }
      } catch (_) {}
    }

    final liveHostname = gFFI.ffiModel.pi.hostname.trim();
    final deviceName = cachedName.isNotEmpty ? cachedName : liveHostname;
    return (deviceName: deviceName, wallpaperB64: cachedWallpaperB64);
  }

  ({bool? direct, String streamType, String? hint, bool hasInfo})
      _resolveConnectionTransport() {
    bool? direct = gFFI.ffiModel.direct;
    String streamType = gFFI.ffiModel.cachedPeerData.streamType.trim();

    final connTag = ConnectionTypeState.tag(widget.id);
    if (Get.isRegistered<ConnectionType>(tag: connTag)) {
      final conn = ConnectionTypeState.find(widget.id);
      final rawDirect = conn.direct.value;
      if (rawDirect != kInvalidValueStr) {
        direct = rawDirect == ConnectionType.strDirect;
      }
      final rawStream = conn.stream_type.value.trim();
      if (rawStream.isNotEmpty && rawStream != kInvalidValueStr) {
        streamType = rawStream;
      }
    }

    final hasInfo = direct != null || streamType.isNotEmpty;
    if (!hasInfo) {
      if (_relayRetryRequested.value || widget.forceRelay == true) {
        return (direct: direct, streamType: streamType, hint: '中继', hasInfo: false);
      }
      return (direct: direct, streamType: streamType, hint: null, hasInfo: false);
    }

    final upper = streamType.toUpperCase();
    final String hint;
    if (upper.contains('TAILSCALE') && direct != false) {
      hint = 'Tailscale';
    } else if (direct == false || upper == 'RELAY') {
      hint = '中继';
    } else if (upper == 'TCP') {
      hint = 'TCP 直连';
    } else if (upper == 'IPV6') {
      hint = 'IPv6 直连';
    } else if (upper.startsWith('WEBRTC')) {
      hint = 'WebRTC 直连';
    } else {
      hint = 'UDP 直连';
    }
    return (direct: direct, streamType: streamType, hint: hint, hasInfo: true);
  }

  void _handleCloseFromConnectionOverlay() {
    _userClosing = true;
    _exitReconnectingState();
    gFFI.dialogManager.setConnectingStageHosted(false);
    closeConnection();
    if (globalKey.currentContext == null && mounted) {
      unawaited(Navigator.maybeOf(context)?.maybePop() ?? Future.value());
    }
  }

  void _retryViaRelayFromStage() {
    if (!mounted || !_isCurrentSessionGeneration || gFFI.closed || _userClosing) {
      return;
    }
    _relayRetryRequested.value = true;
    gFFI.dialogManager.setConnectingStageHosted(true);
    gFFI.ffiModel.reconnect(gFFI.dialogManager, sessionId, true);
  }

  void _retryReconnectNowFromBanner() {
    if (!mounted || !_isCurrentSessionGeneration || gFFI.closed || _userClosing) {
      return;
    }
    gFFI.dialogManager.setConnectingStageHosted(true);
    gFFI.ffiModel.reconnect(gFFI.dialogManager, sessionId, false);
  }

  void _enterReconnectingState({bool incrementAttempt = true}) {
    if (!mounted || !_isCurrentSessionGeneration || gFFI.closed || _userClosing) {
      return;
    }
    _reconnectStartedAt ??= DateTime.now();
    if (incrementAttempt) {
      _reconnectAttempt.value += 1;
    } else if (_reconnectAttempt.value <= 0) {
      _reconnectAttempt.value = 1;
    }
    _isReconnecting.value = true;
    gFFI.dialogManager.setConnectingStageHosted(true);
    if (!isTest && _reconnectElapsedTimer == null) {
      _reconnectElapsedTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) {
          if (!mounted ||
              !_isCurrentSessionGeneration ||
              gFFI.closed ||
              _userClosing ||
              _isReconnecting.isFalse) {
            _reconnectElapsedTimer?.cancel();
            _reconnectElapsedTimer = null;
            return;
          }
          _reconnectTick.value += 1;
        },
      );
    }
  }

  void _exitReconnectingState() {
    _reconnectElapsedTimer?.cancel();
    _reconnectElapsedTimer = null;
    _reconnectStartedAt = null;
    _reconnectAttempt.value = 0;
    if (_isReconnecting.value) {
      _isReconnecting.value = false;
    }
    if (_hasReceivedFirstImage.value) {
      gFFI.dialogManager.setConnectingStageHosted(false);
    }
  }

  void _onFfiModelUpdated() {
    if (!mounted || !_isCurrentSessionGeneration || gFFI.closed) return;
    _maybeDismissAndroidSwitchCapsule();
  }

  void _onVideoFrameArrived() {
    if (!mounted || !_isCurrentSessionGeneration || gFFI.closed) return;
    _samplingController.onVideoFrameArrived();
    if (_isReconnecting.value && gFFI.ffiModel.waitForFirstImage.isFalse) {
      _exitReconnectingState();
    }
    _maybeDismissAndroidSwitchCapsule();
  }

  void _onCanvasModelUpdatedForSampling() {
    if (!mounted || !_isCurrentSessionGeneration || gFFI.closed) return;
    final canvas = gFFI.canvasModel;
    final x = canvas.x;
    final y = canvas.y;
    final s = canvas.scale;
    final prevX = _lastSamplingCanvasX;
    final prevY = _lastSamplingCanvasY;
    final prevS = _lastSamplingCanvasScale;
    _lastSamplingCanvasX = x;
    _lastSamplingCanvasY = y;
    _lastSamplingCanvasScale = s;
    if (prevX != null &&
        prevY != null &&
        prevS != null &&
        x.isFinite &&
        y.isFinite &&
        s.isFinite &&
        ((x - prevX).abs() > 0.5 ||
            (y - prevY).abs() > 0.5 ||
            (s - prevS).abs() > 0.0005)) {
      _samplingController.onInteractionMotion();
    }
  }

  void _handleFirstImageArrived() {
    if (!mounted || !_isCurrentSessionGeneration || gFFI.closed) return;
    if (!_hasReceivedFirstImage.value) {
      _hasReceivedFirstImage.value = true;
      _maybeShowInitialAndroidGestureHint();
    }
    _exitReconnectingState();
  }

  void _syncFirstFrameReadyState({bool fromInit = false}) {
    if (!mounted || !_isCurrentSessionGeneration || gFFI.closed || _userClosing) {
      return;
    }
    final piReady = gFFI.ffiModel.pi.isSet.isTrue;
    final waiting = gFFI.ffiModel.waitForFirstImage.isTrue;
    if (piReady && !waiting) {
      if (!_hasReceivedFirstImage.value) {
        _hasReceivedFirstImage.value = true;
        _maybeShowInitialAndroidGestureHint();
        if (fromInit) {
          _stageFadeCompleted.value = true;
        }
      }
      _exitReconnectingState();
    } else if (_hasReceivedFirstImage.value &&
        waiting &&
        !gFFI.ffiModel.isRefreshing &&
        !_isReconnecting.value) {
      _enterReconnectingState(incrementAttempt: false);
    }
  }

  Widget _buildDeskLinkConnectionStage() {
    return AnimatedBuilder(
      animation: gFFI.ffiModel,
      builder: (context, _) => Obx(() {
        final meta = _resolveConnectingDeviceMeta();
        final transport = _resolveConnectionTransport();
        final hasPeerInfo = gFFI.ffiModel.pi.isSet.isTrue;
        final waitForFirstImage = gFFI.ffiModel.waitForFirstImage.isTrue;
        final canRetryRelay = widget.forceRelay != true &&
            !_androidForceRelay &&
            transport.direct != false &&
            !_relayRetryRequested.value;
        final relayFallbackHint = _relayRetryRequested.value;
        final shouldAnimate = !isTest && !_hasReceivedFirstImage.value;

        return ValueListenableBuilder<String?>(
          valueListenable: gFFI.dialogManager.connectingStageStatus,
          builder: (context, statusText, _) {
            final trimmedStatus = statusText?.trim() ?? '';
            final effectiveHint = trimmedStatus.isNotEmpty
                ? trimmedStatus
                : (relayFallbackHint ? '正在切换中继通道完成握手' : null);
            final hideRedundantStatus = trimmedStatus.isEmpty ||
                trimmedStatus == 'Connecting...' ||
                trimmedStatus == translate('Connecting...') ||
                trimmedStatus == kMsgboxTextWaitingForImage ||
                trimmedStatus == translate(kMsgboxTextWaitingForImage);
            final effectiveDetail = !hideRedundantStatus
                ? trimmedStatus
                : (relayFallbackHint ? '正在切换中继通道完成握手' : null);
            final phase = resolveDeskLinkConnectionPhase(
              hasPeerInfo: hasPeerInfo,
              waitForFirstImage: waitForFirstImage,
              hasTransportInfo: transport.hasInfo,
              statusHint: effectiveHint,
            );
            return DeskLinkConnectionStage(
              deviceName: meta.deviceName,
              peerId: widget.id,
              wallpaperBase64: meta.wallpaperB64,
              phase: phase,
              transportHint: transport.hint,
              statusDetail: effectiveDetail,
              onCancel: _handleCloseFromConnectionOverlay,
              onRetryRelay: canRetryRelay ? _retryViaRelayFromStage : null,
              animate: shouldAnimate,
            );
          },
        );
      }),
    );
  }

  Widget _buildConnectingStageLayer() {
    return Obx(() {
      if (_stageFadeCompleted.value) {
        return const SizedBox.shrink();
      }
      final imageReady = gFFI.ffiModel.pi.isSet.isTrue &&
          gFFI.ffiModel.waitForFirstImage.isFalse;
      final showStage = !_hasReceivedFirstImage.value && !imageReady;
      return KeyedSubtree(
        key: const ValueKey('remote-connecting-overlay'),
        child: IgnorePointer(
          key: const ValueKey('desklink-mobile-connection-stage-guard'),
          ignoring: !showStage,
          child: AnimatedOpacity(
            key: const ValueKey('desklink-mobile-connection-stage-opacity'),
            opacity: showStage ? 1.0 : 0.0,
            duration: DeskLinkMotion.effectiveDuration(
              context,
              DeskLinkMotion.stageFadeOut,
            ),
            curve: DeskLinkMotion.easeOut,
            onEnd: () {
              if (!mounted ||
                  !_hasReceivedFirstImage.value ||
                  _stageFadeCompleted.value) {
                return;
              }
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted &&
                    _hasReceivedFirstImage.value &&
                    !_stageFadeCompleted.value) {
                  _stageFadeCompleted.value = true;
                }
              });
            },
            child: _buildDeskLinkConnectionStage(),
          ),
        ),
      );
    });
  }

  Widget _buildReconnectingBannerLayer() {
    return Obx(() {
      final hasFirstImage = _hasReceivedFirstImage.value;
      final isReconnecting = _isReconnecting.value;
      final showBanner =
          hasFirstImage && !gFFI.closed && !_userClosing && isReconnecting;
      if (!showBanner) {
        return const SizedBox.shrink();
      }
      final attempt = _reconnectAttempt.value;
      final _ = _reconnectTick.value;
      final elapsed = _reconnectStartedAt == null
          ? null
          : DateTime.now().difference(_reconnectStartedAt!);
      final imeVisible = keyboardVisibilityController.isVisible && _showEdit;
      final rightEdgeAvoidance =
          (isAndroid && !imeVisible && !_pcKeyboardVisible && !_railCollapsed)
              ? kAndroidRemoteRailWidth
              : 0.0;
      return ValueListenableBuilder<String?>(
        valueListenable: gFFI.dialogManager.connectingStageStatus,
        builder: (context, statusText, _) {
          final trimmedStatus = statusText?.trim() ?? '';
          final detailParts = <String>[
            if (attempt > 1) '第 $attempt 次尝试',
            if (trimmedStatus.isNotEmpty &&
                trimmedStatus != 'Connecting...' &&
                trimmedStatus != translate('Connecting...') &&
                trimmedStatus != kMsgboxTextWaitingForImage &&
                trimmedStatus != translate(kMsgboxTextWaitingForImage))
              trimmedStatus,
          ];
          return KeyedSubtree(
            key: const ValueKey('desklink-mobile-reconnecting-banner'),
            child: DeskLinkReconnectingBanner(
              attempt: 0,
              maxAttempts: 0,
              elapsed: elapsed,
              detail: detailParts.isEmpty ? null : detailParts.join(' · '),
              onRetryNow: _retryReconnectNowFromBanner,
              onExit: _handleCloseFromConnectionOverlay,
              dimBackdrop: true,
              animate: !isTest,
              rightEdgeAvoidance: rightEdgeAvoidance,
            ),
          );
        },
      );
    });
  }

  void _enterRemoteFullscreenUi() {
    if (isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
    }
  }

  void _cancelOpeningKeyboard() {
    _openKeyboardToken++;
    _timer?.cancel();
    _timer = null;
    _openingKeyboard = false;
  }

  void _cancelImePanAnimation() {
    final controller = _imePanController;
    if (controller == null) return;
    if (_imePanListener != null) {
      controller.removeListener(_imePanListener!);
      _imePanListener = null;
    }
    controller.stop();
  }

  void _animateAndroidCanvasY(double targetY) {
    final canvas = gFFI.canvasModel;
    final startY = canvas.y;
    if (!targetY.isFinite || !startY.isFinite) return;
    if ((targetY - startY).abs() < 0.5) {
      canvas.setAndroidImeFocusY(targetY);
      return;
    }
    _cancelImePanAnimation();
    final controller = _imePanController ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    );
    void onTick() {
      if (!mounted || !_isCurrentSessionGeneration) return;
      final t = Curves.easeOutCubic.transform(controller.value);
      final nextY = ui.lerpDouble(startY, targetY, t);
      if (nextY != null) {
        canvas.setAndroidImeFocusY(nextY);
      }
    }

    _imePanListener = onTick;
    controller.addListener(onTick);
    controller.forward(from: 0.0);
  }

  void _handleObservedAndroidImeBottomInset(double bottomInset) {
    final normalized =
        (bottomInset.isFinite && bottomInset > 0) ? bottomInset : 0.0;
    if ((normalized - _lastObservedImeBottomInset).abs() < 0.5) {
      return;
    }
    _lastObservedImeBottomInset = normalized;
    _scheduleAndroidBottomOcclusionApply();
  }

  void _handleAndroidPcKeyboardHeightChanged(double height) {
    final normalized = (height.isFinite && height > 0) ? height : 0.0;
    if ((normalized - _androidPcKeyboardHeight).abs() < 0.5) {
      return;
    }
    _androidPcKeyboardHeight = normalized;
    _scheduleAndroidBottomOcclusionApply();
  }

  void _scheduleAndroidBottomOcclusionApply() {
    if (_imeInsetPostFrameScheduled) return;
    _imeInsetPostFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _imeInsetPostFrameScheduled = false;
      if (!mounted || !_isCurrentSessionGeneration) return;
      _applyAndroidBottomOcclusion();
    });
  }

  void _applyAndroidBottomOcclusion() {
    final bottomInset = _lastObservedImeBottomInset;
    _androidImeBottomInset.value = bottomInset;

    final imeVisible = _showEdit && !_promptSheetOpen;
    final prevEffectiveOcclusion = _lastEffectiveBottomOcclusion;
    final effectiveImeOcclusion = resolveAndroidBottomOcclusion(
      systemImeVisible: imeVisible,
      systemImeInset: bottomInset,
      promptSheetOpen: _promptSheetOpen,
      pcKeyboardVisible: _pcKeyboardVisible,
      pcKeyboardHeight: _androidPcKeyboardHeight,
    );
    final effectiveRailOcclusion =
        (!imeVisible && !_pcKeyboardVisible && !_railCollapsed)
            ? kAndroidRemoteRailWidth
            : 0.0;

    final canvas = gFFI.canvasModel;
    if (prevEffectiveOcclusion <= 0 && effectiveImeOcclusion > 0) {
      _preImeCanvasY = canvas.y;
      _preImeCanvasScale = canvas.scale;
    }

    _lastEffectiveBottomOcclusion = effectiveImeOcclusion;
    _lastScheduledImeOcclusion = effectiveImeOcclusion;
    _lastScheduledRailOcclusion = effectiveRailOcclusion;
    canvas.updateAndroidPanOcclusion(
      imeBottomOcclusion: effectiveImeOcclusion,
      rightRailOcclusion: effectiveRailOcclusion,
    );

    if (effectiveImeOcclusion > 0) {
      final targetY = canvas.computeAndroidImeTargetY(
        imeBottomOcclusion: effectiveImeOcclusion,
      );
      if (targetY != null && (targetY - canvas.y).abs() > 0.5) {
        _animateAndroidCanvasY(targetY);
      }
    } else if (prevEffectiveOcclusion > 0 && !_pcKeyboardVisible) {
      final savedY = _preImeCanvasY;
      final savedScale = _preImeCanvasScale;
      _preImeCanvasY = null;
      _preImeCanvasScale = null;
      if (savedY != null &&
          savedScale != null &&
          (canvas.scale - savedScale).abs() < 0.01) {
        final clamped = canvas.clampOffsetForScale(
          canvas.x,
          savedY,
          canvas.scale,
        );
        if ((clamped.dy - canvas.y).abs() > 0.5) {
          _animateAndroidCanvasY(clamped.dy);
        }
      }
    }
  }

  String _readAndroidOption(String key) {
    if (!isAndroid || isTest) return '';
    try {
      return bind.getLocalFlutterOption(k: key);
    } catch (_) {
      return '';
    }
  }

  void _saveAndroidOption(String key, String value) {
    if (!isAndroid || isTest) return;
    try {
      unawaited(
        bind.setLocalFlutterOption(k: key, v: value).catchError((_) {}),
      );
    } catch (_) {}
  }

  double _parseClampedDoubleOption(
    String raw, {
    required double fallback,
    required double min,
    required double max,
  }) {
    final parsed = double.tryParse(raw.trim());
    if (parsed == null || !parsed.isFinite) return fallback;
    return parsed.clamp(min, max).toDouble();
  }

  bool _parseBoolOption(String raw, {required bool fallback}) {
    final normalized = raw.trim().toLowerCase();
    if (normalized == '1' || normalized == 'true' || normalized == 'y') {
      return true;
    }
    if (normalized == '0' || normalized == 'false' || normalized == 'n') {
      return false;
    }
    return fallback;
  }

  void _loadAndroidPreferences() {
    _androidLastKeyboardWasPc = _parseBoolOption(
      _readAndroidOption(kAndroidLastKeyboardWasPcOptionKey),
      fallback: false,
    );

    _androidPointerSensitivity = _parseClampedDoubleOption(
      _readAndroidOption(kAndroidPointerSensitivityOptionKey),
      fallback: 1.0,
      min: 0.5,
      max: 2.5,
    );
    _androidPointerAcceleration = _parseBoolOption(
      _readAndroidOption(kAndroidPointerAccelerationOptionKey),
      fallback: true,
    );
    _androidWheelSensitivity = _parseClampedDoubleOption(
      _readAndroidOption(kAndroidWheelSensitivityOptionKey),
      fallback: 1.0,
      min: 0.5,
      max: 2.5,
    );

    final rawCursorSize = _parseClampedDoubleOption(
      _readAndroidOption(kAndroidCursorSizeOptionKey),
      fallback: 22.0,
      min: 16.0,
      max: 30.0,
    );
    _androidCursorSizeDp = rawCursorSize <= 18.0
        ? 16.0
        : (rawCursorSize >= 26.0 ? 30.0 : 22.0);
    _androidCursorHaloEnabled = _parseBoolOption(
      _readAndroidOption(kAndroidCursorHaloOptionKey),
      fallback: defaultAndroidCursorHaloEnabled,
    );
    _androidTapRippleEnabled = _parseBoolOption(
      _readAndroidOption(kAndroidTapRippleOptionKey),
      fallback: true,
    );

    final singleMode =
        _readAndroidOption(kAndroidTouchSingleModeOptionKey).trim().toLowerCase();
    _androidTouchSingleFingerPanOnly = singleMode == 'pan';
    final twoMode =
        _readAndroidOption(kAndroidTouchTwoModeOptionKey).trim().toLowerCase();
    _androidTouchTwoFingerPanOnly = twoMode == 'pan';

    final rawOpacity = _readAndroidOption(kAndroidPcKeyboardOpacityOptionKey);
    _androidPcKeyboardOpacity = rawOpacity.trim().isEmpty
        ? 0.78
        : parseAndroidPcKeyboardOpacity(rawOpacity, fallback: 0.78);
    _androidCustomShortcuts = loadAndroidCustomShortcuts();
  }

  void _setAndroidLastKeyboardWasPc(bool isPc) {
    if (_androidLastKeyboardWasPc == isPc) return;
    _androidLastKeyboardWasPc = isPc;
    _saveAndroidOption(
      kAndroidLastKeyboardWasPcOptionKey,
      isPc ? 'Y' : 'N',
    );
  }

  void _setAndroidPointerSensitivity(double value) {
    final clamped = value.clamp(0.5, 2.5).toDouble();
    setState(() => _androidPointerSensitivity = clamped);
    _saveAndroidOption(
      kAndroidPointerSensitivityOptionKey,
      clamped.toStringAsFixed(2),
    );
  }

  void _setAndroidPointerAcceleration(bool enabled) {
    setState(() => _androidPointerAcceleration = enabled);
    _saveAndroidOption(
      kAndroidPointerAccelerationOptionKey,
      enabled ? 'Y' : 'N',
    );
  }

  void _setAndroidWheelSensitivity(double value) {
    final clamped = value.clamp(0.5, 2.5).toDouble();
    setState(() => _androidWheelSensitivity = clamped);
    _saveAndroidOption(
      kAndroidWheelSensitivityOptionKey,
      clamped.toStringAsFixed(2),
    );
  }

  Future<void> _setAndroidInvertWheel(bool value) async {
    setState(() => _androidInvertWheel = value);
    try {
      await bind.sessionSetReverseMouseWheel(
        sessionId: sessionId,
        value: value ? 'Y' : 'N',
      );
    } catch (_) {}
  }

  void _setAndroidCursorSizeDp(double sizeDp) {
    final normalized =
        sizeDp <= 18.0 ? 16.0 : (sizeDp >= 26.0 ? 30.0 : 22.0);
    setState(() => _androidCursorSizeDp = normalized);
    _saveAndroidOption(
      kAndroidCursorSizeOptionKey,
      normalized.toStringAsFixed(0),
    );
  }

  void _setAndroidCursorHaloEnabled(bool enabled) {
    setState(() => _androidCursorHaloEnabled = enabled);
    _saveAndroidOption(kAndroidCursorHaloOptionKey, enabled ? 'Y' : 'N');
  }

  void _setAndroidTapRippleEnabled(bool enabled) {
    setState(() => _androidTapRippleEnabled = enabled);
    _saveAndroidOption(kAndroidTapRippleOptionKey, enabled ? 'Y' : 'N');
  }

  void _setAndroidTouchSingleFingerPanOnly(bool panOnly) {
    setState(() => _androidTouchSingleFingerPanOnly = panOnly);
    _saveAndroidOption(
      kAndroidTouchSingleModeOptionKey,
      panOnly ? 'pan' : 'drag',
    );
  }

  void _setAndroidTouchTwoFingerPanOnly(bool panOnly) {
    setState(() => _androidTouchTwoFingerPanOnly = panOnly);
    _saveAndroidOption(
      kAndroidTouchTwoModeOptionKey,
      panOnly ? 'pan' : 'scroll',
    );
  }

  void _setAndroidPcKeyboardOpacity(double opacity) {
    final clamped = clampAndroidPcKeyboardOpacity(opacity);
    setState(() => _androidPcKeyboardOpacity = clamped);
    unawaited(saveAndroidPcKeyboardOpacity(clamped));
  }

  void _setVirtualPcKeyboardVisible(bool visible) {
    if (visible == _pcKeyboardVisible) return;
    unawaited(DeskLinkHaptics.selection());
    if (visible) {
      _setAndroidLastKeyboardWasPc(true);
      _clearAndroidGestureHint();
      setState(() => _pcKeyboardVisible = true);
      if (_showEdit || keyboardVisibilityController.isVisible) {
        _hideSoftKeyboard();
      }
    } else {
      _updatePcKeyboardBlockedRect(null);
      setState(() {
        _pcKeyboardVisible = false;
        _androidPcKeyboardHeight = 0.0;
      });
      _scheduleAndroidBottomOcclusionApply();
      _maybeFlushPendingAndroidGestureHint();
    }
  }

  void _switchToSystemIme() {
    _setAndroidLastKeyboardWasPc(false);
    _clearAndroidGestureHint();
    if (_pcKeyboardVisible) {
      _updatePcKeyboardBlockedRect(null);
      setState(() {
        _pcKeyboardVisible = false;
        _androidPcKeyboardHeight = 0.0;
      });
      _scheduleAndroidBottomOcclusionApply();
    }
    openKeyboard();
  }

  void _switchToPcKeyboardFromIme() {
    _setAndroidLastKeyboardWasPc(true);
    _clearAndroidGestureHint();
    setState(() => _pcKeyboardVisible = true);
    if (_showEdit || keyboardVisibilityController.isVisible) {
      _hideSoftKeyboard();
    }
  }

  void _setVirtualMouseBarVisible(bool visible) {
    if (_virtualMouseBarVisible == visible) return;
    unawaited(DeskLinkHaptics.selection());
    if (!visible) {
      _updateVirtualMouseBlockedRect(null);
    }
    setState(() {
      _virtualMouseBarVisible = visible;
      if (!visible) {
        _virtualMouseLeftHeld = false;
      }
    });
  }

  void _setShortcutBarVisible(bool visible) {
    if (_shortcutBarVisible == visible) return;
    unawaited(DeskLinkHaptics.selection());
    if (!visible) {
      _updateShortcutBarBlockedRect(null);
    }
    setState(() => _shortcutBarVisible = visible);
  }

  void _toggleShortcutBar() {
    _setShortcutBarVisible(!_shortcutBarVisible);
  }

  void _updateVirtualMouseBlockedRect(Rect? rect) {
    if (_virtualMouseBlockedRect != null) {
      gFFI.cursorModel.removeBlockedRect(_virtualMouseBlockedRect!);
    }
    _virtualMouseBlockedRect = rect;
    if (rect != null) {
      gFFI.cursorModel.addBlockedRect(rect);
    }
  }

  void _updateShortcutBarBlockedRect(Rect? rect) {
    if (_shortcutBarBlockedRect != null) {
      gFFI.cursorModel.removeBlockedRect(_shortcutBarBlockedRect!);
    }
    _shortcutBarBlockedRect = rect;
    if (rect != null) {
      gFFI.cursorModel.addBlockedRect(rect);
    }
  }

  void _updatePcKeyboardBlockedRect(Rect? rect) {
    if (_pcKeyboardBlockedRect != null) {
      gFFI.cursorModel.removeBlockedRect(_pcKeyboardBlockedRect!);
    }
    _pcKeyboardBlockedRect = rect;
    if (rect != null) {
      gFFI.cursorModel.addBlockedRect(rect);
    }
  }

  void _hideSoftKeyboard() {
    _cancelOpeningKeyboard();
    setState(() {
      _showEdit = false;
    });
    gFFI.invokeMethod("enable_soft_keyboard", false);
    _mobileFocusNode.unfocus();
    _physicalFocusNode.requestFocus();
    _maybeFlushPendingAndroidGestureHint();
  }

  void onSoftKeyboardChanged(bool visible) {
    if (_promptSheetOpen) {
      if (mounted) setState(() {});
      return;
    }
    if (!visible) {
      if (!_openingKeyboard) {
        _cancelOpeningKeyboard();
      }
      _showEdit = false;
      _maybeFlushPendingAndroidGestureHint();
      _mobileFocusNode.unfocus();
      _physicalFocusNode.requestFocus();
      _enterRemoteFullscreenUi();
      // [pi.version.isNotEmpty] -> check ready or not, avoid login without soft-keyboard
      if (gFFI.chatModel.chatWindowOverlayEntry == null &&
          gFFI.ffiModel.pi.version.isNotEmpty) {
        gFFI.invokeMethod("enable_soft_keyboard", false);
      }

      // Workaround for iOS: physical keyboard input fails after virtual keyboard is hidden
      // https://github.com/flutter/flutter/issues/39900
      // https://github.com/rustdesk/rustdesk/discussions/11843#discussioncomment-13499698 - Virtual keyboard issue
      if (isIOS) {
        _iosKeyboardWorkaroundTimer?.cancel();
        _iosKeyboardWorkaroundTimer = Timer(Duration(milliseconds: 100), () {
          if (!mounted || gFFI.chatModel.inputNode.hasFocus) return;
          _physicalFocusNode.unfocus();
          _iosKeyboardWorkaroundTimer = Timer(Duration(milliseconds: 50), () {
            if (!mounted || gFFI.chatModel.inputNode.hasFocus) return;
            _physicalFocusNode.requestFocus();
          });
        });
      }
    } else {
      _clearAndroidGestureHint();
      _iosKeyboardWorkaroundTimer?.cancel();
      _iosKeyboardWorkaroundTimer = null;
      _openKeyboardToken++;
      _openingKeyboard = false;
      _timer?.cancel();
      _timer = Timer(kMobileDelaySoftKeyboardFocus, () {
        if (!mounted) return;
        if (!isAndroid) {
          SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
              overlays: SystemUiOverlay.values);
        }
        _mobileFocusNode.requestFocus();
      });
    }
    // update for Scaffold
    if (mounted) {
      setState(() {});
    }
  }

  void _handleIOSSoftKeyboardInput(String newValue) {
    var oldValue = _value;
    _value = newValue;
    var i = newValue.length - 1;
    for (; i >= 0 && newValue[i] != '1'; --i) {}
    var j = oldValue.length - 1;
    for (; j >= 0 && oldValue[j] != '1'; --j) {}
    if (i < j) j = i;
    var subNewValue = newValue.substring(j + 1);
    var subOldValue = oldValue.substring(j + 1);

    // get common prefix of subNewValue and subOldValue
    var common = 0;
    for (;
        common < subOldValue.length &&
            common < subNewValue.length &&
            subNewValue[common] == subOldValue[common];
        ++common) {}

    // get newStr from subNewValue
    var newStr = "";
    if (subNewValue.length > common) {
      newStr = subNewValue.substring(common);
    }

    // Set the value to the old value and early return if is still composing. (1 && 2)
    // 1. The composing range is valid
    // 2. The new string is shorter than the composing range.
    if (_textController.value.isComposingRangeValid) {
      final composingLength = _textController.value.composing.end -
          _textController.value.composing.start;
      if (composingLength > newStr.length) {
        _value = oldValue;
        return;
      }
    }

    // Delete the different part in the old value.
    for (i = 0; i < subOldValue.length - common; ++i) {
      _sendKeyWithStickyModifiers('VK_BACK');
    }

    // Input the new string.
    if (newStr.length > 1) {
      bind.sessionInputString(sessionId: sessionId, value: newStr);
    } else {
      inputChar(newStr);
    }
  }

  void _handleNonIOSSoftKeyboardInput(String newValue) {
    if (_imeInputGuard.isResettingImeBuffer) {
      return;
    }
    final value = _textController.value;
    final isComposing =
        value.isComposingRangeValid && !value.composing.isCollapsed;
    final selectionOffset = value.text == newValue
        ? value.selection.baseOffset
        : -1;
    final diff = computeNonIOSSoftKeyboardDiff(
      oldValue: _value,
      newValue: newValue,
      isComposing: isComposing,
      selectionOffset: selectionOffset,
    );
    if (diff == null) {
      return;
    }
    _value = diff.nextValue;
    var remainingBackspaces = diff.backspaceCount;
    if (remainingBackspaces > 0 &&
        _imeInputGuard.shouldSuppressImeKey('VK_BACK')) {
      remainingBackspaces--;
    }
    for (var i = 0; i < remainingBackspaces; i++) {
      _imeInputGuard.recordImeKey('VK_BACK');
      _sendKeyWithStickyModifiers('VK_BACK');
    }
    if (diff.insertedText == '\n') {
      if (!_imeInputGuard.shouldSuppressImeKey('VK_RETURN')) {
        _imeInputGuard.recordImeKey('VK_RETURN');
        inputChar('\n');
      }
    } else if (diff.insertedText.length > 1) {
      bind.sessionInputString(sessionId: sessionId, value: diff.insertedText);
    } else if (diff.insertedText.isNotEmpty) {
      inputChar(diff.insertedText);
    }
    if (diff.resetBuffer) {
      _imeInputGuard.runBufferReset(() {
        _textController.value = TextEditingValue(
          text: diff.nextValue,
          selection: TextSelection.collapsed(offset: diff.nextValue.length),
        );
      });
    }
  }

  // handle mobile virtual keyboard
  void handleSoftKeyboardInput(String newValue) {
    if (!inputModel.keyboardInputAllowed) {
      return;
    }
    if (isIOS) {
      _handleIOSSoftKeyboardInput(newValue);
    } else {
      _handleNonIOSSoftKeyboardInput(newValue);
    }
  }

  void inputChar(String char) {
    if (!inputModel.keyboardInputAllowed) {
      return;
    }
    if (char == '\n') {
      char = 'VK_RETURN';
    } else if (char == ' ') {
      char = 'VK_SPACE';
    }
    _sendKeyWithStickyModifiers(char);
  }

  Future<void> _applyOrientationPreference() {
    if (!isAndroid) return Future.value();
    if (_landscapeLocked) {
      return SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
    return SystemChrome.setPreferredOrientations([]);
  }

  void _toggleOrientationLock() {
    if (!isAndroid) return;
    setState(() => _landscapeLocked = !_landscapeLocked);
    unawaited(_applyOrientationPreference());
    showToast(_landscapeLocked ? '已锁定横屏' : '已解锁自由旋转');
  }

  void _dispatchCodingSessionKey({
    required String name,
    required bool down,
    required bool press,
    required bool alt,
    required bool ctrl,
    required bool shift,
    required bool command,
  }) {
    if (!inputModel.keyboardPerm || inputModel.isViewCamera) return;
    bind.sessionInputKey(
      sessionId: sessionId,
      name: name,
      down: down,
      press: press,
      alt: alt,
      ctrl: ctrl,
      shift: shift,
      command: command,
    );
  }

  void _sendKeyWithStickyModifiers(String keyName) {
    if (_codingModifierController.hasArmedModifiers) {
      sendKeyWithCodingModifiers(
        dispatch: _dispatchCodingSessionKey,
        modifierController: _codingModifierController,
        keyName: keyName,
        extraCtrl: inputModel.ctrl,
        extraAlt: inputModel.alt,
        extraShift: inputModel.shift,
        extraCommand: inputModel.command,
      );
      return;
    }
    inputModel.inputKey(keyName);
  }

  Future<bool> _writeAndSyncClipboard(String text) async {
    return writeAndForceSyncPromptClipboard(
      text,
      fallbackSyncClipboard:
          isAndroid ? () => gFFI.invokeMethod("try_sync_clipboard") : null,
    );
  }

  Future<bool> _syncMobileClipboardToRemote() async {
    if (isAndroid) {
      return forceSyncDeskLinkClipboard(
        fallbackSyncClipboard: () => gFFI.invokeMethod("try_sync_clipboard"),
      );
    }
    return true;
  }

  Future<void> _handleToolbarPaste() async {
    if (!_canSendControl) return;
    if (gFFI.ffiModel.permissions['clipboard'] == false) {
      showToast('远端已禁用剪贴板权限');
      return;
    }
    final pasted = await syncAndSendPaste(
      dispatch: _dispatchCodingSessionKey,
      syncClipboard: _syncMobileClipboardToRemote,
      modifierController: _codingModifierController,
      clearUpstreamModifiers: _clearAllModifiersAndArmedKeys,
      isPeerMacOS: _isPeerMacOS,
    );
    if (!pasted) {
      showToast('剪贴板同步失败，已取消粘贴');
    }
  }

  Future<void> _handleOpenPromptComposer() async {
    if (_promptSheetOpen || !_canSendControl) return;
    _cancelOpeningKeyboard();
    _clearAndroidGestureHint();
    _updatePcKeyboardBlockedRect(null);
    setState(() {
      _promptSheetOpen = true;
      _showEdit = false;
      _pcKeyboardVisible = false;
      _androidPcKeyboardHeight = 0.0;
    });
    _scheduleAndroidBottomOcclusionApply();
    _mobileFocusNode.unfocus();
    if (isAndroid) {
      await gFFI.invokeMethod("enable_soft_keyboard", true);
    }
    try {
      if (!mounted) return;
      final clipboardAllowed = gFFI.ffiModel.keyboard &&
          gFFI.ffiModel.permissions['clipboard'] != false;
      await showPromptSenderSheet(
        context: context,
        writeAndSyncClipboard: _writeAndSyncClipboard,
        directTypeText: (text) =>
            bind.sessionInputString(sessionId: sessionId, value: text),
        sessionId: sessionId,
        dispatchKey: _dispatchCodingSessionKey,
        modifierController: _codingModifierController,
        clearUpstreamModifiers: _clearAllModifiersAndArmedKeys,
        clipboardAllowed: clipboardAllowed,
        isPeerMacOS: _isPeerMacOS,
        onFeedback: (msg) => showToast(msg),
        lastSentPrompt: _lastSentPrompt,
        onPromptSent: (sent) => _lastSentPrompt = sent,
      );
    } finally {
      _promptSheetOpen = false;
      if (mounted) {
        _disableAndroidSoftKeyboard(
            isKeyboardVisible: keyboardVisibilityController.isVisible);
        _enterRemoteFullscreenUi();
        _physicalFocusNode.requestFocus();
        setState(() {});
        _maybeFlushPendingAndroidGestureHint();
      }
    }
  }

  Future<void> _requestCloseSession() async {
    if (!isAndroid || allowAskForNoteAtEndOfConnection(gFFI, true)) {
      _userClosing = true;
      clientClose(sessionId, gFFI);
      return;
    }
    if (_closeDialogOpen || !mounted) return;
    _closeDialogOpen = true;
    try {
      final hostTitle = _resolveAndroidSessionTitle();
      final confirmed = await showDeskLinkGlassDialog<bool>(
        context: context,
        builder: (ctx) => DeskLinkGlassDialog(
          title: '断开远控连接',
          icon: Icons.power_settings_new_rounded,
          iconColor: DeskLinkTheme.dangerAccent(ctx),
          onCancel: () => Navigator.of(ctx).pop(false),
          onSubmit: () => Navigator.of(ctx).pop(true),
          content: Text(
            '确定断开与「$hostTitle」的远程连接并返回设备页吗？',
            style: TextStyle(
              fontSize: 13.5,
              height: 1.5,
              color: DeskLinkTheme.textMuted(ctx),
            ),
          ),
          actions: [
            LiquidGlassButton(
              variant: LiquidGlassButtonVariant.secondary,
              height: 44,
              borderRadius: 10,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text(
                '继续远控',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            LiquidGlassButton(
              variant: LiquidGlassButtonVariant.danger,
              height: 44,
              borderRadius: 10,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text(
                '断开连接',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted) {
        _userClosing = true;
        closeConnection();
      }
    } finally {
      _closeDialogOpen = false;
    }
  }

  Future<void> _toggleMetricsHud() async {
    await bind.sessionToggleOption(
      sessionId: sessionId,
      value: 'show-quality-monitor',
    );
    await gFFI.qualityMonitorModel.checkShowQualityMonitor(sessionId);
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _syncAndroidSessionOptions() async {
    if (!isAndroid || !mounted || !_isCurrentSessionGeneration) return;
    try {
      final quality = await bind.sessionGetImageQuality(sessionId: sessionId);
      if (mounted &&
          quality != null &&
          quality.isNotEmpty &&
          _androidImageQuality != quality) {
        setState(() => _androidImageQuality = quality);
      }
    } catch (_) {}
    try {
      final customQuality =
          await bind.sessionGetCustomImageQuality(sessionId: sessionId);
      if (mounted && customQuality != null && customQuality.isNotEmpty) {
        final clamped = customQuality[0].clamp(10, 100);
        if (_androidCustomImageQuality != clamped) {
          setState(() => _androidCustomImageQuality = clamped);
        }
      }
    } catch (_) {}
    try {
      final i444 = await bind.sessionGetToggleOption(
        sessionId: sessionId,
        arg: kOptionI444,
      );
      if (mounted && i444 != null && _androidTrueColor != i444) {
        setState(() => _androidTrueColor = i444);
      }
    } catch (_) {}
    try {
      final forceRelay = await bind.sessionGetOption(
        sessionId: sessionId,
        arg: kOptionForceAlwaysRelay,
      );
      if (mounted) {
        final next = forceRelay == 'Y';
        if (_androidForceRelay != next) {
          setState(() => _androidForceRelay = next);
        }
      }
    } catch (_) {}
    try {
      final viewStyle = await bind.sessionGetViewStyle(sessionId: sessionId);
      if (mounted &&
          viewStyle != null &&
          viewStyle.isNotEmpty &&
          _androidViewStyle != viewStyle) {
        setState(() => _androidViewStyle = viewStyle);
      }
    } catch (_) {}
    try {
      final muted = await bind.sessionGetToggleOption(
        sessionId: sessionId,
        arg: 'disable-audio',
      );
      if (mounted && muted != null && _androidAudioMuted != muted) {
        setState(() => _androidAudioMuted = muted);
      }
    } catch (_) {}
    try {
      var rev = bind.sessionGetReverseMouseWheelSync(sessionId: sessionId) ?? '';
      if (rev.isEmpty) {
        rev = bind.mainGetUserDefaultOption(key: kKeyReverseMouseWheel);
      }
      final nextInvert = rev == 'Y';
      if (mounted && _androidInvertWheel != nextInvert) {
        setState(() => _androidInvertWheel = nextInvert);
      }
    } catch (_) {}
    await gFFI.qualityMonitorModel.refreshTargetFps(sessionId);
    unawaited(gFFI.qualityMonitorModel.checkShowQualityMonitor(sessionId));
    if (!mounted || !_isCurrentSessionGeneration) return;
    _androidSessionOptionsSynced = true;
    await _maybeApplyAndroidRelayAutoSmooth();
  }

  Future<void> _maybeApplyAndroidRelayAutoSmooth() async {
    if (!isAndroid ||
        !mounted ||
        !_isCurrentSessionGeneration ||
        !_androidSessionOptionsSynced) {
      return;
    }
    final direct = gFFI.ffiModel.direct;
    final upgraded = await _relaySmoothController.handleDirectTransportUpgrade(
      isAndroidPlatform: isAndroid,
      direct: direct,
      syncRestoredProfile: () async {
        try {
          final quality =
              await bind.sessionGetImageQuality(sessionId: sessionId);
          if (mounted &&
              _isCurrentSessionGeneration &&
              quality != null &&
              quality.isNotEmpty &&
              _androidImageQuality != quality) {
            setState(() => _androidImageQuality = quality);
          }
        } catch (_) {}
        await gFFI.qualityMonitorModel.refreshTargetFps(sessionId);
        try {
          final i444 = await bind.sessionGetToggleOption(
            sessionId: sessionId,
            arg: kOptionI444,
          );
          if (mounted &&
              _isCurrentSessionGeneration &&
              i444 != null &&
              _androidTrueColor != i444) {
            setState(() => _androidTrueColor = i444);
          }
        } catch (_) {}
      },
      onToast: showToast,
    );
    if (upgraded || !mounted || !_isCurrentSessionGeneration) {
      return;
    }
    final applied = await _relaySmoothController.evaluateAndApply(
      isAndroidPlatform: isAndroid,
      direct: direct,
      imageQuality: _androidImageQuality,
      targetFps: gFFI.qualityMonitorModel.targetFps,
      trueColor: _androidTrueColor,
      applyEphemeralSmooth: () => bind.sessionPeerOption(
        sessionId: sessionId,
        name: kOptionDeskLinkRelaySmooth,
        value: 'Y',
      ),
      onToast: showToast,
    );
    if (applied && mounted && _isCurrentSessionGeneration) {
      gFFI.qualityMonitorModel.setLocalTargetFps(30);
      _weakNetworkConditionStartedAt = null;
      _showWeakNetworkQuickPill.value = false;
      setState(() {
        _androidImageQuality = kRemoteImageQualityLow;
        _androidTrueColor = false;
      });
    }
  }

  Future<void> _toggleAndroidViewOnly(bool targetViewOnly) async {
    _forcedViewOnlyByLaunch = false;
    final current = bind.sessionGetToggleOptionSync(
      sessionId: sessionId,
      arg: kOptionToggleViewOnly,
    );
    if (current != targetViewOnly) {
      await bind.sessionToggleOption(
        sessionId: sessionId,
        value: kOptionToggleViewOnly,
      );
    }
    final resolved = bind.sessionGetToggleOptionSync(
      sessionId: sessionId,
      arg: kOptionToggleViewOnly,
    );
    gFFI.ffiModel.setViewOnly(widget.id, resolved);
    if (resolved) {
      _clearAllModifiersAndArmedKeys();
      if (_showEdit) {
        _hideSoftKeyboard();
      }
      if (_pcKeyboardVisible) {
        _updatePcKeyboardBlockedRect(null);
        _pcKeyboardVisible = false;
        _androidPcKeyboardHeight = 0.0;
        _scheduleAndroidBottomOcclusionApply();
      }
    }
    if (mounted) {
      setState(() {});
      showToast(resolved ? '已开启仅观看模式（禁止远端控制）' : '已恢复远程控制');
    }
  }

  Future<void> _toggleAndroidForceRelay(bool enabled) async {
    await bind.sessionPeerOption(
      sessionId: sessionId,
      name: kOptionForceAlwaysRelay,
      value: enabled ? 'Y' : '',
    );
    if (mounted) {
      setState(() => _androidForceRelay = enabled);
    }
    showToast(enabled ? '已开启强制中继，下次重连生效' : '已关闭强制中继，下次重连生效');
  }

  double? _parseSpeedKilobytesPerSecond(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    var splitIdx = 0;
    while (splitIdx < trimmed.length) {
      final code = trimmed.codeUnitAt(splitIdx);
      final isDigit = code >= 0x30 && code <= 0x39;
      if (!isDigit && code != 0x2E) break;
      splitIdx++;
    }
    if (splitIdx == 0) return null;
    final value = double.tryParse(trimmed.substring(0, splitIdx));
    if (value == null || !value.isFinite || value < 0) return null;
    final unit = trimmed.substring(splitIdx).trim().toLowerCase();
    switch (unit) {
      case 'mb/s':
        return value * 1024.0;
      case 'mbps':
        return (value * 1000.0) / 8.0;
      case 'kbps':
        return value / 8.0;
      case 'bps':
        return value / 8000.0;
      case 'b/s':
        return value / 1024.0;
      case 'kb/s':
      case '':
      default:
        return value;
    }
  }

  void _updateAndroidWeakNetworkState(DateTime now) {
    if (!isAndroid ||
        _weakNetworkPillDismissed ||
        _androidImageQuality == kRemoteImageQualityLow ||
        !_hasReceivedFirstImage.value ||
        _isReconnecting.value) {
      _weakNetworkConditionStartedAt = null;
      if (_showWeakNetworkQuickPill.value) {
        _showWeakNetworkQuickPill.value = false;
      }
      return;
    }
    final snapshot = SessionMetricsSnapshot.from(
      qualityData: gFFI.qualityMonitorModel.data,
    );
    final rttMs = snapshot.rttMs;
    final lossRate = snapshot.lossRate;
    final isWeak = (rttMs != null && rttMs > 180) ||
        (lossRate != null && lossRate.isFinite && lossRate >= 5.0);
    if (!isWeak) {
      _weakNetworkConditionStartedAt = null;
      if (_showWeakNetworkQuickPill.value) {
        _showWeakNetworkQuickPill.value = false;
      }
      return;
    }
    _weakNetworkConditionStartedAt ??= now;
    if (now.difference(_weakNetworkConditionStartedAt!).inMilliseconds >= 4000) {
      if (!_showWeakNetworkQuickPill.value) {
        _showWeakNetworkQuickPill.value = true;
      }
    }
  }

  void _onQualityMonitorUpdated() {
    if (!mounted || !_isCurrentSessionGeneration) return;
    _maybeDismissAndroidSwitchCapsule();
    if (_lastQualityResetSeq != gFFI.qualityMonitorModel.resetSeq) {
      _lastQualityResetSeq = gFFI.qualityMonitorModel.resetSeq;
      if (_hasReceivedFirstImage.value && !gFFI.closed && !_userClosing) {
        _enterReconnectingState();
      }
      if (isAndroid) {
        _relaySmoothController.reset();
        _androidSessionOptionsSynced = false;
        _weakNetworkConditionStartedAt = null;
        _showWeakNetworkQuickPill.value = false;
        setState(() {
          _connectedAt = null;
          _sessionTrafficBytes = 0.0;
          _lastTrafficSampleAt = null;
          _lastTrafficSpeedText = null;
        });
      } else if (_connectedAt != null) {
        setState(() {
          _connectedAt = null;
        });
      }
    }
    if (!isAndroid) return;
    final now = DateTime.now();
    _updateAndroidWeakNetworkState(now);
    final rawSpeed = gFFI.qualityMonitorModel.data.speed?.trim() ?? '';
    if (rawSpeed.isEmpty || rawSpeed == '-' || rawSpeed == '—') {
      return;
    }
    final kbps = _parseSpeedKilobytesPerSecond(rawSpeed);
    if (kbps == null || !kbps.isFinite || kbps < 0) return;
    if (_relaySmoothController.applied && _hasReceivedFirstImage.value &&
        !_isReconnecting.value && !_userClosing) {
      unawaited(_adaptAndroidRelayQuality(kbps));
    }

    final elapsedMs = _lastTrafficSampleAt == null
        ? 1000
        : now.difference(_lastTrafficSampleAt!).inMilliseconds;
    // Ignore non-speed notifications (e.g. HUD visibility or FPS toggles) within a tick.
    if (_lastTrafficSampleAt != null &&
        elapsedMs < 800 &&
        rawSpeed == _lastTrafficSpeedText) {
      return;
    }
    final dtSeconds = _lastTrafficSampleAt == null
        ? 1.0
        : (elapsedMs / 1000.0).clamp(0.25, 3.0);
    _lastTrafficSampleAt = now;
    _lastTrafficSpeedText = rawSpeed;
    final deltaBytes = kbps * 1024.0 * dtSeconds;
    if (deltaBytes > 0) {
      _sessionTrafficBytes += deltaBytes;
      if (_operationsDrawerOpen) {
        setState(() {});
      }
    }
  }

  Future<void> _adaptAndroidRelayQuality(double receivedKBps) async {
    final data = gFFI.qualityMonitorModel.data;
    final id = sessionId;
    final quality = await _relaySmoothController.adaptRelayQuality(
      direct: gFFI.ffiModel.direct,
      quality: _androidImageQuality,
      sampleSeq: data.sampleSeq,
      rttMs: data.sampleRttMs,
      fps: int.tryParse(data.fps ?? ''),
      dropRate: data.lossRate,
      queueFrames: data.decodeQueueFrames,
      receivedKBps: receivedKBps,
      applyQuality: (value) async {
        await bind.sessionPeerOption(
            sessionId: id, name: kOptionDeskLinkRelaySmooth, value: value);
        return bind.sessionGetImageQuality(sessionId: id);
      },
    );
    if (quality != null && mounted && _isCurrentSessionGeneration &&
        gFFI.ffiModel.direct == false && !_relaySmoothController.userManuallyOverrode) {
      setState(() => _androidImageQuality = quality);
    }
  }

  String _formatAndroidTrafficLabel() {
    if (_sessionTrafficBytes >= 1024.0 * 1024.0 * 1024.0) {
      final gb = _sessionTrafficBytes / (1024.0 * 1024.0 * 1024.0);
      return '${gb.toStringAsFixed(2)} GB';
    }
    if (_sessionTrafficBytes > 0) {
      final mb = _sessionTrafficBytes / (1024.0 * 1024.0);
      return '${mb.toStringAsFixed(2)} MB';
    }
    final liveSpeed = SessionMetricsSnapshot.from(
      qualityData: gFFI.qualityMonitorModel.data,
    ).compactBitrateText;
    if (liveSpeed != '—') {
      return liveSpeed;
    }
    return '0.00 MB';
  }

  String _resolveAndroidSecurityLabel() {
    final secure = gFFI.ffiModel.secure;
    final direct = gFFI.ffiModel.direct;
    final streamType = gFFI.ffiModel.cachedPeerData.streamType;
    final isTailscale = streamType.toLowerCase().contains('tailscale');
    if (secure == null || direct == null) {
      return '正在建立加密传输通道';
    }
    if (!secure) {
      if (direct && isTailscale) {
        return '隐私安全状态良好 · Tailscale 直连';
      }
      return direct ? '未加密 · 点对点直连' : '未加密 · 中继转发';
    }
    if (direct) {
      return isTailscale
          ? '隐私安全状态良好 · Tailscale 直连'
          : '隐私安全状态良好 · 直连';
    }
    return '已加密 · 中继转发';
  }

  Future<void> _toggleAndroidAudio() async {
    final ffiModel = gFFI.ffiModel;
    if (gFFI.connType != ConnType.defaultConn ||
        ffiModel.permissions['audio'] == false) {
      showToast('远端未开启音频权限');
      return;
    }
    await bind.sessionToggleOption(
      sessionId: sessionId,
      value: 'disable-audio',
    );
    var muted = !_androidAudioMuted;
    try {
      final fetched = await bind.sessionGetToggleOption(
        sessionId: sessionId,
        arg: 'disable-audio',
      );
      if (fetched != null) {
        muted = fetched;
      }
    } catch (_) {}
    if (mounted) {
      setState(() => _androidAudioMuted = muted);
      showToast(muted ? '已静音远端声音' : '已开启远端声音');
    }
  }

  void _setAndroidTouchMode(bool touchMode) {
    if (gFFI.ffiModel.isPeerAndroid) return;
    if (gFFI.ffiModel.touchMode == touchMode) return;
    unawaited(DeskLinkHaptics.selection());
    gFFI.ffiModel.toggleTouchMode();
    final isTouch = gFFI.ffiModel.touchMode;
    bind.mainSetLocalOption(key: kOptionTouchMode, value: isTouch ? 'Y' : 'N');
    setState(() {});
    showToast(isTouch ? '已切换为屏幕触控模式' : '已切换为鼠标指针模式');
    _showOrQueueAndroidGestureHint();
  }

  void _toggleAndroidTouchMode() {
    _setAndroidTouchMode(!gFFI.ffiModel.touchMode);
  }

  void _beginAndroidSwitchCapsule(
    String label, {
    int? expectedWidth,
    int? expectedHeight,
    int? expectedDisplay,
  }) {
    _switchCapsuleTimer?.cancel();
    _switchExpectedWidth = expectedWidth;
    _switchExpectedHeight = expectedHeight;
    _switchExpectedDisplay = expectedDisplay;
    _switchBaselineFramePulse = gFFI.imageModel.videoFrameArrivalPulse.value;
    _switchStatusLabel.value = label;
    gFFI.inputModel.displaySwitchPending = true;
    _switchCapsuleTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || !_isCurrentSessionGeneration) return;
      _finishAndroidSwitch(_switchExpectedWidth == null
          ? '尚未收到目标屏幕的画面，请重试'
          : displaySwitchTimeout(_currentAndroidMode()));
    });
  }

  DeskLinkResolutionOption? _currentAndroidMode() {
    final pi = gFFI.ffiModel.pi;
    return resolveAndroidCurrentResolution(
      currentDisplay: pi.currentDisplay,
      displayRect: gFFI.ffiModel.rect,
      display: pi.tryGetDisplayIfNotAllDisplay(),
      displayScale: pi.scaleOfDisplay(pi.currentDisplay),
    );
  }

  void _finishAndroidSwitch(String message, {bool success = false}) {
    _clearAndroidSwitchCapsule();
    _switchStatusLabel.value = message;
    _switchCapsuleTimer = Timer(Duration(milliseconds: success ? 1400 : 4200),
        _clearAndroidSwitchCapsule);
  }

  void _clearAndroidSwitchCapsule() {
    _switchCapsuleTimer?.cancel();
    _switchCapsuleTimer = null;
    if (_isCurrentSessionGeneration) gFFI.inputModel.displaySwitchPending = false;
    _switchExpectedWidth = null;
    _switchExpectedHeight = null;
    _switchExpectedDisplay = null;
    _switchBaselineFramePulse = null;
    if (_switchStatusLabel.value != null) {
      _switchStatusLabel.value = null;
    }
  }

  void _maybeDismissAndroidSwitchCapsule() {
    if (_switchStatusLabel.value == null) return;
    if (_switchExpectedWidth != null && _switchExpectedHeight != null) {
      final q = gFFI.qualityMonitorModel.data;
      final image = gFFI.imageModel.image;
      final pi = gFFI.ffiModel.pi;
      if (remoteModeConfirmed(
        width: _switchExpectedWidth!,
        height: _switchExpectedHeight!,
        requestedDisplay: _switchExpectedDisplay,
        frameDisplay: gFFI.imageModel.lastFrameDisplay,
        currentDisplay: pi.currentDisplay,
        currentMode: _currentAndroidMode(),
        scale: pi.scaleOfDisplay(pi.currentDisplay),
        frameWidth: image?.width ?? q.videoWidth,
        frameHeight: image?.height ?? q.videoHeight,
        newFrame: gFFI.imageModel.videoFrameArrivalPulse.value !=
            _switchBaselineFramePulse,
      )) {
        _finishAndroidSwitch('已应用 $_switchExpectedWidth×$_switchExpectedHeight',
            success: true);
      }
    } else if (_switchExpectedDisplay != null) {
      final pulseChanged = _switchBaselineFramePulse != null &&
          gFFI.imageModel.videoFrameArrivalPulse.value !=
              _switchBaselineFramePulse;
      final displayMatched =
          gFFI.ffiModel.pi.currentDisplay == _switchExpectedDisplay;
      if (pulseChanged && displayMatched &&
          (_switchExpectedDisplay == kAllDisplayValue ||
              gFFI.imageModel.lastFrameDisplay == _switchExpectedDisplay)) {
        _clearAndroidSwitchCapsule();
      }
    }
  }

  Future<void> _selectAndroidRemoteResolution(int width, int height) async {
    if (!mounted || !_isCurrentSessionGeneration) return;
    if (width <= 0 || height <= 0) return;
    final display = gFFI.ffiModel.pi.currentDisplay;
    if (display == kAllDisplayValue ||
        gFFI.ffiModel.viewOnly ||
        !gFFI.ffiModel.keyboard) return;
    unawaited(DeskLinkHaptics.selection());
    _beginAndroidSwitchCapsule(
      '正在切换至 $width×$height…',
      expectedWidth: width,
      expectedHeight: height,
      expectedDisplay: display,
    );
    try {
      await bind.sessionChangeResolution(
        sessionId: sessionId,
        display: display,
        width: width,
        height: height,
      );
    } catch (_) {
      if (mounted && _isCurrentSessionGeneration &&
          _switchExpectedWidth == width && _switchExpectedHeight == height) {
        _finishAndroidSwitch('分辨率请求失败，请重试');
      }
    }
  }

  bool get _isAndroidGestureHintSuppressed {
    final imeVisible = _showEdit || keyboardVisibilityController.isVisible;
    return !isAndroid ||
        !_hasReceivedFirstImage.value ||
        imeVisible ||
        _pcKeyboardVisible ||
        _promptSheetOpen ||
        _operationsDrawerOpen ||
        _isReconnecting.value;
  }

  void _maybeShowInitialAndroidGestureHint() {
    if (!isAndroid || _initialGestureHintShown) return;
    _initialGestureHintShown = true;
    _showOrQueueAndroidGestureHint();
  }

  void _showOrQueueAndroidGestureHint() {
    if (!isAndroid || !mounted || !_isCurrentSessionGeneration) return;
    if (_isAndroidGestureHintSuppressed) {
      _pendingGestureHintOnOverlayClose = true;
      return;
    }
    _pendingGestureHintOnOverlayClose = false;
    _gestureHintTimer?.cancel();
    final touchMode = gFFI.ffiModel.touchMode;
    _gestureHintTouchMode = touchMode;
    _gestureHintText.value = resolveAndroidGestureHintText(
      touchMode: touchMode,
    );
    _gestureHintTimer = Timer(
      const Duration(milliseconds: 2500),
      _clearAndroidGestureHint,
    );
  }

  void _maybeFlushPendingAndroidGestureHint() {
    if (!_pendingGestureHintOnOverlayClose) return;
    if (_isAndroidGestureHintSuppressed) return;
    _showOrQueueAndroidGestureHint();
  }

  void _clearAndroidGestureHint({bool clearPending = false}) {
    _gestureHintTimer?.cancel();
    _gestureHintTimer = null;
    if (clearPending) {
      _pendingGestureHintOnOverlayClose = false;
    }
    if (_gestureHintText.value != null) {
      _gestureHintText.value = null;
    }
  }

  Future<void> _selectAndroidImageQuality(String quality) async {
    _relaySmoothController.markUserManualOverride();
    if (quality == kRemoteImageQualityLow) {
      _weakNetworkConditionStartedAt = null;
      _showWeakNetworkQuickPill.value = false;
    }
    if (_androidImageQuality != quality) {
      setState(() => _androidImageQuality = quality);
    }
    await bind.sessionSetImageQuality(sessionId: sessionId, value: quality);
    if (quality == kRemoteImageQualityCustom && _androidImageQuality == quality &&
        mounted && _isCurrentSessionGeneration) {
      await bind.sessionSetCustomImageQuality(
        sessionId: sessionId,
        value: _androidCustomImageQuality.clamp(10, 100),
      );
    }
  }

  Future<void> _selectAndroidCustomImageQuality(int quality) async {
    _relaySmoothController.markUserManualOverride();
    final clamped = quality.clamp(10, 100);
    if (_androidCustomImageQuality != clamped ||
        _androidImageQuality != kRemoteImageQualityCustom) {
      setState(() {
        _androidCustomImageQuality = clamped;
        _androidImageQuality = kRemoteImageQualityCustom;
      });
    }
    await bind.sessionSetImageQuality(
      sessionId: sessionId,
      value: kRemoteImageQualityCustom,
    );
    if (!mounted || !_isCurrentSessionGeneration ||
        _androidImageQuality != kRemoteImageQualityCustom ||
        _androidCustomImageQuality != clamped) return;
    await bind.sessionSetCustomImageQuality(
      sessionId: sessionId,
      value: clamped,
    );
  }

  Future<void> _toggleAndroidTrueColor(bool enabled) async {
    _relaySmoothController.markUserManualOverride();
    final current = bind.sessionGetToggleOptionSync(
      sessionId: sessionId,
      arg: kOptionI444,
    );
    final activeCodec =
        gFFI.qualityMonitorModel.data.codecFormat?.trim().toUpperCase();
    if (enabled && activeCodec != 'VP9' && activeCodec != 'AV1') {
      await bind.sessionPeerOption(
        sessionId: sessionId,
        name: kOptionCodecPreference,
        value: 'vp9',
      );
    } else if (!enabled) {
      await bind.sessionPeerOption(
        sessionId: sessionId,
        name: kOptionCodecPreference,
        value: 'auto',
      );
    }
    if (current != enabled) {
      await bind.sessionToggleOption(
        sessionId: sessionId,
        value: kOptionI444,
      );
    }
    await bind.sessionChangePreferCodec(sessionId: sessionId);
    if (mounted && _androidTrueColor != enabled) {
      setState(() => _androidTrueColor = enabled);
    }
  }

  Future<void> _selectAndroidViewStyle(String style) async {
    if (_androidViewStyle != style) {
      setState(() => _androidViewStyle = style);
    }
    await bind.sessionSetViewStyle(sessionId: sessionId, value: style);
    await gFFI.canvasModel.updateViewStyle();
  }

  void _openAndroidOperationsDrawer() {
    if (_showEdit) {
      _hideSoftKeyboard();
    }
    unawaited(DeskLinkHaptics.selection());
    _clearAndroidGestureHint();
    setState(() => _operationsDrawerOpen = true);
    unawaited(_syncAndroidSessionOptions());
  }

  void _closeAndroidOperationsDrawer() {
    if (!_operationsDrawerOpen) return;
    setState(() => _operationsDrawerOpen = false);
    _maybeFlushPendingAndroidGestureHint();
  }

  void _toggleAndroidOperationsDrawer() {
    if (_operationsDrawerOpen) {
      _closeAndroidOperationsDrawer();
    } else {
      _openAndroidOperationsDrawer();
    }
  }

  void _togglePreferredAndroidKeyboard() {
    unawaited(DeskLinkHaptics.selection());
    final imeOpen = keyboardVisibilityController.isVisible && _showEdit;
    if (imeOpen || _pcKeyboardVisible) {
      if (imeOpen) {
        _hideSoftKeyboard();
      }
      if (_pcKeyboardVisible) {
        _setVirtualPcKeyboardVisible(false);
      }
      return;
    }
    if (_operationsDrawerOpen) {
      setState(() => _operationsDrawerOpen = false);
    }
    _clearAndroidGestureHint();
    if (_androidLastKeyboardWasPc) {
      _setVirtualPcKeyboardVisible(true);
    } else {
      openKeyboard();
    }
  }

  String? _resolveAndroidConnectionLabel() {
    final secure = gFFI.ffiModel.secure;
    final direct = gFFI.ffiModel.direct;
    if (secure == null || direct == null) {
      return null;
    }
    return formatAndroidConnectionLabel(
      secure: secure,
      direct: direct,
      streamType: gFFI.ffiModel.cachedPeerData.streamType,
    );
  }

  List<AndroidPeerNavAction> _buildAndroidPeerNavActions() {
    if (gFFI.ffiModel.pi.platform != kPeerPlatformAndroid ||
        !gFFI.ffiModel.keyboard ||
        versionCmp(gFFI.ffiModel.pi.version, '1.2.7') < 0) {
      return const <AndroidPeerNavAction>[];
    }
    return [
      AndroidPeerNavAction(
        label: '返回',
        icon: Icons.arrow_back_rounded,
        onTap: () => gFFI.inputModel.onMobileBack(),
      ),
      AndroidPeerNavAction(
        label: '主页',
        icon: Icons.home_outlined,
        onTap: () => gFFI.inputModel.onMobileHome(),
      ),
      AndroidPeerNavAction(
        label: '多任务',
        icon: Icons.view_carousel_outlined,
        onTap: () => gFFI.inputModel.onMobileApps(),
      ),
    ];
  }

  Offset? _resolveAndroidCursorScreenPosition() {
    final canvas = gFFI.canvasModel;
    final cursor = gFFI.cursorModel;
    final scale = canvas.scale;
    final adjustY = canvas.getAdjustY();
    final rawOffset = cursor.offset;
    final cx = cursor.x;
    final cy = cursor.y;
    if (!scale.isFinite ||
        scale <= 0 ||
        !canvas.x.isFinite ||
        !canvas.y.isFinite ||
        !adjustY.isFinite ||
        !rawOffset.dx.isFinite ||
        !rawOffset.dy.isFinite ||
        !cx.isFinite ||
        !cy.isFinite ||
        rawOffset.dx <= -9000 ||
        rawOffset.dy <= -9000) {
      return null;
    }
    final screenX = cx * scale + canvas.x;
    final screenY = cy * scale + canvas.y + adjustY;
    if (!screenX.isFinite || !screenY.isFinite) {
      return null;
    }
    return Offset(screenX, screenY);
  }

  void _handleAndroidPinchZoomScaleChanged(double? scale) {
    if (!mounted || !_isCurrentSessionGeneration) return;
    if (scale == null) {
      _pinchZoomBadgeTimer?.cancel();
      if (_pinchZoomBadgeLabel.value == null) return;
      _pinchZoomBadgeTimer = Timer(const Duration(milliseconds: 650), () {
        _pinchZoomBadgeTimer = null;
        if (!mounted || !_isCurrentSessionGeneration) return;
        _pinchZoomBadgeLabel.value = null;
      });
      return;
    }
    if (!scale.isFinite || scale <= 0) return;
    _pinchZoomBadgeTimer?.cancel();
    _pinchZoomBadgeTimer = null;
    final fit = gFFI.canvasModel.fitScale;
    final safeFit = fit.isFinite && fit > 0 ? fit : 1.0;
    final ratio = scale / safeFit;
    final String label;
    if ((ratio - 1.0).abs() <= 0.025) {
      label = '适配屏幕';
    } else {
      label = '${(ratio * 100).round().clamp(10, 9999)}%';
    }
    if (_pinchZoomBadgeLabel.value != label) {
      _pinchZoomBadgeLabel.value = label;
    }
  }

  String? _buildAndroidLiveMetricsSummary() {
    final snapshot = SessionMetricsSnapshot.from(
      qualityData: gFFI.qualityMonitorModel.data,
      ffiModel: gFFI.ffiModel,
      canvasModel: gFFI.canvasModel,
      targetFps: gFFI.qualityMonitorModel.targetFps,
      connectedAt: _connectedAt,
    );
    final fpsText = snapshot.fpsText;
    final formattedFps = fpsText == '—'
        ? null
        : (fpsText.toLowerCase().endsWith('fps') ? fpsText : '${fpsText}fps');
    final parts = <String>[
      if (snapshot.hudTransportText != '检测中') snapshot.hudTransportText,
      if (snapshot.rttMs != null) '${snapshot.rttMs}ms',
      if (formattedFps != null) formattedFps,
      if (snapshot.hasVideoFrame) snapshot.compactResolutionText,
    ];
    if (parts.isEmpty) return null;
    return parts.join(' · ');
  }

  Widget _buildAndroidRightRailOverlay(bool imeVisible) {
    return Positioned(
      top: 0,
      bottom: 0,
      right: 0,
      child: Obx(() {
        final hasDisplays = gFFI.ffiModel.pi.displays.isNotEmpty;
        final waitForFirstImage = gFFI.ffiModel.waitForFirstImage.isTrue;
        final ready = hasDisplays && !waitForFirstImage;
        if (!ready) {
          return const SizedBox.shrink();
        }
        final canUseKeyboard =
            !gFFI.ffiModel.viewOnly && gFFI.ffiModel.keyboard;
        final canToggleTouchMode = !isWebDesktop &&
            canUseKeyboard &&
            !gFFI.ffiModel.isPeerAndroid;
        final canSendWindowCombos =
            canUseKeyboard && !gFFI.ffiModel.isPeerAndroid;
        return AnimatedBuilder(
          animation: Listenable.merge([
            gFFI.ffiModel,
            _codingModifierController,
          ]),
          builder: (context, _) => AndroidRemoteRail(
            collapsed: _railCollapsed,
            onCollapsedChanged: (collapsed) {
              setState(() {
                _railCollapsed = collapsed;
                if (collapsed) {
                  _operationsDrawerOpen = false;
                }
              });
              if (collapsed) {
                _maybeFlushPendingAndroidGestureHint();
              }
            },
            operationsOpen: _operationsDrawerOpen,
            keyboardVisible: imeVisible || _pcKeyboardVisible,
            touchMode: gFFI.ffiModel.touchMode,
            canToggleTouchMode: canToggleTouchMode,
            hasArmedModifiers: _codingModifierController.hasArmedModifiers,
            onOpenOperations: _toggleAndroidOperationsDrawer,
            onToggleKeyboard:
                canUseKeyboard ? _togglePreferredAndroidKeyboard : null,
            onShowDesktop: canSendWindowCombos
                ? () => sendWinD(
                      _dispatchCodingSessionKey,
                      modifierController: _codingModifierController,
                      clearUpstreamModifiers: _clearAllModifiersAndArmedKeys,
                      isPeerMacOS: _isPeerMacOS,
                    )
                : null,
            onShowAllWindows: canSendWindowCombos
                ? () => sendWinTab(
                      _dispatchCodingSessionKey,
                      modifierController: _codingModifierController,
                      clearUpstreamModifiers: _clearAllModifiersAndArmedKeys,
                      isPeerMacOS: _isPeerMacOS,
                    )
                : null,
            onToggleTouchMode:
                canToggleTouchMode ? _toggleAndroidTouchMode : null,
          ),
        );
      }),
    );
  }

  Widget _buildAndroidVirtualMouseBarOverlay(bool imeVisible) {
    final rightEdgeAvoidance =
        (!imeVisible && !_pcKeyboardVisible && !_railCollapsed)
            ? kAndroidRemoteRailWidth
            : 0.0;
    return Positioned.fill(
      child: Obx(() {
        final hasDisplays = gFFI.ffiModel.pi.displays.isNotEmpty;
        final waitForFirstImage = gFFI.ffiModel.waitForFirstImage.isTrue;
        final ready = hasDisplays && !waitForFirstImage;
        if (!ready) {
          return const SizedBox.shrink();
        }
        return AnimatedBuilder(
          animation: gFFI.ffiModel,
          builder: (context, _) {
            final canControl =
                !gFFI.ffiModel.viewOnly && !gFFI.ffiModel.isPeerAndroid;
            return AndroidVirtualMouseBar(
              visible: _virtualMouseBarVisible,
              onSendMouse: (type, button) =>
                  unawaited(inputModel.sendMouse(type, button)),
              onScroll: (delta) => unawaited(inputModel.scroll(delta)),
              onLeftHoldChanged: (held) {
                if (_virtualMouseLeftHeld == held) return;
                if (mounted) {
                  setState(() => _virtualMouseLeftHeld = held);
                } else {
                  _virtualMouseLeftHeld = held;
                }
              },
              onBlockedRectChanged: _updateVirtualMouseBlockedRect,
              wheelSensitivity: _androidWheelSensitivity,
              invertScroll: _androidInvertWheel,
              rightEdgeAvoidance: rightEdgeAvoidance,
              readOnly: !canControl,
            );
          },
        );
      }),
    );
  }

  Widget _buildAndroidShortcutBarOverlay(bool imeVisible) {
    final rightEdgeAvoidance =
        (!imeVisible && !_pcKeyboardVisible && !_railCollapsed)
            ? kAndroidRemoteRailWidth
            : 0.0;
    return Positioned.fill(
      child: Obx(() {
        final hasDisplays = gFFI.ffiModel.pi.displays.isNotEmpty;
        final waitForFirstImage = gFFI.ffiModel.waitForFirstImage.isTrue;
        final ready = hasDisplays && !waitForFirstImage;
        if (!ready) {
          return const SizedBox.shrink();
        }
        return AnimatedBuilder(
          animation: gFFI.ffiModel,
          builder: (context, _) {
            final canControl =
                !gFFI.ffiModel.viewOnly && gFFI.ffiModel.keyboard;
            return AndroidShortcutFloatingBar(
              visible: _shortcutBarVisible,
              onDispatchKey: _dispatchCodingSessionKey,
              inputModel: inputModel,
              sessionId: sessionId,
              modifierController: _codingModifierController,
              clearUpstreamModifiers: _clearAllModifiersAndArmedKeys,
              isPeerMacOS: _isPeerMacOS,
              readOnly: !canControl,
              onPaste: canControl ? _handleToolbarPaste : null,
              onClose: () => _setShortcutBarVisible(false),
              initialCustomShortcuts: _androidCustomShortcuts,
              onCustomShortcutsChanged: (list) {
                _androidCustomShortcuts = list;
              },
              blockedRectAncestorKey: _mobileBodyStackKey,
              onBlockedRectChanged: _updateShortcutBarBlockedRect,
              rightEdgeAvoidance: rightEdgeAvoidance,
            );
          },
        );
      }),
    );
  }

  Widget _buildAndroidVirtualPcKeyboardOverlay() {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Obx(() {
        final hasDisplays = gFFI.ffiModel.pi.displays.isNotEmpty;
        final waitForFirstImage = gFFI.ffiModel.waitForFirstImage.isTrue;
        final ready = hasDisplays && !waitForFirstImage;
        if (!ready) {
          return const SizedBox.shrink();
        }
        return AnimatedBuilder(
          animation: gFFI.ffiModel,
          builder: (context, _) {
            final canControl =
                !gFFI.ffiModel.viewOnly && gFFI.ffiModel.keyboard;
            return AndroidVirtualPcKeyboard(
              visible: _pcKeyboardVisible,
              modifierController: _codingModifierController,
              onDispatchKey: _dispatchCodingSessionKey,
              inputModel: inputModel,
              sessionId: sessionId,
              isPeerMacOS: _isPeerMacOS,
              readOnly: !canControl,
              onSwitchToSystemIme: canControl ? _switchToSystemIme : null,
              onOpenPromptSender: canControl
                  ? () => unawaited(_handleOpenPromptComposer())
                  : null,
              onToggleShortcutBar: canControl ? _toggleShortcutBar : null,
              onClose: () => _setVirtualPcKeyboardVisible(false),
              initialOpacity: _androidPcKeyboardOpacity,
              onOpacityChanged: (opacity) {
                _androidPcKeyboardOpacity = opacity;
              },
              onHeightChanged: _handleAndroidPcKeyboardHeightChanged,
              blockedRectAncestorKey: _mobileBodyStackKey,
              onBlockedRectChanged: _updatePcKeyboardBlockedRect,
            );
          },
        );
      }),
    );
  }

  Widget _buildAndroidImeAccessoryOverlay() {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Obx(() {
        final hasDisplays = gFFI.ffiModel.pi.displays.isNotEmpty;
        final waitForFirstImage = gFFI.ffiModel.waitForFirstImage.isTrue;
        final ready = hasDisplays && !waitForFirstImage;
        if (!ready) {
          return const SizedBox.shrink();
        }
        return AnimatedBuilder(
          animation: gFFI.ffiModel,
          builder: (context, _) {
            final canControl =
                !gFFI.ffiModel.viewOnly && gFFI.ffiModel.keyboard;
            return DeskLinkImeInsetPadding(
              child: AndroidKeyboardAccessoryBar(
                modifierController: _codingModifierController,
                onHideKeyboard: _hideSoftKeyboard,
                onSwitchToPcKeyboard:
                    canControl ? _switchToPcKeyboardFromIme : null,
                readOnly: !canControl,
                onOpenPromptComposer: canControl
                    ? () => unawaited(_handleOpenPromptComposer())
                    : null,
                onDispatchKey: _dispatchCodingSessionKey,
                onInterrupt: canControl
                    ? () => sendRawCtrlC(
                          _dispatchCodingSessionKey,
                          modifierController: _codingModifierController,
                          clearUpstreamModifiers: _clearAllModifiersAndArmedKeys,
                        )
                    : null,
                onPaste: canControl ? _handleToolbarPaste : null,
              ),
            );
          },
        );
      }),
    );
  }

  Widget _buildAndroidOperationsDrawerOverlay() {
    return Positioned(
      top: 0,
      bottom: 0,
      left: 0,
      right: _railCollapsed ? 0.0 : kAndroidRemoteRailWidth,
      child: Obx(() {
        final hasDisplays = gFFI.ffiModel.pi.displays.isNotEmpty;
        final waitForFirstImage = gFFI.ffiModel.waitForFirstImage.isTrue;
        final ready = hasDisplays && !waitForFirstImage;
        if (!ready) {
          return const SizedBox.shrink();
        }
        return AnimatedBuilder(
          animation: Listenable.merge([
            gFFI.qualityMonitorModel,
            gFFI.canvasModel,
            gFFI.ffiModel,
          ]),
          builder: (context, _) {
            final ffiModel = gFFI.ffiModel;
            final pi = ffiModel.pi;
            final isDefaultConn = gFFI.connType == ConnType.defaultConn;
            final privacyModeState = PrivacyModeState.find(widget.id);
            final canSwitchDisplay = pi.displays.length > 1 &&
                pi.currentDisplay != kAllDisplayValue &&
                (privacyModeState.isEmpty ||
                    allowDisplaySwitchInPrivacyMode(
                        pi, privacyModeState.value));
            final displayLabels = List<String>.generate(
              pi.displays.length,
              (i) => '屏幕 ${i + 1}',
              growable: false,
            );
            final canLockScreen =
                isDefaultConn && !ffiModel.viewOnly && ffiModel.keyboard;
            final canSendCtrlAltDel = canLockScreen &&
                (pi.platform == kPeerPlatformLinux || pi.sasEnabled);
            final canScroll =
                !ffiModel.viewOnly && !ffiModel.isPeerAndroid;
            final canControl = !ffiModel.viewOnly && ffiModel.keyboard;
            final canToggleTouchMode = !isWebDesktop &&
                !ffiModel.viewOnly &&
                ffiModel.keyboard &&
                !ffiModel.isPeerAndroid;
            final canToggleAudio =
                isDefaultConn && ffiModel.permissions['audio'] != false;
            final currentDisplay = pi.currentDisplay;
            final currentDisplayInfo =
                pi.tryGetDisplayIfNotAllDisplay(display: currentDisplay);
            final mq = MediaQuery.maybeOf(context);
            final currentResolution = resolveAndroidCurrentResolution(
              currentDisplay: currentDisplay,
              displayRect: ffiModel.rect,
              display: currentDisplayInfo,
              displayScale: pi.scaleOfDisplay(currentDisplay),
            );
            final originalResolution = resolveAndroidOriginalResolution(
              currentDisplay: currentDisplay,
              display: currentDisplayInfo,
              supportedResolutions: pi.resolutions,
            );
            final fitLocalResolution = mq == null
                ? null
                : resolveAndroidFitLocalResolution(
                    currentDisplay: currentDisplay,
                    localLogicalSize: Size(
                      gFFI.canvasModel.androidEffectiveViewportWidth,
                      gFFI.canvasModel.size.height,
                    ),
                    devicePixelRatio: mq.devicePixelRatio,
                    isVirtualDisplayResolution:
                        ffiModel.isVirtualDisplayResolution,
                    supportedResolutions: pi.resolutions,
                  );
            final supportedResolutions =
                buildAndroidSupportedResolutions(pi.resolutions);

            return AndroidOperationsDrawer(
              isOpen: _operationsDrawerOpen,
              deviceName: _resolveAndroidSessionTitle(),
              connectionLabel: _resolveAndroidConnectionLabel(),
              trafficLabel: _formatAndroidTrafficLabel(),
              securityLabel: _resolveAndroidSecurityLabel(),
              liveMetricsSummary: _buildAndroidLiveMetricsSummary(),
              modifierController: _codingModifierController,
              imageQuality: _androidImageQuality,
              customImageQuality: _androidCustomImageQuality,
              targetFps: gFFI.qualityMonitorModel.targetFps,
              trueColor: _androidTrueColor,
              trueColorSupported: versionCmp(pi.version, '1.2.4') >= 0,
              viewStyle: _androidViewStyle,
              isZoomed: isCanvasZoomedOrPanned(gFFI.canvasModel),
              displayCount: canSwitchDisplay ? pi.displays.length : 1,
              currentDisplay: currentDisplay,
              displayLabels: displayLabels,
              currentResolution: currentResolution,
              originalResolution: originalResolution,
              fitLocalResolution: fitLocalResolution,
              supportedResolutions: supportedResolutions,
              onSelectResolution: (canControl &&
                      currentDisplay != kAllDisplayValue)
                  ? (w, h) => unawaited(_selectAndroidRemoteResolution(w, h))
                  : null,
              metricsVisible: gFFI.qualityMonitorModel.show,
              touchMode: ffiModel.touchMode,
              audioMuted: _androidAudioMuted,
              orientationLocked: _landscapeLocked,
              canvasLocked: gFFI.canvasModel.locked,
              viewOnly: ffiModel.viewOnly,
              forceAlwaysRelay: _androidForceRelay,
              isPeerMacOS: _isPeerMacOS,
              codingKeyboardExpanded: _codingKeyboardExpanded,
              canLockScreen: canLockScreen,
              canSendCtrlAltDel: canSendCtrlAltDel,
              androidPeerActions: _buildAndroidPeerNavActions(),
              pointerSensitivity: _androidPointerSensitivity,
              onPointerSensitivityChanged:
                  canControl ? _setAndroidPointerSensitivity : null,
              enablePointerAcceleration: _androidPointerAcceleration,
              onEnablePointerAccelerationChanged:
                  canControl ? _setAndroidPointerAcceleration : null,
              wheelSensitivity: _androidWheelSensitivity,
              onWheelSensitivityChanged:
                  canControl ? _setAndroidWheelSensitivity : null,
              invertWheel: _androidInvertWheel,
              onInvertWheelChanged: canControl
                  ? (v) => unawaited(_setAndroidInvertWheel(v))
                  : null,
              cursorSizeDp: _androidCursorSizeDp,
              onCursorSizeChanged: _setAndroidCursorSizeDp,
              cursorHaloEnabled: _androidCursorHaloEnabled,
              onCursorHaloChanged: _setAndroidCursorHaloEnabled,
              tapRippleEnabled: _androidTapRippleEnabled,
              onTapRippleChanged: _setAndroidTapRippleEnabled,
              virtualMouseBarVisible: _virtualMouseBarVisible,
              onVirtualMouseBarVisibleChanged:
                  (canControl && !ffiModel.isPeerAndroid)
                      ? _setVirtualMouseBarVisible
                      : null,
              touchSingleFingerPanOnly: _androidTouchSingleFingerPanOnly,
              onTouchSingleFingerPanOnlyChanged:
                  canControl ? _setAndroidTouchSingleFingerPanOnly : null,
              touchTwoFingerPanOnly: _androidTouchTwoFingerPanOnly,
              onTouchTwoFingerPanOnlyChanged:
                  canControl ? _setAndroidTouchTwoFingerPanOnly : null,
              virtualPcKeyboardVisible: _pcKeyboardVisible,
              onToggleVirtualPcKeyboard:
                  canControl ? _setVirtualPcKeyboardVisible : null,
              virtualPcKeyboardOpacity: _androidPcKeyboardOpacity,
              onVirtualPcKeyboardOpacityChanged:
                  canControl ? _setAndroidPcKeyboardOpacity : null,
              onOpenSystemIme: canControl
                  ? () {
                      _closeAndroidOperationsDrawer();
                      _switchToSystemIme();
                    }
                  : null,
              shortcutBarVisible: _shortcutBarVisible,
              onToggleShortcutBar:
                  canControl ? _setShortcutBarVisible : null,
              onClose: _closeAndroidOperationsDrawer,
              onCollapseRail: () {
                unawaited(DeskLinkHaptics.selection());
                setState(() {
                  _operationsDrawerOpen = false;
                  _railCollapsed = true;
                });
                _maybeFlushPendingAndroidGestureHint();
              },
              onCodingKeyboardExpandedChanged: (expanded) =>
                  setState(() => _codingKeyboardExpanded = expanded),
              onToggleViewOnly: (v) => unawaited(_toggleAndroidViewOnly(v)),
              onToggleForceRelay: (v) => unawaited(_toggleAndroidForceRelay(v)),
              onOpenPromptComposer: canControl
                  ? () {
                      _closeAndroidOperationsDrawer();
                      unawaited(_handleOpenPromptComposer());
                    }
                  : null,
              onPaste: canControl
                  ? () async {
                      _closeAndroidOperationsDrawer();
                      await _handleToolbarPaste();
                    }
                  : null,
              onInterrupt: canControl
                  ? () => sendRawCtrlC(
                        _dispatchCodingSessionKey,
                        modifierController: _codingModifierController,
                        clearUpstreamModifiers: _clearAllModifiersAndArmedKeys,
                      )
                  : null,
              onSwitchWindow: canControl
                  ? () => sendAltTab(
                        _dispatchCodingSessionKey,
                        modifierController: _codingModifierController,
                        clearUpstreamModifiers: _clearAllModifiersAndArmedKeys,
                        isPeerMacOS: _isPeerMacOS,
                      )
                  : null,
              onScroll: canScroll
                  ? (delta) => unawaited(inputModel.scroll(delta))
                  : null,
              onSelectQuality: (q) =>
                  unawaited(_selectAndroidImageQuality(q)),
              onSelectCustomQuality: (q) =>
                  unawaited(_selectAndroidCustomImageQuality(q)),
              onSelectTargetFps: (fps) {
                _relaySmoothController.markUserManualOverride();
                unawaited(
                  gFFI.qualityMonitorModel.setTargetFps(sessionId, fps),
                );
              },
              onToggleTrueColor: (enabled) =>
                  unawaited(_toggleAndroidTrueColor(enabled)),
              onSelectViewStyle: (style) =>
                  unawaited(_selectAndroidViewStyle(style)),
              onResetZoom: () => resetCanvasViewportToFit(gFFI.canvasModel),
              onSelectDisplay: canSwitchDisplay
                  ? (index) {
                      if (index == pi.currentDisplay) return;
                      _beginAndroidSwitchCapsule(
                        index == kAllDisplayValue
                            ? '正在切换至全部屏幕…'
                            : '正在切换至显示器 ${index + 1}…',
                        expectedDisplay: index,
                      );
                      openMonitorInTheSameTab(index, gFFI, pi);
                      setState(() {});
                    }
                  : null,
              onToggleMetrics: () => unawaited(_toggleMetricsHud()),
              onSelectTouchMode:
                  canToggleTouchMode ? _setAndroidTouchMode : null,
              onToggleAudio: canToggleAudio
                  ? () => unawaited(_toggleAndroidAudio())
                  : null,
              onToggleOrientation: _toggleOrientationLock,
              onToggleCanvasLocked: (locked) =>
                  gFFI.canvasModel.setLocked(locked),
              onRefreshVideo: pi.version.isNotEmpty
                  ? () {
                      _closeAndroidOperationsDrawer();
                      unawaited(sessionRefreshVideo(sessionId, pi));
                    }
                  : null,
              onLockScreen: canLockScreen
                  ? () {
                      _closeAndroidOperationsDrawer();
                      unawaited(bind.sessionLockScreen(sessionId: sessionId));
                    }
                  : null,
              onSendCtrlAltDel: canSendCtrlAltDel
                  ? () {
                      _closeAndroidOperationsDrawer();
                      unawaited(bind.sessionCtrlAltDel(sessionId: sessionId));
                    }
                  : null,
              onDisconnect: () {
                _closeAndroidOperationsDrawer();
                unawaited(_requestCloseSession());
              },
            );
          },
        );
      }),
    );
  }

  Widget _buildViewportMap() {
    return Positioned(
      left: 12,
      top: 54,
      child: Obx(() {
        if (!_hasReceivedFirstImage.value || _isReconnecting.value) {
          return const SizedBox.shrink();
        }
        final canvas = gFFI.canvasModel;
        return AnimatedBuilder(
          animation: canvas,
          builder: (context, _) {
            if (canvas.locked) return const SizedBox.shrink();
            final geometry = ViewportMapGeometry(
              Size(canvas.getDisplayWidth() * canvas.scale,
                  canvas.getDisplayHeight() * canvas.scale),
              Size(canvas.androidEffectiveViewportWidth, canvas.size.height),
              Offset(canvas.x, canvas.y + canvas.getAdjustY()),
            );
            if (!geometry.visible) return const SizedBox.shrink();
            return AndroidViewportMap(
              geometry: geometry,
              image: gFFI.imageModel,
              panBy: (dx, dy) => canvas.panBy(
                geometry.origin.dx + dx - canvas.x,
                geometry.origin.dy + dy - canvas.y - canvas.getAdjustY(),
              ),
            );
          },
        );
      }),
    );
  }

  Widget _buildAndroidQuickZoomResetOverlay(bool imeVisible) {
    return Positioned(
      top: 12.0,
      left: 12.0,
      child: Obx(() {
        final hasFirstImage = _hasReceivedFirstImage.value;
        final reconnecting = _isReconnecting.value;
        final canShowBase = isAndroid &&
            hasFirstImage &&
            !imeVisible &&
            !_pcKeyboardVisible &&
            !_operationsDrawerOpen &&
            !reconnecting;
        if (!canShowBase) {
          return const SizedBox.shrink();
        }
        return AnimatedBuilder(
          animation: gFFI.canvasModel,
          builder: (context, _) {
            final canvas = gFFI.canvasModel;
            if (!isCanvasZoomedOrPanned(canvas)) {
              return const SizedBox.shrink();
            }
            final fit = canvas.fitScale;
            final safeFit = fit.isFinite && fit > 0 ? fit : 1.0;
            final ratio = canvas.scale.isFinite && canvas.scale > 0
                ? canvas.scale / safeFit
                : 1.0;
            final percent = (ratio * 100).round().clamp(10, 9999);
            return Semantics(
              button: true,
              label: '重置缩放',
              child: GestureDetector(
                key: const ValueKey('android-quick-zoom-reset-pill'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  unawaited(DeskLinkHaptics.selection());
                  resetCanvasViewportToFit(canvas);
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11.0,
                    vertical: 6.5,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xE622242A),
                    borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x40000000),
                        blurRadius: 10,
                        offset: Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.fit_screen_rounded,
                        size: 14.0,
                        color: Color(0xFF3B82F6),
                      ),
                      const SizedBox(width: 6.0),
                      Text(
                        '$percent% · 还原',
                        style: DeskLinkTypeScale.caption(
                          context,
                          color: DeskLinkTheme.darkTextPrimary,
                          fontWeight: FontWeight.w600,
                          tabular: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      }),
    );
  }

  Widget _buildAndroidTopStatusCapsulesOverlay(bool imeVisible) {
    final rightEdgeAvoidance =
        (!imeVisible && !_pcKeyboardVisible && !_railCollapsed)
            ? kAndroidRemoteRailWidth
            : 0.0;
    return Positioned(
      top: 12.0,
      left: 12.0,
      right: rightEdgeAvoidance + 12.0,
      child: Center(
        child: Obx(() {
          final switchLabel = _switchStatusLabel.value;
          final pinchLabel = _pinchZoomBadgeLabel.value;
          final weakNetVisible = _showWeakNetworkQuickPill.value;
          final hintText = _gestureHintText.value;
          final isReconnecting = _isReconnecting.value;
          final showWeakNet = weakNetVisible &&
              !_weakNetworkPillDismissed &&
              _androidImageQuality != kRemoteImageQualityLow &&
              !isReconnecting &&
              !imeVisible &&
              !_pcKeyboardVisible &&
              !_operationsDrawerOpen;
          final showHint = hintText != null && !_isAndroidGestureHintSuppressed;
          final bool isInteractiveCapsule;
          final Widget child;
          if (switchLabel != null) {
            isInteractiveCapsule = false;
            child = DeskLinkSwitchStatusCapsule(
              key: const ValueKey('desklink-switch-status-capsule'),
              label: switchLabel,
            );
          } else if (pinchLabel != null) {
            isInteractiveCapsule = false;
            child = _AndroidPinchZoomBadge(
              key: const ValueKey('android-pinch-zoom-badge'),
              label: pinchLabel,
            );
          } else if (showWeakNet) {
            isInteractiveCapsule = true;
            child = _AndroidWeakNetworkQuickPill(
              key: const ValueKey('android-weak-network-pill'),
              onSwitchToLow: () {
                unawaited(DeskLinkHaptics.selection());
                _weakNetworkConditionStartedAt = null;
                _showWeakNetworkQuickPill.value = false;
                unawaited(_selectAndroidImageQuality(kRemoteImageQualityLow));
              },
              onDismiss: () {
                unawaited(DeskLinkHaptics.selection());
                _weakNetworkPillDismissed = true;
                _weakNetworkConditionStartedAt = null;
                _showWeakNetworkQuickPill.value = false;
              },
            );
          } else if (showHint) {
            isInteractiveCapsule = false;
            child = AndroidGestureHintCapsule(
              key: AndroidGestureHintCapsule.capsuleKey,
              text: hintText,
              touchMode: _gestureHintTouchMode,
            );
          } else {
            isInteractiveCapsule = false;
            child = const SizedBox.shrink();
          }
          final enterDuration = DeskLinkMotion.effectiveDuration(
            context,
            DeskLinkMotion.toastEnter,
          );
          final exitDuration = DeskLinkMotion.effectiveDuration(
            context,
            DeskLinkMotion.toastExit,
          );
          return IgnorePointer(
            ignoring: !isInteractiveCapsule,
            child: AnimatedSwitcher(
              duration: enterDuration,
              reverseDuration: exitDuration,
              transitionBuilder: (widget, animation) {
                if (enterDuration == Duration.zero) {
                  return widget;
                }
                final curved = CurvedAnimation(
                  parent: animation,
                  curve: DeskLinkMotion.easeOut,
                  reverseCurve: DeskLinkMotion.easeIn,
                );
                return FadeTransition(
                  opacity: curved,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0.0, -0.25),
                      end: Offset.zero,
                    ).animate(curved),
                    child: widget,
                  ),
                );
              },
              child: child,
            ),
          );
        }),
      ),
    );
  }

  void _updateCodingToolbarBlockedRect(Rect? rect) {
    if (_codingToolbarBlockedRect != null) {
      gFFI.cursorModel.removeBlockedRect(_codingToolbarBlockedRect!);
    }
    _codingToolbarBlockedRect = rect;
    if (rect != null) {
      gFFI.cursorModel.addBlockedRect(rect);
    }
  }

  void openKeyboard() {
    final allowWaylandKeyboard =
        mainGetPeerBoolOptionSync(widget.id, kPeerOptionAllowWaylandKeyboard);
    if (shouldShowWaylandKeyboardPrompt(
      connectionId: sessionId.toString(),
      isWaylandPeer: _shouldGateKeyboardForWayland(),
      allowWaylandKeyboardRemembered: allowWaylandKeyboard,
    )) {
      inputModel.keyboardInputAllowed = false;
      showWaylandKeyboardInputWarningDialog(
        id: widget.id,
        connectionId: sessionId.toString(),
        ffi: gFFI,
        onEnable: () async {
          unawaited(_openKeyboardUnlocked());
        },
      );
      return;
    }
    unawaited(_openKeyboardUnlocked());
  }

  Future<void> _openKeyboardUnlocked() async {
    if (_openingKeyboard || !mounted || !_isCurrentSessionGeneration) return;
    if (_pcKeyboardVisible) {
      setState(() {
        _pcKeyboardVisible = false;
        _androidPcKeyboardHeight = 0.0;
      });
      _scheduleAndroidBottomOcclusionApply();
    }
    _openingKeyboard = true;
    final token = ++_openKeyboardToken;
    var handedOffToTimer = false;
    try {
      inputModel.keyboardInputAllowed = true;
      await gFFI.invokeMethod("enable_soft_keyboard", true);
      if (!mounted ||
          !_isCurrentSessionGeneration ||
          token != _openKeyboardToken) {
        return;
      }
      final initialBuffer = isIOS ? initText : androidImeInitText;
      // destroy first, so that our _value trick can work
      _imeInputGuard.runBufferReset(() {
        _value = initialBuffer;
        _textController.value = TextEditingValue(
          text: _value,
          selection: TextSelection.collapsed(offset: _value.length),
        );
      });
      setState(() => _showEdit = false);
      _timer?.cancel();
      handedOffToTimer = true;
      _timer = Timer(kMobileDelaySoftKeyboard, () {
        if (!mounted ||
            !_isCurrentSessionGeneration ||
            token != _openKeyboardToken) {
          if (token == _openKeyboardToken) {
            _openingKeyboard = false;
          }
          return;
        }
        // show now, and sleep a while to requestFocus to
        // make sure edit ready, so that keyboard won't show/hide/show/hide happen
        setState(() => _showEdit = true);
        _timer?.cancel();
        _timer = Timer(kMobileDelaySoftKeyboardFocus, () {
          if (token == _openKeyboardToken) {
            _openingKeyboard = false;
          }
          if (!mounted ||
              !_isCurrentSessionGeneration ||
              token != _openKeyboardToken) {
            return;
          }
          if (!isAndroid) {
            SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
                overlays: SystemUiOverlay.values);
          }
          _mobileFocusNode.requestFocus();
        });
      });
    } finally {
      if (!handedOffToTimer && token == _openKeyboardToken) {
        _openingKeyboard = false;
      }
    }
  }

  Widget _bottomWidget() => isAndroid
      ? const Offstage()
      : (_showGestureHelp
          ? getGestureHelp()
          : (_showBar && gFFI.ffiModel.pi.displays.isNotEmpty
              ? getBottomAppBar()
              : Offstage()));

  @override
  Widget build(BuildContext context) {
    final keyboardIsVisible =
        keyboardVisibilityController.isVisible && _showEdit;
    final showActionButton = (!isAndroid && keyboardIsVisible) ||
        _showGestureHelp ||
        (!isAndroid && !_showBar);

    return WillPopScope(
      onWillPop: () async {
        if (isAndroid && _operationsDrawerOpen) {
          unawaited(DeskLinkHaptics.selection());
          _closeAndroidOperationsDrawer();
          return false;
        }
        unawaited(_requestCloseSession());
        return false;
      },
      child: Scaffold(
          backgroundColor: isAndroid ? const Color(0xFF000000) : null,
          resizeToAvoidBottomInset: false,
          // workaround for https://github.com/rustdesk/rustdesk/issues/3131
          floatingActionButtonLocation: (!isAndroid && keyboardIsVisible)
              ? FABLocation(FloatingActionButtonLocation.endFloat, 0, -35)
              : null,
          floatingActionButton: !showActionButton
              ? null
              : FloatingActionButton(
                  mini: !keyboardIsVisible,
                  child: Icon(
                    (keyboardIsVisible || _showGestureHelp)
                        ? Icons.expand_more
                        : Icons.expand_less,
                    color: Colors.white,
                  ),
                  backgroundColor: MyTheme.accent,
                  onPressed: () {
                    setState(() {
                      if (keyboardIsVisible) {
                        _showEdit = false;
                        gFFI.invokeMethod("enable_soft_keyboard", false);
                        _mobileFocusNode.unfocus();
                        _physicalFocusNode.requestFocus();
                      } else if (_showGestureHelp) {
                        _showGestureHelp = false;
                      } else {
                        _showBar = !_showBar;
                      }
                    });
                  }),
          bottomNavigationBar: isAndroid
              ? null
              : Obx(() {
                  final piNotSet = gFFI.ffiModel.pi.isSet.isFalse;
                  final waiting = gFFI.ffiModel.waitForFirstImage.isTrue;
                  if (piNotSet || waiting) {
                    return const Offstage();
                  }
                  return _bottomWidget();
                }),
          body: BlockableOverlay(
            state: _blockableOverlayState,
            underlying: Stack(
              fit: StackFit.expand,
              children: [
                Obx(() {
                  _bodyOverlayEntry ??=
                      OverlayEntry(builder: _buildBodyOverlay);
                  _bodyOverlayAttached = true;
                  return getRawKeyBody(
                    Overlay(
                      key: _bodyOverlayKey,
                      initialEntries: [_bodyOverlayEntry!],
                    ),
                  );
                }),
                Positioned.fill(child: _buildReconnectingBannerLayer()),
                Positioned.fill(child: _buildConnectingStageLayer()),
                Positioned.fill(
                  child: DeskLinkRelayNotice(monitor: gFFI.qualityMonitorModel),
                ),
              ],
            ),
          )),
    );
  }

  Widget _buildBodyOverlay(BuildContext context) {
    return Container(
      color: isAndroid ? const Color(0xFF000000) : kColorCanvas,
      child: isWebDesktop
          ? getBodyForDesktopWithListener()
          : SafeArea(
              child: OrientationBuilder(builder: (ctx, orientation) {
                if (_currentOrientation != orientation) {
                  _orientationTimer?.cancel();
                  _orientationTimer = Timer(
                      Duration(milliseconds: isAndroid ? 60 : 200), () {
                    if (!mounted || !_isCurrentSessionGeneration) {
                      return;
                    }
                    gFFI.dialogManager.resetMobileActionsOverlay(ffi: gFFI);
                    _currentOrientation = orientation;
                    gFFI.canvasModel.updateViewStyle();
                  });
                }
                final imeVisible =
                    keyboardVisibilityController.isVisible && _showEdit;
                if (isAndroid) {
                  final imeBottomOcclusion = resolveAndroidBottomOcclusion(
                    systemImeVisible: imeVisible,
                    systemImeInset: _androidImeBottomInset.value,
                    promptSheetOpen: _promptSheetOpen,
                    pcKeyboardVisible: _pcKeyboardVisible,
                    pcKeyboardHeight: _androidPcKeyboardHeight,
                  );
                  final rightRailOcclusion =
                      (!imeVisible && !_pcKeyboardVisible && !_railCollapsed)
                          ? kAndroidRemoteRailWidth
                          : 0.0;
                  _scheduleAndroidPanOcclusionSync(
                    imeBottomOcclusion: imeBottomOcclusion,
                    rightRailOcclusion: rightRailOcclusion,
                  );
                }
                final ffiModel = Provider.of<FfiModel>(context);
                final remoteCanvas = RawPointerMouseRegion(
                  safeAreaLocal: true,
                  cursor: ffiModel.keyboard
                      ? SystemMouseCursors.none
                      : MouseCursor.defer,
                  inputModel: inputModel,
                  child: Container(
                    color: isAndroid
                        ? const Color(0xFF000000)
                        : MyTheme.canvasColor,
                    child: isAndroid
                        ? Selector<CanvasModel, (bool, String)>(
                            selector: (_, canvas) => (
                              canvas.locked,
                              canvas.viewStyle.style,
                            ),
                            child: getBodyForMobile(),
                            builder: (_, canvasState, child) =>
                                AndroidPointerEngine(
                              ffi: gFFI,
                              config: AndroidPointerEngineConfig(
                                touchMode: ffiModel.touchMode,
                                viewOnly: ffiModel.viewOnly,
                                canvasLocked: canvasState.$1,
                                relativeMouseMode:
                                    inputModel.relativeMouseMode.value,
                                isPeerAndroid: ffiModel.isPeerAndroid,
                                isOriginalViewStyle:
                                    canvasState.$2 == kRemoteViewStyleOriginal,
                                pointerSensitivity: _androidPointerSensitivity,
                                enablePointerAcceleration:
                                    _androidPointerAcceleration,
                                wheelSensitivity: _androidWheelSensitivity,
                                touchSingleFingerPanOnly:
                                    _androidTouchSingleFingerPanOnly,
                                touchTwoFingerPanOnly:
                                    _androidTouchTwoFingerPanOnly,
                              ),
                              isExternalLeftHoldActive: () =>
                                  isSpecialHoldDragActive ||
                                  _virtualMouseLeftHeld,
                              onTapRipple: _androidTapRippleEnabled
                                  ? _pointerFeedbackController.triggerTapRipple
                                  : null,
                              onLongPressHalo:
                                  _pointerFeedbackController.setLongPressHalo,
                              onTouchLongPressProgress:
                                  _pointerFeedbackController
                                      .setTouchLongPressProgress,
                              getCursorScreenPosition:
                                  _resolveAndroidCursorScreenPosition,
                              onPinchZoomScaleChanged:
                                  _handleAndroidPinchZoomScaleChanged,
                              child: child!,
                            ),
                          )
                        : (inputModel.isPhysicalMouse.value
                            ? getBodyForMobile()
                            : RawTouchGestureDetectorRegion(
                                child: getBodyForMobile(),
                                ffi: gFFI,
                              )),
                  ),
                );
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    remoteCanvas,
                    if (isAndroid && !imeVisible && !_pcKeyboardVisible &&
                        !_promptSheetOpen && !_operationsDrawerOpen)
                      Positioned(
                        bottom: 12,
                        right: _railCollapsed ? 12 : kAndroidRemoteRailWidth + 12,
                        child: QualityMonitor(
                          gFFI.qualityMonitorModel,
                          ffiModel: gFFI.ffiModel,
                          canvasModel: gFFI.canvasModel,
                          showDeskLinkHud: true,
                          onCloseHud: _toggleMetricsHud,
                          connectedAt: _connectedAt,
                        ),
                      ),
                    if (isAndroid)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: RepaintBoundary(
                            child: _AndroidPointerFeedbackOverlay(
                              controller: _pointerFeedbackController,
                            ),
                          ),
                        ),
                      ),
                    if (isAndroid)
                      _buildAndroidShortcutBarOverlay(imeVisible),
                    if (isAndroid)
                      _buildAndroidVirtualMouseBarOverlay(imeVisible),
                    if (isAndroid)
                      _buildAndroidVirtualPcKeyboardOverlay(),
                    if (isAndroid &&
                        imeVisible &&
                        !_promptSheetOpen &&
                        !_pcKeyboardVisible)
                      _buildAndroidImeAccessoryOverlay(),
                    if (isAndroid && !imeVisible && !_pcKeyboardVisible)
                      _buildAndroidRightRailOverlay(imeVisible),
                    if (isAndroid)
                      _buildAndroidOperationsDrawerOverlay(),
                    if (isAndroid)
                      _buildAndroidQuickZoomResetOverlay(imeVisible),
                    if (isAndroid && !imeVisible && !_pcKeyboardVisible &&
                        !_promptSheetOpen && !_operationsDrawerOpen)
                      _buildViewportMap(),
                    if (isAndroid)
                      _buildAndroidTopStatusCapsulesOverlay(imeVisible),
                    if (isAndroid)
                      Positioned(
                        left: 0,
                        bottom: 0,
                        width: 0,
                        height: 0,
                        child: _AndroidImeInsetObserver(
                          onBottomInsetChanged:
                              _handleObservedAndroidImeBottomInset,
                        ),
                      ),
                  ],
                );
              }),
            ),
    );
  }

  void _scheduleAndroidPanOcclusionSync({
    required double imeBottomOcclusion,
    required double rightRailOcclusion,
  }) {
    if (_lastScheduledImeOcclusion == imeBottomOcclusion &&
        _lastScheduledRailOcclusion == rightRailOcclusion) {
      return;
    }
    _lastScheduledImeOcclusion = imeBottomOcclusion;
    _lastScheduledRailOcclusion = rightRailOcclusion;
    if (_panOcclusionSyncScheduled) return;
    _panOcclusionSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _panOcclusionSyncScheduled = false;
      if (!mounted || !_isCurrentSessionGeneration) return;
      gFFI.canvasModel.updateAndroidPanOcclusion(
        imeBottomOcclusion: _lastScheduledImeOcclusion,
        rightRailOcclusion: _lastScheduledRailOcclusion,
      );
    });
  }

  bool _handleLocalKeyEvent(KeyEvent event) {
    final textValue = _textController.value;
    final isImeComposing = _showEdit &&
        _mobileFocusNode.hasFocus &&
        textValue.isComposingRangeValid &&
        !textValue.composing.isCollapsed;
    if (!_promptSheetOpen &&
        !isImeComposing &&
        gFFI.ffiModel.pi.isSet.isTrue &&
        inputModel.keyboardInputAllowed &&
        !inputModel.isViewOnly &&
        (_physicalFocusNode.hasFocus || _mobileFocusNode.hasFocus)) {
      if (event is KeyUpEvent &&
          _interceptedArmedKeys.remove(event.logicalKey)) {
        return true;
      }
      if (_codingModifierController.hasArmedModifiers &&
          (event is KeyDownEvent || event is KeyRepeatEvent) &&
          !isModifierLogicalKey(event.logicalKey)) {
        final keyName = resolveCodingKeyNameFromKeyEvent(event);
        if (keyName != null) {
          _interceptedArmedKeys.add(event.logicalKey);
          _sendKeyWithStickyModifiers(keyName);
          return true;
        }
      }
    }
    return handleMobileLocalKeyEvent(event,
        remoteFocused: _physicalFocusNode.hasPrimaryFocus,
        inputModel: inputModel);
  }

  Widget getRawKeyBody(Widget child) {
    final keyScopedChild = gFFI.ffiModel.pi.isSet.isTrue
        ? RawKeyFocusScope(
            focusNode: _physicalFocusNode,
            inputModel: inputModel,
            child: child,
          )
        : child;
    if (!isWebDesktop) {
      return keyScopedChild;
    }
    final ffiModel = Provider.of<FfiModel>(context);
    return RawPointerMouseRegion(
      cursor: ffiModel.keyboard ? SystemMouseCursors.none : MouseCursor.defer,
      inputModel: inputModel,
      child: keyScopedChild,
    );
  }

  String _resolveAndroidSessionTitle() {
    if (!isTest) {
      final normId = DeskLinkAccountStore.normalizePeerId(widget.id);
      for (final device in DeskLinkAccountStore.instance.windowsDevices) {
        if (DeskLinkAccountStore.normalizePeerId(device.peerId) == normId) {
          final name = device.displayName.trim();
          if (name.isNotEmpty) return name;
        }
      }
    }
    final host = gFFI.ffiModel.pi.hostname.trim();
    if (host.isNotEmpty) return host;
    return DeskLinkLabels.appDisplayName;
  }

  Widget getBottomAppBar() {
    final ffiModel = Provider.of<FfiModel>(context);
    final row = Row(
      mainAxisSize: MainAxisSize.max,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: <Widget>[
        Flexible(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                    IconButton(
                      color: Colors.white,
                      tooltip: '返回设备页',
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        unawaited(_requestCloseSession());
                      },
                    ),
                    IconButton(
                      color: Colors.white,
                      tooltip: '显示与缩放',
                      icon: const Icon(Icons.tv),
                      onPressed: () {
                        setState(() => _showEdit = false);
                        showOptions(context, widget.id, gFFI.dialogManager);
                      },
                    ),
                  ] +
                  (isWebDesktop || ffiModel.viewOnly || !ffiModel.keyboard
                      ? []
                      : gFFI.ffiModel.isPeerAndroid
                          ? [
                              IconButton(
                                  color: Colors.white,
                                  tooltip: '软键盘',
                                  icon: const Icon(Icons.keyboard),
                                  onPressed: openKeyboard),
                              IconButton(
                                color: Colors.white,
                                icon: const Icon(Icons.build),
                                onPressed: () => gFFI.dialogManager
                                    .toggleMobileActionsOverlay(ffi: gFFI),
                              ),
                            ]
                          : [
                              IconButton(
                                  color: Colors.white,
                                  tooltip: '软键盘',
                                  icon: const Icon(Icons.keyboard),
                                  onPressed: openKeyboard),
                              IconButton(
                                color: Colors.white,
                                tooltip: '触控与手势',
                                icon: Icon(gFFI.ffiModel.touchMode
                                    ? Icons.touch_app
                                    : Icons.mouse),
                                onPressed: () => setState(
                                    () => _showGestureHelp = !_showGestureHelp),
                              ),
                            ]) +
                  (isWeb
                      ? []
                      : <Widget>[
                          futureBuilder(
                              future: gFFI.invokeMethod(
                                  "get_value", "KEY_IS_SUPPORT_VOICE_CALL"),
                              hasData: (isSupportVoiceCall) => IconButton(
                                    color: Colors.white,
                                    icon: const Icon(Icons.message),
                                    onPressed: () => onPressedTextChat(widget.id),
                                  )),
                        ]) +
                  [
                    IconButton(
                      key: _moreActionsButtonKey,
                      color: Colors.white,
                      tooltip: '更多控制',
                      icon: const Icon(Icons.more_vert),
                      onPressed: () {
                        setState(() => _showEdit = false);
                        showActions(widget.id);
                      },
                    ),
                  ],
            ),
          ),
        ),
        Obx(() => IconButton(
              color: Colors.white,
              tooltip: '收起控制栏',
              icon: const Icon(Icons.expand_more),
              onPressed: gFFI.ffiModel.waitForFirstImage.isTrue
                  ? null
                  : () {
                      setState(() => _showBar = !_showBar);
                    },
            )),
      ],
    );

    return BottomAppBar(
      elevation: 10,
      color: MyTheme.accent,
      child: row,
    );
  }

  bool get showCursorPaint =>
      !gFFI.ffiModel.isPeerAndroid &&
      !gFFI.canvasModel.cursorEmbedded &&
      !gFFI.inputModel.relativeMouseMode.value;

  Widget getBodyForMobile() {
    final keyboardIsVisible =
        keyboardVisibilityController.isVisible && _showEdit;
    final reserveFabSpace = (!isAndroid && keyboardIsVisible) ||
        _showGestureHelp ||
        (!isAndroid && !_showBar);
    final showCodingToolbar = !isAndroid &&
        !isWebDesktop &&
        gFFI.ffiModel.pi.displays.isNotEmpty &&
        gFFI.ffiModel.waitForFirstImage.isFalse;
    final canToggleTouchMode = !isWebDesktop &&
        !gFFI.ffiModel.viewOnly &&
        gFFI.ffiModel.keyboard &&
        !gFFI.ffiModel.isPeerAndroid;
    return Container(
        color: isAndroid ? const Color(0xFF000000) : MyTheme.canvasColor,
        child: Stack(
            key: _mobileBodyStackKey,
            fit: StackFit.expand,
            children: () {
          _cachedMobileVideoLayer ??= RepaintBoundary(
            key: ValueKey('desklink-video-${widget.id}'),
            child: ImagePaint(
              ffiModel: gFFI.ffiModel,
              isInMotionListenable: _samplingController.isInMotionListenable,
            ),
          );
          final paints = [
            _cachedMobileVideoLayer!,
            if (!isAndroid)
              Positioned(
                top: 10,
                right: 10,
                child: QualityMonitor(
                  gFFI.qualityMonitorModel,
                  ffiModel: gFFI.ffiModel,
                  canvasModel: gFFI.canvasModel,
                  showDeskLinkHud: true,
                  onCloseHud: _toggleMetricsHud,
                  connectedAt: _connectedAt,
                ),
              ),
            if (!isAndroid)
              Obx(() {
                final chatKeyboardRequested =
                    gFFI.chatModel.softKeyboardRequested.value;
                return KeyHelpTools(
                    keyboardIsVisible: keyboardVisibilityController.isVisible &&
                        (_showEdit || chatKeyboardRequested),
                    showGestureHelp: _showGestureHelp);
              }),
            buildHiddenSoftKeyboardPositioned(
              visible: _showEdit,
              focusNode: _mobileFocusNode,
              controller: _textController,
              onKeyEvent: (_, event) {
                final val = _textController.value;
                if (val.isComposingRangeValid && !val.composing.isCollapsed) {
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.backspace ||
                    event.logicalKey == LogicalKeyboardKey.enter ||
                    event.logicalKey == LogicalKeyboardKey.numpadEnter) {
                  final keyName =
                      event.logicalKey == LogicalKeyboardKey.backspace
                          ? 'VK_BACK'
                          : 'VK_RETURN';
                  if (event is KeyDownEvent || event is KeyRepeatEvent) {
                    if (_imeInputGuard.shouldSuppressHardwareKey(keyName)) {
                      _suppressedHardwareKeys.add(event.logicalKey);
                      return KeyEventResult.handled;
                    }
                    _suppressedHardwareKeys.remove(event.logicalKey);
                    _imeInputGuard.recordHardwareKey(keyName);
                  } else if (event is KeyUpEvent &&
                      _suppressedHardwareKeys.remove(event.logicalKey)) {
                    return KeyEventResult.handled;
                  }
                }
                return KeyEventResult.ignored;
              },
              onChanged: handleSoftKeyboardInput,
            ),
          ];
          if (showCursorPaint) {
            paints.add(
              RepaintBoundary(
                child: CursorPaint(
                  widget.id,
                  minSize: isAndroid ? _androidCursorSizeDp : null,
                  haloEnabled: isAndroid && _androidCursorHaloEnabled,
                ),
              ),
            );
          }
          if (gFFI.ffiModel.touchMode) {
            paints.add(FloatingMouse(
              ffi: gFFI,
            ));
          } else {
            paints.add(FloatingMouseWidgets(
              ffi: gFFI,
            ));
          }
          if (showCodingToolbar) {
            paints.add(
              Positioned.fill(
                right: reserveFabSpace ? 56 : 0,
                child: DeskLinkImeInsetPadding(
                  child: AnimatedBuilder(
                    animation: Listenable.merge([
                      gFFI.qualityMonitorModel,
                      gFFI.canvasModel,
                    ]),
                    builder: (context, _) => CodingToolbar(
                      modifierController: _codingModifierController,
                      onDispatchKey: _dispatchCodingSessionKey,
                      readOnly: !_canSendControl,
                      onOpenPromptComposer: _canSendControl
                          ? () => unawaited(_handleOpenPromptComposer())
                          : null,
                      onPaste: _canSendControl ? _handleToolbarPaste : null,
                      onInterrupt: _canSendControl
                          ? () => sendRawCtrlC(
                                _dispatchCodingSessionKey,
                                modifierController: _codingModifierController,
                                clearUpstreamModifiers:
                                    _clearAllModifiersAndArmedKeys,
                              )
                          : null,
                      onSwitchWindow: _canSendControl
                          ? () => sendAltTab(
                                _dispatchCodingSessionKey,
                                modifierController: _codingModifierController,
                                clearUpstreamModifiers:
                                    _clearAllModifiersAndArmedKeys,
                                isPeerMacOS: _isPeerMacOS,
                              )
                          : null,
                      onToggleMetrics: () => unawaited(_toggleMetricsHud()),
                      metricsVisible: gFFI.qualityMonitorModel.show,
                      orientationLocked: isAndroid ? _landscapeLocked : null,
                      onToggleOrientation:
                          isAndroid ? _toggleOrientationLock : null,
                      touchMode:
                          canToggleTouchMode ? gFFI.ffiModel.touchMode : null,
                      onToggleTouchMode: canToggleTouchMode
                          ? () {
                              gFFI.ffiModel.toggleTouchMode();
                              final v = gFFI.ffiModel.touchMode ? 'Y' : 'N';
                              bind.mainSetLocalOption(
                                  key: kOptionTouchMode, value: v);
                              setState(() {});
                            }
                          : null,
                      keyboardVisible: keyboardIsVisible,
                      onHideKeyboard: isAndroid && keyboardIsVisible
                          ? _hideSoftKeyboard
                          : null,
                      isZoomed: isCanvasZoomedOrPanned(gFFI.canvasModel),
                      onResetZoom: () =>
                          resetCanvasViewportToFit(gFFI.canvasModel),
                      onScroll: !gFFI.ffiModel.viewOnly &&
                              !gFFI.ffiModel.isPeerAndroid
                          ? (delta) => unawaited(inputModel.scroll(delta))
                          : null,
                      onClearUpstreamModifiers: inputModel.resetModifiers,
                      blockedRectAncestorKey: _mobileBodyStackKey,
                      onBlockedRectChanged: _updateCodingToolbarBlockedRect,
                    ),
                  ),
                ),
              ),
            );
          }
          return paints;
        }()));
  }

  Widget getBodyForDesktopWithListener() {
    final ffiModel = Provider.of<FfiModel>(context);
    _cachedDesktopVideoLayer ??= RepaintBoundary(
      key: ValueKey('desklink-video-${widget.id}'),
      child: ImagePaint(
        ffiModel: ffiModel,
        isInMotionListenable: _samplingController.isInMotionListenable,
      ),
    );
    var paints = <Widget>[_cachedDesktopVideoLayer!];
    if (showCursorPaint) {
      final cursor = bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'show-remote-cursor');
      if (ffiModel.keyboard || cursor) {
        paints.add(CursorPaint(widget.id));
      }
    }
    return Container(
        color: MyTheme.canvasColor, child: Stack(children: paints));
  }

  List<TTextMenu> _getMobileActionMenus() {
    if (gFFI.ffiModel.pi.platform != kPeerPlatformAndroid ||
        !gFFI.ffiModel.keyboard) {
      return [];
    }
    final enabled = versionCmp(gFFI.ffiModel.pi.version, '1.2.7') >= 0;
    if (!enabled) return [];
    return [
      TTextMenu(
        child: Text(translate('Back')),
        onPressed: () => gFFI.inputModel.onMobileBack(),
      ),
      TTextMenu(
        child: Text(translate('Home')),
        onPressed: () => gFFI.inputModel.onMobileHome(),
      ),
      TTextMenu(
        child: Text(translate('Apps')),
        onPressed: () => gFFI.inputModel.onMobileApps(),
      ),
      TTextMenu(
        child: Text(translate('Volume up')),
        onPressed: () => gFFI.inputModel.onMobileVolumeUp(),
      ),
      TTextMenu(
        child: Text(translate('Volume down')),
        onPressed: () => gFFI.inputModel.onMobileVolumeDown(),
      ),
      TTextMenu(
        child: Text(translate('Power')),
        onPressed: () => gFFI.inputModel.onMobilePower(),
      ),
    ];
  }

  Future<void> _sendClipboardTextKeystrokes() async {
    Future<void> dispatchText() async {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (text != null && text.isNotEmpty) {
        await bind.sessionInputString(sessionId: sessionId, value: text);
      }
    }

    final isWaylandPeer = _shouldGateKeyboardForWayland();
    final allowWaylandKeyboard =
        mainGetPeerBoolOptionSync(widget.id, kPeerOptionAllowWaylandKeyboard);
    if (shouldShowWaylandKeyboardPrompt(
      connectionId: sessionId.toString(),
      isWaylandPeer: isWaylandPeer,
      allowWaylandKeyboardRemembered: allowWaylandKeyboard,
    )) {
      inputModel.keyboardInputAllowed = false;
      showWaylandKeyboardInputWarningDialog(
        id: widget.id,
        connectionId: sessionId.toString(),
        ffi: gFFI,
        onEnable: dispatchText,
      );
      return;
    }
    await dispatchText();
  }

  List<TTextMenu> _getAndroidWhitelistedActions() {
    final ffiModel = gFFI.ffiModel;
    final pi = ffiModel.pi;
    final isDefaultConn = gFFI.connType == ConnType.defaultConn;
    final textColor = DeskLinkTheme.textPrimary(context);
    final mutedColor = DeskLinkTheme.textMuted(context);
    final accentColor = DeskLinkTheme.actionBlue(context);
    final dangerColor = DeskLinkTheme.dangerAccent(context);

    Widget menuRow(IconData icon, String label, {Color? color}) {
      final fg = color ?? textColor;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 17, color: color ?? mutedColor),
          const SizedBox(width: 10),
          Text(
            label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
              color: fg,
            ),
          ),
        ],
      );
    }

    final actions = <TTextMenu>[..._getMobileActionMenus()];

    if (isCanvasZoomedOrPanned(gFFI.canvasModel)) {
      actions.add(TTextMenu(
        child: menuRow(Icons.fit_screen_rounded, '重置缩放', color: accentColor),
        onPressed: () => resetCanvasViewportToFit(gFFI.canvasModel),
      ));
    }
    if (isDefaultConn &&
        !ffiModel.viewOnly &&
        ffiModel.keyboard &&
        (pi.platform == kPeerPlatformLinux || pi.sasEnabled)) {
      actions.add(TTextMenu(
        child: menuRow(Icons.security_rounded, '发送 Ctrl + Alt + Del'),
        onPressed: () => bind.sessionCtrlAltDel(sessionId: sessionId),
      ));
    }
    if (isDefaultConn && !ffiModel.viewOnly && ffiModel.keyboard) {
      actions.add(TTextMenu(
        child: menuRow(Icons.lock_outline_rounded, '锁定远程电脑'),
        onPressed: () => bind.sessionLockScreen(sessionId: sessionId),
      ));
    }
    if (pi.version.isNotEmpty) {
      actions.add(TTextMenu(
        child: menuRow(Icons.refresh_rounded, '刷新画面'),
        onPressed: () => sessionRefreshVideo(sessionId, pi),
      ));
    }
    if (isDefaultConn &&
        pi.platform != kPeerPlatformAndroid &&
        ffiModel.keyboard) {
      actions.add(TTextMenu(
        child: menuRow(Icons.keyboard_alt_outlined, '发送剪贴板文本'),
        onPressed: () => unawaited(_sendClipboardTextKeystrokes()),
      ));
    }
    actions.add(TTextMenu(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          menuRow(Icons.monitor_heart_outlined, '连接统计'),
          const SizedBox(width: 14),
          Icon(
            gFFI.qualityMonitorModel.show
                ? Icons.check_box_rounded
                : Icons.check_box_outline_blank_rounded,
            size: 18,
            color: gFFI.qualityMonitorModel.show ? accentColor : mutedColor,
          ),
        ],
      ),
      onPressed: () => unawaited(_toggleMetricsHud()),
    ));
    actions.add(TTextMenu(
      child: menuRow(
        Icons.power_settings_new_rounded,
        '断开并返回设备页',
        color: dangerColor,
      ),
      onPressed: () => unawaited(_requestCloseSession()),
    ));
    return actions;
  }

  void showActions(String id) async {
    final menuPosition =
        computeAnchoredMenuPosition(context, _moreActionsButtonKey);
    if (isAndroid) {
      final actions = _getAndroidWhitelistedActions();
      final items = actions
          .asMap()
          .entries
          .map((e) => PopupMenuItem<int>(
                height: 44,
                value: e.key,
                child: e.value.getChild(),
              ))
          .toList();
      () async {
        final index = await showMenu<int>(
          context: context,
          position: menuPosition,
          items: items,
          elevation: 8,
          color: DeskLinkTheme.cardColor(context),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        );
        if (index != null && index >= 0 && index < actions.length) {
          actions[index].onPressed?.call();
        }
      }();
      return;
    }
    final mobileActionMenus = _getMobileActionMenus();
    final menus = toolbarControls(context, id, gFFI);

    final List<PopupMenuEntry<int>> more = [
      ...mobileActionMenus
          .asMap()
          .entries
          .map((e) =>
              PopupMenuItem<int>(child: e.value.getChild(), value: e.key))
          .toList(),
      if (mobileActionMenus.isNotEmpty) PopupMenuDivider(),
      ...menus
          .asMap()
          .entries
          .map((e) => PopupMenuItem<int>(
              child: e.value.getChild(),
              value: e.key + mobileActionMenus.length))
          .toList(),
    ];
    () async {
      var index = await showMenu(
        context: context,
        position: menuPosition,
        items: more,
        elevation: 8,
      );
      if (index != null) {
        if (index < mobileActionMenus.length) {
          mobileActionMenus[index].onPressed?.call();
        } else if (index < mobileActionMenus.length + more.length) {
          menus[index - mobileActionMenus.length].onPressed?.call();
        }
      }
    }();
  }

  void _registerMobileChatShortcut() {
    if (!isMobile) return;
    gFFI.shortcutModel.register(kShortcutActionToggleChat,
        () => onPressedTextChat(widget.id, requestSoftKeyboard: false));
  }

  onPressedTextChat(String id, {bool requestSoftKeyboard = true}) {
    if (gFFI.chatModel.chatWindowOverlayEntry == null) {
      setState(() => _showEdit = false);
    }
    gFFI.chatModel.changeCurrentKey(MessageKey(id, ChatModel.clientModeID));
    gFFI.chatModel.toggleChatOverlay(requestSoftKeyboard: requestSoftKeyboard);
  }

  showChatOptions(String id) async {
    onPressVoiceCall() => bind.sessionRequestVoiceCall(sessionId: sessionId);
    onPressEndVoiceCall() => bind.sessionCloseVoiceCall(sessionId: sessionId);

    makeTextMenu(String label, Widget icon, VoidCallback onPressed,
            {TextStyle? labelStyle}) =>
        TTextMenu(
          child: Text(translate(label), style: labelStyle),
          trailingIcon: Transform.scale(
            scale: (isDesktop || isWebDesktop) ? 0.8 : 1,
            child: IgnorePointer(
              child: IconButton(
                onPressed: null,
                icon: icon,
              ),
            ),
          ),
          onPressed: onPressed,
        );

    final isInVoice = [
      VoiceCallStatus.waitingForResponse,
      VoiceCallStatus.connected
    ].contains(gFFI.chatModel.voiceCallStatus.value);
    final menus = [
      makeTextMenu('Text chat', Icon(Icons.message, color: MyTheme.accent),
          () => onPressedTextChat(widget.id)),
      isInVoice
          ? makeTextMenu(
              'End voice call',
              SvgPicture.asset(
                'assets/call_wait.svg',
                colorFilter:
                    ColorFilter.mode(Colors.redAccent, BlendMode.srcIn),
              ),
              onPressEndVoiceCall,
              labelStyle: TextStyle(color: Colors.redAccent))
          : makeTextMenu(
              'Voice call',
              SvgPicture.asset(
                'assets/call_wait.svg',
                colorFilter: ColorFilter.mode(MyTheme.accent, BlendMode.srcIn),
              ),
              onPressVoiceCall),
    ];

    final menuItems = menus
        .asMap()
        .entries
        .map((e) => PopupMenuItem<int>(child: e.value.getChild(), value: e.key))
        .toList();
    Future.delayed(Duration.zero, () async {
      final size = MediaQuery.of(context).size;
      final x = 120.0;
      final y = size.height;
      var index = await showMenu(
        context: context,
        position: RelativeRect.fromLTRB(x, y, x, y),
        items: menuItems,
        elevation: 8,
      );
      if (index != null && index < menus.length) {
        menus[index].onPressed?.call();
      }
    });
  }

  /// aka changeTouchMode
  BottomAppBar getGestureHelp() {
    return BottomAppBar(
        child: SingleChildScrollView(
            controller: ScrollController(),
            padding: EdgeInsets.symmetric(vertical: 10),
            child: GestureHelp(
              touchMode: gFFI.ffiModel.touchMode,
              onTouchModeChange: (t) {
                gFFI.ffiModel.toggleTouchMode();
                final v = gFFI.ffiModel.touchMode ? 'Y' : 'N';
                bind.mainSetLocalOption(key: kOptionTouchMode, value: v);
              },
              virtualMouseMode: gFFI.ffiModel.virtualMouseMode,
              inputModel: gFFI.inputModel,
            )));
  }

  // * Currently mobile does not enable map mode
  // void changePhysicalKeyboardInputMode() async {
  //   var current = await bind.sessionGetKeyboardMode(id: widget.id) ?? "legacy";
  //   gFFI.dialogManager.show((setState, close) {
  //     void setMode(String? v) async {
  //       await bind.sessionSetKeyboardMode(id: widget.id, value: v ?? "");
  //       setState(() => current = v ?? '');
  //       Future.delayed(Duration(milliseconds: 300), close);
  //     }
  //
  //     return CustomAlertDialog(
  //         title: Text(translate('Physical Keyboard Input Mode')),
  //         content: Column(mainAxisSize: MainAxisSize.min, children: [
  //           getRadio('Legacy mode', 'legacy', current, setMode),
  //           getRadio('Map mode', 'map', current, setMode),
  //         ]));
  //   }, clickMaskDismiss: true);
  // }
}

class KeyHelpTools extends StatefulWidget {
  final bool keyboardIsVisible;
  final bool showGestureHelp;

  /// need to show by external request, etc [keyboardIsVisible] or [changeTouchMode]
  bool get requestShow => keyboardIsVisible || showGestureHelp;

  KeyHelpTools(
      {required this.keyboardIsVisible, required this.showGestureHelp});

  @override
  State<KeyHelpTools> createState() => _KeyHelpToolsState();
}

class _KeyHelpToolsState extends State<KeyHelpTools> {
  var _more = true;
  var _fn = false;
  var _pin = false;
  final _keyboardVisibilityController = KeyboardVisibilityController();
  final _key = GlobalKey();

  InputModel get inputModel => gFFI.inputModel;

  Widget wrap(String text, void Function() onPressed,
      {bool? active, IconData? icon}) {
    return TextButton(
        style: TextButton.styleFrom(
          minimumSize: Size(0, 0),
          padding: EdgeInsets.symmetric(vertical: 10, horizontal: 9.75),
          //adds padding inside the button
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          //limits the touch area to the button area
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(5.0),
          ),
          backgroundColor: active == true ? MyTheme.accent80 : null,
        ),
        child: icon != null
            ? Icon(icon, size: 14, color: Colors.white)
            : Text(translate(text),
                style: TextStyle(color: Colors.white, fontSize: 11)),
        onPressed: onPressed);
  }

  _updateRect() {
    RenderObject? renderObject = _key.currentContext?.findRenderObject();
    if (renderObject == null) {
      return;
    }
    if (renderObject is RenderBox) {
      final size = renderObject.size;
      Offset pos = renderObject.localToGlobal(Offset.zero);
      gFFI.cursorModel.keyHelpToolsVisibilityChanged(
          Rect.fromLTWH(pos.dx, pos.dy, size.width, size.height),
          widget.keyboardIsVisible);
    }
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = HardwareKeyboard.instance;
    // Keep touch selections visible without physical modifiers opening the bar.
    final hasTouchModifier = (inputModel.ctrl && !keyboard.isControlPressed) ||
        (inputModel.alt && !keyboard.isAltPressed) ||
        (inputModel.shift && !keyboard.isShiftPressed) ||
        (inputModel.command && !keyboard.isMetaPressed);
    if (!_pin && !hasTouchModifier && !widget.requestShow) {
      gFFI.cursorModel
          .keyHelpToolsVisibilityChanged(null, widget.keyboardIsVisible);
      return Offstage();
    }
    final size = MediaQuery.of(context).size;

    final pi = gFFI.ffiModel.pi;
    final isMac = pi.platform == kPeerPlatformMacOS;
    final isWin = pi.platform == kPeerPlatformWindows;
    final isLinux = pi.platform == kPeerPlatformLinux;
    final modifiers = <Widget>[
      wrap('Ctrl ', () {
        setState(() => inputModel.ctrl = !inputModel.ctrl);
      }, active: inputModel.ctrl),
      wrap(' Alt ', () {
        setState(() => inputModel.alt = !inputModel.alt);
      }, active: inputModel.alt),
      wrap('Shift', () {
        setState(() => inputModel.shift = !inputModel.shift);
      }, active: inputModel.shift),
      wrap(isMac ? ' Cmd ' : ' Win ', () {
        setState(() => inputModel.command = !inputModel.command);
      }, active: inputModel.command),
    ];
    final keys = <Widget>[
      wrap(
          ' Fn ',
          () => setState(
                () {
                  _fn = !_fn;
                  if (_fn) {
                    _more = false;
                  }
                },
              ),
          active: _fn),
      wrap(
          '',
          () => setState(
                () => _pin = !_pin,
              ),
          active: _pin,
          icon: Icons.push_pin),
      wrap(
          ' ... ',
          () => setState(
                () {
                  _more = !_more;
                  if (_more) {
                    _fn = false;
                  }
                },
              ),
          active: _more),
    ];
    final fn = <Widget>[
      SizedBox(width: 9999),
    ];
    for (var i = 1; i <= 12; ++i) {
      final name = 'F$i';
      fn.add(wrap(name, () {
        inputModel.inputKey('VK_$name');
      }));
    }
    final more = <Widget>[
      SizedBox(width: 9999),
      wrap('Esc', () {
        inputModel.inputKey('VK_ESCAPE');
      }),
      wrap('Tab', () {
        inputModel.inputKey('VK_TAB');
      }),
      wrap('Home', () {
        inputModel.inputKey('VK_HOME');
      }),
      wrap('End', () {
        inputModel.inputKey('VK_END');
      }),
      wrap('Ins', () {
        inputModel.inputKey('VK_INSERT');
      }),
      wrap('Del', () {
        inputModel.inputKey('VK_DELETE');
      }),
      wrap('PgUp', () {
        inputModel.inputKey('VK_PRIOR');
      }),
      wrap('PgDn', () {
        inputModel.inputKey('VK_NEXT');
      }),
      // to-do: support PrtScr on Mac
      if (isWin || isLinux)
        wrap('PrtScr', () {
          inputModel.inputKey('VK_SNAPSHOT');
        }),
      if (isWin || isLinux)
        wrap('ScrollLock', () {
          inputModel.inputKey('VK_SCROLL');
        }),
      if (isWin || isLinux)
        wrap('Pause', () {
          inputModel.inputKey('VK_PAUSE');
        }),
      if (isWin || isLinux)
        // Maybe it's better to call it "Menu"
        // https://en.wikipedia.org/wiki/Menu_key
        wrap('Menu', () {
          inputModel.inputKey('Apps');
        }),
      wrap('Enter', () {
        inputModel.inputKey('VK_ENTER');
      }),
      SizedBox(width: 9999),
      wrap('', () {
        inputModel.inputKey('VK_LEFT');
      }, icon: Icons.keyboard_arrow_left),
      wrap('', () {
        inputModel.inputKey('VK_UP');
      }, icon: Icons.keyboard_arrow_up),
      wrap('', () {
        inputModel.inputKey('VK_DOWN');
      }, icon: Icons.keyboard_arrow_down),
      wrap('', () {
        inputModel.inputKey('VK_RIGHT');
      }, icon: Icons.keyboard_arrow_right),
      wrap(isMac ? 'Cmd+C' : 'Ctrl+C', () {
        sendPrompt(isMac, 'VK_C');
      }),
      wrap(isMac ? 'Cmd+V' : 'Ctrl+V', () {
        sendPrompt(isMac, 'VK_V');
      }),
      wrap(isMac ? 'Cmd+S' : 'Ctrl+S', () {
        sendPrompt(isMac, 'VK_S');
      }),
    ];
    final space = size.width > 320 ? 4.0 : 2.0;
    // 500 ms is long enough for this widget to be built!
    Future.delayed(Duration(milliseconds: 500), () {
      _updateRect();
    });
    return Container(
        key: _key,
        color: Color(0xAA000000),
        padding: EdgeInsets.only(
            top: _keyboardVisibilityController.isVisible ? 24 : 4, bottom: 8),
        child: Wrap(
          spacing: space,
          runSpacing: space,
          children: <Widget>[SizedBox(width: 9999)] +
              modifiers +
              keys +
              (_fn ? fn : []) +
              (_more ? more : []),
        ));
  }
}

/// Scopes `MediaQuery.viewInsetsOf` strictly to overlay widgets above the IME
/// so soft-keyboard animations never rebuild the remote desktop video surface.
class DeskLinkImeInsetPadding extends StatelessWidget {
  final Widget child;

  const DeskLinkImeInsetPadding({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: child,
    );
  }
}

class ImagePaint extends StatelessWidget {
  final FfiModel ffiModel;
  final VoidCallback? onBuild;
  final ValueListenable<bool>? isInMotionListenable;
  ImagePaint({
    Key? key,
    required this.ffiModel,
    this.onBuild,
    this.isInMotionListenable,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    onBuild?.call();
    final m = Provider.of<ImageModel>(context);
    final c = Provider.of<CanvasModel>(context);
    var s = c.scale;
    if (ffiModel.isPeerLinux) {
      final displays = ffiModel.pi.getCurDisplays();
      if (displays.isNotEmpty) {
        final displayScale = displays[0].scale;
        if (displayScale.isFinite && displayScale > 0) {
          s = s / displayScale;
        }
      }
    }
    if (!s.isFinite || s <= 0) {
      return const Offstage();
    }
    final adjust = c.getAdjustY();
    final motionListenable = isInMotionListenable;
    if (motionListenable == null) {
      return CustomPaint(
        painter: ImagePainter(
          image: m.image,
          x: c.x / s,
          y: (c.y + adjust) / s,
          scale: s,
          isInMotion: false,
        ),
      );
    }
    return ValueListenableBuilder<bool>(
      valueListenable: motionListenable,
      builder: (context, isInMotion, _) => CustomPaint(
        painter: ImagePainter(
          image: m.image,
          x: c.x / s,
          y: (c.y + adjust) / s,
          scale: s,
          isInMotion: isInMotion,
        ),
      ),
    );
  }
}

class CursorPaint extends StatelessWidget {
  late final String id;
  final double? minSize;
  final bool haloEnabled;

  CursorPaint(
    this.id, {
    super.key,
    this.minSize,
    this.haloEnabled = false,
  });

  @override
  Widget build(BuildContext context) {
    final m = Provider.of<CursorModel>(context);
    final c = Provider.of<CanvasModel>(context);
    final ffiModel = Provider.of<FfiModel>(context);
    var s = c.scale;
    if (ffiModel.isPeerLinux) {
      final displays = ffiModel.pi.getCurDisplays();
      if (displays.isNotEmpty) {
        final displayScale = displays[0].scale;
        if (displayScale.isFinite && displayScale > 0) {
          s = s / displayScale;
        }
      }
    }
    if (!s.isFinite || s <= 0) {
      return const Offstage();
    }
    double hotx = m.hotx;
    double hoty = m.hoty;
    var image = m.image;
    if (image == null) {
      if (preDefaultCursor.image != null) {
        image = preDefaultCursor.image;
        hotx = preDefaultCursor.image!.width / 2;
        hoty = preDefaultCursor.image!.height / 2;
      }
    }
    if (preForbiddenCursor.image != null &&
        !ffiModel.viewOnly &&
        !ffiModel.keyboard &&
        !ShowRemoteCursorState.find(id).value) {
      image = preForbiddenCursor.image;
      hotx = preForbiddenCursor.image!.width / 2;
      hoty = preForbiddenCursor.image!.height / 2;
    }
    if (image == null) {
      return Offstage();
    }

    final isAndroidTarget = c.isAndroidPlatform;
    final resolvedMinSize = minSize ?? (isAndroidTarget ? 20.0 : 12.0);
    final maxDim = image.width > image.height
        ? image.width.toDouble()
        : image.height.toDouble();
    final mins = maxDim > 0 ? resolvedMinSize / maxDim : 0.0;
    final s2 = s < mins ? mins : s;
    final adjust = c.getAdjustY();
    final drawPos = computeAndroidCursorDrawPosition(
      cursorX: m.x,
      cursorY: m.y,
      hotX: hotx,
      hotY: hoty,
      canvasX: c.x,
      canvasY: c.y,
      adjustY: adjust,
      canvasScale: s,
      imageWidth: image.width.toDouble(),
      imageHeight: image.height.toDouble(),
      minSize: resolvedMinSize,
    );
    final cursorPaint = CustomPaint(
      painter: ImagePainter(
          image: image, x: drawPos.dx, y: drawPos.dy, scale: s2),
    );
    if (!haloEnabled) {
      return cursorPaint;
    }
    return CustomPaint(
      painter: AndroidCursorHaloPainter(
        image: image,
        x: drawPos.dx,
        y: drawPos.dy,
        scale: s2,
      ),
      child: cursorPaint,
    );
  }
}

/// Draws a crisp 1px drop shadow behind the remote cursor to improve edge
/// separation without adding blurry halos around the pointer.
class AndroidCursorHaloPainter extends CustomPainter {
  final ui.Image image;
  final double x;
  final double y;
  final double scale;

  const AndroidCursorHaloPainter({
    required this.image,
    required this.x,
    required this.y,
    required this.scale,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (x.isNaN || y.isNaN || !scale.isFinite || scale <= 0) return;
    canvas.save();
    canvas.scale(scale, scale);
    final offsetDp = 1.0 / scale;
    final shadowPaint = Paint()
      ..colorFilter = const ColorFilter.mode(
        Color(0x55000000),
        BlendMode.srcIn,
      )
      ..filterQuality = FilterQuality.none;
    canvas.drawImage(
      image,
      Offset(x + offsetDp, y + offsetDp),
      shadowPaint,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant AndroidCursorHaloPainter oldDelegate) {
    return oldDelegate.image != image ||
        oldDelegate.x != x ||
        oldDelegate.y != y ||
        oldDelegate.scale != scale;
  }
}

String _androidViewStyleLabel(String value) {
  switch (value) {
    case kRemoteViewStyleAdaptive:
      return '自适应屏幕';
    case kRemoteViewStyleOriginal:
      return '原始比例';
    case kRemoteViewStyleCustom:
      return '自定义缩放';
    default:
      return translate(value);
  }
}

String _androidImageQualityLabel(String value) {
  switch (value) {
    case kRemoteImageQualityBest:
      return '最佳画质';
    case kRemoteImageQualityBalanced:
      return '均衡模式';
    case kRemoteImageQualityLow:
      return '流畅优先';
    default:
      return translate(value);
  }
}

Widget? _buildAndroidConnectionBadge(BuildContext context, FfiModel ffiModel) {
  final secure = ffiModel.secure;
  final direct = ffiModel.direct;
  if (secure == null || direct == null) {
    return null;
  }
  final streamType = ffiModel.cachedPeerData.streamType;
  final label = formatAndroidConnectionLabel(
    secure: secure,
    direct: direct,
    streamType: streamType,
  );
  final isTailscale = streamType.toLowerCase().contains('tailscale');
  final IconData icon;
  final Color tint;
  if (direct && isTailscale) {
    icon = Icons.bolt_rounded;
    tint = DeskLinkTheme.successAccent(context);
  } else if (!secure) {
    icon = Icons.lock_open_rounded;
    tint = DeskLinkTheme.warnAccent(context);
  } else if (direct) {
    icon = Icons.verified_user_outlined;
    tint = DeskLinkTheme.successAccent(context);
  } else {
    icon = Icons.cloud_outlined;
    tint = DeskLinkTheme.actionBlue(context);
  }
  return LiquidGlassBadge(
    label: label,
    icon: icon,
    tint: tint,
  );
}

void showOptions(
    BuildContext context, String id, OverlayDialogManager dialogManager) async {
  var displays = <Widget>[];
  final pi = gFFI.ffiModel.pi;
  if (isAndroid) {
    final badge = _buildAndroidConnectionBadge(context, gFFI.ffiModel);
    if (badge != null) {
      displays.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Align(alignment: Alignment.centerLeft, child: badge),
        ),
      );
    }
  } else {
    final image = gFFI.ffiModel.getConnectionImageText();
    if (image != null) {
      displays.add(Padding(padding: const EdgeInsets.only(top: 8), child: image));
    }
  }
  final privacyModeState = PrivacyModeState.find(id);
  if (pi.displays.length > 1 &&
      pi.currentDisplay != kAllDisplayValue &&
      (privacyModeState.isEmpty ||
          allowDisplaySwitchInPrivacyMode(pi, privacyModeState.value))) {
    final cur = pi.currentDisplay;
    final children = <Widget>[];
    final isDarkTheme = MyTheme.currentThemeMode() == ThemeMode.dark;
    final numColorSelected = Colors.white;
    final numColorUnselected = isDarkTheme ? Colors.grey : Colors.black87;
    // We can't use `Theme.of(context).primaryColor` here, the color is:
    // - light theme: 0xff2196f3 (Colors.blue)
    // - dark theme: 0xff212121 (the canvas color?)
    final numBgSelected =
        Theme.of(context).colorScheme.primary.withOpacity(0.6);
    for (var i = 0; i < pi.displays.length; ++i) {
      final tileSize = isAndroid ? 44.0 : 40.0;
      children.add(InkWell(
          borderRadius: BorderRadius.circular(isAndroid ? 10 : 2),
          onTap: () {
            if (i == cur) return;
            openMonitorInTheSameTab(i, gFFI, pi);
            gFFI.dialogManager.dismissAll();
          },
          child: Ink(
              width: tileSize,
              height: tileSize,
              decoration: BoxDecoration(
                  border: Border.all(
                      color: isAndroid
                          ? (i == cur
                              ? DeskLinkTheme.glassSelectedBorder(context)
                              : DeskLinkTheme.glassHairlineBorder(context))
                          : Theme.of(context).hintColor),
                  borderRadius: BorderRadius.circular(isAndroid ? 10 : 2),
                  color: i == cur
                      ? (isAndroid
                          ? DeskLinkTheme.actionBlue(context)
                          : numBgSelected)
                      : (isAndroid
                          ? DeskLinkTheme.glassSubtleFill(context)
                          : null)),
              child: Center(
                  child: Text((i + 1).toString(),
                      style: TextStyle(
                          color: i == cur
                              ? numColorSelected
                              : (isAndroid
                                  ? DeskLinkTheme.textPrimary(context)
                                  : numColorUnselected),
                          fontWeight: FontWeight.bold))))));
    }
    displays.add(Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: children,
        )));
  }
  if (displays.isNotEmpty) {
    displays.add(Divider(
      color: isAndroid
          ? DeskLinkTheme.glassHairlineBorder(context)
          : MyTheme.border,
    ));
  }

  List<TRadioMenu<String>> viewStyleRadios =
      await toolbarViewStyle(context, id, gFFI);
  List<TRadioMenu<String>> imageQualityRadios =
      await toolbarImageQuality(context, id, gFFI);
  if (isAndroid) {
    imageQualityRadios = imageQualityRadios
        .where((e) => e.value != kRemoteImageQualityCustom)
        .toList();
  }
  List<TRadioMenu<String>> codecRadios =
      isAndroid ? <TRadioMenu<String>>[] : await toolbarCodec(context, id, gFFI);
  List<TToggleMenu> cursorToggles =
      isAndroid ? <TToggleMenu>[] : await toolbarCursor(context, id, gFFI);
  List<TToggleMenu> displayToggles;
  if (isAndroid) {
    displayToggles = <TToggleMenu>[
      TToggleMenu(
        child: const Text('锁定画布'),
        value: gFFI.canvasModel.locked,
        onChanged: (value) => gFFI.canvasModel.setLocked(value == true),
      ),
      if (!gFFI.ffiModel.viewOnly &&
          gFFI.ffiModel.keyboard &&
          !gFFI.ffiModel.isPeerAndroid)
        TToggleMenu(
          child: const Text('触控模式'),
          value: gFFI.ffiModel.touchMode,
          onChanged: (value) {
            if (value == null || value == gFFI.ffiModel.touchMode) return;
            gFFI.ffiModel.toggleTouchMode();
            final v = gFFI.ffiModel.touchMode ? 'Y' : 'N';
            bind.mainSetLocalOption(key: kOptionTouchMode, value: v);
          },
        ),
    ];
  } else {
    displayToggles = await toolbarDisplayToggle(context, id, gFFI);
    if (isMobile) {
      displayToggles.insert(
          0,
          TToggleMenu(
              child: Text(translate('Lock canvas')),
              value: gFFI.canvasModel.locked,
              onChanged: (value) => gFFI.canvasModel.setLocked(value == true)));
    }
  }

  List<TToggleMenu> privacyModeList = [];
  if (!isAndroid &&
      ((gFFI.ffiModel.pi.features.privacyMode && gFFI.ffiModel.keyboard) ||
          privacyModeState.isNotEmpty)) {
    privacyModeList = toolbarPrivacyMode(privacyModeState, context, id, gFFI);
    if (privacyModeList.length == 1) {
      displayToggles.add(privacyModeList[0]);
    }
  }

  dialogManager.show((setState, close, context) {
    var viewStyle =
        (viewStyleRadios.isNotEmpty ? viewStyleRadios[0].groupValue : '').obs;
    var imageQuality =
        (imageQualityRadios.isNotEmpty ? imageQualityRadios[0].groupValue : '')
            .obs;
    var codec = (codecRadios.isNotEmpty ? codecRadios[0].groupValue : '').obs;
    final dividerColor = isAndroid
        ? DeskLinkTheme.glassHairlineBorder(context)
        : MyTheme.border;
    final radios = [
      for (var e in viewStyleRadios)
        Obx(() => getRadio<String>(
            isAndroid ? Text(_androidViewStyleLabel(e.value)) : e.child,
            e.value,
            viewStyle.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) viewStyle.value = v;
                  }
                : null)),
      // Show custom scale controls when custom view style is selected
      Obx(() => viewStyle.value == kRemoteViewStyleCustom
          ? MobileCustomScaleControls(ffi: gFFI)
          : const SizedBox.shrink()),
      Divider(color: dividerColor),
      for (var e in imageQualityRadios)
        Obx(() => getRadio<String>(
            isAndroid ? Text(_androidImageQualityLabel(e.value)) : e.child,
            e.value,
            imageQuality.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) imageQuality.value = v;
                  }
                : null)),
      if (codecRadios.isNotEmpty) Divider(color: dividerColor),
      for (var e in codecRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            codec.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) codec.value = v;
                  }
                : null)),
      if (codecRadios.isNotEmpty ||
          displayToggles.isNotEmpty ||
          cursorToggles.isNotEmpty)
        Divider(color: dividerColor),
    ];
    final rxCursorToggleValues = cursorToggles.map((e) => e.value.obs).toList();
    final cursorTogglesList = cursorToggles
        .asMap()
        .entries
        .map((e) => Obx(() => CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            value: rxCursorToggleValues[e.key].value,
            onChanged: e.value.onChanged != null
                ? (v) {
                    e.value.onChanged?.call(v);
                    if (v != null) rxCursorToggleValues[e.key].value = v;
                  }
                : null,
            title: e.value.child)))
        .toList();

    final rxToggleValues = displayToggles.map((e) => e.value.obs).toList();
    final displayTogglesList = displayToggles
        .asMap()
        .entries
        .map((e) => Obx(() => CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            activeColor: isAndroid ? DeskLinkTheme.actionBlue(context) : null,
            value: rxToggleValues[e.key].value,
            onChanged: e.value.onChanged != null
                ? (v) {
                    e.value.onChanged?.call(v);
                    if (v != null) rxToggleValues[e.key].value = v;
                  }
                : null,
            title: e.value.child)))
        .toList();
    final toggles = [
      ...cursorTogglesList,
      if (cursorToggles.isNotEmpty) Divider(color: dividerColor),
      ...displayTogglesList,
    ];

    Widget privacyModeWidget = Offstage();
    if (privacyModeList.length > 1) {
      privacyModeWidget = ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: Text(translate('Privacy mode')),
        onTap: () => setPrivacyModeDialog(
            dialogManager, privacyModeList, privacyModeState),
      );
    }

    var popupDialogMenus = List<Widget>.empty(growable: true);
    if (!isAndroid) {
      final resolution = getResolutionMenu(gFFI, id);
      if (resolution != null) {
        popupDialogMenus.add(ListTile(
          contentPadding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          title: resolution.child,
          onTap: () {
            close();
            resolution.onPressed?.call();
          },
        ));
      }
      final virtualDisplayMenu = getVirtualDisplayMenu(gFFI, id);
      if (virtualDisplayMenu != null) {
        popupDialogMenus.add(ListTile(
          contentPadding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          title: virtualDisplayMenu.child,
          onTap: () {
            close();
            virtualDisplayMenu.onPressed?.call();
          },
        ));
      }
      if (popupDialogMenus.isNotEmpty) {
        popupDialogMenus.add(const Divider(color: MyTheme.border));
      }
    }

    final bodyColumn = Column(
        mainAxisSize: MainAxisSize.min,
        children: displays +
            radios +
            popupDialogMenus +
            toggles +
            [privacyModeWidget]);

    if (isAndroid) {
      final zoomed = isCanvasZoomedOrPanned(gFFI.canvasModel);
      return DeskLinkGlassDialog(
        title: '显示与缩放',
        icon: Icons.tune_rounded,
        iconColor: DeskLinkTheme.actionBlue(context),
        onCancel: close,
        content: bodyColumn,
        actions: [
          if (zoomed)
            LiquidGlassButton(
              variant: LiquidGlassButtonVariant.secondary,
              height: 44,
              borderRadius: 10,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              onPressed: () {
                resetCanvasViewportToFit(gFFI.canvasModel);
                close();
              },
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.fit_screen_rounded, size: 15),
                  SizedBox(width: 5),
                  Text(
                    '重置缩放',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          LiquidGlassButton(
            variant: LiquidGlassButtonVariant.primary,
            height: 44,
            borderRadius: 10,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            onPressed: close,
            child: const Text(
              '完成',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      );
    }

    return CustomAlertDialog(
      content: bodyColumn,
    );
  }, clickMaskDismiss: true, backDismiss: true).then((value) {
    _disableAndroidSoftKeyboard();
  });
}

TTextMenu? getVirtualDisplayMenu(FFI ffi, String id) {
  if (!showVirtualDisplayMenu(ffi)) {
    return null;
  }
  return TTextMenu(
    child: Text(translate("Virtual display")),
    onPressed: () {
      ffi.dialogManager.show((setState, close, context) {
        final children = getVirtualDisplayMenuChildren(ffi, id, close);
        return CustomAlertDialog(
          title: Text(translate('Virtual display')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        );
      }, clickMaskDismiss: true, backDismiss: true).then((value) {
        _disableAndroidSoftKeyboard();
      });
    },
  );
}

TTextMenu? getResolutionMenu(FFI ffi, String id) {
  final ffiModel = ffi.ffiModel;
  final pi = ffiModel.pi;
  final resolutions = pi.resolutions;
  final display = pi.tryGetDisplayIfNotAllDisplay(display: pi.currentDisplay);

  final visible =
      ffiModel.keyboard && (resolutions.length > 1) && display != null;
  if (!visible) return null;

  return TTextMenu(
    child: Text(translate("Resolution")),
    onPressed: () {
      ffi.dialogManager.show((setState, close, context) {
        final children = resolutions
            .map((e) => getRadio<String>(
                  Text('${e.width}x${e.height}'),
                  '${e.width}x${e.height}',
                  '${display.width}x${display.height}',
                  (value) {
                    close();
                    bind.sessionChangeResolution(
                      sessionId: ffi.sessionId,
                      display: pi.currentDisplay,
                      width: e.width,
                      height: e.height,
                    );
                  },
                ))
            .toList();
        return CustomAlertDialog(
          title: Text(translate('Resolution')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        );
      }, clickMaskDismiss: true, backDismiss: true).then((value) {
        _disableAndroidSoftKeyboard();
      });
    },
  );
}

void sendPrompt(bool isMac, String key) {
  final old = isMac ? gFFI.inputModel.command : gFFI.inputModel.ctrl;
  if (isMac) {
    gFFI.inputModel.command = true;
  } else {
    gFFI.inputModel.ctrl = true;
  }
  gFFI.inputModel.inputKey(key);
  if (isMac) {
    gFFI.inputModel.command = old;
  } else {
    gFFI.inputModel.ctrl = old;
  }
}

class FABLocation extends FloatingActionButtonLocation {
  FloatingActionButtonLocation location;
  double offsetX;
  double offsetY;
  FABLocation(this.location, this.offsetX, this.offsetY);

  @override
  Offset getOffset(ScaffoldPrelayoutGeometry scaffoldGeometry) {
    final offset = location.getOffset(scaffoldGeometry);
    return Offset(offset.dx + offsetX, offset.dy + offsetY);
  }
}
