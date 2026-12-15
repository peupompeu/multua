import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';
import '../native/native.dart';
import '../native/whisper_ears.dart';
import '../theme.dart';
import '../widgets/ui.dart';

/// Aceite de uma fonte do Mac ou biométrica: diz o que é lido, o que não é, e como
/// desfazer. Devolve true só se a pessoa aceitar.
Future<bool> confirmSource(BuildContext context, AbsorbSource s) async {
  final (what, never) = switch (s.id) {
    'whatsapp_mac' => (
      'Lemos no WhatsApp deste Mac só as mensagens que você enviou, dos últimos 6 meses e as novas.',
      'Mensagens que você recebeu, fotos, áudios e contatos não são lidos.',
    ),
    'imessage_mac' => (
      'Lemos no app Mensagens deste Mac só as mensagens que você enviou, dos últimos 6 meses e as novas.',
      'Mensagens recebidas e anexos não são lidos. O macOS pode pedir Acesso Total ao Disco.',
    ),
    'voice_reading' => (
      'Você lê frases curtas em voz alta. A gravação vira referência para a voz da sua Aura.',
      'Nada é gravado fora da leitura.',
    ),
    'calls' => (
      'Quando você apertar Gravar ligação, o Mac grava só o seu microfone em trechos de um minuto. Cada trecho é transcrito e as 30 gravações mais recentes ficam como referência de voz.',
      'A voz de quem está do outro lado não é gravada. Avise a outra pessoa que a ligação está sendo gravada.',
    ),
    'face_scan' => (
      'A câmera tira algumas fotos enquanto você gira a cabeça devagar, como no Face ID.',
      'A câmera só liga durante o escaneamento.',
    ),
    'handwriting' => (
      'Você envia fotos de páginas escritas à mão por você e copia o texto de cada uma. A Aura recorta letras e palavras reais da sua letra para escrever textos novos.',
      'Use só a sua letra, ou a de quem consentiu. Assinaturas e rubricas nunca são reproduzidas.',
    ),
    'photos' => (
      'Procuramos na sua biblioteca de Fotos (a do iPhone, se o iCloud Fotos estiver ligado) imagens em que você aparece sozinho.',
      'Fotos com outras pessoas ou sem você são descartadas logo depois da comparação.',
    ),
    _ => (s.detail, ''),
  };
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('Ligar ${s.name}?'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(what),
            if (never.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(never, style: const TextStyle(color: MultuaColors.muted)),
            ],
            if (s.biometric) ...[
              const SizedBox(height: 14),
              const Text(
                'Voz, rosto e letra são dados pessoais sensíveis. Usamos só para a sua Aura, com o seu consentimento, e você pode apagar tudo a qualquer momento em Esquecer.',
                style: TextStyle(color: MultuaColors.muted, fontSize: 13),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('Agora não'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(c, true),
          child: const Text('Aceitar e ligar'),
        ),
      ],
    ),
  );
  return ok == true;
}

/// Envia a gravação de uma frase e devolve a resposta da API (kept, reason...).
typedef PhraseUpload = Future<Map<String, dynamic>> Function(
  ReadingPhrase phrase,
  Uint8List audio,
);

/// Leitura guiada: uma frase por vez, gravar, conferir, próxima.
///
/// Com `speaker`, quem lê é outra pessoa (a dona da voz que está sendo
/// cadastrada) e a primeira frase é o consentimento dela, que não dá para pular.
class ReadingDialog extends StatefulWidget {
  const ReadingDialog({
    super.key,
    required this.api,
    required this.phrases,
    this.upload,
    this.speaker,
  });
  final Api api;
  final List<ReadingPhrase> phrases;
  final PhraseUpload? upload;
  final String? speaker;

  @override
  State<ReadingDialog> createState() => _ReadingDialogState();
}

class _ReadingDialogState extends State<ReadingDialog> {
  final _rec = VoiceRecorder();
  late final _speech = WhisperEars(widget.api);

  /// Frases ainda por gravar, na ordem; pular manda a atual para o fim.
  late final List<int> _queue = [
    for (var i = 0; i < widget.phrases.length; i++)
      if (!widget.phrases[i].done) i,
  ];
  late int _doneCount = widget.phrases.length - _queue.length;
  bool _recording = false, _sending = false;
  bool? _native; // reconhecimento de fala do Mac; null = ainda não perguntado
  String? _note;
  double _level = 0;
  int _said = 0; // palavras da frase já reconhecidas
  bool _spoke = false;
  DateTime _lastSound = DateTime.now();
  StreamSubscription<double>? _levels;
  StreamSubscription<SpeechEvent>? _events;
  Timer? _watch;

  ReadingPhrase get _phrase =>
      widget.phrases[_queue.isEmpty ? 0 : _queue.first];

  @override
  void dispose() {
    _watch?.cancel();
    _levels?.cancel();
    _events?.cancel();
    _speech.dispose();
    _rec.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_recording) return _stop();
    setState(() => _note = 'Ligando o microfone…');
    try {
      _native ??= WhisperEars.available;
      if (_native!) {
        _events ??= _speech.events.listen(_onSpeech);
        await _speech.listen();
      } else {
        await _rec.start();
        _levels = _rec.levels().listen((l) {
          if (mounted) setState(() => _level = l);
        });
      }
      _said = 0;
      _spoke = false;
      _lastSound = DateTime.now();
      _watch = Timer.periodic(
        const Duration(milliseconds: 200),
        (_) => _tick(),
      );
      setState(() {
        _recording = true;
        _note = null;
      });
    } on NativeUnavailable catch (e) {
      setState(() => _note = e.message);
    } catch (e) {
      setState(() => _note = 'Não consegui gravar: $e');
    }
  }

  void _onSpeech(SpeechEvent e) {
    if (!_recording) return;
    switch (e) {
      case SpeechPartial(:final text):
        final n = spokenWords(_phrase.text, text);
        _spoke = true;
        _lastSound = DateTime.now();
        if (n != _said) setState(() => _said = n);
      case SpeechLevel(:final value):
        setState(() => _level = value);
        if (value > 0.5) {
          _spoke = true;
          _lastSound = DateTime.now();
        }
      case SpeechError():
        break;
    }
  }

  /// Fim automático: leu a frase até a última palavra e parou, ou ficou em
  /// silêncio depois de falar.
  void _tick() {
    if (!_recording || !_spoke) return;
    final quiet = DateTime.now().difference(_lastSound);
    final all = _said >= phraseWords(_phrase.text).length;
    if ((all && quiet > const Duration(milliseconds: 800)) ||
        quiet > const Duration(milliseconds: 2500)) {
      _stop(auto: true);
    }
  }

  /// Desliga o microfone e devolve o áudio (ou nada).
  Future<Uint8List?> _mic() async {
    _watch?.cancel();
    _watch = null;
    await _levels?.cancel();
    _levels = null;
    _recording = false;
    return _native == true
        ? (await _speech.stopListening()).audio
        : await _rec.stop();
  }

  /// Fechar no meio da gravação desliga o microfone e descarta a frase.
  Future<void> _close() async {
    if (_recording) await _mic();
    if (mounted) Navigator.pop(context);
  }

  void _skip() => setState(() {
    if (_queue.length > 1) _queue.add(_queue.removeAt(0));
    _note = null;
    _said = 0;
  });

  Future<void> _stop({bool auto = false}) async {
    if (!_recording) return;
    final audio = await _mic();
    if (!mounted) return;
    setState(() {
      _level = 0;
      _sending = audio != null;
    });
    if (audio == null) return;
    final phrase = _phrase;
    var next = false;
    try {
      final r = widget.upload != null
          ? await widget.upload!(phrase, audio)
          : await widget.api.uploadVoice(
              'voice_reading',
              audio,
              phraseId: phrase.id,
            );
      if (!mounted) return;
      if (r['kept'] == true) {
        setState(() {
          _queue.remove(widget.phrases.indexOf(phrase));
          _doneCount++;
          _said = 0;
          _note = phrase.consent
              ? 'Consentimento registrado. Agora umas frases curtas.'
              : r['status'] == 'active' && widget.speaker != null
              ? 'Boa. A voz de ${widget.speaker} já está pronta para usar.'
              : 'Boa. Ficou guardada.';
        });
        // Mãos livres: com o reconhecimento do Mac, já ouve a próxima.
        next = auto && _native == true && _queue.isNotEmpty;
      } else {
        setState(
          () => _note = r['reason'] as String? ?? 'Não deu, tente de novo.',
        );
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _note = e.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
    if (next && mounted) {
      await Future<void>.delayed(const Duration(milliseconds: 600));
      if (mounted && !_recording) await _toggle();
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.phrases.length;
    final finished = _queue.isEmpty;
    final phrase = _phrase;
    return Dialog(
      backgroundColor: MultuaColors.black,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: const BorderSide(color: MultuaColors.hairline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 28, 32, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Eyebrow(
                    widget.speaker == null
                        ? 'Leitura guiada · $_doneCount de $total'
                        : 'Voz de ${widget.speaker} · $_doneCount de $total',
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Fechar',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: _close,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _Progress(done: _doneCount, total: total),
              const SizedBox(height: 28),
              AnimatedSwitcher(
                duration: Motion.base,
                child: finished
                    ? Text(
                        widget.speaker == null
                            ? 'Pronto. Sua voz já tem referência suficiente.'
                            : 'Pronto. Todas as frases de ${widget.speaker} estão gravadas.',
                        key: const ValueKey('fim'),
                        style: _phraseStyle,
                      )
                    : _PhraseText(
                        key: ValueKey(phrase.id),
                        text: phrase.text,
                        said: _said,
                        live: _recording && _native == true,
                      ),
              ),
              const SizedBox(height: 10),
              Text(
                finished
                    ? 'Você pode regravar qualquer frase quando quiser.'
                    : phrase.consent
                    ? '${widget.speaker ?? 'A pessoa'} lê em voz alta, com a própria voz. Esta gravação é o consentimento de ${widget.speaker ?? 'quem lê'} e fica registrada. O código no fim muda a cada voz.'
                    : widget.speaker != null
                    ? '${widget.speaker} lê no ritmo dela, do jeito que falaria com um amigo.'
                    : 'Leia no seu ritmo, do jeito que falaria com um amigo.',
                style: const TextStyle(color: MultuaColors.muted),
              ),
              const SizedBox(height: 28),
              Center(
                child: SizedBox.square(
                  // Tamanho fixo: o nível do áudio só pulsa o anel por dentro
                  // deste espaço, sem mexer no tamanho da janela.
                  dimension: 116,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      AnimatedScale(
                        duration: Motion.quick,
                        scale: 1 + _level * 0.33,
                        child: Container(
                          width: 84,
                          height: 84,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: MultuaColors.white.withValues(
                                alpha: _recording ? 0.35 : 0,
                              ),
                            ),
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: _sending || finished ? null : _toggle,
                        child: AnimatedContainer(
                          duration: Motion.quick,
                          width: 84,
                          height: 84,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _recording
                                ? MultuaColors.white
                                : Colors.transparent,
                            border: Border.all(
                              color: MultuaColors.white,
                              width: 1.5,
                            ),
                          ),
                          child: Icon(
                            _sending
                                ? Icons.more_horiz
                                : _recording
                                ? Icons.stop_rounded
                                : Icons.mic_none,
                            color: _recording
                                ? MultuaColors.black
                                : MultuaColors.white,
                            size: 30,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                _note ??
                    (_recording
                        ? (_native == true
                              ? 'Ouvindo. Quando terminar a frase, eu sigo sozinho.'
                              : 'Gravando. Toque para parar.')
                        : _sending
                        ? 'Conferindo…'
                        : 'Toque para gravar'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: MultuaColors.muted, fontSize: 13),
              ),
              if (!finished && !phrase.consent) ...[
                const SizedBox(height: 8),
                Center(
                  child: TextButton(
                    onPressed:
                        _sending ||
                            _recording ||
                            _queue.length < 2 ||
                            phrase.consent
                        ? null
                        : _skip,
                    child: const Text('Pular esta frase'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

const _phraseStyle = TextStyle(
  fontSize: 24,
  height: 1.35,
  fontWeight: FontWeight.w500,
);

/// A frase com as palavras já ditas em branco e o resto em cinza.
class _PhraseText extends StatelessWidget {
  const _PhraseText({
    super.key,
    required this.text,
    required this.said,
    required this.live,
  });
  final String text;
  final int said;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final words = text
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    var k = 0; // conta só as palavras que valem no alinhamento
    return Wrap(
      spacing: 7,
      children: [
        for (var i = 0; i < words.length; i++)
          () {
            final counts = _norm(words[i]).isNotEmpty;
            final lit = !live || (counts ? k++ < said : k <= said);
            final w =
                (i == 0 ? '“' : '') +
                words[i] +
                (i == words.length - 1 ? '”' : '');
            return AnimatedDefaultTextStyle(
              duration: Motion.quick,
              style: _phraseStyle.copyWith(
                color: lit ? MultuaColors.white : MultuaColors.muted,
              ),
              child: Text(w),
            );
          }(),
      ],
    );
  }
}

const _accents = {
  'á': 'a',
  'à': 'a',
  'â': 'a',
  'ã': 'a',
  'ä': 'a',
  'é': 'e',
  'ê': 'e',
  'è': 'e',
  'í': 'i',
  'ì': 'i',
  'î': 'i',
  'ó': 'o',
  'ô': 'o',
  'õ': 'o',
  'ò': 'o',
  'ú': 'u',
  'ù': 'u',
  'û': 'u',
  'ü': 'u',
  'ç': 'c',
};

String _norm(String w) => w
    .toLowerCase()
    .split('')
    .map((c) => _accents[c] ?? c)
    .join()
    .replaceAll(RegExp(r'[^a-z0-9]'), '');

/// Palavras da frase, já normalizadas (minúsculas, sem acento e pontuação).
List<String> phraseWords(String text) => text
    .split(RegExp(r'\s+'))
    .map(_norm)
    .map((w) => _numbers[w] ?? w)
    .where((w) => w.isNotEmpty)
    .toList();

// O reconhecimento do Mac escreve números em algarismos; as frases, por extenso.
const _numbers = {
  '0': 'zero',
  '1': 'um',
  '2': 'dois',
  '3': 'tres',
  '4': 'quatro',
  '5': 'cinco',
  '6': 'seis',
  '7': 'sete',
  '8': 'oito',
  '9': 'nove',
  '10': 'dez',
};

/// Quantas palavras da frase o reconhecimento já cobriu, da esquerda para a
/// direita. Guloso: cada palavra ouvida procura par nas próximas 3 da frase,
/// o que tolera uma palavra engolida ou mal reconhecida.
int spokenWords(String phrase, String heard) {
  final target = phraseWords(phrase);
  var pos = 0;
  for (final w in phraseWords(heard)) {
    for (var j = pos; j < target.length && j < pos + 3; j++) {
      if (target[j] == w) {
        pos = j + 1;
        break;
      }
    }
  }
  return pos;
}

class _Progress extends StatelessWidget {
  const _Progress({required this.done, required this.total});
  final int done, total;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      for (var i = 0; i < total; i++)
        Expanded(
          child: AnimatedContainer(
            duration: Motion.base,
            height: 3,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              color: i < done ? MultuaColors.white : MultuaColors.hairline,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
    ],
  );
}

/// Escaneamento do rosto no estilo Face ID: câmera num círculo, um anel de traços
/// que acende conforme a cabeça gira, e uma foto em cada posição.
class FaceScanDialog extends StatefulWidget {
  const FaceScanDialog({super.key, required this.api});
  final Api api;

  @override
  State<FaceScanDialog> createState() => _FaceScanDialogState();
}

class _FaceScanDialogState extends State<FaceScanDialog>
    with SingleTickerProviderStateMixin {
  static const _poses = [
    ('frente', 'Olhe para o centro', -1.0),
    ('direita', 'Gire devagar para a direita', 0.0),
    ('baixo', 'Agora para baixo', 0.25),
    ('esquerda', 'Para a esquerda', 0.5),
    ('cima', 'Para cima', 0.75),
    ('frente', 'De volta ao centro', -1.0),
    ('direita_suave', 'Um pouco para a direita', 0.0),
    ('esquerda_suave', 'Um pouco para a esquerda', 0.5),
  ];

  Future<Uint8List?> Function()? _capture;
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  )..repeat();
  final _frames = <(String, Uint8List)>[];
  final _lit = <double>[];
  int _step = -1;
  bool _sending = false;
  String? _result;

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final capture = _capture;
    if (capture == null) {
      setState(
        () =>
            _result = macUiPreview ? 'Prévia: a câmera só abre no app do Mac.' : 'A câmera ainda não abriu. Confira a permissão em Ajustes do Sistema.',
      );
      return;
    }
    _frames.clear();
    _lit.clear();
    for (var i = 0; i < _poses.length; i++) {
      if (!mounted) return;
      setState(() => _step = i);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final shot = await capture();
      if (shot != null) {
        _frames.add((_poses[i].$1, shot));
        setState(() => _lit.add(_poses[i].$3));
      }
    }
    setState(() {
      _step = _poses.length;
      _sending = true;
    });
    try {
      final r = await widget.api.faceScan(_frames);
      final ok = r['accepted'] as int? ?? 0;
      final rejected = (r['rejected'] as List?)?.length ?? 0;
      setState(
        () => _result = rejected == 0
            ? 'Pronto: $ok ângulos do seu rosto guardados.'
            : '$ok ângulos guardados, $rejected descartados (sem rosto ou com outra pessoa).',
      );
    } on ApiException catch (e) {
      setState(() => _result = e.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scanning = _step >= 0 && _step < _poses.length;
    final instruction =
        _result ??
        (scanning
            ? _poses[_step].$2
            : _sending
            ? 'Conferindo se é sempre você…'
            : 'Posicione o rosto dentro do círculo, num lugar bem iluminado.');
    return Dialog(
      backgroundColor: MultuaColors.black,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: const BorderSide(color: MultuaColors.hairline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Eyebrow('Escanear rosto'),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Fechar',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: scanning || _sending
                        ? null
                        : () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: 300,
                height: 300,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    AnimatedBuilder(
                      animation: _spin,
                      builder: (_, _) => CustomPaint(
                        size: const Size(300, 300),
                        painter: _RingPainter(
                          lit: _lit,
                          sweep: scanning && _poses[_step].$3 >= 0
                              ? _poses[_step].$3
                              : null,
                          idle: !scanning && _lit.isEmpty ? _spin.value : null,
                        ),
                      ),
                    ),
                    ClipOval(
                      child: SizedBox(
                        width: 236,
                        height: 236,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            const ColoredBox(color: MultuaColors.surface),
                            const Icon(
                              Icons.face_outlined,
                              size: 96,
                              color: MultuaColors.hairline,
                            ),
                            if (nativeMac)
                              cameraPreview(
                                onReady: (c) => setState(() => _capture = c),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              AnimatedSwitcher(
                duration: Motion.base,
                child: Text(
                  instruction,
                  key: ValueKey(instruction),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              if (!scanning && !_sending)
                FilledButton(
                  onPressed: _result != null && _frames.isNotEmpty
                      ? () => Navigator.pop(context)
                      : _run,
                  child: Text(
                    _result != null && _frames.isNotEmpty
                        ? 'Concluir'
                        : 'Começar',
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Só para a prévia web: diz que a câmera fica no app do Mac.
bool get macUiPreview => !nativeMac;

/// 72 traços em volta do círculo. Acendem os da direção já capturada; o setor da
/// pose atual pulsa; parado, um brilho gira devagar.
class _RingPainter extends CustomPainter {
  _RingPainter({required this.lit, this.sweep, this.idle});
  final List<double> lit;
  final double? sweep, idle;

  @override
  void paint(Canvas canvas, Size size) {
    const ticks = 72;
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    final allLit = lit.where((l) => l < 0).isNotEmpty && lit.length >= 6;
    for (var i = 0; i < ticks; i++) {
      final f = i / ticks;
      final a = f * 2 * math.pi;
      bool near(double target) {
        final d = (f - target).abs();
        return math.min(d, 1 - d) < 0.14;
      }

      var on = allLit || lit.any((t) => t >= 0 && near(t));
      final current = sweep != null && near(sweep!);
      var glow = 0.0;
      if (idle != null) {
        final d = (f - idle!).abs();
        glow = math.max(0, 1 - math.min(d, 1 - d) * 8);
      }
      final paint = Paint()
        ..strokeCap = StrokeCap.round
        ..strokeWidth = on || current ? 3 : 2
        ..color = on
            ? MultuaColors.white
            : current
            ? MultuaColors.white.withValues(alpha: 0.7)
            : Color.lerp(MultuaColors.hairline, MultuaColors.muted, glow)!;
      final len = on
          ? 16.0
          : current
          ? 13.0
          : 9.0;
      final dir = Offset(math.cos(a), math.sin(a));
      canvas.drawLine(c + dir * (r - len), c + dir * r, paint);
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => true;
}
