import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'access.dart';
import 'backup.dart';
import 'business_page.dart';
import 'google_tiles.dart';
import 'config.dart';
import 'publish_update_page.dart';
import 'shop_area_page.dart';

// =========================================================
// Outlets & logins (owner only)
// - Outlets: add, rename, remove
// - Logins: who can use UJRAT and what they can see
// =========================================================
class TeamPage extends StatefulWidget {
  const TeamPage({super.key});

  @override
  State<TeamPage> createState() => _TeamPageState();
}

class _TeamPageState extends State<TeamPage> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _outlets = [];
  List<Map<String, dynamic>> _users = [];
  Map<String, int> _staffCount = {};
  Map<String, dynamic>? _settings; // alert settings (null = database not updated yet)

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _outlets = List<Map<String, dynamic>>.from(
          await supabase.from('outlets').select().order('sort_order').order('name'));
      _users = List<Map<String, dynamic>>.from(await supabase
          .from('app_users')
          .select('email, role, outlet_id, outlets(name)')
          .order('role', ascending: false)
          .order('email'));
      try {
        _settings = await Access.settings();
      } catch (_) {
        _settings = null;
      }
      final staff =
          List<Map<String, dynamic>>.from(await supabase.from('staff').select('outlet_id'));
      _staffCount = {};
      for (final s in staff) {
        final k = '${s['outlet_id']}';
        _staffCount[k] = (_staffCount[k] ?? 0) + 1;
      }
    } on PostgrestException catch (e) {
      _error = e.message.contains('app_users')
          ? 'The database needs updating first. Run schema_v8.sql in Supabase, then come back.'
          : e.message;
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  void _toast(String t) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  // ---------------- Outlets ----------------
  Future<void> _editOutlet([Map<String, dynamic>? o]) async {
    final ctrl = TextEditingController(text: (o?['name'] ?? '').toString());
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(o == null ? 'Add outlet' : 'Rename outlet'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            labelText: 'Outlet name',
            hintText: 'e.g. Camp',
            border: OutlineInputBorder(),
          ),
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
      if (o == null) {
        var next = 1;
        for (final x in _outlets) {
          final so = (x['sort_order'] as num?)?.toInt() ?? 0;
          if (so >= next) next = so + 1;
        }
        await supabase.from('outlets').insert({'name': name.trim(), 'sort_order': next});
      } else {
        await supabase.from('outlets').update({'name': name.trim()}).eq('id', o['id']);
      }
      _load();
    } on PostgrestException catch (e) {
      _toast(e.code == '23505' ? 'An outlet with this name already exists.' : e.message);
    }
  }

  Future<void> _deleteOutlet(Map<String, dynamic> o) async {
    final n = _staffCount['${o['id']}'] ?? 0;
    if (n > 0) {
      _toast('${o['name']} still has $n staff. Move them to another outlet first '
          '(Add / Edit staff → Edit).');
      return;
    }
    final ok = await _confirm('Remove ${o['name']}?', 'This outlet has no staff. Remove it?');
    if (!ok) return;
    try {
      await supabase.from('outlets').delete().eq('id', o['id']);
      _load();
    } on PostgrestException catch (e) {
      _toast('Could not remove it: ${e.message}');
    }
  }

  String _hhmm(dynamic v) {
    final p = '${v ?? ''}'.split(':');
    if (p.length < 2) return '';
    final h = int.tryParse(p[0]) ?? 0;
    final m = p[1];
    final ap = h >= 12 ? 'pm' : 'am';
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return m == '00' ? '$h12$ap' : '$h12:$m$ap';
  }

  // ---------------- Google Maps key (UJRAT admin) ----------------
  Future<void> _googleKey() async {
    final ctl = TextEditingController(text: await GoogleTiles.key() ?? '');
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Google Maps key'),
        content: SizedBox(
          width: 440,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Paste the API key from Google Cloud (Map Tiles API). '
                'Leave empty to use the free OpenStreetMap again.'),
            const SizedBox(height: 12),
            TextField(
              controller: ctl,
              decoration: const InputDecoration(labelText: 'API key', border: OutlineInputBorder()),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save & test')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await supabase
          .from('platform_settings')
          .upsert({'key': 'google_maps_key', 'value': ctl.text.trim(), 'updated_at': DateTime.now().toIso8601String()});
      GoogleTiles.forget();
      if (ctl.text.trim().isEmpty) {
        _toast('Key removed. Maps use OpenStreetMap.');
        return;
      }
      final url = await GoogleTiles.urlTemplate(false);
      _toast(url != null
          ? 'Google Maps is working ✓'
          : 'Saved, but Google did not accept it: ${GoogleTiles.lastError ?? 'unknown error'}');
    } on PostgrestException catch (e) {
      _toast(e.message.contains('platform_settings') ? 'Run schema_v21.sql in Supabase first.' : e.message);
    }
  }

  // ---------------- Alerts (phone pop-ups) ----------------
  Future<void> _saveSettings(Map<String, dynamic> change) async {
    try {
      await Access.saveSettings(change);
      _load();
    } on PostgrestException catch (e) {
      _toast(e.message);
    }
  }

  Future<void> _makeTopic() async {
    final r = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final h = Object.hash(r, Access.email, DateTime.now()).abs().toRadixString(36);
    await _saveSettings({'alert_topic': 'ujrat-$r$h'});
  }

  Future<void> _testAlert() async {
    try {
      await supabase.rpc('send_test_alert');
      _toast('Test sent. It should pop up on your phone within a few seconds.');
    } on PostgrestException catch (e) {
      _toast(e.message);
    }
  }

  bool _feat(String k) => _settings?[k] == true;

  Widget _featuresCard() {
    if (_settings == null) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text('Run schema_v11.sql in Supabase to use these features.'),
        ),
      );
    }
    final loc = _feat('location_enabled') && Access.locationAllowed;
    return Card(
      child: Column(children: [
        // live staff location: only shown to clients UJRAT has switched it on for
        if (Access.locationAllowed) ...[
        SwitchListTile(
          secondary: const Icon(Icons.location_on_outlined),
          title: const Text('Staff location'),
          subtitle: const Text('Staff phones share their location; Staff map and Time at shop'),
          value: loc,
          onChanged: (v) => _saveSettings({'location_enabled': v}),
        ),
        const Divider(height: 1),
        SwitchListTile(
          secondary: const Icon(Icons.share_location),
          title: const Text('Outside-shop alerts (geofence)'),
          subtitle: Text(loc
              ? 'Pop-up and red warning when someone stays outside their shop'
              : 'Needs Staff location ON'),
          value: loc && _feat('outside_alerts'),
          onChanged: loc ? (v) => _saveSettings({'outside_alerts': v}) : null,
        ),
        const Divider(height: 1),
        SwitchListTile(
          secondary: const Icon(Icons.location_disabled_outlined),
          title: const Text('No-location alerts'),
          subtitle: Text(loc
              ? 'Pop-up when a phone sends no location in shop hours (off / GPS off)'
              : 'Needs Staff location ON'),
          value: loc && _feat('silent_alerts'),
          onChanged: loc ? (v) => _saveSettings({'silent_alerts': v}) : null,
        ),
        const Divider(height: 1),
        ],
        _attendanceModeTile(),
        const Divider(height: 1),
        if (_settings!.containsKey('device_approval'))
          SwitchListTile(
            secondary: const Icon(Icons.phonelink_lock_outlined),
            title: const Text('New phones need my approval'),
            subtitle: const Text('Each staff member can use UJRAT Staff on one phone only. '
                'Logging in on another phone waits for your Approve on the Home screen. '
                'Phones staff use today are already remembered.'),
            isThreeLine: true,
            value: _settings!['device_approval'] == true,
            onChanged: (v) => _saveSettings({'device_approval': v}),
          ),
        const Divider(height: 1),
        _punchNoticesTile(loc),
      ]),
    );
  }

  // How staff mark attendance: biometric machine, phone punch, or both
  Widget _attendanceModeTile() {
    final st = _settings!;
    if (!st.containsKey('attendance_mode')) {
      return const ListTile(
        leading: Icon(Icons.how_to_reg_outlined),
        title: Text('How staff mark attendance'),
        subtitle: Text('Run schema_v22.sql in Supabase to use phone punch.'),
      );
    }
    final mode = '${st['attendance_mode'] ?? 'biometric'}';
    if (Access.isLite) {
      return const ListTile(
        leading: Icon(Icons.how_to_reg_outlined),
        title: Text('How staff mark attendance: Phone'),
        subtitle: Text('Staff tap Punch In / Out in the UJRAT Staff app (inside the shop area, with a selfie). '
            'Biometric machine needs the Pro plan.'),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Row(children: [
          Icon(Icons.how_to_reg_outlined),
          SizedBox(width: 16),
          Text('How staff mark attendance', style: TextStyle(fontSize: 16)),
        ]),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'biometric', label: Text('Machine')),
            ButtonSegment(value: 'phone', label: Text('Phone')),
            ButtonSegment(value: 'both', label: Text('Both')),
          ],
          selected: {mode},
          onSelectionChanged: (v) => _saveSettings({'attendance_mode': v.first}),
        ),
        const SizedBox(height: 6),
        Text(
          switch (mode) {
            'phone' => 'Staff tap Punch In / Out in the UJRAT Staff app. It works only inside the shop area '
                '(mark it with the pin button next to each outlet below) and takes a selfie each time.',
            'both' => 'Staff with a machine code use the biometric machine. Staff without a code punch from the phone.',
            _ => 'Staff punch on the biometric machine (eTimeOffice).',
          },
          style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
        ),
      ]),
    );
  }

  // Attendance messages on staff phones (punch received / reminders / absent)
  Widget _punchNoticesTile(bool loc) {
    final st = _settings!;
    if (!st.containsKey('punch_notices')) {
      return const ListTile(
        leading: Icon(Icons.notifications_active_outlined),
        title: Text('Attendance messages to staff'),
        subtitle: Text('Run schema_v15.sql in Supabase to use this.'),
      );
    }
    final mode = '${st['attendance_mode'] ?? 'biometric'}';
    // phone punch does not need the biometric login
    final hasLogin = mode == 'phone' ||
        ('${st['etime_corp'] ?? ''}'.isNotEmpty && '${st['etime_user'] ?? ''}'.isNotEmpty);
    final on = _feat('punch_notices');
    final lastOk = DateTime.tryParse('${st['etime_last_ok'] ?? ''}')?.toLocal();
    final err = '${st['etime_last_error'] ?? ''}';
    String status;
    if (!hasLogin) {
      status = 'First save the biometric login: Make salary → Get attendance → Fetch from biometric.';
    } else if (!on) {
      status = 'Staff phones get: punch received, "punch now" 30 min after opening, '
          'absent 2 hours after opening, and "punch out" after closing.';
    } else if (mode == 'phone') {
      status = 'Working. Staff punch from the UJRAT Staff app.';
    } else if (err.isNotEmpty) {
      status = 'Problem: $err';
    } else if (lastOk != null) {
      final h = lastOk.hour % 12 == 0 ? 12 : lastOk.hour % 12;
      final m = lastOk.minute.toString().padLeft(2, '0');
      status = 'Working. Last check ${lastOk.day}/${lastOk.month} $h:$m ${lastOk.hour < 12 ? 'am' : 'pm'} '
          '(checks every 10 min).';
    } else {
      status = 'Starting… the first check happens within 10 minutes.';
    }
    if (on && !loc && Access.locationAllowed) status += '\nTip: turn Staff location ON so phones get messages even when UJRAT is closed.';
    return Column(children: [
      SwitchListTile(
        secondary: const Icon(Icons.notifications_active_outlined),
        title: const Text('Attendance messages to staff'),
        subtitle: Text(status,
            style: err.isNotEmpty && on ? TextStyle(color: Colors.red.shade700) : null),
        value: on && hasLogin,
        onChanged: hasLogin ? (v) => _saveSettings({'punch_notices': v}) : null,
      ),
      if (on && hasLogin && mode != 'phone')
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 12, bottom: 8),
            child: TextButton.icon(
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Check now'),
              onPressed: () async {
                try {
                  await supabase.rpc('punch_check_now');
                  _toast('Checking eTimeOffice now. Messages go out within 10 minutes.');
                  Future.delayed(const Duration(minutes: 4), () {
                    if (mounted) _load();
                  });
                } on PostgrestException catch (e) {
                  _toast(e.message);
                }
              },
            ),
          ),
        ),
    ]);
  }

  // the shop area is needed for live location and for phone punch
  bool get _shopAreaOn =>
      _feat('location_enabled') || '${_settings?['attendance_mode'] ?? 'biometric'}' != 'biometric';

  Widget _alertsCard() {
    final st = _settings;
    if (st == null) return const SizedBox.shrink();
    final topic = (st['alert_topic'] ?? '').toString();
    final after = (st['alert_after_min'] as num?)?.toInt() ?? 10;
    final silent = (st['silent_after_min'] as num?)?.toInt() ?? 30;
    final outsideOn = _feat('location_enabled') && _feat('outside_alerts');
    final silentOn = _feat('location_enabled') && _feat('silent_alerts');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (topic.isEmpty) ...[
              const Text('Connect your phone to receive the pop-ups.'),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: _makeTopic,
                icon: const Icon(Icons.notifications_active_outlined),
                label: const Text('Connect my phone'),
              ),
            ] else ...[
              const Text(
                'On your phone: install the free app "ntfy" from the Play Store, tap +, '
                'and subscribe to this name:',
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: Row(children: [
                  Expanded(
                    child: SelectableText(topic,
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  ),
                  IconButton(
                    tooltip: 'Copy',
                    icon: const Icon(Icons.copy),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: topic));
                      _toast('Copied');
                    },
                  ),
                ]),
              ),
              const SizedBox(height: 4),
              const Text('Keep this name private: anyone who has it can see the alerts.',
                  style: TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 12),
              if (outsideOn)
              Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                const Text('Alert when outside the shop for'),
                DropdownButton<int>(
                  value: [5, 10, 15, 20, 30, 60].contains(after) ? after : 10,
                  items: [
                    for (final m in [5, 10, 15, 20, 30, 60])
                      DropdownMenuItem(value: m, child: Text('$m min')),
                  ],
                  onChanged: (v) => _saveSettings({'alert_after_min': v}),
                ),
              ]),
              if (silentOn)
              Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                const Text('Alert when no location for'),
                DropdownButton<int>(
                  value: [30, 60, 120].contains(silent) ? silent : 30,
                  items: const [
                    DropdownMenuItem(value: 30, child: Text('30 min')),
                    DropdownMenuItem(value: 60, child: Text('1 hour')),
                    DropdownMenuItem(value: 120, child: Text('2 hours')),
                  ],
                  onChanged: (v) => _saveSettings({'silent_after_min': v}),
                ),
              ]),
              const SizedBox(height: 8),
              Wrap(spacing: 10, children: [
                OutlinedButton.icon(
                  onPressed: _testAlert,
                  icon: const Icon(Icons.send),
                  label: const Text('Send test'),
                ),
                TextButton(
                  onPressed: _makeTopic,
                  child: const Text('Make a new name'),
                ),
              ]),
              const SizedBox(height: 4),
              const Text(
                'Checked every 5 minutes, only during each shop\'s hours, '
                'for staff whose shop area is marked.',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ---------------- Factory reset ----------------
  Future<void> _factoryReset() async {
    // 1. What will happen + backup
    final step1 = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        icon: Icon(Icons.warning_amber_rounded, color: Colors.red.shade700, size: 40),
        title: const Text('Factory reset'),
        content: const Text(
          'This deletes ALL staff and ALL their data for good:\n'
          '• staff details and photos\n'
          '• payments, salaries, slips, increments\n'
          '• attendance and locations\n\n'
          'Outlets, logins and settings stay.\n\n'
          'This cannot be undone. Take an Excel backup first.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          OutlinedButton(
              onPressed: () => Navigator.pop(c, 'backup'),
              child: const Text('Backup to Excel first')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(c, 'go'),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (!mounted || step1 == null) return;
    if (step1 == 'backup') {
      await runExcelBackup(context);
      return;
    }

    // 2. Password + typed confirmation
    final pass = TextEditingController();
    final typed = TextEditingController();
    String? err;
    var busy = false;
    final done = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => StatefulBuilder(builder: (c, setD) {
        return AlertDialog(
          title: const Text('Confirm factory reset'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: pass,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: 'Your UJRAT password (${Access.email})',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: typed,
                decoration: const InputDecoration(
                  labelText: 'Type DELETE ALL',
                  border: OutlineInputBorder(),
                ),
              ),
              if (err != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(err!, style: const TextStyle(color: Colors.red)),
                ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: busy ? null : () => Navigator.pop(c, false),
                child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
              onPressed: busy
                  ? null
                  : () async {
                      if (typed.text.trim() != 'DELETE ALL') {
                        setD(() => err = 'Type DELETE ALL exactly (capital letters).');
                        return;
                      }
                      setD(() {
                        busy = true;
                        err = null;
                      });
                      try {
                        await supabase.auth
                            .signInWithPassword(email: Access.email, password: pass.text);
                      } catch (_) {
                        setD(() {
                          busy = false;
                          err = 'Wrong password.';
                        });
                        return;
                      }
                      try {
                        await supabase.rpc('factory_reset', params: {'p_confirm': 'DELETE ALL'});
                        if (c.mounted) Navigator.pop(c, true);
                      } on PostgrestException catch (e) {
                        setD(() {
                          busy = false;
                          err = e.message.contains('factory_reset')
                              ? 'Run schema_v12.sql in Supabase first.'
                              : e.message;
                        });
                      }
                    },
              child: Text(busy ? 'Deleting…' : 'Delete everything'),
            ),
          ],
        );
      }),
    );
    if (done == true && mounted) {
      _toast('Factory reset done. All staff and payment data is deleted.');
      _load();
    }
  }

  // ---------------- Logins ----------------
  Future<void> _editUser([Map<String, dynamic>? u]) async {
    final emailCtrl = TextEditingController(text: (u?['email'] ?? '').toString());
    const role = 'owner';
    const String? outletId = null;
    String? err;
    final saved = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, setD) {
        return AlertDialog(
          title: const Text('Give someone access'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: emailCtrl,
                    enabled: u == null,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'Their login email',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text('They will see everything in UJRAT, like you.',
                      style: TextStyle(color: Colors.grey.shade700)),
                  if (err != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(err!, style: const TextStyle(color: Colors.red)),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                final email = emailCtrl.text.trim().toLowerCase();
                if (!email.contains('@')) {
                  setD(() => err = 'Type their email.');
                  return;
                }
                try {
                  await supabase.from('app_users').upsert({
                    'email': email,
                    'role': role,
                    'outlet_id': outletId,
                  });
                  if (c.mounted) Navigator.pop(c, true);
                } on PostgrestException catch (e) {
                  setD(() => err = e.message);
                }
              },
              child: const Text('Save'),
            ),
          ],
        );
      }),
    );
    if (saved == true) _load();
  }

  Future<void> _deleteUser(Map<String, dynamic> u) async {
    if (u['email'] == Access.email) {
      _toast('You cannot remove yourself.');
      return;
    }
    final ok = await _confirm('Remove access?',
        '${u['email']} will not be able to see anything in UJRAT any more.');
    if (!ok) return;
    try {
      await supabase.from('app_users').delete().eq('email', u['email']);
      _load();
    } on PostgrestException catch (e) {
      _toast(e.message);
    }
  }

  Future<bool> _confirm(String title, String text) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Yes, remove')),
        ],
      ),
    );
    return r == true;
  }

  // ---------------- Screen ----------------
  Widget _header(String t, String sub, VoidCallback onAdd, String addLabel) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  Text(sub, style: TextStyle(color: Colors.grey.shade700)),
                ],
              ),
            ),
            FilledButton.icon(onPressed: onAdd, icon: const Icon(Icons.add), label: Text(addLabel)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: SafeArea(
        top: false,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_error!, textAlign: TextAlign.center),
                    ),
                  )
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 800),
                      child: ListView(
                        padding: EdgeInsets.fromLTRB(
                            16, 0, 16, 32 + MediaQuery.of(context).padding.bottom),
                        children: [
                          const Padding(
                            padding: EdgeInsets.fromLTRB(4, 16, 4, 8),
                            child: Text('Business',
                                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                          ),
                          BusinessCard(onChanged: () => setState(() {})),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('Features',
                                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                                Text('Turn each one on or off',
                                    style: TextStyle(color: Colors.grey.shade700)),
                              ],
                            ),
                          ),
                          _featuresCard(),
                          if (_feat('location_enabled') &&
                              (_feat('outside_alerts') || _feat('silent_alerts'))) ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('Alerts on your phone',
                                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                                  Text('Pop-ups through the free ntfy app',
                                      style: TextStyle(color: Colors.grey.shade700)),
                                ],
                              ),
                            ),
                            _alertsCard(),
                          ],
                          _header('Outlets', 'Places where your staff work', _editOutlet,
                              'Add outlet'),
                          if (_outlets.isEmpty)
                            const Card(
                              child: Padding(
                                padding: EdgeInsets.all(16),
                                child: Text('No outlets yet. Tap "Add outlet" to start.'),
                              ),
                            ),
                          for (final o in _outlets)
                            Card(
                              child: ListTile(
                                leading: const Icon(Icons.storefront_outlined),
                                title: Text('${o['name']}'),
                                subtitle: Text([
                                  '${_staffCount['${o['id']}'] ?? 0} staff',
                                  if (_shopAreaOn)
                                    o['fence_lat'] == null
                                        ? 'shop area not marked'
                                        : 'shop area ✓ · ${_hhmm(o['open_time'])}–${_hhmm(o['close_time'])}',
                                ].join('  ·  ')),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (_shopAreaOn)
                                    IconButton(
                                      tooltip: 'Shop area & hours',
                                      icon: Icon(Icons.share_location,
                                          color: o['fence_lat'] == null ? Colors.orange : Colors.teal),
                                      onPressed: () async {
                                        final ok = await Navigator.push<bool>(
                                          context,
                                          MaterialPageRoute(builder: (_) => ShopAreaPage(outlet: o)),
                                        );
                                        if (ok == true) _load();
                                      },
                                    ),
                                    IconButton(
                                      tooltip: 'Rename',
                                      icon: const Icon(Icons.edit_outlined),
                                      onPressed: () => _editOutlet(o),
                                    ),
                                    IconButton(
                                      tooltip: 'Remove',
                                      icon: const Icon(Icons.delete_outline),
                                      onPressed: () => _deleteOutlet(o),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          _header('Logins', 'Who can use UJRAT and what they see', _editUser,
                              'Give access'),
                          Card(
                            color: Colors.amber.shade50,
                            child: const Padding(
                              padding: EdgeInsets.all(12),
                              child: Text(
                                'To add a new person:\n'
                                '1. In Supabase → Authentication → Users → Add user → '
                                'Create new user: type their email and a password, tick '
                                '"Auto Confirm User".\n'
                                '2. Here, tap "Give access" and type the same email.\n'
                                'A login that is not on this list cannot see anything.',
                              ),
                            ),
                          ),
                          for (final u in _users)
                            Card(
                              child: ListTile(
                                leading: Icon(u['role'] == 'owner'
                                    ? Icons.admin_panel_settings_outlined
                                    : Icons.badge_outlined),
                                title: Text('${u['email']}'
                                    '${u['email'] == Access.email ? '  (you)' : ''}'),
                                subtitle: Text(u['role'] == 'owner'
                                    ? 'Owner · sees everything'
                                    : 'Outlet manager · ${u['outlets'] is Map ? u['outlets']['name'] : '—'} only'),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: 'Remove',
                                      icon: const Icon(Icons.delete_outline),
                                      onPressed: () => _deleteUser(u),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          const SizedBox(height: 24),
                          if (Platform.isWindows && Access.isPlatformAdmin) Card(
                            child: ListTile(
                              leading: const Icon(Icons.system_update_alt),
                              title: const Text('Publish app update',
                                  style: TextStyle(fontWeight: FontWeight.bold)),
                              subtitle: const Text(
                                  'Send a new UJRAT version to every computer and phone'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => Navigator.push(context,
                                  MaterialPageRoute(builder: (_) => const PublishUpdatePage())),
                            ),
                          ),
                          if (Access.isPlatformAdmin)
                            Card(
                              child: ListTile(
                                leading: const Icon(Icons.map_outlined),
                                title: const Text('Google Maps key (UJRAT admin)',
                                    style: TextStyle(fontWeight: FontWeight.bold)),
                                subtitle: const Text('Google map + satellite view on all UJRAT maps'),
                                trailing: const Icon(Icons.chevron_right),
                                onTap: _googleKey,
                              ),
                            ),
                          const SizedBox(height: 12),
                          Card(
                            color: Colors.red.shade50,
                            child: ListTile(
                              leading: Icon(Icons.restart_alt, color: Colors.red.shade700),
                              title: const Text('Factory reset',
                                  style: TextStyle(fontWeight: FontWeight.bold)),
                              subtitle: const Text(
                                  'Delete all staff and all payment data. Needs your password.'),
                              trailing: OutlinedButton(
                                onPressed: _factoryReset,
                                style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.red.shade700),
                                child: const Text('Reset'),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
      ),
    );
  }
}
