import 'dart:async';

import '../api.dart';
import 'native.dart';

/// Escuta com o Whisper do próprio Mac no lugar do reconhecimento do macOS.
///
/// Mesmo formato do [Speech]: [listen] liga o microfone, [events] traz o nível
/// e o texto parcial (o trecho até agora transcrito a cada segundo) e
/// [stopListening] devolve o texto final e o áudio cru da fala, na taxa do
/// microfone, para virar amostra de voz.
class WhisperEars {
  WhisperEars(this.api);
  final Api api;
  final _live = LiveAudio();
  final _partials = StreamController<SpeechEvent>.broadcast();
  StreamSubscription<SpeechEvent>? _levels;
  Timer? _tick;
  bool _busy = false;
  bool _on = false;

  static bool get available => LiveAudio.available;

  Stream<SpeechEvent> get events => _partials.stream;

  Future<void> listen() async {
    if (_on) return;
    await _live.start(echoCancel: false);
    await _live.next(); // descarta o que veio antes
    _on = true;
    _levels ??= _live.events.listen((e) {
      if (_on && e is SpeechLevel) _partials.add(e);
    });
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _partial());
  }

  Future<void> _partial() async {
    if (_busy || !_on) return;
    _busy = true;
    try {
      final wav = await _live.snapshot();
      // Menos de 0,4 s de áudio ainda não vale a ida ao Whisper.
      if (wav.length < 44 + 12800) return;
      final text = await api.transcribe(wav);
      if (_on && text.trim().isNotEmpty) _partials.add(SpeechPartial(text));
    } catch (_) {
      // O parcial é só para mostrar; o texto que vale sai no fim.
    } finally {
      _busy = false;
    }
  }

  /// Com [transcribe] falso só devolve o áudio: quem chama manda para o
  /// servidor transcrever junto com o resto, numa viagem só.
  Future<Heard> stopListening({bool transcribe = true}) async {
    if (!_on) return Heard('', null);
    _on = false;
    _tick?.cancel();
    _tick = null;
    final turn = await _live.next();
    await _live.stop();
    if (turn.seconds < 0.3) return Heard('', null);
    if (!transcribe) return Heard('', turn.record ?? turn.speech);
    var text = '';
    try {
      text = await api.transcribe(turn.speech);
    } on ApiException catch (e) {
      _partials.add(SpeechError(e.message));
    }
    return Heard(text.trim(), turn.record ?? turn.speech);
  }

  Future<void> dispose() async {
    if (_on) {
      _on = false;
      _tick?.cancel();
      await _live.stop();
    }
    await _levels?.cancel();
    await _partials.close();
  }
}
