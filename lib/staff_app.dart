import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import 'config.dart';
import 'consent_page.dart';
import 'lang.dart';
import 'staff_calendar_page.dart';
import 'location_share.dart';
import 'staff_setup_page.dart';

// =========================================================
// Staff app: a staff member logs in with mobile number + 4-digit PIN
// and sees only their own money: advance / due, payments, salary slips.
// =========================================================

final _inr = NumberFormat.decimalPattern('en_IN');
String _rs(num v) => '$cur${_inr.format(v.abs().round())}';
double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
String _days(dynamic v) {
  final d = _n(v);
  return d == d.roundToDouble() ? d.toInt().toString() : d.toString();
}


Future<File> _phoneFile() async =>
    File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}staff_phone.txt');

Future<File> _pinFile() async =>
    File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}staff_pin.txt');

/// True when this device was used by a staff member before.
Future<bool> staffPhoneSaved() async {
  try {
    final f = await _phoneFile();
    return await f.exists() && (await f.readAsString()).trim().isNotEmpty;
  } catch (_) {
    return false;
  }
}

// ---------------------------------------------------------
// Staff app language: chosen on the phone (globe button), saved in staff_lang.txt.
// Until the staff member chooses, the business language is used.
// ---------------------------------------------------------
final staffLang = ValueNotifier<String>('en');
Words get sw => Words(staffLang.value);

Future<File> _langFile() async =>
    File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}staff_lang.txt');

/// Reads the saved language (call before runApp).
Future<void> loadStaffLang() async {
  try {
    final f = await _langFile();
    if (await f.exists()) {
      final c = (await f.readAsString()).trim();
      if (c.isNotEmpty) staffLang.value = languageOf(c).code;
    }
  } catch (_) {}
}

Future<void> setStaffLang(String code) async {
  staffLang.value = languageOf(code).code;
  try {
    await (await _langFile()).writeAsString(staffLang.value);
  } catch (_) {}
}

Future<bool> _langSaved() async {
  try {
    return await (await _langFile()).exists();
  } catch (_) {
    return false;
  }
}

/// Globe button: pick the app language.
class StaffLangButton extends StatelessWidget {
  const StaffLangButton({super.key});

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: sw('language'),
      icon: const Icon(Icons.language),
      initialValue: staffLang.value,
      onSelected: setStaffLang,
      itemBuilder: (_) => [
        for (final l in languages) PopupMenuItem(value: l.code, child: Text(l.name)),
      ],
    );
  }
}

// ---------------------------------------------------------
// This phone: a random id kept on the phone (new id after reinstall) + the model name.
// With "New phones need my approval" on, the owner must approve each new phone.
// ---------------------------------------------------------
String? _devId;
String? _devModel;

Future<String> staffDeviceId() async {
  if (_devId != null) return _devId!;
  try {
    final f = File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}device_id.txt');
    if (await f.exists()) {
      final t = (await f.readAsString()).trim();
      if (t.length >= 16) return _devId = t;
    }
    final r = Random.secure();
    final id = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    await f.writeAsString(id);
    return _devId = id;
  } catch (_) {
    return _devId = 'unknown';
  }
}

Future<String> staffDeviceModel() async {
  if (_devModel != null) return _devModel!;
  try {
    if (Platform.isAndroid) {
      final a = await DeviceInfoPlugin().androidInfo;
      final brand = a.manufacturer.isEmpty ? '' : '${a.manufacturer[0].toUpperCase()}${a.manufacturer.substring(1)} ';
      return _devModel = '$brand${a.model}'.trim();
    }
  } catch (_) {}
  return _devModel = Platform.operatingSystem;
}

/// 'ok', 'pending' (owner must approve this phone) or 'offline'
Future<String> staffDeviceCheck(String phone, String pin) async {
  try {
    final r = await supabase.rpc('staff_device_check', params: {
      'p_phone': phone,
      'p_pin': pin,
      'p_device': await staffDeviceId(),
      'p_model': await staffDeviceModel(),
    });
    if (r is Map && r['pending'] == true) return 'pending';
    return 'ok';
  } on PostgrestException catch (e) {
    // database not on v28 yet: no phone approval
    return e.message.contains('staff_device_check') ? 'ok' : 'offline';
  } catch (_) {
    return 'offline';
  }
}

/// Login problem; [wrongPin] = the saved PIN must be forgotten.
class StaffLoginError {
  final String message;
  final bool wrongPin;
  StaffLoginError(this.message, {this.wrongPin = false});
  @override
  String toString() => message;
}

// ---------------------------------------------------------
// Login
// ---------------------------------------------------------
class StaffLoginPage extends StatefulWidget {
  const StaffLoginPage({super.key});

  @override
  State<StaffLoginPage> createState() => _StaffLoginPageState();
}

class _StaffLoginPageState extends State<StaffLoginPage> {
  final _phone = TextEditingController();
  final _pin = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Company phone: remembers number + PIN and opens the account straight away
    // (staff stay logged in until they tap "Log out").
    () async {
      try {
        final f = await _phoneFile();
        if (await f.exists()) {
          final p = (await f.readAsString()).trim();
          if (mounted && p.isNotEmpty) setState(() => _phone.text = p);
        }
        final pf = await _pinFile();
        if (await pf.exists()) {
          final pin = (await pf.readAsString()).trim();
          if (mounted && pin.length == 4 && _phone.text.isNotEmpty) {
            _pin.text = pin;
            _go();
          }
        }
      } catch (_) {}
    }();
  }

  @override
  void dispose() {
    _phone.dispose();
    _pin.dispose();
    super.dispose();
  }

  /// true = this phone is approved. Shows "waiting for approval" with "Check again".
  Future<bool> _waitForApproval(String ph, String pin) async {
    while (mounted) {
      final st = await staffDeviceCheck(ph, pin);
      if (st != 'pending') return true; // ok, or no internet (the account checks again later)
      if (!mounted) return false;
      final again = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.phonelink_lock_outlined, size: 40),
          title: Text(sw('dev_wait_title')),
          content: Text(sw('dev_wait_body')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(sw('cancel'))),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(sw('check_again'))),
          ],
        ),
      );
      if (again != true) {
        if (mounted) setState(() => _error = sw('dev_wait_title'));
        return false;
      }
    }
    return false;
  }

  Future<void> _go() async {
    final ph = _phone.text.replaceAll(RegExp(r'\D'), '');
    final pin = _pin.text.trim();
    if (ph.length < 10) {
      setState(() => _error = sw('err_mobile'));
      return;
    }
    if (!RegExp(r'^\d{4}$').hasMatch(pin)) {
      setState(() => _error = sw('err_pin'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = await fetchStaffAccount(ph, pin);
      setCurrency(data['currency']?.toString());
      // first login on this phone: use the business language until the staff member picks one
      if (!await _langSaved() && data['lang'] != null) await setStaffLang('${data['lang']}');
      recordConsent(ph, pin); // saves "declaration accepted" with date + phone model
      try {
        await (await _phoneFile()).writeAsString(ph);
        await (await _pinFile()).writeAsString(pin);
      } catch (_) {}
      if (!mounted) return;
      // New phone? The owner must approve it first (Settings > New phones need my approval)
      if (!await _waitForApproval(ph, pin)) return;
      if (!mounted) return;
      // Android: location, battery etc. must all be ON before the account opens.
      final ready = await ensureStaffPhoneReady(context, ph, pin);
      if (!ready) {
        if (mounted) setState(() => _error = sw('err_perms'));
        return;
      }
      if (!mounted) return;
      _pin.clear();
      final r = await Navigator.push<String>(
        context,
        MaterialPageRoute(builder: (_) => MyAccountPage(phone: ph, pin: pin, first: data)),
      );
      if (r == 'out') {
        try {
          final pf = await _pinFile();
          if (await pf.exists()) await pf.delete();
        } catch (_) {}
      }
      if (r == 'device' && mounted) {
        setState(() => _error = sw('dev_removed'));
      }
      if (r == 'locked' && mounted) {
        setState(() => _error = sw('err_perm_off'));
      }
    } catch (e) {
      // wrong / changed PIN: forget the saved one so it is not tried again
      if (e is StaffLoginError && e.wrongPin) {
        try {
          final pf = await _pinFile();
          if (await pf.exists()) await pf.delete();
        } catch (_) {}
        _pin.clear();
      }
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // "Forgot PIN": sends a request to the owner (shown in owner UJRAT + phone alert)
  Future<void> _forgotPin() async {
    final ph = _phone.text.replaceAll(RegExp(r'\D'), '');
    if (ph.length < 10) {
      setState(() => _error = sw('forgot_first'));
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(sw('forgot_title')),
        content: Text(sw('forgot_body', {'phone': ph})),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(sw('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(sw('send_request'))),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await supabase.rpc('staff_forgot_pin', params: {'p_phone': ph});
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(sw('request_sent')),
          content: Text(sw('request_sent_body')),
          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: Text(sw('ok')))],
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _error = sw('send_failed'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: staffLang,
      builder: (context, _, __) => Scaffold(
      appBar: AppBar(title: Text(sw('login_title')), actions: const [StaffLangButton()]),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(24),
            children: [
              Image.asset(logoAsset, height: 60),
              const SizedBox(height: 8),
              Text(sw('tagline'), textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
              const SizedBox(height: 24),
              TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                maxLength: 10,
                decoration: InputDecoration(
                  labelText: sw('mobile'),
                  border: OutlineInputBorder(),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _pin,
                keyboardType: TextInputType.number,
                obscureText: true,
                maxLength: 4,
                onSubmitted: (_) => _go(),
                decoration: InputDecoration(
                  labelText: sw('pin4'),
                  border: OutlineInputBorder(),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 16),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(_error!,
                      style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              FilledButton(
                onPressed: _busy ? null : _go,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                child: _busy
                    ? const SizedBox(
                        height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(sw('login'), style: const TextStyle(fontSize: 16)),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: _busy ? null : _forgotPin,
                child: Text(sw('forgot_pin')),
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }
}

/// Asks the database for this staff member's own account. Throws [StaffLoginError] on error.
Future<Map<String, dynamic>> fetchStaffAccount(String phone, String pin) async {
  dynamic r;
  try {
    r = await supabase.rpc('staff_view', params: {'p_phone': phone, 'p_pin': pin});
  } catch (e) {
    throw StaffLoginError(sw('err_internet'));
  }
  if (r is! Map) throw StaffLoginError(sw('err_generic'));
  final m = Map<String, dynamic>.from(r);
  if (m['error'] == 'locked') {
    throw StaffLoginError(sw('err_too_many', {'min': m['minutes'] ?? 30}), wrongPin: true);
  }
  if (m['error'] == 'expired') throw StaffLoginError(sw('acc_off'));
  if (m['error'] != null) throw StaffLoginError(sw('err_wrong'), wrongPin: true);
  return m;
}

// ---------------------------------------------------------
// My account
// ---------------------------------------------------------
class MyAccountPage extends StatefulWidget {
  final String phone;
  final String pin;
  final Map<String, dynamic> first;
  const MyAccountPage({super.key, required this.phone, required this.pin, required this.first});

  @override
  State<MyAccountPage> createState() => _MyAccountPageState();
}

class _MyAccountPageState extends State<MyAccountPage> with WidgetsBindingObserver {
  late Map<String, dynamic> _d = widget.first;
  bool _busy = false;
  Words get w => sw;

  // If location / battery permission is turned off, a red warning shows (no logout).
  StreamSubscription<ServiceStatus>? _gpsSub;
  Timer? _guard;
  bool _locOff = false;

  Future<void> _confirmLogout() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(w('logout_q')),
        content: Text(w('logout_body')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(w('stay'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(w('logout'))),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await _report('logout'); // owner sees "logged out" on Home
    if (mounted) Navigator.pop(context, 'out');
  }

  void _langChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    staffLang.addListener(_langChanged);
    _report('login'); // clears an earlier "logged out" alert for the owner
    if (LocationShare.supported && LocationShare.required) {
      WidgetsBinding.instance.addObserver(this);
      _gpsSub = Geolocator.getServiceStatusStream().listen((s) {
        if (s == ServiceStatus.disabled) {
          _setLocOff(true);
        } else {
          _verify();
        }
      }, onError: (_) {});
      _guard = Timer.periodic(const Duration(seconds: 20), (_) => _verify());
    }
  }

  @override
  void dispose() {
    staffLang.removeListener(_langChanged);
    WidgetsBinding.instance.removeObserver(this);
    _gpsSub?.cancel();
    _guard?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _verify();
  }

  Future<void> _verify() async {
    final ok = await staffPermissionsStillOk();
    if (ok == _locOff) _setLocOff(!ok);
  }

  // Tells the owner (Home alert) when location goes off, and clears it when it is back on
  void _setLocOff(bool off) {
    if (off == _locOff) return;
    if (mounted) setState(() => _locOff = off);
    _report(off ? 'location_off' : 'location_on');
  }

  Future<void> _report(String kind) async {
    try {
      await supabase
          .rpc('staff_event', params: {'p_phone': widget.phone, 'p_pin': widget.pin, 'p_kind': kind})
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // database not on v27 yet / no internet: the owner still gets the "no location" alert
    }
  }

  Future<void> _fixLocation() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      await Geolocator.openLocationSettings();
    } else {
      await Geolocator.openAppSettings();
    }
  }

  // ---- profile photo: taken once, then locked ----
  Uint8List? get _photo {
    final p = _d['photo'];
    if (p is! String || p.isEmpty) return null;
    try {
      return base64Decode(p);
    } catch (_) {
      return null;
    }
  }

  Future<void> _takePhoto() async {
    final x = await ImagePicker().pickImage(
      source: ImageSource.camera,
      preferredCameraDevice: CameraDevice.front,
      maxWidth: 480,
      imageQuality: 70,
    );
    if (x == null || !mounted) return;
    final bytes = await x.readAsBytes();
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(w('photo_q')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.memory(bytes, height: 240, fit: BoxFit.cover),
          ),
          const SizedBox(height: 12),
          Text(w('photo_once')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(w('retake'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(w('save'))),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      final r = await supabase.rpc('staff_set_photo', params: {
        'p_phone': widget.phone,
        'p_pin': widget.pin,
        'p_photo': base64Encode(bytes),
      });
      if (r is Map && r['ok'] == true) {
        await _refresh();
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(r is Map && r['error'] == 'locked' ? w('photo_locked') : w('photo_failed')),
        ));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(w('err_internet'))));
      }
    }
    if (mounted) setState(() => _busy = false);
  }

  // ---------- Phone punch: location + selfie ----------
  bool _punching = false;

  Future<void> _punch(String kind) async {
    if (_punching) return;
    setState(() => _punching = true);
    String? msg;
    var good = false;
    try {
      // 1. location (must be inside the shop area)
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        msg = w('punch_allow_loc');
        return;
      }
      if (!await Geolocator.isLocationServiceEnabled()) {
        msg = w('punch_gps_on');
        await Geolocator.openLocationSettings();
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.best, timeLimit: Duration(seconds: 25)),
      );
      if (!mounted) return;
      // 2. selfie (front camera)
      final x = await ImagePicker().pickImage(
        source: ImageSource.camera,
        preferredCameraDevice: CameraDevice.front,
        maxWidth: 360,
        imageQuality: 55,
      );
      if (x == null) {
        msg = w('punch_selfie');
        return;
      }
      final bytes = await x.readAsBytes();
      // 3. save
      final r = await supabase.rpc('staff_punch', params: {
        'p_phone': widget.phone,
        'p_pin': widget.pin,
        'p_kind': kind,
        'p_lat': pos.latitude,
        'p_lng': pos.longitude,
        'p_acc': pos.accuracy,
        'p_mocked': pos.isMocked,
        'p_selfie': base64Encode(bytes),
        'p_device': await staffDeviceId(),
      });
      final m = r is Map ? Map<String, dynamic>.from(r) : <String, dynamic>{};
      switch (m['error']) {
        case null:
          good = true;
          msg = kind == 'in'
              ? w('punched_in', {'time': m['time']})
              : w('punched_out', {'time': m['time']});
        case 'outside':
          msg = w('punch_far', {'m': m['distance']});
        case 'weak_gps':
          msg = w('punch_weak');
        case 'fake_gps':
          msg = w('punch_fake');
        case 'no_shop_area':
          msg = w('punch_no_area');
        case 'device':
          msg = w('dev_removed');
        case 'not_enabled':
          msg = w('punch_off');
        default:
          msg = w('punch_failed');
      }
      if (good) await _refresh();
    } catch (_) {
      msg = w('punch_no_net');
    } finally {
      if (mounted) {
        setState(() => _punching = false);
        if (msg != null) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(msg),
            backgroundColor: good ? Colors.green.shade700 : Colors.red.shade700,
          ));
        }
      }
    }
  }

  Widget _punchCard() {
    final tin = _d['today_in'] as String?;
    final tout = _d['today_out'] as String?;
    return _card(
      color: Colors.indigo.shade50,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(w('today_att'), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        const SizedBox(height: 4),
        Text(w('in_out', {'in': tin ?? '-', 'out': tout ?? '-'})),
        const SizedBox(height: 10),
        if (_punching)
          const Center(child: Padding(padding: EdgeInsets.all(8), child: CircularProgressIndicator()))
        else
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: () => _punch('in'),
                style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52), backgroundColor: Colors.green.shade700),
                icon: const Icon(Icons.login),
                label: Text(w('punch_in')),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.icon(
                onPressed: tin == null ? null : () => _punch('out'),
                style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52), backgroundColor: Colors.orange.shade800),
                icon: const Icon(Icons.logout),
                label: Text(w('punch_out')),
              ),
            ),
          ]),
        const SizedBox(height: 6),
        Text(w('punch_hint'),
            style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
      ]),
    );
  }

  Future<void> _refresh() async {
    setState(() => _busy = true);
    try {
      final d = await fetchStaffAccount(widget.phone, widget.pin);
      if (mounted) setState(() => _d = d);
      // the owner approved another phone / removed this one
      if (await staffDeviceCheck(widget.phone, widget.pin) == 'pending') {
        if (mounted) Navigator.pop(context, 'device');
        return;
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
    if (mounted) setState(() => _busy = false);
  }

  Widget _card({required Widget child, Color? color}) => Card(
        color: color,
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(padding: const EdgeInsets.all(16), child: child),
      );

  Widget _line(String label, String value, {Color? color, bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Expanded(child: Text(label)),
            Text(value,
                style: TextStyle(
                    color: color,
                    fontWeight: bold ? FontWeight.bold : FontWeight.w500,
                    fontSize: bold ? 16 : 14)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final bal = _n(_d['balance']);
    final payments = List<Map<String, dynamic>>.from(
        (_d['payments'] as List? ?? const []).map((e) => Map<String, dynamic>.from(e)));
    final slips = List<Map<String, dynamic>>.from(
        (_d['slips'] as List? ?? const []).map((e) => Map<String, dynamic>.from(e)));
    final now = DateTime.now();
    final thisMonth = payments.where((p) {
      final d = DateTime.tryParse('${p['date']}');
      return d != null && d.year == now.year && d.month == now.month;
    }).toList();
    final thisMonthTotal = thisMonth.fold<double>(0, (a, p) => a + _n(p['amount']));
    final older = payments.where((p) => !thisMonth.contains(p)).toList();

    final balColor = bal < 0
        ? Colors.red.shade700
        : bal > 0
            ? Colors.green.shade700
            : Colors.grey.shade800;
    final balText = bal < 0
        ? w('bal_adv', {'amount': _rs(bal)})
        : bal > 0
            ? w('bal_due', {'amount': _rs(bal)})
            : w('bal_paid');

    Widget payTile(Map<String, dynamic> p) {
      final d = DateTime.tryParse('${p['date']}');
      final note = (p['note'] ?? '').toString().trim();
      return ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(w.purpose(p['purpose']?.toString())),
        subtitle: Text([
          if (d != null) w.date(d),
          if (note.isNotEmpty) note,
        ].join('  ·  ')),
        trailing: Text(_rs(_n(p['amount'])),
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
      );
    }

    // Back button: ask before logging out
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLogout();
      },
      child: Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Text(w('my_account')),
        actions: [
          IconButton(
            tooltip: w('refresh'),
            onPressed: _busy ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
          const StaffLangButton(),
          TextButton(
            onPressed: _confirmLogout,
            child: Text(w('logout')),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                    16, 12, 16, 32 + MediaQuery.of(context).padding.bottom),
                children: [
                  if (_locOff)
                    _card(
                      color: Colors.red.shade50,
                      child: Row(children: [
                        Icon(Icons.location_off, color: Colors.red.shade700),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(w('loc_off'), style: const TextStyle(fontWeight: FontWeight.bold)),
                        ),
                        FilledButton(onPressed: _fixLocation, child: Text(w('turn_on'))),
                      ]),
                    ),
                  Row(children: [
                    CircleAvatar(
                      radius: 34,
                      backgroundColor: Colors.grey.shade200,
                      backgroundImage: _photo == null ? null : MemoryImage(_photo!),
                      child: _photo == null
                          ? Text('${_d['name'] ?? '?'}'.isEmpty ? '?' : '${_d['name']}'[0],
                              style: const TextStyle(fontSize: 26))
                          : null,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(w('hello', {'name': _d['name'] ?? ''}),
                            style: Theme.of(context)
                                .textTheme
                                .headlineSmall
                                ?.copyWith(fontWeight: FontWeight.bold)),
                        if ((_d['designation'] ?? '').toString().isNotEmpty)
                          Text('${_d['designation']}',
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                        if ((_d['outlet'] ?? '').toString().isNotEmpty)
                          // salary amount is not shown on the home screen (only in slips)
                          Text('${_d['outlet']}', style: TextStyle(color: Colors.grey.shade700)),
                      ]),
                    ),
                  ]),
                  // first photo, or a new one when the owner allowed it ("Allow new photo")
                  if (_d['dp_locked'] != true)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : _takePhoto,
                        icon: const Icon(Icons.camera_alt_outlined),
                        label: Text(_photo == null ? w('take_photo') : w('new_photo')),
                      ),
                    ),
                  const SizedBox(height: 14),

                  // ---- phone punch (when the owner uses phone punch) ----
                  if (_d['punch_mode'] == 'phone' || _d['punch_mode'] == 'both') _punchCard(),

                  // ---- my attendance + notices ----
                  FilledButton.tonalIcon(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => StaffCalendarPage(phone: widget.phone, pin: widget.pin),
                      ),
                    ),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    icon: const Icon(Icons.calendar_month_outlined),
                    label: Text(w('my_attendance')),
                  ),
                  _StaffNotices(phone: widget.phone, pin: widget.pin),
                  const SizedBox(height: 14),

                  // ---- balance today ----
                  _card(
                    color: balColor.withValues(alpha: 0.08),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(w('salary_status'), style: const TextStyle(color: Colors.grey)),
                        const SizedBox(height: 4),
                        Text(balText,
                            style: TextStyle(
                                fontSize: 20, fontWeight: FontWeight.bold, color: balColor)),
                        const SizedBox(height: 4),
                        Text(
                          w('bal_note'),
                          style: TextStyle(fontSize: 12.5, color: Colors.grey),
                        ),
                      ],
                    ),
                  ),

                  // ---- this month ----
                  _card(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(w('taken_month'),
                                  style: Theme.of(context).textTheme.titleMedium),
                            ),
                            Text(_rs(thisMonthTotal),
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold, fontSize: 18)),
                          ],
                        ),
                        if (thisMonth.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(w('none_month'),
                                style: const TextStyle(color: Colors.grey)),
                          ),
                        for (final p in thisMonth) payTile(p),
                      ],
                    ),
                  ),

                  // ---- salary slips ----
                  if (slips.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                      child: Text(w('slips'),
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                  for (final s in slips)
                    _card(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(w.month(DateTime.tryParse('${s['month']}') ?? DateTime.now()),
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 16)),
                          const Divider(),
                          if (s['actual_days'] != null)
                            _line(w('days_worked'), w('n_days', {'n': _days(s['actual_days'])})),
                          if (_n(s['paid_leave']) > 0)
                            _line(w('paid_leave'), w('n_days', {'n': _days(s['paid_leave'])})),
                          _line(w('days_counted'), w('n_days', {'n': _days(s['days'])})),
                          _line(w('salary_days'), _rs(_n(s['earned']))),
                          if (_n(s['previous']) != 0)
                            _line(
                                _n(s['previous']) < 0
                                    ? w('adv_before')
                                    : w('due_before'),
                                _rs(_n(s['previous'])),
                                color: _n(s['previous']) < 0 ? Colors.red.shade700 : null),
                          if (_n(s['paid']) > 0)
                            _line(w('taken_in_month'), '− ${_rs(_n(s['paid']))}'),
                          if (_n(s['adjustment']) != 0)
                            _line(
                                _n(s['adjustment']) < 0
                                    ? w('deduction')
                                    : w('added'),
                                _rs(_n(s['adjustment'])),
                                color: _n(s['adjustment']) < 0
                                    ? Colors.red.shade700
                                    : Colors.green.shade700),
                          if ((s['adjustment_note'] ?? '').toString().trim().isNotEmpty)
                            Text('(${s['adjustment_note']})',
                                style: const TextStyle(fontSize: 12.5, color: Colors.grey)),
                          const Divider(),
                          _line(
                            _n(s['closing']) < 0
                                ? w('you_adv')
                                : w('we_pay'),
                            _rs(_n(s['closing'])),
                            bold: true,
                            color: _n(s['closing']) < 0
                                ? Colors.red.shade700
                                : Colors.green.shade700,
                          ),
                        ],
                      ),
                    ),

                  // ---- older payments ----
                  if (older.isNotEmpty)
                    _card(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(w('earlier'),
                              style: Theme.of(context).textTheme.titleMedium),
                          for (final p in older) payTile(p),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
    );
  }
}


// ---------------------------------------------------------
// Notices from the owner (newest 3; "See all" for the rest)
// ---------------------------------------------------------
class _StaffNotices extends StatefulWidget {
  final String phone;
  final String pin;
  const _StaffNotices({required this.phone, required this.pin});

  @override
  State<_StaffNotices> createState() => _StaffNoticesState();
}

class _StaffNoticesState extends State<_StaffNotices> {
  List<Map<String, dynamic>> _list = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await supabase.rpc('staff_board', params: {'p_phone': widget.phone, 'p_pin': widget.pin});
      if (r is List && mounted) {
        setState(() => _list = [for (final x in r) Map<String, dynamic>.from(x)]);
      }
    } catch (_) {}
  }

  String _when(dynamic v) {
    final d = DateTime.tryParse('$v')?.toLocal();
    if (d == null) return '';
    return '${d.day}/${d.month}  ${d.hour % 12 == 0 ? 12 : d.hour % 12}:${d.minute.toString().padLeft(2, '0')} '
        '${d.hour < 12 ? 'am' : 'pm'}';
  }

  Widget _item(Map<String, dynamic> n) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.campaign_outlined),
        title: Text('${n['title']}', style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text([
          if ((n['body'] ?? '').toString().isNotEmpty) '${n['body']}',
          _when(n['at']),
        ].join('\n')),
      );

  @override
  Widget build(BuildContext context) {
    if (_list.isEmpty) return const SizedBox.shrink();
    return Card(
      margin: const EdgeInsets.only(top: 12),
      color: Colors.amber.shade50,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(sw('notices'),
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          for (final n in _list.take(3)) _item(n),
          if (_list.length > 3)
            TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (c) => SafeArea(
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    shrinkWrap: true,
                    children: [for (final n in _list) _item(n)],
                  ),
                ),
              ),
              child: Text(sw('see_all_notices')),
            ),
        ]),
      ),
    );
  }
}
