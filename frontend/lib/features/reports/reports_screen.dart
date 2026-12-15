import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/file_download.dart';
import '../../core/formatters.dart';
import '../../core/spanish_date_picker.dart';
import '../../core/sse_client.dart';
import '../../core/theme.dart';
import '../../core/whatsapp_logo.dart';
import '../../models/stats_models.dart';
import '../ledger/operation_actions.dart';
import '../ledger/operation_widgets.dart';

enum _PeriodPreset {
  last7Days('Últimos 7 días', '7 días'),
  last30Days('Últimos 30 días', '30 días'),
  thisMonth('Este mes', 'Este mes'),
  lastMonth('Mes anterior', 'Mes anterior'),
  custom('Elegir mes / fechas', 'Elegir...');

  const _PeriodPreset(this.label, this.compactLabel);
  final String label;
  final String compactLabel;
}

enum _PartnerPeriodMode {
  sameAsReport('Mismo del reporte'),
  thisWeek('Esta semana'),
  thisMonth('Este mes'),
  lastMonth('Mes anterior'),
  custom('Elegir fechas');

  const _PartnerPeriodMode(this.label);
  final String label;
}

/// Pantalla de estadísticas operativas, gráficas y exportación Excel/PDF.
class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  _PeriodPreset _preset = _PeriodPreset.last30Days;
  late DateTime _fromDate;
  late DateTime _toDate;
  String? _customPeriodLabel;
  String _bucket = 'day';

  StatsSummary? _summary;
  StatsTimeseriesResponse? _timeseries;
  bool _isLoading = true;
  String? _errorMessage;
  bool _exportingExcel = false;
  bool _exportingPdf = false;

  // Filtro independiente de fecha para Ganancias Admin. de negocio
  _PartnerPeriodMode _partnerPeriodMode = _PartnerPeriodMode.sameAsReport;
  DateTime? _partnerFromDate;
  DateTime? _partnerToDate;
  PartnerEarningsStats? _partnerOverrideStats;
  bool _partnerLoading = false;
  String? _partnerError;

  @override
  void initState() {
    super.initState();
    _applyPresetRange(_PeriodPreset.last30Days, reload: false);
    Future.microtask(_loadStats);
  }

  void _applyPresetRange(_PeriodPreset preset, {bool reload = true}) {
    final now = DateTime.now();
    final todayEnd = DateTime(now.year, now.month, now.day, 23, 59, 59);
    late DateTime from;
    late DateTime to;

    switch (preset) {
      case _PeriodPreset.last7Days:
        final start = now.subtract(const Duration(days: 6));
        from = DateTime(start.year, start.month, start.day);
        to = todayEnd;
      case _PeriodPreset.last30Days:
        final start = now.subtract(const Duration(days: 29));
        from = DateTime(start.year, start.month, start.day);
        to = todayEnd;
      case _PeriodPreset.thisMonth:
        from = DateTime(now.year, now.month, 1);
        to = todayEnd;
      case _PeriodPreset.lastMonth:
        final firstThisMonth = DateTime(now.year, now.month, 1);
        final lastPrevMonth =
            firstThisMonth.subtract(const Duration(days: 1));
        from = DateTime(lastPrevMonth.year, lastPrevMonth.month, 1);
        to = DateTime(
          lastPrevMonth.year,
          lastPrevMonth.month,
          lastPrevMonth.day,
          23,
          59,
          59,
        );
      case _PeriodPreset.custom:
        from = _fromDate;
        to = _toDate;
    }

    final spanDays = to.difference(from).inDays + 1;
    final autoBucket = spanDays <= 35
        ? 'day'
        : (spanDays <= 140 ? 'week' : 'month');

    setState(() {
      _preset = preset;
      _fromDate = from;
      _toDate = to;
      _customPeriodLabel = null;
      _bucket = autoBucket;
    });

    if (reload) {
      unawaited(_loadStats());
    }
  }

  Future<void> _pickCustomRange() async {
    final picked = await showSpanishPeriodPickerDialog(
      context,
      initialFrom: _fromDate,
      initialTo: _toDate,
    );

    if (picked == null || !mounted) return;

    final from = DateTime(
      picked.from.year,
      picked.from.month,
      picked.from.day,
    );
    final to = DateTime(
      picked.to.year,
      picked.to.month,
      picked.to.day,
      23,
      59,
      59,
    );
    final spanDays = to.difference(from).inDays + 1;
    final autoBucket = spanDays <= 35
        ? 'day'
        : (spanDays <= 140 ? 'week' : 'month');

    setState(() {
      _preset = _PeriodPreset.custom;
      _fromDate = from;
      _toDate = to;
      _customPeriodLabel = picked.label;
      _bucket = autoBucket;
    });
    unawaited(_loadStats());
  }

  Future<void> _onPartnerPeriodChanged(_PartnerPeriodMode mode) async {
    if (mode == _PartnerPeriodMode.sameAsReport) {
      setState(() {
        _partnerPeriodMode = mode;
        _partnerFromDate = null;
        _partnerToDate = null;
        _partnerOverrideStats = null;
        _partnerError = null;
        _partnerLoading = false;
      });
      return;
    }

    final now = DateTime.now();
    final todayEnd = DateTime(now.year, now.month, now.day, 23, 59, 59);
    late DateTime from;
    late DateTime to;

    switch (mode) {
      case _PartnerPeriodMode.thisWeek:
        final weekdayOffset = now.weekday - 1;
        final monday = now.subtract(Duration(days: weekdayOffset));
        from = DateTime(monday.year, monday.month, monday.day);
        to = todayEnd;
      case _PartnerPeriodMode.thisMonth:
        from = DateTime(now.year, now.month, 1);
        to = todayEnd;
      case _PartnerPeriodMode.lastMonth:
        final firstThisMonth = DateTime(now.year, now.month, 1);
        final lastPrevMonth =
            firstThisMonth.subtract(const Duration(days: 1));
        from = DateTime(lastPrevMonth.year, lastPrevMonth.month, 1);
        to = DateTime(
          lastPrevMonth.year,
          lastPrevMonth.month,
          lastPrevMonth.day,
          23,
          59,
          59,
        );
      case _PartnerPeriodMode.custom:
        final picked = await showSpanishPeriodPickerDialog(
          context,
          initialFrom: _partnerFromDate ?? _fromDate,
          initialTo: _partnerToDate ?? _toDate,
        );
        if (picked == null || !mounted) return;
        from = picked.from;
        to = picked.to;
      case _PartnerPeriodMode.sameAsReport:
        return;
    }

    setState(() {
      _partnerPeriodMode = mode;
      _partnerFromDate = from;
      _partnerToDate = to;
      _partnerLoading = true;
      _partnerError = null;
    });

    await _loadPartnerOverrideStats(from: from, to: to);
  }

  Future<void> _loadPartnerOverrideStats({
    required DateTime from,
    required DateTime to,
  }) async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get<Map<String, dynamic>>(
        '/api/stats/summary',
        queryParameters: {
          'from': from.toUtc().toIso8601String(),
          'to': to.toUtc().toIso8601String(),
        },
      );
      final data = resp.data;
      if (mounted) {
        setState(() {
          if (data != null) {
            _partnerOverrideStats =
                StatsSummary.fromJson(data).partnerEarnings;
          }
          _partnerLoading = false;
        });
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _partnerLoading = false;
          _partnerError = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _partnerLoading = false;
          _partnerError = 'No se pudieron cargar las ganancias del período.';
        });
      }
    }
  }

  Future<void> _loadStats() async {
    if (mounted) {
      setState(() {
        _isLoading = _summary == null;
        _errorMessage = null;
      });
    }

    final fromIso = _fromDate.toUtc().toIso8601String();
    final toIso = _toDate.toUtc().toIso8601String();

    try {
      final dio = ref.read(dioProvider);
      final results = await Future.wait([
        dio.get<Map<String, dynamic>>(
          '/api/stats/summary',
          queryParameters: {'from': fromIso, 'to': toIso},
        ),
        dio.get<Map<String, dynamic>>(
          '/api/stats/timeseries',
          queryParameters: {
            'from': fromIso,
            'to': toIso,
            'bucket': _bucket,
          },
        ),
      ]);

      final summaryData = results[0].data;
      final seriesData = results[1].data;

      if (mounted) {
        setState(() {
          if (summaryData != null) {
            _summary = StatsSummary.fromJson(summaryData);
          }
          if (seriesData != null) {
            _timeseries = StatsTimeseriesResponse.fromJson(seriesData);
          }
          _isLoading = false;
        });
        if (_partnerPeriodMode != _PartnerPeriodMode.sameAsReport &&
            _partnerFromDate != null &&
            _partnerToDate != null) {
          unawaited(
            _loadPartnerOverrideStats(
              from: _partnerFromDate!,
              to: _partnerToDate!,
            ),
          );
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
          _errorMessage = 'No se pudieron cargar las estadísticas.';
        });
      }
    }
  }

  String _todayStamp() {
    final now = DateTime.now();
    final y = now.year.toString().padLeft(4, '0');
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '$y$m$d';
  }

  Future<void> _exportFile({required bool isExcel}) async {
    if (_exportingExcel || _exportingPdf) return;
    setState(() {
      if (isExcel) {
        _exportingExcel = true;
      } else {
        _exportingPdf = true;
      }
    });

    final fromIso = _fromDate.toUtc().toIso8601String();
    final toIso = _toDate.toUtc().toIso8601String();
    final endpoint = isExcel ? '/api/exports/excel' : '/api/exports/pdf';
    final ext = isExcel ? 'xlsx' : 'pdf';
    final mime = isExcel
        ? 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
        : 'application/pdf';
    final filename = 'estado-cuenta-${_todayStamp()}.$ext';

    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get<List<int>>(
        endpoint,
        queryParameters: {'from': fromIso, 'to': toIso},
        options: Options(responseType: ResponseType.bytes),
      );
      final bytes = resp.data ?? const <int>[];
      await saveAndShareFile(
        bytes: bytes,
        filename: filename,
        mimeType: mime,
      );
      if (mounted) {
        showAppSnackBar(
          context,
          isExcel
              ? 'Reporte Excel generado ($filename).'
              : 'Reporte PDF generado ($filename).',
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
          'No se pudo exportar el archivo.',
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _exportingExcel = false;
          _exportingPdf = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<RealtimeEvent>>(realtimeEventsProvider, (_, next) {
      final evt = next.valueOrNull;
      if (evt == null) return;
      if (evt.event == 'operation_created' ||
          evt.event == 'operation_updated' ||
          evt.event == 'balance_changed') {
        unawaited(_loadStats());
      }
    });

    return Column(
      children: [
        _buildTopBar(context),
        Expanded(child: _buildBody(context)),
      ],
    );
  }

  Widget _buildTopBar(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    final accent = AppTheme.accentColor(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeRangeText =
        'Rango activo: ${formatDateEs(_fromDate)} – ${formatDateEs(_toDate)}';
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompact = screenWidth < 720;
    final isNarrow = screenWidth < 680;
    final isExporting = _exportingExcel || _exportingPdf;

    ChoiceChip buildPresetChip(_PeriodPreset p, {bool compact = false}) {
      final selected = _preset == p;
      final chipLabel = (p == _PeriodPreset.custom && _customPeriodLabel != null)
          ? _customPeriodLabel!
          : (compact ? p.compactLabel : p.label);
      final showCalendarIcon = compact && p == _PeriodPreset.custom;
      return ChoiceChip(
        label: showCalendarIcon
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.calendar_month_rounded,
                    size: 14,
                    color: selected
                        ? accent
                        : Theme.of(context).colorScheme.onSurface,
                  ),
                  const SizedBox(width: 4),
                  Text(chipLabel),
                ],
              )
            : Text(chipLabel),
        selected: selected,
        onSelected: (_) {
          if (p == _PeriodPreset.custom) {
            unawaited(_pickCustomRange());
          } else {
            _applyPresetRange(p);
          }
        },
      );
    }

    if (isCompact) {
      final compactRangeText = _summary != null
          ? '${formatDateEs(_fromDate)} – ${formatDateEs(_toDate)} · ${_summary!.referenceFxRate} CUP'
          : activeRangeText;

      return Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          border: Border(
            bottom: BorderSide(color: AppTheme.borderColor(context)),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isNarrow)
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _PeriodPreset.values
                    .map((p) => buildPresetChip(p, compact: true))
                    .toList(),
              )
            else
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < _PeriodPreset.values.length; i++) ...[
                      buildPresetChip(_PeriodPreset.values[i]),
                      if (i < _PeriodPreset.values.length - 1)
                        const SizedBox(width: 6),
                    ],
                  ],
                ),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    compactRangeText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tabularStyle(
                      TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: muted,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<String>(
                  tooltip: 'Exportar reporte',
                  enabled: !isExporting,
                  onSelected: (value) {
                    if (value == 'excel') {
                      unawaited(_exportFile(isExcel: true));
                    } else if (value == 'pdf') {
                      unawaited(_exportFile(isExcel: false));
                    }
                  },
                  itemBuilder: (ctx) => [
                    PopupMenuItem<String>(
                      value: 'excel',
                      child: Row(
                        children: [
                          Icon(
                            Icons.table_view_rounded,
                            size: 18,
                            color: AppTheme.incomeColor(ctx),
                          ),
                          const SizedBox(width: 10),
                          const Text('Exportar Excel (.xlsx)'),
                        ],
                      ),
                    ),
                    PopupMenuItem<String>(
                      value: 'pdf',
                      child: Row(
                        children: [
                          Icon(
                            Icons.picture_as_pdf_rounded,
                            size: 18,
                            color: AppTheme.mutedText(ctx),
                          ),
                          const SizedBox(width: 10),
                          const Text('Exportar PDF'),
                        ],
                      ),
                    ),
                  ],
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: isExporting
                          ? AppTheme.subtleSurface(context)
                          : accent,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isExporting)
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: muted,
                            ),
                          )
                        else
                          Icon(
                            Icons.download_rounded,
                            size: 16,
                            color: isDark
                                ? const Color(0xFF042117)
                                : Colors.white,
                          ),
                        const SizedBox(width: 5),
                        Text(
                          isExporting ? 'Generando...' : 'Exportar',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: isExporting
                                ? muted
                                : (isDark
                                    ? const Color(0xFF042117)
                                    : Colors.white),
                          ),
                        ),
                        if (!isExporting) ...[
                          const SizedBox(width: 2),
                          Icon(
                            Icons.arrow_drop_down_rounded,
                            size: 16,
                            color: isDark
                                ? const Color(0xFF042117)
                                : Colors.white,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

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
          constraints: const BoxConstraints(maxWidth: 1200),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _PeriodPreset.values.map(buildPresetChip).toList(),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: isExporting
                                ? null
                                : () => _exportFile(isExcel: true),
                            icon: _exportingExcel
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.table_view_rounded,
                                    size: 18,
                                  ),
                            label: Text(
                              _exportingExcel
                                  ? 'Generando...'
                                  : 'Exportar Excel (.xlsx)',
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: isExporting
                                ? null
                                : () => _exportFile(isExcel: false),
                            icon: _exportingPdf
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.picture_as_pdf_rounded,
                                    size: 18,
                                  ),
                            label: Text(
                              _exportingPdf ? 'Generando...' : 'Exportar PDF',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 14,
                        runSpacing: 4,
                        children: [
                          Text(
                            activeRangeText,
                            style: tabularStyle(
                              TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: muted,
                              ),
                            ),
                          ),
                          if (_summary != null)
                            Text(
                              'Tasa ref.: ${_summary!.referenceFxRate} CUP/USD',
                              style: tabularStyle(
                                TextStyle(fontSize: 12, color: muted),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_isLoading && _summary == null) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_errorMessage != null && _summary == null) {
      return ErrorStateBox(
        message: _errorMessage!,
        onRetry: _loadStats,
      );
    }

    final summary = _summary;
    if (summary == null) {
      return const EmptyStateBox(
        icon: Icons.bar_chart_rounded,
        title: 'Sin datos disponibles',
      );
    }

    final points = _timeseries?.points ?? const <TimeseriesPoint>[];

    return RefreshIndicator(
      onRefresh: _loadStats,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1200),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
            children: [
              LayoutBuilder(
                builder: (ctx, constraints) {
                  final wide = constraints.maxWidth >= 760;
                  final partnerStats = _partnerPeriodMode ==
                          _PartnerPeriodMode.sameAsReport
                      ? summary.partnerEarnings
                      : (_partnerOverrideStats ?? summary.partnerEarnings);
                  final partnerFrom = _partnerFromDate ?? _fromDate;
                  final partnerTo = _partnerToDate ?? _toDate;

                  final partnerCard = _PartnerEarningsKpiCard(
                    stats: partnerStats,
                    selectedMode: _partnerPeriodMode,
                    fromDate: partnerFrom,
                    toDate: partnerTo,
                    isLoading: _partnerLoading,
                    errorText: _partnerError,
                    onModeSelected: (m) => unawaited(_onPartnerPeriodChanged(m)),
                  );

                  if (!wide) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _BusinessKpiCarousel(summary: summary),
                        const SizedBox(height: 14),
                        partnerCard,
                      ],
                    );
                  }

                  return Column(
                    children: [
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: _BitrideOperatingKpiCard(
                                stats: summary.bitrideOperating,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: _BitrideCapitalKpiCard(
                                stats: summary.bitrideCapital,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: _ForteEnviosKpiCard(
                                stats: summary.forteEnvios,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: _TreasuryKpiCard(stats: summary.treasury),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      partnerCard,
                    ],
                  );
                },
              ),
              const SizedBox(height: 18),
              _ChartCard(
                title: 'Ingresos vs Gastos de Bitride por período',
                subtitle: 'Valores equivalentes en USD',
                bucket: _bucket,
                onBucketChanged: (b) {
                  setState(() => _bucket = b);
                  unawaited(_loadStats());
                },
                legend: [
                  _LegendDot(
                    color: AppTheme.incomeColor(context),
                    label: 'Ingresos',
                  ),
                  const _LegendDot(color: AppColors.danger, label: 'Gastos'),
                ],
                child: _BitrideBarChart(points: points, bucket: _bucket),
              ),
              const SizedBox(height: 16),
              _ChartCard(
                title: 'Volumen de Forte Envíos vs Fondeos por período',
                subtitle: 'Valores equivalentes en USD',
                bucket: _bucket,
                onBucketChanged: (b) {
                  setState(() => _bucket = b);
                  unawaited(_loadStats());
                },
                legend: const [
                  _LegendDot(
                    color: AppColors.forteEnvios,
                    label: 'Forte Envíos',
                  ),
                  _LegendDot(color: AppColors.treasury, label: 'Fondeos'),
                ],
                child: _ForteVsFundingLineChart(
                  points: points,
                  bucket: _bucket,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BusinessKpiCarousel extends StatefulWidget {
  const _BusinessKpiCarousel({required this.summary});

  final StatsSummary summary;

  @override
  State<_BusinessKpiCarousel> createState() => _BusinessKpiCarouselState();
}

class _BusinessKpiCarouselState extends State<_BusinessKpiCarousel> {
  static const int _cardCount = 4;

  late final PageController _pageController;
  int _currentPage = 0;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(viewportFraction: 1.0);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _jumpToPage(int index) {
    if (index < 0 || index >= _cardCount) return;
    setState(() => _currentPage = index);
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accentColor(context);
    final border = AppTheme.borderColor(context);
    final subtle = AppTheme.subtleSurface(context);

    final hasExtraBitrideRows =
        parseDecimal(widget.summary.bitrideOperating.genericIncomeUsdEquiv) !=
                0 ||
            parseDecimal(
                    widget.summary.bitrideOperating.genericExpenseUsdEquiv) !=
                0;
    final double cardHeight = hasExtraBitrideRows ? 312.0 : 284.0;

    final cards = <Widget>[
      _BitrideOperatingKpiCard(
        stats: widget.summary.bitrideOperating,
        compact: true,
      ),
      _BitrideCapitalKpiCard(
        stats: widget.summary.bitrideCapital,
        compact: true,
      ),
      _ForteEnviosKpiCard(
        stats: widget.summary.forteEnvios,
        compact: true,
      ),
      _TreasuryKpiCard(
        stats: widget.summary.treasury,
        compact: true,
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: cardHeight,
          child: PageView.builder(
            controller: _pageController,
            itemCount: cards.length,
            onPageChanged: (index) {
              if (_currentPage != index) {
                setState(() => _currentPage = index);
              }
            },
            itemBuilder: (context, index) => cards[index],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _CarouselNavButton(
              isLeft: true,
              tooltip: 'Anterior',
              enabled: _currentPage > 0,
              borderColor: border,
              subtleSurface: subtle,
              onTap: () => _jumpToPage(_currentPage - 1),
            ),
            const SizedBox(width: 14),
            for (var i = 0; i < cards.length; i++)
              GestureDetector(
                onTap: () => _jumpToPage(i),
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    width: i == _currentPage ? 18 : 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: i == _currentPage ? accent : border,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              ),
            const SizedBox(width: 8),
            Text(
              '${_currentPage + 1} / ${cards.length}',
              style: tabularStyle(
                TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: AppTheme.mutedText(context),
                ),
              ),
            ),
            const SizedBox(width: 14),
            _CarouselNavButton(
              isLeft: false,
              tooltip: 'Siguiente',
              enabled: _currentPage < cards.length - 1,
              borderColor: border,
              subtleSurface: subtle,
              onTap: () => _jumpToPage(_currentPage + 1),
            ),
          ],
        ),
      ],
    );
  }
}

class _CarouselNavButton extends StatelessWidget {
  const _CarouselNavButton({
    required this.isLeft,
    required this.tooltip,
    required this.enabled,
    required this.borderColor,
    required this.subtleSurface,
    required this.onTap,
  });

  final bool isLeft;
  final String tooltip;
  final bool enabled;
  final Color borderColor;
  final Color subtleSurface;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.35,
        child: Material(
          color: subtleSurface,
          shape: CircleBorder(
            side: BorderSide(color: borderColor, width: 1),
          ),
          child: InkWell(
            onTap: enabled ? onTap : null,
            customBorder: const CircleBorder(),
            child: SizedBox(
              width: 36,
              height: 36,
              child: Center(
                child: ChevronIcon(
                  isLeft: isLeft,
                  size: 20,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _KpiValueRow extends StatelessWidget {
  const _KpiValueRow({
    required this.label,
    required this.value,
    this.labelStyle,
    this.valueStyle,
  });

  final String label;
  final String value;
  final TextStyle? labelStyle;
  final TextStyle? valueStyle;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: labelStyle,
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Align(
            alignment: Alignment.centerRight,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                value,
                maxLines: 1,
                style: valueStyle,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _KpiCardShell extends StatelessWidget {
  const _KpiCardShell({
    required this.title,
    required this.accentColor,
    required this.icon,
    required this.rows,
    this.highlightLabel,
    this.highlightValue,
    this.highlightColor,
    this.compact = false,
  });

  final String title;
  final Color accentColor;
  final IconData icon;
  final List<(String, String, Color?)> rows;
  final String? highlightLabel;
  final String? highlightValue;
  final Color? highlightColor;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: 16,
        vertical: compact ? 14 : 16,
      ),
      decoration: AppTheme.cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: accentColor.withAlpha(28),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 19, color: accentColor),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15.5,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 10 : 12),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) SizedBox(height: compact ? 6 : 7),
            _KpiValueRow(
              label: rows[i].$1,
              value: rows[i].$2,
              labelStyle: TextStyle(
                fontSize: compact ? 12.5 : 13,
                color: muted,
              ),
              valueStyle: tabularStyle(
                TextStyle(
                  fontSize: compact ? 13 : 13.5,
                  fontWeight: FontWeight.w600,
                  color: rows[i].$3,
                ),
              ),
            ),
          ],
          if (highlightLabel != null && highlightValue != null) ...[
            if (compact) const Spacer(),
            SizedBox(height: compact ? 8 : 10),
            const Divider(height: 1),
            SizedBox(height: compact ? 8 : 10),
            _KpiValueRow(
              label: highlightLabel!,
              value: highlightValue!,
              labelStyle: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: compact ? 13.5 : 14,
              ),
              valueStyle: tabularStyle(
                TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: compact ? 15.5 : 16,
                  color: highlightColor,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _BitrideOperatingKpiCard extends StatelessWidget {
  const _BitrideOperatingKpiCard({
    required this.stats,
    this.compact = false,
  });

  final BitrideOperatingStats stats;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final incomeColor = AppTheme.incomeColor(context);
    final netVal = parseDecimal(stats.netOperatingUsd);
    final netColor = netVal >= 0 ? incomeColor : AppColors.danger;

    return _KpiCardShell(
      title: 'Bitride — Operación diaria',
      accentColor: AppColors.bitride,
      icon: Icons.two_wheeler_rounded,
      compact: compact,
      rows: [
        (
          'Rentas MN',
          '${formatMoney(stats.rentalsMnCup, 'CUP')} (${formatMoney(stats.rentalsMnUsdEquiv, 'USD')})',
          incomeColor,
        ),
        (
          'Rentas extranjeros',
          formatMoney(stats.rentalsForeignUsd, 'USD'),
          incomeColor,
        ),
        (
          'Cobro daños',
          formatMoney(stats.damageChargesUsd, 'USD'),
          incomeColor,
        ),
        (
          'Pago % Admin. de negocio',
          '${formatMoney(stats.partnerCommissionCup, 'CUP')} (${formatMoney(stats.partnerCommissionUsdEquiv, 'USD')})',
          AppColors.danger,
        ),
        (
          'Mantenimiento',
          formatMoney(stats.maintenanceUsdEquiv, 'USD'),
          AppColors.danger,
        ),
        if (parseDecimal(stats.genericIncomeUsdEquiv) != 0)
          (
            'Ingresos genéricos',
            formatMoney(stats.genericIncomeUsdEquiv, 'USD'),
            incomeColor,
          ),
        if (parseDecimal(stats.genericExpenseUsdEquiv) != 0)
          (
            'Egresos genéricos',
            formatMoney(stats.genericExpenseUsdEquiv, 'USD'),
            AppColors.danger,
          ),
      ],
      highlightLabel: 'Utilidad operativa neta',
      highlightValue: formatMoney(
        stats.netOperatingUsd,
        'USD',
        showPlusSign: true,
      ),
      highlightColor: netColor,
    );
  }
}

class _BitrideCapitalKpiCard extends StatelessWidget {
  const _BitrideCapitalKpiCard({
    required this.stats,
    this.compact = false,
  });

  final BitrideCapitalStats stats;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final incomeColor = AppTheme.incomeColor(context);
    final netVal = parseDecimal(stats.netCapitalUsd);
    final netColor = netVal >= 0 ? incomeColor : AppColors.danger;

    return _KpiCardShell(
      title: 'Bitride — Capital y Flota',
      accentColor: AppColors.bitride,
      icon: Icons.inventory_2_outlined,
      compact: compact,
      rows: [
        (
          'Compras de moto',
          formatMoney(stats.motoPurchasesUsdEquiv, 'USD'),
          AppColors.danger,
        ),
        (
          'Ventas de moto',
          formatMoney(stats.motoSalesUsdEquiv, 'USD'),
          incomeColor,
        ),
        (
          'Inversiones',
          formatMoney(stats.investmentsUsdEquiv, 'USD'),
          AppColors.danger,
        ),
      ],
      highlightLabel: 'Flujo neto de capital',
      highlightValue: formatMoney(
        stats.netCapitalUsd,
        'USD',
        showPlusSign: true,
      ),
      highlightColor: netColor,
    );
  }
}

class _ForteEnviosKpiCard extends StatelessWidget {
  const _ForteEnviosKpiCard({
    required this.stats,
    this.compact = false,
  });

  final ForteEnviosStats stats;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return _KpiCardShell(
      title: 'Forte Envíos',
      accentColor: AppColors.forteEnvios,
      icon: Icons.local_shipping_rounded,
      compact: compact,
      rows: [
        ('Entregado USD', formatMoney(stats.deliveredUsd, 'USD'), null),
        ('Entregado CUP', formatMoney(stats.deliveredCup, 'CUP'), null),
        (
          'Volumen total equiv. USD',
          formatMoney(stats.deliveredTotalUsdEquiv, 'USD'),
          AppColors.forteEnvios,
        ),
        (
          'Mensajería',
          formatMoney(stats.deliveryFeesUsdEquiv, 'USD'),
          null,
        ),
        (
          'Comisión externa informativa',
          formatMoney(stats.externalCommissionUsd, 'USD'),
          null,
        ),
        ('Cantidad de remesas', '${stats.remittancesCount}', null),
        (
          'Remesas sin prueba',
          '${stats.missingProofCount}',
          stats.missingProofCount > 0
              ? AppTheme.warningColor(context)
              : AppTheme.incomeColor(context),
        ),
      ],
    );
  }
}

class _TreasuryKpiCard extends StatelessWidget {
  const _TreasuryKpiCard({
    required this.stats,
    this.compact = false,
  });

  final TreasuryStats stats;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return _KpiCardShell(
      title: 'Fondeos y Cambios',
      accentColor: AppColors.treasury,
      icon: Icons.account_balance_wallet_rounded,
      compact: compact,
      rows: [
        (
          'Fondeos recibidos',
          formatMoney(stats.fundingUsdEquiv, 'USD'),
          AppTheme.incomeColor(context),
        ),
        ('Cantidad de cambios', '${stats.swapsCount}', null),
        (
          'Volumen cambiado',
          formatMoney(stats.swapsVolumeUsdEquiv, 'USD'),
          null,
        ),
      ],
    );
  }
}

class _PartnerEarningsKpiCard extends StatelessWidget {
  const _PartnerEarningsKpiCard({
    required this.stats,
    required this.selectedMode,
    required this.fromDate,
    required this.toDate,
    required this.isLoading,
    required this.errorText,
    required this.onModeSelected,
  });

  final PartnerEarningsStats stats;
  final _PartnerPeriodMode selectedMode;
  final DateTime fromDate;
  final DateTime toDate;
  final bool isLoading;
  final String? errorText;
  final ValueChanged<_PartnerPeriodMode> onModeSelected;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    final accent = AppTheme.accentColor(context);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: accent.withAlpha(28),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(
                      Icons.person_outline_rounded,
                      size: 19,
                      color: accent,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Ganancias Admin. de negocio',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15.5,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Período: ${formatDateEs(fromDate)} – ${formatDateEs(toDate)}',
                        style: tabularStyle(
                          TextStyle(fontSize: 12, color: muted),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              PopupMenuButton<_PartnerPeriodMode>(
                tooltip: 'Filtrar período de Ganancias Admin. de negocio',
                initialValue: selectedMode,
                onSelected: onModeSelected,
                itemBuilder: (ctx) => _PartnerPeriodMode.values
                    .map(
                      (m) => PopupMenuItem<_PartnerPeriodMode>(
                        value: m,
                        child: Row(
                          children: [
                            Icon(
                              m == selectedMode
                                  ? Icons.check_rounded
                                  : Icons.calendar_today_outlined,
                              size: 16,
                              color: m == selectedMode ? accent : muted,
                            ),
                            const SizedBox(width: 8),
                            Text(m.label),
                          ],
                        ),
                      ),
                    )
                    .toList(),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.subtleSurface(context),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: selectedMode != _PartnerPeriodMode.sameAsReport
                          ? accent
                          : AppTheme.borderColor(context),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.date_range_rounded,
                        size: 15,
                        color: selectedMode != _PartnerPeriodMode.sameAsReport
                            ? accent
                            : muted,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        selectedMode.label,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color:
                              selectedMode != _PartnerPeriodMode.sameAsReport
                                  ? accent
                                  : null,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.arrow_drop_down_rounded,
                        size: 18,
                        color: muted,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (isLoading) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(minHeight: 2),
          ],
          if (errorText != null) ...[
            const SizedBox(height: 8),
            Text(
              errorText!,
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.danger,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
          const SizedBox(height: 12),
          _KpiValueRow(
            label: 'Bitride % (Pago % Admin. de negocio)',
            value: formatMoney(stats.bitrideCommissionUsdEquiv, 'USD'),
            labelStyle: TextStyle(fontSize: 13, color: muted),
            valueStyle: tabularStyle(
              const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 7),
          _KpiValueRow(
            label: 'Mensajería Forte Envíos',
            value: formatMoney(stats.forteDeliveryFeesUsdEquiv, 'USD'),
            labelStyle: TextStyle(fontSize: 13, color: muted),
            valueStyle: tabularStyle(
              const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 10),
          const Divider(height: 1),
          const SizedBox(height: 10),
          _KpiValueRow(
            label: 'Total ganado por el Admin. de negocio (equiv. USD)',
            value: formatMoney(stats.totalUsdEquiv, 'USD'),
            labelStyle: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 14,
            ),
            valueStyle: tabularStyle(
              TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 16,
                color: AppTheme.incomeColor(context),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

class _ChartCard extends StatelessWidget {
  const _ChartCard({
    required this.title,
    required this.subtitle,
    required this.bucket,
    required this.onBucketChanged,
    required this.legend,
    required this.child,
  });

  final String title;
  final String subtitle;
  final String bucket;
  final void Function(String bucket) onBucketChanged;
  final List<Widget> legend;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15.5,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 12, color: muted),
                  ),
                ],
              ),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'day', label: Text('Día')),
                  ButtonSegment(value: 'week', label: Text('Semana')),
                  ButtonSegment(value: 'month', label: Text('Mes')),
                ],
                selected: {bucket},
                onSelectionChanged: (sel) {
                  if (sel.isNotEmpty) onBucketChanged(sel.first);
                },
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 16, runSpacing: 6, children: legend),
          const SizedBox(height: 16),
          SizedBox(height: 250, child: child),
        ],
      ),
    );
  }
}

String _formatBucketLabel(DateTime dt, String bucket) {
  final local = dt.toLocal();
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
  final m = months[local.month - 1];
  if (bucket == 'month') {
    return '$m ${local.year % 100}';
  }
  return '${local.day} $m';
}

class _BitrideBarChart extends StatelessWidget {
  const _BitrideBarChart({
    required this.points,
    required this.bucket,
  });

  final List<TimeseriesPoint> points;
  final String bucket;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    if (points.isEmpty) {
      return Center(
        child: Text(
          'Sin movimientos de Bitride en este período.',
          style: TextStyle(color: muted),
        ),
      );
    }

    var maxVal = 0.0;
    for (final p in points) {
      maxVal = math.max(maxVal, parseDecimal(p.bitrideIncomeUsd));
      maxVal = math.max(maxVal, parseDecimal(p.bitrideExpenseUsd));
    }
    final maxY = maxVal <= 0 ? 100.0 : maxVal * 1.2;
    final step = math.max(1, (points.length / 6).ceil());
    final rodWidth = points.length > 20 ? 5.0 : (points.length > 10 ? 8.0 : 12.0);
    final tooltipBg = Theme.of(context).brightness == Brightness.dark
        ? AppColors.darkBg
        : AppColors.lightText;

    return BarChart(
      BarChartData(
        maxY: maxY,
        minY: 0,
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          getDrawingHorizontalLine: (_) => FlLine(
            color: AppTheme.borderColor(context),
            strokeWidth: 1,
          ),
        ),
        borderData: FlBorderData(show: false),
        barTouchData: BarTouchData(
          touchTooltipData: BarTouchTooltipData(
            getTooltipColor: (_) => tooltipBg,
            getTooltipItem: (group, groupIndex, rod, rodIndex) {
              final pt = points[group.x];
              final period = _formatBucketLabel(pt.periodStart, bucket);
              final label = rodIndex == 0 ? 'Ingresos' : 'Gastos';
              final valStr = formatMoney(rod.toY.toStringAsFixed(2), 'USD');
              return BarTooltipItem(
                '$period\n$label: $valStr',
                const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              );
            },
          ),
        ),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
          rightTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 52,
              getTitlesWidget: (val, _) => Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Text(
                  '\$${val.toInt()}',
                  style: tabularStyle(TextStyle(fontSize: 11, color: muted)),
                  textAlign: TextAlign.right,
                ),
              ),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 28,
              getTitlesWidget: (val, _) {
                final idx = val.toInt();
                if (idx < 0 || idx >= points.length || idx % step != 0) {
                  return const SizedBox.shrink();
                }
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _formatBucketLabel(points[idx].periodStart, bucket),
                    style: TextStyle(fontSize: 11, color: muted),
                  ),
                );
              },
            ),
          ),
        ),
        barGroups: [
          for (var i = 0; i < points.length; i++)
            BarChartGroupData(
              x: i,
              barsSpace: 3,
              barRods: [
                BarChartRodData(
                  toY: math.max(0, parseDecimal(points[i].bitrideIncomeUsd)),
                  color: AppTheme.incomeColor(context),
                  width: rodWidth,
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(4)),
                ),
                BarChartRodData(
                  toY: math.max(0, parseDecimal(points[i].bitrideExpenseUsd)),
                  color: AppColors.danger,
                  width: rodWidth,
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(4)),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _ForteVsFundingLineChart extends StatelessWidget {
  const _ForteVsFundingLineChart({
    required this.points,
    required this.bucket,
  });

  final List<TimeseriesPoint> points;
  final String bucket;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    if (points.isEmpty) {
      return Center(
        child: Text(
          'Sin movimientos de Forte Envíos o Fondeos en este período.',
          style: TextStyle(color: muted),
        ),
      );
    }

    var maxVal = 0.0;
    final forteSpots = <FlSpot>[];
    final fundingSpots = <FlSpot>[];

    for (var i = 0; i < points.length; i++) {
      final forte = math.max(0.0, parseDecimal(points[i].forteVolumeUsd));
      final funding = math.max(0.0, parseDecimal(points[i].fundingUsd));
      maxVal = math.max(maxVal, math.max(forte, funding));
      forteSpots.add(FlSpot(i.toDouble(), forte));
      fundingSpots.add(FlSpot(i.toDouble(), funding));
    }

    final maxY = maxVal <= 0 ? 100.0 : maxVal * 1.2;
    final maxX = points.length <= 1 ? 1.0 : (points.length - 1).toDouble();
    final step = math.max(1, (points.length / 6).ceil());
    final tooltipBg = Theme.of(context).brightness == Brightness.dark
        ? AppColors.darkBg
        : AppColors.lightText;

    return LineChart(
      LineChartData(
        minX: 0,
        maxX: maxX,
        minY: 0,
        maxY: maxY,
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          getDrawingHorizontalLine: (_) => FlLine(
            color: AppTheme.borderColor(context),
            strokeWidth: 1,
          ),
        ),
        borderData: FlBorderData(show: false),
        lineTouchData: LineTouchData(
          touchTooltipData: LineTouchTooltipData(
            getTooltipColor: (_) => tooltipBg,
            getTooltipItems: (touchedSpots) {
              return touchedSpots.map((spot) {
                final idx = spot.x.toInt().clamp(0, points.length - 1);
                final period =
                    _formatBucketLabel(points[idx].periodStart, bucket);
                final seriesLabel =
                    spot.barIndex == 0 ? 'Forte Envíos' : 'Fondeos';
                final valStr =
                    formatMoney(spot.y.toStringAsFixed(2), 'USD');
                return LineTooltipItem(
                  '$period · $seriesLabel: $valStr',
                  TextStyle(
                    color: spot.barIndex == 0
                        ? AppColors.forteEnvios
                        : AppColors.treasury,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                );
              }).toList();
            },
          ),
        ),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
          rightTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 52,
              getTitlesWidget: (val, _) => Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Text(
                  '\$${val.toInt()}',
                  style: tabularStyle(TextStyle(fontSize: 11, color: muted)),
                  textAlign: TextAlign.right,
                ),
              ),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 28,
              interval: 1,
              getTitlesWidget: (val, _) {
                final idx = val.toInt();
                if (val != idx.toDouble() ||
                    idx < 0 ||
                    idx >= points.length ||
                    idx % step != 0) {
                  return const SizedBox.shrink();
                }
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _formatBucketLabel(points[idx].periodStart, bucket),
                    style: TextStyle(fontSize: 11, color: muted),
                  ),
                );
              },
            ),
          ),
        ),
        lineBarsData: [
          LineChartBarData(
            spots: forteSpots,
            isCurved: false,
            color: AppColors.forteEnvios,
            barWidth: 2.6,
            dotData: FlDotData(show: points.length <= 20),
            belowBarData: BarAreaData(
              show: true,
              color: AppColors.forteEnvios.withAlpha(32),
            ),
          ),
          LineChartBarData(
            spots: fundingSpots,
            isCurved: false,
            color: AppColors.treasury,
            barWidth: 2.6,
            dotData: FlDotData(show: points.length <= 20),
            belowBarData: BarAreaData(
              show: true,
              color: AppColors.treasury.withAlpha(28),
            ),
          ),
        ],
      ),
    );
  }
}
