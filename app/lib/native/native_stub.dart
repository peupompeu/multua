import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'types.dart';

/// No navegador não há acesso ao WhatsApp, ao Mensagens, à câmera nem às fotos do Mac.
bool get nativeMac => false;

const backfillDays = 180;

NativeUnavailable _off() => NativeUnavailable('disponível no app do Mac');

Future<ReadBatch> readWhatsApp(
  int cursor, {
  int limit = 2000,
  String? path,
}) async => throw _off();
Future<ReadBatch> readIMessage(
  int cursor, {
  int limit = 2000,
  String? path,
}) async => throw _off();

class VoiceRecorder {
  Future<bool> get allowed async => false;
  Future<void> start() async => throw _off();
  Future<Uint8List?> stop() async => null;
  Stream<double> levels() => const Stream.empty();
  Future<void> dispose() async {}
}

Widget cameraPreview({
  required void Function(Future<Uint8List?> Function() capture) onReady,
}) => const SizedBox.shrink();

Future<bool> requestPhotos() async => false;
Future<List<PhotoThumb>> photoBatch(int page, {int size = 32}) async => [];

/// No navegador a conversa de apresentação é por texto.
class Speech {
  static bool get available => false;
  Stream<SpeechEvent> get events => const Stream.empty();
  Future<bool> authorize() async => false;
  Future<bool> speak(String text) async => false;
  Future<bool> play(Uint8List wav) async => false;
  Future<void> stopSpeaking() async {}
  Future<void> listen() async => throw _off();
  Future<Heard> stopListening() async => Heard('', null);
}

class LiveAudio {
  static bool get available => false;
  Stream<SpeechEvent> get events => const Stream.empty();
  Future<bool> start({bool echoCancel = true}) async => throw _off();
  Future<LiveTurn> next() async => LiveTurn(Uint8List(0), null);
  Future<Uint8List> snapshot() async => Uint8List(0);
  Future<bool> play(Uint8List wav) async => false;
  Future<bool> playPcm(Uint8List pcm, int rate) async => false;
  Future<void> stopPlaying() async {}
  Future<void> stop() async {}
}
