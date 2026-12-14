import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../local_llm.dart';
import '../runtime/types.dart';
import '../models.dart';
import '../native/native.dart';
import '../native/whisper_ears.dart';
import '../theme.dart';
import '../widgets/line_field.dart';
import '../widgets/presence.dart';
import '../widgets/ui.dart';
import 'live_call_screen.dart' show SentenceSplitter;

enum _Stage { intro, speaking, listening, thinking, finishing, error }

/// Criação do clone como uma conversa falada: o Multua pergunta em voz alta, a
/// pessoa responde falando, e cada resposta já vira amostra de voz e de fala. No
/// navegador (ou quando a pessoa prefere) a mesma conversa acontece por texto.
class VoiceOnboardingScreen extends StatefulWidget {
  const VoiceOnboardingScreen({
    super.key,
    required this.api,
    required this.user,
    required this.onCreated,
    this.local,
  });
  final Api api;
  final User user;
  final VoidCallback onCreated;

  /// Modelo do Mac: o app já instala enquanto a pessoa conversa.
  final LocalLlm? local;

  @override
  State<VoiceOnboardingScreen> createState() => _VoiceOnboardingScreenState();
}

class _VoiceOnboardingScreenState extends State<VoiceOnboardingScreen> {
  final _speech = Speech();
  late final _ears = WhisperEars(widget.api);
  final _recorder = VoiceRecorder();
  late final _name = TextEditingController(text: widget.user.name);
  final _typed = TextEditingController();
  final _history = <Map<String, String>>[];

  _Stage _stage = _Stage.intro;
  bool _voice = Speech.available;
  bool _nativeStt = false;
  String _line = '';
  String _partial = '';
  String? _error;
  double _level = 0;
  int _answered = 0;
  int _turns = 7;
  bool _done = false;
  bool _closed = false;

  StreamSubscription<SpeechEvent>? _sub;
  StreamSubscription<double>? _levelSub;
  Timer? _silence;
  DateTime _lastSound = DateTime.now();
  DateTime _startedListening = DateTime.now();

  @override
  void initState() {
    super.initState();
    // A voz roda numa GPU que desliga sem uso e leva até um minuto para subir:
    // acorda já, enquanto a pessoa lê a tela de abertura.
    if (_voice) {
      unawaited(widget.api.speak('Oi.').then((_) {}, onError: (_) {}));
    }
  }

  @override
  void dispose() {
    _closed = true;
    _silence?.cancel();
    _sub?.cancel();
    _levelSub?.cancel();
    _speech.stopSpeaking();
    _ears.dispose();
    _recorder.dispose();
    _name.dispose();
    _typed.dispose();
    super.dispose();
  }

  void _set(VoidCallback f) {
    if (!_closed && mounted) setState(f);
  }

  // Fluxo --------------------------------------------------------------------

  Future<void> _start({required bool voice}) async {
    _set(() {
      _voice = voice;
      _error = null;
      _stage = _Stage.thinking;
    });
    try {
      if (voice) {
        // Uma autorização só: microfone e reconhecimento de fala agora, fotos
        // junto, para nada pedir permissão de novo no meio do uso.
        // Transcrição pelo Whisper no próprio Mac.
        _nativeStt = WhisperEars.available;
        unawaited(requestPhotos().catchError((_) => false));
        if (!_nativeStt && !await _recorder.allowed) {
          throw NativeUnavailable(
            'o Multua não tem permissão para usar o microfone; ative em Ajustes do Sistema, Privacidade e Segurança, Microfone',
          );
        }
        _sub = _ears.events.listen(_onSpeech);
      }
      final r = await widget.api.interviewStart(
        displayName: _name.text.trim(),
        privacy: true,
      );
      _turns = (r['turns'] as num?)?.toInt() ?? 7;
      await _say(r['reply'] as String);
    } catch (e) {
      _fail(e);
    }
  }

  /// O Multua fala (ou mostra) a frase e, na voz, já passa a ouvir.
  Future<void> _say(String line) async {
    _history.add({'role': 'assistant', 'content': line});
    _set(() {
      _line = line;
      _partial = '';
      _stage = _Stage.speaking;
    });
    if (_voice) await _speak(line);
    if (_closed) return;
    if (_done) return _finish();
    if (_voice) {
      await _listen();
    } else {
      _set(() => _stage = _Stage.listening);
    }
  }

  /// Voz neural (Kokoro, pela API), frase a frase: a primeira
  /// já toca enquanto a próxima é gerada. Uma frase que falhar sai
  /// na voz do sistema, sem desligar a neural para o resto da conversa.
  Future<void> _speak(String line) async {
    final split = SentenceSplitter();
    final parts = [...split.push('$line '), ?split.flush()];
    // Uma de cada vez no servidor, mas a próxima já é gerada enquanto esta toca.
    final wavs = <Future<Uint8List?>>[];
    Future<void> prev = Future.value();
    for (final p in parts) {
      final f = prev.then(
        (_) => widget.api
            .speak(p)
            .then<Uint8List?>((w) => w, onError: (_) => null),
      );
      wavs.add(f);
      prev = f;
    }
    for (var i = 0; i < parts.length && !_closed; i++) {
      final wav = await wavs[i];
      if (_closed) return;
      if (wav != null) {
        try {
          if (!await _speech.play(wav)) return; // interrompida (Encerrar)
          continue;
        } catch (_) {}
      }
      await _speech.speak(parts[i]);
    }
  }

  Future<void> _listen() async {
    _set(() {
      _partial = '';
      _stage = _Stage.listening;
    });
    _lastSound = DateTime.now();
    _startedListening = DateTime.now();
    if (_nativeStt) {
      await _ears.listen();
    } else {
      await _recorder.start();
      _levelSub = _recorder.levels().listen((v) {
        _set(() => _level = v);
        if (v > 0.45) _lastSound = DateTime.now();
      });
    }
    _silence?.cancel();
    _silence = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (_stage != _Stage.listening) return;
      final now = DateTime.now();
      final quiet = now.difference(_lastSound);
      final heard = _nativeStt
          ? _partial.trim().isNotEmpty
          : now.difference(_startedListening) > const Duration(seconds: 2) &&
                _lastSound.isAfter(_startedListening);
      if ((heard && quiet > const Duration(milliseconds: 1700)) ||
          now.difference(_startedListening) > const Duration(seconds: 75) ||
          (!heard && quiet > const Duration(seconds: 14))) {
        _endTurn();
      }
    });
  }

  void _onSpeech(SpeechEvent e) {
    switch (e) {
      case SpeechPartial(:final text):
        if (text != _partial) {
          _lastSound = DateTime.now();
          _set(() => _partial = text);
        }
      case SpeechLevel(:final value):
        _set(() => _level = value);
        if (value > 0.5) _lastSound = DateTime.now();
      case SpeechError():
        break;
    }
  }

  /// Fim da fala da pessoa: manda a resposta e segue com a próxima pergunta.
  Future<void> _endTurn({String? typed}) async {
    if (_stage != _Stage.listening) return;
    _silence?.cancel();
    await _levelSub?.cancel();
    _levelSub = null;
    _set(() {
      _stage = _Stage.thinking;
      _level = 0;
    });
    String? transcript = typed;
    Uint8List? audio;
    if (typed == null && _voice) {
      if (_nativeStt) {
        // O servidor transcreve o áudio na mesma chamada da resposta: uma ida a
        // menos pela rede do celular. O parcial só vale se não houver áudio.
        final h = await _ears.stopListening(transcribe: false);
        audio = h.audio;
        if (audio == null) transcript = _partial;
      } else {
        audio = await _recorder.stop();
      }
    }
    try {
      final r = await widget.api.interviewTurn(
        List.of(_history),
        transcript: transcript?.trim().isEmpty ?? true ? null : transcript,
        audio: audio,
      );
      if (r['heard'] == true) {
        _history.add({'role': 'user', 'content': r['transcript'] as String});
        _answered = (r['answered'] as num?)?.toInt() ?? _answered + 1;
        _done = r['done'] == true;
      } else {
        // Não ouviu: a pergunta de novo não entra no histórico duas vezes.
        _history.removeLast();
        _history.add({'role': 'assistant', 'content': _line});
      }
      _typed.clear();
      await _say(r['reply'] as String);
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _finish() async {
    _set(() => _stage = _Stage.finishing);
    try {
      await widget.api.interviewFinish(_history);
      widget.onCreated();
    } catch (e) {
      _fail(e);
    }
  }

  /// Encerrar antes do fim: o que já foi dito vale.
  Future<void> _stopEarly() async {
    _silence?.cancel();
    await _speech.stopSpeaking();
    if (_stage == _Stage.listening && _voice) {
      if (_nativeStt) {
        await _ears.stopListening();
      } else {
        await _recorder.stop();
      }
    }
    await _finish();
  }

  void _fail(Object e) {
    _set(() {
      _stage = _Stage.error;
      _error = e is ApiException ? e.message : e.toString();
    });
  }

  Future<void> _switchToText() async {
    _silence?.cancel();
    await _speech.stopSpeaking();
    if (_stage == _Stage.listening) {
      if (_nativeStt) {
        await _ears.stopListening();
      } else {
        await _recorder.stop();
      }
    }
    _set(() {
      _voice = false;
      _stage = _Stage.listening;
    });
  }

  // Tela ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 900;
    return Scaffold(
      body: Stack(
        children: [
          const Positioned.fill(
            child: Opacity(opacity: 0.45, child: LineField(lines: 28)),
          ),
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(32),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: AnimatedSwitcher(
                  duration: Motion.slow,
                  switchInCurve: Motion.enter,
                  child: _stage == _Stage.intro
                      ? _intro(wide)
                      : _conversation(wide),
                ),
              ),
            ),
          ),
          const Positioned(
            left: 32,
            top: 36,
            child: Eyebrow('Multua · novo clone'),
          ),
        ],
      ),
    );
  }

  Widget _orb(double size) {
    final state = switch (_stage) {
      _Stage.thinking || _Stage.finishing => PresenceState.thinking,
      _Stage.listening => PresenceState.learning,
      _Stage.intro => PresenceState.empty,
      _ => PresenceState.idle,
    };
    return SizedBox.square(
      dimension: size * 1.35,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Anel que respira com a voz de quem está falando.
          AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: size * (1.02 + 0.3 * _level),
            height: size * (1.02 + 0.3 * _level),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: MultuaColors.white.withValues(
                  alpha: _stage == _Stage.listening ? 0.15 + 0.6 * _level : 0,
                ),
              ),
            ),
          ),
          const DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  MultuaColors.black,
                  MultuaColors.black,
                  Color(0x00000000),
                ],
                stops: [0, 0.75, 1],
              ),
            ),
          ),
          ClonePresence(size: size, state: state),
        ],
      ),
    );
  }

  Widget _intro(bool wide) {
    return Column(
      key: const ValueKey('intro'),
      mainAxisSize: MainAxisSize.min,
      children: [
        _orb(wide ? 180 : 130),
        const SizedBox(height: 22),
        Text(
          'Vamos conversar',
          style: MultuaType.pageTitle.copyWith(fontSize: 40),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 10),
        Text(
          Speech.available
              ? 'Eu pergunto em voz alta, você responde falando. Em cinco minutos já aprendo seu tom e seu jeito.'
              : 'Um papo rápido, uma pergunta por vez. No app do Mac essa conversa é por voz.',
          style: MultuaType.lead,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        SizedBox(
          width: 320,
          child: TextField(
            controller: _name,
            textAlign: TextAlign.center,
            decoration: const InputDecoration(
              labelText: 'Como seu clone vai se chamar?',
            ),
          ),
        ),
        const SizedBox(height: 24),
        const _PrivacyCard(),
        const SizedBox(height: 20),
        if (_error != null) ...[
          Text(
            _error!,
            style: const TextStyle(color: MultuaColors.error),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
        ],
        SizedBox(
          width: 320,
          child: FilledButton(
            onPressed: () => _start(voice: Speech.available),
            child: const Text('Autorizar e começar'),
          ),
        ),
        const SizedBox(height: 12),
        const Text(
          'Dá para desligar qualquer item depois, em Privacidade.',
          style: TextStyle(color: MultuaColors.dim, fontSize: 13),
          textAlign: TextAlign.center,
        ),
        if (widget.local != null) ...[
          const SizedBox(height: 18),
          _Preparing(widget.local!.runtime),
        ],
      ],
    );
  }

  Widget _conversation(bool wide) {
    final listening = _stage == _Stage.listening;
    final status = switch (_stage) {
      _Stage.speaking => 'falando',
      _Stage.listening => _voice ? 'ouvindo você' : 'sua vez',
      _Stage.thinking => 'pensando',
      _Stage.finishing => 'montando seu clone',
      _Stage.error => 'algo deu errado',
      _Stage.intro => '',
    };
    return Column(
      key: const ValueKey('conversation'),
      mainAxisSize: MainAxisSize.min,
      children: [
        _orb(wide ? 180 : 120),
        const SizedBox(height: 8),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < _turns; i++)
              AnimatedContainer(
                duration: Motion.base,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: i < _answered ? 18 : 6,
                height: 6,
                decoration: BoxDecoration(
                  color: i < _answered
                      ? MultuaColors.white
                      : MultuaColors.hairline,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Text(status.toUpperCase(), style: MultuaType.eyebrow),
        const SizedBox(height: 22),
        AnimatedSwitcher(
          duration: Motion.base,
          child: Text(
            _line,
            key: ValueKey(_line),
            style: MultuaType.pageTitle.copyWith(fontSize: 28, height: 1.25),
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 22),
        if (_voice)
          AnimatedOpacity(
            duration: Motion.base,
            opacity: _partial.isEmpty ? 0 : 1,
            child: Text(
              _partial.isEmpty ? ' ' : '“$_partial”',
              style: const TextStyle(color: MultuaColors.muted, fontSize: 17),
              textAlign: TextAlign.center,
            ),
          )
        else if (listening)
          TextField(
            controller: _typed,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            style: const TextStyle(fontSize: 18),
            decoration: const InputDecoration(
              hintText: 'Responda do seu jeito',
            ),
            onSubmitted: (v) => _endTurn(typed: v),
          ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          Text(
            _error!,
            style: const TextStyle(color: MultuaColors.error),
            textAlign: TextAlign.center,
          ),
        ],
        const SizedBox(height: 26),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            if (listening && _voice)
              FilledButton(
                onPressed: () => _endTurn(),
                child: const Text('Terminei de falar'),
              ),
            if (listening && !_voice)
              FilledButton(
                onPressed: () => _endTurn(typed: _typed.text),
                child: const Text('Responder'),
              ),
            if (_stage == _Stage.error)
              FilledButton(
                onPressed: () {
                  _set(() => _error = null);
                  _history.isEmpty
                      ? _start(voice: _voice)
                      : _say(_history.removeLast()['content']!);
                },
                child: const Text('Tentar de novo'),
              ),
            if (_voice && _stage == _Stage.error)
              TextButton(
                onPressed: _switchToText,
                child: const Text('Prefiro escrever'),
              ),
            if (_answered >= 2 && _stage != _Stage.finishing)
              TextButton(
                onPressed: _stopEarly,
                child: const Text('Encerrar e criar o clone'),
              ),
          ],
        ),
      ],
    );
  }
}

/// O que a autorização única libera, em três linhas.
class _PrivacyCard extends StatelessWidget {
  const _PrivacyCard();

  static const _items = [
    (
      Icons.graphic_eq,
      'Sua voz',
      'Seu jeito de falar, seu rosto, sua letra e as mensagens que você envia.',
    ),
    (
      Icons.auto_awesome_outlined,
      'Criar como você',
      'Voz, imagem, vídeo e letra, só quando você pedir e com marca de conteúdo sintético.',
    ),
    (
      Icons.lock_outline,
      'Só para o seu clone',
      'Seus dados servem só para ele, e você apaga tudo quando quiser. Assinaturas nunca são copiadas.',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 440,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      decoration: BoxDecoration(
        border: Border.all(color: MultuaColors.hairline),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (icon, title, detail) in _items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, size: 18, color: MultuaColors.white),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '$title. ',
                            style: const TextStyle(
                              color: MultuaColors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          TextSpan(
                            text: detail,
                            style: const TextStyle(color: MultuaColors.muted),
                          ),
                        ],
                      ),
                      style: const TextStyle(fontSize: 14, height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Uma linha discreta com o preparo do modelo do Mac, que acontece enquanto a
/// pessoa conversa. Some quando está pronto.
class _Preparing extends StatelessWidget {
  const _Preparing(this.runtime);
  final LocalRuntimeBase runtime;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: runtime,
      builder: (context, _) {
        final p = runtime.progress;
        final text = switch (runtime.phase) {
          RuntimePhase.downloadingModel || RuntimePhase.downloadingServer =>
            'Preparando o Multua neste Mac${p == null ? '' : ': ${(p * 100).round()}%'}',
          RuntimePhase.preparing ||
          RuntimePhase.starting => 'Ligando o modelo neste Mac',
          RuntimePhase.ready => 'Pronto neste Mac',
          _ => null,
        };
        if (text == null) return const SizedBox.shrink();
        return Text(
          text,
          style: const TextStyle(color: MultuaColors.dim, fontSize: 12),
          textAlign: TextAlign.center,
        );
      },
    );
  }
}
