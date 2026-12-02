import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/auth/auth_controller.dart';
import '../../core/auth/entry_route.dart';
import '../../core/auth/saved_credentials.dart';
import '../../core/api/api_client.dart';
import '../../theme/app_theme.dart';

class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({super.key, this.api});

  /// Injável nos testes (mesmo padrão do PaywallPage) — em prod não passa
  /// nada e usa o [ApiClient] real.
  final ApiClient? api;

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _nameController = TextEditingController();
  bool _isLogin = true; // true = login, false = create account
  bool _obscurePassword = true;

  /// "Salvar senha neste aparelho" marcado.
  bool _remember = false;

  /// A senha no campo veio do aparelho: sem o olho, para ninguém ler a senha
  /// salva num aparelho deslogado. Editar não libera (ela ainda estaria no
  /// campo); o olho só volta depois de apagar tudo.
  bool _passwordFromSaved = false;

  @override
  void initState() {
    super.initState();
    _loadSaved();
    _passwordController.addListener(_onPasswordChanged);
  }

  Future<void> _loadSaved() async {
    final saved = await SavedCredentials.load();
    if (saved == null || !mounted) return;
    setState(() {
      _remember = true;
      _emailController.text = saved.email;
      _passwordController.text = saved.password;
      _passwordFromSaved = true;
      _savedPassword = saved.password;
    });
  }

  String? _savedPassword;

  void _onPasswordChanged() {
    if (_passwordFromSaved && _passwordController.text.isEmpty) {
      setState(() {
        _passwordFromSaved = false;
        _obscurePassword = true;
      });
    }
  }

  /// Desmarcar apaga na hora: o usuário não precisa entrar de novo para isso.
  void _setRemember(bool value) {
    setState(() => _remember = value);
    if (!value) SavedCredentials.clear();
  }

  /// Senha salva recusada (foi trocada): não fica tentando a senha velha.
  void _forgetRejectedPassword() {
    SavedCredentials.clear();
    setState(() {
      _savedPassword = null;
      _passwordFromSaved = false;
      _passwordController.clear();
    });
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text;

    if (email.isEmpty || !email.contains('@')) {
      _showError('E-mail inválido');
      return;
    }
    if (password.length < 8) {
      _showError('Senha deve ter pelo menos 8 caracteres');
      return;
    }

    try {
      if (_isLogin) {
        await ref
            .read(authControllerProvider.notifier)
            .signInWithEmail(email, password);
        if (_remember) {
          await SavedCredentials.save(email, password);
        } else {
          await SavedCredentials.clear();
        }
      } else {
        await ref
            .read(authControllerProvider.notifier)
            .createAccount(email, password, name: _nameController.text.trim());
      }

      if (mounted && ref.read(authControllerProvider).isAuthenticated) {
        // Sync with backend
        await ref.read(authControllerProvider.notifier).syncWithBackend();
        if (!mounted) return;
        // Servidor é a fonte da verdade (igual ao fluxo Google no main.dart):
        // flag local é global por aparelho e pulava o onboarding de contas
        // novas criadas por email num aparelho que já completou com outra conta.
        // F-R1: mesmo gate do router (SPEC §4) — incomplete cai no /paywall
        // ANTES do onboarding, também no login direto da página.
        context.go(await resolveEntryRoute(widget.api ?? ApiClient()));
      }
    } on FirebaseAuthException catch (e) {
      // erro aparece via provider
      // só a senha salva, sem edição: digitar errado não apaga a salva
      if (mounted &&
          password == _savedPassword &&
          const {'wrong-password', 'invalid-credential', 'user-not-found'}
              .contains(e.code)) {
        _forgetRejectedPassword();
      }
    } catch (_) {
      // error shown via provider
    }
  }

  Future<void> _handleGoogleSignIn() async {
    final router = GoRouter.of(context);
    final notifier = ref.read(authControllerProvider.notifier);
    try {
      await notifier.signInWithGoogle();
    } catch (_) {
      return; // erro aparece via provider e a causa vai para o log
    }
    // ref/context NÃO podem ser usados pós-await (widget pode ter sido
    // desmontado — crash "Cannot use ref after disposed" visto no A15).
    // Captura tudo antes; usa os handles capturados depois.
    if (!context.mounted) return;
    final auth = ref.read(authControllerProvider);
    if (auth.isAuthenticated) {
      await notifier.syncWithBackend();
      if (!context.mounted) return;
      // F-R1: mesmo gate do router (SPEC §4) — incomplete cai no /paywall
      // ANTES do onboarding, também no login Google da página.
      router.go(await resolveEntryRoute(widget.api ?? ApiClient()));
    }
  }

  /// Esqueci minha senha: bottom sheet dedicado com dois estados —
  /// 1) formulário com email + copy empática; 2) confirmação persistente
  /// ("confere tua caixa de entrada") com opção de reenviar.
  Future<void> _openForgotPassword() async {
    final emailCtrl = TextEditingController(text: _emailController.text.trim());
    final sent = ValueNotifier<bool>(false);
    final formKey = GlobalKey<FormState>();

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
            24, 24, 24, 24 + MediaQuery.of(sheetContext).viewInsets.bottom),
        child: Form(
          key: formKey,
          child: ValueListenableBuilder<bool>(
            valueListenable: sent,
            builder: (context, isSent, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!isSent) ...[
                  Text('Recuperar senha',
                      style: Theme.of(sheetContext).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  const Text(
                      'Digite o e-mail do seu cadastro e enviaremos '
                      'um link para criar uma senha nova.',
                      style: TextStyle(fontSize: 14)),
                  const SizedBox(height: 24),
                  TextFormField(
                    controller: emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    autofocus: true,
                    validator: (v) =>
                        v != null && v.contains('@') ? null : 'E-mail inválido',
                    decoration: const InputDecoration(
                      labelText: 'E-mail de cadastro',
                      prefixIcon: Icon(Icons.email_outlined),
                    ),
                  ),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: () async {
                      if (formKey.currentState!.validate()) {
                        try {
                          await ref
                              .read(authControllerProvider.notifier)
                              .sendPasswordReset(emailCtrl.text.trim());
                          sent.value = true;
                        } catch (_) {
                          // erro é tratado via provider (_friendlyError)
                        }
                      }
                    },
                    child: const Text('Enviar link de recuperação'),
                  ),
                ] else ...[
                  const Icon(Icons.mark_email_read_outlined,
                      size: 72, color: AppColors.success),
                  const SizedBox(height: 16),
                  Text('Confira sua caixa de entrada',
                      textAlign: TextAlign.center,
                      style: Theme.of(sheetContext).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  Text(
                    'Enviamos um link de recuperação para\n${emailCtrl.text.trim()}\n\n'
                    'Clique no link para criar sua senha nova. '
                    'Se não chegar em alguns minutos, verifique o spam.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 14, height: 1.5),
                  ),
                  const SizedBox(height: 20),
                  OutlinedButton(
                    onPressed: () => Navigator.pop(sheetContext),
                    child: const Text('Voltar para o login'),
                  ),
                  TextButton(
                    onPressed: () => ref
                        .read(authControllerProvider.notifier)
                        .sendPasswordReset(emailCtrl.text.trim()),
                    child: const Text('Não chegou nada, enviar de novo'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: AppColors.error),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 48),
              // Logo
              Center(
                child: Column(
                  children: [
                    // Logo da MARCA AGENVA (A + checkmark) — o app é
                    // multi-segmento; ícone de segmento (tesoura) aqui
                    // acoplava a marca à beleza.
                    Image.asset('assets/images/agenva_logo.png',
                        width: 80, height: 80),
                    const SizedBox(height: 16),
                    Text('AGENVA',
                        style: Theme.of(context)
                            .textTheme
                            .headlineMedium
                            ?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Text('Sua agenda, seu negócio',
                        style: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.copyWith(color: AppColors.neutral)),
                  ],
                ),
              ),
              const SizedBox(height: 48),
              // Form
              Text(_isLogin ? 'Bem-vindo de volta' : 'Crie sua conta',
                  style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 8),
              Text(
                  _isLogin
                      ? 'Entre com seu e-mail e senha'
                      : 'É rápido e simples',
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(color: AppColors.neutral)),
              const SizedBox(height: 24),
              // Nome do prestador: só no cadastro (contas Google já trazem
              // o nome da conta; email/senha precisam pedir).
              if (!_isLogin) ...[
                TextField(
                  controller: _nameController,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: 'Seu nome',
                    hintText: 'Como os clientes vão ver você',
                    prefixIcon: Icon(Icons.person_outline),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              // Permite preencher por gerenciador de senhas. Quem salva aqui
              // é a opção abaixo: cancel evita o sistema perguntar de novo.
              AutofillGroup(
                onDisposeAction: AutofillContextAction.cancel,
                child: Column(
                  children: [
                    TextField(
                      controller: _emailController,
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.next,
                      autofillHints: const [
                        AutofillHints.username,
                        AutofillHints.email,
                      ],
                      decoration: const InputDecoration(
                        labelText: 'E-mail',
                        hintText: 'voce@exemplo.com',
                        prefixIcon: Icon(Icons.email_outlined),
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _passwordController,
                      obscureText: _obscurePassword,
                      textInputAction: TextInputAction.done,
                      autofillHints: [
                        _isLogin
                            ? AutofillHints.password
                            : AutofillHints.newPassword,
                      ],
                      onSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: 'Senha',
                        hintText:
                            _isLogin ? 'Sua senha' : 'Mínimo 8 caracteres',
                        prefixIcon: const Icon(Icons.lock_outline),
                        suffixIcon: _passwordFromSaved
                            ? null
                            : IconButton(
                                key: const Key('toggle-password'),
                                icon: Icon(_obscurePassword
                                    ? Icons.visibility
                                    : Icons.visibility_off),
                                onPressed: () => setState(
                                    () => _obscurePassword = !_obscurePassword),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
              if (_isLogin)
                CheckboxListTile(
                  key: const Key('remember-password'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Salvar senha neste aparelho'),
                  value: _remember,
                  onChanged: (v) => _setRemember(v ?? false),
                ),
              if (auth.error != null) ...[
                const SizedBox(height: 12),
                Text(auth.error!,
                    style:
                        const TextStyle(color: AppColors.error, fontSize: 13)),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: auth.isLoading ? null : _submit,
                child: auth.isLoading
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : Text(_isLogin ? 'Entrar' : 'Criar conta'),
              ),
              const SizedBox(height: 16),
              // Esqueci minha senha: abre bottom sheet dedicado (view
              // própria com copy empática e confirmação persistente).
              if (_isLogin)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: auth.isLoading ? null : _openForgotPassword,
                    child: const Text('Esqueci minha senha'),
                  ),
                ),
              const SizedBox(height: 16),
              // Google sign in
              Row(
                children: [
                  const Expanded(child: Divider()),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text('ou',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: AppColors.neutral)),
                  ),
                  const Expanded(child: Divider()),
                ],
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  icon:
                      Image.asset('assets/images/google_logo.png', height: 20),
                  label: const Text('Continuar com Google'),
                  onPressed: auth.isLoading ? null : _handleGoogleSignIn,
                ),
              ),
              const SizedBox(height: 24),
              // Toggle login/register
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(_isLogin ? 'Não tem conta? ' : 'Já tem conta? ',
                      style: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(color: AppColors.neutral)),
                  TextButton(
                    onPressed: () => setState(() => _isLogin = !_isLogin),
                    child: Text(_isLogin ? 'Criar conta' : 'Entrar'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
