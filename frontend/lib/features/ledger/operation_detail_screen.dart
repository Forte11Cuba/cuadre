import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_client.dart';
import '../../core/file_download.dart';
import '../../core/formatters.dart';
import '../../core/labels_es.dart';
import '../../core/notifications_provider.dart';
import '../../core/sse_client.dart';
import '../../core/theme.dart';
import '../../core/whatsapp_logo.dart';
import '../../core/whatsapp_share.dart';
import '../../models/operation_models.dart';
import '../auth/auth_provider.dart';
import '../contacts/contact_avatar.dart';
import 'operation_actions.dart';
import 'operation_widgets.dart';

/// Pantalla de detalle de una operación contable con jerarquía limpia en 3 bloques.
class OperationDetailScreen extends ConsumerStatefulWidget {
  const OperationDetailScreen({
    super.key,
    required this.operationId,
  });

  final String operationId;

  @override
  ConsumerState<OperationDetailScreen> createState() =>
      _OperationDetailScreenState();
}

class _OperationDetailScreenState extends ConsumerState<OperationDetailScreen> {
  final TextEditingController _commentCtrl = TextEditingController();

  OperationDetailModel? _detail;
  bool _isLoading = true;
  String? _errorMessage;
  bool _actionBusy = false;
  bool _sendingComment = false;

  // Caché en memoria de bytes de adjuntos autenticados.
  final Map<String, Uint8List> _attachmentBytesCache = <String, Uint8List>{};
  final Set<String> _loadingAttachmentIds = <String>{};
  final Map<String, String> _attachmentErrors = <String, String>{};

  @override
  void initState() {
    super.initState();
    Future.microtask(_loadDetail);
  }

  @override
  void didUpdateWidget(covariant OperationDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.operationId != widget.operationId) {
      _attachmentBytesCache.clear();
      _loadingAttachmentIds.clear();
      _attachmentErrors.clear();
      unawaited(_loadDetail());
    }
  }

  @override
  void dispose() {
    _commentCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDetail() async {
    if (mounted) {
      setState(() {
        _isLoading = _detail == null;
        _errorMessage = null;
      });
    }

    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get<Map<String, dynamic>>(
        '/api/operations/${widget.operationId}',
      );
      final data = resp.data;
      if (data == null) {
        throw const ApiException(message: 'Respuesta vacía del servidor.');
      }
      final detail = OperationDetailModel.fromJson(data);
      if (mounted) {
        setState(() {
          _detail = detail;
          _isLoading = false;
        });
        for (final att in detail.attachments) {
          if (att.isImage && !_attachmentBytesCache.containsKey(att.id)) {
            unawaited(_fetchAttachmentBytes(att));
          }
        }
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _errorMessage = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _errorMessage = 'No se pudo cargar el detalle de la operación.';
        });
      }
    }
  }

  Future<void> _fetchAttachmentBytes(AttachmentModel att) async {
    if (_loadingAttachmentIds.contains(att.id)) return;
    setState(() {
      _loadingAttachmentIds.add(att.id);
      _attachmentErrors.remove(att.id);
    });

    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get<List<int>>(
        '/api/attachments/${att.id}',
        options: Options(responseType: ResponseType.bytes),
      );
      final raw = resp.data ?? const <int>[];
      if (mounted) {
        setState(() {
          _attachmentBytesCache[att.id] = Uint8List.fromList(raw);
          _loadingAttachmentIds.remove(att.id);
        });
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _loadingAttachmentIds.remove(att.id);
          _attachmentErrors[att.id] = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingAttachmentIds.remove(att.id);
          _attachmentErrors[att.id] = 'No se pudo descargar la imagen.';
        });
      }
    }
  }

  Future<void> _openAttachmentZoom(
    AttachmentModel att,
    Uint8List bytes,
  ) async {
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
            Positioned(
              top: 8,
              right: 8,
              child: Row(
                children: [
                  IconButton.filledTonal(
                    tooltip: 'Descargar o compartir',
                    onPressed: () async {
                      try {
                        await saveAndShareFile(
                          bytes: bytes,
                          filename: att.originalName,
                          mimeType: att.mimeType,
                        );
                      } catch (_) {
                        if (mounted) {
                          showAppSnackBar(
                            context,
                            'No se pudo compartir el archivo.',
                            isError: true,
                          );
                        }
                      }
                    },
                    icon: const Icon(Icons.download_rounded),
                  ),
                  const SizedBox(width: 6),
                  IconButton.filledTonal(
                    tooltip: 'Cerrar',
                    onPressed: () => Navigator.of(ctx).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            if (att.caption != null && att.caption!.trim().isNotEmpty)
              Positioned(
                left: 16,
                right: 16,
                bottom: 16,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withAlpha(180),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    att.caption!,
                    style: const TextStyle(color: Colors.white),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _downloadNonImageAttachment(AttachmentModel att) async {
    setState(() => _loadingAttachmentIds.add(att.id));
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get<List<int>>(
        '/api/attachments/${att.id}',
        options: Options(responseType: ResponseType.bytes),
      );
      final bytes = resp.data ?? const <int>[];
      await saveAndShareFile(
        bytes: bytes,
        filename: att.originalName,
        mimeType: att.mimeType,
      );
      if (mounted) {
        showAppSnackBar(context, 'Archivo ${att.originalName} listo.');
      }
    } on DioException catch (e) {
      if (mounted) {
        showAppSnackBar(context, ApiException.fromDio(e).message, isError: true);
      }
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          'No se pudo descargar el archivo adjunto.',
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _loadingAttachmentIds.remove(att.id));
      }
    }
  }

  void _onMutationSuccess(String message) {
    ref.invalidate(pendingBadgeCountProvider);
    showAppSnackBar(context, message);
    unawaited(_loadDetail());
  }

  Future<void> _handleAttachPhoto() async {
    final uploaded = await showUploadAttachmentDialog(
      context,
      dio: ref.read(dioProvider),
      operationId: widget.operationId,
    );
    if (uploaded && mounted) {
      _onMutationSuccess('Prueba adjunta subida correctamente.');
    }
  }

  Future<void> _handleHold(OperationModel op) async {
    setState(() => _actionBusy = true);
    try {
      await OperationActionsApi.holdOperation(ref.read(dioProvider), op.id);
      if (mounted) {
        _onMutationSuccess('Operación #${op.folio} pasada a retenido.');
      }
    } on DioException catch (e) {
      if (mounted) {
        showAppSnackBar(context, ApiException.fromDio(e).message, isError: true);
      }
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          'No se pudo pasar a retenido.',
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _actionBusy = false);
      }
    }
  }

  Future<void> _handleDirectConfirm(OperationDetailModel detail) async {
    final op = detail.operation;
    if (op.opType == 'remittance' && detail.attachments.isEmpty) {
      final ok = await showConfirmOperationDialog(
        context,
        dio: ref.read(dioProvider),
        operation: op,
      );
      if (ok && mounted) {
        HapticFeedback.lightImpact();
        _onMutationSuccess('Remesa #${op.folio} marcada como entregada.');
      }
      return;
    }

    setState(() => _actionBusy = true);
    try {
      await OperationActionsApi.confirmOperation(
        ref.read(dioProvider),
        op.id,
        confirmChildren: true,
      );
      HapticFeedback.lightImpact();
      if (mounted) {
        _onMutationSuccess(
          op.opType == 'remittance'
              ? 'Remesa #${op.folio} marcada como entregada.'
              : 'Operación #${op.folio} confirmada.',
        );
      }
    } on DioException catch (e) {
      if (mounted) {
        showAppSnackBar(context, ApiException.fromDio(e).message, isError: true);
      }
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          'No se pudo confirmar la operación.',
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _actionBusy = false);
      }
    }
  }

  Future<void> _handleSettleDeposit(OperationModel op) async {
    final ok = await showSettleDepositDialog(
      context,
      dio: ref.read(dioProvider),
      operation: op,
    );
    if (ok && mounted) {
      HapticFeedback.lightImpact();
      _onMutationSuccess('Depósito #${op.folio} liquidado.');
    }
  }

  Future<void> _handleReview(OperationModel op) async {
    setState(() => _actionBusy = true);
    try {
      await OperationActionsApi.reviewOperation(ref.read(dioProvider), op.id);
      if (mounted) {
        _onMutationSuccess('Visto bueno registrado.');
      }
    } on DioException catch (e) {
      if (mounted) {
        showAppSnackBar(context, ApiException.fromDio(e).message, isError: true);
      }
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          'No se pudo dar visto bueno.',
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _actionBusy = false);
      }
    }
  }

  Future<void> _handleCancel(OperationModel op) async {
    final ok = await showReasonActionDialog(
      context,
      title: 'Cancelar operación #${op.folio}',
      subtitle:
          'Esta acción liberará el saldo flotante o retenido y cancelará las operaciones hijas pendientes.',
      confirmLabel: 'Cancelar operación',
      confirmColor: AppColors.danger,
      hintText: 'Motivo de la cancelación...',
      onSubmit: (reason) => OperationActionsApi.cancelOperation(
        ref.read(dioProvider),
        op.id,
        reason: reason,
      ),
    );
    if (ok && mounted) {
      _onMutationSuccess('Operación #${op.folio} cancelada.');
    }
  }

  Future<void> _handleReverse(OperationModel op) async {
    final ok = await showReasonActionDialog(
      context,
      title: 'Cancelar operación #${op.folio}',
      subtitle:
          'Cancelará el efecto en caja creando un ajuste automático en sentido contrario sin borrar el historial.',
      confirmLabel: 'Cancelar operación',
      confirmColor: AppColors.danger,
      hintText: 'Motivo de la cancelación...',
      onSubmit: (reason) => OperationActionsApi.reverseOperation(
        ref.read(dioProvider),
        op.id,
        reason: reason,
      ),
    );
    if (ok && mounted) {
      _onMutationSuccess('Operación cancelada correctamente.');
    }
  }

  Future<void> _sendComment() async {
    final text = _commentCtrl.text.trim();
    if (text.isEmpty || _sendingComment) return;

    setState(() => _sendingComment = true);
    try {
      await OperationActionsApi.addComment(
        ref.read(dioProvider),
        widget.operationId,
        body: text,
      );
      _commentCtrl.clear();
      if (mounted) {
        _onMutationSuccess('Comentario agregado.');
      }
    } on DioException catch (e) {
      if (mounted) {
        showAppSnackBar(context, ApiException.fromDio(e).message, isError: true);
      }
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          'No se pudo enviar el comentario.',
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _sendingComment = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<RealtimeEvent>>(realtimeEventsProvider, (_, next) {
      final evt = next.valueOrNull;
      if (evt == null) return;
      if (evt.operationId == widget.operationId ||
          evt.event == 'operation_updated') {
        unawaited(_loadDetail());
      }
    });

    final detail = _detail;
    final op = detail?.operation;
    final isPendingOrHeld = op != null && (op.isPending || op.isHeld);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          op == null
              ? 'Detalle de Operación'
              : '${LabelsEs.opTypeLabel(op.opType)} #${op.opType == 'remittance' && op.remittanceNumber != null ? op.remittanceNumber : op.folio}',
        ),
        actions: [
          IconButton(
            tooltip: 'Actualizar',
            onPressed: _loadDetail,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _buildBody(context),
      bottomNavigationBar: isPendingOrHeld && detail != null
          ? _PendingActionFooterCard(
              operation: op,
              actionBusy: _actionBusy,
              onConfirm: () => _handleDirectConfirm(detail),
              onHold: () => _handleHold(op),
              onSettleDeposit: () => _handleSettleDeposit(op),
              onCancel: () => _handleCancel(op),
            )
          : null,
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_isLoading && _detail == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_errorMessage != null && _detail == null) {
      return ErrorStateBox(
        message: _errorMessage!,
        onRetry: _loadDetail,
      );
    }

    final detail = _detail!;
    final op = detail.operation;
    final isPendingOrHeld = op.isPending || op.isHeld;

    return RefreshIndicator(
      onRefresh: _loadDetail,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
            children: [
              // Bloque 1: Hero Card
              _HeroOperationCard(
                detail: detail,
                actionBusy: _actionBusy,
                onWhatsAppShare:
                    (op.opType == 'remittance' && op.status == 'completed')
                        ? () => showWhatsAppRemittanceDialog(
                              context,
                              ref,
                              op,
                              attachments: detail.attachments,
                              preloadedBytes: _attachmentBytesCache,
                            )
                        : null,
                onAttachPhoto: _handleAttachPhoto,
                onReview: () => _handleReview(op),
                onReverse: () => _handleReverse(op),
              ),
              const SizedBox(height: 14),
              // Bloque 2: Pruebas adjuntas y Comentarios
              _OperationalBlockCard(
                attachments: detail.attachments,
                bytesCache: _attachmentBytesCache,
                loadingIds: _loadingAttachmentIds,
                errors: _attachmentErrors,
                showProminentAttachButton: isPendingOrHeld,
                actionBusy: _actionBusy,
                onAddPhoto: _handleAttachPhoto,
                onRetryImage: _fetchAttachmentBytes,
                onTapImage: _openAttachmentZoom,
                onDownloadOther: _downloadNonImageAttachment,
                comments: detail.comments,
                commentCtrl: _commentCtrl,
                sendingComment: _sendingComment,
                onSendComment: _sendComment,
              ),
              const SizedBox(height: 14),
              // Bloque 3: Detalles y auditoría (plegable, cerrado por defecto)
              _DetailsAndAuditExpansionCard(detail: detail),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeroOperationCard extends ConsumerWidget {
  const _HeroOperationCard({
    required this.detail,
    required this.actionBusy,
    this.onWhatsAppShare,
    required this.onAttachPhoto,
    required this.onReview,
    required this.onReverse,
  });

  final OperationDetailModel detail;
  final bool actionBusy;
  final VoidCallback? onWhatsAppShare;
  final VoidCallback onAttachPhoto;
  final VoidCallback onReview;
  final VoidCallback onReverse;

  OperationModel get operation => detail.operation;

  String? _metaStr(String key) {
    final val = operation.metadata[key];
    if (val == null) return null;
    final s = val.toString().trim();
    return s.isEmpty ? null : s;
  }

  ({String amount, String currency, String accountCode})? _deliveryFeeInfo() {
    if (operation.opType != 'remittance') return null;
    for (final child in operation.childrenSummary) {
      if (child.opType == 'partner_delivery_fee' &&
          child.status != 'cancelled') {
        return (
          amount: child.amount,
          currency: child.currency,
          accountCode: child.accountCode,
        );
      }
    }
    for (final child in detail.children) {
      if (child.opType == 'partner_delivery_fee' &&
          child.status != 'cancelled' &&
          child.legs.isNotEmpty) {
        final leg = child.legs.first;
        return (
          amount: leg.amount,
          currency: leg.currency,
          accountCode: leg.accountCode,
        );
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authProvider).user;
    final muted = AppTheme.mutedText(context);
    final opLabel = LabelsEs.opTypeLabel(operation.opType);
    final isPendingOrHeld = operation.isPending || operation.isHeld;
    final isNarrow = MediaQuery.sizeOf(context).width < 430;

    final canReview = operation.isCompleted &&
        operation.reviewedBy == null &&
        user != null &&
        operation.createdBy.id != user.id;
    final canReverse = user?.isAdmin == true && operation.isCompleted;

    // Remesa metadata
    final recipient = _metaStr('recipient') ?? _metaStr('recipient_name');
    final recipientId = _metaStr('recipient_id');
    final recipientPhone = _metaStr('recipient_phone');
    final municipality = _metaStr('municipality');
    final deliveryAddress = _metaStr('delivery_address');
    final deliveryNotes = _metaStr('delivery_notes');
    final clientId = _metaStr('client_id');
    final clientName = _metaStr('client_name');
    final clientPhone = _metaStr('client_phone');
    final deliveryFee = _deliveryFeeInfo();
    final hasRecipientSection = recipient != null ||
        recipientPhone != null ||
        deliveryAddress != null ||
        municipality != null;
    final hasClientSection = clientName != null || clientPhone != null;
    final hasRemittanceDetails = operation.opType == 'remittance' &&
        (hasRecipientSection || hasClientSection || deliveryNotes != null);

    final showDescription = operation.opType != 'remittance' &&
        operation.description.trim().isNotEmpty &&
        operation.description.trim().toLowerCase() != opLabel.toLowerCase();

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: AppTheme.cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Fila superior: #folio · Concepto + Badge de estado
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: opLabel,
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.2,
                            ),
                          ),
                          TextSpan(
                            text: operation.opType == 'remittance' &&
                                    operation.remittanceNumber != null
                                ? ' #${operation.remittanceNumber}'
                                : ' #${operation.folio}',
                            style: tabularStyle(
                              TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: muted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (operation.isMissingProof)
                      const MissingProofBadge(compact: true),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OperationStatusBadge(status: operation.status),
            ],
          ),
          const SizedBox(height: 16),

          // Monto + caja (o tabla compacta de entrega + mensajería para Remesa)
          _buildHeroAmounts(context, deliveryFee: deliveryFee),

          if (operation.opType == 'swap' &&
              (operation.referenceFxRate != null ||
                  operation.effectiveFxRate != null)) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 20,
              runSpacing: 8,
              children: [
                if (operation.referenceFxRate != null)
                  _HeroInlineStat(
                    label: 'Precio de referencia',
                    value:
                        '1 USD = ${formatMoney(operation.referenceFxRate!, 'CUP')}',
                  ),
                if (operation.effectiveFxRate != null)
                  _HeroInlineStat(
                    label: 'Precio de cambio',
                    value:
                        '1 USD = ${formatMoney(operation.effectiveFxRate!, 'CUP')}',
                  ),
              ],
            ),
          ],

          if (hasRemittanceDetails) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.subtleSurface(context),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.borderColor(context)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (hasRecipientSection)
                    _RemittancePersonBlock(
                      icon: Icons.person_pin_circle_outlined,
                      label: 'Destinatario',
                      entityId: recipientId,
                      isRecipient: true,
                      name: recipient,
                      subtitle: [
                        if (deliveryAddress != null) deliveryAddress,
                        if (municipality != null) municipality,
                      ].join(' · '),
                      phone: recipientPhone,
                      whatsappMessage: _buildRecipientWhatsAppMessage(
                        operation: operation,
                        recipient: recipient,
                        clientName: clientName,
                        municipality: municipality,
                      ),
                    ),
                  if (hasClientSection) ...[
                    if (hasRecipientSection) const Divider(height: 22),
                    _RemittancePersonBlock(
                      icon: Icons.person_outline_rounded,
                      label: 'Emisor',
                      entityId: clientId,
                      isRecipient: false,
                      name: clientName,
                      phone: clientPhone,
                      whatsappMessage: _buildClientWhatsAppMessage(
                        operation: operation,
                        clientName: clientName,
                        recipient: recipient,
                      ),
                    ),
                  ],
                  if (deliveryNotes != null) ...[
                    if (hasRecipientSection || hasClientSection)
                      const Divider(height: 22),
                    _MetaInfoLine(
                      icon: Icons.sticky_note_2_outlined,
                      label: 'Nota de entrega',
                      value: deliveryNotes,
                    ),
                  ],
                ],
              ),
            ),
          ],

          if (showDescription) ...[
            const SizedBox(height: 12),
            Text(
              operation.description,
              style: TextStyle(fontSize: 13.5, color: muted),
            ),
          ],

          if (operation.comment != null &&
              operation.comment!.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppTheme.subtleSurface(context),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.borderColor(context)),
              ),
              child: Text(
                operation.comment!,
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],

          if (operation.externalCommissionUsd != null) ...[
            const SizedBox(height: 8),
            Text(
              'Comisión externa (info): ${formatMoney(operation.externalCommissionUsd!, 'USD')}',
              style: tabularStyle(TextStyle(fontSize: 12.5, color: muted)),
            ),
          ],

          if (operation.cancelReason != null &&
              operation.cancelReason!.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.danger.withAlpha(24),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.danger.withAlpha(100)),
              ),
              child: Text(
                'Motivo de cancelación: ${operation.cancelReason!}',
                style: const TextStyle(
                  color: AppColors.danger,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],

          // Botones de acción en Hero Card (solo para operaciones cerradas/completadas)
          if (!isPendingOrHeld) ...[
            const SizedBox(height: 16),
            const Divider(height: 1),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: actionBusy ? null : onAttachPhoto,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                icon: const Icon(Icons.add_a_photo_rounded, size: 18),
                label: const Text('Adjuntar foto'),
              ),
            ),
            if (onWhatsAppShare != null || canReverse || canReview) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  if (onWhatsAppShare != null)
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: actionBusy ? null : onWhatsAppShare,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.incomeColor(context),
                          foregroundColor:
                              Theme.of(context).colorScheme.onPrimary,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        icon: WhatsAppLogo(
                          size: 18,
                          color: Theme.of(context).colorScheme.onPrimary,
                        ),
                        label: Text(
                          isNarrow ? 'WhatsApp' : 'Enviar por WhatsApp',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  if (onWhatsAppShare != null && canReverse)
                    const SizedBox(width: 10),
                  if (canReverse)
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: actionBusy ? null : onReverse,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.danger,
                          side: BorderSide(
                            color: AppColors.danger.withAlpha(110),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        icon: const Icon(Icons.undo_rounded, size: 18),
                        label: const Text('Cancelar'),
                      ),
                    ),
                ],
              ),
              if (canReview) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: actionBusy ? null : onReview,
                    icon: const Icon(Icons.verified_outlined, size: 18),
                    label: const Text('Dar visto bueno'),
                  ),
                ),
              ],
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildHeroAmounts(
    BuildContext context, {
    ({String amount, String currency, String accountCode})? deliveryFee,
  }) {
    final muted = AppTheme.mutedText(context);
    final legs = operation.legs;

    if (legs.isEmpty) {
      return Text(
        'Sin movimiento monetario',
        style: TextStyle(fontSize: 14, color: muted),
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
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${LabelsEs.accountCodeLabel(outLeg.accountCode)} → ${LabelsEs.accountCodeLabel(inLeg.accountCode)}',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: muted,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 16,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SplitAmountText(
                amount: outLeg.amount,
                currency: outLeg.currency,
                fontSize: 26,
                secondaryFontSize: 14,
                showPlusSign: true,
                mainColor: AppColors.danger,
              ),
              Icon(Icons.arrow_forward_rounded, size: 20, color: muted),
              SplitAmountText(
                amount: inLeg.amount,
                currency: inLeg.currency,
                fontSize: 26,
                secondaryFontSize: 14,
                showPlusSign: true,
                mainColor: AppTheme.incomeColor(context),
              ),
            ],
          ),
        ],
      );
    }

    Color? legColor(OperationLegModel leg) {
      final val = parseDecimal(leg.amount);
      if (leg.legKind == 'custody') {
        return AppTheme.warningColor(context);
      } else if (val > 0) {
        return AppTheme.incomeColor(context);
      } else if (val < 0) {
        return AppColors.danger;
      }
      return null;
    }

    if (operation.opType == 'remittance') {
      final headerLabel = operation.isCompleted ? 'Entregado' : 'A entregar';
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: AppTheme.subtleSurface(context),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.borderColor(context)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              headerLabel,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: AppTheme.accentColor(context),
                letterSpacing: 0.2,
              ),
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < legs.length; i++) ...[
              if (i > 0) const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      LabelsEs.accountCodeLabel(legs[i].accountCode),
                      style: TextStyle(
                        fontSize: 13.5,
                        color: muted,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  SplitAmountText(
                    amount: parseDecimal(legs[i].amount)
                        .abs()
                        .toStringAsFixed(2),
                    currency: legs[i].currency,
                    fontSize: 17.5,
                    secondaryFontSize: 12.5,
                  ),
                ],
              ),
            ],
            if (deliveryFee != null) ...[
              const Divider(height: 18),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Mensajería · ${LabelsEs.accountCodeLabel(deliveryFee.accountCode)}',
                      style: TextStyle(
                        fontSize: 13,
                        color: muted,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    formatMoney(
                      parseDecimal(deliveryFee.amount)
                          .abs()
                          .toStringAsFixed(2),
                      deliveryFee.currency,
                    ),
                    style: tabularStyle(
                      const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      );
    }

    if (legs.length >= 2) {
      return Wrap(
        spacing: 24,
        runSpacing: 12,
        children: legs.map((leg) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: SplitAmountText(
                  amount: leg.amount,
                  currency: leg.currency,
                  fontSize: 26,
                  secondaryFontSize: 14,
                  showPlusSign: true,
                  mainColor: legColor(leg),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                LabelsEs.accountCodeLabel(leg.accountCode),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: muted,
                ),
              ),
            ],
          );
        }).toList(),
      );
    }

    final mainLeg = legs.first;
    final amountColor = legColor(mainLeg);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: SplitAmountText(
            amount: mainLeg.amount,
            currency: mainLeg.currency,
            fontSize: 32,
            secondaryFontSize: 16,
            showPlusSign: true,
            mainColor: amountColor,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          LabelsEs.accountCodeLabel(mainLeg.accountCode),
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: muted,
          ),
        ),
      ],
    );
  }
}

class _HeroInlineStat extends StatelessWidget {
  const _HeroInlineStat({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 11.5, color: muted)),
        const SizedBox(height: 2),
        Text(
          value,
          style: tabularStyle(
            const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}

class _RemittancePersonBlock extends StatelessWidget {
  const _RemittancePersonBlock({
    required this.icon,
    required this.label,
    this.entityId,
    this.isRecipient = false,
    this.name,
    this.subtitle = '',
    this.phone,
    this.whatsappMessage = '',
  });

  final IconData icon;
  final String label;
  final String? entityId;
  final bool isRecipient;
  final String? name;
  final String subtitle;
  final String? phone;
  final String whatsappMessage;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ContactAvatar(
          id: entityId ?? '',
          hasAvatar: entityId != null && entityId!.isNotEmpty,
          isRecipient: isRecipient,
          size: 40,
          borderRadius: 10,
          iconSize: 20,
          backgroundColor: Theme.of(context).colorScheme.surface,
          fallbackIconData: icon,
          enableTapZoom: true,
          zoomTitle: name,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: muted,
                ),
              ),
              if (name != null && name!.isNotEmpty) ...[
                const SizedBox(height: 1),
                Text(
                  name!,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
              if (subtitle.trim().isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: muted,
                  ),
                ),
              ],
              if (phone != null && phone!.trim().isNotEmpty) ...[
                const SizedBox(height: 5),
                PhoneContactRow(
                  phone: phone!,
                  contactName: name,
                  whatsappMessage: whatsappMessage,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _MetaInfoLine extends StatelessWidget {
  const _MetaInfoLine({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: muted),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: muted,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                value,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _OperationalBlockCard extends StatelessWidget {
  const _OperationalBlockCard({
    required this.attachments,
    required this.bytesCache,
    required this.loadingIds,
    required this.errors,
    this.showProminentAttachButton = false,
    this.actionBusy = false,
    required this.onAddPhoto,
    required this.onRetryImage,
    required this.onTapImage,
    required this.onDownloadOther,
    required this.comments,
    required this.commentCtrl,
    required this.sendingComment,
    required this.onSendComment,
  });

  final List<AttachmentModel> attachments;
  final Map<String, Uint8List> bytesCache;
  final Set<String> loadingIds;
  final Map<String, String> errors;
  final bool showProminentAttachButton;
  final bool actionBusy;
  final VoidCallback onAddPhoto;
  final void Function(AttachmentModel att) onRetryImage;
  final void Function(AttachmentModel att, Uint8List bytes) onTapImage;
  final void Function(AttachmentModel att) onDownloadOther;
  final List<CommentModel> comments;
  final TextEditingController commentCtrl;
  final bool sendingComment;
  final VoidCallback onSendComment;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    final accent = AppTheme.accentColor(context);
    final isNarrow = MediaQuery.sizeOf(context).width < 430;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: AppTheme.cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Pruebas adjuntas (solo visible si ya existen fotos/comprobantes subidos)
          if (attachments.isNotEmpty) ...[
            Row(
              children: [
                Icon(Icons.photo_library_outlined, size: 18, color: accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Pruebas adjuntas (${attachments.length})',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (!showProminentAttachButton)
                  TextButton.icon(
                    onPressed: actionBusy ? null : onAddPhoto,
                    icon: const Icon(Icons.add_a_photo_rounded, size: 17),
                    label: const Text('Adjuntar'),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                const spacing = 12.0;
                final isMobile = MediaQuery.sizeOf(context).width < 480;
                final double itemWidth;
                if (isMobile) {
                  itemWidth = attachments.length == 1
                      ? constraints.maxWidth
                      : ((constraints.maxWidth - spacing) / 2).floorToDouble();
                } else {
                  itemWidth = 210;
                }
                final imageHeight =
                    isMobile && attachments.length == 1 ? 180.0 : 140.0;

                return Wrap(
                  spacing: spacing,
                  runSpacing: spacing,
                  children: attachments.map((att) {
                    final bytes = bytesCache[att.id];
                    final loading = loadingIds.contains(att.id);
                    final err = errors[att.id];
                    final kb = (att.sizeBytes / 1024).toStringAsFixed(0);

                    return SizedBox(
                      width: itemWidth,
                      child: Container(
                        decoration: BoxDecoration(
                          color: AppTheme.subtleSurface(context),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: AppTheme.borderColor(context),
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (att.isImage)
                              SizedBox(
                                height: imageHeight,
                                width: double.infinity,
                                child: bytes != null
                                    ? InkWell(
                                        onTap: () => onTapImage(att, bytes),
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: [
                                            Image.memory(
                                              bytes,
                                              fit: BoxFit.cover,
                                            ),
                                            Positioned(
                                              right: 6,
                                              bottom: 6,
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.all(5),
                                                decoration: BoxDecoration(
                                                  color: Colors.black
                                                      .withAlpha(150),
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                ),
                                                child: const Icon(
                                                  Icons.zoom_in_rounded,
                                                  size: 16,
                                                  color: Colors.white,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      )
                                    : loading
                                        ? const Center(
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : Center(
                                            child: Padding(
                                              padding: const EdgeInsets.all(10),
                                              child: Column(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Text(
                                                    err ?? 'Error al cargar',
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      color: muted,
                                                    ),
                                                    textAlign: TextAlign.center,
                                                  ),
                                                  TextButton(
                                                    onPressed: () =>
                                                        onRetryImage(att),
                                                    child:
                                                        const Text('Reintentar'),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                              )
                            else
                              InkWell(
                                onTap: loading
                                    ? null
                                    : () => onDownloadOther(att),
                                child: SizedBox(
                                  height: 92,
                                  width: double.infinity,
                                  child: Center(
                                    child: loading
                                        ? const CircularProgressIndicator(
                                            strokeWidth: 2,
                                          )
                                        : const Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.picture_as_pdf_rounded,
                                                size: 32,
                                                color: AppColors.danger,
                                              ),
                                              SizedBox(height: 6),
                                              Text(
                                                'Descargar archivo',
                                                style: TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                  fontSize: 12.5,
                                                ),
                                              ),
                                            ],
                                          ),
                                  ),
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.all(10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    att.originalName,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 12.5,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  if (att.caption != null &&
                                      att.caption!.trim().isNotEmpty) ...[
                                    const SizedBox(height: 3),
                                    Text(
                                      att.caption!,
                                      style: const TextStyle(fontSize: 12),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                  const SizedBox(height: 4),
                                  Text(
                                    '${att.uploadedBy.displayName} · $kb KB · ${formatDateTimeEs(att.createdAt)}',
                                    style: TextStyle(fontSize: 11, color: muted),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                );
              },
            ),
            const SizedBox(height: 18),
            const Divider(height: 1),
            const SizedBox(height: 16),
          ],

          // Comentarios
          Row(
            children: [
              Icon(Icons.chat_bubble_outline_rounded, size: 18, color: accent),
              const SizedBox(width: 8),
              Text(
                'Comentarios (${comments.length})',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (comments.isEmpty)
            Text(
              'Sin comentarios aún.',
              style: TextStyle(fontSize: 13, color: muted),
            )
          else
            Column(
              children: [
                for (var i = 0; i < comments.length; i++) ...[
                  if (i > 0) const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppTheme.subtleSurface(context),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppTheme.borderColor(context)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _formatUserWithRole(comments[i].author),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            Text(
                              formatDateTimeEs(comments[i].createdAt),
                              style: TextStyle(fontSize: 11.5, color: muted),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(comments[i].body),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: commentCtrl,
                  enabled: !sendingComment,
                  minLines: 1,
                  maxLines: 3,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => onSendComment(),
                  decoration: const InputDecoration(
                    labelText: 'Nuevo comentario',
                    hintText: 'Escribe una nota para el registro...',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              if (isNarrow)
                SizedBox(
                  width: 44,
                  height: 44,
                  child: IconButton.filled(
                    tooltip: 'Enviar',
                    onPressed: sendingComment ? null : onSendComment,
                    style: IconButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: Theme.of(context).colorScheme.onPrimary,
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(44, 44),
                      fixedSize: const Size(44, 44),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: sendingComment
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Theme.of(context).colorScheme.onPrimary,
                            ),
                          )
                        : const Icon(Icons.send_rounded, size: 20),
                  ),
                )
              else
                FilledButton.icon(
                  onPressed: sendingComment ? null : onSendComment,
                  icon: sendingComment
                      ? SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Theme.of(context).colorScheme.onPrimary,
                          ),
                        )
                      : const Icon(Icons.send_rounded, size: 17),
                  label: const Text('Enviar'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PendingActionFooterCard extends ConsumerWidget {
  const _PendingActionFooterCard({
    required this.operation,
    required this.actionBusy,
    required this.onConfirm,
    required this.onHold,
    required this.onSettleDeposit,
    required this.onCancel,
  });

  final OperationModel operation;
  final bool actionBusy;
  final VoidCallback onConfirm;
  final VoidCallback onHold;
  final VoidCallback onSettleDeposit;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authProvider).user;
    final canHold = operation.isPending &&
        (operation.opType == 'moto_rental_foreign' ||
            operation.opType == 'security_deposit');
    final canConfirm = operation.isPending ||
        (operation.isHeld && operation.opType != 'security_deposit');
    final canSettle =
        operation.opType == 'security_deposit' && operation.isHeld;
    final hideCancelForPartnerRemittance =
        operation.opType == 'remittance' && user?.isPartner == true;
    final canCancel = (operation.isPending || operation.isHeld) &&
        user != null &&
        !hideCancelForPartnerRemittance &&
        (user.isAdmin || operation.createdBy.id == user.id);

    if (!canConfirm && !canHold && !canSettle && !canCancel) {
      return const SizedBox.shrink();
    }

    final primaryLabel = operation.opType == 'remittance'
        ? 'Marcar como entregada'
        : 'Confirmar operación';

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          border: Border(
            top: BorderSide(color: AppTheme.borderColor(context), width: 1),
          ),
        ),
        child: SafeArea(
          top: false,
          child: Center(
            heightFactor: 1.0,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 880),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (canConfirm)
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: actionBusy ? null : onConfirm,
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          icon: actionBusy
                              ? SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color:
                                        Theme.of(context).colorScheme.onPrimary,
                                  ),
                                )
                              : const Icon(
                                  Icons.check_circle_outline_rounded,
                                  size: 20,
                                ),
                          label: Text(
                            actionBusy ? 'Confirmando...' : primaryLabel,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    if (canSettle) ...[
                      if (canConfirm) const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: actionBusy ? null : onSettleDeposit,
                          style: FilledButton.styleFrom(
                            backgroundColor: AppTheme.warningColor(context),
                            foregroundColor:
                                Theme.of(context).brightness == Brightness.dark
                                    ? const Color(0xFF1F1600)
                                    : Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          icon: const Icon(Icons.shield_rounded, size: 20),
                          label: const Text(
                            'Liquidar depósito',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (canHold || canCancel) ...[
                      if (canConfirm || canSettle) const SizedBox(height: 8),
                      Row(
                        children: [
                          if (canHold)
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: actionBusy ? null : onHold,
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                ),
                                icon: const Icon(
                                  Icons.lock_clock_rounded,
                                  size: 17,
                                ),
                                label: const Text(
                                  'Pasar a retenido',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          if (canHold && canCancel) const SizedBox(width: 8),
                          if (canCancel)
                            Expanded(
                              child: TextButton.icon(
                                onPressed: actionBusy ? null : onCancel,
                                style: TextButton.styleFrom(
                                  foregroundColor: AppColors.danger,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                ),
                                icon: const Icon(
                                  Icons.cancel_outlined,
                                  size: 17,
                                ),
                                label: Text(
                                  canHold ? 'Cancelar' : 'Cancelar operación',
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DetailsAndAuditExpansionCard extends StatelessWidget {
  const _DetailsAndAuditExpansionCard({required this.detail});

  final OperationDetailModel detail;

  String _payloadSummaryEs(AuditEventModel evt) {
    final p = evt.payload;
    if (p.isEmpty) return '';
    final parts = <String>[];

    final reason = p['reason']?.toString();
    if (reason != null && reason.trim().isNotEmpty) {
      parts.add('Motivo: $reason');
    }
    final dmgReason = p['damage_reason']?.toString();
    if (dmgReason != null && dmgReason.trim().isNotEmpty) {
      parts.add('Daño: $dmgReason');
    }
    final dmgAmt = p['damage_amount']?.toString();
    if (dmgAmt != null && dmgAmt.trim().isNotEmpty) {
      parts.add('Cobro daños: $dmgAmt');
    }
    final refAmt = p['refund_amount']?.toString();
    if (refAmt != null && refAmt.trim().isNotEmpty) {
      parts.add('Devolución: $refAmt');
    }
    final overrideAmt = p['to_amount_override']?.toString();
    if (overrideAmt != null && overrideAmt.trim().isNotEmpty) {
      parts.add('Monto ajustado: $overrideAmt');
    }
    final originalName = p['original_name']?.toString();
    if (originalName != null && originalName.trim().isNotEmpty) {
      parts.add('Archivo: $originalName');
    }
    final comment = p['comment']?.toString();
    if (comment != null && comment.trim().isNotEmpty) {
      parts.add('Nota: $comment');
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final op = detail.operation;
    final muted = AppTheme.mutedText(context);
    final accent = AppTheme.accentColor(context);

    return Container(
      decoration: AppTheme.cardDecoration(context),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: false,
          tilePadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
          childrenPadding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
          leading: Icon(Icons.history_rounded, size: 20, color: accent),
          title: const Text(
            'Detalles y auditoría',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          subtitle: Text(
            'Fechas, firmas, operaciones vinculadas e historial',
            style: TextStyle(fontSize: 12, color: muted),
          ),
          children: [
            const Divider(height: 1),
            const SizedBox(height: 14),
            // Fechas y unidad
            Wrap(
              spacing: 24,
              runSpacing: 10,
              children: [
                _InfoBlock(
                  label: 'Negocio',
                  value: LabelsEs.businessUnitLabel(op.businessUnit),
                ),
                _InfoBlock(
                  label: 'Fecha efectiva',
                  value: formatDateTimeEs(op.effectiveAt),
                ),
                _InfoBlock(
                  label: 'Registrada',
                  value: formatDateTimeEs(op.createdAt),
                ),
              ],
            ),

            // Firmas
            const SizedBox(height: 16),
            Text(
              'Firmas de control',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: muted,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 24,
              runSpacing: 10,
              children: [
                _SignatureTile(
                  label: 'Creó',
                  user: op.createdBy,
                  timestamp: op.createdAt,
                ),
                if (op.confirmedBy != null)
                  _SignatureTile(
                    label: 'Confirmó',
                    user: op.confirmedBy!,
                    timestamp: op.confirmedAt,
                  ),
                if (op.reviewedBy != null)
                  _SignatureTile(
                    label: 'Revisó',
                    user: op.reviewedBy!,
                    timestamp: op.reviewedAt,
                  ),
                if (op.cancelledBy != null)
                  _SignatureTile(
                    label: 'Canceló',
                    user: op.cancelledBy!,
                    timestamp: op.cancelledAt,
                  ),
              ],
            ),

            // Operaciones vinculadas (padre, reversada, hijas)
            if (op.parentOperationId != null ||
                op.reversesOperationId != null ||
                detail.children.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text(
                'Operaciones vinculadas',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: muted,
                ),
              ),
              const SizedBox(height: 8),
              if (op.parentOperationId != null ||
                  op.reversesOperationId != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (op.parentOperationId != null)
                        ActionChip(
                          avatar: const Icon(
                            Icons.account_tree_rounded,
                            size: 16,
                          ),
                          label: const Text('Ver operación principal'),
                          onPressed: () => context
                              .push('/operations/${op.parentOperationId}'),
                        ),
                      if (op.reversesOperationId != null)
                        ActionChip(
                          avatar: const Icon(Icons.undo_rounded, size: 16),
                          label: const Text('Ver operación reversada'),
                          onPressed: () => context
                              .push('/operations/${op.reversesOperationId}'),
                        ),
                    ],
                  ),
                ),
              for (var i = 0; i < detail.children.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                OperationCard(
                  operation: detail.children[i],
                  onTap: () =>
                      context.push('/operations/${detail.children[i].id}'),
                ),
              ],
            ],

            // Historial de eventos de auditoría
            const SizedBox(height: 16),
            Text(
              'Historial de auditoría',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: muted,
              ),
            ),
            const SizedBox(height: 8),
            if (detail.auditEvents.isEmpty)
              Text('Sin eventos registrados.', style: TextStyle(color: muted))
            else
              Column(
                children: [
                  for (var i = 0; i < detail.auditEvents.length; i++) ...[
                    if (i > 0) const Divider(height: 14),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          margin: const EdgeInsets.only(top: 6),
                          decoration: BoxDecoration(
                            color: accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                children: [
                                  Text(
                                    LabelsEs.auditEventLabel(
                                      detail.auditEvents[i].eventType,
                                    ),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13,
                                    ),
                                  ),
                                  Text(
                                    'por ${detail.auditEvents[i].actor.displayName}',
                                    style:
                                        TextStyle(fontSize: 12.5, color: muted),
                                  ),
                                ],
                              ),
                              if (_payloadSummaryEs(detail.auditEvents[i])
                                  .isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  _payloadSummaryEs(detail.auditEvents[i]),
                                  style: const TextStyle(fontSize: 12.5),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          formatDateTimeEs(detail.auditEvents[i].createdAt),
                          style: TextStyle(fontSize: 11.5, color: muted),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _InfoBlock extends StatelessWidget {
  const _InfoBlock({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 11.5, color: muted)),
        const SizedBox(height: 2),
        Text(
          value,
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

String _formatUserWithRole(UserRef user) {
  final roleLabel = LabelsEs.userRoleLabel(user.role);
  if (user.displayName.trim().toLowerCase() == roleLabel.trim().toLowerCase()) {
    return user.displayName;
  }
  return '${user.displayName} ($roleLabel)';
}

class _SignatureTile extends StatelessWidget {
  const _SignatureTile({
    required this.label,
    required this.user,
    this.timestamp,
  });

  final String label;
  final UserRef user;
  final DateTime? timestamp;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: muted,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          _formatUserWithRole(user),
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
        ),
        if (timestamp != null)
          Text(
            formatDateTimeEs(timestamp!),
            style: TextStyle(fontSize: 11.5, color: muted),
          ),
      ],
    );
  }
}

String _formatOperationAmountsForMessage(OperationModel op) {
  if (op.legs.isEmpty) return '';
  return op.legs
      .map(
        (l) => formatMoney(
          parseDecimal(l.amount).abs().toStringAsFixed(2),
          l.currency,
        ),
      )
      .join(' + ');
}

String _buildRecipientWhatsAppMessage({
  required OperationModel operation,
  String? recipient,
  String? clientName,
  String? municipality,
}) {
  final refCode = operation.remittanceCode ?? '#${operation.folio}';
  final amounts = _formatOperationAmountsForMessage(operation);
  final greeting =
      recipient != null && recipient.isNotEmpty ? 'Hola $recipient' : 'Hola';
  final fromPart = clientName != null && clientName.isNotEmpty
      ? ' de parte de $clientName'
      : '';
  final amountPart = amounts.isNotEmpty ? ' por $amounts' : '';
  final placePart = municipality != null && municipality.isNotEmpty
      ? ' para entregar en $municipality'
      : '';
  return '$greeting, le escribo respecto a la remesa $refCode$fromPart$amountPart$placePart. ¿En qué horario podemos coordinar la entrega?';
}

String _buildClientWhatsAppMessage({
  required OperationModel operation,
  String? clientName,
  String? recipient,
}) {
  final refCode = operation.remittanceCode ?? '#${operation.folio}';
  final amounts = _formatOperationAmountsForMessage(operation);
  final greeting = clientName != null && clientName.isNotEmpty
      ? 'Hola $clientName'
      : 'Hola';
  final destPart =
      recipient != null && recipient.isNotEmpty ? ' para $recipient' : '';
  final amountPart = amounts.isNotEmpty ? ' por $amounts' : '';
  if (operation.status == 'completed') {
    return '$greeting, feliz día. Le confirmo que su remesa $refCode$destPart$amountPart fue entregada satisfactoriamente. ¡Gracias por su confianza!';
  }
  return '$greeting, le escribo sobre su remesa $refCode$destPart$amountPart (en proceso de entrega).';
}
