import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../models/contact_models.dart';

/// Proveedor global con la lista de emisores frecuentes y sus destinatarios.
final clientsProvider = FutureProvider<List<ClientModel>>((ref) async {
  final dio = ref.watch(dioProvider);
  try {
    final resp = await dio.get<dynamic>('/api/clients');
    final data = resp.data;
    final List<dynamic> rawList;
    if (data is List<dynamic>) {
      rawList = data;
    } else if (data is Map<String, dynamic>) {
      rawList = (data['items'] ?? data['clients'] ?? const <dynamic>[])
          as List<dynamic>;
    } else {
      rawList = const [];
    }
    return rawList
        .whereType<Map<String, dynamic>>()
        .map(ClientModel.fromJson)
        .toList();
  } on DioException catch (e) {
    throw ApiException.fromDio(e);
  }
});

/// Caché autenticada en memoria para la foto de perfil de cada emisor.
final clientAvatarProvider = FutureProvider.family<Uint8List?, String>(
  (ref, clientId) => _fetchAvatarBytes(ref, '/api/clients/$clientId/avatar'),
);

/// Caché autenticada en memoria para la foto de perfil de cada destinatario.
final recipientAvatarProvider = FutureProvider.family<Uint8List?, String>(
  (ref, recipientId) =>
      _fetchAvatarBytes(ref, '/api/recipients/$recipientId/avatar'),
);

Future<Uint8List?> _fetchAvatarBytes(Ref ref, String path) async {
  final dio = ref.watch(dioProvider);
  try {
    final resp = await dio.get<List<int>>(
      path,
      options: Options(responseType: ResponseType.bytes),
    );
    final data = resp.data;
    if (data == null || data.isEmpty) return null;
    return Uint8List.fromList(data);
  } on DioException catch (e) {
    if (e.response?.statusCode == 404) return null;
    throw ApiException.fromDio(e);
  }
}

/// Operaciones CRUD de la Agenda de Emisores y Destinatarios contra `/api/clients`.
abstract final class ContactsApi {
  static Future<ClientModel> createClient(
    Dio dio, {
    required String name,
    String? phone,
    String? notes,
  }) async {
    final resp = await dio.post<Map<String, dynamic>>(
      '/api/clients',
      data: {
        'name': name.trim(),
        if (_clean(phone) != null) 'phone': _clean(phone),
        if (_clean(notes) != null) 'notes': _clean(notes),
      },
    );
    return ClientModel.fromJson(resp.data!);
  }

  static Future<ClientModel> updateClient(
    Dio dio,
    String clientId, {
    required String name,
    String? phone,
    String? notes,
  }) async {
    final resp = await dio.patch<Map<String, dynamic>>(
      '/api/clients/$clientId',
      data: {
        'name': name.trim(),
        'phone': _clean(phone),
        'notes': _clean(notes),
      },
    );
    return ClientModel.fromJson(resp.data!);
  }

  static Future<void> deleteClient(Dio dio, String clientId) async {
    await dio.delete<void>('/api/clients/$clientId');
  }

  static Future<void> uploadClientAvatar(
    Dio dio,
    String clientId,
    Uint8List bytes,
    String filename, {
    String? mimeType,
  }) async {
    await dio.post<void>(
      '/api/clients/$clientId/avatar',
      data: _buildAvatarFormData(bytes, filename, mimeType: mimeType),
    );
  }

  static Future<void> deleteClientAvatar(Dio dio, String clientId) async {
    await dio.delete<void>('/api/clients/$clientId/avatar');
  }

  static Future<RecipientModel> createRecipient(
    Dio dio,
    String clientId, {
    required String name,
    String? phone,
    String? idCard,
    String? municipality,
    String? address,
    String? notes,
  }) async {
    final resp = await dio.post<Map<String, dynamic>>(
      '/api/clients/$clientId/recipients',
      data: {
        'name': name.trim(),
        if (_clean(phone) != null) 'phone': _clean(phone),
        if (_clean(idCard) != null) 'id_card': _clean(idCard),
        if (_clean(municipality) != null) 'municipality': _clean(municipality),
        if (_clean(address) != null) 'address': _clean(address),
        if (_clean(notes) != null) 'notes': _clean(notes),
      },
    );
    return RecipientModel.fromJson(resp.data!);
  }

  static Future<RecipientModel> updateRecipient(
    Dio dio, {
    required String clientId,
    required String recipientId,
    required String name,
    String? phone,
    String? idCard,
    String? municipality,
    String? address,
    String? notes,
  }) async {
    final payload = <String, dynamic>{
      'name': name.trim(),
      'phone': _clean(phone),
      'id_card': _clean(idCard),
      'municipality': _clean(municipality),
      'address': _clean(address),
      'notes': _clean(notes),
    };
    try {
      final resp = await dio.patch<Map<String, dynamic>>(
        '/api/clients/$clientId/recipients/$recipientId',
        data: payload,
      );
      return RecipientModel.fromJson(resp.data!);
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 404 || code == 405) {
        final resp = await dio.patch<Map<String, dynamic>>(
          '/api/recipients/$recipientId',
          data: payload,
        );
        return RecipientModel.fromJson(resp.data!);
      }
      rethrow;
    }
  }

  static Future<void> deleteRecipient(
    Dio dio, {
    required String clientId,
    required String recipientId,
  }) async {
    try {
      await dio.delete<void>('/api/clients/$clientId/recipients/$recipientId');
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 404 || code == 405) {
        await dio.delete<void>('/api/recipients/$recipientId');
        return;
      }
      rethrow;
    }
  }

  static Future<void> uploadRecipientAvatar(
    Dio dio,
    String recipientId,
    Uint8List bytes,
    String filename, {
    String? mimeType,
  }) async {
    await dio.post<void>(
      '/api/recipients/$recipientId/avatar',
      data: _buildAvatarFormData(bytes, filename, mimeType: mimeType),
    );
  }

  static Future<void> deleteRecipientAvatar(
    Dio dio,
    String recipientId,
  ) async {
    await dio.delete<void>('/api/recipients/$recipientId/avatar');
  }

  static FormData _buildAvatarFormData(
    Uint8List bytes,
    String filename, {
    String? mimeType,
  }) {
    final safeName = filename.trim().isEmpty ? 'avatar.jpg' : filename.trim();
    return FormData.fromMap({
      'file': MultipartFile.fromBytes(
        bytes,
        filename: safeName,
        contentType: _inferAvatarContentType(safeName, mimeType),
      ),
    });
  }

  static DioMediaType _inferAvatarContentType(
    String filename,
    String? mimeType,
  ) {
    if (mimeType != null && mimeType.trim().isNotEmpty) {
      return DioMediaType.parse(mimeType.trim());
    }
    final lower = filename.toLowerCase();
    if (lower.endsWith('.png')) return DioMediaType.parse('image/png');
    if (lower.endsWith('.webp')) return DioMediaType.parse('image/webp');
    if (lower.endsWith('.gif')) return DioMediaType.parse('image/gif');
    return DioMediaType.parse('image/jpeg');
  }

  static String? _clean(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
