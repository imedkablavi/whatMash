# WhatMash — Build & Install Guide (`v2.1.0+7`)

## Release APK Artifact
- **Path:** `build/app/outputs/flutter-apk/app-release.apk`
- **Published LAN Artifact:** `dist/lan-updates/channels/lan_dev/whatmash-2.1.0+7.apk`
- **Published Manifest:** `dist/lan-updates/channels/lan_dev/manifest.json` (`dbSchemaVersion: 6`, Ed25519-signed & verified)
- **Package ID:** `com.whatmash.app`
- **App Name:** `WhatMash`
- **Version:** `2.1.0` (`versionCode 7`)
- **Size:** `85,735,197 bytes` (`85.7 MB`)
- **SHA-256:** `04f42fb0760cef156bdb931d3d6ba8eada4b4e7fee369f99b05c659c7f70ea67`
- **Ed25519 Public Key (base64):** `nKg031UBDlIsW9DT5gvYYNrvRQCSBopoV5TpwNwNq6c=`
- **LAN TLS Cert SHA-256 Pin:** `0e577c4f035c7cf5e24546fc0c501497ecca245d5eb3476989f3e7f991a494b6`
- **Android SDK:** `minSdk 24` (Android 7.0) · `targetSdk 35` (Android 15) · `compileSdk 36`
- **Signing:** Verified APK Signature Scheme v2 (`RSA 2048-bit`, local release keystore `android/keystore/whatmash-release.jks`, gitignored, `0600`)

## Installing / Upgrading on Android
### Direct Install / Upgrade via ADB
```bash
adb install -r build/app/outputs/flutter-apk/app-release.apk
```
Installing over any previous release (`v1.0.0+1` through `v2.0.0+6`) preserves **all existing financial, statement-import, Todo, receipt, budget, calendar, savings, split, and review records** and runs the idempotent SQLite migration to schema **v6** automatically. **Never uninstall the previous version first.**

### Publish Future Updates Over LAN (One Command)
```bash
./scripts/build-and-publish-lan.sh --changelog "Release notes"
```

## Companion LAN Diagnostics Bridge Setup
See [LAN_DIAGNOSTICS_SECURITY.md](LAN_DIAGNOSTICS_SECURITY.md):
```bash
node scripts/lan-diagnostics-bridge/cli.mjs --uri "whatmash-diag://v1?..." --tool get_app_health
WHATMASH_DIAG_URI="whatmash-diag://v1?..." node scripts/lan-diagnostics-bridge/mcp-server.mjs
```

## Unverified Bank Formats & Platform Disclosures
- Only **Ziraat Bankası** 5-column XLSX statements have been verified against real workbooks. **Yapı Kredi** and **Albaraka** parsers remain unverified until real exports are provided.
- `whatmash.db` and `receipts/` files rely on Android app-private sandbox storage; AES-256-GCM encryption applies to user-controlled encrypted backups.
- Pure-Dart PDF 1.4 export uses Type1 Helvetica (Turkish ASCII transliteration, `?` fallback for Arabic glyphs); CSV (UTF-8 BOM) and XLSX (`inlineStr`) preserve full UTF-8 Arabic & Turkish text.
