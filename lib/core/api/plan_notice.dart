import 'package:flutter/foundation.dart';

/// Textos sobre o plano dentro do app.
///
/// O app das lojas não vende a assinatura nem leva para comprar fora (regras
/// da Apple e do Google). A compra é feita no site. Aqui só avisamos, sem
/// link e sem botão:
/// - Android (Google Play): pode citar o site, sem link;
/// - iPhone (App Store): nem citar o site.
class PlanNotice {
  PlanNotice._();

  static const title = 'Seu período gratuito terminou';
  static const noPlan = 'Sua conta não tem um plano ativo.';
  static const dataKept = 'Seus dados continuam guardados.';

  /// Frase sobre o site, só no Android; null no iPhone.
  static String? get siteHint => defaultTargetPlatform == TargetPlatform.android
      ? 'Acesse nosso site para gerenciar sua assinatura.'
      : null;

  /// Aviso completo (fim do teste, plano vencido).
  static String get blocked =>
      [noPlan, dataKept, if (siteHint != null) siteHint!].join(' ');
}
