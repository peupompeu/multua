import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../aura.dart';
import '../theme.dart';
import 'living_ink.dart';
import 'presence.dart';
import 'ui.dart';

/// Personalização da aura: estilo, cor e forma, com a pintura ao vivo.
class AuraPanel extends StatelessWidget {
  const AuraPanel({super.key, required this.cloneId});
  final String cloneId;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Aura>(
      valueListenable: Aura.current,
      builder: (context, aura, _) {
        void set(Aura a) => Aura.save(cloneId, a);
        return Panel(
          eyebrow: 'Aparência',
          title: 'A tinta da sua Aura',
          action: TextButton.icon(
            onPressed: () => set(aura.copyWith(shape: Aura.randomShape())),
            icon: const Icon(Icons.casino_outlined, size: 18),
            label: const Text('Sortear'),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 220,
                child: LivingInk(
                  seed: ClonePresence.personalSeed + aura.shape,
                  mood: aura.mood,
                  hue: aura.hue,
                ),
              ),
              const SizedBox(height: 16),
              const Eyebrow('Estilo'),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final s in AuraStyle.values)
                    ChoiceChip(
                      label: Text(s.label),
                      selected: aura.style == s,
                      onSelected: (_) => set(aura.copyWith(style: s)),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '${aura.style.detail}. A forma muda sozinha, o estilo não.',
                style: const TextStyle(color: MultuaColors.muted),
              ),
              const SizedBox(height: 18),
              const Eyebrow('Cor'),
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final h in Aura.hues)
                    _Swatch(
                      aura: aura.copyWith(hue: h),
                      selected: (aura.hue - h).abs() < 0.01,
                      onTap: () => set(aura.copyWith(hue: h)),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Amostra de cor: a cor principal do estilo, girada.
class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.aura,
    required this.selected,
    required this.onTap,
  });
  final Aura aura;
  final bool selected;
  final VoidCallback onTap;

  static const _base = {
    AuraStyle.aquarela: Color(0xFFFF2E8A),
    AuraStyle.mandala: Color(0xFFFFB81F),
    AuraStyle.recortes: Color(0xFF2E7BFF),
    AuraStyle.nanquim: Color(0xFFFFFFFF),
  };

  /// Mesmo giro do shader: em torno do eixo cinza do RGB.
  Color get _color {
    // O nanquim é branco; com cor escolhida, a tinta é tingida (como no
    // shader), a partir de um rosa.
    final c = aura.style == AuraStyle.nanquim && aura.hue != 0
        ? const Color(0xFFFF6E9A)
        : _base[aura.style]!;
    final a = aura.hue * 2 * pi;
    final co = cos(a), si = sin(a);
    const k = 0.57735;
    final r = c.r, g = c.g, b = c.b;
    final d = k * (r + g + b) * (1 - co);
    double ch(double v, double cross) =>
        (v * co + cross * si + k * d).clamp(0.0, 1.0);
    return Color.from(
      alpha: 1,
      red: ch(r, k * (b - g)),
      green: ch(g, k * (r - b)),
      blue: ch(b, k * (g - r)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: 'Cor',
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: Motion.quick,
          width: 40,
          height: 40,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? MultuaColors.white : MultuaColors.hairline,
              width: selected ? 2 : 1,
            ),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(shape: BoxShape.circle, color: _color),
          ),
        ),
      ),
    );
  }
}
