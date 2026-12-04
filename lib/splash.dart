import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';

import 'ui.dart';

// =========================================================
// Opening (about 5 seconds):
// large UJ appears -> the green arrow flows into the J -> UJ glides into the
// name -> ₹, A, T come out one by one -> the name rises, Wrapstick logo and
// tagline fade in. Tap anywhere to skip.
// =========================================================
class OpeningSplash extends StatefulWidget {
  final VoidCallback onDone;
  const OpeningSplash({super.key, required this.onDone});

  @override
  State<OpeningSplash> createState() => _OpeningSplashState();
}

class _OpeningSplashState extends State<OpeningSplash> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 5000));
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed) _finish();
    });
    _c.forward();
  }

  void _finish() {
    if (_finished) return;
    _finished = true;
    widget.onDone();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  /// 0..1 progress of the part of the animation between [from] and [to] milliseconds.
  double _p(int from, int to, [Curve curve = Curves.easeInOut]) {
    final t = _c.value * 5000;
    if (t <= from) return 0;
    if (t >= to) return 1;
    return curve.transform((t - from) / (to - from));
  }

  Widget _letter(String asset, double width, int from) {
    final p = _p(from, from + 500, Curves.easeOutCubic);
    return Opacity(
      opacity: p,
      child: Transform.translate(
        offset: Offset(-24 * (1 - p), 0),
        child: Image.asset(asset, width: width, height: 55, fit: BoxFit.contain),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kSplash,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _finish,
        child: Center(
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) {
              // big UJ icon
              final appear = _p(80, 700, Curves.easeOutCubic);
              final morph = _p(1650, 2350);
              final iconOpacity = (appear * (1 - _p(1650, 2250, Curves.easeIn))).clamp(0.0, 1.0);
              final iconScale = (0.85 + 0.15 * appear) * (1 - 0.32 * morph);
              final iconDx = -88 * morph, iconDy = -18 * morph;
              // the arrow flowing into the J
              final tail = _p(850, 1550);
              final headMove = _p(1050, 1550);
              final headFade = _p(1300, 1600, Curves.easeIn);
              // white "UJ" of the name
              final ujOpacity = _p(1730, 2280, Curves.easeOut);
              final ujScale = 1.46 - 0.46 * morph;
              // name rises, logo and tagline
              final rise = _p(3100, 3800);
              final logo = _p(3250, 4050, Curves.easeOutCubic);
              final tag = _p(3700, 4300, Curves.easeOut);

              return Column(mainAxisSize: MainAxisSize.min, children: [
                Transform.translate(
                  offset: Offset(0, -34 * rise),
                  child: SizedBox(
                    width: 320,
                    height: 200,
                    child: Stack(clipBehavior: Clip.none, children: [
                      Positioned(
                        left: 50,
                        top: -10,
                        width: 220,
                        height: 220,
                        child: Opacity(
                          opacity: iconOpacity,
                          child: Transform.translate(
                            offset: Offset(iconDx, iconDy),
                            child: Transform.scale(
                              scale: iconScale,
                              alignment: Alignment.topLeft,
                              origin: const Offset(106, 129),
                              child: CustomPaint(
                                size: const Size(220, 220),
                                painter: _UjPainter(tail: tail, headMove: headMove, headFade: headFade),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 20,
                        top: 73,
                        width: 280,
                        height: 55,
                        child: Row(children: [
                          Opacity(
                            opacity: ujOpacity,
                            child: Transform.translate(
                              offset: Offset(88 * (1 - morph), 18 * (1 - morph)),
                              child: Transform.scale(
                                scale: ujScale,
                                child: Image.asset('assets/splash_uj.png', width: 95, height: 55, fit: BoxFit.contain),
                              ),
                            ),
                          ),
                          _letter('assets/splash_r.png', 44, 2200),
                          _letter('assets/splash_a.png', 57, 2400),
                          _letter('assets/splash_t.png', 84, 2600),
                        ]),
                      ),
                    ]),
                  ),
                ),
                Opacity(
                  opacity: logo,
                  child: Transform.translate(
                    offset: Offset(0, 16 * (1 - logo) - 10),
                    child: Column(children: [
                      const Text('BY', style: TextStyle(color: kHeaderSub, fontSize: 13, letterSpacing: 3)),
                      const SizedBox(height: 8),
                      Image.asset('assets/wrapstick_logo_light.png', width: 170),
                    ]),
                  ),
                ),
                const SizedBox(height: 22),
                Opacity(
                  opacity: tag,
                  child: const Text('स्टाफ और सैलरी · Staff & salary',
                      style: TextStyle(color: kHeaderSub, fontSize: 16)),
                ),
                const SizedBox(height: 36),
                Opacity(
                  opacity: tag,
                  child: const Text('Tap to open', style: TextStyle(color: Color(0xFF8FB5AD), fontSize: 13.5)),
                ),
              ]);
            },
          ),
        ),
      ),
    );
  }
}

/// The UJ app icon drawn as separate pieces (white U, white J, green arrow),
/// in the icon's own 512 x 512 grid, so the arrow can move on its own.
class _UjPainter extends CustomPainter {
  final double tail; // 0..1: how much of the arrow's curve has flowed away
  final double headMove; // 0..1: arrow head sinking into the J
  final double headFade; // 0..1: arrow head disappearing
  _UjPainter({required this.tail, required this.headMove, required this.headFade});

  static const _green = Color(0xFF34E39A);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 512, size.height / 512);

    // green arrow curve: it leaves from the U side first
    if (tail < 1) {
      final arc = Path()
        ..moveTo(237, 240)
        ..lineTo(237, 180)
        ..arcToPoint(const Offset(373, 180), radius: const Radius.circular(68), clockwise: true)
        ..lineTo(373, 200);
      final paint = Paint()
        ..color = _green
        ..style = PaintingStyle.stroke
        ..strokeWidth = 56
        ..strokeCap = StrokeCap.butt;
      final metrics = arc.computeMetrics().toList();
      var total = 0.0;
      for (final PathMetric m in metrics) {
        total += m.length;
      }
      var start = total * tail;
      for (final PathMetric m in metrics) {
        if (start >= m.length) {
          start -= m.length;
          continue;
        }
        canvas.drawPath(m.extractPath(start, m.length), paint);
        start = 0;
      }
    }

    final white = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 56
      ..strokeCap = StrokeCap.round;
    final u = Path()
      ..moveTo(112, 190)
      ..lineTo(112, 265)
      ..arcToPoint(const Offset(237, 265), radius: const Radius.circular(62.5), clockwise: false)
      ..lineTo(237, 240);
    canvas.drawPath(u, white);
    final j = Path()
      ..moveTo(380, 295)
      ..lineTo(380, 350)
      ..arcToPoint(const Offset(285, 392), radius: const Radius.circular(57), clockwise: true);
    canvas.drawPath(j, white);

    // arrow head: sinks into the top of the J and fades
    final o = (1 - headFade).clamp(0.0, 1.0);
    if (o > 0) {
      canvas.save();
      canvas.translate(378, 230 + 70 * headMove);
      final s = 1 - 0.4 * headMove;
      canvas.scale(s, s);
      canvas.translate(-378, -230);
      final head = Path()
        ..moveTo(338, 200)
        ..lineTo(418, 200)
        ..lineTo(378, 254)
        ..close();
      final c = _green.withValues(alpha: o);
      canvas.drawPath(head, Paint()..color = c);
      canvas.drawPath(
          head,
          Paint()
            ..color = c
            ..style = PaintingStyle.stroke
            ..strokeWidth = 8
            ..strokeJoin = StrokeJoin.round);
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_UjPainter old) => old.tail != tail || old.headMove != headMove || old.headFade != headFade;
}
