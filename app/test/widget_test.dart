import 'package:flutter_test/flutter_test.dart';
import 'package:multua/sse.dart';

void main() {
  test('SseParser junta pedaços e separa eventos', () {
    final p = SseParser();
    expect(p.push('event: delta\ndata: {"text":"O'), isEmpty);
    final evs = p.push('i"}\n\nevent: done\ndata: {}\n\n');
    expect(evs.length, 2);
    expect(evs[0].event, 'delta');
    expect(evs[0].data, '{"text":"Oi"}');
    expect(evs[1].event, 'done');
  });
}
