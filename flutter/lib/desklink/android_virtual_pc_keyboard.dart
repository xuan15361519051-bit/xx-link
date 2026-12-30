import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' show isTest;
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/desklink/desklink_motion.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/platform_model.dart' show bind;
import 'package:uuid/uuid.dart';

const String kAndroidPcKeyboardOpacityOptionKey = 'android-pc-kbd-opacity';
const double kDefaultAndroidPcKeyboardOpacity = 0.84;
const double kMinAndroidPcKeyboardOpacity = 0.35;
const double kMaxAndroidPcKeyboardOpacity = 0.95;

const Duration kAndroidPcKeyboardRepeatInitialDelay =
    Duration(milliseconds: 350);
const Duration kAndroidPcKeyboardRepeatInterval = Duration(milliseconds: 65);

const double _kLandscapeHeightFraction = 0.44;
const double _kTopBarHeight = 38.0;
const double _kOpacityStripHeight = 34.0;
const double _kPortraitTabBarHeight = 32.0;

const Color _kPanelBgColor = Color(0xFF1A1C20);
const Color _kKeyNormalColor = Color(0xFF34373F);
const Color _kKeyFunctionColor = Color(0xFF272930);
const Color _kKeyActiveColor = Color(0xFF3B82F6);

bool _isFlutterTestEnvironment() =>
    isTest || (!kIsWeb && Platform.environment['FLUTTER_TEST'] == 'true');

double clampAndroidPcKeyboardOpacity(double value) {
  if (value.isNaN || value.isInfinite) {
    return kDefaultAndroidPcKeyboardOpacity;
  }
  return value
      .clamp(kMinAndroidPcKeyboardOpacity, kMaxAndroidPcKeyboardOpacity)
      .toDouble();
}

double parseAndroidPcKeyboardOpacity(
  String raw, {
  double fallback = kDefaultAndroidPcKeyboardOpacity,
}) {
  final parsed = double.tryParse(raw.trim());
  if (parsed == null) {
    return clampAndroidPcKeyboardOpacity(fallback);
  }
  return clampAndroidPcKeyboardOpacity(parsed);
}

double loadAndroidPcKeyboardOpacity({
  String Function(String key)? readOption,
}) {
  try {
    if (readOption != null) {
      return parseAndroidPcKeyboardOpacity(
        readOption(kAndroidPcKeyboardOpacityOptionKey),
      );
    }
    if (_isFlutterTestEnvironment()) {
      return kDefaultAndroidPcKeyboardOpacity;
    }
    return parseAndroidPcKeyboardOpacity(
      bind.getLocalFlutterOption(k: kAndroidPcKeyboardOpacityOptionKey),
    );
  } catch (_) {
    return kDefaultAndroidPcKeyboardOpacity;
  }
}

Future<void> saveAndroidPcKeyboardOpacity(
  double opacity, {
  Future<void> Function(String key, String value)? writeOption,
}) async {
  final clamped = clampAndroidPcKeyboardOpacity(opacity);
  final encoded = clamped.toStringAsFixed(2);
  try {
    if (writeOption != null) {
      await writeOption(kAndroidPcKeyboardOpacityOptionKey, encoded);
      return;
    }
    if (_isFlutterTestEnvironment()) {
      return;
    }
    await bind.setLocalFlutterOption(
      k: kAndroidPcKeyboardOpacityOptionKey,
      v: encoded,
    );
  } catch (_) {}
}

enum _PortraitKeyboardPage {
  main,
  fn,
  navNum,
}

class _PcKeySpec {
  final String label;
  final String? keyName;
  final CodingModifier? modifier;
  final int flex;
  final bool repeatable;
  final bool isAccent;

  const _PcKeySpec({
    required this.label,
    this.keyName,
    this.modifier,
    this.flex = 10,
    this.repeatable = false,
    this.isAccent = false,
  }) : assert(keyName != null || modifier != null);
}

/// Independent translucent virtual PC keyboard overlay for Android remote control.
///
/// Completely bypasses the Android system input method composing pipeline,
/// supports true multi-touch physical modifier holds alongside sticky one-shot
/// and double-tap-locked modifiers via [CodingModifierController], and provides
/// both a full 5-row landscape layout and a 3-page adaptive portrait layout.
class AndroidVirtualPcKeyboard extends StatefulWidget {
  static const Key rootKey = ValueKey('android-virtual-pc-keyboard');
  static const Key fnToggleKey = ValueKey('pc-kbd-fn-toggle');
  static const Key opacityToggleKey = ValueKey('pc-kbd-opacity-toggle');
  static const Key opacitySliderKey = ValueKey('pc-kbd-opacity-slider');
  static const Key imeSwitchKey = ValueKey('pc-kbd-ime-btn');
  static const Key promptSenderKey = ValueKey('pc-kbd-prompt-btn');
  static const Key shortcutBarKey = ValueKey('pc-kbd-shortcut-btn');
  static const Key closeKey = ValueKey('pc-kbd-close-btn');

  final CodingModifierController? modifierController;
  final SessionKeyDispatcher? onDispatchKey;
  final InputModel? inputModel;
  final UuidValue? sessionId;
  final bool isPeerMacOS;
  final bool readOnly;
  final bool visible;
  final VoidCallback? onSwitchToSystemIme;
  final VoidCallback? onOpenPromptSender;
  final VoidCallback? onToggleShortcutBar;
  final VoidCallback? onClose;
  final double? initialOpacity;
  final ValueChanged<double>? onOpacityChanged;
  final String Function(String key)? readOption;
  final Future<void> Function(String key, String value)? writeOption;
  final Duration repeatInitialDelay;
  final Duration repeatInterval;
  final ValueChanged<double>? onHeightChanged;
  final ValueChanged<Rect?>? onBlockedRectChanged;
  final GlobalKey? blockedRectAncestorKey;

  const AndroidVirtualPcKeyboard({
    super.key,
    this.modifierController,
    this.onDispatchKey,
    this.inputModel,
    this.sessionId,
    this.isPeerMacOS = false,
    this.readOnly = false,
    this.visible = true,
    this.onSwitchToSystemIme,
    this.onOpenPromptSender,
    this.onToggleShortcutBar,
    this.onClose,
    this.initialOpacity,
    this.onOpacityChanged,
    this.readOption,
    this.writeOption,
    this.repeatInitialDelay = kAndroidPcKeyboardRepeatInitialDelay,
    this.repeatInterval = kAndroidPcKeyboardRepeatInterval,
    this.onHeightChanged,
    this.onBlockedRectChanged,
    this.blockedRectAncestorKey,
  });

  @override
  State<AndroidVirtualPcKeyboard> createState() =>
      _AndroidVirtualPcKeyboardState();
}

class _AndroidVirtualPcKeyboardState extends State<AndroidVirtualPcKeyboard>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final GlobalKey _boundsKey = GlobalKey();
  late final AnimationController _visibilityController;
  late final Animation<double> _visibilityOpacity;
  late final Animation<double> _visibilityScale;
  bool _visibilityInitialized = false;
  late CodingModifierController _modifierController;
  bool _ownsModifierController = false;

  late double _opacity;
  bool _fnActive = false;
  bool _opacitySliderOpen = false;
  _PortraitKeyboardPage _portraitPage = _PortraitKeyboardPage.main;

  // Multi-touch physical key tracking.
  final Map<CodingModifier, Set<int>> _heldModifierPointers = {};
  final Set<CodingModifier> _modifierSentDown = {};
  final Set<CodingModifier> _modifierUsedInChord = {};
  final Map<int, String> _heldNonModifierPointers = {};
  final Map<int, Timer> _repeatDelayTimers = {};
  final Map<int, Timer> _repeatPeriodicTimers = {};

  double? _lastReportedHeight;
  Rect? _lastReportedRect;
  bool _metricsReportScheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _visibilityController = AnimationController(
      vsync: this,
      duration: DeskLinkMotion.toastEnter,
      reverseDuration: DeskLinkMotion.toastEnter,
    );
    _visibilityOpacity = CurvedAnimation(
      parent: _visibilityController,
      curve: DeskLinkMotion.easeOut,
      reverseCurve: DeskLinkMotion.easeIn,
    );
    _visibilityScale = Tween<double>(
      begin: 0.95,
      end: 1.0,
    ).animate(
      CurvedAnimation(
        parent: _visibilityController,
        curve: DeskLinkMotion.easeOut,
        reverseCurve: DeskLinkMotion.easeIn,
      ),
    );
    _visibilityController.addStatusListener(_handleVisibilityStatus);
    if (widget.modifierController != null) {
      _modifierController = widget.modifierController!;
    } else {
      _modifierController = CodingModifierController();
      _ownsModifierController = true;
    }
    _opacity = widget.initialOpacity != null
        ? clampAndroidPcKeyboardOpacity(widget.initialOpacity!)
        : loadAndroidPcKeyboardOpacity(readOption: widget.readOption);
    if (widget.visible) {
      _scheduleLayoutMetricsReport();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final effective = DeskLinkMotion.effectiveDuration(
      context,
      DeskLinkMotion.toastEnter,
    );
    _visibilityController.duration = effective;
    _visibilityController.reverseDuration = effective;
    if (!_visibilityInitialized) {
      _visibilityInitialized = true;
      if (widget.visible) {
        if (effective == Duration.zero) {
          _visibilityController.value = 1.0;
        } else {
          _visibilityController.forward(from: 0.0);
        }
      } else {
        _visibilityController.value = 0.0;
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      final hadActive = _modifierSentDown.isNotEmpty ||
          _heldModifierPointers.isNotEmpty ||
          _heldNonModifierPointers.isNotEmpty ||
          _repeatDelayTimers.isNotEmpty ||
          _repeatPeriodicTimers.isNotEmpty;
      _cancelAllRepeatTimers();
      _releaseAllHeldModifiers();
      _heldModifierPointers.clear();
      _heldNonModifierPointers.clear();
      _modifierUsedInChord.clear();
      if (hadActive && mounted) {
        setState(() {});
      }
    }
  }

  @override
  void didUpdateWidget(covariant AndroidVirtualPcKeyboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.readOnly && widget.readOnly) {
      _cancelAllRepeatTimers();
      _releaseAllHeldModifiers();
      _heldModifierPointers.clear();
      _heldNonModifierPointers.clear();
      _modifierUsedInChord.clear();
    }
    if (oldWidget.modifierController != widget.modifierController) {
      if (_ownsModifierController) {
        _modifierController.dispose();
        _ownsModifierController = false;
      }
      if (widget.modifierController != null) {
        _modifierController = widget.modifierController!;
      } else {
        _modifierController = CodingModifierController();
        _ownsModifierController = true;
      }
    }
    if (widget.initialOpacity != null &&
        widget.initialOpacity != oldWidget.initialOpacity) {
      _opacity = clampAndroidPcKeyboardOpacity(widget.initialOpacity!);
    }
    if (oldWidget.onHeightChanged != widget.onHeightChanged &&
        widget.onHeightChanged != null) {
      _lastReportedHeight = null;
    }
    if (oldWidget.onBlockedRectChanged != widget.onBlockedRectChanged &&
        widget.onBlockedRectChanged != null) {
      _lastReportedRect = null;
    }
    if (oldWidget.visible != widget.visible) {
      if (widget.visible) {
        if (_visibilityController.duration == Duration.zero) {
          _visibilityController.value = 1.0;
        } else {
          _visibilityController.forward();
        }
        _scheduleLayoutMetricsReport();
      } else {
        _cancelAllRepeatTimers();
        _releaseAllHeldModifiers();
        _heldModifierPointers.clear();
        _heldNonModifierPointers.clear();
        _modifierUsedInChord.clear();
        _clearReportedMetrics();
        if (_visibilityController.duration == Duration.zero) {
          _visibilityController.value = 0.0;
        } else {
          _visibilityController.reverse();
        }
      }
    } else if (widget.visible) {
      _scheduleLayoutMetricsReport();
    }
  }

  void _handleVisibilityStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.completed && widget.visible) {
      _scheduleLayoutMetricsReport();
    } else if (status == AnimationStatus.dismissed && !widget.visible) {
      _clearReportedMetrics();
      setState(() {});
    }
  }

  void _clearReportedMetrics() {
    if (_lastReportedHeight != null && _lastReportedHeight! > 0.0) {
      _lastReportedHeight = 0.0;
      widget.onHeightChanged?.call(0.0);
    }
    if (_lastReportedRect != null) {
      _lastReportedRect = null;
      widget.onBlockedRectChanged?.call(null);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _visibilityController.removeStatusListener(_handleVisibilityStatus);
    _visibilityController.dispose();
    _cancelAllRepeatTimers();
    _releaseAllHeldModifiers();
    _heldModifierPointers.clear();
    _heldNonModifierPointers.clear();
    _modifierUsedInChord.clear();
    if (_ownsModifierController) {
      _modifierController.dispose();
    }
    _clearReportedMetrics();
    super.dispose();
  }

  void _scheduleLayoutMetricsReport() {
    if (!widget.visible ||
        (widget.onHeightChanged == null &&
            widget.onBlockedRectChanged == null) ||
        _metricsReportScheduled) {
      return;
    }
    _metricsReportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _metricsReportScheduled = false;
      if (!mounted || !widget.visible) return;
      final renderObject = _boundsKey.currentContext?.findRenderObject();
      if (renderObject is RenderBox && renderObject.hasSize) {
        final height = renderObject.size.height;
        if (height != _lastReportedHeight) {
          _lastReportedHeight = height;
          widget.onHeightChanged?.call(height);
        }
        if (widget.onBlockedRectChanged != null) {
          final ancestor =
              widget.blockedRectAncestorKey?.currentContext?.findRenderObject();
          final origin = renderObject.localToGlobal(
            Offset.zero,
            ancestor: ancestor is RenderBox ? ancestor : null,
          );
          final rect = origin & renderObject.size;
          if (rect != _lastReportedRect) {
            _lastReportedRect = rect;
            widget.onBlockedRectChanged?.call(rect);
          }
        }
      }
    });
  }

  void _dispatchKey({
    required String name,
    required bool down,
    required bool press,
    required bool alt,
    required bool ctrl,
    required bool shift,
    required bool command,
  }) {
    final customDispatcher = widget.onDispatchKey;
    if (customDispatcher != null) {
      customDispatcher(
        name: name,
        down: down,
        press: press,
        alt: alt,
        ctrl: ctrl,
        shift: shift,
        command: command,
      );
      return;
    }
    final input = widget.inputModel;
    if (input != null) {
      if (!input.keyboardPerm || input.isViewCamera) return;
      if (!down && press && !alt && !ctrl && !shift && !command) {
        input.inputKey(name, down: false, press: true);
        return;
      }
      if (_isFlutterTestEnvironment()) return;
      bind.sessionInputKey(
        sessionId: input.sessionId,
        name: name,
        down: down,
        press: press,
        alt: alt,
        ctrl: ctrl,
        shift: shift,
        command: command,
      );
      return;
    }
    final sid = widget.sessionId;
    if (sid != null && !_isFlutterTestEnvironment()) {
      bind.sessionInputKey(
        sessionId: sid,
        name: name,
        down: down,
        press: press,
        alt: alt,
        ctrl: ctrl,
        shift: shift,
        command: command,
      );
    }
  }

  static String _modifierKeyName(CodingModifier modifier) {
    switch (modifier) {
      case CodingModifier.ctrl:
        return 'VK_CONTROL';
      case CodingModifier.alt:
        return 'VK_MENU';
      case CodingModifier.shift:
        return 'VK_SHIFT';
      case CodingModifier.win:
        return 'Meta';
    }
  }

  void _dispatchModifierState(CodingModifier modifier, {required bool down}) {
    _dispatchKey(
      name: _modifierKeyName(modifier),
      down: down,
      press: false,
      alt: _modifierSentDown.contains(CodingModifier.alt),
      ctrl: _modifierSentDown.contains(CodingModifier.ctrl),
      shift: _modifierSentDown.contains(CodingModifier.shift),
      command: _modifierSentDown.contains(CodingModifier.win),
    );
  }

  void _releaseAllHeldModifiers() {
    if (_modifierSentDown.isEmpty) return;
    final held = _modifierSentDown.toList(growable: false);
    for (var i = held.length - 1; i >= 0; i--) {
      final mod = held[i];
      _modifierSentDown.remove(mod);
      _dispatchModifierState(mod, down: false);
    }
  }

  void _cancelPointerRepeatTimers(int pointer) {
    _repeatDelayTimers.remove(pointer)?.cancel();
    _repeatPeriodicTimers.remove(pointer)?.cancel();
  }

  void _cancelAllRepeatTimers() {
    for (final timer in _repeatDelayTimers.values) {
      timer.cancel();
    }
    for (final timer in _repeatPeriodicTimers.values) {
      timer.cancel();
    }
    _repeatDelayTimers.clear();
    _repeatPeriodicTimers.clear();
  }

  bool _isModifierPhysicallyHeld(CodingModifier modifier) =>
      _heldModifierPointers[modifier]?.isNotEmpty == true;

  void _onModifierPointerDown(CodingModifier modifier, PointerDownEvent event) {
    if (widget.readOnly) return;
    unawaited(DeskLinkHaptics.light());
    final pointers =
        _heldModifierPointers.putIfAbsent(modifier, () => <int>{});
    pointers.add(event.pointer);
    setState(() {});
  }

  void _onModifierPointerUp(
    CodingModifier modifier,
    PointerEvent event, {
    required bool cancelled,
  }) {
    final pointers = _heldModifierPointers[modifier];
    if (pointers == null) return;
    pointers.remove(event.pointer);
    if (pointers.isNotEmpty) {
      return;
    }
    _heldModifierPointers.remove(modifier);

    final wasSentDown = _modifierSentDown.remove(modifier);
    final usedInChord = _modifierUsedInChord.remove(modifier);
    if (wasSentDown) {
      _dispatchModifierState(modifier, down: false);
    } else if (!usedInChord && !cancelled && !widget.readOnly) {
      _modifierController.tap(modifier);
      if (_modifierController.stateOf(modifier) == CodingModifierState.locked) {
        unawaited(DeskLinkHaptics.medium());
      }
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _ensureHeldModifiersSentDown() {
    for (final mod in CodingModifier.values) {
      if (_isModifierPhysicallyHeld(mod)) {
        _modifierUsedInChord.add(mod);
        if (_modifierSentDown.add(mod)) {
          _dispatchModifierState(mod, down: true);
        }
      }
    }
  }

  void _fireNonModifierKey(String keyName) {
    if (widget.readOnly) return;
    _ensureHeldModifiersSentDown();

    final physCtrl = _modifierSentDown.contains(CodingModifier.ctrl);
    final physAlt = _modifierSentDown.contains(CodingModifier.alt);
    final physShift = _modifierSentDown.contains(CodingModifier.shift);
    final physWin = _modifierSentDown.contains(CodingModifier.win);

    final stickyCtrl = _modifierController.ctrlArmed && !physCtrl;
    final stickyAlt = _modifierController.altArmed && !physAlt;
    final stickyShift = _modifierController.shiftArmed && !physShift;
    final stickyWin = _modifierController.winArmed && !physWin;

    final anyModifier = physCtrl ||
        physAlt ||
        physShift ||
        physWin ||
        stickyCtrl ||
        stickyAlt ||
        stickyShift ||
        stickyWin;
    final normalizedKey = normalizeKeyNameForModifiers(
      keyName,
      hasArmedModifiers: anyModifier,
    );

    if (!stickyCtrl && !stickyAlt && !stickyShift && !stickyWin) {
      _dispatchKey(
        name: normalizedKey,
        down: false,
        press: true,
        alt: physAlt,
        ctrl: physCtrl,
        shift: physShift,
        command: physWin,
      );
      return;
    }

    // Wrap sticky-only modifiers around this single key press without dropping
    // any physically held left-hand modifiers.
    var curCtrl = physCtrl;
    var curAlt = physAlt;
    var curShift = physShift;
    var curWin = physWin;
    final stickyPressed = <CodingModifier>[];

    void pressSticky(CodingModifier mod) {
      switch (mod) {
        case CodingModifier.ctrl:
          curCtrl = true;
          break;
        case CodingModifier.alt:
          curAlt = true;
          break;
        case CodingModifier.shift:
          curShift = true;
          break;
        case CodingModifier.win:
          curWin = true;
          break;
      }
      stickyPressed.add(mod);
      _dispatchKey(
        name: _modifierKeyName(mod),
        down: true,
        press: false,
        alt: curAlt,
        ctrl: curCtrl,
        shift: curShift,
        command: curWin,
      );
    }

    if (stickyCtrl) pressSticky(CodingModifier.ctrl);
    if (stickyAlt) pressSticky(CodingModifier.alt);
    if (stickyShift) pressSticky(CodingModifier.shift);
    if (stickyWin) pressSticky(CodingModifier.win);

    _dispatchKey(
      name: normalizedKey,
      down: false,
      press: true,
      alt: curAlt,
      ctrl: curCtrl,
      shift: curShift,
      command: curWin,
    );

    for (var i = stickyPressed.length - 1; i >= 0; i--) {
      final mod = stickyPressed[i];
      switch (mod) {
        case CodingModifier.ctrl:
          curCtrl = physCtrl;
          break;
        case CodingModifier.alt:
          curAlt = physAlt;
          break;
        case CodingModifier.shift:
          curShift = physShift;
          break;
        case CodingModifier.win:
          curWin = physWin;
          break;
      }
      _dispatchKey(
        name: _modifierKeyName(mod),
        down: false,
        press: false,
        alt: curAlt,
        ctrl: curCtrl,
        shift: curShift,
        command: curWin,
      );
    }
    _modifierController.consumeOneShot();
  }

  void _onKeyPointerDown(_PcKeySpec spec, PointerDownEvent event) {
    if (spec.modifier != null) {
      _onModifierPointerDown(spec.modifier!, event);
      return;
    }
    if (widget.readOnly) return;
    unawaited(
      spec.isAccent ? DeskLinkHaptics.light() : DeskLinkHaptics.selection(),
    );
    final keyName = spec.keyName!;
    _heldNonModifierPointers[event.pointer] = keyName;
    _fireNonModifierKey(keyName);

    if (spec.repeatable) {
      _cancelPointerRepeatTimers(event.pointer);
      _repeatDelayTimers[event.pointer] = Timer(
        widget.repeatInitialDelay,
        () {
          _repeatDelayTimers.remove(event.pointer);
          if (!mounted || !_heldNonModifierPointers.containsKey(event.pointer)) {
            return;
          }
          _fireNonModifierKey(keyName);
          _repeatPeriodicTimers[event.pointer] = Timer.periodic(
            widget.repeatInterval,
            (_) {
              if (!mounted ||
                  !_heldNonModifierPointers.containsKey(event.pointer)) {
                _cancelPointerRepeatTimers(event.pointer);
                return;
              }
              _fireNonModifierKey(keyName);
            },
          );
        },
      );
    }
    setState(() {});
  }

  void _onKeyPointerUp(
    _PcKeySpec spec,
    PointerEvent event, {
    required bool cancelled,
  }) {
    if (spec.modifier != null) {
      _onModifierPointerUp(spec.modifier!, event, cancelled: cancelled);
      return;
    }
    _cancelPointerRepeatTimers(event.pointer);
    _heldNonModifierPointers.remove(event.pointer);
    if (mounted) {
      setState(() {});
    }
  }

  void _updateOpacity(double nextValue, {required bool persist}) {
    final clamped = clampAndroidPcKeyboardOpacity(nextValue);
    setState(() => _opacity = clamped);
    widget.onOpacityChanged?.call(clamped);
    if (persist) {
      unawaited(
        saveAndroidPcKeyboardOpacity(
          clamped,
          writeOption: widget.writeOption,
        ),
      );
    }
  }

  String get _winLabel => widget.isPeerMacOS ? 'Cmd' : 'Win';

  List<List<_PcKeySpec>> _landscapeRows() {
    final row1Main = _fnActive
        ? List.generate(
            12,
            (i) => _PcKeySpec(
              label: 'F${i + 1}',
              keyName: 'VK_F${i + 1}',
              flex: 10,
            ),
          )
        : const [
            _PcKeySpec(label: '1', keyName: 'VK_1'),
            _PcKeySpec(label: '2', keyName: 'VK_2'),
            _PcKeySpec(label: '3', keyName: 'VK_3'),
            _PcKeySpec(label: '4', keyName: 'VK_4'),
            _PcKeySpec(label: '5', keyName: 'VK_5'),
            _PcKeySpec(label: '6', keyName: 'VK_6'),
            _PcKeySpec(label: '7', keyName: 'VK_7'),
            _PcKeySpec(label: '8', keyName: 'VK_8'),
            _PcKeySpec(label: '9', keyName: 'VK_9'),
            _PcKeySpec(label: '0', keyName: 'VK_0'),
            _PcKeySpec(label: '-', keyName: 'VK_MINUS'),
            _PcKeySpec(label: '=', keyName: 'VK_PLUS'),
          ];

    return [
      [
        const _PcKeySpec(
          label: 'Esc',
          keyName: 'VK_ESCAPE',
          flex: 12,
          isAccent: true,
        ),
        ...row1Main,
        const _PcKeySpec(
          label: '⌫',
          keyName: 'VK_BACK',
          flex: 16,
          repeatable: true,
          isAccent: true,
        ),
      ],
      [
        const _PcKeySpec(
          label: 'Tab',
          keyName: 'VK_TAB',
          flex: 14,
          isAccent: true,
        ),
        const _PcKeySpec(label: 'Q', keyName: 'VK_Q'),
        const _PcKeySpec(label: 'W', keyName: 'VK_W'),
        const _PcKeySpec(label: 'E', keyName: 'VK_E'),
        const _PcKeySpec(label: 'R', keyName: 'VK_R'),
        const _PcKeySpec(label: 'T', keyName: 'VK_T'),
        const _PcKeySpec(label: 'Y', keyName: 'VK_Y'),
        const _PcKeySpec(label: 'U', keyName: 'VK_U'),
        const _PcKeySpec(label: 'I', keyName: 'VK_I'),
        const _PcKeySpec(label: 'O', keyName: 'VK_O'),
        const _PcKeySpec(label: 'P', keyName: 'VK_P'),
        const _PcKeySpec(label: '[', keyName: 'VK_LBRACKET'),
        const _PcKeySpec(label: ']', keyName: 'VK_RBRACKET'),
        const _PcKeySpec(label: '\\', keyName: 'VK_BACKSLASH'),
        const _PcKeySpec(
          label: 'Del',
          keyName: 'VK_DELETE',
          flex: 14,
          repeatable: true,
          isAccent: true,
        ),
      ],
      [
        const _PcKeySpec(
          label: 'Caps',
          keyName: 'VK_CAPITAL',
          flex: 16,
          isAccent: true,
        ),
        const _PcKeySpec(label: 'A', keyName: 'VK_A'),
        const _PcKeySpec(label: 'S', keyName: 'VK_S'),
        const _PcKeySpec(label: 'D', keyName: 'VK_D'),
        const _PcKeySpec(label: 'F', keyName: 'VK_F'),
        const _PcKeySpec(label: 'G', keyName: 'VK_G'),
        const _PcKeySpec(label: 'H', keyName: 'VK_H'),
        const _PcKeySpec(label: 'J', keyName: 'VK_J'),
        const _PcKeySpec(label: 'K', keyName: 'VK_K'),
        const _PcKeySpec(label: 'L', keyName: 'VK_L'),
        const _PcKeySpec(label: ';', keyName: 'VK_SEMICOLON'),
        const _PcKeySpec(label: "'", keyName: 'VK_QUOTE'),
        const _PcKeySpec(
          label: 'Enter',
          keyName: 'VK_RETURN',
          flex: 22,
          isAccent: true,
        ),
      ],
      [
        const _PcKeySpec(
          label: 'Shift',
          modifier: CodingModifier.shift,
          flex: 18,
          isAccent: true,
        ),
        const _PcKeySpec(label: 'Z', keyName: 'VK_Z'),
        const _PcKeySpec(label: 'X', keyName: 'VK_X'),
        const _PcKeySpec(label: 'C', keyName: 'VK_C'),
        const _PcKeySpec(label: 'V', keyName: 'VK_V'),
        const _PcKeySpec(label: 'B', keyName: 'VK_B'),
        const _PcKeySpec(label: 'N', keyName: 'VK_N'),
        const _PcKeySpec(label: 'M', keyName: 'VK_M'),
        const _PcKeySpec(label: ',', keyName: 'VK_COMMA'),
        const _PcKeySpec(label: '.', keyName: '.'),
        const _PcKeySpec(label: '/', keyName: 'VK_SLASH'),
        const _PcKeySpec(
          label: '↑',
          keyName: 'VK_UP',
          flex: 11,
          repeatable: true,
          isAccent: true,
        ),
        _PcKeySpec(
          label: _fnActive ? 'PgUp' : 'Home',
          keyName: _fnActive ? 'VK_PRIOR' : 'VK_HOME',
          flex: 12,
          isAccent: true,
        ),
        _PcKeySpec(
          label: _fnActive ? 'PgDn' : 'End',
          keyName: _fnActive ? 'VK_NEXT' : 'VK_END',
          flex: 12,
          isAccent: true,
        ),
      ],
      [
        const _PcKeySpec(
          label: 'Ctrl',
          modifier: CodingModifier.ctrl,
          flex: 14,
          isAccent: true,
        ),
        _PcKeySpec(
          label: _winLabel,
          modifier: CodingModifier.win,
          flex: 13,
          isAccent: true,
        ),
        const _PcKeySpec(
          label: 'Alt',
          modifier: CodingModifier.alt,
          flex: 13,
          isAccent: true,
        ),
        const _PcKeySpec(
          label: 'Space',
          keyName: 'VK_SPACE',
          flex: 56,
          repeatable: true,
        ),
        _PcKeySpec(
          label: _fnActive ? 'PrtScr' : 'Ins',
          keyName: _fnActive ? 'VK_SNAPSHOT' : 'VK_INSERT',
          flex: 14,
          isAccent: true,
        ),
        const _PcKeySpec(
          label: '←',
          keyName: 'VK_LEFT',
          flex: 12,
          repeatable: true,
          isAccent: true,
        ),
        const _PcKeySpec(
          label: '↓',
          keyName: 'VK_DOWN',
          flex: 12,
          repeatable: true,
          isAccent: true,
        ),
        const _PcKeySpec(
          label: '→',
          keyName: 'VK_RIGHT',
          flex: 12,
          repeatable: true,
          isAccent: true,
        ),
      ],
    ];
  }

  List<List<_PcKeySpec>> _portraitRows() {
    switch (_portraitPage) {
      case _PortraitKeyboardPage.main:
        return [
          [
            const _PcKeySpec(
              label: 'Esc',
              keyName: 'VK_ESCAPE',
              flex: 12,
              isAccent: true,
            ),
            const _PcKeySpec(label: '1', keyName: 'VK_1'),
            const _PcKeySpec(label: '2', keyName: 'VK_2'),
            const _PcKeySpec(label: '3', keyName: 'VK_3'),
            const _PcKeySpec(label: '4', keyName: 'VK_4'),
            const _PcKeySpec(label: '5', keyName: 'VK_5'),
            const _PcKeySpec(label: '6', keyName: 'VK_6'),
            const _PcKeySpec(label: '7', keyName: 'VK_7'),
            const _PcKeySpec(label: '8', keyName: 'VK_8'),
            const _PcKeySpec(label: '9', keyName: 'VK_9'),
            const _PcKeySpec(label: '0', keyName: 'VK_0'),
            const _PcKeySpec(
              label: '⌫',
              keyName: 'VK_BACK',
              flex: 14,
              repeatable: true,
              isAccent: true,
            ),
          ],
          const [
            _PcKeySpec(label: 'Q', keyName: 'VK_Q'),
            _PcKeySpec(label: 'W', keyName: 'VK_W'),
            _PcKeySpec(label: 'E', keyName: 'VK_E'),
            _PcKeySpec(label: 'R', keyName: 'VK_R'),
            _PcKeySpec(label: 'T', keyName: 'VK_T'),
            _PcKeySpec(label: 'Y', keyName: 'VK_Y'),
            _PcKeySpec(label: 'U', keyName: 'VK_U'),
            _PcKeySpec(label: 'I', keyName: 'VK_I'),
            _PcKeySpec(label: 'O', keyName: 'VK_O'),
            _PcKeySpec(label: 'P', keyName: 'VK_P'),
          ],
          const [
            _PcKeySpec(label: 'A', keyName: 'VK_A'),
            _PcKeySpec(label: 'S', keyName: 'VK_S'),
            _PcKeySpec(label: 'D', keyName: 'VK_D'),
            _PcKeySpec(label: 'F', keyName: 'VK_F'),
            _PcKeySpec(label: 'G', keyName: 'VK_G'),
            _PcKeySpec(label: 'H', keyName: 'VK_H'),
            _PcKeySpec(label: 'J', keyName: 'VK_J'),
            _PcKeySpec(label: 'K', keyName: 'VK_K'),
            _PcKeySpec(label: 'L', keyName: 'VK_L'),
            _PcKeySpec(
              label: 'Enter',
              keyName: 'VK_RETURN',
              flex: 16,
              isAccent: true,
            ),
          ],
          const [
            _PcKeySpec(
              label: 'Shift',
              modifier: CodingModifier.shift,
              flex: 14,
              isAccent: true,
            ),
            _PcKeySpec(label: 'Z', keyName: 'VK_Z'),
            _PcKeySpec(label: 'X', keyName: 'VK_X'),
            _PcKeySpec(label: 'C', keyName: 'VK_C'),
            _PcKeySpec(label: 'V', keyName: 'VK_V'),
            _PcKeySpec(label: 'B', keyName: 'VK_B'),
            _PcKeySpec(label: 'N', keyName: 'VK_N'),
            _PcKeySpec(label: 'M', keyName: 'VK_M'),
            _PcKeySpec(label: ',', keyName: 'VK_COMMA', flex: 8),
            _PcKeySpec(label: '.', keyName: '.', flex: 8),
            _PcKeySpec(label: '/', keyName: 'VK_SLASH', flex: 8),
          ],
          [
            const _PcKeySpec(
              label: 'Ctrl',
              modifier: CodingModifier.ctrl,
              flex: 12,
              isAccent: true,
            ),
            _PcKeySpec(
              label: _winLabel,
              modifier: CodingModifier.win,
              flex: 11,
              isAccent: true,
            ),
            const _PcKeySpec(
              label: 'Alt',
              modifier: CodingModifier.alt,
              flex: 11,
              isAccent: true,
            ),
            const _PcKeySpec(
              label: 'Space',
              keyName: 'VK_SPACE',
              flex: 32,
              repeatable: true,
            ),
            const _PcKeySpec(
              label: '←',
              keyName: 'VK_LEFT',
              flex: 9,
              repeatable: true,
              isAccent: true,
            ),
            const _PcKeySpec(
              label: '↑',
              keyName: 'VK_UP',
              flex: 9,
              repeatable: true,
              isAccent: true,
            ),
            const _PcKeySpec(
              label: '↓',
              keyName: 'VK_DOWN',
              flex: 9,
              repeatable: true,
              isAccent: true,
            ),
            const _PcKeySpec(
              label: '→',
              keyName: 'VK_RIGHT',
              flex: 9,
              repeatable: true,
              isAccent: true,
            ),
          ],
        ];
      case _PortraitKeyboardPage.fn:
        return [
          [
            for (var i = 1; i <= 6; i++)
              _PcKeySpec(label: 'F$i', keyName: 'VK_F$i'),
          ],
          [
            for (var i = 7; i <= 12; i++)
              _PcKeySpec(label: 'F$i', keyName: 'VK_F$i'),
          ],
          const [
            _PcKeySpec(label: 'Esc', keyName: 'VK_ESCAPE', isAccent: true),
            _PcKeySpec(label: 'Tab', keyName: 'VK_TAB', isAccent: true),
            _PcKeySpec(label: 'Caps', keyName: 'VK_CAPITAL', isAccent: true),
            _PcKeySpec(label: 'PrtScr', keyName: 'VK_SNAPSHOT', isAccent: true),
            _PcKeySpec(label: 'Ins', keyName: 'VK_INSERT', isAccent: true),
            _PcKeySpec(
              label: 'Del',
              keyName: 'VK_DELETE',
              repeatable: true,
              isAccent: true,
            ),
          ],
          const [
            _PcKeySpec(label: '`', keyName: '`'),
            _PcKeySpec(label: '-', keyName: 'VK_MINUS'),
            _PcKeySpec(label: '=', keyName: 'VK_PLUS'),
            _PcKeySpec(label: '[', keyName: 'VK_LBRACKET'),
            _PcKeySpec(label: ']', keyName: 'VK_RBRACKET'),
            _PcKeySpec(label: '\\', keyName: 'VK_BACKSLASH'),
            _PcKeySpec(label: ';', keyName: 'VK_SEMICOLON'),
            _PcKeySpec(label: "'", keyName: 'VK_QUOTE'),
          ],
          [
            const _PcKeySpec(
              label: 'Ctrl',
              modifier: CodingModifier.ctrl,
              flex: 12,
              isAccent: true,
            ),
            _PcKeySpec(
              label: _winLabel,
              modifier: CodingModifier.win,
              flex: 12,
              isAccent: true,
            ),
            const _PcKeySpec(
              label: 'Alt',
              modifier: CodingModifier.alt,
              flex: 12,
              isAccent: true,
            ),
            const _PcKeySpec(
              label: 'Shift',
              modifier: CodingModifier.shift,
              flex: 14,
              isAccent: true,
            ),
            const _PcKeySpec(
              label: 'Space',
              keyName: 'VK_SPACE',
              flex: 28,
              repeatable: true,
            ),
          ],
        ];
      case _PortraitKeyboardPage.navNum:
        return [
          const [
            _PcKeySpec(label: '7', keyName: 'VK_7'),
            _PcKeySpec(label: '8', keyName: 'VK_8'),
            _PcKeySpec(label: '9', keyName: 'VK_9'),
            _PcKeySpec(label: 'Home', keyName: 'VK_HOME', isAccent: true),
            _PcKeySpec(
              label: '↑',
              keyName: 'VK_UP',
              repeatable: true,
              isAccent: true,
            ),
            _PcKeySpec(label: 'PgUp', keyName: 'VK_PRIOR', isAccent: true),
          ],
          const [
            _PcKeySpec(label: '4', keyName: 'VK_4'),
            _PcKeySpec(label: '5', keyName: 'VK_5'),
            _PcKeySpec(label: '6', keyName: 'VK_6'),
            _PcKeySpec(
              label: '←',
              keyName: 'VK_LEFT',
              repeatable: true,
              isAccent: true,
            ),
            _PcKeySpec(
              label: '↓',
              keyName: 'VK_DOWN',
              repeatable: true,
              isAccent: true,
            ),
            _PcKeySpec(
              label: '→',
              keyName: 'VK_RIGHT',
              repeatable: true,
              isAccent: true,
            ),
          ],
          const [
            _PcKeySpec(label: '1', keyName: 'VK_1'),
            _PcKeySpec(label: '2', keyName: 'VK_2'),
            _PcKeySpec(label: '3', keyName: 'VK_3'),
            _PcKeySpec(label: 'End', keyName: 'VK_END', isAccent: true),
            _PcKeySpec(label: 'Ins', keyName: 'VK_INSERT', isAccent: true),
            _PcKeySpec(label: 'PgDn', keyName: 'VK_NEXT', isAccent: true),
          ],
          const [
            _PcKeySpec(label: '0', keyName: 'VK_0'),
            _PcKeySpec(label: '.', keyName: '.'),
            _PcKeySpec(label: '-', keyName: 'VK_MINUS'),
            _PcKeySpec(label: '=', keyName: 'VK_PLUS'),
            _PcKeySpec(
              label: '⌫',
              keyName: 'VK_BACK',
              repeatable: true,
              isAccent: true,
            ),
            _PcKeySpec(label: 'Enter', keyName: 'VK_RETURN', isAccent: true),
          ],
          [
            const _PcKeySpec(
              label: 'Ctrl',
              modifier: CodingModifier.ctrl,
              isAccent: true,
            ),
            _PcKeySpec(
              label: _winLabel,
              modifier: CodingModifier.win,
              isAccent: true,
            ),
            const _PcKeySpec(
              label: 'Alt',
              modifier: CodingModifier.alt,
              isAccent: true,
            ),
            const _PcKeySpec(
              label: 'Shift',
              modifier: CodingModifier.shift,
              isAccent: true,
            ),
            const _PcKeySpec(
              label: 'Tab',
              keyName: 'VK_TAB',
              isAccent: true,
            ),
            const _PcKeySpec(
              label: 'Del',
              keyName: 'VK_DELETE',
              repeatable: true,
              isAccent: true,
            ),
          ],
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible && _visibilityController.isDismissed) {
      return const SizedBox.shrink();
    }
    final mediaHeight = MediaQuery.sizeOf(context).height;
    return AnimatedBuilder(
      animation: _modifierController,
      builder: (context, _) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.hasBoundedWidth
                ? constraints.maxWidth
                : MediaQuery.sizeOf(context).width;
            final isPortrait = constraints.hasBoundedHeight
                ? (maxWidth < constraints.maxHeight || maxWidth < 520)
                : (maxWidth < MediaQuery.sizeOf(context).height ||
                    maxWidth < 520);

            final effectiveHeight = constraints.hasBoundedHeight
                ? math.min(mediaHeight, constraints.maxHeight)
                : mediaHeight;
            final extraOpacityHeight =
                _opacitySliderOpen ? _kOpacityStripHeight : 0.0;
            final double targetHeight;
            if (isPortrait) {
              final preferred =
                  math.max(252.0, mediaHeight * 0.36) + extraOpacityHeight;
              targetHeight = constraints.hasBoundedHeight
                  ? math.min(constraints.maxHeight, preferred)
                  : preferred;
            } else {
              final baseLandscapeHeight = effectiveHeight < 420.0
                  ? math.min(effectiveHeight * 0.42, 184.0)
                  : (effectiveHeight * _kLandscapeHeightFraction)
                      .clamp(184.0, 296.0);
              final preferred = baseLandscapeHeight + extraOpacityHeight;
              targetHeight = constraints.hasBoundedHeight
                  ? math.min(constraints.maxHeight, preferred)
                  : preferred;
            }

            _scheduleLayoutMetricsReport();

            final rows = isPortrait ? _portraitRows() : _landscapeRows();
            final bgAlpha = _opacity.clamp(
              kMinAndroidPcKeyboardOpacity,
              kMaxAndroidPcKeyboardOpacity,
            );

            final Widget panel = Container(
              key: _boundsKey,
              height: targetHeight,
              decoration: BoxDecoration(
                color: _kPanelBgColor.withOpacity(bgAlpha),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.28),
                    blurRadius: 10,
                    offset: const Offset(0, -2),
                  ),
                ],
              ),
              child: SafeArea(
                top: false,
                left: true,
                right: true,
                bottom: true,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
                  child: Column(
                    children: [
                      _buildTopBar(bgAlpha),
                      if (_opacitySliderOpen) _buildOpacitySliderBar(bgAlpha),
                      if (isPortrait) _buildPortraitTabBar(bgAlpha),
                      const SizedBox(height: 3),
                      Expanded(
                        child: Column(
                          children: [
                            for (var r = 0; r < rows.length; r++) ...[
                              if (r > 0) const SizedBox(height: 3),
                              Expanded(
                                child: _buildKeyRow(
                                  rows[r],
                                  compact: (targetHeight - extraOpacityHeight) <
                                      210,
                                  bgAlpha: bgAlpha,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );

            return KeyedSubtree(
              key: AndroidVirtualPcKeyboard.rootKey,
              child: IgnorePointer(
                ignoring: !widget.visible,
                child: ExcludeSemantics(
                  excluding: !widget.visible,
                  child: FadeTransition(
                    opacity: _visibilityOpacity,
                    child: ScaleTransition(
                      scale: _visibilityScale,
                      alignment: Alignment.bottomCenter,
                      child: panel,
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildTopBar(double bgAlpha) {
    final topKeys = [
      (
        key: const ValueKey('pc-kbd-top-esc'),
        spec: const _PcKeySpec(
          label: 'Esc',
          keyName: 'VK_ESCAPE',
          isAccent: true,
        ),
      ),
      (
        key: const ValueKey('pc-kbd-top-tab'),
        spec: const _PcKeySpec(
          label: 'Tab',
          keyName: 'VK_TAB',
          isAccent: true,
        ),
      ),
      (
        key: const ValueKey('pc-kbd-top-mod-ctrl'),
        spec: const _PcKeySpec(
          label: 'Ctrl',
          modifier: CodingModifier.ctrl,
          isAccent: true,
        ),
      ),
      (
        key: const ValueKey('pc-kbd-top-mod-alt'),
        spec: const _PcKeySpec(
          label: 'Alt',
          modifier: CodingModifier.alt,
          isAccent: true,
        ),
      ),
      (
        key: const ValueKey('pc-kbd-top-mod-win'),
        spec: _PcKeySpec(
          label: _winLabel,
          modifier: CodingModifier.win,
          isAccent: true,
        ),
      ),
    ];

    return SizedBox(
      height: _kTopBarHeight,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxWidth = constraints.hasBoundedWidth
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width;
          final compactTop = maxWidth < 340.0;
          final ultraNarrow = maxWidth < 260.0;
          final btnSize = ultraNarrow ? 28.0 : 30.0;
          final innerGap = compactTop ? 3.0 : 4.0;
          final sectionGap = compactTop ? 4.0 : 6.0;

          final imeButton = ConstrainedBox(
            constraints: BoxConstraints(maxWidth: math.max(52.0, maxWidth * 0.28)),
            child: _buildTopActionPill(
              buttonKey: AndroidVirtualPcKeyboard.imeSwitchKey,
              icon: Icons.translate_rounded,
              label: '中/英',
              tooltip: '切换系统输入法',
              horizontalPadding: compactTop ? 7.0 : 9.0,
              bgAlpha: bgAlpha,
              onTap: widget.onSwitchToSystemIme == null
                  ? null
                  : () {
                      unawaited(DeskLinkHaptics.light());
                      widget.onSwitchToSystemIme!();
                    },
            ),
          );

          final middleStrip = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < topKeys.length; i++) ...[
                if (i > 0) SizedBox(width: innerGap),
                _buildTopFunctionKeyPill(
                  key: topKeys[i].key,
                  spec: topKeys[i].spec,
                  bgAlpha: bgAlpha,
                ),
              ],
              SizedBox(width: innerGap),
              _buildTopActionPill(
                buttonKey: AndroidVirtualPcKeyboard.fnToggleKey,
                label: 'Fn',
                active: _fnActive,
                horizontalPadding: compactTop ? 7.0 : 9.0,
                bgAlpha: bgAlpha,
                onTap: () {
                  unawaited(DeskLinkHaptics.light());
                  setState(() => _fnActive = !_fnActive);
                },
              ),
            ],
          );

          final trailingActions = <Widget>[
            _buildTopIconButton(
              buttonKey: AndroidVirtualPcKeyboard.promptSenderKey,
              icon: Icons.edit_note_rounded,
              tooltip: '多行输入',
              size: btnSize,
              bgAlpha: bgAlpha,
              onTap: widget.onOpenPromptSender == null
                  ? null
                  : () {
                      unawaited(DeskLinkHaptics.selection());
                      widget.onOpenPromptSender!();
                    },
            ),
            SizedBox(width: innerGap),
            _buildTopIconButton(
              buttonKey: AndroidVirtualPcKeyboard.shortcutBarKey,
              icon: Icons.bolt_rounded,
              tooltip: '组合键',
              size: btnSize,
              bgAlpha: bgAlpha,
              onTap: widget.onToggleShortcutBar == null
                  ? null
                  : () {
                      unawaited(DeskLinkHaptics.selection());
                      widget.onToggleShortcutBar!();
                    },
            ),
            SizedBox(width: innerGap),
            _buildTopIconButton(
              buttonKey: AndroidVirtualPcKeyboard.opacityToggleKey,
              icon: Icons.opacity_rounded,
              tooltip: '透明度',
              size: btnSize,
              active: _opacitySliderOpen,
              bgAlpha: bgAlpha,
              onTap: () {
                unawaited(DeskLinkHaptics.selection());
                setState(() => _opacitySliderOpen = !_opacitySliderOpen);
                _scheduleLayoutMetricsReport();
              },
            ),
            SizedBox(width: innerGap),
            _buildTopIconButton(
              buttonKey: AndroidVirtualPcKeyboard.closeKey,
              icon: Icons.keyboard_hide_rounded,
              tooltip: '收起',
              size: btnSize,
              bgAlpha: bgAlpha,
              onTap: widget.onClose == null
                  ? null
                  : () {
                      unawaited(DeskLinkHaptics.light());
                      widget.onClose!();
                    },
            ),
          ];

          if (ultraNarrow) {
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  imeButton,
                  SizedBox(width: sectionGap),
                  middleStrip,
                  SizedBox(width: sectionGap),
                  ...trailingActions,
                ],
              ),
            );
          }

          return Row(
            children: [
              imeButton,
              SizedBox(width: sectionGap),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: middleStrip,
                ),
              ),
              SizedBox(width: sectionGap),
              ...trailingActions,
            ],
          );
        },
      ),
    );
  }

  Widget _buildTopFunctionKeyPill({
    required Key key,
    required _PcKeySpec spec,
    required double bgAlpha,
  }) {
    final mod = spec.modifier;
    final bool physicallyHeld;
    final CodingModifierState stickyState;
    if (mod != null) {
      physicallyHeld = _isModifierPhysicallyHeld(mod);
      stickyState = _modifierController.stateOf(mod);
    } else {
      physicallyHeld = _heldNonModifierPointers.containsValue(spec.keyName);
      stickyState = CodingModifierState.off;
    }

    final isActive = physicallyHeld ||
        stickyState == CodingModifierState.locked ||
        stickyState == CodingModifierState.oneShot;
    final bg = isActive
        ? _kKeyActiveColor
        : _kKeyFunctionColor.withOpacity(bgAlpha);

    return Listener(
      key: key,
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) => _onKeyPointerDown(spec, event),
      onPointerUp: (event) => _onKeyPointerUp(spec, event, cancelled: false),
      onPointerCancel: (event) =>
          _onKeyPointerUp(spec, event, cancelled: true),
      child: Opacity(
        opacity: widget.readOnly ? 0.45 : 1.0,
        child: AnimatedContainer(
          duration: DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.fast),
          curve: DeskLinkMotion.easeOut,
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                spec.label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (stickyState == CodingModifierState.oneShot) ...[
                const SizedBox(width: 3),
                Container(
                  width: 5,
                  height: 5,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                  ),
                ),
              ] else if (stickyState == CodingModifierState.locked) ...[
                const SizedBox(width: 3),
                const Icon(Icons.lock, size: 10, color: Colors.white),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopActionPill({
    Key? buttonKey,
    IconData? icon,
    required String label,
    String? tooltip,
    bool active = false,
    double horizontalPadding = 9.0,
    required double bgAlpha,
    VoidCallback? onTap,
  }) {
    final bg = active
        ? _kKeyActiveColor
        : _kKeyFunctionColor.withOpacity(bgAlpha);
    Widget button = Material(
      key: buttonKey,
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Container(
          height: 30,
          padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 13, color: Colors.white),
                const SizedBox(width: 4),
              ],
              Flexible(
                fit: FlexFit.loose,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (tooltip != null) {
      button = Tooltip(message: tooltip, child: button);
    }
    return button;
  }

  Widget _buildTopIconButton({
    required Key buttonKey,
    required IconData icon,
    required String tooltip,
    double size = 30.0,
    bool active = false,
    required double bgAlpha,
    VoidCallback? onTap,
  }) {
    final bg = active
        ? _kKeyActiveColor
        : _kKeyFunctionColor.withOpacity(bgAlpha);
    return Tooltip(
      message: tooltip,
      child: Material(
        key: buttonKey,
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: Container(
            width: size,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(icon, size: 16, color: Colors.white),
          ),
        ),
      ),
    );
  }

  Widget _buildOpacitySliderBar(double bgAlpha) {
    final percent = (_opacity * 100).round();
    return Container(
      height: 30,
      margin: const EdgeInsets.only(top: 2, bottom: 2),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: _kKeyFunctionColor.withOpacity(bgAlpha),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        children: [
          const Text(
            '键盘透明度',
            style: TextStyle(
              color: Color(0xFFD1D5DB),
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 2.5,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              ),
              child: Slider(
                key: AndroidVirtualPcKeyboard.opacitySliderKey,
                min: kMinAndroidPcKeyboardOpacity,
                max: kMaxAndroidPcKeyboardOpacity,
                value: _opacity,
                activeColor: _kKeyActiveColor,
                inactiveColor: Colors.white.withOpacity(0.22),
                onChanged: (v) => _updateOpacity(v, persist: false),
                onChangeEnd: (v) => _updateOpacity(v, persist: true),
              ),
            ),
          ),
          SizedBox(
            width: 36,
            child: Text(
              '$percent%',
              textAlign: TextAlign.right,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPortraitTabBar(double bgAlpha) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: SizedBox(
        height: _kPortraitTabBarHeight,
        child: Row(
          children: [
            _buildPortraitTabChip('主键盘', _PortraitKeyboardPage.main, bgAlpha),
            const SizedBox(width: 6),
            _buildPortraitTabChip(
              '功能/F1-F12',
              _PortraitKeyboardPage.fn,
              bgAlpha,
            ),
            const SizedBox(width: 6),
            _buildPortraitTabChip(
              '导航/数字',
              _PortraitKeyboardPage.navNum,
              bgAlpha,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPortraitTabChip(
    String label,
    _PortraitKeyboardPage page,
    double bgAlpha,
  ) {
    final selected = _portraitPage == page;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          unawaited(DeskLinkHaptics.selection());
          setState(() => _portraitPage = page);
        },
        child: AnimatedContainer(
          duration:
              DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.fast),
          curve: DeskLinkMotion.easeOut,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? _kKeyActiveColor
                : _kKeyFunctionColor.withOpacity(bgAlpha),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected ? Colors.white : const Color(0xFFD1D5DB),
              fontSize: 11,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKeyRow(
    List<_PcKeySpec> specs, {
    required bool compact,
    required double bgAlpha,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < specs.length; i++) ...[
          if (i > 0) const SizedBox(width: 3),
          Expanded(
            flex: specs[i].flex,
            child: _buildKeyButton(
              specs[i],
              compact: compact,
              bgAlpha: bgAlpha,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildKeyButton(
    _PcKeySpec spec, {
    required bool compact,
    required double bgAlpha,
  }) {
    final mod = spec.modifier;
    final bool physicallyHeld;
    final CodingModifierState stickyState;
    if (mod != null) {
      physicallyHeld = _isModifierPhysicallyHeld(mod);
      stickyState = _modifierController.stateOf(mod);
    } else {
      physicallyHeld = _heldNonModifierPointers.containsValue(spec.keyName);
      stickyState = CodingModifierState.off;
    }

    final isActive = physicallyHeld ||
        stickyState == CodingModifierState.locked ||
        stickyState == CodingModifierState.oneShot;
    final Color bg;
    if (isActive) {
      bg = _kKeyActiveColor;
    } else if (spec.isAccent) {
      bg = _kKeyFunctionColor.withOpacity(bgAlpha);
    } else {
      bg = _kKeyNormalColor.withOpacity(bgAlpha);
    }

    final keyTag = mod != null ? 'mod-${mod.name}' : spec.keyName!;
    return Listener(
      key: ValueKey('pc-kbd-key-$keyTag'),
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) => _onKeyPointerDown(spec, event),
      onPointerUp: (event) => _onKeyPointerUp(spec, event, cancelled: false),
      onPointerCancel: (event) =>
          _onKeyPointerUp(spec, event, cancelled: true),
      child: Opacity(
        opacity: widget.readOnly ? 0.45 : 1.0,
        child: AnimatedContainer(
          duration:
              DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.fast),
          curve: DeskLinkMotion.easeOut,
          alignment: Alignment.center,
          padding: EdgeInsets.symmetric(horizontal: compact ? 2 : 4),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(6),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  spec.label,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: compact ? 11 : 12.5,
                    fontWeight:
                        spec.isAccent ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
                if (stickyState == CodingModifierState.oneShot) ...[
                  const SizedBox(width: 3),
                  Container(
                    width: 5,
                    height: 5,
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                    ),
                  ),
                ] else if (stickyState == CodingModifierState.locked) ...[
                  const SizedBox(width: 3),
                  const Icon(Icons.lock, size: 10, color: Colors.white),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
