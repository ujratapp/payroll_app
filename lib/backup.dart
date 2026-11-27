import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_xlsio/xlsio.dart' as xl;

import 'config.dart';

// =========================================================
// One-tap Excel backup of all payroll data.
// Windows: saved in your Downloads folder (the folder opens).
// Phone: saved, then the share menu opens (WhatsApp, Drive, email...).
// =========================================================

Future<void> runExcelBackup(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(const SnackBar(content: Text('Making the Excel backup…')));
  try {
    final outlets = List<Map<String, dynamic>>.from(
        await supabase.from('outlets').select().order('sort_order'));
    final staff =
        List<Map<String, dynamic>>.from(await supabase.from('staff').select().order('name'));
    final payments = List<Map<String, dynamic>>.from(
        await supabase.from('payments').select().order('paid_on'));
    final attendance = List<Map<String, dynamic>>.from(
        await supabase.from('attendance_months').select().order('month'));
    final slips = List<Map<String, dynamic>>.from(
        await supabase.from('salary_slips').select().order('month'));
    List<Map<String, dynamic>> changes = [];
    try {
      changes = List<Map<String, dynamic>>.from(
          await supabase.from('salary_changes').select().order('created_at'));
    } catch (_) {}

    final outletName = {for (final o in outlets) o['id']: '${o['name']}'};
    final staffName = {for (final s in staff) s['id']: '${s['name']}'};
    final staffOutlet = {for (final s in staff) s['id']: outletName[s['outlet_id']] ?? ''};

    final book = xl.Workbook();
    var first = true;

    void sheet(String name, List<String> headers, List<List<dynamic>> rows) {
      final xl.Worksheet sh;
      if (first) {
        sh = book.worksheets[0];
        sh.name = name;
        first = false;
      } else {
        sh = book.worksheets.addWithName(name);
      }
      for (var c = 0; c < headers.length; c++) {
        final r = sh.getRangeByIndex(1, c + 1);
        r.setText(headers[c]);
        r.cellStyle.bold = true;
      }
      for (var i = 0; i < rows.length; i++) {
        final row = rows[i];
        for (var c = 0; c < row.length; c++) {
          final v = row[c];
          if (v == null) continue;
          final r = sh.getRangeByIndex(i + 2, c + 1);
          if (v is num) {
            r.setNumber(v.toDouble());
          } else if (v is bool) {
            r.setText(v ? 'Yes' : 'No');
          } else {
            r.setText('$v');
          }
        }
      }
      for (var c = 1; c <= headers.length; c++) {
        sh.autoFitColumn(c);
      }
    }

    sheet('Staff', [
      'Name', 'Outlet', 'Type', 'Empcode', 'Monthly salary', 'Joining date',
      'Opening balance (+Due / -Advance)', 'Opening month', 'Working'
    ], [
      for (final s in staff)
        [
          s['name'], outletName[s['outlet_id']] ?? '', s['category'] ?? 'Outer', s['empcode'],
          s['monthly_salary'], s['joining_date'], s['opening_balance'], s['opening_month'],
          s['active'] == true,
        ],
    ]);

    sheet('Payments', ['Date', 'Staff', 'Outlet', 'Purpose', 'Paid by', 'Remarks', 'Amount'], [
      for (final p in payments)
        [
          p['paid_on'], staffName[p['staff_id']] ?? '', staffOutlet[p['staff_id']] ?? '',
          p['purpose'], p['payment_type'], p['note'], p['amount'],
        ],
    ]);

    sheet('Attendance', ['Month', 'Staff', 'Outlet', 'Days', 'Machine days', 'Source', 'Change reason'], [
      for (final a in attendance)
        [
          a['month'], staffName[a['staff_id']] ?? '', staffOutlet[a['staff_id']] ?? '',
          a['days_present'], a['pdf_days'], a['source'], a['override_reason'],
        ],
    ]);

    sheet('Salary slips', [
      'Month', 'Staff', 'Outlet', 'Monthly salary', 'Days worked', 'Paid leave', 'Days counted',
      'Earned', 'Previous balance', 'Payments', 'Adjustment', 'Adjustment note',
      'Closing balance (+Due / -Advance)'
    ], [
      for (final s in slips)
        [
          s['month'], staffName[s['staff_id']] ?? '', outletName[s['outlet_id']] ?? staffOutlet[s['staff_id']] ?? '',
          s['monthly_salary'], s['actual_days'], s['paid_leave'], s['days_worked'], s['earned'],
          s['previous_balance'], s['payments_total'], s['adjustment'], s['adjustment_note'],
          s['closing_balance'],
        ],
    ]);

    if (changes.isNotEmpty) {
      sheet('Increments', ['Staff', 'Starts from', 'Old salary', 'New salary', 'Arrears', 'Entered on'], [
        for (final c in changes)
          [
            staffName[c['staff_id']] ?? '', c['effective_date'] ?? c['effective_month'],
            c['old_salary'], c['new_salary'], c['arrears'], c['created_at'],
          ],
      ]);
    }

    final List<int> bytes = book.saveAsStream();
    book.dispose();

    final name = 'UJRAT_backup_${DateFormat('yyyy-MM-dd_HHmm').format(DateTime.now())}.xlsx';
    messenger.hideCurrentSnackBar();

    if (Platform.isWindows) {
      final dir = Directory('${Platform.environment['USERPROFILE']}\\Downloads');
      final path = '${dir.path}\\$name';
      await File(path).writeAsBytes(bytes, flush: true);
      messenger.showSnackBar(SnackBar(
        content: Text('Backup saved in Downloads: $name'),
        duration: const Duration(seconds: 6),
      ));
      await Process.run('explorer.exe', ['/select,', path]);
    } else {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/$name');
      await file.writeAsBytes(bytes, flush: true);
      await SharePlus.instance.share(ShareParams(
        files: [XFile(file.path)],
        text: 'UJRAT backup ${DateFormat('d MMM yyyy').format(DateTime.now())}',
      ));
    }
  } catch (e) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text('Backup failed: $e')));
  }
}
