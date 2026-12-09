import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'access.dart';
import 'attendance_import_page.dart';
import 'config.dart';
import 'duplicates_page.dart';
import 'etimeoffice.dart';
import 'home_page.dart' show salaryMonthNow;
import 'payments_page.dart' show openAddPayment, openEditPayment;
import 'photo_store.dart';
import 'salary_book.dart';
import 'salary_page.dart' show SlipLine, SalaryPage, localPaidLeaves;
import 'slip_view.dart';
import 'staff_page.dart' show StaffAvatar;
import 'ui.dart';

// =========================================================
// Make salary: one staff member at a time, oldest first.
// For each person: days from the biometric machine (fetched now), then the
// money, then "Make & lock". Locked months need "Unlock month" to change.
// =========================================================

/// Set a staff id here to open that person on the Salary tab (from Staff / Home).
final salaryJump = ValueNotifier<String?>(null);

const _purposes = ['Salary', 'Phone', 'Medical', 'Staff commission', 'Other'];
String _purposeLabel(String p) => p == 'Salary' ? 'Advance' : p;

class SalaryTab extends StatefulWidget {
  const SalaryTab({super.key});

  @override
  State<SalaryTab> createState() => _SalaryTabState();
}

class _SalaryTabState extends State<SalaryTab> {
  /// Months unlocked for editing (until the app is closed).
  static final Set<String> _unlocked = {};

  late DateTime _month = salaryMonthNow();
  SalaryBook? _book;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String? _curId;
  bool _review = false;
  bool _editDays = false;
  final _search = TextEditingController();
  final Map<String, String> _fetch = {}; // staff id -> busy / done / none / nologin / error:...
  final Set<String> _editOpen = {}; // made salaries opened again for editing
  Map<String, dynamic>? _settings;

  String get _mKey => dbDate.format(_month);
  bool get _pastMonth => _month.isBefore(salaryMonthNow());
  bool get _monthLocked => _pastMonth && !_unlocked.contains(_mKey);

  @override
  void initState() {
    super.initState();
    salaryJump.addListener(_onJump);
    _load();
    _checkDuplicates();
  }

  @override
  void dispose() {
    salaryJump.removeListener(_onJump);
    _search.dispose();
    for (final l in _book?.lines ?? <SlipLine>[]) {
      l.dispose();
    }
    super.dispose();
  }

  void _onJump() {
    final id = salaryJump.value;
    if (id == null) return;
    salaryJump.value = null;
    if (_month != salaryMonthNow()) {
      setState(() => _month = salaryMonthNow());
      _load(openId: id);
    } else {
      _open(id);
    }
  }

  Future<void> _load({String? openId}) async {
    setState(() {
      _loading = _book == null || _book!.month != _month;
      _error = null;
    });
    try {
      final keep = _book != null && _book!.month == _month
          ? {for (final l in _book!.lines) l.staff['id'].toString(): l}
          : null;
      final b = _book != null && _book!.month == _month ? _book! : SalaryBook(_month);
      if (b != _book) {
        for (final l in _book?.lines ?? <SlipLine>[]) {
          l.dispose();
        }
      }
      await b.load(keep: keep);
      _book = b;
    } catch (e) {
      _error = '$e';
    }
    if (!mounted) return;
    setState(() => _loading = false);
    final id = openId ?? salaryJump.value ?? _curId;
    salaryJump.value = null;
    if (id != null && _byId(id) != null) {
      _open(id);
    } else {
      final f = _firstPending();
      if (f != null) _open(f.staff['id'].toString());
    }
  }

  Future<void> _reload() => _load(openId: _curId);

  // ---------------------------------------------------------------- duplicates
  int _dupCount = 0;

  Future<void> _checkDuplicates() async {
    try {
      final d = await findDuplicateStaff();
      if (mounted) setState(() => _dupCount = d.length);
    } catch (_) {}
  }

  Future<void> _openDuplicates() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const DuplicateStaffPage()));
    _fetch.clear();
    _machineCache.clear();
    await _checkDuplicates();
    await _reload();
  }

  // ---------------------------------------------------------------- the list
  /// Everyone who could get a salary this month, oldest staff first.
  List<SlipLine> get _order {
    final list = (_book?.lines ?? <SlipLine>[])
        .where((l) => l.saved != null || l.active || (l.days ?? 0) > 0)
        .where((l) => Access.isOwner || Access.outletId == null || l.outletId == Access.outletId)
        .toList();
    DateTime since(SlipLine l) =>
        DateTime.tryParse('${l.staff['joining_date'] ?? ''}') ??
        DateTime.tryParse('${l.staff['created_at'] ?? ''}') ??
        DateTime(2100);
    list.sort((a, b) {
      final c = since(a).compareTo(since(b));
      return c != 0 ? c : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return list;
  }

  SlipLine? _byId(String id) {
    for (final l in _book?.lines ?? <SlipLine>[]) {
      if (l.staff['id'].toString() == id) return l;
    }
    return null;
  }

  bool _needsSalary(SlipLine l) => l.saved == null && (l.present || (l.active && (l.days ?? 0) != 0));
  bool _isMade(SlipLine l) => l.saved != null;

  SlipLine? _firstPending() {
    final o = _order;
    for (final l in o) {
      if (l.saved == null && l.active) return l;
    }
    for (final l in o) {
      if (_needsSalary(l)) return l;
    }
    return o.isEmpty ? null : o.first;
  }

  SlipLine? get _cur {
    final id = _curId;
    final l = id == null ? null : _byId(id);
    return l ?? _firstPending();
  }

  int get _madeCount => _order.where(_isMade).length;

  void _open(String id) {
    setState(() {
      _curId = id;
      _review = false;
      _editDays = false;
      _search.clear();
    });
    final l = _byId(id);
    if (l != null && l.saved == null && !_monthLocked && _fetch[id] == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _fetchFor(l));
    }
  }

  void _next({bool pendingOnly = true}) {
    final o = _order;
    if (o.isEmpty) return;
    final cur = _cur;
    final start = cur == null ? -1 : o.indexOf(cur);
    for (var k = 1; k <= o.length; k++) {
      final l = o[(start + k) % o.length];
      if (!pendingOnly || l.saved == null) {
        _open(l.staff['id'].toString());
        return;
      }
    }
    setState(() => _review = true); // everyone done
  }

  void _changeMonth(int delta) {
    final m = DateTime(_month.year, _month.month + delta);
    final now = DateTime.now();
    if (m.isAfter(DateTime(now.year, now.month))) return;
    if (m.isBefore(DateTime(2026, 11))) return;
    setState(() {
      _month = m;
      _curId = null;
      _review = false;
      _fetch.clear();
    });
    _load();
  }

  // ---------------------------------------------------------------- biometric
  // The whole month is fetched from the machine ONCE (all staff together, the
  // same way the old import did), kept for this session, and each person is
  // picked from it: by machine code, or by name when the code is missing.
  static final Map<String, ParsedAttendance> _machineCache = {};

  static String _normName(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
  static String _normCode(String s) => s.trim().replaceFirst(RegExp(r'^0+'), '');

  Future<ParsedAttendance> _machineMonth({bool fresh = false}) async {
    final key = _mKey;
    if (!fresh && _machineCache[key] != null) return _machineCache[key]!;
    final corp = '${_settings?['etime_corp'] ?? ''}'.trim();
    final user = '${_settings?['etime_user'] ?? ''}'.trim();
    final pass = '${_settings?['etime_pass'] ?? ''}'.trim();
    final parsed = await fetchETimeOffice(corporateId: corp, username: user, password: pass, month: _month);
    _machineCache[key] = parsed;
    return parsed;
  }

  /// [force] = the user pressed "Get days from machine": machine days replace typed days.
  Future<void> _fetchFor(SlipLine l, {bool force = false}) async {
    final id = l.staff['id'].toString();
    if (_fetch[id] == 'busy') return;
    setState(() => _fetch[id] = 'busy');
    try {
      _settings ??= await Access.settings('attendance_mode, etime_corp, etime_user, etime_pass');
      final mode = '${_settings?['attendance_mode'] ?? 'biometric'}';
      var code = (l.staff['empcode'] ?? '').toString().trim();
      ParsedStaff? p;
      var foundByName = false;
      if (mode != 'phone') {
        final corp = '${_settings?['etime_corp'] ?? ''}'.trim();
        final user = '${_settings?['etime_user'] ?? ''}'.trim();
        final pass = '${_settings?['etime_pass'] ?? ''}'.trim();
        if (corp.isEmpty || user.isEmpty || pass.isEmpty) {
          if (mounted) setState(() => _fetch[id] = 'nologin');
          return;
        }
        final parsed = await _machineMonth(fresh: force);
        if (code.isNotEmpty) {
          final want = _normCode(code);
          for (final x in parsed.people) {
            if (_normCode(x.empcode) == want) p = x;
          }
        }
        if (p == null) {
          // no code (or code not on the machine): try the name, only if exactly one match
          final want = _normName(l.name);
          final hits = [for (final x in parsed.people) if (want.isNotEmpty && _normName(x.name) == want) x];
          if (hits.length == 1) {
            p = hits.first;
            foundByName = true;
          }
        }
      }
      if (p == null && mode != 'biometric') {
        final r = await supabase.rpc('app_month_attendance', params: {'p_month': dbDate.format(_month)});
        for (final x in (r as List)) {
          if ('${x['staff_id']}' != id) continue;
          List<int> li(dynamic v) => [for (final d in (v as List? ?? [])) (d as num).toInt()]..sort();
          final full = li(x['full']), single = li(x['single']), absent = li(x['absent']);
          final all = [...full, ...single]..sort();
          p = ParsedStaff(
            empcode: 'id:$id',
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
          );
        }
      }
      if (p == null) {
        if (mounted) {
          setState(() => _fetch[id] = code.isEmpty
              ? 'error:${l.name} has no machine code, and the name was not found on the biometric machine. '
                  'Add the code in Staff → ${l.name} → Edit, or set the days by hand.'
              : 'error:The biometric machine has no punches for code $code in ${monthName.format(_month)}.');
        }
        return;
      }
      // found by name: never link on its own - ask first
      if (foundByName && code.isEmpty && !p.empcode.startsWith('id:')) {
        final machineCode = p.empcode;
        final other = await supabase.from('staff').select('id, name').eq('empcode', machineCode).neq('id', id);
        if ((other as List).isNotEmpty) {
          if (mounted) {
            setState(() => _fetch[id] = 'dup:${other.first['name']}');
          }
          return;
        }
        if (!mounted) return;
        final yes = await askYesNo(
          context,
          'Same person?',
          'The biometric machine has "${p.name}" (code $machineCode).\n\n'
              'Is this the same person as ${l.name} (${l.outletName})?\n\n'
              'Yes = use the machine days and save code $machineCode for ${l.name}.',
          yes: 'Yes, same person',
          no: 'No',
        );
        if (!yes) {
          if (mounted) {
            setState(() => _fetch[id] =
                'error:Not linked. ${l.name} has no machine code - set the days by hand, or add the code in Staff → Edit.');
          }
          return;
        }
        try {
          await supabase.from('staff').update({'empcode': machineCode}).eq('id', id);
          l.staff['empcode'] = machineCode;
          code = machineCode;
        } catch (_) {}
      }
      // a change you made earlier stays - unless you asked the machine again
      final att = l.attendance;
      final reason = att?['override_reason']?.toString();
      final keepDays = !force &&
          att != null &&
          att['source'] == 'pdf' &&
          reason != null &&
          reason != 'Single-punch days not counted';
      await supabase.from('attendance_months').upsert({
        'staff_id': id,
        'month': dbDate.format(_month),
        'days_present': keepDays ? toNum(att['days_present']) : p.present.toDouble(),
        'days_absent': p.absent,
        'pdf_days': p.present,
        'override_reason': keepDays ? reason : null,
        'source': 'pdf',
        'single_days': p.singlePunchDays,
        'full_days': p.fullDays,
        'absent_days': p.absentDays,
      }, onConflict: 'staff_id,month');
      _fetch[id] = 'done';
      await _reload();
      // the text box may still hold the old typed number
      final fresh = _byId(id);
      if (fresh != null && !keepDays && mounted) {
        setState(() => fresh.daysCtrl.text = daysText(p!.present.toDouble()));
      }
    } on FormatException catch (e) {
      if (mounted) setState(() => _fetch[id] = 'error:${e.message}');
    } catch (e) {
      if (mounted) setState(() => _fetch[id] = 'error:Could not get attendance. Check internet. ($e)');
    }
  }

  // ---------------------------------------------------------------- guards
  /// true when this salary may be changed now (asks to unlock if needed)
  Future<bool> _canChange(SlipLine l) async {
    if (_monthLocked) {
      final ok = await askYesNo(context, '${monthName.format(_month)} is locked',
          'Unlock it to change salaries or payments of that month.', yes: 'Unlock month');
      if (!ok) return false;
      setState(() => _unlocked.add(_mKey));
    }
    final id = l.staff['id'].toString();
    if (_isMade(l) && !_editOpen.contains(id)) {
      if (!mounted) return false;
      final ok = await askYesNo(context, 'Salary already made',
          '${l.name}\'s salary for ${DateFormat('MMMM').format(_month)} is made and locked. Change it?',
          yes: 'Yes, change');
      if (!ok) return false;
      setState(() => _editOpen.add(id));
    }
    return true;
  }

  bool _editable(SlipLine l) => !_monthLocked && (!_isMade(l) || _editOpen.contains(l.staff['id'].toString()));

  // ---------------------------------------------------------------- actions
  Future<void> _make(SlipLine l) async {
    if (l.salary <= 0) {
      snack(context, 'Salary is missing for ${l.name}. Tap ✎ next to Monthly salary.');
      return;
    }
    if (!l.daysValid) {
      snack(context, 'Set the days present first.');
      setState(() => _editDays = true);
      return;
    }
    if ((l.days ?? 0) == 0 && !l.forceInclude) {
      final ok = await askYesNo(context, '0 days this month',
          'Make a salary for ${l.name} anyway? (Usually staff with 0 days get no slip; their balance carries forward.)',
          yes: 'Make anyway', no: 'No, skip');
      if (!ok) {
        _next();
        return;
      }
      l.forceInclude = true;
    }
    setState(() => _busy = true);
    try {
      final data = await slipDataFor(l, _month);
      await _book!.save([l]);
      _editOpen.remove(l.staff['id'].toString());
      if (mounted) {
        try {
          await saveSlipFiles(context, data);
        } catch (_) {}
      }
      await _reload();
      if (mounted) snack(context, '${l.name}: salary made and locked ✓');
    } catch (e) {
      if (mounted) snack(context, 'Could not save: $e', seconds: 6);
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _preview(SlipLine l) async {
    final data = await slipDataFor(l, _month);
    if (!mounted) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) => SlipPreviewPage(data: data)));
  }

  Future<void> _addPayment(SlipLine l) async {
    if (!await _canChange(l) || !mounted) return;
    final now = DateTime.now();
    final last = DateTime(_month.year, _month.month + 1, 0);
    final date = now.isAfter(last) ? last : (now.isBefore(_month) ? _month : now);
    if (await openAddPayment(context, staff: l.staff, date: date)) await _reload();
  }

  Future<void> _editPayment(SlipLine l, Map<String, dynamic> p) async {
    if (!await _canChange(l) || !mounted) return;
    if (await openEditPayment(context, p, staff: l.staff)) await _reload();
  }

  Future<void> _editSalary(SlipLine l) async {
    if (!await _canChange(l) || !mounted) return;
    if (await showSalaryChange(context, l.staff, defaultStart: _month)) await _reload();
  }

  Future<void> _editDaysTap(SlipLine l) async {
    if (!await _canChange(l)) return;
    setState(() => _editDays = true);
  }

  void _setDays(SlipLine l, double d) {
    if (d < 0) d = 0;
    if (d > l.daysInMonth) d = l.daysInMonth.toDouble();
    setState(() => l.daysCtrl.text = daysText(d));
  }

  Future<void> _typeDays(SlipLine l) async {
    final c = TextEditingController(text: l.daysCtrl.text);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Days present · ${l.name}'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
          decoration: InputDecoration(hintText: '0 to ${l.daysInMonth}'),
          onSubmitted: (x) => Navigator.pop(ctx, x),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
        ],
      ),
    );
    final d = double.tryParse((v ?? '').trim());
    if (d != null) _setDays(l, d);
  }

  Future<void> _editExtra(SlipLine l) async {
    if (!await _canChange(l) || !mounted) return;
    var add = l.adjIsAddition || l.adjustment == 0;
    final amt = TextEditingController(text: l.adjustment == 0 ? '' : daysText(l.adjustment.abs()));
    final note = TextEditingController(text: l.adjNoteCtrl.text);
    final ok = await openSheet<bool>(context,
        title: 'Extra or cut · ${l.name}',
        note: 'Added to or cut from this month\'s salary (bonus, fine, correction…).',
        body: (c) => StatefulBuilder(
              builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(child: Pill('Extra (+)', selected: add, onTap: () => set(() => add = true))),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Pill('Cut (−)', selected: !add, color: kWarn, onTap: () => set(() => add = false))),
                ]),
                const SizedBox(height: 12),
                TextField(
                  controller: amt,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                  decoration: InputDecoration(prefixText: '$cur ', labelText: 'Amount'),
                ),
                const SizedBox(height: 10),
                TextField(controller: note, decoration: const InputDecoration(labelText: 'Reason (shows on the slip)')),
                const SizedBox(height: 14),
                Row(children: [
                  if (l.adjustment != 0)
                    OutlinedButton(
                      onPressed: () {
                        amt.text = '';
                        Navigator.pop(c, true);
                      },
                      child: const Text('Remove'),
                    ),
                  if (l.adjustment != 0) const SizedBox(width: 8),
                  Expanded(child: FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save'))),
                ]),
              ]),
            ));
    if (ok != true) return;
    setState(() {
      l.adjIsAddition = add;
      l.adjCtrl.text = amt.text.trim();
      l.adjNoteCtrl.text = amt.text.trim().isEmpty ? '' : note.text.trim();
    });
  }

  Future<void> _editPrevious(SlipLine l) async {
    final id = l.staff['id'].toString();
    final from = _book?.earlierSlipMonth[id];
    if (from != null) {
      final ok = await askYesNo(
          context,
          'Balance from ${DateFormat('MMMM').format(from)}',
          'This amount comes from ${l.name}\'s ${monthName.format(from)} salary (minus money paid since). '
              'To change it, open that month and change the salary there.',
          yes: 'Open ${DateFormat('MMMM').format(from)}');
      if (!ok || !mounted) return;
      setState(() {
        _month = from;
        _curId = id;
        _review = false;
      });
      await _load(openId: id);
      return;
    }
    if (!await _canChange(l) || !mounted) return;
    final b = toNum(l.staff['opening_balance']);
    var staffOwes = b < 0;
    final amt = TextEditingController(text: b == 0 ? '' : daysText(b.abs()));
    final ok = await openSheet<bool>(context,
        title: 'Opening balance · ${l.name}',
        note: 'The balance this person started with in UJRAT.',
        body: (c) => StatefulBuilder(
              builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(
                      child: Pill('Staff took advance', selected: staffOwes, color: kPurple, onTap: () => set(() => staffOwes = true))),
                  const SizedBox(width: 8),
                  Expanded(child: Pill('We owe staff', selected: !staffOwes, onTap: () => set(() => staffOwes = false))),
                ]),
                const SizedBox(height: 12),
                TextField(
                  controller: amt,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                  decoration: InputDecoration(prefixText: '$cur ', labelText: 'Amount'),
                ),
                const SizedBox(height: 14),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
              ]),
            ));
    if (ok != true) return;
    final v = (double.tryParse(amt.text.trim().replaceAll(',', '')) ?? 0).abs();
    try {
      await supabase.from('staff').update({'opening_balance': staffOwes ? -v : v}).eq('id', id);
      await _reload();
    } catch (e) {
      if (mounted) snack(context, 'Could not save: $e');
    }
  }

  Future<void> _markPaid(SlipLine l, String mode) async {
    final id = l.staff['id'].toString();
    final existing = _book?.salaryPaid[id];
    try {
      if (existing != null) {
        if (existing['payment_type'] == mode) {
          final ok = await askYesNo(context, 'Not paid?', 'Remove the "paid" mark for ${l.name}? '
              'The ${money(toNum(existing['amount']))} salary payment will be deleted.', yes: 'Remove');
          if (!ok) return;
          await supabase.from('payments').delete().eq('id', existing['id']);
        } else {
          await supabase.from('payments').update({'payment_type': mode}).eq('id', existing['id']);
        }
      } else {
        final amount = l.closing;
        if (amount <= 0) {
          snack(context, 'Nothing to pay: ${l.name} has an advance left.');
          return;
        }
        final now = DateTime.now();
        final firstNext = DateTime(_month.year, _month.month + 1, 1);
        final day = now.isBefore(firstNext) ? firstNext : DateTime(now.year, now.month, now.day);
        await supabase.from('payments').insert({
          'staff_id': id,
          'amount': amount,
          'paid_on': dbDate.format(day),
          'payment_type': mode,
          'purpose': 'Salary',
          'note': salaryPaidNote(_month),
        });
      }
      await _reload();
    } catch (e) {
      if (mounted) snack(context, 'Could not save: $e');
    }
  }

  // ---------------------------------------------------------------- build
  @override
  Widget build(BuildContext context) {
    final o = _order;
    final made = _madeCount;
    final state = _monthLocked ? 'Locked' : (_pastMonth ? 'Unlocked' : 'Open');
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        titleSpacing: 6,
        toolbarHeight: 66,
        title: Row(children: [
          if (!_review) _hdrBtn(Icons.chevron_left, 'Previous month', () => _changeMonth(-1)),
          Expanded(
            child: Column(
              crossAxisAlignment: _review ? CrossAxisAlignment.start : CrossAxisAlignment.center,
              children: [
                Text(_review ? 'Review salary' : monthName.format(_month),
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                Text(_review ? monthName.format(_month) : '$state · $made of ${o.length} made',
                    style: const TextStyle(fontSize: 14, color: kHeaderSub, fontWeight: FontWeight.w500)),
              ],
            ),
          ),
          if (!_review) _hdrBtn(Icons.chevron_right, 'Next month', () => _changeMonth(1)),
        ]),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size(0, 42), padding: const EdgeInsets.symmetric(horizontal: 14)),
              onPressed: () => setState(() => _review = !_review),
              icon: Icon(_review ? Icons.arrow_back : Icons.fact_check_outlined, size: 20),
              label: Text(_review ? 'Back' : 'Review'),
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Strip('Could not load: $_error', bg: kWarnL, fg: kWarn),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _load, child: const Text('Try again')),
                    ]),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _reload,
                  child: _review ? _reviewView(o) : _staffView(o),
                ),
    );
  }

  Widget _hdrBtn(IconData icon, String tip, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Material(
          color: kHeaderChip,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Tooltip(message: tip, child: SizedBox(width: 44, height: 44, child: Icon(icon, color: Colors.white, size: 28))),
          ),
        ),
      );

  // ---------------------------------------------------------------- one staff member
  Widget _staffView(List<SlipLine> order) {
    final l = _cur;
    final q = _search.text.trim().toLowerCase();
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        PageWidth(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_monthLocked)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Strip('${DateFormat('MMMM').format(_month)} is locked. Unlock it to make changes.',
                    bg: const Color(0xFFE4E7E5), fg: kInk2, icon: Icons.lock_outline,
                    action: FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: kInk, minimumSize: const Size(0, 40)),
                      onPressed: () => setState(() => _unlocked.add(_mKey)),
                      child: const Text('Unlock month'),
                    )),
              )
            else if (_pastMonth)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Strip('Month unlocked. Change what you need, then lock it again.',
                    icon: Icons.lock_open,
                    action: FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: kInk, minimumSize: const Size(0, 40)),
                      onPressed: () => setState(() {
                        _unlocked.remove(_mKey);
                        _editOpen.clear();
                      }),
                      child: const Text('Lock month'),
                    )),
              ),
            if (_dupCount > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Strip(
                    '$_dupCount possible duplicate staff (similar names). Check if any person is entered twice.',
                    bg: kWarnL,
                    fg: kWarn,
                    icon: Icons.people_outline,
                    action: FilledButton(
                      style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                      onPressed: _openDuplicates,
                      child: const Text('Check'),
                    )),
              ),
            TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(fontSize: 17),
              decoration: InputDecoration(
                hintText: 'Find staff by name or outlet',
                prefixIcon: const Icon(Icons.search, size: 26),
                suffixIcon: q.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() => _search.clear()),
                      ),
              ),
            ),
            const SizedBox(height: 10),
            if (q.isNotEmpty)
              _results(order, q)
            else if (l == null)
              const Box(child: Text('No staff for this month.', style: TextStyle(fontSize: 16)))
            else
              ..._person(l, order),
          ]),
        ),
      ],
    );
  }

  Widget _results(List<SlipLine> order, String q) {
    final found = order
        .where((l) => '${l.name} ${l.outletName} ${l.empcode}'.toLowerCase().contains(q))
        .take(12)
        .toList();
    if (found.isEmpty) return const Box(child: Text('No one found.', style: TextStyle(fontSize: 16)));
    return Box(
      padding: EdgeInsets.zero,
      child: Column(children: [
        for (final l in found)
          InkWell(
            onTap: () => _open(l.staff['id'].toString()),
            child: Container(
              decoration: const BoxDecoration(border: Border(top: BorderSide(color: kRowLine))),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(children: [
                Expanded(
                  child: Text.rich(TextSpan(children: [
                    TextSpan(text: l.name, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600)),
                    TextSpan(text: '  ·  ${l.outletName}', style: const TextStyle(fontSize: 14.5, color: kMuted)),
                  ])),
                ),
                _isMade(l)
                    ? const Tag('Made ✓', bg: kTealL, fg: kTealD)
                    : const Tag('Pending', bg: kWarnL, fg: kWarn),
              ]),
            ),
          ),
      ]),
    );
  }

  List<Widget> _person(SlipLine l, List<SlipLine> order) {
    final id = l.staff['id'].toString();
    final made = _isMade(l);
    final editable = _editable(l);
    final since = DateTime.tryParse('${l.staff['joining_date'] ?? ''}');
    final idx = order.indexOf(l) + 1;
    final fetch = _fetch[id];
    final att = l.attendance;
    final machineDays = att != null && att['source'] == 'pdf' ? toNum(att['pdf_days'] ?? att['days_present']) : null;
    final days = l.days;
    final changed = machineDays != null && days != null && (days - machineDays).abs() > 0.001;
    final closing = l.closing;
    final paid = _book?.salaryPaid[id];
    final upToDate = made && l.savedUpToDate;

    return [
      // ---- the person ----
      Box(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        radius: 18,
        child: Column(children: [
          StaffAvatar(photoPath: l.staff['photo_path'] as String?, name: l.name, radius: 31),
          const SizedBox(height: 8),
          Text(l.name,
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w800, color: kInk)),
          const SizedBox(height: 2),
          Text(
            [
              l.outletName,
              if (since != null) 'with us since ${DateFormat('MMM yyyy').format(since)}',
              '$idx of ${order.length}',
            ].join(' · '),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14.5, color: kMuted),
          ),
        ]),
      ),
      const SizedBox(height: 8),

      // ---- days ----
      if (!made || _editOpen.contains(id)) ...[
        if (fetch == 'busy')
          const Box(
            child: Row(children: [
              SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3)),
              SizedBox(width: 14),
              Expanded(child: Text('Getting days from the biometric machine…', style: TextStyle(fontSize: 16))),
            ]),
          )
        else ...[
          Box(
            color: kTealL,
            border: Colors.transparent,
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                    machineDays != null
                        ? 'Biometric · ${DateFormat('MMMM').format(_month)}'
                        : days == null
                            ? 'Days present · not set yet'
                            : 'Days present (typed)',
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: kTealD),
                  ),
                  Text(
                    days == null ? 'Use − / + below' : '${daysText(days)} days present',
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: kTealD, height: 1.2),
                  ),
                  if (l.paidLeave > 0)
                    Text('+ ${daysText(l.paidLeave)} paid leave (${daysText(l.leaveBalance)} leave left)',
                        style: const TextStyle(fontSize: 14, color: kTealD)),
                  if (changed)
                    Text('Changed by you (machine said ${daysText(machineDays)})',
                        style: const TextStyle(fontSize: 14, color: kBrown)),
                ]),
              ),
              if (editable && days != null)
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: kTeal, width: 1.5), foregroundColor: kTealD, minimumSize: const Size(0, 48)),
                  onPressed: () => setState(() => _editDays = !_editDays),
                  child: Text(_editDays ? 'Done' : 'Change'),
                ),
            ]),
          ),
          if (fetch != null && fetch.startsWith('error:'))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Strip(fetch.substring(6),
                  bg: kWarnL,
                  fg: kWarn,
                  action: TextButton(onPressed: () => _fetchFor(l, force: true), child: const Text('Try again'))),
            ),
          if (fetch != null && fetch.startsWith('dup:'))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Strip(
                  '${l.name} looks added twice: the machine code is on "${fetch.substring(4)}". '
                  'Check and merge them.',
                  bg: kWarnL,
                  fg: kWarn,
                  action: TextButton(onPressed: _openDuplicates, child: const Text('Check'))),
            ),
          if (fetch == 'nologin')
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Strip('Biometric login is not set up yet.',
                  action: TextButton(
                    onPressed: () async {
                      await Navigator.push(context,
                          MaterialPageRoute(builder: (_) => AttendanceImportPage(expectedMonth: _month, autoFetch: true)));
                      _settings = null;
                      _fetch.remove(id);
                      await _reload();
                    },
                    child: const Text('Set up'),
                  )),
            ),
          if (editable && !(fetch ?? '').startsWith('error:'))
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => _fetchFor(l, force: true),
                icon: const Icon(Icons.fingerprint, size: 20),
                label: Text(machineDays == null ? 'Get days from biometric machine' : 'Fetch again from machine'),
              ),
            ),
          if ((_editDays || days == null) && editable) ...[
            const SizedBox(height: 8),
            Box(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Row(children: [
                const Expanded(child: Text('Days present', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
                _stepBtn(Icons.remove, () => _setDays(l, (days ?? 0) - 1)),
                InkWell(
                  onTap: () => _typeDays(l),
                  child: SizedBox(
                    width: 64,
                    child: Text(days == null ? '0' : daysText(days),
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: days == null ? kMuted : kInk)),
                  ),
                ),
                _stepBtn(Icons.add, () => _setDays(l, (days ?? 0) + 1)),
              ]),
            ),
          ],
        ],
        const SizedBox(height: 8),
      ],

      // ---- money ----
      Box(
        padding: EdgeInsets.zero,
        child: Column(children: [
          MoneyRow(l.isDaily ? 'Wage per day' : 'Monthly salary', money(l.salary),
              top: false, onEdit: () => _editSalary(l)),
          if (l.isSplit)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
              child: Text(
                'Increment from ${DateFormat('d MMM').format(l.splitDate!)}: ${daysText(l.oldDays)} days at '
                '${money(l.splitOld!)}, ${daysText(l.newDays)} days at ${money(l.salary)}',
                style: const TextStyle(fontSize: 13.5, color: kMuted),
              ),
            ),
          MoneyRow('Earned for ${daysText(l.countedDays)} of ${l.daysInMonth} days', money(l.earned),
              onEdit: () => _editDaysTap(l)),
          for (final p in l.paymentsThisMonth)
            MoneyRow(
              '${_purposeLabel(_purposes.contains(p['purpose']) ? p['purpose'] as String : 'Other')} · '
              '${dayMonth.format(DateTime.parse(p['paid_on'].toString()))}',
              '− ${money(toNum(p['amount']))}',
              valueColor: kPurple,
              onEdit: () => _editPayment(l, p),
            ),
          if (l.adjustment != 0)
            MoneyRow(
              '${l.adjustment > 0 ? 'Extra' : 'Cut'}${l.adjNoteCtrl.text.trim().isEmpty ? '' : ' · ${l.adjNoteCtrl.text.trim()}'}',
              '${l.adjustment > 0 ? '+' : '−'} ${money(l.adjustment)}',
              valueColor: l.adjustment > 0 ? kTealD : kWarn,
              onEdit: () => _editExtra(l),
            ),
          Container(
            decoration: const BoxDecoration(border: Border(top: BorderSide(color: kRowLine))),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(children: [
              TextButton.icon(
                onPressed: () => _addPayment(l),
                icon: const Icon(Icons.add, size: 20, color: kPurple),
                label: const Text('Payment', style: TextStyle(color: kPurple)),
              ),
              if (l.adjustment == 0)
                TextButton.icon(
                  onPressed: () => _editExtra(l),
                  icon: const Icon(Icons.add, size: 20),
                  label: const Text('Extra / cut'),
                ),
            ]),
          ),
          MoneyRow(
            'Last month\'s balance',
            l.previousBalance.abs() < 0.005
                ? '${cur}0'
                : '${l.previousBalance > 0 ? '+' : '−'} ${money(l.previousBalance)}',
            onEdit: () => _editPrevious(l),
          ),
          Container(
            decoration: const BoxDecoration(color: kSoft, border: Border(top: BorderSide(color: kLine))),
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Row(children: [
              Expanded(
                child: Text(closing >= 0 ? 'To pay' : 'Advance left (staff owes)',
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              ),
              Text(money(closing),
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: closing >= 0 ? kInk : kPurple)),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 10),

      // ---- buttons ----
      if (editable) ...[
        if (made && !upToDate)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Strip('Changed after making. Tap "Make & lock" to update the slip.', icon: Icons.info_outline),
          ),
        LayoutBuilder(builder: (context, c) {
          final make = FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 54)),
            onPressed: _busy ? null : () => _make(l),
            icon: _busy
                ? const SizedBox(
                    width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.lock_outline, size: 20),
            label: const OneLine('Make & lock'),
          );
          final skip = OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 54)),
            onPressed: _busy ? null : () => _next(),
            child: const OneLine('Skip'),
          );
          final preview = OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 54)),
            onPressed: _busy ? null : () => _preview(l),
            icon: const Icon(Icons.picture_as_pdf_outlined, size: 20),
            label: const OneLine('Preview'),
          );
          if (c.maxWidth < 520) {
            // phone: the main button gets the full width
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              make,
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: skip),
                const SizedBox(width: 8),
                Expanded(child: preview),
              ]),
            ]);
          }
          return Row(children: [
            Expanded(flex: 9, child: skip),
            const SizedBox(width: 8),
            Expanded(flex: 11, child: preview),
            const SizedBox(width: 8),
            Expanded(flex: 20, child: make),
          ]);
        }),
      ] else if (made) ...[
        Strip(
          '✓ Made and locked'
          '${l.staff['show_slips'] == false ? '' : ' · slip is in ${l.name.split(' ').first}\'s UJRAT staff app'}',
          bg: kMint,
          fg: kTealD,
        ),
        const SizedBox(height: 8),
        Box(
          padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 6,
            spacing: 10,
            children: [
              Text(
                closing <= 0
                    ? 'Nothing to pay'
                    : paid == null
                        ? 'Paid?'
                        : 'Paid by ${paid['payment_type']} ✓',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              if (closing > 0 || paid != null)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  for (final m in const ['Cash', 'UPI', 'Bank'])
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Pill(m, selected: paid?['payment_type'] == m, onTap: () => _markPaid(l, m)),
                    ),
                ]),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: OutlinedButton(onPressed: () => _preview(l), child: const OneLine('View / send slip'))),
          const SizedBox(width: 8),
          Expanded(
            child: FilledButton(
              onPressed: () => _order.any((x) => x.saved == null) ? _next() : setState(() => _review = true),
              child: OneLine(_order.any((x) => x.saved == null) ? 'Next staff →' : 'Review month →'),
            ),
          ),
        ]),
        if (!_monthLocked)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(foregroundColor: kBrown, side: const BorderSide(color: kBrown, width: 1.5)),
              onPressed: () => setState(() => _editOpen.add(id)),
              child: const Text('Edit this salary'),
            ),
          ),
      ] else
        OutlinedButton(onPressed: () => _preview(l), child: const Text('View slip (PDF)')),
    ];
  }

  Widget _stepBtn(IconData icon, VoidCallback onTap) => Material(
        color: kSoft,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: kLine)),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(width: 50, height: 48, child: Icon(icon, size: 26)),
        ),
      );

  // ---------------------------------------------------------------- review
  Widget _reviewView(List<SlipLine> order) {
    final b = _book!;
    final expected = order.where((l) => l.saved != null || l.present).toList();
    final made = expected.where(_isMade).toList();
    final pending = expected.where((l) => !_isMade(l)).toList();
    double pos(double v) => v > 0 ? v : 0;
    final total = made.fold(0.0, (a, l) => a + pos(l.closing));
    final paidLines = made.where((l) => b.salaryPaid.containsKey(l.staff['id'].toString())).toList();
    final paidSum = paidLines.fold(0.0, (a, l) => a + toNum(b.salaryPaid[l.staff['id'].toString()]!['amount']));
    final toPay = made.where((l) => l.closing > 0 && !b.salaryPaid.containsKey(l.staff['id'].toString())).length;

    final byOutlet = <String, List<SlipLine>>{};
    for (final l in expected) {
      byOutlet.putIfAbsent(l.outletName, () => []).add(l);
    }

    final changes = <String>[];
    for (final l in expected) {
      final id = l.staff['id'].toString();
      final last = b.lastMonthDays[id];
      if (last != null && (l.countedDays - last).abs() >= 3) {
        changes.add('${l.name}: ${daysText(l.countedDays)} days (last month ${daysText(last)})');
      }
      for (final c in b.changesBy[id] ?? <Map<String, dynamic>>[]) {
        if (monthOf(c['effective_month']) == _month) {
          changes.add('${l.name}: salary ${money(toNum(c['old_salary']))} → ${money(toNum(c['new_salary']))}');
        }
      }
      if (l.salary > 0 && !l.isDaily && l.paymentsTotal >= l.salary * 0.5) {
        changes.add('${l.name} took ${money(l.paymentsTotal)} this month');
      }
      final reason = l.attendance?['override_reason'];
      if (reason != null && reason != 'Single-punch days not counted') {
        changes.add('${l.name}: machine days changed ($reason)');
      }
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        PageWidth(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Box(
              color: kHeader,
              border: Colors.transparent,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Total salary · ${monthName.format(_month)}',
                    style: const TextStyle(color: kHeaderSub, fontSize: 14.5)),
                Text(money(total), style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                Wrap(spacing: 16, runSpacing: 4, children: [
                  Text('${made.length} of ${expected.length} made', style: const TextStyle(color: kMint, fontSize: 14.5)),
                  Text('${money(paidSum)} paid', style: const TextStyle(color: kMint, fontSize: 14.5)),
                  Text('$toPay to pay', style: const TextStyle(color: kMint, fontSize: 14.5)),
                ]),
              ]),
            ),
            const Heading('By outlet'),
            Box(
              padding: EdgeInsets.zero,
              child: Column(children: [
                for (final e in byOutlet.entries)
                  MoneyRow('${e.key} · ${e.value.length} staff',
                      money(e.value.fold(0.0, (a, l) => a + pos(l.closing))),
                      top: e.key != byOutlet.keys.first),
              ]),
            ),
            const Heading('Changed since last month'),
            Box(
              color: kNote,
              border: Colors.transparent,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (changes.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 6),
                    child: Text('Nothing unusual this month', style: TextStyle(fontSize: 15, color: kNoteT)),
                  ),
                for (final c in changes)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text('• $c', style: const TextStyle(fontSize: 15, color: kNoteT)),
                  ),
              ]),
            ),
            const Heading('Staff · tap to pay or fix'),
            Box(
              padding: EdgeInsets.zero,
              child: Column(children: [
                for (final l in expected) _reviewRow(l, l == expected.first),
              ]),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SalaryPage(openPdf: true))),
                  icon: const Icon(Icons.table_chart_outlined, size: 20),
                  label: const Text('Salary sheet PDF'),
                ),
              ),
              if (Platform.isWindows) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      final dir = await slipFolder(_month, '');
                      await openFolder(dir);
                    },
                    icon: const Icon(Icons.folder_open_outlined, size: 20),
                    label: const Text('Slips folder'),
                  ),
                ),
              ],
            ]),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: () {
                if (pending.isNotEmpty) {
                  _open(pending.first.staff['id'].toString());
                } else {
                  setState(() => _review = false);
                  snack(context, 'All salaries for ${monthName.format(_month)} are made ✓');
                }
              },
              child: Text(pending.isNotEmpty ? 'Continue · ${pending.length} still pending' : 'All done ✓'),
            ),
          ]),
        ),
      ],
    );
  }

  Widget _reviewRow(SlipLine l, bool first) {
    final id = l.staff['id'].toString();
    final made = _isMade(l);
    final paid = _book!.salaryPaid[id];
    final (String st, Color bg, Color fg) = !made
        ? ('Pending', kWarnL, kWarn)
        : l.closing <= 0
            ? ('Advance', kPurpleL, kPurple)
            : paid != null
                ? ('Paid · ${paid['payment_type']}', kTealL, kTealD)
                : ('To pay', kNote, kBrown);
    return InkWell(
      onTap: () => _open(id),
      child: Container(
        decoration: BoxDecoration(border: first ? null : const Border(top: BorderSide(color: kRowLine))),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(children: [
          Expanded(
            child: Text.rich(TextSpan(children: [
              TextSpan(text: l.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              TextSpan(text: '  ·  ${l.outletName}', style: const TextStyle(fontSize: 14, color: kMuted)),
            ])),
          ),
          Text(money(l.closing), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(width: 8),
          Tag(st, bg: bg, fg: fg),
        ]),
      ),
    );
  }
}

// =========================================================
// Slip data for the preview / PDF (same as the old Salary screen)
// =========================================================
Future<SlipData> slipDataFor(SlipLine l, DateTime month) async {
  final photo = await loadStaffPhoto(l.staff['photo_path'] as String?);
  final att = l.attendance;
  return SlipData(
    month: month,
    name: l.name,
    outlet: l.outletName,
    isLocal: l.isLocal && !l.isDaily,
    empcode: l.manualDays ? '' : l.empcode,
    salary: l.salary,
    daily: l.isDaily,
    daysWorked: l.days ?? 0,
    paidLeave: l.paidLeave,
    newJoiner: l.isLocal && !l.isDaily && l.newJoiner,
    splitOld: l.isSplit ? l.splitOld : null,
    splitDate: l.isSplit ? l.splitDate : null,
    oldDays: l.isSplit ? l.oldDays : 0,
    newDays: l.isSplit ? l.newDays : 0,
    leaveAllowance: localPaidLeaves,
    leaveBalance: l.isLocal && !l.isDaily ? l.leaveBalance : null,
    absentDays: l.absentDays,
    machineDays: att == null || att['pdf_days'] == null ? null : toNum(att['pdf_days']),
    changeReason: att?['override_reason']?.toString(),
    previousBalance: l.previousBalance,
    payments: [
      for (final p in l.paymentsThisMonth)
        SlipPayment(
          DateTime.parse(p['paid_on'].toString()),
          toNum(p['amount']),
          _purposes.contains(p['purpose']) ? p['purpose'] as String : 'Other',
          (p['note'] ?? '').toString(),
        ),
    ],
    adjustment: l.adjustment,
    adjustmentNote: l.adjNoteCtrl.text.trim(),
    photo: photo,
    phone: '${l.staff['phone'] ?? ''}',
  );
}

// =========================================================
// Change salary (increment, back-dated increment, correction).
// Same rules as the old Increment button: a back-dated increment adds
// arrears for months already made to the next salary.
// =========================================================
Future<bool> showSalaryChange(BuildContext context, Map<String, dynamic> s, {DateTime? defaultStart}) async {
  final old = toNum(s['monthly_salary']);
  List<Map<String, dynamic>> slips = [];
  try {
    slips = List<Map<String, dynamic>>.from(await supabase
        .from('salary_slips')
        .select('month, monthly_salary, days_worked')
        .eq('staff_id', s['id'])
        .order('month'));
  } catch (_) {}
  if (!context.mounted) return false;

  final now = DateTime.now();
  final thisMonth = DateTime(now.year, now.month);
  final d0 = defaultStart ?? thisMonth;
  var from = DateTime(d0.year, d0.month, 1);
  final ctrl = TextEditingController(text: old > 0 ? daysText(old) : '');

  double arrearsFor(double newSal, DateTime start) {
    final startMonth = DateTime(start.year, start.month);
    var a = 0.0;
    for (final sl in slips) {
      final m = monthOf(sl['month']);
      if (m.isBefore(startMonth)) continue;
      final diff = newSal - toNum(sl['monthly_salary']);
      if (diff <= 0) continue;
      var days = toNum(sl['days_worked']);
      if (m == startMonth && start.day > 1) {
        final left = (DateTime(m.year, m.month + 1, 0).day - start.day + 1).toDouble();
        if (left < days) days = left;
      }
      a += (isDailyPay(s) ? diff : diff / 30) * days;
    }
    return (a * 100).roundToDouble() / 100;
  }

  List<String> arrearMonths(DateTime start) => [
        for (final sl in slips)
          if (!monthOf(sl['month']).isBefore(DateTime(start.year, start.month)))
            DateFormat('MMM').format(monthOf(sl['month'])),
      ];

  final choices = <DateTime>[
    DateTime(thisMonth.year, thisMonth.month, 1),
    DateTime(thisMonth.year, thisMonth.month - 1, 1),
    DateTime(thisMonth.year, thisMonth.month - 2, 1),
  ];
  if (!choices.contains(from)) choices.insert(0, from);

  final result = await openSheet<(double, DateTime, double)>(
    context,
    title: 'Change salary · ${s['name']}',
    note: 'For increments, back-dated increments and corrections.',
    body: (c) => StatefulBuilder(builder: (c, set) {
      final v = double.tryParse(ctrl.text.trim().replaceAll(',', ''));
      final newSal = v;
      final arrears = newSal == null ? 0.0 : arrearsFor(newSal, from);
      final back = DateTime(from.year, from.month).isBefore(thisMonth);
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('${isDailyPay(s) ? 'New daily wage' : 'New monthly salary'} (now ${money(old)})',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kMuted)),
        const SizedBox(height: 6),
        TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (_) => set(() {}),
          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
          decoration: InputDecoration(prefixText: '$cur '),
        ),
        const SizedBox(height: 12),
        const Text('Starts from', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kMuted)),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final d in choices)
            Pill(
              '${DateFormat('d MMM').format(d)}${d.isBefore(thisMonth) ? ' (back date)' : ''}',
              selected: from == d,
              onTap: () => set(() => from = d),
            ),
          Pill(
            choices.contains(from) ? 'Other date…' : DateFormat('d MMM yyyy').format(from),
            selected: !choices.contains(from),
            onTap: () async {
              final d = await showDatePicker(
                context: c,
                initialDate: from,
                firstDate: DateTime(now.year - 1, now.month, 1),
                lastDate: DateTime(now.year + 1, now.month, 28),
                helpText: 'Salary change starts from',
              );
              if (d != null) set(() => from = d);
            },
          ),
        ]),
        if (from.day > 1)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'In that month, days before this date are paid at the old salary and days from this date at the new salary.',
              style: TextStyle(fontSize: 14, color: kMuted),
            ),
          ),
        if (newSal != null && newSal > 0) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: kSoft, borderRadius: BorderRadius.circular(12)),
            child: Text(
              '${money(old)}  →  ${money(newSal)} ${isDailyPay(s) ? 'a day' : 'a month'}, '
              'from ${DateFormat('d MMM yyyy').format(from)}${back ? ' (back date)' : ''}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
          if (arrears > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Strip(
                'Back date: salary for ${arrearMonths(from).join(', ')} was already made with the old salary. '
                'Arrears of ${money(arrears)} will be added to the next salary.',
                bg: kMint,
                fg: kTealD,
              ),
            ),
        ],
        const SizedBox(height: 16),
        FilledButton(
          onPressed: newSal == null || newSal <= 0 || newSal == old ? null : () => Navigator.pop(c, (newSal, from, arrears)),
          child: const Text('Save new salary'),
        ),
      ]);
    }),
  );
  if (result == null) return false;
  final (newSal, start, arrears) = result;
  try {
    await supabase.from('salary_changes').insert({
      'staff_id': s['id'],
      'effective_month': dbDate.format(DateTime(start.year, start.month)),
      'effective_date': dbDate.format(start),
      'old_salary': old,
      'new_salary': newSal,
      'arrears': arrears,
    });
    await supabase.from('staff').update({'monthly_salary': newSal}).eq('id', s['id']);
    s['monthly_salary'] = newSal;
    if (arrears > 0) {
      var target = salaryMonthNow();
      for (final sl in slips) {
        final m = monthOf(sl['month']);
        if (!m.isBefore(target)) target = DateTime(m.year, m.month + 1);
      }
      await supabase.from('adjustments').insert({
        'staff_id': s['id'],
        'month': dbDate.format(target),
        'kind': 'bonus',
        'amount': arrears,
        'note': 'Increment arrears (${arrearMonths(start).join(', ')})',
      });
    }
    if (context.mounted) {
      snack(context,
          '${s['name']}: ${money(newSal)} from ${DateFormat('d MMM yyyy').format(start)}${arrears > 0 ? ' · arrears ${money(arrears)} added to next salary' : ''}');
    }
    return true;
  } catch (e) {
    if (context.mounted) snack(context, 'Could not save: $e');
    return false;
  }
}
