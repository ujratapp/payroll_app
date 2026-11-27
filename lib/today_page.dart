import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'access.dart';
import 'config.dart';

// =========================================================
// Today: who is in, late, not punched yet, absent or off, by outlet.
// Uses the punches UJRAT reads from the biometric site every 10 minutes
// (Settings -> Attendance messages to staff must be ON).
// =========================================================
class TodayPage extends StatefulWidget {
  const TodayPage({super.key});

  @override
  State<TodayPage> createState() => _TodayPageState();
}

enum _St { inside, done, late, single, waiting, absent, off, noCode }

class _Row {
  final Map<String, dynamic> staff;
  final _St st;
  final String? inT;
  final String? outT;
  _Row(this.staff, this.st, this.inT, this.outT);
}

class _TodayPageState extends State<TodayPage> {
  bool _loading = true;
  String? _error;
  bool _featureOn = false;
  DateTime? _lastOk;
  List<Map<String, dynamic>> _outlets = [];
  final Map<String, List<_Row>> _byOutlet = {};
  String _filter = 'all'; // all / problem
  String _mode = 'biometric'; // biometric / phone / both

  static const _offCodes = {'WO', 'W', 'HL', 'H', 'WOP', 'L', 'CL', 'SL', 'EL', 'PL', 'LV', 'LEAVE', 'OD'};

  @override
  void initState() {
    super.initState();
    _load();
  }

  DateTime _at(DateTime day, String? hhmm) {
    final p = (hhmm ?? '10:00').split(':');
    return DateTime(day.year, day.month, day.day, int.tryParse(p[0]) ?? 10,
        int.tryParse(p.length > 1 ? p[1] : '0') ?? 0);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final dayStr =
          '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
      // Everything loads at the same time (much faster than one after another)
      final res = await Future.wait<dynamic>([
        Access.settings(),
        supabase.from('outlets').select().order('sort_order').order('name'),
        supabase.from('staff').select().eq('active', true).order('name'),
        supabase.from('daily_punches').select().eq('day', dayStr),
        // staff the owner marked on leave today
        supabase
            .from('staff_leaves')
            .select('staff_id')
            .lte('from_day', dayStr)
            .gte('to_day', dayStr)
            .then<List>((v) => v, onError: (_) => []),
      ]);
      final settings = res[0] as Map?;
      _mode = '${settings?['attendance_mode'] ?? 'biometric'}';
      final outlets = res[1] as List;
      final staff = res[2] as List;
      final punches = res[3] as List;
      final onLeave = <String>{for (final l in res[4] as List) '${l['staff_id']}'};
      final pByCode = <String, Map<String, dynamic>>{
        for (final p in punches) '${p['empcode']}': Map<String, dynamic>.from(p),
      };
      final outletById = {for (final o in outlets) o['id'] as String: Map<String, dynamic>.from(o)};

      _byOutlet.clear();
      for (final s in staff) {
        final o = outletById[s['outlet_id']];
        var code = '${s['empcode'] ?? ''}'.replaceFirst(RegExp(r'^0+'), '');
        // staff without a machine code punch from the phone (key "id:<staff id>")
        if (code.isEmpty && _mode != 'biometric') code = 'id:${s['id']}';
        final p = code.isEmpty ? null : pByCode[code];
        final inT = p?['in_time'] as String?;
        final outT = p?['out_time'] as String?;
        final status = '${p?['status'] ?? ''}'.toUpperCase();
        // the staff member's own shift, else the outlet's hours
        final open = _at(today, '${s['shift_start'] ?? o?['open_time'] ?? '10:00'}'.substring(0, 5));
        var close = _at(today, '${s['shift_end'] ?? o?['close_time'] ?? '23:00'}'.substring(0, 5));
        if (!close.isAfter(open)) close = close.add(const Duration(days: 1));
        _St st;
        final leaveToday = onLeave.contains('${s['id']}');
        if (code.isEmpty) {
          st = leaveToday ? _St.off : _St.noCode;
        } else if (inT != null && outT != null) {
          st = _St.done;
        } else if (inT != null || outT != null) {
          final t = _at(today, inT ?? outT);
          if (now.isAfter(close.add(const Duration(minutes: 15)))) {
            st = _St.single;
          } else if (t.isAfter(open.add(const Duration(minutes: 15)))) {
            st = _St.late;
          } else {
            st = _St.inside;
          }
        } else if (leaveToday || _offCodes.contains(status) || Access.weeklyOff.contains(today.weekday)) {
          st = _St.off;
        } else if (now.isAfter(open.add(const Duration(hours: 2)))) {
          st = _St.absent;
        } else {
          st = _St.waiting;
        }
        final key = '${s['outlet_id'] ?? ''}';
        _byOutlet.putIfAbsent(key, () => []).add(_Row(Map<String, dynamic>.from(s), st, inT, outT));
      }
      if (!mounted) return;
      setState(() {
        _outlets = [for (final o in outlets) Map<String, dynamic>.from(o)];
        _featureOn = settings?['punch_notices'] == true || _mode == 'phone';
        _lastOk = DateTime.tryParse('${settings?['etime_last_ok'] ?? ''}')?.toLocal();
        _loading = false;
      });
    } on PostgrestException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message.contains('daily_punches') ? 'Run schema_v15.sql in Supabase first.' : e.message;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Could not load. Check internet.';
          _loading = false;
        });
      }
    }
  }

  Future<void> _checkNow() async {
    try {
      await supabase.rpc('punch_check_now');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Checking the biometric site. New punches show here within 10 minutes.')));
      }
    } catch (_) {}
  }

  ({String label, Color color, IconData icon}) _look(_St st) => switch (st) {
        _St.inside => (label: 'In', color: Colors.green.shade700, icon: Icons.login),
        _St.done => (label: 'Done', color: Colors.teal.shade700, icon: Icons.check_circle_outline),
        _St.late => (label: 'Late', color: Colors.orange.shade800, icon: Icons.schedule),
        _St.single => (label: 'No punch out', color: Colors.deepOrange.shade700, icon: Icons.logout),
        _St.waiting => (label: 'Not punched yet', color: Colors.blueGrey.shade600, icon: Icons.hourglass_empty),
        _St.absent => (label: 'Absent', color: Colors.red.shade700, icon: Icons.cancel_outlined),
        _St.off => (label: 'Off / leave', color: Colors.purple.shade400, icon: Icons.beach_access_outlined),
        _St.noCode => (label: 'No machine code', color: Colors.grey, icon: Icons.help_outline),
      };

  // Today's phone punches of one person: time, distance from the shop, selfie
  Future<void> _showPhonePunches(Map<String, dynamic> s) async {
    List rows = [];
    try {
      final since = DateTime.now().subtract(const Duration(hours: 20)).toUtc().toIso8601String();
      rows = await supabase
          .from('app_punches')
          .select('at, kind, distance_m, selfie')
          .eq('staff_id', s['id'])
          .gte('at', since)
          .order('at');
    } catch (_) {}
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${s['name']}'),
        content: SizedBox(
          width: 320,
          child: rows.isEmpty
              ? const Text('No phone punches today (these came from the machine).')
              : ListView(shrinkWrap: true, children: [
                  for (final p in rows)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: p['selfie'] == null
                              ? Container(width: 90, height: 110, color: Colors.grey.shade200,
                                  child: const Icon(Icons.no_photography_outlined))
                              : Image.memory(base64Decode('${p['selfie']}'),
                                  width: 90, height: 110, fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => const SizedBox(width: 90, height: 110)),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            '${p['kind'] == 'in' ? 'Punch in' : 'Punch out'}\n'
                            '${_t(_hhmmLocal('${p['at']}'))}\n'
                            '${p['distance_m'] ?? '?'} m from the shop',
                          ),
                        ),
                      ]),
                    ),
                ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
      ),
    );
  }

  String _hhmmLocal(String iso) {
    final d = DateTime.tryParse(iso)?.toLocal();
    if (d == null) return '00:00';
    return '${d.hour}:${d.minute.toString().padLeft(2, '0')}';
  }

  bool _isProblem(_St st) => st == _St.late || st == _St.absent || st == _St.single || st == _St.waiting;

  String _t(String? hhmm) {
    if (hhmm == null) return '';
    final p = hhmm.split(':');
    final h = int.tryParse(p[0]) ?? 0;
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$h12:${p.length > 1 ? p[1] : '00'} ${h < 12 ? 'am' : 'pm'}';
  }

  @override
  Widget build(BuildContext context) {
    final all = _byOutlet.values.expand((x) => x).toList();
    int c(_St s) => all.where((r) => r.st == s).length;
    final counts = [
      (_St.inside, c(_St.inside) + c(_St.done)),
      (_St.late, c(_St.late)),
      (_St.waiting, c(_St.waiting)),
      (_St.absent, c(_St.absent)),
      (_St.single, c(_St.single)),
      (_St.off, c(_St.off)),
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Today'),
        actions: [
          IconButton(tooltip: 'Refresh', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                    children: [
                      if (_mode == 'phone')
                        Text('Phone punch (location + selfie). Tap a person to see their punch photos.',
                            style: TextStyle(color: Colors.grey.shade700))
                      else if (!_featureOn)
                        Card(
                          color: Colors.amber.shade50,
                          child: const ListTile(
                            leading: Icon(Icons.info_outline),
                            title: Text('Live punches are off'),
                            subtitle: Text('Turn on Settings → Attendance messages to staff. '
                                'Then UJRAT reads the biometric site every 10 minutes.'),
                          ),
                        )
                      else
                        Row(children: [
                          Expanded(
                            child: Text(
                              _lastOk == null
                                  ? 'Waiting for the first check…'
                                  : 'Punches checked at ${_t('${_lastOk!.hour}:${_lastOk!.minute.toString().padLeft(2, '0')}')}',
                              style: TextStyle(color: Colors.grey.shade700),
                            ),
                          ),
                          TextButton.icon(
                              onPressed: _checkNow, icon: const Icon(Icons.sync, size: 18), label: const Text('Check now')),
                        ]),
                      const SizedBox(height: 6),
                      Wrap(spacing: 6, runSpacing: 6, children: [
                        for (final (st, n) in counts)
                          if (n > 0 || st == _St.absent)
                            Chip(
                              avatar: Icon(_look(st).icon, size: 18, color: _look(st).color),
                              label: Text('${st == _St.inside ? 'Present' : _look(st).label}: $n'),
                              side: BorderSide(color: _look(st).color.withValues(alpha: 0.4)),
                            ),
                      ]),
                      const SizedBox(height: 6),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'all', label: Text('Everyone')),
                          ButtonSegment(value: 'problem', label: Text('Needs attention')),
                        ],
                        selected: {_filter},
                        onSelectionChanged: (v) => setState(() => _filter = v.first),
                      ),
                      const SizedBox(height: 8),
                      for (final o in [..._outlets, {'id': '', 'name': 'No outlet'}])
                        if ((_byOutlet['${o['id']}'] ?? []).any((r) => _filter == 'all' || _isProblem(r.st)))
                          Card(
                            margin: const EdgeInsets.only(bottom: 10),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                                  child: Text('${o['name']}',
                                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                                ),
                                for (final r in _byOutlet['${o['id']}']!
                                    .where((r) => _filter == 'all' || _isProblem(r.st)))
                                  ListTile(
                                    dense: true,
                                    onTap: _mode == 'biometric' || (r.inT == null && r.outT == null)
                                        ? null
                                        : () => _showPhonePunches(r.staff),
                                    leading: Icon(_look(r.st).icon, color: _look(r.st).color),
                                    title: Text('${r.staff['name']}'),
                                    subtitle: Text([
                                      if ((r.staff['designation'] ?? '').toString().isNotEmpty) '${r.staff['designation']}',
                                      if (r.inT != null) 'In ${_t(r.inT)}',
                                      if (r.outT != null) 'Out ${_t(r.outT)}',
                                    ].join('  ·  ')),
                                    trailing: Text(_look(r.st).label,
                                        style: TextStyle(color: _look(r.st).color, fontWeight: FontWeight.w600)),
                                  ),
                              ]),
                            ),
                          ),
                    ],
                  ),
                ),
    );
  }
}
