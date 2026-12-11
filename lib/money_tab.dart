import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';

import 'config.dart';
import 'payments_page.dart' show openEditPayment;
import 'ui.dart';

// =========================================================
// Money tab: what was given to staff, month by month. Every entry has ✎.
// =========================================================
const _purposes = ['Salary', 'Phone', 'Medical', 'Staff commission', 'Other'];
String purposeLabel(String p) => switch (p) {
      'Salary' => 'Advance',
      'Staff commission' => 'Commission',
      _ => p,
    };

/// Small settings kept on this device.
class MoneyPrefs {
  static int limitPct = 50; // warn when advances go over this % of monthly salary
  static bool _loaded = false;

  static Future<File> _file() async => File('${(await getApplicationSupportDirectory()).path}/ujrat_prefs.json');

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _file();
      if (await f.exists()) {
        final m = jsonDecode(await f.readAsString());
        if (m is Map && m['advance_limit_pct'] is num) limitPct = (m['advance_limit_pct'] as num).toInt();
      }
    } catch (_) {}
  }

  static Future<void> save() async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode({'advance_limit_pct': limitPct}));
    } catch (_) {}
  }
}

class MoneyTab extends StatefulWidget {
  const MoneyTab({super.key});

  @override
  State<MoneyTab> createState() => MoneyTabState();
}

class MoneyTabState extends State<MoneyTab> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  List<Map<String, dynamic>> _pays = [];
  Map<String, String> _outletName = {};
  bool _loading = true;
  String? _error;
  String? _justSaved;

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    setState(() {
      _loading = _pays.isEmpty;
      _error = null;
    });
    try {
      final start = dbDate.format(_month);
      final end = dbDate.format(DateTime(_month.year, _month.month + 1));
      final res = await Future.wait<dynamic>([
        supabase
            .from('payments')
            .select('*, staff(id, name, outlet_id, monthly_salary, pay_type, active)')
            .gte('paid_on', start)
            .lt('paid_on', end)
            .order('paid_on', ascending: false)
            .order('created_at', ascending: false),
        supabase.from('outlets').select('id, name'),
      ]);
      _pays = List<Map<String, dynamic>>.from(res[0] as List);
      _outletName = {for (final o in res[1] as List) '${o['id']}': '${o['name']}'};
    } catch (e) {
      _error = 'Could not load: $e';
    }
    if (mounted) setState(() => _loading = false);
  }

  void _changeMonth(int d) {
    final m = DateTime(_month.year, _month.month + d);
    final now = DateTime.now();
    if (m.isAfter(DateTime(now.year, now.month))) return;
    setState(() {
      _month = m;
      _justSaved = null;
      _pays = [];
    });
    reload();
  }

  Future<void> give() async {
    final r = await openGiveMoney(context);
    if (r && mounted) {
      setState(() {
        _month = DateTime(DateTime.now().year, DateTime.now().month);
        _justSaved = 'Saved ✓ It comes off this month\'s salary.';
      });
      reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final isThis = _month.year == now.year && _month.month == now.month;
    final total = _pays.fold(0.0, (a, p) => a + toNum(p['amount']));
    final people = _pays.map((p) => '${p['staff_id']}').toSet().length;
    final byDay = <String, List<Map<String, dynamic>>>{};
    for (final p in _pays) {
      byDay.putIfAbsent('${p['paid_on']}', () => []).add(p);
    }

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: 66,
        title: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Money', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          Text('Advances and payments to staff', style: TextStyle(fontSize: 14, color: kHeaderSub)),
        ]),
      ),
      body: RefreshIndicator(
        onRefresh: reload,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
          children: [
            PageWidth(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  _arrow(Icons.chevron_left, () => _changeMonth(-1)),
                  Expanded(
                    child: Column(children: [
                      Text(monthName.format(_month), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                      Text(isThis ? 'This month' : 'Past month · tap ✎ to fix an entry',
                          style: const TextStyle(fontSize: 14, color: kMuted)),
                    ]),
                  ),
                  _arrow(Icons.chevron_right, () => _changeMonth(1)),
                ]),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(
                    child: Box(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Given in ${DateFormat('MMMM').format(_month)}',
                            style: const TextStyle(fontSize: 14, color: kMuted)),
                        Text(money(total), style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: kPurple)),
                      ]),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Box(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Text('Staff who took money', style: TextStyle(fontSize: 14, color: kMuted)),
                        Text('$people', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                      ]),
                    ),
                  ),
                ]),
                const SizedBox(height: 10),
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: kPurple, minimumSize: const Size(0, 54)),
                  onPressed: give,
                  icon: const Icon(Icons.add, size: 24),
                  label: const Text('Give money', style: TextStyle(fontSize: 17)),
                ),
                if (_justSaved != null) ...[
                  const SizedBox(height: 10),
                  Strip(_justSaved!, bg: kMint, fg: kTealD),
                ],
                if (_error != null) ...[const SizedBox(height: 10), Strip(_error!, bg: kWarnL, fg: kWarn)],
                if (_loading)
                  const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
                else if (_pays.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('No money given this month', textAlign: TextAlign.center, style: TextStyle(fontSize: 16, color: kMuted)),
                  ),
                for (final e in byDay.entries) ...[
                  Heading(
                    _dayLabel(e.key),
                    trailing: Text(money(e.value.fold(0.0, (a, p) => a + toNum(p['amount']))),
                        style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: kMuted)),
                  ),
                  Box(
                    padding: EdgeInsets.zero,
                    child: Column(children: [
                      for (var i = 0; i < e.value.length; i++) _row(e.value[i], i == 0),
                    ]),
                  ),
                ],
              ]),
            ),
          ],
        ),
      ),
    );
  }

  String _dayLabel(String d) {
    final dt = DateTime.tryParse(d);
    if (dt == null) return d;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(DateTime(dt.year, dt.month, dt.day)).inDays;
    final label = DateFormat('EEE, d MMM').format(dt);
    return diff == 0 ? 'Today · $label' : diff == 1 ? 'Yesterday · $label' : label;
  }

  Widget _arrow(IconData icon, VoidCallback onTap) => Material(
        color: kCard,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: kLine)),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(width: 48, height: 48, child: Icon(icon, size: 28, color: kInk2)),
        ),
      );

  Widget _row(Map<String, dynamic> p, bool first) {
    final st = p['staff'] is Map ? Map<String, dynamic>.from(p['staff'] as Map) : <String, dynamic>{};
    final name = '${st['name'] ?? '?'}';
    final note = '${p['note'] ?? ''}';
    final purpose = _purposes.contains(p['purpose']) ? p['purpose'] as String : 'Other';
    return Container(
      decoration: BoxDecoration(border: first ? null : const Border(top: BorderSide(color: kRowLine))),
      padding: const EdgeInsets.fromLTRB(14, 9, 8, 9),
      child: Row(children: [
        Initials(name, size: 40, bg: kPurpleL, fg: kPurple),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600)),
            Text(
              [
                note.startsWith('Salary for ') ? 'Salary paid' : purposeLabel(purpose),
                p['paid_from'] == 'staff_wallet' ? 'Staff wallet' : (p['paid_from'] == 'admin_wallet' ? 'Admin wallet 🔒' : '${p['payment_type'] ?? ''}'),
                _outletName['${st['outlet_id']}'] ?? '',
                if (note.isNotEmpty && !note.startsWith('Salary for ')) note,
                if (note.startsWith('Salary for ')) note.substring(11),
              ].where((x) => x.isNotEmpty).join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, color: kMuted),
            ),
          ]),
        ),
        Text(money(toNum(p['amount'])), style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, color: kPurple)),
        EditPen(onTap: () async {
          final row = Map<String, dynamic>.from(p)..remove('staff');
          if (await openEditPayment(context, row, staff: st.isEmpty ? null : st)) reload();
        }),
      ]),
    );
  }
}

// =========================================================
// Give money: who, how much (big number pad), why, Cash / UPI / Bank.
// Warns when the month's advances go over the limit (half of salary).
// =========================================================
Future<bool> openGiveMoney(BuildContext context, {Map<String, dynamic>? staff}) async {
  await MoneyPrefs.load();
  List<Map<String, dynamic>> all = [];
  Map<String, String> outlets = {};
  try {
    final res = await Future.wait<dynamic>([
      supabase.from('staff').select('id, name, outlet_id, monthly_salary, pay_type, active, empcode').eq('active', true).order('name'),
      supabase.from('outlets').select('id, name'),
    ]);
    all = List<Map<String, dynamic>>.from(res[0] as List);
    outlets = {for (final o in res[1] as List) '${o['id']}': '${o['name']}'};
  } catch (e) {
    if (context.mounted) snack(context, 'Could not load staff: $e');
    return false;
  }
  if (!context.mounted) return false;
  final r = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _GiveMoneySheet(all: all, outlets: outlets, preset: staff),
  );
  return r == true;
}

class _GiveMoneySheet extends StatefulWidget {
  final List<Map<String, dynamic>> all;
  final Map<String, String> outlets;
  final Map<String, dynamic>? preset;
  const _GiveMoneySheet({required this.all, required this.outlets, this.preset});

  @override
  State<_GiveMoneySheet> createState() => _GiveMoneySheetState();
}

class _GiveMoneySheetState extends State<_GiveMoneySheet> {
  final _q = TextEditingController();
  final _note = TextEditingController();
  Map<String, dynamic>? _who;
  double _taken = 0; // already given this month
  String _amt = '';
  String _purpose = 'Salary';
  String _type = 'Cash';
  DateTime _date = DateTime.now();
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.preset != null) _pick(widget.preset!);
  }

  @override
  void dispose() {
    _q.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pick(Map<String, dynamic> s) async {
    FocusManager.instance.primaryFocus?.unfocus(); // hide the keyboard once a person is chosen
    setState(() {
      _who = s;
      _taken = 0;
      _q.clear();
    });
    try {
      final now = DateTime.now();
      final rows = await supabase
          .from('payments')
          .select('amount')
          .eq('staff_id', s['id'])
          .gte('paid_on', dbDate.format(DateTime(now.year, now.month)))
          .lt('paid_on', dbDate.format(DateTime(now.year, now.month + 1)));
      final t = rows.fold<double>(0, (a, r) => a + toNum(r['amount']));
      if (mounted && _who == s) setState(() => _taken = t);
    } catch (_) {}
  }

  void _key(String k) {
    setState(() {
      if (k == 'del') {
        if (_amt.isNotEmpty) _amt = _amt.substring(0, _amt.length - 1);
      } else if (_amt.length < 7) {
        _amt = (_amt + k).replaceFirst(RegExp(r'^0+'), '');
      }
    });
  }

  double get _amount => double.tryParse(_amt) ?? 0;

  double get _limit {
    final s = _who;
    if (s == null || isDailyPay(s)) return 0;
    return toNum(s['monthly_salary']) * MoneyPrefs.limitPct / 100;
  }

  bool get _over => _who != null && _amount > 0 && _limit > 0 && _taken + _amount > _limit;

  Future<void> _save() async {
    String? problem;
    if (_who == null) {
      problem = 'Choose who is taking money.';
    } else if (_amount <= 0) {
      problem = 'Type the amount.';
    } else if (_purpose == 'Other' && _note.text.trim().isEmpty) {
      problem = 'Reason is "Other", so please write it in the note.';
    }
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final note = _note.text.trim();
      await supabase.from('payments').insert({
        'staff_id': _who!['id'],
        'amount': _amount,
        'paid_on': dbDate.format(_date),
        'payment_type': (_type == 'Staff wallet' || _type == 'Admin wallet') ? 'UPI' : _type,
        // wallet payments also go to DayClose (admin wallet = private, only the owner sees it)
        'paid_from': _type == 'Staff wallet' ? 'staff_wallet' : (_type == 'Admin wallet' ? 'admin_wallet' : null),
        'purpose': _purpose,
        'note': note.isEmpty ? null : note,
      });
      if (mounted) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Could not save. Check internet and try again.';
        });
      }
    }
  }

  // one compact "label + value" box
  Widget _chooser(IconData icon, String label, String value, {bool arrow = true}) => Container(
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: kCard,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: kLine, width: 1.5),
        ),
        child: Row(children: [
          Icon(icon, size: 21, color: kMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, maxLines: 1, style: const TextStyle(fontSize: 12.5, color: kMuted, height: 1.1)),
                Text(value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: kInk, height: 1.2)),
              ],
            ),
          ),
          if (arrow) const Icon(Icons.arrow_drop_down, color: kMuted),
        ]),
      );

  // Cash / UPI / Bank in one box
  Widget _segment() => Container(
        height: 56,
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: kSoft,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: kLine, width: 1.5),
        ),
        child: Row(children: [
          for (final t in const ['Cash', 'UPI', 'Bank', 'Staff wallet', 'Admin wallet'])
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _type = t),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _type == t ? kInk2 : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(t,
                        style: TextStyle(
                            fontSize: 15.5, fontWeight: FontWeight.w700, color: _type == t ? Colors.white : kInk)),
                  ),
                ),
              ),
            ),
        ]),
      );

  // The note is typed in a small box of its own, so the keyboard never covers the keypad.
  Future<void> _editNote() async {
    final c = TextEditingController(text: _note.text);
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(_purpose == 'Other' ? 'Note: what is it for?' : 'Note (optional)'),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          onSubmitted: (t) => Navigator.pop(d, t),
          decoration: const InputDecoration(hintText: 'e.g. bike repair'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('OK')),
        ],
      ),
    );
    if (v != null) setState(() => _note.text = v.trim());
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.text.trim().toLowerCase();
    final matches = widget.all
        .where((s) => q.isEmpty || '${s['name']} ${widget.outlets['${s['outlet_id']}'] ?? ''} ${s['empcode'] ?? ''}'.toLowerCase().contains(q))
        .take(q.isEmpty ? 6 : 8)
        .toList();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final d = DateTime(_date.year, _date.month, _date.day);
    final who = _who;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 10, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Expanded(child: Text('Give money', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800))),
            IconButton(onPressed: () => Navigator.pop(context, false), icon: const Icon(Icons.close)),
          ]),
          const SizedBox(height: 4),
          if (who == null) ...[
            TextField(
              controller: _q,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(fontSize: 17),
              decoration: const InputDecoration(hintText: 'Who is taking money?', prefixIcon: Icon(Icons.search, size: 26)),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final s in matches)
                Pill('${s['name']} · ${widget.outlets['${s['outlet_id']}'] ?? ''}', onTap: () => _pick(s)),
            ]),
          ] else
            Box(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              child: Row(children: [
                Initials('${who['name']}', size: 44, bg: kPurpleL, fg: kPurple),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${who['name']}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                    Text(
                      '${widget.outlets['${who['outlet_id']}'] ?? ''} · already took ${money(_taken)} this month',
                      style: const TextStyle(fontSize: 14, color: kMuted),
                    ),
                  ]),
                ),
                if (widget.preset == null)
                  TextButton(onPressed: () => setState(() => _who = null), child: const Text('Change')),
              ]),
            ),
          const SizedBox(height: 6),
          Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
            const Text('Amount  ', style: TextStyle(fontSize: 15, color: kMuted)),
            Expanded(
              child: FittedBox(
                alignment: Alignment.centerRight,
                fit: BoxFit.scaleDown,
                child: Text(_amt.isEmpty ? '${cur}0' : money(_amount),
                    style: TextStyle(
                        fontSize: 38, fontWeight: FontWeight.w800, color: _amt.isEmpty ? const Color(0xFFC9C1B1) : kInk)),
              ),
            ),
          ]),
          const SizedBox(height: 6),
          if (_over)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Strip(
                '${'${who?['name'] ?? ''}'.split(' ').first} will have taken ${money(_taken + _amount)} this month. '
                'That is over the limit of ${money(_limit)} (${MoneyPrefs.limitPct}% of salary).',
                bg: kWarnL,
                fg: kWarn,
                icon: Icons.warning_amber_rounded,
              ),
            ),
          GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 6,
            crossAxisSpacing: 6,
            childAspectRatio: 2.6,
            children: [
              for (final k in const ['1', '2', '3', '4', '5', '6', '7', '8', '9', '00', '0', 'del'])
                Material(
                  color: kCard,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: kLine)),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => _key(k),
                    child: Center(
                      child: k == 'del'
                          ? const Icon(Icons.backspace_outlined, size: 24)
                          : Text(k, style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          // What for / how / when / note: two compact lines instead of long rows of buttons
          Row(children: [
            Expanded(
              child: PopupMenuButton<String>(
                tooltip: 'What is it for',
                onSelected: (v) => setState(() => _purpose = v),
                itemBuilder: (_) => [
                  for (final p in _purposes)
                    PopupMenuItem(
                      value: p,
                      height: 48,
                      child: Row(children: [
                        Icon(_purpose == p ? Icons.radio_button_checked : Icons.radio_button_off,
                            size: 20, color: kPurple),
                        const SizedBox(width: 10),
                        Text(purposeLabel(p), style: const TextStyle(fontSize: 16.5)),
                      ]),
                    ),
                ],
                child: _chooser(Icons.category_outlined, 'For', purposeLabel(_purpose)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(child: _segment()),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: PopupMenuButton<String>(
                tooltip: 'Date',
                onSelected: (v) async {
                  if (v == 'today') setState(() => _date = today);
                  if (v == 'yesterday') setState(() => _date = yesterday);
                  if (v == 'other') {
                    final p = await showDatePicker(
                      context: context,
                      initialDate: _date,
                      firstDate: DateTime(2020),
                      lastDate: DateTime.now().add(const Duration(days: 31)),
                    );
                    if (p != null) setState(() => _date = p);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'today', height: 48, child: Text('Today', style: TextStyle(fontSize: 16.5))),
                  PopupMenuItem(value: 'yesterday', height: 48, child: Text('Yesterday', style: TextStyle(fontSize: 16.5))),
                  PopupMenuItem(value: 'other', height: 48, child: Text('Other date…', style: TextStyle(fontSize: 16.5))),
                ],
                child: _chooser(
                  Icons.event_outlined,
                  'Date',
                  d == today
                      ? 'Today'
                      : d == yesterday
                          ? 'Yesterday'
                          : DateFormat('d MMM').format(d),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _editNote,
                child: _chooser(
                  Icons.edit_note,
                  _purpose == 'Other' ? 'Note (needed)' : 'Note',
                  _note.text.trim().isEmpty ? 'Add' : _note.text.trim(),
                  arrow: false,
                ),
              ),
            ),
          ]),
          if (_error != null) ...[const SizedBox(height: 10), Strip(_error!, bg: kWarnL, fg: kWarn)],
          const SizedBox(height: 14),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: _over ? kWarn : kPurple,
              minimumSize: const Size(0, 56),
            ),
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))
                : Text(
                    who == null || _amount <= 0
                        ? 'Choose staff and amount'
                        : '${_over ? 'Give anyway' : 'Give'} ${money(_amount)} to ${'${who['name']}'.split(' ').first}',
                    style: const TextStyle(fontSize: 17),
                  ),
          ),
        ]),
      ),
    );
  }
}
