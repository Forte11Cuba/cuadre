import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'api_client.dart';

/// Evento ligero emitido por el servidor vía SSE (`/api/events/stream`).
class RealtimeEvent {
  const RealtimeEvent({
    required this.event,
    this.operationId,
    this.recipientId,
  });

  final String event;
  final String? operationId;
  final String? recipientId;

  factory RealtimeEvent.fromJson(Map<String, dynamic> json) {
    return RealtimeEvent(
      event: (json['event'] ?? '').toString(),
      operationId: json['operation_id'] as String?,
      recipientId: json['recipient_id'] as String?,
    );
  }
}

/// Cliente SSE autenticado compatible con Web y Android, con reconexión exponencial.
class SseClient {
  SseClient({
    required TokenStorage tokenStorage,
    required ApiClient apiClient,
  })  : _tokenStorage = tokenStorage,
        _apiClient = apiClient;

  final TokenStorage _tokenStorage;
  final ApiClient _apiClient;
  final StreamController<RealtimeEvent> _controller =
      StreamController<RealtimeEvent>.broadcast();

  http.Client? _httpClient;
  StreamSubscription<String>? _lineSubscription;
  Timer? _reconnectTimer;
  bool _running = false;
  bool _disposed = false;
  int _retryAttempt = 0;

  Stream<RealtimeEvent> get stream => _controller.stream;

  void start() {
    if (_disposed || _running) return;
    _running = true;
    _retryAttempt = 0;
    unawaited(_connect());
  }

  void stop() {
    _running = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _closeActiveConnection();
  }

  void dispose() {
    _disposed = true;
    stop();
    unawaited(_controller.close());
  }

  void _closeActiveConnection() {
    unawaited(_lineSubscription?.cancel());
    _lineSubscription = null;
    _httpClient?.close();
    _httpClient = null;
  }

  Future<void> _connect() async {
    if (!_running || _disposed) return;

    _closeActiveConnection();

    final token = await _tokenStorage.getAccessToken();
    if (token == null || token.isEmpty) {
      _running = false;
      return;
    }

    final client = http.Client();
    _httpClient = client;

    try {
      final uri = Uri.parse('${ApiConfig.normalizedBaseUrl}/api/events/stream');
      final request = http.Request('GET', uri)
        ..headers['Authorization'] = 'Bearer $token'
        ..headers['Accept'] = 'text/event-stream'
        ..headers['Cache-Control'] = 'no-cache';

      final response = await client.send(request);

      if (!_running || _disposed) {
        client.close();
        return;
      }

      if (response.statusCode == 401) {
        client.close();
        final refreshed = await _apiClient.refreshSessionToken();
        if (refreshed && _running && !_disposed) {
          _scheduleReconnect(immediate: true);
        } else {
          _running = false;
        }
        return;
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        client.close();
        _scheduleReconnect();
        return;
      }

      _retryAttempt = 0;

      String? currentEventName;
      final dataLines = <String>[];

      void dispatchBufferedEvent() {
        if (dataLines.isEmpty) {
          currentEventName = null;
          return;
        }
        final rawData = dataLines.join('\n').trim();
        dataLines.clear();
        final fallbackName = currentEventName;
        currentEventName = null;

        if (rawData.isEmpty) return;

        try {
          final decoded = jsonDecode(rawData);
          if (decoded is Map<String, dynamic>) {
            final evt = RealtimeEvent.fromJson({
              if (fallbackName != null) 'event': fallbackName,
              ...decoded,
            });
            if (!_controller.isClosed) {
              _controller.add(evt);
            }
          }
        } catch (_) {
          // Ignorar payloads malformados o mensajes de control no JSON.
        }
      }

      _lineSubscription = response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        (line) {
          if (line.isEmpty) {
            dispatchBufferedEvent();
            return;
          }
          if (line.startsWith(':')) {
            return;
          }
          if (line.startsWith('event:')) {
            currentEventName = line.substring(6).trim();
          } else if (line.startsWith('data:')) {
            dataLines.add(line.substring(5).trimLeft());
          }
        },
        onError: (_) {
          _scheduleReconnect();
        },
        onDone: () {
          dispatchBufferedEvent();
          _scheduleReconnect();
        },
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect({bool immediate = false}) {
    if (!_running || _disposed) return;
    _closeActiveConnection();
    _reconnectTimer?.cancel();

    final delaySeconds = immediate
        ? 1
        : switch (_retryAttempt) {
            0 => 2,
            1 => 4,
            2 => 8,
            3 => 16,
            _ => 30,
          };
    _retryAttempt = (_retryAttempt + 1).clamp(0, 10);

    _reconnectTimer = Timer(Duration(seconds: delaySeconds), () {
      if (_running && !_disposed) {
        unawaited(_connect());
      }
    });
  }
}

final sseClientProvider = Provider<SseClient>((ref) {
  final client = SseClient(
    tokenStorage: ref.watch(tokenStorageProvider),
    apiClient: ref.watch(apiClientProvider),
  );
  ref.onDispose(client.dispose);
  return client;
});

final realtimeEventsProvider = StreamProvider<RealtimeEvent>((ref) {
  return ref.watch(sseClientProvider).stream;
});
