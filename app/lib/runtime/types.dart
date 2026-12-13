import 'package:flutter/foundation.dart';

/// Estado do modelo embutido no Mac.
enum RuntimePhase {
  unsupported,
  idle,
  preparing,
  downloadingServer,
  downloadingModel,
  starting,
  ready,
  paused,
  failed,
}

/// Um modelo GGUF publicado no Hugging Face. O hash vem da própria API do
/// Hugging Face (campo lfs.oid), então nada fica fixo no código além do nome.
class GgufModel {
  const GgufModel({
    required this.repo,
    required this.file,
    required this.alias,
    required this.label,
    required this.minMemoryGb,
  });
  final String repo, file, alias, label;
  final int minMemoryGb;
}

/// Modelos do maior para o menor; vale o primeiro que cabe na memória do Mac.
const ggufModels = [
  GgufModel(
    repo: 'bartowski/Qwen_Qwen3.5-9B-GGUF',
    file: 'Qwen_Qwen3.5-9B-Q4_K_M.gguf',
    alias: 'qwen3.5-9b',
    label: 'Qwen 3.5 9B',
    minMemoryGb: 12,
  ),
  GgufModel(
    repo: 'bartowski/Qwen_Qwen3.5-4B-GGUF',
    file: 'Qwen_Qwen3.5-4B-Q4_K_M.gguf',
    alias: 'qwen3.5-4b',
    label: 'Qwen 3.5 4B',
    minMemoryGb: 0,
  ),
];

/// O que as telas veem do modelo embutido.
abstract class LocalRuntimeBase extends ChangeNotifier {
  static const port = 11435;
  static const url = 'http://127.0.0.1:$port';

  RuntimePhase phase = RuntimePhase.idle;
  double? progress;
  int doneBytes = 0, totalBytes = 0;
  String? error;
  GgufModel? model;
  int? memoryGb;

  bool get ready => phase == RuntimePhase.ready;
  bool get busy => switch (phase) {
    RuntimePhase.preparing ||
    RuntimePhase.downloadingServer ||
    RuntimePhase.downloadingModel ||
    RuntimePhase.starting => true,
    _ => false,
  };

  Future<void> ensure();
  void pause();
  Future<void> stop();
  Future<void> remove();
}
