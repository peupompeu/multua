import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/presence.dart';
import '../widgets/ui.dart';

/// Amostras de escrita à esquerda, o retrato da persona à direita.
class TrainScreen extends StatefulWidget {
  const TrainScreen({
    super.key,
    required this.api,
    required this.clone,
    required this.onTrained,
    required this.onBusy,
  });
  final Api api;
  final CloneProfile clone;
  final Future<void> Function() onTrained;
  final ValueChanged<bool> onBusy;

  @override
  State<TrainScreen> createState() => _TrainScreenState();
}

class _TrainScreenState extends State<TrainScreen> {
  final _input = TextEditingController();
  List<Sample> _samples = [];
  bool _training = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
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
    setState(() => _training = true);
    widget.onBusy(true);
    try {
      await widget.api.train();
      if (mounted) toast(context, 'Persona atualizada.');
      await widget.onTrained();
    } on ApiException catch (e) {
      if (mounted) toast(context, e.toString());
    } finally {
      widget.onBusy(false);
      if (mounted) setState(() => _training = false);
    }
  }

  int get _chars => _samples.fold(0, (n, s) => n + s.content.length);

  @override
  Widget build(BuildContext context) {
    final persona = widget.clone.persona;
    final composer = Panel(
      eyebrow: 'Passo 1',
      title: 'Mostre como você escreve',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Cole mensagens reais suas: WhatsApp, emails, Slack. Variedade ajuda mais que volume.',
            style: TextStyle(color: MultuaColors.muted),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _input,
            minLines: 4,
            maxLines: 10,
            decoration: const InputDecoration(
              hintText: 'Cole aqui uma ou mais mensagens',
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              onPressed: _add,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Adicionar amostra'),
            ),
          ),
        ],
      ),
    );

    final trainPanel = Panel(
      highlight: !_training && _samples.isNotEmpty && persona == null,
      padding: const EdgeInsets.all(22),
      child: Row(
        children: [
          ClonePresence(
            size: 76,
            state: _training
                ? PresenceState.learning
                : persona == null
                ? PresenceState.empty
                : PresenceState.idle,
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Eyebrow('Passo 2'),
                const SizedBox(height: 6),
                Text(
                  _training
                      ? 'Lendo ${plural(_samples.length, 'amostra')}…'
                      : persona == null
                      ? 'Pronto para aprender'
                      : 'Treinar de novo com o que mudou',
                  style: MultuaType.sectionTitle,
                ),
                const SizedBox(height: 4),
                Text(
                  '${plural(_samples.length, 'amostra')}, ${_chars < 1000 ? plural(_chars, 'caractere') : '${(_chars / 1000).toStringAsFixed(1)} mil caracteres'}',
                  style: const TextStyle(color: MultuaColors.dim, fontSize: 13),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 140,
            child: FilledButton(
              onPressed: _training || _samples.isEmpty ? null : _train,
              child: Text(_training ? 'Treinando' : 'Treinar'),
            ),
          ),
        ],
      ),
    );

    final list = Panel(
      eyebrow: '${_samples.length}',
      title: 'Amostras',
      padding: EdgeInsets.zero,
      child: _samples.isEmpty
          ? const EmptyNote(
              title: 'Nenhuma amostra ainda',
              detail: 'Comece com 5 a 10 mensagens suas.',
            )
          : Column(
              children: [
                for (var i = 0; i < _samples.length; i++)
                  Reveal(
                    index: i,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(20, 14, 8, 14),
                      decoration: BoxDecoration(
                        border: i == 0
                            ? null
                            : const Border(
                                top: BorderSide(color: MultuaColors.hairline),
                              ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _samples[i].content,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _samples[i].source,
                                  style: MultuaType.eyebrow,
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Remover',
                            icon: const Icon(
                              Icons.close,
                              size: 16,
                              color: MultuaColors.dim,
                            ),
                            onPressed: () async {
                              await widget.api.deleteSample(_samples[i].id);
                              await _load();
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );

    final portrait = persona == null
        ? Panel(
            eyebrow: 'Retrato',
            title: 'Ainda em branco',
            child: const Text(
              'Depois do treino, aqui aparece como o clone entende o seu jeito: tom, expressões, assuntos e o que evitar.',
              style: TextStyle(color: MultuaColors.muted),
            ),
          )
        : _Portrait(persona: persona);

    return PageBody(
      children: [
        PageHeader(
          eyebrow: 'Treinar',
          title: 'Ensine o seu jeito',
          lead: 'O clone aprende pelo que você escreve, não pelo que você diz que é. Amostras reais, treino, e o retrato ao lado mostra o resultado.',
        ),
        const SizedBox(height: 28),
        LayoutBuilder(
          builder: (context, c) {
            final left = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Reveal(index: 1, child: composer),
                const SizedBox(height: 16),
                Reveal(index: 2, child: trainPanel),
                const SizedBox(height: 16),
                Reveal(index: 3, child: list),
              ],
            );
            if (c.maxWidth < 860) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [left, const SizedBox(height: 16), portrait],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: left),
                const SizedBox(width: 16),
                Expanded(flex: 2, child: Reveal(index: 2, child: portrait)),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _Portrait extends StatelessWidget {
  const _Portrait({required this.persona});
  final Map<String, dynamic> persona;

  List<String> _list(String k) => List<String>.from(persona[k] ?? const []);

  @override
  Widget build(BuildContext context) {
    Widget tags(String label, String key) {
      final items = _list(key);
      if (items.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Eyebrow(label),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [for (final t in items.take(10)) Pill(t)],
            ),
          ],
        ),
      );
    }

    Widget trait(String label, String? value) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Eyebrow(label),
          const SizedBox(height: 6),
          Text(
            value ?? '-',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );

    final examples = _list('example_replies');
    return Panel(
      eyebrow: 'Retrato',
      title: 'Como o clone te enxerga',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            persona['summary'] ?? '',
            style: const TextStyle(fontSize: 16, height: 1.45),
          ),
          const SizedBox(height: 20),
          const Divider(height: 1),
          const SizedBox(height: 16),
          Row(
            children: [
              trait('Tom', persona['tone']),
              trait('Formalidade', persona['formality']),
              trait('Tamanho', persona['typical_length']),
            ],
          ),
          tags('Expressões', 'catchphrases'),
          tags('Assuntos', 'topics'),
          tags('Valores', 'values'),
          tags('Evita', 'avoid'),
          if (examples.isNotEmpty) ...[
            const SizedBox(height: 18),
            const Eyebrow('Soaria assim'),
            const SizedBox(height: 8),
            for (final e in examples.take(3))
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: MultuaColors.white,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(18),
                    topRight: Radius.circular(18),
                    bottomRight: Radius.circular(18),
                    bottomLeft: Radius.circular(4),
                  ),
                ),
                child: Text(
                  e,
                  style: const TextStyle(color: MultuaColors.black),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
