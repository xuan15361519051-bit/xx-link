import 'package:flutter/foundation.dart';

/// Connection lifecycle state for an outgoing DeskLink remote desktop session.
enum DeskLinkOutgoingSessionState { idle, connecting, connected }

/// Tracks active outgoing remote desktop sessions keyed by normalized peer ID.
class DeskLinkOutgoingSessionTracker extends ChangeNotifier {
  static DeskLinkOutgoingSessionTracker? _instance;

  static DeskLinkOutgoingSessionTracker get instance {
    _instance ??= DeskLinkOutgoingSessionTracker();
    return _instance!;
  }

  @visibleForTesting
  static void resetInstanceForTesting(
      [DeskLinkOutgoingSessionTracker? replacement]) {
    if (!identical(_instance, replacement)) {
      _instance?.dispose();
    }
    _instance = replacement;
  }

  final Map<String, DeskLinkOutgoingSessionState> _states =
      <String, DeskLinkOutgoingSessionState>{};
  bool _disposed = false;

  static String normalizePeerId(String raw) =>
      raw.replaceAll(RegExp(r'\s+'), '').trim();

  static Set<String> normalizePeerIds(Iterable<String> rawIds) {
    final normalized = <String>{};
    for (final raw in rawIds) {
      final id = normalizePeerId(raw);
      if (id.isNotEmpty) {
        normalized.add(id);
      }
    }
    return normalized;
  }

  DeskLinkOutgoingSessionState stateFor(String peerId) {
    final id = normalizePeerId(peerId);
    if (id.isEmpty) return DeskLinkOutgoingSessionState.idle;
    return _states[id] ?? DeskLinkOutgoingSessionState.idle;
  }

  bool isConnecting(String peerId) =>
      stateFor(peerId) == DeskLinkOutgoingSessionState.connecting;

  bool isConnected(String peerId) =>
      stateFor(peerId) == DeskLinkOutgoingSessionState.connected;

  bool hasActiveSession(String peerId) =>
      stateFor(peerId) != DeskLinkOutgoingSessionState.idle;

  Set<String> get activePeerIds => Set<String>.unmodifiable(_states.keys);

  void markConnecting(String peerId) =>
      _setState(peerId, DeskLinkOutgoingSessionState.connecting);

  void markConnected(String peerId) =>
      _setState(peerId, DeskLinkOutgoingSessionState.connected);

  void markClosed(String peerId) =>
      _setState(peerId, DeskLinkOutgoingSessionState.idle);

  /// Reconciles tracked state against the live peer IDs reported by open windows.
  ///
  /// Peers already tracked keep their state (`connecting` stays `connecting`).
  /// Newly discovered live windows start as `connecting` unless explicitly
  /// listed in [connectedPeerIds], preventing connecting/error windows from
  /// falsely appearing as `connected`.
  void reconcileActivePeers(
    Set<String> livePeerIds, {
    Set<String> connectedPeerIds = const <String>{},
  }) {
    final live = normalizePeerIds(livePeerIds);
    final connected = normalizePeerIds(connectedPeerIds);
    var changed = false;

    final staleIds =
        _states.keys.where((id) => !live.contains(id)).toList(growable: false);
    for (final id in staleIds) {
      _states.remove(id);
      changed = true;
    }

    for (final id in live) {
      final isConfirmedConnected = connected.contains(id);
      final existing = _states[id];
      if (existing == null) {
        _states[id] = isConfirmedConnected
            ? DeskLinkOutgoingSessionState.connected
            : DeskLinkOutgoingSessionState.connecting;
        changed = true;
      } else if (isConfirmedConnected &&
          existing != DeskLinkOutgoingSessionState.connected) {
        _states[id] = DeskLinkOutgoingSessionState.connected;
        changed = true;
      }
    }

    if (changed) {
      _notifySafe();
    }
  }

  void clearAll() {
    if (_states.isEmpty) return;
    _states.clear();
    _notifySafe();
  }

  void _setState(String peerId, DeskLinkOutgoingSessionState next) {
    final id = normalizePeerId(peerId);
    if (id.isEmpty) return;
    final current = _states[id] ?? DeskLinkOutgoingSessionState.idle;
    if (current == next) return;
    if (next == DeskLinkOutgoingSessionState.idle) {
      _states.remove(id);
    } else {
      _states[id] = next;
    }
    _notifySafe();
  }

  void _notifySafe() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
