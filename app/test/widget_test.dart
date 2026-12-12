import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:multua/native/types.dart';
import 'package:multua/local_llm.dart';
import 'package:multua/sse.dart';

void main() {
  test('lê o texto do attributedBody do Mensagens', () {
    List<int> blob(String text) {
      final t = utf8.encode(text);
      final len = t.length < 0x80
          ? [t.length]
          : [0x81, t.length & 0xFF, t.length >> 8];
      return [
        ...utf8.encode('streamtyped\x81NSAttributedString\x00NSObject'),
        ...utf8.encode('NSString'),
        0x01,
        0x94,
        0x84,
        0x01,
        0x2B,
        ...len,
        ...t,
        0x86,
        0x84,
      ];
    }

    expect(
      textFromAttributedBody(Uint8List.fromList(blob('Bora, chego às 8!'))),
      'Bora, chego às 8!',
    );
    final long = 'á' * 150;
    expect(textFromAttributedBody(Uint8List.fromList(blob(long))), long);
    expect(textFromAttributedBody(Uint8List.fromList([1, 2, 3])), isNull);
  });

  test('SseParser junta pedaços e separa eventos', () {
    final p = SseParser();
    expect(p.push('event: delta\ndata: {"text":"O'), isEmpty);
    final evs = p.push('i"}\n\nevent: done\ndata: {}\n\n');
    expect(evs.length, 2);
    expect(evs[0].event, 'delta');
    expect(evs[0].data, '{"text":"Oi"}');
    expect(evs[1].event, 'done');
  });

  test('ThinkStripper remove raciocínio mesmo partido em pedaços', () {
    final t = ThinkStripper();
    final out = [
      t.push('<thi'),
      t.push('nk>pensando'),
      t.push(' muito</th'),
      t.push('ink>Oi, '),
      t.push('tudo bem?'),
    ].join();
    expect(out, 'Oi, tudo bem?');
  });
}
