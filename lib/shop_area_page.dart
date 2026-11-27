import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'google_tiles.dart';

// =========================================================
// Shop area (geofence) and shop hours for one outlet.
// Click on the map where the shop is. The circle is the shop area.
// =========================================================
class ShopAreaPage extends StatefulWidget {
  final Map<String, dynamic> outlet;
  const ShopAreaPage({super.key, required this.outlet});

  @override
  State<ShopAreaPage> createState() => _ShopAreaPageState();
}

class _ShopAreaPageState extends State<ShopAreaPage> {
  final _map = MapController();
  LatLng? _point;
  double _radius = 120;
  TimeOfDay _open = const TimeOfDay(hour: 10, minute: 0);
  TimeOfDay _close = const TimeOfDay(hour: 23, minute: 0);
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final o = widget.outlet;
    if (o['fence_lat'] is num && o['fence_lng'] is num) {
      _point = LatLng((o['fence_lat'] as num).toDouble(), (o['fence_lng'] as num).toDouble());
    }
    if (o['fence_radius'] is num) _radius = (o['fence_radius'] as num).toDouble();
    _open = _parse(o['open_time']) ?? _open;
    _close = _parse(o['close_time']) ?? _close;
  }

  TimeOfDay? _parse(dynamic v) {
    final p = '${v ?? ''}'.split(':');
    if (p.length < 2) return null;
    final h = int.tryParse(p[0]), m = int.tryParse(p[1]);
    if (h == null || m == null) return null;
    return TimeOfDay(hour: h, minute: m);
  }

  String _db(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _here() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        setState(() => _error = 'Turn on location on this device first.');
        return;
      }
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
        setState(() => _error = 'Location permission was not given.');
        return;
      }
      final pos = await Geolocator.getCurrentPosition();
      final pt = LatLng(pos.latitude, pos.longitude);
      setState(() {
        _point = pt;
        _error = null;
      });
      _map.move(pt, 17);
    } catch (e) {
      setState(() => _error = 'Could not get this device\'s location. Click on the map instead.');
    }
  }

  Future<void> _pickTime(bool open) async {
    final t = await showTimePicker(context: context, initialTime: open ? _open : _close);
    if (t != null) setState(() => open ? _open = t : _close = t);
  }

  Future<void> _save() async {
    if (_point == null) {
      setState(() => _error = 'Click on the map where the shop is.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await supabase.from('outlets').update({
        'fence_lat': _point!.latitude,
        'fence_lng': _point!.longitude,
        'fence_radius': _radius.round(),
        'open_time': _db(_open),
        'close_time': _db(_close),
      }).eq('id', widget.outlet['id']);
      if (mounted) Navigator.pop(context, true);
    } on PostgrestException catch (e) {
      setState(() {
        _saving = false;
        _error = e.message.contains('fence')
            ? 'The database needs updating first (run schema_v11.sql).'
            : e.message;
      });
    } catch (_) {
      setState(() {
        _saving = false;
        _error = 'Could not save. Check your internet.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final controls = Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _point == null
                ? 'Click on the map where the shop is.'
                : 'Shop marked. Click again to move it.',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Row(children: [
            const Text('Area size'),
            Expanded(
              child: Slider(
                value: _radius,
                min: 50,
                max: 500,
                divisions: 18,
                label: '${_radius.round()} m',
                onChanged: (v) => setState(() => _radius = v),
              ),
            ),
            SizedBox(width: 56, child: Text('${_radius.round()} m')),
          ]),
          Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            const Text('Shop hours'),
            OutlinedButton(onPressed: () => _pickTime(true), child: Text('Opens ${_open.format(context)}')),
            OutlinedButton(onPressed: () => _pickTime(false), child: Text('Closes ${_close.format(context)}')),
            TextButton.icon(
              onPressed: _here,
              icon: const Icon(Icons.my_location),
              label: const Text('I am at the shop now'),
            ),
          ]),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: const TextStyle(color: Colors.red)),
            ),
          const SizedBox(height: 10),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(
                    height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Save shop area'),
          ),
        ],
      ),
    );

    return Scaffold(
      appBar: AppBar(title: Text('${widget.outlet['name']} · shop area')),
      body: SafeArea(
        top: false,
        child: Column(children: [
          Expanded(
            child: FlutterMap(
              mapController: _map,
              options: MapOptions(
                initialCenter: _point ?? const LatLng(18.5204, 73.8567),
                initialZoom: _point == null ? 12 : 17,
                onTap: (_, p) => setState(() => _point = p),
              ),
              children: [
                const UjratTiles(), // satellite view makes it easy to see the shop's roof
                if (_point != null)
                  CircleLayer(circles: [
                    CircleMarker(
                      point: _point!,
                      radius: _radius,
                      useRadiusInMeter: true,
                      color: Colors.teal.withValues(alpha: 0.18),
                      borderColor: Colors.teal,
                      borderStrokeWidth: 2,
                    ),
                  ]),
                if (_point != null)
                  MarkerLayer(markers: [
                    Marker(
                      point: _point!,
                      width: 40,
                      height: 40,
                      alignment: Alignment.topCenter,
                      child: const Icon(Icons.storefront, color: Colors.teal, size: 34),
                    ),
                  ]),
                const MapExtras(),
              ],
            ),
          ),
          Material(elevation: 4, child: controls),
        ]),
      ),
    );
  }
}
