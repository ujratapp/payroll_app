import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';

import 'config.dart';
import 'location_share.dart';
import 'staff_app.dart' show staffDeviceId;

// =========================================================
// Staff phone (Android, company phones): after login, ask the normal
// Android permissions one by one, like any other app, then start
// location sharing quietly in the background.
// Location and battery are required; notifications are asked for the
// attendance messages (punch received / reminders / absent).
// Returns true when the account can open.
// =========================================================
Future<bool> ensureStaffPhoneReady(BuildContext context, String phone, String pin) async {
  if (!LocationShare.supported) return true;

  // Owner can switch Staff location OFF in Settings: then ask nothing.
  var enabled = false;
  try {
    try {
      enabled = await supabase.rpc('staff_location_enabled', params: {'p_phone': phone}) == true;
    } catch (_) {
      enabled = await supabase.rpc('staff_location_enabled') == true; // database before v19
    }
  } catch (_) {}
  LocationShare.required = enabled;
  if (!enabled) {
    if (LocationShare.isOn) await LocationShare.stop(tellServer: false);
    return true;
  }

  // 1. Location (GPS) switched on: open the phone's own location screen
  if (!await Geolocator.isLocationServiceEnabled()) {
    final back = _waitForReturn();
    await Geolocator.openLocationSettings();
    await back;
    if (!await Geolocator.isLocationServiceEnabled()) return false;
  }

  // 2. Location permission: Android's own pop-up
  var p = await Geolocator.checkPermission();
  if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
  if (p == LocationPermission.deniedForever) {
    // Android will not show the pop-up again: open UJRAT's permission screen instead
    final back = _waitForReturn();
    await Geolocator.openAppSettings();
    await back;
    p = await Geolocator.checkPermission();
  }
  if (p == LocationPermission.denied || p == LocationPermission.deniedForever) return false;

  // 3. Battery: Android's own pop-up "Let app always run in background?" (required)
  try {
    if (!await Permission.ignoreBatteryOptimizations.isGranted) {
      await Permission.ignoreBatteryOptimizations.request();
    }
    if (!await Permission.ignoreBatteryOptimizations.isGranted) return false;
  } catch (_) {}

  // 4. Notifications: Android's own pop-up "Allow UJRAT to send notifications?"
  try {
    if (!await Permission.notification.isGranted) {
      await Permission.notification.request();
    }
  } catch (_) {}

  // 5. Start sharing in the background (if not already on)
  if (!LocationShare.isOn) {
    try {
      final r = await supabase.rpc('staff_location_on',
          params: {'p_phone': phone, 'p_pin': pin, 'p_device': await staffDeviceId()});
      if (r is Map && r['token'] != null) await LocationShare.start(r['token'].toString());
    } catch (_) {
      // No internet or database not updated: the account still opens, sharing starts next login.
    }
  }
  return true;
}

/// Waits until the person comes back to UJRAT from phone Settings.
Future<void> _waitForReturn() async {
  final done = Completer<void>();
  final l = AppLifecycleListener(onResume: () {
    if (!done.isCompleted) done.complete();
  });
  try {
    await done.future.timeout(const Duration(minutes: 5));
  } catch (_) {}
  l.dispose();
  await Future.delayed(const Duration(milliseconds: 500));
}

/// While the account is open: are location (GPS), location permission and battery still allowed?
Future<bool> staffPermissionsStillOk() async {
  if (!LocationShare.supported || !LocationShare.required) return true;
  try {
    if (!await Geolocator.isLocationServiceEnabled()) return false;
    final p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied || p == LocationPermission.deniedForever) return false;
    if (!await Permission.ignoreBatteryOptimizations.isGranted) return false;
  } catch (_) {}
  return true;
}
