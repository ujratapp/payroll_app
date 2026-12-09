import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'attendance_import_page.dart' show nameScore;
import 'config.dart';
import 'ui.dart';

// Finds staff that may be the same person entered twice, and merges them.
// Nothing is merged without asking: every pair is a "Same person?" question,
// and any two staff can also be merged by hand from a staff profile.

class DupPair {
  Map<String, dynamic> keep; // the one that stays
  Map<String, dynamic> remove; // the extra copy
  final double score;
  DupPair(this.keep, this.remove, this.score);
  String get key {
    final a = '${keep['id']}', b = '${remove['id']}';
    return a.compareTo(b) < 0 ? '$a|$b' : '$b|$a';
  }

  void swap() {
    final k = keep;
    keep = remove;
    remove = k;
  }
}

class DupPrefs {
  static Set<String> notSame = {};
  static bool _loaded = false;
  static Future<File> _file() async => File('${(await getApplicationSupportDirectory()).path}/ujrat_not_same.json');

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _file();
      if (await f.exists()) notSame = {for (final x in jsonDecode(await f.readAsString()) as List) '$x'};
    } catch (_) {}
  }

  static Future<void> add(String key) async {
    notSame.add(key);
    try {
      await (await _file()).writeAsString(jsonEncode(notSame.toList()));
    } catch (_) {}
  }
}

String _code(dynamic v) => (v ?? '').toString().trim().replaceFirst(RegExp(r'^0+'), '');

String _first(String name) =>
    name.toLowerCase().replaceAll(RegExp(r'[^a-z\s]'), ' ').trim().split(RegExp(r'\s+')).first;

double _sim(String a, String b) {
  if (a == b) return 1;
  final m = a.length > b.length ? a.length : b.length;
  if (m == 0) return 0;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final c = a[i - 1] == b[j - 1] ? 0 : 1;
      final x = prev[j] + 1, y = cur[j - 1] + 1, z = prev[j - 1] + c;
      cur[j] = x < y ? (x < z ? x : z) : (y < z ? y : z);
    }
    prev = cur;
  }
  return 1 - prev[b.length] / m;
}

/// payments + slips per staff id
Future<Map<String, int>> _history() async {
  final pays = await supabase.from('payments').select('staff_id');
  final slips = await supabase.from('salary_slips').select('staff_id');
  final n = <String, int>{};
  for (final p in [...(pays as List), ...(slips as List)]) {
    final id = '${p['staff_id']}';
    n[id] = (n[id] ?? 0) + 1;
  }
  return n;
}

Map<String, int> dupHistory = {};

/// All pairs that still need an answer: same (or nearly same) first name,
/// and not two different machine codes.
Future<List<DupPair>> findDuplicateStaff() async {
  await DupPrefs.load();
  final staff = [
    for (final s in await supabase.from('staff').select('*, outlets(name)')) Map<String, dynamic>.from(s)
  ];
  dupHistory = await _history();
  int hist(Map s) => dupHistory['${s['id']}'] ?? 0;

  final pairs = <DupPair>[];
  for (var i = 0; i < staff.length; i++) {
    for (var j = i + 1; j < staff.length; j++) {
      final a = staff[i], b = staff[j];
      final ca = _code(a['empcode']), cb = _code(b['empcode']);
      if (ca.isNotEmpty && cb.isNotEmpty) continue; // two machine codes = two people
      final fa = _first('${a['name']}'), fb = _first('${b['name']}');
      if (fa.length < 2 || fb.length < 2 || _sim(fa, fb) < 0.8) continue;
      final sc = nameScore('${a['name']}', '${b['name']}');
      // keep the one with payments/slips; if equal, the one without a machine code
      // (it was there first; the code comes from the other one)
      Map<String, dynamic> keep = a, remove = b;
      if (hist(b) > hist(a) || (hist(b) == hist(a) && cb.isEmpty && ca.isNotEmpty)) {
        keep = b;
        remove = a;
      }
      final p = DupPair(keep, remove, sc);
      if (DupPrefs.notSame.contains(p.key)) continue;
      pairs.add(p);
    }
  }
  pairs.sort((x, y) => y.score.compareTo(x.score));
  return pairs;
}

/// Moves everything of [remove] onto [keep], then deletes [remove].
/// Returns an error text, or null when done.
Future<String?> mergeStaff(Map<String, dynamic> keep, Map<String, dynamic> remove) async {
  final keepId = '${keep['id']}';
  final dupId = '${remove['id']}';
  final dupCode = (remove['empcode'] ?? '').toString().trim();
  final keepCode = (keep['empcode'] ?? '').toString().trim();
  String month(dynamic m) => '$m'.length >= 7 ? '$m'.substring(0, 7) : '$m';
  try {
    // ---- attendance: one row per month; days typed for the kept person stay
    final dupAtt = await supabase.from('attendance_months').select().eq('staff_id', dupId);
    final keepAtt = await supabase.from('attendance_months').select().eq('staff_id', keepId);
    final keepByMonth = {for (final a in keepAtt as List) month(a['month']): a};
    for (final a0 in dupAtt as List) {
      final old = keepByMonth[month(a0['month'])];
      final a = Map<String, dynamic>.from(a0)
        ..remove('id')
        ..remove('created_at')
        ..remove('updated_at')
        ..['staff_id'] = keepId;
      if (old != null) {
        if (a0['source'] != 'pdf') continue; // both typed: keep the kept person's row
        final machine = toNum(a0['pdf_days'] ?? a0['days_present']);
        final typed = toNum(old['days_present']);
        a['pdf_days'] = machine;
        if (typed > 0 && (typed - machine).abs() > 0.001) {
          a['days_present'] = typed;
          a['override_reason'] = 'Typed by hand';
        }
      }
      await supabase.from('attendance_months').upsert(a, onConflict: 'staff_id,month');
    }
    await supabase.from('attendance_months').delete().eq('staff_id', dupId);

    // ---- salary slips: one per month; a month the kept person already has stays as it is
    final dupSlips = await supabase.from('salary_slips').select('id, month').eq('staff_id', dupId);
    final keepSlips = await supabase.from('salary_slips').select('month').eq('staff_id', keepId);
    final keepSlipMonths = {for (final s in keepSlips as List) month(s['month'])};
    for (final s in dupSlips as List) {
      if (keepSlipMonths.contains(month(s['month']))) {
        await supabase.from('salary_slips').delete().eq('id', s['id']);
      } else {
        await supabase.from('salary_slips').update({'staff_id': keepId}).eq('id', s['id']);
      }
    }

    // ---- everything else simply moves
    await supabase.from('payments').update({'staff_id': keepId}).eq('staff_id', dupId);
    for (final t in [
      'adjustments',
      'salary_changes',
      'staff_leaves',
      'pin_requests',
      'daily_punches',
      'app_punches',
      'staff_locations',
      'staff_consents',
    ]) {
      try {
        await supabase.from(t).update({'staff_id': keepId}).eq('staff_id', dupId);
      } catch (_) {
        try {
          await supabase.from(t).delete().eq('staff_id', dupId);
        } catch (_) {}
      }
    }
    try {
      await supabase.from('staff_dp').delete().eq('staff_id', dupId);
    } catch (_) {}

    final gone = await supabase.from('staff').delete().eq('id', dupId).select('id');
    if ((gone as List).isEmpty) {
      return 'Everything was moved to ${keep['name']}, but the extra entry "${remove['name']}" '
          'could not be removed. Delete it from its Staff page.';
    }
    // the machine code goes to the person who stays
    if (keepCode.isEmpty && dupCode.isNotEmpty) {
      await supabase.from('staff').update({'empcode': dupCode}).eq('id', keepId);
    }
    return null;
  } catch (e) {
    return 'Could not finish the merge: $e';
  }
}

String _outlet(Map s) => s['outlets'] is Map ? '${s['outlets']['name']}' : 'No outlet';

// =========================================================
class DuplicateStaffPage extends StatefulWidget {
  const DuplicateStaffPage({super.key});
  @override
  State<DuplicateStaffPage> createState() => _DuplicateStaffPageState();
}

class _DuplicateStaffPageState extends State<DuplicateStaffPage> {
  List<DupPair>? _pairs;
  String? _error;
  final Set<String> _busy = {};
  int _merged = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await findDuplicateStaff();
      if (mounted) setState(() => _pairs = p);
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not load staff: $e');
    }
  }

  Future<void> _same(DupPair p) async {
    setState(() => _busy.add(p.key));
    final err = await mergeStaff(p.keep, p.remove);
    if (!mounted) return;
    setState(() {
      _busy.remove(p.key);
      if (err == null) {
        _merged++;
        // pairs that involved the removed person are gone too
        _pairs!.removeWhere((x) => x.keep['id'] == p.remove['id'] || x.remove['id'] == p.remove['id']);
      }
    });
    snack(context, err ?? 'Merged into ${p.keep['name']}.', seconds: err == null ? 4 : 9);
  }

  Future<void> _notSame(DupPair p) async {
    await DupPrefs.add(p.key);
    if (mounted) setState(() => _pairs!.remove(p));
  }

  Widget _person(String label, Map<String, dynamic> s, Color color) {
    final sal = toNum(s['monthly_salary']);
    final code = (s['empcode'] ?? '').toString().trim();
    final h = dupHistory['${s['id']}'] ?? 0;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: TextStyle(fontSize: 13.5, color: color, fontWeight: FontWeight.w700)),
      const SizedBox(height: 2),
      Text('${s['name']}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: kInk)),
      Text(
        [
          _outlet(s),
          if (sal > 0) '${money(sal)} / month',
          code.isEmpty ? 'no machine code' : 'machine code $code',
          h == 0 ? 'no payments or slips' : '$h payments/slips',
          if (s['active'] != true) 'not working',
        ].join(' · '),
        style: const TextStyle(fontSize: 14.5, color: kMuted),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final pairs = _pairs;
    return Scaffold(
      appBar: AppBar(title: const Text('Same person twice?')),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(20), child: Text(_error!)))
          : pairs == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 30),
                  children: [
                    PageWidth(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Strip(
                          pairs.isEmpty
                              ? (_merged > 0 ? 'All done. $_merged merged.' : 'No similar names found.')
                              : 'Staff with similar names. Answer each one. "Yes" moves all payments, slips and days '
                                  'to the one marked KEEP and removes the other. Not in this list? Open the staff '
                                  'in Staff and use "Merge with another staff".',
                          icon: Icons.info_outline,
                        ),
                        const SizedBox(height: 12),
                        for (final p in pairs) ...[
                          Box(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                              _person('KEEP', p.keep, kTealD),
                              const Divider(height: 22),
                              _person('REMOVE (extra copy)', p.remove, kWarn),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton.icon(
                                  onPressed: () => setState(p.swap),
                                  icon: const Icon(Icons.swap_vert, size: 20),
                                  label: const Text('Keep the other one instead'),
                                ),
                              ),
                              const Text('Same person?',
                                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: kInk)),
                              const SizedBox(height: 8),
                              if (_busy.contains(p.key))
                                const LinearProgressIndicator()
                              else
                                Row(children: [
                                  Expanded(
                                    child: OutlinedButton(
                                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                                      onPressed: () => _notSame(p),
                                      child: const Text('No, different people'),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: FilledButton(
                                      style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                                      onPressed: () => _same(p),
                                      child: const Text('Yes, same — merge'),
                                    ),
                                  ),
                                ]),
                            ]),
                          ),
                          const SizedBox(height: 12),
                        ],
                      ]),
                    ),
                  ],
                ),
    );
  }
}

// =========================================================
/// From a staff profile: pick the other entry of the same person and merge it
/// into this one. Returns true when merged.
Future<bool> mergeWithAnother(BuildContext context, Map<String, dynamic> keep) async {
  final all = [
    for (final s in await supabase.from('staff').select('*, outlets(name)'))
      if ('${s['id']}' != '${keep['id']}') Map<String, dynamic>.from(s)
  ]..sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
  if (!context.mounted) return false;
  final q = TextEditingController();
  final picked = await showDialog<Map<String, dynamic>>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) {
        final t = q.text.trim().toLowerCase();
        final list = all.where((s) => t.isEmpty || '${s['name']} ${_outlet(s)}'.toLowerCase().contains(t)).toList();
        return AlertDialog(
          title: Text('Which entry is also ${keep['name']}?', style: const TextStyle(fontSize: 19)),
          content: SizedBox(
            width: 440,
            height: 460,
            child: Column(children: [
              TextField(
                controller: q,
                autofocus: true,
                onChanged: (_) => set(() {}),
                decoration: const InputDecoration(hintText: 'Search name', prefixIcon: Icon(Icons.search)),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ListView(children: [
                  for (final s in list)
                    ListTile(
                      title: Text('${s['name']}', style: const TextStyle(fontSize: 16.5)),
                      subtitle: Text([
                        _outlet(s),
                        if ((s['empcode'] ?? '').toString().trim().isNotEmpty) 'code ${s['empcode']}',
                        if (s['active'] != true) 'not working',
                      ].join(' · ')),
                      onTap: () => Navigator.pop(c, s),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel'))],
        );
      },
    ),
  );
  if (picked == null || !context.mounted) return false;
  final hist = await _history();
  if (!context.mounted) return false;
  final h = hist['${picked['id']}'] ?? 0;
  final ok = await askYesNo(
    context,
    'Merge "${picked['name']}" into ${keep['name']}?',
    '${keep['name']} (${_outlet(keep)}) stays.\n\n'
        '"${picked['name']}" (${_outlet(picked)}) is removed, and its ${h == 0 ? 'attendance' : '$h payments/slips and attendance'} '
        'move to ${keep['name']}.'
        '${(keep['empcode'] ?? '').toString().trim().isEmpty && (picked['empcode'] ?? '').toString().trim().isNotEmpty ? '\n\nMachine code ${picked['empcode']} moves to ${keep['name']}.' : ''}'
        '\n\nThis cannot be undone.',
    yes: 'Yes, merge',
  );
  if (!ok) return false;
  final err = await mergeStaff(keep, picked);
  if (!context.mounted) return err == null;
  snack(context, err ?? 'Merged. "${picked['name']}" is now part of ${keep['name']}.', seconds: err == null ? 4 : 9);
  return err == null;
}
