import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'update_models.dart';
import 'update_public_key.dart';

/// Deterministic canonical JSON matching scripts/lan-update-server/sign-manifest.mjs
/// verbatim: recursively sorts object keys lexicographically with no extra whitespace.
String canonicalJson(dynamic value) {
  if (value is List) {
    final items = value.map(canonicalJson).join(',');
    return '[$items]';
  }
  if (value is Map) {
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    final entries = keys
        .map((k) {
          final rawKey = value.containsKey(k)
              ? k
              : value.keys.firstWhere((e) => e.toString() == k);
          return '${jsonEncode(k)}:${canonicalJson(value[rawKey])}';
        })
        .join(',');
    return '{$entries}';
  }
  return jsonEncode(value);
}

class ManifestVerificationResult {
  const ManifestVerificationResult._({
    required this.isValid,
    this.errorCode,
    this.errorMessage,
    this.manifest,
    this.usedPendingAuthorization = false,
  });

  const ManifestVerificationResult.valid(
    UpdateManifest manifest, {
    bool usedPendingAuthorization = false,
  }) : this._(
         isValid: true,
         manifest: manifest,
         usedPendingAuthorization: usedPendingAuthorization,
       );

  const ManifestVerificationResult.invalid({
    required String errorCode,
    required String errorMessage,
  }) : this._(
         isValid: false,
         errorCode: errorCode,
         errorMessage: errorMessage,
         usedPendingAuthorization: false,
       );

  final bool isValid;
  final String? errorCode;
  final String? errorMessage;
  final UpdateManifest? manifest;
  final bool usedPendingAuthorization;
}

class ManifestVerifier {
  ManifestVerifier({
    String? publicKeyBase64,
    this.expectedPackageId = UpdatePublicKey.expectedPackageId,
  }) : _publicKeyBase64 =
           (publicKeyBase64 ?? UpdatePublicKey.ed25519PublicKeyBase64).trim();

  final String _publicKeyBase64;
  final String expectedPackageId;

  static final RegExp _sha256HexRegex = RegExp(r'^[0-9a-fA-F]{64}$');
  static final RegExp _whitespaceOrCtrlRegex = RegExp(r'[\s\x00-\x1f\x7f]');

  /// Verifies a raw manifest JSON map against Ed25519 signature, package ID,
  /// channel, downgrade/replay protection, compatibility, size, SHA-256, and
  /// safe filename/endpoint constraints.
  ///
  /// Callers should pass `settings.highestInstalledVersionCode` as
  /// [highestInstalledVersionCode] so already-installed versions cannot be
  /// replayed. No pending exception may bypass [highestInstalledVersionCode].
  ///
  /// When retrying an unfinished pending update against a legacy
  /// [legacyHighestVerifiedVersionCode] high-water mark, pass
  /// `settings.pendingVersionCode` as [authorizedPendingVersionCode]; only
  /// that exact version (when strictly greater than the effective installed
  /// high-water mark) receives the pending exception.
  Future<ManifestVerificationResult> verify({
    required Map<String, dynamic> rawManifest,
    required int installedVersionCode,
    int? highestInstalledVersionCode,
    @Deprecated('Use highestInstalledVersionCode instead.')
    int? highestVerifiedVersionCode,
    String? expectedChannel,
    int? authorizedPendingVersionCode,
    int legacyHighestVerifiedVersionCode = 0,
  }) async {
    final UpdateManifest manifest;
    try {
      manifest = UpdateManifest.fromJson(rawManifest);
    } on FormatException catch (e) {
      return ManifestVerificationResult.invalid(
        errorCode: 'invalid_manifest',
        errorMessage: e.message,
      );
    }

    if (manifest.signatureAlgorithm != 'Ed25519') {
      return ManifestVerificationResult.invalid(
        errorCode: 'unsupported_algorithm',
        errorMessage:
            'Unsupported signature algorithm: ${manifest.signatureAlgorithm}',
      );
    }

    final signatureOk = await _verifyEd25519Signature(manifest);
    if (!signatureOk) {
      return const ManifestVerificationResult.invalid(
        errorCode: 'invalid_signature',
        errorMessage: 'Manifest Ed25519 signature verification failed.',
      );
    }

    if (manifest.packageId != expectedPackageId) {
      return ManifestVerificationResult.invalid(
        errorCode: 'wrong_package_id',
        errorMessage:
            'Unexpected package ID "${manifest.packageId}" (expected "$expectedPackageId").',
      );
    }

    if (expectedChannel != null && manifest.channel != expectedChannel) {
      return ManifestVerificationResult.invalid(
        errorCode: 'wrong_channel',
        errorMessage:
            'Manifest channel "${manifest.channel}" does not match expected "$expectedChannel".',
      );
    }

    if (manifest.versionCode <= 0) {
      return ManifestVerificationResult.invalid(
        errorCode: 'invalid_version_code',
        errorMessage: 'Manifest versionCode must be positive.',
      );
    }

    if (manifest.versionCode == installedVersionCode) {
      return ManifestVerificationResult.invalid(
        errorCode: 'same_version',
        errorMessage:
            'Manifest versionCode (${manifest.versionCode}) matches installed version.',
      );
    }

    if (manifest.versionCode < installedVersionCode) {
      return ManifestVerificationResult.invalid(
        errorCode: 'downgrade_rejected',
        errorMessage:
            'Downgrade rejected: ${manifest.versionCode} < $installedVersionCode.',
      );
    }

    final installedHighWater =
        highestInstalledVersionCode ?? highestVerifiedVersionCode ?? 0;
    final effectiveInstalledHighWater =
        installedVersionCode > installedHighWater
        ? installedVersionCode
        : installedHighWater;

    if (manifest.versionCode <= installedHighWater) {
      return ManifestVerificationResult.invalid(
        errorCode: 'replay_rejected',
        errorMessage:
            'Version replay/rollback rejected: ${manifest.versionCode} <= $installedHighWater.',
      );
    }

    final isExactAuthorizedPending =
        authorizedPendingVersionCode != null &&
        manifest.versionCode == authorizedPendingVersionCode &&
        manifest.versionCode > effectiveInstalledHighWater;

    if (legacyHighestVerifiedVersionCode > installedHighWater &&
        manifest.versionCode <= legacyHighestVerifiedVersionCode &&
        !isExactAuthorizedPending) {
      return ManifestVerificationResult.invalid(
        errorCode: 'replay_rejected',
        errorMessage:
            'Version replay/rollback rejected: ${manifest.versionCode} <= $legacyHighestVerifiedVersionCode.',
      );
    }

    if (installedVersionCode < manifest.minCompatibleVersionCode) {
      return ManifestVerificationResult.invalid(
        errorCode: 'incompatible_version',
        errorMessage:
            'Installed versionCode ($installedVersionCode) is below minCompatibleVersionCode (${manifest.minCompatibleVersionCode}).',
      );
    }

    if (manifest.apkFileSize <= 0) {
      return const ManifestVerificationResult.invalid(
        errorCode: 'invalid_file_size',
        errorMessage: 'Manifest apkFileSize must be greater than zero.',
      );
    }

    if (!_sha256HexRegex.hasMatch(manifest.sha256)) {
      return const ManifestVerificationResult.invalid(
        errorCode: 'invalid_sha256',
        errorMessage: 'Manifest sha256 must be a 64-character hex digest.',
      );
    }

    final filename = manifest.apkFilename;
    if (filename.isEmpty ||
        !filename.endsWith('.apk') ||
        filename.contains('/') ||
        filename.contains(r'\') ||
        filename.contains('..') ||
        filename.contains('\x00') ||
        _whitespaceOrCtrlRegex.hasMatch(filename)) {
      return ManifestVerificationResult.invalid(
        errorCode: 'invalid_apk_filename',
        errorMessage: 'Unsafe or invalid apkFilename: "$filename".',
      );
    }

    final endpoint = manifest.apkEndpoint;
    if (!endpoint.startsWith('/') ||
        endpoint.contains('..') ||
        endpoint.contains('://') ||
        endpoint.contains(r'\') ||
        endpoint.contains('\x00') ||
        _whitespaceOrCtrlRegex.hasMatch(endpoint)) {
      return ManifestVerificationResult.invalid(
        errorCode: 'invalid_apk_endpoint',
        errorMessage: 'Unsafe or invalid apkEndpoint: "$endpoint".',
      );
    }

    return ManifestVerificationResult.valid(
      manifest,
      usedPendingAuthorization: isExactAuthorizedPending,
    );
  }

  Future<bool> _verifyEd25519Signature(UpdateManifest manifest) async {
    try {
      final publicKeyBytes = base64Decode(_publicKeyBase64);
      final signatureBytes = base64Decode(manifest.signature.trim());
      if (publicKeyBytes.length != 32 || signatureBytes.length != 64) {
        return false;
      }

      final canonical = canonicalJson(manifest.toSignedPayloadMap());
      final messageBytes = utf8.encode(canonical);
      final publicKey = SimplePublicKey(
        publicKeyBytes,
        type: KeyPairType.ed25519,
      );
      final signature = Signature(signatureBytes, publicKey: publicKey);
      return await Ed25519().verify(messageBytes, signature: signature);
    } catch (_) {
      return false;
    }
  }
}
