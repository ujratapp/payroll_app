import 'dart:async';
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

/// Called once when the app opens. Silent when there is no update or no internet.
Future<void> checkForUpdate(BuildContext Function() contextOf) async {
  final key = updatePlatform;
  if (key == null || _checking) return;
  _checking = true;
  try {
    final info = await PackageInfo.fromPlatform();
    final mine = int.tryParse(info.buildNumber) ?? 0;
    final row = await supabase
        .from('app_versions')
        .select()
        .eq('platform', key)
        .order('build', ascending: false)
        .limit(1)
        .maybeSingle();
    if (row == null) return;
    final latest = (row['build'] as num).toInt();
    if (latest <= mine) return;
    final context = contextOf();
    if (!context.mounted) return;
    await showDialog(
      context: context,
      barrierDismissible: row['required'] != true,
      builder: (_) => _UpdateDialog(row: row, current: '${info.version} (${info.buildNumber})'),
    );
  } catch (_) {
    // no internet or no version list yet: just carry on
  } finally {
    _checking = false;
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
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
    try {
      final req = await client.getUrl(url);
      final res = await req.close();
      if (res.statusCode != 200) throw 'Download failed (error ${res.statusCode})';
      final total = res.contentLength;
      var got = 0;
      final sink = file.openWrite();
      await for (final chunk in res) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0 && mounted) setState(() => _progress = got / total);
      }
      await sink.close();
    } finally {
      client.close();
    }
    return file;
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
    final notes = (widget.row['notes'] ?? '').toString().trim();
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
