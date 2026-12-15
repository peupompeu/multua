import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../local_llm.dart';
import '../models.dart';
import '../native/native.dart';
import '../theme.dart';
import '../widgets/presence.dart';

enum _Phase { connecting, ringing, listening, thinking, speaking, error }

/// Toque de chamada (425 Hz, como o telefone no Brasil): 1 s de tom, PCM 16 bits.
final Uint8List _ringTone = () {
  const rate = 24000;
  final out = ByteData(rate * 2);
  for (var i = 0; i < rate; i++) {
    final t = i / rate;
    final fade = math.min(1.0, math.min(t, 1 - t) * 50);
    final v = math.sin(2 * math.pi * 425 * t) * 0.25 * fade;
    out.setInt16(i * 2, (v * 32767).round(), Endian.little);
  }
  return out.buffer.asUint8List();
}();

/// Pedido extra ao modelo quando a conversa é falada.
const _voiceRules =
    '\n\nAgora você está numa ligação de voz com a própria pessoa que você imita. '
    'Responda como ela falaria: frases curtas e naturais, uma a três por vez, '
    'sem listas, sem markdown, sem emojis. Se ela te interromper, siga o que ela disse.';

/// Divide o texto que chega do modelo em frases prontas para falar.
class SentenceSplitter {
  final _buf = StringBuffer();

  /// Recebe um pedaço e devolve as frases que ficaram completas.
  List<String> push(String chunk) {
    _buf.write(chunk);
    final out = <String>[];
    var text = _buf.toString();
    while (true) {
      final cut = _cut(text);
      if (cut < 0) break;
      final s = text.substring(0, cut).trim();
      if (s.isNotEmpty) out.add(s);
      text = text.substring(cut);
    }
    _buf
      ..clear()
      ..write(text);
    return out;
  }

  /// O que sobrou no fim da resposta.
  String? flush() {
    final s = _buf.toString().trim();
    _buf.clear();
    return s.isEmpty ? null : s;
  }

  static final _end = RegExp(r'[.!?…]+["”»)]?\s');

  int _cut(String t) {
    // Fim de frase com pelo menos umas palavras (evita falar "Sr." sozinho).
    for (final m in _end.allMatches(t)) {
      if (m.start >= 12) return m.end;
    }
    // Frase comprida sem ponto: corta na última vírgula para não atrasar a voz.
    if (t.length > 140) {
      final c = t.lastIndexOf(', ', 140);
      if (c > 40) return c + 2;
    }
    return -1;
  }
}

/// Ligação com o próprio clone: você fala, ele responde na sua voz, frase a
/// frase, e para na hora se você falar por cima.
class LiveCallScreen extends StatefulWidget {
  const LiveCallScreen({
    super.key,
    required this.api,
    required this.local,
    required this.clone,
    this.voice,
  });
  final Api api;
  final LocalLlm local;
  final CloneProfile clone;

  /// Voz de outra pessoa (com consentimento) para esta ligação; null = a sua.
  /// Com ela, nada da ligação entra no treino do clone.
  final VoiceProfile? voice;

  @override
  State<LiveCallScreen> createState() => _LiveCallScreenState();
}

class _LiveCallScreenState extends State<LiveCallScreen> {
  final _audio = LiveAudio();
  final _history = <({String role, String content})>[];

  _Phase _phase = _Phase.connecting;
  String _heard = '';
  String _caption = '';
  String? _error;
  String? _voiceNote;
  double _level = 0;
  bool _closed = false;
  bool _ownVoice = true;
  bool _muted = false;

  /// Sem cancelamento de eco o microfone ouve o alto-falante: enquanto o clone
  /// fala, o que chega é ignorado (com fone dá para interromper).
  bool _echoCancel = true;
  Duration? _latency;
  int _measured = -1;

  int _gen = 0;
  DateTime _turnEnded = DateTime.now();
  StreamSubscription<SpeechEvent>? _sub;
  Timer? _tick;
  String? _system;
  Conversation? _conversation;
  final _started = DateTime.now();

  /// Versão do perfil da voz que atendeu: vale até o fim da ligação.
  String? _voiceVersion;

  /// A fala atual começou por cima da voz da Aura: o áudio pode ter eco dela, que
  /// soa como a pessoa, então não entra no treino da voz.
  bool _overAura = false;
  Future<void> _lastTurn = Future.value();

  /// Frases faladas em ordem; cada uma é gerada e posta na fila do áudio.
  Future<void> _chain = Future.value();

  /// Fim do último pedaço posto na fila do áudio.
  Future<bool> _lastPlay = Future.value(true);

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _closed = true;
    _gen++;
    _tick?.cancel();
    _sub?.cancel();
    _audio.stop();
    // Entre uma ligação e outra, as falas novas podem melhorar o perfil da voz.
    if (widget.voice == null && _history.isNotEmpty) {
      final api = widget.api;
      unawaited(_lastTurn.then((_) => api.refreshVoice()).catchError((_) {}));
    }
    super.dispose();
  }

  void _set(VoidCallback f) {
    if (!_closed && mounted) setState(f);
  }

  bool get _useLocal => widget.local.enabled;

  Future<void> _start() async {
    try {
      if (_useLocal) {
        _system = (await widget.api.systemPrompt()) + _voiceRules;
      } else {
        _conversation = await widget.api.newConversation();
      }
      _sub = _audio.events.listen(_onEvent);
      _echoCancel = await _audio.start();
      if (!_echoCancel) {
        _voiceNote = 'Este Mac não aceitou o cancelamento de eco; para interromper a Aura, use fone.';
      }
      _tick = Timer.periodic(
        const Duration(milliseconds: 120),
        (_) => _check(),
      );
      if (!_useLocal && _ownVoice) await _ring();
      _set(() => _phase = _Phase.listening);
    } catch (e) {
      _set(() {
        _phase = _Phase.error;
        _error = e is NativeUnavailable
            ? e.message
            : 'não consegui abrir o microfone: $e';
      });
    }
  }

  /// Chama como um telefone até a voz estar pronta: a primeira frase ("Alô?")
  /// só sai quando o modelo de voz já carregou, o que pode levar uns minutos.
  Future<void> _ring() async {
    _set(() => _phase = _Phase.ringing);
    var ringing = true;
    () async {
      while (ringing && !_closed) {
        await _audio.playPcm(_ringTone, 24000);
        for (var i = 0; i < 40 && ringing && !_closed; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    }();
    Uint8List? hello;
    int rate = 24000;
    try {
      final voice = await widget.api.liveStream(
        'Alô?',
        voice: widget.voice?.id,
        timeout: const Duration(minutes: 4),
      );
      rate = voice.rate;
      _voiceVersion = voice.version;
      final b = BytesBuilder(copy: false);
      await for (final c in voice.chunks) {
        b.add(c);
      }
      hello = b.takeBytes();
    } on ApiException catch (e) {
      _ownVoice = false;
      _voiceNote = 'Usando a voz do Multua: ${e.message}.';
    } catch (_) {
      _ownVoice = false;
      _voiceNote = 'Sua voz não respondeu; usando a voz do Multua.';
    }
    ringing = false;
    await _audio.stopPlaying();
    if (_closed) return;
    if (hello != null && hello.length > 1) {
      _set(() {
        _phase = _Phase.speaking;
        _caption = 'Alô?';
      });
      await _audio.playPcm(
        hello.length.isOdd ? hello.sublist(0, hello.length - 1) : hello,
        rate,
      );
      _set(() => _caption = '');
    }
    // O que o microfone pegou durante o toque não é fala da pessoa.
    await _audio.next();
    _voiceStart = null;
  }

  // Ouvir ----------------------------------------------------------------------

  // A transcrição é do Whisper (no Mac). Quem decide começo e fim da fala é o
  // nível do microfone: acima do ruído da sala = falando.
  double _noise = 0.2;
  DateTime? _voiceStart;
  DateTime _lastVoice = DateTime.now();
  DateTime _lastSnap = DateTime.now();
  bool _snapBusy = false;
  int _turnId = 0;

  void _onEvent(SpeechEvent e) {
    if (e is! SpeechLevel) return;
    // Mudo: o microfone segue aberto, mas nada do que chega vira fala.
    if (_muted) {
      if (_level != 0) _set(() => _level = 0);
      return;
    }
    final v = e.value;
    final now = DateTime.now();
    final loud = v > (_noise + 0.15).clamp(0.3, 0.8);
    if (!loud) {
      _noise = _noise * 0.97 + v * 0.03;
    } else if (_echoCancel || _phase != _Phase.speaking) {
      // Sem cancelamento de eco, o que se ouve enquanto o clone fala é ele mesmo.
      _lastVoice = now;
      _voiceStart ??= now;
    }
    _set(() => _level = v);
    // Falou por cima (0,35 s seguidos de voz): o clone cala e escuta.
    final start = _voiceStart;
    if (_echoCancel &&
        start != null &&
        (_phase == _Phase.speaking || _phase == _Phase.thinking) &&
        now.difference(start) > const Duration(milliseconds: 350) &&
        now.difference(_lastVoice) < const Duration(milliseconds: 150)) {
      _interrupt();
    }
  }

  void _check() {
    final start = _voiceStart;
    if (_phase != _Phase.listening || start == null) return;
    final now = DateTime.now();
    final quiet = now.difference(_lastVoice);
    // Fim de fala: 0,7 s de silêncio depois de pelo menos 0,25 s de voz.
    if (quiet > const Duration(milliseconds: 700)) {
      if (_lastVoice.difference(start) >= const Duration(milliseconds: 250)) {
        _endTurn();
      } else {
        _voiceStart = null; // um estalo, não uma fala
      }
      return;
    }
    if (now.difference(start) > const Duration(seconds: 60)) {
      _endTurn();
      return;
    }
    // Parcial: o Whisper transcreve o que já foi dito, a cada ~1 s.
    if (!_snapBusy &&
        now.difference(_lastSnap) > const Duration(milliseconds: 1000)) {
      _snapBusy = true;
      _lastSnap = now;
      final id = _turnId;
      _audio
          .snapshot()
          .then(widget.api.transcribe)
          .then((t) {
            if (id == _turnId && _phase == _Phase.listening && t.isNotEmpty) {
              _set(() => _heard = t);
            }
          })
          .catchError((_) {})
          .whenComplete(() => _snapBusy = false);
    }
  }

  Future<void> _toggleMute() async {
    _set(() => _muted = !_muted);
    _voiceStart = null;
    _turnId++;
    _set(() => _heard = '');
    // Ao voltar, joga fora o que o microfone gravou durante o mudo.
    if (!_muted && _phase == _Phase.listening) await _audio.next();
  }

  Future<void> _endTurn() async {
    final partial = _heard;
    _turnId++;
    _voiceStart = null;
    _set(() {
      _phase = _Phase.thinking;
      _caption = '';
    });
    final turn = await _audio.next();
    var text = '';
    try {
      text = (await widget.api.transcribe(turn.speech)).trim();
    } catch (_) {
      text = partial.trim();
    }
    _set(() => _heard = '');
    if (text.isEmpty) {
      _overAura = false;
      _set(() => _phase = _Phase.listening);
      return;
    }
    // Sua fala vira amostra de voz e de fala para o clone (sem segurar a ligação).
    // Com a voz de outra pessoa, quem fala pode ser ela: a API não guarda nada.
    _lastTurn = widget.api
        .liveTurn(text, _overAura ? null : turn.record, voice: widget.voice?.id)
        .catchError((_) {});
    _overAura = false;
    _history.add((role: 'user', content: text));
    _turnEnded = DateTime.now();
    _respond(++_gen, text);
  }

  void _interrupt() {
    _gen++;
    _overAura = true;
    _audio.stopPlaying();
    _chain = Future.value();
    _lastPlay = Future.value(true);
    _set(() {
      _phase = _Phase.listening;
      _caption = '';
    });
  }

  // Responder ------------------------------------------------------------------

  Stream<ChatStreamEvent> _stream(String text) {
    if (_useLocal) return widget.local.chat(_system!, _history);
    return widget.api.sendMessage(_conversation!.id, text);
  }

  /// No Mac o modelo de texto e a voz dividem o chip: juntos, a voz fica mais
  /// lenta que a fala. Então eles revezam: a resposta (curta) termina e só aí a
  /// voz começa, já em streaming (primeiro pedaço em ~0,4 s).
  static const _overlap = false;

  Future<void> _respond(int gen, String text) async {
    final splitter = SentenceSplitter();
    final reply = StringBuffer();
    final sentences = <String>[];
    void ready(String s) {
      if (_overlap) {
        _enqueue(gen, s);
      } else {
        sentences.add(s);
      }
    }

    try {
      await for (final ev in _stream(text)) {
        if (gen != _gen) return;
        switch (ev) {
          case ChatDelta(:final text):
            reply.write(text);
            splitter.push(text).forEach(ready);
          case ChatError(:final message):
            _set(() => _error = message);
          case ChatDone():
            break;
        }
      }
      final rest = splitter.flush();
      if (rest != null) ready(rest);
    } catch (e) {
      _set(
        () => _error = e is ApiException ? e.message : 'conexão interrompida',
      );
    }
    if (gen != _gen) return;
    if (reply.isNotEmpty) {
      _history.add((role: 'clone', content: reply.toString().trim()));
    }
    for (final s in sentences) {
      _enqueue(gen, s);
    }
    // Quando o último pedaço terminar de tocar, volta a ouvir.
    _chain = _chain.then((_) async {
      await _lastPlay;
      // O que o microfone pegou enquanto o clone falava (eco, respiração) não é
      // turno da pessoa: descarta e começa a ouvir do zero.
      if (gen == _gen) {
        await _audio.next();
        _heard = '';
        _voiceStart = null;
        _turnId++;
      }
      if (gen == _gen && _phase != _Phase.listening) {
        _set(() {
          _phase = _Phase.listening;
          _caption = '';
        });
      }
    });
  }

  void _enqueue(int gen, String sentence) {
    _chain = _chain.then((_) async {
      if (gen != _gen || _closed) return;
      try {
        await _speakSentence(gen, sentence);
      } catch (_) {
        // Uma frase que falhou não derruba a ligação.
      }
    });
  }

  /// Gera a frase e põe os pedaços na fila do áudio assim que chegam. Volta
  /// quando a frase inteira está na fila (não quando termina de tocar), para a
  /// próxima já começar a ser gerada.
  Future<void> _speakSentence(int gen, String sentence) async {
    var shown = false;
    void show() {
      if (shown) return;
      shown = true;
      _lastPlay.then((_) {
        if (gen != _gen) return;
        _set(() {
          if (_measured != gen) {
            _measured = gen;
            _latency = DateTime.now().difference(_turnEnded);
          }
          _phase = _Phase.speaking;
          _caption = sentence;
        });
      });
    }

    if (_ownVoice) {
      try {
        final voice = await widget.api.liveStream(
          sentence,
          voice: widget.voice?.id,
          version: _voiceVersion,
        );
        _voiceVersion ??= voice.version;
        final pending = BytesBuilder(copy: false);
        // Segura ~0,3 s no começo de cada frase para não picotar.
        // Na nuvem a voz sai com pouca folga (RTF 0,7 a 1,0): segura mais antes de tocar.
        final preroll = (voice.rate * 2 * (apiInCloud ? 0.5 : 0.3)).round();
        var started = false;
        int? odd;
        await for (var chunk in voice.chunks) {
          if (gen != _gen || _closed) return;
          if (odd != null) chunk = Uint8List.fromList([odd, ...chunk]);
          odd = chunk.length.isOdd ? chunk.last : null;
          pending.add(
            chunk.length.isOdd ? chunk.sublist(0, chunk.length - 1) : chunk,
          );
          if (!started && pending.length < preroll) continue;
          started = true;
          show();
          _lastPlay = _audio.playPcm(pending.takeBytes(), voice.rate);
        }
        if (pending.length > 0 && gen == _gen) {
          show();
          _lastPlay = _audio.playPcm(pending.takeBytes(), voice.rate);
        }
        return;
      } on ApiException catch (e) {
        // Sem a sua voz (falta amostra, identidade ou consentimento): segue com
        // a voz do Multua e diz por quê.
        _ownVoice = false;
        _set(() => _voiceNote = 'Usando a voz do Multua: ${e.message}.');
      } catch (_) {
        _ownVoice = false;
        _set(
          () => _voiceNote = 'Sua voz não respondeu; usando a voz do Multua.',
        );
      }
    }
    final Uint8List wav;
    try {
      wav = await widget.api.speak(sentence);
    } catch (_) {
      return;
    }
    if (gen != _gen || _closed) return;
    show();
    _lastPlay = _audio.play(wav);
  }

  // Tela -----------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final status = switch (_phase) {
      _Phase.connecting => 'ligando',
      _Phase.ringing => 'chamando',
      _Phase.listening when _muted => 'microfone desligado',
      _Phase.listening => _heard.isEmpty ? 'pode falar' : 'ouvindo você',
      _Phase.thinking => 'pensando',
      _Phase.speaking => 'falando',
      _Phase.error => 'não deu para ligar',
    };
    final presence = switch (_phase) {
      _Phase.thinking ||
      _Phase.connecting ||
      _Phase.ringing => PresenceState.thinking,
      _Phase.speaking => PresenceState.learning,
      _Phase.error => PresenceState.empty,
      _Phase.listening => PresenceState.idle,
    };
    return Scaffold(
      backgroundColor: MultuaColors.black,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 28),
          child: Column(
            children: [
              Row(
                children: [
                  Text(
                    widget.voice == null
                        ? widget.clone.displayName.toUpperCase()
                        : '${widget.clone.displayName} · voz de ${widget.voice!.firstName}'
                              .toUpperCase(),
                    style: MultuaType.eyebrow,
                  ),
                  const Spacer(),
                  StreamBuilder(
                    stream: Stream.periodic(const Duration(seconds: 1)),
                    builder: (context, _) {
                      final d = DateTime.now().difference(_started);
                      final m = d.inMinutes.toString().padLeft(2, '0');
                      final s = (d.inSeconds % 60).toString().padLeft(2, '0');
                      return Text('$m:$s', style: MultuaType.eyebrow);
                    },
                  ),
                ],
              ),
              const Spacer(),
              AnimatedScale(
                duration: const Duration(milliseconds: 120),
                scale: _phase == _Phase.listening ? 1 + _level * 0.12 : 1,
                child: ClonePresence(size: 220, state: presence),
              ),
              const SizedBox(height: 28),
              Text(status.toUpperCase(), style: MultuaType.eyebrow),
              const SizedBox(height: 18),
              SizedBox(
                height: 110,
                width: 640,
                child: AnimatedSwitcher(
                  duration: Motion.base,
                  child: Text(
                    _phase == _Phase.speaking
                        ? _caption
                        : _heard.isNotEmpty
                        ? '“$_heard”'
                        : '',
                    key: ValueKey('$_phase$_caption${_heard.isEmpty}'),
                    textAlign: TextAlign.center,
                    style: _phase == _Phase.speaking
                        ? MultuaType.pageTitle.copyWith(
                            fontSize: 26,
                            height: 1.3,
                          )
                        : const TextStyle(
                            color: MultuaColors.muted,
                            fontSize: 18,
                          ),
                  ),
                ),
              ),
              if (_error != null)
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: MultuaColors.error),
                ),
              const Spacer(),
              if (_voiceNote != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Text(
                    _voiceNote!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: MultuaColors.dim,
                      fontSize: 13,
                    ),
                  ),
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox(width: 76),
                  const SizedBox(width: 24),
                  Tooltip(
                    message: 'Desligar',
                    child: InkResponse(
                      onTap: () => Navigator.of(context).maybePop(),
                      radius: 44,
                      child: Container(
                        width: 76,
                        height: 76,
                        decoration: const BoxDecoration(
                          color: MultuaColors.white,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.call_end,
                          color: MultuaColors.black,
                          size: 30,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 24),
                  Tooltip(
                    message: _muted
                        ? 'Ligar o microfone'
                        : 'Desligar o microfone',
                    child: InkResponse(
                      onTap: _toggleMute,
                      radius: 38,
                      child: Container(
                        width: 76,
                        height: 76,
                        decoration: BoxDecoration(
                          color: _muted ? MultuaColors.white : null,
                          shape: BoxShape.circle,
                          border: Border.all(color: MultuaColors.hairline),
                        ),
                        child: Icon(
                          _muted ? Icons.mic_off : Icons.mic_none,
                          color: _muted
                              ? MultuaColors.black
                              : MultuaColors.white,
                          size: 28,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                _latency == null
                    ? (_useLocal ? 'Rodando neste Mac' : 'Pela nuvem')
                    : 'Respondeu em ${(_latency!.inMilliseconds / 1000).toStringAsFixed(1).replaceAll('.', ',')} s',
                style: const TextStyle(color: MultuaColors.dim, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
