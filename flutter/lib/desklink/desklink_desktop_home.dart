import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import 'desklink_account_client.dart';
import 'desklink_account_store.dart';
import 'desklink_auth_widgets.dart';
import 'desklink_components.dart';
import 'desklink_motion.dart';
import 'desklink_outgoing_session_tracker.dart';
import 'desklink_settings_view.dart';
import 'desklink_skeleton.dart';
import 'desklink_theme.dart';
import 'desklink_update_dialog.dart';
import 'desklink_update_service.dart';
import 'desklink_wallpaper.dart';
import 'host_status_card.dart';

typedef _DeviceListEntry = ({
  DeskLinkDeviceInfo device,
  DeskLinkResolvedDeviceStatus status,
  bool isSelf,
});

enum _DesktopNavSection { device, allDevices, assist, favorites }

enum _QuickLaunchKind { desktop, viewOnly, fileTransfer, terminal, portForward }

class _QuickLaunchItem {
  final _QuickLaunchKind kind;
  final String label;

  const _QuickLaunchItem({required this.kind, required this.label});

  Map<String, dynamic> toJson() => <String, dynamic>{
        'kind': kind.name,
        'label': label,
      };

  static _QuickLaunchItem? fromJson(Map<String, dynamic> json) {
    final rawKind = json['kind']?.toString() ?? '';
    final label = json['label']?.toString().trim() ?? '';
    for (final k in _QuickLaunchKind.values) {
      if (k.name == rawKind) {
        return _QuickLaunchItem(
          kind: k,
          label: label.isEmpty ? defaultLabelFor(k) : label,
        );
      }
    }
    return null;
  }

  static String defaultLabelFor(_QuickLaunchKind kind) {
    switch (kind) {
      case _QuickLaunchKind.desktop:
        return '桌面直连';
      case _QuickLaunchKind.viewOnly:
        return '观看模式';
      case _QuickLaunchKind.fileTransfer:
        return '文件传输';
      case _QuickLaunchKind.terminal:
        return '远程终端';
      case _QuickLaunchKind.portForward:
        return '端口映射';
    }
  }
}

/// Figure 1 DeskLink V3 Windows Desktop Home (sidebar device switcher,
/// 16:9 remote action stage, strictly separated incoming/outgoing banners,
/// and embedded whitelisted settings pane).
class DeskLinkDesktopHome extends StatefulWidget {
  final DeskLinkAccountStore? accountStore;
  final ServerModel? serverModel;
  final DeskLinkOutgoingSessionTracker? sessionTracker;
  final FutureOr<void> Function(DeskLinkDeviceInfo device)? onStartRemote;
  final FutureOr<void> Function(DeskLinkDeviceInfo device, {bool viewOnly})?
      onStartRemoteWithOptions;
  final FutureOr<void> Function(DeskLinkDeviceInfo device)? onFocusRemote;
  final FutureOr<void> Function(DeskLinkDeviceInfo device)? onCancelConnecting;
  final FutureOr<void> Function(DeskLinkDeviceInfo device)? onDisconnectOutgoing;
  final Future<void> Function()? onDisconnectIncoming;
  final Future<void> Function(Client client)? onDisconnectIncomingClient;
  final DateTime? overrideIncomingStartedAt;
  final Future<void> Function()? onRefreshDevices;
  final FutureOr<void> Function()? onInstallService;
  final FutureOr<void> Function()? onUpgradeService;
  final Future<void> Function(bool allowIncoming)? onToggleIncomingControl;
  final VoidCallback? onConfigurePassword;
  final Future<void> Function(List<String> ids)? onQueryHbbsOnlines;
  final Map<String, bool>? overrideHbbsOnlineStates;
  final bool? overrideServiceStopped;
  final int? overrideVideoConnCount;
  final bool? overridePermanentPasswordSet;
  final bool? overrideInstalled;
  final bool? overrideInstalledLowerVersion;
  final bool initialShowSettings;
  final DeskLinkUpdateService? updateService;
  @visibleForTesting
  final WhetherUseRemoteBlock? overrideSettingsRemoteBlockUse;

  /// Key attached to the `Ctrl+K` quick device search dialog when open.
  static const ValueKey<String> quickSearchKey =
      ValueKey<String>('desklink-quick-search-palette');

  /// Key attached to the filter text field inside the quick search dialog.
  static const ValueKey<String> quickSearchInputKey =
      ValueKey<String>('desklink-quick-search-input');

  const DeskLinkDesktopHome({
    super.key,
    this.accountStore,
    this.serverModel,
    this.sessionTracker,
    this.onStartRemote,
    this.onStartRemoteWithOptions,
    this.onFocusRemote,
    this.onCancelConnecting,
    this.onDisconnectOutgoing,
    this.onDisconnectIncoming,
    this.onDisconnectIncomingClient,
    this.overrideIncomingStartedAt,
    this.onRefreshDevices,
    this.onInstallService,
    this.onUpgradeService,
    this.onToggleIncomingControl,
    this.onConfigurePassword,
    this.onQueryHbbsOnlines,
    this.overrideHbbsOnlineStates,
    this.overrideServiceStopped,
    this.overrideVideoConnCount,
    this.overridePermanentPasswordSet,
    this.overrideInstalled,
    this.overrideInstalledLowerVersion,
    this.initialShowSettings = false,
    this.updateService,
    this.overrideSettingsRemoteBlockUse,
  });

  @override
  State<DeskLinkDesktopHome> createState() => DeskLinkDesktopHomeState();
}

class DeskLinkDesktopHomeState extends State<DeskLinkDesktopHome> {
  static const String _cbQueryOnlines = 'callback_query_onlines';

  late final String _handlerName;
  late bool _showSettings;
  String? _selectedPeerId;
  String _lastScopedUserKey = '';
  String? _lastLoggedSyncError;

  final Map<String, bool> _hbbsOnlineStates = <String, bool>{};
  Set<String> _lastQueriedIds = <String>{};
  Timer? _hbbsPollTimer;
  Timer? _deviceListPollTimer;
  Timer? _hostPollTimer;
  final Set<String> _startingRemotePeers = <String>{};
  final FocusNode _homeShortcutsFocusNode =
      FocusNode(debugLabel: 'desklinkHomeShortcuts');
  final IDTextEditingController _assistIdController = IDTextEditingController();
  final Map<String, List<_QuickLaunchItem>> _quickLaunchByPeer =
      <String, List<_QuickLaunchItem>>{};

  bool _devicesExpanded = true;
  bool _assistExpanded = true;
  _DesktopNavSection _activeNavSection = _DesktopNavSection.device;
  String? _assistError;
  bool _assistConnecting = false;
  List<Map<String, dynamic>> _recentPeersCache = const <Map<String, dynamic>>[];
  Set<String> _favIdsCache = const <String>{};
  bool _loadingFavorites = false;

  bool _incomingFullViewCollapsed = false;
  DateTime? _incomingStartedAt;
  final Map<int, DateTime> _incomingClientStartedAt = <int, DateTime>{};
  Timer? _incomingDurationTicker;
  final ValueNotifier<int> _incomingTick = ValueNotifier<int>(0);
  final Set<int> _disconnectingClientIds = <int>{};
  List<Client> _polledIncomingClients = const <Client>[];
  int _lastIncomingCount = 0;
  Worker? _videoConnWorker;

  bool _serviceStopped = false;
  bool _permanentPasswordSet = false;
  bool _refreshing = false;
  bool _retryingConfig = false;
  bool _loggingOut = false;
  bool _bindingHost = false;
  bool _disconnectingIncoming = false;
  bool _deviceActionBusy = false;
  bool _quickSearchOpen = false;
  bool _sawIdleLoggedOut = false;
  String? _bindError;
  String? _actionError;
  final RxBool _settingsRemoteBlock = false.obs;

  DeskLinkAccountStore? get _effectiveStore {
    if (widget.accountStore != null) return widget.accountStore;
    if (isTest) return null;
    return DeskLinkAccountStore.instance;
  }

  ServerModel? get _effectiveServerModel {
    if (widget.serverModel != null) return widget.serverModel;
    if (isTest) return null;
    return gFFI.serverModel;
  }

  DeskLinkOutgoingSessionTracker get _effectiveSessionTracker =>
      widget.sessionTracker ?? DeskLinkOutgoingSessionTracker.instance;

  void openSettings() {
    if (!mounted) return;
    if (!_showSettings) {
      setState(() => _showSettings = true);
    }
  }

  void closeSettings() {
    cancelRemoteBlockCheck(_settingsRemoteBlock);
    _settingsRemoteBlock.value = false;
    if (!mounted) return;
    if (_showSettings) {
      setState(() => _showSettings = false);
    }
  }

  /// Opens the `Ctrl+K` quick device search & connect palette.
  Future<void> openQuickSearch() async {
    if (!mounted || _quickSearchOpen) return;
    final store = _effectiveStore;
    if (store == null || !store.isAuthenticated) return;
    final hostSnapshot = _buildHostSnapshot(
      _effectiveServerModel,
      serviceStopped: widget.overrideServiceStopped ?? _readServiceStopped(),
      permanentPasswordSet:
          widget.overridePermanentPasswordSet ?? _permanentPasswordSet,
      videoConnCount: widget.overrideVideoConnCount ?? _readVideoConnCount(),
    );
    final entries = _buildSortedDevices(store, hostSnapshot)
        .where((e) => !e.isSelf)
        .toList(growable: false);
    final tracker = _effectiveSessionTracker;

    _quickSearchOpen = true;
    try {
      final picked = await showDeskLinkDialog<_DeviceListEntry>(
        context: context,
        builder: (ctx) => _QuickDeviceSearchDialog(
          entries: entries,
          store: store,
          tracker: tracker,
          initialSelectedPeerId: _selectedPeerId,
          transportBadgeFor: (e) => _transportBadgeFor(store, e),
        ),
      );
      if (!mounted || picked == null) return;
      final normId = DeskLinkAccountStore.normalizePeerId(picked.device.peerId);
      setState(() {
        _showSettings = false;
        _activeNavSection = _DesktopNavSection.device;
        _selectedPeerId = normId;
      });
      final state = tracker.stateFor(picked.device.peerId);
      if (state == DeskLinkOutgoingSessionState.connected ||
          picked.status.isOnline) {
        unawaited(_activateRemoteDevice(picked.device, state));
      }
    } finally {
      _quickSearchOpen = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _showSettings = widget.initialShowSettings;
    _handlerName = 'desklink_desktop_home_${identityHashCode(this)}';
    _syncUserScope(resetSettingsOnLogout: false);
    _effectiveStore?.addListener(_onStoreChanged);
    if (!isTest) {
      (widget.updateService ?? DeskLinkUpdateService.instance)
          .ensureAutoCheckStarted();
      _loadQuickLaunchStore();
      unawaited(_refreshFavoritesCache());
      platformFFI.registerEventHandler(_cbQueryOnlines, _handlerName, (evt) async {
        _handleHbbsOnlineEvent(evt);
      });
      _hbbsPollTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        _queryHbbsOnlines(force: true);
      });
      _deviceListPollTimer = Timer.periodic(const Duration(seconds: 45), (_) {
        _refreshDevicesInBackground();
      });
      _videoConnWorker = ever<int>(stateGlobal.videoConnCount, (count) {
        if (mounted && count > _lastIncomingCount) {
          unawaited(_refreshIncomingClients());
        }
      });
      if (widget.overridePermanentPasswordSet == null ||
          widget.overrideServiceStopped == null ||
          widget.overrideVideoConnCount == null) {
        _refreshHostStatuses();
        _hostPollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
          _refreshHostStatuses();
        });
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _queryHbbsOnlines(force: true);
      });
    } else if (widget.onQueryHbbsOnlines != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _queryHbbsOnlines(force: true);
      });
    }
  }

  @override
  void didUpdateWidget(covariant DeskLinkDesktopHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.accountStore, widget.accountStore)) {
      (oldWidget.accountStore ?? (isTest ? null : DeskLinkAccountStore.instance))
          ?.removeListener(_onStoreChanged);
      _sawIdleLoggedOut = false;
      _effectiveStore?.addListener(_onStoreChanged);
      _resetTransientState();
      _syncUserScope(resetSettingsOnLogout: true);
      _queryHbbsOnlines(force: true);
    }
  }

  @override
  void dispose() {
    cancelRemoteBlockCheck(_settingsRemoteBlock);
    _hbbsPollTimer?.cancel();
    _deviceListPollTimer?.cancel();
    _hostPollTimer?.cancel();
    _videoConnWorker?.dispose();
    _incomingDurationTicker?.cancel();
    _incomingTick.dispose();
    _assistIdController.dispose();
    _homeShortcutsFocusNode.dispose();
    _effectiveStore?.removeListener(_onStoreChanged);
    if (!isTest) {
      platformFFI.unregisterEventHandler(_cbQueryOnlines, _handlerName);
    }
    super.dispose();
  }

  void _resetTransientState() {
    _hbbsOnlineStates.clear();
    _lastQueriedIds = <String>{};
    _selectedPeerId = null;
    _activeNavSection = _DesktopNavSection.device;
    _quickSearchOpen = false;
    _assistError = null;
    _bindError = null;
    _actionError = null;
    _recentPeersCache = const <Map<String, dynamic>>[];
    _favIdsCache = const <String>{};
    _quickLaunchByPeer.clear();
    _incomingFullViewCollapsed = false;
    _incomingStartedAt = null;
    _incomingClientStartedAt.clear();
    _incomingDurationTicker?.cancel();
    _incomingDurationTicker = null;
    _polledIncomingClients = const <Client>[];
    _lastIncomingCount = 0;
    if (!isTest) {
      (widget.updateService ?? DeskLinkUpdateService.instance)
          .ensureAutoCheckStarted();
      _loadQuickLaunchStore();
      unawaited(_refreshFavoritesCache());
    }
  }

  void _syncUserScope({required bool resetSettingsOnLogout}) {
    final store = _effectiveStore;
    final user = store?.currentUser;
    final nextKey = (store != null && store.isAuthenticated && user != null)
        ? DeskLinkAccountStore.computeSafeUserKey(user)
        : '';
    if (nextKey != _lastScopedUserKey) {
      final wasLoggedIn = _lastScopedUserKey.isNotEmpty;
      _lastScopedUserKey = nextKey;
      _resetTransientState();
      if (resetSettingsOnLogout && (wasLoggedIn || nextKey.isNotEmpty)) {
        cancelRemoteBlockCheck(_settingsRemoteBlock);
        _settingsRemoteBlock.value = false;
        _showSettings = false;
      }
    }
  }

  void _onStoreChanged() {
    _syncUserScope(resetSettingsOnLogout: true);
    if (mounted) {
      setState(() {});
      _queryHbbsOnlines();
    }
  }

  static bool _incomingClientListEquals(List<Client> a, List<Client> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final ca = a[i];
      final cb = b[i];
      if (ca.id != cb.id ||
          ca.peerId != cb.peerId ||
          ca.name != cb.name ||
          ca.isFileTransfer != cb.isFileTransfer ||
          ca.isViewCamera != cb.isViewCamera ||
          ca.isTerminal != cb.isTerminal ||
          ca.authorized != cb.authorized ||
          ca.disconnected != cb.disconnected) {
        return false;
      }
    }
    return true;
  }

  Future<void> _refreshIncomingClients({bool allowInTest = false}) async {
    if (isTest && !allowInTest) return;
    try {
      final raw = (await bind.mainGetCommon(key: 'incoming-clients')).trim();
      if (raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final parsed = <Client>[];
      for (final item in decoded) {
        if (item is Map) {
          parsed.add(Client.fromJson(Map<String, dynamic>.from(item)));
        }
      }
      if (mounted &&
          !_incomingClientListEquals(_polledIncomingClients, parsed)) {
        setState(() => _polledIncomingClients = parsed);
      }
    } catch (e) {
      debugPrint('DeskLinkDesktopHome incoming-clients poll failed: $e');
    }
  }

  @visibleForTesting
  Future<void> pollIncomingClientsForTesting() =>
      _refreshIncomingClients(allowInTest: true);

  Future<void> _refreshHostStatuses() async {
    if (isTest) return;
    if (widget.overridePermanentPasswordSet == null) {
      try {
        final isSet =
            (await bind.mainGetCommon(key: 'permanent-password-set')) == 'true';
        if (mounted && isSet != _permanentPasswordSet) {
          setState(() => _permanentPasswordSet = isSet);
        }
      } catch (e) {
        debugPrint('DeskLinkDesktopHome password check failed: $e');
      }
    }
    if (widget.overrideServiceStopped == null) {
      try {
        final stopped = await mainGetBoolOption(kOptionStopService);
        if (mounted && stopped != _serviceStopped) {
          setState(() => _serviceStopped = stopped);
        }
      } catch (e) {
        debugPrint('DeskLinkDesktopHome stop-service check failed: $e');
      }
    }
    if (widget.overrideVideoConnCount == null) {
      try {
        final status = jsonDecode(await bind.mainGetConnectStatus())
            as Map<String, dynamic>;
        final connCount = status['video_conn_count'];
        if (connCount is int && stateGlobal.videoConnCount.value != connCount) {
          stateGlobal.videoConnCount.value = connCount;
        }
      } catch (e) {
        debugPrint('DeskLinkDesktopHome connect-status check failed: $e');
      }
    }
    await _refreshIncomingClients();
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
    final store = _effectiveStore;
    if (store == null || !store.isAuthenticated || !store.hasValidServerConfig) {
      return;
    }
    if (isTest && widget.onQueryHbbsOnlines == null) return;

    final ids = store.windowsDevices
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
      debugPrint('DeskLinkDesktopHome queryOnlines failed: $e');
    }
  }

  bool? _effectiveHbbsState(
    DeskLinkAccountStore store,
    String normalizedPeerId,
  ) {
    if (!store.hasValidServerConfig) return null;
    if (widget.overrideHbbsOnlineStates != null &&
        widget.overrideHbbsOnlineStates!.containsKey(normalizedPeerId)) {
      return widget.overrideHbbsOnlineStates![normalizedPeerId];
    }
    return _hbbsOnlineStates[normalizedPeerId];
  }

  bool _readServiceStopped() {
    if (widget.overrideServiceStopped != null) {
      return widget.overrideServiceStopped!;
    }
    if (!isTest && Get.isRegistered<RxBool>(tag: 'stop-service')) {
      return Get.find<RxBool>(tag: 'stop-service').value;
    }
    return _serviceStopped;
  }

  int _readVideoConnCount() {
    if (widget.overrideVideoConnCount != null) {
      return widget.overrideVideoConnCount!;
    }
    return isTest ? 0 : stateGlobal.videoConnCount.value;
  }

  HostControlStatusSnapshot _buildHostSnapshot(
    ServerModel? model, {
    required bool serviceStopped,
    required bool permanentPasswordSet,
    required int videoConnCount,
  }) {
    final polledClients = List<Client>.unmodifiable(_polledIncomingClients);
    if (model != null) {
      final clients = model.clients.isNotEmpty
          ? List<Client>.unmodifiable(model.clients)
          : polledClients;
      return HostControlStatusSnapshot(
        deviceId: model.serverId.text.trim(),
        serviceStopped: serviceStopped,
        connectStatus: model.connectStatus,
        permanentPasswordSet: permanentPasswordSet,
        approveMode: model.approveMode,
        verificationMethod: model.verificationMethod,
        clients: clients,
        videoConnCount: videoConnCount,
      );
    }
    return HostControlStatusSnapshot(
      deviceId: '',
      serviceStopped: serviceStopped,
      connectStatus: 0,
      permanentPasswordSet: permanentPasswordSet,
      approveMode: '',
      verificationMethod: '',
      clients: polledClients,
      videoConnCount: videoConnCount,
    );
  }

  DeskLinkDeviceInfo? _resolveCurrentBinding(
    DeskLinkAccountStore store,
    HostControlStatusSnapshot snapshot,
  ) {
    final direct = store.currentDeviceBinding;
    if (direct != null) return direct;
    if (!snapshot.isDeviceIdReady) return null;
    final normId = DeskLinkAccountStore.normalizePeerId(snapshot.deviceId);
    for (final d in store.windowsDevices) {
      if (DeskLinkAccountStore.normalizePeerId(d.peerId) == normId) {
        return d;
      }
    }
    return null;
  }

  List<_DeviceListEntry> _buildSortedDevices(
    DeskLinkAccountStore store,
    HostControlStatusSnapshot hostSnapshot,
  ) {
    var currentId = DeskLinkAccountStore.normalizePeerId(store.currentDeviceId);
    if (currentId.isEmpty && hostSnapshot.isDeviceIdReady) {
      currentId = DeskLinkAccountStore.normalizePeerId(hostSnapshot.deviceId);
    }

    final seenIds = <String>{};
    final entries = <_DeviceListEntry>[];
    for (final d in store.windowsDevices) {
      final normId = DeskLinkAccountStore.normalizePeerId(d.peerId);
      if (normId.isEmpty || !seenIds.add(normId)) continue;
      final status = resolveDeskLinkDeviceStatus(
        d,
        hbbsOnline: _effectiveHbbsState(store, normId),
      );
      final isSelf = currentId.isNotEmpty && normId == currentId;
      entries.add((device: d, status: status, isSelf: isSelf));
    }

    entries.sort((a, b) {
      if (a.status.isOnline != b.status.isOnline) {
        return a.status.isOnline ? -1 : 1;
      }
      if (a.isSelf != b.isSelf) {
        return a.isSelf ? 1 : -1;
      }
      final nameCmp = a.device.displayName
          .toLowerCase()
          .compareTo(b.device.displayName.toLowerCase());
      if (nameCmp != 0) return nameCmp;
      return a.device.peerId.compareTo(b.device.peerId);
    });

    return entries;
  }

  _DeviceListEntry _pickDefaultSelectedEntry(List<_DeviceListEntry> entries) {
    for (final entry in entries) {
      if (!entry.isSelf && entry.status.isOnline) {
        return entry;
      }
    }
    for (final entry in entries) {
      if (!entry.isSelf) {
        return entry;
      }
    }
    return entries.first;
  }

  Future<void> _refreshDevicesInBackground() async {
    if (!mounted || _refreshing) return;
    final store = _effectiveStore;
    if (store == null || !store.isAuthenticated) return;
    if (!isTest) {
      final visible =
          rustDeskWinManager.getActiveWindows().contains(kWindowMainId);
      if (!visible || stateGlobal.isMinimized) return;
    }
    try {
      if (widget.onRefreshDevices != null) {
        await widget.onRefreshDevices!();
      } else {
        await store.refreshDevices();
      }
      await _queryHbbsOnlines(force: true);
    } catch (e) {
      debugPrint('DeskLinkDesktopHome background refresh failed: $e');
    }
  }

  Future<void> _handleRefresh(DeskLinkAccountStore store) async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _actionError = null;
    });
    try {
      if (widget.onRefreshDevices != null) {
        await widget.onRefreshDevices!();
      } else {
        await store.refreshDevices();
      }
      await _queryHbbsOnlines(force: true);
    } on DeskLinkApiException catch (e) {
      debugPrint('DeskLinkDesktopHome refreshDevices failed: $e');
      if (mounted) {
        setState(() => _actionError = e.message);
      }
    } catch (e) {
      debugPrint('DeskLinkDesktopHome refreshDevices exception: $e');
      if (mounted) {
        setState(() => _actionError = '刷新设备状态失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  Future<void> _handleRetryConfig(DeskLinkAccountStore store) async {
    if (_retryingConfig) return;
    setState(() => _retryingConfig = true);
    try {
      await store.retrySyncConfig();
      await _queryHbbsOnlines(force: true);
    } finally {
      if (mounted) {
        setState(() => _retryingConfig = false);
      }
    }
  }

  Future<void> _handleRelogin(DeskLinkAccountStore store) async {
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

  Future<void> _handleBindCurrentHost(DeskLinkAccountStore store) async {
    if (_bindingHost) return;
    setState(() {
      _bindingHost = true;
      _bindError = null;
    });
    try {
      await store.bindCurrentHost();
      if (mounted) {
        setState(() {
          _showSettings = false;
        });
        if (!isTest) {
          showToast('已将本机加入「我的设备」');
        }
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
        setState(() => _bindError = '加入设备失败，请检查网络连接');
      }
    } finally {
      if (mounted) {
        setState(() => _bindingHost = false);
      }
    }
  }

  Future<void> _handleDisconnectIncoming() async {
    if (_disconnectingIncoming) return;
    setState(() {
      _disconnectingIncoming = true;
      _actionError = null;
    });
    try {
      if (widget.onDisconnectIncoming != null) {
        await widget.onDisconnectIncoming!();
        await _refreshIncomingClients(allowInTest: true);
        if (mounted) {
          showToast('已断开远程控制会话');
        }
        return;
      }
      if (isTest) return;

      final model = _effectiveServerModel;
      try {
        await bind.mainGetCommon(key: 'close-all-incoming');
      } catch (e) {
        debugPrint('DeskLinkDesktopHome close-all-incoming failed: $e');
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
      await _refreshIncomingClients();
      if (mounted) {
        showToast('已断开远程控制会话');
      }
    } catch (_) {
      if (mounted) {
        setState(() => _actionError = '断开被控会话失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() => _disconnectingIncoming = false);
      }
    }
  }

  Future<void> _handleDisconnectSingleIncomingClient(Client client) async {
    if (_disconnectingClientIds.contains(client.id)) return;
    setState(() {
      _disconnectingClientIds.add(client.id);
      _actionError = null;
    });
    try {
      if (widget.onDisconnectIncomingClient != null) {
        await widget.onDisconnectIncomingClient!(client);
        await _refreshIncomingClients(allowInTest: true);
        if (mounted) {
          showToast('已断开远程控制');
        }
        return;
      }
      if (isTest) return;
      try {
        await bind.mainGetCommon(key: 'close-incoming:${client.id}');
      } catch (e) {
        debugPrint(
            'DeskLinkDesktopHome close-incoming:${client.id} failed: $e');
      }
      final model = _effectiveServerModel;
      if (model != null) {
        await model.updateClientState();
        if (model.clients.any((c) => c.id == client.id && !c.disconnected)) {
          await bind.cmCloseConnection(connId: client.id);
          await model.updateClientState();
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
      await _refreshIncomingClients();
      if (mounted) {
        showToast('已断开远程控制');
      }
    } catch (_) {
      if (mounted) {
        setState(() => _actionError = '断开远程会话失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() => _disconnectingClientIds.remove(client.id));
      }
    }
  }

  void _syncIncomingState(HostControlStatusSnapshot hostSnapshot) {
    final currentCount = hostSnapshot.activeSessionCount;
    final previousCount = _lastIncomingCount;
    _lastIncomingCount = currentCount;

    if (!hostSnapshot.isUnderRemoteControl) {
      if (_incomingDurationTicker != null) {
        _incomingDurationTicker!.cancel();
        _incomingDurationTicker = null;
      }
      _incomingStartedAt = null;
      _incomingClientStartedAt.clear();
      _incomingFullViewCollapsed = false;
      return;
    }

    if (previousCount == 0 && currentCount > 0) {
      _incomingFullViewCollapsed = false;
    }

    final anchor = widget.overrideIncomingStartedAt ?? DateTime.now();
    _incomingStartedAt ??= anchor;
    final activeIds = <int>{};
    for (final client in hostSnapshot.activeClients) {
      activeIds.add(client.id);
      _incomingClientStartedAt.putIfAbsent(client.id, () => anchor);
    }
    _incomingClientStartedAt.removeWhere((id, _) => !activeIds.contains(id));
    if (_incomingDurationTicker == null && mounted) {
      _incomingDurationTicker = Timer.periodic(
        const Duration(seconds: 1),
        (_) {
          if (mounted) {
            _incomingTick.value++;
          }
        },
      );
    }
  }

  void _setIncomingFullViewCollapsed(bool collapsed) {
    if (!mounted) return;
    setState(() => _incomingFullViewCollapsed = collapsed);
  }

  String _formatIncomingHms(DateTime? startedAt) {
    if (startedAt == null) return '00:00:00';
    final elapsed = DateTime.now().difference(startedAt);
    final totalSecs = elapsed.isNegative ? 0 : elapsed.inSeconds;
    final hours = totalSecs ~/ 3600;
    final minutes = (totalSecs % 3600) ~/ 60;
    final seconds = totalSecs % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(hours)}:${two(minutes)}:${two(seconds)}';
  }

  Future<void> _activateRemoteDevice(
    DeskLinkDeviceInfo device,
    DeskLinkOutgoingSessionState state,
  ) async {
    if (state == DeskLinkOutgoingSessionState.connected) {
      await _handleFocusRemote(device);
    } else if (state == DeskLinkOutgoingSessionState.idle) {
      await _handleStartRemote(device);
    }
  }

  Future<void> _handleStartRemote(
    DeskLinkDeviceInfo device, {
    bool viewOnly = false,
  }) async {
    final normId = DeskLinkAccountStore.normalizePeerId(device.peerId);
    if (normId.isEmpty || _startingRemotePeers.contains(normId)) {
      return;
    }
    _startingRemotePeers.add(normId);
    _effectiveSessionTracker.markConnecting(normId);
    try {
      if (widget.onStartRemoteWithOptions != null) {
        await widget.onStartRemoteWithOptions!(device, viewOnly: viewOnly);
        return;
      }
      if (widget.onStartRemote != null && !viewOnly) {
        await widget.onStartRemote!(device);
        return;
      }
      if (!isTest) {
        final store = _effectiveStore;
        if (store != null) {
          try {
            await store.preparePeerDirectRoute(device);
          } catch (e) {
            debugPrint('DeskLinkDesktopHome preparePeerDirectRoute failed: $e');
          }
        }
        try {
          await bind.mainSetPeerAlias(
            id: device.peerId,
            alias: device.displayName,
          );
        } catch (_) {}
        if (!mounted) {
          _effectiveSessionTracker.markClosed(normId);
          return;
        }
        final autoPassword = store?.resolveSameAccountConnectPassword(device);
        await connect(
          context,
          device.peerId,
          password: autoPassword,
          isSharedPassword: autoPassword != null ? true : null,
          displayName: device.displayName,
          viewOnly: viewOnly,
        );
      }
    } catch (e) {
      debugPrint(
          'DeskLinkDesktopHome start remote failed for ${device.peerId}: $e');
      _effectiveSessionTracker.markClosed(normId);
      if (mounted) {
        setState(() => _actionError = '启动远程会话失败，请重试');
      }
    } finally {
      _startingRemotePeers.remove(normId);
    }
  }

  Future<void> _handleFocusRemote(DeskLinkDeviceInfo device) async {
    if (widget.onFocusRemote != null) {
      await widget.onFocusRemote!(device);
    }
  }

  Future<void> _handleCancelConnecting(DeskLinkDeviceInfo device) async {
    if (widget.onCancelConnecting != null) {
      await widget.onCancelConnecting!(device);
      return;
    }
    _effectiveSessionTracker.markClosed(device.peerId);
  }

  Future<void> _handleDisconnectOutgoing(DeskLinkDeviceInfo device) async {
    if (widget.onDisconnectOutgoing != null) {
      await widget.onDisconnectOutgoing!(device);
      return;
    }
    _effectiveSessionTracker.markClosed(device.peerId);
  }

  Future<void> _handleRenameDevice(
    DeskLinkAccountStore store,
    DeskLinkDeviceInfo device,
  ) async {
    if (_deviceActionBusy) return;
    final newAlias = await showDeskLinkDialog<String>(
      context: context,
      builder: (ctx) => _DesktopRenameDeviceDialog(
        deviceName: device.displayName,
        initialAlias: device.alias,
      ),
    );
    if (newAlias == null || !mounted) return;

    setState(() {
      _deviceActionBusy = true;
      _actionError = null;
    });
    try {
      await store.renameDevice(device.peerId, newAlias);
    } on DeskLinkApiException catch (e) {
      if (mounted) setState(() => _actionError = e.message);
    } catch (_) {
      if (mounted) setState(() => _actionError = '重命名设备失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _deviceActionBusy = false);
    }
  }

  Future<void> _handleUnbindDevice(
    DeskLinkAccountStore store,
    DeskLinkDeviceInfo device,
  ) async {
    if (_deviceActionBusy) return;
    final confirmed = await showDeskLinkActionConfirmDialog(
      context: context,
      title: '解绑设备',
      message: '确定将「${device.displayName}」从当前账号的「我的设备」移除吗？',
      confirmLabel: '解绑设备',
      destructive: true,
      icon: Icons.link_off_rounded,
    );
    if (!confirmed || !mounted) return;

    setState(() {
      _deviceActionBusy = true;
      _actionError = null;
    });
    try {
      await store.unbindDevice(device.peerId);
      if (mounted &&
          _selectedPeerId ==
              DeskLinkAccountStore.normalizePeerId(device.peerId)) {
        setState(() => _selectedPeerId = null);
      }
    } on DeskLinkApiException catch (e) {
      if (mounted) setState(() => _actionError = e.message);
    } catch (_) {
      if (mounted) setState(() => _actionError = '解绑设备失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _deviceActionBusy = false);
    }
  }

  String get _quickLaunchScopeKey {
    final user = _effectiveStore?.currentUser;
    if (user == null) return 'guest';
    return DeskLinkAccountStore.computeSafeUserKey(user);
  }

  void _loadQuickLaunchStore() {
    if (isTest) return;
    try {
      final raw = bind.mainGetLocalOption(key: 'desklink_quick_launch_v1').trim();
      if (raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final prefix = '$_quickLaunchScopeKey:';
      _quickLaunchByPeer.clear();
      decoded.forEach((key, value) {
        if (key is! String || !key.startsWith(prefix) || value is! List) return;
        final peerId = key.substring(prefix.length);
        final items = <_QuickLaunchItem>[];
        for (final entry in value) {
          if (entry is Map) {
            final parsed =
                _QuickLaunchItem.fromJson(Map<String, dynamic>.from(entry));
            if (parsed != null) items.add(parsed);
          }
        }
        if (items.isNotEmpty) {
          _quickLaunchByPeer[peerId] = items;
        }
      });
    } catch (_) {}
  }

  Future<void> _saveQuickLaunchStore() async {
    if (isTest) return;
    try {
      final payload = <String, dynamic>{};
      final raw = bind.mainGetLocalOption(key: 'desklink_quick_launch_v1').trim();
      if (raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (k is String) payload[k] = v;
          });
        }
      }
      final prefix = '$_quickLaunchScopeKey:';
      payload.removeWhere((k, _) => k.startsWith(prefix));
      _quickLaunchByPeer.forEach((peerId, items) {
        if (items.isNotEmpty) {
          payload['$prefix$peerId'] =
              items.map((e) => e.toJson()).toList(growable: false);
        }
      });
      await bind.mainSetLocalOption(
        key: 'desklink_quick_launch_v1',
        value: jsonEncode(payload),
      );
    } catch (_) {}
  }

  Future<void> _refreshFavoritesCache() async {
    if (isTest || _loadingFavorites) return;
    setState(() => _loadingFavorites = true);
    try {
      final favs = await bind.mainGetFav();
      final favSet = favs
          .map(DeskLinkAccountStore.normalizePeerId)
          .where((id) => id.isNotEmpty)
          .toSet();
      final rawRecent = await bind.mainLoadRecentPeersForAb(filter: '[]');
      final recentList = <Map<String, dynamic>>[];
      if (rawRecent.trim().isNotEmpty) {
        final decoded = jsonDecode(rawRecent);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              recentList.add(Map<String, dynamic>.from(item));
            }
          }
        }
      }
      if (mounted) {
        setState(() {
          _favIdsCache = favSet;
          _recentPeersCache = recentList;
        });
      }
    } catch (_) {
    } finally {
      if (mounted) {
        setState(() => _loadingFavorites = false);
      }
    }
  }

  Future<void> _handleRemoveFavorite(
    DeskLinkAccountStore store,
    String peerId,
  ) async {
    final normId = DeskLinkAccountStore.normalizePeerId(peerId);
    setState(() {
      _favIdsCache = Set<String>.from(_favIdsCache)..remove(normId);
    });
    if (!isTest) {
      try {
        final current = await bind.mainGetFav();
        final next = current
            .where((id) => DeskLinkAccountStore.normalizePeerId(id) != normId)
            .toList(growable: false);
        await bind.mainStoreFav(favs: next);
        await store.syncCurrentScopeFavorites();
      } catch (_) {}
    }
  }

  Future<void> _handleLaunchPeerTool(
    DeskLinkAccountStore store,
    DeskLinkDeviceInfo device,
    _QuickLaunchKind kind,
  ) async {
    final currentId = DeskLinkAccountStore.normalizePeerId(store.currentDeviceId);
    final normId = DeskLinkAccountStore.normalizePeerId(device.peerId);
    if (currentId.isNotEmpty && normId == currentId) {
      if (!isTest && mounted) {
        showToast('当前为本机，请选择其他远端设备');
      }
      return;
    }

    if (kind == _QuickLaunchKind.desktop) {
      final state = _effectiveSessionTracker.stateFor(device.peerId);
      await _activateRemoteDevice(device, state);
      return;
    }
    if (kind == _QuickLaunchKind.viewOnly) {
      await _handleStartRemote(device, viewOnly: true);
      return;
    }

    if (isTest) return;
    try {
      await store.preparePeerDirectRoute(device);
    } catch (_) {}
    try {
      await bind.mainSetPeerAlias(
        id: device.peerId,
        alias: device.displayName,
      );
    } catch (_) {}
    if (!mounted) return;
    final autoPassword = store.resolveSameAccountConnectPassword(device);
    await connect(
      context,
      device.peerId,
      isFileTransfer: kind == _QuickLaunchKind.fileTransfer,
      isTerminal: kind == _QuickLaunchKind.terminal,
      isTcpTunneling: kind == _QuickLaunchKind.portForward,
      password: autoPassword,
      isSharedPassword: autoPassword != null ? true : null,
      displayName: device.displayName,
    );
  }

  Future<void> _handleAddQuickLaunch(DeskLinkDeviceInfo device) async {
    final normId = DeskLinkAccountStore.normalizePeerId(device.peerId);
    final existing = _quickLaunchByPeer[normId] ?? const <_QuickLaunchItem>[];
    final picked = await showDeskLinkDialog<_QuickLaunchKind>(
      context: context,
      builder: (ctx) => _QuickLaunchPickerDialog(
        existingKinds: existing.map((e) => e.kind).toSet(),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      final list = List<_QuickLaunchItem>.from(existing);
      if (!list.any((e) => e.kind == picked)) {
        list.add(_QuickLaunchItem(
          kind: picked,
          label: _QuickLaunchItem.defaultLabelFor(picked),
        ));
      }
      _quickLaunchByPeer[normId] = list;
    });
    await _saveQuickLaunchStore();
  }

  Future<void> _handleRemoveQuickLaunch(
    DeskLinkDeviceInfo device,
    _QuickLaunchKind kind,
  ) async {
    final normId = DeskLinkAccountStore.normalizePeerId(device.peerId);
    setState(() {
      final next = (_quickLaunchByPeer[normId] ?? const <_QuickLaunchItem>[])
          .where((e) => e.kind != kind)
          .toList(growable: false);
      if (next.isEmpty) {
        _quickLaunchByPeer.remove(normId);
      } else {
        _quickLaunchByPeer[normId] = next;
      }
    });
    await _saveQuickLaunchStore();
  }

  Future<void> _handleConnectByAssistId(
    DeskLinkAccountStore store,
    String rawId,
  ) async {
    final cleanId = DeskLinkAccountStore.normalizePeerId(rawId);
    if (cleanId.isEmpty) {
      setState(() => _assistError = '请输入有效的设备 ID');
      return;
    }
    setState(() {
      _assistError = null;
      _assistConnecting = true;
    });
    try {
      DeskLinkDeviceInfo? matched;
      for (final d in store.devices) {
        if (DeskLinkAccountStore.normalizePeerId(d.peerId) == cleanId) {
          matched = d;
          break;
        }
      }
      if (matched != null) {
        await _handleStartRemote(matched);
        return;
      }
      if (!isTest) {
        await connect(context, cleanId);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _assistError = '发起远程协助失败，请检查设备 ID');
      }
    } finally {
      if (mounted) {
        setState(() => _assistConnecting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = _effectiveStore;
    final tracker = _effectiveSessionTracker;
    final listenables = <Listenable>[
      tracker,
      if (store != null) store,
    ];

    final body = AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (context, _) {
        final isLoggedIn = store != null && store.isAuthenticated;
        if (!isLoggedIn && store != null && !store.isLoading) {
          _sawIdleLoggedOut = true;
        }
        final showBootstrapSkeleton = store != null &&
            !store.isInitialized &&
            store.isLoading &&
            store.configSyncError == null &&
            ((isLoggedIn && store.devices.isEmpty) ||
                (!isLoggedIn && !_sawIdleLoggedOut));
        if (showBootstrapSkeleton) {
          return DeskLinkDesktopHomeSkeleton(animate: !isTest);
        }
        if (store == null || (!isLoggedIn && !store.manualOnly)) {
          return _buildLoggedOutView(context, store);
        }

        final model = _effectiveServerModel;
        if (model == null) {
          return _buildLoggedInShell(
            context,
            store: store,
            tracker: tracker,
            hostSnapshot: _buildHostSnapshot(
              null,
              serviceStopped: _readServiceStopped(),
              permanentPasswordSet:
                  widget.overridePermanentPasswordSet ?? _permanentPasswordSet,
              videoConnCount: _readVideoConnCount(),
            ),
          );
        }

        return ChangeNotifierProvider<ServerModel>.value(
          value: model,
          child: Consumer<ServerModel>(
            builder: (context, activeModel, _) {
              if (widget.overrideServiceStopped != null &&
                  widget.overrideVideoConnCount != null) {
                return _buildLoggedInShell(
                  context,
                  store: store,
                  tracker: tracker,
                  hostSnapshot: _buildHostSnapshot(
                    activeModel,
                    serviceStopped: widget.overrideServiceStopped!,
                    permanentPasswordSet:
                        widget.overridePermanentPasswordSet ??
                            _permanentPasswordSet,
                    videoConnCount: widget.overrideVideoConnCount!,
                  ),
                );
              }
              if (isTest) {
                return _buildLoggedInShell(
                  context,
                  store: store,
                  tracker: tracker,
                  hostSnapshot: _buildHostSnapshot(
                    activeModel,
                    serviceStopped: _readServiceStopped(),
                    permanentPasswordSet:
                        widget.overridePermanentPasswordSet ??
                            _permanentPasswordSet,
                    videoConnCount: _readVideoConnCount(),
                  ),
                );
              }
              return Obx(() {
                return _buildLoggedInShell(
                  context,
                  store: store,
                  tracker: tracker,
                  hostSnapshot: _buildHostSnapshot(
                    activeModel,
                    serviceStopped: _readServiceStopped(),
                    permanentPasswordSet:
                        widget.overridePermanentPasswordSet ??
                            _permanentPasswordSet,
                    videoConnCount: _readVideoConnCount(),
                  ),
                );
              });
            },
          ),
        );
      },
    );

    return ColoredBox(
      color: DeskLinkTheme.uuShellBgFor(context),
      child: body,
    );
  }

  Widget _buildSettingsPane(
    BuildContext context, {
    required DeskLinkAccountStore? store,
    VoidCallback? onRequestLogin,
  }) {
    final settings = DeskLinkSettingsView(
      accountStore: store,
      serverModel: _effectiveServerModel,
      isAndroidPureController: false,
      onClose: closeSettings,
      onRequestLogin: onRequestLogin,
      overrideServiceStopped: widget.overrideServiceStopped,
      overrideVideoConnCount: widget.overrideVideoConnCount,
      overridePermanentPasswordSet: widget.overridePermanentPasswordSet,
      overrideInstalled: widget.overrideInstalled,
      overrideInstalledLowerVersion: widget.overrideInstalledLowerVersion,
      onToggleIncomingControl: widget.onToggleIncomingControl,
      onConfigurePassword: widget.onConfigurePassword,
      onDisconnectIncoming: widget.onDisconnectIncoming,
      updateService: widget.updateService,
    );
    final Widget pane =
        (widget.onInstallService == null && widget.onUpgradeService == null)
            ? settings
            : DeskLinkSettingsServiceScope(
                onInstallService: widget.onInstallService,
                onUpgradeService: widget.onUpgradeService,
                child: settings,
              );
    return buildRemoteBlock(
      block: _settingsRemoteBlock,
      mask: true,
      use: widget.overrideSettingsRemoteBlockUse ??
          (isTest ? () async => false : canBeBlocked),
      child: pane,
    );
  }

  Widget _buildLoggedOutView(
    BuildContext context,
    DeskLinkAccountStore? store,
  ) {
    if (_showSettings) {
      return Padding(
        padding: const EdgeInsets.only(top: 1),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: DeskLinkTheme.uuSurfaceWhiteFor(context),
            borderRadius: const BorderRadius.only(topLeft: Radius.circular(12)),
            border: Border(
              top: BorderSide(
                color: DeskLinkTheme.uuPaneBorderFor(context),
                width: 1,
              ),
            ),
          ),
          child: ClipRRect(
            borderRadius: const BorderRadius.only(topLeft: Radius.circular(12)),
            child: _buildSettingsPane(
              context,
              store: store,
              onRequestLogin: closeSettings,
            ),
          ),
        ),
      );
    }

    return Stack(
      children: [
        Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: DeskLinkLoginCard(
              accountStore: store,
              maxWidth: 390,
            ),
          ),
        ),
        Positioned(
          top: 12,
          right: 16,
          child: Tooltip(
            message: DeskLinkLabels.settingsTabLabel,
            child: Material(
              color: DeskLinkTheme.uuCardWhiteFor(context),
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: openSettings,
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: DeskLinkTheme.uuBorderFor(context),
                      width: 1,
                    ),
                  ),
                  child: Icon(
                    Icons.settings_outlined,
                    size: 18,
                    color: DeskLinkTheme.uuTextSecondaryFor(context),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLoggedInShell(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required DeskLinkOutgoingSessionTracker tracker,
    required HostControlStatusSnapshot hostSnapshot,
  }) {
    _syncIncomingState(hostSnapshot);
    final syncErr = store.configSyncError;
    if (syncErr != null && syncErr != _lastLoggedSyncError) {
      _lastLoggedSyncError = syncErr;
      debugPrint('DeskLinkDesktopHome configSyncError: $syncErr');
    } else if (syncErr == null) {
      _lastLoggedSyncError = null;
    }

    if (hostSnapshot.isUnderRemoteControl && !_incomingFullViewCollapsed) {
      return _buildIncomingFullWindowView(
        context,
        store: store,
        hostSnapshot: hostSnapshot,
        syncErr: syncErr,
      );
    }

    final entries = _buildSortedDevices(store, hostSnapshot);
    final remoteEntries =
        entries.where((e) => !e.isSelf).toList(growable: false);
    _DeviceListEntry? selectedEntry;
    if (remoteEntries.isNotEmpty) {
      if (_selectedPeerId != null) {
        for (final entry in remoteEntries) {
          if (DeskLinkAccountStore.normalizePeerId(entry.device.peerId) ==
              _selectedPeerId) {
            selectedEntry = entry;
            break;
          }
        }
      }
      selectedEntry ??= _pickDefaultSelectedEntry(remoteEntries);
    }

    bool isEditingText() =>
        FocusManager.instance.primaryFocus?.context?.widget is EditableText;

    void moveSelection(int delta) {
      if (_showSettings || isEditingText() || remoteEntries.isEmpty) return;
      final currentNorm = selectedEntry == null
          ? ''
          : DeskLinkAccountStore.normalizePeerId(selectedEntry.device.peerId);
      final currentIndex = remoteEntries.indexWhere(
        (e) =>
            DeskLinkAccountStore.normalizePeerId(e.device.peerId) == currentNorm,
      );
      final base = currentIndex < 0 ? 0 : currentIndex;
      final nextIndex = (base + delta).clamp(0, remoteEntries.length - 1);
      final nextPeerId = DeskLinkAccountStore.normalizePeerId(
          remoteEntries[nextIndex].device.peerId);
      if (_selectedPeerId != nextPeerId ||
          _activeNavSection != _DesktopNavSection.device) {
        setState(() {
          _activeNavSection = _DesktopNavSection.device;
          _selectedPeerId = nextPeerId;
        });
      }
    }

    void activateSelectedByKeyboard() {
      if (_showSettings ||
          _activeNavSection != _DesktopNavSection.device ||
          isEditingText() ||
          selectedEntry == null) {
        return;
      }
      if (selectedEntry.isSelf) return;
      final state = tracker.stateFor(selectedEntry.device.peerId);
      if (state == DeskLinkOutgoingSessionState.connected) {
        unawaited(_handleFocusRemote(selectedEntry.device));
      } else if (state == DeskLinkOutgoingSessionState.idle &&
          selectedEntry.status.isOnline) {
        unawaited(_handleStartRemote(selectedEntry.device));
      }
    }

    final showCollapsedIncomingBanner =
        hostSnapshot.isUnderRemoteControl && _incomingFullViewCollapsed;

    final Widget detailView;
    if (_showSettings) {
      detailView = KeyedSubtree(
        key: const ValueKey('desklink-settings-pane'),
        child: _buildSettingsPane(context, store: store),
      );
    } else if (_activeNavSection == _DesktopNavSection.allDevices) {
      detailView = KeyedSubtree(
        key: const ValueKey('desklink-all-devices-pane'),
        child: _buildAllDevicesPane(
          context,
          store: store,
          tracker: tracker,
          hostSnapshot: hostSnapshot,
          entries: entries,
        ),
      );
    } else if (store.manualOnly || _activeNavSection == _DesktopNavSection.assist) {
      detailView = KeyedSubtree(
        key: const ValueKey('desklink-assist-pane'),
        child: _buildRemoteAssistPane(
          context,
          store: store,
          hostSnapshot: hostSnapshot,
        ),
      );
    } else if (_activeNavSection == _DesktopNavSection.favorites) {
      detailView = KeyedSubtree(
        key: const ValueKey('desklink-favorites-pane'),
        child: _buildFavoritesPane(context, store: store),
      );
    } else if (selectedEntry == null) {
      detailView = KeyedSubtree(
        key: const ValueKey('desklink-empty-detail'),
        child: _buildEmptyDetailState(
          context,
          store: store,
          hostSnapshot: hostSnapshot,
          hasBoundDevices: entries.isNotEmpty,
        ),
      );
    } else {
      final detailPeerId =
          DeskLinkAccountStore.normalizePeerId(selectedEntry.device.peerId);
      detailView = KeyedSubtree(
        key: ValueKey('desklink-detail-$detailPeerId'),
        child: _buildDeviceDetailPane(
          context,
          store: store,
          tracker: tracker,
          hostSnapshot: hostSnapshot,
          entry: selectedEntry,
        ),
      );
    }

    final paneRadius = const BorderRadius.only(topLeft: Radius.circular(12));
    final paneBorder = DeskLinkTheme.uuPaneBorderFor(context);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_showSettings) {
            closeSettings();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () {
          if (!_showSettings && !_quickSearchOpen) {
            unawaited(openQuickSearch());
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () {
          if (!_showSettings && !_quickSearchOpen) {
            unawaited(openQuickSearch());
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            moveSelection(-1),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            moveSelection(1),
        const SingleActivator(LogicalKeyboardKey.enter):
            activateSelectedByKeyboard,
        const SingleActivator(LogicalKeyboardKey.numpadEnter):
            activateSelectedByKeyboard,
        const SingleActivator(LogicalKeyboardKey.f5): () {
          if (!isEditingText()) {
            unawaited(_handleRefresh(store));
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): () {
          if (!isEditingText()) {
            unawaited(_handleRefresh(store));
          }
        },
      },
      child: Focus(
        focusNode: _homeShortcutsFocusNode,
        autofocus: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!store.manualOnly) _buildSidebar(
              context,
              store: store,
              tracker: tracker,
              hostSnapshot: hostSnapshot,
              entries: remoteEntries,
              selectedEntry: selectedEntry,
            ),
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: DeskLinkTheme.uuSurfaceWhiteFor(context),
                  borderRadius: paneRadius,
                  border: Border(
                    left: BorderSide(color: paneBorder, width: 1),
                    top: BorderSide(color: paneBorder, width: 1),
                  ),
                ),
                child: ClipRRect(
                  borderRadius: paneRadius,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (syncErr != null)
                        _buildConfigErrorBanner(context, store),
                      if (showCollapsedIncomingBanner)
                        _buildIncomingCollapsedBanner(context, hostSnapshot),
                      if (_actionError != null)
                        _buildInlineActionError(context, _actionError!),
                      if (widget.updateService != null || !isTest)
                        DeskLinkUpdateBanner(
                          service: widget.updateService ??
                              DeskLinkUpdateService.instance,
                          hasActiveRemoteSession: () =>
                              _effectiveSessionTracker.activePeerIds.isNotEmpty ||
                              _buildHostSnapshot(
                                _effectiveServerModel,
                                serviceStopped: _readServiceStopped(),
                                permanentPasswordSet:
                                    widget.overridePermanentPasswordSet ??
                                        _permanentPasswordSet,
                                videoConnCount: _readVideoConnCount(),
                              ).isUnderRemoteControl,
                        ),
                      Expanded(
                        child: AnimatedSwitcher(
                          duration: DeskLinkMotion.effectiveDuration(
                            context,
                            DeskLinkMotion.crossFade,
                          ),
                          switchInCurve: DeskLinkMotion.easeOut,
                          switchOutCurve: DeskLinkMotion.easeIn,
                          layoutBuilder: (currentChild, previousChildren) {
                            return Stack(
                              fit: StackFit.expand,
                              alignment: Alignment.topLeft,
                              children: [
                                ...previousChildren,
                                if (currentChild != null) currentChild,
                              ],
                            );
                          },
                          child: detailView,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSidebar(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required DeskLinkOutgoingSessionTracker tracker,
    required HostControlStatusSnapshot hostSnapshot,
    required List<_DeviceListEntry> entries,
    required _DeviceListEntry? selectedEntry,
  }) {
    final selectedNormId = selectedEntry == null
        ? ''
        : DeskLinkAccountStore.normalizePeerId(selectedEntry.device.peerId);
    final footerDividerColor = DeskLinkTheme.hairlineColor(context);

    return Container(
      width: 240,
      color: DeskLinkTheme.uuShellBgFor(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DeskLinkSpacing.sm,
              DeskLinkSpacing.sm,
              DeskLinkSpacing.sm,
              DeskLinkSpacing.xs,
            ),
            child: Tooltip(
              message: '快速搜索并连接设备 (Ctrl+K)',
              child: Material(
                color: DeskLinkTheme.subtleColor(context),
                borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                child: InkWell(
                  borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                  hoverColor: DeskLinkTheme.selectedColor(context),
                  onTap: () => unawaited(openQuickSearch()),
                  child: Container(
                    height: 32,
                    padding: const EdgeInsets.symmetric(
                      horizontal: DeskLinkSpacing.sm,
                    ),
                    decoration: BoxDecoration(
                      borderRadius:
                          BorderRadius.circular(DeskLinkRadii.control),
                      border: Border.all(
                        color: DeskLinkTheme.hairlineColor(context),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.search_rounded,
                          size: 15,
                          color: DeskLinkTheme.textMuted(context),
                        ),
                        const SizedBox(width: DeskLinkSpacing.xs + 2),
                        Expanded(
                          child: Text(
                            '搜索设备',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: DeskLinkTheme.textMuted(context),
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: DeskLinkTheme.cardColor(context),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: DeskLinkTheme.hairlineColor(context),
                            ),
                          ),
                          child: Text(
                            'Ctrl+K',
                            style: DeskLinkTheme.tabularTextStyle(
                              context,
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                              color: DeskLinkTheme.textMuted(context),
                              height: 1.1,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
              children: [
                _buildSidebarGroupHeader(
                  context,
                  icon: Icons.devices_outlined,
                  title: DeskLinkLabels.myDevicesTitle,
                  expanded: _devicesExpanded,
                  onTap: () =>
                      setState(() => _devicesExpanded = !_devicesExpanded),
                ),
                if (_devicesExpanded) ...[
                  for (final entry in entries)
                    _buildSidebarDeviceRow(
                      context,
                      store: store,
                      entry: entry,
                      hostSnapshot: hostSnapshot,
                      selected: !_showSettings &&
                          _activeNavSection == _DesktopNavSection.device &&
                          DeskLinkAccountStore.normalizePeerId(
                                  entry.device.peerId) ==
                              selectedNormId,
                      sessionState: tracker.stateFor(entry.device.peerId),
                      onTap: () {
                        setState(() {
                          _showSettings = false;
                          _activeNavSection = _DesktopNavSection.device;
                          _selectedPeerId =
                              DeskLinkAccountStore.normalizePeerId(
                                  entry.device.peerId);
                        });
                      },
                      onDoubleTap: (!entry.isSelf && entry.status.isOnline)
                          ? () {
                              setState(() {
                                _showSettings = false;
                                _activeNavSection = _DesktopNavSection.device;
                                _selectedPeerId =
                                    DeskLinkAccountStore.normalizePeerId(
                                        entry.device.peerId);
                              });
                              unawaited(_activateRemoteDevice(
                                entry.device,
                                tracker.stateFor(entry.device.peerId),
                              ));
                            }
                          : null,
                    ),
                  _buildSidebarNavItem(
                    context,
                    selected: !_showSettings &&
                        _activeNavSection == _DesktopNavSection.allDevices,
                    onTap: () {
                      setState(() {
                        _showSettings = false;
                        _activeNavSection = _DesktopNavSection.allDevices;
                      });
                    },
                    child: Row(
                      children: [
                        const SizedBox(width: 13),
                        const SizedBox(
                          width: 22,
                          height: 22,
                          child: Center(
                            child: _FourDotsBlueIcon(size: 16),
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            DeskLinkLabels.allDevicesTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w400,
                              color: DeskLinkTheme.uuTextPrimaryFor(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                _buildSidebarGroupHeader(
                  context,
                  icon: Icons.widgets_outlined,
                  title: DeskLinkLabels.remoteAssistTitle,
                  expanded: _assistExpanded,
                  onTap: () =>
                      setState(() => _assistExpanded = !_assistExpanded),
                ),
                if (_assistExpanded) ...[
                  _buildSidebarNavItem(
                    context,
                    selected: !_showSettings &&
                        _activeNavSection == _DesktopNavSection.assist,
                    onTap: () {
                      setState(() {
                        _showSettings = false;
                        _activeNavSection = _DesktopNavSection.assist;
                      });
                    },
                    child: Row(
                      children: [
                        const SizedBox(width: 13),
                        const SizedBox(
                          width: 22,
                          height: 22,
                          child: Center(
                            child: _AssistScreensBlueIcon(size: 17),
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            DeskLinkLabels.startAssistTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w400,
                              color: DeskLinkTheme.uuTextPrimaryFor(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _buildSidebarNavItem(
                    context,
                    selected: !_showSettings &&
                        _activeNavSection == _DesktopNavSection.favorites,
                    onTap: () {
                      setState(() {
                        _showSettings = false;
                        _activeNavSection = _DesktopNavSection.favorites;
                      });
                      unawaited(_refreshFavoritesCache());
                    },
                    child: Row(
                      children: [
                        const SizedBox(width: 13),
                        const SizedBox(
                          width: 22,
                          height: 22,
                          child: Center(
                            child: _FavoriteRibbonBlueIcon(size: 16),
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            DeskLinkLabels.favoriteDevicesTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w400,
                              color: DeskLinkTheme.uuTextPrimaryFor(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (_bindError != null) ...[
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Text(
                      _bindError!,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: DeskLinkTheme.dangerAccent(context),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Container(height: 1, color: footerDividerColor),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: _buildSidebarNavItem(
              context,
              selected: _showSettings,
              onTap: openSettings,
              child: Row(
                children: [
                  Icon(
                    Icons.settings_outlined,
                    size: 18,
                    color: DeskLinkTheme.uuTextPrimaryFor(context),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    DeskLinkLabels.settingsTabLabel,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight:
                          _showSettings ? FontWeight.w500 : FontWeight.w400,
                      color: DeskLinkTheme.uuTextPrimaryFor(context),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSidebarGroupHeader(
    BuildContext context, {
    required IconData icon,
    required String title,
    required bool expanded,
    required VoidCallback onTap,
  }) {
    final textColor = DeskLinkTheme.textPrimary(context);
    return InkWell(
      onTap: onTap,
      hoverColor: DeskLinkTheme.subtleColor(context),
      child: SizedBox(
        height: 36,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 14, 0),
          child: Row(
            children: [
              Icon(
                icon,
                size: 16,
                color: DeskLinkTheme.textSecondary(context),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: textColor,
                  ),
                ),
              ),
              AnimatedRotation(
                turns: expanded ? 0.0 : 0.5,
                duration: DeskLinkMotion.effectiveDuration(
                  context,
                  DeskLinkMotion.fast,
                ),
                curve: DeskLinkMotion.easeOut,
                child: Icon(
                  Icons.keyboard_arrow_up_rounded,
                  size: 16,
                  color: DeskLinkTheme.textMuted(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSidebarNavItem(
    BuildContext context, {
    required bool selected,
    required Widget child,
    required VoidCallback onTap,
    VoidCallback? onDoubleTap,
  }) {
    final accent = DeskLinkTheme.actionBlue(context);
    final selectedBg = DeskLinkTheme.selectedColor(context);
    final hoverBg = DeskLinkTheme.subtleColor(context);
    final animDuration = DeskLinkMotion.effectiveDuration(
      context,
      DeskLinkMotion.crossFade,
    );

    return SizedBox(
      height: 40,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          AnimatedContainer(
            duration: animDuration,
            curve: DeskLinkMotion.easeOut,
            width: 3,
            height: selected ? 20 : 0,
            decoration: BoxDecoration(
              color: selected ? accent : Colors.transparent,
              borderRadius: const BorderRadius.horizontal(
                right: Radius.circular(3),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
            child: AnimatedContainer(
              duration: animDuration,
              curve: DeskLinkMotion.easeOut,
              decoration: BoxDecoration(
                color: selected ? selectedBg : Colors.transparent,
                borderRadius: BorderRadius.circular(DeskLinkRadii.control),
              ),
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                child: InkWell(
                  borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                  hoverColor: selected ? selectedBg : hoverBg,
                  onTap: onTap,
                  onDoubleTap: onDoubleTap,
                  child: SizedBox(
                    height: 38,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: child,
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

  ({String label, String tooltip})? _transportBadgeFor(
    DeskLinkAccountStore store,
    _DeviceListEntry entry,
  ) {
    if (!entry.status.isOnline) return null;
    final normId = DeskLinkAccountStore.normalizePeerId(entry.device.peerId);
    if (!isTest && normId.isNotEmpty) {
      try {
        for (final p in gFFI.lanPeersModel.peers) {
          if (DeskLinkAccountStore.normalizePeerId(p.id) == normId) {
            return (label: 'LAN', tooltip: '局域网直连就绪');
          }
        }
      } catch (_) {}
    }
    if (store.isTailscaleReady && entry.device.hasTailscaleIp) {
      return (label: '直连', tooltip: '组网直连就绪');
    }
    return null;
  }

  Widget _buildSidebarDeviceRow(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required _DeviceListEntry entry,
    required HostControlStatusSnapshot hostSnapshot,
    required bool selected,
    required DeskLinkOutgoingSessionState sessionState,
    required VoidCallback onTap,
    VoidCallback? onDoubleTap,
  }) {
    final isOnline = entry.status.isOnline;
    final outgoingConnected =
        sessionState == DeskLinkOutgoingSessionState.connected;
    final incomingConnected =
        entry.isSelf && hostSnapshot.isUnderRemoteControl;
    final activeSessionCount = outgoingConnected
        ? 1
        : (incomingConnected ? hostSnapshot.activeSessionCount : 0);
    final transportBadge = _transportBadgeFor(store, entry);
    final accent = DeskLinkTheme.actionBlue(context);

    return _buildSidebarNavItem(
      context,
      selected: selected,
      onTap: onTap,
      onDoubleTap: onDoubleTap,
      child: Row(
        children: [
          if (isOnline)
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: DeskLinkTheme.uuOnlineGreen,
              ),
            )
          else
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: DeskLinkTheme.textMuted(context).withOpacity(0.45),
              ),
            ),
          const SizedBox(width: 7),
          _buildOsBadge(context, os: entry.device.os, online: isOnline),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              entry.device.displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                color: isOnline
                    ? DeskLinkTheme.textPrimary(context)
                    : DeskLinkTheme.textMuted(context),
              ),
            ),
          ),
          if (transportBadge != null) ...[
            const SizedBox(width: 4),
            Tooltip(
              message: transportBadge.tooltip,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: DeskLinkTheme.successAccent(context).withOpacity(0.14),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  transportBadge.label,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: DeskLinkTheme.successAccent(context),
                    height: 1.0,
                  ),
                ),
              ),
            ),
          ],
          if (sessionState == DeskLinkOutgoingSessionState.connecting) ...[
            const SizedBox(width: 6),
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: accent,
              ),
            ),
          ] else if (activeSessionCount > 0) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(5),
                border: Border.all(
                  color: accent,
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.connected_tv_rounded,
                    size: 11.5,
                    color: accent,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    '$activeSessionCount',
                    style: DeskLinkTheme.tabularTextStyle(
                      context,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: accent,
                      height: 1.0,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildOsBadge(
    BuildContext context, {
    required String os,
    required bool online,
    double size = 22,
    double borderRadius = 5,
    Color? overrideBg,
  }) {
    final lower = os.trim().toLowerCase();
    final bgColor = overrideBg ??
        (online
            ? DeskLinkTheme.actionBlue(context)
            : (DeskLinkTheme.isDark(context)
                ? DeskLinkTheme.darkElevated
                : const Color(0xFFA1A1AA)));
    final iconSize = size * 0.60;

    Widget glyph;
    if (lower.contains('mac') ||
        lower.contains('darwin') ||
        lower.contains('apple')) {
      glyph = Icon(Icons.apple, size: iconSize, color: Colors.white);
    } else if (lower.contains('linux') || lower.contains('ubuntu')) {
      glyph = Icon(Icons.terminal_rounded, size: iconSize * 0.92, color: Colors.white);
    } else if (lower.contains('android')) {
      glyph = Icon(
        Icons.phone_android_rounded,
        size: iconSize * 0.92,
        color: Colors.white,
      );
    } else {
      glyph = CustomPaint(
        size: Size(size * 0.5, size * 0.5),
        painter: _WindowsGridLogoPainter(),
      );
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(borderRadius),
      ),
      alignment: Alignment.center,
      child: glyph,
    );
  }

  Widget _buildConfigErrorBanner(
    BuildContext context,
    DeskLinkAccountStore store,
  ) {
    final busy = _retryingConfig || _loggingOut || store.isLoading;
    final danger = DeskLinkTheme.dangerAccent(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(28, 14, 28, 0),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: DeskLinkTheme.dangerBg(context),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: danger.withOpacity(0.32), width: 1),
      ),
      child: Row(
        children: [
          Icon(Icons.sync_problem_rounded, size: 17, color: danger),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '配置加载失败，请重试或重新登录',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: danger,
              ),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              side: BorderSide(color: DeskLinkTheme.uuBorderFor(context)),
              backgroundColor: DeskLinkTheme.uuCardWhiteFor(context),
            ),
            onPressed: busy ? null : () => _handleRetryConfig(store),
            child: Text(
              DeskLinkLabels.retryLabel,
              style: TextStyle(
                fontSize: 12,
                color: DeskLinkTheme.uuTextPrimaryFor(context),
              ),
            ),
          ),
          const SizedBox(width: 6),
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: busy ? null : () => _handleRelogin(store),
            child: Text(
              DeskLinkLabels.reloginLabel,
              style: TextStyle(fontSize: 12, color: danger),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInlineActionError(BuildContext context, String message) {
    final danger = DeskLinkTheme.dangerAccent(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(28, 12, 28, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: DeskLinkTheme.dangerBg(context),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: danger.withOpacity(0.30), width: 1),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 16, color: danger),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 12, color: danger),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 24, height: 24),
            icon: Icon(Icons.close_rounded, size: 15, color: danger),
            onPressed: () => setState(() => _actionError = null),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveSessionBlueBanner(
    BuildContext context, {
    required String tag,
    required String message,
    required bool busy,
    required VoidCallback onDisconnect,
    VoidCallback? onFocusWindow,
  }) {
    return Container(
      height: 46,
      padding: const EdgeInsets.fromLTRB(14, 0, 12, 0),
      decoration: BoxDecoration(
        color: DeskLinkTheme.uuBannerBlueBgFor(context),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            Icons.connected_tv_rounded,
            size: 18,
            color: DeskLinkTheme.actionBlue(context),
          ),
          const SizedBox(width: 8),
          Text(
            tag,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: DeskLinkTheme.actionBlue(context),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w400,
                color: DeskLinkTheme.actionBlue(context),
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            height: 28,
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                backgroundColor: DeskLinkTheme.cardColor(context),
                foregroundColor: DeskLinkTheme.textPrimary(context),
                side: BorderSide(
                  color: DeskLinkTheme.hairlineColor(context),
                  width: 1,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(4),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: busy ? null : onDisconnect,
              child: busy
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 1.8),
                    )
                  : const Text(
                      DeskLinkLabels.disconnectAllControl,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 4),
          PopupMenuButton<String>(
            tooltip: '会话操作',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 132),
            offset: const Offset(0, 32),
            color: DeskLinkTheme.uuCardWhiteFor(context),
            surfaceTintColor: Colors.transparent,
            elevation: 6,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(color: DeskLinkTheme.uuBorderFor(context)),
            ),
            onSelected: (value) {
              if (value == 'focus') {
                onFocusWindow?.call();
              } else if (value == 'disconnect') {
                onDisconnect();
              }
            },
            itemBuilder: (ctx) => [
              if (onFocusWindow != null)
                const PopupMenuItem<String>(
                  value: 'focus',
                  child: Text(DeskLinkLabels.showRemoteWindow),
                ),
              PopupMenuItem<String>(
                value: 'disconnect',
                child: Text(
                  DeskLinkLabels.disconnectAllControl,
                  style: TextStyle(color: DeskLinkTheme.dangerAccent(ctx)),
                ),
              ),
            ],
            child: const SizedBox(
              width: 24,
              height: 28,
              child: Center(
                child: Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 16,
                  color: DeskLinkTheme.uuPrimaryBlue,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyDetailState(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required HostControlStatusSnapshot hostSnapshot,
    bool hasBoundDevices = false,
  }) {
    final hostIdReady =
        DeskLinkAccountStore.isReadyDeviceId(store.currentDeviceId) ||
            hostSnapshot.isDeviceIdReady;
    final canBind = !hasBoundDevices &&
        !store.isCurrentDeviceBound &&
        _resolveCurrentBinding(store, hostSnapshot) == null &&
        hostIdReady;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 440),
          padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 28),
          decoration: BoxDecoration(
            color: DeskLinkTheme.uuCardWhiteFor(context),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: DeskLinkTheme.uuBorderFor(context),
              width: 1,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: DeskLinkTheme.uuBannerBlueBgFor(context),
                  borderRadius: BorderRadius.circular(14),
                ),
                alignment: Alignment.center,
                child: const Icon(
                  Icons.devices_rounded,
                  size: 28,
                  color: DeskLinkTheme.uuPrimaryBlue,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                hasBoundDevices ? '暂无其他已绑定设备' : '暂无已绑定的设备',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: DeskLinkTheme.uuTextPrimaryFor(context),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                hasBoundDevices
                    ? '本机已加入「我的设备」，可在其他电脑或手机登录同一账号进行远控，或发起远程协助。'
                    : '登录同一账号并点击「将本机加入我的设备」，即可免密一键远控。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: DeskLinkTheme.uuTextMutedFor(context),
                ),
              ),
              if (hasBoundDevices) ...[
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: DeskLinkTheme.uuPrimaryBlue,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed: () {
                        setState(() {
                          _showSettings = false;
                          _activeNavSection = _DesktopNavSection.assist;
                        });
                      },
                      icon: const Icon(Icons.support_agent_rounded, size: 16),
                      label: const Text(DeskLinkLabels.remoteAssistTitle),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(
                          color: DeskLinkTheme.uuBorderFor(context),
                        ),
                        foregroundColor: DeskLinkTheme.uuTextPrimaryFor(context),
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed: () {
                        setState(() {
                          _showSettings = false;
                          _activeNavSection = _DesktopNavSection.allDevices;
                        });
                      },
                      icon: const Icon(Icons.apps_rounded, size: 16),
                      label: const Text(DeskLinkLabels.allDevicesTitle),
                    ),
                  ],
                ),
              ] else if (canBind) ...[
                const SizedBox(height: 18),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: DeskLinkTheme.uuPrimaryBlue,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: _bindingHost
                      ? null
                      : () => _handleBindCurrentHost(store),
                  icon: const Icon(Icons.add_to_queue_rounded, size: 16),
                  label: const Text(DeskLinkLabels.bindCurrentDevice),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDeviceDetailPane(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required DeskLinkOutgoingSessionTracker tracker,
    required HostControlStatusSnapshot hostSnapshot,
    required _DeviceListEntry entry,
  }) {
    final device = entry.device;
    final status = entry.status;
    final outgoingState = tracker.stateFor(device.peerId);
    final normPeerId = DeskLinkAccountStore.normalizePeerId(device.peerId);
    final quickItems = _quickLaunchByPeer[normPeerId] ?? const <_QuickLaunchItem>[];
    final showOutgoingBanner =
        outgoingState == DeskLinkOutgoingSessionState.connected;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 18, 28, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildDeviceDetailHeader(
            context,
            store: store,
            device: device,
            isOnline: status.isOnline,
          ),
          if (showOutgoingBanner) ...[
            const SizedBox(height: 16),
            _buildActiveSessionBlueBanner(
              context,
              tag: DeskLinkLabels.incomingControlTag,
              message: '本机正在控制此电脑',
              busy: false,
              onDisconnect: () => _handleDisconnectOutgoing(device),
              onFocusWindow: () => _handleFocusRemote(device),
            ),
          ],
          const SizedBox(height: 16),
          _buildHeroCardWithActionStrip(
            context,
            store: store,
            entry: entry,
            outgoingState: outgoingState,
          ),
          const SizedBox(height: 16),
          _buildQuickLaunchSection(
            context,
            store: store,
            device: device,
            items: quickItems,
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceDetailHeader(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required DeskLinkDeviceInfo device,
    required bool isOnline,
  }) {
    final isDark = DeskLinkTheme.isDark(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: isOnline
                ? (isDark
                    ? DeskLinkTheme.darkElevated
                    : DeskLinkTheme.uuOnlineBlack)
                : DeskLinkTheme.textMuted(context).withOpacity(0.85),
            borderRadius: BorderRadius.circular(999),
            border: isDark
                ? Border.all(color: DeskLinkTheme.hairlineColor(context))
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isOnline) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: DeskLinkTheme.uuOnlineGreen,
                  ),
                ),
                const SizedBox(width: 5),
              ],
              Text(
                isOnline ? DeskLinkLabels.online : DeskLinkLabels.offline,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                  height: 1.15,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            device.displayName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
              color: DeskLinkTheme.uuTextPrimaryFor(context),
            ),
          ),
        ),
        const SizedBox(width: 6),
        _buildDeviceMoreMenu(context, store: store, device: device),
        const SizedBox(width: 8),
        TextButton.icon(
          style: TextButton.styleFrom(
            backgroundColor: DeskLinkTheme.subtleColor(context),
            foregroundColor: DeskLinkTheme.textSecondary(context),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
          ),
          onPressed: () async {
            try {
              await Clipboard.setData(ClipboardData(text: device.peerId));
              if (mounted) showToast('设备 ID 已复制');
            } catch (_) {
              if (mounted) setState(() => _actionError = '复制设备 ID 失败，请重试');
            }
          },
          icon: const Icon(Icons.copy_rounded, size: 14),
          label: Text(
            'ID  ${formatID(device.peerId)}',
            style: DeskLinkTheme.tabularTextStyle(context, fontSize: 12),
          ),
        ),
      ],
    );
  }

  Widget _buildDeviceMoreMenu(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required DeskLinkDeviceInfo device,
    IconData icon = Icons.more_vert_rounded,
    double boxSize = 28,
  }) {
    return PopupMenuButton<String>(
      tooltip: '设备操作',
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 132),
      offset: const Offset(0, 32),
      color: DeskLinkTheme.uuCardWhiteFor(context),
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: DeskLinkTheme.uuBorderFor(context)),
      ),
      onSelected: (value) {
        if (value == 'rename') {
          _handleRenameDevice(store, device);
        } else if (value == 'refresh') {
          _handleRefresh(store);
        } else if (value == 'unbind') {
          _handleUnbindDevice(store, device);
        }
      },
      itemBuilder: (ctx) => [
        const PopupMenuItem<String>(
          value: 'rename',
          child: Text('重命名'),
        ),
        const PopupMenuItem<String>(
          value: 'refresh',
          child: Text(DeskLinkLabels.refreshStatus),
        ),
        PopupMenuItem<String>(
          value: 'unbind',
          child: Text(
            '解绑',
            style: TextStyle(color: DeskLinkTheme.dangerAccent(ctx)),
          ),
        ),
      ],
      child: SizedBox(
        width: boxSize,
        height: boxSize,
        child: Center(
          child: Icon(
            icon,
            size: 18,
            color: DeskLinkTheme.uuTextSecondaryFor(context),
          ),
        ),
      ),
    );
  }

  Widget _buildHeroCardWithActionStrip(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required _DeviceListEntry entry,
    required DeskLinkOutgoingSessionState outgoingState,
  }) {
    final borderColor = DeskLinkTheme.hairlineColor(context);
    final stripBg = DeskLinkTheme.cardColor(context);
    final dividerColor = DeskLinkTheme.hairlineColor(context);
    final device = entry.device;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(DeskLinkRadii.card - 1),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: _buildHeroStage(
                context,
                store: store,
                entry: entry,
                outgoingState: outgoingState,
              ),
            ),
            Container(
              height: 54,
              decoration: BoxDecoration(
                color: stripBg,
                border: Border(
                  top: BorderSide(color: dividerColor, width: 1),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _HeroActionStripButton(
                      icon: Icons.folder_copy_outlined,
                      label: '文件传输',
                      tooltip: '打开文件传输',
                      onTap: () => _handleLaunchPeerTool(
                        store,
                        device,
                        _QuickLaunchKind.fileTransfer,
                      ),
                    ),
                  ),
                  Container(width: 0.5, height: 26, color: dividerColor),
                  Expanded(
                    child: _HeroActionStripButton(
                      icon: Icons.ondemand_video_outlined,
                      label: '观看模式',
                      tooltip: '以观看模式查看远程桌面',
                      onTap: () => _handleLaunchPeerTool(
                        store,
                        device,
                        _QuickLaunchKind.viewOnly,
                      ),
                    ),
                  ),
                  Container(width: 0.5, height: 26, color: dividerColor),
                  Expanded(
                    child: _HeroActionStripButton(
                      icon: Icons.terminal_rounded,
                      label: '终端',
                      tooltip: '打开远程终端',
                      onTap: () => _handleLaunchPeerTool(
                        store,
                        device,
                        _QuickLaunchKind.terminal,
                      ),
                    ),
                  ),
                  Container(width: 0.5, height: 26, color: dividerColor),
                  Expanded(
                    child: _HeroActionStripButton(
                      icon: Icons.cable_rounded,
                      label: '端口映射',
                      tooltip: '配置端口映射',
                      onTap: () => _handleLaunchPeerTool(
                        store,
                        device,
                        _QuickLaunchKind.portForward,
                      ),
                    ),
                  ),
                  Container(width: 0.5, height: 26, color: dividerColor),
                  SizedBox(
                    width: 56,
                    height: 54,
                    child: Center(
                      child: _buildDeviceMoreMenu(
                        context,
                        store: store,
                        device: device,
                        icon: Icons.grid_view_rounded,
                        boxSize: 40,
                      ),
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

  Widget _buildHeroStage(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required _DeviceListEntry entry,
    required DeskLinkOutgoingSessionState outgoingState,
  }) {
    final device = entry.device;
    final status = entry.status;
    final fallbackStage = CustomPaint(
      painter: _ProceduralDesktopWallpaperPainter(dimmed: !status.isOnline),
    );

    if (entry.isSelf) {
      return Stack(
        fit: StackFit.expand,
        children: [
          _HeroStageBackdrop(
            peerId: device.peerId,
            wallpaperB64: device.wallpaperB64,
            dimmed: !status.isOnline,
            fallback: fallbackStage,
          ),
          Container(color: const Color(0x66101114)),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.desktop_windows_rounded,
                  size: 44,
                  color: Colors.white,
                ),
                const SizedBox(height: 10),
                const Text(
                  '当前为本机',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  '在其他设备登录同一账号即可远控本机',
                  style: TextStyle(fontSize: 12.5, color: Color(0xFFD1D5DB)),
                ),
                const SizedBox(height: 14),
                DeskLinkButton(
                  variant: DeskLinkButtonVariant.primary,
                  height: 36,
                  borderRadius: DeskLinkRadii.control,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  onPressed: openSettings,
                  label: '被控设置',
                ),
              ],
            ),
          ),
        ],
      );
    }

    if (outgoingState == DeskLinkOutgoingSessionState.connected) {
      return Stack(
        fit: StackFit.expand,
        children: [
          _HeroStageBackdrop(
            peerId: device.peerId,
            wallpaperB64: device.wallpaperB64,
            dimmed: !status.isOnline,
            fallback: fallbackStage,
          ),
          Container(color: const Color(0x8C101114)),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CustomPaint(
                  size: const Size(56, 56),
                  painter: _MonitorWifiIconPainter(color: Colors.white),
                ),
                const SizedBox(height: 10),
                const Text(
                  DeskLinkLabels.establishedConnection,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFFE5E7EB),
                  ),
                ),
                const SizedBox(height: 14),
                DeskLinkButton(
                  variant: DeskLinkButtonVariant.primary,
                  height: 36,
                  borderRadius: DeskLinkRadii.control,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  onPressed: () => _handleFocusRemote(device),
                  label: DeskLinkLabels.showRemoteWindow,
                ),
              ],
            ),
          ),
        ],
      );
    }

    if (outgoingState == DeskLinkOutgoingSessionState.connecting) {
      return Stack(
        fit: StackFit.expand,
        children: [
          _HeroStageBackdrop(
            peerId: device.peerId,
            wallpaperB64: device.wallpaperB64,
            dimmed: !status.isOnline,
            fallback: fallbackStage,
          ),
          Container(color: const Color(0x78101114)),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '正在连接 ${device.displayName}...',
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 14),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: Color(0x99FFFFFF)),
                    minimumSize: const Size(0, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    shape: RoundedRectangleBorder(
                      borderRadius:
                          BorderRadius.circular(DeskLinkRadii.control),
                    ),
                  ),
                  onPressed: () => _handleCancelConnecting(device),
                  child: const Text(
                    DeskLinkLabels.cancelConnect,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    if (status.isOnline) {
      return _OnlineHeroStageView(
        peerId: device.peerId,
        wallpaperB64: device.wallpaperB64,
        fallback: fallbackStage,
        onTap: () => _handleStartRemote(device),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        _HeroStageBackdrop(
          peerId: device.peerId,
          wallpaperB64: device.wallpaperB64,
          dimmed: true,
          fallback: const CustomPaint(
            painter: _ProceduralDesktopWallpaperPainter(dimmed: true),
          ),
        ),
        Container(color: const Color(0x99141518)),
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.desktop_access_disabled_rounded,
                size: 40,
                color: Color(0xFFD1D5DB),
              ),
              const SizedBox(height: 10),
              const Text(
                '设备当前离线',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
              if (status.presence == DeskLinkDevicePresence.hbbsOffline) ...[
                const SizedBox(height: 4),
                const Text(
                  '目标设备信令服务未就绪',
                  style: TextStyle(fontSize: 12.5, color: Color(0xFFD1D5DB)),
                ),
              ],
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  DeskLinkButton(
                    variant: DeskLinkButtonVariant.primary,
                    height: 34,
                    borderRadius: DeskLinkRadii.control,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    onPressed: _refreshing ? null : () => _handleRefresh(store),
                    label: DeskLinkLabels.refreshStatus,
                  ),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Color(0x88FFFFFF)),
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(DeskLinkRadii.control),
                      ),
                    ),
                    onPressed: () => _handleStartRemote(device),
                    child: const Text(
                      '仍尝试连接',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildQuickLaunchSection(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required DeskLinkDeviceInfo device,
    required List<_QuickLaunchItem> items,
  }) {
    final fillColor = DeskLinkTheme.subtleColor(context);
    final dashColor = DeskLinkTheme.hairlineColor(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          DeskLinkLabels.quickLaunchTitle,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: DeskLinkTheme.textSecondary(context),
          ),
        ),
        const SizedBox(height: 10),
        CustomPaint(
          painter: _DashedRoundedBorderPainter(
            color: dashColor,
            radius: 8,
            strokeWidth: 1.2,
          ),
          child: Container(
            constraints: const BoxConstraints(minHeight: 124),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: fillColor,
              borderRadius: BorderRadius.circular(8),
            ),
            child: items.isEmpty
                ? Center(
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _handleAddQuickLaunch(device),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: DeskLinkTheme.elevatedColor(context),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                Icons.add_rounded,
                                size: 24,
                                color: DeskLinkTheme.textMuted(context),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '添加',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: DeskLinkTheme.uuTextMutedFor(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      for (final item in items)
                        _buildQuickLaunchTile(
                          context,
                          store: store,
                          device: device,
                          item: item,
                        ),
                      Material(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => _handleAddQuickLaunch(device),
                          child: Container(
                            width: 112,
                            height: 82,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: dashColor, width: 1),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.add_rounded,
                                  size: 20,
                                  color: DeskLinkTheme.uuTextMutedFor(context),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '添加',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color:
                                        DeskLinkTheme.uuTextMutedFor(context),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildQuickLaunchTile(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required DeskLinkDeviceInfo device,
    required _QuickLaunchItem item,
  }) {
    final IconData icon;
    switch (item.kind) {
      case _QuickLaunchKind.desktop:
        icon = Icons.desktop_windows_outlined;
      case _QuickLaunchKind.viewOnly:
        icon = Icons.ondemand_video_outlined;
      case _QuickLaunchKind.fileTransfer:
        icon = Icons.folder_copy_outlined;
      case _QuickLaunchKind.terminal:
        icon = Icons.terminal_rounded;
      case _QuickLaunchKind.portForward:
        icon = Icons.cable_rounded;
    }

    return Material(
      color: DeskLinkTheme.uuCardWhiteFor(context),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _handleLaunchPeerTool(store, device, item.kind),
        child: Container(
          width: 112,
          height: 82,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: DeskLinkTheme.uuBorderFor(context),
              width: 1,
            ),
          ),
          child: Stack(
            children: [
              Positioned(
                top: 0,
                right: 0,
                child: InkWell(
                  onTap: () => _handleRemoveQuickLaunch(device, item.kind),
                  child: Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: DeskLinkTheme.uuTextMutedFor(context),
                  ),
                ),
              ),
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 22, color: DeskLinkTheme.uuPrimaryBlue),
                    const SizedBox(height: 6),
                    Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: DeskLinkTheme.uuTextPrimaryFor(context),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAllDevicesPane(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required DeskLinkOutgoingSessionTracker tracker,
    required HostControlStatusSnapshot hostSnapshot,
    required List<_DeviceListEntry> entries,
  }) {
    final hostIdReady =
        DeskLinkAccountStore.isReadyDeviceId(store.currentDeviceId) ||
            hostSnapshot.isDeviceIdReady;
    final canBind = !store.isCurrentDeviceBound &&
        _resolveCurrentBinding(store, hostSnapshot) == null &&
        hostIdReady;

    final header = Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                DeskLinkLabels.allDevicesTitle,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: DeskLinkTheme.uuTextPrimaryFor(context),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '共 ${entries.length} 台绑定设备',
                style: TextStyle(
                  fontSize: 13,
                  color: DeskLinkTheme.uuTextMutedFor(context),
                ),
              ),
            ],
          ),
        ),
        if (entries.isNotEmpty) ...[
          Text(
            '${entries.where((e) => e.status.isOnline).length} 台在线',
            style: DeskLinkTypeScale.caption(context,
                color: DeskLinkTheme.successAccent(context), tabular: true),
          ),
          const SizedBox(width: 12),
        ],
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            side: BorderSide(color: DeskLinkTheme.uuBorderFor(context)),
            foregroundColor: DeskLinkTheme.uuTextPrimaryFor(context),
            minimumSize: const Size(0, 34),
          ),
          onPressed: _refreshing ? null : () => _handleRefresh(store),
          icon: const Icon(Icons.refresh_rounded, size: 16),
          label: const Text('刷新', style: TextStyle(fontSize: 13)),
        ),
        if (canBind) ...[
          const SizedBox(width: 10),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: DeskLinkTheme.uuPrimaryBlue,
              foregroundColor: Colors.white,
              elevation: 0,
              minimumSize: const Size(0, 34),
            ),
            onPressed: _bindingHost
                ? null
                : () => _handleBindCurrentHost(store),
            icon: const Icon(Icons.add_to_queue_rounded, size: 16),
            label: const Text(
              DeskLinkLabels.bindCurrentDevice,
              style: TextStyle(fontSize: 13),
            ),
          ),
        ],
      ],
    );
    return LayoutBuilder(builder: (context, constraints) {
      final columns = constraints.maxWidth >= 610 ? 2 : 1;
      return ListView.builder(
        key: const PageStorageKey('desklink-all-devices'),
        padding: const EdgeInsets.fromLTRB(28, 22, 28, 28),
        itemCount: entries.isEmpty ? 2 : 1 + (entries.length / columns).ceil(),
        itemBuilder: (context, row) {
          if (row == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: header,
            );
          }
          if (entries.isEmpty) {
            return _buildEmptyDetailState(context, store: store, hostSnapshot: hostSnapshot);
          }
          final start = (row - 1) * columns;
          return Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Row(
              children: [
                for (var i = start; i < start + columns; i++) ...[
                  if (i != start) const SizedBox(width: 14),
                  Expanded(
                    child: i >= entries.length
                        ? const SizedBox.shrink()
                        : _buildAllDevicesCard(
                            context,
                            store: store,
                            entry: entries[i],
                            outgoingState: tracker.stateFor(entries[i].device.peerId),
                          ),
                  ),
                ],
              ],
            ),
          );
        },
      );
    });
  }

  Widget _buildAllDevicesCard(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required _DeviceListEntry entry,
    required DeskLinkOutgoingSessionState outgoingState,
  }) {
    final device = entry.device;
    final online = entry.status.isOnline;
    return Container(
      key: ValueKey('device-card-${device.peerId}'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: DeskLinkTheme.uuCardWhiteFor(context),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: DeskLinkTheme.uuBorderFor(context), width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _buildOsBadge(context, os: device.os, online: online),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      device.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: DeskLinkTheme.uuTextPrimaryFor(context),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      formatID(device.peerId),
                      style: DeskLinkTheme.monoStyle(
                        context,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: DeskLinkTheme.uuTextMutedFor(context),
                      ),
                    ),
                  ],
                ),
              ),
              _buildDeviceMoreMenu(context, store: store, device: device),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: online
                      ? DeskLinkTheme.uuOnlineGreen
                      : DeskLinkTheme.uuTextMutedFor(context),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                entry.isSelf
                    ? '本机 · ${online ? '在线' : '离线'}'
                    : (online ? '在线' : '离线'),
                style: TextStyle(
                  fontSize: 12,
                  color: DeskLinkTheme.uuTextMutedFor(context),
                ),
              ),
              const Spacer(),
              if (!entry.isSelf && online)
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: DeskLinkTheme.uuPrimaryBlue,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    minimumSize: const Size(0, 30),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  onPressed: outgoingState == DeskLinkOutgoingSessionState.connecting
                      ? null
                      : () => _activateRemoteDevice(device, outgoingState),
                  child: Text(
                    switch (outgoingState) {
                      DeskLinkOutgoingSessionState.connected => '切回窗口',
                      DeskLinkOutgoingSessionState.connecting => '正在连接',
                      DeskLinkOutgoingSessionState.idle => '进入桌面',
                    },
                    style: const TextStyle(fontSize: 12),
                  ),
                )
              else
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: DeskLinkTheme.uuBorderFor(context)),
                    foregroundColor: DeskLinkTheme.uuTextPrimaryFor(context),
                    minimumSize: const Size(0, 30),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  onPressed: () {
                    if (entry.isSelf) {
                      openSettings();
                    } else {
                      setState(() {
                        _activeNavSection = _DesktopNavSection.device;
                        _selectedPeerId =
                            DeskLinkAccountStore.normalizePeerId(device.peerId);
                      });
                    }
                  },
                  child: Text(
                    entry.isSelf ? '被控设置' : '查看详情',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRemoteAssistPane(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required HostControlStatusSnapshot hostSnapshot,
  }) {
    final isDark = DeskLinkTheme.isDark(context);
    final inputBg = DeskLinkTheme.subtleColor(context);
    final hostIdReady = hostSnapshot.isDeviceIdReady ||
        DeskLinkAccountStore.isReadyDeviceId(store.currentDeviceId);
    final rawHostId = hostSnapshot.isDeviceIdReady
        ? hostSnapshot.deviceId
        : store.currentDeviceId;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(32, 24, 32, 28),
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (store.manualOnly)
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const DeskLinkManualServerButton(),
                    OutlinedButton.icon(
                      onPressed: openSettings,
                      icon: const Icon(Icons.settings_outlined, size: 18),
                      label: const Text('设置'),
                    ),
                  ],
                )
              else
                Text(
                  DeskLinkLabels.remoteAssistTitle,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: DeskLinkTheme.uuTextPrimaryFor(context),
                  ),
                ),
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: DeskLinkTheme.uuCardWhiteFor(context),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: DeskLinkTheme.uuBorderFor(context),
                    width: 1,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '远控伙伴设备',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: DeskLinkTheme.uuTextPrimaryFor(context),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '通过其他设备的【设备ID】及【设备验证码】启动远程控制',
                      style: TextStyle(
                        fontSize: 13,
                        color: DeskLinkTheme.uuTextMutedFor(context),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      '伙伴的设备ID',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: DeskLinkTheme.uuTextPrimaryFor(context),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _assistIdController,
                      inputFormatters: [IDTextInputFormatter()],
                      style: DeskLinkTheme.tabularTextStyle(
                        context,
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: DeskLinkTheme.textPrimary(context),
                      ),
                      decoration: InputDecoration(
                        hintText: '请输入设备ID',
                        hintStyle: TextStyle(
                          fontSize: 14,
                          color: DeskLinkTheme.uuTextMutedFor(context),
                        ),
                        filled: true,
                        fillColor: inputBg,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none,
                        ),
                        suffixIcon: ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _assistIdController,
                          builder: (_, value, __) {
                            if (value.text.isEmpty) {
                              return const SizedBox.shrink();
                            }
                            return IconButton(
                              icon: Icon(
                                Icons.close_rounded,
                                size: 17,
                                color: DeskLinkTheme.uuTextMutedFor(context),
                              ),
                              onPressed: () {
                                _assistIdController.clear();
                                setState(() => _assistError = null);
                              },
                            );
                          },
                        ),
                      ),
                      onChanged: (_) {
                        if (_assistError != null) {
                          setState(() => _assistError = null);
                        }
                      },
                      onSubmitted: (v) => _handleConnectByAssistId(store, v),
                    ),
                    if (_assistError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _assistError!,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: DeskLinkTheme.dangerAccent(context),
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _assistIdController,
                      builder: (_, value, __) {
                        final hasId = DeskLinkAccountStore.normalizePeerId(
                                value.text)
                            .isNotEmpty;
                        return SizedBox(
                          height: 42,
                          child: ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: hasId
                                  ? DeskLinkTheme.actionBlue(context)
                                  : (isDark
                                      ? DeskLinkTheme.darkElevated
                                      : const Color(0xFFB8D2FB)),
                              foregroundColor: Colors.white,
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            onPressed: _assistConnecting
                                ? null
                                : () => _handleConnectByAssistId(
                                      store,
                                      value.text,
                                    ),
                            child: _assistConnecting
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Text(
                                    DeskLinkLabels.startRemote,
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: DeskLinkTheme.uuCardWhiteFor(context),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: DeskLinkTheme.uuBorderFor(context),
                    width: 1,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            DeskLinkLabels.hostDeviceIdLabel,
                            style: TextStyle(
                              fontSize: 13,
                              color: DeskLinkTheme.uuTextMutedFor(context),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            hostIdReady ? formatID(rawHostId) : '正在获取...',
                            style: DeskLinkTheme.monoStyle(
                              context,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: DeskLinkTheme.uuTextPrimaryFor(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(
                          color: DeskLinkTheme.uuBorderFor(context),
                        ),
                        foregroundColor: DeskLinkTheme.uuTextPrimaryFor(context),
                      ),
                      onPressed: hostIdReady
                          ? () {
                              Clipboard.setData(
                                ClipboardData(text: rawHostId),
                              );
                              if (!isTest) {
                                showToast('已复制本机设备 ID');
                              }
                            }
                          : null,
                      icon: const Icon(Icons.copy_rounded, size: 15),
                      label: const Text(DeskLinkLabels.copyDeviceId),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFavoritesPane(
    BuildContext context, {
    required DeskLinkAccountStore store,
  }) {
    final favIds = <String>{
      ...store.scopedFavoriteIds,
      ..._favIdsCache,
    }.toList()
      ..sort();

    final recentById = <String, Map<String, dynamic>>{};
    for (final p in _recentPeersCache) {
      final id = DeskLinkAccountStore.normalizePeerId(p['id']?.toString() ?? '');
      if (id.isNotEmpty) {
        recentById[id] = p;
      }
    }
    final devicesById = <String, DeskLinkDeviceInfo>{
      for (final d in store.devices)
        DeskLinkAccountStore.normalizePeerId(d.peerId): d,
    };

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 22, 28, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      DeskLinkLabels.favoriteDevicesTitle,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: DeskLinkTheme.uuTextPrimaryFor(context),
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(
                        color: DeskLinkTheme.uuBorderFor(context),
                      ),
                      foregroundColor: DeskLinkTheme.uuTextPrimaryFor(context),
                      minimumSize: const Size(0, 34),
                    ),
                    onPressed: _loadingFavorites
                        ? null
                        : () => _refreshFavoritesCache(),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('刷新', style: TextStyle(fontSize: 13)),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              if (favIds.isEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 36,
                  ),
                  decoration: BoxDecoration(
                    color: DeskLinkTheme.uuCardWhiteFor(context),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: DeskLinkTheme.uuBorderFor(context),
                      width: 1,
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const _FavoriteRibbonBlueIcon(size: 36),
                      const SizedBox(height: 12),
                      Text(
                        '暂无收藏设备',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                          color: DeskLinkTheme.uuTextPrimaryFor(context),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '连接伙伴设备并加入收藏后，将在这里集中展示，便于快速发起远控。',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          color: DeskLinkTheme.uuTextMutedFor(context),
                        ),
                      ),
                    ],
                  ),
                )
              else
                for (final id in favIds)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Builder(
                      builder: (ctx) {
                        final device = devicesById[id];
                        final recent = recentById[id];
                        final alias = (device?.displayName ??
                                store.scopedAliases[id] ??
                                recent?['alias']?.toString().trim() ??
                                recent?['hostname']?.toString().trim() ??
                                '')
                            .trim();
                        final label =
                            alias.isNotEmpty ? alias : formatID(id);
                        final os = device?.os ??
                            recent?['platform']?.toString() ??
                            'windows';
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 14,
                          ),
                          decoration: BoxDecoration(
                            color: DeskLinkTheme.uuCardWhiteFor(ctx),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: DeskLinkTheme.uuBorderFor(ctx),
                              width: 1,
                            ),
                          ),
                          child: Row(
                            children: [
                              _buildOsBadge(
                                ctx,
                                os: os,
                                online: device?.online ?? true,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 14.5,
                                        fontWeight: FontWeight.w600,
                                        color: DeskLinkTheme.uuTextPrimaryFor(
                                          ctx,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      formatID(id),
                                      style: DeskLinkTheme.monoStyle(
                                        ctx,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                        color: DeskLinkTheme.uuTextMutedFor(ctx),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: '取消收藏',
                                icon: const Icon(
                                  Icons.bookmark_remove_outlined,
                                  size: 18,
                                ),
                                color: DeskLinkTheme.uuTextMutedFor(ctx),
                                onPressed: () =>
                                    _handleRemoveFavorite(store, id),
                              ),
                              const SizedBox(width: 4),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: DeskLinkTheme.uuPrimaryBlue,
                                  foregroundColor: Colors.white,
                                  elevation: 0,
                                  minimumSize: const Size(0, 32),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                ),
                                onPressed: () =>
                                    _handleConnectByAssistId(store, id),
                                child: const Text(
                                  DeskLinkLabels.startRemote,
                                  style: TextStyle(fontSize: 12.5),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
          ],
        ),
    );
  }
}

class _QuickLaunchPickerDialog extends StatelessWidget {
  final Set<_QuickLaunchKind> existingKinds;

  const _QuickLaunchPickerDialog({required this.existingKinds});

  @override
  Widget build(BuildContext context) {
    final accent = DeskLinkTheme.actionBlue(context);
    return DeskLinkDialog(
      title: '添加快速启动',
      icon: Icons.bolt_rounded,
      iconColor: accent,
      maxWidth: 360,
      onCancel: () => Navigator.of(context).pop(),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final kind in _QuickLaunchKind.values)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(DeskLinkRadii.control),
                  side: BorderSide(color: DeskLinkTheme.hairlineColor(context)),
                ),
                leading: Icon(
                  kind == _QuickLaunchKind.desktop
                      ? Icons.desktop_windows_outlined
                      : (kind == _QuickLaunchKind.viewOnly
                          ? Icons.ondemand_video_outlined
                          : (kind == _QuickLaunchKind.fileTransfer
                              ? Icons.folder_copy_outlined
                              : (kind == _QuickLaunchKind.terminal
                                  ? Icons.terminal_rounded
                                  : Icons.cable_rounded))),
                  color: accent,
                ),
                title: Text(
                  _QuickLaunchItem.defaultLabelFor(kind),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: DeskLinkTheme.textPrimary(context),
                  ),
                ),
                trailing: existingKinds.contains(kind)
                    ? Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: DeskLinkTheme.successAccent(context),
                      )
                    : const Icon(Icons.add_rounded, size: 18),
                onTap: () => Navigator.of(context).pop(kind),
              ),
            ),
        ],
      ),
      actions: [
        DeskLinkButton(
          variant: DeskLinkButtonVariant.secondary,
          height: 34,
          borderRadius: DeskLinkRadii.control,
          onPressed: () => Navigator.of(context).pop(),
          label: '取消',
        ),
      ],
    );
  }
}

class _WindowsGridLogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = Colors.white;
    const gap = 1.4;
    final cellW = (size.width - gap) / 2;
    final cellH = (size.height - gap) / 2;
    for (int row = 0; row < 2; row++) {
      for (int col = 0; col < 2; col++) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              col * (cellW + gap),
              row * (cellH + gap),
              cellW,
              cellH,
            ),
            const Radius.circular(0.8),
          ),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _FourDotsBlueIcon extends StatelessWidget {
  final double size;

  const _FourDotsBlueIcon({this.size = 16});

  @override
  Widget build(BuildContext context) {
    final dotSize = size * 0.36;
    final spacing = size * 0.16;
    return SizedBox(
      width: size,
      height: size,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _dot(dotSize, DeskLinkTheme.uuPrimaryBlue),
              SizedBox(width: spacing),
              _dot(dotSize, const Color(0xFF60A5FA)),
            ],
          ),
          SizedBox(height: spacing),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _dot(dotSize, const Color(0xFF60A5FA)),
              SizedBox(width: spacing),
              _dot(dotSize, DeskLinkTheme.uuPrimaryBlue),
            ],
          ),
        ],
      ),
    );
  }

  Widget _dot(double d, Color color) {
    return Container(
      width: d,
      height: d,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

class _AssistScreensBlueIcon extends StatelessWidget {
  final double size;

  const _AssistScreensBlueIcon({this.size = 17});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        children: [
          Positioned(
            top: 1,
            left: 1,
            child: Container(
              width: size * 0.56,
              height: size * 0.48,
              decoration: BoxDecoration(
                color: const Color(0xFF60A5FA),
                borderRadius: BorderRadius.circular(2.5),
              ),
            ),
          ),
          Positioned(
            bottom: 1,
            right: 1,
            child: Container(
              width: size * 0.62,
              height: size * 0.54,
              decoration: BoxDecoration(
                color: DeskLinkTheme.uuPrimaryBlue,
                borderRadius: BorderRadius.circular(2.5),
                border: Border.all(
                  color: DeskLinkTheme.uuShellBgFor(context),
                  width: 1.2,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FavoriteRibbonBlueIcon extends StatelessWidget {
  final double size;

  const _FavoriteRibbonBlueIcon({this.size = 16});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(
            Icons.bookmark_rounded,
            size: size,
            color: DeskLinkTheme.uuPrimaryBlue,
          ),
          Positioned(
            top: size * 0.22,
            child: Icon(
              Icons.star_rounded,
              size: size * 0.45,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class _MonitorWifiIconPainter extends CustomPainter {
  final Color color;

  const _MonitorWifiIconPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final w = size.width;
    final h = size.height;
    final center = Offset(w * 0.5, h * 0.28);
    canvas.drawArc(
      Rect.fromCenter(center: center, width: w * 0.28, height: w * 0.28),
      -math.pi * 0.78,
      math.pi * 0.56,
      false,
      stroke,
    );
    canvas.drawArc(
      Rect.fromCenter(center: center, width: w * 0.48, height: w * 0.48),
      -math.pi * 0.78,
      math.pi * 0.56,
      false,
      stroke,
    );

    final screenRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.14, h * 0.34, w * 0.72, h * 0.44),
      const Radius.circular(6),
    );
    canvas.drawRRect(screenRect, stroke);

    canvas.drawLine(
      Offset(w * 0.34, h * 0.86),
      Offset(w * 0.66, h * 0.86),
      stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _MonitorWifiIconPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _ProceduralDesktopWallpaperPainter extends CustomPainter {
  final bool dimmed;

  const _ProceduralDesktopWallpaperPainter({this.dimmed = false});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final basePaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: dimmed
            ? const [
                Color(0xFF1F2126),
                Color(0xFF181A1E),
                Color(0xFF141518),
              ]
            : const [
                Color(0xFF252830),
                Color(0xFF1C1E22),
                Color(0xFF141518),
              ],
      ).createShader(rect);
    canvas.drawRect(rect, basePaint);

    // Subtle crisp geometric horizon layers on neutral matte graphite.
    final upperPlane = Path()
      ..moveTo(0, size.height * 0.64)
      ..cubicTo(
        size.width * 0.30,
        size.height * 0.48,
        size.width * 0.62,
        size.height * 0.78,
        size.width,
        size.height * 0.44,
      )
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    canvas.drawPath(
      upperPlane,
      Paint()
        ..color = (dimmed
                ? const Color(0xFF2E323A)
                : const Color(0xFF2563EB))
            .withOpacity(dimmed ? 0.22 : 0.16),
    );

    final wavePath = Path()
      ..moveTo(0, size.height * 0.74)
      ..cubicTo(
        size.width * 0.28,
        size.height * 0.50,
        size.width * 0.56,
        size.height * 0.88,
        size.width,
        size.height * 0.56,
      )
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    canvas.drawPath(
      wavePath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dimmed
              ? [
                  const Color(0xFF2E323A).withOpacity(0.28),
                  const Color(0xFF141518).withOpacity(0.75),
                ]
              : [
                  const Color(0xFF3B82F6).withOpacity(0.22),
                  const Color(0xFF141518).withOpacity(0.78),
                ],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(
    covariant _ProceduralDesktopWallpaperPainter oldDelegate,
  ) =>
      oldDelegate.dimmed != dimmed;
}

class _DashedRoundedBorderPainter extends CustomPainter {
  final Color color;
  final double radius;
  final double strokeWidth;

  const _DashedRoundedBorderPainter({
    required this.color,
    this.radius = 8,
    this.strokeWidth = 1.2,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;

    const dashWidth = 5.0;
    const dashSpace = 4.0;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = math.min(distance + dashWidth, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance = next + dashSpace;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRoundedBorderPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.radius != radius ||
      oldDelegate.strokeWidth != strokeWidth;
}

extension _IncomingControlFullView on DeskLinkDesktopHomeState {
  Widget _buildIncomingCollapsedBanner(
    BuildContext context,
    HostControlStatusSnapshot hostSnapshot,
  ) {
    final accent = DeskLinkTheme.actionBlue(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 14, 28, 0),
      child: Material(
        color: DeskLinkTheme.uuBannerBlueBgFor(context),
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _setIncomingFullViewCollapsed(false),
          child: Container(
            height: 40,
            padding: const EdgeInsets.fromLTRB(14, 0, 10, 0),
            child: Row(
              children: [
                Icon(
                  Icons.connected_tv_rounded,
                  size: 16,
                  color: accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '本机被控中 · 点击展开详情（${hostSnapshot.activeSessionCount} 台设备）',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DeskLinkTheme.tabularTextStyle(
                      context,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: accent,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  height: 26,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: DeskLinkTheme.cardColor(context),
                      foregroundColor: DeskLinkTheme.textPrimary(context),
                      side: BorderSide(
                        color: DeskLinkTheme.hairlineColor(context),
                        width: 1,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(4),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      minimumSize: const Size(0, 26),
                    ),
                    onPressed:
                        _disconnectingIncoming ? null : _handleDisconnectIncoming,
                    child: const Text(
                      DeskLinkLabels.disconnectAllControl,
                      style: TextStyle(fontSize: 11.5),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIncomingFullWindowView(
    BuildContext context, {
    required DeskLinkAccountStore store,
    required HostControlStatusSnapshot hostSnapshot,
    required String? syncErr,
  }) {
    final devicesByPeer = <String, DeskLinkDeviceInfo>{
      for (final d in store.windowsDevices)
        DeskLinkAccountStore.normalizePeerId(d.peerId): d,
    };

    final ownAccountEntries = <({Client client, DeskLinkDeviceInfo device})>[];
    final assistClients = <Client>[];
    for (final client in hostSnapshot.activeClients) {
      final normId = DeskLinkAccountStore.normalizePeerId(client.peerId);
      final matched = normId.isEmpty ? null : devicesByPeer[normId];
      if (matched != null) {
        ownAccountEntries.add((client: client, device: matched));
      } else {
        assistClients.add(client);
      }
    }
    final showFallbackOwnCard =
        hostSnapshot.activeClients.isEmpty && hostSnapshot.videoConnCount > 0;

    return ColoredBox(
      color: DeskLinkTheme.uuShellBgFor(context),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
        child: Container(
          decoration: BoxDecoration(
            color: DeskLinkTheme.uuSurfaceWhiteFor(context),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: DeskLinkTheme.uuBorderFor(context),
              width: 1,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(7),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 162,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          Color(0xFF267BFF),
                          Color(0xFF3B8DFF),
                        ],
                      ),
                    ),
                    child: Stack(
                      children: [
                        Positioned(
                          right: 118,
                          bottom: 0,
                          child: IgnorePointer(
                            child: CustomPaint(
                              size: const Size(146, 126),
                              painter: _MonitorWifiWatermarkPainter(
                                color: Colors.white.withOpacity(0.13),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          right: 16,
                          top: 14,
                          child: Tooltip(
                            message: '收起全窗视图',
                            child: Material(
                              color: Colors.transparent,
                              borderRadius: BorderRadius.circular(6),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(6),
                                hoverColor: Colors.white.withOpacity(0.14),
                                onTap: () => _setIncomingFullViewCollapsed(true),
                                child: const SizedBox(
                                  width: 28,
                                  height: 28,
                                  child: Center(
                                    child: Icon(
                                      Icons.close_fullscreen_rounded,
                                      size: 18,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: 44,
                          top: 44,
                          right: 210,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.baseline,
                                textBaseline: TextBaseline.alphabetic,
                                children: [
                                  const Text(
                                    '本机被控中',
                                    style: TextStyle(
                                      fontSize: 26,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                      height: 1.15,
                                    ),
                                  ),
                                  const SizedBox(width: 16),
                                  ValueListenableBuilder<int>(
                                    valueListenable: _incomingTick,
                                    builder: (_, __, ___) => Text(
                                      _formatIncomingHms(_incomingStartedAt),
                                      style: const TextStyle(
                                        fontSize: 25,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                        height: 1.15,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Text(
                                '当前有 ${hostSnapshot.activeSessionCount} 台设备正在控制此电脑',
                                style: DeskLinkTheme.tabularTextStyle(
                                  context,
                                  fontSize: 14.5,
                                  color: Colors.white.withOpacity(0.92),
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Positioned(
                          right: 54,
                          top: 84,
                          child: SizedBox(
                            height: 30,
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.white,
                                foregroundColor: const Color(0xFF1F2937),
                                elevation: 0,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                ),
                                minimumSize: const Size(0, 30),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(4),
                                ),
                              ),
                              onPressed: _disconnectingIncoming
                                  ? null
                                  : _handleDisconnectIncoming,
                              child: _disconnectingIncoming
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Color(0xFF1F2937),
                                      ),
                                    )
                                  : const Text(
                                      DeskLinkLabels.disconnectAllControl,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (syncErr != null) _buildConfigErrorBanner(context, store),
                if (_actionError != null)
                  _buildInlineActionError(context, _actionError!),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(44, 26, 44, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (ownAccountEntries.isNotEmpty || showFallbackOwnCard) ...[
                          Text(
                            '本账号设备',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: DeskLinkTheme.uuTextPrimaryFor(context),
                            ),
                          ),
                          const SizedBox(height: 12),
                          for (final item in ownAccountEntries)
                            _buildIncomingClientCard(
                              context,
                              name: item.device.displayName,
                              os: item.device.os,
                              isFileTransfer: item.client.isFileTransfer,
                              startedAt:
                                  _incomingClientStartedAt[item.client.id] ??
                                      _incomingStartedAt,
                              busy: _disconnectingClientIds
                                  .contains(item.client.id),
                              onDisconnect: () =>
                                  _handleDisconnectSingleIncomingClient(
                                item.client,
                              ),
                            ),
                          if (showFallbackOwnCard)
                            _buildIncomingClientCard(
                              context,
                              name: '远程控制会话',
                              os: 'windows',
                              isFileTransfer: false,
                              startedAt: _incomingStartedAt,
                              busy: _disconnectingIncoming,
                              onDisconnect: _handleDisconnectIncoming,
                            ),
                        ],
                        if (assistClients.isNotEmpty) ...[
                          if (ownAccountEntries.isNotEmpty ||
                              showFallbackOwnCard)
                            const SizedBox(height: 14),
                          Text(
                            '远程协助设备',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: DeskLinkTheme.uuTextPrimaryFor(context),
                            ),
                          ),
                          const SizedBox(height: 12),
                          for (final client in assistClients)
                            _buildIncomingClientCard(
                              context,
                              name: client.name.trim().isNotEmpty
                                  ? client.name.trim()
                                  : (client.peerId.trim().isNotEmpty
                                      ? formatID(client.peerId)
                                      : '远程设备 #${client.id}'),
                              os: 'windows',
                              isFileTransfer: client.isFileTransfer,
                              startedAt: _incomingClientStartedAt[client.id] ??
                                  _incomingStartedAt,
                              busy: _disconnectingClientIds.contains(client.id),
                              onDisconnect: () =>
                                  _handleDisconnectSingleIncomingClient(client),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIncomingClientCard(
    BuildContext context, {
    required String name,
    required String os,
    required bool isFileTransfer,
    required DateTime? startedAt,
    required bool busy,
    required VoidCallback onDisconnect,
  }) {
    final borderColor = DeskLinkTheme.hairlineColor(context);
    final tagBorder = DeskLinkTheme.hairlineColor(context);

    return Container(
      height: 76,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: DeskLinkTheme.cardColor(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.control),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Row(
        children: [
          _buildOsBadge(
            context,
            os: os,
            online: true,
            size: 40,
            borderRadius: 8,
            overrideBg: DeskLinkTheme.actionBlue(context),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: DeskLinkTheme.textPrimary(context),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(3),
                        border: Border.all(color: tagBorder, width: 1),
                      ),
                      child: Text(
                        isFileTransfer ? '文件传输' : '远程控制',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: DeskLinkTheme.textMuted(context),
                          height: 1.15,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ValueListenableBuilder<int>(
                      valueListenable: _incomingTick,
                      builder: (_, __, ___) => Text(
                        '连接时长 ${_formatIncomingHms(startedAt)}',
                        style: DeskLinkTheme.tabularTextStyle(
                          context,
                          fontSize: 12,
                          color: DeskLinkTheme.textMuted(context),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            height: 28,
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                backgroundColor: DeskLinkTheme.cardColor(context),
                foregroundColor: DeskLinkTheme.textPrimary(context),
                side: BorderSide(color: tagBorder, width: 1),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(4),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: busy ? null : onDisconnect,
              child: busy
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 1.8),
                    )
                  : const Text(
                      '断开远控',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MonitorWifiWatermarkPainter extends CustomPainter {
  final Color color;

  const _MonitorWifiWatermarkPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final sw = math.min(w, h) * 0.105;

    final left = w * 0.04;
    final top = h * 0.02;
    final right = w * 0.96;
    final monitorBottom = h - sw * 1.35;

    final l = left + sw / 2;
    final t = top + sw / 2;
    final r = right - sw / 2;
    final b = monitorBottom - sw / 2;
    final cornerR = sw * 1.15;

    // Top-left Wi-Fi quarter sector + two concentric arcs flush with outer edges.
    final origin = Offset(left, top);
    final fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final arcPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = sw
      ..strokeCap = StrokeCap.butt;

    final r1 = sw * 1.25;
    final waveGap = sw * 0.95;
    final r2 = r1 + waveGap + sw / 2;
    final r3 = r2 + sw + waveGap;

    canvas.drawArc(
      Rect.fromCircle(center: origin, radius: r1),
      0,
      math.pi / 2,
      true,
      fillPaint,
    );
    canvas.drawArc(
      Rect.fromCircle(center: origin, radius: r2),
      0,
      math.pi / 2,
      false,
      arcPaint,
    );
    canvas.drawArc(
      Rect.fromCircle(center: origin, radius: r3),
      0,
      math.pi / 2,
      false,
      arcPaint,
    );

    final arcOuter = r3 + sw / 2;
    final frameGap = sw * 0.85;
    final topStart = left + arcOuter + frameGap;
    final leftEnd = top + arcOuter + frameGap;

    final framePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = sw
      ..strokeCap = StrokeCap.butt
      ..strokeJoin = StrokeJoin.round;

    final frame = Path()
      ..moveTo(topStart, t)
      ..lineTo(r - cornerR, t)
      ..arcToPoint(
        Offset(r, t + cornerR),
        radius: Radius.circular(cornerR),
        clockwise: true,
      )
      ..lineTo(r, b - cornerR)
      ..arcToPoint(
        Offset(r - cornerR, b),
        radius: Radius.circular(cornerR),
        clockwise: true,
      )
      ..lineTo(l + cornerR, b)
      ..arcToPoint(
        Offset(l, b - cornerR),
        radius: Radius.circular(cornerR),
        clockwise: true,
      )
      ..lineTo(l, leftEnd);
    canvas.drawPath(frame, framePaint);

    final standSw = sw * 0.72;
    final standY = h - standSw / 2;
    final standPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = standSw
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(left + sw * 0.45, standY),
      Offset(right - sw * 0.45, standY),
      standPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _MonitorWifiWatermarkPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _DesktopRenameDeviceDialog extends StatefulWidget {
  final String deviceName;
  final String initialAlias;

  const _DesktopRenameDeviceDialog({
    required this.deviceName,
    required this.initialAlias,
  });

  @override
  State<_DesktopRenameDeviceDialog> createState() =>
      _DesktopRenameDeviceDialogState();
}

class _DesktopRenameDeviceDialogState
    extends State<_DesktopRenameDeviceDialog> {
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
    final accent = DeskLinkTheme.actionBlue(context);
    void submit() => Navigator.of(context).pop(_controller.text.trim());

    return DeskLinkDialog(
      title: '重命名设备',
      icon: Icons.drive_file_rename_outline_rounded,
      iconColor: accent,
      onCancel: () => Navigator.of(context).pop(),
      onSubmit: submit,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '当前设备：${widget.deviceName}',
            style: TextStyle(
              fontSize: 12.5,
              color: DeskLinkTheme.textMuted(context),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _controller,
            autofocus: true,
            cursorColor: accent,
            style: TextStyle(
              fontSize: 13.5,
              color: DeskLinkTheme.textPrimary(context),
            ),
            decoration: DeskLinkInputDecoration.of(
              context,
              labelText: '设备名称备注',
              hintText: DeskLinkLabels.aliasInputHint,
              isDense: true,
            ),
            onSubmitted: (_) => submit(),
          ),
        ],
      ),
      actions: [
        DeskLinkButton(
          variant: DeskLinkButtonVariant.secondary,
          height: 34,
          borderRadius: DeskLinkRadii.control,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          onPressed: () => Navigator.of(context).pop(),
          label: '取消',
        ),
        DeskLinkButton(
          variant: DeskLinkButtonVariant.primary,
          height: 34,
          borderRadius: DeskLinkRadii.control,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          onPressed: submit,
          label: '保存',
        ),
      ],
    );
  }
}

class _HeroActionStripButton extends StatefulWidget {
  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback onTap;

  const _HeroActionStripButton({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  @override
  State<_HeroActionStripButton> createState() => _HeroActionStripButtonState();
}

class _HeroActionStripButtonState extends State<_HeroActionStripButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final accent = DeskLinkTheme.actionBlue(context);
    final bg = _hovered ? DeskLinkTheme.subtleColor(context) : Colors.transparent;
    final iconColor = _hovered ? accent : DeskLinkTheme.textSecondary(context);
    final textColor =
        _hovered ? DeskLinkTheme.textPrimary(context) : DeskLinkTheme.textSecondary(context);

    return Tooltip(
      message: widget.tooltip,
      child: DeskLinkPressScale(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            hoverColor: Colors.transparent,
            onHover: (hovered) {
              if (_hovered != hovered) {
                setState(() => _hovered = hovered);
              }
            },
            child: AnimatedContainer(
              duration: DeskLinkMotion.effectiveDuration(
                context,
                DeskLinkMotion.fast,
              ),
              curve: DeskLinkMotion.easeOut,
              height: 54,
              color: bg,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(widget.icon, size: 16.5, color: iconColor),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: _hovered ? FontWeight.w500 : FontWeight.w400,
                        color: textColor,
                      ),
                    ),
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

class _HeroStageBackdrop extends StatelessWidget {
  final String peerId;
  final String wallpaperB64;
  final bool dimmed;
  final bool hovered;
  final Widget fallback;

  const _HeroStageBackdrop({
    required this.peerId,
    required this.wallpaperB64,
    required this.dimmed,
    this.hovered = false,
    required this.fallback,
  });

  @override
  Widget build(BuildContext context) {
    final hasWallpaper = decodeDeskLinkWallpaper(wallpaperB64) != null;
    final switchDuration = DeskLinkMotion.effectiveDuration(
      context,
      DeskLinkMotion.crossFade,
    );
    final zoomDuration = DeskLinkMotion.effectiveDuration(
      context,
      DeskLinkMotion.standard,
    );
    final fadeInDuration = DeskLinkMotion.effectiveDuration(
      context,
      DeskLinkMotion.dialogEnter,
    );

    final backdropChild = Stack(
      fit: StackFit.expand,
      children: [
        fallback,
        TweenAnimationBuilder<double>(
          key: ValueKey<String>(
            'hero-wp-${peerId}_${wallpaperB64.hashCode}_$dimmed',
          ),
          tween: Tween<double>(
            begin: hasWallpaper ? 0.0 : 1.0,
            end: 1.0,
          ),
          duration: fadeInDuration,
          curve: DeskLinkMotion.easeOut,
          builder: (context, opacity, child) => Opacity(
            opacity: opacity,
            child: child,
          ),
          child: DeskLinkWallpaperBackdrop(
            wallpaperB64: wallpaperB64,
            dimmed: dimmed,
            fallback: fallback,
          ),
        ),
      ],
    );

    return AnimatedSwitcher(
      duration: switchDuration,
      switchInCurve: DeskLinkMotion.easeOut,
      switchOutCurve: DeskLinkMotion.easeIn,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        fit: StackFit.expand,
        children: [
          ...previousChildren,
          if (currentChild != null) currentChild,
        ],
      ),
      child: KeyedSubtree(
        key: ValueKey<String>(
          'hero-stage-${peerId}_${wallpaperB64.hashCode}_$dimmed',
        ),
        child: AnimatedScale(
          scale: hovered ? 1.02 : 1.0,
          duration: zoomDuration,
          curve: DeskLinkMotion.easeOut,
          child: backdropChild,
        ),
      ),
    );
  }
}

class _OnlineHeroStageView extends StatefulWidget {
  final String peerId;
  final String wallpaperB64;
  final Widget fallback;
  final VoidCallback onTap;

  const _OnlineHeroStageView({
    required this.peerId,
    required this.wallpaperB64,
    required this.fallback,
    required this.onTap,
  });

  @override
  State<_OnlineHeroStageView> createState() => _OnlineHeroStageViewState();
}

class _OnlineHeroStageViewState extends State<_OnlineHeroStageView> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _HeroStageBackdrop(
              peerId: widget.peerId,
              wallpaperB64: widget.wallpaperB64,
              dimmed: false,
              hovered: _hovered,
              fallback: widget.fallback,
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 112,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.0, 0.45, 1.0],
                    colors: [
                      Colors.transparent,
                      Colors.black.withOpacity(0.28),
                      Colors.black.withOpacity(0.72),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 20,
              child: Center(
                child: AnimatedContainer(
                  duration: DeskLinkMotion.effectiveDuration(
                    context,
                    DeskLinkMotion.fast,
                  ),
                  curve: DeskLinkMotion.easeOut,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: _hovered
                        ? const Color(0xff174dc9)
                        : const Color(0xff205ee8),
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x35061536),
                        blurRadius: 14,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        DeskLinkLabels.enterDesktop,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w500,
                          color: Colors.white,
                          letterSpacing: 0.2,
                        ),
                      ),
                      SizedBox(width: 8),
                      Icon(
                        Icons.arrow_forward_rounded,
                        size: 18,
                        color: Colors.white,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickDeviceSearchDialog extends StatefulWidget {
  final List<_DeviceListEntry> entries;
  final DeskLinkAccountStore store;
  final DeskLinkOutgoingSessionTracker tracker;
  final String? initialSelectedPeerId;
  final ({String label, String tooltip})? Function(_DeviceListEntry entry)
      transportBadgeFor;

  const _QuickDeviceSearchDialog({
    required this.entries,
    required this.store,
    required this.tracker,
    required this.initialSelectedPeerId,
    required this.transportBadgeFor,
  });

  @override
  State<_QuickDeviceSearchDialog> createState() =>
      _QuickDeviceSearchDialogState();
}

class _QuickDeviceSearchDialogState extends State<_QuickDeviceSearchDialog> {
  final TextEditingController _queryController = TextEditingController();
  late final FocusNode _searchFocusNode;
  int _highlightedIndex = 0;

  @override
  void initState() {
    super.initState();
    _searchFocusNode = FocusNode(
      debugLabel: 'desklinkQuickSearchInput',
      onKeyEvent: _handleSearchKeyEvent,
    );
    if (widget.initialSelectedPeerId != null) {
      final idx = widget.entries.indexWhere(
        (e) =>
            DeskLinkAccountStore.normalizePeerId(e.device.peerId) ==
            widget.initialSelectedPeerId,
      );
      if (idx >= 0) {
        _highlightedIndex = idx;
      }
    }
  }

  @override
  void dispose() {
    _queryController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  List<_DeviceListEntry> get _filteredEntries {
    final q = _queryController.text.trim().toLowerCase();
    if (q.isEmpty) return widget.entries;
    final cleanQ = DeskLinkAccountStore.normalizePeerId(q);
    return widget.entries.where((entry) {
      final d = entry.device;
      final normId = DeskLinkAccountStore.normalizePeerId(d.peerId);
      return d.displayName.toLowerCase().contains(q) ||
          d.hostname.toLowerCase().contains(q) ||
          d.alias.toLowerCase().contains(q) ||
          d.os.toLowerCase().contains(q) ||
          d.peerId.toLowerCase().contains(q) ||
          (cleanQ.isNotEmpty && normId.contains(cleanQ));
    }).toList(growable: false);
  }

  void _moveHighlight(int delta) {
    final items = _filteredEntries;
    if (items.isEmpty) return;
    setState(() {
      _highlightedIndex = (_highlightedIndex + delta).clamp(0, items.length - 1);
    });
  }

  void _submitHighlighted() {
    final items = _filteredEntries;
    if (items.isEmpty) return;
    final idx = _highlightedIndex.clamp(0, items.length - 1);
    Navigator.of(context).pop(items[idx]);
  }

  KeyEventResult _handleSearchKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _moveHighlight(1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _moveHighlight(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      _submitHighlighted();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final items = _filteredEntries;
    final clampedIndex =
        items.isEmpty ? -1 : _highlightedIndex.clamp(0, items.length - 1);
    final accent = DeskLinkTheme.actionBlue(context);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _moveHighlight(-1),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _moveHighlight(1),
        const SingleActivator(LogicalKeyboardKey.enter): _submitHighlighted,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _submitHighlighted,
      },
      child: DeskLinkDialog(
        key: DeskLinkDesktopHome.quickSearchKey,
        title: '快速搜索设备',
        icon: Icons.search_rounded,
        iconColor: accent,
        maxWidth: 460,
        onCancel: () => Navigator.of(context).pop(),
        onSubmit: _submitHighlighted,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: DeskLinkDesktopHome.quickSearchInputKey,
              controller: _queryController,
              focusNode: _searchFocusNode,
              autofocus: true,
              cursorColor: accent,
              style: DeskLinkTheme.tabularTextStyle(
                context,
                fontSize: 13.5,
                color: DeskLinkTheme.textPrimary(context),
              ),
              decoration: DeskLinkInputDecoration.of(
                context,
                hintText: '输入设备名称、系统或 ID...',
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: 18,
                  color: DeskLinkTheme.textMuted(context),
                ),
                suffixIcon: _queryController.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除',
                        icon: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: DeskLinkTheme.textMuted(context),
                        ),
                        onPressed: () {
                          _queryController.clear();
                          setState(() => _highlightedIndex = 0);
                        },
                      ),
              ),
              onChanged: (_) => setState(() => _highlightedIndex = 0),
              onSubmitted: (_) => _submitHighlighted(),
            ),
            const SizedBox(height: DeskLinkSpacing.sm + 2),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: items.isEmpty
                  ? const DeskLinkEmptyState(
                      icon: Icons.devices_other_rounded,
                      title: '未找到匹配设备',
                      description: '尝试更换设备名称、系统或设备 ID',
                      padding: EdgeInsets.symmetric(
                        horizontal: DeskLinkSpacing.lg,
                        vertical: DeskLinkSpacing.xl,
                      ),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      itemCount: items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 4),
                      itemBuilder: (context, index) {
                        final entry = items[index];
                        final selected = index == clampedIndex;
                        final device = entry.device;
                        final isOnline = entry.status.isOnline;
                        final sessionState =
                            widget.tracker.stateFor(device.peerId);
                        final transport = widget.transportBadgeFor(entry);
                        final stateLabel =
                            sessionState == DeskLinkOutgoingSessionState.connected
                                ? '已连接'
                                : (isOnline
                                    ? DeskLinkLabels.online
                                    : DeskLinkLabels.offline);

                        return Material(
                          color: selected
                              ? DeskLinkTheme.selectedColor(context)
                              : DeskLinkTheme.subtleColor(context),
                          borderRadius:
                              BorderRadius.circular(DeskLinkRadii.control),
                          child: InkWell(
                            borderRadius:
                                BorderRadius.circular(DeskLinkRadii.control),
                            onTap: () => Navigator.of(context).pop(entry),
                            onHover: (hovered) {
                              if (hovered && _highlightedIndex != index) {
                                setState(() => _highlightedIndex = index);
                              }
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: DeskLinkSpacing.md,
                                vertical: DeskLinkSpacing.sm,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(
                                  DeskLinkRadii.control,
                                ),
                                border: Border.all(
                                  color: selected
                                      ? accent.withOpacity(0.55)
                                      : DeskLinkTheme.hairlineColor(context),
                                ),
                              ),
                              child: Row(
                                children: [
                                  DeskLinkTheme.statusDot(
                                    online: isOnline,
                                    size: 7,
                                  ),
                                  const SizedBox(width: DeskLinkSpacing.sm),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          device.displayName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                            color:
                                                DeskLinkTheme.textPrimary(context),
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          formatID(device.peerId),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: DeskLinkTheme.tabularTextStyle(
                                            context,
                                            fontSize: 11.5,
                                            color:
                                                DeskLinkTheme.textMuted(context),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (transport != null) ...[
                                    const SizedBox(width: DeskLinkSpacing.xs),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: DeskLinkTheme.successAccent(
                                          context,
                                        ).withOpacity(0.14),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        transport.label,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          color:
                                              DeskLinkTheme.successAccent(context),
                                        ),
                                      ),
                                    ),
                                  ],
                                  const SizedBox(width: DeskLinkSpacing.sm),
                                  Text(
                                    stateLabel,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                      color:
                                          sessionState ==
                                                  DeskLinkOutgoingSessionState
                                                      .connected
                                              ? accent
                                              : (isOnline
                                                  ? DeskLinkTheme.successAccent(
                                                      context,
                                                    )
                                                  : DeskLinkTheme.textMuted(
                                                      context,
                                                    )),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
            const SizedBox(height: DeskLinkSpacing.sm),
            Text(
              '↑↓ 选择设备 · Enter 连接或切回 · Esc 关闭',
              style: DeskLinkTheme.tabularTextStyle(
                context,
                fontSize: 11.5,
                color: DeskLinkTheme.textMuted(context),
              ),
            ),
          ],
        ),
        actions: [
          DeskLinkButton(
            variant: DeskLinkButtonVariant.secondary,
            height: 34,
            borderRadius: DeskLinkRadii.control,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            onPressed: () => Navigator.of(context).pop(),
            label: '取消',
          ),
          DeskLinkButton(
            variant: DeskLinkButtonVariant.primary,
            height: 34,
            borderRadius: DeskLinkRadii.control,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            onPressed: items.isEmpty ? null : _submitHighlighted,
            label: '连接',
          ),
        ],
      ),
    );
  }
}
