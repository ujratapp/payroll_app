import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:path_provider/path_provider.dart';

import 'config.dart';
import 'punch_notify.dart';

/// Staff phone (Android only): shares the location with the owner while sharing is ON.
/// Also picks up attendance messages (punch received / reminders / absent).
class LocationShare {
  static StreamSubscription<Position>? _sub;
  static String? _token;
  static DateTime? _lastSent;
  /// True when the owner has Staff location ON (set at staff login).
  static bool required = false;

  static bool get supported => !kIsWeb && Platform.isAndroid;
  static bool get isOn => _token != null;

  static Future<File> _file() async =>
      File('${(await getApplicationSupportDirectory()).path}/location_token.txt');

  /// Called when the app opens: if sharing was ON, start again.
  static Future<void> resumeIfOn() async {
    if (!supported) return;
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final t = (await f.readAsString()).trim();
      if (t.isEmpty) return;
      final p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied || p == LocationPermission.deniedForever) return;
      _token = t;
      _listen();
      PunchNotify.check(t, now: true);
    } catch (_) {}
  }

  /// Asks Android for location permission. Returns a Hindi problem message, or null if OK.
  static Future<String?> askPermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      await Geolocator.openLocationSettings();
      return 'पहले फ़ोन की लोकेशन (GPS) चालू करें, फिर दोबारा दबाएँ।';
    }
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    if (p == LocationPermission.deniedForever) {
      await Geolocator.openAppSettings();
      return 'Settings में UJRAT को Location की इजाज़त दें, फिर दोबारा दबाएँ।';
    }
    if (p == LocationPermission.denied) return 'लोकेशन की इजाज़त नहीं मिली।';
    return null;
  }

  /// Start sharing with the secret key from the server.
  static Future<void> start(String token) async {
    _token = token;
    try {
      await (await _file()).writeAsString(token);
    } catch (_) {}
    _lastSent = null;
    _listen();
    PunchNotify.check(token, now: true);
  }

  /// Stop sharing (tells the server too).
  static Future<void> stop({bool tellServer = true}) async {
    final t = _token;
    _token = null;
    await _sub?.cancel();
    _sub = null;
    try {
      final f = await _file();
      if (await f.exists()) await f.delete();
    } catch (_) {}
    if (tellServer && t != null) {
      try {
        await supabase.rpc('staff_location_off', params: {'p_token': t});
      } catch (_) {}
    }
  }

  static void _listen() {
    _sub?.cancel();
    final settings = AndroidSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 0,
      intervalDuration: const Duration(minutes: 2),
      // Android requires a small notice while location runs in the background.
      // It is in its own category "Background service", which can be switched
      // off on the phone (Settings > Apps > UJRAT Staff > Notifications) while
      // attendance messages stay on.
      foregroundNotificationConfig: ForegroundNotificationConfig(
        notificationTitle: 'UJRAT Staff',
        notificationText: 'Attendance active',
        notificationChannelName: 'Background service',
        enableWakeLock: true,
        setOngoing: false,
      ),
    );
    _sub = Geolocator.getPositionStream(locationSettings: settings).listen(
      _send,
      onError: (_) {},
    );
  }

  static Future<void> _send(Position p) async {
    final t = _token;
    if (t == null) return;
    PunchNotify.check(t); // attendance messages (every few minutes)
    final now = DateTime.now();
    // One update every 5 minutes is enough for "who is where".
    if (_lastSent != null && now.difference(_lastSent!) < const Duration(minutes: 5)) return;
    _lastSent = now;
    try {
      final r = await supabase.rpc('staff_ping', params: {
        'p_token': t,
        'p_lat': p.latitude,
        'p_lng': p.longitude,
        'p_acc': p.accuracy,
      });
      if (r == 'stop') await stop(tellServer: false);
    } catch (_) {
      _lastSent = null; // no internet: try again with the next location
    }
  }
}
