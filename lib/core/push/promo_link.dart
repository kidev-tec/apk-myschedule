/// Link de promoção: `https://agenva.app.br/promo/CODIGO`,
/// `agenva://app/promo/CODIGO` ou só o código digitado.
library;

/// Letras e números que a API usa no código (sem 0/O, 1/I/L).
const _code = '[2-9A-HJKMNP-Za-hjkmnp-z]{8}';

/// Código dentro do texto colado pela pessoa; null = não é um link válido.
String? parsePromoCode(String text) {
  final t = text.trim();
  final match = RegExp('promo/($_code)(?![0-9A-Za-z])').firstMatch(t) ??
      RegExp('^($_code)\$').firstMatch(t);
  return match?.group(1)!.toUpperCase();
}

/// Link aberto antes de a pessoa estar logada: espera o login terminar.
class PendingPromo {
  PendingPromo._();

  static String? code;

  /// App aberto pelo link: o sistema entrega o endereço como rota inicial.
  static void captureInitial(String route) => code = parsePromoCode(route);

  static String? take() {
    final c = code;
    code = null;
    return c;
  }
}

const promoPrefix = '/promo/';

/// Logado, com link esperando e fora da tela dele → vai para a promoção.
String? pendingPromoRoute({
  required bool isAuthenticated,
  required String location,
}) {
  final code = PendingPromo.code;
  if (!isAuthenticated || code == null || location.startsWith(promoPrefix)) {
    return null;
  }
  return '$promoPrefix$code';
}
