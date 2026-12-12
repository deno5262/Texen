import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../services/errors.dart';
import '../widgets/hud.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _pass = TextEditingController();
  bool _signUp = false;
  bool _busy = false;
  bool _showPass = false;

  Future<void> _submit() async {
    setState(() => _busy = true);
    final auth = Supabase.instance.client.auth;
    try {
      if (_signUp) {
        await auth.signUp(
          email: _email.text.trim(),
          password: _pass.text,
          data: {'display_name': _name.text.trim()},
        );
      } else {
        await auth.signInWithPassword(email: _email.text.trim(), password: _pass.text);
      }
    } on AuthException catch (e) {
      final m = e.message;
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(m.length > 80 ? friendlyError(context, e) : m)));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(context, e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
          child: Column(
            children: [
              const Align(alignment: Alignment.centerRight, child: LangToggle()),
              const SizedBox(height: 56),
              Icon(Icons.chat_bubble_outline_rounded,
                  size: 76, color: HC.cyan, shadows: [Shadow(color: HC.cyan, blurRadius: 22)]),
              const SizedBox(height: 14),
              Text('TEXTGEN',
                  style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: 6, color: HC.text)),
              const SizedBox(height: 32),
              HudPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Container(width: 8, height: 8, color: HC.cyan),
                      const SizedBox(width: 10),
                      Text(_signUp ? t(context, 'signup') : t(context, 'login'),
                          style: TextStyle(color: HC.cyan, fontWeight: FontWeight.bold, fontSize: 16)),
                    ]),
                    const SizedBox(height: 8),
                    Container(height: 1.5, color: HC.cyan.withOpacity(0.5)),
                    const SizedBox(height: 18),
                    if (_signUp) ...[
                      HudField(
                          controller: _name,
                          hint: t(context, 'yourName'),
                          capitalization: TextCapitalization.words),
                      const SizedBox(height: 12),
                    ],
                    HudField(
                        controller: _email,
                        hint: t(context, 'email'),
                        keyboardType: TextInputType.emailAddress),
                    const SizedBox(height: 12),
                    HudField(
                      controller: _pass,
                      hint: t(context, 'password'),
                      obscure: !_showPass,
                      suffix: IconButton(
                        icon: Icon(_showPass ? Icons.visibility_off : Icons.visibility, color: HC.text),
                        onPressed: () => setState(() => _showPass = !_showPass),
                      ),
                    ),
                    const SizedBox(height: 18),
                    HudButton(
                      label: _signUp ? t(context, 'createAccount') : t(context, 'login'),
                      busy: _busy,
                      onPressed: _submit,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              TextButton(
                onPressed: () => setState(() => _signUp = !_signUp),
                child: Text(_signUp ? t(context, 'haveAccount') : t(context, 'noAccount'),
                    style: TextStyle(color: HC.cyan, fontSize: 16)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
