import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'access.dart';
import 'config.dart';

// =========================================================
// Free trial and paid-until date (set by the UJRAT admin in Clients).
// When it ends the owner sees "buy Lite / Pro" and staff cannot log in. Data is kept.
// =========================================================

/// The sales number clients see (Clients > "Your sales contact"), saved in platform_settings.
Future<String> supportPhone() async {
  try {
    final r = await supabase.from('platform_settings').select('value').eq('key', 'support_phone').maybeSingle();
    return '${r?['value'] ?? ''}'.trim();
  } catch (_) {
    return '';
  }
}

Future<void> contactUjrat(BuildContext context, {String? message}) async {
  final ph = (await supportPhone()).replaceAll(RegExp(r'\D'), '');
  if (ph.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please contact the person who gave you UJRAT.')));
    }
    return;
  }
  final full = ph.length == 10 ? '91$ph' : ph;
  final text = Uri.encodeComponent(message ?? 'Hello, I want to buy UJRAT for ${Access.businessName}.');
  final ok = await launchUrl(Uri.parse('https://wa.me/$full?text=$text'), mode: LaunchMode.externalApplication);
  if (!ok) await launchUrl(Uri.parse('tel:+$full'));
}

String _d(DateTime d) => DateFormat('d MMM yyyy').format(d);

/// Owner app, when the trial or paid period is over.
class PlanEndedScreen extends StatelessWidget {
  final Widget? adminButton;
  const PlanEndedScreen({super.key, this.adminButton});

  Widget _plan(String name, String price, List<String> lines, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          border: Border.all(color: color.withValues(alpha: 0.5)),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: color)),
          if (price.isNotEmpty) Text(price, style: TextStyle(color: Colors.grey.shade700)),
          const SizedBox(height: 8),
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.check, size: 16, color: color),
                const SizedBox(width: 6),
                Expanded(child: Text(l, style: const TextStyle(fontSize: 13))),
              ]),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final trial = Access.isTrial;
    final until = Access.validUntil;
    return Scaffold(
      appBar: AppBar(title: Image.asset(logoAsset, height: 30)),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.workspace_premium_outlined, size: 56, color: Colors.amber.shade800),
              const SizedBox(height: 12),
              Text(trial ? 'Your free trial has ended' : 'Your UJRAT plan has ended',
                  textAlign: TextAlign.center, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(
                '${Access.businessName}${until == null ? '' : ' · ended on ${_d(until)}'}\n'
                'All your staff, attendance and salary data is safe. Buy a plan to continue where you left off.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _plan('Lite', '', const ['1 outlet', 'Up to 15 staff', 'Phone punch with selfie', 'Salary slips, staff app'],
                    Colors.teal.shade700),
                const SizedBox(width: 12),
                _plan('Pro', '', const ['Many outlets, no staff limit', 'Biometric machine or phone punch', 'Everything in Lite', 'Live staff location on request'],
                    Colors.indigo.shade700),
              ]),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: () => contactUjrat(context),
                icon: const Icon(Icons.chat_outlined),
                label: const Text('Buy now: contact UJRAT'),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              ),
              const SizedBox(height: 10),
              if (adminButton != null) adminButton!,
              TextButton(
                onPressed: () {
                  Access.reset();
                  supabase.auth.signOut();
                },
                child: const Text('Sign out'),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Home strip: "Free trial: 3 days left" / "Plan ends in 5 days" (only near the end).
class TrialBanner extends StatelessWidget {
  const TrialBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final left = Access.daysLeft;
    if (left == null || Access.expired) return const SizedBox.shrink();
    if (!Access.isTrial && left > 7) return const SizedBox.shrink();
    final text = Access.isTrial
        ? (left == 0 ? 'Free trial: last day today' : 'Free trial: $left day${left == 1 ? '' : 's'} left')
        : (left == 0 ? 'Your UJRAT plan ends today' : 'Your UJRAT plan ends in $left day${left == 1 ? '' : 's'}');
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Colors.amber.shade50,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: Colors.amber.shade700.withValues(alpha: 0.5)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(children: [
            Icon(Icons.workspace_premium_outlined, color: Colors.amber.shade900),
            const SizedBox(width: 12),
            Expanded(
              child: Text(text, style: TextStyle(fontWeight: FontWeight.bold, color: Colors.amber.shade900)),
            ),
            FilledButton(
              onPressed: () => contactUjrat(context),
              style: FilledButton.styleFrom(backgroundColor: Colors.amber.shade800),
              child: Text(Access.isTrial ? 'Buy Lite / Pro' : 'Renew'),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Clients list: one line about the trial / paid period.
String subscriptionLine(Map b) {
  final until = DateTime.tryParse('${b['valid_until'] ?? ''}');
  final left = (b['days_left'] as num?)?.toInt();
  if (until == null) return 'No end date';
  final what = b['is_trial'] == true ? 'Trial' : 'Paid';
  if (left != null && left < 0) return '$what ENDED on ${_d(until)}';
  return '$what till ${_d(until)}  ·  $left day${left == 1 ? '' : 's'} left';
}

/// Clients > edit: buttons that change the trial / paid period at once. Returns true if changed.
class SubscriptionEditor extends StatefulWidget {
  final Map<String, dynamic> business;
  final VoidCallback onChanged;
  const SubscriptionEditor({super.key, required this.business, required this.onChanged});

  @override
  State<SubscriptionEditor> createState() => _SubscriptionEditorState();
}

class _SubscriptionEditorState extends State<SubscriptionEditor> {
  late Map<String, dynamic> b = Map<String, dynamic>.from(widget.business);

  Future<void> _set(DateTime? until, bool trial) async {
    try {
      await supabase.rpc('admin_set_validity', params: {
        'p_id': b['id'],
        'p_until': until == null ? null : DateFormat('yyyy-MM-dd').format(until),
        'p_trial': trial,
      });
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      setState(() {
        b['valid_until'] = until == null ? null : DateFormat('yyyy-MM-dd').format(until);
        b['is_trial'] = trial;
        b['days_left'] = until?.difference(today).inDays;
      });
      widget.onChanged();
    } on PostgrestException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e.message.contains('admin_set_validity') ? 'Run schema_v29.sql in Supabase first.' : e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final until = DateTime.tryParse('${b['valid_until'] ?? ''}');
    // paid periods continue from the current end date if it is still running
    final from = until != null && !until.isBefore(today) ? until : today;
    DateTime plus(int m) => DateTime(from.year, from.month + m, from.day);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Subscription', style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: 4),
      Text(subscriptionLine(b), style: TextStyle(color: Colors.grey.shade800)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton(onPressed: () => _set(today.add(const Duration(days: 7)), true), child: const Text('Trial: 7 days from today')),
        OutlinedButton(onPressed: () => _set(plus(1), false), child: const Text('Paid: +1 month')),
        OutlinedButton(onPressed: () => _set(plus(3), false), child: const Text('Paid: +3 months')),
        OutlinedButton(onPressed: () => _set(plus(12), false), child: const Text('Paid: +1 year')),
        OutlinedButton(onPressed: () => _set(null, false), child: const Text('No end date')),
        OutlinedButton(
          onPressed: () => _set(today.subtract(const Duration(days: 1)), b['is_trial'] == true),
          style: OutlinedButton.styleFrom(foregroundColor: Colors.red.shade700),
          child: const Text('End now'),
        ),
      ]),
    ]);
  }
}

/// Clients page top: the phone number clients see on "Buy now".
class SupportPhoneCard extends StatefulWidget {
  const SupportPhoneCard({super.key});

  @override
  State<SupportPhoneCard> createState() => _SupportPhoneCardState();
}

class _SupportPhoneCardState extends State<SupportPhoneCard> {
  String _phone = '';

  @override
  void initState() {
    super.initState();
    supportPhone().then((v) {
      if (mounted) setState(() => _phone = v);
    });
  }

  Future<void> _edit() async {
    final t = TextEditingController(text: _phone);
    final v = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Your sales contact'),
        content: SizedBox(
          width: 380,
          child: TextField(
            controller: t,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: 'WhatsApp number',
              helperText: 'Clients see "Buy now" with this number when their trial or plan ends',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, t.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (v == null) return;
    try {
      await supabase.from('platform_settings').upsert({'key': 'support_phone', 'value': v});
      if (mounted) setState(() => _phone = v);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: const Icon(Icons.support_agent_outlined),
        title: const Text('Your sales contact (shown to clients)'),
        subtitle: Text(_phone.isEmpty ? 'Not set: tap to add your WhatsApp number' : _phone),
        trailing: const Icon(Icons.edit_outlined),
        onTap: _edit,
      ),
    );
  }
}
