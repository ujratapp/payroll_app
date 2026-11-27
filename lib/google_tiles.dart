import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';

import 'access.dart';
import 'config.dart';

// =========================================================
// Map pictures for UJRAT maps (staff map, shop area).
// With a Google key (Settings, UJRAT admin): Google's map and satellite view
// through Google's official Map Tiles API. Without a key: OpenStreetMap.
// =========================================================

/// Map or Satellite, shared by all maps in the app.
final mapSatellite = ValueNotifier<bool>(false);

class GoogleTiles {
  static String? _key;
  static bool _keyLoaded = false;
  static final Map<bool, (String, DateTime)> _sessions = {};
  static String? lastError;

  /// The Google key saved by the UJRAT admin (null = none).
  static Future<String?> key() async {
    if (!_keyLoaded) {
      try {
        final r = await supabase.from('platform_settings').select('value').eq('key', 'google_maps_key').maybeSingle();
        final k = (r?['value'] as String?)?.trim();
        _key = (k == null || k.isEmpty) ? null : k;
      } catch (_) {
        _key = null;
      }
      _keyLoaded = true;
    }
    return _key;
  }

  /// Call after the key was changed.
  static void forget() {
    _keyLoaded = false;
    _key = null;
    _sessions.clear();
  }

  /// Tile address for flutter_map, or null when Google can't be used (then OpenStreetMap).
  static Future<String?> urlTemplate(bool satellite) async {
    final k = await key();
    if (k == null) return null;
    final c = _sessions[satellite];
    if (c != null && c.$2.isAfter(DateTime.now().add(const Duration(hours: 1)))) return _url(c.$1, k);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.postUrl(Uri.parse('https://tile.googleapis.com/v1/createSession?key=$k'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({
        'mapType': satellite ? 'satellite' : 'roadmap',
        'language': 'en-US',
        'region': Access.country,
        if (satellite) 'layerTypes': ['layerRoadmap'], // satellite with road and place names
      }));
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        lastError = 'Google said ${res.statusCode}: ${body.length > 200 ? body.substring(0, 200) : body}';
        return null;
      }
      final j = jsonDecode(body) as Map<String, dynamic>;
      final s = '${j['session']}';
      final exp = int.tryParse('${j['expiry']}') ?? 0;
      _sessions[satellite] = (
        s,
        exp > 0 ? DateTime.fromMillisecondsSinceEpoch(exp * 1000) : DateTime.now().add(const Duration(days: 1)),
      );
      lastError = null;
      return _url(s, k);
    } catch (e) {
      lastError = 'Could not reach Google: $e';
      return null;
    } finally {
      client.close();
    }
  }

  static String _url(String session, String key) =>
      'https://tile.googleapis.com/v1/2dtiles/{z}/{x}/{y}?session=$session&key=$key';
}

/// Use instead of TileLayer inside FlutterMap.
class UjratTiles extends StatefulWidget {
  const UjratTiles({super.key});

  @override
  State<UjratTiles> createState() => _UjratTilesState();
}

class _UjratTilesState extends State<UjratTiles> {
  String? _url;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    mapSatellite.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    mapSatellite.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final u = await GoogleTiles.urlTemplate(mapSatellite.value);
    if (mounted) {
      setState(() {
        _url = u;
        _ready = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const SizedBox.shrink();
    return TileLayer(
      key: ValueKey(_url ?? 'osm'),
      urlTemplate: _url ?? 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
      userAgentPackageName: 'com.khatritrading.ujrat',
      maxNativeZoom: _url == null ? 19 : 21,
    );
  }
}

/// Map / Satellite switch + the required map credit. Put it last in FlutterMap's children.
class MapExtras extends StatelessWidget {
  final Alignment buttonAt;
  const MapExtras({super.key, this.buttonAt = Alignment.topRight});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: GoogleTiles.key(),
      builder: (context, snap) {
        final google = snap.data != null;
        return ValueListenableBuilder<bool>(
          valueListenable: mapSatellite,
          builder: (context, sat, _) => Stack(children: [
            if (google)
              Align(
                alignment: buttonAt,
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Material(
                    elevation: 3,
                    borderRadius: BorderRadius.circular(20),
                    color: Colors.white,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: () => mapSatellite.value = !sat,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(sat ? Icons.map_outlined : Icons.satellite_alt_outlined, size: 18),
                          const SizedBox(width: 6),
                          Text(sat ? 'Map' : 'Satellite', style: const TextStyle(fontWeight: FontWeight.w600)),
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
            Align(
              alignment: Alignment.bottomLeft,
              child: Container(
                margin: const EdgeInsets.all(4),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                color: Colors.white.withValues(alpha: 0.8),
                child: Text(
                  google ? 'Google  ·  Map data ©${DateTime.now().year} Google' : '© OpenStreetMap contributors',
                  style: const TextStyle(fontSize: 10.5, color: Colors.black87),
                ),
              ),
            ),
          ]),
        );
      },
    );
  }
}
