import 'desklink_sha256.dart';

abstract final class DeskLinkGithubUpdate {
  static const String repository =
      'https://github.com/xuan15361519051-bit/xx-link';
  static final Uri manifestUri =
      Uri.parse('$repository/releases/latest/download/community-update.json');

  static const _channel = 'community-stable';
  static const _suffixes = {
    ('windows', 'x64'): 'windows-x64-setup.exe',
    ('android', 'arm64-v8a'): 'arm64-v8a-release.apk',
  };
  static final _version =
      RegExp(r'^(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}$');
  static const _assetHosts = {
    'release-assets.githubusercontent.com',
    'objects.githubusercontent.com',
    'github-releases.githubusercontent.com',
  };

  static bool _isVersion(String value) =>
      _version.hasMatch(value) &&
      value.split('.').every((part) => int.tryParse(part) != null);

  static Map<String, dynamic> parse(
    Map<String, dynamic> json, {
    required String platform,
    required String arch,
  }) {
    final version = json['version'];
    final build = json['build_number'];
    final notes = json['release_notes'];
    final artifacts = json['artifacts'];
    final suffix = _suffixes[(platform, arch)];
    if (json.length != 7 ||
        json['schema'] is! int ||
        json['schema'] != 1 ||
        json['edition'] != 'community' ||
        json['channel'] != _channel ||
        version is! String ||
        !_isVersion(version) ||
        build is! int ||
        build < 1 ||
        build > 999 ||
        notes is! String ||
        notes.runes.length > 2048 ||
        artifacts is! Map ||
        suffix == null) {
      throw const FormatException('社区版更新清单无效');
    }

    final asset = artifacts['$platform-$arch'];
    if (asset is! Map) throw const FormatException('未找到适用的社区版更新包');
    final name = 'XXLinkCommunity-$version-$suffix';
    final size = asset['size'];
    final sha = asset['sha256'];
    if (asset.length != 3 ||
        asset['name'] != name ||
        size is! int ||
        size < 1 ||
        size > 512 * 1024 * 1024 ||
        sha is! String ||
        sha.length != 64 ||
        !deskLinkIsValidSha256Hex(sha) ||
        sha != sha.toLowerCase()) {
      throw const FormatException('社区版更新包信息无效');
    }
    return {
      'has_update': true,
      'latest': {
        'platform': platform,
        'arch': arch,
        'channel': _channel,
        'version': version,
        'build_number': platform == 'android' ? 2000 + build : build,
        'release_notes': notes,
        'download_url':
            '$repository/releases/download/v$version-community/$name',
        'file_size': size,
        'sha256': sha,
      },
    };
  }

  static void validateUri(Uri uri) {
    // Redirect query parameters can contain temporary download credentials.
    const invalid = FormatException('社区版更新地址无效');
    if (uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      throw invalid;
    }
    if (_assetHosts.contains(uri.host) && uri.path.length > 1) return;
    if (uri == manifestUri) return;
    const prefix = '$repository/releases/download/v';
    final link = uri.toString();
    if (uri.hasQuery || !link.startsWith(prefix)) throw invalid;
    final parts = link.substring(prefix.length).split('-community/');
    if (parts.length != 2 || !_isVersion(parts.first)) throw invalid;
    if (parts.last == 'community-update.json') return;
    for (final suffix in _suffixes.values) {
      if (parts.last == 'XXLinkCommunity-${parts.first}-$suffix') return;
    }
    throw invalid;
  }
}
