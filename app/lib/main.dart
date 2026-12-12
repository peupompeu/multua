import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'models.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'screens/onboarding_screen.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final api = await Api.create();
  runApp(MultuaApp(api: api));
}

class MultuaApp extends StatelessWidget {
  const MultuaApp({super.key, required this.api});
  final Api api;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Multua',
      debugShowCheckedModeBanner: false,
      theme: buildMultuaTheme(),
      home: Root(api: api),
    );
  }
}

/// Decide a tela inicial: login, criação do clone ou home.
class Root extends StatefulWidget {
  const Root({super.key, required this.api});
  final Api api;

  @override
  State<Root> createState() => _RootState();
}

class _RootState extends State<Root> {
  User? _user;
  CloneProfile? _clone;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    try {
      if (widget.api.isLoggedIn) {
        _user = await widget.api.me();
        _clone = await widget.api.myClone();
      }
    } on ApiException catch (e) {
      if (e.status == 401) await widget.api.logout();
      _user = null;
    } catch (_) {
      // Sem conexão: mantém a tela de login.
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _logout() async {
    await widget.api.logout();
    setState(() {
      _user = null;
      _clone = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final user = _user;
    if (user == null) return LoginScreen(api: widget.api, onLoggedIn: _refresh);
    final clone = _clone;
    if (clone == null) {
      return OnboardingScreen(api: widget.api, user: user, onCreated: _refresh);
    }
    return HomeScreen(
      api: widget.api,
      user: user,
      clone: clone,
      onLogout: _logout,
      onChanged: _refresh,
    );
  }
}
