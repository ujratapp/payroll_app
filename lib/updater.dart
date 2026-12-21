import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'config.dart';

// =========================================================
// Self-update: every time UJRAT opens it checks the "app_versions" list.
// If a newer version is there: "Update now" downloads it and installs it.
//  - Windows: closes UJRAT, replaces the files, opens UJRAT again.
//  - Android: shows Android's normal "Update this app?" screen.
// =========================================================

String? get updatePlatform => Platform.isWindows
    ? 'windows'
    : (Platform.isAndroid ? (appKind == AppKind.staff ? 'android_staff' : 'android') : null);

bool _checking = false;
DateTime _lastCheck = DateTime(2000);

/// Checks now, and again every time the app comes back to the front
/// (phones keep apps open for days, so "only when it opens" was not enough).
void startUpdateChecks(BuildContext? Function() contextOf) {
  Future.delayed(const Duration(seconds: 6), () => _auto(contextOf)); // after the opening animation
  WidgetsBinding.instance.addObserver(_ResumeWatcher(() => _auto(contextOf)));
}

class _ResumeWatcher with WidgetsBindingObserver {
  final VoidCallback onResume;
  _ResumeWatcher(this.onResume);
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) onResume();
  }
}

void _auto(BuildContext? Function() contextOf) {
  if (DateTime.now().difference(_lastCheck).inMinutes < 5) return;
  final ctx = contextOf();
  if (ctx == null) return;
  checkForUpdate(() => contextOf()!);
}

/// Looks for a newer version. When [manual] is true it also says
/// "you have the latest" or what went wrong (for the "Check for update" button).
Future<void> checkForUpdate(BuildContext Function() contextOf, {bool manual = false}) async {
  final key = updatePlatform;
  if (key == null || _checking) return;
  _checking = true;
  _lastCheck = DateTime.now();
  String? say;
  try {
    final info = await PackageInfo.fromPlatform();
    final mine = int.tryParse(info.buildNumber) ?? 0;
    final row = await latestRelease(key);
    if (row == null) {
      say = 'No version is published for this device yet.';
    } else {
      final latest = (row['build'] as num).toInt();
      if (latest <= mine) {
        say = 'You have the latest UJRAT (${info.version}, build ${info.buildNumber}).';
      } else {
        final context = contextOf();
        if (context.mounted) {
          await showDialog(
            context: context,
            barrierDismissible: row['required'] != true,
            builder: (_) => _UpdateDialog(row: row, current: '${info.version} (${info.buildNumber})'),
          );
        }
      }
    }
  } catch (e) {
    say = 'Could not check for updates. Check the internet. ($e)';
  } finally {
    _checking = false;
  }
  if (manual && say != null) {
    final context = contextOf();
    if (context.mounted) {
      await showDialog(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('App update'),
          content: Text(say!, style: const TextStyle(fontSize: 16)),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
    }
  }
}

class _UpdateDialog extends StatefulWidget {
  final Map<String, dynamic> row;
  final String current;
  const _UpdateDialog({required this.row, required this.current});

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  double? _progress; // null = not started
  String? _error;

  bool get _required => widget.row['required'] == true;

  Future<File> _download() async {
    final url = Uri.parse('${widget.row['url']}');
    final dir = await getTemporaryDirectory();
    final ext = Platform.isWindows ? 'zip' : 'apk';
    final file = File('${dir.path}${Platform.pathSeparator}ujrat_update_${widget.row['build']}.$ext');
    // Resumes after a dropped connection (mobile data / Wi-Fi blips): up to 6 tries,
    // each one continuing from the bytes already saved.
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30)
      ..idleTimeout = const Duration(seconds: 30);
    var got = 0, total = -1;
    if (await file.exists()) await file.delete();
    try {
      for (var attempt = 1;; attempt++) {
        try {
          var u = url;
          late HttpClientResponse res;
          for (var hop = 0; hop < 6; hop++) {
            final req = await client.getUrl(u);
            req.followRedirects = false;
            if (got > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$got-');
            res = await req.close().timeout(const Duration(seconds: 60));
            if (res.isRedirect && res.headers.value(HttpHeaders.locationHeader) != null) {
              await res.drain<void>();
              u = u.resolve(res.headers.value(HttpHeaders.locationHeader)!);
              continue;
            }
            break;
          }
          if (got > 0 && res.statusCode == 200) {
            got = 0; // server sent the whole file again: start the file over
          } else if (res.statusCode != 200 && res.statusCode != 206) {
            throw 'Download failed (error ${res.statusCode})';
          }
          if (total < 0) total = res.statusCode == 206 ? got + res.contentLength : res.contentLength;
          final sink = file.openWrite(mode: got > 0 ? FileMode.append : FileMode.write);
          try {
            await for (final chunk in res.timeout(const Duration(seconds: 45))) {
              sink.add(chunk);
              got += chunk.length;
              if (total > 0 && mounted) setState(() => _progress = got / total);
            }
          } finally {
            await sink.close();
          }
          if (total > 0 && got < total) throw 'incomplete';
          return file;
        } catch (e) {
          if (e is String && e.startsWith('Download failed')) rethrow;
          if (attempt >= 6) {
            throw 'The internet connection kept dropping during the download. '
                'Move to better signal / Wi-Fi and tap Update again.';
          }
          await Future.delayed(Duration(seconds: 2 * attempt));
        }
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _update() async {
    setState(() {
      _progress = 0;
      _error = null;
    });
    try {
      final file = await _download();
      if (Platform.isAndroid) {
        final r = await OpenFilex.open(file.path, type: 'application/vnd.android.package-archive');
        if (r.type != ResultType.done) {
          throw 'Could not open the installer. Allow "Install unknown apps" for UJRAT and try again.';
        }
        if (mounted) Navigator.pop(context);
      } else if (Platform.isWindows) {
        await _installWindows(file);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _progress = null;
          _error = '$e';
        });
      }
    }
  }

  /// Writes a small script that waits for UJRAT to close, copies the new files
  /// over the old ones, and opens UJRAT again. Then UJRAT closes itself.
  Future<void> _installWindows(File zip) async {
    final exe = Platform.resolvedExecutable;
    final installDir = File(exe).parent.path;
    final tmp = await getTemporaryDirectory();
    final extract = '${tmp.path}\\ujrat_update_files';
    String q(String s) => s.replaceAll("'", "''");
    final script = '''
\$ErrorActionPreference = 'SilentlyContinue'
while (Get-Process -Id $pid -ErrorAction SilentlyContinue) { Start-Sleep -Milliseconds 300 }
Start-Sleep -Milliseconds 500
if (Test-Path '${q(extract)}') { Remove-Item '${q(extract)}' -Recurse -Force }
Expand-Archive -Path '${q(zip.path)}' -DestinationPath '${q(extract)}' -Force
\$src = '${q(extract)}'
if (-not (Test-Path (Join-Path \$src 'data'))) {
  \$sub = Get-ChildItem \$src -Directory | Select-Object -First 1
  if (\$sub) { \$src = \$sub.FullName }
}
Copy-Item -Path (Join-Path \$src '*') -Destination '${q(installDir)}' -Recurse -Force
Start-Process '${q(exe)}'
''';
    final ps1 = File('${tmp.path}\\ujrat_update.ps1');
    await ps1.writeAsString(script);
    await Process.start(
      'powershell',
      ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ps1.path],
      mode: ProcessStartMode.detached,
    );
    exit(0);
  }

  @override
  Widget build(BuildContext context) {
    // update details are not shown to users (owner's choice): only the version number
    const notes = '';
    final busy = _progress != null;
    return PopScope(
      canPop: !_required && !busy,
      child: AlertDialog(
        icon: const Icon(Icons.system_update, size: 40),
        title: Text('UJRAT ${widget.row['version']} is available'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('You have ${widget.current}.',
                  style: TextStyle(color: Colors.grey.shade700)),
              if (notes.isNotEmpty) ...[
                const SizedBox(height: 10),
                const Text("What's new", style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Text(notes),
              ],
              if (_required) ...[
                const SizedBox(height: 10),
                Text('This update is required to keep using UJRAT.',
                    style: TextStyle(color: Colors.red.shade700)),
              ],
              if (busy) ...[
                const SizedBox(height: 14),
                LinearProgressIndicator(value: _progress == 0 ? null : _progress),
                const SizedBox(height: 4),
                Text(_progress == 0
                    ? 'Starting download…'
                    : 'Downloading ${(_progress! * 100).round()}%'),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: const TextStyle(color: Colors.red)),
              ],
            ],
          ),
        ),
        actions: [
          if (!_required)
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(context),
              child: const Text('Later'),
            ),
          FilledButton.icon(
            onPressed: busy ? null : _update,
            icon: const Icon(Icons.download),
            label: const Text('Update now'),
          ),
        ],
      ),
    );
  }
}

// =========================================================
// Online builds: GitHub builds new versions and puts them at
// github.com/ujratapp/payroll_app/releases. Each one has a small "version.json".
// The app takes whichever is newer: that, or the "app_versions" list
// (which "Publish app update" still fills, as before).
// =========================================================

const _onlineInfoUrl = 'https://github.com/ujratapp/payroll_app/releases/latest/download/version.json';

/// Newest published version for [key] ('android', 'windows'...), or null.
Future<Map<String, dynamic>?> latestRelease(String key) async {
  Map<String, dynamic>? best;
  Object? listError;
  try {
    final r = await supabase
        .from('app_versions')
        .select()
        .eq('platform', key)
        .order('build', ascending: false)
        .limit(1)
        .maybeSingle();
    if (r != null) best = Map<String, dynamic>.from(r);
  } catch (e) {
    listError = e;
  }
  final online = await _onlineRelease(key);
  if (online != null &&
      (best == null || (online['build'] as int) > (best['build'] as num).toInt())) {
    best = online;
  }
  if (best == null && listError != null) throw listError;
  return best;
}

Future<Map<String, dynamic>?> _onlineRelease(String key) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.getUrl(Uri.parse(_onlineInfoUrl));
    final res = await req.close().timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) return null;
    final j = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
    final url = (j['files'] as Map?)?[key];
    final build = j['build'];
    if (url == null || build is! num) return null;
    return {
      'platform': key,
      'version': '${j['version']}',
      'build': build.toInt(),
      'url': '$url',
      'notes': j['notes'],
      'required': j['required'] == true,
    };
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}
