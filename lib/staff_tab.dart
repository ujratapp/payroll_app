import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import 'access.dart';
import 'config.dart';
import 'duplicates_page.dart' show mergeWithAnother;
import 'home_tab.dart' show TodayData, DaySt;
import 'leave.dart' show markLeaveDialog;
import 'money_tab.dart' show openGiveMoney;
import 'payments_page.dart' show StaffPaymentsPage;
import 'salary_flow.dart' show showSalaryChange;
import 'staff_import_page.dart';
import 'staff_page.dart' show StaffAvatar, StaffPage, openStaffEditor;
import 'ui.dart';

// =========================================================
// Staff tab: search, outlet buttons, today's status. Tap = profile.
// =========================================================
class StaffTab extends StatefulWidget {
  final void Function(String staffId) onMakeSalary;
  const StaffTab({super.key, required this.onMakeSalary});

  @override
  State<StaffTab> createState() => StaffTabState();
}

class StaffTabState extends State<StaffTab> {
  List<Map<String, dynamic>> _staff = [];
  List<Map<String, dynamic>> _outlets = [];
  TodayData? _today;
  bool _loading = true;
  String? _error;
  String? _outlet; // null = all
  bool _showAll = false;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    reload();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> reload() async {
    setState(() {
      _loading = _staff.isEmpty;
      _error = null;
    });
    try {
      final res = await Future.wait<dynamic>([
        supabase.from('outlets').select().order('sort_order'),
        supabase.from('staff').select().order('name'),
        TodayData.load().then<TodayData?>((v) => v, onError: (_) => null),
      ]);
      _outlets = List<Map<String, dynamic>>.from(res[0] as List);
      _staff = List<Map<String, dynamic>>.from(res[1] as List);
      _today = res[2] as TodayData?;
    } catch (e) {
      _error = 'Could not load staff: $e';
    }
    if (mounted) setState(() => _loading = false);
  }

  String _outletName(dynamic id) {
    for (final o in _outlets) {
      if ('${o['id']}' == '$id') return '${o['name']}';
    }
    return 'No outlet';
  }

  /// "Add staff": one person, or many from Excel.
  Future<void> openAdd() async {
    final choice = await openSheet<String>(context,
        title: 'Add staff',
        note: 'Choose how you want to add.',
        body: (c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _choice(c, Icons.person_add_alt_1_outlined, 'Add one staff', 'Name, outlet, salary, photo', 'one'),
              const SizedBox(height: 10),
              _choice(c, Icons.upload_file_outlined, 'Add many from Excel', 'Download the sample, fill it, upload it', 'excel'),
            ]));
    if (!mounted || choice == null) return;
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => choice == 'one' ? const StaffPage(openAdd: true) : const StaffImportPage()));
    reload();
  }

  Widget _choice(BuildContext c, IconData icon, String title, String sub, String value) => Box(
        onTap: () => Navigator.pop(c, value),
        child: Row(children: [
          Icon(icon, color: kTeal, size: 28),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              Text(sub, style: const TextStyle(fontSize: 14.5, color: kMuted)),
            ]),
          ),
          const Icon(Icons.chevron_right, color: kMuted),
        ]),
      );

  Future<void> openProfile(String staffId) async {
    final r = await Navigator.push<String>(
        context, MaterialPageRoute(builder: (_) => StaffProfilePage(staffId: staffId)));
    if (r != null && r.startsWith('salary:')) widget.onMakeSalary(r.substring(7));
    reload();
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.text.trim().toLowerCase();
    final working = _staff.where((s) => s['active'] == true).length;
    final list = _staff.where((s) {
      if (!_showAll && s['active'] != true) return false;
      if (_outlet != null && '${s['outlet_id']}' != _outlet) return false;
      if (q.isEmpty) return true;
      return '${s['name']} ${s['phone'] ?? ''} ${s['empcode'] ?? ''} ${_outletName(s['outlet_id'])}'.toLowerCase().contains(q);
    }).toList();

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: 66,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Staff', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          Text('$working working · ${_outlets.length} outlets', style: const TextStyle(fontSize: 14, color: kHeaderSub)),
        ]),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: kTeal,
        foregroundColor: Colors.white,
        onPressed: openAdd,
        icon: const Icon(Icons.person_add_alt_1),
        label: const Text('Add staff', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: reload,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 96),
                children: [
                  PageWidth(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      if (_error != null) ...[Strip(_error!, bg: kWarnL, fg: kWarn), const SizedBox(height: 10)],
                      TextField(
                        controller: _search,
                        onChanged: (_) => setState(() {}),
                        style: const TextStyle(fontSize: 17),
                        decoration: InputDecoration(
                          hintText: 'Search name, phone or outlet',
                          prefixIcon: const Icon(Icons.search, size: 26),
                          suffixIcon: q.isEmpty
                              ? null
                              : IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _search.clear())),
                        ),
                      ),
                      const SizedBox(height: 10),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(children: [
                          Pill('All', selected: _outlet == null, onTap: () => setState(() => _outlet = null)),
                          for (final o in _outlets)
                            Padding(
                              padding: const EdgeInsets.only(left: 6),
                              child: Pill('${o['name']}',
                                  selected: _outlet == '${o['id']}', onTap: () => setState(() => _outlet = '${o['id']}')),
                            ),
                        ]),
                      ),
                      const SizedBox(height: 4),
                      Row(children: [
                        Expanded(
                          child: Text('${list.length} ${_showAll ? 'staff' : 'working'}',
                              style: const TextStyle(fontSize: 14.5, color: kMuted)),
                        ),
                        TextButton(
                          onPressed: () => setState(() => _showAll = !_showAll),
                          child: Text(_showAll ? 'Hide away / left' : 'Show away / left too'),
                        ),
                      ]),
                      Box(
                        padding: EdgeInsets.zero,
                        child: Column(children: [
                          if (list.isEmpty)
                            const Padding(
                              padding: EdgeInsets.all(18),
                              child: Text('No staff found.', style: TextStyle(fontSize: 16)),
                            ),
                          for (var i = 0; i < list.length; i++) _row(list[i], i == 0),
                        ]),
                      ),
                    ]),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _row(Map<String, dynamic> s, bool first) {
    final tp = _today?.byStaff['${s['id']}'];
    final active = s['active'] == true;
    final (String text, Color bg, Color fg) = !active
        ? (staffStatus(s), kRowLine, kMuted)
        : tp == null
            ? ('', kCard, kMuted)
            : switch (tp.st) {
                DaySt.inside => (tp.info, kTealL, kTealD),
                DaySt.late => ('Late ${tp.info.split(' · ').first}', kNote, kBrown),
                DaySt.absent => (tp.info == 'Not punched yet' ? 'Not in yet' : 'Absent', kWarnL, kWarn),
                DaySt.off => (tp.info, kRowLine, kMuted),
                DaySt.unknown => ('', kCard, kMuted),
              };
    return InkWell(
      onTap: () => openProfile('${s['id']}'),
      child: Container(
        decoration: BoxDecoration(border: first ? null : const Border(top: BorderSide(color: kRowLine))),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(children: [
          StaffAvatar(photoPath: s['photo_path'] as String?, name: '${s['name']}', radius: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${s['name']}',
                  style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600, color: active ? kInk : kMuted)),
              Text(
                [
                  if ('${s['designation'] ?? ''}'.isNotEmpty) '${s['designation']}',
                  _outletName(s['outlet_id']),
                ].join(' · '),
                style: const TextStyle(fontSize: 14, color: kMuted),
              ),
            ]),
          ),
          if (text.isNotEmpty) Tag(text, bg: bg, fg: fg),
        ]),
      ),
    );
  }
}

// =========================================================
// One staff member: photo, today, salary, balance, quick actions.
// Pops "salary:<id>" when "Make salary" is tapped.
// =========================================================
class StaffProfilePage extends StatefulWidget {
  final String staffId;
  const StaffProfilePage({super.key, required this.staffId});

  @override
  State<StaffProfilePage> createState() => _StaffProfilePageState();
}

class _StaffProfilePageState extends State<StaffProfilePage> {
  Map<String, dynamic>? _s;
  String _outlet = '';
  double _balance = 0;
  bool _hasSlips = false;
  double? _days;
  TodayData? _today;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final id = widget.staffId;
      final res = await Future.wait<dynamic>([
        supabase.from('staff').select('*, outlets(name)').eq('id', id).single(),
        supabase.from('salary_slips').select('month, closing_balance, net_payable').eq('staff_id', id).order('month', ascending: false).limit(1),
        supabase.from('payments').select('amount, paid_on').eq('staff_id', id),
        supabase.from('attendance_months').select('month, days_present').eq('staff_id', id).order('month', ascending: false).limit(1),
        TodayData.load().then<TodayData?>((v) => v, onError: (_) => null),
      ]);
      final s = Map<String, dynamic>.from(res[0] as Map);
      final slips = res[1] as List;
      final pays = res[2] as List;
      final att = res[3] as List;
      double bal;
      DateTime from;
      if (slips.isNotEmpty) {
        bal = toNum(slips.first['closing_balance'] ?? slips.first['net_payable']);
        final m = monthOf(slips.first['month']);
        from = DateTime(m.year, m.month + 1);
      } else {
        bal = toNum(s['opening_balance']);
        from = s['opening_month'] == null ? DateTime(1900) : monthOf(s['opening_month']);
      }
      for (final p in pays) {
        final d = DateTime.tryParse('${p['paid_on']}');
        if (d != null && !d.isBefore(from)) bal -= toNum(p['amount']);
      }
      _s = s;
      _outlet = s['outlets'] is Map ? '${s['outlets']['name']}' : 'No outlet';
      _balance = bal;
      _hasSlips = slips.isNotEmpty;
      _days = att.isEmpty ? null : toNum(att.first['days_present']);
      _today = res[4] as TodayData?;
    } catch (e) {
      _error = 'Could not load: $e';
    }
    if (mounted) setState(() => _loading = false);
  }

  String get _phone => '${_s?['phone'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');

  Future<void> _call() async {
    if (_phone.isEmpty) {
      snack(context, 'No phone number saved for this person.');
      return;
    }
    await launchUrl(Uri.parse('tel:$_phone'));
  }

  Future<void> _whatsApp() async {
    if (_phone.isEmpty) {
      snack(context, 'No phone number saved for this person.');
      return;
    }
    final full = _phone.length == 10 && Access.country == 'IN' ? '91$_phone' : _phone;
    await launchUrl(Uri.parse('https://wa.me/$full'), mode: LaunchMode.externalApplication);
  }

  Future<void> _editBalance() async {
    final s = _s!;
    if (_hasSlips) {
      final go = await askYesNo(
          context,
          'Balance',
          'This comes from the last salary, minus money given since. To change it, change that salary '
              '(Salary tab) or a payment (Money and slips).',
          yes: 'Open salary',
          no: 'Close');
      if (go && mounted) Navigator.pop(context, 'salary:${s['id']}');
      return;
    }
    final b = toNum(s['opening_balance']);
    var staffOwes = b < 0;
    final amt = TextEditingController(text: b == 0 ? '' : daysText(b.abs()));
    final ok = await openSheet<bool>(context,
        title: 'Opening balance · ${s['name']}',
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
      await supabase.from('staff').update({'opening_balance': staffOwes ? -v : v}).eq('id', s['id']);
      await _load();
    } catch (e) {
      if (mounted) snack(context, 'Could not save: $e');
    }
  }

  Future<void> _history() async {
    List rows = [];
    try {
      rows = await supabase
          .from('salary_changes')
          .select('effective_date, effective_month, old_salary, new_salary, arrears, created_at')
          .eq('staff_id', widget.staffId)
          .order('created_at', ascending: false);
    } catch (_) {}
    if (!mounted) return;
    await openSheet<void>(context,
        title: 'Salary changes · ${_s?['name'] ?? ''}',
        body: (c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (rows.isEmpty) const Text('No salary changes yet.', style: TextStyle(fontSize: 16)),
              for (final r in rows)
                Container(
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: kRowLine))),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${money(toNum(r['old_salary']))}  →  ${money(toNum(r['new_salary']))}',
                            style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700)),
                        Text(
                          'From ${DateFormat('d MMM yyyy').format(DateTime.tryParse('${r['effective_date'] ?? r['effective_month']}') ?? DateTime(2000))}'
                          '${toNum(r['arrears']) > 0 ? ' · arrears ${money(toNum(r['arrears']))}' : ''}',
                          style: const TextStyle(fontSize: 14, color: kMuted),
                        ),
                      ]),
                    ),
                  ]),
                ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () async {
                  Navigator.pop(c);
                  if (await showSalaryChange(context, _s!)) _load();
                },
                icon: const Icon(Icons.trending_up),
                label: const Text('Change salary'),
              ),
            ]));
  }

  Future<void> _awayOrLeft() async {
    final s = _s!;
    final current = s['active'] == true ? 'Working' : '${s['away_reason'] ?? 'Left'}';
    final choice = await openSheet<String>(context,
        title: 'Working, away or left · ${s['name']}',
        note: 'Away or left staff are hidden from lists. Their balance and history stay.',
        body: (c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final o in const [
                ('Working', 'Working normally'),
                ('Vacation', 'On vacation / gone home'),
                ('Transferred', 'Transferred'),
                ('Left', 'Left the job'),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Pill(o.$2, selected: current == o.$1, onTap: () => Navigator.pop(c, o.$1)),
                ),
              const SizedBox(height: 4),
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(c, 'leave'),
                icon: const Icon(Icons.event_busy_outlined),
                label: const Text('Mark leave (dates)'),
              ),
            ]));
    if (choice == null || !mounted) return;
    try {
      if (choice == 'leave') {
        await markLeaveDialog(context, staffId: '${s['id']}', name: '${s['name']}');
      } else if (choice == 'Working') {
        await supabase.from('staff').update({'active': true, 'away_reason': null}).eq('id', s['id']);
      } else {
        await supabase.from('staff').update({'active': false, 'away_reason': choice}).eq('id', s['id']);
      }
      await _load();
    } catch (e) {
      if (mounted) snack(context, 'Could not save: $e');
    }
  }

  Future<void> _attendance() async {
    List rows = [];
    try {
      rows = await supabase
          .from('attendance_months')
          .select('month, days_present, pdf_days, absent_days, override_reason, source')
          .eq('staff_id', widget.staffId)
          .order('month', ascending: false)
          .limit(6);
    } catch (_) {}
    if (!mounted) return;
    final tp = _today?.byStaff[widget.staffId];
    await openSheet<void>(context,
        title: 'Attendance · ${_s?['name'] ?? ''}',
        body: (c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (tp != null) Strip('Today: ${tp.info}', bg: kTealL, fg: kTealD),
              const SizedBox(height: 8),
              if (rows.isEmpty) const Text('No attendance saved yet.', style: TextStyle(fontSize: 16)),
              for (final r in rows)
                Container(
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: kRowLine))),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(
                        child: Text(monthName.format(monthOf(r['month'])),
                            style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700)),
                      ),
                      Text('${daysText(toNum(r['days_present']))} days',
                          style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700, color: kTealD)),
                    ]),
                    if (r['absent_days'] is List && (r['absent_days'] as List).isNotEmpty)
                      Text('Absent on: ${(r['absent_days'] as List).join(', ')}',
                          style: const TextStyle(fontSize: 14, color: kMuted)),
                    if (r['override_reason'] != null)
                      Text('Changed: ${r['override_reason']}', style: const TextStyle(fontSize: 14, color: kBrown)),
                  ]),
                ),
            ]));
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 62,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Staff profile', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
          Text(_outlet, style: const TextStyle(fontSize: 14, color: kHeaderSub)),
        ]),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : s == null
              ? Center(child: Strip(_error ?? 'Not found', bg: kWarnL, fg: kWarn))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
                    children: [
                      PageWidth(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _content(s)),
                      ),
                    ],
                  ),
                ),
    );
  }

  List<Widget> _content(Map<String, dynamic> s) {
    final since = DateTime.tryParse('${s['joining_date'] ?? ''}');
    final tp = _today?.byStaff['${s['id']}'];
    final owes = _balance < 0;
    return [
      Box(
        radius: 18,
        child: Column(children: [
          StaffAvatar(photoPath: s['photo_path'] as String?, name: '${s['name']}', radius: 36),
          const SizedBox(height: 8),
          Text('${s['name']}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w800)),
          Text(
            [
              if ('${s['designation'] ?? ''}'.isNotEmpty) '${s['designation']}',
              _outlet,
              if (since != null) 'since ${DateFormat('MMM yyyy').format(since)}',
            ].join(' · '),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14.5, color: kMuted),
          ),
          const SizedBox(height: 10),
          Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
            if (s['active'] != true) Tag(staffStatus(s), bg: kRowLine, fg: kMuted),
            if (tp != null) Tag('Today: ${tp.info}', bg: kTealL, fg: kTealD),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40), foregroundColor: kTealD),
              onPressed: _call,
              icon: const Icon(Icons.call_outlined, size: 19),
              label: const Text('Call'),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40), foregroundColor: kTealD),
              onPressed: _whatsApp,
              icon: const Icon(Icons.chat_outlined, size: 19),
              label: const Text('WhatsApp'),
            ),
          ]),
        ]),
      ),
      const SizedBox(height: 10),
      Row(children: [
        _stat(isDailyPay(s) ? 'Wage / day ✎' : 'Salary ✎', money(toNum(s['monthly_salary'])), kInk, () async {
          if (await showSalaryChange(context, s)) _load();
        }),
        const SizedBox(width: 8),
        _stat('Days (last saved)', _days == null ? '–' : daysText(_days!), kInk, _attendance),
        const SizedBox(width: 8),
        _stat(owes ? 'Advance taken ✎' : 'We owe ✎', money(_balance), owes ? kPurple : kTealD, _editBalance),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
          child: FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: kPurple),
            onPressed: () async {
              if (await openGiveMoney(context, staff: s)) _load();
            },
            icon: const Icon(Icons.payments_outlined),
            label: const Text('Give money'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: FilledButton.icon(
            onPressed: () => Navigator.pop(context, 'salary:${s['id']}'),
            icon: const Icon(Icons.receipt_long_outlined),
            label: const Text('Make salary'),
          ),
        ),
      ]),
      const SizedBox(height: 12),
      Box(
        padding: EdgeInsets.zero,
        child: Column(children: [
          _action(Icons.calendar_month_outlined, 'Attendance', 'Days, absent dates, today', _attendance, first: true),
          _action(Icons.receipt_outlined, 'Money and slips', 'All payments, advances and salary slips', () async {
            await Navigator.push(context, MaterialPageRoute(builder: (_) => StaffPaymentsPage(staffId: '${s['id']}')));
            _load();
          }),
          _action(Icons.trending_up, 'Increment history', 'All salary changes, with back dates', _history),
          _action(Icons.edit_outlined, 'Edit details', 'Name, outlet, job, photo, phone, shift, staff app', () async {
            if (await openStaffEditor(context, s)) _load();
          }),
          _action(Icons.event_busy_outlined, 'Leave, away or left', 'Leave dates, vacation, transferred, left', _awayOrLeft),
          _action(Icons.merge_type, 'Merge with another staff', 'Same person entered twice? Join the two into this one', () async {
            if (await mergeWithAnother(context, s)) _load();
          }),
        ]),
      ),
      const SizedBox(height: 12),
      Box(
        padding: EdgeInsets.zero,
        onTap: () async {
          if (await deleteStaffAsk(context, s) && mounted) Navigator.pop(context, 'deleted');
        },
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(children: [
            Icon(Icons.delete_outline, color: kWarn, size: 24),
            SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Delete staff', style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600, color: kWarn)),
                Text('For someone added by mistake or added twice', style: TextStyle(fontSize: 14, color: kMuted)),
              ]),
            ),
          ]),
        ),
      ),
    ];
  }

  Widget _stat(String label, String value, Color color, VoidCallback onTap) => Expanded(
        child: Box(
          onTap: onTap,
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(fontSize: 13.5, color: kMuted)),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: color)),
            ),
          ]),
        ),
      );

  Widget _action(IconData icon, String title, String sub, VoidCallback onTap, {bool first = false}) => InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(border: first ? null : const Border(top: BorderSide(color: kRowLine))),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(children: [
            Icon(icon, color: kTeal, size: 24),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600)),
                Text(sub, style: const TextStyle(fontSize: 14, color: kMuted)),
              ]),
            ),
            const Icon(Icons.chevron_right, color: kMuted),
          ]),
        ),
      );
}


/// Removes a staff member completely. Asks first; if they have payments or
/// salary slips, those go too and you must type DELETE.
Future<bool> deleteStaffAsk(BuildContext context, Map<String, dynamic> staff) async {
  final id = staff['id'];
  final name = '${staff['name'] ?? ''}';
  int pays = 0, slips = 0;
  try {
    final r = await Future.wait<dynamic>([
      supabase.from('payments').select('id').eq('staff_id', id),
      supabase.from('salary_slips').select('id').eq('staff_id', id),
    ]);
    pays = (r[0] as List).length;
    slips = (r[1] as List).length;
  } catch (_) {}
  if (!context.mounted) return false;
  final hasData = pays + slips > 0;
  final typed = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: Text('Delete $name?', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
        content: SizedBox(
          width: 400,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              hasData
                  ? '$name has $pays payment(s) and $slips salary slip(s). Deleting removes ALL of them, '
                      'and the attendance and leave records. This cannot be undone.\n\n'
                      'If $name only stopped working, use "Leave, away or left" instead. That keeps the history.'
                  : '$name has no payments or salary slips. Use this for staff added by mistake or added twice. '
                      'This cannot be undone.',
              style: const TextStyle(fontSize: 16),
            ),
            if (hasData) ...[
              const SizedBox(height: 14),
              TextField(
                controller: typed,
                autofocus: true,
                onChanged: (_) => set(() {}),
                decoration: const InputDecoration(labelText: 'Type DELETE to confirm'),
              ),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kWarn),
            onPressed: !hasData || typed.text.trim().toUpperCase() == 'DELETE' ? () => Navigator.pop(c, true) : null,
            child: const Text('Delete'),
          ),
        ],
      ),
    ),
  );
  if (ok != true || !context.mounted) return false;
  try {
    if (hasData) {
      await supabase.from('payments').delete().eq('staff_id', id);
      await supabase.from('salary_slips').delete().eq('staff_id', id);
    }
    final gone = await supabase.from('staff').delete().eq('id', id).select('id');
    if ((gone as List).isEmpty) throw 'not allowed';
    if (context.mounted) snack(context, '$name deleted.');
    return true;
  } catch (e) {
    if (context.mounted) snack(context, 'Could not delete $name. Check your internet and try again. ($e)', seconds: 8);
    return false;
  }
}
