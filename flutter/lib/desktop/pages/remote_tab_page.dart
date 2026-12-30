import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, FileSystemEntity;
import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/desklink_control_center.dart';
import 'package:flutter_hbb/desklink/desklink_display_fit.dart';
import 'package:flutter_hbb/desklink/desklink_motion.dart';
import 'package:flutter_hbb/desklink/desklink_remote_session_bar.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desklink/session_metrics_hud.dart';
import 'package:flutter_hbb/desktop/pages/remote_page.dart';
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/main.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';

class ConnectionTabPage extends StatefulWidget {
  final Map<String, dynamic> params;

  const ConnectionTabPage({Key? key, required this.params}) : super(key: key);

  /// Frame pacing alone cannot distinguish local stalls from network trouble.
  @visibleForTesting
  static bool isWeakNetworkSample(SessionMetricsSnapshot snapshot) {
    return (snapshot.rttMs ?? 0) > 180 || snapshot.isHighLoss;
  }

  /// Resolves the logical height reserved at the top of the remote viewport
  /// for the DeskLink session bar.
  @visibleForTesting
  static double resolveRemoteTopBarHeight({
    required bool isFullscreen,
    required bool showTabBar,
    required bool autoHide,
  }) {
    return (!isFullscreen && showTabBar && !autoHide)
        ? kDeskLinkRemoteBarHeight
        : 0.0;
  }

  @override
  State<ConnectionTabPage> createState() => _ConnectionTabPageState(params);
}

class _ConnectionTabPageState extends State<ConnectionTabPage>
    with MultiWindowListener {
  final tabController =
      Get.put(DesktopTabController(tabType: DesktopTabType.remoteScreen));
  final contentKey = UniqueKey();
  static const IconData selectedIcon = Icons.desktop_windows_sharp;
  static const IconData unselectedIcon = Icons.desktop_windows_outlined;

  String? peerId;
  bool _isScreenRectSet = false;
  int? _display;

  final Map<String, String> _displayNamesByPeer = <String, String>{};
  final RxBool _controlCenterOpen = false.obs;
  final RxBool _networkStatsOpen = false.obs;
  final RxBool _audioMuted = false.obs;
  final RxString _activeImageQuality = kRemoteImageQualityBalanced.obs;
  final RxInt _customImageQuality = 80.obs;
  final RxBool _trueColor = false.obs;
  final RxBool _forceAlwaysRelay = false.obs;
  final RxBool _zoomCursor = false.obs;
  final RxString _activeViewStyle = kRemoteViewStyleAdaptive.obs;
  final RxInt _durationTick = 0.obs;
  final RxBool _sessionBarAutoHide = false.obs;
  final RxnString _switchStatusLabel = RxnString();
  final RxBool _isDragOverCanvas = false.obs;
  final RxList<int> _dropTransferJobIds = <int>[].obs;
  final RxBool _weakNetworkPillVisible = false.obs;
  final GlobalKey _stackRootKey = GlobalKey();
  final GlobalKey _networkStatsAnchorKey = GlobalKey();
  final GlobalKey _controlCenterAnchorKey = GlobalKey();
  Timer? _durationTicker;
  Timer? _macOSCheckRestoreTimer;
  Timer? _customQualityDebounceTimer;
  Timer? _switchCapsuleTimer;
  Timer? _dropTransferDismissTimer;
  int _macOSCheckRestoreCounter = 0;
  List<Widget> _tabWidgets = [];
  String? _lastSyncedSessionKey;
  String? _lastSyncedFirstFrameKey;
  int? _switchExpectedWidth;
  int? _switchExpectedHeight;
  int? _switchExpectedDisplay;
  int? _switchBaselineFramePulse;
  FFI? _observedActiveFfi;
  DateTime? _weakNetworkStartedAt;
  String? _weakNetworkDismissedPeerKey;
  Worker? _fullscreenBarHeightWorker;
  Worker? _showTabBarHeightWorker;
  double? _syncedRemoteTopBarHeight;

  var connectionMap = RxList<Widget>.empty(growable: true);

  _ConnectionTabPageState(Map<String, dynamic> params) {
    RemoteCountState.init();
    peerId = params['id'];
    final sessionId = params['session_id'];
    final tabWindowId = params['tab_window_id'];
    final display = params['display'];
    final displays = params['displays'];
    final screenRect = parseParamScreenRect(params);
    _isScreenRectSet = screenRect != null;
    _display = display as int?;
    tryMoveToScreenAndSetFullscreen(screenRect);

    tabController.onSelected = (id) {
      final remotePage = tabController.widget(id);
      String? explicitName;
      if (remotePage is RemotePage) {
        explicitName = remotePage.displayName;
        final ffi = remotePage.ffiOrNull;
        if (ffi != null) {
          bind.setCurSessionId(sessionId: ffi.sessionId);
          unawaited(_syncActiveSessionOptions(remotePage, force: true));
        }
        _syncObservedActiveFfi(remotePage);
      } else {
        _syncObservedActiveFfi(null);
      }
      _clearSwitchCapsule();
      _isDragOverCanvas.value = false;
      _weakNetworkStartedAt = null;
      _weakNetworkPillVisible.value = false;
      final friendlyName = _resolveDisplayName(
        id,
        explicitDisplayName: explicitName,
      );
      try {
        WindowController.fromWindowId(params['windowId']).setTitle(
            '$friendlyName - ${getWindowName(overrideType: WindowType.Main)}');
      } catch (_) {}
      UnreadChatCountState.find(id).value = 0;
    };

    if (peerId != null) {
      final resolvedDisplayName = _resolveDisplayName(
        peerId!,
        explicitDisplayName: params['displayName']?.toString(),
      );
      ConnectionTypeState.init(peerId!);
      tabController.add(TabInfo(
        key: peerId!,
        label: resolvedDisplayName,
        selectedIcon: selectedIcon,
        unselectedIcon: unselectedIcon,
        onTabCloseButton: () => _closeTabByKey(peerId!),
        page: RemotePage(
          key: ValueKey(peerId),
          id: peerId!,
          sessionId: sessionId == null ? null : SessionID(sessionId),
          tabWindowId: tabWindowId,
          display: display,
          displays: displays?.cast<int>(),
          password: params['password'],
          loginMethod: params['loginMethod'] ?? '',
          toolbarState: ToolbarState(),
          tabController: tabController,
          switchUuid: params['switch_uuid'],
          forceRelay: params['forceRelay'],
          isSharedPassword: params['isSharedPassword'],
          displayName: resolvedDisplayName,
          viewOnly: params['viewOnly'] == true,
        ),
      ));
      _notifySessionStatus(peerId!, 'connecting');
      _update_remote_count();
    }
    tabController.onRemoved = (_, id) => onRemoveId(id);
    rustDeskWinManager.setMethodHandler(_remoteMethodHandler);
  }

  String _normalizePeerId(String id) =>
      id.replaceAll(RegExp(r'\s+'), '').trim();

  String _resolveDisplayName(String id, {String? explicitDisplayName}) {
    final norm = _normalizePeerId(id);
    final explicit = explicitDisplayName?.trim() ?? '';
    if (explicit.isNotEmpty) {
      _displayNamesByPeer[norm] = explicit;
      return explicit;
    }
    final cached = _displayNamesByPeer[norm];
    if (cached != null && cached.trim().isNotEmpty) {
      return cached.trim();
    }
    try {
      final alias = bind.mainGetPeerOptionSync(id: id, key: 'alias').trim();
      if (alias.isNotEmpty) {
        _displayNamesByPeer[norm] = alias;
        return alias;
      }
    } catch (_) {}
    try {
      final formatted = formatID(id).trim();
      if (formatted.isNotEmpty) {
        return formatted;
      }
    } catch (_) {}
    return id;
  }

  void _notifySessionStatus(String id, String status) {
    if (!isDesktop || isTest) return;
    try {
      unawaited(
        DesktopMultiWindow.invokeMethod(
          kMainWindowId,
          kWindowEventSessionStatus,
          <String, dynamic>{
            'peer_id': id,
            'status': status,
          },
        ).catchError((_) {}),
      );
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    DesktopMultiWindow.addListener(this);
    HardwareKeyboard.instance.addHandler(_handleGlobalShortcut);
    _fullscreenBarHeightWorker = ever(stateGlobal.fullscreen, (_) {
      if (mounted) _syncRemoteTopBarHeight();
    });
    _showTabBarHeightWorker = ever(stateGlobal.showTabBar, (_) {
      if (mounted) _syncRemoteTopBarHeight();
    });
    _syncRemoteTopBarHeight();

    _durationTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final active = _activeRemotePageFrom(tabController.state.value);
      if (active != null && active.hasFirstFrame) {
        _durationTick.value++;
      }
      _evaluateWeakNetwork(active);
    });

    Future.delayed(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      try {
        WindowController.fromWindowId(windowId()).isMaximized().then((max) {
          if (mounted && stateGlobal.isMaximized.value != max) {
            WidgetsBinding.instance.addPostFrameCallback(
                (_) => stateGlobal.setMaximized(max));
          }
        }).catchError((_) {});
      } catch (_) {}
    });

    if (!_isScreenRectSet) {
      Future.delayed(Duration.zero, () {
        restoreWindowPosition(
          WindowType.RemoteDesktop,
          windowId: windowId(),
          peerId: tabController.state.value.tabs.isEmpty
              ? null
              : tabController.state.value.tabs[0].key,
          display: _display,
        );
      });
    }
  }

  @override
  void dispose() {
    _fullscreenBarHeightWorker?.dispose();
    _fullscreenBarHeightWorker = null;
    _showTabBarHeightWorker?.dispose();
    _showTabBarHeightWorker = null;
    stateGlobal.setRemoteTopBarHeight(kDesktopRemoteTabBarHeight);
    HardwareKeyboard.instance.removeHandler(_handleGlobalShortcut);
    _durationTicker?.cancel();
    _macOSCheckRestoreTimer?.cancel();
    _customQualityDebounceTimer?.cancel();
    _switchCapsuleTimer?.cancel();
    _dropTransferDismissTimer?.cancel();
    _detachObservedActiveFfi();
    DesktopMultiWindow.removeListener(this);
    super.dispose();
  }

  Future<void> _saveFrame({bool? flush}) async {
    try {
      if (kWindowType != null && kWindowId != null) {
        await saveWindowPosition(kWindowType!,
            windowId: kWindowId, flush: flush);
      }
    } catch (e) {
      debugPrint('Error saving remote window position: $e');
    }
  }

  @override
  void onWindowFocus() {
    stateGlobal.isFocused.value = true;
  }

  @override
  void onWindowBlur() {
    stateGlobal.isFocused.value = false;
  }

  @override
  void onWindowMinimize() {
    stateGlobal.setMinimized(true);
    stateGlobal.setMaximized(false);
    super.onWindowMinimize();
  }

  @override
  void onWindowMaximize() {
    stateGlobal.setMinimized(false);
    stateGlobal.setMaximized(true);
    _saveFrame();
    super.onWindowMaximize();
  }

  @override
  void onWindowUnmaximize() {
    stateGlobal.setMinimized(false);
    stateGlobal.setMaximized(false);
    _saveFrame();
    super.onWindowUnmaximize();
  }

  @override
  void onWindowMoved() {
    _saveFrame();
    super.onWindowMoved();
  }

  @override
  void onWindowResized() {
    _saveFrame();
    super.onWindowResized();
  }

  @override
  void onWindowClose() async {
    await _saveFrame(flush: true);
    final controller = WindowController.fromWindowId(windowId());

    Future<void> hideAndNotify() async {
      await controller.hide();
      try {
        await rustDeskWinManager
            .call(WindowType.Main, kWindowEventHide, {'id': windowId()});
      } catch (_) {}
    }

    if (isMacOS) {
      if (await handleWindowCloseButton()) {
        if (await controller.isFullScreen()) {
          await controller.setFullscreen(false);
          stateGlobal.setFullscreen(false, procWnd: false);
          _macOSCheckRestoreCounter = 0;
          _macOSCheckRestoreTimer?.cancel();
          _macOSCheckRestoreTimer =
              Timer.periodic(const Duration(milliseconds: 30), (timer) async {
            _macOSCheckRestoreCounter++;
            if (!await controller.isFullScreen() ||
                _macOSCheckRestoreCounter >= 30) {
              _macOSCheckRestoreTimer?.cancel();
              _macOSCheckRestoreTimer = null;
              Timer(const Duration(milliseconds: 700), hideAndNotify);
            }
          });
        } else {
          await hideAndNotify();
        }
      }
      super.onWindowClose();
      return;
    }

    if (tabController.length != 0) {
      if (isWindows) {
        await controller.show();
        await controller.focus();
        final res = await handleWindowCloseButton();
        if (!res) {
          super.onWindowClose();
          return;
        }
      } else {
        final res = await handleWindowCloseButton();
        if (!res) {
          super.onWindowClose();
          return;
        }
      }
    }
    await hideAndNotify();
    super.onWindowClose();
  }

  TabInfo? _activeTabFrom(DesktopTabState tabState) {
    final tabs = tabState.tabs;
    if (tabs.isEmpty ||
        tabState.selected < 0 ||
        tabState.selected >= tabs.length) {
      return null;
    }
    return tabs[tabState.selected];
  }

  void _syncRemoteTopBarHeight() {
    final next = ConnectionTabPage.resolveRemoteTopBarHeight(
      isFullscreen: stateGlobal.fullscreen.isTrue,
      showTabBar: stateGlobal.showTabBar.isTrue,
      autoHide: _sessionBarAutoHide.isTrue,
    );
    final changed = _syncedRemoteTopBarHeight != next;
    _syncedRemoteTopBarHeight = next;
    stateGlobal.setRemoteTopBarHeight(next);
    if (!changed) return;
    for (final tab in tabController.state.value.tabs) {
      final page = tab.page;
      if (page is RemotePage && page.isMounted) {
        final ffi = page.ffiOrNull;
        if (ffi != null && !ffi.closed) {
          unawaited(ffi.canvasModel.updateViewStyle());
        }
      }
    }
  }

  RemotePage? _activeRemotePageFrom(DesktopTabState tabState) {
    final page = _activeTabFrom(tabState)?.page;
    return page is RemotePage ? page : null;
  }

  Future<void> _syncActiveSessionOptions(
    RemotePage page, {
    bool force = false,
  }) async {
    if (!mounted || !page.hasInitializedState) return;
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    final sessionKey = '${page.id}:${ffi.sessionId}';
    if (!force && _lastSyncedSessionKey == sessionKey) return;
    _lastSyncedSessionKey = sessionKey;
    try {
      final quality =
          await bind.sessionGetImageQuality(sessionId: ffi.sessionId);
      if (mounted && quality != null && quality.isNotEmpty) {
        _activeImageQuality.value = quality;
      }
    } catch (_) {}
    try {
      final customQuality =
          await bind.sessionGetCustomImageQuality(sessionId: ffi.sessionId);
      if (mounted && customQuality != null && customQuality.isNotEmpty) {
        _customImageQuality.value = customQuality[0].clamp(10, 100);
      }
    } catch (_) {}
    try {
      _trueColor.value = bind.sessionGetToggleOptionSync(
        sessionId: ffi.sessionId,
        arg: kOptionI444,
      );
    } catch (_) {}
    try {
      _zoomCursor.value = bind.sessionGetToggleOptionSync(
        sessionId: ffi.sessionId,
        arg: kOptionZoomCursor,
      );
    } catch (_) {}
    try {
      final forceRelay = await bind.sessionGetOption(
        sessionId: ffi.sessionId,
        arg: kOptionForceAlwaysRelay,
      );
      if (mounted) {
        _forceAlwaysRelay.value = forceRelay == 'Y';
      }
    } catch (_) {}
    try {
      final viewStyle =
          await bind.sessionGetViewStyle(sessionId: ffi.sessionId);
      if (mounted && viewStyle != null && viewStyle.isNotEmpty) {
        _activeViewStyle.value = viewStyle;
      }
    } catch (_) {}
    try {
      _audioMuted.value = bind.sessionGetToggleOptionSync(
        sessionId: ffi.sessionId,
        arg: 'disable-audio',
      );
    } catch (_) {}
    unawaited(ffi.qualityMonitorModel.refreshTargetFps(ffi.sessionId));
  }

  List<String> _buildDisplayLabels(PeerInfo? pi) {
    final displays = pi?.displays;
    if (displays == null || displays.isEmpty) {
      return const <String>[];
    }
    return List<String>.generate(displays.length, (i) {
      final d = displays[i];
      return formatDeskLinkDisplayLabel(i, width: d.width, height: d.height);
    }, growable: false);
  }

  List<Rect> _buildDisplayBounds(PeerInfo? pi) {
    final displays = pi?.displays;
    if (displays == null || displays.isEmpty) {
      return const <Rect>[];
    }
    return displays
        .map(
          (d) => Rect.fromLTWH(
            d.x,
            d.y,
            d.width.toDouble(),
            d.height.toDouble(),
          ),
        )
        .toList(growable: false);
  }

  void _detachObservedActiveFfi() {
    final prev = _observedActiveFfi;
    if (prev == null) return;
    prev.inputModel.displaySwitchPending = false;
    prev.qualityMonitorModel.removeListener(_onActiveFfiMetricsOrFrameChanged);
    prev.imageModel.videoFrameArrivalPulse
        .removeListener(_onSwitchFrame);
    _observedActiveFfi = null;
  }

  void _syncObservedActiveFfi(RemotePage? activePage) {
    final next = activePage?.ffiOrNull;
    if (identical(_observedActiveFfi, next)) return;
    _detachObservedActiveFfi();
    if (next == null) return;
    _observedActiveFfi = next;
    next.qualityMonitorModel.addListener(_onActiveFfiMetricsOrFrameChanged);
    next.imageModel.videoFrameArrivalPulse.addListener(_onSwitchFrame);
  }

  void _onSwitchFrame() {
    if (!mounted || _switchBaselineFramePulse == null) return;
    _maybeDismissSwitchCapsule(_activeRemotePageFrom(tabController.state.value));
  }

  void _onActiveFfiMetricsOrFrameChanged() {
    if (!mounted) return;
    final activePage = _activeRemotePageFrom(tabController.state.value);
    _maybeDismissSwitchCapsule(activePage);
    _evaluateWeakNetwork(activePage);
  }

  void _beginSwitchCapsule(
    String label, {
    required FFI ffi,
    int? expectedWidth,
    int? expectedHeight,
    int? expectedDisplay,
  }) {
    _switchCapsuleTimer?.cancel();
    _switchExpectedWidth = expectedWidth;
    _switchExpectedHeight = expectedHeight;
    _switchExpectedDisplay = expectedDisplay;
    _switchBaselineFramePulse = ffi.imageModel.videoFrameArrivalPulse.value;
    _switchStatusLabel.value = label;
    ffi.inputModel.displaySwitchPending = true;
    _switchCapsuleTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || !identical(ffi, _observedActiveFfi)) return;
      final mode = _resolveCurrentRemoteResolution(
          ffi, ffi.ffiModel.pi.currentDisplay);
      _finishSwitch(_switchExpectedWidth == null
          ? '尚未收到目标屏幕的画面，请重试'
          : displaySwitchTimeout(mode));
    });
  }

  void _finishSwitch(String message, {bool success = false}) {
    _clearSwitchCapsule();
    _switchStatusLabel.value = message;
    _switchCapsuleTimer = Timer(
        Duration(milliseconds: success ? 1400 : 4200), _clearSwitchCapsule);
  }

  void _clearSwitchCapsule() {
    _observedActiveFfi?.inputModel.displaySwitchPending = false;
    _switchCapsuleTimer?.cancel();
    _switchCapsuleTimer = null;
    _switchExpectedWidth = null;
    _switchExpectedHeight = null;
    _switchExpectedDisplay = null;
    _switchBaselineFramePulse = null;
    if (_switchStatusLabel.value != null) {
      _switchStatusLabel.value = null;
    }
  }

  void _maybeDismissSwitchCapsule(RemotePage? activePage) {
    if (_switchStatusLabel.value == null || activePage == null) return;
    final ffi = activePage.ffiOrNull;
    if (ffi == null || !identical(ffi, _observedActiveFfi)) return;
    if (_switchExpectedWidth != null && _switchExpectedHeight != null) {
      final q = ffi.qualityMonitorModel.data;
      final image = ffi.imageModel.image;
      final pi = ffi.ffiModel.pi;
      final display = pi.currentDisplay;
      if (remoteModeConfirmed(
        width: _switchExpectedWidth!,
        height: _switchExpectedHeight!,
        requestedDisplay: _switchExpectedDisplay,
        frameDisplay: ffi.imageModel.lastFrameDisplay,
        currentDisplay: display,
        currentMode: _resolveCurrentRemoteResolution(ffi, display),
        scale: pi.scaleOfDisplay(display),
        frameWidth: image?.width ?? q.videoWidth,
        frameHeight: image?.height ?? q.videoHeight,
        newFrame: ffi.imageModel.videoFrameArrivalPulse.value !=
            _switchBaselineFramePulse,
      )) {
        _finishSwitch('已应用 $_switchExpectedWidth×$_switchExpectedHeight',
            success: true);
      }
    } else if (_switchExpectedDisplay != null) {
      final pulseChanged = _switchBaselineFramePulse != null &&
          ffi.imageModel.videoFrameArrivalPulse.value !=
              _switchBaselineFramePulse;
      final displayMatched =
          ffi.ffiModel.pi.currentDisplay == _switchExpectedDisplay;
      if (pulseChanged && displayMatched &&
          (_switchExpectedDisplay == kAllDisplayValue ||
              ffi.imageModel.lastFrameDisplay == _switchExpectedDisplay)) {
        _clearSwitchCapsule();
      }
    }
  }

  void _evaluateWeakNetwork(RemotePage? activePage, {DateTime? now}) {
    if (activePage == null || !activePage.hasFirstFrame) {
      _weakNetworkStartedAt = null;
      if (_weakNetworkPillVisible.value) {
        _weakNetworkPillVisible.value = false;
      }
      return;
    }
    final ffi = activePage.ffiOrNull;
    if (ffi == null) return;
    final peerKey = '${activePage.id}:${ffi.sessionId}';
    if (_weakNetworkDismissedPeerKey == peerKey) {
      if (_weakNetworkPillVisible.value) {
        _weakNetworkPillVisible.value = false;
      }
      return;
    }
    final canDowngrade = _activeImageQuality.value != kRemoteImageQualityLow ||
        ffi.qualityMonitorModel.targetFps > 30 ||
        _trueColor.value;
    if (!canDowngrade) {
      _weakNetworkStartedAt = null;
      if (_weakNetworkPillVisible.value) {
        _weakNetworkPillVisible.value = false;
      }
      return;
    }
    final snapshot = SessionMetricsSnapshot.from(
      qualityData: ffi.qualityMonitorModel.data,
      ffiModel: ffi.ffiModel,
      canvasModel: ffi.canvasModel,
      targetFps: ffi.qualityMonitorModel.targetFps,
    );
    if (ConnectionTabPage.isWeakNetworkSample(snapshot)) {
      final current = now ?? DateTime.now();
      _weakNetworkStartedAt ??= current;
      if (current.difference(_weakNetworkStartedAt!) >
          const Duration(seconds: 4)) {
        if (!_weakNetworkPillVisible.value) {
          _weakNetworkPillVisible.value = true;
        }
      }
    } else {
      _weakNetworkStartedAt = null;
      if (_weakNetworkPillVisible.value) {
        _weakNetworkPillVisible.value = false;
      }
    }
  }

  Future<void> _applySmoothProfile(RemotePage page) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    _weakNetworkDismissedPeerKey = '${page.id}:${ffi.sessionId}';
    _weakNetworkStartedAt = null;
    _weakNetworkPillVisible.value = false;
    await _selectImageQuality(page, kRemoteImageQualityLow);
    if (ffi.qualityMonitorModel.targetFps > 30) {
      await ffi.qualityMonitorModel.setTargetFps(ffi.sessionId, 30);
    }
    if (_trueColor.value) {
      await _toggleTrueColor(page, false);
    }
    if (mounted && !isTest) {
      showToast('已切换至流畅档（低延迟 30 帧）', kind: DeskLinkToastKind.info);
    }
  }

  void _dismissWeakNetworkPill(RemotePage? page) {
    final ffi = page?.ffiOrNull;
    if (page != null && ffi != null) {
      _weakNetworkDismissedPeerKey = '${page.id}:${ffi.sessionId}';
    }
    _weakNetworkStartedAt = null;
    _weakNetworkPillVisible.value = false;
  }

  Future<void> _handleCanvasFileDrop(
    DropDoneDetails details,
    RemotePage? activePage,
  ) async {
    _isDragOverCanvas.value = false;
    if (details.files.isEmpty ||
        activePage == null ||
        !activePage.hasFirstFrame) {
      return;
    }
    final ffi = activePage.ffiOrNull;
    if (ffi == null) return;
    if (ffi.ffiModel.permissions['file'] == false) {
      if (!isTest) {
        showToast('当前会话未开启文件传输权限', kind: DeskLinkToastKind.warning);
      }
      return;
    }

    final fileModel = ffi.fileModel;
    final remoteCtrl = fileModel.remoteController;
    final localCtrl = fileModel.localController;
    final isRemoteWin = ffi.ffiModel.pi.platform == kPeerPlatformWindows;
    remoteCtrl.options.value.isWindows = isRemoteWin;
    localCtrl.options.value.isWindows = isWindows;

    String targetRemoteDir = remoteCtrl.directory.value.path.trim();
    if (targetRemoteDir.isEmpty) {
      targetRemoteDir = remoteCtrl.options.value.home.trim();
    }
    if (targetRemoteDir.isEmpty) {
      try {
        targetRemoteDir = (await bind.sessionGetPeerOption(
          sessionId: ffi.sessionId,
          name: 'remote_dir',
        ))
            .trim();
      } catch (_) {}
    }
    if (targetRemoteDir.isEmpty && !isTest) {
      try {
        final fd = await fileModel.fileFetcher.fetchDirectory('', false, false);
        if (fd.path.isNotEmpty) {
          final desktopEntry = fd.entries.firstWhereOrNull(
            (e) => e.isDirectory && e.name.toLowerCase() == 'desktop',
          );
          targetRemoteDir = desktopEntry != null
              ? PathUtil.join(fd.path, desktopEntry.name, isRemoteWin)
              : fd.path;
          remoteCtrl.options.value.home = fd.path;
          remoteCtrl.directory.value.path = targetRemoteDir;
        }
      } catch (e) {
        debugPrint('Failed to resolve remote drop target dir: $e');
      }
    }
    if (targetRemoteDir.isEmpty) {
      if (!isTest) {
        showToast('无法确定远程接收目录，请通过工具栏打开文件传输', kind: DeskLinkToastKind.warning);
      }
      return;
    }

    final items = SelectedItems(isLocal: true);
    String? firstParentDir;
    for (final xfile in details.files) {
      final pathStr = xfile.path;
      if (pathStr.isEmpty) continue;
      firstParentDir ??= PathUtil.dirname(pathStr, isWindows);
      var isDir = false;
      var size = 0;
      if (!kIsWeb) {
        try {
          isDir = FileSystemEntity.isDirectorySync(pathStr);
          if (!isDir) {
            final f = File(pathStr);
            if (f.existsSync()) {
              size = f.lengthSync();
            } else {
              size = await xfile.length();
            }
          }
        } catch (_) {
          try {
            size = await xfile.length();
          } catch (_) {}
        }
      }
      final entryName = xfile.name.isNotEmpty
          ? xfile.name
          : PathUtil.split(pathStr, isWindows).last;
      items.add(
        Entry()
          ..path = pathStr
          ..name = entryName
          ..size = size
          ..entryType = isDir ? 1 : 4,
      );
    }

    if (items.items.isEmpty) return;
    if (firstParentDir != null && firstParentDir.isNotEmpty) {
      localCtrl.directory.value.path = firstParentDir;
    }

    final existingIds =
        fileModel.jobController.jobTable.map((j) => j.id).toSet();
    await localCtrl.sendFiles(items, remoteCtrl.directoryData());
    final newIds = fileModel.jobController.jobTable
        .where((j) => !existingIds.contains(j.id))
        .map((j) => j.id)
        .toList(growable: false);
    if (newIds.isNotEmpty) {
      _dropTransferDismissTimer?.cancel();
      _dropTransferJobIds.addAll(newIds);
    }
  }

  void _cancelDropTransferJobs(FileModel fileModel) {
    final ids = _dropTransferJobIds.toList(growable: false);
    for (final id in ids) {
      final idx = fileModel.jobController.getJob(id);
      if (idx >= 0) {
        final job = fileModel.jobController.jobTable[idx];
        if (job.state == JobState.inProgress || job.state == JobState.none) {
          unawaited(fileModel.jobController.cancelJob(id));
        }
      }
    }
    _dropTransferDismissTimer?.cancel();
    _dropTransferJobIds.clear();
  }

  List<Widget> _resolvePageViewChildren(List<TabInfo> tabs) {
    final tabLen = tabs.length;
    if (tabLen == _tabWidgets.length) {
      return _tabWidgets;
    } else if (_tabWidgets.isNotEmpty && tabLen == _tabWidgets.length + 1) {
      _tabWidgets.add(tabs.last.page);
      return _tabWidgets;
    } else {
      final newList = tabs.map((v) => v.page).toList();
      _tabWidgets = newList;
      return newList;
    }
  }

  bool _handleGlobalShortcut(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isControlPressed ||
        !keyboard.isAltPressed ||
        keyboard.isShiftPressed ||
        keyboard.isMetaPressed) {
      return false;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyF) {
      _toggleFullscreen();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      final activePage = _activeRemotePageFrom(tabController.state.value);
      if (activePage != null) {
        _cycleNextDisplay(activePage);
      }
      return true;
    }
    return false;
  }

  void _closeOverlays({bool restoreFocus = true}) {
    final wasOpen = _controlCenterOpen.value || _networkStatsOpen.value;
    _controlCenterOpen.value = false;
    _networkStatsOpen.value = false;
    if (!restoreFocus || !wasOpen) return;
    final activePage = _activeRemotePageFrom(tabController.state.value);
    if (activePage == null) return;
    activePage.restoreKeyboardAfterLocalOverlay();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _controlCenterOpen.isTrue ||
          _networkStatsOpen.isTrue) {
        return;
      }
      _activeRemotePageFrom(tabController.state.value)
          ?.restoreKeyboardAfterLocalOverlay();
    });
  }

  void _closeControlCenter({bool restoreFocus = true}) {
    _closeOverlays(restoreFocus: restoreFocus);
  }

  void _toggleControlCenter() {
    final next = !_controlCenterOpen.value;
    if (!next) {
      _closeOverlays(restoreFocus: true);
      return;
    }
    _networkStatsOpen.value = false;
    _controlCenterOpen.value = true;
    final activePage = _activeRemotePageFrom(tabController.state.value);
    if (activePage != null) {
      activePage.releaseKeyboardForLocalOverlay();
      unawaited(_syncActiveSessionOptions(activePage, force: true));
      final ffi = activePage.ffiOrNull;
      if (ffi != null) {
        unawaited(
          ffi.qualityMonitorModel.checkShowQualityMonitor(ffi.sessionId),
        );
        unawaited(
          ffi.qualityMonitorModel.refreshTargetFps(ffi.sessionId),
        );
      }
    }
  }

  void _toggleNetworkStats() {
    final next = !_networkStatsOpen.value;
    if (!next) {
      _closeOverlays(restoreFocus: true);
      return;
    }
    _controlCenterOpen.value = false;
    _networkStatsOpen.value = true;
    final activePage = _activeRemotePageFrom(tabController.state.value);
    if (activePage != null) {
      activePage.releaseKeyboardForLocalOverlay();
    }
  }

  Future<void> _toggleAudioMute(RemotePage page) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    await bind.sessionToggleOption(
      sessionId: ffi.sessionId,
      value: 'disable-audio',
    );
    try {
      _audioMuted.value = bind.sessionGetToggleOptionSync(
        sessionId: ffi.sessionId,
        arg: 'disable-audio',
      );
    } catch (_) {
      _audioMuted.value = !_audioMuted.value;
    }
  }

  void _cycleNextDisplay(RemotePage page) {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    final pi = ffi.ffiModel.pi;
    final count = pi.displaysCount.value > 0
        ? pi.displaysCount.value
        : pi.displays.length;
    if (count <= 1) return;
    final current = CurrentDisplayState.find(page.id).value;
    final next = current == kAllDisplayValue ? 0 : (current + 1) % count;
    _selectDisplay(page, next);
  }

  Future<void> _openFileTransfer(RemotePage page) async {
    _closeOverlays(restoreFocus: false);
    await connect(
      context,
      page.id,
      isFileTransfer: true,
      password: page.password,
      isSharedPassword: page.isSharedPassword,
      forceRelay: page.forceRelay ?? false,
      loginMethod: page.loginMethod,
      displayName: page.displayName,
    );
  }

  Future<void> _openTerminal(RemotePage page) async {
    _closeOverlays(restoreFocus: false);
    await connect(
      context,
      page.id,
      isTerminal: true,
      password: page.password,
      isSharedPassword: page.isSharedPassword,
      forceRelay: page.forceRelay ?? false,
      loginMethod: page.loginMethod,
      displayName: page.displayName,
    );
  }

  Rect? _measureAnchorRect(GlobalKey anchorKey) {
    final stackBox =
        _stackRootKey.currentContext?.findRenderObject() as RenderBox?;
    final anchorBox =
        anchorKey.currentContext?.findRenderObject() as RenderBox?;
    if (stackBox == null ||
        !stackBox.hasSize ||
        anchorBox == null ||
        !anchorBox.hasSize) {
      return null;
    }
    final topLeft =
        stackBox.globalToLocal(anchorBox.localToGlobal(Offset.zero));
    return topLeft & anchorBox.size;
  }

  Future<void> _toggleMaximizeWindow() async {
    try {
      final wc = WindowController.fromWindowId(windowId());
      final maximized = await wc.isMaximized();
      if (maximized) {
        await wc.unmaximize();
        stateGlobal.setMaximized(false);
      } else {
        await wc.maximize();
        stateGlobal.setMaximized(true);
      }
    } catch (e) {
      debugPrint('Failed to toggle maximize: $e');
    }
  }

  void _minimizeWindow() {
    try {
      WindowController.fromWindowId(windowId()).minimize();
    } catch (e) {
      debugPrint('Failed to minimize window: $e');
    }
  }

  void _startWindowDrag() {
    try {
      WindowController.fromWindowId(windowId()).startDragging();
    } catch (e) {
      debugPrint('Failed to start window drag: $e');
    }
  }

  Future<void> _handleWindowCloseAction() async {
    _controlCenterOpen.value = false;
    _networkStatsOpen.value = false;
    final res = await handleWindowCloseButton();
    if (res) {
      Future.delayed(Duration.zero, () async {
        try {
          await WindowController.fromWindowId(windowId()).close();
        } catch (_) {}
      });
    }
  }

  Future<void> _closeTabByKey(String key) async {
    _controlCenterOpen.value = false;
    _networkStatsOpen.value = false;
    if (await desktopTryShowTabAuditDialogCloseCancelled(
      id: key,
      tabController: tabController,
    )) {
      return;
    }
    tabController.closeBy(key);
  }

  Future<void> _selectImageQuality(RemotePage page, String quality) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    _customQualityDebounceTimer?.cancel();
    _activeImageQuality.value = quality;
    await bind.sessionSetImageQuality(sessionId: ffi.sessionId, value: quality);
    if (quality == kRemoteImageQualityCustom && _activeImageQuality.value == quality) {
      await bind.sessionSetCustomImageQuality(
        sessionId: ffi.sessionId,
        value: _customImageQuality.value.clamp(10, 100),
      );
    }
  }

  Future<void> _selectCustomImageQuality(RemotePage page, int quality) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    final clamped = quality.clamp(10, 100);
    _customImageQuality.value = clamped;
    final switchedToCustom = _activeImageQuality.value != kRemoteImageQualityCustom;
    _activeImageQuality.value = kRemoteImageQualityCustom;
    if (switchedToCustom) {
      await bind.sessionSetImageQuality(
        sessionId: ffi.sessionId,
        value: kRemoteImageQualityCustom,
      );
      if (!mounted || _activeImageQuality.value != kRemoteImageQualityCustom ||
          _customImageQuality.value != clamped) return;
    }
    _customQualityDebounceTimer?.cancel();
    _customQualityDebounceTimer = Timer(const Duration(milliseconds: 120), () {
      if (!mounted) return;
      unawaited(bind.sessionSetCustomImageQuality(
        sessionId: ffi.sessionId,
        value: clamped,
      ));
    });
  }

  Future<void> _toggleTrueColor(RemotePage page, bool enabled) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    final current = bind.sessionGetToggleOptionSync(
      sessionId: ffi.sessionId,
      arg: kOptionI444,
    );
    // Allow Auto negotiation to select NVENC H265/H264 4:4:4 when supported,
    // or fall back to VP9/AV1 4:4:4 automatically when hardware 4:4:4 is unavailable.
    await bind.sessionPeerOption(
      sessionId: ffi.sessionId,
      name: kOptionCodecPreference,
      value: 'auto',
    );
    if (current != enabled) {
      await bind.sessionToggleOption(
        sessionId: ffi.sessionId,
        value: kOptionI444,
      );
    }
    await bind.sessionChangePreferCodec(sessionId: ffi.sessionId);
    _trueColor.value = enabled;
  }

  Future<void> _toggleForceRelay(RemotePage page, bool enabled) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    await bind.sessionPeerOption(
      sessionId: ffi.sessionId,
      name: kOptionForceAlwaysRelay,
      value: enabled ? 'Y' : '',
    );
    _forceAlwaysRelay.value = enabled;
    showToast(enabled ? '已开启中继连接，下次重连生效' : '已关闭强制中继，下次重连生效');
  }

  Future<void> _selectViewStyle(RemotePage page, String style) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    _activeViewStyle.value = style;
    await bind.sessionSetViewStyle(sessionId: ffi.sessionId, value: style);
    await ffi.canvasModel.updateViewStyle();
  }

  Future<void> _toggleZoomCursor(RemotePage page, bool enabled) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    final current = bind.sessionGetToggleOptionSync(
      sessionId: ffi.sessionId,
      arg: kOptionZoomCursor,
    );
    if (current == enabled) return;
    await bind.sessionToggleOption(
      sessionId: ffi.sessionId,
      value: kOptionZoomCursor,
    );
    _zoomCursor.value = bind.sessionGetToggleOptionSync(
      sessionId: ffi.sessionId,
      arg: kOptionZoomCursor,
    );
  }

  void _toggleFullscreen() {
    _closeControlCenter(restoreFocus: true);
    stateGlobal.setFullscreen(!stateGlobal.fullscreen.value);
  }

  void _selectDisplay(RemotePage page, int displayIndex) {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    final current = CurrentDisplayState.find(page.id).value;
    if (current == displayIndex) return;
    final targetLabel = displayIndex == kAllDisplayValue
        ? '全部屏幕'
        : '显示器 ${displayIndex + 1}';
    _beginSwitchCapsule(
      '正在切换至 $targetLabel…',
      ffi: ffi,
      expectedDisplay: displayIndex,
    );
    openMonitorInTheSameTab(
      displayIndex,
      ffi,
      ffi.ffiModel.pi,
      updateCursorPos: false,
    );
  }

  DeskLinkResolutionOption? _resolveCurrentRemoteResolution(
    FFI? ffi,
    int currentDisplay,
  ) {
    if (ffi == null || currentDisplay == kAllDisplayValue) return null;
    final rect = ffi.ffiModel.rect;
    if (rect == null) return null;
    final scale = ffi.ffiModel.pi.scaleOfDisplay(currentDisplay);
    final safeScale = scale > 0 ? scale : 1.0;
    final w = (rect.width / safeScale).round();
    final h = (rect.height / safeScale).round();
    if (w <= 0 || h <= 0) return null;
    return DeskLinkResolutionOption(w, h);
  }

  DeskLinkResolutionOption? _resolveOriginalRemoteResolution(
    FFI? ffi,
    int currentDisplay,
  ) {
    if (ffi == null || currentDisplay == kAllDisplayValue) return null;
    final ffiModel = ffi.ffiModel;
    if (!ffiModel.isOriginalResolutionSet) return null;
    final display = ffiModel.pi.tryGetDisplayIfNotAllDisplay();
    if (display == null ||
        display.originalWidth <= 0 ||
        display.originalHeight <= 0) {
      return null;
    }
    if (!ffiModel.isVirtualDisplayResolution &&
        !ffiModel.pi.resolutions.any((r) =>
            r.width == display.originalWidth &&
            r.height == display.originalHeight)) {
      return null;
    }
    return DeskLinkResolutionOption(
      display.originalWidth,
      display.originalHeight,
    );
  }

  DeskLinkResolutionOption? _resolveFitLocalResolution(
    BuildContext context,
    FFI? ffi,
    int currentDisplay,
  ) {
    if (ffi == null || currentDisplay == kAllDisplayValue) return null;
    return matchRemoteDisplay(
      viewport: ffi.canvasModel.getSize(),
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      virtual: ffi.ffiModel.isVirtualDisplayResolution,
      supported: ffi.ffiModel.pi.resolutions,
    );
  }

  List<DeskLinkResolutionOption> _buildSupportedRemoteResolutions(
    PeerInfo? pi,
  ) {
    if (pi == null || pi.resolutions.isEmpty) {
      return const <DeskLinkResolutionOption>[];
    }
    return <DeskLinkResolutionOption>[
      for (final r in pi.resolutions)
        if (r.width > 0 && r.height > 0)
          DeskLinkResolutionOption(r.width, r.height),
    ];
  }

  Future<void> _selectRemoteResolution(
    RemotePage page,
    int width,
    int height,
  ) async {
    final ffi = page.ffiOrNull;
    if (ffi == null || width <= 0 || height <= 0) return;
    final display = ffi.ffiModel.pi.currentDisplay;
    if (display == kAllDisplayValue ||
        ffi.ffiModel.viewOnly ||
        !ffi.ffiModel.keyboard) return;
    _beginSwitchCapsule(
      '正在切换至 ${DeskLinkResolutionOption.formatPresetLabel(width, height)}…',
      ffi: ffi,
      expectedWidth: width,
      expectedHeight: height,
      expectedDisplay: display,
    );
    try {
      await bind.sessionChangeResolution(
        sessionId: ffi.sessionId,
        display: display,
        width: width,
        height: height,
      );
      if (mounted && identical(ffi, _observedActiveFfi)) {
        stateGlobal.setLastResolutionGroupValue(page.id, display, '${width}x$height');
      }
    } catch (_) {
      if (mounted && identical(ffi, _observedActiveFfi) &&
          _switchExpectedWidth == width && _switchExpectedHeight == height) {
        _finishSwitch('分辨率请求失败，请重试');
      }
    }
  }

  Future<void> _sendCtrlAltDel(RemotePage page) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    _closeControlCenter(restoreFocus: true);
    await bind.sessionCtrlAltDel(sessionId: ffi.sessionId);
  }

  Future<void> _lockScreen(RemotePage page) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    _closeControlCenter(restoreFocus: true);
    await bind.sessionLockScreen(sessionId: ffi.sessionId);
  }

  Future<void> _refreshVideo(RemotePage page) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    _closeControlCenter(restoreFocus: true);
    await sessionRefreshVideo(ffi.sessionId, ffi.ffiModel.pi);
  }

  Future<void> _sendClipboardText(RemotePage page) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    _closeControlCenter(restoreFocus: true);
    final pi = ffi.ffiModel.pi;
    if (pi.platform == kPeerPlatformAndroid ||
        ffi.ffiModel.permissions['keyboard'] == false) {
      return;
    }

    Future<void> sendText() async {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (text != null && text.isNotEmpty) {
        await bind.sessionInputString(sessionId: ffi.sessionId, value: text);
      }
    }

    final isWaylandPeer = pi.platform == kPeerPlatformLinux && pi.isWayland;
    final allowWaylandKeyboard =
        mainGetPeerBoolOptionSync(page.id, kPeerOptionAllowWaylandKeyboard);
    if (shouldShowWaylandKeyboardPrompt(
      connectionId: ffi.sessionId.toString(),
      isWaylandPeer: isWaylandPeer,
      allowWaylandKeyboardRemembered: allowWaylandKeyboard,
    )) {
      ffi.inputModel.keyboardInputAllowed = false;
      showWaylandKeyboardInputWarningDialog(
        id: page.id,
        connectionId: ffi.sessionId.toString(),
        ffi: ffi,
        onEnable: sendText,
      );
      return;
    }
    await sendText();
  }

  Future<void> _toggleMetrics(RemotePage page, bool next) async {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    if (ffi.qualityMonitorModel.show == next) return;
    await bind.sessionToggleOption(
      sessionId: ffi.sessionId,
      value: 'show-quality-monitor',
    );
    await ffi.qualityMonitorModel.checkShowQualityMonitor(ffi.sessionId);
  }

  Widget _buildTopBar(BuildContext context, DesktopTabState tabState) {
    final activeTab = _activeTabFrom(tabState);
    final activePage =
        activeTab?.page is RemotePage ? activeTab!.page as RemotePage : null;

    if (activePage != null && !activePage.hasInitializedState) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {});
        }
      });
    } else if (activePage != null) {
      final ffi = activePage.ffiOrNull;
      if (ffi != null) {
        final sessionKey = '${activePage.id}:${ffi.sessionId}';
        final needsInitialSync = _lastSyncedSessionKey != sessionKey;
        final needsFirstFrameSync =
            activePage.hasFirstFrame && _lastSyncedFirstFrameKey != sessionKey;
        if (needsInitialSync || needsFirstFrameSync) {
          if (activePage.hasFirstFrame) {
            _lastSyncedFirstFrameKey = sessionKey;
          }
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              unawaited(
                _syncActiveSessionOptions(
                  activePage,
                  force: needsFirstFrameSync,
                ),
              );
            }
          });
        }
      }
    }

    final listenables = <Listenable>[];
    for (final t in tabState.tabs) {
      final page = t.page is RemotePage ? t.page as RemotePage : null;
      if (page?.hasFirstFrameListenable != null) {
        listenables.add(page!.hasFirstFrameListenable!);
      }
      if (page?.connectedAtListenable != null) {
        listenables.add(page!.connectedAtListenable!);
      }
    }
    final activeFfi = activePage?.ffiOrNull;
    if (activeFfi != null) {
      listenables.add(activeFfi.ffiModel);
      listenables.add(activeFfi.qualityMonitorModel);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _syncObservedActiveFfi(
            _activeRemotePageFrom(tabController.state.value),
          );
        }
      });
    }

    return AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (context, _) {
        return Obx(() {
          // Consume _durationTick so connected session duration updates cleanly once per second.
          final _ = _durationTick.value;
          final activeId = activeTab?.key ?? '';
          final deviceName = activeId.isNotEmpty
              ? _resolveDisplayName(
                  activeId,
                  explicitDisplayName: activePage?.displayName,
                )
              : getWindowName(overrideType: WindowType.Main);

          final isConnected = activePage?.hasFirstFrame ?? false;
          final connectedAt = activePage?.connectedAt;
          final duration = (isConnected && connectedAt != null)
              ? DateTime.now().difference(connectedAt)
              : Duration.zero;

          final pi = activeFfi?.ffiModel.pi;
          final displayCount = pi?.displaysCount.value ?? 1;
          final displayLabels = _buildDisplayLabels(pi);
          final currentDisplay = activeId.isNotEmpty
              ? CurrentDisplayState.find(activeId).value
              : 0;
          final isRelativeMouseMode = activeId.isNotEmpty &&
              (stateGlobal.relativeMouseModeState[activeId] ?? false);
          final activeSnap = SessionMetricsSnapshot.from(
            qualityData: activeFfi?.qualityMonitorModel.data,
            ffiModel: activeFfi?.ffiModel,
            canvasModel: activeFfi?.canvasModel,
          );

          final tabItems = tabState.tabs.map((t) {
            final page = t.page is RemotePage ? t.page as RemotePage : null;
            return DeskLinkSessionTabItem(
              id: t.key,
              label: _resolveDisplayName(
                t.key,
                explicitDisplayName: page?.displayName,
              ),
              isConnected: page?.hasFirstFrame ?? false,
              isSelected: activeTab?.key == t.key,
            );
          }).toList(growable: false);

          return DeskLinkRemoteSessionBar(
            deviceName: deviceName,
            isConnected: isConnected,
            connectedDuration: duration,
            connectionMode: isConnected
                ? resolveDeskLinkConnectionMode(
                    direct: activeFfi?.ffiModel.direct,
                    streamType: activeFfi?.ffiModel.cachedPeerData.streamType,
                  )
                : null,
            latencyMs: activeSnap.rttMs,
            lossRate: activeSnap.lossRate,
            displayCount: displayCount > 0 ? displayCount : 1,
            currentDisplay: currentDisplay,
            displayLabels: displayLabels,
            tabs: tabItems,
            controlCenterOpen: _controlCenterOpen.isTrue,
            networkStatsOpen: _networkStatsOpen.isTrue,
            audioMuted: _audioMuted.isTrue,
            isMaximized: stateGlobal.isMaximized.isTrue,
            isRelativeMouseMode: isRelativeMouseMode,
            autoHide: _sessionBarAutoHide.isTrue,
            pinned: !_sessionBarAutoHide.isTrue,
            networkStatsAnchorKey: _networkStatsAnchorKey,
            controlCenterAnchorKey: _controlCenterAnchorKey,
            onTogglePin: (pinned) {
              _sessionBarAutoHide.value = !pinned;
              _syncRemoteTopBarHeight();
            },
            onSelectDisplay: activePage == null
                ? null
                : (idx) {
                    _closeOverlays(restoreFocus: true);
                    _selectDisplay(activePage, idx);
                  },
            onSelectTab: (id) {
              _closeOverlays(restoreFocus: false);
              tabController.jumpToByKey(id);
            },
            onCloseTab: (id) => unawaited(_closeTabByKey(id)),
            onToggleNetworkStats: _toggleNetworkStats,
            onToggleAudioMute: activePage == null
                ? null
                : () => unawaited(_toggleAudioMute(activePage)),
            onToggleControlCenter: _toggleControlCenter,
            onMinimize: _minimizeWindow,
            onToggleMaximize: () => unawaited(_toggleMaximizeWindow()),
            onClose: () => unawaited(_handleWindowCloseAction()),
            onStartDragging: _startWindowDrag,
          );
        });
      },
    );
  }

  Widget _buildFullscreenFloatingBar(
    TabInfo? activeTab,
    RemotePage? activePage,
  ) {
    final listenables = <Listenable>[
      if (activePage?.hasFirstFrameListenable != null)
        activePage!.hasFirstFrameListenable!,
      if (activePage?.ffiOrNull != null) activePage!.ffiOrNull!.ffiModel,
    ];

    return AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (context, _) {
        final activeId = activeTab?.key ?? '';
        final deviceName = activeId.isNotEmpty
            ? _resolveDisplayName(
                activeId,
                explicitDisplayName: activePage?.displayName,
              )
            : getWindowName(overrideType: WindowType.Main);
        final activeFfi = activePage?.ffiOrNull;
        final isConnected = activePage?.hasFirstFrame ?? false;
        final connectionMode = isConnected
            ? resolveDeskLinkConnectionMode(
                direct: activeFfi?.ffiModel.direct,
                streamType: activeFfi?.ffiModel.cachedPeerData.streamType,
              )
            : null;
        return Obx(() => DeskLinkFullscreenFloatingBar(
              deviceName: deviceName,
              isFullscreen: stateGlobal.fullscreen.isTrue,
              isConnected: isConnected,
              connectionMode: connectionMode,
              controlCenterOpen: _controlCenterOpen.isTrue,
              onToggleControlCenter: _toggleControlCenter,
              onExitFullscreen: _toggleFullscreen,
            ));
      },
    );
  }

  Widget _buildControlCenterOverlay(
    BuildContext context,
    RemotePage activePage,
  ) {
    final ffi = activePage.ffiOrNull;
    final listenables = <Listenable>[
      if (ffi != null) ...[
        ffi.ffiModel,
        ffi.qualityMonitorModel,
      ],
    ];

    return AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (context, _) {
        return Obx(() {
          final deviceName = _resolveDisplayName(
            activePage.id,
            explicitDisplayName: activePage.displayName,
          );
          final pi = ffi?.ffiModel.pi;
          final displayCount = pi?.displaysCount.value ?? 1;
          final displayLabels = _buildDisplayLabels(pi);
          final displayBounds = _buildDisplayBounds(pi);
          final currentDisplay = CurrentDisplayState.find(activePage.id).value;
          final canControl =
              ffi != null && !ffi.ffiModel.viewOnly && ffi.ffiModel.keyboard;
          final canSendCtrlAltDel = canControl &&
              (pi?.platform == kPeerPlatformLinux || (pi?.sasEnabled ?? false));
          final canSendClipboardText = canControl &&
              pi?.platform != kPeerPlatformAndroid &&
              ffi.ffiModel.permissions['clipboard'] != false;
          final canOpenFileTransfer =
              ffi != null && ffi.ffiModel.permissions['file'] != false;
          final canOpenTerminal =
              canControl && ffi.ffiModel.permissions['terminal'] != false;
          final trueColorSupported =
              ffi != null && versionCmp(pi?.version ?? '', '1.2.4') >= 0;
          final currentResolution =
              _resolveCurrentRemoteResolution(ffi, currentDisplay);
          final originalResolution =
              _resolveOriginalRemoteResolution(ffi, currentDisplay);
          final fitLocalResolution =
              _resolveFitLocalResolution(context, ffi, currentDisplay);
          final supportedResolutions = _buildSupportedRemoteResolutions(pi);

          return DeskLinkControlCenterPanel(
            deviceName: deviceName,
            imageQuality: _activeImageQuality.value,
            customImageQuality: _customImageQuality.value,
            targetFps: ffi?.qualityMonitorModel.targetFps ?? 60,
            trueColor: _trueColor.value,
            trueColorSupported: trueColorSupported,
            forceAlwaysRelay: _forceAlwaysRelay.value,
            zoomCursor: _zoomCursor.value,
            viewStyle: _activeViewStyle.value,
            isFullscreen: stateGlobal.fullscreen.isTrue,
            displayCount: displayCount > 0 ? displayCount : 1,
            currentDisplay: currentDisplay,
            displayLabels: displayLabels,
            displayBounds: displayBounds,
            currentResolution: currentResolution,
            originalResolution: originalResolution,
            fitLocalResolution: fitLocalResolution,
            supportedResolutions: supportedResolutions,
            showMetrics: ffi?.qualityMonitorModel.show ?? false,
            canSendCtrlAltDel: canSendCtrlAltDel,
            audioMuted: _audioMuted.isTrue,
            onSelectQuality: (q) => unawaited(_selectImageQuality(activePage, q)),
            onSelectCustomQuality: ffi == null
                ? null
                : (q) => unawaited(_selectCustomImageQuality(activePage, q)),
            onSelectTargetFps: ffi == null
                ? null
                : (fps) => unawaited(
                      ffi.qualityMonitorModel.setTargetFps(ffi.sessionId, fps),
                    ),
            onToggleTrueColor: ffi == null
                ? null
                : (enabled) => unawaited(_toggleTrueColor(activePage, enabled)),
            onToggleForceRelay: ffi == null
                ? null
                : (enabled) => unawaited(_toggleForceRelay(activePage, enabled)),
            onToggleZoomCursor: ffi == null
                ? null
                : (enabled) => unawaited(_toggleZoomCursor(activePage, enabled)),
            onSelectViewStyle: (s) => unawaited(_selectViewStyle(activePage, s)),
            onToggleFullscreen: _toggleFullscreen,
            onSelectDisplay: (idx) => _selectDisplay(activePage, idx),
            onNextDisplay: () => _cycleNextDisplay(activePage),
            onSelectResolution: canControl && currentDisplay != kAllDisplayValue
                ? (w, h) =>
                    unawaited(_selectRemoteResolution(activePage, w, h))
                : null,
            onToggleAudioMute: () => unawaited(_toggleAudioMute(activePage)),
            onSendCtrlAltDel: canSendCtrlAltDel
                ? () => unawaited(_sendCtrlAltDel(activePage))
                : null,
            onLockScreen:
                canControl ? () => unawaited(_lockScreen(activePage)) : null,
            onRefreshVideo: () => unawaited(_refreshVideo(activePage)),
            onSendClipboardText: canSendClipboardText
                ? () => unawaited(_sendClipboardText(activePage))
                : null,
            onToggleMetrics: (next) =>
                unawaited(_toggleMetrics(activePage, next)),
            onOpenFileTransfer: canOpenFileTransfer
                ? () => unawaited(_openFileTransfer(activePage))
                : null,
            onOpenTerminal: canOpenTerminal
                ? () => unawaited(_openTerminal(activePage))
                : null,
            onDisconnect: () => unawaited(_closeTabByKey(activePage.id)),
            onClose: () => _closeOverlays(restoreFocus: true),
          );
        });
      },
    );
  }

  Widget _buildNetworkStatsOverlay(
    BuildContext context,
    RemotePage activePage,
  ) {
    final ffi = activePage.ffiOrNull;
    final listenables = <Listenable>[
      if (ffi != null) ...[
        ffi.ffiModel,
        ffi.qualityMonitorModel,
        ffi.canvasModel,
      ],
    ];

    return AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (context, _) {
        final snapshot = SessionMetricsSnapshot.from(
          qualityData: ffi?.qualityMonitorModel.data,
          ffiModel: ffi?.ffiModel,
          canvasModel: ffi?.canvasModel,
          targetFps: ffi?.qualityMonitorModel.targetFps,
          connectedAt: activePage.connectedAt,
        );
        final deviceName = _resolveDisplayName(
          activePage.id,
          explicitDisplayName: activePage.displayName,
        );
        final pi = ffi?.ffiModel.pi;
        final remotePlatform = pi?.platform.trim() ?? '';
        final remoteVersion = pi?.version.trim() ?? '';
        final remoteSystem = remotePlatform.isEmpty
            ? '—'
            : (remoteVersion.isEmpty
                ? remotePlatform
                : '$remotePlatform ($remoteVersion)');
        final clientVersion = version.trim().isNotEmpty ? version.trim() : '—';
        final codec = (snapshot.codecFormat?.trim().isNotEmpty ?? false)
            ? snapshot.codecFormat!.trim()
            : '—';

        return DeskLinkNetworkStatsPopover(
          latencyMs: snapshot.rttMs,
          frameDelayMs: snapshot.frameIntervalP95Ms,
          frameDelaySeverity: snapshot.frameIntervalSeverity,
          fpsText: snapshot.fpsText,
          bitrateText: snapshot.compactBitrateText,
          lossRate: snapshot.lossRate,
          transportText: snapshot.hudTransportText,
          remoteDeviceText: deviceName,
          clientVersionText: clientVersion,
          remoteSystemText: remoteSystem,
          decoderText: snapshot.decoderImplText,
          codecText: codec,
          resolutionText: snapshot.videoResolutionText,
          isConnected: activePage.hasFirstFrame,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final child = Scaffold(
      backgroundColor: kColorCanvas,
      body: Stack(
        key: _stackRootKey,
        children: [
          Column(
            children: [
              Obx(() {
                final isFullscreen = stateGlobal.fullscreen.isTrue;
                final showBar = !isFullscreen && stateGlobal.showTabBar.isTrue;
                if (!showBar || _sessionBarAutoHide.isTrue) {
                  return const SizedBox.shrink();
                }
                return _buildTopBar(context, tabController.state.value);
              }),
              Expanded(
                child: Container(
                  color: kColorCanvas,
                  child: Obx(() {
                    final tabState = tabController.state.value;
                    final activePage = _activeRemotePageFrom(tabState);
                    final canDropFiles = !kIsWeb &&
                        isDesktop &&
                        !isTest &&
                        activePage != null &&
                        !_controlCenterOpen.isTrue &&
                        !_networkStatsOpen.isTrue;
                    final pageView = PageView(
                      controller: tabState.pageController,
                      physics: const NeverScrollableScrollPhysics(),
                      children: _resolvePageViewChildren(tabState.tabs),
                    );
                    if (kIsWeb || !isDesktop) {
                      return pageView;
                    }
                    return DropTarget(
                      enable: canDropFiles,
                      onDragEntered: (_) {
                        final canAccept = activePage != null &&
                            activePage.hasFirstFrame &&
                            activePage.ffiOrNull?.ffiModel.permissions['file'] !=
                                false;
                        if (canAccept && !_isDragOverCanvas.value) {
                          _isDragOverCanvas.value = true;
                        }
                      },
                      onDragExited: (_) {
                        if (_isDragOverCanvas.value) {
                          _isDragOverCanvas.value = false;
                        }
                      },
                      onDragDone: (details) =>
                          unawaited(_handleCanvasFileDrop(details, activePage)),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          pageView,
                          Positioned.fill(
                            child: IgnorePointer(
                              ignoring: true,
                              child: Obx(() {
                                if (!_isDragOverCanvas.isTrue) {
                                  return const SizedBox.shrink();
                                }
                                return const DeskLinkDropCanvasOverlay();
                              }),
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                ),
              ),
            ],
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Obx(() {
              final isFullscreen = stateGlobal.fullscreen.isTrue;
              final showBar = !isFullscreen && stateGlobal.showTabBar.isTrue;
              if (!showBar || !_sessionBarAutoHide.isTrue) {
                return const SizedBox.shrink();
              }
              return _buildTopBar(context, tabController.state.value);
            }),
          ),
          Obx(() {
            final activePage =
                _activeRemotePageFrom(tabController.state.value);
            final ccOpen = _controlCenterOpen.isTrue && activePage != null;
            final statsOpen = _networkStatsOpen.isTrue && activePage != null;
            final anyOpen = ccOpen || statsOpen;
            final isFullscreen = stateGlobal.fullscreen.isTrue;
            final showBar = !isFullscreen && stateGlobal.showTabBar.isTrue;
            final dockedBarVisible = showBar && !_sessionBarAutoHide.isTrue;
            final topOffset = isFullscreen
                ? 54.0
                : (dockedBarVisible ? kDeskLinkRemoteBarHeight + 4.0 : 44.0);
            final windowSize = MediaQuery.sizeOf(context);
            final maxHeight = math.max(
              220.0,
              windowSize.height - topOffset - 12.0,
            );
            final statsAnchor =
                statsOpen ? _measureAnchorRect(_networkStatsAnchorKey) : null;
            final statsLeft = (statsAnchor?.left ?? 230.0)
                .clamp(
                  8.0,
                  math.max(8.0, windowSize.width - 292.0 - 8.0),
                )
                .toDouble();
            final ccAnchor =
                ccOpen ? _measureAnchorRect(_controlCenterAnchorKey) : null;
            final ccLeft = (ccAnchor != null
                    ? ccAnchor.right - 248.0
                    : windowSize.width - 248.0 - 12.0)
                .clamp(
                  8.0,
                  math.max(8.0, windowSize.width - 248.0 - 8.0),
                )
                .toDouble();

            return Stack(
              children: [
                Positioned(
                  top: showBar ? kDeskLinkRemoteBarHeight : 0,
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    ignoring: !anyOpen,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _closeOverlays(restoreFocus: true),
                      child: const ColoredBox(color: Colors.transparent),
                    ),
                  ),
                ),
                Positioned(
                  top: topOffset,
                  left: statsLeft,
                  child: IgnorePointer(
                    ignoring: !statsOpen,
                    child: ExcludeFocus(
                      excluding: !statsOpen,
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 160),
                        reverseDuration: const Duration(milliseconds: 120),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (child, animation) {
                          return FadeTransition(
                            opacity: animation,
                            child: ScaleTransition(
                              scale: Tween<double>(begin: 0.96, end: 1.0)
                                  .animate(animation),
                              alignment: Alignment.topLeft,
                              child: child,
                            ),
                          );
                        },
                        child: statsOpen
                            ? CallbackShortcuts(
                                key: const ValueKey('network-stats-open'),
                                bindings: <ShortcutActivator, VoidCallback>{
                                  const SingleActivator(
                                      LogicalKeyboardKey.escape): () {
                                    _closeOverlays(restoreFocus: true);
                                  },
                                },
                                child: Focus(
                                  autofocus: true,
                                  child: ConstrainedBox(
                                    constraints:
                                        BoxConstraints(maxHeight: maxHeight),
                                    child: SingleChildScrollView(
                                      child: _buildNetworkStatsOverlay(
                                        context,
                                        activePage,
                                      ),
                                    ),
                                  ),
                                ),
                              )
                            : const SizedBox.shrink(
                                key: ValueKey('network-stats-closed'),
                              ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: topOffset,
                  left: ccLeft,
                  child: IgnorePointer(
                    ignoring: !ccOpen,
                    child: ExcludeFocus(
                      excluding: !ccOpen,
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 180),
                        reverseDuration: const Duration(milliseconds: 140),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (child, animation) {
                          return FadeTransition(
                            opacity: animation,
                            child: ScaleTransition(
                              scale: Tween<double>(begin: 0.96, end: 1.0)
                                  .animate(animation),
                              alignment: Alignment.topRight,
                              child: child,
                            ),
                          );
                        },
                        child: ccOpen
                            ? CallbackShortcuts(
                                key: const ValueKey('control-center-open'),
                                bindings: <ShortcutActivator, VoidCallback>{
                                  const SingleActivator(
                                      LogicalKeyboardKey.escape): () {
                                    _closeOverlays(restoreFocus: true);
                                  },
                                },
                                child: Focus(
                                  autofocus: true,
                                  child: ConstrainedBox(
                                    constraints:
                                        BoxConstraints(maxHeight: maxHeight),
                                    child: _buildControlCenterOverlay(
                                      context,
                                      activePage,
                                    ),
                                  ),
                                ),
                              )
                            : const SizedBox.shrink(
                                key: ValueKey('control-center-closed'),
                              ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          }),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: IgnorePointer(
              ignoring: true,
              child: Obx(() {
                final isFullscreen = stateGlobal.fullscreen.isTrue;
                final showBar = !isFullscreen && stateGlobal.showTabBar.isTrue;
                final dockedBarVisible = showBar && !_sessionBarAutoHide.isTrue;
                final topOffset = isFullscreen
                    ? 54.0
                    : (dockedBarVisible
                        ? kDeskLinkRemoteBarHeight + 10.0
                        : 14.0);
                final label = _switchStatusLabel.value;
                return Padding(
                  padding: EdgeInsets.only(top: topOffset),
                  child: Center(
                    child: AnimatedSwitcher(
                      duration: DeskLinkMotion.effectiveDuration(
                        context,
                        DeskLinkMotion.toastEnter,
                      ),
                      reverseDuration: DeskLinkMotion.effectiveDuration(
                        context,
                        DeskLinkMotion.toastExit,
                      ),
                      child: label == null
                          ? const SizedBox.shrink()
                          : DeskLinkSwitchStatusCapsule(
                              key: const ValueKey(
                                'desklink-switch-status-capsule',
                              ),
                              label: label,
                            ),
                    ),
                  ),
                );
              }),
            ),
          ),
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: Obx(() {
              final activePage =
                  _activeRemotePageFrom(tabController.state.value);
              final ffi = activePage?.ffiOrNull;
              if (ffi == null || _dropTransferJobIds.isEmpty) {
                return const SizedBox.shrink();
              }
              final trackedIds = _dropTransferJobIds.toSet();
              final trackedJobs = ffi.fileModel.jobController.jobTable
                  .where((j) => trackedIds.contains(j.id))
                  .toList(growable: false);
              if (trackedJobs.isEmpty) {
                return const SizedBox.shrink();
              }
              final allDone = trackedJobs.every(
                (j) => j.state == JobState.done || j.state == JobState.error,
              );
              if (allDone && _dropTransferDismissTimer == null) {
                _dropTransferDismissTimer =
                    Timer(const Duration(milliseconds: 2500), () {
                  _dropTransferDismissTimer = null;
                  if (mounted) {
                    _dropTransferJobIds.clear();
                  }
                });
              } else if (!allDone && _dropTransferDismissTimer != null) {
                _dropTransferDismissTimer?.cancel();
                _dropTransferDismissTimer = null;
              }
              final windowWidth = MediaQuery.sizeOf(context).width;
              final bottomOffset =
                  (_weakNetworkPillVisible.isTrue && windowWidth < 860)
                      ? 66.0
                      : 16.0;
              return Padding(
                padding: EdgeInsets.only(bottom: bottomOffset),
                child: Center(
                  child: DeskLinkDropTransferPill(
                    jobs: trackedJobs,
                    onCancel: () => _cancelDropTransferJobs(ffi.fileModel),
                  ),
                ),
              );
            }),
          ),
          Positioned(
            left: 16,
            bottom: 16,
            child: Obx(() {
              final activePage =
                  _activeRemotePageFrom(tabController.state.value);
              if (!_weakNetworkPillVisible.isTrue || activePage == null) {
                return const SizedBox.shrink();
              }
              return DeskLinkWeakNetworkPill(
                onSwitchSmooth: () => unawaited(_applySmoothProfile(activePage)),
                onDismiss: () => _dismissWeakNetworkPill(activePage),
              );
            }),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Obx(() {
              if (!stateGlobal.fullscreen.isTrue) {
                return const SizedBox.shrink();
              }
              final tabState = tabController.state.value;
              final activeTab = _activeTabFrom(tabState);
              final activePage = activeTab?.page is RemotePage
                  ? activeTab!.page as RemotePage
                  : null;
              return Align(
                alignment: Alignment.topCenter,
                child: _buildFullscreenFloatingBar(activeTab, activePage),
              );
            }),
          ),
        ],
      ),
    );
    final tabWidget = isLinux
        ? buildVirtualWindowFrame(context, child)
        : workaroundWindowBorder(
            context,
            Obx(() => Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                        color: MyTheme.color(context).border!,
                        width: stateGlobal.windowBorderWidth.value),
                  ),
                  child: child,
                )));
    return isMacOS || kUseCompatibleUiMode
        ? tabWidget
        : Obx(() => SubWindowDragToResizeArea(
              key: contentKey,
              child: tabWidget,
              // Specially configured for a better resize area and remote control.
              childPadding: kDragToResizeAreaPadding,
              resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
              enableResizeEdges: subWindowManagerEnableResizeEdges,
              windowId: stateGlobal.windowId,
            ));
  }

  void onRemoveId(String id) async {
    _controlCenterOpen.value = false;
    _networkStatsOpen.value = false;
    final normId = _normalizePeerId(id);
    _displayNamesByPeer.remove(normId);
    if (closeSessionOnDispose[id] != false) {
      _notifySessionStatus(id, 'closed');
    }

    if (tabController.state.value.tabs.isEmpty) {
      // Keep calling until the window status is hidden.
      //
      // Workaround for Windows:
      // If you click other buttons and close in msgbox within a very short period of time, the close may fail.
      // `await WindowController.fromWindowId(windowId()).close();`.
      Future<void> loopCloseWindow() async {
        int c = 0;
        final windowController = WindowController.fromWindowId(windowId());
        while (c < 20 &&
            tabController.state.value.tabs.isEmpty &&
            (!await windowController.isHidden())) {
          await windowController.close();
          await Future.delayed(Duration(milliseconds: 100));
          c++;
        }
      }

      loopCloseWindow();
    }
    ConnectionTypeState.delete(id);
    // Clean up relative mouse mode state for this peer.
    stateGlobal.relativeMouseModeState.remove(id);
    _update_remote_count();
  }

  int windowId() {
    return widget.params["windowId"];
  }

  Future<bool> handleWindowCloseButton() async {
    final tabs = List<TabInfo>.from(tabController.state.value.tabs);
    final connLength = tabs.length;
    if (connLength == 1) {
      if (await desktopTryShowTabAuditDialogCloseCancelled(
        id: tabs[0].key,
        tabController: tabController,
      )) {
        return false;
      }
    }
    bool res;
    if (connLength <= 1) {
      res = true;
    } else {
      if (!option2bool(kOptionEnableConfirmClosingTabs,
          bind.mainGetLocalOption(key: kOptionEnableConfirmClosingTabs))) {
        res = true;
      } else {
        res = await closeConfirmDialog();
      }
    }
    if (res) {
      for (final tab in tabs) {
        _displayNamesByPeer.remove(_normalizePeerId(tab.key));
        if (closeSessionOnDispose[tab.key] != false) {
          _notifySessionStatus(tab.key, 'closed');
        }
      }
      tabController.clear();
    }
    return res;
  }

  void _update_remote_count() =>
      RemoteCountState.find().value = tabController.length;

  Future<dynamic> _remoteMethodHandler(call, fromWindowId) async {
    debugPrint(
        "[Remote Page] call ${call.method} with args ${call.arguments} from window $fromWindowId");

    dynamic returnValue;
    // for simplify, just replace connectionId
    if (call.method == kWindowEventNewRemoteDesktop) {
      final args = jsonDecode(call.arguments);
      final id = args['id'] as String;
      final explicitDisplayName = args['displayName']?.toString();
      final resolvedDisplayName = _resolveDisplayName(
        id,
        explicitDisplayName: explicitDisplayName,
      );
      final targetNorm = _normalizePeerId(id);
      final existingIndex = tabController.state.value.tabs.indexWhere(
        (tab) => _normalizePeerId(tab.key) == targetNorm,
      );
      if (existingIndex >= 0) {
        tabController.jumpTo(existingIndex);
        await windowOnTop(windowId());
        _update_remote_count();
        return true;
      }

      final switchUuid = args['switch_uuid'];
      final sessionId = args['session_id'];
      final tabWindowId = args['tab_window_id'];
      final display = args['display'];
      final displays = args['displays'];
      final screenRect = parseParamScreenRect(args);
      final prePeerCount = tabController.length;
      Future.delayed(Duration.zero, () async {
        if (stateGlobal.fullscreen.isTrue) {
          await WindowController.fromWindowId(windowId()).setFullscreen(false);
          stateGlobal.setFullscreen(false, procWnd: false);
        }
        await setNewConnectWindowFrame(windowId(), id, prePeerCount,
            WindowType.RemoteDesktop, display, screenRect);
        Future.delayed(Duration(milliseconds: isWindows ? 100 : 0), () async {
          await windowOnTop(windowId());
        });
      });
      ConnectionTypeState.init(id);
      tabController.add(TabInfo(
        key: id,
        label: resolvedDisplayName,
        selectedIcon: selectedIcon,
        unselectedIcon: unselectedIcon,
        onTabCloseButton: () => _closeTabByKey(id),
        page: RemotePage(
          key: ValueKey(id),
          id: id,
          sessionId: sessionId == null ? null : SessionID(sessionId),
          tabWindowId: tabWindowId,
          display: display,
          displays: displays?.cast<int>(),
          password: args['password'],
          loginMethod: args['loginMethod'] ?? '',
          toolbarState: ToolbarState(),
          tabController: tabController,
          switchUuid: switchUuid,
          forceRelay: args['forceRelay'],
          isSharedPassword: args['isSharedPassword'],
          displayName: resolvedDisplayName,
          viewOnly: args['viewOnly'] == true,
        ),
      ));
      _notifySessionStatus(id, 'connecting');
    } else if (call.method == kWindowDisableGrabKeyboard) {
      // ???
    } else if (call.method == "onDestroy") {
      tabController.clear();
    } else if (call.method == kWindowActionRebuild) {
      reloadCurrentWindow();
    } else if (call.method == kWindowEventActiveSession) {
      final targetNorm = _normalizePeerId(call.arguments?.toString() ?? '');
      final matchIndex = tabController.state.value.tabs.indexWhere(
        (tab) => _normalizePeerId(tab.key) == targetNorm,
      );
      final jumpOk = matchIndex >= 0 && tabController.jumpTo(matchIndex);
      if (jumpOk) {
        await windowOnTop(windowId());
      }
      return jumpOk;
    } else if (call.method == kWindowEventCloseSession) {
      final targetNorm = _normalizePeerId(call.arguments?.toString() ?? '');
      final matchingTab = tabController.state.value.tabs.firstWhereOrNull(
        (tab) => _normalizePeerId(tab.key) == targetNorm,
      );
      if (matchingTab != null) {
        _controlCenterOpen.value = false;
        _networkStatsOpen.value = false;
        tabController.closeBy(matchingTab.key);
        return true;
      }
      return false;
    } else if (call.method == kWindowEventActiveDisplaySession) {
      final args = jsonDecode(call.arguments);
      final id = args['id']?.toString() ?? '';
      final display = args['display'];
      final targetNorm = _normalizePeerId(id);
      var jumpOk = tabController.jumpToByKeyAndDisplay(id, display);
      if (!jumpOk && targetNorm.isNotEmpty) {
        for (int i = 0; i < tabController.state.value.tabs.length; i++) {
          final tab = tabController.state.value.tabs[i];
          if (_normalizePeerId(tab.key) == targetNorm &&
              tab.page is RemotePage) {
            final ffi = (tab.page as RemotePage).ffiOrNull;
            if (ffi != null && ffi.ffiModel.pi.currentDisplay == display) {
              jumpOk = tabController.jumpTo(i, callOnSelected: true);
              break;
            }
          }
        }
      }
      if (jumpOk) {
        await windowOnTop(windowId());
      }
      return jumpOk;
    } else if (call.method == kWindowEventGetRemoteList) {
      return tabController.state.value.tabs
          .map((e) => e.key)
          .toList()
          .join(',');
    } else if (call.method == kWindowEventGetSessionIdList) {
      return tabController.state.value.tabs
          .map((e) => '${e.key},${(e.page as RemotePage).ffi.sessionId}')
          .toList()
          .join(';');
    } else if (call.method == kWindowEventGetCachedSessionData) {
      // Ready to show new window and close old tab.
      final args = jsonDecode(call.arguments);
      final id = args['id'];
      final close = args['close'];
      RemotePage? remotePage;
      try {
        remotePage = tabController.state.value.tabs
            .firstWhere((tab) => tab.key == id)
            .page as RemotePage;
        returnValue = remotePage.ffi.ffiModel.cachedPeerData.toString();
      } catch (e) {
        debugPrint('Failed to get cached session data: $e');
      }
      if (close && returnValue != null && remotePage != null) {
        remotePage.releaseMacOSInputForTabTransfer();
        closeSessionOnDispose[id] = false;
        tabController.closeBy(id);
      }
    } else if (call.method == kWindowEventRemoteWindowCoords) {
      final remotePage =
          tabController.state.value.selectedTabInfo.page as RemotePage;
      final ffi = remotePage.ffi;
      final displayRect = ffi.ffiModel.displaysRect();
      if (displayRect != null) {
        final wc = WindowController.fromWindowId(windowId());
        Rect? frame;
        try {
          frame = await wc.getFrame();
        } catch (e) {
          debugPrint(
              "Failed to get frame of window $windowId, it may be hidden");
        }
        if (frame != null) {
          ffi.cursorModel.moveLocal(0, 0);
          final coords = RemoteWindowCoords(
              frame,
              CanvasCoords.fromCanvasModel(ffi.canvasModel),
              CursorCoords.fromCursorModel(ffi.cursorModel),
              displayRect);
          returnValue = jsonEncode(coords.toJson());
        }
      }
    } else if (call.method == kWindowEventSetFullscreen) {
      stateGlobal.setFullscreen(call.arguments == 'true');
    }
    _update_remote_count();
    return returnValue;
  }
}

/// Non-blocking top-center matte capsule shown briefly while switching displays
/// or remote resolutions.
class DeskLinkSwitchStatusCapsule extends StatelessWidget {
  final String label;

  const DeskLinkSwitchStatusCapsule({
    super.key,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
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
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.sync_rounded,
            size: 14,
            color: DeskLinkTheme.actionBlue(context),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: DeskLinkTypeScale.caption(
                context,
                color: DeskLinkTheme.textPrimary(context),
                fontWeight: FontWeight.w600,
                tabular: true,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Subtle dashed overlay shown over the remote canvas when dragging local files.
class DeskLinkDropCanvasOverlay extends StatelessWidget {
  const DeskLinkDropCanvasOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    final accent = DeskLinkTheme.actionBlue(context);
    return Container(
      key: const ValueKey('desklink-drop-canvas-overlay'),
      padding: const EdgeInsets.all(14),
      color: accent.withOpacity(0.06),
      child: CustomPaint(
        painter: _DashedBorderPainter(
          color: accent.withOpacity(0.75),
          strokeWidth: 2.0,
          radius: DeskLinkRadii.card,
        ),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: DeskLinkTheme.elevatedColor(context),
              borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
              border: Border.all(
                color: DeskLinkTheme.borderColor(context),
                width: 1.0,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.22),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.upload_file_rounded, size: 17, color: accent),
                const SizedBox(width: 8),
                Text(
                  '释放鼠标即可发送至远程主机',
                  style: DeskLinkTypeScale.body(
                    context,
                    color: DeskLinkTheme.textPrimary(context),
                    fontWeight: FontWeight.w600,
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

class _DashedBorderPainter extends CustomPainter {
  final Color color;
  final double strokeWidth;
  final double radius;

  const _DashedBorderPainter({
    required this.color,
    required this.strokeWidth,
    required this.radius,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect.deflate(strokeWidth / 2),
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke;

    const dashWidth = 8.0;
    const dashSpace = 5.0;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = math.min(distance + dashWidth, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance = next + dashSpace;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedBorderPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.radius != radius;
}

/// Compact bottom matte transfer progress pill for drag-and-drop uploads.
class DeskLinkDropTransferPill extends StatelessWidget {
  final List<JobProgress> jobs;
  final VoidCallback onCancel;

  const DeskLinkDropTransferPill({
    super.key,
    required this.jobs,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final accent = DeskLinkTheme.actionBlue(context);
    var totalBytes = 0;
    var finishedBytes = 0;
    var activeSpeed = 0.0;
    var hasActive = false;
    var hasError = false;
    for (final j in jobs) {
      totalBytes += j.totalSize;
      finishedBytes += j.state == JobState.done ? j.totalSize : j.finishedSize;
      if (j.state == JobState.inProgress || j.state == JobState.none) {
        hasActive = true;
        activeSpeed += j.speed;
      }
      if (j.state == JobState.error) {
        hasError = true;
      }
    }
    final double progress = totalBytes > 0
        ? (finishedBytes / totalBytes).clamp(0.0, 1.0)
        : (hasActive ? 0.0 : 1.0);
    final percentText = '${(progress * 100).round()}%';
    final primaryName = jobs.length == 1
        ? (jobs.first.fileName.isNotEmpty ? jobs.first.fileName : '文件传输')
        : '${jobs.length} 个文件';
    final statusDetail = hasError
        ? '传输失败'
        : (!hasActive
            ? '已完成'
            : (activeSpeed > 0
                ? '$percentText · ${readableFileSize(activeSpeed)}/s'
                : percentText));

    return Focus(
      canRequestFocus: false,
      descendantsAreFocusable: false,
      child: Material(
        color: Colors.transparent,
        child: Container(
          key: const ValueKey('desklink-drop-transfer-pill'),
          width: 312,
          padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
          decoration: BoxDecoration(
            color: DeskLinkTheme.elevatedColor(context),
            borderRadius: BorderRadius.circular(DeskLinkRadii.card),
            border: Border.all(
              color: DeskLinkTheme.borderColor(context),
              width: 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(isDark ? 0.34 : 0.10),
                blurRadius: 16,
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
                  Icon(
                    hasError
                        ? Icons.error_outline_rounded
                        : (hasActive
                            ? Icons.upload_file_rounded
                            : Icons.check_circle_outline_rounded),
                    size: 16,
                    color: hasError
                        ? DeskLinkTheme.dangerAccent(context)
                        : (hasActive
                            ? accent
                            : DeskLinkTheme.successAccent(context)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      primaryName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DeskLinkTypeScale.caption(
                        context,
                        color: DeskLinkTheme.textPrimary(context),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    statusDetail,
                    style: DeskLinkTypeScale.micro(
                      context,
                      color: hasError
                          ? DeskLinkTheme.dangerAccent(context)
                          : DeskLinkTheme.textMuted(context),
                      tabular: true,
                    ),
                  ),
                  const SizedBox(width: 6),
                  GestureDetector(
                    key: const ValueKey('desklink-drop-transfer-cancel'),
                    behavior: HitTestBehavior.opaque,
                    onTap: onCancel,
                    child: Tooltip(
                      message: hasActive ? '取消传输' : '关闭',
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: Icon(
                          Icons.close_rounded,
                          size: 15,
                          color: DeskLinkTheme.textMuted(context),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: hasError ? 1.0 : progress,
                  minHeight: 3.5,
                  backgroundColor: DeskLinkTheme.hairlineColor(context),
                  color: hasError
                      ? DeskLinkTheme.dangerAccent(context)
                      : (hasActive
                          ? accent
                          : DeskLinkTheme.successAccent(context)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Non-intrusive floating pill surfaced during sustained weak network (>4s)
/// offering 1-click downgrade to smooth mode without stealing keyboard focus.
class DeskLinkWeakNetworkPill extends StatelessWidget {
  final VoidCallback onSwitchSmooth;
  final VoidCallback onDismiss;

  const DeskLinkWeakNetworkPill({
    super.key,
    required this.onSwitchSmooth,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final accent = DeskLinkTheme.actionBlue(context);
    return Focus(
      canRequestFocus: false,
      descendantsAreFocusable: false,
      child: Material(
        color: Colors.transparent,
        child: Container(
          key: const ValueKey('desklink-weak-network-pill'),
          padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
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
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: DeskLinkTheme.warningColor,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '画面不够流畅，可降低画质',
                style: DeskLinkTypeScale.caption(
                  context,
                  color: DeskLinkTheme.textPrimary(context),
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 10),
              GestureDetector(
                key: const ValueKey('desklink-weak-network-switch-btn'),
                behavior: HitTestBehavior.opaque,
                onTap: onSwitchSmooth,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                    ),
                    child: const Text(
                      '切流畅档',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              GestureDetector(
                key: const ValueKey('desklink-weak-network-dismiss'),
                behavior: HitTestBehavior.opaque,
                onTap: onDismiss,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: DeskLinkTheme.textMuted(context),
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
