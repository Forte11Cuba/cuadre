import 'package:flutter/material.dart';

import 'theme.dart';

/// Mapeos 100% en español para códigos internos del backend, más colores e íconos.
abstract final class LabelsEs {
  static String opTypeLabel(String opType) {
    return switch (opType) {
      'remittance' => 'Remesa',
      'partner_delivery_fee' => 'Mensajería',
      'funding' => 'Depósito',
      'moto_rental_mn' => 'Renta Semanal',
      'partner_commission' => 'Pago % Admin. de negocio',
      'moto_rental_foreign' => 'Alquiler Extranjeros',
      'security_deposit' => 'Depósito de Garantía',
      'deposit_refund' => 'Devolución de Garantía',
      'damage_charge' => 'Cobro de Seguro / Daños',
      'swap' => 'Cambio',
      'maintenance' => 'Mantenimiento / Gasto',
      'investment' => 'Inversión',
      'moto_purchase' => 'Compra de Moto',
      'moto_sale' => 'Venta de Moto',
      'generic_income' => 'Ingreso Genérico',
      'generic_expense' => 'Egreso Genérico',
      'adjustment' => 'Reverso / Ajuste',
      _ => 'Operación',
    };
  }

  static String opStatusLabel(String status) {
    return switch (status) {
      'pending' => 'Pendiente',
      'held' => 'Retenido',
      'completed' => 'Completada',
      'cancelled' => 'Cancelada',
      _ => 'Desconocido',
    };
  }

  static String businessUnitLabel(String unit) {
    return switch (unit) {
      'bitride' => 'Bitride',
      'forte_envios' => 'Forte Envíos',
      'treasury' => 'Depósitos y Cambios',
      'general' => 'General',
      _ => 'General',
    };
  }

  static String accountCodeLabel(String code) {
    return switch (code) {
      'usd_cash' => 'USD Efectivo',
      'usd_clasica' => 'USD Tarjeta Clásica',
      'cup_cash' => 'CUP Efectivo',
      'cup_card' => 'CUP Tarjeta',
      _ => code,
    };
  }

  static String accountCurrency(String code) {
    return switch (code) {
      'usd_cash' || 'usd_clasica' => 'USD',
      'cup_cash' || 'cup_card' => 'CUP',
      _ => 'USD',
    };
  }

  static String userRoleLabel(String role) {
    return switch (role) {
      'admin' => 'Propietario',
      'partner' => 'Admin. de negocio',
      _ => 'Usuario',
    };
  }

  static String auditEventLabel(String eventType) {
    return switch (eventType) {
      'created' => 'Creada',
      'moved_to_held' => 'Pasó a retenido',
      'confirmed' => 'Confirmada',
      'settled' => 'Liquidada',
      'reviewed' => 'Revisada',
      'cancelled' => 'Cancelada',
      'reversed' => 'Reversada',
      'attachment_added' => 'Comprobante adjunto',
      'comment_added' => 'Comentario agregado',
      _ => 'Evento',
    };
  }

  static String legKindLabel(String legKind) {
    return switch (legKind) {
      'principal' => 'Principal',
      'swap_out' => 'Salida de cambio',
      'swap_in' => 'Entrada de cambio',
      'custody' => 'Custodia',
      'revenue_recognition' => 'Reconocimiento de ingreso',
      'adjustment' => 'Ajuste',
      _ => 'Movimiento',
    };
  }

  static Color businessUnitColor(String unit) {
    return switch (unit) {
      'bitride' => AppColors.bitride,
      'forte_envios' => AppColors.forteEnvios,
      'treasury' => AppColors.treasury,
      'general' => AppColors.general,
      _ => AppColors.general,
    };
  }

  static IconData businessUnitIcon(String unit) {
    return switch (unit) {
      'bitride' => Icons.two_wheeler_rounded,
      'forte_envios' => Icons.local_shipping_rounded,
      'treasury' => Icons.account_balance_wallet_rounded,
      'general' => Icons.receipt_long_rounded,
      _ => Icons.receipt_long_rounded,
    };
  }

  static Color opStatusColor(String status) {
    return switch (status) {
      'pending' => AppColors.warning,
      'held' => AppColors.warning,
      'completed' => AppColors.income,
      'cancelled' => AppColors.danger,
      _ => AppColors.general,
    };
  }

  static IconData opStatusIcon(String status) {
    return switch (status) {
      'pending' => Icons.schedule_rounded,
      'held' => Icons.lock_clock_rounded,
      'completed' => Icons.check_circle_rounded,
      'cancelled' => Icons.cancel_rounded,
      _ => Icons.help_outline_rounded,
    };
  }

  static IconData opTypeIcon(String opType) {
    return switch (opType) {
      'remittance' => Icons.send_to_mobile_rounded,
      'partner_delivery_fee' => Icons.delivery_dining_rounded,
      'funding' => Icons.south_west_rounded,
      'moto_rental_mn' => Icons.two_wheeler_rounded,
      'partner_commission' => Icons.percent_rounded,
      'moto_rental_foreign' => Icons.luggage_rounded,
      'security_deposit' => Icons.shield_rounded,
      'deposit_refund' => Icons.assignment_return_rounded,
      'damage_charge' => Icons.build_circle_rounded,
      'swap' => Icons.swap_horiz_rounded,
      'maintenance' => Icons.handyman_rounded,
      'investment' => Icons.trending_up_rounded,
      'moto_purchase' => Icons.add_shopping_cart_rounded,
      'moto_sale' => Icons.sell_rounded,
      'generic_income' => Icons.arrow_downward_rounded,
      'generic_expense' => Icons.arrow_upward_rounded,
      'adjustment' => Icons.tune_rounded,
      _ => Icons.receipt_long_rounded,
    };
  }

  static IconData accountIcon(String code) {
    return switch (code) {
      'usd_cash' => Icons.payments_rounded,
      'usd_clasica' => Icons.credit_card_rounded,
      'cup_cash' => Icons.attach_money_rounded,
      'cup_card' => Icons.account_balance_rounded,
      _ => Icons.account_balance_wallet_rounded,
    };
  }

  static Color accountColor(String code) {
    return switch (code) {
      'usd_cash' => AppColors.income,
      'usd_clasica' => AppColors.forteEnvios,
      'cup_cash' => AppColors.bitride,
      'cup_card' => AppColors.treasury,
      _ => AppColors.general,
    };
  }
}
