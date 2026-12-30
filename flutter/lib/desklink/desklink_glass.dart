import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'desklink_connection_stage.dart';
import 'desklink_motion.dart';
import 'desklink_theme.dart';

/// Neutral matte canvas backdrop (crisp `#F5F6F8` in light mode, pure neutral
/// graphite `#141518` in dark mode) replacing the legacy glowing liquid canvas.
class DeskLinkLiquidCanvas extends StatelessWidget {
  final Widget child;

  const DeskLinkLiquidCanvas({
    super.key,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: DeskLinkTheme.canvasColor(context),
      child: child,
    );
  }
}

/// Visual role of a [LiquidGlassSurface].
enum LiquidGlassVariant {
  regular,
  elevated,
  sidebar,
  subtle,
  tinted,
  danger,
}

/// Neutral matte surface container preserving the [LiquidGlassSurface] API
/// without blur filters, specular strips, or cold blue-black tints.
class LiquidGlassSurface extends StatelessWidget {
  final Widget? child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final LiquidGlassVariant variant;
  final double blurSigma;
  final BoxConstraints? constraints;
  final double? width;
  final double? height;
  final Color? tintColor;

  const LiquidGlassSurface({
    super.key,
    this.child,
    this.borderRadius = 16,
    this.padding,
    this.margin,
    this.variant = LiquidGlassVariant.regular,
    this.blurSigma = 20,
    this.constraints,
    this.width,
    this.height,
    this.tintColor,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final style = _resolveSurfaceStyle(context, isDark);
    final hasRoundedCorners = borderRadius > 0;
    final radius = hasRoundedCorners
        ? BorderRadius.circular(borderRadius)
        : BorderRadius.zero;

    final Widget surfaceLayer = DecoratedBox(
      decoration: BoxDecoration(
        color: style.fillColor,
        borderRadius: radius,
        border: hasRoundedCorners
            ? Border.all(color: style.borderColor, width: 1.0)
            : null,
      ),
      child: Padding(
        padding: padding ?? EdgeInsets.zero,
        child: child ?? const SizedBox.shrink(),
      ),
    );

    return Container(
      margin: margin,
      width: width,
      height: height,
      constraints: constraints,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: hasRoundedCorners ? style.shadows : const <BoxShadow>[],
      ),
      child: hasRoundedCorners
          ? ClipRRect(
              borderRadius: radius,
              child: surfaceLayer,
            )
          : ClipRect(child: surfaceLayer),
    );
  }

  _GlassSurfaceStyle _resolveSurfaceStyle(BuildContext context, bool isDark) {
    final accent = tintColor ?? DeskLinkTheme.actionBlue(context);
    final danger = tintColor ?? DeskLinkTheme.dangerAccent(context);

    switch (variant) {
      case LiquidGlassVariant.regular:
        return _GlassSurfaceStyle(
          fillColor:
              isDark ? DeskLinkTheme.darkCard : DeskLinkTheme.lightCard,
          borderColor:
              isDark ? DeskLinkTheme.darkBorder : DeskLinkTheme.lightBorder,
          shadows: [
            BoxShadow(
              color: Colors.black.withOpacity(isDark ? 0.24 : 0.05),
              blurRadius: isDark ? 16 : 12,
              offset: const Offset(0, 3),
            ),
          ],
        );
      case LiquidGlassVariant.elevated:
        return _GlassSurfaceStyle(
          fillColor:
              isDark ? DeskLinkTheme.darkElevated : DeskLinkTheme.lightCard,
          borderColor:
              isDark ? DeskLinkTheme.darkBorder : DeskLinkTheme.lightBorder,
          shadows: [
            BoxShadow(
              color: Colors.black.withOpacity(isDark ? 0.34 : 0.08),
              blurRadius: isDark ? 24 : 18,
              offset: const Offset(0, 6),
            ),
          ],
        );
      case LiquidGlassVariant.sidebar:
        return _GlassSurfaceStyle(
          fillColor:
              isDark ? DeskLinkTheme.darkSidebar : DeskLinkTheme.lightSubtle,
          borderColor:
              isDark ? DeskLinkTheme.darkHairline : DeskLinkTheme.lightBorder,
          shadows: [
            BoxShadow(
              color: Colors.black.withOpacity(isDark ? 0.16 : 0.03),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        );
      case LiquidGlassVariant.subtle:
        return _GlassSurfaceStyle(
          fillColor:
              isDark ? DeskLinkTheme.darkElevated : DeskLinkTheme.lightSubtle,
          borderColor:
              isDark ? DeskLinkTheme.darkHairline : DeskLinkTheme.lightBorder,
          shadows: const [],
        );
      case LiquidGlassVariant.tinted:
        final baseFill =
            isDark ? DeskLinkTheme.darkCard : DeskLinkTheme.lightCard;
        return _GlassSurfaceStyle(
          fillColor: Color.alphaBlend(
            accent.withOpacity(isDark ? 0.14 : 0.08),
            baseFill,
          ),
          borderColor: accent.withOpacity(isDark ? 0.36 : 0.25),
          shadows: [
            BoxShadow(
              color: Colors.black.withOpacity(isDark ? 0.22 : 0.05),
              blurRadius: 14,
              offset: const Offset(0, 4),
            ),
          ],
        );
      case LiquidGlassVariant.danger:
        final baseFill =
            isDark ? DeskLinkTheme.darkCard : DeskLinkTheme.lightCard;
        return _GlassSurfaceStyle(
          fillColor: Color.alphaBlend(
            danger.withOpacity(isDark ? 0.14 : 0.08),
            baseFill,
          ),
          borderColor: danger.withOpacity(isDark ? 0.38 : 0.26),
          shadows: [
            BoxShadow(
              color: Colors.black.withOpacity(isDark ? 0.22 : 0.05),
              blurRadius: 14,
              offset: const Offset(0, 4),
            ),
          ],
        );
    }
  }
}

class _GlassSurfaceStyle {
  final Color fillColor;
  final Color borderColor;
  final List<BoxShadow> shadows;

  const _GlassSurfaceStyle({
    required this.fillColor,
    required this.borderColor,
    required this.shadows,
  });
}

/// Visual variant of [LiquidGlassButton].
enum LiquidGlassButtonVariant {
  primary,
  secondary,
  subtle,
  danger,
}

/// Matte tactile button preserving the [LiquidGlassButton] API with `0.975`
/// press scale and clean hover/disabled states.
class LiquidGlassButton extends StatefulWidget {
  final Widget child;
  final VoidCallback? onPressed;
  final LiquidGlassButtonVariant variant;
  final EdgeInsetsGeometry? padding;
  final double height;
  final double borderRadius;
  final bool expanded;

  const LiquidGlassButton({
    super.key,
    required this.child,
    this.onPressed,
    this.variant = LiquidGlassButtonVariant.primary,
    this.padding,
    this.height = 38,
    this.borderRadius = 10,
    this.expanded = false,
  });

  @override
  State<LiquidGlassButton> createState() => _LiquidGlassButtonState();
}

class _LiquidGlassButtonState extends State<LiquidGlassButton> {
  bool _hovered = false;
  bool _pressed = false;

  bool get _enabled => widget.onPressed != null;

  @override
  void didUpdateWidget(covariant LiquidGlassButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_enabled && _pressed) {
      _pressed = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final style = _resolveButtonStyle(context, isDark);
    final radius = BorderRadius.circular(widget.borderRadius);

    return Semantics(
      button: true,
      enabled: _enabled,
      onTap: widget.onPressed,
      child: MouseRegion(
        cursor: _enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: _enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: _enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: _enabled ? () => setState(() => _pressed = false) : null,
          onTap: widget.onPressed,
          child: AnimatedScale(
            scale: _enabled && _pressed ? 0.975 : 1.0,
            duration: DeskLinkMotion.effectiveDuration(
              context,
              DeskLinkMotion.fast,
            ),
            curve: DeskLinkMotion.easeOut,
            child: AnimatedContainer(
              duration: DeskLinkMotion.effectiveDuration(
                context,
                DeskLinkMotion.crossFade,
              ),
              curve: DeskLinkMotion.easeOut,
              height: widget.height,
              width: widget.expanded ? double.infinity : null,
              padding: widget.padding ??
                  const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: style.backgroundColor,
                borderRadius: radius,
                border: Border.all(color: style.borderColor, width: 1.0),
              ),
              child: Center(
                widthFactor: widget.expanded ? null : 1.0,
                child: IconTheme.merge(
                  data: IconThemeData(
                    color: style.foregroundColor,
                    size: 16,
                  ),
                  child: DefaultTextStyle.merge(
                    style: TextStyle(
                      color: style.foregroundColor,
                      fontSize: DeskLinkTypeScale.sizeBody,
                      fontWeight: FontWeight.w600,
                      height: 1.2,
                      fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                    ),
                    child: widget.child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  _ButtonStyle _resolveButtonStyle(BuildContext context, bool isDark) {
    final enabled = _enabled;
    final activeHover = enabled && _hovered;
    final activePress = enabled && _pressed;

    switch (widget.variant) {
      case LiquidGlassButtonVariant.primary:
        if (!enabled) {
          return _ButtonStyle(
            backgroundColor:
                isDark ? DeskLinkTheme.darkElevated : DeskLinkTheme.lightSubtle,
            borderColor:
                isDark ? DeskLinkTheme.darkHairline : DeskLinkTheme.lightBorder,
            foregroundColor: DeskLinkTheme.textMuted(context),
          );
        }
        final base = DeskLinkTheme.actionBlue(context);
        final bg = activePress
            ? Color.lerp(base, Colors.black, 0.14)!
            : (activeHover
                ? (isDark
                    ? Color.lerp(base, Colors.white, 0.10)!
                    : Color.lerp(base, Colors.black, 0.08)!)
                : base);
        return _ButtonStyle(
          backgroundColor: bg,
          borderColor: bg,
          foregroundColor: Colors.white,
        );

      case LiquidGlassButtonVariant.danger:
        if (!enabled) {
          return _ButtonStyle(
            backgroundColor:
                isDark ? DeskLinkTheme.darkElevated : DeskLinkTheme.lightSubtle,
            borderColor:
                isDark ? DeskLinkTheme.darkHairline : DeskLinkTheme.lightBorder,
            foregroundColor: DeskLinkTheme.textMuted(context),
          );
        }
        const base = DeskLinkTheme.dangerColor;
        final bg = activePress
            ? const Color(0xFFB91C1C)
            : (activeHover ? const Color(0xFFDC2626) : base);
        return _ButtonStyle(
          backgroundColor: bg,
          borderColor: bg,
          foregroundColor: Colors.white,
        );

      case LiquidGlassButtonVariant.secondary:
        if (!enabled) {
          return _ButtonStyle(
            backgroundColor:
                isDark ? DeskLinkTheme.darkCard : DeskLinkTheme.lightSubtle,
            borderColor:
                isDark ? DeskLinkTheme.darkHairline : DeskLinkTheme.lightBorder,
            foregroundColor: DeskLinkTheme.textMuted(context).withOpacity(0.70),
          );
        }
        final base =
            isDark ? DeskLinkTheme.darkElevated : DeskLinkTheme.lightCard;
        final bg = activePress
            ? (isDark ? const Color(0xFF1F2228) : const Color(0xFFE6E8EE))
            : (activeHover
                ? (isDark
                    ? const Color(0xFF2B2F37)
                    : DeskLinkTheme.lightSubtle)
                : base);
        return _ButtonStyle(
          backgroundColor: bg,
          borderColor: DeskLinkTheme.borderColor(context),
          foregroundColor: DeskLinkTheme.textPrimary(context),
        );

      case LiquidGlassButtonVariant.subtle:
        if (!enabled) {
          return _ButtonStyle(
            backgroundColor: Colors.transparent,
            borderColor: Colors.transparent,
            foregroundColor: DeskLinkTheme.textMuted(context).withOpacity(0.55),
          );
        }
        final bg = activePress
            ? (isDark
                ? Colors.white.withOpacity(0.09)
                : DeskLinkTheme.lightTextPrimary.withOpacity(0.08))
            : (activeHover
                ? DeskLinkTheme.glassHoverFill(context)
                : Colors.transparent);
        return _ButtonStyle(
          backgroundColor: bg,
          borderColor: activeHover
              ? DeskLinkTheme.hairlineColor(context)
              : Colors.transparent,
          foregroundColor: DeskLinkTheme.textPrimary(context),
        );
    }
  }
}

class _ButtonStyle {
  final Color backgroundColor;
  final Color borderColor;
  final Color foregroundColor;

  const _ButtonStyle({
    required this.backgroundColor,
    required this.borderColor,
    required this.foregroundColor,
  });
}

/// Compact matte icon button with subtle hover and active tint states.
class LiquidGlassIconButton extends StatefulWidget {
  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final double size;
  final Color? iconColor;
  final bool active;

  const LiquidGlassIconButton({
    super.key,
    required this.icon,
    this.onPressed,
    this.tooltip,
    this.size = 32,
    this.iconColor,
    this.active = false,
  });

  @override
  State<LiquidGlassIconButton> createState() => _LiquidGlassIconButtonState();
}

class _LiquidGlassIconButtonState extends State<LiquidGlassIconButton> {
  bool _hovered = false;
  bool _pressed = false;

  bool get _enabled => widget.onPressed != null;

  @override
  Widget build(BuildContext context) {
    final accent = DeskLinkTheme.actionBlue(context);

    final Color bgColor;
    final Color borderColor;
    if (widget.active) {
      bgColor = DeskLinkTheme.glassSelectedFill(context);
      borderColor = DeskLinkTheme.glassSelectedBorder(context);
    } else if (_enabled && _hovered) {
      bgColor = DeskLinkTheme.glassHoverFill(context);
      borderColor = DeskLinkTheme.glassHairlineBorder(context);
    } else {
      bgColor = Colors.transparent;
      borderColor = Colors.transparent;
    }

    final defaultColor = widget.active
        ? accent
        : DeskLinkTheme.textSecondary(context);
    final resolvedIconColor =
        (widget.iconColor ?? defaultColor).withOpacity(_enabled ? 1.0 : 0.42);

    Widget button = Semantics(
      button: true,
      enabled: _enabled,
      label: widget.tooltip,
      onTap: widget.onPressed,
      child: MouseRegion(
        cursor: _enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: _enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: _enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: _enabled ? () => setState(() => _pressed = false) : null,
          onTap: widget.onPressed,
          child: AnimatedScale(
            scale: _enabled && _pressed ? 0.94 : 1.0,
            duration: DeskLinkMotion.effectiveDuration(
              context,
              DeskLinkMotion.fast,
            ),
            curve: DeskLinkMotion.easeOut,
            child: AnimatedContainer(
              duration: DeskLinkMotion.effectiveDuration(
                context,
                DeskLinkMotion.crossFade,
              ),
              curve: DeskLinkMotion.easeOut,
              width: widget.size,
              height: widget.size,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: BorderRadius.circular(widget.size * 0.31),
                border: Border.all(color: borderColor, width: 1.0),
              ),
              child: Icon(
                widget.icon,
                size: widget.size * 0.54,
                color: resolvedIconColor,
              ),
            ),
          ),
        ),
      ),
    );

    final tip = widget.tooltip?.trim() ?? '';
    if (tip.isNotEmpty) {
      button = Tooltip(message: tip, child: button);
    }
    return button;
  }
}

/// Lightweight matte list row with clean selection and hover states.
class LiquidGlassRow extends StatefulWidget {
  final Widget child;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;

  const LiquidGlassRow({
    super.key,
    required this.child,
    this.selected = false,
    this.onTap,
    this.onDoubleTap,
    this.borderRadius = 11,
    this.padding,
  });

  @override
  State<LiquidGlassRow> createState() => _LiquidGlassRowState();
}

class _LiquidGlassRowState extends State<LiquidGlassRow> {
  bool _hovered = false;
  Duration? _pendingDownTimeStamp;
  Duration? _lastTapTimeStamp;

  bool get _interactive => widget.onTap != null || widget.onDoubleTap != null;

  void _handleTap() {
    final now = _pendingDownTimeStamp;
    final prev = _lastTapTimeStamp;
    if (widget.onDoubleTap != null &&
        now != null &&
        prev != null &&
        now >= prev &&
        (now - prev) <= kDoubleTapTimeout) {
      _lastTapTimeStamp = null;
      widget.onDoubleTap!();
      return;
    }
    _lastTapTimeStamp = now;
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(widget.borderRadius);

    final Color bg;
    final Color border;
    if (widget.selected) {
      bg = DeskLinkTheme.glassSelectedFill(context);
      border = DeskLinkTheme.glassSelectedBorder(context);
    } else if (_hovered && _interactive) {
      bg = DeskLinkTheme.glassHoverFill(context);
      border = DeskLinkTheme.glassHairlineBorder(context);
    } else {
      bg = Colors.transparent;
      border = Colors.transparent;
    }

    return MouseRegion(
      cursor: _interactive ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (event) => _pendingDownTimeStamp = event.timeStamp,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _interactive ? _handleTap : null,
          child: AnimatedContainer(
            duration: DeskLinkMotion.effectiveDuration(
              context,
              DeskLinkMotion.crossFade,
            ),
            curve: DeskLinkMotion.easeOut,
            padding: widget.padding ??
                const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: radius,
              border: Border.all(color: border, width: 1.0),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Option descriptor for [LiquidSegmentedControl].
class LiquidSegmentOption<T> {
  final T value;
  final String label;
  final IconData? icon;

  const LiquidSegmentOption({
    required this.value,
    required this.label,
    this.icon,
  });
}

/// Recessed matte track with a smoothly sliding neutral thumb pill.
class LiquidSegmentedControl<T> extends StatelessWidget {
  final T value;
  final List<LiquidSegmentOption<T>> options;
  final ValueChanged<T>? onChanged;
  final double height;

  const LiquidSegmentedControl({
    super.key,
    required this.value,
    required this.options,
    this.onChanged,
    this.height = 32,
  });

  @override
  Widget build(BuildContext context) {
    if (options.isEmpty) {
      return SizedBox(height: height);
    }

    final isDark = DeskLinkTheme.isDark(context);
    final outerRadius = BorderRadius.circular(height * 0.34);
    final thumbRadius = BorderRadius.circular((height - 6) * 0.31);
    final selectedIndex = options.indexWhere((opt) => opt.value == value);
    final count = options.length;
    final alignX = (count <= 1 || selectedIndex < 0)
        ? 0.0
        : -1.0 + (2.0 * selectedIndex) / (count - 1);

    return Container(
      height: height,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: DeskLinkTheme.segmentedTrackBg(context),
        borderRadius: outerRadius,
        border: Border.all(
          color: DeskLinkTheme.glassHairlineBorder(context),
          width: 1.0,
        ),
      ),
      child: Stack(
        children: [
          if (selectedIndex >= 0)
            Positioned.fill(
              child: AnimatedAlign(
                alignment: Alignment(alignX, 0),
                duration: DeskLinkMotion.effectiveDuration(
                  context,
                  DeskLinkMotion.standard,
                ),
                curve: DeskLinkMotion.easeOut,
                child: FractionallySizedBox(
                  widthFactor: 1 / count,
                  heightFactor: 1.0,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: DeskLinkTheme.segmentedThumbBg(context),
                      borderRadius: thumbRadius,
                      border: Border.all(
                        color: DeskLinkTheme.borderColor(context),
                        width: 1.0,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(isDark ? 0.20 : 0.06),
                          blurRadius: 4,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          Row(
            children: [
              for (final option in options)
                Expanded(
                  child: _SegmentItem<T>(
                    option: option,
                    selected: option.value == value,
                    onTap: onChanged == null
                        ? null
                        : () => onChanged!(option.value),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SegmentItem<T> extends StatelessWidget {
  final LiquidSegmentOption<T> option;
  final bool selected;
  final VoidCallback? onTap;

  const _SegmentItem({
    required this.option,
    required this.selected,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final textColor = selected
        ? DeskLinkTheme.textPrimary(context)
        : DeskLinkTheme.textMuted(context);

    return MouseRegion(
      cursor: onTap != null ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (option.icon != null) ...[
                  Icon(option.icon, size: 13, color: textColor),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: AnimatedDefaultTextStyle(
                    duration: DeskLinkMotion.effectiveDuration(
                      context,
                      DeskLinkMotion.crossFade,
                    ),
                    curve: DeskLinkMotion.easeOut,
                    style: DefaultTextStyle.of(context).style.merge(
                          TextStyle(
                            fontSize: DeskLinkTypeScale.sizeCaption,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w500,
                            color: textColor,
                            height: 1.15,
                            fontFamilyFallback:
                                DeskLinkTheme.fontFamilyFallback,
                          ),
                        ),
                    child: Text(
                      option.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      softWrap: false,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact 38×22 animated matte pill toggle switch.
class LiquidGlassSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color? activeColor;

  const LiquidGlassSwitch({
    super.key,
    required this.value,
    this.onChanged,
    this.activeColor,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final enabled = onChanged != null;
    final resolvedActive = activeColor ?? DeskLinkTheme.actionBlue(context);
    final trackColor = value
        ? resolvedActive
        : (isDark ? const Color(0xFF343842) : const Color(0xFFD1D5DB));

    return Semantics(
      toggled: value,
      enabled: enabled,
      onTap: enabled ? () => onChanged!(!value) : null,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? () => onChanged!(!value) : null,
          child: Opacity(
            opacity: enabled ? 1.0 : 0.55,
            child: AnimatedContainer(
              duration: DeskLinkMotion.effectiveDuration(
                context,
                DeskLinkMotion.standard,
              ),
              curve: DeskLinkMotion.easeOut,
              width: 38,
              height: 22,
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                color: trackColor,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: value
                      ? resolvedActive
                      : DeskLinkTheme.glassHairlineBorder(context),
                  width: 1.0,
                ),
              ),
              child: AnimatedAlign(
                alignment:
                    value ? Alignment.centerRight : Alignment.centerLeft,
                duration: DeskLinkMotion.effectiveDuration(
                  context,
                  DeskLinkMotion.standard,
                ),
                curve: DeskLinkMotion.easeOut,
                child: Container(
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.18),
                        blurRadius: 3,
                        offset: const Offset(0, 1),
                      ),
                    ],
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

/// Compact 999-radius matte micro-pill badge.
class LiquidGlassBadge extends StatelessWidget {
  final String label;
  final Color? tint;
  final IconData? icon;

  const LiquidGlassBadge({
    super.key,
    required this.label,
    this.tint,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final color = tint ?? DeskLinkTheme.actionBlue(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(isDark ? 0.16 : 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: color.withOpacity(isDark ? 0.34 : 0.24),
          width: 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: DeskLinkTypeScale.sizeMicro,
              fontWeight: FontWeight.w600,
              color: color,
              height: 1.15,
              fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
            ),
          ),
        ],
      ),
    );
  }
}

/// Rounded XX Link brand emblem rendering `assets/icon.png` with soft shadow and
/// a neutral geometric fallback if assets are unavailable in minimal tests.
class DeskLinkBrandMark extends StatelessWidget {
  final double size;
  final double borderRadius;

  const DeskLinkBrandMark({
    super.key,
    this.size = 32,
    this.borderRadius = 8,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final radius = BorderRadius.circular(borderRadius);

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(isDark ? 0.30 : 0.12),
            blurRadius: size * 0.28,
            offset: Offset(0, size * 0.08),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Image.asset(
          'assets/icon.png',
          width: size,
          height: size,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.high,
          errorBuilder: (_, __, ___) => DecoratedBox(
            decoration: const BoxDecoration(
              color: DeskLinkTheme.darkElevated,
            ),
            child: Center(
              child: Icon(
                Icons.link_rounded,
                size: size * 0.56,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Matte elevated dialog container preserving [DeskLinkGlassDialog] API across
/// both [showDialog] and [OverlayDialogManager].
class DeskLinkGlassDialog extends StatelessWidget {
  final String? title;
  final Widget? titleWidget;
  final IconData? icon;
  final Color? iconColor;
  final Widget content;
  final List<Widget> actions;
  final double maxWidth;
  final VoidCallback? onSubmit;
  final VoidCallback? onCancel;

  const DeskLinkGlassDialog({
    super.key,
    this.title,
    this.titleWidget,
    this.icon,
    this.iconColor,
    required this.content,
    this.actions = const <Widget>[],
    this.maxWidth = 420,
    this.onSubmit,
    this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final accent = iconColor ?? DeskLinkTheme.actionBlue(context);
    final bindings = <ShortcutActivator, VoidCallback>{
      if (onCancel != null)
        const SingleActivator(LogicalKeyboardKey.escape): onCancel!,
      if (onSubmit != null) ...{
        const SingleActivator(LogicalKeyboardKey.enter): onSubmit!,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): onSubmit!,
      },
    };

    Widget card = Material(
      type: MaterialType.transparency,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.elevated,
            borderRadius: DeskLinkRadii.dialog,
            blurSigma: 0,
            constraints: BoxConstraints(maxWidth: maxWidth),
            padding: const EdgeInsets.all(DeskLinkSpacing.xxl),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (titleWidget != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: titleWidget!,
                    )
                  else if (title != null && title!.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(
                        children: [
                          if (icon != null) ...[
                            Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                color: accent.withOpacity(
                                  DeskLinkTheme.isDark(context) ? 0.16 : 0.10,
                                ),
                                borderRadius: BorderRadius.circular(
                                  DeskLinkRadii.chip,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Icon(icon, size: 17, color: accent),
                            ),
                            const SizedBox(width: 10),
                          ],
                          Expanded(
                            child: Text(
                              title!,
                              style: DeskLinkTypeScale.headline(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  DefaultTextStyle.merge(
                    style: DeskLinkTypeScale.body(
                      context,
                      color: DeskLinkTheme.textSecondary(context),
                      height: 1.48,
                    ),
                    child: content,
                  ),
                  if (actions.isNotEmpty) ...[
                    const SizedBox(height: DeskLinkSpacing.xl),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        for (int i = 0; i < actions.length; i++) ...[
                          if (i > 0) const SizedBox(width: 8),
                          actions[i],
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (bindings.isNotEmpty) {
      card = CallbackShortcuts(
        bindings: bindings,
        child: Focus(autofocus: true, child: card),
      );
    }
    return card;
  }
}

/// Presents a [DeskLinkGlassDialog] via Flutter's modal [showDialog] with a
/// clean matte backdrop.
Future<T?> showDeskLinkGlassDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  return showDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: DeskLinkTheme.isDark(context)
        ? Colors.black.withOpacity(0.54)
        : Colors.black.withOpacity(0.28),
    builder: (ctx) => DeskLinkDialogTransition(child: builder(ctx)),
  );
}

/// Presents a matte confirmation dialog with Cancel + Confirm buttons.
Future<bool> showDeskLinkConfirmDialog({
  required BuildContext context,
  required String title,
  required String message,
  required String confirmLabel,
  String cancelLabel = '取消',
  bool destructive = false,
  IconData? icon,
}) async {
  final result = await showDeskLinkGlassDialog<bool>(
    context: context,
    builder: (ctx) {
      final accent = destructive
          ? DeskLinkTheme.dangerAccent(ctx)
          : DeskLinkTheme.actionBlue(ctx);
      return DeskLinkGlassDialog(
        title: title,
        icon: icon ??
            (destructive
                ? Icons.warning_amber_rounded
                : Icons.help_outline_rounded),
        iconColor: accent,
        onCancel: () => Navigator.of(ctx).pop(false),
        onSubmit: () => Navigator.of(ctx).pop(true),
        content: Text(
          message,
          style: DeskLinkTypeScale.body(
            ctx,
            color: DeskLinkTheme.textSecondary(ctx),
            height: 1.5,
          ),
        ),
        actions: [
          LiquidGlassButton(
            variant: LiquidGlassButtonVariant.secondary,
            height: 36,
            borderRadius: DeskLinkRadii.control,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              cancelLabel,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          LiquidGlassButton(
            variant: destructive
                ? LiquidGlassButtonVariant.danger
                : LiquidGlassButtonVariant.primary,
            height: 36,
            borderRadius: DeskLinkRadii.control,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              confirmLabel,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      );
    },
  );
  return result == true;
}

/// Matte single-card connecting overlay whose status text updates in place
/// without flashing a second modal over the remote canvas.
class DeskLinkConnectingOverlayCard extends StatelessWidget {
  final ValueListenable<String> statusListenable;
  final bool showCancel;
  final String cancelLabel;
  final VoidCallback? onCancel;
  final String? deviceName;
  final String? phaseHint;
  final bool showSteps;

  const DeskLinkConnectingOverlayCard({
    super.key,
    required this.statusListenable,
    this.showCancel = true,
    this.cancelLabel = '取消',
    this.onCancel,
    this.deviceName,
    this.phaseHint,
    this.showSteps = false,
  });

  @override
  Widget build(BuildContext context) {
    final accent = DeskLinkTheme.actionBlue(context);
    final normalizedDeviceName = deviceName?.trim() ?? '';
    final normalizedPhaseHint = phaseHint?.trim() ?? '';

    Widget card = Material(
      type: MaterialType.transparency,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.elevated,
            borderRadius: DeskLinkRadii.dialog,
            blurSigma: 0,
            constraints: showSteps
                ? const BoxConstraints(minWidth: 260, maxWidth: 340)
                : const BoxConstraints(minWidth: 230, maxWidth: 310),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: accent,
                  ),
                ),
                const SizedBox(height: 16),
                if (normalizedDeviceName.isNotEmpty) ...[
                  Text(
                    normalizedDeviceName,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: DeskLinkTypeScale.sizeTitle,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                      color: DeskLinkTheme.textPrimary(context),
                      fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                ValueListenableBuilder<String>(
                  valueListenable: statusListenable,
                  builder: (context, statusText, _) {
                    final resolvedPhase = showSteps
                        ? resolveDeskLinkConnectionPhase(
                            hasPeerInfo: false,
                            waitForFirstImage: false,
                            hasTransportInfo: false,
                            statusHint: '$statusText $normalizedPhaseHint',
                          )
                        : null;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          statusText,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            height: 1.38,
                            color: DeskLinkTheme.textPrimary(context),
                            fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                          ),
                        ),
                        if (normalizedPhaseHint.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            normalizedPhaseHint,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: DeskLinkTypeScale.caption(context),
                          ),
                        ],
                        if (resolvedPhase != null) ...[
                          const SizedBox(height: 14),
                          _OverlayPhaseSteps(
                            currentPhase: resolvedPhase,
                            accent: accent,
                          ),
                        ],
                      ],
                    );
                  },
                ),
                if (showCancel && onCancel != null) ...[
                  const SizedBox(height: 16),
                  LiquidGlassButton(
                    variant: LiquidGlassButtonVariant.secondary,
                    height: 34,
                    borderRadius: DeskLinkRadii.control,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    onPressed: onCancel,
                    child: Text(
                      cancelLabel,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );

    if (showCancel && onCancel != null) {
      card = CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.escape): onCancel!,
        },
        child: Focus(autofocus: true, child: card),
      );
    }
    return card;
  }
}

class _OverlayPhaseSteps extends StatelessWidget {
  final DeskLinkConnectionPhase currentPhase;
  final Color accent;

  const _OverlayPhaseSteps({
    required this.currentPhase,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: DeskLinkTheme.subtleColor(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.control),
        border: Border.all(
          color: DeskLinkTheme.hairlineColor(context),
          width: 1.0,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < DeskLinkConnectionPhase.values.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            _buildStep(context, DeskLinkConnectionPhase.values[i]),
          ],
        ],
      ),
    );
  }

  Widget _buildStep(BuildContext context, DeskLinkConnectionPhase step) {
    final isDone = step.index < currentPhase.index;
    final isCurrent = step.index == currentPhase.index;

    final Color textColor;
    final FontWeight fontWeight;
    if (isCurrent) {
      textColor = DeskLinkTheme.textPrimary(context);
      fontWeight = FontWeight.w600;
    } else if (isDone) {
      textColor = DeskLinkTheme.textSecondary(context);
      fontWeight = FontWeight.w500;
    } else {
      textColor = DeskLinkTheme.textMuted(context);
      fontWeight = FontWeight.w400;
    }

    final Widget indicator;
    if (isDone) {
      indicator = const Icon(
        Icons.check_circle_rounded,
        size: 14,
        color: DeskLinkTheme.onlineColor,
      );
    } else if (isCurrent) {
      indicator = Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: accent,
        ),
      );
    } else {
      indicator = Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: DeskLinkTheme.borderColor(context),
            width: 1.5,
          ),
        ),
      );
    }

    return Row(
      children: [
        SizedBox(width: 14, height: 14, child: Center(child: indicator)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            step.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: DeskLinkTypeScale.sizeCaption,
              fontWeight: fontWeight,
              color: textColor,
              height: 1.25,
              fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
            ),
          ),
        ),
      ],
    );
  }
}
