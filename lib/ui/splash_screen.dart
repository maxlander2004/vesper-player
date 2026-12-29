import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
  bool _skipped = false;
  Timer? _safety;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final cc = widget.forcedTimeOfDay == null ? deviceCountryCode() : null;
    final tod = widget.forcedTimeOfDay ?? splashTimeOfDay(now);
    final ev = widget.forcedEvent ?? resolveSplashEvent(now, cc);
    // Build context manually to allow forced values.
    final greetingEvent = (ev == SplashEvent.easter && !isEasterWeekIn(now))
        ? SplashEvent.none
        : ev;
    _ctx = SplashContext(
      timeOfDay: tod,
      event: ev,
      greeting: splashGreeting(tod, greetingEvent),
      subtitle: splashSubtitle(tod),
    );

    final reduceMotion = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion;
    final short = reduceMotion;

    _main = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: short ? 600 : 2000),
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
    // Safety net so the splash can never hang the app.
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
    final size = MediaQuery.of(context).size;
    final colors = _colorsFor(ctx);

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
                  colors: colors.background,
                ),
              ),
              child: Stack(
                children: [
                  // Orb arc
                  Positioned(
                    left: size.width * (0.1 + 0.7 * _orb.value),
                    top: size.height * (0.5 - 0.35 * sin(_orb.value * pi)),
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: colors.accent.withOpacity(0.9),
                            blurRadius: 24,
                            spreadRadius: 6,
                          ),
                        ],
                        color: colors.accent,
                      ),
                    ),
                  ),
                  // Seasonal particles
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _ParticlePainter(
                        progress: _main.value,
                        event: ctx.event,
                        color: colors.accent,
                      ),
                    ),
                  ),
                  // Logo + text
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
                                color: colors.accent,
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
                  // Tap to skip
                  Positioned(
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

  _SplashColors _colorsFor(SplashContext ctx) {
    switch (ctx.event) {
      case SplashEvent.halloween:
        return _SplashColors(
          background: const [Color(0xFF0A2229), Color(0xFF1A0D2E)],
          accent: const Color(0xFFFF8C42),
        );
      case SplashEvent.christmas:
        return _SplashColors(
          background: const [Color(0xFF0A2229), Color(0xFF0D2B36)],
          accent: const Color(0xFF7FFFD4),
        );
      case SplashEvent.valentine:
        return _SplashColors(
          background: const [Color(0xFF0A2229), Color(0xFF2B0D1F)],
          accent: const Color(0xFFFF6B9D),
        );
      case SplashEvent.newYear:
        return _SplashColors(
          background: const [Color(0xFF0A2229), Color(0xFF0D2B36)],
          accent: const Color(0xFFFFD700),
        );
      default:
        break;
    }
    switch (ctx.timeOfDay) {
      case SplashTimeOfDay.morning:
        return _SplashColors(
          background: const [Color(0xFF0A2229), Color(0xFF0D2B36)],
          accent: const Color(0xFFFFB347),
        );
      case SplashTimeOfDay.afternoon:
        return _SplashColors(
          background: const [Color(0xFF0A2229), Color(0xFF0D2B36)],
          accent: const Color(0xFF2EC4F1),
        );
      case SplashTimeOfDay.evening:
        return _SplashColors(
          background: const [Color(0xFF0A2229), Color(0xFF1A1030)],
          accent: const Color(0xFF7B68EE),
        );
      case SplashTimeOfDay.night:
        return _SplashColors(
          background: const [Color(0xFF050F14), Color(0xFF0A2229)],
          accent: const Color(0xFF7FFFD4),
        );
    }
  }
}

class _SplashColors {
  const _SplashColors({required this.background, required this.accent});
  final List<Color> background;
  final Color accent;
}

class _ParticlePainter extends CustomPainter {
  _ParticlePainter({
    required this.progress,
    required this.event,
    required this.color,
  });

  final double progress;
  final SplashEvent event;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rng = Random(42);
    final count = 18;
    for (var i = 0; i < count; i++) {
      final x = rng.nextDouble() * size.width;
      final baseY = rng.nextDouble() * size.height;
      final y = (baseY + progress * 60) % size.height;
      final r = 1.5 + rng.nextDouble() * 2.5;
      final paint = Paint()..color = color.withOpacity(0.35);
      canvas.drawCircle(Offset(x, y), r, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _ParticlePainter old) => old.progress != progress;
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
