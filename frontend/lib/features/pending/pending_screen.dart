import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_client.dart';
import '../../core/notifications_provider.dart';
import '../../core/sse_client.dart';
import '../../core/theme.dart';
import '../../models/operation_models.dart';
import '../auth/auth_provider.dart';
import '../ledger/operation_actions.dart';
import '../ledger/operation_widgets.dart';

/// Bandeja de operaciones pendientes, retenidas y pendientes de visto bueno.
class PendingScreen extends ConsumerStatefulWidget {
  const PendingScreen({super.key});

  @override
  ConsumerState<PendingScreen> createState() => _PendingScreenState();
}

class _PendingScreenState extends ConsumerState<PendingScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  List<OperationModel> _pendingItems = const [];
  List<OperationModel> _unreviewedItems = const [];
  bool _loadingPending = true;
  bool _loadingUnreviewed = true;
  String? _pendingError;
  String? _unreviewedError;
  final Set<String> _busyOpIds = <String>{};

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    Future.microtask(_refreshAll);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _refreshAll() async {
    await Future.wait([
      _fetchPendingAndHeld(),
      _fetchUnreviewed(),
    ]);
  }

  Future<void> _fetchPendingAndHeld() async {
    if (mounted) {
      setState(() {
        _loadingPending = _pendingItems.isEmpty;
        _pendingError = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get<Map<String, dynamic>>(
        '/api/operations',
        queryParameters: const {
          'status': 'pending,held',
          'exclude_linked_children': 'true',
          'limit': 100,
        },
      );
      final data = resp.data;
      final list = data != null
          ? OperationListResponse.fromJson(data)
          : const OperationListResponse(items: [], total: 0);
      if (mounted) {
        setState(() {
          _pendingItems = list.items;
          _loadingPending = false;
        });
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _loadingPending = false;
          _pendingError = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingPending = false;
          _pendingError =
              'No se pudieron cargar las operaciones pendientes y retenidas.';
        });
      }
    }
  }

  Future<void> _fetchUnreviewed() async {
    if (mounted) {
      setState(() {
        _loadingUnreviewed = _unreviewedItems.isEmpty;
        _unreviewedError = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get<Map<String, dynamic>>(
        '/api/operations',
        queryParameters: const {
          'unreviewed_only': true,
          'limit': 100,
        },
      );
      final data = resp.data;
      final list = data != null
          ? OperationListResponse.fromJson(data)
          : const OperationListResponse(items: [], total: 0);
      if (mounted) {
        setState(() {
          _unreviewedItems = list.items;
          _loadingUnreviewed = false;
        });
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _loadingUnreviewed = false;
          _unreviewedError = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingUnreviewed = false;
          _unreviewedError =
              'No se pudieron cargar las operaciones por revisar.';
        });
      }
    }
  }

  void _afterOperationMutation(String message) {
    ref.invalidate(pendingBadgeCountProvider);
    showAppSnackBar(context, message);
    unawaited(_refreshAll());
  }

  Future<void> _handleReview(OperationModel op) async {
    setState(() => _busyOpIds.add(op.id));
    try {
      await OperationActionsApi.reviewOperation(ref.read(dioProvider), op.id);
      if (mounted) {
        _afterOperationMutation(
          'Visto bueno registrado para operación #${op.folio}.',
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
          'No se pudo registrar el visto bueno.',
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyOpIds.remove(op.id));
      }
    }
  }

  List<Widget> _buildReviewActions(OperationModel op) {
    final user = ref.watch(authProvider).user;
    final isBusy = _busyOpIds.contains(op.id);
    if (user == null || op.createdBy.id == user.id) {
      return const [];
    }

    return [
      FilledButton.icon(
        onPressed: isBusy ? null : () => _handleReview(op),
        icon: isBusy
            ? SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Theme.of(context).colorScheme.onPrimary,
                ),
              )
            : const Icon(Icons.verified_outlined, size: 17),
        label: const Text('Dar visto bueno'),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<RealtimeEvent>>(realtimeEventsProvider, (_, next) {
      final evt = next.valueOrNull;
      if (evt == null) return;
      if (evt.event == 'operation_created' ||
          evt.event == 'operation_updated' ||
          evt.event == 'balance_changed') {
        unawaited(_refreshAll());
      }
    });

    final isNarrow = MediaQuery.sizeOf(context).width < 430;

    return Column(
      children: [
        Container(
          color: Theme.of(context).colorScheme.surface,
          child: TabBar(
            controller: _tabController,
            tabs: [
              Tab(
                text: isNarrow
                    ? 'Pendientes (${_pendingItems.length})'
                    : 'Pendientes y Retenidos (${_pendingItems.length})',
              ),
              Tab(
                text: 'Por revisar (${_unreviewedItems.length})',
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              _OperationsTabList(
                items: _pendingItems,
                isLoading: _loadingPending,
                errorMessage: _pendingError,
                emptyIcon: Icons.done_all_rounded,
                emptyTitle: 'Sin pendientes ni retenidos',
                emptySubtitle:
                    'Todas las entregas, fondeos, reservas y depósitos están al día.',
                onRefresh: _fetchPendingAndHeld,
                showDetailCue: true,
                onTapItem: (op) => context.push('/operations/${op.id}'),
              ),
              _OperationsTabList(
                items: _unreviewedItems,
                isLoading: _loadingUnreviewed,
                errorMessage: _unreviewedError,
                emptyIcon: Icons.verified_rounded,
                emptyTitle: 'Todo revisado',
                emptySubtitle:
                    'No hay operaciones completadas por el otro usuario pendientes de visto bueno.',
                onRefresh: _fetchUnreviewed,
                actionsBuilder: _buildReviewActions,
                onTapItem: (op) => context.push('/operations/${op.id}'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _OperationsTabList extends StatelessWidget {
  const _OperationsTabList({
    required this.items,
    required this.isLoading,
    required this.errorMessage,
    required this.emptyIcon,
    required this.emptyTitle,
    required this.emptySubtitle,
    required this.onRefresh,
    this.actionsBuilder,
    this.showDetailCue = false,
    required this.onTapItem,
  });

  final List<OperationModel> items;
  final bool isLoading;
  final String? errorMessage;
  final IconData emptyIcon;
  final String emptyTitle;
  final String emptySubtitle;
  final Future<void> Function() onRefresh;
  final List<Widget> Function(OperationModel op)? actionsBuilder;
  final bool showDetailCue;
  final void Function(OperationModel op) onTapItem;

  @override
  Widget build(BuildContext context) {
    if (isLoading && items.isEmpty) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            itemCount: 4,
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemBuilder: (_, __) => const SkeletonCard(height: 82),
          ),
        ),
      );
    }

    if (errorMessage != null && items.isEmpty) {
      return ErrorStateBox(
        message: errorMessage!,
        onRetry: onRefresh,
      );
    }

    if (items.isEmpty) {
      return RefreshIndicator(
        onRefresh: onRefresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            const SizedBox(height: 60),
            EmptyStateBox(
              icon: emptyIcon,
              title: emptyTitle,
              subtitle: emptySubtitle,
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: onRefresh,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemBuilder: (ctx, index) {
              final op = items[index];
              return OperationCard(
                operation: op,
                onTap: () => onTapItem(op),
                actions: actionsBuilder?.call(op),
                showDetailCue: showDetailCue,
                showDate: true,
              );
            },
          ),
        ),
      ),
    );
  }
}
