import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';

const _modalities = {'voice': 'Voz', 'image': 'Imagem', 'video': 'Vídeo'};

/// Verificação de identidade, consentimentos e pedidos de mídia sintética.
class PrivacyScreen extends StatefulWidget {
  const PrivacyScreen({
    super.key,
    required this.api,
    required this.user,
    required this.onChanged,
  });
  final Api api;
  final User user;
  final VoidCallback onChanged;

  @override
  State<PrivacyScreen> createState() => _PrivacyScreenState();
}

class _PrivacyScreenState extends State<PrivacyScreen> {
  Map<String, dynamic>? _data;
  String? _message;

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
      setState(() => _message = ok);
      await _load();
      widget.onChanged();
    } on ApiException catch (e) {
      setState(() => _message = e.toString());
    }
  }

  Future<void> _toggleConsent(String modality, bool on) async {
    if (!on) {
      return _run(
        () => widget.api.revokeConsent(modality),
        'Consentimento revogado.',
      );
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          'Autorizar ${_modalities[modality]!.toLowerCase()} sintética',
        ),
        content: Text(
          'Você autoriza o Multua a gerar ${_modalities[modality]!.toLowerCase()} com a sua aparência ou voz, '
          'apenas quando você pedir. Todo conteúdo gerado leva marca de conteúdo sintético. '
          'Você pode revogar a qualquer momento. (Termos ${_data?['current_terms_version']})',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Autorizo'),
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

  Future<void> _generate(String modality) async {
    final ctrl = TextEditingController();
    final prompt = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Gerar ${_modalities[modality]}'),
        content: TextField(
          controller: ctrl,
          maxLines: 3,
          decoration: const InputDecoration(hintText: 'Descreva o que gerar'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Gerar'),
          ),
        ],
      ),
    );
    if (prompt == null) return;
    try {
      final job = await widget.api.generateMedia(modality, prompt);
      setState(() => _message = job['error'] ?? 'Pedido enviado.');
    } on ApiException catch (e) {
      setState(() => _message = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final status =
        _data?['identity_status'] as String? ?? widget.user.identityStatus;
    final statusText = switch (status) {
      'verified' => 'Identidade verificada',
      'pending' => 'Verificação em análise',
      'rejected' => 'Verificação recusada. Envie de novo.',
      _ => 'Identidade não verificada',
    };
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: ListTile(
            leading: Icon(
              status == 'verified' ? Icons.verified : Icons.badge_outlined,
            ),
            title: Text(statusText),
            subtitle: const Text(
              'Necessária para gerar voz, imagem ou vídeo seus.',
            ),
            trailing: (status == 'none' || status == 'rejected')
                ? FilledButton(
                    // Assunção da v0.1: o upload do documento e da selfie entra junto com o provedor de KYC.
                    onPressed: () => _run(
                      () => widget.api.requestVerification({
                        'method': 'manual_review',
                      }),
                      'Enviado para análise.',
                    ),
                    child: const Text('Verificar'),
                  )
                : null,
          ),
        ),
        const SizedBox(height: 12),
        Text('Consentimentos', style: Theme.of(context).textTheme.titleMedium),
        for (final m in _modalities.entries)
          SwitchListTile(
            title: Text(m.value),
            subtitle: Text(
              _active.contains(m.key) ? 'Autorizado' : 'Não autorizado',
            ),
            value: _active.contains(m.key),
            onChanged: _data == null ? null : (v) => _toggleConsent(m.key, v),
          ),
        const SizedBox(height: 12),
        Text('Gerar mídia', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            for (final m in _modalities.entries)
              OutlinedButton(
                onPressed: () => _generate(m.key),
                child: Text(m.value),
              ),
          ],
        ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_message!),
          ),
      ],
    );
  }
}
