import 'package:flutter/material.dart';

import 'desklink_build_config.dart';

/// 4px-grid spacing tokens for DeskLink Design System 2.0.
class DeskLinkSpacing {
  DeskLinkSpacing._();

  static const double s2 = 2.0;
  static const double s4 = 4.0;
  static const double s8 = 8.0;
  static const double s12 = 12.0;
  static const double s16 = 16.0;
  static const double s20 = 20.0;
  static const double s24 = 24.0;
  static const double s32 = 32.0;

  static const double xs = s4;
  static const double sm = s8;
  static const double md = s12;
  static const double lg = s16;
  static const double xl = s20;
  static const double xxl = s24;
  static const double xxxl = s32;
}

/// Nested corner radii tokens (`16 / 12 / 10 / 8`, plus `20` sheet top & `999` pill).
class DeskLinkRadii {
  DeskLinkRadii._();

  static const double dialog = 16.0;
  static const double card = 12.0;
  static const double control = 10.0;
  static const double chip = 8.0;
  static const double sheetTop = 20.0;
  static const double pill = 999.0;

  static const double lg = dialog;
  static const double md = card;
  static const double sm = control;
  static const double xs = chip;
}

/// 6-step typography scale (`24 / 18 / 15 / 13.5 / 12 / 11`) with Windows CJK
/// font fallback and optional tabular figure alignment.
class DeskLinkTypeScale {
  DeskLinkTypeScale._();

  static const double sizeDisplay = 24.0;
  static const double sizeHeadline = 18.0;
  static const double sizeTitle = 15.0;
  static const double sizeBody = 13.5;
  static const double sizeCaption = 12.0;
  static const double sizeMicro = 11.0;

  static TextStyle display(
    BuildContext context, {
    Color? color,
    FontWeight fontWeight = FontWeight.w700,
    double height = 1.25,
    double? letterSpacing = -0.4,
    bool tabular = false,
  }) =>
      _build(
        context,
        fontSize: sizeDisplay,
        fontWeight: fontWeight,
        color: color,
        height: height,
        letterSpacing: letterSpacing,
        tabular: tabular,
      );

  static TextStyle headline(
    BuildContext context, {
    Color? color,
    FontWeight fontWeight = FontWeight.w700,
    double height = 1.30,
    double? letterSpacing = -0.25,
    bool tabular = false,
  }) =>
      _build(
        context,
        fontSize: sizeHeadline,
        fontWeight: fontWeight,
        color: color,
        height: height,
        letterSpacing: letterSpacing,
        tabular: tabular,
      );

  static TextStyle title(
    BuildContext context, {
    Color? color,
    FontWeight fontWeight = FontWeight.w600,
    double height = 1.35,
    double? letterSpacing = -0.1,
    bool tabular = false,
  }) =>
      _build(
        context,
        fontSize: sizeTitle,
        fontWeight: fontWeight,
        color: color,
        height: height,
        letterSpacing: letterSpacing,
        tabular: tabular,
      );

  static TextStyle body(
    BuildContext context, {
    Color? color,
    FontWeight fontWeight = FontWeight.w400,
    double height = 1.45,
    double? letterSpacing,
    bool tabular = false,
  }) =>
      _build(
        context,
        fontSize: sizeBody,
        fontWeight: fontWeight,
        color: color,
        height: height,
        letterSpacing: letterSpacing,
        tabular: tabular,
      );

  static TextStyle caption(
    BuildContext context, {
    Color? color,
    FontWeight fontWeight = FontWeight.w500,
    double height = 1.40,
    double? letterSpacing,
    bool tabular = false,
  }) =>
      _build(
        context,
        fontSize: sizeCaption,
        fontWeight: fontWeight,
        color: color ?? DeskLinkTheme.textMuted(context),
        height: height,
        letterSpacing: letterSpacing,
        tabular: tabular,
      );

  static TextStyle micro(
    BuildContext context, {
    Color? color,
    FontWeight fontWeight = FontWeight.w600,
    double height = 1.25,
    double? letterSpacing,
    bool tabular = false,
  }) =>
      _build(
        context,
        fontSize: sizeMicro,
        fontWeight: fontWeight,
        color: color ?? DeskLinkTheme.textMuted(context),
        height: height,
        letterSpacing: letterSpacing,
        tabular: tabular,
      );

  static TextStyle _build(
    BuildContext context, {
    required double fontSize,
    required FontWeight fontWeight,
    Color? color,
    double? height,
    double? letterSpacing,
    bool tabular = false,
  }) {
    return TextStyle(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color ?? DeskLinkTheme.textPrimary(context),
      height: height,
      letterSpacing: letterSpacing,
      fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
      fontFeatures:
          tabular ? const <FontFeature>[FontFeature.tabularFigures()] : null,
    );
  }
}

/// Shared dark/light-aware design tokens for DeskLink UI widgets (Design System 2.0).
class DeskLinkTheme {
  DeskLinkTheme._();

  // Windows-first CJK & UI font fallback chain.
  static const List<String> fontFamilyFallback = <String>[
    'Microsoft YaHei UI',
    'Segoe UI',
    'PingFang SC',
  ];

  // Neutral-graphite dark mode tokens.
  static const Color darkCanvas = Color(0xFF141518);
  static const Color darkCard = Color(0xFF1C1E22);
  static const Color darkElevated = Color(0xFF24272D);
  static const Color darkSidebar = Color(0xFF181A1E);
  static const Color darkSelected = Color(0xFF262A33);
  static const Color darkBorder = Color(0xFF2E323A);
  static const Color darkHairline = Color(0xFF252830);
  static const Color darkAccent = Color(0xFF3B82F6);
  static const Color darkTextPrimary = Color(0xFFF3F4F6);
  static const Color darkTextSecondary = Color(0xFFD1D5DB);
  static const Color darkTextMuted = Color(0xFF9CA3AF);

  // Crisp light mode tokens.
  static const Color lightCanvas = Color(0xFFF5F6F8);
  static const Color lightCard = Color(0xFFFFFFFF);
  static const Color lightSubtle = Color(0xFFF1F3F6);
  static const Color lightBorder = Color(0xFFE6E8EE);
  static const Color lightAccent = Color(0xFF2563EB);
  static const Color lightTextPrimary = Color(0xFF111827);
  static const Color lightTextSecondary = Color(0xFF374151);
  static const Color lightTextMuted = Color(0xFF6B7280);

  // Remote immersion matte tokens (Android remote rail / drawer / virtual keyboard).
  static const Color remoteRailBg = Color(0xFF000000);
  static const Color remoteDrawerBg = Color(0xF025272C);
  static const Color remoteCardBg = Color(0xFF54565D);
  static const Color remoteTrackBg = Color(0xFF383A40);
  static const Color remoteKeyboardBg = Color(0xFF1A1C20);
  static const Color remoteKeycapBg = Color(0xFF34373F);
  static const Color remoteFnKeyBg = Color(0xFF272930);

  // Semantic tokens.
  static const Color onlineColor = Color(0xFF22C55E);
  static const Color warningColor = Color(0xFFF59E0B);
  static const Color warnColorLight = Color(0xFFB45309);
  static const Color warnColorDark = Color(0xFFFBBF24);
  static const Color warnColor = warnColorLight;
  static const Color dangerColor = Color(0xFFEF4444);
  static const Color offlineColor = Color(0xFF9CA3AF);

  // Legacy-compatible brand & UU static constants preserved for existing callers.
  static const Color brandCyan = Color(0xFF00B8D9);
  static const Color brandBlue = Color(0xFF0071FF);
  static const Color primaryActionBlue = Color(0xFF007AFF);
  static const Color primaryActionBlueDark = Color(0xFF0A84FF);
  static const Color appleGreen = Color(0xFF34C759);
  static const Color appleGreenDark = Color(0xFF30D158);
  static const Color appleOrange = Color(0xFFFF9F0A);
  static const Color appleRed = Color(0xFFFF3B30);
  static const Color appleRedDark = Color(0xFFFF453A);
  static const Color appleTeal = Color(0xFF5AC8FA);
  static const Color readyColor = onlineColor;

  static const Color uuShellBg = Color(0xFFF4F6FA);
  static const Color uuSurfaceWhite = lightCard;
  static const Color uuPrimaryBlue = lightAccent;
  static const Color uuSidebarSelectedBg = Color(0xFFE5EBF4);
  static const Color uuBorder = lightBorder;
  static const Color uuChromeBarBg = Color(0xFFE3E7EE);
  static const Color uuOnlineBlack = lightTextPrimary;
  static const Color uuOnlineGreen = onlineColor;
  static const Color uuBannerBlueBg = Color(0xFFE6F2FF);

  static const double compactRadius = DeskLinkRadii.control;
  static const double pillRadius = DeskLinkRadii.chip;
  static const EdgeInsets cardPadding = EdgeInsets.all(DeskLinkSpacing.md);

  static bool isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  static Color canvasColor(BuildContext context) =>
      isDark(context) ? darkCanvas : lightCanvas;

  static Color elevatedColor(BuildContext context) =>
      isDark(context) ? darkElevated : lightCard;

  static Color subtleColor(BuildContext context) =>
      isDark(context) ? darkElevated : lightSubtle;

  static Color hairlineColor(BuildContext context) =>
      isDark(context) ? darkHairline : lightBorder;

  static Color selectedColor(BuildContext context) =>
      isDark(context) ? darkSelected : uuSidebarSelectedBg;

  static Color uuShellBgFor(BuildContext context) =>
      isDark(context) ? darkCanvas : lightCanvas;

  static Color uuSurfaceWhiteFor(BuildContext context) =>
      isDark(context) ? darkSidebar : lightCard;

  static Color uuCardWhiteFor(BuildContext context) =>
      isDark(context) ? darkCard : lightCard;

  static Color uuSidebarSelectedBgFor(BuildContext context) =>
      isDark(context) ? darkSelected : uuSidebarSelectedBg;

  static Color uuSidebarHoverBgFor(BuildContext context) =>
      isDark(context) ? Colors.white.withOpacity(0.05) : lightSubtle;

  static Color uuBorderFor(BuildContext context) =>
      isDark(context) ? darkBorder : lightBorder;

  static Color uuPaneBorderFor(BuildContext context) =>
      isDark(context) ? darkHairline : lightBorder;

  static Color uuBannerBlueBgFor(BuildContext context) => isDark(context)
      ? Color.alphaBlend(darkAccent.withOpacity(0.14), darkCard)
      : uuBannerBlueBg;

  static Color uuTextPrimaryFor(BuildContext context) =>
      isDark(context) ? darkTextPrimary : lightTextPrimary;

  static Color uuTextSecondaryFor(BuildContext context) =>
      isDark(context) ? darkTextSecondary : lightTextSecondary;

  static Color uuTextMutedFor(BuildContext context) =>
      isDark(context) ? darkTextMuted : lightTextMuted;

  static Color actionBlue(BuildContext context) =>
      isDark(context) ? darkAccent : lightAccent;

  static Color successAccent(BuildContext context) => onlineColor;

  static Color warnAccent(BuildContext context) =>
      isDark(context) ? warnColorDark : warnColorLight;

  static Color dangerAccent(BuildContext context) => dangerColor;

  static Color canvasTop(BuildContext context) =>
      isDark(context) ? darkCanvas : lightCanvas;

  static Color canvasMid(BuildContext context) =>
      isDark(context) ? darkCanvas : lightCanvas;

  static Color canvasBottom(BuildContext context) =>
      isDark(context) ? darkCanvas : lightCanvas;

  static Color glassFill(BuildContext context) =>
      isDark(context) ? darkCard : lightCard;

  static Color glassElevatedFill(BuildContext context) =>
      isDark(context) ? darkElevated : lightCard;

  static Color glassSidebarFill(BuildContext context) =>
      isDark(context) ? darkSidebar : lightSubtle;

  static Color glassSubtleFill(BuildContext context) =>
      isDark(context) ? darkElevated : lightSubtle;

  static Color glassRimBorder(BuildContext context) =>
      isDark(context) ? darkBorder : lightBorder;

  static Color glassHairlineBorder(BuildContext context) =>
      isDark(context) ? darkHairline : lightBorder;

  static Color glassSpecularTop(BuildContext context) => Colors.transparent;

  static Color glassShadow(BuildContext context) => isDark(context)
      ? Colors.black.withOpacity(0.32)
      : Colors.black.withOpacity(0.06);

  static Color glassHoverFill(BuildContext context) => isDark(context)
      ? Colors.white.withOpacity(0.05)
      : lightTextPrimary.withOpacity(0.04);

  static Color glassSelectedFill(BuildContext context) => isDark(context)
      ? darkSelected
      : lightAccent.withOpacity(0.10);

  static Color glassSelectedBorder(BuildContext context) => isDark(context)
      ? darkAccent.withOpacity(0.45)
      : lightAccent.withOpacity(0.28);

  static Color segmentedTrackBg(BuildContext context) =>
      isDark(context) ? darkSidebar : lightSubtle;

  static Color segmentedThumbBg(BuildContext context) =>
      isDark(context) ? darkElevated : lightCard;

  static Color surfaceColor(BuildContext context) =>
      isDark(context) ? darkCanvas : lightCanvas;

  static Color cardColor(BuildContext context) =>
      isDark(context) ? darkCard : lightCard;

  static Color borderColor(BuildContext context) =>
      isDark(context) ? darkBorder : lightBorder;

  static Color textPrimary(BuildContext context) =>
      isDark(context) ? darkTextPrimary : lightTextPrimary;

  static Color textSecondary(BuildContext context) =>
      isDark(context) ? darkTextSecondary : lightTextSecondary;

  static Color textMuted(BuildContext context) =>
      isDark(context) ? darkTextMuted : lightTextMuted;

  static Color accentSoftBg(BuildContext context) =>
      actionBlue(context).withOpacity(isDark(context) ? 0.16 : 0.10);

  static Color readyBg(BuildContext context) =>
      onlineColor.withOpacity(isDark(context) ? 0.16 : 0.10);

  static Color warnBg(BuildContext context) =>
      warningColor.withOpacity(isDark(context) ? 0.18 : 0.12);

  static Color dangerBg(BuildContext context) =>
      dangerColor.withOpacity(isDark(context) ? 0.16 : 0.10);

  static Color railBg(BuildContext context) =>
      isDark(context) ? darkSidebar : lightSubtle;

  static Color sidebarBg(BuildContext context) =>
      isDark(context) ? darkSidebar : lightSubtle;

  static Color windowBg(BuildContext context) =>
      isDark(context) ? darkCanvas : lightCanvas;

  static Color selectedRowBg(BuildContext context) =>
      isDark(context) ? darkSelected : const Color(0xFFEFF6FF);

  static Color activeBannerBg(BuildContext context) =>
      isDark(context) ? darkSelected : const Color(0xFFEFF6FF);

  static Color activeBannerBorder(BuildContext context) =>
      isDark(context) ? darkBorder : const Color(0xFFBFDBFE);

  static Color stagePlaceholderBg(BuildContext context) =>
      isDark(context) ? darkCard : const Color(0xFF181A1E);

  /// Applies Windows/CJK font fallback to a single [TextStyle].
  static TextStyle withFontFallback(TextStyle style) {
    final existing = style.fontFamilyFallback;
    if (existing != null && existing.isNotEmpty) return style;
    return style.copyWith(fontFamilyFallback: fontFamilyFallback);
  }

  /// Applies [fontFamilyFallback] across every slot of a [TextTheme].
  static TextTheme applyTextThemeFallback(TextTheme base,
      {Color? primaryColor, Color? secondaryColor, Color? mutedColor}) {
    TextStyle? mergeSlot(TextStyle? slot, {Color? defaultColor}) {
      if (slot == null) {
        return TextStyle(
          color: defaultColor,
          fontFamilyFallback: fontFamilyFallback,
        );
      }
      final existingFallback = slot.fontFamilyFallback;
      return slot.copyWith(
        color: slot.color ?? defaultColor,
        fontFamilyFallback: (existingFallback != null &&
                existingFallback.isNotEmpty)
            ? existingFallback
            : fontFamilyFallback,
      );
    }

    return base.copyWith(
      displayLarge: mergeSlot(base.displayLarge, defaultColor: primaryColor),
      displayMedium: mergeSlot(base.displayMedium, defaultColor: primaryColor),
      displaySmall: mergeSlot(base.displaySmall, defaultColor: primaryColor),
      headlineLarge: mergeSlot(base.headlineLarge, defaultColor: primaryColor),
      headlineMedium:
          mergeSlot(base.headlineMedium, defaultColor: primaryColor),
      headlineSmall: mergeSlot(base.headlineSmall, defaultColor: primaryColor),
      titleLarge: mergeSlot(base.titleLarge, defaultColor: primaryColor),
      titleMedium: mergeSlot(base.titleMedium, defaultColor: primaryColor),
      titleSmall: mergeSlot(base.titleSmall, defaultColor: secondaryColor),
      bodyLarge: mergeSlot(base.bodyLarge, defaultColor: primaryColor),
      bodyMedium: mergeSlot(base.bodyMedium, defaultColor: secondaryColor),
      bodySmall: mergeSlot(base.bodySmall, defaultColor: mutedColor),
      labelLarge: mergeSlot(base.labelLarge, defaultColor: primaryColor),
      labelMedium: mergeSlot(base.labelMedium, defaultColor: secondaryColor),
      labelSmall: mergeSlot(base.labelSmall, defaultColor: mutedColor),
    );
  }

  /// Tabular-figure [TextStyle] for latency, FPS, bitrate, device IDs, and timers.
  static TextStyle tabularTextStyle(
    BuildContext context, {
    double fontSize = DeskLinkTypeScale.sizeBody,
    FontWeight fontWeight = FontWeight.w500,
    Color? color,
    double? height,
    double? letterSpacing,
    String? fontFamily,
    List<String>? fontFamilyFallback,
  }) {
    return TextStyle(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color ?? textPrimary(context),
      height: height,
      letterSpacing: letterSpacing,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback ?? DeskLinkTheme.fontFamilyFallback,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
  }

  /// Adds [FontFeature.tabularFigures] and fallback fonts to an existing [TextStyle].
  static TextStyle tabular(TextStyle base) {
    final features = base.fontFeatures;
    final hasTabular =
        features != null && features.contains(FontFeature.tabularFigures());
    return withFontFallback(
      hasTabular
          ? base
          : base.copyWith(
              fontFeatures: <FontFeature>[
                ...?features,
                const FontFeature.tabularFigures(),
              ],
            ),
    );
  }

  /// Applies Design System 2.0 surfaces, typography fallbacks, and component
  /// themes onto [base] while preserving [base.useMaterial3] and extensions.
  static ThemeData applyThemeDefaults(ThemeData base) {
    final isDark = base.brightness == Brightness.dark;
    final canvas = isDark ? darkCanvas : lightCanvas;
    final card = isDark ? darkCard : lightCard;
    final elevated = isDark ? darkElevated : lightCard;
    final subtle = isDark ? darkElevated : lightSubtle;
    final border = isDark ? darkBorder : lightBorder;
    final hairline = isDark ? darkHairline : lightBorder;
    final accent = isDark ? darkAccent : lightAccent;
    final primaryText = isDark ? darkTextPrimary : lightTextPrimary;
    final secondaryText = isDark ? darkTextSecondary : lightTextSecondary;
    final mutedText = isDark ? darkTextMuted : lightTextMuted;
    final disabledBg = isDark ? darkElevated : lightSubtle;

    final controlShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(DeskLinkRadii.control),
    );

    final textTheme = applyTextThemeFallback(
      base.textTheme,
      primaryColor: primaryText,
      secondaryColor: secondaryText,
      mutedColor: mutedText,
    );

    final inputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(DeskLinkRadii.control),
      borderSide: BorderSide(color: border, width: 1.0),
    );

    return base.copyWith(
      scaffoldBackgroundColor: canvas,
      cardColor: card,
      dialogBackgroundColor: elevated,
      dividerColor: hairline,
      hintColor: mutedText,
      hoverColor: isDark
          ? Colors.white.withOpacity(0.05)
          : lightTextPrimary.withOpacity(0.04),
      colorScheme: base.colorScheme.copyWith(
        brightness: base.brightness,
        primary: accent,
        onPrimary: Colors.white,
        secondary: accent,
        onSecondary: Colors.white,
        surface: card,
        onSurface: primaryText,
        error: dangerColor,
        onError: Colors.white,
      ),
      textTheme: textTheme,
      primaryTextTheme: applyTextThemeFallback(base.primaryTextTheme),
      dialogTheme: base.dialogTheme.copyWith(
        backgroundColor: elevated,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DeskLinkRadii.dialog),
          side: BorderSide(color: border, width: 1.0),
        ),
        titleTextStyle: TextStyle(
          fontSize: DeskLinkTypeScale.sizeHeadline,
          fontWeight: FontWeight.w700,
          color: primaryText,
          fontFamilyFallback: fontFamilyFallback,
        ),
        contentTextStyle: TextStyle(
          fontSize: DeskLinkTypeScale.sizeBody,
          height: 1.48,
          color: secondaryText,
          fontFamilyFallback: fontFamilyFallback,
        ),
      ),
      bottomSheetTheme: base.bottomSheetTheme.copyWith(
        backgroundColor: elevated,
        modalBackgroundColor: elevated,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(DeskLinkRadii.sheetTop),
          ),
        ),
        dragHandleColor:
            isDark ? const Color(0xFF4B5563) : const Color(0xFFD1D5DB),
        dragHandleSize: const Size(36, 4),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: subtle,
        isDense: true,
        hintStyle: TextStyle(
          fontSize: DeskLinkTypeScale.sizeBody,
          color: mutedText,
          fontFamilyFallback: fontFamilyFallback,
        ),
        labelStyle: TextStyle(
          fontSize: DeskLinkTypeScale.sizeCaption,
          color: secondaryText,
          fontFamilyFallback: fontFamilyFallback,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: DeskLinkSpacing.md,
          vertical: 10.0,
        ),
        border: inputBorder,
        enabledBorder: inputBorder,
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DeskLinkRadii.control),
          borderSide: BorderSide(color: hairline, width: 1.0),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DeskLinkRadii.control),
          borderSide: BorderSide(color: accent, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DeskLinkRadii.control),
          borderSide: const BorderSide(color: dangerColor, width: 1.0),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DeskLinkRadii.control),
          borderSide: const BorderSide(color: dangerColor, width: 1.5),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: Colors.white,
          disabledBackgroundColor: disabledBg,
          disabledForegroundColor: mutedText,
          elevation: 0,
          shadowColor: Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: controlShape,
          textStyle: const TextStyle(
            fontSize: DeskLinkTypeScale.sizeBody,
            fontWeight: FontWeight.w600,
            fontFamilyFallback: fontFamilyFallback,
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: Colors.white,
          disabledBackgroundColor: disabledBg,
          disabledForegroundColor: mutedText,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: controlShape,
          textStyle: const TextStyle(
            fontSize: DeskLinkTypeScale.sizeBody,
            fontWeight: FontWeight.w600,
            fontFamilyFallback: fontFamilyFallback,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          backgroundColor: card,
          foregroundColor: primaryText,
          disabledForegroundColor: mutedText,
          side: BorderSide(color: border, width: 1.0),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: controlShape,
          textStyle: const TextStyle(
            fontSize: DeskLinkTypeScale.sizeBody,
            fontWeight: FontWeight.w600,
            fontFamilyFallback: fontFamilyFallback,
          ),
        ),
      ),
      switchTheme: SwitchThemeData(
        splashRadius: base.switchTheme.splashRadius,
        thumbColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.disabled)) {
            return isDark ? const Color(0xFF6B7280) : const Color(0xFF9CA3AF);
          }
          if (states.contains(WidgetState.selected)) {
            return Colors.white;
          }
          return isDark ? darkTextSecondary : Colors.white;
        }),
        trackColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.disabled)) {
            return isDark ? darkHairline : const Color(0xFFE5E7EB);
          }
          if (states.contains(WidgetState.selected)) {
            return accent;
          }
          return isDark ? const Color(0xFF343842) : const Color(0xFFD1D5DB);
        }),
        trackOutlineColor: WidgetStateProperty.all<Color?>(Colors.transparent),
      ),
    );
  }

  static Widget statusDot({required bool online, double size = 8.0}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: online ? onlineColor : offlineColor,
      ),
    );
  }

  static TextStyle monoStyle(
    BuildContext context, {
    double fontSize = 14,
    FontWeight fontWeight = FontWeight.w600,
    Color? color,
  }) {
    return TextStyle(
      fontFamily: 'monospace',
      fontFamilyFallback: const ['Consolas', 'Menlo', 'Courier New'],
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color ?? textPrimary(context),
      letterSpacing: 0.4,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
  }

  static TextStyle sectionTitleStyle(BuildContext context) => TextStyle(
        fontSize: DeskLinkTypeScale.sizeBody,
        fontWeight: FontWeight.w700,
        color: textPrimary(context),
        letterSpacing: 0.2,
        fontFamilyFallback: fontFamilyFallback,
      );

  static BoxDecoration cardDecoration(BuildContext context,
      {Color? borderColorOverride, Color? backgroundColorOverride}) {
    return BoxDecoration(
      color: backgroundColorOverride ?? cardColor(context),
      borderRadius: BorderRadius.circular(compactRadius),
      border: Border.all(
        color: borderColorOverride ?? borderColor(context),
        width: 1.0,
      ),
    );
  }

  static Widget statusPill(
    BuildContext context, {
    required String label,
    required Color color,
    IconData? icon,
  }) {
    final bg = color.withOpacity(isDark(context) ? 0.18 : 0.11);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(pillRadius),
        border: Border.all(color: color.withOpacity(0.35), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: color,
              fontFamilyFallback: fontFamilyFallback,
            ),
          ),
        ],
      ),
    );
  }
}

/// Centralized Chinese helper labels for DeskLink UI modules.
class DeskLinkLabels {
  DeskLinkLabels._();

  static const String appDisplayName = DeskLinkBuildConfig.displayName;

  // Android controller-only home labels
  static const String connectComputerTitle = '连接电脑';
  static const String deviceIdHint = '输入设备 ID（如 123 456 789）';
  static const String pasteId = '粘贴 ID';
  static const String connectNow = '连接';
  static const String selfHostedServer = '自建服务器';
  static const String favoritesTitle = '收藏的电脑';
  static const String recentSessionsTitle = '最近连接';
  static const String editAlias = '备注';
  static const String editAliasTitle = '设置电脑备注';
  static const String aliasInputHint = '例如：主力 Windows 开发机';
  static const String emptyFavoritesTip =
      '暂无收藏电脑，可在下方最近连接点击星标添加并设置备注';
  static const String emptyRecentTip = '暂无最近连接记录，输入设备 ID 开始远程编程';
  static const String moreDevicesToggle = '局域网发现与地址簿';
  static const String online = '在线';
  static const String offline = '离线';

  // Windows host status card labels
  static const String hostCardTitle = '本机宿主状态';
  static const String hostDeviceIdLabel = '本机设备 ID';
  static const String copyDeviceId = '复制 ID';
  static const String serviceReady = '允许连接 · 服务就绪';
  static const String serviceConnecting = '正在连接服务器...';
  static const String serviceNotReady = '服务未就绪';
  static const String serviceStopped = '服务已停止';
  static const String unattendedEnabled = '已启用无人值守访问（固定密码）';
  static const String unattendedDisabled = '未启用无人值守访问';
  static const String unattendedPolicyBlocked = '已设固定密码（当前策略未启用直连）';
  static const String configurePassword = '设置固定密码';
  static const String updatePassword = '修改固定密码';
  static const String noActiveControl = '当前无人控制';
  static const String disconnectAll = '主动断开连接';

  // Server config & tester labels
  static const String idServerLabel = 'ID 服务器 (hbbs)';
  static const String relayServerLabel = '中继服务器 (hbbr)';
  static const String apiServerLabel = 'API 服务器';
  static const String keyLabel = 'Key 公钥';
  static const String testConnection = '测试连接';
  static const String testingConnection = '正在测试连通性...';

  // Account & UU-style device list labels
  static const String myDevicesTitle = '我的设备';
  static const String myComputersTitle = '我的电脑';
  static const String connectByIdTitle = '按 ID 连接';
  static const String connectOtherDevice = '连接其他设备';
  static const String settingsTabLabel = '设置';
  static const String loginTitle = '登录 $appDisplayName';
  static const String usernameLabel = '用户名';
  static const String passwordLabel = '密码';
  static const String loginButton = '登录';
  static const String loggingIn = '正在登录...';
  static const String logoutButton = '退出登录';
  static const String refreshDevices = '刷新设备';
  static const String syncFailedRetry = '同步失败 · 重试';
  static const String bindCurrentDevice = '将本机加入我的设备';
  static const String boundCurrentDeviceUnbind = '已加入我的设备 · 解绑';
  static const String unbindButton = '解绑';
  static const String manualConnectAndServerToggle =
      '按 ID 临时连接 / 手动服务器设置';
  static const String manualServerSettings = '手动服务器设置';

  // DeskLink V3 UI labels
  static const String startRemote = '开始远控';
  static const String showRemoteWindow = '显示远控窗口';
  static const String cancelConnect = '取消连接';
  static const String disconnectRemote = '断开远控';
  static const String disconnectIncoming = '断开被控';
  static const String incomingControlTag = '被控中';
  static const String outgoingControlTag = '远控中';
  static const String controlCenter = '控制中心';
  static const String refreshStatus = '刷新状态';
  static const String retryLabel = '重新尝试';
  static const String reloginLabel = '重新登录';

  // V4 Liquid Glass & Tailscale / Telemetry labels
  static const String tailscaleReady = 'Tailscale 直连就绪';
  static const String tailscaleHint = '检测到 Tailscale 组网，将优先尝试直连通道';
  static const String fpsLabel = '帧率上限';
  static const String metricsHudSubtitle = '在右下角精简显示帧率与延迟，不遮挡操作';

  // UU Remote PC Home / Settings labels
  static const String allDevicesTitle = '全部设备';
  static const String remoteAssistTitle = '远程协助';
  static const String startAssistTitle = '开始协助';
  static const String favoriteDevicesTitle = '收藏设备';
  static const String quickLaunchTitle = '快速启动';
  static const String enterDesktop = '进入桌面';
  static const String disconnectAllControl = '断开所有远控';
  static const String establishedConnection = '已建立远程连接';
}
