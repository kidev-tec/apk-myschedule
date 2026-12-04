import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_error.dart';
import '../../core/api/paywall_flag.dart';
import '../../core/api/plan_notice.dart';

/// Minha assinatura: só a situação do plano (qual é e até quando vale).
///
/// O app das lojas não vende, não mostra preço e não leva para pagar ou
/// cancelar fora (regras da Apple e do Google). Isso é feito no site.
class SubscriptionPage extends StatefulWidget {
  const SubscriptionPage({super.key, this.api});

  /// DI pra testes; em produção usa o client global.
  final ApiClient? api;

  @override
  State<SubscriptionPage> createState() => _SubscriptionPageState();
}

class _SubscriptionPageState extends State<SubscriptionPage> {
  late final ApiClient _api = widget.api ?? ApiClient();
  late final AppLifecycleListener _lifecycle;
  Map<String, dynamic>? _data;
  String? _error;

  @override
  void initState() {
    super.initState();
    // voltou ao app: a situação pode ter mudado
    _lifecycle = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await _api.dio.get('/billing/subscription');
      if (!mounted) return;
      setState(() {
        _data = r.data as Map<String, dynamic>;
        _error = null;
      });
      if (_data!['status'] == 'active') PaywallFlag.clear();
    } catch (e) {
      if (mounted) setState(() => _error = humanError(e));
    }
  }

  String? _date(Object? iso) {
    final t = iso is String ? DateTime.tryParse(iso)?.toLocal() : null;
    return t == null ? null : DateFormat('dd/MM/yyyy').format(t);
  }

  String _planName(Object? plan) => switch (plan) {
        'annual' => 'Plano anual',
        'monthly' => 'Plano mensal',
        _ => 'Plano',
      };

  /// Situação em uma frase, sem preço e sem pedir pagamento.
  String _situation(Map<String, dynamic> d) {
    final until = _date(d['paid_until']);
    final grace = _date(d['grace_until']);
    final active = d['status'] == 'active';
    if (d['canceled'] == true) {
      return active && until != null
          ? 'Cancelado. Você usa até $until.'
          : 'Cancelado.';
    }
    if (d['overdue'] == true) {
      return active && grace != null
          ? 'Vencido. Você usa normalmente até $grace.'
          : 'Vencido. Você vê seus dados, mas não cria nem edita.';
    }
    if (d['status'] == 'pilot') return 'Você está no período gratuito.';
    if (!active) return PlanNotice.noPlan;
    if (until == null) return 'Ativo.';
    return d['plan'] == 'annual'
        ? 'Ativo até $until.'
        : 'Ativo. Próximo vencimento: $until.';
  }

  /// Sem plano em dia: avisa (no Android, cita o site, sem link).
  bool _needsPlan(Map<String, dynamic> d) =>
      d['status'] != 'active' && d['status'] != 'pilot' ||
      d['overdue'] == true ||
      d['canceled'] == true;

  @override
  Widget build(BuildContext context) {
    final d = _data;
    return Scaffold(
      appBar: AppBar(title: const Text('Minha assinatura')),
      body: SafeArea(
        child: d == null
            ? Center(
                child: _error == null
                    ? const CircularProgressIndicator()
                    : Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!, textAlign: TextAlign.center),
                            const SizedBox(height: 12),
                            OutlinedButton(
                              onPressed: _load,
                              child: const Text('Tentar de novo'),
                            ),
                          ],
                        ),
                      ),
              )
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(16),
                  children: [
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _planName(d['plan']),
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(_situation(d)),
                            if (_needsPlan(d) &&
                                PlanNotice.siteHint != null) ...[
                              const SizedBox(height: 8),
                              Text(PlanNotice.siteHint!),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
