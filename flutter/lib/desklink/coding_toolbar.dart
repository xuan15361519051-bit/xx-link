import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/desklink_tailscale.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';

const double kCodingToolbarHeight = 44.0;
const double kCodingChipHeight = 30.0;
const double kCodingMinTouchTarget = 44.0;
const double kCodingInterruptGuardGap = 12.0;

/// Sticky state for a modifier key on the mobile coding toolbar.
enum CodingModifierState {
  off,
  oneShot,
  locked,
}

/// Modifier keys managed by [CodingModifierController].
enum CodingModifier {
  ctrl,
  alt,
  shift,
  win,
}

/// Dispatches a low-level remote key event using upstream `sessionInputKey` semantics.
typedef SessionKeyDispatcher = void Function({
  required String name,
  required bool down,
  required bool press,
  required bool alt,
  required bool ctrl,
  required bool shift,
  required bool command,
});

/// Pure state machine for sticky coding modifiers (`Ctrl`, `Alt`, `Shift`, `Win`).
///
/// Single tap sets [CodingModifierState.oneShot]; a second tap within
/// [doubleTapWindow] upgrades to [CodingModifierState.locked]; tapping again
/// (or tapping a `oneShot` modifier after [doubleTapWindow]) clears to
/// [CodingModifierState.off]. Multiple modifiers can be armed simultaneously.
class CodingModifierController extends ChangeNotifier {
  final Duration doubleTapWindow;
  final DateTime Function() _clock;

  final Map<CodingModifier, CodingModifierState> _states = {
    for (final m in CodingModifier.values) m: CodingModifierState.off,
  };
  final Map<CodingModifier, DateTime> _lastOneShotTap = {};

  CodingModifierController({
    this.doubleTapWindow = const Duration(milliseconds: 450),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  CodingModifierState stateOf(CodingModifier modifier) =>
      _states[modifier] ?? CodingModifierState.off;

  bool isArmed(CodingModifier modifier) =>
      stateOf(modifier) != CodingModifierState.off;

  bool isLocked(CodingModifier modifier) =>
      stateOf(modifier) == CodingModifierState.locked;

  bool get ctrlArmed => isArmed(CodingModifier.ctrl);
  bool get altArmed => isArmed(CodingModifier.alt);
  bool get shiftArmed => isArmed(CodingModifier.shift);
  bool get winArmed => isArmed(CodingModifier.win);

  bool get hasArmedModifiers =>
      _states.values.any((s) => s != CodingModifierState.off);

  bool get hasOneShotModifiers =>
      _states.values.any((s) => s == CodingModifierState.oneShot);

  Set<CodingModifier> get armedModifiers => {
        for (final entry in _states.entries)
          if (entry.value != CodingModifierState.off) entry.key,
      };

  /// Handles a tap on [modifier].
  void tap(CodingModifier modifier, {DateTime? now}) {
    final timestamp = now ?? _clock();
    final current = stateOf(modifier);
    switch (current) {
      case CodingModifierState.off:
        _states[modifier] = CodingModifierState.oneShot;
        _lastOneShotTap[modifier] = timestamp;
        break;
      case CodingModifierState.oneShot:
        final prev = _lastOneShotTap[modifier];
        final withinDoubleTap =
            prev != null && timestamp.difference(prev) <= doubleTapWindow;
        if (withinDoubleTap) {
          _states[modifier] = CodingModifierState.locked;
          _lastOneShotTap.remove(modifier);
        } else {
          _states[modifier] = CodingModifierState.off;
          _lastOneShotTap.remove(modifier);
        }
        break;
      case CodingModifierState.locked:
        _states[modifier] = CodingModifierState.off;
        _lastOneShotTap.remove(modifier);
        break;
    }
    notifyListeners();
  }

  /// Explicitly locks [modifier] as if double-tapped from off/oneShot.
  void doubleTap(CodingModifier modifier, {DateTime? now}) {
    final current = stateOf(modifier);
    if (current == CodingModifierState.locked) {
      _states[modifier] = CodingModifierState.off;
      _lastOneShotTap.remove(modifier);
    } else {
      _states[modifier] = CodingModifierState.locked;
      _lastOneShotTap.remove(modifier);
    }
    notifyListeners();
  }

  void setModifierState(CodingModifier modifier, CodingModifierState state) {
    if (_states[modifier] == state) return;
    _states[modifier] = state;
    if (state == CodingModifierState.oneShot) {
      _lastOneShotTap[modifier] = _clock();
    } else {
      _lastOneShotTap.remove(modifier);
    }
    notifyListeners();
  }

  /// Clears all `oneShot` modifiers after a non-modifier key fires, preserving `locked`.
  void consumeOneShot() {
    var changed = false;
    for (final m in CodingModifier.values) {
      if (_states[m] == CodingModifierState.oneShot) {
        _states[m] = CodingModifierState.off;
        _lastOneShotTap.remove(m);
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
    }
  }

  /// Clears every modifier (`oneShot` and `locked`).
  void clearAll() {
    var changed = false;
    for (final m in CodingModifier.values) {
      if (_states[m] != CodingModifierState.off) {
        _states[m] = CodingModifierState.off;
        changed = true;
      }
    }
    _lastOneShotTap.clear();
    if (changed) {
      notifyListeners();
    }
  }
}

/// Returns true if [key] is a modifier key that should not consume sticky state.
bool isModifierLogicalKey(LogicalKeyboardKey key) {
  return key == LogicalKeyboardKey.controlLeft ||
      key == LogicalKeyboardKey.controlRight ||
      key == LogicalKeyboardKey.altLeft ||
      key == LogicalKeyboardKey.altRight ||
      key == LogicalKeyboardKey.altGraph ||
      key == LogicalKeyboardKey.shiftLeft ||
      key == LogicalKeyboardKey.shiftRight ||
      key == LogicalKeyboardKey.metaLeft ||
      key == LogicalKeyboardKey.metaRight ||
      key == LogicalKeyboardKey.superKey;
}

/// Normalizes single ASCII letters to `VK_*` when hotkey modifiers are armed.
///
/// Windows `enigo::Key::Layout('C')` resolves uppercase letters via `VkKeyScanExW`,
/// which adds an implicit Shift flag and would corrupt `Ctrl+c` into `Ctrl+Shift+C`.
/// Mapping single ASCII letters to `VK_A..VK_Z` lets Rust `KEY_MAP` send the
/// lowercase `Key::Chr` with only the explicitly requested modifiers.
String normalizeKeyNameForModifiers(
  String keyName, {
  required bool hasArmedModifiers,
}) {
  if (!hasArmedModifiers || keyName.length != 1) {
    return keyName;
  }
  final code = keyName.codeUnitAt(0);
  if ((code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A)) {
    return 'VK_${keyName.toUpperCase()}';
  }
  return keyName;
}

/// Resolves a non-modifier [KeyEvent] into a key name accepted by `sessionInputKey`.
String? resolveCodingKeyNameFromKeyEvent(KeyEvent event) {
  if (isModifierLogicalKey(event.logicalKey)) {
    return null;
  }
  final isNormalUsbHid = (event.physicalKey.usbHidUsage >> 20) == 0;
  if (isNormalUsbHid) {
    final mapped = physicalKeyMap[event.physicalKey.usbHidUsage];
    if (mapped != null && mapped.isNotEmpty) {
      return mapped;
    }
  }
  final logicalMapped = logicalKeyMap[event.logicalKey.keyId];
  if (logicalMapped != null && logicalMapped.isNotEmpty) {
    return logicalMapped;
  }
  final label = event.logicalKey.keyLabel;
  if (label.length == 1) {
    return normalizeKeyNameForModifiers(label, hasArmedModifiers: true);
  }
  return null;
}

/// Sends [keyName] wrapped in explicit `down -> press -> up` modifier events.
///
/// Uses upstream Rust `KEY_MAP` names (`VK_CONTROL`, `VK_MENU`, `VK_SHIFT`, `Meta`)
/// so the Windows host never gets stuck modifier state or implicit Shift injection.
void sendWrappedKeyCombo(
  SessionKeyDispatcher dispatch,
  String keyName, {
  bool ctrl = false,
  bool alt = false,
  bool shift = false,
  bool command = false,
}) {
  final hasAnyModifier = ctrl || alt || shift || command;
  final normalizedKey = normalizeKeyNameForModifiers(
    keyName,
    hasArmedModifiers: hasAnyModifier,
  );
  if (!hasAnyModifier) {
    dispatch(
      name: normalizedKey,
      down: false,
      press: true,
      alt: false,
      ctrl: false,
      shift: false,
      command: false,
    );
    return;
  }

  var heldCtrl = false;
  var heldAlt = false;
  var heldShift = false;
  var heldCommand = false;
  final pressedModifiers = <({String name, CodingModifier kind})>[];

  void pressModifier(String name, CodingModifier kind) {
    switch (kind) {
      case CodingModifier.ctrl:
        heldCtrl = true;
        break;
      case CodingModifier.alt:
        heldAlt = true;
        break;
      case CodingModifier.shift:
        heldShift = true;
        break;
      case CodingModifier.win:
        heldCommand = true;
        break;
    }
    pressedModifiers.add((name: name, kind: kind));
    dispatch(
      name: name,
      down: true,
      press: false,
      alt: heldAlt,
      ctrl: heldCtrl,
      shift: heldShift,
      command: heldCommand,
    );
  }

  if (ctrl) pressModifier('VK_CONTROL', CodingModifier.ctrl);
  if (alt) pressModifier('VK_MENU', CodingModifier.alt);
  if (shift) pressModifier('VK_SHIFT', CodingModifier.shift);
  if (command) pressModifier('Meta', CodingModifier.win);

  dispatch(
    name: normalizedKey,
    down: false,
    press: true,
    alt: heldAlt,
    ctrl: heldCtrl,
    shift: heldShift,
    command: heldCommand,
  );

  for (var i = pressedModifiers.length - 1; i >= 0; i--) {
    final mod = pressedModifiers[i];
    switch (mod.kind) {
      case CodingModifier.ctrl:
        heldCtrl = false;
        break;
      case CodingModifier.alt:
        heldAlt = false;
        break;
      case CodingModifier.shift:
        heldShift = false;
        break;
      case CodingModifier.win:
        heldCommand = false;
        break;
    }
    dispatch(
      name: mod.name,
      down: false,
      press: false,
      alt: heldAlt,
      ctrl: heldCtrl,
      shift: heldShift,
      command: heldCommand,
    );
  }
}

/// Dispatches [keyName] using currently armed sticky modifiers, then clears `oneShot`.
void sendKeyWithCodingModifiers({
  required SessionKeyDispatcher dispatch,
  required CodingModifierController modifierController,
  required String keyName,
  bool extraCtrl = false,
  bool extraAlt = false,
  bool extraShift = false,
  bool extraCommand = false,
}) {
  final ctrl = modifierController.ctrlArmed || extraCtrl;
  final alt = modifierController.altArmed || extraAlt;
  final shift = modifierController.shiftArmed || extraShift;
  final command = modifierController.winArmed || extraCommand;
  sendWrappedKeyCombo(
    dispatch,
    keyName,
    ctrl: ctrl,
    alt: alt,
    shift: shift,
    command: command,
  );
  modifierController.consumeOneShot();
}

/// Clears any armed sticky/upstream modifiers first, then sends raw `Ctrl+C`.
void sendRawCtrlC(
  SessionKeyDispatcher dispatch, {
  CodingModifierController? modifierController,
  VoidCallback? clearUpstreamModifiers,
}) {
  modifierController?.clearAll();
  clearUpstreamModifiers?.call();
  sendWrappedKeyCombo(dispatch, 'VK_C', ctrl: true);
}

/// Writes [text] (when non-null) to Android's clipboard and triggers immediate
/// native sync bypassing duplicate suppression via [kDeskLinkNetworkChannel].
///
/// Falls back cleanly to [Clipboard.setData] + [fallbackSyncClipboard] on
/// non-Android platforms, tests, or when the native channel is unavailable.
Future<bool> forceSyncDeskLinkClipboard({
  String? text,
  MethodChannel channel = kDeskLinkNetworkChannel,
  Future<void> Function(String text)? fallbackSetClipboard,
  Future<void> Function()? fallbackSyncClipboard,
  bool? isAndroidOverride,
}) async {
  final useAndroidChannel =
      isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);
  if (useAndroidChannel) {
    try {
      final synced = await channel.invokeMethod<bool>(
        'forceSyncClipboard',
        <String, dynamic>{'text': text ?? ''},
      );
      return synced == true;
    } on MissingPluginException {
      // Fall through to Flutter Clipboard + legacy sync hook (e.g. VM tests).
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }
  var wrote = false;
  if (text != null) {
    if (fallbackSetClipboard != null) {
      await fallbackSetClipboard(text);
      wrote = true;
    } else {
      try {
        await Clipboard.setData(ClipboardData(text: text));
        wrote = true;
      } catch (_) {}
    }
  }
  if (fallbackSyncClipboard != null) {
    await fallbackSyncClipboard();
    return !useAndroidChannel;
  }
  return useAndroidChannel ? false : wrote;
}

/// Clears any armed sticky/upstream modifiers first, then sends `Alt+Tab`
/// (or `Cmd+Tab` on macOS peers).
void sendAltTab(
  SessionKeyDispatcher dispatch, {
  CodingModifierController? modifierController,
  VoidCallback? clearUpstreamModifiers,
  bool isPeerMacOS = false,
}) {
  modifierController?.clearAll();
  clearUpstreamModifiers?.call();
  sendWrappedKeyCombo(
    dispatch,
    'VK_TAB',
    alt: !isPeerMacOS,
    command: isPeerMacOS,
  );
}

/// Clears any armed sticky/upstream modifiers first, then sends `Win+D`
/// (or `F11` Show Desktop on macOS peers).
void sendWinD(
  SessionKeyDispatcher dispatch, {
  CodingModifierController? modifierController,
  VoidCallback? clearUpstreamModifiers,
  bool isPeerMacOS = false,
}) {
  modifierController?.clearAll();
  clearUpstreamModifiers?.call();
  if (isPeerMacOS) {
    sendWrappedKeyCombo(dispatch, 'VK_F11');
  } else {
    sendWrappedKeyCombo(dispatch, 'VK_D', command: true);
  }
}

/// Clears any armed sticky/upstream modifiers first, then sends `Win+Tab`
/// (or `Ctrl+Up` Mission Control on macOS peers).
void sendWinTab(
  SessionKeyDispatcher dispatch, {
  CodingModifierController? modifierController,
  VoidCallback? clearUpstreamModifiers,
  bool isPeerMacOS = false,
}) {
  modifierController?.clearAll();
  clearUpstreamModifiers?.call();
  if (isPeerMacOS) {
    sendWrappedKeyCombo(dispatch, 'VK_UP', ctrl: true);
  } else {
    sendWrappedKeyCombo(dispatch, 'VK_TAB', command: true);
  }
}

/// Syncs mobile clipboard to the remote host, waits [syncDelay], and sends
/// `Ctrl+V` (or `Cmd+V` on macOS peers).
///
/// Clears one-shot sticky modifiers so `Shift`/`Alt`/`Win` never turns paste
/// into an unintended shortcut. Aborts and returns `false` if clipboard sync fails.
Future<bool> syncAndSendPaste({
  required SessionKeyDispatcher dispatch,
  FutureOr<dynamic> Function()? syncClipboard,
  Duration syncDelay = const Duration(milliseconds: 380),
  CodingModifierController? modifierController,
  VoidCallback? clearUpstreamModifiers,
  bool isPeerMacOS = false,
}) async {
  modifierController?.consumeOneShot();
  clearUpstreamModifiers?.call();
  var synced = true;
  if (syncClipboard != null) {
    final result = await syncClipboard();
    if (result is bool && !result) {
      synced = false;
    }
  } else {
    synced = await forceSyncDeskLinkClipboard();
  }
  if (!synced) {
    return false;
  }
  if (syncDelay > Duration.zero) {
    await Future<void>.delayed(syncDelay);
  }
  sendWrappedKeyCombo(
    dispatch,
    'VK_V',
    ctrl: !isPeerMacOS,
    command: isPeerMacOS,
  );
  return true;
}

class _ToolbarKeySpec {
  final String label;
  final String keyName;
  final IconData? icon;

  const _ToolbarKeySpec({
    required this.label,
    required this.keyName,
    this.icon,
  });
}

const List<_ToolbarKeySpec> _leadingToolbarKeys = [
  _ToolbarKeySpec(label: 'Esc', keyName: 'VK_ESCAPE'),
  _ToolbarKeySpec(label: 'Tab', keyName: 'VK_TAB'),
  _ToolbarKeySpec(label: 'Enter', keyName: 'VK_RETURN'),
  _ToolbarKeySpec(label: '⌫', keyName: 'VK_BACK'),
];

const List<_ToolbarKeySpec> _arrowToolbarKeys = [
  _ToolbarKeySpec(
      label: '←', keyName: 'VK_LEFT', icon: Icons.keyboard_arrow_left),
  _ToolbarKeySpec(label: '↑', keyName: 'VK_UP', icon: Icons.keyboard_arrow_up),
  _ToolbarKeySpec(
      label: '↓', keyName: 'VK_DOWN', icon: Icons.keyboard_arrow_down),
  _ToolbarKeySpec(
      label: '→', keyName: 'VK_RIGHT', icon: Icons.keyboard_arrow_right),
];

/// Sleek collapsible developer toolbar (~40dp) for mobile remote coding sessions.
class CodingToolbar extends StatefulWidget {
  final CodingModifierController modifierController;
  final SessionKeyDispatcher onDispatchKey;
  final VoidCallback? onOpenPromptComposer;
  final Future<void> Function()? onPaste;
  final VoidCallback? onInterrupt;
  final VoidCallback? onSwitchWindow;
  final VoidCallback onToggleMetrics;
  final bool metricsVisible;
  final bool? orientationLocked;
  final VoidCallback? onToggleOrientation;
  final bool? touchMode;
  final VoidCallback? onToggleTouchMode;
  final bool keyboardVisible;
  final VoidCallback? onHideKeyboard;
  final bool isZoomed;
  final VoidCallback? onResetZoom;
  final void Function(int delta)? onScroll;
  final VoidCallback? onClearUpstreamModifiers;
  final ValueChanged<Rect?>? onBlockedRectChanged;
  final GlobalKey? blockedRectAncestorKey;
  final bool initiallyCollapsed;
  final bool readOnly;

  const CodingToolbar({
    super.key,
    required this.modifierController,
    required this.onDispatchKey,
    this.onOpenPromptComposer,
    this.onPaste,
    this.onInterrupt,
    this.onSwitchWindow,
    required this.onToggleMetrics,
    this.metricsVisible = false,
    this.orientationLocked,
    this.onToggleOrientation,
    this.touchMode,
    this.onToggleTouchMode,
    this.keyboardVisible = false,
    this.onHideKeyboard,
    this.isZoomed = false,
    this.onResetZoom,
    this.onScroll,
    this.onClearUpstreamModifiers,
    this.onBlockedRectChanged,
    this.blockedRectAncestorKey,
    this.initiallyCollapsed = false,
    this.readOnly = false,
  });

  @override
  State<CodingToolbar> createState() => _CodingToolbarState();
}

class _CodingToolbarState extends State<CodingToolbar> {
  final GlobalKey _boundsKey = GlobalKey();
  late bool _collapsed = widget.initiallyCollapsed;
  Offset _chipOffset = const Offset(12, 12);
  bool _chipPositionInitialized = false;
  Rect? _lastReportedRect;
  bool _rectReportScheduled = false;
  Timer? _scrollRepeatTimer;

  @override
  void initState() {
    super.initState();
    _scheduleRectReport();
  }

  @override
  void didUpdateWidget(covariant CodingToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleRectReport();
  }

  @override
  void dispose() {
    _stopScrollRepeat();
    if (_lastReportedRect != null) {
      widget.onBlockedRectChanged?.call(null);
    }
    super.dispose();
  }

  void _startScrollRepeat(int delta) {
    _stopScrollRepeat();
    widget.onScroll?.call(delta);
    _scrollRepeatTimer = Timer.periodic(
      const Duration(milliseconds: 90),
      (_) => widget.onScroll?.call(delta),
    );
  }

  void _stopScrollRepeat() {
    _scrollRepeatTimer?.cancel();
    _scrollRepeatTimer = null;
  }

  void _scheduleRectReport() {
    if (widget.onBlockedRectChanged == null || _rectReportScheduled) return;
    _rectReportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rectReportScheduled = false;
      if (!mounted) return;
      final renderObject = _boundsKey.currentContext?.findRenderObject();
      if (renderObject is RenderBox && renderObject.hasSize) {
        final ancestor =
            widget.blockedRectAncestorKey?.currentContext?.findRenderObject();
        final origin = renderObject.localToGlobal(Offset.zero,
            ancestor: ancestor is RenderBox ? ancestor : null);
        final rect = origin & renderObject.size;
        if (rect != _lastReportedRect) {
          _lastReportedRect = rect;
          widget.onBlockedRectChanged?.call(rect);
        }
      }
    });
  }

  void _sendToolbarKey(String keyName) {
    if (widget.readOnly) return;
    sendKeyWithCodingModifiers(
      dispatch: widget.onDispatchKey,
      modifierController: widget.modifierController,
      keyName: keyName,
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.modifierController,
      builder: (context, _) {
        return LayoutBuilder(
          builder: (context, constraints) {
            if (_collapsed) {
              return _buildCollapsedChip(constraints.biggest);
            }
            return _buildExpandedBar();
          },
        );
      },
    );
  }

  Widget _buildMatteShell({
    Key? containerKey,
    required BorderRadius borderRadius,
    required Color borderColor,
    double borderWidth = 0.85,
    double? height,
    EdgeInsetsGeometry? padding,
    required Widget child,
  }) {
    final Widget layer = DecoratedBox(
      decoration: BoxDecoration(
        color: DeskLinkTheme.remoteDrawerBg,
        borderRadius: borderRadius,
        border: Border.all(color: borderColor, width: borderWidth),
      ),
      child: Padding(
        padding: padding ?? EdgeInsets.zero,
        child: child,
      ),
    );

    return Container(
      key: containerKey,
      constraints:
          height != null ? BoxConstraints(minHeight: height) : null,
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.42),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: layer,
      ),
    );
  }

  Widget _buildCollapsedChip(Size viewport) {
    const double chipEstimatedWidth = 108.0;
    const double margin = 16.0;
    final maxX = math.max(margin, viewport.width - chipEstimatedWidth - margin);
    final maxY = math.max(margin, viewport.height - kCodingMinTouchTarget - margin);

    if (!_chipPositionInitialized && viewport.width > 0 && viewport.height > 0) {
      _chipOffset = Offset(margin, maxY);
      _chipPositionInitialized = true;
    }
    final clampedX = _chipOffset.dx.clamp(margin, maxX);
    final clampedY = _chipOffset.dy.clamp(margin, maxY);
    final hasArmed = widget.modifierController.hasArmedModifiers;

    return Stack(
      children: [
        Positioned(
          left: clampedX,
          top: clampedY,
          child: GestureDetector(
            key: _boundsKey,
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (details) {
              setState(() {
                _chipOffset = Offset(
                  (clampedX + details.delta.dx).clamp(margin, maxX),
                  (clampedY + details.delta.dy).clamp(margin, maxY),
                );
              });
              _scheduleRectReport();
            },
            onTap: () {
              setState(() => _collapsed = false);
              _scheduleRectReport();
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: kCodingMinTouchTarget,
                minHeight: kCodingMinTouchTarget,
              ),
              child: Center(
                widthFactor: 1.0,
                heightFactor: 1.0,
                child: _buildMatteShell(
                  height: kCodingChipHeight,
                  borderRadius: BorderRadius.circular(15),
                  borderColor: hasArmed
                      ? DeskLinkTheme.darkAccent
                      : DeskLinkTheme.darkBorder,
                  borderWidth: hasArmed ? 1.15 : 0.85,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        '>_',
                        style: TextStyle(
                          color: DeskLinkTheme.darkAccent,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'monospace',
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Text(
                        '快捷栏',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (hasArmed) ...[
                        const SizedBox(width: 5),
                        Container(
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(
                            color: DeskLinkTheme.darkAccent,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildExpandedBar() {
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
        child: GestureDetector(
          // Absorb taps/drags inside bar gaps so they never pass to remote desktop.
          behavior: HitTestBehavior.opaque,
          onTap: () {},
          child: _buildMatteShell(
            containerKey: _boundsKey,
            height: kCodingToolbarHeight,
            borderRadius: BorderRadius.circular(14),
            borderColor: DeskLinkTheme.darkBorder,
            child: IntrinsicHeight(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                  _buildIconChip(
                    icon: Icons.keyboard_double_arrow_left,
                    tooltip: '收起快捷栏',
                    onTap: () {
                      setState(() => _collapsed = true);
                      _scheduleRectReport();
                    },
                  ),
                  if (widget.keyboardVisible &&
                      widget.onHideKeyboard != null) ...[
                    const SizedBox(width: 2),
                    _buildIconChip(
                      icon: Icons.keyboard_hide_rounded,
                      tooltip: '收起键盘',
                      active: true,
                      onTap: widget.onHideKeyboard!,
                    ),
                  ],
                  if (widget.isZoomed && widget.onResetZoom != null) ...[
                    const SizedBox(width: 4),
                    _buildActionButton(
                      label: '重置缩放',
                      icon: Icons.fit_screen_rounded,
                      bgColor: const Color(0x4D0A84FF),
                      borderColor: const Color(0xAA38BDF8),
                      onTap: widget.onResetZoom!,
                    ),
                  ],
                  const SizedBox(width: 4),
                  _buildActionButton(
                    label: '发送文本',
                    icon: Icons.edit_note,
                    bgColor: const Color(0xE00A84FF),
                    borderColor: Colors.white.withOpacity(0.24),
                    onTap: widget.readOnly ? null : widget.onOpenPromptComposer,
                  ),
                  const SizedBox(width: 4),
                  _buildActionButton(
                    label: '粘贴',
                    icon: Icons.content_paste,
                    bgColor: const Color(0x3338BDF8),
                    borderColor: const Color(0x6638BDF8),
                    onTap: (widget.readOnly || widget.onPaste == null)
                        ? null
                        : () => unawaited(widget.onPaste!()),
                  ),
                  const SizedBox(width: kCodingInterruptGuardGap),
                  _buildActionButton(
                    label: '^C 中断',
                    icon: Icons.stop_circle_outlined,
                    bgColor: const Color(0x55EF4444),
                    borderColor: const Color(0x88FF453A),
                    fgColor: const Color(0xFFFEE2E2),
                    onTap: widget.readOnly ? null : widget.onInterrupt,
                  ),
                  const SizedBox(width: kCodingInterruptGuardGap),
                  _buildActionButton(
                    label: '切窗',
                    icon: Icons.flip_to_front,
                    bgColor: Colors.white.withOpacity(0.08),
                    borderColor: Colors.white.withOpacity(0.14),
                    onTap: widget.readOnly ? null : widget.onSwitchWindow,
                  ),
                  const SizedBox(width: 4),
                  _buildActionButton(
                    label: '2K/状态',
                    icon: Icons.monitor_heart_outlined,
                    bgColor: widget.metricsVisible
                        ? const Color(0x4D0A84FF)
                        : Colors.white.withOpacity(0.08),
                    borderColor: widget.metricsVisible
                        ? const Color(0xAA38BDF8)
                        : Colors.white.withOpacity(0.14),
                    onTap: widget.onToggleMetrics,
                  ),
                  if (widget.onToggleOrientation != null) ...[
                    const SizedBox(width: 2),
                    _buildIconChip(
                      icon: widget.orientationLocked == true
                          ? Icons.screen_lock_landscape
                          : Icons.screen_rotation,
                      tooltip: widget.orientationLocked == true
                          ? '已锁定横屏（点按解锁旋转）'
                          : '自由旋转（点按锁定横屏）',
                      active: widget.orientationLocked == true,
                      onTap: widget.onToggleOrientation!,
                    ),
                  ],
                  if (widget.onToggleTouchMode != null) ...[
                    const SizedBox(width: 2),
                    _buildIconChip(
                      icon: widget.touchMode == true
                          ? Icons.touch_app
                          : Icons.mouse,
                      tooltip: widget.touchMode == true ? '触控模式' : '触控板模式',
                      active: widget.touchMode == false,
                      onTap: widget.onToggleTouchMode!,
                    ),
                  ],
                  if (widget.onScroll != null) ...[
                    _divider(),
                    _buildScrollChip(
                      icon: Icons.keyboard_double_arrow_up,
                      tooltip: '向上滚动',
                      delta: 3,
                    ),
                    const SizedBox(width: 2),
                    _buildScrollChip(
                      icon: Icons.keyboard_double_arrow_down,
                      tooltip: '向下滚动',
                      delta: -3,
                    ),
                  ],
                  _divider(),
                  for (final spec in _leadingToolbarKeys) ...[
                    _buildKeyChip(spec),
                    const SizedBox(width: 2),
                  ],
                  _buildModifierChip('Ctrl', CodingModifier.ctrl),
                  const SizedBox(width: 2),
                  _buildModifierChip('Alt', CodingModifier.alt),
                  const SizedBox(width: 2),
                  _buildModifierChip('Shift', CodingModifier.shift),
                  const SizedBox(width: 2),
                  _buildModifierChip('Win', CodingModifier.win),
                  _divider(),
                  for (var i = 0; i < _arrowToolbarKeys.length; i++) ...[
                    _buildKeyChip(_arrowToolbarKeys[i]),
                    if (i < _arrowToolbarKeys.length - 1)
                      const SizedBox(width: 2),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  }

  Widget _divider() {
    return Container(
      width: 0.75,
      height: 18,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: Colors.white.withOpacity(0.14),
    );
  }

  Widget _buildScrollChip({
    required IconData icon,
    required String tooltip,
    required int delta,
  }) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => widget.onScroll?.call(delta),
        onLongPressStart: (_) => _startScrollRepeat(delta),
        onLongPressEnd: (_) => _stopScrollRepeat(),
        onLongPressCancel: _stopScrollRepeat,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: kCodingMinTouchTarget,
            minHeight: kCodingMinTouchTarget,
          ),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Container(
              height: kCodingChipHeight,
              constraints: const BoxConstraints(minWidth: 36),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: Colors.white.withOpacity(0.14),
                  width: 0.85,
                ),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 15.5, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIconChip({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool active = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: kCodingMinTouchTarget,
              minHeight: kCodingMinTouchTarget,
            ),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: Container(
                constraints: const BoxConstraints(
                  minWidth: 36,
                  minHeight: kCodingChipHeight,
                ),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: active
                      ? const Color(0x4D0A84FF)
                      : Colors.white.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: active
                        ? const Color(0xAA38BDF8)
                        : Colors.white.withOpacity(0.14),
                    width: 0.85,
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 15.5, color: Colors.white),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActionButton({
    required String label,
    required IconData icon,
    required Color bgColor,
    required Color borderColor,
    required VoidCallback? onTap,
    Color fgColor = Colors.white,
  }) {
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1.0 : 0.38,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: kCodingMinTouchTarget,
              minHeight: kCodingMinTouchTarget,
            ),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: Container(
                constraints: const BoxConstraints(minHeight: kCodingChipHeight),
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: borderColor, width: 0.85),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 14, color: fgColor),
                    const SizedBox(width: 4),
                    Text(
                      label,
                      style: TextStyle(
                        color: fgColor,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKeyChip(_ToolbarKeySpec spec) {
    final enabled = !widget.readOnly;
    return Opacity(
      opacity: enabled ? 1.0 : 0.38,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: enabled ? () => _sendToolbarKey(spec.keyName) : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: kCodingMinTouchTarget,
              minHeight: kCodingMinTouchTarget,
            ),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: Container(
                constraints: const BoxConstraints(
                  minWidth: 36,
                  minHeight: kCodingChipHeight,
                ),
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.white.withOpacity(0.14),
                    width: 0.85,
                  ),
                ),
                alignment: Alignment.center,
                child: spec.icon != null
                    ? Icon(spec.icon, size: 16, color: Colors.white)
                    : Text(
                        spec.label,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildModifierChip(String label, CodingModifier modifier) {
    final state = widget.modifierController.stateOf(modifier);
    final Color bg;
    final Color border;
    switch (state) {
      case CodingModifierState.off:
        bg = Colors.white.withOpacity(0.08);
        border = Colors.white.withOpacity(0.14);
        break;
      case CodingModifierState.oneShot:
        bg = const Color(0xD90A84FF);
        border = const Color(0xAA7DD3FC);
        break;
      case CodingModifierState.locked:
        bg = const Color(0xEB007AFF);
        border = const Color(0xFF7DD3FC);
        break;
    }

    final enabled = !widget.readOnly;
    return Opacity(
      opacity: enabled ? 1.0 : 0.38,
      child: Semantics(
        button: true,
        toggled: state != CodingModifierState.off,
        label: '$label ${state.name}',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap:
                enabled ? () => widget.modifierController.tap(modifier) : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: kCodingMinTouchTarget,
                minHeight: kCodingMinTouchTarget,
              ),
              child: Center(
                widthFactor: 1.0,
                heightFactor: 1.0,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  curve: Curves.easeOutCubic,
                  constraints: const BoxConstraints(
                    minWidth: 38,
                    minHeight: kCodingChipHeight,
                  ),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: border,
                      width: state == CodingModifierState.locked ? 1.3 : 0.85,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        label,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (state == CodingModifierState.oneShot) ...[
                        const SizedBox(width: 4),
                        Container(
                          width: 5,
                          height: 5,
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ] else if (state == CodingModifierState.locked) ...[
                        const SizedBox(width: 3),
                        const Icon(Icons.lock, size: 10, color: Colors.white),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
