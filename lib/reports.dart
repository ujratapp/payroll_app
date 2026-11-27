import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'config.dart';

// =========================================================
// Printable PDF reports. Every report opens in a preview with
// Print and Share / Save buttons.
// ("Rs" is used because the built-in PDF font has no ₹ sign.)
// =========================================================

final _m0 = NumberFormat('#,##0');
final _m2 = NumberFormat('#,##0.00');
String rsPdf(num v) {
  final a = v.abs().toDouble();
  return '$pdfCur${a == a.roundToDouble() ? _m0.format(a) : _m2.format(a)}';
}

double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

/// Opens a report preview screen.
void openReport(
  BuildContext context, {
  required String title,
  required String fileName,
  required Future<Uint8List> Function() build,
}) {
  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: PdfPreview(
          build: (_) => build(),
          pdfFileName: fileName,
          canChangeOrientation: false,
          canChangePageFormat: false,
          canDebug: false,
        ),
      ),
    ),
  );
}

pw.Widget _header(String title, String subtitle) => pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(title, style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
        pw.Text(subtitle, style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
        pw.SizedBox(height: 10),
      ],
    );

pw.Widget _footer(pw.Context c) => pw.Align(
      alignment: pw.Alignment.centerRight,
      child: pw.Text(
        'Printed ${DateFormat('d MMM yyyy, h:mm a').format(DateTime.now())}  ·  '
        'Page ${c.pageNumber} of ${c.pagesCount}',
        style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
      ),
    );

pw.Widget _table(List<String> headers, List<List<String>> rows,
        {Set<int> right = const {}, Map<int, pw.TableColumnWidth>? widths}) =>
    pw.TableHelper.fromTextArray(
      headers: headers,
      data: rows,
      headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
      cellStyle: const pw.TextStyle(fontSize: 9),
      cellAlignments: {for (final i in right) i: pw.Alignment.centerRight},
      columnWidths: widths,
      border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
      cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
    );

// ---------------------------------------------------------
// Payments: who took money this month and why
// ---------------------------------------------------------
Future<Uint8List> paymentsReportPdf({
  required DateTime month,
  required List<Map<String, dynamic>> payments, // with staff(name, empcode, outlet_id)
  required List<Map<String, dynamic>> outlets,
  String? outletName, // when filtered to one outlet
}) async {
  final names = {for (final o in outlets) o['id']: o['name'].toString()};
  String outletOf(Map p) {
    final s = p['staff'];
    return (s is Map ? names[s['outlet_id']] : null) ?? 'No outlet';
  }

  final groups = <String, List<Map<String, dynamic>>>{};
  for (final o in [...outlets.map((o) => o['name'].toString()), 'No outlet']) {
    final g = payments.where((p) => outletOf(p) == o).toList()
      ..sort((a, b) => '${a['paid_on']}'.compareTo('${b['paid_on']}'));
    if (g.isNotEmpty) groups[o] = g;
  }

  final total = payments.fold(0.0, (a, p) => a + _n(p['amount']));
  final doc = pw.Document();
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(28),
    footer: _footer,
    build: (_) => [
      _header(
        'Payments - ${DateFormat('MMMM yyyy').format(month)}',
        '${outletName ?? 'All outlets'}  ·  ${payments.length} payments  ·  Total ${rsPdf(total)}',
      ),
      if (payments.isEmpty) pw.Text('No payments in this month.'),
      for (final e in groups.entries) ...[
        pw.SizedBox(height: 14),
        pw.Text(
          '${e.key}  -  ${rsPdf(e.value.fold(0.0, (a, p) => a + _n(p['amount'])))}',
          style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 4),
        _table(
          ['Date', 'Staff', 'For (purpose)', 'Paid by', 'Remarks', 'Amount'],
          [
            for (final p in e.value)
              [
                DateFormat('dd MMM').format(DateTime.parse('${p['paid_on']}')),
                (p['staff'] is Map ? p['staff']['name'] : '').toString(),
                (p['purpose'] ?? 'Salary').toString(),
                (p['payment_type'] ?? '').toString(),
                (p['note'] ?? '').toString(),
                rsPdf(_n(p['amount'])),
              ],
          ],
          right: {5},
          widths: {
            0: const pw.FixedColumnWidth(48),
            1: const pw.FlexColumnWidth(2.2),
            2: const pw.FlexColumnWidth(1.6),
            3: const pw.FixedColumnWidth(44),
            4: const pw.FlexColumnWidth(2.6),
            5: const pw.FixedColumnWidth(62),
          },
        ),
      ],
    ],
  ));
  return doc.save();
}

// ---------------------------------------------------------
// Staff list by outlet
// ---------------------------------------------------------
Future<Uint8List> staffListPdf({
  required List<Map<String, dynamic>> staff,
  required List<Map<String, dynamic>> outlets,
  required bool includeLeft,
  String? outletName,
}) async {
  String bal(double b) =>
      b.abs() < 0.005 ? 'Settled' : (b > 0 ? 'Due ${rsPdf(b)}' : 'Advance ${rsPdf(b)}');
  final order = [...outlets.map((o) => o['id']), null];
  final names = {for (final o in outlets) o['id']: o['name'].toString()};

  final doc = pw.Document();
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(28),
    footer: _footer,
    build: (_) => [
      _header(
        'Staff list',
        '${outletName ?? 'All outlets'}  ·  ${staff.length} staff'
            '${includeLeft ? '  ·  including staff who left' : ''}',
      ),
      for (final id in order)
        if (staff.any((s) => s['outlet_id'] == id)) ...[
          pw.SizedBox(height: 12),
          pw.Text(names[id] ?? 'No outlet',
              style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          _table(
            ['Name', 'Type', 'Emp', 'Salary / month', 'Joined', 'Opening balance', 'Status'],
            [
              for (final s in (staff.where((s) => s['outlet_id'] == id).toList()
                ..sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()))))
                [
                  '${s['name']}',
                  s['category'] == 'Local' ? 'Local' : 'Outer',
                  (s['empcode'] ?? '').toString().isEmpty ? 'Manual' : '${s['empcode']}',
                  _n(s['monthly_salary']) > 0 ? rsPdf(_n(s['monthly_salary'])) : 'Missing',
                  s['joining_date'] == null
                      ? ''
                      : DateFormat('d MMM yy').format(DateTime.parse('${s['joining_date']}')),
                  bal(_n(s['opening_balance'])),
                  s['active'] == true
                      ? 'Working'
                      : s['away_reason'] == 'Vacation'
                          ? 'On vacation'
                          : s['away_reason'] == 'Transferred'
                              ? 'Transferred'
                              : 'Left',
                ],
            ],
            right: {3},
          ),
        ],
    ],
  ));
  return doc.save();
}
