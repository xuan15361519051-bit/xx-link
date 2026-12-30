import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:extended_text/extended_text.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_breadcrumb/flutter_breadcrumb.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/desklink/desklink_components.dart';
import 'package:flutter_hbb/desklink/desklink_motion.dart';
import 'package:flutter_hbb/desklink/desklink_skeleton.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desktop/widgets/dragable_divider.dart';
import 'package:flutter_hbb/desktop/widgets/list_search_action_listener.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:get/get.dart';
import 'package:flutter_hbb/web/dummy.dart'
    if (dart.library.html) 'package:flutter_hbb/web/web_unique.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../desktop/widgets/material_mod_popup_menu.dart' as mod_menu;
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../widgets/popup_menu.dart';

const double _kDesktopFileRowHeight = 36.0;
const double _kDesktopHeaderHeight = 32.0;

/// status of location bar
enum LocationStatus {
  /// normal bread crumb bar
  bread,

  /// show path text field
  pathLocation,

  /// show file search bar text field
  fileSearchBar
}

/// The status of currently focused scope of the mouse
enum MouseFocusScope {
  /// Mouse is in local field.
  local,

  /// Mouse is in remote field.
  remote,

  /// Mouse is not in local field, remote neither.
  none
}

class FileManagerPage extends StatefulWidget {
  FileManagerPage(
      {Key? key,
      required this.id,
      required this.password,
      this.loginMethod = '',
      required this.isSharedPassword,
      this.tabController,
      this.connToken,
      this.forceRelay})
      : super(key: key);
  final String id;
  final String? password;
  final String loginMethod;
  final bool? isSharedPassword;
  final bool? forceRelay;
  final String? connToken;
  final DesktopTabController? tabController;
  final SimpleWrapper<State<FileManagerPage>?> _lastState = SimpleWrapper(null);

  FFI get ffi => (_lastState.value! as _FileManagerPageState)._ffi;

  @override
  State<StatefulWidget> createState() {
    final state = _FileManagerPageState();
    _lastState.value = state;
    return state;
  }
}

class _FileManagerPageState extends State<FileManagerPage>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  final _mouseFocusScope = Rx<MouseFocusScope>(MouseFocusScope.none);

  final _dropMaskVisible = false.obs;
  final _overlayKeyState = OverlayKeyState();
  final _uniqueKey = UniqueKey();
  final _taskScrollController = ScrollController();
  bool _tasksExpanded = true;

  late FFI _ffi;

  FileModel get model => _ffi.fileModel;
  JobController get jobController => model.jobController;

  @override
  void initState() {
    super.initState();
    _ffi = FFI(null);
    _ffi.start(widget.id,
        isFileTransfer: true,
        password: widget.password,
        loginMethod: widget.loginMethod,
        isSharedPassword: widget.isSharedPassword,
        connToken: widget.connToken,
        forceRelay: widget.forceRelay);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _ffi.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);
    });
    Get.put<FFI>(_ffi, tag: 'ft_${widget.id}');
    WakelockManager.enable(_uniqueKey);
    if (isWeb) {
      _ffi.ffiModel.updateEventListener(_ffi.sessionId, widget.id);
    }
    debugPrint("File manager page init success with id ${widget.id}");
    _ffi.dialogManager.setOverlayState(_overlayKeyState);
    // Call onSelected in post frame callback, since we cannot guarantee that the callback will not call setState.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.tabController?.onSelected?.call(widget.id);
    });
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _taskScrollController.dispose();
    model.close().whenComplete(() {
      _ffi.close();
      _ffi.dialogManager.dismissAll();
      WakelockManager.disable(_uniqueKey);
      Get.delete<FFI>(tag: 'ft_${widget.id}');
    });
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      jobController.jobTable.refresh();
    }
  }

  Widget _wrapPopScope(Widget child) {
    if (isWeb) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          clientClose(_ffi.sessionId, _ffi);
        },
        child: child,
      );
    } else {
      return child;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Overlay(key: _overlayKeyState.key, initialEntries: [
      OverlayEntry(builder: (_) {
        return _wrapPopScope(
          Scaffold(
            backgroundColor: DeskLinkTheme.windowBg(context),
            body: Padding(
              padding: const EdgeInsets.all(DeskLinkSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!isWeb) ...[
                          Expanded(
                            child: dropArea(
                              FileManagerView(
                                model.localController,
                                _ffi,
                                _mouseFocusScope,
                              ),
                            ),
                          ),
                          const SizedBox(width: DeskLinkSpacing.md),
                        ],
                        Expanded(
                          child: dropArea(
                            FileManagerView(
                              model.remoteController,
                              _ffi,
                              _mouseFocusScope,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: DeskLinkSpacing.md),
                  _buildBottomTransferPanel(context),
                ],
              ),
            ),
          ),
        );
      })
    ]);
  }

  Widget dropArea(FileManagerView fileView) {
    return DropTarget(
      onDragDone: (detail) =>
          handleDragDone(detail, fileView.controller.isLocal),
      onDragEntered: (enter) {
        _dropMaskVisible.value = true;
      },
      onDragExited: (exit) {
        _dropMaskVisible.value = false;
      },
      child: fileView,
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
    if (isWeb && !item.isRemoteToLocal) return;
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
    jobController.jobTable.removeWhere((j) => j.id == item.id);
    final items = SelectedItems(isLocal: sourceController.isLocal)
      ..add(retryEntry);
    unawaited(sourceController.sendFiles(items, targetData));
  }

  Future<void> _confirmCancelAllActiveJobs() async {
    final activeJobs = jobController.jobTable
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
    jobController.jobTable.removeWhere((j) => activeIds.contains(j.id));
    for (final job in activeJobs) {
      unawaited(jobController.cancelJob(job.id));
    }
  }

  Widget _buildBottomTransferPanel(BuildContext context) {
    return Obx(() {
      final jobs = jobController.jobTable;
      final activeJobs = jobs
          .where((j) =>
              j.state == JobState.inProgress ||
              j.state == JobState.paused ||
              j.state == JobState.none)
          .toList(growable: false);
      final finishedCount = jobs
          .where((j) => j.state == JobState.done || j.state == JobState.error)
          .length;
      final activeSpeed = jobs
          .where((j) => j.state == JobState.inProgress && j.speed > 0)
          .fold<double>(0.0, (sum, j) => sum + j.speed);

      return Container(
        decoration: BoxDecoration(
          color: DeskLinkTheme.cardColor(context),
          borderRadius: BorderRadius.circular(DeskLinkRadii.card),
          border: Border.all(
            color: DeskLinkTheme.borderColor(context),
            width: 1.0,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(DeskLinkRadii.card - 1),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: () => setState(() => _tasksExpanded = !_tasksExpanded),
                hoverColor: DeskLinkTheme.glassHoverFill(context),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: DeskLinkSpacing.md,
                    vertical: DeskLinkSpacing.sm,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: activeJobs.isNotEmpty
                              ? DeskLinkTheme.accentSoftBg(context)
                              : DeskLinkTheme.subtleColor(context),
                          borderRadius:
                              BorderRadius.circular(DeskLinkRadii.chip),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.swap_vert_rounded,
                          size: 16,
                          color: activeJobs.isNotEmpty
                              ? DeskLinkTheme.actionBlue(context)
                              : DeskLinkTheme.textSecondary(context),
                        ),
                      ),
                      const SizedBox(width: DeskLinkSpacing.sm),
                      Text(
                        translate('Transfer file'),
                        style: DeskLinkTypeScale.body(
                          context,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: DeskLinkSpacing.sm),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: DeskLinkTheme.subtleColor(context),
                          borderRadius:
                              BorderRadius.circular(DeskLinkRadii.pill),
                          border: Border.all(
                            color: DeskLinkTheme.hairlineColor(context),
                          ),
                        ),
                        child: Text(
                          jobs.isEmpty
                              ? '0'
                              : '${activeJobs.length}/${jobs.length}',
                          style: DeskLinkTheme.tabularTextStyle(
                            context,
                            fontSize: DeskLinkTypeScale.sizeMicro,
                            fontWeight: FontWeight.w600,
                            color: DeskLinkTheme.textSecondary(context),
                          ),
                        ),
                      ),
                      if (activeSpeed > 0) ...[
                        const SizedBox(width: DeskLinkSpacing.sm),
                        Text(
                          '${readableFileSize(activeSpeed)}/s',
                          style: DeskLinkTheme.tabularTextStyle(
                            context,
                            fontSize: DeskLinkTypeScale.sizeCaption,
                            fontWeight: FontWeight.w600,
                            color: DeskLinkTheme.actionBlue(context),
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (finishedCount > 0)
                        DeskLinkButton(
                          variant: DeskLinkButtonVariant.ghost,
                          height: 28,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          label: translate('Clear'),
                          onPressed: () {
                            jobController.jobTable.removeWhere((j) =>
                                j.state == JobState.done ||
                                j.state == JobState.error);
                          },
                        ),
                      if (activeJobs.isNotEmpty) ...[
                        const SizedBox(width: DeskLinkSpacing.xs),
                        DeskLinkButton(
                          variant: DeskLinkButtonVariant.ghost,
                          height: 28,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          label: translate('Cancel'),
                          onPressed: _confirmCancelAllActiveJobs,
                        ),
                      ],
                      const SizedBox(width: DeskLinkSpacing.xs),
                      Tooltip(
                        message: _tasksExpanded ? '收起传输面板' : '展开传输面板',
                        child: Icon(
                          _tasksExpanded
                              ? Icons.keyboard_arrow_down_rounded
                              : Icons.keyboard_arrow_up_rounded,
                          size: 20,
                          color: DeskLinkTheme.textSecondary(context),
                        ),
                      ),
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
                child: !_tasksExpanded
                    ? const SizedBox.shrink()
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Divider(
                            height: 1,
                            thickness: 1,
                            color: DeskLinkTheme.hairlineColor(context),
                          ),
                          if (jobs.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: DeskLinkSpacing.lg,
                                vertical: DeskLinkSpacing.md,
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.inbox_outlined,
                                    size: 16,
                                    color: DeskLinkTheme.textMuted(context),
                                  ),
                                  const SizedBox(width: DeskLinkSpacing.sm),
                                  Text(
                                    translate('No transfers in progress'),
                                    style: DeskLinkTypeScale.caption(context),
                                  ),
                                ],
                              ),
                            )
                          else
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 176),
                              child: ListView.separated(
                                controller: _taskScrollController,
                                shrinkWrap: true,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: DeskLinkSpacing.md,
                                  vertical: DeskLinkSpacing.sm,
                                ),
                                itemCount: jobs.length,
                                separatorBuilder: (_, __) => Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: DeskLinkTheme.hairlineColor(context),
                                ),
                                itemBuilder: (ctx, index) =>
                                    _buildTransferJobRow(ctx, jobs[index]),
                              ),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      );
    });
  }

  Widget _buildTransferJobRow(BuildContext context, JobProgress item) {
    final isDark = DeskLinkTheme.isDark(context);
    final isDelete =
        item.type == JobType.deleteDir || item.type == JobType.deleteFile;
    final accent = DeskLinkTheme.actionBlue(context);
    final Color badgeColor;
    final IconData badgeIcon;
    if (isDelete) {
      badgeColor = DeskLinkTheme.dangerAccent(context);
      badgeIcon = Icons.delete_outline_rounded;
    } else if (item.state == JobState.error) {
      badgeColor = DeskLinkTheme.dangerAccent(context);
      badgeIcon = Icons.error_outline_rounded;
    } else if (item.state == JobState.done) {
      badgeColor = DeskLinkTheme.onlineColor;
      badgeIcon = Icons.check_circle_outline_rounded;
    } else if (item.isRemoteToLocal) {
      badgeColor = accent;
      badgeIcon = Icons.download_rounded;
    } else {
      badgeColor = accent;
      badgeIcon = Icons.upload_rounded;
    }

    final statusText = item.getStatus();
    final Color pillColor;
    switch (item.state) {
      case JobState.done:
        pillColor = item.err == 'cancel'
            ? DeskLinkTheme.textMuted(context)
            : DeskLinkTheme.onlineColor;
        break;
      case JobState.error:
        pillColor = DeskLinkTheme.dangerAccent(context);
        break;
      case JobState.paused:
        pillColor = DeskLinkTheme.warnAccent(context);
        break;
      case JobState.inProgress:
        pillColor = accent;
        break;
      case JobState.none:
        pillColor = DeskLinkTheme.textMuted(context);
        break;
    }

    final displayName = item.fileName.isNotEmpty ? item.fileName : item.jobName;
    final showProgress = item.type == JobType.transfer &&
        (item.state == JobState.inProgress || item.state == JobState.paused);
    final canRetry = item.state == JobState.error &&
        item.type == JobType.transfer &&
        (!isWeb || item.isRemoteToLocal);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6.0),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: badgeColor.withOpacity(isDark ? 0.18 : 0.11),
              borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
            ),
            alignment: Alignment.center,
            child: Icon(badgeIcon, size: 16, color: badgeColor),
          ),
          const SizedBox(width: DeskLinkSpacing.sm),
          Expanded(
            flex: 3,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Tooltip(
                        waitDuration: const Duration(milliseconds: 500),
                        message: item.jobName,
                        child: ExtendedText(
                          displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DeskLinkTypeScale.body(
                            context,
                            fontWeight: FontWeight.w500,
                          ),
                          overflowWidget: TextOverflowWidget(
                            position: TextOverflowPosition.start,
                            child: Text(
                              '...',
                              style: DeskLinkTypeScale.body(context),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: DeskLinkSpacing.sm),
                    DeskLinkTheme.statusPill(
                      context,
                      label: item.display().isNotEmpty
                          ? item.display()
                          : translate('Waiting'),
                      color: pillColor,
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Tooltip(
                  waitDuration: const Duration(milliseconds: 500),
                  message: item.err.isNotEmpty && item.state == JobState.error
                      ? '$statusText (${item.err})'
                      : statusText,
                  child: Text(
                    item.err.isNotEmpty && item.state == JobState.error
                        ? '$statusText · ${item.err}'
                        : statusText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DeskLinkTheme.tabularTextStyle(
                      context,
                      fontSize: DeskLinkTypeScale.sizeCaption,
                      fontWeight: FontWeight.w400,
                      color: item.state == JobState.error
                          ? DeskLinkTheme.dangerAccent(context)
                          : DeskLinkTheme.textMuted(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (showProgress) ...[
            const SizedBox(width: DeskLinkSpacing.md),
            Expanded(
              flex: 2,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        item.percentText,
                        style: DeskLinkTheme.tabularTextStyle(
                          context,
                          fontSize: DeskLinkTypeScale.sizeCaption,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        item.recvJobRes
                            ? '${readableFileSize(item.speed)}/s · ETA ${_formatEta(item)}'
                            : 'ETA --:--',
                        style: DeskLinkTheme.tabularTextStyle(
                          context,
                          fontSize: DeskLinkTypeScale.sizeCaption,
                          fontWeight: FontWeight.w500,
                          color: DeskLinkTheme.textMuted(context),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                    child: LinearProgressIndicator(
                      value: item.percent.clamp(0.0, 1.0),
                      minHeight: 5,
                      backgroundColor: DeskLinkTheme.subtleColor(context),
                      valueColor: AlwaysStoppedAnimation<Color>(accent),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(width: DeskLinkSpacing.sm),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (item.state == JobState.paused)
                IconButton(
                  tooltip: translate('Resume'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  color: accent,
                  onPressed: () => jobController.resumeJob(item.id),
                  icon: const Icon(Icons.play_arrow_rounded),
                ),
              if (canRetry)
                IconButton(
                  tooltip: translate('Retry'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  color: accent,
                  onPressed: () => _retryTransferJob(item),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              IconButton(
                tooltip: (item.state == JobState.inProgress ||
                        item.state == JobState.paused ||
                        item.state == JobState.none)
                    ? translate('Cancel')
                    : translate('Delete'),
                visualDensity: VisualDensity.compact,
                iconSize: 17,
                color: DeskLinkTheme.textMuted(context),
                onPressed: () {
                  jobController.jobTable.removeWhere((j) => j.id == item.id);
                  if (item.state == JobState.inProgress ||
                      item.state == JobState.paused ||
                      item.state == JobState.none) {
                    unawaited(jobController.cancelJob(item.id));
                  }
                },
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void handleDragDone(DropDoneDetails details, bool isLocal) {
    if (isLocal) {
      return;
    }
    final items = SelectedItems(isLocal: false);
    for (var file in details.files) {
      final f = File(file.path);
      items.add(Entry()
        ..path = file.path
        ..name = file.name
        ..size = FileSystemEntity.isDirectorySync(f.path) ? 0 : f.lengthSync());
    }
    final otherSideData = model.localController.directoryData();
    model.remoteController.sendFiles(items, otherSideData);
  }
}

class FileManagerView extends StatefulWidget {
  final FileController controller;
  final FFI _ffi;
  final Rx<MouseFocusScope> _mouseFocusScope;

  FileManagerView(this.controller, this._ffi, this._mouseFocusScope);

  @override
  State<StatefulWidget> createState() => _FileManagerViewState();
}

class _FileManagerViewState extends State<FileManagerView> {
  final _locationStatus = LocationStatus.bread.obs;
  final _locationNode = FocusNode();
  final _locationTextController = TextEditingController();
  final _locationBarKey = GlobalKey();
  final _searchText = "".obs;
  final _breadCrumbScroller = ScrollController();
  final _keyboardNode = FocusNode();
  final _listSearchBuffer = TimeoutStringBuffer();
  final _nameColWidth = 0.0.obs;
  final _modifiedColWidth = 0.0.obs;
  final _sizeColWidth = 0.0.obs;
  final _fileListScrollController = ScrollController();
  final _globalHeaderKey = GlobalKey();
  final _rightClickEntry = Rx<Entry?>(null);
  late final RxBool _isUploadFolder =
      (bind.mainGetLocalOption(key: 'upload-folder-button') == 'Y').obs;
  StreamSubscription? _directorySubscription;

  /// [_lastClickTime], [_lastClickEntry] help to handle double click
  var _lastClickTime =
      DateTime.now().millisecondsSinceEpoch - bind.getDoubleClickTime() - 1000;
  Entry? _lastClickEntry;

  double? _windowWidthPrev;
  double _fileTransferMinimumWidth = 0.0;

  FileController get controller => widget.controller;
  bool get isLocal => widget.controller.isLocal;
  FFI get _ffi => widget._ffi;
  SelectedItems get selectedItems => controller.selectedItems;

  @override
  void initState() {
    super.initState();
    _locationNode.addListener(onLocationFocusChanged);
    _directorySubscription =
        controller.directory.listen((e) => breadCrumbScrollToEnd());
  }

  @override
  void dispose() {
    _directorySubscription?.cancel();
    _directorySubscription = null;
    _locationNode.removeListener(onLocationFocusChanged);
    _locationNode.dispose();
    _locationTextController.dispose();
    _keyboardNode.dispose();
    _breadCrumbScroller.dispose();
    _fileListScrollController.dispose();
    _rightClickEntry.close();
    _isUploadFolder.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _handleColumnPorportions();
    return Container(
      decoration: BoxDecoration(
        color: DeskLinkTheme.cardColor(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(
          color: DeskLinkTheme.borderColor(context),
          width: 1.0,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(DeskLinkRadii.card - 1),
        child: Padding(
          padding: const EdgeInsets.all(DeskLinkSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              headTools(),
              const SizedBox(height: DeskLinkSpacing.sm),
              Expanded(
                child: MouseRegion(
                  onEnter: (evt) {
                    widget._mouseFocusScope.value = isLocal
                        ? MouseFocusScope.local
                        : MouseFocusScope.remote;
                    _keyboardNode.requestFocus();
                  },
                  onExit: (evt) =>
                      widget._mouseFocusScope.value = MouseFocusScope.none,
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: _onFileListKeyEvent,
                    child: _buildFileList(context, _fileListScrollController),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _handleColumnPorportions() {
    final windowWidthNow = MediaQuery.of(context).size.width;
    if (_windowWidthPrev == null) {
      _windowWidthPrev = windowWidthNow;
      final defaultColumnWidth = windowWidthNow * 0.14;
      _fileTransferMinimumWidth = max(48.0, defaultColumnWidth / 3);
      _nameColWidth.value = defaultColumnWidth * 1.35;
      _modifiedColWidth.value = defaultColumnWidth;
      _sizeColWidth.value = defaultColumnWidth * 0.65;
    }

    if (_windowWidthPrev != windowWidthNow && _windowWidthPrev! > 0) {
      final difference = windowWidthNow / _windowWidthPrev!;
      _windowWidthPrev = windowWidthNow;
      _fileTransferMinimumWidth = max(48.0, _fileTransferMinimumWidth * difference);
      _nameColWidth.value *= difference;
      _modifiedColWidth.value *= difference;
      _sizeColWidth.value *= difference;
    }
  }

  void onLocationFocusChanged() {
    if (!_locationNode.hasFocus) {
      if (_locationStatus.value != LocationStatus.fileSearchBar) {
        _locationStatus.value = LocationStatus.bread;
      }
    }
  }

  void _enterLocationInput(LocationStatus status) {
    final initialText = status == LocationStatus.pathLocation
        ? controller.directory.value.path
        : _searchText.value;
    _locationTextController.value = TextEditingValue(
      text: initialText,
      selection: TextSelection.collapsed(offset: initialText.length),
    );
    _locationStatus.value = status;
    Future.delayed(Duration.zero, () {
      if (!mounted) return;
      if (_locationStatus.value == status) {
        _locationNode.requestFocus();
      }
    });
  }

  Widget _toolbarIconButton({
    required String tooltip,
    required Widget icon,
    required VoidCallback? onPressed,
  }) {
    final enabled = onPressed != null;
    final isDark = DeskLinkTheme.isDark(context);
    return Tooltip(
      waitDuration: const Duration(milliseconds: 350),
      message: tooltip,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
          hoverColor: DeskLinkTheme.glassHoverFill(context),
          onTap: onPressed,
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: enabled
                  ? DeskLinkTheme.subtleColor(context)
                  : (isDark
                      ? DeskLinkTheme.darkCard
                      : DeskLinkTheme.lightSubtle.withOpacity(0.6)),
              borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
              border: Border.all(
                color: DeskLinkTheme.hairlineColor(context),
                width: 1.0,
              ),
            ),
            alignment: Alignment.center,
            child: Opacity(
              opacity: enabled ? 1.0 : 0.45,
              child: icon,
            ),
          ),
        ),
      ),
    );
  }

  Widget headTools() {
    var uploadButtonTapPosition = RelativeRect.fill;
    final iconColor = DeskLinkTheme.textSecondary(context);
    final accent = DeskLinkTheme.actionBlue(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 34,
              height: 34,
              padding: const EdgeInsets.all(7.0),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                color: isLocal ? accent : DeskLinkTheme.darkElevated,
              ),
              child: FutureBuilder<String>(
                future: bind.sessionGetPlatform(
                  sessionId: _ffi.sessionId,
                  isRemote: !isLocal,
                ),
                builder: (context, snapshot) {
                  if (snapshot.hasData && snapshot.data!.isNotEmpty) {
                    return getPlatformImage('${snapshot.data}', size: 20);
                  }
                  return Icon(
                    isLocal ? Icons.computer_rounded : Icons.devices_rounded,
                    size: 18,
                    color: Colors.white,
                  );
                },
              ),
            ),
            const SizedBox(width: DeskLinkSpacing.sm),
            Expanded(
              child: Text(
                isLocal
                    ? translate("Local Computer")
                    : translate("Remote Computer"),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DeskLinkTypeScale.title(context),
              ),
            ),
            Obx(() {
              final count = controller.directory.value.entries.length;
              return Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: DeskLinkTheme.subtleColor(context),
                  borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                  border: Border.all(
                    color: DeskLinkTheme.hairlineColor(context),
                  ),
                ),
                child: Text(
                  '$count ${translate('items')}',
                  style: DeskLinkTheme.tabularTextStyle(
                    context,
                    fontSize: DeskLinkTypeScale.sizeMicro,
                    fontWeight: FontWeight.w500,
                    color: DeskLinkTheme.textMuted(context),
                  ),
                ),
              );
            }),
          ],
        ),
        const SizedBox(height: DeskLinkSpacing.sm),
        Row(
          children: [
            _toolbarIconButton(
              tooltip: translate('Back'),
              icon: Icon(Icons.arrow_back_rounded, size: 17, color: iconColor),
              onPressed: () {
                selectedItems.clear();
                controller.goBack();
              },
            ),
            const SizedBox(width: DeskLinkSpacing.xs),
            _toolbarIconButton(
              tooltip: translate('Parent directory'),
              icon: Icon(Icons.arrow_upward_rounded, size: 17, color: iconColor),
              onPressed: () {
                selectedItems.clear();
                controller.goToParentDirectory();
              },
            ),
            const SizedBox(width: DeskLinkSpacing.xs),
            Expanded(
              child: GestureDetector(
                onTap: () {
                  if (_locationStatus.value == LocationStatus.bread) {
                    _enterLocationInput(LocationStatus.pathLocation);
                  } else {
                    _locationStatus.value = LocationStatus.bread;
                  }
                },
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    color: DeskLinkTheme.subtleColor(context),
                    borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                    border: Border.all(
                      color: DeskLinkTheme.borderColor(context),
                      width: 1.0,
                    ),
                  ),
                  child: Obx(
                    () => _locationStatus.value == LocationStatus.bread
                        ? buildBread()
                        : buildPathLocation(),
                  ),
                ),
              ),
            ),
            const SizedBox(width: DeskLinkSpacing.xs),
            Obx(() {
              switch (_locationStatus.value) {
                case LocationStatus.bread:
                  return _toolbarIconButton(
                    tooltip: translate('Search'),
                    icon: Icon(Icons.search_rounded, size: 17, color: iconColor),
                    onPressed: () =>
                        _enterLocationInput(LocationStatus.fileSearchBar),
                  );
                case LocationStatus.pathLocation:
                  return _toolbarIconButton(
                    tooltip: translate('Cancel'),
                    icon: Icon(Icons.close_rounded, size: 17, color: iconColor),
                    onPressed: () {
                      _locationStatus.value = LocationStatus.bread;
                    },
                  );
                case LocationStatus.fileSearchBar:
                  return _toolbarIconButton(
                    tooltip: translate('Clear'),
                    icon: Icon(Icons.close_rounded, size: 17, color: iconColor),
                    onPressed: () {
                      onSearchText("", isLocal);
                      _locationTextController.clear();
                      _locationStatus.value = LocationStatus.bread;
                    },
                  );
              }
            }),
            const SizedBox(width: DeskLinkSpacing.xs),
            _toolbarIconButton(
              tooltip: translate('Refresh File'),
              icon: Icon(Icons.refresh_rounded, size: 17, color: iconColor),
              onPressed: () => controller.refresh(),
            ),
          ],
        ),
        const SizedBox(height: DeskLinkSpacing.sm),
        Row(
          textDirection: isLocal ? TextDirection.ltr : TextDirection.rtl,
          children: [
            Expanded(
              child: Row(
                mainAxisAlignment:
                    isLocal ? MainAxisAlignment.start : MainAxisAlignment.end,
                children: [
                  _toolbarIconButton(
                    tooltip: translate('Home'),
                    icon: Icon(Icons.home_outlined, size: 17, color: iconColor),
                    onPressed: () => controller.goToHomeDirectory(),
                  ),
                  const SizedBox(width: DeskLinkSpacing.xs),
                  _toolbarIconButton(
                    tooltip: translate('Create Folder'),
                    icon: Icon(
                      Icons.create_new_folder_outlined,
                      size: 17,
                      color: iconColor,
                    ),
                    onPressed: _showCreateFolderDialog,
                  ),
                  const SizedBox(width: DeskLinkSpacing.xs),
                  Obx(() {
                    final canDelete = SelectedItems.valid(selectedItems.items);
                    return _toolbarIconButton(
                      tooltip: translate('Delete'),
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 17,
                        color: canDelete
                            ? DeskLinkTheme.dangerAccent(context)
                            : iconColor,
                      ),
                      onPressed: canDelete
                          ? () async {
                              await controller.removeAction(selectedItems);
                              selectedItems.clear();
                            }
                          : null,
                    );
                  }),
                  const SizedBox(width: DeskLinkSpacing.xs),
                  menu(isLocal: isLocal),
                ],
              ),
            ),
            if (isWeb)
              Obx(() => Padding(
                    padding: const EdgeInsets.only(left: DeskLinkSpacing.sm),
                    child: DeskLinkButton(
                      variant: DeskLinkButtonVariant.secondary,
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      onPressed: () =>
                          webselectFiles(is_folder: _isUploadFolder.value),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            translate(_isUploadFolder.isTrue
                                ? 'Upload folder'
                                : 'Upload files'),
                          ),
                          const SizedBox(width: 4),
                          InkWell(
                            hoverColor: Colors.transparent,
                            splashColor: Colors.transparent,
                            onTapDown: (e) {
                              final x = e.globalPosition.dx;
                              final y = e.globalPosition.dy;
                              uploadButtonTapPosition =
                                  RelativeRect.fromLTRB(x, y, x, y);
                            },
                            onTap: () async {
                              final value = await showMenu<bool>(
                                context: context,
                                position: uploadButtonTapPosition,
                                items: [
                                  PopupMenuItem<bool>(
                                    value: false,
                                    child: Text(translate('Upload files')),
                                  ),
                                  PopupMenuItem<bool>(
                                    value: true,
                                    child: Text(translate('Upload folder')),
                                  ),
                                ],
                              );
                              if (value != null) {
                                _isUploadFolder.value = value;
                                bind.mainSetLocalOption(
                                  key: 'upload-folder-button',
                                  value: value ? 'Y' : '',
                                );
                                webselectFiles(is_folder: value);
                              }
                            },
                            child: const Icon(Icons.arrow_drop_down, size: 18),
                          ),
                        ],
                      ),
                    ),
                  )),
            Obx(() {
              final canTransfer = SelectedItems.valid(selectedItems.items);
              return DeskLinkButton(
                variant: DeskLinkButtonVariant.primary,
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                onPressed: canTransfer
                    ? () {
                        final otherSideData =
                            controller.getOtherSideDirectoryData();
                        controller.sendFiles(selectedItems, otherSideData);
                        selectedItems.clear();
                      }
                    : null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: isLocal
                      ? [
                          Text(translate('Send')),
                          const SizedBox(width: 6),
                          const Icon(Icons.arrow_forward_rounded, size: 15),
                        ]
                      : [
                          if (!isWeb) ...[
                            const Icon(Icons.arrow_back_rounded, size: 15),
                            const SizedBox(width: 6),
                          ],
                          Text(translate(isWeb ? 'Download' : 'Receive')),
                        ],
                ),
              );
            }),
          ],
        ),
      ],
    );
  }

  Future<void> _showCreateFolderDialog() async {
    await showDeskLinkDialog<void>(
      context: context,
      builder: (ctx) => _DesktopCreateFolderDialog(
        isWindows: controller.options.value.isWindows,
        onCreate: (folderName) {
          controller.createDir(
            PathUtil.join(
              controller.directory.value.path,
              folderName,
              controller.options.value.isWindows,
            ),
          );
        },
      ),
    );
  }

  Future<void> _showRenameDialog(Entry entry) async {
    await showDeskLinkDialog<void>(
      context: context,
      builder: (ctx) => _DesktopRenameEntryDialog(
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

  Widget menu({bool isLocal = false}) {
    var menuPos = RelativeRect.fill;

    final List<MenuEntryBase<String>> items = [
      MenuEntrySwitch<String>(
        switchType: SwitchType.scheckbox,
        text: translate("Show Hidden Files"),
        getter: () async {
          return controller.options.value.showHidden;
        },
        setter: (bool v) async {
          controller.toggleShowHidden();
        },
        padding: kDesktopMenuPadding,
        dismissOnClicked: true,
      ),
      MenuEntryButton(
        childBuilder: (style) => Text(translate("Select All"), style: style),
        proc: () => setState(
          () => selectedItems.selectAll(controller.directory.value.entries),
        ),
        padding: kDesktopMenuPadding,
        dismissOnClicked: true,
      ),
      MenuEntryButton(
        childBuilder: (style) => Text(translate("Unselect All"), style: style),
        proc: () => selectedItems.clear(),
        padding: kDesktopMenuPadding,
        dismissOnClicked: true,
      ),
    ];

    return Listener(
      onPointerDown: (e) {
        final x = e.position.dx;
        final y = e.position.dy;
        menuPos = RelativeRect.fromLTRB(x, y, x, y);
      },
      child: _toolbarIconButton(
        tooltip: translate('More'),
        icon: Icon(
          Icons.more_horiz_rounded,
          size: 17,
          color: DeskLinkTheme.textSecondary(context),
        ),
        onPressed: () => mod_menu.showMenu(
          context: context,
          position: menuPos,
          items: items
              .map(
                (e) => e.build(
                  context,
                  MenuConfig(
                    commonColor: CustomPopupMenuTheme.commonColor,
                    height: CustomPopupMenuTheme.height,
                    dividerHeight: CustomPopupMenuTheme.dividerHeight,
                  ),
                ),
              )
              .expand((i) => i)
              .toList(),
          elevation: 8,
        ),
      ),
    );
  }

  Widget _buildEntryIconBadge(BuildContext context, Entry entry) {
    final isDark = DeskLinkTheme.isDark(context);
    if (entry.isDrive) {
      return Container(
        width: 24,
        height: 24,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: DeskLinkTheme.subtleColor(context),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: DeskLinkTheme.hairlineColor(context),
            width: 0.8,
          ),
        ),
        child: Image(
          image: iconHardDrive,
          fit: BoxFit.scaleDown,
          color: DeskLinkTheme.textSecondary(context),
        ),
      );
    }

    final badge = _resolveFileTypeBadge(context, entry);
    return Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        color: badge.color.withOpacity(isDark ? 0.18 : 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      alignment: Alignment.center,
      child: Icon(badge.icon, size: 14, color: badge.color),
    );
  }

  Widget _buildFileList(
      BuildContext context, ScrollController scrollController) {
    return ListSearchActionListener(
      node: _keyboardNode,
      buffer: _listSearchBuffer,
      onNext: (buffer) {
        final entries = controller.directory.value.entries;
        assert(buffer.length == 1);
        assert(selectedItems.items.length <= 1);
        var skipCount = 0;
        if (selectedItems.items.isNotEmpty) {
          final index = entries.indexOf(selectedItems.items.first);
          if (index < 0) {
            return;
          }
          skipCount = index + 1;
        }
        var searchResult = entries
            .skip(skipCount)
            .where((element) => element.name.toLowerCase().startsWith(buffer));
        if (searchResult.isEmpty) {
          searchResult = entries.where(
              (element) => element.name.toLowerCase().startsWith(buffer));
        }
        if (searchResult.isEmpty) {
          selectedItems.clear();
          return;
        }
        _jumpToEntry(
          isLocal,
          searchResult.first,
          scrollController,
          _kDesktopFileRowHeight,
        );
      },
      onSearch: (buffer) {
        final entries = controller.directory.value.entries;
        final selectedEntries = selectedItems;
        final searchResult = entries
            .where((element) => element.name.toLowerCase().startsWith(buffer));
        selectedEntries.clear();
        if (searchResult.isEmpty) {
          selectedItems.clear();
          return;
        }
        _jumpToEntry(
          isLocal,
          searchResult.first,
          scrollController,
          _kDesktopFileRowHeight,
        );
      },
      child: Obx(() {
        final fd = controller.directory.value;
        final entries = fd.entries;
        if (fd.path.isEmpty && entries.isEmpty) {
          return SingleChildScrollView(
            child: DeskLinkFileListSkeleton(animate: !isTest),
          );
        }

        final filteredEntries = _searchText.isNotEmpty
            ? entries.where((element) {
                return element.name
                    .toLowerCase()
                    .contains(_searchText.value.toLowerCase());
              }).toList(growable: false)
            : entries;

        return LayoutBuilder(
          builder: (ctx, constraints) {
            const dividerReserve = 12.0;
            const minSizeWidth = 64.0;
            final maxRowWidth = max(220.0, constraints.maxWidth - dividerReserve);
            final rawName = _nameColWidth.value > 0
                ? _nameColWidth.value
                : maxRowWidth * 0.48;
            final rawMod = _modifiedColWidth.value > 0
                ? _modifiedColWidth.value
                : maxRowWidth * 0.30;
            final maxNameAndMod = max(120.0, maxRowWidth - minSizeWidth);
            final sum = rawName + rawMod;
            final scale = sum > maxNameAndMod ? maxNameAndMod / sum : 1.0;
            final nameWidth = rawName * scale;
            final modifiedWidth = rawMod * scale;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildFileBrowserHeader(ctx, nameWidth, modifiedWidth),
                Divider(
                  height: 1,
                  thickness: 1,
                  color: DeskLinkTheme.hairlineColor(ctx),
                ),
                Expanded(
                  child: filteredEntries.isEmpty
                      ? Center(
                          child: SingleChildScrollView(
                            child: _searchText.isNotEmpty
                                ? DeskLinkEmptyState(
                                    icon: Icons.search_off_rounded,
                                    title: '未找到匹配文件',
                                    description: '当前关键词「${_searchText.value}」没有匹配项',
                                    actionLabel: translate('Clear'),
                                    onAction: () {
                                      onSearchText('', isLocal);
                                      _locationTextController.clear();
                                      _locationStatus.value =
                                          LocationStatus.bread;
                                    },
                                  )
                                : DeskLinkEmptyState(
                                    icon: Icons.folder_open_rounded,
                                    title: translate('Empty Directory'),
                                    description: fd.path,
                                    actionLabel: translate('Refresh File'),
                                    onAction: () => controller.refresh(),
                                  ),
                          ),
                        )
                      : ListView.builder(
                          controller: scrollController,
                          padding: const EdgeInsets.only(top: 4),
                          itemExtent: _kDesktopFileRowHeight,
                          itemCount: filteredEntries.length,
                          itemBuilder: (rowCtx, index) => _buildFileRow(
                            rowCtx,
                            filteredEntries,
                            filteredEntries[index],
                            nameWidth,
                            modifiedWidth,
                          ),
                        ),
                ),
              ],
            );
          },
        );
      }),
    );
  }

  Widget _buildFileRow(
    BuildContext context,
    List<Entry> filteredEntries,
    Entry entry,
    double nameWidth,
    double modifiedWidth,
  ) {
    final sizeStr =
        entry.isFile ? readableFileSize(entry.size.toDouble()) : "";
    final lastModifiedStr = entry.isDrive
        ? ""
        : entry.lastModified().toString().replaceAll(".000", "");
    var secondaryPosition = RelativeRect.fromLTRB(0, 0, 0, 0);

    void onTap() {
      _keyboardNode.requestFocus();
      final items = selectedItems;
      if (_checkDoubleClick(entry)) {
        controller.openDirectory(entry.path);
        items.clear();
        return;
      }
      _onSelectedChanged(items, filteredEntries, entry, isLocal);
    }

    void onSecondaryTap() {
      final items = [
        if (!entry.isDrive && versionCmp(_ffi.ffiModel.pi.version, "1.3.0") >= 0)
          mod_menu.PopupMenuItem(
            child: Text(translate("Rename")),
            height: CustomPopupMenuTheme.height,
            onTap: () => unawaited(_showRenameDialog(entry)),
          ),
      ];
      if (items.isNotEmpty) {
        _rightClickEntry.value = entry;
        final future = mod_menu.showMenu(
          context: context,
          position: secondaryPosition,
          items: items,
        );
        future.then((_) {
          _rightClickEntry.value = null;
        });
        future.onError((_, __) {
          _rightClickEntry.value = null;
        });
      }
    }

    void onSecondaryTapDown(TapDownDetails details) {
      secondaryPosition = RelativeRect.fromLTRB(
        details.globalPosition.dx,
        details.globalPosition.dy,
        details.globalPosition.dx,
        details.globalPosition.dy,
      );
    }

    return Padding(
      key: ValueKey(entry.name),
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Obx(() {
        final isSelected = selectedItems.items.contains(entry);
        final isRightClicked = _rightClickEntry.value == entry;
        final bg = isSelected
            ? DeskLinkTheme.selectedRowBg(context)
            : Colors.transparent;
        final borderColor = isRightClicked
            ? DeskLinkTheme.actionBlue(context)
            : (isSelected
                ? DeskLinkTheme.glassSelectedBorder(context)
                : Colors.transparent);

        return Material(
          color: bg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
            side: BorderSide(color: borderColor, width: 1.0),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
            hoverColor: DeskLinkTheme.glassHoverFill(context),
            onTap: onTap,
            onSecondaryTap: onSecondaryTap,
            onSecondaryTapDown: onSecondaryTapDown,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: max(48.0, nameWidth - 6),
                    child: Tooltip(
                      waitDuration: const Duration(milliseconds: 500),
                      message: entry.name,
                      child: Row(
                        children: [
                          _buildEntryIconBadge(context, entry),
                          const SizedBox(width: DeskLinkSpacing.sm),
                          Expanded(
                            child: Text(
                              entry.name.nonBreaking,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: DeskLinkTypeScale.body(
                                context,
                                fontWeight: isSelected
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: DeskLinkTheme.textPrimary(context),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6.0),
                  SizedBox(
                    width: max(48.0, modifiedWidth - 4),
                    child: Tooltip(
                      waitDuration: const Duration(milliseconds: 500),
                      message: lastModifiedStr,
                      child: Text(
                        lastModifiedStr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DeskLinkTheme.tabularTextStyle(
                          context,
                          fontSize: DeskLinkTypeScale.sizeCaption,
                          fontWeight: FontWeight.w400,
                          color: DeskLinkTheme.textMuted(context),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6.0),
                  Expanded(
                    child: Tooltip(
                      waitDuration: const Duration(milliseconds: 500),
                      message: sizeStr,
                      child: Text(
                        sizeStr,
                        maxLines: 1,
                        textAlign: TextAlign.right,
                        overflow: TextOverflow.ellipsis,
                        style: DeskLinkTheme.tabularTextStyle(
                          context,
                          fontSize: DeskLinkTypeScale.sizeCaption,
                          fontWeight: FontWeight.w400,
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
      }),
    );
  }

  onSearchText(String searchText, bool isLocal) {
    selectedItems.clear();
    _searchText.value = searchText;
  }

  void _jumpToEntry(bool isLocal, Entry entry,
      ScrollController scrollController, double rowHeight) {
    final entries = controller.directory.value.entries;
    final index = entries.indexOf(entry);
    if (index == -1) {
      debugPrint("entry is not valid: ${entry.path}");
    }
    final selectedEntries = selectedItems;
    final searchResult = entries.where((element) => element == entry);
    selectedEntries.clear();
    if (searchResult.isEmpty) {
      return;
    }
    if (scrollController.hasClients) {
      final offset = min(
        max(
          scrollController.position.minScrollExtent,
          entries.indexOf(searchResult.first) * rowHeight,
        ),
        scrollController.position.maxScrollExtent,
      );
      scrollController.jumpTo(offset);
    }
    selectedEntries.add(searchResult.first);
  }

  KeyEventResult _onFileListKeyEvent(FocusNode node, KeyEvent event) {
    // A focused child such as a sort header keeps its default keys, e.g.
    // Enter to sort.
    if (!_keyboardNode.hasPrimaryFocus) return KeyEventResult.ignored;
    for (final binding in _fileListKeyBindings().entries) {
      if (binding.key.accepts(event, HardwareKeyboard.instance)) {
        binding.value();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Map<ShortcutActivator, VoidCallback> _fileListKeyBindings() {
    int all() => controller.directory.value.entries.length;
    return {
      const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
          _moveSelectionByKey(-1, false),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
          _moveSelectionByKey(1, false),
      const SingleActivator(LogicalKeyboardKey.arrowUp, shift: true): () =>
          _moveSelectionByKey(-1, true),
      const SingleActivator(LogicalKeyboardKey.arrowDown, shift: true): () =>
          _moveSelectionByKey(1, true),
      // Unhandled, they would move keyboard focus to the other pane.
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () {},
      const SingleActivator(LogicalKeyboardKey.arrowRight): () {},
      const SingleActivator(LogicalKeyboardKey.pageUp): () =>
          _moveSelectionByKey(_pageDelta(false), false),
      const SingleActivator(LogicalKeyboardKey.pageDown): () =>
          _moveSelectionByKey(_pageDelta(true), false),
      const SingleActivator(LogicalKeyboardKey.home): () =>
          _moveSelectionByKey(-all(), false),
      const SingleActivator(LogicalKeyboardKey.end): () =>
          _moveSelectionByKey(all(), false),
      const SingleActivator(LogicalKeyboardKey.pageUp, shift: true): () =>
          _moveSelectionByKey(_pageDelta(false), true),
      const SingleActivator(LogicalKeyboardKey.pageDown, shift: true): () =>
          _moveSelectionByKey(_pageDelta(true), true),
      const SingleActivator(LogicalKeyboardKey.home, shift: true): () =>
          _moveSelectionByKey(-all(), true),
      const SingleActivator(LogicalKeyboardKey.end, shift: true): () =>
          _moveSelectionByKey(all(), true),
      const SingleActivator(LogicalKeyboardKey.enter): _openSelectedDirectory,
      const SingleActivator(LogicalKeyboardKey.numpadEnter):
          _openSelectedDirectory,
    };
  }

  void _openSelectedDirectory() {
    final items = selectedItems.items;
    if (items.length != 1 || items.first.isFile) return;
    controller.openDirectory(items.first.path);
    selectedItems.clear();
  }

  List<Entry> _filteredEntries() {
    final entries = controller.directory.value.entries;
    return _searchText.isNotEmpty
        ? entries.where((element) {
            return element.name
                .toLowerCase()
                .contains(_searchText.value.toLowerCase());
          }).toList(growable: false)
        : entries;
  }

  int _pageDelta(bool down) {
    final entries = _filteredEntries();
    final items = selectedItems.items;
    final index = items.isEmpty ? -1 : entries.indexOf(items.last);
    if (!_fileListScrollController.hasClients) {
      return pageDelta(index >= 0 ? index : (down ? -1 : entries.length), 0,
          max(0, entries.length - 1), down);
    }
    final position = _fileListScrollController.position;
    final first = (position.pixels / _kDesktopFileRowHeight).ceil();
    final last =
        ((position.pixels + position.viewportDimension) / _kDesktopFileRowHeight)
                .floor() -
            1;
    return pageDelta(
        index >= 0 ? index : (down ? -1 : entries.length), first, last, down);
  }

  void _moveSelectionByKey(int delta, bool extend) {
    final filteredEntries = _filteredEntries();
    final selection =
        navigateSelection(filteredEntries, selectedItems.items, delta, extend);
    if (selection.isEmpty) return;
    selectedItems.items.assignAll(selection.where((e) => !e.isDrive));
    if (!_fileListScrollController.hasClients) return;
    final position = _fileListScrollController.position;
    final top = filteredEntries.indexOf(selection.last) * _kDesktopFileRowHeight;
    final bottom = top + _kDesktopFileRowHeight;
    if (top < position.pixels) {
      _fileListScrollController.jumpTo(top);
    } else if (bottom > position.pixels + position.viewportDimension) {
      _fileListScrollController.jumpTo(bottom - position.viewportDimension);
    }
  }

  void _onSelectedChanged(SelectedItems selectedItems, List<Entry> entries,
      Entry entry, bool isLocal) {
    final pressed = HardwareKeyboard.instance.logicalKeysPressed;
    final isCtrlDown = pressed.contains(LogicalKeyboardKey.controlLeft) ||
        pressed.contains(LogicalKeyboardKey.controlRight);
    final isShiftDown = pressed.contains(LogicalKeyboardKey.shiftLeft) ||
        pressed.contains(LogicalKeyboardKey.shiftRight);
    if (isCtrlDown) {
      if (selectedItems.items.contains(entry)) {
        selectedItems.remove(entry);
      } else {
        selectedItems.add(entry);
      }
    } else if (isShiftDown) {
      final List<int> indexGroup = [];
      for (var selected in selectedItems.items) {
        indexGroup.add(entries.indexOf(selected));
      }
      indexGroup.add(entries.indexOf(entry));
      indexGroup.removeWhere((e) => e == -1);
      if (indexGroup.isEmpty) {
        selectedItems.clear();
        selectedItems.add(entry);
      } else {
        final maxIndex = indexGroup.reduce(max);
        final minIndex = indexGroup.reduce(min);
        selectedItems.clear();
        entries
            .getRange(minIndex, maxIndex + 1)
            .forEach((e) => selectedItems.add(e));
      }
    } else {
      selectedItems.clear();
      selectedItems.add(entry);
    }
    setState(() {});
  }

  bool _checkDoubleClick(Entry entry) {
    final current = DateTime.now().millisecondsSinceEpoch;
    final elapsed = current - _lastClickTime;
    _lastClickTime = current;
    if (_lastClickEntry == entry) {
      if (elapsed < bind.getDoubleClickTime()) {
        return true;
      }
    } else {
      _lastClickEntry = entry;
    }
    return false;
  }

  void _onDrag(double dx, RxDouble column1, RxDouble column2) {
    if (column1.value + dx <= _fileTransferMinimumWidth ||
        column2.value - dx <= _fileTransferMinimumWidth) {
      return;
    }
    column1.value += dx;
    column2.value -= dx;
    column1.value = max(_fileTransferMinimumWidth, column1.value);
    column2.value = max(_fileTransferMinimumWidth, column2.value);
  }

  Widget _buildFileBrowserHeader(
    BuildContext context,
    double nameWidth,
    double modifiedWidth,
  ) {
    final dividerColor = DeskLinkTheme.hairlineColor(context);
    return SizedBox(
      key: _globalHeaderKey,
      height: _kDesktopHeaderHeight,
      child: Row(
        children: [
          headerItemFunc(nameWidth, SortBy.name, translate("Name")),
          DraggableDivider(
            axis: Axis.vertical,
            color: dividerColor,
            onPointerMove: (dx) =>
                _onDrag(dx, _nameColWidth, _modifiedColWidth),
            padding: const EdgeInsets.symmetric(horizontal: 2.0, vertical: 6.0),
          ),
          headerItemFunc(modifiedWidth, SortBy.modified, translate("Modified")),
          DraggableDivider(
            axis: Axis.vertical,
            color: dividerColor,
            onPointerMove: (dx) =>
                _onDrag(dx, _modifiedColWidth, _sizeColWidth),
            padding: const EdgeInsets.symmetric(horizontal: 2.0, vertical: 6.0),
          ),
          Expanded(
            child: headerItemFunc(
              null,
              SortBy.size,
              translate("Size"),
              alignRight: true,
            ),
          ),
        ],
      ),
    );
  }

  Widget headerItemFunc(
    double? width,
    SortBy sortBy,
    String name, {
    bool alignRight = false,
  }) {
    final headerTextStyle = DeskLinkTypeScale.caption(
      context,
      fontWeight: FontWeight.w600,
      color: DeskLinkTheme.textMuted(context),
    );
    return Obx(() {
      final _ = controller.directory.value;
      final isActive = controller.sortBy.value == sortBy;
      final ascending = controller.sortAscending;
      return InkWell(
        borderRadius: BorderRadius.circular(6),
        hoverColor: DeskLinkTheme.glassHoverFill(context),
        onTap: () {
          final nextAscending = isActive ? !ascending : true;
          controller.changeSortStyle(
            sortBy,
            isLocal: isLocal,
            ascending: nextAscending,
          );
        },
        child: SizedBox(
          width: width,
          height: _kDesktopHeaderHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisAlignment: alignRight
                  ? MainAxisAlignment.end
                  : MainAxisAlignment.start,
              children: [
                Flexible(
                  child: Text(
                    name,
                    style: isActive
                        ? headerTextStyle.copyWith(
                            color: DeskLinkTheme.textPrimary(context),
                          )
                        : headerTextStyle,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (isActive) ...[
                  const SizedBox(width: 2),
                  Icon(
                    ascending
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: DeskLinkTheme.actionBlue(context),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    });
  }

  Widget buildBread() {
    final items = getPathBreadCrumbItems(isLocal, (list) {
      var path = "";
      for (var item in list) {
        path = PathUtil.join(path, item, controller.options.value.isWindows);
      }
      controller.openDirectory(path);
    });

    return items.isEmpty
        ? const Offstage()
        : Row(
            key: _locationBarKey,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Listener(
                  onPointerSignal: (e) {
                    if (e is PointerScrollEvent &&
                        _breadCrumbScroller.hasClients) {
                      final sc = _breadCrumbScroller;
                      final scale = isWindows ? 2 : 4;
                      sc.jumpTo(sc.offset + e.scrollDelta.dy / scale);
                    }
                  },
                  child: BreadCrumb(
                    items: items,
                    divider: Icon(
                      Icons.chevron_right_rounded,
                      size: 15,
                      color: DeskLinkTheme.textMuted(context),
                    ),
                    overflow: ScrollableOverflow(
                      controller: _breadCrumbScroller,
                    ),
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                hoverColor: DeskLinkTheme.glassHoverFill(context),
                onTap: () async {
                  final renderBox = _locationBarKey.currentContext
                      ?.findRenderObject() as RenderBox?;
                  if (renderBox == null) return;

                  final size = renderBox.size;
                  final offset = renderBox.localToGlobal(Offset.zero);

                  final x = offset.dx;
                  final y = offset.dy + size.height + 1;

                  final isPeerWindows = controller.options.value.isWindows;
                  final List<MenuEntryBase> menuItems = [
                    MenuEntryButton(
                      childBuilder: (TextStyle? style) => isPeerWindows
                          ? buildWindowsThisPC(context, style)
                          : Text('/', style: style),
                      proc: () => controller.openDirectory('/'),
                      dismissOnClicked: true,
                    ),
                    MenuEntryDivider(),
                  ];
                  if (isPeerWindows) {
                    var loadingTag = "";
                    if (!isLocal) {
                      loadingTag = _ffi.dialogManager.showLoading("Waiting");
                    }
                    try {
                      final showHidden = controller.options.value.showHidden;
                      final fd = await controller.fileFetcher
                          .fetchDirectory("/", isLocal, showHidden);
                      if (!mounted) return;
                      for (var entry in fd.entries) {
                        menuItems.add(MenuEntryButton(
                          childBuilder: (TextStyle? style) => Row(children: [
                            Image(
                              image: iconHardDrive,
                              fit: BoxFit.scaleDown,
                              color: DeskLinkTheme.textSecondary(context),
                            ),
                            const SizedBox(width: 10),
                            Text(entry.name, style: style),
                          ]),
                          proc: () => controller.openDirectory('${entry.name}\\'),
                          dismissOnClicked: true,
                        ));
                      }
                      menuItems.add(MenuEntryDivider());
                    } catch (e) {
                      debugPrint("buildBread fetchDirectory err=$e");
                    } finally {
                      if (!isLocal) {
                        _ffi.dialogManager.dismissByTag(loadingTag);
                      }
                    }
                  }
                  if (!mounted) return;
                  mod_menu.showMenu(
                    context: context,
                    position: RelativeRect.fromLTRB(x, y, x, y),
                    elevation: 4,
                    items: menuItems
                        .map((e) => e.build(
                            context,
                            MenuConfig(
                              commonColor: CustomPopupMenuTheme.commonColor,
                              height: CustomPopupMenuTheme.height,
                              dividerHeight: CustomPopupMenuTheme.dividerHeight,
                              boxWidth: size.width,
                            )))
                        .expand((i) => i)
                        .toList(),
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.all(4.0),
                  child: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: DeskLinkTheme.textSecondary(context),
                  ),
                ),
              ),
            ],
          );
  }

  Widget _buildBreadChip({
    required Widget child,
    required bool isCurrent,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1.5),
      child: Material(
        color: isCurrent
            ? DeskLinkTheme.accentSoftBg(context)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
        child: InkWell(
          borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
          hoverColor: DeskLinkTheme.glassHoverFill(context),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            child: child,
          ),
        ),
      ),
    );
  }

  List<BreadCrumbItem> getPathBreadCrumbItems(
      bool isLocal, void Function(List<String>) onPressed) {
    final path = controller.directory.value.path;
    final breadCrumbList = List<BreadCrumbItem>.empty(growable: true);
    final isWindows = controller.options.value.isWindows;
    if (isWindows && path == '/') {
      breadCrumbList.add(
        BreadCrumbItem(
          content: _buildBreadChip(
            isCurrent: true,
            onTap: () => onPressed(['/']),
            child: buildWindowsThisPC(
              context,
              DeskLinkTypeScale.caption(
                context,
                fontWeight: FontWeight.w600,
                color: DeskLinkTheme.actionBlue(context),
              ),
            ),
          ),
        ),
      );
    } else {
      final list = PathUtil.split(path, isWindows);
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
    }
    return breadCrumbList;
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

  Widget buildPathLocation() {
    final isPathMode = _locationStatus.value == LocationStatus.pathLocation;
    return Row(
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, right: 6),
          child: Icon(
            isPathMode ? Icons.folder_outlined : Icons.search_rounded,
            size: 16,
            color: DeskLinkTheme.textSecondary(context),
          ),
        ),
        Expanded(
          child: CallbackShortcuts(
            bindings: <ShortcutActivator, VoidCallback>{
              const SingleActivator(LogicalKeyboardKey.escape): () {
                if (!isPathMode) {
                  onSearchText("", isLocal);
                  _locationTextController.clear();
                }
                _locationStatus.value = LocationStatus.bread;
                _keyboardNode.requestFocus();
              },
            },
            child: TextField(
              focusNode: _locationNode,
              controller: _locationTextController,
              style: DeskLinkTypeScale.body(
                context,
                color: DeskLinkTheme.textPrimary(context),
              ),
              decoration: InputDecoration(
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 6),
                hintText: isPathMode
                    ? controller.directory.value.path
                    : translate('Search'),
                hintStyle: DeskLinkTypeScale.caption(context),
              ),
              onSubmitted: (path) {
                if (isPathMode) {
                  controller.openDirectory(path);
                }
              },
              onChanged: isPathMode
                  ? null
                  : (searchText) => onSearchText(searchText, isLocal),
            ).workaroundFreezeLinuxMint(),
          ),
        ),
      ],
    );
  }
}

class _DesktopCreateFolderDialog extends StatefulWidget {
  final bool isWindows;
  final ValueChanged<String> onCreate;

  const _DesktopCreateFolderDialog({
    required this.isWindows,
    required this.onCreate,
  });

  @override
  State<_DesktopCreateFolderDialog> createState() =>
      _DesktopCreateFolderDialogState();
}

class _DesktopCreateFolderDialogState
    extends State<_DesktopCreateFolderDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isEmpty) {
      setState(() => _errorText = translate('Can not be empty'));
      return;
    }
    if (!PathUtil.validName(name, widget.isWindows)) {
      setState(() => _errorText = translate('Invalid folder name'));
      return;
    }
    widget.onCreate(name);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return DeskLinkDialog(
      title: translate('Create Folder'),
      icon: Icons.create_new_folder_rounded,
      onCancel: () => Navigator.of(context).pop(),
      onSubmit: _submit,
      content: TextField(
        controller: _controller,
        autofocus: true,
        style: DeskLinkTypeScale.body(context),
        decoration: DeskLinkInputDecoration.of(
          context,
          labelText: translate('Please enter the folder name'),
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
          onPressed: () => Navigator.of(context).pop(),
          label: translate('Cancel'),
        ),
        DeskLinkButton(
          variant: DeskLinkButtonVariant.primary,
          height: 36,
          onPressed: _submit,
          label: translate('OK'),
        ),
      ],
    );
  }
}

class _DesktopRenameEntryDialog extends StatefulWidget {
  final Entry entry;
  final bool isWindows;
  final Set<String> existingNames;
  final Future<void> Function(String newName) onRename;

  const _DesktopRenameEntryDialog({
    required this.entry,
    required this.isWindows,
    required this.existingNames,
    required this.onRename,
  });

  @override
  State<_DesktopRenameEntryDialog> createState() =>
      _DesktopRenameEntryDialogState();
}

class _DesktopRenameEntryDialogState extends State<_DesktopRenameEntryDialog> {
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

class _FileTypeBadge {
  final IconData icon;
  final Color color;
  const _FileTypeBadge(this.icon, this.color);
}

_FileTypeBadge _resolveFileTypeBadge(BuildContext context, Entry entry) {
  if (entry.isDirectory) {
    return const _FileTypeBadge(Icons.folder_rounded, Color(0xFFF59E0B));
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
      return const _FileTypeBadge(Icons.image_rounded, Color(0xFF10B981));
    case 'mp4':
    case 'mkv':
    case 'avi':
    case 'mov':
    case 'wmv':
    case 'flv':
    case 'webm':
    case 'm4v':
      return const _FileTypeBadge(Icons.movie_rounded, Color(0xFF8B5CF6));
    case 'mp3':
    case 'wav':
    case 'flac':
    case 'aac':
    case 'ogg':
    case 'm4a':
      return const _FileTypeBadge(Icons.audiotrack_rounded, Color(0xFFEC4899));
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
      return _FileTypeBadge(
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
      return const _FileTypeBadge(Icons.folder_zip_rounded, Color(0xFFF97316));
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
      return const _FileTypeBadge(Icons.code_rounded, Color(0xFF06B6D4));
    default:
      return _FileTypeBadge(
        Icons.insert_drive_file_rounded,
        DeskLinkTheme.textSecondary(context),
      );
  }
}

/// Selection after a navigation key moves it by [delta] rows. A shift range is
/// returned ordered from its anchor to the moved end, so the first and last
/// items of [selected] stand for those two ends on the next press without
/// separate state.
@visibleForTesting
List<Entry> navigateSelection(
    List<Entry> entries, List<Entry> selected, int delta, bool extend) {
  if (entries.isEmpty) return [];
  final current = selected.isEmpty ? -1 : entries.indexOf(selected.last);
  // With nothing selected, moving down starts above the first row and moving
  // up below the last one, as the Sciter grid did.
  final lead = current >= 0 ? current : (delta > 0 ? -1 : entries.length);
  final next = (lead + delta).clamp(0, entries.length - 1);
  if (!extend || current < 0) return [entries[next]];
  final first = entries.indexOf(selected.first);
  final anchor = first < 0 ? current : first;
  final step = next < anchor ? -1 : 1;
  return [for (var i = anchor; i != next + step; i += step) entries[i]];
}

/// Rows a PageUp/PageDown press moves from [lead] while rows [first]..[last]
/// are fully visible: to that edge first, then a page further, as list views
/// do.
@visibleForTesting
int pageDelta(int lead, int first, int last, bool down) {
  final page = max(1, last - first);
  if (down) return lead < last ? last - lead : page;
  return lead > first ? first - lead : -page;
}

Widget buildWindowsThisPC(BuildContext context, [TextStyle? textStyle]) {
  final color = DeskLinkTheme.textSecondary(context);
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(Icons.computer_rounded, size: 16, color: color),
      const SizedBox(width: 6),
      Text(translate('This PC'), style: textStyle),
    ],
  );
}
