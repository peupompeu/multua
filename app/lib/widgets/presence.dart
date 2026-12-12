import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// Estado do clone, que muda o comportamento da presença.
enum PresenceState { idle, thinking, learning, empty }

/// A "presença" do clone: um núcleo branco arredondado cercado de anéis finos que
/// respiram. Pensando, os anéis giram e se aproximam; aprendendo, pontos orbitam;
/// sem treino, só o contorno aparece.
class ClonePresence extends StatefulWidget {
  const ClonePresence({
    super.key,
    this.size = 120,
    this.state = PresenceState.idle,
    this.initials,
  });
  final double size;
  final PresenceState state;
  final String? initials;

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
            ),
            child: Center(
              child: widget.initials == null
                  ? null
                  : Text(
                      widget.initials!,
                      style: TextStyle(
                        color: widget.state == PresenceState.empty
                            ? MultuaColors.white
                            : MultuaColors.black,
                        fontWeight: FontWeight.w700,
                        fontSize: widget.size * 0.24,
                        letterSpacing: -0.5,
                      ),
                    ),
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
  });
  final double t, energy;
  final bool learning, empty;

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

    // Núcleo: forma branca arredondada (squircle) que pulsa de leve.
    final pulse = 1 + sin(t * 2 * pi * 2) * 0.015 * (0.5 + energy);
    final core = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: c,
        width: r * 0.9 * pulse,
        height: r * 0.9 * pulse,
      ),
      Radius.circular(r * 0.3),
    );
    if (empty) {
      canvas.drawRRect(
        core,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = MultuaColors.white.withValues(alpha: 0.6),
      );
    } else {
      canvas.drawRRect(core, Paint()..color = MultuaColors.white);
    }
  }

  @override
  bool shouldRepaint(_PresencePainter old) =>
      old.t != t || old.energy != energy || old.learning != learning;
}
