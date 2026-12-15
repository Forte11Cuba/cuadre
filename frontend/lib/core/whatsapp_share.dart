import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'theme.dart';
import 'whatsapp_logo.dart';
import 'whatsapp_share_io.dart'
    if (dart.library.js_interop) 'whatsapp_share_web.dart' as impl;

/// Limpia un número telefónico conservando `+` inicial y dígitos.
String cleanPhoneNumber(String phone) {
  final trimmed = phone.trim();
  if (trimmed.isEmpty) return '';
  final hasPlus = trimmed.startsWith('+');
  final digits = trimmed.replaceAll(RegExp(r'\D'), '');
  if (digits.isEmpty) return '';
  return hasPlus ? '+$digits' : digits;
}

/// Construye el enlace oficial `https://wa.me/...` con texto codificado para URL.
Uri buildWhatsAppUri({
  String? phone,
  required String message,
}) {
  final digits = (phone ?? '').replaceAll(RegExp(r'\D'), '');
  final encodedText = Uri.encodeComponent(message);
  if (digits.isEmpty) {
    return Uri.parse('https://wa.me/?text=$encodedText');
  }
  return Uri.parse('https://wa.me/$digits?text=$encodedText');
}

/// Inicia una llamada telefónica mediante `tel:$cleaned` (en Web) o marcador/respaldo en IO.
Future<void> callPhoneNumber(
  String phone, {
  VoidCallback? onFallbackCopied,
}) async {
  final cleaned = cleanPhoneNumber(phone);
  if (cleaned.isEmpty) return;
  final launched = await impl.callPhoneNumberImpl(cleaned);
  if (!launched) {
    onFallbackCopied?.call();
  }
}

/// Abre el chat de WhatsApp (en Web con `wa.me`, en móvil con hoja de compartir).
Future<void> openWhatsAppChat({
  String? phone,
  required String message,
}) {
  final url = buildWhatsAppUri(phone: phone, message: message).toString();
  return impl.openWhatsAppChatImpl(url: url, message: message);
}

/// Comparte el mensaje y la foto de prueba (si existe):
/// - Web: abre `wa.me` con el mensaje prellenado y descarga la foto automáticamente.
/// - Móvil/IO: comparte archivo temporal + texto con `Share.shareXFiles` (o `Share.share` sin foto).
Future<void> shareProofAndMessage({
  required Uint8List? imageBytes,
  required String filename,
  required String message,
  String? phone,
  String? mimeType,
}) {
  final url = buildWhatsAppUri(phone: phone, message: message).toString();
  return impl.shareProofAndMessageImpl(
    url: url,
    imageBytes: imageBytes,
    filename: filename,
    message: message,
    mimeType: mimeType,
  );
}

Future<void> _launchCallWithFeedback(BuildContext context, String phone) {
  return callPhoneNumber(
    phone,
    onFallbackCopied: () {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Número copiado al portapapeles: $phone'),
          ),
        );
    },
  );
}

/// Diálogo de 2 opciones al tocar un número de teléfono: Llamar o WhatsApp.
Future<void> showPhoneContactDialog(
  BuildContext context, {
  required String phone,
  String? contactName,
  String whatsappMessage = '',
}) {
  final muted = AppTheme.mutedText(context);
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(
        contactName != null && contactName.trim().isNotEmpty
            ? contactName.trim()
            : 'Contacto telefónico',
        style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            phone,
            style: tabularStyle(
              TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: muted,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    _launchCallWithFeedback(context, phone);
                  },
                  icon: PhoneCallIcon(
                    size: 17,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                  label: const Text('Llamar'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    openWhatsAppChat(
                      phone: phone,
                      message: whatsappMessage,
                    );
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.income,
                    foregroundColor: const Color(0xFF042117),
                  ),
                  icon: const WhatsAppLogo(
                    size: 18,
                    color: Color(0xFF042117),
                  ),
                  label: const Text('WhatsApp'),
                ),
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cerrar'),
        ),
      ],
    ),
  );
}

/// Fila interactiva reutilizable para mostrar un número telefónico con acciones
/// rápidas de Llamar y WhatsApp (y diálogo de 2 opciones al tocar el número).
class PhoneContactRow extends StatelessWidget {
  const PhoneContactRow({
    super.key,
    required this.phone,
    this.contactName,
    this.whatsappMessage = '',
  });

  final String phone;
  final String? contactName;
  final String whatsappMessage;

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accentColor(context);

    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        InkWell(
          onTap: () => showPhoneContactDialog(
            context,
            phone: phone,
            contactName: contactName,
            whatsappMessage: whatsappMessage,
          ),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.phone_outlined, size: 15, color: accent),
                const SizedBox(width: 5),
                Text(
                  phone,
                  style: tabularStyle(
                    TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: accent,
                      decoration: TextDecoration.underline,
                      decorationColor: accent.withAlpha(110),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _QuickPhoneIconButton(
              tooltip: 'Llamar',
              iconWidget: PhoneCallIcon(
                size: 16,
                color: Theme.of(context).colorScheme.onSurface,
              ),
              color: Theme.of(context).colorScheme.onSurface,
              onTap: () => _launchCallWithFeedback(context, phone),
            ),
            const SizedBox(width: 6),
            _QuickPhoneIconButton(
              tooltip: 'Escribir por WhatsApp',
              iconWidget: const WhatsAppLogo(size: 16),
              color: AppColors.income,
              onTap: () => openWhatsAppChat(
                phone: phone,
                message: whatsappMessage,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _QuickPhoneIconButton extends StatelessWidget {
  const _QuickPhoneIconButton({
    required this.tooltip,
    required this.iconWidget,
    required this.color,
    required this.onTap,
  });

  final String tooltip;
  final Widget iconWidget;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color.withAlpha(22),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: color.withAlpha(80)),
            ),
            child: iconWidget,
          ),
        ),
      ),
    );
  }
}
