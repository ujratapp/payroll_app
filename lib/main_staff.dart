import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'consent_page.dart';
import 'lang.dart';
import 'location_share.dart';
import 'staff_app.dart';
import 'updater.dart';

// =========================================================
// UJRAT Staff: the separate app for staff phones.
// Built from the same code as the owner app:
//   flutter build apk --flavor staff -t lib/main_staff.dart
// Own app ID (com.khatritrading.ujrat.staff), own data on the phone,
// own updates, so it can sit next to the owner app on one phone.
// =========================================================

final staffNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  appKind = AppKind.staff;
  await loadConfig();
  await Supabase.initialize(url: supabaseUrl, anonKey: supabaseAnonKey);
  await Words.init(); // language files
  await loadStaffLang();
  runApp(const StaffApp());
  LocationShare.resumeIfOn(); // keep sharing location + attendance messages
  Future.delayed(const Duration(seconds: 3), () {
    final ctx = staffNavigatorKey.currentState?.overlay?.context;
    if (ctx != null) checkForUpdate(() => staffNavigatorKey.currentState!.overlay!.context);
  });
}

class StaffApp extends StatelessWidget {
  const StaffApp({super.key});

  @override
  Widget build(BuildContext context) {
    // the whole app follows the chosen language (right-to-left for Urdu / Arabic)
    return ValueListenableBuilder<String>(
      valueListenable: staffLang,
      builder: (context, code, _) => MaterialApp(
      navigatorKey: staffNavigatorKey,
      title: 'Ujrat Staff',
      debugShowCheckedModeBanner: false,
      // a different colour from the owner app, so they are easy to tell apart
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      builder: (context, child) => Directionality(
        textDirection: Words(code).direction,
        child: ColoredBox(
          color: Theme.of(context).colorScheme.surface,
          child: SafeArea(top: false, left: false, right: false, child: child!),
        ),
      ),
      // first time: declaration + "I accept", then login
      home: const ConsentGate(child: StaffLoginPage()),
    ),
    );
  }
}
