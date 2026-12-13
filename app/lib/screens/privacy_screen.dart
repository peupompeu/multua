import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/ui.dart';

const _modalities = [
  ('voice', 'Voz', 'Falar com a sua voz clonada'),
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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final d = await widget.api.consents();
    if (mounted) setState(() => _data = d);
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
        'Consentimento de ${label.toLowerCase()} revogado.',
      );
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Autorizar ${label.toLowerCase()} sintética'),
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
          lead: 'O clone só usa sua voz e seu rosto com identidade verificada e autorização por tipo de mídia. Tudo fica registrado.',
        ),
        const SizedBox(height: 28),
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
            eyebrow: '${_active.length} de 3',
            title: 'Consentimentos',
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
        const SizedBox(height: 16),
        Reveal(
          index: 3,
          child: Panel(
            eyebrow: 'Sempre',
            title: 'Regras que o clone segue',
            child: Column(
              children: [
                for (final (t, d) in const [
                  (
                    'Admite que é IA',
                    'Se alguém perguntar com sinceridade, ele diz que é o seu clone digital.',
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
      ],
    );
  }
}
