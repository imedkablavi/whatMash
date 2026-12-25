# WhatMash — Secure Wi-Fi LAN Diagnostics Architecture & Bridge Setup (`v2.1.0+7`)

## Overview
WhatMash includes an optional, **OFF-by-default**, **read-only**, **short-lived** local HTTPS diagnostic server (`lib/services/lan_diagnostic_service.dart`) so an authorized development agent on the same trusted Wi-Fi network can inspect app health and reconciliation diagnostics without Internet exposure, cloud tunnels, or unrestricted database access.

## Security Architecture
- **OFF by Default:** Zero listener or background socket runs until the user explicitly taps *Start Diagnostic Session* in `Settings → Support & Diagnostics → LAN Diagnostic Session`.
- **Ephemeral Pinned TLS:** Pure-Dart NIST P-256 ECDSA-SHA256 (RFC 6979 deterministic, low-S) X.509 v3 self-signed certificate generated per session (`lib/core/diagnostics/ephemeral_tls_cert.dart`) with `subjectAltName` IP matching the bound RFC-1918 LAN IPv4 address (rejects public IPs). Client verifies raw DER SHA-256 fingerprint via constant-time `timingSafeEqual` **before** sending any HTTP request or credentials.
- **Single-Use Pairing Secret:** 32-byte `Random.secure()` secret embedded in `whatmash-diag://v1?host=...&port=...&fp=...&sid=...&secret=...`, invalidated immediately after the first valid `POST /pair`. Replay attempts return `401`.
- **Read-Only Role & Strict Allowlist:** Only `GET /api/v1/tools/<toolName>` for exactly **11 allowlisted tools** (`POST`/`PUT`/`DELETE`/`PATCH` return `403`, unknown/SQL/shell routes return `403`/`404`).
- **Session Expiry, Revocation & Rate Limiting:** Cancellable TTL auto-expiry timer (default 15 minutes), explicit *Stop / Revoke* button, per-IP sliding-window rate limits (`10/60s` on `/pair`, `60/60s` on tools → `429`), and persistent audit logging to `diagnostic_session_logs`.
- **Zero Default PII Exposure:** Bank names, account names, IBANs, card numbers, counterparties, and raw transaction descriptions are omitted by default. Opt-in `include_redacted_import_samples` applies to one session only and defaults OFF.

## 11 Allowlisted Read-Only Tools
1. `get_app_health`
2. `get_app_version`
3. `get_database_schema_status`
4. `run_database_integrity_check`
5. `get_migration_status`
6. `get_entity_counts`
7. `get_masked_account_summary`
8. `get_latest_import_diagnostics`
9. `validate_statement_balance_chain`
10. `get_duplicate_detection_report`
11. `export_redacted_diagnostic_bundle`

## Companion Bridge Setup (`scripts/lan-diagnostics-bridge/`)
Zero-dependency Node.js companion scripts (requires Node 18+):
- **List tools:**
  ```bash
  node scripts/lan-diagnostics-bridge/cli.mjs list-tools
  ```
- **Run a single read-only tool against an active phone session:**
  ```bash
  node scripts/lan-diagnostics-bridge/cli.mjs --uri "whatmash-diag://v1?..." --tool get_app_health
  ```
- **MCP stdio server (for AGY / Claude Code):**
  ```bash
  WHATMASH_DIAG_URI="whatmash-diag://v1?..." node scripts/lan-diagnostics-bridge/mcp-server.mjs
  ```
- **Run bridge unit & pinning tests:**
  ```bash
  node --test scripts/lan-diagnostics-bridge/test-bridge.mjs
  ```

## Verification Status
- Verified via Dart `HttpServer.bindSecure` + `HttpClient` TLS handshake, `openssl x509`/`pkey`/`verify`, all 11 tools + negative security tests (`test/lan_diagnostics_and_exchange_test.dart`), Node.js bridge suite (`5/5` passed), and cross-runtime Dart server ↔ Node.js `cli.mjs` interop.
- **NOT TESTED on real Android hardware over physical Wi-Fi** (no device attached on workstation).
