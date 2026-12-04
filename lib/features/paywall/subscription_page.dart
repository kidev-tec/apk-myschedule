import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_error.dart';
import '../../core/api/paywall_flag.dart';
import '../finance/money.dart';
import 'plan_picker.dart';
import 'subscription_checkout.dart';

/// Minha assinatura: plano, validade, pagamentos, pagar e cancelar.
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
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // voltou do navegador: o pagamento já pode ter caído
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

  Future<void> _payOpen() async {
    setState(() => _busy = true);
    try {
      await runCpfCheckout(
        context: context,
        api: _api,
        onRefresh: _load,
        order: const PlanOrder(annual: false),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel() async {
    final until = _date(_data?['paid_until']);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Cancelar assinatura?'),
        content: Text(
          until == null || _expired
              ? 'A cobrança mensal para. Seus dados ficam guardados.'
              : 'A cobrança mensal para. Você usa o AGENVA até $until e seus '
                  'dados ficam guardados.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Manter'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Cancelar assinatura'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _api.dio.post('/billing/cancel');
      messenger.showSnackBar(
        const SnackBar(content: Text('Assinatura cancelada.')),
      );
      await _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(humanError(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  DateTime? _time(Object? iso) =>
      iso is String ? DateTime.tryParse(iso)?.toLocal() : null;

  String? _date(Object? iso) {
    final t = _time(iso);
    return t == null ? null : DateFormat('dd/MM/yyyy').format(t);
  }

  bool get _expired {
    final until = _time(_data?['paid_until']);
    return until != null && until.isBefore(DateTime.now());
  }

  String _planName(Object? plan) => switch (plan) {
        'annual' => 'Plano anual',
        'monthly' => 'Plano mensal',
        _ => 'Assinatura',
      };

  /// Situação em uma frase, sem termo técnico.
  String _situation(Map<String, dynamic> d) {
    final until = _date(d['paid_until']);
    final grace = _date(d['grace_until']);
    if (d['canceled'] == true) {
      return d['status'] == 'active' && until != null
          ? 'Cancelada. Você usa até $until.'
          : 'Cancelada.';
    }
    if (d['overdue'] == true) {
      return d['status'] == 'active' && grace != null
          ? 'Pagamento atrasado. Você usa normalmente até $grace.'
          : 'Pagamento atrasado. Você vê seus dados, mas não cria nem edita.';
    }
    if (d['status'] != 'active') return 'Você ainda não assinou.';
    if (until == null) return 'Ativa.';
    return d['plan'] == 'annual'
        ? 'Ativa até $until. Não renova sozinha.'
        : 'Ativa. Próximo vencimento: $until.';
  }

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
            : RefreshIndicator(onRefresh: _load, child: _content(d)),
      ),
    );
  }

  Widget _content(Map<String, dynamic> d) {
    final price = d['price_cents'] as int?;
    final payments = (d['payments'] as List?) ?? const [];
    final installments = d['installments'] as int? ?? 1;
    // mensalidade atrasada: paga a que está aberta, pelo preço contratado
    final openMonthly = d['overdue'] == true && d['can_cancel'] == true;
    return ListView(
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
                if (price != null && d['plan'] == 'monthly')
                  Text('${formatCents(price)}/mês')
                else if (price != null && d['plan'] == 'annual')
                  Text(
                    installments > 1
                        ? '${formatCents(price)} em ${installments}x'
                        : formatCents(price),
                  ),
                if (openMonthly) ...[
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: _busy ? null : _payOpen,
                    child: const Text('Pagar mensalidade'),
                  ),
                ],
                if (d['can_cancel'] == true)
                  TextButton(
                    onPressed: _busy ? null : _cancel,
                    child: const Text('Cancelar assinatura'),
                  ),
              ],
            ),
          ),
        ),
        if (d['can_pay'] == true) ...[
          const SizedBox(height: 16),
          Text(
            openMonthly
                ? 'Ou troque para o anual'
                : d['plan'] == 'annual' && d['status'] == 'active'
                    ? 'Renovar'
                    : 'Escolha seu plano',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 12),
          PlanPicker(
            key: ValueKey(openMonthly),
            api: _api,
            onRefresh: _load,
            annualOnly: openMonthly,
          ),
        ],
        if (payments.isNotEmpty) ...[
          const SizedBox(height: 24),
          const Text(
            'Pagamentos',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
          for (final p in payments)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                p['value_cents'] is int
                    ? formatCents(p['value_cents'] as int)
                    : _planName(p['plan']),
              ),
              subtitle: Text(_dueDate(p['due_date'])),
              trailing: Text(switch (p['status']) {
                'paid' => 'Pago',
                'overdue' => 'Atrasado',
                _ => 'Devolvido',
              }),
            ),
        ],
      ],
    );
  }

  /// "2026-12-10" → "Vencimento: 10/12/2026" (data sem hora, sem fuso).
  String _dueDate(Object? date) {
    final parts = date is String ? date.split('-') : const <String>[];
    return parts.length == 3
        ? 'Vencimento: ${parts[2]}/${parts[1]}/${parts[0]}'
        : 'Assinatura AGENVA';
  }
}
