import 'package:intl/intl.dart';

import 'config.dart';
import 'salary_page.dart' show SlipLine;

// =========================================================
// All salary numbers for one month (same rules as the old Salary screen):
//   Days counted    = Days worked + paid leave (Local staff, from the leave account)
//   Earned          = Monthly salary / 30 x Days counted (daily wage x days for daily staff)
//   Closing balance = Previous balance + Earned - Payments this month + Extra/cut
// Used by the new one-staff-at-a-time Salary screen.
// =========================================================

final _db = DateFormat('yyyy-MM-dd');
final _monthFmt = DateFormat('MMMM yyyy');
const _purposes = ['Salary', 'Phone', 'Medical', 'Staff commission', 'Other'];

double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
double _r2(double v) => (v * 100).roundToDouble() / 100;
String _days(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();
String _plain(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);
DateTime _monthOf(dynamic v) {
  final d = DateTime.tryParse('${v ?? ''}') ?? DateTime(1900);
  return DateTime(d.year, d.month);
}

/// Note written on the payment made when a salary is marked as paid.
String salaryPaidNote(DateTime month) => 'Salary for ${_monthFmt.format(month)}';

class SalaryBook {
  DateTime month;
  SalaryBook(this.month);

  List<Map<String, dynamic>> outlets = [];
  List<SlipLine> lines = [];

  /// staff id -> days counted in the previous month's slip (to spot big changes)
  final Map<String, double> lastMonthDays = {};

  /// staff id -> salary changes (increments), oldest first
  final Map<String, List<Map<String, dynamic>>> changesBy = {};

  /// staff id -> the payment that paid this month's salary ("Salary for November 2026")
  final Map<String, Map<String, dynamic>> salaryPaid = {};

  /// staff id -> month of the last saved salary before this month (where the
  /// previous balance comes from). Missing = it comes from the opening balance.
  final Map<String, DateTime> earlierSlipMonth = {};

  /// Loads everything for [month]. [keep]: lines currently on screen, so days or
  /// extras typed (not saved yet) survive a reload.
  Future<void> load({Map<String, SlipLine>? keep}) async {
    final monthStr = _db.format(month);
    final endStr = _db.format(DateTime(month.year, month.month + 1));

    Future<List> safe(Future<List> f) => f.then<List>((v) => v, onError: (_) => []);
    final res = await Future.wait<dynamic>([
      supabase.from('outlets').select().order('sort_order'),
      supabase.from('staff').select().order('name'),
      supabase.from('attendance_months').select().lte('month', monthStr),
      supabase
          .from('payments')
          .select('id, staff_id, amount, paid_on, purpose, note, payment_type')
          .lt('paid_on', endStr),
      supabase.from('salary_slips').select().lte('month', monthStr),
      safe(supabase
          .from('salary_changes')
          .select('staff_id, effective_month, effective_date, old_salary, new_salary, created_at, arrears')
          .order('created_at')),
      safe(supabase.from('adjustments').select('staff_id, amount, note, kind').eq('month', monthStr)),
      safe(supabase
          .from('payments')
          .select('id, staff_id, amount, paid_on, payment_type, note')
          .ilike('note', '${salaryPaidNote(month)}%')),
    ]);
    final staff = res[1] as List;
    final att = res[2] as List;
    final pays = res[3] as List;
    final slips = res[4] as List;
    final List changes = res[5] as List;
    final List extras = res[6] as List;
    final List paidRows = res[7] as List;

    changesBy.clear();
    for (final c in changes) {
      changesBy.putIfAbsent(c['staff_id'].toString(), () => []).add(Map<String, dynamic>.from(c));
    }
    final extraBy = <String, List<Map<String, dynamic>>>{};
    for (final x in extras) {
      extraBy.putIfAbsent(x['staff_id'].toString(), () => []).add(Map<String, dynamic>.from(x));
    }
    salaryPaid.clear();
    for (final p in paidRows) {
      salaryPaid[p['staff_id'].toString()] = Map<String, dynamic>.from(p);
    }

    outlets = List<Map<String, dynamic>>.from(res[0] as List);
    final outletName = {for (final o in outlets) o['id']: o['name'].toString()};

    final attBy = <String, List<Map<String, dynamic>>>{};
    for (final a in att) {
      attBy.putIfAbsent(a['staff_id'].toString(), () => []).add(Map<String, dynamic>.from(a));
    }
    final payBy = <String, List<Map<String, dynamic>>>{};
    for (final p in pays) {
      payBy.putIfAbsent(p['staff_id'].toString(), () => []).add(Map<String, dynamic>.from(p));
    }
    final slipBy = <String, List<Map<String, dynamic>>>{};
    for (final s in slips) {
      slipBy.putIfAbsent(s['staff_id'].toString(), () => []).add(Map<String, dynamic>.from(s));
    }

    lastMonthDays.clear();
    earlierSlipMonth.clear();
    final prevMonth = DateTime(month.year, month.month - 1);
    final out = <SlipLine>[];
    for (final s0 in staff) {
      final s = Map<String, dynamic>.from(s0);
      final id = s['id'].toString();
      final opening = s['opening_month'] == null ? null : _monthOf(s['opening_month']);
      if (opening != null && opening.isAfter(month)) continue; // starts later

      final mySlips = slipBy[id] ?? [];
      final myAtt = attBy[id] ?? [];
      final myPays = payBy[id] ?? [];

      for (final sl in mySlips) {
        if (_monthOf(sl['month']) == prevMonth) lastMonthDays[id] = _n(sl['days_worked']);
      }

      // ---- previous balance: last saved slip before this month, else opening balance ----
      Map<String, dynamic>? lastSlip;
      for (final sl in mySlips) {
        final m = _monthOf(sl['month']);
        if (!m.isBefore(month)) continue;
        if (lastSlip == null || m.isAfter(_monthOf(lastSlip['month']))) lastSlip = sl;
      }
      double base;
      DateTime from;
      if (lastSlip != null) {
        base = _n(lastSlip['closing_balance'] ?? lastSlip['net_payable']);
        final m = _monthOf(lastSlip['month']);
        from = DateTime(m.year, m.month + 1);
        earlierSlipMonth[id] = m;
      } else {
        base = _n(s['opening_balance']);
        from = opening ?? DateTime(1900);
      }
      double paidBetween = 0;
      for (final p in myPays) {
        final d = DateTime.tryParse(p['paid_on'].toString());
        if (d == null) continue;
        if (!d.isBefore(from) && d.isBefore(month)) paidBetween += _n(p['amount']);
      }
      final previous = _r2(base - paidBetween);

      final gap = myAtt.any((a) {
        final m = _monthOf(a['month']);
        return !m.isBefore(from) && m.isBefore(month) && _n(a['days_present']) > 0;
      });

      // ---- this month ----
      final byPurpose = <String, double>{};
      final thisMonthPays = <Map<String, dynamic>>[];
      for (final p in myPays) {
        final d = DateTime.tryParse(p['paid_on'].toString());
        if (d == null || d.isBefore(month)) continue;
        thisMonthPays.add(p);
        final k = _purposes.contains(p['purpose']) ? p['purpose'] as String : 'Other';
        byPurpose[k] = (byPurpose[k] ?? 0) + _n(p['amount']);
      }
      Map<String, dynamic>? thisAtt;
      for (final a in myAtt) {
        if (_monthOf(a['month']) == month) thisAtt = a;
      }
      Map<String, dynamic>? saved;
      for (final sl in mySlips) {
        if (_monthOf(sl['month']) == month) saved = sl;
      }

      final manual = (s['empcode'] ?? '').toString().trim().isEmpty;
      final hand = thisAtt == null || thisAtt['source'] != 'pdf';
      final daysText = thisAtt == null ? '' : _days(_n(thisAtt['days_present']));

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
        daysInMonth: DateTime(month.year, month.month + 1, 0).day,
        month: month,
        saved: saved,
        attendance: thisAtt,
        unsavedEarlierMonth: gap,
        daysText: daysText,
        adjText: saved == null || _n(saved['adjustment']) == 0 ? '' : _plain(_n(saved['adjustment']).abs()),
        adjNote: (saved?['adjustment_note'] ?? '').toString(),
      );
      if (saved != null && _n(saved['adjustment']) > 0) line.adjIsAddition = true;
      Map<String, dynamic>? leaveSlip;
      for (final sl in mySlips) {
        final m = _monthOf(sl['month']);
        if (m.isBefore(month) && (leaveSlip == null || m.isAfter(_monthOf(leaveSlip['month'])))) {
          leaveSlip = sl;
        }
      }
      line.leaveBefore = leaveSlip == null ? 0 : _n(leaveSlip['leave_balance']);
      if (saved != null && (thisAtt == null || !hasDays)) line.forceInclude = true;

      // salary for this month: before a later increment starts, the old salary applies
      final myChanges = changesBy[id] ?? [];
      Map<String, dynamic>? later;
      for (final c in myChanges) {
        final eff = _monthOf(c['effective_month']);
        if (eff.isAfter(month) && (later == null || eff.isBefore(_monthOf(later['effective_month'])))) {
          later = c;
        }
      }
      if (later != null) line.salaryOverride = _n(later['old_salary']);
      final savedAt = DateTime.tryParse('${saved?['updated_at'] ?? saved?['created_at'] ?? ''}');
      final madeBefore = saved != null &&
          myChanges.any((c) =>
              !_monthOf(c['effective_month']).isAfter(month) &&
              (savedAt == null || (DateTime.tryParse('${c['created_at']}') ?? DateTime(2100)).isAfter(savedAt)));
      if (madeBefore) {
        line.salaryOverride = _n(saved['monthly_salary']);
      } else {
        for (final c in myChanges) {
          final d = DateTime.tryParse('${c['effective_date'] ?? ''}');
          if (d != null && d.year == month.year && d.month == month.month && d.day > 1) {
            line.splitOld = _n(c['old_salary']);
            line.splitDate = d;
          }
        }
      }
      // additions waiting for this month (e.g. increment arrears)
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
      out.add(line);
    }

    // put back what was typed on screen before the reload
    if (keep != null) {
      for (final l in out) {
        final old = keep[l.staff['id'].toString()];
        if (old == null) continue;
        if (old.daysCtrl.text.trim() != old.originalDays.trim()) l.daysCtrl.text = old.daysCtrl.text;
        if (l.saved == null) {
          l.adjCtrl.text = old.adjCtrl.text;
          l.adjNoteCtrl.text = old.adjNoteCtrl.text;
          l.adjIsAddition = old.adjIsAddition;
        }
        l.newDaysCtrl.text = old.newDaysCtrl.text;
        l.forceInclude = old.forceInclude;
      }
    }
    for (final l in lines) {
      l.dispose();
    }
    lines = out;
  }

  /// Saves these salaries (and days typed or changed). Throws on error.
  Future<void> save(List<SlipLine> ready) async {
    final monthStr = _db.format(month);
    final now = DateTime.now().toUtc().toIso8601String();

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
      await supabase.from('attendance_months').upsert(manualAtt, onConflict: 'staff_id,month');
    }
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
      await supabase.from('attendance_months').upsert(changedAtt, onConflict: 'staff_id,month');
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
          'adjustment_note': l.adjNoteCtrl.text.trim().isEmpty ? null : l.adjNoteCtrl.text.trim(),
          'closing_balance': l.closing,
          'net_payable': l.closing,
          'updated_at': now,
        },
    ], onConflict: 'staff_id,month');

    final back = [
      for (final l in ready)
        if (!l.active && (l.days ?? 0) > 0) l.staff['id'].toString(),
    ];
    if (back.isNotEmpty) {
      await supabase.from('staff').update({'active': true, 'away_reason': null}).inFilter('id', back);
    }
  }

  /// Removes this month's salary of one person (no slip this month).
  Future<void> removeSlip(SlipLine l) async {
    await supabase
        .from('salary_slips')
        .delete()
        .eq('staff_id', l.staff['id'])
        .eq('month', _db.format(month));
  }
}
