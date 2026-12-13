/// Modelo de texto embutido no app do Mac (llama.cpp + Qwen 3.5 em GGUF).
library;

export 'runtime/local_runtime_stub.dart'
    if (dart.library.io) 'runtime/local_runtime_io.dart';
export 'runtime/types.dart';
