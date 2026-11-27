import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path_provider/path_provider.dart';

import 'config.dart';

// =========================================================
// Staff phone: attendance messages as normal Android notifications
// ("Punch received", "Don't forget to punch", "You are absent today").
// The server makes the messages; the phone picks them up every few
// minutes while UJRAT runs in the background (same as location sharing).
// =========================================================
class PunchNotify {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;
  static bool _busy = false;
  static DateTime? _lastCheck;

  static Future<void> _init() async {
    if (_ready) return;
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    );
    await _plugin.initialize(settings: settings);
    _ready = true;
  }

  static Future<File> _file() async =>
      File('${(await getApplicationSupportDirectory()).path}/notice_last.txt');

  /// Looks for new messages (at most once every 3 minutes unless [now] is true).
  static Future<void> check(String token, {bool now = false}) async {
    if (!Platform.isAndroid || _busy) return;
    final t = DateTime.now();
    if (!now && _lastCheck != null && t.difference(_lastCheck!) < const Duration(minutes: 3)) {
      return;
    }
    _busy = true;
    _lastCheck = t;
    try {
      await _init();
      final f = await _file();
      var last = 0;
      if (await f.exists()) last = int.tryParse((await f.readAsString()).trim()) ?? 0;
      final r = await supabase.rpc('staff_notices_new', params: {'p_token': token, 'p_after': last});
      if (r is List) {
        for (final n in r) {
          if (n is! Map) continue;
          final id = (n['id'] as num).toInt();
          final title = '${n['title'] ?? 'UJRAT'}';
          final body = '${n['body'] ?? ''}';
          await _plugin.show(
            id: id % 1000000,
            title: title,
            body: body,
            notificationDetails: NotificationDetails(
              android: AndroidNotificationDetails(
                'ujrat_attendance',
                'Attendance',
                channelDescription: 'Punch received, punch reminders and absent messages',
                importance: Importance.high,
                priority: Priority.high,
                styleInformation: BigTextStyleInformation(body),
              ),
            ),
          );
          if (id > last) last = id;
        }
        await f.writeAsString('$last');
      }
    } catch (_) {
      _lastCheck = null; // no internet: try again next time
    } finally {
      _busy = false;
    }
  }
}
