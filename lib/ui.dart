import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'config.dart';

// =========================================================
// UJRAT look: warm cream background, deep teal bars, bigger text
// (easy to read with +1 reading glasses). Same family as DayClose / Restockk.
// =========================================================
const kBg = Color(0xFFF3EFE6); // page background (warm cream)
const kCard = Color(0xFFFFFDF8); // cards
const kLine = Color(0xFFDDD5C4); // card borders
const kRowLine = Color(0xFFEAE3D5); // lines between rows
const kSoft = Color(0xFFF6F1E6); // soft fill
const kInk = Color(0xFF1F2B27); // main text
const kInk2 = Color(0xFF2A3631);
const kMuted = Color(0xFF45514C); // grey text (dark enough to read)
const kHeader = Color(0xFF13534E); // top bars
const kHeaderChip = Color(0xFF0E443F);
const kHeaderSub = Color(0xFFCFE6E0);
const kSplash = Color(0xFF0F3E3A);
const kTeal = Color(0xFF0F766E);
const kTealD = Color(0xFF0F5F58);
const kTealL = Color(0xFFDDEFEA);
const kMint = Color(0xFFD9F2EC);
const kPurple = Color(0xFF5B3FA8); // money given
const kPurpleL = Color(0xFFEFEAFB);
const kBlue = Color(0xFF23408E);
const kBlueL = Color(0xFFE5ECFB);
const kBrown = Color(0xFF7A5A00);
const kNote = Color(0xFFFFF6DB);
const kNoteT = Color(0xFF5C4700);
const kWarn = Color(0xFF8A3A00);
const kWarnL = Color(0xFFFDE7D3);

ThemeData ujratTheme() {
  final cs = ColorScheme.fromSeed(seedColor: kTeal, brightness: Brightness.light).copyWith(
    primary: kTeal,
    onPrimary: Colors.white,
    surface: kCard,
    onSurface: kInk,
    surfaceTint: Colors.transparent,
  );
  final r12 = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  const base = TextTheme(
    bodyLarge: TextStyle(fontSize: 17, color: kInk),
    bodyMedium: TextStyle(fontSize: 15.5, color: kInk),
    bodySmall: TextStyle(fontSize: 13.5, color: kMuted),
    titleLarge: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: kInk),
    titleMedium: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: kInk),
    titleSmall: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kInk),
    labelLarge: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: cs,
    scaffoldBackgroundColor: kBg,
    textTheme: base,
    appBarTheme: const AppBarTheme(
      backgroundColor: kHeader,
      foregroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleTextStyle: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700),
    ),
    cardTheme: CardThemeData(
      color: kCard,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: kLine)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: kTeal,
        foregroundColor: Colors.white,
        shape: r12,
        minimumSize: const Size(64, 50),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: kInk,
        backgroundColor: kCard,
        side: const BorderSide(color: kLine, width: 1.5),
        shape: r12,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15.5),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: kTealD,
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15.5),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: kCard,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kLine)),
      enabledBorder:
          OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kLine)),
      focusedBorder:
          OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kTeal, width: 1.8)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      labelStyle: const TextStyle(fontSize: 15.5, color: kMuted),
      hintStyle: const TextStyle(fontSize: 15.5, color: kMuted),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: kCard,
      indicatorColor: kTealL,
      surfaceTintColor: Colors.transparent,
      height: 70,
      labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
          fontSize: 13.5,
          fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w600,
          color: s.contains(WidgetState.selected) ? kTealD : kMuted)),
      iconTheme: WidgetStateProperty.resolveWith(
          (s) => IconThemeData(size: 25, color: s.contains(WidgetState.selected) ? kTealD : kMuted)),
    ),
    navigationRailTheme: const NavigationRailThemeData(
      backgroundColor: kCard,
      indicatorColor: kTealL,
      selectedLabelTextStyle: TextStyle(color: kTealD, fontWeight: FontWeight.w700, fontSize: 14),
      unselectedLabelTextStyle: TextStyle(color: kMuted, fontSize: 14, fontWeight: FontWeight.w600),
      selectedIconTheme: IconThemeData(color: kTealD, size: 26),
      unselectedIconTheme: IconThemeData(color: kMuted, size: 26),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: kCard,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: kCard,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: kInk,
      contentTextStyle: const TextStyle(fontSize: 15.5, color: Colors.white),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    dividerTheme: const DividerThemeData(color: kRowLine, space: 1, thickness: 1),
    listTileTheme: const ListTileThemeData(
      titleTextStyle: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: kInk),
      subtitleTextStyle: TextStyle(fontSize: 14, color: kMuted),
    ),
  );
}

// ---------------------------------------------------------------- numbers and dates
final inrFmt = NumberFormat.decimalPattern('en_IN');
final dbDate = DateFormat('yyyy-MM-dd');
final monthName = DateFormat('MMMM yyyy');
final dayMonth = DateFormat('d MMM');

double toNum(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

/// ₹12,500 (always positive; the caller shows + or −)
String money(double v) {
  final a = v.abs();
  if (a == a.roundToDouble()) return '$cur${inrFmt.format(a.round())}';
  return '$cur${NumberFormat('#,##,##0.00', 'en_IN').format(a)}';
}

String daysText(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

DateTime monthOf(dynamic v) {
  final d = DateTime.tryParse('${v ?? ''}') ?? DateTime(1900);
  return DateTime(d.year, d.month);
}

String initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return parts.first[0].toUpperCase();
  return (parts.first[0] + parts.last[0]).toUpperCase();
}

// ---------------------------------------------------------------- small widgets
void snack(BuildContext context, String msg, {int seconds = 4}) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  m.hideCurrentSnackBar();
  m.showSnackBar(SnackBar(content: Text(msg), duration: Duration(seconds: seconds)));
}

Future<bool> askYesNo(BuildContext context, String title, String text, {String yes = 'Yes', String no = 'Cancel'}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
      content: Text(text, style: const TextStyle(fontSize: 16)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(no)),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(yes)),
      ],
    ),
  );
  return r == true;
}

/// White rounded box with a thin border.
class Box extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color color;
  final Color border;
  final double radius;
  final VoidCallback? onTap;
  const Box({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.color = kCard,
    this.border = kLine,
    this.radius = 16,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
      side: border == Colors.transparent ? BorderSide.none : BorderSide(color: border),
    );
    return Material(
      color: color,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? Padding(padding: padding, child: child)
          : InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
    );
  }
}

/// Small grey heading above a group.
class Heading extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const Heading(this.text, {super.key, this.trailing});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
        child: Row(children: [
          Expanded(
            child: Text(text, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: kMuted)),
          ),
          if (trailing != null) trailing!,
        ]),
      );
}

/// Coloured message strip.
class Strip extends StatelessWidget {
  final String text;
  final Color bg;
  final Color fg;
  final IconData? icon;
  final Widget? action;
  const Strip(this.text, {super.key, this.bg = kNote, this.fg = kNoteT, this.icon, this.action});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
        child: LayoutBuilder(builder: (context, c) {
          final words = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (icon != null) ...[Icon(icon, color: fg, size: 21), const SizedBox(width: 10)],
            Expanded(child: Text(text, style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w500))),
          ]);
          if (action == null) return words;
          // phone: button under the text, so the text keeps the full width
          if (c.maxWidth < 520) {
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              words,
              Align(alignment: Alignment.centerRight, child: action!),
            ]);
          }
          return Row(children: [Expanded(child: words), const SizedBox(width: 8), action!]);
        }),
      );
}

/// Button label that never breaks into two lines (shrinks a little instead).
class OneLine extends StatelessWidget {
  final String text;
  const OneLine(this.text, {super.key});
  @override
  Widget build(BuildContext context) =>
      FittedBox(fit: BoxFit.scaleDown, child: Text(text, maxLines: 1, softWrap: false));
}

/// Rounded chip button (selected = filled).
class Pill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final Color color;
  const Pill(this.label, {super.key, this.selected = false, this.onTap, this.color = kTeal});
  @override
  Widget build(BuildContext context) => Material(
        color: selected ? color : kCard,
        shape: StadiumBorder(side: BorderSide(color: selected ? color : kLine)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 38),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            child: Text(label,
                style: TextStyle(
                    fontSize: 14.5, fontWeight: FontWeight.w600, color: selected ? Colors.white : kInk2)),
          ),
        ),
      );
}

/// Small status label.
class Tag extends StatelessWidget {
  final String text;
  final Color bg;
  final Color fg;
  const Tag(this.text, {super.key, required this.bg, required this.fg});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
        child: Text(text, style: TextStyle(color: fg, fontSize: 13, fontWeight: FontWeight.w700)),
      );
}

/// The little ✎ button next to every money figure.
class EditPen extends StatelessWidget {
  final VoidCallback onTap;
  final String tooltip;
  const EditPen({super.key, required this.onTap, this.tooltip = 'Change'});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Material(
          color: kSoft,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9), side: const BorderSide(color: kLine)),
          child: InkWell(
            borderRadius: BorderRadius.circular(9),
            onTap: onTap,
            child: Tooltip(
              message: tooltip,
              child: const SizedBox(width: 36, height: 34, child: Icon(Icons.edit_outlined, size: 18, color: kInk2)),
            ),
          ),
        ),
      );
}

/// Label on the left, value on the right, optional ✎.
class MoneyRow extends StatelessWidget {
  final String label;
  final String value;
  final Color valueColor;
  final VoidCallback? onEdit;
  final bool bold;
  final bool top;
  const MoneyRow(this.label, this.value,
      {super.key, this.valueColor = kInk, this.onEdit, this.bold = true, this.top = true});
  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(border: top ? const Border(top: BorderSide(color: kRowLine)) : null),
        padding: EdgeInsets.fromLTRB(14, onEdit == null ? 11 : 4, onEdit == null ? 14 : 6, onEdit == null ? 11 : 4),
        child: Row(children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 15.5, color: kMuted))),
          Text(value,
              style: TextStyle(
                  fontSize: 16, fontWeight: bold ? FontWeight.w700 : FontWeight.w500, color: valueColor)),
          if (onEdit != null) EditPen(onTap: onEdit!),
        ]),
      );
}

/// Round initials (used when there is no photo).
class Initials extends StatelessWidget {
  final String name;
  final double size;
  final Color bg;
  final Color fg;
  const Initials(this.name, {super.key, this.size = 44, this.bg = kTealL, this.fg = kTealD});
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
        child: Text(initials(name),
            style: TextStyle(color: fg, fontWeight: FontWeight.w800, fontSize: size * 0.36)),
      );
}

/// Content of a page: never wider than a phone-like column on big screens.
class PageWidth extends StatelessWidget {
  final Widget child;
  final double max;
  const PageWidth({super.key, required this.child, this.max = 760});
  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(constraints: BoxConstraints(maxWidth: max), child: child),
      );
}

/// Bottom sheet with a title and a body.
Future<T?> openSheet<T>(BuildContext context, {required String title, String? note, required Widget Function(BuildContext) body}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (c) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: kInk)),
            if (note != null) ...[
              const SizedBox(height: 4),
              Text(note, style: const TextStyle(fontSize: 15, color: kMuted)),
            ],
            const SizedBox(height: 14),
            body(c),
          ],
        ),
      ),
    ),
  );
}
