import 'package:flutter/material.dart';

import 'config.dart';
import 'lang.dart';
import 'staff_app.dart' show sw;

// =========================================================
// UJRAT Staff: my attendance, one month at a time.
// Green = 2 punches, orange = 1 punch, red = absent, purple = off / leave.
// =========================================================
class StaffCalendarPage extends StatefulWidget {
  final String phone;
  final String pin;
  const StaffCalendarPage({super.key, required this.phone, required this.pin});

  @override
  State<StaffCalendarPage> createState() => _StaffCalendarPageState();
}

class _StaffCalendarPageState extends State<StaffCalendarPage> {
  late DateTime _month;
  bool _loading = true;
  String? _error;
  Map<int, Map<String, dynamic>> _days = {};
  int? _picked;

  Words get w => sw;

  @override
  void initState() {
    super.initState();
    final n = DateTime.now();
    _month = DateTime(n.year, n.month);
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _picked = null;
    });
    try {
      final r = await supabase.rpc('staff_calendar', params: {
        'p_phone': widget.phone,
        'p_pin': widget.pin,
        'p_month': '${_month.year}-${_month.month.toString().padLeft(2, '0')}-01',
      });
      if (r is Map && r['error'] != null) throw 'pin';
      final days = <int, Map<String, dynamic>>{};
      for (final d in (r is Map ? (r['days'] as List? ?? []) : [])) {
        days[(d['d'] as num).toInt()] = Map<String, dynamic>.from(d);
      }
      if (!mounted) return;
      setState(() {
        _days = days;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = w('err_internet');
          _loading = false;
        });
      }
    }
  }

  void _move(int by) {
    final m = DateTime(_month.year, _month.month + by);
    final now = DateTime.now();
    if (m.isAfter(DateTime(now.year, now.month))) return;
    setState(() => _month = m);
    _load();
  }

  Color? _color(String? s) => switch (s) {
        'full' => Colors.green.shade600,
        'single' => Colors.orange.shade700,
        'absent' => Colors.red.shade600,
        'off' => Colors.purple.shade300,
        _ => null,
      };

  String _label(String? s) => switch (s) {
        'full' => w('cal_full'),
        'single' => w('cal_single'),
        'absent' => w('cal_absent'),
        'off' => w('cal_off'),
        _ => w('cal_none'),
      };

  String _time(String? hhmm) {
    if (hhmm == null) return '-';
    final p = hhmm.split(':');
    final h = int.tryParse(p[0]) ?? 0;
    return '${h % 12 == 0 ? 12 : h % 12}:${p.length > 1 ? p[1] : '00'} ${h < 12 ? 'am' : 'pm'}';
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final isThisMonth = _month.year == now.year && _month.month == now.month;
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final firstWeekday = DateTime(_month.year, _month.month, 1).weekday; // 1 = Monday
    int count(String s) => _days.values.where((d) => d['s'] == s).length;
    final weekNames = w.weekdays;
    final picked = _picked == null ? null : _days[_picked];

    return Scaffold(
      appBar: AppBar(title: Text(w('my_attendance'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: [
          Row(children: [
            IconButton(onPressed: () => _move(-1), icon: const Icon(Icons.chevron_left)),
            Expanded(
              child: Text(
                w.month(_month),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            IconButton(
                onPressed: isThisMonth ? null : () => _move(1), icon: const Icon(Icons.chevron_right)),
          ]),
          if (_loading)
            const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
          else if (_error != null)
            Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center))
          else ...[
            Wrap(spacing: 6, runSpacing: 6, alignment: WrapAlignment.center, children: [
              for (final s in ['full', 'single', 'absent', 'off'])
                Chip(
                  visualDensity: VisualDensity.compact,
                  avatar: CircleAvatar(backgroundColor: _color(s), radius: 7),
                  label: Text('${_label(s)}: ${count(s)}'),
                ),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              for (final w in weekNames)
                Expanded(
                  child: Text(w,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey.shade700, fontSize: 12.5)),
                ),
            ]),
            const SizedBox(height: 4),
            GridView.count(
              crossAxisCount: 7,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 4,
              crossAxisSpacing: 4,
              children: [
                for (var i = 1; i < firstWeekday; i++) const SizedBox(),
                for (var d = 1; d <= daysInMonth; d++)
                  Builder(builder: (context) {
                    final s = _days[d]?['s'] as String?;
                    final c = _color(s);
                    final future = isThisMonth && d > now.day;
                    return InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: future ? null : () => setState(() => _picked = d),
                      child: Container(
                        decoration: BoxDecoration(
                          color: c?.withValues(alpha: 0.18) ?? Colors.grey.shade100,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: _picked == d ? Colors.black87 : (c ?? Colors.grey.shade300),
                            width: _picked == d ? 2 : 1,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Text('$d',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: future ? Colors.grey.shade400 : (c ?? Colors.grey.shade600),
                            )),
                      ),
                    );
                  }),
              ],
            ),
            const SizedBox(height: 12),
            if (_picked != null)
              Card(
                child: ListTile(
                  leading: CircleAvatar(backgroundColor: _color(picked?['s'] as String?) ?? Colors.grey, radius: 10),
                  title: Text('$_picked ${w.monthName(_month.month)}  ·  '
                      '${_label(picked?['s'] as String?)}'),
                  subtitle: Text(w('in_out', {
                    'in': _time(picked?['in'] as String?),
                    'out': _time(picked?['out'] as String?),
                  })),
                ),
              )
            else
              Text(w('cal_tap'),
                  textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade700)),
            const SizedBox(height: 8),
            Text(
              w('cal_note'),
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }
}
