import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multua/models.dart';
import 'package:multua/screens/studio_screen.dart';

VoiceVersion v(double before, double after) => VoiceVersion.fromJson({
  'seconds': 60,
  'before': before,
  'similarity': after,
  'created_at': '2026-12-15T12:00:00Z',
});

void main() {
  testWidgets('mostra a semelhança atual e cada melhora', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: VoiceEvolution([v(0.74, 0.79), v(0.74, 0.74)])),
      ),
    );
    expect(find.text('Semelhança com a sua voz: 0,79'), findsOneWidget);
    expect(find.text('de 0,74 para 0,79'), findsOneWidget);
    expect(find.text('0,74 no início'), findsOneWidget);
  });
}
