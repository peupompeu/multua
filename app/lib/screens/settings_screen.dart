import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../widgets/aura_panel.dart';
import '../widgets/where_picker.dart';
import '../local_llm.dart';
import '../local_runtime.dart';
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
    required this.onWhere,
    required this.cloneId,
  });
  final Api api;
  final LocalLlm local;
  final ValueChanged<RunWhere> onWhere;
  final User user;
  final VoidCallback onLogout;

  /// Conta dona da aura personalizada nesta tela.
  final String cloneId;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final _url = TextEditingController(text: widget.local.serverUrl);
  List<String>? _models;
  bool _checking = false;
  Map<String, dynamic>? _runtime;

  @override
  void initState() {
    super.initState();
    widget.local.runtime.addListener(_onRuntime);
    if (!widget.local.embedded) _check();
    widget.api
        .runtime()
        .then((r) {
          if (mounted) setState(() => _runtime = r);
        })
        .catchError((_) {});
  }

  @override
  void dispose() {
    widget.local.runtime.removeListener(_onRuntime);
    _url.dispose();
    super.dispose();
  }

  void _onRuntime() {
    if (mounted) setState(() {});
  }

  Future<void> _check() async {
    setState(() => _checking = true);
    widget.local.serverUrl = _url.text;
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

  Widget _serverPanel(LocalLlm local, bool found) {
    return Panel(
      eyebrow: 'Servidor próprio',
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
          else ...[
            const Text(
              'Com Ollama, por exemplo:',
              style: TextStyle(color: MultuaColors.muted),
            ),
            const SizedBox(height: 10),
            const _Command('ollama pull ${LocalLlm.recommendedModel}'),
          ],
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => local.embedded = true),
              child: const Text('Voltar ao modelo embutido'),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmWhere(RunWhere w) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(w == RunWhere.mac ? 'Rodar neste Mac?' : 'Rodar na nuvem?'),
        content: Text(
          '${WherePicker.explain(w)}\n\nA conta e os dados de cada lado são separados: '
          'se ainda não entrou do outro lado, vai pedir login.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Trocar'),
          ),
        ],
      ),
    );
    if (ok == true) widget.onWhere(w);
  }

  @override
  Widget build(BuildContext context) {
    final local = widget.local;
    final found = _models != null;
    final cloudLlm = (_runtime?['llm'] as Map?)?['model'] as String?;
    return PageBody(
      maxWidth: 900,
      children: [
        PageHeader(
          eyebrow: 'Ajustes',
          title: 'Onde o Multua roda',
          lead: Where.canChoose
              ? 'Você escolhe: tudo neste Mac, sem nada sair do computador, ou tudo na nuvem do Multua, igual no iPhone.'
              : 'Modelos abertos por padrão, na nuvem do Multua.',
        ),
        const SizedBox(height: 28),
        Reveal(index: 0, child: AuraPanel(cloneId: widget.cloneId)),
        if (Where.canChoose) ...[
          const SizedBox(height: 28),
          Reveal(
            index: 0,
            child: Panel(
              eyebrow: 'Onde roda',
              title: Where.current == RunWhere.mac ? 'Neste Mac' : 'Na nuvem',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  WherePicker(value: Where.current, onChanged: _confirmWhere),
                  const SizedBox(height: 12),
                  Text(
                    '${WherePicker.explain(Where.current)} Cada lado tem a sua conta e os seus dados.',
                    style: const TextStyle(color: MultuaColors.muted),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (Where.current == RunWhere.mac) ...[
          // Com o seletor "Onde roda", rodar neste Mac já é tudo local: os
          // cartões de modelo de texto (nuvem × Mac) só confundiriam.
          if (!Where.canChoose) ...[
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
                    detail: local.embedded
                        ? runtimeSummary(local.runtime)
                        : found
                        ? plural(
                            _models!.length,
                            'modelo encontrado',
                            'modelos encontrados',
                          )
                        : 'Servidor próprio não encontrado',
                    onTap: local.embedded
                        ? (local.runtime.phase == RuntimePhase.unsupported
                              ? null
                              : () => setState(() => local.enabled = true))
                        : found && _models!.isNotEmpty
                        ? () => setState(() => local.enabled = true)
                        : null,
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          Reveal(
            index: 2,
            child: local.embedded
                ? _EmbeddedPanel(
                    runtime: local.runtime,
                    onOwnServer: () => setState(() {
                      local.embedded = false;
                      _check();
                    }),
                  )
                : _serverPanel(local, found),
          ),
        ],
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

class _Command extends StatelessWidget {
  const _Command(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: MultuaColors.hairline),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: const TextStyle(fontFamily: 'Menlo', fontSize: 13),
            ),
          ),
          IconButton(
            tooltip: 'Copiar',
            icon: const Icon(Icons.copy, size: 15),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              toast(context, 'Copiado.');
            },
          ),
        ],
      ),
    );
  }
}

/// Uma linha sobre o modelo embutido, para o cartão "Neste Mac" e a tela Hoje.
String runtimeSummary(LocalRuntimeBase rt) {
  final name = rt.model?.label ?? 'Qwen 3.5';
  return switch (rt.phase) {
    RuntimePhase.ready => '$name rodando aqui',
    RuntimePhase.downloadingModel || RuntimePhase.downloadingServer =>
      'Instalando ${((rt.progress ?? 0) * 100).round()}%',
    RuntimePhase.preparing || RuntimePhase.starting => 'Ligando $name',
    RuntimePhase.paused => 'Instalação pausada',
    RuntimePhase.failed => 'Não ligou; veja abaixo',
    RuntimePhase.unsupported => rt.error ?? 'Indisponível',
    RuntimePhase.idle => 'O app instala sozinho',
  };
}

String _gb(int bytes) =>
    '${(bytes / 1e9).toStringAsFixed(1).replaceAll('.', ',')} GB';

/// Modelo que o app instala e roda sozinho: estado, progresso e controles.
class _EmbeddedPanel extends StatelessWidget {
  const _EmbeddedPanel({required this.runtime, required this.onOwnServer});
  final LocalRuntimeBase runtime;
  final VoidCallback onOwnServer;

  @override
  Widget build(BuildContext context) {
    final rt = runtime;
    final name = rt.model?.label ?? 'Qwen 3.5';
    final downloading =
        rt.phase == RuntimePhase.downloadingModel ||
        rt.phase == RuntimePhase.downloadingServer;
    final title = switch (rt.phase) {
      RuntimePhase.ready => '$name pronto',
      RuntimePhase.downloadingServer => 'Baixando o servidor do modelo',
      RuntimePhase.downloadingModel => 'Baixando o $name',
      RuntimePhase.preparing => 'Conferindo este Mac',
      RuntimePhase.starting => 'Carregando o modelo na memória',
      RuntimePhase.paused => 'Instalação pausada',
      RuntimePhase.failed => 'O modelo não ligou',
      RuntimePhase.unsupported => 'Indisponível neste computador',
      RuntimePhase.idle => 'Modelo embutido',
    };
    final detail = switch (rt.phase) {
      RuntimePhase.ready =>
        'Rodando em ${LocalRuntimeBase.url}, só neste Mac. Ele desliga quando você fecha o Multua.',
      RuntimePhase.unsupported || RuntimePhase.failed => rt.error ?? '',
      RuntimePhase.paused =>
        'O que já baixou fica guardado; continua de onde parou.',
      _ when rt.busy && rt.error != null => rt.error!,
      _ when downloading && rt.progress == null =>
        'Conferindo a assinatura (SHA-256) do arquivo.',
      _ when downloading =>
        '${_gb(rt.doneBytes)} de ${_gb(rt.totalBytes)}. Pode continuar usando o app.',
      _ =>
        'O Multua baixa uma vez o llama.cpp e o $name (cerca de 6 GB), confere o hash e liga sozinho.',
    };
    return Panel(
      eyebrow: 'Modelo do Mac',
      title: title,
      action: rt.busy
          ? const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 1.5),
            )
          : StatusDot(on: rt.ready, live: rt.ready),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            detail,
            style: TextStyle(
              color: rt.phase == RuntimePhase.failed
                  ? MultuaColors.error
                  : MultuaColors.muted,
            ),
          ),
          if (downloading || rt.phase == RuntimePhase.paused) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: rt.progress,
                minHeight: 4,
                backgroundColor: MultuaColors.faint,
                color: MultuaColors.white,
              ),
            ),
          ],
          if (rt.memoryGb != null && rt.model != null) ...[
            const SizedBox(height: 10),
            Text(
              '${rt.memoryGb} GB de memória: ${rt.model!.label} em 4 bits.',
              style: const TextStyle(color: MultuaColors.dim, fontSize: 13),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (rt.busy && downloading)
                OutlinedButton(
                  onPressed: rt.pause,
                  child: const Text('Pausar'),
                ),
              if (rt.phase == RuntimePhase.paused ||
                  rt.phase == RuntimePhase.idle)
                FilledButton(
                  onPressed: rt.ensure,
                  child: Text(
                    rt.phase == RuntimePhase.paused
                        ? 'Continuar'
                        : 'Instalar e ligar',
                  ),
                ),
              if (rt.phase == RuntimePhase.failed)
                FilledButton(
                  onPressed: rt.ensure,
                  child: const Text('Tentar de novo'),
                ),
              TextButton(
                onPressed: onOwnServer,
                child: const Text('Usar meu próprio servidor'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
