import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import 'desklink_account_client.dart';
import 'desklink_account_store.dart';
import 'desklink_components.dart';
import 'desklink_theme.dart';

/// Pure-Dart snapshot of the Windows host readiness, unattended password,
/// and active incoming control sessions.
class HostControlStatusSnapshot {
  final String deviceId;
  final bool serviceStopped;
  final int connectStatus;
  final bool permanentPasswordSet;
  final String approveMode;
  final String verificationMethod;
  final List<Client> clients;
  final int videoConnCount;

  const HostControlStatusSnapshot({
    required this.deviceId,
    required this.serviceStopped,
    required this.connectStatus,
    required this.permanentPasswordSet,
    required this.approveMode,
    required this.verificationMethod,
    required this.clients,
    this.videoConnCount = 0,
  });

  factory HostControlStatusSnapshot.fromServerModel(
    ServerModel model, {
    required bool serviceStopped,
    required bool permanentPasswordSet,
    int videoConnCount = 0,
  }) {
    return HostControlStatusSnapshot(
      deviceId: model.serverId.text.trim(),
      serviceStopped: serviceStopped,
      connectStatus: model.connectStatus,
      permanentPasswordSet: permanentPasswordSet,
      approveMode: model.approveMode,
      verificationMethod: model.verificationMethod,
      clients: List<Client>.unmodifiable(model.clients),
      videoConnCount: videoConnCount,
    );
  }

  bool get isDeviceIdReady {
    if (deviceId.isEmpty || deviceId == '-') return false;
    final lower = deviceId.toLowerCase();
    return !lower.contains('generating') && !deviceId.contains('...');
  }

  List<Client> get activeClients =>
      clients.where((c) => !c.disconnected).toList(growable: false);

  int get activeSessionCount {
    final activeCount = activeClients.length;
    if (activeCount > 0) return activeCount;
    return videoConnCount > 0 ? videoConnCount : 0;
  }

  bool get isUnderRemoteControl => activeSessionCount > 0;

  bool get isServiceReady => !serviceStopped && connectStatus == 1;

  String get serviceStatusLabel {
    if (serviceStopped) return DeskLinkLabels.serviceStopped;
    if (connectStatus == 1) return DeskLinkLabels.serviceReady;
    if (connectStatus == 0) return DeskLinkLabels.serviceConnecting;
    return DeskLinkLabels.serviceNotReady;
  }

  bool get isUnattendedEnabled =>
      permanentPasswordSet &&
      approveMode != 'click' &&
      verificationMethod != kUseTemporaryPassword;

  String get unattendedStatusLabel {
    if (!permanentPasswordSet) {
      return DeskLinkLabels.unattendedDisabled;
    }
    if (approveMode == 'click' ||
        verificationMethod == kUseTemporaryPassword) {
      return DeskLinkLabels.unattendedPolicyBlocked;
    }
    return DeskLinkLabels.unattendedEnabled;
  }

  String get controlBannerTitle {
    if (!isUnderRemoteControl) {
      return DeskLinkLabels.noActiveControl;
    }
    return '当前正在被远程控制（$activeSessionCount 个会话）';
  }

  List<String> get activePeerLabels {
    return activeClients.map((c) {
      final formattedId = c.peerId.isNotEmpty ? formatID(c.peerId) : '';
      if (c.name.isNotEmpty && formattedId.isNotEmpty) {
        return '${c.name} ($formattedId)';
      }
      if (c.name.isNotEmpty) return c.name;
      if (formattedId.isNotEmpty) return formattedId;
      return '会话 #${c.id}';
    }).toList(growable: false);
  }
}

/// Windows Host Status & Active Remote Control Banner for [DesktopHomePage].
class HostStatusCard extends StatefulWidget {
  final ServerModel? serverModel;
  final bool? initialPermanentPasswordSet;
  final int? overrideVideoConnCount;
  final bool? overrideServiceStopped;
  final Future<bool> Function()? fetchPermanentPasswordSet;
  final VoidCallback? onConfigurePassword;
  final Future<void> Function()? onDisconnectAll;
  final void Function(String id)? onCopyId;
  final bool compact;
  final DeskLinkAccountStore? accountStore;
  final Future<String> Function()? closeAllIncoming;

  const HostStatusCard({
    Key? key,
    this.serverModel,
    this.initialPermanentPasswordSet,
    this.overrideVideoConnCount,
    this.overrideServiceStopped,
    this.fetchPermanentPasswordSet,
    this.onConfigurePassword,
    this.onDisconnectAll,
    this.onCopyId,
    this.compact = false,
    this.accountStore,
    this.closeAllIncoming,
  }) : super(key: key);

  @override
  State<HostStatusCard> createState() => _HostStatusCardState();
}

class _HostStatusCardState extends State<HostStatusCard> {
  late bool _permanentPasswordSet;
  bool _disconnecting = false;
  bool _bindingBusy = false;
  String? _bindingError;
  String _lastAccountKey = '';
  Timer? _pollTimer;

  ServerModel get _serverModel => widget.serverModel ?? gFFI.serverModel;

  DeskLinkAccountStore? get _effectiveAccountStore {
    if (widget.accountStore != null) return widget.accountStore;
    if (isTest) return null;
    if (widget.overrideServiceStopped != null ||
        widget.overrideVideoConnCount != null ||
        widget.initialPermanentPasswordSet != null) {
      return null;
    }
    return DeskLinkAccountStore.instance;
  }

  @override
  void initState() {
    super.initState();
    _permanentPasswordSet = widget.initialPermanentPasswordSet ?? false;
    _syncAccountKey();
    _effectiveAccountStore?.addListener(_onAccountStoreChanged);
    if (!isTest && widget.initialPermanentPasswordSet == null) {
      _refreshPasswordStatus();
      _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        _refreshPasswordStatus();
      });
    }
  }

  @override
  void didUpdateWidget(covariant HostStatusCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.accountStore, widget.accountStore)) {
      (oldWidget.accountStore ?? (isTest ? null : DeskLinkAccountStore.instance))
          ?.removeListener(_onAccountStoreChanged);
      _effectiveAccountStore?.addListener(_onAccountStoreChanged);
      _bindingError = null;
      _syncAccountKey();
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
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
      _bindingError = null;
    }
  }

  void _onAccountStoreChanged() {
    _syncAccountKey();
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _refreshPasswordStatus() async {
    try {
      final bool isSet;
      if (widget.fetchPermanentPasswordSet != null) {
        isSet = await widget.fetchPermanentPasswordSet!();
      } else {
        isSet =
            (await bind.mainGetCommon(key: 'permanent-password-set')) == 'true';
      }
      if (mounted && isSet != _permanentPasswordSet) {
        setState(() {
          _permanentPasswordSet = isSet;
        });
      }
    } catch (e) {
      debugPrint('HostStatusCard password status check failed: $e');
    }
  }

  bool _readServiceStopped() {
    if (widget.overrideServiceStopped != null) {
      return widget.overrideServiceStopped!;
    }
    if (Get.isRegistered<RxBool>(tag: 'stop-service')) {
      return Get.find<RxBool>(tag: 'stop-service').value;
    }
    return false;
  }

  int _readVideoConnCount() {
    if (widget.overrideVideoConnCount != null) {
      return widget.overrideVideoConnCount!;
    }
    return stateGlobal.videoConnCount.value;
  }

  void _handleCopyId(String id) {
    if (widget.onCopyId != null) {
      widget.onCopyId!(id);
      return;
    }
    Clipboard.setData(ClipboardData(text: trimID(id)));
    showToast('${formatID(id)}\n${translate('Copied')}');
  }

  void _handleConfigurePassword() {
    if (widget.onConfigurePassword != null) {
      widget.onConfigurePassword!();
      return;
    }
    setPasswordDialog(notEmptyCallback: () {
      _refreshPasswordStatus();
    });
  }

  Future<void> _handleDisconnectAll(HostControlStatusSnapshot snapshot) async {
    if (_disconnecting) return;
    setState(() {
      _disconnecting = true;
    });
    try {
      if (widget.onDisconnectAll != null) {
        await widget.onDisconnectAll!();
        return;
      }

      if (isWindows || widget.closeAllIncoming != null) {
        try {
          final res = widget.closeAllIncoming != null
              ? await widget.closeAllIncoming!()
              : await bind.mainGetCommon(key: 'close-all-incoming');
          if (res.trim() == 'ok') {
            await _serverModel.updateClientState();
            if (!isTest && widget.overrideVideoConnCount == null) {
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
              setState(() {});
              showToast('已主动断开所有受控会话');
            }
            return;
          }
        } catch (e) {
          debugPrint('HostStatusCard close-all-incoming failed: $e');
        }
      }

      if (_serverModel.clients.isNotEmpty) {
        await _serverModel.closeAll();
        if (mounted) {
          setState(() {});
          showToast('已主动断开所有受控会话');
        }
        return;
      }

      // Desktop main window runs in a separate process from `--cm`.
      // Attempt client state sync first; if still empty, guide user to CM window.
      await _serverModel.updateClientState();
      if (_serverModel.clients.isNotEmpty) {
        await _serverModel.closeAll();
        if (mounted) {
          setState(() {});
          showToast('已主动断开所有受控会话');
        }
        return;
      }

      if (mounted) {
        await showDeskLinkDialog<void>(
          context: context,
          builder: (ctx) => DeskLinkDialog(
            title: '断开远程控制会话',
            icon: Icons.info_outline_rounded,
            iconColor: DeskLinkTheme.actionBlue(ctx),
            onCancel: () => Navigator.of(ctx).pop(),
            onSubmit: () => Navigator.of(ctx).pop(),
            content: const Text(
              '当前会话由独立的连接管理窗口 (--cm) 托管。\n'
              '请在任务栏弹出的「连接管理」窗口中点击「断开」，即可立即切断远端接入。',
            ),
            actions: [
              DeskLinkButton(
                variant: DeskLinkButtonVariant.primary,
                height: 36,
                onPressed: () => Navigator.of(ctx).pop(),
                label: '知道了',
              ),
            ],
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _disconnecting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<ServerModel>.value(
      value: _serverModel,
      child: Consumer<ServerModel>(
        builder: (context, model, _) {
          if (widget.overrideServiceStopped != null &&
              widget.overrideVideoConnCount != null) {
            final snapshot = HostControlStatusSnapshot.fromServerModel(
              model,
              serviceStopped: widget.overrideServiceStopped!,
              permanentPasswordSet: _permanentPasswordSet,
              videoConnCount: widget.overrideVideoConnCount!,
            );
            return _buildCard(context, snapshot);
          }
          return Obx(() {
            final snapshot = HostControlStatusSnapshot.fromServerModel(
              model,
              serviceStopped: _readServiceStopped(),
              permanentPasswordSet: _permanentPasswordSet,
              videoConnCount: _readVideoConnCount(),
            );
            return _buildCard(context, snapshot);
          });
        },
      ),
    );
  }

  DeskLinkDeviceInfo? _resolveCurrentBinding(
    DeskLinkAccountStore store,
    HostControlStatusSnapshot snapshot,
  ) {
    final direct = store.currentDeviceBinding;
    if (direct != null) return direct;
    if (!snapshot.isDeviceIdReady) return null;
    final normSnapshotId =
        DeskLinkAccountStore.normalizePeerId(snapshot.deviceId);
    for (final d in store.windowsDevices) {
      if (DeskLinkAccountStore.normalizePeerId(d.peerId) == normSnapshotId) {
        return d;
      }
    }
    return null;
  }

  Future<void> _handleBindCurrentHost(DeskLinkAccountStore store) async {
    if (_bindingBusy) return;
    setState(() {
      _bindingBusy = true;
      _bindingError = null;
    });
    try {
      await store.bindCurrentHost();
      if (!isTest && mounted) {
        showToast('已将本机加入「我的设备」');
      }
    } on DeskLinkApiException catch (e) {
      if (mounted) {
        setState(() {
          _bindingError = e.isDeviceOwnedByOtherAccount
              ? '冲突 (${e.errorCode})：${e.message}'
              : e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _bindingError = '绑定本机失败，请检查网络连接';
        });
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
    final confirmed = await showDeskLinkDialog<bool>(
      context: context,
      builder: (ctx) => DeskLinkDialog(
        title: '解绑本机',
        icon: Icons.link_off_rounded,
        iconColor: DeskLinkTheme.dangerAccent(ctx),
        onCancel: () => Navigator.of(ctx).pop(false),
        onSubmit: () => Navigator.of(ctx).pop(true),
        content: Text.rich(
          TextSpan(
            children: [
              TextSpan(text: '确定将本机「${binding.displayName}」（'),
              TextSpan(
                text: formatID(binding.peerId),
                style: DeskLinkTheme.tabularTextStyle(
                  ctx,
                  fontSize: DeskLinkTypeScale.sizeBody,
                  fontWeight: FontWeight.w600,
                  color: DeskLinkTheme.textPrimary(ctx),
                ),
              ),
              const TextSpan(
                text: '）从当前账号的「我的设备」移除吗？\n本机设备 ID 与固定密码设置保持不变。',
              ),
            ],
          ),
        ),
        actions: [
          DeskLinkButton(
            variant: DeskLinkButtonVariant.secondary,
            height: 36,
            onPressed: () => Navigator.of(ctx).pop(false),
            label: '取消',
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: DeskLinkTheme.dangerAccent(ctx),
              foregroundColor: Colors.white,
              elevation: 0,
              minimumSize: const Size(0, 36),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(DeskLinkRadii.control),
              ),
            ),
            child: const Text(DeskLinkLabels.unbindButton),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() {
      _bindingBusy = true;
      _bindingError = null;
    });
    try {
      await store.unbindDevice(binding.peerId);
      if (!isTest && mounted) {
        showToast('已解绑本机');
      }
    } on DeskLinkApiException catch (e) {
      if (mounted) {
        setState(() => _bindingError = e.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _bindingError = '解绑本机失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        setState(() => _bindingBusy = false);
      }
    }
  }

  Widget _buildCard(BuildContext context, HostControlStatusSnapshot snapshot) {
    final store = _effectiveAccountStore;
    final serviceColor = snapshot.serviceStopped
        ? DeskLinkTheme.dangerAccent(context)
        : snapshot.isServiceReady
            ? DeskLinkTheme.successAccent(context)
            : snapshot.connectStatus == 0
                ? DeskLinkTheme.warnAccent(context)
                : DeskLinkTheme.dangerAccent(context);

    final passwordColor = snapshot.isUnattendedEnabled
        ? DeskLinkTheme.successAccent(context)
        : DeskLinkTheme.warnAccent(context);

    final canChangePassword = isTest ? true : !isChangePermanentPasswordDisabled();
    final danger = DeskLinkTheme.dangerAccent(context);
    final cardPad = widget.compact ? DeskLinkSpacing.md : DeskLinkSpacing.lg;

    return Container(
      margin: widget.compact
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(
              DeskLinkSpacing.lg,
              DeskLinkSpacing.md,
              DeskLinkSpacing.lg,
              DeskLinkSpacing.xs,
            ),
      padding: EdgeInsets.all(cardPad),
      decoration: BoxDecoration(
        color: DeskLinkTheme.cardColor(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(
          color: snapshot.isUnderRemoteControl
              ? danger.withOpacity(0.65)
              : DeskLinkTheme.borderColor(context),
          width: 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.desktop_windows_rounded,
                size: 14,
                color: DeskLinkTheme.textMuted(context),
              ),
              const SizedBox(width: DeskLinkSpacing.xs),
              Expanded(
                child: Text(
                  DeskLinkLabels.hostCardTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DeskLinkTypeScale.caption(
                    context,
                    fontWeight: FontWeight.w600,
                    color: DeskLinkTheme.textMuted(context),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: DeskLinkSpacing.sm),
          Container(
            height: 1,
            color: DeskLinkTheme.hairlineColor(context),
          ),
          const SizedBox(height: DeskLinkSpacing.md),
          _buildTopStatusSection(
            context,
            snapshot: snapshot,
            serviceColor: serviceColor,
            passwordColor: passwordColor,
            canChangePassword: canChangePassword,
          ),
          if (store != null) ...[
            const SizedBox(height: DeskLinkSpacing.md),
            _buildAccountBindingSection(context, snapshot, store),
          ],
          const SizedBox(height: DeskLinkSpacing.md),
          _buildControlBanner(context, snapshot),
        ],
      ),
    );
  }

  Widget _buildAccountBindingSection(
    BuildContext context,
    HostControlStatusSnapshot snapshot,
    DeskLinkAccountStore store,
  ) {
    if (!store.isAuthenticated) {
      if (widget.compact) return const SizedBox.shrink();
      return Text(
        '登录账号后可将本机加入「我的设备」并在手机或桌面端一键连接',
        style: TextStyle(
          fontSize: 11.5,
          color: DeskLinkTheme.textMuted(context),
        ),
      );
    }

    final binding = _resolveCurrentBinding(store, snapshot);
    final busy = _bindingBusy || store.isLoading;
    final trimmedAlias = binding?.alias.trim() ?? '';
    final accent = DeskLinkTheme.actionBlue(context);
    final success = DeskLinkTheme.successAccent(context);
    final danger = DeskLinkTheme.dangerAccent(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: DeskLinkSpacing.md,
            vertical: DeskLinkSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: DeskLinkTheme.subtleColor(context),
            borderRadius: BorderRadius.circular(DeskLinkRadii.control),
            border: Border.all(
              color: binding != null
                  ? success.withOpacity(0.35)
                  : DeskLinkTheme.hairlineColor(context),
            ),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final infoWidget = binding == null
                  ? Row(
                      children: [
                        Icon(
                          Icons.devices_other_rounded,
                          size: 15,
                          color: DeskLinkTheme.textMuted(context),
                        ),
                        const SizedBox(width: DeskLinkSpacing.sm),
                        Expanded(
                          child: Text(
                            snapshot.isDeviceIdReady
                                ? '本机尚未加入账号「我的设备」'
                                : '正在等待本机设备 ID 就绪...',
                            style: DeskLinkTypeScale.caption(context),
                          ),
                        ),
                      ],
                    )
                  : Wrap(
                      spacing: DeskLinkSpacing.sm,
                      runSpacing: DeskLinkSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        DeskLinkTheme.statusPill(
                          context,
                          label: '已绑定 · ${store.currentUser?.username ?? ''}',
                          color: success,
                          icon: Icons.verified_rounded,
                        ),
                        if (trimmedAlias.isNotEmpty)
                          DeskLinkTheme.statusPill(
                            context,
                            label: '备注：$trimmedAlias',
                            color: accent,
                            icon: Icons.label_outline_rounded,
                          )
                        else if (binding.hostname.trim().isNotEmpty)
                          DeskLinkTheme.statusPill(
                            context,
                            label: binding.hostname.trim(),
                            color: accent,
                          ),
                      ],
                    );

              final actionWidget = binding == null
                  ? DeskLinkButton(
                      variant: DeskLinkButtonVariant.primary,
                      height: 30,
                      borderRadius: DeskLinkRadii.chip,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      loading: _bindingBusy,
                      icon: _bindingBusy ? null : Icons.add_to_queue_rounded,
                      onPressed: (busy || !snapshot.isDeviceIdReady)
                          ? null
                          : () => _handleBindCurrentHost(store),
                      child: const Text(
                        DeskLinkLabels.bindCurrentDevice,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    )
                  : DeskLinkButton(
                      variant: DeskLinkButtonVariant.secondary,
                      height: 30,
                      borderRadius: DeskLinkRadii.chip,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      onPressed: busy
                          ? null
                          : () => _handleUnbindCurrentHost(store, binding),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.link_off_rounded,
                            size: 13,
                            color: danger,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            DeskLinkLabels.boundCurrentDeviceUnbind,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: danger,
                            ),
                          ),
                        ],
                      ),
                    );

              if (constraints.maxWidth < 420) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    infoWidget,
                    const SizedBox(height: DeskLinkSpacing.sm),
                    Align(
                      alignment: Alignment.centerRight,
                      child: actionWidget,
                    ),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: infoWidget),
                  const SizedBox(width: DeskLinkSpacing.sm),
                  actionWidget,
                ],
              );
            },
          ),
        ),
        if (_bindingError != null) ...[
          const SizedBox(height: DeskLinkSpacing.sm),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: DeskLinkSpacing.md,
              vertical: DeskLinkSpacing.sm,
            ),
            decoration: BoxDecoration(
              color: DeskLinkTheme.dangerBg(context),
              borderRadius: BorderRadius.circular(DeskLinkRadii.control),
              border: Border.all(color: danger.withOpacity(0.55)),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.gpp_maybe_rounded,
                  size: 16,
                  color: danger,
                ),
                const SizedBox(width: DeskLinkSpacing.sm),
                Expanded(
                  child: Text(
                    _bindingError!,
                    style: DeskLinkTypeScale.caption(
                      context,
                      color: danger,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭提示',
                  icon: Icon(Icons.close_rounded, size: 15, color: danger),
                  constraints:
                      const BoxConstraints(minWidth: 24, minHeight: 24),
                  padding: EdgeInsets.zero,
                  onPressed: () => setState(() => _bindingError = null),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTopStatusSection(
    BuildContext context, {
    required HostControlStatusSnapshot snapshot,
    required Color serviceColor,
    required Color passwordColor,
    required bool canChangePassword,
  }) {
    final accent = DeskLinkTheme.actionBlue(context);
    final idSection = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          DeskLinkLabels.hostDeviceIdLabel,
          style: DeskLinkTypeScale.caption(
            context,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: DeskLinkSpacing.xs),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SelectableText(
                snapshot.deviceId.isEmpty ? '...' : snapshot.deviceId,
                style: DeskLinkTheme.tabularTextStyle(
                  context,
                  fontSize: widget.compact ? 16 : 20,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                  color: accent,
                ),
              ),
            ),
            const SizedBox(width: DeskLinkSpacing.sm),
            DeskLinkButton(
              variant: DeskLinkButtonVariant.secondary,
              height: 28,
              borderRadius: DeskLinkRadii.chip,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tooltip: DeskLinkLabels.copyDeviceId,
              icon: Icons.copy_rounded,
              onPressed: snapshot.isDeviceIdReady
                  ? () => _handleCopyId(snapshot.deviceId)
                  : null,
              child: Text(
                '复制',
                style: DeskLinkTypeScale.caption(
                  context,
                  color: snapshot.isDeviceIdReady
                      ? DeskLinkTheme.textPrimary(context)
                      : DeskLinkTheme.textMuted(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ],
    );

    final statusPills = Wrap(
      spacing: DeskLinkSpacing.sm,
      runSpacing: DeskLinkSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        DeskLinkTheme.statusPill(
          context,
          label: snapshot.serviceStatusLabel,
          color: serviceColor,
          icon: snapshot.isServiceReady
              ? Icons.verified_user_rounded
              : Icons.portable_wifi_off_rounded,
        ),
        DeskLinkTheme.statusPill(
          context,
          label: snapshot.unattendedStatusLabel,
          color: passwordColor,
          icon: snapshot.isUnattendedEnabled
              ? Icons.lock_rounded
              : Icons.lock_open_rounded,
        ),
        if (canChangePassword)
          DeskLinkButton(
            variant: DeskLinkButtonVariant.ghost,
            height: 28,
            borderRadius: DeskLinkRadii.chip,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            onPressed: _handleConfigurePassword,
            icon: Icons.key_rounded,
            child: Text(
              snapshot.permanentPasswordSet
                  ? DeskLinkLabels.updatePassword
                  : DeskLinkLabels.configurePassword,
              style: DeskLinkTypeScale.caption(
                context,
                color: accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    );

    if (widget.compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          idSection,
          const SizedBox(height: DeskLinkSpacing.sm),
          statusPills,
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 480) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              idSection,
              const SizedBox(height: DeskLinkSpacing.sm),
              statusPills,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            idSection,
            const SizedBox(width: DeskLinkSpacing.lg),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: statusPills,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildControlBanner(
    BuildContext context,
    HostControlStatusSnapshot snapshot,
  ) {
    final success = DeskLinkTheme.successAccent(context);
    final danger = DeskLinkTheme.dangerAccent(context);

    if (!snapshot.isUnderRemoteControl) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(
          horizontal: DeskLinkSpacing.md,
          vertical: DeskLinkSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: DeskLinkTheme.subtleColor(context),
          borderRadius: BorderRadius.circular(DeskLinkRadii.control),
          border: Border.all(color: DeskLinkTheme.hairlineColor(context)),
        ),
        child: Row(
          children: [
            Icon(
              Icons.shield_outlined,
              size: 15,
              color: success,
            ),
            const SizedBox(width: DeskLinkSpacing.sm),
            Expanded(
              child: Text(
                snapshot.controlBannerTitle,
                style: DeskLinkTypeScale.caption(
                  context,
                  fontWeight: FontWeight.w500,
                  tabular: true,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final peerSummary = snapshot.activePeerLabels.isNotEmpty
        ? '控制方：${snapshot.activePeerLabels.join(' · ')}'
        : '远端控制会话正在进行中';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: DeskLinkSpacing.md,
        vertical: DeskLinkSpacing.sm + 2,
      ),
      decoration: BoxDecoration(
        color: DeskLinkTheme.dangerBg(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.control),
        border: Border.all(
          color: danger.withOpacity(0.65),
          width: 1.0,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            Icons.warning_amber_rounded,
            size: 18,
            color: danger,
          ),
          const SizedBox(width: DeskLinkSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  snapshot.controlBannerTitle,
                  style: DeskLinkTheme.tabularTextStyle(
                    context,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: danger,
                  ),
                ),
                const SizedBox(height: DeskLinkSpacing.s2),
                Text(
                  peerSummary,
                  style: DeskLinkTheme.tabularTextStyle(
                    context,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: DeskLinkSpacing.sm),
          DeskLinkButton(
            variant: DeskLinkButtonVariant.danger,
            height: 32,
            borderRadius: DeskLinkRadii.chip,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            loading: _disconnecting,
            icon: _disconnecting ? null : Icons.link_off_rounded,
            onPressed:
                _disconnecting ? null : () => _handleDisconnectAll(snapshot),
            child: const Text(
              DeskLinkLabels.disconnectAll,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
