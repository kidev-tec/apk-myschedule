import '../../core/api/api_client.dart';

/// Preços e promoção configurados no painel (GET /plans). Valores em centavos.
class Plans {
  const Plans({
    required this.monthlyCents,
    required this.monthlyRegularCents,
    required this.annualCents,
    required this.annualRegularCents,
    required this.savingsCents,
    required this.installments,
    this.promotion,
  });

  final int monthlyCents;
  final int monthlyRegularCents;
  final int annualCents;
  final int annualRegularCents;
  final int savingsCents;
  final List<Installment> installments;
  final Promotion? promotion;

  factory Plans.fromJson(Map<String, dynamic> j) {
    final monthly = j['monthly'] as Map;
    final annual = j['annual'] as Map;
    final promo = j['promotion'] as Map?;
    return Plans(
      monthlyCents: monthly['price_cents'] as int,
      monthlyRegularCents: monthly['regular_cents'] as int,
      annualCents: annual['price_cents'] as int,
      annualRegularCents: annual['regular_cents'] as int,
      savingsCents: annual['savings_cents'] as int,
      installments: [
        for (final i in annual['installments'] as List)
          Installment(
            count: i['count'] as int,
            eachCents: i['installment_cents'] as int,
            totalCents: i['total_cents'] as int,
          ),
      ],
      promotion: promo == null
          ? null
          : Promotion(
              message: promo['message'] as String,
              monthly: promo['monthly'] == true,
              annual: promo['annual'] == true,
              monthlyCycles: promo['monthly_cycles'] as int?,
              endsAt: DateTime.tryParse(promo['ends_at'] as String? ?? '')
                  ?.toLocal(),
            ),
    );
  }

  static Future<Plans> load(ApiClient api) async {
    final r = await api.dio.get('/plans');
    return Plans.fromJson(r.data as Map<String, dynamic>);
  }
}

class Installment {
  const Installment({
    required this.count,
    required this.eachCents,
    required this.totalCents,
  });

  final int count;
  final int eachCents;
  final int totalCents;
}

class Promotion {
  const Promotion({
    required this.message,
    required this.monthly,
    required this.annual,
    this.monthlyCycles,
    this.endsAt,
  });

  final String message;
  final bool monthly;
  final bool annual;

  /// Meses com o preço promocional; null = não acaba para quem assinar.
  final int? monthlyCycles;
  final DateTime? endsAt;
}
