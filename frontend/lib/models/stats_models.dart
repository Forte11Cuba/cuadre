/// Modelos de estadísticas y series temporales para reportes y gráficas.
class BitrideOperatingStats {
  const BitrideOperatingStats({
    required this.rentalsMnCup,
    required this.rentalsMnUsdEquiv,
    required this.rentalsForeignUsd,
    required this.damageChargesUsd,
    required this.partnerCommissionCup,
    required this.partnerCommissionUsdEquiv,
    required this.maintenanceUsdEquiv,
    required this.genericIncomeUsdEquiv,
    required this.genericExpenseUsdEquiv,
    required this.netOperatingUsd,
  });

  final String rentalsMnCup;
  final String rentalsMnUsdEquiv;
  final String rentalsForeignUsd;
  final String damageChargesUsd;
  final String partnerCommissionCup;
  final String partnerCommissionUsdEquiv;
  final String maintenanceUsdEquiv;
  final String genericIncomeUsdEquiv;
  final String genericExpenseUsdEquiv;
  final String netOperatingUsd;

  factory BitrideOperatingStats.fromJson(Map<String, dynamic> json) {
    return BitrideOperatingStats(
      rentalsMnCup: (json['rentals_mn_cup'] ?? '0.00').toString(),
      rentalsMnUsdEquiv: (json['rentals_mn_usd_equiv'] ?? '0.00').toString(),
      rentalsForeignUsd: (json['rentals_foreign_usd'] ?? '0.00').toString(),
      damageChargesUsd: (json['damage_charges_usd'] ?? '0.00').toString(),
      partnerCommissionCup:
          (json['partner_commission_cup'] ?? '0.00').toString(),
      partnerCommissionUsdEquiv:
          (json['partner_commission_usd_equiv'] ?? '0.00').toString(),
      maintenanceUsdEquiv:
          (json['maintenance_usd_equiv'] ?? '0.00').toString(),
      genericIncomeUsdEquiv:
          (json['generic_income_usd_equiv'] ?? '0.00').toString(),
      genericExpenseUsdEquiv:
          (json['generic_expense_usd_equiv'] ?? '0.00').toString(),
      netOperatingUsd: (json['net_operating_usd'] ?? '0.00').toString(),
    );
  }
}

class BitrideCapitalStats {
  const BitrideCapitalStats({
    required this.motoPurchasesUsdEquiv,
    required this.motoSalesUsdEquiv,
    required this.investmentsUsdEquiv,
    required this.netCapitalUsd,
  });

  final String motoPurchasesUsdEquiv;
  final String motoSalesUsdEquiv;
  final String investmentsUsdEquiv;
  final String netCapitalUsd;

  factory BitrideCapitalStats.fromJson(Map<String, dynamic> json) {
    return BitrideCapitalStats(
      motoPurchasesUsdEquiv:
          (json['moto_purchases_usd_equiv'] ?? '0.00').toString(),
      motoSalesUsdEquiv: (json['moto_sales_usd_equiv'] ?? '0.00').toString(),
      investmentsUsdEquiv:
          (json['investments_usd_equiv'] ?? '0.00').toString(),
      netCapitalUsd: (json['net_capital_usd'] ?? '0.00').toString(),
    );
  }
}

class ForteEnviosStats {
  const ForteEnviosStats({
    required this.deliveredUsd,
    required this.deliveredCup,
    required this.deliveredTotalUsdEquiv,
    required this.deliveryFeesUsdEquiv,
    required this.externalCommissionUsd,
    required this.remittancesCount,
    required this.missingProofCount,
  });

  final String deliveredUsd;
  final String deliveredCup;
  final String deliveredTotalUsdEquiv;
  final String deliveryFeesUsdEquiv;
  final String externalCommissionUsd;
  final int remittancesCount;
  final int missingProofCount;

  factory ForteEnviosStats.fromJson(Map<String, dynamic> json) {
    return ForteEnviosStats(
      deliveredUsd: (json['delivered_usd'] ?? '0.00').toString(),
      deliveredCup: (json['delivered_cup'] ?? '0.00').toString(),
      deliveredTotalUsdEquiv:
          (json['delivered_total_usd_equiv'] ?? '0.00').toString(),
      deliveryFeesUsdEquiv:
          (json['delivery_fees_usd_equiv'] ?? '0.00').toString(),
      externalCommissionUsd:
          (json['external_commission_usd'] ?? '0.00').toString(),
      remittancesCount: (json['remittances_count'] as num? ?? 0).toInt(),
      missingProofCount: (json['missing_proof_count'] as num? ?? 0).toInt(),
    );
  }
}

class TreasuryStats {
  const TreasuryStats({
    required this.fundingUsdEquiv,
    required this.swapsCount,
    required this.swapsVolumeUsdEquiv,
    required this.fxPnlUsd,
  });

  final String fundingUsdEquiv;
  final int swapsCount;
  final String swapsVolumeUsdEquiv;
  final String fxPnlUsd;

  factory TreasuryStats.fromJson(Map<String, dynamic> json) {
    return TreasuryStats(
      fundingUsdEquiv: (json['funding_usd_equiv'] ?? '0.00').toString(),
      swapsCount: (json['swaps_count'] as num? ?? 0).toInt(),
      swapsVolumeUsdEquiv:
          (json['swaps_volume_usd_equiv'] ?? '0.00').toString(),
      fxPnlUsd: (json['fx_pnl_usd'] ?? '0.00').toString(),
    );
  }
}

class PartnerEarningsStats {
  const PartnerEarningsStats({
    required this.bitrideCommissionUsdEquiv,
    required this.forteDeliveryFeesUsdEquiv,
    required this.totalUsdEquiv,
  });

  final String bitrideCommissionUsdEquiv;
  final String forteDeliveryFeesUsdEquiv;
  final String totalUsdEquiv;

  factory PartnerEarningsStats.fromJson(Map<String, dynamic> json) {
    return PartnerEarningsStats(
      bitrideCommissionUsdEquiv:
          (json['bitride_commission_usd_equiv'] ?? '0.00').toString(),
      forteDeliveryFeesUsdEquiv:
          (json['forte_delivery_fees_usd_equiv'] ?? '0.00').toString(),
      totalUsdEquiv: (json['total_usd_equiv'] ?? '0.00').toString(),
    );
  }
}

class StatsSummary {
  const StatsSummary({
    required this.from,
    required this.to,
    required this.referenceFxRate,
    required this.bitrideOperating,
    required this.bitrideCapital,
    required this.forteEnvios,
    required this.treasury,
    required this.partnerEarnings,
  });

  final DateTime from;
  final DateTime to;
  final String referenceFxRate;
  final BitrideOperatingStats bitrideOperating;
  final BitrideCapitalStats bitrideCapital;
  final ForteEnviosStats forteEnvios;
  final TreasuryStats treasury;
  final PartnerEarningsStats partnerEarnings;

  factory StatsSummary.fromJson(Map<String, dynamic> json) {
    return StatsSummary(
      from: DateTime.parse(json['from'] as String),
      to: DateTime.parse(json['to'] as String),
      referenceFxRate: (json['reference_fx_rate'] ?? '0.00').toString(),
      bitrideOperating: BitrideOperatingStats.fromJson(
        json['bitride_operating'] as Map<String, dynamic>,
      ),
      bitrideCapital: BitrideCapitalStats.fromJson(
        json['bitride_capital'] as Map<String, dynamic>,
      ),
      forteEnvios: ForteEnviosStats.fromJson(
        json['forte_envios'] as Map<String, dynamic>,
      ),
      treasury: TreasuryStats.fromJson(
        json['treasury'] as Map<String, dynamic>,
      ),
      partnerEarnings: PartnerEarningsStats.fromJson(
        json['partner_earnings'] as Map<String, dynamic>,
      ),
    );
  }
}

class TimeseriesPoint {
  const TimeseriesPoint({
    required this.periodStart,
    required this.bitrideIncomeUsd,
    required this.bitrideExpenseUsd,
    required this.forteVolumeUsd,
    required this.fundingUsd,
    required this.fxPnlUsd,
  });

  final DateTime periodStart;
  final String bitrideIncomeUsd;
  final String bitrideExpenseUsd;
  final String forteVolumeUsd;
  final String fundingUsd;
  final String fxPnlUsd;

  factory TimeseriesPoint.fromJson(Map<String, dynamic> json) {
    return TimeseriesPoint(
      periodStart: DateTime.parse(json['period_start'] as String),
      bitrideIncomeUsd: (json['bitride_income_usd'] ?? '0.00').toString(),
      bitrideExpenseUsd: (json['bitride_expense_usd'] ?? '0.00').toString(),
      forteVolumeUsd: (json['forte_volume_usd'] ?? '0.00').toString(),
      fundingUsd: (json['funding_usd'] ?? '0.00').toString(),
      fxPnlUsd: (json['fx_pnl_usd'] ?? '0.00').toString(),
    );
  }
}

class StatsTimeseriesResponse {
  const StatsTimeseriesResponse({
    required this.from,
    required this.to,
    required this.bucket,
    required this.points,
  });

  final DateTime from;
  final DateTime to;
  final String bucket;
  final List<TimeseriesPoint> points;

  factory StatsTimeseriesResponse.fromJson(Map<String, dynamic> json) {
    final rawPoints = json['points'] as List<dynamic>? ?? const [];
    return StatsTimeseriesResponse(
      from: DateTime.parse(json['from'] as String),
      to: DateTime.parse(json['to'] as String),
      bucket: (json['bucket'] ?? 'day').toString(),
      points: rawPoints
          .map((e) => TimeseriesPoint.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}
