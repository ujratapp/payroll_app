import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'access.dart';
import 'backup.dart';
import 'clients_page.dart';
import 'config.dart';
import 'leave.dart';
import 'staff_events.dart';
import 'subscription.dart';
import 'notices_page.dart';
import 'payments_page.dart';
import 'salary_page.dart';
import 'staff_import_page.dart';
import 'staff_map_page.dart';
import 'time_at_shop_page.dart';
import 'staff_page.dart';
import 'team_page.dart';
import 'today_page.dart';

final _money = NumberFormat('#,##0');
final _inr = NumberFormat.decimalPattern('en_IN'); // 2,41,500
String _rs(double v) => '$cur${_inr.format(v.abs().round())}';
double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
DateTime _monthOf(dynamic v) {
  final d = DateTime.tryParse('${v ?? ''}') ?? DateTime(1900);
  return DateTime(d.year, d.month);
}

/// The month salary is usually being made for: last month (never before Nov 2026).
DateTime salaryMonthNow() {
  final now = DateTime.now();
  final last = DateTime(now.year, now.month - 1);
  final first = DateTime(2026, 11);
  return last.isBefore(first) ? first : last;
}

class _OutletStatus {
  final Map<String, dynamic> outlet;
  final int working;
  final int saved;
  final int expected;
  final bool hasAttendance;
  _OutletStatus(this.outlet, this.working, this.saved, this.expected, this.hasAttendance);
}

// =========================================================
// Home dashboard
// =========================================================
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool _loading = true;
  String? _error;
  double _paidThisMonth = 0;
  int _working = 0;
  double _dues = 0;
  double _advance = 0;
  List<_OutletStatus> _outletStatus = [];
  final DateTime _salaryMonth = salaryMonthNow();

  String? get _name {
    final n = supabase.auth.currentUser?.userMetadata?['name'];
    return n is String && n.trim().isNotEmpty ? n.trim() : null;
  }

  @override
  void initState() {
    super.initState();
    Access.reset();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_name == null) _askName();
    });
    _loadDash();
    _checkOutside();
    // Android "Pay staff" widget
    payShortcut.addListener(_openPayFromWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openPayFromWidget());
    _outsideTimer = Timer.periodic(const Duration(minutes: 2), (_) => _checkOutside());
  }

  // Staff outside their shop right now (red strip at the top)
  Timer? _outsideTimer;
  List<Map<String, dynamic>> _outsideNow = [];
  List<Map<String, dynamic>> _pinRequests = []; // staff who tapped "Forgot PIN"
  int _alertAfter = 10;
  bool _locationOn = false; // feature switch from Settings

  @override
  void dispose() {
    _outsideTimer?.cancel();
    payShortcut.removeListener(_openPayFromWidget);
    super.dispose();
  }

  void _openPayFromWidget() {
    if (!payShortcut.value || !mounted) return;
    payShortcut.value = false;
    _go(const PaymentsPage(openAdd: true));
  }

  final _leaveBanner = GlobalKey<LeaveOverdueBannerState>();
  final _eventsBanner = GlobalKey<StaffEventsBannerState>();
  final _deviceBanner = GlobalKey<DeviceRequestsBannerState>();

  Future<void> _checkOutside() async {
    _checkPinRequests(); // "Forgot PIN" requests from the staff app
    _leaveBanner.currentState?.reload(); // staff not back after leave
    _eventsBanner.currentState?.reload(); // staff logged out / location off
    _deviceBanner.currentState?.reload(); // new staff phones waiting for approval
    try {
      final st = await Access.settings('alert_after_min, location_enabled');
      _alertAfter = (st?['alert_after_min'] as num?)?.toInt() ?? 10;
      if (mounted) setState(() => _locationOn = st?['location_enabled'] == true);
      final r = await supabase.rpc('current_outside');
      final now = DateTime.now();
      final list = <Map<String, dynamic>>[];
      for (final x in (r as List)) {
        final since = DateTime.tryParse('${x['outside_since'] ?? ''}')?.toLocal();
        if (since == null) continue;
        final mins = now.difference(since).inMinutes;
        if (mins >= _alertAfter) list.add({'name': x['name'], 'mins': mins});
      }
      list.sort((a, b) => (b['mins'] as int).compareTo(a['mins'] as int));
      if (mounted) setState(() => _outsideNow = list);
    } catch (_) {
      // database not updated yet, or no internet: just don't show the strip
    }
  }

  Future<void> _checkPinRequests() async {
    try {
      final r = await supabase
          .from('pin_requests')
          .select('id, asked_at, staff(id, name, phone)')
          .isFilter('done_at', null)
          .order('asked_at');
      if (mounted) setState(() => _pinRequests = [for (final x in r) Map<String, dynamic>.from(x)]);
    } catch (_) {}
  }

  Future<void> _openPinRequests() async {
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, setD) {
        Future<void> close(Map<String, dynamic> q) async {
          await supabase.rpc('resolve_pin_request', params: {'p_id': q['id']});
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
                decoration: InputDecoration(
                  labelText: '4-digit PIN',
                  helperText: 'Mobile ${s['phone'] ?? ''}. Tell the staff member this PIN.',
                  border: const OutlineInputBorder(),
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
            if (mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('The PIN must be exactly 4 digits.')));
            }
            return;
          }
          try {
            await supabase.rpc('set_staff_pin', params: {'p_staff': s['id'], 'p_phone': s['phone'], 'p_pin': pin});
            await close(q);
            if (mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text('New PIN saved for ${s['name']}: $pin')));
            }
          } on PostgrestException catch (e) {
            if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
          }
        }

        return AlertDialog(
          title: const Text('PIN reset requests'),
          content: SizedBox(
            width: 420,
            child: _pinRequests.isEmpty
                ? const Text('No requests.')
                : ListView(shrinkWrap: true, children: [
                    for (final q in List<Map<String, dynamic>>.from(_pinRequests))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.key_outlined),
                        title: Text('${(q['staff'] as Map?)?['name'] ?? '?'}'),
                        subtitle: Text('${(q['staff'] as Map?)?['phone'] ?? ''}  ·  '
                            '${DateFormat('d MMM, h:mm a').format(DateTime.parse('${q['asked_at']}').toLocal())}'),
                        trailing: Wrap(spacing: 4, children: [
                          IconButton(
                              tooltip: 'Dismiss', icon: const Icon(Icons.close), onPressed: () => close(q)),
                          FilledButton(onPressed: () => newPin(q), child: const Text('New PIN')),
                        ]),
                      ),
                  ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
        );
      }),
    );
  }

  bool _dashLoaded = false;

  Future<void> _loadDash() async {
    setState(() {
      _loading = !_dashLoaded; // later refreshes keep the old numbers on screen
      _error = null;
    });
    try {
      if (!Access.loaded) await Access.load();
      if (Access.noAccess) {
        if (mounted) setState(() => _loading = false);
        return;
      }
      final db = DateFormat('yyyy-MM-dd');
      final now = DateTime.now();
      final thisMonth = DateTime(now.year, now.month);
      // Fast way: the server works out the numbers (database v30+), outlets at the same time
      Map<String, dynamic>? fast;
      List<Map<String, dynamic>> outlets;
      try {
        final res = await Future.wait<dynamic>([
          supabase.from('outlets').select().order('sort_order'),
          supabase.rpc('dashboard_numbers', params: {
            'p_salary_month': db.format(_salaryMonth),
            'p_today': db.format(now),
          }),
        ]);
        outlets = List<Map<String, dynamic>>.from(res[0] as List);
        fast = Map<String, dynamic>.from(res[1] as Map);
      } catch (_) {
        outlets = List<Map<String, dynamic>>.from(
            await supabase.from('outlets').select().order('sort_order'));
      }
      if (fast != null) {
        _paidThisMonth = _n(fast['paid_this_month']);
        _working = (fast['working'] as num?)?.toInt() ?? 0;
        _dues = _n(fast['dues']);
        _advance = _n(fast['advance']);
        final byId = {for (final x in (fast['outlets'] as List? ?? [])) '${x['id']}': x};
        _outletStatus = [
          for (final o in outlets)
            () {
              final x = byId['${o['id']}'] ?? {};
              final working = (x['working'] as num?)?.toInt() ?? 0;
              final withDays = (x['with_days'] as num?)?.toInt() ?? 0;
              return _OutletStatus(o, working, (x['saved'] as num?)?.toInt() ?? 0,
                  withDays > 0 ? withDays : working, x['has_att'] == true);
            }(),
        ];
        _dashLoaded = true;
        if (mounted) setState(() => _loading = false);
        return;
      }

      // Old way (database before v30)
      final staff = List<Map<String, dynamic>>.from(await supabase
          .from('staff')
          .select('id, outlet_id, active, opening_balance, opening_month'));
      final slips = List<Map<String, dynamic>>.from(
          await supabase.from('salary_slips').select('staff_id, month, closing_balance'));
      final pays = List<Map<String, dynamic>>.from(
          await supabase.from('payments').select('staff_id, amount, paid_on'));
      final att = List<Map<String, dynamic>>.from(await supabase
          .from('attendance_months')
          .select('staff_id, days_present')
          .eq('month', db.format(_salaryMonth)));

      // Paid this month and staff working
      _paidThisMonth = 0;
      for (final p in pays) {
        if (_monthOf(p['paid_on']) == thisMonth) _paidThisMonth += _n(p['amount']);
      }
      _working = staff.where((s) => s['active'] == true).length;

      // Balances after the last saved salary, minus money paid since
      _dues = 0;
      _advance = 0;
      for (final s in staff) {
        final id = s['id'];
        Map<String, dynamic>? last;
        for (final sl in slips) {
          if (sl['staff_id'] != id) continue;
          if (last == null || _monthOf(sl['month']).isAfter(_monthOf(last['month']))) last = sl;
        }
        double bal;
        DateTime from;
        if (last != null) {
          bal = _n(last['closing_balance']);
          final m = _monthOf(last['month']);
          from = DateTime(m.year, m.month + 1);
        } else {
          bal = _n(s['opening_balance']);
          from = s['opening_month'] == null ? DateTime(1900) : _monthOf(s['opening_month']);
        }
        for (final p in pays) {
          if (p['staff_id'] != id) continue;
          final d = DateTime.tryParse('${p['paid_on']}');
          if (d != null && !d.isBefore(from)) bal -= _n(p['amount']);
        }
        if (bal > 0) _dues += bal;
        if (bal < 0) _advance += -bal;
      }

      // Salary status per outlet for the salary month
      final daysBy = {for (final a in att) a['staff_id']: _n(a['days_present'])};
      _outletStatus = [
        for (final o in outlets)
          () {
            final ids = staff.where((s) => s['outlet_id'] == o['id']).map((s) => s['id']).toSet();
            final working =
                staff.where((s) => s['outlet_id'] == o['id'] && s['active'] == true).length;
            final saved = slips
                .where((sl) =>
                    ids.contains(sl['staff_id']) && _monthOf(sl['month']) == _salaryMonth)
                .length;
            final withDays = ids.where((id) => (daysBy[id] ?? 0) > 0).length;
            final hasAtt = ids.any((id) => daysBy.containsKey(id));
            return _OutletStatus(o, working, saved, withDays > 0 ? withDays : working, hasAtt);
          }(),
      ];
    } catch (e) {
      _error = e.toString();
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _askName() async {
    final ctrl = TextEditingController(text: _name ?? '');
    final name = await showDialog<String>(
      context: context,
      barrierDismissible: _name != null,
      builder: (c) => AlertDialog(
        title: const Text('Welcome! What should I call you?'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            hintText: 'e.g. Naeem',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(c, v),
        ),
        actions: [
          FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      await supabase.auth.updateUser(UserAttributes(data: {'name': name.trim()}));
      if (mounted) setState(() {});
    } catch (_) {}
  }


  /// Open a screen, then refresh the dashboard numbers when coming back.
  Future<void> _go(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    if (mounted) _loadDash();
  }

  // Make salary: attendance for all outlets, then choose outlet, then one by one.
  Future<void> _makeSalary() async {
    _go(const SalaryPage());
  }

  Widget _statusChip(_OutletStatus st) {
    late String text;
    late Color bg, fg;
    if (st.saved > 0 && st.saved >= st.expected) {
      text = 'Saved ✓';
      bg = Colors.green.shade50;
      fg = Colors.green.shade800;
    } else if (st.saved > 0) {
      text = '${st.saved} of ${st.expected} saved';
      bg = Colors.amber.shade50;
      fg = Colors.amber.shade900;
    } else if (st.hasAttendance) {
      text = 'Days in, not saved';
      bg = Colors.blue.shade50;
      fg = Colors.blue.shade800;
    } else {
      text = 'Not started';
      bg = Colors.grey.shade200;
      fg = Colors.grey.shade800;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
      child: Text(text, style: TextStyle(color: fg, fontSize: 12.5, fontWeight: FontWeight.w600)),
    );
  }

  // ---------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final hour = DateTime.now().hour;
    final hello = hour < 12 ? 'Good morning' : hour < 17 ? 'Good afternoon' : 'Good evening';
    final scheme = Theme.of(context).colorScheme;

    if (Access.expired) {
      return PlanEndedScreen(
        adminButton: Access.isPlatformAdmin
            ? OutlinedButton(
                onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ClientsPage())),
                child: const Text('Clients (UJRAT admin)'),
              )
            : null,
      );
    }
    if (Access.noAccess) {
      return Scaffold(
        appBar: AppBar(title: Image.asset(logoAsset, height: 30)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Access.paused ? Icons.pause_circle_outline : Icons.lock_outline,
                    size: 48, color: Colors.grey),
                const SizedBox(height: 12),
                Text(
                    Access.paused
                        ? '${Access.businessName}: account paused'
                        : '${Access.email} has no access yet.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Text(
                  Access.paused
                      ? 'This UJRAT account is paused. Your data is safe. Please contact UJRAT support to continue.'
                      : 'Ask the owner to add this email in UJRAT Settings → Logins.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                OutlinedButton(
                  onPressed: () {
                    Access.reset();
                    supabase.auth.signOut();
                  },
                  child: const Text('Sign out'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Image.asset(logoAsset, height: 30),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _loadDash,
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'name') _askName();
              if (v == 'backup') runExcelBackup(context);
              if (v == 'team') _go(const TeamPage()).then((_) => _checkOutside());
              if (v == 'clients') _go(const ClientsPage());
              if (v == 'out') {
                Access.reset();
                supabase.auth.signOut();
              }
            },
            itemBuilder: (_) => [
              if (Access.isOwner && Access.loaded)
                const PopupMenuItem(value: 'team', child: Text('Settings')),
              if (Access.isPlatformAdmin)
                const PopupMenuItem(value: 'clients', child: Text('Clients (UJRAT admin)')),
              const PopupMenuItem(value: 'backup', child: Text('Backup to Excel')),
              const PopupMenuItem(value: 'name', child: Text('Change my name')),
              const PopupMenuItem(value: 'out', child: Text('Sign out')),
            ],
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(builder: (context, box) {
          final narrow = box.maxWidth < 640;
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: RefreshIndicator(
                onRefresh: _loadDash,
                child: ListView(
                  // extra space at the bottom so nothing sits under the phone's buttons
                  padding: EdgeInsets.fromLTRB(
                      16, 8, 16, 32 + MediaQuery.of(context).padding.bottom),
                  children: [
                    // ---- greeting ----
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Text('Hey Dear ${_name ?? 'friend'} 👋',
                              style: Theme.of(context)
                                  .textTheme
                                  .headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.bold)),
                        ),
                        if (!narrow)
                          Text(DateFormat('d MMMM yyyy').format(DateTime.now()),
                              style: TextStyle(color: Colors.grey.shade700)),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text('$hello. What do you want to do today?',
                        style: Theme.of(context).textTheme.titleMedium),
                    if (!Access.isOwner && Access.outletName != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Row(children: [
                          const Icon(Icons.storefront_outlined, size: 18),
                          const SizedBox(width: 6),
                          Text('${Access.outletName} outlet',
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                        ]),
                      ),
                    const SizedBox(height: 16),

                    if (_pinRequests.isNotEmpty)
                      Card(
                        color: Colors.amber.shade50,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(color: Colors.amber.shade300),
                        ),
                        child: ListTile(
                          leading: Icon(Icons.key_outlined, color: Colors.amber.shade900),
                          title: Text(
                              '${_pinRequests.length} staff forgot their PIN',
                              style: const TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: Text(_pinRequests
                              .map((q) => '${(q['staff'] as Map?)?['name'] ?? '?'}')
                              .join('  ·  ')),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: _openPinRequests,
                        ),
                      ),
                    if (_outsideNow.isNotEmpty)
                      Card(
                        color: Colors.red.shade50,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(color: Colors.red.shade200),
                        ),
                        child: ListTile(
                          leading: Icon(Icons.warning_amber_rounded, color: Colors.red.shade700),
                          title: Text(
                            '${_outsideNow.length} outside the shop',
                            style: TextStyle(
                                color: Colors.red.shade800, fontWeight: FontWeight.bold),
                          ),
                          subtitle: Text(_outsideNow
                              .take(4)
                              .map((x) => '${x['name']} ${hm(x['mins'] as int)}')
                              .join('  ·  ')),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _go(const StaffMapPage()),
                        ),
                      ),

                    if (_error != null)
                      Card(
                        color: scheme.errorContainer,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text('Could not load the numbers: $_error'),
                        ),
                      ),

                    // ---- free trial / plan ending ----
                    const TrialBanner(),

                    // ---- new staff phones waiting for approval ----
                    DeviceRequestsBanner(key: _deviceBanner),

                    // ---- staff logged out / turned location off ----
                    StaffEventsBanner(key: _eventsBanner),

                    // ---- staff not back after leave ----
                    LeaveOverdueBanner(key: _leaveBanner),

                    // ---- today: who is in / absent (live punches) ----
                    Material(
                      color: const Color(0xFF2E7D32).withValues(alpha: 0.07),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: const Color(0xFF2E7D32).withValues(alpha: 0.35)),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => _go(const TodayPage()),
                        child: const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                          child: Row(children: [
                            Icon(Icons.today_outlined, color: Color(0xFF2E7D32)),
                            SizedBox(width: 12),
                            Expanded(
                              child: Text('Today · who is in, late or absent',
                                  style: TextStyle(fontWeight: FontWeight.w600)),
                            ),
                            Icon(Icons.chevron_right, color: Color(0xFF2E7D32)),
                          ]),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // ---- main actions (top) ----
                    _grid(narrow ? 2 : 4, narrow ? 1.35 : 2.0, [
                      _action(Icons.receipt_long, 'Make salary', 'By outlet, step by step',
                          const Color(0xFF00796B), _makeSalary, primary: true),
                      _action(Icons.currency_rupee, 'Add payment', 'Money given to staff',
                          const Color(0xFF1565C0), () => _go(const PaymentsPage(openAdd: true))),
                      _action(Icons.manage_accounts_outlined, 'Add / Edit staff', 'New staff or change details',
                          const Color(0xFF6A1B9A), _addEditStaff),
                      _action(Icons.print_outlined, 'Print reports', 'Payments, staff, sheet',
                          const Color(0xFF455A64), _reports),
                    ]),
                    const SizedBox(height: 18),

                    // ---- more: 8 tiles, 4 + 4, lined up with the 4 big buttons above ----
                    Text('More', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.grey.shade800)),
                    const SizedBox(height: 8),
                    _grid(4, narrow ? 0.95 : 3.4, [
                      _more(Icons.calculate_outlined, 'Re-calculate', const Color(0xFFEF6C00),
                          () => _go(const SalaryPage(focusSearch: true))),
                      _more(Icons.trending_up, 'Increment', const Color(0xFF2E7D32), _increment),
                      _more(Icons.people_alt_outlined, 'Staff list', const Color(0xFF5D4037),
                          () => _go(const StaffPage())),
                      _more(Icons.history, 'Payments', const Color(0xFF283593),
                          () => _go(const PaymentsPage())),
                      _more(Icons.table_chart_outlined, 'Salary sheet', const Color(0xFF00838F),
                          () => _go(const SalaryPage(openPdf: true))),
                      _more(Icons.logout, 'Staff left', const Color(0xFFC62828), _markLeft),
                      _more(Icons.campaign_outlined, 'Notices', const Color(0xFFAD1457),
                          () => _go(const NoticesPage())),
                      _more(Icons.person_search_outlined, 'Staff payments', const Color(0xFF546E7A),
                          () => _go(const StaffPaymentsPage())),
                    ]),
                    if (_locationOn) const SizedBox(height: 10),
                    if (_locationOn)
                    Material(
                      color: const Color(0xFF0277BD).withValues(alpha: 0.07),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: const Color(0xFF0277BD).withValues(alpha: 0.35)),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => _go(const StaffMapPage()),
                        child: const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                          child: Row(children: [
                            Icon(Icons.map_outlined, color: Color(0xFF0277BD)),
                            SizedBox(width: 12),
                            Expanded(
                              child: Text('Staff map · who is where',
                                  style: TextStyle(fontWeight: FontWeight.w600)),
                            ),
                            Icon(Icons.chevron_right, color: Color(0xFF0277BD)),
                          ]),
                        ),
                      ),
                    ),
                    const SizedBox(height: 22),

                    // ---- numbers ----
                    _grid(narrow ? 2 : 4, narrow ? 2.1 : 2.6, [
                      _stat('Paid this month', _loading ? '…' : _rs(_paidThisMonth)),
                      _stat('Staff working', _loading ? '…' : '$_working'),
                      _stat('Dues to pay', _loading ? '…' : _rs(_dues)),
                      _stat('Advance given', _loading ? '…' : _rs(_advance), red: true),
                    ]),
                    const SizedBox(height: 4),
                    Text('Dues and advance are as per the last saved salary, minus money paid since.',
                        style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
                    const SizedBox(height: 22),

                    // ---- outlets ----
                    Text('Salary status · ${DateFormat('MMMM yyyy').format(_salaryMonth)}',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    if (_loading)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (narrow)
                      // phone: one full-width row per outlet
                      Column(
                        children: [
                          for (final st in _outletStatus) ...[
                            _outletRow(st),
                            const SizedBox(height: 8),
                          ],
                        ],
                      )
                    else
                      _grid(_outletStatus.length.clamp(1, 5), 1.45, [
                        for (final st in _outletStatus) _outletCard(st),
                      ]),
                  ],
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _grid(int cols, double ratio, List<Widget> children) => GridView.count(
        crossAxisCount: cols,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: ratio,
        children: children,
      );

  Widget _stat(String label, String value, {bool red = false}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.grey.shade100,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(label, style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    color: red ? Colors.red.shade700 : null,
                  )),
            ),
          ],
        ),
      );

  Widget _outletCard(_OutletStatus st) => Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _go(SalaryPage(outletId: st.outlet['id'].toString())),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.grey.shade300),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(st.outlet['name'].toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Icon(Icons.people_alt_outlined, size: 15, color: Colors.grey.shade700),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text('${st.working} staff working',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
                    ),
                  ],
                ),
                const Spacer(),
                _statusChip(st),
              ],
            ),
          ),
        ),
      );

  /// Big main button: clear border, light shadow, coloured icon.
  Widget _action(IconData icon, String label, String sub, Color color, VoidCallback onTap,
      {bool primary = false}) {
    return Material(
      color: primary ? color : Colors.white,
      elevation: 2,
      shadowColor: Colors.black26,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: primary ? color : color.withValues(alpha: 0.55), width: 1.5),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircleAvatar(
                radius: 24,
                backgroundColor: primary ? Colors.white : color.withValues(alpha: 0.12),
                child: Icon(icon, size: 26, color: color),
              ),
              const SizedBox(height: 8),
              Text(label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: primary ? Colors.white : Colors.black87,
                  )),
              const SizedBox(height: 2),
              Text(sub,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: primary ? Colors.white70 : Colors.grey.shade600,
                  )),
            ],
          ),
        ),
      ),
    );
  }

  /// Smaller square button for "More".
  Widget _more(IconData icon, String label, Color color, VoidCallback onTap) => Material(
        color: Colors.white,
        elevation: 1,
        shadowColor: Colors.black26,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: color.withValues(alpha: 0.45), width: 1.2),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 26, color: color),
                const SizedBox(height: 6),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(label,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                ),
              ],
            ),
          ),
        ),
      );

  /// Phone: one outlet per full-width row.
  Widget _outletRow(_OutletStatus st) => Material(
        color: Colors.white,
        elevation: 1,
        shadowColor: Colors.black26,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: Colors.grey.shade300),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _go(SalaryPage(outletId: st.outlet['id'].toString())),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                const Icon(Icons.storefront_outlined, color: Color(0xFF00796B)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(st.outlet['name'].toString(),
                          style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold)),
                      Text('${st.working} staff working',
                          style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
                    ],
                  ),
                ),
                _statusChip(st),
                const SizedBox(width: 4),
                const Icon(Icons.chevron_right, color: Colors.grey),
              ],
            ),
          ),
        ),
      );


  // ---------------------------------------------------------
  // Print reports
  // ---------------------------------------------------------
  Future<void> _reports() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => Dialog(
        child: ConstrainedBox(
         constraints: const BoxConstraints(maxWidth: 500),
         child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
          child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('What do you want to print?',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: const Icon(Icons.history),
              title: const Text('Payments this month'),
              subtitle: const Text('Who took money and why, by outlet'),
              onTap: () => Navigator.pop(c, 'pay'),
            ),
            ListTile(
              leading: const Icon(Icons.receipt_long),
              title: const Text('Salary sheet'),
              subtitle: const Text('Days, salary, payments and balances, by outlet'),
              onTap: () => Navigator.pop(c, 'salary'),
            ),
            if (_locationOn)
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: const Text('Time at shop'),
              subtitle: const Text('Hours at shop / outside, by day or month'),
              onTap: () => Navigator.pop(c, 'time'),
            ),
            ListTile(
              leading: const Icon(Icons.people_alt_outlined),
              title: const Text('Staff list'),
              subtitle: const Text('Outlet, type, salary, joining date'),
              onTap: () => Navigator.pop(c, 'staff'),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('Cancel'),
              ),
            ),
          ],
          ),
         ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'pay') _go(const PaymentsPage(openPdf: true));
    if (choice == 'salary') _go(const SalaryPage(openPdf: true));
    if (choice == 'staff') _go(const StaffPage(openPdf: true));
    if (choice == 'time') _go(const TimeAtShopPage());
  }

  // ---------------------------------------------------------
  // Add / Edit staff
  // ---------------------------------------------------------
  Future<void> _addEditStaff() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text('What do you want to do?',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                ),
                ListTile(
                  leading: const Icon(Icons.person_add_alt_1, color: Color(0xFF6A1B9A)),
                  title: const Text('Add new staff'),
                  subtitle: const Text('Name, outlet, salary, photo'),
                  onTap: () => Navigator.pop(c, 'add'),
                ),
                ListTile(
                  leading: const Icon(Icons.upload_file, color: Color(0xFF6A1B9A)),
                  title: const Text('Add many staff from Excel'),
                  subtitle: const Text('Download the sample, fill it, upload it'),
                  onTap: () => Navigator.pop(c, 'excel'),
                ),
                ListTile(
                  leading: const Icon(Icons.edit_outlined, color: Color(0xFF6A1B9A)),
                  title: const Text('Edit a staff member'),
                  subtitle: const Text('Change name, outlet, salary, type, photo…'),
                  onTap: () => Navigator.pop(c, 'edit'),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('Cancel'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'add') {
      _go(const StaffPage(openAdd: true));
      return;
    }
    if (choice == 'excel') {
      _go(const StaffImportPage());
      return;
    }
    final s = await _pickStaff('Whose details do you want to change?', all: true);
    if (!mounted || s == null) return;
    final saved = await openStaffEditor(context, s);
    if (!mounted || !saved) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('${s['name']}: details updated')));
    _loadDash();
  }

  // ---------------------------------------------------------
  // Shared: choose one staff member
  // ---------------------------------------------------------
  Future<Map<String, dynamic>?> _pickStaff(String title, {bool all = false}) async {
    List<Map<String, dynamic>> staff;
    try {
      staff = all
          ? List<Map<String, dynamic>>.from(await supabase
              .from('staff')
              .select('*, outlets(name)')
              .order('active', ascending: false)
              .order('name'))
          : List<Map<String, dynamic>>.from(await supabase
              .from('staff')
              .select('id, name, empcode, monthly_salary, active, outlets(name)')
              .eq('active', true)
              .order('name'));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not load staff: $e')));
      }
      return null;
    }
    if (!mounted) return null;
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (c) {
        var q = '';
        return StatefulBuilder(builder: (c, setD) {
          final list = staff.where((s) {
            final t = q.trim().toLowerCase();
            return t.isEmpty ||
                s['name'].toString().toLowerCase().contains(t) ||
                (s['empcode'] ?? '').toString().contains(t);
          }).toList();
          return AlertDialog(
            title: Text(title),
            content: SizedBox(
              width: 420,
              height: 440,
              child: Column(
                children: [
                  TextField(
                    autofocus: true,
                    onChanged: (v) => setD(() => q = v),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Type a name',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView(
                      children: [
                        for (final s in list)
                          ListTile(
                            dense: true,
                            title: Text(s['name'].toString()),
                            subtitle: Text([
                              (s['outlets'] is Map ? s['outlets']['name'] : null) ?? 'No outlet',
                              if ((s['empcode'] ?? '').toString().isNotEmpty) 'Emp ${s['empcode']}',
                              '$cur${_money.format(s['monthly_salary'] ?? 0)}${payUnit(s)}',
                              if (s['active'] != true) staffStatus(s),
                            ].join('  ·  ')),
                            onTap: () => Navigator.pop(c, s),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            ],
          );
        });
      },
    );
  }

  // ---------------------------------------------------------
  // Increment
  // ---------------------------------------------------------
  Future<void> _increment() async {
    final s = await _pickStaff('Who gets the increment?');
    if (s == null || !mounted) return;
    final old = (s['monthly_salary'] as num?)?.toDouble() ?? 0;

    // Saved salary months, to work out arrears for a back-dated increment
    List<Map<String, dynamic>> slips = [];
    try {
      slips = List<Map<String, dynamic>>.from(await supabase
          .from('salary_slips')
          .select('month, monthly_salary, days_worked')
          .eq('staff_id', s['id'])
          .order('month'));
    } catch (_) {}
    if (!mounted) return;

    final now = DateTime.now();
    final thisMonth = DateTime(now.year, now.month);
    var from = DateTime(now.year, now.month, now.day); // exact start date
    final ctrl = TextEditingController();
    var byAmount = true;

    // Arrears for salary already made with the old salary. In the start month only the
    // days from the start date count (estimated: days left in the month, capped at days worked).
    double arrearsFor(double newSal, DateTime start) {
      final startMonth = DateTime(start.year, start.month);
      var a = 0.0;
      for (final sl in slips) {
        final m = _monthOf(sl['month']);
        if (m.isBefore(startMonth)) continue;
        final diff = newSal - _n(sl['monthly_salary']);
        if (diff <= 0) continue;
        var days = _n(sl['days_worked']);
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
            if (!_monthOf(sl['month']).isBefore(DateTime(start.year, start.month)))
              DateFormat('MMM').format(_monthOf(sl['month'])),
        ];

    final result = await showDialog<(double, DateTime, double)>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, setD) {
        final v = double.tryParse(ctrl.text.trim().replaceAll(',', ''));
        final newSal = v == null ? null : (byAmount ? old + v : v);
        final arrears = newSal == null ? 0.0 : arrearsFor(newSal, from);
        final aMonths = arrearMonths(from);
        return AlertDialog(
          title: Text('Increment for ${s['name']}'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Current salary: $cur${_money.format(old)} ${isDailyPay(s) ? 'a day' : 'a month'}',
                      style: const TextStyle(fontSize: 16)),
                  const SizedBox(height: 12),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, label: Text('Increase by')),
                      ButtonSegment(value: false, label: Text('New salary')),
                    ],
                    selected: {byAmount},
                    onSelectionChanged: (x) => setD(() => byAmount = x.first),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: ctrl,
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setD(() {}),
                    decoration: InputDecoration(
                      labelText: byAmount ? 'Increase by' : (isDailyPay(s) ? 'New daily wage' : 'New monthly salary'),
                      prefixText: '$cur ',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    icon: const Icon(Icons.event),
                    label: Text(
                      'Increment starts from: ${DateFormat('d MMMM yyyy').format(from)}'
                      '${DateTime(from.year, from.month).isBefore(thisMonth) ? '  (back date)' : ''}',
                    ),
                    onPressed: () async {
                      final d = await showDatePicker(
                        context: c,
                        initialDate: from,
                        firstDate: DateTime(now.year - 1, now.month, 1),
                        lastDate: DateTime(now.year + 1, now.month, 28),
                        helpText: 'Increment starts from',
                      );
                      if (d != null) setD(() => from = d);
                    },
                  ),
                  if (from.day > 1)
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text(
                        'In that month, days before this date are paid at the old salary '
                        'and days from this date at the new salary.',
                        style: TextStyle(fontSize: 12.5, color: Colors.grey),
                      ),
                    ),
                  const SizedBox(height: 14),
                  if (newSal != null && newSal > 0) ...[
                    Text(
                      '$cur${_money.format(old)}  →  $cur${_money.format(newSal)} ${isDailyPay(s) ? 'a day' : 'a month'}, '
                      'from ${DateFormat('d MMM yyyy').format(from)}',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    if (arrears > 0)
                      Container(
                        margin: const EdgeInsets.only(top: 10),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.green.shade50,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          'Back date: salary for ${aMonths.join(', ')} was already made with the old salary. '
                          'Arrears of $cur${_money.format(arrears)} will be added to the next salary.',
                          style: TextStyle(color: Colors.green.shade900),
                        ),
                      ),
                  ],
                  const SizedBox(height: 6),
                  const Text(
                    'Salaries not made yet use the new amount from the start month.',
                    style: TextStyle(fontSize: 12.5, color: Colors.grey),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(
              onPressed: newSal == null || newSal <= 0 || newSal == old
                  ? null
                  : () => Navigator.pop(c, (newSal, from, arrears)),
              child: const Text('Save increment'),
            ),
          ],
        );
      }),
    );
    if (result == null) return;
    final (newSal, start, arrears) = result;
    final db = DateFormat('yyyy-MM-dd');
    try {
      await supabase.from('salary_changes').insert({
        'staff_id': s['id'],
        'effective_month': db.format(DateTime(start.year, start.month)),
        'effective_date': db.format(start),
        'old_salary': old,
        'new_salary': newSal,
        'arrears': arrears,
      });
      await supabase.from('staff').update({'monthly_salary': newSal}).eq('id', s['id']);
      if (arrears > 0) {
        // Add the arrears to the first salary month not made yet.
        var target = salaryMonthNow();
        for (final sl in slips) {
          final m = _monthOf(sl['month']);
          if (!m.isBefore(target)) target = DateTime(m.year, m.month + 1);
        }
        await supabase.from('adjustments').insert({
          'staff_id': s['id'],
          'month': db.format(target),
          'kind': 'bonus',
          'amount': arrears,
          'note': 'Increment arrears (${arrearMonths(start).join(', ')})',
        });
      }
      _snack('${s['name']}: $cur${_money.format(newSal)} ${isDailyPay(s) ? 'a day' : 'a month'} from ${DateFormat('d MMM yyyy').format(start)}'
          '${arrears > 0 ? ' · arrears $cur${_money.format(arrears)} added to next salary' : ''}');
      _loadDash();
    } catch (e) {
      _snack('Could not save: $e');
    }
  }

  // ---------------------------------------------------------
  // Staff left
  // ---------------------------------------------------------
  Future<void> _markLeft() async {
    final s = await _pickStaff('Who has left?');
    if (s == null || !mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${s['name']} has left?'),
        content: const Text(
          'They will be hidden from staff and payment lists. '
          'Their balance and history are kept, and they come back automatically '
          'if they rejoin. You can still make their last salary slip.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Yes, has left')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await supabase.from('staff').update({'active': false, 'away_reason': 'Left'}).eq('id', s['id']);
      _snack('${s['name']} marked as left');
    } catch (e) {
      _snack('Could not save: $e');
    }
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }
}
