import 'dart:async';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart' show ValueListenable, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:flutter_hbb/models/state_model.dart';

import '../../consts.dart';
import '../../common/widgets/overlay.dart';
import '../../common/widgets/remote_input.dart';
import '../../common.dart';
import '../../common/widgets/dialog.dart';
import '../../common/widgets/toolbar.dart';
import '../../desklink/desklink_account_client.dart';
import '../../desklink/desklink_account_store.dart';
import '../../desklink/desklink_connection_stage.dart';
import '../../desklink/desklink_relay_notice.dart';
import '../../desklink/desklink_motion.dart';
import '../../desklink/session_metrics_hud.dart';
import '../../models/model.dart';
import '../../models/input_model.dart';
import '../../models/platform_model.dart';
import '../../models/shortcut_model.dart';
import '../../common/shared_state.dart';
import '../../utils/image.dart';
import '../widgets/remote_toolbar.dart';
import '../widgets/kb_layout_type_chooser.dart';
import '../widgets/tabbar_widget.dart';
import 'macos_full_screen_focus_recovery.dart';

import 'package:flutter_hbb/native/custom_cursor.dart'
    if (dart.library.html) 'package:flutter_hbb/web/custom_cursor.dart';

final SimpleWrapper<bool> _firstEnterImage = SimpleWrapper(false);

// Used to skip session close if "move to new window" is clicked.
final Map<String, bool> closeSessionOnDispose = {};

class RemotePage extends StatefulWidget {
  RemotePage({
    Key? key,
    required this.id,
    required this.toolbarState,
    this.sessionId,
    this.tabWindowId,
    this.password,
    this.loginMethod = '',
    this.display,
    this.displays,
    this.tabController,
    this.switchUuid,
    this.forceRelay,
    this.isSharedPassword,
    this.displayName,
    this.viewOnly = false,
  }) : super(key: key) {
    initSharedStates(id);
  }

  final String id;
  final SessionID? sessionId;
  final int? tabWindowId;
  final int? display;
  final List<int>? displays;
  final String? password;
  final String loginMethod;
  final ToolbarState toolbarState;
  final String? switchUuid;
  final bool? forceRelay;
  final bool? isSharedPassword;
  final String? displayName;
  final bool viewOnly;
  final SimpleWrapper<State<RemotePage>?> _lastState = SimpleWrapper(null);
  final DesktopTabController? tabController;

  FFI get ffi => (_lastState.value! as _RemotePageState)._ffi;

  bool get hasInitializedState => _lastState.value is _RemotePageState;

  bool get isMounted => (_lastState.value as _RemotePageState?)?.mounted ?? false;

  FFI? get ffiOrNull => (_lastState.value as _RemotePageState?)?._ffi;

  ValueListenable<DateTime?>? get connectedAtListenable =>
      (_lastState.value as _RemotePageState?)?.connectedAt;

  ValueListenable<bool>? get hasFirstFrameListenable =>
      (_lastState.value as _RemotePageState?)?.hasFirstFrame;

  DateTime? get connectedAt => connectedAtListenable?.value;

  bool get hasFirstFrame => hasFirstFrameListenable?.value ?? false;

  void releaseMacOSInputForTabTransfer() {
    if (!isMacOS) return;
    // Release before removing the source tab. Its delayed disposal must not
    // disable a native keyboard hook already acquired by the destination page.
    (_lastState.value! as _RemotePageState)._releaseMacOSRemoteInput();
  }

  void releaseKeyboardForLocalOverlay() {
    (_lastState.value as _RemotePageState?)?._releaseKeyboardForLocalOverlay();
  }

  void restoreKeyboardAfterLocalOverlay() {
    (_lastState.value as _RemotePageState?)?._restoreKeyboardAfterLocalOverlay();
  }

  @override
  State<RemotePage> createState() {
    final state = _RemotePageState(id);
    _lastState.value = state;
    return state;
  }
}

class _RemotePageState extends State<RemotePage>
    with
        AutomaticKeepAliveClientMixin,
        MultiWindowListener,
        WidgetsBindingObserver,
        TickerProviderStateMixin {
  Timer? _timer;
  String keyboardMode = "legacy";
  bool _isWindowBlur = false;
  // Known macOS remote-input trade-offs (kept simple intentionally):
  // 1. Dialogs rely on FocusNode loss plus middleBlocked, not mirrored dialog
  //    state. Reproduce: activate remote input, open a dialog, then type.
  // 2. Delayed fullscreen recovery can race a local-control focus change; no
  //    owner state is added. Reproduce: focus the toolbar during a Space switch.
  // 3. Input-source switching releases native input without updating this
  //    page's cache. Reproduce: switch sources, then type before and after
  //    clicking the remote image; the click reasserts input.
  // These latches compensate for out-of-order macOS focus events. Treat them
  // as coupled when changing a transition or _syncMacOSKeyboardGrab().
  AppLifecycleState? _macOSLifecycleState;
  bool _macOSLocalFocusLost = false;
  bool _macOSInputActive = false;
  bool _macOSInputSuppressed = false;
  final _macOSFullScreenFocusRecovery = MacOSFullScreenFocusRecovery();
  bool _macOSExplicitFocusRequestPending = false;
  StreamSubscription<DesktopTabState>? _tabStateSubscription;
  final _cursorOverImage = false.obs;
  late RxBool _showRemoteCursor;
  late RxBool _zoomCursor;
  late RxBool _remoteCursorMoved;
  late RxBool _keyboardEnabled;
  final _uniqueKey = UniqueKey();

  final _blockableOverlayState = BlockableOverlayState();

  final FocusNode _rawKeyFocusNode = FocusNode(debugLabel: "rawkeyFocusNode");

  // Debounce timer for pointer lock center updates during window events.
  // Uses kDefaultPointerLockCenterThrottleMs from consts.dart for the duration.
  Timer? _pointerLockCenterDebounceTimer;

  final ValueNotifier<DateTime?> connectedAt = ValueNotifier<DateTime?>(null);
  final ValueNotifier<bool> hasFirstFrame = ValueNotifier<bool>(false);

  late FFI _ffi;
  Worker? _waylandKeyboardModeWorker;
  Worker? _piSetWorker;
  Worker? _waitForFirstImageWorker;
  bool _waylandKeyboardModeNormalized = false;
  bool _waylandKeyboardModeNormalizing = false;
  bool _forcedViewOnlyByLaunch = false;
  bool _ownsConnectionTypeState = false;
  final RxBool _hasRenderedFirstFrame = false.obs;
  final RxBool _stageFadeCompleted = false.obs;
  final RxBool _isReconnecting = false.obs;
  final RxInt _reconnectAttempt = 0.obs;
  final RxInt _reconnectTick = 0.obs;
  final RxBool _relayRetryRequested = false.obs;
  DateTime? _reconnectStartedAt;
  Timer? _reconnectElapsedTimer;
  int _lastQualityResetSeq = 0;

  SessionID get sessionId => _ffi.sessionId;

  _RemotePageState(String id) {
    _initStates(id);
  }

  void _initStates(String id) {
    _zoomCursor = PeerBoolOption.find(id, kOptionZoomCursor);
    _showRemoteCursor = ShowRemoteCursorState.find(id);
    _keyboardEnabled = KeyboardEnabledState.find(id);
    _remoteCursorMoved = RemoteCursorMovedState.find(id);
  }

  String get _normalizedPeerId => DeskLinkAccountStore.normalizePeerId(
        widget.id.split('?').first.split('/').first,
      );

  DeskLinkDeviceInfo? _findCachedStoreDevice(String normalizedId) {
    if (isTest || normalizedId.isEmpty) return null;
    try {
      for (final device in DeskLinkAccountStore.instance.devices) {
        if (DeskLinkAccountStore.normalizePeerId(device.peerId) ==
            normalizedId) {
          return device;
        }
      }
    } catch (_) {}
    return null;
  }

  String _resolveTargetDeviceName({DeskLinkDeviceInfo? storeDevice}) {
    final normalizedId = _normalizedPeerId;
    final formattedId = normalizedId.isEmpty ? '' : formatID(normalizedId);
    final explicit = widget.displayName?.trim() ?? '';
    if (explicit.isNotEmpty && explicit != formattedId) {
      return explicit;
    }
    final storeName = storeDevice?.displayName.trim() ?? '';
    if (storeName.isNotEmpty) return storeName;
    try {
      final alias =
          bind.mainGetPeerOptionSync(id: widget.id, key: 'alias').trim();
      if (alias.isNotEmpty) return alias;
    } catch (_) {}
    final hostname = _ffi.ffiModel.pi.hostname.trim();
    if (hostname.isNotEmpty) return hostname;
    return explicit;
  }

  void _handleCloseSession() {
    final tabController = widget.tabController;
    if (tabController != null && tabController.onRemoved != null) {
      tabController.closeBy(widget.id);
      return;
    }
    if (!isDesktop || Get.isRegistered<DesktopTabController>()) {
      closeConnection(id: widget.id);
    }
  }

  void _retryViaRelay() {
    if (!mounted || _ffi.closed) return;
    _relayRetryRequested.value = true;
    _ffi.ffiModel.reconnect(_ffi.dialogManager, sessionId, true);
  }

  void _retryReconnectNow() {
    if (!mounted || _ffi.closed) return;
    _ffi.ffiModel.reconnect(_ffi.dialogManager, sessionId, false);
  }

  void _enterReconnectingState() {
    if (!mounted || _ffi.closed) return;
    _reconnectStartedAt ??= DateTime.now();
    _reconnectAttempt.value += 1;
    _isReconnecting.value = true;
    _ffi.dialogManager.setConnectingStageHosted(true);
    if (!isTest && _reconnectElapsedTimer == null) {
      _reconnectElapsedTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) {
          if (!mounted || _ffi.closed || _isReconnecting.isFalse) {
            _reconnectElapsedTimer?.cancel();
            _reconnectElapsedTimer = null;
            return;
          }
          _reconnectTick.value += 1;
        },
      );
    }
  }

  void _exitReconnectingState() {
    _reconnectElapsedTimer?.cancel();
    _reconnectElapsedTimer = null;
    _reconnectStartedAt = null;
    _reconnectAttempt.value = 0;
    if (_isReconnecting.value) {
      _isReconnecting.value = false;
    }
    if (_hasRenderedFirstFrame.value) {
      _ffi.dialogManager.setConnectingStageHosted(false);
    }
  }

  void _onQualityMonitorUpdated() {
    if (!mounted || _ffi.closed) return;
    final nextSeq = _ffi.qualityMonitorModel.resetSeq;
    if (_lastQualityResetSeq == nextSeq) return;
    _lastQualityResetSeq = nextSeq;
    if (_hasRenderedFirstFrame.value) {
      _enterReconnectingState();
    }
  }

  void _onVideoFrameArrived() {
    if (!mounted || _ffi.closed) return;
    if (_isReconnecting.value && _ffi.ffiModel.waitForFirstImage.isFalse) {
      _exitReconnectingState();
    }
  }

  void _handleFirstImageArrived() {
    if (!mounted || _ffi.closed) return;
    if (!_hasRenderedFirstFrame.value) {
      _hasRenderedFirstFrame.value = true;
    }
    _exitReconnectingState();
  }

  void _syncFirstFrameReadyState({bool fromInit = false}) {
    if (!mounted || _ffi.closed) return;
    final imageReady = _ffi.ffiModel.pi.isSet.isTrue &&
        _ffi.ffiModel.waitForFirstImage.isFalse;
    if (imageReady) {
      if (!_hasRenderedFirstFrame.value) {
        _hasRenderedFirstFrame.value = true;
        if (fromInit) {
          _stageFadeCompleted.value = true;
        }
        if (DateTime.now().difference(togglePrivacyModeTime) >
            const Duration(milliseconds: 3000)) {
          _ffi.dialogManager.dismissAll();
          _blockableOverlayState.setMiddleBlocked(false);
        }
      }
      _exitReconnectingState();
    }
  }

  void _notifyMainWindowSessionStatus(String status) {
    if (!isDesktop || isTest) return;
    try {
      unawaited(
        DesktopMultiWindow.invokeMethod(
          kMainWindowId,
          kWindowEventSessionStatus,
          <String, dynamic>{
            'peer_id': widget.id,
            'status': status,
          },
        ).catchError((_) {}),
      );
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    _ffi = FFI(widget.sessionId);
    if (!Get.isRegistered<ConnectionType>(
        tag: ConnectionTypeState.tag(widget.id))) {
      ConnectionTypeState.init(widget.id);
      _ownsConnectionTypeState = true;
    }
    _lastQualityResetSeq = _ffi.qualityMonitorModel.resetSeq;
    _ffi.qualityMonitorModel.addListener(_onQualityMonitorUpdated);
    _ffi.imageModel.videoFrameArrivalPulse.addListener(_onVideoFrameArrived);
    _ffi.dialogManager.setConnectingStageHosted(true);
    _notifyMainWindowSessionStatus('connecting');
    if (isMacOS) {
      // SchedulerBinding.instance.lifecycleState is null in the first connection in a new window.
      _macOSLifecycleState = SchedulerBinding.instance.lifecycleState;
      WidgetsBinding.instance.addObserver(this);
      _tabStateSubscription =
          widget.tabController?.state.listen(_onMacOSTabStateChanged);
    }
    Get.put<FFI>(_ffi, tag: widget.id);
    _ffi.imageModel.addCallbackOnFirstImage((String peerId) {
      hasFirstFrame.value = true;
      connectedAt.value ??= DateTime.now();
      _handleFirstImageArrived();
      _notifyMainWindowSessionStatus('connected');
      _ffi.canvasModel.activateLocalCursor();
      showKBLayoutTypeChooserIfNeeded(
          _ffi.ffiModel.pi.platform, _ffi.dialogManager);
      _ffi.recordingModel
          .updateStatus(bind.sessionGetIsRecording(sessionId: _ffi.sessionId));
      // Seed shortcut action callbacks once the session is ready, so that
      // global keyboard shortcuts work even if the user never opens the
      // toolbar menu. The returned list is intentionally discarded — the
      // side effect of registering callbacks (inside toolbarControls) is
      // what we want here.
      if (mounted) {
        toolbarControls(context, widget.id, _ffi);
        registerSessionShortcutActions(_ffi,
            tabController: widget.tabController,
            toolbarState: widget.toolbarState);
        registerToolbarShortcuts(context, widget.id, _ffi);
      }
    });
    _ffi.canvasModel.initializeEdgeScrollFallback(this);
    _ffi.start(
      widget.id,
      password: widget.password,
      loginMethod: widget.loginMethod,
      isSharedPassword: widget.isSharedPassword,
      switchUuid: widget.switchUuid,
      forceRelay: widget.forceRelay,
      tabWindowId: widget.tabWindowId,
      display: widget.display,
      displays: widget.displays,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      if (!mounted ||
          _hasRenderedFirstFrame.value ||
          _ffi.ffiModel.waitForFirstImage.isFalse) {
        return;
      }
      final targetName =
          _resolveTargetDeviceName(storeDevice: _findCachedStoreDevice(_normalizedPeerId));
      final connectingText = targetName.isNotEmpty
          ? '正在连接 $targetName...'
          : translate('Connecting...');
      _ffi.dialogManager
          .showLoading(connectingText, onCancel: _handleCloseSession);
    });
    WakelockManager.enable(_uniqueKey);

    _ffi.ffiModel.updateEventListener(sessionId, widget.id);
    _ffi.qualityMonitorModel.checkShowQualityMonitor(sessionId);
    _ffi.dialogManager.loadMobileActionsOverlayVisible();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Session option should be set after models.dart/FFI.start
      _showRemoteCursor.value = bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'show-remote-cursor');
      _zoomCursor.value = bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: kOptionZoomCursor);
      if (widget.viewOnly) {
        unawaited(_applyLaunchViewOnly());
      }
    });
    DesktopMultiWindow.addListener(this);
    // if (!_isCustomCursorInited) {
    //   customCursorController.registerNeedUpdateCursorCallback(
    //       (String? lastKey, String? currentKey) async {
    //     if (_firstEnterImage.value) {
    //       _firstEnterImage.value = false;
    //       return true;
    //     }
    //     return lastKey == null || lastKey != currentKey;
    //   });
    //   _isCustomCursorInited = true;
    // }

    _blockableOverlayState.applyFfi(_ffi);
    // Call onSelected in post frame callback, since we cannot guarantee that the callback will not call setState.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.tabController?.onSelected?.call(widget.id);
    });

    // Register callback to cancel debounce timer when relative mouse mode is disabled
    _ffi.inputModel.onRelativeMouseModeDisabled =
        _cancelPointerLockCenterDebounceTimer;

    _waylandKeyboardModeWorker = ever(_ffi.ffiModel.pi.isSet, (bool isSet) {
      if (isSet) {
        unawaited(_normalizeWaylandKeyboardModeIfNeeded());
        if (widget.viewOnly) {
          unawaited(_applyLaunchViewOnly());
        }
      }
    });
    if (_ffi.ffiModel.pi.isSet.value) {
      unawaited(_normalizeWaylandKeyboardModeIfNeeded());
      if (widget.viewOnly) {
        unawaited(_applyLaunchViewOnly());
      }
    }
    _piSetWorker =
        ever(_ffi.ffiModel.pi.isSet, (_) => _syncFirstFrameReadyState());
    _waitForFirstImageWorker = ever(
        _ffi.ffiModel.waitForFirstImage, (_) => _syncFirstFrameReadyState());
    _syncFirstFrameReadyState(fromInit: true);
  }

  Future<void> _applyLaunchViewOnly() async {
    if (!widget.viewOnly || !mounted || _ffi.closed) return;
    try {
      final current = bind.sessionGetToggleOptionSync(
        sessionId: sessionId,
        arg: kOptionToggleViewOnly,
      );
      if (!current) {
        await bind.sessionToggleOption(
          sessionId: sessionId,
          value: kOptionToggleViewOnly,
        );
        _forcedViewOnlyByLaunch = true;
      }
      _ffi.ffiModel.setViewOnly(widget.id, true);
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _normalizeWaylandKeyboardModeIfNeeded() async {
    if (!mounted ||
        _waylandKeyboardModeNormalized ||
        _waylandKeyboardModeNormalizing) {
      return;
    }
    _waylandKeyboardModeNormalizing = true;
    try {
      final pi = _ffi.ffiModel.pi;
      if (pi.platform != kPeerPlatformLinux || !pi.isWayland) return;
      final mapSupported = bind.sessionIsKeyboardModeSupported(
          sessionId: sessionId, mode: kKeyMapMode);
      if (!mapSupported) return;
      final current = await bind.sessionGetKeyboardMode(sessionId: sessionId);
      if (!mounted) return;
      if (current == kKeyMapMode) {
        _waylandKeyboardModeNormalized = true;
        return;
      }
      await bind.sessionSetKeyboardMode(
          sessionId: sessionId, value: kKeyMapMode);
      if (!mounted) return;
      await _ffi.inputModel.updateKeyboardMode();
      if (!mounted) return;
      _waylandKeyboardModeNormalized = true;
    } catch (e, st) {
      debugPrint('Failed to normalize Wayland keyboard mode: $e');
      debugPrintStack(stackTrace: st);
    } finally {
      _waylandKeyboardModeNormalizing = false;
    }
  }

  /// Cancel the pointer lock center debounce timer
  void _cancelPointerLockCenterDebounceTimer() {
    _pointerLockCenterDebounceTimer?.cancel();
    _pointerLockCenterDebounceTimer = null;
  }

  bool get _isSelectedTab {
    final controller = widget.tabController;
    if (controller == null) return true;
    final tabState = controller.state.value;
    final selected = tabState.selected;
    return selected >= 0 &&
        selected < tabState.tabs.length &&
        tabState.tabs[selected].key == widget.id;
  }

  // Every Windows requestFocus() must pass this, or a blocking dialog or an
  // inactive tab could hand remote input to this page.
  bool get _windowsCanFocusRemoteInput =>
      _isSelectedTab && _blockableOverlayState.middleBlocked.isFalse;

  bool get _isMacOSKeyboardContextActive {
    return stateGlobal.isFocused.value && !_isWindowBlur && _isSelectedTab;
  }

  void _onMacOSTabStateChanged(DesktopTabState _) {
    if (!_isSelectedTab) {
      _macOSFullScreenFocusRecovery.cancel();
      _syncMacOSKeyboardGrab();
      return;
    }
    // Tab listeners run synchronously. Defer the selected page so the previous
    // page releases first; a late leave from it can disable the new session.
    scheduleMicrotask(() {
      if (mounted) {
        _syncMacOSKeyboardGrab(reassert: true);
      }
    });
  }

  void _releaseMacOSRemoteInput() {
    _macOSFullScreenFocusRecovery.cancel();
    _macOSExplicitFocusRequestPending = false;
    _macOSInputSuppressed = true;
    _macOSLocalFocusLost = true;
    _ffi.inputModel.enterOrLeave(false);
    _macOSInputActive = false;
    _rawKeyFocusNode.unfocus();
  }

  void _releaseKeyboardForLocalOverlay() {
    _rawKeyFocusNode.unfocus();
    if (isWindows) {
      _ffi.inputModel.enterOrLeave(false);
    }
  }

  void _restoreKeyboardAfterLocalOverlay() {
    if (!mounted) return;
    if (isWindows) {
      if (!_isWindowBlur && _windowsCanFocusRemoteInput) {
        _rawKeyFocusNode.requestFocus();
        _ffi.inputModel.enterOrLeave(true);
      }
    } else if (isMacOS) {
      if (_isMacOSKeyboardContextActive &&
          _blockableOverlayState.middleBlocked.isFalse) {
        _macOSLocalFocusLost = false;
        _syncMacOSKeyboardGrab(reassert: true, allowInactiveLifecycle: true);
      }
    } else {
      if (_isSelectedTab && _blockableOverlayState.middleBlocked.isFalse) {
        _rawKeyFocusNode.requestFocus();
        _ffi.inputModel.enterOrLeave(true);
      }
    }
  }

  void _onMacOSFocusChange() {
    // requestFocus() notifies later; only a recorded explicit request may clear
    // the local-focus-loss latch.
    if (_rawKeyFocusNode.hasPrimaryFocus) {
      final explicitRequest = _macOSExplicitFocusRequestPending;
      _macOSExplicitFocusRequestPending = false;
      if (explicitRequest && _isMacOSKeyboardContextActive) {
        _macOSLocalFocusLost = false;
      }
      _syncMacOSKeyboardGrab(allowInactiveLifecycle: explicitRequest);
    } else {
      if (_macOSInputActive) {
        _ffi.inputModel.enterOrLeave(false);
        _macOSInputActive = false;
      }
      if (_isMacOSKeyboardContextActive) {
        _macOSLocalFocusLost = true;
      }
    }
  }

  // 1. Sync the keyboard grab state with the current context.
  // 2. Call enterOrLeave() to update the input state in the FFI layer.
  // 3. Request or unfocus the raw key focus node based on the current context.
  // Flutter focus and native input are separate; native input activates only
  // after the FocusNode has primary focus.
  void _syncMacOSKeyboardGrab({
    bool reassert = false,
    bool allowInactiveLifecycle = false,
  }) {
    if (!isMacOS) return;
    // A secondary engine may stay hidden while its window is visible, so
    // explicit pointer/fullscreen recovery must bypass the global lifecycle.
    final lifecycleAllowsInput = allowInactiveLifecycle ||
        _macOSLifecycleState == null ||
        _macOSLifecycleState == AppLifecycleState.resumed;
    // Input stays pointer-gated except for focused fullscreen recovery, which
    // compensates when macOS omits PointerEnter during a Space switch.
    final shouldFocus = lifecycleAllowsInput &&
        _isMacOSKeyboardContextActive &&
        !_macOSInputSuppressed &&
        _blockableOverlayState.middleBlocked.isFalse &&
        _cursorOverImage.value &&
        !_macOSLocalFocusLost;
    final hasFocus = _rawKeyFocusNode.hasPrimaryFocus;
    final shouldActivateInput = shouldFocus && hasFocus;

    if (shouldActivateInput != _macOSInputActive ||
        (shouldActivateInput && reassert)) {
      _ffi.inputModel.enterOrLeave(shouldActivateInput);
    }
    _macOSInputActive = shouldActivateInput;

    if (!shouldFocus) {
      _macOSExplicitFocusRequestPending = false;
      if (hasFocus) _rawKeyFocusNode.unfocus();
    } else if (!hasFocus) {
      _macOSExplicitFocusRequestPending = allowInactiveLifecycle;
      _rawKeyFocusNode.requestFocus();
    } else {
      _macOSExplicitFocusRequestPending = false;
    }
  }

  void _restoreMacOSKeyboardAfterFullScreen({
    required int generation,
    bool allowHiddenLifecycle = false,
  }) {
    // Fullscreen callbacks preserve recovery while hidden. Native window focus
    // may bypass a stale hidden lifecycle for the newly visible Space.
    if (!_macOSFullScreenFocusRecovery.isCurrent(generation) ||
        (!allowHiddenLifecycle &&
            _macOSLifecycleState == AppLifecycleState.hidden)) {
      return;
    }
    final contextActive =
        stateGlobal.isFocused.value && !_isWindowBlur && _isSelectedTab;
    // macOS can focus a fullscreen Space without sending PointerEnter. Native
    // window focus is authoritative here; a later blur cancels this generation
    // before an off-screen window can restore input.
    final shouldInferPointerInside = !_cursorOverImage.value &&
        allowHiddenLifecycle &&
        stateGlobal.fullscreen.isTrue &&
        contextActive;
    final canRestore = contextActive &&
        _blockableOverlayState.middleBlocked.isFalse &&
        (_cursorOverImage.value || shouldInferPointerInside);
    if (!_macOSFullScreenFocusRecovery.consume(generation)) return;
    if (!canRestore) {
      // Consuming recovery here requires a later pointer/window/tab event.
      return;
    }
    if (shouldInferPointerInside) {
      _cursorOverImage.value = true;
    }
    _macOSLocalFocusLost = false;
    stateGlobal.getInputSource(force: true);
    _syncMacOSKeyboardGrab(reassert: true, allowInactiveLifecycle: true);
  }

  void _scheduleMacOSKeyboardAfterFullScreen({
    required int generation,
    bool allowHiddenLifecycle = false,
  }) {
    // Fullscreen can deliver FocusNode loss after its callback; wait for frame
    // completion and then advance one event-loop turn before restoring.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Timer.run(() {
        if (mounted) {
          _restoreMacOSKeyboardAfterFullScreen(
            generation: generation,
            allowHiddenLifecycle: allowHiddenLifecycle,
          );
        }
      });
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _queueMacOSKeyboardAfterFullScreen({
    bool allowHiddenLifecycle = false,
  }) {
    final generation = _macOSFullScreenFocusRecovery.queue();
    if (_macOSLifecycleState == AppLifecycleState.paused ||
        _macOSLifecycleState == AppLifecycleState.detached) {
      _macOSFullScreenFocusRecovery.cancel();
      return;
    }
    _scheduleMacOSKeyboardAfterFullScreen(
      generation: generation,
      allowHiddenLifecycle: allowHiddenLifecycle,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (!isMacOS || _macOSLifecycleState == state) return;
    _macOSLifecycleState = state;
    if (state == AppLifecycleState.resumed) {
      _syncMacOSKeyboardGrab(reassert: true);
    } else if (_macOSInputActive) {
      _ffi.inputModel.enterOrLeave(false);
      _macOSInputActive = false;
    }

    final generation = _macOSFullScreenFocusRecovery.pendingGeneration;
    if (generation == null) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.resumed) {
      _scheduleMacOSKeyboardAfterFullScreen(generation: generation);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _macOSFullScreenFocusRecovery.cancel();
    }
  }

  @override
  void onWindowBlur() {
    super.onWindowBlur();
    // On windows, we use `focus` way to handle keyboard better.
    // Now on Linux, there's some rdev issues which will break the input.
    // We disable the `focus` way for Linux temporarily.
    if (isWindows || isMacOS) {
      _isWindowBlur = true;
    }
    if (isMacOS) {
      _macOSFullScreenFocusRecovery.cancel();
      // A blur or Space switch may not emit PointerExit, so cursor state alone
      // cannot prevent the old remote surface from reclaiming the keyboard.
      _macOSLocalFocusLost = true;
    }
    if (isWindows) {
      // unfocus the primary-focus when the whole window is lost focus,
      // and let OS to handle events instead.
      _rawKeyFocusNode.unfocus();
    }
    stateGlobal.isFocused.value = false;
    _syncMacOSKeyboardGrab();

    // When window loses focus, temporarily release relative mouse mode constraints
    // to allow user to interact with other applications normally.
    // The cursor will be re-hidden and re-centered when window regains focus.
    if (_ffi.inputModel.relativeMouseMode.value) {
      _ffi.inputModel.onWindowBlur();
    }
  }

  @override
  void onWindowFocus() {
    super.onWindowFocus();
    // See [onWindowBlur].
    if (isWindows || isMacOS) {
      _isWindowBlur = false;
    }
    if (isMacOS) stateGlobal.getInputSource(force: true);
    stateGlobal.isFocused.value = true;

    // Normal macOS windows wait for PointerEnter or PointerDown. A focused
    // fullscreen Space queues delayed recovery; if this window blurs again, the
    // pending recovery is cancelled before native input can reactivate.
    // Regression: switch directly between fullscreen remote Spaces without
    // moving or clicking; only the newly focused session may receive input.
    if (isMacOS &&
        stateGlobal.fullscreen.isTrue &&
        !_ffi.inputModel.relativeMouseMode.value) {
      // Native window focus is authoritative when a secondary engine retains a
      // stale hidden lifecycle state after its fullscreen Space becomes visible.
      _queueMacOSKeyboardAfterFullScreen(allowHiddenLifecycle: true);
    }

    // Refocus without PointerEnter: the cursor already hovers the image when
    // focus returns (Alt+Tab, taskbar), so enterView() never fires again.
    if (isWindows &&
        _cursorOverImage.value &&
        _windowsCanFocusRemoteInput &&
        !_rawKeyFocusNode.hasFocus) {
      _rawKeyFocusNode.requestFocus();
    }

    // Restore relative mouse mode constraints when window regains focus.
    if (_ffi.inputModel.relativeMouseMode.value) {
      if (isMacOS) {
        // Native relative mode retains pointer capture and does not emit
        // PointerEnter after window focus returns. Restore both latches unless
        // a local overlay still owns input.
        if (_blockableOverlayState.middleBlocked.isFalse) {
          _cursorOverImage.value = true;
          _macOSLocalFocusLost = false;
        }
      } else if (!isWindows || _windowsCanFocusRemoteInput) {
        _rawKeyFocusNode.requestFocus();
      }
      _ffi.inputModel.onWindowFocus();
    }
    _syncMacOSKeyboardGrab(reassert: true, allowInactiveLifecycle: true);
  }

  @override
  void onWindowRestore() {
    super.onWindowRestore();
    // On windows, we use `onWindowRestore` way to handle window restore from
    // a minimized state.
    if (isWindows) {
      _isWindowBlur = false;
    }
    WakelockManager.enable(_uniqueKey);
    // Update pointer lock center when window is restored
    _updatePointerLockCenterIfNeeded();
  }

  // When the window is unminimized, onWindowMaximize or onWindowRestore can be called when the old state was maximized or not.
  @override
  void onWindowMaximize() {
    super.onWindowMaximize();
    WakelockManager.enable(_uniqueKey);
    // Update pointer lock center when window is maximized
    _updatePointerLockCenterIfNeeded();
  }

  @override
  void onWindowResize() {
    super.onWindowResize();
    // Update pointer lock center when window is resized
    _updatePointerLockCenterIfNeeded();
  }

  @override
  void onWindowMove() {
    super.onWindowMove();
    // Update pointer lock center when window is moved
    _updatePointerLockCenterIfNeeded();
  }

  /// Update pointer lock center with debouncing to avoid excessive updates
  /// during rapid window move/resize events.
  void _updatePointerLockCenterIfNeeded() {
    if (!_ffi.inputModel.relativeMouseMode.value) return;

    // Cancel any pending update and schedule a new one (debounce pattern)
    _pointerLockCenterDebounceTimer?.cancel();
    _pointerLockCenterDebounceTimer = Timer(
      const Duration(milliseconds: kDefaultPointerLockCenterThrottleMs),
      () {
        if (!mounted) return;
        if (_ffi.inputModel.relativeMouseMode.value) {
          _ffi.inputModel.updatePointerLockCenter();
        }
      },
    );
  }

  @override
  void onWindowMinimize() {
    super.onWindowMinimize();
    WakelockManager.disable(_uniqueKey);
    if (isMacOS) {
      _macOSFullScreenFocusRecovery.cancel();
      _isWindowBlur = true;
      _cursorOverImage.value = false;
      stateGlobal.isFocused.value = false;
      _syncMacOSKeyboardGrab();
    }
    // Release cursor constraints when minimized
    if (_ffi.inputModel.relativeMouseMode.value) {
      _ffi.inputModel.onWindowBlur();
    }
  }

  @override
  void onWindowEnterFullScreen() {
    super.onWindowEnterFullScreen();
    if (isMacOS) {
      stateGlobal.setFullscreen(true);
      _queueMacOSKeyboardAfterFullScreen();
    }
  }

  @override
  void onWindowLeaveFullScreen() {
    super.onWindowLeaveFullScreen();
    if (isMacOS) {
      stateGlobal.setFullscreen(false);
      _queueMacOSKeyboardAfterFullScreen();
    }
  }

  @override
  Future<void> dispose() async {
    final closeSession = closeSessionOnDispose.remove(widget.id) ?? true;
    if (closeSession) {
      _notifyMainWindowSessionStatus('closed');
    }

    // https://github.com/flutter/flutter/issues/64935
    if (isMacOS) {
      // Tab moves release before transfer to avoid a late retained-session leave.
      if (closeSession) {
        _releaseMacOSRemoteInput();
      }
      _tabStateSubscription?.cancel();
      WidgetsBinding.instance.removeObserver(this);
    }
    _reconnectElapsedTimer?.cancel();
    _reconnectElapsedTimer = null;
    _ffi.qualityMonitorModel.removeListener(_onQualityMonitorUpdated);
    _ffi.imageModel.videoFrameArrivalPulse.removeListener(_onVideoFrameArrived);
    _piSetWorker?.dispose();
    _piSetWorker = null;
    _waitForFirstImageWorker?.dispose();
    _waitForFirstImageWorker = null;
    _ffi.dialogManager.setConnectingStageHosted(false);
    super.dispose();
    connectedAt.dispose();
    hasFirstFrame.dispose();
    debugPrint("REMOTE PAGE dispose session $sessionId ${widget.id}");

    // Defensive cleanup: ensure host system-key propagation is reset even if
    // MouseRegion.onExit never fired (e.g., tab closed while cursor inside).
    if (!isWeb) bind.hostStopSystemKeyPropagate(stopped: true);

    _pointerLockCenterDebounceTimer?.cancel();
    _pointerLockCenterDebounceTimer = null;
    _waylandKeyboardModeWorker?.dispose();
    // Clear callback reference to prevent memory leaks and stale references
    _ffi.inputModel.onRelativeMouseModeDisabled = null;
    // Relative mouse mode cleanup is centralized in FFI.close(closeSession: ...).
    _ffi.textureModel.onRemotePageDispose(closeSession);
    if (closeSession && !isMacOS) {
      // ensure we leave this session, this is a double check
      // enterOrLeave() is already called previously in _releaseMacOSRemoteInput() for macOS.
      _ffi.inputModel.enterOrLeave(false);
    }
    DesktopMultiWindow.removeListener(this);
    _ffi.dialogManager.hideMobileActionsOverlay();
    _ffi.imageModel.disposeImage();
    _ffi.cursorModel.disposeImages();
    _rawKeyFocusNode.dispose();
    if (closeSession) {
      clearWaylandKeyboardPromptSuppressedForConnection(sessionId.toString());
      if (_forcedViewOnlyByLaunch) {
        _forcedViewOnlyByLaunch = false;
        try {
          if (bind.sessionGetToggleOptionSync(
              sessionId: sessionId, arg: kOptionToggleViewOnly)) {
            await bind.sessionToggleOption(
                sessionId: sessionId, value: kOptionToggleViewOnly);
          }
        } catch (_) {}
      }
    }
    await _ffi.close(closeSession: closeSession);
    _timer?.cancel();
    _ffi.dialogManager.dismissAll();
    if (closeSession) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
          overlays: SystemUiOverlay.values);
    }
    WakelockManager.disable(_uniqueKey);
    await Get.delete<FFI>(tag: widget.id);
    if (_ownsConnectionTypeState) {
      ConnectionTypeState.delete(widget.id);
    }
    removeSharedStates(widget.id);
  }

  ({bool? direct, String streamType, String? hint, bool hasInfo})
      _resolveTransportInfo() {
    bool? direct = _ffi.ffiModel.direct;
    String streamType = _ffi.ffiModel.cachedPeerData.streamType.trim();
    final ctTag = ConnectionTypeState.tag(widget.id);
    if (Get.isRegistered<ConnectionType>(tag: ctTag)) {
      final ct = Get.find<ConnectionType>(tag: ctTag);
      final ctDirect = ct.direct.value;
      final ctStream = ct.stream_type.value.trim();
      if (ctDirect != kInvalidValueStr) {
        direct ??= ctDirect == ConnectionType.strDirect;
      }
      if (streamType.isEmpty && ctStream != kInvalidValueStr) {
        streamType = ctStream;
      }
    }
    final hasInfo = direct != null || streamType.isNotEmpty;
    String? hint;
    if (hasInfo) {
      final text = SessionMetricsSnapshot(
        direct: direct,
        streamType: streamType,
      ).hudTransportText;
      if (text != '检测中') {
        hint = text;
      }
    } else if (widget.forceRelay == true || _relayRetryRequested.value) {
      hint = '中继';
    }
    return (
      direct: direct,
      streamType: streamType,
      hint: hint,
      hasInfo: hasInfo,
    );
  }

  Widget _buildDeskLinkConnectionStage() {
    return AnimatedBuilder(
      animation: _ffi.ffiModel,
      builder: (context, _) => Obx(() {
        final normalizedId = _normalizedPeerId;
        final storeDevice = _findCachedStoreDevice(normalizedId);
        final resolvedDeviceName =
            _resolveTargetDeviceName(storeDevice: storeDevice);
        final transport = _resolveTransportInfo();
        final hasPeerInfo = _ffi.ffiModel.pi.isSet.value;
        final waitForFirstImage = _ffi.ffiModel.waitForFirstImage.value;
        final canRetryRelay = widget.forceRelay != true &&
            transport.direct != false &&
            !_relayRetryRequested.value;
        final relayFallbackHint = _relayRetryRequested.value;
        final shouldAnimate = !isTest && !_hasRenderedFirstFrame.value;

        return ValueListenableBuilder<String?>(
          valueListenable: _ffi.dialogManager.connectingStageStatus,
          builder: (context, statusText, _) {
            final effectiveDetail =
                (statusText != null && statusText.trim().isNotEmpty)
                    ? statusText.trim()
                    : (relayFallbackHint ? '正在切换中继连接…' : null);
            final phase = resolveDeskLinkConnectionPhase(
              hasPeerInfo: hasPeerInfo,
              waitForFirstImage: waitForFirstImage,
              hasTransportInfo: transport.hasInfo,
              statusHint: effectiveDetail,
            );
            return DeskLinkConnectionStage(
              deviceName: resolvedDeviceName,
              peerId: normalizedId.isNotEmpty ? normalizedId : widget.id,
              wallpaperBase64: storeDevice?.wallpaperB64,
              phase: phase,
              transportHint: transport.hint,
              statusDetail: effectiveDetail,
              onCancel: _handleCloseSession,
              onRetryRelay: canRetryRelay ? _retryViaRelay : null,
              animate: shouldAnimate,
            );
          },
        );
      }),
    );
  }

  Widget _buildConnectingStageLayer() {
    return Builder(
      builder: (context) => Obx(() {
        final imageReady = _ffi.ffiModel.pi.isSet.isTrue &&
            _ffi.ffiModel.waitForFirstImage.isFalse;
        final showConnectingStage =
            !_hasRenderedFirstFrame.value && !imageReady;
        final stageFadeCompleted = _stageFadeCompleted.value;
        return KeyedSubtree(
          key: const ValueKey('remote-connecting-overlay'),
          child: IgnorePointer(
            ignoring: !showConnectingStage,
            child: AnimatedOpacity(
              opacity: showConnectingStage ? 1.0 : 0.0,
              duration: DeskLinkMotion.effectiveDuration(
                context,
                DeskLinkMotion.stageFadeOut,
              ),
              curve: DeskLinkMotion.easeOut,
              onEnd: () {
                if (!mounted ||
                    !_hasRenderedFirstFrame.value ||
                    _stageFadeCompleted.value) {
                  return;
                }
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted &&
                      _hasRenderedFirstFrame.value &&
                      !_stageFadeCompleted.value) {
                    _stageFadeCompleted.value = true;
                  }
                });
              },
              child: stageFadeCompleted
                  ? const SizedBox.shrink()
                  : _buildDeskLinkConnectionStage(),
            ),
          ),
        );
      }),
    );
  }

  Widget _buildReconnectingBannerLayer() {
    return Obx(() {
      final showReconnectingBanner =
          _hasRenderedFirstFrame.value && _isReconnecting.value;
      if (!showReconnectingBanner) {
        return const SizedBox.shrink();
      }
      final attempt = _reconnectAttempt.value;
      final _ = _reconnectTick.value;
      final elapsed = _reconnectStartedAt == null
          ? null
          : DateTime.now().difference(_reconnectStartedAt!);
      return ValueListenableBuilder<String?>(
        valueListenable: _ffi.dialogManager.connectingStageStatus,
        builder: (context, statusText, _) {
          final trimmedStatus = statusText?.trim() ?? '';
          final detailParts = <String>[
            if (attempt > 1) '第 $attempt 次尝试',
            if (trimmedStatus.isNotEmpty &&
                trimmedStatus != 'Connecting...' &&
                trimmedStatus != translate('Connecting...'))
              trimmedStatus,
          ];
          return DeskLinkReconnectingBanner(
            attempt: attempt,
            maxAttempts: 0,
            elapsed: elapsed,
            detail: detailParts.isEmpty ? null : detailParts.join(' · '),
            onRetryNow: _retryReconnectNow,
            onExit: _handleCloseSession,
            dimBackdrop: true,
            animate: !isTest,
          );
        },
      );
    });
  }

  Widget buildBody(BuildContext context) {
    final bodyWidget = Stack(
      children: [
        Container(
            color: kColorCanvas,
            child: RawKeyFocusScope(
                focusNode: _rawKeyFocusNode,
                onFocusChange: (bool imageFocused) {
                  debugPrint(
                      "onFocusChange(window active:${!_isWindowBlur}) $imageFocused");
                  // See [onWindowBlur].
                  if (isWindows) {
                    if (_isWindowBlur) {
                      imageFocused = false;
                      Future.delayed(Duration.zero, () {
                        _rawKeyFocusNode.unfocus();
                      });
                    }
                    if (imageFocused) {
                      _ffi.inputModel.enterOrLeave(true);
                    } else {
                      _ffi.inputModel.enterOrLeave(false);
                    }
                  } else if (isMacOS) {
                    _onMacOSFocusChange();
                  }
                },
                inputModel: _ffi.inputModel,
                child: getBodyForDesktop(context))),
        Obx(() {
          if (_ffi.ffiModel.pi.isSet.isTrue &&
              _ffi.ffiModel.waitForFirstImage.isFalse &&
              _ffi.ffiModel.isPeerAndroid) {
            return Offstage(
              offstage:
                  _ffi.dialogManager.mobileActionsOverlayVisible.isFalse,
              child: Overlay(initialEntries: [
                makeMobileActionsOverlayEntry(
                  () => _ffi.dialogManager
                      .setMobileActionsOverlayVisible(false),
                  ffi: _ffi,
                )
              ]),
            );
          }
          return const SizedBox.shrink();
        }),
        _buildConnectingStageLayer(),
        _buildReconnectingBannerLayer(),
        Positioned.fill(
          child: DeskLinkRelayNotice(monitor: _ffi.qualityMonitorModel),
        ),
      ],
    );

    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.background,
      body: BlockableOverlay(
        underlying: bodyWidget,
        state: _blockableOverlayState,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return WillPopScope(
        onWillPop: () async {
          clientClose(sessionId, _ffi);
          return false;
        },
        child: MultiProvider(providers: [
          ChangeNotifierProvider.value(value: _ffi.ffiModel),
          ChangeNotifierProvider.value(value: _ffi.imageModel),
          ChangeNotifierProvider.value(value: _ffi.cursorModel),
          ChangeNotifierProvider.value(value: _ffi.canvasModel),
          ChangeNotifierProvider.value(value: _ffi.recordingModel),
        ], child: buildBody(context)));
  }

  void enterView(PointerEnterEvent evt) {
    _ffi.canvasModel.rearmEdgeScroll();

    _cursorOverImage.value = true;
    _firstEnterImage.value = true;

    // See [onWindowBlur].
    if (isMacOS) {
      _macOSLocalFocusLost = false;
      stateGlobal.getInputSource(force: true);
      _syncMacOSKeyboardGrab(reassert: true, allowInactiveLifecycle: true);
    } else if (isWindows) {
      // Blur unfocuses this node and nothing restores it, so the keyboard stayed
      // dead until a click. Focus only while the window is really active, or a
      // background window would grab system keys. onFocusChange does enterOrLeave.
      if (!_isWindowBlur &&
          _windowsCanFocusRemoteInput &&
          !_rawKeyFocusNode.hasFocus) {
        _rawKeyFocusNode.requestFocus();
      }
    } else {
      if (!_rawKeyFocusNode.hasFocus) {
        _rawKeyFocusNode.requestFocus();
      }
      _ffi.inputModel.enterOrLeave(true);
    }
  }

  void leaveView(PointerExitEvent evt) {
    _ffi.canvasModel.disableEdgeScroll();

    if (_ffi.ffiModel.keyboard) {
      _ffi.inputModel.tryMoveEdgeOnExit(evt.position);
    }

    _cursorOverImage.value = false;
    _firstEnterImage.value = false;

    // See [onWindowBlur].
    if (isMacOS) {
      _syncMacOSKeyboardGrab();
    } else if (!isWindows) {
      _ffi.inputModel.enterOrLeave(false);
    }
  }

  Widget _buildRawTouchAndPointerRegion(
    Widget child,
    PointerEnterEventListener? onEnter,
    PointerExitEventListener? onExit,
  ) {
    return RawTouchGestureDetectorRegion(
      child: _buildRawPointerMouseRegion(child, onEnter, onExit),
      ffi: _ffi,
    );
  }

  Widget _buildRawPointerMouseRegion(
    Widget child,
    PointerEnterEventListener? onEnter,
    PointerExitEventListener? onExit,
  ) {
    return RawPointerMouseRegion(
      onEnter: onEnter,
      onExit: onExit,
      onPointerDown: (event) {
        // A double check for blur status on Windows and macOS.
        // Note: If there's an `onPointerDown` event is triggered, `_isWindowBlur` is expected being false.
        // Sometimes the system does not send the necessary focus event to flutter. We should manually
        // handle this inconsistent status by setting `_isWindowBlur` to false. So we can
        // ensure the grab-key thread is running when our users are clicking the remote canvas.
        if ((isWindows || isMacOS) && _isWindowBlur) {
          debugPrint(
              "Unexpected status: onPointerDown is triggered while the remote window is in blur status");
          _isWindowBlur = false;
        }
        if (isMacOS) {
          // Regions without matching enter/exit callbacks cannot safely own
          // keyboard state.
          if (onEnter == null || onExit == null) return;
          if (!stateGlobal.isFocused.value) {
            stateGlobal.isFocused.value = true;
          }
          _cursorOverImage.value = true;
          _macOSLocalFocusLost = false;
          stateGlobal.getInputSource(force: true);
          _syncMacOSKeyboardGrab(
              reassert: !isInputSourceFlutter, allowInactiveLifecycle: true);
        } else if (!_rawKeyFocusNode.hasFocus) {
          _rawKeyFocusNode.requestFocus();
        }
      },
      inputModel: _ffi.inputModel,
      child: child,
    );
  }

  Widget getBodyForDesktop(BuildContext context) {
    var paints = <Widget>[
      MouseRegion(
        onEnter: (evt) {
          if (!isWeb) bind.hostStopSystemKeyPropagate(stopped: false);
        },
        onExit: (evt) {
          if (!isWeb) bind.hostStopSystemKeyPropagate(stopped: true);
        },
        child: _ViewStyleUpdater(
          canvasModel: _ffi.canvasModel,
          inputModel: _ffi.inputModel,
          child: Builder(builder: (context) {
            final peerDisplay = CurrentDisplayState.find(widget.id);
            return Obx(
              () => _ffi.ffiModel.pi.isSet.isFalse
                  ? Container(color: Colors.transparent)
                  : Obx(() {
                      _ffi.textureModel.updateCurrentDisplay(peerDisplay.value);
                      return ImagePaint(
                        id: widget.id,
                        zoomCursor: _zoomCursor,
                        cursorOverImage: _cursorOverImage,
                        keyboardEnabled: _keyboardEnabled,
                        remoteCursorMoved: _remoteCursorMoved,
                        listenerBuilder: (child) =>
                            _buildRawTouchAndPointerRegion(
                                child, enterView, leaveView),
                        ffi: _ffi,
                      );
                    }),
            );
          }),
        ),
      )
    ];

    if (!_ffi.canvasModel.cursorEmbedded) {
      paints
          .add(Obx(() => _showRemoteCursor.isFalse || _remoteCursorMoved.isFalse
              ? Offstage()
              : CursorPaint(
                  id: widget.id,
                  zoomCursor: _zoomCursor,
                )));
    }
    paints.add(
      Positioned(
        bottom: 14,
        right: 14,
        child: ValueListenableBuilder<DateTime?>(
          valueListenable: connectedAt,
          builder: (context, connectedAtValue, _) => QualityMonitor(
            _ffi.qualityMonitorModel,
            ffiModel: _ffi.ffiModel,
            canvasModel: _ffi.canvasModel,
            showDeskLinkHud: true,
            connectedAt: connectedAtValue,
            onCloseHud: () async {
              await bind.sessionToggleOption(
                  sessionId: _ffi.sessionId, value: 'show-quality-monitor');
              await _ffi.qualityMonitorModel
                  .checkShowQualityMonitor(_ffi.sessionId);
            },
          ),
        ),
      ),
    );
    return Stack(
      children: paints,
    );
  }

  @override
  bool get wantKeepAlive => true;
}

/// Tracks view size and DPR to update CanvasModel.updateViewStyle()
/// and InputModel.updateImageWidgetSize() only when either changes.
/// This avoids scheduling post-frame callbacks on every LayoutBuilder rebuild.
class _ViewStyleUpdater extends StatefulWidget {
  final CanvasModel canvasModel;
  final InputModel inputModel;
  final Widget child;

  const _ViewStyleUpdater({
    Key? key,
    required this.canvasModel,
    required this.inputModel,
    required this.child,
  }) : super(key: key);

  @override
  State<_ViewStyleUpdater> createState() => _ViewStyleUpdaterState();
}

class _ViewStyleUpdaterState extends State<_ViewStyleUpdater> {
  Size? _lastSize;
  double? _lastDevicePixelRatio;
  bool _callbackScheduled = false;

  @override
  Widget build(BuildContext context) {
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final maxHeight = constraints.maxHeight;
        // Guard against infinite constraints (e.g., unconstrained ancestor).
        if (!maxWidth.isFinite || !maxHeight.isFinite) {
          return widget.child;
        }
        final newSize = Size(maxWidth, maxHeight);
        if (_lastSize != newSize || _lastDevicePixelRatio != devicePixelRatio) {
          _lastSize = newSize;
          _lastDevicePixelRatio = devicePixelRatio;
          // Schedule the update for after the current frame to avoid setState during build.
          // Use _callbackScheduled flag to prevent accumulating multiple callbacks
          // when size changes rapidly before any callback executes.
          if (!_callbackScheduled) {
            _callbackScheduled = true;
            SchedulerBinding.instance.addPostFrameCallback((_) {
              _callbackScheduled = false;
              final currentSize = _lastSize;
              if (mounted && currentSize != null) {
                widget.canvasModel.updateViewStyle();
                widget.inputModel.updateImageWidgetSize(currentSize);
              }
            });
          }
        }
        return widget.child;
      },
    );
  }
}

class ImagePaint extends StatefulWidget {
  final FFI ffi;
  final String id;
  final RxBool zoomCursor;
  final RxBool cursorOverImage;
  final RxBool keyboardEnabled;
  final RxBool remoteCursorMoved;
  final Widget Function(Widget)? listenerBuilder;

  ImagePaint(
      {Key? key,
      required this.ffi,
      required this.id,
      required this.zoomCursor,
      required this.cursorOverImage,
      required this.keyboardEnabled,
      required this.remoteCursorMoved,
      this.listenerBuilder})
      : super(key: key);

  @override
  State<StatefulWidget> createState() => _ImagePaintState();

  static FilterQuality resolveDesktopRemoteTextureFilterQuality({
    required bool isViewOriginal,
    required double logicalScale,
    required double devicePixelRatio,
    bool isInMotion = false,
  }) =>
      _ImagePaintState.resolveDesktopRemoteTextureFilterQuality(
        isViewOriginal: isViewOriginal,
        logicalScale: logicalScale,
        devicePixelRatio: devicePixelRatio,
        isInMotion: isInMotion,
      );
}

class _ImagePaintState extends State<ImagePaint> {
  bool _lastRemoteCursorMoved = false;
  final _cursorDisplayScale = 1.0.obs;
  final DesktopRemoteSamplingController _samplingController =
      DesktopRemoteSamplingController();
  ValueListenable<int>? _boundFramePulse;
  ValueListenable<int>? _boundMotionPulse;
  double? _lastObservedScale;
  Offset? _lastObservedOffset;

  String get id => widget.id;
  RxBool get zoomCursor => widget.zoomCursor;
  RxBool get cursorOverImage => widget.cursorOverImage;
  RxBool get keyboardEnabled => widget.keyboardEnabled;
  RxBool get remoteCursorMoved => widget.remoteCursorMoved;
  Widget Function(Widget)? get listenerBuilder => widget.listenerBuilder;

  @override
  void initState() {
    super.initState();
    _syncInputSamplingSource();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    ValueListenable<int>? nextFramePulse;
    try {
      nextFramePulse =
          Provider.of<ImageModel>(context, listen: false).videoFrameArrivalPulse;
    } catch (_) {
      nextFramePulse = null;
    }
    if (!identical(_boundFramePulse, nextFramePulse)) {
      _boundFramePulse?.removeListener(_samplingController.onVideoFrameArrived);
      _boundFramePulse = nextFramePulse;
      _boundFramePulse?.addListener(_samplingController.onVideoFrameArrived);
    }
  }

  @override
  void didUpdateWidget(covariant ImagePaint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.ffi, widget.ffi)) {
      _syncInputSamplingSource();
    }
  }

  void _syncInputSamplingSource() {
    ValueListenable<int>? nextMotionPulse;
    try {
      nextMotionPulse = widget.ffi.inputModel.desktopViewportMotionPulse;
    } catch (_) {
      nextMotionPulse = null;
    }
    if (!identical(_boundMotionPulse, nextMotionPulse)) {
      _boundMotionPulse
          ?.removeListener(_samplingController.onInteractionMotion);
      _boundMotionPulse = nextMotionPulse;
      _boundMotionPulse?.addListener(_samplingController.onInteractionMotion);
    }
  }

  void _unbindSamplingSources() {
    _boundFramePulse?.removeListener(_samplingController.onVideoFrameArrived);
    _boundFramePulse = null;
    _boundMotionPulse?.removeListener(_samplingController.onInteractionMotion);
    _boundMotionPulse = null;
  }

  @override
  void dispose() {
    _unbindSamplingSources();
    _samplingController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = Provider.of<ImageModel>(context);
    var c = Provider.of<CanvasModel>(context);
    final s = c.scale;
    final currentOffset = Offset(c.x, c.y);
    if (_lastObservedScale != null &&
        ((_lastObservedScale! - s).abs() > 0.0005 ||
            (_lastObservedOffset! - currentOffset).distance > 0.5)) {
      _samplingController.onInteractionMotion();
    }
    _lastObservedScale = s;
    _lastObservedOffset = currentOffset;
    // Read the live DPR while the canvas's post-frame update is pending.
    final dpr = MediaQuery.devicePixelRatioOf(context);

    bool isViewOriginal() => c.viewStyle.style == kRemoteViewStyleOriginal;

    mouseRegion({child}) => Obx(() {
          double getCursorScale() {
            var c = Provider.of<CanvasModel>(context);
            if (isDesktop) {
              return _getDesktopCursorScale(c, dpr);
            } else {
              return zoomCursor.value || isViewOriginal() ? s : 1.0;
            }
          }

          return MouseRegion(
              cursor: cursorOverImage.isTrue
                  ? c.cursorEmbedded
                      ? SystemMouseCursors.none
                      // Hide cursor when relative mouse mode is active
                      : widget.ffi.inputModel.relativeMouseMode.value
                          ? SystemMouseCursors.none
                          : keyboardEnabled.isTrue
                              ? (() {
                                  if (remoteCursorMoved.isTrue) {
                                    _lastRemoteCursorMoved = true;
                                    return SystemMouseCursors.none;
                                  } else {
                                    if (_lastRemoteCursorMoved) {
                                      _lastRemoteCursorMoved = false;
                                      _firstEnterImage.value = true;
                                    }
                                    return _buildCustomCursor(
                                        context, getCursorScale());
                                  }
                                }())
                              : _buildDisabledCursor(context, getCursorScale())
                  : MouseCursor.defer,
              onHover: (evt) {},
              child: child);
        });
    if (c.imageOverflow.isTrue && c.scrollStyle != ScrollStyle.scrollauto) {
      final paintWidth = c.getDisplayWidth() * s;
      final paintHeight = c.getDisplayHeight() * s;
      final paintSize = Size(paintWidth, paintHeight);
      final paintWidget =
          m.useTextureRender || widget.ffi.ffiModel.pi.forceTextureRender
              ? _BuildPaintTextureRender(
                  c, s, dpr, Offset.zero, paintSize, isViewOriginal())
              : _buildScrollbarNonTextureRender(m, paintSize, s);
      return NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            c.updateScrollPercent();
            return false;
          },
          child: mouseRegion(
            child: Obx(() => _buildCrossScrollbarFromLayout(
                  context,
                  _buildListener(paintWidget),
                  c.size,
                  paintSize,
                  c.scrollHorizontal,
                  c.scrollVertical,
                )),
          ));
    } else {
      if (c.size.width > 0 && c.size.height > 0) {
        final paintWidget =
            m.useTextureRender || widget.ffi.ffiModel.pi.forceTextureRender
                ? _BuildPaintTextureRender(
                    c,
                    s,
                    dpr,
                    Offset(
                      isLinux ? c.x.toInt().toDouble() : c.x,
                      isLinux ? c.y.toInt().toDouble() : c.y,
                    ),
                    c.size,
                    isViewOriginal())
                : _buildScrollAutoNonTextureRender(m, c, s);
        return mouseRegion(child: _buildListener(paintWidget));
      } else {
        return Container();
      }
    }
  }

  /// Matches desktop cursors to the rendered image and native pixel units.
  ///
  /// Windows cursor pixels are physical; NSCursor/GdkCursor use logical pixels.
  /// Unzoomed Adaptive/Custom views preserve macOS cursors' point dimensions.
  double _getDesktopCursorScale(CanvasModel c, double dpr) {
    final peer = widget.ffi.ffiModel;
    if (!zoomCursor.value &&
        peer.pi.platform == kPeerPlatformMacOS &&
        (c.viewStyle.style == kRemoteViewStyleAdaptive ||
            c.viewStyle.style == kRemoteViewStyleCustom)) {
      return isWindows ? dpr : 1.0;
    }
    if (peer.isPeerLinux && peer.pi.currentDisplay == kAllDisplayValue) {
      if (!zoomCursor.value || c.viewStyle.style == kRemoteViewStyleOriginal) {
        // Remove the host output's density without applying canvas zoom.
        final scale = 1.0 / _cursorDisplayScale.value;
        return isWindows ? scale : scale / dpr;
      }
      final scale = c.scale / _cursorDisplayScale.value;
      return isWindows ? scale * dpr : scale;
    }
    if (!zoomCursor.value || c.viewStyle.style == kRemoteViewStyleOriginal) {
      // Original and unzoomed views do not apply canvas zoom.
      final scale = _getCursorScaleForDisplay(1.0);
      return isWindows ? scale : scale / dpr;
    }
    final scale = _getCursorScaleForDisplay(c.scale);
    return isWindows ? scale * dpr : scale;
  }

  double _getCursorScaleForDisplay(double scale) {
    final peer = widget.ffi.ffiModel;
    // All Displays can mix densities; no single display scale applies.
    if (peer.pi.currentDisplay == kAllDisplayValue) return scale;
    final displays = peer.pi.getCurDisplays();
    if (displays.isEmpty) return scale;
    if (peer.pi.platform == kPeerPlatformMacOS) {
      // macOS sends NSImage.size in points (src/platform/macos.rs:640,682),
      // while HiDPI screen frames use backing pixels (libs/scrap/src/quartz/display.rs:37).
      return scale * displays.first.scale;
    }
    if (!peer.isPeerLinux) return scale;
    // Match rendering when a Wayland host
    // with multiple outputs reports a display scale > 1.
    // A single-output host keeps scale at 1.0 to preserve physical uinput
    // coordinates, even with OS scaling enabled. This counts host outputs,
    // not the selected displays.length.
    // See src/server/display_service.rs:650 (update_sync_displays) and
    // src/server/drm_capturer.rs:1523 (DRM's matching convention).
    return scale / displays.first.scale;
  }

  Widget _buildScrollbarNonTextureRender(
      ImageModel m, Size imageSize, double s) {
    double sizeScale = s;
    if (widget.ffi.ffiModel.isPeerLinux) {
      final displays = widget.ffi.ffiModel.pi.getCurDisplays();
      if (displays.isNotEmpty) {
        sizeScale = s / displays[0].scale;
      }
    }
    return ValueListenableBuilder<bool>(
      valueListenable: _samplingController.isInMotionListenable,
      builder: (context, inMotion, _) => CustomPaint(
        size: imageSize,
        painter: ImagePainter(
          image: m.image,
          x: 0,
          y: 0,
          scale: sizeScale,
          isInMotion: inMotion,
        ),
      ),
    );
  }

  Widget _buildScrollAutoNonTextureRender(
      ImageModel m, CanvasModel c, double s) {
    double sizeScale = s;
    if (widget.ffi.ffiModel.isPeerLinux) {
      final displays = widget.ffi.ffiModel.pi.getCurDisplays();
      if (displays.isNotEmpty) {
        sizeScale = s / displays[0].scale;
      }
    }
    return ValueListenableBuilder<bool>(
      valueListenable: _samplingController.isInMotionListenable,
      builder: (context, inMotion, _) => CustomPaint(
        size: Size(c.size.width, c.size.height),
        painter: ImagePainter(
          image: m.image,
          x: c.x / sizeScale,
          y: c.y / sizeScale,
          scale: sizeScale,
          isInMotion: inMotion,
        ),
      ),
    );
  }

  Widget _BuildPaintTextureRender(CanvasModel c, double s, double dpr,
      Offset offset, Size size, bool isViewOriginal) {
    final ffiModel = c.parent.target!.ffiModel;
    final displays = ffiModel.pi.getCurDisplays();
    final children = <Widget>[];
    final rect = ffiModel.rect;
    if (rect == null) {
      return Container();
    }
    final isPeerLinux = ffiModel.isPeerLinux;
    final curDisplay = ffiModel.pi.currentDisplay;
    for (var i = 0; i < displays.length; i++) {
      final textureId = widget.ffi.textureModel
          .getTextureId(curDisplay == kAllDisplayValue ? i : curDisplay);
      if (true) {
        // both "textureId.value != -1" and "true" seems ok
        final sizeScale = isPeerLinux ? s / displays[i].scale : s;
        children.add(Positioned(
          left: (displays[i].x - rect.left) * s + offset.dx,
          top: (displays[i].y - rect.top) * s + offset.dy,
          width: displays[i].width * sizeScale,
          height: displays[i].height * sizeScale,
          child: _trackCursorDisplay(
            ValueListenableBuilder<bool>(
              valueListenable: _samplingController.isInMotionListenable,
              builder: (context, inMotion, _) {
                final texFilterQuality =
                    resolveDesktopRemoteTextureFilterQuality(
                  isViewOriginal: isViewOriginal,
                  logicalScale: sizeScale,
                  devicePixelRatio: dpr,
                  isInMotion: inMotion,
                );
                return Obx(() => Texture(
                      textureId: textureId.value,
                      filterQuality: texFilterQuality,
                    ));
              },
            ),
            displays[i],
          ),
        ));
      }
    }
    return SizedBox(
      width: size.width,
      height: size.height,
      child: Stack(children: children),
    );
  }

  Widget _trackCursorDisplay(Widget child, Display display) {
    final peer = widget.ffi.ffiModel;
    if (!isDesktop ||
        !peer.isPeerLinux ||
        peer.pi.currentDisplay != kAllDisplayValue) {
      return child;
    }
    return MouseRegion(
      onEnter: (_) => _cursorDisplayScale.value = display.scale,
      onHover: (_) => _cursorDisplayScale.value = display.scale,
      child: child,
    );
  }

  MouseCursor _buildCustomCursor(BuildContext context, double scale) {
    final cursor = Provider.of<CursorModel>(context);
    final cache = cursor.cache ?? preDefaultCursor.cache;
    return buildCursorOfCache(cursor, scale, cache);
  }

  MouseCursor _buildDisabledCursor(BuildContext context, double scale) {
    final cursor = Provider.of<CursorModel>(context);
    final cache = preForbiddenCursor.cache;
    return buildCursorOfCache(cursor, scale, cache);
  }

  /// Selects the adaptive two-tier [FilterQuality] for desktop GPU/RGBA remote textures:
  /// - Exact 1:1 physical pixel mapping uses [FilterQuality.none] for crisp native texels;
  /// - Dynamic motion period ([isInMotion] = true) uses [FilterQuality.low] to avoid
  ///   per-frame 2560x1440 mipmap regeneration and 16-tap bicubic raster thread blocking;
  /// - Static rest (>= 180ms idle) switches once to [FilterQuality.medium] when
  ///   downscaling or [FilterQuality.high] when upscaling to refine static text.
  static FilterQuality resolveDesktopRemoteTextureFilterQuality({
    required bool isViewOriginal,
    required double logicalScale,
    required double devicePixelRatio,
    bool isInMotion = false,
  }) {
    final safeDpr = (devicePixelRatio.isFinite && devicePixelRatio > 0)
        ? devicePixelRatio
        : 1.0;
    final safeScale =
        (logicalScale.isFinite && logicalScale > 0) ? logicalScale : 1.0;
    return resolveAdaptiveRemoteFilterQuality(
      physicalScale: safeScale * safeDpr,
      isInMotion: isInMotion,
      isViewOriginal: isViewOriginal,
    );
  }

  Widget _buildCrossScrollbarFromLayout(
    BuildContext context,
    Widget child,
    Size layoutSize,
    Size size,
    ScrollController horizontal,
    ScrollController vertical,
  ) {
    var widget = child;
    if (layoutSize.width < size.width) {
      widget = ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: SingleChildScrollView(
          controller: horizontal,
          scrollDirection: Axis.horizontal,
          physics: cursorOverImage.isTrue
              ? const NeverScrollableScrollPhysics()
              : null,
          child: widget,
        ),
      );
    } else {
      widget = Row(
        children: [
          Container(
            width: ((layoutSize.width - size.width) ~/ 2).toDouble(),
          ),
          widget,
        ],
      );
    }
    if (layoutSize.height < size.height) {
      widget = ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: SingleChildScrollView(
          controller: vertical,
          physics: cursorOverImage.isTrue
              ? const NeverScrollableScrollPhysics()
              : null,
          child: widget,
        ),
      );
    } else {
      widget = Column(
        children: [
          Container(
            height: ((layoutSize.height - size.height) ~/ 2).toDouble(),
          ),
          widget,
        ],
      );
    }
    if (layoutSize.width < size.width) {
      widget = RawScrollbar(
        thickness: kScrollbarThickness,
        thumbColor: Colors.grey,
        controller: horizontal,
        thumbVisibility: false,
        trackVisibility: false,
        notificationPredicate: layoutSize.height < size.height
            ? (notification) => notification.depth == 1
            : defaultScrollNotificationPredicate,
        child: widget,
      );
    }
    if (layoutSize.height < size.height) {
      widget = RawScrollbar(
        thickness: kScrollbarThickness,
        thumbColor: Colors.grey,
        controller: vertical,
        thumbVisibility: false,
        trackVisibility: false,
        child: widget,
      );
    }

    return Container(
      child: widget,
      width: layoutSize.width,
      height: layoutSize.height,
    );
  }

  Widget _buildListener(Widget child) {
    if (listenerBuilder != null) {
      return listenerBuilder!(child);
    } else {
      return child;
    }
  }
}

/// Computes the ImagePainter draw origin for the desktop remote cursor so its
/// hotspot `(hotX, hotY)` aligns with `(cursorX, cursorY)`.
@visibleForTesting
Offset computeDesktopCursorPaintOrigin({
  required double cursorX,
  required double cursorY,
  required double hotX,
  required double hotY,
  required double canvasX,
  required double canvasY,
  required double canvasScale,
  required bool scaleHotspot,
}) {
  if (scaleHotspot) {
    final safeScale =
        canvasScale.isFinite && canvasScale > 0 ? canvasScale : 1.0;
    return Offset(
      cursorX - hotX + canvasX / safeScale,
      cursorY - hotY + canvasY / safeScale,
    );
  }
  return Offset(
    cursorX * canvasScale + canvasX - hotX,
    cursorY * canvasScale + canvasY - hotY,
  );
}

class CursorPaint extends StatelessWidget {
  final String id;
  final RxBool zoomCursor;

  const CursorPaint({
    Key? key,
    required this.id,
    required this.zoomCursor,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final m = Provider.of<CursorModel>(context);
    final c = Provider.of<CanvasModel>(context);
    double hotx = m.hotx;
    double hoty = m.hoty;
    if (m.image == null) {
      if (preDefaultCursor.image != null) {
        hotx = preDefaultCursor.image!.width / 2;
        hoty = preDefaultCursor.image!.height / 2;
      }
    }

    double cx = c.x;
    double cy = c.y;
    if (c.viewStyle.style == kRemoteViewStyleOriginal &&
        c.scrollStyle == ScrollStyle.scrollbar) {
      final rect = c.parent.target!.ffiModel.rect;
      if (rect == null) {
        // unreachable!
        debugPrint('unreachable! The displays rect is null.');
        return Container();
      }
      if (cx < 0) {
        final imageWidth = rect.width * c.scale;
        cx = -imageWidth * c.scrollX;
      }
      if (cy < 0) {
        final imageHeight = rect.height * c.scale;
        cy = -imageHeight * c.scrollY;
      }
    }

    final isViewOriginal = c.viewStyle.style == kRemoteViewStyleOriginal;
    final scaleHotspot = zoomCursor.value || isViewOriginal;
    final scale = scaleHotspot ? c.scale : 1.0;
    final origin = computeDesktopCursorPaintOrigin(
      cursorX: m.x,
      cursorY: m.y,
      hotX: hotx,
      hotY: hoty,
      canvasX: cx,
      canvasY: cy,
      canvasScale: c.scale,
      scaleHotspot: scaleHotspot,
    );

    return CustomPaint(
      painter: ImagePainter(
        image: m.image ?? preDefaultCursor.image,
        x: origin.dx,
        y: origin.dy,
        scale: scale,
      ),
    );
  }
}
