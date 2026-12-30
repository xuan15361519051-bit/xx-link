# DeskLink Private Account & Device Registry (`desklink-auth`)

Pure Python 3.11+ standard-library HTTPS/HTTP service for DeskLink private accounts, centrally distributed `hbbs`/`hbbr` server configuration, and exclusive Windows host device binding.

- **Zero external Python dependencies** (`http.server`, `ssl`, `sqlite3` WAL, `hashlib.scrypt`, `secrets`, `hmac`).
- **No self-registration**: `/register`, `/api/register`, and `/api/v1/auth/register` always return `404`. Accounts are provisioned strictly by an administrator via `desklink_admin.py`.
- New databases contain empty `id_server`, `relay_server`, `key`, and `api_server` strings. Set your own ID server and public key before connecting clients. Restarting preserves existing accounts, password hashes, sessions, devices, releases, and server settings.
- **No secret logging**: passwords and bearer tokens are never stored in plaintext or written to logs (`scrypt` + per-user random salt for passwords; SHA-256 digests for bearer tokens).

---

## 1. Local Development (Windows / Linux)

1. Generate a self-signed localhost (`127.0.0.1` / `::1`) TLS cert and private key:

   ```powershell
   python server/desklink-auth/gen_dev_cert.py
   ```

   This writes `server/desklink-auth/dev-cert.pem` and `server/desklink-auth/dev-key.pem` (both gitignored).

2. Create a local secret once and reuse the same file for the server and all admin commands. Keep the secret outside the repository and back it up separately. Create the accounts, then configure your own `hbbs` public key (`id_ed25519.pub`). Omit the generation command when using an existing secret.

   ```powershell
   $env:DESKLINK_ACCESS_KEY_SECRET_FILE = Join-Path $HOME 'desklink-access-key.secret'
   $env:DESKLINK_REQUIRE_ACCESS_KEY_SECRET = '1'
   python -c "import os, secrets, pathlib; pathlib.Path(os.environ['DESKLINK_ACCESS_KEY_SECRET_FILE']).open('x').write(secrets.token_urlsafe(32))"
   python server/desklink-auth/desklink_admin.py --db server/desklink-auth/desklink_auth.db init-admin --username admin
   python server/desklink-auth/desklink_admin.py --db server/desklink-auth/desklink_auth.db add-user alice
   $publicKey = (Get-Content -Raw .\id_ed25519.pub).Trim()
   python server/desklink-auth/desklink_admin.py --db server/desklink-auth/desklink_auth.db set-server-config --id-server hbbs.example.org --relay-server hbbr.example.org --key $publicKey
   ```

3. Start the HTTPS server on `https://127.0.0.1:18443`:

   ```powershell
   python server/desklink-auth/desklink_auth_server.py `
     --host 127.0.0.1 `
     --port 18443 `
     --db server/desklink-auth/desklink_auth.db `
     --cert server/desklink-auth/dev-cert.pem `
     --key server/desklink-auth/dev-key.pem
   ```

4. Verify health:

   ```powershell
   curl.exe --cacert server/desklink-auth/dev-cert.pem https://127.0.0.1:18443/api/v1/health
   # {"ok":true,"version":"2.0.0"}
   ```

---

## 2. Self-hosted deployment and upgrades

For a **new** installation, use a dedicated `desklink` system user and group, a private database directory, and a trusted TLS reverse proxy. Substitute your actual DNS names and public key. Existing deployments should read the upgrade instructions below before replacing a unit file or setting any key.

1. Copy `desklink_auth_server.py` and `desklink_admin.py` to `/opt/desklink-auth/`:

   ```bash
   sudo useradd --system --user-group --shell /usr/sbin/nologin --home-dir /var/lib/desklink-auth desklink
   sudo install -d -m 0755 /opt/desklink-auth
   sudo install -m 0644 desklink_auth_server.py desklink_admin.py /opt/desklink-auth/
   sudo install -d -m 0711 -o desklink -g desklink /var/lib/desklink-auth
   sudo install -d -m 0755 -o desklink -g desklink /var/lib/desklink-auth/releases
   sudo install -d -m 0750 -g desklink /etc/desklink-auth
   sudo python3 -c 'import os, secrets; os.umask(0o077); open("/etc/desklink-auth/access-key.secret", "x").write(secrets.token_urlsafe(32))'
   sudo chgrp desklink /etc/desklink-auth/access-key.secret
   sudo chmod 0640 /etc/desklink-auth/access-key.secret
   ```

2. Use the same database and secret for the service and CLI. The example helper applies a private file creation mask and passes through all CLI arguments.

   ```bash
   desklink_admin() {
     sudo -u desklink env DESKLINK_REQUIRE_ACCESS_KEY_SECRET=1 \
       DESKLINK_ACCESS_KEY_SECRET_FILE=/etc/desklink-auth/access-key.secret \
       DESKLINK_AUTH_DB=/var/lib/desklink-auth/desklink_auth.db \
       sh -c 'umask 077; exec python3 /opt/desklink-auth/desklink_admin.py "$@"' sh "$@"
   }
   desklink_admin init-admin --username admin
   desklink_admin add-user alice
   desklink_admin set-server-config --id-server hbbs.example.org --relay-server "" --key "$(cat id_ed25519.pub)"
   ```

3. Include `nginx-desklink-auth.conf` in your HTTPS server block. The example proxies `/xx-link/api/` to loopback and serves release files under `/xx-link/releases/`. Remove the static alias when using a separate download host. Install the example systemd unit after provisioning the secret.

   ```bash
   sudo cp desklink-auth.service /etc/systemd/system/desklink-auth.service
   sudo systemctl daemon-reload
   sudo systemctl enable --now desklink-auth

   sudo nginx -t && sudo systemctl reload nginx
   ```

4. Verify health and disabled registration endpoints over strict HTTPS (`443`):

   ```bash
   curl -sS https://auth.example.org/xx-link/api/v1/health
   # {"ok":true,"version":"2.0.0"}
   curl -sS -o /dev/null -w "%{http_code}\n" https://auth.example.org/xx-link/api/v1/auth/register
   # 404
   ```

### Existing deployments and device access keys

Keep the current database and server configuration. Replacing the code does not rotate existing device access keys or convert plaintext records on startup. Legacy services without an encryption secret continue in compatibility mode with a warning. Set `DESKLINK_REQUIRE_ACCESS_KEY_SECRET=1` for both processes to reject missing secrets. The sample unit requires the file before startup. An encrypted database requires the **original** secret, including for management commands.

The CLI and server read `--access-key-secret-file`, then `DESKLINK_ACCESS_KEY_SECRET_FILE`, then the legacy `DESKLINK_ACCESS_KEY_SECRET` environment variable. A configured file must exist and contain a nonempty UTF-8 secret. A file error stops the operation. The CLI file argument goes before the subcommand.

1. Rehearse on a copy first. Stop writers for the final migration. Use SQLite's `.backup` or the Python SQLite backup API to make a consistent backup, including committed WAL changes. Store it under private permissions and retain the matching code, configuration, and secret separately. Reuse the existing secret if encryption has ever been enabled.
2. Run `desklink_admin migrate-access-keys` with the helper above to validate existing ciphertext and count plaintext records without modifying the database. For older schemas without the device key column, complete the normal server schema upgrade on the copy first.
3. Run `desklink_admin migrate-access-keys --apply` only after verifying the backup. The command re-encrypts plaintext values in one transaction and verifies them. It leaves existing ciphertext, user IDs, timestamps, tokens, bindings, and releases intact. Invalid ciphertext aborts the transaction. This command does not rotate secrets.
4. Repeat the preview and expect `would encrypt 0`. Check a retained session via `/api/v1/bootstrap` and verify the same bound devices and same-account access before resuming writes. Older backups and SQLite free pages may still contain plaintext. Protect them as sensitive data.
5. To roll back before reopening writes, stop the service, preserve the failed database and its WAL files together, restore the consistent backup to a clean location, and restore its matching service configuration and key. An older snapshot will omit later writes. Never pair the restored database with stale WAL files.

---

## 3. Admin CLI Reference (`desklink_admin.py`)

The examples use the `desklink_admin` helper from section 2. Existing official clients use `stable`. Configure self-hosted Community builds and releases with their own matching channel, such as `community-stable`. This administrative command replaces release metadata directly. Official releases must use the [verified publication scripts](../../docs/BUILD_AND_DEPLOY.md), which check the local build records and installers before registration.

```bash
# Create initial admin / normal user (prompts password interactively)
desklink_admin init-admin --username admin
desklink_admin add-user alice

# Reset password (immediately revokes all existing sessions for user)
desklink_admin reset-password alice

# Disable / re-enable user (disable immediately revokes all active sessions)
desklink_admin disable-user alice
desklink_admin enable-user alice

# Inspect users & bound devices
desklink_admin list-users
desklink_admin list-devices

# Update distributed hbbs/hbbr config (pass "" for relay-server to let hbbs assign relay)
desklink_admin set-server-config \
  --id-server hbbs.example.org \
  --relay-server "" \
  --key "$(cat id_ed25519.pub)" \
  --api-server ""

# Unbind a device manually by peer_id
desklink_admin unbind-device 123456789

# Publish / inspect / delete app releases (auto-computes SHA-256 & byte size)
desklink_admin publish-release \
  --platform windows --arch x64 --channel community-stable --version 1.6.4 --build-number 79 \
  --file /tmp/XXLinkCommunity-1.6.4-windows-x64-setup.exe \
  --copy-to-releases-dir /var/lib/desklink-auth/releases \
  --notes "Bug fixes and P2P NAT improvements"
desklink_admin list-releases --json
desklink_admin delete-release \
  --platform windows --arch x64 --channel community-stable
```

---

## 4. HTTP + JSON API Summary

| Method & Path | Auth | Behavior |
|---|---|---|
| `GET /api/v1/health` | None | `200 {"ok": true, "version": "2.0.0"}` |
| `GET /api/v1/updates/latest` | None | Checks latest release for `platform` (`windows`/`android`), `arch` (`x64`/`arm64-v8a`), optional `current_version`, `current_build`, `channel` (`Cache-Control: no-store`) |
| `GET /releases/<filename>` & `GET /api/v1/releases/<filename>` | None | Streams `.exe`/`.apk` from `--releases-dir` in 64KB chunks with HTTP `Range` (`206`/`416`) support; the sample Nginx config serves `/xx-link/releases/` directly |
| `POST /api/v1/auth/login` | None | Returns `access_token`, `user`, `server_config` (`401` invalid creds, `403` disabled user) |
| `POST /api/v1/auth/logout` | Bearer | Revokes current session (`200 {"ok": true}`) |
| `GET /api/v1/bootstrap` | Bearer | Returns `user`, `server_config`, and user's `devices` |
| `GET /api/v1/config` | Bearer | Returns `id_server`, `relay_server`, `key`, `api_server`, `updated_at` |
| `GET /api/v1/devices` | Bearer | Lists devices owned by user (`online = last_seen_at > 0 && now - last_seen_at <= 90`) |
| `POST /api/v1/devices/bind` | Bearer | Binds Windows device (`os == "windows"`); enforces exclusive `peer_id` & `device_uuid` (`409 DEVICE_OWNED_BY_OTHER_ACCOUNT` on cross-account conflict, idempotent upsert for same user preserving non-empty `alias`) |
| `POST /api/v1/devices/unbind` | Bearer | Deletes device if owned by current user (`403` if owned by another user) |
| `PATCH /api/v1/devices/<peer_id>` | Bearer | Updates `alias` if owned by current user |
| `POST /api/v1/devices/heartbeat` | Bearer | Updates `last_seen_at`, `hostname`, `unattended_enabled` if owned by user & `device_uuid` matches |
| `POST /api/v1/devices/offline` | Bearer | Sets `last_seen_at = 0` if owned by current user |
| `*/register`, `*/api/register`, `*/api/v1/auth/register` | Any | Always `404` |

---

## 5. Automated Test Suite

```powershell
python server/desklink-auth/tests/test_auth_server.py
```
