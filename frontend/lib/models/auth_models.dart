/// Modelos de usuario y respuesta de autenticación.
class UserModel {
  const UserModel({
    required this.id,
    required this.username,
    required this.displayName,
    required this.role,
  });

  final String id;
  final String username;
  final String displayName;
  final String role;

  bool get isAdmin => role == 'admin';
  bool get isPartner => role == 'partner';

  factory UserModel.fromJson(Map<String, dynamic> json) {
    return UserModel(
      id: json['id'] as String,
      username: json['username'] as String,
      displayName: json['display_name'] as String,
      role: json['role'] as String,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'username': username,
      'display_name': displayName,
      'role': role,
    };
  }
}

class AuthResponse {
  const AuthResponse({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresInSecs,
    required this.user,
  });

  final String accessToken;
  final String refreshToken;
  final int expiresInSecs;
  final UserModel user;

  factory AuthResponse.fromJson(Map<String, dynamic> json) {
    return AuthResponse(
      accessToken: json['access_token'] as String,
      refreshToken: json['refresh_token'] as String,
      expiresInSecs: (json['expires_in_secs'] as num).toInt(),
      user: UserModel.fromJson(json['user'] as Map<String, dynamic>),
    );
  }
}
