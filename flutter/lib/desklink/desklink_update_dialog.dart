import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' show isTest;

import 'desklink_components.dart';
import 'desklink_motion.dart';
import 'desklink_theme.dart';
import 'desklink_update_service.dart';

/// Opens the Design System 2.0 software update modal dialog.
Future<void> showDeskLinkUpdateDialog(
  BuildContext context, {
  DeskLinkUpdateService? service,
  bool Function()? hasActiveRemoteSession,
  bool autoTriggerCheckIfIdle = true,
}) {
  final effectiveService = service ?? DeskLinkUpdateService.instance;
  return showDeskLinkDialog<void>(
    context: context,
    barrierDismissible: !effectiveService.snapshot.isBusy,
    builder: (_) => DeskLinkUpdateDialog(
      service: effectiveService,
      hasActiveRemoteSession: hasActiveRemoteSession,
      autoTriggerCheckIfIdle: autoTriggerCheckIfIdle,
    ),
  );
}

/// Sleek matte update notification banner displayed above main device lists
/// when an unskipped update or active update download/install is present.
class DeskLinkUpdateBanner extends StatelessWidget {
  final DeskLinkUpdateService? service;
  final bool Function()? hasActiveRemoteSession;
  final EdgeInsetsGeometry margin;
  final bool compact;

  const DeskLinkUpdateBanner({
    super.key,
    this.service,
    this.hasActiveRemoteSession,
    this.margin = const EdgeInsets.fromLTRB(
      DeskLinkSpacing.lg,
      DeskLinkSpacing.sm,
      DeskLinkSpacing.lg,
      0,
    ),
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveService =
        service ?? (isTest ? null : DeskLinkUpdateService.instance);
    if (effectiveService == null) {
      return const SizedBox.shrink();
    }

    return AnimatedBuilder(
      animation: effectiveService,
      builder: (context, _) {
        final snapshot = effectiveService.snapshot;
        if (!snapshot.shouldShowBanner) {
          return const SizedBox.shrink();
        }
        final release = snapshot.availableRelease!;
        final accent = DeskLinkTheme.actionBlue(context);
        final isDark = DeskLinkTheme.isDark(context);

        final String headline;
        final String actionLabel;
        switch (snapshot.phase) {
          case DeskLinkUpdatePhase.downloading:
            final pct = ((snapshot.progress ?? 0.0).clamp(0.0, 1.0) * 100)
                .round();
            headline = snapshot.progress != null
                ? '正在下载 v${release.version} · $pct%'
                : '正在下载 v${release.version}';
            actionLabel = '查看进度';
            break;
          case DeskLinkUpdatePhase.verifying:
            headline = '正在校验新版本 v${release.version}...';
            actionLabel = '查看进度';
            break;
          case DeskLinkUpdatePhase.readyToInstall:
            headline = '新版本 v${release.version} 已就绪';
            actionLabel = '立即安装';
            break;
          case DeskLinkUpdatePhase.installing:
            headline = '正在启动 v${release.version} 安装程序...';
            actionLabel = '查看状态';
            break;
          case DeskLinkUpdatePhase.needsUnknownSourcesPermission:
            headline = '需要授权以安装 v${release.version}';
            actionLabel = '前往授权';
            break;
          case DeskLinkUpdatePhase.error:
            headline = '更新 v${release.version} 遇到问题';
            actionLabel = '立即重试';
            break;
          case DeskLinkUpdatePhase.idle:
          case DeskLinkUpdatePhase.checking:
          case DeskLinkUpdatePhase.upToDate:
          case DeskLinkUpdatePhase.available:
            headline = '发现新版本 v${release.version}';
            actionLabel = '立即更新';
            break;
        }

        final showDismiss = !release.mandatory && !snapshot.isBusy;
        final sizeText = formatDeskLinkByteSize(release.fileSize);
        final notesPreview = release.releaseNotes
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();

        return Padding(
          padding: margin,
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: DeskLinkSpacing.md,
              vertical: DeskLinkSpacing.sm + 2,
            ),
            decoration: BoxDecoration(
              color: DeskLinkTheme.activeBannerBg(context),
              borderRadius: BorderRadius.circular(DeskLinkRadii.card),
              border: Border.all(
                color: DeskLinkTheme.activeBannerBorder(context),
                width: 1.0,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: accent.withOpacity(isDark ? 0.22 : 0.12),
                        borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.system_update_rounded,
                        size: 17,
                        color: accent,
                      ),
                    ),
                    const SizedBox(width: DeskLinkSpacing.sm + 2),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  headline,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: DeskLinkTheme.tabular(
                                    DeskLinkTypeScale.body(
                                      context,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                              if (sizeText.isNotEmpty &&
                                  snapshot.phase ==
                                      DeskLinkUpdatePhase.available) ...[
                                const SizedBox(width: DeskLinkSpacing.xs + 2),
                                _VersionBadge(
                                  label: sizeText,
                                  color: DeskLinkTheme.textMuted(context),
                                  subtle: true,
                                ),
                              ],
                            ],
                          ),
                          if (!compact &&
                              snapshot.phase == DeskLinkUpdatePhase.available &&
                              notesPreview.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              notesPreview,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: DeskLinkTypeScale.caption(
                                context,
                                color: DeskLinkTheme.textSecondary(context),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: DeskLinkSpacing.sm),
                    DeskLinkButton(
                      variant: DeskLinkButtonVariant.primary,
                      height: 30,
                      borderRadius: DeskLinkRadii.chip,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      onPressed: () {
                        unawaited(DeskLinkHaptics.selection());
                        unawaited(
                          showDeskLinkUpdateDialog(
                            context,
                            service: effectiveService,
                            hasActiveRemoteSession: hasActiveRemoteSession,
                          ),
                        );
                      },
                      child: Text(
                        actionLabel,
                        style: const TextStyle(
                          fontSize: DeskLinkTypeScale.sizeCaption,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    if (showDismiss) ...[
                      const SizedBox(width: DeskLinkSpacing.xs),
                      Tooltip(
                        message: '跳过此版本',
                        child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            borderRadius:
                                BorderRadius.circular(DeskLinkRadii.chip),
                            hoverColor: DeskLinkTheme.glassHoverFill(context),
                            onTap: () {
                              unawaited(DeskLinkHaptics.selection());
                              unawaited(effectiveService.skipCurrentVersion());
                            },
                            child: SizedBox(
                              width: 28,
                              height: 28,
                              child: Icon(
                                Icons.close_rounded,
                                size: 16,
                                color: DeskLinkTheme.textMuted(context),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (snapshot.phase == DeskLinkUpdatePhase.downloading) ...[
                  const SizedBox(height: DeskLinkSpacing.sm),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                    child: LinearProgressIndicator(
                      value: snapshot.progress,
                      minHeight: 4,
                      color: accent,
                      backgroundColor: DeskLinkTheme.subtleColor(context),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Design System 2.0 modal dialog handling update inspection, streaming download
/// progress, SHA-256 verification, Windows UAC/folder fallback, Android
/// unknown-sources permission resume, and active-session restart confirmation.
class DeskLinkUpdateDialog extends StatefulWidget {
  final DeskLinkUpdateService service;
  final bool Function()? hasActiveRemoteSession;
  final bool autoTriggerCheckIfIdle;

  const DeskLinkUpdateDialog({
    super.key,
    required this.service,
    this.hasActiveRemoteSession,
    this.autoTriggerCheckIfIdle = true,
  });

  @override
  State<DeskLinkUpdateDialog> createState() => _DeskLinkUpdateDialogState();
}

class _DeskLinkUpdateDialogState extends State<DeskLinkUpdateDialog>
    with WidgetsBindingObserver {
  bool _resumingInstall = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.autoTriggerCheckIfIdle &&
        widget.service.snapshot.phase == DeskLinkUpdatePhase.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.service.snapshot.phase == DeskLinkUpdatePhase.idle) {
          unawaited(widget.service.checkForUpdates(manual: true));
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        !_resumingInstall &&
        widget.service.snapshot.phase ==
            DeskLinkUpdatePhase.needsUnknownSourcesPermission) {
      _resumingInstall = true;
      unawaited(
        widget.service.installDownloadedUpdate().whenComplete(() {
          _resumingInstall = false;
        }),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _handleInstallTap() async {
    final hasActive = widget.hasActiveRemoteSession?.call() ?? false;
    if (hasActive) {
      final confirmed = await showDeskLinkActionConfirmDialog(
        context: context,
        title: '当前有进行中的远程会话',
        message: '安装更新将中断当前的远程控制连接，是否确认立即安装并重启？',
        confirmLabel: '确认安装',
        cancelLabel: '稍后再说',
        destructive: true,
        icon: Icons.warning_amber_rounded,
      );
      if (!confirmed || !mounted) return;
    }
    await widget.service.installDownloadedUpdate();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.service,
      builder: (context, _) {
        final snapshot = widget.service.snapshot;
        final release = snapshot.availableRelease;
        final canDismiss = !snapshot.isBusy && !(release?.mandatory ?? false);

        return DeskLinkDialog(
          title: _dialogTitle(snapshot),
          icon: _dialogIcon(snapshot),
          iconColor: _dialogIconColor(context, snapshot),
          maxWidth: 440,
          onCancel: canDismiss ? () => Navigator.of(context).pop() : null,
          content: _buildBody(context, snapshot),
          actions: _buildActions(context, snapshot),
        );
      },
    );
  }

  String _dialogTitle(DeskLinkUpdateSnapshot snapshot) {
    switch (snapshot.phase) {
      case DeskLinkUpdatePhase.checking:
      case DeskLinkUpdatePhase.idle:
        return '检查更新';
      case DeskLinkUpdatePhase.upToDate:
        return '软件更新';
      case DeskLinkUpdatePhase.available:
        return '发现新版本';
      case DeskLinkUpdatePhase.downloading:
        return '正在下载更新';
      case DeskLinkUpdatePhase.verifying:
        return '正在校验安装包';
      case DeskLinkUpdatePhase.readyToInstall:
        return '更新已就绪';
      case DeskLinkUpdatePhase.installing:
        return '正在安装更新';
      case DeskLinkUpdatePhase.needsUnknownSourcesPermission:
        return '需要开启安装权限';
      case DeskLinkUpdatePhase.error:
        if (snapshot.availableRelease == null) return '检查更新失败';
        if (snapshot.localFilePath != null) return '启动安装失败';
        return snapshot.errorMessage?.contains('校验') == true
            ? '安装包校验失败'
            : '下载更新失败';
    }
  }

  IconData _dialogIcon(DeskLinkUpdateSnapshot snapshot) {
    switch (snapshot.phase) {
      case DeskLinkUpdatePhase.upToDate:
        return Icons.check_circle_outline_rounded;
      case DeskLinkUpdatePhase.error:
        return Icons.error_outline_rounded;
      case DeskLinkUpdatePhase.needsUnknownSourcesPermission:
        return Icons.admin_panel_settings_outlined;
      case DeskLinkUpdatePhase.readyToInstall:
        return Icons.install_desktop_rounded;
      default:
        return Icons.system_update_rounded;
    }
  }

  Color _dialogIconColor(
    BuildContext context,
    DeskLinkUpdateSnapshot snapshot,
  ) {
    switch (snapshot.phase) {
      case DeskLinkUpdatePhase.upToDate:
      case DeskLinkUpdatePhase.readyToInstall:
        return DeskLinkTheme.successAccent(context);
      case DeskLinkUpdatePhase.error:
        return DeskLinkTheme.dangerAccent(context);
      case DeskLinkUpdatePhase.needsUnknownSourcesPermission:
        return DeskLinkTheme.warnAccent(context);
      default:
        return DeskLinkTheme.actionBlue(context);
    }
  }

  Widget _buildBody(
    BuildContext context,
    DeskLinkUpdateSnapshot snapshot,
  ) {
    switch (snapshot.phase) {
      case DeskLinkUpdatePhase.idle:
      case DeskLinkUpdatePhase.checking:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: DeskLinkSpacing.md),
          child: Row(
            children: [
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: DeskLinkTheme.actionBlue(context),
                ),
              ),
              const SizedBox(width: DeskLinkSpacing.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '正在检查新版本...',
                      style: DeskLinkTypeScale.body(
                        context,
                        fontWeight: FontWeight.w500,
                        color: DeskLinkTheme.textPrimary(context),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '当前版本 ${snapshot.currentVersionLabel}',
                      style: DeskLinkTheme.tabular(
                        DeskLinkTypeScale.caption(context),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );

      case DeskLinkUpdatePhase.upToDate:
        return Container(
          padding: const EdgeInsets.all(DeskLinkSpacing.md),
          decoration: BoxDecoration(
            color: DeskLinkTheme.subtleColor(context),
            borderRadius: BorderRadius.circular(DeskLinkRadii.card),
            border: Border.all(color: DeskLinkTheme.hairlineColor(context)),
          ),
          child: Row(
            children: [
              Icon(
                Icons.verified_rounded,
                size: 22,
                color: DeskLinkTheme.successAccent(context),
              ),
              const SizedBox(width: DeskLinkSpacing.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '当前已是最新版本',
                      style: DeskLinkTypeScale.title(context),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '当前版本 ${snapshot.currentVersionLabel}',
                      style: DeskLinkTheme.tabular(
                        DeskLinkTypeScale.caption(context),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );

      case DeskLinkUpdatePhase.available:
        final release = snapshot.availableRelease!;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildVersionHeader(context, snapshot, release),
            const SizedBox(height: DeskLinkSpacing.md),
            _buildReleaseNotesBox(context, release),
          ],
        );

      case DeskLinkUpdatePhase.downloading:
        final release = snapshot.availableRelease!;
        final pct = snapshot.progress == null
            ? null
            : '${(snapshot.progress!.clamp(0.0, 1.0) * 100).round()}%';
        final downloadedText =
            formatDeskLinkByteSize(snapshot.downloadedBytes);
        final totalText = snapshot.totalBytes > 0
            ? formatDeskLinkByteSize(snapshot.totalBytes)
            : '';
        final sizeProgress = totalText.isNotEmpty
            ? '$downloadedText / $totalText'
            : downloadedText;
        final speedText = snapshot.speedBytesPerSec > 0
            ? '${formatDeskLinkByteSize(snapshot.speedBytesPerSec.round())}/s'
            : '';
        final etaText = snapshot.etaSeconds != null && snapshot.etaSeconds! > 0
            ? '剩余 ${_formatEtaSeconds(snapshot.etaSeconds!)}'
            : '';
        final rightDetail = [
          if (speedText.isNotEmpty) speedText,
          if (etaText.isNotEmpty) etaText,
        ].join(' · ');

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildVersionHeader(context, snapshot, release),
            const SizedBox(height: DeskLinkSpacing.lg),
            ClipRRect(
              borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
              child: LinearProgressIndicator(
                value: snapshot.progress,
                minHeight: 8,
                color: DeskLinkTheme.actionBlue(context),
                backgroundColor: DeskLinkTheme.subtleColor(context),
              ),
            ),
            const SizedBox(height: DeskLinkSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: Text(
                    pct == null ? sizeProgress : '$pct · $sizeProgress',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DeskLinkTheme.tabularTextStyle(
                      context,
                      fontSize: DeskLinkTypeScale.sizeCaption,
                      fontWeight: FontWeight.w600,
                      color: DeskLinkTheme.textPrimary(context),
                    ),
                  ),
                ),
                if (rightDetail.isNotEmpty) ...[
                  const SizedBox(width: DeskLinkSpacing.sm),
                  Text(
                    rightDetail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DeskLinkTheme.tabularTextStyle(
                      context,
                      fontSize: DeskLinkTypeScale.sizeCaption,
                      fontWeight: FontWeight.w500,
                      color: DeskLinkTheme.textMuted(context),
                    ),
                  ),
                ],
              ],
            ),
          ],
        );

      case DeskLinkUpdatePhase.verifying:
        final release = snapshot.availableRelease!;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildVersionHeader(context, snapshot, release),
            const SizedBox(height: DeskLinkSpacing.lg),
            Row(
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: DeskLinkTheme.actionBlue(context),
                  ),
                ),
                const SizedBox(width: DeskLinkSpacing.md),
                Expanded(
                  child: Text(
                    '正在校验安装包完整性...',
                    style: DeskLinkTypeScale.body(
                      context,
                      fontWeight: FontWeight.w500,
                      color: DeskLinkTheme.textPrimary(context),
                    ),
                  ),
                ),
              ],
            ),
          ],
        );

      case DeskLinkUpdatePhase.readyToInstall:
        final release = snapshot.availableRelease;
        final isWindows = widget.service.effectivePlatform == 'windows';
        final notice = snapshot.statusMessage?.trim() ?? '';
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (release != null) ...[
              _buildVersionHeader(context, snapshot, release),
              const SizedBox(height: DeskLinkSpacing.md),
            ],
            Container(
              padding: const EdgeInsets.all(DeskLinkSpacing.md),
              decoration: BoxDecoration(
                color: DeskLinkTheme.readyBg(context),
                borderRadius: BorderRadius.circular(DeskLinkRadii.card),
                border: Border.all(
                  color: DeskLinkTheme.successAccent(context).withOpacity(0.30),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.verified_user_outlined,
                    size: 18,
                    color: DeskLinkTheme.successAccent(context),
                  ),
                  const SizedBox(width: DeskLinkSpacing.sm),
                  Expanded(
                    child: Text(
                      isWindows
                          ? (snapshot.isInstalledWindows
                              ? '安装包已校验通过。点击「立即安装」后将请求管理员权限，应用将自动完成升级并重启。'
                              : '安装包已校验通过，点击「立即安装」即可启动新版程序。')
                          : '安装包已校验通过，点击「立即安装」即可调起系统安装界面。',
                      style: DeskLinkTypeScale.body(
                        context,
                        color: DeskLinkTheme.textPrimary(context),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (notice.isNotEmpty) ...[
              const SizedBox(height: DeskLinkSpacing.sm),
              Container(
                padding: const EdgeInsets.all(DeskLinkSpacing.md),
                decoration: BoxDecoration(
                  color: DeskLinkTheme.warnBg(context),
                  borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                  border: Border.all(
                    color: DeskLinkTheme.warnAccent(context).withOpacity(0.32),
                  ),
                ),
                child: Text(
                  notice,
                  style: DeskLinkTypeScale.caption(
                    context,
                    color: DeskLinkTheme.warnAccent(context),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ],
        );

      case DeskLinkUpdatePhase.installing:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: DeskLinkSpacing.md),
          child: Row(
            children: [
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: DeskLinkTheme.actionBlue(context),
                ),
              ),
              const SizedBox(width: DeskLinkSpacing.md),
              Expanded(
                child: Text(
                  widget.service.effectivePlatform == 'windows'
                      ? '正在启动安装程序，请留意系统权限确认提示...'
                      : '正在调起系统应用安装器...',
                  style: DeskLinkTypeScale.body(
                    context,
                    color: DeskLinkTheme.textPrimary(context),
                  ),
                ),
              ),
            ],
          ),
        );

      case DeskLinkUpdatePhase.needsUnknownSourcesPermission:
        return Container(
          padding: const EdgeInsets.all(DeskLinkSpacing.md),
          decoration: BoxDecoration(
            color: DeskLinkTheme.warnBg(context),
            borderRadius: BorderRadius.circular(DeskLinkRadii.card),
            border: Border.all(
              color: DeskLinkTheme.warnAccent(context).withOpacity(0.35),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.security_update_warning_outlined,
                size: 20,
                color: DeskLinkTheme.warnAccent(context),
              ),
              const SizedBox(width: DeskLinkSpacing.sm + 2),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '需要允许安装应用权限',
                      style: DeskLinkTypeScale.title(context),
                    ),
                    const SizedBox(height: DeskLinkSpacing.xs),
                    Text(
                      '请在系统设置中开启“允许安装来自此来源的应用”，授权完成后返回 XX Link 将自动继续安装。',
                      style: DeskLinkTypeScale.body(
                        context,
                        color: DeskLinkTheme.textSecondary(context),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );

      case DeskLinkUpdatePhase.error:
        return DeskLinkErrorCard(
          title: '更新过程遇到问题',
          description: snapshot.errorMessage ?? '检查或下载更新失败，请稍后重试',
        );
    }
  }

  Widget _buildVersionHeader(
    BuildContext context,
    DeskLinkUpdateSnapshot snapshot,
    DeskLinkReleaseInfo release,
  ) {
    final sizeText = formatDeskLinkByteSize(release.fileSize);
    return Wrap(
      spacing: DeskLinkSpacing.sm,
      runSpacing: DeskLinkSpacing.xs + 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          '${snapshot.currentVersionLabel} → v${release.version}',
          style: DeskLinkTheme.tabularTextStyle(
            context,
            fontSize: DeskLinkTypeScale.sizeTitle,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (sizeText.isNotEmpty)
          _VersionBadge(
            label: sizeText,
            color: DeskLinkTheme.textSecondary(context),
            subtle: true,
          ),
        if (release.mandatory)
          _VersionBadge(
            label: '重要更新',
            color: DeskLinkTheme.warnAccent(context),
            subtle: false,
          ),
      ],
    );
  }

  Widget _buildReleaseNotesBox(
    BuildContext context,
    DeskLinkReleaseInfo release,
  ) {
    final notes = release.releaseNotes.trim().isNotEmpty
        ? release.releaseNotes.trim()
        : '优化连接稳定性与使用体验。';
    return Container(
      constraints: const BoxConstraints(maxHeight: 180),
      padding: const EdgeInsets.all(DeskLinkSpacing.md),
      decoration: BoxDecoration(
        color: DeskLinkTheme.subtleColor(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(
          color: DeskLinkTheme.hairlineColor(context),
          width: 1.0,
        ),
      ),
      child: Scrollbar(
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '更新内容',
                style: DeskLinkTypeScale.caption(
                  context,
                  fontWeight: FontWeight.w600,
                  color: DeskLinkTheme.textMuted(context),
                ),
              ),
              const SizedBox(height: DeskLinkSpacing.xs + 2),
              Text(
                notes,
                style: DeskLinkTypeScale.body(
                  context,
                  color: DeskLinkTheme.textSecondary(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildActions(
    BuildContext context,
    DeskLinkUpdateSnapshot snapshot,
  ) {
    final isWindows = widget.service.effectivePlatform == 'windows';
    final release = snapshot.availableRelease;

    switch (snapshot.phase) {
      case DeskLinkUpdatePhase.idle:
      case DeskLinkUpdatePhase.checking:
        return [
          DeskLinkButton(
            variant: DeskLinkButtonVariant.secondary,
            height: 36,
            onPressed: () => Navigator.of(context).pop(),
            label: '后台检查',
          ),
        ];

      case DeskLinkUpdatePhase.upToDate:
        return [
          DeskLinkButton(
            variant: DeskLinkButtonVariant.secondary,
            height: 36,
            onPressed: () =>
                unawaited(widget.service.checkForUpdates(manual: true)),
            label: '重新检查',
          ),
          DeskLinkButton(
            variant: DeskLinkButtonVariant.primary,
            height: 36,
            onPressed: () => Navigator.of(context).pop(),
            label: '知道了',
          ),
        ];

      case DeskLinkUpdatePhase.available:
        return [
          if (!(release?.mandatory ?? false)) ...[
            DeskLinkButton(
              variant: DeskLinkButtonVariant.ghost,
              height: 36,
              onPressed: () async {
                await widget.service.skipCurrentVersion();
                if (context.mounted) Navigator.of(context).pop();
              },
              label: '跳过此版本',
            ),
            DeskLinkButton(
              variant: DeskLinkButtonVariant.secondary,
              height: 36,
              onPressed: () => Navigator.of(context).pop(),
              label: '稍后再说',
            ),
          ],
          DeskLinkButton(
            variant: DeskLinkButtonVariant.primary,
            height: 36,
            onPressed: () => unawaited(widget.service.downloadUpdate()),
            label: '立即更新',
          ),
        ];

      case DeskLinkUpdatePhase.downloading:
        return [
          DeskLinkButton(
            variant: DeskLinkButtonVariant.secondary,
            height: 36,
            onPressed: () => unawaited(widget.service.cancelDownload()),
            label: '取消下载',
          ),
        ];

      case DeskLinkUpdatePhase.verifying:
        return const <Widget>[];

      case DeskLinkUpdatePhase.readyToInstall:
        return [
          if (isWindows &&
              (snapshot.localFilePath?.trim().isNotEmpty ?? false))
            DeskLinkButton(
              variant: DeskLinkButtonVariant.ghost,
              height: 36,
              onPressed: () =>
                  unawaited(widget.service.openDownloadedFolder()),
              label: '打开所在目录',
            ),
          if (!(release?.mandatory ?? false))
            DeskLinkButton(
              variant: DeskLinkButtonVariant.secondary,
              height: 36,
              onPressed: () => Navigator.of(context).pop(),
              label: '稍后安装',
            ),
          DeskLinkButton(
            variant: DeskLinkButtonVariant.primary,
            height: 36,
            onPressed: () => unawaited(_handleInstallTap()),
            label: '立即安装',
          ),
        ];

      case DeskLinkUpdatePhase.installing:
        return [
          if (isWindows &&
              (snapshot.localFilePath?.trim().isNotEmpty ?? false))
            DeskLinkButton(
              variant: DeskLinkButtonVariant.secondary,
              height: 36,
              onPressed: () =>
                  unawaited(widget.service.openDownloadedFolder()),
              label: '打开所在目录',
            ),
        ];

      case DeskLinkUpdatePhase.needsUnknownSourcesPermission:
        return [
          if (!(release?.mandatory ?? false))
            DeskLinkButton(
              variant: DeskLinkButtonVariant.secondary,
              height: 36,
              onPressed: () => Navigator.of(context).pop(),
              label: '取消',
            ),
          DeskLinkButton(
            variant: DeskLinkButtonVariant.primary,
            height: 36,
            onPressed: () =>
                unawaited(widget.service.openUnknownSourcesSettings()),
            label: '前往设置授权',
          ),
        ];

      case DeskLinkUpdatePhase.error:
        final hasLocalFile =
            snapshot.localFilePath?.trim().isNotEmpty ?? false;
        return [
          if (isWindows && hasLocalFile)
            DeskLinkButton(
              variant: DeskLinkButtonVariant.ghost,
              height: 36,
              onPressed: () =>
                  unawaited(widget.service.openDownloadedFolder()),
              label: '打开所在目录',
            ),
          DeskLinkButton(
            variant: DeskLinkButtonVariant.secondary,
            height: 36,
            onPressed: () => Navigator.of(context).pop(),
            label: '关闭',
          ),
          DeskLinkButton(
            variant: DeskLinkButtonVariant.primary,
            height: 36,
            onPressed: () {
              if (release == null) {
                unawaited(widget.service.checkForUpdates(manual: true));
              } else if (hasLocalFile) {
                unawaited(_handleInstallTap());
              } else {
                unawaited(widget.service.downloadUpdate());
              }
            },
            label: '重试',
          ),
        ];
    }
  }
}

class _VersionBadge extends StatelessWidget {
  final String label;
  final Color color;
  final bool subtle;

  const _VersionBadge({
    required this.label,
    required this.color,
    required this.subtle,
  });

  @override
  Widget build(BuildContext context) {
    final bg = subtle
        ? DeskLinkTheme.cardColor(context)
        : color.withOpacity(DeskLinkTheme.isDark(context) ? 0.18 : 0.12);
    final border = subtle
        ? DeskLinkTheme.borderColor(context)
        : color.withOpacity(0.35);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
        border: Border.all(color: border, width: 1.0),
      ),
      child: Text(
        label,
        style: DeskLinkTheme.tabularTextStyle(
          context,
          fontSize: DeskLinkTypeScale.sizeMicro,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// Formats a byte size cleanly for user-facing version/progress indicators.
String formatDeskLinkByteSize(int bytes) {
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String _formatEtaSeconds(int seconds) {
  if (seconds < 60) return '$seconds 秒';
  final mins = seconds ~/ 60;
  final secs = seconds % 60;
  if (mins < 60) {
    return secs > 0 ? '$mins 分 $secs 秒' : '$mins 分钟';
  }
  final hours = mins ~/ 60;
  final remMins = mins % 60;
  return remMins > 0 ? '$hours 小时 $remMins 分' : '$hours 小时';
}
