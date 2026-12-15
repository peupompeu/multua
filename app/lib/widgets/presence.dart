import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import '../aura.dart';
import 'living_ink.dart';

/// Estado do clone, que muda o comportamento da presença.
enum PresenceState { idle, thinking, learning, empty }

/// A "presença" do clone: a tinta viva da pessoa, luminosa sobre o preto. Pensando,
/// a pintura corre mais depressa; aprendendo, solta respingos; sem treino, só
/// os fios aparecem, sem pigmento.
class ClonePresence extends StatefulWidget {
  const ClonePresence({
    super.key,
    this.size = 120,
    this.state = PresenceState.idle,
    this.initials,
    this.seed,
    this.paper = false,
  });
  final double size;
  final PresenceState state;

  /// Mantido por compatibilidade: a mancha já é a identidade, não há letras.
  final String? initials;

  /// Semente da mancha. Sem ela, vale [personalSeed].
  final int? seed;

  /// Disco de papel claro (true) ou tinta luminosa sobre o preto (false).
  final bool paper;

  /// Mancha da pessoa logada, para todas as presenças do app. O Shell define
  /// com o id do clone; antes do login é a mancha da marca.
  static int personalSeed = 22;

  @override
  State<ClonePresence> createState() => _ClonePresenceState();
}

class _ClonePresenceState extends State<ClonePresence>
    with SingleTickerProviderStateMixin {
  late final AnimationController _energy = AnimationController(
    vsync: this,
    duration: Motion.slow,
    value: _target,
  );

  double get _target => switch (widget.state) {
    PresenceState.thinking => 1,
    PresenceState.learning => 0.6,
    PresenceState.idle => 0.2,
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
    _energy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final empty = widget.state == PresenceState.empty;
    final learning = widget.state == PresenceState.learning;
    return SizedBox.square(
      dimension: widget.size,
      child: AnimatedBuilder(
        animation: Listenable.merge([_energy, Aura.current]),
        builder: (context, _) => TweenAnimationBuilder<double>(
          tween: Tween(end: empty ? 0 : 1),
          duration: Motion.slow * 2,
          curve: Motion.emphasized,
          builder: (context, ink, _) => LivingInk(
            seed:
                (widget.seed ?? ClonePresence.personalSeed) +
                Aura.current.value.shape,
            mood: Aura.current.value.mood,
            hue: Aura.current.value.hue,
            energy: _energy.value,
            ink: ink,
            splash: learning ? 1 : 0,
            paper: widget.paper,
          ),
        ),
      ),
    );
  }
}
