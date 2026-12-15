import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multua/api.dart';
import 'package:multua/screens/login_screen.dart';
import 'package:multua/theme.dart';
import 'package:multua/widgets/presence.dart';
import 'package:multua/widgets/tinta.dart';
import 'package:shared_preferences/shared_preferences.dart';

TintaLook _look(Map<String, dynamic> j) {
  double d(String k, double v) => (j[k] as num?)?.toDouble() ?? v;
  final st = j['style'] as String?;
  return TintaLook(
    seed: (j['seed'] as num?)?.toInt() ?? Tinta.brandSeed,
    style: st == null ? null : TintaStyle.values.byName(st),
    aquarela: d('aquarela', 1),
    papel: d('papel', 1),
    nanquim: d('nanquim', 1),
    energy: d('energy', 0.25),
    zoom: d('zoom', 1.5),
    fold: d('fold', 0),
    ghost: d('ghost', 0),
    spread: d('spread', 0),
    opacity: d('opacity', 1),
    disc: j['disc'] == true,
    ornament: d('ornament', 1),
  );
}

Future<void> _savePng(ui.Image img, String path) async {
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  File(path).writeAsBytesSync(data!.buffer.asUint8List());
}

Future<void> _fonts() async {
  final root =
      Platform.environment['FLUTTER_ROOT'] ?? '/home/claude/sdk/flutter';
  final dir = '$root/bin/cache/artifacts/material_fonts';
  final loader = FontLoader('Roboto');
  for (final f in ['Regular', 'Medium', 'Bold']) {
    final file = File('$dir/Roboto-$f.ttf');
    if (!file.existsSync()) return;
    loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
}

void main() {
  test('cada semente tem uma personalidade estável', () {
    expect(TintaPalette.styleOf(22), TintaPalette.styleOf(22));
    expect(TintaStyle.values.length, 7);
    for (final s in TintaStyle.values) {
      expect(TintaPalette.of(s).mix.$1, greaterThan(0));
    }
  });

  testWidgets('o shader carrega e a presença pinta em todos os estados', (
    tester,
  ) async {
    final program = await tester.runAsync(TintaProgram.load);
    expect(program, isNotNull);
    for (final s in PresenceState.values) {
      await tester.pumpWidget(
        Center(child: ClonePresence(size: 120, state: s, seed: 7)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
  });

  // Prévias e arte do ícone, fora da suíte normal:
  //   TINTA_JOBS=/tmp/jobs.json flutter test test/tinta_test.dart
  // O arquivo é uma lista de quadros. Cada um tem "out" (png), "w", "h",
  // "time" e, ou os campos de TintaLook (com "black": true para fundo preto),
  // ou "scene": "login" | "presence" para pintar os widgets de verdade.
  testWidgets('prévias', (tester) async {
    final path = Platform.environment['TINTA_JOBS'];
    if (path == null) return;
    final jobs = (jsonDecode(File(path).readAsStringSync()) as List)
        .cast<Map<String, dynamic>>();
    final program = (await tester.runAsync(TintaProgram.load))!;
    await tester.runAsync(_fonts);
    SharedPreferences.setMockInitialValues({});
    final api = (await tester.runAsync(Api.create))!;
    final key = GlobalKey();

    for (final j in jobs) {
      final w = (j['w'] as num).toDouble(), h = (j['h'] as num).toDouble();
      final time = (j['time'] as num?)?.toDouble() ?? 0;
      final out = j['out'] as String;
      final scene = j['scene'] as String?;
      if (scene == null) {
        await tester.runAsync(() async {
          final sh = program.fragmentShader();
          final rec = ui.PictureRecorder();
          final c = Canvas(rec);
          if (j['black'] == true) {
            c.drawRect(
              Rect.fromLTWH(0, 0, w, h),
              Paint()..color = const Color(0xFF000000),
            );
          }
          paintTinta(c, Size(w, h), sh, _look(j), time);
          final img = await rec.endRecording().toImage(w.toInt(), h.toInt());
          await _savePng(img, out);
          img.dispose();
          sh.dispose();
        });
        continue;
      }
      Tinta.debugTime = time;
      tester.view.physicalSize = Size(w, h);
      tester.view.devicePixelRatio = (j['dpr'] as num?)?.toDouble() ?? 1;
      final Widget body = switch (scene) {
        'login' => LoginScreen(api: api, onLoggedIn: () {}),
        _ => Scaffold(
          body: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final s in PresenceState.values)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: ClonePresence(
                      size: (j['size'] as num?)?.toDouble() ?? 200,
                      state: s,
                      seed: (j['seed'] as num?)?.toInt(),
                    ),
                  ),
              ],
            ),
          ),
        ),
      };
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            key: ValueKey(out),
            debugShowCheckedModeBanner: false,
            // Nos testes só há Roboto 400, 500 e 700: o botão usa 500.
            theme: buildMultuaTheme().copyWith(
              filledButtonTheme: FilledButtonThemeData(
                style: buildMultuaTheme().filledButtonTheme.style?.copyWith(
                  textStyle: const WidgetStatePropertyAll(
                    TextStyle(
                      fontFamily: 'Roboto',
                      fontWeight: FontWeight.w500,
                      fontSize: 16,
                    ),
                  ),
                ),
              ),
            ),
            home: body,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() async {
        final b =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final img = await b.toImage(pixelRatio: tester.view.devicePixelRatio);
        await _savePng(img, out);
        img.dispose();
      });
    }
    Tinta.debugTime = null;
    await tester.pumpWidget(const SizedBox());
    tester.view.reset();
  }, timeout: const Timeout(Duration(hours: 3)));
}
