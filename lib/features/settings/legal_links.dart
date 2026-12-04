import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// Política de privacidade e Termos de uso, abertos no site.
///
/// As duas páginas do site têm só a marca no topo, sem menu: daqui não se
/// chega aos planos nem à assinatura (regras da Apple e do Google).
/// Não adicionar outros endereços do site aqui.
const privacyUrl = 'https://agenva.app.br/privacidade';
const termsUrl = 'https://agenva.app.br/termos';

Future<bool> _openInApp(Uri uri) =>
    launchUrl(uri, mode: LaunchMode.inAppBrowserView);

class LegalLinks extends StatelessWidget {
  const LegalLinks({super.key, this.open = _openInApp});

  /// Abre o endereço; nos testes, troca pelo falso.
  final Future<bool> Function(Uri) open;

  Future<void> _go(BuildContext context, String url) async {
    final messenger = ScaffoldMessenger.of(context);
    var ok = false;
    try {
      ok = await open(Uri.parse(url));
    } catch (_) {}
    if (!ok) {
      messenger.showSnackBar(SnackBar(
        content: Text(
            'Não deu para abrir agora. Endereço: ${url.replaceFirst('https://', '')}'),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: const Icon(Icons.privacy_tip_outlined),
          title: const Text('Política de privacidade'),
          trailing: const Icon(Icons.open_in_new, size: 18),
          onTap: () => _go(context, privacyUrl),
        ),
        ListTile(
          leading: const Icon(Icons.description_outlined),
          title: const Text('Termos de uso'),
          trailing: const Icon(Icons.open_in_new, size: 18),
          onTap: () => _go(context, termsUrl),
        ),
      ],
    );
  }
}
