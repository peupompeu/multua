import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import 'today_screen.dart' show channelName;

/// Fila de respostas que o clone preparou nos canais. Você lê a mensagem que
/// chegou, ajusta o rascunho se quiser e envia ou descarta.
class ApprovalsScreen extends StatefulWidget {
  const ApprovalsScreen({super.key, required this.api, required this.onCount});
  final Api api;
  final ValueChanged<int> onCount;

  @override
  State<ApprovalsScreen> createState() => _ApprovalsScreenState();
}

class _ApprovalsScreenState extends State<ApprovalsScreen> {
  List<Draft>? _drafts;
  final Map<String, TextEditingController> _edits = {};
  final Set<String> _leaving = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _edits.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final d = await widget.api.drafts();
    if (!mounted) return;
    setState(() => _drafts = d);
    widget.onCount(d.length);
  }

  TextEditingController _ctrl(Draft d) =>
      _edits.putIfAbsent(d.id, () => TextEditingController(text: d.content));

  Future<void> _decide(Draft d, bool send) async {
    setState(() => _leaving.add(d.id));
    try {
      if (send) {
        final text = _ctrl(d).text.trim();
        await widget.api.approveDraft(
          d.id,
          content: text == d.content ? null : text,
        );
        if (mounted) toast(context, 'Enviado em ${channelName(d.channel)}.');
      } else {
        await widget.api.discardDraft(d.id);
      }
      await Future<void>.delayed(Motion.base);
    } on ApiException catch (e) {
      if (mounted) toast(context, e.toString());
    } finally {
      _leaving.remove(d.id);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final drafts = _drafts;
    return PageBody(
      maxWidth: 820,
      children: [
        PageHeader(
          eyebrow: 'Aprovações',
          title: drafts == null || drafts.isEmpty
              ? 'Nada esperando você'
              : '${plural(drafts.length, 'resposta')} para revisar',
          lead: 'O clone responde em rascunho. Nada sai sem você, a menos que um canal esteja no modo automático.',
        ),
        const SizedBox(height: 28),
        if (drafts == null)
          const SizedBox(height: 200)
        else if (drafts.isEmpty)
          const Panel(
            child: EmptyNote(
              title: 'Caixa limpa',
              detail: 'Quando chegar mensagem num canal conectado, o rascunho aparece aqui.',
            ),
          )
        else
          for (var i = 0; i < drafts.length; i++)
            Reveal(
              key: ValueKey(drafts[i].id),
              index: i,
              child: AnimatedSlide(
                duration: Motion.base,
                curve: Motion.exit,
                offset: _leaving.contains(drafts[i].id)
                    ? const Offset(0.08, 0)
                    : Offset.zero,
                child: AnimatedOpacity(
                  duration: Motion.base,
                  opacity: _leaving.contains(drafts[i].id) ? 0 : 1,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: _DraftCard(
                      draft: drafts[i],
                      controller: _ctrl(drafts[i]),
                      onSend: () => _decide(drafts[i], true),
                      onDiscard: () => _decide(drafts[i], false),
                    ),
                  ),
                ),
              ),
            ),
      ],
    );
  }
}

class _DraftCard extends StatelessWidget {
  const _DraftCard({
    required this.draft,
    required this.controller,
    required this.onSend,
    required this.onDiscard,
  });
  final Draft draft;
  final TextEditingController controller;
  final VoidCallback onSend;
  final VoidCallback onDiscard;

  String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'agora';
    if (d.inHours < 1) return 'há ${d.inMinutes} min';
    if (d.inDays < 1) return 'há ${d.inHours} h';
    return 'há ${d.inDays} d';
  }

  @override
  Widget build(BuildContext context) {
    return Panel(
      eyebrow: '${channelName(draft.channel)} · ${_ago(draft.createdAt)}',
      title: draft.contact ?? 'Contato',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (draft.incoming != null) ...[
            const Eyebrow('Chegou'),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                border: Border.all(color: MultuaColors.hairline),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                draft.incoming!,
                style: const TextStyle(color: MultuaColors.muted, height: 1.4),
                maxLines: 8,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(height: 16),
          ],
          const Eyebrow('O clone responderia'),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              color: MultuaColors.white,
              borderRadius: BorderRadius.circular(14),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: TextField(
              controller: controller,
              minLines: 2,
              maxLines: 10,
              style: const TextStyle(color: MultuaColors.black, height: 1.4),
              cursorColor: MultuaColors.black,
              decoration: const InputDecoration(
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
              ),
            ),
          ),
          if (draft.error != null) ...[
            const SizedBox(height: 8),
            Text(
              draft.error!,
              style: const TextStyle(color: MultuaColors.error, fontSize: 12),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              TextButton(onPressed: onDiscard, child: const Text('Descartar')),
              const Spacer(),
              SizedBox(
                width: 160,
                child: FilledButton(
                  onPressed: onSend,
                  child: const Text('Enviar'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
