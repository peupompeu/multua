import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';
import 'channels_screen.dart';
import 'chat_screen.dart';
import 'privacy_screen.dart';
import 'train_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.api,
    required this.user,
    required this.clone,
    required this.onLogout,
    required this.onChanged,
  });
  final Api api;
  final User user;
  final CloneProfile clone;
  final VoidCallback onLogout;
  final VoidCallback onChanged;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final pages = [
      TrainScreen(
        api: widget.api,
        clone: widget.clone,
        onTrained: widget.onChanged,
      ),
      ChatScreen(api: widget.api, clone: widget.clone),
      ChannelsScreen(api: widget.api),
      PrivacyScreen(
        api: widget.api,
        user: widget.user,
        onChanged: widget.onChanged,
      ),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.clone.displayName),
        actions: [
          IconButton(
            onPressed: widget.onLogout,
            icon: const Icon(Icons.logout),
            tooltip: 'Sair',
          ),
        ],
      ),
      body: pages[_tab],
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.psychology_outlined),
            label: 'Treinar',
          ),
          NavigationDestination(
            icon: Icon(Icons.chat_bubble_outline),
            label: 'Conversar',
          ),
          NavigationDestination(
            icon: Icon(Icons.hub_outlined),
            label: 'Canais',
          ),
          NavigationDestination(
            icon: Icon(Icons.verified_user_outlined),
            label: 'Privacidade',
          ),
        ],
      ),
    );
  }
}
