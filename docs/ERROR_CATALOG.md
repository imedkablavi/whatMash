# WhatMash — Error Catalog & Android PackageInstaller Mapping (`v2.1.3+10`)

Every failure in WhatMash separates **operation stage (`stateCode`)**, **semantic application error code (`errorCode`)**, and **native platform status (`nativeStatusCode` / `nativeStatusName` / `nativeStatusMessage`)** inside `AppDiagnosticError` ([diagnostic_error.dart](../lib/core/errors/diagnostic_error.dart)). Raw platform integers such as `8` are never placed into semantic `errorCode`.

## Android `PackageInstaller.STATUS_*` Mapping

| Native Code | Android Constant | Semantic `errorCode` | Severity | Retryable |
|---:|---|---|---|:-:|
| `-1` | `STATUS_PENDING_USER_ACTION` | `update_install_failed` (only if `confirmIntent` missing; otherwise `install_pending_user_action` event stays in `installing`) | `warning` | Yes |
| `0` | `STATUS_SUCCESS` | `none` (triggers 4-step post-install verification before advancing `highestInstalledVersionCode`) | `info` | No |
| `1` | `STATUS_FAILURE` | `update_install_failed` | `recoverable` | Yes |
| `2` | `STATUS_FAILURE_BLOCKED` | `update_install_blocked` | `recoverable` | Yes |
| `3` | `STATUS_FAILURE_ABORTED` | `update_install_user_cancelled` | `warning` | Yes |
| `4` | `STATUS_FAILURE_INVALID` | `update_apk_invalid` | `critical` | Yes |
| `5` | `STATUS_FAILURE_CONFLICT` | `update_install_conflict` | `critical` | No |
| `6` | `STATUS_FAILURE_STORAGE` | `update_install_storage_failure` | `recoverable` | Yes |
| `7` | `STATUS_FAILURE_INCOMPATIBLE` | `update_install_incompatible` | `critical` | No |
| `8` | `STATUS_FAILURE_TIMEOUT` (API 34+ only; `STATUS_UNKNOWN_8` on API `< 34`) | `update_install_timeout` (API 34+) / `update_install_failed` (API `< 34`) | `recoverable` | Yes |
| Other / `null` | `STATUS_UNKNOWN` | `update_install_failed` | `recoverable` | Yes |

## Canonical Semantic Error Codes (`WhatMashErrorCodes`)

- **Transactions & Finance:** `transaction_invalid_amount`, `transaction_account_not_found`, `transaction_currency_mismatch`, `transaction_duplicate`, `balance_reconciliation_failed`
- **Statement Import & Transfers:** `statement_invalid_format`, `statement_file_too_large`, `statement_decompression_limit_exceeded`, `statement_duplicate_unresolved`, `transfer_partner_not_approved`
- **Database & Backup:** `database_integrity_failed`, `backup_encryption_failed`, `backup_verification_failed`
- **LAN Update & Installer:** `update_wifi_required`, `update_server_not_found`, `update_tls_pin_failed`, `update_manifest_invalid`, `update_manifest_signature_invalid`, `update_version_same`, `update_downgrade_rejected`, `update_replay_rejected`, `update_download_hash_mismatch`, `update_apk_invalid`, `update_signing_certificate_mismatch`, `update_install_permission_denied`, `update_install_user_cancelled`, `update_install_timeout`, `update_install_blocked`, `update_install_conflict`, `update_install_storage_failure`, `update_install_incompatible`, `update_install_failed`, `update_post_install_version_mismatch`, `update_post_install_database_integrity_failed`

## Diagnostic Sanitization Rules (`DiagnosticSanitizer`)
All sanitized fields (`nativeStatusMessage`, `technicalCause`, `contextDetails`) automatically redact:
- URL userinfo (`https://user:pass@host`)
- `Bearer`, `Basic`, and `Token` auth schemes
- Key/value & JSON-quoted secrets (`password`, `token`, `secret`, `pairing_secret`, `api_key`, `x-api-key`, `cookie`, `pin`, `private_key`, etc.)
- JWT tokens (`eyJ...`), email addresses, Turkish & generic IBANs, 13–19 digit payment cards (Luhn or grouped 4-4-4-4 / Amex 4-6-5, preserving `WM-<epochMs>-<hex>` correlation IDs)
- Dart/JVM stack-trace frames and app-private absolute filesystem paths
- Clamped to `<= 400` characters.
