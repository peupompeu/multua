import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:multua/native/native_io.dart';
import 'package:sqlite3/sqlite3.dart';

/// Bancos falsos com o mesmo esquema do WhatsApp e do Mensagens no Mac.
void main() {
  late Directory dir;
  final now2001 = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 978307200;

  setUp(() => dir = Directory.systemTemp.createTempSync('wa'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('WhatsApp: só as enviadas, recentes, com cursor', () async {
    final path = '${dir.path}/ChatStorage.sqlite';
    final db = sqlite3.open(path)
      ..execute(
        'CREATE TABLE ZWACHATSESSION (Z_PK INTEGER PRIMARY KEY, ZPARTNERNAME TEXT)',
      )
      ..execute(
        'CREATE TABLE ZWAMESSAGE (Z_PK INTEGER PRIMARY KEY, ZSTANZAID TEXT, ZTEXT TEXT, ZISFROMME INTEGER, ZMESSAGEDATE REAL, ZCHATSESSION INTEGER)',
      )
      ..execute("INSERT INTO ZWACHATSESSION VALUES (1, 'Bia')");
    final ins = db.prepare('INSERT INTO ZWAMESSAGE VALUES (?, ?, ?, ?, ?, 1)');
    ins.execute([1, 'A1', 'mensagem velha minha', 1, now2001 - 400 * 86400]);
    ins.execute([2, 'A2', 'Bora almoçar amanhã?', 1, now2001 - 3600]);
    ins.execute([3, 'A3', 'claro! que horas?', 0, now2001 - 3500]);
    ins.execute([4, null, 'Meio-dia tá bom', 1, now2001 - 3400]);
    ins.close();
    db.close();

    final first = await readWhatsApp(0, path: path);
    expect(first.items.map((i) => i['content']), [
      'Bora almoçar amanhã?',
      'Meio-dia tá bom',
    ]);
    expect(first.items.first['external_id'], 'wa-A2');
    expect(first.items.last['external_id'], 'wa-4');
    expect(first.items.first['contact'], 'Bia');
    expect(first.cursor, 4);
    expect((await readWhatsApp(first.cursor, path: path)).items, isEmpty);
    expect(File(path).existsSync(), isTrue);
  });

  test('Mensagens: texto e attributedBody', () async {
    final path = '${dir.path}/chat.db';
    final db = sqlite3.open(path)
      ..execute('CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT)')
      ..execute(
        'CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, date INTEGER, handle_id INTEGER, is_from_me INTEGER)',
      )
      ..execute("INSERT INTO handle VALUES (1, '+5511999990000')");
    final ns = now2001 * 1000000000;
    final body = Uint8List.fromList([
      ...'NSString'.codeUnits,
      0x01,
      0x94,
      0x84,
      0x01,
      0x2B,
      9,
      ...'Tô indo!'.runes.expand((r) => r < 128 ? [r] : [0xC3, 0xB4]),
    ]);
    final ins = db.prepare('INSERT INTO message VALUES (?, ?, ?, ?, ?, 1, ?)');
    ins.execute([1, 'g1', 'Chego em 10', null, ns, 1]);
    ins.execute([2, 'g2', null, body, ns, 1]);
    ins.execute([3, 'g3', 'recebida', null, ns, 0]);
    ins.close();
    db.close();

    final r = await readIMessage(0, path: path);
    expect(r.items.map((i) => i['content']), ['Chego em 10', 'Tô indo!']);
    expect(r.items.first['contact'], '+5511999990000');
    expect(r.cursor, 2);
  });
}
