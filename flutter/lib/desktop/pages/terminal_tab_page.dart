import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/desklink_components.dart';
import 'package:flutter_hbb/desklink/desklink_motion.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/terminal_copy_shortcut.dart';
import 'package:flutter_hbb/models/terminal_model.dart';
import 'package:get/get.dart';

import '../../models/platform_model.dart';
import 'terminal_page.dart';
import 'terminal_connection_manager.dart';
import '../widgets/material_mod_popup_menu.dart' as mod_menu;
import '../widgets/popup_menu.dart';
import 'package:bot_toast/bot_toast.dart';

typedef _TerminalClipboardSource = ({
  String peerId,
  int terminalId,
  String tabKey,
});

class TerminalTabPage extends StatefulWidget {
  final Map<String, dynamic> params;

  const TerminalTabPage({Key? key, required this.params}) : super(key: key);

  @override
  State<TerminalTabPage> createState() => _TerminalTabPageState(params);
}

class _TerminalTabPageState extends State<TerminalTabPage> {
  DesktopTabController get tabController => Get.find<DesktopTabController>();
  bool get _canConfigureTerminalClipboardPermission =>
      canConfigureTerminalClipboardPermission(
        settingsDisabled: bind.isDisableSettings(),
        optionFixed: isOptionFixed(kOptionAllowTerminalClipboardWrite),
      );
  bool get _canHandleTerminalClipboardWriteRequest =>
      canHandleTerminalClipboardWriteRequest(
        localOption: bind.mainGetLocalOption(
          key: kOptionAllowTerminalClipboardWrite,
        ),
        canConfigurePermission: _canConfigureTerminalClipboardPermission,
      );

  static const IconData selectedIcon = Icons.terminal;
  static const IconData unselectedIcon = Icons.terminal_outlined;
  static const double _kDefaultFontSize = 13.0;
  static const double _kMinFontSize = 10.0;
  static const double _kMaxFontSize = 24.0;

  int _nextTerminalId = 1;
  double _fontSize = _kDefaultFontSize;
  // Lightweight idempotency guard for async close operations
  final Set<String> _closingTabs = {};
  // When true, all session cleanup should persist (window-level close in progress)
  bool _windowClosing = false;
  bool _disconnectDialogOpen = false;
  CancelFunc? _terminalClipboardNoticeCancel;
  final _terminalClipboardNotice =
      TerminalClipboardNoticeCoordinator<_TerminalClipboardSource>();

  _TerminalTabPageState(Map<String, dynamic> params) {
    Get.put(DesktopTabController(tabType: DesktopTabType.terminal));
    tabController.onSelected = (id) {
      WindowController.fromWindowId(windowId())
          .setTitle(getWindowNameWithId(id));
      _scheduleBarSync();
    };
    tabController.onRemoved = (_, id) {
      _closeTerminalClipboardNoticeForTab(id);
      onRemoveId(id);
      _scheduleBarSync();
    };
    tabController.onCloseWindow = _closeWindowFromConnection;
    final terminalId = params['terminalId'] ?? _nextTerminalId++;
    tabController.add(_createTerminalTab(
      peerId: params['id'],
      terminalId: terminalId,
      password: params['password'],
      loginMethod: params['loginMethod'] ?? '',
      isSharedPassword: params['isSharedPassword'],
      forceRelay: params['forceRelay'],
      connToken: params['connToken'],
    ));
  }

  void _scheduleBarSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  TabInfo _createTerminalTab({
    required String peerId,
    required int terminalId,
    String? password,
    String loginMethod = '',
    bool? isSharedPassword,
    bool? forceRelay,
    String? connToken,
  }) {
    final tabKey = '${peerId}_$terminalId';
    final alias = bind.mainGetPeerOptionSync(id: peerId, key: 'alias');
    final tabLabel =
        alias.isNotEmpty ? '$alias #$terminalId' : '$peerId #$terminalId';
    final clipboardSource = (
      peerId: peerId,
      terminalId: terminalId,
      tabKey: tabKey,
    );
    return TabInfo(
      key: tabKey,
      label: tabLabel,
      selectedIcon: selectedIcon,
      unselectedIcon: unselectedIcon,
      onTabCloseButton: () => _closeTab(tabKey),
      page: TerminalPage(
        key: ValueKey(tabKey),
        id: peerId,
        terminalId: terminalId,
        tabKey: tabKey,
        password: password,
        loginMethod: loginMethod,
        isSharedPassword: isSharedPassword,
        tabController: tabController,
        forceRelay: forceRelay,
        connToken: connToken,
        onClipboardWriteBlocked: _canHandleTerminalClipboardWriteRequest
            ? (text) => _handleTerminalClipboardWriteBlocked(
                  clipboardSource,
                  text,
                )
            : null,
        onClipboardWriteSucceeded: (_) {
          _handleTerminalClipboardWriteSucceeded(clipboardSource);
        },
      ),
    );
  }

  void _handleTerminalClipboardWriteBlocked(
    _TerminalClipboardSource source,
    String clipboardText,
  ) {
    if (!mounted) return;
    final option = bind.mainGetLocalOption(
      key: kOptionAllowTerminalClipboardWrite,
    );
    final request = _terminalClipboardNotice.recordBlocked(
      source: source,
      text: clipboardText,
      option: option,
      canWrite: _canWriteTerminalClipboard,
    );
    if (request != null) _showTerminalClipboardNotice(request);
  }

  void _showTerminalClipboardNotice(
    TerminalClipboardNoticeRequest<_TerminalClipboardSource> request,
  ) {
    _terminalClipboardNoticeCancel = BotToast.showCustomNotification(
      duration: null,
      enableSlideOff: false,
      onlyOne: true,
      onClose: _handleTerminalClipboardNoticeClosed,
      toastBuilder: (_) => AnimatedBuilder(
        animation: _terminalClipboardNotice,
        builder: (context, __) => Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: DeskLinkSpacing.lg,
            vertical: DeskLinkSpacing.sm,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: DeskLinkSpacing.lg,
                vertical: DeskLinkSpacing.md,
              ),
              decoration: BoxDecoration(
                color: DeskLinkTheme.elevatedColor(context),
                borderRadius: BorderRadius.circular(DeskLinkRadii.card),
                border: Border.all(
                  color: DeskLinkTheme.borderColor(context),
                  width: 1.0,
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: DeskLinkTheme.glassShadow(context),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: DeskLinkTheme.accentSoftBg(context),
                      borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.content_copy_outlined,
                      size: 16,
                      color: DeskLinkTheme.actionBlue(context),
                    ),
                  ),
                  const SizedBox(width: DeskLinkSpacing.md),
                  Expanded(
                    child: Text(
                      translate(kTerminalClipboardNoticeMessageKey),
                      style: DeskLinkTypeScale.body(
                        context,
                        color: DeskLinkTheme.textPrimary(context),
                      ),
                    ),
                  ),
                  const SizedBox(width: DeskLinkSpacing.md),
                  DeskLinkButton(
                    variant: DeskLinkButtonVariant.secondary,
                    height: 32,
                    borderRadius: DeskLinkRadii.chip,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    onPressed: _terminalClipboardNotice.canClaimAction
                        ? _handleTerminalClipboardNegativeAction
                        : null,
                    label: translate(request.negativeActionKey),
                  ),
                  const SizedBox(width: DeskLinkSpacing.sm),
                  DeskLinkButton(
                    variant: DeskLinkButtonVariant.primary,
                    height: 32,
                    borderRadius: DeskLinkRadii.chip,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    onPressed: _terminalClipboardNotice.canClaimAction
                        ? _handleTerminalClipboardPositiveAction
                        : null,
                    label: translate(request.actionKey),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _handleTerminalClipboardNegativeAction() {
    final request = _terminalClipboardNotice.claimCurrentAction();
    if (request == null) return;
    if (request.persistAllowed) {
      unawaited(_declineTerminalClipboardWrite());
    } else {
      _closeTerminalClipboardNotice();
    }
  }

  void _handleTerminalClipboardPositiveAction() {
    final request = _terminalClipboardNotice.claimCurrentAction();
    if (request == null) return;
    unawaited(_completeTerminalClipboardWrite(request));
  }

  void _handleTerminalClipboardNoticeClosed() {
    _terminalClipboardNoticeCancel = null;
    _terminalClipboardNotice.noticeClosed();
  }

  bool _canWriteTerminalClipboard(
    _TerminalClipboardSource source,
  ) {
    if (!_canHandleTerminalClipboardWriteRequest) return false;
    final ffi = TerminalConnectionManager.getExistingConnection(source.peerId);
    return ffi != null &&
        !ffi.closed &&
        ffi.ffiModel.permissions['clipboard'] != false &&
        tabController.state.value.tabs.any((tab) => tab.key == source.tabKey) &&
        ffi.terminalModels.containsKey(source.terminalId);
  }

  void _handleTerminalClipboardWriteSucceeded(
    _TerminalClipboardSource source,
  ) {
    final request = _terminalClipboardNotice.currentForSource(source);
    if (request == null) return;
    _closeTerminalClipboardNotice();
  }

  Future<void> _declineTerminalClipboardWrite() async {
    try {
      await bind.mainSetLocalOption(
        key: kOptionAllowTerminalClipboardWrite,
        value: kTerminalClipboardWriteDenied,
      );
    } catch (error) {
      debugPrint(
          '[TerminalTabPage] Failed to save terminal clipboard permission: $error');
      return;
    } finally {
      _terminalClipboardNotice.releaseAction();
    }
    _closeTerminalClipboardNotice();
  }

  Future<void> _completeTerminalClipboardWrite(
    TerminalClipboardNoticeRequest<_TerminalClipboardSource> request,
  ) async {
    final source = request.source;
    var completed = false;
    try {
      completed = await completeTerminalClipboardWrite(
        clipboardText: request.text,
        canWrite: () => _canWriteTerminalClipboard(source),
        writeClipboard: writeTerminalClipboard,
        persistAllowed: request.persistAllowed
            ? () => bind.mainSetLocalOption(
                  key: kOptionAllowTerminalClipboardWrite,
                  value: kTerminalClipboardWriteAllowed,
                )
            : null,
      );
    } catch (error) {
      debugPrint(
          '[TerminalTabPage] Failed to complete terminal clipboard write: $error');
    } finally {
      _terminalClipboardNotice.releaseAction();
    }
    if (!completed) return;
    _closeTerminalClipboardNotice();
  }

  void _closeTerminalClipboardNoticeForTab(String tabKey) {
    final current = _terminalClipboardNotice.current;
    if (current?.source.tabKey != tabKey) return;
    _closeTerminalClipboardNotice();
  }

  void _closeTerminalClipboardNotice() {
    if (!_terminalClipboardNotice.beginClose()) return;
    final cancel = _terminalClipboardNoticeCancel;
    if (cancel == null) {
      debugPrint('[TerminalTabPage] Clipboard notice controller is missing');
      _terminalClipboardNotice.noticeClosed();
      return;
    }
    cancel();
  }

  /// Unified tab close handler for all close paths (button, shortcut, programmatic).
  /// Shows audit dialog, cleans up session if not persistent, then removes the UI tab.
  Future<void> _closeTab(String tabKey) async {
    // Idempotency guard: skip if already closing this tab
    if (_closingTabs.contains(tabKey)) return;
    _closingTabs.add(tabKey);

    try {
      // Snapshot peerTabCount BEFORE any await to avoid race with concurrent
      // _closeAllTabs clearing tabController (which would make the live count
      // drop to 0 and incorrectly trigger session persistence).
      // Note: the snapshot may become stale if other individual tabs are closed
      // during the audit dialog, but this is an acceptable trade-off.
      int? snapshotPeerTabCount;
      final parsed = _parseTabKey(tabKey);
      if (parsed != null) {
        final (peerId, _) = parsed;
        snapshotPeerTabCount = tabController.state.value.tabs.where((t) {
          final p = _parseTabKey(t.key);
          return p != null && p.$1 == peerId;
        }).length;
      }

      if (await desktopTryShowTabAuditDialogCloseCancelled(
        id: tabKey,
        tabController: tabController,
      )) {
        return;
      }

      // Close terminal session if not in persistent mode.
      // Wrapped separately so session cleanup failure never blocks UI tab removal.
      try {
        await _closeTerminalSessionIfNeeded(tabKey,
            peerTabCount: snapshotPeerTabCount);
      } catch (e) {
        debugPrint('[TerminalTabPage] Session cleanup failed for $tabKey: $e');
      }
      // Always close the tab from UI, regardless of session cleanup result
      tabController.closeBy(tabKey);
    } catch (e) {
      debugPrint('[TerminalTabPage] Error closing tab $tabKey: $e');
    } finally {
      _closingTabs.remove(tabKey);
    }
  }

  /// Close all tabs with session cleanup.
  /// Used for window-level close operations (onDestroy, handleWindowCloseButton).
  /// UI tabs are removed immediately; session cleanup runs in parallel with a
  /// bounded timeout so window close is not blocked indefinitely.
  Future<void> _closeAllTabs() async {
    _windowClosing = true;
    final tabKeys = tabController.state.value.tabs.map((t) => t.key).toList();
    // Remove all UI tabs immediately (same instant behavior as the old tabController.clear())
    // Keep the cleanup target lookup below synchronous before its first await:
    // it relies on the current frame still retaining each TerminalPage's FFI/model.
    _terminalClipboardNotice.clear();
    _terminalClipboardNoticeCancel?.call();
    tabController.clear();
    // Run session cleanup in parallel with bounded timeout (closeTerminal() has internal 3s timeout).
    // Skip tabs already being closed by a concurrent _closeTab() to avoid duplicate FFI calls.
    final futures = tabKeys
        .where((tabKey) => !_closingTabs.contains(tabKey))
        .map((tabKey) async {
      try {
        await _closeTerminalSessionIfNeeded(tabKey, persistAll: true);
      } catch (e) {
        debugPrint('[TerminalTabPage] Session cleanup failed for $tabKey: $e');
      }
    }).toList();
    if (futures.isNotEmpty) {
      await Future.wait(futures).timeout(
        const Duration(seconds: 4),
        onTimeout: () {
          debugPrint(
              '[TerminalTabPage] Session cleanup timed out for batch close');
          return [];
        },
      );
    }
  }

  /// Close the terminal session on server side based on persistent mode.
  ///
  /// [persistAll] controls behavior when persistent mode is enabled:
  /// - `true` (window close): persist all sessions, don't close any.
  /// - `false` (tab close): only persist the last session for the peer,
  ///   close others so only the most recent disconnected session survives.
  ///
  /// Note: if [_windowClosing] is true, persistAll is forced to true so that
  /// in-flight _closeTab() calls don't accidentally close sessions that the
  /// window-close flow intends to preserve.
  Future<void> _closeTerminalSessionIfNeeded(String tabKey,
      {bool persistAll = false, int? peerTabCount}) async {
    // If window close is in progress, override to persist all sessions
    // even if this call originated from an individual tab close.
    if (_windowClosing) {
      persistAll = true;
    }
    final parsed = _parseTabKey(tabKey);
    if (parsed == null) return;
    final (peerId, terminalId) = parsed;

    final ffi = TerminalConnectionManager.getExistingConnection(peerId);
    if (ffi == null) return;

    final isPersistent = bind.sessionGetToggleOptionSync(
      sessionId: ffi.sessionId,
      arg: kOptionTerminalPersistent,
    );

    if (isPersistent) {
      if (persistAll) {
        // Window close: persist all sessions
        return;
      }
      // Tab close: only persist if this is the last tab for this peer.
      // Use the snapshot value if provided (avoids race with concurrent tab removal).
      final effectivePeerTabCount = peerTabCount ??
          tabController.state.value.tabs.where((t) {
            final p = _parseTabKey(t.key);
            return p != null && p.$1 == peerId;
          }).length;
      if (effectivePeerTabCount <= 1) {
        // Last tab for this peer — persist the session
        return;
      }
      // Not the last tab — fall through to close the session
    }

    final terminalModel = ffi.terminalModels[terminalId];
    if (terminalModel != null) {
      // closeTerminal() has internal 3s timeout, no need for external timeout
      await terminalModel.closeTerminal();
    }
  }

  /// Parse tabKey (format: "peerId_terminalId") into its components.
  /// Note: peerId may contain underscores, so we use lastIndexOf('_').
  /// Returns null if tabKey format is invalid.
  (String peerId, int terminalId)? _parseTabKey(String tabKey) {
    final lastUnderscore = tabKey.lastIndexOf('_');
    if (lastUnderscore <= 0) {
      debugPrint('[TerminalTabPage] Invalid tabKey format: $tabKey');
      return null;
    }
    final terminalIdStr = tabKey.substring(lastUnderscore + 1);
    final terminalId = int.tryParse(terminalIdStr);
    if (terminalId == null) {
      debugPrint('[TerminalTabPage] Invalid terminalId in tabKey: $tabKey');
      return null;
    }
    final peerId = tabKey.substring(0, lastUnderscore);
    return (peerId, terminalId);
  }

  Widget _tabMenuBuilder(String peerId, CancelFunc cancelFunc) {
    final List<MenuEntryBase<String>> menu = [];
    const EdgeInsets padding = EdgeInsets.only(left: 8.0, right: 5.0);

    // New tab menu item
    menu.add(MenuEntryButton<String>(
      childBuilder: (TextStyle? style) => Text(
        translate('New tab'),
        style: style,
      ),
      proc: () {
        _addNewTerminal(peerId);
        cancelFunc();
        // Also try to close any BotToast overlays
        BotToast.cleanAll();
      },
      padding: padding,
    ));

    menu.add(MenuEntryDivider());

    menu.add(MenuEntrySwitch<String>(
      switchType: SwitchType.scheckbox,
      text: translate('Keep terminal sessions on disconnect'),
      getter: () async {
        final ffi = Get.find<FFI>(tag: 'terminal_$peerId');
        return bind.sessionGetToggleOptionSync(
          sessionId: ffi.sessionId,
          arg: kOptionTerminalPersistent,
        );
      },
      setter: (bool v) async {
        final ffi = Get.find<FFI>(tag: 'terminal_$peerId');
        await bind.sessionToggleOption(
          sessionId: ffi.sessionId,
          value: kOptionTerminalPersistent,
        );
      },
      padding: padding,
    ));

    return mod_menu.PopupMenu<String>(
      items: menu
          .map((e) => e.build(
                context,
                const MenuConfig(
                  commonColor: CustomPopupMenuTheme.commonColor,
                  height: CustomPopupMenuTheme.height,
                  dividerHeight: CustomPopupMenuTheme.dividerHeight,
                ),
              ))
          .expand((i) => i)
          .toList(),
    );
  }

  @override
  void initState() {
    super.initState();

    // Add keyboard shortcut handler
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);

    rustDeskWinManager.setMethodHandler((call, fromWindowId) async {
      print(
          "[Remote Terminal] call ${call.method} with args ${call.arguments} from window $fromWindowId");
      if (call.method == kWindowEventNewTerminal) {
        final args = jsonDecode(call.arguments);
        final id = args['id'];
        windowOnTop(windowId());
        // Allow multiple terminals for the same connection
        final terminalId = args['terminalId'] ?? _nextTerminalId++;
        tabController.add(_createTerminalTab(
          peerId: id,
          terminalId: terminalId,
          password: args['password'],
          loginMethod: args['loginMethod'] ?? '',
          isSharedPassword: args['isSharedPassword'],
          forceRelay: args['forceRelay'],
          connToken: args['connToken'],
        ));
      } else if (call.method == kWindowEventRestoreTerminalSessions) {
        _restoreSessions(call.arguments);
      } else if (call.method == "onDestroy") {
        // Clean up sessions before window destruction (bounded wait)
        await _closeAllTabs();
      } else if (call.method == kWindowActionRebuild) {
        reloadCurrentWindow();
      } else if (call.method == kWindowEventActiveSession) {
        if (tabController.state.value.tabs.isEmpty) {
          return false;
        }
        final currentTab = tabController.state.value.selectedTabInfo;
        assert(call.arguments is String,
            "Expected String arguments for kWindowEventActiveSession, got ${call.arguments.runtimeType}");
        // Use lastIndexOf to handle peerIds containing underscores
        final lastUnderscore = currentTab.key.lastIndexOf('_');
        if (lastUnderscore > 0 &&
            currentTab.key.substring(0, lastUnderscore) == call.arguments) {
          windowOnTop(windowId());
          return true;
        }
        return false;
      }
    });
    Future.delayed(Duration.zero, () {
      restoreWindowPosition(WindowType.Terminal, windowId: windowId());
    });
    _scheduleBarSync();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    _terminalClipboardNotice.clear();
    _terminalClipboardNoticeCancel?.call();
    super.dispose();
  }

  Future<void> _restoreSessions(String arguments) async {
    Map<String, dynamic>? args;
    try {
      args = jsonDecode(arguments) as Map<String, dynamic>;
    } catch (e) {
      debugPrint("Error parsing JSON arguments in _restoreSessions: $e");
      return;
    }
    final persistentSessions =
        args['persistent_sessions'] as List<dynamic>? ?? [];
    final sortedSessions = persistentSessions.whereType<int>().toList()..sort();
    var peerId = args['peer_id'] as String? ?? '';
    if (peerId.isEmpty) {
      if (tabController.state.value.tabs.isEmpty ||
          tabController.state.value.selected >=
              tabController.state.value.tabs.length) {
        debugPrint('[TerminalTabPage] Skip restore: no selected tab');
        return;
      }
      final currentTab = tabController.state.value.selectedTabInfo;
      final parsed = _parseTabKey(currentTab.key);
      if (parsed == null) return;
      peerId = parsed.$1;
    }
    final existingTerminalIds = tabController.state.value.tabs
        .map((tab) => _parseTabKey(tab.key))
        .where((parsed) => parsed != null && parsed.$1 == peerId)
        .map((parsed) => parsed!.$2)
        .toSet();
    if (existingTerminalIds.isEmpty) {
      debugPrint(
          '[TerminalTabPage] Skip restore: no seed tab for peer $peerId');
      return;
    }
    for (final terminalId in sortedSessions) {
      if (!existingTerminalIds.add(terminalId)) {
        continue;
      }
      _addNewTerminal(peerId, terminalId: terminalId);
      // A delay is required to ensure the UI has sufficient time to update
      // before adding the next terminal. Without this delay, `_TerminalPageState::dispose()`
      // may be called prematurely while the tab widget is still in the tab controller.
      // This behavior is likely due to a race condition between the UI rendering lifecycle
      // and the addition of new tabs. Attempts to use `_TerminalPageState::addPostFrameCallback()`
      // to wait for the previous page to be ready were unsuccessful, as the observed call sequence is:
      // `initState() 2 -> dispose() 2 -> postFrameCallback() 2`, followed by `initState() 3`.
      // The `Future.delayed` approach mitigates this issue by introducing a buffer period,
      // allowing the UI to stabilize before proceeding.
      await Future.delayed(const Duration(milliseconds: 300));
    }
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (event is KeyDownEvent) {
      // Use Cmd+T on macOS, Ctrl+Shift+T on other platforms
      if (event.logicalKey == LogicalKeyboardKey.keyT) {
        if (isMacOS &&
            HardwareKeyboard.instance.isMetaPressed &&
            !HardwareKeyboard.instance.isShiftPressed) {
          // macOS: Cmd+T (standard for new tab)
          _addNewTerminalForCurrentPeer();
          return true;
        } else if (!isMacOS &&
            HardwareKeyboard.instance.isControlPressed &&
            HardwareKeyboard.instance.isShiftPressed) {
          // Other platforms: Ctrl+Shift+T (to avoid conflict with Ctrl+T in terminal)
          _addNewTerminalForCurrentPeer();
          return true;
        }
      }

      // Use Cmd+W on macOS, Ctrl+Shift+W on other platforms
      if (event.logicalKey == LogicalKeyboardKey.keyW) {
        if (isMacOS &&
            HardwareKeyboard.instance.isMetaPressed &&
            !HardwareKeyboard.instance.isShiftPressed) {
          // macOS: Cmd+W (standard for close tab)
          final currentTab = tabController.state.value.selectedTabInfo;
          if (tabController.state.value.tabs.length > 1) {
            _closeTab(currentTab.key);
            return true;
          }
        } else if (!isMacOS &&
            HardwareKeyboard.instance.isControlPressed &&
            HardwareKeyboard.instance.isShiftPressed) {
          // Other platforms: Ctrl+Shift+W (to avoid conflict with Ctrl+W word delete)
          final currentTab = tabController.state.value.selectedTabInfo;
          if (tabController.state.value.tabs.length > 1) {
            _closeTab(currentTab.key);
            return true;
          }
        }
      }

      // Use Alt+Left/Right for tab navigation (avoids conflicts)
      if (HardwareKeyboard.instance.isAltPressed) {
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          // Previous tab
          final currentIndex = tabController.state.value.selected;
          if (currentIndex > 0) {
            tabController.jumpTo(currentIndex - 1);
          }
          return true;
        } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
          // Next tab
          final currentIndex = tabController.state.value.selected;
          if (currentIndex < tabController.length - 1) {
            tabController.jumpTo(currentIndex + 1);
          }
          return true;
        }
      }

      // Check for Cmd/Ctrl + Number (switch to specific tab)
      final numberKeys = [
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
        LogicalKeyboardKey.digit5,
        LogicalKeyboardKey.digit6,
        LogicalKeyboardKey.digit7,
        LogicalKeyboardKey.digit8,
        LogicalKeyboardKey.digit9,
      ];

      for (int i = 0; i < numberKeys.length; i++) {
        if (event.logicalKey == numberKeys[i] &&
            ((isMacOS && HardwareKeyboard.instance.isMetaPressed) ||
                (!isMacOS && HardwareKeyboard.instance.isControlPressed))) {
          if (i < tabController.length) {
            tabController.jumpTo(i);
            return true;
          }
        }
      }
    }
    return false;
  }

  void _addNewTerminal(String peerId, {int? terminalId}) {
    // Find first tab for this peer to get connection parameters
    final firstTab = tabController.state.value.tabs.firstWhere(
      (tab) {
        final last = tab.key.lastIndexOf('_');
        return last > 0 && tab.key.substring(0, last) == peerId;
      },
    );
    if (firstTab.page is TerminalPage) {
      final page = firstTab.page as TerminalPage;
      final newTerminalId = terminalId ?? _nextTerminalId++;
      if (terminalId != null && terminalId >= _nextTerminalId) {
        _nextTerminalId = terminalId + 1;
      }
      tabController.add(_createTerminalTab(
        peerId: peerId,
        terminalId: newTerminalId,
        password: page.password,
        loginMethod: page.loginMethod,
        isSharedPassword: page.isSharedPassword,
        forceRelay: page.forceRelay,
        connToken: page.connToken,
      ));
      _scheduleBarSync();
    }
  }

  void _addNewTerminalForCurrentPeer({int? terminalId}) {
    final currentTab = tabController.state.value.selectedTabInfo;
    final parsed = _parseTabKey(currentTab.key);
    if (parsed == null) return;
    final (peerId, _) = parsed;
    _addNewTerminal(peerId, terminalId: terminalId);
  }

  TabInfo? _selectedTab() {
    final tabState = tabController.state.value;
    if (tabState.tabs.isEmpty ||
        tabState.selected < 0 ||
        tabState.selected >= tabState.tabs.length) {
      return null;
    }
    return tabState.tabs[tabState.selected];
  }

  TerminalModel? _terminalModelForKey(String tabKey) {
    final parsed = _parseTabKey(tabKey);
    if (parsed == null) return null;
    final (peerId, terminalId) = parsed;
    final ffi = TerminalConnectionManager.getExistingConnection(peerId);
    return ffi?.terminalModels[terminalId];
  }

  void _stepFontSize(double delta) {
    final next = (_fontSize + delta).clamp(_kMinFontSize, _kMaxFontSize);
    if (next == _fontSize) return;
    setState(() => _fontSize = next.toDouble());
  }

  void _resetFontSize() {
    if (_fontSize == _kDefaultFontSize) return;
    setState(() => _fontSize = _kDefaultFontSize);
  }

  Future<void> _copyTerminalSelection(TerminalModel? model) async {
    if (model == null) return;
    final selection = model.terminalController.selection;
    if (selection == null || selection.isCollapsed) return;
    final text = model.terminal.buffer.getText(selection);
    model.terminalController.clearSelection();
    final copied = await writeTerminalClipboard(text, userInitiated: true);
    if (!mounted) return;
    if (copied) {
      showToast(
        translate('Copy to clipboard'),
        kind: DeskLinkToastKind.success,
      );
    }
  }

  Future<void> _pasteToTerminal(TerminalModel? model) async {
    if (model == null) return;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (!mounted || text == null || text.isEmpty) return;
    await model.pasteText(text);
    if (mounted) {
      model.terminalController.clearSelection();
    }
  }

  void _clearTerminalBuffer(TerminalModel? model) {
    if (model == null) return;
    model.terminalController.clearSelection();
    model.terminal.eraseScrollbackOnly();
    if (!model.terminal.isUsingAltBuffer) {
      model.terminal.eraseDisplay();
      model.terminal.buffer.setCursor(0, 0);
    }
    model.terminal.write('');
  }

  Future<void> _sendQuickCommand(TerminalModel? model, String payload) async {
    if (model == null) return;
    await model.sendVirtualKey(payload);
  }

  Future<void> _openCustomCommandDialog(TerminalModel? model) async {
    if (model == null || !mounted) return;
    final command = await showDeskLinkDialog<String>(
      context: context,
      builder: (_) => const _TerminalCustomCommandDialog(),
    );
    if (!mounted || command == null || command.isEmpty) return;
    await model.sendVirtualKey(command);
  }

  Future<void> _confirmDisconnectCurrentTab() async {
    final selectedTab = _selectedTab();
    if (selectedTab == null || _disconnectDialogOpen || !mounted) return;
    _disconnectDialogOpen = true;
    try {
      if (await desktopTryShowTabAuditDialogCloseCancelled(
        id: selectedTab.key,
        tabController: tabController,
      )) {
        return;
      }
      if (!mounted) return;
      final confirmed = await showDeskLinkActionConfirmDialog(
        context: context,
        title: translate('Disconnect'),
        message: '确定断开终端「${selectedTab.label}」并关闭当前标签页吗？',
        confirmLabel: translate('Disconnect'),
        cancelLabel: translate('Cancel'),
        destructive: true,
        icon: Icons.power_settings_new_rounded,
      );
      if (confirmed && mounted) {
        await _closeTab(selectedTab.key);
      }
    } finally {
      _disconnectDialogOpen = false;
    }
  }

  Widget _buildTerminalTabPill(
    String key,
    Widget icon,
    Widget label,
    TabThemeConf themeConf,
  ) {
    return Obx(() {
      final isDark = DeskLinkTheme.isDark(context);
      final selectedTab = _selectedTab();
      final isSelected = selectedTab?.key == key;
      final model = _terminalModelForKey(key);
      return AnimatedBuilder(
        animation: model ?? Listenable.merge(const <Listenable>[]),
        builder: (context, _) {
          final opened = model?.terminalOpened ?? false;
          final dotColor =
              opened ? DeskLinkTheme.onlineColor : DeskLinkTheme.warningColor;
          final bgColor = isSelected
              ? DeskLinkTheme.elevatedColor(context)
              : DeskLinkTheme.subtleColor(context)
                  .withOpacity(isDark ? 0.50 : 0.72);
          final borderColor = isSelected
              ? DeskLinkTheme.borderColor(context)
              : DeskLinkTheme.hairlineColor(context);

          return Container(
            height: 22,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
              border: Border.all(color: borderColor, width: 1.0),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: dotColor,
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  isSelected ? selectedIcon : unselectedIcon,
                  size: 13,
                  color: isSelected
                      ? DeskLinkTheme.actionBlue(context)
                      : DeskLinkTheme.textMuted(context),
                ),
                const SizedBox(width: 5),
                DefaultTextStyle.merge(
                  style: DeskLinkTypeScale.caption(
                    context,
                    tabular: true,
                    fontWeight:
                        isSelected ? FontWeight.w600 : FontWeight.w500,
                    color: isSelected
                        ? DeskLinkTheme.textPrimary(context)
                        : DeskLinkTheme.textMuted(context),
                  ),
                  child: label,
                ),
              ],
            ),
          );
        },
      );
    });
  }

  Widget _buildTopActionBar(BuildContext context) {
    return Obx(() {
      final selectedTab = _selectedTab();
      final parsed =
          selectedTab == null ? null : _parseTabKey(selectedTab.key);
      final model =
          selectedTab == null ? null : _terminalModelForKey(selectedTab.key);
      final listenables = <Listenable>[
        if (model != null) ...[model, model.terminalController],
      ];

      return AnimatedBuilder(
        animation: Listenable.merge(listenables),
        builder: (context, _) {
          final isDark = DeskLinkTheme.isDark(context);
          final borderColor = DeskLinkTheme.borderColor(context);
          final isConnected = model?.terminalOpened ?? false;
          final hasSelection = model?.terminalController.selection != null &&
              !model!.terminalController.selection!.isCollapsed;

          return Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: DeskLinkSpacing.md),
            decoration: BoxDecoration(
              color: DeskLinkTheme.cardColor(context),
              border: Border(
                top: BorderSide(color: borderColor, width: 1.0),
                bottom: BorderSide(color: borderColor, width: 1.0),
              ),
            ),
            child: Row(
              children: [
                DeskLinkTheme.statusPill(
                  context,
                  label: isConnected ? '已连接' : '连接中',
                  color: isConnected
                      ? DeskLinkTheme.onlineColor
                      : DeskLinkTheme.warningColor,
                  icon: isConnected
                      ? Icons.terminal_rounded
                      : Icons.sync_rounded,
                ),
                if (parsed != null) ...[
                  const SizedBox(width: DeskLinkSpacing.sm),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: DeskLinkTheme.subtleColor(context),
                      borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
                      border: Border.all(
                        color: DeskLinkTheme.hairlineColor(context),
                        width: 1.0,
                      ),
                    ),
                    child: Text(
                      '#${parsed.$2}',
                      style: DeskLinkTypeScale.caption(
                        context,
                        tabular: true,
                        color: DeskLinkTheme.textSecondary(context),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: DeskLinkSpacing.md),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildFontStepper(context, isDark),
                          const SizedBox(width: DeskLinkSpacing.sm),
                          _TerminalActionButton(
                            icon: Icons.content_copy_rounded,
                            label: '复制',
                            tooltip: translate('Copy to clipboard'),
                            enabled: model != null && hasSelection,
                            onPressed: () =>
                                unawaited(_copyTerminalSelection(model)),
                          ),
                          const SizedBox(width: 6),
                          _TerminalActionButton(
                            icon: Icons.content_paste_rounded,
                            label: translate('Paste'),
                            tooltip: translate('Paste'),
                            enabled: model != null,
                            onPressed: () => unawaited(_pasteToTerminal(model)),
                          ),
                          const SizedBox(width: 6),
                          _TerminalActionButton(
                            icon: Icons.layers_clear_outlined,
                            label: translate('Clear'),
                            tooltip: translate('Clear'),
                            enabled: model != null,
                            onPressed: () => _clearTerminalBuffer(model),
                          ),
                          const SizedBox(width: 6),
                          _buildQuickCommandMenu(context, model),
                          const SizedBox(width: 6),
                          _TerminalActionButton(
                            icon: Icons.add_rounded,
                            label: translate('New tab'),
                            tooltip: translate('New tab'),
                            enabled: selectedTab != null,
                            onPressed: _addNewTerminalForCurrentPeer,
                          ),
                          const SizedBox(width: DeskLinkSpacing.sm),
                          _TerminalActionButton(
                            icon: Icons.power_settings_new_rounded,
                            label: translate('Disconnect'),
                            tooltip: translate('Disconnect'),
                            destructive: true,
                            enabled: selectedTab != null,
                            onPressed: () =>
                                unawaited(_confirmDisconnectCurrentTab()),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      );
    });
  }

  Widget _buildFontStepper(BuildContext context, bool isDark) {
    final borderColor = DeskLinkTheme.borderColor(context);
    final hairline = DeskLinkTheme.hairlineColor(context);
    final canDecrease = _fontSize > _kMinFontSize;
    final canIncrease = _fontSize < _kMaxFontSize;

    return Container(
      height: 28,
      decoration: BoxDecoration(
        color: DeskLinkTheme.subtleColor(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
        border: Border.all(color: borderColor, width: 1.0),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StepperButton(
            label: 'A-',
            tooltip: '减小字号',
            enabled: canDecrease,
            onTap: () => _stepFontSize(-1),
          ),
          Container(width: 1, height: 14, color: hairline),
          Tooltip(
            message: '重置字号 (13px)',
            child: InkWell(
              onTap: _fontSize == _kDefaultFontSize ? null : _resetFontSize,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  '${_fontSize.round()}px',
                  style: DeskLinkTypeScale.caption(
                    context,
                    tabular: true,
                    fontWeight: FontWeight.w600,
                    color: DeskLinkTheme.textPrimary(context),
                  ),
                ),
              ),
            ),
          ),
          Container(width: 1, height: 14, color: hairline),
          _StepperButton(
            label: 'A+',
            tooltip: '增大字号',
            enabled: canIncrease,
            onTap: () => _stepFontSize(1),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickCommandMenu(
    BuildContext context,
    TerminalModel? model,
  ) {
    final enabled = model != null;
    final borderColor = DeskLinkTheme.borderColor(context);
    return PopupMenuButton<String>(
      enabled: enabled,
      tooltip: '快捷命令',
      color: DeskLinkTheme.elevatedColor(context),
      elevation: 0,
      offset: const Offset(0, 32),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        side: BorderSide(color: borderColor, width: 1.0),
      ),
      onSelected: (value) {
        if (value == '__custom__') {
          unawaited(_openCustomCommandDialog(model));
        } else {
          unawaited(_sendQuickCommand(model, value));
        }
      },
      itemBuilder: (ctx) => <PopupMenuEntry<String>>[
        _quickCommandItem(ctx, '\x03', '中断进程', 'Ctrl+C'),
        _quickCommandItem(ctx, '\x0c', '重绘屏幕', 'Ctrl+L'),
        _quickCommandItem(ctx, '\x04', '发送 EOF', 'Ctrl+D'),
        const PopupMenuDivider(height: 8),
        _quickCommandItem(ctx, 'pwd\r', '当前路径', 'pwd'),
        _quickCommandItem(ctx, 'ls -la\r', '列出文件', 'ls -la'),
        _quickCommandItem(ctx, 'df -h\r', '磁盘空间', 'df -h'),
        _quickCommandItem(ctx, 'uname -a\r', '系统信息', 'uname -a'),
        const PopupMenuDivider(height: 8),
        PopupMenuItem<String>(
          value: '__custom__',
          height: 36,
          child: Row(
            children: [
              Icon(
                Icons.edit_note_rounded,
                size: 16,
                color: DeskLinkTheme.actionBlue(ctx),
              ),
              const SizedBox(width: 8),
              Text(
                '发送自定义命令…',
                style: DeskLinkTypeScale.body(
                  ctx,
                  color: DeskLinkTheme.actionBlue(ctx),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
      child: _TerminalActionButton(
        icon: Icons.bolt_rounded,
        label: '快捷命令',
        enabled: enabled,
        handleTap: false,
      ),
    );
  }

  PopupMenuItem<String> _quickCommandItem(
    BuildContext context,
    String payload,
    String title,
    String badge,
  ) {
    return PopupMenuItem<String>(
      value: payload,
      height: 34,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            title,
            style: DeskLinkTypeScale.body(
              context,
              color: DeskLinkTheme.textPrimary(context),
            ),
          ),
          const SizedBox(width: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: DeskLinkTheme.cardColor(context),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: DeskLinkTheme.hairlineColor(context),
                width: 1.0,
              ),
            ),
            child: Text(
              badge,
              style: DeskLinkTheme.monoStyle(
                context,
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: DeskLinkTheme.textMuted(context),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTerminalViewport(Widget pageView) {
    return Column(
      children: [
        _buildTopActionBar(context),
        Expanded(
          child: ColoredBox(
            color: DeskLinkTheme.darkCanvas,
            child: Theme(
              data: Theme.of(context).copyWith(
                scaffoldBackgroundColor: DeskLinkTheme.darkCanvas,
              ),
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(_fontSize / _kDefaultFontSize),
                ),
                child: pageView,
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final child = Scaffold(
      backgroundColor: DeskLinkTheme.windowBg(context),
      body: DesktopTab(
        controller: tabController,
        onWindowCloseButton: handleWindowCloseButton,
        tail: _buildAddButton(),
        selectedTabBackgroundColor: Colors.transparent,
        unSelectedTabBackgroundColor: Colors.transparent,
        selectedBorderColor: null,
        tabBuilder: _buildTerminalTabPill,
        pageViewBuilder: _buildTerminalViewport,
        labelGetter: DesktopTab.tablabelGetter,
        tabMenuBuilder: (key) {
          final parsed = _parseTabKey(key);
          if (parsed == null) return Container();
          final (peerId, _) = parsed;
          return _tabMenuBuilder(peerId, () {});
        },
      ),
    );
    final tabWidget = isLinux
        ? buildVirtualWindowFrame(context, child)
        : workaroundWindowBorder(
            context,
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: DeskLinkTheme.borderColor(context)),
              ),
              child: child,
            ),
          );
    return isMacOS || kUseCompatibleUiMode
        ? tabWidget
        : SubWindowDragToResizeArea(
            child: tabWidget,
            resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
            enableResizeEdges: subWindowManagerEnableResizeEdges,
            windowId: stateGlobal.windowId,
          );
  }

  void onRemoveId(String id) {
    if (tabController.state.value.tabs.isEmpty) {
      WindowController.fromWindowId(windowId()).close();
    }
  }

  Future<void> _closeWindowFromConnection() async {
    await _closeAllTabs();
    await WindowController.fromWindowId(windowId()).close();
  }

  int windowId() {
    return widget.params["windowId"];
  }

  Widget _buildAddButton() {
    return ActionIcon(
      message: 'New tab',
      icon: IconFont.add,
      onTap: () {
        _addNewTerminalForCurrentPeer();
      },
      isClose: false,
    );
  }

  Future<bool> handleWindowCloseButton() async {
    final connLength = tabController.state.value.tabs.length;
    if (connLength == 1) {
      if (await desktopTryShowTabAuditDialogCloseCancelled(
        id: tabController.state.value.tabs[0].key,
        tabController: tabController,
      )) {
        return false;
      }
    }
    if (connLength <= 1) {
      await _closeAllTabs();
      return true;
    } else {
      final bool res;
      if (!option2bool(kOptionEnableConfirmClosingTabs,
          bind.mainGetLocalOption(key: kOptionEnableConfirmClosingTabs))) {
        res = true;
      } else {
        res = await closeConfirmDialog();
      }
      if (res) {
        await _closeAllTabs();
      }
      return res;
    }
  }
}

class _StepperButton extends StatefulWidget {
  final String label;
  final String tooltip;
  final bool enabled;
  final VoidCallback onTap;

  const _StepperButton({
    required this.label,
    required this.tooltip,
    required this.enabled,
    required this.onTap,
  });

  @override
  State<_StepperButton> createState() => _StepperButtonState();
}

class _StepperButtonState extends State<_StepperButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final fgColor = widget.enabled
        ? DeskLinkTheme.textPrimary(context)
        : DeskLinkTheme.textMuted(context).withOpacity(0.5);
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.enabled ? widget.onTap : null,
          child: Container(
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.center,
            color: widget.enabled && _hovered
                ? DeskLinkTheme.glassHoverFill(context)
                : Colors.transparent,
            child: Text(
              widget.label,
              style: DeskLinkTypeScale.caption(
                context,
                fontWeight: FontWeight.w600,
                color: fgColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TerminalActionButton extends StatefulWidget {
  final IconData icon;
  final String label;
  final String? tooltip;
  final bool enabled;
  final bool destructive;
  final bool handleTap;
  final VoidCallback? onPressed;

  const _TerminalActionButton({
    required this.icon,
    required this.label,
    this.tooltip,
    this.enabled = true,
    this.destructive = false,
    this.handleTap = true,
    this.onPressed,
  });

  @override
  State<_TerminalActionButton> createState() => _TerminalActionButtonState();
}

class _TerminalActionButtonState extends State<_TerminalActionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isEnabled =
        widget.enabled && (!widget.handleTap || widget.onPressed != null);
    final fgColor = !isEnabled
        ? DeskLinkTheme.textMuted(context).withOpacity(0.55)
        : (widget.destructive
            ? DeskLinkTheme.dangerAccent(context)
            : DeskLinkTheme.textPrimary(context));
    final bgColor = !isEnabled
        ? DeskLinkTheme.subtleColor(context).withOpacity(0.45)
        : (widget.destructive
            ? (_hovered
                ? DeskLinkTheme.dangerAccent(context).withOpacity(0.18)
                : DeskLinkTheme.dangerBg(context))
            : (_hovered
                ? DeskLinkTheme.glassHoverFill(context)
                : DeskLinkTheme.subtleColor(context)));
    final borderColor = !isEnabled
        ? DeskLinkTheme.hairlineColor(context)
        : (widget.destructive
            ? DeskLinkTheme.dangerAccent(context).withOpacity(0.32)
            : DeskLinkTheme.borderColor(context));

    final Widget content = DeskLinkPressScale(
      enabled: isEnabled,
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
          border: Border.all(color: borderColor, width: 1.0),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(widget.icon, size: 14, color: fgColor),
            const SizedBox(width: 5),
            Text(
              widget.label,
              style: DeskLinkTypeScale.caption(
                context,
                color: fgColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );

    Widget btn = MouseRegion(
      cursor:
          isEnabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: widget.handleTap
          ? GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: isEnabled ? widget.onPressed : null,
              child: content,
            )
          : content,
    );

    final tip = widget.tooltip?.trim() ?? '';
    if (tip.isNotEmpty) {
      btn = Tooltip(message: tip, child: btn);
    }
    return btn;
  }
}

class _TerminalCustomCommandDialog extends StatefulWidget {
  const _TerminalCustomCommandDialog();

  @override
  State<_TerminalCustomCommandDialog> createState() =>
      _TerminalCustomCommandDialogState();
}

class _TerminalCustomCommandDialogState
    extends State<_TerminalCustomCommandDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _appendEnter = true;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final raw = _controller.text;
    if (raw.isEmpty) return;
    Navigator.of(context).pop(_appendEnter ? '$raw\r' : raw);
  }

  @override
  Widget build(BuildContext context) {
    return DeskLinkDialog(
      title: '发送快捷命令',
      icon: Icons.terminal_rounded,
      onCancel: () => Navigator.of(context).pop(),
      onSubmit: _submit,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            style: DeskLinkTheme.monoStyle(context, fontSize: 13.5),
            decoration: DeskLinkInputDecoration.of(
              context,
              hintText: '例如: docker ps -a',
              labelText: '命令内容',
            ),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: DeskLinkSpacing.sm),
          CheckboxListTile(
            value: _appendEnter,
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            activeColor: DeskLinkTheme.actionBlue(context),
            title: Text(
              '发送后自动附加回车 (Enter)',
              style: DeskLinkTypeScale.caption(
                context,
                color: DeskLinkTheme.textSecondary(context),
              ),
            ),
            onChanged: (v) {
              if (v == null) return;
              setState(() => _appendEnter = v);
            },
          ),
        ],
      ),
      actions: [
        DeskLinkButton(
          variant: DeskLinkButtonVariant.secondary,
          height: 36,
          onPressed: () => Navigator.of(context).pop(),
          label: translate('Cancel'),
        ),
        DeskLinkButton(
          variant: DeskLinkButtonVariant.primary,
          height: 36,
          onPressed: _submit,
          label: '发送',
        ),
      ],
    );
  }
}
