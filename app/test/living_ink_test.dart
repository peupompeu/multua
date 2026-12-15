import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multua/aura.dart';
import 'package:multua/theme.dart';
import 'package:multua/widgets/aura_panel.dart';
import 'package:multua/widgets/living_ink.dart';
import 'package:multua/widgets/presence.dart';

void main() {
  testWidgets('a tinta viva compila e pinta em todos os estados', (t) async {
    LivingInk.frozenTime = 18;
    addTearDown(() => LivingInk.frozenTime = null);
    await t.runAsync(LivingInk.program);
    final key = GlobalKey();
    await t.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: key,
          child: const ColoredBox(
            color: Color(0xFF000000),
            child: Wrap(
              children: [
                ClonePresence(size: 200),
                ClonePresence(size: 200, state: PresenceState.thinking),
                ClonePresence(size: 200, state: PresenceState.learning),
                ClonePresence(size: 200, state: PresenceState.empty),
                ClonePresence(size: 200, paper: true),
                ClonePresence(size: 46),
              ],
            ),
          ),
        ),
      ),
    );
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await t.pump();
    await t.pump(const Duration(seconds: 2));
    expect(find.byType(CustomPaint), findsWidgets);
    expect(t.takeException(), isNull);

    // Com INK_SHOT=arquivo.png, grava o que o Flutter desenhou de verdade.
    final out = Platform.environment['INK_SHOT'];
    if (out != null) {
      await t.runAsync(() async {
        final b =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final img = await b.toImage();
        final data = await img.toByteData(format: ui.ImageByteFormat.png);
        File(out).writeAsBytesSync(data!.buffer.asUint8List());
      });
    }
  });

  testWidgets('a pessoa troca o estilo e a cor da aura', (t) async {
    LivingInk.frozenTime = 18;
    addTearDown(() {
      LivingInk.frozenTime = null;
      Aura.current.value = const Aura(style: AuraStyle.aquarela);
    });
    await t.runAsync(LivingInk.program);
    t.view.physicalSize = const Size(390 * 2, 860 * 2);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    final key = GlobalKey();
    await t.pumpWidget(
      MaterialApp(
        theme: buildMultuaTheme(),
        home: Scaffold(
          body: RepaintBoundary(
            key: key,
            child: const ColoredBox(
              color: Color(0xFF000000),
              child: Padding(
                padding: EdgeInsets.all(16),
                child: AuraPanel(cloneId: 'teste'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Mandala'));
    await t.pump();
    expect(Aura.current.value.style, AuraStyle.mandala);
    await t.tap(find.text('Sortear'));
    await t.pump();
    expect(Aura.current.value.shape, isNot(0));

    final out = Platform.environment['AURA_SHOT'];
    if (out != null) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await t.runAsync(() async {
        final b =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final img = await b.toImage(pixelRatio: 2);
        final data = await img.toByteData(format: ui.ImageByteFormat.png);
        File(out).writeAsBytesSync(data!.buffer.asUint8List());
      });
    }
  });
}
