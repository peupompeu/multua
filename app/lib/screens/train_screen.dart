import 'package:material_ui/material_ui.dart';

import '../absorber.dart';
import '../api.dart';
import '../models.dart';
import '../native/native.dart';
import '../theme.dart';
import '../widgets/presence.dart';
import '../widgets/ui.dart';
import 'absorb_dialogs.dart';
import 'finetune_panel.dart';
import 'handwriting_dialogs.dart';
import 'voices_panel.dart';

/// Recursos do Mac aparecem também na prévia web quando compilada com
/// --dart-define=MULTUA_PREVIEW_MAC=true (só para revisar o layout).
final bool macUi =
    nativeMac || const bool.fromEnvironment('MULTUA_PREVIEW_MAC');

/// Aprender: o clone absorve sozinho o que a pessoa já manda, fala e mostra.
/// Aqui ela liga e desliga cada fonte, vê o que entrou e acompanha o retreino.
class TrainScreen extends StatefulWidget {
  const TrainScreen({
    super.key,
    required this.api,
    required this.absorber,
    required this.clone,
    required this.onTrained,
    required this.onBusy,
  });
  final Api api;
  final Absorber absorber;
  final CloneProfile clone;
  final Future<void> Function() onTrained;
  final ValueChanged<bool> onBusy;

  @override
  State<TrainScreen> createState() => _TrainScreenState();
}

class _TrainScreenState extends State<TrainScreen> {
  bool _training = false;
  List<ReadingPhrase> _phrases = [];

  Absorber get _ab => widget.absorber;

  @override
  void initState() {
    super.initState();
    _ab.addListener(_changed);
    _load();
  }

  @override
  void dispose() {
    _ab.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    await _ab.refresh();
    try {
      final p = await widget.api.readingScript();
      if (mounted) setState(() => _phrases = p);
    } on Object {
      // O roteiro é só um atalho; sem ele a tela continua útil.
    }
  }

  Future<void> _train() async {
    setState(() => _training = true);
    widget.onBusy(true);
    try {
      await widget.api.train();
      if (mounted) toast(context, 'Persona atualizada.');
      await widget.onTrained();
      await _ab.refresh();
    } on ApiException catch (e) {
      if (mounted) toast(context, e.toString());
    } finally {
      widget.onBusy(false);
      if (mounted) setState(() => _training = false);
    }
  }

  Future<void> _toggle(AbsorbSource s, bool on) async {
    var accept = false;
    if (on && !s.available) return;
    if (on && (s.onMac || s.biometric)) {
      accept = await confirmSource(context, s);
      if (!accept) return;
    }
    try {
      await widget.api.setSource(s.id, on, accept: accept);
      await _ab.refresh();
      if (on && s.onMac && nativeMac) {
        if (s.id == 'whatsapp_mac' || s.id == 'imessage_mac') {
          await _ab.syncMessages(s.id);
        }
      }
    } on ApiException catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  Future<void> _forget(AbsorbSource s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Esquecer ${s.name}?'),
        content: Text(
          'Apaga ${plural(s.total, 'item absorvido', 'itens absorvidos')} desta fonte e desliga a fonte. A Aura deixa de usar no próximo treino.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Esquecer'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await widget.api.forgetSource(s.id);
    if (s.id == 'whatsapp_mac' || s.id == 'imessage_mac') {
      await widget.api.prefs.remove('absorb.cursor.${s.id}');
    }
    if (s.id == 'photos') await widget.api.prefs.remove('absorb.photos.seen');
    await _ab.refresh();
    if (mounted) toast(context, '${s.name} esquecido.');
  }

  Future<void> _read() async {
    final phrases = _phrases.isEmpty
        ? await widget.api.readingScript()
        : _phrases;
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ReadingDialog(api: widget.api, phrases: phrases),
    );
    await _load();
  }

  Future<void> _scan() async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => FaceScanDialog(api: widget.api),
    );
    await _ab.refresh();
  }

  Future<void> _addPage() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => HandwritingPageDialog(api: widget.api),
    );
    if (ok == true && mounted) toast(context, 'Página guardada.');
    await _ab.refresh();
  }

  Widget? _action(AbsorbSource s) {
    if (!s.enabled || !s.onMac) return null;
    final busy = _ab.busy.contains(s.id);
    switch (s.id) {
      case 'whatsapp_mac':
      case 'imessage_mac':
        return _SmallAction(
          label: busy ? 'Lendo…' : 'Ler agora',
          onTap: busy ? null : () => _ab.syncMessages(s.id),
        );
      case 'voice_reading':
        final done = _phrases.where((p) => p.done).length;
        return _SmallAction(
          label: done == 0
              ? 'Ler frases'
              : 'Ler frases ($done de ${_phrases.length})',
          solid: done < _phrases.length,
          onTap: _read,
        );
      case 'calls':
        return _CallButton(absorber: _ab);
      case 'face_scan':
        return _SmallAction(
          label: s.media == 0 ? 'Escanear rosto' : 'Escanear de novo',
          solid: s.media == 0,
          onTap: _scan,
        );
      case 'handwriting':
        return _SmallAction(
          label: s.media == 0 ? 'Adicionar página' : 'Mais uma página',
          solid: s.media == 0,
          onTap: _addPage,
        );
      case 'photos':
        final hasFace = (_ab.state?.byId('face_scan')?.media ?? 0) > 0;
        return _SmallAction(
          label: !hasFace
              ? 'Escaneie o rosto antes'
              : busy
              ? 'Procurando…'
              : 'Procurar agora',
          onTap: !hasFace || busy ? null : () => _ab.scanPhotos(),
        );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final st = _ab.state;
    final persona = widget.clone.persona;
    final learning = _training || _ab.busy.isNotEmpty || _ab.calling;

    final pulse = Panel(
      highlight: !_training && (st?.pending ?? 0) > 0 && persona == null,
      padding: const EdgeInsets.all(22),
      child: Row(
        children: [
          ClonePresence(
            size: 76,
            state: learning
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
                Eyebrow(_ab.calling ? 'Gravando ligação' : 'Absorção contínua'),
                const SizedBox(height: 6),
                Text(
                  _training
                      ? 'Treinando com o que entrou…'
                      : st == null
                      ? 'Carregando'
                      : st.pending == 0
                      ? 'Tudo absorvido'
                      : '${plural(st.pending, 'amostra nova', 'amostras novas')} desde o último treino',
                  style: MultuaType.sectionTitle,
                ),
                const SizedBox(height: 4),
                Text(
                  st == null
                      ? ''
                      : st.pending >= st.retrainAt
                      ? 'O retreino automático roda nos próximos minutos.'
                      : 'Retreina sozinho a cada ${st.retrainAt} novas. Faltam ${st.retrainAt - st.pending}.',
                  style: const TextStyle(color: MultuaColors.dim, fontSize: 13),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 150,
            child: OutlinedButton(
              onPressed: _training || (st?.pending ?? 0) == 0 ? null : _train,
              child: Text(_training ? 'Treinando' : 'Treinar agora'),
            ),
          ),
        ],
      ),
    );

    int sum(String g, {bool media = false}) => st == null
        ? 0
        : st.group(g).fold(0, (n, s) => n + (media ? s.media : s.samples));

    final totals = ResponsiveGrid(
      min: 150,
      children: [
        StatTile(
          label: 'Escrita',
          value: sum('escrita'),
          caption: 'mensagens e emails',
        ),
        StatTile(
          label: 'Fala',
          value: sum('fala') + sum('fala', media: true),
          caption: 'falas e gravações',
        ),
        StatTile(
          label: 'Rosto',
          value: sum('rosto', media: true),
          caption: 'imagens suas',
        ),
      ],
    );

    Widget group(String g, String eyebrow, String title, String lead) {
      final items = st?.group(g).toList() ?? const <AbsorbSource>[];
      return Panel(
        eyebrow: eyebrow,
        title: title,
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
              child: Text(
                lead,
                style: const TextStyle(color: MultuaColors.muted),
              ),
            ),
            for (var i = 0; i < items.length; i++)
              _SourceRow(
                source: items[i],
                first: i == 0,
                busy: _ab.busy.contains(items[i].id),
                note: _ab.notes[items[i].id],
                macUi: macUi,
                action: _action(items[i]),
                onToggle: (on) => _toggle(items[i], on),
                onForget: () => _forget(items[i]),
              ),
          ],
        ),
      );
    }

    final portrait = persona == null
        ? Panel(
            eyebrow: 'Retrato',
            title: 'Ainda em branco',
            child: const Text(
              'Assim que entrarem as primeiras amostras, a Aura treina sozinha e aqui aparece como ela entende o seu jeito: tom, expressões, assuntos e o que evitar.',
              style: TextStyle(color: MultuaColors.muted),
            ),
          )
        : _Portrait(persona: persona);

    return PageBody(
      children: [
        const PageHeader(
          eyebrow: 'Sua voz',
          title: 'Ele aprende enquanto você vive',
          lead: 'Você não precisa escrever nada para a Aura. Ligue as fontes e ela absorve, em silêncio, o que você já manda, fala e mostra. Cada fonte pode ser desligada ou esquecida.',
        ),
        const SizedBox(height: 28),
        LayoutBuilder(
          builder: (context, c) {
            final left = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Reveal(index: 1, child: pulse),
                const SizedBox(height: 16),
                Reveal(index: 2, child: totals),
                const SizedBox(height: 16),
                Reveal(
                  index: 3,
                  child: group(
                    'escrita',
                    'Escrita',
                    'O que você manda',
                    'Só o que sai de você. Mensagens recebidas não são lidas.',
                  ),
                ),
                const SizedBox(height: 16),
                Reveal(
                  index: 4,
                  child: group(
                    'fala',
                    'Fala',
                    'Como você fala',
                    'Tom, ritmo e sotaque. Nas ligações só o seu microfone é gravado.',
                  ),
                ),
                const SizedBox(height: 16),
                Reveal(
                  index: 5,
                  child: group(
                    'rosto',
                    'Rosto',
                    'Como você é',
                    'Para gerar imagens e vídeos seus. Fotos com outras pessoas são descartadas.',
                  ),
                ),
                const SizedBox(height: 16),
                Reveal(
                  index: 6,
                  child: group(
                    'letra',
                    'Letra',
                    'Como você escreve à mão',
                    'Fotos de páginas suas com o texto copiado. A Aura escreve com recortes reais da sua letra, nunca com uma fonte, e não reproduz assinaturas.',
                  ),
                ),
              ],
            );
            // Treino fino da voz: só com os modelos rodando neste Mac.
            final tune = Where.macCapable && Where.current == RunWhere.mac;
            final voicePanels = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (tune) ...[
                  FinetunePanel(api: widget.api),
                  const SizedBox(height: 16),
                ],
                VoicesPanel(api: widget.api),
              ],
            );
            final voices = voicePanels;
            if (c.maxWidth < 860) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  left,
                  const SizedBox(height: 16),
                  portrait,
                  const SizedBox(height: 16),
                  voices,
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: left),
                const SizedBox(width: 16),
                Expanded(
                  flex: 2,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Reveal(index: 2, child: portrait),
                      const SizedBox(height: 16),
                      Reveal(index: 3, child: voices),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'agora';
  if (d.inMinutes < 60) return 'há ${d.inMinutes} min';
  if (d.inHours < 24) return 'há ${d.inHours} h';
  return 'há ${plural(d.inDays, 'dia')}';
}

class _SourceRow extends StatelessWidget {
  const _SourceRow({
    required this.source,
    required this.first,
    required this.busy,
    required this.macUi,
    required this.onToggle,
    required this.onForget,
    this.note,
    this.action,
  });
  final AbsorbSource source;
  final bool first, busy, macUi;
  final String? note;
  final Widget? action;
  final ValueChanged<bool> onToggle;
  final VoidCallback onForget;

  @override
  Widget build(BuildContext context) {
    final s = source;
    final blockedOnWeb = s.onMac && !macUi;
    final count =
        s.group == 'rosto' || s.group == 'letra' || s.id == 'voice_reading'
        ? s.media
        : s.samples;
    final unit = switch (s.group) {
      'rosto' => count == 1 ? 'imagem' : 'imagens',
      'letra' => count == 1 ? 'página' : 'páginas',
      'fala' when s.id == 'google_meet' => count == 1 ? 'reunião' : 'reuniões',
      'fala' => count == 1 ? 'gravação' : 'gravações',
      _ => count == 1 ? 'mensagem' : 'mensagens',
    };
    final status = !s.available
        ? 'Conecte o canal em Canais para ligar'
        : blockedOnWeb
        ? 'Disponível no app do Mac'
        : !s.enabled
        ? 'Desligada'
        : s.lastRunAt == null
        ? 'Ligada, aguardando a primeira leitura'
        : '$count $unit · ${_ago(s.lastRunAt!)}';
    final problem = s.enabled ? (note ?? s.lastError) : null;

    return AnimatedOpacity(
      duration: Motion.base,
      opacity: s.available && !blockedOnWeb ? 1 : 0.55,
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 14, 12, 14),
        decoration: BoxDecoration(
          border: first
              ? const Border(top: BorderSide(color: MultuaColors.hairline))
              : const Border(top: BorderSide(color: MultuaColors.faint)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: StatusDot(on: s.enabled, live: busy),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          s.name,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (s.onMac) ...[
                        const SizedBox(width: 8),
                        const Pill('Mac'),
                      ],
                      if (s.biometric) ...[
                        const SizedBox(width: 6),
                        const Pill('biométrico'),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    s.detail,
                    style: const TextStyle(
                      color: MultuaColors.muted,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(status, style: MultuaType.eyebrow),
                  if (problem != null && problem.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      problem,
                      style: const TextStyle(
                        color: MultuaColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  if (action != null) ...[const SizedBox(height: 10), action!],
                ],
              ),
            ),
            if (s.total > 0)
              IconButton(
                tooltip: 'Esquecer o que esta fonte absorveu',
                icon: const Icon(
                  Icons.delete_outline,
                  size: 18,
                  color: MultuaColors.dim,
                ),
                onPressed: onForget,
              ),
            Switch(
              value: s.enabled,
              onChanged: !s.available || blockedOnWeb ? null : onToggle,
            ),
          ],
        ),
      ),
    );
  }
}

class _SmallAction extends StatelessWidget {
  const _SmallAction({required this.label, this.onTap, this.solid = false});
  final String label;
  final VoidCallback? onTap;
  final bool solid;

  @override
  Widget build(BuildContext context) {
    final style = ButtonStyle(
      visualDensity: VisualDensity.compact,
      minimumSize: const WidgetStatePropertyAll(Size(0, 34)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      ),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: solid
          ? FilledButton(onPressed: onTap, style: style, child: Text(label))
          : OutlinedButton(onPressed: onTap, style: style, child: Text(label)),
    );
  }
}

/// Botão de gravar ligação: um círculo que pulsa com o nível do microfone.
class _CallButton extends StatelessWidget {
  const _CallButton({required this.absorber});
  final Absorber absorber;

  @override
  Widget build(BuildContext context) {
    final on = absorber.calling;
    return Row(
      children: [
        _SmallAction(
          label: on ? 'Parar gravação' : 'Gravar ligação',
          solid: on,
          onTap: on ? absorber.stopCall : absorber.startCall,
        ),
        const SizedBox(width: 12),
        if (on) ...[
          const StatusDot(live: true),
          const SizedBox(width: 6),
          Text(
            absorber.callChunks == 0
                ? 'gravando sua voz'
                : 'gravando · ${absorber.callChunks} min aproveitados',
            style: const TextStyle(color: MultuaColors.muted, fontSize: 12),
          ),
        ] else
          const Flexible(
            child: Text(
              'Aperte quando começar uma ligação no Mac',
              style: TextStyle(color: MultuaColors.dim, fontSize: 12),
            ),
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
      title: 'Como a Aura te enxerga',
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
