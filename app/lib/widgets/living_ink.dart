import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'ink_blot.dart';

/// Tinta viva: elementos separados, tirados das referências do Pedro, que
/// convivem numa mesma composição simétrica e mudam o tempo todo.
///
/// Três famílias, uma por referência estudada:
///  - Âmbar (a mandala amarela): lavagens, faixas ocre, riscos laranja, pontos
///    oliva espinhosos, folhas de tracinhos, leques magenta, lente oliva e
///    miolo de aquarela com gotas, florzinhas e respingos.
///  - Azul (a colagem): cacos pontudos azul-marinho, triângulos de bolinhas e
///    de listras, folhas pintadas, colunas de papel com X fino, setas e capim.
///  - Nanquim (o preto e branco de linhas): manchas redondas no centro,
///    pirulitos de tinta em anel, raios longos com laços, rabiscos em
///    chicote, contorno ondulado e spray fino. No fundo preto o nanquim é
///    branco.
///
/// Cada elemento tem a sua própria respiração (aparece, cresce, some) e as
/// famílias se revezam devagar, sempre com um pouco de cada no quadro. Tudo é
/// espelhado em quatro (eixo vertical e horizontal); o nanquim gira em oito.
/// [t] vai de 0 a 1 e volta sem salto: toda frequência é inteira.

enum InkFamily { amber, blue, ink }

const _ochre = Color(0xFFE6B43C);
const _orange = Color(0xFFF08C24);
const _deep = Color(0xFFDC5A28);
const _olive = Color(0xFF9CA45C);
const _magenta = Color(0xFFD24BC8);
const _purple = Color(0xFF8C4BE6);
const _brown = Color(0xFFB4643C);
const _wash = Color(0xFFF0A8A0);
const _navy = Color(0xFF1E3C96);
const _cobalt = Color(0xFF2A5AD7);
const _sky = Color(0xFF6EAAF0);
const _teal = Color(0xFF2D8CA0);
const _paper = Color(0xFFDCE6F5);
const _ink = Color(0xFFF2F2F5);

typedef _Elem = void Function(_Ctx c, double presence);

class _Ctx {
  _Ctx(this.canvas, this.R, this.t, this.opacity, this.energy, this.g);
  final Canvas canvas;
  final double R, t, opacity, energy;
  final LivingInkGenome g;

  double get hair => max(0.5, R / 350) / R;
  double wave(double ph, [int f = 1]) => sin((t * f + ph) * 2 * pi);
  Color col(Color k, double a) =>
      k.withValues(alpha: (a * opacity).clamp(0.0, 1.0));

  /// Desenha [f] nos quatro quadrantes, em unidades de R.
  void quad(void Function() f) {
    for (final sx in const [1.0, -1.0]) {
      for (final sy in const [1.0, -1.0]) {
        canvas.save();
        canvas.translate(R, R);
        canvas.scale(sx * R, sy * R);
        f();
        canvas.restore();
      }
    }
  }

  /// Desenha [f] em [n] fatias giradas, espelhando as ímpares.
  void radial(int n, void Function() f) {
    for (var i = 0; i < n; i++) {
      canvas.save();
      canvas.translate(R, R);
      canvas.rotate(i * 2 * pi / n);
      canvas.scale(i.isOdd ? -R : R, R);
      f();
      canvas.restore();
    }
  }

  Paint stroke(Color k, double a, double width) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = width
    ..color = col(k, a);

  Paint fill(Color k, double a) => Paint()..color = col(k, a);
}

/// Os genes de uma composição: números aleatórios estáveis por semente.
class LivingInkGenome {
  LivingInkGenome(this.seed) {
    final r = Random(seed * 2654435761 % 4294967296);
    double u(double a, double b) => a + r.nextDouble() * (b - a);
    for (var i = 0; i < 64; i++) {
      phases.add(r.nextDouble());
    }
    for (var i = 0; i < 3; i++) {
      core.add(
        BlotGenome.pour(r, cx: u(0, 0.12), cy: u(-0.15, 0.15), size: 1.6),
      );
    }
    centerMark = BlotGenome.pour(r, cx: 0.06, cy: 0, size: 0.45, fringe: 2);
    inkCore = BlotGenome.pour(r, cx: 0.1, cy: 0, size: 1.1, fringe: 1.5);
    for (var i = 0; i < 70; i++) {
      splats.add((u(0.02, 1), u(0.02, 1), u(0.002, 0.008), r.nextInt(4)));
    }
    for (var i = 0; i < 7; i++) {
      fan.add((u(-0.12, 0.12), u(-0.1, 0.1), u(0, 1)));
    }
    for (var i = 0; i < 14; i++) {
      // Cacos: ângulo, distância, comprimento, largura, tipo de preenchimento.
      shards.add((
        u(-0.2, 1.75),
        u(0.15, 0.75),
        u(0.12, 0.38),
        u(0.025, 0.07),
        r.nextInt(4),
      ));
    }
    for (var i = 0; i < 6; i++) {
      scribbles.add([for (var k = 0; k < 8; k++) u(-1, 1)]);
    }
    for (var i = 0; i < 90; i++) {
      spray.add((u(0, pi / 4), u(0.55, 0.98), u(0.002, 0.006)));
    }
    familyOffset = u(0, 1);
  }

  final int seed;
  final phases = <double>[];
  final core = <BlotGenome>[];
  late final BlotGenome centerMark;
  late final BlotGenome inkCore;
  final splats = <(double, double, double, int)>[];
  final fan = <(double, double, double)>[];
  final shards = <(double, double, double, double, int)>[];
  final scribbles = <List<double>>[];
  final spray = <(double, double, double)>[];
  late final double familyOffset;
}

// ---------------------------------------------------------------- Âmbar

void _washes(_Ctx c, double p) => c.quad(() {
  c.canvas.drawCircle(
    const Offset(0.45, 0.62),
    0.42,
    c.fill(_wash, 0.07 * p)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 0.12),
  );
  c.canvas.drawCircle(
    const Offset(0.62, 0),
    0.48 + 0.01 * c.wave(0.1),
    c.stroke(Colors.white, 0.08 * p, c.hair),
  );
});

void _ochreArcs(_Ctx c, double p) => c.quad(() {
  // Faixas largas que nascem na lateral e varrem para o centro, em leque.
  for (var i = 0; i < 5; i++) {
    final sweep = (0.75 + 0.08 * c.wave(i * 0.17)) * (0.45 + 0.55 * p);
    c.canvas.drawArc(
      Rect.fromCircle(
        center: Offset(1.05, 0.95 - i * 0.05),
        radius: 0.32 + i * 0.12,
      ),
      pi * 1.08 + i * 0.04,
      sweep,
      false,
      c.stroke(i.isEven ? _ochre : _orange, 0.4 * p, 0.05 - i * 0.006),
    );
  }
});

void _rules(_Ctx c, double p) => c.quad(() {
  final paint = c.stroke(_orange, 0.75 * p, c.hair * 1.6);
  for (var i = 0; i < 7; i++) {
    final x = 0.86 + i * 0.022 + 0.006 * c.wave(i * 0.11, 2);
    final y0 = 0.12 + (i % 3) * 0.05;
    final len = 0.5 + 0.38 * p;
    final path = Path()..moveTo(x, y0);
    path.quadraticBezierTo(
      x + 0.02 * c.wave(i * 0.3),
      y0 + len * 0.55,
      x - 0.01,
      y0 + len,
    );
    c.canvas.drawPath(path, paint);
  }
});

void _burrs(_Ctx c, double p) => c.quad(() {
  final center = Offset(0.62 + 0.01 * c.wave(0.4), 0.33);
  final rr = 0.04 * (0.6 + 0.4 * p) * (1 + 0.06 * c.wave(0.2, 2));
  final spike = c.stroke(_olive, 0.9 * p, c.hair * 1.2);
  for (var k = 0; k < 14; k++) {
    final a = k / 14 * 2 * pi;
    final d = Offset(cos(a), sin(a));
    c.canvas.drawLine(center + d * rr, center + d * rr * 1.35, spike);
  }
  c.canvas.drawCircle(center, rr, c.fill(_olive, 0.75 * p));
  c.canvas.drawCircle(center, rr * 0.5, c.fill(_ochre, 0.6 * p));
});

void _hatchLeaves(_Ctx c, double p) => c.quad(() {
  final cv = c.canvas;
  cv.save();
  cv.translate(0.5, 0.58);
  cv.rotate(-0.38 + 0.03 * c.wave(0.25));
  cv.scale(0.7 + 0.3 * p);
  final leaf = Path()
    ..moveTo(-0.2, 0)
    ..quadraticBezierTo(0, -0.16, 0.2, 0)
    ..quadraticBezierTo(0, 0.16, -0.2, 0)
    ..close();
  cv.drawPath(leaf, c.fill(_orange, 0.12 * p));
  cv.save();
  cv.clipPath(leaf);
  for (var row = -6; row <= 6; row++) {
    final y = row * 0.022;
    for (var k = -9; k <= 9; k++) {
      // Os tracinhos cintilam em onda ao longo da folha.
      final glow = 0.45 + 0.4 * (0.5 + 0.5 * c.wave(k * 0.06 + row * 0.04, 2));
      final x = k * 0.024 + (row.isEven ? 0 : 0.012);
      cv.drawLine(
        Offset(x, y),
        Offset(x + 0.014, y + 0.003),
        c.stroke(row.isEven ? _deep : _orange, glow * p, 0.011),
      );
    }
  }
  cv.restore();
  cv.restore();
});

void _fans(_Ctx c, double p) => c.quad(() {
  for (var i = 0; i < c.g.fan.length; i++) {
    final (dx, dy, ph) = c.g.fan[i];
    final path = Path()..moveTo(0.3 + dx * 0.3, 0.2 + dy * 0.3);
    path.cubicTo(
      0.55 + dx + 0.03 * c.wave(ph),
      0.25 + dy,
      0.62 + dx,
      0.5 + dy + 0.03 * c.wave(ph + 0.3),
      0.78 + dx * 0.5,
      0.72 + dy * 0.5,
    );
    c.canvas.drawPath(
      path,
      c.stroke(i.isEven ? _magenta : _purple, 0.7 * p, c.hair * 1.4),
    );
  }
});

void _lens(_Ctx c, double p) => c.quad(() {
  final b = (0.85 + 0.15 * p) * (1 + 0.015 * c.wave(0));
  final lens = Path()
    ..moveTo(0.56 * b, 0)
    ..quadraticBezierTo(0.42 * b, 0.42 * b, 0, 0.46 * b);
  c.canvas.drawPath(lens, c.stroke(_olive, 0.45 * p, 0.07));
  c.canvas.drawPath(
    lens,
    c.stroke(_deep, 0.35 * p, 0.012)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 0.01),
  );
  final tip = Path()
    ..moveTo(0, 0.5 * b)
    ..quadraticBezierTo(0.08, 0.5, 0.16, 0.45)
    ..lineTo(0, 0.6 * b)
    ..close();
  c.canvas.drawPath(tip, c.fill(_ochre, 0.6 * p));
});

void _amberCore(_Ctx c, double p) {
  final cv = c.canvas;
  final s = c.R * 2;
  final side = s * 0.62 * (0.8 + 0.2 * p);
  for (final sy in const [1.0, -1.0]) {
    cv.save();
    cv.translate(c.R, c.R);
    cv.scale(1, sy);
    cv.translate(-side / 2, -side / 2);
    for (var i = 0; i < c.g.core.length; i++) {
      final path = blotPath(
        c.g.core[i],
        side,
        t: (c.t * 3 + i * 0.21) % 1,
        energy: 0.3 + c.energy,
        grid: s < 160 ? 36 : 52,
      );
      final k = i == 0 ? _orange : (i == 1 ? _ochre : _deep);
      cv.drawPath(
        path,
        c.fill(k, 0.16 * p)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, side * 0.02),
      );
      cv.drawPath(path, c.fill(k, 0.22 * p));
      cv.drawPath(path, c.stroke(k, 0.5 * p, max(0.6, side * 0.01)));
    }
    cv.restore();
  }
  final mark = s * 0.3;
  for (final sy in const [1.0, -1.0]) {
    cv.save();
    cv.translate(c.R, c.R + sy * s * 0.02);
    cv.scale(1, sy);
    cv.translate(-mark / 2, -mark / 2);
    cv.drawPath(
      blotPath(c.g.centerMark, mark, t: (c.t * 2) % 1, energy: 1, grid: 32),
      c.fill(_magenta, 0.45 * p),
    );
    cv.restore();
  }
}

void _dropsAndFlowers(_Ctx c, double p) => c.quad(() {
  final cv = c.canvas;
  cv.drawCircle(
    Offset(0.16, 0.3 + 0.01 * c.wave(0.5)),
    0.04 * (0.5 + 0.5 * p),
    c.fill(_brown, 0.85 * p)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 0.008),
  );
  const flower = Offset(0.37, 0.18);
  cv.drawCircle(flower, 0.03 * p, c.fill(_orange, 0.8 * p));
  for (var k = 0; k < 8; k++) {
    final a = k / 8 * 2 * pi + c.t * 2 * pi;
    cv.drawCircle(
      flower + Offset(cos(a), sin(a)) * 0.045,
      0.006,
      c.fill(_deep, 0.8 * p),
    );
  }
});

void _splats(_Ctx c, double p) => c.quad(() {
  for (final (x, y, rr, ci) in c.g.splats) {
    final k = [_orange, _brown, _magenta, _ochre][ci];
    c.canvas.drawCircle(
      Offset(x, y),
      rr * (1 + 0.3 * c.wave(x + y, 2)),
      c.fill(k, 0.7 * p),
    );
  }
});

// ---------------------------------------------------------------- Azul

Path _tri(Offset base, Offset dir, double len, double width) {
  final n = Offset(-dir.dy, dir.dx);
  final tip = base + dir * len;
  return Path()
    ..moveTo(base.dx + n.dx * width, base.dy + n.dy * width)
    ..lineTo(base.dx - n.dx * width, base.dy - n.dy * width)
    ..lineTo(tip.dx, tip.dy)
    ..close();
}

void _shards(_Ctx c, double p) => c.quad(() {
  final cv = c.canvas;
  for (var i = 0; i < c.g.shards.length; i++) {
    final (a0, r0, len0, wid, kind) = c.g.shards[i];
    final a = a0 + 0.05 * c.wave(c.g.phases[i]);
    final dir = Offset(cos(a), sin(a));
    final base = Offset(
      0.08 + 0.8 * c.g.phases[i + 20],
      0.05 + 0.85 * c.g.phases[i + 40],
    );
    final len = len0 * (0.5 + 0.5 * p);
    final path = _tri(base, dir, len, wid);
    final color = [_navy, _cobalt, _teal, _sky][kind];
    // Sombra de papel: o corte aparece como uma borda clara.
    cv.drawPath(path, c.stroke(_paper, 0.25 * p, c.hair * 2));
    cv.drawPath(path, c.fill(color, 0.75 * p));
    if (kind == 1 || kind == 3) {
      cv.save();
      cv.clipPath(path);
      final dot = c.fill(Colors.white, 0.65 * p);
      for (var k = 1; k < 9; k++) {
        for (var j = -2; j <= 2; j++) {
          final q =
              base +
              dir * (len * k / 9) +
              Offset(-dir.dy, dir.dx) * (j * wid * 0.4);
          cv.drawCircle(q, wid * 0.11, dot);
        }
      }
      cv.restore();
    } else if (kind == 2) {
      cv.save();
      cv.clipPath(path);
      for (var k = 0; k < 10; k++) {
        final q = base + dir * (len * k / 10);
        final n = Offset(-dir.dy, dir.dx) * wid * 1.2;
        cv.drawLine(
          q - n,
          q + n + dir * 0.02,
          c.stroke(_navy, 0.8 * p, wid * 0.18),
        );
      }
      cv.restore();
    }
  }
});

void _spikes(_Ctx c, double p) => c.quad(() {
  // Os cacos longos azul-marinho que cruzam o quadro.
  final sway = 0.04 * c.wave(0.33);
  c.canvas.drawPath(
    _tri(
      const Offset(0.95, 0.85),
      Offset(cos(pi + 0.35 + sway), sin(pi + 0.35 + sway)),
      0.75 * (0.6 + 0.4 * p),
      0.05,
    ),
    c.fill(_navy, 0.85 * p),
  );
  c.canvas.drawPath(
    _tri(
      const Offset(0.7, 0.98),
      Offset(cos(-pi / 2 - 0.2 - sway), sin(-pi / 2 - 0.2 - sway)),
      0.55 * (0.6 + 0.4 * p),
      0.035,
    ),
    c.fill(_navy, 0.8 * p),
  );
});

void _spottedLeaves(_Ctx c, double p) => c.quad(() {
  final cv = c.canvas;
  cv.save();
  cv.translate(0.7, 0.62);
  cv.rotate(0.6 + 0.04 * c.wave(0.7));
  cv.scale(0.6 + 0.4 * p);
  final leaf = Path()
    ..moveTo(-0.16, 0)
    ..quadraticBezierTo(0, -0.08, 0.16, 0)
    ..quadraticBezierTo(0, 0.08, -0.16, 0)
    ..close();
  cv.drawPath(leaf, c.fill(_brown, 0.45 * p));
  cv.drawPath(leaf, c.fill(_cobalt, 0.3 * p));
  cv.save();
  cv.clipPath(leaf);
  for (var k = 0; k < 24; k++) {
    final x = -0.15 + (k % 8) * 0.04;
    final y = -0.05 + (k ~/ 8) * 0.045 + (k.isEven ? 0.01 : 0);
    cv.drawCircle(
      Offset(x, y),
      0.007 * (1 + 0.3 * c.wave(k * 0.05, 2)),
      c.fill(_paper, 0.75 * p),
    );
  }
  cv.restore();
  cv.restore();
});

void _columns(_Ctx c, double p) => c.quad(() {
  final cv = c.canvas;
  // Faixa de papel vertical curva e um X fino no centro.
  final band = Path()
    ..moveTo(0.18, 0)
    ..quadraticBezierTo(0.24 + 0.02 * c.wave(0.1), 0.25, 0.2, 0.42)
    ..lineTo(0.27, 0.42)
    ..quadraticBezierTo(0.31 + 0.02 * c.wave(0.1), 0.25, 0.26, 0)
    ..close();
  cv.drawPath(band, c.fill(_cobalt, 0.6 * p));
  for (var k = 0; k < 6; k++) {
    cv.drawLine(
      Offset(0.19 + k * 0.012, 0.02 + k * 0.05),
      Offset(0.25, 0.05 + k * 0.06),
      c.stroke(_navy, 0.7 * p, 0.008),
    );
  }
  final x = c.stroke(_sky, 0.7 * p, c.hair * 1.5);
  cv.drawLine(const Offset(0, 0), Offset(0.17, 0.2 + 0.02 * c.wave(0.4)), x);
  cv.drawArc(
    Rect.fromCircle(center: const Offset(0.0, 0.0), radius: 0.32),
    0.2,
    1.1 * p,
    false,
    c.stroke(_sky, 0.5 * p, c.hair * 1.2),
  );
});

void _chevrons(_Ctx c, double p) => c.quad(() {
  final x0 = 0.8 + 0.02 * c.wave(0.6);
  final path = Path()
    ..moveTo(x0, 0)
    ..lineTo(x0 - 0.12 * p, 0.1)
    ..lineTo(x0 - 0.06 * p, 0)
    ..close();
  c.canvas.drawPath(path, c.fill(_navy, 0.9 * p));
});

void _grass(_Ctx c, double p) => c.quad(() {
  for (var k = 0; k < 9; k++) {
    final base = Offset(0.93, 0.25 + k * 0.025);
    final a = pi + 0.5 + k * 0.08 + 0.08 * c.wave(k * 0.07, 2);
    c.canvas.drawLine(
      base,
      base + Offset(cos(a), sin(a)) * (0.12 + 0.06 * p),
      c.stroke(_sky, 0.6 * p, c.hair * 1.3),
    );
  }
});

// ---------------------------------------------------------------- Nanquim

void _inkCore(_Ctx c, double p) {
  final cv = c.canvas;
  final side = c.R * 2 * 0.34 * (0.7 + 0.3 * p);
  for (final sy in const [1.0, -1.0]) {
    cv.save();
    cv.translate(c.R, c.R);
    cv.scale(1, sy);
    cv.translate(-side / 2, -side / 2);
    cv.drawPath(
      blotPath(
        c.g.inkCore,
        side,
        t: (c.t * 2) % 1,
        energy: 0.6 + c.energy,
        grid: 40,
      ),
      c.fill(_ink, 0.95 * p),
    );
    cv.restore();
  }
  c.quad(() {
    final k = 0.6 + 0.4 * p;
    // Quatro manchas redondas em cruz e gotas menores grudadas nelas.
    final big = Offset(0.17, 0.2 + 0.012 * c.wave(0.2));
    c.canvas.drawCircle(big, 0.1 * k, c.fill(_ink, 0.95 * p));
    c.canvas.drawCircle(
      big + const Offset(-0.06, -0.1),
      0.05 * k,
      c.fill(_ink, 0.95 * p),
    );
    c.canvas.drawCircle(
      big + const Offset(0.02, 0.12),
      0.035 * k,
      c.fill(_ink, 0.95 * p),
    );
    c.canvas.drawCircle(
      Offset(0.04, 0.36 + 0.01 * c.wave(0.6, 2)),
      0.025 * k,
      c.fill(_ink, 0.9 * p),
    );
  });
}

void _lollipops(_Ctx c, double p) => c.radial(8, () {
  // Pirulitos: haste fina terminando numa gota, apontando para fora.
  for (final (r0, len, rad) in const [
    (0.42, 0.13, 0.025),
    (0.62, 0.1, 0.038),
  ]) {
    final a = -pi / 2 + 0.35 + 0.05 * c.wave(r0, 1);
    final dir = Offset(cos(a), sin(a));
    final start = dir * r0;
    final end = dir * (r0 + len * (0.6 + 0.4 * p));
    c.canvas.drawLine(start, end, c.stroke(_ink, 0.9 * p, c.hair * 3));
    c.canvas.drawCircle(end, rad * (0.6 + 0.4 * p), c.fill(_ink, 0.9 * p));
  }
});

void _spokes(_Ctx c, double p) => c.radial(8, () {
  final a = -pi / 2 + 0.2 + 0.03 * c.wave(0.15);
  final dir = Offset(cos(a), sin(a));
  c.canvas.drawLine(
    dir * 0.08,
    dir * (0.5 + 0.4 * p),
    c.stroke(_ink, 0.55 * p, c.hair),
  );
  c.canvas.save();
  c.canvas.rotate(a);
  c.canvas.drawOval(
    Rect.fromLTWH(0.15, -0.035, 0.55 * p, 0.07),
    c.stroke(_ink, 0.4 * p, c.hair),
  );
  c.canvas.restore();
});

void _scribbles(_Ctx c, double p) => c.quad(() {
  for (var i = 0; i < c.g.scribbles.length; i++) {
    final q = c.g.scribbles[i];
    Offset pt(int k) => Offset(
      (0.1 + 0.42 * (q[k] + 1)) + 0.03 * c.wave(q[k] * 0.3 + i * 0.1),
      (0.1 + 0.42 * (q[(k + 3) % 8] + 1)),
    );
    final path = Path()..moveTo(pt(0).dx * 0.9, pt(0).dy * 0.9);
    path.cubicTo(pt(1).dx, pt(1).dy, pt(2).dx, pt(2).dy, pt(3).dx, pt(3).dy);
    path.cubicTo(pt(4).dx, pt(4).dy, pt(5).dx, pt(5).dy, pt(6).dx, pt(6).dy);
    final m = path.computeMetrics().first;
    // O chicote é desenhado e apagado aos poucos.
    final grow = (0.5 + 0.5 * c.wave(c.g.phases[i + 10])) * p;
    c.canvas.drawPath(
      m.extractPath(0, m.length * grow),
      c.stroke(_ink, 0.6 * p, c.hair * 1.1),
    );
  }
});

void _outline(_Ctx c, double p) => c.quad(() {
  final path = Path()..moveTo(0, 0.9);
  for (var k = 1; k <= 20; k++) {
    final a = k / 20 * pi / 2;
    final rr = 0.88 + 0.03 * sin(a * 9 + c.t * 2 * pi) * p;
    path.lineTo(sin(a) * rr, cos(a) * rr);
  }
  c.canvas.drawPath(path, c.stroke(_ink, 0.5 * p, c.hair * 1.5));
  c.canvas.drawCircle(
    Offset(sin(0.5) * 0.9, cos(0.5) * 0.9),
    0.012 * p,
    c.fill(_ink, 0.9 * p),
  );
});

void _spray(_Ctx c, double p) => c.radial(8, () {
  for (final (a, rr, s) in c.g.spray) {
    c.canvas.drawCircle(
      Offset(cos(a - pi / 2) * rr, sin(a - pi / 2) * rr),
      s * (1 + 0.4 * c.wave(a + rr, 3)),
      c.fill(_ink, 0.55 * p),
    );
  }
});

const _elements = <(InkFamily, _Elem)>[
  (InkFamily.amber, _washes),
  (InkFamily.amber, _ochreArcs),
  (InkFamily.amber, _rules),
  (InkFamily.ink, _spray),
  (InkFamily.ink, _outline),
  (InkFamily.ink, _spokes),
  (InkFamily.blue, _spikes),
  (InkFamily.blue, _grass),
  (InkFamily.blue, _chevrons),
  (InkFamily.amber, _burrs),
  (InkFamily.amber, _hatchLeaves),
  (InkFamily.blue, _spottedLeaves),
  (InkFamily.blue, _shards),
  (InkFamily.amber, _fans),
  (InkFamily.ink, _scribbles),
  (InkFamily.amber, _lens),
  (InkFamily.blue, _columns),
  (InkFamily.amber, _amberCore),
  (InkFamily.ink, _lollipops),
  (InkFamily.ink, _inkCore),
  (InkFamily.amber, _dropsAndFlowers),
  (InkFamily.amber, _splats),
];

/// Quanto cada família aparece em [t]: elas se revezam devagar, mas nenhuma
/// some de todo. [focus] fixa uma família (para a galeria).
double familyWeight(InkFamily f, double t, double offset, {InkFamily? focus}) {
  if (focus != null) return f == focus ? 1 : 0;
  final x = 0.5 + 0.5 * cos(2 * pi * (t - f.index / 3 - offset));
  return 0.12 + 0.88 * pow(x, 1.6);
}

/// Desenha a composição num quadrado de lado [s] a partir da origem.
void paintLivingInk(
  Canvas canvas,
  LivingInkGenome g,
  double s, {
  double t = 0,
  double energy = 0,
  double opacity = 1,
  InkFamily? focus,
}) {
  final c = _Ctx(canvas, s / 2, t, opacity, energy, g);
  for (var i = 0; i < _elements.length; i++) {
    final (fam, paint) = _elements[i];
    final fw = familyWeight(fam, t, g.familyOffset, focus: focus);
    if (fw <= 0.01) continue;
    // Cada elemento respira por conta própria, em frequência inteira.
    final own = 0.5 + 0.5 * sin(2 * pi * ((i % 3 + 2) * t + g.phases[i]));
    final p = (fw * (0.45 + 0.55 * own)).clamp(0.0, 1.0);
    if (p < 0.03) continue;
    paint(c, p);
  }
}

/// Composição viva num quadrado (ou ocupando o espaço, se [size] for nulo).
class LivingInk extends StatefulWidget {
  const LivingInk({
    super.key,
    this.seed = 1,
    this.size,
    this.opacity = 1,
    this.focus,
    this.period = const Duration(seconds: 90),
  });
  final int seed;
  final double? size;
  final double opacity;
  final InkFamily? focus;
  final Duration period;

  @override
  State<LivingInk> createState() => _LivingInkState();
}

class _LivingInkState extends State<LivingInk>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: widget.period,
  )..repeat();
  late final LivingInkGenome _g = LivingInkGenome(widget.seed);

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final paint = AnimatedBuilder(
      animation: _loop,
      builder: (_, _) => CustomPaint(
        size: Size.infinite,
        painter: _LivingPainter(_g, _loop.value, widget.opacity, widget.focus),
      ),
    );
    return RepaintBoundary(
      child: widget.size == null
          ? paint
          : SizedBox.square(dimension: widget.size, child: paint),
    );
  }
}

class _LivingPainter extends CustomPainter {
  _LivingPainter(this.g, this.t, this.opacity, this.focus);
  final LivingInkGenome g;
  final double t, opacity;
  final InkFamily? focus;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    canvas.save();
    canvas.translate((size.width - s) / 2, (size.height - s) / 2);
    paintLivingInk(canvas, g, s, t: t, opacity: opacity, focus: focus);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LivingPainter old) => old.t != t;
}
