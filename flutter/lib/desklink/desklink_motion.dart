import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shared motion timing and easing tokens for DeskLink Design System 2.0.
class DeskLinkMotion {
  DeskLinkMotion._();

  static const Duration fast = Duration(milliseconds: 120);
  static const Duration standard = Duration(milliseconds: 200);
  static const Duration emphasized = Duration(milliseconds: 280);
  static const Duration dialogEnter = Duration(milliseconds: 180);
  static const Duration dialogExit = Duration(milliseconds: 130);
  static const Duration toastEnter = Duration(milliseconds: 180);
  static const Duration toastExit = Duration(milliseconds: 140);
  static const Duration crossFade = Duration(milliseconds: 160);
  static const Duration stageFadeOut = Duration(milliseconds: 220);
  static const Duration routeSlide = Duration(milliseconds: 240);

  static const Curve easeOut = Curves.easeOutCubic;
  static const Curve easeIn = Curves.easeInCubic;
  static const Curve easeInOut = Curves.easeInOutCubic;

  /// Returns [Duration.zero] when accessibility reduced-motion is active.
  static Duration effectiveDuration(BuildContext context, Duration duration) {
    final disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return disableAnimations ? Duration.zero : duration;
  }
}

/// Safe haptic feedback helpers that never throw on desktop or in minimal tests.
class DeskLinkHaptics {
  DeskLinkHaptics._();

  static bool get _supportsHaptics =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static Future<void> selection() async {
    if (!_supportsHaptics) return;
    try {
      await HapticFeedback.selectionClick();
    } catch (_) {}
  }

  static Future<void> light() async {
    if (!_supportsHaptics) return;
    try {
      await HapticFeedback.lightImpact();
    } catch (_) {}
  }

  static Future<void> medium() async {
    if (!_supportsHaptics) return;
    try {
      await HapticFeedback.mediumImpact();
    } catch (_) {}
  }
}

/// Subtle press-scale feedback wrapper (`0.975` over [DeskLinkMotion.fast])
/// using a passive [Listener] so child tap/gesture detectors never conflict.
class DeskLinkPressScale extends StatefulWidget {
  final Widget child;
  final bool enabled;
  final double scale;
  final Duration duration;
  final Curve curve;

  const DeskLinkPressScale({
    super.key,
    required this.child,
    this.enabled = true,
    this.scale = 0.975,
    this.duration = DeskLinkMotion.fast,
    this.curve = DeskLinkMotion.easeOut,
  });

  @override
  State<DeskLinkPressScale> createState() => _DeskLinkPressScaleState();
}

class _DeskLinkPressScaleState extends State<DeskLinkPressScale> {
  int? _activePointer;
  bool _pressed = false;

  @override
  void didUpdateWidget(covariant DeskLinkPressScale oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _pressed) {
      _activePointer = null;
      _pressed = false;
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (!widget.enabled || _activePointer != null) return;
    setState(() {
      _activePointer = event.pointer;
      _pressed = true;
    });
  }

  void _handlePointerEnd(int pointer) {
    if (_activePointer != pointer) return;
    setState(() {
      _activePointer = null;
      _pressed = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handlePointerDown,
      onPointerUp: (event) => _handlePointerEnd(event.pointer),
      onPointerCancel: (event) => _handlePointerEnd(event.pointer),
      child: AnimatedScale(
        scale: (widget.enabled && _pressed) ? widget.scale : 1.0,
        duration: DeskLinkMotion.effectiveDuration(context, widget.duration),
        curve: widget.curve,
        child: widget.child,
      ),
    );
  }
}

/// Smooth 240ms horizontal slide + fade page route transition.
class DeskLinkSlideFadeRoute<T> extends PageRouteBuilder<T> {
  final WidgetBuilder builder;

  DeskLinkSlideFadeRoute({
    required this.builder,
    super.settings,
    super.maintainState = true,
    super.fullscreenDialog = false,
    Duration transitionDuration = DeskLinkMotion.routeSlide,
    Duration reverseTransitionDuration = DeskLinkMotion.standard,
    Offset beginOffset = const Offset(0.06, 0.0),
  }) : super(
          transitionDuration: transitionDuration,
          reverseTransitionDuration: reverseTransitionDuration,
          pageBuilder: (context, animation, secondaryAnimation) =>
              builder(context),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
              return child;
            }
            final curve = animation.status == AnimationStatus.reverse
                ? DeskLinkMotion.easeIn
                : DeskLinkMotion.easeOut;
            final curved = animation.drive(CurveTween(curve: curve));
            final slide = animation.drive(
              Tween<Offset>(begin: beginOffset, end: Offset.zero)
                  .chain(CurveTween(curve: curve)),
            );
            return FadeTransition(
              opacity: curved,
              child: SlideTransition(
                position: slide,
                child: child,
              ),
            );
          },
        );
}

/// 180ms `0.95 -> 1.0` scale + fade transition widget for modals and overlays.
///
/// Accepts an external route [animation], or plays automatically on mount when
/// [animation] is omitted.
class DeskLinkDialogTransition extends StatefulWidget {
  final Widget child;
  final Animation<double>? animation;
  final Duration duration;
  final double beginScale;
  final Curve curve;

  const DeskLinkDialogTransition({
    super.key,
    required this.child,
    this.animation,
    this.duration = DeskLinkMotion.dialogEnter,
    this.beginScale = 0.95,
    this.curve = DeskLinkMotion.easeOut,
  });

  @override
  State<DeskLinkDialogTransition> createState() =>
      _DeskLinkDialogTransitionState();
}

class _DeskLinkDialogTransitionState extends State<DeskLinkDialogTransition>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void initState() {
    super.initState();
    if (widget.animation == null) {
      _controller = AnimationController(
        vsync: this,
        duration: widget.duration,
      )..forward();
    }
  }

  @override
  void didUpdateWidget(covariant DeskLinkDialogTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animation == null && _controller == null) {
      _controller = AnimationController(
        vsync: this,
        duration: widget.duration,
      )..forward();
    } else if (widget.animation != null && _controller != null) {
      _controller!.dispose();
      _controller = null;
    } else if (_controller != null && oldWidget.duration != widget.duration) {
      _controller!.duration = widget.duration;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      return widget.child;
    }

    final raw = widget.animation ?? _controller!;
    final effectiveCurve = raw.status == AnimationStatus.reverse
        ? DeskLinkMotion.easeIn
        : widget.curve;
    final opacity = raw.drive(CurveTween(curve: effectiveCurve));
    final scale = raw.drive(
      Tween<double>(begin: widget.beginScale, end: 1.0)
          .chain(CurveTween(curve: effectiveCurve)),
    );

    return FadeTransition(
      opacity: opacity,
      child: ScaleTransition(
        scale: scale,
        child: widget.child,
      ),
    );
  }
}
