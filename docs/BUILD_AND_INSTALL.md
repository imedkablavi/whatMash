# WhatMash — Build & Install Guide (`v2.1.4+11`)

## Single Source of Truth — Release APK Artifact
- **Path:** `build/app/outputs/flutter-apk/app-release.apk`
- **Published LAN Artifact:** `dist/lan-updates/channels/lan_dev/whatmash-2.1.4+11.apk`
- **Published Manifest:** `dist/lan-updates/channels/lan_dev/manifest.json` (`dbSchemaVersion: 6`, Ed25519-signed & verified)
- **Package ID:** `com.whatmash.app`
- **App Name:** `WhatMash`
- **Version:** `2.1.4` (`versionCode 11`) — canonical balance scope, dashboard filter clarity, strict transfer commit gate, and canonical diagnostics
- **Size:** `85,260,653 bytes` (`85.3 MB`)
- **SHA-256:** `678127c70297ef3729a3f20fb1ca9cd197f3fec2090f0d6b9f8a6ee4c6d1d65c`
- **Signing Certificate SHA-256:** `2ebe242a500eb752a3f88fbe221540a694a1d1508b61d352ad8607f1bb9ccfc7`
- **Ed25519 Public Key (base64):** `nKg031UBDlIsW9DT5gvYYNrvRQCSBopoV5TpwNwNq6c=`
- **LAN TLS Cert SHA-256 Pin:** `0e577c4f035c7cf5e24546fc0c501497ecca245d5eb3476989f3e7f991a494b6`
- **Android SDK:** `minSdk 24` (Android 7.0) · `targetSdk 35` (Android 15) · `compileSdk 36`
- **Signing:** Verified APK Signature Scheme v2 (`RSA 2048-bit`, 1 signer, local release keystore `android/keystore/whatmash-release.jks`, git-ignored)

## Installing / Upgrading on Android
### Direct Install / Upgrade via ADB
```bash
adb install -r build/app/outputs/flutter-apk/app-release.apk
```
Installing over any previous release (`v1.0.0+1` through `v2.1.3+10`) preserves **all existing financial, statement-import, Todo, receipt, budget, calendar, savings, split, review, diagnostic, and exchange-rate records** cleanly on schema **v6**. **Never uninstall the previous version first.**

### Publish Future Updates Over LAN (One Command)
```bash
./scripts/build-and-publish-lan.sh --channel lan_dev --host 192.168.1.108 --port 8443 --changelog "Release notes"
```
The publisher checks Ed25519 key continuity, runs `flutter analyze` and `flutter test`, builds & verifies the signed APK, signs the manifest, starts the HTTPS LAN server, and runs `scripts/lan-update-server/verify-live-server.mjs` against the pinned TLS certificate.

## Companion LAN Diagnostics Bridge Setup
See [LAN_DIAGNOSTICS_SECURITY.md](LAN_DIAGNOSTICS_SECURITY.md):
```bash
node scripts/lan-diagnostics-bridge/cli.mjs --uri "whatmash-diag://v1?..." --tool get_app_health
WHATMASH_DIAG_URI="whatmash-diag://v1?..." node scripts/lan-diagnostics-bridge/mcp-server.mjs
```

## Unverified Bank Formats & Platform Disclosures
- Only **Ziraat Bankası** 5-column XLSX statements have been verified against real workbooks (sanitized fixtures in `test/fixtures/ziraat_sanitized/`). **Yapı Kredi**, **VakıfBank**, and **Albaraka** parsers remain unverified until real exports are provided.
- `whatmash.db` and `receipts/` files rely on Android app-private sandbox storage; AES-256-GCM encryption applies to user-controlled encrypted backups and pre-restore safety snapshots (`whatmash_pre_restore_safety.whatmash.enc`, recovery key in `SharedPreferences` `MODE_PRIVATE` sandbox — hardware Keystore wrapping pending).
- Pure-Dart PDF 1.4 export uses Type1 Helvetica (Turkish ASCII transliteration, `?` fallback for Arabic glyphs); CSV (UTF-8 BOM) and XLSX (`inlineStr`) preserve full UTF-8 Arabic & Turkish text.
