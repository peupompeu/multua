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

Future<int> memoryGb() async => 0;

Stream<SetupProgress> prepareLocalModel(String baseUrl, String model) =>
    Stream.error(_off());
