import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// =========================================================
// Small Excel (.xlsx) and CSV reader, no extra packages.
// Returns the first sheet as rows of text cells.
// =========================================================

/// Reads an .xlsx or .csv file. Throws a plain English message on error.
List<List<String>> readSheet(Uint8List bytes, String fileName) {
  final lower = fileName.toLowerCase();
  if (lower.endsWith('.csv')) return _readCsv(utf8.decode(bytes, allowMalformed: true));
  if (lower.endsWith('.xls')) {
    throw 'This is an old Excel file (.xls). In Excel choose File → Save As → "Excel Workbook (.xlsx)", then upload that.';
  }
  final files = _unzip(bytes);
  final shared = <String>[];
  final ss = files['xl/sharedStrings.xml'];
  if (ss != null) {
    final x = utf8.decode(ss, allowMalformed: true);
    for (final si in RegExp(r'<si>(.*?)</si>', dotAll: true).allMatches(x)) {
      final buf = StringBuffer();
      for (final t in RegExp(r'<t(?:\s[^>]*)?>(.*?)</t>', dotAll: true).allMatches(si.group(1)!)) {
        buf.write(t.group(1));
      }
      shared.add(_unescape(buf.toString()));
    }
  }
  final sheetBytes = files[_firstSheetPath(files)] ?? files['xl/worksheets/sheet1.xml'];
  if (sheetBytes == null) throw 'Could not find a sheet in this Excel file.';
  final sheet = utf8.decode(sheetBytes, allowMalformed: true);

  final rows = <List<String>>[];
  for (final row in RegExp(r'<row\b[^>]*?(?:/>|>(.*?)</row>)', dotAll: true).allMatches(sheet)) {
    final body = row.group(1) ?? '';
    final cells = <int, String>{};
    for (final c in RegExp(r'<c\b([^>]*?)(?:/>|>(.*?)</c>)', dotAll: true).allMatches(body)) {
      final attrs = c.group(1) ?? '';
      final inner = c.group(2) ?? '';
      final ref = RegExp(r'\br="([A-Z]+)\d+"').firstMatch(attrs)?.group(1);
      final type = RegExp(r'\bt="(\w+)"').firstMatch(attrs)?.group(1) ?? 'n';
      final col = ref == null ? cells.length : _colIndex(ref);
      String value;
      if (type == 'inlineStr') {
        value = RegExp(r'<t(?:\s[^>]*)?>(.*?)</t>', dotAll: true)
            .allMatches(inner)
            .map((m) => _unescape(m.group(1)!))
            .join();
      } else {
        final v = RegExp(r'<v>(.*?)</v>', dotAll: true).firstMatch(inner)?.group(1);
        if (v == null) continue;
        if (type == 's') {
          final i = int.tryParse(v);
          value = i != null && i < shared.length ? shared[i] : '';
        } else if (type == 'b') {
          value = v == '1' ? 'Yes' : 'No';
        } else {
          value = _unescape(v);
        }
      }
      cells[col] = value.trim();
    }
    if (cells.isEmpty) {
      rows.add([]);
      continue;
    }
    final maxCol = cells.keys.reduce((a, b) => a > b ? a : b);
    rows.add([for (var i = 0; i <= maxCol; i++) cells[i] ?? '']);
  }
  return rows;
}

/// Excel stores dates as a day number (e.g. 46327). Text like 01-11-2026 also works.
DateTime? parseSheetDate(String s) {
  final t = s.trim();
  if (t.isEmpty) return null;
  final n = double.tryParse(t);
  if (n != null && n > 20000 && n < 80000) {
    return DateTime(1899, 12, 30).add(Duration(days: n.floor()));
  }
  var m = RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})').firstMatch(t);
  if (m != null) {
    final d = int.parse(m.group(1)!), mo = int.parse(m.group(2)!), y = int.parse(m.group(3)!);
    if (mo >= 1 && mo <= 12 && d >= 1 && d <= 31) return DateTime(y, mo, d);
  }
  m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})').firstMatch(t);
  if (m != null) return DateTime(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!));
  return null;
}

String? _firstSheetPath(Map<String, Uint8List> files) {
  final wb = files['xl/workbook.xml'];
  final rels = files['xl/_rels/workbook.xml.rels'];
  if (wb == null || rels == null) return null;
  final w = utf8.decode(wb, allowMalformed: true);
  final rid = RegExp(r'<sheet\b[^>]*\br:id="([^"]+)"').firstMatch(w)?.group(1);
  if (rid == null) return null;
  final r = utf8.decode(rels, allowMalformed: true);
  for (final m in RegExp(r'<Relationship\b([^>]*)/?>').allMatches(r)) {
    final a = m.group(1)!;
    if (RegExp('\\bId="${RegExp.escape(rid)}"').hasMatch(a)) {
      var target = RegExp(r'\bTarget="([^"]+)"').firstMatch(a)?.group(1);
      if (target == null) return null;
      if (target.startsWith('/')) return target.substring(1);
      return 'xl/$target';
    }
  }
  return null;
}

int _colIndex(String letters) {
  var n = 0;
  for (final c in letters.codeUnits) {
    n = n * 26 + (c - 64);
  }
  return n - 1;
}

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAllMapped(RegExp(r'&#(\d+);'), (m) => String.fromCharCode(int.parse(m.group(1)!)))
    .replaceAll('&amp;', '&');

List<List<String>> _readCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (quoted) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell.write(ch);
      }
    } else if (ch == '"') {
      quoted = true;
    } else if (ch == ',') {
      row.add(cell.toString().trim());
      cell.clear();
    } else if (ch == '\n' || ch == '\r') {
      if (ch == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      row.add(cell.toString().trim());
      cell.clear();
      rows.add(row);
      row = <String>[];
    } else {
      cell.write(ch);
    }
  }
  if (cell.isNotEmpty || row.isNotEmpty) {
    row.add(cell.toString().trim());
    rows.add(row);
  }
  return rows;
}

// ---- minimal .zip reader (an .xlsx file is a zip of XML files) ----
Map<String, Uint8List> _unzip(Uint8List b) {
  final bd = ByteData.sublistView(b);
  var eocd = -1;
  for (var i = b.length - 22; i >= 0 && i >= b.length - 70000; i--) {
    if (bd.getUint32(i, Endian.little) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw 'This file is not a valid Excel (.xlsx) file.';
  final count = bd.getUint16(eocd + 10, Endian.little);
  var p = bd.getUint32(eocd + 16, Endian.little);
  final out = <String, Uint8List>{};
  for (var k = 0; k < count; k++) {
    if (bd.getUint32(p, Endian.little) != 0x02014b50) break;
    final method = bd.getUint16(p + 10, Endian.little);
    final compSize = bd.getUint32(p + 20, Endian.little);
    final nameLen = bd.getUint16(p + 28, Endian.little);
    final extraLen = bd.getUint16(p + 30, Endian.little);
    final commentLen = bd.getUint16(p + 32, Endian.little);
    final local = bd.getUint32(p + 42, Endian.little);
    final name = utf8.decode(b.sublist(p + 46, p + 46 + nameLen), allowMalformed: true);
    p += 46 + nameLen + extraLen + commentLen;
    if (!name.startsWith('xl/')) continue;
    final lNameLen = bd.getUint16(local + 26, Endian.little);
    final lExtraLen = bd.getUint16(local + 28, Endian.little);
    final start = local + 30 + lNameLen + lExtraLen;
    final data = b.sublist(start, start + compSize);
    if (method == 0) {
      out[name] = data;
    } else if (method == 8) {
      out[name] = Uint8List.fromList(ZLibDecoder(raw: true).convert(data));
    }
  }
  return out;
}
