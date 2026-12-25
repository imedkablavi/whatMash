import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/core/statements/generic_csv_statement_parser.dart';
import 'package:whatmash/core/statements/generic_excel_statement_parser.dart';
import 'package:whatmash/core/statements/pdf_statement_parser.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/services/statements/statement_import_service.dart';

Uint8List _buildZipBytes(Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, data) {
    archive.addFile(ArchiveFile(name, data.length, data));
  });
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _buildPdfWithStream(
  List<int> streamBytes, {
  String filter = '/FlateDecode',
}) {
  final header = utf8.encode(
    '%PDF-1.4\n'
    '1 0 obj << /Length ${streamBytes.length} /Filter $filter >>\n'
    'stream\n',
  );
  final footer = utf8.encode('\nendstream\nendobj\n%%EOF\n');
  final builder = BytesBuilder(copy: false)
    ..add(header)
    ..add(streamBytes)
    ..add(footer);
  return builder.toBytes();
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('Bounded XLSX statement parser', () {
    final parser = GenericExcelStatementParser();

    test('rejects XLSX with excessive ZIP entry count (>256)', () {
      final entries = <String, List<int>>{
        for (var i = 0; i < 270; i++) 'xl/extra_$i.xml': utf8.encode('<x/>'),
      };
      final result = parser.parse(
        fileName: 'many_entries.xlsx',
        bytes: _buildZipBytes(entries),
      );
      expect(result.sections, isEmpty);
      expect(result.warnings, contains('xlsx_too_many_entries'));
    });

    test('rejects small XLSX zip bomb with huge uncompressed XML entry', () {
      // 16 MB of zeros compresses down to ~16 KB (>100:1 ratio & >15 MB entry cap).
      final hugeXml = Uint8List(16 * 1024 * 1024);
      final bombBytes = _buildZipBytes({'xl/worksheets/sheet1.xml': hugeXml});
      expect(bombBytes.length, lessThan(200 * 1024));

      final result = parser.parse(fileName: 'bomb.xlsx', bytes: bombBytes);
      expect(result.sections, isEmpty);
      expect(
        result.warnings.any(
          (w) =>
              w == 'xlsx_uncompressed_size_exceeded' ||
              w == 'xlsx_compression_ratio_exceeded',
        ),
        isTrue,
      );
    });

    test('rejects XLSX with forged/lying ZIP header sizes during extraction', () {
      // Create a 16 MB repeating payload so deflate ratio stays high,
      // then zero out the uncompressed size field in the central directory
      // so pre-checks alone cannot catch it — streaming sink MUST abort.
      final hugeXml = List<int>.filled(16 * 1024 * 1024, 0x41);
      final zip = Uint8List.fromList(
        _buildZipBytes({'xl/worksheets/sheet1.xml': hugeXml}),
      );
      // Locate CD file header signature 0x02014b50 and patch uncompressed size to 100.
      var patched = false;
      for (var i = 0; i + 28 < zip.length; i++) {
        if (zip[i] == 0x50 &&
            zip[i + 1] == 0x4B &&
            zip[i + 2] == 0x01 &&
            zip[i + 3] == 0x02) {
          // Offset 24..28 in central directory header is uncompressed size (LE).
          zip[i + 24] = 100;
          zip[i + 25] = 0;
          zip[i + 26] = 0;
          zip[i + 27] = 0;
          patched = true;
          break;
        }
      }
      expect(patched, isTrue);

      final result = parser.parse(fileName: 'lying_bomb.xlsx', bytes: zip);
      expect(result.sections, isEmpty);
      expect(
        result.warnings.any(
          (w) =>
              w == 'xlsx_uncompressed_size_exceeded' ||
              w == 'xlsx_compression_ratio_exceeded',
        ),
        isTrue,
      );
    });

    test('fails gracefully on corrupted XLSX bytes', () {
      final result = parser.parse(
        fileName: 'corrupt.xlsx',
        bytes: Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, 1, 2, 3, 4]),
      );
      expect(result.sections, isEmpty);
      expect(result.warnings, isNotEmpty);
    });
  });

  group('Bounded PDF statement parser', () {
    final parser = PdfStatementParser();

    test('aborts safely on PDF FlateDecode (zlib) expansion bomb', () {
      // 7 MB of zeros exceeds 5 MB per-stream cap.
      final bomb = zlib.encode(Uint8List(7 * 1024 * 1024));
      final pdf = _buildPdfWithStream(bomb);
      expect(pdf.length, lessThan(50 * 1024));

      final result = parser.parse(fileName: 'zlib_bomb.pdf', bytes: pdf);
      expect(result.sections, isEmpty);
      expect(result.warnings, contains('pdf_decompression_limit_exceeded'));
    });

    test('aborts safely on PDF raw-deflate expansion bomb', () {
      final bomb = ZLibCodec(raw: true).encode(Uint8List(7 * 1024 * 1024));
      final pdf = _buildPdfWithStream(bomb);
      expect(pdf.length, lessThan(50 * 1024));

      final result = parser.parse(fileName: 'raw_deflate_bomb.pdf', bytes: pdf);
      expect(result.sections, isEmpty);
      expect(result.warnings, contains('pdf_decompression_limit_exceeded'));
    });

    test('fails gracefully on corrupted PDF bytes', () {
      final result = parser.parse(
        fileName: 'corrupt.pdf',
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nnot valid pdf')),
      );
      expect(result.sections, isEmpty);
    });
  });

  group('Bounded CSV statement parser & staging guard', () {
    final parser = GenericCsvStatementParser();

    test('rejects CSV exceeding 20 MB file size cap', () {
      final huge = Uint8List(GenericCsvStatementParser.maxFileBytes + 1);
      final result = parser.parse(fileName: 'huge.csv', bytes: huge);
      expect(result.sections, isEmpty);
      expect(result.warnings, contains('statement_file_too_large'));
    });

    test('rejects CSV exceeding max row limit (>50,000 rows)', () {
      final buf = StringBuffer('Tarih;Açıklama;Tutar\n');
      for (var i = 0; i < 50005; i++) {
        buf.writeln('01.01.2026;Row $i;-1.00');
      }
      final result = parser.parse(
        fileName: 'many_rows.csv',
        bytes: Uint8List.fromList(utf8.encode(buf.toString())),
      );
      expect(result.sections, isEmpty);
      expect(result.warnings, contains('csv_row_limit_exceeded'));
    });

    test('rejects CSV exceeding max column limit (>128 cols)', () {
      final line = List.generate(135, (i) => 'c$i').join(';');
      final result = parser.parse(
        fileName: 'many_cols.csv',
        bytes: Uint8List.fromList(utf8.encode('$line\n')),
      );
      expect(result.sections, isEmpty);
      expect(result.warnings, contains('csv_column_limit_exceeded'));
    });

    test('rejects CSV exceeding max field length (>16,384 chars)', () {
      final hugeField = 'A' * 17000;
      final result = parser.parse(
        fileName: 'huge_field.csv',
        bytes: Uint8List.fromList(
          utf8.encode('Tarih;Açıklama;Tutar\n01.01.2026;$hugeField;-1.00\n'),
        ),
      );
      expect(result.sections, isEmpty);
      expect(result.warnings, contains('csv_field_limit_exceeded'));
    });

    test(
      'StatementImportService.stageFileBytes rejects >20 MB with zero DB writes',
      () async {
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
        final service = StatementImportService(db);
        final batchId = await service.createBatch();

        final oversized = Uint8List(
          StatementImportService.maxStatementFileBytes + 1,
        );
        await expectLater(
          service.stageFileBytes(
            batchId: batchId,
            fileName: 'oversized.csv',
            bytes: oversized,
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'statement_file_too_large',
            ),
          ),
        );
        expect(await db.select(db.statementImportFiles).get(), isEmpty);
        expect(await db.select(db.transactions).get(), isEmpty);
      },
    );
  });
}
