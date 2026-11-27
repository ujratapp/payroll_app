import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// ================= YOUR OWN DATABASE (default) =================
const _defaultUrl = 'https://pbcgspjipphfnwrzxrss.supabase.co';
const _defaultKey = 'sb_publishable_X5esiZMdGXVrVdtFge3WEA_H-AX49Ee';
// ===============================================================

// A fresh copy for another business points to its own database:
//  - Phone: built with --dart-define=SUPA_URL=... --dart-define=SUPA_KEY=...
//  - Windows: a file "ujrat_config.txt" next to UJRAT.exe with two lines:
//        url=https://xxxx.supabase.co
//        key=sb_publishable_xxxx
String supabaseUrl = const String.fromEnvironment('SUPA_URL', defaultValue: _defaultUrl);
String supabaseAnonKey = const String.fromEnvironment('SUPA_KEY', defaultValue: _defaultKey);

Future<void> loadConfig() async {
  if (kIsWeb || !Platform.isWindows) return;
  try {
    final dir = File(Platform.resolvedExecutable).parent.path;
    final f = File('$dir${Platform.pathSeparator}ujrat_config.txt');
    if (!await f.exists()) return;
    for (final line in await f.readAsLines()) {
      final i = line.indexOf('=');
      if (i < 0) continue;
      final k = line.substring(0, i).trim().toLowerCase();
      final v = line.substring(i + 1).trim();
      if (v.isEmpty) continue;
      if (k == 'url') supabaseUrl = v;
      if (k == 'key') supabaseAnonKey = v;
    }
  } catch (_) {}
}

/// Shortcut used by all screens to talk to the database.
final supabase = Supabase.instance.client;

/// Staff status shown everywhere: Working / On vacation / Transferred / Left
String staffStatus(Map s) {
  if (s['active'] == true) return 'Working';
  switch (s['away_reason']) {
    case 'Vacation':
      return 'On vacation';
    case 'Transferred':
      return 'Transferred';
    default:
      return 'Left';
  }
}

/// Which app is running: the owner app (UJRAT) or the staff app (UJRAT Staff).
/// Both are built from this same code; lib/main_staff.dart sets staff.
enum AppKind { admin, staff }

AppKind appKind = AppKind.admin;

/// Money sign of this business (₹, AED, $ ...). Set after login.
String cur = '₹';
String curCode = 'INR';

void setCurrency(String? code) {
  curCode = (code == null || code.trim().isEmpty) ? 'INR' : code.trim().toUpperCase();
  cur = const {
        'INR': '₹', 'NPR': 'रू ', 'BDT': '৳', 'PKR': 'Rs ', 'LKR': 'Rs ', 'AED': 'AED ', 'SAR': 'SAR ',
        'QAR': 'QAR ', 'OMR': 'OMR ', 'KWD': 'KWD ', 'BHD': 'BHD ', 'SGD': 'S\$', 'MYR': 'RM ',
        'KES': 'KSh ', 'NGN': '₦', 'ZAR': 'R ', 'GBP': '£', 'EUR': '€', 'USD': '\$', 'CAD': 'C\$', 'AUD': 'A\$',
      }[curCode] ??
      '$curCode ';
}

/// PDFs: the built-in PDF font has no ₹ (and some other) signs, so use letters there.
String get pdfCur => curCode == 'INR' ? 'Rs ' : (RegExp(r'^[\x20-\x7E£€]+$').hasMatch(cur) ? cur : '$curCode ');

/// "per month" / "per day" text for a staff member's pay
bool isDailyPay(Map s) => s['pay_type'] == 'daily';
String payUnit(Map s) => isDailyPay(s) ? '/day' : '/month';

/// Logo with the name: UJ₹AT for businesses in rupees, plain UJRAT everywhere else.
String get logoAsset => curCode == 'INR' ? 'assets/ujrat_logo_inr.png' : 'assets/ujrat_logo.png';
