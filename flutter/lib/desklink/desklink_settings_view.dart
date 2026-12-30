import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';
import 'package:flutter_hbb/mobile/widgets/dialog.dart' show showServerSettings;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import 'desklink_account_client.dart';
import 'desklink_account_store.dart';
import 'desklink_components.dart';
import 'desklink_glass.dart';
import 'desklink_motion.dart';
import 'desklink_outgoing_session_tracker.dart';
import 'desklink_source_notice.dart';
import 'desklink_theme.dart';
import 'desklink_update_dialog.dart';
import 'desklink_update_service.dart';

class DeskLinkManualServerButton extends StatelessWidget {
  const DeskLinkManualServerButton({super.key});

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      icon: const Icon(Icons.dns_outlined, size: 18),
      label: const Text('配置 ID / 中继服务器'),
      onPressed: () => showServerSettings(gFFI.dialogManager, (fn) => fn()),
    );
  }
}

/// Optional inherited callback scope so callers like [DeskLinkDesktopHome]
/// can override service install/upgrade actions without changing
/// [DeskLinkSettingsView]'s shared public constructor.
class DeskLinkSettingsServiceScope extends InheritedWidget {
  final FutureOr<void> Function()? onInstallService;
  final FutureOr<void> Function()? onUpgradeService;

  const DeskLinkSettingsServiceScope({
    super.key,
    this.onInstallService,
    this.onUpgradeService,
    required super.child,
  });

  static DeskLinkSettingsServiceScope? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<DeskLinkSettingsServiceScope>();
  }

  @override
  bool updateShouldNotify(DeskLinkSettingsServiceScope oldWidget) =>
      onInstallService != oldWidget.onInstallService ||
      onUpgradeService != oldWidget.onUpgradeService;
}

/// Whitelisted settings view shared between the Windows right detail pane and
/// the Android pure-controller Settings tab.
class DeskLinkSettingsView extends StatefulWidget {
  final DeskLinkAccountStore? accountStore;
  final ServerModel? serverModel;
  final bool isAndroidPureController;
  final VoidCallback? onClose;
  final VoidCallback? onRequestLogin;
  final bool? overrideServiceStopped;
  final int? overrideVideoConnCount;
  final bool? overridePermanentPasswordSet;
  final bool? overrideInstalled;
  final bool? overrideInstalledLowerVersion;
  final Future<void> Function(bool allowIncoming)? onToggleIncomingControl;
  final VoidCallback? onConfigurePassword;
  final Future<void> Function()? onDisconnectIncoming;
  final DeskLinkUpdateService? updateService;
  @visibleForTesting
  final Future<void> Function(String key, String value)? overridePersistOption;

  const DeskLinkSettingsView({
    super.key,
    this.accountStore,
    this.serverModel,
    this.isAndroidPureController = false,
    this.onClose,
    this.onRequestLogin,
    this.overrideServiceStopped,
    this.overrideVideoConnCount,
    this.overridePermanentPasswordSet,
    this.overrideInstalled,
    this.overrideInstalledLowerVersion,
    this.onToggleIncomingControl,
    this.onConfigurePassword,
    this.onDisconnectIncoming,
    this.updateService,
    this.overridePersistOption,
  });

  @override
  State<DeskLinkSettingsView> createState() => _DeskLinkSettingsViewState();
}

class _DeskLinkSettingsViewState extends State<DeskLinkSettingsView> {
  static const List<String> _tabLabels = <String>['常规', '安全', '键盘', '网络'];

  int _activeTabIndex = 0;
  bool _serviceStopped = false;
  bool _permanentPasswordSet = false;
  bool _keepAwakeEnabled = false;
  bool _clipboardSyncEnabled = true;
  String _keyboardMode = kKeyMapMode;
  bool _showMetricsDefault = false;
  ThemeMode _themeMode = ThemeMode.system;

  bool _loggingOut = false;
  bool _bindingBusy = false;
  bool _togglingIncoming = false;
  bool _disconnectingIncoming = false;
  bool _recheckingTailscale = false;
  String? _accountError;
  String? _bindError;
  String? _incomingError;
  String _lastAccountKey = '';
  Timer? _hostPollTimer;

  DeskLinkAccountStore? get _effectiveAccountStore {
    if (widget.accountStore != null) return widget.accountStore;
    if (isTest) return null;
    return DeskLinkAccountStore.instance;
  }

  ServerModel? get _effectiveServerModel {
    if (widget.serverModel != null) return widget.serverModel;
    if (widget.isAndroidPureController || isTest) return null;
    return gFFI.serverModel;
  }

  DeskLinkUpdateService? get _effectiveUpdateService =>
      widget.updateService ?? (isTest ? null : DeskLinkUpdateService.instance);

  @override
  void initState() {
    super.initState();
    _syncAccountKey();
    _effectiveAccountStore?.addListener(_onAccountStoreChanged);
    _loadInitialPreferences();
    if (!widget.isAndroidPureController && !isTest) {
      _refreshHostStatuses();
      _hostPollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => _refreshHostStatuses(),
      );
    }
  }

  @override
  void didUpdateWidget(covariant DeskLinkSettingsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.accountStore, widget.accountStore)) {
      (oldWidget.accountStore ?? (isTest ? null : DeskLinkAccountStore.instance))
          ?.removeListener(_onAccountStoreChanged);
      _effectiveAccountStore?.addListener(_onAccountStoreChanged);
      _accountError = null;
      _bindError = null;
      _syncAccountKey();
    }
  }

  @override
  void dispose() {
    _hostPollTimer?.cancel();
    _effectiveAccountStore?.removeListener(_onAccountStoreChanged);
    super.dispose();
  }

  void _syncAccountKey() {
    final store = _effectiveAccountStore;
    final user = store?.currentUser;
    final key = (store != null && store.isAuthenticated && user != null)
        ? DeskLinkAccountStore.computeSafeUserKey(user)
        : '';
    if (key != _lastAccountKey) {
      _lastAccountKey = key;
      _accountError = null;
      _bindError = null;
    }
  }

  void _onAccountStoreChanged() {
    _syncAccountKey();
    if (mounted) {
      setState(() {});
    }
  }

  void _loadInitialPreferences() {
    if (isTest) return;
    try {
      _themeMode = MyTheme.getThemeModePreference();
    } catch (_) {}
    try {
      _keepAwakeEnabled =
          mainGetLocalBoolOptionSync(kOptionKeepAwakeDuringOutgoingSessions);
    } catch (_) {}
    try {
      final disableClipboard =
          bind.mainGetUserDefaultOption(key: kOptionDisableClipboard) == 'Y';
      _clipboardSyncEnabled = !disableClipboard;
    } catch (_) {}
    try {
      final rawKb =
          bind.mainGetUserDefaultOption(key: 'keyboard_mode').trim();
      if (rawKb == kKeyMapMode ||
          rawKb == kKeyLegacyMode ||
          rawKb == kKeyTranslateMode) {
        _keyboardMode = rawKb;
      }
    } catch (_) {}
    try {
      _showMetricsDefault =
          bind.mainGetUserDefaultOption(key: kOptionShowQualityMonitor) == 'Y';
    } catch (_) {}
    if (!widget.isAndroidPureController) {
      try {
        if (Get.isRegistered<RxBool>(tag: 'stop-service')) {
          _serviceStopped = Get.find<RxBool>(tag: 'stop-service').value;
        }
      } catch (_) {}
    }
  }

  Future<void> _refreshHostStatuses() async {
    if (widget.isAndroidPureController || isTest) return;
    if (widget.overridePermanentPasswordSet == null) {
      try {
        final isSet =
            (await bind.mainGetCommon(key: 'permanent-password-set')) == 'true';
        if (mounted && isSet != _permanentPasswordSet) {
          setState(() => _permanentPasswordSet = isSet);
        }
      } catch (e) {
        debugPrint('DeskLinkSettingsView password check failed: $e');
      }
    }
    if (widget.overrideServiceStopped == null) {
      try {
        final stopped = await mainGetBoolOption(kOptionStopService);
        if (mounted && stopped != _serviceStopped) {
          setState(() => _serviceStopped = stopped);
        }
      } catch (e) {
        debugPrint('DeskLinkSettingsView service status check failed: $e');
      }
    }
  }

  DeskLinkDeviceInfo? _resolveCurrentBinding(DeskLinkAccountStore store) {
    final direct = store.currentDeviceBinding;
    if (direct != null) return direct;
    final serverId = _effectiveServerModel?.serverId.text.trim() ?? '';
    if (!DeskLinkAccountStore.isReadyDeviceId(serverId)) return null;
    final normalized = DeskLinkAccountStore.normalizePeerId(serverId);
    for (final device in store.windowsDevices) {
      if (DeskLinkAccountStore.normalizePeerId(device.peerId) == normalized) {
        return device;
      }
    }
    return null;
  }

  Future<void> _confirmAndLogout(DeskLinkAccountStore store) async {
    if (_loggingOut) return;
    final username = store.currentUser?.username ?? '';
    final confirmed = await showDeskLinkConfirmDialog(
      context: context,
      title: '退出登录',
      message: '确定退出当前账号「$username」吗？退出后需要重新登录才能查看和连接「我的设备」。',
      confirmLabel: DeskLinkLabels.logoutButton,
      destructive: true,
      icon: Icons.logout_rounded,
    );
    if (!confirmed || !mounted) return;

    setState(() {
      _loggingOut = true;
      _accountError = null;
    });
    try {
      await store.logout();
    } catch (_) {
      if (mounted) {
        setState(() => _accountError = '退出登录失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        setState(() => _loggingOut = false);
      }
    }
  }

  Future<void> _handleBindCurrentHost(DeskLinkAccountStore store) async {
    if (_bindingBusy) return;
    setState(() {
      _bindingBusy = true;
      _bindError = null;
    });
    try {
      await store.bindCurrentHost();
      if (!isTest && mounted) {
        showToast('已将本机加入「我的设备」');
      }
    } on DeskLinkApiException catch (e) {
      if (mounted) {
        setState(() {
          _bindError = e.isDeviceOwnedByOtherAccount
              ? '绑定冲突 (${e.errorCode})：${e.message}'
              : e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _bindError = '绑定本机失败，请检查网络连接');
      }
    } finally {
      if (mounted) {
        setState(() => _bindingBusy = false);
      }
    }
  }

  Future<void> _handleUnbindCurrentHost(
    DeskLinkAccountStore store,
    DeskLinkDeviceInfo binding,
  ) async {
    if (_bindingBusy) return;
    final confirmed = await showDeskLinkConfirmDialog(
      context: context,
      title: '解绑本机',
      message: '确定将本机「${binding.displayName}」从当前账号的「我的设备」移除吗？',
      confirmLabel: '解绑本机',
      destructive: true,
      icon: Icons.link_off_rounded,
    );
    if (!confirmed || !mounted) return;

    setState(() {
      _bindingBusy = true;
      _bindError = null;
    });
    try {
      await store.unbindDevice(binding.peerId);
      if (!isTest && mounted) {
        showToast('已解绑本机');
      }
    } on DeskLinkApiException catch (e) {
      if (mounted) {
        setState(() => _bindError = e.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _bindError = '解绑本机失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        setState(() => _bindingBusy = false);
      }
    }
  }

  Future<void> _handleToggleIncomingControl(bool allowIncoming) async {
    if (_togglingIncoming) return;
    setState(() {
      _togglingIncoming = true;
      _incomingError = null;
      if (widget.overrideServiceStopped == null) {
        _serviceStopped = !allowIncoming;
      }
    });
    try {
      if (widget.onToggleIncomingControl != null) {
        await widget.onToggleIncomingControl!(allowIncoming);
      } else if (!isTest) {
        await start_service(allowIncoming);
        if (Get.isRegistered<RxBool>(tag: 'stop-service')) {
          Get.find<RxBool>(tag: 'stop-service').value = !allowIncoming;
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          if (widget.overrideServiceStopped == null) {
            _serviceStopped = allowIncoming;
          }
          _incomingError = '切换远程控制开关失败，请重试';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _togglingIncoming = false);
      }
    }
  }

  Future<void> _handleDisconnectIncoming() async {
    if (_disconnectingIncoming) return;
    setState(() {
      _disconnectingIncoming = true;
      _incomingError = null;
    });
    try {
      if (widget.onDisconnectIncoming != null) {
        await widget.onDisconnectIncoming!();
        return;
      }
      if (isTest) return;

      final model = _effectiveServerModel;
      try {
        await bind.mainGetCommon(key: 'close-all-incoming');
      } catch (e) {
        debugPrint('DeskLinkSettingsView close-all-incoming failed: $e');
      }
      if (model != null) {
        await model.updateClientState();
        if (model.clients.isNotEmpty) {
          await model.closeAll();
        }
      }
      if (widget.overrideVideoConnCount == null) {
        try {
          final status = jsonDecode(await bind.mainGetConnectStatus())
              as Map<String, dynamic>;
          final connCount = status['video_conn_count'];
          if (connCount is int) {
            stateGlobal.videoConnCount.value = connCount;
          }
        } catch (_) {}
      }
      if (mounted) {
        showToast('已断开远程控制会话');
      }
    } catch (_) {
      if (mounted) {
        setState(() => _incomingError = '断开远程会话失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() => _disconnectingIncoming = false);
      }
    }
  }

  void _handleConfigurePassword() {
    if (widget.onConfigurePassword != null) {
      widget.onConfigurePassword!();
      return;
    }
    if (!isTest) {
      setPasswordDialog(notEmptyCallback: () {
        _refreshHostStatuses();
      });
    }
  }

  Future<void> _handleInstallOrUpgradeService({required bool isUpgrade}) async {
    final scope = DeskLinkSettingsServiceScope.maybeOf(context);
    final override =
        isUpgrade ? scope?.onUpgradeService : scope?.onInstallService;
    if (override != null) {
      await override();
      return;
    }
    if (isTest) return;
    await rustDeskWinManager.closeAllSubWindows();
    if (isUpgrade) {
      bind.mainUpdateMe();
    } else {
      bind.mainGotoInstall();
    }
  }

  Future<void> _handleChangeTheme(ThemeMode mode) async {
    setState(() => _themeMode = mode);
    if (!isTest) {
      await MyTheme.changeDarkMode(mode);
    }
  }

  Future<void> _handleToggleKeepAwake(bool value) async {
    final previous = _keepAwakeEnabled;
    setState(() => _keepAwakeEnabled = value);
    if (!isTest || widget.overridePersistOption != null) {
      try {
        if (widget.overridePersistOption != null) {
          await widget.overridePersistOption!(
            kOptionKeepAwakeDuringOutgoingSessions,
            value ? 'Y' : defaultOptionNo,
          );
        } else {
          await mainSetLocalBoolOption(
            kOptionKeepAwakeDuringOutgoingSessions,
            value,
          );
        }
      } catch (_) {
        if (mounted) {
          setState(() => _keepAwakeEnabled = previous);
          if (!isTest) {
            showToast('保存设置失败，请重试');
          }
        }
      }
    }
  }

  Future<void> _handleToggleClipboardSync(bool value) async {
    final previous = _clipboardSyncEnabled;
    setState(() => _clipboardSyncEnabled = value);
    if (!isTest || widget.overridePersistOption != null) {
      try {
        if (widget.overridePersistOption != null) {
          await widget.overridePersistOption!(
            kOptionDisableClipboard,
            value ? defaultOptionNo : 'Y',
          );
        } else {
          await bind.mainSetUserDefaultOption(
            key: kOptionDisableClipboard,
            value: value ? defaultOptionNo : 'Y',
          );
          if (!widget.isAndroidPureController) {
            await mainSetBoolOption(kOptionEnableClipboard, value);
          }
        }
      } catch (_) {
        if (mounted) {
          setState(() => _clipboardSyncEnabled = previous);
          if (!isTest) {
            showToast('保存设置失败，请重试');
          }
        }
      }
    }
  }

  Future<void> _handleSelectKeyboardMode(String mode) async {
    final previous = _keyboardMode;
    setState(() => _keyboardMode = mode);
    if (!isTest || widget.overridePersistOption != null) {
      try {
        if (widget.overridePersistOption != null) {
          await widget.overridePersistOption!('keyboard_mode', mode);
        } else {
          await bind.mainSetUserDefaultOption(
            key: 'keyboard_mode',
            value: mode,
          );
        }
      } catch (_) {
        if (mounted) {
          setState(() => _keyboardMode = previous);
          if (!isTest) {
            showToast('保存设置失败，请重试');
          }
        }
      }
    }
  }

  Future<void> _handleToggleShowMetricsDefault(bool value) async {
    final previous = _showMetricsDefault;
    setState(() => _showMetricsDefault = value);
    if (!isTest || widget.overridePersistOption != null) {
      try {
        if (widget.overridePersistOption != null) {
          await widget.overridePersistOption!(
            kOptionShowQualityMonitor,
            value ? 'Y' : defaultOptionNo,
          );
        } else {
          await bind.mainSetUserDefaultOption(
            key: kOptionShowQualityMonitor,
            value: value ? 'Y' : defaultOptionNo,
          );
        }
      } catch (_) {
        if (mounted) {
          setState(() => _showMetricsDefault = previous);
          if (!isTest) {
            showToast('保存设置失败，请重试');
          }
        }
      }
    }
  }

  Future<void> _handleRecheckTailscale(DeskLinkAccountStore? store) async {
    if (store == null || _recheckingTailscale) return;
    setState(() => _recheckingTailscale = true);
    try {
      await store.refreshLocalTailscaleIp();
    } catch (_) {
      if (mounted && !isTest) {
        showToast('检测 Tailscale 状态失败');
      }
    } finally {
      if (mounted) {
        setState(() => _recheckingTailscale = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = _effectiveAccountStore;
    if (store == null) {
      return _buildShell(context, null);
    }
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) => _buildShell(context, store),
    );
  }

  Widget _buildShell(BuildContext context, DeskLinkAccountStore? store) {
    final authenticated =
        store != null && store.isAuthenticated && store.currentUser != null;
    final horizontalPad = widget.isAndroidPureController
        ? DeskLinkSpacing.lg
        : DeskLinkSpacing.xxxl;

    return ColoredBox(
      color: DeskLinkTheme.uuSurfaceWhiteFor(context),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!widget.isAndroidPureController) ...[
              Padding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPad,
                  DeskLinkSpacing.md + 2,
                  horizontalPad,
                  0,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        DeskLinkLabels.settingsTabLabel,
                        style: DeskLinkTypeScale.display(context),
                      ),
                    ),
                    if (widget.onClose != null && !authenticated)
                      DeskLinkButton(
                        variant: DeskLinkButtonVariant.secondary,
                        height: 32,
                        borderRadius: DeskLinkRadii.chip,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        onPressed: widget.onClose,
                        icon: Icons.arrow_back_rounded,
                        child: Text(
                          '返回',
                          style: DeskLinkTypeScale.caption(
                            context,
                            color: DeskLinkTheme.textPrimary(context),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: DeskLinkSpacing.sm + 2),
            ] else
              const SizedBox(height: DeskLinkSpacing.sm),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: horizontalPad),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _buildUnderlineTabs(context),
                  ),
                ),
              ),
            ),
            Container(
              height: 1,
              color: DeskLinkTheme.hairlineColor(context),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  horizontalPad,
                  DeskLinkSpacing.md,
                  horizontalPad,
                  widget.isAndroidPureController
                      ? math.max(
                          DeskLinkSpacing.xxl,
                          MediaQuery.paddingOf(context).bottom +
                              DeskLinkSpacing.xxl,
                        )
                      : DeskLinkSpacing.xl,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: _buildActiveTabBody(context, store),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUnderlineTabs(BuildContext context) {
    final accent = DeskLinkTheme.actionBlue(context);
    return Wrap(
      spacing: DeskLinkSpacing.xxl + DeskLinkSpacing.xs,
      runSpacing: DeskLinkSpacing.xs + 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (int i = 0; i < _tabLabels.length; i++)
          InkWell(
            borderRadius: BorderRadius.circular(DeskLinkRadii.xs),
            onTap: () => setState(() => _activeTabIndex = i),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    _tabLabels[i],
                    style: DeskLinkTypeScale.title(
                      context,
                      fontWeight: _activeTabIndex == i
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: _activeTabIndex == i
                          ? DeskLinkTheme.textPrimary(context)
                          : DeskLinkTheme.textMuted(context),
                    ),
                  ),
                ),
                const SizedBox(height: 5),
                AnimatedContainer(
                  duration: DeskLinkMotion.effectiveDuration(
                    context,
                    DeskLinkMotion.crossFade,
                  ),
                  curve: DeskLinkMotion.easeOut,
                  width: 18,
                  height: 2.5,
                  decoration: BoxDecoration(
                    color: _activeTabIndex == i ? accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildActiveTabBody(
    BuildContext context,
    DeskLinkAccountStore? store,
  ) {
    switch (_activeTabIndex) {
      case 0:
        return _buildGeneralTab(context, store);
      case 1:
        return _buildSecurityTab(context, store);
      case 2:
        return _buildKeyboardTab(context);
      case 3:
      default:
        return _buildNetworkTab(context, store);
    }
  }

  Widget _buildUuCard(
    BuildContext context, {
    String? title,
    required List<Widget> rows,
  }) {
    final dividerColor = DeskLinkTheme.hairlineColor(context);
    final hasTitle = title != null && title.trim().isNotEmpty;
    return Container(
      margin: const EdgeInsets.only(bottom: DeskLinkSpacing.md),
      decoration: BoxDecoration(
        color: DeskLinkTheme.cardColor(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(
          color: DeskLinkTheme.borderColor(context),
          width: 1,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(DeskLinkRadii.card - 1),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasTitle) ...[
              Container(
                color: DeskLinkTheme.subtleColor(context),
                padding: const EdgeInsets.symmetric(
                  horizontal: DeskLinkSpacing.lg,
                  vertical: DeskLinkSpacing.xs + 2,
                ),
                child: Text(
                  title,
                  style: DeskLinkTypeScale.caption(
                    context,
                    fontWeight: FontWeight.w600,
                    color: DeskLinkTheme.textMuted(context),
                  ),
                ),
              ),
              Container(height: 1, color: dividerColor),
            ],
            for (int i = 0; i < rows.length; i++) ...[
              if (i > 0) Container(height: 1, color: dividerColor),
              rows[i],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildUuCardRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    String? subtitle,
    bool tabularSubtitle = false,
    Widget? subtitleExtra,
    required Widget trailing,
    bool stackTrailingOnNarrow = false,
  }) {
    final iconBox = SizedBox(
      width: 24,
      child: Icon(
        icon,
        size: 20,
        color: DeskLinkTheme.textSecondary(context),
      ),
    );
    final textCol = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: DeskLinkTypeScale.body(
            context,
            fontWeight: FontWeight.w500,
          ),
        ),
        if (subtitle != null && subtitle.isNotEmpty) ...[
          const SizedBox(height: DeskLinkSpacing.xs),
          Text(
            subtitle,
            style: DeskLinkTypeScale.caption(
              context,
              fontWeight: FontWeight.w400,
              height: 1.40,
              tabular: tabularSubtitle,
            ),
          ),
        ],
        if (subtitleExtra != null) ...[
          const SizedBox(height: DeskLinkSpacing.sm),
          subtitleExtra,
        ],
      ],
    );

    const rowPad = EdgeInsets.symmetric(
      horizontal: DeskLinkSpacing.lg,
      vertical: DeskLinkSpacing.md,
    );

    if (!stackTrailingOnNarrow) {
      return Padding(
        padding: rowPad,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            iconBox,
            const SizedBox(width: DeskLinkSpacing.md + 2),
            Expanded(child: textCol),
            const SizedBox(width: DeskLinkSpacing.md + 2),
            trailing,
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final stack =
            widget.isAndroidPureController || constraints.maxWidth < 480;
        if (!stack) {
          return Padding(
            padding: rowPad,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                iconBox,
                const SizedBox(width: DeskLinkSpacing.md + 2),
                Expanded(child: textCol),
                const SizedBox(width: DeskLinkSpacing.md + 2),
                trailing,
              ],
            ),
          );
        }
        return Padding(
          padding: rowPad,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  iconBox,
                  const SizedBox(width: DeskLinkSpacing.md + 2),
                  Expanded(child: textCol),
                ],
              ),
              const SizedBox(height: DeskLinkSpacing.md),
              Padding(
                padding: const EdgeInsets.only(left: 38),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: trailing,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSwitchWithStateLabel(
    BuildContext context, {
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        MouseRegion(
          cursor: onChanged != null
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onChanged == null ? null : () => onChanged(!value),
            child: Padding(
              padding: const EdgeInsets.only(right: 10),
              child: Text(
                value ? '开' : '关',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w400,
                  color: DeskLinkTheme.uuTextSecondaryFor(context),
                ),
              ),
            ),
          ),
        ),
        _UuPillSwitch(value: value, onChanged: onChanged),
      ],
    );
  }

  Widget _buildGeneralTab(
    BuildContext context,
    DeskLinkAccountStore? store,
  ) {
    final model = _effectiveServerModel;
    Widget buildGeneralContent(ServerModel? activeModel) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!widget.isAndroidPureController)
            _buildUuCard(
              context,
              title: '本机被控服务',
              rows: [
                _buildSystemServiceRow(context),
                _buildIncomingControlRow(context, activeModel),
              ],
            ),
          _buildUuCard(
            context,
            title: '会话体验',
            rows: [
              _buildUuCardRow(
                context,
                icon: Icons.bedtime_off_outlined,
                title: widget.isAndroidPureController
                    ? '远控时保持屏幕常亮'
                    : '防止电脑休眠',
                subtitle: widget.isAndroidPureController
                    ? '发起远程控制期间防止手机自动息屏'
                    : '休眠将导致电脑无法远程控制（强烈推荐开启）',
                trailing: _buildSwitchWithStateLabel(
                  context,
                  value: _keepAwakeEnabled,
                  onChanged: _handleToggleKeepAwake,
                ),
              ),
            ],
          ),
          if (store?.manualOnly != true) _buildAccountAndBindingCard(context, store),
          _buildAppearanceAndAboutCard(context),
        ],
      );
    }

    if (model == null) {
      return buildGeneralContent(null);
    }
    return ChangeNotifierProvider<ServerModel>.value(
      value: model,
      child: Consumer<ServerModel>(
        builder: (context, activeModel, _) => buildGeneralContent(activeModel),
      ),
    );
  }

  Widget _buildSystemServiceRow(BuildContext context) {
    final installed =
        widget.overrideInstalled ?? (isTest ? false : bind.mainIsInstalled());
    final installedLowerVersion = widget.overrideInstalledLowerVersion ??
        (isTest ? false : (installed && bind.mainIsInstalledLowerVersion()));
    final disableInstall = (widget.overrideInstalled == null && !isTest)
        ? bind.isDisableInstallation()
        : false;

    final Widget trailing;
    if (installed && installedLowerVersion) {
      trailing = DeskLinkButton(
        variant: DeskLinkButtonVariant.primary,
        height: 32,
        borderRadius: DeskLinkRadii.chip,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        onPressed: () => _handleInstallOrUpgradeService(isUpgrade: true),
        child: const Text(
          '升级系统服务',
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
      );
    } else if (installed) {
      trailing = DeskLinkTheme.statusPill(
        context,
        label: '已安装',
        color: DeskLinkTheme.successAccent(context),
      );
    } else if (!disableInstall) {
      trailing = DeskLinkButton(
        variant: DeskLinkButtonVariant.primary,
        height: 32,
        borderRadius: DeskLinkRadii.chip,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        onPressed: () => _handleInstallOrUpgradeService(isUpgrade: false),
        child: const Text(
          '安装系统服务',
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
      );
    } else {
      trailing = Text(
        '便携运行',
        style: DeskLinkTypeScale.caption(context),
      );
    }

    return _buildUuCardRow(
      context,
      icon: Icons.laptop_windows_outlined,
      title: '开机自启 / 系统服务',
      subtitle: installed
          ? '系统后台服务已安装（支持开机自启与锁屏界面远控）'
          : '便携版运行中（安装系统服务后支持开机自启与锁屏界面远控）',
      trailing: trailing,
    );
  }

  Widget _buildIncomingControlRow(BuildContext context, ServerModel? model) {
    Widget buildRow(bool serviceStopped) {
      final allowIncoming = !serviceStopped;
      return _buildUuCardRow(
        context,
        icon: Icons.screen_share_outlined,
        title: '允许本机被远程控制',
        subtitle: allowIncoming
            ? '已开启，支持从你的其他设备发起远控连接'
            : '已关闭，当前拒绝新的远程控制连接',
        subtitleExtra: _incomingError != null
            ? _buildErrorBanner(context, _incomingError!)
            : null,
        trailing: _buildSwitchWithStateLabel(
          context,
          value: allowIncoming,
          onChanged: _togglingIncoming ? null : _handleToggleIncomingControl,
        ),
      );
    }

    if (widget.overrideServiceStopped != null) {
      return buildRow(widget.overrideServiceStopped!);
    }
    if (isTest) {
      return buildRow(_serviceStopped);
    }
    return Obx(() {
      final rxStopped = Get.isRegistered<RxBool>(tag: 'stop-service')
          ? Get.find<RxBool>(tag: 'stop-service').value
          : _serviceStopped;
      return buildRow(rxStopped);
    });
  }

  Widget _buildAccountAndBindingCard(
    BuildContext context,
    DeskLinkAccountStore? store,
  ) {
    final user = store?.currentUser;
    final authenticated =
        store != null && store.isAuthenticated && user != null;
    final binding = authenticated ? _resolveCurrentBinding(store) : null;
    final busy = _bindingBusy || (store?.isLoading ?? false);
    final danger = DeskLinkTheme.dangerAccent(context);

    final accountRow = _buildUuCardRow(
      context,
      icon: Icons.person_outline_rounded,
      title: authenticated ? user.username : '未登录账号',
      subtitle: authenticated ? '当前已登录，可同步账号设备与免密权限' : '登录后可管理我的设备与远程控制权限',
      subtitleExtra: _accountError != null
          ? _buildErrorBanner(context, _accountError!)
          : null,
      trailing: authenticated
          ? DeskLinkButton(
              variant: DeskLinkButtonVariant.secondary,
              height: 32,
              borderRadius: DeskLinkRadii.chip,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              onPressed: _loggingOut ? null : () => _confirmAndLogout(store),
              child: Text(
                _loggingOut ? '退出中...' : DeskLinkLabels.logoutButton,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: danger,
                ),
              ),
            )
          : (widget.onRequestLogin != null
              ? DeskLinkButton(
                  variant: DeskLinkButtonVariant.primary,
                  height: 32,
                  borderRadius: DeskLinkRadii.chip,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  onPressed: widget.onRequestLogin,
                  child: const Text(
                    DeskLinkLabels.loginButton,
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                )
              : const SizedBox.shrink()),
    );

    if (widget.isAndroidPureController) {
      return _buildUuCard(context, title: '账号管理', rows: [accountRow]);
    }

    final Widget bindingTrailing;
    final String bindingSubtitle;
    if (!authenticated) {
      bindingSubtitle = '登录后可将本机加入「我的设备」';
      bindingTrailing = const SizedBox.shrink();
    } else if (binding != null) {
      bindingSubtitle = '已加入我的设备 · ${binding.displayName}';
      bindingTrailing = DeskLinkButton(
        variant: DeskLinkButtonVariant.secondary,
        height: 32,
        borderRadius: DeskLinkRadii.chip,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        onPressed:
            busy ? null : () => _handleUnbindCurrentHost(store, binding),
        child: Text(
          '解绑本机',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: danger,
          ),
        ),
      );
    } else {
      bindingSubtitle = '本机尚未加入「我的设备」';
      bindingTrailing = DeskLinkButton(
        variant: DeskLinkButtonVariant.primary,
        height: 32,
        borderRadius: DeskLinkRadii.chip,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        onPressed: busy ? null : () => _handleBindCurrentHost(store),
        child: const Text(
          DeskLinkLabels.bindCurrentDevice,
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
      );
    }

    final bindingRow = _buildUuCardRow(
      context,
      icon: Icons.devices_outlined,
      title: '账号与设备绑定',
      subtitle: bindingSubtitle,
      subtitleExtra:
          _bindError != null ? _buildErrorBanner(context, _bindError!) : null,
      trailing: bindingTrailing,
    );

    return _buildUuCard(
      context,
      title: '账号管理',
      rows: [accountRow, bindingRow],
    );
  }

  Widget _buildAppearanceAndAboutCard(BuildContext context) {
    final themeFixed = !isTest && isOptionFixed(kCommConfKeyTheme);
    final updateService = _effectiveUpdateService;

    Widget buildAboutRow(DeskLinkUpdateSnapshot? snapshot) {
      final rawVersion = version.trim();
      final displayVersion = rawVersion.isNotEmpty
          ? rawVersion
          : (snapshot?.currentVersion.trim() ?? '');
      final hasUpdate = snapshot?.hasUpdate ?? false;
      final latestVer = snapshot?.availableRelease?.version ?? '';
      final isChecking = snapshot?.phase == DeskLinkUpdatePhase.checking;
      final isUpToDate = snapshot?.phase == DeskLinkUpdatePhase.upToDate;

      final Widget? badge;
      if (hasUpdate) {
        badge = DeskLinkTheme.statusPill(
          context,
          label: '可更新',
          color: DeskLinkTheme.actionBlue(context),
        );
      } else if (isUpToDate) {
        badge = DeskLinkTheme.statusPill(
          context,
          label: '已是最新',
          color: DeskLinkTheme.successAccent(context),
        );
      } else {
        badge = null;
      }

      final actionBtn = DeskLinkButton(
        variant: hasUpdate
            ? DeskLinkButtonVariant.primary
            : DeskLinkButtonVariant.secondary,
        height: 32,
        borderRadius: DeskLinkRadii.chip,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        loading: isChecking,
        onPressed: isChecking
            ? null
            : () => showDeskLinkUpdateDialog(
                  context,
                  service: updateService,
                  hasActiveRemoteSession: () =>
                      DeskLinkOutgoingSessionTracker
                          .instance.activePeerIds.isNotEmpty ||
                      (widget.overrideVideoConnCount ??
                              (isTest ? 0 : stateGlobal.videoConnCount.value)) >
                          0 ||
                      (_effectiveServerModel?.clients
                              .any((c) => !c.disconnected) ??
                          false),
                ),
        label: isChecking
            ? '检查中...'
            : (hasUpdate ? '立即更新 v$latestVer' : '检查更新'),
      );

      return _buildUuCardRow(
        context,
        icon: Icons.info_outline_rounded,
        title: '关于 ${DeskLinkLabels.appDisplayName}',
        subtitle: displayVersion.isNotEmpty ? '版本 $displayVersion' : '当前版本',
        tabularSubtitle: true,
        stackTrailingOnNarrow: true,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (badge != null) ...[
              badge,
              const SizedBox(width: DeskLinkSpacing.sm),
            ],
            if (updateService?.enabled != false) actionBtn,
          ],
        ),
      );
    }

    return _buildUuCard(
      context,
      title: '外观与关于',
      rows: [
        _buildUuCardRow(
          context,
          icon: Icons.palette_outlined,
          title: '主题外观',
          stackTrailingOnNarrow: true,
          trailing: _buildSegmentedOptionBar<ThemeMode>(
            context,
            value: _themeMode,
            options: const [
              (ThemeMode.system, '跟随系统'),
              (ThemeMode.light, '浅色'),
              (ThemeMode.dark, '深色'),
            ],
            onChanged: themeFixed ? null : _handleChangeTheme,
          ),
        ),
        if (updateService == null)
          buildAboutRow(null)
        else
          AnimatedBuilder(
            animation: updateService,
            builder: (context, _) => buildAboutRow(updateService.snapshot),
          ),
        const DeskLinkSourceNotice(),
      ],
    );
  }

  Widget _buildSecurityTab(
    BuildContext context,
    DeskLinkAccountStore? store,
  ) {
    final passwordSet =
        widget.overridePermanentPasswordSet ?? _permanentPasswordSet;
    final passwordlessActive =
        (store?.hasAccountPasswordlessAccess ?? false) &&
            (store?.isCurrentDeviceBound ?? false) &&
            passwordSet;
    final canChange = isTest ? true : !isChangePermanentPasswordDisabled();
    final model = _effectiveServerModel;

    Widget buildIncomingSessionCard(ServerModel? activeModel) {
      final activeClients =
          activeModel?.clients.where((c) => !c.disconnected).length ?? 0;
      final videoCount = widget.overrideVideoConnCount ??
          (isTest ? 0 : stateGlobal.videoConnCount.value);
      final sessionCount =
          activeClients > 0 ? activeClients : (videoCount > 0 ? videoCount : 0);
      final hasIncomingSession = sessionCount > 0;

      return _buildUuCard(
        context,
        title: '会话控制',
        rows: [
          _buildUuCardRow(
            context,
            icon: Icons.security_outlined,
            title: '当前被控会话',
            subtitle: hasIncomingSession
                ? '当前有 $sessionCount 个远程会话正在控制本机'
                : '当前无人远程控制本机',
            tabularSubtitle: hasIncomingSession,
            subtitleExtra: _incomingError != null
                ? _buildErrorBanner(context, _incomingError!)
                : null,
            trailing: hasIncomingSession
                ? DeskLinkButton(
                    variant: DeskLinkButtonVariant.danger,
                    height: 32,
                    borderRadius: DeskLinkRadii.chip,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    loading: _disconnectingIncoming,
                    onPressed: _disconnectingIncoming
                        ? null
                        : _handleDisconnectIncoming,
                    child: Text(
                      _disconnectingIncoming
                          ? '断开中...'
                          : DeskLinkLabels.disconnectAllControl,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  )
                : Text(
                    '空闲',
                    style: DeskLinkTypeScale.caption(context),
                  ),
          ),
        ],
      );
    }

    final accent = DeskLinkTheme.actionBlue(context);
    final success = DeskLinkTheme.successAccent(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.isAndroidPureController) ...[
          _buildUuCard(
            context,
            title: '访问安全',
            rows: [
              if (store?.manualOnly != true) _buildUuCardRow(
                context,
                icon: Icons.verified_user_outlined,
                title: '同账号免密直连',
                subtitle: '同一账号下的全部设备互相远控自动免密直连，无需输入密码',
                trailing: DeskLinkTheme.statusPill(
                  context,
                  label: passwordlessActive ? '已启用' : '绑定后自动启用',
                  color: passwordlessActive ? success : accent,
                ),
              ),
              _buildUuCardRow(
                context,
                icon: Icons.lock_outline_rounded,
                title: '无人值守访问密码',
                subtitle: passwordSet ? '已设置访问密码' : '未设置访问密码',
                trailing: canChange
                    ? DeskLinkButton(
                        variant: DeskLinkButtonVariant.secondary,
                        height: 32,
                        borderRadius: DeskLinkRadii.chip,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        onPressed: _handleConfigurePassword,
                        child: Text(
                          '设置 / 修改密码',
                          style: DeskLinkTypeScale.caption(
                            context,
                            color: DeskLinkTheme.textPrimary(context),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
          if (model == null)
            buildIncomingSessionCard(null)
          else
            ChangeNotifierProvider<ServerModel>.value(
              value: model,
              child: Consumer<ServerModel>(
                builder: (context, activeModel, _) =>
                    buildIncomingSessionCard(activeModel),
              ),
            ),
        ],
        _buildUuCard(
          context,
          title: '剪贴板',
          rows: [
            _buildUuCardRow(
              context,
              icon: Icons.content_paste_outlined,
              title: '同步剪贴板',
              subtitle: '开启后可在本地与远程设备间同步文本剪贴板',
              trailing: _buildSwitchWithStateLabel(
                context,
                value: _clipboardSyncEnabled,
                onChanged: _handleToggleClipboardSync,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildKeyboardTab(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildUuCard(
          context,
          title: '输入设置',
          rows: [
            _buildUuCardRow(
              context,
              icon: Icons.keyboard_outlined,
              title: '键盘输入模式',
              subtitle: '选择远控桌面时的默认按键映射方式',
              stackTrailingOnNarrow: true,
              trailing: _buildSegmentedOptionBar<String>(
                context,
                value: _keyboardMode,
                options: const [
                  (kKeyMapMode, '按键映射'),
                  (kKeyLegacyMode, '兼容模式'),
                  (kKeyTranslateMode, '字符输入'),
                ],
                onChanged: _handleSelectKeyboardMode,
              ),
            ),
          ],
        ),
        if (!widget.isAndroidPureController)
          _buildUuCard(
            context,
            title: '快捷键说明',
            rows: [
              _buildUuCardRow(
                context,
                icon: Icons.keyboard_command_key_rounded,
                title: '快捷键参考',
                subtitle: '远控会话及主窗口常用快捷键',
                trailing: const SizedBox.shrink(),
              ),
              _buildShortcutInfoRow(context, '快速搜索设备', 'Ctrl + K'),
              _buildShortcutInfoRow(context, '切换全屏', 'Ctrl + Alt + F'),
              _buildShortcutInfoRow(context, '切换下一个屏幕', 'Ctrl + Alt + →'),
              _buildShortcutInfoRow(context, '刷新设备状态', 'F5 / Ctrl + R'),
              _buildShortcutInfoRow(context, '关闭设置', 'Esc'),
            ],
          ),
      ],
    );
  }

  Widget _buildShortcutInfoRow(
    BuildContext context,
    String action,
    String shortcut,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DeskLinkSpacing.xl,
        vertical: DeskLinkSpacing.md,
      ),
      child: Row(
        children: [
          const SizedBox(width: 38),
          Expanded(
            child: Text(
              action,
              style: DeskLinkTypeScale.body(context),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: DeskLinkSpacing.sm + 2,
              vertical: DeskLinkSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: DeskLinkTheme.subtleColor(context),
              borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
              border: Border.all(
                color: DeskLinkTheme.borderColor(context),
                width: 1,
              ),
            ),
            child: Text(
              shortcut,
              style: DeskLinkTheme.tabularTextStyle(
                context,
                fontSize: DeskLinkTypeScale.sizeCaption,
                fontWeight: FontWeight.w500,
                color: DeskLinkTheme.textSecondary(context),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNetworkTab(
    BuildContext context,
    DeskLinkAccountStore? store,
  ) {
    final tsReady = store?.isTailscaleReady ?? false;
    final tsIp = store?.localTailscaleIp ?? '';
    final accent = DeskLinkTheme.actionBlue(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildUuCard(
          context,
          title: '连接通道',
          rows: [
            if (store?.manualOnly == true) const DeskLinkManualServerButton(),
            _buildUuCardRow(
              context,
              icon: Icons.speed_rounded,
              title: '智能直连引擎',
              subtitle: '自动绑定物理网卡建立低延迟 P2P 直连，不可达时自动切换加密中继加速',
              trailing: DeskLinkTheme.statusPill(
                context,
                label: '自动直连 / 中继',
                color: accent,
              ),
            ),
            if (widget.isAndroidPureController)
              _buildUuCardRow(
                context,
                icon: Icons.lan_outlined,
                title: 'Tailscale 组网状态',
                subtitle: tsReady
                    ? '已就绪 ($tsIp)，远控同组网电脑时将优先尝试直连'
                    : '未检测到活跃的 Tailscale 组网',
                tabularSubtitle: true,
                trailing: DeskLinkButton(
                  variant: DeskLinkButtonVariant.secondary,
                  height: 32,
                  borderRadius: DeskLinkRadii.chip,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  loading: _recheckingTailscale,
                  onPressed: (store == null || _recheckingTailscale)
                      ? null
                      : () => _handleRecheckTailscale(store),
                  child: Text(
                    _recheckingTailscale ? '检测中...' : '重新检测',
                    style: DeskLinkTypeScale.caption(
                      context,
                      color: DeskLinkTheme.textPrimary(context),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
          ],
        ),
        _buildUuCard(
          context,
          title: '性能监控',
          rows: [
            _buildUuCardRow(
              context,
              icon: Icons.analytics_outlined,
              title: '默认开启统计浮窗',
              subtitle: widget.isAndroidPureController
                  ? '进入远控会话时默认在屏幕角落显示帧率、往返延迟与视频丢帧率'
                  : '进入远控窗口时默认在右下角显示帧率、往返延迟与视频丢帧率',
              trailing: _buildSwitchWithStateLabel(
                context,
                value: _showMetricsDefault,
                onChanged: _handleToggleShowMetricsDefault,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSegmentedOptionBar<T>(
    BuildContext context, {
    required T value,
    required List<(T, String)> options,
    required ValueChanged<T>? onChanged,
  }) {
    final isDark = DeskLinkTheme.isDark(context);
    final trackColor = DeskLinkTheme.segmentedTrackBg(context);
    final selectedThumbColor = DeskLinkTheme.segmentedThumbBg(context);
    final animDuration = DeskLinkMotion.effectiveDuration(
      context,
      DeskLinkMotion.crossFade,
    );

    return Container(
      constraints: const BoxConstraints(minHeight: 32),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(DeskLinkRadii.control),
        border: Border.all(
          color: DeskLinkTheme.hairlineColor(context),
          width: 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final item in options)
            MouseRegion(
              cursor: onChanged != null
                  ? SystemMouseCursors.click
                  : SystemMouseCursors.basic,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onChanged == null ? null : () => onChanged(item.$1),
                child: AnimatedContainer(
                  duration: animDuration,
                  curve: DeskLinkMotion.easeOut,
                  padding: const EdgeInsets.symmetric(
                    horizontal: DeskLinkSpacing.sm + 2,
                    vertical: DeskLinkSpacing.xs,
                  ),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: value == item.$1
                        ? selectedThumbColor
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(DeskLinkRadii.chip - 1),
                    border: value == item.$1
                        ? Border.all(
                            color: DeskLinkTheme.borderColor(context),
                            width: 1.0,
                          )
                        : null,
                    boxShadow: value == item.$1
                        ? [
                            BoxShadow(
                              color: Colors.black.withOpacity(
                                isDark ? 0.24 : 0.06,
                              ),
                              blurRadius: 4,
                              offset: const Offset(0, 1),
                            ),
                          ]
                        : const [],
                  ),
                  child: Text(
                    item.$2,
                    style: DeskLinkTypeScale.caption(
                      context,
                      fontWeight:
                          value == item.$1 ? FontWeight.w600 : FontWeight.w500,
                      color: value == item.$1
                          ? DeskLinkTheme.textPrimary(context)
                          : DeskLinkTheme.textMuted(context),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(BuildContext context, String message) {
    final danger = DeskLinkTheme.dangerAccent(context);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: DeskLinkSpacing.md,
        vertical: DeskLinkSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: DeskLinkTheme.dangerBg(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
        border: Border.all(color: danger.withOpacity(0.32), width: 1),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 15, color: danger),
          const SizedBox(width: DeskLinkSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: DeskLinkTypeScale.caption(
                context,
                color: danger,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _UuPillSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const _UuPillSwitch({
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    final isDark = DeskLinkTheme.isDark(context);
    final accent = DeskLinkTheme.actionBlue(context);
    final animDuration = DeskLinkMotion.effectiveDuration(
      context,
      DeskLinkMotion.crossFade,
    );

    return Semantics(
      toggled: value,
      enabled: enabled,
      onTap: enabled ? () => onChanged!(!value) : null,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? () => onChanged!(!value) : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 40),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: Opacity(
                opacity: enabled ? 1.0 : 0.55,
                child: AnimatedContainer(
                  duration: animDuration,
                  curve: DeskLinkMotion.easeOut,
                  width: 44,
                  height: 24,
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: value
                        ? accent
                        : (isDark
                            ? const Color(0xFF343842)
                            : DeskLinkTheme.lightCard),
                    borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                    border: value
                        ? null
                        : Border.all(
                            color: isDark
                                ? DeskLinkTheme.darkBorder
                                : const Color(0xFF9CA3AF),
                            width: 1.5,
                          ),
                  ),
                  child: AnimatedAlign(
                    alignment:
                        value ? Alignment.centerRight : Alignment.centerLeft,
                    duration: animDuration,
                    curve: DeskLinkMotion.easeOut,
                    child: Container(
                      width: value ? 18 : 16,
                      height: value ? 18 : 16,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: value
                            ? Colors.white
                            : (isDark
                                ? DeskLinkTheme.darkTextSecondary
                                : const Color(0xFF6B7280)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
