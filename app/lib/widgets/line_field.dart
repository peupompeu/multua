import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// Fundo animado: linhas verticais finas e pontos que descem devagar sobre o preto.
class LineField extends StatefulWidget {
  const LineField({super.key, this.lines = 42});
  final int lines;

  @override
  State<LineField> createState() => _LineFieldState();
}

class _LineFieldState extends State<LineField>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 24),
  )..repeat();
  late final List<_Line> _lines;

  @override
  void initState() {
    super.initState();
    final rnd = Random(7);
    _lines = List.generate(
      widget.lines,
      (_) => _Line(
        x: rnd.nextDouble(),
        length: 0.15 + rnd.nextDouble() * 0.5,
        offset: rnd.nextDouble(),
        speed: 0.5 + rnd.nextDouble(),
        opacity: 0.08 + rnd.nextDouble() * 0.35,
      ),
    );
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (context, _) => CustomPaint(
            painter: _LinePainter(_lines, _ctrl.value),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

class _Line {
  _Line({
    required this.x,
    required this.length,
    required this.offset,
    required this.speed,
    required this.opacity,
  });
  final double x, length, offset, speed, opacity;
}

class _LinePainter extends CustomPainter {
  _LinePainter(this.lines, this.t);
  final List<_Line> lines;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..strokeWidth = 1;
    for (final l in lines) {
      final travel = 1 + l.length;
      final y =
          ((l.offset + t * l.speed) % 1) * travel * size.height -
          l.length * size.height;
      final x = l.x * size.width;
      paint.color = MultuaColors.white.withValues(alpha: l.opacity);
      canvas.drawLine(
        Offset(x, y),
        Offset(x, y + l.length * size.height),
        paint,
      );
      canvas.drawCircle(Offset(x, y + l.length * size.height), 1.6, paint);
    }
  }

  @override
  bool shouldRepaint(_LinePainter old) => old.t != t;
}
