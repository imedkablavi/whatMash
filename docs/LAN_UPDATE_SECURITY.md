# WhatMash — LAN Auto-Update Security Model

## Defense-in-Depth Layers
Being on the same Wi-Fi network is **never** trusted by itself. Every update must pass all checks independently:

1. **Private LAN Enforcement (Client & Server)**
   - `server.mjs` refuses to bind to `0.0.0.0` or any public IPv4 address (accepts only RFC-1918 IPv4 or explicit loopback).
   - `LanDiscoveryManager.kt` and `LanAddressValidator` (Dart) allow only RFC-1918 IPv4 (`10/8`, `172.16/12`, `192.168/16`), IPv6 link-local (`fe80::/10`), and ULA (`fc00::/7`) — rejecting public IPs, hostnames, credentials-in-URL, and redirects (`followRedirects = false`).
   - `android/app/src/main/res/xml/network_security_config.xml` sets `cleartextTrafficPermitted="false"` globally.

2. **TLS Transport Pinning**
   - `server.mjs` serves HTTPS (TLS 1.2+) by default using a local self-signed certificate.
   - Dart's `createPinnedHttpClient` verifies the server certificate DER SHA-256 against the expected pin using constant-time comparison and rejects untrusted or mismatched certificates.

3. **Independent Ed25519 Manifest Signature**
   - Manifests are signed offline with an independent Ed25519 private key (`scripts/lan-update-server/keys/ed25519-private.pem`, `chmod 600`, gitignored).
   - Only the raw 32-byte **public verification key** is embedded in the APK (`lib/core/updates/update_public_key.dart`).
   - Canonical JSON (recursively sorted keys, compact encoding) prevents signature malleability.

4. **Downgrade, Replay & Compatibility Protection**
   - Rejects mismatched `packageId` (must be `com.whatmash.app`).
   - Rejects mismatched `channel`.
   - Rejects `versionCode <= installedVersionCode` (same version or downgrade).
   - Rejects `versionCode <= highestVerifiedVersionCode` (replay/rollback protection).
   - Rejects `installedVersionCode < minCompatibleVersionCode`.

5. **Artifact Integrity & Signing Certificate Match**
   - Rejects unsafe `apkFilename` / `apkEndpoint` paths (`..`, absolute traversal, non-`.apk`).
   - Verifies free storage (`apkFileSize * 2 + 25 MB`) before downloading.
   - Streams into a `.part` temp file with chunked SHA-256 and exact byte-size enforcement; deletes `.part` immediately on any error, Wi-Fi drop, network change, or mismatch.
   - Native `ApkInstallerManager.verifyApkArchive` checks the APK parses cleanly AND that its signing certificate SHA-256 matches the currently installed `com.whatmash.app` using constant-time comparison.

6. **Zero Data Leakage & Secret Hygiene**
   - `server.mjs` accepts only `GET` and `HEAD` (`405` for `POST`/`PUT`/`DELETE`); never accepts or stores financial data, SMS, or analytics.
   - Path-traversal protection blocks serving `keys/`, `android/keystore/`, hidden files, or non-artifact paths.
   - Private keys (`ed25519-private.pem`, `lan-server-key.pem`, `android/keystore/`, `android/key.properties`) are `chmod 600` and gitignored.

7. **Zero Data Loss Guarantee**
   - Never uninstalls the existing app before updating.
   - Keeps the exact same package ID (`com.whatmash.app`) and RSA-2048 release signing key.
   - Creates and verifies an `AES-256-GCM` encrypted pre-update backup in app-private `pre_update_backups/` before launching `PackageInstaller`.
   - Uses explicit, `exported="false"` `UpdateInstallResultReceiver` (`FLAG_MUTABLE` only where required by Android `PackageInstaller` status extras; `FLAG_IMMUTABLE` everywhere else).
   - Post-update startup verifies `PRAGMA integrity_check`, `PRAGMA foreign_key_check`, and `database_migrations` before marking an update successful.
