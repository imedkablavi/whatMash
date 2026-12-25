import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:xml/xml.dart';

import '../../services/monthly_review_service.dart';
import '../../services/report_service.dart';
import '../currency.dart';
import '../errors/app_exception.dart';
import 'simple_pdf_writer.dart';

/// Exports a [MonthlyReviewData] snapshot to CSV (UTF-8 BOM), OOXML XLSX, or
/// pure-Dart PDF 1.4.
///
/// Encoding notes:
/// - **CSV** prepends a UTF-8 BOM (`\uFEFF`) so Excel renders Arabic & Turkish
///   text accurately.
/// - **XLSX** stores UTF-8 `inlineStr` cells preserving full Arabic & Turkish
///   scripts.
/// - **PDF** uses Type1 Helvetica (ASCII-safe with Turkish transliteration).
class ReviewExporter {
  const ReviewExporter();

  static const String _utf8Bom = '\uFEFF';

  static String _periodLabel(MonthlyReviewData data) =>
      '${data.year}-${data.month.toString().padLeft(2, '0')}';

  static String _minorToDecimal(int minor) =>
      (minor / 100.0).toStringAsFixed(2);

  static String _categoryAscii(GroupBreakdown g) {
    final c = g.category;
    if (c == null) return 'Uncategorized';
    final custom = c.customName?.trim();
    if (custom != null && custom.isNotEmpty) {
      final ascii = SimplePdfDocument.sanitizeAscii(custom);
      if (ascii.replaceAll('?', '').trim().isNotEmpty) return ascii;
    }
    return SimplePdfDocument.sanitizeAscii(
      c.nameTr.isNotEmpty ? c.nameTr : c.nameAr,
    );
  }

  // ---------------------------------------------------------------------------
  // CSV Export (UTF-8 BOM)
  // ---------------------------------------------------------------------------

  /// Serializes [data] into a UTF-8 BOM CSV string compatible with Excel.
  String exportCsv(MonthlyReviewData data) {
    final rows = <List<Object?>>[
      ['WhatMash Monthly Financial Review', _periodLabel(data)],
      ['Generated At', data.generatedAt.toIso8601String()],
      ['Snapshot Status', data.isOutdated ? 'Outdated' : 'Up to date'],
      ['Data Fingerprint', data.dataFingerprint],
      const [],
      ['SUMMARY (SEPARATED BY CURRENCY)', 'TRY', 'USD'],
      [
        'Income',
        _minorToDecimal(data.summary.income.tryMinor),
        _minorToDecimal(data.summary.income.usdMinor),
      ],
      [
        'Expense',
        _minorToDecimal(data.summary.expense.tryMinor),
        _minorToDecimal(data.summary.expense.usdMinor),
      ],
      [
        'Net',
        _minorToDecimal(data.summary.net.tryMinor),
        _minorToDecimal(data.summary.net.usdMinor),
      ],
      [
        'Previous Month Income',
        _minorToDecimal(data.previousSummary.income.tryMinor),
        _minorToDecimal(data.previousSummary.income.usdMinor),
      ],
      [
        'Previous Month Expense',
        _minorToDecimal(data.previousSummary.expense.tryMinor),
        _minorToDecimal(data.previousSummary.expense.usdMinor),
      ],
      [
        'Income Delta (vs prev)',
        _minorToDecimal(data.incomeDelta.tryMinor),
        _minorToDecimal(data.incomeDelta.usdMinor),
      ],
      [
        'Expense Delta (vs prev)',
        _minorToDecimal(data.expenseDelta.tryMinor),
        _minorToDecimal(data.expenseDelta.usdMinor),
      ],
      ['Ordinary Transactions', data.summary.transactionCount, ''],
      ['Transfers', data.summary.transferCount, ''],
      ['Active Recurring Income Rules', data.recurringIncomeCount, ''],
      ['Active Recurring Expense Rules', data.recurringExpenseCount, ''],
      const [],
      ['SUBSCRIPTIONS', 'TRY', 'USD'],
      ['Active Subscriptions Count', data.activeSubscriptionsCount, ''],
      [
        'Paid This Month',
        _minorToDecimal(data.subscriptionsPaid.tryMinor),
        _minorToDecimal(data.subscriptionsPaid.usdMinor),
      ],
      [
        'Monthly Commitment',
        _minorToDecimal(data.subscriptionsMonthlyCommitment.tryMinor),
        _minorToDecimal(data.subscriptionsMonthlyCommitment.usdMinor),
      ],
      const [],
      ['DEBTS & SAVINGS', 'TRY', 'USD'],
      [
        'Outstanding Owed By Me',
        _minorToDecimal(data.debtReport.outstandingOwedByMe.tryMinor),
        _minorToDecimal(data.debtReport.outstandingOwedByMe.usdMinor),
      ],
      [
        'Outstanding Owed To Me',
        _minorToDecimal(data.debtReport.outstandingOwedToMe.tryMinor),
        _minorToDecimal(data.debtReport.outstandingOwedToMe.usdMinor),
      ],
      [
        'Period Debt Repayments',
        _minorToDecimal(data.debtReport.periodRepayments.tryMinor),
        _minorToDecimal(data.debtReport.periodRepayments.usdMinor),
      ],
      [
        'Period Debt Collections',
        _minorToDecimal(data.debtReport.periodCollections.tryMinor),
        _minorToDecimal(data.debtReport.periodCollections.usdMinor),
      ],
      ['Active Debts', data.debtReport.activeDebtCount, ''],
      ['Overdue Debts', data.debtReport.overdueDebtCount, ''],
      ['Paid Debts', data.debtReport.paidDebtCount, ''],
      [
        'Savings Net Contributions (Month)',
        _minorToDecimal(data.savingsContributions.tryMinor),
        _minorToDecimal(data.savingsContributions.usdMinor),
      ],
      ['Savings Goals Total', data.savingsGoalsCount, ''],
      ['Savings Goals Completed', data.savingsCompletedCount, ''],
      const [],
      [
        'CATEGORY BREAKDOWNS',
        'Currency',
        'Category AR',
        'Category TR',
        'Total',
        'Share %',
        'Tx Count',
      ],
      for (final g in data.categoryBreakdownsTry)
        [
          'Expense',
          'TRY',
          g.category?.customName?.trim().isNotEmpty == true
              ? g.category!.customName!
              : (g.category?.nameAr ?? 'غير مصنف'),
          g.category?.customName?.trim().isNotEmpty == true
              ? g.category!.customName!
              : (g.category?.nameTr ?? 'Kategorisiz'),
          _minorToDecimal(g.totalMinor),
          (g.share * 100).toStringAsFixed(2),
          g.transactionCount,
        ],
      for (final g in data.categoryBreakdownsUsd)
        [
          'Expense',
          'USD',
          g.category?.customName?.trim().isNotEmpty == true
              ? g.category!.customName!
              : (g.category?.nameAr ?? 'غير مصنف'),
          g.category?.customName?.trim().isNotEmpty == true
              ? g.category!.customName!
              : (g.category?.nameTr ?? 'Kategorisiz'),
          _minorToDecimal(g.totalMinor),
          (g.share * 100).toStringAsFixed(2),
          g.transactionCount,
        ],
      const [],
      [
        'BUDGETS',
        'Currency',
        'Limit',
        'Rollover',
        'Effective Limit',
        'Spent',
        'Remaining',
        'Used %',
        'Over Budget',
      ],
      for (final b in data.budgetRows)
        [
          b.name,
          b.currency.code,
          _minorToDecimal(b.limitMinor),
          _minorToDecimal(b.rolloverMinor),
          _minorToDecimal(b.effectiveLimitMinor),
          _minorToDecimal(b.spentMinor),
          _minorToDecimal(b.remainingMinor),
          b.percentUsed.toStringAsFixed(2),
          b.isOverBudget ? 'YES' : 'NO',
        ],
      const [],
      ['TODO SUMMARY', 'Count'],
      ['Total Tasks', data.todoTotal],
      ['Completed Tasks', data.todoCompleted],
      ['Overdue Tasks', data.todoOverdue],
    ];

    final buf = StringBuffer(_utf8Bom);
    for (final row in rows) {
      buf.writeln(row.map(_escapeCsvCell).join(','));
    }
    return buf.toString();
  }

  String _escapeCsvCell(Object? raw) {
    if (raw == null) return '';
    final isNumeric = raw is num;
    var value = raw.toString();
    // Guard against spreadsheet formula injection on text fields only.
    if (!isNumeric && value.isNotEmpty) {
      final first = value[0];
      if ((first == '=' ||
              first == '+' ||
              first == '@' ||
              first == '\t' ||
              first == '\r') ||
          (first == '-' && double.tryParse(value) == null)) {
        value = "'$value";
      }
    }
    if (value.contains(',') ||
        value.contains('"') ||
        value.contains('\n') ||
        value.contains('\r')) {
      return '"${value.replaceAll('"', '""')}"';
    }
    return value;
  }

  // ---------------------------------------------------------------------------
  // XLSX Export (OOXML Archive + XML)
  // ---------------------------------------------------------------------------

  /// Serializes [data] into a valid OOXML `.xlsx` workbook archive containing
  /// 5 worksheets: `Summary`, `Categories`, `Budgets`, `Debts_Savings`, `Todo`.
  Uint8List exportXlsx(MonthlyReviewData data) {
    final archive = Archive();

    void addXml(String path, String content) {
      final bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    }

    addXml('[Content_Types].xml', _buildContentTypesXml());
    addXml('_rels/.rels', _buildRootRelsXml());
    addXml('xl/workbook.xml', _buildWorkbookXml());
    addXml('xl/_rels/workbook.xml.rels', _buildWorkbookRelsXml());
    addXml('xl/styles.xml', _buildStylesXml());

    addXml('xl/worksheets/sheet1.xml', _buildSummarySheet(data));
    addXml('xl/worksheets/sheet2.xml', _buildCategoriesSheet(data));
    addXml('xl/worksheets/sheet3.xml', _buildBudgetsSheet(data));
    addXml('xl/worksheets/sheet4.xml', _buildDebtsSavingsSheet(data));
    addXml('xl/worksheets/sheet5.xml', _buildTodoSheet(data));

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }

  String _buildContentTypesXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'Types',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/package/2006/content-types',
      },
      nest: () {
        b.element(
          'Default',
          attributes: {
            'Extension': 'rels',
            'ContentType':
                'application/vnd.openxmlformats-package.relationships+xml',
          },
        );
        b.element(
          'Default',
          attributes: {'Extension': 'xml', 'ContentType': 'application/xml'},
        );
        b.element(
          'Override',
          attributes: {
            'PartName': '/xl/workbook.xml',
            'ContentType':
                'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml',
          },
        );
        b.element(
          'Override',
          attributes: {
            'PartName': '/xl/styles.xml',
            'ContentType':
                'application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml',
          },
        );
        for (var i = 1; i <= 5; i++) {
          b.element(
            'Override',
            attributes: {
              'PartName': '/xl/worksheets/sheet$i.xml',
              'ContentType':
                  'application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml',
            },
          );
        }
      },
    );
    return b.buildDocument().toXmlString();
  }

  String _buildRootRelsXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'Relationships',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/package/2006/relationships',
      },
      nest: () {
        b.element(
          'Relationship',
          attributes: {
            'Id': 'rId1',
            'Type':
                'http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument',
            'Target': 'xl/workbook.xml',
          },
        );
      },
    );
    return b.buildDocument().toXmlString();
  }

  String _buildWorkbookXml() {
    const names = ['Summary', 'Categories', 'Budgets', 'Debts_Savings', 'Todo'];
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'workbook',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/spreadsheetml/2006/main',
        'xmlns:r':
            'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
      },
      nest: () {
        b.element(
          'sheets',
          nest: () {
            for (var i = 0; i < names.length; i++) {
              b.element(
                'sheet',
                attributes: {
                  'name': names[i],
                  'sheetId': '${i + 1}',
                  'r:id': 'rId${i + 1}',
                },
              );
            }
          },
        );
      },
    );
    return b.buildDocument().toXmlString();
  }

  String _buildWorkbookRelsXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'Relationships',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/package/2006/relationships',
      },
      nest: () {
        for (var i = 1; i <= 5; i++) {
          b.element(
            'Relationship',
            attributes: {
              'Id': 'rId$i',
              'Type':
                  'http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet',
              'Target': 'worksheets/sheet$i.xml',
            },
          );
        }
        b.element(
          'Relationship',
          attributes: {
            'Id': 'rId6',
            'Type':
                'http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles',
            'Target': 'styles.xml',
          },
        );
      },
    );
    return b.buildDocument().toXmlString();
  }

  String _buildStylesXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'styleSheet',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/spreadsheetml/2006/main',
      },
      nest: () {
        b.element(
          'numFmts',
          attributes: {'count': '1'},
          nest: () {
            b.element(
              'numFmt',
              attributes: {'numFmtId': '164', 'formatCode': '#,##0.00'},
            );
          },
        );
        b.element(
          'fonts',
          attributes: {'count': '3'},
          nest: () {
            // 0: normal
            b.element(
              'font',
              nest: () {
                b.element('sz', attributes: {'val': '11'});
                b.element('name', attributes: {'val': 'Calibri'});
              },
            );
            // 1: bold white (header)
            b.element(
              'font',
              nest: () {
                b.element('b');
                b.element('sz', attributes: {'val': '11'});
                b.element('color', attributes: {'rgb': 'FFFFFFFF'});
                b.element('name', attributes: {'val': 'Calibri'});
              },
            );
            // 2: bold dark
            b.element(
              'font',
              nest: () {
                b.element('b');
                b.element('sz', attributes: {'val': '11'});
                b.element('color', attributes: {'rgb': 'FF0F172A'});
                b.element('name', attributes: {'val': 'Calibri'});
              },
            );
          },
        );
        b.element(
          'fills',
          attributes: {'count': '3'},
          nest: () {
            b.element(
              'fill',
              nest: () {
                b.element('patternFill', attributes: {'patternType': 'none'});
              },
            );
            b.element(
              'fill',
              nest: () {
                b.element(
                  'patternFill',
                  attributes: {'patternType': 'gray125'},
                );
              },
            );
            // 2: teal header
            b.element(
              'fill',
              nest: () {
                b.element(
                  'patternFill',
                  attributes: {'patternType': 'solid'},
                  nest: () {
                    b.element('fgColor', attributes: {'rgb': 'FF0F766E'});
                  },
                );
              },
            );
          },
        );
        b.element(
          'borders',
          attributes: {'count': '1'},
          nest: () {
            b.element(
              'border',
              nest: () {
                b.element('left');
                b.element('right');
                b.element('top');
                b.element('bottom');
                b.element('diagonal');
              },
            );
          },
        );
        b.element(
          'cellStyleXfs',
          attributes: {'count': '1'},
          nest: () {
            b.element(
              'xf',
              attributes: {
                'numFmtId': '0',
                'fontId': '0',
                'fillId': '0',
                'borderId': '0',
              },
            );
          },
        );
        b.element(
          'cellXfs',
          attributes: {'count': '4'},
          nest: () {
            // 0: default
            b.element(
              'xf',
              attributes: {
                'numFmtId': '0',
                'fontId': '0',
                'fillId': '0',
                'borderId': '0',
                'xfId': '0',
              },
            );
            // 1: header (bold white on teal)
            b.element(
              'xf',
              attributes: {
                'numFmtId': '0',
                'fontId': '1',
                'fillId': '2',
                'borderId': '0',
                'xfId': '0',
                'applyFont': '1',
                'applyFill': '1',
              },
            );
            // 2: bold label
            b.element(
              'xf',
              attributes: {
                'numFmtId': '0',
                'fontId': '2',
                'fillId': '0',
                'borderId': '0',
                'xfId': '0',
                'applyFont': '1',
              },
            );
            // 3: decimal number (#,##0.00)
            b.element(
              'xf',
              attributes: {
                'numFmtId': '164',
                'fontId': '0',
                'fillId': '0',
                'borderId': '0',
                'xfId': '0',
                'applyNumberFormat': '1',
              },
            );
          },
        );
      },
    );
    return b.buildDocument().toXmlString();
  }

  String _buildSummarySheet(MonthlyReviewData data) {
    final rows = <List<_XlsxCell>>[
      [
        _XlsxCell.header('WhatMash Monthly Review'),
        _XlsxCell.header(_periodLabel(data)),
        _XlsxCell.header(''),
      ],
      [
        _XlsxCell.label('Generated At'),
        _XlsxCell.text(data.generatedAt.toIso8601String()),
      ],
      [
        _XlsxCell.label('Status'),
        _XlsxCell.text(data.isOutdated ? 'Outdated' : 'Up to date'),
      ],
      [_XlsxCell.label('Fingerprint'), _XlsxCell.text(data.dataFingerprint)],
      const [],
      [
        _XlsxCell.header('Metric'),
        _XlsxCell.header('TRY'),
        _XlsxCell.header('USD'),
      ],
      [
        _XlsxCell.label('Income'),
        _XlsxCell.money(data.summary.income.tryMinor),
        _XlsxCell.money(data.summary.income.usdMinor),
      ],
      [
        _XlsxCell.label('Expense'),
        _XlsxCell.money(data.summary.expense.tryMinor),
        _XlsxCell.money(data.summary.expense.usdMinor),
      ],
      [
        _XlsxCell.label('Net'),
        _XlsxCell.money(data.summary.net.tryMinor),
        _XlsxCell.money(data.summary.net.usdMinor),
      ],
      [
        _XlsxCell.text('Previous Month Income'),
        _XlsxCell.money(data.previousSummary.income.tryMinor),
        _XlsxCell.money(data.previousSummary.income.usdMinor),
      ],
      [
        _XlsxCell.text('Previous Month Expense'),
        _XlsxCell.money(data.previousSummary.expense.tryMinor),
        _XlsxCell.money(data.previousSummary.expense.usdMinor),
      ],
      [
        _XlsxCell.text('Income Delta (vs prev)'),
        _XlsxCell.money(data.incomeDelta.tryMinor),
        _XlsxCell.money(data.incomeDelta.usdMinor),
      ],
      [
        _XlsxCell.text('Expense Delta (vs prev)'),
        _XlsxCell.money(data.expenseDelta.tryMinor),
        _XlsxCell.money(data.expenseDelta.usdMinor),
      ],
      [
        _XlsxCell.text('Subscriptions Paid (Month)'),
        _XlsxCell.money(data.subscriptionsPaid.tryMinor),
        _XlsxCell.money(data.subscriptionsPaid.usdMinor),
      ],
      [
        _XlsxCell.text('Subscriptions Monthly Commitment'),
        _XlsxCell.money(data.subscriptionsMonthlyCommitment.tryMinor),
        _XlsxCell.money(data.subscriptionsMonthlyCommitment.usdMinor),
      ],
      const [],
      [_XlsxCell.header('Activity Counts'), _XlsxCell.header('Value')],
      [
        _XlsxCell.text('Ordinary Transactions'),
        _XlsxCell.integer(data.summary.transactionCount),
      ],
      [
        _XlsxCell.text('Transfers'),
        _XlsxCell.integer(data.summary.transferCount),
      ],
      [
        _XlsxCell.text('Active Subscriptions'),
        _XlsxCell.integer(data.activeSubscriptionsCount),
      ],
      [
        _XlsxCell.text('Active Recurring Income Rules'),
        _XlsxCell.integer(data.recurringIncomeCount),
      ],
      [
        _XlsxCell.text('Active Recurring Expense Rules'),
        _XlsxCell.integer(data.recurringExpenseCount),
      ],
    ];
    return _buildWorksheetXml(rows, colWidths: const [34, 22, 22]);
  }

  String _buildCategoriesSheet(MonthlyReviewData data) {
    final rows = <List<_XlsxCell>>[
      [
        _XlsxCell.header('Currency'),
        _XlsxCell.header('Category (AR)'),
        _XlsxCell.header('Category (TR)'),
        _XlsxCell.header('Total'),
        _XlsxCell.header('Share %'),
        _XlsxCell.header('Transactions'),
      ],
    ];

    void addGroup(String curr, List<GroupBreakdown> items) {
      for (final g in items) {
        final c = g.category;
        final custom = c?.customName?.trim();
        final nameAr = (custom != null && custom.isNotEmpty)
            ? custom
            : (c?.nameAr ?? 'غير مصنف');
        final nameTr = (custom != null && custom.isNotEmpty)
            ? custom
            : (c?.nameTr ?? 'Kategorisiz');
        rows.add([
          _XlsxCell.text(curr),
          _XlsxCell.text(nameAr),
          _XlsxCell.text(nameTr),
          _XlsxCell.money(g.totalMinor),
          _XlsxCell.decimal(g.share * 100),
          _XlsxCell.integer(g.transactionCount),
        ]);
      }
    }

    addGroup('TRY', data.categoryBreakdownsTry);
    addGroup('USD', data.categoryBreakdownsUsd);

    return _buildWorksheetXml(rows, colWidths: const [12, 24, 24, 16, 12, 14]);
  }

  String _buildBudgetsSheet(MonthlyReviewData data) {
    final rows = <List<_XlsxCell>>[
      [
        _XlsxCell.header('Budget'),
        _XlsxCell.header('Currency'),
        _XlsxCell.header('Base Limit'),
        _XlsxCell.header('Rollover'),
        _XlsxCell.header('Effective Limit'),
        _XlsxCell.header('Spent'),
        _XlsxCell.header('Remaining'),
        _XlsxCell.header('Used %'),
        _XlsxCell.header('Over Budget'),
      ],
    ];

    for (final b in data.budgetRows) {
      rows.add([
        _XlsxCell.text(b.name),
        _XlsxCell.text(b.currency.code),
        _XlsxCell.money(b.limitMinor),
        _XlsxCell.money(b.rolloverMinor),
        _XlsxCell.money(b.effectiveLimitMinor),
        _XlsxCell.money(b.spentMinor),
        _XlsxCell.money(b.remainingMinor),
        _XlsxCell.decimal(b.percentUsed),
        _XlsxCell.text(b.isOverBudget ? 'YES' : 'NO'),
      ]);
    }

    return _buildWorksheetXml(
      rows,
      colWidths: const [24, 12, 14, 14, 16, 14, 14, 12, 14],
    );
  }

  String _buildDebtsSavingsSheet(MonthlyReviewData data) {
    final rows = <List<_XlsxCell>>[
      [
        _XlsxCell.header('Debt & Savings Metric'),
        _XlsxCell.header('TRY'),
        _XlsxCell.header('USD'),
      ],
      [
        _XlsxCell.label('Total Principal Owed By Me'),
        _XlsxCell.money(data.debtReport.totalPrincipalOwedByMe.tryMinor),
        _XlsxCell.money(data.debtReport.totalPrincipalOwedByMe.usdMinor),
      ],
      [
        _XlsxCell.label('Total Principal Owed To Me'),
        _XlsxCell.money(data.debtReport.totalPrincipalOwedToMe.tryMinor),
        _XlsxCell.money(data.debtReport.totalPrincipalOwedToMe.usdMinor),
      ],
      [
        _XlsxCell.label('Outstanding Owed By Me'),
        _XlsxCell.money(data.debtReport.outstandingOwedByMe.tryMinor),
        _XlsxCell.money(data.debtReport.outstandingOwedByMe.usdMinor),
      ],
      [
        _XlsxCell.label('Outstanding Owed To Me'),
        _XlsxCell.money(data.debtReport.outstandingOwedToMe.tryMinor),
        _XlsxCell.money(data.debtReport.outstandingOwedToMe.usdMinor),
      ],
      [
        _XlsxCell.text('Period Repayments'),
        _XlsxCell.money(data.debtReport.periodRepayments.tryMinor),
        _XlsxCell.money(data.debtReport.periodRepayments.usdMinor),
      ],
      [
        _XlsxCell.text('Period Collections'),
        _XlsxCell.money(data.debtReport.periodCollections.tryMinor),
        _XlsxCell.money(data.debtReport.periodCollections.usdMinor),
      ],
      [
        _XlsxCell.label('Savings Net Contributions (Month)'),
        _XlsxCell.money(data.savingsContributions.tryMinor),
        _XlsxCell.money(data.savingsContributions.usdMinor),
      ],
      const [],
      [_XlsxCell.header('Counts'), _XlsxCell.header('Value')],
      [
        _XlsxCell.text('Active Debts'),
        _XlsxCell.integer(data.debtReport.activeDebtCount),
      ],
      [
        _XlsxCell.text('Overdue Debts'),
        _XlsxCell.integer(data.debtReport.overdueDebtCount),
      ],
      [
        _XlsxCell.text('Paid Debts'),
        _XlsxCell.integer(data.debtReport.paidDebtCount),
      ],
      [
        _XlsxCell.text('Savings Goals Total'),
        _XlsxCell.integer(data.savingsGoalsCount),
      ],
      [
        _XlsxCell.text('Savings Goals Completed'),
        _XlsxCell.integer(data.savingsCompletedCount),
      ],
    ];
    return _buildWorksheetXml(rows, colWidths: const [34, 18, 18]);
  }

  String _buildTodoSheet(MonthlyReviewData data) {
    final rows = <List<_XlsxCell>>[
      [_XlsxCell.header('Todo Metric'), _XlsxCell.header('Count')],
      [_XlsxCell.text('Total Tasks'), _XlsxCell.integer(data.todoTotal)],
      [
        _XlsxCell.text('Completed Tasks'),
        _XlsxCell.integer(data.todoCompleted),
      ],
      [_XlsxCell.text('Overdue Tasks'), _XlsxCell.integer(data.todoOverdue)],
    ];
    return _buildWorksheetXml(rows, colWidths: const [24, 14]);
  }

  String _buildWorksheetXml(
    List<List<_XlsxCell>> rows, {
    required List<int> colWidths,
  }) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'worksheet',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/spreadsheetml/2006/main',
      },
      nest: () {
        if (colWidths.isNotEmpty) {
          b.element(
            'cols',
            nest: () {
              for (var i = 0; i < colWidths.length; i++) {
                b.element(
                  'col',
                  attributes: {
                    'min': '${i + 1}',
                    'max': '${i + 1}',
                    'width': '${colWidths[i]}',
                    'customWidth': '1',
                  },
                );
              }
            },
          );
        }
        b.element(
          'sheetData',
          nest: () {
            for (var r = 0; r < rows.length; r++) {
              final cells = rows[r];
              if (cells.isEmpty) continue;
              b.element(
                'row',
                attributes: {'r': '${r + 1}'},
                nest: () {
                  for (var c = 0; c < cells.length; c++) {
                    final cell = cells[c];
                    final ref = '${_colLetter(c)}${r + 1}';
                    final attrs = <String, String>{
                      'r': ref,
                      if (cell.styleIndex > 0) 's': '${cell.styleIndex}',
                      if (!cell.isNumber) 't': 'inlineStr',
                    };
                    b.element(
                      'c',
                      attributes: attrs,
                      nest: () {
                        if (cell.isNumber) {
                          b.element('v', nest: cell.value);
                        } else {
                          b.element(
                            'is',
                            nest: () {
                              b.element(
                                't',
                                attributes: {'xml:space': 'preserve'},
                                nest: _stripInvalidXmlChars(cell.value),
                              );
                            },
                          );
                        }
                      },
                    );
                  }
                },
              );
            }
          },
        );
      },
    );
    return b.buildDocument().toXmlString();
  }

  String _colLetter(int index) {
    var n = index;
    var label = '';
    while (n >= 0) {
      label = String.fromCharCode(65 + (n % 26)) + label;
      n = (n ~/ 26) - 1;
    }
    return label;
  }

  String _stripInvalidXmlChars(String input) {
    final buf = StringBuffer();
    for (final rune in input.runes) {
      if (rune == 0x9 ||
          rune == 0xA ||
          rune == 0xD ||
          (rune >= 0x20 && rune <= 0xD7FF) ||
          (rune >= 0xE000 && rune <= 0xFFFD) ||
          (rune >= 0x10000 && rune <= 0x10FFFF)) {
        buf.writeCharCode(rune);
      }
    }
    return buf.toString();
  }

  // ---------------------------------------------------------------------------
  // PDF 1.4 Export (Pure-Dart ASCII-safe)
  // ---------------------------------------------------------------------------

  /// Serializes [data] into valid PDF 1.4 binary bytes using [SimplePdfDocument].
  Uint8List exportPdf(MonthlyReviewData data) {
    final period = _periodLabel(data);
    final doc = SimplePdfDocument(
      title: 'WhatMash Monthly Financial Review - $period',
      author: 'WhatMash',
    );

    doc.addTitle('WhatMash Monthly Review ($period)');
    doc.addSubtitle(
      'Generated: ${data.generatedAt.toIso8601String()}  |  '
      'Status: ${data.isOutdated ? "Outdated (data changed)" : "Up to date"}',
    );
    doc.addParagraph(
      'Note: PDF uses standard ASCII Helvetica (Turkish characters transliterated). '
      'Export as CSV (UTF-8 BOM) or XLSX for full Arabic and Turkish text.',
      fontSize: 8.5,
      muted: true,
    );

    // Summary
    doc.addSectionHeader('Monthly Summary (Currencies Separated)');
    doc.addKeyValueRow(
      'Income (TRY)',
      _fmtMoneyPdf(data.summary.income.tryMinor, CurrencyCode.tryCurrency),
      boldValue: true,
    );
    doc.addKeyValueRow(
      'Expense (TRY)',
      _fmtMoneyPdf(data.summary.expense.tryMinor, CurrencyCode.tryCurrency),
    );
    doc.addKeyValueRow(
      'Net (TRY)',
      _fmtMoneyPdf(data.summary.net.tryMinor, CurrencyCode.tryCurrency),
      boldValue: true,
    );
    doc.addDivider();
    doc.addKeyValueRow(
      'Income (USD)',
      _fmtMoneyPdf(data.summary.income.usdMinor, CurrencyCode.usd),
      boldValue: true,
    );
    doc.addKeyValueRow(
      'Expense (USD)',
      _fmtMoneyPdf(data.summary.expense.usdMinor, CurrencyCode.usd),
    );
    doc.addKeyValueRow(
      'Net (USD)',
      _fmtMoneyPdf(data.summary.net.usdMinor, CurrencyCode.usd),
      boldValue: true,
    );
    doc.addDivider();
    doc.addKeyValueRow(
      'Ordinary Transactions',
      '${data.summary.transactionCount}',
    );
    doc.addKeyValueRow('Transfers', '${data.summary.transferCount}');

    // Month-over-Month Deltas
    doc.addSectionHeader('Month-over-Month Deltas');
    doc.addKeyValueRow(
      'Income Delta (TRY)',
      _fmtMoneyPdf(
        data.incomeDelta.tryMinor,
        CurrencyCode.tryCurrency,
        signed: true,
      ),
    );
    doc.addKeyValueRow(
      'Expense Delta (TRY)',
      _fmtMoneyPdf(
        data.expenseDelta.tryMinor,
        CurrencyCode.tryCurrency,
        signed: true,
      ),
    );
    doc.addKeyValueRow(
      'Income Delta (USD)',
      _fmtMoneyPdf(data.incomeDelta.usdMinor, CurrencyCode.usd, signed: true),
    );
    doc.addKeyValueRow(
      'Expense Delta (USD)',
      _fmtMoneyPdf(data.expenseDelta.usdMinor, CurrencyCode.usd, signed: true),
    );

    // Subscriptions & Recurring
    doc.addSectionHeader('Subscriptions & Recurring Rules');
    doc.addKeyValueRow(
      'Active Subscriptions',
      '${data.activeSubscriptionsCount}',
    );
    doc.addKeyValueRow(
      'Subscriptions Paid (TRY / USD)',
      '${_fmtMoneyPdf(data.subscriptionsPaid.tryMinor, CurrencyCode.tryCurrency)}  |  '
          '${_fmtMoneyPdf(data.subscriptionsPaid.usdMinor, CurrencyCode.usd)}',
    );
    doc.addKeyValueRow(
      'Monthly Commitment (TRY / USD)',
      '${_fmtMoneyPdf(data.subscriptionsMonthlyCommitment.tryMinor, CurrencyCode.tryCurrency)}  |  '
          '${_fmtMoneyPdf(data.subscriptionsMonthlyCommitment.usdMinor, CurrencyCode.usd)}',
    );
    doc.addKeyValueRow(
      'Active Recurring Rules (Income / Expense)',
      '${data.recurringIncomeCount} / ${data.recurringExpenseCount}',
    );

    // Debts & Savings
    doc.addSectionHeader('Debts & Savings');
    doc.addKeyValueRow(
      'Outstanding Owed By Me (TRY / USD)',
      '${_fmtMoneyPdf(data.debtReport.outstandingOwedByMe.tryMinor, CurrencyCode.tryCurrency)}  |  '
          '${_fmtMoneyPdf(data.debtReport.outstandingOwedByMe.usdMinor, CurrencyCode.usd)}',
    );
    doc.addKeyValueRow(
      'Outstanding Owed To Me (TRY / USD)',
      '${_fmtMoneyPdf(data.debtReport.outstandingOwedToMe.tryMinor, CurrencyCode.tryCurrency)}  |  '
          '${_fmtMoneyPdf(data.debtReport.outstandingOwedToMe.usdMinor, CurrencyCode.usd)}',
    );
    doc.addKeyValueRow(
      'Period Repayments (TRY / USD)',
      '${_fmtMoneyPdf(data.debtReport.periodRepayments.tryMinor, CurrencyCode.tryCurrency)}  |  '
          '${_fmtMoneyPdf(data.debtReport.periodRepayments.usdMinor, CurrencyCode.usd)}',
    );
    doc.addKeyValueRow(
      'Period Collections (TRY / USD)',
      '${_fmtMoneyPdf(data.debtReport.periodCollections.tryMinor, CurrencyCode.tryCurrency)}  |  '
          '${_fmtMoneyPdf(data.debtReport.periodCollections.usdMinor, CurrencyCode.usd)}',
    );
    doc.addKeyValueRow(
      'Debts (Active / Overdue / Paid)',
      '${data.debtReport.activeDebtCount} / ${data.debtReport.overdueDebtCount} / ${data.debtReport.paidDebtCount}',
    );
    doc.addKeyValueRow(
      'Savings Contributions (TRY / USD)',
      '${_fmtMoneyPdf(data.savingsContributions.tryMinor, CurrencyCode.tryCurrency, signed: true)}  |  '
          '${_fmtMoneyPdf(data.savingsContributions.usdMinor, CurrencyCode.usd, signed: true)}',
    );
    doc.addKeyValueRow(
      'Savings Goals (Completed / Total)',
      '${data.savingsCompletedCount} / ${data.savingsGoalsCount}',
    );

    // Budgets
    if (data.budgetRows.isNotEmpty) {
      doc.addSectionHeader('Budgets');
      for (final b in data.budgetRows) {
        final status = b.isOverBudget ? ' [OVER]' : '';
        doc.addKeyValueRow(
          '${b.name} (${b.currency.code})$status',
          '${_fmtMoneyPdf(b.spentMinor, b.currency)} / '
              '${_fmtMoneyPdf(b.effectiveLimitMinor, b.currency)} '
              '(${b.percentUsed.toStringAsFixed(1)}%)',
          boldValue: b.isOverBudget,
        );
      }
    }

    // Categories TRY
    if (data.categoryBreakdownsTry.isNotEmpty) {
      doc.addSectionHeader('Expense Categories (TRY)');
      for (final g in data.categoryBreakdownsTry) {
        doc.addKeyValueRow(
          '${_categoryAscii(g)} (${g.transactionCount} tx)',
          '${_fmtMoneyPdf(g.totalMinor, CurrencyCode.tryCurrency)} (${(g.share * 100).toStringAsFixed(1)}%)',
        );
      }
    }

    // Categories USD
    if (data.categoryBreakdownsUsd.isNotEmpty) {
      doc.addSectionHeader('Expense Categories (USD)');
      for (final g in data.categoryBreakdownsUsd) {
        doc.addKeyValueRow(
          '${_categoryAscii(g)} (${g.transactionCount} tx)',
          '${_fmtMoneyPdf(g.totalMinor, CurrencyCode.usd)} (${(g.share * 100).toStringAsFixed(1)}%)',
        );
      }
    }

    // Todo
    doc.addSectionHeader('Todo Summary');
    doc.addKeyValueRow('Total Tasks', '${data.todoTotal}');
    doc.addKeyValueRow('Completed Tasks', '${data.todoCompleted}');
    doc.addKeyValueRow('Overdue Tasks', '${data.todoOverdue}');

    doc.addSpacing(8);
    doc.addParagraph(
      'Data Fingerprint: ${data.dataFingerprint}',
      fontSize: 7.5,
      muted: true,
    );

    return doc.build();
  }

  String _fmtMoneyPdf(int minor, CurrencyCode currency, {bool signed = false}) {
    final prefix = minor < 0 ? '-' : (signed && minor > 0 ? '+' : '');
    final abs = minor.abs();
    final whole = abs ~/ 100;
    final frac = (abs % 100).toString().padLeft(2, '0');
    return '$prefix$whole.$frac ${currency.code}';
  }

  // ---------------------------------------------------------------------------
  // Save & Share
  // ---------------------------------------------------------------------------

  /// Writes the exported review (`csv`, `xlsx`, or `pdf`) to a temporary file
  /// and opens the platform share sheet via `share_plus`.
  Future<File> saveAndShare({
    required MonthlyReviewData data,
    required String format,
    bool share = true,
  }) async {
    final normalized = format.trim().toLowerCase();
    final period = _periodLabel(data);
    final Uint8List bytes;
    final String ext;
    final String mime;

    switch (normalized) {
      case 'csv':
        bytes = Uint8List.fromList(utf8.encode(exportCsv(data)));
        ext = 'csv';
        mime = 'text/csv';
      case 'xlsx':
        bytes = exportXlsx(data);
        ext = 'xlsx';
        mime =
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case 'pdf':
        bytes = exportPdf(data);
        ext = 'pdf';
        mime = 'application/pdf';
      default:
        throw ValidationException(
          'Unsupported export format "$format". Use csv, xlsx, or pdf.',
          code: 'unsupported_export_format',
        );
    }

    final tmpDir = await getTemporaryDirectory();
    final fileName = 'whatmash_review_${period.replaceAll('-', '_')}.$ext';
    final file = File(p.join(tmpDir.path, fileName));
    await file.writeAsBytes(bytes, flush: true);

    if (share) {
      await Share.shareXFiles([
        XFile(file.path, mimeType: mime),
      ], subject: 'WhatMash Monthly Review ($period)');
    }

    return file;
  }
}

class _XlsxCell {
  const _XlsxCell._(this.value, this.isNumber, this.styleIndex);

  factory _XlsxCell.text(String v) => _XlsxCell._(v, false, 0);
  factory _XlsxCell.header(String v) => _XlsxCell._(v, false, 1);
  factory _XlsxCell.label(String v) => _XlsxCell._(v, false, 2);
  factory _XlsxCell.money(int minor) =>
      _XlsxCell._((minor / 100.0).toStringAsFixed(2), true, 3);
  factory _XlsxCell.decimal(double v) =>
      _XlsxCell._(v.toStringAsFixed(2), true, 3);
  factory _XlsxCell.integer(int v) => _XlsxCell._(v.toString(), true, 0);

  final String value;
  final bool isNumber;
  final int styleIndex;
}
