import 'dart:math';

import 'package:flutter/foundation.dart' show ValueListenable;

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../local_llm.dart';
import '../native/native.dart';
import 'live_call_screen.dart';
import 'voices_panel.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/presence.dart';
import '../widgets/ui.dart';

/// A tela principal do app: a conversa com a Aura. À esquerda (ou na gaveta,
/// no iPhone) ficam as conversas e o botão do menu da Aura. Na nuvem as
/// conversas ficam salvas; no modo local rodam no modelo do Mac e somem ao fechar.
class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.api,
    required this.local,
    required this.clone,
    required this.onBusy,
    required this.onMenu,
    required this.pending,
  });
  final Api api;
  final LocalLlm local;
  final CloneProfile clone;
  final ValueChanged<bool> onBusy;

  /// Abre o menu da Aura (voz, canais, estúdio, privacidade, ajustes).
  final VoidCallback onMenu;

  /// Rascunhos esperando aprovação, mostrados no botão do menu.
  final ValueListenable<int> pending;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
  final _scaffold = GlobalKey<ScaffoldState>();
  List<Conversation> _conversations = [];
  Conversation? _conversation;
  final List<ChatMessage> _messages = [];
  bool _sending = false;
  String? _error;
  String? _systemPrompt;

  bool get _local => widget.local.enabled;

  @override
  void initState() {
    super.initState();
    if (widget.clone.isReady && !_local) _open();
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _open([Conversation? pick]) async {
    final list = await widget.api.conversations();
    final conv =
        pick ??
        (list.isNotEmpty ? list.first : await widget.api.newConversation());
    final msgs = await widget.api.messages(conv.id);
    if (!mounted) return;
    setState(() {
      _conversations = list.isEmpty ? [conv] : list;
      _conversation = conv;
      _messages
        ..clear()
        ..addAll(msgs);
    });
    _toBottom();
  }

  Future<void> _newConversation() async {
    if (_local) {
      setState(_messages.clear);
      return;
    }
    final conv = await widget.api.newConversation();
    setState(() {
      _conversations = [conv, ..._conversations];
      _conversation = conv;
      _messages.clear();
    });
    _focus.requestFocus();
  }

  void _toBottom() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_scroll.hasClients) {
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: Motion.quick,
        curve: Motion.enter,
      );
    }
  });

  Stream<ChatStreamEvent> _stream(String text) async* {
    if (_local) {
      _systemPrompt ??= await widget.api.systemPrompt();
      yield* widget.local.chat(_systemPrompt!, [
        for (final m in _messages)
          if (m.content.isNotEmpty) (role: m.role, content: m.content),
      ]);
    } else {
      yield* widget.api.sendMessage(_conversation!.id, text);
    }
  }

  /// Conversa por voz, em tempo real, com o clone falando na sua voz.
  /// Com vozes de amigos ou família prontas, pergunta antes com qual ligar.
  Future<void> _call() async {
    final choice = await pickVoice(
      context,
      widget.api,
      ownName: widget.clone.displayName,
    );
    if (choice == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => LiveCallScreen(
          api: widget.api,
          local: widget.local,
          clone: widget.clone,
          voice: choice.profile,
        ),
      ),
    );
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending || (!_local && _conversation == null)) return;
    _input.clear();
    final reply = ChatMessage(role: 'clone', content: '');
    setState(() {
      _sending = true;
      _error = null;
      _messages.add(ChatMessage(role: 'user', content: text));
    });
    widget.onBusy(true);
    _toBottom();
    var added = false;
    try {
      await for (final ev in _stream(text)) {
        switch (ev) {
          case ChatDelta(:final text):
            setState(() {
              if (!added) {
                _messages.add(reply);
                added = true;
              }
              reply.content += text;
            });
            _toBottom();
          case ChatError(:final message):
            setState(() => _error = message);
          case ChatDone():
            break;
        }
      }
    } catch (e) {
      setState(
        () => _error = e is ApiException ? e.message : 'Conexão interrompida.',
      );
    } finally {
      widget.onBusy(false);
      if (mounted) setState(() => _sending = false);
      _focus.requestFocus();
    }
  }

  /// Fecha a gaveta do iPhone, se estiver aberta.
  void _closeDrawer() {
    if (_scaffold.currentState?.isDrawerOpen ?? false) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 760;
    final body = widget.clone.isReady
        ? _thread(wide)
        : PageBody(
            children: [
              const PageHeader(
                eyebrow: 'Conversar',
                title: 'Ainda não dá para conversar',
                lead: 'Sua Aura ainda está aprendendo com você.',
              ),
              const SizedBox(height: 40),
              const Center(
                child: ClonePresence(size: 160, state: PresenceState.empty),
              ),
            ],
          );
    return Scaffold(
      key: _scaffold,
      drawer: wide
          ? null
          : Drawer(
              backgroundColor: MultuaColors.black,
              shape: const RoundedRectangleBorder(),
              child: SafeArea(child: _history()),
            ),
      body: SafeArea(
        child: Row(
          children: [
            if (wide) ...[
              SizedBox(width: 272, child: _history()),
              const VerticalDivider(width: 1),
            ],
            Expanded(child: body),
          ],
        ),
      ),
    );
  }

  /// Coluna das conversas: a Aura no topo, nova conversa, a lista e, embaixo,
  /// o menu da Aura com tudo o que não é conversa.
  Widget _history() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 24, 18, 0),
          child: Row(
            children: [
              ClonePresence(
                size: 40,
                state: _sending ? PresenceState.thinking : PresenceState.idle,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  widget.clone.displayName,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 16,
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 20, 12, 8),
          child: OutlinedButton.icon(
            onPressed: widget.clone.isReady
                ? () {
                    _closeDrawer();
                    _newConversation();
                  }
                : null,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Nova conversa'),
            style: OutlinedButton.styleFrom(
              alignment: Alignment.centerLeft,
              minimumSize: const Size.fromHeight(44),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
          child: const Eyebrow('Conversas'),
        ),
        Expanded(
          child: _local
              ? const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20),
                  child: Text(
                    'Rodando neste Mac: as conversas não ficam salvas.',
                    style: TextStyle(color: MultuaColors.dim, fontSize: 13),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  children: [
                    for (final c in _conversations)
                      Tap(
                        onTap: () {
                          _closeDrawer();
                          _open(c);
                        },
                        child: AnimatedContainer(
                          duration: Motion.quick,
                          margin: const EdgeInsets.only(bottom: 2),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: c.id == _conversation?.id
                                ? MultuaColors.faint
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            c.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: c.id == _conversation?.id
                                  ? MultuaColors.white
                                  : MultuaColors.muted,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
        ),
        const Divider(height: 1, color: MultuaColors.hairline),
        Padding(
          padding: const EdgeInsets.all(10),
          child: Tap(
            onTap: () {
              _closeDrawer();
              widget.onMenu();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.tune, size: 18, color: MultuaColors.muted),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      'Aura e ajustes',
                      style: TextStyle(color: MultuaColors.muted),
                    ),
                  ),
                  ValueListenableBuilder<int>(
                    valueListenable: widget.pending,
                    builder: (_, n, _) => n == 0
                        ? const SizedBox.shrink()
                        : Badge(label: Text('$n')),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _thread(bool wide) {
    final waiting =
        _sending && (_messages.isEmpty || _messages.last.role == 'user');
    return Column(
      children: [
        Container(
          padding: EdgeInsets.fromLTRB(wide ? 28 : 8, 12, 12, 12),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: MultuaColors.hairline)),
          ),
          child: Row(
            children: [
              if (!wide)
                ValueListenableBuilder<int>(
                  valueListenable: widget.pending,
                  builder: (_, n, _) => IconButton(
                    tooltip: 'Conversas e menu',
                    onPressed: () => _scaffold.currentState?.openDrawer(),
                    icon: Badge(
                      isLabelVisible: n > 0,
                      smallSize: 8,
                      child: const Icon(Icons.menu),
                    ),
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.clone.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                      ),
                    ),
                    AnimatedSwitcher(
                      duration: Motion.quick,
                      child: Text(
                        _sending
                            ? 'pensando como você…'
                            : _local
                            ? 'rodando neste Mac, nada é salvo'
                            : 'sua Aura',
                        key: ValueKey('$_sending$_local'),
                        style: const TextStyle(
                          color: MultuaColors.dim,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (LiveAudio.available)
                IconButton.filled(
                  tooltip: 'Ligar',
                  onPressed: _sending ? null : _call,
                  icon: const Icon(Icons.call, size: 20),
                ),
              if (!wide)
                IconButton(
                  tooltip: 'Nova conversa',
                  onPressed: _newConversation,
                  icon: const Icon(Icons.edit_square, size: 20),
                ),
            ],
          ),
        ),
        Expanded(
          child: _messages.isEmpty && !_sending
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const ClonePresence(size: 120),
                      const SizedBox(height: 20),
                      Text(
                        'Pergunte algo que só você responderia.',
                        style: MultuaType.sectionTitle,
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        alignment: WrapAlignment.center,
                        children: [
                          for (final s in const [
                            'Topa um café amanhã?',
                            'O que você acha do projeto novo?',
                            'Me conta do seu fim de semana',
                          ])
                            ActionChip(
                              label: Text(s),
                              onPressed: () {
                                _input.text = s;
                                _send();
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                )
              : ListView.builder(
                  controller: _scroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.fromLTRB(
                    wide ? 32 : 16,
                    24,
                    wide ? 32 : 16,
                    24,
                  ),
                  itemCount: _messages.length + (waiting ? 1 : 0),
                  itemBuilder: (context, i) {
                    return Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 820),
                        child: i == _messages.length
                            ? const _Typing()
                            : _Bubble(message: _messages[i]),
                      ),
                    );
                  },
                ),
        ),
        AnimatedSize(
          duration: Motion.quick,
          child: _error == null
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: MultuaColors.error),
                  ),
                ),
        ),
        Container(
          constraints: const BoxConstraints(maxWidth: 884),
          padding: EdgeInsets.fromLTRB(
            wide ? 32 : 12,
            12,
            wide ? 32 : 12,
            wide ? 24 : 12,
          ),
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: MultuaColors.hairline),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    focusNode: _focus,
                    // No iPhone o teclado não tem botão de fechar: fecha ao tocar fora.
                    onTapOutside: (_) => _focus.unfocus(),
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(),
                    decoration: InputDecoration(
                      hintText: 'Fale com ${widget.clone.displayName}',
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                    ),
                  ),
                ),
                AnimatedScale(
                  scale: _sending ? 0.85 : 1,
                  duration: Motion.quick,
                  child: IconButton.filled(
                    onPressed: _sending ? null : _send,
                    icon: const Icon(Icons.arrow_upward),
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

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message});
  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final mine = message.role == 'user';
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Motion.base,
      curve: Motion.enter,
      builder: (_, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(
          offset: Offset(mine ? (1 - v) * 16 : -(1 - v) * 16, 0),
          child: child,
        ),
      ),
      child: Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 5),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          constraints: const BoxConstraints(maxWidth: 560),
          decoration: BoxDecoration(
            color: mine ? MultuaColors.white : Colors.transparent,
            border: mine ? null : Border.all(color: MultuaColors.hairline),
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(20),
              topRight: const Radius.circular(20),
              bottomLeft: Radius.circular(mine ? 20 : 6),
              bottomRight: Radius.circular(mine ? 6 : 20),
            ),
          ),
          child: SelectableText(
            message.content,
            style: TextStyle(
              color: mine ? MultuaColors.black : MultuaColors.white,
              height: 1.4,
              fontSize: 15,
            ),
          ),
        ),
      ),
    );
  }
}

/// Três pontos que sobem em onda enquanto o clone prepara a resposta.
class _Typing extends StatefulWidget {
  const _Typing();
  @override
  State<_Typing> createState() => _TypingState();
}

class _TypingState extends State<_Typing> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 5),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        decoration: BoxDecoration(
          border: Border.all(color: MultuaColors.hairline),
          borderRadius: BorderRadius.circular(20),
        ),
        child: AnimatedBuilder(
          animation: _c,
          builder: (_, _) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < 3; i++)
                Transform.translate(
                  offset: Offset(
                    0,
                    -3 * sin((_c.value - i * 0.15) * 2 * pi).clamp(0, 1),
                  ),
                  child: Container(
                    width: 6,
                    height: 6,
                    margin: const EdgeInsets.symmetric(horizontal: 2.5),
                    decoration: const BoxDecoration(
                      color: MultuaColors.white,
                      shape: BoxShape.circle,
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
