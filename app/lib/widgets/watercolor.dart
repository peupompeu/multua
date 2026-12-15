import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Manchas em aquarela (assets/blots, geradas por tool/make_icons.py a partir
/// de tool/watercolor.py, no estilo das referências do Pedro): tinta colorida
/// transparente, borda escura, respingos e traços finos. São imagens prontas
/// porque a aquarela é cara demais para desenhar a cada quadro; o movimento
/// (respirar, caleidoscópio, fractal) vem de girar, espelhar e repetir.
class Watercolor {
  static const count = 12;
  static final _cache = <int, Future<ui.Image>>{};

  static String asset(int seed) =>
      'assets/blots/blot_${(seed % count).toString().padLeft(2, '0')}.png';

  static Future<ui.Image> load(int seed) =>
      _cache.putIfAbsent(seed % count, () async {
        final data = await rootBundle.load(asset(seed));
        final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
        return (await codec.getNextFrame()).image;
      });
}

/// Desenha [img] num quadrado [rect], com opacidade e espelho opcionais.
void drawInk(
  Canvas canvas,
  ui.Image img,
  Rect rect, {
  double opacity = 1,
  bool mirror = false,
}) {
  final paint = Paint()
    ..filterQuality = FilterQuality.medium
    ..color = Color.fromRGBO(255, 255, 255, opacity.clamp(0, 1));
  final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
  if (mirror) {
    canvas.save();
    canvas.translate(rect.center.dx, 0);
    canvas.scale(-1, 1);
    canvas.translate(-rect.center.dx, 0);
    canvas.drawImageRect(img, src, rect, paint);
    canvas.restore();
  } else {
    canvas.drawImageRect(img, src, rect, paint);
  }
}

/// Caleidoscópio de aquarela: [slices] cópias da mancha em volta de [c], cada
/// uma espelhada em relação à vizinha, girando com [t] (0..1).
void paintInkKaleidoscope(
  Canvas canvas,
  ui.Image img,
  Offset c,
  double radius, {
  int slices = 8,
  double t = 0,
  double opacity = 0.8,
  double pieceScale = 0.55,
}) {
  final piece = radius * pieceScale;
  for (var i = 0; i < slices; i++) {
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(i * 2 * pi / slices + t * 2 * pi);
    drawInk(
      canvas,
      img,
      Rect.fromCenter(
        center: Offset(0, -radius + piece / 2),
        width: piece,
        height: piece,
      ),
      opacity: opacity,
      mirror: i.isOdd,
    );
    canvas.restore();
  }
}

/// Fractal de aquarela: a mancha com cópias menores de si em volta, em
/// [depth] níveis, simétricas no eixo vertical.
void paintInkFractal(
  Canvas canvas,
  ui.Image img,
  Rect rect, {
  int depth = 2,
  double t = 0,
  double opacity = 1,
}) {
  drawInk(canvas, img, rect, opacity: opacity);
  if (depth <= 0) return;
  final s = rect.width;
  const spots = [(0.46, -0.36), (0.52, 0.06), (0.4, 0.42)];
  for (final side in const [1.0, -1.0]) {
    for (final (x, y) in spots) {
      final k = 0.3 + 0.03 * sin((t + x + y) * 2 * pi);
      final center = rect.center + Offset(side * x * s, y * s);
      final child = Rect.fromCenter(
        center: center,
        width: s * k,
        height: s * k,
      );
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(side * (atan2(y, x) + pi / 2));
      canvas.translate(-center.dx, -center.dy);
      paintInkFractal(
        canvas,
        img,
        child,
        depth: depth - 1,
        t: t,
        opacity: opacity * 0.85,
      );
      canvas.restore();
    }
  }
}

/// Mancha de aquarela de uma semente, respirando devagar se [alive].
class WatercolorBlot extends StatefulWidget {
  const WatercolorBlot({
    super.key,
    required this.seed,
    this.size = 96,
    this.alive = false,
  });
  final int seed;
  final double size;
  final bool alive;

  @override
  State<WatercolorBlot> createState() => _WatercolorBlotState();
}

class _WatercolorBlotState extends State<WatercolorBlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 7),
  );

  @override
  void initState() {
    super.initState();
    if (widget.alive) _loop.repeat();
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final img = Image.asset(
      Watercolor.asset(widget.seed),
      width: widget.size,
      height: widget.size,
      filterQuality: FilterQuality.medium,
    );
    if (!widget.alive) return img;
    return AnimatedBuilder(
      animation: _loop,
      builder: (_, child) => Transform.scale(
        scale: 1 + 0.03 * sin(_loop.value * 2 * pi),
        child: child,
      ),
      child: img,
    );
  }
}

/// Fractal ou caleidoscópio de aquarela parado, para galeria e cabeçalhos.
class InkPattern extends StatelessWidget {
  const InkPattern({
    super.key,
    required this.seed,
    this.size = 220,
    this.kaleidoscope = false,
  });
  final int seed;
  final double size;
  final bool kaleidoscope;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ui.Image>(
      future: Watercolor.load(seed),
      builder: (_, snap) => SizedBox.square(
        dimension: size,
        child: snap.data == null
            ? null
            : CustomPaint(painter: _PatternPainter(snap.data!, kaleidoscope)),
      ),
    );
  }
}

class _PatternPainter extends CustomPainter {
  _PatternPainter(this.img, this.kaleidoscope);
  final ui.Image img;
  final bool kaleidoscope;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final s = size.shortestSide;
    if (kaleidoscope) {
      paintInkKaleidoscope(canvas, img, c, s / 2, slices: 10, pieceScale: 0.5);
      drawInk(
        canvas,
        img,
        Rect.fromCenter(center: c, width: s * 0.42, height: s * 0.42),
      );
    } else {
      paintInkFractal(
        canvas,
        img,
        Rect.fromCenter(center: c, width: s * 0.5, height: s * 0.5),
      );
    }
  }

  @override
  bool shouldRepaint(_PatternPainter old) => old.img != img;
}
