import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_breadcrumb/flutter_breadcrumb.dart';
import 'package:flutter_hbb/desklink/desklink_components.dart';
import 'package:flutter_hbb/desklink/desklink_glass.dart';
import 'package:flutter_hbb/desklink/desklink_motion.dart';
import 'package:flutter_hbb/desklink/desklink_skeleton.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../common/widgets/dialog.dart';
import '../../consts.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../utils/android_documents.dart';

@visibleForTesting
void disposeFileManagerSession({
  required FileModel model,
  required FFI ffi,
  required int? expectedGeneration,
  required UniqueKey wakelockKey,
  void Function(UniqueKey key)? disableWakelock,
}) {
  final releaseWakelock = disableWakelock ?? WakelockManager.disable;
  if (expectedGeneration == null ||
      ffi.sessionGeneration == expectedGeneration) {
    model.jobController.clear();
    model.close().whenComplete(() {
      ffi.close(expectedGeneration: expectedGeneration);
      if (expectedGeneration == null ||
          ffi.sessionGeneration == expectedGeneration) {
        ffi.dialogManager.dismissAll();
      }
      releaseWakelock(wakelockKey);
    });
  } else {
    releaseWakelock(wakelockKey);
  }
}

class FileManagerPage extends StatefulWidget {
  FileManagerPage(
      {Key? key,
      required this.id,
      this.loginMethod = '',
      this.password,
      this.isSharedPassword,
      this.forceRelay})
      : super(key: key);
  final String id;
  final String loginMethod;
  final String? password;
  final bool? isSharedPassword;
  final bool? forceRelay;

  @override
  State<StatefulWidget> createState() => _FileManagerPageState();
}

enum SelectMode { local, remote, none }

extension SelectModeEq on SelectMode {
  bool eq(bool? currentIsLocal) {
    if (currentIsLocal == null) {
      return false;
    }
    if (currentIsLocal) {
      return this == SelectMode.local;
    } else {
      return this == SelectMode.remote;
    }
  }
}

extension SelectModeExt on Rx<SelectMode> {
  void toggle(bool currentIsLocal) {
    switch (value) {
      case SelectMode.local:
        value = SelectMode.none;
        break;
      case SelectMode.remote:
        value = SelectMode.none;
        break;
      case SelectMode.none:
        if (currentIsLocal) {
          value = SelectMode.local;
        } else {
          value = SelectMode.remote;
        }
        break;
    }
  }
}

class _FileManagerPageState extends State<FileManagerPage> {
  final model = gFFI.fileModel;
  final selectMode = SelectMode.none.obs;
  final _jobDrawerExpanded = false.obs;

  var showLocal = true;

  FileController get currentFileController =>
      showLocal ? model.localController : model.remoteController;
  FileDirectory get currentDir => currentFileController.directory.value;
  DirectoryOptions get currentOptions => currentFileController.options.value;
  final _uniqueKey = UniqueKey();

  Future<T> _runAndroidDocumentPicker<T>(Future<T> Function() action) async {
    gFFI.ffiModel.beginAndroidDocumentPicker();
    try {
      return await action();
    } finally {
      gFFI.ffiModel.endAndroidDocumentPicker();
    }
  }

  Future<bool?> _showOverwriteConfirmDialog(String destination) {
    return showDeskLinkDialog<bool?>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => DeskLinkDialog(
        title: translate('Overwrite'),
        icon: Icons.warning_amber_rounded,
        iconColor: DeskLinkTheme.warnAccent(ctx),
        onCancel: () => Navigator.of(ctx).pop(false),
        onSubmit: () => Navigator.of(ctx).pop(true),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              translate('This file exists, skip or overwrite this file?'),
              style: DeskLinkTypeScale.body(
                ctx,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: DeskLinkSpacing.sm),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(DeskLinkSpacing.sm),
              decoration: BoxDecoration(
                color: DeskLinkTheme.subtleColor(ctx),
                borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
                border: Border.all(color: DeskLinkTheme.hairlineColor(ctx)),
              ),
              child: Text(
                destination,
                style: DeskLinkTheme.tabularTextStyle(
                  ctx,
                  fontSize: DeskLinkTypeScale.sizeCaption,
                  fontWeight: FontWeight.w400,
                  color: DeskLinkTheme.textSecondary(ctx),
                ),
              ),
            ),
          ],
        ),
        actions: [
          DeskLinkButton(
            variant: DeskLinkButtonVariant.ghost,
            height: 36,
            onPressed: () => Navigator.of(ctx).pop(false),
            label: translate('Cancel'),
          ),
          DeskLinkButton(
            variant: DeskLinkButtonVariant.secondary,
            height: 36,
            onPressed: () => Navigator.of(ctx).pop(null),
            label: translate('Skip'),
          ),
          DeskLinkButton(
            variant: DeskLinkButtonVariant.primary,
            height: 36,
            onPressed: () => Navigator.of(ctx).pop(true),
            label: translate('Overwrite'),
          ),
        ],
      ),
    );
  }

  Future<void> _importFiles() async {
    var imported = 0;
    var failed = false;
    final importController = currentFileController;
    final importDirectory = currentDir.path;
    final importIsWindows = currentOptions.isWindows;
    try {
      final selectedFiles = await _runAndroidDocumentPicker(() =>
          gFFI.invokeMethodWithResult<List<dynamic>>(
              AndroidChannel.kPickImportFiles));
      if (!mounted || selectedFiles == null || selectedFiles.isEmpty) return;

      for (final selected in selectedFiles) {
        final uri = (selected as Map<dynamic, dynamic>)['uri'] as String?;
        final selectedName = selected['name'] as String?;
        final name = selectedName?.replaceAll('\\', '/').split('/').last;
        if (uri == null ||
            name == null ||
            !PathUtil.validName(name, importIsWindows)) {
          failed = true;
          continue;
        }
        final destination =
            PathUtil.join(importDirectory, name, importIsWindows);
        var overwrite = false;
        final exists = await File(destination).exists();
        if (!mounted) return;
        if (exists) {
          final overwriteResult = await _showOverwriteConfirmDialog(destination);
          if (!mounted) return;
          if (overwriteResult == false) break;
          if (overwriteResult != true) continue;
          overwrite = true;
        }
        try {
          final success = await gFFI.invokeMethod(
              AndroidChannel.kImportFile,
              {'uri': uri, 'path': destination, 'overwrite': overwrite});
          if (!mounted) return;
          if (success == true) {
            imported++;
          } else {
            failed = true;
          }
        } catch (e) {
          failed = true;
          debugPrint('Failed to import $name: $e');
        }
      }
    } catch (e) {
      failed = true;
      debugPrint('Failed to select files for import: $e');
    }
    if (!mounted) return;
    await importController.refresh();
    if (!mounted) return;
    if (failed) {
      showToast(translate('Failed'));
    } else if (imported > 0) {
      showToast(translate('Successful'));
    }
  }

  Future<void> _changeLocalStorage({required bool workspace}) async {
    try {
      final path = workspace
          ? await AndroidDocuments.workspace()
          : (await AndroidDocuments.selectFolder())?['path'] as String?;
      if (path == null || !mounted) return;
      final previousHome = model.localController.homePath;
      model.localController.homePath = path;
      try {
        final opened =
            await model.localController.openDirectory(path, isBack: true);
        if (!mounted) return;
        if (opened) {
          model.localController.history.clear();
        } else {
          model.localController.homePath = previousHome;
        }
      } catch (_) {
        if (mounted) {
          model.localController.homePath = previousHome;
        }
        rethrow;
      }
    } catch (error) {
      if (!mounted) return;
      showToast(error.toString());
    }
  }

  Future<void> _exportFile(Entry entry) async {
    try {
      final exported = await _runAndroidDocumentPicker(() => gFFI
          .invokeMethod(AndroidChannel.kExportFile, {'path': entry.path}));
      if (!mounted) return;
      if (exported == true) {
        showToast(translate('Successful'));
      }
    } catch (e) {
      debugPrint('Failed to export ${entry.name}: $e');
      if (!mounted) return;
      showToast(translate('Failed'));
    }
  }

  Future<void> _importFolder() async {
    final importController = currentFileController;
    final importDirectory = currentDir.path;
    final importIsWindows = currentOptions.isWindows;
    try {
      final picked = await _runAndroidDocumentPicker(() =>
          gFFI.invokeMethodWithResult<Map<dynamic, dynamic>>(
              AndroidChannel.kPickImportDirectory));
      if (!mounted || picked == null || picked.isEmpty) return;
      final uri = picked['uri'] as String?;
      final name =
          (picked['name'] as String?)?.replaceAll('\\', '/').split('/').last;
      if (uri == null ||
          name == null ||
          name == '.' ||
          name == '..' ||
          !PathUtil.validName(name, importIsWindows)) {
        showToast(translate('Failed'));
        return;
      }
      final destination = PathUtil.join(importDirectory, name, importIsWindows);
      final destinationType = await FileSystemEntity.type(destination);
      if (!mounted) return;
      var overwrite = false;
      if (destinationType == FileSystemEntityType.directory) {
        final overwriteResult = await _showOverwriteConfirmDialog(destination);
        if (!mounted || overwriteResult != true) return;
        overwrite = true;
      } else if (destinationType != FileSystemEntityType.notFound) {
        showToast(translate('Failed'));
        return;
      }
      final success = await gFFI.invokeMethod(AndroidChannel.kImportDirectory,
          {'uri': uri, 'path': destination, 'overwrite': overwrite});
      if (!mounted) return;
      if (success == true) {
        showToast(translate('Successful'));
      } else {
        showToast(translate('Failed'));
      }
    } catch (e) {
      debugPrint('Failed to import folder: $e');
      if (!mounted) return;
      showToast(translate('Failed'));
    }
    if (!mounted) return;
    await importController.refresh();
  }

  Future<void> _exportItems(SelectedItems items) async {
    await _exportPaths(items.items.map((e) => e.path));
  }

  Future<void> _exportLogs() async {
    final String home;
    try {
      home = await AndroidDocuments.workspace();
      if (!mounted) return;
    } catch (error) {
      if (!mounted) return;
      showToast(error.toString());
      return;
    }
    final appDir = PathUtil.join(home, appName, false);
    final paths = [
      PathUtil.join(appDir, 'Logs', false),
      PathUtil.join(appDir, 'ScreenRecord', false),
    ].where((p) => File(p).existsSync() || Directory(p).existsSync()).toList();
    await _exportPaths(paths, includeDocumentLogs: true);
  }

  Future<void> _exportPaths(Iterable<String> paths,
      {bool includeDocumentLogs = false}) async {
    try {
      final result = await _runAndroidDocumentPicker(() => gFFI
              .invokeMethodWithResult<Map<dynamic, dynamic>>(
                  AndroidChannel.kExportFiles, {
            'paths': paths.toList(),
            if (includeDocumentLogs) 'documentLogs': true,
          }));
      if (!mounted || result == null) return;
      final exported = result['exported'] as int? ?? 0;
      final failed = result['failed'] as int? ?? 0;
      if (includeDocumentLogs && exported > 0 && failed > 0) {
        showToast('${translate('Successful')}: $exported, '
            '${translate('Failed')}: $failed');
      } else if (failed > 0 || (includeDocumentLogs && exported == 0)) {
        showToast(translate('Failed'));
      } else if (exported > 0) {
        showToast(translate('Successful'));
      }
    } catch (e) {
      debugPrint('Failed to export paths: $e');
      if (!mounted) return;
      showToast(translate('Failed'));
    }
  }

  int? _sessionGeneration;

  @override
  void initState() {
    super.initState();
    gFFI.start(widget.id,
        isFileTransfer: true,
        loginMethod: widget.loginMethod,
        password: widget.password,
        isSharedPassword: widget.isSharedPassword,
        forceRelay: widget.forceRelay);
    _sessionGeneration = gFFI.sessionGeneration;
    if (isAndroid) {
      unawaited(gFFI.invokeMethod("enable_soft_keyboard", true));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          (_sessionGeneration != null &&
              gFFI.sessionGeneration != _sessionGeneration)) {
        return;
      }
      gFFI.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);
    });
    gFFI.ffiModel.updateEventListener(gFFI.sessionId, widget.id);
    WakelockManager.enable(_uniqueKey);
  }

  @override
  void dispose() {
    _jobDrawerExpanded.close();
    disposeFileManagerSession(
      model: model,
      ffi: gFFI,
      expectedGeneration: _sessionGeneration,
      wakelockKey: _uniqueKey,
    );
    super.dispose();
  }

  Future<void> _showCreateFolderDialog() async {
    await showDeskLinkDialog<void>(
      context: context,
      builder: (ctx) => _CreateFolderDialog(
        isWindows: currentFileController.options.value.isWindows,
        onCancel: () => Navigator.of(ctx).pop(),
        onCreate: (folderName) {
          currentFileController.createDir(
            PathUtil.join(
              currentDir.path,
              folderName,
              currentOptions.isWindows,
            ),
          );
          Navigator.of(ctx).pop();
        },
      ),
    );
  }

  Future<void> _showPageActionsSheet(BuildContext context) async {
    final path = currentDir.path;
    final hasValidDir = path.isNotEmpty && path != "/";
    final canLocalDirOps = showLocal && path.isNotEmpty;

    await showDeskLinkBottomSheet<void>(
      context: context,
      builder: (sheetCtx) => DeskLinkBottomSheet(
        title: showLocal ? translate("Local") : translate("Remote"),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isAndroid && showLocal) ...[
                DeskLinkSheetActionTile(
                  icon: Icons.storage_outlined,
                  title: 'XX Link 存储',
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    _changeLocalStorage(workspace: true);
                  },
                ),
                DeskLinkSheetActionTile(
                  icon: Icons.folder_open_outlined,
                  title: '${translate('Other folders')}…',
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    _changeLocalStorage(workspace: false);
                  },
                ),
                Divider(
                  height: 1,
                  thickness: 1,
                  color: DeskLinkTheme.hairlineColor(sheetCtx),
                ),
              ],
              DeskLinkSheetActionTile(
                icon: Icons.refresh_rounded,
                title: translate("Refresh File"),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  currentFileController.refresh();
                },
              ),
              if (isAndroid && !AndroidDocuments.isPath(path))
                DeskLinkSheetActionTile(
                  icon: Icons.add_to_drive_rounded,
                  title: translate("Add"),
                  enabled: canLocalDirOps,
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    _importFiles();
                  },
                ),
              if (isAndroid && !AndroidDocuments.isPath(path))
                DeskLinkSheetActionTile(
                  icon: Icons.create_new_folder_outlined,
                  title: translate("Import Folder"),
                  enabled: canLocalDirOps,
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    _importFolder();
                  },
                ),
              if (isAndroid)
                DeskLinkSheetActionTile(
                  icon: Icons.article_outlined,
                  title: translate("Export Logs"),
                  enabled: canLocalDirOps,
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    _exportLogs();
                  },
                ),
              Divider(
                height: 1,
                thickness: 1,
                color: DeskLinkTheme.hairlineColor(sheetCtx),
              ),
              DeskLinkSheetActionTile(
                icon: Icons.checklist_rounded,
                title: translate("Multi Select"),
                enabled: hasValidDir,
                selected: selectMode.value != SelectMode.none,
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  model.localController.selectedItems.clear();
                  model.remoteController.selectedItems.clear();
                  selectMode.toggle(showLocal);
                  setState(() {});
                },
              ),
              DeskLinkSheetActionTile(
                icon: Icons.create_new_folder_rounded,
                title: translate("Create Folder"),
                enabled: hasValidDir,
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  _showCreateFolderDialog();
                },
              ),
              DeskLinkSheetActionTile(
                icon: currentOptions.showHidden
                    ? Icons.visibility_rounded
                    : Icons.visibility_off_outlined,
                title: translate("Show Hidden Files"),
                enabled: hasValidDir,
                selected: currentOptions.showHidden,
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  currentFileController.toggleShowHidden();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textPrimary = DeskLinkTheme.textPrimary(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (selectMode.value != SelectMode.none) {
          selectMode.value = SelectMode.none;
          setState(() {});
        } else if (currentFileController.history.isNotEmpty) {
          currentFileController.goBack();
        } else {
          clientClose(gFFI.sessionId, gFFI);
        }
      },
      child: Scaffold(
        backgroundColor: DeskLinkTheme.windowBg(context),
        appBar: AppBar(
          backgroundColor: DeskLinkTheme.cardColor(context),
          foregroundColor: textPrimary,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(
              height: 1,
              thickness: 1,
              color: DeskLinkTheme.hairlineColor(context),
            ),
          ),
          leading: IconButton(
            tooltip: translate('Close'),
            icon: Icon(Icons.close_rounded, color: textPrimary),
            onPressed: () => clientClose(gFFI.sessionId, gFFI),
          ),
          centerTitle: true,
          title: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: LiquidSegmentedControl<bool>(
              height: 36,
              value: showLocal,
              options: [
                LiquidSegmentOption(
                  value: true,
                  label: translate("Local"),
                  icon: Icons.phone_android_rounded,
                ),
                LiquidSegmentOption(
                  value: false,
                  label: translate("Remote"),
                  icon: Icons.desktop_windows_rounded,
                ),
              ],
              onChanged: (nextIsLocal) {
                if (nextIsLocal != showLocal) {
                  unawaited(DeskLinkHaptics.selection());
                  setState(() => showLocal = nextIsLocal);
                }
              },
            ),
          ),
          actions: [
            IconButton(
              tooltip: translate('More'),
              icon: Icon(Icons.more_vert_rounded, color: textPrimary),
              onPressed: () => _showPageActionsSheet(context),
            ),
          ],
        ),
        body: showLocal
            ? FileManagerView(
                key: const ValueKey(true),
                controller: model.localController,
                selectMode: selectMode,
              )
            : FileManagerView(
                key: const ValueKey(false),
                controller: model.remoteController,
                selectMode: selectMode,
              ),
        bottomSheet: bottomSheet(),
      ),
    );
  }

  String _formatEta(JobProgress job) {
    if (job.state != JobState.inProgress ||
        job.speed <= 0 ||
        job.totalSize <= 0 ||
        job.finishedSize >= job.totalSize) {
      return '--:--';
    }
    final remaining = job.totalSize - job.finishedSize;
    final seconds = (remaining / job.speed).ceil();
    if (seconds < 60) {
      return '00:${seconds.toString().padLeft(2, '0')}';
    }
    final minutes = seconds ~/ 60;
    final remSec = seconds % 60;
    if (minutes < 60) {
      return '${minutes.toString().padLeft(2, '0')}:${remSec.toString().padLeft(2, '0')}';
    }
    final hours = minutes ~/ 60;
    final remMin = minutes % 60;
    return '${hours}h ${remMin.toString().padLeft(2, '0')}m';
  }

  void _retryTransferJob(JobProgress item) {
    if (item.type != JobType.transfer) return;
    final sourceController =
        item.isRemoteToLocal ? model.remoteController : model.localController;
    final targetData = sourceController.getOtherSideDirectoryData();
    if (targetData.directory.path.isEmpty) {
      showToast(translate('Failed'));
      return;
    }
    final existing = sourceController.directory.value.entries
        .firstWhereOrNull((e) => e.path == item.jobName);
    final retryEntry = existing ??
        (Entry()
          ..path = item.jobName
          ..name = item.fileName.isNotEmpty
              ? item.fileName
              : item.jobName.split(RegExp(r'[/\\]')).last
          ..size = item.totalSize
          ..entryType = item.fileCount > 1 ? 1 : 4);
    model.jobController.jobTable.removeWhere((j) => j.id == item.id);
    final items = SelectedItems(isLocal: sourceController.isLocal)
      ..add(retryEntry);
    unawaited(sourceController.sendFiles(items, targetData));
  }

  Future<void> _confirmCancelAllActiveJobs() async {
    final jobTable = model.jobController.jobTable;
    final activeJobs = jobTable
        .where((j) =>
            j.state == JobState.inProgress ||
            j.state == JobState.paused ||
            j.state == JobState.none)
        .toList(growable: false);
    if (activeJobs.isEmpty) return;
    final confirmed = await showDeskLinkActionConfirmDialog(
      context: context,
      title: translate('Cancel'),
      message: '确定要取消全部 ${activeJobs.length} 个进行中的传输任务吗？',
      confirmLabel: translate('OK'),
      cancelLabel: translate('Cancel'),
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    final activeIds = activeJobs.map((j) => j.id).toSet();
    jobTable.removeWhere((j) => activeIds.contains(j.id));
    for (final job in activeJobs) {
      unawaited(model.jobController.cancelJob(job.id));
    }
  }

  Future<void> _showJobsBottomSheet(BuildContext context) async {
    await showDeskLinkBottomSheet<void>(
      context: context,
      builder: (sheetCtx) => Obx(() {
        final jobs = model.jobController.jobTable;
        final hasFinished = jobs.any(
          (j) => j.state == JobState.done || j.state == JobState.error,
        );
        final hasActive = jobs.any(
          (j) =>
              j.state == JobState.inProgress ||
              j.state == JobState.paused ||
              j.state == JobState.none,
        );
        return DeskLinkBottomSheet(
          title: translate('Transfer file'),
          maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.72,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasFinished)
                DeskLinkButton(
                  variant: DeskLinkButtonVariant.ghost,
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  label: translate('Clear'),
                  onPressed: () {
                    jobs.removeWhere((j) =>
                        j.state == JobState.done || j.state == JobState.error);
                  },
                ),
              if (hasActive)
                DeskLinkButton(
                  variant: DeskLinkButtonVariant.ghost,
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  label: translate('Cancel'),
                  onPressed: () {
                    Navigator.of(sheetCtx).pop();
                    _confirmCancelAllActiveJobs();
                  },
                ),
            ],
          ),
          child: jobs.isEmpty
              ? DeskLinkEmptyState(
                  icon: Icons.swap_vert_rounded,
                  title: translate('No transfers in progress'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: DeskLinkSpacing.lg,
                    vertical: DeskLinkSpacing.xxl,
                  ),
                )
              : ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: DeskLinkSpacing.lg,
                    vertical: DeskLinkSpacing.sm,
                  ),
                  itemCount: jobs.length,
                  separatorBuilder: (_, __) => Divider(
                    height: 1,
                    thickness: 1,
                    color: DeskLinkTheme.hairlineColor(sheetCtx),
                  ),
                  itemBuilder: (itemCtx, index) =>
                      _buildMobileJobItem(itemCtx, jobs[index]),
                ),
        );
      }),
    );
  }

  Widget _buildMobileJobItem(BuildContext context, JobProgress job) {
    final isDark = DeskLinkTheme.isDark(context);
    final accent = DeskLinkTheme.actionBlue(context);
    final Color badgeColor;
    final IconData badgeIcon;
    if (job.type == JobType.deleteDir || job.type == JobType.deleteFile) {
      badgeColor = DeskLinkTheme.dangerAccent(context);
      badgeIcon = Icons.delete_outline_rounded;
    } else if (job.state == JobState.error) {
      badgeColor = DeskLinkTheme.dangerAccent(context);
      badgeIcon = Icons.error_outline_rounded;
    } else if (job.state == JobState.done) {
      badgeColor = DeskLinkTheme.onlineColor;
      badgeIcon = Icons.check_circle_outline_rounded;
    } else if (job.isRemoteToLocal) {
      badgeColor = accent;
      badgeIcon = Icons.download_rounded;
    } else {
      badgeColor = accent;
      badgeIcon = Icons.upload_rounded;
    }

    final displayName = job.fileName.isNotEmpty ? job.fileName : job.jobName;
    final showProgress = job.type == JobType.transfer &&
        (job.state == JobState.inProgress || job.state == JobState.paused);
    final statusLine = job.state == JobState.inProgress
        ? '${job.percentText} · ${readableFileSize(job.speed)}/s · ETA ${_formatEta(job)}'
        : (job.err.isNotEmpty && job.state == JobState.error
            ? '${job.getStatus()} · ${job.err}'
            : job.getStatus());

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: DeskLinkSpacing.sm),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: badgeColor.withOpacity(isDark ? 0.18 : 0.12),
              borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
            ),
            alignment: Alignment.center,
            child: Icon(badgeIcon, size: 18, color: badgeColor),
          ),
          const SizedBox(width: DeskLinkSpacing.md),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DeskLinkTypeScale.body(
                    context,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  statusLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DeskLinkTheme.tabularTextStyle(
                    context,
                    fontSize: DeskLinkTypeScale.sizeCaption,
                    fontWeight: FontWeight.w400,
                    color: job.state == JobState.error
                        ? DeskLinkTheme.dangerAccent(context)
                        : DeskLinkTheme.textMuted(context),
                  ),
                ),
                if (showProgress) ...[
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                    child: LinearProgressIndicator(
                      value: job.percent.clamp(0.0, 1.0),
                      minHeight: 4,
                      backgroundColor: DeskLinkTheme.subtleColor(context),
                      valueColor: AlwaysStoppedAnimation<Color>(accent),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (job.state == JobState.paused)
            IconButton(
              tooltip: translate('Resume'),
              icon: Icon(Icons.play_arrow_rounded, color: accent),
              onPressed: () => model.jobController.resumeJob(job.id),
            ),
          if (job.state == JobState.error && job.type == JobType.transfer)
            IconButton(
              tooltip: translate('Retry'),
              icon: Icon(Icons.refresh_rounded, color: accent),
              onPressed: () => _retryTransferJob(job),
            ),
          IconButton(
            tooltip: (job.state == JobState.inProgress ||
                    job.state == JobState.paused ||
                    job.state == JobState.none)
                ? translate('Cancel')
                : translate('Delete'),
            icon: Icon(
              Icons.close_rounded,
              size: 19,
              color: DeskLinkTheme.textMuted(context),
            ),
            onPressed: () {
              model.jobController.jobTable.removeWhere((j) => j.id == job.id);
              if (job.state == JobState.inProgress ||
                  job.state == JobState.paused ||
                  job.state == JobState.none) {
                unawaited(model.jobController.cancelJob(job.id));
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildCollapsibleJobDrawer(
    BuildContext context,
    RxList<JobProgress> jobTable,
  ) {
    final activeJob = jobTable
            .firstWhereOrNull((job) => job.state == JobState.inProgress) ??
        jobTable.last;
    final expanded = _jobDrawerExpanded.value;
    final isDark = DeskLinkTheme.isDark(context);
    final accent = DeskLinkTheme.actionBlue(context);
    final textPrimary = DeskLinkTheme.textPrimary(context);
    final textMuted = DeskLinkTheme.textMuted(context);

    final String headerTitle;
    final String headerSubtitle;
    final IconData leadingIcon;
    final Color leadingColor;

    switch (activeJob.state) {
      case JobState.inProgress:
        headerTitle = activeJob.fileName.isNotEmpty
            ? activeJob.fileName
            : translate("Transfer file");
        headerSubtitle =
            "${activeJob.percentText} · ${readableFileSize(activeJob.speed)}/s · ETA ${_formatEta(activeJob)}";
        leadingIcon = activeJob.isRemoteToLocal
            ? Icons.download_rounded
            : Icons.upload_rounded;
        leadingColor = accent;
        break;
      case JobState.paused:
        headerTitle = activeJob.fileName.isNotEmpty
            ? activeJob.fileName
            : translate("Waiting");
        headerSubtitle = "${activeJob.percentText} · ${translate("Waiting")}";
        leadingIcon = Icons.pause_circle_outline_rounded;
        leadingColor = DeskLinkTheme.warnAccent(context);
        break;
      case JobState.done:
        headerTitle = "${translate("Successful")}!";
        headerSubtitle = activeJob.display();
        leadingIcon = Icons.check_circle_outline_rounded;
        leadingColor = DeskLinkTheme.onlineColor;
        break;
      case JobState.error:
        headerTitle = "${translate("Error")}!";
        headerSubtitle = activeJob.err.isNotEmpty
            ? activeJob.err
            : activeJob.fileName;
        leadingIcon = Icons.error_outline_rounded;
        leadingColor = DeskLinkTheme.dangerAccent(context);
        break;
      case JobState.none:
        headerTitle = translate("Waiting");
        headerSubtitle = "${jobTable.length} ${translate("items")}";
        leadingIcon = Icons.hourglass_top_rounded;
        leadingColor = textMuted;
        break;
    }

    return Container(
      decoration: BoxDecoration(
        color: DeskLinkTheme.elevatedColor(context),
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(DeskLinkRadii.sheetTop),
        ),
        border: Border(
          top: BorderSide(color: DeskLinkTheme.borderColor(context), width: 1),
          left: BorderSide(color: DeskLinkTheme.borderColor(context), width: 1),
          right:
              BorderSide(color: DeskLinkTheme.borderColor(context), width: 1),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(DeskLinkRadii.sheetTop),
              ),
              onTap: () {
                unawaited(DeskLinkHaptics.selection());
                _jobDrawerExpanded.value = !expanded;
              },
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  DeskLinkSpacing.lg,
                  DeskLinkSpacing.sm,
                  DeskLinkSpacing.sm,
                  DeskLinkSpacing.sm,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: leadingColor
                                .withOpacity(isDark ? 0.18 : 0.12),
                            borderRadius:
                                BorderRadius.circular(DeskLinkRadii.chip),
                          ),
                          alignment: Alignment.center,
                          child: Icon(leadingIcon, size: 18, color: leadingColor),
                        ),
                        const SizedBox(width: DeskLinkSpacing.md),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      headerTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: DeskLinkTypeScale.title(
                                        context,
                                        color: textPrimary,
                                      ),
                                    ),
                                  ),
                                  if (jobTable.length > 1) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color:
                                            DeskLinkTheme.subtleColor(context),
                                        borderRadius: BorderRadius.circular(
                                            DeskLinkRadii.pill),
                                      ),
                                      child: Text(
                                        '${jobTable.length}',
                                        style: DeskLinkTheme.tabularTextStyle(
                                          context,
                                          fontSize: DeskLinkTypeScale.sizeMicro,
                                          fontWeight: FontWeight.w600,
                                          color: DeskLinkTheme.textSecondary(
                                              context),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              if (headerSubtitle.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  headerSubtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: DeskLinkTheme.tabularTextStyle(
                                    context,
                                    fontSize: DeskLinkTypeScale.sizeCaption,
                                    fontWeight: FontWeight.w400,
                                    color: textMuted,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: translate('More'),
                          icon: Icon(
                            Icons.open_in_full_rounded,
                            size: 18,
                            color: DeskLinkTheme.textSecondary(context),
                          ),
                          onPressed: () => _showJobsBottomSheet(context),
                        ),
                        IconButton(
                          tooltip: expanded ? '收起' : '展开',
                          icon: Icon(
                            expanded
                                ? Icons.keyboard_arrow_down_rounded
                                : Icons.keyboard_arrow_up_rounded,
                            color: DeskLinkTheme.textSecondary(context),
                          ),
                          onPressed: () {
                            unawaited(DeskLinkHaptics.selection());
                            _jobDrawerExpanded.value = !expanded;
                          },
                        ),
                        IconButton(
                          tooltip: translate('Cancel'),
                          icon: Icon(
                            Icons.close_rounded,
                            size: 20,
                            color: textMuted,
                          ),
                          onPressed: () {
                            for (final job in jobTable) {
                              if (job.state == JobState.inProgress ||
                                  job.state == JobState.paused) {
                                unawaited(model.jobController.cancelJob(job.id));
                              }
                            }
                            jobTable.clear();
                          },
                        ),
                      ],
                    ),
                    if (activeJob.state == JobState.inProgress &&
                        activeJob.type == JobType.transfer) ...[
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                        child: LinearProgressIndicator(
                          value: activeJob.percent.clamp(0.0, 1.0),
                          minHeight: 3.5,
                          backgroundColor: DeskLinkTheme.subtleColor(context),
                          valueColor: AlwaysStoppedAnimation<Color>(accent),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            AnimatedSize(
              duration: DeskLinkMotion.effectiveDuration(
                context,
                DeskLinkMotion.standard,
              ),
              curve: DeskLinkMotion.easeOut,
              alignment: Alignment.topCenter,
              child: !expanded
                  ? const SizedBox.shrink()
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Divider(
                          height: 1,
                          thickness: 1,
                          color: DeskLinkTheme.hairlineColor(context),
                        ),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 200),
                          child: ListView.separated(
                            shrinkWrap: true,
                            padding: const EdgeInsets.symmetric(
                              horizontal: DeskLinkSpacing.lg,
                              vertical: DeskLinkSpacing.xs,
                            ),
                            itemCount: jobTable.length,
                            separatorBuilder: (_, __) => Divider(
                              height: 1,
                              thickness: 1,
                              color: DeskLinkTheme.hairlineColor(context),
                            ),
                            itemBuilder: (itemCtx, idx) =>
                                _buildMobileJobItem(itemCtx, jobTable[idx]),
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

  Widget? bottomSheet() {
    return Obx(() {
      final selectedItems = getActiveSelectedItems();
      final jobTable = model.jobController.jobTable;

      final localLabel = selectedItems == null
          ? ""
          : " [${selectedItems.isLocal ? translate("Local") : translate("Remote")}]";
      if (selectMode.value != SelectMode.none) {
        final selectedItemsLen =
            "${selectedItems?.items.length ?? 0} ${translate("items")}";
        if (selectedItems == null ||
            selectedItems.items.isEmpty ||
            selectMode.value.eq(showLocal)) {
          return BottomSheetBody(
            leading: Icon(
              Icons.check_circle_outline_rounded,
              color: DeskLinkTheme.actionBlue(context),
            ),
            title: translate("Selected"),
            text: selectedItemsLen + localLabel,
            onCanceled: () {
              selectedItems?.items.clear();
              selectMode.value = SelectMode.none;
              setState(() {});
            },
            actions: [
              if (isAndroid &&
                  !AndroidDocuments.isPath(currentDir.path) &&
                  selectedItems != null &&
                  selectedItems.isLocal &&
                  selectedItems.items.isNotEmpty) ...[
                if (selectedItems.items.length == 1 &&
                    selectedItems.items.single.isFile)
                  IconButton(
                    tooltip: translate("Save as"),
                    icon: const Icon(Icons.save_alt_rounded),
                    onPressed: () => _exportFile(selectedItems.items.single),
                  )
                else
                  IconButton(
                    tooltip: translate("Export"),
                    icon: const Icon(Icons.drive_folder_upload_rounded),
                    onPressed: () => _exportItems(selectedItems),
                  ),
              ],
              IconButton(
                icon: const Icon(Icons.compare_arrows_rounded),
                onPressed: () => setState(() => showLocal = !showLocal),
              ),
              IconButton(
                icon: Icon(
                  Icons.delete_outline_rounded,
                  color: selectedItems != null
                      ? DeskLinkTheme.dangerAccent(context)
                      : null,
                ),
                onPressed: selectedItems != null
                    ? () async {
                        if (selectedItems.items.isNotEmpty) {
                          await currentFileController
                              .removeAction(selectedItems);
                          if (!mounted) return;
                          selectedItems.items.clear();
                          selectMode.value = SelectMode.none;
                        }
                      }
                    : null,
              ),
            ],
          );
        } else {
          return BottomSheetBody(
            leading: Icon(
              Icons.input_rounded,
              color: DeskLinkTheme.actionBlue(context),
            ),
            title: translate("Paste here?"),
            text: selectedItemsLen + localLabel,
            onCanceled: () {
              selectedItems.items.clear();
              selectMode.value = SelectMode.none;
              setState(() {});
            },
            actions: [
              IconButton(
                icon: const Icon(Icons.compare_arrows_rounded),
                onPressed: () => setState(() => showLocal = !showLocal),
              ),
              IconButton(
                icon: Icon(
                  Icons.paste_rounded,
                  color: DeskLinkTheme.actionBlue(context),
                ),
                onPressed: () {
                  selectMode.value = SelectMode.none;
                  final otherSide = showLocal
                      ? model.remoteController
                      : model.localController;
                  final thisSideData = DirectoryData(currentDir, currentOptions);
                  otherSide.sendFiles(selectedItems, thisSideData);
                  selectedItems.items.clear();
                  selectMode.value = SelectMode.none;
                },
              ),
            ],
          );
        }
      }

      if (jobTable.isEmpty) {
        return const Offstage();
      }

      return _buildCollapsibleJobDrawer(context, jobTable);
    });
  }

  SelectedItems? getActiveSelectedItems() {
    final localSelectedItems = model.localController.selectedItems;
    final remoteSelectedItems = model.remoteController.selectedItems;

    if (localSelectedItems.items.isNotEmpty &&
        remoteSelectedItems.items.isNotEmpty) {
      debugPrint("Wrong SelectedItems state, reset");
      localSelectedItems.clear();
      remoteSelectedItems.clear();
    }

    if (localSelectedItems.items.isEmpty && remoteSelectedItems.items.isEmpty) {
      return null;
    }

    if (localSelectedItems.items.length > remoteSelectedItems.items.length) {
      return localSelectedItems;
    } else {
      return remoteSelectedItems;
    }
  }
}

class FileManagerView extends StatefulWidget {
  final FileController controller;
  final Rx<SelectMode> selectMode;

  const FileManagerView({
    super.key,
    required this.controller,
    required this.selectMode,
  });

  @override
  State<StatefulWidget> createState() => _FileManagerViewState();
}

class _FileManagerViewState extends State<FileManagerView> {
  final _listScrollController = ScrollController();
  final _breadCrumbScroller = ScrollController();
  late final ascending = Rx<bool>(controller.sortAscending);
  StreamSubscription? _directorySubscription;

  bool get isLocal => widget.controller.isLocal;
  FileController get controller => widget.controller;
  SelectedItems get _selectedItems => widget.controller.selectedItems;

  @override
  void initState() {
    super.initState();
    _directorySubscription =
        controller.directory.listen((e) => breadCrumbScrollToEnd());
  }

  @override
  void dispose() {
    _directorySubscription?.cancel();
    _directorySubscription = null;
    ascending.close();
    _listScrollController.dispose();
    _breadCrumbScroller.dispose();
    super.dispose();
  }

  Future<void> _showRenameDialog(BuildContext context, Entry entry) async {
    await showDeskLinkDialog<void>(
      context: context,
      builder: (ctx) => _MobileRenameEntryDialog(
        entry: entry,
        isWindows: controller.options.value.isWindows,
        existingNames: controller.directory.value.entries
            .map((e) => e.name)
            .toSet(),
        onRename: (newName) async {
          await bind.sessionRenameFile(
            sessionId: controller.sessionId,
            actId: JobController.jobID.next(),
            path: entry.path,
            newName: newName,
            isRemote: !isLocal,
          );
        },
      ),
    );
  }

  Future<void> _showPropertiesDialog(BuildContext context, Entry entry) async {
    final sizeText =
        entry.isFile ? readableFileSize(entry.size.toDouble()) : '--';
    final modifiedText = entry.isDrive
        ? '--'
        : entry.lastModified().toString().replaceAll(".000", "");
    final typeText = entry.isDrive
        ? 'Drive'
        : (entry.isDirectory ? 'Folder' : 'File');
    await showDeskLinkDialog<void>(
      context: context,
      builder: (ctx) => DeskLinkDialog(
        title: translate('Properties'),
        icon: Icons.info_outline_rounded,
        onCancel: () => Navigator.of(ctx).pop(),
        onSubmit: () => Navigator.of(ctx).pop(),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _propertyRow(ctx, translate('Name'), entry.name),
            const SizedBox(height: DeskLinkSpacing.sm),
            _propertyRow(ctx, translate('Type'), typeText),
            const SizedBox(height: DeskLinkSpacing.sm),
            _propertyRow(ctx, translate('Size'), sizeText, tabular: true),
            const SizedBox(height: DeskLinkSpacing.sm),
            _propertyRow(
                ctx, translate('Modified'), modifiedText, tabular: true),
            const SizedBox(height: DeskLinkSpacing.sm),
            _propertyRow(
              ctx,
              'Path',
              AndroidDocuments.displayPath(entry.path),
              tabular: true,
            ),
          ],
        ),
        actions: [
          DeskLinkButton(
            variant: DeskLinkButtonVariant.primary,
            height: 36,
            onPressed: () => Navigator.of(ctx).pop(),
            label: translate('OK'),
          ),
        ],
      ),
    );
  }

  Widget _propertyRow(
    BuildContext context,
    String label,
    String value, {
    bool tabular = false,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 84,
          child: Text(
            label,
            style: DeskLinkTypeScale.caption(context),
          ),
        ),
        const SizedBox(width: DeskLinkSpacing.sm),
        Expanded(
          child: Text(
            value,
            style: tabular
                ? DeskLinkTheme.tabularTextStyle(
                    context,
                    fontSize: DeskLinkTypeScale.sizeCaption,
                    fontWeight: FontWeight.w500,
                    color: DeskLinkTheme.textPrimary(context),
                  )
                : DeskLinkTypeScale.body(
                    context,
                    color: DeskLinkTheme.textPrimary(context),
                  ),
          ),
        ),
      ],
    );
  }

  Future<void> _showEntryActionsSheet(BuildContext context, Entry entry) async {
    final canRename = !entry.isDrive &&
        versionCmp(gFFI.ffiModel.pi.version, "1.3.0") >= 0;
    await showDeskLinkBottomSheet<void>(
      context: context,
      builder: (sheetCtx) => DeskLinkBottomSheet(
        title: entry.name,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DeskLinkSheetActionTile(
              icon: Icons.checklist_rounded,
              title: translate("Multi Select"),
              onTap: () {
                Navigator.of(sheetCtx).pop();
                _selectedItems.clear();
                widget.selectMode.toggle(isLocal);
                setState(() {});
              },
            ),
            if (canRename)
              DeskLinkSheetActionTile(
                icon: Icons.drive_file_rename_outline_rounded,
                title: translate("Rename"),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  _showRenameDialog(context, entry);
                },
              ),
            DeskLinkSheetActionTile(
              icon: Icons.info_outline_rounded,
              title: translate("Properties"),
              enabled: entry.path.isNotEmpty,
              onTap: () {
                Navigator.of(sheetCtx).pop();
                _showPropertiesDialog(context, entry);
              },
            ),
            Divider(
              height: 1,
              thickness: 1,
              color: DeskLinkTheme.hairlineColor(sheetCtx),
            ),
            DeskLinkSheetActionTile(
              icon: Icons.delete_outline_rounded,
              title: translate("Delete"),
              destructive: true,
              onTap: () {
                Navigator.of(sheetCtx).pop();
                final items = SelectedItems(isLocal: isLocal);
                items.add(entry);
                controller.removeAction(items);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showSortSheet(BuildContext context) async {
    final selectedSort = await showDeskLinkBottomSheet<SortBy>(
      context: context,
      builder: (sheetCtx) => DeskLinkBottomSheet(
        title: translate("Sort by"),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in SortBy.values)
              DeskLinkSheetActionTile(
                icon: controller.sortBy.value == e
                    ? (controller.sortAscending
                        ? Icons.arrow_upward_rounded
                        : Icons.arrow_downward_rounded)
                    : Icons.sort_rounded,
                title: translate(e.toString()),
                selected: controller.sortBy.value == e,
                onTap: () => Navigator.of(sheetCtx).pop(e),
              ),
          ],
        ),
      ),
    );
    if (selectedSort == null || !mounted) return;
    if (controller.sortBy.value == selectedSort) {
      ascending.value = !controller.sortAscending;
    } else {
      ascending.value = true;
    }
    controller.changeSortStyle(selectedSort, ascending: ascending.value);
  }

  Widget _buildEntryIconBadge(BuildContext context, Entry entry) {
    final isDark = DeskLinkTheme.isDark(context);
    if (entry.isDrive) {
      return Container(
        width: 40,
        height: 40,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: DeskLinkTheme.subtleColor(context),
          borderRadius: BorderRadius.circular(DeskLinkRadii.control),
          border: Border.all(
            color: DeskLinkTheme.hairlineColor(context),
            width: 1.0,
          ),
        ),
        child: Image(
          image: iconHardDrive,
          fit: BoxFit.scaleDown,
          color: DeskLinkTheme.textSecondary(context),
        ),
      );
    }

    final badge = _resolveMobileFileTypeBadge(context, entry);
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: badge.color.withOpacity(isDark ? 0.18 : 0.12),
        borderRadius: BorderRadius.circular(DeskLinkRadii.control),
      ),
      alignment: Alignment.center,
      child: Icon(badge.icon, size: 20, color: badge.color),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        headTools(),
        Expanded(
          child: Obx(() {
            final fd = controller.directory.value;
            final entries = fd.entries;
            if (fd.path.isEmpty && entries.isEmpty) {
              return Padding(
                padding: const EdgeInsets.all(DeskLinkSpacing.md),
                child: SingleChildScrollView(
                  child: DeskLinkFileListSkeleton(animate: !isTest),
                ),
              );
            }
            if (entries.isEmpty) {
              return Center(
                child: SingleChildScrollView(
                  child: DeskLinkEmptyState(
                    icon: Icons.folder_open_rounded,
                    title: translate('Empty Directory'),
                    description: AndroidDocuments.displayPath(fd.path),
                    actionLabel: translate('Refresh File'),
                    onAction: () => controller.refresh(),
                  ),
                ),
              );
            }
            return ListView.builder(
              controller: _listScrollController,
              padding: const EdgeInsets.fromLTRB(
                DeskLinkSpacing.md,
                DeskLinkSpacing.sm,
                DeskLinkSpacing.md,
                DeskLinkSpacing.sm,
              ),
              itemCount: entries.length + 1,
              itemBuilder: (context, index) {
                if (index >= entries.length) {
                  return listTail();
                }
                final entry = entries[index];
                var selected = false;
                if (widget.selectMode.value != SelectMode.none) {
                  selected = _selectedItems.items.contains(entry);
                }

                final sizeStr =
                    entry.isFile ? readableFileSize(entry.size.toDouble()) : "";
                final modifiedStr = entry.isDrive
                    ? ""
                    : entry.lastModified().toString().replaceAll(".000", "");
                final metaStr = [
                  if (modifiedStr.isNotEmpty) modifiedStr,
                  if (sizeStr.isNotEmpty) sizeStr,
                ].join('  ·  ');

                final showCheckBox = widget.selectMode.value != SelectMode.none &&
                    widget.selectMode.value
                        .eq(controller.selectedItems.isLocal);

                return Padding(
                  padding: const EdgeInsets.only(bottom: DeskLinkSpacing.sm),
                  child: DeskLinkPressScale(
                    child: Container(
                      decoration: BoxDecoration(
                        color: selected
                            ? DeskLinkTheme.selectedRowBg(context)
                            : DeskLinkTheme.cardColor(context),
                        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
                        border: Border.all(
                          color: selected
                              ? DeskLinkTheme.actionBlue(context)
                                  .withOpacity(0.55)
                              : DeskLinkTheme.borderColor(context),
                          width: 1.0,
                        ),
                      ),
                      child: Material(
                        type: MaterialType.transparency,
                        child: InkWell(
                          borderRadius:
                              BorderRadius.circular(DeskLinkRadii.card),
                          hoverColor: DeskLinkTheme.glassHoverFill(context),
                          onTap: () {
                            if (showCheckBox) {
                              unawaited(DeskLinkHaptics.selection());
                              if (selected) {
                                _selectedItems.remove(entry);
                              } else {
                                _selectedItems.add(entry);
                              }
                              setState(() {});
                              return;
                            }
                            if (entry.isDirectory || entry.isDrive) {
                              unawaited(DeskLinkHaptics.selection());
                              controller.openDirectory(entry.path);
                            }
                          },
                          onLongPress: entry.isDrive
                              ? null
                              : () {
                                  unawaited(DeskLinkHaptics.medium());
                                  _selectedItems.clear();
                                  widget.selectMode.toggle(isLocal);
                                  if (widget.selectMode.value !=
                                      SelectMode.none) {
                                    _selectedItems.add(entry);
                                  }
                                  setState(() {});
                                },
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(
                              DeskLinkSpacing.md,
                              10,
                              DeskLinkSpacing.xs,
                              10,
                            ),
                            child: Row(
                              children: [
                                _buildEntryIconBadge(context, entry),
                                const SizedBox(width: DeskLinkSpacing.md),
                                Expanded(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        entry.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: DeskLinkTypeScale.title(
                                          context,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      if (!entry.isDrive &&
                                          metaStr.isNotEmpty) ...[
                                        const SizedBox(height: 3),
                                        Text(
                                          metaStr,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: DeskLinkTheme.tabularTextStyle(
                                            context,
                                            fontSize:
                                                DeskLinkTypeScale.sizeCaption,
                                            fontWeight: FontWeight.w400,
                                            color:
                                                DeskLinkTheme.textMuted(context),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                if (!entry.isDrive)
                                  showCheckBox
                                      ? Checkbox(
                                          value: selected,
                                          activeColor:
                                              DeskLinkTheme.actionBlue(context),
                                          onChanged: (v) {
                                            if (v == null) return;
                                            if (v && !selected) {
                                              _selectedItems.add(entry);
                                            } else if (!v && selected) {
                                              _selectedItems.remove(entry);
                                            }
                                            setState(() {});
                                          },
                                        )
                                      : IconButton(
                                          tooltip: translate('More'),
                                          icon: Icon(
                                            Icons.more_vert_rounded,
                                            color: DeskLinkTheme.textSecondary(
                                                context),
                                          ),
                                          onPressed: () =>
                                              _showEntryActionsSheet(
                                                  context, entry),
                                        ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            );
          }),
        ),
      ],
    );
  }

  void breadCrumbScrollToEnd() {
    if (isTest) return;
    Future.delayed(const Duration(milliseconds: 200), () {
      if (!mounted) return;
      if (_breadCrumbScroller.hasClients) {
        _breadCrumbScroller.animateTo(
          _breadCrumbScroller.position.maxScrollExtent,
          duration: DeskLinkMotion.standard,
          curve: DeskLinkMotion.easeOut,
        );
      }
    });
  }

  Widget headTools() => Container(
        decoration: BoxDecoration(
          color: DeskLinkTheme.cardColor(context),
          border: Border(
            bottom: BorderSide(
              color: DeskLinkTheme.hairlineColor(context),
              width: 1.0,
            ),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(
          DeskLinkSpacing.md,
          DeskLinkSpacing.sm,
          DeskLinkSpacing.xs,
          DeskLinkSpacing.sm,
        ),
        child: Row(
          children: [
            Expanded(
              child: Obx(() {
                final home = controller.options.value.home;
                final isWindows = controller.options.value.isWindows;
                return BreadCrumb(
                  items: getPathBreadCrumbItems(
                    controller.shortPath,
                    isWindows,
                    () => controller.goToHomeDirectory(),
                    (list) {
                      var path = "";
                      if (home.startsWith(list[0])) {
                        for (var item in list) {
                          path = PathUtil.join(path, item, isWindows);
                        }
                      } else {
                        path += home;
                        for (var item in list) {
                          path = PathUtil.join(path, item, isWindows);
                        }
                      }
                      controller.openDirectory(path);
                    },
                  ),
                  divider: Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: DeskLinkTheme.textMuted(context),
                  ),
                  overflow: ScrollableOverflow(controller: _breadCrumbScroller),
                );
              }),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: translate('Back'),
                  icon: Icon(
                    Icons.arrow_back_rounded,
                    size: 20,
                    color: DeskLinkTheme.textSecondary(context),
                  ),
                  onPressed: controller.goBack,
                ),
                IconButton(
                  tooltip: translate('Parent directory'),
                  icon: Icon(
                    Icons.arrow_upward_rounded,
                    size: 20,
                    color: DeskLinkTheme.textSecondary(context),
                  ),
                  onPressed: controller.goToParentDirectory,
                ),
                IconButton(
                  tooltip: translate('Sort by'),
                  icon: Icon(
                    Icons.sort_rounded,
                    size: 20,
                    color: DeskLinkTheme.textSecondary(context),
                  ),
                  onPressed: () => _showSortSheet(context),
                ),
              ],
            ),
          ],
        ),
      );

  Widget listTail() => Obx(() => Padding(
        padding: const EdgeInsets.fromLTRB(
          DeskLinkSpacing.lg,
          DeskLinkSpacing.sm,
          DeskLinkSpacing.lg,
          96,
        ),
        child: Column(
          children: [
            Text(
              AndroidDocuments.displayPath(controller.directory.value.path),
              textAlign: TextAlign.center,
              style: DeskLinkTypeScale.caption(context),
            ),
            const SizedBox(height: 4),
            Text(
              "${translate("Total")}: ${controller.directory.value.entries.length} ${translate("items")}",
              style: DeskLinkTheme.tabularTextStyle(
                context,
                fontSize: DeskLinkTypeScale.sizeCaption,
                fontWeight: FontWeight.w500,
                color: DeskLinkTheme.textMuted(context),
              ),
            ),
          ],
        ),
      ));

  Widget _buildBreadChip({
    required Widget child,
    required bool isCurrent,
    required VoidCallback onTap,
  }) {
    return DeskLinkPressScale(
      child: Material(
        color: isCurrent
            ? DeskLinkTheme.accentSoftBg(context)
            : DeskLinkTheme.subtleColor(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
        child: InkWell(
          borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            child: child,
          ),
        ),
      ),
    );
  }

  List<BreadCrumbItem> getPathBreadCrumbItems(String shortPath, bool isWindows,
      void Function() onHome, void Function(List<String>) onPressed) {
    final list = PathUtil.split(shortPath, isWindows);
    final breadCrumbList = [
      BreadCrumbItem(
        content: _buildBreadChip(
          isCurrent: list.isEmpty,
          onTap: onHome,
          child: Icon(
            Icons.home_rounded,
            size: 16,
            color: list.isEmpty
                ? DeskLinkTheme.actionBlue(context)
                : DeskLinkTheme.textSecondary(context),
          ),
        ),
      ),
    ];
    breadCrumbList.addAll(
      list.asMap().entries.map((e) {
        final isCurrent = e.key == list.length - 1;
        return BreadCrumbItem(
          content: _buildBreadChip(
            isCurrent: isCurrent,
            onTap: () => onPressed(list.sublist(0, e.key + 1)),
            child: Text(
              e.value,
              style: DeskLinkTypeScale.caption(
                context,
                fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w500,
                color: isCurrent
                    ? DeskLinkTheme.actionBlue(context)
                    : DeskLinkTheme.textSecondary(context),
              ),
            ),
          ),
        );
      }),
    );
    return breadCrumbList;
  }
}

class BottomSheetBody extends StatelessWidget {
  const BottomSheetBody({
    super.key,
    required this.leading,
    required this.title,
    required this.text,
    this.onCanceled,
    this.actions,
  });

  final Widget leading;
  final String title;
  final String text;
  final VoidCallback? onCanceled;
  final List<IconButton>? actions;

  @override
  BottomSheet build(BuildContext context) {
    final surfaceColor = DeskLinkTheme.elevatedColor(context);
    final borderColor = DeskLinkTheme.borderColor(context);
    final foregroundColor = DeskLinkTheme.textPrimary(context);
    final subtitleColor = DeskLinkTheme.textMuted(context);
    final effectiveActions = <Widget>[
      ...?actions,
      IconButton(
        icon: const Icon(Icons.cancel_outlined),
        onPressed: onCanceled,
      ),
    ];
    return BottomSheet(
      backgroundColor: Colors.transparent,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(DeskLinkRadii.sheetTop)),
      ),
      builder: (BuildContext context) {
        return SafeArea(
          top: false,
          child: Container(
            constraints: const BoxConstraints(minHeight: 68),
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
              color: surfaceColor,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(DeskLinkRadii.sheetTop),
              ),
              border: Border(
                top: BorderSide(color: borderColor, width: 1.0),
                left: BorderSide(color: borderColor, width: 1.0),
                right: BorderSide(color: borderColor, width: 1.0),
              ),
            ),
            child: IconTheme.merge(
              data: IconThemeData(color: foregroundColor),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          leading,
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: DeskLinkTypeScale.title(
                                    context,
                                    color: foregroundColor,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  text,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: DeskLinkTheme.tabularTextStyle(
                                    context,
                                    fontSize: DeskLinkTypeScale.sizeCaption,
                                    fontWeight: FontWeight.w400,
                                    color: subtitleColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: effectiveActions,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
      onClosing: () {},
      enableDrag: false,
    );
  }
}

class _CreateFolderDialog extends StatefulWidget {
  const _CreateFolderDialog({
    required this.isWindows,
    required this.onCancel,
    required this.onCreate,
  });

  final bool isWindows;
  final VoidCallback onCancel;
  final ValueChanged<String> onCreate;

  @override
  State<_CreateFolderDialog> createState() => _CreateFolderDialogState();
}

class _CreateFolderDialogState extends State<_CreateFolderDialog> {
  final TextEditingController _nameController = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _submit() {
    final folderName = _nameController.text.trim();
    if (folderName.isEmpty) {
      setState(() => _errorText = translate("Can not be empty"));
      return;
    }
    if (!PathUtil.validName(folderName, widget.isWindows)) {
      setState(() => _errorText = translate("Invalid folder name"));
      return;
    }
    widget.onCreate(folderName);
  }

  @override
  Widget build(BuildContext context) {
    return DeskLinkDialog(
      title: translate("Create Folder"),
      icon: Icons.create_new_folder_rounded,
      onCancel: widget.onCancel,
      onSubmit: _submit,
      content: TextField(
        controller: _nameController,
        autofocus: true,
        style: DeskLinkTypeScale.body(context),
        decoration: DeskLinkInputDecoration.of(
          context,
          labelText: translate("Please enter the folder name"),
          errorText: _errorText,
        ),
        onChanged: (_) {
          if (_errorText != null) {
            setState(() => _errorText = null);
          }
        },
        onSubmitted: (_) => _submit(),
      ).workaroundFreezeLinuxMint(),
      actions: [
        DeskLinkButton(
          variant: DeskLinkButtonVariant.secondary,
          height: 36,
          onPressed: widget.onCancel,
          label: translate("Cancel"),
        ),
        DeskLinkButton(
          variant: DeskLinkButtonVariant.primary,
          height: 36,
          onPressed: _submit,
          label: translate("OK"),
        ),
      ],
    );
  }
}

class _MobileRenameEntryDialog extends StatefulWidget {
  final Entry entry;
  final bool isWindows;
  final Set<String> existingNames;
  final Future<void> Function(String newName) onRename;

  const _MobileRenameEntryDialog({
    required this.entry,
    required this.isWindows,
    required this.existingNames,
    required this.onRename,
  });

  @override
  State<_MobileRenameEntryDialog> createState() =>
      _MobileRenameEntryDialogState();
}

class _MobileRenameEntryDialogState extends State<_MobileRenameEntryDialog> {
  late final TextEditingController _controller;
  String? _errorText;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.entry.name);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final newName = _controller.text;
    if (newName.isEmpty || newName == widget.entry.name) {
      Navigator.of(context).pop();
      return;
    }
    if (widget.existingNames.contains(newName)) {
      setState(() => _errorText = translate('Already exists'));
      return;
    }
    if (!PathUtil.validName(newName, widget.isWindows)) {
      setState(() {
        _errorText = widget.entry.isDirectory
            ? translate('Invalid folder name')
            : translate('Invalid file name');
      });
      return;
    }
    setState(() => _submitting = true);
    try {
      await widget.onRename(newName);
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return DeskLinkDialog(
      title: translate('Rename'),
      icon: Icons.drive_file_rename_outline_rounded,
      onCancel: () => Navigator.of(context).pop(),
      onSubmit: _submit,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.entry.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DeskLinkTypeScale.caption(context),
          ),
          const SizedBox(height: DeskLinkSpacing.sm),
          TextField(
            controller: _controller,
            autofocus: true,
            style: DeskLinkTypeScale.body(context),
            decoration: DeskLinkInputDecoration.of(
              context,
              labelText: translate('Rename'),
              errorText: _errorText,
            ),
            onChanged: (_) {
              if (_errorText != null) {
                setState(() => _errorText = null);
              }
            },
            onSubmitted: (_) => _submit(),
          ).workaroundFreezeLinuxMint(),
        ],
      ),
      actions: [
        DeskLinkButton(
          variant: DeskLinkButtonVariant.secondary,
          height: 36,
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          label: translate('Cancel'),
        ),
        DeskLinkButton(
          variant: DeskLinkButtonVariant.primary,
          height: 36,
          loading: _submitting,
          onPressed: _submit,
          label: translate('OK'),
        ),
      ],
    );
  }
}

class _MobileFileTypeBadge {
  final IconData icon;
  final Color color;
  const _MobileFileTypeBadge(this.icon, this.color);
}

_MobileFileTypeBadge _resolveMobileFileTypeBadge(
    BuildContext context, Entry entry) {
  if (entry.isDirectory) {
    return const _MobileFileTypeBadge(Icons.folder_rounded, Color(0xFFF59E0B));
  }
  final name = entry.name.toLowerCase();
  final dot = name.lastIndexOf('.');
  final ext = (dot > 0 && dot < name.length - 1) ? name.substring(dot + 1) : '';
  switch (ext) {
    case 'png':
    case 'jpg':
    case 'jpeg':
    case 'gif':
    case 'webp':
    case 'svg':
    case 'bmp':
    case 'ico':
    case 'heic':
    case 'avif':
    case 'tiff':
      return const _MobileFileTypeBadge(Icons.image_rounded, Color(0xFF10B981));
    case 'mp4':
    case 'mkv':
    case 'avi':
    case 'mov':
    case 'wmv':
    case 'flv':
    case 'webm':
    case 'm4v':
      return const _MobileFileTypeBadge(Icons.movie_rounded, Color(0xFF8B5CF6));
    case 'mp3':
    case 'wav':
    case 'flac':
    case 'aac':
    case 'ogg':
    case 'm4a':
      return const _MobileFileTypeBadge(
          Icons.audiotrack_rounded, Color(0xFFEC4899));
    case 'pdf':
    case 'doc':
    case 'docx':
    case 'xls':
    case 'xlsx':
    case 'ppt':
    case 'pptx':
    case 'txt':
    case 'md':
    case 'csv':
    case 'rtf':
    case 'odt':
    case 'ods':
    case 'odp':
    case 'epub':
      return _MobileFileTypeBadge(
          Icons.description_rounded, DeskLinkTheme.actionBlue(context));
    case 'zip':
    case 'rar':
    case '7z':
    case 'tar':
    case 'gz':
    case 'bz2':
    case 'xz':
    case 'tgz':
    case 'zst':
    case 'iso':
      return const _MobileFileTypeBadge(
          Icons.folder_zip_rounded, Color(0xFFF97316));
    case 'dart':
    case 'rs':
    case 'py':
    case 'js':
    case 'ts':
    case 'tsx':
    case 'jsx':
    case 'java':
    case 'kt':
    case 'kts':
    case 'c':
    case 'cpp':
    case 'h':
    case 'hpp':
    case 'cs':
    case 'go':
    case 'rb':
    case 'php':
    case 'swift':
    case 'sh':
    case 'bash':
    case 'ps1':
    case 'bat':
    case 'json':
    case 'yaml':
    case 'yml':
    case 'toml':
    case 'xml':
    case 'html':
    case 'css':
    case 'scss':
    case 'sql':
    case 'ini':
    case 'conf':
    case 'env':
      return const _MobileFileTypeBadge(Icons.code_rounded, Color(0xFF06B6D4));
    default:
      return _MobileFileTypeBadge(
        Icons.insert_drive_file_rounded,
        DeskLinkTheme.textSecondary(context),
      );
  }
}
