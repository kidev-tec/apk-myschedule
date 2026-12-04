import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_client.dart';
import '../../core/auth/entry_route.dart';
import '../../core/auth/trial_info.dart';

/// Aviso do 1º acesso: a conta nova tem 7 dias gratuitos.
///
/// Sem preço e sem convite para assinar: o app das lojas não vende o plano.
class TrialPage extends StatefulWidget {
  const TrialPage({super.key, this.api});

  /// DI pra testes; em produção usa o client global.
  final ApiClient? api;

  @override
  State<TrialPage> createState() => _TrialPageState();
}

class _TrialPageState extends State<TrialPage> {
  late final ApiClient _api = widget.api ?? ApiClient();
  bool _busy = false;

  Future<void> _start() async {
    setState(() => _busy = true);
    try {
      final me = await _api.dio.get('/me');
      await TrialInfo.markNoticeSeen(me.data);
    } catch (_) {
      // sem rede: segue pelo fallback do resolveEntryRoute
    }
    final route = await resolveEntryRoute(_api);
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

/// Faixa da agenda: quantos dias gratuitos faltam (sem botão de compra).
class TrialBanner extends StatefulWidget {
  const TrialBanner({super.key, this.now = DateTime.now});

  /// Relógio trocável nos testes.
  final DateTime Function() now;

  @override
  State<TrialBanner> createState() => _TrialBannerState();
}

class _TrialBannerState extends State<TrialBanner> {
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // O tempo passa sem o fim do teste mudar: refaz a conta ao voltar do
    // segundo plano e na virada de cada dia restante.
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    TrialInfo.endsAt.addListener(_refresh);
    _schedule();
  }

  @override
  void dispose() {
    _timer?.cancel();
    TrialInfo.endsAt.removeListener(_refresh);
    _lifecycle.dispose();
    super.dispose();
  }

  void _refresh() {
    setState(() {});
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    final end = TrialInfo.endsAt.value;
    if (end == null) return;
    final wait = TrialInfo.untilNextChange(end, now: widget.now());
    if (wait != null) _timer = Timer(wait, _refresh);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final end = TrialInfo.endsAt.value;
    return end == null
        ? const SizedBox.shrink()
        : Material(
            color: scheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Text(
                TrialInfo.remaining(end, now: widget.now()),
                style: TextStyle(color: scheme.onSecondaryContainer),
              ),
            ),
          );
  }
}
