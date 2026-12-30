import 'package:flutter_hbb/desklink/desklink_github_update.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const root = 'https://github.com/xuan15361519051-bit/xx-link/releases';
  const tag = '$root/download/v1.6.4-community';
  const exe = 'XXLinkCommunity-1.6.4-windows-x64-setup.exe';
  const apk = 'XXLinkCommunity-1.6.4-arm64-v8a-release.apk';
  final sha = 'ab' * 32;
  final windows = {'name': exe, 'size': 26506240, 'sha256': sha};
  final manifest = {
    'schema': 1,
    'edition': 'community',
    'channel': 'community-stable',
    'version': '1.6.4',
    'build_number': 79,
    'release_notes': '修复连接问题',
    'artifacts': {
      'windows-x64': windows,
      'android-arm64-v8a': {'name': apk, 'size': 73717919, 'sha256': sha},
    },
  };

  test('converts both community assets to the existing update envelope', () {
    expect(DeskLinkGithubUpdate.manifestUri.toString(),
        '$root/latest/download/community-update.json');
    for (final (platform, arch, name, size, build) in [
      ('windows', 'x64', exe, 26506240, 79),
      ('android', 'arm64-v8a', apk, 73717919, 2079),
    ]) {
      final response =
          DeskLinkGithubUpdate.parse(manifest, platform: platform, arch: arch);
      expect(response['has_update'], isTrue);
      expect(response['latest'], {
        'platform': platform,
        'arch': arch,
        'channel': 'community-stable',
        'version': '1.6.4',
        'build_number': build,
        'release_notes': '修复连接问题',
        'download_url': '$tag/$name',
        'file_size': size,
        'sha256': sha,
      });
      DeskLinkGithubUpdate.validateUri(Uri.parse('$tag/$name'));
    }
  });

  test('rejects wrong editions, versions, architectures and unsafe assets', () {
    void parse(Map<String, dynamic> json, {String arch = 'x64'}) =>
        DeskLinkGithubUpdate.parse(json, platform: 'windows', arch: arch);
    expect(() => parse(manifest, arch: 'arm64'), throwsFormatException);
    for (final change in [
      {'schema': 1.0},
      {'edition': 'official'},
      {'channel': 'stable'},
      {'download_url': 'https://example.org/$exe'},
      {'version': '1.6.4-beta'},
      {'build_number': 0},
      {'build_number': 1000},
      {'release_notes': 'a' * 2049},
      for (final invalid in [
        {'name': 'https://example.org/$exe'},
        {'name': 'DeskLink-1.6.4-windows-x64-setup.exe'},
        {'size': 0},
        {'size': 512 * 1024 * 1024 + 1},
        {'sha256': sha.toUpperCase()},
        {'sha256': 'z' * 64},
      ])
        {
          'artifacts': {
            'windows-x64': {...windows, ...invalid}
          },
        },
    ]) {
      expect(() => parse({...manifest, ...change}), throwsFormatException);
    }
  });

  test('allows only repository releases and GitHub asset redirects', () {
    DeskLinkGithubUpdate.validateUri(DeskLinkGithubUpdate.manifestUri);
    DeskLinkGithubUpdate.validateUri(Uri.parse('$tag/community-update.json'));
    const host = 'release-assets.githubusercontent.com';
    DeskLinkGithubUpdate.validateUri(Uri.parse('https://$host/asset?sig=demo'));
    for (final url in [
      'http://$host/asset',
      'https://$host.evil.example.org/asset?sig=secret',
      'https://user@$host/asset',
      'https://$host:8443/asset',
      'https://$host/asset#fragment',
      'https://github.com/other/xx-link/releases/latest/download/community-update.json',
      '$tag/DeskLink-1.6.4-windows-x64-setup.exe',
      '$tag/XXLinkCommunity-1.6.5-windows-x64-setup.exe',
      '$tag/$exe?sig=secret',
    ]) {
      expect(
          () => DeskLinkGithubUpdate.validateUri(Uri.parse(url)),
          throwsA(isA<FormatException>().having((error) => error.toString(),
              'message', isNot(contains('secret')))));
    }
  });
}
