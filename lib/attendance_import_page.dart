import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'access.dart';
import 'config.dart';
import 'etimeoffice.dart';

final _dbDate = DateFormat('yyyy-MM-dd');

String _fmt(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();
String _norm(dynamic v) =>
    (v ?? '').toString().trim().replaceFirst(RegExp(r'^0+'), '');

// =========================================================
// Name matching (for people the PDF has but whose Empcode is new)
// =========================================================
String _normName(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^a-z\s]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

int _lev(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0);
    cur[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      cur[j] = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost].reduce((x, y) => x < y ? x : y);
    }
    prev = cur;
  }
  return prev[b.length];
}

double _sim(String a, String b) {
  final m = a.length > b.length ? a.length : b.length;
  return m == 0 ? 1 : 1 - _lev(a, b) / m;
}

/// 0..1: how many name words match (allowing small spelling differences).
double nameScore(String pdfName, String staffName) {
  final a = _normName(pdfName).split(' ').where((w) => w.length > 1).toList();
  final b = _normName(staffName).split(' ').where((w) => w.length > 1).toList();
  if (a.isEmpty || b.isEmpty) return 0;
  var hits = 0;
  for (final w in a) {
    if (b.any((x) => _sim(w, x) >= 0.7)) hits++;
  }
  // First name must be close, otherwise it's not the same person.
  if (_sim(a.first, b.first) < 0.7) return 0;
  return hits / (a.length > b.length ? a.length : b.length);
}

// =========================================================
// PDF reading
// =========================================================
class ParsedStaff {
  final String empcode;
  final String name;
  final int present; // "Total Pr." printed by the machine
  final int absent;
  final int wo;
  final int hl;
  final int leave;
  final List<int> singlePunchDays; // worked days with a missing IN or OUT punch
  final List<int> fullDays; // days with 2 or more punches (IN and OUT)
  final List<int> absentDays; // absent days
  final int? firstDay; // first day of the month with a punch

  ParsedStaff({
    required this.empcode,
    required this.name,
    required this.present,
    required this.absent,
    required this.wo,
    required this.hl,
    required this.leave,
    required this.singlePunchDays,
    this.fullDays = const [],
    this.absentDays = const [],
    this.firstDay,
  });
}

class ParsedAttendance {
  final DateTime month; // first day of the month
  final List<ParsedStaff> people;
  ParsedAttendance(this.month, this.people);
}

final _monthRe = RegExp(r'Report\s*Month\s*:?-?\s*([A-Za-z]+)\s*-\s*(\d{4})');
final _empRe = RegExp(
  r'Empcode\s*([0-9A-Za-z]+?)\s*Name\s*(.*?)\s*Date\s*Shift',
  dotAll: true,
);
final _prRe = RegExp(r'Total\s*Pr\.?\s*(\d+)');
final _woRe = RegExp(r'Total\s*WO\s*(\d+)');
final _abRe = RegExp(r'Tot\.?\s*Ab\s*(\d+)');
final _hlRe = RegExp(r'Total\s*HL\s*(\d+)');
final _lvRe = RegExp(r'Total\s*Leave\s*(\d+)');
final _rowRe = RegExp(
  r'(\d{2})/(\d{2})/(\d{4})\s*([A-Z])\s*((?:(?:\d{1,2}:\d{2}|--:--)(?:\s+|$))+)',
);

const _monthNames = {
  'january': 1, 'february': 2, 'march': 3, 'april': 4, 'may': 5, 'june': 6,
  'july': 7, 'august': 8, 'september': 9, 'october': 10, 'november': 11,
  'december': 12,
};

DateTime? _parseMonth(String text) {
  final m = _monthRe.firstMatch(text);
  if (m == null) return null;
  final mo = _monthNames[m.group(1)!.toLowerCase()];
  if (mo == null) return null;
  return DateTime(int.parse(m.group(2)!), mo);
}

ParsedStaff? _parsePage(String text) {
  final m = _empRe.firstMatch(text);
  if (m == null) return null;
  final code = m.group(1)!.trim();
  final name = m.group(2)!.replaceAll(RegExp(r'\s+'), ' ').trim();

  int? g(RegExp re) {
    final x = re.firstMatch(text);
    return x == null ? null : int.parse(x.group(1)!);
  }

  final single = <int>[];
  final full = <int>[];
  final absent = <int>[];
  var worked = 0;
  int? first;
  for (final r in _rowRe.allMatches(text)) {
    final day = int.parse(r.group(1)!);
    final shift = r.group(4)!;
    final tokens = r.group(5)!;
    if (shift != 'X') {
      worked++;
      if (first == null || day < first) first = day;
      if (tokens.contains('--:--')) {
        single.add(day);
      } else {
        full.add(day);
      }
    } else {
      absent.add(day);
    }
  }

  final present = g(_prRe) ?? worked;
  return ParsedStaff(
    empcode: code,
    name: name,
    present: present,
    absent: g(_abRe) ?? 0,
    wo: g(_woRe) ?? 0,
    hl: g(_hlRe) ?? 0,
    leave: g(_lvRe) ?? 0,
    singlePunchDays: single,
    fullDays: full,
    absentDays: absent,
    firstDay: first,
  );
}

ParsedAttendance parseAttendancePdf(List<int> bytes) {
  final doc = sf.PdfDocument(inputBytes: bytes);
  try {
    final extractor = sf.PdfTextExtractor(doc);
    final people = <ParsedStaff>[];
    DateTime? month;
    String firstPageText = '';
    for (var i = 0; i < doc.pages.count; i++) {
      final text = extractor.extractText(startPageIndex: i, endPageIndex: i);
      if (i == 0) firstPageText = text;
      final p = _parsePage(text);
      if (p == null) continue;
      month ??= _parseMonth(text);
      people.add(p);
    }
    if (people.isEmpty || month == null) {
      final sample = firstPageText.length > 500
          ? firstPageText.substring(0, 500)
          : firstPageText;
      throw FormatException(
        'Could not read this PDF layout. Text found on page 1:\n$sample',
      );
    }
    return ParsedAttendance(month, people);
  } finally {
    doc.dispose();
  }
}

// =========================================================
// Review screen
// =========================================================
class _ImportRow {
  final ParsedStaff p;
  final Map<String, dynamic>? matched;
  final TextEditingController days;
  final TextEditingController name;
  final TextEditingController salary = TextEditingController();
  final TextEditingController reason = TextEditingController();
  bool include = false; // new people are added only when you tick it
  String? linkTo; // new Empcode belongs to someone already in staff (no Empcode yet)
  Map<String, dynamic>? suggest; // similar name found: ask "same person?"
  bool askOpen = false; // question not answered yet
  bool nameMatched = false; // same name found: linked automatically
  bool needsCheck = false; // shown under "Please check" (decided when the PDF is read)
  String? outletId; // new staff only
  bool isLocal = false; // new staff only

  _ImportRow(this.p, this.matched, double defaultDays)
      : days = TextEditingController(text: _fmt(defaultDays)),
        name = TextEditingController(text: p.name);

  double? get daysValue => double.tryParse(days.text.trim());

  void dispose() {
    days.dispose();
    name.dispose();
    salary.dispose();
    reason.dispose();
  }
}

class AttendanceImportPage extends StatefulWidget {
  /// The salary month being made. A PDF for a different month is refused.
  final DateTime? expectedMonth;
  /// Start fetching from the biometric site straight away (no first screen).
  final bool autoFetch;
  const AttendanceImportPage({super.key, this.expectedMonth, this.autoFetch = false});

  @override
  State<AttendanceImportPage> createState() => _AttendanceImportPageState();
}

class _AttendanceImportPageState extends State<AttendanceImportPage> {
  bool _busy = false;
  bool _saving = false;
  String? _error;
  DateTime? _month;
  List<_ImportRow> _rows = [];
  bool _countSingle = true;
  int _existingCount = 0;
  List<Map<String, dynamic>> _outlets = [];
  List<Map<String, dynamic>> _noCode = []; // staff without an Empcode, for linking

  String _mode = 'biometric'; // how this business marks attendance: biometric / phone / both

  @override
  void initState() {
    super.initState();
    () async {
      try {
        final st = await Access.settings('attendance_mode');
        _mode = '${st?['attendance_mode'] ?? 'biometric'}';
      } catch (_) {}
      if (mounted) setState(() {});
      if (widget.autoFetch && mounted) {
        if (_mode == 'phone') {
          _fetchApp();
        } else {
          _fetchOnline();
        }
      }
    }();
  }

  // ---- Phone punches (location + selfie) of the month ----
  Future<List<ParsedStaff>> _appPeople(DateTime month, {bool onlyWithoutCode = false}) async {
    final r = await supabase.rpc('app_month_attendance', params: {'p_month': _dbDate.format(month)});
    final out = <ParsedStaff>[];
    for (final x in (r as List)) {
      if (onlyWithoutCode && _norm(x['empcode']).isNotEmpty) continue;
      List<int> l(dynamic v) => [for (final d in (v as List? ?? [])) (d as num).toInt()]..sort();
      final full = l(x['full']), single = l(x['single']), absent = l(x['absent']);
      final all = [...full, ...single]..sort();
      out.add(ParsedStaff(
        empcode: 'id:${x['staff_id']}',
        name: '${x['name']}',
        present: all.length,
        absent: absent.length,
        wo: (x['wo'] as num?)?.toInt() ?? 0,
        hl: 0,
        leave: 0,
        singlePunchDays: single,
        fullDays: full,
        absentDays: absent,
        firstDay: all.isEmpty ? null : all.first,
      ));
    }
    return out;
  }

  Future<void> _fetchApp() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final now = DateTime.now();
      final month = widget.expectedMonth ?? DateTime(now.year, now.month - 1, 1);
      final people = await _appPeople(month);
      if (people.isEmpty) {
        throw FormatException('No phone punches found for ${DateFormat('MMMM yyyy').format(month)}.');
      }
      await _useParsed(ParsedAttendance(DateTime(month.year, month.month, 1), people));
    } catch (e) {
      setState(() {
        _error = e is FormatException ? e.message : 'Could not get phone punches: $e';
        _busy = false;
      });
    }
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.dispose();
    }
    super.dispose();
  }

  double _defaultDays(_ImportRow r, bool countSingle) {
    final d = r.p.present - (countSingle ? 0 : r.p.singlePunchDays.length);
    return d.clamp(0, 31).toDouble();
  }

  bool _isChanged(_ImportRow r) {
    final v = r.daysValue;
    if (v == null) return false;
    return (v - _defaultDays(r, _countSingle)).abs() > 0.001;
  }

  void _setCountSingle(bool value) {
    final old = _countSingle;
    setState(() {
      for (final r in _rows) {
        final unchanged = r.daysValue != null &&
            (r.daysValue! - _defaultDays(r, old)).abs() < 0.001;
        if (unchanged) r.days.text = _fmt(_defaultDays(r, value));
      }
      _countSingle = value;
    });
  }

  Future<void> _pickAndRead() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf'],
      );
      if (files.isEmpty) {
        setState(() => _busy = false);
        return;
      }
      final bytes = await files.first.readAsBytes();
      await _useParsed(parseAttendancePdf(bytes));
    } catch (e) {
      setState(() {
        _error = e is FormatException ? e.message : 'Could not read the file: $e';
        _busy = false;
      });
    }
  }

  // ---- Fetch straight from the biometric website (eTimeOffice) ----
  Future<Map<String, String>?> _etimeLogin({bool edit = false}) async {
    Map<String, dynamic>? st;
    try {
      st = await Access.settings('etime_corp, etime_user, etime_pass');
    } catch (_) {
      throw const FormatException('Run schema_v12.sql in Supabase first.');
    }
    final corp = TextEditingController(text: '${st?['etime_corp'] ?? ''}');
    final user = TextEditingController(text: '${st?['etime_user'] ?? ''}');
    final pass = TextEditingController(text: '${st?['etime_pass'] ?? ''}');
    if (!edit && corp.text.isNotEmpty && user.text.isNotEmpty && pass.text.isNotEmpty) {
      return {'corp': corp.text, 'user': user.text, 'pass': pass.text};
    }
    if (!mounted) return null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('eTimeOffice login'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('The same details you use on etimeoffice.com. Saved for next time '
                '(only owners can see them).'),
            const SizedBox(height: 12),
            TextField(
                controller: corp,
                decoration: const InputDecoration(
                    labelText: 'Corporate ID', border: OutlineInputBorder())),
            const SizedBox(height: 10),
            TextField(
                controller: user,
                decoration: const InputDecoration(
                    labelText: 'Username', border: OutlineInputBorder())),
            const SizedBox(height: 10),
            TextField(
                controller: pass,
                obscureText: true,
                decoration: const InputDecoration(
                    labelText: 'Password', border: OutlineInputBorder())),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return null;
    final m = {'corp': corp.text.trim(), 'user': user.text.trim(), 'pass': pass.text};
    await Access.saveSettings({
      'etime_corp': m['corp'],
      'etime_user': m['user'],
      'etime_pass': m['pass'],
    });
    return m;
  }

  Future<void> _fetchOnline({bool editLogin = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final login = await _etimeLogin(edit: editLogin);
      if (login == null) {
        setState(() => _busy = false);
        return;
      }
      final now = DateTime.now();
      final month = widget.expectedMonth ?? DateTime(now.year, now.month - 1, 1);
      final parsed = await fetchETimeOffice(
        corporateId: login['corp']!,
        username: login['user']!,
        password: login['pass']!,
        month: month,
      );
      // Both: machine for staff with a machine code + phone punches for staff without one
      if (_mode == 'both') {
        try {
          parsed.people.addAll(await _appPeople(month, onlyWithoutCode: true));
        } catch (_) {}
      }
      await _useParsed(parsed);
    } catch (e) {
      setState(() {
        _error = e is FormatException ? e.message : 'Could not fetch attendance: $e';
        _busy = false;
      });
    }
  }

  Future<void> _useParsed(ParsedAttendance parsed) async {
    try {
      final want = widget.expectedMonth;
      if (want != null &&
          (parsed.month.year != want.year || parsed.month.month != want.month)) {
        final f = DateFormat('MMMM yyyy');
        setState(() {
          _error = 'This PDF is for ${f.format(parsed.month)}, but you are making salary '
              'for ${f.format(want)}.\nPlease choose the ${f.format(want)} attendance PDF.';
          _busy = false;
        });
        return;
      }

      final staffRows =
          await supabase.from('staff').select('id, name, empcode, outlets(name)').order('name');
      _noCode = [
        for (final s in staffRows)
          if (_norm(s['empcode']).isEmpty) Map<String, dynamic>.from(s),
      ];
      _outlets = List<Map<String, dynamic>>.from(
        await supabase.from('outlets').select().order('sort_order'),
      );
      final byCode = <String, Map<String, dynamic>>{};
      for (final s in staffRows) {
        final c = _norm(s['empcode']);
        if (c.isNotEmpty) byCode[c] = s;
        byCode['id:${s['id']}'] = s; // phone punches come with the staff id
      }
      // Outlet manager: people of other outlets in the same PDF are skipped.
      var otherCodes = <String>{};
      if (!Access.isOwner) {
        try {
          final r = await supabase.rpc('all_empcodes');
          otherCodes = {for (final c in (r as List)) _norm(c)};
        } catch (_) {}
      }
      var skipped = 0;

      final monthStr = _dbDate.format(parsed.month);
      final existing =
          await supabase.from('attendance_months').select('id').eq('month', monthStr);

      for (final r in _rows) {
        r.dispose();
      }
      final rows = <_ImportRow>[];
      final taken = <String>{};
      for (final p in parsed.people) {
        final matched = byCode[_norm(p.empcode)];
        if (matched == null && otherCodes.contains(_norm(p.empcode))) {
          skipped++;
          continue;
        }
        final row = _ImportRow(p, matched, p.present.toDouble());
        if (matched == null) {
          // Not known by Empcode: look for the same name among staff without one.
          Map<String, dynamic>? best;
          var bestScore = 0.0;
          for (final s in _noCode) {
            final id = s['id'].toString();
            if (taken.contains(id)) continue;
            if (_normName('${s['name']}') == _normName(p.name)) {
              best = s;
              bestScore = 2; // exact
              break;
            }
            final sc = nameScore(p.name, '${s['name']}');
            if (sc > bestScore) {
              best = s;
              bestScore = sc;
            }
          }
          // Always ask - never link or add someone on its own.
          if (best != null && bestScore >= 2) {
            row.suggest = best;
            row.askOpen = true;
            taken.add(best['id'].toString());
          } else if (best != null && bestScore >= 0.5) {
            row.suggest = best;
            row.askOpen = true;
          }
        }
        row.needsCheck = row.matched == null ||
            p.singlePunchDays.isNotEmpty ||
            p.wo > 0 ||
            p.hl > 0 ||
            p.leave > 0;
        rows.add(row);
      }
      setState(() {
        _month = parsed.month;
        _rows = rows;
        _countSingle = true;
        _existingCount = existing.length;
        _busy = false;
      });
      if (skipped > 0 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('$skipped people from the machine belong to other outlets, so they are skipped.'),
        ));
      }
    } catch (e) {
      setState(() {
        _error = e is FormatException ? e.message : 'Could not read the attendance: $e';
        _busy = false;
      });
    }
  }

  Future<void> _save() async {
    final toSave =
        _rows.where((r) => r.matched != null || r.linkTo != null || r.include).toList();
    final linked = toSave.where((r) => r.matched == null && r.linkTo != null).toList();
    if (linked.map((r) => r.linkTo).toSet().length != linked.length) {
      setState(() => _error = 'The same staff member is picked twice under "Same person as".');
      return;
    }

    // ---- Validate ----
    for (final r in toSave) {
      final d = r.daysValue;
      if (d == null || d < 0 || d > 31) {
        setState(() => _error = 'Check the days for ${r.p.name}: enter a number from 0 to 31.');
        return;
      }
      if (r.matched == null && r.askOpen) {
        final s = r.suggest!;
        setState(() => _error =
            'Please answer: is ${r.p.name} the same person as ${s['name']}?');
        return;
      }
      if (r.matched == null && r.linkTo == null) {
        if (r.name.text.trim().isEmpty) {
          setState(() => _error = 'Please enter a name for Empcode ${r.p.empcode}.');
          return;
        }
        if (r.outletId == null) {
          setState(() => _error = 'Please choose the outlet for ${r.name.text.trim()}.');
          return;
        }
        final s = r.salary.text.trim().replaceAll(',', '');
        if (s.isNotEmpty && double.tryParse(s) == null) {
          setState(() => _error = 'Check the salary for ${r.p.name}.');
          return;
        }
      }
    }
    setState(() => _error = null);

    // ---- Confirmation ----
    final changed = toSave.where(_isChanged).toList();
    final newOnes = toSave.where((r) => r.matched == null && r.linkTo == null).toList();
    final label = DateFormat('MMMM yyyy').format(_month!);

    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Save attendance for $label?'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${toSave.length} staff will be saved.'),
                if (_rows.length > toSave.length)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('${_rows.length - toSave.length} from the machine not saved '
                        '(not matched to staff and "Add this person" not ticked).'),
                  ),
                if (newOnes.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('${newOnes.length} new staff will be added.'),
                  ),
                if (linked.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('${linked.length} matched to staff already in the list.'),
                  ),
                if (_existingCount > 0)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Attendance already saved for this month will be replaced.'),
                  ),
                if (changed.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    'You changed the worked days for ${changed.length} '
                    '${changed.length == 1 ? 'person' : 'people'}:',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  for (final r in changed)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '• ${r.matched != null ? r.matched!['name'] : r.name.text.trim()}: '
                        '${_fmt(_defaultDays(r, _countSingle))} → ${_fmt(r.daysValue!)}'
                        '${r.reason.text.trim().isEmpty ? '  (no reason)' : '  (${r.reason.text.trim()})'}',
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Go back')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Confirm and save')),
        ],
      ),
    );
    if (ok != true) return;

    // ---- Save ----
    setState(() => _saving = true);
    try {
      final idByCode = <String, String>{};
      // Linked: give the existing person their machine Empcode (once).
      for (final r in linked) {
        await supabase
            .from('staff')
            .update({'empcode': r.p.empcode})
            .eq('id', r.linkTo!);
      }
      if (newOnes.isNotEmpty) {
        final inserted = await supabase
            .from('staff')
            .insert([
              for (final r in newOnes)
                <String, dynamic>{
                  'name': r.name.text.trim(),
                  'empcode': r.p.empcode,
                  'outlet_id': r.outletId,
                  'category': r.isLocal ? 'Local' : 'Outer',
                  'opening_month': _dbDate.format(_month!),
                  // First punch day of a new person = joining date
                  if (r.p.firstDay != null)
                    'joining_date': _dbDate.format(
                        DateTime(_month!.year, _month!.month, r.p.firstDay!)),
                  'monthly_salary':
                      double.tryParse(r.salary.text.trim().replaceAll(',', '')) ?? 0,
                  'active': true,
                },
            ])
            .select('id, empcode');
        for (final s in inserted) {
          idByCode[_norm(s['empcode'])] = s['id'].toString();
        }
      }

      final monthStr = _dbDate.format(_month!);
      final records = <Map<String, dynamic>>[];
      for (final r in toSave) {
        final id = r.matched != null
            ? r.matched!['id'].toString()
            : r.linkTo ?? idByCode[_norm(r.p.empcode)];
        if (id == null) throw 'Could not find the new staff record for ${r.p.name}.';
        final d = r.daysValue!;
        String? reason;
        if (_isChanged(r)) {
          final t = r.reason.text.trim();
          reason = t.isEmpty ? 'Changed manually' : t;
        } else if ((d - r.p.present).abs() > 0.001) {
          reason = 'Single-punch days not counted';
        }
        records.add({
          'staff_id': id,
          'month': monthStr,
          'days_present': d,
          'days_absent': r.p.absent,
          'pdf_days': r.p.present,
          'override_reason': reason,
          'source': 'pdf',
          'single_days': r.p.singlePunchDays,
          'full_days': r.p.fullDays,
          'absent_days': r.p.absentDays,
        });
      }
      await supabase
          .from('attendance_months')
          .upsert(records, onConflict: 'staff_id,month');

      // Anyone marked "left" who has days again has rejoined: show them again.
      final back = [
        for (final r in toSave)
          if (r.matched != null && (r.daysValue ?? 0) > 0) r.matched!['id'].toString(),
      ];
      if (back.isNotEmpty) {
        await supabase
            .from('staff')
            .update({'active': true, 'away_reason': null}).inFilter('id', back);
      }

      if (mounted) {
        Navigator.pop(
          context,
          'Attendance saved for $label (${records.length} staff'
          '${newOnes.isEmpty ? '' : ', ${newOnes.length} new'})',
        );
      }
    } on PostgrestException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.code == '23505'
              ? 'An Empcode already exists in staff. Refresh and try again.'
              : 'Save failed: ${e.message}';
          _saving = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Save failed: $e';
          _saving = false;
        });
      }
    }
  }

  // -------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Attendance import')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: _rows.isEmpty ? _pickView() : _reviewView(),
        ),
      ),
    );
  }

  Widget _pickView() {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.fingerprint, size: 64),
          const SizedBox(height: 12),
          const Text(
            'Get this month\'s attendance from the biometric machine.\n'
            'You can review and correct everything before it is saved.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          if (_mode != 'biometric') ...[
            FilledButton.icon(
              onPressed: _busy ? null : _fetchApp,
              icon: const Icon(Icons.phone_android),
              label: Text(_busy ? 'Getting attendance...' : 'Use phone punches (location + selfie)'),
            ),
            const SizedBox(height: 12),
          ],
          if (_mode != 'phone') FilledButton.icon(
            onPressed: _busy ? null : () => _fetchOnline(),
            icon: const Icon(Icons.cloud_download_outlined),
            label: Text(_busy ? 'Getting attendance...' : 'Fetch from biometric (eTimeOffice)'),
          ),
          TextButton(
            onPressed: _busy ? null : () => _fetchOnline(editLogin: true),
            child: const Text('Change eTimeOffice login'),
          ),
          const SizedBox(height: 8),
          const Text('or', style: TextStyle(color: Colors.grey)),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _busy ? null : _pickAndRead,
            icon: _busy
                ? const SizedBox(
                    height: 16,
                    width: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.folder_open),
            label: Text(_busy ? 'Reading PDF...' : 'Choose PDF'),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: SelectableText(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String t, Color c) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
        child: Text(t, style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: c)),
      );

  /// One line for someone with nothing to check: name and days.
  Widget _compactRow(_ImportRow r) {
    final saved = (r.matched?['name'] ?? r.p.name).toString();
    final differs = saved.trim().toLowerCase() != r.p.name.trim().toLowerCase();
    final changed = _isChanged(r);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(saved, style: const TextStyle(fontSize: 15)),
                    Text(
                      '${r.p.empcode.startsWith('id:') ? 'Phone punch' : 'Emp ${r.p.empcode}'}${differs ? '  ·  machine: ${r.p.name}' : ''}',
                      style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: 76,
                child: TextField(
                  controller: r.days,
                  textAlign: TextAlign.center,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    isDense: true,
                    suffixText: 'd',
                    border: const OutlineInputBorder(),
                    enabledBorder: OutlineInputBorder(
                      borderSide: BorderSide(
                        color: changed ? Colors.deepOrange : Colors.grey.shade400,
                        width: changed ? 2 : 1,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          _punchChips(r.p),
          if (changed)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: TextField(
                controller: r.reason,
                decoration: InputDecoration(
                  isDense: true,
                  labelText:
                      'Why ${_fmt(_defaultDays(r, _countSingle))} → ${r.days.text.trim()}? (e.g. forgot to punch)',
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _reviewView() {
    final check = _rows.where((r) => r.needsCheck).toList();
    final good = _rows.where((r) => !r.needsCheck).toList()
      ..sort((a, b) => '${a.matched?['name'] ?? a.p.name}'
          .toLowerCase()
          .compareTo('${b.matched?['name'] ?? b.p.name}'.toLowerCase()));
    final checkCount = check.length;
    // The heading scrolls together with the list, so on phones the whole
    // screen is used for the staff list (only the Save bar stays fixed).
    final heading = Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                DateFormat('MMMM yyyy').format(_month!),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text(
                '${_rows.length} staff from the machine'
                '${checkCount > 0 ? '  ·  $checkCount to check' : '  ·  all good'}',
              ),
              if (_existingCount > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Already loaded once this month. Saving replaces it.',
                    style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                  ),
                ),
            ],
          ),
        );
    return Column(
      children: [
        Expanded(
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            children: [
              heading,
              const SizedBox(height: 6),
              if (check.isNotEmpty) ...[
                _sectionTitle('Please check ($checkCount)', Colors.deepOrange),
                for (final r in check) _rowCard(r),
                const SizedBox(height: 12),
              ],
              if (good.isNotEmpty) ...[
                _sectionTitle('All good (${good.length})', Colors.green.shade700),
                Card(
                  child: Column(
                    children: [
                      for (var i = 0; i < good.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        _compactRow(good[i]),
                      ],
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Card(
                child: ExpansionTile(
                  title: const Text('Options'),
                  children: [
                    SwitchListTile(
                      dense: true,
                      title: const Text('Count days with only one punch as present'),
                      subtitle: const Text('On = same as the machine\'s "Total Pr."'),
                      value: _countSingle,
                      onChanged: _setCountSingle,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
          child: Row(
            children: [
              OutlinedButton(
                onPressed: _saving
                    ? null
                    : () => setState(() {
                          for (final r in _rows) {
                            r.dispose();
                          }
                          _rows = [];
                          _error = null;
                        }),
                child: const Text('Start again'),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: _saving ? null : _save,
                  child: _saving
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Save attendance'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ---- Punch details: tap a box to see the dates ----
  Widget _punchChips(ParsedStaff p) {
    Widget chip(String label, List<int> days, Color c, IconData icon) => ActionChip(
          avatar: Icon(icon, size: 16, color: c),
          label: Text('$label: ${days.length}'),
          labelStyle: TextStyle(color: c, fontWeight: FontWeight.w600, fontSize: 12.5),
          side: BorderSide(color: c.withValues(alpha: 0.5)),
          backgroundColor: c.withValues(alpha: 0.06),
          visualDensity: VisualDensity.compact,
          onPressed: () => _showDates(p.name, label, days, c),
        );
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(spacing: 6, runSpacing: 4, children: [
        chip('2+ punches', p.fullDays, Colors.green.shade700, Icons.check_circle_outline),
        chip('1 punch', p.singlePunchDays, Colors.orange.shade800, Icons.timelapse),
        chip('Absent', p.absentDays, Colors.red.shade700, Icons.event_busy),
      ]),
    );
  }

  void _showDates(String name, String label, List<int> days, Color c) {
    final m = _month ?? DateTime.now();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$name · $label'),
        content: SizedBox(
          width: 360,
          child: days.isEmpty
              ? const Text('No days.')
              : Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final d in [...days]..sort())
                    Chip(
                      label: Text(DateFormat('EEE d MMM').format(DateTime(m.year, m.month, d))),
                      side: BorderSide(color: c.withValues(alpha: 0.5)),
                      backgroundColor: c.withValues(alpha: 0.06),
                    ),
                ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  Widget _rowCard(_ImportRow r) {
    final isNew = r.matched == null;
    final changed = _isChanged(r);
    final enabled = !isNew || r.include || r.linkTo != null;
    final p = r.p;
    final scheme = Theme.of(context).colorScheme;

    final notes = <String>[
      if (p.singlePunchDays.isNotEmpty)
        'Only one punch on day ${p.singlePunchDays.join(', ')}'
            '${_countSingle ? ' (counted as present)' : ' (not counted)'}: change days if needed',
      if (p.wo > 0 || p.hl > 0 || p.leave > 0)
        'Machine also shows WO ${p.wo}, HL ${p.hl}, Leave ${p.leave} - please check days',
    ];

    return Card(
      color: isNew ? scheme.tertiaryContainer.withValues(alpha: 0.35) : null,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Opacity(
          opacity: enabled ? 1 : 0.45,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          (r.matched?['name'] ?? p.name).toString(),
                          style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                        ),
                        Text(
                          '${p.empcode.startsWith('id:') ? 'Phone punch' : 'Emp ${p.empcode}'}'
                          '${!isNew && '${r.matched!['name']}'.trim().toLowerCase() != p.name.trim().toLowerCase() ? '  ·  machine: ${p.name}' : ''}',
                          style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                        ),
                      ],
                    ),
                  ),
                  if (isNew)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.purple.shade50,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text('Not in staff list',
                          style: TextStyle(color: Colors.purple.shade800, fontSize: 12.5)),
                    ),
                ],
              ),
              if (isNew && r.askOpen) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade50,
                    border: Border.all(color: Colors.amber.shade700),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Is this the same person as ${r.suggest!['name']}'
                        '${r.suggest!['outlets'] is Map ? ' (${r.suggest!['outlets']['name']})' : ''}?',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      Text(_normName(r.p.name) == _normName('${r.suggest!['name']}')
                          ? 'Same name found in staff. Please confirm.'
                          : 'The spelling is a little different.'),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        children: [
                          FilledButton(
                            onPressed: () => setState(() {
                              r.linkTo = r.suggest!['id'].toString();
                              r.askOpen = false;
                            }),
                            child: const Text('Yes, same'),
                          ),
                          OutlinedButton(
                            onPressed: () => setState(() {
                              r.linkTo = null;
                              r.askOpen = false;
                            }),
                            child: const Text('No, different person'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
              if (isNew && r.nameMatched && r.linkTo != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '✓ Matched by name to staff already in the list',
                    style: TextStyle(color: Colors.green.shade800),
                  ),
                ),
              if (isNew && !r.askOpen && _noCode.isNotEmpty) ...[
                const SizedBox(height: 6),
                DropdownButtonFormField<String?>(
                  initialValue: r.linkTo,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Already in staff? Same person as…',
                    helperText: 'For staff whose days were typed by hand before',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                        value: null, child: Text('No, a new person')),
                    for (final s in _noCode)
                      DropdownMenuItem<String?>(
                        value: s['id'].toString(),
                        child: Text('${s['name']}'
                            '${s['outlets'] is Map ? '  ·  ${s['outlets']['name']}' : ''}'),
                      ),
                  ],
                  onChanged: (v) => setState(() => r.linkTo = v),
                ),
              ],
              if (isNew && r.linkTo == null && !r.askOpen) ...[
                Row(
                  children: [
                    Checkbox(
                      value: r.include,
                      onChanged: (v) => setState(() => r.include = v ?? true),
                    ),
                    const Text('Add this person to staff'),
                  ],
                ),
                if (r.include)
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: r.name,
                          textCapitalization: TextCapitalization.words,
                          decoration: const InputDecoration(
                            labelText: 'Name',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 140,
                        child: TextField(
                          controller: r.salary,
                          keyboardType:
                              const TextInputType.numberWithOptions(decimal: true),
                          decoration: InputDecoration(
                            labelText: 'Monthly salary',
                            prefixText: '$cur ',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                if (r.include) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: r.outletId,
                          isDense: true,
                          decoration: const InputDecoration(
                            labelText: 'Outlet',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                          items: [
                            for (final o in _outlets)
                              DropdownMenuItem(
                                value: o['id'] as String,
                                child: Text(o['name'].toString()),
                              ),
                          ],
                          onChanged: (v) => setState(() => r.outletId = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: true, label: Text('Local')),
                          ButtonSegment(value: false, label: Text('Outer')),
                        ],
                        selected: {r.isLocal},
                        onSelectionChanged: (v) => setState(() => r.isLocal = v.first),
                      ),
                    ],
                  ),
                ],
              ],
              if (enabled) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Text('Machine: ${_fmt(_defaultDays(r, _countSingle))} days'),
                    const Spacer(),
                    const Text('Days worked  '),
                    SizedBox(
                      width: 90,
                      child: TextField(
                        controller: r.days,
                        keyboardType:
                            const TextInputType.numberWithOptions(decimal: true),
                        textAlign: TextAlign.center,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          isDense: true,
                          border: const OutlineInputBorder(),
                          enabledBorder: OutlineInputBorder(
                            borderSide: BorderSide(
                              color: changed ? Colors.deepOrange : scheme.outline,
                              width: changed ? 2 : 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (changed) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: r.reason,
                    decoration: const InputDecoration(
                      labelText: 'Reason for change (recommended)',
                      helperText: 'Example: was present, forgot to punch',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
                _punchChips(p),
                for (final n in notes)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      n,
                      style: const TextStyle(color: Colors.deepOrange, fontSize: 12.5),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
