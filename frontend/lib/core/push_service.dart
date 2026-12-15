import 'dart:async';

import 'package:dio/dio.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../models/auth_models.dart';
import '../models/notification_models.dart';
import 'api_client.dart';

const String _androidChannelId = 'contabilidad_alerts';
const String _androidChannelName = 'Alertas de Contabilidad';
const String _androidChannelDesc =
    'Notificaciones de remesas, fondeos, revisiones y movimientos.';

/// Handler en segundo plano de Silent FCM (estilo Mostro: payload vacío -> consulta backend).
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  if (kIsWeb) return;

  WidgetsFlutterBinding.ensureInitialized();

  try {
    await Firebase.initializeApp();
  } catch (_) {
    // En desarrollo sin google-services.json, salir limpiamente.
  }

  final storage = TokenStorage();
  String? accessToken = await storage.getAccessToken();
  if (accessToken == null || accessToken.isEmpty) return;

  final dio = Dio(
    BaseOptions(
      baseUrl: ApiConfig.normalizedBaseUrl,
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 12),
      headers: const {'Accept': 'application/json'},
    ),
  );

  Response<Map<String, dynamic>>? response;
  try {
    response = await dio.get<Map<String, dynamic>>(
      '/api/notifications',
      queryParameters: const {'unread_only': true, 'limit': 10},
      options: Options(headers: {'Authorization': 'Bearer $accessToken'}),
    );
  } on DioException catch (err) {
    if (err.response?.statusCode == 401) {
      final refreshToken = await storage.getRefreshToken();
      if (refreshToken == null || refreshToken.isEmpty) return;

      try {
        final refreshResp = await dio.post<Map<String, dynamic>>(
          '/api/auth/refresh',
          data: {'refresh_token': refreshToken},
        );
        final refreshData = refreshResp.data;
        if (refreshData == null) return;

        final authResp = AuthResponse.fromJson(refreshData);
        await storage.saveSession(
          accessToken: authResp.accessToken,
          refreshToken: authResp.refreshToken,
          user: authResp.user,
        );
        accessToken = authResp.accessToken;

        response = await dio.get<Map<String, dynamic>>(
          '/api/notifications',
          queryParameters: const {'unread_only': true, 'limit': 10},
          options: Options(headers: {'Authorization': 'Bearer $accessToken'}),
        );
      } catch (_) {
        return;
      }
    } else {
      return;
    }
  } catch (_) {
    return;
  }

  final body = response.data;
  if (body == null) return;

  final list = NotificationListResponse.fromJson(body);
  if (list.items.isEmpty) return;

  final targetId = message.data['notification_id']?.toString();
  final NotificationItem item = list.items.firstWhere(
    (n) => targetId != null && n.id == targetId,
    orElse: () => list.items.first,
  );

  final localNotifications = FlutterLocalNotificationsPlugin();
  const initSettings = InitializationSettings(
    android: AndroidInitializationSettings('@mipmap/ic_launcher'),
  );
  await localNotifications.initialize(initSettings);

  final androidPlugin =
      localNotifications.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
  await androidPlugin?.createNotificationChannel(
    const AndroidNotificationChannel(
      _androidChannelId,
      _androidChannelName,
      description: _androidChannelDesc,
      importance: Importance.high,
    ),
  );

  await localNotifications.show(
    item.id.hashCode,
    item.title,
    item.body,
    const NotificationDetails(
      android: AndroidNotificationDetails(
        _androidChannelId,
        _androidChannelName,
        channelDescription: _androidChannelDesc,
        importance: Importance.high,
        priority: Priority.high,
      ),
    ),
    payload: item.operationId,
  );
}

/// Servicio de notificaciones push silenciosas (Android) y alertas locales.
abstract final class PushService {
  static bool _firebaseReady = false;
  static bool _initialized = false;
  static final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  /// Inicializa notificaciones locales y Silent FCM si la plataforma lo soporta.
  /// En Web o sin configuración Firebase en desarrollo hace no-op sin lanzar excepción.
  static Future<void> initPushService({
    void Function(String? operationId)? onNotificationTap,
    Future<void> Function(String token)? onTokenRefresh,
  }) async {
    if (kIsWeb || _initialized) return;
    _initialized = true;

    try {
      const initSettings = InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      );

      await _localNotifications.initialize(
        initSettings,
        onDidReceiveNotificationResponse: (details) {
          onNotificationTap?.call(details.payload);
        },
      );

      final androidPlugin =
          _localNotifications.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _androidChannelId,
          _androidChannelName,
          description: _androidChannelDesc,
          importance: Importance.high,
        ),
      );
      await androidPlugin?.requestNotificationsPermission();
    } catch (_) {
      // Ignorar si la plataforma no soporta notificaciones locales.
    }

    try {
      await Firebase.initializeApp();
      _firebaseReady = true;
    } catch (_) {
      _firebaseReady = false;
      return;
    }

    try {
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
      await FirebaseMessaging.instance.requestPermission();

      FirebaseMessaging.onMessageOpenedApp.listen((message) {
        final opId = message.data['operation_id']?.toString();
        onNotificationTap?.call(opId);
      });

      final initialMsg = await FirebaseMessaging.instance.getInitialMessage();
      if (initialMsg != null) {
        final opId = initialMsg.data['operation_id']?.toString();
        onNotificationTap?.call(opId);
      }

      if (onTokenRefresh != null) {
        FirebaseMessaging.instance.onTokenRefresh.listen((token) {
          unawaited(onTokenRefresh(token));
        });
      }
    } catch (_) {
      // No interrumpir el arranque de la app si FCM falla.
    }
  }

  /// Obtiene el token FCM actual en Android; devuelve `null` en Web o si no hay Firebase.
  static Future<String?> getFcmToken() async {
    if (kIsWeb || !_firebaseReady) return null;
    try {
      return await FirebaseMessaging.instance.getToken();
    } catch (_) {
      return null;
    }
  }
}
