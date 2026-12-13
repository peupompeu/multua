import 'types.dart';

/// No navegador não há modelo embutido.
class LocalRuntime extends LocalRuntimeBase {
  LocalRuntime() {
    phase = RuntimePhase.unsupported;
    error = 'o modelo embutido roda só no app do Mac';
  }

  @override
  Future<void> ensure() async {}
  @override
  void pause() {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> remove() async {}
}
