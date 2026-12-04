import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'access.dart';
import 'config.dart';
import 'home_page.dart' show salaryMonthNow;
import 'leave.dart';
import 'staff_events.dart';
import 'staff_map_page.dart';
import 'subscription.dart';
import 'time_at_shop_page.dart' show hm;
import 'ui.dart';

// =========================================================
// Today: who is in / late / absent / off (from the punches UJRAT reads
// every 10 minutes). Same rules as the old "Today" screen.
// =========================================================
enum DaySt { inside, late, absent, off, unknown }

class TodayPerson {
  final Map<String, dynamic> staff;
  final DaySt st;
  final String info; // "In 8:47", "9:41 · late", "Not punched yet"...
  TodayPerson(this.staff, this.st, this.info);
}

class TodayData {
  bool featureOn = false;
  final List<TodayPerson> people = [];
  final Map<String, TodayPerson> byStaff = {};

  static const _offCodes = {'WO', 'W', 'HL', 'H', 'WOP', 'L', 'CL', 'SL', 'EL', 'PL', 'LV', 'LEAVE', 'OD'};

  static DateTime _at(DateTime day, String? hhmm) {
    final p = (hhmm ?? '10:00').split(':');
    return DateTime(day.year, day.month, day.day, int.tryParse(p[0]) ?? 10, int.tryParse(p.length > 1 ? p[1] : '0') ?? 0);
  }

  static String _hm(String? t) {
    if (t == null || t.isEmpty) return '';
    final p = t.split(':');
    final h = int.tryParse(p[0]) ?? 0;
    final m = p.length > 1 ? p[1].padLeft(2, '0').substring(0, 2) : '00';
    final h12 = h == 0 ? 12 : (h > 12 ? h - 12 : h);
    return '$h12:$m';
  }

  static Future<TodayData> load() async {
    final d = TodayData();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final dayStr = dbDate.format(today);
    final res = await Future.wait<dynamic>([
      Access.settings(),
      supabase.from('outlets').select(),
      supabase.from('staff').select().eq('active', true).order('name'),
      supabase.from('daily_punches').select().eq('day', dayStr).then<List>((v) => v, onError: (_) => []),
      supabase
          .from('staff_leaves')
          .select('staff_id')
          .lte('from_day', dayStr)
          .gte('to_day', dayStr)
          .then<List>((v) => v, onError: (_) => []),
    ]);
    final settings = res[0] as Map?;
    final mode = '${settings?['attendance_mode'] ?? 'biometric'}';
    d.featureOn = settings?['punch_notices'] == true || mode == 'phone';
    final outletById = {for (final o in res[1] as List) '${o['id']}': Map<String, dynamic>.from(o)};
    final punches = res[3] as List;
    final onLeave = <String>{for (final l in res[4] as List) '${l['staff_id']}'};
    final pByCode = <String, Map<String, dynamic>>{for (final p in punches) '${p['empcode']}': Map<String, dynamic>.from(p)};

    for (final s0 in res[2] as List) {
      final s = Map<String, dynamic>.from(s0);
      final o = outletById['${s['outlet_id']}'];
      var code = '${s['empcode'] ?? ''}'.replaceFirst(RegExp(r'^0+'), '');
      if (code.isEmpty && mode != 'biometric') code = 'id:${s['id']}';
      final p = code.isEmpty ? null : pByCode[code];
      final inT = p?['in_time'] as String?;
      final outT = p?['out_time'] as String?;
      final status = '${p?['status'] ?? ''}'.toUpperCase();
      final open = _at(today, '${s['shift_start'] ?? o?['open_time'] ?? '10:00'}'.substring(0, 5));
      var close = _at(today, '${s['shift_end'] ?? o?['close_time'] ?? '23:00'}'.substring(0, 5));
      if (!close.isAfter(open)) close = close.add(const Duration(days: 1));
      final leaveToday = onLeave.contains('${s['id']}');
      DaySt st;
      String info;
      if (code.isEmpty) {
        st = leaveToday ? DaySt.off : DaySt.unknown;
        info = leaveToday ? 'On leave' : 'No machine code';
      } else if (inT != null || outT != null) {
        final t = _at(today, inT ?? outT);
        final lateBy = t.difference(open).inMinutes;
        if (inT != null && lateBy > 15) {
          st = DaySt.late;
          info = '${_hm(inT)} · ${hm(lateBy)} late';
        } else {
          st = DaySt.inside;
          info = inT != null && outT != null ? '${_hm(inT)} – ${_hm(outT)}' : 'In ${_hm(inT ?? outT)}';
        }
      } else if (leaveToday || _offCodes.contains(status) || Access.weeklyOff.contains(today.weekday)) {
        st = DaySt.off;
        info = leaveToday ? 'On leave' : 'Weekly off';
      } else if (now.isAfter(open.add(const Duration(hours: 2)))) {
        st = DaySt.absent;
        info = 'No punch';
      } else {
        st = DaySt.absent;
        info = 'Not punched yet';
      }
      final tp = TodayPerson(s, st, info);
      d.people.add(tp);
      d.byStaff['${s['id']}'] = tp;
    }
    return d;
  }
}

// =========================================================
// Home tab
// =========================================================
class HomeTab extends StatefulWidget {
  final void Function(int tab) onTab;
  final VoidCallback onGiveMoney;
  final VoidCallback onAddStaff;
  final VoidCallback onReports;
  final VoidCallback onSearch;
  final VoidCallback onReplayOpening;
  const HomeTab({
    super.key,
    required this.onTab,
    required this.onGiveMoney,
    required this.onAddStaff,
    required this.onReports,
    required this.onSearch,
    required this.onReplayOpening,
  });

  @override
  State<HomeTab> createState() => HomeTabState();
}

class HomeTabState extends State<HomeTab> {
  TodayData? _today;
  DaySt? _open; // which group of names is showing
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _outlets = [];
  Map<String, Map<String, dynamic>> _outletNums = {};
  double _paidThisMonth = 0, _dues = 0, _advance = 0;
  int _working = 0;
  List<Map<String, dynamic>> _pinRequests = [];
  List<Map<String, dynamic>> _outsideNow = [];
  bool _locationOn = false;
  Timer? _timer;
  final _leaveBanner = GlobalKey<LeaveOverdueBannerState>();
  final _eventsBanner = GlobalKey<StaffEventsBannerState>();
  final _deviceBanner = GlobalKey<DeviceRequestsBannerState>();

  @override
  void initState() {
    super.initState();
    reload();
    _timer = Timer.periodic(const Duration(minutes: 2), (_) => _checkAlerts());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> reload() async {
    setState(() {
      _loading = _today == null;
      _error = null;
    });
    _checkAlerts();
    try {
      final salaryMonth = salaryMonthNow();
      final now = DateTime.now();
      final res = await Future.wait<dynamic>([
        TodayData.load(),
        supabase.from('outlets').select().order('sort_order'),
        supabase.rpc('dashboard_numbers', params: {
          'p_salary_month': dbDate.format(salaryMonth),
          'p_today': dbDate.format(now),
        }).then<dynamic>((v) => v, onError: (_) => null),
      ]);
      _today = res[0] as TodayData;
      _outlets = List<Map<String, dynamic>>.from(res[1] as List);
      final fast = res[2];
      if (fast is Map) {
        _paidThisMonth = toNum(fast['paid_this_month']);
        _working = (fast['working'] as num?)?.toInt() ?? 0;
        _dues = toNum(fast['dues']);
        _advance = toNum(fast['advance']);
        _outletNums = {for (final x in (fast['outlets'] as List? ?? [])) '${x['id']}': Map<String, dynamic>.from(x)};
      }
    } catch (e) {
      _error = 'Could not load: $e';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _checkAlerts() async {
    _leaveBanner.currentState?.reload();
    _eventsBanner.currentState?.reload();
    _deviceBanner.currentState?.reload();
    try {
      final r = await supabase
          .from('pin_requests')
          .select('id, asked_at, staff(id, name, phone)')
          .isFilter('done_at', null)
          .order('asked_at');
      if (mounted) setState(() => _pinRequests = [for (final x in r) Map<String, dynamic>.from(x)]);
    } catch (_) {}
    try {
      final st = await Access.settings('alert_after_min, location_enabled');
      final after = (st?['alert_after_min'] as num?)?.toInt() ?? 10;
      _locationOn = st?['location_enabled'] == true;
      final r = await supabase.rpc('current_outside');
      final now = DateTime.now();
      final list = <Map<String, dynamic>>[];
      for (final x in (r as List)) {
        final since = DateTime.tryParse('${x['outside_since'] ?? ''}')?.toLocal();
        if (since == null) continue;
        final mins = now.difference(since).inMinutes;
        if (mins >= after) list.add({'name': x['name'], 'mins': mins});
      }
      list.sort((a, b) => (b['mins'] as int).compareTo(a['mins'] as int));
      if (mounted) setState(() => _outsideNow = list);
    } catch (_) {}
  }

  // ---------------------------------------------------------------- PIN requests
  Future<void> openPinRequests() async {
    await openSheet<void>(context,
        title: 'PIN requests',
        note: 'Staff who forgot their PIN. Give them a new 4-digit PIN.',
        body: (c) => StatefulBuilder(builder: (c, setD) {
              Future<void> close(Map<String, dynamic> q) async {
                try {
                  await supabase.rpc('resolve_pin_request', params: {'p_id': q['id']});
                } catch (_) {}
                _pinRequests.remove(q);
                setD(() {});
                if (mounted) setState(() {});
              }

              Future<void> newPin(Map<String, dynamic> q) async {
                final s = Map<String, dynamic>.from(q['staff'] as Map);
                final ctl = TextEditingController();
                final pin = await showDialog<String>(
                  context: c,
                  builder: (c2) => AlertDialog(
                    title: Text('New PIN for ${s['name']}'),
                    content: TextField(
                      controller: ctl,
                      autofocus: true,
                      keyboardType: TextInputType.number,
                      maxLength: 4,
                      style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: 6),
                      decoration: InputDecoration(
                        labelText: '4-digit PIN',
                        helperText: 'Mobile ${s['phone'] ?? ''}. Tell the staff member this PIN.',
                      ),
                    ),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(c2), child: const Text('Cancel')),
                      FilledButton(onPressed: () => Navigator.pop(c2, ctl.text.trim()), child: const Text('Save PIN')),
                    ],
                  ),
                );
                if (pin == null) return;
                if (!RegExp(r'^\d{4}$').hasMatch(pin)) {
                  if (mounted) snack(context, 'The PIN must be exactly 4 digits.');
                  return;
                }
                try {
                  await supabase.rpc('set_staff_pin', params: {'p_staff': s['id'], 'p_phone': s['phone'], 'p_pin': pin});
                  await close(q);
                  if (mounted) snack(context, 'New PIN saved for ${s['name']}: $pin');
                } on PostgrestException catch (e) {
                  if (mounted) snack(context, e.message);
                }
              }

              if (_pinRequests.isEmpty) {
                return const Text('No requests.', style: TextStyle(fontSize: 16));
              }
              return Column(children: [
                for (final q in List<Map<String, dynamic>>.from(_pinRequests))
                  Container(
                    decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: kRowLine))),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${(q['staff'] as Map?)?['name'] ?? '?'}',
                              style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600)),
                          Text(
                              '${(q['staff'] as Map?)?['phone'] ?? ''} · '
                              '${DateFormat('d MMM, h:mm a').format(DateTime.parse('${q['asked_at']}').toLocal())}',
                              style: const TextStyle(fontSize: 14, color: kMuted)),
                        ]),
                      ),
                      TextButton(onPressed: () => close(q), child: const Text('Dismiss')),
                      FilledButton(
                        style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                        onPressed: () => newPin(q),
                        child: const Text('New PIN'),
                      ),
                    ]),
                  ),
              ]);
            }));
  }

  // ---------------------------------------------------------------- build
  @override
  Widget build(BuildContext context) {
    final t = _today;
    int count(DaySt s) => t == null ? 0 : t.people.where((p) => p.st == s).length;
    final cats = <(DaySt, String, Color, Color)>[
      (DaySt.inside, 'In', kTealD, kTealL),
      (DaySt.late, 'Late', kBrown, kNote),
      (DaySt.absent, 'Absent', kWarn, kWarnL),
      (DaySt.off, 'Off / leave', kMuted, kRowLine),
    ];
    final total = t == null ? 0 : t.people.where((p) => p.st != DaySt.unknown).length;
    final name = supabase.auth.currentUser?.userMetadata?['name'];
    final hour = DateTime.now().hour;
    final hello = hour < 12 ? 'Good morning' : hour < 17 ? 'Good afternoon' : 'Good evening';

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: 66,
        title: InkWell(
          onTap: widget.onReplayOpening,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$hello${name is String && name.trim().isNotEmpty ? ', ${name.trim()}' : ''}',
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            Text(
              '${DateFormat('EEEE, d MMMM').format(DateTime.now())}'
              '${!Access.isOwner && Access.outletName != null ? ' · ${Access.outletName}' : ''}',
              style: const TextStyle(fontSize: 14, color: kHeaderSub),
            ),
          ]),
        ),
        actions: [
          _searchBtn(widget.onSearch),
          const SizedBox(width: 10),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: reload,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
          children: [
            PageWidth(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (_error != null) ...[Strip(_error!, bg: kWarnL, fg: kWarn), const SizedBox(height: 10)],
                const TrialBanner(),
                DeviceRequestsBanner(key: _deviceBanner),
                StaffEventsBanner(key: _eventsBanner),
                LeaveOverdueBanner(key: _leaveBanner),

                // ---- today ----
                Box(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                  radius: 18,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Row(children: [
                      const Expanded(
                        child: Text('Today', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                      ),
                      TextButton(onPressed: () => widget.onTab(1), child: const Text('All staff ›')),
                    ]),
                    if (_loading)
                      const Padding(padding: EdgeInsets.all(18), child: Center(child: CircularProgressIndicator()))
                    else if (t != null && !t.featureOn)
                      const Strip('Live attendance is off. Turn on "Attendance messages to staff" in More → Settings.')
                    else ...[
                      if (total > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 4, bottom: 12),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: SizedBox(
                              height: 12,
                              child: Row(children: [
                                for (final c in cats)
                                  if (count(c.$1) > 0)
                                    Expanded(flex: count(c.$1), child: Container(color: c.$1 == DaySt.off ? const Color(0xFFC9C1B1) : c.$3)),
                              ]),
                            ),
                          ),
                        ),
                      Row(children: [
                        for (final c in cats)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 3),
                              child: Material(
                                color: _open == c.$1 ? c.$4 : kCard,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  side: BorderSide(color: _open == c.$1 ? c.$3 : kRowLine, width: 1.5),
                                ),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(12),
                                  onTap: () => setState(() => _open = _open == c.$1 ? null : c.$1),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 8),
                                    child: Column(children: [
                                      Text('${count(c.$1)}',
                                          style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: c.$3)),
                                      Text(c.$2, style: const TextStyle(fontSize: 13.5, color: kMuted, fontWeight: FontWeight.w600)),
                                    ]),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ]),
                      if (_open != null && t != null) _names(t, _open!, cats.firstWhere((c) => c.$1 == _open).$3),
                    ],
                  ]),
                ),
                const SizedBox(height: 12),

                // ---- quick buttons ----
                Row(children: [
                  _quick(Icons.receipt_long_outlined, 'Make salary', kTealL, kTealD, () => widget.onTab(2)),
                  _quick(Icons.payments_outlined, 'Give money', kPurpleL, kPurple, widget.onGiveMoney),
                  _quick(Icons.person_add_alt_1_outlined, 'Add staff', kBlueL, kBlue, widget.onAddStaff),
                  _quick(Icons.print_outlined, 'Reports', const Color(0xFFF1EEE6), kBrown, widget.onReports),
                ]),

                // ---- needs attention ----
                const Heading('Needs your attention'),
                Box(
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    if (_pinRequests.isNotEmpty)
                      _alertRow(
                        kBrown,
                        '${_pinRequests.length} staff forgot their PIN',
                        _pinRequests.map((q) => '${(q['staff'] as Map?)?['name'] ?? '?'}').join(', '),
                        'Approve',
                        openPinRequests,
                      ),
                    if (_outsideNow.isNotEmpty)
                      _alertRow(
                        kWarn,
                        '${_outsideNow.length} outside the shop',
                        _outsideNow.take(4).map((x) => '${x['name']} ${hm(x['mins'] as int)}').join(', '),
                        'Map',
                        () => Navigator.push(context, MaterialPageRoute(builder: (_) => const StaffMapPage())),
                      ),
                    _alertRow(
                      kTeal,
                      '${DateFormat('MMMM').format(salaryMonthNow())} salary: ${_salaryMade()} of ${_salaryExpected()} made',
                      'Make salary one staff at a time',
                      'Continue',
                      () => widget.onTab(2),
                    ),
                  ]),
                ),

                // ---- money numbers ----
                const Heading('Money'),
                Row(children: [
                  _stat('Paid this month', money(_paidThisMonth), kInk),
                  const SizedBox(width: 8),
                  _stat('Dues to pay', money(_dues), kTealD),
                  const SizedBox(width: 8),
                  _stat('Advance given', money(_advance), kPurple),
                ]),

                // ---- outlets ----
                Heading('Outlets · $_working staff working'),
                for (final o in _outlets) _outletCard(o, t),
                if (_locationOn) ...[
                  const SizedBox(height: 4),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const StaffMapPage())),
                    icon: const Icon(Icons.map_outlined),
                    label: const Text('Staff map · who is where'),
                  ),
                ],
              ]),
            ),
          ],
        ),
      ),
    );
  }

  int _salaryMade() => _outletNums.values.fold(0, (a, x) => a + ((x['saved'] as num?)?.toInt() ?? 0));
  int _salaryExpected() => _outletNums.values.fold(0, (a, x) {
        final withDays = (x['with_days'] as num?)?.toInt() ?? 0;
        return a + (withDays > 0 ? withDays : (x['working'] as num?)?.toInt() ?? 0);
      });

  Widget _names(TodayData t, DaySt st, Color color) {
    final list = t.people.where((p) => p.st == st).toList();
    if (list.isEmpty) {
      return const Padding(
        padding: EdgeInsets.only(top: 12),
        child: Text('No one', style: TextStyle(fontSize: 15.5, color: kMuted)),
      );
    }
    final outletName = {for (final o in _outlets) '${o['id']}': '${o['name']}'};
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(children: [
        for (final p in list.take(30))
          Container(
            decoration: const BoxDecoration(border: Border(top: BorderSide(color: kRowLine))),
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(children: [
              Initials('${p.staff['name']}', size: 36, bg: kSoft, fg: kInk2),
              const SizedBox(width: 10),
              Expanded(
                child: Text.rich(TextSpan(children: [
                  TextSpan(text: '${p.staff['name']}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  TextSpan(
                      text: '  ·  ${outletName['${p.staff['outlet_id']}'] ?? ''}',
                      style: const TextStyle(fontSize: 14, color: kMuted)),
                ])),
              ),
              Text(p.info, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: color)),
            ]),
          ),
        if (list.length > 30)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('+ ${list.length - 30} more', style: const TextStyle(color: kMuted)),
          ),
      ]),
    );
  }

  Widget _quick(IconData icon, String label, Color bg, Color fg, VoidCallback onTap) => Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(children: [
              Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(18)),
                child: Icon(icon, color: fg, size: 28),
              ),
              const SizedBox(height: 6),
              Text(label,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: kInk2)),
            ]),
          ),
        ),
      );

  Widget _alertRow(Color dot, String title, String sub, String action, VoidCallback onTap) => Container(
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: kRowLine))),
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        child: Row(children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              if (sub.isNotEmpty)
                Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, color: kMuted)),
            ]),
          ),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 42), padding: const EdgeInsets.symmetric(horizontal: 14)),
            onPressed: onTap,
            child: Text(action),
          ),
        ]),
      );

  Widget _stat(String label, String value, Color color) => Expanded(
        child: Box(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(fontSize: 13.5, color: kMuted)),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: color)),
            ),
          ]),
        ),
      );

  Widget _outletCard(Map<String, dynamic> o, TodayData? t) {
    final id = '${o['id']}';
    final x = _outletNums[id] ?? {};
    final working = (x['working'] as num?)?.toInt() ?? 0;
    final saved = (x['saved'] as num?)?.toInt() ?? 0;
    final withDays = (x['with_days'] as num?)?.toInt() ?? 0;
    final expected = withDays > 0 ? withDays : working;
    final inNow = t == null
        ? 0
        : t.people.where((p) => '${p.staff['outlet_id']}' == id && (p.st == DaySt.inside || p.st == DaySt.late)).length;
    final frac = expected == 0 ? 0.0 : (saved / expected).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Box(
        padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
        onTap: () => widget.onTab(2),
        child: Column(children: [
          Row(children: [
            Expanded(child: Text('${o['name']}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
            Text.rich(TextSpan(children: [
              TextSpan(text: '$inNow', style: const TextStyle(fontWeight: FontWeight.w800, color: kTealD)),
              TextSpan(text: ' of $working in now'),
            ]), style: const TextStyle(fontSize: 14.5, color: kMuted)),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(value: frac, minHeight: 7, backgroundColor: kRowLine, color: kTeal),
              ),
            ),
            const SizedBox(width: 10),
            Text('Salary $saved/$expected', style: const TextStyle(fontSize: 13.5, color: kMuted)),
          ]),
        ]),
      ),
    );
  }
}

/// Round search button for the top bars.
Widget _searchBtn(VoidCallback onTap) => searchButton(onTap);

Widget searchButton(VoidCallback onTap) => Material(
      color: kHeaderChip,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: const Tooltip(
          message: 'Find staff',
          child: SizedBox(width: 46, height: 46, child: Icon(Icons.search, color: Colors.white, size: 26)),
        ),
      ),
    );
