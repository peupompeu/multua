import 'dart:convert';
import 'dart:typed_data';

/// Mensagens lidas de um banco local, prontas para a importação em lote.
class ReadBatch {
  ReadBatch(this.items, this.cursor);
  final List<Map<String, dynamic>> items;

  /// Maior id lido; a próxima leitura começa depois dele.
  final int cursor;
}

class PhotoThumb {
  PhotoThumb(this.id, this.jpeg);
  final String id;
  final Uint8List jpeg;
}

class NativeUnavailable implements Exception {
  NativeUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Extrai o texto de `attributedBody` (typedstream do NSAttributedString), onde o
/// Mensagens guarda o texto das versões recentes do macOS quando `text` vem vazio.
String? textFromAttributedBody(Uint8List blob) {
  const marker = [0x4E, 0x53, 0x53, 0x74, 0x72, 0x69, 0x6E, 0x67]; // "NSString"
  outer:
  for (var i = 0; i + marker.length < blob.length; i++) {
    for (var k = 0; k < marker.length; k++) {
      if (blob[i + k] != marker[k]) continue outer;
    }
    // Depois do nome da classe vêm alguns bytes de controle e o '+' que abre a string.
    var p = i + marker.length;
    while (p < blob.length && blob[p] != 0x2B) {
      p++;
      if (p - i > 24) return null;
    }
    p++;
    if (p >= blob.length) return null;
    int len;
    if (blob[p] == 0x81 && p + 2 < blob.length) {
      len = blob[p + 1] | (blob[p + 2] << 8);
      p += 3;
    } else if (blob[p] == 0x82 && p + 4 < blob.length) {
      len = blob[p + 1] | (blob[p + 2] << 8) | (blob[p + 3] << 16);
      p += 5;
    } else {
      len = blob[p];
      p += 1;
    }
    if (p + len > blob.length) return null;
    try {
      return utf8.decode(blob.sublist(p, p + len));
    } catch (_) {
      return null;
    }
  }
  return null;
}

/// O que a escuta devolve: texto reconhecido no aparelho e o áudio gravado.
class Heard {
  Heard(this.text, this.audio);
  final String text;
  final Uint8List? audio;
}

/// Evento da escuta: texto parcial, nível do microfone ou erro.
sealed class SpeechEvent {}

class SpeechPartial extends SpeechEvent {
  SpeechPartial(this.text);
  final String text;
}

class SpeechLevel extends SpeechEvent {
  SpeechLevel(this.value);
  final double value;
}

class SpeechError extends SpeechEvent {
  SpeechError(this.message);
  final String message;
}

/// Um turno da pessoa na ligação: a fala em 16 kHz (para transcrever) e a
/// gravação na taxa do microfone (amostra de voz).
class LiveTurn {
  LiveTurn(this.speech, this.record);
  final Uint8List speech;
  final Uint8List? record;

  /// Segundos de fala no WAV de 16 kHz.
  double get seconds => speech.length <= 44 ? 0 : (speech.length - 44) / 32000;
}

/// Põe o cabeçalho WAV num PCM 16 bits mono.
Uint8List wavFromPcm16(Uint8List pcm, int rate) {
  final b = BytesBuilder();
  void u32(int v) =>
      b.add([v & 255, (v >> 8) & 255, (v >> 16) & 255, (v >> 24) & 255]);
  void u16(int v) => b.add([v & 255, (v >> 8) & 255]);
  b.add('RIFF'.codeUnits);
  u32(36 + pcm.length);
  b.add('WAVEfmt '.codeUnits);
  u32(16);
  u16(1);
  u16(1);
  u32(rate);
  u32(rate * 2);
  u16(2);
  u16(16);
  b.add('data'.codeUnits);
  u32(pcm.length);
  b.add(pcm);
  return b.toBytes();
}
