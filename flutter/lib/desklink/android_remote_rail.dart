import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/desklink/desklink_control_center.dart'
    show DeskLinkResolutionOption;
import 'package:flutter_hbb/desklink/desklink_motion.dart';
import 'package:flutter_hbb/desklink/desklink_quality_presets.dart';
import 'package:flutter_hbb/desklink/desklink_tailscale.dart';

const double kAndroidRemoteRailWidth = 68.0;
const double kAndroidRemoteRailEdgeOverhang = 0.0;
const double kAndroidKeyboardAccessoryHeight = 44.0;
const double kAndroidRailMinTouchTarget = 44.0;
const double kAndroidRailItemMinHeight = 56.0;
const double kAndroidDrawerInterruptGuardGap = 12.0;

const Color _kRailBg = Color(0xFF000000);
const Color _kRailActiveFill = Color(0xFF25272C);
const Color _kPullTabBg = Color(0xCC2C2E35);
const Color _kPullTabGrabBar = Color(0x99FFFFFF);
const Color _kDrawerBg = Color(0xF025272C);
const Color _kCardBg = Color(0xFF54565D);
const Color _kTrackBg = Color(0xFF383A40);
const Color _kAccentBlue = Color(0xFF3B82F6);
const Color _kAccessoryBg = Color(0xFF1A1C20);
const Color _kKeycapNormalBg = Color(0xFF34373F);
const Color _kKeycapFuncBg = Color(0xFF272930);
const Color _kInkPrimary = Color(0xFFFFFFFF);
const Color _kInkPrimarySoft = Color(0xFFF3F4F6);
const Color _kInkSecondary = Color(0xFFB0B4BE);
const Color _kHealthyGreen = Color(0xFF34D399);
const Color _kWarnAmber = Color(0xFFF59E0B);
const Color _kScrim = Color(0x66000000);

/// Optional secondary navigation item when controlling another Android peer.
class AndroidPeerNavAction {
  final String label;
  final IconData icon;
  final VoidCallback onTap;

  const AndroidPeerNavAction({
    required this.label,
    required this.icon,
    required this.onTap,
  });
}

/// Minimalist right-docked pure-black control rail for Android remote sessions.
class AndroidRemoteRail extends StatefulWidget {
  static const Key railContainerKey = ValueKey('android-remote-rail');
  static const Key expandTabKey = ValueKey('android-remote-rail-expand-tab');

  final bool collapsed;
  final ValueChanged<bool> onCollapsedChanged;
  final bool operationsOpen;
  final bool keyboardVisible;
  final bool touchMode;
  final bool canToggleTouchMode;
  final bool hasArmedModifiers;
  final VoidCallback onOpenOperations;
  final VoidCallback? onToggleKeyboard;
  final VoidCallback? onShowDesktop;
  final VoidCallback? onShowAllWindows;
  final VoidCallback? onToggleTouchMode;

  const AndroidRemoteRail({
    super.key,
    required this.collapsed,
    required this.onCollapsedChanged,
    this.operationsOpen = false,
    this.keyboardVisible = false,
    this.touchMode = false,
    this.canToggleTouchMode = true,
    this.hasArmedModifiers = false,
    required this.onOpenOperations,
    this.onToggleKeyboard,
    this.onShowDesktop,
    this.onShowAllWindows,
    this.onToggleTouchMode,
  });

  @override
  State<AndroidRemoteRail> createState() => _AndroidRemoteRailState();
}

class _AndroidRemoteRailState extends State<AndroidRemoteRail> {
  final GlobalKey _expandTabBoundsKey = GlobalKey();
  bool _exclusionScheduled = false;
  String? _lastExclusionSignature;
  Size? _lastLayoutSize;
  EdgeInsets? _lastSafePadding;
  double _collapseOriginX = 0.0;
  double _collapseCurrentX = 0.0;
  double _expandOriginX = 0.0;
  double _expandCurrentX = 0.0;
  bool _pullTabPressed = false;

  @override
  void initState() {
    super.initState();
    _scheduleExclusionSync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final safePadding = MediaQuery.paddingOf(context);
    if (_lastSafePadding != safePadding) {
      _lastSafePadding = safePadding;
      _scheduleExclusionSync();
    }
  }

  @override
  void didUpdateWidget(covariant AndroidRemoteRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.collapsed != widget.collapsed) {
      if (!widget.collapsed && _pullTabPressed) {
        _pullTabPressed = false;
      }
      _scheduleExclusionSync();
    }
  }

  @override
  void dispose() {
    if (!kIsWeb && Platform.isAndroid && _lastExclusionSignature != '') {
      unawaited(_pushExclusionRects(const <Map<String, int>>[]));
    }
    super.dispose();
  }

  void _scheduleExclusionSync() {
    if (kIsWeb || !Platform.isAndroid || _exclusionScheduled) return;
    _exclusionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _exclusionScheduled = false;
      if (!mounted) return;
      if (!widget.collapsed) {
        if (_lastExclusionSignature != '') {
          _lastExclusionSignature = '';
          unawaited(_pushExclusionRects(const <Map<String, int>>[]));
        }
        return;
      }
      final box =
          _expandTabBoundsKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final topLeft = box.localToGlobal(Offset.zero);
      final rect = <String, int>{
        'left': (topLeft.dx * dpr).floor(),
        'top': (topLeft.dy * dpr).floor(),
        'right': ((topLeft.dx + box.size.width) * dpr).ceil(),
        'bottom': ((topLeft.dy + box.size.height) * dpr).ceil(),
      };
      final sig =
          '${rect['left']},${rect['top']},${rect['right']},${rect['bottom']}';
      if (sig != _lastExclusionSignature) {
        _lastExclusionSignature = sig;
        unawaited(_pushExclusionRects(<Map<String, int>>[rect]));
      }
    });
  }

  Future<void> _pushExclusionRects(List<Map<String, int>> rects) async {
    try {
      await kDeskLinkNetworkChannel.invokeMethod<bool>(
        'setGestureExclusionRects',
        <String, dynamic>{'rects': rects},
      );
    } on MissingPluginException {
      // Ignore in tests or unbundled runners.
    } on PlatformException {
      // Ignore older API levels without exclusion support.
    } catch (_) {}
  }

  void _handleRailDragDown(DragDownDetails details) {
    _collapseOriginX = details.globalPosition.dx;
    _collapseCurrentX = _collapseOriginX;
  }

  void _handleRailDragStart(DragStartDetails details) {
    _collapseCurrentX = details.globalPosition.dx;
  }

  void _handleRailDragUpdate(DragUpdateDetails details) {
    _collapseCurrentX = details.globalPosition.dx;
  }

  void _handleRailDragEnd(DragEndDetails details) {
    final totalDx = _collapseCurrentX - _collapseOriginX;
    final velocity = details.primaryVelocity ?? 0.0;
    if (totalDx > 24.0 || velocity > 240.0) {
      unawaited(DeskLinkHaptics.selection());
      widget.onCollapsedChanged(true);
    }
    _collapseOriginX = 0.0;
    _collapseCurrentX = 0.0;
  }

  void _handleExpandDragDown(DragDownDetails details) {
    _expandOriginX = details.globalPosition.dx;
    _expandCurrentX = _expandOriginX;
  }

  void _handleExpandDragStart(DragStartDetails details) {
    _expandCurrentX = details.globalPosition.dx;
  }

  void _handleExpandDragUpdate(DragUpdateDetails details) {
    _expandCurrentX = details.globalPosition.dx;
  }

  void _handleExpandDragEnd(DragEndDetails details) {
    final totalDx = _expandCurrentX - _expandOriginX;
    final velocity = details.primaryVelocity ?? 0.0;
    if (totalDx < -20.0 || velocity < -200.0) {
      unawaited(DeskLinkHaptics.selection());
      widget.onCollapsedChanged(false);
    }
    _expandOriginX = 0.0;
    _expandCurrentX = 0.0;
  }

  @override
  Widget build(BuildContext context) {
    final railDuration = DeskLinkMotion.effectiveDuration(
      context,
      DeskLinkMotion.stageFadeOut,
    );
    final railCurve =
        widget.collapsed ? DeskLinkMotion.easeIn : DeskLinkMotion.easeOut;
    final rightCutout = MediaQuery.paddingOf(context).right;
    final innerRightMargin =
        rightCutout > 0.0 ? math.min(rightCutout, 8.0) : 0.0;

    return SizedBox(
      width: kAndroidRemoteRailWidth,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final layoutSize = constraints.biggest;
          if (_lastLayoutSize != layoutSize) {
            _lastLayoutSize = layoutSize;
            _scheduleExclusionSync();
          }
          return ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ExcludeSemantics(
                  excluding: widget.collapsed,
                  child: IgnorePointer(
                    ignoring: widget.collapsed,
                    child: AnimatedSlide(
                      offset: widget.collapsed
                          ? const Offset(1.0, 0.0)
                          : Offset.zero,
                      duration: railDuration,
                      curve: railCurve,
                      child: AnimatedOpacity(
                        opacity: widget.collapsed ? 0.0 : 1.0,
                        duration: railDuration,
                        curve: railCurve,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            dragStartBehavior: DragStartBehavior.down,
                            onTap: () {},
                            onHorizontalDragDown: _handleRailDragDown,
                            onHorizontalDragStart: _handleRailDragStart,
                            onHorizontalDragUpdate: _handleRailDragUpdate,
                            onHorizontalDragEnd: _handleRailDragEnd,
                            child: Container(
                              key: AndroidRemoteRail.railContainerKey,
                              width: kAndroidRemoteRailWidth,
                              color: _kRailBg,
                              child: Padding(
                                padding: EdgeInsets.only(right: innerRightMargin),
                                child: _buildRailItems(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (widget.collapsed)
                  Align(
                    alignment: Alignment.centerRight,
                    child: _buildCollapsedPullTab(railDuration),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildRailItems() {
    final items = <Widget>[
      _RailActionItem(
        label: '操作',
        active: widget.operationsOpen,
        icon: Stack(
          clipBehavior: Clip.none,
          children: [
            const _RailOperationsIcon(color: _kInkPrimary),
            if (widget.hasArmedModifiers)
              Positioned(
                top: -2,
                right: -3,
                child: Container(
                  width: 6.5,
                  height: 6.5,
                  decoration: const BoxDecoration(
                    color: _kAccentBlue,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
          ],
        ),
        onTap: widget.onOpenOperations,
      ),
      _RailActionItem(
        label: '键盘',
        active: widget.keyboardVisible,
        icon: const _RailKeyboardIcon(color: _kInkPrimary),
        onTap: widget.onToggleKeyboard,
      ),
      _RailActionItem(
        label: '显示桌面',
        icon: const _RailDesktopIcon(color: _kInkPrimary),
        onTap: widget.onShowDesktop,
      ),
      _RailActionItem(
        label: '展示所有\n窗口',
        icon: const _RailAllWindowsIcon(color: _kInkPrimary),
        onTap: widget.onShowAllWindows,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final needsScroll =
            constraints.maxHeight < kAndroidRailItemMinHeight * items.length + 12;
        if (needsScroll) {
          return SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: items,
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              for (final item in items) Expanded(child: item),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCollapsedPullTab(Duration railDuration) {
    final pressDuration =
        DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.fast);

    return Tooltip(
      message: '展开侧栏',
      child: GestureDetector(
        key: AndroidRemoteRail.expandTabKey,
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onTapDown: (_) {
          if (!_pullTabPressed) {
            setState(() => _pullTabPressed = true);
          }
        },
        onTapUp: (_) {
          if (_pullTabPressed) {
            setState(() => _pullTabPressed = false);
          }
        },
        onTapCancel: () {
          if (_pullTabPressed) {
            setState(() => _pullTabPressed = false);
          }
        },
        onTap: () {
          unawaited(DeskLinkHaptics.selection());
          widget.onCollapsedChanged(false);
        },
        onHorizontalDragDown: _handleExpandDragDown,
        onHorizontalDragStart: _handleExpandDragStart,
        onHorizontalDragUpdate: _handleExpandDragUpdate,
        onHorizontalDragEnd: _handleExpandDragEnd,
        child: SizedBox(
          key: _expandTabBoundsKey,
          width: 44.0,
          height: 56.0,
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0.0, end: 1.0),
            duration: railDuration,
            curve: DeskLinkMotion.easeOut,
            builder: (context, t, child) => Opacity(
              opacity: t,
              child: FractionalTranslation(
                translation: Offset((1.0 - t) * 0.45, 0.0),
                child: child,
              ),
            ),
            child: Align(
              alignment: Alignment.centerRight,
              child: AnimatedScale(
                scale: _pullTabPressed ? 0.92 : 1.0,
                duration: pressDuration,
                curve: DeskLinkMotion.easeOut,
                child: AnimatedContainer(
                  duration: pressDuration,
                  curve: DeskLinkMotion.easeOut,
                  width: _pullTabPressed ? 16.0 : 14.0,
                  height: 48.0,
                  decoration: BoxDecoration(
                    color: _pullTabPressed
                        ? const Color(0xE6383B44)
                        : _kPullTabBg,
                    borderRadius: const BorderRadius.horizontal(
                      left: Radius.circular(8.0),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: AnimatedContainer(
                    duration: pressDuration,
                    curve: DeskLinkMotion.easeOut,
                    width: 3.0,
                    height: _pullTabPressed ? 24.0 : 20.0,
                    decoration: BoxDecoration(
                      color:
                          _pullTabPressed ? _kInkPrimary : _kPullTabGrabBar,
                      borderRadius: BorderRadius.circular(1.5),
                    ),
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

class _RailActionItem extends StatelessWidget {
  final String label;
  final Widget icon;
  final bool active;
  final VoidCallback? onTap;

  const _RailActionItem({
    required this.label,
    required this.icon,
    this.active = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final animDuration =
        DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.crossFade);
    return Opacity(
      opacity: enabled ? 1.0 : 0.36,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: enabled
              ? () {
                  unawaited(DeskLinkHaptics.selection());
                  onTap!();
                }
              : null,
          borderRadius: BorderRadius.circular(10.0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: kAndroidRailMinTouchTarget,
              minHeight: kAndroidRailItemMinHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 4.0),
              child: Center(
                child: DeskLinkPressScale(
                  enabled: enabled,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 56.0),
                    child: AnimatedContainer(
                      duration: animDuration,
                      curve: DeskLinkMotion.easeOut,
                      padding: const EdgeInsets.symmetric(vertical: 7.0),
                      decoration: BoxDecoration(
                        color: active ? _kRailActiveFill : Colors.transparent,
                        borderRadius: BorderRadius.circular(10.0),
                      ),
                      child: SizedBox(
                        width: double.infinity,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 2.0),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  icon,
                                  const SizedBox(height: 5.0),
                                  Text(
                                    label,
                                    textAlign: TextAlign.center,
                                    maxLines: 2,
                                    style: TextStyle(
                                      color: active
                                          ? _kInkPrimary
                                          : _kInkPrimarySoft,
                                      fontSize: 11.0,
                                      height: 1.2,
                                      fontWeight: active
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Positioned(
                              left: 0.0,
                              top: 10.0,
                              bottom: 10.0,
                              child: AnimatedContainer(
                                duration: animDuration,
                                curve: DeskLinkMotion.easeOut,
                                width: 2.0,
                                decoration: BoxDecoration(
                                  color: active
                                      ? _kAccentBlue
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(1.0),
                                ),
                              ),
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
        ),
      ),
    );
  }
}

class _RailOperationsIcon extends StatelessWidget {
  final Color color;

  const _RailOperationsIcon({required this.color});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size(24.0, 24.0),
      painter: _RailOperationsIconPainter(color),
    );
  }
}

class _RailOperationsIconPainter extends CustomPainter {
  final Color color;

  const _RailOperationsIconPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final topTrack = RRect.fromRectAndRadius(
      const Rect.fromLTWH(2.5, 4.2, 19.0, 6.2),
      const Radius.circular(3.1),
    );
    final bottomTrack = RRect.fromRectAndRadius(
      const Rect.fromLTWH(2.5, 13.6, 19.0, 6.2),
      const Radius.circular(3.1),
    );
    canvas.drawRRect(topTrack, stroke);
    canvas.drawRRect(bottomTrack, stroke);

    final knob = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    canvas.drawCircle(const Offset(18.0, 7.3), 1.65, knob);
    canvas.drawCircle(const Offset(6.0, 16.7), 1.65, knob);
  }

  @override
  bool shouldRepaint(covariant _RailOperationsIconPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _RailKeyboardIcon extends StatelessWidget {
  final Color color;

  const _RailKeyboardIcon({required this.color});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size(24.0, 24.0),
      painter: _RailKeyboardIconPainter(color),
    );
  }
}

class _RailKeyboardIconPainter extends CustomPainter {
  final Color color;

  const _RailKeyboardIconPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final body = RRect.fromRectAndRadius(
      const Rect.fromLTWH(2.2, 4.8, 19.6, 14.4),
      const Radius.circular(2.6),
    );
    canvas.drawRRect(body, stroke);

    final dot = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    for (final x in const [6.2, 10.0, 14.0, 17.8]) {
      canvas.drawCircle(Offset(x, 8.8), 0.9, dot);
      canvas.drawCircle(Offset(x, 12.0), 0.9, dot);
    }
    canvas.drawLine(const Offset(7.2, 15.6), const Offset(16.8, 15.6), stroke);
  }

  @override
  bool shouldRepaint(covariant _RailKeyboardIconPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _RailDesktopIcon extends StatelessWidget {
  final Color color;

  const _RailDesktopIcon({required this.color});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size(24.0, 24.0),
      painter: _RailDesktopIconPainter(color),
    );
  }
}

class _RailDesktopIconPainter extends CustomPainter {
  final Color color;

  const _RailDesktopIconPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final screen = RRect.fromRectAndRadius(
      const Rect.fromLTWH(2.4, 3.8, 19.2, 13.0),
      const Radius.circular(2.4),
    );
    canvas.drawRRect(screen, stroke);

    final dot = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    canvas.drawCircle(const Offset(6.2, 7.6), 0.95, dot);
    canvas.drawCircle(const Offset(6.2, 11.0), 0.95, dot);

    canvas.drawLine(const Offset(8.0, 20.0), const Offset(16.0, 20.0), stroke);
  }

  @override
  bool shouldRepaint(covariant _RailDesktopIconPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _RailAllWindowsIcon extends StatelessWidget {
  final Color color;

  const _RailAllWindowsIcon({required this.color});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size(24.0, 24.0),
      painter: _RailAllWindowsIconPainter(color),
    );
  }
}

class _RailAllWindowsIconPainter extends CustomPainter {
  final Color color;

  const _RailAllWindowsIconPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final frame = RRect.fromRectAndRadius(
      const Rect.fromLTWH(2.6, 4.0, 18.8, 16.0),
      const Radius.circular(2.4),
    );
    canvas.drawRRect(frame, stroke);
    canvas.drawLine(const Offset(11.6, 4.0), const Offset(11.6, 20.0), stroke);
    canvas.drawLine(const Offset(11.6, 12.0), const Offset(21.4, 12.0), stroke);
  }

  @override
  bool shouldRepaint(covariant _RailAllWindowsIconPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _KeycapAIcon extends StatelessWidget {
  final Color color;

  const _KeycapAIcon({required this.color});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size(22.0, 22.0),
      painter: _KeycapAIconPainter(color),
    );
  }
}

class _KeycapAIconPainter extends CustomPainter {
  final Color color;

  const _KeycapAIconPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final box = RRect.fromRectAndRadius(
      const Rect.fromLTWH(2.0, 2.0, 18.0, 18.0),
      const Radius.circular(4.5),
    );
    canvas.drawRRect(box, stroke);

    final letterPath = Path()
      ..moveTo(7.8, 15.2)
      ..lineTo(11.0, 6.8)
      ..lineTo(14.2, 15.2)
      ..moveTo(8.8, 12.6)
      ..lineTo(13.2, 12.6);
    canvas.drawPath(letterPath, stroke);
  }

  @override
  bool shouldRepaint(covariant _KeycapAIconPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Converged matte neutral right slide-over `操作` drawer for Android remote sessions.
class AndroidOperationsDrawer extends StatefulWidget {
  static const Key scrimKey = ValueKey('android-operations-drawer-scrim');
  static const Key panelKey = ValueKey('android-operations-drawer-panel');
  static const Key shortcutCardKey = ValueKey('android-drawer-shortcut-card');
  static const Key moreMouseKeyboardRowKey =
      ValueKey('android-drawer-more-mouse-keyboard');
  static const Key subpageBackKey = ValueKey('android-drawer-subpage-back');
  static const Key subpageTitleKey = ValueKey('android-drawer-subpage-title');
  static const Key resolutionSectionKey =
      ValueKey('android-drawer-resolution-section');
  static const Key resolutionFitLocalChipKey =
      ValueKey('android-drawer-resolution-fit-local');
  static const Key resolutionOriginalChipKey =
      ValueKey('android-drawer-resolution-original');

  final bool isOpen;
  final String deviceName;
  final String? connectionLabel;
  final String? trafficLabel;
  final String? securityLabel;
  final String? liveMetricsSummary;
  final CodingModifierController modifierController;
  final String imageQuality;
  final int customImageQuality;
  final int targetFps;
  final bool trueColor;
  final bool trueColorSupported;
  final String viewStyle;
  final bool isZoomed;
  final int displayCount;
  final int currentDisplay;
  final List<String> displayLabels;
  final DeskLinkResolutionOption? currentResolution;
  final DeskLinkResolutionOption? originalResolution;
  final DeskLinkResolutionOption? fitLocalResolution;
  final List<DeskLinkResolutionOption> supportedResolutions;
  final void Function(int width, int height)? onSelectResolution;
  final bool metricsVisible;
  final bool touchMode;
  final bool audioMuted;
  final bool? orientationLocked;
  final bool canvasLocked;
  final bool viewOnly;
  final bool forceAlwaysRelay;
  final bool isPeerMacOS;
  final bool? codingKeyboardExpanded;
  final bool canLockScreen;
  final bool canSendCtrlAltDel;
  final List<AndroidPeerNavAction> androidPeerActions;
  final double pointerSensitivity;
  final ValueChanged<double>? onPointerSensitivityChanged;
  final bool enablePointerAcceleration;
  final ValueChanged<bool>? onEnablePointerAccelerationChanged;
  final double wheelSensitivity;
  final ValueChanged<double>? onWheelSensitivityChanged;
  final bool invertWheel;
  final ValueChanged<bool>? onInvertWheelChanged;
  final double cursorSizeDp;
  final ValueChanged<double>? onCursorSizeChanged;
  final bool cursorHaloEnabled;
  final ValueChanged<bool>? onCursorHaloChanged;
  final bool tapRippleEnabled;
  final ValueChanged<bool>? onTapRippleChanged;
  final bool virtualMouseBarVisible;
  final ValueChanged<bool>? onVirtualMouseBarVisibleChanged;
  final bool touchSingleFingerPanOnly;
  final ValueChanged<bool>? onTouchSingleFingerPanOnlyChanged;
  final bool touchTwoFingerPanOnly;
  final ValueChanged<bool>? onTouchTwoFingerPanOnlyChanged;
  final VoidCallback? onOpenGestureGuide;
  final bool virtualPcKeyboardVisible;
  final ValueChanged<bool>? onToggleVirtualPcKeyboard;
  final double virtualPcKeyboardOpacity;
  final ValueChanged<double>? onVirtualPcKeyboardOpacityChanged;
  final VoidCallback? onOpenSystemIme;
  final bool shortcutBarVisible;
  final ValueChanged<bool>? onToggleShortcutBar;
  final bool useFloatingBall;
  final ValueChanged<bool>? onUseFloatingBallChanged;
  final VoidCallback onClose;
  final VoidCallback onCollapseRail;
  final VoidCallback? onOpenPromptComposer;
  final Future<void> Function()? onPaste;
  final VoidCallback? onInterrupt;
  final VoidCallback? onSwitchWindow;
  final void Function(int delta)? onScroll;
  final ValueChanged<String> onSelectQuality;
  final ValueChanged<int>? onSelectCustomQuality;
  final ValueChanged<int>? onSelectTargetFps;
  final ValueChanged<bool>? onToggleTrueColor;
  final ValueChanged<String> onSelectViewStyle;
  final VoidCallback? onResetZoom;
  final ValueChanged<int>? onSelectDisplay;
  final VoidCallback onToggleMetrics;
  final ValueChanged<bool>? onSelectTouchMode;
  final VoidCallback? onToggleAudio;
  final VoidCallback? onToggleOrientation;
  final ValueChanged<bool> onToggleCanvasLocked;
  final ValueChanged<bool>? onToggleViewOnly;
  final ValueChanged<bool>? onToggleForceRelay;
  final ValueChanged<bool>? onCodingKeyboardExpandedChanged;
  final VoidCallback? onRefreshVideo;
  final VoidCallback? onLockScreen;
  final VoidCallback? onSendCtrlAltDel;
  final VoidCallback onDisconnect;

  const AndroidOperationsDrawer({
    super.key,
    this.isOpen = true,
    required this.deviceName,
    this.connectionLabel,
    this.trafficLabel,
    this.securityLabel,
    this.liveMetricsSummary,
    required this.modifierController,
    this.imageQuality = kRemoteImageQualityBalanced,
    this.customImageQuality = 80,
    this.targetFps = 60,
    this.trueColor = false,
    this.trueColorSupported = true,
    this.viewStyle = kRemoteViewStyleAdaptive,
    this.isZoomed = false,
    this.displayCount = 1,
    this.currentDisplay = 0,
    this.displayLabels = const <String>[],
    this.currentResolution,
    this.originalResolution,
    this.fitLocalResolution,
    this.supportedResolutions = const <DeskLinkResolutionOption>[],
    this.onSelectResolution,
    this.metricsVisible = false,
    this.touchMode = false,
    this.audioMuted = false,
    this.orientationLocked,
    this.canvasLocked = false,
    this.viewOnly = false,
    this.forceAlwaysRelay = false,
    this.isPeerMacOS = false,
    this.codingKeyboardExpanded,
    this.canLockScreen = true,
    this.canSendCtrlAltDel = false,
    this.androidPeerActions = const <AndroidPeerNavAction>[],
    this.pointerSensitivity = 1.0,
    this.onPointerSensitivityChanged,
    this.enablePointerAcceleration = true,
    this.onEnablePointerAccelerationChanged,
    this.wheelSensitivity = 1.0,
    this.onWheelSensitivityChanged,
    this.invertWheel = false,
    this.onInvertWheelChanged,
    this.cursorSizeDp = 22.0,
    this.onCursorSizeChanged,
    this.cursorHaloEnabled = false,
    this.onCursorHaloChanged,
    this.tapRippleEnabled = true,
    this.onTapRippleChanged,
    this.virtualMouseBarVisible = false,
    this.onVirtualMouseBarVisibleChanged,
    this.touchSingleFingerPanOnly = false,
    this.onTouchSingleFingerPanOnlyChanged,
    this.touchTwoFingerPanOnly = false,
    this.onTouchTwoFingerPanOnlyChanged,
    this.onOpenGestureGuide,
    this.virtualPcKeyboardVisible = false,
    this.onToggleVirtualPcKeyboard,
    this.virtualPcKeyboardOpacity = 0.85,
    this.onVirtualPcKeyboardOpacityChanged,
    this.onOpenSystemIme,
    this.shortcutBarVisible = false,
    this.onToggleShortcutBar,
    this.useFloatingBall = true,
    this.onUseFloatingBallChanged,
    required this.onClose,
    required this.onCollapseRail,
    this.onOpenPromptComposer,
    this.onPaste,
    this.onInterrupt,
    this.onSwitchWindow,
    this.onScroll,
    required this.onSelectQuality,
    this.onSelectCustomQuality,
    this.onSelectTargetFps,
    this.onToggleTrueColor,
    required this.onSelectViewStyle,
    this.onResetZoom,
    this.onSelectDisplay,
    required this.onToggleMetrics,
    this.onSelectTouchMode,
    this.onToggleAudio,
    this.onToggleOrientation,
    required this.onToggleCanvasLocked,
    this.onToggleViewOnly,
    this.onToggleForceRelay,
    this.onCodingKeyboardExpandedChanged,
    this.onRefreshVideo,
    this.onLockScreen,
    this.onSendCtrlAltDel,
    required this.onDisconnect,
  });

  @override
  State<AndroidOperationsDrawer> createState() =>
      _AndroidOperationsDrawerState();
}

class _AndroidOperationsDrawerState extends State<AndroidOperationsDrawer>
    with SingleTickerProviderStateMixin {
  static const ValueKey<String> _homeViewKey =
      ValueKey<String>('android-drawer-home');
  static const ValueKey<String> _subpageViewKey =
      ValueKey<String>('android-drawer-mouse-keyboard-subpage');

  late final AnimationController _drawerController;
  late final Animation<double> _scrimOpacity;
  late final Animation<Offset> _panelSlide;
  bool _initializedVisibility = false;
  bool _isClosingFromUser = false;
  bool _inMouseKeyboardSubpage = false;
  bool _resolutionExpanded = false;
  double _subpageSwipeOriginX = 0.0;
  double _subpageSwipeCurrentX = 0.0;
  late bool _customQualityExpanded;
  late int _draftCustomQuality;
  int? _lastEmittedCustomQuality;

  @override
  void initState() {
    super.initState();
    _draftCustomQuality = widget.customImageQuality.clamp(10, 100);
    _customQualityExpanded = widget.imageQuality == kRemoteImageQualityCustom;
    _drawerController = AnimationController(
      vsync: this,
      duration: DeskLinkMotion.stageFadeOut,
      reverseDuration: DeskLinkMotion.stageFadeOut,
    );
    _scrimOpacity = CurvedAnimation(
      parent: _drawerController,
      curve: DeskLinkMotion.easeOut,
      reverseCurve: DeskLinkMotion.easeIn,
    );
    _panelSlide = Tween<Offset>(
      begin: const Offset(1.0, 0.0),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _drawerController,
        curve: DeskLinkMotion.easeOut,
        reverseCurve: DeskLinkMotion.easeIn,
      ),
    );
    _drawerController.addStatusListener(_handleDrawerAnimationStatus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final effective = DeskLinkMotion.effectiveDuration(
      context,
      DeskLinkMotion.stageFadeOut,
    );
    _drawerController.duration = effective;
    _drawerController.reverseDuration = effective;
    if (!_initializedVisibility) {
      _initializedVisibility = true;
      if (widget.isOpen) {
        if (effective == Duration.zero) {
          _drawerController.value = 1.0;
        } else {
          _drawerController.forward(from: 0.0);
        }
      } else {
        _drawerController.value = 0.0;
      }
    }
  }

  @override
  void didUpdateWidget(covariant AndroidOperationsDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isOpen != widget.isOpen) {
      _isClosingFromUser = false;
      if (widget.isOpen) {
        if (_drawerController.duration == Duration.zero) {
          _drawerController.value = 1.0;
        } else {
          _drawerController.forward();
        }
      } else {
        if (_drawerController.duration == Duration.zero) {
          _drawerController.value = 0.0;
        } else {
          _drawerController.reverse();
        }
      }
    }
    if (oldWidget.customImageQuality != widget.customImageQuality) {
      _draftCustomQuality = widget.customImageQuality.clamp(10, 100);
      _lastEmittedCustomQuality = null;
    }
    if (oldWidget.imageQuality != widget.imageQuality) {
      _customQualityExpanded = widget.imageQuality == kRemoteImageQualityCustom;
    }
    if (oldWidget.currentDisplay != widget.currentDisplay &&
        widget.currentDisplay == kAllDisplayValue) {
      _resolutionExpanded = false;
    }
    if (widget.touchMode && _inMouseKeyboardSubpage) {
      _inMouseKeyboardSubpage = false;
    }
  }

  @override
  void dispose() {
    _drawerController.removeStatusListener(_handleDrawerAnimationStatus);
    _drawerController.dispose();
    super.dispose();
  }

  void _handleDrawerAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) {
      final shouldNotifyClose = _isClosingFromUser;
      _isClosingFromUser = false;
      if (mounted) {
        setState(() {});
      }
      if (shouldNotifyClose) {
        widget.onClose();
      }
    }
  }

  void _requestClose() {
    if (_isClosingFromUser) return;
    unawaited(DeskLinkHaptics.selection());
    if (_drawerController.duration == Duration.zero ||
        _drawerController.isDismissed) {
      widget.onClose();
      return;
    }
    setState(() {
      _isClosingFromUser = true;
    });
    _drawerController.reverse();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isOpen && _drawerController.isDismissed) {
      return const SizedBox.shrink();
    }
    final subpageDuration = DeskLinkMotion.effectiveDuration(
      context,
      DeskLinkMotion.stageFadeOut,
    );
    final interactable = widget.isOpen && !_isClosingFromUser;

    return IgnorePointer(
      ignoring: !interactable,
      child: ExcludeSemantics(
        excluding: !interactable,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final availableWidth = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : math.max(
                    0.0,
                    MediaQuery.sizeOf(context).width - kAndroidRemoteRailWidth,
                  );
            final isPortraitOrNarrow =
                MediaQuery.sizeOf(context).width < 500.0 ||
                    availableWidth < 436.0;
            final drawerWidth = isPortraitOrNarrow
                ? math.min(332.0, math.max(0.0, availableWidth - 16.0))
                : math.min(332.0, availableWidth * 0.62);

            return Stack(
              fit: StackFit.expand,
              children: [
                FadeTransition(
                  opacity: _scrimOpacity,
                  child: GestureDetector(
                    key: AndroidOperationsDrawer.scrimKey,
                    behavior: HitTestBehavior.opaque,
                    onTap: _requestClose,
                    child: const ColoredBox(color: _kScrim),
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: SlideTransition(
                    position: _panelSlide,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {},
                      child: Material(
                        color: Colors.transparent,
                        child: Container(
                          key: AndroidOperationsDrawer.panelKey,
                          width: drawerWidth,
                          height: double.infinity,
                          color: _kDrawerBg,
                          child: ClipRect(
                            child: AnimatedSwitcher(
                              duration: subpageDuration,
                              reverseDuration: subpageDuration,
                              transitionBuilder: (child, animation) {
                                if (subpageDuration == Duration.zero) {
                                  return child;
                                }
                                final isSubpage = child.key == _subpageViewKey;
                                final curved = CurvedAnimation(
                                  parent: animation,
                                  curve: DeskLinkMotion.easeOut,
                                  reverseCurve: DeskLinkMotion.easeIn,
                                );
                                final offsetTween = isSubpage
                                    ? Tween<Offset>(
                                        begin: const Offset(1.0, 0.0),
                                        end: Offset.zero,
                                      )
                                    : Tween<Offset>(
                                        begin: const Offset(-0.28, 0.0),
                                        end: Offset.zero,
                                      );
                                return FadeTransition(
                                  opacity: Tween<double>(begin: 0.25, end: 1.0)
                                      .animate(curved),
                                  child: SlideTransition(
                                    position: offsetTween.animate(curved),
                                    child: child,
                                  ),
                                );
                              },
                              layoutBuilder: (currentChild, previousChildren) {
                                return Stack(
                                  alignment: Alignment.topCenter,
                                  fit: StackFit.expand,
                                  children: _inMouseKeyboardSubpage
                                      ? <Widget>[
                                          ...previousChildren,
                                          if (currentChild != null)
                                            currentChild,
                                        ]
                                      : <Widget>[
                                          if (currentChild != null)
                                            currentChild,
                                          ...previousChildren,
                                        ],
                                );
                              },
                              child: _inMouseKeyboardSubpage
                                  ? _buildMouseKeyboardSubpage()
                                  : _buildHomeView(),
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
        ),
      ),
    );
  }

  Widget _buildHomeView() {
    return SingleChildScrollView(
      key: _homeViewKey,
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildTopStatusHeader(),
          _buildQuickTileStrip(),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildOperationsSection(),
                const SizedBox(height: 12),
                _buildDisplayCard(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopStatusHeader() {
    final traffic = widget.trafficLabel?.trim();
    final trafficText =
        traffic != null && traffic.isNotEmpty ? traffic : '0.00 MB';
    final explicitSecurity = widget.securityLabel?.trim();
    final legacyConnection = widget.connectionLabel?.trim();
    final statusText = (explicitSecurity != null && explicitSecurity.isNotEmpty)
        ? explicitSecurity
        : ((legacyConnection != null && legacyConnection.isNotEmpty)
            ? legacyConnection
            : '隐私安全状态良好');
    final isWarn = statusText.contains('需关注') ||
        statusText.contains('中继') ||
        statusText.contains('未加密');
    final statusColor = isWarn ? _kWarnAmber : _kHealthyGreen;
    final metricsSummary = widget.liveMetricsSummary?.trim() ?? '';

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(
                Icons.swap_vert_rounded,
                size: 16.0,
                color: _kInkSecondary,
              ),
              const SizedBox(width: 6.0),
              const Expanded(
                child: Text(
                  '本次连接已使用数据流量',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _kInkSecondary,
                    fontSize: 13.0,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ),
              const SizedBox(width: 8.0),
              Text(
                trafficText,
                maxLines: 1,
                style: const TextStyle(
                  color: _kInkPrimarySoft,
                  fontSize: 13.0,
                  fontWeight: FontWeight.w500,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6.0),
          Row(
            children: [
              Icon(
                isWarn
                    ? Icons.gpp_maybe_outlined
                    : Icons.verified_user_outlined,
                size: 15.5,
                color: statusColor,
              ),
              const SizedBox(width: 6.0),
              Expanded(
                child: Text(
                  statusText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 13.0,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          if (metricsSummary.isNotEmpty) ...[
            const SizedBox(height: 8.0),
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 10.0,
                vertical: 6.0,
              ),
              decoration: BoxDecoration(
                color: _kTrackBg,
                borderRadius: BorderRadius.circular(8.0),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.speed_rounded,
                    size: 13.5,
                    color: statusColor,
                  ),
                  const SizedBox(width: 6.0),
                  Expanded(
                    child: Text(
                      metricsSummary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: _kInkPrimarySoft,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQuickTileStrip() {
    final tiles = <_QuickSquareTileSpec>[
      _QuickSquareTileSpec(
        label: '退出远控',
        icon: Icons.exit_to_app_rounded,
        onTap: widget.onDisconnect,
      ),
      _QuickSquareTileSpec(
        label: '旋转屏幕',
        icon: Icons.screen_rotation_rounded,
        active: widget.orientationLocked == false,
        onTap: widget.onToggleOrientation,
      ),
      _QuickSquareTileSpec(
        label: '声音',
        icon: widget.audioMuted
            ? Icons.volume_off_outlined
            : Icons.volume_up_outlined,
        active: !widget.audioMuted,
        onTap: widget.onToggleAudio,
      ),
      _QuickSquareTileSpec(
        label: '仅观看',
        icon: widget.viewOnly
            ? Icons.visibility_rounded
            : Icons.visibility_outlined,
        active: widget.viewOnly,
        onTap: widget.onToggleViewOnly == null
            ? null
            : () => widget.onToggleViewOnly!(!widget.viewOnly),
      ),
      _QuickSquareTileSpec(
        label: '锁定缩放',
        icon: widget.canvasLocked ? Icons.lock_rounded : Icons.lock_open_rounded,
        active: widget.canvasLocked,
        onTap: () => widget.onToggleCanvasLocked(!widget.canvasLocked),
      ),
    ];

    return SizedBox(
      height: 68.0,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14.0),
        itemCount: tiles.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8.0),
        itemBuilder: (context, index) => _QuickSquareTile(spec: tiles[index]),
      ),
    );
  }

  Widget _buildOperationsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          '操作',
          style: TextStyle(
            color: _kInkSecondary,
            fontSize: 13.0,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 10),
        _buildShortcutCombosCard(),
        const SizedBox(height: 12),
        _buildModeSegmentedCard(),
      ],
    );
  }

  Widget _buildShortcutCombosCard() {
    final canToggle = !widget.viewOnly && widget.onToggleShortcutBar != null;
    return Opacity(
      opacity: canToggle ? 1.0 : 0.48,
      child: Container(
        key: AndroidOperationsDrawer.shortcutCardKey,
        decoration: BoxDecoration(
          color: _kCardBg,
          borderRadius: BorderRadius.circular(12.0),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: canToggle
                ? () {
                    unawaited(DeskLinkHaptics.selection());
                    widget.onToggleShortcutBar!(!widget.shortcutBarVisible);
                  }
                : null,
            borderRadius: BorderRadius.circular(12.0),
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14.0, vertical: 8.0),
              child: Row(
                children: [
                  const _KeycapAIcon(color: _kInkPrimary),
                  const SizedBox(width: 10.0),
                  const Expanded(
                    child: Text(
                      '快捷组合键',
                      style: TextStyle(
                        color: _kInkPrimary,
                        fontSize: 15.0,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  _UuSwitch(
                    value: widget.shortcutBarVisible,
                    onChanged: canToggle ? widget.onToggleShortcutBar : null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildModeSegmentedCard() {
    final canSelectTouch = widget.onSelectTouchMode != null;
    return Container(
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(14.0),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(4.0),
            child: Container(
              height: 44.0,
              decoration: BoxDecoration(
                color: _kTrackBg,
                borderRadius: BorderRadius.circular(10.0),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _ModeSegmentTab(
                      label: '屏幕触控',
                      selected: widget.touchMode,
                      onTap: canSelectTouch
                          ? () => widget.onSelectTouchMode!(true)
                          : null,
                    ),
                  ),
                  Expanded(
                    child: _ModeSegmentTab(
                      label: '鼠标指针',
                      selected: !widget.touchMode,
                      onTap: canSelectTouch
                          ? () => widget.onSelectTouchMode!(false)
                          : null,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            child: AnimatedSize(
              duration: DeskLinkMotion.effectiveDuration(
                context,
                const Duration(milliseconds: 160),
              ),
              curve: DeskLinkMotion.easeOut,
              alignment: Alignment.topCenter,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: widget.touchMode
                    ? _buildTouchModeHomeControls()
                    : _buildPointerModeHomeControls(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildTouchModeHomeControls() {
    return [
      _ModeCardToggleRow(
        title: '单指直触拖动画面',
        subtitle: '开启后单指滑动仅平移画面，关闭时按住左键拖拽',
        value: widget.touchSingleFingerPanOnly,
        onChanged: widget.onTouchSingleFingerPanOnlyChanged,
      ),
      const SizedBox(height: 14),
      _ModeCardToggleRow(
        title: '虚拟鼠标',
        subtitle: '在画面上显示可拖拽的快捷鼠标按键与滚轮',
        value: widget.virtualMouseBarVisible,
        onChanged: widget.onVirtualMouseBarVisibleChanged,
      ),
    ];
  }

  List<Widget> _buildPointerModeHomeControls() {
    return [
      _ModeCardToggleRow(
        title: '虚拟鼠标',
        subtitle: '显示左/中/右键、拖拽锁与滚轮控制栏',
        value: widget.virtualMouseBarVisible,
        onChanged: widget.onVirtualMouseBarVisibleChanged,
      ),
      const SizedBox(height: 14),
      _buildSensitivitySliderRow(
        title: '指针灵敏度',
        value: widget.pointerSensitivity.clamp(0.5, 2.5),
        min: 0.5,
        max: 2.5,
        divisions: 20,
        valueText:
            '${widget.pointerSensitivity.clamp(0.5, 2.5).toStringAsFixed(1)}x',
        onChanged: widget.onPointerSensitivityChanged,
      ),
      const SizedBox(height: 10),
      Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: AndroidOperationsDrawer.moreMouseKeyboardRowKey,
          onTap: () {
            unawaited(DeskLinkHaptics.selection());
            setState(() => _inMouseKeyboardSubpage = true);
          },
          borderRadius: BorderRadius.circular(10.0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: kAndroidRailMinTouchTarget,
            ),
            child: const Row(
              children: [
                Expanded(
                  child: Text(
                    '更多键鼠设置',
                    style: TextStyle(
                      color: _kInkPrimary,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20.0,
                  color: _kInkSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    ];
  }

  void _handleSubpageDragDown(DragDownDetails details) {
    _subpageSwipeOriginX = details.globalPosition.dx;
    _subpageSwipeCurrentX = _subpageSwipeOriginX;
  }

  void _handleSubpageDragStart(DragStartDetails details) {
    _subpageSwipeCurrentX = details.globalPosition.dx;
  }

  void _handleSubpageDragUpdate(DragUpdateDetails details) {
    _subpageSwipeCurrentX = details.globalPosition.dx;
  }

  void _handleSubpageDragEnd(DragEndDetails details) {
    final totalDx = _subpageSwipeCurrentX - _subpageSwipeOriginX;
    final velocity = details.primaryVelocity ?? 0.0;
    if (totalDx > 48.0 || (totalDx > 12.0 && velocity > 280.0)) {
      unawaited(DeskLinkHaptics.selection());
      setState(() => _inMouseKeyboardSubpage = false);
    }
    _subpageSwipeOriginX = 0.0;
    _subpageSwipeCurrentX = 0.0;
  }

  Widget _buildMouseKeyboardSubpage() {
    final normalizedCursorSize = widget.cursorSizeDp <= 18.0
        ? 16.0
        : (widget.cursorSizeDp >= 26.0 ? 30.0 : 22.0);
    const guideLines = [
      '单指轻点 / 滑动：左键点击 / 移动指针',
      '单指长按后拖动：按住左键拖拽',
      '双指轻点 / 平行滑动：右键 / 滚轮或缩放',
      '双指捏合：缩放远程画面',
    ];

    return GestureDetector(
      key: _subpageViewKey,
      behavior: HitTestBehavior.translucent,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragDown: _handleSubpageDragDown,
      onHorizontalDragStart: _handleSubpageDragStart,
      onHorizontalDragUpdate: _handleSubpageDragUpdate,
      onHorizontalDragEnd: _handleSubpageDragEnd,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 10, 14, 6),
            child: Row(
              children: [
                Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    key: AndroidOperationsDrawer.subpageBackKey,
                    onTap: () {
                      unawaited(DeskLinkHaptics.selection());
                      setState(() => _inMouseKeyboardSubpage = false);
                    },
                    borderRadius: BorderRadius.circular(10.0),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: kAndroidRailMinTouchTarget,
                      minHeight: kAndroidRailMinTouchTarget,
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6.0),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.chevron_left_rounded,
                            size: 22.0,
                            color: _kInkPrimary,
                          ),
                          Text(
                            '返回',
                            style: TextStyle(
                              color: _kInkPrimary,
                              fontSize: 14.0,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  '键鼠设置',
                  key: AndroidOperationsDrawer.subpageTitleKey,
                  style: TextStyle(
                    color: _kInkPrimary,
                    fontSize: 16.0,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(14.0),
                  decoration: BoxDecoration(
                    color: _kCardBg,
                    borderRadius: BorderRadius.circular(14.0),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _ModeCardToggleRow(
                        title: '指针加速曲线',
                        subtitle: '慢速微调，快速滑动大跨度移动',
                        value: widget.enablePointerAcceleration,
                        onChanged: widget.onEnablePointerAccelerationChanged,
                      ),
                      const SizedBox(height: 14),
                      _buildSensitivitySliderRow(
                        title: '滚轮灵敏度',
                        value: widget.wheelSensitivity.clamp(0.5, 2.5),
                        min: 0.5,
                        max: 2.5,
                        divisions: 20,
                        valueText:
                            '${widget.wheelSensitivity.clamp(0.5, 2.5).toStringAsFixed(1)}x',
                        onChanged: widget.onWheelSensitivityChanged,
                      ),
                      const SizedBox(height: 14),
                      _ModeCardToggleRow(
                        title: '反转滚轮方向',
                        subtitle: '切换自然滚动与传统滚轮方向',
                        value: widget.invertWheel,
                        onChanged: widget.onInvertWheelChanged,
                      ),
                      const SizedBox(height: 14),
                      const _DrawerSubLabel(label: '指针大小'),
                      const SizedBox(height: 6),
                      _MatteSegmentedControl<double>(
                        value: normalizedCursorSize,
                        onChanged: widget.onCursorSizeChanged,
                        options: const [
                          _SegmentOption(value: 16.0, label: '小'),
                          _SegmentOption(value: 22.0, label: '中'),
                          _SegmentOption(value: 30.0, label: '大'),
                        ],
                      ),
                      const SizedBox(height: 14),
                      _ModeCardToggleRow(
                        title: '点击微反馈',
                        subtitle: '点击时显示触控位置反馈',
                        value: widget.tapRippleEnabled,
                        onChanged: widget.onTapRippleChanged,
                      ),
                      const SizedBox(height: 14),
                      _ModeCardToggleRow(
                        title: '高对比光标轮廓',
                        subtitle: '在深色或复杂画面中增强指针辨识度',
                        value: widget.cursorHaloEnabled,
                        onChanged: widget.onCursorHaloChanged,
                      ),
                      const SizedBox(height: 14),
                      const _DrawerSubLabel(label: '双指操作模式'),
                      const SizedBox(height: 6),
                      _MatteSegmentedControl<bool>(
                        value: widget.touchTwoFingerPanOnly,
                        onChanged: widget.onTouchTwoFingerPanOnlyChanged,
                        options: const [
                          _SegmentOption(value: false, label: '鼠标滚轮'),
                          _SegmentOption(value: true, label: '缩放平移'),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(14.0),
                  decoration: BoxDecoration(
                    color: _kCardBg,
                    borderRadius: BorderRadius.circular(14.0),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '手势指南',
                        style: TextStyle(
                          color: _kInkPrimary,
                          fontSize: 14.0,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (var i = 0; i < guideLines.length; i++) ...[
                        if (i > 0) const SizedBox(height: 5.0),
                        Text(
                          guideLines[i],
                          style: const TextStyle(
                            color: _kInkSecondary,
                            fontSize: 12.0,
                            height: 1.35,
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
      ],
    ),
  );
  }

  List<DeskLinkResolutionOption> _normalizedSupportedResolutions() {
    final seen = <String>{};
    final items = <DeskLinkResolutionOption>[];
    for (final opt in widget.supportedResolutions) {
      if (opt.width <= 0 || opt.height <= 0) continue;
      final key = '${opt.width}x${opt.height}';
      if (seen.add(key)) {
        items.add(opt);
      }
    }
    items.sort((a, b) {
      final areaCmp = (b.width * b.height).compareTo(a.width * a.height);
      if (areaCmp != 0) return areaCmp;
      final widthCmp = b.width.compareTo(a.width);
      if (widthCmp != 0) return widthCmp;
      return b.height.compareTo(a.height);
    });
    return items;
  }

  String? _shortResolutionTag(DeskLinkResolutionOption opt) {
    if (opt.customLabel != null && opt.customLabel!.trim().isNotEmpty) {
      return opt.customLabel!.trim();
    }
    if (opt.width == 3840 && opt.height == 2160) return '4K';
    if (opt.width == 2560 && opt.height == 1440) return '2K';
    if (opt.width == 1920 && opt.height == 1080) return '1080P';
    if (opt.width == 1280 && opt.height == 720) return '720P';
    return null;
  }

  Widget? _buildResolutionQuickSwitch() {
    if (widget.currentDisplay == kAllDisplayValue) {
      return null;
    }
    final presets = _normalizedSupportedResolutions();
    final fitLocal = widget.fitLocalResolution;
    final original = widget.originalResolution;
    if (presets.isEmpty && fitLocal == null && original == null) {
      return null;
    }

    final current = widget.currentResolution;
    final canSelect = widget.onSelectResolution != null;

    const int maxCompactPresets = 6;
    final List<DeskLinkResolutionOption> visiblePresets;
    if (_resolutionExpanded || presets.length <= maxCompactPresets) {
      visiblePresets = presets;
    } else {
      final head = presets.take(maxCompactPresets).toList();
      if (current != null &&
          !head.any((o) => o.matches(current.width, current.height))) {
        final match = presets.where(
          (o) => o.matches(current.width, current.height),
        );
        if (match.isNotEmpty) {
          head[head.length - 1] = match.first;
        }
      }
      visiblePresets = head;
    }
    final hiddenCount = presets.length - visiblePresets.length;

    void selectResolution(int width, int height) {
      if (!canSelect) return;
      unawaited(DeskLinkHaptics.selection());
      widget.onSelectResolution!(width, height);
    }

    return Column(
      key: AndroidOperationsDrawer.resolutionSectionKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const _DrawerSubLabel(label: '远程分辨率'),
            const Spacer(),
            if (current != null)
              Text(
                current.dimensionsText,
                style: const TextStyle(
                  color: _kInkPrimarySoft,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6.0,
          runSpacing: 6.0,
          children: [
            if (fitLocal != null)
              _ResolutionChip(
                key: AndroidOperationsDrawer.resolutionFitLocalChipKey,
                title: '匹配手机',
                dimensions: fitLocal.dimensionsText,
                selected: current != null &&
                    current.matches(fitLocal.width, fitLocal.height),
                enabled: canSelect,
                onTap: () => selectResolution(fitLocal.width, fitLocal.height),
              ),
            if (original != null)
              _ResolutionChip(
                key: AndroidOperationsDrawer.resolutionOriginalChipKey,
                title: '原始分辨率',
                dimensions: original.dimensionsText,
                selected: current != null &&
                    current.matches(original.width, original.height),
                enabled: canSelect,
                onTap: () => selectResolution(original.width, original.height),
              ),
            for (final opt in visiblePresets)
              _ResolutionChip(
                title: _shortResolutionTag(opt) ?? opt.dimensionsText,
                dimensions:
                    _shortResolutionTag(opt) != null ? opt.dimensionsText : null,
                titleTabular: _shortResolutionTag(opt) == null,
                selected:
                    current != null && current.matches(opt.width, opt.height),
                enabled: canSelect,
                onTap: () => selectResolution(opt.width, opt.height),
              ),
            if (hiddenCount > 0)
              _ResolutionChip(
                title: '更多 ($hiddenCount)',
                selected: false,
                enabled: true,
                onTap: () {
                  unawaited(DeskLinkHaptics.selection());
                  setState(() => _resolutionExpanded = true);
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildSensitivitySliderRow({
    required String title,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String valueText,
    required ValueChanged<double>? onChanged,
  }) {
    final normalizedFraction =
        ((value - min) / (max - min)).clamp(0.0, 1.0).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  color: _kInkPrimary,
                  fontSize: 14.0,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            Text(
              valueText,
              style: const TextStyle(
                color: _kInkSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        if (onChanged != null)
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3.0,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7.0),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14.0),
              activeTrackColor: _kAccentBlue,
              inactiveTrackColor: _kTrackBg,
              thumbColor: Colors.white,
            ),
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              onChanged: onChanged,
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8.0),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2.0),
              child: SizedBox(
                height: 3.0,
                child: LinearProgressIndicator(
                  value: normalizedFraction,
                  backgroundColor: _kTrackBg,
                  valueColor: const AlwaysStoppedAnimation<Color>(_kAccentBlue),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildDisplayCard() {
    final normalizedStyle = widget.viewStyle == kRemoteViewStyleOriginal
        ? kRemoteViewStyleOriginal
        : kRemoteViewStyleAdaptive;

    final actionRows = <Widget>[
      if (widget.onRefreshVideo != null)
        _DrawerNavRow(
          label: '刷新画面',
          icon: Icons.refresh_rounded,
          onTap: widget.onRefreshVideo!,
        ),
      if (widget.canLockScreen && widget.onLockScreen != null)
        _DrawerNavRow(
          label: '锁定电脑',
          icon: Icons.lock_outline_rounded,
          onTap: widget.onLockScreen!,
        ),
      if (widget.canSendCtrlAltDel && widget.onSendCtrlAltDel != null)
        _DrawerNavRow(
          label: 'Ctrl+Alt+Del',
          icon: Icons.security_outlined,
          onTap: widget.onSendCtrlAltDel!,
        ),
    ];

    return Container(
      padding: const EdgeInsets.all(14.0),
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(14.0),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.desktop_windows_outlined,
                size: 14.0,
                color: _kInkSecondary,
              ),
              const SizedBox(width: 6.0),
              Expanded(
                child: Text(
                  widget.deviceName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _kInkSecondary,
                    fontSize: 12.0,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            '画面与显示',
            style: TextStyle(
              color: _kInkPrimary,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
          if (widget.onSelectTargetFps != null) ...[
            DeskLinkQualityPresets(
              mobile: true,
              quality: widget.imageQuality,
              targetFps: widget.targetFps,
              trueColor: widget.trueColor,
              supportsTrueColor: widget.trueColorSupported,
              onQuality: widget.onSelectQuality,
              onFps: widget.onSelectTargetFps!,
              onTrueColor: widget.onToggleTrueColor,
            ),
            const SizedBox(height: 12),
          ],
          const _DrawerSubLabel(label: '画质'),
          const SizedBox(height: 6),
          _MatteSegmentedControl<String>(
            value: widget.imageQuality,
            onChanged: (q) {
              setState(() {
                _customQualityExpanded = q == kRemoteImageQualityCustom;
              });
              widget.onSelectQuality(q);
            },
            options: const [
              _SegmentOption(value: kRemoteImageQualityBest, label: '原画'),
              _SegmentOption(value: kRemoteImageQualityBalanced, label: '均衡'),
              _SegmentOption(value: kRemoteImageQualityLow, label: '流畅'),
              _SegmentOption(value: kRemoteImageQualityCustom, label: '自定义'),
            ],
          ),
          if (_customQualityExpanded ||
              widget.imageQuality == kRemoteImageQualityCustom) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
              decoration: BoxDecoration(
                color: _kTrackBg,
                borderRadius: BorderRadius.circular(10.0),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Text(
                        '自定义画质',
                        style: TextStyle(
                          color: _kInkPrimary,
                          fontSize: 12.0,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '$_draftCustomQuality%',
                        style: const TextStyle(
                          color: _kInkPrimary,
                          fontSize: 12.0,
                          fontWeight: FontWeight.w600,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3.0,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 7.0,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 14.0,
                      ),
                      activeTrackColor: _kAccentBlue,
                      inactiveTrackColor: _kCardBg,
                      thumbColor: Colors.white,
                    ),
                    child: Slider(
                      value: _draftCustomQuality.toDouble().clamp(10.0, 100.0),
                      min: 10,
                      max: 100,
                      divisions: 18,
                      onChanged: widget.onSelectCustomQuality == null
                          ? null
                          : (v) {
                              final rounded =
                                  ((v / 5).round() * 5).clamp(10, 100);
                              if (_draftCustomQuality != rounded) {
                                setState(() => _draftCustomQuality = rounded);
                              }
                            },
                      onChangeEnd: widget.onSelectCustomQuality == null
                          ? null
                          : (v) {
                              final rounded =
                                  ((v / 5).round() * 5).clamp(10, 100);
                              if (_draftCustomQuality != rounded) {
                                setState(() => _draftCustomQuality = rounded);
                              }
                              if (_lastEmittedCustomQuality != rounded) {
                                _lastEmittedCustomQuality = rounded;
                                widget.onSelectCustomQuality!(rounded);
                              }
                            },
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (widget.onSelectTargetFps != null) ...[
            const SizedBox(height: 12),
            const _DrawerSubLabel(label: '帧率'),
            const SizedBox(height: 6),
            _MatteSegmentedControl<int>(
              value: const [30, 60, 90, 120].contains(widget.targetFps)
                  ? widget.targetFps
                  : (widget.targetFps <= 30
                      ? 30
                      : widget.targetFps <= 60
                          ? 60
                          : widget.targetFps <= 90
                              ? 90
                              : 120),
              onChanged: widget.onSelectTargetFps!,
              options: const [
                _SegmentOption(value: 30, label: '30 帧'),
                _SegmentOption(value: 60, label: '60 帧'),
                _SegmentOption(value: 90, label: '90 帧'),
                _SegmentOption(value: 120, label: '120 帧'),
              ],
            ),
          ],
          if (widget.onToggleTrueColor != null) ...[
            const SizedBox(height: 12),
            const _DrawerSubLabel(label: '色彩'),
            const SizedBox(height: 6),
            _MatteSegmentedControl<bool>(
              value: widget.trueColor,
              onChanged: widget.onToggleTrueColor!,
              options: [
                const _SegmentOption(value: false, label: '常规色彩'),
                _SegmentOption(
                  value: true,
                  label: '真彩',
                  enabled: widget.trueColorSupported,
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          const _DrawerSubLabel(label: '显示比例'),
          const SizedBox(height: 6),
          _MatteSegmentedControl<String>(
            value: normalizedStyle,
            onChanged: widget.onSelectViewStyle,
            options: const [
              _SegmentOption(value: kRemoteViewStyleAdaptive, label: '自适应'),
              _SegmentOption(value: kRemoteViewStyleOriginal, label: '原始比例'),
            ],
          ),
          if (_buildResolutionQuickSwitch() case final resolutionSwitch?) ...[
            const SizedBox(height: 12),
            resolutionSwitch,
          ],
          if (widget.isZoomed && widget.onResetZoom != null) ...[
            const SizedBox(height: 10),
            _MatteActionTile(
              label: '重置缩放',
              icon: Icons.fit_screen_outlined,
              backgroundColor: _kTrackBg,
              onTap: widget.onResetZoom!,
            ),
          ],
          if (widget.displayCount > 1 && widget.onSelectDisplay != null) ...[
            const SizedBox(height: 12),
            const _DrawerSubLabel(label: '屏幕切换'),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6.0,
              runSpacing: 6.0,
              children: List<Widget>.generate(widget.displayCount, (i) {
                final selected = i == widget.currentDisplay;
                final label = i < widget.displayLabels.length &&
                        widget.displayLabels[i].isNotEmpty
                    ? widget.displayLabels[i]
                    : '屏幕 ${i + 1}';
                return Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: () {
                      unawaited(DeskLinkHaptics.selection());
                      widget.onSelectDisplay!(i);
                    },
                    borderRadius: BorderRadius.circular(8.0),
                    child: Container(
                      constraints: const BoxConstraints(
                        minWidth: kAndroidRailMinTouchTarget,
                        minHeight: kAndroidRailMinTouchTarget,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 12.0),
                      decoration: BoxDecoration(
                        color: selected ? _kAccentBlue : _kTrackBg,
                        borderRadius: BorderRadius.circular(8.0),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            label,
                            style: TextStyle(
                              color: selected ? _kInkPrimary : _kInkPrimarySoft,
                              fontSize: 12.0,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ),
          ],
          if (widget.androidPeerActions.isNotEmpty) ...[
            const SizedBox(height: 12),
            const _DrawerSubLabel(label: '设备导航'),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6.0,
              runSpacing: 6.0,
              children: [
                for (final action in widget.androidPeerActions)
                  _MatteCompactPill(
                    label: action.label,
                    icon: action.icon,
                    onTap: action.onTap,
                  ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          _ModeCardToggleRow(
            title: '连接统计',
            subtitle: '在画面角落显示延迟与帧率',
            value: widget.metricsVisible,
            onChanged: (_) => widget.onToggleMetrics(),
          ),
          if (widget.onToggleForceRelay != null) ...[
            const SizedBox(height: 12),
            _ModeCardToggleRow(
              title: '强制中继',
              subtitle: '经中继服务器转发连接，关闭点对点直连',
              value: widget.forceAlwaysRelay,
              onChanged: widget.onToggleForceRelay,
            ),
          ],
          if (actionRows.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                color: _kTrackBg,
                borderRadius: BorderRadius.circular(10.0),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: actionRows,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ResolutionChip extends StatelessWidget {
  final String title;
  final String? dimensions;
  final bool titleTabular;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  const _ResolutionChip({
    super.key,
    required this.title,
    this.dimensions,
    this.titleTabular = false,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final animDuration =
        DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.crossFade);
    return Opacity(
      opacity: enabled ? 1.0 : 0.42,
      child: DeskLinkPressScale(
        enabled: enabled,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: enabled ? onTap : null,
            borderRadius: BorderRadius.circular(8.0),
            child: AnimatedContainer(
              duration: animDuration,
              curve: DeskLinkMotion.easeOut,
              constraints: const BoxConstraints(
                minWidth: kAndroidRailMinTouchTarget,
                minHeight: kAndroidRailMinTouchTarget,
              ),
              padding:
                  const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
              decoration: BoxDecoration(
                color: selected ? _kAccentBlue : _kTrackBg,
                borderRadius: BorderRadius.circular(8.0),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? _kInkPrimary : _kInkPrimarySoft,
                      fontSize: 12.0,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      fontFeatures: titleTabular
                          ? const [FontFeature.tabularFigures()]
                          : null,
                    ),
                  ),
                  if (dimensions != null) ...[
                    const SizedBox(height: 1.5),
                    Text(
                      dimensions!,
                      maxLines: 1,
                      style: TextStyle(
                        color: selected ? _kInkPrimarySoft : _kInkSecondary,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w500,
                        fontFeatures: const [FontFeature.tabularFigures()],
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
}

class _QuickSquareTileSpec {
  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback? onTap;

  const _QuickSquareTileSpec({
    required this.label,
    required this.icon,
    this.active = false,
    this.onTap,
  });
}

class _QuickSquareTile extends StatelessWidget {
  final _QuickSquareTileSpec spec;

  const _QuickSquareTile({required this.spec});

  @override
  Widget build(BuildContext context) {
    final enabled = spec.onTap != null;
    final animDuration =
        DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.crossFade);
    return Opacity(
      opacity: enabled ? 1.0 : 0.42,
      child: Center(
        child: DeskLinkPressScale(
          enabled: enabled,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: enabled
                  ? () {
                      unawaited(
                        spec.label == '退出远控'
                            ? DeskLinkHaptics.medium()
                            : DeskLinkHaptics.selection(),
                      );
                      spec.onTap!();
                    }
                  : null,
              borderRadius: BorderRadius.circular(12.0),
              child: AnimatedContainer(
                duration: animDuration,
                curve: DeskLinkMotion.easeOut,
                width: 64.0,
                height: 64.0,
                decoration: BoxDecoration(
                  color: spec.active ? _kAccentBlue : _kCardBg,
                  borderRadius: BorderRadius.circular(12.0),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 4.0),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(spec.icon, size: 22.0, color: _kInkPrimary),
                    const SizedBox(height: 5.0),
                    Text(
                      spec.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: _kInkPrimary,
                        fontSize: 11.0,
                        fontWeight: FontWeight.w500,
                        height: 1.15,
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
}

class _ModeSegmentTab extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  const _ModeSegmentTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onTap = this.onTap;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap == null
            ? null
            : () {
                unawaited(DeskLinkHaptics.selection());
                onTap();
              },
        borderRadius: BorderRadius.circular(8.0),
        child: Container(
          height: 44.0,
          decoration: BoxDecoration(
            color: selected ? _kAccentBlue : Colors.transparent,
            borderRadius: BorderRadius.circular(8.0),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Padding(
                padding: EdgeInsets.only(bottom: selected ? 4.0 : 0.0),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected ? _kInkPrimary : _kInkSecondary,
                    fontSize: 13.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
              if (selected)
                Positioned(
                  bottom: 5.0,
                  child: Container(
                    width: 10.0,
                    height: 2.0,
                    decoration: BoxDecoration(
                      color: _kInkPrimary,
                      borderRadius: BorderRadius.circular(1.0),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeCardToggleRow extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  const _ModeCardToggleRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: enabled
              ? () {
                  unawaited(DeskLinkHaptics.selection());
                  onChanged!(!value);
                }
              : null,
          borderRadius: BorderRadius.circular(8.0),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: _kInkPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 3.0),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: _kInkSecondary,
                        fontSize: 12.0,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10.0),
              _UuSwitch(
                value: value,
                onChanged: onChanged,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UuSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const _UuSwitch({
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    return Semantics(
      toggled: value,
      enabled: enabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled
            ? () {
                unawaited(DeskLinkHaptics.selection());
                onChanged!(!value);
              }
            : null,
        child: SizedBox(
          width: 48.0,
          height: kAndroidRailMinTouchTarget,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              width: 44.0,
              height: 24.0,
              padding: const EdgeInsets.all(2.5),
              decoration: BoxDecoration(
                color: value ? _kAccentBlue : _kTrackBg,
                borderRadius: BorderRadius.circular(12.0),
              ),
              child: AnimatedAlign(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                alignment:
                    value ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  width: 19.0,
                  height: 19.0,
                  decoration: const BoxDecoration(
                    color: _kInkPrimary,
                    shape: BoxShape.circle,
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

class _DrawerSubLabel extends StatelessWidget {
  final String label;

  const _DrawerSubLabel({required this.label});

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: const TextStyle(
        color: _kInkSecondary,
        fontSize: 12.0,
        fontWeight: FontWeight.w500,
      ),
    );
  }
}

class _MatteActionTile extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color backgroundColor;
  final VoidCallback onTap;

  const _MatteActionTile({
    required this.label,
    required this.icon,
    this.backgroundColor = _kTrackBg,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: () {
          unawaited(DeskLinkHaptics.selection());
          onTap();
        },
        borderRadius: BorderRadius.circular(10.0),
        child: Container(
          constraints: const BoxConstraints(
            minWidth: kAndroidRailMinTouchTarget,
            minHeight: kAndroidRailMinTouchTarget,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(10.0),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15.5, color: _kInkPrimary),
              const SizedBox(width: 5.0),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _kInkPrimary,
                    fontSize: 12.0,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MatteCompactPill extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onTap;

  const _MatteCompactPill({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: () {
          unawaited(DeskLinkHaptics.selection());
          onTap();
        },
        borderRadius: BorderRadius.circular(8.0),
        child: Container(
          constraints: const BoxConstraints(
            minWidth: kAndroidRailMinTouchTarget,
            minHeight: kAndroidRailMinTouchTarget,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10.0),
          decoration: BoxDecoration(
            color: _kTrackBg,
            borderRadius: BorderRadius.circular(8.0),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14.5, color: _kInkPrimary),
              const SizedBox(width: 4.0),
              Text(
                label,
                style: const TextStyle(
                  color: _kInkPrimary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SegmentOption<T> {
  final T value;
  final String label;
  final bool enabled;

  const _SegmentOption({
    required this.value,
    required this.label,
    this.enabled = true,
  });
}

class _MatteSegmentedControl<T> extends StatelessWidget {
  final T value;
  final List<_SegmentOption<T>> options;
  final ValueChanged<T>? onChanged;

  const _MatteSegmentedControl({
    required this.value,
    required this.options,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final controlEnabled = onChanged != null;
    return Container(
      padding: const EdgeInsets.all(4.0),
      decoration: BoxDecoration(
        color: _kTrackBg,
        borderRadius: BorderRadius.circular(10.0),
      ),
      child: Row(
        children: [
          for (final opt in options)
            Expanded(
              child: Opacity(
                opacity: (controlEnabled && opt.enabled) ? 1.0 : 0.42,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: (controlEnabled && opt.enabled)
                        ? () {
                            unawaited(DeskLinkHaptics.selection());
                            onChanged!(opt.value);
                          }
                        : null,
                    borderRadius: BorderRadius.circular(7.0),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: kAndroidRailMinTouchTarget,
                      ),
                      child: Center(
                        widthFactor: 1.0,
                        heightFactor: 1.0,
                        child: Container(
                          height: 34.0,
                          padding: const EdgeInsets.symmetric(horizontal: 4.0),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: opt.value == value
                                ? _kAccentBlue
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(7.0),
                          ),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              opt.label,
                              maxLines: 1,
                              style: TextStyle(
                                color: opt.value == value
                                    ? _kInkPrimary
                                    : _kInkSecondary,
                                fontSize: 12.0,
                                fontWeight: opt.value == value
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DrawerNavRow extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onTap;

  const _DrawerNavRow({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onTap == null ? 0.42 : 1.0,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap == null
              ? null
              : () {
                  unawaited(DeskLinkHaptics.selection());
                  onTap!();
                },
          borderRadius: BorderRadius.circular(10.0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 46.0),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12.0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      style: const TextStyle(
                        color: _kInkPrimary,
                        fontSize: 13.0,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  Icon(icon, size: 17.0, color: _kInkSecondary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

typedef AndroidDirectComboDispatcher = void Function(
  String keyName, {
  bool ctrl,
  bool alt,
  bool shift,
  bool command,
});

class _AccessoryKeySpec {
  final String label;
  final String keyName;
  final IconData? icon;
  final bool repeatable;

  const _AccessoryKeySpec({
    required this.label,
    required this.keyName,
    this.icon,
    this.repeatable = false,
  });
}

class _DirectComboSpec {
  final String label;
  final String keyName;
  final bool ctrl;

  const _DirectComboSpec({
    required this.label,
    required this.keyName,
    this.ctrl = false,
  });
}

const List<_AccessoryKeySpec> _accessoryLeadingKeys = [
  _AccessoryKeySpec(label: 'Esc', keyName: 'VK_ESCAPE'),
  _AccessoryKeySpec(label: 'Tab', keyName: 'VK_TAB'),
];

const List<_AccessoryKeySpec> _accessoryArrowKeys = [
  _AccessoryKeySpec(
      label: '←',
      keyName: 'VK_LEFT',
      icon: Icons.keyboard_arrow_left,
      repeatable: true),
  _AccessoryKeySpec(
      label: '↑',
      keyName: 'VK_UP',
      icon: Icons.keyboard_arrow_up,
      repeatable: true),
  _AccessoryKeySpec(
      label: '↓',
      keyName: 'VK_DOWN',
      icon: Icons.keyboard_arrow_down,
      repeatable: true),
  _AccessoryKeySpec(
      label: '→',
      keyName: 'VK_RIGHT',
      icon: Icons.keyboard_arrow_right,
      repeatable: true),
];

const List<_AccessoryKeySpec> _accessoryTrailingKeys = [
  _AccessoryKeySpec(label: 'Enter', keyName: 'VK_RETURN'),
  _AccessoryKeySpec(
      label: '⌫',
      keyName: 'VK_BACK',
      icon: Icons.backspace_outlined,
      repeatable: true),
];

const List<_DirectComboSpec> _accessorySecondaryCombos = [
  _DirectComboSpec(label: 'Ctrl+C', keyName: 'VK_C', ctrl: true),
  _DirectComboSpec(label: 'Ctrl+V', keyName: 'VK_V', ctrl: true),
  _DirectComboSpec(label: 'Ctrl+Z', keyName: 'VK_Z', ctrl: true),
  _DirectComboSpec(label: 'Ctrl+A', keyName: 'VK_A', ctrl: true),
  _DirectComboSpec(label: 'Ctrl+S', keyName: 'VK_S', ctrl: true),
  _DirectComboSpec(label: 'Del', keyName: 'VK_DELETE'),
];

/// Compact matte-dark keyboard accessory strip mounted while system keyboard is visible.
class AndroidKeyboardAccessoryBar extends StatefulWidget {
  static const Key pcKeyboardKey = ValueKey('android-accessory-pc-keyboard');
  static const Key multilineInputKey =
      ValueKey('android-accessory-multiline-input');
  static const Key pasteKey = ValueKey('android-accessory-paste');
  static const Key hideKeyboardKey =
      ValueKey('android-accessory-hide-keyboard');

  final CodingModifierController modifierController;
  final VoidCallback onHideKeyboard;
  final VoidCallback? onSwitchToPcKeyboard;
  final VoidCallback? onOpenPromptComposer;
  final SessionKeyDispatcher onDispatchKey;
  final AndroidDirectComboDispatcher? onDirectCombo;
  final VoidCallback? onInterrupt;
  final Future<void> Function()? onPaste;
  final bool readOnly;

  const AndroidKeyboardAccessoryBar({
    super.key,
    required this.modifierController,
    required this.onHideKeyboard,
    this.onSwitchToPcKeyboard,
    this.onOpenPromptComposer,
    required this.onDispatchKey,
    this.onDirectCombo,
    this.onInterrupt,
    this.onPaste,
    this.readOnly = false,
  });

  @override
  State<AndroidKeyboardAccessoryBar> createState() =>
      _AndroidKeyboardAccessoryBarState();
}

class _AndroidKeyboardAccessoryBarState
    extends State<AndroidKeyboardAccessoryBar> {
  static const Duration _repeatInitialDelay = Duration(milliseconds: 350);
  static const Duration _repeatInterval = Duration(milliseconds: 65);
  static const double _repeatCancelSlopDp = 10.0;

  Timer? _repeatDelayTimer;
  Timer? _repeatTickTimer;
  Offset? _repeatDownPos;
  String? _repeatKeyName;
  bool _repeatDidFire = false;

  @override
  void didUpdateWidget(covariant AndroidKeyboardAccessoryBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.readOnly && widget.readOnly) {
      _cancelAutoRepeat();
    }
  }

  @override
  void dispose() {
    _cancelAutoRepeat();
    super.dispose();
  }

  void _cancelAutoRepeat() {
    _repeatDelayTimer?.cancel();
    _repeatDelayTimer = null;
    _repeatTickTimer?.cancel();
    _repeatTickTimer = null;
    _repeatDownPos = null;
    _repeatKeyName = null;
  }

  void _startAutoRepeat(String keyName, Offset downPosition) {
    if (widget.readOnly) return;
    _cancelAutoRepeat();
    _repeatDidFire = false;
    _repeatDownPos = downPosition;
    _repeatKeyName = keyName;
    _repeatDelayTimer = Timer(_repeatInitialDelay, () {
      if (!mounted || widget.readOnly || _repeatKeyName != keyName) return;
      _repeatDidFire = true;
      _sendKey(keyName);
      _repeatTickTimer = Timer.periodic(_repeatInterval, (_) {
        if (!mounted || widget.readOnly || _repeatKeyName != keyName) {
          _cancelAutoRepeat();
          return;
        }
        _sendKey(keyName);
      });
    });
  }

  void _handleRepeatPointerMove(PointerMoveEvent event, String keyName) {
    if (_repeatKeyName != keyName || _repeatDownPos == null) return;
    if ((event.position - _repeatDownPos!).distance > _repeatCancelSlopDp) {
      _cancelAutoRepeat();
    }
  }

  void _sendKey(String keyName) {
    if (widget.readOnly) return;
    sendKeyWithCodingModifiers(
      dispatch: widget.onDispatchKey,
      modifierController: widget.modifierController,
      keyName: keyName,
    );
  }

  void _sendDirectCombo(_DirectComboSpec spec) {
    if (widget.readOnly) return;
    if (widget.onDirectCombo != null) {
      widget.onDirectCombo!(
        spec.keyName,
        ctrl: spec.ctrl,
      );
      return;
    }
    sendWrappedKeyCombo(
      widget.onDispatchKey,
      spec.keyName,
      ctrl: spec.ctrl,
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: ColoredBox(
        color: _kAccessoryBg,
        child: SizedBox(
          height: kAndroidKeyboardAccessoryHeight,
          child: Material(
            type: MaterialType.transparency,
            child: AnimatedBuilder(
              animation: widget.modifierController,
              builder: (context, _) {
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 6.0),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildIconKey(
                        key: AndroidKeyboardAccessoryBar.pcKeyboardKey,
                        icon: Icons.keyboard_alt_outlined,
                        tooltip: 'PC全键盘',
                        backgroundColor: _kKeycapFuncBg,
                        onTap: widget.readOnly
                            ? null
                            : widget.onSwitchToPcKeyboard,
                      ),
                      const SizedBox(width: 4.0),
                      _buildIconKey(
                        key: AndroidKeyboardAccessoryBar.multilineInputKey,
                        icon: Icons.edit_note_outlined,
                        tooltip: '多行输入',
                        backgroundColor: _kKeycapFuncBg,
                        onTap: widget.readOnly
                            ? null
                            : widget.onOpenPromptComposer,
                      ),
                      const SizedBox(width: 6.0),
                      for (final spec in _accessoryLeadingKeys) ...[
                        _buildKeyCap(spec),
                        const SizedBox(width: 4.0),
                      ],
                      _buildModifierKey('Ctrl', CodingModifier.ctrl),
                      const SizedBox(width: 4.0),
                      _buildModifierKey('Alt', CodingModifier.alt),
                      const SizedBox(width: 4.0),
                      _buildModifierKey('Shift', CodingModifier.shift),
                      const SizedBox(width: 4.0),
                      _buildModifierKey('Win', CodingModifier.win),
                      const SizedBox(width: 6.0),
                      for (final spec in _accessoryArrowKeys) ...[
                        _buildKeyCap(spec),
                        const SizedBox(width: 4.0),
                      ],
                      const SizedBox(width: 2.0),
                      _buildActionKey(
                        key: AndroidKeyboardAccessoryBar.pasteKey,
                        label: '粘贴',
                        backgroundColor: _kKeycapFuncBg,
                        onTap: (widget.readOnly || widget.onPaste == null)
                            ? null
                            : () => unawaited(widget.onPaste!()),
                      ),
                      const SizedBox(width: 4.0),
                      _buildIconKey(
                        key: AndroidKeyboardAccessoryBar.hideKeyboardKey,
                        icon: Icons.keyboard_hide_outlined,
                        tooltip: '收起键盘',
                        backgroundColor: _kKeycapFuncBg,
                        onTap: widget.onHideKeyboard,
                      ),
                      const SizedBox(width: 6.0),
                      for (final spec in _accessoryTrailingKeys) ...[
                        _buildKeyCap(spec),
                        const SizedBox(width: 4.0),
                      ],
                      const SizedBox(width: kAndroidDrawerInterruptGuardGap),
                      _buildActionKey(
                        label: '^C',
                        backgroundColor: _kKeycapFuncBg,
                        foregroundColor: _kWarnAmber,
                        onTap: widget.readOnly ? null : widget.onInterrupt,
                      ),
                      const SizedBox(width: kAndroidDrawerInterruptGuardGap),
                      for (final combo in _accessorySecondaryCombos) ...[
                        _buildActionKey(
                          label: combo.label,
                          backgroundColor: _kKeycapNormalBg,
                          onTap: widget.readOnly
                              ? null
                              : () => _sendDirectCombo(combo),
                        ),
                        const SizedBox(width: 4.0),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIconKey({
    Key? key,
    required IconData icon,
    required String tooltip,
    Color backgroundColor = _kKeycapFuncBg,
    VoidCallback? onTap,
  }) {
    return Opacity(
      opacity: onTap == null ? 0.38 : 1.0,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          key: key,
          onTap: onTap == null
              ? null
              : () {
                  unawaited(DeskLinkHaptics.selection());
                  onTap();
                },
          borderRadius: BorderRadius.circular(6.0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: kAndroidRailMinTouchTarget,
              minHeight: kAndroidRailMinTouchTarget,
            ),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: Container(
                height: 30.0,
                constraints: const BoxConstraints(minWidth: 36.0),
                padding: const EdgeInsets.symmetric(horizontal: 8.0),
                decoration: BoxDecoration(
                  color: backgroundColor,
                  borderRadius: BorderRadius.circular(6.0),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 17.0, color: _kInkPrimary),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActionKey({
    Key? key,
    required String label,
    Color backgroundColor = _kKeycapNormalBg,
    Color foregroundColor = _kInkPrimary,
    VoidCallback? onTap,
  }) {
    return Opacity(
      opacity: onTap == null ? 0.38 : 1.0,
      child: InkWell(
        key: key,
        onTap: onTap == null
            ? null
            : () {
                unawaited(
                  label == '^C'
                      ? DeskLinkHaptics.medium()
                      : DeskLinkHaptics.selection(),
                );
                onTap();
              },
        borderRadius: BorderRadius.circular(6.0),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: kAndroidRailMinTouchTarget,
            minHeight: kAndroidRailMinTouchTarget,
          ),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Container(
              height: 30.0,
              padding: const EdgeInsets.symmetric(horizontal: 9.0),
              decoration: BoxDecoration(
                color: backgroundColor,
                borderRadius: BorderRadius.circular(6.0),
              ),
              alignment: Alignment.center,
              child: Text(
                label,
                style: TextStyle(
                  color: foregroundColor,
                  fontSize: 12.0,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKeyCap(_AccessoryKeySpec spec) {
    final enabled = !widget.readOnly;
    final keyCap = InkWell(
      onTap: enabled
          ? () {
              if (_repeatDidFire) {
                _repeatDidFire = false;
                return;
              }
              unawaited(DeskLinkHaptics.selection());
              _sendKey(spec.keyName);
            }
          : null,
      borderRadius: BorderRadius.circular(6.0),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: kAndroidRailMinTouchTarget,
          minHeight: kAndroidRailMinTouchTarget,
        ),
        child: Center(
          widthFactor: 1.0,
          heightFactor: 1.0,
          child: Container(
            height: 30.0,
            constraints: const BoxConstraints(minWidth: 36.0),
            padding: const EdgeInsets.symmetric(horizontal: 8.0),
            decoration: BoxDecoration(
              color: _kKeycapNormalBg,
              borderRadius: BorderRadius.circular(6.0),
            ),
            alignment: Alignment.center,
            child: spec.icon != null
                ? Icon(spec.icon, size: 16.0, color: _kInkPrimary)
                : Text(
                    spec.label,
                    style: const TextStyle(
                      color: _kInkPrimary,
                      fontSize: 12.0,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
          ),
        ),
      ),
    );

    final wrapped = spec.repeatable && enabled
        ? Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (e) => _startAutoRepeat(spec.keyName, e.position),
            onPointerMove: (e) => _handleRepeatPointerMove(e, spec.keyName),
            onPointerUp: (_) => _cancelAutoRepeat(),
            onPointerCancel: (_) => _cancelAutoRepeat(),
            child: keyCap,
          )
        : keyCap;

    return Opacity(
      opacity: enabled ? 1.0 : 0.38,
      child: Tooltip(
        message: spec.label,
        child: wrapped,
      ),
    );
  }

  Widget _buildModifierKey(String label, CodingModifier modifier) {
    final state = widget.modifierController.stateOf(modifier);
    final armed = state != CodingModifierState.off;
    final bg = armed ? _kAccentBlue : _kKeycapFuncBg;
    const fg = _kInkPrimary;
    final enabled = !widget.readOnly;

    return Opacity(
      opacity: enabled ? 1.0 : 0.38,
      child: Semantics(
        button: true,
        toggled: armed,
        label: '$label ${state.name}',
        child: InkWell(
          onTap: enabled
              ? () {
                  widget.modifierController.tap(modifier);
                  unawaited(
                    widget.modifierController.stateOf(modifier) ==
                            CodingModifierState.locked
                        ? DeskLinkHaptics.medium()
                        : DeskLinkHaptics.selection(),
                  );
                }
              : null,
          borderRadius: BorderRadius.circular(6.0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: kAndroidRailMinTouchTarget,
              minHeight: kAndroidRailMinTouchTarget,
            ),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: Container(
                height: 30.0,
                constraints: const BoxConstraints(minWidth: 38.0),
                padding: const EdgeInsets.symmetric(horizontal: 8.0),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(6.0),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        color: fg,
                        fontSize: 12.0,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (state == CodingModifierState.oneShot) ...[
                      const SizedBox(width: 4.0),
                      Container(
                        width: 4.5,
                        height: 4.5,
                        decoration: const BoxDecoration(
                          color: fg,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ] else if (state == CodingModifierState.locked) ...[
                      const SizedBox(width: 3.0),
                      const Icon(Icons.lock, size: 10.0, color: fg),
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
}
