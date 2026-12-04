import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_error.dart';
import '../finance/money.dart';
import 'plans.dart';
import 'promo_page.dart';
import 'subscription_checkout.dart';

/// Selo com a mensagem da promoção, escrita no painel.
class PromotionPill extends StatelessWidget {
  const PromotionPill(this.text, {super.key, this.fontSize = 12});

  final String text;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: fontSize, color: scheme.onTertiaryContainer),
      ),
    );
  }
}

/// Escolha do plano (mensal ou anual, com parcelas) e ida ao pagamento.
class PlanPicker extends StatefulWidget {
  const PlanPicker({
    super.key,
    required this.api,
    required this.onRefresh,
    this.annualOnly = false,
  });

  final ApiClient api;

  /// Chamado no "Já paguei — atualizar".
  final Future<void> Function() onRefresh;

  /// Quem tem mensalidade em aberto só pode trocar para o anual aqui.
  final bool annualOnly;

  @override
  State<PlanPicker> createState() => _PlanPickerState();
}

class _PlanPickerState extends State<PlanPicker> {
  Plans? _plans;
  String? _error;
  bool _busy = false;
  late bool _annual = widget.annualOnly;
  int _count = 1;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final plans = await Plans.load(widget.api);
      if (!mounted) return;
      setState(() {
        _plans = plans;
        // a parcela escolhida pode ter saído do painel
        if (!plans.installments.any((i) => i.count == _count)) _count = 1;
      });
    } catch (e) {
      if (mounted) setState(() => _error = humanError(e));
    }
  }

  Installment? get _installment {
    for (final i in _plans?.installments ?? const <Installment>[]) {
      if (_annual && i.count == _count) return i;
    }
    return null;
  }

  Future<void> _subscribe() async {
    final plans = _plans;
    if (_busy || plans == null) return;
    setState(() => _busy = true);
    try {
      final result = await runCpfCheckout(
        context: context,
        api: widget.api,
        onRefresh: widget.onRefresh,
        order: PlanOrder(
          annual: _annual,
          installments: _annual ? _count : 1,
          expectedCents: _installment?.totalCents ??
              (_annual ? plans.annualCents : plans.monthlyCents),
        ),
      );
      if (result == CheckoutResult.priceChanged && mounted) await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final plans = _plans;
    if (_error != null) {
      return Column(
        children: [
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _load,
            child: const Text('Tentar de novo'),
          ),
        ],
      );
    }
    if (plans == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final promo = plans.promotion;
    final chosen = _installment;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (promo != null) ...[
          Center(child: PromotionPill(promo.message)),
          if (promo.endsAt != null) ...[
            const SizedBox(height: 4),
            Text(
              'Até ${DateFormat('dd/MM/yyyy').format(promo.endsAt!)}',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12),
            ),
          ],
          const SizedBox(height: 12),
        ],
        if (!widget.annualOnly) ...[
          _PlanOption(
            title: 'Mensal',
            price: '${formatCents(plans.monthlyCents)}/mês',
            regular: plans.monthlyCents < plans.monthlyRegularCents
                ? formatCents(plans.monthlyRegularCents)
                : null,
            details: [
              if (promo?.monthlyCycles case final cycles?)
                'Por $cycles ${cycles == 1 ? 'mês' : 'meses'}; depois, '
                    '${formatCents(plans.monthlyRegularCents)}/mês',
              'Renova todo mês. Cancele quando quiser.',
            ],
            selected: !_annual,
            onTap: _busy ? null : () => setState(() => _annual = false),
          ),
          const SizedBox(height: 12),
        ],
        _PlanOption(
          title: 'Anual',
          price: '${formatCents(plans.annualCents)}/ano',
          regular: plans.annualCents < plans.annualRegularCents
              ? formatCents(plans.annualRegularCents)
              : null,
          badge: plans.savingsCents > 0
              ? 'Economize ${formatCents(plans.savingsCents)}'
              : null,
          details: const ['Um pagamento vale 12 meses. Não renova sozinho.'],
          selected: _annual,
          onTap: _busy ? null : () => setState(() => _annual = true),
        ),
        if (_annual && plans.installments.isNotEmpty) ...[
          const SizedBox(height: 16),
          DropdownButtonFormField<int>(
            key: ValueKey(_count),
            initialValue: _count,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Como pagar'),
            items: [
              DropdownMenuItem(
                value: 1,
                child: Text('À vista: ${formatCents(plans.annualCents)}'),
              ),
              for (final i in plans.installments)
                DropdownMenuItem(
                  value: i.count,
                  child: Text('${i.count}x de ${formatCents(i.eachCents)}'),
                ),
            ],
            onChanged:
                _busy ? null : (v) => setState(() => _count = v ?? _count),
          ),
        ],
        if (_annual) ...[
          const SizedBox(height: 8),
          Text(
            chosen == null
                ? 'Pix, boleto ou cartão, sem juros.'
                : 'Só no cartão. Total: ${formatCents(chosen.totalCents)}'
                    '${chosen.totalCents > plans.annualCents ? ' (${formatCents(chosen.totalCents - plans.annualCents)} de juros)' : ''}.',
            style: const TextStyle(fontSize: 13),
          ),
        ],
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _busy ? null : _subscribe,
          child: Text(_annual ? 'Assinar plano anual' : 'Assinar plano mensal'),
        ),
        const SizedBox(height: 8),
        const PromoLinkButton(),
      ],
    );
  }
}

class _PlanOption extends StatelessWidget {
  const _PlanOption({
    required this.title,
    required this.price,
    required this.details,
    required this.selected,
    required this.onTap,
    this.regular,
    this.badge,
  });

  final String title;
  final String price;
  final String? regular;
  final String? badge;
  final List<String> details;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: Card(
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  selected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                  color: selected ? scheme.primary : scheme.outline,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      if (regular != null)
                        Text(
                          regular!,
                          style: const TextStyle(
                            decoration: TextDecoration.lineThrough,
                          ),
                        ),
                      Text(
                        price,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (badge != null)
                        Text(
                          badge!,
                          style: TextStyle(
                            color: scheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      for (final d in details)
                        Text(d, style: const TextStyle(fontSize: 13)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
