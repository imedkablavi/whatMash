# WhatMash — LAN Auto-Update Architecture (v1.2.0+3)

WhatMash supports a strictly local-network (Wi-Fi / LAN only) developer update system with zero cloud hosting, external servers, or analytics.

## End-to-End Flow

```
Linux Dev Machine
  ./scripts/build-and-publish-lan.sh
    1. keygen.mjs        -> ensures Ed25519 keypair + self-signed LAN TLS cert
    2. flutter analyze   -> static verification gate
    3. flutter test      -> automated test gate (101 tests)
    4. flutter build apk -> signed release APK (com.whatmash.app, RSA-2048)
    5. apksigner + aapt2 -> verify APK signature & extract version metadata
    6. sign-manifest.mjs -> canonical JSON + Ed25519 signature + atomic publish
    7. server.mjs        -> read-only HTTPS LAN server + avahi mDNS (_whatmash-update._tcp.local)
           │
           │ (Local Wi-Fi / RFC-1918 only — pinned TLS HTTPS + Ed25519 signature)
           ▼
Android Device (WhatMash)
  LanDiscoveryManager.kt (NsdManager, bounded 10s scan + MulticastLock)
    -> RFC-1918 / IPv6 ULA filter -> Wi-Fi NetworkCallback fingerprint
  LanUpdateService (Dart)
    -> TLS cert pin verification (followRedirects = false)
    -> ManifestVerifier (Ed25519, packageId, channel, version > installed, replay guard)
    -> Wi-Fi & free-storage check (apkFileSize * 2 + 25 MB)
    -> Streaming .part download + chunked SHA-256 + exact byte size
  ApkInstallerManager.kt
    -> PackageManager.getPackageArchiveInfo check
    -> Constant-time signing cert SHA-256 match vs installed app
  Pre-Update Safety
    -> AES-256-GCM encrypted backup in app-private pre_update_backups/
    -> pending_update_version_code recorded in app_settings
  PackageInstaller.Session (legitimate Android install flow)
    -> Explicit exported=false UpdateInstallResultReceiver
    -> User confirms install via Android UI
  Post-Update Startup
    -> PRAGMA integrity_check + PRAGMA foreign_key_check + database_migrations check
```

## Components
- **Publisher & Server:**
  - [build-and-publish-lan.sh](../scripts/build-and-publish-lan.sh)
  - [keygen.mjs](../scripts/lan-update-server/keygen.mjs)
  - [sign-manifest.mjs](../scripts/lan-update-server/sign-manifest.mjs)
  - [server.mjs](../scripts/lan-update-server/server.mjs)
- **Android Native:**
  - `android/app/src/main/kotlin/com/whatmash/app/LanDiscoveryManager.kt`
  - `android/app/src/main/kotlin/com/whatmash/app/ApkInstallerManager.kt`
  - `android/app/src/main/kotlin/com/whatmash/app/UpdateInstallResultReceiver.kt`
  - `android/app/src/main/res/xml/network_security_config.xml`
- **Flutter / Dart:**
  - `lib/core/updates/update_public_key.dart` (public Ed25519 key ONLY)
  - `lib/core/updates/update_models.dart`
  - `lib/core/updates/manifest_verifier.dart`
  - `lib/services/lan_update_service.dart`
  - `lib/ui/screens/settings/developer_updates_screen.dart`

## Update Channels
- **`lan_dev` (LAN Development):** discovers builds published on the local Wi-Fi, supports optional auto-check on open and auto-download over Wi-Fi (never silently installs).
- **`manual`:** disables auto-discovery and auto-download; allows manual check only.
- **`disabled` (Default):** update system is completely off; zero network activity.
