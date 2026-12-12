import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';

/// Conversa com o próprio clone, para testar se ele fala como você.
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.api, required this.clone});
  final Api api;
  final CloneProfile clone;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  Conversation? _conversation;
  final List<ChatMessage> _messages = [];
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.clone.isReady) _open();
  }

  Future<void> _open() async {
    final list = await widget.api.conversations();
    final conv = list.isNotEmpty
        ? list.first
        : await widget.api.newConversation();
    final msgs = await widget.api.messages(conv.id);
    if (!mounted) return;
    setState(() {
      _conversation = conv;
      _messages
        ..clear()
        ..addAll(msgs);
    });
    _toBottom();
  }

  Future<void> _newConversation() async {
    final conv = await widget.api.newConversation();
    setState(() {
      _conversation = conv;
      _messages.clear();
    });
  }

  void _toBottom() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
  });

  Future<void> _send() async {
    final text = _input.text.trim();
    final conv = _conversation;
    if (text.isEmpty || conv == null || _sending) return;
    _input.clear();
    final reply = ChatMessage(role: 'clone', content: '');
    setState(() {
      _sending = true;
      _error = null;
      _messages.add(ChatMessage(role: 'user', content: text));
      _messages.add(reply);
    });
    _toBottom();
    try {
      await for (final ev in widget.api.sendMessage(conv.id, text)) {
        switch (ev) {
          case ChatDelta(:final text):
            setState(() => reply.content += text);
            _toBottom();
          case ChatError(:final message):
            setState(() => _error = message);
          case ChatDone():
            break;
        }
      }
    } catch (_) {
      setState(() => _error = 'Conexão interrompida.');
    } finally {
      if (reply.content.isEmpty) _messages.remove(reply);
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!widget.clone.isReady) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Treine o clone primeiro: adicione mensagens suas na aba Treinar.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return Column(
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _newConversation,
            icon: const Icon(Icons.add),
            label: const Text('Nova conversa'),
          ),
        ),
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: _messages.length,
            itemBuilder: (context, i) {
              final m = _messages[i];
              final mine = m.role == 'user';
              return Align(
                alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  constraints: const BoxConstraints(maxWidth: 520),
                  decoration: BoxDecoration(
                    color: mine ? scheme.primary : scheme.surface,
                    border: mine ? null : Border.all(color: scheme.outline),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    m.content.isEmpty ? '…' : m.content,
                    style: TextStyle(
                      color: mine ? scheme.onPrimary : scheme.onSurface,
                      height: 1.35,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(_error!, style: TextStyle(color: scheme.error)),
          ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    minLines: 1,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      hintText: 'Fale com seu clone',
                    ),
                    textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: _sending ? null : _send,
                  icon: const Icon(Icons.send),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
