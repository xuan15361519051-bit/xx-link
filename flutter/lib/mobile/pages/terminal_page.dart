import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/desklink/desklink_components.dart';
import 'package:flutter_hbb/desklink/desklink_glass.dart';
import 'package:flutter_hbb/desklink/desklink_motion.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desklink/terminal_prompt.dart';
import 'package:flutter_hbb/models/input_modifier_utils.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/terminal_copy_shortcut.dart';
import 'package:flutter_hbb/models/terminal_model.dart';
import 'package:flutter_hbb/models/terminal_mouse_handler.dart';
import 'package:flutter_hbb/mobile/terminal_keyboard_utils.dart';
import 'package:flutter_hbb/web/dummy.dart'
    if (dart.library.html) 'package:flutter_hbb/web/terminal_font.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:xterm/xterm.dart';
import '../../desktop/pages/terminal_connection_manager.dart';
import '../../consts.dart';

const _terminalBackgroundOpacity = 0.7;

Widget _buildTerminalViewForPlatform({
  required bool reportMouseInput,
  required bool reportTouchInput,
  required Terminal terminal,
  required TerminalController controller,
  required TerminalStyle textStyle,
  required EdgeInsets padding,
  required bool deleteDetection,
  required Map<ShortcutActivator, Intent>? shortcuts,
  required FocusOnKeyEventCallback onKeyEvent,
  required void Function(TapDownDetails, CellOffset) onSecondaryTapDown,
}) {
  if (reportMouseInput || reportTouchInput) {
    return TerminalMouseInteraction(
      terminal,
      controller: controller,
      autofocus: true,
      textStyle: textStyle,
      deleteDetection: deleteDetection,
      reportTouchInput: reportTouchInput,
      shortcuts: shortcuts,
      onKeyEvent: onKeyEvent,
      backgroundOpacity: _terminalBackgroundOpacity,
      padding: padding,
      onSecondaryTapDown: onSecondaryTapDown,
    );
  }
  return TerminalView(
    terminal,
    controller: controller,
    autofocus: true,
    textStyle: textStyle,
    deleteDetection: deleteDetection,
    shortcuts: shortcuts,
    onKeyEvent: onKeyEvent,
    backgroundOpacity: _terminalBackgroundOpacity,
    padding: padding,
    onSecondaryTapDown: onSecondaryTapDown,
  );
}

class TerminalPage extends StatefulWidget {
  const TerminalPage({
    Key? key,
    required this.id,
    required this.password,
    required this.isSharedPassword,
    this.forceRelay,
    this.connToken,
    this.loginMethod = '',
  }) : super(key: key);
  final String id;
  final String loginMethod;
  final String? password;
  final bool? forceRelay;
  final bool? isSharedPassword;
  final String? connToken;
  final terminalId = 0;

  @override
  State<TerminalPage> createState() => _TerminalPageState();
}

class _TerminalPageState extends State<TerminalPage>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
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

  late FFI _ffi;
  late TerminalModel _terminalModel;
  double? _cellHeight;
  double _sysKeyboardHeight = 0;
  Timer? _keyboardDebounce;
  final GlobalKey _keyboardKey = GlobalKey();
  double _keyboardHeight = 0;
  late bool _showTerminalExtraKeys;
  // Ctrl lock state for virtual keyboard: active key presses are mapped to control codes
  bool _ctrlLocked = false;
  bool _altLocked = false;
  // Row3 expand/collapse state for compact keyboard layout
  bool _row3Expanded = false;
  bool _closeDialogOpen = false;
  bool _editingPrompt = false;
  String? _terminalError;
  late final ValueNotifier<String> _connectingStatusNotifier;
  // For iOS edge swipe gesture
  double _swipeStartX = 0;
  double _swipeCurrentX = 0;
  ScaffoldFeatureController<MaterialBanner, MaterialBannerClosedReason>?
      _terminalClipboardNoticeController;
  final _terminalClipboardNotice = TerminalClipboardNoticeCoordinator<int>();
  final UniqueKey _uniqueKey = UniqueKey();

  // For web only.
  // 'monospace' does not work on web, use Google Fonts, `??` is only for null safety.
  final String _robotoMonoFontFamily = isWeb
      ? (GoogleFonts.robotoMono().fontFamily ?? 'monospace')
      : 'monospace';

  SessionID get sessionId => _ffi.sessionId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    if (isWeb) {
      loadLocalTerminalFontIfNeeded();
    }

    debugPrint(
        '[TerminalPage] Initializing terminal ${widget.terminalId} for peer ${widget.id}');

    // Use shared FFI instance from connection manager
    _ffi = TerminalConnectionManager.getConnection(
      peerId: widget.id,
      loginMethod: widget.loginMethod,
      password: widget.password,
      isSharedPassword: widget.isSharedPassword,
      forceRelay: widget.forceRelay,
      connToken: widget.connToken,
    );

    // Create terminal model with specific terminal ID
    _terminalModel = TerminalModel(_ffi, widget.terminalId);
    if (_canHandleTerminalClipboardWriteRequest) {
      _terminalModel.onClipboardWriteBlocked =
          _handleTerminalClipboardWriteBlocked;
      _terminalModel.onClipboardWriteSucceeded =
          _handleTerminalClipboardWriteSucceeded;
    }
    debugPrint(
        '[TerminalPage] Terminal model created for terminal ${widget.terminalId}');

    _terminalModel.onResizeExternal = (w, h, pw, ph) {
      _cellHeight = ph * 1.0;
    };

    // Register this terminal model with FFI for event routing
    TerminalConnectionManager.registerTerminalModel(
      _ffi,
      widget.terminalId,
      _terminalModel,
    );

    // Auto-close connection when shell exits
    _terminalModel.onClosed = () {
      if (mounted) {
        closeConnection(id: widget.id);
      }
    };

    // Web desktop users have full hardware keyboard access, so the on-screen
    // terminal extra keys bar is unnecessary and disabled.
    _showTerminalExtraKeys = !isWebDesktop &&
        mainGetLocalBoolOptionSync(kOptionEnableShowTerminalExtraKeys);
    _terminalModel.isCtrlLocked = () => _ctrlLocked;
    _terminalModel.clearCtrlLock = () {
      if (_ctrlLocked && mounted) setState(() => _ctrlLocked = false);
    };
    _terminalModel.isAltLocked = () => _altLocked;
    _terminalModel.clearAltLock = () {
      if (_altLocked && mounted) setState(() => _altLocked = false);
    };
    // Load Row3 expand/collapse state from persistent storage. The raw option
    // read keeps Row3 collapsed when no value has been saved yet.
    _row3Expanded =
        bind.mainGetLocalOption(key: kOptionShowTerminalCtrlKeys) == 'Y';
    // Initialize terminal connection
    _connectingStatusNotifier = ValueNotifier<String>(translate('Connecting...'));
    _terminalModel.addListener(_handleTerminalStateChanged);
    _terminalModel.terminal.addListener(_handleTerminalStateChanged);
    _ffi.ffiModel.addListener(_handleTerminalStateChanged);
    _ffi.dialogManager.connectingStageStatus
        .addListener(_handleConnectingStageChanged);
    _ffi.dialogManager.setConnectingStageHosted(true);

    WakelockManager.enable(_uniqueKey);
    if (isAndroid) {
      unawaited(_ffi.invokeMethod("enable_soft_keyboard", true));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _ffi.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);

      if (isAndroid || _showTerminalExtraKeys) {
        _updateKeyboardHeight();
      }
    });
    _ffi.ffiModel.updateEventListener(_ffi.sessionId, widget.id);
  }

  String _resolveDeviceTitle() {
    final alias = bind.mainGetPeerOptionSync(id: widget.id, key: 'alias').trim();
    if (alias.isNotEmpty) return alias;
    final host = _ffi.ffiModel.pi.hostname.trim();
    if (host.isNotEmpty) return host;
    final formatted = formatID(widget.id);
    return formatted.isNotEmpty ? formatted : widget.id;
  }

  void _handleConnectingStageChanged() {
    if (!mounted) return;
    final stageText =
        _ffi.dialogManager.connectingStageStatus.value?.trim() ?? '';
    final nextText = stageText.isNotEmpty
        ? stageText
        : (_ffi.ffiModel.pi.isSet.value
            ? '正在启动远程终端...'
            : translate('Connecting...'));
    if (_connectingStatusNotifier.value != nextText) {
      _connectingStatusNotifier.value = nextText;
    }
  }

  void _handleTerminalStateChanged() {
    if (!mounted) return;
    _handleConnectingStageChanged();
    String? nextError = _terminalError;
    if (_terminalModel.terminalOpened) {
      nextError = null;
    } else {
      final bufferError = _extractTerminalBufferError();
      if (bufferError != null) {
        nextError = bufferError;
      } else if (_ffi.closed) {
        nextError = '远程终端连接已断开';
      }
    }
    if (nextError != _terminalError || _terminalModel.terminalOpened) {
      setState(() {
        _terminalError = nextError;
      });
    }
  }

  String? _extractTerminalBufferError() {
    final lines = _terminalModel.terminal.buffer.lines;
    final checkCount = min(lines.length, 24);
    for (var i = lines.length - 1; i >= lines.length - checkCount; i--) {
      final line = lines[i].getText().trim();
      if (line.isEmpty) continue;
      if (line.startsWith('Failed to open terminal:') ||
          line.startsWith('Terminal error:')) {
        return line;
      }
    }
    return null;
  }

  void _retryTerminalOpen() {
    if (!mounted) return;
    unawaited(DeskLinkHaptics.selection());
    setState(() {
      _terminalError = null;
      _connectingStatusNotifier.value = '正在重新打开远程终端...';
    });
    if (_ffi.closed) {
      closeConnection(id: widget.id);
      return;
    }
    unawaited(_terminalModel.openTerminal(force: true));
  }

  void _cancelConnecting() {
    unawaited(DeskLinkHaptics.selection());
    closeConnection(id: widget.id);
  }

  Future<void> _requestCloseSession() async {
    if (allowAskForNoteAtEndOfConnection(_ffi, true)) {
      clientClose(sessionId, _ffi);
      return;
    }
    if (!_terminalModel.terminalOpened) {
      closeConnection(id: widget.id);
      return;
    }
    if (!isAndroid) {
      clientClose(sessionId, _ffi);
      return;
    }
    if (_closeDialogOpen || !mounted) return;
    _closeDialogOpen = true;
    try {
      final hostTitle = _resolveDeviceTitle();
      final confirmed = await showDeskLinkActionConfirmDialog(
        context: context,
        title: '断开远程终端',
        message: '确定断开与「$hostTitle」的终端连接并返回设备页吗？',
        confirmLabel: translate('Disconnect'),
        cancelLabel: translate('Cancel'),
        destructive: true,
        icon: Icons.power_settings_new_rounded,
      );
      if (confirmed && mounted) {
        closeConnection(id: widget.id);
      }
    } finally {
      _closeDialogOpen = false;
    }
  }

  void _toggleExtraKeys() {
    final next = !_showTerminalExtraKeys;
    unawaited(DeskLinkHaptics.selection());
    setState(() {
      _showTerminalExtraKeys = next;
      if (!next) {
        _ctrlLocked = false;
        _altLocked = false;
      }
    });
    unawaited(mainSetLocalBoolOption(kOptionEnableShowTerminalExtraKeys, next));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _updateKeyboardHeight();
    });
  }

  void _handleTerminalClipboardWriteBlocked(String clipboardText) {
    if (!mounted) return;
    final option = bind.mainGetLocalOption(
      key: kOptionAllowTerminalClipboardWrite,
    );
    final request = _terminalClipboardNotice.recordBlocked(
      source: widget.terminalId,
      text: clipboardText,
      option: option,
      canWrite: (_) => _canWriteTerminalClipboard,
    );
    if (request != null) _showTerminalClipboardNotice(request);
  }

  void _showTerminalClipboardNotice(
    TerminalClipboardNoticeRequest<int> request,
  ) {
    final controller = ScaffoldMessenger.of(context).showMaterialBanner(
      MaterialBanner(
        backgroundColor: DeskLinkTheme.darkElevated,
        dividerColor: DeskLinkTheme.darkBorder,
        leading: const Icon(
          Icons.content_copy_outlined,
          color: DeskLinkTheme.darkAccent,
        ),
        content: Text(
          translate(kTerminalClipboardNoticeMessageKey),
          style: DeskLinkTypeScale.body(
            context,
            color: DeskLinkTheme.darkTextPrimary,
          ),
        ),
        actions: [
          AnimatedBuilder(
            animation: _terminalClipboardNotice,
            builder: (_, __) => TextButton(
              style: TextButton.styleFrom(
                foregroundColor: DeskLinkTheme.darkTextSecondary,
              ),
              onPressed: _terminalClipboardNotice.canClaimAction
                  ? _handleTerminalClipboardNegativeAction
                  : null,
              child: Text(translate(request.negativeActionKey)),
            ),
          ),
          AnimatedBuilder(
            animation: _terminalClipboardNotice,
            builder: (_, __) => TextButton(
              style: TextButton.styleFrom(
                foregroundColor: DeskLinkTheme.darkAccent,
              ),
              onPressed: _terminalClipboardNotice.canClaimAction
                  ? _handleTerminalClipboardPositiveAction
                  : null,
              child: Text(translate(request.actionKey)),
            ),
          ),
        ],
      ),
    );
    _terminalClipboardNoticeController = controller;
    unawaited(controller.closed.then<void>((_) {
      if (!mounted) return;
      if (identical(_terminalClipboardNoticeController, controller)) {
        _terminalClipboardNoticeController = null;
        _terminalClipboardNotice.noticeClosed();
      }
    }));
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

  bool get _canWriteTerminalClipboard =>
      _canHandleTerminalClipboardWriteRequest &&
      !_ffi.closed &&
      _ffi.ffiModel.permissions['clipboard'] != false;

  void _handleTerminalClipboardWriteSucceeded(String _) {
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
          '[TerminalPage] Failed to save terminal clipboard permission: $error');
      return;
    } finally {
      if (mounted) {
        _terminalClipboardNotice.releaseAction();
      }
    }
    if (!mounted) return;
    _closeTerminalClipboardNotice();
  }

  Future<void> _completeTerminalClipboardWrite(
    TerminalClipboardNoticeRequest<int> request,
  ) async {
    var completed = false;
    try {
      completed = await completeTerminalClipboardWrite(
        clipboardText: request.text,
        canWrite: () => _canWriteTerminalClipboard,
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
          '[TerminalPage] Failed to complete terminal clipboard write: $error');
    } finally {
      if (mounted) {
        _terminalClipboardNotice.releaseAction();
      }
    }
    if (!mounted || !completed) return;
    _closeTerminalClipboardNotice();
  }

  void _closeTerminalClipboardNotice() {
    if (!_terminalClipboardNotice.beginClose()) return;
    final controller = _terminalClipboardNoticeController;
    if (controller == null) {
      debugPrint('[TerminalPage] Clipboard notice controller is missing');
      _terminalClipboardNotice.noticeClosed();
      return;
    }
    controller.close();
  }

  @override
  void dispose() {
    _terminalModel.removeListener(_handleTerminalStateChanged);
    _terminalModel.terminal.removeListener(_handleTerminalStateChanged);
    _ffi.ffiModel.removeListener(_handleTerminalStateChanged);
    _ffi.dialogManager.connectingStageStatus
        .removeListener(_handleConnectingStageChanged);
    _ffi.dialogManager.setConnectingStageHosted(false);
    _connectingStatusNotifier.dispose();
    // Unregister terminal model from FFI only if still active
    TerminalConnectionManager.unregisterTerminalModel(
      _ffi,
      widget.terminalId,
      _terminalModel,
    );
    _terminalModel.dispose();
    _keyboardDebounce?.cancel();
    final noticeController = _terminalClipboardNoticeController;
    _terminalClipboardNoticeController = null;
    try {
      noticeController?.close();
    } catch (_) {}
    _terminalClipboardNotice.clear();
    _terminalClipboardNotice.dispose();
    WakelockManager.disable(_uniqueKey);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
    final closedLastRef = TerminalConnectionManager.releaseConnection(
      widget.id,
      expectedFfi: _ffi,
    );
    if (closedLastRef) {
      _ffi.dialogManager.dismissAll();
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();

    _keyboardDebounce?.cancel();
    _keyboardDebounce = Timer(const Duration(milliseconds: 20), () {
      if (!mounted) return;
      final bottomInset = MediaQuery.of(context).viewInsets.bottom;
      if ((bottomInset - _sysKeyboardHeight).abs() > 0.5) {
        setState(() {
          _sysKeyboardHeight = bottomInset;
        });
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _updateKeyboardHeight();
        }
      });
    });
  }

  void _updateKeyboardHeight() {
    final keyContext = _keyboardKey.currentContext;
    if (keyContext == null) {
      if (_keyboardHeight != 0 && mounted) {
        setState(() {
          _keyboardHeight = 0;
        });
      } else {
        _keyboardHeight = 0;
      }
      return;
    }
    final renderBox = keyContext.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize) return;
    final nextHeight = renderBox.size.height;
    if ((nextHeight - _keyboardHeight).abs() > 0.5 && mounted) {
      setState(() {
        _keyboardHeight = nextHeight;
      });
    } else {
      _keyboardHeight = nextHeight;
    }
  }

  EdgeInsets _calculatePadding(double heightPx) {
    if (_cellHeight == null || _cellHeight! <= 0) {
      return EdgeInsets.only(
        left: 5.0,
        right: 5.0,
        top: 2.0,
        bottom: max(2.0, _sysKeyboardHeight + _keyboardHeight),
      );
    }
    final realHeight = heightPx - _sysKeyboardHeight - _keyboardHeight;
    final rows = max(0, (realHeight / _cellHeight!).floor());
    final extraSpace = realHeight - rows * _cellHeight!;
    final topBottom = max(0.0, extraSpace / 2.0);
    return EdgeInsets.only(
      left: 5.0,
      right: 5.0,
      top: topBottom,
      bottom: max(0.0, topBottom + _sysKeyboardHeight + _keyboardHeight),
    );
  }

  /// Pastes clipboard text through TerminalModel so keyboard-only modifiers and
  /// mobile Enter normalization never alter clipboard data.
  Future<void> _pasteClipboardText() async {
    if (isAndroid) return _pasteAndroidPrompt(fromClipboard: true);
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || !mounted) return;

    await _terminalModel.pasteText(text);
    if (mounted) {
      _terminalModel.terminalController.clearSelection();
    }
  }

  Future<void> _pasteAndroidPrompt({bool fromClipboard = false}) async {
    if (_editingPrompt || _ffi.closed || !_terminalModel.terminalOpened) return;
    final session = sessionId;
    final generation = _terminalModel.openGeneration;
    bool current() => mounted && !_ffi.closed && session == sessionId &&
        _terminalModel.terminalOpened &&
        _terminalModel.openGeneration == generation;
    _editingPrompt = true;
    try {
      String? text = '';
      if (fromClipboard) {
        text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
        if (!current() || text == null || text.isEmpty) return;
      }
      if (!fromClipboard || needsTerminalPreview(text)) {
        final bracketed = _terminalModel.terminal.bracketedPasteMode;
        text = await showTerminalPrompt(context,
            initial: text, bracketed: bracketed);
        if (text == null || !current()) return;
        if (bracketed && !_terminalModel.terminal.bracketedPasteMode &&
            needsTerminalPreview(text)) {
          showToast('终端粘贴模式已改变，请重新确认');
          return;
        }
      }
      if (!current()) return;
      await _terminalModel.pasteText(text);
      if (current()) _terminalModel.terminalController.clearSelection();
    } on PlatformException {
      if (mounted) showToast('无法读取剪贴板');
    } finally {
      _editingPrompt = false;
    }
  }

  KeyEventResult _handleTerminalKeyEvent(FocusNode _, KeyEvent event) {
    final hardwareKeyboard = HardwareKeyboard.instance;
    final shouldPaste = shouldHandleTerminalPasteShortcut(
      platform: defaultTargetPlatform,
      logicalKey: event.logicalKey,
      isKeyDown: event is KeyDownEvent,
      isKeyRepeat: event is KeyRepeatEvent,
      controlPressed: hardwareKeyboard.isControlPressed,
      metaPressed: hardwareKeyboard.isMetaPressed,
      altPressed: hardwareKeyboard.isAltPressed,
      shiftPressed: hardwareKeyboard.isShiftPressed,
      modifierLockActive: isAndroid || _ctrlLocked || _altLocked,
    );
    if (!shouldPaste) return KeyEventResult.ignored;

    if (isAndroid && event is KeyRepeatEvent) return KeyEventResult.handled;
    unawaited(_pasteClipboardText());
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_requestCloseSession());
        }
      },
      child: buildBody(),
    );
  }

  Widget _buildTerminalCanvas() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final heightPx = constraints.maxHeight;
        return _buildTerminalViewForPlatform(
          reportMouseInput: isWebDesktop || isAndroid,
          reportTouchInput: isIOS,
          terminal: _terminalModel.terminal,
          controller: _terminalModel.terminalController,
          textStyle: _getTerminalStyle(),
          // The following comment is from xterm.dart source code:
          // Workaround to detect delete key for platforms and IMEs that do not
          // emit a hardware delete event. Preferred on mobile platforms. [false] by
          // default.
          //
          // Android works fine without this workaround.
          deleteDetection: isIOS,
          shortcuts: platformTerminalShortcuts(),
          onKeyEvent: terminalCopyHandler(
            _terminalModel.terminal,
            _terminalModel.terminalController,
            fallback: _handleTerminalKeyEvent,
          ),
          padding: _calculatePadding(heightPx),
          onSecondaryTapDown: (details, offset) async {
            final selection = _terminalModel.terminalController.selection;
            if (selection != null) {
              final text = _terminalModel.terminal.buffer.getText(selection);
              _terminalModel.terminalController.clearSelection();
              await Clipboard.setData(ClipboardData(text: text));
              if (!mounted) return;
            } else {
              await _pasteClipboardText();
              if (!mounted) return;
            }
          },
        );
      },
    );
  }

  Widget _buildStatusOverlays() {
    if (_terminalError != null) {
      return Positioned(
        left: 0,
        right: 0,
        top: 0,
        bottom: _keyboardHeight + _sysKeyboardHeight,
        child: ColoredBox(
          color: DeskLinkTheme.darkCanvas.withOpacity(0.92),
          child: Theme(
            data: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(DeskLinkSpacing.xl),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: DeskLinkErrorCard(
                    title: '远程终端连接异常',
                    description: _terminalError,
                    action: Wrap(
                      spacing: DeskLinkSpacing.sm,
                      runSpacing: DeskLinkSpacing.sm,
                      children: [
                        DeskLinkButton(
                          label: translate('Retry'),
                          variant: DeskLinkButtonVariant.primary,
                          height: 34,
                          onPressed: _retryTerminalOpen,
                        ),
                        DeskLinkButton(
                          label: translate('Close'),
                          variant: DeskLinkButtonVariant.secondary,
                          height: 34,
                          onPressed: _cancelConnecting,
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

    if (!_terminalModel.terminalOpened) {
      return Positioned(
        left: 0,
        right: 0,
        top: 0,
        bottom: _keyboardHeight + _sysKeyboardHeight,
        child: ColoredBox(
          color: DeskLinkTheme.darkCanvas.withOpacity(0.86),
          child: Theme(
            data: DeskLinkTheme.applyThemeDefaults(ThemeData.dark()),
            child: DeskLinkConnectingOverlayCard(
              statusListenable: _connectingStatusNotifier,
              deviceName: _resolveDeviceTitle(),
              showCancel: true,
              cancelLabel: translate('Cancel'),
              onCancel: _cancelConnecting,
              showSteps: true,
            ),
          ),
        ),
      );
    }

    return const SizedBox.shrink();
  }

  Widget _buildAndroidTopBar() {
    final isConnected = _terminalModel.terminalOpened;
    final hasError = _terminalError != null;
    final statusColor = hasError
        ? DeskLinkTheme.dangerColor
        : (isConnected
            ? DeskLinkTheme.onlineColor
            : DeskLinkTheme.warningColor);
    final statusText = hasError ? '连接异常' : (isConnected ? '已连接' : '连接中');

    return Container(
      decoration: const BoxDecoration(
        color: DeskLinkTheme.darkCard,
        border: Border(
          bottom: BorderSide(color: DeskLinkTheme.darkBorder, width: 1.0),
        ),
      ),
      child: SafeArea(
        top: true,
        bottom: false,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 46),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DeskLinkSpacing.md,
              vertical: 6,
            ),
            child: Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: DeskLinkTheme.darkElevated,
                    borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
                    border: Border.all(
                      color: DeskLinkTheme.darkBorder,
                      width: 1.0,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.terminal_rounded,
                    size: 15,
                    color: DeskLinkTheme.darkAccent,
                  ),
                ),
                const SizedBox(width: DeskLinkSpacing.sm),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _resolveDeviceTitle(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DeskLinkTheme.tabular(
                          const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            height: 1.2,
                            color: DeskLinkTheme.darkTextPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 1),
                      Row(
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: statusColor,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              statusText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                                height: 1.1,
                                color: statusColor,
                                fontFamilyFallback:
                                    DeskLinkTheme.fontFamilyFallback,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: DeskLinkSpacing.sm),
                _buildTopBarIconButton(
                  tooltip: translate('Show terminal extra keys'),
                  icon: Icons.keyboard_command_key_rounded,
                  active: _showTerminalExtraKeys,
                  onTap: _toggleExtraKeys,
                ),
                const SizedBox(width: 6),
                _buildTopBarIconButton(
                  tooltip: translate('Close'),
                  icon: Icons.close_rounded,
                  destructive: true,
                  onTap: () => unawaited(_requestCloseSession()),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBarIconButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
    bool active = false,
    bool destructive = false,
  }) {
    final bgColor = active
        ? DeskLinkTheme.darkAccent.withOpacity(0.18)
        : (destructive
            ? DeskLinkTheme.dangerColor.withOpacity(0.14)
            : DeskLinkTheme.darkElevated);
    final borderColor = active
        ? DeskLinkTheme.darkAccent.withOpacity(0.55)
        : (destructive
            ? DeskLinkTheme.dangerColor.withOpacity(0.35)
            : DeskLinkTheme.darkBorder);
    final fgColor = active
        ? DeskLinkTheme.darkAccent
        : (destructive
            ? DeskLinkTheme.dangerColor
            : DeskLinkTheme.darkTextPrimary);

    return Tooltip(
      message: tooltip,
      child: Material(
        color: bgColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
          side: BorderSide(color: borderColor, width: 1.0),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(icon, size: 17, color: fgColor),
          ),
        ),
      ),
    );
  }

  Widget buildBody() {
    final Widget bodyContent;
    if (isAndroid) {
      bodyContent = Column(
        children: [
          _buildAndroidTopBar(),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: SafeArea(
                    top: false,
                    bottom: _keyboardHeight <= 0 && _sysKeyboardHeight <= 0,
                    child: _buildTerminalCanvas(),
                  ),
                ),
                _buildStatusOverlays(),
                _buildFloatingKeyboard(),
              ],
            ),
          ),
        ],
      );
    } else {
      bodyContent = Stack(
        children: [
          Positioned.fill(
            child: SafeArea(
              top: true,
              bottom: _keyboardHeight <= 0 && _sysKeyboardHeight <= 0,
              child: _buildTerminalCanvas(),
            ),
          ),
          _buildStatusOverlays(),
          if (_showTerminalExtraKeys)
            _buildFloatingKeyboard()
          else if (!isWebDesktop)
            _buildCompactTopActionBar(),
          // iOS-style circular close button in top-right corner
          if (isIOS && _showTerminalExtraKeys) _buildCloseButton(),
        ],
      );
    }

    final scaffold = AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        resizeToAvoidBottomInset:
            false, // Disable automatic layout adjustment; manually control UI updates to prevent flickering when the keyboard shows/hides
        backgroundColor: DeskLinkTheme.darkCanvas,
        body: bodyContent,
      ),
    );

    // Add iOS edge swipe gesture to exit (similar to Android back button)
    if (isIOS) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final screenWidth = constraints.maxWidth;
          // Base thresholds on screen width but clamp to reasonable logical pixel ranges
          // Edge detection region: ~10% of width, clamped between 20 and 80 logical pixels
          final edgeThreshold = (screenWidth * 0.1).clamp(20.0, 80.0);
          // Required horizontal movement: ~25% of width, clamped between 80 and 300 logical pixels
          final swipeThreshold = (screenWidth * 0.25).clamp(80.0, 300.0);

          return RawGestureDetector(
            behavior: HitTestBehavior.translucent,
            gestures: <Type, GestureRecognizerFactory>{
              HorizontalDragGestureRecognizer: GestureRecognizerFactoryWithHandlers<HorizontalDragGestureRecognizer>(
                () => HorizontalDragGestureRecognizer(
                  debugOwner: this,
                  // Only respond to touch input, exclude mouse/trackpad
                  supportedDevices: kTouchBasedDeviceKinds,
                ),
                (HorizontalDragGestureRecognizer instance) {
                  instance
                    // Capture initial touch-down position (before touch slop)
                    ..onDown = (details) {
                      _swipeStartX = details.localPosition.dx;
                      _swipeCurrentX = details.localPosition.dx;
                    }
                    ..onUpdate = (details) {
                      _swipeCurrentX = details.localPosition.dx;
                    }
                    ..onEnd = (details) {
                      // Check if swipe started from left edge and moved right
                      if (_swipeStartX < edgeThreshold && (_swipeCurrentX - _swipeStartX) > swipeThreshold) {
                        clientClose(sessionId, _ffi);
                      }
                      _swipeStartX = 0;
                      _swipeCurrentX = 0;
                    }
                    ..onCancel = () {
                      _swipeStartX = 0;
                      _swipeCurrentX = 0;
                    };
                },
              ),
            },
            child: scaffold,
          );
        },
      );
    }

    return scaffold;
  }

  void _toggleSoftKeyboard() {
    unawaited(DeskLinkHaptics.selection());
    if (_sysKeyboardHeight > 0) {
      SystemChannels.textInput.invokeMethod('TextInput.hide');
    } else {
      unawaited(_ffi.invokeMethod("enable_soft_keyboard", true));
      SystemChannels.textInput.invokeMethod('TextInput.show');
    }
  }

  Widget _buildCompactTopActionBar() {
    return Positioned(
      top: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        minimum: const EdgeInsets.only(top: 12, right: 12),
        child: Container(
          decoration: BoxDecoration(
            color: DeskLinkTheme.darkCard,
            borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
            border: Border.all(color: DeskLinkTheme.darkBorder, width: 1.0),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: translate('Keyboard'),
                icon: const Icon(
                  Icons.keyboard_alt_outlined,
                  color: DeskLinkTheme.darkTextPrimary,
                  size: 20,
                ),
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                padding: EdgeInsets.zero,
                onPressed: _toggleSoftKeyboard,
              ),
              IconButton(
                tooltip: translate('Paste'),
                icon: const Icon(
                  Icons.content_paste_rounded,
                  color: DeskLinkTheme.darkTextPrimary,
                  size: 20,
                ),
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                padding: EdgeInsets.zero,
                onPressed: () {
                  unawaited(DeskLinkHaptics.selection());
                  unawaited(_pasteClipboardText());
                },
              ),
              IconButton(
                tooltip: translate('Close'),
                icon: const Icon(
                  Icons.close_rounded,
                  color: DeskLinkTheme.darkTextPrimary,
                  size: 20,
                ),
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                padding: EdgeInsets.zero,
                onPressed: () {
                  unawaited(DeskLinkHaptics.selection());
                  unawaited(_requestCloseSession());
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCloseButton() {
    return Positioned(
      top: 0,
      right: 0,
      child: SafeArea(
        minimum: const EdgeInsets.only(
          top: 16, // iOS standard margin
          right: 16, // iOS standard margin
        ),
        child: Semantics(
          button: true,
          label: translate('Close'),
          child: Container(
            width: 44, // iOS standard tap target size
            height: 44,
            decoration: BoxDecoration(
              color: DeskLinkTheme.darkCard,
              shape: BoxShape.circle,
              border: Border.all(color: DeskLinkTheme.darkBorder, width: 1.0),
            ),
            child: Material(
              color: Colors.transparent,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () {
                  unawaited(DeskLinkHaptics.selection());
                  unawaited(_requestCloseSession());
                },
                child: Tooltip(
                  message: translate('Close'),
                  child: const Icon(
                    Icons.chevron_left, // iOS-style back arrow
                    color: DeskLinkTheme.darkTextPrimary,
                    size: 28,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingKeyboard() {
    final keyRows = Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (isAndroid) _buildCompactAndroidBar(),
        if (_showTerminalExtraKeys) ...[
          if (isAndroid) const SizedBox(height: 4),
          LayoutBuilder(
            builder: (context, constraints) {
              return FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.center,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Row 1 follows the latest reviewed PR layout.
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children:
                          _buildKeyboardKeyButtons(terminalKeyboardRow1Keys),
                    ),
                    const SizedBox(height: 2),
                    // Row 2 ends with the full-width Row3 collapse/expand toggle.
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        ..._buildKeyboardKeyButtons(terminalKeyboardRow2Keys),
                        const SizedBox(width: terminalKeyboardKeySpacing),
                        _buildCollapseButton(),
                      ],
                    ),
                    // Row 3 restores paging keys and trailing alignment placeholders.
                    if (_row3Expanded) ...[
                      const SizedBox(height: 2),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          ..._buildKeyboardKeyButtons(terminalKeyboardRow3Keys),
                          if (isAndroid) ...[
                            const SizedBox(width: terminalKeyboardKeySpacing),
                            ..._buildKeyboardKeyButtons(const ['`', '&']),
                          ] else
                            for (var i = 0;
                                i < terminalKeyboardRow3TrailingPlaceholderCount;
                                i++) ...[
                            const SizedBox(width: terminalKeyboardKeySpacing),
                            const SizedBox(width: terminalKeyboardKeyWidth),
                          ],
                        ],
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ],
      ],
    );

    return AnimatedPositioned(
      duration: DeskLinkMotion.effectiveDuration(
        context,
        DeskLinkMotion.standard,
      ),
      curve: DeskLinkMotion.easeOut,
      left: 0,
      right: 0,
      bottom: _sysKeyboardHeight,
      child: Container(
        key: _keyboardKey,
        decoration: const BoxDecoration(
          color: DeskLinkTheme.darkCard,
          border: Border(
            top: BorderSide(color: DeskLinkTheme.darkBorder, width: 1.0),
          ),
        ),
        padding: EdgeInsets.symmetric(
          horizontal: 6,
          vertical: _showTerminalExtraKeys ? 4 : 6,
        ),
        child: SafeArea(
          top: false,
          bottom: _sysKeyboardHeight <= 0,
          child: keyRows,
        ),
      ),
    );
  }

  Widget _buildCompactAndroidBar() {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _buildPersistentBarChip(
                  icon: _showTerminalExtraKeys
                      ? Icons.keyboard_hide_outlined
                      : Icons.keyboard_command_key_rounded,
                  label: '扩展键',
                  active: _showTerminalExtraKeys,
                  onTap: _toggleExtraKeys,
                ),
                const SizedBox(width: 8),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildPersistentBarChip(
                      icon: Icons.keyboard_alt_outlined,
                      label: translate('Keyboard'),
                      onTap: () {
                        unawaited(DeskLinkHaptics.selection());
                        unawaited(
                            _ffi.invokeMethod("enable_soft_keyboard", true));
                        SystemChannels.textInput.invokeMethod('TextInput.show');
                      },
                    ),
                    const SizedBox(width: 6),
                    _buildPersistentBarChip(
                      icon: Icons.content_paste_rounded,
                      label: translate('Paste'),
                      onTap: () {
                        unawaited(DeskLinkHaptics.selection());
                        unawaited(_pasteClipboardText());
                      },
                    ),
                    const SizedBox(width: 6),
                    _buildPersistentBarChip(
                      icon: Icons.edit_note_rounded,
                      label: 'Prompt',
                      onTap: () => unawaited(_pasteAndroidPrompt()),
                    ),
                    const SizedBox(width: 6),
                    _buildPersistentBarChip(
                      icon: Icons.keyboard_return_rounded,
                      label: 'Shift+Enter',
                      onTap: () {
                        if (_terminalModel.terminalOpened && !_ffi.closed) {
                          unawaited(_terminalModel.sendVirtualKey('\x1b[13;2u'));
                        }
                      },
                    ),
                    const SizedBox(width: 6),
                    _buildPersistentBarChip(
                      icon: Icons.close_rounded,
                      label: translate('Close'),
                      destructive: true,
                      onTap: () {
                        unawaited(DeskLinkHaptics.selection());
                        unawaited(_requestCloseSession());
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildPersistentBarChip({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool active = false,
    bool destructive = false,
  }) {
    final bgColor = active
        ? DeskLinkTheme.darkAccent.withOpacity(0.18)
        : (destructive
            ? DeskLinkTheme.dangerColor.withOpacity(0.14)
            : DeskLinkTheme.darkElevated);
    final borderColor = active
        ? DeskLinkTheme.darkAccent.withOpacity(0.50)
        : (destructive
            ? DeskLinkTheme.dangerColor.withOpacity(0.32)
            : DeskLinkTheme.darkBorder);
    final fgColor = active
        ? DeskLinkTheme.darkAccent
        : (destructive
            ? DeskLinkTheme.dangerColor
            : DeskLinkTheme.darkTextPrimary);

    return Material(
      color: bgColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
        side: BorderSide(color: borderColor, width: 1.0),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: fgColor),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: fgColor,
                  fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Ctrl toggle button with highlighted locked state
  Widget _buildCtrlKeyButton() {
    return _buildModifierToggleButton(
      text: 'Ctrl',
      semanticsLabel: 'Ctrl',
      isLocked: _ctrlLocked,
      onPressed: () {
        unawaited(DeskLinkHaptics.light());
        setState(() => _ctrlLocked = !_ctrlLocked);
      },
    );
  }

  // Alt toggle button with highlighted locked state
  Widget _buildAltKeyButton() {
    return _buildModifierToggleButton(
      text: 'Alt',
      semanticsLabel: 'Alt',
      isLocked: _altLocked,
      onPressed: () {
        unawaited(DeskLinkHaptics.light());
        setState(() => _altLocked = !_altLocked);
      },
    );
  }

  // Collapse/expand toggle button for Row3
  void _toggleRow3Expanded() {
    unawaited(DeskLinkHaptics.selection());
    final willExpand = !_row3Expanded;
    final shouldClearModifiers = shouldClearTerminalModifiersWhenRow3Collapses(
      wasExpanded: _row3Expanded,
      willExpand: willExpand,
      ctrlLocked: _ctrlLocked,
      altLocked: _altLocked,
    );
    setState(() {
      _row3Expanded = willExpand;
      if (shouldClearModifiers) {
        _ctrlLocked = false;
        _altLocked = false;
      }
    });
    mainSetLocalBoolOption(kOptionShowTerminalCtrlKeys, willExpand);

    // The floating keyboard height changes after Row3 is inserted/removed.
    // Re-measure on the next frame so terminal padding uses the new height.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _updateKeyboardHeight();
    });
  }

  Widget _buildCollapseButton() {
    return Semantics(
      label: translate('Show terminal extra keys'),
      toggled: _row3Expanded,
      child: ElevatedButton(
        onPressed: _toggleRow3Expanded,
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(terminalKeyboardKeyWidth, 32),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          elevation: 0,
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          backgroundColor: DeskLinkTheme.darkElevated,
          foregroundColor: DeskLinkTheme.darkTextSecondary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
            side: const BorderSide(color: DeskLinkTheme.darkBorder, width: 1.0),
          ),
        ),
        child: Text(_row3Expanded ? '∧' : '∨'),
      ),
    );
  }

  /// Builds a fixed-width key sequence with the reviewed 2dp spacing.
  List<Widget> _buildKeyboardKeyButtons(List<String> labels) {
    return [
      for (var i = 0; i < labels.length; i++) ...[
        _buildKeyButton(labels[i]),
        if (i < labels.length - 1)
          const SizedBox(width: terminalKeyboardKeySpacing),
      ],
    ];
  }

  /// Build a modifier toggle button (Ctrl/Alt) with one-shot behavior.
  /// When [isLocked] is true, the button highlights in blue and the next
  /// single-character input is mapped to its modified equivalent.
  Widget _buildModifierToggleButton({
    required String text,
    required String semanticsLabel,
    required bool isLocked,
    required VoidCallback onPressed,
  }) {
    return Semantics(
      // Ctrl and Alt are technical key names and intentionally stay unchanged.
      label: semanticsLabel,
      toggled: isLocked,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(terminalKeyboardKeyWidth, 32),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          elevation: 0,
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          backgroundColor:
              isLocked ? DeskLinkTheme.darkAccent : DeskLinkTheme.darkElevated,
          foregroundColor:
              isLocked ? Colors.white : DeskLinkTheme.darkTextPrimary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
            side: BorderSide(
              color: isLocked
                  ? DeskLinkTheme.darkAccent
                  : DeskLinkTheme.darkBorder,
              width: 1.0,
            ),
          ),
        ),
        child: Text(text),
      ),
    );
  }

  Widget _buildKeyButton(String label) {
    if (label == 'Ctrl') return _buildCtrlKeyButton();
    if (label == 'Alt') return _buildAltKeyButton();

    return ElevatedButton(
      onPressed: () {
        unawaited(DeskLinkHaptics.light());
        _sendKeyToTerminal(label);
      },
      style: ElevatedButton.styleFrom(
        minimumSize: const Size(terminalKeyboardKeyWidth, 32),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        elevation: 0,
        textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
        backgroundColor: DeskLinkTheme.darkElevated,
        foregroundColor: DeskLinkTheme.darkTextPrimary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
          side: const BorderSide(color: DeskLinkTheme.darkBorder, width: 1.0),
        ),
      ),
      child: Text(label),
    );
  }

  void _sendKeyToTerminal(String key) {
    String send;

    switch (key) {
      case 'Esc':
        send = '\x1B';
        break;
      case 'Tab':
        send = '\t';
        break;
      case 'Ctrl+C':
        send = '\x03';
        break;

      case '↑':
        send = '\x1B[A';
        break;
      case '↓':
        send = '\x1B[B';
        break;
      case '→':
        send = '\x1B[C';
        break;
      case '←':
        send = '\x1B[D';
        break;

      case 'Home':
        send = '\x1B[H';
        break;
      case 'End':
        send = '\x1B[F';
        break;
      case 'PgUp':
        send = '\x1B[5~';
        break;
      case 'PgDn':
        send = '\x1B[6~';
        break;

      default:
        send = key;
        break;
    }

    _terminalModel.sendVirtualKey(send);
  }

  // https://github.com/TerminalStudio/xterm.dart/issues/42#issuecomment-877495472
  // https://github.com/TerminalStudio/xterm.dart/issues/198#issuecomment-2526548458
  TerminalStyle _getTerminalStyle() {
    return isWeb
        ? TerminalStyle(
            fontFamily: _robotoMonoFontFamily,
            fontSize: 14,
          )
        : const TerminalStyle();
  }

  @override
  bool get wantKeepAlive => true;
}
