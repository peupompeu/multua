import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'absorber.dart';
import 'api.dart';
import 'aura.dart';
import 'local_llm.dart';
import 'models.dart';
import 'screens/approvals_screen.dart';
import 'screens/aura_menu.dart';
import 'screens/channels_screen.dart';
import 'screens/chat_screen.dart';
import 'screens/privacy_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/studio_screen.dart';
import 'screens/today_screen.dart';
import 'screens/train_screen.dart';
import 'widgets/ink_blot.dart';
import 'widgets/presence.dart';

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

/// Depois da apresentação, o app é a conversa com a Aura. Todo o resto
/// (voz, canais, estúdio, privacidade, ajustes) fica no menu da Aura e abre
/// por cima do chat, com voltar.
///
/// As telas abrem num Navigator próprio: ao sair da conta ou excluir a Aura,
/// o Shell some inteiro e leva junto o que estava aberto.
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
  final _nav = GlobalKey<NavigatorState>();
  final _pending = ValueNotifier<int>(0);
  Timer? _poll;
  late final Absorber _absorber = Absorber(widget.api)..start();

  @override
  void initState() {
    super.initState();
    // Cada pessoa tem a sua mancha, estável entre aparelhos.
    ClonePresence.personalSeed = blotSeed(widget.clone.id);
    Aura.load(widget.clone.id, ClonePresence.personalSeed);
    // O chat é a tela principal e tem voz: acorda a GPU já.
    widget.api.warm();
    _refreshBadge();
    _poll = Timer.periodic(const Duration(seconds: 30), (_) => _refreshBadge());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _absorber.dispose();
    _pending.dispose();
    super.dispose();
  }

  Future<void> _refreshBadge() async {
    try {
      final d = await widget.api.drafts();
      _pending.value = d.length;
    } catch (_) {}
  }

  NavigatorState get _navigator => _nav.currentState!;

  /// Abre uma seção por cima do chat. "Conversar" volta para o chat.
  void go(Section s) {
    if (s == Section.chat) {
      _navigator.popUntil((r) => r.isFirst);
      return;
    }
    if (const {Section.train, Section.studio}.contains(s)) widget.api.warm();
    _navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => _SectionPage(section: s, child: _page(s)),
      ),
    );
  }

  void _openMenu() {
    _navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => AuraMenu(
          api: widget.api,
          clone: widget.clone,
          pending: _pending,
          go: go,
          onDeleted: widget.onChanged,
        ),
      ),
    );
  }

  Widget _page(Section s) {
    final api = widget.api;
    return switch (s) {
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
        onBusy: (_) {},
      ),
      Section.chat => const SizedBox.shrink(),
      Section.approvals => ApprovalsScreen(
        api: api,
        onCount: (n) => _pending.value = n,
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
    return NavigatorPopHandler(
      onPopWithResult: (_) => _navigator.maybePop(),
      child: Navigator(
        key: _nav,
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (_) => ChatScreen(
            api: widget.api,
            local: widget.local,
            clone: widget.clone,
            pending: _pending,
            onMenu: _openMenu,
            onBusy: (_) {},
          ),
        ),
      ),
    );
  }
}

/// Uma seção aberta por cima do chat: barra com voltar e o conteúdo.
class _SectionPage extends StatelessWidget {
  const _SectionPage({required this.section, required this.child});
  final Section section;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        // No Mac, deixa espaço para os botões da janela.
        toolbarHeight: 52,
        title: Text(section.label),
      ),
      body: SafeArea(top: false, child: child),
    );
  }
}
