import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/auth_models.dart';
import 'kv_storage.dart';

/// Configuración de URL base del backend Rust.
abstract final class ApiConfig {
  static const String baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://127.0.0.1:8080',
  );

  static String get normalizedBaseUrl =>
      baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;
}

/// Almacenamiento seguro de credenciales y metadatos de sesión.
/// En Android usa FlutterSecureStorage encriptado; en Web usa localStorage instantáneo.
class TokenStorage {
  TokenStorage([PlatformKvStorage? storage])
      : _storage = storage ?? PlatformKvStorage();

  final PlatformKvStorage _storage;

  static const _accessTokenKey = 'cuadre_access_token';
  static const _refreshTokenKey = 'cuadre_refresh_token';
  static const _userJsonKey = 'cuadre_user_json';
  static const _fcmTokenKey = 'cuadre_fcm_token';

  String? _memAccess;
  String? _memRefresh;
  String? _memUserJson;
  String? _memFcm;

  Future<String?> _safeRead(String key) => _storage.read(key);

  Future<void> _safeWrite(String key, String value) => _storage.write(key, value);

  Future<void> _safeDelete(String key) => _storage.delete(key);

  Future<void> saveSession({
    required String accessToken,
    required String refreshToken,
    required UserModel user,
  }) async {
    final encodedUser = jsonEncode(user.toJson());
    _memAccess = accessToken;
    _memRefresh = refreshToken;
    _memUserJson = encodedUser;

    await Future.wait([
      _safeWrite(_accessTokenKey, accessToken),
      _safeWrite(_refreshTokenKey, refreshToken),
      _safeWrite(_userJsonKey, encodedUser),
    ]);
  }

  Future<String?> getAccessToken() async {
    if (_memAccess != null) return _memAccess;
    final stored = await _safeRead(_accessTokenKey);
    if (stored != null) _memAccess = stored;
    return _memAccess;
  }

  Future<String?> getRefreshToken() async {
    if (_memRefresh != null) return _memRefresh;
    final stored = await _safeRead(_refreshTokenKey);
    if (stored != null) _memRefresh = stored;
    return _memRefresh;
  }

  Future<UserModel?> getSavedUser() async {
    var raw = _memUserJson;
    if (raw == null) {
      raw = await _safeRead(_userJsonKey);
      if (raw != null) _memUserJson = raw;
    }
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return UserModel.fromJson(map);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveFcmToken(String token) async {
    _memFcm = token;
    await _safeWrite(_fcmTokenKey, token);
  }

  Future<String?> getFcmToken() async {
    if (_memFcm != null) return _memFcm;
    final stored = await _safeRead(_fcmTokenKey);
    if (stored != null) _memFcm = stored;
    return _memFcm;
  }

  Future<void> clearSession() async {
    _memAccess = null;
    _memRefresh = null;
    _memUserJson = null;

    await Future.wait([
      _safeDelete(_accessTokenKey),
      _safeDelete(_refreshTokenKey),
      _safeDelete(_userJsonKey),
    ]);
  }
}

/// Excepción HTTP estructurada con mensajes amigables en español.
class ApiException implements Exception {
  const ApiException({
    required this.message,
    this.statusCode,
    this.code,
  });

  final String message;
  final int? statusCode;
  final String? code;

  factory ApiException.fromDio(DioException error) {
    if (error.error is ApiException) {
      return error.error! as ApiException;
    }

    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return const ApiException(
          message:
              'Tiempo de espera agotado al conectar con el servidor. Intenta nuevamente.',
          code: 'TIMEOUT',
        );
      case DioExceptionType.connectionError:
        return const ApiException(
          message:
              'No hay conexión con el servidor. Verifica tu señal o datos móviles.',
          code: 'CONNECTION_ERROR',
        );
      case DioExceptionType.cancel:
        return const ApiException(
          message: 'La solicitud fue cancelada.',
          code: 'CANCELLED',
        );
      case DioExceptionType.badCertificate:
        return const ApiException(
          message: 'Certificado de seguridad del servidor no válido.',
          code: 'BAD_CERTIFICATE',
        );
      case DioExceptionType.badResponse:
      case DioExceptionType.unknown:
      default:
        final resp = error.response;
        final status = resp?.statusCode;
        final data = resp?.data;

        if (data is Map<String, dynamic>) {
          final errObj = data['error'];
          if (errObj is Map<String, dynamic>) {
            final msg = errObj['message']?.toString();
            final code = errObj['code']?.toString();
            if (msg != null && msg.trim().isNotEmpty) {
              return ApiException(
                message: msg,
                statusCode: status,
                code: code,
              );
            }
          }
        }

        return ApiException(
          message: _defaultSpanishStatusMessage(status),
          statusCode: status,
          code: 'HTTP_${status ?? 'ERROR'}',
        );
    }
  }

  static String _defaultSpanishStatusMessage(int? status) {
    return switch (status) {
      400 => 'Los datos enviados no son válidos.',
      401 => 'Tu sesión ha expirado. Inicia sesión nuevamente.',
      403 => 'No tienes permisos para realizar esta acción.',
      404 => 'El recurso solicitado no fue encontrado.',
      409 => 'La operación no puede procesarse en su estado actual.',
      413 => 'El archivo supera el tamaño máximo permitido de 20 MB.',
      422 => 'No se pudo procesar la información enviada.',
      502 || 503 || 504 =>
        'El servidor no está disponible temporalmente. Intenta en unos segundos.',
      _ => 'Ocurrió un error inesperado al comunicarse con el servidor.',
    };
  }

  @override
  String toString() => message;
}

/// Cliente HTTP central con inyección automática de Bearer y auto-refresh en 401.
class ApiClient {
  ApiClient({
    required TokenStorage tokenStorage,
    void Function()? onSessionExpired,
  })  : _tokenStorage = tokenStorage,
        _onSessionExpired = onSessionExpired {
    final baseOptions = BaseOptions(
      baseUrl: ApiConfig.normalizedBaseUrl,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 25),
      sendTimeout: kIsWeb ? null : const Duration(seconds: 25),
      headers: const {
        'Accept': 'application/json',
      },
    );

    _dio = Dio(baseOptions);
    _refreshDio = Dio(baseOptions);

    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: _handleRequest,
        onError: _handleError,
      ),
    );
  }

  final TokenStorage _tokenStorage;
  void Function()? _onSessionExpired;
  late final Dio _dio;
  late final Dio _refreshDio;
  Completer<bool>? _refreshCompleter;

  Dio get dio => _dio;

  void setOnSessionExpired(void Function()? callback) {
    _onSessionExpired = callback;
  }

  Future<void> _handleRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final path = options.path;
    final skipAuth = path == '/api/auth/login' || path == '/api/auth/refresh';
    if (!skipAuth) {
      final token = await _tokenStorage.getAccessToken();
      if (token != null && token.isNotEmpty) {
        options.headers['Authorization'] = 'Bearer $token';
      }
    }
    handler.next(options);
  }

  Future<void> _handleError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final statusCode = err.response?.statusCode;
    final options = err.requestOptions;
    final path = options.path;

    final isAuthEndpoint = path == '/api/auth/login' ||
        path == '/api/auth/refresh' ||
        path == '/api/auth/logout';
    final alreadyRetried = options.extra['_retried'] == true;

    if (statusCode == 401 && !isAuthEndpoint && !alreadyRetried) {
      final refreshed = await refreshSessionToken();
      if (refreshed) {
        final newAccess = await _tokenStorage.getAccessToken();
        if (newAccess != null && newAccess.isNotEmpty) {
          options.headers['Authorization'] = 'Bearer $newAccess';
          options.extra['_retried'] = true;
          try {
            final retryResponse = await _dio.fetch<dynamic>(options);
            return handler.resolve(retryResponse);
          } on DioException catch (retryErr) {
            return handler.next(retryErr);
          }
        }
      }

      await _tokenStorage.clearSession();
      _onSessionExpired?.call();
    }

    handler.next(err);
  }

  /// Refresca el token de sesión evitando llamadas concurrentes duplicadas.
  Future<bool> refreshSessionToken() async {
    if (_refreshCompleter != null) {
      return _refreshCompleter!.future;
    }

    final completer = Completer<bool>();
    _refreshCompleter = completer;

    try {
      final refreshToken = await _tokenStorage.getRefreshToken();
      if (refreshToken == null || refreshToken.isEmpty) {
        completer.complete(false);
        return false;
      }

      final resp = await _refreshDio.post<Map<String, dynamic>>(
        '/api/auth/refresh',
        data: {'refresh_token': refreshToken},
      );

      final data = resp.data;
      if (data == null) {
        completer.complete(false);
        return false;
      }

      final authResp = AuthResponse.fromJson(data);
      await _tokenStorage.saveSession(
        accessToken: authResp.accessToken,
        refreshToken: authResp.refreshToken,
        user: authResp.user,
      );

      completer.complete(true);
      return true;
    } catch (_) {
      completer.complete(false);
      return false;
    } finally {
      _refreshCompleter = null;
    }
  }
}

final tokenStorageProvider = Provider<TokenStorage>((ref) {
  return TokenStorage();
});

final apiClientProvider = Provider<ApiClient>((ref) {
  final storage = ref.watch(tokenStorageProvider);
  return ApiClient(tokenStorage: storage);
});

final dioProvider = Provider<Dio>((ref) {
  return ref.watch(apiClientProvider).dio;
});
