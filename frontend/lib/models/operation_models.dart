/// Modelos de operaciones contables, patas, adjuntos, comentarios y auditoría.
class UserRef {
  const UserRef({
    required this.id,
    required this.displayName,
    required this.role,
  });

  final String id;
  final String displayName;
  final String role;

  factory UserRef.fromJson(Map<String, dynamic> json) {
    return UserRef(
      id: json['id'] as String,
      displayName: json['display_name'] as String,
      role: json['role'] as String,
    );
  }
}

class OperationLegModel {
  const OperationLegModel({
    required this.id,
    required this.accountCode,
    required this.accountName,
    required this.legKind,
    required this.amount,
    required this.currency,
    required this.affectsBalance,
    this.note,
  });

  final String id;
  final String accountCode;
  final String accountName;
  final String legKind;
  final String amount;
  final String currency;
  final bool affectsBalance;
  final String? note;

  factory OperationLegModel.fromJson(Map<String, dynamic> json) {
    return OperationLegModel(
      id: (json['id'] ?? '').toString(),
      accountCode: json['account_code'] as String,
      accountName: json['account_name'] as String,
      legKind: json['leg_kind'] as String,
      amount: (json['amount'] ?? '0.00').toString(),
      currency: json['currency'] as String,
      affectsBalance: json['affects_balance'] as bool? ?? true,
      note: json['note'] as String?,
    );
  }
}

class ChildOperationSummary {
  const ChildOperationSummary({
    required this.id,
    required this.folio,
    required this.opType,
    required this.status,
    required this.amount,
    required this.currency,
    required this.accountCode,
  });

  final String id;
  final int folio;
  final String opType;
  final String status;
  final String amount;
  final String currency;
  final String accountCode;

  factory ChildOperationSummary.fromJson(Map<String, dynamic> json) {
    return ChildOperationSummary(
      id: json['id'] as String,
      folio: (json['folio'] as num).toInt(),
      opType: json['op_type'] as String,
      status: json['status'] as String,
      amount: (json['amount'] ?? '0.00').toString(),
      currency: json['currency'] as String,
      accountCode: json['account_code'] as String,
    );
  }
}

class OperationModel {
  const OperationModel({
    required this.id,
    required this.folio,
    this.remittanceNumber,
    required this.businessUnit,
    required this.opType,
    required this.status,
    required this.effectiveAt,
    required this.description,
    this.comment,
    this.parentOperationId,
    this.reversesOperationId,
    this.referenceFxRate,
    this.effectiveFxRate,
    this.fxPnlUsd,
    this.externalCommissionUsd,
    required this.metadata,
    this.idempotencyKey,
    required this.legs,
    required this.childrenSummary,
    required this.attachmentsCount,
    required this.commentsCount,
    required this.createdBy,
    required this.createdAt,
    this.confirmedBy,
    this.confirmedAt,
    this.reviewedBy,
    this.reviewedAt,
    this.cancelledBy,
    this.cancelledAt,
    this.cancelReason,
  });

  final String id;
  final int folio;
  final int? remittanceNumber;
  final String businessUnit;
  final String opType;
  final String status;
  final DateTime effectiveAt;
  final String description;
  final String? comment;
  final String? parentOperationId;
  final String? reversesOperationId;
  final String? referenceFxRate;
  final String? effectiveFxRate;
  final String? fxPnlUsd;
  final String? externalCommissionUsd;
  final Map<String, dynamic> metadata;
  final String? idempotencyKey;
  final List<OperationLegModel> legs;
  final List<ChildOperationSummary> childrenSummary;
  final int attachmentsCount;
  final int commentsCount;
  final UserRef createdBy;
  final DateTime createdAt;
  final UserRef? confirmedBy;
  final DateTime? confirmedAt;
  final UserRef? reviewedBy;
  final DateTime? reviewedAt;
  final UserRef? cancelledBy;
  final DateTime? cancelledAt;
  final String? cancelReason;

  bool get isPending => status == 'pending';
  bool get isHeld => status == 'held';
  bool get isCompleted => status == 'completed';
  bool get isCancelled => status == 'cancelled';
  bool get isMissingProof =>
      isCompleted &&
      (opType == 'remittance' || opType == 'partner_delivery_fee') &&
      attachmentsCount == 0;
  String? get remittanceCode => remittanceNumber != null
      ? 'REM-${remittanceNumber!.toString().padLeft(4, '0')}'
      : null;

  factory OperationModel.fromJson(Map<String, dynamic> json) {
    final rawLegs = json['legs'] as List<dynamic>? ?? const [];
    final rawChildren = json['children_summary'] as List<dynamic>? ?? const [];
    final rawMetadata = json['metadata'];

    return OperationModel(
      id: json['id'] as String,
      folio: (json['folio'] as num).toInt(),
      remittanceNumber: json['remittance_number'] as int?,
      businessUnit: json['business_unit'] as String,
      opType: json['op_type'] as String,
      status: json['status'] as String,
      effectiveAt: DateTime.parse(json['effective_at'] as String),
      description: json['description'] as String,
      comment: json['comment'] as String?,
      parentOperationId: json['parent_operation_id'] as String?,
      reversesOperationId: json['reverses_operation_id'] as String?,
      referenceFxRate: json['reference_fx_rate']?.toString(),
      effectiveFxRate: json['effective_fx_rate']?.toString(),
      fxPnlUsd: json['fx_pnl_usd']?.toString(),
      externalCommissionUsd: json['external_commission_usd']?.toString(),
      metadata: rawMetadata is Map<String, dynamic>
          ? rawMetadata
          : const <String, dynamic>{},
      idempotencyKey: json['idempotency_key'] as String?,
      legs: rawLegs
          .map((e) => OperationLegModel.fromJson(e as Map<String, dynamic>))
          .toList(),
      childrenSummary: rawChildren
          .map((e) => ChildOperationSummary.fromJson(e as Map<String, dynamic>))
          .toList(),
      attachmentsCount: (json['attachments_count'] as num? ?? 0).toInt(),
      commentsCount: (json['comments_count'] as num? ?? 0).toInt(),
      createdBy: UserRef.fromJson(json['created_by'] as Map<String, dynamic>),
      createdAt: DateTime.parse(json['created_at'] as String),
      confirmedBy: json['confirmed_by'] != null
          ? UserRef.fromJson(json['confirmed_by'] as Map<String, dynamic>)
          : null,
      confirmedAt: json['confirmed_at'] != null
          ? DateTime.parse(json['confirmed_at'] as String)
          : null,
      reviewedBy: json['reviewed_by'] != null
          ? UserRef.fromJson(json['reviewed_by'] as Map<String, dynamic>)
          : null,
      reviewedAt: json['reviewed_at'] != null
          ? DateTime.parse(json['reviewed_at'] as String)
          : null,
      cancelledBy: json['cancelled_by'] != null
          ? UserRef.fromJson(json['cancelled_by'] as Map<String, dynamic>)
          : null,
      cancelledAt: json['cancelled_at'] != null
          ? DateTime.parse(json['cancelled_at'] as String)
          : null,
      cancelReason: json['cancel_reason'] as String?,
    );
  }
}

class AttachmentModel {
  const AttachmentModel({
    required this.id,
    required this.operationId,
    required this.uploadedBy,
    required this.originalName,
    required this.mimeType,
    required this.sizeBytes,
    required this.sha256,
    this.caption,
    required this.createdAt,
  });

  final String id;
  final String operationId;
  final UserRef uploadedBy;
  final String originalName;
  final String mimeType;
  final int sizeBytes;
  final String sha256;
  final String? caption;
  final DateTime createdAt;

  bool get isImage => mimeType.startsWith('image/');

  factory AttachmentModel.fromJson(Map<String, dynamic> json) {
    return AttachmentModel(
      id: json['id'] as String,
      operationId: json['operation_id'] as String,
      uploadedBy: UserRef.fromJson(json['uploaded_by'] as Map<String, dynamic>),
      originalName: json['original_name'] as String,
      mimeType: json['mime_type'] as String,
      sizeBytes: (json['size_bytes'] as num).toInt(),
      sha256: json['sha256'] as String,
      caption: json['caption'] as String?,
      createdAt: DateTime.parse(json['created_at'] as String),
    );
  }
}

class CommentModel {
  const CommentModel({
    required this.id,
    required this.operationId,
    required this.author,
    required this.body,
    required this.createdAt,
  });

  final String id;
  final String operationId;
  final UserRef author;
  final String body;
  final DateTime createdAt;

  factory CommentModel.fromJson(Map<String, dynamic> json) {
    return CommentModel(
      id: json['id'] as String,
      operationId: json['operation_id'] as String,
      author: UserRef.fromJson(json['author'] as Map<String, dynamic>),
      body: json['body'] as String,
      createdAt: DateTime.parse(json['created_at'] as String),
    );
  }
}

class AuditEventModel {
  const AuditEventModel({
    required this.id,
    required this.operationId,
    required this.actor,
    required this.eventType,
    required this.payload,
    required this.createdAt,
  });

  final int id;
  final String operationId;
  final UserRef actor;
  final String eventType;
  final Map<String, dynamic> payload;
  final DateTime createdAt;

  factory AuditEventModel.fromJson(Map<String, dynamic> json) {
    final rawPayload = json['payload'];
    return AuditEventModel(
      id: (json['id'] as num).toInt(),
      operationId: json['operation_id'] as String,
      actor: UserRef.fromJson(json['actor'] as Map<String, dynamic>),
      eventType: json['event_type'] as String,
      payload: rawPayload is Map<String, dynamic>
          ? rawPayload
          : const <String, dynamic>{},
      createdAt: DateTime.parse(json['created_at'] as String),
    );
  }
}

class OperationDetailModel {
  const OperationDetailModel({
    required this.operation,
    required this.attachments,
    required this.comments,
    required this.children,
    required this.auditEvents,
  });

  final OperationModel operation;
  final List<AttachmentModel> attachments;
  final List<CommentModel> comments;
  final List<OperationModel> children;
  final List<AuditEventModel> auditEvents;

  factory OperationDetailModel.fromJson(Map<String, dynamic> json) {
    final rawAttachments = json['attachments'] as List<dynamic>? ?? const [];
    final rawComments = json['comments'] as List<dynamic>? ?? const [];
    final rawChildren = json['children'] as List<dynamic>? ?? const [];
    final rawAudit = json['audit_events'] as List<dynamic>? ?? const [];

    return OperationDetailModel(
      operation: OperationModel.fromJson(json),
      attachments: rawAttachments
          .map((e) => AttachmentModel.fromJson(e as Map<String, dynamic>))
          .toList(),
      comments: rawComments
          .map((e) => CommentModel.fromJson(e as Map<String, dynamic>))
          .toList(),
      children: rawChildren
          .map((e) => OperationModel.fromJson(e as Map<String, dynamic>))
          .toList(),
      auditEvents: rawAudit
          .map((e) => AuditEventModel.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class OperationListResponse {
  const OperationListResponse({
    required this.items,
    required this.total,
  });

  final List<OperationModel> items;
  final int total;

  factory OperationListResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>? ?? const [];
    return OperationListResponse(
      items: rawItems
          .map((e) => OperationModel.fromJson(e as Map<String, dynamic>))
          .toList(),
      total: (json['total'] as num? ?? 0).toInt(),
    );
  }
}
