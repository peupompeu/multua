import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multua/runtime/local_runtime_io.dart';

void main() {
  late HttpServer server;
  final body = List<int>.generate(300000, (i) => i % 251);
  final hash = sha256.convert(body).toString();
  final ranges = <String?>[];
  var limitFirst = false;

  setUp(() async {
    ranges.clear();
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((req) async {
      final range = req.headers.value('range');
      if (limitFirst) {
        limitFirst = false;
        req.response
          ..statusCode = 429
          ..headers.set('retry-after', '1');
        await req.response.close();
        return;
      }
      ranges.add(range);
      var start = 0;
      if (range != null) {
        start = int.parse(range.split('=')[1].split('-')[0]);
        req.response.statusCode = 206;
      }
      req.response.add(body.sublist(start));
      await req.response.close();
    });
  });
  tearDown(() => server.close(force: true));

  Uri uri() => Uri.parse('http://127.0.0.1:${server.port}/m.gguf');

  test('baixa, retoma de onde parou e confere o SHA-256', () async {
    final dir = await Directory.systemTemp.createTemp('rt');
    final f = File('${dir.path}/m.part');
    await f.writeAsBytes(body.sublist(0, 1000));
    await LocalRuntime().download(uri(), f, body.length, hash);
    expect(ranges, ['bytes=1000-']);
    expect(await f.readAsBytes(), body);
  });

  test('apaga o arquivo quando o hash não confere', () async {
    final dir = await Directory.systemTemp.createTemp('rt');
    final f = File('${dir.path}/m.part');
    await expectLater(
      LocalRuntime().download(uri(), f, body.length, '0' * 64),
      throwsA(contains('não confere')),
    );
    expect(await f.exists(), isFalse);
  });

  test('espera e repete quando o servidor limita (429)', () async {
    final dir = await Directory.systemTemp.createTemp('rt');
    final f = File('${dir.path}/m.part');
    limitFirst = true;
    await LocalRuntime().download(uri(), f, body.length, hash);
    expect(await f.readAsBytes(), body);
  });
}
