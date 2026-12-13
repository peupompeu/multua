import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets/line_field.dart';
import '../widgets/where_picker.dart';
import 'forgot_password_screen.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({
    super.key,
    required this.api,
    required this.onLoggedIn,
    this.onWhere,
  });
  final Api api;
  final VoidCallback onLoggedIn;

  /// Trocou entre Mac e nuvem (só no Mac).
  final ValueChanged<RunWhere>? onWhere;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _signup = false;
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_signup) {
        await widget.api.signup(
          _name.text.trim(),
          _email.text.trim(),
          _password.text,
        );
      } else {
        await widget.api.login(_email.text.trim(), _password.text);
      }
      widget.onLoggedIn();
    } on ApiException catch (e) {
      setState(
        () => _error = e.status == 401
            ? 'Email ou senha incorretos.'
            : e.toString(),
      );
    } catch (_) {
      setState(() => _error = 'Não foi possível falar com o servidor.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _forgot() async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ForgotPasswordScreen(
          api: widget.api,
          initialEmail: _email.text.trim(),
        ),
      ),
    );
    if (ok == true) widget.onLoggedIn();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Stack(
        children: [
          const Positioned.fill(child: LineField()),
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  colors: [MultuaColors.black, Color(0x00000000)],
                  radius: 0.7,
                ),
              ),
            ),
          ),
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const _Mark(),
                    const SizedBox(height: 28),
                    Text('Multua', style: theme.textTheme.displaySmall),
                    const SizedBox(height: 8),
                    Text(
                      'Seu clone digital. Do seu jeito.',
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: MultuaColors.muted,
                      ),
                    ),
                    const SizedBox(height: 32),
                    if (Where.canChoose && widget.onWhere != null) ...[
                      WherePicker(
                        value: Where.current,
                        onChanged: (w) {
                          setState(() => _error = null);
                          widget.onWhere!(w);
                        },
                      ),
                      const SizedBox(height: 8),
                      Text(
                        WherePicker.explain(Where.current),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 12,
                          color: MultuaColors.dim,
                        ),
                      ),
                      const SizedBox(height: 20),
                    ],
                    if (_signup) ...[
                      TextField(
                        controller: _name,
                        decoration: const InputDecoration(labelText: 'Nome'),
                      ),
                      const SizedBox(height: 12),
                    ],
                    TextField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(labelText: 'Email'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _password,
                      obscureText: true,
                      decoration: InputDecoration(
                        labelText: 'Senha',
                        helperText: _signup ? 'Mínimo de 8 caracteres' : null,
                      ),
                      onSubmitted: (_) => _submit(),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ],
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: Text(_signup ? 'Criar conta' : 'Entrar'),
                    ),
                    if (!_signup)
                      TextButton(
                        onPressed: _busy ? null : _forgot,
                        child: const Text('Esqueci minha senha'),
                      ),
                    TextButton(
                      onPressed: () => setState(() => _signup = !_signup),
                      child: Text(
                        _signup ? 'Já tenho conta' : 'Criar uma conta',
                      ),
                    ),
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

/// Marca: quadrado branco arredondado com um ponto, no espírito de formas simples.
class _Mark extends StatelessWidget {
  const _Mark();

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(
          color: MultuaColors.white,
          borderRadius: BorderRadius.circular(16),
        ),
        alignment: Alignment.center,
        child: Container(
          width: 10,
          height: 10,
          decoration: const BoxDecoration(
            color: MultuaColors.black,
            shape: BoxShape.circle,
          ),
        ),
      ),
    );
  }
}
