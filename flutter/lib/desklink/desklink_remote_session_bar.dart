import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';

import 'desklink_motion.dart';
import 'desklink_theme.dart';

/// Compact tab descriptor rendered inline inside [DeskLinkRemoteSessionBar]
/// when multiple remote sessions share one window.
class DeskLinkSessionTabItem {
  final String id;
  final String label;
  final bool isConnected;
  final bool isSelected;

  const DeskLinkSessionTabItem({
    required this.id,
    required this.label,
    this.isConnected = false,
    this.isSelected = false,
  });
}

/// Formats an active remote session duration as `HH:MM:SS`.
String formatDeskLinkSessionDuration(Duration duration) {
  final safeSeconds = duration.isNegative ? 0 : duration.inSeconds;
  final hours = safeSeconds ~/ 3600;
  final minutes = (safeSeconds % 3600) ~/ 60;
  final seconds = safeSeconds % 60;
  String twoDigits(int v) => v.toString().padLeft(2, '0');
  return '${twoDigits(hours)}:${twoDigits(minutes)}:${twoDigits(seconds)}';
}

/// Formats a remote monitor label with optional resolution, or `'全部屏幕'`
/// for [kAllDisplayValue].
String formatDeskLinkDisplayLabel(
  int index, {
  int? width,
  int? height,
}) {
  if (index == kAllDisplayValue) {
    return '全部屏幕';
  }
  final normalized = index < 0 ? 0 : index;
  if (width != null && width > 0 && height != null && height > 0) {
    return '显示器 ${normalized + 1} ($width×$height)';
  }
  return '显示器 ${normalized + 1}';
}

String _compactDisplayLabelForIndex(int index) {
  if (index == kAllDisplayValue) {
    return '全部屏幕';
  }
  final normalized = index < 0 ? 0 : index;
  return '显示器 ${normalized + 1}';
}

String _displayLabelForIndex(
  int index, {
  List<String> displayLabels = const <String>[],
}) {
  if (index == kAllDisplayValue) {
    return '全部屏幕';
  }
  final normalized = index < 0 ? 0 : index;
  if (normalized < displayLabels.length) {
    final label = displayLabels[normalized].trim();
    if (label.isNotEmpty) {
      return label;
    }
  }
  return '显示器 ${normalized + 1}';
}

/// Live transport path classification shown in [DeskLinkRemoteSessionBar].
enum DeskLinkConnectionMode { direct, tailscale, relay }

bool get _isRunningInTest =>
    isTest || (!kIsWeb && Platform.environment['FLUTTER_TEST'] == 'true');

Color _resolveLinkDotColor(
  BuildContext context, {
  required bool isConnected,
  DeskLinkConnectionMode? connectionMode,
}) {
  if (!isConnected) {
    return DeskLinkTheme.warningColor;
  }
  switch (connectionMode) {
    case DeskLinkConnectionMode.tailscale:
      return DeskLinkTheme.actionBlue(context);
    case DeskLinkConnectionMode.relay:
      return DeskLinkTheme.warningColor;
    case DeskLinkConnectionMode.direct:
    case null:
      return DeskLinkTheme.onlineColor;
  }
}

String _resolveLinkTooltip({
  required bool isConnected,
  DeskLinkConnectionMode? connectionMode,
}) {
  if (!isConnected) return '正在建立连接';
  switch (connectionMode) {
    case DeskLinkConnectionMode.tailscale:
      return 'Tailscale 链路 · 点击查看网络统计';
    case DeskLinkConnectionMode.relay:
      return '中继链路 · 点击查看网络统计';
    case DeskLinkConnectionMode.direct:
      return 'P2P 直连 · 点击查看网络统计';
    case null:
      return '网络统计';
  }
}

/// Resolves a compact connection mode pill from FFI direct/stream metadata.
DeskLinkConnectionMode? resolveDeskLinkConnectionMode({
  bool? direct,
  String? streamType,
}) {
  final upper = (streamType ?? '').trim().toUpperCase();
  if (direct == false || upper == 'RELAY') {
    return DeskLinkConnectionMode.relay;
  }
  if (upper.contains('TAILSCALE')) {
    return DeskLinkConnectionMode.tailscale;
  }
  if (direct == true ||
      upper == 'UDP' ||
      upper == 'TCP' ||
      upper == 'KCP' ||
      upper == 'IPV6' ||
      upper.startsWith('WEBRTC')) {
    return DeskLinkConnectionMode.direct;
  }
  return null;
}

/// Custom-painted 3-bar signal strength indicator colored by RTT and loss rate.
class DeskLinkSignalBarsIcon extends StatelessWidget {
  final int? latencyMs;
  final double? lossRate;
  final bool isConnected;
  final double size;

  const DeskLinkSignalBarsIcon({
    super.key,
    this.latencyMs,
    this.lossRate,
    this.isConnected = true,
    this.size = 14.0,
  });

  @override
  Widget build(BuildContext context) {
    final (int litBars, Color activeColor) = _resolveSignalVisual();
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _SignalBarsPainter(
          litBars: litBars,
          activeColor: activeColor,
          inactiveColor: const Color(0xFF9CA3AF).withOpacity(0.45),
        ),
      ),
    );
  }

  (int, Color) _resolveSignalVisual() {
    if (!isConnected) {
      return (1, const Color(0xFFF59E0B));
    }
    final rtt = latencyMs;
    final loss = lossRate;
    if ((rtt != null && rtt > 120) || (loss != null && loss >= 10.0)) {
      return (1, const Color(0xFFEF4444));
    }
    if ((rtt != null && rtt >= 50) || (loss != null && loss >= 3.0)) {
      return (2, const Color(0xFFF59E0B));
    }
    return (3, const Color(0xFF22C55E));
  }
}

class _SignalBarsPainter extends CustomPainter {
  final int litBars;
  final Color activeColor;
  final Color inactiveColor;

  const _SignalBarsPainter({
    required this.litBars,
    required this.activeColor,
    required this.inactiveColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final barWidth = (size.width * 0.21).clamp(2.0, 3.2);
    final gap = (size.width - barWidth * 3) / 2;
    final bottom = size.height * 0.92;
    const heightRatios = <double>[0.40, 0.68, 0.96];

    for (var i = 0; i < 3; i++) {
      final h = size.height * heightRatios[i];
      final left = i * (barWidth + gap);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, bottom - h, barWidth, h),
        Radius.circular(barWidth / 2),
      );
      final paint = Paint()
        ..color = i < litBars ? activeColor : inactiveColor
        ..style = PaintingStyle.fill;
      canvas.drawRRect(rect, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SignalBarsPainter oldDelegate) {
    return oldDelegate.litBars != litBars ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.inactiveColor != inactiveColor;
  }
}

class _TwoRowSliderIcon extends StatelessWidget {
  final double size;
  final Color color;

  const _TwoRowSliderIcon({
    this.size = 15.0,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _TwoRowSliderPainter(color: color),
      ),
    );
  }
}

class _TwoRowSliderPainter extends CustomPainter {
  final Color color;

  const _TwoRowSliderPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final thumbRadius = size.width * 0.145;
    final topY = size.height * 0.30;
    final bottomY = size.height * 0.70;
    final leftX = size.width * 0.10;
    final rightX = size.width * 0.90;
    final topThumbX = size.width * 0.36;
    final bottomThumbX = size.width * 0.66;

    // Top track + left-ish hollow knob
    canvas.drawLine(
      Offset(leftX, topY),
      Offset(topThumbX - thumbRadius, topY),
      stroke,
    );
    canvas.drawLine(
      Offset(topThumbX + thumbRadius, topY),
      Offset(rightX, topY),
      stroke,
    );
    canvas.drawCircle(Offset(topThumbX, topY), thumbRadius, stroke);

    // Bottom track + right-ish hollow knob
    canvas.drawLine(
      Offset(leftX, bottomY),
      Offset(bottomThumbX - thumbRadius, bottomY),
      stroke,
    );
    canvas.drawLine(
      Offset(bottomThumbX + thumbRadius, bottomY),
      Offset(rightX, bottomY),
      stroke,
    );
    canvas.drawCircle(Offset(bottomThumbX, bottomY), thumbRadius, stroke);
  }

  @override
  bool shouldRepaint(covariant _TwoRowSliderPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _BarBrandMark extends StatelessWidget {
  final double size;
  final double borderRadius;

  const _BarBrandMark({
    this.size = 18,
    this.borderRadius = 4,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(borderRadius);
    return ClipRRect(
      borderRadius: radius,
      child: Image.asset(
        'assets/icon.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.high,
        errorBuilder: (_, __, ___) => Container(
          width: size,
          height: size,
          color: DeskLinkTheme.darkElevated,
          alignment: Alignment.center,
          child: Icon(
            Icons.link_rounded,
            size: size * 0.60,
            color: Colors.white,
          ),
        ),
      ),
    );
  }
}

class _BreathingCollapsedPill extends StatefulWidget {
  final bool animate;

  const _BreathingCollapsedPill({
    super.key,
    required this.animate,
  });

  @override
  State<_BreathingCollapsedPill> createState() =>
      _BreathingCollapsedPillState();
}

class _BreathingCollapsedPillState extends State<_BreathingCollapsedPill>
    with SingleTickerProviderStateMixin {
  static const double _pillWidth = 32.0;
  static const double _pillHeight = 4.0;
  AnimationController? _controller;

  bool _shouldAnimate(BuildContext context) {
    if (!widget.animate || _isRunningInTest) return false;
    return !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);
  }

  void _syncController(BuildContext context) {
    if (_shouldAnimate(context)) {
      _controller ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1400),
      )..repeat(reverse: true);
    } else {
      _controller?.dispose();
      _controller = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncController(context);
  }

  @override
  void didUpdateWidget(covariant _BreathingCollapsedPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animate != widget.animate) {
      _syncController(context);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pill = Container(
      width: _pillWidth,
      height: _pillHeight,
      decoration: BoxDecoration(
        color: DeskLinkTheme.elevatedColor(context).withOpacity(0.92),
        borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
        border: Border.all(
          color: DeskLinkTheme.borderColor(context),
          width: 0.75,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.22),
            blurRadius: 6,
            offset: const Offset(0, 1),
          ),
        ],
      ),
    );
    final controller = _controller;
    if (controller == null) {
      return pill;
    }
    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        final t = Curves.easeInOut.transform(controller.value);
        return Opacity(
          opacity: 0.52 + 0.44 * t,
          child: child,
        );
      },
      child: pill,
    );
  }
}

/// Crisp Chrome-style neutral matte header bar (`40px`) for Windows remote sessions.
class DeskLinkRemoteSessionBar extends StatefulWidget {
  static const Color barBgColor = Color(0xFFE3E7EE);
  static const Color primaryTextColor = Color(0xFF1F2937);

  final String deviceName;
  final bool isConnected;
  final Duration connectedDuration;
  final DeskLinkConnectionMode? connectionMode;
  final int? latencyMs;
  final double? lossRate;
  final int displayCount;
  final int currentDisplay;
  final List<String> displayLabels;
  final List<DeskLinkSessionTabItem> tabs;
  final bool controlCenterOpen;
  final bool networkStatsOpen;
  final bool audioMuted;
  final bool isMaximized;
  final bool isRelativeMouseMode;
  final bool? showWindowControls;
  final bool autoHide;
  final bool? pinned;
  final Duration autoHideDelay;
  final GlobalKey? networkStatsAnchorKey;
  final GlobalKey? controlCenterAnchorKey;
  final ValueChanged<int>? onSelectDisplay;
  final ValueChanged<String>? onSelectTab;
  final ValueChanged<String>? onCloseTab;
  final VoidCallback? onToggleNetworkStats;
  final VoidCallback? onToggleAudioMute;
  final VoidCallback? onToggleControlCenter;
  final ValueChanged<bool>? onTogglePin;
  final VoidCallback? onMinimize;
  final VoidCallback? onToggleMaximize;
  final VoidCallback? onClose;
  final VoidCallback? onStartDragging;

  const DeskLinkRemoteSessionBar({
    super.key,
    required this.deviceName,
    this.isConnected = false,
    this.connectedDuration = Duration.zero,
    this.connectionMode,
    this.latencyMs,
    this.lossRate,
    this.displayCount = 1,
    this.currentDisplay = 0,
    this.displayLabels = const <String>[],
    this.tabs = const <DeskLinkSessionTabItem>[],
    this.controlCenterOpen = false,
    this.networkStatsOpen = false,
    this.audioMuted = false,
    this.isMaximized = false,
    this.isRelativeMouseMode = false,
    this.showWindowControls,
    this.autoHide = false,
    this.pinned,
    this.autoHideDelay = const Duration(milliseconds: 2200),
    this.networkStatsAnchorKey,
    this.controlCenterAnchorKey,
    this.onSelectDisplay,
    this.onSelectTab,
    this.onCloseTab,
    this.onToggleNetworkStats,
    this.onToggleAudioMute,
    this.onToggleControlCenter,
    this.onTogglePin,
    this.onMinimize,
    this.onToggleMaximize,
    this.onClose,
    this.onStartDragging,
  });

  @override
  State<DeskLinkRemoteSessionBar> createState() =>
      _DeskLinkRemoteSessionBarState();
}

class _DeskLinkRemoteSessionBarState extends State<DeskLinkRemoteSessionBar> {
  bool _barVisible = true;
  bool _pointerHovering = false;
  late bool _internalPinned = !widget.autoHide;
  Timer? _hideTimer;

  bool get _effectivePinned => widget.pinned ?? _internalPinned;

  bool get _shouldStayVisible =>
      !widget.autoHide ||
      _effectivePinned ||
      _pointerHovering ||
      widget.controlCenterOpen ||
      widget.networkStatsOpen;

  @override
  void initState() {
    super.initState();
    if (widget.autoHide && !_effectivePinned) {
      _scheduleAutoHide();
    }
  }

  @override
  void didUpdateWidget(covariant DeskLinkRemoteSessionBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.autoHide && widget.autoHide) {
      _internalPinned = widget.pinned ?? false;
      _barVisible = true;
      _scheduleAutoHide();
    } else if (oldWidget.autoHide && !widget.autoHide) {
      _hideTimer?.cancel();
      _hideTimer = null;
      _barVisible = true;
      _pointerHovering = false;
    } else if (widget.autoHide) {
      if (_shouldStayVisible) {
        _hideTimer?.cancel();
        _hideTimer = null;
        _barVisible = true;
      } else {
        _scheduleAutoHide();
      }
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  void _scheduleAutoHide() {
    _hideTimer?.cancel();
    _hideTimer = null;
    if (_shouldStayVisible) {
      return;
    }
    _hideTimer = Timer(widget.autoHideDelay, () {
      if (!mounted || _shouldStayVisible) return;
      setState(() => _barVisible = false);
    });
  }

  void _revealBar({bool hovering = false}) {
    _hideTimer?.cancel();
    _hideTimer = null;
    if ((hovering && !_pointerHovering) || !_barVisible) {
      setState(() {
        if (hovering) {
          _pointerHovering = true;
        }
        _barVisible = true;
      });
    }
    if (!hovering && !_shouldStayVisible) {
      _scheduleAutoHide();
    }
  }

  void _onPointerExit() {
    if (_pointerHovering) {
      setState(() => _pointerHovering = false);
    }
    _scheduleAutoHide();
  }

  void _handleTogglePin() {
    final nextPinned = !_effectivePinned;
    if (widget.pinned == null) {
      setState(() {
        _internalPinned = nextPinned;
        if (nextPinned) {
          _barVisible = true;
        }
      });
    }
    widget.onTogglePin?.call(nextPinned);
    if (nextPinned) {
      _hideTimer?.cancel();
      _hideTimer = null;
    } else {
      _scheduleAutoHide();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final barBg = isDark
        ? DeskLinkTheme.darkSidebar
        : DeskLinkRemoteSessionBar.barBgColor;
    final primaryFg = isDark
        ? DeskLinkTheme.darkTextPrimary
        : DeskLinkRemoteSessionBar.primaryTextColor;
    final mutedFg = isDark
        ? DeskLinkTheme.darkTextMuted
        : const Color(0xFF6B7280);
    final shouldShowWindowControls =
        widget.showWindowControls ?? (!isMacOS && !kUseCompatibleUiMode);
    final statusText = widget.isConnected
        ? formatDeskLinkSessionDuration(widget.connectedDuration)
        : '连接中...';
    final hasMultiTabs = widget.tabs.length > 1;
    final showPinButton = widget.autoHide || widget.onTogglePin != null;
    final VoidCallback? singleTabCloseCallback = widget.tabs.length == 1 &&
            widget.onCloseTab != null
        ? () => widget.onCloseTab!(widget.tabs.first.id)
        : widget.onClose;

    final Widget barSurface = Container(
      height: kDeskLinkRemoteBarHeight,
      decoration: BoxDecoration(
        color: barBg,
        border: isDark
            ? const Border(
                bottom: BorderSide(
                  color: DeskLinkTheme.darkHairline,
                  width: 0.75,
                ),
              )
            : null,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final availWidth = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 1000.0;
            final isNarrow = availWidth < 740;
            final showDurationText = availWidth >= 640;
            final showLatencyText = widget.isConnected &&
                widget.latencyMs != null &&
                availWidth >= 740;
            final showRelativeMouse =
                widget.isRelativeMouseMode && availWidth >= 860;
            final winBtnWidth = isNarrow ? 34.0 : 40.0;
            final winAreaWidth =
                shouldShowWindowControls ? (winBtnWidth * 3) : 6.0;
            final macClearance = isMacOS ? 78.0 : 0.0;
            final durationBudget =
                showDurationText ? (showLatencyText ? 186.0 : 148.0) : 44.0;
            final rightToolsBudget = showPinButton ? 188.0 : 152.0;
            const leftChromeBudget = 104.0;
            final availForTabs = math.max(
              84.0,
              availWidth -
                  macClearance -
                  winAreaWidth -
                  rightToolsBudget -
                  durationBudget -
                  leftChromeBudget,
            );
            final maxNameWidth =
                math.min(148.0, math.max(36.0, availForTabs * 0.36));
            final tabMaxWidth =
                math.min(192.0, math.max(84.0, availForTabs - maxNameWidth));
            final tabMinWidth =
                isNarrow ? 0.0 : math.min(168.0, tabMaxWidth);

            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (isMacOS) const SizedBox(width: 78),
                const SizedBox(width: 12),
                const Center(
                  child: _BarBrandMark(
                    size: 18,
                    borderRadius: 4,
                  ),
                ),
                const SizedBox(width: 6),
                if (!hasMultiTabs) ...[
                  Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxNameWidth),
                      child: Text(
                        widget.deviceName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: primaryFg,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                ],
                Center(
                  child: Tooltip(
                    message: '加密远程会话',
                    waitDuration: const Duration(milliseconds: 600),
                    child: Icon(
                      Icons.verified_user_outlined,
                      size: 15,
                      color: mutedFg,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (hasMultiTabs)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: math.max(96.0, availForTabs),
                    ),
                    child: _ChromeMultiTabStrip(
                      tabs: widget.tabs,
                      minTabWidth: isNarrow ? 96 : 148,
                      maxTabWidth: 192.0,
                      onSelectTab: widget.onSelectTab,
                      onCloseTab: widget.onCloseTab,
                    ),
                  )
                else
                  _ChromeSingleDisplayTab(
                    label: _compactDisplayLabelForIndex(widget.currentDisplay),
                    minWidth: tabMinWidth,
                    maxWidth: tabMaxWidth,
                    onClose: singleTabCloseCallback,
                  ),
                const SizedBox(width: 4),
                Center(
                  child: _DisplayPickerPlusButton(
                    displayCount: widget.displayCount,
                    currentDisplay: widget.currentDisplay,
                    displayLabels: widget.displayLabels,
                    onSelectDisplay: widget.onSelectDisplay,
                  ),
                ),
                const SizedBox(width: 4),
                Center(
                  child: _NetworkStatsPillButton(
                    key: widget.networkStatsAnchorKey,
                    connectionMode: widget.connectionMode,
                    latencyMs: widget.latencyMs,
                    lossRate: widget.lossRate,
                    isConnected: widget.isConnected,
                    statusText: statusText,
                    showDurationText: showDurationText,
                    showLatencyText: showLatencyText,
                    open: widget.networkStatsOpen,
                    onTap: widget.onToggleNetworkStats,
                  ),
                ),
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onPanStart: widget.onStartDragging == null
                        ? null
                        : (_) => widget.onStartDragging!(),
                    onDoubleTap: widget.onToggleMaximize,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: showRelativeMouse
                          ? Padding(
                              padding: const EdgeInsets.only(left: 8),
                              child: _RelativeMousePill(
                                isMac: isMacOS,
                                compact: availWidth < 960,
                              ),
                            )
                          : const SizedBox.expand(),
                    ),
                  ),
                ),
                if (showPinButton) ...[
                  Center(
                    child: _BarIconButton(
                      key: const ValueKey('desklink-session-bar-pin-toggle'),
                      tooltip:
                          _effectivePinned ? '取消固定顶栏（自动隐藏）' : '固定顶栏',
                      icon: _effectivePinned
                          ? Icons.push_pin_rounded
                          : Icons.push_pin_outlined,
                      iconColor: _effectivePinned
                          ? DeskLinkTheme.actionBlue(context)
                          : mutedFg,
                      onTap: _handleTogglePin,
                    ),
                  ),
                  const SizedBox(width: 2),
                ],
                Center(
                  child: _BarIconButton(
                    tooltip: widget.audioMuted ? '开启远程声音' : '静音',
                    icon: widget.audioMuted
                        ? Icons.volume_off_outlined
                        : Icons.volume_up_outlined,
                    iconColor: widget.audioMuted ? mutedFg : primaryFg,
                    onTap: widget.onToggleAudioMute,
                  ),
                ),
                const SizedBox(width: 4),
                Center(
                  child: _ControlCenterButton(
                    key: widget.controlCenterAnchorKey,
                    open: widget.controlCenterOpen,
                    onTap: widget.onToggleControlCenter,
                  ),
                ),
                const SizedBox(width: 6),
                if (shouldShowWindowControls) ...[
                  _ChromeWindowActionButton(
                    tooltip: '最小化',
                    icon: Icons.remove_rounded,
                    iconSize: 16,
                    width: winBtnWidth,
                    isClose: false,
                    onTap: widget.onMinimize,
                  ),
                  _ChromeWindowActionButton(
                    tooltip: widget.isMaximized ? '还原' : '最大化',
                    icon: widget.isMaximized
                        ? Icons.filter_none_rounded
                        : Icons.crop_square_rounded,
                    iconSize: widget.isMaximized ? 13 : 14.5,
                    width: winBtnWidth,
                    isClose: false,
                    onTap: widget.onToggleMaximize,
                  ),
                  _ChromeWindowActionButton(
                    tooltip: '关闭',
                    icon: Icons.close_rounded,
                    iconSize: 17,
                    width: winBtnWidth,
                    isClose: true,
                    onTap: widget.onClose,
                  ),
                ] else
                  const SizedBox(width: 6),
              ],
            );
          },
        ),
      ),
    );

    if (!widget.autoHide) {
      return barSurface;
    }

    final visible = _barVisible || _shouldStayVisible;
    final slideDuration = DeskLinkMotion.effectiveDuration(
      context,
      DeskLinkMotion.standard,
    );

    return MouseRegion(
      onEnter: (_) => _revealBar(hovering: true),
      onHover: (_) {
        if (!visible || !_pointerHovering) {
          _revealBar(hovering: true);
        }
      },
      onExit: (_) => _onPointerExit(),
      child: AnimatedContainer(
        duration: slideDuration,
        curve: DeskLinkMotion.easeOut,
        height: visible ? kDeskLinkRemoteBarHeight : 14.0,
        alignment: Alignment.topCenter,
        child: ClipRect(
          child: Stack(
            alignment: Alignment.topCenter,
            clipBehavior: Clip.none,
            children: [
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: kDeskLinkRemoteBarHeight,
                child: IgnorePointer(
                  key: const ValueKey('desklink-session-bar-pointer-guard'),
                  ignoring: !visible,
                  child: AnimatedSlide(
                    offset: visible ? Offset.zero : const Offset(0, -1.0),
                    duration: slideDuration,
                    curve: DeskLinkMotion.easeOut,
                    child: AnimatedOpacity(
                      key: const ValueKey('desklink-session-bar-opacity'),
                      opacity: visible ? 1.0 : 0.0,
                      duration: slideDuration,
                      curve: DeskLinkMotion.easeOut,
                      child: barSurface,
                    ),
                  ),
                ),
              ),
              if (!visible)
                Positioned(
                  top: 0,
                  child: GestureDetector(
                    key: const ValueKey('desklink-session-bar-top-sensor'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _revealBar(hovering: false),
                    child: SizedBox(
                      width: 140,
                      height: 14,
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: _BreathingCollapsedPill(
                            key: const ValueKey(
                              'desklink-session-bar-collapsed-pill',
                            ),
                            animate: !visible,
                          ),
                        ),
                      ),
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

class _ChromeSingleDisplayTab extends StatelessWidget {
  final String label;
  final double minWidth;
  final double maxWidth;
  final VoidCallback? onClose;

  const _ChromeSingleDisplayTab({
    required this.label,
    required this.minWidth,
    required this.maxWidth,
    this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final tabBg = isDark ? DeskLinkTheme.darkElevated : Colors.white;
    final fg = isDark
        ? DeskLinkTheme.darkTextPrimary
        : DeskLinkRemoteSessionBar.primaryTextColor;

    return Container(
      margin: const EdgeInsets.only(top: 4),
      constraints: BoxConstraints(minWidth: minWidth, maxWidth: maxWidth),
      padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
      decoration: BoxDecoration(
        color: tabBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.desktop_windows_outlined,
            size: 15,
            color: fg,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: fg,
              ),
            ),
          ),
          const SizedBox(width: 6),
          _TabCloseButton(
            color: DeskLinkTheme.textMuted(context),
            onTap: onClose,
          ),
        ],
      ),
    );
  }
}

class _ChromeMultiTabStrip extends StatelessWidget {
  final List<DeskLinkSessionTabItem> tabs;
  final double minTabWidth;
  final double maxTabWidth;
  final ValueChanged<String>? onSelectTab;
  final ValueChanged<String>? onCloseTab;

  const _ChromeMultiTabStrip({
    required this.tabs,
    required this.minTabWidth,
    required this.maxTabWidth,
    this.onSelectTab,
    this.onCloseTab,
  });

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: tabs.map((tab) {
          return _ChromeMultiTabTile(
            tab: tab,
            minWidth: minTabWidth,
            maxWidth: maxTabWidth,
            onSelect: onSelectTab == null ? null : () => onSelectTab!(tab.id),
            onClose: onCloseTab == null ? null : () => onCloseTab!(tab.id),
          );
        }).toList(growable: false),
      ),
    );
  }
}

class _ChromeMultiTabTile extends StatefulWidget {
  final DeskLinkSessionTabItem tab;
  final double minWidth;
  final double maxWidth;
  final VoidCallback? onSelect;
  final VoidCallback? onClose;

  const _ChromeMultiTabTile({
    required this.tab,
    required this.minWidth,
    required this.maxWidth,
    this.onSelect,
    this.onClose,
  });

  @override
  State<_ChromeMultiTabTile> createState() => _ChromeMultiTabTileState();
}

class _ChromeMultiTabTileState extends State<_ChromeMultiTabTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final selected = widget.tab.isSelected;
    final bg = selected
        ? (isDark ? DeskLinkTheme.darkElevated : Colors.white)
        : (_hovered
            ? DeskLinkTheme.glassHoverFill(context)
            : Colors.transparent);
    final fg = selected
        ? (isDark
            ? DeskLinkTheme.darkTextPrimary
            : DeskLinkRemoteSessionBar.primaryTextColor)
        : DeskLinkTheme.textMuted(context);

    return MouseRegion(
      cursor:
          widget.onSelect != null ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onSelect,
        child: Container(
          margin: const EdgeInsets.only(top: 4, right: 2),
          constraints: BoxConstraints(
            minWidth: widget.minWidth,
            maxWidth: widget.maxWidth,
          ),
          padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.desktop_windows_outlined,
                size: 15,
                color: fg,
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  widget.tab.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                    color: fg,
                  ),
                ),
              ),
              if (widget.onClose != null) ...[
                const SizedBox(width: 6),
                _TabCloseButton(
                  color: const Color(0xFF6B7280),
                  onTap: widget.onClose,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TabCloseButton extends StatefulWidget {
  final Color color;
  final VoidCallback? onTap;

  const _TabCloseButton({
    required this.color,
    this.onTap,
  });

  @override
  State<_TabCloseButton> createState() => _TabCloseButtonState();
}

class _TabCloseButtonState extends State<_TabCloseButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor:
          widget.onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          width: 20,
          height: 20,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _hovered
                ? DeskLinkTheme.glassHoverFill(context)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            Icons.close_rounded,
            size: 14,
            color: _hovered
                ? DeskLinkTheme.textPrimary(context)
                : widget.color,
          ),
        ),
      ),
    );
  }
}

class _DisplayPickerPlusButton extends StatefulWidget {
  final int displayCount;
  final int currentDisplay;
  final List<String> displayLabels;
  final ValueChanged<int>? onSelectDisplay;

  const _DisplayPickerPlusButton({
    required this.displayCount,
    required this.currentDisplay,
    required this.displayLabels,
    this.onSelectDisplay,
  });

  @override
  State<_DisplayPickerPlusButton> createState() =>
      _DisplayPickerPlusButtonState();
}

class _DisplayPickerPlusButtonState extends State<_DisplayPickerPlusButton> {
  bool _hovered = false;

  PopupMenuItem<int> _buildDisplayItem(
    BuildContext context, {
    required int value,
    required String label,
    required IconData icon,
  }) {
    final selected = value == widget.currentDisplay;
    final accent = DeskLinkTheme.actionBlue(context);
    return PopupMenuItem<int>(
      value: value,
      height: 34,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            selected ? Icons.check_rounded : icon,
            size: 16,
            color: selected ? accent : DeskLinkTheme.textMuted(context),
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? accent : DeskLinkTheme.textPrimary(context),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final safeCount = widget.displayCount > 0 ? widget.displayCount : 1;

    return PopupMenuButton<int>(
      tooltip: '切换显示器',
      padding: EdgeInsets.zero,
      offset: const Offset(0, 34),
      color: DeskLinkTheme.elevatedColor(context),
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DeskLinkRadii.control),
        side: BorderSide(color: DeskLinkTheme.borderColor(context), width: 0.75),
      ),
      onSelected: widget.onSelectDisplay,
      itemBuilder: (ctx) => <PopupMenuEntry<int>>[
        for (int index = 0; index < safeCount; index++)
          _buildDisplayItem(
            ctx,
            value: index,
            label: _displayLabelForIndex(
              index,
              displayLabels: widget.displayLabels,
            ),
            icon: Icons.desktop_windows_outlined,
          ),
        if (safeCount > 1) ...[
          const PopupMenuDivider(height: 6),
          _buildDisplayItem(
            ctx,
            value: kAllDisplayValue,
            label: _displayLabelForIndex(kAllDisplayValue),
            icon: Icons.grid_view_rounded,
          ),
        ],
      ],
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _hovered
                ? DeskLinkTheme.glassHoverFill(context)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Icon(
            Icons.add_rounded,
            size: 18,
            color: isDark
                ? DeskLinkTheme.darkTextPrimary
                : DeskLinkRemoteSessionBar.primaryTextColor,
          ),
        ),
      ),
    );
  }
}

class _NetworkStatsPillButton extends StatefulWidget {
  final DeskLinkConnectionMode? connectionMode;
  final int? latencyMs;
  final double? lossRate;
  final bool isConnected;
  final String statusText;
  final bool showDurationText;
  final bool showLatencyText;
  final bool open;
  final VoidCallback? onTap;

  const _NetworkStatsPillButton({
    super.key,
    this.connectionMode,
    required this.latencyMs,
    required this.lossRate,
    required this.isConnected,
    required this.statusText,
    required this.showDurationText,
    this.showLatencyText = false,
    required this.open,
    this.onTap,
  });

  @override
  State<_NetworkStatsPillButton> createState() =>
      _NetworkStatsPillButtonState();
}

class _NetworkStatsPillButtonState extends State<_NetworkStatsPillButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final bg = widget.open
        ? (isDark ? DeskLinkTheme.darkSelected : const Color(0xFFCBD2DC))
        : (_hovered
            ? DeskLinkTheme.glassHoverFill(context)
            : Colors.transparent);
    final linkColor = _resolveLinkDotColor(
      context,
      isConnected: widget.isConnected,
      connectionMode: widget.connectionMode,
    );
    final latency = widget.latencyMs;
    final Color latencyColor;
    if (latency == null) {
      latencyColor = DeskLinkTheme.textMuted(context);
    } else if (latency > 120) {
      latencyColor = DeskLinkTheme.dangerAccent(context);
    } else if (latency >= 50) {
      latencyColor = DeskLinkTheme.warnAccent(context);
    } else {
      latencyColor = DeskLinkTheme.textMuted(context);
    }

    return Tooltip(
      message: _resolveLinkTooltip(
        isConnected: widget.isConnected,
        connectionMode: widget.connectionMode,
      ),
      waitDuration: const Duration(milliseconds: 600),
      child: MouseRegion(
        cursor:
            widget.onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  key: const ValueKey('desklink-session-link-dot'),
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: linkColor,
                  ),
                ),
                const SizedBox(width: 5),
                DeskLinkSignalBarsIcon(
                  latencyMs: widget.latencyMs,
                  lossRate: widget.lossRate,
                  isConnected: widget.isConnected,
                  size: 14,
                ),
                if (widget.showDurationText) ...[
                  const SizedBox(width: 6),
                  Text(
                    widget.statusText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: widget.isConnected
                          ? (isDark
                              ? DeskLinkTheme.darkTextSecondary
                              : const Color(0xFF374151))
                          : DeskLinkTheme.warnAccent(context),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (widget.showLatencyText && latency != null) ...[
                    const SizedBox(width: 6),
                    Text(
                      '${latency}ms',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: latencyColor,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BarIconButton extends StatefulWidget {
  final String tooltip;
  final IconData icon;
  final Color iconColor;
  final VoidCallback? onTap;

  const _BarIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.iconColor,
    this.onTap,
  });

  @override
  State<_BarIconButton> createState() => _BarIconButtonState();
}

class _BarIconButtonState extends State<_BarIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 600),
      child: MouseRegion(
        cursor:
            widget.onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hovered
                  ? DeskLinkTheme.glassHoverFill(context)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(
              widget.icon,
              size: 18,
              color: widget.onTap == null
                  ? DeskLinkTheme.textMuted(context)
                  : widget.iconColor,
            ),
          ),
        ),
      ),
    );
  }
}

class _ControlCenterButton extends StatefulWidget {
  final bool open;
  final VoidCallback? onTap;

  const _ControlCenterButton({
    super.key,
    required this.open,
    this.onTap,
  });

  @override
  State<_ControlCenterButton> createState() => _ControlCenterButtonState();
}

class _ControlCenterButtonState extends State<_ControlCenterButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final fg = isDark
        ? DeskLinkTheme.darkTextPrimary
        : DeskLinkRemoteSessionBar.primaryTextColor;
    final bg = widget.open
        ? (isDark ? DeskLinkTheme.darkSelected : const Color(0xFFC5CBD6))
        : (_hovered
            ? DeskLinkTheme.glassHoverFill(context)
            : Colors.transparent);

    return MouseRegion(
      cursor:
          widget.onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _TwoRowSliderIcon(
                size: 15,
                color: fg,
              ),
              const SizedBox(width: 5),
              Text(
                DeskLinkLabels.controlCenter,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChromeWindowActionButton extends StatefulWidget {
  final String tooltip;
  final IconData icon;
  final double iconSize;
  final double width;
  final bool isClose;
  final VoidCallback? onTap;

  const _ChromeWindowActionButton({
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    this.width = 40.0,
    required this.isClose,
    this.onTap,
  });

  @override
  State<_ChromeWindowActionButton> createState() =>
      _ChromeWindowActionButtonState();
}

class _ChromeWindowActionButtonState extends State<_ChromeWindowActionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final hoverBg = widget.isClose
        ? const Color(0xFFC42B1C)
        : DeskLinkTheme.glassHoverFill(context);
    final iconColor = widget.onTap == null
        ? DeskLinkTheme.textMuted(context)
        : (_hovered && widget.isClose
            ? Colors.white
            : (isDark
                ? DeskLinkTheme.darkTextPrimary
                : DeskLinkRemoteSessionBar.primaryTextColor));

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(seconds: 1),
      child: MouseRegion(
        cursor:
            widget.onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            width: widget.width,
            height: kDeskLinkRemoteBarHeight,
            color: _hovered ? hoverBg : Colors.transparent,
            alignment: Alignment.center,
            child: Icon(
              widget.icon,
              size: widget.iconSize,
              color: iconColor,
            ),
          ),
        ),
      ),
    );
  }
}

class _RelativeMousePill extends StatelessWidget {
  final bool isMac;
  final bool compact;

  const _RelativeMousePill({
    required this.isMac,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final shortcut = isMac ? 'Cmd+G' : 'Ctrl+Alt';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF3C7),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: const Color(0xFFF59E0B).withOpacity(0.45),
          width: 0.75,
        ),
      ),
      child: Text(
        compact ? '$shortcut 退出锁定' : '$shortcut 退出鼠标锁定',
        style: const TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: Color(0xFFB45309),
        ),
      ),
    );
  }
}

/// Fig 9 pure-white Network Stats Popover anchored directly under the
/// Signal+Timer pill in [DeskLinkRemoteSessionBar].
class DeskLinkNetworkStatsPopover extends StatelessWidget {
  final int? latencyMs;
  final int? frameDelayMs;
  final int frameDelaySeverity;
  final String fpsText;
  final String bitrateText;
  final double? lossRate;
  final String transportText;
  final String remoteDeviceText;
  final String clientVersionText;
  final String remoteSystemText;
  final String decoderText;
  final String codecText;
  final String resolutionText;
  final bool isConnected;

  const DeskLinkNetworkStatsPopover({
    super.key,
    this.latencyMs,
    this.frameDelayMs,
    this.frameDelaySeverity = 0,
    this.fpsText = '—',
    this.bitrateText = '—',
    this.lossRate,
    this.transportText = '检测中',
    this.remoteDeviceText = '—',
    this.clientVersionText = '—',
    this.remoteSystemText = '—',
    this.decoderText = '—',
    this.codecText = '—',
    this.resolutionText = '等待首帧',
    this.isConnected = true,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final rttDisplay = latencyMs == null ? '— ms' : '$latencyMs ms';
    final frameDelayDisplay = frameDelayMs == null ? '—' : '$frameDelayMs ms';
    final trimmedFps = fpsText.trim();
    final fpsDisplay = (trimmedFps.isEmpty || trimmedFps == '—')
        ? '—'
        : (trimmedFps.toLowerCase().endsWith('fps')
            ? trimmedFps
            : '$trimmedFps fps');
    final lossDisplay = (lossRate == null || !lossRate!.isFinite || lossRate! < 0)
        ? '—'
        : '${lossRate!.clamp(0.0, 100.0).toStringAsFixed(1)}%';

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 292,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          decoration: BoxDecoration(
            color: DeskLinkTheme.elevatedColor(context),
            borderRadius: BorderRadius.circular(DeskLinkRadii.control),
            border: Border.all(
              color: DeskLinkTheme.borderColor(context),
              width: 0.75,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(isDark ? 0.36 : 0.12),
                blurRadius: 20,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  DeskLinkSignalBarsIcon(
                    latencyMs: latencyMs,
                    lossRate: lossRate,
                    isConnected: isConnected,
                    size: 16,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '网络延时：$rttDisplay',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: DeskLinkTheme.textPrimary(context),
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
              const _StatsDivider(),
              _StatsRow(
                label: '帧间隔 P95:',
                value: frameDelayDisplay,
                valueColor: frameDelaySeverity >= 2
                    ? DeskLinkTheme.dangerAccent(context)
                    : (frameDelaySeverity == 1
                        ? DeskLinkTheme.warnAccent(context)
                        : null),
              ),
              const SizedBox(height: 7),
              _StatsRow(label: '帧率:', value: fpsDisplay),
              const SizedBox(height: 7),
              _StatsRow(label: '带宽占用:', value: bitrateText),
              const SizedBox(height: 7),
              _StatsRow(label: '视频丢帧率:', value: lossDisplay),
              const _StatsDivider(),
              _StatsRow(label: '加密通道:', value: transportText),
              const SizedBox(height: 7),
              _StatsRow(label: '远程设备:', value: remoteDeviceText),
              const SizedBox(height: 7),
              _StatsRow(label: '客户端版本:', value: clientVersionText),
              const SizedBox(height: 7),
              _StatsRow(label: '远程系统:', value: remoteSystemText),
              const _StatsDivider(),
              _StatsRow(label: '编解码器:', value: decoderText),
              const SizedBox(height: 7),
              _StatsRow(label: '编码模式:', value: codecText),
              const SizedBox(height: 7),
              _StatsRow(label: '分辨率:', value: resolutionText),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatsDivider extends StatelessWidget {
  const _StatsDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 1,
      margin: const EdgeInsets.symmetric(vertical: 11),
      color: DeskLinkTheme.hairlineColor(context),
    );
  }
}

class _StatsRow extends StatelessWidget {
  final String label;
  final String value;
  final Color? valueColor;

  const _StatsRow({
    required this.label,
    required this.value,
    this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 88,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w400,
              color: DeskLinkTheme.textMuted(context),
            ),
          ),
        ),
        Expanded(
          child: Text(
            value.trim().isEmpty ? '—' : value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w400,
              color: valueColor ?? DeskLinkTheme.textPrimary(context),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

/// Compact top-center neutral matte pill visible only while the remote window
/// is in fullscreen mode. Auto-hides after [autoHideDelay] of pointer
/// inactivity and smoothly reappears when the pointer approaches the top edge.
class DeskLinkFullscreenFloatingBar extends StatefulWidget {
  final String deviceName;
  final bool isFullscreen;
  final bool isConnected;
  final DeskLinkConnectionMode? connectionMode;
  final bool controlCenterOpen;
  final Duration autoHideDelay;
  final bool autoHideEnabled;
  final bool? pinned;
  final ValueChanged<bool>? onTogglePin;
  final VoidCallback? onToggleControlCenter;
  final VoidCallback? onExitFullscreen;

  const DeskLinkFullscreenFloatingBar({
    super.key,
    required this.deviceName,
    this.isFullscreen = true,
    this.isConnected = true,
    this.connectionMode,
    this.controlCenterOpen = false,
    this.autoHideDelay = const Duration(milliseconds: 2500),
    this.autoHideEnabled = true,
    this.pinned,
    this.onTogglePin,
    this.onToggleControlCenter,
    this.onExitFullscreen,
  });

  @override
  State<DeskLinkFullscreenFloatingBar> createState() =>
      _DeskLinkFullscreenFloatingBarState();
}

class _DeskLinkFullscreenFloatingBarState
    extends State<DeskLinkFullscreenFloatingBar> {
  bool _pillVisible = true;
  bool _pointerHovering = false;
  bool _internalPinned = false;
  Timer? _hideTimer;

  bool get _effectivePinned => widget.pinned ?? _internalPinned;

  bool get _shouldStayVisible =>
      !widget.autoHideEnabled ||
      _effectivePinned ||
      widget.controlCenterOpen ||
      _pointerHovering;

  @override
  void initState() {
    super.initState();
    if (widget.isFullscreen && !_shouldStayVisible) {
      _scheduleAutoHide();
    }
  }

  @override
  void didUpdateWidget(covariant DeskLinkFullscreenFloatingBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isFullscreen && widget.isFullscreen) {
      _pillVisible = true;
      _scheduleAutoHide();
    } else if (oldWidget.isFullscreen && !widget.isFullscreen) {
      _hideTimer?.cancel();
      _hideTimer = null;
      _pointerHovering = false;
    } else if (widget.isFullscreen) {
      if (_shouldStayVisible) {
        _hideTimer?.cancel();
        _hideTimer = null;
        if (!_pillVisible) {
          _pillVisible = true;
        }
      } else if (oldWidget.controlCenterOpen != widget.controlCenterOpen ||
          oldWidget.autoHideEnabled != widget.autoHideEnabled ||
          oldWidget.autoHideDelay != widget.autoHideDelay ||
          oldWidget.pinned != widget.pinned) {
        _scheduleAutoHide();
      }
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  void _scheduleAutoHide() {
    _hideTimer?.cancel();
    _hideTimer = null;
    if (!widget.isFullscreen || _shouldStayVisible) {
      return;
    }
    _hideTimer = Timer(widget.autoHideDelay, () {
      if (!mounted || _shouldStayVisible) return;
      setState(() => _pillVisible = false);
    });
  }

  void _revealPill() {
    _hideTimer?.cancel();
    _hideTimer = null;
    if (!_pointerHovering || !_pillVisible) {
      setState(() {
        _pointerHovering = true;
        _pillVisible = true;
      });
    }
  }

  void _onPointerExit() {
    _pointerHovering = false;
    _scheduleAutoHide();
  }

  void _handleTogglePin() {
    final nextPinned = !_effectivePinned;
    if (widget.pinned == null) {
      setState(() {
        _internalPinned = nextPinned;
        if (nextPinned) {
          _pillVisible = true;
        }
      });
    }
    widget.onTogglePin?.call(nextPinned);
    if (nextPinned) {
      _hideTimer?.cancel();
      _hideTimer = null;
    } else {
      _scheduleAutoHide();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isFullscreen) {
      return const SizedBox.shrink();
    }

    final isDark = DeskLinkTheme.isDark(context);
    final fg = DeskLinkTheme.textPrimary(context);
    final statusColor = _resolveLinkDotColor(
      context,
      isConnected: widget.isConnected,
      connectionMode: widget.connectionMode,
    );
    final visible = _pillVisible || _shouldStayVisible;
    final slideDuration = DeskLinkMotion.effectiveDuration(
      context,
      DeskLinkMotion.standard,
    );

    return MouseRegion(
      onEnter: (_) => _revealPill(),
      onHover: (_) {
        if (!_pillVisible) {
          _revealPill();
        }
      },
      onExit: (_) => _onPointerExit(),
      child: Stack(
        alignment: Alignment.topCenter,
        clipBehavior: Clip.none,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _revealPill,
            child: SizedBox(
              key: const ValueKey('desklink-fullscreen-top-edge-sensor'),
              width: 220,
              height: visible ? 10 : 12,
              child: Align(
                alignment: Alignment.topCenter,
                child: AnimatedOpacity(
                  opacity: visible ? 0.0 : 1.0,
                  duration: slideDuration,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: _BreathingCollapsedPill(
                      key: const ValueKey('desklink-fullscreen-top-grabber'),
                      animate: !visible,
                    ),
                  ),
                ),
              ),
            ),
          ),
          IgnorePointer(
            key: const ValueKey('desklink-fullscreen-pill-pointer-guard'),
            ignoring: !visible,
            child: AnimatedSlide(
              offset: visible ? Offset.zero : const Offset(0, -1.25),
              duration: slideDuration,
              curve: DeskLinkMotion.easeOut,
              child: AnimatedOpacity(
                key: const ValueKey('desklink-fullscreen-pill-opacity'),
                opacity: visible ? 1.0 : 0.0,
                duration: slideDuration,
                curve: DeskLinkMotion.easeOut,
                child: Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Material(
                    type: MaterialType.transparency,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: DeskLinkTheme.elevatedColor(context),
                        borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                        border: Border.all(
                          color: DeskLinkTheme.borderColor(context),
                          width: 1.0,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(isDark ? 0.34 : 0.10),
                            blurRadius: isDark ? 20 : 14,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            key: const ValueKey('desklink-fullscreen-link-dot'),
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: statusColor,
                            ),
                          ),
                          const SizedBox(width: 6),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 180),
                            child: Text(
                              widget.deviceName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: fg,
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: Text(
                              '·',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: DeskLinkTheme.textMuted(context),
                              ),
                            ),
                          ),
                          _FloatingPillAction(
                            icon: Icons.tune_rounded,
                            label: DeskLinkLabels.controlCenter,
                            highlighted: widget.controlCenterOpen,
                            onTap: widget.onToggleControlCenter,
                          ),
                          if (widget.onTogglePin != null) ...[
                            const SizedBox(width: 6),
                            _FloatingPillAction(
                              icon: _effectivePinned
                                  ? Icons.push_pin_rounded
                                  : Icons.push_pin_outlined,
                              label: _effectivePinned ? '已固定' : '固定',
                              highlighted: _effectivePinned,
                              onTap: _handleTogglePin,
                            ),
                          ],
                          const SizedBox(width: 6),
                          _FloatingPillAction(
                            icon: Icons.fullscreen_exit_rounded,
                            label: '退出全屏',
                            highlighted: false,
                            onTap: widget.onExitFullscreen,
                          ),
                        ],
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

class _FloatingPillAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool highlighted;
  final VoidCallback? onTap;

  const _FloatingPillAction({
    required this.icon,
    required this.label,
    required this.highlighted,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final bg = highlighted
        ? DeskLinkTheme.actionBlue(context)
        : DeskLinkTheme.glassHoverFill(context);
    final border = highlighted
        ? DeskLinkTheme.actionBlue(context)
        : DeskLinkTheme.glassHairlineBorder(context);
    final fg = highlighted ? Colors.white : DeskLinkTheme.textPrimary(context);

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: border, width: 0.75),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
