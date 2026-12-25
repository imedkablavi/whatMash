# WhatMash — LAN Auto-Update Setup & Publishing Guide

## Prerequisites (Linux Development Machine)
- **OpenJDK 17** (`/home/linuxbrew/.linuxbrew/opt/openjdk@17`)
- **Flutter** (`3.44.2+`) & Android SDK Build Tools `36.0.0`
- **Node.js** (`v20+`, tested on `v26.15.1`) — zero npm packages required
- **OpenSSL** (for self-signed LAN HTTPS TLS certificate)
- **Avahi** (`/usr/bin/avahi-publish`) for mDNS announcement (optional; manual IP fallback works without it)
- Existing local release signing keystore: `android/keystore/whatmash-release.jks` + `android/key.properties`

## One-Command Publish Workflow
1. Bump `version:` in `pubspec.yaml` (for example `1.2.1+4`). **The integer `versionCode` after `+` must be higher than the version installed on the phone.**
2. Run:
   ```bash
   ./scripts/build-and-publish-lan.sh --changelog "Describe what changed"
   ```
   Optional flags:
   - `--channel <name>` (default: `lan_dev`)
   - `--port <port>` (default: `8443` or `WHATMASH_UPDATE_PORT`)
   - `--min-compat-code <n>` (default: `1`)
   - `--db-schema-version <n>` (default: `6`)
   - `--no-server` (build, sign, and publish without launching `server.mjs`)
   - `--http` (optional fallback; HTTPS with TLS pinning is default)

The script automatically fails safely if Ed25519 key continuity checks, `flutter analyze`, `flutter test`, `flutter build apk --release`, `apksigner verify`, manifest self-verification, or live HTTPS startup verification (`scripts/lan-update-server/verify-live-server.mjs`) fail — leaving any previously published release untouched and never killing unrelated processes occupying the port.

## Ed25519 Key Continuity (`keygen.mjs`)
- Reuses an existing valid matching keypair without overwriting.
- **Fails closed** if only one of `ed25519-private.pem` / `ed25519-public.b64` is missing, if they mismatch, or if they disagree with `lib/core/updates/update_public_key.dart`.
- Refuses silent trust-root replacement when `update_public_key.dart` already embeds a trusted public key.
- Fresh keypair generation requires `--bootstrap-new-trust-root` on an uninitialized workspace with no embedded trusted key.

## First-Time Setup on the Android Phone
1. Ensure the phone and Linux dev machine are connected to the **same Wi-Fi network**.
2. Install the initial APK via USB (`adb install -r build/app/outputs/flutter-apk/app-release.apk`) or file manager.
3. Inside WhatMash, open **Settings → Developer Updates**.
4. Select the **LAN Development (`lan_dev`)** channel (or **Manual**).
5. Grant permissions if prompted:
   - **Nearby Wi-Fi Devices** (Android 13+, `neverForLocation`) for mDNS service discovery.
   - **Install Unknown Apps** for WhatMash so Android's `PackageInstaller` can prompt you to approve updates.
6. Optionally enter the server's **Manual IP:Port** and **TLS Certificate SHA-256 Pin** (printed by `server.mjs` and `keygen.mjs`) as a fallback if your router blocks multicast mDNS.
7. Enable **Auto-check on open** and/or **Auto-download over Wi-Fi** if desired.

## Everyday Update Flow
1. Make code changes and bump `version:` in `pubspec.yaml`.
2. Run `./scripts/build-and-publish-lan.sh`.
3. Open WhatMash on your phone (on the same Wi-Fi).
4. WhatMash discovers `_whatmash-update._tcp.local`, downloads and verifies the signed manifest & APK, saves an encrypted pre-update backup, and notifies you to confirm installation through Android.
5. Approve installation — all banks, accounts, transactions, transfers, debts, recurring entries, subscriptions, categories, and settings remain intact.

## Managing the Server Manually
```bash
# Start server on detected LAN IPv4 (default port 8443)
node scripts/lan-update-server/server.mjs --port 8443

# Check status locally
curl -k https://127.0.0.1:8443/status

# Stop background server started by build-and-publish-lan.sh
kill "$(cat dist/lan-updates/.server.pid)"
```

## Firewall Note (Fedora / Bazzite / firewalld)
Allow inbound traffic only on your local LAN zone if needed:
- TCP port `8443` (or your custom `--port`)
- UDP port `5353` (mDNS discovery)
Do **not** forward port `8443` on your router to the public Internet.
