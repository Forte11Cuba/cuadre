import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../models/account_models.dart';

/// Proveedor con los saldos actuales de las 4 cajas, tasa de referencia y totales en USD.
final balancesProvider = FutureProvider<BalancesResponse>((ref) async {
  final dio = ref.watch(dioProvider);
  try {
    final resp = await dio.get<Map<String, dynamic>>('/api/accounts/balances');
    final data = resp.data;
    if (data == null) {
      throw const ApiException(
        message: 'El servidor devolvió una respuesta vacía al consultar los saldos.',
      );
    }
    return BalancesResponse.fromJson(data);
  } on DioException catch (e) {
    throw ApiException.fromDio(e);
  }
});

/// Proveedor con los municipios activos de La Habana y su tarifa base de mensajería.
final deliveryZonesProvider = FutureProvider<List<DeliveryZone>>((ref) async {
  final dio = ref.watch(dioProvider);
  try {
    final resp = await dio.get<List<dynamic>>('/api/delivery-zones');
    final data = resp.data ?? const [];
    return data
        .map((item) => DeliveryZone.fromJson(item as Map<String, dynamic>))
        .where((zone) => zone.isActive)
        .toList();
  } on DioException catch (e) {
    throw ApiException.fromDio(e);
  }
});

/// Fuerza la actualización de la tasa de cambio en el servidor e invalida [balancesProvider].
Future<FxRateInfo> refreshFxRate(WidgetRef ref) async {
  final dio = ref.read(dioProvider);
  try {
    final resp = await dio.post<Map<String, dynamic>>('/api/fx/refresh');
    final data = resp.data;
    if (data == null) {
      throw const ApiException(
        message: 'El servidor devolvió una respuesta vacía al actualizar la tasa.',
      );
    }
    final fx = FxRateInfo.fromJson(data);
    ref.invalidate(balancesProvider);
    return fx;
  } on DioException catch (e) {
    throw ApiException.fromDio(e);
  }
}
