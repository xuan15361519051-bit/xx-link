import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';

import 'desklink_components.dart';
import 'desklink_theme.dart';
import 'desklink_wallpaper.dart';

/// Four ordered stages of establishing a remote desktop session.
enum DeskLinkConnectionPhase {
  addressing('正在寻址设备…'),
  establishingChannel('正在建立连接通道…'),
  securityCheck('正在进行安全校验…'),
  renderingFirstFrame('正在渲染首帧画面…');

  final String title;
  const DeskLinkConnectionPhase(this.title);
}

/// Deterministically maps connection flags and status text into one of the four
/// [DeskLinkConnectionPhase] steps.
DeskLinkConnectionPhase resolveDeskLinkConnectionPhase({
  required bool hasPeerInfo,
  required bool waitForFirstImage,
  required bool hasTransportInfo,
  String? statusHint,
}) {
  final hint = (statusHint ?? '').trim().toLowerCase();

  bool containsAny(List<String> patterns) {
    for (final pattern in patterns) {
      if (hint.contains(pattern)) return true;
    }
    return false;
  }

  if (containsAny(const <String>[
    'waiting for image',
    'waiting-for-image',
    'first frame',
    'first image',
    '等待首帧',
    '首帧',
    '等待画面',
    '画面传输',
    '渲染首帧',
    '已连接，等待',
    '已连接,等待',
  ])) {
    return DeskLinkConnectionPhase.renderingFirstFrame;
  }

  if (hasPeerInfo) {
    return DeskLinkConnectionPhase.renderingFirstFrame;
  }

  if (containsAny(const <String>[
    'logging in',
    'log in',
    'login',
    '正在登录',
    '登录',
    '安全校验',
    '安全验证',
    '校验',
    '验证',
    '密码',
    'password',
    '2fa',
    'auth',
    'security',
    'accept',
    '同意',
    '授权',
  ])) {
    return DeskLinkConnectionPhase.securityCheck;
  }

  if (waitForFirstImage &&
      containsAny(const <String>['connected', '已连接'])) {
    return DeskLinkConnectionPhase.renderingFirstFrame;
  }

  if (hasTransportInfo ||
      containsAny(const <String>[
        'channel',
        '通道',
        '直连',
        'direct',
        'relay',
        '中继',
        'tailscale',
        'p2p',
        'punch',
        '打洞',
        'handshake',
        '握手',
      ])) {
    return DeskLinkConnectionPhase.establishingChannel;
  }

  return DeskLinkConnectionPhase.addressing;
}

/// Full-bleed wallpaper-backed connection stage with neutral dark graphite scrim,
/// matte 4-step progress card, transport badge, indeterminate progress bar, and
/// delayed slow-connection relay suggestion.
class DeskLinkConnectionStage extends StatefulWidget {
  final String deviceName;
  final String? peerId;
  final String? wallpaperBase64;
  final Uint8List? wallpaperBytes;
  final DeskLinkConnectionPhase phase;
  final String? transportHint;
  final String? statusDetail;
  final VoidCallback? onCancel;
  final VoidCallback? onRetryRelay;
  final Duration slowHintDelay;
  final bool animate;

  const DeskLinkConnectionStage({
    super.key,
    this.deviceName = '',
    this.peerId,
    this.wallpaperBase64,
    this.wallpaperBytes,
    this.phase = DeskLinkConnectionPhase.addressing,
    this.transportHint,
    this.statusDetail,
    this.onCancel,
    this.onRetryRelay,
    this.slowHintDelay = const Duration(seconds: 8),
    this.animate = true,
  });

  @override
  State<DeskLinkConnectionStage> createState() =>
      _DeskLinkConnectionStageState();
}

class _DeskLinkConnectionStageState extends State<DeskLinkConnectionStage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _animating = false;
  Timer? _slowHintTimer;
  late final Timer _elapsedTimer;
  final _elapsedSeconds = ValueNotifier<int>(0);
  bool _showSlowHint = false;
  Uint8List? _resolvedWallpaperBytes;
  MemoryImage? _wallpaperImage;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1450),
    );
    _resolveWallpaper();
    _scheduleSlowHintTimer();
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      _elapsedSeconds.value = timer.tick;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant DeskLinkConnectionStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wallpaperBytes != widget.wallpaperBytes ||
        oldWidget.wallpaperBase64 != widget.wallpaperBase64) {
      _resolveWallpaper();
    }
    if (oldWidget.slowHintDelay != widget.slowHintDelay) {
      _showSlowHint = false;
      _scheduleSlowHintTimer();
    }
    _syncAnimation();
  }

  void _resolveWallpaper() {
    Uint8List? bytes;
    if (widget.wallpaperBytes != null && widget.wallpaperBytes!.isNotEmpty) {
      bytes = widget.wallpaperBytes;
    } else {
      final rawB64 = widget.wallpaperBase64?.trim() ?? '';
      if (rawB64.isNotEmpty) {
        bytes = decodeDeskLinkWallpaper(rawB64);
      }
    }
    if (bytes == null || bytes.isEmpty) {
      _resolvedWallpaperBytes = null;
      _wallpaperImage = null;
      return;
    }
    if (!identical(bytes, _resolvedWallpaperBytes)) {
      _resolvedWallpaperBytes = bytes;
      _wallpaperImage = MemoryImage(bytes);
    }
  }

  void _scheduleSlowHintTimer() {
    _slowHintTimer?.cancel();
    _slowHintTimer = null;
    if (widget.slowHintDelay <= Duration.zero) {
      _showSlowHint = true;
      return;
    }
    _slowHintTimer = Timer(widget.slowHintDelay, () {
      if (!mounted) return;
      setState(() => _showSlowHint = true);
    });
  }

  void _syncAnimation() {
    final disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final shouldAnimate = widget.animate && !disableAnimations;
    if (shouldAnimate == _animating) return;
    _animating = shouldAnimate;
    if (shouldAnimate) {
      _controller.repeat();
    } else {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _slowHintTimer?.cancel();
    _slowHintTimer = null;
    _elapsedTimer.cancel();
    _elapsedSeconds.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final darkTheme = DeskLinkTheme.applyThemeDefaults(ThemeData.dark());
    final rawPeerId = widget.peerId?.trim() ?? '';
    final formattedPeerId = rawPeerId.isEmpty ? '' : formatID(rawPeerId);
    final resolvedTitle = widget.deviceName.trim().isNotEmpty
        ? widget.deviceName.trim()
        : (formattedPeerId.isNotEmpty ? formattedPeerId : '远程设备');
    final transport = widget.transportHint?.trim() ?? '';
    final detail = widget.statusDetail?.trim() ?? '';

    return Theme(
      data: darkTheme,
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _buildBackground(),
            LayoutBuilder(
              builder: (context, constraints) {
                final isShortLandscape = constraints.maxWidth >= 560 &&
                    constraints.maxHeight < 460;
                return SafeArea(
                  child: Center(
                    child: SingleChildScrollView(
                      padding: isShortLandscape
                          ? const EdgeInsets.symmetric(
                              horizontal: DeskLinkSpacing.xl,
                              vertical: DeskLinkSpacing.sm,
                            )
                          : const EdgeInsets.all(DeskLinkSpacing.xxl),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: isShortLandscape ? 640.0 : 380.0,
                        ),
                        child: isShortLandscape
                            ? _buildLandscapeCard(
                                resolvedTitle: resolvedTitle,
                                formattedPeerId: formattedPeerId,
                                transport: transport,
                                detail: detail,
                              )
                            : _buildPortraitCard(
                                resolvedTitle: resolvedTitle,
                                formattedPeerId: formattedPeerId,
                                transport: transport,
                                detail: detail,
                              ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  BoxDecoration _buildStageCardDecoration() {
    return BoxDecoration(
      color: DeskLinkTheme.darkCard,
      borderRadius: BorderRadius.circular(DeskLinkRadii.dialog),
      border: Border.all(
        color: DeskLinkTheme.darkBorder,
        width: 1.0,
      ),
      boxShadow: <BoxShadow>[
        BoxShadow(
          color: Colors.black.withOpacity(0.42),
          blurRadius: 28.0,
          offset: const Offset(0, 12),
        ),
      ],
    );
  }

  Widget _buildStatusDetailText(String detail) {
    return Text(
      detail,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: DeskLinkTypeScale.sizeCaption,
        height: 1.4,
        color: DeskLinkTheme.darkTextMuted,
        fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
      ),
    );
  }

  Widget _buildCancelButton() {
    return DeskLinkButton(
      label: DeskLinkLabels.cancelConnect,
      variant: DeskLinkButtonVariant.secondary,
      height: 36.0,
      expanded: true,
      onPressed: widget.onCancel,
    );
  }

  Widget _buildPortraitCard({
    required String resolvedTitle,
    required String formattedPeerId,
    required String transport,
    required String detail,
  }) {
    return Container(
      padding: const EdgeInsets.all(DeskLinkSpacing.xxl),
      decoration: _buildStageCardDecoration(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(
            resolvedTitle: resolvedTitle,
            formattedPeerId: formattedPeerId,
            transport: transport,
          ),
          const SizedBox(height: DeskLinkSpacing.lg),
          _buildPhaseSteps(),
          if (detail.isNotEmpty) ...[
            const SizedBox(height: DeskLinkSpacing.md),
            _buildStatusDetailText(detail),
          ],
          const SizedBox(height: DeskLinkSpacing.lg),
          _buildIndeterminateBar(),
          if (_showSlowHint) ...[
            const SizedBox(height: DeskLinkSpacing.md),
            _buildSlowHintBox(),
          ],
          if (widget.onCancel != null) ...[
            const SizedBox(height: DeskLinkSpacing.lg),
            _buildCancelButton(),
          ],
        ],
      ),
    );
  }

  Widget _buildLandscapeCard({
    required String resolvedTitle,
    required String formattedPeerId,
    required String transport,
    required String detail,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: DeskLinkSpacing.lg,
        vertical: DeskLinkSpacing.md,
      ),
      decoration: _buildStageCardDecoration(),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            flex: 11,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(
                  resolvedTitle: resolvedTitle,
                  formattedPeerId: formattedPeerId,
                  transport: transport,
                ),
                if (detail.isNotEmpty) ...[
                  const SizedBox(height: DeskLinkSpacing.sm),
                  _buildStatusDetailText(detail),
                ],
                const SizedBox(height: DeskLinkSpacing.md),
                _buildIndeterminateBar(),
                if (_showSlowHint) ...[
                  const SizedBox(height: DeskLinkSpacing.sm),
                  _buildSlowHintBox(compact: true),
                ],
                if (widget.onCancel != null) ...[
                  const SizedBox(height: DeskLinkSpacing.md),
                  _buildCancelButton(),
                ],
              ],
            ),
          ),
          const SizedBox(width: DeskLinkSpacing.lg),
          Expanded(
            flex: 9,
            child: _buildPhaseSteps(),
          ),
        ],
      ),
    );
  }

  Widget _buildBackground() {
    final image = _wallpaperImage;
    if (image == null) {
      return _buildGradientFallback();
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        Image(
          image: image,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, __, ___) => _buildGradientFallback(),
        ),
        ColoredBox(color: DeskLinkTheme.darkCanvas.withOpacity(0.82)),
      ],
    );
  }

  Widget _buildGradientFallback() {
    return const DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            DeskLinkTheme.darkCanvas,
            DeskLinkTheme.darkCard,
          ],
        ),
      ),
    );
  }

  Widget _buildHeader({
    required String resolvedTitle,
    required String formattedPeerId,
    required String transport,
  }) {
    final showPeerSubline =
        formattedPeerId.isNotEmpty && formattedPeerId != resolvedTitle;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Text(
                resolvedTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: DeskLinkTypeScale.sizeHeadline,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                  letterSpacing: -0.25,
                  color: DeskLinkTheme.darkTextPrimary,
                  fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                ),
              ),
            ),
            if (transport.isNotEmpty) ...[
              const SizedBox(width: DeskLinkSpacing.sm),
              _TransportPill(label: transport),
            ],
          ],
        ),
        const SizedBox(height: 4),
        DefaultTextStyle(
          style: const TextStyle(
            fontSize: DeskLinkTypeScale.sizeCaption,
            fontWeight: FontWeight.w500,
            color: DeskLinkTheme.darkTextMuted,
            fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
          child: Row(
            children: [
              if (showPeerSubline)
                Expanded(
                  child: Text(
                    formattedPeerId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ValueListenableBuilder<int>(
                valueListenable: _elapsedSeconds,
                builder: (context, seconds, _) => Text('已用 $seconds 秒'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPhaseSteps() {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: DeskLinkSpacing.md,
        vertical: DeskLinkSpacing.md,
      ),
      decoration: BoxDecoration(
        color: DeskLinkTheme.darkElevated,
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(color: DeskLinkTheme.darkBorder, width: 1.0),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < DeskLinkConnectionPhase.values.length; i++) ...[
            if (i > 0) const SizedBox(height: 10.0),
            _PhaseStepRow(
              phase: DeskLinkConnectionPhase.values[i],
              currentPhase: widget.phase,
              animation: _animating ? _controller : null,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildIndeterminateBar() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
      child: Container(
        height: 4.0,
        color: DeskLinkTheme.darkElevated,
        child: _animating
            ? LayoutBuilder(
                builder: (context, constraints) {
                  final trackWidth = constraints.hasBoundedWidth
                      ? constraints.maxWidth
                      : 240.0;
                  final barWidth = trackWidth * 0.38;
                  final travel = trackWidth + barWidth;
                  return AnimatedBuilder(
                    animation: _controller,
                    builder: (context, child) {
                      final dx = -barWidth + _controller.value * travel;
                      return Transform.translate(
                        offset: Offset(dx, 0.0),
                        child: child,
                      );
                    },
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        width: barWidth,
                        height: 4.0,
                        decoration: BoxDecoration(
                          color: DeskLinkTheme.darkAccent,
                          borderRadius:
                              BorderRadius.circular(DeskLinkRadii.pill),
                        ),
                      ),
                    ),
                  );
                },
              )
            : FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: (widget.phase.index + 1) /
                    DeskLinkConnectionPhase.values.length,
                heightFactor: 1.0,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: DeskLinkTheme.darkAccent,
                    borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildSlowHintBox({bool compact = false}) {
    return Container(
      padding: EdgeInsets.all(compact ? 10.0 : DeskLinkSpacing.md),
      decoration: BoxDecoration(
        color: DeskLinkTheme.warningColor.withOpacity(0.10),
        borderRadius: BorderRadius.circular(DeskLinkRadii.control),
        border: Border.all(
          color: DeskLinkTheme.warningColor.withOpacity(0.28),
          width: 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(top: 1.0),
                child: Icon(
                  Icons.info_outline_rounded,
                  size: 15.0,
                  color: DeskLinkTheme.warningColor,
                ),
              ),
              SizedBox(width: DeskLinkSpacing.sm),
              Expanded(
                child: Text(
                  '优先尝试直连。若网络受限，可手动使用中继，本次连接不限时。',
                  style: TextStyle(
                    fontSize: DeskLinkTypeScale.sizeCaption,
                    height: 1.4,
                    color: DeskLinkTheme.darkTextSecondary,
                    fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                  ),
                ),
              ),
            ],
          ),
          if (widget.onRetryRelay != null) ...[
            SizedBox(height: compact ? 6.0 : DeskLinkSpacing.sm),
            Align(
              alignment: Alignment.centerRight,
              child: DeskLinkButton(
                label: '尝试中继连接',
                variant: DeskLinkButtonVariant.secondary,
                height: compact ? 30.0 : 32.0,
                borderRadius: DeskLinkRadii.chip,
                padding: const EdgeInsets.symmetric(horizontal: 12.0),
                onPressed: widget.onRetryRelay,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TransportPill extends StatelessWidget {
  final String label;

  const _TransportPill({required this.label});

  Color _resolveColor() {
    final lower = label.toLowerCase();
    if (lower.contains('中继') || lower.contains('relay')) {
      return DeskLinkTheme.warningColor;
    }
    if (lower.contains('tailscale') ||
        lower.contains('直连') ||
        lower.contains('direct') ||
        lower.contains('udp') ||
        lower.contains('p2p')) {
      return DeskLinkTheme.onlineColor;
    }
    return DeskLinkTheme.darkAccent;
  }

  @override
  Widget build(BuildContext context) {
    final color = _resolveColor();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 3.0),
      decoration: BoxDecoration(
        color: color.withOpacity(0.14),
        borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
        border: Border.all(color: color.withOpacity(0.35), width: 1.0),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: DeskLinkTypeScale.sizeMicro,
          fontWeight: FontWeight.w600,
          color: color,
          height: 1.2,
          fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
        ),
      ),
    );
  }
}

class _PhaseStepRow extends StatelessWidget {
  final DeskLinkConnectionPhase phase;
  final DeskLinkConnectionPhase currentPhase;
  final Animation<double>? animation;

  const _PhaseStepRow({
    required this.phase,
    required this.currentPhase,
    required this.animation,
  });

  @override
  Widget build(BuildContext context) {
    final isDone = phase.index < currentPhase.index;
    final isCurrent = phase.index == currentPhase.index;

    final Color labelColor;
    final FontWeight fontWeight;
    if (isCurrent) {
      labelColor = DeskLinkTheme.darkTextPrimary;
      fontWeight = FontWeight.w600;
    } else if (isDone) {
      labelColor = DeskLinkTheme.darkTextSecondary;
      fontWeight = FontWeight.w500;
    } else {
      labelColor = DeskLinkTheme.darkTextMuted;
      fontWeight = FontWeight.w400;
    }

    return Row(
      children: [
        _buildIndicator(isDone: isDone, isCurrent: isCurrent),
        const SizedBox(width: 10.0),
        Expanded(
          child: Text(
            phase.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: DeskLinkTypeScale.sizeBody,
              fontWeight: fontWeight,
              height: 1.3,
              color: labelColor,
              fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildIndicator({required bool isDone, required bool isCurrent}) {
    if (isDone) {
      return const SizedBox(
        width: 16.0,
        height: 16.0,
        child: Icon(
          Icons.check_circle_rounded,
          size: 16.0,
          color: DeskLinkTheme.onlineColor,
        ),
      );
    }

    if (isCurrent) {
      final dot = Container(
        width: 8.0,
        height: 8.0,
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          color: DeskLinkTheme.darkAccent,
        ),
      );
      return SizedBox(
        width: 16.0,
        height: 16.0,
        child: Center(
          child: animation == null
              ? Container(
                  width: 14.0,
                  height: 14.0,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: DeskLinkTheme.darkAccent.withOpacity(0.22),
                  ),
                  alignment: Alignment.center,
                  child: dot,
                )
              : AnimatedBuilder(
                  animation: animation!,
                  builder: (context, child) {
                    final pulse =
                        0.5 + 0.5 * (1.0 - (2.0 * animation!.value - 1.0).abs());
                    return Container(
                      width: 14.0,
                      height: 14.0,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: DeskLinkTheme.darkAccent
                            .withOpacity(0.16 + 0.20 * pulse),
                      ),
                      alignment: Alignment.center,
                      child: child,
                    );
                  },
                  child: dot,
                ),
        ),
      );
    }

    return SizedBox(
      width: 16.0,
      height: 16.0,
      child: Center(
        child: Container(
          width: 8.0,
          height: 8.0,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: DeskLinkTheme.darkCard,
            border: Border.all(color: DeskLinkTheme.darkBorder, width: 1.5),
          ),
        ),
      ),
    );
  }
}

/// Top-center floating matte reconnect capsule overlaid on top of a lightly
/// dimmed (`0.32` black scrim) frozen remote frame.
class DeskLinkReconnectingBanner extends StatefulWidget {
  final int attempt;
  final int maxAttempts;
  final Duration? elapsed;
  final String? detail;
  final VoidCallback? onRetryNow;
  final VoidCallback? onExit;
  final bool dimBackdrop;
  final bool animate;
  final EdgeInsetsGeometry margin;
  final double rightEdgeAvoidance;

  const DeskLinkReconnectingBanner({
    super.key,
    this.attempt = 0,
    this.maxAttempts = 0,
    this.elapsed,
    this.detail,
    this.onRetryNow,
    this.onExit,
    this.dimBackdrop = true,
    this.animate = true,
    this.margin = const EdgeInsets.fromLTRB(16.0, 14.0, 16.0, 0.0),
    this.rightEdgeAvoidance = 0.0,
  });

  @override
  State<DeskLinkReconnectingBanner> createState() =>
      _DeskLinkReconnectingBannerState();
}

class _DeskLinkReconnectingBannerState extends State<DeskLinkReconnectingBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController;
  bool _animating = false;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant DeskLinkReconnectingBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  void _syncAnimation() {
    final disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final shouldAnimate = widget.animate && !disableAnimations;
    if (shouldAnimate == _animating) return;
    _animating = shouldAnimate;
    if (shouldAnimate) {
      _pulseController.repeat(reverse: true);
    } else {
      _pulseController.stop();
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  String _formatMessage() {
    if (widget.attempt > 0 && widget.maxAttempts > 0) {
      return '网络波动，正在自动重连 (${widget.attempt}/${widget.maxAttempts})…';
    }
    return '网络波动，正在尝试重连…';
  }

  String? _formatElapsed() {
    final elapsed = widget.elapsed;
    if (elapsed == null) return null;
    final safeSeconds = elapsed.isNegative ? 0 : elapsed.inSeconds;
    final hours = safeSeconds ~/ 3600;
    final minutes = (safeSeconds % 3600) ~/ 60;
    final seconds = safeSeconds % 60;
    String twoDigits(int v) => v.toString().padLeft(2, '0');
    if (hours > 0) {
      return '${twoDigits(hours)}:${twoDigits(minutes)}:${twoDigits(seconds)}';
    }
    return '${twoDigits(minutes)}:${twoDigits(seconds)}';
  }

  @override
  Widget build(BuildContext context) {
    final darkTheme = DeskLinkTheme.applyThemeDefaults(ThemeData.dark());
    final capsule = _buildCapsule();

    return Theme(
      data: darkTheme,
      child: Material(
        type: MaterialType.transparency,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isBounded =
                constraints.hasBoundedWidth && constraints.hasBoundedHeight;
            final rightAvoidance = widget.rightEdgeAvoidance.isFinite &&
                    widget.rightEdgeAvoidance > 0.0
                ? widget.rightEdgeAvoidance
                : 0.0;
            final effectiveMargin = rightAvoidance > 0.0
                ? widget.margin.add(EdgeInsets.only(right: rightAvoidance))
                : widget.margin;
            final bannerLayer = Align(
              alignment: Alignment.topCenter,
              widthFactor: isBounded ? null : 1.0,
              heightFactor: isBounded ? null : 1.0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: effectiveMargin,
                  child: capsule,
                ),
              ),
            );

            if (!widget.dimBackdrop) {
              return bannerLayer;
            }

            final stack = Stack(
              fit: isBounded ? StackFit.expand : StackFit.passthrough,
              children: [
                Positioned.fill(
                  child: AbsorbPointer(
                    child: ColoredBox(
                      color: Colors.black.withOpacity(0.32),
                    ),
                  ),
                ),
                bannerLayer,
              ],
            );

            if (isBounded) {
              return SizedBox(
                width: constraints.maxWidth,
                height: constraints.maxHeight,
                child: stack,
              );
            }
            return stack;
          },
        ),
      ),
    );
  }

  Widget _buildCapsule() {
    final elapsedText = _formatElapsed();
    final detail = widget.detail?.trim() ?? '';

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 680.0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14.0, vertical: 8.0),
        decoration: BoxDecoration(
          color: DeskLinkTheme.darkCard,
          borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
          border: Border.all(color: DeskLinkTheme.darkBorder, width: 1.0),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withOpacity(0.36),
              blurRadius: 16.0,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10.0,
          runSpacing: 6.0,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildAmberDot(),
                const SizedBox(width: 8.0),
                Flexible(
                  child: Text(
                    _formatMessage(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: DeskLinkTypeScale.sizeBody,
                      fontWeight: FontWeight.w600,
                      color: DeskLinkTheme.darkTextPrimary,
                      fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
            if (elapsedText != null || detail.isNotEmpty)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8.0, vertical: 2.0),
                decoration: BoxDecoration(
                  color: DeskLinkTheme.darkElevated,
                  borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                ),
                child: Text(
                  [
                    if (elapsedText != null) elapsedText,
                    if (detail.isNotEmpty) detail,
                  ].join(' · '),
                  style: const TextStyle(
                    fontSize: DeskLinkTypeScale.sizeCaption,
                    fontWeight: FontWeight.w500,
                    color: DeskLinkTheme.darkTextMuted,
                    fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                  ),
                ),
              ),
            if (widget.onRetryNow != null || widget.onExit != null)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.onRetryNow != null)
                    DeskLinkButton(
                      label: '立即重试',
                      variant: DeskLinkButtonVariant.primary,
                      height: 30.0,
                      borderRadius: DeskLinkRadii.chip,
                      padding: const EdgeInsets.symmetric(horizontal: 10.0),
                      onPressed: widget.onRetryNow,
                    ),
                  if (widget.onRetryNow != null && widget.onExit != null)
                    const SizedBox(width: 6.0),
                  if (widget.onExit != null)
                    DeskLinkButton(
                      label: '退出',
                      variant: DeskLinkButtonVariant.secondary,
                      height: 30.0,
                      borderRadius: DeskLinkRadii.chip,
                      padding: const EdgeInsets.symmetric(horizontal: 10.0),
                      onPressed: widget.onExit,
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildAmberDot() {
    if (!_animating) {
      return Container(
        width: 8.0,
        height: 8.0,
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          color: DeskLinkTheme.warningColor,
        ),
      );
    }

    return AnimatedBuilder(
      animation: _pulseController,
      builder: (context, _) {
        final opacity = 0.45 + 0.55 * _pulseController.value;
        return Opacity(
          opacity: opacity,
          child: Container(
            width: 8.0,
            height: 8.0,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: DeskLinkTheme.warningColor,
            ),
          ),
        );
      },
    );
  }
}
