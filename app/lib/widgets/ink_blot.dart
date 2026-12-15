import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'tinta.dart';

/// Linguagem Rorschach do Multua.
///
/// Uma mancha de tinta dobrada ao meio: o lado esquerdo é você, o direito é o
/// clone. Cada pessoa tem a sua mancha, que nasce de uma semente estável (o id
/// da conta), e ela respira, se agita quando o clone pensa e solta respingos
/// quando aprende. A marca do app usa a mesma ideia (assets/brand/blot.png,
/// gerada por tool/rorschach_icon.py).

/// Semente estável a partir de um texto (FNV-1a de 32 bits). `String.hashCode`
/// não serve: muda entre plataformas.
int blotSeed(String text) {
  var h = 0x811c9dc5;
  for (final c in text.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h;
}

class _Lobe {
  _Lobe(this.x, this.y, this.sx, this.sy, this.angle, this.w, this.phase);
  final double x, y, sx, sy, angle, w, phase;
}

/// Os "genes" de uma mancha: lobos, vazios e respingos, só do lado direito.
class BlotGenome {
  BlotGenome(int seed) {
    final r = Random(seed);
    double u(double a, double b) => a + r.nextDouble() * (b - a);
    final spine = 3 + r.nextInt(2);
    for (var i = 0; i < spine; i++) {
      final y = -0.5 + 1.0 * (i + u(0.15, 0.85)) / spine;
      lobes.add(_Lobe(0, y, u(0.13, 0.24), u(0.12, 0.22), 0, 1, u(0, 1)));
    }
    final wings = 3 + r.nextInt(3);
    for (var i = 0; i < wings; i++) {
      lobes.add(
        _Lobe(
          u(0.22, 0.62),
          u(-0.55, 0.55),
          u(0.08, 0.18),
          u(0.06, 0.15),
          u(-1.1, 1.1),
          u(0.75, 1.05),
          u(0, 1),
        ),
      );
    }
    final holes = r.nextInt(2);
    for (var i = 0; i < holes; i++) {
      voids.add(
        _Lobe(
          u(0.06, 0.25),
          u(-0.35, 0.35),
          u(0.02, 0.04),
          u(0.04, 0.08),
          0,
          1.6,
          u(0, 1),
        ),
      );
    }
    // Borda de tinta: ondulações finas, cada mancha com as suas.
    for (var i = 0; i < 3; i++) {
      ripples.add((u(9, 23), u(9, 23), u(0, 2 * pi), u(0.03, 0.06)));
    }
    final drops = 3 + r.nextInt(4);
    for (var i = 0; i < drops; i++) {
      splats.add(
        _Lobe(u(0.3, 0.8), u(-0.75, 0.75), 0, 0, 0, u(0.018, 0.035), u(0, 1)),
      );
    }
  }

  /// Um "derramamento" de aquarela: poucos lobos agrupados ao redor de
  /// ([cx], [cy]) no lado direito, com respingos e borda ondulada próprios.
  BlotGenome.pour(
    Random r, {
    required double cx,
    required double cy,
    double size = 1,
    double fringe = 1,
  }) {
    double u(double a, double b) => a + r.nextDouble() * (b - a);
    final n = 2 + r.nextInt(3);
    for (var i = 0; i < n; i++) {
      final x = cx < 0.08 && i == 0 ? 0.0 : max(0.02, cx + u(-0.12, 0.16));
      lobes.add(
        _Lobe(
          x,
          cy + u(-0.16, 0.16),
          u(0.06, 0.15) * size,
          u(0.05, 0.13) * size,
          u(-1.1, 1.1),
          u(0.8, 1.1),
          u(0, 1),
        ),
      );
    }
    final drops = 1 + r.nextInt(3);
    for (var i = 0; i < drops; i++) {
      splats.add(
        _Lobe(u(0.15, 0.85), u(-0.8, 0.8), 0, 0, 0, u(0.012, 0.028), u(0, 1)),
      );
    }
    for (var i = 0; i < 3; i++) {
      ripples.add((
        u(12, 30) * (fringe > 1.5 ? 2 : 1),
        u(12, 30),
        u(0, 2 * pi),
        u(0.03, 0.06) * fringe,
      ));
    }
  }

  final lobes = <_Lobe>[];
  final voids = <_Lobe>[];
  final splats = <_Lobe>[];
  final ripples = <(double, double, double, double)>[];

  /// Onde ficam os respingos (lado direito, coordenadas -1..1). Os fractais
  /// desenham cópias da mancha nesses pontos.
  List<Offset> get splatPoints => [for (final s in splats) Offset(s.x, s.y)];

  /// Campo de tinta no ponto (x >= 0, y), no tempo [t] (0..1, em loop).
  /// [energy] agita a mancha (0 parada, 1 pensando); [bleed] solta respingos.
  double field(double x, double y, double t, double energy, double bleed) {
    final wob = 0.015 + 0.035 * energy;
    var f = 0.0;
    for (final l in lobes) {
      final a = (t + l.phase) * 2 * pi;
      final cx = l.x == 0 ? 0.0 : l.x + sin(a) * wob;
      final cy = l.y + cos(a * (l.x == 0 ? 1 : 2)) * wob;
      final sx = l.sx * (1 + 0.05 * sin(a + 1.3));
      final sy = l.sy * (1 + 0.05 * cos(a + 0.7));
      final dx = x - cx, dy = y - cy;
      final ca = cos(l.angle), sa = sin(l.angle);
      final qx = dx * ca + dy * sa, qy = -dx * sa + dy * ca;
      f += l.w * exp(-((qx / sx) * (qx / sx) + (qy / sy) * (qy / sy)) / 2);
    }
    for (final v in voids) {
      final dx = (x - v.x) / v.sx, dy = (y - v.y) / v.sy;
      f -= v.w * exp(-(dx * dx + dy * dy) / 2);
    }
    for (final s in splats) {
      // Respingos: aparecem com [bleed] e escorrem para fora devagar.
      final out = 1 + 0.12 * bleed * sin((t + s.phase) * 2 * pi).abs();
      final r = s.w * (0.55 + 0.45 * bleed);
      final dx = x - s.x * out, dy = y - s.y * out;
      f += 1.3 * exp(-(dx * dx + dy * dy) / (r * r) / 2);
    }
    for (final (fx, fy, ph, a) in ripples) {
      f += a * sin(x * fx + ph + t * 2 * pi) * sin(y * fy - ph);
    }
    // Vinheta: nada encosta na borda do quadro.
    final d = sqrt((x / 0.95) * (x / 0.95) + (y / 0.92) * (y / 0.92));
    return f * (1 - d).clamp(0, 0.25) * 4;
  }
}

/// Contorno da mancha por marching squares, espelhado no eixo vertical.
/// Devolve um Path em coordenadas do quadrado [size].
Path blotPath(
  BlotGenome g,
  double size, {
  double t = 0,
  double energy = 0,
  double bleed = 0,
  int grid = 72,
}) {
  const threshold = 0.5;
  final n = grid;
  final half = n ~/ 2;
  // Campo só da metade direita (colunas half..n); a esquerda é espelho.
  final vals = List.generate(n + 1, (_) => List.filled(n + 1, 0.0));
  for (var j = 0; j <= n; j++) {
    final y = j / n * 2 - 1;
    for (var i = half; i <= n; i++) {
      final x = i / n * 2 - 1;
      final v = g.field(x, y, t, energy, bleed);
      vals[j][i] = v;
      vals[j][n - i] = v;
    }
  }
  // Segmentos por célula, com interpolação linear nas arestas.
  final next = <int, int>{};
  final pts = <int, Offset>{};
  // Chave de um ponto numa aresta: (j, i, horizontal?)
  int key(int j, int i, bool h) => ((j * (n + 1) + i) << 1) | (h ? 1 : 0);
  Offset at(int j, int i, bool h) {
    final a = vals[j][i];
    final b = h ? vals[j][i + 1] : vals[j + 1][i];
    final k = ((threshold - a) / (b - a)).clamp(0.0, 1.0);
    final x = (i + (h ? k : 0)) / n * size;
    final y = (j + (h ? 0 : k)) / n * size;
    return Offset(x, y);
  }

  void seg(int a, int b) => next[a] = b;

  for (var j = 0; j < n; j++) {
    for (var i = 0; i < n; i++) {
      final tl = vals[j][i] > threshold ? 8 : 0;
      final tr = vals[j][i + 1] > threshold ? 4 : 0;
      final br = vals[j + 1][i + 1] > threshold ? 2 : 0;
      final bl = vals[j + 1][i] > threshold ? 1 : 0;
      final c = tl | tr | br | bl;
      if (c == 0 || c == 15) continue;
      final top = key(j, i, true);
      final bottom = key(j + 1, i, true);
      final left = key(j, i, false);
      final right = key(j, i + 1, false);
      for (final e in [
        (top, j, i, true),
        (bottom, j + 1, i, true),
        (left, j, i, false),
        (right, j, i + 1, false),
      ]) {
        pts.putIfAbsent(e.$1, () => at(e.$2, e.$3, e.$4));
      }
      // Orientação consistente (tinta à direita do sentido).
      switch (c) {
        case 1:
          seg(bottom, left);
        case 2:
          seg(right, bottom);
        case 3:
          seg(right, left);
        case 4:
          seg(top, right);
        case 5:
          seg(top, left);
          seg(bottom, right);
        case 6:
          seg(top, bottom);
        case 7:
          seg(top, left);
        case 8:
          seg(left, top);
        case 9:
          seg(bottom, top);
        case 10:
          seg(left, bottom);
          seg(right, top);
        case 11:
          seg(right, top);
        case 12:
          seg(left, right);
        case 13:
          seg(bottom, right);
        case 14:
          seg(left, bottom);
      }
    }
  }
  // Encadeia os segmentos em contornos fechados e suaviza com quadráticas.
  final path = Path()..fillType = PathFillType.evenOdd;
  final seen = <int>{};
  for (final start in next.keys) {
    if (seen.contains(start)) continue;
    final loop = <Offset>[];
    var k = start;
    while (!seen.contains(k)) {
      seen.add(k);
      loop.add(pts[k]!);
      final nk = next[k];
      if (nk == null) break;
      k = nk;
    }
    if (loop.length < 3) continue;
    Offset mid(Offset a, Offset b) => (a + b) / 2;
    path.moveTo(mid(loop.last, loop.first).dx, mid(loop.last, loop.first).dy);
    for (var p = 0; p < loop.length; p++) {
      final a = loop[p];
      final b = loop[(p + 1) % loop.length];
      final m = mid(a, b);
      path.quadraticBezierTo(a.dx, a.dy, m.dx, m.dy);
    }
    path.close();
  }
  return path;
}

/// Pinta uma mancha: cheia, só contorno, ou cheia com dobra do papel.
class BlotPainter extends CustomPainter {
  BlotPainter({
    required this.genome,
    this.t = 0,
    this.energy = 0,
    this.bleed = 0,
    this.color = MultuaColors.white,
    this.outline = false,
    this.fold = true,
  });
  final BlotGenome genome;
  final double t, energy, bleed;
  final Color color;
  final bool outline, fold;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    canvas.save();
    canvas.translate((size.width - s) / 2, (size.height - s) / 2);
    final grid = s < 64 ? 48 : (s < 160 ? 64 : 88);
    final path = blotPath(
      genome,
      s,
      t: t,
      energy: energy,
      bleed: bleed,
      grid: grid,
    );
    final paint = Paint()
      ..color = color
      ..isAntiAlias = true;
    if (outline) {
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1;
      canvas.drawPath(path, paint);
    } else {
      canvas.drawPath(path, paint);
      if (fold) {
        // A dobra do papel: fio fino no eixo, só dentro da tinta.
        canvas.save();
        canvas.clipPath(path);
        canvas.drawLine(
          Offset(s / 2, 0),
          Offset(s / 2, s),
          Paint()
            ..color = MultuaColors.black.withValues(alpha: 0.12)
            ..strokeWidth = max(0.6, s / 400),
        );
        canvas.restore();
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(BlotPainter old) =>
      old.t != t ||
      old.energy != energy ||
      old.bleed != bleed ||
      old.color != color ||
      old.outline != outline ||
      old.genome != genome;
}

/// Mancha estática (ou respirando, se [alive]) para estados vazios, cabeçalhos
/// e fundos. A mesma [seed] sempre desenha a mesma mancha.
class InkBlot extends StatefulWidget {
  const InkBlot({
    super.key,
    required this.seed,
    this.size = 44,
    this.color = MultuaColors.white,
    this.outline = false,
    this.alive = false,
  });
  final int seed;
  final double size;
  final Color color;
  final bool outline;
  final bool alive;

  @override
  State<InkBlot> createState() => _InkBlotState();
}

class _InkBlotState extends State<InkBlot> with SingleTickerProviderStateMixin {
  late BlotGenome _g = BlotGenome(widget.seed);
  AnimationController? _loop;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  void _sync() {
    if (widget.alive && _loop == null) {
      _loop = AnimationController(
        vsync: this,
        duration: const Duration(seconds: 9),
      )..repeat();
    } else if (!widget.alive && _loop != null) {
      _loop!.dispose();
      _loop = null;
    }
  }

  @override
  void didUpdateWidget(InkBlot old) {
    super.didUpdateWidget(old);
    if (old.seed != widget.seed) _g = BlotGenome(widget.seed);
    _sync();
  }

  @override
  void dispose() {
    _loop?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget paint(double t) => CustomPaint(
      size: Size.square(widget.size),
      painter: BlotPainter(
        genome: _g,
        t: t,
        color: widget.color,
        outline: widget.outline,
      ),
    );
    final loop = _loop;
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: loop == null
            ? paint(0)
            : AnimatedBuilder(
                animation: loop,
                builder: (_, _) => paint(loop.value),
              ),
      ),
    );
  }
}

/// A marca do Multua: a mancha do ícone do app, viva. Enquanto o shader não
/// carrega (ou sem suporte), mostra a imagem do ícone.
class MultuaMark extends StatelessWidget {
  const MultuaMark({super.key, this.size = 56});
  final double size;

  @override
  Widget build(BuildContext context) {
    return Tinta(
      size: size,
      look: Tinta.markLook,
      fallback: Image.asset(
        'assets/brand/blot.png',
        width: size,
        height: size,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => InkBlot(seed: Tinta.brandSeed, size: size),
      ),
    );
  }
}

/// Divisor dobrado: um fio que encontra um ponto de tinta no centro, espelhado.
class FoldDivider extends StatelessWidget {
  const FoldDivider({super.key, this.seed = 7});
  final int seed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 24,
      child: Row(
        children: [
          const Expanded(child: Divider(height: 1)),
          const SizedBox(width: 10),
          InkBlot(seed: seed, size: 22, color: MultuaColors.dim),
          const SizedBox(width: 10),
          const Expanded(child: Divider(height: 1)),
        ],
      ),
    );
  }
}
