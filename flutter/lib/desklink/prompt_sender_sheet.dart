import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' show isTest;
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/models/platform_model.dart' show bind;
import 'package:uuid/uuid.dart';

/// How [PromptSenderSheet] / [executePromptSend] delivers text to the remote host.
enum PromptSendMode {
  /// Writes to remote clipboard, waits [pasteDelay], and sends `Ctrl+V` / `Cmd+V`.
  standardPaste,

  /// Writes to remote clipboard, waits [pasteDelay], and sends `Ctrl+Shift+V`.
  terminalPaste,

  /// Types text directly via `sessionInputString` without touching clipboard or waiting.
  directType,
}

class PromptClipboardSyncException implements Exception {
  final String message;

  const PromptClipboardSyncException(this.message);

  @override
  String toString() => message;
}

/// Normalizes line endings for remote Windows pasting without altering user text.
///
/// Preserves Chinese characters, quotes (ASCII and CJK), backticks, leading
/// spaces/tabs, internal blank lines (`\n\n`), and trailing whitespace/newlines
/// verbatim — never trims or appends an automatic trailing newline.
String normalizePromptText(String raw) => raw.replaceAll('\r\n', '\n');

/// Default wait between triggering Android->Windows clipboard sync and `Ctrl+V`.
///
/// Upstream `src/client.rs` polls Android `CLIPBOARDS_CLIENT` every 333ms
/// (`CLIPBOARD_INTERVAL`), so 420ms guarantees at least one poll cycle plus
/// socket transit before Windows receives `Ctrl+V`.
const Duration kDefaultPromptPasteDelay = Duration(milliseconds: 420);

/// Writes [normalizedText] to Android clipboard and forces immediate sync
/// bypassing duplicate suppression, falling back to `Clipboard.setData` on
/// non-Android platforms or tests. Returns whether clipboard sync succeeded.
Future<bool> writeAndForceSyncPromptClipboard(
  String normalizedText, {
  Future<void> Function()? fallbackSyncClipboard,
}) async {
  return forceSyncDeskLinkClipboard(
    text: normalizedText,
    fallbackSyncClipboard: fallbackSyncClipboard,
  );
}

Duration resolvePromptEnterDelay(String normalizedText, Duration? override) {
  if (override != null) {
    return override;
  }
  final ms = (150 + (normalizedText.length ~/ 300) * 25).clamp(150, 300);
  return Duration(milliseconds: ms);
}

/// Executes prompt delivery to the remote host using encrypted clipboard sync
/// or direct keystroke string injection ([PromptSendMode.directType]).
///
/// Never logs prompt text. When [pasteToCursor] is true:
/// - For [PromptSendMode.directType], injects [normalized] directly via
///   [directTypeText] / `bind.sessionInputString` without touching the remote
///   clipboard or awaiting [pasteDelay].
/// - For [PromptSendMode.standardPaste] and [PromptSendMode.terminalPaste],
///   writes & syncs the normalized text to the remote clipboard, awaits
///   [pasteDelay], sends `Ctrl+V` / `Cmd+V` (or `Ctrl+Shift+V` for terminal),
///   and sends `VK_RETURN` ONLY when [appendEnter] is explicitly `true`.
/// Throws [PromptClipboardSyncException] and aborts paste/Enter if clipboard
/// permission is disabled or sync fails in clipboard modes.
Future<String> executePromptSend({
  required String rawText,
  required bool pasteToCursor,
  required bool appendEnter,
  PromptSendMode sendMode = PromptSendMode.standardPaste,
  FutureOr<dynamic> Function(String normalizedText)? writeAndSyncClipboard,
  FutureOr<void> Function(String text)? directTypeText,
  UuidValue? sessionId,
  required SessionKeyDispatcher dispatchKey,
  CodingModifierController? modifierController,
  VoidCallback? clearUpstreamModifiers,
  bool clipboardAllowed = true,
  bool isPeerMacOS = false,
  Duration pasteDelay = kDefaultPromptPasteDelay,
  Duration? enterDelay,
}) async {
  final normalized = normalizePromptText(rawText);

  if (sendMode == PromptSendMode.directType && pasteToCursor) {
    modifierController?.clearAll();
    clearUpstreamModifiers?.call();

    if (directTypeText != null) {
      await directTypeText(normalized);
    } else if (sessionId != null &&
        !(isTest ||
            (!kIsWeb && Platform.environment['FLUTTER_TEST'] == 'true'))) {
      await bind.sessionInputString(sessionId: sessionId, value: normalized);
    }

    if (appendEnter) {
      final effectiveEnterDelay =
          resolvePromptEnterDelay(normalized, enterDelay);
      if (effectiveEnterDelay > Duration.zero) {
        await Future<void>.delayed(effectiveEnterDelay);
      }
      sendWrappedKeyCombo(dispatchKey, 'VK_RETURN');
    }
    return normalized;
  }

  if (!clipboardAllowed) {
    throw const PromptClipboardSyncException('剪贴板未开启或权限受限，无法发送文本');
  }
  bool synced = true;
  if (writeAndSyncClipboard != null) {
    final result = await writeAndSyncClipboard(normalized);
    if (result is bool && !result) {
      synced = false;
    }
  } else {
    synced = await writeAndForceSyncPromptClipboard(normalized);
  }
  if (!synced) {
    throw const PromptClipboardSyncException('剪贴板同步失败，已取消粘贴');
  }
  if (!pasteToCursor) {
    return normalized;
  }

  modifierController?.clearAll();
  clearUpstreamModifiers?.call();

  if (pasteDelay > Duration.zero) {
    await Future<void>.delayed(pasteDelay);
  }
  if (sendMode == PromptSendMode.terminalPaste) {
    sendWrappedKeyCombo(
      dispatchKey,
      'VK_V',
      ctrl: true,
      shift: true,
    );
  } else {
    sendWrappedKeyCombo(
      dispatchKey,
      'VK_V',
      ctrl: !isPeerMacOS,
      command: isPeerMacOS,
    );
  }

  if (appendEnter) {
    final effectiveEnterDelay = resolvePromptEnterDelay(normalized, enterDelay);
    if (effectiveEnterDelay > Duration.zero) {
      await Future<void>.delayed(effectiveEnterDelay);
    }
    sendWrappedKeyCombo(dispatchKey, 'VK_RETURN');
  }
  return normalized;
}

/// Shows the DeskLink local multiline Chinese prompt composer as a modal sheet.
Future<void> showPromptSenderSheet({
  required BuildContext context,
  required FutureOr<dynamic> Function(String normalizedText)
      writeAndSyncClipboard,
  FutureOr<void> Function(String text)? directTypeText,
  UuidValue? sessionId,
  PromptSendMode initialSendMode = PromptSendMode.standardPaste,
  required SessionKeyDispatcher dispatchKey,
  CodingModifierController? modifierController,
  VoidCallback? clearUpstreamModifiers,
  bool clipboardAllowed = true,
  bool isPeerMacOS = false,
  ValueChanged<String>? onFeedback,
  String? lastSentPrompt,
  ValueChanged<String>? onPromptSent,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    enableDrag: false,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => PromptSenderSheet(
      writeAndSyncClipboard: writeAndSyncClipboard,
      directTypeText: directTypeText,
      sessionId: sessionId,
      initialSendMode: initialSendMode,
      dispatchKey: dispatchKey,
      modifierController: modifierController,
      clearUpstreamModifiers: clearUpstreamModifiers,
      clipboardAllowed: clipboardAllowed,
      isPeerMacOS: isPeerMacOS,
      onFeedback: onFeedback,
      lastSentPrompt: lastSentPrompt,
      onPromptSent: onPromptSent,
    ),
  );
}

/// Local multiline Chinese IME prompt composer optimized for landscape mobile.
class PromptSenderSheet extends StatefulWidget {
  final FutureOr<dynamic> Function(String normalizedText) writeAndSyncClipboard;
  final FutureOr<void> Function(String text)? directTypeText;
  final UuidValue? sessionId;
  final PromptSendMode initialSendMode;
  final SessionKeyDispatcher dispatchKey;
  final CodingModifierController? modifierController;
  final VoidCallback? clearUpstreamModifiers;
  final bool clipboardAllowed;
  final bool isPeerMacOS;
  final ValueChanged<String>? onFeedback;
  final String? lastSentPrompt;
  final ValueChanged<String>? onPromptSent;
  final Duration pasteDelay;
  final Duration? enterDelay;

  const PromptSenderSheet({
    super.key,
    required this.writeAndSyncClipboard,
    this.directTypeText,
    this.sessionId,
    this.initialSendMode = PromptSendMode.standardPaste,
    required this.dispatchKey,
    this.modifierController,
    this.clearUpstreamModifiers,
    this.clipboardAllowed = true,
    this.isPeerMacOS = false,
    this.onFeedback,
    this.lastSentPrompt,
    this.onPromptSent,
    this.pasteDelay = kDefaultPromptPasteDelay,
    this.enterDelay,
  });

  @override
  State<PromptSenderSheet> createState() => _PromptSenderSheetState();
}

class _PromptSenderSheetState extends State<PromptSenderSheet> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _inputFocusNode = FocusNode();

  // Safety default: NEVER auto-submit terminal/CLI commands unless user opts in.
  bool _appendEnter = false;
  late PromptSendMode _sendMode = widget.initialSendMode;
  bool _isSending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _inputFocusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _inputFocusNode.dispose();
    super.dispose();
  }

  Future<void> _submit({required bool pasteToCursor}) async {
    if (_isSending) return;
    final raw = _controller.text;
    if (raw.isEmpty) {
      widget.onFeedback?.call('请先输入要发送的文本');
      return;
    }

    setState(() => _isSending = true);
    try {
      final normalized = await executePromptSend(
        rawText: raw,
        pasteToCursor: pasteToCursor,
        appendEnter: _appendEnter,
        sendMode: _sendMode,
        writeAndSyncClipboard: widget.writeAndSyncClipboard,
        directTypeText: widget.directTypeText,
        sessionId: widget.sessionId,
        dispatchKey: widget.dispatchKey,
        modifierController: widget.modifierController,
        clearUpstreamModifiers: widget.clearUpstreamModifiers,
        clipboardAllowed: widget.clipboardAllowed,
        isPeerMacOS: widget.isPeerMacOS,
        pasteDelay: widget.pasteDelay,
        enterDelay: widget.enterDelay,
      );
      widget.onPromptSent?.call(normalized);
      if (!mounted) return;
      Navigator.of(context).pop();
      final String feedback;
      if (!pasteToCursor) {
        feedback = '已写入电脑剪贴板';
      } else if (_sendMode == PromptSendMode.directType) {
        feedback = _appendEnter ? '已直接输入并发送回车' : '已直接输入到远端光标处';
      } else if (_sendMode == PromptSendMode.terminalPaste) {
        feedback = _appendEnter ? '已终端粘贴并发送回车' : '已终端粘贴到远端光标处';
      } else {
        feedback = _appendEnter ? '已粘贴并发送回车' : '已粘贴到远端光标处';
      }
      widget.onFeedback?.call(feedback);
    } on PromptClipboardSyncException catch (e) {
      if (mounted) {
        setState(() => _isSending = false);
      }
      widget.onFeedback?.call(e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _isSending = false);
      }
      widget.onFeedback?.call('发送失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final availableHeight =
        math.max(0.0, media.size.height - media.viewInsets.bottom);
    final upper = math.max(120.0, media.size.height * 0.92);
    final lower = math.min(140.0, upper);
    final maxHeight =
        (availableHeight * 0.92).clamp(lower, upper).toDouble();
    final compactHeight = maxHeight < 260;

    const sheetRadius = BorderRadius.vertical(top: Radius.circular(16));
    final sheetSurface = DecoratedBox(
      decoration: const BoxDecoration(
        color: Color(0xFF14161B),
        borderRadius: sheetRadius,
        border: Border(
          top: BorderSide(color: Color(0x1AFFFFFF), width: 0.5),
        ),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(),
            if (!widget.clipboardAllowed &&
                _sendMode != PromptSendMode.directType) ...[
              const SizedBox(height: 6),
              _buildClipboardWarning(),
            ],
            const SizedBox(height: 8),
            TextField(
              controller: _controller,
              focusNode: _inputFocusNode,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              autocorrect: false,
              enableSuggestions: true,
              minLines: compactHeight ? 2 : 3,
              maxLines: compactHeight ? 4 : 7,
              style: const TextStyle(
                color: Color(0xFFEAECEF),
                fontSize: 13.5,
                height: 1.4,
              ),
              decoration: InputDecoration(
                hintText: '输入中文提示词、代码片段或多行命令（完整保留空行、缩进与中英文引号）…',
                hintStyle: const TextStyle(
                  color: Color(0xFF8A909E),
                  fontSize: 12.5,
                ),
                filled: true,
                fillColor: const Color(0xFF1B1D24),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(
                    color: Color(0x1AFFFFFF),
                    width: 0.5,
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(
                    color: Color(0x1AFFFFFF),
                    width: 0.5,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(
                    color: Color(0x52EAECEF),
                    width: 1.0,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            _buildSendModeSelector(),
            const SizedBox(height: 8),
            _buildAppendEnterSwitch(),
            const SizedBox(height: 10),
            _buildActionButtons(),
          ],
        ),
      ),
    );

    return PopScope(
      canPop: !_isSending,
      child: Padding(
        padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
        child: SafeArea(
          top: false,
          child: Container(
            constraints: BoxConstraints(
              maxHeight: maxHeight,
            ),
            decoration: BoxDecoration(
              borderRadius: sheetRadius,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.45),
                  blurRadius: 24,
                  offset: const Offset(0, -4),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: sheetRadius,
              child: sheetSurface,
            ),
          ),
        ),
      ),
    );
  }

  void _recallLastPrompt() {
    final last = widget.lastSentPrompt;
    if (last == null || last.isEmpty || _isSending) return;
    _controller.value = TextEditingValue(
      text: last,
      selection: TextSelection.collapsed(offset: last.length),
    );
    _inputFocusNode.requestFocus();
  }

  Widget _buildHeader() {
    final hasLastPrompt =
        widget.lastSentPrompt != null && widget.lastSentPrompt!.isNotEmpty;
    return Row(
      children: [
        const Icon(
          Icons.edit_note_outlined,
          color: Color(0xFFEAECEF),
          size: 19,
        ),
        const SizedBox(width: 6),
        const Expanded(
          child: Text(
            '本地中文 / 多行提示词输入',
            style: TextStyle(
              color: Color(0xFFEAECEF),
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (hasLastPrompt) ...[
          Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _isSending ? null : _recallLastPrompt,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minWidth: 44,
                  minHeight: 44,
                ),
                child: Center(
                  child: Container(
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1B1D24),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: const Color(0x26FFFFFF),
                        width: 0.5,
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.history_rounded,
                          size: 14,
                          color: Color(0xFFEAECEF),
                        ),
                        SizedBox(width: 4),
                        Text(
                          '重发上次',
                          style: TextStyle(
                            color: Color(0xFFEAECEF),
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 2),
        ],
        TextButton(
          onPressed: _isSending ? null : () => _controller.clear(),
          style: TextButton.styleFrom(
            foregroundColor: const Color(0xFFA8ADB8),
            minimumSize: const Size(44, 44),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          child: const Text('清空', style: TextStyle(fontSize: 12)),
        ),
        IconButton(
          onPressed: _isSending ? null : () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close, color: Color(0xFFA8ADB8), size: 19),
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          style: IconButton.styleFrom(
            minimumSize: const Size(44, 44),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          padding: EdgeInsets.zero,
          tooltip: '关闭',
        ),
      ],
    );
  }

  Widget _buildClipboardWarning() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF2B2111),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0x66D99B26), width: 0.75),
      ),
      child: const Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: Color(0xFFE5B44A), size: 16),
          SizedBox(width: 6),
          Expanded(
            child: Text(
              '当前会话未开启剪贴板权限或已禁用剪贴板，远端可能无法接收粘贴内容。',
              style: TextStyle(color: Color(0xFFF5E6C4), fontSize: 11.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSendModeSelector() {
    final standardLabel =
        widget.isPeerMacOS ? '普通粘贴 (Cmd+V)' : '普通粘贴 (Ctrl+V)';
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFF1B1D24),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: const Color(0x1AFFFFFF),
          width: 0.5,
        ),
      ),
      child: Row(
        children: [
          _buildModeChip(
            mode: PromptSendMode.standardPaste,
            label: standardLabel,
          ),
          const SizedBox(width: 4),
          _buildModeChip(
            mode: PromptSendMode.terminalPaste,
            label: '终端粘贴 (Ctrl+Shift+V)',
          ),
          const SizedBox(width: 4),
          _buildModeChip(
            mode: PromptSendMode.directType,
            label: '直接输入 (免剪贴板)',
          ),
        ],
      ),
    );
  }

  Widget _buildModeChip({
    required PromptSendMode mode,
    required String label,
  }) {
    final selected = _sendMode == mode;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _isSending ? null : () => setState(() => _sendMode = mode),
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? const Color(0xFF2563EB).withOpacity(0.85)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
            border: selected
                ? Border.all(color: const Color(0xFF93C5FD), width: 0.75)
                : null,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              style: TextStyle(
                color: selected ? Colors.white : const Color(0xFFA8ADB8),
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAppendEnterSwitch() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: const Color(0xFF1B1D24),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _appendEnter
              ? const Color(0x88D99B26)
              : const Color(0x1AFFFFFF),
          width: 0.5,
        ),
      ),
      child: Row(
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '发送后附加 Enter（自动执行）',
                  style: TextStyle(
                    color: Color(0xFFEAECEF),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  '默认不追加回车，粘贴至终端/Codex/Gemini CLI 后可先核对再手动执行',
                  style: TextStyle(
                    color: Color(0xFFA8ADB8),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: _appendEnter,
            onChanged: _isSending
                ? null
                : (v) => setState(() => _appendEnter = v),
            activeColor: const Color(0xFFD99B26),
            inactiveThumbColor: const Color(0xFFD2D6DE),
            inactiveTrackColor: const Color(0x24FFFFFF),
            trackOutlineColor:
                const WidgetStatePropertyAll<Color>(Colors.transparent),
          ),
        ],
      ),
    );
  }

  Widget _buildActionButtons() {
    final canClipboardWrite = !_isSending && widget.clipboardAllowed;
    final canPrimarySend = !_isSending &&
        (_sendMode == PromptSendMode.directType || widget.clipboardAllowed);
    final String primaryLabel;
    if (_isSending) {
      primaryLabel = '正在发送…';
    } else if (_sendMode == PromptSendMode.directType) {
      primaryLabel = '直接逐字输入到远端';
    } else if (_sendMode == PromptSendMode.terminalPaste) {
      primaryLabel = '发送到远端终端（Ctrl+Shift+V）';
    } else {
      primaryLabel = '发送到远端光标处（粘贴）';
    }

    return Row(
      children: [
        Flexible(
          child: OutlinedButton.icon(
            onPressed:
                canClipboardWrite ? () => _submit(pasteToCursor: false) : null,
            icon: const Icon(Icons.assignment_returned_outlined, size: 16),
            label: const Text(
              '仅写入电脑剪贴板',
              style: TextStyle(fontSize: 12.5),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            style: OutlinedButton.styleFrom(
              backgroundColor: const Color(0xFF1B1D24),
              foregroundColor: const Color(0xFFEAECEF),
              disabledForegroundColor: const Color(0xFF6B7280),
              side: const BorderSide(color: Color(0x26FFFFFF), width: 0.75),
              minimumSize: const Size(44, 44),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: ElevatedButton.icon(
            onPressed:
                canPrimarySend ? () => _submit(pasteToCursor: true) : null,
            icon: _isSending
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Color(0xFF111318),
                    ),
                  )
                : const Icon(Icons.send_rounded, size: 16),
            label: Text(
              primaryLabel,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              overflow: TextOverflow.ellipsis,
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFF2F4F7),
              foregroundColor: const Color(0xFF111318),
              disabledBackgroundColor: const Color(0xFF2B2E38),
              disabledForegroundColor: const Color(0xFF8A909E),
              elevation: 0,
              minimumSize: const Size(44, 44),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
