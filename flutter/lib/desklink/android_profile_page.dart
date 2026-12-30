import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' hide Dialog;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/pages/home_page.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/android_documents.dart';

import 'desklink_account_client.dart';
import 'desklink_account_store.dart';
import 'desklink_auth_widgets.dart';
import 'desklink_components.dart';
import 'desklink_motion.dart';
import 'desklink_settings_view.dart';
import 'desklink_source_notice.dart';
import 'desklink_tailscale.dart';
import 'desklink_theme.dart';
import 'desklink_update_dialog.dart';
import 'desklink_update_service.dart';

class _ReceivedFileEntry {
  final String name;
  final String path;
  final bool isDirectory;
  final int size;
  final int modifiedMs;

  const _ReceivedFileEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    this.size = 0,
    this.modifiedMs = 0,
  });
}

/// Fig 5 Android `我的` profile tab page:
/// - Clean surface background, `56x56` avatar, username / `未登录`,
///   `我的账号 >` subtitle, and top-right refresh/login icon
/// - Single grouped card (`账号与免密状态`, `已接收文件`, `关于 XX Link`, `设置`)
class AndroidProfilePage extends StatefulWidget implements PageShape {
  final DeskLinkAccountStore? accountStore;
  final DeskLinkUpdateService? updateService;
  final Future<String> Function()? resolveReceivedFilesDirOverride;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onRequestLogin;

  AndroidProfilePage({
    super.key,
    this.accountStore,
    this.updateService,
    this.resolveReceivedFilesDirOverride,
    this.onOpenSettings,
    this.onRequestLogin,
  });

  @override
  final String title = '我的';

  @override
  final Widget icon = const Icon(Icons.person_outline_rounded);

  @override
  final List<Widget> appBarActions = const <Widget>[];

  @override
  State<AndroidProfilePage> createState() => _AndroidProfilePageState();
}

class _AndroidProfilePageState extends State<AndroidProfilePage> {
  bool _refreshing = false;
  bool _loggingOut = false;
  bool _openingSheet = false;
  bool _exportingFile = false;

  DeskLinkAccountStore? get _effectiveStore {
    if (widget.accountStore != null) return widget.accountStore;
    if (isTest) return null;
    return DeskLinkAccountStore.instance;
  }

  DeskLinkUpdateService? get _effectiveUpdateService =>
      widget.updateService ?? (isTest ? null : DeskLinkUpdateService.instance);

  Future<void> _refreshAccountState(DeskLinkAccountStore? store) async {
    if (store == null || !store.isAuthenticated || _refreshing) return;
    setState(() => _refreshing = true);
    try {
      if (store.configSyncError != null) {
        final ok = await store.retrySyncConfig();
        if (!ok && mounted) {
          _showSnack('同步配置失败：${store.configSyncError ?? '请稍后重试'}');
        }
      } else {
        await store.refreshDevices();
      }
    } on DeskLinkApiException catch (e) {
      if (mounted) {
        _showSnack(e.message);
      }
    } catch (_) {
      if (mounted) {
        _showSnack('刷新账号状态失败，请检查网络连接');
      }
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  void _showSnack(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _handleLoginAction(DeskLinkAccountStore? store) async {
    if (widget.onRequestLogin != null) {
      widget.onRequestLogin!();
      return;
    }
    if (store == null) {
      HomePage.homeKey.currentState?.switchToDevicesTab();
      return;
    }
    await showDeskLinkDialog<void>(
      context: context,
      builder: (ctx) => Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: DeskLinkSpacing.xl,
            vertical: DeskLinkSpacing.xxl,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Material(
              type: MaterialType.transparency,
              child: SingleChildScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                child: DeskLinkLoginCard(
                  accountStore: store,
                  compact: true,
                  autofocus: false,
                  onLoginSuccess: () {
                    if (ctx.mounted && Navigator.of(ctx).canPop()) {
                      Navigator.of(ctx).pop();
                    }
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showAccountStatusSheet(DeskLinkAccountStore? store) async {
    if (_openingSheet) return;
    final authenticated = store != null && store.isAuthenticated;
    final user = store?.currentUser;
    if (!authenticated || user == null) {
      await _handleLoginAction(store);
      return;
    }

    _openingSheet = true;
    try {
      var resyncing = false;

      await showDeskLinkDialog<void>(
        context: context,
        builder: (ctx) => AnimatedBuilder(
          animation: store,
          builder: (_, __) => StatefulBuilder(
            builder: (dialogCtx, setDialogState) {
              final currentUser = store.currentUser ?? user;
              final passwordlessReady = store.hasAccountPasswordlessAccess;
              final boundCount = store.devices.where((d) {
                final os = d.os.trim().toLowerCase();
                return os != 'android' && os != 'ios';
              }).length;
              final serverSynced = store.hasValidServerConfig;
              final syncError = store.configSyncError?.trim();
              final dangerRed = DeskLinkTheme.dangerAccent(dialogCtx);
              final isDark = DeskLinkTheme.isDark(dialogCtx);

              return DeskLinkDialog(
                title: '账号与免密状态',
                icon: Icons.verified_user_outlined,
                onCancel: () => Navigator.of(dialogCtx).pop(),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _statusRow(dialogCtx, '当前账号', currentUser.username),
                    Divider(
                      height: 20,
                      thickness: 1,
                      color: DeskLinkTheme.hairlineColor(dialogCtx),
                    ),
                    _statusRow(
                      dialogCtx,
                      '同账号免密直连',
                      passwordlessReady ? '已启用' : '未就绪',
                      valueColor: passwordlessReady
                          ? DeskLinkTheme.successAccent(dialogCtx)
                          : DeskLinkTheme.textMuted(dialogCtx),
                    ),
                    Divider(
                      height: 20,
                      thickness: 1,
                      color: DeskLinkTheme.hairlineColor(dialogCtx),
                    ),
                    _statusRow(
                      dialogCtx,
                      '信令服务状态',
                      serverSynced ? '已同步私有服务' : '同步待重试',
                      valueColor: serverSynced
                          ? DeskLinkTheme.successAccent(dialogCtx)
                          : DeskLinkTheme.warnAccent(dialogCtx),
                    ),
                    if (syncError != null && syncError.isNotEmpty) ...[
                      const SizedBox(height: DeskLinkSpacing.sm),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: DeskLinkSpacing.md,
                          vertical: DeskLinkSpacing.sm,
                        ),
                        decoration: BoxDecoration(
                          color: DeskLinkTheme.dangerBg(dialogCtx),
                          borderRadius:
                              BorderRadius.circular(DeskLinkRadii.chip),
                          border: Border.all(
                            color: dangerRed.withOpacity(isDark ? 0.36 : 0.26),
                            width: 1.0,
                          ),
                        ),
                        child: Text(
                          '同步失败：$syncError',
                          style: DeskLinkTypeScale.caption(
                            dialogCtx,
                            color: dangerRed,
                          ),
                        ),
                      ),
                    ],
                    if (!serverSynced ||
                        (syncError != null && syncError.isNotEmpty)) ...[
                      const SizedBox(height: DeskLinkSpacing.md),
                      Align(
                        alignment: Alignment.centerRight,
                        child: DeskLinkButton(
                          variant: DeskLinkButtonVariant.secondary,
                          height: 34,
                          loading: resyncing,
                          icon: Icons.sync_rounded,
                          label: resyncing ? '同步中...' : '重新同步',
                          onPressed: resyncing
                              ? null
                              : () async {
                                  setDialogState(() => resyncing = true);
                                  try {
                                    await store.retrySyncConfig();
                                  } catch (_) {
                                  } finally {
                                    if (dialogCtx.mounted) {
                                      setDialogState(() => resyncing = false);
                                    }
                                  }
                                },
                        ),
                      ),
                    ],
                    Divider(
                      height: 20,
                      thickness: 1,
                      color: DeskLinkTheme.hairlineColor(dialogCtx),
                    ),
                    _statusRow(dialogCtx, '名下可控设备', '$boundCount 台'),
                  ],
                ),
                actions: [
                  DeskLinkButton(
                    variant: DeskLinkButtonVariant.secondary,
                    height: 38,
                    onPressed: () => Navigator.of(dialogCtx).pop(),
                    label: '关闭',
                  ),
                  DeskLinkButton(
                    variant: DeskLinkButtonVariant.danger,
                    height: 38,
                    loading: _loggingOut,
                    onPressed: _loggingOut
                        ? null
                        : () async {
                            Navigator.of(dialogCtx).pop();
                            await _confirmAndLogout(store);
                          },
                    label: _loggingOut
                        ? '正在退出...'
                        : DeskLinkLabels.logoutButton,
                  ),
                ],
              );
            },
          ),
        ),
      );
    } finally {
      _openingSheet = false;
    }
  }

  Future<void> _confirmAndLogout(DeskLinkAccountStore store) async {
    if (_loggingOut) return;
    final username = store.currentUser?.username ?? '';
    final confirmed = await showDeskLinkActionConfirmDialog(
      context: context,
      title: '退出登录',
      message: '确定退出当前账号「$username」吗？退出后需要重新登录才能查看和连接「我的设备」。',
      confirmLabel: DeskLinkLabels.logoutButton,
      cancelLabel: '取消',
      destructive: true,
      icon: Icons.logout_rounded,
    );
    if (confirmed && mounted) {
      setState(() => _loggingOut = true);
      try {
        await store.logout();
      } catch (_) {
        if (mounted) {
          _showSnack('退出登录时发生异常，请重试');
        }
      } finally {
        if (mounted) {
          setState(() => _loggingOut = false);
        }
      }
    }
  }

  Future<String> _resolveReceivedFilesDir() async {
    if (widget.resolveReceivedFilesDirOverride != null) {
      return widget.resolveReceivedFilesDirOverride!();
    }
    if (!isTest) {
      try {
        final homeDir = (await bind.mainGetHomeDir()).trim();
        if (homeDir.isNotEmpty) return homeDir;
      } catch (_) {}
      try {
        final videoDir = bind.mainVideoSaveDirectory(root: false).trim();
        if (videoDir.isNotEmpty) return videoDir;
      } catch (_) {}
    }
    return '';
  }

  String _formatReceivedDirDisplay(String dirPath) {
    if (!AndroidDocuments.isPath(dirPath)) return dirPath;
    if (dirPath == '/@rustdesk' || dirPath == AndroidDocuments.root) {
      return '系统共享目录（未选择文件夹）';
    }
    final formatted = AndroidDocuments.displayPath(dirPath).trim();
    return formatted.isEmpty ? dirPath : formatted;
  }

  Future<({List<_ReceivedFileEntry> entries, String? error})>
      _listReceivedEntries(String dirPath) async {
    if (dirPath.isEmpty) {
      return (entries: const <_ReceivedFileEntry>[], error: null);
    }

    if (AndroidDocuments.isPath(dirPath)) {
      if (!dirPath.startsWith('/@rustdesk/tree/')) {
        return (entries: const <_ReceivedFileEntry>[], error: null);
      }
      try {
        final rawJson = await kDeskLinkNetworkChannel.invokeMethod<String>(
          'listDocumentDir',
          <String, dynamic>{'path': dirPath},
        );
        if (rawJson == null || rawJson.trim().isEmpty) {
          return (entries: const <_ReceivedFileEntry>[], error: null);
        }
        final decoded = jsonDecode(rawJson);
        if (decoded is! Map) {
          return (entries: const <_ReceivedFileEntry>[], error: null);
        }
        final err = decoded['error'];
        if (err is String && err.trim().isNotEmpty) {
          return (entries: const <_ReceivedFileEntry>[], error: err.trim());
        }
        final rawList = decoded['value'];
        if (rawList is! List) {
          return (entries: const <_ReceivedFileEntry>[], error: null);
        }
        final entries = <_ReceivedFileEntry>[];
        for (final item in rawList) {
          if (item is! Map) continue;
          final name = (item['name'] is String ? item['name'] as String : '')
              .trim();
          if (name.isEmpty || name.startsWith('.')) continue;
          final isDir = item['directory'] == true;
          final size = item['size'] is num ? (item['size'] as num).toInt() : 0;
          final modified =
              item['modified'] is num ? (item['modified'] as num).toInt() : 0;
          entries.add(
            _ReceivedFileEntry(
              name: name,
              path: '$dirPath/$name',
              isDirectory: isDir,
              size: size,
              modifiedMs: modified,
            ),
          );
        }
        entries.sort((a, b) {
          final timeCmp = b.modifiedMs.compareTo(a.modifiedMs);
          if (timeCmp != 0) return timeCmp;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        return (entries: entries, error: null);
      } catch (_) {
        return (entries: const <_ReceivedFileEntry>[], error: '读取系统目录失败');
      }
    }

    if (isTest) {
      return (entries: const <_ReceivedFileEntry>[], error: null);
    }

    try {
      final dir = Directory(dirPath);
      if (!await dir.exists()) {
        return (entries: const <_ReceivedFileEntry>[], error: null);
      }
      final entries = <_ReceivedFileEntry>[];
      await for (final entity in dir.list(followLinks: false)) {
        final seg = entity.path.replaceAll('\\', '/').split('/').last;
        if (seg.isEmpty || seg.startsWith('.')) continue;
        var modifiedMs = 0;
        var size = 0;
        try {
          final stat = await entity.stat();
          modifiedMs = stat.modified.millisecondsSinceEpoch;
          size = stat.size;
        } catch (_) {}
        entries.add(
          _ReceivedFileEntry(
            name: seg,
            path: entity.path,
            isDirectory: entity is Directory,
            size: size,
            modifiedMs: modifiedMs,
          ),
        );
      }
      entries.sort((a, b) {
        final timeCmp = b.modifiedMs.compareTo(a.modifiedMs);
        if (timeCmp != 0) return timeCmp;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      return (entries: entries, error: null);
    } catch (_) {
      return (entries: const <_ReceivedFileEntry>[], error: null);
    }
  }

  Future<void> _handleReceivedEntryTap(
    BuildContext sheetCtx,
    String dirPath,
    _ReceivedFileEntry entry,
  ) async {
    if (entry.isDirectory) {
      if (!isTest) {
        showToast('目录请在设备「文件传输」页面中查看');
      }
      return;
    }
    if (AndroidDocuments.isPath(dirPath)) {
      final display = _formatReceivedDirDisplay(dirPath);
      if (!isTest) {
        showToast('文件已保存在系统目录「$display」中');
      }
      return;
    }
    if (isTest || _exportingFile) return;
    _exportingFile = true;
    gFFI.ffiModel.beginAndroidDocumentPicker();
    try {
      final exported = await gFFI.invokeMethod(
        AndroidChannel.kExportFile,
        {'path': entry.path},
      );
      if (exported == true) {
        showToast(translate('Successful'));
      }
    } catch (e) {
      debugPrint('Export received file failed: $e');
      showToast(translate('Failed'));
    } finally {
      gFFI.ffiModel.endAndroidDocumentPicker();
      _exportingFile = false;
    }
  }

  String _formatFileSize(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _showReceivedFilesDialog() async {
    if (_openingSheet) return;
    _openingSheet = true;
    try {
      final dirPath = (await _resolveReceivedFilesDir()).trim();
      final displayPath =
          dirPath.isEmpty ? '' : _formatReceivedDirDisplay(dirPath);
      final listing = await _listReceivedEntries(dirPath);
      if (!mounted) return;

      final allEntries = listing.entries;
      final totalCount = allEntries.length;
      final shownEntries = allEntries.take(20).toList(growable: false);

      await showDeskLinkBottomSheet<void>(
        context: context,
        builder: (ctx) {
          final isDark = DeskLinkTheme.isDark(ctx);
          final textSecondary = DeskLinkTheme.textSecondary(ctx);
          final textMuted = DeskLinkTheme.textMuted(ctx);
          final primaryBlue = DeskLinkTheme.actionBlue(ctx);
          final pathCardBg =
              isDark ? DeskLinkTheme.darkCard : DeskLinkTheme.lightSubtle;
          return DeskLinkBottomSheet(
            title: '已接收文件',
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
            padding: const EdgeInsets.fromLTRB(
              DeskLinkSpacing.lg,
              DeskLinkSpacing.md,
              DeskLinkSpacing.lg,
              DeskLinkSpacing.md,
            ),
            trailing: totalCount > 0
                ? Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: DeskLinkSpacing.sm,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: pathCardBg,
                      borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
                      border: Border.all(
                        color: DeskLinkTheme.hairlineColor(ctx),
                        width: 1.0,
                      ),
                    ),
                    child: Text(
                      totalCount > 20
                          ? '共 $totalCount 项（显示最新 20 项）'
                          : '共 $totalCount 项',
                      style: DeskLinkTheme.tabularTextStyle(
                        ctx,
                        fontSize: DeskLinkTypeScale.sizeCaption,
                        fontWeight: FontWeight.w500,
                        color: textMuted,
                      ),
                    ),
                  )
                : null,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.fromLTRB(
                    DeskLinkSpacing.md,
                    6,
                    4,
                    6,
                  ),
                  decoration: BoxDecoration(
                    color: pathCardBg,
                    borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                    border: Border.all(
                      color: DeskLinkTheme.borderColor(ctx),
                      width: 1.0,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.folder_outlined,
                        size: 18,
                        color: textSecondary,
                      ),
                      const SizedBox(width: DeskLinkSpacing.sm),
                      Expanded(
                        child: SelectableText(
                          displayPath.isEmpty
                              ? '暂未获取到接收目录路径'
                              : displayPath,
                          style: DeskLinkTheme.tabularTextStyle(
                            ctx,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color:
                                displayPath.isEmpty ? textMuted : textSecondary,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '复制路径',
                        constraints: const BoxConstraints(
                          minWidth: 38,
                          minHeight: 38,
                        ),
                        icon: Icon(
                          Icons.copy_rounded,
                          size: 18,
                          color: displayPath.isEmpty
                              ? textMuted.withOpacity(0.55)
                              : primaryBlue,
                        ),
                        onPressed: displayPath.isEmpty
                            ? null
                            : () {
                                unawaited(DeskLinkHaptics.selection());
                                Clipboard.setData(
                                  ClipboardData(text: displayPath),
                                );
                                if (!isTest) showToast('已复制目录路径');
                              },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: DeskLinkSpacing.md),
                if (listing.error != null)
                  DeskLinkErrorCard(
                    title: '读取目录失败',
                    description: listing.error!,
                  )
                else if (shownEntries.isEmpty)
                  const DeskLinkEmptyState(
                    icon: Icons.inbox_outlined,
                    title: '暂无已接收文件',
                    description:
                        '当前目录暂无已接收文件，可在设备详情页使用「文件传输」下载或导出文件。',
                    padding: EdgeInsets.symmetric(
                      horizontal: DeskLinkSpacing.lg,
                      vertical: DeskLinkSpacing.xl,
                    ),
                  )
                else
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 260),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: shownEntries.length,
                        separatorBuilder: (_, __) => Divider(
                          height: 1,
                          thickness: 1,
                          color: DeskLinkTheme.hairlineColor(ctx),
                        ),
                        itemBuilder: (_, index) {
                          final entry = shownEntries[index];
                          final sizeText = entry.isDirectory
                              ? ''
                              : _formatFileSize(entry.size);
                          return DeskLinkPressScale(
                            child: Material(
                              type: MaterialType.transparency,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(
                                  DeskLinkRadii.chip,
                                ),
                                hoverColor: DeskLinkTheme.glassHoverFill(ctx),
                                onTap: () => unawaited(
                                  _handleReceivedEntryTap(ctx, dirPath, entry),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: DeskLinkSpacing.xs,
                                    vertical: 11,
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        entry.isDirectory
                                            ? Icons.folder_outlined
                                            : Icons.insert_drive_file_outlined,
                                        size: 18,
                                        color: entry.isDirectory
                                            ? primaryBlue
                                            : textMuted,
                                      ),
                                      const SizedBox(width: DeskLinkSpacing.sm),
                                      Expanded(
                                        child: Text(
                                          entry.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: DeskLinkTypeScale.body(
                                            ctx,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                      if (sizeText.isNotEmpty) ...[
                                        const SizedBox(
                                          width: DeskLinkSpacing.sm,
                                        ),
                                        Text(
                                          sizeText,
                                          style: DeskLinkTheme.tabularTextStyle(
                                            ctx,
                                            fontSize:
                                                DeskLinkTypeScale.sizeMicro,
                                            fontWeight: FontWeight.w500,
                                            color: textMuted,
                                          ),
                                        ),
                                      ],
                                      if (!entry.isDirectory &&
                                          !AndroidDocuments.isPath(dirPath)) ...[
                                        const SizedBox(
                                          width: DeskLinkSpacing.sm,
                                        ),
                                        Icon(
                                          Icons.ios_share_rounded,
                                          size: 16,
                                          color: textMuted,
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      );
    } finally {
      _openingSheet = false;
    }
  }

  Future<void> _showAboutDialog() async {
    final ver = version.trim().isNotEmpty ? version.trim() : kDeskLinkFallbackVersion;
    await showDeskLinkDialog<void>(
      context: context,
      builder: (ctx) => DeskLinkDialog(
        onCancel: () => Navigator.of(ctx).pop(),
        onSubmit: () => Navigator.of(ctx).pop(),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _ProfileBrandMark(
              size: 48,
              borderRadius: DeskLinkRadii.card,
            ),
            const SizedBox(height: 14),
            Text(
              DeskLinkLabels.appDisplayName,
              style: DeskLinkTypeScale.headline(ctx),
            ),
            const SizedBox(height: DeskLinkSpacing.xs),
            Text(
              '版本 $ver',
              style: DeskLinkTheme.tabularTextStyle(
                ctx,
                fontSize: DeskLinkTypeScale.sizeBody,
                fontWeight: FontWeight.w500,
                color: DeskLinkTheme.textMuted(ctx),
              ),
            ),
            const SizedBox(height: DeskLinkSpacing.md),
            Text(
              '${DeskLinkLabels.appDisplayName} © 2026',
              style: DeskLinkTypeScale.caption(ctx),
            ),
            const DeskLinkSourceNotice(),
          ],
        ),
        actions: [
          if (_effectiveUpdateService?.enabled != false) DeskLinkButton(
            variant: DeskLinkButtonVariant.secondary,
            height: 36,
            onPressed: () {
              Navigator.of(ctx).pop();
              unawaited(
                showDeskLinkUpdateDialog(
                  context,
                  service: _effectiveUpdateService,
                ),
              );
            },
            label: '检查更新',
          ),
          DeskLinkButton(
            variant: DeskLinkButtonVariant.primary,
            height: 36,
            onPressed: () => Navigator.of(ctx).pop(),
            label: '确定',
          ),
        ],
      ),
    );
  }

  void _openSettingsScreen(DeskLinkAccountStore? store) {
    if (widget.onOpenSettings != null) {
      widget.onOpenSettings!();
      return;
    }
    Navigator.of(context).push(
      DeskLinkSlideFadeRoute<void>(
        builder: (routeCtx) => AndroidSettingsRoutePage(
          accountStore: store,
          updateService: _effectiveUpdateService,
          onRequestLogin: () {
            Navigator.of(routeCtx).pop();
            unawaited(_handleLoginAction(store));
          },
        ),
      ),
    );
  }

  Widget _statusRow(
    BuildContext context,
    String label,
    String value, {
    Color? valueColor,
  }) {
    return Row(
      children: [
        Text(
          label,
          style: DeskLinkTypeScale.body(
            context,
            color: DeskLinkTheme.textSecondary(context),
          ),
        ),
        const SizedBox(width: DeskLinkSpacing.md),
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.end,
            style: DeskLinkTheme.tabularTextStyle(
              context,
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: valueColor ?? DeskLinkTheme.textPrimary(context),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = _effectiveStore;
    final updateService = _effectiveUpdateService;
    final listenables = <Listenable>[
      if (store != null) store,
      if (updateService != null) updateService,
    ];
    if (listenables.isEmpty) {
      return _buildContent(context, null, null);
    }
    return AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (context, _) => _buildContent(context, store, updateService),
    );
  }

  Widget _buildContent(
    BuildContext context,
    DeskLinkAccountStore? store,
    DeskLinkUpdateService? updateService,
  ) {
    final user = store?.currentUser;
    final isAuthenticated =
        store != null && store.isAuthenticated && user != null;
    final bottomClearance =
        math.max(24.0, MediaQuery.paddingOf(context).bottom + 24.0);
    final isDark = DeskLinkTheme.isDark(context);
    final pageBg =
        isDark ? DeskLinkTheme.darkCanvas : DeskLinkTheme.uuShellBg;

    return ColoredBox(
      color: pageBg,
      child: SafeArea(
        bottom: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.only(bottom: bottomClearance),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (store?.manualOnly == true)
                    const SizedBox(height: DeskLinkSpacing.lg)
                  else
                    _buildTopProfileRow(
                      context,
                      store: store,
                      username: isAuthenticated ? user.username : '未登录',
                      isAuthenticated: isAuthenticated,
                    ),
                  _buildMenuCard(
                    context,
                    store,
                    updateService,
                    isAuthenticated: isAuthenticated,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopProfileRow(
    BuildContext context, {
    required DeskLinkAccountStore? store,
    required String username,
    required bool isAuthenticated,
  }) {
    final isDark = DeskLinkTheme.isDark(context);
    final textPrimary = DeskLinkTheme.textPrimary(context);
    final textSecondary = DeskLinkTheme.textSecondary(context);
    final textMuted = DeskLinkTheme.textMuted(context);
    final primaryBlue = DeskLinkTheme.actionBlue(context);
    final cardRadius = BorderRadius.circular(DeskLinkRadii.dialog);

    return Container(
      margin: const EdgeInsets.fromLTRB(
        DeskLinkSpacing.lg,
        DeskLinkSpacing.lg,
        DeskLinkSpacing.lg,
        DeskLinkSpacing.md,
      ),
      decoration: BoxDecoration(
        color: DeskLinkTheme.cardColor(context),
        borderRadius: cardRadius,
        border: Border.all(
          color: DeskLinkTheme.borderColor(context),
          width: 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(isDark ? 0.24 : 0.05),
            blurRadius: isDark ? 16 : 12,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          DeskLinkSpacing.lg,
          DeskLinkSpacing.lg,
          DeskLinkSpacing.md,
          DeskLinkSpacing.lg,
        ),
        child: Row(
          children: [
            Expanded(
              child: DeskLinkPressScale(
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(DeskLinkRadii.card),
                    hoverColor: DeskLinkTheme.glassHoverFill(context),
                    onTap: () {
                      unawaited(DeskLinkHaptics.selection());
                      unawaited(_showAccountStatusSheet(store));
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          Container(
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              color: isAuthenticated
                                  ? primaryBlue
                                  : DeskLinkTheme.subtleColor(context),
                              shape: BoxShape.circle,
                              border: isAuthenticated
                                  ? null
                                  : Border.all(
                                      color: DeskLinkTheme.borderColor(context),
                                      width: 1.0,
                                    ),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.person_rounded,
                              size: 32,
                              color: isAuthenticated
                                  ? Colors.white
                                  : textMuted,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  username,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: DeskLinkTheme.tabular(
                                    TextStyle(
                                      fontSize: 20,
                                      fontWeight: FontWeight.w700,
                                      color: textPrimary,
                                      height: 1.2,
                                      fontFamilyFallback:
                                          DeskLinkTheme.fontFamilyFallback,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 5),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      '我的账号',
                                      style: DeskLinkTypeScale.body(
                                        context,
                                        color: textMuted,
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      size: 16,
                                      color: textMuted,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: DeskLinkSpacing.sm),
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: DeskLinkTheme.subtleColor(context),
                borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                border: Border.all(
                  color: DeskLinkTheme.hairlineColor(context),
                  width: 1.0,
                ),
              ),
              child: IconButton(
                tooltip: isAuthenticated ? '刷新账号状态' : '登录账号',
                padding: EdgeInsets.zero,
                onPressed: _refreshing
                    ? null
                    : () {
                        unawaited(DeskLinkHaptics.selection());
                        if (isAuthenticated) {
                          unawaited(_refreshAccountState(store));
                        } else {
                          unawaited(_handleLoginAction(store));
                        }
                      },
                icon: _refreshing
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: primaryBlue,
                        ),
                      )
                    : Icon(
                        isAuthenticated
                            ? Icons.refresh_rounded
                            : Icons.login_rounded,
                        size: 20,
                        color: textSecondary,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMenuCard(
    BuildContext context,
    DeskLinkAccountStore? store,
    DeskLinkUpdateService? updateService, {
    required bool isAuthenticated,
  }) {
    final isDark = DeskLinkTheme.isDark(context);
    final hairline = DeskLinkTheme.hairlineColor(context);
    final cardRadius = BorderRadius.circular(DeskLinkRadii.dialog);
    final Color? accountDotColor = isAuthenticated && store != null
        ? (store.hasValidServerConfig
            ? DeskLinkTheme.onlineColor
            : DeskLinkTheme.warningColor)
        : null;
    final hasUpdate = updateService?.snapshot.hasUpdate ?? false;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: DeskLinkSpacing.lg),
      decoration: BoxDecoration(
        color: DeskLinkTheme.cardColor(context),
        borderRadius: cardRadius,
        border: Border.all(
          color: DeskLinkTheme.borderColor(context),
          width: 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(isDark ? 0.24 : 0.05),
            blurRadius: isDark ? 16 : 12,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: cardRadius,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (store?.manualOnly == true)
              const DeskLinkManualServerButton()
            else _ProfileMenuRow(
              icon: Icons.verified_user_outlined,
              label: '账号与免密状态',
              statusDotColor: accountDotColor,
              onTap: () => unawaited(_showAccountStatusSheet(store)),
            ),
            Divider(
              height: 1,
              thickness: 1,
              indent: 60,
              color: hairline,
            ),
            _ProfileMenuRow(
              icon: Icons.file_download_outlined,
              label: '已接收文件',
              onTap: () => unawaited(_showReceivedFilesDialog()),
            ),
            Divider(
              height: 1,
              thickness: 1,
              indent: 60,
              color: hairline,
            ),
            _ProfileMenuRow(
              icon: Icons.info_outline_rounded,
              label: '关于 ${DeskLinkLabels.appDisplayName}',
              onTap: () => unawaited(_showAboutDialog()),
            ),
            Divider(
              height: 1,
              thickness: 1,
              indent: 60,
              color: hairline,
            ),
            if (updateService?.enabled != false) ...[
            _ProfileMenuRow(
              icon: Icons.system_update_outlined,
              label: '检查更新',
              trailingBadge: hasUpdate
                  ? Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: DeskLinkTheme.actionBlue(context),
                        borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                      ),
                      child: Text(
                        'NEW',
                        style: DeskLinkTheme.tabularTextStyle(
                          context,
                          fontSize: DeskLinkTypeScale.sizeMicro,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    )
                  : null,
              onTap: () => unawaited(
                showDeskLinkUpdateDialog(
                  context,
                  service: updateService,
                ),
              ),
            ),
            Divider(
              height: 1,
              thickness: 1,
              indent: 60,
              color: hairline,
            ),
            ],
            _ProfileMenuRow(
              icon: Icons.settings_outlined,
              label: '设置',
              onTap: () => _openSettingsScreen(store),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProfileBrandMark extends StatelessWidget {
  final double size;
  final double borderRadius;

  const _ProfileBrandMark({
    this.size = 48,
    this.borderRadius = DeskLinkRadii.card,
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

class _ProfileMenuRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? statusDotColor;
  final Widget? trailingBadge;
  final VoidCallback onTap;

  const _ProfileMenuRow({
    required this.icon,
    required this.label,
    this.statusDotColor,
    this.trailingBadge,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return DeskLinkPressScale(
      child: Material(
        color: DeskLinkTheme.cardColor(context),
        child: InkWell(
          hoverColor: DeskLinkTheme.glassHoverFill(context),
          onTap: () {
            unawaited(DeskLinkHaptics.selection());
            onTap();
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: DeskLinkSpacing.lg,
                vertical: 12,
              ),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: DeskLinkTheme.subtleColor(context),
                      borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
                      border: Border.all(
                        color: DeskLinkTheme.hairlineColor(context),
                        width: 1.0,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      icon,
                      size: 18,
                      color: DeskLinkTheme.textSecondary(context),
                    ),
                  ),
                  const SizedBox(width: DeskLinkSpacing.md),
                  Expanded(
                    child: Text(
                      label,
                      style: DeskLinkTypeScale.title(
                        context,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (trailingBadge != null) ...[
                    trailingBadge!,
                    const SizedBox(width: DeskLinkSpacing.sm),
                  ] else if (statusDotColor != null) ...[
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: statusDotColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: DeskLinkSpacing.sm),
                  ],
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: DeskLinkTheme.textMuted(context),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Clean pushed Settings route on light/dark adaptive surface with `< 设置` AppBar.
class AndroidSettingsRoutePage extends StatelessWidget {
  final DeskLinkAccountStore? accountStore;
  final DeskLinkUpdateService? updateService;
  final VoidCallback? onRequestLogin;

  const AndroidSettingsRoutePage({
    super.key,
    this.accountStore,
    this.updateService,
    this.onRequestLogin,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final textPrimary = DeskLinkTheme.textPrimary(context);
    final cardBg = DeskLinkTheme.cardColor(context);
    final border = DeskLinkTheme.borderColor(context);
    final hairline = DeskLinkTheme.hairlineColor(context);
    final pageBg =
        isDark ? DeskLinkTheme.darkCanvas : DeskLinkTheme.uuShellBg;
    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: cardBg,
      systemNavigationBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarDividerColor: border,
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
        backgroundColor: pageBg,
        appBar: AppBar(
          systemOverlayStyle: overlayStyle,
          backgroundColor: cardBg,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          centerTitle: false,
          titleSpacing: 0,
          leading: Navigator.of(context).canPop()
              ? IconButton(
                  tooltip: '返回',
                  icon: Icon(
                    Icons.chevron_left_rounded,
                    size: 28,
                    color: textPrimary,
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                )
              : null,
          title: Padding(
            padding: EdgeInsets.only(
              left: Navigator.of(context).canPop() ? 0 : DeskLinkSpacing.lg,
            ),
            child: Text(
              '设置',
              style: DeskLinkTypeScale.headline(
                context,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1.0),
            child: Container(
              height: 1.0,
              color: hairline,
            ),
          ),
        ),
        body: DeskLinkSettingsView(
          isAndroidPureController: true,
          accountStore: accountStore,
          updateService: updateService,
          onRequestLogin: onRequestLogin,
        ),
      ),
    );
  }
}
