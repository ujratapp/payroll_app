import 'dart:convert';
import 'dart:io';

import 'attendance_import_page.dart';

// =========================================================
// eTimeOffice (TeamOffice) biometric API
// Downloads the month's IN/OUT punches directly, instead of the PDF.
// Login = Corporate ID + Username + Password of the eTimeOffice portal.
// (API access may need to be switched on by TeamOffice for your account.)
// =========================================================

const etimeBase = 'https://api.etimeoffice.com/api';

String _two(int n) => n.toString().padLeft(2, '0');
String _ddmmyyyy(DateTime d) => '${_two(d.day)}/${_two(d.month)}/${d.year}';

/// Case-insensitive field read from one API row.
String _f(Map<String, dynamic> m, List<String> names) {
  for (final k in m.keys) {
    final lk = k.toLowerCase();
    for (final n in names) {
      if (lk == n.toLowerCase()) return '${m[k] ?? ''}'.trim();
    }
  }
  return '';
}

bool _hasTime(String t) => RegExp(r'^\d{1,2}:\d{2}').hasMatch(t) && !t.startsWith('00:00');

Future<ParsedAttendance> fetchETimeOffice({
  required String corporateId,
  required String username,
  required String password,
  required DateTime month,
  String empcode = 'ALL', // one person's machine code, or ALL
}) async {
  final first = DateTime(month.year, month.month, 1);
  var last = DateTime(month.year, month.month + 1, 0);
  final today = DateTime.now();
  if (last.isAfter(today)) last = DateTime(today.year, today.month, today.day);
  // Absent only up to yesterday in the running month (today is not over, future days have not happened)
  final isRunningMonth = month.year == today.year && month.month == today.month;
  final absentUpTo = isRunningMonth ? today.day - 1 : last.day;

  final uri = Uri.parse('$etimeBase/DownloadInOutPunchData'
      '?Empcode=${Uri.encodeQueryComponent(empcode)}&FromDate=${_ddmmyyyy(first)}&ToDate=${_ddmmyyyy(last)}');
  final auth = base64Encode(utf8.encode('$corporateId:$username:$password:true'));

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  String body;
  int code;
  try {
    final req = await client.getUrl(uri);
    req.headers.set(HttpHeaders.authorizationHeader, 'Basic $auth');
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final res = await req.close().timeout(const Duration(seconds: 90));
    code = res.statusCode;
    body = await res.transform(utf8.decoder).join();
  } on SocketException {
    throw const FormatException('No internet, or the eTimeOffice server did not answer.');
  } finally {
    client.close();
  }
  if (code == 401 || code == 403) {
    throw const FormatException(
        'eTimeOffice refused the login. Check Corporate ID, Username and Password, '
        'and ask TeamOffice to switch on API access for your account.');
  }
  if (code != 200) {
    throw FormatException('eTimeOffice answered with error $code.\n$body');
  }

  dynamic json;
  try {
    json = jsonDecode(body);
  } catch (_) {
    throw FormatException('eTimeOffice sent something unexpected:\n'
        '${body.length > 300 ? body.substring(0, 300) : body}');
  }
  List rows = const [];
  if (json is Map) {
    if (json['Error'] == true) {
      throw FormatException('eTimeOffice: ${json['Msg'] ?? 'error'}');
    }
    for (final k in json.keys) {
      if (json[k] is List) {
        rows = json[k] as List;
        break;
      }
    }
  } else if (json is List) {
    rows = json;
  }

  // Group by employee
  final by = <String, Map<String, dynamic>>{};
  for (final r0 in rows) {
    if (r0 is! Map) continue;
    final r = Map<String, dynamic>.from(r0);
    final code = _f(r, ['Empcode', 'EmpCode', 'Emp_Code']);
    if (code.isEmpty) continue;
    final e = by.putIfAbsent(code, () => {
          'name': _f(r, ['Name', 'EmpName', 'Emp_Name']),
          'present': 0,
          'absent': 0,
          'wo': 0,
          'hl': 0,
          'leave': 0,
          'single': <int>[],
          'full': <int>[],
          'absentDays': <int>[],
          'seen': <int>{},
          'first': null,
        });
    final status = _f(r, ['Status', 'AttStatus']).toUpperCase();
    final inT = _f(r, ['INTime', 'InTime', 'In_Time']);
    final outT = _f(r, ['OUTTime', 'OutTime', 'Out_Time']);
    final dateS = _f(r, ['DateString', 'Date', 'PunchDate', 'AttDate']);
    final dm = RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{4})').firstMatch(dateS);
    final day = dm == null ? null : int.parse(dm.group(1)!);

    final hasIn = _hasTime(inT), hasOut = _hasTime(outT);
    if (day != null) (e['seen'] as Set<int>).add(day);
    final present = status.startsWith('P') || status.contains('½P') || (status.isEmpty && (hasIn || hasOut));
    if (present) {
      e['present'] = (e['present'] as int) + 1;
      if (hasIn != hasOut && day != null) (e['single'] as List<int>).add(day);
      if (hasIn && hasOut && day != null) (e['full'] as List<int>).add(day);
      if (day != null && (e['first'] == null || day < (e['first'] as int))) e['first'] = day;
    } else if (status == 'A' || status == 'AB' || status.startsWith('ABS')) {
      if (day == null || day <= absentUpTo) {
        e['absent'] = (e['absent'] as int) + 1;
        if (day != null) (e['absentDays'] as List<int>).add(day);
      }
    } else if (status == 'WO' || status == 'W') {
      e['wo'] = (e['wo'] as int) + 1;
    } else if (status == 'HL' || status == 'H') {
      e['hl'] = (e['hl'] as int) + 1;
    } else if (status.contains('L')) {
      e['leave'] = (e['leave'] as int) + 1;
    }
  }

  if (by.isEmpty) {
    throw FormatException('eTimeOffice returned no attendance for '
        '${_ddmmyyyy(first)} to ${_ddmmyyyy(last)}.');
  }

  // Days with no row at all (up to the last date asked for) also count as absent
  for (final v in by.values) {
    final seen = v['seen'] as Set<int>;
    final absent = v['absentDays'] as List<int>;
    for (var d = 1; d <= absentUpTo; d++) {
      if (!seen.contains(d) && !absent.contains(d)) absent.add(d);
    }
  }

  final people = [
    for (final e in by.entries)
      ParsedStaff(
        empcode: e.key,
        name: e.value['name'] as String,
        present: e.value['present'] as int,
        absent: e.value['absent'] as int,
        wo: e.value['wo'] as int,
        hl: e.value['hl'] as int,
        leave: e.value['leave'] as int,
        singlePunchDays: (e.value['single'] as List<int>)..sort(),
        fullDays: (e.value['full'] as List<int>)..sort(),
        absentDays: (e.value['absentDays'] as List<int>)..sort(),
        firstDay: e.value['first'] as int?,
      ),
  ]..sort((a, b) => a.name.compareTo(b.name));
  return ParsedAttendance(first, people);
}
