import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';

class ChannelsScreen extends StatefulWidget {
  const ChannelsScreen({super.key, required this.api});
  final Api api;

  @override
  State<ChannelsScreen> createState() => _ChannelsScreenState();
}

class _ChannelsScreenState extends State<ChannelsScreen> {
  List<Channel> _channels = [];
  Map<String, Integration> _byChannel = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final channels = await widget.api.channels();
    final integ = await widget.api.integrations();
    if (!mounted) return;
    setState(() {
      _channels = channels;
      _byChannel = {for (final i in integ) i.channel: i};
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Conecte os canais onde o clone pode responder por você. Por padrão ele só sugere respostas e você aprova.',
        ),
        const SizedBox(height: 12),
        for (final c in _channels)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          c.name,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      if (!c.implemented) const Chip(label: Text('Em breve')),
                    ],
                  ),
                  Text(c.capabilities.join(' • ')),
                  if (c.notes.isNotEmpty)
                    Text(c.notes, style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 8),
                  _action(c),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _action(Channel c) {
    final integ = _byChannel[c.id];
    if (integ == null) {
      return OutlinedButton(
        onPressed: () async {
          await widget.api.connectChannel(c.id);
          await _load();
        },
        child: Text(c.implemented ? 'Conectar' : 'Quero usar este canal'),
      );
    }
    return Row(
      children: [
        Text(integ.status == 'connected' ? 'Conectado' : 'Aguardando conexão'),
        const Spacer(),
        const Text('Responder sozinho'),
        Switch(
          value: integ.replyMode == 'auto',
          onChanged: (v) async {
            await widget.api.setReplyMode(integ.id, v ? 'auto' : 'draft');
            await _load();
          },
        ),
      ],
    );
  }
}
