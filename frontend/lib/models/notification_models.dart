/// Modelos de notificaciones internas.
class NotificationItem {
  const NotificationItem({
    required this.id,
    required this.recipientId,
    this.operationId,
    required this.title,
    required this.body,
    required this.kind,
    this.readAt,
    required this.createdAt,
  });

  final String id;
  final String recipientId;
  final String? operationId;
  final String title;
  final String body;
  final String kind;
  final DateTime? readAt;
  final DateTime createdAt;

  bool get isRead => readAt != null;

  NotificationItem copyWith({DateTime? readAt}) {
    return NotificationItem(
      id: id,
      recipientId: recipientId,
      operationId: operationId,
      title: title,
      body: body,
      kind: kind,
      readAt: readAt ?? this.readAt,
      createdAt: createdAt,
    );
  }

  factory NotificationItem.fromJson(Map<String, dynamic> json) {
    return NotificationItem(
      id: json['id'] as String,
      recipientId: json['recipient_id'] as String,
      operationId: json['operation_id'] as String?,
      title: json['title'] as String,
      body: json['body'] as String,
      kind: json['kind'] as String,
      readAt: json['read_at'] != null
          ? DateTime.parse(json['read_at'] as String)
          : null,
      createdAt: DateTime.parse(json['created_at'] as String),
    );
  }
}

class NotificationListResponse {
  const NotificationListResponse({
    required this.items,
    required this.unreadCount,
  });

  final List<NotificationItem> items;
  final int unreadCount;

  factory NotificationListResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>? ?? const [];
    return NotificationListResponse(
      items: rawItems
          .map((e) => NotificationItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      unreadCount: (json['unread_count'] as num? ?? 0).toInt(),
    );
  }
}
