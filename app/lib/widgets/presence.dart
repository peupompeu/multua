import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'ink_blot.dart';
import 'tinta.dart';

/// Estado do clone, que muda o comportamento da presença.
enum PresenceState { idle, thinking, learning, empty }

/// A "presença" do clone: a tinta viva de cada pessoa (uma mancha de
/// Rorschach em aquarela, papel e nanquim), cercada de anéis finos que
/// respiram. Pensando, a tinta corre mais depressa e a teia fractal se abre
/// em caleidoscópio; aprendendo, ondas de tinta se espalham e pontos orbitam;
/// sem treino, só o contorno da mancha aparece.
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
  static int personalSeed = Tinta.brandSeed;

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
    final s = widget.state;
    final small = widget.size < 72;
    final look = TintaLook(
      seed: _seed,
      // Pequena, a presença enquadra o miolo e dispensa o papel.
      zoom: small ? 1.0 : 1.2,
      papel: small ? 0 : 0.6,
      nanquim: small ? 0.5 : 1,
      ornament: small ? 0 : 1,
      energy: _target,
      fold: s == PresenceState.thinking ? 1 : 0,
      spread: s == PresenceState.learning ? 1 : 0,
      ghost: s == PresenceState.empty ? 1 : 0,
      disc: true,
    );
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: Stack(
          alignment: Alignment.center,
          fit: StackFit.expand,
          children: [
            AnimatedBuilder(
              animation: Listenable.merge([_loop, _energy]),
              builder: (context, _) => CustomPaint(
                painter: _RingsPainter(
                  t: _loop.value,
                  energy: _energy.value,
                  learning: s == PresenceState.learning,
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.all(widget.size * 0.06),
              child: Tinta(
                look: look,
                // Sem shader, a mancha em vetor de sempre.
                fallback: Center(
                  child: InkBlot(
                    seed: _seed,
                    size: widget.size * 0.5,
                    outline: s == PresenceState.empty,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Os fios brancos em volta da tinta, na linguagem do resto do app.
class _RingsPainter extends CustomPainter {
  _RingsPainter({
    required this.t,
    required this.energy,
    required this.learning,
  });
  final double t, energy;
  final bool learning;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    // Dois anéis: respiram em fase deslocada; pensando, viram arcos que giram.
    for (var i = 0; i < 2; i++) {
      final phase = sin((t + i * 0.25) * 2 * pi);
      final radius = r * (0.90 + i * 0.08) + phase * r * 0.012;
      ring.color = MultuaColors.white.withValues(
        alpha: (0.08 + energy * 0.16) * (1 - i * 0.35),
      );
      if (energy > 0.5) {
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
        final rr = r * (0.90 + 0.04 * (i % 3));
        canvas.drawCircle(c + Offset(cos(a), sin(a)) * rr, 1.6, dot);
      }
    }
  }

  @override
  bool shouldRepaint(_RingsPainter old) =>
      old.t != t || old.energy != energy || old.learning != learning;
}
