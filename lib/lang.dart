import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart' show DateFormat;

// =========================================================
// Languages of the staff app and the salary slip.
// The words live in assets/lang/<code>.json (one file per language).
// To fix a word: edit that file. To add a language: copy en.json to
// <code>.json, translate the right-hand side, and add it to [languages].
// Anything missing in a file is shown in English.
// =========================================================

class Language {
  final String code;
  final String name; // in its own script
  final bool rtl; // written right-to-left
  const Language(this.code, this.name, [this.rtl = false]);
}

const languages = [
  Language('en', 'English'),
  Language('hi', 'हिंदी'),
  Language('mr', 'मराठी'),
  Language('gu', 'ગુજરાતી'),
  Language('bn', 'বাংলা'),
  Language('ta', 'தமிழ்'),
  Language('te', 'తెలుగు'),
  Language('kn', 'ಕನ್ನಡ'),
  Language('ur', 'اردو', true),
  Language('ne', 'नेपाली'),
  Language('ar', 'العربية', true),
];

Language languageOf(String? code) =>
    languages.firstWhere((l) => l.code == code, orElse: () => languages.first);

class Words {
  static final Map<String, Map<String, String>> _all = {};

  /// Loads every language file once (call before runApp).
  static Future<void> init() async {
    for (final l in languages) {
      try {
        final m = jsonDecode(await rootBundle.loadString('assets/lang/${l.code}.json')) as Map;
        _all[l.code] = {for (final e in m.entries) '${e.key}': '${e.value}'};
      } catch (_) {}
    }
  }

  final String code;
  const Words(this.code);

  Language get language => languageOf(code);
  bool get rtl => language.rtl;
  TextDirection get direction => rtl ? TextDirection.rtl : TextDirection.ltr;

  /// The text for [key], with {name} parts filled from [a].
  String call(String key, [Map<String, Object?> a = const {}]) {
    var s = _all[code]?[key] ?? _all['en']?[key] ?? key;
    a.forEach((k, v) => s = s.replaceAll('{$k}', '${v ?? ''}'));
    return s;
  }

  List<String> get _months {
    final l = this('months').split(',');
    return l.length == 12
        ? [for (final m in l) m.trim()]
        : ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September',
            'October', 'November', 'December'];
  }

  List<String> get weekdays {
    final l = this('weekdays').split(',');
    return l.length == 7 ? [for (final d in l) d.trim()] : ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  }

  String monthName(int m) => _months[(m - 1).clamp(0, 11)];

  /// "November 2026"
  String month(DateTime d) => '${monthName(d.month)} ${d.year}';

  /// "20 Nov" (English) / "20 नवंबर"
  String day(DateTime d) => code == 'en' ? DateFormat('d MMM').format(d) : '${d.day} ${monthName(d.month)}';

  /// "20 Nov 2026"
  String date(DateTime d) => code == 'en' ? DateFormat('d MMM yyyy').format(d) : '${day(d)} ${d.year}';

  /// Payment purpose (Salary / Phone / ...) in this language
  String purpose(String? p) {
    final k = 'p_${p ?? 'Other'}';
    final s = this(k);
    return s == k ? (p ?? this('p_Other')) : s;
  }
}

/// The business's own slip / staff language (Settings → Slip language). Hindi by default.
String slipLocalLang = 'hi';
