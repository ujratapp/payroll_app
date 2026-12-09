import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'leave.dart';
import 'photo_store.dart';
import 'reports.dart';
import 'staff_import_page.dart';

final _money = NumberFormat('#,##0');

/// Positive balance = Due (you owe the staff). Negative = Advance (staff owe you).
String balanceText(num b) {
  if (b == 0) return 'Settled';
  return b > 0 ? 'Due $cur${_money.format(b)}' : 'Advance $cur${_money.format(-b)}';
}

class StaffPage extends StatefulWidget {
  /// Open the "Add staff" form straight away (from the home questions)
  final bool openAdd;
  final bool openPdf; // open the printable list once loaded
  const StaffPage({super.key, this.openAdd = false, this.openPdf = false});

  @override
  State<StaffPage> createState() => _StaffPageState();
}

class _StaffPageState extends State<StaffPage> {
  List<Map<String, dynamic>> _staff = [];
  List<Map<String, dynamic>> _outlets = [];
  bool _loading = true;
  String? _error;
  String _query = '';
  bool _showLeft = false;
  String? _outletFilter; // null = all outlets

  @override
  void initState() {
    super.initState();
    _load().then((_) {
      if (widget.openAdd && mounted && _error == null) _openForm();
      if (widget.openPdf && mounted && _error == null) _print();
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = _staff.isEmpty; // refresh quietly when the list is already showing
      _error = null;
    });
    try {
      // both at the same time (faster)
      final res = await Future.wait<dynamic>([
        supabase.from('outlets').select().order('sort_order'),
        supabase.from('staff').select().order('name'),
      ]);
      final outlets = res[0];
      final rows = res[1];
      _outlets = List<Map<String, dynamic>>.from(outlets);
      _staff = List<Map<String, dynamic>>.from(rows);
    } catch (e) {
      _error = e.toString();
    }
    if (mounted) setState(() => _loading = false);
  }

  String _outletName(dynamic id) {
    for (final o in _outlets) {
      if (o['id'] == id) return o['name'].toString();
    }
    return 'No outlet';
  }

  List<Map<String, dynamic>> get _visible {
    final q = _query.trim().toLowerCase();
    return _staff.where((s) {
      if (!_showLeft && s['active'] != true) return false;
      if (_outletFilter != null && s['outlet_id'] != _outletFilter) return false;
      if (q.isEmpty) return true;
      final name = (s['name'] ?? '').toString().toLowerCase();
      final code = (s['empcode'] ?? '').toString().toLowerCase();
      return name.contains(q) || code.contains(q);
    }).toList();
  }

  /// Staff grouped by outlet, in the outlets' own order, "No outlet" last.
  List<MapEntry<String, List<Map<String, dynamic>>>> _grouped(
      List<Map<String, dynamic>> items) {
    final order = [..._outlets.map((o) => o['id']), null];
    final groups = <MapEntry<String, List<Map<String, dynamic>>>>[];
    for (final id in order) {
      final list = items.where((s) => s['outlet_id'] == id).toList()
        ..sort((a, b) {
          final aa = a['active'] == true ? 0 : 1;
          final bb = b['active'] == true ? 0 : 1;
          if (aa != bb) return aa.compareTo(bb);
          return a['name'].toString().toLowerCase().compareTo(
                b['name'].toString().toLowerCase(),
              );
        });
      if (list.isNotEmpty) groups.add(MapEntry(_outletName(id), list));
    }
    return groups;
  }

  void _print() {
    String? outletName;
    for (final o in _outlets) {
      if (o['id'] == _outletFilter) outletName = o['name'].toString();
    }
    final list = _visible;
    openReport(
      context,
      title: 'Staff list',
      fileName: 'Staff_list.pdf',
      build: () => staffListPdf(
        staff: list,
        outlets: _outlets,
        includeLeft: _showLeft,
        outletName: outletName,
      ),
    );
  }

  Future<void> _openForm([Map<String, dynamic>? existing]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _StaffForm(existing: existing, outlets: _outlets),
    );
    if (saved == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final items = _visible;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Staff'),
        actions: [
          IconButton(
            tooltip: 'Add many staff from Excel',
            icon: const Icon(Icons.upload_file),
            onPressed: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => const StaffImportPage()));
              _load();
            },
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
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _loading ? null : () => _openForm(),
        icon: const Icon(Icons.person_add),
        label: const Text('Add staff'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: TextField(
                  onChanged: (v) => setState(() => _query = v),
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Search by name or Empcode',
                    border: OutlineInputBorder(),
                    isDense: true,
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
              SwitchListTile(
                dense: true,
                title: const Text('Show staff not working (vacation, transferred, left)'),
                value: _showLeft,
                onChanged: (v) => setState(() => _showLeft = v),
              ),
              Expanded(child: _body(items)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(List<Map<String, dynamic>> items) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('Could not load staff: $_error'),
        ),
      );
    }
    if (items.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('No staff found.', textAlign: TextAlign.center),
        ),
      );
    }
    final groups = _grouped(items);
    return ListView(
      padding: const EdgeInsets.only(bottom: 96),
      children: [
        for (final g in groups) ...[
          Container(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              '${g.key}  (${g.value.where((s) => s['active'] == true).length} working)',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          for (final s in g.value) _tile(s),
        ],
      ],
    );
  }

  Widget _tile(Map<String, dynamic> s) {
    final active = s['active'] == true;
    final name = (s['name'] ?? '').toString();
    final code = (s['empcode'] ?? '').toString();
    final salary = (s['monthly_salary'] as num?) ?? 0;
    final opening = (s['opening_balance'] as num?) ?? 0;
    final parts = <String>[
      if ((s['designation'] ?? '').toString().isNotEmpty) '${s['designation']}',
      s['category'] == 'Local' ? 'Local' : 'Outer',
      code.isNotEmpty ? 'Emp $code' : 'Manual days',
      salary > 0 ? '$cur${_money.format(salary)}${payUnit(s)}' : 'Salary missing',
      if (opening != 0) 'Opening: ${balanceText(opening)}',
      if (!active) staffStatus(s),
    ];
    return ListTile(
      leading: StaffAvatar(
        photoPath: s['photo_path'] as String?,
        name: name,
        warn: salary <= 0,
      ),
      title: Text(
        name,
        style: active ? null : const TextStyle(color: Colors.grey),
      ),
      subtitle: Text(parts.join('  ·  ')),
      trailing: const Icon(Icons.edit_outlined, size: 20),
      onTap: () => _openForm(s),
    );
  }
}

// ---------------------------------------------------------
// Add / edit form
// ---------------------------------------------------------
class _StaffForm extends StatefulWidget {
  final Map<String, dynamic>? existing;
  final List<Map<String, dynamic>> outlets;
  const _StaffForm({this.existing, required this.outlets});

  @override
  State<_StaffForm> createState() => _StaffFormState();
}

/// Job roles a staff member can have.
const staffRoles = ['Cashier', 'Store keeper', 'Driver', 'Helper', 'Packer', 'Chef', 'Master chef'];

class _StaffFormState extends State<_StaffForm> {
  Uint8List? _photo; // shown in the form
  bool _photoChanged = false;
  late final TextEditingController _name;
  late final TextEditingController _empcode;
  late final TextEditingController _salary;
  late final TextEditingController _opening;
  late final TextEditingController _note;
  late bool _openingIsAdvance;
  late String _status; // 'Working', 'Vacation', 'Transferred', 'Left'
  late String _statusBefore;
  late bool _isLocal;
  late String _payType; // 'monthly' or 'daily'
  TimeOfDay? _shiftStart; // empty = outlet hours
  TimeOfDay? _shiftEnd;
  DateTime? _joining;
  String? _outletId;
  String? _phone; // staff app login (mobile number), null = not set
  Future<dynamic>? _consentQ; // declaration accepted? (loaded once)
  String? _role; // job role
  late bool _showSlips; // staff can see their pay slips in the staff app
  late bool _dpLocked; // staff already took their own profile photo
  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.existing != null;

  static TimeOfDay? _tod(dynamic v) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch('${v ?? ''}');
    return m == null ? null : TimeOfDay(hour: int.parse(m.group(1)!), minute: int.parse(m.group(2)!));
  }

  static String? _hhmm(TimeOfDay? t) =>
      t == null ? null : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  String _num(num? n) {
    if (n == null) return '';
    return n == n.roundToDouble() ? n.toInt().toString() : n.toString();
  }

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _name = TextEditingController(text: (e?['name'] ?? '').toString());
    _empcode = TextEditingController(text: (e?['empcode'] ?? '').toString());
    final sal = e?['monthly_salary'] as num?;
    _salary = TextEditingController(text: sal == null || sal == 0 ? '' : _num(sal));
    final ob = (e?['opening_balance'] as num?) ?? 0;
    _opening = TextEditingController(text: ob == 0 ? '' : _num(ob.abs()));
    _note = TextEditingController(text: (e?['note'] ?? '').toString());
    _openingIsAdvance = ob < 0;
    _status = e == null || e['active'] == true
        ? 'Working'
        : (['Vacation', 'Transferred'].contains(e['away_reason']) ? e['away_reason'] as String : 'Left');
    _statusBefore = _status;
    _outletId = e?['outlet_id'] as String?;
    _isLocal = e?['category'] == 'Local';
    _payType = e?['pay_type'] == 'daily' ? 'daily' : 'monthly';
    _shiftStart = _tod(e?['shift_start']);
    _shiftEnd = _tod(e?['shift_end']);
    _role = staffRoles.contains(e?['designation']) ? e!['designation'] as String : null;
    _showSlips = e == null ? true : e['show_slips'] != false;
    _dpLocked = e?['dp_locked'] == true;
    _joining = DateTime.tryParse('${e?['joining_date'] ?? ''}');
    final ph = (e?['phone'] ?? '').toString();
    _phone = ph.isEmpty || e?['pin_hash'] == null ? null : ph;
    loadStaffPhoto(e?['photo_path'] as String?).then((b) {
      if (mounted && !_photoChanged) setState(() => _photo = b);
    });
  }

  bool get _hasCamera => Platform.isAndroid || Platform.isIOS;

  // Staff app: mobile number + 4-digit PIN so the person can see their own salary.
  Future<void> _setPin() async {
    final phoneCtrl = TextEditingController(text: _phone ?? '');
    final pinCtrl = TextEditingController();
    String? err;
    var busy = false;
    final staffId = widget.existing!['id'];
    final result = await showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, setD) {
        Future<void> run(Future<void> Function() f, String done) async {
          setD(() {
            busy = true;
            err = null;
          });
          try {
            await f();
            if (c.mounted) Navigator.pop(c, done);
          } on PostgrestException catch (e) {
            setD(() {
              busy = false;
              err = e.code == '23505'
                  ? 'This mobile number is already used by another staff member.'
                  : e.code == 'PGRST202' || e.message.contains('set_staff_pin')
                      ? 'The database needs updating first (run schema_v9.sql).'
                      : e.message;
            });
          } catch (e) {
            setD(() {
              busy = false;
              err = 'Could not save. Check your internet.';
            });
          }
        }

        return AlertDialog(
          title: const Text('Staff app login'),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('${widget.existing!['name']} can open UJRAT, tap "I am staff", '
                      'and see their own payments, advance and salary slips.'),
                  const SizedBox(height: 14),
                  TextField(
                    controller: phoneCtrl,
                    keyboardType: TextInputType.phone,
                    maxLength: 10,
                    decoration: const InputDecoration(
                      labelText: 'Their mobile number (10 digits)',
                      border: OutlineInputBorder(),
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: pinCtrl,
                    keyboardType: TextInputType.number,
                    maxLength: 4,
                    decoration: InputDecoration(
                      labelText: _phone == null ? '4-digit PIN' : 'New 4-digit PIN',
                      helperText: 'Tell this PIN only to the staff member.',
                      border: const OutlineInputBorder(),
                      counterText: '',
                    ),
                  ),
                  if (err != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(err!, style: const TextStyle(color: Colors.red)),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            if (_phone != null)
              TextButton(
                onPressed: busy
                    ? null
                    : () => run(
                        () async {
                          await supabase.rpc('remove_staff_pin', params: {'p_staff': staffId});
                        },
                        'removed'),
                child: const Text('Remove login', style: TextStyle(color: Colors.red)),
              ),
            TextButton(
                onPressed: busy ? null : () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(
              onPressed: busy
                  ? null
                  : () {
                      final ph = phoneCtrl.text.replaceAll(RegExp(r'\D'), '');
                      final pin = pinCtrl.text.trim();
                      if (ph.length < 10) {
                        setD(() => err = 'Type the 10-digit mobile number.');
                        return;
                      }
                      if (!RegExp(r'^\d{4}$').hasMatch(pin)) {
                        setD(() => err = 'The PIN must be exactly 4 digits.');
                        return;
                      }
                      run(
                          () async {
                            await supabase.rpc('set_staff_pin',
                                params: {'p_staff': staffId, 'p_phone': ph, 'p_pin': pin});
                          },
                          ph.substring(ph.length - 10));
                    },
              child: const Text('Save PIN'),
            ),
          ],
        );
      }),
    );
    if (result == null || !mounted) return;
    setState(() => _phone = result == 'removed' ? null : result);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(result == 'removed'
          ? 'Staff app login removed.'
          : 'PIN saved. Staff logs in with $result and the PIN.'),
    ));
  }

  Future<void> _pickPhoto(ImageSource source) async {
    try {
      final x = await ImagePicker().pickImage(
        source: source,
        maxWidth: 600, // small file, still clear on the slip
        imageQuality: 70,
        preferredCameraDevice: CameraDevice.rear,
      );
      if (x == null) return;
      final bytes = await x.readAsBytes();
      setState(() {
        _photo = bytes;
        _photoChanged = true;
      });
    } catch (e) {
      setState(() => _error = 'Could not get the photo: $e');
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _empcode.dispose();
    _salary.dispose();
    _opening.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final code = _empcode.text.trim();
    final salaryText = _salary.text.trim().replaceAll(',', '');
    final salary = salaryText.isEmpty ? 0.0 : double.tryParse(salaryText);
    final openText = _opening.text.trim().replaceAll(',', '');
    final opening = openText.isEmpty ? 0.0 : double.tryParse(openText);

    if (name.isEmpty) {
      setState(() => _error = 'Please enter the staff name.');
      return;
    }
    if (_outletId == null) {
      setState(() => _error = 'Please choose the outlet.');
      return;
    }
    if (_role == null) {
      setState(() => _error = 'Please choose the job role.');
      return;
    }
    if (salary == null || salary < 0) {
      setState(() => _error = _payType == 'daily' ? 'Please enter a valid daily wage.' : 'Please enter a valid monthly salary.');
      return;
    }
    if (opening == null || opening < 0) {
      setState(() => _error = 'Please enter a valid opening balance.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    final data = <String, dynamic>{
      'name': name,
      'empcode': code.isEmpty ? null : code,
      'outlet_id': _outletId,
      'category': _isLocal ? 'Local' : 'Outer',
      'designation': _role,
      'show_slips': _showSlips,
      'dp_locked': _dpLocked,
      'joining_date': _joining == null ? null : DateFormat('yyyy-MM-dd').format(_joining!),
      'monthly_salary': salary,
      'pay_type': _payType,
      'shift_start': _hhmm(_shiftStart),
      'shift_end': _hhmm(_shiftEnd),
      'opening_balance': _openingIsAdvance ? -opening : opening,
      'active': _status == 'Working',
      'away_reason': _status == 'Working' ? null : _status,
      // note (database v31); only sent when there is one, so older databases keep working
      if (_note.text.trim().isNotEmpty || (widget.existing?['note'] ?? '').toString().isNotEmpty)
        'note': _note.text.trim().isEmpty ? null : _note.text.trim(),
    };
    if (_status != _statusBefore && _status != 'Working') {
      data['away_since'] = DateFormat('yyyy-MM-dd').format(DateTime.now());
    }
    if (!_isEdit) {
      // New staff start from the current month.
      final now = DateTime.now();
      data['opening_month'] =
          DateFormat('yyyy-MM-dd').format(DateTime(now.year, now.month, 1));
    }

    try {
      if (_isEdit) {
        await supabase.from('staff').update(data).eq('id', widget.existing!['id']);
      } else {
        final row = await supabase.from('staff').insert(data).select('id').single();
        data['id'] = row['id'];
      }
      final id = (_isEdit ? widget.existing!['id'] : data['id']).toString();
      if (_photoChanged && _photo != null) {
        try {
          final path = await uploadStaffPhoto(id, _photo!);
          await supabase.from('staff').update({'photo_path': path}).eq('id', id);
        } catch (e) {
          if (mounted) {
            setState(() {
              _error = 'Staff saved, but the photo did not upload: $e';
              _saving = false;
            });
          }
          return;
        }
      }
      if (mounted) Navigator.pop(context, true);
    } on PostgrestException catch (e) {
      final msg = e.code == '23505'
          ? 'That Empcode is already used by another staff member.'
          : e.message;
      if (mounted) {
        setState(() {
          _error = msg;
          _saving = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Could not save. Check your internet and try again.';
          _saving = false;
        });
      }
    }
  }

  /// Remove a staff member completely (e.g. added by mistake).
  /// If they already have payments or salary slips, those are removed too, after typing DELETE.
  Future<void> _deleteStaff() async {
    final id = widget.existing!['id'];
    final name = (widget.existing!['name'] ?? '').toString();
    int pays = 0, slips = 0;
    try {
      final r = await Future.wait<dynamic>([
        supabase.from('payments').select('id').eq('staff_id', id),
        supabase.from('salary_slips').select('id').eq('staff_id', id),
      ]);
      pays = (r[0] as List).length;
      slips = (r[1] as List).length;
    } catch (_) {}
    if (!mounted) return;
    final hasData = pays + slips > 0;
    final typed = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text('Delete $name?'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(hasData
                    ? '$name has $pays payment(s) and $slips salary slip(s). Deleting removes ALL of them, '
                        'and their attendance and leave records. This cannot be undone.\n\n'
                        'If they only stopped working, set Status to "Left the job" instead. That keeps their history.'
                    : 'Use this for staff added by mistake. This cannot be undone.'),
                if (hasData) ...[
                  const SizedBox(height: 14),
                  TextField(
                    controller: typed,
                    autofocus: true,
                    onChanged: (_) => set(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Type DELETE to confirm',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error),
              onPressed: !hasData || typed.text.trim().toUpperCase() == 'DELETE'
                  ? () => Navigator.pop(c, true)
                  : null,
              child: const Text('Delete'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (hasData) {
        await supabase.from('payments').delete().eq('staff_id', id);
        await supabase.from('salary_slips').delete().eq('staff_id', id);
      }
      final gone = await supabase.from('staff').delete().eq('id', id).select('id');
      if ((gone as List).isEmpty) throw 'not allowed';
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Could not delete $name. Check your internet and try again.';
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final phone = MediaQuery.of(context).size.width < 600;
    final form = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: CircleAvatar(
                  radius: 44,
                  backgroundImage: _photo == null ? null : MemoryImage(_photo!),
                  child: _photo == null ? const Icon(Icons.person, size: 44) : null,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  if (_hasCamera)
                    TextButton.icon(
                      onPressed: () => _pickPhoto(ImageSource.camera),
                      icon: const Icon(Icons.photo_camera),
                      label: const Text('Take photo'),
                    ),
                  TextButton.icon(
                    onPressed: () => _pickPhoto(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('Choose photo'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                autofocus: !_isEdit && MediaQuery.of(context).size.width >= 600,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _outletId,
                decoration: const InputDecoration(
                  labelText: 'Outlet',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final o in widget.outlets)
                    DropdownMenuItem(
                      value: o['id'] as String,
                      child: Text(o['name'].toString()),
                    ),
                ],
                onChanged: (v) => setState(() => _outletId = v),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _role,
                decoration: const InputDecoration(
                  labelText: 'Job role',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final r in staffRoles) DropdownMenuItem(value: r, child: Text(r)),
                ],
                onChanged: (v) => setState(() => _role = v),
              ),
              const SizedBox(height: 12),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: true, label: Text('Local (2 paid leaves)')),
                  ButtonSegment(value: false, label: Text('Outer')),
                ],
                selected: {_isLocal},
                onSelectionChanged: (v) => setState(() => _isLocal = v.first),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.event, size: 18),
                      label: Text(_joining == null
                          ? 'Joining date (not set)'
                          : 'Joined ${DateFormat('d MMM yyyy').format(_joining!)}'),
                      onPressed: () async {
                        final d = await showDatePicker(
                          context: context,
                          initialDate: _joining ?? DateTime.now(),
                          firstDate: DateTime(2015),
                          lastDate: DateTime.now().add(const Duration(days: 60)),
                        );
                        if (d != null) setState(() => _joining = d);
                      },
                    ),
                  ),
                  if (_joining != null)
                    IconButton(
                      tooltip: 'Clear',
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(() => _joining = null),
                    ),
                ],
              ),
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text(
                  'Local staff who join after the 1st get no paid leave in the joining month.',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _empcode,
                decoration: const InputDecoration(
                  labelText: 'Empcode (from attendance machine)',
                  helperText: 'Leave empty if days are typed by hand.',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'monthly', label: Text('Monthly salary')),
                  ButtonSegment(value: 'daily', label: Text('Daily wage')),
                ],
                selected: {_payType},
                onSelectionChanged: (v) => setState(() => _payType = v.first),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _salary,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: _payType == 'daily' ? 'Wage per day' : 'Monthly salary',
                  helperText: _payType == 'daily' ? 'Salary = wage per day × days worked (no paid leave)' : null,
                  prefixText: '$cur ',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Row(children: [
                const Icon(Icons.schedule, size: 20, color: Colors.grey),
                const SizedBox(width: 8),
                Expanded(
                  child: Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    for (final start in [true, false])
                      OutlinedButton(
                        onPressed: () async {
                          final t = await showTimePicker(
                            context: context,
                            initialTime: (start ? _shiftStart : _shiftEnd) ??
                                (start ? const TimeOfDay(hour: 9, minute: 0) : const TimeOfDay(hour: 18, minute: 0)),
                          );
                          if (t == null) return;
                          setState(() {
                            if (start) {
                              _shiftStart = t;
                            } else {
                              _shiftEnd = t;
                            }
                          });
                        },
                        child: Text(start
                            ? 'Shift start: ${_shiftStart == null ? 'outlet time' : _shiftStart!.format(context)}'
                            : 'Shift end: ${_shiftEnd == null ? 'outlet time' : _shiftEnd!.format(context)}'),
                      ),
                    if (_shiftStart != null || _shiftEnd != null)
                      TextButton(
                        onPressed: () => setState(() {
                          _shiftStart = null;
                          _shiftEnd = null;
                        }),
                        child: const Text('Use outlet hours'),
                      ),
                  ]),
                ),
              ]),
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('Shift times are used for punch reminders and "late" on the Today screen.',
                    style: TextStyle(fontSize: 12, color: Colors.grey)),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _opening,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Opening balance (leave empty if settled)',
                  prefixText: '$cur ',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Due (I owe)')),
                  ButtonSegment(value: true, label: Text('Advance (staff owes)')),
                ],
                selected: {_openingIsAdvance},
                onSelectionChanged: (v) =>
                    setState(() => _openingIsAdvance = v.first),
              ),
              if (_isEdit)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: DropdownButtonFormField<String>(
                    initialValue: _status,
                    decoration: const InputDecoration(
                      labelText: 'Status',
                      helperText: 'Not working = no salary step, alerts or attendance messages',
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(value: 'Working', child: Text('Working')),
                      DropdownMenuItem(value: 'Vacation', child: Text('On vacation / gone home')),
                      DropdownMenuItem(value: 'Transferred', child: Text('Transferred')),
                      DropdownMenuItem(value: 'Left', child: Text('Left the job')),
                    ],
                    onChanged: (v) => setState(() => _status = v ?? 'Working'),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: TextField(
                  controller: _note,
                  minLines: 1,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Note (optional)',
                    hintText: 'Anything to remember about this person',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              if (_isEdit) ...[
                const Divider(height: 20),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.phone_android),
                  title: const Text('Staff app login'),
                  subtitle: Text(_phone == null
                      ? 'Not set yet'
                      : 'Mobile $_phone · PIN set'),
                  trailing: OutlinedButton(
                    onPressed: _saving ? null : _setPin,
                    child: Text(_phone == null ? 'Set PIN' : 'Change'),
                  ),
                ),
                FutureBuilder(
                  future: _consentQ ??= supabase
                      .from('staff_consents')
                      .select('version, accepted_at, device')
                      .eq('staff_id', widget.existing!['id'])
                      .order('accepted_at', ascending: false)
                      .limit(1),
                  builder: (context, snap) {
                    final rows = snap.data;
                    final c = rows is List && rows.isNotEmpty ? rows.first : null;
                    final at = DateTime.tryParse('${c?['accepted_at'] ?? ''}')?.toLocal();
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(at == null ? Icons.gpp_maybe_outlined : Icons.verified_user_outlined,
                          color: at == null ? Colors.orange.shade700 : Colors.green.shade700),
                      title: const Text('Declaration & consent'),
                      subtitle: Text(snap.connectionState != ConnectionState.done
                          ? '…'
                          : at == null
                              ? 'Not accepted yet (shown when staff first open UJRAT Staff)'
                              : 'Accepted on ${DateFormat('d MMM yyyy, h:mm a').format(at)}'
                                  '  ·  version ${c?['version']}'),
                    );
                  },
                ),
                // the one phone this person may use UJRAT Staff on
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.smartphone_outlined),
                  title: const Text('Staff app phone'),
                  subtitle: Text(widget.existing!['device_id'] == null
                      ? 'No phone yet (set at first login)'
                      : '${widget.existing!['device_model'] ?? 'Phone'}'
                          '${widget.existing!['device_approved_at'] == null ? '' : '  ·  since ${DateFormat('d MMM yyyy').format(DateTime.parse('${widget.existing!['device_approved_at']}').toLocal())}'}'),
                  trailing: widget.existing!['device_id'] == null
                      ? null
                      : OutlinedButton(
                          onPressed: () async {
                            try {
                              await supabase.rpc('remove_staff_device', params: {'p_staff': widget.existing!['id']});
                              widget.existing!['device_id'] = null;
                              if (mounted) {
                                setState(() {});
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                                    content: Text('Phone removed. The next login (on any phone) needs your approval.')));
                              }
                            } catch (_) {}
                          },
                          child: const Text('Remove phone'),
                        ),
                ),
                StaffLeaveCard(staffId: '${widget.existing!['id']}', name: '${widget.existing!['name'] ?? ''}'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.receipt_long_outlined),
                  title: const Text('Show pay slips in staff app'),
                  value: _showSlips,
                  onChanged: (v) => setState(() => _showSlips = v),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.face_outlined),
                  title: const Text('Profile photo from staff phone'),
                  subtitle: Text(_dpLocked
                      ? 'Taken by staff and locked'
                      : 'Staff can take it once in the staff app'),
                  trailing: _dpLocked
                      ? TextButton(
                          onPressed: () => setState(() => _dpLocked = false),
                          child: const Text('Allow new photo'),
                        )
                      : null,
                ),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ),
            ],
          );
    final buttons = <Widget>[
        if (_isEdit)
          TextButton.icon(
            onPressed: _saving ? null : _deleteStaff,
            icon: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
            label: Text('Delete staff', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Save'),
        ),
    ];
    if (phone) {
      // Phone: a full page. The keyboard pushes the page up instead of
      // squeezing everything into a tiny box, and Save is always visible.
      return Dialog.fullscreen(
        child: Scaffold(
          resizeToAvoidBottomInset: true,
          appBar: AppBar(
            leading: IconButton(
              icon: const Icon(Icons.close),
              onPressed: _saving ? null : () => Navigator.pop(context, false),
            ),
            title: Text(_isEdit ? 'Edit staff' : 'Add staff'),
            actions: [
              TextButton(
                onPressed: _saving ? null : _save,
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                child: const Text('Save', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          body: SafeArea(
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
              children: [
                form,
                const SizedBox(height: 18),
                Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: buttons),
              ],
            ),
          ),
        ),
      );
    }
    return AlertDialog(
      title: Text(_isEdit ? 'Edit staff' : 'Add staff'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(child: form),
      ),
      actions: buttons,
    );
  }
}

/// Round staff picture: the photo if there is one, otherwise the first letter.
class StaffAvatar extends StatelessWidget {
  final String? photoPath;
  final String name;
  final bool warn;
  final double radius;
  const StaffAvatar({
    super.key,
    required this.photoPath,
    required this.name,
    this.warn = false,
    this.radius = 20,
  });

  @override
  Widget build(BuildContext context) {
    final letter = Text(name.isEmpty ? '?' : name[0].toUpperCase());
    final bg = warn ? Colors.orange.shade100 : null;
    if (photoPath == null || photoPath!.isEmpty) {
      return CircleAvatar(radius: radius, backgroundColor: bg, child: letter);
    }
    return FutureBuilder<Uint8List?>(
      future: loadStaffPhoto(photoPath),
      builder: (c, snap) {
        final b = snap.data;
        return CircleAvatar(
          radius: radius,
          backgroundColor: bg,
          backgroundImage: b == null ? null : MemoryImage(b),
          child: b == null ? letter : null,
        );
      },
    );
  }
}

/// Opens the Edit staff form for one person from any screen.
/// Returns true when something was saved.
Future<bool> openStaffEditor(BuildContext context, Map<String, dynamic> staff) async {
  final outlets = List<Map<String, dynamic>>.from(
    await supabase.from('outlets').select().order('sort_order'),
  );
  if (!context.mounted) return false;
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _StaffForm(existing: staff, outlets: outlets),
  );
  return saved == true;
}
