import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Estilo da pintura. Dentro de um estilo a forma muda ao acaso o tempo todo,
/// mas o traço e a família de elementos são sempre os mesmos.
enum AuraStyle {
  aquarela('Aquarela', 'Manchas de tinta que correm e se dobram'),
  mandala('Mandala', 'Pinceladas em arco, tracinhos e gotas'),
  recortes('Recortes', 'Pedaços de papel pintado em roda'),
  nanquim('Nanquim', 'Borrões, fios e respingos');

  const AuraStyle(this.label, this.detail);
  final String label;
  final String detail;
}

/// A aura do clone: como a tinta viva dele aparece. A pessoa escolhe o estilo
/// e a cor, e pode sortear uma forma nova. Fica guardada no aparelho.
@immutable
class Aura {
  const Aura({required this.style, this.hue = 0, this.shape = 0});

  final AuraStyle style;

  /// Giro de cor, em voltas (0 a 1). 0 é a cor original do estilo.
  final double hue;

  /// Soma na semente da conta: cada sorteio dá outra forma.
  final int shape;

  /// Pesos dos quatro humores do shader.
  List<double> get mood => [
    for (final s in AuraStyle.values) s == style ? 1.0 : 0.0,
  ];

  Aura copyWith({AuraStyle? style, double? hue, int? shape}) => Aura(
    style: style ?? this.style,
    hue: hue ?? this.hue,
    shape: shape ?? this.shape,
  );

  /// Cores oferecidas na tela, como giros a partir da cor do estilo.
  static const hues = <double>[0, 0.14, 0.3, 0.47, 0.64, 0.82];

  /// A aura em uso no app inteiro.
  static final current = ValueNotifier<Aura>(
    const Aura(style: AuraStyle.aquarela),
  );

  static String _key(String cloneId) => 'aura.$cloneId';

  /// Carrega a aura da conta. Sem escolha salva, o estilo sai do id: cada
  /// pessoa começa com o seu.
  static Future<void> load(String cloneId, int seed) async {
    current.value = Aura(
      style: AuraStyle.values[seed % AuraStyle.values.length],
    );
    try {
      final prefs = await SharedPreferences.getInstance();
      final parts = prefs.getString(_key(cloneId))?.split('|');
      if (parts == null || parts.length != 3) return;
      current.value = Aura(
        style: AuraStyle.values.firstWhere(
          (s) => s.name == parts[0],
          orElse: () => current.value.style,
        ),
        hue: double.tryParse(parts[1]) ?? 0,
        shape: int.tryParse(parts[2]) ?? 0,
      );
    } catch (_) {
      // Sem armazenamento (testes), vale a aura padrão.
    }
  }

  static Future<void> save(String cloneId, Aura aura) async {
    current.value = aura;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key(cloneId),
        '${aura.style.name}|${aura.hue}|${aura.shape}',
      );
    } catch (_) {}
  }

  static int randomShape() => 1 + Random().nextInt(9000);
}
