import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_outgoing_session_tracker.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desklink/desklink_update_dialog.dart';
import 'package:flutter_hbb/desklink/desklink_update_service.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';
// import 'package:flutter/services.dart';

import '../../common/shared_state.dart';

class DesktopTabPage extends StatefulWidget {
  const DesktopTabPage({Key? key}) : super(key: key);

  static final ValueNotifier<bool> settingsRequested = ValueNotifier<bool>(false);

  @override
  State<DesktopTabPage> createState() => _DesktopTabPageState();

  static void onAddSetting(
      {SettingsTabKey initialPage = SettingsTabKey.general}) {
    settingsRequested.value = true;
  }
}

class _DesktopTabPageState extends State<DesktopTabPage> {
  final tabController = DesktopTabController(tabType: DesktopTabType.main);

  _DesktopTabPageState() {
    RemoteCountState.init();
    Get.put<DesktopTabController>(tabController);
    tabController.add(TabInfo(
        key: kTabLabelHomePage,
        label: kTabLabelHomePage,
        selectedIcon: Icons.home_sharp,
        unselectedIcon: Icons.home_outlined,
        closable: false,
        page: DesktopHomePage(
          key: const ValueKey(kTabLabelHomePage),
        )));
    if (bind.isIncomingOnly()) {
      tabController.onSelected = (key) {
        if (key == kTabLabelHomePage) {
          windowManager.setSize(getIncomingOnlyHomeSize());
          setResizable(false);
        } else {
          windowManager.setSize(getIncomingOnlySettingsSize());
          setResizable(true);
        }
      };
    }
  }

  @override
  void initState() {
    super.initState();
    // HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  /*
  bool _handleKeyEvent(KeyEvent event) {
    if (!mouseIn && event is KeyDownEvent) {
      print('key down: ${event.logicalKey}');
      shouldBeBlocked(_block, canBeBlocked);
    }
    return false; // allow it to propagate
  }
  */

  @override
  void dispose() {
    // HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    Get.delete<DesktopTabController>();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shellBg = DeskLinkTheme.uuShellBgFor(context);
    final tabWidget = Scaffold(
      backgroundColor: shellBg,
      body: ColoredBox(
        color: shellBg,
        child: DesktopTab(
          controller: tabController,
          showLogo: true,
          showTitle: true,
          showMaximize: false,
          tail: const DesktopMainHeaderActions(),
        ),
      ),
    );
    return isMacOS || kUseCompatibleUiMode || isFixedDeskLinkMainWindow()
        ? tabWidget
        : Obx(
            () => DragToResizeArea(
              resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
              enableResizeEdges: windowManagerEnableResizeEdges,
              child: tabWidget,
            ),
          );
  }
}

class DesktopMainHeaderActions extends StatefulWidget {
  final DeskLinkAccountStore? accountStore;
  final DeskLinkUpdateService? updateService;

  const DesktopMainHeaderActions({
    super.key,
    this.accountStore,
    this.updateService,
  });

  @override
  State<DesktopMainHeaderActions> createState() =>
      _DesktopMainHeaderActionsState();
}

class _DesktopMainHeaderActionsState extends State<DesktopMainHeaderActions> {
  bool _refreshing = false;
  bool _binding = false;

  DeskLinkAccountStore? get _store =>
      widget.accountStore ?? (isTest ? null : DeskLinkAccountStore.instance);

  DeskLinkUpdateService? get _updateService =>
      widget.updateService ?? (isTest ? null : DeskLinkUpdateService.instance);

  Future<void> _handleRefresh() async {
    final store = _store;
    if (_refreshing || store == null || !store.isAuthenticated) return;
    setState(() => _refreshing = true);
    try {
      await store.refreshDevices();
      if (!isTest) {
        final ids = store.windowsDevices
            .map((d) => DeskLinkAccountStore.normalizePeerId(d.peerId))
            .where((id) => id.isNotEmpty)
            .toList(growable: false);
        if (ids.isNotEmpty) {
          await bind.queryOnlines(ids: ids);
        }
        if (mounted) {
          showToast('设备列表已刷新');
        }
      }
    } on DeskLinkApiException catch (e) {
      if (mounted && !isTest) {
        showToast(e.message);
      }
    } catch (_) {
      if (mounted && !isTest) {
        showToast('刷新设备失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  Future<void> _handleBindOrUnbind(DeskLinkAccountStore store) async {
    if (_binding) return;
    final binding = store.currentDeviceBinding;
    setState(() => _binding = true);
    try {
      if (binding == null) {
        await store.bindCurrentHost();
        if (mounted && !isTest) {
          showToast('已将本机加入「我的设备」');
        }
      } else {
        await store.unbindDevice(binding.peerId);
        if (mounted && !isTest) {
          showToast('已解绑本机');
        }
      }
    } on DeskLinkApiException catch (e) {
      if (mounted && !isTest) {
        showToast(e.message);
      }
    } catch (_) {
      if (mounted && !isTest) {
        showToast('操作失败，请检查网络连接');
      }
    } finally {
      if (mounted) {
        setState(() => _binding = false);
      }
    }
  }

  Widget _headerIconButton({
    required BuildContext context,
    required String tooltip,
    required Widget icon,
    VoidCallback? onTap,
  }) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 600),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          hoverColor: DeskLinkTheme.uuSidebarHoverBgFor(context),
          onTap: onTap,
          child: SizedBox(
            width: 30,
            height: 30,
            child: Center(child: icon),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = _store;
    final updateService = _updateService;
    final listenables = <Listenable>[
      if (store != null) store,
      if (updateService != null) updateService,
    ];
    if (listenables.isEmpty) {
      return _buildActions(context, null, null);
    }
    return AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (context, _) => _buildActions(context, store, updateService),
    );
  }

  Widget _buildActions(
    BuildContext context,
    DeskLinkAccountStore? store,
    DeskLinkUpdateService? updateService,
  ) {
    final iconColor = DeskLinkTheme.uuTextSecondaryFor(context);
    final isAuthenticated = store != null && store.isAuthenticated;
    final username = store?.currentUser?.username.trim() ?? '';
    final bound = store?.isCurrentDeviceBound ?? false;
    final incomingCount = isTest ? 0 : stateGlobal.videoConnCount.value;
    final updateSnapshot = updateService?.snapshot;
    final hasUpdate = updateSnapshot?.hasUpdate ?? false;
    final updateVersion = updateSnapshot?.availableRelease?.version ?? '';
    final serviceStopped = !isTest && Get.isRegistered<RxBool>(tag: 'stop-service')
        ? Get.find<RxBool>(tag: 'stop-service').value
        : false;
    final rawHostId = isTest ? '' : gFFI.serverModel.serverId.text.trim();
    final hostIdReady = DeskLinkAccountStore.isReadyDeviceId(rawHostId);
    final menuShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
      side: BorderSide(color: DeskLinkTheme.uuBorderFor(context)),
    );
    final menuBg = DeskLinkTheme.uuCardWhiteFor(context);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (store?.manualOnly != true) _headerIconButton(
          context: context,
          tooltip: DeskLinkLabels.refreshDevices,
          onTap: isAuthenticated && !_refreshing ? _handleRefresh : null,
          icon: _refreshing
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: DeskLinkTheme.uuPrimaryBlue,
                  ),
                )
              : Icon(
                  Icons.sync_rounded,
                  size: 18,
                  color: isAuthenticated
                      ? iconColor
                      : iconColor.withOpacity(0.45),
                ),
        ),
        const SizedBox(width: 2),
        PopupMenuButton<String>(
          tooltip: '运行状态',
          constraints: const BoxConstraints(minWidth: 156),
          offset: const Offset(0, 36),
          padding: EdgeInsets.zero,
          color: menuBg,
          surfaceTintColor: Colors.transparent,
          elevation: 6,
          shape: menuShape,
          onSelected: (value) {
            if (value == 'copy_id' && hostIdReady) {
              Clipboard.setData(ClipboardData(text: rawHostId));
              if (!isTest) {
                showToast('已复制本机设备 ID');
              }
            } else if (value == 'check_update') {
              unawaited(
                showDeskLinkUpdateDialog(
                  context,
                  service: updateService,
                  hasActiveRemoteSession: () =>
                      DeskLinkOutgoingSessionTracker
                          .instance.activePeerIds.isNotEmpty ||
                      (!isTest && stateGlobal.videoConnCount.value > 0),
                ),
              );
            }
          },
          itemBuilder: (ctx) => [
            PopupMenuItem<String>(
              enabled: false,
              height: 36,
              child: Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: serviceStopped
                          ? DeskLinkTheme.uuTextMutedFor(ctx)
                          : DeskLinkTheme.uuOnlineGreen,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    serviceStopped ? '被控服务已关闭' : '被控服务运行中',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: DeskLinkTheme.uuTextPrimaryFor(ctx),
                    ),
                  ),
                ],
              ),
            ),
            if (incomingCount > 0)
              PopupMenuItem<String>(
                enabled: false,
                height: 32,
                child: Text(
                  '当前被控中 · $incomingCount 个会话',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: DeskLinkTheme.uuPrimaryBlue,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            if (hostIdReady) ...[
              const PopupMenuDivider(height: 1),
              PopupMenuItem<String>(
                value: 'copy_id',
                height: 36,
                child: Row(
                  children: [
                    Icon(Icons.copy_rounded, size: 15, color: iconColor),
                    const SizedBox(width: 8),
                    Text(
                      '复制本机 ID (${formatID(rawHostId)})',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ],
                ),
              ),
            ],
            if (updateService?.enabled != false) const PopupMenuDivider(height: 1),
            if (updateService?.enabled != false) PopupMenuItem<String>(
              value: 'check_update',
              height: 36,
              child: Row(
                children: [
                  Icon(
                    Icons.system_update_outlined,
                    size: 15,
                    color: hasUpdate ? DeskLinkTheme.uuPrimaryBlue : iconColor,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    hasUpdate ? '发现新版本 v$updateVersion' : '检查更新',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: hasUpdate ? FontWeight.w600 : FontWeight.w400,
                      color: hasUpdate
                          ? DeskLinkTheme.uuPrimaryBlue
                          : DeskLinkTheme.uuTextPrimaryFor(ctx),
                    ),
                  ),
                ],
              ),
            ),
          ],
          child: SizedBox(
            width: 30,
            height: 30,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(
                  Icons.notifications_none_rounded,
                  size: 18,
                  color: iconColor,
                ),
                if (incomingCount > 0 || hasUpdate)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: DeskLinkTheme.uuPrimaryBlue,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 2),
        if (store?.manualOnly != true) PopupMenuButton<String>(
          tooltip: '账号与本机',
          constraints: const BoxConstraints(minWidth: 156),
          offset: const Offset(0, 36),
          padding: EdgeInsets.zero,
          color: menuBg,
          surfaceTintColor: Colors.transparent,
          elevation: 6,
          shape: menuShape,
          onSelected: (value) async {
            if (value == 'bind' && store != null) {
              await _handleBindOrUnbind(store);
            } else if (value == 'logout' && store != null) {
              await store.logout();
            }
          },
          itemBuilder: (ctx) => [
            PopupMenuItem<String>(
              enabled: false,
              height: 38,
              child: Row(
                children: [
                  Icon(
                    Icons.account_circle_outlined,
                    size: 18,
                    color: isAuthenticated
                        ? DeskLinkTheme.uuPrimaryBlue
                        : DeskLinkTheme.uuTextMutedFor(ctx),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isAuthenticated && username.isNotEmpty
                          ? username
                          : '未登录',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: DeskLinkTheme.uuTextPrimaryFor(ctx),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (isAuthenticated) ...[
              const PopupMenuDivider(height: 1),
              PopupMenuItem<String>(
                value: 'bind',
                enabled: !_binding,
                height: 36,
                child: Row(
                  children: [
                    Icon(
                      bound
                          ? Icons.link_off_rounded
                          : Icons.add_to_queue_rounded,
                      size: 16,
                      color: bound
                          ? DeskLinkTheme.dangerAccent(ctx)
                          : DeskLinkTheme.uuPrimaryBlue,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      bound ? '解绑本机' : '绑定本机',
                      style: TextStyle(
                        fontSize: 13,
                        color: bound
                            ? DeskLinkTheme.dangerAccent(ctx)
                            : DeskLinkTheme.uuTextPrimaryFor(ctx),
                      ),
                    ),
                  ],
                ),
              ),
              const PopupMenuDivider(height: 1),
              PopupMenuItem<String>(
                value: 'logout',
                height: 36,
                child: Row(
                  children: [
                    Icon(
                      Icons.logout_rounded,
                      size: 16,
                      color: DeskLinkTheme.dangerAccent(ctx),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      DeskLinkLabels.logoutButton,
                      style: TextStyle(
                        fontSize: 13,
                        color: DeskLinkTheme.dangerAccent(ctx),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
          child: SizedBox(
            width: 30,
            height: 30,
            child: Center(
              child: Icon(
                Icons.person_outline_rounded,
                size: 18,
                color: iconColor,
              ),
            ),
          ),
        ),
        Container(
          width: 1,
          height: 15,
          margin: const EdgeInsets.symmetric(horizontal: 8),
          color: DeskLinkTheme.isDark(context)
              ? const Color(0xFF2E3646)
              : const Color(0xFFD1D5DB),
        ),
      ],
    );
  }
}
