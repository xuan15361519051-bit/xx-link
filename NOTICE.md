# Notice and Attribution

**XX Link** (DeskLink and XX Link Community) is a derivative work based on **RustDesk `1.5.3`** (upstream commit `95cca3f661f635b3cc85c04935fe8d96d8f432ef`, <https://github.com/rustdesk/rustdesk>).

## License

This project is licensed under the **GNU Affero General Public License, version 3**. See [`LICENCE`](./LICENCE) for the full terms. Third-party components retain their own copyright notices and license terms.

The Windows and Android clients display a source link in the About screen when a distributor configures one. Distributors should provide the corresponding source and build instructions for the exact version they distribute.

## Upstream Copyright Attribution

- Copyright © 2026 Purslane Tech Pte. Ltd. All rights reserved.
- Upstream RustDesk contributors (<https://github.com/rustdesk/rustdesk>).

## Summary of DeskLink Modifications

- Shared Windows and Android sources with separate distribution identities, build profiles, signing configuration, account settings and update channels. The Community profile defaults to manual server configuration.
- Optional self-hosted account service, device binding, session storage and verified client updates.
- Brand isolation and side-by-side coexistence with official RustDesk on Windows (`APP_NAME = "DeskLink"`, isolated `%APPDATA%\DeskLink`, IPC pipes, Windows service `DeskLink`, Uninstall registry key, Win32 window class `DESKLINK_FLUTTER_WIN32_WINDOW`, Direct IP port `21218`, LAN UDP broadcast port `21219`, fresh MSI `UpgradeCode` and icons) and Android (`applicationId "com.desklink.app"`, `desklink://` URI scheme).
- Full compatibility preserved for `RENDEZVOUS_PORT` (`21116`), `RELAY_PORT` (`21117`), and API port (`21115`) with self-hosted `hbbs`/`hbbr` servers.
- Original DeskLink icon suite generated via `scripts/generate_icons.py`.
- Remote coding session defaults (`image_quality = "best"`, `custom-fps = "30"`), actual decoded video frame resolution reporting (`QualityStatus.video_width` / `video_height`), mobile coding toolbar, and local multi-line prompt composer.
