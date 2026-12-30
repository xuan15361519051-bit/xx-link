/// Immutable distribution identity. Building without a profile is local-only.
abstract final class DeskLinkBuildConfig {
  static const edition = String.fromEnvironment(
    'DESKLINK_EDITION',
    defaultValue: 'community',
  );
  static const isOfficial = edition == 'official';
  static const appName = isOfficial ? 'DeskLink' : 'XXLinkCommunity';
  static const displayName = isOfficial ? 'XX Link' : 'XX Link Community';
  static const directPort = isOfficial ? 21218 : 21318;
  static const authBaseUrl = String.fromEnvironment('DESKLINK_AUTH_BASE_URL');
  static const updateBaseUrl = String.fromEnvironment('DESKLINK_UPDATE_BASE_URL');
  static const updateChannel = String.fromEnvironment(
    'DESKLINK_UPDATE_CHANNEL',
    defaultValue: isOfficial ? 'stable' : 'community-stable',
  );
  static const autoUpdate = bool.fromEnvironment('DESKLINK_AUTO_UPDATE');
  static const sourceUrl = String.fromEnvironment('DESKLINK_SOURCE_URL');

  static bool get manualOnly => !isOfficial && authBaseUrl.trim().isEmpty;
}
