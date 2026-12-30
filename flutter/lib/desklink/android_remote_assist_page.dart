import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/mobile/pages/home_page.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

import 'android_home_panel.dart';
import 'desklink_account_client.dart';
import 'desklink_account_store.dart';
import 'desklink_components.dart';
import 'desklink_motion.dart';
import 'desklink_settings_view.dart';
import 'desklink_theme.dart';
import 'desklink_update_dialog.dart';
import 'desklink_update_service.dart';

/// Fig 4 Android `远程协助` tab page:
/// - Clean white card for entering a partner's device ID
/// - Checks same-account ownership to apply passwordless route + access key
///   when connecting to one of the user's own bound devices
/// - `最近连接` & `收藏设备` bottom sheets backed by real saved peers
class AndroidRemoteAssistPage extends StatefulWidget implements PageShape {
  final DeskLinkAccountStore? accountStore;
  final AndroidConnectPeerDispatcher? connectDispatcher;
  final Future<List<Peer>> Function()? loadRecentPeersOverride;
  final Future<List<Peer>> Function()? loadFavoritePeersOverride;

  AndroidRemoteAssistPage({
    super.key,
    this.accountStore,
    this.connectDispatcher,
    this.loadRecentPeersOverride,
    this.loadFavoritePeersOverride,
  });

  @override
  final String title = '远程协助';

  @override
  final Widget icon = const Icon(Icons.widgets_outlined);

  @override
  final List<Widget> appBarActions = const <Widget>[];

  @override
  State<AndroidRemoteAssistPage> createState() =>
      _AndroidRemoteAssistPageState();
}

class _AndroidRemoteAssistPageState extends State<AndroidRemoteAssistPage> {
  final IDTextEditingController _idController = IDTextEditingController();
  final FocusNode _idFocusNode = FocusNode();

  String _lastUserScopeKey = '';
  bool _connecting = false;
  bool _retryingSync = false;
  bool _openingSheet = false;
  String? _feedbackMessage;
  bool _feedbackIsError = false;

  DeskLinkAccountStore? get _effectiveAccountStore {
    if (widget.accountStore != null) return widget.accountStore;
    if (isTest) return null;
    return DeskLinkAccountStore.instance;
  }

  String get _cleanId => trimID(_idController.text);

  @override
  void initState() {
    super.initState();
    _lastUserScopeKey = _computeScopeKey(_effectiveAccountStore);
    _effectiveAccountStore?.addListener(_onAccountStoreChanged);
    _idController.addListener(_onIdChanged);
  }

  @override
  void didUpdateWidget(covariant AndroidRemoteAssistPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.accountStore, widget.accountStore)) {
      final oldStore = oldWidget.accountStore ??
          (isTest ? null : DeskLinkAccountStore.instance);
      oldStore?.removeListener(_onAccountStoreChanged);
      _lastUserScopeKey = _computeScopeKey(_effectiveAccountStore);
      _effectiveAccountStore?.addListener(_onAccountStoreChanged);
    }
  }

  @override
  void dispose() {
    _effectiveAccountStore?.removeListener(_onAccountStoreChanged);
    _idController.removeListener(_onIdChanged);
    _idController.dispose();
    _idFocusNode.dispose();
    super.dispose();
  }

  String _computeScopeKey(DeskLinkAccountStore? store) {
    final user = store?.currentUser;
    if (store == null || !store.isAuthenticated || user == null) return '';
    return DeskLinkAccountStore.computeSafeUserKey(user);
  }

  void _onAccountStoreChanged() {
    final nextKey = _computeScopeKey(_effectiveAccountStore);
    if (nextKey != _lastUserScopeKey) {
      final hadPreviousUser = _lastUserScopeKey.isNotEmpty;
      _lastUserScopeKey = nextKey;
      if (hadPreviousUser) {
        _idController.clear();
        _feedbackMessage = null;
      }
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _onIdChanged() {
    if (_feedbackMessage != null) {
      _feedbackMessage = null;
    }
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _pasteIdFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted) return;
      final clean = trimID(data?.text ?? '');
      if (clean.isEmpty) {
        setState(() {
          _feedbackMessage = '剪贴板中未检测到有效的设备 ID';
          _feedbackIsError = true;
        });
        return;
      }
      setState(() {
        _idController.id = clean;
        _feedbackMessage = null;
      });
      unawaited(DeskLinkHaptics.selection());
    } catch (_) {}
  }

  Future<void> _retryConfigSync(DeskLinkAccountStore store) async {
    if (_retryingSync) return;
    setState(() {
      _retryingSync = true;
      _feedbackMessage = null;
    });
    try {
      await store.retrySyncConfig();
    } finally {
      if (mounted) {
        setState(() => _retryingSync = false);
      }
    }
  }

  Future<void> _connectWithId(String rawId) async {
    final cleanId = trimID(rawId);
    if (cleanId.isEmpty || _connecting) return;

    final store = _effectiveAccountStore;
    if (store != null && !store.manualOnly && !store.isAuthenticated) {
      setState(() {
        _feedbackMessage = '请先登录账号后再发起远程协助';
        _feedbackIsError = true;
      });
      return;
    }
    if (store != null && !store.manualOnly && !store.hasValidServerConfig) {
      setState(() {
        _feedbackMessage = '信令服务配置尚未就绪，请先重试同步';
        _feedbackIsError = true;
      });
      return;
    }

    FocusScope.of(context).unfocus();
    unawaited(DeskLinkHaptics.light());
    setState(() {
      _connecting = true;
      _feedbackMessage = null;
    });
    try {
      DeskLinkDeviceInfo? matchedDevice;
      if (store != null && store.isAuthenticated) {
        for (final device in store.devices) {
          if (DeskLinkAccountStore.normalizePeerId(device.peerId) == cleanId) {
            matchedDevice = device;
            break;
          }
        }
      }

      String? autoPassword;
      bool? isSharedPassword;
      String? displayName;
      if (matchedDevice != null && store != null) {
        await store.preparePeerDirectRoute(matchedDevice);
        if (!mounted) return;
        autoPassword = store.resolveSameAccountConnectPassword(matchedDevice);
        isSharedPassword = autoPassword != null ? true : null;
        displayName = matchedDevice.displayName;
      } else if (store != null) {
        await store.clearPeerDirectRoute(cleanId);
        if (!mounted) return;
      } else if (!isTest) {
        try {
          await bind.mainSetPeerOption(
            id: cleanId,
            key: kDeskLinkTailscaleIpOption,
            value: '',
          );
        } catch (_) {}
        if (!mounted) return;
      }

      if (!mounted) return;
      if (widget.connectDispatcher != null) {
        await widget.connectDispatcher!(
          context,
          cleanId,
          password: autoPassword,
          isSharedPassword: isSharedPassword,
          displayName: displayName,
        );
        return;
      }

      if (!isTest) {
        await connect(
          context,
          cleanId,
          password: autoPassword,
          isSharedPassword: isSharedPassword,
          displayName: displayName,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _connecting = false);
      }
    }
  }

  Future<List<Peer>> _loadRecentPeers() async {
    final store = _effectiveAccountStore;
    if (store != null && !store.manualOnly && !store.isAuthenticated) {
      return const <Peer>[];
    }
    if (widget.loadRecentPeersOverride != null) {
      return widget.loadRecentPeersOverride!();
    }
    if (isTest) return const <Peer>[];

    final peers = <Peer>[];
    final seen = <String>{};
    try {
      final raw = await bind.mainLoadRecentPeersForAb(filter: '[]');
      if (raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final entry in decoded) {
            if (entry is Map) {
              final peer = Peer.fromJson(Map<String, dynamic>.from(entry));
              final norm = DeskLinkAccountStore.normalizePeerId(peer.id);
              if (norm.isNotEmpty && seen.add(norm)) {
                peers.add(peer);
              }
            }
          }
        }
      }
    } catch (_) {}

    if (peers.isEmpty) {
      for (final peer in gFFI.recentPeersModel.peers) {
        final norm = DeskLinkAccountStore.normalizePeerId(peer.id);
        if (norm.isNotEmpty && seen.add(norm)) {
          peers.add(peer);
        }
      }
    }
    return peers;
  }

  Future<List<Peer>> _loadFavoritePeers() async {
    final store = _effectiveAccountStore;
    if (store != null && !store.manualOnly && !store.isAuthenticated) {
      return const <Peer>[];
    }
    if (widget.loadFavoritePeersOverride != null) {
      return widget.loadFavoritePeersOverride!();
    }
    if (isTest) return const <Peer>[];

    final knownById = <String, Peer>{};
    for (final peer in gFFI.favoritePeersModel.peers) {
      final norm = DeskLinkAccountStore.normalizePeerId(peer.id);
      if (norm.isNotEmpty) knownById[norm] = peer;
    }
    for (final peer in await _loadRecentPeers()) {
      final norm = DeskLinkAccountStore.normalizePeerId(peer.id);
      if (norm.isNotEmpty) {
        knownById.putIfAbsent(norm, () => peer);
      }
    }

    final favIds = <String>[];
    try {
      for (final rawId in await bind.mainGetFav()) {
        final norm = DeskLinkAccountStore.normalizePeerId(rawId);
        if (norm.isNotEmpty && !favIds.contains(norm)) {
          favIds.add(norm);
        }
      }
    } catch (_) {}

    if (favIds.isEmpty && store != null) {
      for (final id in store.scopedFavoriteIds) {
        final norm = DeskLinkAccountStore.normalizePeerId(id);
        if (norm.isNotEmpty && !favIds.contains(norm)) {
          favIds.add(norm);
        }
      }
    }

    final results = <Peer>[];
    for (final id in favIds) {
      final existing = knownById[id];
      if (existing != null) {
        results.add(existing);
        continue;
      }
      var alias = store?.scopedAliases[id] ?? '';
      if (alias.isEmpty) {
        try {
          alias = (await bind.mainGetPeerOption(id: id, key: 'alias')).trim();
        } catch (_) {}
      }
      var hostname = '';
      var platform = '';
      if (store != null) {
        for (final device in store.devices) {
          if (DeskLinkAccountStore.normalizePeerId(device.peerId) == id) {
            if (alias.isEmpty) alias = device.alias;
            hostname = device.hostname;
            platform = device.os;
            break;
          }
        }
      }
      results.add(Peer(
        id: id,
        hash: '',
        password: '',
        username: '',
        hostname: hostname,
        platform: platform,
        alias: alias,
        tags: const [],
        forceAlwaysRelay: false,
        rdpPort: '',
        rdpUsername: '',
        loginName: '',
        device_group_name: '',
        note: '',
      ));
    }
    return results;
  }

  Future<Set<String>> _loadFavoriteIdSet({required bool favorites}) async {
    final ids = <String>{};
    final store = _effectiveAccountStore;
    if (store != null) {
      ids.addAll(store.scopedFavoriteIds.map(DeskLinkAccountStore.normalizePeerId));
    }
    try {
      for (final rawId in await bind.mainGetFav()) {
        final norm = DeskLinkAccountStore.normalizePeerId(rawId);
        if (norm.isNotEmpty) ids.add(norm);
      }
    } catch (_) {}
    if (favorites && widget.loadFavoritePeersOverride != null) {
      try {
        for (final peer in await widget.loadFavoritePeersOverride!()) {
          final norm = DeskLinkAccountStore.normalizePeerId(peer.id);
          if (norm.isNotEmpty) ids.add(norm);
        }
      } catch (_) {}
    }
    ids.remove('');
    return ids;
  }

  Future<bool> _togglePeerFavorite(String rawId, bool currentlyFav) async {
    final normId = DeskLinkAccountStore.normalizePeerId(rawId);
    if (normId.isEmpty) return currentlyFav;
    final store = _effectiveAccountStore;
    final favs = <String>[];
    var loadedFromBind = false;
    try {
      for (final item in await bind.mainGetFav()) {
        final norm = DeskLinkAccountStore.normalizePeerId(item);
        if (norm.isNotEmpty && !favs.contains(norm)) {
          favs.add(norm);
        }
      }
      loadedFromBind = true;
    } catch (_) {
      if (store != null) {
        favs.addAll(
          store.scopedFavoriteIds
              .map(DeskLinkAccountStore.normalizePeerId)
              .where((id) => id.isNotEmpty),
        );
      }
    }

    final nextFav = !currentlyFav;
    if (nextFav) {
      if (!favs.contains(normId)) favs.add(normId);
    } else {
      favs.remove(normId);
    }

    if (!isTest || loadedFromBind) {
      try {
        await bind.mainStoreFav(favs: favs);
        await bind.mainLoadFavPeers();
      } catch (e) {
        debugPrint('AndroidRemoteAssistPage togglePeerFavorite failed: $e');
        if (!isTest) {
          showToast('收藏操作失败，请重试');
        }
        return currentlyFav;
      }
    }
    await store?.syncCurrentScopeFavorites();
    return nextFav;
  }

  Future<bool> _removeRecentPeer(String rawId) async {
    final normId = DeskLinkAccountStore.normalizePeerId(rawId);
    if (normId.isEmpty) return false;
    if (!isTest) {
      try {
        await bind.mainRemovePeer(id: normId);
        await bind.mainLoadRecentPeers();
      } catch (e) {
        debugPrint('AndroidRemoteAssistPage removeRecentPeer failed: $e');
        showToast('移除记录失败，请重试');
        return false;
      }
    }
    return true;
  }

  Future<void> _handleToggleFavoriteInPicker({
    required BuildContext sheetCtx,
    required StateSetter setSheetState,
    required Peer peer,
    required String normId,
    required bool currentlyFav,
    required bool favoritesOnly,
    required Set<String> favSet,
    required Set<String> inFlightFavIds,
    required List<Peer> peers,
  }) async {
    if (inFlightFavIds.contains(normId)) return;
    unawaited(DeskLinkHaptics.selection());
    setSheetState(() => inFlightFavIds.add(normId));
    try {
      final updatedFav = await _togglePeerFavorite(peer.id, currentlyFav);
      if (!sheetCtx.mounted) return;
      setSheetState(() {
        if (updatedFav) {
          favSet.add(normId);
        } else {
          favSet.remove(normId);
          if (favoritesOnly) {
            peers.removeWhere(
              (p) => DeskLinkAccountStore.normalizePeerId(p.id) == normId,
            );
          }
        }
      });
    } finally {
      if (sheetCtx.mounted) {
        setSheetState(() => inFlightFavIds.remove(normId));
      } else {
        inFlightFavIds.remove(normId);
      }
    }
  }

  Future<void> _confirmAndRemoveRecentPeer({
    required BuildContext sheetCtx,
    required StateSetter setSheetState,
    required Peer peer,
    required String normId,
    required List<Peer> peers,
  }) async {
    final display = formatPeerDisplayName(peer);
    final confirmed = await showDeskLinkActionConfirmDialog(
      context: sheetCtx,
      title: '移除最近连接',
      message: '确定将「$display」从最近连接记录中移除吗？',
      confirmLabel: '移除',
      cancelLabel: '取消',
      destructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirmed || !sheetCtx.mounted) return;
    final removed = await _removeRecentPeer(peer.id);
    if (!removed || !sheetCtx.mounted) return;
    setSheetState(() {
      peers.removeWhere(
        (p) => DeskLinkAccountStore.normalizePeerId(p.id) == normId,
      );
    });
  }

  Future<void> _openPeerCardActionsSheet({
    required BuildContext sheetCtx,
    required StateSetter setSheetState,
    required Peer peer,
    required String normId,
    required bool isFav,
    required bool favoritesOnly,
    required bool canConnect,
    required Set<String> favSet,
    required Set<String> inFlightFavIds,
    required List<Peer> peers,
  }) async {
    unawaited(DeskLinkHaptics.selection());
    final display = formatPeerDisplayName(peer);
    final subtitle = formatPeerSubtitle(peer);
    await showDeskLinkBottomSheet<void>(
      context: sheetCtx,
      builder: (actionsCtx) => DeskLinkBottomSheet(
        title: display,
        trailing: IconButton(
          tooltip: '关闭',
          icon: Icon(
            Icons.close_rounded,
            size: 20,
            color: DeskLinkTheme.textMuted(actionsCtx),
          ),
          onPressed: () => Navigator.of(actionsCtx).pop(),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DeskLinkSheetActionTile(
              icon: Icons.play_circle_outline_rounded,
              title: '开始远控',
              subtitle: subtitle.isNotEmpty ? subtitle : null,
              enabled: canConnect,
              onTap: canConnect
                  ? () {
                      Navigator.of(actionsCtx).pop();
                      if (sheetCtx.mounted) {
                        Navigator.of(sheetCtx).pop();
                      }
                      if (!mounted) return;
                      setState(() {
                        _idController.id = peer.id;
                      });
                      unawaited(_connectWithId(peer.id));
                    }
                  : null,
            ),
            DeskLinkSheetActionTile(
              icon: Icons.input_rounded,
              title: '填入设备 ID',
              onTap: () {
                Navigator.of(actionsCtx).pop();
                if (sheetCtx.mounted) {
                  Navigator.of(sheetCtx).pop();
                }
                if (!mounted) return;
                setState(() {
                  _idController.id = peer.id;
                });
              },
            ),
            DeskLinkSheetActionTile(
              icon: isFav ? Icons.star_rounded : Icons.star_outline_rounded,
              title: isFav ? '取消收藏' : '加入收藏',
              onTap: () async {
                Navigator.of(actionsCtx).pop();
                if (!sheetCtx.mounted) return;
                if (isFav) {
                  final confirmed = await showDeskLinkActionConfirmDialog(
                    context: sheetCtx,
                    title: '取消收藏设备',
                    message: '确定将「$display」移出收藏设备吗？',
                    confirmLabel: '取消收藏',
                    cancelLabel: '保留',
                    destructive: false,
                    icon: Icons.star_outline_rounded,
                  );
                  if (!confirmed || !sheetCtx.mounted) return;
                }
                await _handleToggleFavoriteInPicker(
                  sheetCtx: sheetCtx,
                  setSheetState: setSheetState,
                  peer: peer,
                  normId: normId,
                  currentlyFav: isFav,
                  favoritesOnly: favoritesOnly,
                  favSet: favSet,
                  inFlightFavIds: inFlightFavIds,
                  peers: peers,
                );
              },
            ),
            if (!favoritesOnly)
              DeskLinkSheetActionTile(
                icon: Icons.delete_outline_rounded,
                title: '移除最近连接',
                destructive: true,
                onTap: () async {
                  Navigator.of(actionsCtx).pop();
                  if (!sheetCtx.mounted) return;
                  await _confirmAndRemoveRecentPeer(
                    sheetCtx: sheetCtx,
                    setSheetState: setSheetState,
                    peer: peer,
                    normId: normId,
                    peers: peers,
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPeerPlatformBadge(BuildContext context, String platform) {
    final lower = platform.trim().toLowerCase();
    final isDark = DeskLinkTheme.isDark(context);
    final accent = DeskLinkTheme.actionBlue(context);
    final IconData iconData;
    if (lower.contains('mac') || lower.contains('darwin')) {
      iconData = Icons.apple;
    } else if (lower.contains('linux')) {
      iconData = Icons.terminal_rounded;
    } else {
      iconData = Icons.desktop_windows_rounded;
    }
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: accent.withOpacity(isDark ? 0.16 : 0.10),
        borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
        border: Border.all(
          color: accent.withOpacity(isDark ? 0.28 : 0.20),
          width: 1.0,
        ),
      ),
      alignment: Alignment.center,
      child: Icon(iconData, size: 17, color: accent),
    );
  }

  Widget _buildPeerPickerCard({
    required BuildContext sheetCtx,
    required StateSetter setSheetState,
    required Peer peer,
    required bool favoritesOnly,
    required bool canConnect,
    required Set<String> favSet,
    required Set<String> inFlightFavIds,
    required List<Peer> peers,
  }) {
    final isDark = DeskLinkTheme.isDark(sheetCtx);
    final normId = DeskLinkAccountStore.normalizePeerId(peer.id);
    final isFav = favSet.contains(normId);
    final display = formatPeerDisplayName(peer);
    final subtitle = formatPeerSubtitle(peer);
    final textMuted = DeskLinkTheme.textMuted(sheetCtx);
    final cardBg = isDark ? DeskLinkTheme.darkCard : DeskLinkTheme.lightSubtle;
    final cardRadius = BorderRadius.circular(DeskLinkRadii.card);

    return DeskLinkPressScale(
      child: Container(
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: cardRadius,
          border: Border.all(
            color: DeskLinkTheme.borderColor(sheetCtx),
            width: 1.0,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: cardRadius,
            hoverColor: DeskLinkTheme.glassHoverFill(sheetCtx),
            onTap: () {
              unawaited(DeskLinkHaptics.selection());
              Navigator.of(sheetCtx).pop();
              if (!mounted) return;
              setState(() {
                _idController.id = peer.id;
              });
            },
            onLongPress: () => unawaited(
              _openPeerCardActionsSheet(
                sheetCtx: sheetCtx,
                setSheetState: setSheetState,
                peer: peer,
                normId: normId,
                isFav: isFav,
                favoritesOnly: favoritesOnly,
                canConnect: canConnect,
                favSet: favSet,
                inFlightFavIds: inFlightFavIds,
                peers: peers,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                DeskLinkSpacing.md,
                10.0,
                10.0,
                10.0,
              ),
              child: Row(
                children: [
                  _buildPeerPlatformBadge(sheetCtx, peer.platform),
                  const SizedBox(width: DeskLinkSpacing.md),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          display,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DeskLinkTheme.tabular(
                            DeskLinkTypeScale.title(
                              sheetCtx,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (subtitle.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DeskLinkTheme.tabularTextStyle(
                              sheetCtx,
                              fontSize: DeskLinkTypeScale.sizeCaption,
                              fontWeight: FontWeight.w400,
                              color: textMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: DeskLinkSpacing.xs),
                  IconButton(
                    tooltip: isFav ? '取消收藏' : '加入收藏',
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      isFav ? Icons.star_rounded : Icons.star_outline_rounded,
                      size: 20,
                      color: isFav ? DeskLinkTheme.warningColor : textMuted,
                    ),
                    onPressed: inFlightFavIds.contains(normId)
                        ? null
                        : () => unawaited(
                              _handleToggleFavoriteInPicker(
                                sheetCtx: sheetCtx,
                                setSheetState: setSheetState,
                                peer: peer,
                                normId: normId,
                                currentlyFav: isFav,
                                favoritesOnly: favoritesOnly,
                                favSet: favSet,
                                inFlightFavIds: inFlightFavIds,
                                peers: peers,
                              ),
                            ),
                  ),
                  if (!favoritesOnly)
                    IconButton(
                      tooltip: '移除记录',
                      constraints: const BoxConstraints(
                        minWidth: 34,
                        minHeight: 36,
                      ),
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 18,
                        color: textMuted,
                      ),
                      onPressed: () => unawaited(
                        _confirmAndRemoveRecentPeer(
                          sheetCtx: sheetCtx,
                          setSheetState: setSheetState,
                          peer: peer,
                          normId: normId,
                          peers: peers,
                        ),
                      ),
                    ),
                  const SizedBox(width: DeskLinkSpacing.xs),
                  DeskLinkButton(
                    variant: DeskLinkButtonVariant.primary,
                    height: 34,
                    padding: const EdgeInsets.symmetric(
                      horizontal: DeskLinkSpacing.md,
                    ),
                    label: '远控',
                    onPressed: canConnect
                        ? () {
                            Navigator.of(sheetCtx).pop();
                            if (!mounted) return;
                            setState(() {
                              _idController.id = peer.id;
                            });
                            unawaited(_connectWithId(peer.id));
                          }
                        : null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openPeersPicker({required bool favorites}) async {
    if (_openingSheet) return;
    _openingSheet = true;
    try {
      final peersFuture =
          favorites ? _loadFavoritePeers() : _loadRecentPeers();
      final favSet = await _loadFavoriteIdSet(favorites: favorites);
      if (!mounted) return;
      final store = _effectiveAccountStore;
      final canConnect = store == null || store.manualOnly ||
          (store.isAuthenticated && store.hasValidServerConfig);
      List<Peer>? mutablePeers;
      Object? lastSnapshotData;
      final inFlightFavIds = <String>{};

      await showDeskLinkBottomSheet<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            final textMuted = DeskLinkTheme.textMuted(sheetCtx);
            final primaryBlue = DeskLinkTheme.actionBlue(sheetCtx);
            return DeskLinkBottomSheet(
              title: favorites ? '收藏设备' : '最近连接',
              maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.68,
              trailing: IconButton(
                tooltip: '关闭',
                icon: Icon(
                  Icons.close_rounded,
                  size: 20,
                  color: textMuted,
                ),
                onPressed: () => Navigator.of(sheetCtx).pop(),
              ),
              child: FutureBuilder<List<Peer>>(
                future: peersFuture,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 42),
                      child: Center(
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: primaryBlue,
                        ),
                      ),
                    );
                  }
                  if (snapshot.hasError) {
                    return const SingleChildScrollView(
                      padding: EdgeInsets.all(DeskLinkSpacing.lg),
                      child: DeskLinkErrorCard(
                        title: '加载设备记录失败，请稍后重试',
                      ),
                    );
                  }
                  final rawPeers = snapshot.data ?? const <Peer>[];
                  if (!identical(lastSnapshotData, snapshot.data)) {
                    lastSnapshotData = snapshot.data;
                    mutablePeers = List<Peer>.of(rawPeers);
                  }
                  final peers = mutablePeers!;
                  if (peers.isEmpty) {
                    return SingleChildScrollView(
                      child: DeskLinkEmptyState(
                        icon: favorites
                            ? Icons.star_outline_rounded
                            : Icons.history_rounded,
                        title: favorites ? '暂无收藏设备' : '暂无最近连接设备',
                        description: favorites
                            ? '在设备列表中点击星标即可添加到此处'
                            : '输入伙伴设备 ID 发起连接后将记录于此',
                        padding: const EdgeInsets.symmetric(
                          horizontal: DeskLinkSpacing.xxl,
                          vertical: DeskLinkSpacing.xxl,
                        ),
                      ),
                    );
                  }
                  return ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(
                      DeskLinkSpacing.lg,
                      DeskLinkSpacing.md,
                      DeskLinkSpacing.lg,
                      DeskLinkSpacing.md,
                    ),
                    itemCount: peers.length,
                    separatorBuilder: (_, __) =>
                        const SizedBox(height: DeskLinkSpacing.sm),
                    itemBuilder: (_, index) => _buildPeerPickerCard(
                      sheetCtx: sheetCtx,
                      setSheetState: setSheetState,
                      peer: peers[index],
                      favoritesOnly: favorites,
                      canConnect: canConnect,
                      favSet: favSet,
                      inFlightFavIds: inFlightFavIds,
                      peers: peers,
                    ),
                  );
                },
              ),
            );
          },
        ),
      );
    } finally {
      _openingSheet = false;
    }
  }

  Widget _buildAuthGateBanner(
    BuildContext context,
    DeskLinkAccountStore store,
  ) {
    final isDark = DeskLinkTheme.isDark(context);
    final loggedOut = !store.isAuthenticated;
    final primaryBlue = DeskLinkTheme.actionBlue(context);
    final dangerRed = DeskLinkTheme.dangerAccent(context);
    final tint = loggedOut ? primaryBlue : dangerRed;
    return Container(
      margin: const EdgeInsets.fromLTRB(
        DeskLinkSpacing.lg,
        0,
        DeskLinkSpacing.lg,
        DeskLinkSpacing.md,
      ),
      padding: const EdgeInsets.fromLTRB(
        DeskLinkSpacing.md,
        10,
        DeskLinkSpacing.sm,
        10,
      ),
      decoration: BoxDecoration(
        color: DeskLinkTheme.cardColor(context),
        borderRadius: BorderRadius.circular(DeskLinkRadii.card),
        border: Border.all(
          color: tint.withOpacity(isDark ? 0.36 : 0.28),
          width: 1.0,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: tint.withOpacity(isDark ? 0.16 : 0.10),
              borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
            ),
            alignment: Alignment.center,
            child: Icon(
              loggedOut
                  ? Icons.lock_outline_rounded
                  : Icons.error_outline_rounded,
              size: 16,
              color: tint,
            ),
          ),
          const SizedBox(width: DeskLinkSpacing.sm),
          Expanded(
            child: Text(
              loggedOut
                  ? '请先登录账号后再发起远程协助'
                  : '信令配置未就绪，请重试同步后发起远控',
              style: DeskLinkTypeScale.body(
                context,
                color: DeskLinkTheme.textSecondary(context),
              ),
            ),
          ),
          const SizedBox(width: DeskLinkSpacing.xs),
          DeskLinkButton(
            variant: DeskLinkButtonVariant.ghost,
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: DeskLinkSpacing.md),
            onPressed: loggedOut
                ? () => HomePage.homeKey.currentState?.switchToDevicesTab()
                : (_retryingSync ? null : () => _retryConfigSync(store)),
            child: Text(
              loggedOut ? '去登录' : (_retryingSync ? '同步中...' : '重试'),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: primaryBlue,
                fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = _effectiveAccountStore;
    final authReady = store == null || store.manualOnly ||
        (store.isAuthenticated && store.hasValidServerConfig);
    final hasValidId = _cleanId.isNotEmpty;
    final canConnect = hasValidId && !_connecting && authReady;
    final VoidCallback? connectAction = canConnect
        ? () => unawaited(_connectWithId(_idController.text))
        : null;
    final bottomClearance =
        math.max(24.0, MediaQuery.paddingOf(context).bottom + 24.0);
    final isDark = DeskLinkTheme.isDark(context);
    final pageBg =
        isDark ? DeskLinkTheme.darkCanvas : DeskLinkTheme.uuShellBg;
    final textMuted = DeskLinkTheme.textMuted(context);
    final primaryBlue = DeskLinkTheme.actionBlue(context);

    return ColoredBox(
      color: pageBg,
      child: SafeArea(
        bottom: false,
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.only(bottom: bottomClearance),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      DeskLinkSpacing.lg,
                      14,
                      DeskLinkSpacing.lg,
                      18,
                    ),
                    child: Text(
                      '远程协助',
                      style: DeskLinkTypeScale.display(context),
                    ),
                  ),
                  if (store != null && store.manualOnly) ...[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: DeskLinkManualServerButton(),
                    ),
                    if (!isTest)
                      DeskLinkUpdateBanner(service: DeskLinkUpdateService.instance),
                  ],
                  if (store != null && !authReady)
                    _buildAuthGateBanner(context, store),
                  Container(
                    margin: const EdgeInsets.symmetric(
                      horizontal: DeskLinkSpacing.lg,
                    ),
                    padding: const EdgeInsets.fromLTRB(
                      DeskLinkSpacing.xl,
                      DeskLinkSpacing.xxl,
                      DeskLinkSpacing.xl,
                      DeskLinkSpacing.xl,
                    ),
                    decoration: BoxDecoration(
                      color: DeskLinkTheme.cardColor(context),
                      borderRadius: BorderRadius.circular(DeskLinkRadii.dialog),
                      border: Border.all(
                        color: DeskLinkTheme.borderColor(context),
                        width: 1.0,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color:
                              Colors.black.withOpacity(isDark ? 0.24 : 0.05),
                          blurRadius: isDark ? 16 : 12,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '远控伙伴设备',
                          style: DeskLinkTypeScale.headline(context),
                        ),
                        const SizedBox(height: DeskLinkSpacing.sm),
                        Text(
                          '通过其他设备的【设备ID】及【访问密码】启动远程控制',
                          style: DeskLinkTypeScale.body(
                            context,
                            color: textMuted,
                          ),
                        ),
                        const SizedBox(height: 22),
                        Text(
                          '伙伴的设备ID',
                          style: DeskLinkTypeScale.body(
                            context,
                            fontWeight: FontWeight.w600,
                            color: DeskLinkTheme.textSecondary(context),
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _idController,
                          focusNode: _idFocusNode,
                          autocorrect: false,
                          enableSuggestions: false,
                          keyboardType: TextInputType.visiblePassword,
                          textInputAction: TextInputAction.go,
                          textAlignVertical: TextAlignVertical.center,
                          inputFormatters: [IDTextInputFormatter()],
                          style: DeskLinkTheme.monoStyle(
                            context,
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ).copyWith(letterSpacing: 1.0),
                          decoration: DeskLinkInputDecoration.of(
                            context,
                            hintText: '请输入设备ID',
                            isDense: false,
                            fillColor: DeskLinkTheme.subtleColor(context),
                            borderRadius: DeskLinkRadii.control,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: DeskLinkSpacing.lg,
                              vertical: 14,
                            ),
                            suffixIcon: Padding(
                              padding: const EdgeInsets.only(
                                right: DeskLinkSpacing.xs,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (_idController.text.isNotEmpty)
                                    IconButton(
                                      tooltip: '清空',
                                      constraints: const BoxConstraints(
                                        minWidth: 38,
                                        minHeight: 38,
                                      ),
                                      icon: Icon(
                                        Icons.cancel_rounded,
                                        size: 18,
                                        color: textMuted,
                                      ),
                                      onPressed: () {
                                        unawaited(DeskLinkHaptics.selection());
                                        setState(() {
                                          _idController.clear();
                                        });
                                      },
                                    ),
                                  IconButton(
                                    tooltip: '粘贴设备 ID',
                                    constraints: const BoxConstraints(
                                      minWidth: 38,
                                      minHeight: 38,
                                    ),
                                    icon: Icon(
                                      Icons.content_paste_rounded,
                                      size: 18,
                                      color: primaryBlue,
                                    ),
                                    onPressed: () =>
                                        unawaited(_pasteIdFromClipboard()),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          onSubmitted: (_) {
                            if (canConnect) {
                              unawaited(_connectWithId(_idController.text));
                            }
                          },
                        ),
                        if (_feedbackMessage != null) ...[
                          const SizedBox(height: 10),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 1.5),
                                child: Icon(
                                  _feedbackIsError
                                      ? Icons.error_outline_rounded
                                      : Icons.info_outline_rounded,
                                  size: 14,
                                  color: _feedbackIsError
                                      ? DeskLinkTheme.dangerAccent(context)
                                      : primaryBlue,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  _feedbackMessage!,
                                  style: DeskLinkTypeScale.caption(
                                    context,
                                    color: _feedbackIsError
                                        ? DeskLinkTheme.dangerAccent(context)
                                        : primaryBlue,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: DeskLinkSpacing.lg),
                        DeskLinkButton(
                          variant: DeskLinkButtonVariant.primary,
                          height: 48,
                          expanded: true,
                          loading: _connecting,
                          padding: _connecting
                              ? const EdgeInsets.symmetric(horizontal: 14)
                              : EdgeInsets.zero,
                          semanticLabel: '开始远控',
                          onPressed: connectAction,
                          child: ExcludeFocus(
                            child: ExcludeSemantics(
                              child: ElevatedButton(
                                onPressed: connectAction,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.transparent,
                                  disabledBackgroundColor: Colors.transparent,
                                  foregroundColor: Colors.white,
                                  disabledForegroundColor:
                                      DeskLinkTheme.textMuted(context),
                                  shadowColor: Colors.transparent,
                                  surfaceTintColor: Colors.transparent,
                                  elevation: 0,
                                  side: BorderSide.none,
                                  padding: _connecting
                                      ? EdgeInsets.zero
                                      : const EdgeInsets.symmetric(
                                          horizontal: 14,
                                        ),
                                  minimumSize: _connecting
                                      ? Size.zero
                                      : const Size(double.infinity, 48),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  splashFactory: NoSplash.splashFactory,
                                ).copyWith(
                                  overlayColor: WidgetStateProperty.all(
                                    Colors.transparent,
                                  ),
                                ),
                                child: Text(
                                  _connecting ? '正在连接...' : '开始远控',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  softWrap: false,
                                  style: const TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Flexible(
                              child: DeskLinkButton(
                                variant: DeskLinkButtonVariant.ghost,
                                height: 38,
                                icon: Icons.history_rounded,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: DeskLinkSpacing.md,
                                ),
                                onPressed: () => unawaited(
                                  _openPeersPicker(favorites: false),
                                ),
                                child: Text(
                                  '最近连接',
                                  style: TextStyle(
                                    fontSize: DeskLinkTypeScale.sizeBody,
                                    fontWeight: FontWeight.w500,
                                    color: primaryBlue,
                                    fontFamilyFallback:
                                        DeskLinkTheme.fontFamilyFallback,
                                  ),
                                ),
                              ),
                            ),
                            Container(
                              width: 1,
                              height: 14,
                              margin: const EdgeInsets.symmetric(
                                horizontal: DeskLinkSpacing.sm,
                              ),
                              color: DeskLinkTheme.borderColor(context),
                            ),
                            Flexible(
                              child: DeskLinkButton(
                                variant: DeskLinkButtonVariant.ghost,
                                height: 38,
                                icon: Icons.star_outline_rounded,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: DeskLinkSpacing.md,
                                ),
                                onPressed: () => unawaited(
                                  _openPeersPicker(favorites: true),
                                ),
                                child: Text(
                                  '收藏设备',
                                  style: TextStyle(
                                    fontSize: DeskLinkTypeScale.sizeBody,
                                    fontWeight: FontWeight.w500,
                                    color: primaryBlue,
                                    fontFamilyFallback:
                                        DeskLinkTheme.fontFamilyFallback,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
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
