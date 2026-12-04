import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_error.dart';
import '../../core/api/paywall_flag.dart';
import '../../core/auth/entry_route.dart';
import '../../core/push/promo_link.dart';
import '../finance/money.dart';
import 'plan_picker.dart';
import 'plans.dart';
import 'subscription_checkout.dart';

/// Oferta de um link de promoção: o plano e o preço são os do link.
class PromoPage extends StatefulWidget {
  const PromoPage({super.key, required this.code, this.api});

  final String code;

  /// DI pra testes; em produção usa o client global.
  final ApiClient? api;

  @override
  State<PromoPage> createState() => _PromoPageState();
}

class _PromoPageState extends State<PromoPage> {
  late final ApiClient _api = widget.api ?? ApiClient();
  Map<String, dynamic>? _promo;
  String? _error;
  bool _busy = false;

  /// Já foi para o pagamento: o "Já paguei" fica sempre à mão.
  bool _opened = false;
  late final AppLifecycleListener _lifecycle;
  int _count = 1;

  @override
  void initState() {
    super.initState();
    PendingPromo.code = null;
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (_opened) _refreshPaid(silent: true);
      },
    );
    _load();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(PromoPage old) {
    super.didUpdateWidget(old);
    // tocou em outro link com esta tela aberta
    if (old.code != widget.code) {
      _count = 1;
      _opened = false;
      _promo = null;
      _load();
    }
  }

  Future<void> _load() async {
    final code = widget.code;
    setState(() => _error = null);
    try {
      // conta recém-criada: garante que ela já existe na API
      await resolveEntryRoute(_api);
      final r = await _api.dio.get('/billing/promo-links/$code');
      if (!mounted || code != widget.code) return;
      setState(() {
        _promo = r.data as Map<String, dynamic>;
        if (!_installments.any((i) => i.count == _count)) _count = 1;
      });
    } catch (e) {
      if (mounted && code == widget.code) {
        setState(() {
          _promo = null;
          _error = humanError(e);
        });
      }
    }
  }

  List<Installment> get _installments => [
        for (final i in (_promo?['installments'] as List?) ?? const [])
          Installment(
            count: i['count'] as int,
            eachCents: i['installment_cents'] as int,
            totalCents: i['total_cents'] as int,
          ),
      ];

  Installment? get _installment {
    for (final i in _installments) {
      if (i.count == _count) return i;
    }
    return null;
  }

  Future<void> _leave() async {
    PendingPromo.code = null;
    if (context.canPop()) return context.pop();
    final route = await resolveEntryRoute(_api);
    if (mounted) context.go(route);
  }

  /// "Já paguei": pergunta à API. Pago, segue para onde a conta deve ir (conta
  /// nova ainda faz o cadastro do negócio). [silent] = voltou do navegador.
  Future<void> _refreshPaid({bool silent = false}) async {
    try {
      final r = await _api.dio.get('/billing/subscription');
      if (!mounted) return;
      if (r.data['status'] == 'active') {
        PaywallFlag.clear();
        final route = await resolveEntryRoute(_api);
        if (!mounted) return;
        context.go(route);
        if (route == '/agenda') context.push('/subscription');
        return;
      }
      if (silent) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Ainda não vimos o pagamento. Se já pagou, aguarde um momento '
            'e tente de novo.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted || silent) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(humanError(e))),
      );
    }
  }

  Future<void> _subscribe() async {
    final promo = _promo;
    if (_busy || promo == null) return;
    setState(() => _busy = true);
    try {
      final result = await runCpfCheckout(
        context: context,
        api: _api,
        onRefresh: _refreshPaid,
        order: PlanOrder(
          annual: promo['plan'] == 'annual',
          installments: _count,
          expectedCents:
              _installment?.totalCents ?? promo['price_cents'] as int,
          promoCode: promo['code'] as String,
        ),
      );
      if (result == CheckoutResult.opened && mounted) {
        setState(() => _opened = true);
      }
      // preço mudou, link desligado ou esgotado: mostra como está agora
      if (result != CheckoutResult.opened && mounted) await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final promo = _promo;
    return PopScope(
      canPop: context.canPop(),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Promoção'),
          leading: BackButton(onPressed: _leave),
        ),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: _error != null
                  ? _unavailable()
                  : promo == null
                      ? const CircularProgressIndicator()
                      : _offer(promo),
            ),
          ),
        ),
      ),
    );
  }

  Widget _unavailable() => Column(
        children: [
          const Icon(Icons.info_outline, size: 48),
          const SizedBox(height: 12),
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          OutlinedButton(
            onPressed: _load,
            child: const Text('Tentar de novo'),
          ),
          TextButton(onPressed: _leave, child: const Text('Continuar no app')),
        ],
      );

  Widget _offer(Map<String, dynamic> promo) {
    final annual = promo['plan'] == 'annual';
    final price = promo['price_cents'] as int;
    final regular = promo['regular_cents'] as int;
    final cycles = promo['monthly_cycles'] as int?;
    final endsAt =
        DateTime.tryParse(promo['ends_at'] as String? ?? '')?.toLocal();
    final chosen = _installment;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(child: PromotionPill(promo['message'] as String)),
        const SizedBox(height: 24),
        Text(
          annual ? 'Plano anual' : 'Plano mensal',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
        ),
        if (price < regular)
          Text(
            formatCents(regular),
            textAlign: TextAlign.center,
            style: const TextStyle(decoration: TextDecoration.lineThrough),
          ),
        Text(
          '${formatCents(price)}${annual ? '/ano' : '/mês'}',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Text(
          annual
              ? 'Um pagamento vale 12 meses. Não renova sozinho.'
              : '${cycles == null ? '' : 'Por $cycles ${cycles == 1 ? 'mês' : 'meses'}; depois, ${formatCents(regular)}/mês. '}'
                  'Renova todo mês. Cancele quando quiser.',
          textAlign: TextAlign.center,
        ),
        if (endsAt != null)
          Text(
            'Promoção até ${DateFormat('dd/MM/yyyy HH:mm').format(endsAt)}',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12),
          ),
        if (_installments.isNotEmpty) ...[
          const SizedBox(height: 16),
          DropdownButtonFormField<int>(
            key: ValueKey(_count),
            initialValue: _count,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Como pagar'),
            items: [
              DropdownMenuItem(
                value: 1,
                child: Text('À vista: ${formatCents(price)}'),
              ),
              for (final i in _installments)
                DropdownMenuItem(
                  value: i.count,
                  child: Text('${i.count}x de ${formatCents(i.eachCents)}'),
                ),
            ],
            onChanged:
                _busy ? null : (v) => setState(() => _count = v ?? _count),
          ),
        ],
        if (annual) ...[
          const SizedBox(height: 8),
          Text(
            chosen == null
                ? 'Pix, boleto ou cartão, sem juros.'
                : 'Só no cartão. Total: ${formatCents(chosen.totalCents)}'
                    '${chosen.totalCents > price ? ' (${formatCents(chosen.totalCents - price)} de juros)' : ''}.',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13),
          ),
        ],
        const SizedBox(height: 24),
        FilledButton(
          onPressed: _busy ? null : _subscribe,
          child: const Text('Assinar com esta promoção'),
        ),
        if (_opened)
          OutlinedButton(
            onPressed: _busy ? null : _refreshPaid,
            child: const Text('Já paguei'),
          ),
        TextButton(
          onPressed: _busy ? null : _leave,
          child: const Text('Agora não'),
        ),
      ],
    );
  }
}

/// Para quando o link não abre o app sozinho: a pessoa cola aqui.
class PromoLinkButton extends StatelessWidget {
  const PromoLinkButton({super.key});

  Future<void> _ask(BuildContext context) async {
    final code = await showDialog<String>(
      context: context,
      builder: (_) => const _PromoLinkDialog(),
    );
    if (code != null && context.mounted) context.push('$promoPrefix$code');
  }

  @override
  Widget build(BuildContext context) => TextButton.icon(
        onPressed: () => _ask(context),
        icon: const Icon(Icons.local_offer_outlined),
        label: const Text('Tenho um link de promoção'),
      );
}

class _PromoLinkDialog extends StatefulWidget {
  const _PromoLinkDialog();

  @override
  State<_PromoLinkDialog> createState() => _PromoLinkDialogState();
}

class _PromoLinkDialogState extends State<_PromoLinkDialog> {
  final _ctrl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted || data?.text == null) return;
    setState(() {
      _ctrl.text = data!.text!.trim();
      _error = null;
    });
  }

  void _submit() {
    final code = parsePromoCode(_ctrl.text);
    if (code == null) {
      setState(
          () => _error = 'Link ou código inválido. Confira e cole de novo.');
      return;
    }
    Navigator.pop(context, code);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Link de promoção'),
        content: TextField(
          controller: _ctrl,
          autofocus: true,
          autocorrect: false,
          maxLines: 2,
          minLines: 1,
          decoration: InputDecoration(
            labelText: 'Cole o link ou digite o código',
            errorText: _error,
            errorMaxLines: 2,
            suffixIcon: IconButton(
              tooltip: 'Colar',
              icon: const Icon(Icons.content_paste),
              onPressed: _paste,
            ),
          ),
          onSubmitted: (_) => _submit(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Voltar'),
          ),
          FilledButton(onPressed: _submit, child: const Text('Ver promoção')),
        ],
      );
}
