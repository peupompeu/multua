import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera_macos/camera_macos.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:record/record.dart';
import 'package:sqlite3/sqlite3.dart';

import 'types.dart';

bool get nativeMac => Platform.isMacOS;

/// Segundos entre 1/1/1970 e 1/1/2001 (época do Core Data e do Mensagens).
const _appleEpoch = 978307200;

/// Na primeira leitura, quanto do passado absorver.
const backfillDays = 180;

String get _home => Platform.environment['HOME'] ?? '';

String whatsappDbPath() =>
    '$_home/Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite';
String imessageDbPath() => '$_home/Library/Messages/chat.db';

/// Copia o banco (com o WAL) para uma pasta temporária e abre só para leitura, para
/// nunca disputar trava com o WhatsApp ou o Mensagens abertos.
Future<(Database, Directory)> _openCopy(String path) async {
  final src = File(path);
  if (!src.existsSync()) {
    throw NativeUnavailable('não achei ${src.uri.pathSegments.last} neste Mac');
  }
  final dir = await Directory.systemTemp.createTemp('multua');
  final dst = '${dir.path}/db.sqlite';
  try {
    await src.copy(dst);
    for (final ext in ['-wal', '-shm']) {
      final f = File('$path$ext');
      if (f.existsSync()) await f.copy('$dst$ext');
    }
  } on FileSystemException {
    await dir.delete(recursive: true);
    throw NativeUnavailable(
      'o macOS bloqueou a leitura: libere o Multua em Ajustes do Sistema > Privacidade e Segurança > Acesso Total ao Disco',
    );
  }
  return (sqlite3.open(dst, mode: OpenMode.readOnly), dir);
}

/// Fecha e apaga a cópia temporária (nunca o banco original).
Future<void> _closeCopy((Database, Directory) copy) async {
  copy.$1.close();
  await copy.$2.delete(recursive: true);
}

int _cutoff2001() =>
    DateTime.now().millisecondsSinceEpoch ~/ 1000 -
    _appleEpoch -
    backfillDays * 86400;

/// Mensagens enviadas pela pessoa no WhatsApp do Mac. As recebidas nem são lidas.
Future<ReadBatch> readWhatsApp(
  int cursor, {
  int limit = 2000,
  String? path,
}) async {
  final copy = await _openCopy(path ?? whatsappDbPath());
  final db = copy.$1;
  try {
    final rows = db.select(
      '''SELECT m.Z_PK AS pk, m.ZSTANZAID AS sid, m.ZTEXT AS text, m.ZMESSAGEDATE AS at,
                s.ZPARTNERNAME AS contact
         FROM ZWAMESSAGE m LEFT JOIN ZWACHATSESSION s ON s.Z_PK = m.ZCHATSESSION
         WHERE m.ZISFROMME = 1 AND m.ZTEXT IS NOT NULL AND m.Z_PK > ? AND m.ZMESSAGEDATE > ?
         ORDER BY m.Z_PK LIMIT ?''',
      [cursor, cursor == 0 ? _cutoff2001() : 0, limit],
    );
    var max = cursor;
    final items = <Map<String, dynamic>>[];
    for (final r in rows) {
      final pk = r['pk'] as int;
      if (pk > max) max = pk;
      final at = (r['at'] as num?)?.toDouble();
      items.add({
        'external_id': 'wa-${r['sid'] ?? pk}',
        'content': r['text'] as String,
        'contact': r['contact'],
        if (at != null)
          'occurred_at': DateTime.fromMillisecondsSinceEpoch(
            ((at + _appleEpoch) * 1000).round(),
            isUtc: true,
          ).toIso8601String(),
      });
    }
    return ReadBatch(items, max);
  } finally {
    await _closeCopy(copy);
  }
}

/// Mensagens enviadas pela pessoa no app Mensagens (iMessage e SMS).
Future<ReadBatch> readIMessage(
  int cursor, {
  int limit = 2000,
  String? path,
}) async {
  final copy = await _openCopy(path ?? imessageDbPath());
  final db = copy.$1;
  try {
    final rows = db.select(
      '''SELECT m.ROWID AS id, m.guid AS guid, m.text AS text, m.attributedBody AS body,
                m.date AS at, h.id AS contact
         FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id
         WHERE m.is_from_me = 1 AND m.ROWID > ? AND m.date > ?
           AND (m.text IS NOT NULL OR m.attributedBody IS NOT NULL)
         ORDER BY m.ROWID LIMIT ?''',
      [cursor, cursor == 0 ? _cutoff2001() * 1000000000 : 0, limit],
    );
    var max = cursor;
    final items = <Map<String, dynamic>>[];
    for (final r in rows) {
      final id = r['id'] as int;
      if (id > max) max = id;
      var text = r['text'] as String?;
      if ((text == null || text.isEmpty) && r['body'] is Uint8List) {
        text = textFromAttributedBody(r['body'] as Uint8List);
      }
      if (text == null || text.trim().isEmpty) continue;
      final at = r['at'] as int?;
      items.add({
        'external_id': 'im-${r['guid'] ?? id}',
        'content': text,
        'contact': r['contact'],
        if (at != null)
          'occurred_at': DateTime.fromMillisecondsSinceEpoch(
            (at ~/ 1000000) + _appleEpoch * 1000,
            isUtc: true,
          ).toIso8601String(),
      });
    }
    return ReadBatch(items, max);
  } finally {
    await _closeCopy(copy);
  }
}

/// Grava só o microfone da pessoa, em WAV mono de 16 kHz (o que a transcrição usa).
class VoiceRecorder {
  final _rec = AudioRecorder();
  String? _path;

  Future<bool> get allowed => _rec.hasPermission();

  Future<void> start() async {
    if (!await _rec.hasPermission()) {
      throw NativeUnavailable(
        'o Multua não tem permissão para usar o microfone',
      );
    }
    final dir = await getTemporaryDirectory();
    _path = '${dir.path}/multua-${DateTime.now().millisecondsSinceEpoch}.wav';
    await _rec.start(
      const RecordConfig(
        encoder: AudioEncoder.wav,
        sampleRate: 16000,
        numChannels: 1,
      ),
      path: _path!,
    );
  }

  /// Para e devolve o áudio; o arquivo temporário é apagado em seguida.
  Future<Uint8List?> stop() async {
    final path = await _rec.stop() ?? _path;
    if (path == null) return null;
    final f = File(path);
    if (!f.existsSync()) return null;
    final bytes = await f.readAsBytes();
    await f.delete();
    return bytes;
  }

  Stream<double> levels() => _rec
      .onAmplitudeChanged(const Duration(milliseconds: 120))
      .map((a) => ((a.current + 50) / 50).clamp(0.0, 1.0));

  Future<void> dispose() => _rec.dispose();
}

/// Câmera frontal ao vivo. Quando pronta, entrega uma função que tira uma foto JPEG.
Widget cameraPreview({
  required void Function(Future<Uint8List?> Function() capture) onReady,
}) {
  return CameraMacOSView(
    fit: BoxFit.cover,
    cameraMode: CameraMacOSMode.photo,
    enableAudio: false,
    pictureFormat: PictureFormat.jpg,
    resolution: PictureResolution.medium,
    onCameraInizialized: (c) =>
        onReady(() async => (await c.takePicture())?.bytes),
    onCameraLoading: (_) => const SizedBox.shrink(),
  );
}

Future<bool> requestPhotos() async =>
    (await PhotoManager.requestPermissionExtend()).hasAccess;

/// Fotos da biblioteca (a mesma do iPhone, quando o iCloud Fotos está ligado),
/// da mais recente para a mais antiga, em miniaturas de 640 px.
Future<List<PhotoThumb>> photoBatch(int page, {int size = 32}) async {
  final paths = await PhotoManager.getAssetPathList(
    type: RequestType.image,
    onlyAll: true,
  );
  if (paths.isEmpty) return [];
  final assets = await paths.first.getAssetListPaged(page: page, size: size);
  final out = <PhotoThumb>[];
  for (final a in assets) {
    final data = await a.thumbnailDataWithSize(
      const ThumbnailSize(640, 640),
      quality: 85,
    );
    if (data != null) out.add(PhotoThumb(a.id, data));
  }
  return out;
}

// Modelo de texto local ---------------------------------------------------------

/// Ollama fixo e conferido por SHA-256, baixado só quando o Mac não tem nenhum.
const _ollamaVersion = 'v0.40.22';
const _ollamaSha256 =
    '52d17a0e4611b998c30aab437361a93503e0a9d0c9dc89e8f7eec21794aaa042';
const _ollamaUrl =
    'https://github.com/ollama/ollama/releases/download/$_ollamaVersion/ollama-darwin.tgz';

/// Servidor que o próprio app subiu (fica rodando enquanto o app estiver aberto).
Process? _ollama;

Future<int> memoryGb() async {
  final r = await Process.run('/usr/sbin/sysctl', ['-n', 'hw.memsize']);
  return (int.tryParse(r.stdout.toString().trim()) ?? 0) ~/ (1 << 30);
}

Future<Directory> _ollamaDir() async =>
    Directory('${(await getApplicationSupportDirectory()).path}/ollama');

Future<String?> _findOllama() async {
  for (final p in [
    '${(await _ollamaDir()).path}/ollama',
    '/opt/homebrew/bin/ollama',
    '/usr/local/bin/ollama',
    '/Applications/Ollama.app/Contents/Resources/ollama',
  ]) {
    if (File(p).existsSync()) return p;
  }
  return null;
}

Stream<double> _downloadOllama(http.Client client) async* {
  final dir = await _ollamaDir();
  await dir.create(recursive: true);
  final tgz = File('${dir.path}/ollama-darwin.tgz');
  final res = await client.send(http.Request('GET', Uri.parse(_ollamaUrl)));
  if (res.statusCode != 200) {
    throw NativeUnavailable('não consegui baixar o Ollama (${res.statusCode})');
  }
  final total = res.contentLength ?? 0;
  final sink = tgz.openWrite();
  var got = 0;
  try {
    await for (final chunk in res.stream) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) yield got / total;
    }
  } finally {
    await sink.close();
  }
  try {
    final sum = await Process.run('/usr/bin/shasum', ['-a', '256', tgz.path]);
    if (!sum.stdout.toString().startsWith(_ollamaSha256)) {
      throw NativeUnavailable('o Ollama baixado não confere (SHA-256)');
    }
    final tar = await Process.run('/usr/bin/tar', [
      '-xzf',
      tgz.path,
      '-C',
      dir.path,
    ]);
    if (tar.exitCode != 0) {
      throw NativeUnavailable('não consegui extrair o Ollama: ${tar.stderr}');
    }
  } finally {
    if (tgz.existsSync()) await tgz.delete();
  }
}

/// Deixa o modelo de texto pronto no Mac sem a pessoa instalar nada: usa o servidor
/// que já estiver rodando; senão sobe o Ollama instalado ou baixa um para a pasta do
/// app; por fim baixa o modelo, se ele ainda não estiver no Mac.
Stream<SetupProgress> prepareLocalModel(String baseUrl, String model) async* {
  final client = http.Client();
  Future<bool> up() async {
    try {
      final r = await client
          .get(Uri.parse('$baseUrl/api/version'))
          .timeout(const Duration(seconds: 2));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<bool> hasModel() async {
    final r = await client.get(Uri.parse('$baseUrl/api/tags'));
    final list = (jsonDecode(r.body) as Map)['models'] as List? ?? const [];
    return list.any((m) => m['name'] == model || m['model'] == model);
  }

  try {
    if (!await up()) {
      var bin = await _findOllama();
      if (bin == null) {
        yield const SetupProgress('Baixando o Ollama', 0);
        await for (final f in _downloadOllama(client)) {
          yield SetupProgress('Baixando o Ollama', f);
        }
        bin = await _findOllama();
        if (bin == null) {
          throw NativeUnavailable('não consegui instalar o Ollama');
        }
      }
      yield const SetupProgress('Ligando o servidor local');
      final uri = Uri.parse(baseUrl);
      _ollama ??= await Process.start(
        bin,
        ['serve'],
        environment: {'OLLAMA_HOST': '${uri.host}:${uri.port}'},
      );
      _ollama!.exitCode.then((_) => _ollama = null);
      for (var i = 0; i < 60 && !await up(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      if (!await up()) throw NativeUnavailable('o servidor local não ligou');
    }
    if (!await hasModel()) {
      final step = 'Baixando o modelo $model';
      yield SetupProgress(step, 0);
      final res = await client.send(
        http.Request('POST', Uri.parse('$baseUrl/api/pull'))
          ..body = jsonEncode({'model': model, 'stream': true}),
      );
      if (res.statusCode != 200) {
        throw NativeUnavailable(
          'o servidor local recusou o download (${res.statusCode})',
        );
      }
      // Cada camada do modelo informa o próprio total; o progresso é a soma delas.
      final total = <String, int>{}, done = <String, int>{};
      await for (final line
          in res.stream
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        if (line.trim().isEmpty) continue;
        final ev = jsonDecode(line) as Map;
        if (ev['error'] != null) throw NativeUnavailable('${ev['error']}');
        final d = ev['digest'] as String?;
        if (d != null && ev['total'] is int) {
          total[d] = ev['total'] as int;
          done[d] = (ev['completed'] as int?) ?? 0;
          final t = total.values.fold(0, (a, b) => a + b);
          if (t > 0) {
            yield SetupProgress(step, done.values.fold(0, (a, b) => a + b) / t);
          }
        }
      }
      if (!await hasModel()) {
        throw NativeUnavailable('o download do modelo não terminou');
      }
    }
    yield const SetupProgress('Pronto', 1);
  } finally {
    client.close();
  }
}
