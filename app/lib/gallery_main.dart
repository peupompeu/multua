import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'widgets/ink_blot.dart';
import 'widgets/presence.dart';
import 'widgets/ui.dart';
import 'widgets/tinta.dart';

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
              child: Tinta(
                look: TintaLook(zoom: 2.2, opacity: 0.22),
                pixelRatio: 1,
                fps: 30,
              ),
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
                  'A tinta dobrada ao meio: um lado é você, o outro é o clone. '
                  'Aquarela, papel recortado e nanquim convivem na mesma dobra '
                  'e mudam o tempo todo.',
                  style: MultuaType.lead,
                ),
                const SizedBox(height: 36),
                const Eyebrow('PRESENÇA DO CLONE'),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 32,
                  runSpacing: 24,
                  children: [
                    for (final (s, label) in const [
                      (PresenceState.idle, 'pronto'),
                      (PresenceState.thinking, 'pensando · teia fractal'),
                      (PresenceState.learning, 'aprendendo · tinta se espalha'),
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
                const Eyebrow('TRÊS FAMÍLIAS DE ELEMENTOS'),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 20,
                  runSpacing: 20,
                  children: [
                    for (final (label, a, p, n) in const [
                      ('aquarela', 1.0, 0.0, 0.0),
                      ('papel', 0.12, 1.0, 0.0),
                      ('nanquim', 0.12, 0.0, 1.0),
                    ])
                      Column(
                        children: [
                          Tinta(
                            size: 300,
                            look: TintaLook(
                              style: TintaStyle.ambar,
                              aquarela: a,
                              papel: p,
                              nanquim: n,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            label,
                            style: const TextStyle(
                              color: MultuaColors.dim,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                const SizedBox(height: 28),
                const Eyebrow('JUNTAS, MUDANDO O TEMPO TODO'),
                const SizedBox(height: 16),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Tinta(size: 520, look: TintaLook(zoom: 1.6)),
                ),
                const SizedBox(height: 28),
                const Eyebrow('UMA PERSONALIDADE POR REFERÊNCIA'),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 16,
                  runSpacing: 16,
                  children: [
                    for (final st in TintaStyle.values)
                      Column(
                        children: [
                          Tinta(
                            size: 200,
                            look: TintaLook(
                              seed: 100 + st.index * 37,
                              style: st,
                              zoom: 1.4,
                              disc: true,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            st.name,
                            style: const TextStyle(
                              color: MultuaColors.dim,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                const SizedBox(height: 28),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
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
