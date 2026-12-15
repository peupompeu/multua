import 'aura.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'absorber.dart';
import 'api.dart';
import 'local_llm.dart';
import 'models.dart';
import 'screens/approvals_screen.dart';
import 'screens/channels_screen.dart';
import 'screens/chat_screen.dart';
import 'screens/privacy_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/studio_screen.dart';
import 'screens/today_screen.dart';
import 'screens/train_screen.dart';
import 'theme.dart';
import 'widgets/ink_blot.dart';
import 'widgets/presence.dart';
import 'widgets/ui.dart';

enum Section {
  today('Hoje', Icons.radio_button_unchecked),
  train('Sua voz', Icons.graphic_eq),
  chat('Conversar', Icons.chat_bubble_outline),
  approvals('Aprovações', Icons.done_all),
  channels('Canais', Icons.hub_outlined),
  studio('Estúdio', Icons.auto_awesome_outlined),
  privacy('Privacidade', Icons.shield_outlined),
  settings('Ajustes', Icons.tune);

  const Section(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// Estrutura do app no Mac: barra lateral fixa com a presença do clone, as seções
/// agrupadas por intenção (o clone, o mundo, você) e o conteúdo à direita.
/// Em telas estreitas vira navegação inferior.
class Shell extends StatefulWidget {
  const Shell({
    super.key,
    required this.api,
    required this.local,
    required this.user,
    required this.clone,
    required this.onLogout,
    required this.onChanged,
    required this.onWhere,
  });
  final Api api;
  final LocalLlm local;
  final User user;
  final CloneProfile clone;
  final VoidCallback onLogout;
  final Future<void> Function() onChanged;
  final ValueChanged<RunWhere> onWhere;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  Section _section = Section.today;
  int _pending = 0;
  bool _busy = false;
  Timer? _poll;
  late final Absorber _absorber = Absorber(widget.api)..start();

  @override
  void initState() {
    super.initState();
    // Cada pessoa tem a sua mancha, estável entre aparelhos.
    ClonePresence.personalSeed = blotSeed(widget.clone.id);
    Aura.load(widget.clone.id, ClonePresence.personalSeed);
    _absorber.addListener(_onAbsorb);
    _refreshBadge();
    _poll = Timer.periodic(const Duration(seconds: 30), (_) => _refreshBadge());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _absorber.removeListener(_onAbsorb);
    _absorber.dispose();
    super.dispose();
  }

  void _onAbsorb() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshBadge() async {
    try {
      final d = await widget.api.drafts();
      if (mounted) setState(() => _pending = d.length);
    } catch (_) {}
  }

  void go(Section s) {
    // Telas com voz: acorda a GPU agora para a ligação não esperar a partida a frio.
    if (const {Section.chat, Section.train, Section.studio}.contains(s)) {
      widget.api.warm();
    }
    setState(() => _section = s);
  }

  PresenceState get _presence {
    if (_busy) return PresenceState.thinking;
    if (_absorber.calling || _absorber.busy.isNotEmpty) {
      return PresenceState.learning;
    }
    if (!widget.clone.isReady) return PresenceState.empty;
    return PresenceState.idle;
  }

  Widget _page() {
    final api = widget.api;
    return switch (_section) {
      Section.today => TodayScreen(
        api: api,
        user: widget.user,
        clone: widget.clone,
        local: widget.local,
        go: go,
      ),
      Section.train => TrainScreen(
        api: api,
        absorber: _absorber,
        clone: widget.clone,
        onTrained: widget.onChanged,
        onBusy: (b) => setState(() => _busy = b),
      ),
      Section.chat => ChatScreen(
        api: api,
        local: widget.local,
        clone: widget.clone,
        onBusy: (b) => setState(() => _busy = b),
      ),
      Section.approvals => ApprovalsScreen(
        api: api,
        onCount: (n) => setState(() => _pending = n),
      ),
      Section.channels => ChannelsScreen(api: api),
      Section.studio => StudioScreen(api: api, user: widget.user, go: go),
      Section.privacy => PrivacyScreen(
        api: api,
        user: widget.user,
        onChanged: widget.onChanged,
      ),
      Section.settings => SettingsScreen(
        api: api,
        local: widget.local,
        user: widget.user,
        onLogout: widget.onLogout,
        onWhere: widget.onWhere,
        cloneId: widget.clone.id,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 760;
    final content = AnimatedSwitcher(
      duration: Motion.base,
      switchInCurve: Motion.enter,
      switchOutCurve: Motion.exit,
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: SlideTransition(
          position: Tween(
            begin: const Offset(0, 0.012),
            end: Offset.zero,
          ).animate(a),
          child: child,
        ),
      ),
      child: KeyedSubtree(key: ValueKey(_section), child: _page()),
    );

    if (!wide) {
      const mobile = [
        Section.today,
        Section.chat,
        Section.approvals,
        Section.channels,
      ];
      // O que não cabe na barra fica em "Mais".
      const more = [
        Section.train,
        Section.studio,
        Section.privacy,
        Section.settings,
      ];
      final idx = more.contains(_section)
          ? mobile.length
          : mobile.indexOf(_section);
      return Scaffold(
        body: SafeArea(child: content),
        bottomNavigationBar: NavigationBar(
          selectedIndex: idx < 0 ? 0 : idx,
          onDestinationSelected: (i) async {
            if (i < mobile.length) return go(mobile[i]);
            final s = await showModalBottomSheet<Section>(
              context: context,
              builder: (ctx) => SafeArea(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final s in more)
                      ListTile(
                        leading: Icon(s.icon),
                        title: Text(s.label),
                        selected: s == _section,
                        onTap: () => Navigator.pop(ctx, s),
                      ),
                  ],
                ),
              ),
            );
            if (s != null) go(s);
          },
          destinations: [
            for (final s in mobile)
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: s == Section.approvals && _pending > 0,
                  label: Text('$_pending'),
                  child: Icon(s.icon),
                ),
                label: s.label,
              ),
            const NavigationDestination(
              icon: Icon(Icons.more_horiz),
              label: 'Mais',
            ),
          ],
        ),
      );
    }

    return Scaffold(
      body: Row(
        children: [
          _Sidebar(
            clone: widget.clone,
            user: widget.user,
            section: _section,
            pending: _pending,
            presence: _presence,
            local: widget.local.enabled,
            onSelect: go,
          ),
          const VerticalDivider(width: 1),
          Expanded(child: content),
        ],
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.clone,
    required this.user,
    required this.section,
    required this.pending,
    required this.presence,
    required this.local,
    required this.onSelect,
  });
  final CloneProfile clone;
  final User user;
  final Section section;
  final int pending;
  final PresenceState presence;
  final bool local;
  final ValueChanged<Section> onSelect;

  static const groups = [
    ('O clone', [Section.today, Section.train, Section.chat]),
    ('No mundo', [Section.approvals, Section.channels, Section.studio]),
    ('Você', [Section.privacy, Section.settings]),
  ];

  @override
  Widget build(BuildContext context) {
    final initials = clone.displayName
        .split(' ')
        .where((p) => p.isNotEmpty)
        .take(2)
        .map((p) => p[0].toUpperCase())
        .join();
    return SizedBox(
      width: 252,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Espaço para os botões de janela do macOS.
          const SizedBox(height: 40),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 22),
            child: Row(
              children: [
                ClonePresence(size: 46, state: presence, initials: initials),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        clone.displayName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          StatusDot(
                            on: clone.isReady,
                            live:
                                presence == PresenceState.thinking ||
                                presence == PresenceState.learning,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            presence == PresenceState.thinking
                                ? 'pensando'
                                : presence == PresenceState.learning
                                ? 'aprendendo'
                                : clone.isReady
                                ? 'pronto'
                                : 'em formação',
                            style: const TextStyle(
                              color: MultuaColors.muted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final (title, items) in groups) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
                    child: Eyebrow(title),
                  ),
                  for (final s in items)
                    _NavItem(
                      section: s,
                      selected: s == section,
                      badge: s == Section.approvals ? pending : 0,
                      onTap: () => onSelect(s),
                    ),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 8, 22, 22),
            child: Tap(
              onTap: () => onSelect(Section.settings),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: MultuaColors.hairline),
                ),
                child: Row(
                  children: [
                    Icon(
                      local ? Icons.laptop_mac : Icons.cloud_outlined,
                      size: 16,
                      color: MultuaColors.muted,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        local ? 'Modelo neste Mac' : 'Modelo na nuvem',
                        style: const TextStyle(
                          fontSize: 12,
                          color: MultuaColors.muted,
                        ),
                      ),
                    ),
                    StatusDot(on: local),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NavItem extends StatefulWidget {
  const _NavItem({
    required this.section,
    required this.selected,
    required this.badge,
    required this.onTap,
  });
  final Section section;
  final bool selected;
  final int badge;
  final VoidCallback onTap;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final sel = widget.selected;
    final fg = sel ? MultuaColors.black : MultuaColors.white;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: Motion.base,
          curve: Motion.emphasized,
          margin: const EdgeInsets.only(bottom: 2),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: sel
                ? MultuaColors.white
                : _hover
                ? MultuaColors.faint
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(widget.section.icon, size: 18, color: fg),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  widget.section.label,
                  style: TextStyle(
                    color: fg,
                    fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              AnimatedScale(
                scale: widget.badge > 0 ? 1 : 0,
                duration: Motion.base,
                curve: Curves.easeOutBack,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: sel ? MultuaColors.black : MultuaColors.white,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    '${widget.badge}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: sel ? MultuaColors.white : MultuaColors.black,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
