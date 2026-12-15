import 'package:flutter/material.dart';

import 'formatters.dart';
import 'theme.dart';

const List<String> spanishMonthNames = [
  'Enero',
  'Febrero',
  'Marzo',
  'Abril',
  'Mayo',
  'Junio',
  'Julio',
  'Agosto',
  'Septiembre',
  'Octubre',
  'Noviembre',
  'Diciembre',
];

const List<String> _weekdayInitials = ['L', 'M', 'X', 'J', 'V', 'S', 'D'];

/// Rango de fechas seleccionado en español.
class SpanishDateRangeResult {
  const SpanishDateRangeResult({
    required this.from,
    required this.to,
    this.label,
  });

  final DateTime from;
  final DateTime to;
  final String? label;
}

/// Abre un diálogo 100% en español para elegir uno de los últimos 6 meses
/// o un rango personalizado (`Desde` – `Hasta`).
Future<SpanishDateRangeResult?> showSpanishPeriodPickerDialog(
  BuildContext context, {
  required DateTime initialFrom,
  required DateTime initialTo,
}) {
  return showDialog<SpanishDateRangeResult>(
    context: context,
    builder: (ctx) => _SpanishPeriodPickerDialog(
      initialFrom: initialFrom,
      initialTo: initialTo,
    ),
  );
}

/// Abre un selector de fecha individual 100% en español.
Future<DateTime?> showSpanishSingleDatePickerDialog(
  BuildContext context, {
  required DateTime initialDate,
  String title = 'Seleccionar fecha',
}) {
  return showDialog<DateTime>(
    context: context,
    builder: (ctx) => _SpanishSingleDateDialog(
      initialDate: initialDate,
      title: title,
    ),
  );
}

class _SpanishPeriodPickerDialog extends StatefulWidget {
  const _SpanishPeriodPickerDialog({
    required this.initialFrom,
    required this.initialTo,
  });

  final DateTime initialFrom;
  final DateTime initialTo;

  @override
  State<_SpanishPeriodPickerDialog> createState() =>
      _SpanishPeriodPickerDialogState();
}

class _SpanishPeriodPickerDialogState
    extends State<_SpanishPeriodPickerDialog> {
  late DateTime _from;
  late DateTime _to;
  late DateTime _visibleMonth;
  bool _pickingFrom = true;

  @override
  void initState() {
    super.initState();
    _from = DateTime(
      widget.initialFrom.year,
      widget.initialFrom.month,
      widget.initialFrom.day,
    );
    _to = DateTime(
      widget.initialTo.year,
      widget.initialTo.month,
      widget.initialTo.day,
    );
    _visibleMonth = DateTime(_to.year, _to.month, 1);
  }

  List<DateTime> _lastSixMonths() {
    final now = DateTime.now();
    return List.generate(6, (i) => DateTime(now.year, now.month - i, 1));
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  bool _isMonthSelected(DateTime monthStart) {
    final monthEnd = DateTime(monthStart.year, monthStart.month + 1, 0);
    return _isSameDay(_from, monthStart) && _isSameDay(_to, monthEnd);
  }

  void _selectMonth(DateTime monthStart) {
    final monthEnd = DateTime(monthStart.year, monthStart.month + 1, 0);
    Navigator.of(context).pop(
      SpanishDateRangeResult(
        from: monthStart,
        to: DateTime(monthEnd.year, monthEnd.month, monthEnd.day, 23, 59, 59),
        label:
            '${spanishMonthNames[monthStart.month - 1]} ${monthStart.year}',
      ),
    );
  }

  void _onDayTap(DateTime day) {
    setState(() {
      if (_pickingFrom) {
        _from = day;
        if (_to.isBefore(_from)) {
          _to = day;
        }
        _pickingFrom = false;
      } else {
        if (day.isBefore(_from)) {
          _to = _from;
          _from = day;
        } else {
          _to = day;
        }
        _pickingFrom = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    final accent = AppTheme.accentColor(context);
    final months = _lastSixMonths();

    return AlertDialog(
      title: const Text('Seleccionar período'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Acceso rápido (últimos 6 meses)',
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
                children: months.map((m) {
                  final label = '${spanishMonthNames[m.month - 1]} ${m.year}';
                  final selected = _isMonthSelected(m);
                  return ChoiceChip(
                    label: Text(label),
                    selected: selected,
                    onSelected: (_) => _selectMonth(m),
                  );
                }).toList(),
              ),
              const SizedBox(height: 16),
              const Divider(height: 1),
              const SizedBox(height: 14),
              Text(
                'Rango personalizado',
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
                    child: _RangeEndpointBox(
                      label: 'Desde',
                      value: formatDateEs(_from),
                      active: _pickingFrom,
                      accent: accent,
                      onTap: () => setState(() {
                        _pickingFrom = true;
                        _visibleMonth = DateTime(_from.year, _from.month, 1);
                      }),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _RangeEndpointBox(
                      label: 'Hasta',
                      value: formatDateEs(_to),
                      active: !_pickingFrom,
                      accent: accent,
                      onTap: () => setState(() {
                        _pickingFrom = false;
                        _visibleMonth = DateTime(_to.year, _to.month, 1);
                      }),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _SpanishCalendarMonthGrid(
                visibleMonth: _visibleMonth,
                fromDate: _from,
                toDate: _to,
                onChangeMonth: (delta) {
                  setState(() {
                    _visibleMonth = DateTime(
                      _visibleMonth.year,
                      _visibleMonth.month + delta,
                      1,
                    );
                  });
                },
                onSelectDay: _onDayTap,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: () {
            Navigator.of(context).pop(
              SpanishDateRangeResult(
                from: DateTime(_from.year, _from.month, _from.day),
                to: DateTime(_to.year, _to.month, _to.day, 23, 59, 59),
              ),
            );
          },
          child: const Text('Aplicar rango'),
        ),
      ],
    );
  }
}

class _SpanishSingleDateDialog extends StatefulWidget {
  const _SpanishSingleDateDialog({
    required this.initialDate,
    required this.title,
  });

  final DateTime initialDate;
  final String title;

  @override
  State<_SpanishSingleDateDialog> createState() =>
      _SpanishSingleDateDialogState();
}

class _SpanishSingleDateDialogState extends State<_SpanishSingleDateDialog> {
  late DateTime _selected;
  late DateTime _visibleMonth;

  @override
  void initState() {
    super.initState();
    _selected = DateTime(
      widget.initialDate.year,
      widget.initialDate.month,
      widget.initialDate.day,
    );
    _visibleMonth = DateTime(_selected.year, _selected.month, 1);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              formatDateEs(_selected),
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: AppTheme.accentColor(context),
              ),
            ),
            const SizedBox(height: 12),
            _SpanishCalendarMonthGrid(
              visibleMonth: _visibleMonth,
              fromDate: _selected,
              toDate: _selected,
              onChangeMonth: (delta) {
                setState(() {
                  _visibleMonth = DateTime(
                    _visibleMonth.year,
                    _visibleMonth.month + delta,
                    1,
                  );
                });
              },
              onSelectDay: (d) => setState(() => _selected = d),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_selected),
          child: const Text('Aceptar'),
        ),
      ],
    );
  }
}

class _RangeEndpointBox extends StatelessWidget {
  const _RangeEndpointBox({
    required this.label,
    required this.value,
    required this.active,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final String value;
  final bool active;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: active ? accent.withAlpha(24) : AppTheme.subtleSurface(context),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: active ? accent : AppTheme.borderColor(context),
            width: active ? 1.4 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: active ? accent : muted,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              value,
              style: tabularStyle(
                const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SpanishCalendarMonthGrid extends StatelessWidget {
  const _SpanishCalendarMonthGrid({
    required this.visibleMonth,
    required this.fromDate,
    required this.toDate,
    required this.onChangeMonth,
    required this.onSelectDay,
  });

  final DateTime visibleMonth;
  final DateTime fromDate;
  final DateTime toDate;
  final ValueChanged<int> onChangeMonth;
  final ValueChanged<DateTime> onSelectDay;

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    final accent = AppTheme.accentColor(context);
    final daysInMonth =
        DateTime(visibleMonth.year, visibleMonth.month + 1, 0).day;
    final firstWeekdayOffset = visibleMonth.weekday - 1; // 0 = Lunes
    final totalCells = firstWeekdayOffset + daysInMonth;
    final rowCount = (totalCells / 7).ceil();
    final today = DateTime.now();

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.subtleSurface(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.borderColor(context)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'Mes anterior',
                visualDensity: VisualDensity.compact,
                onPressed: () => onChangeMonth(-1),
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Expanded(
                child: Text(
                  '${spanishMonthNames[visibleMonth.month - 1]} ${visibleMonth.year}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Mes siguiente',
                visualDensity: VisualDensity.compact,
                onPressed: () => onChangeMonth(1),
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: _weekdayInitials
                .map(
                  (w) => Expanded(
                    child: Center(
                      child: Text(
                        w,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: muted,
                        ),
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 4),
          for (var row = 0; row < rowCount; row++)
            Row(
              children: List.generate(7, (col) {
                final cellIdx = row * 7 + col;
                final dayNum = cellIdx - firstWeekdayOffset + 1;
                if (dayNum < 1 || dayNum > daysInMonth) {
                  return const Expanded(child: SizedBox(height: 34));
                }
                final date =
                    DateTime(visibleMonth.year, visibleMonth.month, dayNum);
                final isEndpoint =
                    _isSameDay(date, fromDate) || _isSameDay(date, toDate);
                final inRange = !date.isBefore(fromDate) &&
                    !date.isAfter(toDate);
                final isToday = _isSameDay(date, today);

                return Expanded(
                  child: InkWell(
                    onTap: () => onSelectDay(date),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      height: 34,
                      margin: const EdgeInsets.all(1.5),
                      decoration: BoxDecoration(
                        color: isEndpoint
                            ? accent
                            : (inRange
                                ? accent.withAlpha(32)
                                : Colors.transparent),
                        borderRadius: BorderRadius.circular(8),
                        border: isToday && !isEndpoint
                            ? Border.all(color: accent.withAlpha(140))
                            : null,
                      ),
                      child: Center(
                        child: Text(
                          '$dayNum',
                          style: tabularStyle(
                            TextStyle(
                              fontSize: 12.5,
                              fontWeight: isEndpoint
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: isEndpoint
                                  ? (Theme.of(context).brightness ==
                                          Brightness.dark
                                      ? const Color(0xFF042117)
                                      : Colors.white)
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),
        ],
      ),
    );
  }
}
