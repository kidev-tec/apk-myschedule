import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_client.dart';
import '../../core/auth/entry_route.dart';
import 'subscription_checkout.dart';

/// Tela de paywall direto (RF-F2, SPEC-fim-gratuidade-APK v1.0.0).
///
/// Novo usuário (`incomplete`) cai aqui ANTES do onboarding (ADR-1).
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
    final route = await resolveEntryRoute(widget.api ?? ApiClient());
    if (!mounted) return;
    if (route == '/paywall') {
      // webhook ainda não confirmou — segue aguardando o pagamento
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        duration: const Duration(seconds: 6),
        content: Text(
            'Ainda não vimos o pagamento. Se já pagou, aguarde um momento '
            'e toque de novo.'),
      ));
      return;
    }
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
                Icon(Icons.workspace_premium,
                    size: 64, color: theme.colorScheme.primary),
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
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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
                  'Sem período de teste. Cancele quando quiser — seus dados '
                  'continuam acessíveis em modo leitura.', // CP-5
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
              ],
            ),
          ),
        ),
      ),
    );
  }
}
