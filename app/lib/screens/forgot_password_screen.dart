import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets/tinta.dart';

/// Recuperação de senha em dois passos: email, depois o código de 6 dígitos que chega
/// por email junto com a senha nova. Devolve `true` ao terminar, já com a sessão salva.
class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({
    super.key,
    required this.api,
    this.initialEmail = '',
  });
  final Api api;
  final String initialEmail;

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  late final _email = TextEditingController(text: widget.initialEmail);
  final _code = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _codeSent = false;
  bool _busy = false;
  String? _error;
  String? _info;

  @override
  void dispose() {
    for (final c in [_email, _code, _password, _confirm]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on ApiException catch (e) {
      setState(
        () => _error = e.status == 503
            ? 'O envio de email ainda não está configurado neste servidor.'
            : e.toString(),
      );
    } catch (_) {
      setState(() => _error = 'Não foi possível falar com o servidor.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendCode() => _run(() async {
    final email = _email.text.trim();
    if (!email.contains('@')) {
      setState(() => _error = 'Digite o email da sua conta.');
      return;
    }
    await widget.api.forgotPassword(email);
    setState(() {
      _codeSent = true;
      _info =
          'Se existir uma conta com $email, o código chega em instantes. '
          'Confira também o spam.';
    });
  });

  Future<void> _reset() => _run(() async {
    if (_code.text.length != 6) {
      setState(() => _error = 'O código tem 6 números.');
      return;
    }
    if (_password.text.length < 8) {
      setState(
        () => _error = 'A senha nova precisa ter pelo menos 8 caracteres.',
      );
      return;
    }
    if (_password.text != _confirm.text) {
      setState(() => _error = 'As duas senhas não são iguais.');
      return;
    }
    await widget.api.resetPassword(
      _email.text.trim(),
      _code.text,
      _password.text,
    );
    if (mounted) Navigator.of(context).pop(true);
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: MultuaColors.black.withValues(alpha: 0),
        elevation: 0,
      ),
      extendBodyBehindAppBar: true,
      body: Stack(
        children: [
          const Positioned.fill(
            child: Tinta(look: Tinta.backdropLook, pixelRatio: 1, fps: 30),
          ),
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
                child: AnimatedSwitcher(
                  duration: Motion.base,
                  switchInCurve: Motion.enter,
                  switchOutCurve: Motion.exit,
                  child: Column(
                    key: ValueKey(_codeSent),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        _codeSent ? 'Digite o código' : 'Esqueceu a senha?',
                        style: theme.textTheme.headlineMedium,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _codeSent
                            ? _info ?? ''
                            : 'Mandamos um código de 6 números para o seu email. '
                                  'Com ele você escolhe uma senha nova.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: MultuaColors.muted,
                        ),
                      ),
                      const SizedBox(height: 28),
                      if (!_codeSent)
                        TextField(
                          controller: _email,
                          autofocus: _email.text.isEmpty,
                          keyboardType: TextInputType.emailAddress,
                          autofillHints: const [AutofillHints.email],
                          decoration: const InputDecoration(labelText: 'Email'),
                          onSubmitted: (_) => _sendCode(),
                        )
                      else ...[
                        TextField(
                          controller: _code,
                          autofocus: true,
                          keyboardType: TextInputType.number,
                          autofillHints: const [AutofillHints.oneTimeCode],
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(6),
                          ],
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 28,
                            letterSpacing: 10,
                            fontWeight: FontWeight.w600,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Código',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _password,
                          obscureText: true,
                          autofillHints: const [AutofillHints.newPassword],
                          decoration: const InputDecoration(
                            labelText: 'Senha nova',
                            helperText: 'Mínimo de 8 caracteres',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _confirm,
                          obscureText: true,
                          decoration: const InputDecoration(
                            labelText: 'Repita a senha nova',
                          ),
                          onSubmitted: (_) => _reset(),
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _error!,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ],
                      const SizedBox(height: 24),
                      FilledButton(
                        onPressed: _busy
                            ? null
                            : (_codeSent ? _reset : _sendCode),
                        child: Text(
                          _codeSent ? 'Trocar senha e entrar' : 'Enviar código',
                        ),
                      ),
                      if (_codeSent)
                        TextButton(
                          onPressed: _busy ? null : _sendCode,
                          child: const Text('Mandar outro código'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
