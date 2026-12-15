import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/push_service.dart';
import '../../core/sse_client.dart';
import '../../models/auth_models.dart';

enum AuthStatus { unknown, authenticated, unauthenticated }

class AuthState {
  const AuthState({
    required this.status,
    this.user,
    this.isLoading = false,
    this.errorMessage,
  });

  final AuthStatus status;
  final UserModel? user;
  final bool isLoading;
  final String? errorMessage;

  AuthState copyWith({
    AuthStatus? status,
    UserModel? user,
    bool clearUser = false,
    bool? isLoading,
    String? errorMessage,
    bool clearError = false,
  }) {
    return AuthState(
      status: status ?? this.status,
      user: clearUser ? null : (user ?? this.user),
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class AuthNotifier extends StateNotifier<AuthState> {
  AuthNotifier({
    required ApiClient apiClient,
    required TokenStorage storage,
    required SseClient sseClient,
  })  : _apiClient = apiClient,
        _storage = storage,
        _sseClient = sseClient,
        super(const AuthState(status: AuthStatus.unknown)) {
    _apiClient.setOnSessionExpired(forceLoggedOut);
  }

  final ApiClient _apiClient;
  final TokenStorage _storage;
  final SseClient _sseClient;

  Future<void> checkSession() async {
    try {
      final accessToken = await _storage.getAccessToken();
      final refreshToken = await _storage.getRefreshToken();
      final savedUser = await _storage.getSavedUser();

      if ((accessToken == null || accessToken.isEmpty) &&
          (refreshToken == null || refreshToken.isEmpty)) {
        state = const AuthState(status: AuthStatus.unauthenticated);
        return;
      }

      try {
        final resp = await _apiClient.dio
            .get<Map<String, dynamic>>('/api/auth/me')
            .timeout(const Duration(seconds: 6));
        final data = resp.data;
        if (data == null) {
          await _storage.clearSession();
          state = const AuthState(status: AuthStatus.unauthenticated);
          return;
        }
        final user = UserModel.fromJson(data);
        state = AuthState(status: AuthStatus.authenticated, user: user);
        _sseClient.start();
        unawaited(registerDeviceTokenIfAvailable());
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403 || savedUser == null) {
          await _storage.clearSession();
          state = const AuthState(status: AuthStatus.unauthenticated);
        } else {
          // Sin conexión al abrir la app: conserva la sesión local hasta reconectar.
          state = AuthState(status: AuthStatus.authenticated, user: savedUser);
          _sseClient.start();
        }
      } catch (_) {
        if (savedUser != null) {
          state = AuthState(status: AuthStatus.authenticated, user: savedUser);
          _sseClient.start();
        } else {
          await _storage.clearSession();
          state = const AuthState(status: AuthStatus.unauthenticated);
        }
      }
    } finally {
      if (state.status == AuthStatus.unknown) {
        state = const AuthState(status: AuthStatus.unauthenticated);
      }
    }
  }

  Future<bool> login({
    required String username,
    required String password,
  }) async {
    state = state.copyWith(isLoading: true, clearError: true);

    try {
      final resp = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/auth/login',
        data: {
          'username': username.trim(),
          'password': password,
          'device_label': kIsWeb ? 'Navegador Web' : 'Android APK',
        },
      );

      final data = resp.data;
      if (data == null) {
        state = state.copyWith(
          isLoading: false,
          errorMessage: 'Respuesta vacía del servidor.',
        );
        return false;
      }

      final auth = AuthResponse.fromJson(data);
      await _storage.saveSession(
        accessToken: auth.accessToken,
        refreshToken: auth.refreshToken,
        user: auth.user,
      );

      state = AuthState(
        status: AuthStatus.authenticated,
        user: auth.user,
        isLoading: false,
      );

      _sseClient.start();
      unawaited(registerDeviceTokenIfAvailable());
      return true;
    } on DioException catch (e) {
      final apiErr = ApiException.fromDio(e);
      state = state.copyWith(
        isLoading: false,
        errorMessage: apiErr.message,
      );
      return false;
    } catch (_) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: 'No se pudo iniciar sesión. Intenta nuevamente.',
      );
      return false;
    }
  }

  Future<void> registerDeviceTokenIfAvailable() async {
    if (kIsWeb || state.status != AuthStatus.authenticated) return;
    final token = await PushService.getFcmToken();
    if (token == null || token.isEmpty) return;
    await registerProvidedFcmToken(token);
  }

  Future<void> registerProvidedFcmToken(String fcmToken) async {
    if (kIsWeb ||
        fcmToken.trim().isEmpty ||
        state.status != AuthStatus.authenticated) {
      return;
    }
    try {
      await _storage.saveFcmToken(fcmToken);
      await _apiClient.dio.post<dynamic>(
        '/api/devices/token',
        data: {
          'platform': 'android',
          'fcm_token': fcmToken,
        },
      );
    } catch (_) {
      // Registro de token FCM es mejor esfuerzo; no bloquea el flujo principal.
    }
  }

  Future<void> logout() async {
    final refreshToken = await _storage.getRefreshToken();
    final fcmToken = await _storage.getFcmToken();

    _sseClient.stop();

    try {
      await _apiClient.dio.post<dynamic>(
        '/api/auth/logout',
        data: {
          if (refreshToken != null && refreshToken.isNotEmpty)
            'refresh_token': refreshToken,
          if (fcmToken != null && fcmToken.isNotEmpty) 'fcm_token': fcmToken,
        },
      );
    } catch (_) {
      // Ignorar errores de red al cerrar sesión localmente.
    }

    await _storage.clearSession();
    state = const AuthState(status: AuthStatus.unauthenticated);
  }

  void forceLoggedOut() {
    _sseClient.stop();
    state = const AuthState(
      status: AuthStatus.unauthenticated,
      errorMessage: 'Tu sesión expiró. Inicia sesión nuevamente.',
    );
  }

  void clearError() {
    state = state.copyWith(clearError: true);
  }
}

final authProvider = StateNotifierProvider<AuthNotifier, AuthState>((ref) {
  return AuthNotifier(
    apiClient: ref.watch(apiClientProvider),
    storage: ref.watch(tokenStorageProvider),
    sseClient: ref.watch(sseClientProvider),
  );
});
