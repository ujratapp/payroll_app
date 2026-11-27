import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'config.dart';

// =========================================================
// Owner Home: "Ravi logged out at 3:40 pm" / "Ravi turned location off at 3:40 pm".
// Staff can still do it (Android allows it) but the owner knows at once.
// Stays until the owner taps OK (shows "back on" / "logged in again" when fixed).
// =========================================================
class StaffEventsBanner extends StatefulWidget {
  const StaffEventsBanner({super.key});

  @override
  State<StaffEventsBanner> createState() => StaffEventsBannerState();
}

class StaffEventsBannerState extends State<StaffEventsBanner> {
  List<Map<String, dynamic>> _events = [];

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    try {
      final r = await supabase.rpc('owner_staff_events');
      if (mounted) setState(() => _events = [for (final x in (r as List)) Map<String, dynamic>.from(x)]);
    } catch (_) {
      // database not on v27 yet
    }
  }

  Future<void> _ok() async {
    final ids = [for (final e in _events) e['id']];
    setState(() => _events = []);
    try {
      await supabase.rpc('owner_staff_events_seen', params: {'p_ids': ids});
    } catch (_) {}
  }

  String _time(dynamic v) {
    final d = DateTime.tryParse('${v ?? ''}')?.toLocal();
    if (d == null) return '';
    final now = DateTime.now();
    final sameDay = d.year == now.year && d.month == now.month && d.day == now.day;
    return sameDay ? DateFormat('h:mm a').format(d) : DateFormat('d MMM, h:mm a').format(d);
  }

  @override
  Widget build(BuildContext context) {
    if (_events.isEmpty) return const SizedBox.shrink();
    final open = _events.where((e) => e['resolved_at'] == null).length;
    final color = open > 0 ? Colors.red.shade700 : Colors.blueGrey.shade600;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: color.withValues(alpha: 0.06),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: color.withValues(alpha: 0.4)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(Icons.phonelink_erase_outlined, color: color),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  open > 0 ? 'Staff app: $open need${open == 1 ? 's' : ''} attention' : 'Staff app: all back to normal',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: color),
                ),
              ),
              TextButton(onPressed: _ok, child: const Text('OK')),
            ]),
            for (final e in _events)
              Padding(
                padding: const EdgeInsets.only(left: 34, bottom: 6, right: 8),
                child: Text.rich(TextSpan(children: [
                  TextSpan(text: '${e['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                  TextSpan(
                    text: '${switch (e['kind']) {
                      'logout' => ' logged out',
                      'location_off' => ' turned location off',
                      _ => ' turned off a permission',
                    }} at ${_time(e['at'])}',
                  ),
                  if (e['resolved_at'] != null)
                    TextSpan(
                      text: e['kind'] == 'logout'
                          ? '  ·  logged in again ${_time(e['resolved_at'])} ✓'
                          : '  ·  back on ${_time(e['resolved_at'])} ✓',
                      style: TextStyle(color: Colors.green.shade700),
                    ),
                  if ('${e['outlet'] ?? ''}'.isNotEmpty)
                    TextSpan(text: '  ·  ${e['outlet']}', style: TextStyle(color: Colors.grey.shade600)),
                ])),
              ),
          ]),
        ),
      ),
    );
  }
}

// =========================================================
// Owner Home: "Ravi wants to use UJRAT Staff on a new phone" → Approve / Reject.
// (Settings > "New phones need my approval")
// =========================================================
class DeviceRequestsBanner extends StatefulWidget {
  const DeviceRequestsBanner({super.key});

  @override
  State<DeviceRequestsBanner> createState() => DeviceRequestsBannerState();
}

class DeviceRequestsBannerState extends State<DeviceRequestsBanner> {
  List<Map<String, dynamic>> _req = [];

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    try {
      final r = await supabase.rpc('device_requests');
      if (mounted) setState(() => _req = [for (final x in (r as List)) Map<String, dynamic>.from(x)]);
    } catch (_) {
      // database not on v28 yet
    }
  }

  Future<void> _answer(dynamic id, bool ok) async {
    try {
      await supabase.rpc('answer_device_request', params: {'p_id': id, 'p_ok': ok});
    } catch (_) {}
    reload();
  }

  @override
  Widget build(BuildContext context) {
    if (_req.isEmpty) return const SizedBox.shrink();
    final color = Colors.indigo.shade700;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: color.withValues(alpha: 0.06),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: color.withValues(alpha: 0.4)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(Icons.phonelink_lock_outlined, color: color),
              const SizedBox(width: 10),
              Expanded(
                child: Text('${_req.length} new phone${_req.length == 1 ? '' : 's'} waiting for approval',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: color)),
              ),
              if (_req.length > 1)
                TextButton(onPressed: () => _answer(null, true), child: const Text('Approve all')),
            ]),
            for (final x in _req)
              Padding(
                padding: const EdgeInsets.only(left: 34, top: 4),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${x['name']}${'${x['outlet'] ?? ''}'.isEmpty ? '' : '  ·  ${x['outlet']}'}',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(
                        'New phone: ${x['model'] ?? 'unknown'}'
                        '${x['has_phone'] == true ? '\nReplaces: ${x['old_model'] ?? 'old phone'} (it will stop working)' : ''}',
                        style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                      ),
                    ]),
                  ),
                  IconButton(
                    tooltip: 'Reject',
                    icon: Icon(Icons.close, color: Colors.red.shade700),
                    onPressed: () => _answer(x['id'], false),
                  ),
                  FilledButton(onPressed: () => _answer(x['id'], true), child: const Text('Approve')),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}
