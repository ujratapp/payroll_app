import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'config.dart';
import 'reports.dart';

// =========================================================
// Time at shop: hours inside the shop area, outside, and with no
// location — only during shop hours. One day or a whole month.
// =========================================================
class TimeAtShopPage extends StatefulWidget {
  const TimeAtShopPage({super.key});

  @override
  State<TimeAtShopPage> createState() => _TimeAtShopPageState();
}

String hm(int mins) {
  if (mins <= 0) return '–';
  final h = mins ~/ 60, m = mins % 60;
  if (h == 0) return '${m}m';
  return m == 0 ? '${h}h' : '${h}h ${m}m';
}

class _TimeAtShopPageState extends State<TimeAtShopPage> {
  bool _month = false;
  DateTime _day = DateTime.now();
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _rows = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  DateTime get _from => _month ? DateTime(_day.year, _day.month, 1) : _day;
  DateTime get _to {
    if (!_month) return _day;
    final end = DateTime(_day.year, _day.month + 1, 0);
    final now = DateTime.now();
    return end.isAfter(now) ? now : end;
  }

  String get _label => _month
      ? DateFormat('MMMM yyyy').format(_day)
      : DateFormat('EEE, d MMM yyyy').format(_day);

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final f = DateFormat('yyyy-MM-dd');
      final r = await supabase.rpc('time_at_shop',
          params: {'p_from': f.format(_from), 'p_to': f.format(_to)});
      final list = List<Map<String, dynamic>>.from(
          (r as List).map((e) => Map<String, dynamic>.from(e)));
      if (_month) {
        // add up the days per person
        final by = <String, Map<String, dynamic>>{};
        for (final x in list) {
          final k = '${x['staff_id']}';
          final t = by.putIfAbsent(k, () => {
                'name': x['name'],
                'outlet': x['outlet'],
                'days': 0,
                'at_shop_min': 0,
                'outside_min': 0,
                'no_signal_min': 0,
                'shop_min': 0,
              });
          t['days'] = (t['days'] as int) + 1;
          for (final c in ['at_shop_min', 'outside_min', 'no_signal_min', 'shop_min']) {
            t[c] = (t[c] as int) + ((x[c] as num?)?.toInt() ?? 0);
          }
        }
        _rows = by.values.toList()
          ..sort((a, b) => '${a['outlet']}${a['name']}'.compareTo('${b['outlet']}${b['name']}'));
      } else {
        _rows = list;
      }
    } catch (e) {
      _error = '$e'.contains('time_at_shop')
          ? 'The database needs updating first (run schema_v11.sql).'
          : 'Could not load. Check your internet.';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _day,
      firstDate: DateTime(2026, 11, 1),
      lastDate: DateTime.now(),
      helpText: _month ? 'Pick any day in the month' : 'Pick a day',
    );
    if (d != null) {
      setState(() => _day = d);
      _load();
    }
  }

  Future<Uint8List> _pdf() async {
    final doc = pw.Document();
    final headers = [
      'Outlet', 'Staff', if (_month) 'Days', 'At shop', 'Outside', 'No location', 'Shop hours'
    ];
    final data = [
      for (final r in _rows)
        [
          '${r['outlet'] ?? ''}',
          '${r['name'] ?? ''}',
          if (_month) '${r['days']}',
          hm((r['at_shop_min'] as num).toInt()),
          hm((r['outside_min'] as num).toInt()),
          hm((r['no_signal_min'] as num).toInt()),
          hm((r['shop_min'] as num).toInt()),
        ]
    ];
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      footer: (c) => pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Text(
          'Printed ${DateFormat('d MMM yyyy, h:mm a').format(DateTime.now())}  ·  '
          'Page ${c.pageNumber} of ${c.pagesCount}',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
        ),
      ),
      build: (_) => [
        pw.Text('Time at shop', style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
        pw.Text('$_label  ·  only during shop hours',
            style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
        pw.SizedBox(height: 10),
        pw.TableHelper.fromTextArray(
          headers: headers,
          data: data,
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
          cellStyle: const pw.TextStyle(fontSize: 9),
          border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
          cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        ),
        pw.SizedBox(height: 8),
        pw.Text(
          'No location = phone off, GPS off or no internet during shop hours.',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
        ),
      ],
    ));
    return doc.save();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Time at shop'),
        actions: [
          IconButton(
            tooltip: 'Print / share',
            icon: const Icon(Icons.print_outlined),
            onPressed: _rows.isEmpty
                ? null
                : () => openReport(context,
                    title: 'Time at shop',
                    fileName: 'Time_at_shop_${_label.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')}.pdf',
                    build: _pdf),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: false, label: Text('One day')),
                        ButtonSegment(value: true, label: Text('Whole month')),
                      ],
                      selected: {_month},
                      onSelectionChanged: (v) {
                        setState(() => _month = v.first);
                        _load();
                      },
                    ),
                    OutlinedButton.icon(
                      onPressed: _pickDate,
                      icon: const Icon(Icons.calendar_month),
                      label: Text(_label),
                    ),
                  ],
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text(
                  'Counted only during shop hours. "No location" = phone off, GPS off or no internet.',
                  style: TextStyle(color: Colors.grey),
                ),
              ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? Center(child: Text(_error!, textAlign: TextAlign.center))
                        : _rows.isEmpty
                            ? const Center(
                                child: Padding(
                                  padding: EdgeInsets.all(24),
                                  child: Text(
                                    'Nothing to show yet.\n\nMark each shop area first: '
                                    '⋮ → Outlets & logins → shop icon on each outlet.',
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              )
                            : ListView(
                                padding: EdgeInsets.fromLTRB(
                                    12, 0, 12, 24 + MediaQuery.of(context).padding.bottom),
                                children: [
                                  for (final r in _rows) _card(r),
                                ],
                              ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _card(Map<String, dynamic> r) {
    final at = (r['at_shop_min'] as num).toInt();
    final out = (r['outside_min'] as num).toInt();
    final none = (r['no_signal_min'] as num).toInt();
    final total = at + out + none;
    Widget bar(int v, Color c) => Expanded(flex: v, child: Container(height: 8, color: c));
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(
                child: Text('${r['name']}',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
              ),
              Text([
                '${r['outlet'] ?? ''}',
                if (_month) '${r['days']} days',
              ].join('  ·  '),
                  style: TextStyle(color: Colors.grey.shade700)),
            ]),
            const SizedBox(height: 8),
            if (total > 0)
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: Row(children: [
                  if (at > 0) bar(at, Colors.green.shade600),
                  if (out > 0) bar(out, Colors.red.shade400),
                  if (none > 0) bar(none, Colors.grey.shade400),
                ]),
              ),
            const SizedBox(height: 8),
            Wrap(spacing: 16, runSpacing: 4, children: [
              _chip(Colors.green.shade600, 'At shop', hm(at)),
              _chip(Colors.red.shade400, 'Outside', hm(out)),
              _chip(Colors.grey.shade500, 'No location', hm(none)),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _chip(Color c, String label, String v) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.circle, size: 10, color: c),
        const SizedBox(width: 4),
        Text('$label: '),
        Text(v, style: const TextStyle(fontWeight: FontWeight.bold)),
      ]);
}
