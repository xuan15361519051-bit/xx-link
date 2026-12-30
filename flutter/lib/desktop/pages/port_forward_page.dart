import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/desklink/desklink_components.dart';
import 'package:flutter_hbb/desklink/desklink_motion.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';

class _PortForward {
  int localPort;
  String remoteHost;
  int remotePort;

  _PortForward({
    required this.localPort,
    required this.remoteHost,
    required this.remotePort,
  });

  _PortForward.fromJson(List<dynamic> json)
      : localPort = json[0] as int,
        remoteHost = json[1] as String,
        remotePort = json[2] as int;
}

class PortForwardPage extends StatefulWidget {
  PortForwardPage({
    Key? key,
    required this.id,
    required this.password,
    this.loginMethod = '',
    required this.tabController,
    required this.isRDP,
    required this.isSharedPassword,
    this.forceRelay,
    this.connToken,
  }) : super(key: key);
  final String id;
  final String? password;
  final String loginMethod;
  final DesktopTabController tabController;
  final bool isRDP;
  final bool? forceRelay;
  final bool? isSharedPassword;
  final String? connToken;
  final SimpleWrapper<State<PortForwardPage>?> _lastState = SimpleWrapper(null);

  FFI get ffi => (_lastState.value! as _PortForwardPageState)._ffi;

  @override
  State<PortForwardPage> createState() {
    final state = _PortForwardPageState();
    _lastState.value = state;
    return state;
  }
}

class _PortForwardPageState extends State<PortForwardPage>
    with AutomaticKeepAliveClientMixin {
  final ScrollController _scrollController = ScrollController();
  RxList<_PortForward> pfs = RxList.empty(growable: true);
  late FFI _ffi;
  bool _dialogBusy = false;

  @override
  void initState() {
    super.initState();
    _ffi = FFI(null);
    _ffi.start(widget.id,
        isPortForward: true,
        password: widget.password,
        loginMethod: widget.loginMethod,
        isSharedPassword: widget.isSharedPassword,
        forceRelay: widget.forceRelay,
        connToken: widget.connToken,
        isRdp: widget.isRDP);
    Get.put<FFI>(_ffi, tag: 'pf_${widget.id}');
    debugPrint("Port forward page init success with id ${widget.id}");
    if (!widget.isRDP) {
      refreshTunnelConfig();
    }
    // Call onSelected in post frame callback, since we cannot guarantee that the callback will not call setState.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.tabController.onSelected?.call(widget.id);
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _ffi.close();
    _ffi.dialogManager.dismissAll();
    Get.delete<FFI>(tag: 'pf_${widget.id}');
    super.dispose();
  }

  String _resolvePeerTitle() {
    final alias = bind.mainGetPeerOptionSync(id: widget.id, key: 'alias').trim();
    if (alias.isNotEmpty) return alias;
    final formatted = formatID(widget.id);
    return formatted.isNotEmpty ? formatted : widget.id;
  }

  bool get _isTunnelReady => !_ffi.closed && _ffi.ffiModel.pi.isSet.isTrue;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      backgroundColor: DeskLinkTheme.windowBg(context),
      body: AnimatedBuilder(
        animation: _ffi.ffiModel,
        builder: (context, _) => Obx(() {
          return Padding(
            padding: const EdgeInsets.all(DeskLinkSpacing.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(context),
                const SizedBox(height: DeskLinkSpacing.md),
                buildPrompt(context),
                Expanded(
                  child: Container(
                    decoration: DeskLinkTheme.cardDecoration(context),
                    clipBehavior: Clip.antiAlias,
                    child:
                        widget.isRDP ? buildRdp(context) : buildTunnel(context),
                  ),
                ),
              ],
            ),
          );
        }),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final isActive = widget.isRDP || pfs.isNotEmpty;
    final statusColor = !isActive
        ? DeskLinkTheme.offlineColor
        : (_isTunnelReady
            ? DeskLinkTheme.onlineColor
            : DeskLinkTheme.offlineColor);
    final statusLabel = !isActive
        ? '未配置规则'
        : (_ffi.closed
            ? '已断开'
            : (_isTunnelReady ? '监听中' : '连接中'));

    return Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: DeskLinkTheme.accentSoftBg(context),
            borderRadius: BorderRadius.circular(DeskLinkRadii.control),
          ),
          alignment: Alignment.center,
          child: Icon(
            widget.isRDP
                ? Icons.desktop_windows_rounded
                : Icons.swap_horiz_rounded,
            size: 20,
            color: DeskLinkTheme.actionBlue(context),
          ),
        ),
        const SizedBox(width: DeskLinkSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      widget.isRDP ? translate('New RDP') : '端口转发规则',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DeskLinkTypeScale.headline(context),
                    ),
                  ),
                  const SizedBox(width: DeskLinkSpacing.sm),
                  DeskLinkTheme.statusPill(
                    context,
                    label: statusLabel,
                    color: statusColor,
                    icon: _isTunnelReady && isActive
                        ? Icons.sensors_rounded
                        : Icons.circle_outlined,
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                _resolvePeerTitle(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DeskLinkTypeScale.caption(
                  context,
                  tabular: true,
                  color: DeskLinkTheme.textMuted(context),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: DeskLinkSpacing.md),
        if (widget.isRDP)
          DeskLinkButton(
            variant: DeskLinkButtonVariant.primary,
            height: 36,
            icon: Icons.desktop_windows_rounded,
            label: translate('New RDP'),
            onPressed: () => bind.sessionNewRdp(sessionId: _ffi.sessionId),
          )
        else
          DeskLinkButton(
            variant: DeskLinkButtonVariant.primary,
            height: 36,
            icon: Icons.add_rounded,
            label: '添加规则',
            onPressed: () => unawaited(_showAddRuleDialog(context)),
          ),
      ],
    );
  }

  Widget buildPrompt(BuildContext context) {
    if (pfs.isEmpty && !widget.isRDP) {
      return const SizedBox.shrink();
    }
    final ready = _isTunnelReady;
    final accentColor =
        ready ? DeskLinkTheme.onlineColor : DeskLinkTheme.offlineColor;
    final bannerBg = ready
        ? DeskLinkTheme.readyBg(context)
        : DeskLinkTheme.subtleColor(context);
    final bannerBorder = ready
        ? DeskLinkTheme.onlineColor.withOpacity(0.32)
        : DeskLinkTheme.borderColor(context);

    return Container(
      margin: const EdgeInsets.only(bottom: DeskLinkSpacing.md),
      padding: const EdgeInsets.symmetric(
        horizontal: DeskLinkSpacing.lg,
        vertical: DeskLinkSpacing.md,
      ),
      decoration: BoxDecoration(
        color: bannerBg,
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(color: bannerBorder, width: 1.0),
      ),
      child: Row(
        children: [
          Icon(
            ready ? Icons.sensors_rounded : Icons.hourglass_top_rounded,
            size: 18,
            color: accentColor,
          ),
          const SizedBox(width: DeskLinkSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  ready ? translate('Listening ...') : '正在建立隧道连接…',
                  style: DeskLinkTypeScale.title(
                    context,
                    color: DeskLinkTheme.textPrimary(context),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  translate('not_close_tcp_tip'),
                  style: DeskLinkTypeScale.caption(
                    context,
                    color: DeskLinkTheme.textSecondary(context),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: DeskLinkSpacing.md),
          if (!widget.isRDP)
            Text(
              '共 ${pfs.length} 条',
              style: DeskLinkTypeScale.caption(
                context,
                tabular: true,
                color: DeskLinkTheme.textMuted(context),
                fontWeight: FontWeight.w600,
              ),
            ),
        ],
      ),
    );
  }

  Widget buildTunnel(BuildContext context) {
    if (pfs.isEmpty) {
      return DeskLinkEmptyState(
        icon: Icons.swap_horiz_rounded,
        title: '暂无端口转发规则',
        description: '添加本地端口到远程主机端口的映射规则，通道就绪后将自动监听。',
        actionLabel: '添加规则',
        onAction: () => unawaited(_showAddRuleDialog(context)),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTunnelHeaderRow(context),
        Expanded(
          child: ListView.separated(
            controller: _scrollController,
            padding: const EdgeInsets.symmetric(vertical: DeskLinkSpacing.xs),
            itemCount: pfs.length,
            separatorBuilder: (_, __) => Divider(
              height: 1,
              thickness: 1,
              color: DeskLinkTheme.hairlineColor(context),
            ),
            itemBuilder: (context, index) =>
                buildTunnelDataRow(context, pfs[index], index),
          ),
        ),
      ],
    );
  }

  Widget _buildTunnelHeaderRow(BuildContext context) {
    final headerStyle = DeskLinkTypeScale.caption(
      context,
      color: DeskLinkTheme.textMuted(context),
      fontWeight: FontWeight.w600,
    );
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: DeskLinkSpacing.lg,
        vertical: 10,
      ),
      decoration: BoxDecoration(
        color: DeskLinkTheme.subtleColor(context),
        border: Border(
          bottom: BorderSide(
            color: DeskLinkTheme.hairlineColor(context),
            width: 1.0,
          ),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 110,
            child: Text(translate('Local Port'), style: headerStyle),
          ),
          Expanded(
            flex: 3,
            child: Text(
              '${translate('Remote Host')} : ${translate('Remote Port')}',
              style: headerStyle,
            ),
          ),
          SizedBox(
            width: 100,
            child: Text('状态', style: headerStyle),
          ),
          SizedBox(
            width: 72,
            child: Align(
              alignment: Alignment.centerRight,
              child: Text(translate('Action'), style: headerStyle),
            ),
          ),
        ],
      ),
    );
  }

  Widget buildTunnelDataRow(BuildContext context, _PortForward pf, int index) {
    final active = _isTunnelReady;
    final statusColor =
        active ? DeskLinkTheme.onlineColor : DeskLinkTheme.offlineColor;
    final statusLabel =
        _ffi.closed ? '已停止' : (active ? '监听中' : '连接中');

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DeskLinkSpacing.lg,
        vertical: DeskLinkSpacing.md,
      ),
      child: Row(
        children: [
          SizedBox(
            width: 110,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: DeskLinkTheme.subtleColor(context),
                  borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
                  border: Border.all(
                    color: DeskLinkTheme.borderColor(context),
                    width: 1.0,
                  ),
                ),
                child: Text(
                  '${pf.localPort}',
                  style: DeskLinkTheme.monoStyle(
                    context,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: DeskLinkTheme.textPrimary(context),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            flex: 3,
            child: Row(
              children: [
                Text(
                  '${pf.localPort}',
                  style: DeskLinkTypeScale.body(
                    context,
                    tabular: true,
                    fontWeight: FontWeight.w600,
                    color: DeskLinkTheme.textPrimary(context),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Icon(
                    Icons.arrow_forward_rounded,
                    size: 15,
                    color: DeskLinkTheme.textMuted(context),
                  ),
                ),
                Flexible(
                  child: Text(
                    '${pf.remoteHost}:${pf.remotePort}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DeskLinkTheme.monoStyle(
                      context,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: DeskLinkTheme.textSecondary(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 100,
            child: Align(
              alignment: Alignment.centerLeft,
              child: DeskLinkTheme.statusPill(
                context,
                label: statusLabel,
                color: statusColor,
                icon: active ? Icons.circle : Icons.circle_outlined,
              ),
            ),
          ),
          SizedBox(
            width: 72,
            child: Align(
              alignment: Alignment.centerRight,
              child: Tooltip(
                message: translate('Delete'),
                child: _PortForwardDeleteButton(
                  onPressed: () => unawaited(_confirmRemoveRule(context, pf)),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showAddRuleDialog(BuildContext context) async {
    if (_dialogBusy || !mounted) return;
    _dialogBusy = true;
    try {
      final draft = await showDeskLinkDialog<_PortForward>(
        context: context,
        builder: (_) => _AddPortForwardDialog(
          existingLocalPorts: pfs.map((e) => e.localPort).toSet(),
        ),
      );
      if (draft == null || !mounted) return;
      await bind.sessionAddPortForward(
        sessionId: _ffi.sessionId,
        localPort: draft.localPort,
        remoteHost: draft.remoteHost,
        remotePort: draft.remotePort,
      );
      if (mounted) {
        refreshTunnelConfig();
      }
    } finally {
      _dialogBusy = false;
    }
  }

  Future<void> _confirmRemoveRule(
    BuildContext context,
    _PortForward pf,
  ) async {
    if (_dialogBusy || !mounted) return;
    _dialogBusy = true;
    try {
      final confirmed = await showDeskLinkActionConfirmDialog(
        context: context,
        title: translate('Confirm Delete'),
        message: '确定移除端口转发规则「${pf.localPort} -> ${pf.remoteHost}:${pf.remotePort}」吗？',
        confirmLabel: translate('Delete'),
        cancelLabel: translate('Cancel'),
        destructive: true,
        icon: Icons.delete_outline_rounded,
      );
      if (!confirmed || !mounted) return;
      await bind.sessionRemovePortForward(
        sessionId: _ffi.sessionId,
        localPort: pf.localPort,
      );
      if (mounted) {
        refreshTunnelConfig();
      }
    } finally {
      _dialogBusy = false;
    }
  }

  void refreshTunnelConfig() {
    try {
      final String peer = bind.mainGetPeerSync(id: widget.id);
      if (peer.trim().isEmpty) {
        pfs.value = [];
        return;
      }
      final Map<String, dynamic> config = jsonDecode(peer);
      final List<dynamic> infos =
          (config['port_forwards'] as List?) ?? const [];
      final List<_PortForward> result = [];
      for (final e in infos) {
        result.add(_PortForward.fromJson(e as List<dynamic>));
      }
      pfs.value = result;
    } catch (e) {
      debugPrint('Failed to parse port forward config: $e');
    }
  }

  Widget buildRdp(BuildContext context) {
    final active = _isTunnelReady;
    final statusColor =
        active ? DeskLinkTheme.onlineColor : DeskLinkTheme.offlineColor;
    final statusLabel =
        _ffi.closed ? '已停止' : (active ? '就绪' : '连接中');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTunnelHeaderRow(context),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: DeskLinkSpacing.lg,
            vertical: DeskLinkSpacing.md,
          ),
          child: Row(
            children: [
              SizedBox(
                width: 110,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: DeskLinkTheme.subtleColor(context),
                      borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
                      border: Border.all(
                        color: DeskLinkTheme.borderColor(context),
                        width: 1.0,
                      ),
                    ),
                    child: Text(
                      '动态端口',
                      style: DeskLinkTypeScale.caption(
                        context,
                        fontWeight: FontWeight.w600,
                        color: DeskLinkTheme.textPrimary(context),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                flex: 3,
                child: Row(
                  children: [
                    Text(
                      'RDP',
                      style: DeskLinkTheme.monoStyle(
                        context,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Icon(
                        Icons.arrow_forward_rounded,
                        size: 15,
                        color: DeskLinkTheme.textMuted(context),
                      ),
                    ),
                    Text(
                      'localhost:3389',
                      style: DeskLinkTheme.monoStyle(
                        context,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: DeskLinkTheme.textSecondary(context),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: 100,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: DeskLinkTheme.statusPill(
                    context,
                    label: statusLabel,
                    color: statusColor,
                  ),
                ),
              ),
              SizedBox(
                width: 72,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: DeskLinkButton(
                    variant: DeskLinkButtonVariant.secondary,
                    height: 32,
                    borderRadius: DeskLinkRadii.chip,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    label: '启动',
                    onPressed: () =>
                        bind.sessionNewRdp(sessionId: _ffi.sessionId),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  bool get wantKeepAlive => true;
}

class _PortForwardDeleteButton extends StatefulWidget {
  final VoidCallback onPressed;

  const _PortForwardDeleteButton({required this.onPressed});

  @override
  State<_PortForwardDeleteButton> createState() =>
      _PortForwardDeleteButtonState();
}

class _PortForwardDeleteButtonState extends State<_PortForwardDeleteButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final danger = DeskLinkTheme.dangerAccent(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: DeskLinkPressScale(
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: _hovered
                  ? DeskLinkTheme.dangerBg(context)
                  : DeskLinkTheme.subtleColor(context),
              borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
              border: Border.all(
                color: _hovered
                    ? danger.withOpacity(0.36)
                    : DeskLinkTheme.borderColor(context),
                width: 1.0,
              ),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.delete_outline_rounded,
              size: 16,
              color: _hovered ? danger : DeskLinkTheme.textSecondary(context),
            ),
          ),
        ),
      ),
    );
  }
}

class _AddPortForwardDialog extends StatefulWidget {
  final Set<int> existingLocalPorts;

  const _AddPortForwardDialog({required this.existingLocalPorts});

  @override
  State<_AddPortForwardDialog> createState() => _AddPortForwardDialogState();
}

class _AddPortForwardDialogState extends State<_AddPortForwardDialog> {
  final TextEditingController _localPortController = TextEditingController();
  final TextEditingController _remoteHostController = TextEditingController();
  final TextEditingController _remotePortController = TextEditingController();
  String? _localPortError;
  String? _remoteHostError;
  String? _remotePortError;

  @override
  void dispose() {
    _localPortController.dispose();
    _remoteHostController.dispose();
    _remotePortController.dispose();
    super.dispose();
  }

  int? _parsePort(String raw) {
    final value = int.tryParse(raw.trim());
    if (value == null || value < 1 || value > 65535) return null;
    return value;
  }

  void _submit() {
    final localPort = _parsePort(_localPortController.text);
    final remotePort = _parsePort(_remotePortController.text);
    final rawHost = _remoteHostController.text.trim();
    final remoteHost = rawHost.isEmpty ? 'localhost' : rawHost;

    String? localErr;
    String? hostErr;
    String? remoteErr;

    if (localPort == null) {
      localErr = '请输入有效端口 (1-65535)';
    } else if (widget.existingLocalPorts.contains(localPort)) {
      localErr = '本地端口 $localPort 已存在';
    }
    if (remoteHost.contains(RegExp(r'\s'))) {
      hostErr = '主机地址不能包含空格';
    }
    if (remotePort == null) {
      remoteErr = '请输入有效端口 (1-65535)';
    }

    if (localErr != null || hostErr != null || remoteErr != null) {
      setState(() {
        _localPortError = localErr;
        _remoteHostError = hostErr;
        _remotePortError = remoteErr;
      });
      return;
    }

    Navigator.of(context).pop(
      _PortForward(
        localPort: localPort!,
        remoteHost: remoteHost,
        remotePort: remotePort!,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final portFormatters = <TextInputFormatter>[
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(5),
    ];
    final portTextStyle = DeskLinkTheme.tabularTextStyle(context);

    return DeskLinkDialog(
      title: '添加端口转发规则',
      icon: Icons.add_link_rounded,
      onCancel: () => Navigator.of(context).pop(),
      onSubmit: _submit,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _localPortController,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: portFormatters,
            style: portTextStyle,
            decoration: DeskLinkInputDecoration.of(
              context,
              labelText: translate('Local Port'),
              hintText: '例如 8080',
              errorText: _localPortError,
            ),
            onChanged: (_) {
              if (_localPortError != null) {
                setState(() => _localPortError = null);
              }
            },
          ).workaroundFreezeLinuxMint(),
          const SizedBox(height: DeskLinkSpacing.md),
          TextField(
            controller: _remoteHostController,
            style: DeskLinkTypeScale.body(context),
            decoration: DeskLinkInputDecoration.of(
              context,
              labelText: translate('Remote Host'),
              hintText: 'localhost',
              errorText: _remoteHostError,
            ),
            onChanged: (_) {
              if (_remoteHostError != null) {
                setState(() => _remoteHostError = null);
              }
            },
          ).workaroundFreezeLinuxMint(),
          const SizedBox(height: DeskLinkSpacing.md),
          TextField(
            controller: _remotePortController,
            keyboardType: TextInputType.number,
            inputFormatters: portFormatters,
            style: portTextStyle,
            decoration: DeskLinkInputDecoration.of(
              context,
              labelText: translate('Remote Port'),
              hintText: '例如 80',
              errorText: _remotePortError,
            ),
            onChanged: (_) {
              if (_remotePortError != null) {
                setState(() => _remotePortError = null);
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
          onPressed: () => Navigator.of(context).pop(),
          label: translate('Cancel'),
        ),
        DeskLinkButton(
          variant: DeskLinkButtonVariant.primary,
          height: 36,
          onPressed: _submit,
          label: translate('Add'),
        ),
      ],
    );
  }
}
