import 'package:intl/intl.dart';

const List<String> _monthsEs = [
  'ene',
  'feb',
  'mar',
  'abr',
  'may',
  'jun',
  'jul',
  'ago',
  'sep',
  'oct',
  'nov',
  'dic',
];

final NumberFormat _usdFormatter = NumberFormat('#,##0.00', 'en_US');
final NumberFormat _cupIntFormatter = NumberFormat('#,##0', 'en_US');
final NumberFormat _cupDecFormatter = NumberFormat('#,##0.00', 'en_US');

/// Parsea una cadena decimal proveniente del backend o de un campo de entrada.
/// Devuelve `0.0` si es nula o inválida.
double parseDecimal(String? s) {
  return tryParseDecimal(s) ?? 0.0;
}

/// Intenta parsear una cadena decimal; devuelve `null` si está vacía o es inválida.
double? tryParseDecimal(String? s) {
  if (s == null) return null;
  final cleaned = s.trim().replaceAll(',', '');
  if (cleaned.isEmpty) return null;
  return double.tryParse(cleaned);
}

/// Formatea un monto decimal en USD (`$1,250.00 USD`) o CUP (`49,000 CUP`).
String formatMoney(
  String amount,
  String currency, {
  bool showPlusSign = false,
}) {
  final value = parseDecimal(amount);
  final isNegative = value < 0;
  final absValue = value.abs();
  final sign = isNegative ? '-' : (showPlusSign && value > 0 ? '+' : '');
  final normalizedCurrency = currency.trim().toUpperCase();

  if (normalizedCurrency == 'CUP') {
    final rounded = absValue.roundToDouble();
    final hasCents = (absValue - rounded).abs() >= 0.005;
    final formatted = hasCents
        ? _cupDecFormatter.format(absValue)
        : _cupIntFormatter.format(rounded);
    return '$sign$formatted CUP';
  }

  final formatted = _usdFormatter.format(absValue);
  return '$sign\$$formatted $normalizedCurrency';
}

/// Formatea fecha y hora en zona local con meses en español (`14 dic 2026, 18:05`).
String formatDateTimeEs(DateTime dt) {
  final local = dt.toLocal();
  final month = _monthsEs[local.month - 1];
  final hour = local.hour.toString().padLeft(2, '0');
  final minute = local.minute.toString().padLeft(2, '0');
  return '${local.day} $month ${local.year}, $hour:$minute';
}

/// Formatea solo fecha en español (`14 dic 2026`).
String formatDateEs(DateTime dt) {
  final local = dt.toLocal();
  final month = _monthsEs[local.month - 1];
  return '${local.day} $month ${local.year}';
}

/// Formatea una marca de tiempo relativa en español (`Hace 5 min`, `Ayer`, etc.).
String formatRelativeTimeEs(DateTime dt) {
  final diff = DateTime.now().difference(dt.toLocal());
  if (diff.inSeconds < 60) return 'Ahora mismo';
  if (diff.inMinutes < 60) return 'Hace ${diff.inMinutes} min';
  if (diff.inHours < 24) return 'Hace ${diff.inHours} h';
  if (diff.inDays == 1) return 'Ayer';
  if (diff.inDays < 7) return 'Hace ${diff.inDays} días';
  return formatDateEs(dt);
}
