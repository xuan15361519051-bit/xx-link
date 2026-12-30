import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' show isTest;

/// Shared MethodChannel for Android native network/clipboard helpers.
const MethodChannel kDeskLinkNetworkChannel =
    MethodChannel('com.desklink.app/network');

const List<String> _kExcludedCgnatInterfaceTokens = <String>[
  'rmnet',
  'ccmni',
  'pdp_ip',
  'wlan',
  'eth',
  'wwan',
  'ethernet',
  'wi-fi',
  'seth_lte',
  'epdg',
  'swlan',
  'softap',
  'ppp',
  'usb',
  'rndis',
  'clat',
];

final RegExp _kExcludedApInterfacePattern = RegExp(r'(?:^|[^a-z])ap(?:[0-9_]|$)');

bool _isExcludedCgnatInterface(String lowerName) {
  for (final token in _kExcludedCgnatInterfaceTokens) {
    if (lowerName.contains(token)) {
      return true;
    }
  }
  return _kExcludedApInterfacePattern.hasMatch(lowerName);
}

/// Returns `true` when [raw] is a valid IPv4 address within Tailscale's
/// CGNAT range (`100.64.0.0/10`, i.e. `100.64.0.0` – `100.127.255.255`).
bool isDeskLinkTailscaleIpv4(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return false;
  final parts = trimmed.split('.');
  if (parts.length != 4) return false;

  final octets = <int>[];
  for (final part in parts) {
    if (part.isEmpty || part.length > 3) return false;
    if (part.length > 1 && part.startsWith('0')) return false;
    for (var i = 0; i < part.length; i++) {
      final code = part.codeUnitAt(i);
      if (code < 48 || code > 57) return false;
    }
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) return false;
    octets.add(value);
  }

  return octets[0] == 100 && octets[1] >= 64 && octets[1] <= 127;
}

/// Selects the best local Tailscale IPv4 address from [interfaces], preferring
/// interfaces whose names look like Tailscale/tunnel adapters (`tailscale`,
/// `utun`, `tun`, `wg`) and excluding cellular/LAN adapters that may carry
/// carrier-grade NAT `100.64.0.0/10` addresses. Returns `''` when none match.
String selectPreferredDeskLinkTailscaleIpv4(
  Iterable<NetworkInterface> interfaces,
) {
  String? fallback;
  String? tunnelCandidate;

  for (final iface in interfaces) {
    final lowerName = iface.name.toLowerCase();
    final isTailscaleNamed = lowerName.contains('tailscale');
    if (!isTailscaleNamed && _isExcludedCgnatInterface(lowerName)) {
      continue;
    }
    final isTunnelNamed = lowerName.startsWith('tun') ||
        lowerName.contains('utun') ||
        lowerName.startsWith('wg') ||
        lowerName.contains('wg');

    for (final addr in iface.addresses) {
      if (addr.type != InternetAddressType.IPv4) continue;
      final candidate = addr.address.trim();
      if (!isDeskLinkTailscaleIpv4(candidate)) continue;
      if (isTailscaleNamed) {
        return candidate;
      }
      if (isTunnelNamed) {
        tunnelCandidate ??= candidate;
      } else {
        fallback ??= candidate;
      }
    }
  }

  return tunnelCandidate ?? fallback ?? '';
}

/// Pure-Dart detector for the local device's Tailscale `100.64.0.0/10` IPv4
/// address. On Android 11+, queries native `ConnectivityManager` (`TRANSPORT_VPN`)
/// via [kDeskLinkNetworkChannel] first and safely falls back to
/// `NetworkInterface.list()`. Never throws.
class DeskLinkTailscaleDetector {
  final Future<String> Function()? _override;
  final MethodChannel _networkChannel;
  final bool? _forceAndroidForTesting;
  final Future<List<NetworkInterface>> Function()? _listInterfacesOverride;

  const DeskLinkTailscaleDetector({
    Future<String> Function()? detectOverride,
    MethodChannel networkChannel = kDeskLinkNetworkChannel,
    @visibleForTesting bool? forceAndroidForTesting,
    @visibleForTesting
    Future<List<NetworkInterface>> Function()? listInterfacesOverride,
  })  : _override = detectOverride,
        _networkChannel = networkChannel,
        _forceAndroidForTesting = forceAndroidForTesting,
        _listInterfacesOverride = listInterfacesOverride;

  /// Returns the local Tailscale IPv4 address if active, or `''` otherwise.
  ///
  /// When [isTest] is `true`, OS network enumeration is skipped unless a test
  /// override was injected.
  Future<String> detectLocalIpv4() async {
    try {
      final overrideFn = _override;
      if (overrideFn != null) {
        final raw = (await overrideFn()).trim();
        return isDeskLinkTailscaleIpv4(raw) ? raw : '';
      }
      final useAndroidChannel =
          _forceAndroidForTesting ?? (!kIsWeb && !isTest && Platform.isAndroid);
      if (useAndroidChannel) {
        try {
          final nativeIp =
              await _networkChannel.invokeMethod<String>('getTailscaleIpv4');
          final trimmed = (nativeIp ?? '').trim();
          if (trimmed.isEmpty) {
            return '';
          }
          if (isDeskLinkTailscaleIpv4(trimmed)) {
            return trimmed;
          }
        } on MissingPluginException {
          // Fall back to NetworkInterface.list() when native channel is absent.
        } on PlatformException {
          // Fall back to NetworkInterface.list() on platform errors.
        } catch (_) {
          // Fall back safely on any unexpected channel failure.
        }
      }
      final listOverride = _listInterfacesOverride;
      if (listOverride != null) {
        final interfaces = await listOverride();
        return selectPreferredDeskLinkTailscaleIpv4(interfaces);
      }
      if (kIsWeb || isTest) {
        return '';
      }
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
      return selectPreferredDeskLinkTailscaleIpv4(interfaces);
    } catch (_) {
      return '';
    }
  }
}
