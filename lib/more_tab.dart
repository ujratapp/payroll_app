import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'access.dart';
import 'app_lock.dart';
import 'attendance_import_page.dart';
import 'backup.dart';
import 'clients_page.dart';
import 'config.dart';
import 'duplicates_page.dart';
import 'home_page.dart' show salaryMonthNow;
import 'money_tab.dart' show MoneyPrefs;
import 'notices_page.dart';
import 'payments_page.dart';
import 'publish_update_page.dart';
import 'salary_page.dart';
import 'slip_view.dart' show slipShowAbsent, loadSlipPrefs, setSlipShowAbsent;
import 'staff_import_page.dart';
import 'staff_map_page.dart';
import 'staff_page.dart';
import 'team_page.dart';
import 'time_at_shop_page.dart';
import 'today_page.dart';
import 'ui.dart';
import 'updater.dart' show checkForUpdate;

// =========================================================
// More: everything else, in 5 simple groups.
// =========================================================
class MoreTab extends StatefulWidget {
  final VoidCallback onPinRequests;
  final VoidCallback onChanged; // something may have changed: refresh the other tabs
  const MoreTab({super.key, required this.onPinRequests, required this.onChanged});

  @override
  State<MoreTab> createState() => _MoreTabState();
}

class _MoreTabState extends State<MoreTab> {
  String _version = '';

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((i) {
      if (mounted) setState(() => _version = 'v${i.version} (${i.buildNumber})');
    }).catchError((_) {});
    MoneyPrefs.load().then((_) {
      if (mounted) setState(() {});
    });
    loadSlipPrefs().then((_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _go(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    widget.onChanged();
  }

  Future<void> _advanceLimit() async {
    var pct = MoneyPrefs.limitPct;
    final ok = await openSheet<bool>(context,
        title: 'Advance limit',
        note: 'When giving money, UJRAT warns if the month\'s advances go over this part of the salary. '
            'You can still give it.',
        body: (c) => StatefulBuilder(
              builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final v in const [30, 40, 50, 60, 75, 100])
                    Pill(v == 100 ? 'Full salary' : '$v% of salary', selected: pct == v, onTap: () => set(() => pct = v)),
                ]),
                const SizedBox(height: 16),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
              ]),
            ));
    if (ok != true) return;
    MoneyPrefs.limitPct = pct;
    await MoneyPrefs.save();
    if (mounted) setState(() {});
  }

  Future<void> _changeName() async {
    final cur0 = supabase.auth.currentUser?.userMetadata?['name'];
    final ctrl = TextEditingController(text: cur0 is String ? cur0 : '');
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('What should I call you?'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'e.g. Naeem'),
          onSubmitted: (v) => Navigator.pop(c, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      await supabase.auth.updateUser(UserAttributes(data: {'name': name.trim()}));
      widget.onChanged();
    } catch (_) {}
  }

  Future<void> _signOut() async {
    if (!await askYesNo(context, 'Sign out?', 'Sign out of UJRAT on this device?', yes: 'Sign out')) return;
    Access.reset();
    await supabase.auth.signOut();
  }

  @override
  Widget build(BuildContext context) {
    final groups = <(String, Color, Color, List<(IconData, String, VoidCallback)>)>[
      (
        'Attendance',
        kTealL,
        kTealD,
        [
          (Icons.today_outlined, 'Today: who is in, late or absent', () => _go(const TodayPage())),
          (Icons.fingerprint, 'Get attendance from biometric', () => _go(AttendanceImportPage(expectedMonth: salaryMonthNow()))),
          (Icons.people_outline, 'Same person twice? (merge duplicates)', () => _go(const DuplicateStaffPage())),
          (Icons.map_outlined, 'Staff map', () => _go(const StaffMapPage())),
          (Icons.timer_outlined, 'Time at shop', () => _go(const TimeAtShopPage())),
        ]
      ),
      (
        'Reports',
        const Color(0xFFF1EEE6),
        kBrown,
        [
          (Icons.table_chart_outlined, 'Salary sheet (PDF)', () => _go(const SalaryPage(openPdf: true))),
          (Icons.history, 'Payments this month (PDF)', () => _go(const PaymentsPage(openPdf: true))),
          (Icons.people_alt_outlined, 'Staff list (PDF)', () => _go(const StaffPage(openPdf: true))),
          (Icons.download_outlined, 'Backup to Excel', () => runExcelBackup(context)),
        ]
      ),
      (
        'Staff app',
        kBlueL,
        kBlue,
        [
          (Icons.campaign_outlined, 'Notices to staff', () => _go(const NoticesPage())),
          (Icons.key_outlined, 'PIN requests', widget.onPinRequests),
          (Icons.upload_file_outlined, 'Add many staff from Excel', () => _go(const StaffImportPage())),
        ]
      ),
      (
        'Business',
        kPurpleL,
        kPurple,
        [
          if (Access.isOwner) (Icons.settings_outlined, 'Settings (outlets, logins, shop area…)', () => _go(const TeamPage())),
          (
            slipShowAbsent ? Icons.visibility_outlined : Icons.visibility_off_outlined,
            'Show absent days on slips · ${slipShowAbsent ? 'On' : 'Off'}',
            () async {
              await setSlipShowAbsent(!slipShowAbsent);
              if (mounted) setState(() {});
            }
          ),
          (Icons.speed_outlined, 'Advance limit · ${MoneyPrefs.limitPct == 100 ? 'full salary' : '${MoneyPrefs.limitPct}% of salary'}', _advanceLimit),
          if (Access.isOwner) (Icons.system_update_outlined, 'Publish app update', () => _go(const PublishUpdatePage())),
          if (Access.isPlatformAdmin) (Icons.business_outlined, 'Clients (UJRAT admin)', () => _go(const ClientsPage())),
          (Icons.receipt_long_outlined, 'Old salary screen (all at once)', () => _go(const SalaryPage())),
          (Icons.list_alt_outlined, 'Old payments list', () => _go(const PaymentsPage())),
        ]
      ),
      (
        'My account',
        kSoft,
        kInk2,
        [
          (Icons.badge_outlined, 'Change my name', _changeName),
          (Icons.fingerprint, 'Fingerprint lock · ${AppLock.enabled ? 'On' : 'Off'}', () async {
            await appLockDialog(context);
            if (mounted) setState(() {});
          }),
          (Icons.system_update_alt, 'Check for app update · ${_version.isEmpty ? '' : _version}', () => checkForUpdate(() => context, manual: true)),
          (Icons.logout, 'Sign out', _signOut),
        ]
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: 66,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('More', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          Text(Access.businessName.isEmpty ? 'Reports, settings and tools' : Access.businessName,
              style: const TextStyle(fontSize: 14, color: kHeaderSub)),
        ]),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 28),
        children: [
          PageWidth(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final g in groups) ...[
                Heading(g.$1),
                Box(
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    for (var i = 0; i < g.$4.length; i++)
                      InkWell(
                        onTap: g.$4[i].$3,
                        child: Container(
                          decoration: BoxDecoration(border: i == 0 ? null : const Border(top: BorderSide(color: kRowLine))),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          child: Row(children: [
                            Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(color: g.$2, borderRadius: BorderRadius.circular(11)),
                              child: Icon(g.$4[i].$1, color: g.$3, size: 22),
                            ),
                            const SizedBox(width: 14),
                            Expanded(child: Text(g.$4[i].$2, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w500))),
                            const Icon(Icons.chevron_right, color: kMuted),
                          ]),
                        ),
                      ),
                  ]),
                ),
              ],
              const SizedBox(height: 16),
              Center(
                child: Text('UJRAT $_version${Access.businessName.isEmpty ? '' : ' · ${Access.businessName}'}',
                    style: const TextStyle(fontSize: 13.5, color: kMuted)),
              ),
              if (curCode != 'INR') const SizedBox.shrink(),
            ]),
          ),
        ],
      ),
    );
  }
}
