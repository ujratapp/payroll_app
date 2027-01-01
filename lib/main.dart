import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app_lock.dart';

import 'admin_shell.dart';
import 'config.dart';
import 'leave.dart';
import 'lang.dart';
import 'splash.dart';
import 'ui.dart';
import 'updater.dart';

/// Lets the update check show its message on top of any screen.
final appNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await loadConfig();
  await Supabase.initialize(url: supabaseUrl, anonKey: supabaseAnonKey);
  await Words.init(); // language files (salary slips)
  await AppLock.load(); // optional fingerprint lock
  runApp(const PayrollApp());
  // Every time UJRAT opens: look for a newer version (after the first screen is up).
  // Look for a newer version: after the opening, and every time the app comes back to the front.
  startUpdateChecks(() => appNavigatorKey.currentState?.overlay?.context);
}

class PayrollApp extends StatefulWidget {
  const PayrollApp({super.key});

  @override
  State<PayrollApp> createState() => _PayrollAppState();
}

class _PayrollAppState extends State<PayrollApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // opened from the Android "Pay staff" widget
    if (WidgetsBinding.instance.platformDispatcher.defaultRouteName.contains('pay')) _openPay();
    _checkPayFlag();
  }

  // The widget leaves a small "open_pay.txt" note before opening Ujrat. Checked when Ujrat starts
  // and every time it comes back to the front, so it works whether Ujrat was closed or open.
  DateTime _lastPay = DateTime(2000);
  void _openPay() {
    final now = DateTime.now();
    if (now.difference(_lastPay).inSeconds < 3) return; // same tap seen twice
    _lastPay = now;
    payShortcut.value = false;
    payShortcut.value = true;
  }

  Future<void> _checkPayFlag() async {
    if (!Platform.isAndroid) return;
    try {
      final f = File('${(await getApplicationSupportDirectory()).path}/open_pay.txt');
      if (await f.exists()) {
        await f.delete();
        _openPay();
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkPayFlag();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // "Pay staff" widget tapped while UJRAT is already open
  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) async {
    if ('${routeInformation.uri}'.contains('pay')) {
      _openPay();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: appNavigatorKey,
      initialRoute: '/', // the widget's "/pay" is handled by HomePage, not as a page name
      title: 'Ujrat',
      debugShowCheckedModeBanner: false,
      theme: ujratTheme(),
      // Phones: keep every screen, button and pop-up above Android's bottom
      // buttons / gesture bar, so nothing hides under it anywhere in the app.
      builder: (context, child) => ColoredBox(
        color: Theme.of(context).colorScheme.surface,
        child: SafeArea(top: false, left: false, right: false, child: AppLockGate(appName: 'UJRAT', child: child!)),
      ),
      home: const _Root(),
    );
  }
}

/// Opening animation first (each time UJRAT starts), then login or the app.
class _Root extends StatefulWidget {
  const _Root();

  @override
  State<_Root> createState() => _RootState();
}

class _RootState extends State<_Root> {
  bool _opening = false; // no opening animation (owner's choice, 1 Jan 2027)

  @override
  Widget build(BuildContext context) {
    if (_opening) {
      return OpeningSplash(onDone: () {
        if (mounted) setState(() => _opening = false);
      });
    }
    return StreamBuilder<AuthState>(
      stream: supabase.auth.onAuthStateChange,
      builder: (context, snapshot) {
        final session = supabase.auth.currentSession;
        return session == null
            ? const LoginPage()
            : AdminShell(onReplayOpening: () => setState(() => _opening = true));
      },
    );
  }
}

// ---------------------------------------------------------
// Login screen
// ---------------------------------------------------------
class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _loading = false;
  String? _error;

  Future<void> _signIn() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await supabase.auth.signInWithPassword(
        email: _email.text.trim(),
        password: _password.text,
      );
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Could not connect. Check internet and keys.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // New business owner (email added by UJRAT) sets a password the first time.
  Future<void> _createPassword() async {
    final email = TextEditingController(text: _email.text.trim());
    final p1 = TextEditingController();
    final p2 = TextEditingController();
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Create your password'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('Use the email your UJRAT account was made with.'),
              const SizedBox(height: 12),
              TextField(
                controller: email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: p1,
                obscureText: true,
                decoration: const InputDecoration(
                    labelText: 'New password (8+ letters/numbers)', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: p2,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Type it again', border: OutlineInputBorder()),
              ),
              if (err != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(err!, style: TextStyle(color: Theme.of(c).colorScheme.error)),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (!email.text.contains('@')) {
                  set(() => err = 'Write your email.');
                } else if (p1.text.length < 8) {
                  set(() => err = 'The password needs at least 8 characters.');
                } else if (p1.text != p2.text) {
                  set(() => err = 'The two passwords are not the same.');
                } else {
                  Navigator.pop(c, true);
                }
              },
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await supabase.auth.signUp(email: email.text.trim(), password: p1.text);
      if (r.session == null && mounted) {
        setState(() => _error = 'Almost done: open the email we just sent to ${email.text.trim()}, '
            'tap the confirm link, then sign in here.');
      }
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not connect. Check internet.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Image.asset(logoAsset, height: 72),
                const SizedBox(height: 8),
                const Text(
                  'Salary and payments, made simple',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey),
                ),
                const SizedBox(height: 24),
                TextField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Email',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _password,
                  obscureText: true,
                  onSubmitted: (_) => _signIn(),
                  decoration: const InputDecoration(
                    labelText: 'Password',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      _error!,
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ),
                FilledButton(
                  onPressed: _loading ? null : _signIn,
                  child: _loading
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Sign in'),
                ),
                TextButton(
                  onPressed: _loading ? null : _createPassword,
                  child: const Text('First time? Create your password'),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Staff use the separate "UJRAT Staff" app.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey, fontSize: 12.5),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
