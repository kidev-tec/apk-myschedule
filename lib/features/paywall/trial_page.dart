import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_client.dart';
import '../../core/auth/entry_route.dart';
import '../../core/auth/trial_info.dart';

/// Aviso do 1º acesso: a conta nova tem dias de teste e depois precisa assinar.
class TrialPage extends StatefulWidget {
  const TrialPage({super.key, this.api});

  /// DI pra testes; em produção usa o client global.
  final ApiClient? api;

  @override
  State<TrialPage> createState() => _TrialPageState();
}

class _TrialPageState extends State<TrialPage> {
  bool _busy = false;

  Future<void> _start() async {
    setState(() => _busy = true);
    final api = widget.api ?? ApiClient();
    try {
      final me = await api.dio.get('/me');
      await TrialInfo.markNoticeSeen(me.data);
    } catch (_) {
      // sem rede: segue pelo fallback do resolveEntryRoute
    }
    final route = await resolveEntryRoute(api);
    if (!mounted) return;
    setState(() => _busy = false);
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
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(
                  Icons.celebration_outlined,
                  size: 64,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(height: 16),
                const Text(
                  'Você tem 7 dias para testar',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Use o AGENVA completo, sem pagar nada e sem informar cartão.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                const Text(
                  'Depois dos 7 dias, para continuar usando, é preciso assinar: '
                  'R\$ 29,90/mês.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _busy ? null : _start,
                  child: const Text('Começar meu teste'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Faixa da agenda: quantos dias faltam, com atalho para assinar.
class TrialBanner extends StatelessWidget {
  const TrialBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<DateTime?>(
      valueListenable: TrialInfo.endsAt,
      builder: (_, end, __) => end == null
          ? const SizedBox.shrink()
          : Material(
              color: scheme.secondaryContainer,
              child: Padding(
                padding: const EdgeInsets.only(left: 16, right: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        TrialInfo.remaining(end),
                        style: TextStyle(color: scheme.onSecondaryContainer),
                      ),
                    ),
                    TextButton(
                      onPressed: () => context.push('/paywall'),
                      child: const Text('Assinar'),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}
