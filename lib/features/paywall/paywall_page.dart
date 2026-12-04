import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_client.dart';
import '../../core/api/paywall_flag.dart';
import '../../core/api/plan_notice.dart';
import '../../core/auth/auth_controller.dart';
import '../../core/auth/entry_route.dart';
import '../../core/auth/trial_info.dart';
import '../settings/push_init_service.dart';

/// Aviso de fim do período gratuito (RF-F2).
///
/// Degustação vencida sem plano (`incomplete`) sempre cai aqui. O app das
/// lojas não vende o plano nem leva para comprar fora: o aviso é neutro
/// ([PlanNotice]). Quem assinou no site toca em Atualizar e entra.
class PaywallPage extends StatefulWidget {
  const PaywallPage({super.key, this.api});

  /// DI pra testes; em produção usa o client global.
  final ApiClient? api;

  @override
  State<PaywallPage> createState() => _PaywallPageState();
}

class _PaywallPageState extends State<PaywallPage> {
  late final ApiClient _api = widget.api ?? ApiClient();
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
    try {
      await _api.dio.get('/me');
    } catch (_) {
      return '/paywall';
    }
    return resolveEntryRoute(_api);
  }

  /// Voltou ao app: se o plano já está ativo, entra sem precisar tocar.
  Future<void> _autoRefresh() async {
    final route = await _confirmedRoute();
    if (!mounted || route == '/paywall') return;
    // ainda em teste (o /me acabou de confirmar): fica no aviso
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

  /// Plano ativado (webhook → active): refaz o /me e segue o fluxo.
  Future<void> _refresh() async {
    final route = await _confirmedRoute();
    if (!mounted) return;
    if (route == '/paywall') {
      // webhook ainda não confirmou — segue aguardando o pagamento
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 6),
          content: Text('Sua conta ainda não tem um plano ativo.'),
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
                  Icons.event_busy_outlined,
                  size: 64,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(height: 16),
                const Text(
                  PlanNotice.title,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                Text(PlanNotice.blocked, textAlign: TextAlign.center),
                const SizedBox(height: 24),
                OutlinedButton(
                  onPressed: _busy ? null : _refresh,
                  child: const Text('Atualizar'),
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
