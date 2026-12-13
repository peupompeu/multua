import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../local_llm.dart';
import 'settings_screen.dart' show runtimeSummary;
import '../models.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets/presence.dart';
import '../widgets/ui.dart';

/// Visão geral: quem é o clone hoje, números que importam e o próximo passo.
class TodayScreen extends StatefulWidget {
  const TodayScreen({
    super.key,
    required this.api,
    required this.user,
    required this.clone,
    required this.local,
    required this.go,
  });
  final Api api;
  final User user;
  final CloneProfile clone;
  final LocalLlm local;
  final ValueChanged<Section> go;

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen> {
  int _samples = 0, _conversations = 0, _pending = 0, _references = 0;
  List<Integration> _integrations = [];
  Set<String> _consents = {};
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = widget.api;
    Future<T?> safe<T>(Future<T> f) async {
      try {
        return await f;
      } catch (_) {
        return null;
      }
    }

    final r = await Future.wait([
      safe(api.samples()),
      safe(api.conversations()),
      safe(api.integrations()),
      safe(api.drafts()),
      safe(api.consents()),
      safe(api.references()),
    ]);
    if (!mounted) return;
    final consents = r[4] as Map<String, dynamic>?;
    setState(() {
      _samples = (r[0] as List?)?.length ?? 0;
      _conversations = (r[1] as List?)?.length ?? 0;
      _integrations = (r[2] as List<Integration>?) ?? [];
      _pending = (r[3] as List?)?.length ?? 0;
      _references = (r[5] as List?)?.length ?? 0;
      _consents = {
        for (final c in (consents?['consents'] as List? ?? []))
          if (c['revoked_at'] == null) c['modality'] as String,
      };
      _loaded = true;
    });
  }

  String get _greeting {
    final h = DateTime.now().hour;
    final first = widget.user.name.split(' ').first;
    if (h < 12) return 'Bom dia, $first.';
    if (h < 18) return 'Boa tarde, $first.';
    return 'Boa noite, $first.';
  }

  @override
  Widget build(BuildContext context) {
    final clone = widget.clone;
    final connected = _integrations.where((i) => i.connected).length;
    final steps = [
      (
        'Conte quem você é',
        'Questionário e bio feitos na criação',
        true,
        Section.train,
      ),
      (
        'Ligue as fontes',
        _samples == 0
            ? 'WhatsApp, emails, voz e rosto, absorvidos sozinhos'
            : plural(_samples, 'amostra absorvida', 'amostras absorvidas'),
        _samples >= 3,
        Section.train,
      ),
      (
        'Primeiro treino',
        clone.isReady
            ? 'Persona gerada, e retreinada sozinha'
            : 'Acontece sozinho com as primeiras amostras',
        clone.isReady,
        Section.train,
      ),
      (
        'Converse e ajuste',
        _conversations == 0
            ? 'Teste se ele responde como você'
            : '${plural(_conversations, 'conversa')} de teste',
        _conversations > 0,
        Section.chat,
      ),
      (
        'Conecte um canal',
        connected == 0
            ? 'WhatsApp, email, Slack, Teams, Chat ou Meet'
            : plural(connected, 'canal conectado', 'canais conectados'),
        connected > 0,
        Section.channels,
      ),
      (
        'Libere voz e rosto',
        widget.user.identityStatus == 'verified'
            ? '${_consents.length} de 3 consentimentos, ${plural(_references, 'referência')}'
            : 'Verifique a identidade e autorize cada mídia',
        widget.user.identityStatus == 'verified' && _consents.isNotEmpty,
        Section.privacy,
      ),
    ];
    final currentIdx = steps.indexWhere((s) => !s.$3);
    final doneCount = steps.where((s) => s.$3).length;

    return PageBody(
      children: [
        Reveal(
          child: Panel(
            padding: const EdgeInsets.all(28),
            child: LayoutBuilder(
              builder: (context, c) {
                final row = c.maxWidth > 620;
                final presence = ClonePresence(
                  size: row ? 168 : 132,
                  state: clone.isReady
                      ? PresenceState.idle
                      : PresenceState.empty,
                );
                final text = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Eyebrow(_greeting),
                    const SizedBox(height: 12),
                    Text(
                      clone.isReady
                          ? '${clone.displayName} está pronto para falar por você.'
                          : '${clone.displayName} ainda está aprendendo quem você é.',
                      style: MultuaType.pageTitle.copyWith(fontSize: 34),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _pending > 0
                          ? '${plural(_pending, 'resposta')} esperando sua aprovação.'
                          : connected > 0
                          ? 'Tudo em dia em ${plural(connected, 'canal', 'canais')}.'
                          : 'Próximo passo: ${steps[currentIdx < 0 ? 0 : currentIdx].$1.toLowerCase()}.',
                      style: MultuaType.lead,
                    ),
                    const SizedBox(height: 22),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        SizedBox(
                          width: 200,
                          child: FilledButton(
                            onPressed: () => widget.go(
                              _pending > 0
                                  ? Section.approvals
                                  : currentIdx >= 0
                                  ? steps[currentIdx].$4
                                  : Section.chat,
                            ),
                            child: Text(
                              _pending > 0
                                  ? 'Revisar respostas'
                                  : currentIdx >= 0
                                  ? 'Continuar'
                                  : 'Conversar',
                            ),
                          ),
                        ),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 52),
                            padding: const EdgeInsets.symmetric(horizontal: 18),
                          ),
                          onPressed: () => widget.go(Section.chat),
                          icon: const Icon(Icons.chat_bubble_outline, size: 18),
                          label: const Text('Falar com o clone'),
                        ),
                      ],
                    ),
                  ],
                );
                return row
                    ? Row(
                        children: [
                          presence,
                          const SizedBox(width: 36),
                          Expanded(child: text),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [presence, const SizedBox(height: 20), text],
                      );
              },
            ),
          ),
        ),
        const SizedBox(height: 16),
        Reveal(
          index: 1,
          child: ResponsiveGrid(
            min: 220,
            children: [
              StatTile(
                label: 'Amostras',
                value: _samples,
                caption: 'textos seus',
                onTap: () => widget.go(Section.train),
              ),
              StatTile(
                label: 'Conversas',
                value: _conversations,
                caption: 'de teste',
                onTap: () => widget.go(Section.chat),
              ),
              StatTile(
                label: 'Canais',
                value: connected,
                caption: 'de 6 disponíveis',
                onTap: () => widget.go(Section.channels),
              ),
              StatTile(
                label: 'Aprovações',
                value: _pending,
                caption: _pending == 0 ? 'nada pendente' : 'esperando você',
                onTap: () => widget.go(Section.approvals),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Reveal(
          index: 2,
          child: LayoutBuilder(
            builder: (context, c) {
              final journey = Panel(
                eyebrow: '$doneCount de ${steps.length}',
                title: 'Jornada do clone',
                action: SizedBox(
                  width: 96,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: doneCount / steps.length),
                      duration: Motion.slow,
                      curve: Motion.enter,
                      builder: (_, v, _) => LinearProgressIndicator(
                        value: v,
                        minHeight: 4,
                        backgroundColor: MultuaColors.faint,
                      ),
                    ),
                  ),
                ),
                child: !_loaded
                    ? const SizedBox(height: 120)
                    : Column(
                        children: [
                          for (var i = 0; i < steps.length; i++)
                            StepRow(
                              n: i + 1,
                              title: steps[i].$1,
                              detail: steps[i].$2,
                              done: steps[i].$3,
                              current: i == currentIdx,
                              last: i == steps.length - 1,
                              onTap: () => widget.go(steps[i].$4),
                            ),
                        ],
                      ),
              );
              final side = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ListenableBuilder(
                    listenable: widget.local.runtime,
                    builder: (context, _) => Panel(
                      eyebrow: 'Onde ele pensa',
                      title: widget.local.enabled
                          ? 'Neste Mac'
                          : 'Na nuvem do Multua',
                      action: Pill(
                        widget.local.enabled ? 'local' : 'nuvem',
                        solid: widget.local.enabled,
                      ),
                      child: Text(
                        !widget.local.enabled
                            ? 'Modelos open source (Qwen4) na nossa infraestrutura. Dá para rodar no Mac em Ajustes.'
                            : widget.local.embedded
                            ? '${runtimeSummary(widget.local.runtime)}. Suas conversas de teste não saem do computador.'
                            : 'Suas conversas de teste rodam no seu servidor local. Nada sai do computador.',
                        style: const TextStyle(color: MultuaColors.muted),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Panel(
                    eyebrow: 'Canais',
                    title: connected == 0 ? 'Nenhum ainda' : 'Conectados',
                    action: TextButton(
                      onPressed: () => widget.go(Section.channels),
                      child: const Text('Abrir'),
                    ),
                    child: connected == 0
                        ? const Text(
                            'Conecte um canal e o clone começa a preparar respostas para você aprovar.',
                            style: TextStyle(color: MultuaColors.muted),
                          )
                        : Column(
                            children: [
                              for (final i in _integrations.where(
                                (i) => i.connected,
                              ))
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 6,
                                  ),
                                  child: Row(
                                    children: [
                                      const StatusDot(live: true),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(channelName(i.channel)),
                                      ),
                                      Text(
                                        i.replyMode == 'auto'
                                            ? 'responde sozinho'
                                            : 'rascunho',
                                        style: const TextStyle(
                                          color: MultuaColors.dim,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                  ),
                ],
              );
              if (c.maxWidth < 820) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [journey, const SizedBox(height: 16), side],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 3, child: journey),
                  const SizedBox(width: 16),
                  Expanded(flex: 2, child: side),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

String channelName(String id) => switch (id) {
  'whatsapp' => 'WhatsApp',
  'email' => 'Gmail',
  'google_chat' => 'Google Chat',
  'teams' => 'Microsoft Teams',
  'slack' => 'Slack',
  'google_meet' => 'Google Meet',
  _ => id,
};
