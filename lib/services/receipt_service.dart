import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/errors/app_exception.dart';
import '../data/database/app_database.dart';
import 'native_bridge_service.dart';

/// Result of verifying a stored receipt file's presence and SHA-256 digest.
enum ReceiptIntegrityStatus { valid, missing, corrupted }

/// Callback used to generate a JPEG thumbnail for image receipts.
///
/// Returns `true` when [outputPath] was written successfully.
typedef ReceiptThumbnailGenerator =
    Future<bool> Function(String sourcePath, String outputPath, int maxDim);

/// Manages receipt file storage inside app-private directories alongside
/// Drift metadata rows in `receipt_attachments`.
///
/// Security disclosure:
/// Stored receipt files are **not** individually encrypted at rest on disk
/// (`filesEncryptedAtRest == false`). They reside in the app-private documents
/// directory (`<baseDir>/receipts/`) and are encrypted inside AES-256-GCM
/// WhatMash backups.
class ReceiptService {
  ReceiptService(
    this._db, {
    this._nativeBridge,
    Future<Directory> Function()? baseDirProvider,
    this._thumbnailGenerator,
  }) : _baseDirProvider = baseDirProvider ?? getApplicationDocumentsDirectory;

  /// Honest disclosure: receipt files live in app-private storage and are
  /// encrypted only when bundled into AES-256-GCM backups.
  static const bool filesEncryptedAtRest = false;

  /// Maximum permitted attachment size (15 MB).
  static const int maxFileSizeBytes = 15 * 1024 * 1024;

  /// Allowed lowercase file extensions (without leading dot).
  static const Set<String> allowedExtensions = {
    'jpg',
    'jpeg',
    'png',
    'webp',
    'pdf',
  };

  /// Maximum width/height in pixels for generated image thumbnails.
  static const int defaultThumbnailMaxDim = 320;

  static const String _receiptsDirName = 'receipts';
  static const String _thumbsDirName = 'thumbs';

  static final Random _secureRandom = Random.secure();

  final AppDatabase _db;
  // Held for optional future native thumbnail integration without coupling to
  // in-flight edits in native_bridge_service.dart.
  // ignore: unused_field
  final NativeBridgeService? _nativeBridge;
  final Future<Directory> Function() _baseDirProvider;
  final ReceiptThumbnailGenerator? _thumbnailGenerator;

  /// Returns the normalized MIME type for an allowed extension, or `null`.
  static String? mimeTypeForExtension(String ext) {
    return switch (ext.toLowerCase()) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'webp' => 'image/webp',
      'pdf' => 'application/pdf',
      _ => null,
    };
  }

  /// Attaches a receipt from an existing [sourceFile] on disk.
  ///
  /// Validates existence, non-empty size, `<= maxFileSizeBytes`, and allowed
  /// extension before reading bytes, computing SHA-256, and writing atomically
  /// into app-private storage.
  Future<ReceiptAttachment> attachFromFile({
    required File sourceFile,
    int? transactionId,
    int? categoryId,
    DateTime? receiptDate,
    String? notes,
  }) async {
    if (!await sourceFile.exists()) {
      throw const ValidationException(
        'Selected receipt file does not exist.',
        code: 'receipt_missing_source',
      );
    }

    final fileLength = await sourceFile.length();
    if (fileLength <= 0) {
      throw const ValidationException(
        'Receipt file is empty.',
        code: 'receipt_empty',
      );
    }
    if (fileLength > maxFileSizeBytes) {
      throw const ValidationException(
        'Receipt file exceeds the 15 MB size limit.',
        code: 'receipt_too_large',
      );
    }

    final originalName = p.basename(sourceFile.path);
    _extractAndValidateExtension(originalName);

    final bytes = await sourceFile.readAsBytes();
    return attachFromBytes(
      bytes: bytes,
      originalFileName: originalName,
      transactionId: transactionId,
      categoryId: categoryId,
      receiptDate: receiptDate,
      notes: notes,
    );
  }

  /// Attaches a receipt from in-memory [bytes].
  ///
  /// Validates non-empty size, `<= maxFileSizeBytes`, and allowed extension.
  /// Writes atomically using a `.tmp` file followed by rename inside the
  /// canonicalized `<baseDir>/receipts/` directory.
  Future<ReceiptAttachment> attachFromBytes({
    required List<int> bytes,
    required String originalFileName,
    int? transactionId,
    int? categoryId,
    DateTime? receiptDate,
    String? notes,
  }) async {
    if (bytes.isEmpty) {
      throw const ValidationException(
        'Receipt file is empty.',
        code: 'receipt_empty',
      );
    }
    if (bytes.length > maxFileSizeBytes) {
      throw const ValidationException(
        'Receipt file exceeds the 15 MB size limit.',
        code: 'receipt_too_large',
      );
    }

    final sanitizedDisplayName = _sanitizeDisplayFileName(originalFileName);
    final ext = _extractAndValidateExtension(sanitizedDisplayName);
    final mimeType = mimeTypeForExtension(ext)!;

    await _validateForeignKeys(
      transactionId: transactionId,
      categoryId: categoryId,
    );

    final receiptsDir = await _ensureReceiptsDir();
    final thumbsDir = await _ensureThumbsDir(receiptsDir);
    final rootCanonical = _canonicalizeDir(receiptsDir);

    final stem = _generateStem();
    final storedName = '$stem.$ext';
    final relativePath = storedName;
    final targetPath = _resolveSafePath(rootCanonical, relativePath);
    final tempPath = _resolveSafePath(rootCanonical, '.$storedName.tmp');

    final digest = sha256.convert(bytes).toString().toLowerCase();

    final tempFile = File(tempPath);
    final targetFile = File(targetPath);
    File? createdThumbFile;
    String? thumbRelativePath;

    try {
      await tempFile.writeAsBytes(bytes, flush: true);
      await tempFile.rename(targetFile.path);

      // Verify post-write canonical target still resides within receipts/.
      _verifyExistingFileWithinRoot(rootCanonical, targetFile);

      if (ext != 'pdf' && _thumbnailGenerator != null) {
        final thumbFileName = 'thumb_$stem.jpg';
        final candidateThumbRel = '$_thumbsDirName/$thumbFileName';
        final thumbPath = _resolveSafePath(rootCanonical, candidateThumbRel);
        try {
          if (!await thumbsDir.exists()) {
            await thumbsDir.create(recursive: true);
          }
          final ok = await _thumbnailGenerator(
            targetFile.path,
            thumbPath,
            defaultThumbnailMaxDim,
          );
          final thumbFile = File(thumbPath);
          if (ok &&
              await thumbFile.exists() &&
              (await thumbFile.length()) > 0) {
            _verifyExistingFileWithinRoot(rootCanonical, thumbFile);
            createdThumbFile = thumbFile;
            thumbRelativePath = candidateThumbRel;
          } else if (await thumbFile.exists()) {
            await thumbFile.delete();
          }
        } catch (_) {
          // Thumbnail failure is non-fatal (e.g., non-Android host or decoder error).
          final thumbFile = File(thumbPath);
          if (await thumbFile.exists()) {
            try {
              await thumbFile.delete();
            } catch (_) {}
          }
        }
      }

      final now = DateTime.now();
      final trimmedNotes = notes?.trim();
      final insertedId = await _db
          .into(_db.receiptAttachments)
          .insert(
            ReceiptAttachmentsCompanion.insert(
              transactionId: Value(transactionId),
              categoryId: Value(categoryId),
              fileName: sanitizedDisplayName,
              mimeType: mimeType,
              relativePath: relativePath,
              thumbnailRelativePath: Value(thumbRelativePath),
              fileSizeBytes: bytes.length,
              sha256: digest,
              receiptDate: Value(receiptDate),
              notes: Value(
                trimmedNotes == null || trimmedNotes.isEmpty
                    ? null
                    : trimmedNotes,
              ),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );

      return await (_db.select(
        _db.receiptAttachments,
      )..where((r) => r.id.equals(insertedId))).getSingle();
    } catch (e) {
      // Clean up temporary or unreferenced files if insertion fails.
      if (await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
      if (await targetFile.exists()) {
        try {
          await targetFile.delete();
        } catch (_) {}
      }
      if (createdThumbFile != null && await createdThumbFile.exists()) {
        try {
          await createdThumbFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Verifies the stored receipt file exists within `receipts/` and matches its
  /// recorded SHA-256 digest.
  Future<ReceiptIntegrityStatus> verifyIntegrity(int receiptId) async {
    final row = await (_db.select(
      _db.receiptAttachments,
    )..where((r) => r.id.equals(receiptId))).getSingleOrNull();
    if (row == null) return ReceiptIntegrityStatus.missing;

    final File file;
    try {
      file = await resolveFile(row);
    } on ValidationException {
      return ReceiptIntegrityStatus.corrupted;
    }

    if (!await file.exists()) {
      return ReceiptIntegrityStatus.missing;
    }

    try {
      final digest = await sha256.bind(file.openRead()).first;
      return digest.toString().toLowerCase() == row.sha256.toLowerCase()
          ? ReceiptIntegrityStatus.valid
          : ReceiptIntegrityStatus.corrupted;
    } catch (_) {
      return ReceiptIntegrityStatus.corrupted;
    }
  }

  /// Deletes a receipt row and its stored main & thumbnail files.
  ///
  /// Throws [ValidationException] with `code: 'receipt_linked'` when the
  /// receipt is linked to a transaction and [confirmLinkedDeletion] is `false`.
  Future<void> deleteReceipt(
    int receiptId, {
    bool confirmLinkedDeletion = false,
  }) async {
    final row = await (_db.select(
      _db.receiptAttachments,
    )..where((r) => r.id.equals(receiptId))).getSingleOrNull();
    if (row == null) {
      throw const ValidationException(
        'Receipt not found.',
        code: 'receipt_not_found',
      );
    }

    if (row.transactionId != null && !confirmLinkedDeletion) {
      throw const ValidationException(
        'This receipt is linked to a transaction. Confirm deletion to remove it.',
        code: 'receipt_linked',
      );
    }

    File? mainFile;
    File? thumbFile;
    try {
      mainFile = await resolveFile(row);
    } on ValidationException {
      mainFile = null;
    }
    try {
      thumbFile = await resolveThumbnailFile(row);
    } on ValidationException {
      thumbFile = null;
    }

    await (_db.delete(
      _db.receiptAttachments,
    )..where((r) => r.id.equals(receiptId))).go();

    if (mainFile != null && await mainFile.exists()) {
      try {
        await mainFile.delete();
      } catch (_) {}
    }
    if (thumbFile != null && await thumbFile.exists()) {
      try {
        await thumbFile.delete();
      } catch (_) {}
    }
  }

  /// Finds files inside `<baseDir>/receipts/` (including `thumbs/`) that are not
  /// referenced by any row in `receipt_attachments`.
  Future<List<File>> findOrphanFiles() async {
    final receiptsDir = await _ensureReceiptsDir();
    final rootCanonical = _canonicalizeDir(receiptsDir);
    final rows = await _db.select(_db.receiptAttachments).get();

    final referencedPaths = <String>{};
    for (final row in rows) {
      try {
        final main = _resolveSafePath(rootCanonical, row.relativePath);
        referencedPaths.add(p.normalize(main));
        final mainFile = File(main);
        if (mainFile.existsSync()) {
          referencedPaths.add(p.normalize(mainFile.resolveSymbolicLinksSync()));
        }
      } on ValidationException {
        // Ignore malformed paths in DB; they cannot match valid files.
      }
      final thumbRel = row.thumbnailRelativePath;
      if (thumbRel != null && thumbRel.isNotEmpty) {
        try {
          final thumb = _resolveSafePath(rootCanonical, thumbRel);
          referencedPaths.add(p.normalize(thumb));
          final thumbFile = File(thumb);
          if (thumbFile.existsSync()) {
            referencedPaths.add(
              p.normalize(thumbFile.resolveSymbolicLinksSync()),
            );
          }
        } on ValidationException {
          // Ignore malformed paths.
        }
      }
    }

    final orphans = <File>[];
    await for (final entity in receiptsDir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final normalized = p.normalize(p.absolute(entity.path));
      if (!p.isWithin(rootCanonical, normalized)) continue;

      String canonical = normalized;
      try {
        canonical = p.normalize(entity.resolveSymbolicLinksSync());
      } catch (_) {}

      if (!referencedPaths.contains(normalized) &&
          !referencedPaths.contains(canonical)) {
        orphans.add(entity);
      }
    }
    return orphans;
  }

  /// Deletes all unreferenced files found by [findOrphanFiles].
  ///
  /// Returns the number of orphan files deleted.
  Future<int> cleanOrphanFiles() async {
    final orphans = await findOrphanFiles();
    var deletedCount = 0;
    for (final file in orphans) {
      try {
        if (await file.exists()) {
          await file.delete();
          deletedCount++;
        }
      } catch (_) {
        // Continue deleting remaining orphan files.
      }
    }
    return deletedCount;
  }

  /// Computes total disk usage (in bytes) of all files inside `receipts/`.
  Future<int> getStorageUsageBytes() async {
    final receiptsDir = await _ensureReceiptsDir();
    var total = 0;
    await for (final entity in receiptsDir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is File) {
        try {
          total += await entity.length();
        } catch (_) {}
      }
    }
    return total;
  }

  /// Safely resolves the stored receipt's main file path within `receipts/`.
  ///
  /// Throws [ValidationException] with `code: 'invalid_receipt_path'` if the
  /// relative path attempts directory traversal or symlink escape.
  Future<File> resolveFile(ReceiptAttachment receipt) async {
    final receiptsDir = await _ensureReceiptsDir();
    final rootCanonical = _canonicalizeDir(receiptsDir);
    final resolvedPath = _resolveSafePath(rootCanonical, receipt.relativePath);
    final file = File(resolvedPath);
    if (file.existsSync()) {
      _verifyExistingFileWithinRoot(rootCanonical, file);
    }
    return file;
  }

  /// Safely resolves the stored receipt's thumbnail file, or `null` if none.
  Future<File?> resolveThumbnailFile(ReceiptAttachment receipt) async {
    final rel = receipt.thumbnailRelativePath;
    if (rel == null || rel.trim().isEmpty) return null;
    final receiptsDir = await _ensureReceiptsDir();
    final rootCanonical = _canonicalizeDir(receiptsDir);
    final resolvedPath = _resolveSafePath(rootCanonical, rel);
    final file = File(resolvedPath);
    if (file.existsSync()) {
      _verifyExistingFileWithinRoot(rootCanonical, file);
    }
    return file;
  }

  /// Watches receipt attachments matching optional filters.
  Stream<List<ReceiptAttachment>> watchReceipts({
    int? transactionId,
    int? categoryId,
  }) {
    final query = _db.select(_db.receiptAttachments);
    if (transactionId != null) {
      query.where((r) => r.transactionId.equals(transactionId));
    }
    if (categoryId != null) {
      query.where((r) => r.categoryId.equals(categoryId));
    }
    query.orderBy([
      (r) => OrderingTerm(expression: r.receiptDate, mode: OrderingMode.desc),
      (r) => OrderingTerm(expression: r.createdAt, mode: OrderingMode.desc),
      (r) => OrderingTerm(expression: r.id, mode: OrderingMode.desc),
    ]);
    return query.watch();
  }

  /// Fetches receipt attachments matching optional metadata and date filters.
  Future<List<ReceiptAttachment>> getReceipts({
    int? transactionId,
    int? categoryId,
    DateTime? start,
    DateTime? end,
  }) async {
    final query = _db.select(_db.receiptAttachments);
    if (transactionId != null) {
      query.where((r) => r.transactionId.equals(transactionId));
    }
    if (categoryId != null) {
      query.where((r) => r.categoryId.equals(categoryId));
    }
    query.orderBy([
      (r) => OrderingTerm(expression: r.receiptDate, mode: OrderingMode.desc),
      (r) => OrderingTerm(expression: r.createdAt, mode: OrderingMode.desc),
      (r) => OrderingTerm(expression: r.id, mode: OrderingMode.desc),
    ]);

    final rows = await query.get();
    if (start == null && end == null) return rows;

    return rows.where((r) {
      final effectiveDate = r.receiptDate ?? r.createdAt;
      if (start != null && effectiveDate.isBefore(start)) return false;
      if (end != null && effectiveDate.isAfter(end)) return false;
      return true;
    }).toList();
  }

  /// Fetches a single receipt attachment by [id], or `null` if missing.
  Future<ReceiptAttachment?> getReceiptById(int id) {
    return (_db.select(
      _db.receiptAttachments,
    )..where((r) => r.id.equals(id))).getSingleOrNull();
  }

  // ---------------------------------------------------------------------------
  // Internal validation & path-safety helpers
  // ---------------------------------------------------------------------------

  Future<void> _validateForeignKeys({
    int? transactionId,
    int? categoryId,
  }) async {
    if (transactionId != null) {
      final tx = await (_db.select(
        _db.transactions,
      )..where((t) => t.id.equals(transactionId))).getSingleOrNull();
      if (tx == null) {
        throw const ValidationException(
          'Referenced transaction does not exist.',
          code: 'receipt_invalid_transaction',
        );
      }
    }
    if (categoryId != null) {
      final cat = await (_db.select(
        _db.categories,
      )..where((c) => c.id.equals(categoryId))).getSingleOrNull();
      if (cat == null) {
        throw const ValidationException(
          'Referenced category does not exist.',
          code: 'receipt_invalid_category',
        );
      }
    }
  }

  Future<Directory> _ensureReceiptsDir() async {
    final baseDir = await _baseDirProvider();
    final dir = Directory(p.join(baseDir.path, _receiptsDirName));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> _ensureThumbsDir(Directory receiptsDir) async {
    final dir = Directory(p.join(receiptsDir.path, _thumbsDirName));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  String _canonicalizeDir(Directory dir) {
    try {
      return p.normalize(dir.resolveSymbolicLinksSync());
    } catch (_) {
      return p.normalize(p.absolute(dir.path));
    }
  }

  String _resolveSafePath(String rootCanonical, String relativePath) {
    final trimmed = relativePath.trim();
    if (trimmed.isEmpty ||
        trimmed.contains('\x00') ||
        trimmed.contains('\\') ||
        trimmed.startsWith('/') ||
        p.isAbsolute(trimmed)) {
      throw const ValidationException(
        'Invalid receipt storage path.',
        code: 'invalid_receipt_path',
      );
    }

    final segments = p.posix.split(trimmed);
    if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw const ValidationException(
        'Path traversal detected in receipt storage path.',
        code: 'invalid_receipt_path',
      );
    }

    final candidate = p.normalize(p.joinAll([rootCanonical, ...segments]));
    if (!p.isWithin(rootCanonical, candidate)) {
      throw const ValidationException(
        'Resolved receipt path escapes private storage directory.',
        code: 'invalid_receipt_path',
      );
    }
    return candidate;
  }

  void _verifyExistingFileWithinRoot(String rootCanonical, File file) {
    try {
      final resolved = p.normalize(file.resolveSymbolicLinksSync());
      if (!p.isWithin(rootCanonical, resolved)) {
        throw const ValidationException(
          'Receipt file resolves outside private storage directory.',
          code: 'invalid_receipt_path',
        );
      }
    } on FileSystemException {
      throw const ValidationException(
        'Unable to verify receipt file path safety.',
        code: 'invalid_receipt_path',
      );
    }
  }

  String _sanitizeDisplayFileName(String originalFileName) {
    final stripped = originalFileName
        .replaceAll('\\', '/')
        .replaceAll('\x00', '')
        .trim();
    final base = p.posix.basename(stripped).trim();
    if (base.isEmpty || base == '.' || base == '..') {
      throw const ValidationException(
        'Invalid receipt file name.',
        code: 'invalid_file_name',
      );
    }
    if (base.length <= 255) return base;
    final ext = p.extension(base);
    final maxStem = 255 - ext.length;
    if (maxStem <= 0) return base.substring(0, 255);
    return '${base.substring(0, maxStem)}$ext';
  }

  String _extractAndValidateExtension(String fileName) {
    final dotIdx = fileName.lastIndexOf('.');
    if (dotIdx < 0 || dotIdx == fileName.length - 1) {
      throw const ValidationException(
        'Receipt file must have an allowed extension (jpg, jpeg, png, webp, pdf).',
        code: 'invalid_file_type',
      );
    }
    final ext = fileName.substring(dotIdx + 1).toLowerCase();
    if (!allowedExtensions.contains(ext)) {
      throw ValidationException(
        'Unsupported receipt file extension ".$ext". Allowed: ${allowedExtensions.join(', ')}.',
        code: 'invalid_file_type',
      );
    }
    return ext;
  }

  String _generateStem() {
    final epochMs = DateTime.now().millisecondsSinceEpoch;
    final hexBuf = StringBuffer();
    for (var i = 0; i < 12; i++) {
      hexBuf.write(_secureRandom.nextInt(16).toRadixString(16));
    }
    return 'rcpt_${epochMs}_$hexBuf';
  }
}
