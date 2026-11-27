import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'access.dart';
import 'lang.dart';
import 'config.dart';

// =========================================================
// Business details (owner): name, time zone, currency, weekly off days.
// Time zone decides "today", shop hours and reminders for this business.
// =========================================================

const timeZones = <(String, String)>[
  ('Asia/Kolkata', 'India (IST)'),
  ('Asia/Kathmandu', 'Nepal'),
  ('Asia/Dhaka', 'Bangladesh'),
  ('Asia/Karachi', 'Pakistan'),
  ('Asia/Colombo', 'Sri Lanka'),
  ('Asia/Dubai', 'UAE / Oman (Gulf)'),
  ('Asia/Riyadh', 'Saudi Arabia / Kuwait / Bahrain'),
  ('Asia/Qatar', 'Qatar'),
  ('Asia/Singapore', 'Singapore / Malaysia'),
  ('Asia/Jakarta', 'Indonesia (Jakarta)'),
  ('Africa/Nairobi', 'Kenya / East Africa'),
  ('Africa/Lagos', 'Nigeria / West Africa'),
  ('Africa/Johannesburg', 'South Africa'),
  ('Europe/London', 'United Kingdom'),
  ('Europe/Berlin', 'Central Europe'),
  ('America/New_York', 'USA East'),
  ('America/Chicago', 'USA Central'),
  ('America/Los_Angeles', 'USA West'),
  ('America/Toronto', 'Canada (Toronto)'),
  ('Australia/Sydney', 'Australia (Sydney)'),
];

const currencies = <(String, String)>[
  ('INR', '₹ Indian Rupee (INR)'),
  ('NPR', 'रू Nepali Rupee (NPR)'),
  ('BDT', '৳ Bangladeshi Taka (BDT)'),
  ('PKR', 'Rs Pakistani Rupee (PKR)'),
  ('LKR', 'Rs Sri Lankan Rupee (LKR)'),
  ('AED', 'AED UAE Dirham'),
  ('SAR', 'SAR Saudi Riyal'),
  ('QAR', 'QAR Qatari Riyal'),
  ('OMR', 'OMR Omani Rial'),
  ('KWD', 'KWD Kuwaiti Dinar'),
  ('BHD', 'BHD Bahraini Dinar'),
  ('SGD', 'S\$ Singapore Dollar'),
  ('MYR', 'RM Malaysian Ringgit'),
  ('KES', 'KSh Kenyan Shilling'),
  ('NGN', '₦ Nigerian Naira'),
  ('ZAR', 'R South African Rand'),
  ('GBP', '£ British Pound'),
  ('EUR', '€ Euro'),
  ('USD', '\$ US Dollar'),
  ('CAD', 'C\$ Canadian Dollar'),
  ('AUD', 'A\$ Australian Dollar'),
];

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

String _label(List<(String, String)> list, String code) =>
    list.firstWhere((x) => x.$1 == code, orElse: () => (code, code)).$2;

/// Card for Settings: shows the business details with an Edit button.
class BusinessCard extends StatelessWidget {
  final VoidCallback onChanged;
  const BusinessCard({super.key, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    if (Access.businessId == null) {
      return const Card(
        child: ListTile(
          leading: Icon(Icons.business_outlined),
          title: Text('Business details'),
          subtitle: Text('Run schema_v19.sql in Supabase to set time zone, currency and weekly off.'),
        ),
      );
    }
    final off = Access.weeklyOff.isEmpty
        ? 'none'
        : [for (final d in [...Access.weeklyOff]..sort()) _days[(d - 1).clamp(0, 6)]].join(', ');
    return Card(
      child: ListTile(
        leading: const Icon(Icons.business_outlined),
        title: Text(Access.businessName, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text('${_label(timeZones, Access.timezone)}  ·  ${_label(currencies, Access.currency)}\n'
            'Weekly off: $off\n'
            'Plan: ${Access.isLite ? 'Lite' : 'Pro'}'
            '${Access.staffLimit != null ? '  ·  ${Access.staffCount} of ${Access.staffLimit} staff' : ''}'
            '${Access.isLite ? '  ·  phone punch' : ''}'
            '\nStaff language: ${languageOf(slipLocalLang).name}'),
        isThreeLine: true,
        trailing: OutlinedButton(
          onPressed: () async {
            if (await editBusinessDetails(context)) onChanged();
          },
          child: const Text('Edit'),
        ),
      ),
    );
  }
}

Future<bool> editBusinessDetails(BuildContext context) async {
  final name = TextEditingController(text: Access.businessName);
  var tz = Access.timezone;
  var cur = Access.currency;
  var lang = slipLocalLang;
  final off = {...Access.weeklyOff};
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: const Text('Business details'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Business name', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: timeZones.any((z) => z.$1 == tz) ? tz : null,
                isExpanded: true,
                hint: Text(tz),
                decoration: const InputDecoration(
                  labelText: 'Time zone',
                  helperText: 'Decides "today", shop hours and staff reminders',
                  border: OutlineInputBorder(),
                ),
                items: [for (final z in timeZones) DropdownMenuItem(value: z.$1, child: Text(z.$2))],
                onChanged: (v) => set(() => tz = v ?? tz),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: currencies.any((x) => x.$1 == cur) ? cur : null,
                isExpanded: true,
                hint: Text(cur),
                decoration: const InputDecoration(labelText: 'Currency', border: OutlineInputBorder()),
                items: [for (final x in currencies) DropdownMenuItem(value: x.$1, child: Text(x.$2))],
                onChanged: (v) => set(() => cur = v ?? cur),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: lang,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Staff language',
                  helperText: 'Salary slips and the staff app (staff can still change their app language)',
                  border: OutlineInputBorder(),
                ),
                items: [for (final l in languages) DropdownMenuItem(value: l.code, child: Text(l.name))],
                onChanged: (v) => set(() => lang = v ?? lang),
              ),
              const SizedBox(height: 14),
              const Text('Weekly off (no punch reminders on these days)'),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (var i = 1; i <= 7; i++)
                  FilterChip(
                    label: Text(_days[i - 1]),
                    selected: off.contains(i),
                    onSelected: (v) => set(() => v ? off.add(i) : off.remove(i)),
                  ),
              ]),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    ),
  );
  if (ok != true) return false;
  try {
    await supabase.rpc('update_my_business', params: {
      'p_name': name.text.trim(),
      'p_timezone': tz,
      'p_currency': cur,
      'p_weekly_off': (off.toList()..sort()),
    });
    if (lang != slipLocalLang) {
      try {
        await supabase.rpc('update_my_language', params: {'p_lang': lang});
      } on PostgrestException catch (e) {
        if (!e.message.contains('update_my_language')) rethrow;
        // database not on v24 yet: only for this session
        slipLocalLang = lang;
      }
    }
    await Access.load();
    return true;
  } on PostgrestException catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
    return false;
  }
}
