import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multua/widgets/ink_blot.dart';

void main() {
  test('semente estável', () {
    expect(blotSeed('abc'), blotSeed('abc'));
    expect(blotSeed('abc'), isNot(blotSeed('abd')));
  });

  test('mancha é simétrica e cabe no quadro', () {
    for (final seed in [1, 22, blotSeed('pedro')]) {
      final p = blotPath(BlotGenome(seed), 200);
      final b = p.getBounds();
      expect(b.isEmpty, isFalse);
      expect(b.left, greaterThanOrEqualTo(0));
      expect(b.right, lessThanOrEqualTo(200));
      // Espelhada no eixo x = 100.
      expect((b.left + b.right) / 2, closeTo(100, 1.5));
    }
  });

  // Gera uma folha de prévia: BLOT_SHEET=/tmp/x.png flutter test test/ink_blot_test.dart
  test('folha de prévia', () async {
    final out = Platform.environment['BLOT_SHEET'];
    if (out == null) return;
    const cell = 220.0, cols = 6, rows = 3;
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, cell * cols, cell * rows),
      Paint()..color = const Color(0xFF000000),
    );
    for (var i = 0; i < cols * rows; i++) {
      canvas.save();
      canvas.translate((i % cols) * cell + 10, (i ~/ cols) * cell + 10);
      final row = i ~/ cols;
      BlotPainter(
        genome: BlotGenome(i % cols + 100),
        energy: row == 1 ? 1 : 0,
        t: row == 1 ? 0.3 : 0,
        bleed: row == 1 ? 1 : 0,
        outline: row == 2,
      ).paint(canvas, const Size.square(cell - 20));
      canvas.restore();
    }
    final img = await rec.endRecording().toImage(
      (cell * cols).toInt(),
      (cell * rows).toInt(),
    );
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    File(out).writeAsBytesSync(png!.buffer.asUint8List());
  });
}
