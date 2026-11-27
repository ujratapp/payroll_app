import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';

import 'config.dart';
import 'google_tiles.dart';
import 'staff_page.dart';
import 'time_at_shop_page.dart';

// =========================================================
// Staff map: who is where (owner only)
// Each person: At shop / Outside (for how long) / No location / After hours.
// Tap a person to see today's path. Tap the profile icon for details and payments.
// =========================================================

class _St {
  final Color color;
  final IconData icon;
  final String text; // e.g. "Outside · 25 min"
  final String short; // for the map label, e.g. "Out 25m"
  final int rank; // sort order: problems first
  const _St(this.color, this.icon, this.text, this.short, this.rank);
}

final _red = Colors.red.shade700;
final _green = Colors.green.shade700;
final _grey = Colors.grey.shade600;
final _blue = Colors.blue.shade700;
final _purple = Colors.deepPurple.shade400;

class StaffMapPage extends StatefulWidget {
  const StaffMapPage({super.key});

  @override
  State<StaffMapPage> createState() => _StaffMapPageState();
}

class _StaffMapPageState extends State<StaffMapPage> {
  final _map = MapController();
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _staff = [];
  List<Map<String, dynamic>> _fences = [];
  Map<String, DateTime> _outside = {}; // staff id -> outside the shop since (from server)
  Map<String, Map<String, dynamic>> _today = {}; // staff id -> today's time at shop
  String? _selected;
  List<LatLng> _trail = [];
  Timer? _timer;
  bool _mapReady = false;

  @override
  void initState() {
    super.initState();
    _load(fit: true);
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  // ---------------------------------------------------------
  // Data
  // ---------------------------------------------------------
  Future<void> _load({bool fit = false}) async {
    try {
      final rows = await supabase
          .from('staff')
          .select('id, name, photo_path, sharing, last_lat, last_lng, last_seen, '
              'outlet_id, outlets(name, fence_lat, fence_lng, fence_radius, open_time, close_time)')
          .not('last_seen', 'is', null)
          .order('name');
      _staff = List<Map<String, dynamic>>.from(rows);
      _error = null;
      try {
        _fences = List<Map<String, dynamic>>.from(await supabase
            .from('outlets')
            .select('id, name, fence_lat, fence_lng, fence_radius')
            .not('fence_lat', 'is', null));
      } catch (_) {
        _fences = [];
      }
      try {
        final out = await supabase.rpc('current_outside');
        _outside = {
          for (final r in (out as List))
            if (r['outside_since'] != null)
              '${r['staff_id']}': DateTime.parse('${r['outside_since']}').toLocal()
        };
      } catch (_) {
        _outside = {};
      }
      try {
        final d = DateFormat('yyyy-MM-dd').format(DateTime.now());
        final t = await supabase.rpc('time_at_shop', params: {'p_from': d, 'p_to': d});
        _today = {for (final r in (t as List)) '${r['staff_id']}': Map<String, dynamic>.from(r)};
      } catch (_) {
        _today = {};
      }
      if (_selected != null) await _loadTrail(_selected!, move: false);
    } catch (e) {
      _error = '$e'.contains('last_seen')
          ? 'The database needs updating first (run schema_v10.sql).'
          : 'Could not load. Check your internet.';
    }
    if (!mounted) return;
    setState(() => _loading = false);
    if (fit) _fitAll();
  }

  Future<void> _loadTrail(String staffId, {bool move = true}) async {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day);
    final rows = await supabase
        .from('staff_locations')
        .select('lat, lng, at')
        .eq('staff_id', staffId)
        .gte('at', start.toUtc().toIso8601String())
        .order('at');
    _trail = [
      for (final r in rows) LatLng((r['lat'] as num).toDouble(), (r['lng'] as num).toDouble())
    ];
    if (!mounted) return;
    setState(() {});
    if (move) {
      final s = _staff.firstWhere((x) => '${x['id']}' == staffId, orElse: () => {});
      _fit([..._trail, if (_pos(s) != null) _pos(s)!]);
    }
  }

  // ---------------------------------------------------------
  // Status of one person
  // ---------------------------------------------------------
  LatLng? _pos(Map<String, dynamic> s) {
    final lat = s['last_lat'], lng = s['last_lng'];
    if (lat is! num || lng is! num) return null;
    return LatLng(lat.toDouble(), lng.toDouble());
  }

  DateTime? _seen(Map<String, dynamic> s) =>
      DateTime.tryParse('${s['last_seen'] ?? ''}')?.toLocal();

  Map<String, dynamic>? _outlet(Map<String, dynamic> s) =>
      s['outlets'] is Map ? Map<String, dynamic>.from(s['outlets']) : null;

  int? _mins(dynamic t) {
    final p = '${t ?? ''}'.split(':');
    if (p.length < 2) return null;
    final h = int.tryParse(p[0]), m = int.tryParse(p[1]);
    return h == null || m == null ? null : h * 60 + m;
  }

  bool _inShopHours(Map<String, dynamic>? o) {
    if (o == null) return true;
    final open = _mins(o['open_time']), close = _mins(o['close_time']);
    if (open == null || close == null) return true;
    final n = DateTime.now();
    final t = n.hour * 60 + n.minute;
    return close > open ? (t >= open && t < close) : (t >= open || t < close);
  }

  double _dist(LatLng a, LatLng b) {
    const r = 6371000.0;
    final dLat = (b.latitude - a.latitude) * math.pi / 180;
    final dLng = (b.longitude - a.longitude) * math.pi / 180;
    final x = math.pow(math.sin(dLat / 2), 2) +
        math.cos(a.latitude * math.pi / 180) *
            math.cos(b.latitude * math.pi / 180) *
            math.pow(math.sin(dLng / 2), 2);
    return 2 * r * math.asin(math.sqrt(x));
  }

  String _ago(DateTime? t) {
    if (t == null) return '';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return DateFormat('d MMM, h:mm a').format(t);
  }

  _St _status(Map<String, dynamic> s) {
    final seen = _seen(s);
    final o = _outlet(s);
    final age = seen == null ? null : DateTime.now().difference(seen);

    if (s['sharing'] != true) {
      return _St(_grey, Icons.location_disabled, 'Sharing off', 'Off', 6);
    }
    if (age == null || age > const Duration(minutes: 15)) {
      final m = age == null ? '' : ' · ${hm(age.inMinutes)}';
      return _St(_grey, Icons.signal_wifi_off, 'No location$m', 'No signal', 2);
    }
    final p = _pos(s);
    final hasFence = o != null && o['fence_lat'] is num && o['fence_lng'] is num && p != null;
    if (!hasFence) {
      return _St(_blue, Icons.my_location, 'Sharing · ${_ago(seen)}', 'Live', 4);
    }
    final fence = LatLng((o['fence_lat'] as num).toDouble(), (o['fence_lng'] as num).toDouble());
    final radius = ((o['fence_radius'] as num?) ?? 120).toDouble();
    final inside = _dist(p, fence) <= radius;
    if (!_inShopHours(o)) {
      return _St(_purple, Icons.nightlight_round, 'After shop hours', 'Off duty', 5);
    }
    if (inside) {
      return _St(_green, Icons.storefront, 'At shop', 'At shop', 3);
    }
    final since = _outside['${s['id']}'];
    final m = since == null ? null : DateTime.now().difference(since).inMinutes;
    return _St(_red, Icons.directions_walk, m == null ? 'Outside shop' : 'Outside · ${hm(m)}',
        m == null ? 'Out' : 'Out ${hm(m)}', 1);
  }

  // ---------------------------------------------------------
  // Map helpers
  // ---------------------------------------------------------
  void _fitAll() => _fit([for (final s in _staff) if (_pos(s) != null) _pos(s)!]);

  void _fit(List<LatLng> pts) {
    if (!_mapReady || pts.isEmpty) return;
    if (pts.length == 1) {
      _map.move(pts.first, 16);
      return;
    }
    _map.fitCamera(CameraFit.coordinates(
      coordinates: pts,
      padding: const EdgeInsets.all(70),
      maxZoom: 17,
    ));
  }

  void _select(Map<String, dynamic> s) {
    final id = '${s['id']}';
    if (_selected == id) {
      setState(() {
        _selected = null;
        _trail = [];
      });
      _fitAll();
      return;
    }
    setState(() => _selected = id);
    _loadTrail(id).catchError((_) {});
  }

  Widget _ringAvatar(Map<String, dynamic> s, Color c, double r) => Container(
        padding: const EdgeInsets.all(2.5),
        decoration: BoxDecoration(
          color: Colors.white,
          shape: BoxShape.circle,
          border: Border.all(color: c, width: 3),
          boxShadow: const [BoxShadow(blurRadius: 4, color: Colors.black26)],
        ),
        child: StaffAvatar(photoPath: s['photo_path'] as String?, name: '${s['name']}', radius: r),
      );

  Widget _mapView() {
    final markers = <Marker>[
      for (final s in _staff)
        if (_pos(s) != null)
          () {
            final st = _status(s);
            final sel = _selected == '${s['id']}';
            return Marker(
              point: _pos(s)!,
              width: 170,
              height: 110,
              alignment: Alignment.topCenter,
              child: GestureDetector(
                onTap: () => _select(s),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: st.color,
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: const [BoxShadow(blurRadius: 3, color: Colors.black38)],
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(st.icon, size: 13, color: Colors.white),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            '${'${s['name']}'.split(' ').first} · ${st.short}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: sel ? FontWeight.w900 : FontWeight.w700,
                            ),
                          ),
                        ),
                      ]),
                    ),
                    const SizedBox(height: 3),
                    _ringAvatar(s, st.color, sel ? 28 : 24),
                  ],
                ),
              ),
            );
          }(),
    ];

    return FlutterMap(
      mapController: _map,
      options: MapOptions(
        initialCenter: const LatLng(18.5204, 73.8567), // Pune
        initialZoom: 11,
        onMapReady: () {
          _mapReady = true;
          _fitAll();
        },
      ),
      children: [
        const UjratTiles(), // Google map / satellite (or OpenStreetMap without a key)
        if (_fences.isNotEmpty)
          CircleLayer(circles: [
            for (final f in _fences)
              CircleMarker(
                point: LatLng((f['fence_lat'] as num).toDouble(), (f['fence_lng'] as num).toDouble()),
                radius: ((f['fence_radius'] as num?) ?? 120).toDouble(),
                useRadiusInMeter: true,
                color: Colors.teal.withValues(alpha: 0.15),
                borderColor: Colors.teal.shade700,
                borderStrokeWidth: 2,
              ),
          ]),
        if (_fences.isNotEmpty)
          MarkerLayer(markers: [
            for (final f in _fences)
              Marker(
                point: LatLng((f['fence_lat'] as num).toDouble(), (f['fence_lng'] as num).toDouble()),
                width: 130,
                height: 26,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.teal.shade700,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.storefront, size: 12, color: Colors.white),
                      const SizedBox(width: 3),
                      Flexible(
                        child: Text('${f['name']}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
                      ),
                    ]),
                  ),
                ),
              ),
          ]),
        if (_trail.length > 1)
          PolylineLayer(polylines: [
            Polyline(points: _trail, strokeWidth: 4, color: Colors.blue.shade600),
          ]),
        MarkerLayer(markers: markers),
        const MapExtras(),
      ],
    );
  }

  // ---------------------------------------------------------
  // List
  // ---------------------------------------------------------
  Widget _summary(List<_St> sts) {
    int n(int rank) => sts.where((x) => x.rank == rank).length;
    Widget chip(Color c, IconData i, String t, int v) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: c.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: c.withValues(alpha: 0.4)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(i, size: 16, color: c),
            const SizedBox(width: 5),
            Text('$t  ', style: TextStyle(color: c)),
            Text('$v', style: TextStyle(color: c, fontWeight: FontWeight.bold)),
          ]),
        );
    return Wrap(spacing: 8, runSpacing: 8, children: [
      chip(_red, Icons.directions_walk, 'Outside', n(1)),
      chip(_green, Icons.storefront, 'At shop', n(3)),
      chip(_grey, Icons.signal_wifi_off, 'No location', n(2)),
      if (n(5) > 0) chip(_purple, Icons.nightlight_round, 'After hours', n(5)),
      if (n(4) > 0) chip(_blue, Icons.my_location, 'Shop not marked', n(4)),
      if (n(6) > 0) chip(_grey, Icons.location_disabled, 'Sharing off', n(6)),
    ]);
  }

  Widget _list() {
    if (_staff.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(20),
        child: Text(
          'No locations yet.\n\nStaff appear here after they log in on their phone '
          '(UJRAT → I am staff) and allow location.',
          textAlign: TextAlign.center,
        ),
      );
    }
    final items = [for (final s in _staff) (s, _status(s))]
      ..sort((a, b) {
        final r = a.$2.rank.compareTo(b.$2.rank);
        if (r != 0) return r;
        if (a.$2.rank == 1) {
          // longest outside first
          final ta = _outside['${a.$1['id']}'], tb = _outside['${b.$1['id']}'];
          if (ta != null && tb != null) return ta.compareTo(tb);
        }
        return '${a.$1['name']}'.compareTo('${b.$1['name']}');
      });

    return ListView(
      padding: EdgeInsets.fromLTRB(10, 10, 10, 16 + MediaQuery.of(context).padding.bottom),
      children: [
        _summary([for (final i in items) i.$2]),
        const SizedBox(height: 10),
        for (final i in items) _card(i.$1, i.$2),
      ],
    );
  }

  Widget _card(Map<String, dynamic> s, _St st) {
    final sel = _selected == '${s['id']}';
    final o = _outlet(s);
    final t = _today['${s['id']}'];
    final at = (t?['at_shop_min'] as num?)?.toInt() ?? 0;
    final out = (t?['outside_min'] as num?)?.toInt() ?? 0;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: sel ? st.color : Colors.grey.shade300, width: sel ? 2 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _select(s),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
          child: Row(children: [
            _ringAvatar(s, st.color, 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${s['name']}',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                const SizedBox(height: 3),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: st.color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(st.icon, size: 15, color: st.color),
                    const SizedBox(width: 4),
                    Text(st.text,
                        style: TextStyle(color: st.color, fontWeight: FontWeight.w700)),
                  ]),
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    if (o != null) '${o['name']}',
                    'updated ${_ago(_seen(s))}',
                  ].join('  ·  '),
                  style: TextStyle(color: Colors.grey.shade700, fontSize: 12.5),
                ),
                if (at + out > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text('Today: at shop ${hm(at)} · outside ${hm(out)}',
                        style: TextStyle(color: Colors.grey.shade800, fontSize: 12.5)),
                  ),
              ]),
            ),
            IconButton(
              tooltip: 'Profile & payments',
              icon: const Icon(Icons.account_circle_outlined),
              onPressed: () => _openProfile(s),
            ),
          ]),
        ),
      ),
    );
  }

  // ---------------------------------------------------------
  // Profile & payments
  // ---------------------------------------------------------
  Future<void> _openProfile(Map<String, dynamic> s) async {
    await showDialog(
      context: context,
      builder: (_) => _ProfileDialog(staffId: '${s['id']}', status: _status(s)),
    );
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width >= 900;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Staff map · कौन कहाँ है'),
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => const TimeAtShopPage())),
            icon: const Icon(Icons.timer_outlined),
            label: const Text('Time at shop'),
          ),
          IconButton(
            tooltip: 'Show everyone',
            icon: const Icon(Icons.zoom_out_map),
            onPressed: () {
              setState(() {
                _selected = null;
                _trail = [];
              });
              _fitAll();
            },
          ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () => _load(),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(_error!, textAlign: TextAlign.center),
                  ),
                )
              : wide
                  ? Row(children: [
                      Expanded(child: _mapView()),
                      Container(
                        width: 400,
                        decoration: BoxDecoration(
                          border: Border(left: BorderSide(color: Colors.grey.shade300)),
                        ),
                        child: _list(),
                      ),
                    ])
                  : Column(children: [
                      Expanded(flex: 5, child: _mapView()),
                      const Divider(height: 1),
                      Expanded(flex: 4, child: _list()),
                    ]),
    );
  }
}

// =========================================================
// Profile & payments of one staff member
// =========================================================
class _ProfileDialog extends StatefulWidget {
  final String staffId;
  final _St status;
  const _ProfileDialog({required this.staffId, required this.status});

  @override
  State<_ProfileDialog> createState() => _ProfileDialogState();
}

class _ProfileDialogState extends State<_ProfileDialog> {
  final _money = NumberFormat.decimalPattern('en_IN');
  Map<String, dynamic>? _s;
  List<Map<String, dynamic>> _pays = [];
  double? _balance;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
  String _rs(num v) => '$cur${_money.format(v.abs().round())}';

  Future<void> _load() async {
    try {
      final s = await supabase
          .from('staff')
          .select('*, outlets(name)')
          .eq('id', widget.staffId)
          .single();
      final pays = List<Map<String, dynamic>>.from(await supabase
          .from('payments')
          .select('paid_on, amount, purpose, payment_type, note')
          .eq('staff_id', widget.staffId)
          .order('paid_on', ascending: false)
          .limit(30));

      // Balance today = last saved salary's closing balance (or opening balance) minus money since
      final slip = await supabase
          .from('salary_slips')
          .select('month, closing_balance')
          .eq('staff_id', widget.staffId)
          .order('month', ascending: false)
          .limit(1)
          .maybeSingle();
      double bal;
      DateTime since;
      if (slip != null) {
        bal = _n(slip['closing_balance']);
        final m = DateTime.parse('${slip['month']}');
        since = DateTime(m.year, m.month + 1, 1);
      } else {
        bal = _n(s['opening_balance']);
        since = DateTime.tryParse('${s['opening_month'] ?? ''}') ?? DateTime(1900);
      }
      final after = await supabase
          .from('payments')
          .select('amount')
          .eq('staff_id', widget.staffId)
          .gte('paid_on', DateFormat('yyyy-MM-dd').format(since));
      for (final p in after) {
        bal -= _n(p['amount']);
      }
      if (!mounted) return;
      setState(() {
        _s = s;
        _pays = pays;
        _balance = bal;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not load. Check your internet.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    final st = widget.status;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 720),
        child: s == null
            ? SizedBox(
                height: 200,
                child: Center(
                  child: _error != null ? Text(_error!) : const CircularProgressIndicator(),
                ),
              )
            : Column(mainAxisSize: MainAxisSize.min, children: [
                // ---- header ----
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 12, 8),
                  child: Row(children: [
                    StaffAvatar(
                        photoPath: s['photo_path'] as String?, name: '${s['name']}', radius: 32),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${s['name']}',
                            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                        Text(
                          [
                            if ((s['designation'] ?? '').toString().isNotEmpty) '${s['designation']}',
                            if (s['outlets'] is Map) '${s['outlets']['name']}',
                            '${s['category'] ?? ''}',
                            '${_rs(_n(s['monthly_salary']))}${payUnit(s)}',
                          ].where((x) => x.isNotEmpty).join('  ·  '),
                          style: TextStyle(color: Colors.grey.shade700),
                        ),
                        if ((s['phone'] ?? '').toString().isNotEmpty)
                          Text('📞 ${s['phone']}', style: TextStyle(color: Colors.grey.shade700)),
                        const SizedBox(height: 4),
                        Row(children: [
                          Icon(st.icon, size: 16, color: st.color),
                          const SizedBox(width: 4),
                          Text(st.text,
                              style: TextStyle(color: st.color, fontWeight: FontWeight.w700)),
                        ]),
                      ]),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ]),
                ),
                // ---- balance ----
                if (_balance != null)
                  Container(
                    margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: (_balance! < 0 ? Colors.red : Colors.green).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(children: [
                      Expanded(
                        child: Text(
                          _balance! < 0
                              ? 'Advance taken (staff owes)'
                              : _balance! > 0
                                  ? 'Due to staff (we owe)'
                                  : 'Settled',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Text(_rs(_balance!),
                          style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: _balance! < 0 ? Colors.red.shade700 : Colors.green.shade700)),
                    ]),
                  ),
                // ---- payments ----
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 10, 20, 4),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Payments received',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                ),
                Flexible(
                  child: _pays.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.all(20),
                          child: Text('No payments yet.'),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          itemCount: _pays.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, i) {
                            final p = _pays[i];
                            final d = DateTime.tryParse('${p['paid_on']}');
                            final note = (p['note'] ?? '').toString().trim();
                            return ListTile(
                              dense: true,
                              leading: const Icon(Icons.currency_rupee),
                              title: Text('${p['purpose'] ?? 'Other'}'),
                              subtitle: Text([
                                if (d != null) DateFormat('d MMM yyyy').format(d),
                                if ((p['payment_type'] ?? '').toString().isNotEmpty)
                                  '${p['payment_type']}',
                                if (note.isNotEmpty) note,
                              ].join('  ·  ')),
                              trailing: Text(_rs(_n(p['amount'])),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold, fontSize: 15)),
                            );
                          },
                        ),
                ),
                // ---- actions ----
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final saved = await openStaffEditor(context, s);
                        if (saved) _load();
                      },
                      icon: const Icon(Icons.edit_outlined),
                      label: const Text('Edit details'),
                    ),
                  ]),
                ),
              ]),
      ),
    );
  }
}
