import 'dart:io';

import 'desklink_build_config.dart';

/// Compile-time auth server base URL override (`--dart-define=DESKLINK_AUTH_BASE_URL=...`).
const String kDeskLinkAuthBaseUrl = DeskLinkBuildConfig.authBaseUrl;

/// Compile-time opt-in for accepting self-signed TLS certificates ONLY on
/// loopback hosts (`127.0.0.1`, `localhost`, `::1`).
const bool kDeskLinkAllowLocalSelfSignedTls = bool.fromEnvironment(
  'DESKLINK_ALLOW_LOCAL_SELF_SIGNED_TLS',
  defaultValue: false,
);

/// Thrown when the configured DeskLink auth server URL violates transport policy.
class DeskLinkAuthConfigException implements Exception {
  final String message;

  const DeskLinkAuthConfigException(this.message);

  @override
  String toString() => 'DeskLinkAuthConfigException: $message';
}

/// Transport and endpoint policy for DeskLink's private auth backend.
class DeskLinkAuthConfig {
  final Uri baseUri;
  final bool allowLocalSelfSignedTls;
  final Duration requestTimeout;

  DeskLinkAuthConfig._({
    required this.baseUri,
    required this.allowLocalSelfSignedTls,
    required this.requestTimeout,
  });

  /// Builds a validated [DeskLinkAuthConfig], defaulting to compile-time
  /// `--dart-define` values.
  factory DeskLinkAuthConfig.fromEnvironment({
    String? baseUrl,
    bool? allowLocalSelfSignedTls,
    Duration requestTimeout = const Duration(seconds: 15),
  }) {
    final normalizedUri = validateBaseUrl(baseUrl ?? kDeskLinkAuthBaseUrl);
    return DeskLinkAuthConfig._(
      baseUri: normalizedUri,
      allowLocalSelfSignedTls:
          allowLocalSelfSignedTls ?? kDeskLinkAllowLocalSelfSignedTls,
      requestTimeout: requestTimeout,
    );
  }

  /// Normalizes a hostname and returns true only for loopback hosts
  /// (`127.0.0.1`, `localhost`, `::1`).
  static bool isLoopbackHost(String host) {
    var normalized = host.trim().toLowerCase();
    if (normalized.startsWith('[') && normalized.endsWith(']')) {
      normalized = normalized.substring(1, normalized.length - 1);
    }
    while (normalized.endsWith('.')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized == '127.0.0.1' ||
        normalized == 'localhost' ||
        normalized == '::1';
  }

  /// Validates [rawUrl] and enforces `https://` for any non-loopback host.
  static Uri validateBaseUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      throw const DeskLinkAuthConfigException('认证服务器地址不能为空');
    }

    final parsed = Uri.tryParse(trimmed);
    if (parsed == null || !parsed.hasScheme || parsed.host.trim().isEmpty) {
      throw DeskLinkAuthConfigException('认证服务器地址格式无效：$trimmed');
    }
    if (parsed.userInfo.isNotEmpty) {
      throw const DeskLinkAuthConfigException('认证服务器地址不能包含用户名或密码');
    }
    if (parsed.hasQuery || parsed.hasFragment) {
      throw const DeskLinkAuthConfigException('认证服务器基础地址不能包含查询参数或片段');
    }

    final scheme = parsed.scheme.toLowerCase();
    if (scheme != 'https' && scheme != 'http') {
      throw DeskLinkAuthConfigException(
        '认证服务器仅支持 https://（本机回环调试允许 http://）：$trimmed',
      );
    }
    if (scheme == 'http' && !isLoopbackHost(parsed.host)) {
      throw DeskLinkAuthConfigException(
        '非本机认证服务器必须使用 https:// 协议：$trimmed',
      );
    }

    var normalizedPath = parsed.path;
    while (normalizedPath.endsWith('/')) {
      normalizedPath = normalizedPath.substring(0, normalizedPath.length - 1);
    }

    return Uri(
      scheme: scheme,
      host: parsed.host,
      port: parsed.hasPort ? parsed.port : null,
      path: normalizedPath,
    );
  }

  /// Evaluates whether a bad/self-signed TLS certificate may be accepted.
  /// Returns true ONLY when [allowLocalSelfSignedTls] is true AND [host] is loopback.
  static bool shouldAcceptBadCertificate({
    required String host,
    required bool allowLocalSelfSignedTls,
  }) {
    return allowLocalSelfSignedTls && isLoopbackHost(host);
  }

  /// Creates an [HttpClient] whose `badCertificateCallback` strictly enforces
  /// loopback-only self-signed certificate opt-in.
  static HttpClient createHttpClient({
    bool? allowLocalSelfSignedTls,
    Duration connectionTimeout = const Duration(seconds: 10),
  }) {
    final allowSelfSigned =
        allowLocalSelfSignedTls ?? kDeskLinkAllowLocalSelfSignedTls;
    final client = HttpClient()..connectionTimeout = connectionTimeout;
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) {
      return shouldAcceptBadCertificate(
        host: host,
        allowLocalSelfSignedTls: allowSelfSigned,
      );
    };
    return client;
  }

  /// Creates a fresh [HttpClient] bound to this config's TLS policy.
  HttpClient newHttpClient({
    Duration connectionTimeout = const Duration(seconds: 10),
  }) {
    return createHttpClient(
      allowLocalSelfSignedTls: allowLocalSelfSignedTls,
      connectionTimeout: connectionTimeout,
    );
  }

  /// Resolves an API endpoint path (e.g., `/api/v1/auth/login`) against [baseUri].
  Uri resolveEndpoint(String path) {
    final cleanPath = path.startsWith('/') ? path : '/$path';
    final basePath = baseUri.path;
    return baseUri.replace(path: '$basePath$cleanPath');
  }
}
