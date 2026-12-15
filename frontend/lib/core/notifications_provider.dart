import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/notification_models.dart';
import '../models/operation_models.dart';
import 'api_client.dart';
import 'sse_client.dart';

class NotificationsState {
  const NotificationsState({
    this.items = const [],
    this.unreadCount = 0,
    this.isLoading = false,
    this.errorMessage,
  });

  final List<NotificationItem> items;
  final int unreadCount;
  final bool isLoading;
  final String? errorMessage;

  NotificationsState copyWith({
    List<NotificationItem>? items,
    int? unreadCount,
    bool? isLoading,
    String? errorMessage,
    bool clearError = false,
  }) {
    return NotificationsState(
      items: items ?? this.items,
      unreadCount: unreadCount ?? this.unreadCount,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class NotificationsNotifier extends StateNotifier<NotificationsState> {
  NotificationsNotifier(this._dio) : super(const NotificationsState());

  final Dio _dio;

  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        '/api/notifications',
        queryParameters: const {'limit': 50},
      );
      final data = resp.data;
      if (data == null) {
        state = state.copyWith(isLoading: false);
        return;
      }
      final list = NotificationListResponse.fromJson(data);
      state = NotificationsState(
        items: list.items,
        unreadCount: list.unreadCount,
        isLoading: false,
      );
    } on DioException catch (e) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: ApiException.fromDio(e).message,
      );
    } catch (_) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: 'No se pudieron cargar las notificaciones.',
      );
    }
  }

  Future<void> markRead(String notificationId) async {
    try {
      await _dio.post<dynamic>('/api/notifications/$notificationId/read');
      final now = DateTime.now().toUtc();
      var unread = state.unreadCount;
      final updatedItems = state.items.map((item) {
        if (item.id == notificationId && !item.isRead) {
          unread = (unread - 1).clamp(0, 999999);
          return item.copyWith(readAt: now);
        }
        return item;
      }).toList();

      state = state.copyWith(items: updatedItems, unreadCount: unread);
    } catch (_) {
      // Silencioso si ya estaba leída o falla momentáneamente.
    }
  }

  Future<void> markAllRead() async {
    try {
      await _dio.post<dynamic>('/api/notifications/read-all');
      final now = DateTime.now().toUtc();
      final updatedItems = state.items
          .map((item) => item.isRead ? item : item.copyWith(readAt: now))
          .toList();
      state = state.copyWith(items: updatedItems, unreadCount: 0);
    } on DioException catch (e) {
      state = state.copyWith(errorMessage: ApiException.fromDio(e).message);
    }
  }

  void clear() {
    state = const NotificationsState();
  }
}

final notificationsProvider =
    StateNotifierProvider<NotificationsNotifier, NotificationsState>((ref) {
  final notifier = NotificationsNotifier(ref.watch(dioProvider));

  ref.listen<AsyncValue<RealtimeEvent>>(realtimeEventsProvider, (_, next) {
    final evt = next.valueOrNull;
    if (evt == null) return;
    if (evt.event == 'notification_created' ||
        evt.event == 'operation_created' ||
        evt.event == 'operation_updated') {
      unawaited(notifier.refresh());
    }
  });

  return notifier;
});

/// Contador en vivo de operaciones en estado `pending` o `held` para el badge de Pendientes.
final pendingBadgeCountProvider = FutureProvider<int>((ref) async {
  final dio = ref.watch(dioProvider);
  final resp = await dio.get<Map<String, dynamic>>(
    '/api/operations',
    queryParameters: const {
      'status': 'pending,held',
      'exclude_linked_children': 'true',
      'limit': 1,
    },
  );
  final data = resp.data;
  if (data == null) return 0;
  return OperationListResponse.fromJson(data).total;
});
