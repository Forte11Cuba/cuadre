import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Intenta abrir el marcador telefónico con `tel:`; si falla, copia el número al portapapeles.
Future<bool> callPhoneNumberImpl(String cleaned) async {
  final uri = 'tel:$cleaned';
  try {
    if (Platform.isAndroid) {
      final res = await Process.run('am', [
        'start',
        '-a',
        'android.intent.action.DIAL',
        '-d',
        uri,
      ]);
      if (res.exitCode == 0) return true;
    } else if (Platform.isLinux) {
      final res = await Process.run('xdg-open', [uri]);
      if (res.exitCode == 0) return true;
    } else if (Platform.isMacOS) {
      final res = await Process.run('open', [uri]);
      if (res.exitCode == 0) return true;
    }
  } catch (_) {
    // Fallback seguro abajo.
  }

  await Clipboard.setData(ClipboardData(text: cleaned));
  return false;
}

/// En móvil/IO comparte el mensaje mediante la hoja nativa del sistema.
Future<void> openWhatsAppChatImpl({
  required String url,
  required String message,
}) async {
  await Share.share(message);
}

/// En móvil/IO guarda la imagen en caché temporal y la comparte junto al texto.
Future<void> shareProofAndMessageImpl({
  required String url,
  required Uint8List? imageBytes,
  required String filename,
  required String message,
  String? mimeType,
}) async {
  if (imageBytes != null && imageBytes.isNotEmpty) {
    final dir = await getTemporaryDirectory();
    final safeName = filename.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final file = File('${dir.path}/$safeName');
    await file.writeAsBytes(imageBytes, flush: true);

    await Share.shareXFiles(
      [
        XFile(
          file.path,
          mimeType: mimeType ?? _guessImageMimeType(safeName),
          name: safeName,
        ),
      ],
      text: message,
    );
    return;
  }

  await Share.share(message);
}

String _guessImageMimeType(String filename) {
  final lower = filename.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.webp')) return 'image/webp';
  return 'image/jpeg';
}
