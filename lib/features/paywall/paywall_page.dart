import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_client.dart';
import '../../core/api/paywall_flag.dart';
import '../../core/auth/auth_controller.dart';
import '../../core/auth/entry_route.dart';
import '../../core/auth/trial_info.dart';
import '../settings/push_init_service.dart';
import 'subscription_checkout.dart';

/// Tela de paywall direto (RF-F2, SPEC-fim-gratuidade-APK v1.0.0).
///
/// Degustação vencida sem assinatura (`incomplete`) sempre cai aqui.
/// Copy canônica: CP-4 título, CP-2 preço, CP-1 badge promocional, CP-5
/// linha de cancelamento/leitura, CP-7 botão. O checkout Asaas é o mesmo
/// do settings (RF-F3) — não reinventa nada.
class PaywallPage extends StatefulWidget {
  const PaywallPage({super.key, this.api});

  /// DI pra testes; em produção usa o client global.
  final ApiClient? api;

  @override
  State<PaywallPage> createState() => _PaywallPageState();
}

class _PaywallPageState extends State<PaywallPage> {
  bool _busy = false;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _autoRefresh);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  /// Rota de entrada confirmada pelo servidor. Sem resposta da API, fica aqui:
  /// o fallback offline do [resolveEntryRoute] abriria a agenda sem pagamento.
  Future<String> _confirmedRoute() async {
    final api = widget.api ?? ApiClient();
    try {
      await api.dio.get('/me');
    } catch (_) {
      return '/paywall';
    }
    return resolveEntryRoute(api);
  }

  /// Voltou do navegador: se o pagamento já caiu, entra sem precisar tocar.
  Future<void> _autoRefresh() async {
    final route = await _confirmedRoute();
    if (!mounted || route == '/paywall') return;
    // ainda em teste (o /me acabou de confirmar): pode ficar e assinar
    if (TrialInfo.endsAt.value != null) return;
    PaywallFlag.clear();
    context.go(route);
  }

  Future<void> _signOut() async {
    setState(() => _busy = true);
    final auth = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(authControllerProvider.notifier);
    final router = GoRouter.of(context);
    // antes de sair: a API só desvincula com a sessão ativa
    await PushInitService().unregisterCurrentToken();
    await auth.signOut();
    router.go('/login');
  }

  Future<void> _subscribe() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await runCpfCheckout(
        context: context,
        api: widget.api ?? ApiClient(),
        onRefresh: _refresh,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Depois de pagar (webhook → active): refaz o /me e segue o fluxo.
  Future<void> _refresh() async {
    final route = await _confirmedRoute();
    if (!mounted) return;
    if (route == '/paywall') {
      // webhook ainda não confirmou — segue aguardando o pagamento
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 6),
          content: Text(
            'Ainda não vimos o pagamento. Se já pagou, aguarde um momento '
            'e toque de novo.',
          ),
        ),
      );
      return;
    }
    PaywallFlag.clear();
    context.go(route);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('AGENVA')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(
                  Icons.workspace_premium,
                  size: 64,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(height: 16),
                const Text(
                  'Assine o AGENVA', // CP-4
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                const Text(
                  'R\$ 29,90/mês', // CP-2
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.tertiaryContainer,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: const Text(
                      'Preço promocional de lançamento — por tempo limitado', // CP-1
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                const Text(
                  'Assine para continuar usando o AGENVA depois do período de '
                  'teste. Seus dados ficam guardados. Cancele quando quiser.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _busy ? null : _subscribe,
                  child: const Text('Assinar agora'), // CP-7
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _busy ? null : _refresh,
                  child: const Text('Já paguei — atualizar'),
                ),
                TextButton(
                  onPressed: _busy ? null : _signOut,
                  child: const Text('Sair da conta'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
