import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';

import 'desklink_account_client.dart';
import 'desklink_account_store.dart';
import 'desklink_auth_widgets.dart';
import 'desklink_components.dart';
import 'desklink_motion.dart';
import 'desklink_theme.dart';
import 'desklink_wallpaper.dart';

/// Shared UU-aligned surface tokens for Android home, detail, remote assist,
/// and profile views. Static constants preserve light-mode colors for existing
/// callers/tests; `*Of(context)` accessors adapt dynamically to light/dark mode.
class UuAndroidColors {
  UuAndroidColors._();

  static const Color pageBg = Color(0xFFF4F6FA);
  static const Color cardBg = Color(0xFFFFFFFF);
  static const Color primaryBlue = Color(0xFF2563EB);
  static const Color primaryBlueDisabled = Color(0xFFB8D2FB);
  static const Color textPrimary = Color(0xFF111827);
  static const Color textBody = Color(0xFF1F2937);
  static const Color textSecondary = Color(0xFF4B5563);
  static const Color textMuted = Color(0xFF6B7280);
  static const Color textHint = Color(0xFF9CA3AF);
  static const Color border = Color(0xFFE5E7EB);
  static const Color hairline = Color(0xFFF1F5F9);
  static const Color chipBg = Color(0xFFE8ECF2);
  static const Color inputFill = Color(0xFFF3F4F6);
  static const Color dashedFill = Color(0xFFF8FAFC);
  static const Color onlineGreen = Color(0xFF22C55E);
  static const Color dangerRed = Color(0xFFEF4444);
  static const Color cardShadow = Color(0x0A0F172A);

  static bool isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  static Color pageBgOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkCanvas : pageBg;

  static Color cardBgOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkCard : cardBg;

  static Color primaryBlueOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkAccent : primaryBlue;

  static Color primaryBlueDisabledOf(BuildContext context) => isDark(context)
      ? Color.alphaBlend(
          DeskLinkTheme.darkAccent.withOpacity(0.32),
          DeskLinkTheme.darkElevated,
        )
      : primaryBlueDisabled;

  static Color textPrimaryOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkTextPrimary : textPrimary;

  static Color textBodyOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkTextSecondary : textBody;

  static Color textSecondaryOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkTextSecondary : textSecondary;

  static Color textMutedOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkTextMuted : textMuted;

  static Color textHintOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.lightTextMuted : textHint;

  static Color borderOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkBorder : border;

  static Color hairlineOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkHairline : hairline;

  static Color chipBgOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkElevated : chipBg;

  static Color inputFillOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkElevated : inputFill;

  static Color dashedFillOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkSidebar : dashedFill;

  static Color dashedBorderOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.darkBorder : const Color(0xFFD1D5DB);

  static Color dangerRedOf(BuildContext context) =>
      isDark(context) ? DeskLinkTheme.dangerColor : dangerRed;

  static Color cardShadowOf(BuildContext context) =>
      isDark(context) ? const Color(0x40000000) : cardShadow;

  static SystemUiOverlayStyle systemOverlayStyleOf(BuildContext context) {
    final dark = isDark(context);
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
      statusBarBrightness: dark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: cardBgOf(context),
      systemNavigationBarIconBrightness:
          dark ? Brightness.light : Brightness.dark,
      systemNavigationBarDividerColor: borderOf(context),
    );
  }
}

/// Clean desktop wallpaper thumbnail / stage preview: renders the real
/// synced device wallpaper with `gaplessPlayback: true` and a 180ms fade-in
/// when available, falling back to a procedural canvas.
class UuDesktopPreview extends StatefulWidget {
  final bool online;
  final int seed;
  final String wallpaperB64;

  const UuDesktopPreview({
    super.key,
    required this.online,
    this.seed = 0,
    this.wallpaperB64 = '',
  });

  @override
  State<UuDesktopPreview> createState() => _UuDesktopPreviewState();
}

class _UuDesktopPreviewState extends State<UuDesktopPreview>
    with SingleTickerProviderStateMixin {
  static const Duration _fadeDuration = Duration(milliseconds: 180);

  late final AnimationController _fadeController;
  late final CurvedAnimation _fadeCurve;
  bool _hasValidWallpaper = false;
  bool _revealedOnce = false;

  @override
  void initState() {
    super.initState();
    _fadeController = AnimationController(
      vsync: this,
      duration: _fadeDuration,
    );
    _fadeCurve = CurvedAnimation(
      parent: _fadeController,
      curve: DeskLinkMotion.easeOut,
    );
    _hasValidWallpaper =
        decodeDeskLinkWallpaper(widget.wallpaperB64) != null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _fadeController.duration = disableAnimations ? Duration.zero : _fadeDuration;
    if (_hasValidWallpaper && !_revealedOnce) {
      _revealedOnce = true;
      if (disableAnimations) {
        _fadeController.value = 1.0;
      } else {
        _fadeController.forward(from: 0.0);
      }
    }
  }

  @override
  void didUpdateWidget(covariant UuDesktopPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wallpaperB64 != widget.wallpaperB64) {
      final wasValid = _hasValidWallpaper;
      final isNowValid =
          decodeDeskLinkWallpaper(widget.wallpaperB64) != null;
      _hasValidWallpaper = isNowValid;
      if (!isNowValid) {
        _revealedOnce = false;
        _fadeController.value = 0.0;
      } else if (!wasValid) {
        _revealedOnce = true;
        final disableAnimations =
            MediaQuery.maybeDisableAnimationsOf(context) ?? false;
        if (disableAnimations) {
          _fadeController.value = 1.0;
        } else {
          _fadeController.forward(from: 0.0);
        }
      }
    }
  }

  @override
  void dispose() {
    _fadeCurve.dispose();
    _fadeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fallback = CustomPaint(
      painter: _UuDesktopPreviewPainter(
        online: widget.online,
        seed: widget.seed,
      ),
      child: const SizedBox.expand(),
    );

    if (!_hasValidWallpaper) {
      return SizedBox.expand(
        child: DeskLinkWallpaperBackdrop(
          wallpaperB64: widget.wallpaperB64,
          dimmed: !widget.online,
          fallback: fallback,
        ),
      );
    }

    return SizedBox.expand(
      child: Stack(
        fit: StackFit.expand,
        children: [
          fallback,
          FadeTransition(
            opacity: _fadeCurve,
            child: DeskLinkWallpaperBackdrop(
              wallpaperB64: widget.wallpaperB64,
              dimmed: !widget.online,
              fallback: fallback,
            ),
          ),
        ],
      ),
    );
  }
}

class _UuDesktopPreviewPainter extends CustomPainter {
  final bool online;
  final int seed;

  const _UuDesktopPreviewPainter({
    required this.online,
    required this.seed,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final rect = Offset.zero & size;
    final variant = seed.abs() % 3;

    final List<Color> skyColors;
    if (online) {
      switch (variant) {
        case 1:
          skyColors = const [
            DeskLinkTheme.darkCanvas,
            Color(0xFF1E2B44),
            Color(0xFF1B4B7A),
          ];
          break;
        case 2:
          skyColors = const [
            DeskLinkTheme.darkSidebar,
            Color(0xFF223558),
            Color(0xFF153E5C),
          ];
          break;
        default:
          skyColors = const [
            DeskLinkTheme.darkCanvas,
            Color(0xFF1D3054),
            Color(0xFF1D4D88),
          ];
      }
    } else {
      skyColors = const [
        Color(0xFFD1D5DB),
        Color(0xFFB5BCC7),
        Color(0xFF9CA3AF),
      ];
    }

    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: skyColors,
        ).createShader(rect),
    );

    // Subtle soft atmospheric glow in upper-right / center.
    final glowCenter = Offset(
      size.width * (variant == 1 ? 0.30 : 0.72),
      size.height * 0.28,
    );
    canvas.drawCircle(
      glowCenter,
      size.longestSide * 0.42,
      Paint()
        ..shader = RadialGradient(
          colors: online
              ? [
                  const Color(0xFF38BDF8).withOpacity(0.28),
                  const Color(0xFF2563EB).withOpacity(0.08),
                  Colors.transparent,
                ]
              : [
                  Colors.white.withOpacity(0.32),
                  Colors.transparent,
                ],
        ).createShader(
          Rect.fromCircle(center: glowCenter, radius: size.longestSide * 0.42),
        ),
    );

    // Layered modern OS-style flowing horizon waves.
    final backWave = Path()
      ..moveTo(0, size.height * 0.72)
      ..cubicTo(
        size.width * 0.28,
        size.height * 0.44,
        size.width * 0.68,
        size.height * 0.84,
        size.width,
        size.height * 0.50,
      )
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    canvas.drawPath(
      backWave,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: online
              ? [
                  const Color(0xFF2563EB).withOpacity(0.45),
                  DeskLinkTheme.darkCanvas.withOpacity(0.84),
                ]
              : [
                  const Color(0xFF9CA3AF).withOpacity(0.35),
                  const Color(0xFF6B7280).withOpacity(0.42),
                ],
        ).createShader(rect),
    );

    final frontWave = Path()
      ..moveTo(0, size.height * 0.84)
      ..cubicTo(
        size.width * 0.36,
        size.height * 0.62,
        size.width * 0.66,
        size.height * 0.94,
        size.width,
        size.height * 0.70,
      )
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    canvas.drawPath(
      frontWave,
      Paint()
        ..color = online
            ? const Color(0xFF38BDF8).withOpacity(0.16)
            : Colors.white.withOpacity(0.16),
    );

    // Minimalist floating desktop window silhouette for instant visual context.
    final winW = size.width * 0.42;
    final winH = size.height * 0.38;
    final winRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        size.width * 0.30,
        size.height * 0.22,
        winW,
        winH,
      ),
      Radius.circular(math.max(3.0, size.shortestSide * 0.04)),
    );
    canvas.drawRRect(
      winRect,
      Paint()
        ..color = online
            ? Colors.white.withOpacity(0.10)
            : Colors.white.withOpacity(0.26),
    );
    canvas.drawRRect(
      winRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.75
        ..color = online
            ? Colors.white.withOpacity(0.16)
            : Colors.white.withOpacity(0.32),
    );

    // Clean taskbar strip along bottom edge.
    final taskbarHeight = (size.height * 0.095).clamp(7.0, 14.0);
    canvas.drawRect(
      Rect.fromLTWH(0, size.height - taskbarHeight, size.width, taskbarHeight),
      Paint()
        ..color = online
            ? DeskLinkTheme.darkCanvas.withOpacity(0.72)
            : const Color(0xFF4B5563).withOpacity(0.24),
    );
  }

  @override
  bool shouldRepaint(covariant _UuDesktopPreviewPainter oldDelegate) =>
      oldDelegate.online != online || oldDelegate.seed != seed;
}

/// 22x22 rounded-square OS badge (#2563EB when online, #9CA3AF when offline)
/// matching Fig 1.
class UuOsBadge extends StatelessWidget {
  final String os;
  final bool online;

  const UuOsBadge({
    super.key,
    required this.os,
    required this.online,
  });

  @override
  Widget build(BuildContext context) {
    final lower = os.toLowerCase();
    final bg = online
        ? UuAndroidColors.primaryBlueOf(context)
        : UuAndroidColors.textHintOf(context);

    Widget iconWidget;
    if (lower.contains('mac') || lower.contains('darwin')) {
      iconWidget = const Icon(
        Icons.apple,
        size: 14,
        color: Colors.white,
      );
    } else if (lower.contains('linux')) {
      iconWidget = const Icon(
        Icons.terminal_rounded,
        size: 13,
        color: Colors.white,
      );
    } else {
      iconWidget = const SizedBox(
        width: 11,
        height: 11,
        child: CustomPaint(painter: _WindowsFourPanePainter()),
      );
    }

    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
      ),
      alignment: Alignment.center,
      child: iconWidget,
    );
  }
}

class _WindowsFourPanePainter extends CustomPainter {
  const _WindowsFourPanePainter();

  @override
  void paint(Canvas canvas, Size size) {
    const gap = 1.4;
    final cellW = (size.width - gap) / 2;
    final cellH = (size.height - gap) / 2;
    final paint = Paint()..color = Colors.white;
    const radius = Radius.circular(0.8);

    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(0, 0, cellW, cellH), radius),
      paint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(cellW + gap, 0, cellW, cellH), radius),
      paint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(0, cellH + gap, cellW, cellH), radius),
      paint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(cellW + gap, cellH + gap, cellW, cellH), radius),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

enum _QuickLaunchPreset {
  desktop('desktop', '桌面直连', Icons.desktop_windows_outlined),
  fileTransfer('file', '文件传输', Icons.drive_folder_upload_outlined),
  terminal('terminal', '远程终端', Icons.terminal_rounded);

  final String id;
  final String label;
  final IconData icon;

  const _QuickLaunchPreset(this.id, this.label, this.icon);

  static _QuickLaunchPreset? fromId(String id) {
    for (final value in values) {
      if (value.id == id) return value;
    }
    return null;
  }
}

typedef AndroidDetailConnectCallback = Future<void> Function(
  BuildContext context,
  DeskLinkDeviceInfo device, {
  bool isFileTransfer,
  bool isTerminal,
  bool viewOnly,
  bool forceWhenOffline,
});

/// Fig 2 Device Detail page for Android:
/// - Top bar with back arrow, online/offline capsule, device name, overflow menu
/// - Unified 16:10 procedural preview + bottom 4-column action strip
/// - Lower 快速启动 dashed container with saved quick-launch presets
class AndroidDeviceDetailPage extends StatefulWidget {
  final DeskLinkDeviceInfo device;
  final DeskLinkAccountStore? accountStore;
  final Listenable? statusListenable;
  final DeskLinkResolvedDeviceStatus Function(DeskLinkDeviceInfo device)?
      statusResolver;
  final AndroidDetailConnectCallback? onConnectDevice;
  final Future<void> Function()? onRefreshStatus;
  final Future<void> Function(DeskLinkDeviceInfo device, String newAlias)?
      onRenameDevice;
  final Future<void> Function(DeskLinkDeviceInfo device)? onUnbindDevice;

  const AndroidDeviceDetailPage({
    super.key,
    required this.device,
    this.accountStore,
    this.statusListenable,
    this.statusResolver,
    this.onConnectDevice,
    this.onRefreshStatus,
    this.onRenameDevice,
    this.onUnbindDevice,
  });

  @override
  State<AndroidDeviceDetailPage> createState() =>
      _AndroidDeviceDetailPageState();
}

class _AndroidDeviceDetailPageState extends State<AndroidDeviceDetailPage> {
  static const String _quickLaunchOptionPrefix = 'uu_quick_launch_';

  late DeskLinkDeviceInfo _fallbackDevice;
  bool _connecting = false;
  bool _busyAction = false;
  bool _showOfflineConfirm = false;
  bool _pendingOfflineFileTransfer = false;
  bool _pendingOfflineTerminal = false;
  bool _pendingOfflineViewOnly = false;
  bool _wasAuthenticated = false;
  bool _didAutoPop = false;
  String _lastUserScopeKey = '';
  String? _feedbackMessage;
  bool _feedbackIsError = false;

  final List<_QuickLaunchPreset> _quickPresets = <_QuickLaunchPreset>[];

  DeskLinkAccountStore? get _effectiveStore {
    if (widget.accountStore != null) return widget.accountStore;
    if (isTest) return null;
    return DeskLinkAccountStore.instance;
  }

  String get _normalizedPeerId =>
      DeskLinkAccountStore.normalizePeerId(widget.device.peerId);

  @override
  void initState() {
    super.initState();
    _fallbackDevice = widget.device;
    final store = _effectiveStore;
    _wasAuthenticated = store?.isAuthenticated ?? false;
    _lastUserScopeKey = store?.currentUserScopeKey ?? '';
    store?.addListener(_onStoreChanged);
    _loadQuickPresets();
  }

  @override
  void didUpdateWidget(covariant AndroidDeviceDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final storeChanged =
        !identical(oldWidget.accountStore, widget.accountStore);
    final peerChanged =
        DeskLinkAccountStore.normalizePeerId(oldWidget.device.peerId) !=
            _normalizedPeerId;
    if (oldWidget.device != widget.device) {
      _fallbackDevice = widget.device;
    }
    if (storeChanged) {
      final oldStore =
          oldWidget.accountStore ?? (isTest ? null : DeskLinkAccountStore.instance);
      oldStore?.removeListener(_onStoreChanged);
      final nextStore = _effectiveStore;
      _wasAuthenticated = nextStore?.isAuthenticated ?? false;
      _lastUserScopeKey = nextStore?.currentUserScopeKey ?? '';
      nextStore?.addListener(_onStoreChanged);
    }
    if (storeChanged || peerChanged) {
      _loadQuickPresets();
    }
  }

  @override
  void dispose() {
    _effectiveStore?.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    final store = _effectiveStore;
    final nowAuth = store?.isAuthenticated ?? false;
    if (_wasAuthenticated && !nowAuth) {
      _wasAuthenticated = false;
      if (!_didAutoPop && mounted) {
        _didAutoPop = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            Navigator.of(context).popUntil((route) => route.isFirst);
          }
        });
      }
      return;
    }
    _wasAuthenticated = nowAuth;
    final nextScope = store?.currentUserScopeKey ?? '';
    if (nextScope != _lastUserScopeKey) {
      _lastUserScopeKey = nextScope;
      _loadQuickPresets();
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _loadQuickPresets() {
    final store = _effectiveStore;
    String raw = '';
    if (store != null) {
      raw = store.readQuickLaunchPresetsRaw(_normalizedPeerId);
    } else if (!isTest) {
      try {
        raw = bind
            .getLocalFlutterOption(
              k: '${_quickLaunchOptionPrefix}anon_$_normalizedPeerId',
            )
            .trim();
      } catch (_) {}
    }
    _quickPresets.clear();
    if (raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        for (final entry in decoded) {
          final preset = _QuickLaunchPreset.fromId('$entry');
          if (preset != null && !_quickPresets.contains(preset)) {
            _quickPresets.add(preset);
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _saveQuickPresets() async {
    final encoded =
        jsonEncode(_quickPresets.map((e) => e.id).toList(growable: false));
    final store = _effectiveStore;
    if (store != null) {
      await store.writeQuickLaunchPresetsRaw(_normalizedPeerId, encoded);
      return;
    }
    if (isTest) return;
    try {
      await bind.setLocalFlutterOption(
        k: '${_quickLaunchOptionPrefix}anon_$_normalizedPeerId',
        v: encoded,
      );
    } catch (_) {}
  }

  DeskLinkDeviceInfo _resolveCurrentDevice(DeskLinkAccountStore? store) {
    if (store != null) {
      for (final d in store.devices) {
        if (DeskLinkAccountStore.normalizePeerId(d.peerId) ==
            _normalizedPeerId) {
          return d;
        }
      }
    }
    return _fallbackDevice;
  }

  DeskLinkResolvedDeviceStatus _resolveStatus(DeskLinkDeviceInfo device) {
    if (widget.statusResolver != null) {
      return widget.statusResolver!(device);
    }
    return resolveDeskLinkDeviceStatus(device);
  }

  Future<void> _attemptConnect(
    DeskLinkDeviceInfo device,
    DeskLinkResolvedDeviceStatus status, {
    bool isFileTransfer = false,
    bool isTerminal = false,
    bool viewOnly = false,
    bool forceWhenOffline = false,
  }) async {
    if (_connecting || _busyAction) return;
    final store = _effectiveStore;
    if (store != null && store.configSyncError != null) {
      setState(() {
        _feedbackMessage = '配置加载失败，请重试或重新登录';
        _feedbackIsError = true;
        _showOfflineConfirm = false;
      });
      return;
    }

    if (!status.isOnline && !forceWhenOffline) {
      setState(() {
        _showOfflineConfirm = true;
        _pendingOfflineFileTransfer = isFileTransfer;
        _pendingOfflineTerminal = isTerminal;
        _pendingOfflineViewOnly = viewOnly;
        _feedbackMessage = null;
      });
      return;
    }

    setState(() {
      _connecting = true;
      _showOfflineConfirm = false;
      _feedbackMessage = null;
    });

    try {
      if (widget.onConnectDevice != null) {
        await widget.onConnectDevice!(
          context,
          device,
          isFileTransfer: isFileTransfer,
          isTerminal: isTerminal,
          viewOnly: viewOnly,
          forceWhenOffline: forceWhenOffline,
        );
        return;
      }

      final peerId = DeskLinkAccountStore.normalizePeerId(device.peerId);
      if (peerId.isEmpty) return;

      String? autoPassword;
      bool? isSharedPassword;
      if (store != null) {
        await store.preparePeerDirectRoute(device);
        if (!mounted) return;
        autoPassword = store.resolveSameAccountConnectPassword(device);
        isSharedPassword = autoPassword != null ? true : null;
      }

      if (!isTest) {
        await connect(
          context,
          peerId,
          isFileTransfer: isFileTransfer,
          isTerminal: isTerminal,
          viewOnly: viewOnly,
          password: autoPassword,
          isSharedPassword: isSharedPassword,
          displayName: device.displayName,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _connecting = false);
      }
    }
  }

  Future<void> _handleRefreshStatus() async {
    if (_busyAction) return;
    setState(() {
      _busyAction = true;
      _feedbackMessage = null;
    });
    try {
      if (widget.onRefreshStatus != null) {
        await widget.onRefreshStatus!();
      } else {
        await _effectiveStore?.refreshDevices();
      }
      if (mounted) {
        setState(() {
          _feedbackMessage = '设备状态已刷新';
          _feedbackIsError = false;
        });
      }
    } on DeskLinkApiException catch (e) {
      if (mounted) {
        setState(() {
          _feedbackMessage = e.message;
          _feedbackIsError = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _feedbackMessage = '刷新状态失败，请稍后重试';
          _feedbackIsError = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busyAction = false);
      }
    }
  }

  bool _isDeviceActivelyConnected(DeskLinkDeviceInfo device) {
    if (_connecting) return true;
    if (isTest) return false;
    final normId = DeskLinkAccountStore.normalizePeerId(device.peerId);
    if (normId.isEmpty) return false;
    try {
      for (final connType in ConnType.values) {
        if (bind.peerGetSessionsCount(id: normId, connType: connType.index) >
            0) {
          return true;
        }
      }
    } catch (_) {}
    return !stateGlobal.isInMainPage &&
        DeskLinkAccountStore.normalizePeerId(gFFI.id) == normId;
  }

  Future<void> _handleRename(DeskLinkDeviceInfo device) async {
    if (_busyAction) return;
    if (_isDeviceActivelyConnected(device)) {
      setState(() {
        _feedbackMessage = '当前设备正在连接中，请先断开远控后再操作';
        _feedbackIsError = true;
      });
      return;
    }
    setState(() {
      _busyAction = true;
      _feedbackMessage = null;
    });

    try {
      final newAlias = await showDeskLinkDialog<String>(
        context: context,
        useRootNavigator: false,
        builder: (ctx) => _UuRenameDeviceDialog(initialAlias: device.alias),
      );
      if (newAlias == null || !mounted) return;
      final trimmedAlias = newAlias.trim();

      if (widget.onRenameDevice != null) {
        await widget.onRenameDevice!(device, trimmedAlias);
      } else {
        await _effectiveStore?.renameDevice(device.peerId, trimmedAlias);
      }
      _fallbackDevice = _fallbackDevice.copyWith(alias: trimmedAlias);
      if (mounted) {
        setState(() {
          _feedbackMessage =
              trimmedAlias.isEmpty ? '已清除设备备注' : '已重命名为「$trimmedAlias」';
          _feedbackIsError = false;
        });
      }
    } on DeskLinkApiException catch (e) {
      if (mounted) {
        setState(() {
          _feedbackMessage = e.message;
          _feedbackIsError = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _feedbackMessage = '重命名设备失败，请稍后重试';
          _feedbackIsError = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busyAction = false);
      }
    }
  }

  Future<void> _handleUnbind(DeskLinkDeviceInfo device) async {
    if (_busyAction) return;
    if (_isDeviceActivelyConnected(device)) {
      setState(() {
        _feedbackMessage = '当前设备正在连接中，请先断开远控后再操作';
        _feedbackIsError = true;
      });
      return;
    }
    setState(() {
      _busyAction = true;
      _feedbackMessage = null;
    });

    try {
      final confirmed = await showDeskLinkActionConfirmDialog(
        context: context,
        title: '解绑设备',
        message: '确定将「${device.displayName}」从「我的设备」中解绑吗？',
        confirmLabel: '解绑设备',
        cancelLabel: '取消',
        destructive: true,
        icon: Icons.link_off_rounded,
      );
      if (!confirmed || !mounted) return;

      if (widget.onUnbindDevice != null) {
        await widget.onUnbindDevice!(device);
      } else {
        await _effectiveStore?.unbindDevice(device.peerId);
      }
      if (mounted) {
        Navigator.of(context).pop();
      }
    } on DeskLinkApiException catch (e) {
      if (mounted) {
        setState(() {
          _feedbackMessage = e.message;
          _feedbackIsError = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _feedbackMessage = '解绑设备失败，请稍后重试';
          _feedbackIsError = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busyAction = false);
      }
    }
  }

  void _copyPeerId(DeskLinkDeviceInfo device) {
    final normId = DeskLinkAccountStore.normalizePeerId(device.peerId);
    if (normId.isEmpty) return;
    unawaited(DeskLinkHaptics.selection());
    Clipboard.setData(ClipboardData(text: normId));
    if (mounted) {
      setState(() {
        _feedbackMessage = '已复制设备 ID：${formatID(normId)}';
        _feedbackIsError = false;
      });
    }
    if (!isTest) {
      showToast('已复制设备 ID', kind: DeskLinkToastKind.success);
    }
  }

  Future<void> _showMoreActionsSheet(DeskLinkDeviceInfo device) async {
    final formattedId = formatID(device.peerId);
    final osLabel = device.os.trim().isEmpty ? 'Windows' : device.os.trim();
    final tsLabel = device.hasTailscaleIp
        ? 'Tailscale 就绪 (${device.tailscaleIp})'
        : '未检测到 Tailscale';
    final unattendedLabel =
        device.unattendedEnabled ? '已启用免密/无人值守' : '需输入访问密码';
    final isConnected = _isDeviceActivelyConnected(device);

    final action = await showDeskLinkBottomSheet<String>(
      context: context,
      builder: (ctx) => DeskLinkBottomSheet(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: DeskLinkTheme.subtleColor(ctx),
                  borderRadius: BorderRadius.circular(DeskLinkRadii.card),
                  border: Border.all(
                    color: DeskLinkTheme.hairlineColor(ctx),
                    width: 1.0,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '设备 ID：$formattedId',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DeskLinkTheme.tabularTextStyle(
                              ctx,
                              fontSize: DeskLinkTypeScale.sizeBody,
                              fontWeight: FontWeight.w600,
                              color: UuAndroidColors.textPrimaryOf(ctx),
                            ),
                          ),
                        ),
                        DeskLinkButton(
                          variant: DeskLinkButtonVariant.ghost,
                          height: 32,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          icon: Icons.copy_rounded,
                          label: '复制',
                          onPressed: () => Navigator.of(ctx).pop('copy_id'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '主机名：${device.hostname.isEmpty ? '-' : device.hostname} · $osLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DeskLinkTypeScale.caption(
                        ctx,
                        color: UuAndroidColors.textSecondaryOf(ctx),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$tsLabel · $unattendedLabel',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: DeskLinkTheme.tabular(
                        DeskLinkTypeScale.caption(
                          ctx,
                          color: UuAndroidColors.textMutedOf(ctx),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            DeskLinkSheetActionTile(
              icon: Icons.refresh_rounded,
              title: '刷新状态',
              onTap: () => Navigator.of(ctx).pop('refresh'),
            ),
            DeskLinkSheetActionTile(
              icon: Icons.edit_outlined,
              title: '重命名设备',
              enabled: !_busyAction && !isConnected,
              onTap: () => Navigator.of(ctx).pop('rename'),
            ),
            Divider(
              height: 1,
              thickness: 1,
              color: DeskLinkTheme.hairlineColor(ctx),
            ),
            DeskLinkSheetActionTile(
              icon: Icons.link_off_rounded,
              title: '解绑设备',
              destructive: true,
              enabled: !_busyAction && !isConnected,
              onTap: () => Navigator.of(ctx).pop('unbind'),
            ),
          ],
        ),
      ),
    );

    if (!mounted || action == null) return;
    if (action == 'copy_id') {
      _copyPeerId(device);
    } else if (action == 'refresh') {
      await _handleRefreshStatus();
    } else if (action == 'rename') {
      await _handleRename(device);
    } else if (action == 'unbind') {
      await _handleUnbind(device);
    }
  }

  Future<void> _showAddQuickPresetSheet() async {
    final remaining = _QuickLaunchPreset.values
        .where((p) => !_quickPresets.contains(p))
        .toList(growable: false);

    final selected = await showDeskLinkBottomSheet<_QuickLaunchPreset>(
      context: context,
      builder: (ctx) {
        final primaryBlue = UuAndroidColors.primaryBlueOf(ctx);
        return DeskLinkBottomSheet(
          title: '添加快速启动',
          child: remaining.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: DeskLinkSpacing.lg,
                    vertical: DeskLinkSpacing.xl,
                  ),
                  child: Text(
                    '所有可用启动预设均已添加',
                    textAlign: TextAlign.center,
                    style: DeskLinkTypeScale.body(
                      ctx,
                      color: UuAndroidColors.textMutedOf(ctx),
                    ),
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final preset in remaining)
                      DeskLinkSheetActionTile(
                        leading: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: DeskLinkTheme.accentSoftBg(ctx),
                            borderRadius: BorderRadius.circular(
                              DeskLinkRadii.control,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            preset.icon,
                            size: 20,
                            color: primaryBlue,
                          ),
                        ),
                        title: preset.label,
                        trailing: Icon(
                          Icons.add_circle_outline_rounded,
                          color: primaryBlue,
                        ),
                        onTap: () => Navigator.of(ctx).pop(preset),
                      ),
                  ],
                ),
        );
      },
    );

    if (selected != null && mounted && !_quickPresets.contains(selected)) {
      unawaited(DeskLinkHaptics.selection());
      setState(() => _quickPresets.add(selected));
      await _saveQuickPresets();
    }
  }

  Future<void> _launchQuickPreset(
    _QuickLaunchPreset preset,
    DeskLinkDeviceInfo device,
    DeskLinkResolvedDeviceStatus status,
  ) async {
    switch (preset) {
      case _QuickLaunchPreset.desktop:
        await _attemptConnect(device, status);
        break;
      case _QuickLaunchPreset.fileTransfer:
        await _attemptConnect(device, status, isFileTransfer: true);
        break;
      case _QuickLaunchPreset.terminal:
        await _attemptConnect(device, status, isTerminal: true);
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = _effectiveStore;
    final listenables = <Listenable>[
      if (store != null) store,
      if (widget.statusListenable != null) widget.statusListenable!,
    ];

    Widget buildBody() {
      final device = _resolveCurrentDevice(store);
      final status = _resolveStatus(device);
      final isOnline = status.isOnline;

      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: UuAndroidColors.systemOverlayStyleOf(context),
        child: Scaffold(
          backgroundColor: UuAndroidColors.pageBgOf(context),
          body: SafeArea(
            bottom: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildTopBar(context, device, isOnline),
                Expanded(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.only(
                      bottom: math.max(
                          24.0, MediaQuery.paddingOf(context).bottom + 24.0),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildPreviewCard(context, device, status, isOnline),
                        if (_showOfflineConfirm)
                          _buildOfflineConfirmBar(context, device, status),
                        if (_feedbackMessage != null)
                          _buildFeedbackBanner(context),
                        _buildDeviceMetadataCard(context, device),
                        _buildQuickLaunchSection(context, device, status),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (listenables.isEmpty) {
      return buildBody();
    }
    return AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (_, __) => buildBody(),
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    DeskLinkDeviceInfo device,
    bool isOnline,
  ) {
    final textPrimary = UuAndroidColors.textPrimaryOf(context);
    final isDark = UuAndroidColors.isDark(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 12, 8),
      child: Row(
        children: [
          IconButton(
            tooltip: '返回',
            onPressed: () => Navigator.of(context).pop(),
            icon: Icon(
              Icons.chevron_left_rounded,
              size: 28,
              color: textPrimary,
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: isOnline
                  ? (isDark
                      ? DeskLinkTheme.darkElevated
                      : UuAndroidColors.textPrimary)
                  : (isDark
                      ? DeskLinkTheme.darkCard
                      : UuAndroidColors.textMuted),
              borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
              border: isDark
                  ? Border.all(color: DeskLinkTheme.darkBorder, width: 1.0)
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6.5,
                  height: 6.5,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isOnline
                        ? UuAndroidColors.onlineGreen
                        : DeskLinkTheme.offlineColor,
                  ),
                ),
                const SizedBox(width: 5),
                Text(
                  isOnline ? '在线' : '离线',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                    height: 1.15,
                    fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              device.displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DeskLinkTypeScale.headline(
                context,
                color: textPrimary,
              ).copyWith(fontSize: 19),
            ),
          ),
          const SizedBox(width: 2),
          PopupMenuButton<String>(
            enabled: !_busyAction,
            tooltip: '设备操作',
            color: DeskLinkTheme.elevatedColor(context),
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(DeskLinkRadii.card),
              side: BorderSide(
                color: UuAndroidColors.borderOf(context),
                width: 1.0,
              ),
            ),
            icon: Icon(
              Icons.more_vert_rounded,
              size: 20,
              color: textPrimary,
            ),
            onSelected: (value) {
              if (value == 'copy_id') {
                _copyPeerId(device);
              } else if (value == 'rename') {
                unawaited(_handleRename(device));
              } else if (value == 'refresh') {
                unawaited(_handleRefreshStatus());
              } else if (value == 'unbind') {
                unawaited(_handleUnbind(device));
              }
            },
            itemBuilder: (menuCtx) {
              final menuText = UuAndroidColors.textPrimaryOf(menuCtx);
              final menuDanger = UuAndroidColors.dangerRedOf(menuCtx);
              final menuDisabled = UuAndroidColors.textHintOf(menuCtx);
              final isConnected = _isDeviceActivelyConnected(device);
              return [
                PopupMenuItem<String>(
                  value: 'copy_id',
                  child: Row(
                    children: [
                      Icon(Icons.copy_rounded, size: 17, color: menuText),
                      const SizedBox(width: 8),
                      Text('复制设备 ID', style: TextStyle(color: menuText)),
                    ],
                  ),
                ),
                PopupMenuItem<String>(
                  value: 'rename',
                  enabled: !isConnected,
                  child: Row(
                    children: [
                      Icon(Icons.edit_outlined,
                          size: 17,
                          color: isConnected ? menuDisabled : menuText),
                      const SizedBox(width: 8),
                      Text('重命名设备',
                          style: TextStyle(
                              color: isConnected ? menuDisabled : menuText)),
                    ],
                  ),
                ),
                PopupMenuItem<String>(
                  value: 'refresh',
                  child: Row(
                    children: [
                      Icon(Icons.refresh_rounded, size: 17, color: menuText),
                      const SizedBox(width: 8),
                      Text('刷新状态', style: TextStyle(color: menuText)),
                    ],
                  ),
                ),
                PopupMenuItem<String>(
                  value: 'unbind',
                  enabled: !isConnected,
                  child: Row(
                    children: [
                      Icon(
                        Icons.link_off_rounded,
                        size: 17,
                        color: isConnected ? menuDisabled : menuDanger,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '解绑设备',
                        style: TextStyle(
                            color: isConnected ? menuDisabled : menuDanger),
                      ),
                    ],
                  ),
                ),
              ];
            },
          ),
        ],
      ),
    );
  }

  Widget _buildPreviewCard(
    BuildContext context,
    DeskLinkDeviceInfo device,
    DeskLinkResolvedDeviceStatus status,
    bool isOnline,
  ) {
    final isDark = UuAndroidColors.isDark(context);
    final border = UuAndroidColors.borderOf(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      decoration: BoxDecoration(
        color: UuAndroidColors.cardBgOf(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.dialog),
        border: Border.all(color: border, width: 1.0),
        boxShadow: isDark
            ? const <BoxShadow>[]
            : [
                BoxShadow(
                  color: UuAndroidColors.cardShadowOf(context),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                ),
              ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(DeskLinkRadii.dialog),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DeskLinkPressScale(
              enabled: !_connecting,
              child: AspectRatio(
                aspectRatio: 16 / 10,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: _connecting
                        ? null
                        : () {
                            unawaited(DeskLinkHaptics.light());
                            unawaited(_attemptConnect(device, status));
                          },
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        UuDesktopPreview(
                          online: isOnline,
                          seed: device.peerId.hashCode,
                          wallpaperB64: device.wallpaperB64,
                        ),
                        Positioned.fill(
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  stops: const [0.0, 0.40, 0.72, 1.0],
                                  colors: [
                                    Colors.black.withOpacity(0.10),
                                    Colors.transparent,
                                    Colors.black.withOpacity(0.56),
                                    Colors.black.withOpacity(0.86),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 18,
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.54),
                                borderRadius: BorderRadius.circular(
                                  DeskLinkRadii.pill,
                                ),
                                border: Border.all(
                                  color: Colors.white.withOpacity(0.22),
                                  width: 1.0,
                                ),
                              ),
                              child: _connecting
                                  ? const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        SizedBox(
                                          width: 15,
                                          height: 15,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        ),
                                        SizedBox(width: 8),
                                        Text(
                                          '正在连接...',
                                          style: TextStyle(
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w600,
                                            color: Colors.white,
                                            fontFamilyFallback:
                                                DeskLinkTheme.fontFamilyFallback,
                                          ),
                                        ),
                                      ],
                                    )
                                  : const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          '进入桌面',
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w600,
                                            color: Colors.white,
                                            fontFamilyFallback:
                                                DeskLinkTheme.fontFamilyFallback,
                                          ),
                                        ),
                                        SizedBox(width: 4),
                                        Icon(
                                          Icons.chevron_right_rounded,
                                          size: 19,
                                          color: Colors.white,
                                        ),
                                      ],
                                    ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Divider(
              height: 1,
              thickness: 1,
              color: UuAndroidColors.hairlineOf(context),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 76),
              child: Row(
                children: [
                  Expanded(
                    child: _DetailActionStripItem(
                      icon: Icons.drive_folder_upload_outlined,
                      label: '文件传输',
                      onTap: _connecting
                          ? null
                          : () {
                              unawaited(DeskLinkHaptics.selection());
                              unawaited(_attemptConnect(
                                device,
                                status,
                                isFileTransfer: true,
                              ));
                            },
                    ),
                  ),
                  _stripDivider(context),
                  Expanded(
                    child: _DetailActionStripItem(
                      icon: Icons.smart_display_outlined,
                      label: '观看模式',
                      onTap: _connecting
                          ? null
                          : () {
                              unawaited(DeskLinkHaptics.selection());
                              unawaited(_attemptConnect(
                                device,
                                status,
                                viewOnly: true,
                              ));
                            },
                    ),
                  ),
                  _stripDivider(context),
                  Expanded(
                    child: _DetailActionStripItem(
                      icon: Icons.terminal_rounded,
                      label: '终端',
                      onTap: _connecting
                          ? null
                          : () {
                              unawaited(DeskLinkHaptics.selection());
                              unawaited(_attemptConnect(
                                device,
                                status,
                                isTerminal: true,
                              ));
                            },
                    ),
                  ),
                  _stripDivider(context),
                  Expanded(
                    child: _DetailActionStripItem(
                      icon: Icons.grid_view_outlined,
                      label: '更多',
                      onTap: _busyAction
                          ? null
                          : () {
                              unawaited(DeskLinkHaptics.selection());
                              unawaited(_showMoreActionsSheet(device));
                            },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stripDivider(BuildContext context) {
    return Container(
      width: 1.0,
      height: 34,
      color: UuAndroidColors.hairlineOf(context),
    );
  }

  Widget _buildDeviceMetadataCard(
    BuildContext context,
    DeskLinkDeviceInfo device,
  ) {
    final formattedId = formatID(device.peerId);
    final osLabel = device.os.trim().isEmpty ? 'Windows' : device.os.trim();
    final cardBg = UuAndroidColors.cardBgOf(context);
    final border = UuAndroidColors.borderOf(context);
    final textPrimary = UuAndroidColors.textPrimaryOf(context);
    final textMuted = UuAndroidColors.textMutedOf(context);
    final primaryBlue = UuAndroidColors.primaryBlueOf(context);

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(color: border, width: 1.0),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.perm_device_info_rounded, size: 16, color: textMuted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '设备 ID：$formattedId',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DeskLinkTheme.tabularTextStyle(
                    context,
                    fontSize: DeskLinkTypeScale.sizeBody,
                    fontWeight: FontWeight.w600,
                    color: textPrimary,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () => _copyPeerId(device),
                style: TextButton.styleFrom(
                  foregroundColor: primaryBlue,
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                icon: const Icon(Icons.copy_rounded, size: 15),
                label: const Text('复制 ID', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (device.hostname.trim().isNotEmpty)
                _metadataPill(context, '主机 ${device.hostname.trim()}'),
              _metadataPill(context, osLabel),
              _metadataPill(
                context,
                device.hasTailscaleIp
                    ? 'Tailscale ${device.tailscaleIp}'
                    : 'Tailscale 未就绪',
                highlight: device.hasTailscaleIp,
              ),
              _metadataPill(
                context,
                device.unattendedEnabled ? '免密无人值守' : '需输入密码',
                highlight: device.unattendedEnabled,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _metadataPill(
    BuildContext context,
    String text, {
    bool highlight = false,
  }) {
    final bg = highlight
        ? DeskLinkTheme.accentSoftBg(context)
        : UuAndroidColors.inputFillOf(context);
    final fg = highlight
        ? UuAndroidColors.primaryBlueOf(context)
        : UuAndroidColors.textSecondaryOf(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
      ),
      child: Text(
        text,
        style: DeskLinkTheme.tabularTextStyle(
          context,
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
          color: fg,
        ),
      ),
    );
  }

  Widget _buildOfflineConfirmBar(
    BuildContext context,
    DeskLinkDeviceInfo device,
    DeskLinkResolvedDeviceStatus status,
  ) {
    final isDark = UuAndroidColors.isDark(context);
    final warnColor = DeskLinkTheme.warnAccent(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          DeskLinkTheme.warningColor.withOpacity(isDark ? 0.10 : 0.06),
          UuAndroidColors.cardBgOf(context),
        ),
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(
          color: warnColor.withOpacity(isDark ? 0.36 : 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 18,
                color: warnColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${device.displayName} 当前离线，请确认目标电脑已开机并联网',
                  style: DeskLinkTypeScale.caption(
                    context,
                    color: UuAndroidColors.textBodyOf(context),
                  ),
                ),
              ),
              IconButton(
                tooltip: '关闭提示',
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: UuAndroidColors.textMutedOf(context),
                ),
                onPressed: () => setState(() => _showOfflineConfirm = false),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: DeskLinkButton(
              label: '仍尝试连接',
              variant: DeskLinkButtonVariant.primary,
              height: 34,
              onPressed: _connecting
                  ? null
                  : () => unawaited(_attemptConnect(
                        device,
                        status,
                        isFileTransfer: _pendingOfflineFileTransfer,
                        isTerminal: _pendingOfflineTerminal,
                        viewOnly: _pendingOfflineViewOnly,
                        forceWhenOffline: true,
                      )),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFeedbackBanner(BuildContext context) {
    final tint = _feedbackIsError
        ? UuAndroidColors.dangerRedOf(context)
        : UuAndroidColors.primaryBlueOf(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
      decoration: BoxDecoration(
        color: UuAndroidColors.cardBgOf(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(color: tint.withOpacity(0.32)),
      ),
      child: Row(
        children: [
          Icon(
            _feedbackIsError
                ? Icons.error_outline_rounded
                : Icons.check_circle_outline_rounded,
            size: 17,
            color: tint,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _feedbackMessage!,
              style: DeskLinkTypeScale.caption(
                context,
                color: UuAndroidColors.textBodyOf(context),
              ),
            ),
          ),
          IconButton(
            tooltip: '关闭提示',
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: UuAndroidColors.textMutedOf(context),
            ),
            onPressed: () => setState(() => _feedbackMessage = null),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickLaunchSection(
    BuildContext context,
    DeskLinkDeviceInfo device,
    DeskLinkResolvedDeviceStatus status,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '快速启动',
            style: DeskLinkTypeScale.title(
              context,
              color: UuAndroidColors.textPrimaryOf(context),
            ).copyWith(fontSize: 16),
          ),
          const SizedBox(height: 12),
          CustomPaint(
            painter: _DashedRoundedRectPainter(
              color: UuAndroidColors.dashedBorderOf(context),
              radius: DeskLinkRadii.card,
              strokeWidth: 1.2,
              dashLength: 5,
              gapLength: 4,
            ),
            child: Container(
              constraints: const BoxConstraints(minHeight: 156),
              decoration: BoxDecoration(
                color: UuAndroidColors.dashedFillOf(context),
                borderRadius: BorderRadius.circular(DeskLinkRadii.card),
              ),
              child: _quickPresets.isEmpty
                  ? DeskLinkPressScale(
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          borderRadius:
                              BorderRadius.circular(DeskLinkRadii.card),
                          onTap: () {
                            unawaited(DeskLinkHaptics.selection());
                            unawaited(_showAddQuickPresetSheet());
                          },
                          child: Center(
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(vertical: 28),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 48,
                                    height: 48,
                                    decoration: BoxDecoration(
                                      color: DeskLinkTheme.accentSoftBg(context),
                                      shape: BoxShape.circle,
                                    ),
                                    alignment: Alignment.center,
                                    child: Icon(
                                      Icons.add_rounded,
                                      size: 24,
                                      color: UuAndroidColors.primaryBlueOf(
                                          context),
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    '添加应用',
                                    style: DeskLinkTypeScale.body(
                                      context,
                                      fontWeight: FontWeight.w600,
                                      color: UuAndroidColors.textPrimaryOf(
                                          context),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.all(16),
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          for (final preset in _quickPresets)
                            _QuickLaunchTile(
                              preset: preset,
                              onTap: () {
                                unawaited(DeskLinkHaptics.selection());
                                unawaited(
                                  _launchQuickPreset(preset, device, status),
                                );
                              },
                              onRemove: () async {
                                unawaited(DeskLinkHaptics.selection());
                                setState(() => _quickPresets.remove(preset));
                                await _saveQuickPresets();
                              },
                            ),
                          if (_quickPresets.length <
                              _QuickLaunchPreset.values.length)
                            _AddQuickTile(
                              onTap: () {
                                unawaited(DeskLinkHaptics.selection());
                                unawaited(_showAddQuickPresetSheet());
                              },
                            ),
                        ],
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailActionStripItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  const _DetailActionStripItem({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final textColor = enabled
        ? UuAndroidColors.textBodyOf(context)
        : UuAndroidColors.textMutedOf(context);
    final iconColor = enabled
        ? UuAndroidColors.textPrimaryOf(context)
        : UuAndroidColors.textMutedOf(context);
    return DeskLinkPressScale(
      enabled: enabled,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: DeskLinkTheme.subtleColor(context),
                    borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    icon,
                    size: 19,
                    color: iconColor,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DeskLinkTypeScale.caption(
                    context,
                    color: textColor,
                    fontWeight: FontWeight.w500,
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

class _QuickLaunchTile extends StatelessWidget {
  final _QuickLaunchPreset preset;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  const _QuickLaunchTile({
    required this.preset,
    required this.onTap,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final cardBg = UuAndroidColors.cardBgOf(context);
    final border = UuAndroidColors.borderOf(context);
    return SizedBox(
      width: 96,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          DeskLinkPressScale(
            child: Material(
              color: cardBg,
              borderRadius: BorderRadius.circular(DeskLinkRadii.card),
              child: InkWell(
                borderRadius: BorderRadius.circular(DeskLinkRadii.card),
                onTap: onTap,
                child: Container(
                  width: 96,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(DeskLinkRadii.card),
                    border: Border.all(color: border),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: DeskLinkTheme.accentSoftBg(context),
                          borderRadius:
                              BorderRadius.circular(DeskLinkRadii.control),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          preset.icon,
                          size: 20,
                          color: UuAndroidColors.primaryBlueOf(context),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        preset.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DeskLinkTypeScale.caption(
                          context,
                          fontWeight: FontWeight.w500,
                          color: UuAndroidColors.textPrimaryOf(context),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: -12,
            right: -12,
            child: Semantics(
              button: true,
              label: '移除${preset.label}',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onRemove,
                child: SizedBox(
                  width: 36,
                  height: 36,
                  child: Center(
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: DeskLinkTheme.elevatedColor(context),
                        shape: BoxShape.circle,
                        border: Border.all(color: border),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.close_rounded,
                        size: 12,
                        color: UuAndroidColors.textMutedOf(context),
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

class _AddQuickTile extends StatelessWidget {
  final VoidCallback onTap;

  const _AddQuickTile({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final textSecondary = UuAndroidColors.textSecondaryOf(context);
    return DeskLinkPressScale(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(DeskLinkRadii.card),
          onTap: onTap,
          child: Container(
            width: 96,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(DeskLinkRadii.card),
              border: Border.all(color: UuAndroidColors.borderOf(context)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: DeskLinkTheme.subtleColor(context),
                    borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.add_rounded,
                    size: 20,
                    color: textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '添加应用',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DeskLinkTypeScale.caption(
                    context,
                    fontWeight: FontWeight.w500,
                    color: textSecondary,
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

class _DashedRoundedRectPainter extends CustomPainter {
  final Color color;
  final double radius;
  final double strokeWidth;
  final double dashLength;
  final double gapLength;

  const _DashedRoundedRectPainter({
    required this.color,
    required this.radius,
    required this.strokeWidth,
    required this.dashLength,
    required this.gapLength,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;

    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = math.min(distance + dashLength, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance = next + gapLength;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRoundedRectPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.radius != radius ||
      oldDelegate.strokeWidth != strokeWidth;
}

class _UuRenameDeviceDialog extends StatefulWidget {
  final String initialAlias;

  const _UuRenameDeviceDialog({required this.initialAlias});

  @override
  State<_UuRenameDeviceDialog> createState() => _UuRenameDeviceDialogState();
}

class _UuRenameDeviceDialogState extends State<_UuRenameDeviceDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialAlias);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: DeskLinkDialog(
        title: '重命名设备',
        icon: Icons.edit_outlined,
        content: TextField(
          controller: _controller,
          autofocus: true,
          style: DeskLinkTypeScale.body(
            context,
            color: UuAndroidColors.textPrimaryOf(context),
          ),
          decoration: DeskLinkInputDecoration.of(
            context,
            hintText: '输入设备名称备注（留空恢复主机名）',
          ),
          onSubmitted: (v) => Navigator.of(context).pop(v.trim()),
        ),
        actions: [
          DeskLinkButton(
            variant: DeskLinkButtonVariant.secondary,
            height: 36,
            onPressed: () => Navigator.of(context).pop(),
            label: '取消',
          ),
          DeskLinkButton(
            variant: DeskLinkButtonVariant.primary,
            height: 36,
            onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
            label: '保存',
          ),
        ],
      ),
    );
  }
}
