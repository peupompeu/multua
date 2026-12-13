import 'dart:io';

import 'package:camera_macos/camera_macos.dart';
import 'package:flutter/services.dart';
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
    // No macOS a pasta de cache do app pode não existir ainda.
    final dir = await (await getTemporaryDirectory()).create(recursive: true);
    _path = '${dir.path}/multua-${DateTime.now().millisecondsSinceEpoch}.wav';
    try {
      await _rec.start(
        const RecordConfig(
          encoder: AudioEncoder.wav,
          sampleRate: 16000,
          numChannels: 1,
        ),
        path: _path!,
      );
    } catch (_) {
      // Alguns microfones não aceitam 16 kHz direto: grava no formato nativo
      // (a transcrição converte depois).
      try {
        await _rec.start(
          const RecordConfig(encoder: AudioEncoder.wav, numChannels: 1),
          path: _path!,
        );
      } catch (e) {
        throw NativeUnavailable('não consegui ligar o microfone: $e');
      }
    }
    if (!await _rec.isRecording()) {
      throw NativeUnavailable(
        'o microfone não começou a gravar; feche e abra o Multua depois de autorizar',
      );
    }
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

/// Fala e escuta nativas do macOS (AVSpeechSynthesizer e reconhecimento de fala
/// no próprio Mac), usadas na conversa de apresentação.
class Speech {
  static const _m = MethodChannel('multua/speech');
  static const _e = EventChannel('multua/speech/events');
  static bool get available => Platform.isMacOS || Platform.isIOS;

  Stream<SpeechEvent>? _events;
  Stream<SpeechEvent> get events =>
      _events ??= _e.receiveBroadcastStream().map<SpeechEvent>((e) {
        final m = (e as Map).cast<String, dynamic>();
        return switch (m['type']) {
          'level' => SpeechLevel((m['value'] as num).toDouble()),
          'error' => SpeechError(m['message'] as String? ?? 'erro'),
          _ => SpeechPartial(m['text'] as String? ?? ''),
        };
      }).asBroadcastStream();

  Future<bool> authorize() async =>
      await _m.invokeMethod<bool>('authorize') ?? false;

  /// Fala e só volta quando termina (true) ou é interrompida (false).
  Future<bool> speak(String text) async =>
      await _m.invokeMethod<bool>('speak', {'text': text}) ?? false;

  /// Toca um WAV e só volta quando termina.
  Future<bool> play(Uint8List wav) async {
    // No macOS a pasta de cache do app pode não existir ainda.
    final dir = await (await getTemporaryDirectory()).create(recursive: true);
    final f = File(
      '${dir.path}/multua-fala-${DateTime.now().microsecondsSinceEpoch}.wav',
    );
    await f.writeAsBytes(wav);
    try {
      return await _m.invokeMethod<bool>('play', {'path': f.path}) ?? false;
    } finally {
      if (f.existsSync()) f.deleteSync();
    }
  }

  Future<void> stopSpeaking() => _m.invokeMethod('stopSpeaking');

  Future<void> listen() => _m.invokeMethod('listen');

  Future<Heard> stopListening() async {
    final r = (await _m.invokeMethod<Map>('stopListening'))
        ?.cast<String, dynamic>();
    final path = r?['path'] as String?;
    Uint8List? audio;
    if (path != null && path.isNotEmpty) {
      final f = File(path);
      if (f.existsSync()) {
        audio = await f.readAsBytes();
        await f.delete();
      }
    }
    return Heard(r?['text'] as String? ?? '', audio);
  }
}

/// Conversa ao vivo: microfone aberto com cancelamento de eco, reconhecimento no
/// Mac por turno e a voz do clone tocada pelo mesmo motor de áudio.
class LiveAudio {
  static const _m = MethodChannel('multua/live');
  static const _e = EventChannel('multua/live/events');
  static bool get available => Platform.isMacOS || Platform.isIOS;

  Stream<SpeechEvent>? _events;
  Stream<SpeechEvent> get events =>
      _events ??= _e.receiveBroadcastStream().map<SpeechEvent>((e) {
        final m = (e as Map).cast<String, dynamic>();
        return switch (m['type']) {
          'level' => SpeechLevel((m['value'] as num).toDouble()),
          'error' => SpeechError(m['message'] as String? ?? 'erro'),
          _ => SpeechPartial(m['text'] as String? ?? ''),
        };
      }).asBroadcastStream();

  /// Liga o microfone; true se o cancelamento de eco ficou ligado.
  /// Sem [echoCancel] grava a voz crua (amostras de treino).
  Future<bool> start({bool echoCancel = true}) async =>
      await _m.invokeMethod<bool>('start', {'echoCancel': echoCancel}) ??
      false;

  /// Fecha o turno: devolve o áudio dele em WAV 16 kHz (para o Whisper) e o WAV
  /// na taxa do microfone (amostra de voz para o treino). Já volta a ouvir.
  Future<LiveTurn> next() async {
    final r = (await _m.invokeMethod<Map>('next'))?.cast<String, dynamic>();
    final pcm = r?['pcm'] as Uint8List? ?? Uint8List(0);
    final path = r?['path'] as String?;
    Uint8List? record;
    if (path != null && path.isNotEmpty) {
      final f = File(path);
      if (f.existsSync()) {
        record = await f.readAsBytes();
        await f.delete();
      }
    }
    return LiveTurn(wavFromPcm16(pcm, (r?['rate'] as int?) ?? 16000), record);
  }

  /// O turno até agora, em WAV 16 kHz, sem fechar (para mostrar o parcial).
  Future<Uint8List> snapshot() async => wavFromPcm16(
    await _m.invokeMethod<Uint8List>('snapshot') ?? Uint8List(0),
    16000,
  );

  /// Põe um WAV na fila de fala; volta quando ele termina (false se interrompido).
  Future<bool> play(Uint8List wav) async {
    final dir = await (await getTemporaryDirectory()).create(recursive: true);
    final f = File(
      '${dir.path}/multua-ao-vivo-${DateTime.now().microsecondsSinceEpoch}.wav',
    );
    await f.writeAsBytes(wav);
    try {
      return await _m.invokeMethod<bool>('play', {'path': f.path}) ?? false;
    } finally {
      if (f.existsSync()) f.deleteSync();
    }
  }

  /// Põe na fila um pedaço de PCM 16 bits mono; volta quando ele termina de tocar.
  Future<bool> playPcm(Uint8List pcm, int rate) async =>
      await _m.invokeMethod<bool>('playPcm', {'data': pcm, 'rate': rate}) ??
      false;

  Future<void> stopPlaying() => _m.invokeMethod('stopPlaying');
  Future<void> stop() => _m.invokeMethod('stop');
}
