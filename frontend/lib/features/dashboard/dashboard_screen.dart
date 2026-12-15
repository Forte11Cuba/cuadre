import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_client.dart';
import '../../core/formatters.dart';
import '../../core/labels_es.dart';
import '../../core/sse_client.dart';
import '../../core/theme.dart';
import '../../core/whatsapp_logo.dart';
import '../../models/account_models.dart';
import 'balances_provider.dart';

/// Pantalla principal de Cajas: resumen USD, tasa de referencia y 4 cajas.
class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  bool _isRefreshingFx = false;

  Future<void> _onRefreshBalances() async {
    ref.invalidate(balancesProvider);
    await ref.read(balancesProvider.future);
  }

  Future<void> _onRefreshFx() async {
    if (_isRefreshingFx) return;
    setState(() => _isRefreshingFx = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final fx = await refreshFxRate(ref);
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              'Tasa actualizada: 1 USD = ${formatMoney(fx.cupPerUsd, 'CUP')}',
            ),
          ),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text(e.message)),
        );
      }
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('No se pudo actualizar la tasa de cambio.'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isRefreshingFx = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<RealtimeEvent>>(realtimeEventsProvider, (_, next) {
      final evt = next.valueOrNull;
      if (evt == null) return;
      if (evt.event == 'balance_changed' ||
          evt.event == 'operation_created' ||
          evt.event == 'operation_updated') {
        ref.invalidate(balancesProvider);
      }
    });

    final balancesAsync = ref.watch(balancesProvider);

    return RefreshIndicator(
      onRefresh: _onRefreshBalances,
      child: balancesAsync.when(
        loading: () => LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final isWide = width >= 920;
            final columns = width >= 1120 ? 4 : (width >= 600 ? 2 : 1);

            Widget buildSkeletonGrid() {
              if (columns == 1) {
                return const Column(
                  children: [
                    SkeletonCard(height: 148),
                    SizedBox(height: 14),
                    SkeletonCard(height: 148),
                    SizedBox(height: 14),
                    SkeletonCard(height: 148),
                    SizedBox(height: 14),
                    SkeletonCard(height: 148),
                  ],
                );
              }

              final rows = <Widget>[];
              for (var i = 0; i < 4; i += columns) {
                rows.add(
                  Row(
                    children: [
                      for (var j = 0; j < columns; j++) ...[
                        const Expanded(child: SkeletonCard(height: 148)),
                        if (j < columns - 1) const SizedBox(width: 14),
                      ],
                    ],
                  ),
                );
                if (i + columns < 4) {
                  rows.add(const SizedBox(height: 14));
                }
              }
              return Column(children: rows);
            }

            final isMobileViewport = MediaQuery.sizeOf(context).width < 840;

            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                isWide ? 28 : 16,
                isWide ? 24 : 18,
                isWide ? 28 : 16,
                isMobileViewport ? 96 : 36,
              ),
              children: [
                const SkeletonCard(height: 108),
                const SizedBox(height: 22),
                const Divider(height: 1),
                const SizedBox(height: 22),
                const _SectionHeader(
                  title: 'Cajas',
                  subtitle: 'Saldo físico y disponibilidad operativa',
                ),
                const SizedBox(height: 14),
                buildSkeletonGrid(),
              ],
            );
          },
        ),
        error: (err, _) => ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(24),
          children: [
            const SizedBox(height: 80),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Container(
                  padding: const EdgeInsets.all(24),
                  decoration: AppTheme.cardDecoration(
                    context,
                    borderColor: AppColors.danger.withAlpha(100),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.cloud_off_rounded,
                        size: 36,
                        color: AppColors.danger,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        err is ApiException
                            ? err.message
                            : 'No se pudieron cargar los saldos.',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () => ref.invalidate(balancesProvider),
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Reintentar'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        data: (balances) {
          return LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final isWide = width >= 920;
              final isMobileViewport = MediaQuery.sizeOf(context).width < 840;

              return ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  isWide ? 28 : 16,
                  isWide ? 24 : 18,
                  isWide ? 28 : 16,
                  isMobileViewport ? 96 : 36,
                ),
                children: [
                  _TopSummaryHeader(
                    fxRate: balances.fxRate,
                    totals: balances.totalsUsdEquiv,
                    isRefreshingFx: _isRefreshingFx,
                    onRefreshFx: _onRefreshFx,
                    isWide: isWide,
                  ),
                  const SizedBox(height: 22),
                  const Divider(height: 1),
                  const SizedBox(height: 22),
                  const _SectionHeader(
                    title: 'Cajas',
                    subtitle: 'Saldo físico y disponibilidad operativa',
                  ),
                  const SizedBox(height: 14),
                  _AccountsGrid(
                    accounts: balances.accounts,
                    maxWidth: width,
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

/// Barra superior limpia: disponible total USD protagonista, métricas secundarias en línea y píldora FX.
class _TopSummaryHeader extends StatelessWidget {
  const _TopSummaryHeader({
    required this.fxRate,
    required this.totals,
    required this.isRefreshingFx,
    required this.onRefreshFx,
    required this.isWide,
  });

  final FxRateInfo fxRate;
  final TotalsUsdEquiv totals;
  final bool isRefreshingFx;
  final VoidCallback onRefreshFx;
  final bool isWide;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    final availableVal = parseDecimal(totals.availableUsd);
    final heldVal = parseDecimal(totals.heldUsd);
    final isNegative = availableVal < 0;

    final fxPill = _FxRatePill(
      fxRate: fxRate,
      isRefreshing: isRefreshingFx,
      onRefresh: onRefreshFx,
    );

    final heroBalance = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: isNegative
                    ? AppColors.danger
                    : AppTheme.accentColor(context),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 7),
            Text(
              'Disponible total equivalente en USD',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: muted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: SplitAmountText(
            amount: totals.availableUsd,
            currency: 'USD',
            fontSize: isWide ? 36 : 30,
            secondaryFontSize: isWide ? 18 : 16,
            mainColor: isNegative ? AppColors.danger : null,
          ),
        ),
      ],
    );

    final inlineMetrics = Wrap(
      spacing: isWide ? 28 : 20,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _InlineMetric(
          label: 'Físico',
          value: formatMoney(totals.physicalUsd, 'USD'),
        ),
        _InlineMetric(
          label: 'Retenido',
          value: formatMoney(totals.heldUsd, 'USD'),
          valueColor: heldVal > 0 ? AppTheme.warningColor(context) : null,
        ),
        _InlineMetric(
          label: 'Proyectado',
          value: formatMoney(totals.projectedUsd, 'USD'),
        ),
      ],
    );

    if (isWide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: heroBalance),
              const SizedBox(width: 16),
              fxPill,
            ],
          ),
          const SizedBox(height: 20),
          inlineMetrics,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        fxPill,
        const SizedBox(height: 16),
        heroBalance,
        const SizedBox(height: 18),
        inlineMetrics,
      ],
    );
  }
}

class _InlineMetric extends StatelessWidget {
  const _InlineMetric({
    required this.label,
    required this.value,
    this.valueColor,
  });

  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: muted,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          style: tabularStyle(
            TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: valueColor,
            ),
          ),
        ),
      ],
    );
  }
}

class _FxRatePill extends StatelessWidget {
  const _FxRatePill({
    required this.fxRate,
    required this.isRefreshing,
    required this.onRefresh,
  });

  final FxRateInfo fxRate;
  final bool isRefreshing;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    final rateText = formatMoney(fxRate.cupPerUsd, 'CUP');
    final isNarrow = MediaQuery.sizeOf(context).width < 390;

    return Tooltip(
      message:
          'Referencia El Toque / Yadio · Actualizada ${formatRelativeTimeEs(fxRate.fetchedAt)}',
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
        decoration: BoxDecoration(
          color: AppTheme.subtleSurface(context),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: fxRate.stale
                ? AppTheme.warningColor(context).withAlpha(110)
                : AppTheme.borderColor(context),
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.currency_exchange_rounded,
              size: 14,
              color: fxRate.stale ? AppTheme.warningColor(context) : muted,
            ),
            const SizedBox(width: 8),
            Text(
              '1 USD = $rateText',
              style: tabularStyle(
                const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (fxRate.stale) ...[
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  isNarrow ? '· Desact.' : '· Desactualizada',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.warningColor(context),
                  ),
                ),
              ),
            ] else ...[
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '· ${formatRelativeTimeEs(fxRate.fetchedAt)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: muted,
                  ),
                ),
              ),
            ],
            const SizedBox(width: 6),
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: isRefreshing ? null : onRefresh,
                borderRadius: BorderRadius.circular(999),
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: isRefreshing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 1.8),
                        )
                      : Icon(
                          Icons.refresh_rounded,
                          size: 15,
                          color: muted,
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AccountsGrid extends StatelessWidget {
  const _AccountsGrid({
    required this.accounts,
    required this.maxWidth,
  });

  final List<AccountBalance> accounts;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    if (accounts.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(24),
        decoration: AppTheme.cardDecoration(context),
        child: const Center(
          child: Text('No hay cajas activas configuradas.'),
        ),
      );
    }

    final columns = maxWidth >= 1120
        ? 4
        : (maxWidth >= 600 ? 2 : 1);

    if (columns == 1) {
      return _AccountsCarousel(accounts: accounts);
    }

    final rows = <Widget>[];
    for (var i = 0; i < accounts.length; i += columns) {
      final rowItems = accounts.skip(i).take(columns).toList();
      rows.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var j = 0; j < columns; j++) ...[
                Expanded(
                  child: j < rowItems.length
                      ? _AccountCard(account: rowItems[j])
                      : const SizedBox.shrink(),
                ),
                if (j < columns - 1) const SizedBox(width: 14),
              ],
            ],
          ),
        ),
      );
      if (i + columns < accounts.length) {
        rows.add(const SizedBox(height: 14));
      }
    }

    return Column(children: rows);
  }
}

class _AccountsCarousel extends StatefulWidget {
  const _AccountsCarousel({required this.accounts});

  final List<AccountBalance> accounts;

  @override
  State<_AccountsCarousel> createState() => _AccountsCarouselState();
}

class _AccountsCarouselState extends State<_AccountsCarousel> {
  late final PageController _pageController;
  int _currentPage = 0;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(viewportFraction: 1.0);
  }

  @override
  void didUpdateWidget(covariant _AccountsCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.accounts.isNotEmpty && _currentPage >= widget.accounts.length) {
      _currentPage = widget.accounts.length - 1;
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _jumpToPage(int index) {
    if (index < 0 || index >= widget.accounts.length) return;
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

    final anyDeficit = widget.accounts.any((a) => a.hasDeficit);
    final anyHeld = widget.accounts.any((a) => parseDecimal(a.heldBalance) > 0);
    final double cardHeight = (anyDeficit && anyHeld)
        ? 290
        : (anyDeficit || anyHeld ? 270 : 256);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: cardHeight,
          child: PageView.builder(
            controller: _pageController,
            itemCount: widget.accounts.length,
            onPageChanged: (index) {
              if (_currentPage != index) {
                setState(() => _currentPage = index);
              }
            },
            itemBuilder: (context, index) =>
                _AccountCard(account: widget.accounts[index]),
          ),
        ),
        const SizedBox(height: 12),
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
            for (var i = 0; i < widget.accounts.length; i++)
              GestureDetector(
                onTap: () => _jumpToPage(i),
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    width: i == _currentPage ? 18 : 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: widget.accounts[i].hasDeficit
                          ? (i == _currentPage
                              ? AppColors.danger
                              : AppColors.danger.withAlpha(140))
                          : (i == _currentPage ? accent : border),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              ),
            const SizedBox(width: 8),
            Text(
              '${_currentPage + 1} / ${widget.accounts.length}',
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
              enabled: _currentPage < widget.accounts.length - 1,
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

class _AccountCard extends StatelessWidget {
  const _AccountCard({required this.account});

  final AccountBalance account;

  String _kindTag(String code) {
    return switch (code) {
      'usd_cash' || 'cup_cash' => 'Efectivo',
      'usd_clasica' || 'cup_card' => 'Tarjeta',
      _ => account.currency,
    };
  }

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    final incomeColor = AppTheme.incomeColor(context);
    final warningColor = AppTheme.warningColor(context);
    final heldValue = parseDecimal(account.heldBalance);
    final floatingInValue = parseDecimal(account.floatingIn);
    final floatingOutValue = parseDecimal(account.floatingOut);
    final isMobile = MediaQuery.sizeOf(context).width < 600;

    return Container(
      decoration: AppTheme.cardDecoration(
        context,
        borderColor:
            account.hasDeficit ? AppColors.danger.withAlpha(140) : null,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => context.go('/pizarra?account=${account.code}'),
          child: Padding(
            padding: EdgeInsets.all(isMobile ? 16 : 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              LabelsEs.accountCodeLabel(account.code),
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                                letterSpacing: -0.2,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 16,
                            color: muted,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppTheme.subtleSurface(context),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: AppTheme.borderColor(context),
                          width: 1,
                        ),
                      ),
                      child: Text(
                        _kindTag(account.code),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: muted,
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: isMobile ? 12 : 18),
                Text(
                  'Saldo físico',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: muted,
                  ),
                ),
                const SizedBox(height: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: SplitAmountText(
                    amount: account.physicalBalance,
                    currency: account.currency,
                    fontSize: 25,
                    secondaryFontSize: 13.5,
                  ),
                ),
                if (account.hasDeficit) ...[
                  SizedBox(height: isMobile ? 10 : 12),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    decoration: BoxDecoration(
                      color: AppColors.danger.withAlpha(18),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.danger.withAlpha(80)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          size: 14,
                          color: AppColors.danger,
                        ),
                        SizedBox(width: 6),
                        Text(
                          'Déficit de liquidez',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.danger,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const Spacer(),
                SizedBox(height: isMobile ? 10 : 14),
                const Divider(height: 1),
                SizedBox(height: isMobile ? 10 : 14),
                _BalanceRow(
                  label: 'Disponible',
                  value: formatMoney(account.availableBalance, account.currency),
                  isBold: true,
                  labelColor: account.hasDeficit ? AppColors.danger : null,
                  valueColor: account.hasDeficit ? AppColors.danger : null,
                ),
                _BalanceRow(
                  label: 'Por recibir',
                  value: floatingInValue > 0
                      ? '+ ${formatMoney(account.floatingIn, account.currency)}'
                      : formatMoney(account.floatingIn, account.currency),
                  labelColor: muted,
                  valueColor: floatingInValue > 0 ? incomeColor : muted,
                ),
                _BalanceRow(
                  label: 'Por entregar',
                  value: floatingOutValue > 0
                      ? '- ${formatMoney(account.floatingOut, account.currency)}'
                      : formatMoney(account.floatingOut, account.currency),
                  labelColor: muted,
                  valueColor: floatingOutValue > 0 ? warningColor : muted,
                ),
                if (heldValue > 0)
                  _BalanceRow(
                    label: 'Retenido',
                    value: formatMoney(account.heldBalance, account.currency),
                    labelColor: muted,
                    valueColor: warningColor,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BalanceRow extends StatelessWidget {
  const _BalanceRow({
    required this.label,
    required this.value,
    this.labelColor,
    this.valueColor,
    this.isBold = false,
  });

  final String label;
  final String value;
  final Color? labelColor;
  final Color? valueColor;
  final bool isBold;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: isBold ? FontWeight.w600 : FontWeight.w400,
              color: labelColor,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
              style: tabularStyle(
                TextStyle(
                  fontSize: 13,
                  fontWeight: isBold ? FontWeight.w600 : FontWeight.w500,
                  color: valueColor,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    required this.subtitle,
  });

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
                letterSpacing: -0.2,
              ),
        ),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style: TextStyle(
            fontSize: 12.5,
            color: AppTheme.mutedText(context),
          ),
        ),
      ],
    );
  }
}
