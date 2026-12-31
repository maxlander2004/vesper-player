import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Animated Vesper logo used for every loading state.
class VesperLoading extends StatefulWidget {
  const VesperLoading({super.key, this.size = 72.0});

  final double size;

  @override
  State<VesperLoading> createState() => _VesperLoadingState();
}

class _VesperLoadingState extends State<VesperLoading>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) {
        final t = _c.value;
        final pulse = 0.92 + 0.08 * (0.5 + 0.5 * math.sin(t * 2 * math.pi));
        final glow = 0.25 + 0.25 * (0.5 + 0.5 * math.cos(t * 2 * math.pi));
        return SizedBox(
          width: widget.size,
          height: widget.size,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: widget.size * (1.15 + 0.1 * glow),
                height: widget.size * (1.15 + 0.1 * glow),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF4FC3F7).withOpacity(0.35 + glow),
                      blurRadius: widget.size * 0.6,
                      spreadRadius: widget.size * 0.05,
                    ),
                  ],
                ),
              ),
              Transform.scale(
                scale: pulse,
                child: Image.asset(
                  'assets/icon/vesper_icon.png',
                  width: widget.size,
                  height: widget.size,
                  fit: BoxFit.contain,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
