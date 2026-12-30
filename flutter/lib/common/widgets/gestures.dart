import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

enum GestureState {
  none,
  oneFingerPan,
  twoFingerScale,
  threeFingerVerticalDrag
}

class CustomTouchGestureRecognizer extends ScaleGestureRecognizer {
  CustomTouchGestureRecognizer({
    Object? debugOwner,
    Set<PointerDeviceKind>? supportedDevices,
    DeviceGestureSettings? gestureSettings,
  }) : super(
          debugOwner: debugOwner,
          supportedDevices: supportedDevices,
        ) {
    if (gestureSettings != null) {
      this.gestureSettings = gestureSettings;
    }
    _init();
  }

  // oneFingerPan
  GestureDragStartCallback? onOneFingerPanStart;
  GestureDragUpdateCallback? onOneFingerPanUpdate;
  GestureDragEndCallback? onOneFingerPanEnd;
  GestureDragCancelCallback? onOneFingerPanCancel;

  // twoFingerScale : scale + pan event
  GestureScaleStartCallback? onTwoFingerScaleStart;
  GestureScaleUpdateCallback? onTwoFingerScaleUpdate;
  GestureScaleEndCallback? onTwoFingerScaleEnd;

  // threeFingerVerticalDrag
  GestureDragStartCallback? onThreeFingerVerticalDragStart;
  GestureDragUpdateCallback? onThreeFingerVerticalDragUpdate;
  GestureDragEndCallback? onThreeFingerVerticalDragEnd;

  var _currentState = GestureState.none;
  Timer? _debounceTimer;
  bool _suppressOneFingerPan = false;
  bool _suppressTwoFingerScale = false;
  final Set<int> _activePointers = <int>{};

  void _cancelDebounce() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
  }

  void _armDowngradeSuppression({
    required bool suppressOneFinger,
    required bool suppressTwoFinger,
  }) {
    _suppressOneFingerPan = suppressOneFinger;
    _suppressTwoFingerScale = suppressTwoFinger;
    _cancelDebounce();
    _debounceTimer = Timer(const Duration(milliseconds: 75), () {
      _suppressOneFingerPan = false;
      _suppressTwoFingerScale = false;
      _debounceTimer = null;
    });
  }

  void _finishCurrentStateOnDowngrade() {
    switch (_currentState) {
      case GestureState.oneFingerPan:
        onOneFingerPanCancel?.call();
        break;
      case GestureState.twoFingerScale:
        onTwoFingerScaleEnd?.call(ScaleEndDetails());
        break;
      case GestureState.threeFingerVerticalDrag:
        onThreeFingerVerticalDragEnd?.call(DragEndDetails());
        break;
      case GestureState.none:
        break;
    }
    _currentState = GestureState.none;
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _activePointers.add(event.pointer);
    if (_activePointers.length == 2 &&
        _currentState == GestureState.oneFingerPan) {
      onOneFingerPanCancel?.call();
      _currentState = GestureState.none;
      _cancelDebounce();
    } else if (_activePointers.length == 3 &&
        _currentState == GestureState.twoFingerScale) {
      onTwoFingerScaleEnd?.call(ScaleEndDetails());
      _currentState = GestureState.none;
      _cancelDebounce();
    }
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      final hadMulti = _activePointers.length >= 2;
      _activePointers.remove(event.pointer);
      if (hadMulti && _activePointers.length == 1) {
        _armDowngradeSuppression(
          suppressOneFinger: true,
          suppressTwoFinger: false,
        );
      }
    }
    super.handleEvent(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _activePointers.clear();
    _cancelDebounce();
    _suppressOneFingerPan = false;
    _suppressTwoFingerScale = false;
    super.didStopTrackingLastPointer(pointer);
  }

  void _init() {
    debugPrint("CustomTouchGestureRecognizer init");
    onUpdate = (d) {
      if (d.pointerCount == 1 && _currentState != GestureState.oneFingerPan) {
        if (_currentState == GestureState.twoFingerScale ||
            _currentState == GestureState.threeFingerVerticalDrag) {
          _finishCurrentStateOnDowngrade();
          _suppressOneFingerPan = true;
          _cancelDebounce();
          _debounceTimer = Timer(const Duration(milliseconds: 75), () {
            _suppressOneFingerPan = false;
            _debounceTimer = null;
          });
        }
        if (!_suppressOneFingerPan) {
          _suppressTwoFingerScale = false;
          _currentState = GestureState.oneFingerPan;
          onOneFingerPanStart?.call(DragStartDetails(
              localPosition: d.localFocalPoint, globalPosition: d.focalPoint));
        }
      } else if (d.pointerCount == 2 &&
          _currentState != GestureState.twoFingerScale) {
        _suppressOneFingerPan = false;
        if (_currentState == GestureState.threeFingerVerticalDrag) {
          _finishCurrentStateOnDowngrade();
          _suppressTwoFingerScale = true;
          _cancelDebounce();
          _debounceTimer = Timer(const Duration(milliseconds: 75), () {
            _suppressTwoFingerScale = false;
            _debounceTimer = null;
          });
        } else if (_currentState == GestureState.oneFingerPan) {
          onOneFingerPanCancel?.call();
          _currentState = GestureState.none;
          _cancelDebounce();
        }
        if (!_suppressTwoFingerScale) {
          _currentState = GestureState.twoFingerScale;
          onTwoFingerScaleStart?.call(ScaleStartDetails(
              localFocalPoint: d.localFocalPoint, focalPoint: d.focalPoint));
        }
      } else if (d.pointerCount == 3 &&
          _currentState != GestureState.threeFingerVerticalDrag) {
        _suppressOneFingerPan = false;
        _suppressTwoFingerScale = false;
        _cancelDebounce();
        if (_currentState == GestureState.oneFingerPan) {
          onOneFingerPanCancel?.call();
        } else if (_currentState == GestureState.twoFingerScale) {
          onTwoFingerScaleEnd?.call(ScaleEndDetails());
        }
        _currentState = GestureState.threeFingerVerticalDrag;
        onThreeFingerVerticalDragStart?.call(DragStartDetails(
            localPosition: d.localFocalPoint, globalPosition: d.focalPoint));
      }

      switch (_currentState) {
        case GestureState.oneFingerPan:
          if (d.pointerCount == 1) {
            onOneFingerPanUpdate?.call(_getDragUpdateDetails(d));
          }
          break;
        case GestureState.twoFingerScale:
          if (d.pointerCount == 2) {
            onTwoFingerScaleUpdate?.call(d);
          }
          break;
        case GestureState.threeFingerVerticalDrag:
          if (d.pointerCount == 3) {
            onThreeFingerVerticalDragUpdate?.call(_getDragUpdateDetails(d));
          }
          break;
        case GestureState.none:
          break;
      }
    };
    onEnd = (d) {
      debugPrint("ScaleGestureRecognizer onEnd");
      _cancelDebounce();
      final state = _currentState;
      _currentState = GestureState.none;
      final remainingPointers = _activePointers.length;
      if (remainingPointers == 0) {
        _suppressOneFingerPan = false;
        _suppressTwoFingerScale = false;
      } else if (state == GestureState.twoFingerScale &&
          remainingPointers == 1) {
        _armDowngradeSuppression(
          suppressOneFinger: true,
          suppressTwoFinger: false,
        );
      } else if (state == GestureState.threeFingerVerticalDrag) {
        _armDowngradeSuppression(
          suppressOneFinger: remainingPointers == 1,
          suppressTwoFinger: remainingPointers == 2,
        );
      }
      switch (state) {
        case GestureState.oneFingerPan:
          debugPrint("OneFingerState.pan onEnd");
          onOneFingerPanEnd?.call(_getDragEndDetails(d));
          break;
        case GestureState.twoFingerScale:
          debugPrint("TwoFingerState.scale onEnd");
          onTwoFingerScaleEnd?.call(d);
          break;
        case GestureState.threeFingerVerticalDrag:
          debugPrint("ThreeFingerState.vertical onEnd");
          onThreeFingerVerticalDragEnd?.call(_getDragEndDetails(d));
          break;
        case GestureState.none:
          break;
      }
    };
  }

  DragUpdateDetails _getDragUpdateDetails(ScaleUpdateDetails d) =>
      DragUpdateDetails(
          globalPosition: d.focalPoint,
          localPosition: d.localFocalPoint,
          delta: d.focalPointDelta);

  DragEndDetails _getDragEndDetails(ScaleEndDetails d) =>
      DragEndDetails(velocity: d.velocity);

  @override
  void rejectGesture(int pointer) {
    _activePointers.remove(pointer);
    super.rejectGesture(pointer);
    _cancelDebounce();
    _suppressOneFingerPan = false;
    _suppressTwoFingerScale = false;
    switch (_currentState) {
      case GestureState.oneFingerPan:
        onOneFingerPanCancel?.call();
        break;
      case GestureState.twoFingerScale:
      case GestureState.threeFingerVerticalDrag:
      case GestureState.none:
        break;
    }
    _currentState = GestureState.none;
  }

  @override
  void dispose() {
    _cancelDebounce();
    super.dispose();
  }
}

class HoldTapMoveGestureRecognizer extends GestureRecognizer {
  HoldTapMoveGestureRecognizer({
    Object? debugOwner,
    Set<PointerDeviceKind>? supportedDevices,
    this.holdFirstTap = true,
    this.secondTapDragSlop,
  }) : super(
          debugOwner: debugOwner,
          supportedDevices: supportedDevices,
        );

  final bool holdFirstTap;
  final double? secondTapDragSlop;

  GestureDragStartCallback? onHoldDragStart;
  GestureDragUpdateCallback? onHoldDragUpdate;
  GestureDragDownCallback? onHoldDragDown;
  GestureDragCancelCallback? onHoldDragCancel;
  GestureDragEndCallback? onHoldDragEnd;

  bool _isStart = false;

  Timer? _firstTapUpTimer;
  Timer? _secondTapDownTimer;
  _TapTracker? _firstTap;
  _TapTracker? _heldFirstTap;
  _TapTracker? _secondTap;

  PointerDownEvent? _lastPointerDownEvent;

  final Map<int, _TapTracker> _trackers = <int, _TapTracker>{};

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (_firstTap == null) {
      switch (event.buttons) {
        case kPrimaryButton:
          if (onHoldDragStart == null &&
              onHoldDragUpdate == null &&
              onHoldDragCancel == null &&
              onHoldDragEnd == null) {
            return false;
          }
          break;
        default:
          return false;
      }
    }
    return super.isPointerAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_firstTap == null && _trackers.isNotEmpty) {
      // Simultaneous multi-finger touch is not a double-tap-and-hold gesture.
      _reset();
      return;
    }
    if (_firstTap != null) {
      if (!_firstTap!.isWithinGlobalTolerance(event, kDoubleTapSlop)) {
        // Ignore out-of-bounds second taps.
        return;
      } else if (!_firstTap!.hasElapsedMinTime() ||
          !_firstTap!.hasSameButton(event)) {
        // Restart when the second tap is too close to the first (touch screens
        // often detect touches intermittently), or when buttons mismatch.
        _reset();
        return _trackTap(event);
      } else if (onHoldDragDown != null) {
        invokeCallback<void>(
            'onHoldDragDown',
            () => onHoldDragDown!(DragDownDetails(
                globalPosition: event.position,
                localPosition: event.localPosition)));
      }
    }
    _trackTap(event);
  }

  void _trackTap(PointerDownEvent event) {
    _stopFirstTapUpTimer();
    _stopSecondTapDownTimer();
    final _TapTracker tracker = _TapTracker(
      event: event,
      entry: GestureBinding.instance.gestureArena.add(event.pointer, this),
      doubleTapMinTime: kDoubleTapMinTime,
      gestureSettings: gestureSettings,
    );
    _trackers[event.pointer] = tracker;
    _lastPointerDownEvent = event;
    tracker.startTrackingPointer(_handleEvent, event.transform);
  }

  void _handleEvent(PointerEvent event) {
    final _TapTracker? tracker = _trackers[event.pointer];
    if (tracker == null) return;
    if (event is PointerUpEvent) {
      if (_firstTap == null && _secondTap == null) {
        _registerFirstTap(tracker);
      } else if (_secondTap != null && event.pointer == _secondTap!.pointer) {
        _stopSecondTapDownTimer();
        final second = _secondTap!;
        final wasStarted = _isStart;
        _secondTap = null;
        _isStart = false;
        _trackers.remove(event.pointer);
        second.dispose();
        if (wasStarted) {
          _heldFirstTap?.resolveEntry(GestureDisposition.accepted);
          _heldFirstTap = null;
          second.resolveEntry(GestureDisposition.accepted);
          onHoldDragEnd?.call(DragEndDetails());
          _reset(notifyCancel: false);
        } else {
          second.resolveEntry(GestureDisposition.rejected);
          _reset(notifyCancel: false);
        }
      } else {
        _reject(tracker);
      }
    } else if (event is PointerDownEvent) {
      if (_firstTap != null && _secondTap == null) {
        _registerSecondTap(tracker);
      }
    } else if (event is PointerMoveEvent) {
      if (_secondTap != null && _secondTap!.pointer == event.pointer) {
        final dragSlop = secondTapDragSlop ?? kDoubleTapTouchSlop;
        if (!_isStart && !tracker.isWithinGlobalTolerance(event, dragSlop)) {
          _resolve();
        }
        if (_isStart && onHoldDragUpdate != null) {
          onHoldDragUpdate!(DragUpdateDetails(
              globalPosition: event.position,
              localPosition: event.localPosition,
              delta: event.delta));
        }
      } else if (!tracker.isWithinGlobalTolerance(event, kDoubleTapTouchSlop)) {
        _reject(tracker);
      }
    } else if (event is PointerCancelEvent) {
      _reject(tracker);
    }
  }

  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) {
    _TapTracker? tracker = _trackers[pointer];
    if (tracker == null && _firstTap != null && _firstTap!.pointer == pointer) {
      tracker = _firstTap;
    }
    if (tracker == null &&
        _heldFirstTap != null &&
        _heldFirstTap!.pointer == pointer) {
      tracker = _heldFirstTap;
    }
    if (tracker != null) {
      if (tracker.entryResolved) {
        return;
      }
      _reject(tracker);
    }
  }

  void _resolve() {
    if (_isStart) return;
    _stopSecondTapDownTimer();
    _heldFirstTap?.resolveEntry(GestureDisposition.accepted);
    _heldFirstTap?.dispose();
    _heldFirstTap = null;
    _firstTap?.resolveEntry(GestureDisposition.accepted);
    _firstTap?.dispose();
    _firstTap = null;
    _secondTap?.resolveEntry(GestureDisposition.accepted);
    _isStart = true;
    if (onHoldDragStart != null) {
      onHoldDragStart!(DragStartDetails(
        globalPosition: _lastPointerDownEvent?.position ?? Offset.zero,
        localPosition: _lastPointerDownEvent?.localPosition ?? Offset.zero,
        kind: _lastPointerDownEvent?.kind,
      ));
    }
  }

  void _reject(_TapTracker tracker) {
    try {
      final wasStarted = _isStart;
      _isStart = false;
      _stopFirstTapUpTimer();
      _stopSecondTapDownTimer();
      _trackers.remove(tracker.pointer);
      if (identical(tracker, _firstTap)) {
        _firstTap = null;
      }
      if (identical(tracker, _heldFirstTap)) {
        _heldFirstTap = null;
      }
      if (identical(tracker, _secondTap)) {
        _secondTap = null;
      }
      _freezeTracker(tracker);
      tracker.resolveEntry(GestureDisposition.rejected);
      tracker.dispose();
      if (wasStarted) {
        _checkCancel();
      }
      _reset(notifyCancel: false);
    } catch (e) {
      debugPrint("Failed to _reject:$e");
    }
  }

  @override
  void dispose() {
    _reset(notifyCancel: false);
    super.dispose();
  }

  void _reset({bool notifyCancel = true}) {
    final wasStarted = _isStart;
    _isStart = false;
    _stopFirstTapUpTimer();
    _stopSecondTapDownTimer();
    if (_heldFirstTap != null) {
      final t = _heldFirstTap!;
      _heldFirstTap = null;
      t.dispose();
      t.resolveEntry(GestureDisposition.rejected);
    }
    if (_firstTap != null) {
      final t = _firstTap!;
      _firstTap = null;
      t.dispose();
      t.resolveEntry(GestureDisposition.rejected);
    }
    if (_secondTap != null) {
      final t = _secondTap!;
      _secondTap = null;
      t.dispose();
      t.resolveEntry(GestureDisposition.rejected);
    }
    for (final tracker in _trackers.values.toList()) {
      tracker.dispose();
      tracker.resolveEntry(GestureDisposition.rejected);
    }
    _trackers.clear();
    _lastPointerDownEvent = null;
    if (notifyCancel && wasStarted) {
      _checkCancel();
    }
  }

  void _registerFirstTap(_TapTracker tracker) {
    _startFirstTapUpTimer();
    _freezeTracker(tracker);
    _trackers.remove(tracker.pointer);
    _firstTap = tracker;
    if (holdFirstTap) {
      GestureBinding.instance.gestureArena.hold(tracker.pointer);
    } else {
      tracker.resolveEntry(GestureDisposition.rejected);
    }
  }

  void _registerSecondTap(_TapTracker tracker) {
    if (_firstTap != null) {
      _stopFirstTapUpTimer();
      _freezeTracker(_firstTap!);
      _heldFirstTap = _firstTap;
      _firstTap = null;
    }

    _startSecondTapDownTimer();
    GestureBinding.instance.gestureArena.hold(tracker.pointer);

    _secondTap = tracker;
  }

  void _freezeTracker(_TapTracker tracker) {
    tracker.stopTrackingPointer(_handleEvent);
  }

  void _startFirstTapUpTimer() {
    _firstTapUpTimer ??=
        Timer(kDoubleTapTimeout, () => _reset(notifyCancel: false));
  }

  void _startSecondTapDownTimer() {
    _secondTapDownTimer ??= Timer(kDoubleTapTimeout, _resolve);
  }

  void _stopFirstTapUpTimer() {
    if (_firstTapUpTimer != null) {
      _firstTapUpTimer!.cancel();
      _firstTapUpTimer = null;
    }
  }

  void _stopSecondTapDownTimer() {
    if (_secondTapDownTimer != null) {
      _secondTapDownTimer!.cancel();
      _secondTapDownTimer = null;
    }
  }

  void _checkCancel() {
    if (onHoldDragCancel != null) {
      invokeCallback<void>('onHoldDragCancel', onHoldDragCancel!);
    }
  }

  @override
  String get debugDescription => 'double tap';
}

class DoubleFinerTapGestureRecognizer extends GestureRecognizer {
  DoubleFinerTapGestureRecognizer({
    Object? debugOwner,
    Set<PointerDeviceKind>? supportedDevices,
  }) : super(
          debugOwner: debugOwner,
          supportedDevices: supportedDevices,
        );

  GestureTapDownCallback? onDoubleFinerTapDown;
  GestureTapDownCallback? onDoubleFinerTap;
  GestureTapCancelCallback? onDoubleFinerTapCancel;

  Timer? _firstTapTimer;
  PointerDownEvent? _lastPointerDownEvent;
  bool _cancelled = false;

  final Set<int> _downPointers = <int>{};
  final Set<int> _seenPointers = <int>{};
  final Set<int> _upPointers = <int>{};
  final Map<int, _TapTracker> _trackers = <int, _TapTracker>{};

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (_seenPointers.isEmpty) {
      switch (event.buttons) {
        case kPrimaryButton:
          if (onDoubleFinerTapDown == null &&
              onDoubleFinerTap == null &&
              onDoubleFinerTapCancel == null) {
            return false;
          }
          break;
        default:
          return false;
      }
    } else if (_seenPointers.length >= 2) {
      // A third pointer invalidates a two-finger tap sequence.
      _rejectAll(notifyCancel: true);
      return false;
    }
    return super.isPointerAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_cancelled || _seenPointers.length >= 2) {
      final entry =
          GestureBinding.instance.gestureArena.add(event.pointer, this);
      entry.resolve(GestureDisposition.rejected);
      _rejectAll(notifyCancel: _seenPointers.isNotEmpty);
      return;
    }
    if (_seenPointers.length == 1 && _downPointers.isEmpty) {
      // First pointer lifted before second touched down: cannot be simultaneous.
      _reset();
    }
    _lastPointerDownEvent = event;
    if (_seenPointers.isEmpty) {
      _startFirstTapDownTimer();
    } else if (onDoubleFinerTapDown != null) {
      final TapDownDetails details = TapDownDetails(
        globalPosition: event.position,
        localPosition: event.localPosition,
        kind: getKindForPointer(event.pointer),
      );
      invokeCallback<void>(
          'onDoubleFinerTapDown', () => onDoubleFinerTapDown!(details));
    }
    _downPointers.add(event.pointer);
    _seenPointers.add(event.pointer);
    _trackTap(event);
  }

  void _trackTap(PointerDownEvent event) {
    final _TapTracker tracker = _TapTracker(
      event: event,
      entry: GestureBinding.instance.gestureArena.add(event.pointer, this),
      doubleTapMinTime: kDoubleTapMinTime,
      gestureSettings: gestureSettings,
    );
    _trackers[event.pointer] = tracker;
    tracker.startTrackingPointer(_handleEvent, event.transform);
    GestureBinding.instance.gestureArena.hold(tracker.pointer);
  }

  void _handleEvent(PointerEvent event) {
    final _TapTracker? tracker = _trackers[event.pointer];
    if (tracker == null) return;
    if (event is PointerUpEvent) {
      _downPointers.remove(tracker.pointer);
      _upPointers.add(tracker.pointer);
      if (_seenPointers.length < 2) {
        // Sequential single-finger tap must not accumulate across lifts.
        _rejectAll(notifyCancel: true);
        return;
      }
      if (!_cancelled &&
          _seenPointers.length == 2 &&
          _upPointers.length == 2 &&
          _downPointers.isEmpty) {
        _resolve();
      }
    } else if (event is PointerMoveEvent) {
      if (!tracker.isWithinGlobalTolerance(event, kDoubleTapTouchSlop)) {
        _rejectAll(notifyCancel: true);
      }
    } else if (event is PointerCancelEvent) {
      _rejectAll(notifyCancel: true);
    }
  }

  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) {
    if (_trackers.containsKey(pointer) || _seenPointers.contains(pointer)) {
      _rejectAll(notifyCancel: true);
    }
  }

  void _rejectAll({bool notifyCancel = false}) {
    final hadActive = notifyCancel && !_cancelled && _seenPointers.isNotEmpty;
    _cancelled = true;
    _stopFirstTapUpTimer();
    final trackers = _trackers.values.toList();
    _trackers.clear();
    _downPointers.clear();
    _seenPointers.clear();
    _upPointers.clear();
    _lastPointerDownEvent = null;
    for (final tracker in trackers) {
      tracker.dispose();
      tracker.resolveEntry(GestureDisposition.rejected);
    }
    _cancelled = false;
    if (hadActive) {
      _checkCancel();
    }
  }

  @override
  void dispose() {
    _reset();
    super.dispose();
  }

  void _reset() {
    _stopFirstTapUpTimer();
    final trackers = _trackers.values.toList();
    _trackers.clear();
    _downPointers.clear();
    _seenPointers.clear();
    _upPointers.clear();
    _lastPointerDownEvent = null;
    _cancelled = false;
    for (final tracker in trackers) {
      tracker.dispose();
      tracker.resolveEntry(GestureDisposition.rejected);
    }
  }

  void _startFirstTapDownTimer() {
    _firstTapTimer ??= Timer(kDoubleTapTimeout, _timeoutCheck);
  }

  void _stopFirstTapUpTimer() {
    _firstTapTimer?.cancel();
    _firstTapTimer = null;
  }

  void _timeoutCheck() {
    _firstTapTimer = null;
    if (!_cancelled &&
        _seenPointers.length == 2 &&
        _upPointers.length == 2 &&
        _downPointers.isEmpty) {
      _resolve();
    } else {
      _rejectAll(notifyCancel: _seenPointers.isNotEmpty);
    }
  }

  void _resolve() {
    _stopFirstTapUpTimer();
    final downEvent = _lastPointerDownEvent;
    final trackers = _trackers.values.toList();
    _trackers.clear();
    _reset();
    for (final value in trackers) {
      value.dispose();
      value.resolveEntry(GestureDisposition.accepted);
    }
    if (onDoubleFinerTap != null) {
      invokeCallback<void>(
        'onDoubleFinerTap',
        () => onDoubleFinerTap!(TapDownDetails(
          globalPosition: downEvent?.position ?? Offset.zero,
          localPosition: downEvent?.localPosition ?? Offset.zero,
          kind: downEvent?.kind,
        )),
      );
    }
  }

  void _checkCancel() {
    if (onDoubleFinerTapCancel != null) {
      invokeCallback<void>('onDoubleFinerTapCancel', onDoubleFinerTapCancel!);
    }
  }

  @override
  String get debugDescription => 'double tap';
}

/// TapTracker helps track individual tap sequences as part of a
/// larger gesture.
class _TapTracker {
  _TapTracker({
    required PointerDownEvent event,
    required this.entry,
    required Duration doubleTapMinTime,
    required this.gestureSettings,
  })  : pointer = event.pointer,
        _initialGlobalPosition = event.position,
        initialButtons = event.buttons,
        _doubleTapMinTimeCountdown =
            _CountdownZoned(duration: doubleTapMinTime);

  final DeviceGestureSettings? gestureSettings;
  final int pointer;
  final GestureArenaEntry entry;
  final Offset _initialGlobalPosition;
  final int initialButtons;
  final _CountdownZoned _doubleTapMinTimeCountdown;

  bool _isTrackingPointer = false;
  PointerRoute? _route;
  bool _entryResolved = false;

  bool get entryResolved => _entryResolved;

  void resolveEntry(GestureDisposition disposition) {
    if (_entryResolved) return;
    _entryResolved = true;
    entry.resolve(disposition);
  }

  void startTrackingPointer(PointerRoute route, Matrix4? transform) {
    if (!_isTrackingPointer) {
      _isTrackingPointer = true;
      _route = route;
      GestureBinding.instance.pointerRouter.addRoute(pointer, route, transform);
    }
  }

  void stopTrackingPointer(PointerRoute route) {
    if (_isTrackingPointer) {
      _isTrackingPointer = false;
      _route = null;
      GestureBinding.instance.pointerRouter.removeRoute(pointer, route);
    }
  }

  void dispose() {
    _doubleTapMinTimeCountdown.cancel();
    if (_route != null) {
      stopTrackingPointer(_route!);
    }
  }

  bool isWithinGlobalTolerance(PointerEvent event, double tolerance) {
    final Offset offset = event.position - _initialGlobalPosition;
    return offset.distance <= tolerance;
  }

  bool hasElapsedMinTime() {
    return _doubleTapMinTimeCountdown.timeout;
  }

  bool hasSameButton(PointerDownEvent event) {
    return event.buttons == initialButtons;
  }
}

/// CountdownZoned tracks whether the specified duration has elapsed since
/// creation, honoring [Zone].
class _CountdownZoned {
  _CountdownZoned({required Duration duration}) {
    _timer = Timer(duration, _onTimeout);
  }

  Timer? _timer;
  bool _timeout = false;

  bool get timeout => _timeout;

  void _onTimeout() {
    _timer = null;
    _timeout = true;
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}

RawGestureDetector getMixinGestureDetector({
  Widget? child,
  GestureTapUpCallback? onTapUp,
  GestureTapDownCallback? onDoubleTapDown,
  GestureDoubleTapCallback? onDoubleTap,
  GestureLongPressDownCallback? onLongPressDown,
  GestureLongPressCallback? onLongPress,
  GestureDragStartCallback? onHoldDragStart,
  GestureDragUpdateCallback? onHoldDragUpdate,
  GestureDragCancelCallback? onHoldDragCancel,
  GestureDragEndCallback? onHoldDragEnd,
  GestureTapDownCallback? onDoubleFinerTap,
  GestureDragStartCallback? onOneFingerPanStart,
  GestureDragUpdateCallback? onOneFingerPanUpdate,
  GestureDragEndCallback? onOneFingerPanEnd,
  GestureDragCancelCallback? onOneFingerPanCancel,
  GestureScaleUpdateCallback? onTwoFingerScaleUpdate,
  GestureScaleEndCallback? onTwoFingerScaleEnd,
  GestureDragUpdateCallback? onThreeFingerVerticalDragUpdate,
}) {
  return RawGestureDetector(
      child: child,
      gestures: <Type, GestureRecognizerFactory>{
        // Official
        TapGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                () => TapGestureRecognizer(), (instance) {
          instance.onTapUp = onTapUp;
        }),
        DoubleTapGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
                () => DoubleTapGestureRecognizer(), (instance) {
          instance
            ..onDoubleTapDown = onDoubleTapDown
            ..onDoubleTap = onDoubleTap;
        }),
        LongPressGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(), (instance) {
          instance
            ..onLongPressDown = onLongPressDown
            ..onLongPress = onLongPress;
        }),
        // Customized
        HoldTapMoveGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<HoldTapMoveGestureRecognizer>(
                () => HoldTapMoveGestureRecognizer(),
                (instance) => instance
                  ..onHoldDragStart = onHoldDragStart
                  ..onHoldDragUpdate = onHoldDragUpdate
                  ..onHoldDragCancel = onHoldDragCancel
                  ..onHoldDragEnd = onHoldDragEnd),
        DoubleFinerTapGestureRecognizer: GestureRecognizerFactoryWithHandlers<
                DoubleFinerTapGestureRecognizer>(
            () => DoubleFinerTapGestureRecognizer(), (instance) {
          instance.onDoubleFinerTap = onDoubleFinerTap;
        }),
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
                () => CustomTouchGestureRecognizer(), (instance) {
          instance
            ..onOneFingerPanStart = onOneFingerPanStart
            ..onOneFingerPanUpdate = onOneFingerPanUpdate
            ..onOneFingerPanEnd = onOneFingerPanEnd
            ..onOneFingerPanCancel = onOneFingerPanCancel
            ..onTwoFingerScaleUpdate = onTwoFingerScaleUpdate
            ..onTwoFingerScaleEnd = onTwoFingerScaleEnd
            ..onThreeFingerVerticalDragUpdate = onThreeFingerVerticalDragUpdate;
        }),
      });
}
