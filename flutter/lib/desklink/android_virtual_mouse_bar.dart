import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/desklink/desklink_motion.dart';
import 'package:flutter_hbb/models/input_model.dart';

const double kAndroidVirtualMouseBarDragSlop = 10.0;
const double kAndroidVirtualMouseBarScrollPixelsPerNotch = 16.0;
const double _kBarMargin = 8.0;
const double _kBarWidth = 72.0;
const double _kBarHeight = 112.0;

const Color _kMouseBodyBg = Color(0xD42A2C33);
const Color _kMouseButtonBg = Color(0xFF34373F);
const Color _kGrooveDark = Color(0xFF1A1C20);
const Color _kWheelThumb = Color(0xFF4A4E59);
const Color _kAccentBlue = Color(0xFF3B82F6);
const Color _kAccentBlueSoft = Color(0xAA3B82F6);
const Color _kInkSecondary = Color(0xFFB0B4BE);

typedef AndroidMouseEventCallback = void Function(
  String type,
  MouseButtons button,
);

/// Minimalist translucent vertical mouse silhouette for Android Mouse mode.
///
/// Provides independent multi-touch left press-and-hold (allowing the other
/// hand to drag on the canvas), double-tap or icon toggle for left-drag lock,
/// right click, and a center scroll wheel strip with tap-for-middle-click.
class AndroidVirtualMouseBar extends StatefulWidget {
  static const Key barKey = ValueKey('android-virtual-mouse-bar');
  static const Key dragHandleKey = ValueKey('android-virtual-mouse-bar-handle');
  static const Key leftButtonKey = ValueKey('android-virtual-mouse-left');
  static const Key dragLockButtonKey =
      ValueKey('android-virtual-mouse-drag-lock');
  static const Key middleButtonKey = ValueKey('android-virtual-mouse-middle');
  static const Key rightButtonKey = ValueKey('android-virtual-mouse-right');
  static const Key scrollStripKey =
      ValueKey('android-virtual-mouse-scroll-strip');

  final AndroidMouseEventCallback onSendMouse;
  final ValueChanged<int> onScroll;
  final ValueChanged<bool>? onLeftHoldChanged;
  final ValueChanged<bool>? onDragLockChanged;
  final ValueChanged<Rect?>? onBlockedRectChanged;
  final VoidCallback? onHapticTick;
  final bool invertScroll;
  final double wheelSensitivity;
  final bool readOnly;
  final bool visible;
  final Offset? initialPosition;
  final double rightEdgeAvoidance;

  const AndroidVirtualMouseBar({
    super.key,
    required this.onSendMouse,
    required this.onScroll,
    this.onLeftHoldChanged,
    this.onDragLockChanged,
    this.onBlockedRectChanged,
    this.onHapticTick,
    this.invertScroll = false,
    this.wheelSensitivity = 1.0,
    this.readOnly = false,
    this.visible = true,
    this.initialPosition,
    this.rightEdgeAvoidance = 0.0,
  });

  @override
  State<AndroidVirtualMouseBar> createState() => _AndroidVirtualMouseBarState();
}

class _AndroidVirtualMouseBarState extends State<AndroidVirtualMouseBar>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const double _kMiddleTapMaxMove = 6.0;
  static const Duration _kMiddleTapTimeout = Duration(milliseconds: 250);
  static const Duration _kDoubleTapWindow = Duration(milliseconds: 300);
  static const double _kDoubleTapSlop = 28.0;

  final GlobalKey _barBoundsKey = GlobalKey();
  late final AnimationController _visibilityController;
  late final Animation<double> _visibilityOpacity;
  late final Animation<double> _visibilityScale;
  bool _visibilityInitialized = false;

  bool _initialized = false;
  Offset _position = Offset.zero;
  Size? _lastViewportSize;
  EdgeInsets? _lastSafePadding;
  double _lastRightEdgeAvoidance = 0.0;

  int? _dragPointerId;
  Offset? _dragDownGlobalPos;
  bool _isDraggingBar = false;

  int? _leftPointerId;
  Offset? _leftDownGlobalPos;
  bool _leftMovedTooFarForTap = false;
  bool _leftWasDragLockRelease = false;
  bool _leftTapDurationExpired = false;
  Timer? _leftTapDurationTimer;
  bool _awaitingLeftDoubleTap = false;
  Offset? _lastLeftTapUpPos;
  Timer? _leftDoubleTapTimer;
  bool _leftDoubleTapEngagingLock = false;

  int? _dragLockPointerId;
  bool _dragLocked = false;
  int? _middlePointerId;
  int? _rightPointerId;

  int? _scrollPointerId;
  Offset? _scrollDownGlobalPos;
  Offset? _lastScrollGlobalPos;
  bool _scrollMovedBeyondTap = false;
  bool _scrollTapExpired = false;
  Timer? _scrollTapTimer;
  double _scrollRemainder = 0.0;
  double _thumbOffsetY = 0.0;
  bool _blockedRectSyncScheduled = false;
  Rect? _lastReportedRect;

  bool get _isLeftHeld => _leftPointerId != null || _dragLocked;

  double get _effectiveRightEdgeAvoidance =>
      (widget.rightEdgeAvoidance.isFinite && widget.rightEdgeAvoidance > 0.0)
          ? widget.rightEdgeAvoidance
          : 0.0;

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
    _visibilityScale = Tween<double>(begin: 0.92, end: 1.0).animate(
      CurvedAnimation(
        parent: _visibilityController,
        curve: DeskLinkMotion.easeOut,
        reverseCurve: DeskLinkMotion.easeIn,
      ),
    );
    _visibilityController.addStatusListener(_handleVisibilityStatus);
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
      final hadActiveState = _leftPointerId != null ||
          _dragLocked ||
          _dragLockPointerId != null ||
          _middlePointerId != null ||
          _rightPointerId != null ||
          _scrollPointerId != null ||
          _dragPointerId != null ||
          _awaitingLeftDoubleTap;
      _releaseActiveInteractions(notifyDragLockReset: true);
      if (hadActiveState && mounted) {
        setState(() {});
      }
    }
  }

  @override
  void didUpdateWidget(covariant AndroidVirtualMouseBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.readOnly && widget.readOnly) {
      _releaseActiveInteractions(notifyDragLockReset: true);
    }
    if (oldWidget.visible != widget.visible) {
      if (widget.visible) {
        if (_visibilityController.duration == Duration.zero) {
          _visibilityController.value = 1.0;
        } else {
          _visibilityController.forward();
        }
        _scheduleBlockedRectSync();
      } else {
        _releaseActiveInteractions(notifyDragLockReset: true);
        _clearBlockedRectIfNeeded();
        if (_visibilityController.duration == Duration.zero) {
          _visibilityController.value = 0.0;
        } else {
          _visibilityController.reverse();
        }
      }
    } else if (oldWidget.rightEdgeAvoidance != widget.rightEdgeAvoidance &&
        widget.visible) {
      _scheduleBlockedRectSync();
    }
  }

  void _handleVisibilityStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.completed && widget.visible) {
      _scheduleBlockedRectSync();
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

  void _releaseActiveInteractions({required bool notifyDragLockReset}) {
    _leftTapDurationTimer?.cancel();
    _leftTapDurationTimer = null;
    _leftDoubleTapTimer?.cancel();
    _leftDoubleTapTimer = null;
    _scrollTapTimer?.cancel();
    _scrollTapTimer = null;
    _awaitingLeftDoubleTap = false;
    _lastLeftTapUpPos = null;

    final hadDragLock = _dragLocked;
    final hadLeftHold = _leftPointerId != null || _dragLocked;
    _leftPointerId = null;
    _leftDownGlobalPos = null;
    _leftMovedTooFarForTap = false;
    _leftWasDragLockRelease = false;
    _leftDoubleTapEngagingLock = false;
    _dragLocked = false;
    _dragLockPointerId = null;
    if (hadLeftHold) {
      widget.onSendMouse('up', MouseButtons.left);
      widget.onLeftHoldChanged?.call(false);
    }
    if (notifyDragLockReset && hadDragLock) {
      widget.onDragLockChanged?.call(false);
    }
    if (_middlePointerId != null) {
      _middlePointerId = null;
      widget.onSendMouse('up', MouseButtons.wheel);
    }
    if (_rightPointerId != null) {
      _rightPointerId = null;
      widget.onSendMouse('up', MouseButtons.right);
    }
    _scrollPointerId = null;
    _scrollDownGlobalPos = null;
    _lastScrollGlobalPos = null;
    _scrollMovedBeyondTap = false;
    _scrollRemainder = 0.0;
    _thumbOffsetY = 0.0;
    _dragPointerId = null;
    _dragDownGlobalPos = null;
    _isDraggingBar = false;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _visibilityController.removeStatusListener(_handleVisibilityStatus);
    _visibilityController.dispose();
    _releaseActiveInteractions(notifyDragLockReset: false);
    _clearBlockedRectIfNeeded();
    super.dispose();
  }

  void _scheduleBlockedRectSync() {
    if (!widget.visible ||
        widget.onBlockedRectChanged == null ||
        _blockedRectSyncScheduled) {
      return;
    }
    _blockedRectSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _blockedRectSyncScheduled = false;
      if (!mounted || !widget.visible) return;
      final box =
          _barBoundsKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize || !box.attached) return;
      final ancestor = context.findRenderObject() as RenderBox?;
      final topLeft = (ancestor != null && ancestor.attached)
          ? box.localToGlobal(Offset.zero, ancestor: ancestor)
          : box.localToGlobal(Offset.zero);
      final rect = topLeft & box.size;
      if (rect != _lastReportedRect) {
        _lastReportedRect = rect;
        widget.onBlockedRectChanged?.call(rect);
      }
    });
  }

  Offset _clampBarPos(
    Offset raw,
    Size viewportSize,
    EdgeInsets safePadding,
    Size barSize,
  ) {
    final minX = safePadding.left + _kBarMargin;
    final minY = safePadding.top + _kBarMargin;
    final maxX = math.max(
      minX,
      viewportSize.width -
          safePadding.right -
          _effectiveRightEdgeAvoidance -
          _kBarMargin -
          barSize.width,
    );
    final maxY = math.max(
      minY,
      viewportSize.height - safePadding.bottom - _kBarMargin - barSize.height,
    );
    return Offset(
      raw.dx.clamp(minX, maxX).toDouble(),
      raw.dy.clamp(minY, maxY).toDouble(),
    );
  }

  void _notifyLeftHoldState(bool previousHeld) {
    final nowHeld = _isLeftHeld;
    if (nowHeld != previousHeld) {
      widget.onLeftHoldChanged?.call(nowHeld);
    }
  }

  void _emitScrollHapticTick() {
    if (widget.onHapticTick != null) {
      widget.onHapticTick!();
    } else {
      unawaited(DeskLinkHaptics.selection());
    }
  }

  void _emitLightHaptic() {
    if (widget.onHapticTick != null) {
      widget.onHapticTick!();
    } else {
      unawaited(DeskLinkHaptics.light());
    }
  }

  void _emitMediumHaptic() {
    if (widget.onHapticTick != null) {
      widget.onHapticTick!();
    } else {
      unawaited(DeskLinkHaptics.medium());
    }
  }

  void _clearLeftDoubleTapWindow() {
    _leftDoubleTapTimer?.cancel();
    _leftDoubleTapTimer = null;
    _awaitingLeftDoubleTap = false;
    _lastLeftTapUpPos = null;
  }

  void _onLeftPointerDown(PointerDownEvent event) {
    if (widget.readOnly) return;
    if (_leftPointerId != null) return;
    final prevHeld = _isLeftHeld;

    final isSecondTap = _awaitingLeftDoubleTap &&
        !_dragLocked &&
        _lastLeftTapUpPos != null &&
        (event.position - _lastLeftTapUpPos!).distance <= _kDoubleTapSlop;
    if (isSecondTap) {
      _clearLeftDoubleTapWindow();
    } else {
      _clearLeftDoubleTapWindow();
    }

    _leftTapDurationTimer?.cancel();
    _leftTapDurationExpired = false;
    _leftTapDurationTimer = Timer(_kMiddleTapTimeout, () {
      _leftTapDurationExpired = true;
    });

    setState(() {
      _leftPointerId = event.pointer;
      _leftDownGlobalPos = event.position;
      _leftMovedTooFarForTap = false;
      _leftWasDragLockRelease = _dragLocked;
      _leftDoubleTapEngagingLock = isSecondTap;
    });
    if (_dragLocked) {
      unawaited(DeskLinkHaptics.selection());
      return;
    }
    unawaited(DeskLinkHaptics.selection());
    widget.onSendMouse('down', MouseButtons.left);
    _notifyLeftHoldState(prevHeld);
  }

  void _onLeftPointerMove(PointerMoveEvent event) {
    if (_leftPointerId != event.pointer || _leftDownGlobalPos == null) return;
    if (!_leftMovedTooFarForTap &&
        (event.position - _leftDownGlobalPos!).distance >=
            kAndroidVirtualMouseBarDragSlop) {
      _leftMovedTooFarForTap = true;
    }
  }

  void _onLeftPointerEnd(PointerEvent event, {required bool canceled}) {
    if (_leftPointerId != event.pointer) return;
    _leftTapDurationTimer?.cancel();
    _leftTapDurationTimer = null;

    final prevHeld = _isLeftHeld;
    final releaseDragLock = _leftWasDragLockRelease;
    final isQuickTap =
        !canceled && !_leftTapDurationExpired && !_leftMovedTooFarForTap;
    final engageDragLock = _leftDoubleTapEngagingLock && isQuickTap;

    setState(() {
      _leftPointerId = null;
      _leftDownGlobalPos = null;
      _leftMovedTooFarForTap = false;
      _leftWasDragLockRelease = false;
      _leftDoubleTapEngagingLock = false;
      if (releaseDragLock) {
        _dragLocked = false;
      } else if (engageDragLock) {
        _dragLocked = true;
      }
    });

    if (engageDragLock) {
      _clearLeftDoubleTapWindow();
      _emitMediumHaptic();
      widget.onDragLockChanged?.call(true);
      _notifyLeftHoldState(prevHeld);
      return;
    }

    widget.onSendMouse('up', MouseButtons.left);
    if (releaseDragLock) {
      _clearLeftDoubleTapWindow();
      _emitLightHaptic();
      widget.onDragLockChanged?.call(false);
    } else if (isQuickTap) {
      _awaitingLeftDoubleTap = true;
      _lastLeftTapUpPos = event.position;
      _leftDoubleTapTimer?.cancel();
      _leftDoubleTapTimer = Timer(_kDoubleTapWindow, () {
        _awaitingLeftDoubleTap = false;
        _lastLeftTapUpPos = null;
      });
    }
    _notifyLeftHoldState(prevHeld);
  }

  void _onDragLockPointerDown(PointerDownEvent event) {
    if (widget.readOnly) return;
    if (_dragLockPointerId != null) return;
    setState(() => _dragLockPointerId = event.pointer);
  }

  void _onDragLockPointerUp(PointerUpEvent event) {
    if (widget.readOnly) {
      if (_dragLockPointerId == event.pointer) {
        setState(() => _dragLockPointerId = null);
      }
      return;
    }
    if (_dragLockPointerId != event.pointer) return;
    _clearLeftDoubleTapWindow();
    final prevHeld = _isLeftHeld;
    final nextLocked = !_dragLocked;
    setState(() {
      _dragLockPointerId = null;
      _dragLocked = nextLocked;
    });
    if (nextLocked) {
      if (_leftPointerId == null) {
        widget.onSendMouse('down', MouseButtons.left);
      }
    } else {
      if (_leftPointerId == null) {
        widget.onSendMouse('up', MouseButtons.left);
      }
    }
    _emitMediumHaptic();
    widget.onDragLockChanged?.call(nextLocked);
    _notifyLeftHoldState(prevHeld);
  }

  void _onDragLockPointerCancel(PointerCancelEvent event) {
    if (_dragLockPointerId != event.pointer) return;
    setState(() => _dragLockPointerId = null);
  }

  void _onRightPointerDown(PointerDownEvent event) {
    if (widget.readOnly) return;
    if (_rightPointerId != null) return;
    unawaited(DeskLinkHaptics.selection());
    setState(() => _rightPointerId = event.pointer);
    widget.onSendMouse('down', MouseButtons.right);
  }

  void _onRightPointerEnd(int pointer) {
    if (_rightPointerId != pointer) return;
    setState(() => _rightPointerId = null);
    widget.onSendMouse('up', MouseButtons.right);
  }

  void _onScrollPointerDown(PointerDownEvent event) {
    if (widget.readOnly) return;
    if (_scrollPointerId != null) return;
    _scrollTapTimer?.cancel();
    _scrollTapExpired = false;
    _scrollTapTimer = Timer(_kMiddleTapTimeout, () {
      _scrollTapExpired = true;
    });
    setState(() {
      _scrollPointerId = event.pointer;
      _scrollDownGlobalPos = event.position;
      _lastScrollGlobalPos = event.position;
      _scrollMovedBeyondTap = false;
      _scrollRemainder = 0.0;
    });
  }

  void _onScrollPointerMove(PointerMoveEvent event) {
    if (widget.readOnly) return;
    if (_scrollPointerId != event.pointer || _lastScrollGlobalPos == null) {
      return;
    }
    if (!_scrollMovedBeyondTap &&
        _scrollDownGlobalPos != null &&
        (event.position - _scrollDownGlobalPos!).distance >=
            _kMiddleTapMaxMove) {
      _scrollMovedBeyondTap = true;
    }

    final deltaY = event.position.dy - _lastScrollGlobalPos!.dy;
    _lastScrollGlobalPos = event.position;
    if (!deltaY.isFinite || deltaY == 0.0) return;

    setState(() {
      _thumbOffsetY = (_thumbOffsetY + deltaY * 0.35).clamp(-6.0, 6.0);
    });

    final sensitivity = widget.wheelSensitivity.isFinite
        ? widget.wheelSensitivity.clamp(0.5, 2.5)
        : 1.0;
    final signedDy = widget.invertScroll ? -deltaY : deltaY;
    _scrollRemainder +=
        (signedDy * sensitivity) / kAndroidVirtualMouseBarScrollPixelsPerNotch;
    final step = _scrollRemainder.truncate();
    if (step != 0) {
      _scrollRemainder -= step;
      widget.onScroll(step);
      final ticks = math.min(step.abs(), 4);
      for (var i = 0; i < ticks; i++) {
        _emitScrollHapticTick();
      }
    }
  }

  void _onScrollPointerEnd(int pointer, {required bool canceled}) {
    if (_scrollPointerId != pointer) return;
    _scrollTapTimer?.cancel();
    _scrollTapTimer = null;

    final triggerMiddleClick = !canceled &&
        !widget.readOnly &&
        !_scrollMovedBeyondTap &&
        !_scrollTapExpired;

    setState(() {
      _scrollPointerId = null;
      _scrollDownGlobalPos = null;
      _lastScrollGlobalPos = null;
      _scrollMovedBeyondTap = false;
      _scrollRemainder = 0.0;
      _thumbOffsetY = 0.0;
    });

    if (triggerMiddleClick) {
      widget.onSendMouse('down', MouseButtons.wheel);
      widget.onSendMouse('up', MouseButtons.wheel);
      _emitLightHaptic();
    }
  }

  void _onHandlePointerDown(PointerDownEvent event) {
    if (_dragPointerId != null) return;
    setState(() {
      _dragPointerId = event.pointer;
      _dragDownGlobalPos = event.position;
      _isDraggingBar = false;
    });
  }

  void _onHandlePointerMove(
    PointerMoveEvent event,
    Size viewportSize,
    EdgeInsets safePadding,
    Size barSize,
  ) {
    if (_dragPointerId != event.pointer || _dragDownGlobalPos == null) return;
    if (!_isDraggingBar) {
      final dist = (event.position - _dragDownGlobalPos!).distance;
      if (dist < kAndroidVirtualMouseBarDragSlop) {
        return;
      }
      _isDraggingBar = true;
      unawaited(DeskLinkHaptics.selection());
    }
    setState(() {
      _position = _clampBarPos(
        _position + event.delta,
        viewportSize,
        safePadding,
        barSize,
      );
    });
    _scheduleBlockedRectSync();
  }

  void _onHandlePointerEnd(int pointer) {
    if (_dragPointerId != pointer) return;
    setState(() {
      _dragPointerId = null;
      _dragDownGlobalPos = null;
      _isDraggingBar = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible && _visibilityController.isDismissed) {
      return const SizedBox.shrink();
    }
    final safePadding = MediaQuery.paddingOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportSize = Size(
          constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width,
          constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : MediaQuery.sizeOf(context).height,
        );
        const barSize = Size(_kBarWidth, _kBarHeight);
        final rightAvoidance = _effectiveRightEdgeAvoidance;
        if (!_initialized) {
          _initialized = true;
          final raw = widget.initialPosition ??
              Offset(
                safePadding.left + 12.0,
                math.max(
                  safePadding.top + 12.0,
                  (viewportSize.height - barSize.height) * 0.56,
                ),
              );
          _position = _clampBarPos(
            raw,
            viewportSize,
            safePadding,
            barSize,
          );
          _lastViewportSize = viewportSize;
          _lastSafePadding = safePadding;
          _lastRightEdgeAvoidance = rightAvoidance;
          _scheduleBlockedRectSync();
        } else if (_lastViewportSize != viewportSize ||
            _lastSafePadding != safePadding ||
            _lastRightEdgeAvoidance != rightAvoidance) {
          _lastViewportSize = viewportSize;
          _lastSafePadding = safePadding;
          _lastRightEdgeAvoidance = rightAvoidance;
          _position = _clampBarPos(
            _position,
            viewportSize,
            safePadding,
            barSize,
          );
          _scheduleBlockedRectSync();
        }

        final clampedPos = _clampBarPos(
          _position,
          viewportSize,
          safePadding,
          barSize,
        );

        const mouseRadius = BorderRadius.vertical(
          top: Radius.circular(30.0),
          bottom: Radius.circular(34.0),
        );

        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned(
              left: clampedPos.dx,
              top: clampedPos.dy,
              child: IgnorePointer(
                ignoring: !widget.visible,
                child: ExcludeSemantics(
                  excluding: !widget.visible,
                  child: FadeTransition(
                    opacity: _visibilityOpacity,
                    child: ScaleTransition(
                      scale: _visibilityScale,
                      child: ClipRRect(
                        key: AndroidVirtualMouseBar.barKey,
                        borderRadius: mouseRadius,
                        child: Container(
                          key: _barBoundsKey,
                          width: _kBarWidth,
                          height: _kBarHeight,
                          decoration: const BoxDecoration(
                            color: _kMouseBodyBg,
                            borderRadius: mouseRadius,
                            boxShadow: [
                              BoxShadow(
                                color: Color(0x4D000000),
                                blurRadius: 10.0,
                                offset: Offset(0, 3),
                              ),
                            ],
                          ),
                          child: Stack(
                            children: [
                              Column(
                                children: [
                                  SizedBox(
                                    height: 52.0,
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: _buildMouseEar(
                                            buttonKey: AndroidVirtualMouseBar
                                                .leftButtonKey,
                                            pressed: _leftPointerId != null,
                                            locked: _dragLocked,
                                            onPointerDown: _onLeftPointerDown,
                                            onPointerMove: _onLeftPointerMove,
                                            onPointerUp: (e) =>
                                                _onLeftPointerEnd(
                                              e,
                                              canceled: false,
                                            ),
                                            onPointerCancel: (e) =>
                                                _onLeftPointerEnd(
                                              e,
                                              canceled: true,
                                            ),
                                          ),
                                        ),
                                        Container(
                                          width: 1.5,
                                          height: double.infinity,
                                          color: _kGrooveDark,
                                        ),
                                        Expanded(
                                          child: _buildMouseEar(
                                            buttonKey: AndroidVirtualMouseBar
                                                .rightButtonKey,
                                            pressed: _rightPointerId != null,
                                            locked: false,
                                            onPointerDown: _onRightPointerDown,
                                            onPointerMove: null,
                                            onPointerUp: (e) =>
                                                _onRightPointerEnd(e.pointer),
                                            onPointerCancel: (e) =>
                                                _onRightPointerEnd(e.pointer),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Container(
                                    height: 1.5,
                                    width: double.infinity,
                                    color: _kGrooveDark,
                                  ),
                                  Expanded(
                                    child: Column(
                                      children: [
                                        const SizedBox(height: 4.0),
                                        _buildDragLockToggle(),
                                        Expanded(
                                          child: Listener(
                                            key: AndroidVirtualMouseBar
                                                .dragHandleKey,
                                            behavior: HitTestBehavior.opaque,
                                            onPointerDown: _onHandlePointerDown,
                                            onPointerMove: (e) =>
                                                _onHandlePointerMove(
                                              e,
                                              viewportSize,
                                              safePadding,
                                              barSize,
                                            ),
                                            onPointerUp: (e) =>
                                                _onHandlePointerEnd(e.pointer),
                                            onPointerCancel: (e) =>
                                                _onHandlePointerEnd(e.pointer),
                                            child: Center(
                                              child: AnimatedContainer(
                                                duration: DeskLinkMotion
                                                    .effectiveDuration(
                                                  context,
                                                  DeskLinkMotion.fast,
                                                ),
                                                curve: DeskLinkMotion.easeOut,
                                                width: _isDraggingBar
                                                    ? 22.0
                                                    : 18.0,
                                                height: 3.0,
                                                decoration: BoxDecoration(
                                                  color: _isDraggingBar
                                                      ? Colors.white
                                                          .withOpacity(0.85)
                                                      : _kInkSecondary
                                                          .withOpacity(0.5),
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          1.5),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              Positioned(
                                top: 10.0,
                                left: (_kBarWidth - 20.0) / 2,
                                child: _buildScrollStrip(),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildMouseEar({
    required Key buttonKey,
    required bool pressed,
    required bool locked,
    required void Function(PointerDownEvent) onPointerDown,
    required void Function(PointerMoveEvent)? onPointerMove,
    required void Function(PointerUpEvent) onPointerUp,
    required void Function(PointerCancelEvent) onPointerCancel,
  }) {
    final bg = pressed
        ? _kAccentBlue
        : (locked ? _kAccentBlueSoft : _kMouseButtonBg);
    final animDuration =
        DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.fast);
    return Opacity(
      opacity: widget.readOnly ? 0.42 : 1.0,
      child: Listener(
        key: buttonKey,
        behavior: HitTestBehavior.opaque,
        onPointerDown: widget.readOnly ? null : onPointerDown,
        onPointerMove: widget.readOnly ? null : onPointerMove,
        onPointerUp: onPointerUp,
        onPointerCancel: onPointerCancel,
        child: AnimatedContainer(
          duration: animDuration,
          curve: DeskLinkMotion.easeOut,
          color: bg,
          child: const SizedBox.expand(),
        ),
      ),
    );
  }

  Widget _buildScrollStrip() {
    final scrolling = _scrollPointerId != null;
    return Opacity(
      opacity: widget.readOnly ? 0.42 : 1.0,
      child: Listener(
        key: AndroidVirtualMouseBar.scrollStripKey,
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onScrollPointerDown,
        onPointerMove: _onScrollPointerMove,
        onPointerUp: (e) => _onScrollPointerEnd(e.pointer, canceled: false),
        onPointerCancel: (e) => _onScrollPointerEnd(e.pointer, canceled: true),
        child: Container(
          key: AndroidVirtualMouseBar.middleButtonKey,
          width: 20.0,
          height: 36.0,
          decoration: BoxDecoration(
            color: _kGrooveDark,
            borderRadius: BorderRadius.circular(10.0),
          ),
          alignment: Alignment.center,
          child: Transform.translate(
            offset: Offset(0, _thumbOffsetY),
            child: Container(
              width: 12.0,
              height: 22.0,
              decoration: BoxDecoration(
                color: scrolling ? _kAccentBlue : _kWheelThumb,
                borderRadius: BorderRadius.circular(6.0),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < 3; i++) ...[
                    if (i > 0) const SizedBox(height: 2.5),
                    Container(
                      width: 6.0,
                      height: 1.5,
                      decoration: BoxDecoration(
                        color: scrolling
                            ? Colors.white
                            : _kInkSecondary.withOpacity(0.75),
                        borderRadius: BorderRadius.circular(1.0),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDragLockToggle() {
    final pressed = _dragLockPointerId != null;
    final animDuration =
        DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.fast);
    return Opacity(
      opacity: widget.readOnly ? 0.42 : 1.0,
      child: Listener(
        key: AndroidVirtualMouseBar.dragLockButtonKey,
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onDragLockPointerDown,
        onPointerUp: _onDragLockPointerUp,
        onPointerCancel: _onDragLockPointerCancel,
        child: AnimatedScale(
          scale: pressed ? 0.92 : 1.0,
          duration: animDuration,
          curve: DeskLinkMotion.easeOut,
          child: AnimatedContainer(
            duration: animDuration,
            curve: DeskLinkMotion.easeOut,
            width: 32.0,
            height: 20.0,
            decoration: BoxDecoration(
              color: pressed
                  ? _kAccentBlue.withOpacity(0.36)
                  : (_dragLocked
                      ? _kAccentBlue.withOpacity(0.24)
                      : Colors.transparent),
              borderRadius: BorderRadius.circular(8.0),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _dragLocked ? Icons.lock_rounded : Icons.lock_open_rounded,
                  size: 12.0,
                  color:
                      (_dragLocked || pressed) ? _kAccentBlue : _kInkSecondary,
                ),
                if (_dragLocked) ...[
                  const SizedBox(width: 2.0),
                  Container(
                    width: 4.0,
                    height: 4.0,
                    decoration: const BoxDecoration(
                      color: _kAccentBlue,
                      shape: BoxShape.circle,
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
}
