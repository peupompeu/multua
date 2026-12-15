import 'dart:async';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';
import '../native/native.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import 'handwriting_dialogs.dart';

const _modalities = [
  ('voice', 'Voz', 'Diga algo com a sua voz', Icons.graphic_eq),
  ('image', 'Imagem', 'Uma foto sua em outra cena', Icons.crop_original),
  ('video', 'Vídeo', 'Você falando um texto', Icons.videocam_outlined),
  ('handwriting', 'Letra', 'Um texto na sua letra', Icons.draw_outlined),
];

const _finishes = [
  ('limpo', 'Limpo'),
  ('papel', 'No papel'),
  ('foto', 'Foto da folha'),
  ('digitalizacao', 'Digitalizado'),
];
const _pages = [('a4', 'A4'), ('a5', 'A5'), ('carta', 'Carta')];

/// Estúdio: referências (voz e rosto), pedidos de geração e a galeria do que saiu.
class StudioScreen extends StatefulWidget {
  const StudioScreen({
    super.key,
    required this.api,
    required this.user,
    required this.go,
  });
  final Api api;
  final User user;
  final ValueChanged<Section> go;

  @override
  State<StudioScreen> createState() => _StudioScreenState();
}

class _StudioScreenState extends State<StudioScreen> {
  final _prompt = TextEditingController();
  String _modality = 'voice';
  String _finish = 'limpo';
  String _page = 'a4';
  List<MediaReference> _refs = [];
  List<MediaJob> _jobs = [];
  List<VoiceVersion> _versions = [];

  /// Vozes de outras pessoas prontas (só áudio, só no app) e a escolhida.
  List<VoiceProfile> _voices = [];
  String? _voiceId;
  final Map<String, Uint8List> _files = {};
  bool _uploading = false;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final r = await Future.wait([
      widget.api.references(),
      widget.api.mediaJobs(),
    ]);
    if (!mounted) return;
    setState(() {
      _refs = r[0] as List<MediaReference>;
      _jobs = r[1] as List<MediaJob>;
    });
    widget.api
        .voices()
        .then((v) {
          if (!mounted) return;
          setState(() {
            _voices = v.where((p) => p.active).toList();
            if (!_voices.any((p) => p.id == _voiceId)) _voiceId = null;
          });
        })
        .catchError((_) {});
    widget.api
        .voiceVersions()
        .then((v) {
          if (mounted) setState(() => _versions = v);
        })
        .catchError((_) {});
    for (final j in _jobs.where(
      (j) =>
          j.status == 'done' &&
          (j.modality == 'image' ||
              (j.modality == 'handwriting' && j.mime == 'image/png')),
    )) {
      if (!_files.containsKey(j.id)) {
        widget.api.mediaFile(j.id).then((b) {
          if (mounted) setState(() => _files[j.id] = b);
        });
      }
    }
    final pending = _jobs.any((j) => j.pending);
    _poll?.cancel();
    if (pending) _poll = Timer(const Duration(seconds: 2), _load);
  }

  Future<void> _upload(String kind) async {
    final file = await openFile(
      acceptedTypeGroups: [
        kind == 'voice'
            ? const XTypeGroup(
                label: 'Áudio',
                extensions: ['wav', 'mp3', 'm4a', 'flac'],
                uniformTypeIdentifiers: ['public.audio'],
              )
            : const XTypeGroup(
                label: 'Foto',
                extensions: ['png', 'jpg', 'jpeg', 'webp'],
                uniformTypeIdentifiers: ['public.image'],
              ),
      ],
    );
    if (file == null) return;
    final ext = file.name.split('.').last.toLowerCase();
    final mime = switch (ext) {
      'wav' => 'audio/wav',
      'mp3' => 'audio/mpeg',
      'm4a' => 'audio/mp4',
      'flac' => 'audio/flac',
      'png' => 'image/png',
      'webp' => 'image/webp',
      _ => 'image/jpeg',
    };
    setState(() => _uploading = true);
    try {
      await widget.api.addReference(kind, mime, await file.readAsBytes());
      await _load();
    } on ApiException catch (e) {
      if (mounted) toast(context, e.toString());
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _generate() async {
    if (_prompt.text.trim().isEmpty) return;
    try {
      await widget.api.generateMedia(
        _modality,
        _prompt.text.trim(),
        options: _modality == 'handwriting'
            ? {'finish': _finish, 'page': _page}
            : null,
        voiceProfileId: _modality == 'voice' ? _voiceId : null,
      );
      _prompt.clear();
      await _load();
    } on ApiException catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  final _speech = Speech();

  Future<void> _sortVoices() async {
    setState(() => _uploading = true);
    try {
      final r = await widget.api.sortVoices();
      if (mounted) {
        toast(
          context,
          '${r['own']} seus, ${r['other']} de outra pessoa, ${r['mixed']} misturados (ficou só a sua parte).',
        );
      }
      await _load();
    } on ApiException catch (e) {
      if (mounted) toast(context, e.toString());
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _play(MediaReference r) async {
    try {
      await _speech.stopSpeaking();
      await _speech.play(await widget.api.referenceData(r.id));
    } on ApiException catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final verified = widget.user.identityStatus == 'verified';
    final voices = _refs.where((r) => r.kind == 'voice').length;
    final faces = _refs.where((r) => r.kind == 'face').length;
    final handwritingPages = _refs.where((r) => r.kind == 'handwriting').length;
    return PageBody(
      children: [
        PageHeader(
          eyebrow: 'Estúdio',
          title: 'Sua voz, seu rosto, sua letra',
          lead: 'Modelos abertos rodando na nossa infraestrutura. Tudo sai marcado como conteúdo sintético e só você pode pedir.',
          trailing: verified
              ? const Pill('identidade verificada', solid: true)
              : TextButton(
                  onPressed: () => widget.go(Section.privacy),
                  child: const Text('Verificar identidade'),
                ),
        ),
        const SizedBox(height: 28),
        Reveal(
          index: 1,
          child: ResponsiveGrid(
            min: 400,
            gap: 16,
            children: [
              _RefPanel(
                title: 'Voz',
                eyebrow: plural(voices, 'amostra'),
                detail:
                    '30 segundos ou mais falando naturalmente, sem música de fundo. '
                    'Depois de cada ligação, as falas limpas que são suas melhoram a voz da Aura. '
                    'Os trechos que você marcar entram sempre.',
                header: _versions.isEmpty ? null : VoiceEvolution(_versions),
                busy: _uploading,
                refs: _refs.where((r) => r.kind == 'voice').toList(),
                onAdd: () => _upload('voice'),
                onDelete: (id) async {
                  await widget.api.deleteReference(id);
                  await _load();
                },
                onPlay: Speech.available ? _play : null,
                onSort: _sortVoices,
                onChoose: (r) async {
                  await widget.api.chooseReference(
                    r.id,
                    r.meta['use'] == true ? null : true,
                  );
                  await _load();
                },
              ),
              _RefPanel(
                title: 'Rosto',
                eyebrow: plural(faces, 'foto'),
                detail: 'Fotos nítidas, de frente, boa luz. Até 4 são usadas.',
                busy: _uploading,
                refs: _refs.where((r) => r.kind == 'face').toList(),
                onAdd: () => _upload('face'),
                onDelete: (id) async {
                  await widget.api.deleteReference(id);
                  await _load();
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Reveal(
          index: 2,
          child: Panel(
            eyebrow: 'Novo pedido',
            title: 'O que gerar',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    for (final (id, label, hint, icon) in _modalities)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Tap(
                            onTap: () => setState(() => _modality = id),
                            child: AnimatedContainer(
                              duration: Motion.base,
                              curve: Motion.emphasized,
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: _modality == id
                                    ? MultuaColors.white
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: _modality == id
                                      ? MultuaColors.white
                                      : MultuaColors.hairline,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    icon,
                                    size: 20,
                                    color: _modality == id
                                        ? MultuaColors.black
                                        : MultuaColors.white,
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    label,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: _modality == id
                                          ? MultuaColors.black
                                          : MultuaColors.white,
                                    ),
                                  ),
                                  Text(
                                    hint,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: _modality == id
                                          ? MultuaColors.black.withValues(
                                              alpha: 0.6,
                                            )
                                          : MultuaColors.dim,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _prompt,
                  minLines: 2,
                  maxLines: 5,
                  decoration: InputDecoration(
                    hintText: switch (_modality) {
                      'image' =>
                        'Ex.: eu num café em Lisboa, luz de fim de tarde',
                      'handwriting' => 'O texto exato a escrever. Ele não é corrigido: erros saem como estão.',
                      _ =>
                        'Ex.: Oi, aqui é a minha Aura. Já te respondo direito!',
                    },
                  ),
                ),
                if (_modality == 'voice' && _voices.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _Chip(
                        label: 'Minha voz',
                        selected: _voiceId == null,
                        onTap: () => setState(() => _voiceId = null),
                      ),
                      for (final v in _voices)
                        _Chip(
                          label: 'Voz de ${v.firstName}',
                          selected: _voiceId == v.id,
                          onTap: () => setState(() => _voiceId = v.id),
                        ),
                    ],
                  ),
                  if (_voiceId != null)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text(
                        'Para mostrar o app. O áudio sai marcado com o nome da pessoa e não pode ser usado nos canais.',
                        style: TextStyle(color: MultuaColors.dim, fontSize: 12),
                      ),
                    ),
                ],
                if (_modality == 'handwriting') ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final (id, label) in _finishes)
                        _Chip(
                          label: label,
                          selected: _finish == id,
                          onTap: () => setState(() => _finish = id),
                        ),
                      const SizedBox(width: 12),
                      for (final (id, label) in _pages)
                        _Chip(
                          label: label,
                          selected: _page == id,
                          onTap: () => setState(() => _page = id),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    handwritingPages == 0
                        ? 'Antes, adicione uma página escrita por você em Sua voz, Letra.'
                        : 'Usa ${plural(handwritingPages, 'página sua', 'páginas suas')}. Assinaturas não são geradas.',
                    style: const TextStyle(
                      color: MultuaColors.dim,
                      fontSize: 13,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                    width: 180,
                    child: FilledButton(
                      onPressed: _generate,
                      child: const Text('Gerar'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Reveal(
          index: 3,
          child: Panel(
            eyebrow: '${_jobs.length}',
            title: 'Galeria',
            padding: EdgeInsets.zero,
            child: _jobs.isEmpty
                ? const EmptyNote(title: 'Nada gerado ainda')
                : Column(
                    children: [
                      for (var i = 0; i < _jobs.length; i++)
                        _JobRow(
                          job: _jobs[i],
                          image: _files[_jobs[i].id],
                          first: i == 0,
                          onTap:
                              _jobs[i].modality == 'handwriting' &&
                                  _jobs[i].status == 'done'
                              ? () => showDialog<void>(
                                  context: context,
                                  builder: (_) => HandwritingResultDialog(
                                    job: _jobs[i],
                                    image: _files[_jobs[i].id],
                                  ),
                                )
                              : null,
                        ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

class _RefPanel extends StatelessWidget {
  const _RefPanel({
    required this.title,
    required this.eyebrow,
    required this.detail,
    required this.refs,
    required this.busy,
    required this.onAdd,
    required this.onDelete,
    this.onPlay,
    this.onChoose,
    this.onSort,
    this.header,
  });
  final Widget? header;
  final String title, eyebrow, detail;
  final List<MediaReference> refs;
  final bool busy;
  final VoidCallback onAdd;
  final ValueChanged<String> onDelete;
  final ValueChanged<MediaReference>? onPlay;
  final ValueChanged<MediaReference>? onChoose;
  final VoidCallback? onSort;

  @override
  Widget build(BuildContext context) {
    return Panel(
      eyebrow: eyebrow,
      title: title,
      action: IconButton(
        tooltip: 'Adicionar',
        onPressed: busy ? null : onAdd,
        icon: const Icon(Icons.add, size: 18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(detail, style: const TextStyle(color: MultuaColors.muted)),
          ?header,
          if (onSort != null && refs.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: busy ? null : onSort,
                icon: const Icon(Icons.record_voice_over_outlined, size: 16),
                label: const Text('Separar a minha voz das outras'),
              ),
            ),
          for (final r in refs)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  if (onChoose != null)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: r.meta['use'] == true
                          ? 'Usado na sua voz'
                          : 'Usar na sua voz',
                      onPressed: () => onChoose!(r),
                      icon: Icon(
                        r.meta['use'] == true
                            ? Icons.check_circle
                            : r.meta['use'] == false
                            ? Icons.block
                            : Icons.radio_button_unchecked,
                        size: 18,
                        color: r.meta['use'] == true
                            ? MultuaColors.white
                            : MultuaColors.dim,
                      ),
                    )
                  else ...[
                    const StatusDot(),
                    const SizedBox(width: 10),
                  ],
                  if (onPlay != null)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Ouvir',
                      onPressed: () => onPlay!(r),
                      icon: const Icon(Icons.play_arrow, size: 18),
                    ),
                  if (r.meta['speaker'] == 'other' ||
                      r.meta['speaker'] == 'mixed')
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Text(
                        r.meta['speaker'] == 'other'
                            ? 'outra pessoa'
                            : 'só a sua parte',
                        style: const TextStyle(
                          color: MultuaColors.dim,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  Expanded(
                    child: Text(
                      r.transcript ??
                          '${r.mime.split('/').last}, ${(r.bytes / 1024).round()} KB',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => onDelete(r.id),
                    icon: const Icon(
                      Icons.close,
                      size: 14,
                      color: MultuaColors.dim,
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

/// A semelhança da voz da Aura com a voz real, a cada atualização do perfil.
class VoiceEvolution extends StatelessWidget {
  const VoiceEvolution(this.versions, {super.key});

  /// Da mais nova para a mais antiga.
  final List<VoiceVersion> versions;

  static String _n(double v) => v.toStringAsFixed(2).replaceAll('.', ',');

  @override
  Widget build(BuildContext context) {
    const dim = TextStyle(color: MultuaColors.dim, fontSize: 12);
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Semelhança com a sua voz: ${_n(versions.first.similarity)}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          const Text(
            'Suas próprias gravações costumam ficar entre 0,70 e 0,87.',
            style: dim,
          ),
          const SizedBox(height: 10),
          for (final v in versions.take(6))
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 44,
                    child: Text(
                      '${v.createdAt.day.toString().padLeft(2, '0')}/${v.createdAt.month.toString().padLeft(2, '0')}',
                      style: dim,
                    ),
                  ),
                  Expanded(
                    child: ExcludeSemantics(
                      child: LinearProgressIndicator(
                        value: v.similarity.clamp(0, 1),
                        minHeight: 4,
                        color: MultuaColors.white,
                        backgroundColor: MultuaColors.hairline,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    v.similarity > v.before
                        ? 'de ${_n(v.before)} para ${_n(v.similarity)}'
                        : '${_n(v.similarity)} no início',
                    style: dim,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _JobRow extends StatelessWidget {
  const _JobRow({
    required this.job,
    required this.image,
    required this.first,
    this.onTap,
  });
  final MediaJob job;
  final Uint8List? image;
  final bool first;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final label = switch (job.status) {
      'queued' => 'na fila',
      'running' => 'gerando',
      'done' => 'pronto',
      'failed' => 'falhou',
      _ => job.status,
    };
    return Tap(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
        decoration: BoxDecoration(
          border: first
              ? null
              : const Border(top: BorderSide(color: MultuaColors.hairline)),
        ),
        child: Row(
          children: [
            Container(
              width: 56,
              height: 56,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: MultuaColors.hairline),
              ),
              child: image != null
                  ? Image.memory(image!, fit: BoxFit.cover)
                  : Icon(
                      switch (job.modality) {
                        'voice' => Icons.graphic_eq,
                        'video' => Icons.videocam_outlined,
                        'handwriting' => Icons.draw_outlined,
                        _ => Icons.crop_original,
                      },
                      size: 20,
                      color: MultuaColors.muted,
                    ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    job.prompt,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    job.error ??
                        (job.voiceName != null
                            ? 'voz de ${job.voiceName}'
                            : job.modality),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: job.error != null
                          ? MultuaColors.error
                          : MultuaColors.dim,
                    ),
                  ),
                ],
              ),
            ),
            if (job.pending) ...[
              const StatusDot(live: true),
              const SizedBox(width: 6),
            ],
            Pill(label, solid: job.status == 'done'),
          ],
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ChoiceChip(
    label: Text(label),
    selected: selected,
    selectedColor: MultuaColors.white,
    labelStyle: TextStyle(
      color: selected ? MultuaColors.black : MultuaColors.muted,
    ),
    showCheckmark: false,
    onSelected: (_) => onTap(),
  );
}
