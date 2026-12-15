import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/auth/auth_provider.dart';
import '../models/notification_models.dart';
import 'formatters.dart';
import 'labels_es.dart';
import 'notifications_provider.dart';
import 'sse_client.dart';
import 'theme.dart';
import 'whatsapp_logo.dart';

/// Firma para construir íconos vectoriales personalizados en navegación.
typedef DestinationIconBuilder = Widget Function(
  Color color,
  double size,
  bool selected,
);

Widget _buildAgendaIcon(Color color, double size, bool selected) {
  return AgendaIcon(color: color, size: size, selected: selected);
}

/// Destinos principales de la aplicación.
class AppDestination {
  const AppDestination({
    required this.route,
    required this.label,
    this.icon,
    this.selectedIcon,
    this.customIcon,
  });

  final String route;
  final String label;
  final IconData? icon;
  final IconData? selectedIcon;
  final DestinationIconBuilder? customIcon;
}

const List<AppDestination> appDestinations = [
  AppDestination(
    route: '/cajas',
    label: 'Cajas',
    icon: Icons.account_balance_wallet_outlined,
    selectedIcon: Icons.account_balance_wallet_rounded,
  ),
  AppDestination(
    route: '/pendientes',
    label: 'Pendientes',
    icon: Icons.pending_actions_outlined,
    selectedIcon: Icons.pending_actions_rounded,
  ),
  AppDestination(
    route: '/pizarra',
    label: 'Pizarra',
    icon: Icons.receipt_long_outlined,
    selectedIcon: Icons.receipt_long_rounded,
  ),
  AppDestination(
    route: '/reportes',
    label: 'Reportes',
    icon: Icons.bar_chart_outlined,
    selectedIcon: Icons.bar_chart_rounded,
  ),
  AppDestination(
    route: '/agenda',
    label: 'Agenda',
    customIcon: _buildAgendaIcon,
  ),
];

/// Shell responsive con NavigationBar (< 840px) y NavigationRail (>= 840px).
class AppShell extends ConsumerStatefulWidget {
  const AppShell({
    super.key,
    required this.currentPath,
    required this.child,
    this.onCreateOperation,
  });

  final String currentPath;
  final Widget child;
  final VoidCallback? onCreateOperation;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      ref.read(notificationsProvider.notifier).refresh();
    });
  }

  int _selectedIndex() {
    for (var i = 0; i < appDestinations.length; i++) {
      if (widget.currentPath.startsWith(appDestinations[i].route)) {
        return i;
      }
    }
    return 0;
  }

  String _currentTitle(int index, {required bool isWide}) {
    return switch (index) {
      0 => 'Cajas',
      1 => 'Pendientes',
      2 => isWide ? 'Pizarra de Eventos' : 'Pizarra',
      3 => 'Reportes',
      4 => 'Agenda',
      _ => 'Cuadre',
    };
  }

  Future<void> _confirmLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cerrar sesión'),
        content: const Text(
          '¿Seguro que deseas salir de tu cuenta en este dispositivo?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.danger,
              foregroundColor: Colors.white,
            ),
            child: const Text('Cerrar sesión'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      ref.read(notificationsProvider.notifier).clear();
      await ref.read(authProvider.notifier).logout();
    }
  }

  void _openNotificationsPanel({required bool isWide}) {
    unawaited(ref.read(notificationsProvider.notifier).refresh());

    if (isWide) {
      showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Cerrar notificaciones',
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (ctx, _, __) {
          return Align(
            alignment: Alignment.centerRight,
            child: Material(
              color: Theme.of(ctx).colorScheme.surface,
              elevation: 0,
              shape: Border(
                left: BorderSide(color: AppTheme.borderColor(ctx), width: 1),
              ),
              child: SizedBox(
                width: 400,
                height: double.infinity,
                child: SafeArea(
                  child: _NotificationsPanelContent(
                    onOpenOperation: (operationId) {
                      Navigator.of(ctx).pop();
                      context.push('/operations/$operationId');
                    },
                    onClose: () => Navigator.of(ctx).pop(),
                  ),
                ),
              ),
            ),
          );
        },
        transitionBuilder: (ctx, anim, _, child) {
          final offset = Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic));
          return SlideTransition(position: offset, child: child);
        },
      );
      return;
    }

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => FractionallySizedBox(
        heightFactor: 0.78,
        child: _NotificationsPanelContent(
          onOpenOperation: (operationId) {
            Navigator.of(ctx).pop();
            context.push('/operations/$operationId');
          },
          onClose: () => Navigator.of(ctx).pop(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Escucha SSE para actualizar el badge de pendientes en tiempo real.
    ref.listen<AsyncValue<RealtimeEvent>>(realtimeEventsProvider, (_, next) {
      final evt = next.valueOrNull;
      if (evt == null) return;
      if (evt.event == 'operation_created' ||
          evt.event == 'operation_updated' ||
          evt.event == 'balance_changed') {
        ref.invalidate(pendingBadgeCountProvider);
      }
    });

    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 840;
    final isExtendedRail = width >= 1120;
    final selectedIndex = _selectedIndex();

    final authState = ref.watch(authProvider);
    final user = authState.user;
    final roleLabel =
        user != null ? LabelsEs.userRoleLabel(user.role) : '';
    final showRoleInChip = user != null &&
        isWide &&
        user.displayName.trim().toLowerCase() !=
            roleLabel.trim().toLowerCase();
    final notifState = ref.watch(notificationsProvider);
    final pendingCount = ref.watch(pendingBadgeCountProvider).valueOrNull ?? 0;
    final themeMode = ref.watch(themeModeProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = AppTheme.mutedText(context);

    Widget buildDestinationIcon(
      AppDestination dest, {
      required bool selected,
      required bool showPendingBadge,
    }) {
      Widget iconWidget;
      if (dest.customIcon != null) {
        iconWidget = Builder(
          builder: (ctx) {
            final themeIcon = IconTheme.of(ctx);
            final color = themeIcon.color ??
                (selected ? AppTheme.accentColor(ctx) : AppTheme.mutedText(ctx));
            final size = themeIcon.size ?? 22.0;
            return dest.customIcon!(color, size, selected);
          },
        );
      } else {
        iconWidget = Icon(selected ? dest.selectedIcon : dest.icon);
      }

      if (!showPendingBadge || pendingCount <= 0) return iconWidget;
      return Badge(
        backgroundColor: AppColors.danger,
        textColor: Colors.white,
        label: Text(pendingCount > 99 ? '99+' : '$pendingCount'),
        child: iconWidget,
      );
    }

    Widget? buildFloatingActionButton() {
      final onCreate = widget.onCreateOperation;
      if (onCreate == null) return null;
      if (isWide) {
        return FloatingActionButton.extended(
          onPressed: onCreate,
          icon: const Icon(Icons.add_rounded),
          label: const Text('Nueva operación'),
        );
      }
      if (widget.currentPath.startsWith('/reportes') ||
          widget.currentPath.startsWith('/agenda')) {
        return null;
      }
      return FloatingActionButton(
        onPressed: onCreate,
        tooltip: 'Nueva operación',
        shape: const CircleBorder(),
        child: const Icon(Icons.add_rounded),
      );
    }

    final trimmedName = user?.displayName.trim() ?? '';
    final userInitial =
        trimmedName.isNotEmpty ? trimmedName[0].toUpperCase() : null;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: isWide ? 24 : 16,
        title: Row(
          children: [
            if (!isWide) ...[
              SizedBox(
                width: 30,
                height: 30,
                child: Image.asset(
                  'assets/logo_transparent.png',
                  fit: BoxFit.contain,
                ),
              ),
              const SizedBox(width: 10),
            ],
            Flexible(
              child: Text(
                _currentTitle(selectedIndex, isWide: isWide),
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.2,
                ),
              ),
            ),
          ],
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(
            height: 1,
            color: AppTheme.borderColor(context),
          ),
        ),
        actions: [
          if (isWide) ...[
            if (user != null)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppTheme.subtleSurface(context),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: AppTheme.borderColor(context),
                      width: 1,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        user.isAdmin
                            ? Icons.verified_user_outlined
                            : Icons.person_outline_rounded,
                        size: 14,
                        color: muted,
                      ),
                      const SizedBox(width: 6),
                      Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: user.displayName,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                            ),
                            if (showRoleInChip)
                              TextSpan(
                                text: ' · $roleLabel',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w400,
                                  color: muted,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            IconButton(
              tooltip: 'Notificaciones',
              color: muted,
              onPressed: () => _openNotificationsPanel(isWide: isWide),
              icon: notifState.unreadCount > 0
                  ? Badge(
                      backgroundColor: AppColors.danger,
                      textColor: Colors.white,
                      label: Text(
                        notifState.unreadCount > 99
                            ? '99+'
                            : '${notifState.unreadCount}',
                      ),
                      child: const Icon(Icons.notifications_outlined, size: 20),
                    )
                  : const Icon(Icons.notifications_outlined, size: 20),
            ),
            IconButton(
              tooltip: isDark ? 'Cambiar a tema claro' : 'Cambiar a tema oscuro',
              color: muted,
              onPressed: () {
                ref.read(themeModeProvider.notifier).setThemeMode(
                      themeMode == ThemeMode.dark
                          ? ThemeMode.light
                          : ThemeMode.dark,
                    );
              },
              icon: Icon(
                isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
                size: 20,
              ),
            ),
            IconButton(
              tooltip: 'Cerrar sesión',
              color: muted,
              onPressed: _confirmLogout,
              icon: const Icon(Icons.logout_rounded, size: 20),
            ),
          ] else ...[
            IconButton(
              tooltip: 'Notificaciones',
              color: muted,
              onPressed: () => _openNotificationsPanel(isWide: isWide),
              icon: notifState.unreadCount > 0
                  ? Badge(
                      backgroundColor: AppColors.danger,
                      textColor: Colors.white,
                      label: Text(
                        notifState.unreadCount > 99
                            ? '99+'
                            : '${notifState.unreadCount}',
                      ),
                      child: const Icon(Icons.notifications_outlined, size: 20),
                    )
                  : const Icon(Icons.notifications_outlined, size: 20),
            ),
            PopupMenuButton<String>(
              tooltip: 'Menú de usuario',
              onSelected: (value) {
                if (value == 'theme') {
                  ref.read(themeModeProvider.notifier).setThemeMode(
                        themeMode == ThemeMode.dark
                            ? ThemeMode.light
                            : ThemeMode.dark,
                      );
                } else if (value == 'logout') {
                  _confirmLogout();
                }
              },
              itemBuilder: (ctx) => [
                if (user != null) ...[
                  PopupMenuItem<String>(
                    enabled: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          user.displayName,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(ctx).colorScheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          roleLabel,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppTheme.mutedText(ctx),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const PopupMenuDivider(height: 1),
                ],
                PopupMenuItem<String>(
                  value: 'theme',
                  child: Row(
                    children: [
                      Icon(
                        isDark
                            ? Icons.light_mode_rounded
                            : Icons.dark_mode_rounded,
                        size: 18,
                        color: muted,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        isDark
                            ? 'Cambiar a modo claro'
                            : 'Cambiar a modo oscuro',
                      ),
                    ],
                  ),
                ),
                const PopupMenuDivider(height: 1),
                const PopupMenuItem<String>(
                  value: 'logout',
                  child: Row(
                    children: [
                      Icon(
                        Icons.logout_rounded,
                        size: 18,
                        color: AppColors.danger,
                      ),
                      SizedBox(width: 10),
                      Text(
                        'Cerrar sesión',
                        style: TextStyle(color: AppColors.danger),
                      ),
                    ],
                  ),
                ),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppTheme.subtleSurface(context),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: AppTheme.borderColor(context),
                      width: 1,
                    ),
                  ),
                  child: userInitial != null
                      ? Text(
                          userInitial,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        )
                      : Icon(
                          Icons.person_outline_rounded,
                          size: 17,
                          color: muted,
                        ),
                ),
              ),
            ),
          ],
          const SizedBox(width: 8),
        ],
      ),
      body: isWide
          ? Row(
              children: [
                NavigationRail(
                  extended: isExtendedRail,
                  minExtendedWidth: 210,
                  selectedIndex: selectedIndex,
                  onDestinationSelected: (idx) {
                    context.go(appDestinations[idx].route);
                  },
                  leading: Padding(
                    padding: const EdgeInsets.fromLTRB(0, 16, 0, 16),
                    child: SizedBox(
                      width: 48,
                      height: 48,
                      child: Image.asset(
                        'assets/logo_transparent.png',
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                  destinations: [
                    for (var i = 0; i < appDestinations.length; i++)
                      NavigationRailDestination(
                        icon: buildDestinationIcon(
                          appDestinations[i],
                          selected: false,
                          showPendingBadge: i == 1,
                        ),
                        selectedIcon: buildDestinationIcon(
                          appDestinations[i],
                          selected: true,
                          showPendingBadge: i == 1,
                        ),
                        label: Text(appDestinations[i].label),
                      ),
                  ],
                ),
                VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: AppTheme.borderColor(context),
                ),
                Expanded(child: widget.child),
              ],
            )
          : widget.child,
      floatingActionButton: buildFloatingActionButton(),
      bottomNavigationBar: isWide
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Divider(
                  height: 1,
                  color: AppTheme.borderColor(context),
                ),
                NavigationBar(
                  selectedIndex: selectedIndex,
                  onDestinationSelected: (idx) {
                    context.go(appDestinations[idx].route);
                  },
                  destinations: [
                    for (var i = 0; i < appDestinations.length; i++)
                      NavigationDestination(
                        icon: buildDestinationIcon(
                          appDestinations[i],
                          selected: false,
                          showPendingBadge: i == 1,
                        ),
                        selectedIcon: buildDestinationIcon(
                          appDestinations[i],
                          selected: true,
                          showPendingBadge: i == 1,
                        ),
                        label: appDestinations[i].label,
                      ),
                  ],
                ),
              ],
            ),
    );
  }
}

class _NotificationsPanelContent extends ConsumerWidget {
  const _NotificationsPanelContent({
    required this.onOpenOperation,
    required this.onClose,
  });

  final void Function(String operationId) onOpenOperation;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(notificationsProvider);
    final muted = AppTheme.mutedText(context);
    final accent = AppTheme.accentColor(context);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 8, 12),
          child: Row(
            children: [
              Icon(Icons.notifications_none_rounded, size: 20, color: muted),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Notificaciones',
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              if (state.unreadCount > 0)
                TextButton(
                  onPressed: () {
                    ref.read(notificationsProvider.notifier).markAllRead();
                  },
                  child: const Text('Marcar todo leído'),
                ),
              IconButton(
                tooltip: 'Cerrar',
                onPressed: onClose,
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: state.isLoading && state.items.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : state.items.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.notifications_none_rounded,
                              size: 38,
                              color: muted,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'No tienes notificaciones todavía.',
                              style: TextStyle(color: muted),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: () =>
                          ref.read(notificationsProvider.notifier).refresh(),
                      child: ListView.separated(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        itemCount: state.items.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (ctx, index) {
                          final NotificationItem item = state.items[index];
                          return ListTile(
                            tileColor: item.isRead
                                ? null
                                : accent.withAlpha(14),
                            leading: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: AppTheme.subtleSurface(context),
                                borderRadius: BorderRadius.circular(9),
                                border: Border.all(
                                  color: item.isRead
                                      ? AppTheme.borderColor(context)
                                      : accent.withAlpha(90),
                                ),
                              ),
                              child: Icon(
                                item.isRead
                                    ? Icons.notifications_none_rounded
                                    : Icons.notifications_active_outlined,
                                size: 17,
                                color: item.isRead ? muted : accent,
                              ),
                            ),
                            title: Text(
                              item.title,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: item.isRead
                                    ? FontWeight.w500
                                    : FontWeight.w600,
                              ),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const SizedBox(height: 2),
                                Text(
                                  item.body,
                                  style: const TextStyle(fontSize: 13),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  formatRelativeTimeEs(item.createdAt),
                                  style: TextStyle(fontSize: 11.5, color: muted),
                                ),
                              ],
                            ),
                            onTap: () {
                              if (!item.isRead) {
                                ref
                                    .read(notificationsProvider.notifier)
                                    .markRead(item.id);
                              }
                              if (item.operationId != null) {
                                onOpenOperation(item.operationId!);
                              }
                            },
                          );
                        },
                      ),
                    ),
        ),
      ],
    );
  }
}
