import 'dart:math';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'ink_blot.dart';
import 'kaleidoscope.dart';
import 'living_ink.dart';
import 'watercolor.dart';

/// Estado do clone, que muda o comportamento da presença.
enum PresenceState { idle, thinking, learning, empty }

/// A "presença" do clone: uma mancha de Rorschach própria de cada pessoa,
/// cercada de anéis finos que respiram. Pensando, a tinta se agita e os anéis
/// giram; aprendendo, a mancha solta respingos e pontos orbitam; sem treino,
/// só o contorno da mancha aparece.
class ClonePresence extends StatefulWidget {
  const ClonePresence({
    super.key,
    this.size = 120,
    this.state = PresenceState.idle,
    this.initials,
    this.seed,
  });
  final double size;
  final PresenceState state;

  /// Mantido por compatibilidade: a mancha já é a identidade, não há letras.
  final String? initials;

  /// Semente da mancha. Sem ela, vale [personalSeed].
  final int? seed;

  /// Mancha da pessoa logada, para todas as presenças do app. O Shell define
  /// com o id do clone; antes do login é a mancha da marca.
  static int personalSeed = 22;

  @override
  State<ClonePresence> createState() => _ClonePresenceState();
}

class _ClonePresenceState extends State<ClonePresence>
    with TickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 6),
  )..repeat();
  late final AnimationController _energy = AnimationController(
    vsync: this,
    duration: Motion.slow,
    value: _target,
  );

  late int _genomeSeed = _seed;
  late BlotGenome _genome = BlotGenome(_genomeSeed);
  late LivingInkGenome _ink = LivingInkGenome(_genomeSeed);

  int get _seed => widget.seed ?? ClonePresence.personalSeed;

  double get _target => switch (widget.state) {
    PresenceState.thinking => 1,
    PresenceState.learning => 0.7,
    PresenceState.idle => 0.25,
    PresenceState.empty => 0,
  };

  @override
  void didUpdateWidget(ClonePresence old) {
    super.didUpdateWidget(old);
    if (_genomeSeed != _seed) {
      _genomeSeed = _seed;
      _genome = BlotGenome(_genomeSeed);
      _ink = LivingInkGenome(_genomeSeed);
    }
    if (old.state != widget.state) {
      _energy.animateTo(_target, curve: Motion.emphasized);
    }
  }

  @override
  void dispose() {
    _loop.dispose();
    _energy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: AnimatedBuilder(
          animation: Listenable.merge([_loop, _energy]),
          builder: (context, _) => CustomPaint(
            painter: _PresencePainter(
              t: _loop.value,
              energy: _energy.value,
              learning: widget.state == PresenceState.learning,
              empty: widget.state == PresenceState.empty,
              genome: _genome,
              ink: _ink,
            ),
          ),
        ),
      ),
    );
  }
}

class _PresencePainter extends CustomPainter {
  _PresencePainter({
    required this.t,
    required this.energy,
    required this.learning,
    required this.empty,
    required this.genome,
    this.ink,
  });
  final double t, energy;
  final bool learning, empty;
  final BlotGenome genome;
  final LivingInkGenome? ink;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    // Anéis: respiram em fase deslocada; com energia, encolhem e ganham brilho.
    for (var i = 0; i < 4; i++) {
      final phase = sin((t + i * 0.18) * 2 * pi);
      final radius =
          r * (0.62 + i * 0.11) * (1 - energy * 0.06) + phase * r * 0.012;
      ring.color = MultuaColors.white.withValues(
        alpha: (0.10 + energy * 0.22) * (1 - i * 0.2),
      );
      if (energy > 0.5) {
        // Pensando: arcos girando em sentidos alternados.
        final start = (i.isEven ? t : -t) * 2 * pi * (1 + i * 0.3);
        canvas.drawArc(
          Rect.fromCircle(center: c, radius: radius),
          start,
          pi * (1.1 + 0.4 * sin(t * 2 * pi)),
          false,
          ring,
        );
      } else {
        canvas.drawCircle(c, radius, ring);
      }
    }

    // Pontos em órbita ao aprender.
    if (learning) {
      final dot = Paint()..color = MultuaColors.white;
      for (var i = 0; i < 6; i++) {
        final a = (t + i / 6) * 2 * pi;
        final rr = r * (0.73 + 0.11 * (i % 3));
        canvas.drawCircle(c + Offset(cos(a), sin(a)) * rr, 1.8, dot);
      }
    }

    final g = ink;
    if (g != null && !empty) {
      _paintInk(canvas, c, r, g);
      return;
    }

    // Sem a aquarela carregada (ou em formação): a mancha em vetor.
    // Pensando: a mancha da pessoa vira caleidoscópio em volta do núcleo.
    final kal = ((energy - 0.4) / 0.6).clamp(0.0, 1.0);
    if (kal > 0 && !empty) {
      const base = 100.0;
      paintKaleidoscope(
        canvas,
        c,
        r * 0.98,
        blotPath(genome, base, grid: 40),
        base,
        slices: 8,
        t: t,
        stroke: MultuaColors.white.withValues(alpha: 0.35 * kal),
        fill: MultuaColors.white.withValues(alpha: 0.06 * kal),
      );
    }

    // Núcleo: a mancha de tinta da pessoa, dobrada no eixo.
    final side = r * 1.12;
    canvas.save();
    canvas.translate(c.dx - side / 2, c.dy - side / 2);
    if (learning && !empty) {
      // Aprendendo: cada respingo vira uma cópia da mancha (fractal).
      final grid = side < 64 ? 48 : 72;
      paintFractalBlot(
        canvas,
        genome,
        side,
        base: blotPath(
          genome,
          side,
          t: t,
          energy: energy,
          bleed: 1,
          grid: grid,
        ),
        paint: Paint()..color = MultuaColors.white,
        depth: 1,
        scale: 0.2 + 0.04 * sin(t * 2 * pi),
        spin: t * 2 * pi,
      );
    } else {
      BlotPainter(
        genome: genome,
        t: t,
        energy: energy,
        outline: empty,
        color: empty
            ? MultuaColors.white.withValues(alpha: 0.6)
            : MultuaColors.white,
      ).paint(canvas, Size.square(side));
    }
    canvas.restore();
  }

  /// A tinta viva da pessoa: os elementos das três famílias (âmbar, azul e
  /// nanquim) convivem e se revezam num ciclo lento de 90 s, igual em todas
  /// as telas. Pensando, a composição se agita e vira caleidoscópio em volta;
  /// aprendendo, ganha cópias menores de si (fractal).
  void _paintInk(Canvas canvas, Offset c, double r, LivingInkGenome g) {
    final slow = (DateTime.now().millisecondsSinceEpoch % 90000) / 90000;
    final kal = ((energy - 0.4) / 0.6).clamp(0.0, 1.0);
    final side = r * (learning ? 1.0 : 1.5);
    final base = side.clamp(80.0, 260.0);
    final rec = ui.PictureRecorder();
    paintLivingInk(Canvas(rec), g, base, t: slow, energy: energy);
    final pic = rec.endRecording();
    if (kal > 0) {
      canvas.saveLayer(
        null,
        Paint()..color = Color.fromRGBO(0, 0, 0, 0.7 * kal),
      );
      paintPictureKaleidoscope(canvas, pic, base, c, r * 0.98, t: t * 0.5);
      canvas.restore();
    }
    final rect = Rect.fromCenter(center: c, width: side, height: side);
    canvas.save();
    // Recorte redondo e suave: a composição vive dentro de um disco.
    canvas.clipPath(Path()..addOval(rect.deflate(side * 0.02)));
    paintPictureFractal(canvas, pic, base, rect, depth: learning ? 1 : 0, t: t);
    canvas.restore();
    pic.dispose();
  }

  @override
  bool shouldRepaint(_PresencePainter old) =>
      old.t != t ||
      old.energy != energy ||
      old.learning != learning ||
      old.empty != empty ||
      old.genome != genome ||
      old.ink != ink;
}
