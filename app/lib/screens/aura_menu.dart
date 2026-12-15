import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show ValueListenable;

import '../api.dart';
import '../models.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets/presence.dart';
import '../widgets/ui.dart';

/// Tudo o que não é conversa, num lugar só: o que a Aura sabe, onde ela
/// atua e você. No fim, excluir a Aura para criar outra do zero.
class AuraMenu extends StatelessWidget {
  const AuraMenu({
    super.key,
    required this.api,
    required this.clone,
    required this.pending,
    required this.go,
    required this.onDeleted,
  });
  final Api api;
  final CloneProfile clone;
  final ValueListenable<int> pending;
  final ValueChanged<Section> go;
  final Future<void> Function() onDeleted;

  static const groups = [
    ('A Aura', [Section.train, Section.studio]),
    ('No mundo', [Section.approvals, Section.channels]),
    ('Você', [Section.privacy, Section.settings]),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        toolbarHeight: 52,
        shape: const Border(),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Center(child: ClonePresence(size: 96)),
                    const SizedBox(height: 14),
                    Text(
                      clone.displayName,
                      textAlign: TextAlign.center,
                      style: MultuaType.sectionTitle,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      clone.isReady
                          ? 'Sua Aura está pronta'
                          : 'Aura em formação',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: MultuaColors.dim),
                    ),
                    for (final (title, items) in groups) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 28, 4, 10),
                        child: Eyebrow(title),
                      ),
                      _Group(
                        children: [
                          for (final s in items)
                            ValueListenableBuilder<int>(
                              valueListenable: pending,
                              builder: (_, n, _) => _Row(
                                icon: s.icon,
                                label: s.label,
                                badge: s == Section.approvals ? n : 0,
                                onTap: () => go(s),
                              ),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 36),
                    _Group(
                      children: [
                        _Row(
                          icon: Icons.delete_outline,
                          label: 'Excluir Aura',
                          color: MultuaColors.error,
                          chevron: false,
                          onTap: () => _delete(context),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        'Apaga a Aura e tudo o que ela aprendeu. Sua conta continua '
                        'e você cria uma Aura nova do zero.',
                        style: TextStyle(color: MultuaColors.dim, fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _delete(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Excluir ${clone.displayName}?'),
        content: const SizedBox(
          width: 440,
          child: Text(
            'Some tudo o que a Aura aprendeu: conversas, amostras de voz, rosto, '
            'letra, fontes ligadas e consentimentos. Não dá para desfazer. Sua '
            'conta continua, e você cria uma Aura nova pela conversa de apresentação.',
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
            child: const Text('Excluir Aura'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await api.deleteClone();
      await onDeleted(); // sem Aura, o app volta para a apresentação
    } on ApiException catch (e) {
      if (context.mounted) toast(context, e.toString());
    }
  }
}

class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: MultuaColors.hairline),
      ),
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const Divider(height: 1, color: MultuaColors.hairline),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.label,
    required this.onTap,
    this.badge = 0,
    this.color = MultuaColors.white,
    this.chevron = true,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final int badge;
  final Color color;
  final bool chevron;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
        child: Row(
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(width: 14),
            Expanded(
              child: Text(label, style: TextStyle(color: color, fontSize: 15)),
            ),
            if (badge > 0)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                margin: const EdgeInsets.only(right: 8),
                decoration: BoxDecoration(
                  color: MultuaColors.white,
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(
                  '$badge',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: MultuaColors.black,
                  ),
                ),
              ),
            if (chevron)
              const Icon(
                Icons.chevron_right,
                size: 18,
                color: MultuaColors.dim,
              ),
          ],
        ),
      ),
    );
  }
}
