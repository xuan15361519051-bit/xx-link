import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'desklink_theme.dart';

const int kDefaultIdServerPort = 21116;
const int kDefaultRelayServerPort = 21117;
const int kEd25519PublicKeyBytes = 32;
const Duration kDefaultServerProbeTimeout = Duration(seconds: 4);

typedef TcpSocketProbe = Future<void> Function(
  String host,
  int port, {
  Duration timeout,
});

/// Parsed server endpoint (`host` and `port`) with auto-derivation metadata.
class ServerEndpointSpec {
  final String host;
  final int port;
  final bool autoDerived;

  const ServerEndpointSpec({
    required this.host,
    required this.port,
    this.autoDerived = false,
  });

  String get formatted =>
      host.contains(':') && !host.startsWith('[') ? '[$host]:$port' : '$host:$port';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ServerEndpointSpec &&
          runtimeType == other.runtimeType &&
          host == other.host &&
          port == other.port &&
          autoDerived == other.autoDerived;

  @override
  int get hashCode => Object.hash(host, port, autoDerived);
}

class EndpointParseResult {
  final ServerEndpointSpec? endpoint;
  final String? error;

  const EndpointParseResult({this.endpoint, this.error});

  bool get isValid => endpoint != null && error == null;
}

class PublicKeyValidationResult {
  final bool isValid;
  final int? byteLength;
  final String? error;

  const PublicKeyValidationResult({
    required this.isValid,
    this.byteLength,
    this.error,
  });
}

class ServerConfigValidationResult {
  final ServerEndpointSpec? idEndpoint;
  final String? idError;
  final ServerEndpointSpec? relayEndpoint;
  final String? relayError;
  final PublicKeyValidationResult keyResult;

  const ServerConfigValidationResult({
    this.idEndpoint,
    this.idError,
    this.relayEndpoint,
    this.relayError,
    required this.keyResult,
  });

  String? get keyError => keyResult.error;
  bool get isConfigValid =>
      idError == null && relayError == null && keyResult.isValid;
}

class EndpointProbeResult {
  final String serviceName;
  final ServerEndpointSpec endpoint;
  final bool ok;
  final int? latencyMs;
  final String message;
  final String? errorKind;

  const EndpointProbeResult({
    required this.serviceName,
    required this.endpoint,
    required this.ok,
    this.latencyMs,
    required this.message,
    this.errorKind,
  });
}

class ServerProbeSummary {
  final ServerConfigValidationResult validation;
  final EndpointProbeResult? idProbe;
  final EndpointProbeResult? relayProbe;

  const ServerProbeSummary({
    required this.validation,
    this.idProbe,
    this.relayProbe,
  });

  bool get allConnected => (idProbe?.ok ?? false) && (relayProbe?.ok ?? false);
  bool get allValidAndConnected => validation.isConfigValid && allConnected;

  String get headline {
    if (idProbe == null && relayProbe == null) {
      return validation.idError ??
          validation.relayError ??
          validation.keyError ??
          '请先填写服务器配置';
    }
    final parts = <String>[];
    if (idProbe != null) parts.add(idProbe!.message);
    if (relayProbe != null) parts.add(relayProbe!.message);
    return parts.join(' / ');
  }
}

/// Validated auto-provisioned server configuration pulled from DeskLink auth
/// backend. Unlike manual editing, `relayServer == ""` represents explicit
/// dynamic relay dispatch by `hbbs` rather than host-derived `:21117`.
class AutoServerConfig {
  final String idServer;
  final String relayServer;
  final String key;
  final String apiServer;
  final bool explicitEmptyRelay;
  final int? updatedAt;

  const AutoServerConfig({
    required this.idServer,
    required this.relayServer,
    required this.key,
    required this.apiServer,
    required this.explicitEmptyRelay,
    this.updatedAt,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id_server': idServer,
        'relay_server': relayServer,
        'key': key,
        'api_server': apiServer,
        'explicit_empty_relay': explicitEmptyRelay,
        if (updatedAt != null) 'updated_at': updatedAt,
      };

  /// Validates and constructs an [AutoServerConfig] from a JSON payload.
  /// Throws [FormatException] with an explicit Chinese message if invalid.
  factory AutoServerConfig.fromJson(Map<String, dynamic> json) {
    final result = ServerConfigValidator.validateAutoConfigPayload(json);
    if (!result.isValid || result.config == null) {
      throw FormatException(result.error ?? '服务器配置校验失败');
    }
    return result.config!;
  }

  Map<String, String> toRustDeskOptions() => <String, String>{
        'custom-rendezvous-server': idServer,
        'relay-server': relayServer,
        'key': key,
        'api-server': apiServer,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AutoServerConfig &&
          runtimeType == other.runtimeType &&
          idServer == other.idServer &&
          relayServer == other.relayServer &&
          key == other.key &&
          apiServer == other.apiServer &&
          explicitEmptyRelay == other.explicitEmptyRelay &&
          updatedAt == other.updatedAt;

  @override
  int get hashCode => Object.hash(
        idServer,
        relayServer,
        key,
        apiServer,
        explicitEmptyRelay,
        updatedAt,
      );
}

class AutoConfigValidationResult {
  final AutoServerConfig? config;
  final ServerEndpointSpec? idEndpoint;
  final String? idError;
  final ServerEndpointSpec? relayEndpoint;
  final String? relayError;
  final PublicKeyValidationResult? keyResult;
  final String? apiError;
  final String? error;
  final List<String> errors;

  const AutoConfigValidationResult({
    this.config,
    this.idEndpoint,
    this.idError,
    this.relayEndpoint,
    this.relayError,
    this.keyResult,
    this.apiError,
    this.error,
    this.errors = const <String>[],
  });

  String? get keyError => keyResult?.error;
  bool get isValid => config != null && error == null && errors.isEmpty;
  bool get isConfigValid => isValid;
}

class AutoConfigProbeSummary {
  final AutoServerConfig config;
  final AutoConfigValidationResult validation;
  final EndpointProbeResult? idProbe;
  final EndpointProbeResult? relayProbe;
  final String relayStatusLabel;

  const AutoConfigProbeSummary({
    required this.config,
    required this.validation,
    this.idProbe,
    this.relayProbe,
    required this.relayStatusLabel,
  });

  bool get isRelayDeferredToIdServer => config.explicitEmptyRelay;

  bool get allConnected =>
      (idProbe?.ok ?? false) &&
      (config.explicitEmptyRelay || (relayProbe?.ok ?? false));

  bool get allValidAndConnected => validation.isValid && allConnected;

  String get headline {
    if (!validation.isValid) {
      return validation.error ?? '服务器配置无效';
    }
    final parts = <String>[];
    if (idProbe != null) parts.add(idProbe!.message);
    parts.add(relayProbe?.message ?? relayStatusLabel);
    return parts.join(' / ');
  }
}

/// Pure-Dart validation helpers for self-hosted `hbbs` / `hbbr` server settings.
class ServerConfigValidator {
  ServerConfigValidator._();

  static final RegExp _schemeRegex = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://');
  static final RegExp _whitespaceRegex = RegExp(r'\s');

  static EndpointParseResult parseServerEndpoint(
    String raw, {
    required int defaultPort,
    required String label,
  }) {
    var input = raw.trim();
    while (input.endsWith('/')) {
      input = input.substring(0, input.length - 1);
    }
    if (input.isEmpty) {
      return EndpointParseResult(
        error: '请填写$label地址（域名或 IP，默认端口 $defaultPort）',
      );
    }
    if (_schemeRegex.hasMatch(input)) {
      return EndpointParseResult(
        error: '$label无需协议前缀（请去掉 http:// 或 tcp://，仅填主机或 主机:端口）',
      );
    }
    if (_whitespaceRegex.hasMatch(input) || input.contains('/')) {
      return EndpointParseResult(
        error: '$label格式无效：不能包含空格或路径',
      );
    }

    String host;
    int port = defaultPort;

    if (input.startsWith('[')) {
      final closeIdx = input.indexOf(']');
      if (closeIdx <= 1) {
        return EndpointParseResult(error: '$label IPv6 方括号格式无效');
      }
      host = input.substring(1, closeIdx);
      final rest = input.substring(closeIdx + 1);
      if (rest.isNotEmpty) {
        if (!rest.startsWith(':')) {
          return EndpointParseResult(error: '$label端口格式无效');
        }
        final parsedPort = _parsePort(rest.substring(1), label);
        if (parsedPort == null) {
          return EndpointParseResult(
            error: '$label端口无效：须为 1-65535 之间的整数',
          );
        }
        port = parsedPort;
      }
    } else {
      final firstColon = input.indexOf(':');
      final lastColon = input.lastIndexOf(':');
      if (firstColon != -1 && firstColon == lastColon) {
        host = input.substring(0, firstColon);
        final portStr = input.substring(firstColon + 1);
        final parsedPort = _parsePort(portStr, label);
        if (parsedPort == null) {
          return EndpointParseResult(
            error: '$label端口无效：须为 1-65535 之间的整数',
          );
        }
        port = parsedPort;
      } else {
        // Bare hostname/IPv4 or bare IPv6 (multiple colons without brackets)
        host = input;
      }
    }

    if (host.isEmpty) {
      return EndpointParseResult(error: '$label主机名不能为空');
    }

    return EndpointParseResult(
      endpoint: ServerEndpointSpec(host: host, port: port),
    );
  }

  static int? _parsePort(String rawPort, String label) {
    if (rawPort.isEmpty) return null;
    final port = int.tryParse(rawPort);
    if (port == null || port < 1 || port > 65535) return null;
    return port;
  }

  /// Validates a RustDesk `hbbs` `id_ed25519.pub` Base64 public key.
  /// Must decode to exactly 32 bytes.
  static PublicKeyValidationResult validatePublicKey(String rawKey) {
    final trimmed = rawKey.trim();
    if (trimmed.isEmpty) {
      return const PublicKeyValidationResult(
        isValid: false,
        error: '未填写 Key 公钥：请填写服务端 id_ed25519.pub 中的 Base64 公钥（解码须为 32 字节）',
      );
    }
    if (_whitespaceRegex.hasMatch(trimmed)) {
      return const PublicKeyValidationResult(
        isValid: false,
        error: 'Key 公钥包含空白或换行字符，请重新完整复制 id_ed25519.pub',
      );
    }
    try {
      final bytes = base64.decode(trimmed);
      if (bytes.length != kEd25519PublicKeyBytes) {
        return PublicKeyValidationResult(
          isValid: false,
          byteLength: bytes.length,
          error:
              'Key 公钥长度错误：解码后为 ${bytes.length} 字节，Ed25519 公钥必须为 32 字节',
        );
      }
      return PublicKeyValidationResult(
        isValid: true,
        byteLength: bytes.length,
      );
    } on FormatException {
      return const PublicKeyValidationResult(
        isValid: false,
        error: 'Key 公钥格式无效：不是合法的 Base64 字符串（请核对 id_ed25519.pub）',
      );
    }
  }

  static ServerConfigValidationResult validateConfig({
    required String idServer,
    required String relayServer,
    required String key,
  }) {
    final idRes = parseServerEndpoint(
      idServer,
      defaultPort: kDefaultIdServerPort,
      label: DeskLinkLabels.idServerLabel,
    );

    ServerEndpointSpec? relayEndpoint;
    String? relayError;
    if (relayServer.trim().isEmpty) {
      if (idRes.endpoint != null) {
        relayEndpoint = ServerEndpointSpec(
          host: idRes.endpoint!.host,
          port: kDefaultRelayServerPort,
          autoDerived: true,
        );
      } else {
        relayError = 'ID 服务器有效后将自动推导中继服务器 (端口 $kDefaultRelayServerPort)';
      }
    } else {
      final relayRes = parseServerEndpoint(
        relayServer,
        defaultPort: kDefaultRelayServerPort,
        label: DeskLinkLabels.relayServerLabel,
      );
      relayEndpoint = relayRes.endpoint;
      relayError = relayRes.error;
    }

    final keyRes = validatePublicKey(key);

    return ServerConfigValidationResult(
      idEndpoint: idRes.endpoint,
      idError: idRes.error,
      relayEndpoint: relayEndpoint,
      relayError: relayError,
      keyResult: keyRes,
    );
  }

  static String _stripTrailingSlashes(String value) {
    var out = value;
    while (out.endsWith('/')) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }

  /// Strictly validates an auto-provisioned server config payload from the
  /// auth backend. Missing/null/non-String fields fail before any parsing or
  /// trimming; missing/null `relay_server` is NEVER auto-derived to `:21117`.
  static AutoConfigValidationResult validateAutoConfigPayload(
    Map<String, dynamic> json,
  ) {
    final errors = <String>[];

    String? readRequiredString(String fieldName, String displayName) {
      if (!json.containsKey(fieldName)) {
        errors.add('服务端下发配置缺少必需字段 $fieldName（$displayName）');
        return null;
      }
      final raw = json[fieldName];
      if (raw == null) {
        errors.add('服务端下发配置字段 $fieldName（$displayName）不能为 null');
        return null;
      }
      if (raw is! String) {
        errors.add('服务端下发配置字段 $fieldName（$displayName）类型无效，必须为字符串');
        return null;
      }
      return raw;
    }

    final rawId = readRequiredString('id_server', DeskLinkLabels.idServerLabel);
    final rawRelay =
        readRequiredString('relay_server', DeskLinkLabels.relayServerLabel);
    final rawKey = readRequiredString('key', DeskLinkLabels.keyLabel);
    final rawApi =
        readRequiredString('api_server', DeskLinkLabels.apiServerLabel);

    ServerEndpointSpec? idEndpoint;
    String? idError;
    if (rawId != null) {
      final idRes = parseServerEndpoint(
        rawId,
        defaultPort: kDefaultIdServerPort,
        label: DeskLinkLabels.idServerLabel,
      );
      idEndpoint = idRes.endpoint;
      idError = idRes.error;
      if (idError != null) {
        errors.add(idError);
      }
    } else {
      idError = '服务端下发配置缺少有效的 id_server 字段';
    }

    ServerEndpointSpec? relayEndpoint;
    String? relayError;
    var explicitEmptyRelay = false;
    var normalizedRelay = '';
    if (rawRelay != null) {
      final trimmedRelay = rawRelay.trim();
      if (trimmedRelay.isEmpty) {
        // Explicit empty string means relay is dynamically dispatched by hbbs.
        explicitEmptyRelay = true;
        normalizedRelay = '';
        relayEndpoint = null;
      } else {
        final relayRes = parseServerEndpoint(
          trimmedRelay,
          defaultPort: kDefaultRelayServerPort,
          label: DeskLinkLabels.relayServerLabel,
        );
        relayEndpoint = relayRes.endpoint;
        relayError = relayRes.error;
        if (relayError != null) {
          errors.add(relayError);
        } else {
          normalizedRelay = _stripTrailingSlashes(trimmedRelay);
        }
      }
    } else {
      relayError = '服务端下发配置缺少有效的 relay_server 字段（禁止自动推导中继地址）';
    }

    PublicKeyValidationResult? keyResult;
    if (rawKey != null) {
      keyResult = validatePublicKey(rawKey);
      if (!keyResult.isValid && keyResult.error != null) {
        errors.add(keyResult.error!);
      }
    }

    String? apiError;
    if (rawApi != null) {
      if (rawApi.trim().isNotEmpty) {
        apiError = '服务端下发配置无效：api_server 必须为空字符串 ""';
        errors.add(apiError);
      }
    } else {
      apiError = '服务端下发配置缺少有效的 api_server 字段';
    }

    if (errors.isNotEmpty ||
        rawId == null ||
        rawRelay == null ||
        rawKey == null ||
        rawApi == null ||
        idEndpoint == null ||
        keyResult == null ||
        !keyResult.isValid) {
      return AutoConfigValidationResult(
        config: null,
        idEndpoint: idEndpoint,
        idError: idError,
        relayEndpoint: relayEndpoint,
        relayError: relayError,
        keyResult: keyResult,
        apiError: apiError,
        error: errors.isNotEmpty ? errors.first : '服务端下发配置校验失败',
        errors: List<String>.unmodifiable(errors),
      );
    }

    int? updatedAt;
    final rawUpdatedAt = json['updated_at'];
    if (rawUpdatedAt is int) {
      updatedAt = rawUpdatedAt;
    } else if (rawUpdatedAt is num) {
      updatedAt = rawUpdatedAt.toInt();
    } else if (rawUpdatedAt is String) {
      updatedAt = int.tryParse(rawUpdatedAt.trim());
    }

    return AutoConfigValidationResult(
      config: AutoServerConfig(
        idServer: _stripTrailingSlashes(rawId.trim()),
        relayServer: normalizedRelay,
        key: rawKey.trim(),
        apiServer: '',
        explicitEmptyRelay: explicitEmptyRelay,
        updatedAt: updatedAt,
      ),
      idEndpoint: idEndpoint,
      idError: null,
      relayEndpoint: relayEndpoint,
      relayError: null,
      keyResult: keyResult,
      apiError: null,
      error: null,
      errors: const <String>[],
    );
  }
}

/// Real async TCP connectivity prober for `hbbs` (21116) and `hbbr` (21117).
class ServerConfigTester {
  ServerConfigTester._();

  static Future<void> defaultTcpSocketProbe(
    String host,
    int port, {
    Duration timeout = kDefaultServerProbeTimeout,
  }) async {
    final socket = await Socket.connect(host, port, timeout: timeout);
    try {
      await socket.close();
    } catch (_) {
      // Ignore close errors after confirming TCP handshake succeeded.
    } finally {
      socket.destroy();
    }
  }

  static ({String kind, String message}) classifyError(Object error) {
    if (error is TimeoutException) {
      return (
        kind: 'timeout',
        message: '连接超时：请检查服务器安全组 TCP/UDP 21115-21117',
      );
    }
    if (error is SocketException) {
      final osCode = error.osError?.errorCode;
      final combined =
          '${error.message} ${error.osError?.message ?? ''}'.toLowerCase();

      if (combined.contains('failed host lookup') ||
          combined.contains('no address associated') ||
          combined.contains('name or service not known') ||
          combined.contains('temporary failure in name resolution') ||
          combined.contains('nodename nor servname') ||
          combined.contains('getaddrinfo') ||
          osCode == 7 ||
          osCode == 11001 ||
          osCode == 11004) {
        return (
          kind: 'dns',
          message: 'DNS 无法解析：请检查域名拼写或服务器 DNS 解析',
        );
      }
      if (combined.contains('timed out') ||
          combined.contains('timeout') ||
          osCode == 60 ||
          osCode == 110 ||
          osCode == 121 ||
          osCode == 10060) {
        return (
          kind: 'timeout',
          message: '连接超时：请检查服务器安全组 TCP/UDP 21115-21117',
        );
      }
      if (combined.contains('connection refused') ||
          combined.contains('actively refused') ||
          osCode == 61 ||
          osCode == 111 ||
          osCode == 1225 ||
          osCode == 10061) {
        return (
          kind: 'refused',
          message: '连接被拒绝：主机可达但端口未监听（请确认 hbbs/hbbr 服务已启动）',
        );
      }
      if (combined.contains('network is unreachable') ||
          combined.contains('no route to host') ||
          combined.contains('host is down') ||
          osCode == 101 ||
          osCode == 113 ||
          osCode == 10051 ||
          osCode == 10065) {
        return (
          kind: 'network',
          message: '网络不可达：请检查本地网络或服务端路由/防火墙',
        );
      }
      return (
        kind: 'network',
        message: '连接失败：${error.message}',
      );
    }

    final text = error.toString().toLowerCase();
    if (text.contains('timeout') || text.contains('timed out')) {
      return (
        kind: 'timeout',
        message: '连接超时：请检查服务器安全组 TCP/UDP 21115-21117',
      );
    }
    return (
      kind: 'network',
      message: '连接失败：$error',
    );
  }

  static Future<EndpointProbeResult> probeEndpoint({
    required String serviceName,
    required ServerEndpointSpec endpoint,
    Duration timeout = kDefaultServerProbeTimeout,
    TcpSocketProbe? socketProbe,
    Stopwatch Function()? stopwatchFactory,
  }) async {
    final probe = socketProbe ?? defaultTcpSocketProbe;
    final sw = (stopwatchFactory ?? () => Stopwatch())();
    sw.start();
    try {
      await probe(endpoint.host, endpoint.port, timeout: timeout)
          .timeout(timeout);
      sw.stop();
      final ms = sw.elapsedMilliseconds;
      return EndpointProbeResult(
        serviceName: serviceName,
        endpoint: endpoint,
        ok: true,
        latencyMs: ms,
        message: '$serviceName连通 (${ms}ms)',
      );
    } catch (e) {
      sw.stop();
      final classified = classifyError(e);
      return EndpointProbeResult(
        serviceName: serviceName,
        endpoint: endpoint,
        ok: false,
        latencyMs: null,
        errorKind: classified.kind,
        message: '$serviceName${classified.message}',
      );
    }
  }

  static Future<ServerProbeSummary> testConnection({
    required String idServer,
    required String relayServer,
    required String key,
    Duration timeout = kDefaultServerProbeTimeout,
    TcpSocketProbe? socketProbe,
    Stopwatch Function()? stopwatchFactory,
  }) async {
    final validation = ServerConfigValidator.validateConfig(
      idServer: idServer,
      relayServer: relayServer,
      key: key,
    );

    final idFuture = validation.idEndpoint != null
        ? probeEndpoint(
            serviceName: 'ID 服务',
            endpoint: validation.idEndpoint!,
            timeout: timeout,
            socketProbe: socketProbe,
            stopwatchFactory: stopwatchFactory,
          )
        : Future<EndpointProbeResult?>.value(null);

    final relayFuture = validation.relayEndpoint != null
        ? probeEndpoint(
            serviceName: '中继服务',
            endpoint: validation.relayEndpoint!,
            timeout: timeout,
            socketProbe: socketProbe,
            stopwatchFactory: stopwatchFactory,
          )
        : Future<EndpointProbeResult?>.value(null);

    final results = await Future.wait([idFuture, relayFuture]);

    return ServerProbeSummary(
      validation: validation,
      idProbe: results[0],
      relayProbe: results[1],
    );
  }

  /// Probes an [AutoServerConfig]. Probes `idEndpoint`, and probes
  /// `relayEndpoint` only when `!cfg.explicitEmptyRelay`; otherwise marks relay
  /// as `交给 ID 服务器下发` without guessing port 21117.
  static Future<AutoConfigProbeSummary> testAutoConfig(
    AutoServerConfig cfg, {
    Duration timeout = kDefaultServerProbeTimeout,
    TcpSocketProbe? socketProbe,
    Stopwatch Function()? stopwatchFactory,
  }) async {
    if (!cfg.explicitEmptyRelay && cfg.relayServer.trim().isEmpty) {
      const msg = '中继服务器为空但未标记 explicitEmptyRelay';
      return AutoConfigProbeSummary(
        config: cfg,
        validation: const AutoConfigValidationResult(
          relayError: msg,
          error: msg,
          errors: <String>[msg],
        ),
        relayStatusLabel: msg,
      );
    }

    final validation =
        ServerConfigValidator.validateAutoConfigPayload(cfg.toJson());
    final effectiveCfg = validation.config ?? cfg;

    if (!validation.isValid || validation.idEndpoint == null) {
      return AutoConfigProbeSummary(
        config: effectiveCfg,
        validation: validation,
        idProbe: null,
        relayProbe: null,
        relayStatusLabel: effectiveCfg.explicitEmptyRelay
            ? '中继服务：交给 ID 服务器下发'
            : (validation.relayError ?? '中继服务配置无效'),
      );
    }

    final idFuture = probeEndpoint(
      serviceName: 'ID 服务',
      endpoint: validation.idEndpoint!,
      timeout: timeout,
      socketProbe: socketProbe,
      stopwatchFactory: stopwatchFactory,
    );

    if (effectiveCfg.explicitEmptyRelay || validation.relayEndpoint == null) {
      final idProbe = await idFuture;
      return AutoConfigProbeSummary(
        config: effectiveCfg,
        validation: validation,
        idProbe: idProbe,
        relayProbe: null,
        relayStatusLabel: '中继服务：交给 ID 服务器下发',
      );
    }

    final relayFuture = probeEndpoint(
      serviceName: '中继服务',
      endpoint: validation.relayEndpoint!,
      timeout: timeout,
      socketProbe: socketProbe,
      stopwatchFactory: stopwatchFactory,
    );

    final results = await Future.wait([idFuture, relayFuture]);
    return AutoConfigProbeSummary(
      config: effectiveCfg,
      validation: validation,
      idProbe: results[0],
      relayProbe: results[1],
      relayStatusLabel: results[1].message,
    );
  }
}

/// Interactive self-hosted server validation & TCP test panel embedded inside
/// the shared `showServerSettingsWithValue` dialog (Desktop + Mobile).
class ServerConfigTestSection extends StatefulWidget {
  final TextEditingController idController;
  final TextEditingController relayController;
  final TextEditingController keyController;
  final void Function(String? idError, String? relayError)? onValidationError;
  final TcpSocketProbe? socketProbe;

  const ServerConfigTestSection({
    Key? key,
    required this.idController,
    required this.relayController,
    required this.keyController,
    this.onValidationError,
    this.socketProbe,
  }) : super(key: key);

  @override
  State<ServerConfigTestSection> createState() =>
      _ServerConfigTestSectionState();
}

class _ServerConfigTestSectionState extends State<ServerConfigTestSection> {
  bool _testing = false;
  ServerProbeSummary? _summary;
  late final VoidCallback _listener;

  @override
  void initState() {
    super.initState();
    _listener = () {
      if (mounted) {
        setState(() {});
      }
    };
    widget.idController.addListener(_listener);
    widget.relayController.addListener(_listener);
    widget.keyController.addListener(_listener);
  }

  @override
  void dispose() {
    widget.idController.removeListener(_listener);
    widget.relayController.removeListener(_listener);
    widget.keyController.removeListener(_listener);
    super.dispose();
  }

  Future<void> _runTest() async {
    if (_testing) return;
    if (kIsWeb) {
      final validation = ServerConfigValidator.validateConfig(
        idServer: widget.idController.text,
        relayServer: widget.relayController.text,
        key: widget.keyController.text,
      );
      widget.onValidationError?.call(validation.idError, validation.relayError);
      setState(() {
        _summary = ServerProbeSummary(validation: validation);
      });
      return;
    }

    setState(() {
      _testing = true;
    });

    final summary = await ServerConfigTester.testConnection(
      idServer: widget.idController.text,
      relayServer: widget.relayController.text,
      key: widget.keyController.text,
      socketProbe: widget.socketProbe,
    );

    widget.onValidationError?.call(
      summary.validation.idError,
      summary.validation.relayError,
    );

    if (mounted) {
      setState(() {
        _testing = false;
        _summary = summary;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final idRaw = widget.idController.text.trim();
    final relayRaw = widget.relayController.text.trim();
    final preview = ServerConfigValidator.validateConfig(
      idServer: idRaw,
      relayServer: relayRaw,
      key: widget.keyController.text,
    );

    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: DeskLinkTheme.cardDecoration(
        context,
        backgroundColorOverride: DeskLinkTheme.surfaceColor(context),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.network_check_rounded,
                  size: 16, color: DeskLinkTheme.brandCyan),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '连通性与公钥校验',
                  style: DeskLinkTheme.sectionTitleStyle(context),
                ),
              ),
              SizedBox(
                height: 30,
                child: OutlinedButton.icon(
                  onPressed: _testing ? null : _runTest,
                  icon: _testing
                      ? const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.bolt_rounded, size: 15),
                  label: Text(
                    _testing
                        ? DeskLinkLabels.testingConnection
                        : DeskLinkLabels.testConnection,
                    style: const TextStyle(fontSize: 12),
                  ),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
              ),
            ],
          ),
          if (relayRaw.isEmpty && preview.relayEndpoint != null) ...[
            const SizedBox(height: 6),
            Text(
              '中继服务器留空将自动使用 ${preview.relayEndpoint!.formatted}',
              style: TextStyle(
                fontSize: 11.5,
                color: DeskLinkTheme.textMuted(context),
              ),
            ),
          ],
          if (_summary != null) ...[
            const SizedBox(height: 8),
            _buildResultRows(context, _summary!),
          ],
        ],
      ),
    );
  }

  Widget _buildResultRows(BuildContext context, ServerProbeSummary summary) {
    final items = <Widget>[];
    final val = summary.validation;

    if (summary.idProbe != null) {
      items.add(_probeRow(
        context,
        ok: summary.idProbe!.ok,
        text:
            '${summary.idProbe!.message} [${summary.idProbe!.endpoint.formatted}]',
      ));
    } else if (val.idError != null) {
      items.add(_probeRow(context, ok: false, text: val.idError!));
    }

    if (summary.relayProbe != null) {
      final derivedHint =
          summary.relayProbe!.endpoint.autoDerived ? ' (自动推导)' : '';
      items.add(_probeRow(
        context,
        ok: summary.relayProbe!.ok,
        text:
            '${summary.relayProbe!.message} [${summary.relayProbe!.endpoint.formatted}$derivedHint]',
      ));
    } else if (val.relayError != null) {
      items.add(_probeRow(context, ok: false, text: val.relayError!));
    }

    if (kIsWeb && val.idError == null && val.relayError == null) {
      items.add(_probeRow(
        context,
        ok: true,
        text: 'Web 端不支持原生 TCP 探测，格式校验通过',
      ));
    }

    items.add(_probeRow(
      context,
      ok: val.keyResult.isValid,
      text: val.keyResult.isValid
          ? 'Key 公钥有效 (Ed25519 ${val.keyResult.byteLength} 字节)'
          : (val.keyResult.error ?? 'Key 公钥无效'),
    ));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: items
          .map((w) => Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: w,
              ))
          .toList(),
    );
  }

  Widget _probeRow(
    BuildContext context, {
    required bool ok,
    required String text,
  }) {
    final color = ok ? DeskLinkTheme.readyColor : DeskLinkTheme.dangerColor;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1.5),
          child: Icon(
            ok ? Icons.check_circle_rounded : Icons.error_rounded,
            size: 14,
            color: color,
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12,
              color: color,
              fontWeight: ok ? FontWeight.w500 : FontWeight.w600,
              height: 1.3,
            ),
          ),
        ),
      ],
    );
  }
}
