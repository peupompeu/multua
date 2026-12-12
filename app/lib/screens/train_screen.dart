import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';

/// Amostras de escrita e treino da persona.
class TrainScreen extends StatefulWidget {
  const TrainScreen({
    super.key,
    required this.api,
    required this.clone,
    required this.onTrained,
  });
  final Api api;
  final CloneProfile clone;
  final VoidCallback onTrained;

  @override
  State<TrainScreen> createState() => _TrainScreenState();
}

class _TrainScreenState extends State<TrainScreen> {
  final _input = TextEditingController();
  List<Sample> _samples = [];
  bool _training = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await widget.api.samples();
    if (mounted) setState(() => _samples = s);
  }

  Future<void> _add() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    await widget.api.addSample(text);
    _input.clear();
    await _load();
  }

  Future<void> _train() async {
    setState(() {
      _training = true;
      _message = null;
    });
    try {
      await widget.api.train();
      setState(
        () => _message = 'Persona atualizada. Teste o clone na aba Conversar.',
      );
      widget.onTrained();
    } on ApiException catch (e) {
      setState(() => _message = e.toString());
    } finally {
      if (mounted) setState(() => _training = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final persona = widget.clone.persona;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (persona != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Como o clone te enxerga',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(persona['summary'] ?? ''),
                  const SizedBox(height: 8),
                  Text(
                    'Tom: ${persona['tone']}  •  Formalidade: ${persona['formality']}',
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 8),
        Text(
          'Exemplos de mensagens suas',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        const Text(
          'Cole mensagens que você escreveu de verdade (WhatsApp, email, Slack). Quanto mais, melhor.',
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _input,
          maxLines: 4,
          decoration: InputDecoration(
            hintText: 'Cole aqui uma ou mais mensagens',
            suffixIcon: IconButton(
              icon: const Icon(Icons.add),
              onPressed: _add,
              tooltip: 'Adicionar',
            ),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _training ? null : _train,
          icon: _training
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.auto_awesome),
          label: Text(
            _training
                ? 'Treinando…'
                : 'Treinar clone (${_samples.length} amostras)',
          ),
        ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_message!),
          ),
        const SizedBox(height: 16),
        for (final s in _samples)
          Card(
            child: ListTile(
              title: Text(
                s.content,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(s.source),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  await widget.api.deleteSample(s.id);
                  await _load();
                },
              ),
            ),
          ),
      ],
    );
  }
}
