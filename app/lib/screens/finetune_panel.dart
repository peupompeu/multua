import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../native/native.dart';
import '../theme.dart';
import '../widgets/ui.dart';

/// Os quatro jeitos de treinar a voz neste Mac, para comparar.
const finetuneVariants = [
  (
    '0.6b-lora',
    '0.6B · LoRA',
    'O modelo da ligação, com adaptadores leves. Fala em tempo real.',
  ),
  (
    '0.6b-full',
    '0.6B · completo',
    'O modelo da ligação, com todos os pesos ajustados. Fala em tempo real.',
  ),
  (
    '1.7b-lora',
    '1.7B · LoRA',
    'Modelo maior, adaptadores leves. Mais rico, mas não fala em tempo real no Air.',
  ),
  (
    '1.7b-full',
    '1.7B · completo',
    'Modelo maior, todos os pesos (a opção B). O mais pesado de treinar.',
  ),
];

String finetuneLabel(String v) => v == 'atual'
    ? 'Voz atual'
    : finetuneVariants
          .firstWhere((e) => e.$1 == v, orElse: () => (v, v, ''))
          .$2;

const _running = {'queued', 'preparing', 'training', 'saving'};

String _duration(num seconds) {
  final m = (seconds / 60).round();
  if (m < 1) return 'menos de 1 min';
  if (m < 60) return '$m min';
  return '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')}';
}

String _num(num v, [int digits = 1]) =>
    v.toStringAsFixed(digits).replaceAll('.', ',');

/// Treino fino da voz: treina no próprio Mac, mostra o progresso e o que cada
/// variante gastou, compara às cegas e escolhe a voz da ligação.
class FinetunePanel extends StatefulWidget {
  const FinetunePanel({super.key, required this.api});
  final Api api;

  @override
  State<FinetunePanel> createState() => _FinetunePanelState();
}

class _FinetunePanelState extends State<FinetunePanel> {
  Map<String, dynamic>? _data;
  String? _error;
  Timer? _poll;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Map<String, dynamic> get _variants =>
      Map<String, dynamic>.from(_data?['variants'] ?? const {});

  bool get _anyRunning =>
      _variants.values.any((v) => _running.contains((v as Map)['status']));

  Future<void> _load({bool full = true}) async {
    try {
      final d = full
          ? await widget.api.finetune()
          : await widget.api.finetuneStatus();
      if (!mounted) return;
      setState(() {
        _data = full ? d : {...?_data, ...d};
        _error = null;
      });
      _poll?.cancel();
      if (_anyRunning) {
        _poll = Timer(const Duration(seconds: 3), () => _load(full: false));
      } else if (!full) {
        // Terminou: recarrega tudo (minutos, medidas finais).
        unawaited(_load());
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on Object {
      if (mounted) setState(() => _error = 'o treino de voz não respondeu');
    }
  }

  Future<void> _act(Future<void> Function() f) async {
    setState(() => _busy = true);
    try {
      await f();
      await _load();
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _train(List<String> variants) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          variants.length == 1
              ? 'Treinar ${finetuneLabel(variants.first)}?'
              : 'Treinar as ${variants.length} variantes?',
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: const Text(
            'O treino roda neste Mac, uma variante por vez, e pode levar de meia hora a algumas horas. Deixe o Mac na tomada e com a tampa aberta. Enquanto treina, a ligação e o Estúdio ficam lentos; o resto do app funciona.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Agora não'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Treinar'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await _act(() => widget.api.finetuneTrain(variants));
    }
  }

  Future<void> _remove(String v, bool running) async {
    if (!running) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Apagar ${finetuneLabel(v)}?'),
          content: const Text(
            'Apaga a voz treinada deste Mac. Os seus trechos de voz continuam.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Apagar'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    await _act(() => widget.api.finetuneRemove(v));
  }

  Future<void> _compare() async {
    final done = _variants.entries
        .where((e) => (e.value as Map)['status'] == 'done')
        .map((e) => e.key)
        .toList();
    final chosen = await showDialog<String?>(
      context: context,
      builder: (_) => _CompareDialog(api: widget.api, variants: done),
    );
    if (chosen != null && mounted) {
      await _act(
        () => widget.api.finetuneChoose(chosen == 'atual' ? null : chosen),
      );
      if (mounted) {
        toast(context, 'A ligação agora usa: ${finetuneLabel(chosen)}.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final variants = _variants;
    final done = variants.values
        .where((v) => (v as Map)['status'] == 'done')
        .length;
    final minutes = (d?['minutes'] as num?) ?? 0;
    final minMinutes = (d?['min_minutes'] as num?) ?? 5;
    final enough = minutes >= minMinutes;
    final chosen = d?['chosen'] as String?;
    return Panel(
      eyebrow: 'Treino fino',
      title: 'Sua voz, treinada neste Mac',
      padding: EdgeInsets.zero,
      action: done > 0
          ? TextButton.icon(
              onPressed: _busy || _anyRunning ? null : _compare,
              icon: const Icon(Icons.hearing, size: 16),
              label: const Text('Comparar'),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
            child: Text(
              d == null
                  ? 'Ensina o modelo de voz com as suas falas, aqui no Mac, sem nuvem. Dá para treinar de quatro jeitos e comparar.'
                  : d['available'] == false
                  ? 'O treino fino roda só com os modelos neste Mac. Escolha "Neste Mac" nos Ajustes.'
                  : '${_num(minutes)} min de fala sua com transcrição. Mínimo de ${_num(minMinutes, 0)} min; o ideal é de 20 a 30. Ligações e leituras contam.'
                        '${chosen == null ? '' : '\nA ligação usa: ${finetuneLabel(chosen)}.'}',
              style: const TextStyle(color: MultuaColors.muted),
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Text(
                _error!,
                style: const TextStyle(color: MultuaColors.error),
              ),
            )
          else if (d == null)
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Text(
                'Carregando…',
                style: TextStyle(color: MultuaColors.dim),
              ),
            )
          else if (d['available'] != false) ...[
            for (final (id, label, about) in finetuneVariants)
              _VariantRow(
                label: label,
                about: about,
                state: Map<String, dynamic>.from(
                  variants[id] ?? const {'status': 'none'},
                ),
                estimate: Map<String, dynamic>.from(
                  (d['estimates'] as Map?)?[id] ?? const {},
                ),
                chosen: chosen == id,
                canTrain: enough && !_busy,
                onTrain: () => _train([id]),
                onRemove: (running) => _remove(id, running),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      enough ? 'Uma por vez, na ordem da lista.' : 'Grave mais algumas frases ou faça uma ligação para chegar ao mínimo.',
                      style: const TextStyle(
                        color: MultuaColors.dim,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  FilledButton(
                    onPressed: enough && !_busy && !_anyRunning
                        ? () => _train([
                            for (final v in finetuneVariants)
                              if ((variants[v.$1] as Map?)?['status'] != 'done')
                                v.$1,
                          ])
                        : null,
                    child: const Text('Treinar todas'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _VariantRow extends StatelessWidget {
  const _VariantRow({
    required this.label,
    required this.about,
    required this.state,
    required this.estimate,
    required this.chosen,
    required this.canTrain,
    required this.onTrain,
    required this.onRemove,
  });
  final String label, about;
  final Map<String, dynamic> state, estimate;
  final bool chosen, canTrain;
  final VoidCallback onTrain;
  final void Function(bool running) onRemove;

  String _line() {
    final s = state['status'] as String? ?? 'none';
    num? n(String k) => state[k] as num?;
    switch (s) {
      case 'queued':
        return 'Na fila';
      case 'preparing':
        return 'Preparando os trechos (${state['clips'] ?? '…'})';
      case 'training':
        final eta = n('eta_s');
        return 'Treinando, época ${state['epoch']} de ${state['epochs']}'
            '${n('loss') == null ? '' : ' · perda ${_num(n('loss')!, 2)}'}'
            '${eta == null ? '' : ' · faltam ${_duration(eta)}'}';
      case 'saving':
        return 'Salvando';
      case 'done':
        final hist = (state['history'] as List?) ?? const [];
        final secs = hist.isEmpty ? null : (hist.last as Map)['s'] as num?;
        return [
          if (secs != null) 'treinou em ${_duration(secs)}',
          if (n('peak_gb') != null) 'pico de ${_num(n('peak_gb')!)} GB',
          if (n('size_mb') != null)
            n('size_mb')! >= 1000
                ? '${_num(n('size_mb')! / 1000)} GB no disco'
                : '${n('size_mb')!.round()} MB no disco',
          if (n('minutes') != null) 'com ${_num(n('minutes')!)} min de fala',
        ].join(' · ');
      case 'failed':
        return 'Falhou: ${state['error'] ?? 'erro'}';
      case 'canceled':
        return 'Cancelado';
      default:
        if (estimate.isEmpty) return 'Ainda não treinada';
        final mb = estimate['disk_mb'] as num;
        return 'Estimativa: ~${_duration((estimate['minutes'] as num) * 60)}, '
            '${estimate['memory_gb']} GB de memória, '
            '${mb >= 1000 ? '${_num(mb / 1000)} GB' : '$mb MB'} no disco';
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = state['status'] as String? ?? 'none';
    final running = _running.contains(s);
    final steps = (state['steps'] as num?) ?? 0;
    final step = (state['step'] as num?) ?? 0;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 10, 12),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: MultuaColors.hairline)),
      ),
      child: Row(
        children: [
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: s == 'done' ? MultuaColors.white : Colors.transparent,
              border: Border.all(
                color: s == 'failed' ? MultuaColors.error : MultuaColors.white,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      label,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    if (chosen) ...[
                      const SizedBox(width: 8),
                      const Pill('na ligação'),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  about,
                  style: const TextStyle(color: MultuaColors.dim, fontSize: 13),
                ),
                const SizedBox(height: 4),
                Text(
                  _line(),
                  style: TextStyle(
                    color: s == 'failed'
                        ? MultuaColors.error
                        : MultuaColors.muted,
                    fontSize: 13,
                  ),
                ),
                if (running) ...[
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: s == 'training' && steps > 0 ? step / steps : null,
                      minHeight: 3,
                      color: MultuaColors.white,
                      backgroundColor: MultuaColors.faint,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (running)
            TextButton(
              onPressed: () => onRemove(true),
              child: const Text('Cancelar'),
            )
          else if (s == 'done')
            IconButton(
              tooltip: 'Apagar',
              icon: const Icon(Icons.delete_outline, size: 18),
              onPressed: () => onRemove(false),
            )
          else
            TextButton(
              onPressed: canTrain ? onTrain : null,
              child: Text(s == 'failed' ? 'Tentar de novo' : 'Treinar'),
            ),
        ],
      ),
    );
  }
}

/// Comparação às cegas: as mesmas frases em cada variante e na voz atual, com
/// letras no lugar dos nomes. A pessoa marca a melhor de cada frase; ao revelar,
/// aparecem os nomes e as notas (timbre e palavras entendidas pelo Whisper).
class _CompareDialog extends StatefulWidget {
  const _CompareDialog({required this.api, required this.variants});
  final Api api;
  final List<String> variants;

  @override
  State<_CompareDialog> createState() => _CompareDialogState();
}

class _CompareDialogState extends State<_CompareDialog> {
  final _speech = Speech();
  late final List<String> _order;
  final Map<String, List<Map<String, dynamic>>> _items = {};
  final Map<String, String> _errors = {};
  final Map<int, String> _votes = {};
  String? _loading;
  bool _revealed = false;
  (int, String)? _playing;

  @override
  void initState() {
    super.initState();
    _order = [...widget.variants, 'atual']..shuffle(Random());
    _fetch();
  }

  @override
  void dispose() {
    unawaited(_speech.stopSpeaking());
    super.dispose();
  }

  Future<void> _fetch() async {
    for (final v in _order) {
      if (!mounted) return;
      setState(() => _loading = v);
      try {
        final items = await widget.api.finetuneCompare(v);
        if (mounted) setState(() => _items[v] = items);
      } on ApiException catch (e) {
        if (mounted) setState(() => _errors[v] = e.message);
      }
    }
    if (mounted) setState(() => _loading = null);
  }

  String _letter(String v) => String.fromCharCode(65 + _order.indexOf(v));

  Future<void> _play(int i, String v) async {
    final item = _items[v]![i];
    setState(() => _playing = (i, v));
    await _speech.stopSpeaking();
    await _speech.play(base64Decode(item['wav_b64'] as String));
    if (mounted && _playing == (i, v)) setState(() => _playing = null);
  }

  int get _sentences => _items.values.isEmpty
      ? 0
      : _items.values.map((l) => l.length).reduce(max);

  String? get _winner {
    if (_votes.isEmpty) return null;
    final count = <String, int>{};
    for (final v in _votes.values) {
      count[v] = (count[v] ?? 0) + 1;
    }
    return count.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
  }

  Map<String, num> _avg(String v) {
    final items = _items[v] ?? const [];
    num? mean(String k) {
      final xs = items.map((e) => e[k] as num?).whereType<num>().toList();
      return xs.isEmpty ? null : xs.reduce((a, b) => a + b) / xs.length;
    }

    return {
      if (mean('similarity') != null) 'similarity': mean('similarity')!,
      if (mean('wer') != null) 'wer': mean('wer')!,
    };
  }

  @override
  Widget build(BuildContext context) {
    final winner = _winner;
    return AlertDialog(
      title: const Text('Qual soa mais como você?'),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _loading != null
                    ? 'Gerando as frases em ${_items.length + _errors.length + 1} de ${_order.length} vozes…'
                    : 'Ouça cada frase nas vozes ${_order.map(_letter).join(', ')} e marque a melhor. Os nomes aparecem quando você revelar.',
                style: const TextStyle(color: MultuaColors.muted),
              ),
              if (_loading != null) ...[
                const SizedBox(height: 10),
                const LinearProgressIndicator(
                  minHeight: 3,
                  color: MultuaColors.white,
                  backgroundColor: MultuaColors.faint,
                ),
              ],
              for (var i = 0; i < _sentences; i++) ...[
                const SizedBox(height: 18),
                Text(
                  '“${_items.values.first[i]['text']}”',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final v in _order)
                      if (_items[v] != null && i < _items[v]!.length)
                        _VoiceChip(
                          letter: _letter(v),
                          name: _revealed ? finetuneLabel(v) : null,
                          playing: _playing == (i, v),
                          voted: _votes[i] == v,
                          onPlay: () => _play(i, v),
                          onVote: () => setState(() => _votes[i] = v),
                        ),
                  ],
                ),
              ],
              if (_errors.isNotEmpty) ...[
                const SizedBox(height: 14),
                for (final e in _errors.entries)
                  Text(
                    '${_revealed ? finetuneLabel(e.key) : _letter(e.key)}: ${e.value}',
                    style: const TextStyle(color: MultuaColors.error),
                  ),
              ],
              if (_revealed) ...[
                const SizedBox(height: 20),
                const Eyebrow('Notas automáticas'),
                const SizedBox(height: 6),
                for (final v in _order)
                  if (_items[v] != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '${_letter(v)} · ${finetuneLabel(v)}: '
                        '${_avg(v)['similarity'] == null ? '' : 'timbre ${(_avg(v)['similarity']! * 100).round()}% parecido'}'
                        '${_avg(v)['wer'] == null ? '' : ' · ${(_avg(v)['wer']! * 100).round()}% de palavras erradas'}'
                        ' · ${_votes.values.where((x) => x == v).length} votos seus',
                        style: const TextStyle(
                          color: MultuaColors.muted,
                          fontSize: 13,
                        ),
                      ),
                    ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Fechar'),
        ),
        if (!_revealed)
          FilledButton(
            onPressed: _loading == null
                ? () => setState(() => _revealed = true)
                : null,
            child: const Text('Revelar'),
          )
        else if (winner != null)
          FilledButton(
            onPressed: () => Navigator.pop(context, winner),
            child: Text('Usar ${finetuneLabel(winner)} na ligação'),
          ),
      ],
    );
  }
}

class _VoiceChip extends StatelessWidget {
  const _VoiceChip({
    required this.letter,
    required this.name,
    required this.playing,
    required this.voted,
    required this.onPlay,
    required this.onVote,
  });
  final String letter;
  final String? name;
  final bool playing, voted;
  final VoidCallback onPlay, onVote;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.only(left: 4, right: 4),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(20),
      color: voted ? MultuaColors.white : Colors.transparent,
      border: Border.all(
        color: voted ? MultuaColors.white : MultuaColors.hairline,
      ),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Ouvir',
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          color: voted ? MultuaColors.black : MultuaColors.white,
          icon: Icon(playing ? Icons.graphic_eq : Icons.play_arrow),
          onPressed: onPlay,
        ),
        Text(
          name == null ? letter : '$letter · $name',
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: voted ? MultuaColors.black : MultuaColors.white,
          ),
        ),
        IconButton(
          tooltip: 'Esta é a melhor',
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          color: voted ? MultuaColors.black : MultuaColors.muted,
          icon: Icon(voted ? Icons.star : Icons.star_border),
          onPressed: onVote,
        ),
      ],
    ),
  );
}
