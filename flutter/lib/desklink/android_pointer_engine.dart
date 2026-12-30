import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/android_touch_viewport.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';

/// Gesture states for [AndroidPointerEngineController].
enum AndroidPointerGestureState {
  idle,
  singleDown,
  singleMove,
  longPressDrag,
  touchRightClickFired,
  multiPending,
  twoFingerPinchPan,
  twoFingerScroll,
  drained,
}

/// Reactive configuration passed to [AndroidPointerEngine] on every build.
class AndroidPointerEngineConfig {
  final bool touchMode;
  final bool viewOnly;
  final bool canvasLocked;
  final bool relativeMouseMode;
  final bool isPeerAndroid;
  final bool isOriginalViewStyle;
  final double pointerSensitivity;
  final bool enablePointerAcceleration;
  final double wheelSensitivity;
  final bool touchSingleFingerPanOnly;
  final bool touchTwoFingerPanOnly;

  const AndroidPointerEngineConfig({
    this.touchMode = false,
    this.viewOnly = false,
    this.canvasLocked = false,
    this.relativeMouseMode = false,
    this.isPeerAndroid = false,
    this.isOriginalViewStyle = false,
    this.pointerSensitivity = 1.0,
    this.enablePointerAcceleration = true,
    this.wheelSensitivity = 1.0,
    this.touchSingleFingerPanOnly = false,
    this.touchTwoFingerPanOnly = false,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AndroidPointerEngineConfig &&
          other.touchMode == touchMode &&
          other.viewOnly == viewOnly &&
          other.canvasLocked == canvasLocked &&
          other.relativeMouseMode == relativeMouseMode &&
          other.isPeerAndroid == isPeerAndroid &&
          other.isOriginalViewStyle == isOriginalViewStyle &&
          other.pointerSensitivity == pointerSensitivity &&
          other.enablePointerAcceleration == enablePointerAcceleration &&
          other.wheelSensitivity == wheelSensitivity &&
          other.touchSingleFingerPanOnly == touchSingleFingerPanOnly &&
          other.touchTwoFingerPanOnly == touchTwoFingerPanOnly;

  @override
  int get hashCode => Object.hash(
        touchMode,
        viewOnly,
        canvasLocked,
        relativeMouseMode,
        isPeerAndroid,
        isOriginalViewStyle,
        pointerSensitivity,
        enablePointerAcceleration,
        wheelSensitivity,
        touchSingleFingerPanOnly,
        touchTwoFingerPanOnly,
      );
}

class _ActivePointer {
  final int pointer;
  final Offset downPos;
  final Duration downTimeStamp;
  Offset currentPos;
  Duration currentTimeStamp;
  double maxTravelFromDown = 0.0;

  _ActivePointer({
    required this.pointer,
    required this.downPos,
    required this.downTimeStamp,
  })  : currentPos = downPos,
        currentTimeStamp = downTimeStamp;

  void update(Offset pos, Duration timeStamp) {
    currentPos = pos;
    currentTimeStamp = timeStamp;
    final dist = (pos - downPos).distance;
    if (dist > maxTravelFromDown) {
      maxTravelFromDown = dist;
    }
  }
}

/// Pure testable state machine driving [AndroidPointerEngine].
class AndroidPointerEngineController {
  static const double kSingleTapSlopDp = 10.0;
  static const double kSingleMoveSlopDp = kAndroidTrackpadTouchSlop; // 8.0
  static const Duration kSingleTapMaxDuration = Duration(milliseconds: 250);
  static const Duration kMouseLongPressDuration = Duration(milliseconds: 250);
  static const Duration kTouchLongPressDuration = Duration(milliseconds: 400);
  static const Duration kTwoFingerTapMaxDuration = Duration(milliseconds: 280);
  static const double kTwoFingerTapSlopDp = 20.0;
  static const double kTwoFingerParallelMidpointSlopDp = 12.0;
  static const double kTwoFingerParallelMaxSpacingRatioDelta = 0.10;
  static const double kTwoFingerPinchMinSpacingRatioDelta = 0.12;

  AndroidPointerEngineConfig _config;
  final void Function(String type, MouseButtons button) onSendMouse;
  final void Function(MouseButtons button) onTapMouse;
  final void Function(int x, int y) onScrollXY;
  final bool Function(Offset localPos) shouldBlock;
  final Offset? Function(Offset localPos) getRemotePosInRect;
  final void Function(Offset localPos) onMoveCursorToTap;
  final void Function(Offset localPos) onMoveCursorAbsolute;
  final void Function(
    Offset delta,
    Duration timeStamp,
    double sensitivity,
    bool enableAcceleration,
    AndroidTrackpadVelocityFilter velocityFilter,
  ) onTrackpadMove;
  final void Function(Offset delta) onRelativeMouseMove;
  final void Function() onEnsureTrackpadCursorInViewport;
  final void Function(double dx, double dy) onCanvasPanBy;
  final double Function() getCanvasScale;
  final double Function() getCanvasFitScale;
  final double Function() getCanvasMaxScale;
  final Offset Function() getCanvasOffset;
  final void Function({
    required double targetScale,
    required Offset focalPoint,
    required Offset focalPointDelta,
    required bool allowRubberBand,
  }) onCanvasUpdateScaleAndPan;
  final void Function(
    AndroidPinchSnapTarget snap,
    double startScale,
    Offset startOffset,
  ) onPinchSnapEnd;
  final void Function() onCancelPinchSnapAnimation;
  final bool Function()? isExternalLeftHoldActive;
  final void Function(Offset localPos)? onTapRipple;
  final void Function(Offset localPos, bool active)? onLongPressHalo;
  final void Function(Offset localPos, double progress)?
      onTouchLongPressProgress;
  final void Function()? onHapticFeedback;
  final Offset? Function()? getCursorScreenPosition;
  final ValueChanged<double?>? onPinchZoomScaleChanged;

  final Map<int, _ActivePointer> _pointers = <int, _ActivePointer>{};
  final AndroidTrackpadVelocityFilter velocityFilter =
      AndroidTrackpadVelocityFilter();
  final AndroidWheelAccumulator wheelAccumulator = AndroidWheelAccumulator();

  AndroidPointerGestureState _state = AndroidPointerGestureState.idle;
  bool _leftButtonHeldByEngine = false;
  Timer? _longPressTimer;
  Timer? _touchProgressTimer;
  Offset? _longPressHaloPos;
  Offset? _touchProgressPos;
  bool _touchDragStartedInsideRect = false;

  double _initialPinchDistance = 0.0;
  double _pinchBaseScale = 1.0;
  Offset _initialMidpoint = Offset.zero;
  Offset _lastMidpoint = Offset.zero;
  bool _didZoomInMulti = false;
  bool _twoFingerPanMode = false;
  bool _pinchScaleActive = false;

  AndroidPointerEngineController({
    required AndroidPointerEngineConfig config,
    required this.onSendMouse,
    required this.onTapMouse,
    required this.onScrollXY,
    required this.shouldBlock,
    required this.getRemotePosInRect,
    required this.onMoveCursorToTap,
    required this.onMoveCursorAbsolute,
    required this.onTrackpadMove,
    required this.onRelativeMouseMove,
    required this.onEnsureTrackpadCursorInViewport,
    required this.onCanvasPanBy,
    required this.getCanvasScale,
    required this.getCanvasFitScale,
    required this.getCanvasMaxScale,
    required this.getCanvasOffset,
    required this.onCanvasUpdateScaleAndPan,
    required this.onPinchSnapEnd,
    required this.onCancelPinchSnapAnimation,
    this.isExternalLeftHoldActive,
    this.onTapRipple,
    this.onLongPressHalo,
    this.onTouchLongPressProgress,
    this.onHapticFeedback,
    this.getCursorScreenPosition,
    this.onPinchZoomScaleChanged,
  }) : _config = config;

  AndroidPointerEngineConfig get config => _config;
  AndroidPointerGestureState get state => _state;
  int get activePointers => _pointers.length;
  bool get isLeftButtonHeld => _leftButtonHeldByEngine;
  bool get isLongPressHaloActive => _longPressHaloPos != null;

  Offset _resolveMouseFeedbackPos(Offset fallbackFingerPos) {
    return getCursorScreenPosition?.call() ?? fallbackFingerPos;
  }

  void _notifyPinchZoomScale() {
    _pinchScaleActive = true;
    onPinchZoomScaleChanged?.call(getCanvasScale());
  }

  void _clearPinchZoomIndicator() {
    if (_pinchScaleActive) {
      _pinchScaleActive = false;
      onPinchZoomScaleChanged?.call(null);
    }
  }

  void updateConfig(AndroidPointerEngineConfig nextConfig) {
    final touchModeChanged = _config.touchMode != nextConfig.touchMode;
    final canvasBecameLocked = !_config.canvasLocked && nextConfig.canvasLocked;
    _config = nextConfig;
    if (touchModeChanged) {
      resetAndRelease(clearPointers: false);
    } else if (canvasBecameLocked &&
        _state == AndroidPointerGestureState.twoFingerPinchPan) {
      _clearPinchZoomIndicator();
      _didZoomInMulti = false;
      _twoFingerPanMode = false;
      _state = _pointers.isEmpty
          ? AndroidPointerGestureState.idle
          : AndroidPointerGestureState.drained;
    }
  }

  void handlePointerDown(PointerDownEvent event) {
    if (!kTouchBasedDeviceKinds.contains(event.kind)) return;
    if (_pointers.containsKey(event.pointer)) return;

    final ptr = _ActivePointer(
      pointer: event.pointer,
      downPos: event.localPosition,
      downTimeStamp: event.timeStamp,
    );
    _pointers[event.pointer] = ptr;
    onCancelPinchSnapAnimation();

    if (_pointers.length == 1) {
      if (shouldBlock(event.localPosition)) {
        _state = AndroidPointerGestureState.drained;
        return;
      }
      _state = AndroidPointerGestureState.singleDown;
      _touchDragStartedInsideRect = false;
      if (!_config.viewOnly) {
        if (!_config.touchMode) {
          if (!(isExternalLeftHoldActive?.call() ?? false)) {
            _startMouseLongPressTimer(ptr);
          }
        } else {
          _startTouchLongPressTimer(ptr);
        }
      }
      return;
    }

    if (_pointers.length == 2) {
      _cancelTimersAndProgress();
      if (_state == AndroidPointerGestureState.drained ||
          _state == AndroidPointerGestureState.touchRightClickFired) {
        _state = AndroidPointerGestureState.drained;
        return;
      }
      _releaseHeldLeftButtonAndHalo();
      _clearPinchZoomIndicator();
      final list = _pointers.values.toList(growable: false);
      final p1 = list[0];
      final p2 = list[1];
      _initialPinchDistance = (p1.currentPos - p2.currentPos).distance;
      _pinchBaseScale = getCanvasScale();
      _initialMidpoint = (p1.currentPos + p2.currentPos) * 0.5;
      _lastMidpoint = _initialMidpoint;
      _didZoomInMulti = false;
      _twoFingerPanMode = false;
      wheelAccumulator.reset();
      velocityFilter.reset();
      _state = AndroidPointerGestureState.multiPending;
      return;
    }

    // 3+ fingers: enter strict drained lock until all pointers lift.
    _cancelTimersAndProgress();
    _releaseHeldLeftButtonAndHalo();
    _clearPinchZoomIndicator();
    _didZoomInMulti = false;
    _twoFingerPanMode = false;
    _state = AndroidPointerGestureState.drained;
  }

  void handlePointerMove(PointerMoveEvent event) {
    if (!kTouchBasedDeviceKinds.contains(event.kind)) return;
    final ptr = _pointers[event.pointer];
    if (ptr == null) return;

    final prevPos = ptr.currentPos;
    ptr.update(event.localPosition, event.timeStamp);
    final delta = ptr.currentPos - prevPos;

    switch (_state) {
      case AndroidPointerGestureState.idle:
      case AndroidPointerGestureState.touchRightClickFired:
      case AndroidPointerGestureState.drained:
        return;

      case AndroidPointerGestureState.singleDown:
        if (ptr.maxTravelFromDown < kSingleMoveSlopDp) {
          return;
        }
        _cancelTimersAndProgress();
        _state = AndroidPointerGestureState.singleMove;
        if (!_config.touchMode) {
          velocityFilter.reset();
          if (!_config.viewOnly && !_config.relativeMouseMode) {
            onEnsureTrackpadCursorInViewport();
          }
        } else if (!_config.touchSingleFingerPanOnly &&
            !_config.viewOnly &&
            !_config.relativeMouseMode) {
          if (getRemotePosInRect(ptr.downPos) != null) {
            _touchDragStartedInsideRect = true;
            onMoveCursorAbsolute(ptr.downPos);
            _leftButtonHeldByEngine = true;
            onSendMouse('down', MouseButtons.left);
          }
        }
        _dispatchSingleMove(ptr, delta, event.timeStamp);
        return;

      case AndroidPointerGestureState.singleMove:
        _dispatchSingleMove(ptr, delta, event.timeStamp);
        return;

      case AndroidPointerGestureState.longPressDrag:
        if (_config.viewOnly) return;
        if (_config.relativeMouseMode) {
          onRelativeMouseMove(delta);
        } else {
          onTrackpadMove(
            delta,
            event.timeStamp,
            _config.pointerSensitivity,
            _config.enablePointerAcceleration,
            velocityFilter,
          );
        }
        final haloPos = _resolveMouseFeedbackPos(ptr.currentPos);
        _longPressHaloPos = haloPos;
        onLongPressHalo?.call(haloPos, true);
        return;

      case AndroidPointerGestureState.multiPending:
        if (_pointers.length < 2) return;
        final list = _pointers.values.toList(growable: false);
        final p1 = list[0];
        final p2 = list[1];
        final midpoint = (p1.currentPos + p2.currentPos) * 0.5;
        final currentDist = (p1.currentPos - p2.currentPos).distance;
        final midpointDisp = (midpoint - _initialMidpoint).distance;
        final spacingRatioDelta = _initialPinchDistance > 1.0
            ? (currentDist - _initialPinchDistance).abs() /
                _initialPinchDistance
            : 0.0;

        if (isExternalLeftHoldActive?.call() ?? false) {
          if (midpointDisp >= kTwoFingerParallelMidpointSlopDp) {
            _state = AndroidPointerGestureState.twoFingerPinchPan;
            _twoFingerPanMode = true;
            _didZoomInMulti = false;
            final panDelta = midpoint - _lastMidpoint;
            _lastMidpoint = midpoint;
            if (!_config.canvasLocked) {
              onCanvasPanBy(panDelta.dx, panDelta.dy);
            }
          }
          return;
        }

        if (spacingRatioDelta >= kTwoFingerPinchMinSpacingRatioDelta) {
          if (_config.canvasLocked) {
            _state = AndroidPointerGestureState.drained;
            return;
          }
          _state = AndroidPointerGestureState.twoFingerPinchPan;
          _twoFingerPanMode = false;
          _didZoomInMulti = true;
          final focalDelta = midpoint - _lastMidpoint;
          _lastMidpoint = midpoint;
          final rawRatio = _initialPinchDistance > 1.0
              ? currentDist / _initialPinchDistance
              : 1.0;
          onCanvasUpdateScaleAndPan(
            targetScale: _pinchBaseScale * rawRatio,
            focalPoint: midpoint,
            focalPointDelta: focalDelta,
            allowRubberBand: true,
          );
          _notifyPinchZoomScale();
          return;
        }

        if (midpointDisp >= kTwoFingerParallelMidpointSlopDp &&
            spacingRatioDelta < kTwoFingerParallelMaxSpacingRatioDelta) {
          final stepDelta = midpoint - _lastMidpoint;
          _lastMidpoint = midpoint;
          if (_config.touchMode && _config.touchTwoFingerPanOnly) {
            if (_config.canvasLocked) {
              _state = AndroidPointerGestureState.drained;
              return;
            }
            _state = AndroidPointerGestureState.twoFingerPinchPan;
            _twoFingerPanMode = true;
            _didZoomInMulti = false;
            onCanvasPanBy(stepDelta.dx, stepDelta.dy);
          } else {
            _state = AndroidPointerGestureState.twoFingerScroll;
            if (!_config.viewOnly) {
              final step = wheelAccumulator.accumulate(
                stepDelta,
                sensitivity: _config.wheelSensitivity,
              );
              if (step.dx != 0 || step.dy != 0) {
                onScrollXY(step.dx, step.dy);
              }
            }
          }
        }
        return;

      case AndroidPointerGestureState.twoFingerPinchPan:
        if (_pointers.length < 2) return;
        final list = _pointers.values.toList(growable: false);
        final p1 = list[0];
        final p2 = list[1];
        final midpoint = (p1.currentPos + p2.currentPos) * 0.5;
        final focalDelta = midpoint - _lastMidpoint;
        _lastMidpoint = midpoint;
        if (_config.canvasLocked) return;
        if (_twoFingerPanMode) {
          onCanvasPanBy(focalDelta.dx, focalDelta.dy);
        } else {
          final currentDist = (p1.currentPos - p2.currentPos).distance;
          final rawRatio = _initialPinchDistance > 1.0
              ? currentDist / _initialPinchDistance
              : 1.0;
          onCanvasUpdateScaleAndPan(
            targetScale: _pinchBaseScale * rawRatio,
            focalPoint: midpoint,
            focalPointDelta: focalDelta,
            allowRubberBand: true,
          );
          _notifyPinchZoomScale();
        }
        return;

      case AndroidPointerGestureState.twoFingerScroll:
        if (_pointers.length < 2) return;
        final list = _pointers.values.toList(growable: false);
        final midpoint = (list[0].currentPos + list[1].currentPos) * 0.5;
        final scrollDelta = midpoint - _lastMidpoint;
        _lastMidpoint = midpoint;
        if (!_config.viewOnly) {
          final step = wheelAccumulator.accumulate(
            scrollDelta,
            sensitivity: _config.wheelSensitivity,
          );
          if (step.dx != 0 || step.dy != 0) {
            onScrollXY(step.dx, step.dy);
          }
        }
        return;
    }
  }

  void handlePointerUp(PointerUpEvent event) {
    if (!kTouchBasedDeviceKinds.contains(event.kind)) return;
    final ptr = _pointers.remove(event.pointer);
    if (ptr == null) return;

    ptr.update(event.localPosition, event.timeStamp);
    _cancelTimersAndProgress();

    switch (_state) {
      case AndroidPointerGestureState.idle:
        return;

      case AndroidPointerGestureState.singleDown:
        if (_pointers.isEmpty) {
          final elapsed = event.timeStamp - ptr.downTimeStamp;
          if (!_config.viewOnly &&
              elapsed < kSingleTapMaxDuration &&
              ptr.maxTravelFromDown < kSingleTapSlopDp &&
              !shouldBlock(ptr.currentPos)) {
            if (!_config.touchMode) {
              onTapMouse(MouseButtons.left);
              onTapRipple?.call(_resolveMouseFeedbackPos(ptr.currentPos));
            } else if (getRemotePosInRect(ptr.currentPos) != null) {
              onMoveCursorToTap(ptr.currentPos);
              onTapMouse(MouseButtons.left);
              onTapRipple?.call(ptr.currentPos);
            }
          }
          _state = AndroidPointerGestureState.idle;
        }
        return;

      case AndroidPointerGestureState.singleMove:
        _releaseHeldLeftButtonAndHalo();
        _touchDragStartedInsideRect = false;
        _state = _pointers.isEmpty
            ? AndroidPointerGestureState.idle
            : AndroidPointerGestureState.drained;
        return;

      case AndroidPointerGestureState.longPressDrag:
        final clearPos = !_config.touchMode
            ? _resolveMouseFeedbackPos(ptr.currentPos)
            : ptr.currentPos;
        _releaseHeldLeftButtonAndHalo(haloPos: clearPos);
        _state = _pointers.isEmpty
            ? AndroidPointerGestureState.idle
            : AndroidPointerGestureState.drained;
        return;

      case AndroidPointerGestureState.touchRightClickFired:
        _state = _pointers.isEmpty
            ? AndroidPointerGestureState.idle
            : AndroidPointerGestureState.drained;
        return;

      case AndroidPointerGestureState.multiPending:
        if (_pointers.length == 1) {
          final other = _pointers.values.first;
          final dt1 = event.timeStamp - ptr.downTimeStamp;
          final dt2 = event.timeStamp - other.downTimeStamp;
          if (!_config.viewOnly &&
              dt1 < kTwoFingerTapMaxDuration &&
              dt2 < kTwoFingerTapMaxDuration &&
              ptr.maxTravelFromDown < kTwoFingerTapSlopDp &&
              other.maxTravelFromDown < kTwoFingerTapSlopDp) {
            final midpoint = (ptr.currentPos + other.currentPos) * 0.5;
            if (!shouldBlock(midpoint)) {
              if (!_config.touchMode) {
                onTapMouse(MouseButtons.right);
                onTapRipple?.call(_resolveMouseFeedbackPos(midpoint));
              } else if (getRemotePosInRect(midpoint) != null) {
                onMoveCursorToTap(midpoint);
                onTapMouse(MouseButtons.right);
                onTapRipple?.call(midpoint);
              }
            }
          }
        }
        _state = _pointers.isEmpty
            ? AndroidPointerGestureState.idle
            : AndroidPointerGestureState.drained;
        return;

      case AndroidPointerGestureState.twoFingerPinchPan:
        _clearPinchZoomIndicator();
        if (_didZoomInMulti && !_config.canvasLocked) {
          final currentScale = getCanvasScale();
          final snap = resolveAndroidPinchSnapTarget(
            currentScale: currentScale,
            fitScale: getCanvasFitScale(),
            maxScale: getCanvasMaxScale(),
            didZoom: _didZoomInMulti,
            isOriginalViewStyle: _config.isOriginalViewStyle,
          );
          if (snap.shouldSnap) {
            onPinchSnapEnd(snap, currentScale, getCanvasOffset());
          }
        }
        _didZoomInMulti = false;
        _twoFingerPanMode = false;
        _state = _pointers.isEmpty
            ? AndroidPointerGestureState.idle
            : AndroidPointerGestureState.drained;
        return;

      case AndroidPointerGestureState.twoFingerScroll:
        wheelAccumulator.reset();
        _state = _pointers.isEmpty
            ? AndroidPointerGestureState.idle
            : AndroidPointerGestureState.drained;
        return;

      case AndroidPointerGestureState.drained:
        if (_pointers.isEmpty) {
          _state = AndroidPointerGestureState.idle;
        }
        return;
    }
  }

  void handlePointerCancel(PointerCancelEvent event) {
    if (!kTouchBasedDeviceKinds.contains(event.kind)) return;
    _pointers.remove(event.pointer);
    resetAndRelease(clearPointers: false);
  }

  /// Unconditionally flushes/releases any held mouse button, clears halos and
  /// timers, and resets filters. When [clearPointers] is false, any still-down
  /// pointers remain locked in [AndroidPointerGestureState.drained] until lifted.
  void resetAndRelease({bool clearPointers = true}) {
    _cancelTimersAndProgress();
    _releaseHeldLeftButtonAndHalo();
    velocityFilter.reset();
    wheelAccumulator.reset();
    onCancelPinchSnapAnimation();
    _clearPinchZoomIndicator();
    _didZoomInMulti = false;
    _twoFingerPanMode = false;
    _touchDragStartedInsideRect = false;
    if (clearPointers) {
      _pointers.clear();
      _state = AndroidPointerGestureState.idle;
    } else {
      _state = _pointers.isEmpty
          ? AndroidPointerGestureState.idle
          : AndroidPointerGestureState.drained;
    }
  }

  void dispose() {
    resetAndRelease(clearPointers: true);
  }

  void _dispatchSingleMove(
    _ActivePointer ptr,
    Offset delta,
    Duration timeStamp,
  ) {
    if (!_config.touchMode) {
      if (_config.viewOnly) return;
      if (_config.relativeMouseMode) {
        onRelativeMouseMove(delta);
      } else {
        onTrackpadMove(
          delta,
          timeStamp,
          _config.pointerSensitivity,
          _config.enablePointerAcceleration,
          velocityFilter,
        );
      }
      return;
    }

    if (_config.touchSingleFingerPanOnly) {
      if (!_config.canvasLocked) {
        onCanvasPanBy(delta.dx, delta.dy);
      }
      return;
    }

    if (_config.viewOnly) return;
    if (_config.relativeMouseMode) {
      onRelativeMouseMove(delta);
    } else if (_touchDragStartedInsideRect) {
      onMoveCursorAbsolute(ptr.currentPos);
    }
  }

  void _startMouseLongPressTimer(_ActivePointer ptr) {
    _longPressTimer?.cancel();
    _longPressTimer = Timer(kMouseLongPressDuration, () {
      if (_state != AndroidPointerGestureState.singleDown ||
          _pointers.length != 1 ||
          _config.touchMode ||
          _config.viewOnly ||
          (isExternalLeftHoldActive?.call() ?? false)) {
        return;
      }
      final current = _pointers[ptr.pointer];
      if (current == null || current.maxTravelFromDown >= kSingleTapSlopDp) {
        return;
      }
      _state = AndroidPointerGestureState.longPressDrag;
      onHapticFeedback?.call();
      velocityFilter.reset();
      if (!_config.relativeMouseMode) {
        onEnsureTrackpadCursorInViewport();
      }
      final haloPos = _resolveMouseFeedbackPos(current.currentPos);
      _longPressHaloPos = haloPos;
      onLongPressHalo?.call(haloPos, true);
      _leftButtonHeldByEngine = true;
      onSendMouse('down', MouseButtons.left);
    });
  }

  void _startTouchLongPressTimer(_ActivePointer ptr) {
    _longPressTimer?.cancel();
    _touchProgressTimer?.cancel();
    final progressCallback = onTouchLongPressProgress;
    if (progressCallback != null) {
      _touchProgressPos = ptr.currentPos;
      final startedAt = DateTime.now();
      progressCallback(ptr.currentPos, 0.0);
      _touchProgressTimer =
          Timer.periodic(const Duration(milliseconds: 16), (timer) {
        if (_state != AndroidPointerGestureState.singleDown ||
            _pointers.length != 1 ||
            !_config.touchMode ||
            _config.viewOnly) {
          timer.cancel();
          return;
        }
        final current = _pointers[ptr.pointer];
        if (current == null) {
          timer.cancel();
          return;
        }
        _touchProgressPos = current.currentPos;
        final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
        final progress =
            (elapsedMs / kTouchLongPressDuration.inMilliseconds).clamp(0.0, 1.0);
        progressCallback(current.currentPos, progress);
      });
    }

    _longPressTimer = Timer(kTouchLongPressDuration, () {
      _touchProgressTimer?.cancel();
      _touchProgressTimer = null;
      final current = _pointers[ptr.pointer];
      if (_touchProgressPos != null) {
        onTouchLongPressProgress?.call(_touchProgressPos!, 0.0);
        _touchProgressPos = null;
      }
      if (_state != AndroidPointerGestureState.singleDown ||
          _pointers.length != 1 ||
          !_config.touchMode ||
          _config.viewOnly ||
          current == null ||
          current.maxTravelFromDown >= kSingleTapSlopDp) {
        return;
      }
      if (!shouldBlock(current.currentPos) &&
          getRemotePosInRect(current.currentPos) != null) {
        _state = AndroidPointerGestureState.touchRightClickFired;
        onHapticFeedback?.call();
        onMoveCursorToTap(current.currentPos);
        onTapMouse(MouseButtons.right);
        onTapRipple?.call(current.currentPos);
      } else {
        _state = AndroidPointerGestureState.drained;
      }
    });
  }

  void _cancelTimersAndProgress() {
    _longPressTimer?.cancel();
    _longPressTimer = null;
    _touchProgressTimer?.cancel();
    _touchProgressTimer = null;
    if (_touchProgressPos != null) {
      onTouchLongPressProgress?.call(_touchProgressPos!, 0.0);
      _touchProgressPos = null;
    }
  }

  void _releaseHeldLeftButtonAndHalo({Offset? haloPos}) {
    final clearPos = haloPos ?? _longPressHaloPos;
    if (_longPressHaloPos != null) {
      _longPressHaloPos = null;
      if (clearPos != null) {
        onLongPressHalo?.call(clearPos, false);
      }
    }
    if (_leftButtonHeldByEngine) {
      _leftButtonHeldByEngine = false;
      onSendMouse('up', MouseButtons.left);
    }
  }
}

/// Unified touch/stylus input engine for Android remote sessions.
///
/// Wraps [child] in a single [Listener] filtering [kTouchBasedDeviceKinds]
/// so physical mouse events pass through untouched to [RawPointerMouseRegion].
class AndroidPointerEngine extends StatefulWidget {
  final Widget child;
  final FFI ffi;
  final AndroidPointerEngineConfig config;
  final bool Function()? isExternalLeftHoldActive;
  final void Function(Offset localPos)? onTapRipple;
  final void Function(Offset localPos, bool active)? onLongPressHalo;
  final void Function(Offset localPos, double progress)?
      onTouchLongPressProgress;
  final Offset? Function()? getCursorScreenPosition;
  final ValueChanged<double?>? onPinchZoomScaleChanged;

  const AndroidPointerEngine({
    super.key,
    required this.child,
    required this.ffi,
    required this.config,
    this.isExternalLeftHoldActive,
    this.onTapRipple,
    this.onLongPressHalo,
    this.onTouchLongPressProgress,
    this.getCursorScreenPosition,
    this.onPinchZoomScaleChanged,
  });

  @override
  State<AndroidPointerEngine> createState() => _AndroidPointerEngineState();
}

class _AndroidPointerEngineState extends State<AndroidPointerEngine>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AndroidPointerEngineController _controller;
  AnimationController? _pinchSnapController;
  VoidCallback? _pinchSnapListener;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = AndroidPointerEngineController(
      config: widget.config,
      onSendMouse: (type, button) =>
          unawaited(widget.ffi.inputModel.sendMouse(type, button)),
      onTapMouse: (button) => unawaited(widget.ffi.inputModel.tap(button)),
      onScrollXY: (x, y) => unawaited(widget.ffi.inputModel.scrollXY(x, y)),
      shouldBlock: (pos) => widget.ffi.cursorModel.shouldBlock(pos.dx, pos.dy),
      getRemotePosInRect: (pos) =>
          widget.ffi.cursorModel.getRemotePosInRect(pos),
      onMoveCursorToTap: (pos) =>
          unawaited(widget.ffi.cursorModel.move(pos.dx, pos.dy)),
      onMoveCursorAbsolute: (pos) =>
          unawaited(widget.ffi.cursorModel.moveToAbsoluteRemotePos(pos)),
      onTrackpadMove: (
        delta,
        timeStamp,
        sensitivity,
        enableAcceleration,
        velocityFilter,
      ) =>
          unawaited(widget.ffi.cursorModel.updateAndroidTrackpadMove(
            delta,
            eventTimeStamp: timeStamp,
            sensitivity: sensitivity,
            enableAcceleration: enableAcceleration,
            velocityFilter: velocityFilter,
          )),
      onRelativeMouseMove: (delta) => unawaited(
          widget.ffi.inputModel.sendMobileRelativeMouseMove(delta.dx, delta.dy)),
      onEnsureTrackpadCursorInViewport: _ensureTrackpadCursorInViewport,
      onCanvasPanBy: (dx, dy) => widget.ffi.canvasModel.panBy(dx, dy),
      getCanvasScale: () => widget.ffi.canvasModel.scale,
      getCanvasFitScale: () => widget.ffi.canvasModel.fitScale,
      getCanvasMaxScale: () => widget.ffi.imageModel.maxScale,
      getCanvasOffset: () =>
          Offset(widget.ffi.canvasModel.x, widget.ffi.canvasModel.y),
      onCanvasUpdateScaleAndPan: ({
        required double targetScale,
        required Offset focalPoint,
        required Offset focalPointDelta,
        required bool allowRubberBand,
      }) {
        widget.ffi.canvasModel.updateScaleAndPan(
          targetScale: targetScale,
          focalPoint: focalPoint,
          focalPointDelta: focalPointDelta,
          allowRubberBand: allowRubberBand,
        );
      },
      onPinchSnapEnd: _handlePinchSnapEnd,
      onCancelPinchSnapAnimation: _cancelPinchSnapAnimation,
      isExternalLeftHoldActive: () =>
          widget.isExternalLeftHoldActive?.call() ?? false,
      onTapRipple: (pos) => widget.onTapRipple?.call(pos),
      onLongPressHalo: (pos, active) =>
          widget.onLongPressHalo?.call(pos, active),
      onTouchLongPressProgress: (pos, progress) =>
          widget.onTouchLongPressProgress?.call(pos, progress),
      onHapticFeedback: () => unawaited(HapticFeedback.mediumImpact()),
      getCursorScreenPosition: () => widget.getCursorScreenPosition?.call(),
      onPinchZoomScaleChanged: (scale) =>
          widget.onPinchZoomScaleChanged?.call(scale),
    );
  }

  @override
  void didUpdateWidget(covariant AndroidPointerEngine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onPinchZoomScaleChanged != widget.onPinchZoomScaleChanged &&
        widget.onPinchZoomScaleChanged == null &&
        _controller._pinchScaleActive) {
      oldWidget.onPinchZoomScaleChanged?.call(null);
    }
    _controller.updateConfig(widget.config);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _controller.resetAndRelease();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelPinchSnapAnimation();
    _pinchSnapController?.dispose();
    _pinchSnapController = null;
    _controller.dispose();
    super.dispose();
  }

  void _ensureTrackpadCursorInViewport() {
    final cursorModel = widget.ffi.cursorModel;
    final visible = cursorModel.getUnoccludedVisibleRect();
    if (visible.width <= 0 || visible.height <= 0) return;
    if (!visible.inflate(1).contains(cursorModel.offset)) {
      final center = visible.center;
      final rect = widget.ffi.ffiModel.rect;
      final targetX = rect != null
          ? center.dx.clamp(rect.left, rect.right).toDouble()
          : center.dx;
      final targetY = rect != null
          ? center.dy.clamp(rect.top, rect.bottom).toDouble()
          : center.dy;
      unawaited(cursorModel.moveToRemotePos(targetX, targetY));
    }
  }

  void _cancelPinchSnapAnimation() {
    final controller = _pinchSnapController;
    if (controller == null) return;
    if (_pinchSnapListener != null) {
      controller.removeListener(_pinchSnapListener!);
      _pinchSnapListener = null;
    }
    controller.stop();
  }

  void _handlePinchSnapEnd(
    AndroidPinchSnapTarget snap,
    double startScale,
    Offset startOffset,
  ) {
    final canvas = widget.ffi.canvasModel;
    final viewSize = canvas.size != Size.zero ? canvas.size : canvas.getSize();
    final dw = canvas.getDisplayWidth().toDouble();
    final dh = canvas.getDisplayHeight().toDouble();
    final hasOcclusion = canvas.isAndroidPlatform &&
        (canvas.androidImeBottomOcclusion > 0 ||
            canvas.androidRightRailOcclusion > 0);
    final double targetX;
    final double targetY;
    if (snap.snapToFit) {
      if (hasOcclusion) {
        final preserved = canvas.clampOffsetForScale(
          startOffset.dx,
          startOffset.dy,
          snap.targetScale,
        );
        targetX = preserved.dx;
        targetY = preserved.dy;
      } else {
        targetX = (viewSize.width - dw * snap.targetScale) * 0.5;
        targetY = (viewSize.height - dh * snap.targetScale) * 0.5;
      }
    } else {
      final cx = viewSize.width * 0.5;
      final cy = viewSize.height * 0.5;
      final rawX = cx - (cx - startOffset.dx) / startScale * snap.targetScale;
      final rawY = cy - (cy - startOffset.dy) / startScale * snap.targetScale;
      final clamped = canvas.clampOffsetForScale(rawX, rawY, snap.targetScale);
      targetX = clamped.dx;
      targetY = clamped.dy;
    }

    _cancelPinchSnapAnimation();
    final controller = _pinchSnapController ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 140),
    );
    void onTick() {
      if (!mounted) return;
      final t = Curves.easeOutCubic.transform(controller.value);
      final done = controller.isCompleted || t >= 1.0;
      canvas.snapToScaleAndOffset(
        targetScale: lerpDouble(startScale, snap.targetScale, t)!,
        targetX: lerpDouble(startOffset.dx, targetX, t)!,
        targetY: lerpDouble(startOffset.dy, targetY, t)!,
        resetZoomOverride: done && snap.snapToFit,
        snapToFit: snap.snapToFit,
      );
    }

    _pinchSnapListener = onTick;
    controller.addListener(onTick);
    controller.forward(from: 0.0);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _controller.handlePointerDown,
      onPointerMove: _controller.handlePointerMove,
      onPointerUp: _controller.handlePointerUp,
      onPointerCancel: _controller.handlePointerCancel,
      child: widget.child,
    );
  }
}
