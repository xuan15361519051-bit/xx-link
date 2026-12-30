import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PointerHoverEvent;
import 'package:flutter_hbb/consts.dart';

import 'desklink_motion.dart';
import 'desklink_quality_presets.dart';
import 'desklink_theme.dart';

enum _ControlSubmenuId {
  display,
  resolution,
  quality,
  window,
  audio,
  security,
  peripherals,
  tools,
}

@immutable
class DeskLinkResolutionOption {
  final int width;
  final int height;
  final String? customLabel;

  const DeskLinkResolutionOption(
    this.width,
    this.height, {
    this.customLabel,
  });

  String get dimensionsText => '${width}x$height';

  String get displayLabel {
    if (customLabel != null && customLabel!.trim().isNotEmpty) {
      return customLabel!.trim();
    }
    return formatPresetLabel(width, height);
  }

  static String formatPresetLabel(int width, int height) {
    if (width == 3840 && height == 2160) {
      return '4K (3840x2160)';
    }
    if (width == 2560 && height == 1440) {
      return '2K (2560x1440)';
    }
    if (width == 1920 && height == 1080) {
      return '1080P (1920x1080)';
    }
    if (width == 1280 && height == 720) {
      return '720P (1280x720)';
    }
    return '${width}x$height';
  }

  bool matches(int otherWidth, int otherHeight) =>
      width == otherWidth && height == otherHeight;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DeskLinkResolutionOption &&
          width == other.width &&
          height == other.height &&
          customLabel == other.customLabel;

  @override
  int get hashCode => Object.hash(width, height, customLabel);
}

/// Fig 10 pure-white `控制中心` dropdown menu with left-cascading submenus.
///
/// Standalone and testable without live FFI state while preserving backward
/// compatibility with all existing session control callbacks.
class DeskLinkControlCenterPanel extends StatefulWidget {
  final String deviceName;
  final String imageQuality;
  final int customImageQuality;
  final int targetFps;
  final bool trueColor;
  final bool trueColorSupported;
  final bool forceAlwaysRelay;
  final bool zoomCursor;
  final String viewStyle;
  final bool isFullscreen;
  final int displayCount;
  final int currentDisplay;
  final List<String> displayLabels;
  final List<Rect> displayBounds;
  final DeskLinkResolutionOption? currentResolution;
  final DeskLinkResolutionOption? originalResolution;
  final DeskLinkResolutionOption? fitLocalResolution;
  final List<DeskLinkResolutionOption> supportedResolutions;
  final bool showMetrics;
  final bool canSendCtrlAltDel;
  final bool audioMuted;
  final ValueChanged<String>? onSelectQuality;
  final ValueChanged<int>? onSelectCustomQuality;
  final ValueChanged<int>? onSelectTargetFps;
  final ValueChanged<bool>? onToggleTrueColor;
  final ValueChanged<bool>? onToggleForceRelay;
  final ValueChanged<bool>? onToggleZoomCursor;
  final ValueChanged<String>? onSelectViewStyle;
  final VoidCallback? onToggleFullscreen;
  final ValueChanged<int>? onSelectDisplay;
  final VoidCallback? onNextDisplay;
  final void Function(int width, int height)? onSelectResolution;
  final VoidCallback? onToggleAudioMute;
  final VoidCallback? onSendCtrlAltDel;
  final VoidCallback? onLockScreen;
  final VoidCallback? onRefreshVideo;
  final VoidCallback? onSendClipboardText;
  final ValueChanged<bool>? onToggleMetrics;
  final VoidCallback? onOpenFileTransfer;
  final VoidCallback? onOpenTerminal;
  final VoidCallback? onDisconnect;
  final VoidCallback? onClose;

  const DeskLinkControlCenterPanel({
    super.key,
    this.deviceName = '',
    this.imageQuality = kRemoteImageQualityBalanced,
    this.customImageQuality = 80,
    this.targetFps = 60,
    this.trueColor = false,
    this.trueColorSupported = true,
    this.forceAlwaysRelay = false,
    this.zoomCursor = false,
    this.viewStyle = kRemoteViewStyleAdaptive,
    this.isFullscreen = false,
    this.displayCount = 1,
    this.currentDisplay = 0,
    this.displayLabels = const <String>[],
    this.displayBounds = const <Rect>[],
    this.currentResolution,
    this.originalResolution,
    this.fitLocalResolution,
    this.supportedResolutions = const <DeskLinkResolutionOption>[],
    this.showMetrics = false,
    this.canSendCtrlAltDel = true,
    this.audioMuted = false,
    this.onSelectQuality,
    this.onSelectCustomQuality,
    this.onSelectTargetFps,
    this.onToggleTrueColor,
    this.onToggleForceRelay,
    this.onToggleZoomCursor,
    this.onSelectViewStyle,
    this.onToggleFullscreen,
    this.onSelectDisplay,
    this.onNextDisplay,
    this.onSelectResolution,
    this.onToggleAudioMute,
    this.onSendCtrlAltDel,
    this.onLockScreen,
    this.onRefreshVideo,
    this.onSendClipboardText,
    this.onToggleMetrics,
    this.onOpenFileTransfer,
    this.onOpenTerminal,
    this.onDisconnect,
    this.onClose,
  });

  /// Returns true when [point] lies inside the diagonal Hover Safe Triangle
  /// formed by [apex] and the main-facing vertical edge of [submenuRect] while
  /// making horizontal progress toward the submenu.
  @visibleForTesting
  static bool isPointInHoverSafeTriangle({
    required Offset point,
    required Offset apex,
    required Rect submenuRect,
    required bool submenuOnRight,
    double verticalTolerance = 6.0,
  }) {
    final edgeX = submenuOnRight ? submenuRect.left : submenuRect.right;
    final movingTowardSubmenu = submenuOnRight
        ? (point.dx > apex.dx + 0.5 && point.dx <= edgeX + 2.0)
        : (point.dx < apex.dx - 0.5 && point.dx >= edgeX - 2.0);
    if (!movingTowardSubmenu) {
      return false;
    }

    final topVertex = Offset(edgeX, submenuRect.top - verticalTolerance);
    final bottomVertex = Offset(edgeX, submenuRect.bottom + verticalTolerance);

    double sign(Offset p1, Offset p2, Offset p3) =>
        (p1.dx - p3.dx) * (p2.dy - p3.dy) - (p2.dx - p3.dx) * (p1.dy - p3.dy);

    final d1 = sign(point, apex, topVertex);
    final d2 = sign(point, topVertex, bottomVertex);
    final d3 = sign(point, bottomVertex, apex);
    final hasNeg = (d1 < 0) || (d2 < 0) || (d3 < 0);
    final hasPos = (d1 > 0) || (d2 > 0) || (d3 > 0);
    return !(hasNeg && hasPos);
  }

  @override
  State<DeskLinkControlCenterPanel> createState() =>
      _DeskLinkControlCenterPanelState();
}

class _DeskLinkControlCenterPanelState
    extends State<DeskLinkControlCenterPanel> {
  static const double _mainWidth = 248.0;
  static const double _submenuWidth = 204.0;
  static const double _displaySubmenuWidth = 224.0;
  static const double _qualitySubmenuWidth = 232.0;
  static const double _resolutionSubmenuWidth = 248.0;
  static const double _submenuGap = 8.0;
  static const double _rowHeight = 38.0;
  static const double _submenuRowHeight = 36.0;
  static const double _displayPreviewSectionHeight = 96.0;
  static const double _qualityCustomSliderHeight = 68.0;
  static const double _qualityRelayRowHeight = 72.0;
  static const Duration _hoverGraceDuration = Duration(milliseconds: 180);

  final OverlayPortalController _portalController = OverlayPortalController();
  final GlobalKey _panelKey = GlobalKey();
  final GlobalKey _submenuCardKey = GlobalKey();
  final Map<_ControlSubmenuId, LayerLink> _rowLinks = {
    for (final id in _ControlSubmenuId.values) id: LayerLink(),
  };
  final Map<_ControlSubmenuId, GlobalKey> _rowKeys = {
    for (final id in _ControlSubmenuId.values) id: GlobalKey(),
  };

  _ControlSubmenuId? _activeSubmenu;
  _ControlSubmenuId? _hoveredMainSubmenuRow;
  bool _hoveringSubmenu = false;
  bool _openOnRight = false;
  double _submenuVerticalShift = 0.0;
  Offset? _safeTriangleApex;
  Timer? _hoverCloseTimer;
  Timer? _safeGraceTimer;
  VoidCallback? _pendingSafeGraceAction;
  late bool _customQualityExpanded;
  late int _draftCustomQuality;
  int? _lastEmittedCustomQuality;

  @override
  void initState() {
    super.initState();
    _draftCustomQuality = widget.customImageQuality.clamp(10, 100);
    _customQualityExpanded = widget.imageQuality == kRemoteImageQualityCustom;
  }

  @override
  void didUpdateWidget(covariant DeskLinkControlCenterPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.customImageQuality != widget.customImageQuality) {
      _draftCustomQuality = widget.customImageQuality.clamp(10, 100);
      _lastEmittedCustomQuality = null;
    }
    if (oldWidget.imageQuality != widget.imageQuality) {
      _customQualityExpanded = widget.imageQuality == kRemoteImageQualityCustom;
    }
    if (!_canOpenResolutionSubmenu &&
        _activeSubmenu == _ControlSubmenuId.resolution) {
      _activeSubmenu = null;
      _hoveringSubmenu = false;
      if (_portalController.isShowing) {
        _portalController.hide();
      }
    } else if (_activeSubmenu == _ControlSubmenuId.quality ||
        _activeSubmenu == _ControlSubmenuId.resolution) {
      _submenuVerticalShift =
          _computeSubmenuVerticalShift(_activeSubmenu!);
    }
  }

  double _submenuWidthFor(_ControlSubmenuId id) {
    if (id == _ControlSubmenuId.display && widget.displayCount > 1) {
      return _displaySubmenuWidth;
    }
    if (id == _ControlSubmenuId.quality) return _qualitySubmenuWidth;
    if (id == _ControlSubmenuId.resolution) return _resolutionSubmenuWidth;
    return _submenuWidth;
  }

  bool get _canOpenResolutionSubmenu =>
      widget.currentDisplay != kAllDisplayValue &&
      (widget.supportedResolutions.isNotEmpty ||
          widget.fitLocalResolution != null ||
          widget.originalResolution != null);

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

  @override
  void dispose() {
    _hoverCloseTimer?.cancel();
    _safeGraceTimer?.cancel();
    super.dispose();
  }

  String _currentDisplayCompactLabel() {
    if (widget.currentDisplay == kAllDisplayValue) {
      return '全部屏幕';
    }
    final idx = widget.currentDisplay < 0 ? 0 : widget.currentDisplay;
    return '显示器 ${idx + 1}';
  }

  String _displayItemLabel(int index) {
    if (index == kAllDisplayValue) {
      return '全部屏幕';
    }
    final normalized = index < 0 ? 0 : index;
    if (normalized < widget.displayLabels.length) {
      final raw = widget.displayLabels[normalized].trim();
      if (raw.isNotEmpty) return raw;
    }
    return '显示器 ${normalized + 1}';
  }

  void _handleNextDisplay() {
    if (widget.displayCount <= 1) return;
    if (widget.onNextDisplay != null) {
      widget.onNextDisplay!();
      return;
    }
    if (widget.onSelectDisplay != null) {
      final count = widget.displayCount;
      final next = widget.currentDisplay == kAllDisplayValue
          ? 0
          : (widget.currentDisplay + 1) % count;
      widget.onSelectDisplay!(next);
    }
  }

  double _computeSubmenuVerticalShift(_ControlSubmenuId id) {
    final rowBox =
        _rowKeys[id]?.currentContext?.findRenderObject() as RenderBox?;
    final media = MediaQuery.maybeOf(context);
    final screenSize = media?.size ?? const Size(1280, 720);

    var verticalShift = 0.0;
    if (rowBox != null && rowBox.hasSize) {
      final rowTop = rowBox.localToGlobal(Offset.zero).dy;
      final estimatedH =
          math.min(_estimateSubmenuHeight(id), screenSize.height - 16.0);
      if (rowTop + estimatedH > screenSize.height - 8.0) {
        verticalShift = (screenSize.height - 8.0) - (rowTop + estimatedH);
        if (rowTop + verticalShift < 8.0) {
          verticalShift = 8.0 - rowTop;
        }
      }
    }
    return verticalShift;
  }

  Rect? _currentSubmenuGlobalRect() {
    final box =
        _submenuCardKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  bool _isInActiveSafeTriangle(Offset point) {
    final active = _activeSubmenu;
    final apex = _safeTriangleApex;
    if (active == null || apex == null) return false;
    final subRect = _currentSubmenuGlobalRect();
    if (subRect == null) return false;
    return DeskLinkControlCenterPanel.isPointInHoverSafeTriangle(
      point: point,
      apex: apex,
      submenuRect: subRect,
      submenuOnRight: _openOnRight,
    );
  }

  void _cancelSafeGraceTimer() {
    _safeGraceTimer?.cancel();
    _safeGraceTimer = null;
    _pendingSafeGraceAction = null;
  }

  void _scheduleSafeGraceAction(VoidCallback action) {
    _hoverCloseTimer?.cancel();
    _safeGraceTimer?.cancel();
    _pendingSafeGraceAction = action;
    _safeGraceTimer = Timer(_hoverGraceDuration, () {
      _safeGraceTimer = null;
      final pending = _pendingSafeGraceAction;
      _pendingSafeGraceAction = null;
      if (!mounted) return;
      pending?.call();
    });
  }

  void _handleMainMenuPointerHover(PointerHoverEvent event) {
    final pos = event.position;
    if (_activeSubmenu == null || _hoveredMainSubmenuRow == _activeSubmenu) {
      _safeTriangleApex = pos;
      return;
    }
    if (_isInActiveSafeTriangle(pos)) {
      if (_pendingSafeGraceAction != null) {
        final movingToward =
            _openOnRight ? event.delta.dx > 0.35 : event.delta.dx < -0.35;
        if (movingToward) {
          _scheduleSafeGraceAction(_pendingSafeGraceAction!);
        }
      }
      return;
    }
    _safeTriangleApex = pos;
    final pending = _pendingSafeGraceAction;
    if (pending != null) {
      _cancelSafeGraceTimer();
      pending();
    }
  }

  void _openSubmenu(_ControlSubmenuId id) {
    _hoverCloseTimer?.cancel();
    _cancelSafeGraceTimer();
    final panelBox =
        _panelKey.currentContext?.findRenderObject() as RenderBox?;
    final media = MediaQuery.maybeOf(context);
    final screenSize = media?.size ?? const Size(1280, 720);
    final submenuW = _submenuWidthFor(id);

    var openRight = false;
    if (panelBox != null && panelBox.hasSize) {
      final panelLeft = panelBox.localToGlobal(Offset.zero).dx;
      if (panelLeft < submenuW + _submenuGap + 8.0 &&
          panelLeft + _mainWidth + _submenuGap + submenuW + 8.0 <=
              screenSize.width) {
        openRight = true;
      }
    }

    final verticalShift = _computeSubmenuVerticalShift(id);

    setState(() {
      _activeSubmenu = id;
      _openOnRight = openRight;
      _submenuVerticalShift = verticalShift;
    });
    if (!_portalController.isShowing) {
      _portalController.show();
    }
  }

  void _closeSubmenuNow() {
    _hoverCloseTimer?.cancel();
    _cancelSafeGraceTimer();
    if (_activeSubmenu == null) return;
    setState(() {
      _activeSubmenu = null;
      _hoveringSubmenu = false;
      _safeTriangleApex = null;
    });
    if (_portalController.isShowing) {
      _portalController.hide();
    }
  }

  void _scheduleSubmenuClose() {
    _hoverCloseTimer?.cancel();
    _hoverCloseTimer = Timer(_hoverGraceDuration, () {
      if (!mounted) return;
      if (!_hoveringSubmenu && _hoveredMainSubmenuRow == null) {
        _closeSubmenuNow();
      }
    });
  }

  double _estimateSubmenuHeight(_ControlSubmenuId id) {
    if (id == _ControlSubmenuId.quality) {
      final hasRelay = widget.onToggleForceRelay != null;
      final dividers = hasRelay ? 3 : 2;
      var height = 10 * _submenuRowHeight + dividers * 9.0 + 14.0;
      if (widget.onSelectQuality != null && widget.onSelectTargetFps != null) {
        height += 63;
      }
      if (_customQualityExpanded) {
        height += _qualityCustomSliderHeight;
      }
      if (hasRelay) {
        height += _qualityRelayRowHeight;
      }
      return height;
    }
    if (id == _ControlSubmenuId.display) {
      final hasMulti = widget.displayCount > 1;
      final items = hasMulti ? widget.displayCount + 1 : 1;
      final dividers = hasMulti ? 2 : 0;
      return items * _submenuRowHeight +
          dividers * 9.0 +
          (hasMulti ? _displayPreviewSectionHeight : 0.0) +
          14.0;
    }
    final (int items, int dividers) = switch (id) {
      _ControlSubmenuId.display => (1, 0),
      _ControlSubmenuId.resolution => (
          3 + _normalizedSupportedResolutions().length,
          _normalizedSupportedResolutions().isNotEmpty ? 1 : 0,
        ),
      _ControlSubmenuId.quality => (10, 2),
      _ControlSubmenuId.window => (4, 1),
      _ControlSubmenuId.audio => (2, 0),
      _ControlSubmenuId.security => (widget.canSendCtrlAltDel ? 2 : 1, 0),
      _ControlSubmenuId.peripherals => (2, 0),
      _ControlSubmenuId.tools => (2, 0),
    };
    return items * _submenuRowHeight + dividers * 9.0 + 14.0;
  }

  List<Widget> _buildSubmenuChildren(_ControlSubmenuId id) {
    switch (id) {
      case _ControlSubmenuId.display:
        final safeCount = widget.displayCount > 0 ? widget.displayCount : 1;
        return [
          if (safeCount > 1) ...[
            _MultiDisplayLayoutPreview(
              key: const ValueKey('desklink-cc-display-layout-preview'),
              displayCount: safeCount,
              currentDisplay: widget.currentDisplay,
              displayLabels: widget.displayLabels,
              displayBounds: widget.displayBounds,
              onSelectDisplay: widget.onSelectDisplay,
            ),
            const _MenuHairlineDivider(),
          ],
          for (int i = 0; i < safeCount; i++)
            _SubmenuItemRow(
              label: _displayItemLabel(i),
              selected: widget.currentDisplay == i,
              onTap: widget.onSelectDisplay == null
                  ? null
                  : () => widget.onSelectDisplay!(i),
            ),
          if (safeCount > 1) ...[
            const _MenuHairlineDivider(),
            _SubmenuItemRow(
              label: '全部屏幕',
              selected: widget.currentDisplay == kAllDisplayValue,
              onTap: widget.onSelectDisplay == null
                  ? null
                  : () => widget.onSelectDisplay!(kAllDisplayValue),
            ),
          ],
        ];
      case _ControlSubmenuId.resolution:
        final current = widget.currentResolution;
        final fitLocal = widget.fitLocalResolution;
        final original = widget.originalResolution;
        final presets = _normalizedSupportedResolutions();
        final canSelect = widget.onSelectResolution != null &&
            widget.currentDisplay != kAllDisplayValue;
        final isFitLocalSelected = current != null &&
            fitLocal != null &&
            current.matches(fitLocal.width, fitLocal.height);
        final canRestoreOriginal = canSelect &&
            original != null &&
            (current == null ||
                !current.matches(original.width, original.height));
        return [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Text(
              '远端 ${current?.dimensionsText ?? '待确认'} · 本地 ${widget.viewStyle == kRemoteViewStyleAdaptive ? '适应窗口' : widget.viewStyle == kRemoteViewStyleOriginal ? '原始比例' : '自定义缩放'}',
              style: DeskLinkTypeScale.caption(context,
                  color: DeskLinkTheme.textMuted(context), tabular: true),
            ),
          ),
          _SubmenuItemRow(
            label: '匹配本机窗口/屏幕分辨率',
            trailingText: fitLocal?.dimensionsText,
            leadingIcon: Icons.fit_screen_outlined,
            selected: isFitLocalSelected,
            onTap: canSelect && fitLocal != null
                ? () =>
                    widget.onSelectResolution!(fitLocal.width, fitLocal.height)
                : null,
          ),
          _SubmenuItemRow(
            label: '恢复初始分辨率',
            trailingText: original?.dimensionsText,
            leadingIcon: Icons.settings_backup_restore_rounded,
            onTap: canRestoreOriginal
                ? () => widget.onSelectResolution!(
                    original.width, original.height)
                : null,
          ),
          if (presets.isNotEmpty) const _MenuHairlineDivider(),
          for (final opt in presets)
            _SubmenuItemRow(
              label: opt.displayLabel,
              selected:
                  current != null && current.matches(opt.width, opt.height),
              useDotIndicator: true,
              onTap: canSelect
                  ? () => widget.onSelectResolution!(opt.width, opt.height)
                  : null,
            ),
        ];
      case _ControlSubmenuId.quality:
        final canTapCustom =
            widget.onSelectQuality != null || widget.onSelectCustomQuality != null;
        final canToggleTrueColor =
            widget.onToggleTrueColor != null && widget.trueColorSupported;
        return [
          if (widget.onSelectQuality != null && widget.onSelectTargetFps != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7),
              child: DeskLinkQualityPresets(
                quality: widget.imageQuality,
                targetFps: widget.targetFps,
                trueColor: widget.trueColor,
                supportsTrueColor: widget.trueColorSupported,
                onQuality: widget.onSelectQuality!,
                onFps: widget.onSelectTargetFps!,
                onTrueColor: widget.onToggleTrueColor,
              ),
            ),
            const _MenuHairlineDivider(),
          ],
          _SubmenuItemRow(
            label: '自动（均衡）',
            selected: widget.imageQuality == kRemoteImageQualityBalanced,
            useDotIndicator: true,
            onTap: widget.onSelectQuality == null
                ? null
                : () => widget.onSelectQuality!(kRemoteImageQualityBalanced),
          ),
          _SubmenuItemRow(
            label: '原画（高画质）',
            selected: widget.imageQuality == kRemoteImageQualityBest,
            useDotIndicator: true,
            onTap: widget.onSelectQuality == null
                ? null
                : () => widget.onSelectQuality!(kRemoteImageQualityBest),
          ),
          _SubmenuItemRow(
            label: '流畅（低延迟）',
            selected: widget.imageQuality == kRemoteImageQualityLow,
            useDotIndicator: true,
            onTap: widget.onSelectQuality == null
                ? null
                : () => widget.onSelectQuality!(kRemoteImageQualityLow),
          ),
          _SubmenuItemRow(
            label: '自定义',
            selected: widget.imageQuality == kRemoteImageQualityCustom,
            useDotIndicator: true,
            trailingText: '$_draftCustomQuality%',
            trailingIcon: _customQualityExpanded
                ? Icons.keyboard_arrow_down_rounded
                : Icons.chevron_right_rounded,
            onTap: !canTapCustom
                ? null
                : () {
                    final nextExpanded =
                        widget.imageQuality == kRemoteImageQualityCustom
                            ? !_customQualityExpanded
                            : true;
                    setState(() {
                      _customQualityExpanded = nextExpanded;
                      _submenuVerticalShift =
                          _computeSubmenuVerticalShift(_ControlSubmenuId.quality);
                    });
                    if (widget.imageQuality != kRemoteImageQualityCustom) {
                      if (widget.onSelectQuality != null) {
                        widget.onSelectQuality!(kRemoteImageQualityCustom);
                      } else {
                        widget.onSelectCustomQuality?.call(_draftCustomQuality);
                      }
                    }
                  },
          ),
          if (_customQualityExpanded)
            _QualityCustomSliderSection(
              height: _qualityCustomSliderHeight,
              value: _draftCustomQuality,
              enabled: widget.onSelectCustomQuality != null,
              onChanged: (next) {
                setState(() => _draftCustomQuality = next);
                if (_lastEmittedCustomQuality != next) {
                  _lastEmittedCustomQuality = next;
                  widget.onSelectCustomQuality?.call(next);
                }
              },
              onSelectPreset: (preset) {
                setState(() => _draftCustomQuality = preset);
                _lastEmittedCustomQuality = preset;
                widget.onSelectCustomQuality?.call(preset);
              },
            ),
          const _MenuHairlineDivider(),
          for (final fps in const [120, 90, 60, 30])
            _SubmenuItemRow(
              label: '$fps 帧',
              selected: widget.targetFps == fps,
              useDotIndicator: true,
              onTap: widget.onSelectTargetFps == null
                  ? null
                  : () => widget.onSelectTargetFps!(fps),
            ),
          const _MenuHairlineDivider(),
          _SubmenuItemRow(
            label: '真彩 (4:4:4)',
            selected: widget.trueColor,
            useDotIndicator: true,
            onTap: canToggleTrueColor
                ? () => widget.onToggleTrueColor!(true)
                : null,
          ),
          _SubmenuItemRow(
            label: '常规色彩',
            selected: !widget.trueColor,
            useDotIndicator: true,
            onTap: widget.onToggleTrueColor == null
                ? null
                : () => widget.onToggleTrueColor!(false),
          ),
          if (widget.onToggleForceRelay != null) ...[
            const _MenuHairlineDivider(),
            _QualityRelaySubmenuRow(
              selected: widget.forceAlwaysRelay,
              onTap: () => widget.onToggleForceRelay!(!widget.forceAlwaysRelay),
            ),
          ],
        ];
      case _ControlSubmenuId.window:
        return [
          _SubmenuItemRow(
            label: '自适应',
            selected: widget.viewStyle == kRemoteViewStyleAdaptive,
            onTap: widget.onSelectViewStyle == null
                ? null
                : () => widget.onSelectViewStyle!(kRemoteViewStyleAdaptive),
          ),
          _SubmenuItemRow(
            label: '原始比例',
            selected: widget.viewStyle == kRemoteViewStyleOriginal,
            onTap: widget.onSelectViewStyle == null
                ? null
                : () => widget.onSelectViewStyle!(kRemoteViewStyleOriginal),
          ),
          const _MenuHairlineDivider(),
          _SubmenuItemRow(
            label: '指针随画面缩放',
            selected: widget.zoomCursor,
            onTap: widget.onToggleZoomCursor == null
                ? null
                : () => widget.onToggleZoomCursor!(!widget.zoomCursor),
          ),
          _SubmenuItemRow(
            label: '连接统计浮窗',
            selected: widget.showMetrics,
            onTap: widget.onToggleMetrics == null
                ? null
                : () => widget.onToggleMetrics!(!widget.showMetrics),
          ),
        ];
      case _ControlSubmenuId.audio:
        return [
          _SubmenuItemRow(
            label: '开启远程声音',
            selected: !widget.audioMuted,
            onTap: widget.onToggleAudioMute == null
                ? null
                : () {
                    if (widget.audioMuted) {
                      widget.onToggleAudioMute!();
                    }
                  },
          ),
          _SubmenuItemRow(
            label: '静音',
            selected: widget.audioMuted,
            onTap: widget.onToggleAudioMute == null
                ? null
                : () {
                    if (!widget.audioMuted) {
                      widget.onToggleAudioMute!();
                    }
                  },
          ),
        ];
      case _ControlSubmenuId.security:
        return [
          _SubmenuItemRow(
            label: '锁定远程屏幕',
            leadingIcon: Icons.lock_outline_rounded,
            onTap: widget.onLockScreen,
          ),
          if (widget.canSendCtrlAltDel)
            _SubmenuItemRow(
              label: '发送 Ctrl+Alt+Del',
              leadingIcon: Icons.security_rounded,
              onTap: widget.onSendCtrlAltDel,
            ),
        ];
      case _ControlSubmenuId.peripherals:
        return [
          _SubmenuItemRow(
            label: '粘贴文本输入',
            leadingIcon: Icons.content_paste_go_rounded,
            onTap: widget.onSendClipboardText,
          ),
          _SubmenuItemRow(
            label: '刷新画面',
            leadingIcon: Icons.refresh_rounded,
            onTap: widget.onRefreshVideo,
          ),
        ];
      case _ControlSubmenuId.tools:
        return [
          _SubmenuItemRow(
            label: '文件传输',
            leadingIcon: Icons.folder_open_outlined,
            onTap: widget.onOpenFileTransfer,
          ),
          _SubmenuItemRow(
            label: '远程终端',
            leadingIcon: Icons.terminal_rounded,
            onTap: widget.onOpenTerminal,
          ),
        ];
    }
  }

  Widget _buildSubmenuRow({
    required _ControlSubmenuId id,
    required IconData icon,
    required String label,
    bool enabled = true,
  }) {
    final isOpen = enabled && _activeSubmenu == id;
    return CompositedTransformTarget(
      link: _rowLinks[id]!,
      child: _ControlMenuRow(
        key: _rowKeys[id],
        icon: icon,
        label: label,
        hasSubmenu: true,
        enabled: enabled,
        active: isOpen,
        onHoverChanged: (hovering, pos) {
          if (!enabled) {
            if (hovering) {
              _hoveredMainSubmenuRow = null;
              if (_activeSubmenu != null && _isInActiveSafeTriangle(pos)) {
                _scheduleSafeGraceAction(() {
                  if (!_hoveringSubmenu && _hoveredMainSubmenuRow == null) {
                    _closeSubmenuNow();
                  }
                });
              } else {
                _closeSubmenuNow();
              }
            }
            return;
          }
          if (hovering) {
            _hoveredMainSubmenuRow = id;
            if (_activeSubmenu == null || _activeSubmenu == id) {
              _safeTriangleApex = pos;
              _openSubmenu(id);
            } else if (_isInActiveSafeTriangle(pos)) {
              _scheduleSafeGraceAction(() {
                if (_hoveredMainSubmenuRow == id && !_hoveringSubmenu) {
                  _safeTriangleApex = pos;
                  _openSubmenu(id);
                }
              });
            } else {
              _safeTriangleApex = pos;
              _openSubmenu(id);
            }
          } else {
            if (_hoveredMainSubmenuRow == id) {
              _hoveredMainSubmenuRow = null;
            }
            _scheduleSubmenuClose();
          }
        },
        onTap: !enabled
            ? null
            : () {
                if (_activeSubmenu == id) {
                  _closeSubmenuNow();
                } else {
                  _openSubmenu(id);
                }
              },
      ),
    );
  }

  Widget _buildSubmenuOverlay(BuildContext context) {
    final activeId = _activeSubmenu;
    if (activeId == null) {
      return const SizedBox.shrink();
    }
    final isDark = DeskLinkTheme.isDark(context);
    final link = _rowLinks[activeId]!;
    final children = _buildSubmenuChildren(activeId);
    final screenHeight = MediaQuery.maybeOf(context)?.size.height ?? 720.0;
    final maxScrollHeight = math.max(120.0, screenHeight - 30.0);

    final card = Material(
      color: Colors.transparent,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: KeyedSubtree(
          key: _submenuCardKey,
          child: Container(
            key: ValueKey('desklink-cc-submenu-${activeId.name}'),
            width: _submenuWidthFor(activeId),
            padding: const EdgeInsets.symmetric(vertical: 6),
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
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxScrollHeight),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final animatedCard = _SubmenuTransition(
      key: ValueKey('desklink-cc-submenu-anim-${activeId.name}'),
      openOnRight: _openOnRight,
      child: card,
    );

    final follower = UnconstrainedBox(
      alignment: Alignment.topLeft,
      child: MouseRegion(
        onEnter: (_) {
          _hoverCloseTimer?.cancel();
          _cancelSafeGraceTimer();
          _hoveringSubmenu = true;
        },
        onExit: (_) {
          _hoveringSubmenu = false;
          _scheduleSubmenuClose();
        },
        child: Padding(
          // Transparent hover bridge across the 8px gap so diagonal pointer
          // movement from the main menu row into the submenu never closes it.
          padding: _openOnRight
              ? const EdgeInsets.only(left: _submenuGap)
              : const EdgeInsets.only(right: _submenuGap),
          child: animatedCard,
        ),
      ),
    );

    return Positioned.fill(
      child: Stack(
        children: [
          CompositedTransformFollower(
            link: link,
            showWhenUnlinked: false,
            targetAnchor:
                _openOnRight ? Alignment.topRight : Alignment.topLeft,
            followerAnchor:
                _openOnRight ? Alignment.topLeft : Alignment.topRight,
            offset: Offset(0, _submenuVerticalShift),
            child: follower,
          ),
        ],
      ),
    );
  }

  void _handleNonSubmenuHover(bool hovering, Offset pos) {
    if (!hovering) {
      if (_activeSubmenu != null && _safeGraceTimer == null) {
        _scheduleSubmenuClose();
      }
      return;
    }
    _hoveredMainSubmenuRow = null;
    if (_activeSubmenu == null) return;
    if (_isInActiveSafeTriangle(pos)) {
      _scheduleSafeGraceAction(() {
        if (!_hoveringSubmenu && _hoveredMainSubmenuRow == null) {
          _closeSubmenuNow();
        }
      });
    } else {
      _closeSubmenuNow();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final canCycleDisplay = widget.displayCount > 1;

    return OverlayPortal(
      controller: _portalController,
      overlayChildBuilder: _buildSubmenuOverlay,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerHover: _handleMainMenuPointerHover,
          child: Material(
            color: Colors.transparent,
            child: Container(
              key: _panelKey,
              width: _mainWidth,
              padding: const EdgeInsets.symmetric(vertical: 6),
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
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildSubmenuRow(
                      id: _ControlSubmenuId.display,
                      icon: Icons.desktop_windows_outlined,
                      label: _currentDisplayCompactLabel(),
                    ),
                    _ControlMenuRow(
                      icon: Icons.flip_to_front_outlined,
                      label: '切换下一个屏幕',
                      trailingHint: 'Ctrl+Alt+→',
                      enabled: canCycleDisplay,
                      onHoverChanged: _handleNonSubmenuHover,
                      onTap: canCycleDisplay ? _handleNextDisplay : null,
                    ),
                    _buildSubmenuRow(
                      id: _ControlSubmenuId.resolution,
                      icon: Icons.aspect_ratio_rounded,
                      label: '远程分辨率',
                      enabled: _canOpenResolutionSubmenu,
                    ),
                    _buildSubmenuRow(
                      id: _ControlSubmenuId.quality,
                      icon: Icons.photo_size_select_actual_outlined,
                      label: '画质',
                    ),
                    _buildSubmenuRow(
                      id: _ControlSubmenuId.window,
                      icon: Icons.web_asset_outlined,
                      label: '窗口',
                    ),
                    _buildSubmenuRow(
                      id: _ControlSubmenuId.audio,
                      icon: Icons.volume_up_outlined,
                      label: '声音',
                    ),
                    _buildSubmenuRow(
                      id: _ControlSubmenuId.security,
                      icon: Icons.verified_user_outlined,
                      label: '安全',
                    ),
                    _buildSubmenuRow(
                      id: _ControlSubmenuId.peripherals,
                      icon: Icons.usb_rounded,
                      label: '外设',
                    ),
                    _buildSubmenuRow(
                      id: _ControlSubmenuId.tools,
                      icon: Icons.view_in_ar_outlined,
                      label: '工具',
                    ),
                    _ControlMenuRow(
                      icon: widget.isFullscreen
                          ? Icons.fullscreen_exit_rounded
                          : Icons.fullscreen_rounded,
                      label: widget.isFullscreen ? '退出全屏' : '全屏',
                      trailingHint: 'Ctrl+Alt+F',
                      onHoverChanged: _handleNonSubmenuHover,
                      onTap: widget.onToggleFullscreen,
                    ),
                    const _MenuHairlineDivider(),
                    _ControlMenuRow(
                      icon: Icons.exit_to_app_rounded,
                      label: '退出远控',
                      isDanger: true,
                      onHoverChanged: _handleNonSubmenuHover,
                      onTap: widget.onDisconnect,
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

class _SubmenuTransition extends StatefulWidget {
  final bool openOnRight;
  final Widget child;

  const _SubmenuTransition({
    super.key,
    required this.openOnRight,
    required this.child,
  });

  @override
  State<_SubmenuTransition> createState() => _SubmenuTransitionState();
}

class _SubmenuTransitionState extends State<_SubmenuTransition>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 140),
    )..forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller.duration = DeskLinkMotion.effectiveDuration(
      context,
      const Duration(milliseconds: 140),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      return widget.child;
    }
    final curved = CurvedAnimation(
      parent: _controller,
      curve: DeskLinkMotion.easeOut,
    );
    final slide = Tween<Offset>(
      begin: Offset(widget.openOnRight ? -0.05 : 0.05, 0.0),
      end: Offset.zero,
    ).animate(curved);
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: slide,
        child: widget.child,
      ),
    );
  }
}

class _MultiDisplayLayoutPreview extends StatefulWidget {
  final int displayCount;
  final int currentDisplay;
  final List<String> displayLabels;
  final List<Rect> displayBounds;
  final ValueChanged<int>? onSelectDisplay;

  const _MultiDisplayLayoutPreview({
    super.key,
    required this.displayCount,
    required this.currentDisplay,
    required this.displayLabels,
    required this.displayBounds,
    this.onSelectDisplay,
  });

  @override
  State<_MultiDisplayLayoutPreview> createState() =>
      _MultiDisplayLayoutPreviewState();
}

class _MultiDisplayLayoutPreviewState
    extends State<_MultiDisplayLayoutPreview> {
  int? _hoveredIndex;

  static final RegExp _resPattern = RegExp(r'(\d{3,5})\s*[x×]\s*(\d{3,5})');

  List<Rect> _resolveDisplayRects() {
    final count = widget.displayCount;
    if (widget.displayBounds.length >= count) {
      final candidate = widget.displayBounds.take(count).toList(growable: false);
      if (candidate.every((r) => r.width > 0 && r.height > 0)) {
        return candidate;
      }
    }

    // Graceful grid fallback preserving any parsed aspect ratios from labels.
    final sizes = List<Size>.generate(count, (i) {
      if (i < widget.displayLabels.length) {
        final match = _resPattern.firstMatch(widget.displayLabels[i]);
        if (match != null) {
          final w = double.tryParse(match.group(1)!) ?? 1920;
          final h = double.tryParse(match.group(2)!) ?? 1080;
          if (w > 0 && h > 0) return Size(w, h);
        }
      }
      return const Size(1920, 1080);
    }, growable: false);

    final cols = count <= 3 ? count : 2;
    const gapX = 140.0;
    const gapY = 140.0;
    final rects = <Rect>[];
    var cursorY = 0.0;
    for (var start = 0; start < count; start += cols) {
      final rowEnd = math.min(count, start + cols);
      var rowMaxH = 0.0;
      for (var i = start; i < rowEnd; i++) {
        rowMaxH = math.max(rowMaxH, sizes[i].height);
      }
      var cursorX = 0.0;
      for (var i = start; i < rowEnd; i++) {
        final s = sizes[i];
        final top = cursorY + (rowMaxH - s.height) * 0.5;
        rects.add(Rect.fromLTWH(cursorX, top, s.width, s.height));
        cursorX += s.width + gapX;
      }
      cursorY += rowMaxH + gapY;
    }
    return rects;
  }

  @override
  Widget build(BuildContext context) {
    final rects = _resolveDisplayRects();
    var minL = rects.first.left;
    var minT = rects.first.top;
    var maxR = rects.first.right;
    var maxB = rects.first.bottom;
    for (final r in rects.skip(1)) {
      minL = math.min(minL, r.left);
      minT = math.min(minT, r.top);
      maxR = math.max(maxR, r.right);
      maxB = math.max(maxB, r.bottom);
    }
    final unionW = math.max(1.0, maxR - minL);
    final unionH = math.max(1.0, maxB - minT);

    const previewOuterHeight = 76.0;
    const padH = 12.0;
    const padV = 6.0;
    final accent = DeskLinkTheme.actionBlue(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(padH, 4, padH, 4),
      child: Container(
        height: previewOuterHeight,
        decoration: BoxDecoration(
          color: DeskLinkTheme.subtleColor(context),
          borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
          border: Border.all(
            color: DeskLinkTheme.hairlineColor(context),
            width: 0.75,
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: padV),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final availW = math.max(40.0, constraints.maxWidth);
            final availH = math.max(24.0, constraints.maxHeight);
            final scale = math.min(availW / unionW, availH / unionH);
            final drawnW = unionW * scale;
            final drawnH = unionH * scale;
            final offsetX = (availW - drawnW) / 2;
            final offsetY = (availH - drawnH) / 2;

            return Stack(
              children: [
                for (var i = 0; i < rects.length; i++)
                  Positioned(
                    left: offsetX + (rects[i].left - minL) * scale,
                    top: offsetY + (rects[i].top - minT) * scale,
                    width: math.max(18.0, rects[i].width * scale),
                    height: math.max(14.0, rects[i].height * scale),
                    child: _buildMonitorBox(
                      context,
                      index: i,
                      accent: accent,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildMonitorBox(
    BuildContext context, {
    required int index,
    required Color accent,
  }) {
    final isSelected = widget.currentDisplay == index ||
        widget.currentDisplay == kAllDisplayValue;
    final isHovered = _hoveredIndex == index;
    final bg = isSelected
        ? DeskLinkTheme.accentSoftBg(context)
        : (isHovered
            ? DeskLinkTheme.glassHoverFill(context)
            : DeskLinkTheme.cardColor(context));
    final border = isSelected
        ? accent
        : (isHovered
            ? accent.withOpacity(0.55)
            : DeskLinkTheme.borderColor(context));

    return MouseRegion(
      cursor: widget.onSelectDisplay != null
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      onEnter: (_) => setState(() => _hoveredIndex = index),
      onExit: (_) {
        if (_hoveredIndex == index) {
          setState(() => _hoveredIndex = null);
        }
      },
      child: GestureDetector(
        key: ValueKey('desklink-cc-display-preview-box-$index'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onSelectDisplay == null
            ? null
            : () => widget.onSelectDisplay!(index),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: border,
              width: isSelected ? 1.5 : 1.0,
            ),
          ),
          child: Text(
            '${index + 1}',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: isSelected ? accent : DeskLinkTheme.textPrimary(context),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuHairlineDivider extends StatelessWidget {
  const _MenuHairlineDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 1,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      color: DeskLinkTheme.hairlineColor(context),
    );
  }
}

class _ControlMenuRow extends StatefulWidget {
  final IconData icon;
  final String label;
  final bool hasSubmenu;
  final String? trailingHint;
  final bool active;
  final bool enabled;
  final bool isDanger;
  final void Function(bool hovering, Offset globalPos)? onHoverChanged;
  final VoidCallback? onTap;

  const _ControlMenuRow({
    super.key,
    required this.icon,
    required this.label,
    this.hasSubmenu = false,
    this.trailingHint,
    this.active = false,
    this.enabled = true,
    this.isDanger = false,
    this.onHoverChanged,
    this.onTap,
  });

  @override
  State<_ControlMenuRow> createState() => _ControlMenuRowState();
}

class _ControlMenuRowState extends State<_ControlMenuRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final highlighted = widget.enabled && (_hovered || widget.active);
    final bg = highlighted
        ? DeskLinkTheme.glassHoverFill(context)
        : Colors.transparent;
    final Color iconColor;
    final Color labelColor;

    if (!widget.enabled) {
      iconColor = DeskLinkTheme.textMuted(context);
      labelColor = DeskLinkTheme.textMuted(context);
    } else if (widget.isDanger) {
      iconColor = DeskLinkTheme.dangerAccent(context);
      labelColor = DeskLinkTheme.dangerAccent(context);
    } else {
      iconColor = DeskLinkTheme.textSecondary(context);
      labelColor = DeskLinkTheme.textPrimary(context);
    }

    return MouseRegion(
      cursor: widget.enabled && widget.onTap != null
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      onEnter: (e) {
        if (!_hovered) setState(() => _hovered = true);
        widget.onHoverChanged?.call(true, e.position);
      },
      onExit: (e) {
        if (_hovered) setState(() => _hovered = false);
        widget.onHoverChanged?.call(false, e.position);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? widget.onTap : null,
        child: Container(
          height: _DeskLinkControlCenterPanelState._rowHeight,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          color: bg,
          child: Row(
            children: [
              Icon(widget.icon, size: 17, color: iconColor),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w400,
                    color: labelColor,
                  ),
                ),
              ),
              if (widget.trailingHint != null) ...[
                const SizedBox(width: 8),
                Text(
                  widget.trailingHint!,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w400,
                    color: widget.enabled
                        ? DeskLinkTheme.textMuted(context)
                        : DeskLinkTheme.textMuted(context).withOpacity(0.55),
                  ),
                ),
              ] else if (widget.hasSubmenu) ...[
                const SizedBox(width: 6),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 17,
                  color: DeskLinkTheme.textMuted(context),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SubmenuItemRow extends StatefulWidget {
  final String label;
  final bool selected;
  final bool useDotIndicator;
  final IconData? leadingIcon;
  final String? trailingText;
  final IconData? trailingIcon;
  final VoidCallback? onTap;

  const _SubmenuItemRow({
    required this.label,
    this.selected = false,
    this.useDotIndicator = false,
    this.leadingIcon,
    this.trailingText,
    this.trailingIcon,
    this.onTap,
  });

  @override
  State<_SubmenuItemRow> createState() => _SubmenuItemRowState();
}

class _SubmenuItemRowState extends State<_SubmenuItemRow> {
  bool _hovered = false;
  bool _tapFlash = false;
  Timer? _flashTimer;

  @override
  void dispose() {
    _flashTimer?.cancel();
    super.dispose();
  }

  void _handleTap() {
    if (widget.onTap == null) return;
    _flashTimer?.cancel();
    setState(() => _tapFlash = true);
    _flashTimer = Timer(const Duration(milliseconds: 180), () {
      if (mounted) {
        setState(() => _tapFlash = false);
      }
    });
    widget.onTap!();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final accent = DeskLinkTheme.actionBlue(context);
    final highlightedSelection = enabled && (widget.selected || _tapFlash);
    final bg = !enabled
        ? Colors.transparent
        : (_hovered
            ? DeskLinkTheme.glassHoverFill(context)
            : (highlightedSelection
                ? DeskLinkTheme.accentSoftBg(context)
                : Colors.transparent));
    final fg = !enabled
        ? DeskLinkTheme.textMuted(context)
        : (highlightedSelection ? accent : DeskLinkTheme.textPrimary(context));

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? _handleTap : null,
        child: Container(
          height: _DeskLinkControlCenterPanelState._submenuRowHeight,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          color: bg,
          child: Row(
            children: [
              if (widget.leadingIcon != null) ...[
                Icon(
                  widget.leadingIcon,
                  size: 16,
                  color: !enabled
                      ? DeskLinkTheme.textMuted(context)
                      : (highlightedSelection
                          ? accent
                          : DeskLinkTheme.textSecondary(context)),
                ),
                const SizedBox(width: 9),
              ] else ...[
                SizedBox(
                  width: 18,
                  child: highlightedSelection
                      ? Icon(
                          Icons.check_rounded,
                          size: 16,
                          color: accent,
                        )
                      : null,
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: highlightedSelection
                        ? FontWeight.w600
                        : FontWeight.w400,
                    color: fg,
                  ),
                ),
              ),
              if (widget.leadingIcon != null && highlightedSelection) ...[
                const SizedBox(width: 4),
                Icon(
                  Icons.check_rounded,
                  size: 15,
                  color: accent,
                ),
              ],
              if (widget.trailingText != null) ...[
                const SizedBox(width: 6),
                Text(
                  widget.trailingText!,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w400,
                    color: DeskLinkTheme.textMuted(context),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
              if (widget.trailingIcon != null) ...[
                const SizedBox(width: 2),
                Icon(
                  widget.trailingIcon,
                  size: 16,
                  color: enabled
                      ? DeskLinkTheme.textMuted(context)
                      : DeskLinkTheme.textMuted(context).withOpacity(0.5),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _QualityCustomSliderSection extends StatelessWidget {
  final double height;
  final int value;
  final bool enabled;
  final ValueChanged<int> onChanged;
  final ValueChanged<int> onSelectPreset;

  const _QualityCustomSliderSection({
    required this.height,
    required this.value,
    required this.enabled,
    required this.onChanged,
    required this.onSelectPreset,
  });

  @override
  Widget build(BuildContext context) {
    final clamped = value.clamp(10, 100);
    final activeTrack = enabled
        ? DeskLinkTheme.textPrimary(context)
        : DeskLinkTheme.textMuted(context);
    return Container(
      height: height,
      padding: const EdgeInsets.fromLTRB(32, 2, 14, 8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 26,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3.0,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.0),
                overlayShape:
                    const RoundSliderOverlayShape(overlayRadius: 10.0),
                activeTrackColor: activeTrack,
                inactiveTrackColor: DeskLinkTheme.borderColor(context),
                thumbColor: activeTrack,
                trackShape: const RectangularSliderTrackShape(),
              ),
              child: Slider(
                value: clamped.toDouble(),
                min: 10,
                max: 100,
                divisions: 18,
                onChanged: enabled
                    ? (v) {
                        final rounded = ((v / 5).round() * 5).clamp(10, 100);
                        onChanged(rounded);
                      }
                    : null,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              for (var i = 0; i < 3; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: _QualityPresetChip(
                    value: const [50, 75, 100][i],
                    selected: clamped == const [50, 75, 100][i],
                    enabled: enabled,
                    onTap: () => onSelectPreset(const [50, 75, 100][i]),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _QualityPresetChip extends StatefulWidget {
  final int value;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  const _QualityPresetChip({
    required this.value,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  @override
  State<_QualityPresetChip> createState() => _QualityPresetChipState();
}

class _QualityPresetChipState extends State<_QualityPresetChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final accent = DeskLinkTheme.actionBlue(context);
    final bg = widget.selected
        ? accent
        : (_hovered && widget.enabled
            ? DeskLinkTheme.glassHoverFill(context)
            : DeskLinkTheme.subtleColor(context));
    final fg = !widget.enabled
        ? DeskLinkTheme.textMuted(context)
        : (widget.selected
            ? Colors.white
            : DeskLinkTheme.textSecondary(context));

    return MouseRegion(
      cursor: widget.enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? widget.onTap : null,
        child: Container(
          height: 24,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            '${widget.value}%',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w400,
              color: fg,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

class _QualityRelaySubmenuRow extends StatefulWidget {
  final bool selected;
  final VoidCallback onTap;

  const _QualityRelaySubmenuRow({
    required this.selected,
    required this.onTap,
  });

  @override
  State<_QualityRelaySubmenuRow> createState() =>
      _QualityRelaySubmenuRowState();
}

class _QualityRelaySubmenuRowState extends State<_QualityRelaySubmenuRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final accent = DeskLinkTheme.actionBlue(context);
    final bg = _hovered
        ? DeskLinkTheme.glassHoverFill(context)
        : (widget.selected
            ? DeskLinkTheme.accentSoftBg(context)
            : Colors.transparent);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 64.0),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          color: bg,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: widget.selected
                    ? Icon(
                        Icons.check_rounded,
                        size: 16,
                        color: accent,
                      )
                    : null,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '使用中继连接',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight:
                            widget.selected ? FontWeight.w600 : FontWeight.w400,
                        color: widget.selected
                            ? accent
                            : DeskLinkTheme.textPrimary(context),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '画面卡顿或直连受限时启用，重连后生效',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.3,
                        color: DeskLinkTheme.textMuted(context),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
