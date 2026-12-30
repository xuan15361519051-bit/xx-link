import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'desklink_auth_config.dart';
import 'desklink_tailscale.dart';
import 'server_config_tester.dart';

/// Authenticated DeskLink account summary.
class DeskLinkAuthUser {
  final String id;
  final String username;

  const DeskLinkAuthUser({
    required this.id,
    required this.username,
  });

  factory DeskLinkAuthUser.fromJson(Map<String, dynamic> json) {
    final rawId = json['id'];
    final rawUsername = json['username'];
    final id = rawId == null ? '' : rawId.toString().trim();
    final username = rawUsername is String ? rawUsername.trim() : '';
    if (id.isEmpty || username.isEmpty) {
      throw const FormatException('用户信息缺少有效的 id 或 username');
    }
    return DeskLinkAuthUser(id: id, username: username);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'username': username,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DeskLinkAuthUser &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          username == other.username;

  @override
  int get hashCode => Object.hash(id, username);
}

/// Device bound to the authenticated DeskLink account.
class DeskLinkDeviceInfo {
  final String peerId;
  final String hostname;
  final String alias;
  final String os;
  final bool online;
  final int lastSeenAt;
  final bool unattendedEnabled;
  final int boundAt;
  final String tailscaleIp;
  final String wallpaperB64;
  final String wallpaperRevision;

  const DeskLinkDeviceInfo({
    required this.peerId,
    required this.hostname,
    required this.alias,
    required this.os,
    required this.online,
    required this.lastSeenAt,
    required this.unattendedEnabled,
    required this.boundAt,
    this.tailscaleIp = '',
    this.wallpaperB64 = '',
    this.wallpaperRevision = '',
  });

  bool get hasTailscaleIp => isDeskLinkTailscaleIpv4(tailscaleIp);
  bool get hasWallpaper => wallpaperB64.trim().isNotEmpty;

  String get displayName {
    final trimmedAlias = alias.trim();
    if (trimmedAlias.isNotEmpty) return trimmedAlias;
    final trimmedHost = hostname.trim();
    if (trimmedHost.isNotEmpty) return trimmedHost;
    return peerId;
  }

  DeskLinkDeviceInfo copyWith({
    String? peerId,
    String? hostname,
    String? alias,
    String? os,
    bool? online,
    int? lastSeenAt,
    bool? unattendedEnabled,
    int? boundAt,
    String? tailscaleIp,
    String? wallpaperB64,
  }) {
    return DeskLinkDeviceInfo(
      peerId: peerId ?? this.peerId,
      hostname: hostname ?? this.hostname,
      alias: alias ?? this.alias,
      os: os ?? this.os,
      online: online ?? this.online,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      unattendedEnabled: unattendedEnabled ?? this.unattendedEnabled,
      boundAt: boundAt ?? this.boundAt,
      tailscaleIp: tailscaleIp ?? this.tailscaleIp,
      wallpaperB64: wallpaperB64 ?? this.wallpaperB64,
      wallpaperRevision: wallpaperRevision,
    );
  }

  factory DeskLinkDeviceInfo.fromJson(Map<String, dynamic> json) {
    final rawPeerId = json['peer_id'];
    final peerId = rawPeerId is String ? rawPeerId.trim() : '';
    if (peerId.isEmpty) {
      throw const FormatException('设备信息缺少有效的 peer_id');
    }

    bool parseBool(dynamic value) {
      if (value is bool) return value;
      if (value is num) return value != 0;
      if (value is String) {
        final lower = value.trim().toLowerCase();
        return lower == 'true' || lower == '1' || lower == 'y';
      }
      return false;
    }

    int parseEpoch(dynamic value) {
      if (value is int) return value;
      if (value is num) return value.toInt();
      if (value is String) return int.tryParse(value.trim()) ?? 0;
      return 0;
    }

    String readString(String key) {
      final value = json[key];
      return value is String ? value : '';
    }

    return DeskLinkDeviceInfo(
      peerId: peerId,
      hostname: readString('hostname'),
      alias: readString('alias'),
      os: readString('os'),
      online: parseBool(json['online']),
      lastSeenAt: parseEpoch(json['last_seen_at']),
      unattendedEnabled: parseBool(json['unattended_enabled']),
      boundAt: parseEpoch(json['bound_at']),
      tailscaleIp: readString('tailscale_ip').trim(),
      wallpaperB64: readString('wallpaper_b64').trim(),
      wallpaperRevision: readString('wallpaper_rev').trim(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'peer_id': peerId,
        'hostname': hostname,
        'alias': alias,
        'os': os,
        'online': online,
        'last_seen_at': lastSeenAt,
        'unattended_enabled': unattendedEnabled,
        'bound_at': boundAt,
        'tailscale_ip': tailscaleIp,
        'wallpaper_b64': wallpaperB64,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DeskLinkDeviceInfo &&
          runtimeType == other.runtimeType &&
          peerId == other.peerId &&
          hostname == other.hostname &&
          alias == other.alias &&
          os == other.os &&
          online == other.online &&
          lastSeenAt == other.lastSeenAt &&
          unattendedEnabled == other.unattendedEnabled &&
          boundAt == other.boundAt &&
          tailscaleIp == other.tailscaleIp &&
          wallpaperB64 == other.wallpaperB64 &&
          wallpaperRevision == other.wallpaperRevision;

  @override
  int get hashCode => Object.hash(
        peerId,
        hostname,
        alias,
        os,
        online,
        lastSeenAt,
        unattendedEnabled,
        boundAt,
        tailscaleIp,
        wallpaperB64,
        wallpaperRevision,
      );
}

class DeskLinkLoginResult {
  final String accessToken;
  final DeskLinkAuthUser user;
  final AutoServerConfig serverConfig;
  final String deviceAccessKey;

  const DeskLinkLoginResult({
    required this.accessToken,
    required this.user,
    required this.serverConfig,
    this.deviceAccessKey = '',
  });

  @override
  String toString() =>
      'DeskLinkLoginResult(user: ${user.username}, idServer: ${serverConfig.idServer})';
}

class DeskLinkBootstrapResult {
  final DeskLinkAuthUser user;
  final AutoServerConfig serverConfig;
  final List<DeskLinkDeviceInfo> devices;
  final String deviceAccessKey;

  const DeskLinkBootstrapResult({
    required this.user,
    required this.serverConfig,
    required this.devices,
    this.deviceAccessKey = '',
  });

  @override
  String toString() =>
      'DeskLinkBootstrapResult(user: ${user.username}, devices: ${devices.length})';
}

/// Structured API/network error from [DeskLinkAccountClient].
/// Never embeds passwords or bearer tokens.
class DeskLinkApiException implements Exception {
  final int? statusCode;
  final String errorCode;
  final String message;

  const DeskLinkApiException({
    this.statusCode,
    required this.errorCode,
    required this.message,
  });

  bool get isUnauthorized => statusCode == 401;
  bool get isForbidden => statusCode == 403;
  bool get isNotFound => statusCode == 404 || errorCode == 'DEVICE_NOT_FOUND';
  bool get isConflict => statusCode == 409;
  bool get isDeviceOwnedByOtherAccount =>
      statusCode == 409 && errorCode == 'DEVICE_OWNED_BY_OTHER_ACCOUNT';
  bool get isInvalidServerConfig => errorCode == 'INVALID_SERVER_CONFIG';
  bool get isNetworkError => statusCode == null;

  @override
  String toString() =>
      'DeskLinkApiException(statusCode: $statusCode, errorCode: $errorCode, message: $message)';
}

class DeskLinkHttpRequest {
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final String? body;
  final Duration timeout;

  const DeskLinkHttpRequest({
    required this.method,
    required this.uri,
    this.headers = const <String, String>{},
    this.body,
    this.timeout = const Duration(seconds: 15),
  });
}

class DeskLinkHttpResponse {
  final int statusCode;
  final Map<String, String> headers;
  final String body;

  const DeskLinkHttpResponse({
    required this.statusCode,
    this.headers = const <String, String>{},
    this.body = '',
  });
}

abstract class DeskLinkHttpTransport {
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request);
  void close() {}
}

/// Default transport backed by `package:http`'s [IOClient] and a `dart:io`
/// [HttpClient] configured by [DeskLinkAuthConfig.createHttpClient].
class IoDeskLinkHttpTransport implements DeskLinkHttpTransport {
  final http.Client _client;
  final bool _ownsClient;

  IoDeskLinkHttpTransport({
    required DeskLinkAuthConfig config,
    http.Client? httpClient,
  })  : _client = httpClient ??
            IOClient(
              config.newHttpClient(),
            ),
        _ownsClient = httpClient == null;

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) async {
    final httpReq = http.Request(request.method, request.uri);
    httpReq.headers.addAll(request.headers);
    if (request.body != null) {
      httpReq.body = request.body!;
    }
    final streamed = await _client.send(httpReq).timeout(request.timeout);
    final resp = await http.Response.fromStream(streamed).timeout(request.timeout);
    return DeskLinkHttpResponse(
      statusCode: resp.statusCode,
      headers: resp.headers,
      body: resp.body,
    );
  }

  @override
  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }
}

/// HTTPS JSON client for DeskLink's private auth & device registry service.
class DeskLinkAccountClient {
  final DeskLinkAuthConfig config;
  final DeskLinkHttpTransport _transport;
  final bool _ownsTransport;

  DeskLinkAccountClient({
    DeskLinkAuthConfig? config,
    String? baseUrl,
    bool? allowLocalSelfSignedTls,
    Duration requestTimeout = const Duration(seconds: 15),
    DeskLinkHttpTransport? transport,
    http.Client? httpClient,
  }) : this._internal(
          config: config ??
              DeskLinkAuthConfig.fromEnvironment(
                baseUrl: baseUrl,
                allowLocalSelfSignedTls: allowLocalSelfSignedTls,
                requestTimeout: requestTimeout,
              ),
          transport: transport,
          httpClient: httpClient,
        );

  DeskLinkAccountClient._internal({
    required this.config,
    DeskLinkHttpTransport? transport,
    http.Client? httpClient,
  })  : _transport = transport ??
            IoDeskLinkHttpTransport(
              config: config,
              httpClient: httpClient,
            ),
        _ownsTransport = transport == null;

  void close() {
    if (_ownsTransport) {
      _transport.close();
    }
  }

  Future<bool> checkHealth() async {
    final json = await _requestJson(
      method: 'GET',
      path: '/api/v1/health',
    );
    return json['ok'] == true;
  }

  Future<DeskLinkLoginResult> login({
    required String username,
    required String password,
    String clientPlatform = '',
    String clientDeviceId = '',
    String clientUuid = '',
  }) async {
    final trimmedUser = username.trim();
    if (trimmedUser.isEmpty || password.isEmpty) {
      throw const DeskLinkApiException(
        statusCode: 400,
        errorCode: 'INVALID_INPUT',
        message: '请输入用户名和密码',
      );
    }

    final json = await _requestJson(
      method: 'POST',
      path: '/api/v1/auth/login',
      body: <String, dynamic>{
        'username': trimmedUser,
        'password': password,
        'client_platform': clientPlatform,
        'client_device_id': clientDeviceId,
        'client_uuid': clientUuid,
      },
      isLoginRequest: true,
    );

    final rawToken = json['access_token'];
    final accessToken = rawToken is String ? rawToken.trim() : '';
    if (accessToken.isEmpty) {
      throw const DeskLinkApiException(
        statusCode: 200,
        errorCode: 'INVALID_RESPONSE',
        message: '登录响应缺少有效的访问令牌',
      );
    }

    final user = _parseUser(json['user']);
    final serverConfig = _validateServerConfigPayload(json['server_config']);
    final rawAccessKey = json['device_access_key'];
    final deviceAccessKey =
        rawAccessKey is String ? rawAccessKey.trim() : '';

    return DeskLinkLoginResult(
      accessToken: accessToken,
      user: user,
      serverConfig: serverConfig,
      deviceAccessKey: deviceAccessKey,
    );
  }

  Future<void> logout(
    String accessToken, {
    Duration? timeout,
  }) async {
    final token = _requireToken(accessToken);
    await _requestJson(
      method: 'POST',
      path: '/api/v1/auth/logout',
      accessToken: token,
      body: const <String, dynamic>{},
      timeout: timeout,
    );
  }

  Future<DeskLinkBootstrapResult> bootstrap(String accessToken) async {
    final token = _requireToken(accessToken);
    final json = await _requestJson(
      method: 'GET',
      path: '/api/v1/bootstrap',
      compactWallpapers: true,
      accessToken: token,
    );

    final user = _parseUser(json['user']);
    final serverConfig = _validateServerConfigPayload(json['server_config']);
    final devices = _parseDevicesList(json['devices']);
    final rawAccessKey = json['device_access_key'];
    final deviceAccessKey =
        rawAccessKey is String ? rawAccessKey.trim() : '';

    return DeskLinkBootstrapResult(
      user: user,
      serverConfig: serverConfig,
      devices: devices,
      deviceAccessKey: deviceAccessKey,
    );
  }

  Future<AutoServerConfig> fetchConfig(String accessToken) async {
    final token = _requireToken(accessToken);
    final json = await _requestJson(
      method: 'GET',
      path: '/api/v1/config',
      accessToken: token,
    );
    return _validateServerConfigPayload(json);
  }

  Future<List<DeskLinkDeviceInfo>> listDevices(String accessToken) async {
    final token = _requireToken(accessToken);
    final json = await _requestJson(
      method: 'GET',
      path: '/api/v1/devices',
      compactWallpapers: true,
      accessToken: token,
    );
    return _parseDevicesList(json['devices']);
  }

  Future<Map<String, String>> fetchWallpapers(
    String accessToken,
    Map<String, String> revisions,
  ) async {
    final json = await _requestJson(
      method: 'POST',
      path: '/api/v1/devices/wallpapers',
      accessToken: _requireToken(accessToken),
      body: {'revisions': revisions},
    );
    final images = json['wallpapers'];
    if (images is! Map) return const {};
    return {
      for (final id in revisions.keys)
        if (images[id] is String && (images[id] as String).length <= 180000)
          id: images[id] as String,
    };
  }

  Future<DeskLinkDeviceInfo?> bindDevice(
    String accessToken, {
    required String peerId,
    required String deviceUuid,
    required String hostname,
    String os = 'windows',
    String alias = '',
    bool unattendedEnabled = false,
    String tailscaleIp = '',
    String? wallpaperB64,
  }) async {
    final token = _requireToken(accessToken);
    final json = await _requestJson(
      method: 'POST',
      path: '/api/v1/devices/bind',
      accessToken: token,
      body: <String, dynamic>{
        'peer_id': peerId,
        'device_uuid': deviceUuid,
        'hostname': hostname,
        'os': os,
        'alias': alias,
        'unattended_enabled': unattendedEnabled,
        'tailscale_ip': tailscaleIp.trim(),
        if (wallpaperB64 != null) 'wallpaper_b64': wallpaperB64,
      },
    );
    return _parseOptionalDevice(json);
  }

  Future<void> unbindDevice(String accessToken, String peerId) async {
    final token = _requireToken(accessToken);
    await _requestJson(
      method: 'POST',
      path: '/api/v1/devices/unbind',
      accessToken: token,
      body: <String, dynamic>{
        'peer_id': peerId,
      },
    );
  }

  Future<DeskLinkDeviceInfo?> updateDeviceAlias(
    String accessToken,
    String peerId,
    String alias,
  ) async {
    final token = _requireToken(accessToken);
    final encodedId = Uri.encodeComponent(peerId.trim());
    final json = await _requestJson(
      method: 'PATCH',
      path: '/api/v1/devices/$encodedId',
      accessToken: token,
      body: <String, dynamic>{
        'alias': alias,
      },
    );
    return _parseOptionalDevice(json);
  }

  Future<DeskLinkDeviceInfo?> sendHeartbeat(
    String accessToken, {
    required String peerId,
    required String deviceUuid,
    required String hostname,
    required bool unattendedEnabled,
    String tailscaleIp = '',
    String? wallpaperB64,
  }) async {
    final token = _requireToken(accessToken);
    final json = await _requestJson(
      method: 'POST',
      path: '/api/v1/devices/heartbeat',
      compactWallpapers: true,
      accessToken: token,
      body: <String, dynamic>{
        'peer_id': peerId,
        'device_uuid': deviceUuid,
        'hostname': hostname,
        'unattended_enabled': unattendedEnabled,
        'tailscale_ip': tailscaleIp.trim(),
        if (wallpaperB64 != null) 'wallpaper_b64': wallpaperB64,
      },
    );
    return _parseOptionalDevice(json);
  }

  Future<void> sendOffline(
    String accessToken,
    String peerId,
    String deviceUuid, {
    Duration? timeout,
  }) async {
    final token = _requireToken(accessToken);
    await _requestJson(
      method: 'POST',
      path: '/api/v1/devices/offline',
      accessToken: token,
      body: <String, dynamic>{
        'peer_id': peerId,
        'device_uuid': deviceUuid,
      },
      timeout: timeout,
    );
  }

  String _requireToken(String accessToken) {
    final trimmed = accessToken.trim();
    if (trimmed.isEmpty) {
      throw const DeskLinkApiException(
        statusCode: 401,
        errorCode: 'UNAUTHORIZED',
        message: '未登录或会话令牌缺失',
      );
    }
    return trimmed;
  }

  DeskLinkAuthUser _parseUser(dynamic raw) {
    if (raw is! Map) {
      throw const DeskLinkApiException(
        statusCode: 200,
        errorCode: 'INVALID_RESPONSE',
        message: '服务端响应缺少有效的用户信息',
      );
    }
    try {
      return DeskLinkAuthUser.fromJson(Map<String, dynamic>.from(raw));
    } on FormatException catch (e) {
      throw DeskLinkApiException(
        statusCode: 200,
        errorCode: 'INVALID_RESPONSE',
        message: e.message,
      );
    }
  }

  AutoServerConfig _validateServerConfigPayload(dynamic raw) {
    if (raw is! Map) {
      throw const DeskLinkApiException(
        statusCode: 200,
        errorCode: 'INVALID_SERVER_CONFIG',
        message: '服务端下发配置缺失或格式错误',
      );
    }
    final result = ServerConfigValidator.validateAutoConfigPayload(
      Map<String, dynamic>.from(raw),
    );
    if (!result.isValid || result.config == null) {
      throw DeskLinkApiException(
        statusCode: 200,
        errorCode: 'INVALID_SERVER_CONFIG',
        message: result.error ?? '服务端下发配置校验失败',
      );
    }
    return result.config!;
  }

  List<DeskLinkDeviceInfo> _parseDevicesList(dynamic raw) {
    if (raw == null) return const <DeskLinkDeviceInfo>[];
    if (raw is! List) {
      throw const DeskLinkApiException(
        statusCode: 200,
        errorCode: 'INVALID_RESPONSE',
        message: '服务端设备列表格式无效',
      );
    }
    final devices = <DeskLinkDeviceInfo>[];
    for (final item in raw) {
      if (item is! Map) {
        throw const DeskLinkApiException(
          statusCode: 200,
          errorCode: 'INVALID_RESPONSE',
          message: '服务端设备列表条目格式无效',
        );
      }
      try {
        devices.add(
          DeskLinkDeviceInfo.fromJson(Map<String, dynamic>.from(item)),
        );
      } on FormatException catch (e) {
        throw DeskLinkApiException(
          statusCode: 200,
          errorCode: 'INVALID_RESPONSE',
          message: e.message,
        );
      }
    }
    return List<DeskLinkDeviceInfo>.unmodifiable(devices);
  }

  DeskLinkDeviceInfo? _parseOptionalDevice(Map<String, dynamic> json) {
    final candidate = json['device'] is Map
        ? Map<String, dynamic>.from(json['device'] as Map)
        : (json.containsKey('peer_id') ? json : null);
    if (candidate == null) return null;
    try {
      return DeskLinkDeviceInfo.fromJson(candidate);
    } on FormatException catch (e) {
      throw DeskLinkApiException(
        statusCode: 200,
        errorCode: 'INVALID_RESPONSE',
        message: e.message,
      );
    }
  }

  Future<Map<String, dynamic>> _requestJson({
    required String method,
    required String path,
    String? accessToken,
    Map<String, dynamic>? body,
    bool isLoginRequest = false,
    bool compactWallpapers = false,
    Duration? timeout,
  }) async {
    final uri = config.resolveEndpoint(path);
    final hostLabel = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
    final headers = <String, String>{
      HttpHeaders.acceptHeader: 'application/json',
      if (compactWallpapers) 'X-DeskLink-Wallpapers': 'revisions',
      if (body != null)
        HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
      if (accessToken != null && accessToken.isNotEmpty)
        HttpHeaders.authorizationHeader: 'Bearer $accessToken',
    };

    final DeskLinkHttpResponse response;
    try {
      response = await _transport.send(
        DeskLinkHttpRequest(
          method: method,
          uri: uri,
          headers: headers,
          body: body == null ? null : jsonEncode(body),
          timeout: timeout ?? config.requestTimeout,
        ),
      );
    } on DeskLinkAuthConfigException catch (e) {
      throw DeskLinkApiException(
        statusCode: null,
        errorCode: 'INVALID_AUTH_URL',
        message: e.message,
      );
    } on TimeoutException {
      throw DeskLinkApiException(
        statusCode: null,
        errorCode: 'TIMEOUT',
        message: '连接认证服务器超时 ($hostLabel)，请检查网络后重试',
      );
    } on HandshakeException {
      throw DeskLinkApiException(
        statusCode: null,
        errorCode: 'TLS_ERROR',
        message: 'HTTPS 证书校验失败 ($hostLabel)，已拒绝不安全连接',
      );
    } on TlsException {
      throw DeskLinkApiException(
        statusCode: null,
        errorCode: 'TLS_ERROR',
        message: 'HTTPS 安全连接建立失败 ($hostLabel)',
      );
    } on SocketException {
      throw DeskLinkApiException(
        statusCode: null,
        errorCode: 'NETWORK_ERROR',
        message: '无法连接认证服务器 ($hostLabel)，请检查网络连接或服务状态',
      );
    } on http.ClientException {
      throw DeskLinkApiException(
        statusCode: null,
        errorCode: 'NETWORK_ERROR',
        message: '认证服务器请求失败 ($hostLabel)，请检查网络连接',
      );
    } on FormatException {
      throw DeskLinkApiException(
        statusCode: null,
        errorCode: 'INVALID_RESPONSE',
        message: '认证服务器返回了无效的响应编码 ($hostLabel)',
      );
    }

    Map<String, dynamic>? decoded;
    if (response.body.trim().isNotEmpty) {
      try {
        final rawDecoded = jsonDecode(response.body);
        if (rawDecoded is Map) {
          decoded = Map<String, dynamic>.from(rawDecoded);
        }
      } on FormatException {
        decoded = null;
      }
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _buildHttpError(
        statusCode: response.statusCode,
        decoded: decoded,
        isLoginRequest: isLoginRequest,
      );
    }

    if (decoded == null) {
      throw DeskLinkApiException(
        statusCode: response.statusCode,
        errorCode: 'INVALID_RESPONSE',
        message: '认证服务器返回了非 JSON 响应',
      );
    }

    return decoded;
  }

  DeskLinkApiException _buildHttpError({
    required int statusCode,
    required Map<String, dynamic>? decoded,
    required bool isLoginRequest,
  }) {
    final serverError = decoded?['error'] is String
        ? (decoded!['error'] as String).trim()
        : '';
    final serverMessage = decoded?['message'] is String
        ? (decoded!['message'] as String).trim()
        : '';

    if (statusCode == 409) {
      final code = serverError.isNotEmpty
          ? serverError
          : 'DEVICE_OWNED_BY_OTHER_ACCOUNT';
      final msg = serverMessage.isNotEmpty
          ? serverMessage
          : '该设备已绑定至其他账号，无法占用';
      return DeskLinkApiException(
        statusCode: statusCode,
        errorCode: code,
        message: msg,
      );
    }

    if (statusCode == 401) {
      return DeskLinkApiException(
        statusCode: statusCode,
        errorCode: serverError.isNotEmpty ? serverError : 'UNAUTHORIZED',
        message: serverMessage.isNotEmpty
            ? serverMessage
            : (isLoginRequest ? '用户名或密码错误' : '登录状态已失效，请重新登录'),
      );
    }

    if (statusCode == 403) {
      return DeskLinkApiException(
        statusCode: statusCode,
        errorCode: serverError.isNotEmpty ? serverError : 'FORBIDDEN',
        message: serverMessage.isNotEmpty
            ? serverMessage
            : '账号已被禁用或无权执行该操作',
      );
    }

    return DeskLinkApiException(
      statusCode: statusCode,
      errorCode: serverError.isNotEmpty ? serverError : 'HTTP_$statusCode',
      message:
          serverMessage.isNotEmpty ? serverMessage : '认证服务请求失败 (HTTP $statusCode)',
    );
  }
}
