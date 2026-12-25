import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart'
    show OpeningDetails, QueryExecutorUser, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/core/statements/statement_models.dart';
import 'package:whatmash/core/statements/statement_parser_registry.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/recurring_repository.dart';
import 'package:whatmash/data/repositories/subscription_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/backup_service.dart';
import 'package:whatmash/services/report_service.dart';
import 'package:whatmash/services/statements/statement_classifier.dart';
import 'package:whatmash/services/statements/statement_import_service.dart';

// -----------------------------------------------------------------------------
// Synthetic Test Statement Builders (100% synthetic — no real user data)
// -----------------------------------------------------------------------------

Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));

/// Escapes XML special characters.
String _xmlEsc(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

/// Converts 0-based column index to Excel column letter (A, B, ..., Z, AA...).
String _colLetters(int colIndex) {
  var n = colIndex + 1;
  final buf = StringBuffer();
  while (n > 0) {
    final rem = (n - 1) % 26;
    buf.writeCharCode(65 + rem);
    n = (n - 1) ~/ 26;
  }
  return buf.toString().split('').reversed.join();
}

/// Builds a REAL valid zipped `.xlsx` workbook in memory using `package:archive`
/// with sharedStrings, workbook.xml, rels, and one or more worksheets.
Uint8List _buildSyntheticXlsx(Map<String, List<List<String>>> sheets) {
  final sharedStrings = <String>[];
  final sharedIndex = <String, int>{};

  int intern(String value) {
    return sharedIndex.putIfAbsent(value, () {
      sharedStrings.add(value);
      return sharedStrings.length - 1;
    });
  }

  final sheetNames = sheets.keys.toList();
  final archive = Archive();

  void addXml(String path, String xml) {
    final bytes = utf8.encode(xml);
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  final contentTypeOverrides = StringBuffer();
  final workbookSheets = StringBuffer();
  final workbookRels = StringBuffer();

  for (var i = 0; i < sheetNames.length; i++) {
    final sheetNum = i + 1;
    final name = sheetNames[i];
    final rows = sheets[name]!;

    contentTypeOverrides.write(
      '<Override PartName="/xl/worksheets/sheet$sheetNum.xml" '
      'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>',
    );
    workbookSheets.write(
      '<sheet name="${_xmlEsc(name)}" sheetId="$sheetNum" r:id="rId$sheetNum"/>',
    );
    workbookRels.write(
      '<Relationship Id="rId$sheetNum" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" '
      'Target="worksheets/sheet$sheetNum.xml"/>',
    );

    final sheetData = StringBuffer();
    for (var r = 0; r < rows.length; r++) {
      final row = rows[r];
      sheetData.write('<row r="${r + 1}">');
      for (var c = 0; c < row.length; c++) {
        final cellRef = '${_colLetters(c)}${r + 1}';
        final sIdx = intern(row[c]);
        sheetData.write('<c r="$cellRef" t="s"><v>$sIdx</v></c>');
      }
      sheetData.write('</row>');
    }

    addXml(
      'xl/worksheets/sheet$sheetNum.xml',
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
          '<sheetData>$sheetData</sheetData>'
          '</worksheet>',
    );
  }

  final ssRelId = sheetNames.length + 1;
  workbookRels.write(
    '<Relationship Id="rId$ssRelId" '
    'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" '
    'Target="sharedStrings.xml"/>',
  );

  final ssItems = sharedStrings
      .map((s) => '<si><t>${_xmlEsc(s)}</t></si>')
      .join();

  addXml(
    '[Content_Types].xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/sharedStrings.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>'
        '$contentTypeOverrides'
        '</Types>',
  );

  addXml(
    '_rels/.rels',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" '
        'Target="xl/workbook.xml"/>'
        '</Relationships>',
  );

  addXml(
    'xl/workbook.xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets>$workbookSheets</sheets>'
        '</workbook>',
  );

  addXml(
    'xl/_rels/workbook.xml.rels',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '$workbookRels'
        '</Relationships>',
  );

  addXml(
    'xl/sharedStrings.xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'count="${sharedStrings.length}" uniqueCount="${sharedStrings.length}">'
        '$ssItems'
        '</sst>',
  );

  final encoded = ZipEncoder().encode(archive);
  return Uint8List.fromList(encoded);
}

String _pdfEsc(String s) =>
    s.replaceAll('\\', '\\\\').replaceAll('(', '\\(').replaceAll(')', '\\)');

/// Builds a REAL text PDF with a `/FlateDecode` zlib-compressed content stream.
Uint8List _buildSyntheticTextPdf(List<String> lines) {
  final contentBuf = StringBuffer('BT\n/F1 10 Tf\n');
  var y = 760;
  for (final line in lines) {
    contentBuf.writeln('1 0 0 1 40 $y Tm (${_pdfEsc(line)}) Tj');
    y -= 14;
  }
  contentBuf.writeln('ET');
  final compressed = zlib.encode(latin1.encode(contentBuf.toString()));

  final out = BytesBuilder();
  out.add(latin1.encode('%PDF-1.4\n'));
  out.add(
    latin1.encode('1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n'),
  );
  out.add(
    latin1.encode(
      '2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n',
    ),
  );
  out.add(
    latin1.encode(
      '3 0 obj\n<< /Type /Page /Parent 2 0 R /Contents 4 0 R >>\nendobj\n',
    ),
  );
  out.add(
    latin1.encode(
      '4 0 obj\n<< /Length ${compressed.length} /Filter /FlateDecode >>\nstream\n',
    ),
  );
  out.add(compressed);
  out.add(latin1.encode('\nendstream\nendobj\n%%EOF\n'));
  return out.toBytes();
}

/// Builds a REAL scanned image-only PDF with NO text content streams.
Uint8List _buildSyntheticScannedPdf() {
  final fakeImageBytes = Uint8List.fromList(List<int>.generate(64, (i) => i));
  final out = BytesBuilder();
  out.add(latin1.encode('%PDF-1.4\n'));
  out.add(
    latin1.encode('1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n'),
  );
  out.add(
    latin1.encode(
      '2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n',
    ),
  );
  out.add(
    latin1.encode(
      '3 0 obj\n<< /Type /Page /Parent 2 0 R /Resources << /XObject << /Im0 4 0 R >> >> >>\nendobj\n',
    ),
  );
  out.add(
    latin1.encode(
      '4 0 obj\n<< /Type /XObject /Subtype /Image /Width 10 /Height 10 '
      '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Length ${fakeImageBytes.length} >>\nstream\n',
    ),
  );
  out.add(fakeImageBytes);
  out.add(latin1.encode('\nendstream\nendobj\n%%EOF\n'));
  return out.toBytes();
}

/// Generates a realistic synthetic Ziraat Bankası CSV statement.
Uint8List _buildZiraatCsv({
  required String maskedAccount,
  String currency = 'TRY',
  String? openingBalance,
  String? closingBalance,
  required List<String> txRows,
}) {
  final buf = StringBuffer()
    ..writeln('T.C. Ziraat Bankası;;;;;;;')
    ..writeln('Hesap No: $maskedAccount;;;;;;;')
    ..writeln('Para Birimi: $currency;;;;;;;');
  if (openingBalance != null) {
    buf.writeln('Açılış Bakiyesi;;;;;;;$openingBalance');
  }
  buf.writeln(
    'Tarih;Valör;Fiş No;Dekont No;Açıklama;Borç;Alacak;Bakiye;Para Birimi',
  );
  for (final row in txRows) {
    buf.writeln(row);
  }
  if (closingBalance != null) {
    buf.writeln('Kapanış Bakiyesi;;;;;;;$closingBalance');
  }
  return _utf8(buf.toString());
}

Uint8List _buildVakifCsv({
  required String maskedAccount,
  String currency = 'TRY',
  String? openingBalance,
  String? closingBalance,
  required List<String> txRows,
}) {
  final buf = StringBuffer()
    ..writeln('Türkiye Vakıflar Bankası;;;;;')
    ..writeln('Hesap No: $maskedAccount;;;;;')
    ..writeln('Para Birimi: $currency;;;;;');
  if (openingBalance != null) {
    buf.writeln('Açılış Bakiyesi;;;;;$openingBalance');
  }
  buf.writeln('İşlem Tarihi;Fiş No;İşlem Açıklaması;Çıkış;Giriş;Bakiye');
  for (final row in txRows) {
    buf.writeln(row);
  }
  if (closingBalance != null) {
    buf.writeln('Kapanış Bakiyesi;;;;;$closingBalance');
  }
  return _utf8(buf.toString());
}

Uint8List _buildYapiKrediCsv({
  required String maskedAccount,
  String currency = 'TRY',
  String? openingBalance,
  String? closingBalance,
  required List<String> txRows,
}) {
  final buf = StringBuffer()
    ..writeln('Yapı ve Kredi Bankası;;;;;;')
    ..writeln('Hesap No: $maskedAccount;;;;;;')
    ..writeln('Para Birimi: $currency;;;;;;');
  if (openingBalance != null) {
    buf.writeln('Açılış Bakiyesi;;;;;;$openingBalance');
  }
  buf.writeln(
    'İşlem Tarihi;İşlem Saati;Kanal;Referans No;Açıklama;Tutar;Bakiye',
  );
  for (final row in txRows) {
    buf.writeln(row);
  }
  if (closingBalance != null) {
    buf.writeln('Kapanış Bakiyesi;;;;;;$closingBalance');
  }
  return _utf8(buf.toString());
}

// -----------------------------------------------------------------------------
// Backup / Migration Helpers
// -----------------------------------------------------------------------------

dynamic _canonicalize(dynamic value) {
  if (value is Map) {
    final sortedKeys = value.keys.map((k) => k.toString()).toList()..sort();
    return {for (final k in sortedKeys) k: _canonicalize(value[k])};
  }
  if (value is List) return value.map(_canonicalize).toList();
  return value;
}

String _sha256Checksum(Map<String, List<Map<String, dynamic>>> data) {
  return crypto.sha256
      .convert(utf8.encode(jsonEncode(_canonicalize(data))))
      .toString();
}

class _V2RawUser implements QueryExecutorUser {
  const _V2RawUser();

  @override
  int get schemaVersion => 2;

  @override
  Future<void> beforeOpen(dynamic executor, OpeningDetails details) async {}
}

// -----------------------------------------------------------------------------
// Test Suite Covering ALL 22 Required Scenarios
// -----------------------------------------------------------------------------

void main() {
  late AppDatabase db;
  late BankAccountRepository bankRepo;
  late TransactionRepository txRepo;
  late DebtRepository debtRepo;
  late RecurringRepository recurringRepo;
  late SubscriptionRepository subRepo;
  late ReportService reportService;
  late StatementImportService importService;

  late int ziraatBankId;
  late int vakifBankId;
  late int ykbBankId;

  late int ziraat5001Try;
  late int ziraat5002Try;
  late int ziraat5003Usd;

  late int vakif7001Try;
  late int vakif7002Try;
  late int vakif7003Usd;

  late int ykb9001Try;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bankRepo = BankAccountRepository(db);
    txRepo = TransactionRepository(db);
    debtRepo = DebtRepository(db);
    recurringRepo = RecurringRepository(db);
    subRepo = SubscriptionRepository(db);
    reportService = ReportService(db);
    importService = StatementImportService(db);

    ziraatBankId = await bankRepo.createBank(name: 'Ziraat Bankası');
    vakifBankId = await bankRepo.createBank(name: 'VakıfBank');
    ykbBankId = await bankRepo.createBank(name: 'Yapı Kredi');

    ziraat5001Try = await bankRepo.createAccount(
      bankId: ziraatBankId,
      name: 'Ziraat Ana TL',
      currency: CurrencyCode.tryCurrency,
      openingBalanceMinor: 1000000, // ₺10,000.00
      maskedAccountNumber: '****5001',
      accountIdentifier: 'TR100001000000000000005001',
    );
    ziraat5002Try = await bankRepo.createAccount(
      bankId: ziraatBankId,
      name: 'Ziraat Birikim TL',
      currency: CurrencyCode.tryCurrency,
      openingBalanceMinor: 500000, // ₺5,000.00
      maskedAccountNumber: '****5002',
      accountIdentifier: 'TR100001000000000000005002',
    );
    ziraat5003Usd = await bankRepo.createAccount(
      bankId: ziraatBankId,
      name: 'Ziraat USD',
      currency: CurrencyCode.usd,
      openingBalanceMinor: 100000, // $1,000.00
      maskedAccountNumber: '****5003',
      accountIdentifier: 'TR100001000000000000005003',
    );

    vakif7001Try = await bankRepo.createAccount(
      bankId: vakifBankId,
      name: 'Vakıf TL 7001',
      currency: CurrencyCode.tryCurrency,
      openingBalanceMinor: 200000, // ₺2,000.00
      maskedAccountNumber: '****7001',
    );
    vakif7002Try = await bankRepo.createAccount(
      bankId: vakifBankId,
      name: 'Vakıf TL 7002',
      currency: CurrencyCode.tryCurrency,
      openingBalanceMinor: 150000, // ₺1,500.00
      maskedAccountNumber: '****7002',
    );
    vakif7003Usd = await bankRepo.createAccount(
      bankId: vakifBankId,
      name: 'Vakıf USD 7003',
      currency: CurrencyCode.usd,
      openingBalanceMinor: 50000, // $500.00
      maskedAccountNumber: '****7003',
    );

    ykb9001Try = await bankRepo.createAccount(
      bankId: ykbBankId,
      name: 'YKB TL 9001',
      currency: CurrencyCode.tryCurrency,
      openingBalanceMinor: 300000, // ₺3,000.00
      maskedAccountNumber: '****9001',
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('Multi-Bank & Multi-Account Isolation (Scenarios 1–5)', () {
    test(
      'Scenarios 1–3: Ziraat 5001 TRY, 5002 TRY, and 5003 USD stay strictly isolated',
      () async {
        // Scenario 1: Ziraat 5001 (TRY)
        final b1 = await importService.createBatch(notes: 'Ziraat 5001');
        final f1Ids = await importService.stageFileBytes(
          batchId: b1,
          fileName: 'ziraat_5001_mart.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            openingBalance: '10.000,00',
            closingBalance: '14.750,50',
            txRows: [
              '01.03.2026;01.03.2026;F001;DKT-101;Şirket Maaş Ödemesi;;5.000,00;15.000,00;TRY',
              '03.03.2026;03.03.2026;F002;DKT-102;Süpermarket Alışverişi;249,50;;14.750,50;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        final d1 = await importService.getBatchDetail(b1);
        expect(d1.files.single.file.parserName, 'ziraat_statement_parser');
        expect(d1.files.single.file.accountIdentityStatus, 'verified');
        expect(d1.files.single.reconciliation!.status, 'reconciled');
        // Zero live writes during staging!
        expect(await txRepo.getTransactions(), isEmpty);
        await importService.approveAllSafeRows(f1Ids.single);
        final c1 = await importService.commitBatch(b1);
        expect(c1.committedTransactions, 2);
        expect(c1.reconciledFiles, 1);

        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5001Try),
          1475050,
        );
        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5002Try),
          500000,
        );
        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5003Usd),
          100000,
        );

        // Scenario 2: Ziraat 5002 (TRY) — strictly isolated from 5001
        final b2 = await importService.createBatch(notes: 'Ziraat 5002');
        final f2Ids = await importService.stageFileBytes(
          batchId: b2,
          fileName: 'ziraat_5002_mart.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5002',
            currency: 'TRY',
            openingBalance: '5.000,00',
            closingBalance: '4.600,00',
            txRows: [
              '05.03.2026;05.03.2026;F201;DKT-201;Eczane Ödemesi;400,00;;4.600,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5002Try,
        );
        final d2 = await importService.getBatchDetail(b2);
        expect(d2.files.single.file.accountIdentityStatus, 'verified');
        expect(d2.files.single.reconciliation!.status, 'reconciled');
        await importService.approveAllSafeRows(f2Ids.single);
        await importService.commitBatch(b2);

        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5001Try),
          1475050,
        );
        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5002Try),
          460000,
        );
        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5003Usd),
          100000,
        );

        // Scenario 3: Ziraat 5003 (USD) — strictly separated from TRY
        final b3 = await importService.createBatch(notes: 'Ziraat 5003 USD');
        final f3Ids = await importService.stageFileBytes(
          batchId: b3,
          fileName: 'ziraat_5003_usd.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5003',
            currency: 'USD',
            openingBalance: '1,000.00',
            closingBalance: '1,275.25',
            txRows: [
              '07.03.2026;07.03.2026;F301;DKT-301;Freelance Design Payment;;300.00;1,300.00;USD',
              '08.03.2026;08.03.2026;F302;DKT-302;Cloud Hosting Invoice;24.75;;1,275.25;USD',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5003Usd,
        );
        final d3 = await importService.getBatchDetail(b3);
        expect(d3.files.single.file.accountIdentityStatus, 'verified');
        expect(d3.files.single.file.detectedCurrency, 'USD');
        expect(d3.files.single.reconciliation!.status, 'reconciled');
        await importService.approveAllSafeRows(f3Ids.single);
        await importService.commitBatch(b3);

        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5003Usd),
          127525,
        );
        final totals = await bankRepo.computeTotalsByCurrency(
          bankId: ziraatBankId,
        );
        expect(totals.tryMinor, 1475050 + 460000);
        expect(totals.usdMinor, 127525);
        // Opening balances NEVER mutated
        expect(
          (await bankRepo.getAccountById(ziraat5001Try))!.openingBalanceMinor,
          1000000,
        );
        expect(
          (await bankRepo.getAccountById(ziraat5002Try))!.openingBalanceMinor,
          500000,
        );
        expect(
          (await bankRepo.getAccountById(ziraat5003Usd))!.openingBalanceMinor,
          100000,
        );
      },
    );

    test(
      'Scenario 4: VakıfBank 7001/7002 TRY + 7003 USD and Yapı Kredi sample',
      () async {
        final batchId = await importService.createBatch(notes: 'Vakif + YKB');

        final f7001 = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'vakif_7001.csv',
          bytes: _buildVakifCsv(
            maskedAccount: '****7001',
            currency: 'TRY',
            openingBalance: '2.000,00',
            closingBalance: '2.850,00',
            txRows: [
              '02.03.2026;VF-001;Danışmanlık Geliri;;1.000,00;3.000,00',
              '03.03.2026;VF-002;Market Alışverişi;150,00;;2.850,00',
            ],
          ),
          bankId: vakifBankId,
          accountId: vakif7001Try,
        );
        final f7002 = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'vakif_7002.csv',
          bytes: _buildVakifCsv(
            maskedAccount: '****7002',
            currency: 'TRY',
            openingBalance: '1.500,00',
            closingBalance: '1.300,00',
            txRows: ['04.03.2026;VF-003;Kafe Harcaması;200,00;;1.300,00'],
          ),
          bankId: vakifBankId,
          accountId: vakif7002Try,
        );
        final f7003 = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'vakif_7003_usd.csv',
          bytes: _buildVakifCsv(
            maskedAccount: '****7003',
            currency: 'USD',
            openingBalance: '500.00',
            closingBalance: '450.00',
            txRows: ['05.03.2026;VF-004;Domain Renewal;50.00;;450.00'],
          ),
          bankId: vakifBankId,
          accountId: vakif7003Usd,
        );
        final fYkb = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'ykb_9001.csv',
          bytes: _buildYapiKrediCsv(
            maskedAccount: '****9001',
            currency: 'TRY',
            openingBalance: '3.000,00',
            closingBalance: '2.750,00',
            txRows: [
              '06.03.2026;14:22;Mobil;YKB-901;Fırın ve Market;-250,00;2.750,00',
            ],
          ),
          bankId: ykbBankId,
          accountId: ykb9001Try,
        );

        final detail = await importService.getBatchDetail(batchId);
        expect(detail.files, hasLength(4));
        expect(detail.files[0].file.parserName, 'vakifbank_statement_parser');
        expect(detail.files[3].file.parserName, 'yapi_kredi_statement_parser');
        for (final fd in detail.files) {
          expect(fd.file.accountIdentityStatus, 'verified');
          expect(fd.reconciliation!.status, 'reconciled');
        }

        for (final fid in [...f7001, ...f7002, ...f7003, ...fYkb]) {
          await importService.approveAllSafeRows(fid);
        }
        final summary = await importService.commitBatch(batchId);
        expect(summary.committedTransactions, 5);
        expect(summary.reconciledFiles, 4);

        expect(await bankRepo.computeAccountBalanceMinor(vakif7001Try), 285000);
        expect(await bankRepo.computeAccountBalanceMinor(vakif7002Try), 130000);
        expect(await bankRepo.computeAccountBalanceMinor(vakif7003Usd), 45000);
        expect(await bankRepo.computeAccountBalanceMinor(ykb9001Try), 275000);
      },
    );

    test(
      'Scenario 5: CSV + real zipped XLSX + real FlateDecode PDF in ONE import session',
      () async {
        final batchId = await importService.createBatch(
          notes: 'Mixed format session',
        );

        // File 1: CSV -> Ziraat 5001 TRY
        final csvIds = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'ziraat_5001.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            openingBalance: '10.000,00',
            closingBalance: '9.800,00',
            txRows: [
              '10.03.2026;10.03.2026;F10;REF-CSV1;Manav Alışverişi;200,00;;9.800,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );

        // File 2: Real zipped XLSX -> VakıfBank 7001 TRY
        final xlsxBytes = _buildSyntheticXlsx({
          'Hesap Ozeti': [
            ['Türkiye Vakıflar Bankası'],
            ['Hesap No: ****7001'],
            ['Para Birimi: TRY'],
            ['Açılış Bakiyesi', '', '', '', '', '2.000,00'],
            [
              'İşlem Tarihi',
              'Fiş No',
              'İşlem Açıklaması',
              'Çıkış',
              'Giriş',
              'Bakiye',
            ],
            ['11.03.2026', 'VF-XLS1', 'Kırtasiye', '120,00', '', '1.880,00'],
            [
              '12.03.2026',
              'VF-XLS2',
              'Proje Ödemesi',
              '',
              '500,00',
              '2.380,00',
            ],
            ['Kapanış Bakiyesi', '', '', '', '', '2.380,00'],
          ],
        });
        final xlsxIds = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'vakif_7001.xlsx',
          bytes: xlsxBytes,
        );
        await importService.assignFileBankAndAccount(
          fileId: xlsxIds.single,
          bankId: vakifBankId,
          accountId: vakif7001Try,
        );

        // File 3: Real FlateDecode text PDF -> YKB 9001 TRY
        final pdfBytes = _buildSyntheticTextPdf([
          'Yapi Kredi Hesap Ozeti',
          'Hesap No: ****9001',
          'Para Birimi: TRY',
          'Opening Balance: 3000.00',
          '13.03.2026 Restoran Odeme PDFREF1 -150.00 2850.00',
          'Closing Balance: 2850.00',
        ]);
        final pdfIds = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'ykb_9001.pdf',
          bytes: pdfBytes,
        );
        await importService.assignFileBankAndAccount(
          fileId: pdfIds.single,
          bankId: ykbBankId,
          accountId: ykb9001Try,
        );

        final detail = await importService.getBatchDetail(batchId);
        expect(detail.files, hasLength(3));
        expect(detail.files[0].file.fileFormat, 'csv');
        expect(detail.files[0].file.accountIdentityStatus, 'verified');
        expect(detail.files[1].file.fileFormat, 'xlsx');
        expect(detail.files[1].file.accountIdentityStatus, 'verified');
        expect(detail.files[1].rows, hasLength(2));
        expect(detail.files[2].file.fileFormat, 'pdf_text');
        expect(detail.files[2].file.accountIdentityStatus, 'verified');
        expect(detail.files[2].rows, hasLength(1));

        for (final fid in [...csvIds, ...xlsxIds, ...pdfIds]) {
          await importService.approveAllSafeRows(fid);
        }
        final commit = await importService.commitBatch(batchId);
        expect(commit.committedTransactions, 4);

        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5001Try),
          980000,
        );
        expect(await bankRepo.computeAccountBalanceMinor(vakif7001Try), 238000);
        expect(await bankRepo.computeAccountBalanceMinor(ykb9001Try), 285000);
      },
    );

    test(
      'Multi-account CSV statement creates separate staged sections mapped independently',
      () async {
        final multiCsv = _utf8(
          [
            'T.C. Ziraat Bankası;;;;;;;',
            'Hesap No: ****5001;;;;;;;',
            'Para Birimi: TRY;;;;;;;',
            'Tarih;Valör;Fiş No;Dekont No;Açıklama;Borç;Alacak;Bakiye;Para Birimi',
            '01.03.2026;01.03.2026;M1;DK1;Market;100,00;;9.900,00;TRY',
            'Hesap No: ****5002;;;;;;;',
            'Para Birimi: TRY;;;;;;;',
            'Tarih;Valör;Fiş No;Dekont No;Açıklama;Borç;Alacak;Bakiye;Para Birimi',
            '02.03.2026;02.03.2026;M2;DK2;Eczane;50,00;;4.950,00;TRY',
          ].join('\n'),
        );
        final batchId = await importService.createBatch(
          notes: 'Multi-account CSV',
        );
        final fileIds = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'ziraat_multi.csv',
          bytes: multiCsv,
        );
        expect(fileIds, hasLength(2));

        await importService.assignFileBankAndAccount(
          fileId: fileIds[0],
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        await importService.assignFileBankAndAccount(
          fileId: fileIds[1],
          bankId: ziraatBankId,
          accountId: ziraat5002Try,
        );
        await importService.approveAllSafeRows(fileIds[0]);
        await importService.approveAllSafeRows(fileIds[1]);
        final summary = await importService.commitBatch(batchId);
        expect(summary.committedTransactions, 2);
        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5001Try),
          990000,
        );
        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5002Try),
          495000,
        );
      },
    );
  });

  group('Identity, Currency & Conflict Blocking (Scenarios 6, 7, 17)', () {
    test(
      'Scenario 6: Wrong account selected without identifier conflicts when sibling matches',
      () async {
        final unlabeledAccId = await bankRepo.createAccount(
          bankId: ziraatBankId,
          name: 'Genel Hesap',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 0,
        );
        final batchId = await importService.createBatch(notes: 'Wrong sibling');
        await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'ziraat_5002.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5002',
            currency: 'TRY',
            txRows: [
              '01.03.2026;01.03.2026;F1;D1;Test Harcama;50,00;;4.950,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: unlabeledAccId,
        );

        final detail = await importService.getBatchDetail(batchId);
        expect(detail.files.single.file.accountIdentityStatus, 'conflict');
        expect(detail.preview.canCommitNormally, isFalse);
        await expectLater(
          () => importService.commitBatch(batchId),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'account_conflict',
            ),
          ),
        );
      },
    );

    test(
      'Scenario 7: Conflicting masked account number (****5002 -> ****5001) blocks commit',
      () async {
        final batchId = await importService.createBatch(
          notes: 'Masked mismatch',
        );
        await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'ziraat_5002.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5002',
            currency: 'TRY',
            txRows: ['01.03.2026;01.03.2026;F1;D1;Market;100,00;;9.900,00;TRY'],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );

        final detail = await importService.getBatchDetail(batchId);
        expect(detail.files.single.file.accountIdentityStatus, 'conflict');
        expect(detail.files.single.file.status, 'blocked_conflict');
        await expectLater(
          () => importService.commitBatch(batchId),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'account_conflict',
            ),
          ),
        );
      },
    );

    test(
      'Scenario 17: Currency mismatch (USD statement -> TRY account) blocks commit',
      () async {
        final batchId = await importService.createBatch(
          notes: 'Currency mismatch',
        );
        await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'ziraat_usd.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'USD',
            txRows: [
              '01.03.2026;01.03.2026;F1;D1;USD Invoice;50.00;;950.00;USD',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );

        final detail = await importService.getBatchDetail(batchId);
        expect(detail.files.single.file.accountIdentityStatus, 'conflict');
        await expectLater(
          () => importService.commitBatch(batchId),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'account_conflict',
            ),
          ),
        );
      },
    );
  });

  group('Duplicates & Overlapping Periods (Scenarios 8–10)', () {
    test(
      'Scenario 8: Same statement imported twice detects exact_reference duplicates and writes ZERO duplicates',
      () async {
        final csv = _buildZiraatCsv(
          maskedAccount: '****5001',
          currency: 'TRY',
          openingBalance: '10.000,00',
          closingBalance: '14.700,00',
          txRows: [
            '01.03.2026;01.03.2026;F1;REF-DUP-1;Maaş Ödemesi;;5.000,00;15.000,00;TRY',
            '02.03.2026;02.03.2026;F2;REF-DUP-2;Market Alışverişi;300,00;;14.700,00;TRY',
          ],
        );

        // First import
        final b1 = await importService.createBatch();
        final f1 = await importService.stageFileBytes(
          batchId: b1,
          fileName: 'ziraat_mar.csv',
          bytes: csv,
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        await importService.approveAllSafeRows(f1.single);
        final c1 = await importService.commitBatch(b1);
        expect(c1.committedTransactions, 2);
        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5001Try),
          1470000,
        );

        // Second import of identical statement
        final b2 = await importService.createBatch();
        final f2 = await importService.stageFileBytes(
          batchId: b2,
          fileName: 'ziraat_mar_copy.csv',
          bytes: csv,
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        final d2 = await importService.getBatchDetail(b2);
        expect(d2.files.single.rows, hasLength(2));
        for (final row in d2.files.single.rows) {
          expect(row.duplicateStatus, 'exact_reference');
        }

        // approveAllSafeRows must NOT auto-approve unresolved duplicates
        expect(await importService.approveAllSafeRows(f2.single), 0);

        // Exclude verified duplicates explicitly
        for (final row in d2.files.single.rows) {
          await importService.updateRowDuplicateDecision(
            rowId: row.id,
            decision: 'exclude_verified_duplicate',
          );
        }
        final c2 = await importService.commitBatch(
          b2,
          allowUnreconciledOverride: true,
        );
        expect(c2.committedTransactions, 0);
        expect(await txRepo.getTransactions(), hasLength(2));
        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5001Try),
          1470000,
        );
      },
    );

    test(
      'Scenario 9: Overlapping 3-month statement adds ONLY genuinely new rows',
      () async {
        // Prior 1-month import (January)
        final b1 = await importService.createBatch();
        final f1 = await importService.stageFileBytes(
          batchId: b1,
          fileName: 'jan.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            txRows: [
              '10.01.2026;10.01.2026;F1;OV-JAN1;Market A;100,00;;9.900,00;TRY',
              '20.01.2026;20.01.2026;F2;OV-JAN2;Fatura B;200,00;;9.700,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        await importService.approveAllSafeRows(f1.single);
        await importService.commitBatch(b1);

        // 3-month overlapping statement (Jan + Feb + Mar)
        final b2 = await importService.createBatch();
        final f2 = await importService.stageFileBytes(
          batchId: b2,
          fileName: 'q1_overlap.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            txRows: [
              '10.01.2026;10.01.2026;F1;OV-JAN1;Market A;100,00;;9.900,00;TRY',
              '20.01.2026;20.01.2026;F2;OV-JAN2;Fatura B;200,00;;9.700,00;TRY',
              '15.02.2026;15.02.2026;F3;OV-FEB1;Market C;150,00;;9.550,00;TRY',
              '15.03.2026;15.03.2026;F4;OV-MAR1;Market D;250,00;;9.300,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );

        final d2 = await importService.getBatchDetail(b2);
        final dups = d2.files.single.rows
            .where((r) => r.duplicateStatus == 'exact_reference')
            .toList();
        final fresh = d2.files.single.rows
            .where((r) => r.duplicateStatus == 'none')
            .toList();
        expect(dups, hasLength(2));
        expect(fresh, hasLength(2));

        for (final r in dups) {
          await importService.updateRowDuplicateDecision(
            rowId: r.id,
            decision: 'exclude_verified_duplicate',
          );
        }
        expect(await importService.approveAllSafeRows(f2.single), 2);
        final c2 = await importService.commitBatch(b2);
        expect(c2.committedTransactions, 2);
        expect(await txRepo.getTransactions(), hasLength(4));
        // 10000 - 100 - 200 - 150 - 250 = 9300
        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5001Try),
          930000,
        );
      },
    );

    test(
      'Scenario 10: Matching manually entered transactions triggers fuzzy warning + side-by-side comparison and audit logs',
      () async {
        await txRepo.addExpense(
          accountId: ziraat5001Try,
          amountMinor: 25000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 10),
          description: 'Migros Market Alisveris',
        );
        await txRepo.addExpense(
          accountId: ziraat5001Try,
          amountMinor: 12000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 11),
          description: 'Eczane Ilac Alimi',
        );
        await txRepo.addExpense(
          accountId: ziraat5001Try,
          amountMinor: 8000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 12),
          description: 'Kahve Dunyasi',
        );

        final batchId = await importService.createBatch();
        final fIds = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'manual_fuzzy.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            txRows: [
              '11.03.2026;11.03.2026;F1;FZ-1;Migros Market Alisveris;250,00;;9.750,00;TRY',
              '11.03.2026;11.03.2026;F2;FZ-2;Eczane Ilac Alimi;120,00;;9.630,00;TRY',
              '12.03.2026;12.03.2026;F3;FZ-3;Kahve Dunyasi;80,00;;9.550,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );

        final comparisons = await importService.getDuplicateComparisons(
          fIds.single,
        );
        expect(comparisons, hasLength(3));
        for (final c in comparisons) {
          expect(c.matchType, 'fuzzy_candidate');
          expect(c.existingAmountMinor, c.importedAmountMinor);
          expect(c.similarityScore, greaterThanOrEqualTo(0.45));
        }

        final rows = (await importService.getBatchDetail(
          batchId,
        )).files.single.rows;
        // Exercise all 3 decisions
        await importService.updateRowDuplicateDecision(
          rowId: rows[0].id,
          decision: 'keep_existing',
        );
        await importService.updateRowDuplicateDecision(
          rowId: rows[1].id,
          decision: 'import_separate',
        );
        await importService.updateRowDuplicateDecision(
          rowId: rows[2].id,
          decision: 'exclude_verified_duplicate',
        );

        final summary = await importService.commitBatch(batchId);
        expect(summary.committedTransactions, 1); // Only import_separate row
        expect(
          await txRepo.getTransactions(),
          hasLength(4),
        ); // 3 manual + 1 imported

        final logs = await importService.getAuditLogs(batchId);
        final decisionLogs = logs
            .where((l) => l.eventType == 'row_duplicate_decision')
            .toList();
        expect(decisionLogs, hasLength(3));
      },
    );
  });

  group('Internal Transfers (Scenarios 11–12)', () {
    test(
      'Scenario 11: Transfer between two imported accounts creates EXACTLY ONE Transfers record',
      () async {
        final batchId = await importService.createBatch(
          notes: 'Matched transfer',
        );
        final f1 = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'ziraat_5001_tr.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            openingBalance: '10.000,00',
            closingBalance: '8.000,00',
            txRows: [
              '10.03.2026;10.03.2026;T1;TRF-888;Kendi Hesap Virman ****5002;2.000,00;;8.000,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        final f2 = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'ziraat_5002_tr.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5002',
            currency: 'TRY',
            openingBalance: '5.000,00',
            closingBalance: '7.000,00',
            txRows: [
              '10.03.2026;10.03.2026;T2;TRF-888;Kendi Hesap Virman ****5001;;2.000,00;7.000,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5002Try,
        );

        final detail = await importService.getBatchDetail(batchId);
        expect(detail.matchedTransferPairs, hasLength(1));
        expect(detail.preview.matchedTransferPairsCount, 1);

        await importService.approveAllSafeRows(f1.single);
        await importService.approveAllSafeRows(f2.single);
        final summary = await importService.commitBatch(batchId);
        expect(summary.committedTransfers, 1);
        expect(summary.committedTransactions, 0);

        final transfers = await db.select(db.transfers).get();
        expect(transfers, hasLength(1));
        expect(transfers.single.sourceAccountId, ziraat5001Try);
        expect(transfers.single.destinationAccountId, ziraat5002Try);
        expect(transfers.single.sourceAmountMinor, 200000);
        expect(transfers.single.destinationAmountMinor, 200000);

        final b5001 = await bankRepo.computeAccountBalanceMinor(ziraat5001Try);
        final b5002 = await bankRepo.computeAccountBalanceMinor(ziraat5002Try);
        expect(b5001, 800000); // -2,000
        expect(b5002, 700000); // +2,000
        expect(b5001 + b5002, 1500000); // Combined unchanged!

        final ie = await txRepo.computePeriodIncomeExpense(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31),
        );
        expect(ie.income.tryMinor, 0);
        expect(ie.expense.tryMinor, 0);
      },
    );

    test(
      'Scenario 12: One-sided transfer is flagged unmatched_candidate and linking creates 1 Transfer without spending',
      () async {
        final b1 = await importService.createBatch(notes: 'One-sided unlinked');
        final f1 = await importService.stageFileBytes(
          batchId: b1,
          fileName: 'one_sided_unlinked.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            txRows: [
              '12.03.2026;12.03.2026;U1;UNI-1;Havale Kendi Hesap ****5002;1.500,00;;8.500,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );

        final d1 = await importService.getBatchDetail(b1);
        final row = d1.files.single.rows.single;
        expect(row.transferMatchStatus, 'unmatched_candidate');

        // Committing without linking is BLOCKED (never silently skipped or turned into spending)
        await importService.approveAllSafeRows(f1.single);
        await expectLater(
          () => importService.commitBatch(b1),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'unresolved_internal_transfers',
            ),
          ),
        );
        expect(
          (await importService.getBatchDetail(b1)).batch.status,
          'staging',
        );
        expect(await txRepo.getTransactions(), isEmpty);
        expect(await db.select(db.transfers).get(), isEmpty);

        // Linking destination creates EXACTLY ONE Transfers record
        final b2 = await importService.createBatch(notes: 'One-sided linked');
        await importService.stageFileBytes(
          batchId: b2,
          fileName: 'one_sided_linked.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            txRows: [
              '12.03.2026;12.03.2026;U2;UNI-2;Havale Kendi Hesap ****5002;1.500,00;;8.500,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        final row2 = (await importService.getBatchDetail(
          b2,
        )).files.single.rows.single;
        expect(row2.transferMatchStatus, 'unmatched_candidate');

        await importService.linkUnmatchedTransfer(
          rowId: row2.id,
          destinationAccountId: ziraat5002Try,
        );
        final c2 = await importService.commitBatch(b2);
        expect(c2.committedTransfers, 1);
        expect(c2.committedTransactions, 0);
        expect(await db.select(db.transfers).get(), hasLength(1));
        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5001Try),
          850000,
        );
        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5002Try),
          650000,
        );
      },
    );
  });

  group('Recurring Patterns, Refunds, Reversals & Uncertain Rows (Scenarios 13–16)', () {
    test(
      'Scenario 13: Salary & Netflix repeated across 3 months suggest patterns without auto-creating until confirmed',
      () async {
        final batchId = await importService.createBatch(
          notes: '3-month patterns',
        );
        await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'three_months.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            txRows: [
              '01.01.2026;01.01.2026;P1;R1;ACME Maas Odemesi;;15.000,00;25.000,00;TRY',
              '05.01.2026;05.01.2026;P2;R2;Netflix Abonelik;229,99;;24.770,01;TRY',
              '01.02.2026;01.02.2026;P3;R3;ACME Maas Odemesi;;15.000,00;39.770,01;TRY',
              '05.02.2026;05.02.2026;P4;R4;Netflix Abonelik;229,99;;39.540,02;TRY',
              '01.03.2026;01.03.2026;P5;R5;ACME Maas Odemesi;;15.000,00;54.540,02;TRY',
              '05.03.2026;05.03.2026;P6;R6;Netflix Abonelik;229,99;;54.310,03;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );

        final suggestions = await importService.getRecurringSuggestions(
          batchId,
        );
        expect(suggestions.length, greaterThanOrEqualTo(2));

        final salary = suggestions.firstWhere(
          (s) => s.suggestedKind == 'recurring_income',
        );
        expect(salary.amountMinor, 1500000);
        expect(salary.estimatedFrequency, 'monthly');
        expect(salary.occurrenceDates, hasLength(3));

        final netflix = suggestions.firstWhere(
          (s) => s.suggestedKind == 'subscription',
        );
        expect(netflix.amountMinor, 22999);
        expect(netflix.isSubscriptionCandidate, isTrue);
        expect(netflix.occurrenceDates, hasLength(3));

        // MUST NOT auto-create anything!
        expect(await recurringRepo.getIncomeRules(), isEmpty);
        expect(await subRepo.getSubscriptions(), isEmpty);

        // Explicit confirmation creates rule & subscription
        await importService.confirmRecurringSuggestion(salary);
        await importService.confirmRecurringSuggestion(netflix);
        expect(await recurringRepo.getIncomeRules(), hasLength(1));
        expect(await subRepo.getSubscriptions(), hasLength(1));
      },
    );

    test(
      'Scenario 14: Refunds classified cleanly & reversals excluded from spending',
      () async {
        const classifier = StatementClassifier();
        final revCls = classifier.classify(
          transactionDate: DateTime(2026, 3, 5),
          creditMinor: null,
          debitMinor: 30000,
          description: 'IPTAl / Ters Kayit Pos Islem',
        );
        expect(revCls.isReversalOrCancelled, isTrue);

        final refCls = classifier.classify(
          transactionDate: DateTime(2026, 3, 6),
          creditMinor: 15000,
          debitMinor: null,
          description: 'Geri Odeme / Refund Magaza',
        );
        expect(refCls.classification, StatementClassification.refund);

        final batchId = await importService.createBatch();
        final fIds = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'refund_reversal.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            txRows: [
              '05.03.2026;05.03.2026;R1;REF-REV;Ters Kayit Iptal Islem;300,00;;9.700,00;TRY',
              '06.03.2026;06.03.2026;R2;REF-REF;Refund Geri Odeme;;150,00;9.850,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );

        final rows = (await importService.getBatchDetail(
          batchId,
        )).files.single.rows;
        expect(rows[0].isReversalOrCancelled, isTrue);
        expect(rows[1].suggestedClassification, 'refund');

        // Reversal is NOT approved by approveAllSafeRows
        expect(await importService.approveAllSafeRows(fIds.single), 1);
        final summary = await importService.commitBatch(batchId);
        expect(summary.committedTransactions, 1);
        final committed = await txRepo.getTransactions();
        expect(committed.single.type, 'income');
        expect(committed.single.amountMinor, 15000);
      },
    );

    test(
      'Scenario 15: Scanned PDF reports ocr unavailable; corrupted PDF/XLSX handled safely without throwing',
      () async {
        final registry = StatementParserRegistry();

        // Scanned image-only PDF
        final scannedResult = registry.parseFile(
          fileName: 'scan.pdf',
          bytes: _buildSyntheticScannedPdf(),
        );
        expect(scannedResult.fileFormat, 'pdf_scanned');
        expect(scannedResult.warnings, contains('scanned_pdf_ocr_unavailable'));
        expect(scannedResult.sections, isEmpty);

        // Corrupted PDF bytes
        final corruptPdf = registry.parseFile(
          fileName: 'corrupt.pdf',
          bytes: _utf8('NOT A REAL PDF FILE 12345'),
        );
        expect(corruptPdf.warnings, contains('invalid_pdf_header'));
        expect(corruptPdf.sections, isEmpty);

        // Corrupted XLSX bytes
        final corruptXlsx = registry.parseFile(
          fileName: 'corrupt.xlsx',
          bytes: Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, 0x00, 0xFF, 0xAA]),
        );
        expect(corruptXlsx.confidence, 0.0);
        expect(
          corruptXlsx.warnings,
          anyOf(
            contains('corrupt_or_invalid_xlsx_archive'),
            contains('no_worksheets_found_in_xlsx'),
          ),
        );
        expect(corruptXlsx.sections, isEmpty);

        // Empty file
        final emptyResult = registry.parseFile(
          fileName: 'empty.csv',
          bytes: Uint8List(0),
        );
        expect(emptyResult.warnings, contains('empty_file'));
        expect(emptyResult.sections, isEmpty);
      },
    );

    test(
      'Scenario 16: Missing transaction dates flagged isUncertain and excluded from approveAllSafeRows',
      () async {
        final batchId = await importService.createBatch();
        final fIds = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'missing_date.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            txRows: [
              ';;F1;MD-1;Tarihsiz Satir;100,00;;9.900,00;TRY',
              '14.03.2026;14.03.2026;F2;MD-2;Gecerli Market;50,00;;9.850,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );

        final rows = (await importService.getBatchDetail(
          batchId,
        )).files.single.rows;
        expect(rows[0].transactionDate, isNull);
        expect(rows[0].isUncertain, isTrue);
        expect(rows[1].isUncertain, isFalse);

        final approved = await importService.approveAllSafeRows(fIds.single);
        expect(approved, 1);

        final updated = (await importService.getBatchDetail(
          batchId,
        )).files.single.rows;
        expect(updated[0].approvalStatus, 'pending');
        expect(updated[1].approvalStatus, 'approved');
      },
    );
  });

  group('Reconciliation, Rollback & Preservation (Scenarios 18–20)', () {
    test(
      'Scenario 18: Opening/closing reconciliation handles reconciled, discrepancy (blocked until override with reason), and unavailable',
      () async {
        // 18a: Unavailable (missing opening/closing)
        final bUnavail = await importService.createBatch();
        await importService.stageFileBytes(
          batchId: bUnavail,
          fileName: 'no_balances.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            txRows: ['01.03.2026;01.03.2026;F1;U1;Market;100,00;;9.900,00;TRY'],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        final dUnavail = await importService.getBatchDetail(bUnavail);
        expect(dUnavail.files.single.reconciliation!.status, 'unavailable');

        // 18b: Discrepancy blocks normal commit; override requires non-empty reason
        final bDisc = await importService.createBatch();
        final fDisc = await importService.stageFileBytes(
          batchId: bDisc,
          fileName: 'discrepancy.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            openingBalance: '10.000,00',
            closingBalance: '9.500,00', // expected 9.900,00 -> diff -400,00
            txRows: ['01.03.2026;01.03.2026;F1;D1;Market;100,00;;9.900,00;TRY'],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        final dDisc = await importService.getBatchDetail(bDisc);
        expect(dDisc.files.single.reconciliation!.status, 'discrepancy');
        expect(dDisc.files.single.reconciliation!.differenceMinor, -40000);
        expect(dDisc.preview.canCommitNormally, isFalse);

        await importService.approveAllSafeRows(fDisc.single);
        await expectLater(
          () => importService.commitBatch(bDisc),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'reconciliation_discrepancy',
            ),
          ),
        );

        // Empty reason rejected
        await expectLater(
          () => importService.confirmExceptionalOverride(
            fileId: fDisc.single,
            reason: '   ',
          ),
          throwsA(isA<ValidationException>()),
        );

        // Valid override confirmed + audit log written
        await importService.confirmExceptionalOverride(
          fileId: fDisc.single,
          reason: 'Bank omitted fee line item from export',
        );
        final logs = await importService.getAuditLogs(bDisc);
        expect(
          logs.any((l) => l.eventType == 'exceptional_override_confirmed'),
          isTrue,
        );

        // Normal commit without allowUnreconciledOverride still blocked
        await expectLater(
          () => importService.commitBatch(bDisc),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'override_required',
            ),
          ),
        );

        // Explicit override commit succeeds WITHOUT mutating openingBalanceMinor
        final summary = await importService.commitBatch(
          bDisc,
          allowUnreconciledOverride: true,
        );
        expect(summary.unreconciledOverrideFiles, 1);
        expect(summary.committedTransactions, 1);
        expect(
          (await bankRepo.getAccountById(ziraat5001Try))!.openingBalanceMinor,
          1000000,
        );
      },
    );

    test(
      'Scenario 19: Failed import rolls back atomically with ZERO partial writes',
      () async {
        await txRepo.addIncome(
          accountId: ziraat5001Try,
          amountMinor: 50000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 1),
          description: 'Existing tx',
        );
        final balanceBefore = await bankRepo.computeAccountBalanceMinor(
          ziraat5001Try,
        );

        final batchId = await importService.createBatch(notes: 'Rollback test');
        final fIds = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'rollback.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            openingBalance: '10.500,00',
            closingBalance: '10.200,00',
            txRows: [
              '02.03.2026;02.03.2026;RB1;RB-1;Harcama 1;100,00;;10.400,00;TRY',
              '03.03.2026;03.03.2026;RB2;RB-2;Harcama 2;200,00;;10.200,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        await importService.approveAllSafeRows(fIds.single);

        await expectLater(
          () => importService.commitBatch(
            batchId,
            testFailureHook: () async => throw StateError('Simulated crash'),
          ),
          throwsA(isA<StateError>()),
        );

        // Entire batch rolled back!
        expect(await txRepo.getTransactions(), hasLength(1));
        expect(
          await bankRepo.computeAccountBalanceMinor(ziraat5001Try),
          balanceBefore,
        );
        final detail = await importService.getBatchDetail(batchId);
        expect(detail.batch.status, 'staging');
      },
    );

    test(
      'Scenario 20: Existing debts, installments, debt payments, recurring rules & subscriptions remain 100% intact',
      () async {
        final debtId = await debtRepo.createDebt(
          counterparty: 'Kredi Borcu',
          principalMinor: 600000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: DateTime(2026, 1, 1),
          installmentCount: 3,
          firstInstallmentDate: DateTime(2026, 2, 1),
          linkedAccountId: ziraat5001Try,
        );
        await debtRepo.recordPayment(
          debtId: debtId,
          amountMinor: 200000,
          paymentDate: DateTime(2026, 2, 1),
          accountId: ziraat5001Try,
        );
        await recurringRepo.createIncomeRule(
          name: 'Aylık Maaş',
          amountMinor: 2000000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: ziraat5001Try,
          startDate: DateTime(2026, 1, 1),
        );
        await subRepo.createSubscription(
          name: 'Spotify',
          amountMinor: 5999,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 1, 1),
          accountId: ziraat5001Try,
        );

        final debtBefore = (await debtRepo.getDebtSummary(debtId))!;
        final recBefore = await recurringRepo.getIncomeRules();
        final subBefore = await subRepo.getSubscriptions();

        final batchId = await importService.createBatch();
        final fIds = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'with_debts.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            txRows: [
              '10.03.2026;10.03.2026;D1;DKT-D1;Kredi Taksit Odeme;2.000,00;;6.000,00;TRY',
              '11.03.2026;11.03.2026;D2;DKT-D2;Market;150,00;;5.850,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        await importService.approveAllSafeRows(fIds.single);
        await importService.commitBatch(batchId);

        final debtAfter = (await debtRepo.getDebtSummary(debtId))!;
        expect(debtAfter.paidMinor, debtBefore.paidMinor);
        expect(debtAfter.remainingMinor, debtBefore.remainingMinor);
        expect(debtAfter.installments, hasLength(3));
        expect(await db.select(db.debtPayments).get(), hasLength(1));
        expect(
          await recurringRepo.getIncomeRules(),
          hasLength(recBefore.length),
        );
        expect(await subRepo.getSubscriptions(), hasLength(subBefore.length));
      },
    );
  });

  group('Real Temp-File v2 → v3 Migration & Backup Compatibility (Scenario 21)', () {
    test(
      'Upgrades real v2 SQLite temp file (18 tables, user_version=2) to v3 with all data intact',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('wm_v2_to_v3_');
        final dbFile = File(p.join(tempDir.path, 'whatmash_v2.db'));
        final prevWarn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

        try {
          final epoch =
              DateTime(2026, 2, 1, 10, 0).millisecondsSinceEpoch ~/ 1000;
          final rawExecutor = NativeDatabase(
            dbFile,
            setup: (rawDb) {
              rawDb.execute('PRAGMA foreign_keys = ON;');
              rawDb.execute('''
              CREATE TABLE banks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                type TEXT NOT NULL DEFAULT 'bank',
                color_hex TEXT NOT NULL DEFAULT '#0F766E',
                icon_name TEXT NOT NULL DEFAULT 'account_balance',
                notes TEXT,
                is_active INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE accounts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                bank_id INTEGER NOT NULL REFERENCES banks(id),
                name TEXT NOT NULL,
                account_type TEXT NOT NULL DEFAULT 'current',
                currency TEXT NOT NULL,
                opening_balance_minor INTEGER NOT NULL DEFAULT 0,
                description TEXT,
                is_active INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE categories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name_ar TEXT NOT NULL,
                name_tr TEXT NOT NULL,
                custom_name TEXT,
                kind TEXT NOT NULL DEFAULT 'expense',
                icon_name TEXT NOT NULL DEFAULT 'category',
                color_hex TEXT NOT NULL DEFAULT '#0F766E',
                description TEXT,
                monthly_budget_minor INTEGER,
                budget_currency TEXT NOT NULL DEFAULT 'TRY',
                sort_order INTEGER NOT NULL DEFAULT 0,
                is_archived INTEGER NOT NULL DEFAULT 0,
                is_system INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE transactions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                type TEXT NOT NULL,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                date INTEGER NOT NULL,
                notes TEXT,
                reference TEXT,
                source TEXT NOT NULL DEFAULT 'manual',
                dedupe_key TEXT UNIQUE,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE transfers (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_account_id INTEGER NOT NULL REFERENCES accounts(id),
                destination_account_id INTEGER NOT NULL REFERENCES accounts(id),
                source_amount_minor INTEGER NOT NULL,
                source_currency TEXT NOT NULL,
                destination_amount_minor INTEGER NOT NULL,
                destination_currency TEXT NOT NULL,
                exchange_rate REAL,
                description TEXT NOT NULL DEFAULT '',
                date INTEGER NOT NULL,
                notes TEXT,
                reference TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE debts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                counterparty TEXT NOT NULL,
                principal_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                direction TEXT NOT NULL,
                created_date INTEGER NOT NULL,
                due_date INTEGER,
                description TEXT NOT NULL DEFAULT '',
                linked_account_id INTEGER REFERENCES accounts(id),
                status TEXT NOT NULL DEFAULT 'active',
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE debt_installments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                debt_id INTEGER NOT NULL REFERENCES debts(id) ON DELETE CASCADE,
                installment_number INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                paid_minor INTEGER NOT NULL DEFAULT 0,
                due_date INTEGER NOT NULL,
                status TEXT NOT NULL DEFAULT 'pending',
                paid_at INTEGER,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE debt_payments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                debt_id INTEGER NOT NULL REFERENCES debts(id) ON DELETE CASCADE,
                installment_id INTEGER REFERENCES debt_installments(id),
                account_id INTEGER REFERENCES accounts(id),
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                payment_date INTEGER NOT NULL,
                payment_kind TEXT NOT NULL DEFAULT 'cash_payment',
                cash_transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT UNIQUE,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE notification_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                rule_type TEXT NOT NULL,
                title TEXT NOT NULL,
                hour INTEGER NOT NULL DEFAULT 21,
                minute INTEGER NOT NULL DEFAULT 0,
                day_of_month INTEGER,
                days_before_due INTEGER,
                is_enabled INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE monitored_bank_senders (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_type TEXT NOT NULL,
                sender_name TEXT NOT NULL,
                sender_identifier TEXT NOT NULL,
                bank_id INTEGER REFERENCES banks(id),
                account_id INTEGER REFERENCES accounts(id),
                is_enabled INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE pending_bank_suggestions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_type TEXT NOT NULL,
                sender_identifier TEXT NOT NULL,
                sender_rule_id INTEGER REFERENCES monitored_bank_senders(id),
                bank_id INTEGER REFERENCES banks(id),
                account_id INTEGER REFERENCES accounts(id),
                suggested_direction TEXT NOT NULL DEFAULT 'unknown',
                amount_minor INTEGER,
                currency TEXT,
                snippet TEXT NOT NULL,
                content_hash TEXT NOT NULL UNIQUE,
                received_at INTEGER NOT NULL,
                status TEXT NOT NULL DEFAULT 'pending',
                resolved_transaction_id INTEGER REFERENCES transactions(id),
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE app_settings (
                key TEXT PRIMARY KEY NOT NULL,
                value TEXT NOT NULL,
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE database_migrations (
                version INTEGER PRIMARY KEY NOT NULL,
                description TEXT NOT NULL,
                applied_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_income_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                day_of_month INTEGER,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                status TEXT NOT NULL DEFAULT 'active',
                start_date INTEGER NOT NULL,
                next_scheduled_date INTEGER NOT NULL,
                last_generated_date INTEGER,
                reminder_days_before INTEGER NOT NULL DEFAULT 1,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_expense_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                day_of_month INTEGER,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                status TEXT NOT NULL DEFAULT 'active',
                start_date INTEGER NOT NULL,
                next_scheduled_date INTEGER NOT NULL,
                last_generated_date INTEGER,
                reminder_days_before INTEGER NOT NULL DEFAULT 1,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_occurrences (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                rule_kind TEXT NOT NULL,
                rule_id INTEGER NOT NULL,
                scheduled_date INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                status TEXT NOT NULL DEFAULT 'pending',
                transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT NOT NULL UNIQUE,
                is_auto_entry INTEGER NOT NULL DEFAULT 0,
                resolved_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE subscriptions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                billing_frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                start_date INTEGER NOT NULL,
                next_billing_date INTEGER NOT NULL,
                cancellation_date INTEGER,
                account_id INTEGER REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                status TEXT NOT NULL DEFAULT 'active',
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                reminder_enabled INTEGER NOT NULL DEFAULT 1,
                reminder_days_before INTEGER NOT NULL DEFAULT 2,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE subscription_billing_periods (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                subscription_id INTEGER NOT NULL REFERENCES subscriptions(id) ON DELETE CASCADE,
                period_start INTEGER NOT NULL,
                period_end INTEGER NOT NULL,
                due_date INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'upcoming',
                transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT NOT NULL UNIQUE,
                is_auto_entry INTEGER NOT NULL DEFAULT 0,
                paid_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
            ''');

              rawDb.execute(
                "INSERT INTO database_migrations (version, description, applied_at) VALUES (1, 'v1', $epoch);",
              );
              rawDb.execute(
                "INSERT INTO database_migrations (version, description, applied_at) VALUES (2, 'v2', $epoch);",
              );
              rawDb.execute(
                "INSERT INTO banks (id, name, created_at, updated_at) VALUES (1, 'Ziraat Bankası', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO accounts (id, bank_id, name, currency, opening_balance_minor, created_at, updated_at) VALUES (1, 1, 'TL Ana', 'TRY', 100000, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO transactions (id, type, account_id, amount_minor, currency, description, date, created_at, updated_at) VALUES (1, 'income', 1, 500000, 'TRY', 'V2 Salary', $epoch, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO debts (id, counterparty, principal_minor, currency, direction, created_date, linked_account_id, created_at, updated_at) VALUES (1, 'Mehmet', 200000, 'TRY', 'owed_by_me', $epoch, 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO recurring_income_rules (id, name, amount_minor, currency, frequency, account_id, start_date, next_scheduled_date, created_at, updated_at) VALUES (1, 'V2 Recurring', 500000, 'TRY', 'monthly', 1, $epoch, $epoch, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO subscriptions (id, name, amount_minor, currency, billing_frequency, start_date, next_billing_date, account_id, created_at, updated_at) VALUES (1, 'V2 Netflix', 22999, 'TRY', 'monthly', $epoch, $epoch, 1, $epoch, $epoch);",
              );
              rawDb.execute('PRAGMA user_version = 2;');
            },
          );
          await rawExecutor.ensureOpen(const _V2RawUser());
          await rawExecutor.close();

          final migratedDb = AppDatabase.forTesting(NativeDatabase(dbFile));
          try {
            final uv = await migratedDb
                .customSelect('PRAGMA user_version')
                .get();
            expect(uv.single.read<int>('user_version'), 6);

            final migs = await migratedDb
                .select(migratedDb.databaseMigrations)
                .get();
            expect(migs.map((m) => m.version).toSet(), {1, 2, 3, 4, 5, 6});

            final fk = await migratedDb
                .customSelect('PRAGMA foreign_key_check')
                .get();
            expect(fk, isEmpty);

            final mBankRepo = BankAccountRepository(migratedDb);
            expect(await mBankRepo.computeAccountBalanceMinor(1), 600000);

            // New account columns work
            await mBankRepo.updateAccount(
              id: 1,
              maskedAccountNumber: '****5001',
              accountIdentifier: 'TR000000000000000000005001',
            );
            final updatedAcc = (await mBankRepo.getAccountById(1))!;
            expect(updatedAcc.maskedAccountNumber, '****5001');
            expect(updatedAcc.accountIdentifier, 'TR000000000000000000005001');

            // All 5 new v3 tables exist and are operational
            final tableRows = await migratedDb
                .customSelect(
                  "SELECT name FROM sqlite_master WHERE type = 'table'",
                )
                .get();
            final names = tableRows.map((r) => r.read<String>('name')).toSet();
            expect(
              names,
              containsAll([
                'statement_import_batches',
                'statement_import_files',
                'statement_import_rows',
                'statement_reconciliation_results',
                'statement_import_audit_logs',
              ]),
            );

            final mImport = StatementImportService(migratedDb);
            final bId = await mImport.createBatch(notes: 'post-v3');
            await mImport.stageFileBytes(
              batchId: bId,
              fileName: 'post_v3.csv',
              bytes: _buildZiraatCsv(
                maskedAccount: '****5001',
                currency: 'TRY',
                txRows: [
                  '10.03.2026;10.03.2026;M1;DKT-M1;Market;100,00;;5.900,00;TRY',
                ],
              ),
              bankId: 1,
              accountId: 1,
            );
            final detail = await mImport.getBatchDetail(bId);
            expect(detail.files.single.file.accountIdentityStatus, 'verified');

            // Existing v2 records untouched
            expect(
              await DebtRepository(migratedDb).getDebtSummary(1),
              isNotNull,
            );
            expect(
              await RecurringRepository(migratedDb).getIncomeRules(),
              hasLength(1),
            );
            expect(
              await SubscriptionRepository(migratedDb).getSubscriptions(),
              hasLength(1),
            );
          } finally {
            await migratedDb.close();
          }
        } finally {
          driftRuntimeOptions.dontWarnAboutMultipleDatabases = prevWarn;
          await tempDir.delete(recursive: true);
        }
      },
    );

    test(
      'v3 plain & AES-256-GCM encrypted backup/restore preserves masked IDs and statement staging/audit tables',
      () async {
        final batchId = await importService.createBatch(notes: 'Backup batch');
        final fIds = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'bk.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            openingBalance: '10.000,00',
            closingBalance: '9.850,00',
            txRows: ['01.03.2026;01.03.2026;B1;BK-1;Kafe;150,00;;9.850,00;TRY'],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        await importService.approveAllSafeRows(fIds.single);
        await importService.commitBatch(batchId);

        final plain = await BackupService(db).exportToJsonString();
        final encrypted = await BackupService(
          db,
        ).exportToJsonString(password: 'BackupPassword2026!');

        for (final attempt in [
          (raw: plain, pwd: null),
          (raw: encrypted, pwd: 'BackupPassword2026!'),
        ]) {
          final dst = AppDatabase.forTesting(NativeDatabase.memory());
          try {
            await BackupService(
              dst,
            ).restoreFromRawString(attempt.raw, password: attempt.pwd);
            final acc = (await BankAccountRepository(
              dst,
            ).getAccountById(ziraat5001Try))!;
            expect(acc.maskedAccountNumber, '****5001');
            expect(acc.accountIdentifier, 'TR100001000000000000005001');
            expect(
              await BankAccountRepository(
                dst,
              ).computeAccountBalanceMinor(ziraat5001Try),
              985000,
            );
            expect(
              await dst.select(dst.statementImportBatches).get(),
              hasLength(1),
            );
            expect(
              await dst.select(dst.statementImportFiles).get(),
              hasLength(1),
            );
            expect(
              await dst.select(dst.statementImportRows).get(),
              hasLength(1),
            );
            expect(
              await dst.select(dst.statementReconciliationResults).get(),
              hasLength(1),
            );
            expect(
              await dst.select(dst.statementImportAuditLogs).get(),
              isNotEmpty,
            );
          } finally {
            await dst.close();
          }
        }
      },
    );

    test(
      'Backward-compatible v1 AND v2 backups restore cleanly into v3 DB',
      () async {
        final ts = DateTime(2026, 2, 10, 12, 0).toUtc().toIso8601String();
        final baseV1 = <String, List<Map<String, dynamic>>>{
          'banks': [
            {
              'id': 1,
              'name': 'Ziraat Bankası',
              'type': 'bank',
              'colorHex': '#0F766E',
              'iconName': 'account_balance',
              'notes': null,
              'isActive': true,
              'createdAt': ts,
              'updatedAt': ts,
            },
          ],
          'accounts': [
            {
              'id': 1,
              'bankId': 1,
              'name': 'TL Main',
              'accountType': 'current',
              'currency': 'TRY',
              'openingBalanceMinor': 50000,
              'description': null,
              'isActive': true,
              'createdAt': ts,
              'updatedAt': ts,
            },
          ],
          'categories': [],
          'transactions': [
            {
              'id': 1,
              'type': 'income',
              'accountId': 1,
              'categoryId': null,
              'amountMinor': 100000,
              'currency': 'TRY',
              'description': 'Legacy tx',
              'date': ts,
              'notes': null,
              'reference': null,
              'source': 'manual',
              'dedupeKey': null,
              'createdAt': ts,
              'updatedAt': ts,
            },
          ],
          'transfers': [],
          'debts': [],
          'debt_installments': [],
          'debt_payments': [],
          'notification_rules': [],
          'monitored_bank_senders': [],
          'pending_bank_suggestions': [],
          'app_settings': [],
        };

        final v1Json = jsonEncode({
          'format': BackupService.plainFormat,
          'schemaVersion': 1,
          'exportedAt': ts,
          'checksum': _sha256Checksum(baseV1),
          'data': baseV1,
        });

        final v2Data = <String, List<Map<String, dynamic>>>{
          ...baseV1,
          'recurring_income_rules': [],
          'recurring_expense_rules': [],
          'recurring_occurrences': [],
          'subscriptions': [
            {
              'id': 1,
              'name': 'Legacy Sub',
              'amountMinor': 9900,
              'currency': 'TRY',
              'billingFrequency': 'monthly',
              'customIntervalDays': null,
              'startDate': ts,
              'nextBillingDate': ts,
              'cancellationDate': null,
              'accountId': 1,
              'categoryId': null,
              'status': 'active',
              'recordingMode': 'confirmation',
              'reminderEnabled': true,
              'reminderDaysBefore': 2,
              'notes': null,
              'createdAt': ts,
              'updatedAt': ts,
            },
          ],
          'subscription_billing_periods': [],
        };
        final v2Json = jsonEncode({
          'format': BackupService.plainFormat,
          'schemaVersion': 2,
          'exportedAt': ts,
          'checksum': _sha256Checksum(v2Data),
          'data': v2Data,
        });

        for (final raw in [v1Json, v2Json]) {
          final dst = AppDatabase.forTesting(NativeDatabase.memory());
          try {
            await BackupService(dst).restoreFromRawString(raw);
            expect(
              await BankAccountRepository(dst).computeAccountBalanceMinor(1),
              150000,
            );
            final acc = (await BankAccountRepository(dst).getAccountById(1))!;
            expect(acc.maskedAccountNumber, isNull);
            expect(await dst.select(dst.statementImportBatches).get(), isEmpty);
          } finally {
            await dst.close();
          }
        }
      },
    );
  });

  group('Income, Expense & Transfer Separation in Reports (Scenario 22)', () {
    test(
      'Scenario 22: computePeriodIncomeExpense & ReportService separate income, expense, and internal transfers accurately',
      () async {
        final batchId = await importService.createBatch(notes: 'Full month');

        final f5001 = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'mar_5001.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5001',
            currency: 'TRY',
            openingBalance: '10.000,00',
            closingBalance: '22.500,00',
            txRows: [
              '01.03.2026;01.03.2026;S1;INC-1;Maaş Ödemesi;;15.000,00;25.000,00;TRY',
              '05.03.2026;05.03.2026;S2;EXP-1;Market Alışverişi;500,00;;24.500,00;TRY',
              '10.03.2026;10.03.2026;S3;TRF-99;Kendi Hesap Virman ****5002;2.000,00;;22.500,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5001Try,
        );
        final f5002 = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'mar_5002.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5002',
            currency: 'TRY',
            openingBalance: '5.000,00',
            closingBalance: '7.000,00',
            txRows: [
              '10.03.2026;10.03.2026;S4;TRF-99;Kendi Hesap Virman ****5001;;2.000,00;7.000,00;TRY',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5002Try,
        );
        final f5003 = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'mar_5003_usd.csv',
          bytes: _buildZiraatCsv(
            maskedAccount: '****5003',
            currency: 'USD',
            openingBalance: '1,000.00',
            closingBalance: '1,350.00',
            txRows: [
              '12.03.2026;12.03.2026;S5;USD-1;Consulting Fee;;400.00;1,400.00;USD',
              '15.03.2026;15.03.2026;S6;USD-2;Server Hosting;50.00;;1,350.00;USD',
            ],
          ),
          bankId: ziraatBankId,
          accountId: ziraat5003Usd,
        );

        for (final fid in [...f5001, ...f5002, ...f5003]) {
          await importService.approveAllSafeRows(fid);
        }
        final summary = await importService.commitBatch(batchId);
        expect(summary.committedTransactions, 4);
        expect(summary.committedTransfers, 1);

        final ie = await txRepo.computePeriodIncomeExpense(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
        );
        expect(ie.income.tryMinor, 1500000);
        expect(ie.expense.tryMinor, 50000);
        expect(ie.income.usdMinor, 40000);
        expect(ie.expense.usdMinor, 5000);

        final monthly = await reportService.getMonthlySummary(2026, 3);
        expect(monthly.income.tryMinor, 1500000);
        expect(monthly.expense.tryMinor, 50000);
        expect(monthly.net.tryMinor, 1450000);
        expect(monthly.income.usdMinor, 40000);
        expect(monthly.expense.usdMinor, 5000);
        expect(monthly.net.usdMinor, 35000);
        expect(monthly.transferCount, 1);
        expect(monthly.transactionCount, 4);
      },
    );
  });
}
