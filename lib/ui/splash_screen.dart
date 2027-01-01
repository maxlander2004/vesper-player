import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../core/splash/splash_context.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({
    super.key,
    required this.onDone,
    this.forcedTimeOfDay,
    this.forcedEvent,
    this.preview = false,
  });

  final VoidCallback onDone;
  final SplashTimeOfDay? forcedTimeOfDay;
  final SplashEvent? forcedEvent;
  final bool preview;

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  late final AnimationController _main;
  late final AnimationController _fade;
  late final Animation<double> _logoOpacity;
  late final Animation<Offset> _logoSlide;
  late final Animation<double> _orb;
  late final Animation<double> _fadeOut;

  SplashContext? _ctx;
  SplashScene? _scene;
  bool _skipped = false;
  Timer? _safety;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final cc = widget.forcedTimeOfDay == null ? deviceCountryCode() : null;
    final tod = widget.forcedTimeOfDay ?? splashTimeOfDay(now);
    final ev = widget.forcedEvent ?? resolveSplashEvent(now, cc);
    final greetingEvent = (ev == SplashEvent.easter && !isEasterWeekIn(now))
        ? SplashEvent.none
        : ev;
    _ctx = SplashContext(
      timeOfDay: tod,
      event: ev,
      greeting: splashGreeting(tod, greetingEvent),
      subtitle: splashSubtitle(tod, ev),
    );
    _scene = splashSceneFor(ev, timeOfDay: tod);

    final reduceMotion = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion;
    // Battery saver is not directly exposed by Flutter; reduced motion covers it.
    final useShort = reduceMotion;

    _main = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: useShort ? 800 : 3200),
    );
    _fade = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 450),
    );
    _logoOpacity = CurvedAnimation(
      parent: _main,
      curve: const Interval(0.35, 0.75, curve: Curves.easeOut),
    );
    _logoSlide = Tween<Offset>(
      begin: const Offset(0, 0.08),
      end: Offset.zero,
    ).animate(CurvedAnimation(
      parent: _main,
      curve: const Interval(0.35, 0.75, curve: Curves.easeOutBack),
    ));
    _orb = CurvedAnimation(
      parent: _main,
      curve: const Interval(0.0, 0.45, curve: Curves.easeInOut),
    );
    _fadeOut = CurvedAnimation(parent: _fade, curve: Curves.easeIn);

    _main.addStatusListener((s) {
      if (s == AnimationStatus.completed && !_skipped) {
        _startFadeOut();
      }
    });
    _main.forward();
    _safety = Timer(const Duration(seconds: 4), () {
      if (mounted && !_skipped) _skip();
    });
  }

  void _startFadeOut() {
    if (_skipped) return;
    _skipped = true;
    _safety?.cancel();
    _fade.forward().whenComplete(() {
      if (mounted) widget.onDone();
    });
  }

  void _skip() {
    if (_skipped) return;
    _skipped = true;
    _safety?.cancel();
    _main.stop();
    _fade.forward().whenComplete(() {
      if (mounted) widget.onDone();
    });
  }

  @override
  void dispose() {
    _safety?.cancel();
    _main.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctx = _ctx!;
    final scene = _scene!;
    final size = MediaQuery.of(context).size;

    return GestureDetector(
      onTap: _skip,
      child: AnimatedBuilder(
        animation: Listenable.merge([_main, _fade]),
        builder: (context, _) {
          final fadeOut = _fadeOut.value;
          return Opacity(
            opacity: (1.0 - fadeOut).clamp(0.0, 1.0),
            child: Container(
              width: size.width,
              height: size.height,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: scene.background,
                ),
              ),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _ScenePainter(
                        progress: _main.value,
                        event: ctx.event,
                        scene: scene,
                      ),
                    ),
                  ),
                  // Orb arc (kept subtle for all scenes)
                  Positioned(
                    left: size.width * (0.1 + 0.7 * _orb.value),
                    top: size.height * (0.5 - 0.35 * sin(_orb.value * pi)),
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: scene.accent.withValues(alpha: 0.6),
                            blurRadius: 18,
                            spreadRadius: 4,
                          ),
                        ],
                        color: scene.accent,
                      ),
                    ),
                  ),
                  Center(
                    child: SlideTransition(
                      position: _logoSlide,
                      child: FadeTransition(
                        opacity: _logoOpacity,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Image.asset(
                              'assets/icon/vesper_icon.png',
                              width: 96,
                              height: 96,
                            ),
                            const SizedBox(height: 16),
                            const Text(
                              'Vesper',
                              style: TextStyle(
                                fontSize: 34,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                                letterSpacing: -0.5,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              ctx.greeting,
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w600,
                                color: scene.accent,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              ctx.subtitle,
                              style: const TextStyle(
                                fontSize: 14,
                                color: Colors.white70,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const Positioned(
                    bottom: 24,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Text(
                        'TAP TO SKIP',
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.white38,
                          letterSpacing: 2,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ScenePainter extends CustomPainter {
  _ScenePainter({
    required this.progress,
    required this.event,
    required this.scene,
  });

  final double progress;
  final SplashEvent event;
  final SplashScene scene;

  @override
  void paint(Canvas canvas, Size size) {
    final accent = scene.accent;
    switch (event) {
      case SplashEvent.christmas:
        _paintSnow(canvas, size, count: 60, speed: 0.35);
        _paintPineTrees(canvas, size);
        _paintCabin(canvas, size);
        _paintStar(canvas, size, progress);
        _paintLights(canvas, size, progress);
        break;
      case SplashEvent.newYear:
        _paintSnow(canvas, size, count: 40, speed: 0.25);
        _paintGround(canvas, size);
        _paintCabin(canvas, size);
        _paintLights(canvas, size, progress);
        _paintFireworks(canvas, size, progress);
        _paintConfetti(canvas, size, progress);
        break;
      case SplashEvent.valentine:
        _paintGlow(canvas, size, accent);
        _paintHearts(canvas, size, progress);
        break;
      case SplashEvent.easter:
        _paintSunrise(canvas, size, accent);
        _paintFlowers(canvas, size, progress);
        _paintPetals(canvas, size, progress);
        break;
      case SplashEvent.summer:
        _paintSun(canvas, size, accent, progress);
        _paintWaves(canvas, size, progress);
        _paintPalmLeaves(canvas, size);
        break;
      case SplashEvent.halloween:
        _paintPumpkins(canvas, size, progress);
        _paintGhost(canvas, size, progress);
        _paintBat(canvas, size, progress);
        break;
      case SplashEvent.autumn:
        _paintLeaves(canvas, size, progress);
        break;
      case SplashEvent.usIndependence:
      case SplashEvent.nigeriaIndependence:
      case SplashEvent.jamaicaIndependence:
      case SplashEvent.indiaIndependence:
        _paintFlag(canvas, size, event, progress);
        _paintConfetti(canvas, size, progress, colors: const [Colors.red, Colors.white, Colors.blue]);
        break;
      case SplashEvent.none:
        _paintDots(canvas, size, progress, accent);
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _ScenePainter old) =>
      old.progress != progress || old.event != event;

  // ---- helpers ----

  void _paintDots(Canvas canvas, Size size, double progress, Color color) {
    final rng = Random(42);
    for (var i = 0; i < 18; i++) {
      final x = rng.nextDouble() * size.width;
      final baseY = rng.nextDouble() * size.height;
      final y = (baseY + progress * 60) % size.height;
      final r = 1.5 + rng.nextDouble() * 2.5;
      final paint = Paint()..color = color.withValues(alpha: 0.35);
      canvas.drawCircle(Offset(x, y), r, paint);
    }
  }

  void _paintSnow(Canvas canvas, Size size, {int count = 60, double speed = 0.35}) {
    final rng = Random(7);
    for (var i = 0; i < count; i++) {
      final x = rng.nextDouble() * size.width;
      final baseY = rng.nextDouble() * size.height;
      final drift = sin(progress * 2 * pi + i) * 12;
      final y = (baseY + progress * size.height * speed) % size.height;
      final r = 1.0 + rng.nextDouble() * 2.2;
      final paint = Paint()..color = Colors.white.withValues(alpha: 0.55 + rng.nextDouble() * 0.35);
      canvas.drawCircle(Offset(x + drift, y), r, paint);
    }
  }

  void _paintPineTrees(Canvas canvas, Size size) {
    const count = 7;
    final base = size.height * 0.82;
    for (var i = 0; i < count; i++) {
      final x = (i + 0.5) / count * size.width;
      final h = size.height * (0.18 + (i % 3) * 0.05);
      final w = size.width / count * 0.85;
      final paint = Paint()
        ..color = i.isEven ? const Color(0xFF0F5138) : const Color(0xFF0B3D2E);
      // Three overlapping tiers, widest at the bottom.
      for (var tier = 0; tier < 3; tier++) {
        final top = base - h + tier * h * 0.22;
        final bottom = base - h * 0.44 + tier * h * 0.22;
        final half = w * (0.28 + tier * 0.11);
        canvas.drawPath(
          Path()
            ..moveTo(x, top)
            ..lineTo(x - half, bottom)
            ..lineTo(x + half, bottom)
            ..close(),
          paint,
        );
      }
    }
    _paintGround(canvas, size);
  }

  void _paintGround(Canvas canvas, Size size) {
    canvas.drawRect(
      Rect.fromLTWH(0, size.height * 0.82, size.width, size.height * 0.18),
      Paint()..color = const Color(0xFF061A1F),
    );
  }

  void _paintCabin(Canvas canvas, Size size) {
    final cx = size.width * 0.5;
    final base = size.height * 0.82;
    final w = size.width * 0.16;
    final h = size.height * 0.12;
    // body
    canvas.drawRect(
      Rect.fromLTWH(cx - w / 2, base - h, w, h),
      Paint()..color = const Color(0xFF3B2416),
    );
    // roof
    final roof = Path()
      ..moveTo(cx - w / 2 - 6, base - h)
      ..lineTo(cx, base - h - h * 0.7)
      ..lineTo(cx + w / 2 + 6, base - h)
      ..close();
    canvas.drawPath(roof, Paint()..color = const Color(0xFF2A160C));
    // window glow
    final win = Rect.fromLTWH(cx - w * 0.22, base - h * 0.62, w * 0.44, h * 0.44);
    canvas.drawRRect(RRect.fromRectAndRadius(win, const Radius.circular(4)), Paint()..color = const Color(0xFFFFB347));
    canvas.drawRRect(RRect.fromRectAndRadius(win, const Radius.circular(4)), Paint()..color = const Color(0xFFFFD700).withValues(alpha: 0.35)..style = PaintingStyle.stroke..strokeWidth = 6);
    // door
    canvas.drawRect(
      Rect.fromLTWH(cx - w * 0.08, base - h * 0.45, w * 0.16, h * 0.45),
      Paint()..color = const Color(0xFF1A0D06),
    );
  }

  void _paintStar(Canvas canvas, Size size, double progress) {
    final tw = 0.7 + 0.3 * sin(progress * 2 * pi * 2);
    _drawStar(canvas, Offset(size.width * 0.5, size.height * 0.12), size.width * 0.05 * tw, const Color(0xFFFFD700));
  }

  void _paintLights(Canvas canvas, Size size, double progress) {
    final rng = Random(99);
    final colors = [Colors.red, Colors.green, const Color(0xFFFFD700), Colors.red, Colors.green];
    for (var i = 0; i < 14; i++) {
      final x = rng.nextDouble() * size.width;
      final y = size.height * (0.55 + rng.nextDouble() * 0.2);
      final c = colors[i % colors.length];
      final blink = (sin(progress * 2 * pi * 3 + i) > 0) ? 1.0 : 0.4;
      canvas.drawCircle(Offset(x, y), 3, Paint()..color = c.withValues(alpha: blink));
      canvas.drawCircle(Offset(x, y), 6, Paint()..color = c.withValues(alpha: 0.25 * blink)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
    }
  }

  void _drawStar(Canvas canvas, Offset c, double r, Color color) {
    final path = Path();
    for (var i = 0; i < 10; i++) {
      final angle = (i * pi / 5) - pi / 2;
      final radius = i.isEven ? r : r * 0.45;
      final p = Offset(c.dx + cos(angle) * radius, c.dy + sin(angle) * radius);
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    path.close();
    canvas.drawPath(path, Paint()..color = color);
    canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.4)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12)..style = PaintingStyle.fill);
  }

  void _paintFireworks(Canvas canvas, Size size, double progress) {
    final rng = Random(123);
    for (var b = 0; b < 5; b++) {
      final t = ((progress + b * 0.2) % 1.0);
      final cx = size.width * (0.15 + rng.nextDouble() * 0.7);
      final cy = size.height * (0.15 + rng.nextDouble() * 0.35);
      final burst = t;
      final radius = burst * size.width * 0.18;
      final fade = (1.0 - burst).clamp(0.0, 1.0);
      final color = [Colors.red, Colors.blue, Colors.green, Colors.amber, Colors.pink][b % 5];
      for (var i = 0; i < 16; i++) {
        final ang = i * 2 * pi / 16;
        final p = Offset(cx + cos(ang) * radius, cy + sin(ang) * radius);
        canvas.drawCircle(p, 2.5, Paint()..color = color.withValues(alpha: fade * 0.9));
      }
      // center flash
      if (burst < 0.2) {
        canvas.drawCircle(Offset(cx, cy), 6, Paint()..color = Colors.white.withValues(alpha: 1 - burst * 5));
      }
    }
  }

  void _paintConfetti(Canvas canvas, Size size, double progress, {List<Color>? colors}) {
    final cols = colors ?? [Colors.amber, Colors.white, const Color(0xFFFFD700), Colors.orange];
    final rng = Random(321);
    for (var i = 0; i < 40; i++) {
      final x = rng.nextDouble() * size.width;
      final baseY = rng.nextDouble() * size.height;
      final y = (baseY + progress * (40 + rng.nextDouble() * 60)) % size.height;
      final r = rng.nextDouble() * pi;
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(r);
      final paint = Paint()..color = cols[i % cols.length].withValues(alpha: 0.8);
      canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: 6, height: 3), paint);
      canvas.restore();
    }
  }

  void _paintGlow(Canvas canvas, Size size, Color accent) {
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [accent.withValues(alpha: 0.35), Colors.transparent],
      ).createShader(Rect.fromCircle(center: Offset(size.width * 0.5, size.height * 0.45), radius: size.width * 0.6));
    canvas.drawCircle(Offset(size.width * 0.5, size.height * 0.45), size.width * 0.6, paint);
  }

  void _paintHearts(Canvas canvas, Size size, double progress) {
    final rng = Random(77);
    for (var i = 0; i < 18; i++) {
      final x = rng.nextDouble() * size.width;
      final baseY = size.height - (rng.nextDouble() * size.height * 0.3);
      final y = (baseY - progress * (60 + rng.nextDouble() * 80) + size.height) % size.height;
      final s = 10.0 + rng.nextDouble() * 14;
      final color = (i % 2 == 0) ? const Color(0xFFFF6B9D) : Colors.redAccent;
      _drawHeart(canvas, Offset(x, y), s, color.withValues(alpha: 0.75));
    }
  }

  void _drawHeart(Canvas canvas, Offset c, double s, Color color) {
    final path = Path();
    path.moveTo(c.dx, c.dy + s * 0.3);
    path.cubicTo(c.dx - s, c.dy - s * 0.6, c.dx - s * 0.5, c.dy - s * 1.4, c.dx, c.dy - s * 0.4);
    path.cubicTo(c.dx + s * 0.5, c.dy - s * 1.4, c.dx + s, c.dy - s * 0.6, c.dx, c.dy + s * 0.3);
    path.close();
    canvas.drawPath(path, Paint()..color = color);
  }

  void _paintSunrise(Canvas canvas, Size size, Color accent) {
    // gentle sun arc at top
    final sunY = size.height * 0.18 + sin(progress * pi) * 8;
    canvas.drawCircle(Offset(size.width * 0.5, sunY), 40, Paint()..color = const Color(0xFFFFE4B5).withValues(alpha: 0.9));
    canvas.drawCircle(Offset(size.width * 0.5, sunY), 60, Paint()..color = const Color(0xFFFFDAB9).withValues(alpha: 0.25)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 20));
    // horizon glow
    final rect = Rect.fromLTWH(0, size.height * 0.4, size.width, size.height * 0.6);
    canvas.drawRect(rect, Paint()..shader = LinearGradient(colors: [accent.withValues(alpha: 0.15), Colors.transparent], begin: Alignment.topCenter, end: Alignment.bottomCenter).createShader(rect));
  }

  void _paintFlowers(Canvas canvas, Size size, double progress) {
    final rng = Random(55);
    final colors = [const Color(0xFFFFB7C5), const Color(0xFFB5EAD7), const Color(0xFFFFDAC1), const Color(0xFFE2F0CB), Colors.white];
    for (var i = 0; i < 16; i++) {
      final x = rng.nextDouble() * size.width;
      final y = size.height * (0.45 + rng.nextDouble() * 0.4);
      final c = colors[i % colors.length];
      // petals
      for (var p = 0; p < 5; p++) {
        final ang = p * 2 * pi / 5;
        canvas.drawCircle(Offset(x + cos(ang) * 6, y + sin(ang) * 6), 5, Paint()..color = c.withValues(alpha: 0.85));
      }
      canvas.drawCircle(Offset(x, y), 4, Paint()..color = const Color(0xFFFFD700));
    }
  }

  void _paintPetals(Canvas canvas, Size size, double progress) {
    final rng = Random(777);
    for (var i = 0; i < 24; i++) {
      final x = rng.nextDouble() * size.width;
      final baseY = rng.nextDouble() * size.height;
      final y = (baseY + progress * 50) % size.height;
      final paint = Paint()..color = const Color(0xFFFFB7C5).withValues(alpha: 0.6);
      canvas.drawOval(Rect.fromCenter(center: Offset(x, y), width: 8, height: 5), paint);
    }
  }

  void _paintSun(Canvas canvas, Size size, Color accent, double progress) {
    final cx = size.width * 0.8;
    final cy = size.height * 0.18;
    canvas.drawCircle(Offset(cx, cy), 46, Paint()..color = const Color(0xFFFFE066));
    canvas.drawCircle(Offset(cx, cy), 62, Paint()..color = const Color(0xFFFFE066).withValues(alpha: 0.25)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 20));
    // rays
    for (var i = 0; i < 12; i++) {
      final ang = i * 2 * pi / 12 + progress * 0.5;
      final p1 = Offset(cx + cos(ang) * 52, cy + sin(ang) * 52);
      final p2 = Offset(cx + cos(ang) * 78, cy + sin(ang) * 78);
      canvas.drawLine(p1, p2, Paint()..color = const Color(0xFFFFE066).withValues(alpha: 0.6)..strokeWidth = 2);
    }
  }

  void _paintWaves(Canvas canvas, Size size, double progress) {
    for (var w = 0; w < 3; w++) {
      final path = Path();
      final base = size.height * (0.72 + w * 0.06);
      path.moveTo(0, base);
      for (var x = 0.0; x <= size.width; x += 4) {
        final y = base + sin((x / size.width * 2 * pi) + progress * 2 * pi + w) * (6 + w * 2);
        path.lineTo(x, y);
      }
      path.lineTo(size.width, size.height);
      path.lineTo(0, size.height);
      path.close();
      canvas.drawPath(path, Paint()..color = const Color(0xFF0A3A4A).withValues(alpha: 0.6 - w * 0.15));
    }
  }

  void _paintPalmLeaves(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFF1B5E20).withValues(alpha: 0.85);
    // left palm
    _drawPalm(canvas, Offset(size.width * 0.12, size.height * 0.35), paint, -1);
    // right palm
    _drawPalm(canvas, Offset(size.width * 0.88, size.height * 0.4), paint, 1);
  }

  void _drawPalm(Canvas canvas, Offset base, Paint paint, int dir) {
    // trunk
    canvas.drawLine(base, Offset(base.dx + dir * 4, base.dy + 60), Paint()..color = const Color(0xFF3E2723)..strokeWidth = 6);
    for (var i = 0; i < 6; i++) {
      final path = Path()
        ..moveTo(base.dx, base.dy)
        ..quadraticBezierTo(base.dx + dir * 30, base.dy - 20, base.dx + dir * (40 + i * 6), base.dy - 30 + i * 4);
      canvas.drawPath(path, paint..style = PaintingStyle.stroke..strokeWidth = 4);
    }
  }

  void _paintPumpkins(Canvas canvas, Size size, double progress) {
    final positions = [Offset(size.width * 0.25, size.height * 0.7), Offset(size.width * 0.72, size.height * 0.68)];
    for (final p in positions) {
      // body
      canvas.drawOval(Rect.fromCenter(center: p, width: 70, height: 56), Paint()..color = const Color(0xFFFF8C42));
      // ridges
      for (var i = -2; i <= 2; i++) {
        canvas.drawArc(Rect.fromCenter(center: p, width: 70 + i.abs() * 2, height: 56), pi / 2, pi, false, Paint()..color = const Color(0xFFE67A33).withValues(alpha: 0.6)..style = PaintingStyle.stroke..strokeWidth = 1.5);
      }
      // stem
      canvas.drawRect(Rect.fromLTWH(p.dx - 4, p.dy - 34, 8, 10), Paint()..color = const Color(0xFF2E7D32));
      // face
      final eyePaint = Paint()..color = const Color(0xFF1A0D2E);
      // eyes
      final path1 = Path()..moveTo(p.dx - 16, p.dy - 6)..lineTo(p.dx - 8, p.dy + 2)..lineTo(p.dx - 24, p.dy + 2)..close();
      final path2 = Path()..moveTo(p.dx + 16, p.dy - 6)..lineTo(p.dx + 24, p.dy + 2)..lineTo(p.dx + 8, p.dy + 2)..close();
      canvas.drawPath(path1, eyePaint);
      canvas.drawPath(path2, eyePaint);
      // mouth
      final mouth = Path()
        ..moveTo(p.dx - 18, p.dy + 10)
        ..quadraticBezierTo(p.dx - 9, p.dy + 18, p.dx, p.dy + 12)
        ..quadraticBezierTo(p.dx + 9, p.dy + 18, p.dx + 18, p.dy + 10);
      canvas.drawPath(mouth, eyePaint..style = PaintingStyle.stroke..strokeWidth = 2);
      // glow
      canvas.drawOval(Rect.fromCenter(center: p, width: 90, height: 76), Paint()..color = const Color(0xFFFF8C42).withValues(alpha: 0.18)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16));
    }
  }

  void _paintGhost(Canvas canvas, Size size, double progress) {
    final bob = sin(progress * 2 * pi * 2) * 6;
    final c = Offset(size.width * 0.5, size.height * 0.45 + bob);
    final path = Path()
      ..addOval(Rect.fromCenter(center: Offset(c.dx, c.dy - 10), width: 50, height: 56))
      ..moveTo(c.dx - 25, c.dy + 10)
      ..quadraticBezierTo(c.dx - 18, c.dy + 30, c.dx - 12, c.dy + 18)
      ..quadraticBezierTo(c.dx - 4, c.dy + 30, c.dx + 4, c.dy + 18)
      ..quadraticBezierTo(c.dx + 12, c.dy + 30, c.dx + 25, c.dy + 10)
      ..close();
    canvas.drawPath(path, Paint()..color = Colors.white.withValues(alpha: 0.9));
    // eyes
    canvas.drawCircle(Offset(c.dx - 8, c.dy - 12), 4, Paint()..color = const Color(0xFF1A0D2E));
    canvas.drawCircle(Offset(c.dx + 8, c.dy - 12), 4, Paint()..color = const Color(0xFF1A0D2E));
    // blush
    canvas.drawCircle(Offset(c.dx - 14, c.dy - 2), 4, Paint()..color = Colors.pinkAccent.withValues(alpha: 0.4));
    canvas.drawCircle(Offset(c.dx + 14, c.dy - 2), 4, Paint()..color = Colors.pinkAccent.withValues(alpha: 0.4));
  }

  void _paintBat(Canvas canvas, Size size, double progress) {
    final bob = sin(progress * 2 * pi * 3) * 8;
    final c = Offset(size.width * 0.15, size.height * 0.25 + bob);
    final wing = 1 + 0.3 * sin(progress * 2 * pi * 4);
    // body
    canvas.drawOval(Rect.fromCenter(center: c, width: 16, height: 20), Paint()..color = const Color(0xFF2D1B4E));
    // wings
    final left = Path()
      ..moveTo(c.dx - 8, c.dy)
      ..quadraticBezierTo(c.dx - 30 * wing, c.dy - 20, c.dx - 40 * wing, c.dy + 5)
      ..quadraticBezierTo(c.dx - 25 * wing, c.dy + 10, c.dx - 8, c.dy + 6);
    final right = Path()
      ..moveTo(c.dx + 8, c.dy)
      ..quadraticBezierTo(c.dx + 30 * wing, c.dy - 20, c.dx + 40 * wing, c.dy + 5)
      ..quadraticBezierTo(c.dx + 25 * wing, c.dy + 10, c.dx + 8, c.dy + 6);
    final paint = Paint()..color = const Color(0xFF2D1B4E);
    canvas.drawPath(left, paint);
    canvas.drawPath(right, paint);
    // eyes
    canvas.drawCircle(Offset(c.dx - 3, c.dy - 3), 2, Paint()..color = const Color(0xFFFF8C42));
    canvas.drawCircle(Offset(c.dx + 3, c.dy - 3), 2, Paint()..color = const Color(0xFFFF8C42));
  }

  void _paintLeaves(Canvas canvas, Size size, double progress) {
    final rng = Random(888);
    final colors = [const Color(0xFFFF8C42), const Color(0xFFFFB347), const Color(0xFFDAA520), const Color(0xFFCD853F)];
    for (var i = 0; i < 22; i++) {
      final x = rng.nextDouble() * size.width;
      final baseY = rng.nextDouble() * size.height;
      final y = (baseY + progress * (50 + rng.nextDouble() * 40)) % size.height;
      final drift = sin(progress * 2 * pi + i) * 18;
      final paint = Paint()..color = colors[i % colors.length].withValues(alpha: 0.8);
      canvas.save();
      canvas.translate(x + drift, y);
      canvas.rotate(progress * 2 * pi + i);
      // leaf shape
      final path = Path()
        ..moveTo(0, -8)
        ..quadraticBezierTo(6, 0, 0, 8)
        ..quadraticBezierTo(-6, 0, 0, -8);
      canvas.drawPath(path, paint);
      canvas.restore();
    }
  }

  void _paintFlag(Canvas canvas, Size size, SplashEvent event, double progress) {
    // small flag in sky
    final x = size.width * 0.5;
    final y = size.height * 0.18 + sin(progress * 2 * pi) * 4;
    final w = size.width * 0.22;
    final h = w * 0.6;
    // pole
    canvas.drawLine(Offset(x - w / 2 - 4, y - h / 2), Offset(x - w / 2 - 4, y + h / 2 + 30), Paint()..color = Colors.grey..strokeWidth = 2);
    final rect = Rect.fromLTWH(x - w / 2, y - h / 2, w, h);
    // stripes based on country
    List<Color> top;
    List<Color> mid;
    List<Color> bot;
    switch (event) {
      case SplashEvent.usIndependence:
        top = [Colors.red, Colors.white, Colors.red];
        mid = [Colors.white, Colors.blue, Colors.white];
        bot = [Colors.red, Colors.white, Colors.red];
        break;
      case SplashEvent.nigeriaIndependence:
        top = [Colors.green, Colors.green, Colors.green];
        mid = [Colors.white, Colors.white, Colors.white];
        bot = [Colors.green, Colors.green, Colors.green];
        break;
      case SplashEvent.jamaicaIndependence:
        top = [Colors.green, Colors.green, Colors.green];
        mid = [const Color(0xFFFFD700), const Color(0xFFFFD700), const Color(0xFFFFD700)];
        bot = [Colors.black, Colors.black, Colors.black];
        break;
      case SplashEvent.indiaIndependence:
        top = [const Color(0xFFFF9933), const Color(0xFFFF9933), const Color(0xFFFF9933)];
        mid = [Colors.white, Colors.white, Colors.white];
        bot = [const Color(0xFF138808), const Color(0xFF138808), const Color(0xFF138808)];
        break;
      default:
        top = [Colors.blue, Colors.white, Colors.red];
        mid = [Colors.white, Colors.blue, Colors.white];
        bot = [Colors.red, Colors.white, Colors.blue];
    }
    final stripeH = h / 3;
    for (var i = 0; i < 3; i++) {
      canvas.drawRect(Rect.fromLTWH(rect.left, rect.top + i * stripeH, w, stripeH), Paint()..color = [top, mid, bot][i][1]);
    }
    // US stars-ish: small dots in blue canton (already blue stripe mid)
    if (event == SplashEvent.usIndependence) {
      for (var r = 0; r < 3; r++) {
        for (var c = 0; c < 4; c++) {
          canvas.drawCircle(Offset(rect.left + 6 + c * 6.0, rect.top + 4 + r * 5.0), 1.5, Paint()..color = Colors.white);
        }
      }
    }
    // India wheel
    if (event == SplashEvent.indiaIndependence) {
      canvas.drawCircle(Offset(rect.center.dx, rect.top + stripeH * 1.5), 6, Paint()..color = const Color(0xFF000080)..style = PaintingStyle.stroke..strokeWidth = 1);
    }
  }
}

class SplashPreviewScreen extends StatefulWidget {
  const SplashPreviewScreen({super.key});

  @override
  State<SplashPreviewScreen> createState() => _SplashPreviewScreenState();
}

class _SplashPreviewScreenState extends State<SplashPreviewScreen> {
  SplashTimeOfDay _tod = SplashTimeOfDay.morning;
  SplashEvent _event = SplashEvent.none;
  int _replayKey = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Splash preview')),
      body: Column(
        children: [
          Expanded(
            child: SplashScreen(
              key: ValueKey(_replayKey),
              onDone: () {},
              forcedTimeOfDay: _tod,
              forcedEvent: _event,
              preview: true,
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                DropdownButton<SplashTimeOfDay>(
                  value: _tod,
                  items: SplashTimeOfDay.values
                      .map((e) => DropdownMenuItem(value: e, child: Text(e.name)))
                      .toList(),
                  onChanged: (v) => setState(() => _tod = v ?? _tod),
                ),
                DropdownButton<SplashEvent>(
                  value: _event,
                  items: SplashEvent.values
                      .map((e) => DropdownMenuItem(value: e, child: Text(e.name)))
                      .toList(),
                  onChanged: (v) => setState(() => _event = v ?? _event),
                ),
                FilledButton(
                  onPressed: () => setState(() => _replayKey++),
                  child: const Text('Replay'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
