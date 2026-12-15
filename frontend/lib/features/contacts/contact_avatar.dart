import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import 'contacts_provider.dart';

/// Muestra la foto de perfil autenticada de un emisor o destinatario,
/// o un ícono de persona limpio si aún no tiene foto.
class ContactAvatar extends ConsumerWidget {
  const ContactAvatar({
    super.key,
    required this.id,
    required this.hasAvatar,
    this.isRecipient = false,
    this.size = 42,
    this.borderRadius = 11,
    this.iconSize = 20,
    this.backgroundColor,
    this.fallbackIconData = Icons.person_outline_rounded,
    this.enableTapZoom = false,
    this.zoomTitle,
  });

  final String id;
  final bool hasAvatar;
  final bool isRecipient;
  final double size;
  final double borderRadius;
  final double iconSize;
  final Color? backgroundColor;
  final IconData fallbackIconData;
  final bool enableTapZoom;
  final String? zoomTitle;

  Future<void> _openZoomDialog(BuildContext context, Uint8List bytes) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        backgroundColor: Colors.black,
        child: Stack(
          children: [
            InteractiveViewer(
              minScale: 0.8,
              maxScale: 4.0,
              child: Center(
                child: Image.memory(bytes, fit: BoxFit.contain),
              ),
            ),
            if (zoomTitle != null && zoomTitle!.trim().isNotEmpty)
              Positioned(
                top: 12,
                left: 16,
                right: 60,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    zoomTitle!.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton.filledTonal(
                tooltip: 'Cerrar',
                onPressed: () => Navigator.of(ctx).pop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accent = AppTheme.accentColor(context);
    final bg = backgroundColor ?? AppTheme.subtleSurface(context);

    Widget fallbackIcon() => Center(
          child: Icon(
            fallbackIconData,
            size: iconSize,
            color: accent,
          ),
        );

    final Widget inner;
    if (!hasAvatar || id.trim().isEmpty) {
      inner = fallbackIcon();
    } else {
      final avatarAsync = ref.watch(
        isRecipient ? recipientAvatarProvider(id) : clientAvatarProvider(id),
      );
      inner = avatarAsync.when(
        loading: () => Center(
          child: SizedBox(
            width: iconSize * 0.8,
            height: iconSize * 0.8,
            child: const CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
        error: (_, __) => fallbackIcon(),
        data: (bytes) {
          if (bytes == null || bytes.isEmpty) {
            return fallbackIcon();
          }
          final image = Image.memory(
            bytes,
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
          );
          if (!enableTapZoom) return image;
          return Tooltip(
            message: 'Ver foto de perfil',
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => _openZoomDialog(context, bytes),
                child: image,
              ),
            ),
          );
        },
      );
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: AppTheme.borderColor(context)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(
          (borderRadius - 1).clamp(0, borderRadius).toDouble(),
        ),
        child: inner,
      ),
    );
  }
}
