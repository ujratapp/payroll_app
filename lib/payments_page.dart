import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'reports.dart';

final _money = NumberFormat('#,##0');
final _dateFmt = DateFormat('dd MMM');
final _dbDate = DateFormat('yyyy-MM-dd');
final _monthFmt = DateFormat('MMMM yyyy');
const _types = ['Cash', 'UPI', 'Bank', 'Staff wallet', 'Admin wallet', 'Other']; // how it was paid
// Wallet payments also go to DayClose: staff wallet = normal entry in that outlet's day,
// admin wallet = private entry only the owner sees. Saved as payment_type 'UPI' + paid_from.
const _walletFrom = {'Staff wallet': 'staff_wallet', 'Admin wallet': 'admin_wallet'};
String _typeLabel(Map p) {
  final f = (p['paid_from'] ?? '').toString();
  if (f == 'staff_wallet') return 'Staff wallet';
  if (f == 'admin_wallet') return 'Admin wallet 🔒';
  final t = (p['payment_type'] ?? '').toString();
  return t == 'Advance' ? 'Cash' : t;
}
const _purposes = ['Salary', 'Phone', 'Medical', 'Staff commission', 'Other']; // why

/// The last person a payment was saved for (this session). New payments start with them,
/// so several entries for the same person are quick.
String? _lastPaidStaffId;

/// Staff and outlets from the last load, so "Add payment" can open at once
/// (e.g. from the phone widget) while fresh data loads in the background.
List<Map<String, dynamic>>? _cacheStaff;
List<Map<String, dynamic>>? _cacheOutlets;

/// Runs [job]; if the internet connection is stuck (common right after the phone wakes the app),
/// gives up after 8 seconds and tries once more on a fresh connection.
Future<T> _retry<T>(Future<T> Function() job) async {
  try {
    return await job().timeout(const Duration(seconds: 8));
  } on TimeoutException {
    return await job().timeout(const Duration(seconds: 15));
  }
}

double _num(dynamic v) => v is num ? v.toDouble() : 0;

class PaymentsPage extends StatefulWidget {
  /// Open the "Add payment" form straight away (from the home questions)
  final bool openAdd;
  final bool openPdf; // open the printable list once loaded
  const PaymentsPage({super.key, this.openAdd = false, this.openPdf = false});

  @override
  State<PaymentsPage> createState() => _PaymentsPageState();
}

class _PaymentsPageState extends State<PaymentsPage> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  List<Map<String, dynamic>> _payments = [];
  List<Map<String, dynamic>> _staff = [];
  List<Map<String, dynamic>> _outlets = [];
  String? _outletFilter; // null = all outlets
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    // "Add payment" (button or phone widget): open the form straight away if we already know the staff
    if (widget.openAdd && _cacheStaff != null) {
      _staff = _cacheStaff!;
      _outlets = _cacheOutlets ?? [];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openForm();
      });
      _load();
      return;
    }
    _load().then((_) {
      if (widget.openAdd && mounted && _error == null) _openForm();
      if (widget.openPdf && mounted && _error == null) _print();
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final start = _dbDate.format(_month);
      final end = _dbDate.format(DateTime(_month.year, _month.month + 1));
      // all three at the same time (faster); retried once if the connection is stuck
      final res = await _retry(() => Future.wait<dynamic>([
        supabase
            .from('payments')
            .select('*, staff(name, empcode, outlet_id)')
            .gte('paid_on', start)
            .lt('paid_on', end)
            .order('paid_on', ascending: false)
            .order('created_at', ascending: false),
        supabase.from('staff').select('id, name, empcode, active, outlet_id').order('name'),
        supabase.from('outlets').select().order('sort_order'),
      ]));
      final pay = res[0];
      final staff = res[1];
      final outlets = res[2];
      _outlets = List<Map<String, dynamic>>.from(outlets);
      _payments = List<Map<String, dynamic>>.from(pay);
      _staff = List<Map<String, dynamic>>.from(staff);
      _cacheStaff = _staff;
      _cacheOutlets = _outlets;
    } on TimeoutException {
      _error = 'The internet is slow or not connected. Tap refresh to try again.';
    } catch (e) {
      _error = e.toString();
    }
    if (mounted) setState(() => _loading = false);
  }

  void _changeMonth(int delta) {
    setState(() => _month = DateTime(_month.year, _month.month + delta));
    _load();
  }

  /// Who a new payment starts with: the last person paid (this session),
  /// else the newest payment entered this month.
  String? _defaultStaff() {
    bool active(String? id) => id != null && _staff.any((s) => s['id'].toString() == id && s['active'] == true);
    if (active(_lastPaidStaffId)) return _lastPaidStaffId;
    final list = [..._payments]
      ..sort((a, b) => '${b['created_at'] ?? ''}'.compareTo('${a['created_at'] ?? ''}'));
    for (final p in list) {
      final id = p['staff_id']?.toString();
      if (active(id)) return id;
    }
    return null;
  }

  Future<void> _openForm([Map<String, dynamic>? existing]) async {
    final message = await showDialog<String>(
      context: context,
      builder: (_) => _PaymentForm(
        existing: existing,
        staff: _staff,
        outlets: _outlets,
        presetStaffId: existing == null ? _defaultStaff() : null,
      ),
    );
    if (message != null) {
      _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message), duration: const Duration(seconds: 5)),
        );
      }
    }
  }

  void _print() {
    String? outletName;
    for (final o in _outlets) {
      if (o['id'] == _outletFilter) outletName = o['name'].toString();
    }
    final list = _shown;
    openReport(
      context,
      title: 'Payments - ${_monthFmt.format(_month)}',
      fileName: 'Payments_${DateFormat('MMM_yyyy').format(_month)}.pdf',
      build: () => paymentsReportPdf(
        month: _month,
        payments: list,
        outlets: _outlets,
        outletName: outletName,
      ),
    );
  }

  List<Map<String, dynamic>> get _shown => _outletFilter == null
      ? _payments
      : _payments.where((p) {
          final st = p['staff'];
          return st is Map && st['outlet_id'] == _outletFilter;
        }).toList();

  /// Totals by purpose for the payments on screen, e.g. "Salary ₹20,000 · Phone ₹500"
  String _purposeSummary(List<Map<String, dynamic>> list) {
    final sums = <String, double>{};
    for (final p in list) {
      final k = (p['purpose'] ?? 'Salary').toString();
      sums[k] = (sums[k] ?? 0) + _num(p['amount']);
    }
    return [
      for (final k in _purposes)
        if (sums[k] != null) '$k $cur${_money.format(sums[k])}',
    ].join('  ·  ');
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    final total = shown.fold<double>(0, (s, p) => s + _num(p['amount']));
    final wide = MediaQuery.sizeOf(context).width >= 760;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Payments'),
        actions: [
          IconButton(
            tooltip: 'One staff member: all payments',
            icon: const Icon(Icons.person_search_outlined),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const StaffPaymentsPage()),
            ).then((_) => _load()),
          ),
          IconButton(
            tooltip: 'Print / PDF',
            icon: const Icon(Icons.print_outlined),
            onPressed: _loading ? null : _print,
          ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
          if (wide)
            Padding(
              padding: const EdgeInsets.only(left: 8, right: 16),
              child: FilledButton.icon(
                onPressed: () => _openForm(),
                icon: const Icon(Icons.add),
                label: const Text('Add payment'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
                  textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
            ),
        ],
      ),
      // phones: big button at the bottom (easy for the thumb); computers: button at the top
      floatingActionButton: wide
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _openForm(),
              icon: const Icon(Icons.add),
              label: const Text('Add payment'),
            ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.chevron_left),
                      onPressed: () => _changeMonth(-1),
                    ),
                    Text(
                      _monthFmt.format(_month),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    IconButton(
                      icon: const Icon(Icons.chevron_right),
                      onPressed: () => _changeMonth(1),
                    ),
                  ],
                ),
              ),
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 16),
                child: ListTile(
                  title: Text(_outletFilter == null
                      ? 'Total paid this month'
                      : 'Total paid at this outlet'),
                  subtitle: shown.isEmpty ? null : Text(_purposeSummary(shown)),
                  trailing: Text(
                    '$cur${_money.format(total)}',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ),
              SizedBox(
                height: 52,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: const Text('All outlets'),
                        selected: _outletFilter == null,
                        onSelected: (_) => setState(() => _outletFilter = null),
                      ),
                    ),
                    for (final o in _outlets)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(o['name'].toString()),
                          selected: _outletFilter == o['id'],
                          onSelected: (_) =>
                              setState(() => _outletFilter = o['id'] as String),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(child: _body(shown)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(List<Map<String, dynamic>> shown) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('Could not load payments: $_error'),
        ),
      );
    }
    if (shown.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'No payments in this month.\nTap "Add payment" to enter one.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 96),
      itemCount: shown.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final p = shown[i];
        final staff = p['staff'];
        final name = staff is Map ? (staff['name'] ?? '').toString() : '';
        final date = DateTime.tryParse((p['paid_on'] ?? '').toString());
        final note = (p['note'] ?? '').toString();
        final parts = <String>[
          if (date != null) _dateFmt.format(date),
          (p['purpose'] ?? 'Salary').toString(),
          (p['payment_type'] ?? '').toString(),
          if (note.isNotEmpty) note,
        ];
        return ListTile(
          leading: CircleAvatar(
            child: Text(name.isEmpty ? '?' : name[0].toUpperCase()),
          ),
          title: Text(name),
          subtitle: Text(parts.join('  ·  ')),
          trailing: Text(
            '$cur${_money.format(_num(p['amount']))}',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          onTap: () => _openForm(p),
        );
      },
    );
  }
}

// ---------------------------------------------------------
// Add / edit payment form
// ---------------------------------------------------------
/// Opens "Add payment" for one staff member from any screen (e.g. while making salary).
/// Returns true when a payment was saved.
Future<bool> openAddPayment(BuildContext context,
    {required Map<String, dynamic> staff, DateTime? date}) async {
  final outlets = List<Map<String, dynamic>>.from(await supabase.from('outlets').select());
  if (!context.mounted) return false;
  final message = await showDialog<String>(
    context: context,
    builder: (_) => _PaymentForm(
      staff: [staff],
      outlets: outlets,
      presetStaffId: staff['id'].toString(),
      presetDate: date,
    ),
  );
  if (message != null && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
    );
  }
  return message != null;
}

/// Opens "Edit payment" (change amount, date, purpose, or delete) from any screen.
/// Returns true when something was saved or deleted.
Future<bool> openEditPayment(BuildContext context, Map<String, dynamic> payment,
    {Map<String, dynamic>? staff}) async {
  final res = await Future.wait<dynamic>([
    staff != null
        ? Future<List>.value([staff])
        : supabase.from('staff').select('id, name, empcode, active, outlet_id').order('name'),
    supabase.from('outlets').select(),
  ]);
  if (!context.mounted) return false;
  final message = await showDialog<String>(
    context: context,
    builder: (_) => _PaymentForm(
      existing: payment,
      staff: List<Map<String, dynamic>>.from(res[0] as List),
      outlets: List<Map<String, dynamic>>.from(res[1] as List),
    ),
  );
  if (message != null && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
    );
  }
  return message != null;
}

class _PaymentForm extends StatefulWidget {
  final Map<String, dynamic>? existing;
  final List<Map<String, dynamic>> staff;
  final List<Map<String, dynamic>> outlets;
  final String? presetStaffId; // open already set to this person
  final DateTime? presetDate;
  const _PaymentForm({
    this.existing,
    required this.staff,
    required this.outlets,
    this.presetStaffId,
    this.presetDate,
  });

  @override
  State<_PaymentForm> createState() => _PaymentFormState();
}

class _PaymentFormState extends State<_PaymentForm> {
  late final TextEditingController _amount;
  late final TextEditingController _note;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _amountFocus = FocusNode();
  String? _staffId;
  late DateTime _date;
  String _type = 'Cash';
  String _purpose = 'Salary';
  bool _saving = false;
  String? _error;
  String? _done; // "Saved: ..." after "Save & add another"
  String? _lastMessage;

  bool get _isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    final amt = e?['amount'];
    _amount = TextEditingController(
      text: amt is num ? (amt == amt.roundToDouble() ? amt.toInt().toString() : amt.toString()) : '',
    );
    _note = TextEditingController(text: (e?['note'] ?? '').toString());
    _staffId = e?['staff_id']?.toString() ?? widget.presetStaffId;
    _date = DateTime.tryParse((e?['paid_on'] ?? '').toString()) ??
        widget.presetDate ??
        DateTime.now();
    final t = (e?['payment_type'] ?? 'Cash').toString();
    // Old entries saved as "Advance" keep showing as Cash.
    _type = _types.contains(t) ? t : (t == 'Advance' ? 'Cash' : 'Other');
    final pf = (e?['paid_from'] ?? '').toString();
    if (pf == 'staff_wallet') _type = 'Staff wallet';
    if (pf == 'admin_wallet') _type = 'Admin wallet';
    final pu = (e?['purpose'] ?? 'Salary').toString();
    _purpose = _purposes.contains(pu) ? pu : 'Other';
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _amountFocus.dispose();
    super.dispose();
  }

  Map<String, dynamic>? _staffRow(String? id) {
    for (final s in widget.staff) {
      if (s['id'].toString() == id) return s;
    }
    return null;
  }

  String _staffName(String id) => (_staffRow(id)?['name'] ?? '').toString();

  String _outletName(dynamic id) {
    for (final o in widget.outlets) {
      if (o['id'] == id) return o['name'].toString();
    }
    return '';
  }

  /// "Wrapstick 1 No. · 0206"
  String _sub(Map<String, dynamic> s) {
    final code = (s['empcode'] ?? '').toString();
    final outlet = _outletName(s['outlet_id']);
    return [if (outlet.isNotEmpty) outlet, if (code.isNotEmpty) code].join(' · ');
  }

  /// Staff matching what was typed: every typed word must appear in the name, outlet or code.
  /// Nothing is shown while the box is empty.
  List<Map<String, dynamic>> _matches() {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return [];
    final words = q.split(RegExp(r'\s+'));
    final list = widget.staff.where((s) {
      if (s['active'] != true) return false;
      final hay = '${s['name']} ${_outletName(s['outlet_id'])} ${s['empcode'] ?? ''}'.toLowerCase();
      return words.every(hay.contains);
    }).toList();
    // names starting with the typed text first
    int rank(Map<String, dynamic> s) => s['name'].toString().toLowerCase().startsWith(words.first) ? 0 : 1;
    list.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a['name'].toString().compareTo(b['name'].toString());
    });
    return list.take(6).toList();
  }

  void _pick(String id) {
    setState(() {
      _staffId = id;
      _search.clear();
      _error = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _amountFocus.requestFocus());
  }

  void _changeStaff() {
    setState(() => _staffId = null);
    WidgetsBinding.instance.addPostFrameCallback((_) => _searchFocus.requestFocus());
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _save({bool again = false}) async {
    final amount = double.tryParse(_amount.text.trim().replaceAll(',', ''));
    if (_staffId == null) {
      setState(() => _error = 'Please choose the staff name.');
      return;
    }
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Please enter a valid amount.');
      return;
    }
    if (_purpose == 'Other' && _note.text.trim().isEmpty) {
      setState(() => _error = 'Purpose is "Other", so please write the reason in Remarks.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });

    final note = _note.text.trim();
    final data = <String, dynamic>{
      'staff_id': _staffId,
      'amount': amount,
      'paid_on': _dbDate.format(_date),
      'payment_type': _walletFrom.containsKey(_type) ? 'UPI' : _type,
      'paid_from': _walletFrom[_type],
      'purpose': _purpose,
      'note': note.isEmpty ? null : note,
    };

    try {
      if (_isEdit) {
        await supabase.from('payments').update(data).eq('id', widget.existing!['id']);
      } else {
        await supabase.from('payments').insert(data);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Could not save. Check your internet and try again.';
          _saving = false;
        });
      }
      return;
    }
    _lastPaidStaffId = _staffId;

    // Running total for this person in the payment's month
    String message = 'Payment saved';
    try {
      final start = DateTime(_date.year, _date.month);
      final end = DateTime(_date.year, _date.month + 1);
      final rows = await supabase
          .from('payments')
          .select('amount')
          .eq('staff_id', _staffId!)
          .gte('paid_on', _dbDate.format(start))
          .lt('paid_on', _dbDate.format(end));
      final total = rows.fold<double>(0, (s, r) => s + _num(r['amount']));
      message =
          '${_staffName(_staffId!)}: $cur${_money.format(total)} taken in ${_monthFmt.format(_date)}';
    } catch (_) {}
    if (!mounted) return;
    if (again) {
      // keep the person, date, purpose and "paid by"; clear amount and remarks
      setState(() {
        _saving = false;
        _done = 'Saved $cur${_money.format(amount)} · $message';
        _lastMessage = message;
        _amount.clear();
        _note.clear();
      });
      _amountFocus.requestFocus();
      return;
    }
    Navigator.pop(context, message);
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete this payment?'),
        content: const Text('This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _saving = true);
    try {
      await supabase.from('payments').delete().eq('id', widget.existing!['id']);
      if (mounted) Navigator.pop(context, 'Payment deleted');
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Could not delete. Try again.';
          _saving = false;
        });
      }
    }
  }

  Widget _label(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(t, style: TextStyle(fontWeight: FontWeight.w600, color: Colors.grey.shade800)),
      );

  Widget _staffBox() {
    final scheme = Theme.of(context).colorScheme;
    final s = _staffRow(_staffId);
    if (s != null) {
      // chosen person, with a button to change
      return Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        decoration: BoxDecoration(
          color: scheme.primaryContainer.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.5)),
        ),
        child: Row(children: [
          CircleAvatar(
            radius: 18,
            child: Text(s['name'].toString().isEmpty ? '?' : s['name'].toString()[0].toUpperCase()),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s['name'].toString(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              if (_sub(s).isNotEmpty)
                Text(_sub(s), style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
            ]),
          ),
            TextButton.icon(
              onPressed: _saving ? null : _changeStaff,
              icon: const Icon(Icons.swap_horiz, size: 18),
              label: const Text('Change'),
            ),
        ]),
      );
    }
    final found = _matches();
    final typed = _search.text.trim().isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
        controller: _search,
        focusNode: _searchFocus,
        autofocus: true,
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) {
          if (found.isNotEmpty) _pick(found.first['id'].toString());
        },
        decoration: const InputDecoration(
          labelText: 'Staff name',
          hintText: 'Type a name, outlet or code',
          prefixIcon: Icon(Icons.search),
          border: OutlineInputBorder(),
        ),
      ),
      if (typed)
        Container(
          margin: const EdgeInsets.only(top: 4),
          decoration: BoxDecoration(
            border: Border.all(color: Colors.grey.shade300),
            borderRadius: BorderRadius.circular(8),
          ),
          child: found.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('No working staff with that name'),
                )
              : Column(children: [
                  for (var i = 0; i < found.length; i++)
                    ListTile(
                      dense: true,
                      selected: i == 0,
                      leading: const Icon(Icons.person_outline),
                      title: Text(found[i]['name'].toString()),
                      subtitle: _sub(found[i]).isEmpty ? null : Text(_sub(found[i])),
                      trailing: i == 0 ? const Text('Enter ↵', style: TextStyle(fontSize: 11)) : null,
                      onTap: () => _pick(found[i]['id'].toString()),
                    ),
                ]),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760;

    final left = <Widget>[
      _label('Who'),
      _staffBox(),
      const SizedBox(height: 16),
      _label('How much'),
      TextField(
        controller: _amount,
        focusNode: _amountFocus,
        autofocus: !_isEdit && _staffId != null,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
        onSubmitted: (_) => _saving ? null : _save(),
        decoration: InputDecoration(
          labelText: 'Amount',
          prefixText: '$cur ',
          border: const OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 16),
      _label('Date'),
      OutlinedButton.icon(
        onPressed: _pickDate,
        style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
        icon: const Icon(Icons.calendar_today, size: 18),
        label: Text(DateFormat('dd MMM yyyy').format(_date), style: const TextStyle(fontSize: 15)),
      ),
    ];
    final right = <Widget>[
      _label('Purpose (why)'),
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (final pu in _purposes)
            ChoiceChip(
              label: Text(pu),
              selected: _purpose == pu,
              onSelected: (_) => setState(() => _purpose = pu),
            ),
        ],
      ),
      const SizedBox(height: 16),
      _label('Paid by'),
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (final t in _types)
            ChoiceChip(
              label: Text(t),
              selected: _type == t,
              onSelected: (_) => setState(() => _type = t),
            ),
        ],
      ),
      if (_type == 'Staff wallet')
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('Also entered in DayClose, in this staff\'s outlet (Camp / Kondhwa wallet), on this date.',
              style: TextStyle(fontSize: 12, color: Colors.teal)),
        ),
      if (_type == 'Admin wallet')
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('🔒 Also entered in DayClose as a private payment — only you can see it, staff cannot.',
              style: TextStyle(fontSize: 12, color: Colors.teal)),
        ),
      const SizedBox(height: 16),
      TextField(
        controller: _note,
        maxLines: wide ? 3 : 2,
        decoration: const InputDecoration(
          labelText: 'Remarks',
          hintText: 'e.g. Rs 8,000 also given for another staff',
          border: OutlineInputBorder(),
        ),
      ),
    ];

    final messages = <Widget>[
      if (_done != null)
        Container(
          margin: const EdgeInsets.only(top: 12),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.green.shade50,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(children: [
            Icon(Icons.check_circle, color: Colors.green.shade700, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(_done!)),
          ]),
        ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
    ];

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      title: Text(_isEdit ? 'Edit payment' : 'Add payment'),
      content: SizedBox(
        width: wide ? 760 : 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (wide)
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: left)),
                  const SizedBox(width: 28),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: right)),
                ])
              else ...[
                ...left,
                const SizedBox(height: 16),
                ...right,
              ],
              ...messages,
            ],
          ),
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(24, 4, 24, 20),
      actions: [
        if (_isEdit)
          TextButton(
            onPressed: _saving ? null : _delete,
            child: Text('Delete', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, _lastMessage),
          child: Text(_lastMessage == null ? 'Cancel' : 'Close'),
        ),
        if (!_isEdit)
          OutlinedButton(
            onPressed: _saving ? null : () => _save(again: true),
            child: const Text('Save & add another'),
          ),
        FilledButton(
          onPressed: _saving ? null : _save,
          style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16)),
          child: _saving
              ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Save'),
        ),
      ],
    );
  }
}


// ---------------------------------------------------------
/// One staff member: profile, current salary, balance, and every payment
/// (newest first, month by month). Tap a payment to change it.
class StaffPaymentsPage extends StatefulWidget {
  final String? staffId;
  const StaffPaymentsPage({super.key, this.staffId});

  @override
  State<StaffPaymentsPage> createState() => _StaffPaymentsPageState();
}

class _StaffPaymentsPageState extends State<StaffPaymentsPage> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  List<Map<String, dynamic>> _staff = [];
  List<Map<String, dynamic>> _outlets = [];
  String? _id;
  List<Map<String, dynamic>> _payments = [];
  Map<String, dynamic>? _lastSlip;
  bool _loadingList = true;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _id = widget.staffId;
    _loadStaff();
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _loadStaff() async {
    try {
      final res = await _retry(() => Future.wait<dynamic>([
            supabase.from('staff').select().order('name'),
            supabase.from('outlets').select().order('sort_order'),
          ]));
      _staff = List<Map<String, dynamic>>.from(res[0]);
      _outlets = List<Map<String, dynamic>>.from(res[1]);
    } catch (e) {
      _error = 'Could not load staff. Tap refresh to try again.';
    }
    if (mounted) setState(() => _loadingList = false);
    if (_id != null) _loadPayments();
  }

  Future<void> _loadPayments() async {
    final id = _id;
    if (id == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await _retry(() => Future.wait<dynamic>([
            supabase
                .from('payments')
                .select()
                .eq('staff_id', id)
                .order('paid_on', ascending: false)
                .order('created_at', ascending: false),
            supabase
                .from('salary_slips')
                .select('month, closing_balance')
                .eq('staff_id', id)
                .order('month', ascending: false)
                .limit(1),
          ]));
      if (id != _id) return; // another person was chosen meanwhile
      _payments = List<Map<String, dynamic>>.from(res[0]);
      final slips = res[1] as List;
      _lastSlip = slips.isEmpty ? null : Map<String, dynamic>.from(slips.first);
    } catch (e) {
      _error = 'Could not load payments. Tap refresh to try again.';
    }
    if (mounted) setState(() => _loading = false);
  }

  Map<String, dynamic>? get _person {
    for (final s in _staff) {
      if (s['id'].toString() == _id) return s;
    }
    return null;
  }

  String _outletName(dynamic id) {
    for (final o in _outlets) {
      if (o['id'] == id) return o['name'].toString();
    }
    return '';
  }

  String _status(Map<String, dynamic> s) {
    if (s['active'] == true) return 'Working';
    switch (s['away_reason']) {
      case 'Vacation':
        return 'On leave / gone home';
      case 'Transferred':
        return 'Transferred';
      default:
        return 'Left the job';
    }
  }

  List<Map<String, dynamic>> _matches() {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return [];
    final words = q.split(RegExp(r'\s+'));
    final list = _staff.where((s) {
      final hay = '${s['name']} ${_outletName(s['outlet_id'])} ${s['empcode'] ?? ''}'.toLowerCase();
      return words.every(hay.contains);
    }).toList();
    int rank(Map<String, dynamic> s) =>
        (s['active'] == true ? 0 : 2) + (s['name'].toString().toLowerCase().startsWith(words.first) ? 0 : 1);
    list.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a['name'].toString().compareTo(b['name'].toString());
    });
    return list.take(8).toList();
  }

  void _choose(String id) {
    setState(() {
      _id = id;
      _search.clear();
      _payments = [];
      _lastSlip = null;
    });
    _loadPayments();
  }

  /// Balance now: last saved salary's closing balance (or opening balance), minus money paid since.
  /// Plus = we owe them, minus = advance.
  double? _balance(Map<String, dynamic> s) {
    final DateTime? from;
    final double base;
    if (_lastSlip != null) {
      final m = DateTime.tryParse('${_lastSlip!['month']}');
      if (m == null) return null;
      from = DateTime(m.year, m.month + 1);
      base = _num(_lastSlip!['closing_balance']);
    } else {
      from = DateTime.tryParse('${s['opening_month'] ?? ''}');
      base = _num(s['opening_balance']);
    }
    final start = from;
    final paid = _payments.where((p) {
      final d = DateTime.tryParse('${p['paid_on']}');
      return d != null && (start == null || !d.isBefore(start));
    }).fold<double>(0, (t, p) => t + _num(p['amount']));
    return base - paid;
  }

  /// Move this person to another outlet (staff are often transferred).
  Future<void> _changeOutlet() async {
    final s = _person;
    if (s == null) return;
    final current = s['outlet_id']?.toString();
    final chosen = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text('Move ${s['name']} to'),
        children: [
          for (final o in _outlets)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, o['id'].toString()),
              child: Row(children: [
                Icon(
                  o['id'].toString() == current ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: o['id'].toString() == current ? Theme.of(c).colorScheme.primary : null,
                ),
                const SizedBox(width: 12),
                Expanded(child: Text(o['name'].toString(), style: const TextStyle(fontSize: 16))),
                if (o['id'].toString() == current)
                  Text('now', style: TextStyle(color: Colors.grey.shade600)),
              ]),
            ),
        ],
      ),
    );
    if (chosen == null || chosen == current || !mounted) return;
    // someone marked "Transferred" starts working again at the new outlet
    final wasTransferred = s['active'] != true && s['away_reason'] == 'Transferred';
    final data = <String, dynamic>{
      'outlet_id': chosen,
      if (wasTransferred) 'active': true,
      if (wasTransferred) 'away_reason': null,
    };
    try {
      await _retry(() => supabase.from('staff').update(data).eq('id', s['id']));
      setState(() => s.addAll(data));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${s['name']} moved to ${_outletName(chosen)}'
              '${wasTransferred ? ' and marked as working' : ''}'),
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not change the outlet. Check your internet and try again.')),
        );
      }
    }
  }

  Future<void> _edit(Map<String, dynamic>? p) async {
    final s = _person;
    if (s == null) return;
    final message = await showDialog<String>(
      context: context,
      builder: (_) => _PaymentForm(
        existing: p,
        staff: [s],
        outlets: _outlets,
        presetStaffId: s['id'].toString(),
      ),
    );
    if (message != null) {
      _loadPayments();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _person;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Staff payments'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () => _staff.isEmpty ? _loadStaff() : _loadPayments(),
          ),
          if (s != null)
            Padding(
              padding: const EdgeInsets.only(left: 8, right: 16),
              child: FilledButton.icon(
                onPressed: () => _edit(null),
                icon: const Icon(Icons.add),
                label: const Text('Add payment'),
              ),
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _searchBox(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              if (_loadingList)
                const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
              else if (s == null && _search.text.trim().isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('Type a staff name above to see all their payments.',
                      textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade700)),
                )
              else if (s != null) ...[
                const SizedBox(height: 14),
                _profile(s),
                const SizedBox(height: 14),
                if (_loading)
                  const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
                else if (_payments.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('No payments yet.')),
                  )
                else
                  ..._months(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _searchBox() {
    final found = _matches();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
        controller: _search,
        focusNode: _searchFocus,
        autofocus: widget.staffId == null,
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) {
          if (found.isNotEmpty) _choose(found.first['id'].toString());
        },
        decoration: InputDecoration(
          labelText: _person == null ? 'Staff name' : 'Another staff member',
          hintText: 'Type a name, outlet or code',
          prefixIcon: const Icon(Icons.search),
          border: const OutlineInputBorder(),
          suffixIcon: _search.text.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => _search.clear()),
                ),
        ),
      ),
      if (_search.text.trim().isNotEmpty)
        Card(
          margin: const EdgeInsets.only(top: 4),
          child: found.isEmpty
              ? const Padding(padding: EdgeInsets.all(12), child: Text('No staff with that name'))
              : Column(children: [
                  for (var i = 0; i < found.length; i++)
                    ListTile(
                      dense: true,
                      selected: i == 0,
                      leading: const Icon(Icons.person_outline),
                      title: Text(found[i]['name'].toString()),
                      subtitle: Text([
                        _outletName(found[i]['outlet_id']),
                        if (found[i]['active'] != true) _status(found[i]),
                      ].where((t) => t.isNotEmpty).join(' · ')),
                      onTap: () => _choose(found[i]['id'].toString()),
                    ),
                ]),
        ),
    ]);
  }

  Widget _profile(Map<String, dynamic> s) {
    final scheme = Theme.of(context).colorScheme;
    final bal = _loading ? null : _balance(s);
    final total = _payments.fold<double>(0, (t, p) => t + _num(p['amount']));
    final joined = DateTime.tryParse('${s['joining_date'] ?? ''}');
    final note = (s['note'] ?? '').toString().trim();
    Widget fact(String label, String value, {Color? color}) => Padding(
          padding: const EdgeInsets.only(right: 24, top: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
            Text(value, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: color)),
          ]),
        );
    return Card(
      elevation: 0,
      color: scheme.primaryContainer.withValues(alpha: 0.35),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            CircleAvatar(
              radius: 24,
              child: Text(s['name'].toString().isEmpty ? '?' : s['name'].toString()[0].toUpperCase(),
                  style: const TextStyle(fontSize: 20)),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(s['name'].toString(), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                Text(
                  [
                    _outletName(s['outlet_id']),
                    if ((s['empcode'] ?? '').toString().isNotEmpty) 'Code ${s['empcode']}',
                    _status(s),
                  ].where((t) => t.isNotEmpty).join(' · '),
                  style: TextStyle(color: Colors.grey.shade800),
                ),
              ]),
            ),
            OutlinedButton.icon(
              onPressed: _changeOutlet,
              icon: const Icon(Icons.storefront_outlined, size: 18),
              label: const Text('Change outlet'),
            ),
          ]),
          Wrap(children: [
            fact('Salary now (per month)', '$cur${_money.format(_num(s['monthly_salary']))}'),
            if (bal != null)
              fact(bal >= 0 ? 'We owe (due)' : 'Advance taken', '$cur${_money.format(bal.abs())}',
                  color: bal >= 0 ? Colors.green.shade800 : Colors.red.shade700),
            fact('All payments', '$cur${_money.format(total)} · ${_payments.length}'),
            if (joined != null) fact('Joined', DateFormat('dd MMM yyyy').format(joined)),
          ]),
          if (note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text('Note: $note', style: const TextStyle(fontStyle: FontStyle.italic)),
            ),
        ]),
      ),
    );
  }

  /// Month headers with totals, newest month first.
  List<Widget> _months() {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final p in _payments) {
      final d = DateTime.tryParse('${p['paid_on']}') ?? DateTime(2000);
      groups.putIfAbsent(DateFormat('yyyy-MM').format(d), () => []).add(p);
    }
    final out = <Widget>[];
    for (final key in groups.keys) {
      final list = groups[key]!;
      final m = DateTime.parse('$key-01');
      final sum = list.fold<double>(0, (t, p) => t + _num(p['amount']));
      out.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
        child: Row(children: [
          Expanded(
            child: Text(_monthFmt.format(m), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ),
          Text('$cur${_money.format(sum)}  ·  ${list.length} ${list.length == 1 ? 'payment' : 'payments'}',
              style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
      ));
      out.add(Card(
        margin: EdgeInsets.zero,
        child: Column(children: [
          for (var i = 0; i < list.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            _row(list[i]),
          ],
        ]),
      ));
    }
    return out;
  }

  Widget _row(Map<String, dynamic> p) {
    final d = DateTime.tryParse('${p['paid_on']}');
    final note = (p['note'] ?? '').toString().trim();
    return ListTile(
      onTap: () => _edit(p),
      leading: SizedBox(
        width: 44,
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(d == null ? '' : DateFormat('dd').format(d),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          Text(d == null ? '' : DateFormat('EEE').format(d), style: const TextStyle(fontSize: 11)),
        ]),
      ),
      title: Text('${p['purpose'] ?? 'Salary'} · ${_typeLabel(p)}'),
      subtitle: note.isEmpty ? null : Text(note),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        Text('$cur${_money.format(_num(p['amount']))}',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(width: 8),
        Icon(Icons.edit_outlined, size: 18, color: Colors.grey.shade600),
      ]),
    );
  }
}
