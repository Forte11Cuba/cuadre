/// Modelos de cajas, saldos, tasa de cambio y municipios de entrega.
class FxRateInfo {
  const FxRateInfo({
    required this.cupPerUsd,
    required this.source,
    required this.fetchedAt,
    required this.stale,
  });

  final String cupPerUsd;
  final String source;
  final DateTime fetchedAt;
  final bool stale;

  factory FxRateInfo.fromJson(Map<String, dynamic> json) {
    return FxRateInfo(
      cupPerUsd: (json['cup_per_usd'] ?? '0.00').toString(),
      source: (json['source'] ?? 'yadio').toString(),
      fetchedAt: DateTime.parse(json['fetched_at'] as String),
      stale: json['stale'] as bool? ?? false,
    );
  }
}

class AccountBalance {
  const AccountBalance({
    required this.id,
    required this.code,
    required this.name,
    required this.currency,
    required this.kind,
    required this.completedBalance,
    required this.heldBalance,
    required this.physicalBalance,
    required this.floatingIn,
    required this.floatingOut,
    required this.availableBalance,
    required this.projectedBalance,
    required this.hasDeficit,
  });

  final String id;
  final String code;
  final String name;
  final String currency;
  final String kind;
  final String completedBalance;
  final String heldBalance;
  final String physicalBalance;
  final String floatingIn;
  final String floatingOut;
  final String availableBalance;
  final String projectedBalance;
  final bool hasDeficit;

  factory AccountBalance.fromJson(Map<String, dynamic> json) {
    return AccountBalance(
      id: json['id'] as String,
      code: json['code'] as String,
      name: json['name'] as String,
      currency: json['currency'] as String,
      kind: json['kind'] as String,
      completedBalance: (json['completed_balance'] ?? '0.00').toString(),
      heldBalance: (json['held_balance'] ?? '0.00').toString(),
      physicalBalance: (json['physical_balance'] ?? '0.00').toString(),
      floatingIn: (json['floating_in'] ?? '0.00').toString(),
      floatingOut: (json['floating_out'] ?? '0.00').toString(),
      availableBalance: (json['available_balance'] ?? '0.00').toString(),
      projectedBalance: (json['projected_balance'] ?? '0.00').toString(),
      hasDeficit: json['has_deficit'] as bool? ?? false,
    );
  }
}

class TotalsUsdEquiv {
  const TotalsUsdEquiv({
    required this.physicalUsd,
    required this.availableUsd,
    required this.projectedUsd,
    required this.heldUsd,
  });

  final String physicalUsd;
  final String availableUsd;
  final String projectedUsd;
  final String heldUsd;

  factory TotalsUsdEquiv.fromJson(Map<String, dynamic> json) {
    return TotalsUsdEquiv(
      physicalUsd: (json['physical_usd'] ?? '0.00').toString(),
      availableUsd: (json['available_usd'] ?? '0.00').toString(),
      projectedUsd: (json['projected_usd'] ?? '0.00').toString(),
      heldUsd: (json['held_usd'] ?? '0.00').toString(),
    );
  }
}

class BalancesResponse {
  const BalancesResponse({
    required this.fxRate,
    required this.accounts,
    required this.totalsUsdEquiv,
  });

  final FxRateInfo fxRate;
  final List<AccountBalance> accounts;
  final TotalsUsdEquiv totalsUsdEquiv;

  factory BalancesResponse.fromJson(Map<String, dynamic> json) {
    final rawAccounts = json['accounts'] as List<dynamic>? ?? const [];
    return BalancesResponse(
      fxRate: FxRateInfo.fromJson(json['fx_rate'] as Map<String, dynamic>),
      accounts: rawAccounts
          .map((e) => AccountBalance.fromJson(e as Map<String, dynamic>))
          .toList(),
      totalsUsdEquiv: TotalsUsdEquiv.fromJson(
        json['totals_usd_equiv'] as Map<String, dynamic>,
      ),
    );
  }
}

class DeliveryZone {
  const DeliveryZone({
    required this.id,
    required this.province,
    required this.municipality,
    required this.defaultFeeUsd,
    required this.isActive,
  });

  final String id;
  final String province;
  final String municipality;
  final String defaultFeeUsd;
  final bool isActive;

  factory DeliveryZone.fromJson(Map<String, dynamic> json) {
    return DeliveryZone(
      id: json['id'] as String,
      province: json['province'] as String,
      municipality: json['municipality'] as String,
      defaultFeeUsd: (json['default_fee_usd'] ?? '0.00').toString(),
      isActive: json['is_active'] as bool? ?? true,
    );
  }
}
