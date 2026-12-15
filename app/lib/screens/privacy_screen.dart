import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/ui.dart';

const _modalities = [
  ('voice', 'Voz', 'Sua Aura fala com a sua voz'),
  ('image', 'Imagem', 'Criar fotos com o seu rosto'),
  ('video', 'Vídeo', 'Vídeos seus falando um texto'),
  (
    'handwriting',
    'Letra à mão',
    'Textos escritos com a sua letra, nunca assinaturas',
  ),
];

/// Identidade, consentimentos por modalidade e as regras que o clone segue.
class PrivacyScreen extends StatefulWidget {
  const PrivacyScreen({
    super.key,
    required this.api,
    required this.user,
    required this.onChanged,
  });
  final Api api;
  final User user;
  final Future<void> Function() onChanged;

  @override
  State<PrivacyScreen> createState() => _PrivacyScreenState();
}

class _PrivacyScreenState extends State<PrivacyScreen> {
  Map<String, dynamic>? _data;
  List<AbsorbSource> _sources = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final d = await widget.api.consents();
    AbsorbState? a;
    try {
      a = await widget.api.sources();
    } on Object {
      // Sem a lista de fontes a tela ainda mostra as mídias.
    }
    if (mounted) {
      setState(() {
        _data = d;
        if (a != null) {
          _sources = a.sources.where((s) => s.channel == null).toList();
        }
      });
    }
  }

  Set<String> get _active => {
    for (final c in (_data?['consents'] as List? ?? []))
      if (c['revoked_at'] == null &&
          c['terms_version'] == _data?['current_terms_version'])
        c['modality'] as String,
  };

  Future<void> _run(Future<void> Function() action, String ok) async {
    try {
      await action();
      if (mounted) toast(context, ok);
      await _load();
      await widget.onChanged();
    } on ApiException catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  Future<void> _toggle(String modality, String label, bool on) async {
    if (!on) {
      return _run(
        () => widget.api.revokeConsent(modality),
        '$label desligado.',
      );
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Religar ${label.toLowerCase()}'),
        content: SizedBox(
          width: 440,
          child: Text(
            'Você autoriza o Multua a gerar ${label.toLowerCase()} com a sua aparência ou voz, '
            'só quando você pedir. Todo arquivo leva marca de conteúdo sintético. '
            'Dá para revogar a qualquer momento.\n\nTermos ${_data?['current_terms_version']}',
            style: const TextStyle(color: MultuaColors.muted, height: 1.45),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          SizedBox(
            width: 140,
            child: FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Autorizo'),
            ),
          ),
        ],
      ),
    );
    if (accepted == true) {
      await _run(
        () =>
            widget.api.grantConsent(modality, _data!['current_terms_version']),
        'Consentimento registrado.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final status =
        _data?['identity_status'] as String? ?? widget.user.identityStatus;
    final (title, detail) = switch (status) {
      'verified' => ('Verificada', 'Você pode liberar voz, imagem e vídeo.'),
      'pending' => ('Em análise', 'Nossa equipe revisa em até 1 dia útil.'),
      'rejected' => ('Recusada', 'Envie de novo com fotos mais nítidas.'),
      _ => ('Não verificada', 'Necessária antes de qualquer mídia sintética.'),
    };
    final canRequest = status == 'none' || status == 'rejected';
    return PageBody(
      maxWidth: 900,
      children: [
        const PageHeader(
          eyebrow: 'Privacidade',
          title: 'Você no controle',
          lead: 'Você autorizou tudo no começo. Aqui desliga o que quiser, quando quiser. Tudo fica registrado.',
        ),
        const SizedBox(height: 28),
        if (_data != null && _data!['privacy_consented_at'] == null) ...[
          Panel(
            padding: const EdgeInsets.all(22),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Uma autorização só libera tudo: sua voz, seu rosto, sua letra e as mensagens que você envia. Depois você desliga o que quiser aqui.',
                    style: TextStyle(color: MultuaColors.muted, height: 1.45),
                  ),
                ),
                const SizedBox(width: 16),
                SizedBox(
                  width: 170,
                  child: FilledButton(
                    onPressed: () =>
                        _run(widget.api.acceptPrivacy, 'Tudo autorizado.'),
                    child: const Text('Autorizar tudo'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        Reveal(
          index: 1,
          child: Panel(
            highlight: status == 'verified',
            padding: const EdgeInsets.all(22),
            child: Row(
              children: [
                Icon(
                  status == 'verified' ? Icons.verified : Icons.badge_outlined,
                  size: 28,
                  color: status == 'verified'
                      ? MultuaColors.black
                      : MultuaColors.white,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'IDENTIDADE',
                        style: MultuaType.eyebrow.copyWith(
                          color: status == 'verified'
                              ? MultuaColors.black.withValues(alpha: 0.5)
                              : null,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        title,
                        style: MultuaType.sectionTitle.copyWith(
                          fontSize: 20,
                          color: status == 'verified'
                              ? MultuaColors.black
                              : MultuaColors.white,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        detail,
                        style: TextStyle(
                          color: status == 'verified'
                              ? MultuaColors.black.withValues(alpha: 0.6)
                              : MultuaColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
                if (canRequest)
                  SizedBox(
                    width: 150,
                    child: FilledButton(
                      // v0.1: revisão manual no backoffice; upload de documento e selfie entra com o KYC.
                      onPressed: () => _run(
                        () => widget.api.requestVerification({
                          'method': 'manual_review',
                        }),
                        'Enviado para análise.',
                      ),
                      child: const Text('Verificar'),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Reveal(
          index: 2,
          child: Panel(
            eyebrow: '${_active.length} de ${_modalities.length}',
            title: 'Criar como você',
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < _modalities.length; i++)
                  Container(
                    padding: const EdgeInsets.fromLTRB(20, 14, 14, 14),
                    decoration: BoxDecoration(
                      border: i == 0
                          ? null
                          : const Border(
                              top: BorderSide(color: MultuaColors.hairline),
                            ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _modalities[i].$2,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                _modalities[i].$3,
                                style: const TextStyle(
                                  color: MultuaColors.dim,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: _active.contains(_modalities[i].$1),
                          onChanged: _data == null
                              ? null
                              : (v) => _toggle(
                                  _modalities[i].$1,
                                  _modalities[i].$2,
                                  v,
                                ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (_sources.isNotEmpty) ...[
          const SizedBox(height: 16),
          Reveal(
            index: 3,
            child: Panel(
              eyebrow:
                  '${_sources.where((s) => s.enabled).length} de ${_sources.length}',
              title: 'Sua voz',
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  for (var i = 0; i < _sources.length; i++)
                    _SwitchRow(
                      first: i == 0,
                      title: _sources[i].name,
                      detail: _sources[i].detail,
                      value: _sources[i].enabled,
                      onChanged: (v) => _run(
                        () =>
                            widget.api.setSource(_sources[i].id, v, accept: v),
                        v
                            ? '${_sources[i].name} ligado.'
                            : '${_sources[i].name} desligado.',
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        Reveal(
          index: 4,
          child: Panel(
            eyebrow: 'Sempre',
            title: 'Regras que a Aura segue',
            child: Column(
              children: [
                for (final (t, d) in const [
                  (
                    'Admite que é IA',
                    'Se alguém perguntar com sinceridade, ela diz que é a sua Aura, a sua versão digital.',
                  ),
                  (
                    'Rascunho por padrão',
                    'Nos canais, nada é enviado sem você aprovar, a não ser que você ligue o automático.',
                  ),
                  (
                    'Marca d\'água',
                    'Voz, imagem e vídeo saem com metadado de conteúdo sintético.',
                  ),
                  (
                    'Só você pede',
                    'Ninguém mais gera mídia com o seu rosto ou a sua voz.',
                  ),
                ])
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 3),
                          child: StatusDot(),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                t,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                d,
                                style: const TextStyle(
                                  color: MultuaColors.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 28),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: _reset,
            style: TextButton.styleFrom(foregroundColor: MultuaColors.error),
            child: const Text('Apagar minha Aura e começar do zero'),
          ),
        ),
      ],
    );
  }

  /// Reset completo: apaga o clone e tudo o que ele aprendeu; a conta fica.
  Future<void> _reset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Apagar sua Aura?'),
        content: const SizedBox(
          width: 440,
          child: Text(
            'Some tudo o que ele aprendeu: conversas, amostras de voz, rosto, letra, '
            'fontes ligadas e consentimentos. Não dá para desfazer. Sua conta continua, '
            'e você começa de novo pela conversa de apresentação.',
            style: TextStyle(color: MultuaColors.muted, height: 1.45),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: MultuaColors.error),
            child: const Text('Apagar tudo'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.deleteClone();
      await widget.onChanged(); // sem clone, o app volta para a apresentação
    } on ApiException catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.first,
    required this.title,
    required this.detail,
    required this.value,
    required this.onChanged,
  });
  final bool first;
  final String title, detail;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 14, 14, 14),
      decoration: BoxDecoration(
        border: first
            ? null
            : const Border(top: BorderSide(color: MultuaColors.hairline)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  detail,
                  style: const TextStyle(color: MultuaColors.dim, fontSize: 13),
                ),
              ],
            ),
          ),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}
