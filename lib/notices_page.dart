import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';

// =========================================================
// Notice board: the owner writes a message for all staff or one outlet.
// Staff get it as a phone notification and see it in UJRAT Staff.
// =========================================================
class NoticesPage extends StatefulWidget {
  const NoticesPage({super.key});

  @override
  State<NoticesPage> createState() => _NoticesPageState();
}

class _NoticesPageState extends State<NoticesPage> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _notices = [];
  List<Map<String, dynamic>> _outlets = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final o = await supabase.from('outlets').select('id, name').order('sort_order').order('name');
      final n = await supabase.from('notices').select().order('created_at', ascending: false).limit(50);
      if (!mounted) return;
      setState(() {
        _outlets = [for (final x in o) Map<String, dynamic>.from(x)];
        _notices = [for (final x in n) Map<String, dynamic>.from(x)];
        _loading = false;
      });
    } on PostgrestException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message.contains('notices') ? 'Run schema_v17.sql in Supabase first.' : e.message;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Could not load. Check internet.';
          _loading = false;
        });
      }
    }
  }

  String _outletName(dynamic id) =>
      id == null ? 'All staff' : '${_outlets.firstWhere((o) => o['id'] == id, orElse: () => {'name': '?'})['name']}';

  Future<void> _new() async {
    final title = TextEditingController();
    final body = TextEditingController();
    String? outlet;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('New notice'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                DropdownButtonFormField<String?>(
                  initialValue: outlet,
                  decoration: const InputDecoration(labelText: 'Send to', border: OutlineInputBorder()),
                  items: [
                    const DropdownMenuItem<String?>(value: null, child: Text('All staff')),
                    for (final o in _outlets)
                      DropdownMenuItem<String?>(value: o['id'] as String, child: Text('${o['name']} staff')),
                  ],
                  onChanged: (v) => set(() => outlet = v),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: title,
                  maxLength: 80,
                  decoration: const InputDecoration(
                    labelText: 'Title',
                    hintText: 'e.g. Shop closed on Monday',
                    border: OutlineInputBorder(),
                  ),
                ),
                TextField(
                  controller: body,
                  maxLines: 4,
                  maxLength: 500,
                  decoration: const InputDecoration(
                    labelText: 'Message (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const Text('Staff get it as a phone notification within a few minutes.',
                    style: TextStyle(color: Colors.grey, fontSize: 12.5)),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton.icon(
              onPressed: () => Navigator.pop(c, true),
              icon: const Icon(Icons.send),
              label: const Text('Send'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || title.text.trim().isEmpty) return;
    try {
      final r = await supabase.rpc('post_notice',
          params: {'p_outlet': outlet, 'p_title': title.text.trim(), 'p_body': body.text.trim()});
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Sent to ${r is Map ? r['sent'] : ''} staff.')));
      }
      _load();
    } on PostgrestException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _delete(Map<String, dynamic> n) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Remove this notice?'),
        content: Text('"${n['title']}" will no longer show in the staff app.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    await supabase.from('notices').delete().eq('id', n['id']);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Notice board')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _loading || _error != null ? null : _new,
        icon: const Icon(Icons.campaign_outlined),
        label: const Text('New notice'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
              : _notices.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('No notices yet.\nTap "New notice" to message your staff.',
                            textAlign: TextAlign.center),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
                      children: [
                        for (final n in _notices)
                          Card(
                            child: ListTile(
                              leading: const Icon(Icons.campaign_outlined),
                              title: Text('${n['title']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: Text([
                                if ((n['body'] ?? '').toString().isNotEmpty) '${n['body']}',
                                '${_outletName(n['outlet_id'])}  ·  '
                                    '${DateFormat('d MMM, h:mm a').format(DateTime.parse('${n['created_at']}').toLocal())}',
                              ].join('\n')),
                              isThreeLine: (n['body'] ?? '').toString().isNotEmpty,
                              trailing: IconButton(
                                tooltip: 'Remove',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => _delete(n),
                              ),
                            ),
                          ),
                      ],
                    ),
    );
  }
}
