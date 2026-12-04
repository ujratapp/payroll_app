import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'access.dart';
import 'clients_page.dart';
import 'config.dart';
import 'home_tab.dart';
import 'leave.dart' show payShortcut;
import 'money_tab.dart';
import 'more_tab.dart';
import 'salary_flow.dart';
import 'staff_page.dart' show StaffAvatar;
import 'staff_tab.dart';
import 'subscription.dart';
import 'ui.dart';

// =========================================================
// The owner app after login: 5 tabs at the bottom (left side on a wide
// Windows screen): Home · Staff · Salary · Money · More.
// =========================================================
class AdminShell extends StatefulWidget {
  final VoidCallback onReplayOpening;
  const AdminShell({super.key, required this.onReplayOpening});

  @override
  State<AdminShell> createState() => _AdminShellState();
}

class _AdminShellState extends State<AdminShell> {
  int _tab = 0;
  final Set<int> _visited = {0}; // tabs are built the first time they are opened
  bool _ready = false;
  String? _error;
  final _homeKey = GlobalKey<HomeTabState>();
  final _staffKey = GlobalKey<StaffTabState>();
  final _moneyKey = GlobalKey<MoneyTabState>();

  @override
  void initState() {
    super.initState();
    _start();
    payShortcut.addListener(_payFromWidget);
  }

  @override
  void dispose() {
    payShortcut.removeListener(_payFromWidget);
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _ready = false;
      _error = null;
    });
    try {
      Access.reset();
      await Access.load();
    } catch (e) {
      _error = 'Could not connect: $e';
    }
    if (!mounted) return;
    setState(() => _ready = true);
    final n = supabase.auth.currentUser?.userMetadata?['name'];
    if (_error == null && !Access.noAccess && !(n is String && n.trim().isNotEmpty)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _askName());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _payFromWidget());
  }

  /// Android "Pay staff" widget: open Give money straight away.
  void _payFromWidget() {
    if (!payShortcut.value || !mounted || !_ready || Access.noAccess) return;
    payShortcut.value = false;
    _giveMoney();
  }

  Future<void> _askName() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('Welcome! What should I call you?'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'e.g. Naeem'),
          onSubmitted: (v) => Navigator.pop(c, v),
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('Save'))],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      await supabase.auth.updateUser(UserAttributes(data: {'name': name.trim()}));
      if (mounted) setState(() {});
    } catch (_) {}
  }

  void _select(int i) {
    setState(() => _tab = i);
    // keep numbers fresh when coming back to a tab
    if (i == 0) _homeKey.currentState?.reload();
    if (i == 1) _staffKey.currentState?.reload();
    if (i == 3) _moneyKey.currentState?.reload();
  }

  void _makeSalaryFor(String staffId) {
    setState(() => _tab = 2);
    salaryJump.value = staffId;
  }

  Future<void> _giveMoney() async {
    if (await openGiveMoney(context)) {
      _moneyKey.currentState?.reload();
      _homeKey.currentState?.reload();
      if (mounted) snack(context, 'Saved ✓ It comes off this month\'s salary.');
    }
  }

  Future<void> _addStaff() async {
    setState(() => _tab = 1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await _staffKey.currentState?.openAdd();
  }

  Future<void> _reports() async {
    setState(() => _tab = 4);
  }

  /// Find any staff member from any tab.
  Future<void> _search() async {
    List<Map<String, dynamic>> staff = [];
    Map<String, String> outlets = {};
    try {
      final res = await Future.wait<dynamic>([
        supabase.from('staff').select('id, name, phone, empcode, outlet_id, active, away_reason, designation, photo_path').order('name'),
        supabase.from('outlets').select('id, name'),
      ]);
      staff = List<Map<String, dynamic>>.from(res[0] as List);
      outlets = {for (final o in res[1] as List) '${o['id']}': '${o['name']}'};
    } catch (e) {
      if (mounted) snack(context, 'Could not load staff: $e');
      return;
    }
    if (!mounted) return;
    final id = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (c) {
        var q = '';
        return StatefulBuilder(builder: (c, set) {
          final t = q.trim().toLowerCase();
          final list = staff
              .where((s) => t.isEmpty
                  ? s['active'] == true
                  : '${s['name']} ${s['phone'] ?? ''} ${s['empcode'] ?? ''} ${outlets['${s['outlet_id']}'] ?? ''}'
                      .toLowerCase()
                      .contains(t))
              .take(40)
              .toList();
          return Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
            child: SizedBox(
              height: MediaQuery.of(c).size.height * 0.8,
              child: Column(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: TextField(
                    autofocus: true,
                    onChanged: (v) => set(() => q = v),
                    style: const TextStyle(fontSize: 17),
                    decoration: const InputDecoration(
                      hintText: 'Find staff: name, phone or outlet',
                      prefixIcon: Icon(Icons.search, size: 26),
                    ),
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      for (final s in list)
                        InkWell(
                          onTap: () => Navigator.pop(c, '${s['id']}'),
                          child: Container(
                            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: kRowLine))),
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Row(children: [
                              StaffAvatar(photoPath: s['photo_path'] as String?, name: '${s['name']}', radius: 21),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text('${s['name']}', style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600)),
                                  Text(
                                    [
                                      if ('${s['designation'] ?? ''}'.isNotEmpty) '${s['designation']}',
                                      outlets['${s['outlet_id']}'] ?? 'No outlet',
                                      if (s['active'] != true) staffStatus(s),
                                    ].join(' · '),
                                    style: const TextStyle(fontSize: 14, color: kMuted),
                                  ),
                                ]),
                              ),
                              const Icon(Icons.chevron_right, color: kMuted),
                            ]),
                          ),
                        ),
                    ],
                  ),
                ),
              ]),
            ),
          );
        });
      },
    );
    if (id == null || !mounted) return;
    setState(() => _tab = 1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await _staffKey.currentState?.openProfile(id);
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(backgroundColor: kBg, body: Center(child: CircularProgressIndicator()));
    }
    if (_error != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Strip(_error!, bg: kWarnL, fg: kWarn),
              const SizedBox(height: 12),
              FilledButton(onPressed: _start, child: const Text('Try again')),
              TextButton(
                onPressed: () {
                  Access.reset();
                  supabase.auth.signOut();
                },
                child: const Text('Sign out'),
              ),
            ]),
          ),
        ),
      );
    }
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
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Access.paused ? Icons.pause_circle_outline : Icons.lock_outline, size: 52, color: kMuted),
              const SizedBox(height: 12),
              Text(
                Access.paused ? '${Access.businessName}: account paused' : '${Access.email} has no access yet.',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Text(
                Access.paused
                    ? 'This UJRAT account is paused. Your data is safe. Please contact UJRAT support to continue.'
                    : 'Ask the owner to add this email in UJRAT Settings → Logins.',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 16),
              ),
              const SizedBox(height: 20),
              OutlinedButton(
                onPressed: () {
                  Access.reset();
                  supabase.auth.signOut();
                },
                child: const Text('Sign out'),
              ),
            ]),
          ),
        ),
      );
    }

    final pages = [
      HomeTab(
        key: _homeKey,
        onTab: _select,
        onGiveMoney: _giveMoney,
        onAddStaff: _addStaff,
        onReports: _reports,
        onSearch: _search,
        onReplayOpening: widget.onReplayOpening,
      ),
      StaffTab(key: _staffKey, onMakeSalary: _makeSalaryFor),
      const SalaryTab(),
      MoneyTab(key: _moneyKey),
      MoreTab(
        onPinRequests: () {
          setState(() => _tab = 0);
          _homeKey.currentState?.openPinRequests();
        },
        onChanged: () {
          _homeKey.currentState?.reload();
          _staffKey.currentState?.reload();
          _moneyKey.currentState?.reload();
        },
      ),
    ];
    const items = [
      (Icons.home_outlined, Icons.home, 'Home'),
      (Icons.people_alt_outlined, Icons.people_alt, 'Staff'),
      (Icons.receipt_long_outlined, Icons.receipt_long, 'Salary'),
      (Icons.payments_outlined, Icons.payments, 'Money'),
      (Icons.more_horiz, Icons.more_horiz, 'More'),
    ];
    _visited.add(_tab);
    final body = IndexedStack(
      index: _tab,
      children: [for (var i = 0; i < pages.length; i++) _visited.contains(i) ? pages[i] : const SizedBox.shrink()],
    );

    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth >= 900) {
        return Scaffold(
          body: Row(children: [
            NavigationRail(
              selectedIndex: _tab,
              onDestinationSelected: _select,
              labelType: NavigationRailLabelType.all,
              minWidth: 92,
              leading: Padding(
                padding: const EdgeInsets.only(top: 14, bottom: 10),
                child: Image.asset('assets/ujrat_icon.png', width: 46, height: 46, errorBuilder: (_, __, ___) => const SizedBox(height: 46)),
              ),
              destinations: [
                for (final it in items)
                  NavigationRailDestination(icon: Icon(it.$1), selectedIcon: Icon(it.$2), label: Text(it.$3)),
              ],
            ),
            const VerticalDivider(width: 1, color: kLine),
            Expanded(child: body),
          ]),
        );
      }
      return Scaffold(
        body: body,
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: _select,
          destinations: [
            for (final it in items) NavigationDestination(icon: Icon(it.$1), selectedIcon: Icon(it.$2), label: it.$3),
          ],
        ),
      );
    });
  }
}
