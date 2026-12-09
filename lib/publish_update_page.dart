import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';

// =========================================================
// Publish an app update (owner only)
// Choose the files made by "Make new version.bat":
//   UJRAT_windows_v1.0.2_3.zip, UJRAT_phone_v1.0.2_3.apk (owner app)
//   and UJRAT_staff_v1.0.2_3.apk (staff app)
// Every UJRAT that opens after this offers the update.
// =========================================================
class PublishUpdatePage extends StatefulWidget {
  const PublishUpdatePage({super.key});

  @override
  State<PublishUpdatePage> createState() => _PublishUpdatePageState();
}

class _Picked {
  final File file;
  final String platform; // windows / android
  final String version;
  final int build;
  _Picked(this.file, this.platform, this.version, this.build);
}

class _PublishUpdatePageState extends State<PublishUpdatePage> {
  final _notes = TextEditingController();
  bool _required = false;
  final List<_Picked> _files = [];
  List<Map<String, dynamic>> _history = [];
  String _mine = '';
  bool _busy = false;
  String? _status;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    _autoFind();
    _measure();
  }

  static final _nameRe = RegExp(r'v(\d+\.\d+\.\d+)_(\d+)\.(apk|zip)$', caseSensitive: false);

  static String _platformOf(String fileName, String ext) => ext.toLowerCase() == 'apk'
      ? (fileName.toLowerCase().contains('staff') ? 'android_staff' : 'android')
      : 'windows';

  /// "Make new version.bat" puts the files in "UJRAT release" on the Desktop
  /// (often the OneDrive Desktop). Pick the newest set automatically, all 3.
  Future<void> _autoFind() async {
    if (!Platform.isWindows) return;
    final env = Platform.environment;
    final home = env['USERPROFILE'] ?? '';
    final dirs = <String>{
      if ((env['OneDrive'] ?? '').isNotEmpty) '${env['OneDrive']}\\Desktop\\UJRAT release',
      if ((env['OneDriveConsumer'] ?? '').isNotEmpty) '${env['OneDriveConsumer']}\\Desktop\\UJRAT release',
      '$home\\OneDrive\\Desktop\\UJRAT release',
      '$home\\Desktop\\UJRAT release',
    };
    final found = <_Picked>[];
    for (final d in dirs) {
      final dir = Directory(d);
      if (!await dir.exists()) continue;
      await for (final e in dir.list()) {
        if (e is! File) continue;
        final name = e.path.split(Platform.pathSeparator).last;
        final m = _nameRe.firstMatch(name);
        if (m == null) continue;
        found.add(_Picked(e, _platformOf(name, m.group(3)!), m.group(1)!, int.parse(m.group(2)!)));
      }
    }
    if (found.isEmpty) return;
    final newest = found.map((f) => f.build).reduce((a, b) => a > b ? a : b);
    final set = <String, _Picked>{};
    for (final f in found.where((f) => f.build == newest)) {
      set[f.platform] = f;
    }
    if (!mounted || _files.isNotEmpty) return;
    setState(() => _files.addAll(set.values));
  }

  List<String> get _missing => [
        for (final p in const ['windows', 'android', 'android_staff'])
          if (!_files.any((f) => f.platform == p)) _label(p),
      ];

  @override
  void dispose() {
    _notes.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------- storage
  // Every published version keeps its files in Supabase Storage (bucket
  // "releases"). Old ones are never needed again - phones only download the
  // newest - so we keep the last 2 of each app and delete the rest.
  static const _keep = 2;
  double? _usedMb;
  int _oldFiles = 0;
  double _oldMb = 0;
  bool _cleaning = false;

  static int _buildOf(String name) =>
      int.tryParse(RegExp(r'_(\d+)\.(apk|zip)$').firstMatch(name)?.group(1) ?? '') ?? 0;

  Future<Map<String, List<FileObject>>> _listReleases() async {
    final out = <String, List<FileObject>>{};
    for (final p in const ['windows', 'android', 'android_staff']) {
      final files = await supabase.storage
          .from('releases')
          .list(path: p, searchOptions: const SearchOptions(limit: 1000));
      out[p] = files.where((f) => f.id != null).toList()
        ..sort((a, b) => _buildOf(b.name).compareTo(_buildOf(a.name)));
    }
    return out;
  }

  static double _mb(FileObject f) => ((f.metadata?['size'] as num?) ?? 0) / (1024 * 1024);

  Future<void> _measure() async {
    try {
      final all = await _listReleases();
      var used = 0.0, old = 0.0;
      var n = 0;
      for (final files in all.values) {
        for (var i = 0; i < files.length; i++) {
          used += _mb(files[i]);
          if (i >= _keep) {
            old += _mb(files[i]);
            n++;
          }
        }
      }
      if (mounted) {
        setState(() {
          _usedMb = used;
          _oldMb = old;
          _oldFiles = n;
        });
      }
    } catch (_) {}
  }

  /// Deletes all but the newest [_keep] files of each app. Returns MB freed.
  Future<double> _cleanup() async {
    var freed = 0.0;
    final all = await _listReleases();
    for (final e in all.entries) {
      final old = e.value.skip(_keep).toList();
      if (old.isEmpty) continue;
      freed += old.fold(0.0, (a, f) => a + _mb(f));
      await supabase.storage.from('releases').remove([for (final f in old) '${e.key}/${f.name}']);
      final oldest = _buildOf(e.value[_keep - 1].name);
      // the version list keeps only versions whose files still exist
      await supabase.from('app_versions').delete().eq('platform', e.key).lt('build', oldest);
    }
    return freed;
  }

  Future<void> _cleanNow() async {
    setState(() => _cleaning = true);
    try {
      final freed = await _cleanup();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Freed ${freed.toStringAsFixed(0)} MB. Old update files deleted.')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not delete old files: $e')));
      }
    }
    await _load();
    await _measure();
    if (mounted) setState(() => _cleaning = false);
  }

  Future<void> _load() async {
    try {
      final info = await PackageInfo.fromPlatform();
      _mine = '${info.version} (${info.buildNumber})';
      _history = List<Map<String, dynamic>>.from(await supabase
          .from('app_versions')
          .select()
          .order('created_at', ascending: false)
          .limit(100));
    } on PostgrestException catch (e) {
      _error = e.message.contains('app_versions')
          ? 'Run schema_v14.sql in Supabase first.'
          : e.message;
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _pick() async {
    final res = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['apk', 'zip'],
    );
    if (res.isEmpty) return;
    final re = RegExp(r'v(\d+\.\d+\.\d+)_(\d+)\.(apk|zip)$', caseSensitive: false);
    final bad = <String>[];
    setState(() {
      for (final f in res) {
        final path = f.path;
        if (path == null) continue;
        final m = re.firstMatch(path);
        if (m == null) {
          bad.add(path.split(Platform.pathSeparator).last);
          continue;
        }
        final name = path.split(Platform.pathSeparator).last.toLowerCase();
        final platform = _platformOf(name, m.group(3)!);
        _files.removeWhere((x) => x.platform == platform);
        _files.add(_Picked(File(path), platform, m.group(1)!, int.parse(m.group(2)!)));
      }
      _error = bad.isEmpty
          ? null
          : 'These files are not from "Make new version" (no version in the name): ${bad.join(', ')}';
    });
  }

  Future<void> _publish() async {
    if (_files.isEmpty) return;
    final missing = _missing;
    if (missing.isNotEmpty) {
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Not all 3 files chosen'),
          content: Text(
            'Missing: ${missing.join(', ')}.\n\n'
            'Those apps will NOT get this update. Choose all 3 files from the "UJRAT release" folder '
            '(UJRAT_windows…zip, UJRAT_phone…apk, UJRAT_staff…apk).',
            style: const TextStyle(fontSize: 16),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Publish anyway')),
            FilledButton(onPressed: () => Navigator.pop(c, false), child: const Text('Go back')),
          ],
        ),
      );
      if (go != true) return;
    }
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final failed = <String>[];
      final done = <_Picked>[];
      for (final f in List<_Picked>.from(_files)) {
       try {
        final ext = f.platform == 'windows' ? 'zip' : 'apk';
        final path = '${f.platform}/UJRAT_${f.version}_${f.build}.$ext';
        setState(() => _status = 'Uploading ${_label(f.platform)}…');
        await supabase.storage.from('releases').upload(
              path,
              f.file,
              fileOptions: FileOptions(
                upsert: true,
                contentType: f.platform != 'windows'
                    ? 'application/vnd.android.package-archive'
                    : 'application/zip',
              ),
            );
        final url = supabase.storage.from('releases').getPublicUrl(path);
        await supabase.from('app_versions').upsert({
          'platform': f.platform,
          'version': f.version,
          'build': f.build,
          'url': url,
          'notes': _notes.text.trim().isEmpty ? null : _notes.text.trim(),
          'required': _required,
        }, onConflict: 'platform,build');
        done.add(f);
       } catch (e) {
        final mb = (await f.file.length()) / (1024 * 1024);
        final big = '$e'.contains('413') || '$e'.toLowerCase().contains('too large') || '$e'.toLowerCase().contains('maximum');
        failed.add('${_label(f.platform)} (${mb.toStringAsFixed(1)} MB): '
            '${big ? 'file is larger than the upload limit in Supabase (Storage > Settings > upload size limit)' : '$e'}');
       }
      }
      _files.removeWhere(done.contains);
      if (failed.isNotEmpty) throw failed.join('\n');
      _status = 'Published. Every UJRAT will offer this update the next time it opens.';
      try {
        final freed = await _cleanup();
        if (freed > 0) _status = '$_status Old update files deleted (${freed.toStringAsFixed(0)} MB freed).';
      } catch (_) {}
      _measure();
      await _load();
    } on StorageException catch (e) {
      _status = null;
      _error = 'Upload failed: ${e.message}';
    } on PostgrestException catch (e) {
      _status = null;
      _error = e.message;
    } catch (e) {
      _status = null;
      _error = 'NOT published:\n$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Publish app update')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('This computer has UJRAT $_mine',
                  style: TextStyle(color: Colors.grey.shade700)),
              const SizedBox(height: 12),
              const Text(
                '1. Run "Make new version.bat" (in C:\\payroll_app).\n'
                '2. The newest 3 files are picked automatically from "UJRAT release". Check all 3 are listed.\n'
                '3. Write what is new, then Publish.',
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _busy ? null : _pick,
                icon: const Icon(Icons.attach_file),
                label: const Text('Choose update files'),
              ),
              if (_files.isNotEmpty && _missing.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Missing: ${_missing.join(', ')} — that app will not get the update.',
                      style: const TextStyle(color: Colors.red, fontWeight: FontWeight.w600, fontSize: 15)),
                ),
              for (final f in _files)
                ListTile(
                  leading: Icon(_icon(f.platform)),
                  title: Text('${_label(f.platform)}  ·  '
                      'version ${f.version} (${f.build})'),
                  subtitle: Text(f.file.path.split(Platform.pathSeparator).last),
                  trailing: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: _busy ? null : () => setState(() => _files.remove(f)),
                  ),
                ),
              const SizedBox(height: 12),
              TextField(
                controller: _notes,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: "What's new (shown to everyone)",
                  hintText: 'e.g. Add payment button while making salary',
                  border: OutlineInputBorder(),
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Required update'),
                subtitle: const Text('No "Later" button. Use this after database changes.'),
                value: _required,
                onChanged: _busy ? null : (v) => setState(() => _required = v),
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: _busy || _files.isEmpty ? null : _publish,
                icon: _busy
                    ? const SizedBox(
                        width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.cloud_upload_outlined),
                label: Text(_busy ? (_status ?? 'Publishing…') : 'Publish'),
              ),
              if (_status != null && !_busy)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_status!, style: TextStyle(color: Colors.green.shade800)),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_error!, style: const TextStyle(color: Colors.red)),
                ),
              const Divider(height: 32),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Online storage (free limit 1 GB)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 6),
                    Text(_usedMb == null
                        ? 'Checking…'
                        : 'Update files use ${_usedMb!.toStringAsFixed(0)} MB. '
                            '${_oldFiles == 0 ? 'Nothing old to delete.' : '$_oldFiles old files (${_oldMb.toStringAsFixed(0)} MB) are not needed any more.'}'),
                    const SizedBox(height: 4),
                    Text('Only the last $_keep versions of each app are kept. Older ones are deleted automatically after every publish.',
                        style: TextStyle(color: Colors.grey.shade700, fontSize: 13.5)),
                    if (_oldFiles > 0) ...[
                      const SizedBox(height: 10),
                      FilledButton.icon(
                        onPressed: _cleaning ? null : _cleanNow,
                        icon: _cleaning
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.cleaning_services_outlined),
                        label: Text('Free up ${_oldMb.toStringAsFixed(0)} MB now'),
                      ),
                    ],
                  ]),
                ),
              ),
              const SizedBox(height: 16),
              const Text('Latest published for each app', style: TextStyle(fontWeight: FontWeight.bold)),
              for (final p in const ['windows', 'android', 'android_staff'])
                Builder(builder: (context) {
                  final rows = _history.where((h) => h['platform'] == p).toList();
                  final top = rows.isEmpty ? null : rows.first;
                  final best = _history.isEmpty
                      ? 0
                      : _history.map((h) => (h['build'] as num).toInt()).reduce((a, b) => a > b ? a : b);
                  final behind = top == null || (top['build'] as num).toInt() < best;
                  return ListTile(
                    dense: true,
                    leading: Icon(_icon(p), color: behind ? Colors.red : null),
                    title: Text('${_label(p)}:  ${top == null ? 'never published' : '${top['version']} (${top['build']})'}'),
                    subtitle: behind ? const Text('Behind the others - publish its file', style: TextStyle(color: Colors.red)) : null,
                  );
                }),
              const SizedBox(height: 12),
              const Text('Published versions', style: TextStyle(fontWeight: FontWeight.bold)),
              if (_history.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('None yet.'),
                ),
              for (final h in _history)
                ListTile(
                  dense: true,
                  leading: Icon(_icon('${h['platform']}')),
                  title: Text('${_label('${h['platform']}')}  ·  ${h['version']} (${h['build']})'
                      '${h['required'] == true ? '  ·  required' : ''}'),
                  subtitle: Text([
                    if (DateTime.tryParse('${h['created_at']}') != null)
                      DateFormat('d MMM yyyy, h:mm a')
                          .format(DateTime.parse('${h['created_at']}').toLocal()),
                    if ((h['notes'] ?? '').toString().isNotEmpty) '${h['notes']}',
                  ].join('  ·  ')),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

String _label(String platform) => switch (platform) {
      'android' => 'Owner phone app',
      'android_staff' => 'Staff phone app',
      _ => 'Windows program',
    };

IconData _icon(String platform) => switch (platform) {
      'android' => Icons.phone_android,
      'android_staff' => Icons.badge_outlined,
      _ => Icons.desktop_windows,
    };
