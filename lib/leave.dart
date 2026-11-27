import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';

// =========================================================
// Staff leave: the owner marks "on leave from .. to ..".
// While on leave: no absent / punch reminders to the staff phone, Today shows "Off / leave",
// the staff calendar shows the days as leave.
// After the leave: if the person has not come back, Home shows "Not back after leave".
// =========================================================

String _d(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
String _show(dynamic v) {
  final d = DateTime.tryParse('$v');
  return d == null ? '$v' : DateFormat('d MMM').format(d);
}

/// Mark (or extend) leave. Returns true when saved.
Future<bool> markLeaveDialog(BuildContext context, {required String staffId, required String name, Map? existing}) async {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  var from = DateTime.tryParse('${existing?['from_day'] ?? ''}') ?? today;
  var to = DateTime.tryParse('${existing?['to_day'] ?? ''}') ?? today.add(const Duration(days: 2));
  final reason = TextEditingController(text: '${existing?['reason'] ?? ''}');
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) {
        Future<void> pick(bool isFrom) async {
          final d = await showDatePicker(
            context: c,
            initialDate: isFrom ? from : to,
            firstDate: today.subtract(const Duration(days: 60)),
            lastDate: today.add(const Duration(days: 365)),
          );
          if (d == null) return;
          set(() {
            if (isFrom) {
              from = d;
              if (to.isBefore(from)) to = from;
            } else {
              to = d.isBefore(from) ? from : d;
            }
          });
        }

        final days = to.difference(from).inDays + 1;
        return AlertDialog(
          title: Text(existing == null ? 'Leave for $name' : 'Change leave of $name'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.flight_takeoff),
                title: const Text('First day of leave'),
                subtitle: Text(DateFormat('EEE, d MMM yyyy').format(from)),
                onTap: () => pick(true),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.flight_land),
                title: const Text('Last day of leave'),
                subtitle: Text('${DateFormat('EEE, d MMM yyyy').format(to)}  ·  $days day${days == 1 ? '' : 's'}\n'
                    'Expected back: ${DateFormat('EEE, d MMM').format(to.add(const Duration(days: 1)))}'),
                isThreeLine: true,
                onTap: () => pick(false),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: reason,
                decoration: const InputDecoration(
                  labelText: 'Reason (optional)',
                  hintText: 'e.g. going home, wedding, sick',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Text('If they do not come back on time, UJRAT will remind you on the Home screen.',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save leave')),
          ],
        );
      },
    ),
  );
  if (ok != true) return false;
  final row = {
    'staff_id': staffId,
    'from_day': _d(from),
    'to_day': _d(to),
    'reason': reason.text.trim().isEmpty ? null : reason.text.trim(),
    'returned_on': null,
  };
  try {
    if (existing == null) {
      await supabase.from('staff_leaves').insert(row);
    } else {
      await supabase.from('staff_leaves').update(row).eq('id', existing['id']);
    }
    return true;
  } on PostgrestException catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.message.contains('staff_leaves') ? 'Run schema_v26.sql in Supabase first.' : e.message)));
    }
    return false;
  }
}

/// Staff page: current / coming leaves of one person + "Mark leave".
class StaffLeaveCard extends StatefulWidget {
  final String staffId;
  final String name;
  const StaffLeaveCard({super.key, required this.staffId, required this.name});

  @override
  State<StaffLeaveCard> createState() => _StaffLeaveCardState();
}

class _StaffLeaveCardState extends State<StaffLeaveCard> {
  List<Map<String, dynamic>> _leaves = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final now = DateTime.now();
      final r = await supabase
          .from('staff_leaves')
          .select()
          .eq('staff_id', widget.staffId)
          .gte('to_day', _d(now.subtract(const Duration(days: 30))))
          .order('from_day', ascending: false)
          .limit(5);
      if (mounted) setState(() => _leaves = [for (final x in r) Map<String, dynamic>.from(x)]);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.beach_access_outlined),
        title: const Text('Leave'),
        subtitle: Text(_leaves.isEmpty ? 'No leave marked' : 'Tap a leave to change it'),
        trailing: OutlinedButton(
          onPressed: () async {
            if (await markLeaveDialog(context, staffId: widget.staffId, name: widget.name)) _load();
          },
          child: const Text('Mark leave'),
        ),
      ),
      for (final l in _leaves)
        Builder(builder: (context) {
          final to = DateTime.tryParse('${l['to_day']}') ?? today;
          final from = DateTime.tryParse('${l['from_day']}') ?? today;
          final state = l['returned_on'] != null
              ? 'came back'
              : to.isBefore(today)
                  ? 'ended'
                  : from.isAfter(today)
                      ? 'coming'
                      : 'on leave now';
          return ListTile(
            dense: true,
            contentPadding: const EdgeInsets.only(left: 40),
            title: Text('${_show(l['from_day'])} – ${_show(l['to_day'])}  ·  $state'),
            subtitle: l['reason'] == null ? null : Text('${l['reason']}'),
            onTap: () async {
              if (await markLeaveDialog(context, staffId: widget.staffId, name: widget.name, existing: l)) _load();
            },
            trailing: IconButton(
              tooltip: 'Delete this leave',
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                try {
                  await supabase.from('staff_leaves').delete().eq('id', l['id']);
                } catch (_) {}
                _load();
              },
            ),
          );
        }),
    ]);
  }
}

/// Home screen: "Not back after leave" (empty when nobody is late).
class LeaveOverdueBanner extends StatefulWidget {
  const LeaveOverdueBanner({super.key});

  @override
  State<LeaveOverdueBanner> createState() => LeaveOverdueBannerState();
}

class LeaveOverdueBannerState extends State<LeaveOverdueBanner> {
  List<Map<String, dynamic>> _late = [];

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    try {
      final r = await supabase.rpc('leave_overdue');
      if (mounted) setState(() => _late = [for (final x in (r as List)) Map<String, dynamic>.from(x)]);
    } catch (_) {
      // database not on v26 yet
    }
  }

  Future<void> _act(Map<String, dynamic> x) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${x['name']} is not back'),
        content: Text('Leave ended on ${_show(x['to_day'])}. Expected back on ${_show(x['due'])}'
            '${(x['days_late'] ?? 0) > 0 ? ' (${x['days_late']} day${x['days_late'] == 1 ? '' : 's'} late)' : ''}.\n\n'
            'No punch has come since then.'
            '${'${x['phone'] ?? ''}'.isEmpty ? '' : '\nPhone: ${x['phone']}'}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
          OutlinedButton(onPressed: () => Navigator.pop(c, 'extend'), child: const Text('Extend leave')),
          FilledButton(onPressed: () => Navigator.pop(c, 'back'), child: const Text('Came back ✓')),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'back') {
      final now = DateTime.now();
      try {
        await supabase.from('staff_leaves').update({'returned_on': _d(now)}).eq('id', x['leave_id']);
      } catch (_) {}
    } else {
      final l = await supabase.from('staff_leaves').select().eq('id', x['leave_id']).maybeSingle();
      if (!mounted || l == null) return;
      await markLeaveDialog(context, staffId: '${x['staff_id']}', name: '${x['name']}', existing: l);
    }
    reload();
  }

  @override
  Widget build(BuildContext context) {
    if (_late.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Colors.amber.shade50,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: Colors.amber.shade700.withValues(alpha: 0.5)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(Icons.event_busy_outlined, color: Colors.amber.shade900),
              const SizedBox(width: 10),
              Text('${_late.length} not back after leave',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.amber.shade900)),
            ]),
            for (final x in _late)
              ListTile(
                dense: true,
                contentPadding: const EdgeInsets.only(left: 34),
                title: Text('${x['name']}${'${x['outlet'] ?? ''}'.isEmpty ? '' : '  ·  ${x['outlet']}'}'),
                subtitle: Text('Was due back ${_show(x['due'])}'
                    '${(x['days_late'] ?? 0) > 0 ? '  ·  ${x['days_late']} day${x['days_late'] == 1 ? '' : 's'} late' : '  ·  today'}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _act(x),
              ),
          ]),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------
// Android home-screen widget "Pay staff": opens Payments → add payment.
// ---------------------------------------------------------
final payShortcut = ValueNotifier<bool>(false);
