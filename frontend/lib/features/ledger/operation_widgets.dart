import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/labels_es.dart';
import '../../core/theme.dart';
import '../../core/whatsapp_logo.dart';
import '../../models/operation_models.dart';

/// Badge de unidad de negocio con color semántico e ícono.
class BusinessUnitBadge extends StatelessWidget {
  const BusinessUnitBadge({
    super.key,
    required this.businessUnit,
    this.compact = false,
  });

  final String businessUnit;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final color = LabelsEs.businessUnitColor(businessUnit);
    final label = LabelsEs.businessUnitLabel(businessUnit);
    final icon = LabelsEs.businessUnitIcon(businessUnit);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 3 : 5,
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(28),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withAlpha(90)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: compact ? 13 : 14, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: compact ? 11 : 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// Badge de estado de la operación en español.
class OperationStatusBadge extends StatelessWidget {
  const OperationStatusBadge({
    super.key,
    required this.status,
    this.compact = false,
  });

  final String status;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final color = LabelsEs.opStatusColor(status);
    final label = LabelsEs.opStatusLabel(status);
    final icon = LabelsEs.opStatusIcon(status);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 3 : 5,
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(28),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withAlpha(90)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: compact ? 13 : 14, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: compact ? 11 : 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// Badge compacto para el código secuencial de remesa (`REM-0001`).
class RemittanceCodeBadge extends StatelessWidget {
  const RemittanceCodeBadge({
    super.key,
    required this.code,
    this.compact = false,
  });

  final String code;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 7 : 9,
        vertical: compact ? 2 : 4,
      ),
      decoration: BoxDecoration(
        color: AppColors.forteEnvios.withAlpha(28),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.forteEnvios.withAlpha(95)),
      ),
      child: Text(
        code,
        style: tabularStyle(
          TextStyle(
            fontSize: compact ? 11 : 12,
            fontWeight: FontWeight.w700,
            color: AppColors.forteEnvios,
            letterSpacing: 0.2,
          ),
        ),
      ),
    );
  }
}

/// Badge ámbar para entregas o remesas completadas sin comprobante adjunto.
class MissingProofBadge extends StatelessWidget {
  const MissingProofBadge({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final warning = AppTheme.warningColor(context);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 3 : 5,
      ),
      decoration: BoxDecoration(
        color: warning.withAlpha(32),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: warning.withAlpha(110)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.no_photography_outlined,
            size: 13,
            color: warning,
          ),
          const SizedBox(width: 4),
          Text(
            'Sin prueba',
            style: TextStyle(
              fontSize: compact ? 11 : 12,
              fontWeight: FontWeight.w700,
              color: warning,
            ),
          ),
        ],
      ),
    );
  }
}

/// Muestra las patas contables resumidas con alineación tabular.
class OperationLegsSummary extends StatelessWidget {
  const OperationLegsSummary({
    super.key,
    required this.operation,
    this.alignEnd = false,
  });

  final OperationModel operation;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    final legs = operation.legs;
    final muted = AppTheme.mutedText(context);
    if (legs.isEmpty) {
      return Text(
        'Sin movimientos',
        style: TextStyle(fontSize: 12, color: muted),
      );
    }

    if (operation.opType == 'swap' && legs.length >= 2) {
      final outLeg = legs.firstWhere(
        (l) => l.legKind == 'swap_out',
        orElse: () => legs.first,
      );
      final inLeg = legs.firstWhere(
        (l) => l.legKind == 'swap_in',
        orElse: () => legs.last,
      );

      return Column(
        crossAxisAlignment:
            alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          _LegAmountRow(leg: outLeg, alignEnd: alignEnd),
          const SizedBox(height: 2),
          _LegAmountRow(leg: inLeg, alignEnd: alignEnd),
        ],
      );
    }

    return Column(
      crossAxisAlignment:
          alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < legs.length; i++) ...[
          if (i > 0) const SizedBox(height: 2),
          _LegAmountRow(leg: legs[i], alignEnd: alignEnd),
        ],
      ],
    );
  }
}

class _LegAmountRow extends StatelessWidget {
  const _LegAmountRow({
    required this.leg,
    required this.alignEnd,
  });

  final OperationLegModel leg;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    final val = parseDecimal(leg.amount);
    final Color amountColor;
    if (leg.legKind == 'custody') {
      amountColor = AppTheme.warningColor(context);
    } else if (val > 0) {
      amountColor = AppTheme.incomeColor(context);
    } else if (val < 0) {
      amountColor = AppColors.danger;
    } else {
      amountColor = AppTheme.mutedText(context);
    }

    final accLabel = LabelsEs.accountCodeLabel(leg.accountCode);
    final formatted = formatMoney(
      leg.amount,
      leg.currency,
      showPlusSign: true,
    );

    return Wrap(
      alignment: alignEnd ? WrapAlignment.end : WrapAlignment.start,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      children: [
        Text(
          accLabel,
          style: TextStyle(
            fontSize: 12,
            color: AppTheme.mutedText(context),
            fontWeight: FontWeight.w500,
          ),
        ),
        Text(
          formatted,
          style: tabularStyle(
            TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: amountColor,
            ),
          ),
        ),
      ],
    );
  }
}

/// Firmas compactas de quién creó, confirmó, revisó o canceló.
class OperationSignaturesText extends StatelessWidget {
  const OperationSignaturesText({super.key, required this.operation});

  final OperationModel operation;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    final parts = <String>[
      'Creó: ${operation.createdBy.displayName}',
      if (operation.confirmedBy != null)
        'Confirmó: ${operation.confirmedBy!.displayName}',
      if (operation.reviewedBy != null)
        'Revisó: ${operation.reviewedBy!.displayName}',
      if (operation.cancelledBy != null)
        'Canceló: ${operation.cancelledBy!.displayName}',
    ];

    return Text(
      parts.join(' · '),
      style: TextStyle(fontSize: 12, color: muted),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// Tarjeta compacta estilo log bancario para Pizarra de Eventos y Pendientes.
class OperationCard extends StatelessWidget {
  const OperationCard({
    super.key,
    required this.operation,
    required this.onTap,
    this.actions,
    this.onWhatsAppShare,
    this.showDetailCue = false,
    this.showDate = false,
  });

  final OperationModel operation;
  final VoidCallback onTap;
  final List<Widget>? actions;
  final VoidCallback? onWhatsAppShare;
  final bool showDetailCue;
  final bool showDate;

  String _accountLabel(String code, {required bool isNarrow}) {
    if (!isNarrow) return LabelsEs.accountCodeLabel(code);
    return switch (code) {
      'usd_cash' => 'USD Efec.',
      'usd_clasica' => 'Clásica',
      'cup_cash' => 'CUP Efec.',
      'cup_card' => 'CUP Tarj.',
      _ => LabelsEs.accountCodeLabel(code),
    };
  }

  /// Elimina el nombre de la operación cuando viene repetido al inicio del
  /// comentario o descripción (por ejemplo, `"Mensajería · Cerro"` → `"Cerro"`).
  String _stripRepeatedOpLabel(String raw, String opLabel) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final normalizedLabel = opLabel.trim();
    if (!trimmed.toLowerCase().startsWith(normalizedLabel.toLowerCase())) {
      return trimmed;
    }

    final rest = trimmed.substring(normalizedLabel.length);
    if (rest.isNotEmpty && !RegExp(r'^[\s·\-:–—/|,]+').hasMatch(rest)) {
      return trimmed;
    }

    return rest.replaceFirst(RegExp(r'^[\s·\-:–—/|,]+'), '').trim();
  }

  String _subtitleText({required bool isNarrow}) {
    final parts = <String>[];
    final legs = operation.legs;
    if (operation.opType == 'swap' && legs.length >= 2) {
      final outLeg = legs.firstWhere(
        (l) => l.legKind == 'swap_out',
        orElse: () => legs.first,
      );
      final inLeg = legs.firstWhere(
        (l) => l.legKind == 'swap_in',
        orElse: () => legs.last,
      );
      parts.add(
        '${_accountLabel(outLeg.accountCode, isNarrow: isNarrow)} → ${_accountLabel(inLeg.accountCode, isNarrow: isNarrow)}',
      );
    } else if (legs.isNotEmpty) {
      parts.add(
        legs
            .map((l) => _accountLabel(l.accountCode, isNarrow: isNarrow))
            .join(' + '),
      );
    }

    if (showDate) {
      parts.add(formatDateEs(operation.effectiveAt));
    }

    final recipient = (operation.metadata['recipient'] ??
            operation.metadata['recipient_name'])
        ?.toString()
        .trim();
    final opLabel = LabelsEs.opTypeLabel(operation.opType);
    final comment = _stripRepeatedOpLabel(operation.comment ?? '', opLabel);
    final desc = _stripRepeatedOpLabel(operation.description, opLabel);

    final accountPart = parts.isNotEmpty ? parts.first.toLowerCase() : '';
    final fullAccounts = legs
        .map((l) => LabelsEs.accountCodeLabel(l.accountCode).toLowerCase())
        .toSet();
    final isRedundantDesc = desc.isEmpty ||
        desc.toLowerCase() == accountPart ||
        fullAccounts.contains(desc.toLowerCase());

    if (recipient != null && recipient.isNotEmpty) {
      parts.add(recipient);
    } else if (comment.isNotEmpty) {
      parts.add(comment);
    } else if (!isRedundantDesc) {
      parts.add(desc);
    }

    return parts.join(' · ');
  }

  Color _legAmountColor(BuildContext context, OperationLegModel leg) {
    final val = parseDecimal(leg.amount);
    if (leg.legKind == 'custody') {
      return AppTheme.warningColor(context);
    } else if (val > 0) {
      return AppTheme.incomeColor(context);
    } else if (val < 0) {
      return AppColors.danger;
    }
    return Theme.of(context).colorScheme.onSurface;
  }

  Widget _buildRightAmounts(BuildContext context) {
    final legs = operation.legs;
    if (legs.isEmpty) {
      return Text(
        '—',
        style: tabularStyle(
          TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w700,
            color: AppTheme.mutedText(context),
          ),
        ),
      );
    }

    if (operation.opType == 'swap' && legs.length >= 2) {
      final outLeg = legs.firstWhere(
        (l) => l.legKind == 'swap_out',
        orElse: () => legs.first,
      );
      final inLeg = legs.firstWhere(
        (l) => l.legKind == 'swap_in',
        orElse: () => legs.last,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            formatMoney(inLeg.amount, inLeg.currency, showPlusSign: true),
            style: tabularStyle(
              TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: AppTheme.incomeColor(context),
              ),
            ),
          ),
          Text(
            formatMoney(outLeg.amount, outLeg.currency, showPlusSign: true),
            style: tabularStyle(
              const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppColors.danger,
              ),
            ),
          ),
        ],
      );
    }

    if (legs.length >= 2) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < legs.length; i++) ...[
            if (i > 0) const SizedBox(height: 2),
            Text(
              formatMoney(legs[i].amount, legs[i].currency, showPlusSign: true),
              style: tabularStyle(
                TextStyle(
                  fontSize: i == 0 ? 14 : 12.5,
                  fontWeight: FontWeight.w700,
                  color: _legAmountColor(context, legs[i]),
                ),
              ),
            ),
          ],
        ],
      );
    }

    final leg = legs.first;
    final amountColor = _legAmountColor(context, leg);

    return Text(
      formatMoney(leg.amount, leg.currency, showPlusSign: true),
      style: tabularStyle(
        TextStyle(
          fontSize: 14.5,
          fontWeight: FontWeight.w700,
          color: amountColor,
        ),
      ),
    );
  }

  ChildOperationSummary? _pendingDeliveryFeeChild() {
    if (operation.opType != 'remittance' ||
        (!operation.isPending && !operation.isHeld)) {
      return null;
    }
    for (final child in operation.childrenSummary) {
      if (child.opType == 'partner_delivery_fee' &&
          child.status != 'cancelled') {
        return child;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    final opLabel = LabelsEs.opTypeLabel(operation.opType);
    final statusColor = LabelsEs.opStatusColor(operation.status);
    final statusLabel = LabelsEs.opStatusLabel(operation.status);
    final pendingDeliveryFee = _pendingDeliveryFeeChild();
    final isNarrow = MediaQuery.sizeOf(context).width < 430;
    final subtitle = _subtitleText(isNarrow: isNarrow);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: AppTheme.cardDecoration(context),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 2,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              opLabel,
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                                letterSpacing: -0.1,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              operation.opType == 'remittance' &&
                                      operation.remittanceNumber != null
                                  ? '#${operation.remittanceNumber}'
                                  : '#${operation.folio}',
                              style: tabularStyle(
                                TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: muted,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (subtitle.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            subtitle,
                            style: TextStyle(fontSize: 12.5, color: muted),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: isNarrow ? 148 : 200,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: _buildRightAmounts(context),
                        ),
                        const SizedBox(height: 3),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (operation.attachmentsCount > 0) ...[
                                Icon(
                                  Icons.attach_file_rounded,
                                  size: 12.5,
                                  color: muted,
                                ),
                                const SizedBox(width: 2),
                              ],
                              if (operation.commentsCount > 0) ...[
                                Icon(
                                  Icons.chat_bubble_outline_rounded,
                                  size: 12,
                                  color: muted,
                                ),
                                const SizedBox(width: 4),
                              ],
                              Text(
                                operation.isMissingProof
                                    ? '$statusLabel · Sin prueba'
                                    : statusLabel,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: operation.isMissingProof
                                      ? AppTheme.warningColor(context)
                                      : statusColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (onWhatsAppShare != null) ...[
                    const SizedBox(width: 8),
                    Tooltip(
                      message: 'Enviar confirmación por WhatsApp',
                      child: InkWell(
                        onTap: onWhatsAppShare,
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: AppTheme.incomeColor(context).withAlpha(24),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color:
                                  AppTheme.incomeColor(context).withAlpha(90),
                            ),
                          ),
                          child: const Center(
                            child: WhatsAppLogo(size: 18),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (pendingDeliveryFee != null || showDetailCue) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    if (pendingDeliveryFee != null)
                      Expanded(
                        child: Row(
                          children: [
                            Icon(
                              Icons.delivery_dining_outlined,
                              size: 14,
                              color: muted,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Mensajería al entregar: ${formatMoney(parseDecimal(pendingDeliveryFee.amount).abs().toStringAsFixed(2), pendingDeliveryFee.currency)}',
                                style: tabularStyle(
                                  TextStyle(
                                    fontSize: 12,
                                    color: muted,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      const Spacer(),
                    if (showDetailCue)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Ver detalle',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: muted,
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 16,
                            color: muted,
                          ),
                        ],
                      ),
                  ],
                ),
              ],
              if (actions != null && actions!.isNotEmpty) ...[
                const SizedBox(height: 10),
                const Divider(height: 1),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: actions!,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Estado vacío reutilizable en español.
class EmptyStateBox extends StatelessWidget {
  const EmptyStateBox({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
  });

  final IconData icon;
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 46, color: muted),
            const SizedBox(height: 12),
            Text(
              title,
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.w700),
              textAlign: TextAlign.center,
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              Text(
                subtitle!,
                style: TextStyle(color: muted),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Estado de error reutilizable con botón Reintentar en español.
class ErrorStateBox extends StatelessWidget {
  const ErrorStateBox({
    super.key,
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: AppTheme.cardDecoration(
              context,
              borderColor: AppColors.danger.withAlpha(110),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  size: 38,
                  color: AppColors.danger,
                ),
                const SizedBox(height: 12),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Reintentar'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
