import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'access.dart';
import 'config.dart';
import 'lang.dart';

// =========================================================
// Plain-language salary slip in any UJRAT language (assets/lang/*.json).
// The slip is drawn on screen (so Hindi / Tamil / Urdu letters join correctly),
// then saved as a picture inside a PDF.
// =========================================================

/// Remembers the last language chosen in the slip preview while the app is open.
String? lastSlipLang;

/// Show the absent dates (and machine-day changes) on salary slips. Off by default:
/// staff see only the days counted. Kept on this computer / phone.
bool slipShowAbsent = false;
bool _slipPrefsLoaded = false;

Future<File> _slipPrefsFile() async =>
    File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}slip_prefs.txt');

Future<void> loadSlipPrefs() async {
  if (_slipPrefsLoaded) return;
  _slipPrefsLoaded = true;
  try {
    final f = await _slipPrefsFile();
    if (await f.exists()) slipShowAbsent = (await f.readAsString()).trim() == 'absent=1';
  } catch (_) {}
}

Future<void> setSlipShowAbsent(bool v) async {
  slipShowAbsent = v;
  try {
    await (await _slipPrefsFile()).writeAsString(v ? 'absent=1' : 'absent=0');
  } catch (_) {}
}

class SlipPayment {
  final DateTime date;
  final double amount;
  final String purpose; // Salary / Phone / Medical / Staff commission / Other
  final String note;
  SlipPayment(this.date, this.amount, this.purpose, this.note);
}

class SlipData {
  final DateTime month;
  final String name;
  final String outlet;
  final bool isLocal;
  final String empcode; // empty = manual days
  final double salary; // monthly salary, or wage per day when [daily]
  final bool daily;
  final double daysWorked;
  final double paidLeave;
  final bool newJoiner; // Local staff who joined after the 1st: no leave this month
  final double? splitOld; // increment started mid-month: salary before the date
  final DateTime? splitDate;
  final double oldDays;
  final double newDays;
  final int leaveAllowance;
  final double? machineDays;
  final String? changeReason;
  final double previousBalance; // + Due, - Advance
  final List<SlipPayment> payments;
  final double adjustment;
  final String adjustmentNote;
  final Uint8List? photo;
  final double? leaveBalance; // Local staff: leaves left in the leave account after this month
  final List<int> absentDays; // absent dates (day numbers) from the machine
  final String phone; // staff mobile, for sending the slip on WhatsApp

  SlipData({
    required this.month,
    required this.name,
    required this.outlet,
    required this.isLocal,
    required this.empcode,
    required this.salary,
    this.daily = false,
    required this.daysWorked,
    required this.paidLeave,
    required this.newJoiner,
    this.splitOld,
    this.splitDate,
    this.oldDays = 0,
    this.newDays = 0,
    required this.leaveAllowance,
    required this.machineDays,
    required this.changeReason,
    required this.previousBalance,
    required this.payments,
    required this.adjustment,
    required this.adjustmentNote,
    this.photo,
    this.leaveBalance,
    this.absentDays = const [],
    this.phone = '',
  });

  double get countedDays => daysWorked + paidLeave;
  double perDayOf(double s) => daily ? s : s / 30;
  double get perDay => perDayOf(salary);
  bool get isSplit => splitOld != null && splitDate != null;
  double get earned => isSplit
      ? ((perDayOf(splitOld!) * oldDays + perDayOf(salary) * newDays) * 100).roundToDouble() / 100
      : (perDay * countedDays * 100).roundToDouble() / 100;
  double get taken => payments.fold(0.0, (a, p) => a + p.amount);
  double get closing =>
      ((previousBalance + earned - taken + adjustment) * 100).roundToDouble() / 100;
}

// ---------------------------------------------------------
// Words in both languages
// ---------------------------------------------------------
final _m0 = NumberFormat('#,##0');
final _m2 = NumberFormat('#,##0.00');
String _rs(double v) {
  final a = v.abs();
  return '$cur${a == a.roundToDouble() ? _m0.format(a) : _m2.format(a)}';
}

String _d(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

class _T {
  final Words w;
  _T(String code) : w = Words(code);

  String month(DateTime m) => w.month(m);
  String date(DateTime d) => w.day(d);

  String title(DateTime m) => w('s_title', {'month': month(m)});
  String staffType(bool local) => local ? w('s_local') : w('s_outer');
  String emp(String c) => w('s_emp', {'code': c});

  String get secDays => w('s_sec_days');
  String get cameToWork => w('s_came');
  String machine(double d, String reason) => w('s_machine', {'n': _d(d), 'reason': reason});
  String paidLeave(int n) => w('s_paid_leave');
  String absent(int n) => w('s_absent', {'n': n});
  String absentDates(List<int> days, DateTime m) =>
      '${days.join(', ')} ${w.code == 'en' ? DateFormat('MMM').format(m) : w.monthName(m.month)}';
  String leaveLeft(double n) => w('s_leave_left', {'n': _d(n)});
  String get leaveNew => w('s_leave_new');
  String get counted => w('s_counted');

  String get secSalary => w('s_sec_salary');
  String get monthly => w('s_monthly');
  String get dailyWage => w('s_daily');
  String oneDay(double s) => w('s_one_day', {'salary': _rs(s)});
  String oldPart(double d, double perDay, DateTime date) =>
      w('s_old_part', {'d': _d(d), 'rate': _rs(perDay), 'date': w.day(date)});
  String newPart(double d, double perDay, DateTime date) =>
      w('s_new_part', {'d': _d(d), 'rate': _rs(perDay), 'date': w.day(date)});
  String get totalSalary => w('s_total');
  String daysX(double days, double perDay) => w('s_days_x', {'d': _d(days), 'rate': _rs(perDay)});

  String get secBefore => w('s_sec_before');
  String before(double b) {
    if (b < -0.005) return w('s_before_adv', {'amount': _rs(b)});
    if (b > 0.005) return w('s_before_due', {'amount': _rs(b)});
    return w('s_before_none');
  }

  String get secTaken => w('s_sec_taken');
  String get noneTaken => w('s_none_taken');
  String get totalTaken => w('s_total_taken');
  String purpose(String p) => w.purpose(p);

  /// Minus = cut from salary, plus = added to salary
  String adjLabel(bool plus) => plus ? w('s_adj_plus') : w('s_adj_minus');
  String adjShort(bool plus) => plus ? w('s_plus') : w('s_minus');

  String get finalTitle => w('s_final');
  String result(double c) {
    if (c > 0.005) return w('s_res_pay', {'amount': _rs(c)});
    if (c < -0.005) return w('s_res_adv', {'amount': _rs(c)});
    return w('s_res_clear');
  }

  String signed(double b) {
    if (b < -0.005) return w('s_adv', {'amount': _rs(b)});
    if (b > 0.005) return w('s_due', {'amount': _rs(b)});
    return '${cur}0';
  }

  String calc(SlipData s) {
    final adj = s.adjustment == 0
        ? ''
        : '  ${s.adjustment > 0 ? '+' : '−'}  ${adjShort(s.adjustment > 0)} ${_rs(s.adjustment)}';
    return w('s_calc', {
      'old': signed(s.previousBalance),
      'earned': _rs(s.earned),
      'taken': _rs(s.taken),
      'adj': adj,
      'closing': signed(s.closing),
    });
  }

  String get staffSign => w('s_staff_sign');
  String get ownerSign => w('s_owner_sign');
}

// ---------------------------------------------------------
// The slip itself (white paper, black text)
// ---------------------------------------------------------
class SlipPaper extends StatelessWidget {
  final SlipData s;
  final String lang; // language code: en, hi, mr, ...
  const SlipPaper({super.key, required this.s, required this.lang});

  @override
  Widget build(BuildContext context) {
    final t = _T(lang);
    const ink = Color(0xFF111111);
    const grey = Color(0xFF555555);

    Widget heading(String text) => Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 4),
          child: Text(text, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        );
    Widget line(String a, String b, {bool bold = false, Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2.5),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: Text(a, style: TextStyle(color: color))),
              const SizedBox(width: 12),
              Text(b,
                  style: TextStyle(
                      fontWeight: bold ? FontWeight.bold : FontWeight.normal, color: color)),
            ],
          ),
        );

    return Directionality(
      textDirection: t.w.direction,
      child: Container(
      width: 440,
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(26, 24, 26, 24),
      child: DefaultTextStyle(
        style: const TextStyle(fontSize: 13.5, color: ink, height: 1.35),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Image.asset(logoAsset, height: 26),
                const Spacer(),
                Text(t.month(s.month),
                    style: const TextStyle(fontSize: 13, color: grey)),
              ],
            ),
            const SizedBox(height: 10),
            Text(t.title(s.month),
                style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(s.name,
                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                      Text(
                        '${s.outlet}'
                        '${s.empcode.isEmpty ? '' : '  |  ${t.emp(s.empcode)}'}',
                        style: const TextStyle(color: grey),
                      ),
                    ],
                  ),
                ),
                if (s.photo != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: Image.memory(s.photo!, width: 72, height: 88, fit: BoxFit.cover),
                  ),
              ],
            ),
            const Divider(color: grey),

            heading(t.secDays),
            line(t.cameToWork, _d(s.daysWorked)),
            if (slipShowAbsent && s.machineDays != null && (s.changeReason ?? '').isNotEmpty)
              Text(t.machine(s.machineDays!, s.changeReason!),
                  style: const TextStyle(fontSize: 11.5, color: grey)),
            // absent dates only when switched on, and never when the days were changed by hand
            if (slipShowAbsent && s.absentDays.isNotEmpty && (s.changeReason ?? '').isEmpty) ...[
              line(t.absent(s.absentDays.length), ''),
              Text(t.absentDates(s.absentDays, s.month),
                  style: const TextStyle(fontSize: 12, color: Colors.red)),
            ],
            if (s.newJoiner)
              line(t.leaveNew, '+ 0')
            else if (s.isLocal)
              line(t.paidLeave(s.leaveAllowance), '+ ${_d(s.paidLeave)}'),
            line(t.counted, _d(s.countedDays), bold: true),
            if (s.isLocal && !s.newJoiner && s.leaveBalance != null)
              Text(t.leaveLeft(s.leaveBalance!),
                  style: const TextStyle(fontSize: 12, color: grey)),

            heading(t.secSalary),
            if (s.isSplit) ...[
              line(t.oldPart(s.oldDays, s.perDayOf(s.splitOld!), s.splitDate!),
                  _rs(s.perDayOf(s.splitOld!) * s.oldDays)),
              line(t.newPart(s.newDays, s.perDayOf(s.salary), s.splitDate!),
                  _rs(s.perDayOf(s.salary) * s.newDays)),
              line(t.totalSalary, _rs(s.earned), bold: true),
            ] else ...[
              if (s.daily)
                line(t.dailyWage, _rs(s.salary))
              else ...[
                line(t.monthly, _rs(s.salary)),
                line(t.oneDay(s.salary), _rs(s.perDay)),
              ],
              line(t.daysX(s.countedDays, s.perDay), _rs(s.earned), bold: true),
            ],

            heading(t.secBefore),
            Text(t.before(s.previousBalance)),

            heading(t.secTaken),
            if (s.payments.isEmpty)
              Text(t.noneTaken)
            else ...[
              for (final p in s.payments)
                line(
                  '${t.date(p.date)}  -  ${t.purpose(p.purpose)}'
                  '${p.note.trim().isEmpty ? '' : ' (${p.note.trim()})'}',
                  _rs(p.amount),
                ),
              line(t.totalTaken, _rs(s.taken), bold: true),
            ],

            if (s.adjustment != 0) ...[
              Padding(
                padding: const EdgeInsets.only(top: 14, bottom: 4),
                child: Text('5. ${t.adjLabel(s.adjustment > 0)}',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: s.adjustment > 0
                            ? const Color(0xFF2E7D32)
                            : const Color(0xFFC62828))),
              ),
              line(
                s.adjustmentNote.trim(),
                '${s.adjustment > 0 ? '+' : '−'} ${_rs(s.adjustment)}',
                bold: true,
                color: s.adjustment > 0 ? const Color(0xFF2E7D32) : const Color(0xFFC62828),
              ),
            ],

            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                border: Border.all(color: ink, width: 1.6),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t.finalTitle, style: const TextStyle(color: grey, fontSize: 12)),
                  const SizedBox(height: 4),
                  Text(t.result(s.closing),
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  Text(t.calc(s), style: const TextStyle(fontSize: 11, color: grey)),
                ],
              ),
            ),
            const SizedBox(height: 40),
            Row(
              children: [
                Expanded(
                  child: Text('${t.staffSign}: __________',
                      style: const TextStyle(fontSize: 11.5)),
                ),
                Text('${t.ownerSign}: __________', style: const TextStyle(fontSize: 11.5)),
              ],
            ),
          ],
        ),
      ),
    ),
    );
  }
}

// ---------------------------------------------------------
// Preview screen: choose language, then share / save / print
// ---------------------------------------------------------
class SlipPreviewPage extends StatefulWidget {
  final SlipData data;
  const SlipPreviewPage({super.key, required this.data});

  @override
  State<SlipPreviewPage> createState() => _SlipPreviewPageState();
}

class _SlipPreviewPageState extends State<SlipPreviewPage> {
  final _paperKey = GlobalKey();
  late String _lang = lastSlipLang ?? slipLocalLang;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    loadSlipPrefs().then((_) {
      if (mounted) setState(() {});
    });
  }

  Future<List<int>> _buildPdf() async {
    // Make sure the logo and photo are fully drawn before taking the picture.
    await precacheImage(AssetImage(logoAsset), context);
    if (widget.data.photo != null) {
      await precacheImage(MemoryImage(widget.data.photo!), context);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final boundary =
        _paperKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 3);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final png = bytes!.buffer.asUint8List();

    // One page, the exact size of the slip, so it reads well on a phone.
    const w = 420.0;
    final h = w * image.height / image.width;
    final doc = pw.Document();
    doc.addPage(pw.Page(
      pageFormat: PdfPageFormat(w, h),
      margin: pw.EdgeInsets.zero,
      build: (_) => pw.Image(pw.MemoryImage(png), fit: pw.BoxFit.contain),
    ));
    return doc.save();
  }

  String get _fileName {
    final n = widget.data.name.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_');
    final m = DateFormat('MMM_yyyy').format(widget.data.month);
    return 'Slip_${n}_${m}_${_lang.toUpperCase()}.pdf';
  }

  Future<void> _run(Future<void> Function(List<int> pdf) action) async {
    setState(() => _busy = true);
    try {
      final pdf = await _buildPdf();
      await action(pdf);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not make the PDF: $e')));
      }
    }
    if (mounted) setState(() => _busy = false);
  }

  /// Saves the slip PDF and opens WhatsApp for this staff member.
  /// Phone: WhatsApp share (choose the person). Windows: the file is shown in its
  /// folder and WhatsApp opens on their chat - drag the file into the chat.
  Future<void> _sendToStaff() async {
    final d = widget.data;
    var phone = d.phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (phone.length == 10 && Access.country == 'IN') phone = '91$phone';
    final first = d.name.split(' ').first;
    final msg = '$first, your salary slip for ${DateFormat('MMMM yyyy').format(d.month)} is attached. - ${Access.businessName.isEmpty ? 'UJRAT' : Access.businessName}';
    await _run((pdf) async {
      if (Platform.isWindows) {
        final dir = await slipFolder(d.month, d.outlet);
        final f = File('${dir.path}${Platform.pathSeparator}$_fileName');
        await f.writeAsBytes(pdf, flush: true);
        await Process.run('explorer', ['/select,', f.path]);
        if (phone.isNotEmpty) {
          final text = Uri.encodeComponent(msg);
          final ok = await launchUrl(Uri.parse('whatsapp://send?phone=$phone&text=$text'));
          if (!ok) await launchUrl(Uri.parse('https://wa.me/$phone?text=$text'), mode: LaunchMode.externalApplication);
        }
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (c) => AlertDialog(
              title: Text('Send to $first'),
              content: Text(phone.isEmpty
                  ? 'No phone number is saved for ${d.name}. The slip file is shown in its folder: send it from WhatsApp yourself.'
                  : 'WhatsApp is opening on ${d.name}\'s chat, and the slip file is shown in its folder.\n\n'
                      'Drag the file into the chat (or click the 📎 clip in WhatsApp and choose it), then press Send.'),
              actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
            ),
          );
        }
      } else {
        final dir = await getTemporaryDirectory();
        final f = File('${dir.path}/$_fileName');
        await f.writeAsBytes(pdf, flush: true);
        await SharePlus.instance.share(ShareParams(files: [XFile(f.path)], text: msg));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey.shade300,
      appBar: AppBar(
        title: const Text('Salary slip'),
        actions: [
          IconButton(
            tooltip: 'Print',
            icon: const Icon(Icons.print_outlined),
            onPressed: _busy
                ? null
                : () => _run((pdf) => Printing.layoutPdf(
                      name: _fileName,
                      onLayout: (_) async => Uint8List.fromList(pdf),
                    )),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy
            ? null
            : () => _run((pdf) =>
                Printing.sharePdf(bytes: Uint8List.fromList(pdf), filename: _fileName)),
        icon: _busy
            ? const SizedBox(
                width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.share_outlined),
        label: const Text('Save / Share PDF'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, children: [
              const Icon(Icons.translate, size: 20),
              const SizedBox(width: 8),
              DropdownButton<String>(
                value: _lang,
                items: [
                  for (final l in languages) DropdownMenuItem(value: l.code, child: Text(l.name)),
                ],
                onChanged: (v) => setState(() {
                  _lang = v ?? 'en';
                  lastSlipLang = _lang;
                }),
              ),
              const SizedBox(width: 24),
              const Text('Show absent days to staff', style: TextStyle(fontSize: 15)),
              const SizedBox(width: 6),
              Switch(
                value: slipShowAbsent,
                onChanged: (v) async {
                  await setSlipShowAbsent(v);
                  if (mounted) setState(() {});
                },
              ),
              const SizedBox(width: 16),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFF1FA855)),
                onPressed: _busy ? null : _sendToStaff,
                icon: const Icon(Icons.send_outlined, size: 20),
                label: Text('Send to ${widget.data.name.split(' ').first} on WhatsApp'),
              ),
            ]),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 96),
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: RepaintBoundary(
                    key: _paperKey,
                    child: SlipPaper(s: widget.data, lang: _lang),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}


// =========================================================
// Saving slips as PDF files while making salary
// Desktop\UJRAT Salary\November 2026\<Outlet>\<Name>_November 2026.pdf
// (phone: Downloads/UJRAT Salary/...). Old files of the same person are replaced.
// =========================================================
/// local = the business's slip language (Settings), en = English, both = local + English
enum SlipSaveMode { local, en, both }

/// Language(s) of the saved slip PDFs (remembered while the app is open).
SlipSaveMode slipSaveMode = SlipSaveMode.both;

/// Modes that make sense for this business (only English when the slip language is English).
List<SlipSaveMode> get slipSaveModes =>
    slipLocalLang == 'en' ? const [SlipSaveMode.en] : SlipSaveMode.values;

String slipSaveModeLabel(SlipSaveMode m) {
  final local = languageOf(slipLocalLang).name;
  if (slipLocalLang == 'en') return 'English';
  return switch (m) {
    SlipSaveMode.local => local,
    SlipSaveMode.en => 'English',
    SlipSaveMode.both => '$local + English',
  };
}

/// Draws the slip off-screen and turns it into a one-page PDF.
Future<Uint8List> renderSlipPdf(BuildContext context, SlipData data, String lang) async {
  final key = GlobalKey();
  final overlay = Overlay.of(context, rootOverlay: true);
  final entry = OverlayEntry(
    builder: (_) => Positioned(
      left: -20000,
      top: 0,
      child: Material(
        color: Colors.white,
        child: RepaintBoundary(key: key, child: SlipPaper(s: data, lang: lang)),
      ),
    ),
  );
  overlay.insert(entry);
  try {
    await precacheImage(AssetImage(logoAsset), context);
    if (data.photo != null && context.mounted) {
      await precacheImage(MemoryImage(data.photo!), context);
    }
    await WidgetsBinding.instance.endOfFrame;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await WidgetsBinding.instance.endOfFrame;
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 3);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final png = bytes!.buffer.asUint8List();
    const w = 420.0;
    final h = w * image.height / image.width;
    final doc = pw.Document();
    doc.addPage(pw.Page(
      pageFormat: PdfPageFormat(w, h),
      margin: pw.EdgeInsets.zero,
      build: (_) => pw.Image(pw.MemoryImage(png), fit: pw.BoxFit.contain),
    ));
    return doc.save();
  } finally {
    entry.remove();
  }
}

String _safe(String s) => s.replaceAll(RegExp(r'[\\/:*?"<>|]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

/// Folder where this month's slips of one outlet are saved.
Future<Directory> slipFolder(DateTime month, String outlet) async {
  final m = DateFormat('MMMM yyyy').format(month);
  Directory base;
  if (Platform.isWindows) {
    final up = Platform.environment['USERPROFILE'] ?? '';
    final candidates = ['$up\\Desktop', '$up\\OneDrive\\Desktop'];
    String? pick;
    for (final c in candidates) {
      if (File('$c\\UJRAT.lnk').existsSync()) pick = c;
    }
    pick ??= candidates.firstWhere((c) => Directory(c).existsSync(), orElse: () => candidates.first);
    base = Directory('$pick\\UJRAT Salary');
  } else if (Platform.isAndroid) {
    base = Directory('/storage/emulated/0/Download/UJRAT Salary');
    try {
      await base.create(recursive: true);
    } catch (_) {
      base = Directory('${(await getApplicationDocumentsDirectory()).path}/UJRAT Salary');
    }
  } else {
    base = Directory('${(await getApplicationDocumentsDirectory()).path}/UJRAT Salary');
  }
  final dir = Directory('${base.path}${Platform.pathSeparator}$m${Platform.pathSeparator}${_safe(outlet)}');
  await dir.create(recursive: true);
  return dir;
}

/// Saves the slip PDF(s) for one person, replacing any older ones. Returns the folder.
Future<Directory> saveSlipFiles(BuildContext context, SlipData data) async {
  await loadSlipPrefs();
  final dir = await slipFolder(data.month, data.outlet);
  final sep = Platform.pathSeparator;
  final stem = '${_safe(data.name)}_${DateFormat('MMMM yyyy').format(data.month)}';
  // Always replace: remove every older version of this person's slip for the month.
  for (final suffix in ['', '_Hindi', '_English', for (final l in languages) '_${l.code.toUpperCase()}']) {
    final f = File('${dir.path}$sep$stem$suffix.pdf');
    if (await f.exists()) await f.delete();
  }
  Future<void> write(String lang, String suffix) async {
    if (!context.mounted) return;
    final pdf = await renderSlipPdf(context, data, lang);
    await File('${dir.path}$sep$stem$suffix.pdf').writeAsBytes(pdf, flush: true);
  }

  final local = slipLocalLang;
  final mode = local == 'en' ? SlipSaveMode.en : slipSaveMode;
  switch (mode) {
    case SlipSaveMode.local:
      await write(local, '');
    case SlipSaveMode.en:
      await write('en', '');
    case SlipSaveMode.both:
      await write(local, '_${local == 'hi' ? 'Hindi' : local.toUpperCase()}');
      await write('en', '_English');
  }
  return dir;
}

/// Opens a folder in Windows Explorer (does nothing on the phone).
Future<void> openFolder(Directory dir) async {
  if (Platform.isWindows) await Process.run('explorer', [dir.path]);
}
