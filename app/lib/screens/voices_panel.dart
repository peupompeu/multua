import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import 'absorb_dialogs.dart';

/// Outras vozes: amigos, namorada, família. Cada voz tem nome, gravações
/// próprias e o consentimento gravado pela própria pessoa. Servem só para
/// conversar e mostrar o app; nunca saem pelos canais (WhatsApp, email...).
class VoicesPanel extends StatefulWidget {
  const VoicesPanel({super.key, required this.api, this.ownerName});
  final Api api;
  final String? ownerName;

  @override
  State<VoicesPanel> createState() => _VoicesPanelState();
}

class _VoicesPanelState extends State<VoicesPanel> {
  List<VoiceProfile>? _voices;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final v = await widget.api.voices();
      if (mounted) {
        setState(() {
          _voices = v;
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on Object {
      if (mounted) setState(() => _error = 'não consegui carregar as vozes');
    }
  }

  Future<void> _add() async {
    final made = await showDialog<VoiceProfile>(
      context: context,
      builder: (_) => _AddVoiceDialog(api: widget.api),
    );
    if (made == null || !mounted) return;
    await _load();
    if (mounted) await _record(made);
  }

  Future<void> _record(VoiceProfile v) async {
    await recordVoice(context, widget.api, v);
    await _load();
  }

  Future<void> _delete(VoiceProfile v) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Apagar a voz de ${v.firstName}?'),
        content: const Text(
          'Apaga as gravações, o áudio do consentimento e os áudios gerados com esta voz. Não dá para desfazer; para usar de novo, a pessoa grava tudo outra vez.',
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
    try {
      await widget.api.deleteVoice(v.id);
      if (mounted) toast(context, 'Voz de ${v.firstName} apagada.');
    } on ApiException catch (e) {
      if (mounted) toast(context, e.toString());
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final voices = _voices;
    return Panel(
      eyebrow: 'Outras vozes',
      title: 'Amigos e família',
      padding: EdgeInsets.zero,
      action: TextButton.icon(
        onPressed: _add,
        icon: const Icon(Icons.add, size: 16),
        label: const Text('Adicionar'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 14, 20, 14),
            child: Text(
              'Para mostrar o app com a voz de outra pessoa. Ela mesma grava o consentimento, na voz dela. Essas vozes ficam só aqui dentro: ligação e Estúdio, nunca WhatsApp, email ou outros canais.',
              style: TextStyle(color: MultuaColors.muted),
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
          else if (voices == null)
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Text(
                'Carregando…',
                style: TextStyle(color: MultuaColors.dim),
              ),
            )
          else if (voices.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 18),
              child: Text(
                'Nenhuma voz ainda.',
                style: TextStyle(color: MultuaColors.dim),
              ),
            )
          else
            for (final v in voices)
              _VoiceRow(
                voice: v,
                onRecord: () => _record(v),
                onDelete: () => _delete(v),
              ),
        ],
      ),
    );
  }
}

class _VoiceRow extends StatelessWidget {
  const _VoiceRow({
    required this.voice,
    required this.onRecord,
    required this.onDelete,
  });
  final VoiceProfile voice;
  final VoidCallback onRecord, onDelete;

  @override
  Widget build(BuildContext context) {
    final v = voice;
    final (status, action) = switch (v.status) {
      'pending_consent' => ('falta o consentimento', 'Gravar consentimento'),
      'collecting' => (
        '${plural(v.clips, 'gravação', 'gravações')}, faltam frases',
        'Gravar frases',
      ),
      _ => ('pronta, só no app', 'Gravar mais'),
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 10, 12),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: MultuaColors.hairline)),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: v.active ? MultuaColors.white : Colors.transparent,
              border: Border.all(color: MultuaColors.white),
            ),
            child: Text(
              v.firstName.isEmpty ? '?' : v.firstName[0].toUpperCase(),
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: v.active ? MultuaColors.black : MultuaColors.white,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  v.name,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  '${v.relationLabel} · $status',
                  style: const TextStyle(color: MultuaColors.dim, fontSize: 13),
                ),
              ],
            ),
          ),
          TextButton(onPressed: onRecord, child: Text(action)),
          IconButton(
            tooltip: 'Apagar voz',
            icon: const Icon(Icons.delete_outline, size: 18),
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}

/// Grava a voz de outra pessoa: primeiro o consentimento, depois as frases.
Future<void> recordVoice(BuildContext context, Api api, VoiceProfile v) async {
  final List<ReadingPhrase> phrases;
  try {
    phrases = await api.voiceScript(v.id);
  } on ApiException catch (e) {
    if (context.mounted) toast(context, e.toString());
    return;
  }
  if (!context.mounted) return;
  if (!v.consented) {
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Chame ${v.firstName} para perto do Mac'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Text(
            'A primeira frase é o consentimento: ${v.firstName} lê em voz alta, com a própria voz, autorizando a cópia da voz só dentro da sua conta. A gravação fica registrada. Sem ela, a voz não é criada.\n\nNão use gravações antigas nem a voz de alguém que não está aqui.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Agora não'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text('${v.firstName} está aqui'),
          ),
        ],
      ),
    );
    if (go != true || !context.mounted) return;
  }
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ReadingDialog(
      api: api,
      phrases: phrases,
      speaker: v.firstName,
      upload: (phrase, audio) => api.uploadVoiceSample(v.id, phrase.id, audio),
    ),
  );
}

const _relations = [
  ('namorada', 'Namorada'),
  ('namorado', 'Namorado'),
  ('amigo', 'Amigo'),
  ('familia', 'Família'),
  ('colega', 'Colega'),
  ('outro', 'Outra'),
];

class _AddVoiceDialog extends StatefulWidget {
  const _AddVoiceDialog({required this.api});
  final Api api;

  @override
  State<_AddVoiceDialog> createState() => _AddVoiceDialogState();
}

class _AddVoiceDialogState extends State<_AddVoiceDialog> {
  final _name = TextEditingController();
  String _relation = 'amigo';
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final v = await widget.api.createVoice(name, _relation);
      if (mounted) Navigator.pop(context, v);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Voz de outra pessoa'),
    content: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'Nome completo da pessoa',
            ),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (id, label) in _relations)
                ChoiceChip(
                  label: Text(label),
                  selected: _relation == id,
                  onSelected: (_) => setState(() => _relation = id),
                ),
            ],
          ),
          const SizedBox(height: 18),
          const Text(
            'A pessoa precisa estar com você: ela lê uma frase de consentimento com o nome dela e um código, e depois algumas frases curtas. A voz serve só para conversar e mostrar o app aqui dentro, e você pode apagá-la quando ela pedir.',
            style: TextStyle(color: MultuaColors.muted, fontSize: 13),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: const TextStyle(color: MultuaColors.error)),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(
        onPressed: _saving ? null : _save,
        child: Text(_saving ? 'Criando…' : 'Continuar'),
      ),
    ],
  );
}

/// A voz escolhida para uma ligação ou um áudio: `null` é a sua.
class VoiceChoice {
  const VoiceChoice(this.profile);
  final VoiceProfile? profile;
}

/// Pergunta com qual voz ligar quando há vozes de outras pessoas prontas.
/// Sem nenhuma, devolve a sua direto. `null` = cancelou.
Future<VoiceChoice?> pickVoice(
  BuildContext context,
  Api api, {
  required String ownName,
}) async {
  List<VoiceProfile> ready;
  try {
    ready = (await api.voices()).where((v) => v.active).toList();
  } on Object {
    ready = const [];
  }
  if (ready.isEmpty) return const VoiceChoice(null);
  if (!context.mounted) return null;
  return showDialog<VoiceChoice>(
    context: context,
    builder: (c) => SimpleDialog(
      title: const Text('Ligar com qual voz?'),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.pop(c, const VoiceChoice(null)),
          child: ListTile(
            leading: const Icon(Icons.person_outline),
            title: const Text('A sua voz'),
            subtitle: Text(ownName),
          ),
        ),
        for (final v in ready)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, VoiceChoice(v)),
            child: ListTile(
              leading: const Icon(Icons.record_voice_over_outlined),
              title: Text('Voz de ${v.name}'),
              subtitle: const Text(
                'Demonstração; a ligação não entra no treino',
              ),
            ),
          ),
      ],
    ),
  );
}
