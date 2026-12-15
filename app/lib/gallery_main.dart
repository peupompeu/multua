import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'widgets/ink_blot.dart';
import 'widgets/kaleidoscope.dart';
import 'widgets/presence.dart';
import 'widgets/ui.dart';

/// Galeria da linguagem Rorschach, para ver os elementos sem login:
///   flutter run -t lib/gallery_main.dart
void main() => runApp(const _Gallery());

class _Gallery extends StatelessWidget {
  const _Gallery();

  @override
  Widget build(BuildContext context) {
    ClonePresence.personalSeed = blotSeed('pedro');
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildMultuaTheme(),
      home: Scaffold(
        body: Stack(
          children: [
            const Positioned.fill(
              child: Opacity(opacity: 0.6, child: KaleidoField()),
            ),
            ListView(
              padding: const EdgeInsets.fromLTRB(48, 48, 48, 64),
              children: [
                const Align(
                  alignment: Alignment.centerLeft,
                  child: MultuaMark(size: 72),
                ),
                const SizedBox(height: 20),
                const Eyebrow('LINGUAGEM VISUAL'),
                const SizedBox(height: 8),
                const Text('Rorschach', style: MultuaType.pageTitle),
                const SizedBox(height: 10),
                const Text(
                  'A tinta dobrada ao meio: um lado é você, o outro é a sua Aura. '
                  'Espelhada em fatias vira caleidoscópio; dentro de si mesma, fractal.',
                  style: MultuaType.lead,
                ),
                const SizedBox(height: 36),
                const Eyebrow('PRESENÇA DA AURA'),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 32,
                  runSpacing: 24,
                  children: [
                    for (final (s, label) in const [
                      (PresenceState.idle, 'pronto'),
                      (PresenceState.thinking, 'pensando · caleidoscópio'),
                      (PresenceState.learning, 'aprendendo · fractal'),
                      (PresenceState.empty, 'em formação'),
                    ])
                      Column(
                        children: [
                          ClonePresence(size: 168, state: s),
                          const SizedBox(height: 8),
                          Text(
                            label,
                            style: const TextStyle(
                              color: MultuaColors.muted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                const SizedBox(height: 28),
                const FoldDivider(),
                const SizedBox(height: 28),
                const Eyebrow('CADA PESSOA, UMA MANCHA'),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 20,
                  runSpacing: 20,
                  children: [
                    for (final n in const [
                      'ana',
                      'bruno',
                      'carla',
                      'davi',
                      'eva',
                      'felipe',
                    ])
                      InkBlot(seed: blotSeed(n), size: 96, alive: true),
                  ],
                ),
                const SizedBox(height: 28),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Panel(
                        child: Column(
                          children: [
                            const Eyebrow('FRACTAL'),
                            const SizedBox(height: 12),
                            FractalBlot(seed: blotSeed('pedro'), size: 220),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    const Expanded(
                      child: Panel(
                        child: EmptyNote(
                          title: 'Nada para aprovar',
                          detail:
                              'Estados vazios ganham uma mancha em contorno.',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
