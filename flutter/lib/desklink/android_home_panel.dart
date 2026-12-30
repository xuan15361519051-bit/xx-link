import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';

import 'android_device_detail_page.dart';
import 'desklink_account_client.dart';
import 'desklink_account_store.dart';
import 'desklink_auth_widgets.dart';
import 'desklink_components.dart';
import 'desklink_motion.dart';
import 'desklink_skeleton.dart';
import 'desklink_theme.dart';
import 'desklink_update_dialog.dart';
import 'desklink_update_service.dart';

String formatPeerDisplayName(Peer peer) {
  if (peer.alias.trim().isNotEmpty) {
    return peer.alias.trim();
  }
  return formatID(peer.id);
}

String formatPeerSubtitle(Peer peer) {
  final parts = <String>[];
  if (peer.alias.trim().isNotEmpty) {
    parts.add(formatID(peer.id));
  }
  final hostParts = <String>[
    if (peer.username.trim().isNotEmpty) peer.username.trim(),
    if (peer.hostname.trim().isNotEmpty) peer.hostname.trim(),
  ];
  if (hostParts.isNotEmpty) {
    parts.add(hostParts.join('@'));
  }
  return parts.join(' · ');
}

String sanitizePastedPeerId(String raw) {
  return trimID(raw);
}

typedef AndroidConnectPeerDispatcher = FutureOr<void> Function(
  BuildContext context,
  String peerId, {
  String? password,
  bool? isSharedPassword,
  String? displayName,
});

/// Fig 1 Android Home Panel (`可控设备`):
/// 1) Clean centered login card on `#F4F6FA` when unauthenticated
/// 2) `可控设备` header + `全部设备` filter/refresh pill
/// 3) Collapsible `在线设备 N` / `离线设备 N` horizontal white cards navigating
///    to [AndroidDeviceDetailPage] (Fig 2)
class AndroidHomePanel extends StatefulWidget {
  @Deprecated('Unused in V3')
  final IDTextEditingController? idController;
  @Deprecated('Unused in V3')
  final TextEditingController? idEditingController;
  @Deprecated('Unused in V3')
  final FocusNode? idFocusNode;
  final void Function(String id)? onConnectPeer;
  final AndroidConnectPeerDispatcher? connectDispatcher;
  @Deprecated('Unused in V3')
  final VoidCallback? onOpenServerSettings;
  @Deprecated('Unused in V3')
  final Future<String?> Function()? onReadClipboard;
  @Deprecated('Unused in V3')
  final Future<void> Function(Peer peer, String newAlias)? onSaveAlias;
  @Deprecated('Unused in V3')
  final Future<void> Function(Peer peer, bool makeFavorite)? onToggleFavorite;
  final Future<void> Function()? onRefreshPeers;
  @Deprecated('Unused in V3')
  final Peers? favoritePeersModel;
  @Deprecated('Unused in V3')
  final Peers? recentPeersModel;
  @Deprecated('Unused in V3')
  final List<Peer>? overrideFavorites;
  @Deprecated('Unused in V3')
  final List<Peer>? overrideRecent;
  @Deprecated('Unused in V3')
  final bool? overrideUsingPublicServer;
  @Deprecated('Unused in V3')
  final Widget? moreTabsFallback;
  final DeskLinkAccountStore? accountStore;
  final Future<void> Function(List<String> ids)? onQueryHbbsOnlines;
  final Map<String, bool>? overrideHbbsOnlineStates;
  final DeskLinkUpdateService? updateService;

  const AndroidHomePanel({
    Key? key,
    this.idController,
    this.idEditingController,
    this.idFocusNode,
    this.onConnectPeer,
    this.connectDispatcher,
    this.onOpenServerSettings,
    this.onReadClipboard,
    this.onSaveAlias,
    this.onToggleFavorite,
    this.onRefreshPeers,
    this.favoritePeersModel,
    this.recentPeersModel,
    this.overrideFavorites,
    this.overrideRecent,
    this.overrideUsingPublicServer,
    this.moreTabsFallback,
    this.accountStore,
    this.onQueryHbbsOnlines,
    this.overrideHbbsOnlineStates,
    this.updateService,
  }) : super(key: key);

  @override
  State<AndroidHomePanel> createState() => _AndroidHomePanelState();
}

class _AndroidHomePanelState extends State<AndroidHomePanel>
    with WidgetsBindingObserver {
  static const String _cbQueryOnlines = 'callback_query_onlines';
  static const Duration _resumeSyncThrottle = Duration(seconds: 15);

  late final String _handlerName;
  final Map<String, bool> _hbbsOnlineStates = <String, bool>{};
  final ValueNotifier<int> _hbbsRevision = ValueNotifier<int>(0);
  Set<String> _lastQueriedOnlineIds = <String>{};
  String _lastUserScopeKey = '';
  Timer? _pollTimer;
  DateTime? _lastResumeSyncAt;
  bool _appResumed = true;
  bool _tickerEnabled = true;
  bool _routeCurrent = true;
  bool _detailRouteOpen = false;
  bool _backgroundDeviceSyncInFlight = false;

  bool _refreshing = false;
  bool _retrying = false;
  bool _loggingOut = false;
  bool _onlineOnlyFilter = false;
  final _search = TextEditingController();
  bool _searchOpen = false;
  String? _quickConnecting;
  bool _onlineCollapsed = false;
  bool _offlineCollapsed = false;
  String? _inlineFeedback;
  bool _inlineIsError = false;

  DeskLinkAccountStore? get _effectiveAccountStore {
    if (widget.accountStore != null) return widget.accountStore;
    if (isTest) return null;
    return DeskLinkAccountStore.instance;
  }

  List<DeskLinkDeviceInfo> _controllableDevices(DeskLinkAccountStore store) {
    return store.devices.where((d) {
      final os = d.os.trim().toLowerCase();
      return os != 'android' && os != 'ios';
    }).toList(growable: false);
  }

  bool get _isPanelVisible =>
      _appResumed &&
      _tickerEnabled &&
      (_routeCurrent || (_detailRouteOpen && stateGlobal.isInMainPage));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _handlerName = 'desklink_android_home_${identityHashCode(this)}';
    _lastUserScopeKey = _computeScopeKey(_effectiveAccountStore);
    _effectiveAccountStore?.addListener(_onAccountStoreChanged);

    if (!isTest) {
      (widget.updateService ?? DeskLinkUpdateService.instance)
          .ensureAutoCheckStarted();
      platformFFI.registerEventHandler(_cbQueryOnlines, _handlerName,
          (evt) async {
        _handleHbbsOnlineEvent(evt);
      });
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncPollTimer();
      if (_isPanelVisible) {
        _queryHbbsOnlines(force: true);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextTicker = TickerMode.of(context);
    final nextRouteCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    final wasVisible = _isPanelVisible;
    _tickerEnabled = nextTicker;
    _routeCurrent = nextRouteCurrent;
    _syncPollTimer();
    if (!wasVisible && _isPanelVisible && !isTest) {
      unawaited(_triggerVisibilityOrResumeSync(throttled: true));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (_appResumed != resumed) {
      _appResumed = resumed;
      _syncPollTimer();
    }
    if (resumed && !isTest && _isPanelVisible) {
      unawaited(_triggerVisibilityOrResumeSync(throttled: true));
    }
  }

  void _syncPollTimer() {
    if (isTest) return;
    if (_isPanelVisible) {
      _pollTimer ??= Timer.periodic(const Duration(seconds: 15), (_) {
        if (_isPanelVisible) {
          _queryHbbsOnlines(force: true);
        }
      });
    } else {
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }

  Future<void> _triggerVisibilityOrResumeSync({required bool throttled}) async {
    if (!_isPanelVisible) return;
    final store = _effectiveAccountStore;
    if (store == null || !store.isAuthenticated) return;
    final now = DateTime.now();
    if (throttled &&
        _lastResumeSyncAt != null &&
        now.difference(_lastResumeSyncAt!) < _resumeSyncThrottle) {
      return;
    }
    unawaited(store.refreshLocalTailscaleIp());
    var syncSucceeded = false;
    if (!_backgroundDeviceSyncInFlight) {
      _backgroundDeviceSyncInFlight = true;
      try {
        if (store.configSyncError != null) {
          syncSucceeded = await store.retrySyncConfig();
        } else {
          await store.refreshDevices();
          syncSucceeded = store.lastError == null;
        }
      } catch (_) {
        syncSucceeded = false;
        // Store captures error state safely; background resume sync never throws.
      } finally {
        _backgroundDeviceSyncInFlight = false;
      }
    }
    if (syncSucceeded) {
      _lastResumeSyncAt = DateTime.now();
    }
    if (mounted && _isPanelVisible) {
      await _queryHbbsOnlines(force: true);
    }
  }

  @override
  void didUpdateWidget(covariant AndroidHomePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.accountStore, widget.accountStore)) {
      final oldStore = oldWidget.accountStore ??
          (isTest ? null : DeskLinkAccountStore.instance);
      oldStore?.removeListener(_onAccountStoreChanged);
      _resetTransientState();
      _lastUserScopeKey = _computeScopeKey(_effectiveAccountStore);
      _effectiveAccountStore?.addListener(_onAccountStoreChanged);
      _queryHbbsOnlines(force: true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    _hbbsRevision.dispose();
    _search.dispose();
    _effectiveAccountStore?.removeListener(_onAccountStoreChanged);
    if (!isTest) {
      platformFFI.unregisterEventHandler(_cbQueryOnlines, _handlerName);
    }
    super.dispose();
  }

  String _computeScopeKey(DeskLinkAccountStore? store) {
    final user = store?.currentUser;
    if (store == null || !store.isAuthenticated || user == null) return '';
    return DeskLinkAccountStore.computeSafeUserKey(user);
  }

  void _resetTransientState() {
    _search.clear();
    _searchOpen = false;
    _quickConnecting = null;
    _hbbsOnlineStates.clear();
    _hbbsRevision.value++;
    _lastQueriedOnlineIds = <String>{};
    _inlineFeedback = null;
    _inlineIsError = false;
  }

  void _onAccountStoreChanged() {
    final nextKey = _computeScopeKey(_effectiveAccountStore);
    if (nextKey != _lastUserScopeKey) {
      _lastUserScopeKey = nextKey;
      _resetTransientState();
    }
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
      _hbbsRevision.value++;
      setState(() {});
    }
  }

  Future<void> _queryHbbsOnlines({bool force = false}) async {
    final store = _effectiveAccountStore;
    if (store == null ||
        !store.isAuthenticated ||
        !store.hasValidServerConfig) {
      return;
    }
    if (isTest && widget.onQueryHbbsOnlines == null) return;

    final ids = _controllableDevices(store)
        .map((d) => DeskLinkAccountStore.normalizePeerId(d.peerId))
        .where((id) => id.isNotEmpty)
        .toSet();
    if (ids.isEmpty) return;
    if (!force && setEquals(ids, _lastQueriedOnlineIds)) return;

    try {
      if (widget.onQueryHbbsOnlines != null) {
        await widget.onQueryHbbsOnlines!(ids.toList(growable: false));
      } else {
        await bind.queryOnlines(ids: ids.toList(growable: false));
      }
      _lastQueriedOnlineIds = ids;
    } catch (e) {
      debugPrint('AndroidHomePanel queryOnlines failed: $e');
    }
  }

  bool? _effectiveHbbsState(
    DeskLinkAccountStore store,
    String normalizedPeerId,
  ) {
    if (!store.hasValidServerConfig) return null;
    final override = widget.overrideHbbsOnlineStates;
    if (override != null && override.containsKey(normalizedPeerId)) {
      return override[normalizedPeerId];
    }
    return _hbbsOnlineStates[normalizedPeerId];
  }

  DeskLinkResolvedDeviceStatus _resolveDeviceStatus(
    DeskLinkAccountStore store,
    DeskLinkDeviceInfo device,
  ) {
    final normId = DeskLinkAccountStore.normalizePeerId(device.peerId);
    return resolveDeskLinkDeviceStatus(
      device,
      hbbsOnline: _effectiveHbbsState(store, normId),
    );
  }

  Future<void> _refreshDevices() async {
    if (_refreshing) return;
    final store = _effectiveAccountStore;
    setState(() {
      _refreshing = true;
      _inlineFeedback = null;
    });
    try {
      if (store != null && store.isAuthenticated) {
        if (store.configSyncError != null) {
          await store.retrySyncConfig();
        } else {
          await store.refreshDevices();
        }
      }
      if (widget.onRefreshPeers != null) {
        await widget.onRefreshPeers!();
      }
      await _queryHbbsOnlines(force: true);
    } on DeskLinkApiException catch (e) {
      if (mounted) {
        setState(() {
          _inlineFeedback = e.message;
          _inlineIsError = true;
        });
      }
    } catch (e) {
      debugPrint('AndroidHomePanel refresh failed: $e');
      if (mounted) {
        setState(() {
          _inlineFeedback = '刷新设备列表失败，请稍后重试';
          _inlineIsError = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  Future<void> _retryConfigSync(DeskLinkAccountStore store) async {
    if (_retrying) return;
    setState(() {
      _retrying = true;
      _inlineFeedback = null;
    });
    try {
      await store.retrySyncConfig();
      await _queryHbbsOnlines(force: true);
    } catch (e) {
      debugPrint('AndroidHomePanel retrySyncConfig failed: $e');
      if (mounted) {
        setState(() {
          _inlineFeedback = '配置加载失败，请重试或重新登录';
          _inlineIsError = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _retrying = false);
      }
    }
  }

  Future<void> _logout(DeskLinkAccountStore store) async {
    if (_loggingOut) return;
    setState(() => _loggingOut = true);
    try {
      await store.logout();
    } finally {
      if (mounted) {
        setState(() => _loggingOut = false);
      }
    }
  }

  Future<void> _connectFromDetail(
    BuildContext detailContext,
    DeskLinkAccountStore store,
    DeskLinkDeviceInfo device, {
    bool isFileTransfer = false,
    bool isTerminal = false,
    bool viewOnly = false,
    bool forceWhenOffline = false,
  }) async {
    final peerId = DeskLinkAccountStore.normalizePeerId(device.peerId);
    if (peerId.isEmpty) return;

    final scope = _computeScopeKey(store);
    await store.preparePeerDirectRoute(device);
    if (!detailContext.mounted || scope.isEmpty || _computeScopeKey(store) != scope) {
      return;
    }

    if (!isFileTransfer &&
        !isTerminal &&
        !viewOnly &&
        widget.onConnectPeer != null) {
      widget.onConnectPeer!(peerId);
      return;
    }

    final autoPassword = store.resolveSameAccountConnectPassword(device);
    final isSharedPassword = autoPassword != null ? true : null;

    if (!isFileTransfer &&
        !isTerminal &&
        !viewOnly &&
        widget.connectDispatcher != null) {
      await widget.connectDispatcher!(
        detailContext,
        peerId,
        password: autoPassword,
        isSharedPassword: isSharedPassword,
        displayName: device.displayName,
      );
      return;
    }

    if (!isTest) {
      await connect(
        detailContext,
        peerId,
        isFileTransfer: isFileTransfer,
        isTerminal: isTerminal,
        viewOnly: viewOnly,
        password: autoPassword,
        isSharedPassword: isSharedPassword,
        displayName: device.displayName,
      );
    }
  }

  Future<void> _quickConnect(
      DeskLinkAccountStore store, DeskLinkDeviceInfo device) async {
    if (_quickConnecting != null || !store.hasValidServerConfig ||
        !_resolveDeviceStatus(store, device).isOnline) return;
    setState(() {
      _quickConnecting = device.peerId;
      _inlineFeedback = null;
    });
    FocusScope.of(context).unfocus();
    unawaited(DeskLinkHaptics.selection());
    try {
      await _connectFromDetail(context, store, device);
    } catch (_) {
      if (mounted && _quickConnecting == device.peerId) {
        setState(() {
          _inlineFeedback = '连接未能启动，请刷新设备状态后重试';
          _inlineIsError = true;
        });
      }
    } finally {
      if (mounted && _quickConnecting == device.peerId) {
        setState(() => _quickConnecting = null);
      }
    }
  }

  Future<void> _openDeviceDetail(
    DeskLinkAccountStore store,
    DeskLinkDeviceInfo device,
  ) async {
    _detailRouteOpen = true;
    _syncPollTimer();
    try {
      await Navigator.of(context).push(
        DeskLinkSlideFadeRoute<void>(
          builder: (_) => AndroidDeviceDetailPage(
            device: device,
            accountStore: store,
            statusListenable: _hbbsRevision,
            statusResolver: (d) => _resolveDeviceStatus(store, d),
            onConnectDevice: (
              detailCtx,
              target, {
              bool isFileTransfer = false,
              bool isTerminal = false,
              bool viewOnly = false,
              bool forceWhenOffline = false,
            }) =>
                _connectFromDetail(
              detailCtx,
              store,
              target,
              isFileTransfer: isFileTransfer,
              isTerminal: isTerminal,
              viewOnly: viewOnly,
              forceWhenOffline: forceWhenOffline,
            ),
            onRefreshStatus: _refreshDevices,
            onRenameDevice: (target, newAlias) =>
                store.renameDevice(target.peerId, newAlias),
            onUnbindDevice: (target) => store.unbindDevice(target.peerId),
          ),
        ),
      );
    } finally {
      _detailRouteOpen = false;
      if (mounted) {
        _syncPollTimer();
      }
    }
  }

  Future<void> _showFilterSheet(
    BuildContext context, {
    required int totalCount,
    required int onlineCount,
  }) async {
    final action = await showDeskLinkBottomSheet<String>(
      context: context,
      builder: (ctx) => DeskLinkBottomSheet(
        title: '设备筛选',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DeskLinkSheetActionTile(
              icon: Icons.devices_outlined,
              title: '全部设备 ($totalCount)',
              selected: !_onlineOnlyFilter,
              onTap: () => Navigator.of(ctx).pop('all'),
            ),
            DeskLinkSheetActionTile(
              icon: Icons.check_circle_outline_rounded,
              title: '仅看在线 ($onlineCount)',
              selected: _onlineOnlyFilter,
              onTap: () => Navigator.of(ctx).pop('online'),
            ),
            Divider(
              height: 1,
              thickness: 1,
              color: DeskLinkTheme.hairlineColor(ctx),
            ),
            DeskLinkSheetActionTile(
              icon: Icons.refresh_rounded,
              title: '刷新状态',
              onTap: () => Navigator.of(ctx).pop('refresh'),
            ),
          ],
        ),
      ),
    );

    if (!mounted || action == null) return;
    if (action == 'all') {
      unawaited(DeskLinkHaptics.selection());
      setState(() => _onlineOnlyFilter = false);
    } else if (action == 'online') {
      unawaited(DeskLinkHaptics.selection());
      setState(() => _onlineOnlyFilter = true);
    } else if (action == 'refresh') {
      unawaited(DeskLinkHaptics.selection());
      await _refreshDevices();
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = _effectiveAccountStore;
    final pageBg = UuAndroidColors.pageBgOf(context);
    if (store == null) {
      return ColoredBox(color: pageBg);
    }

    final bottomClearance =
        math.max(24.0, MediaQuery.paddingOf(context).bottom + 24.0);

    if (!store.isAuthenticated) {
      if (!store.isInitialized && store.isLoading) {
        return ColoredBox(
          color: pageBg,
          child: SafeArea(
            bottom: false,
            child: SingleChildScrollView(
              padding: EdgeInsets.only(bottom: bottomClearance),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 880),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildSkeletonHeader(),
                      for (var i = 0; i < 3; i++)
                        DeskLinkDeviceCardSkeleton(
                          animate: !isTest,
                          margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }
      return ColoredBox(
        color: pageBg,
        child: SafeArea(
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              return SingleChildScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: EdgeInsets.fromLTRB(16, 16, 16, bottomClearance),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: (constraints.maxHeight - 16 - bottomClearance)
                        .clamp(0.0, 2000.0),
                  ),
                  child: Center(
                    child: DeskLinkLoginCard(
                      accountStore: store,
                      compact: true,
                      autofocus: false,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
    }

    final seenIds = <String>{};
    final resolvedList =
        <({DeskLinkDeviceInfo device, DeskLinkResolvedDeviceStatus status})>[];
    for (final d in _controllableDevices(store)) {
      final normId = DeskLinkAccountStore.normalizePeerId(d.peerId);
      if (normId.isEmpty || !seenIds.add(normId)) continue;
      resolvedList.add((
        device: d,
        status: _resolveDeviceStatus(store, d),
      ));
    }

    resolvedList.sort((a, b) {
      if (a.status.isOnline != b.status.isOnline) {
        return a.status.isOnline ? -1 : 1;
      }
      final nameCmp = a.device.displayName
          .toLowerCase()
          .compareTo(b.device.displayName.toLowerCase());
      if (nameCmp != 0) return nameCmp;
      return a.device.peerId.compareTo(b.device.peerId);
    });

    final query = _search.text.trim().toLowerCase();
    final matches = query.isEmpty
        ? resolvedList
        : resolvedList.where((entry) {
            final d = entry.device;
            return d.displayName.toLowerCase().contains(query) ||
                d.hostname.toLowerCase().contains(query) ||
                d.peerId.contains(query.replaceAll(' ', ''));
          }).toList(growable: false);
    final onlineEntries = matches
        .where((entry) => entry.status.isOnline)
        .toList(growable: false);
    final offlineEntries = matches
        .where((entry) => !entry.status.isOnline)
        .toList(growable: false);
    final storeError = store.lastError?.trim();
    final hasBlockingError = store.configSyncError != null ||
        (storeError != null && storeError.isNotEmpty);

    return ColoredBox(
      color: pageBg,
      child: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          color: UuAndroidColors.primaryBlueOf(context),
          onRefresh: _refreshDevices,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 880),
              child: CustomScrollView(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverList.list(children: [
                    _buildTopBar(
                      context,
                      store: store,
                      onlineCount: onlineEntries.length,
                      totalCount: matches.length,
                    ),
                    if (_searchOpen)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                        child: TextField(
                          controller: _search,
                          autofocus: true,
                          textInputAction: TextInputAction.search,
                          onChanged: (_) => setState(() {
                            _onlineCollapsed = false;
                            _offlineCollapsed = false;
                          }),
                          decoration: InputDecoration(
                            hintText: '设备名、备注或 ID',
                            filled: true,
                            fillColor: UuAndroidColors.cardBgOf(context),
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: IconButton(
                              tooltip: '关闭搜索',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () => setState(() {
                                _search.clear();
                                _searchOpen = false;
                              }),
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                      ),
                    if (store.configSyncError != null)
                      _buildConfigErrorBanner(context, store)
                    else if (storeError != null && storeError.isNotEmpty)
                      _buildStoreErrorBanner(context, store, storeError),
                    if (_inlineFeedback != null)
                      _buildInlineFeedbackBanner(context),
                    if (widget.updateService != null || !isTest)
                      DeskLinkUpdateBanner(
                        service: widget.updateService ??
                            DeskLinkUpdateService.instance,
                        compact: true,
                        margin: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                      ),
                    if (resolvedList.isEmpty &&
                        !store.isInitialized &&
                        store.isLoading &&
                        !hasBlockingError) ...[
                      for (var i = 0; i < 3; i++)
                        DeskLinkDeviceCardSkeleton(
                          animate: !isTest,
                          margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                        ),
                    ] else if (resolvedList.isEmpty && !hasBlockingError)
                      _buildEmptyState(
                        context,
                        title: '暂无可控设备',
                        description: '请在电脑端登录同一账号并加入「我的设备」',
                      )
                    else if (resolvedList.isEmpty && hasBlockingError)
                      _buildEmptyState(
                        context,
                        title: '设备列表暂未同步成功',
                        description: '请点击上方「重试」或下拉刷新',
                      )
                    else if (matches.isEmpty)
                      _buildEmptyState(
                        context,
                        title: '没有找到匹配的设备',
                        description: '试试设备名、备注或完整 ID',
                        actionLabel: '清空搜索',
                        onAction: () => setState(_search.clear),
                      )
                    else if (_onlineOnlyFilter && onlineEntries.isEmpty)
                      _buildEmptyState(
                        context,
                        title: '当前暂无在线设备',
                        description: '可切换为「全部设备」或下拉刷新',
                        actionLabel: '查看全部设备',
                        onAction: () {
                          unawaited(DeskLinkHaptics.selection());
                          setState(() => _onlineOnlyFilter = false);
                        },
                      )
                  ]),
                  if (onlineEntries.isNotEmpty)
                    _buildCollapsibleGroup(
                      context,
                      label: '在线设备 ${onlineEntries.length}',
                      collapsed: _onlineCollapsed,
                      onToggle: () {
                        unawaited(DeskLinkHaptics.selection());
                        setState(() => _onlineCollapsed = !_onlineCollapsed);
                      },
                      count: onlineEntries.length,
                      builder: (context, index) => _buildDeviceCard(
                        context,
                        store: store,
                        device: onlineEntries[index].device,
                        status: onlineEntries[index].status,
                      ),
                    ),
                  if (!_onlineOnlyFilter && offlineEntries.isNotEmpty)
                    _buildCollapsibleGroup(
                      context,
                      label: '离线设备 ${offlineEntries.length}',
                      collapsed: _offlineCollapsed,
                      topPadding: onlineEntries.isNotEmpty ? 12 : 4,
                      onToggle: () {
                        unawaited(DeskLinkHaptics.selection());
                        setState(() => _offlineCollapsed = !_offlineCollapsed);
                      },
                      count: offlineEntries.length,
                      builder: (context, index) => _buildDeviceCard(
                        context,
                        store: store,
                        device: offlineEntries[index].device,
                        status: offlineEntries[index].status,
                      ),
                    ),
                  SliverToBoxAdapter(child: SizedBox(height: bottomClearance)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSkeletonHeader() {
    return DeskLinkShimmer(
      animate: !isTest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Row(
          children: [
            DeskLinkSkeletonLine(
              width: 108,
              height: 24,
              borderRadius: DeskLinkRadii.chip,
              animate: !isTest,
            ),
            const Spacer(),
            DeskLinkSkeletonBox(
              width: 92,
              height: 34,
              borderRadius: DeskLinkRadii.pill,
              animate: !isTest,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required int onlineCount,
    required int totalCount,
  }) {
    final busy = _refreshing || store.isLoading;
    final textPrimary = UuAndroidColors.textPrimaryOf(context);
    final textBody = UuAndroidColors.textBodyOf(context);
    final primaryBlue = UuAndroidColors.primaryBlueOf(context);
    final border = UuAndroidColors.borderOf(context);
    final chipBg = UuAndroidColors.chipBgOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '可控设备',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DeskLinkTypeScale.display(
                context,
                color: textPrimary,
                height: 1.2,
              ),
            ),
          ),
          if (!_searchOpen && totalCount > 0)
            IconButton(
              tooltip: '搜索设备',
              onPressed: () => setState(() => _searchOpen = true),
              icon: Icon(Icons.search_rounded, color: textBody),
            ),
          DeskLinkPressScale(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: chipBg,
                borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                border: Border.all(color: border, width: 1.0),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
                  onTap: () {
                    unawaited(DeskLinkHaptics.selection());
                    unawaited(
                      _showFilterSheet(
                        context,
                        totalCount: totalCount,
                        onlineCount: onlineCount,
                      ),
                    );
                  },
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 36),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (busy)
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: primaryBlue,
                              ),
                            )
                          else
                            Icon(
                              Icons.devices_outlined,
                              size: 16,
                              color: textBody,
                            ),
                          const SizedBox(width: 6),
                          Text(
                            _onlineOnlyFilter ? '仅看在线' : '全部设备',
                            style: DeskLinkTypeScale.body(
                              context,
                              color: textBody,
                              fontWeight: FontWeight.w500,
                              height: 1.2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCollapsibleGroup(
    BuildContext context, {
    required String label,
    required bool collapsed,
    required VoidCallback onToggle,
    required int count,
    required IndexedWidgetBuilder builder,
    double topPadding = 4,
  }) {
    final header = _buildGroupHeader(
      context,
      label: label,
      collapsed: collapsed,
      onTap: onToggle,
      topPadding: topPadding,
    );
    if (count > 8) {
      return SliverList.builder(
        itemCount: collapsed ? 1 : count + 1,
        itemBuilder: (context, index) =>
            index == 0 ? header : builder(context, index - 1),
      );
    }
    return SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          AnimatedSize(
            duration: DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.standard),
            curve: DeskLinkMotion.easeOut,
            alignment: Alignment.topCenter,
            child: collapsed
                ? const SizedBox(width: double.infinity, height: 0)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: List.generate(count, (i) => builder(context, i)),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupHeader(
    BuildContext context, {
    required String label,
    required bool collapsed,
    required VoidCallback onTap,
    double topPadding = 4,
  }) {
    final motionDuration =
        DeskLinkMotion.effectiveDuration(context, DeskLinkMotion.standard);
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 36),
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, topPadding, 16, 8),
          child: Row(
            children: [
              Text(
                label,
                style: DeskLinkTheme.tabularTextStyle(
                  context,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: UuAndroidColors.textSecondaryOf(context),
                ),
              ),
              const SizedBox(width: 4),
              AnimatedRotation(
                turns: collapsed ? -0.25 : 0.0,
                duration: motionDuration,
                curve: DeskLinkMotion.easeOut,
                child: Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 18,
                  color: UuAndroidColors.textMutedOf(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatPlatformName(String rawOs) {
    final lower = rawOs.trim().toLowerCase();
    if (lower.contains('mac') || lower.contains('darwin')) {
      return 'macOS';
    }
    if (lower.contains('linux')) {
      return 'Linux';
    }
    return 'Windows';
  }

  String _formatSecondarySummary(
    DeskLinkDeviceInfo device,
    DeskLinkResolvedDeviceStatus status,
  ) {
    final platform = _formatPlatformName(device.os);
    if (status.isOnline && device.hasTailscaleIp) {
      return '$platform · 直连可用';
    }
    if (!status.isOnline &&
        status.presence == DeskLinkDevicePresence.hbbsOffline) {
      return '$platform · 服务未就绪';
    }
    return platform;
  }

  Widget _buildDeviceCard(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required DeskLinkDeviceInfo device,
    required DeskLinkResolvedDeviceStatus status,
  }) {
    final online = status.isOnline;
    final isDark = UuAndroidColors.isDark(context);
    final cardBg = UuAndroidColors.cardBgOf(context);
    final border = UuAndroidColors.borderOf(context);
    final radius = BorderRadius.circular(DeskLinkRadii.card);
    final secondarySummary = _formatSecondarySummary(device, status);
    final quickConnect = online && store.hasValidServerConfig &&
        DeskLinkAccountStore.normalizePeerId(device.peerId) !=
            DeskLinkAccountStore.normalizePeerId(store.currentDeviceId);

    return Padding(
      key: ValueKey('device-card-${device.peerId}'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: DeskLinkPressScale(
        child: Container(
          constraints: const BoxConstraints(minHeight: 94),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: radius,
            border: Border.all(color: border, width: 1.0),
            boxShadow: isDark
                ? const <BoxShadow>[]
                : [
                    BoxShadow(
                      color: UuAndroidColors.cardShadowOf(context),
                      blurRadius: 10,
                      offset: const Offset(0, 2),
                    ),
                  ],
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: Material(
              color: cardBg,
              child: InkWell(
                onTap: () {
                  unawaited(DeskLinkHaptics.selection());
                  unawaited(_openDeviceDetail(store, device));
                },
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final thumbWidth =
                        math.min(148.0, constraints.maxWidth * (quickConnect ? 0.32 : 0.39));
                    return Row(
                      children: [
                        SizedBox(
                          width: thumbWidth,
                          height: 94,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              UuDesktopPreview(
                                online: online,
                                seed: device.peerId.hashCode,
                                wallpaperB64: device.wallpaperB64,
                              ),
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        stops: const [0.0, 0.52, 1.0],
                                        colors: [
                                          Colors.black.withOpacity(0.26),
                                          Colors.transparent,
                                          Colors.black.withOpacity(0.34),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (online)
                                Positioned(
                                  left: 8,
                                  top: 8,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xA8000000),
                                      borderRadius: BorderRadius.circular(
                                        DeskLinkRadii.pill,
                                      ),
                                      border: Border.all(
                                        color: Colors.white.withOpacity(0.16),
                                        width: 0.8,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          width: 6,
                                          height: 6,
                                          decoration: const BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: UuAndroidColors.onlineGreen,
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                        const Text(
                                          '在线',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                            color: Colors.white,
                                            height: 1.15,
                                            fontFamilyFallback:
                                                DeskLinkTheme.fontFamilyFallback,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        device.displayName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: DeskLinkTypeScale.title(
                                          context,
                                          color: online
                                              ? UuAndroidColors.textPrimaryOf(
                                                  context)
                                              : UuAndroidColors.textMutedOf(
                                                  context),
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        formatID(device.peerId),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: DeskLinkTheme.tabularTextStyle(
                                          context,
                                          fontSize: DeskLinkTypeScale.sizeCaption,
                                          fontWeight: FontWeight.w500,
                                          color: UuAndroidColors.textMutedOf(
                                            context,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Row(
                                        children: [
                                          UuOsBadge(
                                            os: device.os,
                                            online: online,
                                          ),
                                          const SizedBox(width: 7),
                                          Expanded(
                                            child: Text(
                                              secondarySummary,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: DeskLinkTypeScale.caption(
                                                context,
                                                color: (online &&
                                                        device.hasTailscaleIp)
                                                    ? UuAndroidColors
                                                        .primaryBlueOf(context)
                                                    : UuAndroidColors
                                                        .textSecondaryOf(
                                                            context),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 6),
                                if (quickConnect)
                                  IconButton.filled(
                                    tooltip: '连接 ${device.displayName}',
                                    style: IconButton.styleFrom(
                                      minimumSize: const Size.square(48),
                                      backgroundColor: UuAndroidColors.primaryBlueOf(context),
                                      foregroundColor: Colors.white,
                                    ),
                                    onPressed: _quickConnecting == null
                                        ? () => unawaited(_quickConnect(store, device))
                                        : null,
                                    icon: _quickConnecting == device.peerId
                                        ? const SizedBox.square(
                                            dimension: 18,
                                            child: CircularProgressIndicator(strokeWidth: 2),
                                          )
                                        : const Icon(Icons.desktop_windows_outlined, size: 21),
                                  )
                                else
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 20,
                                    color: UuAndroidColors.textHintOf(context),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStoreErrorBanner(
    BuildContext context,
    DeskLinkAccountStore store,
    String message,
  ) {
    final busy = _refreshing || _retrying || _loggingOut || store.isLoading;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: DeskLinkErrorCard(
        title: '同步设备列表失败',
        description: message,
        action: DeskLinkButton(
          label: '重试',
          variant: DeskLinkButtonVariant.secondary,
          height: 34,
          loading: _refreshing,
          onPressed: busy ? null : _refreshDevices,
        ),
      ),
    );
  }

  Widget _buildConfigErrorBanner(
    BuildContext context,
    DeskLinkAccountStore store,
  ) {
    final busy = _retrying || _loggingOut || store.isLoading;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: DeskLinkErrorCard(
        title: '配置加载失败，请重试或重新登录',
        action: Wrap(
          spacing: DeskLinkSpacing.sm,
          runSpacing: DeskLinkSpacing.sm,
          children: [
            DeskLinkButton(
              label: DeskLinkLabels.retryLabel,
              variant: DeskLinkButtonVariant.secondary,
              height: 34,
              loading: _retrying,
              onPressed: busy ? null : () => _retryConfigSync(store),
            ),
            DeskLinkButton(
              label: DeskLinkLabels.reloginLabel,
              variant: DeskLinkButtonVariant.danger,
              height: 34,
              loading: _loggingOut,
              onPressed: busy ? null : () => _logout(store),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInlineFeedbackBanner(BuildContext context) {
    if (_inlineIsError) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
        child: DeskLinkErrorCard(
          icon: Icons.info_outline_rounded,
          title: '操作提示',
          description: _inlineFeedback!,
          action: DeskLinkButton(
            label: '关闭',
            variant: DeskLinkButtonVariant.ghost,
            height: 32,
            onPressed: () => setState(() => _inlineFeedback = null),
          ),
        ),
      );
    }
    final color = UuAndroidColors.primaryBlueOf(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        color: UuAndroidColors.cardBgOf(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(color: color.withOpacity(0.28)),
      ),
      child: Row(
        children: [
          Icon(
            Icons.check_circle_outline_rounded,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _inlineFeedback!,
              style: DeskLinkTypeScale.body(
                context,
                color: UuAndroidColors.textBodyOf(context),
              ),
            ),
          ),
          IconButton(
            tooltip: '关闭提示',
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: UuAndroidColors.textMutedOf(context),
            ),
            onPressed: () => setState(() => _inlineFeedback = null),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(
    BuildContext context, {
    required String title,
    required String description,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final isDark = UuAndroidColors.isDark(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      decoration: BoxDecoration(
        color: UuAndroidColors.cardBgOf(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(color: UuAndroidColors.borderOf(context), width: 1),
        boxShadow: isDark
            ? const <BoxShadow>[]
            : [
                BoxShadow(
                  color: UuAndroidColors.cardShadowOf(context),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
              ],
      ),
      child: DeskLinkEmptyState(
        icon: Icons.desktop_windows_outlined,
        title: title,
        description: description,
        actionLabel: actionLabel,
        onAction: onAction,
      ),
    );
  }
}
