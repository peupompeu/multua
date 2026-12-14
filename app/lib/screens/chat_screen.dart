import 'dart:math';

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

/// Conversa de teste com o próprio clone. Na nuvem as conversas ficam salvas;
/// no modo local rodam no modelo do Mac e somem ao fechar.
class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.api,
    required this.local,
    required this.clone,
    required this.onBusy,
  });
  final Api api;
  final LocalLlm local;
  final CloneProfile clone;
  final ValueChanged<bool> onBusy;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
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

  @override
  Widget build(BuildContext context) {
    if (!widget.clone.isReady) {
      return PageBody(
        children: [
          const PageHeader(
            eyebrow: 'Conversar',
            title: 'Ainda não dá para conversar',
            lead: 'Treine o clone com algumas mensagens suas primeiro.',
          ),
          const SizedBox(height: 40),
          const Center(
            child: ClonePresence(size: 160, state: PresenceState.empty),
          ),
        ],
      );
    }
    final wide = MediaQuery.sizeOf(context).width > 1000;
    return Row(
      children: [
        if (wide && !_local) ...[
          SizedBox(width: 260, child: _history()),
          const VerticalDivider(width: 1),
        ],
        Expanded(child: _thread()),
      ],
    );
  }

  Widget _history() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 44, 12, 12),
          child: Row(
            children: [
              const Expanded(child: Eyebrow('Conversas')),
              IconButton(
                tooltip: 'Nova conversa',
                onPressed: _newConversation,
                icon: const Icon(Icons.add, size: 18),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            children: [
              for (final c in _conversations)
                Tap(
                  onTap: () => _open(c),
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
      ],
    );
  }

  Widget _thread() {
    final waiting =
        _sending && (_messages.isEmpty || _messages.last.role == 'user');
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(32, 32, 24, 18),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: MultuaColors.hairline)),
          ),
          child: Row(
            children: [
              ClonePresence(
                size: 52,
                state: _sending ? PresenceState.thinking : PresenceState.idle,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.clone.displayName,
                      style: MultuaType.sectionTitle.copyWith(fontSize: 20),
                    ),
                    const SizedBox(height: 2),
                    AnimatedSwitcher(
                      duration: Motion.quick,
                      child: Text(
                        _sending
                            ? 'pensando como você…'
                            : _local
                            ? 'rodando neste Mac, nada é salvo'
                            : 'conversa de teste, salva na sua conta',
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
              Pill(
                _local ? 'Local' : 'Nuvem',
                solid: _local,
                icon: _local ? Icons.laptop_mac : Icons.cloud_outlined,
              ),
              const SizedBox(width: 8),
              if (LiveAudio.available)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 40),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                    ),
                    onPressed: _sending ? null : _call,
                    icon: const Icon(Icons.call, size: 18),
                    label: const Text('Ligar'),
                  ),
                ),
              IconButton(
                tooltip: 'Nova conversa',
                onPressed: _newConversation,
                icon: const Icon(Icons.edit_square, size: 18),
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
                  padding: const EdgeInsets.fromLTRB(32, 24, 32, 24),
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
          padding: const EdgeInsets.fromLTRB(32, 12, 32, 24),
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
