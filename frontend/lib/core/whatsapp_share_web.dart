import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'file_download.dart';

/// Inicia una llamada telefónica usando el manejador `tel:` del navegador.
Future<bool> callPhoneNumberImpl(String cleaned) async {
  web.window.open('tel:$cleaned', '_self');
  return true;
}

/// Abre WhatsApp Web o la app de escritorio mediante `wa.me` en una nueva pestaña.
Future<void> openWhatsAppChatImpl({
  required String url,
  required String message,
}) async {
  web.window.open(url, '_blank');
}

/// En Web abre WhatsApp con el mensaje prellenado y, si hay imagen,
/// la descarga automáticamente para adjuntarla al instante en el chat.
Future<void> shareProofAndMessageImpl({
  required String url,
  required Uint8List? imageBytes,
  required String filename,
  required String message,
  String? mimeType,
}) async {
  web.window.open(url, '_blank');
  if (imageBytes != null && imageBytes.isNotEmpty) {
    await saveAndShareFile(
      bytes: imageBytes,
      filename: filename,
      mimeType: mimeType ?? _guessImageMimeType(filename),
    );
  }
}

String _guessImageMimeType(String filename) {
  final lower = filename.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.webp')) return 'image/webp';
  return 'image/jpeg';
}
