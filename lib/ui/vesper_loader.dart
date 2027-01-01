import 'package:material_ui/material_ui.dart';

/// Vesper's logo as a looping loader. Usage: const VesperLoader(size: 120)
class VesperLoader extends StatefulWidget {
  const VesperLoader({super.key, this.size = 120});
  final double size;

  @override
  State<VesperLoader> createState() => _VesperLoaderState();
}

class _VesperLoaderState extends State<VesperLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
          size: Size.square(widget.size),
          painter: _VesperPainter(_c),
        ),
      );
}

class _VesperPainter extends CustomPainter {
  _VesperPainter(this.t) : super(repaint: t);
  final Animation<double> t;

  @override
  void paint(Canvas canvas, Size size) {
    // Draw in a 750 x 750 design space.
    canvas.scale(size.width / 750);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          const Rect.fromLTWH(0, 0, 750, 750), const Radius.circular(170)),
      Paint()..color = const Color(0xFF082E3F),
    );

    final sun = Rect.fromCircle(center: const Offset(375, 360), radius: 316);

    // Cut the moving stripes out of the sun.
    var gaps = Path();
    for (var n = -1; n <= 3; n++) {
      final k = n + t.value;
      final y = 411.5 + 89 * k + 6.5 * k * (k - 1);
      final h = k < 0 ? 33 * (k + 1) : 33 + 12 * k;
      if (h > 0) {
        gaps.addRect(Rect.fromLTWH(0, y - h / 2, 750, h.toDouble()));
      }
    }
    final shape = Path.combine(
        PathOperation.difference, Path()..addOval(sun), gaps);

    canvas.drawPath(
      shape,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF7DF7D4), Color(0xFF2AA7FF)],
        ).createShader(sun),
    );
  }

  @override
  bool shouldRepaint(_VesperPainter old) => false;
}
