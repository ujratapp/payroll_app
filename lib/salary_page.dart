import 'dart:io';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'payments_page.dart' show openAddPayment;
import 'photo_store.dart';
import 'reports.dart';
import 'attendance_import_page.dart';
import 'slip_view.dart';
import 'staff_page.dart' show openStaffEditor, StaffAvatar;

// =========================================================
// Your salary rule (from your October Excel):
//   Days counted    = Days worked + paid leave (Local staff: up to 2 a month)
//   Earned          = Monthly salary / 30 x Days counted
//   Closing balance = Previous balance + Earned - Payments this month + Adjustment
//   Positive = Due (you owe the staff). Negative = Advance (staff owe you).
// Only staff with days in the month get a slip. Everyone else keeps their
// balance; any money paid to them still comes off it.
// =========================================================

final _dbDate = DateFormat('yyyy-MM-dd');
final _monthFmt = DateFormat('MMMM yyyy');
final _money0 = NumberFormat('#,##0');
final _money2 = NumberFormat('#,##0.00');
const _purposes = ['Salary', 'Phone', 'Medical', 'Staff commission', 'Other'];
const _red = Color(0xFFC62828); // deduction
const _green = Color(0xFF2E7D32); // addition

/// Paid leaves a month for Local staff. Outer staff get none.
const localPaidLeaves = 2;

/// The first month the app runs from (October closing balances = November opening).
final _firstMonth = DateTime(2026, 11);

double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
double _r2(double v) => (v * 100).roundToDouble() / 100;
String _fmtNum(double v) => v == v.roundToDouble() ? _money0.format(v) : _money2.format(v);
String rs(double v) => '$cur${_fmtNum(v.abs())}';
String _plain(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);
String _days(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

String balanceLabel(double b) {
  if (b.abs() < 0.005) return 'Settled';
  return b > 0 ? 'Due ${rs(b)}' : 'Advance ${rs(b)}';
}

DateTime _monthOf(dynamic v) {
  final d = DateTime.tryParse('${v ?? ''}') ?? DateTime(1900);
  return DateTime(d.year, d.month);
}

// ---------------------------------------------------------
// One person's calculation for the month
// ---------------------------------------------------------
class SlipLine {
  final Map<String, dynamic> staff;
  final String outletName;
  final bool manualDays; // no Empcode
  final bool handDays; // no machine (PDF) days this month: days are typed by hand
  final double previousBalance;
  final Map<String, double> paidByPurpose;
  final List<Map<String, dynamic>> paymentsThisMonth; // date, amount, purpose, note
  final int daysInMonth;
  final Map<String, dynamic>? saved; // saved slip for this month, if any
  final Map<String, dynamic>? attendance; // attendance row for this month
  final bool unsavedEarlierMonth; // worked in an earlier month without a saved slip
  final TextEditingController daysCtrl;
  final String originalDays; // days as loaded (to tell if someone typed a change)
  final TextEditingController adjCtrl;
  final TextEditingController adjNoteCtrl;
  bool forceInclude = false; // "make a slip anyway" for someone not present
  bool adjIsAddition = false; // false = Deduction (cut), true = Addition

  SlipLine({
    required this.staff,
    required this.outletName,
    required this.manualDays,
    required this.handDays,
    required this.previousBalance,
    required this.paidByPurpose,
    required this.paymentsThisMonth,
    required this.daysInMonth,
    required this.month,
    required this.saved,
    required this.attendance,
    required this.unsavedEarlierMonth,
    required String daysText,
    required String adjText,
    required String adjNote,
  })  : originalDays = daysText,
        daysCtrl = TextEditingController(text: daysText),
        adjCtrl = TextEditingController(text: adjText),
        adjNoteCtrl = TextEditingController(text: adjNote);

  String get name => (staff['name'] ?? '').toString();
  String get empcode => (staff['empcode'] ?? '').toString();
  String? get outletId => staff['outlet_id'] as String?;
  bool get active => staff['active'] == true;
  double? salaryOverride; // salary that applied in this month (increments with a start month)
  double get salary => salaryOverride ?? _n(staff['monthly_salary']);
  bool get isLocal => staff['category'] == 'Local';
  /// Daily-wage staff: salary = wage per day x days worked (no paid leave).
  bool get isDaily => staff['pay_type'] == 'daily';
  /// salary -> pay for one day
  double perDayOf(double s) => isDaily ? s : s / 30;
  /// how the salary is worked out, e.g. "₹12,000 ÷ 30 × 26" or "₹600/day × 26"
  String formula(double days) =>
      isDaily ? '${rs(salary)}/day × ${_days(days)}' : '${rs(salary)} ÷ 30 × ${_days(days)}';
  final DateTime month;

  /// Joined after the 1st of this month: no paid leave in the joining month.
  DateTime? get joiningDate => DateTime.tryParse('${staff['joining_date'] ?? ''}');
  bool get newJoiner {
    final j = joiningDate;
    return j != null && j.year == month.year && j.month == month.month && j.day > 1;
  }

  /// null = days not entered yet (manual staff)
  double? get days {
    final t = daysCtrl.text.trim();
    if (t.isEmpty) return null;
    return double.tryParse(t);
  }

  bool get daysValid {
    final d = days;
    return d != null && d >= 0 && d <= 31;
  }

  /// Amount typed is always treated as positive; the Deduction / Addition choice gives the sign.
  double get adjustment {
    final a = (double.tryParse(adjCtrl.text.trim().replaceAll(RegExp(r'[,\s-]'), '')) ?? 0).abs();
    return adjIsAddition ? a : -a;
  }
  double get paymentsTotal => paidByPurpose.values.fold(0.0, (a, b) => a + b);
  double get dailyRate => perDayOf(salary);

  // ---- Leave account (Local staff) ----
  // Every month a Local staff member earns 2 leaves (not in the joining month).
  // Leaves are used only for days actually missed; unused leaves are kept
  // in the leave account and can be used later (for example 4 days off together).
  double leaveBefore = 0; // leave account balance after the last saved month

  double get leaveEarned =>
      isLocal && !isDaily && (days ?? 0) > 0 && !newJoiner ? localPaidLeaves.toDouble() : 0;

  /// Paid leave added on top of days worked = missed days covered from the leave account
  double get paidLeave {
    final d = days ?? 0;
    if (!isLocal || isDaily || d <= 0) return 0;
    final missed = daysInMonth - d;
    if (missed <= 0) return 0;
    final available = leaveBefore + leaveEarned;
    if (available <= 0) return 0;
    return missed < available ? missed : available;
  }

  /// Leaves left in the account after this month
  double get leaveBalance => isLocal && !isDaily ? _r2(leaveBefore + leaveEarned - paidLeave) : 0;

  /// Absent dates from the biometric machine (day numbers), if known
  List<int> get absentDays {
    final a = attendance?['absent_days'];
    // running month: today and future dates are never "absent" (fixes data fetched before this update)
    final now = DateTime.now();
    final upTo = month.year == now.year && month.month == now.month ? now.day - 1 : 31;
    if (a is List) return [for (final x in a) if (x is num && x.toInt() <= upTo) x.toInt()]..sort();
    return const [];
  }

  double get countedDays => (days ?? 0) + paidLeave;

  // ---- Increment starting mid-month: old salary before the date, new salary from it ----
  double? splitOld; // salary before the increment date
  DateTime? splitDate; // increment start date (in this month, after the 1st)
  final TextEditingController newDaysCtrl = TextEditingController(); // days at the new salary
  bool get isSplit => splitOld != null && splitDate != null;

  /// Estimate: rejoined on/after the date = all days; else days left from the date (capped).
  double get newDaysDefault {
    if (!isSplit) return countedDays;
    final j = joiningDate;
    if (j != null && !j.isBefore(splitDate!)) return countedDays;
    final left = (daysInMonth - splitDate!.day + 1).toDouble();
    return countedDays < left ? countedDays : left;
  }

  double get newDays {
    final t = double.tryParse(newDaysCtrl.text.trim());
    final v = t ?? newDaysDefault;
    return v < 0 ? 0 : (v > countedDays ? countedDays : v);
  }

  double get oldDays => countedDays - newDays;

  double get earned => isSplit
      ? _r2(perDayOf(splitOld!) * oldDays + perDayOf(salary) * newDays)
      : _r2(dailyRate * countedDays);

  /// Advance (staff owes you) and Due (you owe staff) split of a balance
  static double advOf(double b) => b < 0 ? -b : 0;
  static double dueOf(double b) => b > 0 ? b : 0;
  double get closing => _r2(previousBalance + earned - paymentsTotal + adjustment);

  /// Belongs in the main list (gets a slip)
  bool get present {
    if (forceInclude) return true;
    final d = days;
    if (d != null) return d > 0;
    // Manual staff still working, days not typed yet: show so you can type them.
    return handDays && active;
  }

  String? get problem {
    if (salary <= 0) return 'Salary missing: set it in Staff';
    if (!daysValid) return handDays ? 'Enter days worked' : 'Days missing';
    return null;
  }

  /// Saved slip matches what is on screen now
  bool get savedUpToDate {
    final s = saved;
    if (s == null) return false;
    bool same(dynamic a, double b) => (_n(a) - b).abs() < 0.01;
    return same(s['actual_days'], days ?? -1) &&
        same(s['days_worked'], countedDays) &&
        same(s['monthly_salary'], salary) &&
        same(s['previous_balance'], previousBalance) &&
        same(s['payments_total'], paymentsTotal) &&
        same(s['adjustment'], adjustment) &&
        (s['adjustment_note'] ?? '').toString() == adjNoteCtrl.text.trim();
  }

  void dispose() {
    daysCtrl.dispose();
    newDaysCtrl.dispose();
    adjCtrl.dispose();
    adjNoteCtrl.dispose();
  }
}

// =========================================================
// Screen
// =========================================================
class SalaryPage extends StatefulWidget {
  /// Put the cursor in the name search box (for "re-calculate one staff")
  final bool focusSearch;
  final bool openPdf; // open the printable salary sheet once loaded
  final String? outletId; // make salary for one outlet (null = all outlets)
  const SalaryPage({
    super.key,
    this.focusSearch = false,
    this.openPdf = false,
    this.outletId,
  });

  @override
  State<SalaryPage> createState() => _SalaryPageState();
}

class _SalaryPageState extends State<SalaryPage> {
  late DateTime _month;
  List<Map<String, dynamic>> _outlets = [];
  List<SlipLine> _lines = [];
  bool _loading = true;
  bool _saving = false;
  String? _error;
  late String? _outletFilter = widget.outletId;
  bool _showAbsent = false;
  int _pdfCount = 0; // machine staff with attendance loaded for this month
  int _stepIdx = 0;
  int _cursor = 0; // one-by-one: which staff member is on screen
  bool _listMode = false; // show everyone as a list instead of one by one
  Directory? _lastFolder; // where the last slip PDF was saved
  late bool _jumpToCheck = widget.focusSearch || widget.openPdf;

  String get _scopeName {
    for (final o in _outlets) {
      if (o['id'] == _outletFilter) return o['name'].toString();
    }
    return 'All outlets';
  }

  bool _inScope(SlipLine l) => _outletFilter == null || l.outletId == _outletFilter;
  bool _handCandidate(SlipLine l) =>
      l.handDays && (l.active || (l.days ?? 0) > 0 || l.forceInclude);

  /// From the dashboard: attendance for all outlets, then choose an outlet,
  /// then one staff member at a time. Days by hand are typed on each person's card.
  late final bool _pickOutlet =
      widget.outletId == null && !widget.focusSearch && !widget.openPdf;
  List<String> get _steps => _pickOutlet ? ['att', 'outlet', 'check'] : ['att', 'check'];
  String _query = '';

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    // Salary is usually made for the month that just ended.
    final last = DateTime(now.year, now.month - 1);
    _month = last.isBefore(_firstMonth) ? _firstMonth : last;
    _load().then((_) {
      // Attendance already fetched this month: skip straight to the next step.
      if (mounted && _error == null && !_jumpToCheck && _stepIdx == 0 && _pdfCount > 0) {
        setState(() => _stepIdx = 1);
      }
      if (widget.openPdf && mounted && _error == null) {
        final present = _filtered.where((l) => l.present).toList();
        if (present.isNotEmpty) _shareSheetPdf(present);
      }
    });
  }

  @override
  void dispose() {
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  void _changeMonth(int delta) {
    final m = DateTime(_month.year, _month.month + delta);
    if (m.isBefore(_firstMonth)) return;
    setState(() => _month = m);
    _load();
  }

  /// keepTyped: keep days / cuts already typed on screen (used after editing a staff member)
  Future<void> _load({bool keepTyped = false}) async {
    final typed = <String, SlipLine>{
      if (keepTyped)
        for (final l in _lines) l.staff['id'].toString(): l,
    };
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final monthStr = _dbDate.format(_month);
      final endStr = _dbDate.format(DateTime(_month.year, _month.month + 1));

      // Everything loads at the same time (much faster than one after another)
      Future<List> safe(Future<List> f) => f.then<List>((v) => v, onError: (_) => []); // table may not exist yet
      final res = await Future.wait<dynamic>([
        supabase.from('outlets').select().order('sort_order'),
        supabase.from('staff').select().order('name'),
        supabase.from('attendance_months').select().lte('month', monthStr),
        supabase
            .from('payments')
            .select('staff_id, amount, paid_on, purpose, note')
            .lt('paid_on', endStr),
        supabase.from('salary_slips').select().lte('month', monthStr),
        // Increments with a start month, and additions waiting for this month (e.g. arrears)
        safe(supabase
            .from('salary_changes')
            .select('staff_id, effective_month, effective_date, old_salary, new_salary, created_at')
            .order('created_at')),
        safe(supabase
            .from('adjustments')
            .select('staff_id, amount, note, kind')
            .eq('month', monthStr)),
      ]);
      final outlets = res[0] as List;
      final staff = res[1] as List;
      final att = res[2] as List;
      final pays = res[3] as List;
      final slips = res[4] as List;
      final List changes = res[5] as List;
      final List extras = res[6] as List;
      final changeBy = <String, List<Map<String, dynamic>>>{};
      for (final c in changes) {
        changeBy.putIfAbsent(c['staff_id'].toString(), () => []).add(Map<String, dynamic>.from(c));
      }
      final extraBy = <String, List<Map<String, dynamic>>>{};
      for (final x in extras) {
        extraBy.putIfAbsent(x['staff_id'].toString(), () => []).add(Map<String, dynamic>.from(x));
      }

      _outlets = List<Map<String, dynamic>>.from(outlets);
      _pdfCount = att
          .where((a) => _monthOf(a['month']) == _month && a['source'] == 'pdf')
          .length;
      final outletName = {for (final o in _outlets) o['id']: o['name'].toString()};

      // Group helpers by staff
      final attBy = <String, List<Map<String, dynamic>>>{};
      for (final a in att) {
        attBy.putIfAbsent(a['staff_id'].toString(), () => []).add(a);
      }
      final payBy = <String, List<Map<String, dynamic>>>{};
      for (final p in pays) {
        payBy.putIfAbsent(p['staff_id'].toString(), () => []).add(p);
      }
      final slipBy = <String, List<Map<String, dynamic>>>{};
      for (final s in slips) {
        slipBy.putIfAbsent(s['staff_id'].toString(), () => []).add(s);
      }

      final lines = <SlipLine>[];
      for (final s in staff) {
        final id = s['id'].toString();
        final opening = s['opening_month'] == null ? null : _monthOf(s['opening_month']);
        if (opening != null && opening.isAfter(_month)) continue; // starts later

        final mySlips = slipBy[id] ?? [];
        final myAtt = attBy[id] ?? [];
        final myPays = payBy[id] ?? [];

        // ---- Previous balance ----
        // Start from the latest saved slip before this month, otherwise the
        // opening balance. Then take off money paid in months that had no slip.
        Map<String, dynamic>? lastSlip;
        for (final sl in mySlips) {
          final m = _monthOf(sl['month']);
          if (!m.isBefore(_month)) continue;
          if (lastSlip == null || m.isAfter(_monthOf(lastSlip['month']))) lastSlip = sl;
        }
        double base;
        DateTime from;
        if (lastSlip != null) {
          base = _n(lastSlip['closing_balance'] ?? lastSlip['net_payable']);
          final m = _monthOf(lastSlip['month']);
          from = DateTime(m.year, m.month + 1);
        } else {
          base = _n(s['opening_balance']);
          from = opening ?? DateTime(1900);
        }
        double paidBetween = 0;
        for (final p in myPays) {
          final d = DateTime.tryParse(p['paid_on'].toString());
          if (d == null) continue;
          if (!d.isBefore(from) && d.isBefore(_month)) paidBetween += _n(p['amount']);
        }
        final previous = _r2(base - paidBetween);

        // Worked in a month between, but no slip saved for it?
        final gap = myAtt.any((a) {
          final m = _monthOf(a['month']);
          return !m.isBefore(from) && m.isBefore(_month) && _n(a['days_present']) > 0;
        });

        // ---- This month ----
        final byPurpose = <String, double>{};
        final thisMonthPays = <Map<String, dynamic>>[];
        for (final p in myPays) {
          final d = DateTime.tryParse(p['paid_on'].toString());
          if (d == null || d.isBefore(_month)) continue;
          thisMonthPays.add(p);
          final k = _purposes.contains(p['purpose']) ? p['purpose'] as String : 'Other';
          byPurpose[k] = (byPurpose[k] ?? 0) + _n(p['amount']);
        }
        Map<String, dynamic>? thisAtt;
        for (final a in myAtt) {
          if (_monthOf(a['month']) == _month) thisAtt = a;
        }
        Map<String, dynamic>? saved;
        for (final sl in mySlips) {
          if (_monthOf(sl['month']) == _month) saved = sl;
        }

        final manual = (s['empcode'] ?? '').toString().trim().isEmpty;
        // Machine PDF days win. Anyone without them is typed by hand.
        final hand = thisAtt == null || thisAtt['source'] != 'pdf';
        final daysText = thisAtt == null ? '' : _days(_n(thisAtt['days_present']));

        // Skip people with nothing at all to show: left, no days, no money, settled
        final hasMoney = byPurpose.isNotEmpty || previous.abs() >= 0.005;
        final hasDays = thisAtt != null && _n(thisAtt['days_present']) > 0;
        if (s['active'] != true && !hasDays && !hasMoney && saved == null) continue;

        final line = SlipLine(
          staff: s,
          outletName: outletName[s['outlet_id']] ?? 'No outlet',
          manualDays: manual,
          handDays: hand,
          previousBalance: previous,
          paidByPurpose: byPurpose,
          paymentsThisMonth: thisMonthPays
            ..sort((a, b) => a['paid_on'].toString().compareTo(b['paid_on'].toString())),
          daysInMonth: DateTime(_month.year, _month.month + 1, 0).day,
          month: _month,
          saved: saved,
          attendance: thisAtt,
          unsavedEarlierMonth: gap,
          daysText: daysText,
          adjText: saved == null || _n(saved['adjustment']) == 0
              ? ''
              : _plain(_n(saved['adjustment']).abs()),
          adjNote: (saved?['adjustment_note'] ?? '').toString(),
        );
        if (saved != null && _n(saved['adjustment']) > 0) line.adjIsAddition = true;
        // Leave account: balance after the last saved month before this one
        Map<String, dynamic>? leaveSlip;
        for (final sl in mySlips) {
          final m = _monthOf(sl['month']);
          if (m.isBefore(_month) &&
              (leaveSlip == null || m.isAfter(_monthOf(leaveSlip['month'])))) {
            leaveSlip = sl;
          }
        }
        line.leaveBefore = leaveSlip == null ? 0 : _n(leaveSlip['leave_balance']);
        if (saved != null && (thisAtt == null || !hasDays)) line.forceInclude = true;
        // Salary for this month: before a later increment starts, the old salary applies.
        final myChanges = changeBy[id] ?? [];
        Map<String, dynamic>? later;
        for (final c in myChanges) {
          final eff = _monthOf(c['effective_month']);
          if (eff.isAfter(_month) &&
              (later == null || eff.isBefore(_monthOf(later['effective_month'])))) {
            later = c;
          }
        }
        if (later != null) line.salaryOverride = _n(later['old_salary']);
        // A month already made before a back-dated increment keeps its salary
        // (the difference is paid as arrears in a later month).
        final savedAt = DateTime.tryParse('${saved?['updated_at'] ?? saved?['created_at'] ?? ''}');
        final madeBefore = saved != null &&
            myChanges.any((c) =>
                !_monthOf(c['effective_month']).isAfter(_month) &&
                (savedAt == null ||
                    (DateTime.tryParse('${c['created_at']}') ?? DateTime(2100)).isAfter(savedAt)));
        if (madeBefore) {
          line.salaryOverride = _n(saved['monthly_salary']);
        } else {
          // Increment starting after the 1st of this month: split the month.
          for (final c in myChanges) {
            final d = DateTime.tryParse('${c['effective_date'] ?? ''}');
            if (d != null && d.year == _month.year && d.month == _month.month && d.day > 1) {
              line.splitOld = _n(c['old_salary']);
              line.splitDate = d;
            }
          }
        }
        // Additions waiting for this month (e.g. increment arrears)
        final myExtras = extraBy[id] ?? [];
        if (saved == null && myExtras.isNotEmpty) {
          var sum = 0.0;
          for (final x in myExtras) {
            sum += x['kind'] == 'deduction' ? -_n(x['amount']) : _n(x['amount']);
          }
          if (sum != 0) {
            line.adjIsAddition = sum > 0;
            line.adjCtrl.text = _plain(sum.abs());
            line.adjNoteCtrl.text = [
              for (final x in myExtras)
                if ((x['note'] ?? '').toString().isNotEmpty) x['note'].toString(),
            ].join('; ');
          }
        }
        lines.add(line);
      }

      // Put back what was typed on screen before the reload.
      for (final l in lines) {
        final old = typed[l.staff['id'].toString()];
        if (old == null) continue;
        // Only keep days someone actually typed; fresh machine days must win.
        if (old.daysCtrl.text.trim() != old.originalDays.trim()) {
          l.daysCtrl.text = old.daysCtrl.text;
        }
        l.adjCtrl.text = old.adjCtrl.text;
        l.adjNoteCtrl.text = old.adjNoteCtrl.text;
        l.adjIsAddition = old.adjIsAddition;
        l.newDaysCtrl.text = old.newDaysCtrl.text;
        l.forceInclude = old.forceInclude;
      }
      for (final l in _lines) {
        l.dispose();
      }
      _lines = lines;
    } catch (e) {
      _error = e.toString();
    }
    if (mounted) setState(() => _loading = false);
  }

  // ---------------------------------------------------------
  List<SlipLine> get _filtered => _lines.where((l) {
        if (_outletFilter != null && l.outletId != _outletFilter) return false;
        final q = _query.trim().toLowerCase();
        if (q.isEmpty) return true;
        return l.name.toLowerCase().contains(q) || l.empcode.contains(q);
      }).toList();

  List<MapEntry<String, List<SlipLine>>> _groups(List<SlipLine> list) {
    final order = [..._outlets.map((o) => o['id']), null];
    final out = <MapEntry<String, List<SlipLine>>>[];
    for (final id in order) {
      final g = list.where((l) => l.outletId == id).toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (g.isNotEmpty) out.add(MapEntry(g.first.outletName, g));
    }
    return out;
  }

  // ---------------------------------------------------------
  Future<void> _saveAll() async {
    final present = _filtered.where((l) => l.present).toList();
    final ready = present.where((l) => l.problem == null).toList();
    final blocked = present.length - ready.length;
    if (ready.isEmpty) {
      _snack('Nothing to save yet. Fill in the days and salaries marked in orange.');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Save ${ready.length} salary slips for ${_monthFmt.format(_month)}?'),
        content: Text(
          '${blocked > 0 ? '$blocked slips are not ready and will be skipped (marked in orange).\n\n' : ''}'
          'Slips already saved for this month will be updated. '
          'Closing balances carry forward to next month.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Go back')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    if (await _saveLines(ready)) {
      _snack('Saved ${ready.length} slips for ${_monthFmt.format(_month)}');
    }
  }

  /// Saves the given slips (and days typed or changed on screen). Returns true if saved.
  Future<bool> _saveLines(List<SlipLine> ready) async {
    var done = false;
    setState(() => _saving = true);
    try {
      final monthStr = _dbDate.format(_month);
      final now = DateTime.now().toUtc().toIso8601String();

      // Days typed by hand are saved as this month's attendance.
      final manualAtt = [
        for (final l in ready)
          if (l.handDays || l.attendance == null)
            {
              'staff_id': l.staff['id'],
              'month': monthStr,
              'days_present': l.days,
              'days_absent': 0,
              'source': 'manual',
            },
      ];
      if (manualAtt.isNotEmpty) {
        await supabase
            .from('attendance_months')
            .upsert(manualAtt, onConflict: 'staff_id,month');
      }
      // Machine days changed while making salary: keep the machine number, note the change.
      final changedAtt = [
        for (final l in ready)
          if (!l.handDays &&
              l.attendance != null &&
              ((l.days ?? 0) - _n(l.attendance!['days_present'])).abs() > 0.001)
            {
              'staff_id': l.staff['id'],
              'month': monthStr,
              'days_present': l.days,
              'override_reason': 'Changed while making salary',
              'source': 'pdf',
            },
      ];
      if (changedAtt.isNotEmpty) {
        await supabase
            .from('attendance_months')
            .upsert(changedAtt, onConflict: 'staff_id,month');
      }

      await supabase.from('salary_slips').upsert([
        for (final l in ready)
          {
            'staff_id': l.staff['id'],
            'month': monthStr,
            'outlet_id': l.outletId,
            'monthly_salary': l.salary,
            'pay_type': l.isDaily ? 'daily' : 'monthly',
            'daily_rate': _r2(l.dailyRate),
            'actual_days': l.days,
            'paid_leave': l.paidLeave,
            'leave_before': l.leaveBefore,
            'leave_earned': l.leaveEarned,
            'leave_used': l.paidLeave,
            'leave_balance': l.leaveBalance,
            'days_worked': l.countedDays,
            'earned': l.earned,
            'additions': l.adjustment > 0 ? l.adjustment : 0,
            'deductions': l.adjustment < 0 ? -l.adjustment : 0,
            'payments_total': _r2(l.paymentsTotal),
            'previous_balance': l.previousBalance,
            'adjustment': l.adjustment,
            'adjustment_note':
                l.adjNoteCtrl.text.trim().isEmpty ? null : l.adjNoteCtrl.text.trim(),
            'closing_balance': l.closing,
            'net_payable': l.closing,
            'updated_at': now,
          },
      ], onConflict: 'staff_id,month');

      // Someone marked "left" who worked this month has rejoined.
      final back = [
        for (final l in ready)
          if (!l.active && (l.days ?? 0) > 0) l.staff['id'].toString(),
      ];
      if (back.isNotEmpty) {
        await supabase
            .from('staff')
            .update({'active': true, 'away_reason': null}).inFilter('id', back);
      }

      done = true;
      await _load(keepTyped: true);
    } on PostgrestException catch (e) {
      _snack('Save failed: ${e.message}');
    } catch (e) {
      _snack('Save failed: $e');
    }
    if (mounted) setState(() => _saving = false);
    return done;
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 5)));
  }

  // ---------------------------------------------------------
  // Make salary: one job per screen. Load the machine PDF if there is one;
  // anyone it doesn't cover is typed by hand; then check and save.
  // ---------------------------------------------------------
  static const _stepTitles = {
    'att': 'Attendance',
    'outlet': 'Choose outlet',
    'check': 'Make salary',
  };

  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    final present = list.where((l) => l.present).toList();
    final absent = list.where((l) => !l.present).toList();

    final steps = _steps;
    if (_jumpToCheck && !_loading) {
      _stepIdx = steps.length - 1;
      _jumpToCheck = false;
    }
    if (_stepIdx >= steps.length) _stepIdx = steps.length - 1;
    final key = steps[_stepIdx];
    final onCheck = key == 'check';
    // Phones / small screens: smaller top part, so the staff details get the space.
    final compact = MediaQuery.sizeOf(context).height < 900;

    return Scaffold(
      appBar: AppBar(
        title: Text('Salary · $_scopeName · ${DateFormat('MMM yyyy').format(_month)}'),
        actions: [
          if (onCheck && !_pickOutlet && widget.outletId == null)
            IconButton(
              tooltip: _listMode ? 'One by one' : 'List of everyone',
              icon: Icon(_listMode ? Icons.person_outline : Icons.view_list_outlined),
              onPressed: () => setState(() => _listMode = !_listMode),
            ),
          if (onCheck)
            IconButton(
              tooltip: 'Print salary sheet',
              icon: const Icon(Icons.print_outlined),
              onPressed: _loading || present.isEmpty ? null : () => _shareSheetPdf(present),
            ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : () => _load(keepTyped: true),
          ),
        ],
      ),
      floatingActionButton: _loading || !onCheck || !_listMode
          ? null
          : FloatingActionButton.extended(
              onPressed: _saving ? null : _saveAll,
              icon: _saving
                  ? const SizedBox(
                      width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.save_outlined),
              label: Text(_outletFilter == null ? 'Save all slips' : 'Save $_scopeName slips'),
            ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            children: [
              // month is already in the title bar: on small screens show it only on step 1
              if (!compact || key == 'att') Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Text('Salary for  '),
                  IconButton(
                    tooltip: 'Previous month',
                    icon: const Icon(Icons.chevron_left),
                    onPressed: _month.isAfter(_firstMonth) ? () => _changeMonth(-1) : null,
                  ),
                  Text(_monthFmt.format(_month),
                      style: Theme.of(context).textTheme.titleLarge),
                  IconButton(
                    tooltip: 'Next month',
                    icon: const Icon(Icons.chevron_right),
                    onPressed: () => _changeMonth(1),
                  ),
                ],
              ),
              compact ? _stepperSmall(steps) : _stepper(steps),
              const Divider(height: 1),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: SelectableText('Could not load: $_error'),
                            ),
                          )
                        : key == 'att'
                            ? _attendanceStep()
                            : key == 'outlet'
                                ? _outletStep()
                                : _listMode
                                    ? _checkStep(present, absent)
                                    : _oneByOne(present, absent),
              ),
              if (key == 'att') _bottomBar(steps),
            ],
          ),
        ),
      ),
    );
  }

  // ---- step indicator at the top (tap to jump) ----
  Widget _stepper(List<String> steps) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      child: Row(
        children: [
          for (var i = 0; i < steps.length; i++) ...[
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => setState(() => _stepIdx = i),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    children: [
                      CircleAvatar(
                        radius: 15,
                        backgroundColor: i == _stepIdx
                            ? Theme.of(context).colorScheme.primary
                            : i < _stepIdx
                                ? Colors.green
                                : Colors.grey.shade400,
                        child: i < _stepIdx
                            ? const Icon(Icons.check, size: 18, color: Colors.white)
                            : Text('${i + 1}', style: const TextStyle(color: Colors.white)),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _stepTitles[steps[i]]!,
                        style: TextStyle(
                          fontWeight: i == _stepIdx ? FontWeight.bold : FontWeight.normal,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (i < steps.length - 1)
              const SizedBox(width: 24, child: Divider(thickness: 2)),
          ],
        ],
      ),
    );
  }

  // small one-line step indicator for phones
  Widget _stepperSmall(List<String> steps) {
    return SizedBox(
      height: 40,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < steps.length; i++) ...[
            InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => setState(() => _stepIdx = i),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  CircleAvatar(
                    radius: 10,
                    backgroundColor: i == _stepIdx
                        ? Theme.of(context).colorScheme.primary
                        : i < _stepIdx
                            ? Colors.green
                            : Colors.grey.shade400,
                    child: i < _stepIdx
                        ? const Icon(Icons.check, size: 13, color: Colors.white)
                        : Text('${i + 1}', style: const TextStyle(color: Colors.white, fontSize: 11)),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _stepTitles[steps[i]]!,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: i == _stepIdx ? FontWeight.bold : FontWeight.normal,
                    ),
                  ),
                ]),
              ),
            ),
            if (i < steps.length - 1)
              const SizedBox(width: 14, child: Divider(thickness: 2)),
          ],
        ],
      ),
    );
  }

  Widget _bottomBar(List<String> steps) {
    final next = _stepTitles[steps[(_stepIdx + 1).clamp(0, steps.length - 1)]]!;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            if (_stepIdx > 0)
              OutlinedButton.icon(
                onPressed: () => setState(() {
                  _stepIdx--;
                  if (_pickOutlet) _outletFilter = null;
                }),
                icon: const Icon(Icons.arrow_back),
                label: const Text('Back'),
              ),
            const Spacer(),
            FilledButton.icon(
              onPressed: () => setState(() => _stepIdx++),
              icon: const Icon(Icons.arrow_forward),
              label: Text('Next: ${next.toLowerCase()}'),
            ),
          ],
        ),
      ),
    );
  }

  // ---- Screen 2: choose the outlet ----
  Widget _outletStep() {
    final cards = <Widget>[];
    for (final o in _outlets) {
      final id = o['id'].toString();
      final ls = _lines.where((l) => l.outletId == id && l.present).toList();
      final done = ls.where((l) => l.savedUpToDate).length;
      final all = ls.isNotEmpty && done == ls.length;
      cards.add(Card(
        child: ListTile(
          leading: Icon(all ? Icons.check_circle : Icons.storefront_outlined,
              color: all ? Colors.green : null, size: 30),
          title: Text(o['name'].toString(),
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
          subtitle: Text(ls.isEmpty
              ? 'No staff this month'
              : all
                  ? 'All ${ls.length} done ✓'
                  : '$done of ${ls.length} done'),
          trailing: const Icon(Icons.chevron_right),
          enabled: ls.isNotEmpty,
          onTap: () => setState(() {
            _outletFilter = id;
            _query = '';
            // start at the first person not done yet
            final order = [for (final g in _groups(_filtered.where((l) => l.present).toList())) ...g.value];
            final i = order.indexWhere((l) => !l.savedUpToDate);
            _cursor = i < 0 ? 0 : i;
            _stepIdx = 2;
          }),
        ),
      ));
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Choose an outlet', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Text('Then make salary one staff member at a time. '
            'Slips are saved to your Desktop: UJRAT Salary › ${_monthFmt.format(_month)}.',
            style: TextStyle(color: Colors.grey.shade700)),
        const SizedBox(height: 12),
        ...cards,
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () => setState(() => _stepIdx = 0),
            icon: const Icon(Icons.arrow_back),
            label: const Text('Back to attendance'),
          ),
        ),
      ],
    );
  }

  // ---- Screen 1: month + machine attendance ----
  Widget _attendanceStep() {
    final machine = _lines
        .where((l) => _inScope(l) && !l.handDays && l.attendance != null)
        .toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final changed = machine.where((l) => l.attendance!['override_reason'] != null).length;
    final loaded = _pdfCount > 0;
    final month = DateFormat('MMMM').format(_month);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: loaded ? Colors.green.shade50 : Colors.orange.shade50,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(loaded ? Icons.check_circle : Icons.fingerprint,
                        color: loaded ? Colors.green : Colors.orange, size: 32),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        loaded
                            ? 'Machine attendance loaded for $_pdfCount staff'
                                '${changed > 0 ? '  ($changed with changed days)' : ''}'
                            : 'Get the $month attendance from the biometric machine',
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(loaded
                    ? 'Machine staff are done. Anyone not in it is typed by hand next.'
                    : 'One tap fetches it from the machine website. '
                        'No machine data for some staff? Tap Next and type their days by hand.'),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    loaded
                        ? OutlinedButton.icon(
                            onPressed: () => _loadPdf(),
                            icon: const Icon(Icons.refresh),
                            label: const Text('Fetch again'),
                          )
                        : FilledButton.icon(
                            onPressed: () => _loadPdf(),
                            icon: const Icon(Icons.fingerprint),
                            label: const Text('Fetch from biometric'),
                          ),
                    TextButton(
                      onPressed: () => _loadPdf(usePdf: true),
                      child: const Text('Use PDF instead'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (machine.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text('Days from the machine',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Card(
            child: Column(
              children: [
                for (final l in machine)
                  ListTile(
                    dense: true,
                    title: Text('${l.name}  ·  ${l.outletName}'),
                    subtitle: l.attendance!['override_reason'] == null
                        ? null
                        : Text(
                            'Machine ${_days(_n(l.attendance!['pdf_days']))} → '
                            '${_days(l.days ?? 0)}: ${l.attendance!['override_reason']}',
                            style: const TextStyle(color: Colors.deepOrange),
                          ),
                    trailing: Text('${_days(l.days ?? 0)} days',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // ---- Screen 2: days typed by hand ----
  Widget _handDaysStep() {
    final manual = _lines.where((l) => _inScope(l) && _handCandidate(l)).toList();
    final left = manual.where((l) => !l.daysValid).length;
    final groups = _groups(manual);
    final scheme = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          manual.isEmpty
              ? 'No staff need days typed by hand.'
              : left == 0
                  ? 'All ${manual.length} done ✓'
                  : 'Type days worked for $left of ${manual.length} staff',
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
        ),
        const Text('No machine days for these staff this month. Type 0 for anyone who did not work.'),
        const SizedBox(height: 8),
        for (final g in groups) ...[
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4),
            child: Text(g.key,
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
          ),
          Card(
            child: Column(
              children: [
                for (final l in g.value)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(l.name, style: const TextStyle(fontSize: 15)),
                              if (l.salary <= 0) _fixLink(l, 'Salary missing: set it now'),
                            ],
                          ),
                        ),
                        SizedBox(
                          width: 84,
                          child: TextField(
                            controller: l.daysCtrl,
                            textAlign: TextAlign.center,
                            keyboardType:
                                const TextInputType.numberWithOptions(decimal: true),
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: 'days',
                              border: const OutlineInputBorder(),
                              enabledBorder: OutlineInputBorder(
                                borderSide: BorderSide(
                                  color: l.daysValid ? scheme.outline : Colors.orange,
                                  width: l.daysValid ? 1 : 2,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // ---- Screen 3 (default): one staff member at a time ----
  Widget _oneByOne(List<SlipLine> present, List<SlipLine> absent) {
    final order = [for (final g in _groups(present)) ...g.value];
    if (order.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('No one has days for this month yet.', textAlign: TextAlign.center),
        ),
      );
    }
    final savedCount = order.where((l) => l.savedUpToDate).length;
    if (_cursor > order.length) _cursor = order.length;

    // ---- finished ----
    if (_cursor == order.length) {
      return ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Icon(Icons.task_alt, size: 72,
              color: savedCount == order.length ? Colors.green : Colors.orange),
          const SizedBox(height: 12),
          Text(
            savedCount == order.length
                ? 'All ${order.length} salaries made ✓'
                : '$savedCount of ${order.length} salaries made',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          Text(
            '$_scopeName  ·  ${_monthFmt.format(_month)}'
            '${absent.isNotEmpty ? '\n${absent.length} not present this month (no slip, balance carried forward)' : ''}',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            runSpacing: 10,
            children: [
              OutlinedButton.icon(
                onPressed: () => setState(() => _cursor = 0),
                icon: const Icon(Icons.replay),
                label: const Text('Go through again'),
              ),
              if (Platform.isWindows)
                OutlinedButton.icon(
                  onPressed: () async {
                    final d = _lastFolder ?? await slipFolder(_month, _scopeName);
                    await openFolder(d);
                  },
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Open slips folder'),
                ),
              OutlinedButton.icon(
                onPressed: () => _shareSheetPdf(present),
                icon: const Icon(Icons.print_outlined),
                label: const Text('Print salary sheet'),
              ),
              if (_pickOutlet)
                FilledButton.icon(
                  onPressed: () => setState(() {
                    _outletFilter = null;
                    _stepIdx = 1;
                  }),
                  icon: const Icon(Icons.storefront_outlined),
                  label: const Text('Next outlet'),
                )
              else
                FilledButton.icon(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.home_outlined),
                  label: const Text('Back to dashboard'),
                ),
            ],
          ),
        ],
      );
    }

    final l = order[_cursor];
    final scheme = Theme.of(context).colorScheme;
    final problem = l.problem;

    Widget row(String a, String b, {bool bold = false, Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            Expanded(child: Text(a, style: TextStyle(color: color))),
            const SizedBox(width: 8),
            // long values (like absent dates) wrap on the right instead of squeezing the label
            Flexible(
              child: Text(b,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                      fontWeight: bold ? FontWeight.bold : null, color: color, fontSize: bold ? 16 : null)),
            ),
          ]),
        );
    Widget section(String t) => Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 4),
          child: Text(t, style: TextStyle(fontWeight: FontWeight.bold, color: scheme.primary)),
        );

    final pays = l.paymentsThisMonth;
    final close = l.closing;

    return Column(
      children: [
        // progress
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Previous',
                onPressed: _cursor > 0 ? () => setState(() => _cursor--) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: Column(
                  children: [
                    Text('Staff ${_cursor + 1} of ${order.length}  ·  ${l.outletName}',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      value: savedCount / order.length,
                      minHeight: 6,
                      borderRadius: BorderRadius.circular(3),
                    ),
                    const SizedBox(height: 2),
                    Text('$savedCount made', style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Next',
                onPressed: () => setState(() => _cursor++),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // who
                      Row(
                        children: [
                          StaffAvatar(
                            photoPath: l.staff['photo_path'] as String?,
                            name: l.name,
                            radius: 30,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(l.name,
                                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                                Text(
                                  '${l.outletName}  ·  ${l.isLocal ? 'Local' : 'Outer'}'
                                  '${l.manualDays ? '' : '  ·  Emp ${l.empcode}'}',
                                  style: TextStyle(color: Colors.grey.shade700),
                                ),
                              ],
                            ),
                          ),
                          if (l.savedUpToDate)
                            Chip(
                              avatar: const Icon(Icons.check, size: 16, color: Colors.green),
                              label: const Text('Made'),
                              backgroundColor: Colors.green.shade50,
                            ),
                        ],
                      ),
                      const Divider(height: 24),

                      // days
                      section('Days'),
                      Row(
                        children: [
                          const Expanded(child: Text('Days worked')),
                          SizedBox(
                            width: 84,
                            child: TextField(
                              controller: l.daysCtrl,
                              textAlign: TextAlign.center,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              onChanged: (_) => setState(() {}),
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: '?',
                                border: const OutlineInputBorder(),
                                enabledBorder: OutlineInputBorder(
                                  borderSide: BorderSide(
                                    color: l.daysValid ? scheme.outline : Colors.orange,
                                    width: l.daysValid ? 1 : 2,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (!l.handDays && l.attendance != null)
                        Text(
                          'From machine: ${_days(_n(l.attendance!['pdf_days'] ?? l.attendance!['days_present']))} days'
                          '${l.attendance!['override_reason'] != null ? '  (changed: ${l.attendance!['override_reason']})' : ''}',
                          style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                        ),
                      if (l.absentDays.isNotEmpty)
                        row('Absent (${l.absentDays.length})',
                            l.absentDays.map((d) => '$d').join(', ')),
                      if (l.paidLeave > 0) row('Paid leave (from leave account)', '+ ${_days(l.paidLeave)}'),
                      if (l.isLocal && l.newJoiner)
                        row('Paid leave', 'none (joined ${DateFormat('d MMM').format(l.joiningDate!)})'),
                      if (l.isLocal && !l.isDaily)
                        row('Leave account', '${_days(l.leaveBefore)} + ${_days(l.leaveEarned)} − ${_days(l.paidLeave)} = ${_days(l.leaveBalance)} left'),
                      row('Days counted', _days(l.countedDays), bold: true),

                      // salary
                      section('Salary'),
                      if (l.salary > 0 && l.isSplit) ...[
                        row('${_days(l.oldDays)} days × old ${rs(l.splitOld! / 30)} (before ${DateFormat('d MMM').format(l.splitDate!)})',
                            rs(_r2(l.splitOld! / 30 * l.oldDays))),
                        row('${_days(l.newDays)} days × new ${rs(l.salary / 30)} (from ${DateFormat('d MMM').format(l.splitDate!)})',
                            rs(_r2(l.salary / 30 * l.newDays))),
                        Row(
                          children: [
                            const Expanded(
                              child: Text('Days at the new salary (change if needed)',
                                  style: TextStyle(fontSize: 12.5)),
                            ),
                            SizedBox(
                              width: 76,
                              child: TextField(
                                controller: l.newDaysCtrl,
                                textAlign: TextAlign.center,
                                keyboardType:
                                    const TextInputType.numberWithOptions(decimal: true),
                                onChanged: (_) => setState(() {}),
                                decoration: InputDecoration(
                                  isDense: true,
                                  hintText: _days(l.newDaysDefault),
                                  border: const OutlineInputBorder(),
                                ),
                              ),
                            ),
                          ],
                        ),
                        row('Salary this month', rs(l.earned), bold: true),
                      ] else if (l.salary > 0)
                        row('${l.formula(l.countedDays)} days', rs(l.earned), bold: true)
                      else
                        Align(alignment: Alignment.centerLeft, child: _fixLink(l, 'Salary missing: set it now')),

                      // before
                      section('Before this month'),
                      row(
                        l.previousBalance < -0.005
                            ? 'Advance taken (staff owes)'
                            : l.previousBalance > 0.005
                                ? 'Salary pending (we owe)'
                                : 'Nothing pending',
                        l.previousBalance.abs() < 0.005 ? '-' : rs(l.previousBalance),
                        color: l.previousBalance < -0.005 ? Colors.red.shade700 : null,
                      ),

                      // payments
                      section('Payments this month'),
                      if (pays.isEmpty) const Text('No money taken this month'),
                      for (final p in pays)
                        row(
                          '${DateFormat('dd MMM').format(DateTime.parse('${p['paid_on']}'))}  ·  '
                          '${p['purpose'] ?? 'Salary'}'
                          '${(p['note'] ?? '').toString().trim().isEmpty ? '' : '  (${p['note']})'}',
                          '- ${rs(_n(p['amount']))}',
                        ),
                      if (pays.length > 1) row('Total taken', '- ${rs(l.paymentsTotal)}', bold: true),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: _saving ? null : () => _addPayment(l),
                          icon: const Icon(Icons.add),
                          label: const Text('Add payment'),
                        ),
                      ),

                      // adjustment
                      section('Deduction / addition (if any)'),
                      Row(
                        children: [
                          SegmentedButton<bool>(
                            segments: const [
                              ButtonSegment(value: false, label: Text('Deduction')),
                              ButtonSegment(value: true, label: Text('Addition')),
                            ],
                            selected: {l.adjIsAddition},
                            onSelectionChanged: (v) => setState(() => l.adjIsAddition = v.first),
                            style: ButtonStyle(
                              backgroundColor: WidgetStateProperty.resolveWith((st) =>
                                  st.contains(WidgetState.selected)
                                      ? (l.adjIsAddition ? _green : _red)
                                      : null),
                              foregroundColor: WidgetStateProperty.resolveWith((st) =>
                                  st.contains(WidgetState.selected) ? Colors.white : null),
                              iconColor: WidgetStateProperty.resolveWith((st) =>
                                  st.contains(WidgetState.selected) ? Colors.white : null),
                            ),
                          ),
                          const SizedBox(width: 10),
                          SizedBox(
                            width: 110,
                            child: TextField(
                              controller: l.adjCtrl,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              onChanged: (_) => setState(() {}),
                              decoration: InputDecoration(
                                isDense: true,
                                prefixText: '$cur ',
                                hintText: '0',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: l.adjNoteCtrl,
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Reason (shows on the slip)',
                          border: OutlineInputBorder(),
                        ),
                      ),

                      // result
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: close < -0.005 ? Colors.red.shade50 : Colors.green.shade50,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('After this month', style: TextStyle(color: Colors.grey.shade700)),
                            Text(
                              close > 0.005
                                  ? 'We will pay ${rs(close)}'
                                  : close < -0.005
                                      ? 'Staff still owes ${rs(close)} (advance)'
                                      : 'All clear: nothing pending',
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.bold,
                                color: close < -0.005 ? Colors.red.shade800 : Colors.green.shade800,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),

        // actions
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
            // small tools on one line (fits phones), big Save button below, full width
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                TextButton(
                  onPressed: _cursor == 0 ? null : () => setState(() => _cursor--),
                  child: const Text('Back'),
                ),
                TextButton(
                  onPressed: () => setState(() => _cursor++),
                  child: const Text('Skip'),
                ),
                PopupMenuButton<SlipSaveMode>(
                  tooltip: 'Slip language',
                  initialValue: slipSaveMode,
                  onSelected: (v) => setState(() => slipSaveMode = v),
                  itemBuilder: (_) => [
                    for (final m in slipSaveModes)
                      PopupMenuItem(value: m, child: Text(slipSaveModeLabel(m))),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.translate, size: 18),
                      const SizedBox(width: 4),
                      Text(slipSaveModeLabel(slipSaveMode),
                          style: const TextStyle(fontSize: 12.5)),
                      const Icon(Icons.arrow_drop_down, size: 18),
                    ]),
                  ),
                ),
                IconButton(
                  tooltip: 'Preview slip',
                  onPressed: problem != null ? null : () => _shareSlipPdf(l),
                  icon: const Icon(Icons.visibility_outlined),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                    ),
                    onPressed: problem != null || _saving ? null : () => _saveAndSlip(l),
                    icon: _saving
                        ? const SizedBox(
                            width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.check),
                    label: Text(problem ?? 'Save salary & slip → Next',
                        textAlign: TextAlign.center),
                  ),
            ),
            ]),
          ),
        ),
      ],
    );
  }

  // ---- Screen 3: check and save ----
  Widget _checkStep(List<SlipLine> present, List<SlipLine> absent) {
    return Column(
      children: [
        SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            children: [
              _chip('All outlets', null),
              for (final o in _outlets) _chip(o['name'].toString(), o['id'] as String),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: TextField(
            autofocus: widget.focusSearch,
            onChanged: (v) => setState(() {
              _query = v;
              if (v.trim().isNotEmpty) _showAbsent = true;
            }),
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Find a staff member by name or Empcode',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ),
        Expanded(child: _body(present, absent)),
      ],
    );
  }

  Widget _chip(String label, String? id) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: ChoiceChip(
          label: Text(label),
          selected: _outletFilter == id,
          onSelected: (_) => setState(() => _outletFilter = id),
        ),
      );

  Widget _body(List<SlipLine> present, List<SlipLine> absent) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SelectableText('Could not load: $_error'),
        ),
      );
    }
    final groups = _groups(present);
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 110),
      children: [
        if (present.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'No one has days for this month yet.\n'
              'Import the attendance PDF first, or type days for manual staff.',
              textAlign: TextAlign.center,
            ),
          ),
        for (final g in groups) ...[
          _outletHeader(g.key, g.value),
          for (final l in g.value) _lineCard(l),
          const SizedBox(height: 8),
        ],
        if (absent.isNotEmpty)
          Card(
            child: ExpansionTile(
              key: ValueKey('absent-${_query.trim().isNotEmpty}'),
              initiallyExpanded: _showAbsent,
              onExpansionChanged: (v) => _showAbsent = v,
              title: Text('Not present this month (${absent.length})'),
              subtitle: const Text('No slip. Balance carries forward.'),
              children: [for (final l in absent) _absentTile(l)],
            ),
          ),
      ],
    );
  }

  // ---------------------------------------------------------
  // The 3 steps of making salary
  // ---------------------------------------------------------
  Future<void> _loadPdf({bool usePdf = false}) async {
    final msg = await Navigator.push<String>(
      context,
      MaterialPageRoute(
          builder: (_) => AttendanceImportPage(expectedMonth: _month, autoFetch: !usePdf)),
    );
    if (msg != null && mounted) {
      _snack(msg);
      await _load(keepTyped: true);
      if (mounted) setState(() => _stepIdx = 1); // on to choose outlet (or make salary)
    }
  }

  Widget _outletHeader(String name, List<SlipLine> lines) {
    final earned = lines.fold(0.0, (a, l) => a + l.earned);
    final paid = lines.fold(0.0, (a, l) => a + l.paymentsTotal);
    final due = lines.fold(0.0, (a, l) => a + (l.closing > 0 ? l.closing : 0));
    final adv = lines.fold(0.0, (a, l) => a + (l.closing < 0 ? -l.closing : 0));
    return Container(
      margin: const EdgeInsets.only(top: 8, bottom: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$name  ·  ${lines.length} staff',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 4),
          Text('Earned ${rs(earned)}  ·  Paid ${rs(paid)}  ·  '
              'Due ${rs(due)}  ·  Advance ${rs(adv)}'),
        ],
      ),
    );
  }

  Widget _lineCard(SlipLine l) {
    final problem = l.problem;
    final scheme = Theme.of(context).colorScheme;
    final status = problem != null
        ? ('Not ready', Colors.orange)
        : l.saved == null
            ? ('Not saved', Colors.blueGrey)
            : l.savedUpToDate
                ? ('Saved', Colors.green)
                : ('Changed, save again', Colors.deepOrange);
    final paid = [
      for (final k in _purposes)
        if (l.paidByPurpose[k] != null) '$k ${rs(l.paidByPurpose[k]!)}',
    ];
    return Card(
      shape: problem != null
          ? RoundedRectangleBorder(
              side: const BorderSide(color: Colors.orange, width: 1.5),
              borderRadius: BorderRadius.circular(12),
            )
          : null,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openDetail(l),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${l.name}  ·  ${l.isLocal ? 'Local' : 'Outer'}  ·  '
                      '${l.handDays ? 'Days by hand' : 'Emp ${l.empcode}'}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  Text(status.$1,
                      style: TextStyle(color: status.$2, fontWeight: FontWeight.w600)),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const Text('Worked  '),
                  SizedBox(
                    width: 70,
                    child: TextField(
                      controller: l.daysCtrl,
                      enabled: l.handDays || l.attendance == null,
                      textAlign: TextAlign.center,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        isDense: true,
                        border: const OutlineInputBorder(),
                        hintText: '?',
                        enabledBorder: OutlineInputBorder(
                          borderSide: BorderSide(
                            color: l.daysValid ? scheme.outline : Colors.orange,
                            width: l.daysValid ? 1 : 2,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: l.salary > 0
                        ? Text(
                            '${l.paidLeave > 0 ? '+ ${_days(l.paidLeave)} paid leave = ${_days(l.countedDays)} days  ·  ' : ''}'
                            '${l.isSplit ? 'Increment from ${DateFormat('d MMM').format(l.splitDate!)}: ${_days(l.oldDays)} d old + ${_days(l.newDays)} d new = ${rs(l.earned)}' : '${l.formula(l.countedDays)} = ${rs(l.earned)}'}',
                          )
                        : Align(
                            alignment: Alignment.centerLeft,
                            child: _fixLink(l, 'Salary missing: set it now'),
                          ),
                  ),
                ],
              ),
              if (l.isLocal && l.newJoiner)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Joined ${DateFormat('d MMM').format(l.joiningDate!)}: no paid leave this month',
                    style: const TextStyle(fontSize: 12.5, color: Colors.blueGrey),
                  ),
                ),
              if (l.attendance?['override_reason'] != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'PDF ${_days(_n(l.attendance!['pdf_days']))} days, changed: '
                    '${l.attendance!['override_reason']}',
                    style: const TextStyle(fontSize: 12.5, color: Colors.deepOrange),
                  ),
                ),
              const SizedBox(height: 6),
              Text('Previous: ${balanceLabel(l.previousBalance)}'
                  '${paid.isEmpty ? '' : '  ·  Paid: ${paid.join(', ')}'}'
                  '${l.adjustment == 0 ? '' : '  ·  ${l.adjustment > 0 ? 'Added +' : 'Cut -'}${rs(l.adjustment)}'}'),
              const SizedBox(height: 4),
              Row(
                children: [
                  if (problem != null)
                    Expanded(
                      child: l.salary <= 0
                          ? Align(
                              alignment: Alignment.centerLeft,
                              child: _fixLink(l, 'Set salary in Staff'),
                            )
                          : Text(problem, style: const TextStyle(color: Colors.orange)),
                    )
                  else
                    const Spacer(),
                  Text(
                    'Closing: ${balanceLabel(l.closing)}',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: l.closing < 0 ? Colors.red.shade700 : null,
                    ),
                  ),
                ],
              ),
              if (l.unsavedEarlierMonth)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(
                    'Worked in an earlier month that has no saved slip. '
                    'Save that month first so the balance is right.',
                    style: TextStyle(fontSize: 12.5, color: Colors.red),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Orange link that opens this person's Edit staff form right here.
  Widget _fixLink(SlipLine l, String label) => TextButton.icon(
        style: TextButton.styleFrom(
          foregroundColor: Colors.deepOrange,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          visualDensity: VisualDensity.compact,
        ),
        onPressed: () async {
          final saved = await openStaffEditor(context, l.staff);
          if (saved && mounted) await _load(keepTyped: true);
        },
        icon: const Icon(Icons.edit, size: 16),
        label: Text(label, style: const TextStyle(decoration: TextDecoration.underline)),
      );

  Widget _absentTile(SlipLine l) {
    final paid = l.paymentsTotal;
    return ListTile(
      dense: true,
      title: Text('${l.name}  ·  ${l.outletName}${l.active ? '' : '  ·  Left'}'),
      subtitle: Text(
        '${paid > 0 ? '${rs(paid)} paid, no days  ·  ' : ''}'
        'Balance now: ${balanceLabel(l.closing)}',
        style: TextStyle(color: paid > 0 ? Colors.deepOrange : null),
      ),
      trailing: TextButton(
        onPressed: () => setState(() {
          l.forceInclude = true;
          if (l.days == null) l.daysCtrl.text = '';
        }),
        child: const Text('Make slip'),
      ),
    );
  }

  // ---------------------------------------------------------
  // Detail: adjustment + slip PDF
  // ---------------------------------------------------------
  Future<void> _openDetail(SlipLine l) async {
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setD) {
          void refresh() {
            setD(() {});
            setState(() {});
          }

          Widget row(String a, String b, {bool bold = false, Color? color}) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  Expanded(child: Text(a, style: TextStyle(color: color))),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(b,
                        textAlign: TextAlign.right,
                        style: TextStyle(
                            fontWeight: bold ? FontWeight.bold : null, color: color)),
                  ),
                ]),
              );

          return AlertDialog(
            title: Text(l.name),
            content: SizedBox(
              width: 400,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('${l.outletName}  ·  ${_monthFmt.format(_month)}'),
                    const Divider(),
                    row('Previous balance', balanceLabel(l.previousBalance)),
                    row('Days worked', _days(l.days ?? 0)),
                    if (l.absentDays.isNotEmpty)
                      row('Absent (${l.absentDays.length})', l.absentDays.map((d) => '$d').join(', ')),
                    if (l.paidLeave > 0) row('Paid leave (from leave account)', '+ ${_days(l.paidLeave)}'),
                    if (l.isLocal && l.newJoiner)
                      row('Paid leave (joined ${DateFormat('d MMM').format(l.joiningDate!)})',
                          'none this month'),
                    if (l.isLocal && !l.isDaily)
                      row('Leaves left in account', _days(l.leaveBalance)),
                    row('Days counted for salary', _days(l.countedDays), bold: true),
                    const Divider(),
                    row('Salary ${l.formula(l.countedDays)} days',
                        '+ ${rs(l.earned)}'),
                    for (final k in _purposes)
                      if (l.paidByPurpose[k] != null)
                        row('Paid: $k', '- ${rs(l.paidByPurpose[k]!)}'),
                    if (l.adjustment != 0)
                      row(l.adjustment > 0 ? 'Addition' : 'Deduction',
                          '${l.adjustment > 0 ? '+' : '-'} ${rs(l.adjustment)}',
                          color: l.adjustment > 0 ? _green : _red),
                    const Divider(),
                    row('Closing balance', balanceLabel(l.closing), bold: true),
                    const SizedBox(height: 16),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                          value: false,
                          icon: Icon(Icons.remove_circle_outline),
                          label: Text('Deduction'),
                        ),
                        ButtonSegment(
                          value: true,
                          icon: Icon(Icons.add_circle_outline),
                          label: Text('Addition'),
                        ),
                      ],
                      selected: {l.adjIsAddition},
                      onSelectionChanged: (v) {
                        l.adjIsAddition = v.first;
                        refresh();
                      },
                      style: ButtonStyle(
                        backgroundColor: WidgetStateProperty.resolveWith((s) =>
                            s.contains(WidgetState.selected)
                                ? (l.adjIsAddition ? _green : _red)
                                : null),
                        foregroundColor: WidgetStateProperty.resolveWith((s) =>
                            s.contains(WidgetState.selected) ? Colors.white : null),
                        iconColor: WidgetStateProperty.resolveWith((s) =>
                            s.contains(WidgetState.selected) ? Colors.white : null),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: l.adjCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => refresh(),
                      decoration: InputDecoration(
                        labelText: l.adjIsAddition
                            ? 'Amount to add to salary'
                            : 'Amount to cut from salary',
                        labelStyle: TextStyle(color: l.adjIsAddition ? _green : _red),
                        prefixStyle: TextStyle(color: l.adjIsAddition ? _green : _red),
                        enabledBorder: OutlineInputBorder(
                          borderSide: BorderSide(
                              color: l.adjIsAddition ? _green : _red, width: 1.5),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderSide: BorderSide(
                              color: l.adjIsAddition ? _green : _red, width: 2),
                        ),
                        helperText: 'Type the amount only, no minus sign',
                        prefixText: '$cur ',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: l.adjNoteCtrl,
                      onChanged: (_) => refresh(),
                      decoration: const InputDecoration(
                        labelText: 'Reason (shows on the slip)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (l.forceInclude && (l.attendance == null || _n(l.attendance!['days_present']) == 0))
                      TextButton(
                        onPressed: () {
                          l.forceInclude = false;
                          Navigator.pop(c);
                          setState(() {});
                        },
                        child: const Text('Remove from this month (no slip)'),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton.icon(
                onPressed: l.problem != null ? null : () => _shareSlipPdf(l),
                icon: const Icon(Icons.receipt_long_outlined),
                label: const Text('Slip (English / हिंदी)'),
              ),
              FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done')),
            ],
          );
        },
      ),
    );
  }

  // ---------------------------------------------------------
  // PDFs ("Rs" is used because the built-in PDF font has no ₹ sign)
  // ---------------------------------------------------------
  String _p(double v) => '$pdfCur${_fmtNum(v.abs())}';
  String _pBal(double b) =>
      b.abs() < 0.005 ? 'Settled' : (b > 0 ? 'Due ${_p(b)}' : 'Advance ${_p(b)}');

  Future<void> _shareSlipPdf(SlipLine l) async {
    final data = await _slipData(l);
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => SlipPreviewPage(data: data)),
    );
  }

  Future<SlipData> _slipData(SlipLine l) async {
    final photo = await loadStaffPhoto(l.staff['photo_path'] as String?);
    final att = l.attendance;
    return SlipData(
      month: _month,
      name: l.name,
      outlet: l.outletName,
      isLocal: l.isLocal && !l.isDaily, // daily-wage staff have no paid leave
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
      machineDays: att == null || att['pdf_days'] == null ? null : _n(att['pdf_days']),
      changeReason: att?['override_reason']?.toString(),
      previousBalance: l.previousBalance,
      payments: [
        for (final p in l.paymentsThisMonth)
          SlipPayment(
            DateTime.parse(p['paid_on'].toString()),
            _n(p['amount']),
            _purposes.contains(p['purpose']) ? p['purpose'] as String : 'Other',
            (p['note'] ?? '').toString(),
          ),
      ],
      adjustment: l.adjustment,
      adjustmentNote: l.adjNoteCtrl.text.trim(),
      photo: photo,
    );
  }

  /// Add a payment for this person (dated inside the salary month) and refresh.
  Future<void> _addPayment(SlipLine l) async {
    final now = DateTime.now();
    final last = DateTime(_month.year, _month.month + 1, 0);
    final date = now.isAfter(last) ? last : (now.isBefore(_month) ? _month : now);
    final saved = await openAddPayment(context, staff: l.staff, date: date);
    if (saved && mounted) await _load(keepTyped: true);
  }

  /// Saves one person's salary, then saves the slip PDF(s) in the month folder.
  Future<void> _saveAndSlip(SlipLine l) async {
    final data = await _slipData(l); // read everything before the screen reloads
    if (!mounted) return;
    if (!await _saveLines([l]) || !mounted) return;
    try {
      final dir = await saveSlipFiles(context, data);
      _lastFolder = dir;
      _snack('${l.name}: salary saved · slip in ${dir.path}');
    } catch (e) {
      _snack('${l.name}: salary saved, but the slip file could not be saved: $e');
    }
    if (mounted) setState(() => _cursor++);
  }

  Future<void> _shareSheetPdf(List<SlipLine> present) async {
    final doc = pw.Document();
    final groups = _groups(present);
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(24),
      build: (_) => [
        pw.Text('Salary sheet  ·  ${_monthFmt.format(_month)}',
            style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 8),
        for (final g in groups) ...[
          pw.SizedBox(height: 10),
          pw.Text(g.key, style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          pw.TableHelper.fromTextArray(
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
            cellStyle: const pw.TextStyle(fontSize: 9),
            cellAlignments: {for (var i = 3; i < 11; i++) i: pw.Alignment.centerRight},
            headers: ['Name', 'Type', 'Emp', 'Salary', 'Worked', 'Leave', 'Counted', 'Before', 'Earned', 'Taken', 'Adj', 'After'],
            data: [
              for (final l in g.value)
                [
                  l.name,
                  l.isLocal ? 'Local' : 'Outer',
                  l.manualDays ? '-' : l.empcode,
                  _fmtNum(l.salary),
                  _days(l.days ?? 0),
                  l.paidLeave == 0 ? '' : _days(l.paidLeave),
                  _days(l.countedDays),
                  _pBal(l.previousBalance),
                  _fmtNum(l.earned),
                  _fmtNum(l.paymentsTotal),
                  l.adjustment == 0 ? '' : _fmtNum(l.adjustment),
                  _pBal(l.closing),
                ],
            ],
          ),
        ],
      ],
    ));
    final bytes = await doc.save();
    if (!mounted) return;
    openReport(
      context,
      title: 'Salary sheet - ${_monthFmt.format(_month)}',
      fileName: 'Salary_sheet_${DateFormat('MMM_yyyy').format(_month)}.pdf',
      build: () async => bytes,
    );
  }
}
