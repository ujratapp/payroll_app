import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'lang.dart';

/// Who is logged in, which business they belong to, and what they may see.
/// Owner = everything in their business. Outlet manager = only their own outlet.
/// UJRAT admin (platform admin) = can also create and pause client businesses.
class Access {
  static bool loaded = false;
  static bool isOwner = true;
  static bool noAccess = false;
  static bool paused = false; // business switched off by UJRAT admin
  static bool expired = false; // free trial / paid period over
  static bool isTrial = false;
  static int? daysLeft; // null = no end date
  static DateTime? validUntil;
  static bool isPlatformAdmin = false;
  static String? outletId;
  static String? outletName;

  // the business of this login
  static String? businessId;
  static String businessName = '';
  static String timezone = 'Asia/Kolkata';
  static String currency = 'INR';
  static String country = 'IN';
  static String plan = 'pro';
  static int? staffLimit; // null = no limit
  static int? outletLimit;
  static int staffCount = 0;
  static bool get isLite => plan == 'lite';
  static bool locationAllowed = true; // live staff location, switched on by a UJRAT admin
  static List<int> weeklyOff = []; // 1 = Monday ... 7 = Sunday

  static String get email => (supabase.auth.currentUser?.email ?? '').toLowerCase();

  static void reset() {
    loaded = false;
    isOwner = true;
    noAccess = false;
    paused = false;
    expired = false;
    isTrial = false;
    daysLeft = null;
    validUntil = null;
    isPlatformAdmin = false;
    outletId = null;
    outletName = null;
    businessId = null;
    businessName = '';
    timezone = 'Asia/Kolkata';
    currency = 'INR';
    country = 'IN';
    plan = 'pro';
    staffLimit = null;
    outletLimit = null;
    staffCount = 0;
    locationAllowed = true;
    weeklyOff = [];
  }

  static Future<void> load({bool afterClaim = false}) async {
    reset();
    try {
      final r = await supabase.rpc('my_account');
      final m = r is Map ? Map<String, dynamic>.from(r) : <String, dynamic>{};
      isPlatformAdmin = m['platform_admin'] == true;
      if (m['found'] != true) {
        // Brand-new UJRAT: the very first login becomes the owner.
        if (!afterClaim && await supabase.rpc('claim_owner') == true) {
          return load(afterClaim: true);
        }
        noAccess = true;
        isOwner = false;
        loaded = true;
        return;
      }
      final b = m['business'] is Map ? Map<String, dynamic>.from(m['business'] as Map) : <String, dynamic>{};
      businessId = b['id']?.toString();
      businessName = '${b['name'] ?? ''}';
      timezone = '${b['timezone'] ?? 'Asia/Kolkata'}';
      currency = '${b['currency'] ?? 'INR'}';
      country = '${b['country'] ?? 'IN'}';
      plan = '${b['plan'] ?? 'pro'}';
      slipLocalLang = languageOf('${b['language'] ?? 'hi'}').code;
      staffLimit = (b['staff_limit'] as num?)?.toInt();
      outletLimit = (b['outlet_limit'] as num?)?.toInt();
      staffCount = (b['staff_count'] as num?)?.toInt() ?? 0;
      locationAllowed = b['location_allowed'] != false; // older database: allowed
      weeklyOff = [for (final x in (b['weekly_off'] as List? ?? [])) (x as num).toInt()];
      setCurrency(currency);
      isTrial = b['is_trial'] == true;
      daysLeft = (b['days_left'] as num?)?.toInt();
      validUntil = DateTime.tryParse('${b['valid_until'] ?? ''}');
      if (b['active'] != false && b['expired'] == true) {
        expired = true;
        noAccess = true;
        isOwner = false;
      } else if (b['active'] == false) {
        paused = true;
        noAccess = true;
        isOwner = false;
      } else if (m['role'] != 'owner') {
        isOwner = false;
        outletId = m['outlet_id']?.toString();
        outletName = m['outlet_name']?.toString();
        if (outletId == null) noAccess = true;
      }
    } on PostgrestException catch (e) {
      // Database not updated to v19 yet: the old way (one business).
      final old = e.code == 'PGRST202' || e.code == '42883' || e.message.contains('my_account');
      if (!old) rethrow;
      await _loadOld();
    }
    loaded = true;
  }

  static Future<void> _loadOld() async {
    try {
      Map<String, dynamic>? row = await supabase
          .from('app_users')
          .select('role, outlet_id, outlets(name)')
          .eq('email', email)
          .maybeSingle();
      if (row == null) {
        final claimed = await supabase.rpc('claim_owner');
        if (claimed == true) row = {'role': 'owner'};
      }
      if (row == null) {
        noAccess = true;
        isOwner = false;
      } else if (row['role'] != 'owner') {
        isOwner = false;
        outletId = row['outlet_id']?.toString();
        final o = row['outlets'];
        outletName = o is Map ? o['name']?.toString() : null;
        if (outletId == null) noAccess = true;
      }
    } on PostgrestException {
      isOwner = true;
    }
  }

  /// This business's settings row (feature switches, alerts, biometric login…).
  static Future<Map<String, dynamic>?> settings([String columns = '*']) async {
    final q = supabase.from('app_settings').select(columns);
    final r = businessId == null ? await q.eq('id', 1).maybeSingle() : await q.eq('business_id', businessId!).maybeSingle();
    return r == null ? null : Map<String, dynamic>.from(r);
  }

  static Future<void> saveSettings(Map<String, dynamic> change) async {
    final q = supabase.from('app_settings').update(change);
    if (businessId == null) {
      await q.eq('id', 1);
    } else {
      await q.eq('business_id', businessId!);
    }
  }
}
