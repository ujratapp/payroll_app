import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'business_page.dart' show timeZones, currencies;
import 'config.dart';
import 'subscription.dart';

// =========================================================
// UJRAT admin only: client businesses.
// Create a business + its owner email. The owner then opens UJRAT,
// taps "First time? Create your password" with that email, and starts.
// Pause = the owner and their staff can no longer use UJRAT (data is kept).
// =========================================================
class ClientsPage extends StatefulWidget {
  const ClientsPage({super.key});

  @override
  State<ClientsPage> createState() => _ClientsPageState();
}

class _ClientsPageState extends State<ClientsPage> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _list = [];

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
      final r = await supabase.rpc('admin_businesses');
      setState(() {
        _list = [for (final x in (r as List)) Map<String, dynamic>.from(x)];
        _loading = false;
      });
    } on PostgrestException catch (e) {
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (_) {
      setState(() {
        _error = 'Could not load. Check internet.';
        _loading = false;
      });
    }
  }

  Future<String?> _askEmail(BuildContext ctx, String current) {
    final t = TextEditingController(text: current);
    return showDialog<String>(
      context: ctx,
      builder: (c) => AlertDialog(
        title: const Text('Change owner email'),
        content: SizedBox(
          width: 400,
          child: TextField(
            controller: t,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(labelText: 'Correct email', border: OutlineInputBorder()),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, t.text), child: const Text('Change')),
        ],
      ),
    );
  }

  /// p_new empty = remove. Shows the problem and returns false if it did not work.
  Future<bool> _changeOwner(dynamic business, String old, String nw) async {
    try {
      await supabase.rpc('admin_change_owner', params: {'p_business': business, 'p_old': old, 'p_new': nw});
      _toast(nw.isEmpty ? 'Owner removed.' : 'Email changed.');
      return true;
    } on PostgrestException catch (e) {
      _toast(e.message.contains('admin_change_owner') ? 'Run schema_v25.sql in Supabase first.' : e.message);
      return false;
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _create() async {
    final name = TextEditingController();
    final email = TextEditingController();
    var tz = 'Asia/Kolkata';
    var cur = 'INR';
    var plan = 'pro';
    var trialDays = 7;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('New client business'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Business name', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Owner email',
                    helperText: 'The owner signs in to UJRAT with this email',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: tz,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Time zone', border: OutlineInputBorder()),
                  items: [for (final z in timeZones) DropdownMenuItem(value: z.$1, child: Text(z.$2))],
                  onChanged: (v) => set(() => tz = v ?? tz),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: cur,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Currency', border: OutlineInputBorder()),
                  items: [for (final x in currencies) DropdownMenuItem(value: x.$1, child: Text(x.$2))],
                  onChanged: (v) => set(() => cur = v ?? cur),
                ),
                const SizedBox(height: 12),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'lite', label: Text('Lite')),
                    ButtonSegment(value: 'pro', label: Text('Pro')),
                  ],
                  selected: {plan},
                  onSelectionChanged: (v) => set(() => plan = v.first),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  initialValue: trialDays,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Free trial', border: OutlineInputBorder()),
                  items: const [
                    DropdownMenuItem(value: 7, child: Text('7 days free trial')),
                    DropdownMenuItem(value: 14, child: Text('14 days free trial')),
                    DropdownMenuItem(value: 30, child: Text('30 days free trial')),
                    DropdownMenuItem(value: 0, child: Text('No trial (already paid / no end date)')),
                  ],
                  onChanged: (v) => set(() => trialDays = v ?? 7),
                ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Create')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      await supabase.rpc('admin_create_business', params: {
        'p_name': name.text.trim(),
        'p_owner_email': email.text.trim(),
        'p_timezone': tz,
        'p_currency': cur,
        'p_plan': plan,
        'p_trial_days': trialDays,
      });
      _toast('Created. Tell the owner: open UJRAT → "First time? Create your password" with ${email.text.trim()}.');
      _load();
    } on PostgrestException catch (e) {
      _toast(e.message);
    }
  }

  Future<void> _edit(Map<String, dynamic> b) async {
    final name = TextEditingController(text: '${b['name']}');
    final notes = TextEditingController(text: '${b['notes'] ?? ''}');
    final owner = TextEditingController();
    var plan = '${b['plan']}';
    var active = b['active'] == true;
    final maxStaff = TextEditingController(text: b['max_staff'] == null ? '' : '${b['max_staff']}');
    var location = b['location_allowed'] == true;
    final owners = [for (final e in (b['owners'] as List? ?? [])) '$e'];
    var ownersChanged = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text('${b['name']}'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Business name', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'lite', label: Text('Lite')),
                    ButtonSegment(value: 'pro', label: Text('Pro')),
                  ],
                  selected: {plan},
                  onSelectionChanged: (v) => set(() => plan = v.first),
                ),
                const SizedBox(height: 6),
                Text(
                  plan == 'lite'
                      ? 'Lite: up to 15 staff, 1 outlet, phone punch only.'
                      : 'Pro: no limits, machine / phone / both.',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: maxStaff,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Staff limit (empty = plan default)',
                    hintText: 'e.g. 25',
                    border: OutlineInputBorder(),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Live staff location'),
                  subtitle: const Text('Staff map, Time at shop, outside / no-location alerts'),
                  value: location,
                  onChanged: (v) => set(() => location = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Active'),
                  subtitle: Text(active ? 'Owner and staff can use UJRAT' : 'Paused: nobody can log in (data is kept)'),
                  value: active,
                  onChanged: (v) => set(() => active = v),
                ),
                TextField(
                  controller: notes,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Notes (only you see this)',
                    hintText: 'e.g. paid till 31 Mar, phone number…',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                // free trial / paid until (changes at once)
                SubscriptionEditor(business: b, onChanged: () => ownersChanged = true),
                const SizedBox(height: 12),
                // owner logins: fix a wrong email or remove it
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Owner login emails', style: Theme.of(c).textTheme.titleSmall),
                ),
                for (final em in owners)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: const Icon(Icons.person_outline),
                    title: Text(em),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        tooltip: 'Change email',
                        icon: const Icon(Icons.edit_outlined),
                        onPressed: () async {
                          final n = await _askEmail(c, em);
                          if (n == null || n.trim().toLowerCase() == em) return;
                          if (await _changeOwner(b['id'], em, n.trim())) {
                            ownersChanged = true;
                            set(() => owners[owners.indexOf(em)] = n.trim().toLowerCase());
                          }
                        },
                      ),
                      IconButton(
                        tooltip: 'Remove this owner',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          if (await _changeOwner(b['id'], em, '')) {
                            ownersChanged = true;
                            set(() => owners.remove(em));
                          }
                        },
                      ),
                    ]),
                  ),
                const SizedBox(height: 8),
                TextField(
                  controller: owner,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Add another owner email (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok != true) {
      if (ownersChanged) _load();
      return;
    }
    try {
      await supabase.rpc('admin_update_business', params: {
        'p_id': b['id'],
        'p_name': name.text.trim(),
        'p_plan': plan,
        'p_active': active,
        'p_notes': notes.text.trim(),
        'p_max_staff': int.tryParse(maxStaff.text.trim()) ?? 0,
        'p_location': location,
      });
      if (owner.text.trim().isNotEmpty) {
        await supabase.rpc('admin_add_owner', params: {'p_business': b['id'], 'p_email': owner.text.trim()});
      }
      _toast('Saved.');
      _load();
    } on PostgrestException catch (e) {
      _toast(e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Clients (UJRAT admin)'),
        actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _loading || _error != null ? null : _create,
        icon: const Icon(Icons.add_business_outlined),
        label: const Text('New client'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(_error!.contains('admin_businesses') ? 'Run schema_v19.sql in Supabase first.' : _error!),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
                  children: [
                    const SupportPhoneCard(),
                    for (final b in _list)
                      Card(
                        color: b['active'] == true ? null : Colors.grey.shade200,
                        child: ListTile(
                          leading: Icon(Icons.storefront_outlined,
                              color: b['active'] == true ? Colors.teal : Colors.grey),
                          title: Text('${b['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text([
                            '${(b['plan'] ?? '').toString().toUpperCase()}  ·  ${b['staff']}${b['staff_limit'] != null ? ' of ${b['staff_limit']}' : ''} staff  ·  '
                                '${b['currency']}  ·  ${b['timezone']}',
                            'Owner: ${(b['owners'] as List? ?? []).join(', ')}',
                            subscriptionLine(b),
                            if (b['location_allowed'] == true) 'Live location: ON',
                            if (b['active'] != true) 'PAUSED',
                            if ((b['notes'] ?? '').toString().isNotEmpty) '${b['notes']}',
                            'Since ${DateFormat('d MMM yyyy').format(DateTime.parse('${b['created_at']}').toLocal())}',
                          ].join('\n')),
                          isThreeLine: true,
                          trailing: const Icon(Icons.edit_outlined),
                          onTap: () => _edit(b),
                        ),
                      ),
                  ],
                ),
    );
  }
}
