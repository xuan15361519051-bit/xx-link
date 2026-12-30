import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'desklink_theme.dart';

/// Shared shimmer scope synchronizing gradient sweep across descendant
/// [DeskLinkSkeletonBox] and [DeskLinkSkeletonLine] placeholders.
class DeskLinkShimmer extends StatefulWidget {
  final bool animate;
  final Duration duration;
  final Widget child;

  const DeskLinkShimmer({
    super.key,
    this.animate = true,
    this.duration = const Duration(milliseconds: 1400),
    required this.child,
  });

  @override
  State<DeskLinkShimmer> createState() => _DeskLinkShimmerState();
}

class _DeskLinkShimmerState extends State<DeskLinkShimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant DeskLinkShimmer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
    }
    _syncTicker();
  }

  void _syncTicker() {
    final disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final shouldAnimate = widget.animate && !disableAnimations;
    if (shouldAnimate == _running) return;
    _running = shouldAnimate;
    if (shouldAnimate) {
      _controller.repeat();
    } else {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _DeskLinkShimmerScope(
      animation: _running ? _controller : null,
      child: widget.child,
    );
  }
}

class _DeskLinkShimmerScope extends InheritedWidget {
  final Animation<double>? animation;

  const _DeskLinkShimmerScope({
    required this.animation,
    required super.child,
  });

  static _DeskLinkShimmerScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<_DeskLinkShimmerScope>();
  }

  @override
  bool updateShouldNotify(covariant _DeskLinkShimmerScope oldWidget) {
    return oldWidget.animation != animation;
  }
}

/// Pure-Flutter animated shimmer rectangular placeholder using neutral graphite
/// dark tokens (`#24272D` -> `#2E323A`) and crisp light tokens (`#E6E8EE` -> `#F5F6F8`).
class DeskLinkSkeletonBox extends StatefulWidget {
  final double? width;
  final double? height;
  final double borderRadius;
  final bool animate;

  const DeskLinkSkeletonBox({
    super.key,
    this.width,
    this.height,
    this.borderRadius = DeskLinkRadii.chip,
    this.animate = true,
  });

  @override
  State<DeskLinkSkeletonBox> createState() => _DeskLinkSkeletonBoxState();
}

class _DeskLinkSkeletonBoxState extends State<DeskLinkSkeletonBox>
    with SingleTickerProviderStateMixin {
  AnimationController? _localController;
  Animation<double>? _activeAnimation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimationSource();
  }

  @override
  void didUpdateWidget(covariant DeskLinkSkeletonBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animate != widget.animate) {
      _syncAnimationSource();
    }
  }

  void _syncAnimationSource() {
    final disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (!widget.animate || disableAnimations) {
      _localController?.stop();
      _activeAnimation = null;
      return;
    }

    final scope = _DeskLinkShimmerScope.maybeOf(context);
    if (scope != null) {
      _localController?.stop();
      _activeAnimation = scope.animation;
      return;
    }

    _localController ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    if (!_localController!.isAnimating) {
      _localController!.repeat();
    }
    _activeAnimation = _localController;
  }

  @override
  void dispose() {
    _localController?.dispose();
    _localController = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final baseColor =
        isDark ? DeskLinkTheme.darkElevated : DeskLinkTheme.lightBorder;
    final highlightColor =
        isDark ? DeskLinkTheme.darkBorder : DeskLinkTheme.lightCanvas;
    final radius = widget.borderRadius > 0
        ? BorderRadius.circular(widget.borderRadius)
        : BorderRadius.zero;

    final anim = _activeAnimation;
    if (anim == null) {
      return SizedBox(
        width: widget.width,
        height: widget.height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: baseColor,
            borderRadius: radius,
          ),
        ),
      );
    }

    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: AnimatedBuilder(
        animation: anim,
        builder: (context, _) {
          final slide = -1.5 + anim.value * 3.0;
          return DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: Alignment(slide - 0.85, -0.15),
                end: Alignment(slide + 0.85, 0.15),
                colors: <Color>[baseColor, highlightColor, baseColor],
                stops: const <double>[0.0, 0.5, 1.0],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Pure-Flutter pill-shaped text line skeleton placeholder.
class DeskLinkSkeletonLine extends StatelessWidget {
  final double? width;
  final double height;
  final double borderRadius;
  final bool animate;

  const DeskLinkSkeletonLine({
    super.key,
    this.width,
    this.height = 12.0,
    this.borderRadius = 6.0,
    this.animate = true,
  });

  @override
  Widget build(BuildContext context) {
    return DeskLinkSkeletonBox(
      width: width,
      height: height,
      borderRadius: borderRadius,
      animate: animate,
    );
  }
}

/// Android device card skeleton matching [AndroidHomePanel]'s horizontal card:
/// left wallpaper thumbnail placeholder + right title, OS badge, and status pill.
class DeskLinkDeviceCardSkeleton extends StatelessWidget {
  final bool animate;
  final EdgeInsetsGeometry? margin;

  const DeskLinkDeviceCardSkeleton({
    super.key,
    this.animate = true,
    this.margin,
  });

  @override
  Widget build(BuildContext context) {
    final cardColor = DeskLinkTheme.cardColor(context);
    final borderColor = DeskLinkTheme.borderColor(context);
    final radius = BorderRadius.circular(DeskLinkRadii.card);

    return DeskLinkShimmer(
      animate: animate,
      child: Container(
        margin: margin,
        constraints: const BoxConstraints(minHeight: 94.0),
        decoration: BoxDecoration(
          color: cardColor,
          borderRadius: radius,
          border: Border.all(color: borderColor, width: 1.0),
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final thumbWidth = constraints.hasBoundedWidth
                  ? math.min(148.0, math.max(76.0, constraints.maxWidth * 0.38))
                  : 132.0;
              return Row(
                children: [
                  DeskLinkSkeletonBox(
                    width: thumbWidth,
                    height: 94.0,
                    borderRadius: 0.0,
                    animate: animate,
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14.0,
                        vertical: 12.0,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                FractionallySizedBox(
                                  widthFactor: 0.72,
                                  alignment: Alignment.centerLeft,
                                  child: DeskLinkSkeletonLine(
                                    height: 15.0,
                                    borderRadius: 7.5,
                                    animate: animate,
                                  ),
                                ),
                                const SizedBox(height: 10.0),
                                Wrap(
                                  spacing: 8.0,
                                  runSpacing: 6.0,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    DeskLinkSkeletonBox(
                                      width: 22.0,
                                      height: 22.0,
                                      borderRadius: 6.0,
                                      animate: animate,
                                    ),
                                    DeskLinkSkeletonBox(
                                      width: 54.0,
                                      height: 20.0,
                                      borderRadius: DeskLinkRadii.pill,
                                      animate: animate,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8.0),
                          DeskLinkSkeletonBox(
                            width: 14.0,
                            height: 14.0,
                            borderRadius: 4.0,
                            animate: animate,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Desktop home shell skeleton matching [DeskLinkDesktopHome]:
/// left sidebar list rows + right 16:9 stage card + 4 quick-launch tool tiles.
class DeskLinkDesktopHomeSkeleton extends StatelessWidget {
  final bool animate;

  const DeskLinkDesktopHomeSkeleton({
    super.key,
    this.animate = true,
  });

  static const List<double> _sidebarWidthFactors = <double>[
    0.82,
    0.66,
    0.90,
    0.74,
    0.60,
  ];

  @override
  Widget build(BuildContext context) {
    return DeskLinkShimmer(
      animate: animate,
      child: ColoredBox(
        color: DeskLinkTheme.canvasColor(context),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final showSidebar =
                !constraints.hasBoundedWidth || constraints.maxWidth >= 560.0;
            if (!showSidebar) {
              return _buildMainPane(context, compact: true);
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildSidebar(context),
                Expanded(
                  child: _buildMainPane(context, compact: false),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildSidebar(BuildContext context) {
    final sidebarBg = DeskLinkTheme.sidebarBg(context);
    final hairline = DeskLinkTheme.hairlineColor(context);

    return Container(
      width: 224.0,
      decoration: BoxDecoration(
        color: sidebarBg,
        border: Border(right: BorderSide(color: hairline, width: 1.0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12.0, 16.0, 12.0, 12.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DeskLinkSkeletonLine(
                    width: 68.0,
                    height: 11.0,
                    animate: animate,
                  ),
                  const SizedBox(height: 12.0),
                  for (final factor in _sidebarWidthFactors) ...[
                    _buildSidebarRow(factor),
                    const SizedBox(height: 6.0),
                  ],
                  const SizedBox(height: 12.0),
                  DeskLinkSkeletonLine(
                    width: 58.0,
                    height: 11.0,
                    animate: animate,
                  ),
                  const SizedBox(height: 10.0),
                  _buildSidebarRow(0.70),
                  const SizedBox(height: 6.0),
                  _buildSidebarRow(0.56),
                ],
              ),
            ),
          ),
          Container(height: 1.0, color: hairline),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
            child: Row(
              children: [
                DeskLinkSkeletonBox(
                  width: 18.0,
                  height: 18.0,
                  borderRadius: 5.0,
                  animate: animate,
                ),
                const SizedBox(width: 10.0),
                DeskLinkSkeletonLine(
                  width: 52.0,
                  height: 12.0,
                  animate: animate,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSidebarRow(double titleFactor) {
    return SizedBox(
      height: 36.0,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6.0),
        child: Row(
          children: [
            DeskLinkSkeletonBox(
              width: 6.0,
              height: 6.0,
              borderRadius: DeskLinkRadii.pill,
              animate: animate,
            ),
            const SizedBox(width: 8.0),
            DeskLinkSkeletonBox(
              width: 20.0,
              height: 20.0,
              borderRadius: 6.0,
              animate: animate,
            ),
            const SizedBox(width: 10.0),
            Expanded(
              child: FractionallySizedBox(
                widthFactor: titleFactor,
                alignment: Alignment.centerLeft,
                child: DeskLinkSkeletonLine(
                  height: 12.0,
                  animate: animate,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMainPane(BuildContext context, {required bool compact}) {
    final cardColor = DeskLinkTheme.cardColor(context);
    final borderColor = DeskLinkTheme.borderColor(context);
    final hairline = DeskLinkTheme.hairlineColor(context);

    return SingleChildScrollView(
      padding: EdgeInsets.all(
        compact ? DeskLinkSpacing.lg : DeskLinkSpacing.xxl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              DeskLinkSkeletonBox(
                width: 54.0,
                height: 24.0,
                borderRadius: DeskLinkRadii.pill,
                animate: animate,
              ),
              const SizedBox(width: 10.0),
              Flexible(
                child: DeskLinkSkeletonLine(
                  width: 176.0,
                  height: 20.0,
                  borderRadius: 8.0,
                  animate: animate,
                ),
              ),
            ],
          ),
          const SizedBox(height: DeskLinkSpacing.lg),
          Container(
            decoration: BoxDecoration(
              color: cardColor,
              borderRadius: BorderRadius.circular(DeskLinkRadii.card),
              border: Border.all(color: borderColor, width: 1.0),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(DeskLinkRadii.card - 1),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        DeskLinkSkeletonBox(
                          borderRadius: 0.0,
                          animate: animate,
                        ),
                        Center(
                          child: DeskLinkSkeletonBox(
                            width: 124.0,
                            height: 36.0,
                            borderRadius: DeskLinkRadii.control,
                            animate: animate,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    height: 48.0,
                    padding: const EdgeInsets.symmetric(horizontal: 12.0),
                    decoration: BoxDecoration(
                      color: cardColor,
                      border: Border(
                        top: BorderSide(color: hairline, width: 1.0),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        for (int i = 0; i < 4; i++)
                          Flexible(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                              child: DeskLinkSkeletonLine(
                                width: 62.0,
                                height: 11.0,
                                animate: animate,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: DeskLinkSpacing.lg),
          DeskLinkSkeletonLine(
            width: 72.0,
            height: 12.0,
            animate: animate,
          ),
          const SizedBox(height: 10.0),
          if (compact)
            Wrap(
              spacing: 12.0,
              runSpacing: 12.0,
              children: [
                for (int i = 0; i < 4; i++)
                  SizedBox(
                    width: 120.0,
                    child: _buildToolTile(context),
                  ),
              ],
            )
          else
            Row(
              children: [
                for (int i = 0; i < 4; i++) ...[
                  if (i > 0) const SizedBox(width: 12.0),
                  Expanded(child: _buildToolTile(context)),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildToolTile(BuildContext context) {
    return Container(
      height: 82.0,
      padding: const EdgeInsets.all(10.0),
      decoration: BoxDecoration(
        color: DeskLinkTheme.cardColor(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(color: DeskLinkTheme.borderColor(context), width: 1.0),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          DeskLinkSkeletonBox(
            width: 26.0,
            height: 26.0,
            borderRadius: 7.0,
            animate: animate,
          ),
          const SizedBox(height: 8.0),
          DeskLinkSkeletonLine(
            width: 56.0,
            height: 11.0,
            animate: animate,
          ),
        ],
      ),
    );
  }
}

/// File manager skeleton showing a breadcrumb bar followed by icon/name/meta
/// file rows.
class DeskLinkFileListSkeleton extends StatelessWidget {
  final int rowCount;
  final bool animate;

  const DeskLinkFileListSkeleton({
    super.key,
    this.rowCount = 6,
    this.animate = true,
  });

  static const List<double> _nameFactors = <double>[
    0.64,
    0.48,
    0.78,
    0.55,
    0.70,
    0.42,
  ];

  @override
  Widget build(BuildContext context) {
    final cardColor = DeskLinkTheme.cardColor(context);
    final borderColor = DeskLinkTheme.borderColor(context);
    final hairline = DeskLinkTheme.hairlineColor(context);

    return DeskLinkShimmer(
      animate: animate,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: DeskLinkSpacing.md,
              vertical: 10.0,
            ),
            decoration: BoxDecoration(
              color: cardColor,
              borderRadius: BorderRadius.circular(DeskLinkRadii.control),
              border: Border.all(color: borderColor, width: 1.0),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final showThirdSegment = !constraints.hasBoundedWidth ||
                    constraints.maxWidth >= 320.0;
                return Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          DeskLinkSkeletonBox(
                            width: 18.0,
                            height: 18.0,
                            borderRadius: 5.0,
                            animate: animate,
                          ),
                          const SizedBox(width: 8.0),
                          DeskLinkSkeletonLine(
                            width: 48.0,
                            height: 12.0,
                            animate: animate,
                          ),
                          const SizedBox(width: 6.0),
                          DeskLinkSkeletonBox(
                            width: 8.0,
                            height: 8.0,
                            borderRadius: 4.0,
                            animate: animate,
                          ),
                          const SizedBox(width: 6.0),
                          Flexible(
                            child: DeskLinkSkeletonLine(
                              width: 72.0,
                              height: 12.0,
                              animate: animate,
                            ),
                          ),
                          if (showThirdSegment) ...[
                            const SizedBox(width: 6.0),
                            DeskLinkSkeletonBox(
                              width: 8.0,
                              height: 8.0,
                              borderRadius: 4.0,
                              animate: animate,
                            ),
                            const SizedBox(width: 6.0),
                            Flexible(
                              child: DeskLinkSkeletonLine(
                                width: 62.0,
                                height: 12.0,
                                animate: animate,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8.0),
                    DeskLinkSkeletonBox(
                      width: 24.0,
                      height: 24.0,
                      borderRadius: 6.0,
                      animate: animate,
                    ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: DeskLinkSpacing.sm),
          Container(
            decoration: BoxDecoration(
              color: cardColor,
              borderRadius: BorderRadius.circular(DeskLinkRadii.card),
              border: Border.all(color: borderColor, width: 1.0),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final showDateMeta = !constraints.hasBoundedWidth ||
                    constraints.maxWidth >= 360.0;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (int i = 0; i < rowCount; i++) ...[
                      if (i > 0) Container(height: 1.0, color: hairline),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: DeskLinkSpacing.md,
                          vertical: 10.0,
                        ),
                        child: Row(
                          children: [
                            DeskLinkSkeletonBox(
                              width: 26.0,
                              height: 26.0,
                              borderRadius: 6.0,
                              animate: animate,
                            ),
                            const SizedBox(width: DeskLinkSpacing.md),
                            Expanded(
                              child: FractionallySizedBox(
                                widthFactor: _nameFactors[i % _nameFactors.length],
                                alignment: Alignment.centerLeft,
                                child: DeskLinkSkeletonLine(
                                  height: 13.0,
                                  animate: animate,
                                ),
                              ),
                            ),
                            const SizedBox(width: DeskLinkSpacing.md),
                            DeskLinkSkeletonLine(
                              width: 48.0,
                              height: 11.0,
                              animate: animate,
                            ),
                            if (showDateMeta) ...[
                              const SizedBox(width: DeskLinkSpacing.md),
                              DeskLinkSkeletonLine(
                                width: 82.0,
                                height: 11.0,
                                animate: animate,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
