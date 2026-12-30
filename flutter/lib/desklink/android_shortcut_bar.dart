import 'dart:async';
import 'dart:convert';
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

const String kAndroidCustomShortcutsOptionKey = 'android-custom-shortcuts-v1';
const double kAndroidShortcutBarDragSlop = 10.0;

const Color _kBarBg = Color(0xE622242A);
const Color _kTileBg = Color(0xFF383A42);
const Color _kTilePressedBg = Color(0xFF3B82F6);
const Color _kDangerText = Color(0xFFF59E0B);
const Color _kDialogBg = Color(0xFF25272C);
const Color _kDialogCardBg = Color(0xFF54565D);
const Color _kDialogFieldBg = Color(0xFF383A40);
const Color _kAccentBlue = Color(0xFF3B82F6);
const Color _kTextPrimary = Color(0xFFFFFFFF);
const Color _kTextSecondary = Color(0xFFB0B4BE);

bool _isFlutterTestEnvironment() =>
    isTest || (!kIsWeb && Platform.environment['FLUTTER_TEST'] == 'true');

/// Definition of a main key choice in the custom shortcut editor.
class AndroidShortcutKeyChoice {
  final String label;
  final String keyName;

  const AndroidShortcutKeyChoice({
    required this.label,
    required this.keyName,
  });
}

/// All selectable main keys for [AndroidCustomShortcut].
final List<AndroidShortcutKeyChoice> kAndroidShortcutKeyChoices = [
  for (var code = 65; code <= 90; code++)
    AndroidShortcutKeyChoice(
      label: String.fromCharCode(code),
      keyName: 'VK_${String.fromCharCode(code)}',
    ),
  for (var digit = 0; digit <= 9; digit++)
    AndroidShortcutKeyChoice(
      label: '$digit',
      keyName: 'VK_$digit',
    ),
  for (var f = 1; f <= 12; f++)
    AndroidShortcutKeyChoice(
      label: 'F$f',
      keyName: 'VK_F$f',
    ),
  const AndroidShortcutKeyChoice(label: 'Tab', keyName: 'VK_TAB'),
  const AndroidShortcutKeyChoice(label: 'Esc', keyName: 'VK_ESCAPE'),
  const AndroidShortcutKeyChoice(label: 'Del', keyName: 'VK_DELETE'),
  const AndroidShortcutKeyChoice(label: 'Home', keyName: 'VK_HOME'),
  const AndroidShortcutKeyChoice(label: 'End', keyName: 'VK_END'),
  const AndroidShortcutKeyChoice(label: 'PgUp', keyName: 'VK_PRIOR'),
  const AndroidShortcutKeyChoice(label: 'PgDn', keyName: 'VK_NEXT'),
  const AndroidShortcutKeyChoice(label: '`', keyName: '`'),
  const AndroidShortcutKeyChoice(label: '/', keyName: 'VK_SLASH'),
  const AndroidShortcutKeyChoice(label: 'Space', keyName: 'VK_SPACE'),
  const AndroidShortcutKeyChoice(label: 'Enter', keyName: 'VK_RETURN'),
  const AndroidShortcutKeyChoice(label: '←', keyName: 'VK_LEFT'),
  const AndroidShortcutKeyChoice(label: '↑', keyName: 'VK_UP'),
  const AndroidShortcutKeyChoice(label: '↓', keyName: 'VK_DOWN'),
  const AndroidShortcutKeyChoice(label: '→', keyName: 'VK_RIGHT'),
];

String formatAndroidShortcutComboLabel({
  required bool ctrl,
  required bool alt,
  required bool shift,
  required bool win,
  required String keyName,
  bool isPeerMacOS = false,
}) {
  final parts = <String>[
    if (ctrl) 'Ctrl',
    if (alt) 'Alt',
    if (shift) 'Shift',
    if (win) (isPeerMacOS ? 'Cmd' : 'Win'),
  ];
  final match = kAndroidShortcutKeyChoices.where((c) => c.keyName == keyName);
  final keyLabel = match.isNotEmpty
      ? match.first.label
      : (keyName.startsWith('VK_') ? keyName.substring(3) : keyName);
  parts.add(keyLabel);
  return parts.join('+');
}

/// User-defined shortcut combination persisted as JSON.
class AndroidCustomShortcut {
  final String id;
  final String label;
  final bool ctrl;
  final bool alt;
  final bool shift;
  final bool win;
  final String keyName;

  const AndroidCustomShortcut({
    required this.id,
    required this.label,
    this.ctrl = false,
    this.alt = false,
    this.shift = false,
    this.win = false,
    required this.keyName,
  });

  AndroidCustomShortcut copyWith({
    String? id,
    String? label,
    bool? ctrl,
    bool? alt,
    bool? shift,
    bool? win,
    String? keyName,
  }) {
    return AndroidCustomShortcut(
      id: id ?? this.id,
      label: label ?? this.label,
      ctrl: ctrl ?? this.ctrl,
      alt: alt ?? this.alt,
      shift: shift ?? this.shift,
      win: win ?? this.win,
      keyName: keyName ?? this.keyName,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'label': label,
        'ctrl': ctrl,
        'alt': alt,
        'shift': shift,
        'win': win,
        'keyName': keyName,
      };

  static AndroidCustomShortcut? fromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString().trim() ?? '';
    final label = json['label']?.toString().trim() ?? '';
    final keyName = json['keyName']?.toString().trim() ?? '';
    if (id.isEmpty || label.isEmpty || keyName.isEmpty) {
      return null;
    }
    return AndroidCustomShortcut(
      id: id,
      label: label,
      ctrl: json['ctrl'] == true,
      alt: json['alt'] == true,
      shift: json['shift'] == true,
      win: json['win'] == true,
      keyName: keyName,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AndroidCustomShortcut &&
          other.id == id &&
          other.label == label &&
          other.ctrl == ctrl &&
          other.alt == alt &&
          other.shift == shift &&
          other.win == win &&
          other.keyName == keyName;

  @override
  int get hashCode =>
      Object.hash(id, label, ctrl, alt, shift, win, keyName);
}

List<AndroidCustomShortcut> parseAndroidCustomShortcuts(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return const <AndroidCustomShortcut>[];
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! List) {
      return const <AndroidCustomShortcut>[];
    }
    final result = <AndroidCustomShortcut>[];
    for (final item in decoded) {
      if (item is Map) {
        final parsed = AndroidCustomShortcut.fromJson(
          Map<String, dynamic>.from(item),
        );
        if (parsed != null) {
          result.add(parsed);
        }
      }
    }
    return result;
  } catch (_) {
    return const <AndroidCustomShortcut>[];
  }
}

String encodeAndroidCustomShortcuts(List<AndroidCustomShortcut> shortcuts) {
  return jsonEncode(shortcuts.map((s) => s.toJson()).toList(growable: false));
}

List<AndroidCustomShortcut> loadAndroidCustomShortcuts({
  String Function(String key)? readOption,
}) {
  try {
    if (readOption != null) {
      return parseAndroidCustomShortcuts(
        readOption(kAndroidCustomShortcutsOptionKey),
      );
    }
    if (_isFlutterTestEnvironment()) {
      return const <AndroidCustomShortcut>[];
    }
    return parseAndroidCustomShortcuts(
      bind.getLocalFlutterOption(k: kAndroidCustomShortcutsOptionKey),
    );
  } catch (_) {
    return const <AndroidCustomShortcut>[];
  }
}

Future<void> saveAndroidCustomShortcuts(
  List<AndroidCustomShortcut> shortcuts, {
  Future<void> Function(String key, String value)? writeOption,
}) async {
  final encoded = encodeAndroidCustomShortcuts(shortcuts);
  try {
    if (writeOption != null) {
      await writeOption(kAndroidCustomShortcutsOptionKey, encoded);
      return;
    }
    if (_isFlutterTestEnvironment()) {
      return;
    }
    await bind.setLocalFlutterOption(
      k: kAndroidCustomShortcutsOptionKey,
      v: encoded,
    );
  } catch (_) {}
}

class _PresetShortcutSpec {
  final String label;
  final VoidCallback onTrigger;
  final bool isDanger;

  const _PresetShortcutSpec({
    required this.label,
    required this.onTrigger,
    this.isDanger = false,
  });
}

/// Matte borderless draggable floating bar for one-tap PC & coding shortcuts.
///
/// Operates independently of any open keyboard and respects SafeArea bounds
/// plus [rightEdgeAvoidance] with a drag slop on its handle.
class AndroidShortcutFloatingBar extends StatefulWidget {
  static const Key rootKey = ValueKey('android-shortcut-floating-bar');
  static const Key dragHandleKey = ValueKey('android-shortcut-bar-drag-handle');
  static const Key addCustomButtonKey = ValueKey('android-shortcut-bar-add-btn');
  static const Key closeButtonKey = ValueKey('android-shortcut-bar-close-btn');

  final SessionKeyDispatcher? onDispatchKey;
  final InputModel? inputModel;
  final UuidValue? sessionId;
  final CodingModifierController? modifierController;
  final VoidCallback? clearUpstreamModifiers;
  final bool isPeerMacOS;
  final bool readOnly;
  final bool visible;
  final Future<void> Function()? onPaste;
  final VoidCallback? onClose;
  final List<AndroidCustomShortcut>? initialCustomShortcuts;
  final ValueChanged<List<AndroidCustomShortcut>>? onCustomShortcutsChanged;
  final String Function(String key)? readOption;
  final Future<void> Function(String key, String value)? writeOption;
  final ValueChanged<Rect?>? onBlockedRectChanged;
  final GlobalKey? blockedRectAncestorKey;
  final Offset? initialOffset;
  final double rightEdgeAvoidance;

  const AndroidShortcutFloatingBar({
    super.key,
    this.onDispatchKey,
    this.inputModel,
    this.sessionId,
    this.modifierController,
    this.clearUpstreamModifiers,
    this.isPeerMacOS = false,
    this.readOnly = false,
    this.visible = true,
    this.onPaste,
    this.onClose,
    this.initialCustomShortcuts,
    this.onCustomShortcutsChanged,
    this.readOption,
    this.writeOption,
    this.onBlockedRectChanged,
    this.blockedRectAncestorKey,
    this.initialOffset,
    this.rightEdgeAvoidance = 0.0,
  });

  @override
  State<AndroidShortcutFloatingBar> createState() =>
      _AndroidShortcutFloatingBarState();
}

class _AndroidShortcutFloatingBarState
    extends State<AndroidShortcutFloatingBar>
    with SingleTickerProviderStateMixin {
  static const double _kEdgeSnapThreshold = 24.0;

  final GlobalKey _barBoundsKey = GlobalKey();
  late final AnimationController _visibilityController;
  late final Animation<double> _visibilityOpacity;
  late final Animation<double> _visibilityScale;
  bool _visibilityInitialized = false;
  late List<AndroidCustomShortcut> _customShortcuts;

  Offset _barOffset = Offset.zero;
  bool _positionInitialized = false;
  Size _measuredBarSize = const Size(340, 42);
  Size? _lastViewportSize;
  EdgeInsets? _lastSafePadding;
  double _lastRightEdgeAvoidance = 0.0;

  double get _effectiveRightEdgeAvoidance =>
      (widget.rightEdgeAvoidance.isFinite && widget.rightEdgeAvoidance > 0.0)
          ? widget.rightEdgeAvoidance
          : 0.0;

  int? _dragPointer;
  Offset _dragStartGlobal = Offset.zero;
  Offset _dragLastGlobal = Offset.zero;
  bool _dragActive = false;

  Rect? _lastReportedRect;
  bool _rectReportScheduled = false;

  @override
  void initState() {
    super.initState();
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
    _visibilityScale = Tween<double>(begin: 0.94, end: 1.0).animate(
      CurvedAnimation(
        parent: _visibilityController,
        curve: DeskLinkMotion.easeOut,
        reverseCurve: DeskLinkMotion.easeIn,
      ),
    );
    _visibilityController.addStatusListener(_handleVisibilityStatus);
    _customShortcuts = List<AndroidCustomShortcut>.from(
      widget.initialCustomShortcuts ??
          loadAndroidCustomShortcuts(readOption: widget.readOption),
    );
    if (widget.initialOffset != null) {
      _barOffset = widget.initialOffset!;
      _positionInitialized = true;
    }
    if (widget.visible) {
      _schedulePostFrameMeasureAndReport();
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
  void didUpdateWidget(covariant AndroidShortcutFloatingBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialCustomShortcuts != null &&
        widget.initialCustomShortcuts != oldWidget.initialCustomShortcuts) {
      _customShortcuts = List<AndroidCustomShortcut>.from(
        widget.initialCustomShortcuts!,
      );
    }
    if (oldWidget.visible != widget.visible) {
      if (widget.visible) {
        if (_visibilityController.duration == Duration.zero) {
          _visibilityController.value = 1.0;
        } else {
          _visibilityController.forward();
        }
        _schedulePostFrameMeasureAndReport();
      } else {
        _dragPointer = null;
        _dragActive = false;
        _clearBlockedRectIfNeeded();
        if (_visibilityController.duration == Duration.zero) {
          _visibilityController.value = 0.0;
        } else {
          _visibilityController.reverse();
        }
      }
    } else if (widget.visible) {
      _schedulePostFrameMeasureAndReport();
    }
  }

  void _handleVisibilityStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.completed && widget.visible) {
      _schedulePostFrameMeasureAndReport();
    } else if (status == AnimationStatus.dismissed && !widget.visible) {
      _clearBlockedRectIfNeeded();
      setState(() {});
    }
  }

  void _clearBlockedRectIfNeeded() {
    if (_lastReportedRect != null) {
      _lastReportedRect = null;
      widget.onBlockedRectChanged?.call(null);
    }
  }

  @override
  void dispose() {
    _visibilityController.removeStatusListener(_handleVisibilityStatus);
    _visibilityController.dispose();
    _clearBlockedRectIfNeeded();
    super.dispose();
  }

  void _schedulePostFrameMeasureAndReport() {
    if (!widget.visible || _rectReportScheduled) return;
    _rectReportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rectReportScheduled = false;
      if (!mounted || !widget.visible) return;
      final renderObject = _barBoundsKey.currentContext?.findRenderObject();
      if (renderObject is RenderBox && renderObject.hasSize) {
        if (renderObject.size != _measuredBarSize) {
          setState(() {
            _measuredBarSize = renderObject.size;
          });
          _schedulePostFrameMeasureAndReport();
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

  void _sendCombo(
    String keyName, {
    bool ctrl = false,
    bool alt = false,
    bool shift = false,
    bool command = false,
  }) {
    if (widget.readOnly) return;
    widget.modifierController?.clearAll();
    widget.clearUpstreamModifiers?.call();
    sendWrappedKeyCombo(
      _dispatchKey,
      keyName,
      ctrl: ctrl,
      alt: alt,
      shift: shift,
      command: command,
    );
  }

  List<_PresetShortcutSpec> _builtInPresets() {
    final mac = widget.isPeerMacOS;
    final modLabel = mac ? 'Cmd' : 'Ctrl';
    return [
      _PresetShortcutSpec(
        label: 'Esc',
        onTrigger: () => _sendCombo('VK_ESCAPE'),
      ),
      _PresetShortcutSpec(
        label: 'Tab',
        onTrigger: () => _sendCombo('VK_TAB'),
      ),
      _PresetShortcutSpec(
        label: '$modLabel+C',
        onTrigger: () => _sendCombo('VK_C', ctrl: !mac, command: mac),
      ),
      _PresetShortcutSpec(
        label: '$modLabel+V',
        onTrigger: () {
          if (widget.readOnly) return;
          if (widget.onPaste != null) {
            unawaited(widget.onPaste!());
          } else {
            _sendCombo('VK_V', ctrl: !mac, command: mac);
          }
        },
      ),
      _PresetShortcutSpec(
        label: '$modLabel+Z',
        onTrigger: () => _sendCombo('VK_Z', ctrl: !mac, command: mac),
      ),
      _PresetShortcutSpec(
        label: '$modLabel+A',
        onTrigger: () => _sendCombo('VK_A', ctrl: !mac, command: mac),
      ),
      _PresetShortcutSpec(
        label: '$modLabel+S',
        onTrigger: () => _sendCombo('VK_S', ctrl: !mac, command: mac),
      ),
      _PresetShortcutSpec(
        label: mac ? 'Cmd+Tab' : 'Alt+Tab',
        onTrigger: () {
          if (widget.readOnly) return;
          sendAltTab(
            _dispatchKey,
            modifierController: widget.modifierController,
            clearUpstreamModifiers: widget.clearUpstreamModifiers,
            isPeerMacOS: mac,
          );
        },
      ),
      _PresetShortcutSpec(
        label: mac ? 'Cmd+Q' : 'Alt+F4',
        onTrigger: () => mac
            ? _sendCombo('VK_Q', command: true)
            : _sendCombo('VK_F4', alt: true),
      ),
      _PresetShortcutSpec(
        label: mac ? 'F11' : 'Win+D',
        onTrigger: () {
          if (widget.readOnly) return;
          sendWinD(
            _dispatchKey,
            modifierController: widget.modifierController,
            clearUpstreamModifiers: widget.clearUpstreamModifiers,
            isPeerMacOS: mac,
          );
        },
      ),
      _PresetShortcutSpec(
        label: mac ? 'Ctrl+↑' : 'Win+Tab',
        onTrigger: () {
          if (widget.readOnly) return;
          sendWinTab(
            _dispatchKey,
            modifierController: widget.modifierController,
            clearUpstreamModifiers: widget.clearUpstreamModifiers,
            isPeerMacOS: mac,
          );
        },
      ),
      _PresetShortcutSpec(
        label: '^C',
        isDanger: true,
        onTrigger: () {
          if (widget.readOnly) return;
          sendRawCtrlC(
            _dispatchKey,
            modifierController: widget.modifierController,
            clearUpstreamModifiers: widget.clearUpstreamModifiers,
          );
        },
      ),
      _PresetShortcutSpec(
        label: 'Del',
        onTrigger: () => _sendCombo('VK_DELETE'),
      ),
      _PresetShortcutSpec(
        label: '←',
        onTrigger: () => _sendCombo('VK_LEFT'),
      ),
      _PresetShortcutSpec(
        label: '↑',
        onTrigger: () => _sendCombo('VK_UP'),
      ),
      _PresetShortcutSpec(
        label: '↓',
        onTrigger: () => _sendCombo('VK_DOWN'),
      ),
      _PresetShortcutSpec(
        label: '→',
        onTrigger: () => _sendCombo('VK_RIGHT'),
      ),
    ];
  }

  void _updateCustomShortcuts(List<AndroidCustomShortcut> next) {
    setState(() {
      _customShortcuts = List<AndroidCustomShortcut>.from(next);
    });
    widget.onCustomShortcutsChanged?.call(_customShortcuts);
    unawaited(
      saveAndroidCustomShortcuts(
        _customShortcuts,
        writeOption: widget.writeOption,
      ),
    );
    _schedulePostFrameMeasureAndReport();
  }

  Future<void> _openCustomEditor() async {
    await showAndroidCustomShortcutEditor(
      context: context,
      shortcuts: _customShortcuts,
      isPeerMacOS: widget.isPeerMacOS,
      onShortcutsChanged: _updateCustomShortcuts,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible && _visibilityController.isDismissed) {
      return const SizedBox.shrink();
    }
    final safePadding = MediaQuery.paddingOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = Size(
          constraints.hasBoundedWidth
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width,
          constraints.hasBoundedHeight
              ? constraints.maxHeight
              : MediaQuery.sizeOf(context).height,
        );
        const double margin = 8.0;
        final rightAvoidance = _effectiveRightEdgeAvoidance;
        final minX = safePadding.left + margin;
        final minY = safePadding.top + margin;
        final maxAvailableWidth = math.max(
          160.0,
          math.min(
            560.0,
            viewport.width -
                safePadding.left -
                safePadding.right -
                rightAvoidance -
                margin * 2,
          ),
        );
        final effectiveBarWidth =
            math.min(_measuredBarSize.width, maxAvailableWidth);
        final maxX = math.max(
          minX,
          viewport.width -
              safePadding.right -
              rightAvoidance -
              margin -
              effectiveBarWidth,
        );
        final maxY = math.max(
          minY,
          viewport.height -
              safePadding.bottom -
              margin -
              _measuredBarSize.height,
        );

        if (!_positionInitialized &&
            viewport.width > 0 &&
            viewport.height > 0) {
          _barOffset = Offset(minX, minY + 4);
          _positionInitialized = true;
          _lastViewportSize = viewport;
          _lastSafePadding = safePadding;
          _lastRightEdgeAvoidance = rightAvoidance;
          _schedulePostFrameMeasureAndReport();
        } else if (_lastViewportSize != viewport ||
            _lastSafePadding != safePadding ||
            _lastRightEdgeAvoidance != rightAvoidance) {
          _lastViewportSize = viewport;
          _lastSafePadding = safePadding;
          _lastRightEdgeAvoidance = rightAvoidance;
          if (_positionInitialized) {
            _barOffset = Offset(
              _barOffset.dx.clamp(minX, maxX).toDouble(),
              _barOffset.dy.clamp(minY, maxY).toDouble(),
            );
          }
          _schedulePostFrameMeasureAndReport();
        }

        final clampedX = _barOffset.dx.clamp(minX, maxX).toDouble();
        final clampedY = _barOffset.dy.clamp(minY, maxY).toDouble();

        final presets = _builtInPresets();

        final Widget capsuleContent = Container(
          key: _barBoundsKey,
          constraints: BoxConstraints(
            maxWidth: maxAvailableWidth,
            minHeight: 40,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          decoration: BoxDecoration(
            color: _kBarBg,
            borderRadius: BorderRadius.circular(10),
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
              _buildDragHandle(
                minX: minX,
                maxX: maxX,
                minY: minY,
                maxY: maxY,
                clampedX: clampedX,
                clampedY: clampedY,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final custom in _customShortcuts) ...[
                        _ShortcutTile(
                          label: custom.label,
                          enabled: !widget.readOnly,
                          onTap: () => _sendCombo(
                            custom.keyName,
                            ctrl: custom.ctrl,
                            alt: custom.alt,
                            shift: custom.shift,
                            command: custom.win,
                          ),
                          onLongPress: _openCustomEditor,
                        ),
                        const SizedBox(width: 5),
                      ],
                      for (var i = 0; i < presets.length; i++) ...[
                        if (i > 0) const SizedBox(width: 5),
                        _ShortcutTile(
                          label: presets[i].label,
                          isDanger: presets[i].isDanger,
                          enabled: !widget.readOnly,
                          onTap: presets[i].onTrigger,
                          onLongPress: _openCustomEditor,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 5),
              _buildIconAction(
                key: AndroidShortcutFloatingBar.addCustomButtonKey,
                icon: Icons.add_rounded,
                tooltip: '自定义组合键',
                onTap: () {
                  unawaited(DeskLinkHaptics.selection());
                  unawaited(_openCustomEditor());
                },
              ),
              if (widget.onClose != null) ...[
                const SizedBox(width: 4),
                _buildIconAction(
                  key: AndroidShortcutFloatingBar.closeButtonKey,
                  icon: Icons.close_rounded,
                  tooltip: '关闭组合键栏',
                  onTap: () {
                    unawaited(DeskLinkHaptics.light());
                    widget.onClose!();
                  },
                ),
              ],
            ],
          ),
        );

        return KeyedSubtree(
          key: AndroidShortcutFloatingBar.rootKey,
          child: Stack(
            children: [
              Positioned(
                left: clampedX,
                top: clampedY,
                child: IgnorePointer(
                  ignoring: !widget.visible,
                  child: ExcludeSemantics(
                    excluding: !widget.visible,
                    child: FadeTransition(
                      opacity: _visibilityOpacity,
                      child: ScaleTransition(
                        scale: _visibilityScale,
                        alignment: Alignment.center,
                        child: capsuleContent,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _finishDrag({
    required double minX,
    required double maxX,
    required double minY,
    required double maxY,
  }) {
    if (!_dragActive) return;
    final currentX = _barOffset.dx.clamp(minX, maxX).toDouble();
    final currentY = _barOffset.dy.clamp(minY, maxY).toDouble();
    double snappedX = currentX;
    if ((maxX - currentX) <= _kEdgeSnapThreshold) {
      snappedX = maxX;
    } else if ((currentX - minX) <= _kEdgeSnapThreshold) {
      snappedX = minX;
    }
    if (snappedX != _barOffset.dx || currentY != _barOffset.dy) {
      if (snappedX != currentX) {
        unawaited(DeskLinkHaptics.light());
      }
      setState(() {
        _barOffset = Offset(snappedX, currentY);
      });
      _schedulePostFrameMeasureAndReport();
    }
  }

  void _endDrag({
    required double minX,
    required double maxX,
    required double minY,
    required double maxY,
  }) {
    _finishDrag(minX: minX, maxX: maxX, minY: minY, maxY: maxY);
    if (_dragActive) {
      setState(() {
        _dragPointer = null;
        _dragActive = false;
      });
    } else {
      _dragPointer = null;
      _dragActive = false;
    }
  }

  Widget _buildDragHandle({
    required double minX,
    required double maxX,
    required double minY,
    required double maxY,
    required double clampedX,
    required double clampedY,
  }) {
    return Listener(
      key: AndroidShortcutFloatingBar.dragHandleKey,
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) {
        _dragPointer = event.pointer;
        _dragStartGlobal = event.position;
        _dragLastGlobal = event.position;
        _dragActive = false;
      },
      onPointerMove: (event) {
        if (event.pointer != _dragPointer) return;
        if (!_dragActive) {
          final dist = (event.position - _dragStartGlobal).distance;
          if (dist < kAndroidShortcutBarDragSlop) {
            return;
          }
          _dragActive = true;
          _dragLastGlobal = event.position;
          unawaited(DeskLinkHaptics.selection());
          setState(() {});
          return;
        }
        final delta = event.position - _dragLastGlobal;
        _dragLastGlobal = event.position;
        setState(() {
          _barOffset = Offset(
            (clampedX + delta.dx).clamp(minX, maxX).toDouble(),
            (clampedY + delta.dy).clamp(minY, maxY).toDouble(),
          );
        });
        _schedulePostFrameMeasureAndReport();
      },
      onPointerUp: (event) {
        if (event.pointer == _dragPointer) {
          _endDrag(minX: minX, maxX: maxX, minY: minY, maxY: maxY);
        }
      },
      onPointerCancel: (event) {
        if (event.pointer == _dragPointer) {
          _endDrag(minX: minX, maxX: maxX, minY: minY, maxY: maxY);
        }
      },
      child: AnimatedContainer(
        duration: DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.fast),
        curve: DeskLinkMotion.easeOut,
        width: 24,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: _dragActive ? _kTileBg : _kTileBg.withOpacity(0.55),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(
          Icons.drag_indicator_rounded,
          size: 16,
          color: _dragActive ? _kTextPrimary : _kTextSecondary,
        ),
      ),
    );
  }

  Widget _buildIconAction({
    Key? key,
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
  }) {
    return DeskLinkPressScale(
      enabled: onTap != null,
      child: Material(
        key: key,
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          splashColor: _kTilePressedBg.withOpacity(0.45),
          highlightColor: _kTilePressedBg,
          onTap: onTap,
          child: Tooltip(
            message: tooltip,
            child: Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _kTileBg,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Icon(icon, size: 16, color: _kTextPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

class _ShortcutTile extends StatefulWidget {
  final String label;
  final bool isDanger;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _ShortcutTile({
    required this.label,
    this.isDanger = false,
    required this.enabled,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  State<_ShortcutTile> createState() => _ShortcutTileState();
}

class _ShortcutTileState extends State<_ShortcutTile> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final fg = widget.isDanger ? _kDangerText : _kTextPrimary;
    final animDuration =
        DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.fast);
    return Opacity(
      opacity: widget.enabled ? 1.0 : 0.42,
      child: DeskLinkPressScale(
        enabled: widget.enabled,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: widget.enabled
                ? () {
                    unawaited(
                      widget.isDanger
                          ? DeskLinkHaptics.medium()
                          : DeskLinkHaptics.selection(),
                    );
                    widget.onTap();
                  }
                : null,
            onLongPress: () {
              unawaited(DeskLinkHaptics.light());
              widget.onLongPress();
            },
            onHighlightChanged: (active) {
              if (_pressed != active) {
                setState(() => _pressed = active);
              }
            },
            child: AnimatedContainer(
              duration: animDuration,
              curve: DeskLinkMotion.easeOut,
              constraints: const BoxConstraints(minWidth: 34, minHeight: 30),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _pressed ? _kTilePressedBg : _kTileBg,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                widget.label,
                style: TextStyle(
                  color: _pressed ? _kTextPrimary : fg,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens the custom shortcut combination editor dialog.
Future<void> showAndroidCustomShortcutEditor({
  required BuildContext context,
  required List<AndroidCustomShortcut> shortcuts,
  required ValueChanged<List<AndroidCustomShortcut>> onShortcutsChanged,
  bool isPeerMacOS = false,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AndroidCustomShortcutEditorDialog(
      initialShortcuts: shortcuts,
      isPeerMacOS: isPeerMacOS,
      onShortcutsChanged: onShortcutsChanged,
    ),
  );
}

/// Matte borderless dialog for adding and deleting custom shortcut combinations.
class AndroidCustomShortcutEditorDialog extends StatefulWidget {
  static const Key labelFieldKey = ValueKey('custom-shortcut-label-field');
  static const Key keyDropdownKey = ValueKey('custom-shortcut-key-dropdown');
  static const Key addSubmitKey = ValueKey('custom-shortcut-add-submit');

  final List<AndroidCustomShortcut> initialShortcuts;
  final bool isPeerMacOS;
  final ValueChanged<List<AndroidCustomShortcut>> onShortcutsChanged;

  const AndroidCustomShortcutEditorDialog({
    super.key,
    required this.initialShortcuts,
    this.isPeerMacOS = false,
    required this.onShortcutsChanged,
  });

  @override
  State<AndroidCustomShortcutEditorDialog> createState() =>
      _AndroidCustomShortcutEditorDialogState();
}

class _AndroidCustomShortcutEditorDialogState
    extends State<AndroidCustomShortcutEditorDialog> {
  late List<AndroidCustomShortcut> _shortcuts;
  bool _ctrl = true;
  bool _alt = false;
  bool _shift = false;
  bool _win = false;
  String _selectedKeyName = 'VK_P';
  bool _labelEditedManually = false;
  late final TextEditingController _labelController;

  @override
  void initState() {
    super.initState();
    _shortcuts = List<AndroidCustomShortcut>.from(widget.initialShortcuts);
    _labelController = TextEditingController(
      text: _computedAutoLabel(),
    );
  }

  @override
  void dispose() {
    _labelController.dispose();
    super.dispose();
  }

  String _computedAutoLabel() => formatAndroidShortcutComboLabel(
        ctrl: _ctrl,
        alt: _alt,
        shift: _shift,
        win: _win,
        keyName: _selectedKeyName,
        isPeerMacOS: widget.isPeerMacOS,
      );

  void _syncAutoLabelIfNeeded() {
    if (!_labelEditedManually) {
      _labelController.text = _computedAutoLabel();
    }
  }

  void _addShortcut() {
    unawaited(DeskLinkHaptics.light());
    final trimmedLabel = _labelController.text.trim();
    final label = trimmedLabel.isEmpty ? _computedAutoLabel() : trimmedLabel;
    final id =
        'cs_${DateTime.now().microsecondsSinceEpoch}_${_shortcuts.length}';
    final created = AndroidCustomShortcut(
      id: id,
      label: label,
      ctrl: _ctrl,
      alt: _alt,
      shift: _shift,
      win: _win,
      keyName: _selectedKeyName,
    );
    final next = <AndroidCustomShortcut>[..._shortcuts, created];
    setState(() {
      _shortcuts = next;
      _labelEditedManually = false;
      _labelController.text = _computedAutoLabel();
    });
    widget.onShortcutsChanged(next);
  }

  void _deleteShortcut(String id) {
    unawaited(DeskLinkHaptics.medium());
    final next =
        _shortcuts.where((s) => s.id != id).toList(growable: false);
    setState(() {
      _shortcuts = next;
    });
    widget.onShortcutsChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    const borderlessInputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.all(Radius.circular(10)),
      borderSide: BorderSide.none,
    );

    return DeskLinkDialogTransition(
      child: Dialog(
        backgroundColor: _kDialogBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.tune_rounded,
                    color: _kTextPrimary,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '自定义快捷键组合',
                      style: TextStyle(
                        color: _kTextPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () {
                      unawaited(DeskLinkHaptics.selection());
                      Navigator.of(context).pop();
                    },
                    icon: const Icon(
                      Icons.close_rounded,
                      color: _kTextSecondary,
                      size: 18,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Text(
                '修饰键',
                style: TextStyle(
                  color: _kTextSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _buildModToggle(
                    'Ctrl',
                    _ctrl,
                    (v) => setState(() {
                      _ctrl = v;
                      _syncAutoLabelIfNeeded();
                    }),
                  ),
                  _buildModToggle(
                    'Alt',
                    _alt,
                    (v) => setState(() {
                      _alt = v;
                      _syncAutoLabelIfNeeded();
                    }),
                  ),
                  _buildModToggle(
                    'Shift',
                    _shift,
                    (v) => setState(() {
                      _shift = v;
                      _syncAutoLabelIfNeeded();
                    }),
                  ),
                  _buildModToggle(
                    widget.isPeerMacOS ? 'Cmd' : 'Win',
                    _win,
                    (v) => setState(() {
                      _win = v;
                      _syncAutoLabelIfNeeded();
                    }),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    flex: 4,
                    child: DropdownButtonFormField<String>(
                      key: AndroidCustomShortcutEditorDialog.keyDropdownKey,
                      value: _selectedKeyName,
                      isExpanded: true,
                      dropdownColor: _kDialogFieldBg,
                      style:
                          const TextStyle(color: _kTextPrimary, fontSize: 13),
                      decoration: const InputDecoration(
                        labelText: '主键',
                        labelStyle: TextStyle(
                          color: _kTextSecondary,
                          fontSize: 12,
                        ),
                        filled: true,
                        fillColor: _kDialogFieldBg,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        border: borderlessInputBorder,
                        enabledBorder: borderlessInputBorder,
                        focusedBorder: borderlessInputBorder,
                      ),
                      items: [
                        for (final choice in kAndroidShortcutKeyChoices)
                          DropdownMenuItem<String>(
                            value: choice.keyName,
                            child: Text(choice.label),
                          ),
                      ],
                      onChanged: (val) {
                        if (val == null) return;
                        setState(() {
                          _selectedKeyName = val;
                          _syncAutoLabelIfNeeded();
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 5,
                    child: TextField(
                      key: AndroidCustomShortcutEditorDialog.labelFieldKey,
                      controller: _labelController,
                      style:
                          const TextStyle(color: _kTextPrimary, fontSize: 13),
                      onChanged: (_) => _labelEditedManually = true,
                      decoration: const InputDecoration(
                        labelText: '按钮标签',
                        hintText: '如 Ctrl+Shift+P',
                        labelStyle: TextStyle(
                          color: _kTextSecondary,
                          fontSize: 12,
                        ),
                        hintStyle: TextStyle(
                          color: Color(0xFF7C808B),
                          fontSize: 12,
                        ),
                        filled: true,
                        fillColor: _kDialogFieldBg,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        border: borderlessInputBorder,
                        enabledBorder: borderlessInputBorder,
                        focusedBorder: borderlessInputBorder,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                key: AndroidCustomShortcutEditorDialog.addSubmitKey,
                onPressed: _addShortcut,
                icon: const Icon(Icons.add_rounded, size: 17),
                label: const Text('添加到快捷栏'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _kAccentBlue,
                  foregroundColor: _kTextPrimary,
                  elevation: 0,
                  minimumSize: const Size(44, 40),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              if (_shortcuts.isNotEmpty) ...[
                const SizedBox(height: 14),
                const Text(
                  '已添加的自定义组合',
                  style: TextStyle(
                    color: _kTextSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 6),
                for (final item in _shortcuts)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: _kDialogCardBg,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.label,
                                style: const TextStyle(
                                  color: _kTextPrimary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                formatAndroidShortcutComboLabel(
                                  ctrl: item.ctrl,
                                  alt: item.alt,
                                  shift: item.shift,
                                  win: item.win,
                                  keyName: item.keyName,
                                  isPeerMacOS: widget.isPeerMacOS,
                                ),
                                style: const TextStyle(
                                  color: _kTextSecondary,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          key: ValueKey('custom-shortcut-delete-${item.id}'),
                          onPressed: () => _deleteShortcut(item.id),
                          icon: const Icon(
                            Icons.delete_outline_rounded,
                            color: Color(0xFFF87171),
                            size: 18,
                          ),
                          tooltip: '删除',
                          constraints: const BoxConstraints(
                            minWidth: 36,
                            minHeight: 36,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
      ),
    );
  }

  Widget _buildModToggle(
    String label,
    bool selected,
    ValueChanged<bool> onChanged,
  ) {
    return GestureDetector(
      onTap: () {
        unawaited(DeskLinkHaptics.selection());
        onChanged(!selected);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? _kAccentBlue : _kDialogFieldBg,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? _kTextPrimary : const Color(0xFFF3F4F6),
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
