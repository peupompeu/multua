import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/line_field.dart';
import '../widgets/presence.dart';
import '../widgets/ui.dart';

/// Perguntas iniciais que ajudam a montar a persona do clone.
const onboardingQuestions = {
  'como_se_apresenta':
      'Como você se apresenta para alguém que acabou de conhecer?',
  'trabalho': 'O que você faz da vida?',
  'jeito_de_falar': 'Como você descreveria seu jeito de escrever mensagens?',
  'assuntos': 'Sobre o que você mais gosta de conversar?',
  'nao_faria': 'O que você nunca diria ou faria numa conversa?',
};

/// Criação do clone como uma conversa: uma pergunta por vez, a presença do
/// clone ganhando forma a cada resposta.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({
    super.key,
    required this.api,
    required this.user,
    required this.onCreated,
  });
  final Api api;
  final User user;
  final VoidCallback onCreated;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  late final List<(String key, String question, String hint)> _steps = [
    ('name', 'Como seu clone vai se chamar?', 'Seu nome, apelido…'),
    ('bio', 'Em uma frase, quem é você?', 'Ex.: designer, pai, corre de manhã'),
    for (final e in onboardingQuestions.entries)
      (e.key, e.value, 'Responda do seu jeito'),
  ];
  late final Map<String, TextEditingController> _c = {
    for (final s in _steps)
      s.$1: TextEditingController(text: s.$1 == 'name' ? widget.user.name : ''),
  };
  final _focus = FocusNode();
  int _i = 0;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    _focus.dispose();
    super.dispose();
  }

  bool get _last => _i == _steps.length - 1;

  Future<void> _next() async {
    if (_i == 0 && _c['name']!.text.trim().isEmpty) return;
    if (!_last) {
      setState(() => _i++);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _focus.requestFocus(),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.createClone(
        _c['name']!.text.trim(),
        _c['bio']!.text.trim(),
        {
          for (final k in onboardingQuestions.keys)
            if (_c[k]!.text.trim().isNotEmpty) k: _c[k]!.text.trim(),
        },
      );
      widget.onCreated();
    } on ApiException catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final step = _steps[_i];
    final answered = _c.values.where((c) => c.text.trim().isNotEmpty).length;
    final wide = MediaQuery.sizeOf(context).width > 900;
    final presence = DecoratedBox(
      // Fundo preto para as linhas animadas não cruzarem a presença.
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [MultuaColors.black, MultuaColors.black, Color(0x00000000)],
          stops: [0, 0.75, 1],
        ),
      ),
      child: ClonePresence(
        size: wide ? 260 : 140,
        state: _busy
            ? PresenceState.thinking
            : answered <= 1
            ? PresenceState.empty
            : PresenceState.learning,
      ),
    );
    final form = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '${(_i + 1).toString().padLeft(2, '0')} / ${_steps.length.toString().padLeft(2, '0')}',
                style: MultuaType.eyebrow,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: (_i + 1) / _steps.length),
                    duration: Motion.base,
                    curve: Motion.emphasized,
                    builder: (_, v, _) => LinearProgressIndicator(
                      value: v,
                      minHeight: 2,
                      backgroundColor: MultuaColors.faint,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 28),
          AnimatedSwitcher(
            duration: Motion.base,
            switchInCurve: Motion.enter,
            transitionBuilder: (child, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween(
                  begin: const Offset(0.04, 0),
                  end: Offset.zero,
                ).animate(a),
                child: child,
              ),
            ),
            child: Column(
              key: ValueKey(_i),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  step.$2,
                  style: MultuaType.pageTitle.copyWith(fontSize: 32),
                ),
                const SizedBox(height: 22),
                TextField(
                  controller: _c[step.$1],
                  focusNode: _focus,
                  autofocus: true,
                  minLines: step.$1 == 'name' ? 1 : 2,
                  maxLines: step.$1 == 'name' ? 1 : 5,
                  style: const TextStyle(fontSize: 18),
                  textInputAction: step.$1 == 'name'
                      ? TextInputAction.next
                      : TextInputAction.newline,
                  onSubmitted: (_) => _next(),
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(hintText: step.$3),
                ),
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: MultuaColors.error)),
          ],
          const SizedBox(height: 22),
          Row(
            children: [
              if (_i > 0)
                TextButton(
                  onPressed: () => setState(() => _i--),
                  child: const Text('Voltar'),
                ),
              const Spacer(),
              if (_i > 1 && !_last)
                TextButton(onPressed: _next, child: const Text('Pular')),
              const SizedBox(width: 8),
              SizedBox(
                width: 180,
                child: FilledButton(
                  onPressed: _busy ? null : _next,
                  child: Text(_last ? 'Criar meu clone' : 'Continuar'),
                ),
              ),
            ],
          ),
        ],
      ),
    );

    return Scaffold(
      body: Stack(
        children: [
          const Positioned.fill(
            child: Opacity(opacity: 0.5, child: LineField(lines: 28)),
          ),
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(32),
              child: wide
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Column(
                          children: [
                            presence,
                            const SizedBox(height: 20),
                            AnimatedSwitcher(
                              duration: Motion.base,
                              child: Text(
                                _c['name']!.text.trim().isEmpty
                                    ? 'seu clone'
                                    : _c['name']!.text.trim(),
                                key: ValueKey(_c['name']!.text),
                                style: MultuaType.sectionTitle,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${plural(answered, 'traço')} até agora',
                              style: const TextStyle(color: MultuaColors.dim),
                            ),
                          ],
                        ),
                        const SizedBox(width: 72),
                        Flexible(child: form),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [presence, const SizedBox(height: 28), form],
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
}
