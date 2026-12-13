import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import 'today_screen.dart' show channelName;

/// Canais onde o clone atua. Cada cartão mostra o estado e as ações daquele canal.
class ChannelsScreen extends StatefulWidget {
  const ChannelsScreen({super.key, required this.api});
  final Api api;

  @override
  State<ChannelsScreen> createState() => _ChannelsScreenState();
}

class _ChannelsScreenState extends State<ChannelsScreen> {
  List<Channel> _catalog = [];
  Map<String, Integration> _byChannel = {};
  final Set<String> _busy = {};
  Timer? _watch;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _watch?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final r = await Future.wait([
      widget.api.channels(),
      widget.api.integrations(),
    ]);
    if (!mounted) return;
    setState(() {
      _catalog = r[0] as List<Channel>;
      _byChannel = {for (final i in r[1] as List<Integration>) i.channel: i};
    });
  }

  Future<void> _act(String channel, Future<void> Function() f) async {
    setState(() => _busy.add(channel));
    try {
      await f();
      await _load();
    } on ApiException catch (e) {
      if (mounted) toast(context, e.toString());
    } finally {
      if (mounted) setState(() => _busy.remove(channel));
    }
  }

  Future<void> _connect(Channel c) async {
    if (c.id == 'whatsapp') return _whatsApp();
    await _act(c.id, () async {
      final url = await widget.api.authorizeUrl(c.id);
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      if (mounted) {
        toast(context, 'Autorize no navegador. Esta tela atualiza sozinha.');
      }
      // Acompanha a volta do OAuth por até 3 minutos.
      _watch?.cancel();
      var ticks = 0;
      _watch = Timer.periodic(const Duration(seconds: 3), (t) async {
        ticks++;
        await _load();
        if ((_byChannel[c.id]?.connected ?? false) || ticks > 60) t.cancel();
      });
    });
  }

  Future<void> _whatsApp() async {
    final phone = TextEditingController();
    final token = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Conectar WhatsApp Business'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Use um número da WhatsApp Cloud API (Meta). O token fica cifrado no cofre do Multua.',
                style: TextStyle(color: MultuaColors.muted),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: phone,
                decoration: const InputDecoration(labelText: 'Phone number ID'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: token,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Access token'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          SizedBox(
            width: 140,
            child: FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Conectar'),
            ),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _act('whatsapp', () async {
      final n = await widget.api.connectWhatsApp(phone.text, token.text);
      if (mounted) toast(context, 'WhatsApp conectado: $n');
    });
  }

  @override
  Widget build(BuildContext context) {
    final connected = _byChannel.values.where((i) => i.connected).length;
    return PageBody(
      children: [
        PageHeader(
          eyebrow: 'Canais',
          title: 'Onde o clone atua',
          lead: 'Conecte suas contas. Por padrão o clone só prepara rascunhos e você aprova antes de sair qualquer coisa.',
          trailing: Pill('$connected de ${_catalog.length} conectados'),
        ),
        const SizedBox(height: 28),
        ResponsiveGrid(
          min: 300,
          gap: 16,
          children: [
            for (var i = 0; i < _catalog.length; i++)
              Reveal(
                index: i,
                child: _ChannelCard(
                  channel: _catalog[i],
                  integration: _byChannel[_catalog[i].id],
                  busy: _busy.contains(_catalog[i].id),
                  onConnect: () => _connect(_catalog[i]),
                  onMode: (m) => _act(
                    _catalog[i].id,
                    () => widget.api.setReplyMode(
                      _byChannel[_catalog[i].id]!.id,
                      m,
                    ),
                  ),
                  onSync: () => _act(_catalog[i].id, () async {
                    final n = await widget.api.syncNow(
                      _byChannel[_catalog[i].id]!.id,
                    );
                    if (!mounted) return;
                    {
                      toast(
                        this.context,
                        n == null
                            ? 'Este canal recebe por webhook.'
                            : plural(n, 'mensagem nova', 'mensagens novas'),
                      );
                    }
                  }),
                  onDisconnect: () => _act(
                    _catalog[i].id,
                    () => widget.api.disconnect(_byChannel[_catalog[i].id]!.id),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _ChannelCard extends StatelessWidget {
  const _ChannelCard({
    required this.channel,
    required this.integration,
    required this.busy,
    required this.onConnect,
    required this.onMode,
    required this.onSync,
    required this.onDisconnect,
  });
  final Channel channel;
  final Integration? integration;
  final bool busy;
  final VoidCallback onConnect;
  final ValueChanged<String> onMode;
  final VoidCallback onSync;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    final i = integration;
    final on = i?.connected ?? false;
    final initials = channelName(channel.id)
        .split(' ')
        .map((p) => p[0])
        .take(2)
        .join();
    return AnimatedContainer(
      duration: Motion.base,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: MultuaColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: on ? MultuaColors.muted : MultuaColors.hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AnimatedContainer(
                duration: Motion.base,
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: on ? MultuaColors.white : Colors.transparent,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: MultuaColors.white),
                ),
                child: Text(
                  initials,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: on ? MultuaColors.black : MultuaColors.white,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      channelName(channel.id),
                      style: MultuaType.sectionTitle,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      on
                          ? (i!.account ?? 'conectado')
                          : channel.id == 'whatsapp'
                          ? 'API oficial da Meta'
                          : 'entra com a sua conta',
                      style: const TextStyle(
                        color: MultuaColors.dim,
                        fontSize: 12,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (on) StatusDot(live: i!.lastError == null),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [for (final c in channel.capabilities) Pill(c)],
          ),
          if (i?.lastError != null) ...[
            const SizedBox(height: 12),
            Text(
              i!.lastError!,
              style: const TextStyle(color: MultuaColors.error, fontSize: 12),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          const SizedBox(height: 18),
          const Divider(height: 1),
          const SizedBox(height: 14),
          if (busy)
            const SizedBox(
              height: 40,
              child: Center(
                child: SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                ),
              ),
            )
          else if (!on)
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(40),
                ),
                onPressed: onConnect,
                child: const Text('Conectar'),
              ),
            )
          else
            Row(
              children: [
                if (channel.id != 'google_meet')
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(
                      selectedBackgroundColor: MultuaColors.white,
                      selectedForegroundColor: MultuaColors.black,
                      side: const BorderSide(color: MultuaColors.hairline),
                      visualDensity: VisualDensity.compact,
                    ),
                    segments: const [
                      ButtonSegment(value: 'draft', label: Text('Rascunho')),
                      ButtonSegment(value: 'auto', label: Text('Automático')),
                    ],
                    selected: {i!.replyMode},
                    onSelectionChanged: (s) => onMode(s.first),
                  )
                else
                  const Text(
                    'aprende com as transcrições',
                    style: TextStyle(color: MultuaColors.dim, fontSize: 12),
                  ),
                const Spacer(),
                IconButton(
                  tooltip: 'Sincronizar agora',
                  onPressed: onSync,
                  icon: const Icon(Icons.sync, size: 18),
                ),
                IconButton(
                  tooltip: 'Desconectar',
                  onPressed: onDisconnect,
                  icon: const Icon(Icons.link_off, size: 18),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
