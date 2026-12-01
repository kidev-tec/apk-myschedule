import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api/api_client.dart';

/// Checkout Asaas reaproveitado (RF-F3): diálogo de CPF → POST
/// /billing/checkout → abre `invoiceUrl` no browser → snackbar "Já paguei —
/// atualizar" (o estado novo vem do webhook; o toque refaz o /me via
/// [onRefresh]). Usado pelo settings e pela tela /paywall.
Future<void> runCpfCheckout({
  required BuildContext context,
  required ApiClient api,
  required Future<void> Function() onRefresh,
}) async {
  /// Pede o CPF antes do checkout — o Asaas rejeita cobrança sem CPF/CNPJ
  /// do pagador (descoberta do sandbox, Fase D). Aceita com ou sem máscara.
  final ctrl = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Seu CPF'),
      content: TextField(
        controller: ctrl,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        maxLength: 11,
        decoration: const InputDecoration(
          labelText: 'CPF (só números)',
          hintText: '000.000.000-00',
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar')),
        FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Continuar')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  final cpf = ctrl.text.trim();
  if (cpf.length != 11) {
    ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('CPF precisa ter 11 números')));
    return;
  }
  await startCheckout(context: context, api: api, cpf: cpf, onRefresh: onRefresh);
}

/// Cria a cobrança no backend e abre a página de pagamento no browser.
Future<void> startCheckout({
  required BuildContext context,
  required ApiClient api,
  required String cpf,
  required Future<void> Function() onRefresh,
}) async {
  try {
    final resp = await api.dio.post('/billing/checkout', data: {
      'cpf_cnpj': cpf,
    });
    final invoiceUrl = resp.data['invoiceUrl'] as String?;
    if (!context.mounted) return;
    if (invoiceUrl == null || invoiceUrl.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Não foi possível gerar o link de pagamento. Tente novamente.')));
      return;
    }
    await launchUrl(Uri.parse(invoiceUrl),
        mode: LaunchMode.externalApplication);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 8),
      action: SnackBarAction(
        label: 'Já paguei — atualizar',
        onPressed: onRefresh,
      ),
      content: const Text(
          'Finalize o pagamento na página que abriu. Depois toque em atualizar.'),
    ));
  } on DioException catch (e) {
    if (context.mounted) {
      final data = e.response?.data;
      final msg = data is Map<String, dynamic> && data['error'] is String
          ? data['error'] as String
          : 'Cobrança indisponível no momento';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(msg)));
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Cobrança indisponível no momento')));
    }
  }
}
