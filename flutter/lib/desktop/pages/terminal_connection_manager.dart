import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';
import '../../common.dart';
import '../../models/model.dart';
import '../../models/terminal_model.dart';

/// Manages terminal connections to ensure one FFI instance per peer
class TerminalConnectionManager {
  static final Map<String, FFI> _connections = {};
  static final Map<String, int> _connectionRefCount = {};

  // Track service IDs per peer
  static final Map<String, String> _serviceIds = {};
  static final Expando<bool> _disconnectingConnections =
      Expando<bool>('terminal_disconnecting');
  static final Expando<Map<int, TerminalModel>> _registeredModels =
      Expando<Map<int, TerminalModel>>('terminal_registered_models');

  static bool _isReusable(FFI? ffi) =>
      ffi != null && !ffi.closed && _disconnectingConnections[ffi] != true;

  static void _detachConnection(String peerId, {FFI? expectedFfi}) {
    final current = _connections[peerId];
    if (expectedFfi == null || identical(current, expectedFfi)) {
      _connections.remove(peerId);
      _connectionRefCount.remove(peerId);
      _serviceIds.remove(peerId);
    }
    final tag = 'terminal_$peerId';
    if (Get.isRegistered<FFI>(tag: tag)) {
      final registered = Get.find<FFI>(tag: tag);
      if (expectedFfi == null || identical(registered, expectedFfi)) {
        Get.delete<FFI>(tag: tag, force: true);
      }
    }
  }

  /// Registers [model] for [terminalId] on [ffi] and records its identity
  /// so a stale page dispose cannot unregister a newer model instance.
  static void registerTerminalModel(
    FFI ffi,
    int terminalId,
    TerminalModel model,
  ) {
    final models = _registeredModels[ffi] ??= <int, TerminalModel>{};
    models[terminalId] = model;
    ffi.registerTerminalModel(terminalId, model);
  }

  /// Unregisters [terminalId] on [ffi] only if [expectedModel] is still the
  /// active registered instance for that slot.
  static void unregisterTerminalModel(
    FFI ffi,
    int terminalId,
    TerminalModel expectedModel,
  ) {
    final models = _registeredModels[ffi];
    if (models != null && !identical(models[terminalId], expectedModel)) {
      debugPrint(
        '[TerminalConnectionManager] Skipping unregister for terminal $terminalId: newer model is active',
      );
      return;
    }
    models?.remove(terminalId);
    ffi.unregisterTerminalModel(terminalId);
  }

  /// Marks the connection for [peerId] as disconnecting and detaches it so a
  /// rapid reconnect allocates a fresh [FFI] instead of reusing a closing one.
  static void markDisconnecting(String peerId, {FFI? expectedFfi}) {
    final target = expectedFfi ?? _connections[peerId];
    if (target != null) {
      _disconnectingConnections[target] = true;
    }
    _detachConnection(peerId, expectedFfi: target);
  }

  /// Get or create an FFI instance for a peer
  static FFI getConnection({
    required String peerId,
    required String? password,
    String loginMethod = '',
    required bool? isSharedPassword,
    required bool? forceRelay,
    required String? connToken,
  }) {
    final existingFfi = _connections[peerId];
    if (_isReusable(existingFfi)) {
      // Increment reference count
      _connectionRefCount[peerId] = (_connectionRefCount[peerId] ?? 0) + 1;
      debugPrint('[TerminalConnectionManager] Reusing existing connection for peer $peerId. Reference count: ${_connectionRefCount[peerId]}');
      return existingFfi!;
    }
    if (existingFfi != null) {
      _detachConnection(peerId, expectedFfi: existingFfi);
    }

    // Create new FFI instance for first terminal
    debugPrint('[TerminalConnectionManager] Creating new terminal connection for peer $peerId');
    final ffi = FFI(isMobile ? Uuid().v4obj() : null);
    ffi.start(
      peerId,
      password: password,
      loginMethod: loginMethod,
      isSharedPassword: isSharedPassword,
      forceRelay: forceRelay,
      connToken: connToken,
      isTerminal: true,
    );

    _connections[peerId] = ffi;
    _connectionRefCount[peerId] = 1;

    // Register the FFI instance with Get for dependency injection
    final tag = 'terminal_$peerId';
    if (Get.isRegistered<FFI>(tag: tag)) {
      Get.delete<FFI>(tag: tag, force: true);
    }
    Get.put<FFI>(ffi, tag: tag);

    debugPrint('[TerminalConnectionManager] New connection created. Total connections: ${_connections.length}');
    return ffi;
  }

  /// Release a connection reference, returning `true` when the last reference
  /// was closed. When [expectedFfi] is provided, a stale release is ignored.
  static bool releaseConnection(String peerId, {FFI? expectedFfi}) {
    final currentFfi = _connections[peerId];
    if (expectedFfi != null && !identical(currentFfi, expectedFfi)) {
      debugPrint(
        '[TerminalConnectionManager] Ignoring stale releaseConnection for peer $peerId',
      );
      return false;
    }

    final refCount = _connectionRefCount[peerId] ?? 0;
    debugPrint('[TerminalConnectionManager] Releasing connection for peer $peerId. Current ref count: $refCount');

    if (refCount <= 1) {
      // Last reference, detach before closing so rapid reconnect allocates fresh FFI
      if (currentFfi != null) {
        debugPrint('[TerminalConnectionManager] Closing connection for peer $peerId (last reference)');
        _disconnectingConnections[currentFfi] = true;
        _detachConnection(peerId, expectedFfi: currentFfi);
        unawaited(currentFfi.close());
        return true;
      }
      _connectionRefCount.remove(peerId);
      _serviceIds.remove(peerId);
      return false;
    } else {
      // Decrement reference count
      _connectionRefCount[peerId] = refCount - 1;
      debugPrint('[TerminalConnectionManager] Connection still in use. New ref count: ${_connectionRefCount[peerId]}');
      return false;
    }
  }

  /// Check if a connection exists for a peer
  static bool hasConnection(String peerId) {
    return _isReusable(_connections[peerId]);
  }
  
  /// Get existing connection without creating new one
  static FFI? getExistingConnection(String peerId) {
    return _connections[peerId];
  }

  /// Get connection count for debugging
  static int getConnectionCount() => _connections.length;
  
  /// Get terminal count for a peer
  static int getTerminalCount(String peerId) => _connectionRefCount[peerId] ?? 0;
  
  /// Get service ID for a peer
  static String? getServiceId(String peerId) => _serviceIds[peerId];
  
  /// Set service ID for a peer
  static void setServiceId(String peerId, String serviceId) {
    _serviceIds[peerId] = serviceId;
    debugPrint('[TerminalConnectionManager] Service ID for $peerId: $serviceId');
  }
}