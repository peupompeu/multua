import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';

/// Perguntas iniciais que ajudam a montar a persona do clone.
const onboardingQuestions = {
  'como_se_apresenta':
      'Como você se apresenta para alguém que acabou de conhecer?',
  'trabalho': 'O que você faz da vida?',
  'jeito_de_falar': 'Como você descreveria seu jeito de escrever mensagens?',
  'assuntos': 'Sobre o que você mais gosta de conversar?',
  'nao_faria': 'O que você nunca diria ou faria numa conversa?',
};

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
  late final _name = TextEditingController(text: widget.user.name);
  final _bio = TextEditingController();
  final _answers = {
    for (final k in onboardingQuestions.keys) k: TextEditingController(),
  };
  bool _busy = false;
  String? _error;

  Future<void> _create() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.createClone(_name.text.trim(), _bio.text.trim(), {
        for (final e in _answers.entries)
          if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim(),
      });
      widget.onCreated();
    } on ApiException catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Seu clone')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            'Conte um pouco sobre você. Isso, junto com exemplos de mensagens suas, ensina o clone a falar como você.',
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Nome do clone'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _bio,
            maxLines: 3,
            decoration: const InputDecoration(labelText: 'Bio curta'),
          ),
          const SizedBox(height: 20),
          for (final e in onboardingQuestions.entries) ...[
            TextField(
              controller: _answers[e.key],
              maxLines: null,
              decoration: InputDecoration(labelText: e.value),
            ),
            const SizedBox(height: 12),
          ],
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _busy ? null : _create,
            child: const Text('Criar meu clone'),
          ),
        ],
      ),
    );
  }
}
