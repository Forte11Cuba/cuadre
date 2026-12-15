import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/api_client.dart';
import '../../core/formatters.dart';
import '../../core/labels_es.dart';
import '../../core/theme.dart';
import '../../core/whatsapp_logo.dart';
import '../../core/whatsapp_share.dart';
import '../../models/operation_models.dart';

const int _maxUploadBytes = 20 * 1024 * 1024;
const int _targetMobileBytes = 250 * 1024;

/// Archivo de imagen preparado para subir como prueba/comprobante.
class PickedAttachmentData {
  const PickedAttachmentData({
    required this.bytes,
    required this.filename,
    required this.mimeType,
  });

  final Uint8List bytes;
  final String filename;
  final String mimeType;

  String get readableSize {
    if (bytes.length < 1024) return '${bytes.length} B';
    final kb = bytes.length / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(0)} KB';
    return '${(kb / 1024).toStringAsFixed(2)} MB';
  }
}

/// Excepción controlada para errores de selección o compresión de imagen.
class AttachmentPickException implements Exception {
  const AttachmentPickException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Selecciona una foto desde cámara o galería y la prepara según plataforma.
Future<PickedAttachmentData?> pickAndPreparePhoto({
  required ImageSource source,
}) async {
  final picker = ImagePicker();
  XFile? picked;
  try {
    picked = await picker.pickImage(
      source: source,
      maxWidth: 1400,
      maxHeight: 1400,
      imageQuality: 80,
    );
  } catch (_) {
    throw AttachmentPickException(
      source == ImageSource.camera
          ? 'No se pudo abrir la cámara en este dispositivo. Intenta desde galería.'
          : 'No se pudo abrir la galería de imágenes.',
    );
  }

  if (picked == null) return null;

  final rawBytes = await picked.readAsBytes();
  if (rawBytes.isEmpty) {
    throw const AttachmentPickException('La imagen seleccionada está vacía.');
  }

  if (kIsWeb) {
    if (rawBytes.length > _maxUploadBytes) {
      throw const AttachmentPickException(
        'La imagen supera el tamaño máximo permitido de 20 MB.',
      );
    }
    final resolved = _resolveWebMimeAndFilename(picked.name, picked.mimeType);
    return PickedAttachmentData(
      bytes: rawBytes,
      filename: resolved.$2,
      mimeType: resolved.$1,
    );
  }

  // En móvil: comprimir a 1280px y calidad 75 intentando bajar de 250 KB.
  Uint8List compressed;
  try {
    compressed = await FlutterImageCompress.compressWithList(
      rawBytes,
      minWidth: 1280,
      minHeight: 1280,
      quality: 75,
      format: CompressFormat.jpeg,
    );

    if (compressed.length > _targetMobileBytes) {
      final secondPass = await FlutterImageCompress.compressWithList(
        compressed,
        minWidth: 1024,
        minHeight: 1024,
        quality: 58,
        format: CompressFormat.jpeg,
      );
      if (secondPass.isNotEmpty && secondPass.length < compressed.length) {
        compressed = secondPass;
      }
    }
  } catch (_) {
    if (rawBytes.length > _maxUploadBytes) {
      throw const AttachmentPickException(
        'No se pudo comprimir la imagen y supera el límite de 20 MB.',
      );
    }
    compressed = rawBytes;
  }

  if (compressed.length > _maxUploadBytes) {
    throw const AttachmentPickException(
      'La imagen comprimida aún supera el máximo permitido de 20 MB.',
    );
  }

  final baseName = _stripExtension(picked.name);
  final safeName = baseName.isEmpty ? 'comprobante' : baseName;
  return PickedAttachmentData(
    bytes: compressed,
    filename: '$safeName.jpg',
    mimeType: 'image/jpeg',
  );
}

(String, String) _resolveWebMimeAndFilename(String name, String? mime) {
  final lowerName = name.toLowerCase();
  final lowerMime = (mime ?? '').toLowerCase();

  if (lowerMime.contains('png') || lowerName.endsWith('.png')) {
    return ('image/png', lowerName.endsWith('.png') ? name : 'comprobante.png');
  }
  if (lowerMime.contains('webp') || lowerName.endsWith('.webp')) {
    return (
      'image/webp',
      lowerName.endsWith('.webp') ? name : 'comprobante.webp',
    );
  }
  final safeBase = _stripExtension(name);
  return (
    'image/jpeg',
    '${safeBase.isEmpty ? 'comprobante' : safeBase}.jpg',
  );
}

String _stripExtension(String filename) {
  final dotIdx = filename.lastIndexOf('.');
  if (dotIdx <= 0) return filename.trim();
  return filename.substring(0, dotIdx).trim();
}

/// Llamadas HTTP de ciclo de vida, pruebas y comentarios sobre operaciones.
abstract final class OperationActionsApi {
  static Future<AttachmentModel> uploadAttachment(
    Dio dio,
    String operationId,
    PickedAttachmentData data, {
    String? caption,
  }) async {
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(
        data.bytes,
        filename: data.filename,
        contentType: DioMediaType.parse(data.mimeType),
      ),
      if (caption != null && caption.trim().isNotEmpty)
        'caption': caption.trim(),
    });

    final resp = await dio.post<Map<String, dynamic>>(
      '/api/operations/$operationId/attachments',
      data: formData,
    );
    return AttachmentModel.fromJson(resp.data!);
  }

  static Future<OperationModel> holdOperation(
    Dio dio,
    String operationId,
  ) async {
    final resp = await dio.post<Map<String, dynamic>>(
      '/api/operations/$operationId/hold',
    );
    return OperationModel.fromJson(resp.data!);
  }

  static Future<OperationModel> confirmOperation(
    Dio dio,
    String operationId, {
    bool confirmChildren = true,
    String? toAmountOverride,
    String? comment,
  }) async {
    final resp = await dio.post<Map<String, dynamic>>(
      '/api/operations/$operationId/confirm',
      data: {
        'confirm_children': confirmChildren,
        if (toAmountOverride != null) 'to_amount_override': toAmountOverride,
        if (comment != null && comment.trim().isNotEmpty)
          'comment': comment.trim(),
      },
    );
    return OperationModel.fromJson(resp.data!);
  }

  static Future<OperationModel> settleDeposit(
    Dio dio,
    String operationId, {
    required String damageAmount,
    required String refundAccountCode,
    String? damageReason,
  }) async {
    final resp = await dio.post<Map<String, dynamic>>(
      '/api/operations/$operationId/settle-deposit',
      data: {
        'damage_amount': damageAmount,
        'refund_account_code': refundAccountCode,
        if (damageReason != null && damageReason.trim().isNotEmpty)
          'damage_reason': damageReason.trim(),
      },
    );
    return OperationModel.fromJson(resp.data!);
  }

  static Future<OperationModel> reviewOperation(
    Dio dio,
    String operationId,
  ) async {
    final resp = await dio.post<Map<String, dynamic>>(
      '/api/operations/$operationId/review',
    );
    return OperationModel.fromJson(resp.data!);
  }

  static Future<OperationModel> cancelOperation(
    Dio dio,
    String operationId, {
    required String reason,
  }) async {
    final resp = await dio.post<Map<String, dynamic>>(
      '/api/operations/$operationId/cancel',
      data: {'reason': reason.trim()},
    );
    return OperationModel.fromJson(resp.data!);
  }

  static Future<OperationModel> reverseOperation(
    Dio dio,
    String operationId, {
    required String reason,
  }) async {
    final resp = await dio.post<Map<String, dynamic>>(
      '/api/operations/$operationId/reverse',
      data: {'reason': reason.trim()},
    );
    return OperationModel.fromJson(resp.data!);
  }

  static Future<CommentModel> addComment(
    Dio dio,
    String operationId, {
    required String body,
  }) async {
    final resp = await dio.post<Map<String, dynamic>>(
      '/api/operations/$operationId/comments',
      data: {'body': body.trim()},
    );
    return CommentModel.fromJson(resp.data!);
  }
}

void showAppSnackBar(
  BuildContext context,
  String message, {
  bool isError = false,
}) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? AppColors.danger : null,
      ),
    );
}

/// Diálogo modal para confirmar una operación:
/// - Para `remittance`: foto opcional (cámara/galería + compresión) con aviso de "Sin prueba".
/// - Para `swap` pendiente: permite ajustar `to_amount_override`.
Future<bool> showConfirmOperationDialog(
  BuildContext context, {
  required Dio dio,
  required OperationModel operation,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _ConfirmOperationDialog(dio: dio, operation: operation),
  );
  return result ?? false;
}

class _ConfirmOperationDialog extends StatefulWidget {
  const _ConfirmOperationDialog({
    required this.dio,
    required this.operation,
  });

  final Dio dio;
  final OperationModel operation;

  @override
  State<_ConfirmOperationDialog> createState() =>
      _ConfirmOperationDialogState();
}

class _ConfirmOperationDialogState extends State<_ConfirmOperationDialog> {
  final _formKey = GlobalKey<FormState>();
  final _commentCtrl = TextEditingController();
  late final TextEditingController _toAmountCtrl;

  PickedAttachmentData? _selectedPhoto;
  bool _pickingPhoto = false;
  bool _submitting = false;
  String? _errorText;

  bool get _isRemittance => widget.operation.opType == 'remittance';
  bool get _isPendingSwap =>
      widget.operation.opType == 'swap' && widget.operation.isPending;

  OperationLegModel? get _swapOutLeg {
    for (final leg in widget.operation.legs) {
      if (leg.legKind == 'swap_out') return leg;
    }
    return null;
  }

  OperationLegModel? get _swapInLeg {
    for (final leg in widget.operation.legs) {
      if (leg.legKind == 'swap_in') return leg;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    final initialTo = _swapInLeg?.amount ?? '';
    _toAmountCtrl = TextEditingController(
      text: initialTo.startsWith('-') ? initialTo.substring(1) : initialTo,
    );
  }

  @override
  void dispose() {
    _commentCtrl.dispose();
    _toAmountCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto(ImageSource source) async {
    setState(() {
      _pickingPhoto = true;
      _errorText = null;
    });
    try {
      final photo = await pickAndPreparePhoto(source: source);
      if (mounted && photo != null) {
        setState(() => _selectedPhoto = photo);
      }
    } on AttachmentPickException catch (e) {
      if (mounted) {
        setState(() => _errorText = e.message);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _errorText = 'No se pudo procesar la fotografía seleccionada.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _pickingPhoto = false);
      }
    }
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? true)) return;

    setState(() {
      _submitting = true;
      _errorText = null;
    });

    try {
      if (_isRemittance && _selectedPhoto != null) {
        await OperationActionsApi.uploadAttachment(
          widget.dio,
          widget.operation.id,
          _selectedPhoto!,
        );
      }

      String? toAmountOverride;
      if (_isPendingSwap) {
        final parsed = tryParseDecimal(_toAmountCtrl.text);
        if (parsed != null) {
          toAmountOverride = parsed.toStringAsFixed(2);
        }
      }

      await OperationActionsApi.confirmOperation(
        widget.dio,
        widget.operation.id,
        confirmChildren: true,
        toAmountOverride: toAmountOverride,
        comment: _commentCtrl.text,
      );

      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errorText = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errorText = 'No se pudo confirmar la operación. Intenta nuevamente.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final op = widget.operation;
    final muted = AppTheme.mutedText(context);
    final swapOut = _swapOutLeg;
    final swapIn = _swapInLeg;

    return AlertDialog(
      title: Text('Confirmar #${op.folio}'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${LabelsEs.opTypeLabel(op.opType)} · ${op.description}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (op.childrenSummary.isNotEmpty &&
                    op.opType != 'moto_rental_foreign') ...[
                  const SizedBox(height: 6),
                  Text(
                    'También se confirmarán las operaciones vinculadas pendientes.',
                    style: TextStyle(fontSize: 12.5, color: muted),
                  ),
                ],
                if (_isRemittance) ...[
                  const SizedBox(height: 14),
                  const Text(
                    'Comprobante de entrega (opcional)',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 44,
                          child: OutlinedButton.icon(
                            onPressed: (_pickingPhoto || _submitting)
                                ? null
                                : () => _pickPhoto(ImageSource.camera),
                            style: OutlinedButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                            ),
                            icon: const Icon(Icons.camera_alt_rounded, size: 18),
                            label: const Text(
                              'Tomar foto',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SizedBox(
                          height: 44,
                          child: OutlinedButton.icon(
                            onPressed: (_pickingPhoto || _submitting)
                                ? null
                                : () => _pickPhoto(ImageSource.gallery),
                            style: OutlinedButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                            ),
                            icon: const Icon(
                              Icons.photo_library_rounded,
                              size: 18,
                            ),
                            label: const Text(
                              'Galería',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_pickingPhoto) ...[
                    const SizedBox(height: 10),
                    const LinearProgressIndicator(),
                  ],
                  const SizedBox(height: 10),
                  if (_selectedPhoto != null)
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppColors.income.withAlpha(110),
                        ),
                        color: AppColors.income.withAlpha(20),
                      ),
                      child: Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.memory(
                              _selectedPhoto!.bytes,
                              width: 64,
                              height: 64,
                              fit: BoxFit.cover,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _selectedPhoto!.filename,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Lista para subir (${_selectedPhoto!.readableSize})',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.income,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Quitar foto',
                            onPressed: _submitting
                                ? null
                                : () => setState(() => _selectedPhoto = null),
                            icon: const Icon(Icons.close_rounded, size: 18),
                          ),
                        ],
                      ),
                    )
                  else
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.warning.withAlpha(26),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppColors.warning.withAlpha(100),
                        ),
                      ),
                      child: const Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 18,
                            color: AppColors.warning,
                          ),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Sin foto quedará marcada como Sin prueba',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: AppColors.warning,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                if (_isPendingSwap && swapIn != null) ...[
                  const SizedBox(height: 14),
                  if (swapOut != null) ...[
                    Text(
                      'Salida: ${LabelsEs.accountCodeLabel(swapOut.accountCode)} ${formatMoney(swapOut.amount, swapOut.currency)}',
                      style: tabularStyle(
                        TextStyle(fontSize: 13, color: muted),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  TextFormField(
                    controller: _toAmountCtrl,
                    enabled: !_submitting,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    style: tabularStyle(),
                    decoration: InputDecoration(
                      labelText:
                          'Monto final recibido (${LabelsEs.accountCodeLabel(swapIn.accountCode)})',
                      suffixText: swapIn.currency,
                    ),
                    validator: (val) {
                      final parsed = tryParseDecimal(val);
                      if (parsed == null || parsed <= 0) {
                        return 'Ingresa un monto válido mayor que cero.';
                      }
                      return null;
                    },
                  ),
                ],
                const SizedBox(height: 14),
                TextFormField(
                  controller: _commentCtrl,
                  enabled: !_submitting,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Comentario opcional',
                    hintText: 'Nota sobre la confirmación...',
                  ),
                ),
                if (_errorText != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _errorText!,
                    style: const TextStyle(
                      color: AppColors.danger,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cerrar'),
        ),
        FilledButton.icon(
          onPressed: (_submitting || _pickingPhoto) ? null : _submit,
          icon: _submitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check_rounded, size: 18),
          label: Text(_submitting ? 'Confirmando...' : 'Confirmar'),
        ),
      ],
    );
  }
}

/// Diálogo modal para liquidar un depósito de garantía (`security_deposit` en `held`).
Future<bool> showSettleDepositDialog(
  BuildContext context, {
  required Dio dio,
  required OperationModel operation,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _SettleDepositDialog(dio: dio, operation: operation),
  );
  return result ?? false;
}

class _SettleDepositDialog extends StatefulWidget {
  const _SettleDepositDialog({
    required this.dio,
    required this.operation,
  });

  final Dio dio;
  final OperationModel operation;

  @override
  State<_SettleDepositDialog> createState() => _SettleDepositDialogState();
}

class _SettleDepositDialogState extends State<_SettleDepositDialog> {
  final _formKey = GlobalKey<FormState>();
  final _damageCtrl = TextEditingController(text: '0.00');
  final _reasonCtrl = TextEditingController();

  late String _refundAccountCode;
  bool _submitting = false;
  String? _errorText;

  double get _depositAmount {
    if (widget.operation.legs.isEmpty) return 0;
    return parseDecimal(widget.operation.legs.first.amount).abs();
  }

  String get _currency {
    if (widget.operation.legs.isEmpty) return 'USD';
    return widget.operation.legs.first.currency;
  }

  List<String> get _compatibleAccounts {
    if (_currency.toUpperCase() == 'CUP') {
      return const ['cup_cash', 'cup_card'];
    }
    return const ['usd_cash', 'usd_clasica'];
  }

  double get _damageValue {
    final parsed = tryParseDecimal(_damageCtrl.text) ?? 0;
    return parsed.clamp(0.0, _depositAmount);
  }

  double get _refundValue => (_depositAmount - _damageValue).clamp(0.0, _depositAmount);

  @override
  void initState() {
    super.initState();
    final legAccount = widget.operation.legs.isNotEmpty
        ? widget.operation.legs.first.accountCode
        : 'usd_cash';
    _refundAccountCode = _compatibleAccounts.contains(legAccount)
        ? legAccount
        : _compatibleAccounts.first;
  }

  @override
  void dispose() {
    _damageCtrl.dispose();
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() {
      _submitting = true;
      _errorText = null;
    });

    final damageParsed = (tryParseDecimal(_damageCtrl.text) ?? 0.0);

    try {
      await OperationActionsApi.settleDeposit(
        widget.dio,
        widget.operation.id,
        damageAmount: damageParsed.toStringAsFixed(2),
        refundAccountCode: _refundAccountCode,
        damageReason: damageParsed > 0 ? _reasonCtrl.text : null,
      );
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errorText = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errorText = 'No se pudo liquidar el depósito.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final depositFormatted =
        formatMoney(_depositAmount.toStringAsFixed(2), _currency);
    final refundFormatted =
        formatMoney(_refundValue.toStringAsFixed(2), _currency);

    return AlertDialog(
      title: Text('Liquidar depósito #${widget.operation.folio}'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.warning.withAlpha(24),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: AppColors.warning.withAlpha(90),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Depósito retenido:',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        depositFormatted,
                        style: tabularStyle(
                          const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            color: AppColors.warning,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _damageCtrl,
                  enabled: !_submitting,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  style: tabularStyle(),
                  decoration: InputDecoration(
                    labelText: 'Monto a cobrar por daños / seguro',
                    suffixText: _currency,
                  ),
                  onChanged: (_) => setState(() {}),
                  validator: (val) {
                    final parsed = tryParseDecimal(val);
                    if (parsed == null || parsed < 0) {
                      return 'Ingresa un monto igual o mayor a 0.00.';
                    }
                    if (parsed > _depositAmount) {
                      return 'No puede superar el depósito ($depositFormatted).';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.income.withAlpha(22),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: AppColors.income.withAlpha(90),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Expanded(
                        child: Text(
                          'Monto a devolver al cliente:',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Text(
                        refundFormatted,
                        style: tabularStyle(
                          const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                            color: AppColors.income,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: _refundAccountCode,
                  decoration: const InputDecoration(
                    labelText: 'Caja de devolución',
                  ),
                  items: _compatibleAccounts.map((code) {
                    return DropdownMenuItem(
                      value: code,
                      child: Text(LabelsEs.accountCodeLabel(code)),
                    );
                  }).toList(),
                  onChanged: _submitting
                      ? null
                      : (v) {
                          if (v != null) {
                            setState(() => _refundAccountCode = v);
                          }
                        },
                ),
                if ((tryParseDecimal(_damageCtrl.text) ?? 0) > 0) ...[
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _reasonCtrl,
                    enabled: !_submitting,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Motivo del daño / cobro',
                      hintText: 'Ej. Espejo roto o raspones en carenado...',
                    ),
                    validator: (val) {
                      final dmg = tryParseDecimal(_damageCtrl.text) ?? 0;
                      if (dmg > 0 && (val == null || val.trim().isEmpty)) {
                        return 'Indica el motivo del cobro por daños.';
                      }
                      return null;
                    },
                  ),
                ],
                if (_errorText != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _errorText!,
                    style: const TextStyle(
                      color: AppColors.danger,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        FilledButton.icon(
          onPressed: _submitting ? null : _submit,
          icon: _submitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.task_alt_rounded, size: 18),
          label: Text(_submitting ? 'Liquidando...' : 'Liquidar depósito'),
        ),
      ],
    );
  }
}

/// Diálogo genérico con motivo obligatorio para Cancelar o Reversar una operación.
Future<bool> showReasonActionDialog(
  BuildContext context, {
  required String title,
  required String subtitle,
  required String confirmLabel,
  required Color confirmColor,
  required String hintText,
  required Future<void> Function(String reason) onSubmit,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _ReasonActionDialog(
      title: title,
      subtitle: subtitle,
      confirmLabel: confirmLabel,
      confirmColor: confirmColor,
      hintText: hintText,
      onSubmit: onSubmit,
    ),
  );
  return result ?? false;
}

class _ReasonActionDialog extends StatefulWidget {
  const _ReasonActionDialog({
    required this.title,
    required this.subtitle,
    required this.confirmLabel,
    required this.confirmColor,
    required this.hintText,
    required this.onSubmit,
  });

  final String title;
  final String subtitle;
  final String confirmLabel;
  final Color confirmColor;
  final String hintText;
  final Future<void> Function(String reason) onSubmit;

  @override
  State<_ReasonActionDialog> createState() => _ReasonActionDialogState();
}

class _ReasonActionDialogState extends State<_ReasonActionDialog> {
  final _formKey = GlobalKey<FormState>();
  final _reasonCtrl = TextEditingController();
  bool _submitting = false;
  String? _errorText;

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() {
      _submitting = true;
      _errorText = null;
    });

    try {
      await widget.onSubmit(_reasonCtrl.text.trim());
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errorText = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errorText = 'No se pudo completar la acción. Intenta nuevamente.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return AlertDialog(
      title: Text(widget.title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.subtitle, style: TextStyle(color: muted)),
              const SizedBox(height: 14),
              TextFormField(
                controller: _reasonCtrl,
                enabled: !_submitting,
                maxLines: 3,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: 'Motivo obligatorio',
                  hintText: widget.hintText,
                ),
                validator: (val) {
                  if (val == null || val.trim().isEmpty) {
                    return 'Debes indicar un motivo.';
                  }
                  return null;
                },
              ),
              if (_errorText != null) ...[
                const SizedBox(height: 10),
                Text(
                  _errorText!,
                  style: const TextStyle(
                    color: AppColors.danger,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cerrar'),
        ),
        FilledButton(
          onPressed: _submitting ? null : _submit,
          style: FilledButton.styleFrom(
            backgroundColor: widget.confirmColor,
            foregroundColor: Colors.white,
          ),
          child: Text(_submitting ? 'Procesando...' : widget.confirmLabel),
        ),
      ],
    );
  }
}

/// Diálogo modal para subir una foto/prueba en cualquier momento desde el detalle.
Future<bool> showUploadAttachmentDialog(
  BuildContext context, {
  required Dio dio,
  required String operationId,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) =>
        _UploadAttachmentDialog(dio: dio, operationId: operationId),
  );
  return result ?? false;
}

class _UploadAttachmentDialog extends StatefulWidget {
  const _UploadAttachmentDialog({
    required this.dio,
    required this.operationId,
  });

  final Dio dio;
  final String operationId;

  @override
  State<_UploadAttachmentDialog> createState() =>
      _UploadAttachmentDialogState();
}

class _UploadAttachmentDialogState extends State<_UploadAttachmentDialog> {
  final _captionCtrl = TextEditingController();
  PickedAttachmentData? _photo;
  bool _picking = false;
  bool _uploading = false;
  String? _errorText;

  @override
  void dispose() {
    _captionCtrl.dispose();
    super.dispose();
  }

  Future<void> _pick(ImageSource source) async {
    setState(() {
      _picking = true;
      _errorText = null;
    });
    try {
      final data = await pickAndPreparePhoto(source: source);
      if (mounted && data != null) {
        setState(() => _photo = data);
      }
    } on AttachmentPickException catch (e) {
      if (mounted) {
        setState(() => _errorText = e.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _errorText = 'No se pudo cargar la imagen.');
      }
    } finally {
      if (mounted) {
        setState(() => _picking = false);
      }
    }
  }

  Future<void> _upload() async {
    if (_photo == null) return;
    setState(() {
      _uploading = true;
      _errorText = null;
    });
    try {
      await OperationActionsApi.uploadAttachment(
        widget.dio,
        widget.operationId,
        _photo!,
        caption: _captionCtrl.text,
      );
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _uploading = false;
          _errorText = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _uploading = false;
          _errorText = 'No se pudo subir la prueba adjunta.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Adjuntar foto o prueba'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: (_picking || _uploading)
                        ? null
                        : () => _pick(ImageSource.camera),
                    icon: const Icon(Icons.camera_alt_rounded, size: 18),
                    label: const Text('Tomar foto'),
                  ),
                  OutlinedButton.icon(
                    onPressed: (_picking || _uploading)
                        ? null
                        : () => _pick(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library_rounded, size: 18),
                    label: const Text('Galería'),
                  ),
                ],
              ),
              if (_picking) ...[
                const SizedBox(height: 10),
                const LinearProgressIndicator(),
              ],
              if (_photo != null) ...[
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.memory(
                    _photo!.bytes,
                    height: 180,
                    width: double.infinity,
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '${_photo!.filename} · ${_photo!.readableSize}',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppTheme.mutedText(context),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _captionCtrl,
                enabled: !_uploading,
                decoration: const InputDecoration(
                  labelText: 'Descripción opcional',
                  hintText: 'Ej. Recibo firmado o foto del billete...',
                ),
              ),
              if (_errorText != null) ...[
                const SizedBox(height: 10),
                Text(
                  _errorText!,
                  style: const TextStyle(
                    color: AppColors.danger,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _uploading ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        FilledButton.icon(
          onPressed: (_photo == null || _uploading || _picking)
              ? null
              : _upload,
          icon: _uploading
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.cloud_upload_rounded, size: 18),
          label: Text(_uploading ? 'Subiendo...' : 'Subir prueba'),
        ),
      ],
    );
  }
}

/// Diálogo para editar y enviar por WhatsApp la confirmación de una remesa completada
/// junto con su foto de prueba adjunta si existe.
Future<void> showWhatsAppRemittanceDialog(
  BuildContext context,
  WidgetRef ref,
  OperationModel op, {
  List<AttachmentModel>? attachments,
  Map<String, Uint8List>? preloadedBytes,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => _WhatsAppRemittanceDialog(
      dio: ref.read(dioProvider),
      operation: op,
      attachments: attachments,
      preloadedBytes: preloadedBytes,
    ),
  );
}

class _WhatsAppRemittanceDialog extends StatefulWidget {
  const _WhatsAppRemittanceDialog({
    required this.dio,
    required this.operation,
    this.attachments,
    this.preloadedBytes,
  });

  final Dio dio;
  final OperationModel operation;
  final List<AttachmentModel>? attachments;
  final Map<String, Uint8List>? preloadedBytes;

  @override
  State<_WhatsAppRemittanceDialog> createState() =>
      _WhatsAppRemittanceDialogState();
}

class _WhatsAppRemittanceDialogState extends State<_WhatsAppRemittanceDialog> {
  late final TextEditingController _messageCtrl;

  AttachmentModel? _proofAttachment;
  Uint8List? _proofBytes;
  bool _loadingPhoto = false;
  bool _sending = false;
  String? _photoError;
  String? _actionError;

  String get _clientName =>
      (widget.operation.metadata['client_name'] ?? '').toString().trim();

  String? get _clientPhone {
    final raw =
        (widget.operation.metadata['client_phone'] ?? '').toString().trim();
    return raw.isEmpty ? null : raw;
  }

  String get _recipientName => (widget.operation.metadata['recipient'] ??
          widget.operation.metadata['recipient_name'] ??
          '')
      .toString()
      .trim();

  String get _remittanceCode =>
      widget.operation.remittanceCode ?? '#${widget.operation.folio}';

  String get _formattedAmounts {
    final legs = widget.operation.legs;
    if (legs.isEmpty) return '';
    return legs
        .map(
          (l) => formatMoney(
            parseDecimal(l.amount).abs().toStringAsFixed(2),
            l.currency,
          ),
        )
        .join(' + ');
  }

  @override
  void initState() {
    super.initState();
    final emisorLabel = _clientName.isNotEmpty ? _clientName : 'estimado/a';
    final destLabel =
        _recipientName.isNotEmpty ? _recipientName : 'su destinatario';
    final amountPart =
        _formattedAmounts.isNotEmpty ? ' por $_formattedAmounts' : '';
    _messageCtrl = TextEditingController(
      text:
          'Hola $emisorLabel, feliz día. Le confirmo que su remesa $_remittanceCode para $destLabel$amountPart fue entregada satisfactoriamente. ¡Gracias por su confianza!',
    );
    Future.microtask(_loadProofPhoto);
  }

  @override
  void dispose() {
    _messageCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadProofPhoto() async {
    AttachmentModel? target;
    final passed = widget.attachments;
    if (passed != null) {
      target = passed.where((a) => a.isImage).firstOrNull;
      if (target == null) return;
    } else if (widget.operation.attachmentsCount <= 0) {
      return;
    }

    if (mounted) {
      setState(() {
        _loadingPhoto = true;
        _photoError = null;
      });
    }

    try {
      if (target == null) {
        final resp = await widget.dio.get<Map<String, dynamic>>(
          '/api/operations/${widget.operation.id}',
        );
        final data = resp.data;
        if (data != null) {
          final detail = OperationDetailModel.fromJson(data);
          target = detail.attachments.where((a) => a.isImage).firstOrNull;
        }
      }

      if (target == null) {
        if (mounted) {
          setState(() => _loadingPhoto = false);
        }
        return;
      }

      final cached = widget.preloadedBytes?[target.id];
      if (cached != null && cached.isNotEmpty) {
        if (mounted) {
          setState(() {
            _proofAttachment = target;
            _proofBytes = cached;
            _loadingPhoto = false;
          });
        }
        return;
      }

      final bytesResp = await widget.dio.get<List<int>>(
        '/api/attachments/${target.id}',
        options: Options(responseType: ResponseType.bytes),
      );
      final raw = bytesResp.data ?? const <int>[];
      if (mounted) {
        setState(() {
          _proofAttachment = target;
          _proofBytes = raw.isEmpty ? null : Uint8List.fromList(raw);
          _loadingPhoto = false;
        });
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _loadingPhoto = false;
          _photoError = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingPhoto = false;
          _photoError = 'No se pudo cargar la foto de prueba.';
        });
      }
    }
  }

  Future<void> _handleOpenChatOnly() async {
    final msg = _messageCtrl.text.trim();
    if (msg.isEmpty) {
      setState(() => _actionError = 'Escribe un mensaje antes de enviar.');
      return;
    }
    setState(() {
      _sending = true;
      _actionError = null;
    });
    try {
      await openWhatsAppChat(phone: _clientPhone, message: msg);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _sending = false;
          _actionError = 'No se pudo abrir WhatsApp.';
        });
      }
    }
  }

  Future<void> _handleShareProofAndMessage() async {
    final msg = _messageCtrl.text.trim();
    if (msg.isEmpty) {
      setState(() => _actionError = 'Escribe un mensaje antes de enviar.');
      return;
    }
    setState(() {
      _sending = true;
      _actionError = null;
    });
    try {
      await shareProofAndMessage(
        imageBytes: _proofBytes,
        filename: _proofAttachment?.originalName ??
            'prueba_${_remittanceCode.toLowerCase()}.jpg',
        mimeType: _proofAttachment?.mimeType,
        message: msg,
        phone: _clientPhone,
      );
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _sending = false;
          _actionError = 'No se pudo compartir la confirmación.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    final hasPhoto = _proofBytes != null && _proofBytes!.isNotEmpty;
    final busy = _sending || _loadingPhoto;

    return AlertDialog(
      title: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: AppColors.income.withAlpha(28),
              borderRadius: BorderRadius.circular(9),
            ),
            child: const Center(
              child: WhatsAppLogo(size: 19),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Confirmar por WhatsApp · $_remittanceCode',
              style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: AppTheme.subtleSurface(context),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.borderColor(context)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _clientName.isNotEmpty
                          ? 'Cliente: $_clientName'
                          : 'Cliente sin nombre registrado',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _clientPhone != null
                          ? 'WhatsApp destino: $_clientPhone'
                          : 'Sin teléfono registrado · se abrirá selector de chat',
                      style: tabularStyle(
                        TextStyle(fontSize: 12, color: muted),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _messageCtrl,
                enabled: !_sending,
                minLines: 3,
                maxLines: 5,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Mensaje editable',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 12),
              if (_loadingPhoto)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.subtleSurface(context),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.borderColor(context)),
                  ),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Buscando foto de prueba adjunta...',
                        style: TextStyle(fontSize: 12.5, color: muted),
                      ),
                    ],
                  ),
                )
              else if (hasPhoto)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.income.withAlpha(20),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.income.withAlpha(90)),
                  ),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.memory(
                          _proofBytes!,
                          width: 48,
                          height: 48,
                          fit: BoxFit.cover,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Foto de prueba adjunta encontrada',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: AppColors.income,
                              ),
                            ),
                            if (_proofAttachment != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                _proofAttachment!.originalName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: muted),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                )
              else if (_photoError != null)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.warning.withAlpha(22),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.warning.withAlpha(95)),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        size: 18,
                        color: AppColors.warning,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _photoError!,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                      TextButton(
                        onPressed: _sending ? null : _loadProofPhoto,
                        child: const Text('Reintentar'),
                      ),
                    ],
                  ),
                )
              else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.subtleSurface(context),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.borderColor(context)),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.no_photography_outlined,
                        size: 17,
                        color: muted,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Sin foto de prueba adjunta. Se enviará solo el mensaje.',
                          style: TextStyle(fontSize: 12.5, color: muted),
                        ),
                      ),
                    ],
                  ),
                ),
              if (_actionError != null) ...[
                const SizedBox(height: 10),
                Text(
                  _actionError!,
                  style: const TextStyle(
                    color: AppColors.danger,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _sending ? null : () => Navigator.of(context).pop(),
          child: const Text('Cerrar'),
        ),
        if (!kIsWeb && hasPhoto) ...[
          OutlinedButton.icon(
            onPressed: busy ? null : _handleOpenChatOnly,
            icon: const WhatsAppLogo(size: 17),
            label: const Text('Abrir chat WhatsApp'),
          ),
          FilledButton.icon(
            onPressed: busy ? null : _handleShareProofAndMessage,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.income,
              foregroundColor: const Color(0xFF042117),
            ),
            icon: const Icon(Icons.share_rounded, size: 17),
            label: Text(_sending ? 'Compartiendo...' : 'Compartir foto + mensaje'),
          ),
        ] else if (kIsWeb && hasPhoto)
          FilledButton.icon(
            onPressed: busy ? null : _handleShareProofAndMessage,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.income,
              foregroundColor: const Color(0xFF042117),
            ),
            icon: const WhatsAppLogo(
              size: 17,
              color: Color(0xFF042117),
            ),
            label: Text(
              _sending ? 'Abriendo...' : 'Abrir WhatsApp y descargar foto',
            ),
          )
        else
          FilledButton.icon(
            onPressed: busy ? null : _handleOpenChatOnly,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.income,
              foregroundColor: const Color(0xFF042117),
            ),
            icon: const WhatsAppLogo(
              size: 17,
              color: Color(0xFF042117),
            ),
            label: Text(_sending ? 'Abriendo...' : 'Enviar por WhatsApp'),
          ),
      ],
    );
  }
}
