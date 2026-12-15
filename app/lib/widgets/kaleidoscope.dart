import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'ink_blot.dart';

/// Caleidoscópio e fractais, as duas extensões da mancha de Rorschach.
///
/// - Rorschach é simetria em 2 (espelho).
/// - Caleidoscópio é a mesma mancha espelhada em N fatias ao redor de um centro.
/// - Fractal é a mancha dentro dela mesma: cada respingo é uma cópia menor.

/// Desenha a mancha e, em cada respingo, uma cópia menor dela mesma
/// ([depth] níveis). Mantém a simetria: as cópias da esquerda são espelho.
void paintFractalBlot(
  Canvas canvas,
  BlotGenome genome,
  double size, {
  required Path base,
  required Paint paint,
  int depth = 2,
  double scale = 0.24,
  double spin = 0,
}) {
  canvas.drawPath(base, paint);
  if (depth <= 0) return;
  for (final side in const [1.0, -1.0]) {
    canvas.save();
    canvas.translate(size / 2, 0);
    canvas.scale(side, 1);
    canvas.translate(-size / 2, 0);
    for (final p in genome.splatPoints) {
      final cx = (p.dx + 1) / 2 * size;
      final cy = (p.dy + 1) / 2 * size;
      canvas.save();
      canvas.translate(cx, cy);
      // A cópia aponta para fora, como tinta que escorreu do centro.
      canvas.rotate(atan2(p.dy, p.dx) + pi / 2 + spin);
      canvas.scale(scale);
      canvas.translate(-size / 2, -size / 2);
      paintFractalBlot(
        canvas,
        genome,
        size,
        base: base,
        paint: paint,
        depth: depth - 1,
        scale: scale,
        spin: spin,
      );
      canvas.restore();
    }
    canvas.restore();
  }
}

/// Caleidoscópio: a mancha [base] (desenhada num quadrado [baseSize]) é posta
/// numa fatia de ângulo 2π/[slices] e espelhada fatia a fatia ao redor de
/// [center]. [t] (0..1) gira e afasta a mancha dentro da fatia.
void paintKaleidoscope(
  Canvas canvas,
  Offset center,
  double radius,
  Path base,
  double baseSize, {
  int slices = 8,
  double t = 0,
  Color stroke = MultuaColors.hairline,
  Color fill = MultuaColors.faint,
  double strokeWidth = 1,
  double blotScale = 0.9,
}) {
  final wedge = 2 * pi / slices;
  final clip = Path()
    ..moveTo(0, 0)
    ..lineTo(radius * 1.05, 0)
    ..arcTo(
      Rect.fromCircle(center: Offset.zero, radius: radius * 1.05),
      0,
      wedge,
      false,
    )
    ..close();
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = strokeWidth
    ..color = stroke
    ..isAntiAlias = true;
  final fillPaint = Paint()..color = fill;
  final k = radius * blotScale / baseSize;
  for (var i = 0; i < slices; i++) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(i * wedge);
    if (i.isOdd) {
      // Espelho da fatia: o que faz o caleidoscópio.
      canvas.rotate(wedge);
      canvas.scale(1, -1);
    }
    canvas.clipPath(clip);
    // Dois reflexos da mancha dentro da fatia, em raios e giros diferentes.
    for (final (rr, sp, sc) in const [(0.42, 1.0, 1.0), (0.78, -0.6, 0.62)]) {
      canvas.save();
      final a = wedge / 2 + sin((t + rr) * 2 * pi) * wedge * 0.35;
      canvas.translate(
        cos(a) * radius * (rr + 0.06 * sin(t * 2 * pi)),
        sin(a) * radius * rr,
      );
      canvas.rotate(t * 2 * pi * sp);
      canvas.scale(k * sc);
      canvas.translate(-baseSize / 2, -baseSize / 2);
      canvas.drawPath(base, fillPaint);
      canvas.drawPath(base, strokePaint..strokeWidth = strokeWidth / (k * sc));
      canvas.restore();
    }
    canvas.restore();
  }
}

/// Fundo de caleidoscópio em aquarela (assets/brand/kaleido.jpg), girando
/// devagar, com uma cópia menor girando ao contrário no meio: o caleidoscópio
/// dentro dele mesmo. Usado no login.
class KaleidoField extends StatefulWidget {
  const KaleidoField({super.key, this.opacity = 0.42});
  final double opacity;

  @override
  State<KaleidoField> createState() => _KaleidoFieldState();
}

class _KaleidoFieldState extends State<KaleidoField>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 120),
  )..repeat();

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final side = box.biggest.shortestSide * 1.25;
        Widget layer(double size) => OverflowBox(
          maxWidth: size,
          maxHeight: size,
          child: Image.asset(
            'assets/brand/kaleido.jpg',
            width: size,
            height: size,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
          ),
        );
        return RepaintBoundary(
          child: Opacity(
            opacity: widget.opacity,
            child: ClipRect(
              child: AnimatedBuilder(
                animation: _loop,
                builder: (_, _) => Stack(
                  alignment: Alignment.center,
                  children: [
                    Transform.rotate(
                      angle: _loop.value * 2 * pi,
                      child: layer(side),
                    ),
                    Transform.rotate(
                      angle: -_loop.value * 4 * pi,
                      child: SizedBox.square(
                        dimension: side * 0.3,
                        child: ShaderMask(
                          // Borda suave: o miolo some no fundo sem um disco.
                          blendMode: BlendMode.dstIn,
                          shaderCallback: (r) => const RadialGradient(
                            colors: [Color(0xFFFFFFFF), Color(0x00FFFFFF)],
                            stops: [0.45, 1],
                          ).createShader(r),
                          child: ClipRect(child: layer(side * 0.38)),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Mancha fractal estática: a mancha com cópias de si mesma nos respingos.
class FractalBlot extends StatelessWidget {
  const FractalBlot({
    super.key,
    required this.seed,
    this.size = 120,
    this.color = MultuaColors.white,
    this.depth = 2,
  });
  final int seed;
  final double size;
  final Color color;
  final int depth;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.square(size),
        painter: _FractalPainter(BlotGenome(seed), color, depth),
      ),
    );
  }
}

class _FractalPainter extends CustomPainter {
  _FractalPainter(this.genome, this.color, this.depth);
  final BlotGenome genome;
  final Color color;
  final int depth;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final base = blotPath(genome, s, bleed: 1, grid: 88);
    paintFractalBlot(
      canvas,
      genome,
      s,
      base: base,
      paint: Paint()..color = color,
      depth: depth,
    );
  }

  @override
  bool shouldRepaint(_FractalPainter old) =>
      old.color != color || old.depth != depth;
}
