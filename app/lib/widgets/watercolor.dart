import 'dart:math';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'ink_blot.dart';

/// Manchas de Rorschach em aquarela, desenhadas ao vivo.
///
/// No estilo das referências do Pedro: vários derramamentos de tinta colorida
/// transparente, cada um com borda mais forte (o pigmento que se acumula ao
/// secar), halo molhado, respingos e traços finos saindo do centro. Cada
/// derramamento é um campo de tinta que se mexe com o tempo, como a mancha em
/// vetor, então a aquarela respira, se agita ao pensar e escorre ao aprender.
/// O ícone do app é a mesma ideia renderizada em alta qualidade por
/// tool/watercolor.py.

/// Personalidades da mancha, uma por referência do Pedro.
enum InkStyle {
  /// Nanquim branco com muitos traços finos e manchas pequenas em volta,
  /// simetria radial (referência 1).
  nanquimRadial,

  /// Aquarela transparente rosa e azul, orgânica (referência 2).
  aquarela,

  /// Cacos triangulares azuis com bolinhas, caleidoscópio geométrico
  /// (referência 3).
  geometrico,

  /// Mandala laranja com anéis e listras curvas (referência 4).
  mandala,

  /// Vermelho expressivo, muitos respingos e textura (referência 5).
  expressivo,

  /// Nanquim em tons de cinza, camadas translúcidas (referência 6).
  nanquim,

  /// Florescência roxa e magenta, bordas franjadas (referência 7).
  florescencia,
}

class InkStyleSpec {
  const InkStyleSpec({
    required this.palette,
    this.pours = 7,
    this.alpha = (0.28, 0.5),
    this.size = 1,
    this.fringe = 1,
    this.halo = 0.35,
    this.edge = 1,
    this.strokes = 6,
    this.strokeAlpha = (0.12, 0.3),
    this.bend = 0.4,
    this.shards = 0,
    this.dots = 0,
    this.rings = 0,
    this.slices = 1,
  });
  final List<Color> palette;
  final int pours;
  final (double, double) alpha;
  final double size, fringe, halo, edge;
  final int strokes;
  final (double, double) strokeAlpha;
  final double bend;
  final int shards, dots, rings, slices;
}

const _specs = <InkStyle, InkStyleSpec>{
  InkStyle.nanquimRadial: InkStyleSpec(
    palette: [Color(0xFFF2F2F5), Color(0xFFDADAE0)],
    pours: 6,
    alpha: (0.75, 0.95),
    size: 0.45,
    halo: 0.1,
    edge: 0.3,
    strokes: 26,
    strokeAlpha: (0.2, 0.5),
    bend: 1.2,
    dots: 40,
    slices: 8,
  ),
  InkStyle.aquarela: InkStyleSpec(
    palette: [Color(0xFFE8457A), Color(0xFF2A4BD7), Color(0xFF963CC8)],
  ),
  InkStyle.geometrico: InkStyleSpec(
    palette: [Color(0xFF2A4BD7), Color(0xFF142878), Color(0xFF5AA0F0)],
    pours: 2,
    alpha: (0.18, 0.28),
    strokes: 0,
    shards: 9,
    slices: 4,
  ),
  InkStyle.mandala: InkStyleSpec(
    palette: [Color(0xFFF08C24), Color(0xFFFABE46), Color(0xFFDC4628)],
    pours: 5,
    alpha: (0.25, 0.42),
    size: 0.8,
    strokes: 14,
    strokeAlpha: (0.2, 0.45),
    bend: 1.6,
    rings: 3,
    slices: 2,
  ),
  InkStyle.expressivo: InkStyleSpec(
    palette: [Color(0xFFC8283C), Color(0xFFF08C24), Color(0xFF5AA0F0)],
    pours: 10,
    alpha: (0.25, 0.45),
    size: 0.7,
    fringe: 2.2,
    strokes: 10,
    dots: 70,
    slices: 4,
  ),
  InkStyle.nanquim: InkStyleSpec(
    palette: [Color(0xFFFFFFFF), Color(0xFFB4B4BE), Color(0xFF6E6E78)],
    pours: 11,
    alpha: (0.18, 0.4),
    size: 0.8,
    edge: 1.3,
    strokes: 0,
    dots: 6,
  ),
  InkStyle.florescencia: InkStyleSpec(
    palette: [Color(0xFFA028E6), Color(0xFFE63CBE), Color(0xFF3C28AA)],
    pours: 7,
    alpha: (0.3, 0.55),
    size: 1.25,
    fringe: 3,
    halo: 0.6,
    edge: 1.4,
    strokes: 0,
    dots: 8,
  ),
};

class _Pour {
  _Pour(this.genome, this.color, this.alpha);
  final BlotGenome genome;
  final Color color;
  final double alpha;
}

class _Stroke {
  _Stroke(this.angle, this.length, this.bend, this.alpha, this.color);
  final double angle, length, bend, alpha;
  final Color color;
}

class _Shard {
  _Shard(
    this.a,
    this.r,
    this.len,
    this.width,
    this.color,
    this.dotted,
    this.phase,
  );
  final double a, r, len, width, phase;
  final Color color;
  final bool dotted;
}

class _Dot {
  _Dot(this.x, this.y, this.r, this.color, this.phase);
  final double x, y, r, phase;
  final Color color;
}

/// Os genes de uma mancha: estilo, derramamentos, traços, cacos e respingos.
class WatercolorGenome {
  WatercolorGenome(this.seed, {InkStyle? style})
    : style = style ?? InkStyle.values[seed % InkStyle.values.length] {
    final spec = _specs[this.style]!;
    final r = Random(seed * 7919 + 13);
    double u(double a, double b) => a + r.nextDouble() * (b - a);
    final pal = spec.palette;
    for (var i = 0; i < spec.pours; i++) {
      final g = BlotGenome.pour(
        r,
        cx: i == 0 ? 0.0 : u(0.0, 0.5),
        cy: u(-0.45, 0.45),
        size: spec.size,
        fringe: spec.fringe,
      );
      pours.add(_Pour(g, pal[i % pal.length], u(spec.alpha.$1, spec.alpha.$2)));
    }
    for (var i = 0; i < spec.strokes; i++) {
      strokes.add(
        _Stroke(
          u(-1.4, 1.4),
          u(0.45, 0.95),
          u(-spec.bend, spec.bend),
          u(spec.strokeAlpha.$1, spec.strokeAlpha.$2),
          style == InkStyle.mandala ? pal[i % pal.length] : Colors.white,
        ),
      );
    }
    for (var i = 0; i < spec.shards; i++) {
      shards.add(
        _Shard(
          u(-1.5, 1.5),
          u(0.05, 0.55),
          u(0.15, 0.4),
          u(0.03, 0.09),
          pal[i % pal.length],
          r.nextDouble() < 0.4,
          u(0, 1),
        ),
      );
    }
    for (var i = 0; i < spec.dots; i++) {
      dots.add(
        _Dot(
          u(0.05, 0.9),
          u(-0.9, 0.9),
          u(0.004, 0.018),
          pal[i % pal.length],
          u(0, 1),
        ),
      );
    }
  }

  final int seed;
  final InkStyle style;
  InkStyleSpec get spec => _specs[style]!;
  final pours = <_Pour>[];
  final strokes = <_Stroke>[];
  final shards = <_Shard>[];
  final dots = <_Dot>[];
}

/// Desenha a mancha num quadrado de lado [s] a partir da origem.
/// [t] (0..1, em loop) move a tinta; [energy] agita; [bleed] solta respingos.
/// Estilos radiais repetem a unidade espelhada em volta do centro.
void paintWatercolor(
  Canvas canvas,
  WatercolorGenome g,
  double s, {
  double t = 0,
  double energy = 0,
  double bleed = 0,
  double opacity = 1,
}) {
  final slices = g.spec.slices;
  if (slices <= 1) {
    _paintUnit(canvas, g, s, t, energy, bleed, opacity);
    return;
  }
  final rec = ui.PictureRecorder();
  _paintUnit(Canvas(rec), g, s, t, energy, bleed, opacity * 0.75);
  final pic = rec.endRecording();
  for (var i = 0; i < slices; i++) {
    canvas.save();
    canvas.translate(s / 2, s / 2);
    // Gira devagar: o caleidoscópio nunca para.
    canvas.rotate(i * 2 * pi / slices + sin(t * 2 * pi) * 0.04);
    canvas.translate(-s / 2, -s / 2);
    canvas.drawPicture(pic);
    canvas.restore();
  }
  pic.dispose();
}

void _paintUnit(
  Canvas canvas,
  WatercolorGenome g,
  double s,
  double t,
  double energy,
  double bleed,
  double opacity,
) {
  final spec = g.spec;
  final grid = s < 80 ? 40 : (s < 200 ? 52 : 68);
  final c = Offset(s / 2, s / 2);

  // Anéis finos (mandala).
  for (var i = 0; i < spec.rings; i++) {
    final rr = s * (0.22 + i * 0.1) * (1 + 0.02 * sin((t + i * 0.2) * 2 * pi));
    canvas.drawOval(
      Rect.fromCenter(center: c, width: rr * 2.4, height: rr * 1.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = max(0.6, s / 350)
        ..color = spec.palette[i % spec.palette.length].withValues(
          alpha: 0.45 * opacity,
        ),
    );
  }

  // Traços finos, espelhados no eixo.
  final line = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = max(0.5, s / 600)
    ..isAntiAlias = true;
  for (final st in g.strokes) {
    line.color = st.color.withValues(alpha: st.alpha * opacity);
    for (final side in const [1.0, -1.0]) {
      final path = Path();
      for (var i = 0; i <= 24; i++) {
        final k = 0.08 + 0.92 * i / 24;
        final a =
            st.angle +
            st.bend * k * k +
            sin((t + k + st.angle) * 2 * pi) * 0.04;
        final p = Offset(
          s / 2 + side * cos(a) * k * st.length * s / 2,
          s / 2 + sin(a) * k * st.length * s / 2,
        );
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      canvas.drawPath(path, line);
    }
  }

  // Cacos geométricos (triângulos), alguns pontilhados.
  for (final sh in g.shards) {
    for (final side in const [1.0, -1.0]) {
      final a = sh.a + sin((t + sh.phase) * 2 * pi) * 0.05;
      final base = Offset(
        s / 2 + side * cos(a).abs() * sh.r * s / 2,
        s / 2 + sin(a) * sh.r * s / 2,
      );
      final dir = Offset(side * cos(a).abs(), sin(a));
      final normal = Offset(-dir.dy, dir.dx);
      final tip = base + dir * sh.len * s / 2;
      final w = sh.width * s / 2;
      final tri = Path()
        ..moveTo(base.dx + normal.dx * w, base.dy + normal.dy * w)
        ..lineTo(base.dx - normal.dx * w, base.dy - normal.dy * w)
        ..lineTo(tip.dx, tip.dy)
        ..close();
      canvas.drawPath(
        tri,
        Paint()..color = sh.color.withValues(alpha: 0.55 * opacity),
      );
      canvas.drawPath(
        tri,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = max(0.5, s / 500)
          ..color = Colors.white.withValues(alpha: 0.35 * opacity),
      );
      if (sh.dotted) {
        final dot = Paint()
          ..color = Colors.white.withValues(alpha: 0.6 * opacity);
        for (var k = 1; k <= 4; k++) {
          canvas.drawCircle(
            Offset.lerp(base, tip, k / 5.5)!,
            max(0.6, s / 260),
            dot,
          );
        }
      }
    }
  }

  // Derramamentos de tinta.
  for (var i = 0; i < g.pours.length; i++) {
    final p = g.pours[i];
    final path = blotPath(
      p.genome,
      s,
      t: (t + i * 0.13) % 1,
      energy: energy,
      bleed: bleed,
      grid: grid,
    );
    final a = p.alpha * opacity;
    if (spec.halo > 0) {
      // Halo molhado: pigmento que vazou para fora.
      canvas.drawPath(
        path,
        Paint()
          ..color = p.color.withValues(alpha: a * spec.halo)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * 0.025),
      );
    }
    canvas.drawPath(path, Paint()..color = p.color.withValues(alpha: a));
    // Borda forte: o pigmento acumula onde a água secou.
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = max(0.8, s * 0.012 * spec.edge)
        ..color = Color.lerp(
          p.color,
          Colors.white,
          0.15,
        )!.withValues(alpha: min(1, a * 1.7))
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, max(0.4, s * 0.003)),
    );
  }

  // Respingos soltos.
  for (final d in g.dots) {
    final out = 1 + 0.06 * bleed * sin((t + d.phase) * 2 * pi).abs();
    final paint = Paint()..color = d.color.withValues(alpha: 0.8 * opacity);
    for (final side in const [1.0, -1.0]) {
      canvas.drawCircle(
        Offset(s / 2 + side * d.x * out * s / 2, s / 2 + d.y * out * s / 2),
        d.r * s / 2 * 2,
        paint,
      );
    }
  }
}

/// Grava um quadro da aquarela uma vez, para repetir (caleidoscópio, fractal)
/// sem recalcular a tinta.
ui.Picture recordWatercolor(
  WatercolorGenome g,
  double s, {
  double t = 0,
  double energy = 0,
  double bleed = 0,
  double opacity = 1,
}) {
  final rec = ui.PictureRecorder();
  paintWatercolor(
    Canvas(rec),
    g,
    s,
    t: t,
    energy: energy,
    bleed: bleed,
    opacity: opacity,
  );
  return rec.endRecording();
}

/// Caleidoscópio: [slices] cópias de [pic] (um quadrado de lado [s]) em volta
/// de [c], espelhadas uma a uma, girando com [t].
void paintPictureKaleidoscope(
  Canvas canvas,
  ui.Picture pic,
  double s,
  Offset c,
  double radius, {
  int slices = 8,
  double t = 0,
  double pieceScale = 0.5,
}) {
  final piece = radius * pieceScale;
  for (var i = 0; i < slices; i++) {
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(i * 2 * pi / slices + t * 2 * pi);
    canvas.translate(0, -radius + piece / 2);
    if (i.isOdd) canvas.scale(-1, 1);
    canvas.scale(piece / s);
    canvas.translate(-s / 2, -s / 2);
    canvas.drawPicture(pic);
    canvas.restore();
  }
}

/// Fractal: [pic] no quadrado [rect] e cópias menores de si em volta,
/// simétricas, em [depth] níveis.
void paintPictureFractal(
  Canvas canvas,
  ui.Picture pic,
  double s,
  Rect rect, {
  int depth = 2,
  double t = 0,
}) {
  canvas.save();
  canvas.translate(rect.left, rect.top);
  canvas.scale(rect.width / s);
  canvas.drawPicture(pic);
  canvas.restore();
  if (depth <= 0) return;
  final w = rect.width;
  const spots = [(0.46, -0.36), (0.52, 0.06), (0.4, 0.42)];
  for (final side in const [1.0, -1.0]) {
    for (final (x, y) in spots) {
      final k = 0.3 + 0.03 * sin((t + x + y) * 2 * pi);
      final center = rect.center + Offset(side * x * w, y * w);
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(side * (atan2(y, x) + pi / 2 + t * 2 * pi * 0.25));
      if (side < 0) canvas.scale(-1, 1);
      canvas.translate(-center.dx, -center.dy);
      paintPictureFractal(
        canvas,
        pic,
        s,
        Rect.fromCenter(center: center, width: w * k, height: w * k),
        depth: depth - 1,
        t: t,
      );
      canvas.restore();
    }
  }
}

/// Aquarela viva de uma semente.
class WatercolorBlot extends StatefulWidget {
  const WatercolorBlot({
    super.key,
    required this.seed,
    this.size = 96,
    this.alive = true,
    this.energy = 0,
  });
  final int seed;
  final double size;
  final bool alive;
  final double energy;

  @override
  State<WatercolorBlot> createState() => _WatercolorBlotState();
}

class _WatercolorBlotState extends State<WatercolorBlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 10),
  );
  late WatercolorGenome _g = WatercolorGenome(widget.seed);

  @override
  void initState() {
    super.initState();
    if (widget.alive) _loop.repeat();
  }

  @override
  void didUpdateWidget(WatercolorBlot old) {
    super.didUpdateWidget(old);
    if (old.seed != widget.seed) _g = WatercolorGenome(widget.seed);
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: AnimatedBuilder(
          animation: _loop,
          builder: (_, _) => CustomPaint(
            painter: _WatercolorPainter(_g, _loop.value, widget.energy),
          ),
        ),
      ),
    );
  }
}

class _WatercolorPainter extends CustomPainter {
  _WatercolorPainter(this.g, this.t, this.energy);
  final WatercolorGenome g;
  final double t, energy;

  @override
  void paint(Canvas canvas, Size size) =>
      paintWatercolor(canvas, g, size.shortestSide, t: t, energy: energy);

  @override
  bool shouldRepaint(_WatercolorPainter old) =>
      old.t != t || old.g != g || old.energy != energy;
}

/// Caleidoscópio ou fractal de aquarela, vivos.
class InkPattern extends StatefulWidget {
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
  State<InkPattern> createState() => _InkPatternState();
}

class _InkPatternState extends State<InkPattern>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 24),
  )..repeat();
  late final WatercolorGenome _g = WatercolorGenome(widget.seed);

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: AnimatedBuilder(
          animation: _loop,
          builder: (_, _) => CustomPaint(
            painter: _PatternPainter(_g, _loop.value, widget.kaleidoscope),
          ),
        ),
      ),
    );
  }
}

class _PatternPainter extends CustomPainter {
  _PatternPainter(this.g, this.t, this.kaleidoscope);
  final WatercolorGenome g;
  final double t;
  final bool kaleidoscope;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final s = size.shortestSide;
    const base = 160.0;
    final pic = recordWatercolor(g, base, t: (t * 3) % 1);
    if (kaleidoscope) {
      paintPictureKaleidoscope(canvas, pic, base, c, s / 2, slices: 10, t: t);
      paintPictureFractal(
        canvas,
        pic,
        base,
        Rect.fromCenter(center: c, width: s * 0.42, height: s * 0.42),
        depth: 0,
      );
    } else {
      paintPictureFractal(
        canvas,
        pic,
        base,
        Rect.fromCenter(center: c, width: s * 0.5, height: s * 0.5),
        t: t,
      );
    }
    pic.dispose();
  }

  @override
  bool shouldRepaint(_PatternPainter old) => old.t != t;
}
