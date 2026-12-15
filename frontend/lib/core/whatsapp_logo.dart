import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Ícono vectorial reconocible de WhatsApp (burbuja circular con cola en la
/// esquina inferior izquierda y silueta de auricular centrada adentro).
class WhatsAppLogo extends StatelessWidget {
  const WhatsAppLogo({
    super.key,
    this.size = 18,
    this.color,
  });

  final double size;
  final Color? color;

  static const Color defaultBrandColor = Color(0xFF25D366);

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _WhatsAppLogoPainter(color ?? defaultBrandColor),
      ),
    );
  }
}

class _WhatsAppLogoPainter extends CustomPainter {
  const _WhatsAppLogoPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final dim = math.min(size.width, size.height);
    if (dim <= 0) return;

    final scale = dim / 24.0;
    final dx = (size.width - dim) / 2;
    final dy = (size.height - dim) / 2;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale);

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    const center = Offset(12.3, 11.7);
    final outerRect = Rect.fromCircle(center: center, radius: 9.7);
    final innerRect = Rect.fromCircle(center: center, radius: 8.0);

    // Burbuja circular con cola apuntando a la esquina inferior izquierda.
    final bubblePath = Path()
      ..fillType = PathFillType.evenOdd
      ..arcTo(
        outerRect,
        150 * math.pi / 180,
        328 * math.pi / 180,
        true,
      )
      ..lineTo(2.2, 21.8)
      ..close()
      ..arcTo(
        innerRect,
        147 * math.pi / 180,
        334 * math.pi / 180,
        true,
      )
      ..lineTo(4.35, 19.65)
      ..close();

    // Silueta de auricular telefónico centrada dentro de la burbuja.
    final phonePath = Path()
      ..moveTo(9.0, 6.9)
      ..quadraticBezierTo(9.9, 6.8, 10.4, 7.3)
      ..lineTo(11.3, 9.0)
      ..quadraticBezierTo(11.5, 9.5, 11.1, 9.9)
      ..lineTo(10.7, 10.3)
      ..cubicTo(11.3, 11.6, 12.4, 12.7, 13.7, 13.3)
      ..lineTo(14.1, 12.9)
      ..quadraticBezierTo(14.5, 12.5, 15.0, 12.7)
      ..lineTo(16.7, 13.6)
      ..quadraticBezierTo(17.2, 14.1, 17.1, 15.0)
      ..cubicTo(16.8, 15.9, 15.8, 16.5, 14.8, 16.4)
      ..cubicTo(11.8, 15.6, 8.4, 12.2, 7.6, 9.2)
      ..cubicTo(7.5, 8.2, 8.1, 7.2, 9.0, 6.9)
      ..close();

    canvas.drawPath(bubblePath, paint);
    canvas.drawPath(phonePath, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _WhatsAppLogoPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}

/// Ícono vectorial propio de teléfono (auricular limpio) que nunca depende de fuentes externas.
class PhoneCallIcon extends StatelessWidget {
  const PhoneCallIcon({
    super.key,
    this.size = 16,
    this.color,
  });

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final resolved = color ?? Theme.of(context).colorScheme.onSurface;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _PhoneCallPainter(resolved),
      ),
    );
  }
}

class _PhoneCallPainter extends CustomPainter {
  const _PhoneCallPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 24.0;
    canvas.save();
    canvas.scale(scale, size.height / 24.0);

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final path = Path()
      ..moveTo(6.62, 10.79)
      ..cubicTo(8.06, 13.62, 10.38, 15.94, 13.21, 17.38)
      ..lineTo(15.41, 15.18)
      ..cubicTo(15.68, 14.91, 16.08, 14.82, 16.43, 14.93)
      ..cubicTo(17.55, 15.30, 18.75, 15.50, 20.0, 15.50)
      ..cubicTo(20.55, 15.50, 21.0, 15.95, 21.0, 16.50)
      ..lineTo(21.0, 20.0)
      ..cubicTo(21.0, 20.55, 20.55, 21.0, 20.0, 21.0)
      ..cubicTo(10.61, 21.0, 3.0, 13.39, 3.0, 4.0)
      ..cubicTo(3.0, 3.45, 3.45, 3.0, 4.0, 3.0)
      ..lineTo(7.5, 3.0)
      ..cubicTo(8.05, 3.0, 8.5, 3.45, 8.5, 4.0)
      ..cubicTo(8.5, 5.25, 8.70, 6.45, 9.07, 7.57)
      ..cubicTo(9.18, 7.92, 9.09, 8.31, 8.82, 8.59)
      ..lineTo(6.62, 10.79)
      ..close();

    canvas.drawPath(path, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PhoneCallPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}

/// Ícono vectorial propio de agenda / libreta de contactos (rectángulo con
/// pestañas a la izquierda y silueta de persona adentro), pensado para reemplazar
/// íconos de fuentes Material que pueden no renderizarse en Web.
class AgendaIcon extends StatelessWidget {
  const AgendaIcon({
    super.key,
    required this.color,
    this.size = 22,
    this.selected = false,
  });

  final Color color;
  final double size;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _AgendaIconPainter(
          color: color,
          selected: selected,
        ),
      ),
    );
  }
}

class _AgendaIconPainter extends CustomPainter {
  const _AgendaIconPainter({
    required this.color,
    required this.selected,
  });

  final Color color;
  final bool selected;

  @override
  void paint(Canvas canvas, Size size) {
    final dim = math.min(size.width, size.height);
    if (dim <= 0) return;

    final scale = dim / 24.0;
    final dx = (size.width - dim) / 2;
    final dy = (size.height - dim) / 2;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale);

    final strokeWidth = selected ? 1.9 : 1.65;
    final bookRect = RRect.fromRectAndRadius(
      const Rect.fromLTRB(5.8, 3.2, 20.2, 20.8),
      const Radius.circular(3.0),
    );

    if (selected) {
      final fillPaint = Paint()
        ..color = color.withAlpha(38)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      canvas.drawRRect(bookRect, fillPaint);
    }

    final strokePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    // Cubierta de la agenda.
    canvas.drawRRect(bookRect, strokePaint);

    // Tres pestañas / anillas laterales a la izquierda.
    canvas.drawLine(const Offset(3.4, 7.6), const Offset(6.2, 7.6), strokePaint);
    canvas.drawLine(const Offset(3.4, 12.0), const Offset(6.2, 12.0), strokePaint);
    canvas.drawLine(const Offset(3.4, 16.4), const Offset(6.2, 16.4), strokePaint);

    // Silueta de persona centrada dentro de la cubierta (x = 13.0).
    const centerX = 13.0;
    const headCenter = Offset(centerX, 9.5);
    const headRadius = 2.25;

    if (selected) {
      final personFill = Paint()
        ..color = color
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;

      canvas.drawCircle(headCenter, headRadius, personFill);

      final shouldersPath = Path()
        ..moveTo(9.1, 16.6)
        ..quadraticBezierTo(centerX, 12.7, 16.9, 16.6)
        ..quadraticBezierTo(16.9, 17.5, 15.9, 17.5)
        ..lineTo(10.1, 17.5)
        ..quadraticBezierTo(9.1, 17.5, 9.1, 16.6)
        ..close();
      canvas.drawPath(shouldersPath, personFill);
    } else {
      final detailStroke = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.55
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true;

      canvas.drawCircle(headCenter, headRadius, detailStroke);

      final shouldersArc = Path()
        ..moveTo(9.2, 16.7)
        ..quadraticBezierTo(centerX, 12.8, 16.8, 16.7);
      canvas.drawPath(shouldersArc, detailStroke);
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AgendaIconPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.selected != selected;
  }
}

/// Ícono vectorial propio de flecha minimalista (`<` o `>`) dibujado con
/// `CustomPaint` para renderizarse de forma idéntica en Web y móvil sin
/// depender de glifos de fuentes externas.
class ChevronIcon extends StatelessWidget {
  const ChevronIcon({
    super.key,
    required this.isLeft,
    required this.color,
    this.size = 20,
  });

  final bool isLeft;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _ChevronIconPainter(
          isLeft: isLeft,
          color: color,
        ),
      ),
    );
  }
}

class _ChevronIconPainter extends CustomPainter {
  const _ChevronIconPainter({
    required this.isLeft,
    required this.color,
  });

  final bool isLeft;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final dim = math.min(size.width, size.height);
    if (dim <= 0) return;

    final cx = size.width / 2;
    final cy = size.height / 2;
    final halfWidth = dim * 0.13;
    final halfHeight = dim * 0.26;

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    final path = Path();
    if (isLeft) {
      path
        ..moveTo(cx + halfWidth, cy - halfHeight)
        ..lineTo(cx - halfWidth, cy)
        ..lineTo(cx + halfWidth, cy + halfHeight);
    } else {
      path
        ..moveTo(cx - halfWidth, cy - halfHeight)
        ..lineTo(cx + halfWidth, cy)
        ..lineTo(cx - halfWidth, cy + halfHeight);
    }

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _ChevronIconPainter oldDelegate) {
    return oldDelegate.isLeft != isLeft || oldDelegate.color != color;
  }
}
