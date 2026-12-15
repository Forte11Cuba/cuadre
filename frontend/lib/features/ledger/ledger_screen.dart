import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_client.dart';
import '../../core/formatters.dart';
import '../../core/labels_es.dart';
import '../../core/spanish_date_picker.dart';
import '../../core/sse_client.dart';
import '../../core/theme.dart';
import '../../models/operation_models.dart';
import 'operation_actions.dart';
import 'operation_widgets.dart';

/// Pizarra de Eventos: historial completo de operaciones con filtros plegables.
class LedgerScreen extends ConsumerStatefulWidget {
  const LedgerScreen({super.key, this.initialAccountCode});

  final String? initialAccountCode;

  @override
  ConsumerState<LedgerScreen> createState() => _LedgerScreenState();
}

class _LedgerScreenState extends ConsumerState<LedgerScreen> {
  static const int _pageSize = 30;

  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;

  Set<String> _selectedStatuses = <String>{};
  String? _selectedAccountCode;
  String? _selectedBusinessUnit;
  bool _missingProofOnly = false;
  bool _unreviewedOnly = false;
  DateTime? _fromDate;
  DateTime? _toDate;

  List<OperationModel> _items = const [];
  int _total = 0;
  bool _isLoading = true;
  bool _isLoadingMore = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _selectedAccountCode = widget.initialAccountCode;
    Future.microtask(() => _loadOperations(reset: true));
  }

  @override
  void didUpdateWidget(covariant LedgerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialAccountCode != widget.initialAccountCode) {
      setState(() {
        _selectedAccountCode = widget.initialAccountCode;
        _items = const [];
        _total = 0;
      });
      unawaited(_loadOperations(reset: true));
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  int get _activeFiltersCount {
    var count = 0;
    if (_selectedAccountCode != null) count++;
    if (_selectedBusinessUnit != null) count++;
    if (_selectedStatuses.isNotEmpty) count++;
    if (_fromDate != null || _toDate != null) count++;
    if (_missingProofOnly) count++;
    if (_unreviewedOnly) count++;
    return count;
  }

  bool get _hasAnyFilterOrSearch =>
      _searchCtrl.text.trim().isNotEmpty || _activeFiltersCount > 0;

  void _onSearchChanged(String _) {
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) {
        unawaited(_loadOperations(reset: true));
      }
    });
  }

  Map<String, dynamic> _buildQueryParams({required int offset}) {
    final params = <String, dynamic>{
      'limit': _pageSize,
      'offset': offset,
    };

    final q = _searchCtrl.text.trim();
    if (q.isNotEmpty) {
      params['q'] = q;
    }
    if (_selectedStatuses.isNotEmpty) {
      params['status'] = _selectedStatuses.join(',');
    }
    if (_selectedAccountCode != null) {
      params['account_code'] = _selectedAccountCode;
    }
    if (_selectedBusinessUnit != null) {
      params['business_unit'] = _selectedBusinessUnit;
    }
    if (_missingProofOnly) {
      params['missing_proof_only'] = true;
    }
    if (_unreviewedOnly) {
      params['unreviewed_only'] = true;
    }
    if (_fromDate != null) {
      final start = DateTime(
        _fromDate!.year,
        _fromDate!.month,
        _fromDate!.day,
      ).toUtc();
      params['from'] = start.toIso8601String();
    }
    if (_toDate != null) {
      final end = DateTime(
        _toDate!.year,
        _toDate!.month,
        _toDate!.day,
        23,
        59,
        59,
      ).toUtc();
      params['to'] = end.toIso8601String();
    }

    return params;
  }

  Future<void> _loadOperations({required bool reset}) async {
    if (reset) {
      setState(() {
        _isLoading = _items.isEmpty;
        _errorMessage = null;
      });
    } else {
      if (_isLoadingMore || _items.length >= _total) return;
      setState(() => _isLoadingMore = true);
    }

    final offset = reset ? 0 : _items.length;

    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get<Map<String, dynamic>>(
        '/api/operations',
        queryParameters: _buildQueryParams(offset: offset),
      );
      final data = resp.data;
      final list = data != null
          ? OperationListResponse.fromJson(data)
          : const OperationListResponse(items: [], total: 0);

      if (mounted) {
        setState(() {
          _items = reset ? list.items : [..._items, ...list.items];
          _total = list.total;
          _isLoading = false;
          _isLoadingMore = false;
        });
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isLoadingMore = false;
          _errorMessage = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isLoadingMore = false;
          _errorMessage = 'No se pudo cargar la pizarra de eventos.';
        });
      }
    }
  }

  Future<void> _openFiltersSheet() async {
    final initial = _LedgerFilterDraft(
      statuses: Set<String>.from(_selectedStatuses),
      accountCode: _selectedAccountCode,
      businessUnit: _selectedBusinessUnit,
      missingProofOnly: _missingProofOnly,
      unreviewedOnly: _unreviewedOnly,
      fromDate: _fromDate,
      toDate: _toDate,
    );

    final isWide = MediaQuery.sizeOf(context).width >= 720;
    final result = isWide
        ? await showDialog<_LedgerFilterDraft>(
            context: context,
            builder: (ctx) => Dialog(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 500),
                child: _LedgerFiltersContent(initial: initial, isDialog: true),
              ),
            ),
          )
        : await showModalBottomSheet<_LedgerFilterDraft>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            builder: (ctx) => _LedgerFiltersContent(
              initial: initial,
              isDialog: false,
            ),
          );

    if (result == null || !mounted) return;
    setState(() {
      _selectedStatuses = result.statuses;
      _selectedAccountCode = result.accountCode;
      _selectedBusinessUnit = result.businessUnit;
      _missingProofOnly = result.missingProofOnly;
      _unreviewedOnly = result.unreviewedOnly;
      _fromDate = result.fromDate;
      _toDate = result.toDate;
    });
    unawaited(_loadOperations(reset: true));
  }

  Widget _buildTopSearchBar(BuildContext context) {
    final filterCount = _activeFiltersCount;
    final accent = AppTheme.accentColor(context);
    final isNarrow = MediaQuery.sizeOf(context).width < 430;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(
          bottom: BorderSide(color: AppTheme.borderColor(context)),
        ),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1040),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: _onSearchChanged,
                  onSubmitted: (_) => _loadOperations(reset: true),
                  decoration: InputDecoration(
                    hintText: 'Buscar folio, descripción, destinatario o nota...',
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    isDense: true,
                    suffixIcon: _searchCtrl.text.isNotEmpty
                        ? IconButton(
                            tooltip: 'Limpiar búsqueda',
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() {});
                              unawaited(_loadOperations(reset: true));
                            },
                          )
                        : null,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              if (isNarrow)
                Tooltip(
                  message:
                      filterCount > 0 ? 'Filtros ($filterCount)' : 'Filtros',
                  child: SizedBox(
                    width: 42,
                    height: 42,
                    child: OutlinedButton(
                      onPressed: _openFiltersSheet,
                      style: OutlinedButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: const Size(42, 42),
                        side: BorderSide(
                          color: filterCount > 0
                              ? accent
                              : AppTheme.borderColor(context),
                        ),
                        foregroundColor: filterCount > 0 ? accent : null,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Badge(
                        isLabelVisible: filterCount > 0,
                        backgroundColor: accent,
                        textColor: Theme.of(context).colorScheme.onPrimary,
                        label: Text('$filterCount'),
                        child: const Icon(Icons.tune_rounded, size: 20),
                      ),
                    ),
                  ),
                )
              else
                OutlinedButton.icon(
                  onPressed: _openFiltersSheet,
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    side: BorderSide(
                      color: filterCount > 0
                          ? accent
                          : AppTheme.borderColor(context),
                    ),
                    foregroundColor: filterCount > 0 ? accent : null,
                  ),
                  icon: const Icon(Icons.tune_rounded, size: 18),
                  label: Text(
                    filterCount > 0 ? 'Filtros ($filterCount)' : 'Filtros',
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<RealtimeEvent>>(realtimeEventsProvider, (_, next) {
      final evt = next.valueOrNull;
      if (evt == null) return;
      if (evt.event == 'operation_created' ||
          evt.event == 'operation_updated' ||
          evt.event == 'balance_changed') {
        unawaited(_loadOperations(reset: true));
      }
    });

    return Column(
      children: [
        _buildTopSearchBar(context),
        Expanded(child: _buildResultsBody(context)),
      ],
    );
  }

  List<_LedgerListEntry> _buildGroupedEntries({required bool hasMore}) {
    final grouped = <DateTime, List<OperationModel>>{};
    for (final op in _items) {
      final local = op.effectiveAt.toLocal();
      final dayKey = DateTime(local.year, local.month, local.day);
      grouped.putIfAbsent(dayKey, () => <OperationModel>[]).add(op);
    }

    final sortedDays = grouped.keys.toList()..sort((a, b) => b.compareTo(a));
    final entries = <_LedgerListEntry>[];
    for (var i = 0; i < sortedDays.length; i++) {
      final day = sortedDays[i];
      final ops = grouped[day]!;
      entries.add(_LedgerDayHeaderEntry(day, ops.length, isFirst: i == 0));
      for (final op in ops) {
        entries.add(_LedgerOpEntry(op));
      }
    }
    if (hasMore) {
      entries.add(const _LedgerLoadMoreEntry());
    }
    return entries;
  }

  String _formatDayHeader(DateTime day) {
    const months = [
      'ene',
      'feb',
      'mar',
      'abr',
      'may',
      'jun',
      'jul',
      'ago',
      'sep',
      'oct',
      'nov',
      'dic',
    ];
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final month = months[day.month - 1];

    if (day == today) {
      return 'Hoy · ${day.day} $month';
    }
    if (day == yesterday) {
      return 'Ayer · ${day.day} $month';
    }
    if (day.year == now.year) {
      return '${day.day} $month';
    }
    return '${day.day} $month ${day.year}';
  }

  Widget _buildResultsBody(BuildContext context) {
    if (_isLoading && _items.isEmpty) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1040),
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 96),
            itemCount: 4,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (_, __) => const SkeletonCard(height: 74),
          ),
        ),
      );
    }

    if (_errorMessage != null && _items.isEmpty) {
      return ErrorStateBox(
        message: _errorMessage!,
        onRetry: () => _loadOperations(reset: true),
      );
    }

    if (_items.isEmpty) {
      return RefreshIndicator(
        onRefresh: () => _loadOperations(reset: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            const SizedBox(height: 60),
            EmptyStateBox(
              icon: Icons.receipt_long_outlined,
              title: 'No se encontraron operaciones',
              subtitle: _hasAnyFilterOrSearch
                  ? 'Prueba ajustando o limpiando los filtros aplicados.'
                  : 'Aún no hay movimientos registrados en la pizarra.',
            ),
          ],
        ),
      );
    }

    final hasMore = _items.length < _total;
    final entries = _buildGroupedEntries(hasMore: hasMore);

    return RefreshIndicator(
      onRefresh: () => _loadOperations(reset: true),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1040),
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 96),
            itemCount: entries.length,
            itemBuilder: (ctx, index) {
              final entry = entries[index];
              switch (entry) {
                case _LedgerDayHeaderEntry():
                  return Padding(
                    padding: EdgeInsets.only(
                      top: entry.isFirst ? 0 : 6,
                      bottom: 6,
                    ),
                    child: _DayGroupHeader(
                      label: _formatDayHeader(entry.day),
                      count: entry.count,
                    ),
                  );
                case _LedgerOpEntry():
                  final op = entry.operation;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: OperationCard(
                      operation: op,
                      showDate: false,
                      onTap: () => context.push('/operations/${op.id}'),
                      onWhatsAppShare:
                          (op.opType == 'remittance' && op.status == 'completed')
                              ? () =>
                                  showWhatsAppRemittanceDialog(context, ref, op)
                              : null,
                    ),
                  );
                case _LedgerLoadMoreEntry():
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: OutlinedButton.icon(
                        onPressed: _isLoadingMore
                            ? null
                            : () => _loadOperations(reset: false),
                        icon: _isLoadingMore
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.expand_more_rounded),
                        label: Text(
                          _isLoadingMore
                              ? 'Cargando...'
                              : 'Cargar más (${_total - _items.length} restantes)',
                        ),
                      ),
                    ),
                  );
              }
            },
          ),
        ),
      ),
    );
  }
}

class _LedgerFilterDraft {
  _LedgerFilterDraft({
    required this.statuses,
    required this.accountCode,
    required this.businessUnit,
    required this.missingProofOnly,
    required this.unreviewedOnly,
    required this.fromDate,
    required this.toDate,
  });

  final Set<String> statuses;
  String? accountCode;
  String? businessUnit;
  bool missingProofOnly;
  bool unreviewedOnly;
  DateTime? fromDate;
  DateTime? toDate;
}

class _LedgerFiltersContent extends StatefulWidget {
  const _LedgerFiltersContent({
    required this.initial,
    required this.isDialog,
  });

  final _LedgerFilterDraft initial;
  final bool isDialog;

  @override
  State<_LedgerFiltersContent> createState() => _LedgerFiltersContentState();
}

class _LedgerFiltersContentState extends State<_LedgerFiltersContent> {
  late Set<String> _statuses;
  String? _accountCode;
  String? _businessUnit;
  late bool _missingProofOnly;
  late bool _unreviewedOnly;
  DateTime? _fromDate;
  DateTime? _toDate;

  @override
  void initState() {
    super.initState();
    _statuses = Set<String>.from(widget.initial.statuses);
    _accountCode = widget.initial.accountCode;
    _businessUnit = widget.initial.businessUnit;
    _missingProofOnly = widget.initial.missingProofOnly;
    _unreviewedOnly = widget.initial.unreviewedOnly;
    _fromDate = widget.initial.fromDate;
    _toDate = widget.initial.toDate;
  }

  void _clearAll() {
    setState(() {
      _statuses.clear();
      _accountCode = null;
      _businessUnit = null;
      _missingProofOnly = false;
      _unreviewedOnly = false;
      _fromDate = null;
      _toDate = null;
    });
  }

  Future<void> _pickDate({required bool isFrom}) async {
    final now = DateTime.now();
    final initial = isFrom
        ? (_fromDate ?? _toDate ?? now)
        : (_toDate ?? _fromDate ?? now);

    final picked = await showSpanishSingleDatePickerDialog(
      context,
      initialDate: initial,
      title: isFrom ? 'Fecha inicial (Desde)' : 'Fecha final (Hasta)',
    );
    if (picked == null || !mounted) return;

    setState(() {
      if (isFrom) {
        _fromDate = picked;
        if (_toDate != null && _toDate!.isBefore(picked)) {
          _toDate = picked;
        }
      } else {
        _toDate = picked;
        if (_fromDate != null && _fromDate!.isAfter(picked)) {
          _fromDate = picked;
        }
      }
    });
  }

  void _apply() {
    Navigator.of(context).pop(
      _LedgerFilterDraft(
        statuses: _statuses,
        accountCode: _accountCode,
        businessUnit: _businessUnit,
        missingProofOnly: _missingProofOnly,
        unreviewedOnly: _unreviewedOnly,
        fromDate: _fromDate,
        toDate: _toDate,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Filtrar movimientos',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _clearAll,
                    child: const Text('Limpiar'),
                  ),
                  IconButton(
                    tooltip: 'Cerrar',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      initialValue: _accountCode,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Caja'),
                      items: [
                        const DropdownMenuItem(
                          value: null,
                          child: Text('Todas'),
                        ),
                        for (final code in const [
                          'usd_cash',
                          'usd_clasica',
                          'cup_cash',
                          'cup_card',
                        ])
                          DropdownMenuItem(
                            value: code,
                            child: Text(LabelsEs.accountCodeLabel(code)),
                          ),
                      ],
                      onChanged: (v) => setState(() => _accountCode = v),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      initialValue: _businessUnit,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Negocio'),
                      items: [
                        const DropdownMenuItem(
                          value: null,
                          child: Text('Todos'),
                        ),
                        for (final unit in const [
                          'bitride',
                          'forte_envios',
                          'treasury',
                          'general',
                        ])
                          DropdownMenuItem(
                            value: unit,
                            child: Text(LabelsEs.businessUnitLabel(unit)),
                          ),
                      ],
                      onChanged: (v) => setState(() => _businessUnit = v),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                'Estado',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: muted,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: const [
                  ('pending', 'Pendiente'),
                  ('held', 'Retenido'),
                  ('completed', 'Completada'),
                  ('cancelled', 'Cancelada'),
                ].map((entry) {
                  final selected = _statuses.contains(entry.$1);
                  return FilterChip(
                    label: Text(entry.$2),
                    selected: selected,
                    onSelected: (val) {
                      setState(() {
                        if (val) {
                          _statuses.add(entry.$1);
                        } else {
                          _statuses.remove(entry.$1);
                        }
                      });
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 16),
              Text(
                'Rango de fechas',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: muted,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _pickDate(isFrom: true),
                      icon: const Icon(Icons.calendar_today_rounded, size: 16),
                      label: Text(
                        _fromDate == null
                            ? 'Desde'
                            : formatDateEs(_fromDate!),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _pickDate(isFrom: false),
                      icon: const Icon(Icons.event_rounded, size: 16),
                      label: Text(
                        _toDate == null ? 'Hasta' : formatDateEs(_toDate!),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilterChip(
                    avatar: Icon(
                      Icons.no_photography_outlined,
                      size: 16,
                      color: AppTheme.warningColor(context),
                    ),
                    label: const Text('Solo sin prueba'),
                    selected: _missingProofOnly,
                    selectedColor: AppTheme.warningColor(context).withAlpha(42),
                    onSelected: (v) => setState(() => _missingProofOnly = v),
                  ),
                  FilterChip(
                    avatar: const Icon(
                      Icons.rate_review_outlined,
                      size: 16,
                    ),
                    label: const Text('Solo sin revisar'),
                    selected: _unreviewedOnly,
                    onSelected: (v) => setState(() => _unreviewedOnly = v),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _apply,
                  child: const Text('Aplicar filtros'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

sealed class _LedgerListEntry {
  const _LedgerListEntry();
}

class _LedgerDayHeaderEntry extends _LedgerListEntry {
  const _LedgerDayHeaderEntry(this.day, this.count, {required this.isFirst});

  final DateTime day;
  final int count;
  final bool isFirst;
}

class _LedgerOpEntry extends _LedgerListEntry {
  const _LedgerOpEntry(this.operation);

  final OperationModel operation;
}

class _LedgerLoadMoreEntry extends _LedgerListEntry {
  const _LedgerLoadMoreEntry();
}

class _DayGroupHeader extends StatelessWidget {
  const _DayGroupHeader({required this.label, required this.count});

  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: muted,
            letterSpacing: 0.1,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Container(
            height: 1,
            color: AppTheme.borderColor(context).withAlpha(140),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '$count',
          style: tabularStyle(
            TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: muted.withAlpha(180),
            ),
          ),
        ),
      ],
    );
  }
}
