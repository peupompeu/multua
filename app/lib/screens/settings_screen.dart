import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../local_llm.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/ui.dart';

/// Onde o clone pensa (Mac ou nuvem), conta e sessão.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.api,
    required this.local,
    required this.user,
    required this.onLogout,
  });
  final Api api;
  final LocalLlm local;
  final User user;
  final VoidCallback onLogout;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final _url = TextEditingController(text: widget.local.baseUrl);
  List<String>? _models;
  bool _checking = false;
  Map<String, dynamic>? _runtime;

  @override
  void initState() {
    super.initState();
    _check();
    widget.api
        .runtime()
        .then((r) {
          if (mounted) setState(() => _runtime = r);
        })
        .catchError((_) {});
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    setState(() => _checking = true);
    widget.local.baseUrl = _url.text;
    final m = await widget.local.models();
    if (!mounted) return;
    setState(() {
      _models = m;
      _checking = false;
      if (m != null && m.isNotEmpty && !m.contains(widget.local.model)) {
        widget.local.model = m.contains(LocalLlm.recommendedModel)
            ? LocalLlm.recommendedModel
            : m.first;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final local = widget.local;
    final found = _models != null;
    final cloudLlm = (_runtime?['llm'] as Map?)?['model'] as String?;
    return PageBody(
      maxWidth: 900,
      children: [
        const PageHeader(
          eyebrow: 'Ajustes',
          title: 'Onde o clone pensa',
          lead: 'Modelos abertos por padrão. No Mac, o modelo de texto pode rodar aqui mesmo: suas conversas de teste não saem do computador.',
        ),
        const SizedBox(height: 28),
        Reveal(
          index: 1,
          child: ResponsiveGrid(
            min: 300,
            gap: 16,
            children: [
              _ModeCard(
                selected: !local.enabled,
                icon: Icons.cloud_outlined,
                title: 'Nuvem do Multua',
                detail: cloudLlm == null
                    ? 'Qwen4 na nossa GPU'
                    : 'Modelo: $cloudLlm',
                onTap: () => setState(() => local.enabled = false),
              ),
              _ModeCard(
                selected: local.enabled,
                icon: Icons.laptop_mac,
                title: 'Neste Mac',
                detail: found
                    ? plural(
                        _models!.length,
                        'modelo encontrado',
                        'modelos encontrados',
                      )
                    : 'O app instala e liga o modelo sozinho',
                onTap: found && _models!.isNotEmpty
                    ? () => setState(() => local.enabled = true)
                    : null,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Reveal(
          index: 2,
          child: Panel(
            eyebrow: 'Modelo local',
            title: found ? 'Servidor encontrado' : 'Nenhum servidor local',
            action: _checking
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 1.5),
                  )
                : StatusDot(on: found, live: found),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _url,
                        decoration: const InputDecoration(
                          labelText: 'Endereço (compatível com OpenAI)',
                        ),
                        onSubmitted: (_) => _check(),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(110, 52),
                      ),
                      onPressed: _check,
                      child: const Text('Procurar'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (found && _models!.isNotEmpty)
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final m in _models!)
                        ChoiceChip(
                          label: Text(m),
                          selected: local.model == m,
                          selectedColor: MultuaColors.white,
                          labelStyle: TextStyle(
                            color: local.model == m
                                ? MultuaColors.black
                                : MultuaColors.muted,
                          ),
                          showCheckmark: false,
                          onSelected: (_) => setState(() => local.model = m),
                        ),
                    ],
                  )
                else
                  _LocalSetup(local: local, onReady: _check),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Reveal(
          index: 3,
          child: Panel(
            eyebrow: 'Conta',
            title: widget.user.name,
            action: TextButton(
              onPressed: widget.onLogout,
              child: const Text('Sair'),
            ),
            child: Text(
              widget.user.email,
              style: const TextStyle(color: MultuaColors.muted),
            ),
          ),
        ),
      ],
    );
  }
}

/// Andamento da instalação automática do modelo local (Ollama + modelo).
class _LocalSetup extends StatefulWidget {
  const _LocalSetup({required this.local, required this.onReady});
  final LocalLlm local;
  final VoidCallback onReady;

  @override
  State<_LocalSetup> createState() => _LocalSetupState();
}

class _LocalSetupState extends State<_LocalSetup> {
  @override
  void initState() {
    super.initState();
    widget.local.setup.addListener(_onStep);
  }

  @override
  void dispose() {
    widget.local.setup.removeListener(_onStep);
    super.dispose();
  }

  void _onStep() {
    if (widget.local.setup.value?.fraction == 1) widget.onReady();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.local.setup,
        widget.local.setupError,
      ]),
      builder: (context, _) {
        final step = widget.local.setup.value;
        final error = widget.local.setupError.value;
        if (error != null) {
          return Row(
            children: [
              Expanded(
                child: Text(
                  'Não deu para preparar o modelo: $error',
                  style: const TextStyle(color: MultuaColors.error),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: widget.local.prepare,
                child: const Text('Tentar de novo'),
              ),
            ],
          );
        }
        if (step == null) {
          return Row(
            children: [
              const Expanded(
                child: Text(
                  'O Multua baixa e liga o modelo aberto neste Mac. Na primeira vez são alguns GB.',
                  style: TextStyle(color: MultuaColors.muted),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: widget.local.prepare,
                child: const Text('Instalar e ligar'),
              ),
            ],
          );
        }
        final pct = step.fraction;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              pct == null
                  ? step.step
                  : '${step.step} · ${(pct * 100).floor()}%',
              style: const TextStyle(color: MultuaColors.muted),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: pct, minHeight: 4),
            ),
          ],
        );
      },
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({
    required this.selected,
    required this.icon,
    required this.title,
    required this.detail,
    required this.onTap,
  });
  final bool selected;
  final IconData icon;
  final String title, detail;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? MultuaColors.black : MultuaColors.white;
    return Tap(
      onTap: onTap,
      child: AnimatedContainer(
        duration: Motion.base,
        curve: Motion.emphasized,
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          color: selected ? MultuaColors.white : MultuaColors.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: selected ? MultuaColors.white : MultuaColors.hairline,
          ),
        ),
        child: Opacity(
          opacity: onTap == null && !selected ? 0.5 : 1,
          child: Row(
            children: [
              Icon(icon, color: fg),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: MultuaType.sectionTitle.copyWith(color: fg),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      detail,
                      style: TextStyle(
                        fontSize: 13,
                        color: fg.withValues(alpha: 0.6),
                      ),
                    ),
                  ],
                ),
              ),
              AnimatedOpacity(
                opacity: selected ? 1 : 0,
                duration: Motion.base,
                child: Icon(Icons.check_circle, color: fg, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
