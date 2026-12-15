import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/api_client.dart';
import '../../core/theme.dart';
import '../../models/account_models.dart';
import '../../models/contact_models.dart';
import '../dashboard/balances_provider.dart';
import '../ledger/operation_actions.dart';
import '../ledger/operation_widgets.dart';
import 'contact_avatar.dart';
import 'contacts_provider.dart';

/// Agenda de Emisores frecuentes y sus Destinatarios en Cuba.
class ContactsScreen extends ConsumerStatefulWidget {
  const ContactsScreen({super.key});

  @override
  ConsumerState<ContactsScreen> createState() => _ContactsScreenState();
}

class _ContactsScreenState extends ConsumerState<ContactsScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    ref.invalidate(clientsProvider);
    ref.invalidate(clientAvatarProvider);
    ref.invalidate(recipientAvatarProvider);
    await ref.read(clientsProvider.future);
  }

  List<ClientModel> _filterClients(List<ClientModel> clients) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return clients;
    return clients.where((c) {
      if (c.name.toLowerCase().contains(q)) return true;
      if ((c.phone ?? '').toLowerCase().contains(q)) return true;
      if ((c.notes ?? '').toLowerCase().contains(q)) return true;
      for (final r in c.recipients) {
        if (r.name.toLowerCase().contains(q)) return true;
        if ((r.phone ?? '').toLowerCase().contains(q)) return true;
        if ((r.idCard ?? '').toLowerCase().contains(q)) return true;
        if ((r.municipality ?? '').toLowerCase().contains(q)) return true;
        if ((r.address ?? '').toLowerCase().contains(q)) return true;
        if ((r.notes ?? '').toLowerCase().contains(q)) return true;
      }
      return false;
    }).toList();
  }

  Future<void> _openClientDialog({ClientModel? existing}) async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _ClientFormDialog(
        dio: ref.read(dioProvider),
        existing: existing,
      ),
    );
    if (saved == true && mounted) {
      ref.invalidate(clientsProvider);
      showAppSnackBar(
        context,
        existing == null
            ? 'Emisor agregado a la agenda.'
            : 'Emisor actualizado.',
      );
    }
  }

  Future<void> _confirmDeleteClient(ClientModel client) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar emisor'),
        content: Text(
          '¿Seguro que deseas eliminar a "${client.name}" y sus ${client.recipients.length} destinatarios guardados?',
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
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    try {
      await ContactsApi.deleteClient(ref.read(dioProvider), client.id);
      if (mounted) {
        ref.invalidate(clientsProvider);
        ref.invalidate(clientAvatarProvider(client.id));
        showAppSnackBar(context, 'Emisor eliminado de la agenda.');
      }
    } on DioException catch (e) {
      if (mounted) {
        showAppSnackBar(context, ApiException.fromDio(e).message, isError: true);
      }
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          'No se pudo eliminar el emisor.',
          isError: true,
        );
      }
    }
  }

  Future<void> _openRecipientDialog({
    required ClientModel client,
    RecipientModel? existing,
  }) async {
    final zones = ref.read(deliveryZonesProvider).valueOrNull ?? const [];
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _RecipientFormDialog(
        dio: ref.read(dioProvider),
        client: client,
        zones: zones,
        existing: existing,
      ),
    );
    if (saved == true && mounted) {
      ref.invalidate(clientsProvider);
      showAppSnackBar(
        context,
        existing == null
            ? 'Destinatario guardado en ${client.name}.'
            : 'Destinatario actualizado.',
      );
    }
  }

  Future<void> _confirmDeleteRecipient(
    ClientModel client,
    RecipientModel recipient,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar destinatario'),
        content: Text(
          '¿Seguro que deseas eliminar a "${recipient.name}" de ${client.name}?',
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
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    try {
      await ContactsApi.deleteRecipient(
        ref.read(dioProvider),
        clientId: client.id,
        recipientId: recipient.id,
      );
      if (mounted) {
        ref.invalidate(clientsProvider);
        ref.invalidate(recipientAvatarProvider(recipient.id));
        showAppSnackBar(context, 'Destinatario eliminado.');
      }
    } on DioException catch (e) {
      if (mounted) {
        showAppSnackBar(context, ApiException.fromDio(e).message, isError: true);
      }
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          'No se pudo eliminar el destinatario.',
          isError: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final clientsAsync = ref.watch(clientsProvider);
    final isCompact = MediaQuery.sizeOf(context).width < 600;

    return Column(
      children: [
        _buildTopBar(context, isCompact: isCompact),
        Expanded(
          child: clientsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (err, _) => ErrorStateBox(
              message: err is ApiException
                  ? err.message
                  : 'No se pudo cargar la agenda de emisores.',
              onRetry: () => ref.invalidate(clientsProvider),
            ),
            data: (clients) {
              final filtered = _filterClients(clients);
              if (clients.isEmpty) {
                return RefreshIndicator(
                  onRefresh: _refresh,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      const SizedBox(height: 60),
                      EmptyStateBox(
                        icon: Icons.contacts_outlined,
                        title: 'Agenda vacía',
                        subtitle:
                            'Guarda tus emisores frecuentes y sus destinatarios en Cuba para llenar remesas en segundos.',
                      ),
                      const SizedBox(height: 8),
                      Center(
                        child: FilledButton.icon(
                          onPressed: () => _openClientDialog(),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Nuevo emisor'),
                        ),
                      ),
                    ],
                  ),
                );
              }

              if (filtered.isEmpty) {
                return RefreshIndicator(
                  onRefresh: _refresh,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: const [
                      SizedBox(height: 60),
                      EmptyStateBox(
                        icon: Icons.search_off_rounded,
                        title: 'Sin coincidencias',
                        subtitle:
                            'No se encontraron emisores ni destinatarios con ese criterio.',
                      ),
                    ],
                  ),
                );
              }

              return RefreshIndicator(
                onRefresh: _refresh,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1040),
                    child: ListView.separated(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (ctx, index) {
                        final client = filtered[index];
                        return _ClientCard(
                          key: ValueKey(client.id),
                          client: client,
                          autoExpand: _query.trim().isNotEmpty,
                          onEditClient: () =>
                              _openClientDialog(existing: client),
                          onDeleteClient: () => _confirmDeleteClient(client),
                          onAddRecipient: () =>
                              _openRecipientDialog(client: client),
                          onEditRecipient: (r) => _openRecipientDialog(
                            client: client,
                            existing: r,
                          ),
                          onDeleteRecipient: (r) =>
                              _confirmDeleteRecipient(client, r),
                        );
                      },
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildTopBar(BuildContext context, {required bool isCompact}) {
    final searchField = TextField(
      controller: _searchCtrl,
      onChanged: (val) => setState(() => _query = val),
      decoration: InputDecoration(
        hintText: isCompact
            ? 'Buscar emisor, destinatario o CI...'
            : 'Buscar emisor, teléfono, destinatario o CI...',
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
        isDense: true,
        suffixIcon: _query.isNotEmpty
            ? IconButton(
                tooltip: 'Limpiar búsqueda',
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () {
                  _searchCtrl.clear();
                  setState(() => _query = '');
                },
              )
            : null,
      ),
    );

    final newClientBtn = FilledButton.icon(
      onPressed: () => _openClientDialog(),
      style: isCompact
          ? FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            )
          : null,
      icon: const Icon(Icons.add_rounded, size: 18),
      label: Text(isCompact ? 'Emisor' : 'Nuevo emisor'),
    );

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
              Expanded(child: searchField),
              SizedBox(width: isCompact ? 8 : 12),
              newClientBtn,
            ],
          ),
        ),
      ),
    );
  }
}

class _ClientCard extends StatefulWidget {
  const _ClientCard({
    super.key,
    required this.client,
    this.autoExpand = false,
    required this.onEditClient,
    required this.onDeleteClient,
    required this.onAddRecipient,
    required this.onEditRecipient,
    required this.onDeleteRecipient,
  });

  final ClientModel client;
  final bool autoExpand;
  final VoidCallback onEditClient;
  final VoidCallback onDeleteClient;
  final VoidCallback onAddRecipient;
  final ValueChanged<RecipientModel> onEditRecipient;
  final ValueChanged<RecipientModel> onDeleteRecipient;

  @override
  State<_ClientCard> createState() => _ClientCardState();
}

class _ClientCardState extends State<_ClientCard> {
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    _expanded = widget.autoExpand;
  }

  @override
  void didUpdateWidget(covariant _ClientCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.autoExpand != widget.autoExpand) {
      _expanded = widget.autoExpand;
    }
  }

  @override
  Widget build(BuildContext context) {
    final client = widget.client;
    final muted = AppTheme.mutedText(context);
    final accent = AppTheme.accentColor(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Material(
      color: isDark ? AppColors.darkSurface : AppColors.lightSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: AppTheme.borderColor(context), width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ContactAvatar(
                    id: client.id,
                    hasAvatar: client.hasAvatar,
                    size: 42,
                    borderRadius: 11,
                    iconSize: 20,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              client.name,
                              style: const TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.2,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.subtleSurface(context),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: AppTheme.borderColor(context),
                                ),
                              ),
                              child: Text(
                                '${client.recipients.length} ${client.recipients.length == 1 ? 'destinatario' : 'destinatarios'}',
                                style: tabularStyle(
                                  TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                    color: muted,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (client.phone != null) ...[
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Icon(
                                Icons.phone_outlined,
                                size: 13.5,
                                color: muted,
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  client.phone!,
                                  style: tabularStyle(
                                    TextStyle(fontSize: 13, color: muted),
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (client.notes != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            client.notes!,
                            style: TextStyle(fontSize: 12.5, color: muted),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 20,
                        color: muted,
                      ),
                      _ContactActionsMenu(
                        tooltip: 'Opciones del emisor',
                        onEdit: widget.onEditClient,
                        onDelete: widget.onDeleteClient,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _expanded
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Divider(height: 1),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Text(
                              'Destinatarios',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: muted,
                              ),
                            ),
                            const Spacer(),
                            TextButton.icon(
                              onPressed: widget.onAddRecipient,
                              icon: Icon(
                                Icons.add_rounded,
                                size: 17,
                                color: accent,
                              ),
                              label: Text(
                                'Agregar destinatario',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: accent,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        if (client.recipients.isEmpty)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.subtleSurface(context),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: AppTheme.borderColor(context),
                              ),
                            ),
                            child: Text(
                              'Sin destinatarios registrados todavía.',
                              style: TextStyle(fontSize: 12.5, color: muted),
                            ),
                          )
                        else
                          Column(
                            children: [
                              for (var i = 0;
                                  i < client.recipients.length;
                                  i++) ...[
                                if (i > 0) const SizedBox(height: 8),
                                _RecipientTile(
                                  recipient: client.recipients[i],
                                  onEdit: () => widget
                                      .onEditRecipient(client.recipients[i]),
                                  onDelete: () => widget
                                      .onDeleteRecipient(client.recipients[i]),
                                ),
                              ],
                            ],
                          ),
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

class _RecipientTile extends StatelessWidget {
  const _RecipientTile({
    required this.recipient,
    required this.onEdit,
    required this.onDelete,
  });

  final RecipientModel recipient;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    final accent = AppTheme.accentColor(context);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: AppTheme.subtleSurface(context),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.borderColor(context)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ContactAvatar(
            id: recipient.id,
            hasAvatar: recipient.hasAvatar,
            isRecipient: true,
            size: 36,
            borderRadius: 10,
            iconSize: 18,
            backgroundColor: Theme.of(context).colorScheme.surface,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      recipient.name,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (recipient.municipality != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withAlpha(24),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: accent.withAlpha(80)),
                        ),
                        child: Text(
                          recipient.municipality!,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: accent,
                          ),
                        ),
                      ),
                  ],
                ),
                if (recipient.phone != null || recipient.idCard != null) ...[
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      if (recipient.phone != null)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.phone_outlined, size: 13, color: muted),
                            const SizedBox(width: 4),
                            Text(
                              recipient.phone!,
                              style: tabularStyle(
                                TextStyle(fontSize: 12, color: muted),
                              ),
                            ),
                          ],
                        ),
                      if (recipient.idCard != null)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.badge_outlined, size: 13, color: muted),
                            const SizedBox(width: 4),
                            Text(
                              'CI: ${recipient.idCard!}',
                              style: tabularStyle(
                                TextStyle(fontSize: 12, color: muted),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ],
                if (recipient.address != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    recipient.address!,
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ],
                if (recipient.notes != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    'Nota: ${recipient.notes!}',
                    style: TextStyle(
                      fontSize: 12,
                      color: muted,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
              ],
            ),
          ),
          _ContactActionsMenu(
            tooltip: 'Opciones del destinatario',
            onEdit: onEdit,
            onDelete: onDelete,
          ),
        ],
      ),
    );
  }
}

class _ContactActionsMenu extends StatelessWidget {
  const _ContactActionsMenu({
    required this.tooltip,
    required this.onEdit,
    required this.onDelete,
  });

  final String tooltip;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.mutedText(context);
    return PopupMenuButton<String>(
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      icon: Icon(Icons.more_vert_rounded, size: 20, color: muted),
      onSelected: (value) {
        if (value == 'edit') {
          onEdit();
        } else if (value == 'delete') {
          onDelete();
        }
      },
      itemBuilder: (ctx) => const [
        PopupMenuItem<String>(
          value: 'edit',
          child: Row(
            children: [
              Icon(Icons.edit_outlined, size: 18),
              SizedBox(width: 10),
              Text('Editar'),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'delete',
          child: Row(
            children: [
              Icon(
                Icons.delete_outline_rounded,
                size: 18,
                color: AppColors.danger,
              ),
              SizedBox(width: 10),
              Text(
                'Eliminar',
                style: TextStyle(color: AppColors.danger),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ProfilePhotoSelector extends ConsumerWidget {
  const _ProfilePhotoSelector({
    required this.entityId,
    required this.hasExistingAvatar,
    required this.isRecipient,
    required this.pickedPhoto,
    required this.removeExisting,
    required this.enabled,
    required this.picking,
    required this.onPick,
    required this.onRemove,
  });

  final String? entityId;
  final bool hasExistingAvatar;
  final bool isRecipient;
  final PickedAttachmentData? pickedPhoto;
  final bool removeExisting;
  final bool enabled;
  final bool picking;
  final ValueChanged<ImageSource> onPick;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accent = AppTheme.accentColor(context);
    final muted = AppTheme.mutedText(context);
    final showExisting =
        entityId != null && hasExistingAvatar && !removeExisting;
    final hasVisiblePhoto = pickedPhoto != null || showExisting;

    Widget avatarContent() {
      if (pickedPhoto != null) {
        return Image.memory(
          pickedPhoto!.bytes,
          width: 64,
          height: 64,
          fit: BoxFit.cover,
          gaplessPlayback: true,
        );
      }
      if (showExisting) {
        final avatarAsync = ref.watch(
          isRecipient
              ? recipientAvatarProvider(entityId!)
              : clientAvatarProvider(entityId!),
        );
        return avatarAsync.when(
          loading: () => const Center(
            child: SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
          error: (_, __) => Center(
            child: Icon(
              Icons.person_outline_rounded,
              size: 30,
              color: accent,
            ),
          ),
          data: (bytes) {
            if (bytes == null || bytes.isEmpty) {
              return Center(
                child: Icon(
                  Icons.person_outline_rounded,
                  size: 30,
                  color: accent,
                ),
              );
            }
            return Image.memory(
              bytes,
              width: 64,
              height: 64,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            );
          },
        );
      }
      return Center(
        child: Icon(
          Icons.person_outline_rounded,
          size: 30,
          color: accent,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Foto de perfil (opcional)',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: muted,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: AppTheme.subtleSurface(context),
                borderRadius: BorderRadius.circular(32),
                border: Border.all(color: AppTheme.borderColor(context)),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(31),
                child: avatarContent(),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: enabled && !picking
                        ? () => onPick(ImageSource.camera)
                        : null,
                    icon: const Icon(Icons.photo_camera_outlined, size: 16),
                    label: const Text('Cámara'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: enabled && !picking
                        ? () => onPick(ImageSource.gallery)
                        : null,
                    icon: const Icon(Icons.photo_library_outlined, size: 16),
                    label: const Text('Galería'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                    ),
                  ),
                  if (hasVisiblePhoto)
                    TextButton.icon(
                      onPressed: enabled && !picking ? onRemove : null,
                      icon: const Icon(
                        Icons.delete_outline_rounded,
                        size: 16,
                        color: AppColors.danger,
                      ),
                      label: const Text(
                        'Quitar',
                        style: TextStyle(color: AppColors.danger),
                      ),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ClientFormDialog extends ConsumerStatefulWidget {
  const _ClientFormDialog({
    required this.dio,
    this.existing,
  });

  final Dio dio;
  final ClientModel? existing;

  @override
  ConsumerState<_ClientFormDialog> createState() => _ClientFormDialogState();
}

class _ClientFormDialogState extends ConsumerState<_ClientFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _notesCtrl;
  ClientModel? _persistedClient;
  PickedAttachmentData? _pickedPhoto;
  bool _removeExistingPhoto = false;
  bool _pickingPhoto = false;
  bool _saving = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _persistedClient = widget.existing;
    _nameCtrl = TextEditingController(text: widget.existing?.name ?? '');
    _phoneCtrl = TextEditingController(text: widget.existing?.phone ?? '');
    _notesCtrl = TextEditingController(text: widget.existing?.notes ?? '');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto(ImageSource source) async {
    setState(() {
      _pickingPhoto = true;
      _errorText = null;
    });
    try {
      final picked = await pickAndPreparePhoto(source: source);
      if (!mounted) return;
      if (picked != null) {
        setState(() {
          _pickedPhoto = picked;
          _removeExistingPhoto = false;
        });
      }
    } on AttachmentPickException catch (e) {
      if (mounted) {
        setState(() => _errorText = e.message);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _errorText = 'No se pudo cargar la imagen seleccionada.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _pickingPhoto = false);
      }
    }
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _errorText = null;
    });

    final hadSavedBefore = _persistedClient != null;
    try {
      final ClientModel saved;
      if (_persistedClient == null) {
        saved = await ContactsApi.createClient(
          widget.dio,
          name: _nameCtrl.text,
          phone: _phoneCtrl.text,
          notes: _notesCtrl.text,
        );
        _persistedClient = saved;
      } else {
        saved = await ContactsApi.updateClient(
          widget.dio,
          _persistedClient!.id,
          name: _nameCtrl.text,
          phone: _phoneCtrl.text,
          notes: _notesCtrl.text,
        );
        _persistedClient = saved;
      }

      if (_pickedPhoto != null) {
        await ContactsApi.uploadClientAvatar(
          widget.dio,
          saved.id,
          _pickedPhoto!.bytes,
          _pickedPhoto!.filename,
          mimeType: _pickedPhoto!.mimeType,
        );
        ref.invalidate(clientAvatarProvider(saved.id));
      } else if (_removeExistingPhoto &&
          (widget.existing?.hasAvatar ?? false)) {
        await ContactsApi.deleteClientAvatar(widget.dio, saved.id);
        ref.invalidate(clientAvatarProvider(saved.id));
      }

      if (mounted) Navigator.of(context).pop(true);
    } on DioException catch (e) {
      if (!hadSavedBefore && _persistedClient != null) {
        ref.invalidate(clientsProvider);
      }
      if (mounted) {
        setState(() {
          _saving = false;
          _errorText = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (!hadSavedBefore && _persistedClient != null) {
        ref.invalidate(clientsProvider);
      }
      if (mounted) {
        setState(() {
          _saving = false;
          _errorText = 'No se pudo guardar el emisor.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.existing != null;
    return AlertDialog(
      title: Text(isEdit ? 'Editar emisor' : 'Nuevo emisor'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _ProfilePhotoSelector(
                  entityId: _persistedClient?.id,
                  hasExistingAvatar: widget.existing?.hasAvatar ?? false,
                  isRecipient: false,
                  pickedPhoto: _pickedPhoto,
                  removeExisting: _removeExistingPhoto,
                  enabled: !_saving,
                  picking: _pickingPhoto,
                  onPick: _pickPhoto,
                  onRemove: () => setState(() {
                    _pickedPhoto = null;
                    if (widget.existing?.hasAvatar ?? false) {
                      _removeExistingPhoto = true;
                    }
                  }),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _nameCtrl,
                  enabled: !_saving,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Nombre del emisor *',
                    hintText: 'Ej. Carlos Rodríguez',
                    prefixIcon: Icon(Icons.person_outline_rounded),
                  ),
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) {
                      return 'El nombre del emisor es obligatorio.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _phoneCtrl,
                  enabled: !_saving,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Celular (opcional)',
                    hintText: 'Ej. +1 305 555 0199',
                    prefixIcon: Icon(Icons.phone_outlined),
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _notesCtrl,
                  enabled: !_saving,
                  maxLines: 2,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Notas (opcional)',
                    hintText: 'Ej. Paga por Zelle o efectivo USD',
                    prefixIcon: Icon(Icons.notes_rounded),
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
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: Text(_saving ? 'Guardando...' : 'Guardar'),
        ),
      ],
    );
  }
}

class _RecipientFormDialog extends ConsumerStatefulWidget {
  const _RecipientFormDialog({
    required this.dio,
    required this.client,
    required this.zones,
    this.existing,
  });

  final Dio dio;
  final ClientModel client;
  final List<DeliveryZone> zones;
  final RecipientModel? existing;

  @override
  ConsumerState<_RecipientFormDialog> createState() =>
      _RecipientFormDialogState();
}

class _RecipientFormDialogState extends ConsumerState<_RecipientFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _idCardCtrl;
  late final TextEditingController _addressCtrl;
  late final TextEditingController _notesCtrl;
  String? _municipality;
  RecipientModel? _persistedRecipient;
  PickedAttachmentData? _pickedPhoto;
  bool _removeExistingPhoto = false;
  bool _pickingPhoto = false;
  bool _saving = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _persistedRecipient = widget.existing;
    _nameCtrl = TextEditingController(text: widget.existing?.name ?? '');
    _phoneCtrl = TextEditingController(text: widget.existing?.phone ?? '');
    _idCardCtrl = TextEditingController(text: widget.existing?.idCard ?? '');
    _addressCtrl = TextEditingController(text: widget.existing?.address ?? '');
    _notesCtrl = TextEditingController(text: widget.existing?.notes ?? '');
    _municipality = widget.existing?.municipality;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _idCardCtrl.dispose();
    _addressCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto(ImageSource source) async {
    setState(() {
      _pickingPhoto = true;
      _errorText = null;
    });
    try {
      final picked = await pickAndPreparePhoto(source: source);
      if (!mounted) return;
      if (picked != null) {
        setState(() {
          _pickedPhoto = picked;
          _removeExistingPhoto = false;
        });
      }
    } on AttachmentPickException catch (e) {
      if (mounted) {
        setState(() => _errorText = e.message);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _errorText = 'No se pudo cargar la imagen seleccionada.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _pickingPhoto = false);
      }
    }
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _errorText = null;
    });

    final hadSavedBefore = _persistedRecipient != null;
    try {
      final RecipientModel saved;
      if (_persistedRecipient == null) {
        saved = await ContactsApi.createRecipient(
          widget.dio,
          widget.client.id,
          name: _nameCtrl.text,
          phone: _phoneCtrl.text,
          idCard: _idCardCtrl.text,
          municipality: _municipality,
          address: _addressCtrl.text,
          notes: _notesCtrl.text,
        );
        _persistedRecipient = saved;
      } else {
        saved = await ContactsApi.updateRecipient(
          widget.dio,
          clientId: widget.client.id,
          recipientId: _persistedRecipient!.id,
          name: _nameCtrl.text,
          phone: _phoneCtrl.text,
          idCard: _idCardCtrl.text,
          municipality: _municipality,
          address: _addressCtrl.text,
          notes: _notesCtrl.text,
        );
        _persistedRecipient = saved;
      }

      if (_pickedPhoto != null) {
        await ContactsApi.uploadRecipientAvatar(
          widget.dio,
          saved.id,
          _pickedPhoto!.bytes,
          _pickedPhoto!.filename,
          mimeType: _pickedPhoto!.mimeType,
        );
        ref.invalidate(recipientAvatarProvider(saved.id));
      } else if (_removeExistingPhoto &&
          (widget.existing?.hasAvatar ?? false)) {
        await ContactsApi.deleteRecipientAvatar(widget.dio, saved.id);
        ref.invalidate(recipientAvatarProvider(saved.id));
      }

      if (mounted) Navigator.of(context).pop(true);
    } on DioException catch (e) {
      if (!hadSavedBefore && _persistedRecipient != null) {
        ref.invalidate(clientsProvider);
      }
      if (mounted) {
        setState(() {
          _saving = false;
          _errorText = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (!hadSavedBefore && _persistedRecipient != null) {
        ref.invalidate(clientsProvider);
      }
      if (mounted) {
        setState(() {
          _saving = false;
          _errorText = 'No se pudo guardar el destinatario.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.existing != null;
    final zoneNames = widget.zones.map((z) => z.municipality).toList();
    if (_municipality != null &&
        _municipality!.isNotEmpty &&
        !zoneNames.contains(_municipality)) {
      zoneNames.add(_municipality!);
    }

    return AlertDialog(
      title: Text(
        isEdit
            ? 'Editar destinatario'
            : 'Nuevo destinatario · ${widget.client.name}',
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _ProfilePhotoSelector(
                  entityId: _persistedRecipient?.id,
                  hasExistingAvatar: widget.existing?.hasAvatar ?? false,
                  isRecipient: true,
                  pickedPhoto: _pickedPhoto,
                  removeExisting: _removeExistingPhoto,
                  enabled: !_saving,
                  picking: _pickingPhoto,
                  onPick: _pickPhoto,
                  onRemove: () => setState(() {
                    _pickedPhoto = null;
                    if (widget.existing?.hasAvatar ?? false) {
                      _removeExistingPhoto = true;
                    }
                  }),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _nameCtrl,
                  enabled: !_saving,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Nombre completo *',
                    hintText: 'Ej. María Pérez González',
                    prefixIcon: Icon(Icons.person_pin_circle_outlined),
                  ),
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) {
                      return 'El nombre completo es obligatorio.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _phoneCtrl,
                  enabled: !_saving,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Número de teléfono',
                    hintText: 'Ej. +53 5 123 4567',
                    prefixIcon: Icon(Icons.phone_outlined),
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _idCardCtrl,
                  enabled: !_saving,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Carnet de identidad',
                    hintText: 'Ej. 85010112345',
                    prefixIcon: Icon(Icons.badge_outlined),
                  ),
                ),
                const SizedBox(height: 12),
                if (zoneNames.isNotEmpty)
                  DropdownButtonFormField<String?>(
                    initialValue: _municipality,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Municipio',
                      prefixIcon: Icon(Icons.location_city_outlined),
                    ),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Sin especificar'),
                      ),
                      ...zoneNames.map(
                        (m) => DropdownMenuItem<String?>(
                          value: m,
                          child: Text(m),
                        ),
                      ),
                    ],
                    onChanged: _saving
                        ? null
                        : (v) => setState(() => _municipality = v),
                  )
                else
                  TextFormField(
                    initialValue: _municipality ?? '',
                    enabled: !_saving,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      labelText: 'Municipio',
                      prefixIcon: Icon(Icons.location_city_outlined),
                    ),
                    onChanged: (v) => _municipality = v.trim(),
                  ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _addressCtrl,
                  enabled: !_saving,
                  maxLines: 2,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Dirección',
                    hintText: 'Ej. Calle 23 #456 e/ J y K, Vedado',
                    prefixIcon: Icon(Icons.home_outlined),
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _notesCtrl,
                  enabled: !_saving,
                  maxLines: 2,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Comentario editable',
                    hintText: 'Ej. Tocar timbre de arriba o llamar antes',
                    prefixIcon: Icon(Icons.comment_outlined),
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
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: Text(_saving ? 'Guardando...' : 'Guardar'),
        ),
      ],
    );
  }
}
