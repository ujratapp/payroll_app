import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'config.dart';

// =========================================================
// UJRAT Staff: declaration and consent, shown the first time the app opens
// (and again whenever the text changes: raise consentVersion).
// Acceptance is saved on the phone and, after login, in the database
// with date, time and phone model (owner sees it in Edit staff).
// =========================================================

const consentVersion = 1;

const consentTitle = 'Staff App Declaration & Consent';

const consentPoints = <(String, String)>[
  ('Company device',
      'This phone and the UJRAT Staff app are given to me by my employer for work. The app is managed by my '
          'employer. I will not uninstall, disable or tamper with it.'),
  ('Location',
      'While the app is running, it shares this phone\'s location with my employer, mainly to see whether I am at '
          'my workplace during working hours. My employer can see my live location and location history on a map.'),
  ('Attendance',
      'My punches from the biometric machine (or from this app) are used to record my attendance, to send me '
          'reminders and to calculate my salary.'),
  ('Photo', 'My profile photo is taken in this app and shown to my employer.'),
  ('Salary and payments',
      'My salary, advances, payments and salary slips are stored and shown to me and to my employer.'),
  ('Notifications',
      'The app sends me attendance messages, reminders and notices from my employer.'),
  ('Storage and access',
      'My data is stored securely on online servers used by my employer. Only my employer and people they '
          'authorise can see it. It is not sold to anyone.'),
  ('My rights',
      'I can ask my employer to show me or correct my data, and to delete it after I leave the job, except '
          'records that the law requires them to keep.'),
  ('Withdrawing consent',
      'I can withdraw this consent by telling my employer in writing. I understand that I may then not be able to '
          'use the company phone or this app.'),
  ('Free consent',
      'I have read and understood this declaration, or it was explained to me in a language I understand, and I '
          'give my consent freely.'),
];

Future<File> _consentFile() async =>
    File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}consent_v$consentVersion.txt');

/// True when this phone already accepted the current declaration.
Future<bool> consentAcceptedHere() async {
  try {
    return await (await _consentFile()).exists();
  } catch (_) {
    return false;
  }
}

/// Saves the acceptance in the database (called after a successful login; safe to repeat).
Future<void> recordConsent(String phone, String pin) async {
  if (!await consentAcceptedHere()) return;
  try {
    await supabase.rpc('staff_accept_consent', params: {
      'p_phone': phone,
      'p_pin': pin,
      'p_version': consentVersion,
      'p_device': '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
    });
  } catch (_) {}
}

/// Shows the declaration until it is accepted, then [child].
class ConsentGate extends StatefulWidget {
  final Widget child;
  const ConsentGate({super.key, required this.child});

  @override
  State<ConsentGate> createState() => _ConsentGateState();
}

class _ConsentGateState extends State<ConsentGate> {
  bool? _ok;

  @override
  void initState() {
    super.initState();
    consentAcceptedHere().then((v) {
      if (mounted) setState(() => _ok = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_ok == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (_ok == true) return widget.child;
    return ConsentPage(onAccepted: () => setState(() => _ok = true));
  }
}

class ConsentPage extends StatefulWidget {
  final VoidCallback onAccepted;
  const ConsentPage({super.key, required this.onAccepted});

  @override
  State<ConsentPage> createState() => _ConsentPageState();
}

class _ConsentPageState extends State<ConsentPage> {
  bool _ticked = false;
  bool _saving = false;

  Future<void> _accept() async {
    setState(() => _saving = true);
    try {
      final f = await _consentFile();
      await f.writeAsString(DateTime.now().toIso8601String());
      widget.onAccepted();
    } catch (_) {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _decline() async {
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Consent is needed'),
        content: const Text(
            'UJRAT Staff can only be used after you accept the declaration. If you have questions, please talk to '
            'your employer before accepting.'),
        actions: [
          TextButton(onPressed: () => SystemNavigator.pop(), child: const Text('Close app')),
          FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Read again')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text(consentTitle), automaticallyImplyLeading: false),
      body: Column(children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
            children: [
              const Text('Please read carefully. Tap "I Accept" only if you agree.',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              const Text('I, the user of this phone, declare and agree that:'),
              const SizedBox(height: 8),
              for (var i = 0; i < consentPoints.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 26, child: Text('${i + 1}.', style: const TextStyle(fontWeight: FontWeight.bold))),
                    Expanded(
                      child: Text.rich(TextSpan(children: [
                        TextSpan(text: '${consentPoints[i].$1}. ', style: const TextStyle(fontWeight: FontWeight.bold)),
                        TextSpan(text: consentPoints[i].$2),
                      ])),
                    ),
                  ]),
                ),
              const SizedBox(height: 4),
              Text('Declaration version $consentVersion',
                  style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
            ],
          ),
        ),
        Material(
          elevation: 4,
          color: scheme.surface,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              CheckboxListTile(
                value: _ticked,
                onChanged: (v) => setState(() => _ticked = v ?? false),
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                title: const Text('I have read and understood the above, and I accept.'),
              ),
              Row(children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _saving ? null : _decline,
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    child: const Text('Decline'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    onPressed: _ticked && !_saving ? _accept : null,
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    icon: const Icon(Icons.check),
                    label: const Text('I Accept'),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ]),
    );
  }
}
