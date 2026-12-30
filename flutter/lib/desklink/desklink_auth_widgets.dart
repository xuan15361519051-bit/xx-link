import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/models/platform_model.dart';

import 'desklink_account_client.dart';
import 'desklink_account_store.dart';
import 'desklink_components.dart';
import 'desklink_glass.dart';
import 'desklink_theme.dart';

enum DeskLinkDevicePresence {
  online,
  hbbsOffline,
  offline,
}

class DeskLinkResolvedDeviceStatus {
  final DeskLinkDevicePresence presence;
  final bool isOnline;
  final String label;
  final String detail;

  const DeskLinkResolvedDeviceStatus({
    required this.presence,
    required this.isOnline,
    required this.label,
    required this.detail,
  });
}

/// Combines account-backend heartbeat presence with live `hbbs`
/// `bind.queryOnlines` reachability when available.
DeskLinkResolvedDeviceStatus resolveDeskLinkDeviceStatus(
  DeskLinkDeviceInfo device, {
  bool? hbbsOnline,
}) {
  if (hbbsOnline == true) {
    return const DeskLinkResolvedDeviceStatus(
      presence: DeskLinkDevicePresence.online,
      isOnline: true,
      label: DeskLinkLabels.online,
      detail: 'hbbs 在线',
    );
  }
  if (hbbsOnline == false) {
    if (device.online) {
      return const DeskLinkResolvedDeviceStatus(
        presence: DeskLinkDevicePresence.hbbsOffline,
        isOnline: false,
        label: '服务未就绪',
        detail: '账号心跳正常，但 hbbs 未检测到在线',
      );
    }
    return const DeskLinkResolvedDeviceStatus(
      presence: DeskLinkDevicePresence.offline,
      isOnline: false,
      label: DeskLinkLabels.offline,
      detail: '设备已离线',
    );
  }
  if (device.online) {
    return const DeskLinkResolvedDeviceStatus(
      presence: DeskLinkDevicePresence.online,
      isOnline: true,
      label: DeskLinkLabels.online,
      detail: '心跳在线',
    );
  }
  return const DeskLinkResolvedDeviceStatus(
    presence: DeskLinkDevicePresence.offline,
    isOnline: false,
    label: DeskLinkLabels.offline,
    detail: '设备已离线',
  );
}

/// Clean private-account login form with zero registration UI or manual
/// ID/server fallback.
class DeskLinkLoginCard extends StatefulWidget {
  final DeskLinkAccountStore? accountStore;
  @Deprecated('Removed in V3')
  final void Function(String id)? onConnectById;
  @Deprecated('Removed in V3')
  final VoidCallback? onOpenServerSettings;
  final VoidCallback? onLoginSuccess;
  @Deprecated('Removed in V3')
  final Widget? manualConnectFallback;
  final double maxWidth;
  final bool compact;
  final bool fullBleed;
  final bool autofocus;

  const DeskLinkLoginCard({
    Key? key,
    this.accountStore,
    @Deprecated('Removed in V3') this.onConnectById,
    @Deprecated('Removed in V3') this.onOpenServerSettings,
    this.onLoginSuccess,
    @Deprecated('Removed in V3') this.manualConnectFallback,
    this.maxWidth = 400,
    this.compact = false,
    this.fullBleed = false,
    this.autofocus = true,
  }) : super(key: key);

  @override
  State<DeskLinkLoginCard> createState() => _DeskLinkLoginCardState();
}

class _DeskLinkLoginCardState extends State<DeskLinkLoginCard> {
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final FocusNode _usernameFocusNode = FocusNode();
  final FocusNode _passwordFocusNode = FocusNode();

  bool _obscurePassword = true;
  bool _submitting = false;
  String? _inlineError;

  DeskLinkAccountStore get _store =>
      widget.accountStore ?? DeskLinkAccountStore.instance;

  @override
  void dispose() {
    _usernameFocusNode.dispose();
    _passwordFocusNode.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    if (username.isEmpty) {
      setState(() => _inlineError = '请输入用户名');
      return;
    }
    if (password.isEmpty) {
      setState(() => _inlineError = '请输入密码');
      return;
    }

    setState(() {
      _submitting = true;
      _inlineError = null;
    });
    _store.clearLastError();

    try {
      await _store.login(username: username, password: password);
      if (!mounted) return;
      _passwordController.clear();
      widget.onLoginSuccess?.call();
    } on DeskLinkApiException catch (e) {
      if (mounted) {
        setState(() => _inlineError = e.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _inlineError = '登录失败，请检查网络或认证服务器状态');
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = DeskLinkTheme.isDark(context);
    final card = AnimatedBuilder(
      animation: _store,
      builder: (context, _) {
        final busy = _submitting || _store.isLoading;
        final danger = DeskLinkTheme.dangerAccent(context);
        final storeError = _store.lastError?.trim();
        final visibleError =
            (_inlineError != null && _inlineError!.trim().isNotEmpty)
                ? _inlineError!.trim()
                : (!_store.isAuthenticated &&
                        storeError != null &&
                        storeError.isNotEmpty
                    ? storeError
                    : null);
        return ConstrainedBox(
          constraints: BoxConstraints(maxWidth: widget.maxWidth),
          child: Container(
            padding: EdgeInsets.all(
              widget.compact ? DeskLinkSpacing.xl : DeskLinkSpacing.xxl + 4,
            ),
            decoration: BoxDecoration(
              color: DeskLinkTheme.cardColor(context),
              borderRadius: BorderRadius.circular(DeskLinkRadii.dialog),
              border: Border.all(
                color: DeskLinkTheme.borderColor(context),
                width: 1.0,
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: Colors.black.withOpacity(isDark ? 0.30 : 0.06),
                  blurRadius: isDark ? 24 : 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Column(
                  children: [
                    const DeskLinkBrandMark(size: 46, borderRadius: 12),
                    SizedBox(
                      height: widget.compact
                          ? DeskLinkSpacing.md
                          : DeskLinkSpacing.lg,
                    ),
                    Text(
                      DeskLinkLabels.loginTitle,
                      textAlign: TextAlign.center,
                      style: DeskLinkTypeScale.headline(context).copyWith(
                        fontSize: widget.compact ? 18 : 20,
                        letterSpacing: -0.3,
                      ),
                    ),
                  ],
                ),
                SizedBox(
                  height:
                      widget.compact ? DeskLinkSpacing.lg : DeskLinkSpacing.xl,
                ),
                _DeskLinkAuthTextField(
                  controller: _usernameController,
                  focusNode: _usernameFocusNode,
                  autofocus: widget.autofocus,
                  enabled: !busy,
                  hintText: DeskLinkLabels.usernameLabel,
                  prefixIcon: Icons.person_outline_rounded,
                  autofillHints: const [AutofillHints.username],
                  textInputAction: TextInputAction.next,
                  onSubmitted: (_) => _passwordFocusNode.requestFocus(),
                  onChanged: (_) {
                    if (_inlineError != null) {
                      setState(() => _inlineError = null);
                    }
                    _store.clearLastError();
                  },
                ),
                const SizedBox(height: DeskLinkSpacing.md),
                _DeskLinkAuthTextField(
                  controller: _passwordController,
                  focusNode: _passwordFocusNode,
                  enabled: !busy,
                  obscureText: _obscurePassword,
                  hintText: DeskLinkLabels.passwordLabel,
                  prefixIcon: Icons.lock_outline_rounded,
                  autofillHints: const [AutofillHints.password],
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                  onChanged: (_) {
                    if (_inlineError != null) {
                      setState(() => _inlineError = null);
                    }
                    _store.clearLastError();
                  },
                  suffixIcon: IconButton(
                    tooltip: _obscurePassword ? '显示密码' : '隐藏密码',
                    splashColor: Colors.transparent,
                    highlightColor: Colors.transparent,
                    hoverColor: Colors.transparent,
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 18,
                      color: DeskLinkTheme.textMuted(context),
                    ),
                    onPressed: busy
                        ? null
                        : () => setState(
                            () => _obscurePassword = !_obscurePassword),
                  ),
                ),
                if (visibleError != null) ...[
                  const SizedBox(height: DeskLinkSpacing.md),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: DeskLinkSpacing.md,
                      vertical: DeskLinkSpacing.sm,
                    ),
                    decoration: BoxDecoration(
                      color: Color.alphaBlend(
                        danger.withOpacity(isDark ? 0.14 : 0.08),
                        DeskLinkTheme.cardColor(context),
                      ),
                      borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                      border: Border.all(
                        color: danger.withOpacity(isDark ? 0.38 : 0.28),
                        width: 1.0,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          size: 15,
                          color: danger,
                        ),
                        const SizedBox(width: DeskLinkSpacing.sm),
                        Expanded(
                          child: Text(
                            visibleError,
                            style: DeskLinkTypeScale.caption(
                              context,
                              color: danger,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                SizedBox(
                  height:
                      widget.compact ? DeskLinkSpacing.lg : DeskLinkSpacing.xl,
                ),
                DeskLinkButton(
                  variant: DeskLinkButtonVariant.primary,
                  height: 42,
                  borderRadius: DeskLinkRadii.control,
                  expanded: true,
                  loading: _submitting,
                  onPressed: busy ? null : _submit,
                  label: _submitting
                      ? DeskLinkLabels.loggingIn
                      : DeskLinkLabels.loginButton,
                ),
              ],
            ),
          ),
        );
      },
    );

    if (!widget.fullBleed) {
      return card;
    }

    return DeskLinkLiquidCanvas(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(DeskLinkSpacing.xxl),
          child: card,
        ),
      ),
    );
  }
}

class _DeskLinkAuthTextField extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool enabled;
  final bool obscureText;
  final String hintText;
  final IconData prefixIcon;
  final List<String> autofillHints;
  final TextInputAction textInputAction;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Widget? suffixIcon;

  const _DeskLinkAuthTextField({
    required this.controller,
    this.focusNode,
    this.autofocus = false,
    required this.enabled,
    this.obscureText = false,
    required this.hintText,
    required this.prefixIcon,
    required this.autofillHints,
    required this.textInputAction,
    this.onChanged,
    this.onSubmitted,
    this.suffixIcon,
  });

  @override
  State<_DeskLinkAuthTextField> createState() => _DeskLinkAuthTextFieldState();
}

class _DeskLinkAuthTextFieldState extends State<_DeskLinkAuthTextField> {
  FocusNode? _ownedFocusNode;
  bool _focused = false;

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _effectiveFocusNode.addListener(_handleFocusChange);
    _focused = _effectiveFocusNode.hasFocus;
  }

  @override
  void didUpdateWidget(covariant _DeskLinkAuthTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownedFocusNode)
          ?.removeListener(_handleFocusChange);
      if (widget.focusNode != null) {
        _ownedFocusNode?.dispose();
        _ownedFocusNode = null;
      }
      _effectiveFocusNode.addListener(_handleFocusChange);
      _focused = _effectiveFocusNode.hasFocus;
    }
  }

  @override
  void dispose() {
    _effectiveFocusNode.removeListener(_handleFocusChange);
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  void _handleFocusChange() {
    if (mounted && _focused != _effectiveFocusNode.hasFocus) {
      setState(() => _focused = _effectiveFocusNode.hasFocus);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = DeskLinkTheme.actionBlue(context);
    return TextField(
      controller: widget.controller,
      focusNode: _effectiveFocusNode,
      autofocus: widget.autofocus,
      enabled: widget.enabled,
      obscureText: widget.obscureText,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: widget.autofillHints,
      textInputAction: widget.textInputAction,
      textAlignVertical: TextAlignVertical.center,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
      cursorColor: accent,
      style: DeskLinkTypeScale.body(
        context,
        fontWeight: FontWeight.w500,
      ),
      decoration: DeskLinkInputDecoration.of(
        context,
        hintText: widget.hintText,
        enabled: widget.enabled,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: DeskLinkSpacing.md,
          vertical: 11.0,
        ),
        prefixIcon: Icon(
          widget.prefixIcon,
          size: 18,
          color: _focused ? accent : DeskLinkTheme.textMuted(context),
        ),
        suffixIcon: widget.suffixIcon,
      ).copyWith(
        prefixIconConstraints: const BoxConstraints(
          minWidth: 40,
          minHeight: 40,
        ),
        suffixIconConstraints: const BoxConstraints(
          minWidth: 40,
          minHeight: 40,
        ),
      ),
    );
  }
}

/// Compact logged-in account & server-config status bar.
class DeskLinkAccountHeaderBar extends StatefulWidget {
  final DeskLinkAccountStore? accountStore;
  final Future<void> Function()? onRefreshDevices;
  final Future<void> Function()? onLogout;
  final bool compact;

  const DeskLinkAccountHeaderBar({
    Key? key,
    this.accountStore,
    this.onRefreshDevices,
    this.onLogout,
    this.compact = false,
  }) : super(key: key);

  @override
  State<DeskLinkAccountHeaderBar> createState() =>
      _DeskLinkAccountHeaderBarState();
}

class _DeskLinkAccountHeaderBarState extends State<DeskLinkAccountHeaderBar> {
  String? _inlineError;
  String? _lastLoggedSyncError;
  bool _retrying = false;
  bool _refreshing = false;
  bool _loggingOut = false;

  DeskLinkAccountStore get _store =>
      widget.accountStore ?? DeskLinkAccountStore.instance;

  Future<void> _handleRetrySync() async {
    if (_retrying) return;
    setState(() {
      _retrying = true;
      _inlineError = null;
    });
    try {
      final ok = await _store.retrySyncConfig();
      if (!ok && mounted) {
        debugPrint(
            'DeskLinkAccountHeaderBar retrySyncConfig failed: ${_store.configSyncError}');
        setState(() => _inlineError = '配置加载失败，请重试或重新登录');
      }
    } catch (e) {
      debugPrint('DeskLinkAccountHeaderBar retrySyncConfig exception: $e');
      if (mounted) {
        setState(() => _inlineError = '配置加载失败，请重试或重新登录');
      }
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  Future<void> _handleRefresh() async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _inlineError = null;
    });
    try {
      if (widget.onRefreshDevices != null) {
        await widget.onRefreshDevices!();
      } else {
        await _store.refreshDevices();
      }
    } on DeskLinkApiException catch (e) {
      debugPrint('DeskLinkAccountHeaderBar refresh failed: $e');
      if (mounted) setState(() => _inlineError = e.message);
    } catch (e) {
      debugPrint('DeskLinkAccountHeaderBar refresh exception: $e');
      if (mounted) setState(() => _inlineError = '刷新设备列表失败');
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _handleLogout() async {
    if (_loggingOut) return;
    setState(() {
      _loggingOut = true;
      _inlineError = null;
    });
    try {
      if (widget.onLogout != null) {
        await widget.onLogout!();
      } else {
        await _store.logout();
      }
    } finally {
      if (mounted) setState(() => _loggingOut = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _store,
      builder: (context, _) {
        final user = _store.currentUser;
        if (!_store.isAuthenticated || user == null) {
          return const SizedBox.shrink();
        }

        final syncErr = _store.configSyncError;
        if (syncErr != null && syncErr != _lastLoggedSyncError) {
          _lastLoggedSyncError = syncErr;
          debugPrint('DeskLinkAccountHeaderBar configSyncError: $syncErr');
        } else if (syncErr == null) {
          _lastLoggedSyncError = null;
        }
        final busy = _store.isLoading || _retrying || _refreshing || _loggingOut;
        final accent = DeskLinkTheme.actionBlue(context);
        final danger = DeskLinkTheme.dangerAccent(context);
        final initial = user.username.trim().isNotEmpty
            ? user.username.trim().substring(0, 1).toUpperCase()
            : '?';

        final isDark = DeskLinkTheme.isDark(context);
        final cardBg = syncErr != null
            ? Color.alphaBlend(
                danger.withOpacity(isDark ? 0.12 : 0.06),
                DeskLinkTheme.cardColor(context),
              )
            : DeskLinkTheme.cardColor(context);
        final cardBorder = syncErr != null
            ? danger.withOpacity(isDark ? 0.36 : 0.28)
            : DeskLinkTheme.borderColor(context);

        return Container(
          padding: EdgeInsets.symmetric(
            horizontal: widget.compact ? DeskLinkSpacing.md : DeskLinkSpacing.lg,
            vertical: widget.compact ? DeskLinkSpacing.sm : 10.0,
          ),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(DeskLinkRadii.card),
            border: Border.all(color: cardBorder, width: 1.0),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final accountBadge = Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: accent,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          initial,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: DeskLinkSpacing.sm),
                      Flexible(
                        child: Text(
                          user.username,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DeskLinkTypeScale.body(
                            context,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  );

                  final actionButtons = Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DeskLinkButton(
                        variant: DeskLinkButtonVariant.secondary,
                        height: 30,
                        borderRadius: DeskLinkRadii.chip,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        tooltip: DeskLinkLabels.refreshDevices,
                        loading: _refreshing,
                        icon: _refreshing ? null : Icons.refresh_rounded,
                        onPressed: busy ? null : _handleRefresh,
                        child: Text(
                          widget.compact
                              ? '刷新'
                              : DeskLinkLabels.refreshDevices,
                          style: DeskLinkTypeScale.caption(
                            context,
                            color: DeskLinkTheme.textPrimary(context),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: DeskLinkSpacing.sm),
                      DeskLinkButton(
                        variant: DeskLinkButtonVariant.ghost,
                        height: 30,
                        borderRadius: DeskLinkRadii.chip,
                        padding: const EdgeInsets.symmetric(horizontal: 9),
                        icon: Icons.logout_rounded,
                        onPressed: busy ? null : _handleLogout,
                        child: Text(
                          DeskLinkLabels.logoutButton,
                          style: DeskLinkTypeScale.caption(
                            context,
                            color: DeskLinkTheme.textMuted(context),
                          ),
                        ),
                      ),
                    ],
                  );

                  if (constraints.maxWidth < 430) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        accountBadge,
                        const SizedBox(height: DeskLinkSpacing.sm),
                        Align(
                          alignment: Alignment.centerRight,
                          child: actionButtons,
                        ),
                      ],
                    );
                  }

                  return Row(
                    children: [
                      Expanded(child: accountBadge),
                      const SizedBox(width: DeskLinkSpacing.sm),
                      actionButtons,
                    ],
                  );
                },
              ),
              if (syncErr != null) ...[
                const SizedBox(height: DeskLinkSpacing.sm),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: DeskLinkSpacing.md,
                    vertical: DeskLinkSpacing.sm,
                  ),
                  decoration: BoxDecoration(
                    color: Color.alphaBlend(
                      danger.withOpacity(isDark ? 0.14 : 0.08),
                      DeskLinkTheme.cardColor(context),
                    ),
                    borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                    border: Border.all(
                      color: danger.withOpacity(isDark ? 0.36 : 0.28),
                      width: 1.0,
                    ),
                  ),
                  child: Wrap(
                    spacing: DeskLinkSpacing.sm,
                    runSpacing: DeskLinkSpacing.sm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Icon(
                        Icons.sync_problem_rounded,
                        size: 16,
                        color: danger,
                      ),
                      Text(
                        '配置加载失败，请重试或重新登录',
                        style: DeskLinkTypeScale.caption(
                          context,
                          color: danger,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      DeskLinkButton(
                        variant: DeskLinkButtonVariant.secondary,
                        height: 28,
                        borderRadius: DeskLinkRadii.chip,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        loading: _retrying,
                        onPressed: busy ? null : _handleRetrySync,
                        child: Text(
                          DeskLinkLabels.retryLabel,
                          style: DeskLinkTypeScale.caption(
                            context,
                            color: DeskLinkTheme.textPrimary(context),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      DeskLinkButton(
                        variant: DeskLinkButtonVariant.ghost,
                        height: 28,
                        borderRadius: DeskLinkRadii.chip,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        onPressed: busy ? null : _handleLogout,
                        child: Text(
                          DeskLinkLabels.reloginLabel,
                          style: DeskLinkTypeScale.caption(
                            context,
                            color: danger,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_inlineError != null) ...[
                const SizedBox(height: DeskLinkSpacing.xs),
                Text(
                  _inlineError!,
                  style: DeskLinkTypeScale.caption(context, color: danger),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Compact UU-style list of the logged-in account's bound Windows PCs.
class DeskLinkMyDevicesSection extends StatefulWidget {
  final DeskLinkAccountStore? accountStore;
  final void Function(DeskLinkDeviceInfo device)? onConnectDevice;
  final Future<void> Function(List<String> ids)? onQueryHbbsOnlines;
  final Map<String, bool>? overrideHbbsOnlineStates;
  final String title;
  final bool compact;
  final bool showHeader;

  const DeskLinkMyDevicesSection({
    Key? key,
    this.accountStore,
    this.onConnectDevice,
    this.onQueryHbbsOnlines,
    this.overrideHbbsOnlineStates,
    this.title = DeskLinkLabels.myDevicesTitle,
    this.compact = false,
    this.showHeader = true,
  }) : super(key: key);

  @override
  State<DeskLinkMyDevicesSection> createState() =>
      _DeskLinkMyDevicesSectionState();
}

class _DeskLinkMyDevicesSectionState extends State<DeskLinkMyDevicesSection> {
  static const String _cbQueryOnlines = 'callback_query_onlines';

  late final String _handlerName;
  final Map<String, bool> _hbbsOnlineStates = <String, bool>{};
  Set<String> _lastQueriedIds = <String>{};
  String _lastScopedUserKey = '';
  Timer? _pollTimer;

  String? _inlineFeedback;
  bool _inlineIsError = false;
  DeskLinkDeviceInfo? _offlineCandidate;
  String? _busyPeerId;

  DeskLinkAccountStore get _store =>
      widget.accountStore ?? DeskLinkAccountStore.instance;

  @override
  void initState() {
    super.initState();
    _handlerName = 'desklink_my_devices_${identityHashCode(this)}';
    _syncUserScope();
    if (!isTest) {
      platformFFI.registerEventHandler(_cbQueryOnlines, _handlerName, (evt) async {
        _handleHbbsOnlineEvent(evt);
      });
      _pollTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        _queryHbbsOnlines(force: true);
      });
    }
    _store.addListener(_onStoreChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queryHbbsOnlines(force: true);
    });
  }

  @override
  void didUpdateWidget(covariant DeskLinkMyDevicesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.accountStore, widget.accountStore)) {
      (oldWidget.accountStore ?? DeskLinkAccountStore.instance)
          .removeListener(_onStoreChanged);
      _store.addListener(_onStoreChanged);
      _resetTransientState();
      _syncUserScope();
      _queryHbbsOnlines(force: true);
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _store.removeListener(_onStoreChanged);
    if (!isTest) {
      platformFFI.unregisterEventHandler(_cbQueryOnlines, _handlerName);
    }
    super.dispose();
  }

  void _resetTransientState() {
    _hbbsOnlineStates.clear();
    _lastQueriedIds = <String>{};
    _inlineFeedback = null;
    _inlineIsError = false;
    _offlineCandidate = null;
    _busyPeerId = null;
  }

  void _syncUserScope() {
    final user = _store.currentUser;
    final nextKey = (_store.isAuthenticated && user != null)
        ? DeskLinkAccountStore.computeSafeUserKey(user)
        : '';
    if (nextKey != _lastScopedUserKey) {
      _lastScopedUserKey = nextKey;
      _resetTransientState();
    }
  }

  void _onStoreChanged() {
    _syncUserScope();
    if (mounted) {
      setState(() {});
      _queryHbbsOnlines();
    }
  }

  void _handleHbbsOnlineEvent(Map<String, dynamic> evt) {
    if (!mounted) return;
    var changed = false;

    void apply(dynamic rawList, bool online) {
      if (rawList == null) return;
      for (final part in rawList.toString().split(',')) {
        final id = DeskLinkAccountStore.normalizePeerId(part);
        if (id.isEmpty) continue;
        if (_hbbsOnlineStates[id] != online) {
          _hbbsOnlineStates[id] = online;
          changed = true;
        }
      }
    }

    apply(evt['onlines'], true);
    apply(evt['offlines'], false);

    if (changed && mounted) {
      setState(() {});
    }
  }

  Future<void> _queryHbbsOnlines({bool force = false}) async {
    if (!_store.isAuthenticated || !_store.hasValidServerConfig) return;
    if (isTest && widget.onQueryHbbsOnlines == null) return;

    final ids = _store.windowsDevices
        .map((d) => DeskLinkAccountStore.normalizePeerId(d.peerId))
        .where((id) => id.isNotEmpty)
        .toSet();
    if (ids.isEmpty) return;
    if (!force && setEquals(ids, _lastQueriedIds)) return;

    _lastQueriedIds = ids;
    try {
      if (widget.onQueryHbbsOnlines != null) {
        await widget.onQueryHbbsOnlines!(ids.toList(growable: false));
      } else {
        await bind.queryOnlines(ids: ids.toList(growable: false));
      }
    } catch (e) {
      debugPrint('DeskLinkMyDevicesSection queryOnlines failed: $e');
    }
  }

  bool? _effectiveHbbsState(String normalizedPeerId) {
    if (!_store.hasValidServerConfig) return null;
    if (widget.overrideHbbsOnlineStates != null) {
      if (widget.overrideHbbsOnlineStates!.containsKey(normalizedPeerId)) {
        return widget.overrideHbbsOnlineStates![normalizedPeerId];
      }
    }
    return _hbbsOnlineStates[normalizedPeerId];
  }

  void _connectToDevice(
    DeskLinkDeviceInfo device,
    DeskLinkResolvedDeviceStatus status, {
    bool forceWhenOffline = false,
  }) {
    if (_store.configSyncError != null) {
      setState(() {
        _inlineFeedback = '服务器配置尚未同步，请先在上方点击「同步失败 · 重试」';
        _inlineIsError = true;
        _offlineCandidate = null;
      });
      return;
    }

    if (!status.isOnline && !forceWhenOffline) {
      setState(() {
        _inlineFeedback =
            '${device.displayName}（${formatID(device.peerId)}）当前离线：${status.detail}';
        _inlineIsError = true;
        _offlineCandidate = device;
      });
      return;
    }

    setState(() {
      _inlineFeedback =
          '正在连接 ${device.displayName}（${formatID(device.peerId)}）...';
      _inlineIsError = false;
      _offlineCandidate = null;
    });

    if (widget.onConnectDevice != null) {
      if (!isTest) {
        unawaited(_store.preparePeerDirectRoute(device));
      }
      widget.onConnectDevice!(device);
      return;
    }
    if (!isTest) {
      unawaited(_connectAfterRoutePrep(device));
    }
  }

  Future<void> _connectAfterRoutePrep(DeskLinkDeviceInfo device) async {
    try {
      await _store.preparePeerDirectRoute(device);
    } catch (e) {
      debugPrint('DeskLinkMyDevicesSection preparePeerDirectRoute failed: $e');
    }
    if (mounted) {
      final autoPassword = _store.resolveSameAccountConnectPassword(device);
      await connect(
        context,
        device.peerId,
        password: autoPassword,
        isSharedPassword: autoPassword != null ? true : null,
        displayName: device.displayName,
      );
    }
  }

  Future<void> _renameDeviceDialog(DeskLinkDeviceInfo device) async {
    final newAlias = await showDeskLinkDialog<String>(
      context: context,
      builder: (ctx) => _DeskLinkRenameDeviceDialog(
        peerId: device.peerId,
        initialAlias: device.alias,
      ),
    );

    if (newAlias == null) return;

    setState(() {
      _busyPeerId = device.peerId;
      _inlineFeedback = null;
      _offlineCandidate = null;
    });
    try {
      await _store.renameDevice(device.peerId, newAlias);
      if (mounted) {
        setState(() {
          _inlineFeedback = newAlias.isEmpty
              ? '已清除设备备注'
              : '已更新备注：$newAlias';
          _inlineIsError = false;
        });
      }
    } on DeskLinkApiException catch (e) {
      if (mounted) {
        setState(() {
          _inlineFeedback = e.message;
          _inlineIsError = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busyPeerId = null);
      }
    }
  }

  Future<void> _confirmAndUnbind(DeskLinkDeviceInfo device) async {
    final confirmed = await showDeskLinkDialog<bool>(
      context: context,
      builder: (ctx) => DeskLinkDialog(
        title: '确认解绑设备',
        icon: Icons.link_off_rounded,
        iconColor: DeskLinkTheme.dangerAccent(ctx),
        onCancel: () => Navigator.of(ctx).pop(false),
        onSubmit: () => Navigator.of(ctx).pop(true),
        content: Text.rich(
          TextSpan(
            children: [
              TextSpan(text: '确定将「${device.displayName}」（'),
              TextSpan(
                text: formatID(device.peerId),
                style: DeskLinkTheme.tabularTextStyle(
                  ctx,
                  fontSize: DeskLinkTypeScale.sizeBody,
                  fontWeight: FontWeight.w600,
                  color: DeskLinkTheme.textPrimary(ctx),
                ),
              ),
              TextSpan(
                text: '）从当前账号解绑吗？\n解绑后仅从「${widget.title}」移除，不会修改目标主机的本地访问密码。',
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
      _busyPeerId = device.peerId;
      _inlineFeedback = null;
      _offlineCandidate = null;
    });
    try {
      await _store.unbindDevice(device.peerId);
      if (mounted) {
        setState(() {
          _inlineFeedback = '已解绑 ${device.displayName}';
          _inlineIsError = false;
        });
      }
    } on DeskLinkApiException catch (e) {
      if (mounted) {
        setState(() {
          _inlineFeedback = e.message;
          _inlineIsError = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busyPeerId = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _store,
      builder: (context, _) {
        if (!_store.isAuthenticated) {
          return const SizedBox.shrink();
        }

        final currentId = DeskLinkAccountStore.normalizePeerId(
          _store.currentDeviceId,
        );
        final rawDevices = _store.windowsDevices;
        final resolvedList = rawDevices.map((d) {
          final normId = DeskLinkAccountStore.normalizePeerId(d.peerId);
          final status = resolveDeskLinkDeviceStatus(
            d,
            hbbsOnline: _effectiveHbbsState(normId),
          );
          final isSelf = currentId.isNotEmpty && normId == currentId;
          return (device: d, status: status, isSelf: isSelf);
        }).toList();

        resolvedList.sort((a, b) {
          if (a.status.isOnline != b.status.isOnline) {
            return a.status.isOnline ? -1 : 1;
          }
          if (a.isSelf != b.isSelf) {
            return a.isSelf ? -1 : 1;
          }
          final nameCmp = a.device.displayName
              .toLowerCase()
              .compareTo(b.device.displayName.toLowerCase());
          if (nameCmp != 0) return nameCmp;
          return a.device.peerId.compareTo(b.device.peerId);
        });

        final onlineCount =
            resolvedList.where((entry) => entry.status.isOnline).length;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.showHeader) ...[
              Row(
                children: [
                  Icon(
                    Icons.devices_rounded,
                    size: 17,
                    color: DeskLinkTheme.actionBlue(context),
                  ),
                  const SizedBox(width: DeskLinkSpacing.sm),
                  Expanded(
                    child: Text(
                      '${widget.title} (${resolvedList.length})',
                      style: DeskLinkTheme.tabular(
                        DeskLinkTheme.sectionTitleStyle(context),
                      ),
                    ),
                  ),
                  if (resolvedList.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: DeskLinkSpacing.sm,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: (onlineCount > 0
                                ? DeskLinkTheme.onlineColor
                                : DeskLinkTheme.offlineColor)
                            .withOpacity(
                          DeskLinkTheme.isDark(context) ? 0.16 : 0.10,
                        ),
                        borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                        border: Border.all(
                          color: (onlineCount > 0
                                  ? DeskLinkTheme.onlineColor
                                  : DeskLinkTheme.offlineColor)
                              .withOpacity(0.32),
                          width: 1,
                        ),
                      ),
                      child: Text(
                        '在线 $onlineCount / ${resolvedList.length}',
                        style: DeskLinkTheme.tabularTextStyle(
                          context,
                          fontSize: DeskLinkTypeScale.sizeMicro,
                          fontWeight: FontWeight.w600,
                          color: onlineCount > 0
                              ? DeskLinkTheme.onlineColor
                              : DeskLinkTheme.textMuted(context),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: DeskLinkSpacing.sm),
            ],
            if (_inlineFeedback != null) ...[
              _buildInlineFeedbackBanner(context),
              const SizedBox(height: 8),
            ],
            if (resolvedList.isEmpty)
              Container(
                padding: const EdgeInsets.all(14),
                decoration: DeskLinkTheme.cardDecoration(
                  context,
                  backgroundColorOverride: DeskLinkTheme.surfaceColor(context),
                ),
                child: Text(
                  isAndroid
                      ? '暂无已绑定的 Windows 电脑。请先在目标 Windows 电脑登录同一账号，并点击「将本机加入我的设备」。'
                      : '当前账号暂无已绑定设备，可在上方「本机宿主状态」卡片中点击「将本机加入我的设备」。',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: DeskLinkTheme.textMuted(context),
                  ),
                ),
              )
            else
              LayoutBuilder(
                builder: (context, constraints) {
                  final columns = constraints.maxWidth >= 680 ? 2 : 1;
                  const spacing = 10.0;
                  final cardWidth = columns == 2
                      ? (constraints.maxWidth - spacing) / 2
                      : constraints.maxWidth;
                  return Wrap(
                    spacing: spacing,
                    runSpacing: spacing,
                    children: resolvedList
                        .map(
                          (entry) => SizedBox(
                            width: cardWidth,
                            child: _buildDeviceCard(
                              context,
                              device: entry.device,
                              status: entry.status,
                              isSelf: entry.isSelf,
                            ),
                          ),
                        )
                        .toList(),
                  );
                },
              ),
          ],
        );
      },
    );
  }

  Widget _buildInlineFeedbackBanner(BuildContext context) {
    final color = _inlineIsError
        ? DeskLinkTheme.dangerAccent(context)
        : DeskLinkTheme.actionBlue(context);
    final bg = _inlineIsError
        ? DeskLinkTheme.dangerBg(context)
        : DeskLinkTheme.accentSoftBg(context);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: DeskLinkSpacing.md,
        vertical: DeskLinkSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(DeskLinkRadii.control),
        border: Border.all(color: color.withOpacity(0.4)),
      ),
      child: Row(
        children: [
          Icon(
            _inlineIsError
                ? Icons.info_outline_rounded
                : Icons.bolt_rounded,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _inlineFeedback!,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: DeskLinkTheme.textPrimary(context),
              ),
            ),
          ),
          if (_offlineCandidate != null)
            TextButton(
              onPressed: () {
                final candidate = _offlineCandidate!;
                final normId =
                    DeskLinkAccountStore.normalizePeerId(candidate.peerId);
                _connectToDevice(
                  candidate,
                  resolveDeskLinkDeviceStatus(
                    candidate,
                    hbbsOnline: _effectiveHbbsState(normId),
                  ),
                  forceWhenOffline: true,
                );
              },
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                '仍尝试连接',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          IconButton(
            tooltip: '关闭提示',
            icon: const Icon(Icons.close_rounded, size: 16),
            constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
            padding: EdgeInsets.zero,
            onPressed: () => setState(() {
              _inlineFeedback = null;
              _offlineCandidate = null;
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceCard(
    BuildContext context, {
    required DeskLinkDeviceInfo device,
    required DeskLinkResolvedDeviceStatus status,
    required bool isSelf,
  }) {
    final isBusy = _busyPeerId == device.peerId;
    final statusColor = status.isOnline
        ? DeskLinkTheme.readyColor
        : DeskLinkTheme.offlineColor;

    final hasDistinctHost = device.hostname.trim().isNotEmpty &&
        device.hostname.trim() != device.displayName;
    final subtitleParts = <String>[
      formatID(device.peerId),
      if (hasDistinctHost) device.hostname.trim(),
    ];

    return Container(
      padding: EdgeInsets.all(
        widget.compact ? DeskLinkSpacing.md : DeskLinkSpacing.md + 2,
      ),
      decoration: BoxDecoration(
        color: DeskLinkTheme.cardColor(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(
          color: status.isOnline
              ? DeskLinkTheme.onlineColor.withOpacity(0.42)
              : DeskLinkTheme.borderColor(context),
          width: 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              DeskLinkTheme.statusDot(online: status.isOnline, size: 9),
              const SizedBox(width: DeskLinkSpacing.sm),
              Icon(
                Icons.desktop_windows_rounded,
                size: 18,
                color: status.isOnline
                    ? DeskLinkTheme.actionBlue(context)
                    : DeskLinkTheme.textMuted(context),
              ),
              const SizedBox(width: DeskLinkSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            device.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DeskLinkTypeScale.title(
                              context,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (isSelf) ...[
                          const SizedBox(width: DeskLinkSpacing.xs),
                          DeskLinkTheme.statusPill(
                            context,
                            label: '本机',
                            color: DeskLinkTheme.actionBlue(context),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: DeskLinkSpacing.xs),
                    Wrap(
                      spacing: DeskLinkSpacing.sm,
                      runSpacing: DeskLinkSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          subtitleParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DeskLinkTheme.tabularTextStyle(
                            context,
                            fontSize: DeskLinkTypeScale.sizeCaption,
                            fontWeight: FontWeight.w500,
                            color: DeskLinkTheme.textMuted(context),
                          ),
                        ),
                        DeskLinkTheme.statusPill(
                          context,
                          label: device.unattendedEnabled ? '无人值守' : '未设固定密码',
                          color: device.unattendedEnabled
                              ? DeskLinkTheme.onlineColor
                              : DeskLinkTheme.warnAccent(context),
                          icon: device.unattendedEnabled
                              ? Icons.lock_rounded
                              : Icons.lock_open_rounded,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: DeskLinkSpacing.sm),
              DeskLinkTheme.statusPill(
                context,
                label: status.label,
                color: statusColor,
              ),
            ],
          ),
          const SizedBox(height: DeskLinkSpacing.md),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: DeskLinkSpacing.xs,
                  runSpacing: DeskLinkSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    DeskLinkButton(
                      variant: DeskLinkButtonVariant.ghost,
                      height: 30,
                      borderRadius: DeskLinkRadii.chip,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      onPressed:
                          isBusy ? null : () => _renameDeviceDialog(device),
                      icon: Icons.edit_outlined,
                      child: Text(
                        DeskLinkLabels.editAlias,
                        style: DeskLinkTypeScale.caption(
                          context,
                          color: DeskLinkTheme.textSecondary(context),
                        ),
                      ),
                    ),
                    DeskLinkButton(
                      variant: DeskLinkButtonVariant.ghost,
                      height: 30,
                      borderRadius: DeskLinkRadii.chip,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      onPressed:
                          isBusy ? null : () => _confirmAndUnbind(device),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.link_off_rounded,
                            size: 14,
                            color: DeskLinkTheme.dangerAccent(context),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            DeskLinkLabels.unbindButton,
                            style: DeskLinkTypeScale.caption(
                              context,
                              color: DeskLinkTheme.dangerAccent(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: DeskLinkSpacing.sm),
              if (isSelf)
                DeskLinkButton(
                  variant: DeskLinkButtonVariant.secondary,
                  height: widget.compact ? 36 : 32,
                  borderRadius: DeskLinkRadii.control,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  onPressed: null,
                  label: '本机',
                )
              else if (status.isOnline)
                DeskLinkButton(
                  variant: DeskLinkButtonVariant.primary,
                  height: widget.compact ? 36 : 32,
                  borderRadius: DeskLinkRadii.control,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  onPressed:
                      isBusy ? null : () => _connectToDevice(device, status),
                  icon: Icons.play_arrow_rounded,
                  label: DeskLinkLabels.connectNow,
                )
              else
                DeskLinkButton(
                  variant: DeskLinkButtonVariant.secondary,
                  height: widget.compact ? 36 : 32,
                  borderRadius: DeskLinkRadii.control,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  onPressed:
                      isBusy ? null : () => _connectToDevice(device, status),
                  icon: Icons.link_rounded,
                  label: DeskLinkLabels.connectNow,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DeskLinkRenameDeviceDialog extends StatefulWidget {
  final String peerId;
  final String initialAlias;

  const _DeskLinkRenameDeviceDialog({
    required this.peerId,
    required this.initialAlias,
  });

  @override
  State<_DeskLinkRenameDeviceDialog> createState() =>
      _DeskLinkRenameDeviceDialogState();
}

class _DeskLinkRenameDeviceDialogState
    extends State<_DeskLinkRenameDeviceDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialAlias);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    void submit() => Navigator.of(context).pop(_controller.text.trim());

    return DeskLinkDialog(
      title: DeskLinkLabels.editAliasTitle,
      icon: Icons.edit_note_rounded,
      iconColor: DeskLinkTheme.actionBlue(context),
      onCancel: () => Navigator.of(context).pop(),
      onSubmit: submit,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '设备 ID：${formatID(widget.peerId)}',
            style: DeskLinkTheme.tabularTextStyle(
              context,
              fontSize: DeskLinkTypeScale.sizeCaption,
              color: DeskLinkTheme.textMuted(context),
            ),
          ),
          const SizedBox(height: DeskLinkSpacing.md),
          TextField(
            controller: _controller,
            autofocus: true,
            style: DeskLinkTypeScale.body(context),
            decoration: DeskLinkInputDecoration.of(
              context,
              labelText: DeskLinkLabels.editAlias,
              hintText: DeskLinkLabels.aliasInputHint,
            ),
            onSubmitted: (_) => submit(),
          ),
        ],
      ),
      actions: [
        DeskLinkButton(
          variant: DeskLinkButtonVariant.secondary,
          height: 36,
          onPressed: () => Navigator.of(context).pop(),
          label: '取消',
        ),
        DeskLinkButton(
          variant: DeskLinkButtonVariant.primary,
          height: 36,
          onPressed: submit,
          label: '保存',
        ),
      ],
    );
  }
}
