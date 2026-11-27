import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:syncfusion_flutter_xlsio/xlsio.dart' as xl;

import 'config.dart';
import 'staff_page.dart' show staffRoles;
import 'xlsx_reader.dart';

// =========================================================
// Add many staff at once from Excel:
//  1. Download the sample sheet   2. Fill it   3. Upload it here, check, Save.
// Rows with the same machine code (or same name in the same outlet) update
// that staff member; other rows are added as new staff.
// =========================================================

const _cols = [
  'Name *',
  'Outlet *',
  'Monthly salary *',
  'Job role',
  'Type (Local / Outer)',
  'Machine code',
  'Mobile number',
  'Joining date (DD-MM-YYYY)',
  'Opening balance (+ we owe / - advance)',
  'Pay type (Monthly / Daily)',
  'Shift (e.g. 09:00-18:00)',
  'Status (Working / Vacation / Left)',
  'Note',
];

class StaffImportPage extends StatefulWidget {
  const StaffImportPage({super.key});

  @override
  State<StaffImportPage> createState() => _StaffImportPageState();
}

class _Line {
  final int rowNo;
  final Map<String, dynamic> data;
  final List<String> problems;
  final String? updateId; // existing staff to update
  final String name;
  final String outlet;
  _Line(this.rowNo, this.data, this.problems, this.updateId, this.name, this.outlet);
  bool get ok => problems.isEmpty;
}

class _StaffImportPageState extends State<StaffImportPage> {
  bool _busy = false;
  String? _message;
  String? _fileName;
  List<_Line> _lines = [];
  bool _saved = false;

  // ---------- 1. sample sheet ----------
  Future<void> _downloadSample() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final outlets = await supabase.from('outlets').select('name').order('sort_order').order('name');
      final outletNames = [for (final o in outlets) '${o['name']}'];
      final book = xl.Workbook();
      final sh = book.worksheets[0];
      sh.name = 'Staff';
      for (var c = 0; c < _cols.length; c++) {
        final r = sh.getRangeByIndex(1, c + 1);
        r.setText(_cols[c]);
        r.cellStyle.bold = true;
        r.cellStyle.backColor = '#D9EAD3';
      }
      final example = [
        'EXAMPLE - delete this row',
        outletNames.isNotEmpty ? outletNames.first : 'Camp',
        '12000',
        'Cashier',
        'Local',
        '0101',
        '9876543210',
        '01-11-2026',
        '0',
        'Monthly',
        '',
        'Working',
        '',
      ];
      for (var c = 0; c < example.length; c++) {
        final r = sh.getRangeByIndex(2, c + 1);
        if (c == 2 || c == 8) {
          r.setNumber(double.parse(example[c]));
        } else {
          r.setText(example[c]);
        }
        r.cellStyle.fontColor = '#888888';
        r.cellStyle.italic = true;
      }
      // machine code, mobile and date as text so Excel keeps 0101 and 01-11-2026 as typed
      sh.getRangeByName('F2:H500').numberFormat = '@';
      sh.getRangeByName('K2:K500').numberFormat = '@';
      for (var c = 1; c <= _cols.length; c++) {
        sh.autoFitColumn(c);
      }

      final help = book.worksheets.addWithName('Help');
      final lines = <List<String>>[
        ['HOW TO FILL'],
        ['One row per staff member. Columns with * must be filled.'],
        ['Delete the grey EXAMPLE row before uploading.'],
        ['Outlet: write the outlet name exactly as below.'],
        ['Job role: one of the roles below (or leave empty).'],
        ['Type: Local or Outer (empty = Outer). Local staff get the monthly paid leave.'],
        ['Machine code: the employee code in the biometric machine (e.g. 0101).'],
        ['Mobile number: 10 digits (used later for the staff app login).'],
        ['Opening balance: money you owe the staff member today (e.g. 3000), or advance they have taken (e.g. -2000). Empty = 0.'],
        ['Pay type: Monthly (salary column = salary per month) or Daily (salary column = wage per day). Empty = Monthly.'],
        ['Shift: start-end time, e.g. 09:00-18:00. Empty = the outlet\'s hours.'],
        ['Status: Working, Vacation (on leave / gone home), Transferred or Left. Empty = Working.'],
        ['Note: anything you want to remember about this person (shown on their staff page).'],
        ['Same machine code (or same name in the same outlet) as existing staff = that staff member is UPDATED.'],
        [''],
        ['OUTLETS IN YOUR UJRAT'],
        for (final o in outletNames) [o],
        if (outletNames.isEmpty) ['(no outlets yet: add them in UJRAT Settings first)'],
        [''],
        ['JOB ROLES'],
        for (final r in staffRoles) [r],
      ];
      for (var i = 0; i < lines.length; i++) {
        final r = help.getRangeByIndex(i + 1, 1);
        r.setText(lines[i].first);
        if (const ['HOW TO FILL', 'OUTLETS IN YOUR UJRAT', 'JOB ROLES'].contains(lines[i].first)) {
          r.cellStyle.bold = true;
        }
      }
      help.getRangeByIndex(1, 1).columnWidth = 110;

      final List<int> bytes = book.saveAsStream();
      book.dispose();
      const name = 'UJRAT_staff_sample.xlsx';
      if (Platform.isWindows) {
        final path = '${Platform.environment['USERPROFILE']}\\Downloads\\$name';
        await File(path).writeAsBytes(bytes, flush: true);
        setState(() => _message = 'Sample saved in Downloads: $name. Fill it in Excel, save, then tap "Upload filled sheet".');
        await Process.run('explorer.exe', ['/select,', path]);
      } else {
        final dir = await getTemporaryDirectory();
        final f = File('${dir.path}/$name');
        await f.writeAsBytes(bytes, flush: true);
        await SharePlus.instance.share(ShareParams(files: [XFile(f.path)], text: 'UJRAT staff sheet'));
      }
    } catch (e) {
      setState(() => _message = 'Could not make the sample: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------- 2. upload + check ----------
  String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
  String _code(String s) => s.trim().replaceFirst(RegExp(r'^0+(?=\d)'), '');

  Future<void> _upload() async {
    final res = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'csv', 'xls'],
    );
    if (res.isEmpty) return;
    final f = res.first;
    final fname = (f.path ?? 'staff.xlsx').split(RegExp(r'[\\/]')).last;
    setState(() {
      _busy = true;
      _message = null;
      _lines = [];
      _saved = false;
      _fileName = fname;
    });
    try {
      final bytes = await f.readAsBytes();
      final rows = readSheet(bytes, fname);
      final outlets = await supabase.from('outlets').select('id, name');
      final outletByName = {for (final o in outlets) _norm('${o['name']}'): o};
      final existing = await supabase.from('staff').select('id, name, empcode, outlet_id, phone');
      final byCode = <String, Map<String, dynamic>>{};
      final byNameOutlet = <String, Map<String, dynamic>>{};
      final phoneOwner = <String, String>{};
      for (final s in existing) {
        final c = _code('${s['empcode'] ?? ''}');
        if (c.isNotEmpty) byCode[c] = Map<String, dynamic>.from(s);
        byNameOutlet['${_norm('${s['name']}')}|${s['outlet_id']}'] = Map<String, dynamic>.from(s);
        if ((s['phone'] ?? '').toString().isNotEmpty) phoneOwner['${s['phone']}'] = '${s['id']}';
      }

      // find the header row (the one that starts with "Name")
      var head = rows.indexWhere((r) => r.isNotEmpty && _norm(r.first).startsWith('name'));
      if (head < 0) head = 0;
      String cell(List<String> r, int i) => i < r.length ? r[i].trim() : '';

      final lines = <_Line>[];
      final seenCodes = <String>{};
      final seenPhones = <String>{};
      final monthStart = DateFormat('yyyy-MM-dd').format(DateTime(DateTime.now().year, DateTime.now().month, 1));
      for (var i = head + 1; i < rows.length; i++) {
        final r = rows[i];
        final name = cell(r, 0);
        if (r.every((c) => c.trim().isEmpty)) continue;
        if (name.toUpperCase().startsWith('EXAMPLE')) continue;
        final problems = <String>[];
        final outletTxt = cell(r, 1);
        final o = outletByName[_norm(outletTxt)];
        final salary = double.tryParse(cell(r, 2).replaceAll(RegExp(r'[,₹\s]'), ''));
        final roleTxt = cell(r, 3);
        final role = staffRoles.where((x) => _norm(x) == _norm(roleTxt)).firstOrNull;
        final typeTxt = _norm(cell(r, 4));
        final code = _code(cell(r, 5).replaceAll(RegExp(r'\.0$'), ''));
        final phone = cell(r, 6).replaceAll(RegExp(r'\D'), '');
        final joinTxt = cell(r, 7);
        final joining = parseSheetDate(joinTxt);
        final openTxt = cell(r, 8).replaceAll(RegExp(r'[,₹\s]'), '');
        final opening = openTxt.isEmpty ? 0.0 : double.tryParse(openTxt);
        final payTxt = _norm(cell(r, 9));
        final shiftTxt = cell(r, 10);
        final shift = RegExp(r'^(\d{1,2})[:.](\d{2})\s*[-–to]+\s*(\d{1,2})[:.](\d{2})$').firstMatch(shiftTxt);
        final statusTxt = _norm(cell(r, 11));
        final status = statusTxt.isEmpty || statusTxt == 'working'
            ? 'Working'
            : statusTxt.startsWith('vac') || statusTxt.contains('leave')
                ? 'Vacation'
                : statusTxt.startsWith('trans')
                    ? 'Transferred'
                    : statusTxt.startsWith('left')
                        ? 'Left'
                        : null;
        final noteTxt = cell(r, 12);

        if (name.isEmpty) problems.add('name is empty');
        if (o == null) {
          problems.add(outletTxt.isEmpty ? 'outlet is empty' : 'outlet "$outletTxt" not found');
        }
        if (salary == null || salary <= 0) problems.add('salary missing');
        if (roleTxt.isNotEmpty && role == null) problems.add('job role "$roleTxt" not in the list');
        if (typeTxt.isNotEmpty && typeTxt != 'local' && typeTxt != 'outer') problems.add('type must be Local or Outer');
        if (code.isNotEmpty && !RegExp(r'^\d+$').hasMatch(code)) problems.add('machine code must be digits');
        if (code.isNotEmpty && !seenCodes.add(code)) problems.add('machine code $code is twice in the sheet');
        final ph10 = phone.length >= 10 ? phone.substring(phone.length - 10) : phone;
        if (phone.isNotEmpty && phone.length < 10) problems.add('mobile must have 10 digits');
        if (ph10.length == 10 && !seenPhones.add(ph10)) problems.add('mobile $ph10 is twice in the sheet');
        if (joinTxt.isNotEmpty && joining == null) problems.add('joining date "$joinTxt" not understood (use DD-MM-YYYY)');
        if (opening == null) problems.add('opening balance is not a number');
        if (payTxt.isNotEmpty && payTxt != 'monthly' && payTxt != 'daily') problems.add('pay type must be Monthly or Daily');
        if (shiftTxt.isNotEmpty && shift == null) problems.add('shift "$shiftTxt" not understood (use 09:00-18:00)');
        if (status == null) problems.add('status must be Working, Vacation, Transferred or Left');

        Map<String, dynamic>? match = code.isNotEmpty ? byCode[code] : null;
        match ??= o == null ? null : byNameOutlet['${_norm(name)}|${o['id']}'];
        if (ph10.length == 10 && phoneOwner.containsKey(ph10) && phoneOwner[ph10] != match?['id']) {
          problems.add('mobile $ph10 already belongs to another staff member');
        }

        final data = <String, dynamic>{
          'name': name,
          if (o != null) 'outlet_id': o['id'],
          if (salary != null) 'monthly_salary': salary,
          if (role != null) 'designation': role,
          if (typeTxt.isNotEmpty) 'category': typeTxt == 'local' ? 'Local' : 'Outer',
          if (code.isNotEmpty) 'empcode': cell(r, 5).replaceAll(RegExp(r'\.0$'), ''),
          if (ph10.length == 10) 'phone': ph10,
          if (joining != null) 'joining_date': DateFormat('yyyy-MM-dd').format(joining),
          if (opening != null && openTxt.isNotEmpty) 'opening_balance': opening,
          if (payTxt.isNotEmpty) 'pay_type': payTxt,
          if (shift != null) 'shift_start': '${shift.group(1)!.padLeft(2, '0')}:${shift.group(2)}',
          if (shift != null) 'shift_end': '${shift.group(3)!.padLeft(2, '0')}:${shift.group(4)}',
          if (noteTxt.isNotEmpty) 'note': noteTxt,
          if (status != null && cell(r, 11).isNotEmpty) ...{
            'active': status == 'Working',
            'away_reason': status == 'Working' ? null : status,
            if (status != 'Working') 'away_since': DateFormat('yyyy-MM-dd').format(DateTime.now()),
          },
        };
        if (match == null) {
          data.putIfAbsent('active', () => true);
          data['opening_month'] = monthStart;
          data.putIfAbsent('category', () => 'Outer');
          data.putIfAbsent('opening_balance', () => 0);
        }
        lines.add(_Line(i + 1, data, problems, match?['id'] as String?, name, outletTxt));
      }
      setState(() {
        _lines = lines;
        if (lines.isEmpty) _message = 'No staff rows found in this file.';
      });
    } catch (e) {
      setState(() => _message = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------- 3. save ----------
  Future<void> _save() async {
    final good = _lines.where((l) => l.ok).toList();
    if (good.isEmpty) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    var added = 0, updated = 0;
    final failed = <String>[];
    for (final l in good) {
      try {
        if (l.updateId != null) {
          await supabase.from('staff').update(l.data).eq('id', l.updateId!);
          updated++;
        } else {
          await supabase.from('staff').insert(l.data);
          added++;
        }
      } on PostgrestException catch (e) {
        failed.add('Row ${l.rowNo} ${l.name}: ${e.message}');
      } catch (e) {
        failed.add('Row ${l.rowNo} ${l.name}: $e');
      }
    }
    setState(() {
      _busy = false;
      _saved = true;
      _message = 'Done: $added added, $updated updated'
          '${failed.isEmpty ? '.' : '. Not saved:\n${failed.join('\n')}'}';
    });
  }

  @override
  Widget build(BuildContext context) {
    final ok = _lines.where((l) => l.ok).toList();
    final bad = _lines.where((l) => !l.ok).toList();
    final adds = ok.where((l) => l.updateId == null).length;
    final ups = ok.length - adds;
    return Scaffold(
      appBar: AppBar(title: const Text('Add staff from Excel')),
      body: Column(children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            children: [
              _step(1, 'Download the sample sheet',
                  'It has the right columns, an example row and a Help page with your outlet names and job roles.',
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _downloadSample,
                    icon: const Icon(Icons.download),
                    label: const Text('Download sample'),
                  )),
              _step(2, 'Fill it in Excel', 'One row per staff member. Delete the grey example row. Save the file.', null),
              _step(3, 'Upload the filled sheet', 'You can check everything before anything is saved.',
                  FilledButton.icon(
                    onPressed: _busy ? null : _upload,
                    icon: const Icon(Icons.upload_file),
                    label: const Text('Upload filled sheet'),
                  )),
              if (_busy) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
              if (_message != null)
                Card(
                  color: _saved ? Colors.green.shade50 : Colors.amber.shade50,
                  child: Padding(padding: const EdgeInsets.all(12), child: Text(_message!)),
                ),
              if (_lines.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('$_fileName', style: TextStyle(color: Colors.grey.shade700)),
                Wrap(spacing: 6, children: [
                  Chip(label: Text('New: $adds'), avatar: const Icon(Icons.person_add_alt, size: 18)),
                  Chip(label: Text('Update: $ups'), avatar: const Icon(Icons.edit_outlined, size: 18)),
                  if (bad.isNotEmpty)
                    Chip(
                      label: Text('Need fixing: ${bad.length}'),
                      avatar: Icon(Icons.error_outline, size: 18, color: Colors.red.shade700),
                    ),
                ]),
                if (bad.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text('These rows will be skipped. Fix them in Excel and upload again:',
                      style: TextStyle(color: Colors.red.shade800, fontWeight: FontWeight.w600)),
                  for (final l in bad)
                    ListTile(
                      dense: true,
                      leading: Icon(Icons.error_outline, color: Colors.red.shade700),
                      title: Text('Row ${l.rowNo}: ${l.name.isEmpty ? '(no name)' : l.name}'),
                      subtitle: Text(l.problems.join(' · ')),
                    ),
                  const Divider(),
                ],
                for (final l in ok)
                  ListTile(
                    dense: true,
                    leading: Icon(l.updateId == null ? Icons.person_add_alt : Icons.edit_outlined,
                        color: l.updateId == null ? Colors.green.shade700 : Colors.blue.shade700),
                    title: Text(l.name),
                    subtitle: Text([
                      l.outlet,
                      '$cur${NumberFormat('#,##,###').format(l.data['monthly_salary'])}${l.data['pay_type'] == 'daily' ? '/day' : ''}',
                      if (l.data['designation'] != null) '${l.data['designation']}',
                      if (l.data['empcode'] != null) 'code ${l.data['empcode']}',
                      l.updateId == null ? 'new' : 'update',
                    ].join('  ·  ')),
                  ),
              ],
            ],
          ),
        ),
        if (_lines.isNotEmpty && !_saved)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
            child: FilledButton.icon(
              onPressed: _busy || ok.isEmpty ? null : _save,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              icon: const Icon(Icons.check),
              label: Text('Save ${ok.length} staff ($adds new, $ups update)'),
            ),
          ),
      ]),
    );
  }

  Widget _step(int n, String title, String sub, Widget? button) => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            CircleAvatar(radius: 14, child: Text('$n')),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
                Text(sub, style: TextStyle(color: Colors.grey.shade700, fontSize: 13)),
                if (button != null) Padding(padding: const EdgeInsets.only(top: 8), child: button),
              ]),
            ),
          ]),
        ),
      );
}
