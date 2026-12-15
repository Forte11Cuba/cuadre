/// Modelos de Agenda: clientes frecuentes y destinatarios en Cuba.
class RecipientModel {
  const RecipientModel({
    required this.id,
    required this.clientId,
    required this.name,
    this.phone,
    this.idCard,
    this.municipality,
    this.address,
    this.notes,
    this.hasAvatar = false,
  });

  final String id;
  final String clientId;
  final String name;
  final String? phone;
  final String? idCard;
  final String? municipality;
  final String? address;
  final String? notes;
  final bool hasAvatar;

  factory RecipientModel.fromJson(Map<String, dynamic> json) {
    return RecipientModel(
      id: (json['id'] ?? '').toString(),
      clientId: (json['client_id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      phone: _optString(json['phone']),
      idCard: _optString(json['id_card']),
      municipality: _optString(json['municipality']),
      address: _optString(json['address']),
      notes: _optString(json['notes']),
      hasAvatar: json['has_avatar'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'client_id': clientId,
      'name': name,
      if (phone != null) 'phone': phone,
      if (idCard != null) 'id_card': idCard,
      if (municipality != null) 'municipality': municipality,
      if (address != null) 'address': address,
      if (notes != null) 'notes': notes,
      'has_avatar': hasAvatar,
    };
  }
}

class ClientModel {
  const ClientModel({
    required this.id,
    required this.name,
    this.phone,
    this.notes,
    this.hasAvatar = false,
    this.recipients = const [],
  });

  final String id;
  final String name;
  final String? phone;
  final String? notes;
  final bool hasAvatar;
  final List<RecipientModel> recipients;

  factory ClientModel.fromJson(Map<String, dynamic> json) {
    final rawRecipients = json['recipients'] as List<dynamic>? ?? const [];
    return ClientModel(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      phone: _optString(json['phone']),
      notes: _optString(json['notes']),
      hasAvatar: json['has_avatar'] as bool? ?? false,
      recipients: rawRecipients
          .whereType<Map<String, dynamic>>()
          .map(RecipientModel.fromJson)
          .toList(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      if (phone != null) 'phone': phone,
      if (notes != null) 'notes': notes,
      'has_avatar': hasAvatar,
      'recipients': recipients.map((r) => r.toJson()).toList(),
    };
  }
}

String? _optString(dynamic value) {
  if (value == null) return null;
  final s = value.toString().trim();
  return s.isEmpty ? null : s;
}
