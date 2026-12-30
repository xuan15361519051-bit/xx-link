import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'desklink_motion.dart';
import 'desklink_theme.dart';

/// Visual variant for [DeskLinkButton].
enum DeskLinkButtonVariant {
  primary,
  secondary,
  ghost,
  danger,
}

/// Design System 2.0 matte action button with hover, pressed, focus, and
/// disabled states, [SystemMouseCursors.click], [DeskLinkPressScale], and
/// 10px rounded corners.
class DeskLinkButton extends StatefulWidget {
  final Widget? child;
  final String? label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final DeskLinkButtonVariant variant;
  final EdgeInsetsGeometry? padding;
  final double height;
  final double borderRadius;
  final bool expanded;
  final bool loading;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? tooltip;
  final String? semanticLabel;

  const DeskLinkButton({
    super.key,
    this.child,
    this.label,
    this.icon,
    this.onPressed,
    this.variant = DeskLinkButtonVariant.primary,
    this.padding,
    this.height = 38.0,
    this.borderRadius = DeskLinkRadii.control,
    this.expanded = false,
    this.loading = false,
    this.focusNode,
    this.autofocus = false,
    this.tooltip,
    this.semanticLabel,
  }) : assert(child != null || label != null,
            'DeskLinkButton requires either child or label.');

  @override
  State<DeskLinkButton> createState() => _DeskLinkButtonState();
}

class _DeskLinkButtonState extends State<DeskLinkButton> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  bool get _enabled => widget.onPressed != null && !widget.loading;

  @override
  void didUpdateWidget(covariant DeskLinkButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_enabled && _pressed) {
      _pressed = false;
    }
  }

  void _activate() {
    if (!_enabled) return;
    widget.onPressed?.call();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final style = _resolveStyle(context, isDark);
    final radius = BorderRadius.circular(widget.borderRadius);
    final focusColor = widget.variant == DeskLinkButtonVariant.danger
        ? DeskLinkTheme.dangerAccent(context)
        : DeskLinkTheme.actionBlue(context);
    final showFocus = _enabled && _focused;

    final Widget contentChild = widget.child ??
        Text(
          widget.label ?? '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          softWrap: false,
        );

    final Widget innerContent = widget.loading
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2.0,
                  color: style.foreground,
                ),
              ),
              const SizedBox(width: DeskLinkSpacing.sm),
              Flexible(child: contentChild),
            ],
          )
        : (widget.icon != null
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(widget.icon, size: 16, color: style.foreground),
                  const SizedBox(width: 6),
                  Flexible(child: contentChild),
                ],
              )
            : contentChild);

    Widget button = Semantics(
      button: true,
      enabled: _enabled,
      label: widget.semanticLabel ?? widget.label,
      onTap: _enabled ? _activate : null,
      child: FocusableActionDetector(
        enabled: _enabled,
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        mouseCursor:
            _enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _activate();
              return null;
            },
          ),
        },
        onShowHoverHighlight: (hovered) {
          if (_hovered != hovered) {
            setState(() {
              _hovered = hovered;
              if (!hovered) _pressed = false;
            });
          }
        },
        onShowFocusHighlight: (focused) {
          if (_focused != focused) {
            setState(() => _focused = focused);
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: _enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: _enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel:
              _enabled ? () => setState(() => _pressed = false) : null,
          onTap: _enabled ? _activate : null,
          child: DeskLinkPressScale(
            enabled: _enabled,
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
                color: style.background,
                borderRadius: radius,
                border: Border.all(
                  color: showFocus ? focusColor : style.border,
                  width: showFocus ? 1.5 : 1.0,
                ),
                boxShadow: showFocus
                    ? <BoxShadow>[
                        BoxShadow(
                          color: focusColor.withOpacity(0.28),
                          spreadRadius: 1.5,
                        ),
                      ]
                    : const <BoxShadow>[],
              ),
              child: Center(
                widthFactor: widget.expanded ? null : 1.0,
                child: IconTheme.merge(
                  data: IconThemeData(color: style.foreground, size: 16),
                  child: DefaultTextStyle.merge(
                    style: TextStyle(
                      fontSize: DeskLinkTypeScale.sizeBody,
                      fontWeight: FontWeight.w600,
                      height: 1.2,
                      color: style.foreground,
                      fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                    ),
                    child: innerContent,
                  ),
                ),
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

  _DeskLinkButtonStyle _resolveStyle(BuildContext context, bool isDark) {
    final enabled = _enabled;
    final hovered = enabled && _hovered;
    final pressed = enabled && _pressed;

    switch (widget.variant) {
      case DeskLinkButtonVariant.primary:
        if (!enabled) {
          return _DeskLinkButtonStyle(
            background:
                isDark ? DeskLinkTheme.darkElevated : DeskLinkTheme.lightSubtle,
            border:
                isDark ? DeskLinkTheme.darkHairline : DeskLinkTheme.lightBorder,
            foreground: DeskLinkTheme.textMuted(context),
          );
        }
        final base = DeskLinkTheme.actionBlue(context);
        final bg = pressed
            ? Color.lerp(base, Colors.black, 0.14)!
            : (hovered
                ? (isDark
                    ? Color.lerp(base, Colors.white, 0.10)!
                    : Color.lerp(base, Colors.black, 0.08)!)
                : base);
        return _DeskLinkButtonStyle(
          background: bg,
          border: bg,
          foreground: Colors.white,
        );

      case DeskLinkButtonVariant.secondary:
        if (!enabled) {
          return _DeskLinkButtonStyle(
            background:
                isDark ? DeskLinkTheme.darkCard : DeskLinkTheme.lightSubtle,
            border:
                isDark ? DeskLinkTheme.darkHairline : DeskLinkTheme.lightBorder,
            foreground: DeskLinkTheme.textMuted(context).withOpacity(0.70),
          );
        }
        final base =
            isDark ? DeskLinkTheme.darkElevated : DeskLinkTheme.lightCard;
        final bg = pressed
            ? (isDark ? const Color(0xFF1F2228) : const Color(0xFFE6E8EE))
            : (hovered
                ? (isDark
                    ? const Color(0xFF2B2F37)
                    : DeskLinkTheme.lightSubtle)
                : base);
        return _DeskLinkButtonStyle(
          background: bg,
          border: DeskLinkTheme.borderColor(context),
          foreground: DeskLinkTheme.textPrimary(context),
        );

      case DeskLinkButtonVariant.ghost:
        if (!enabled) {
          return _DeskLinkButtonStyle(
            background: Colors.transparent,
            border: Colors.transparent,
            foreground: DeskLinkTheme.textMuted(context).withOpacity(0.55),
          );
        }
        final bg = pressed
            ? (isDark
                ? Colors.white.withOpacity(0.09)
                : DeskLinkTheme.lightTextPrimary.withOpacity(0.08))
            : (hovered
                ? DeskLinkTheme.glassHoverFill(context)
                : Colors.transparent);
        return _DeskLinkButtonStyle(
          background: bg,
          border: Colors.transparent,
          foreground: hovered
              ? DeskLinkTheme.textPrimary(context)
              : DeskLinkTheme.textSecondary(context),
        );

      case DeskLinkButtonVariant.danger:
        if (!enabled) {
          return _DeskLinkButtonStyle(
            background:
                isDark ? DeskLinkTheme.darkElevated : DeskLinkTheme.lightSubtle,
            border:
                isDark ? DeskLinkTheme.darkHairline : DeskLinkTheme.lightBorder,
            foreground: DeskLinkTheme.textMuted(context),
          );
        }
        const base = DeskLinkTheme.dangerColor;
        final bg = pressed
            ? const Color(0xFFB91C1C)
            : (hovered ? const Color(0xFFDC2626) : base);
        return _DeskLinkButtonStyle(
          background: bg,
          border: bg,
          foreground: Colors.white,
        );
    }
  }
}

class _DeskLinkButtonStyle {
  final Color background;
  final Color border;
  final Color foreground;

  const _DeskLinkButtonStyle({
    required this.background,
    required this.border,
    required this.foreground,
  });
}

/// Design System 2.0 neutral input decoration helper (`10px` radius, neutral
/// fill, subtle border, `1.5px` primary focus border).
class DeskLinkInputDecoration {
  DeskLinkInputDecoration._();

  static InputDecoration of(
    BuildContext context, {
    String? hintText,
    String? labelText,
    String? helperText,
    String? errorText,
    Widget? prefixIcon,
    Widget? suffixIcon,
    Widget? prefix,
    Widget? suffix,
    EdgeInsetsGeometry? contentPadding,
    bool isDense = true,
    Color? fillColor,
    double borderRadius = DeskLinkRadii.control,
    bool enabled = true,
    String? counterText,
  }) {
    return fromBrightness(
      isDark: DeskLinkTheme.isDark(context),
      hintText: hintText,
      labelText: labelText,
      helperText: helperText,
      errorText: errorText,
      prefixIcon: prefixIcon,
      suffixIcon: suffixIcon,
      prefix: prefix,
      suffix: suffix,
      contentPadding: contentPadding,
      isDense: isDense,
      fillColor: fillColor,
      borderRadius: borderRadius,
      enabled: enabled,
      counterText: counterText,
    );
  }

  static InputDecoration fromBrightness({
    required bool isDark,
    String? hintText,
    String? labelText,
    String? helperText,
    String? errorText,
    Widget? prefixIcon,
    Widget? suffixIcon,
    Widget? prefix,
    Widget? suffix,
    EdgeInsetsGeometry? contentPadding,
    bool isDense = true,
    Color? fillColor,
    double borderRadius = DeskLinkRadii.control,
    bool enabled = true,
    String? counterText,
  }) {
    final border =
        isDark ? DeskLinkTheme.darkBorder : DeskLinkTheme.lightBorder;
    final hairline =
        isDark ? DeskLinkTheme.darkHairline : DeskLinkTheme.lightBorder;
    final accent =
        isDark ? DeskLinkTheme.darkAccent : DeskLinkTheme.lightAccent;
    final mutedText =
        isDark ? DeskLinkTheme.darkTextMuted : DeskLinkTheme.lightTextMuted;
    final secondaryText = isDark
        ? DeskLinkTheme.darkTextSecondary
        : DeskLinkTheme.lightTextSecondary;
    final resolvedFill = fillColor ??
        (isDark ? DeskLinkTheme.darkElevated : DeskLinkTheme.lightSubtle);

    final radius = BorderRadius.circular(borderRadius);
    final normalBorder = OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: border, width: 1.0),
    );

    return InputDecoration(
      enabled: enabled,
      filled: true,
      fillColor: resolvedFill,
      isDense: isDense,
      hintText: hintText,
      labelText: labelText,
      helperText: helperText,
      errorText: errorText,
      counterText: counterText,
      prefixIcon: prefixIcon,
      suffixIcon: suffixIcon,
      prefix: prefix,
      suffix: suffix,
      hintStyle: TextStyle(
        fontSize: DeskLinkTypeScale.sizeBody,
        color: mutedText,
        fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
      ),
      labelStyle: TextStyle(
        fontSize: DeskLinkTypeScale.sizeCaption,
        color: secondaryText,
        fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
      ),
      errorStyle: const TextStyle(
        fontSize: DeskLinkTypeScale.sizeCaption,
        color: DeskLinkTheme.dangerColor,
        fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
      ),
      contentPadding: contentPadding ??
          const EdgeInsets.symmetric(
            horizontal: DeskLinkSpacing.md,
            vertical: 10.0,
          ),
      border: normalBorder,
      enabledBorder: normalBorder,
      disabledBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: hairline, width: 1.0),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: accent, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: const BorderSide(
          color: DeskLinkTheme.dangerColor,
          width: 1.0,
        ),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: const BorderSide(
          color: DeskLinkTheme.dangerColor,
          width: 1.5,
        ),
      ),
    );
  }
}

/// Neutral matte dialog card with 16px corners, 24px padding, clear
/// title/body/actions hierarchy, and Esc/Enter keyboard support.
class DeskLinkDialog extends StatelessWidget {
  final String? title;
  final Widget? titleWidget;
  final IconData? icon;
  final Color? iconColor;
  final Widget content;
  final List<Widget> actions;
  final double maxWidth;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final VoidCallback? onSubmit;
  final VoidCallback? onCancel;

  const DeskLinkDialog({
    super.key,
    this.title,
    this.titleWidget,
    this.icon,
    this.iconColor,
    required this.content,
    this.actions = const <Widget>[],
    this.maxWidth = 420.0,
    this.padding = const EdgeInsets.all(DeskLinkSpacing.xxl),
    this.borderRadius = DeskLinkRadii.dialog,
    this.onSubmit,
    this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final accent = iconColor ?? DeskLinkTheme.actionBlue(context);
    final bindings = <ShortcutActivator, VoidCallback>{
      if (onCancel != null)
        const SingleActivator(LogicalKeyboardKey.escape): onCancel!,
      if (onSubmit != null) ...<ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.enter): onSubmit!,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): onSubmit!,
      },
    };

    Widget card = Material(
      type: MaterialType.transparency,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: DeskLinkSpacing.xxl,
            vertical: DeskLinkSpacing.xl,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: DeskLinkTheme.elevatedColor(context),
                borderRadius: BorderRadius.circular(borderRadius),
                border: Border.all(
                  color: DeskLinkTheme.borderColor(context),
                  width: 1.0,
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: Colors.black.withOpacity(isDark ? 0.36 : 0.10),
                    blurRadius: isDark ? 26 : 20,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Padding(
                padding: padding,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (titleWidget != null)
                        Padding(
                          padding: const EdgeInsets.only(
                            bottom: DeskLinkSpacing.md,
                          ),
                          child: titleWidget!,
                        )
                      else if (title != null && title!.trim().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(
                            bottom: DeskLinkSpacing.md,
                          ),
                          child: Row(
                            children: [
                              if (icon != null) ...[
                                Container(
                                  width: 32,
                                  height: 32,
                                  decoration: BoxDecoration(
                                    color: accent.withOpacity(
                                      isDark ? 0.16 : 0.10,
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
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: DeskLinkSpacing.sm,
                          runSpacing: DeskLinkSpacing.sm,
                          children: actions,
                        ),
                      ],
                    ],
                  ),
                ),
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

class _DeskLinkDialogRoute<T> extends PopupRoute<T> {
  final WidgetBuilder builder;
  final bool _barrierDismissible;
  final Color? _barrierColor;
  final String? _barrierLabel;

  _DeskLinkDialogRoute({
    required this.builder,
    bool barrierDismissible = true,
    Color? barrierColor,
    String? barrierLabel,
    super.settings,
  })  : _barrierDismissible = barrierDismissible,
        _barrierColor = barrierColor,
        _barrierLabel = barrierLabel;

  @override
  bool get barrierDismissible => _barrierDismissible;

  @override
  Color? get barrierColor => _barrierColor;

  @override
  String? get barrierLabel => _barrierLabel;

  @override
  Duration get transitionDuration => DeskLinkMotion.dialogEnter;

  @override
  Duration get reverseTransitionDuration => DeskLinkMotion.dialogExit;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return SafeArea(child: Builder(builder: builder));
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return DeskLinkDialogTransition(
      animation: animation,
      child: child,
    );
  }
}

/// Presents a Design System 2.0 modal dialog using [DeskLinkDialogTransition]
/// (180ms enter, 130ms exit).
Future<T?> showDeskLinkDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
}) {
  final isDark = DeskLinkTheme.isDark(context);
  final barrierLabel =
      Localizations.of<MaterialLocalizations>(context, MaterialLocalizations)
              ?.modalBarrierDismissLabel ??
          'Dismiss';
  return Navigator.of(context, rootNavigator: useRootNavigator).push<T>(
    _DeskLinkDialogRoute<T>(
      builder: builder,
      barrierDismissible: barrierDismissible,
      barrierColor: isDark
          ? Colors.black.withOpacity(0.54)
          : Colors.black.withOpacity(0.28),
      barrierLabel: barrierLabel,
      settings: routeSettings,
    ),
  );
}

/// Presents a Design System 2.0 confirmation dialog with secondary neutral
/// cancel and primary blue (or danger red) confirm actions.
Future<bool> showDeskLinkActionConfirmDialog({
  required BuildContext context,
  required String title,
  required String message,
  required String confirmLabel,
  String cancelLabel = '取消',
  bool destructive = false,
  IconData? icon,
  bool barrierDismissible = true,
}) async {
  final result = await showDeskLinkDialog<bool>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (ctx) {
      final accent = destructive
          ? DeskLinkTheme.dangerAccent(ctx)
          : DeskLinkTheme.actionBlue(ctx);
      return DeskLinkDialog(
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
          DeskLinkButton(
            variant: DeskLinkButtonVariant.secondary,
            height: 36,
            onPressed: () => Navigator.of(ctx).pop(false),
            label: cancelLabel,
          ),
          DeskLinkButton(
            variant: destructive
                ? DeskLinkButtonVariant.danger
                : DeskLinkButtonVariant.primary,
            height: 36,
            onPressed: () => Navigator.of(ctx).pop(true),
            label: confirmLabel,
          ),
        ],
      );
    },
  );
  return result == true;
}

/// Matte bottom sheet container with 20px top radius, 36x4 drag handle, and
/// [SafeArea] bottom spacing.
class DeskLinkBottomSheet extends StatelessWidget {
  final String? title;
  final Widget? titleWidget;
  final Widget? trailing;
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final bool showDragHandle;
  final double topRadius;
  final double? maxHeight;

  const DeskLinkBottomSheet({
    super.key,
    this.title,
    this.titleWidget,
    this.trailing,
    required this.child,
    this.padding,
    this.showDragHandle = true,
    this.topRadius = DeskLinkRadii.sheetTop,
    this.maxHeight,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final radius = BorderRadius.vertical(top: Radius.circular(topRadius));
    final hasHeader =
        titleWidget != null || (title != null && title!.trim().isNotEmpty);

    Widget body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showDragHandle)
          Center(
            child: Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.only(top: 10, bottom: 8),
              decoration: BoxDecoration(
                color:
                    isDark ? const Color(0xFF4B5563) : const Color(0xFFD1D5DB),
                borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
              ),
            ),
          ),
        if (hasHeader) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DeskLinkSpacing.lg,
              DeskLinkSpacing.xs,
              DeskLinkSpacing.lg,
              DeskLinkSpacing.md,
            ),
            child: Row(
              children: [
                Expanded(
                  child: titleWidget ??
                      Text(
                        title!,
                        style: DeskLinkTypeScale.headline(context),
                      ),
                ),
                if (trailing != null) trailing!,
              ],
            ),
          ),
          Divider(
            height: 1,
            thickness: 1,
            color: DeskLinkTheme.hairlineColor(context),
          ),
        ],
        Flexible(
          child: Padding(
            padding: padding ?? const EdgeInsets.only(bottom: DeskLinkSpacing.sm),
            child: child,
          ),
        ),
      ],
    );

    if (maxHeight != null) {
      body = ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight!),
        child: body,
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: DeskLinkTheme.elevatedColor(context),
        borderRadius: radius,
        border: Border(
          top: BorderSide(color: DeskLinkTheme.borderColor(context), width: 1),
          left: BorderSide(color: DeskLinkTheme.borderColor(context), width: 1),
          right:
              BorderSide(color: DeskLinkTheme.borderColor(context), width: 1),
        ),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Material(
          type: MaterialType.transparency,
          child: SafeArea(
            top: false,
            child: body,
          ),
        ),
      ),
    );
  }
}

/// Presents a [DeskLinkBottomSheet] via Flutter's modal sheet route.
Future<T?> showDeskLinkBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = true,
  bool useSafeArea = true,
  bool isDismissible = true,
  bool enableDrag = true,
  bool useRootNavigator = false,
}) {
  final isDark = DeskLinkTheme.isDark(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    useRootNavigator: useRootNavigator,
    backgroundColor: Colors.transparent,
    elevation: 0,
    barrierColor: isDark
        ? Colors.black.withOpacity(0.54)
        : Colors.black.withOpacity(0.28),
    builder: builder,
  );
}

/// 52dp action row for use inside [DeskLinkBottomSheet].
class DeskLinkSheetActionTile extends StatelessWidget {
  final IconData? icon;
  final Widget? leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool destructive;
  final bool selected;
  final bool enabled;
  final EdgeInsetsGeometry padding;

  const DeskLinkSheetActionTile({
    super.key,
    this.icon,
    this.leading,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.destructive = false,
    this.selected = false,
    this.enabled = true,
    this.padding = const EdgeInsets.symmetric(
      horizontal: DeskLinkSpacing.lg,
      vertical: DeskLinkSpacing.sm,
    ),
  });

  @override
  Widget build(BuildContext context) {
    final interactive = enabled && onTap != null;
    final Color titleColor;
    if (!enabled) {
      titleColor = DeskLinkTheme.textMuted(context);
    } else if (destructive) {
      titleColor = DeskLinkTheme.dangerAccent(context);
    } else if (selected) {
      titleColor = DeskLinkTheme.actionBlue(context);
    } else {
      titleColor = DeskLinkTheme.textPrimary(context);
    }

    final Color iconColor;
    if (!enabled) {
      iconColor = DeskLinkTheme.textMuted(context);
    } else if (destructive) {
      iconColor = DeskLinkTheme.dangerAccent(context);
    } else if (selected) {
      iconColor = DeskLinkTheme.actionBlue(context);
    } else {
      iconColor = DeskLinkTheme.textSecondary(context);
    }

    final resolvedTrailing = trailing ??
        (selected
            ? Icon(
                Icons.check_rounded,
                size: 18,
                color: DeskLinkTheme.actionBlue(context),
              )
            : null);

    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: interactive ? onTap : null,
        mouseCursor:
            interactive ? SystemMouseCursors.click : SystemMouseCursors.basic,
        hoverColor: DeskLinkTheme.glassHoverFill(context),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52.0),
          child: Padding(
            padding: padding,
            child: Row(
              children: [
                if (leading != null) ...[
                  leading!,
                  const SizedBox(width: DeskLinkSpacing.md),
                ] else if (icon != null) ...[
                  Icon(icon, size: 20, color: iconColor),
                  const SizedBox(width: DeskLinkSpacing.md),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: DeskLinkTypeScale.title(
                          context,
                          color: titleColor,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                      if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          style: DeskLinkTypeScale.caption(context),
                        ),
                      ],
                    ],
                  ),
                ),
                if (resolvedTrailing != null) ...[
                  const SizedBox(width: DeskLinkSpacing.md),
                  resolvedTrailing,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Centered empty-state placeholder with icon badge, title, concise
/// description, and optional CTA button.
class DeskLinkEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? description;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Widget? action;
  final Color? iconColor;
  final EdgeInsetsGeometry padding;

  const DeskLinkEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.description,
    this.actionLabel,
    this.onAction,
    this.action,
    this.iconColor,
    this.padding = const EdgeInsets.symmetric(
      horizontal: DeskLinkSpacing.xxl,
      vertical: DeskLinkSpacing.xxxl,
    ),
  });

  @override
  Widget build(BuildContext context) {
    final resolvedIconColor = iconColor ?? DeskLinkTheme.textSecondary(context);
    final Widget? cta = action ??
        ((actionLabel != null && onAction != null)
            ? DeskLinkButton(
                label: actionLabel,
                onPressed: onAction,
                variant: DeskLinkButtonVariant.primary,
              )
            : null);

    return Padding(
      padding: padding,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: DeskLinkTheme.subtleColor(context),
                  borderRadius: BorderRadius.circular(DeskLinkRadii.card),
                  border: Border.all(
                    color: DeskLinkTheme.hairlineColor(context),
                    width: 1.0,
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 22, color: resolvedIconColor),
              ),
              const SizedBox(height: DeskLinkSpacing.md),
              Text(
                title,
                textAlign: TextAlign.center,
                style: DeskLinkTypeScale.title(context),
              ),
              if (description != null && description!.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  description!,
                  textAlign: TextAlign.center,
                  style: DeskLinkTypeScale.body(
                    context,
                    color: DeskLinkTheme.textMuted(context),
                    height: 1.45,
                  ),
                ),
              ],
              if (cta != null) ...[
                const SizedBox(height: DeskLinkSpacing.lg),
                cta,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Matte error banner/card with danger icon badge, title, concise description,
/// and optional recovery action CTA.
class DeskLinkErrorCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? description;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Widget? action;
  final EdgeInsetsGeometry padding;

  const DeskLinkErrorCard({
    super.key,
    this.icon = Icons.error_outline_rounded,
    required this.title,
    this.description,
    this.actionLabel,
    this.onAction,
    this.action,
    this.padding = const EdgeInsets.all(DeskLinkSpacing.lg),
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final danger = DeskLinkTheme.dangerAccent(context);
    final bg = Color.alphaBlend(
      danger.withOpacity(isDark ? 0.12 : 0.06),
      DeskLinkTheme.cardColor(context),
    );
    final Widget? cta = action ??
        ((actionLabel != null && onAction != null)
            ? DeskLinkButton(
                label: actionLabel,
                onPressed: onAction,
                variant: DeskLinkButtonVariant.secondary,
                height: 34,
              )
            : null);

    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(
          color: danger.withOpacity(isDark ? 0.36 : 0.28),
          width: 1.0,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: danger.withOpacity(isDark ? 0.18 : 0.12),
              borderRadius: BorderRadius.circular(DeskLinkRadii.control),
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 18, color: danger),
          ),
          const SizedBox(width: DeskLinkSpacing.md),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: DeskLinkTypeScale.title(context),
                ),
                if (description != null && description!.trim().isNotEmpty) ...[
                  const SizedBox(height: DeskLinkSpacing.xs),
                  Text(
                    description!,
                    style: DeskLinkTypeScale.body(
                      context,
                      color: DeskLinkTheme.textSecondary(context),
                      height: 1.45,
                    ),
                  ),
                ],
                if (cta != null) ...[
                  const SizedBox(height: DeskLinkSpacing.md),
                  cta,
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
