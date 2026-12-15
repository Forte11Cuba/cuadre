import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/api_client.dart';
import '../../core/formatters.dart';
import '../../core/labels_es.dart';
import '../../core/notifications_provider.dart';
import '../../core/theme.dart';
import '../../core/whatsapp_logo.dart';
import '../../models/account_models.dart';
import '../../models/contact_models.dart';
import '../auth/auth_provider.dart';
import '../contacts/contact_avatar.dart';
import '../contacts/contacts_provider.dart';
import '../dashboard/balances_provider.dart';

const List<String> _allAccountCodes = [
  'usd_cash',
  'usd_clasica',
  'cup_cash',
  'cup_card',
];

const List<String> _cashAccountCodes = ['usd_cash', 'cup_cash'];

/// Abre el formulario guiado de creación de operación de forma responsive:
/// hoja modal inferior en móvil y diálogo centrado en pantallas anchas.
///
/// Devuelve `true` si la operación se registró correctamente.
Future<bool?> showCreateOperationSheet(
  BuildContext context,
  WidgetRef ref, {
  String? initialOpType,
}) {
  final width = MediaQuery.sizeOf(context).width;
  if (width >= 720) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640, maxHeight: 820),
          child: OperationFormDialog(
            initialOpType: initialOpType,
            isDialog: true,
          ),
        ),
      ),
    );
  }

  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => FractionallySizedBox(
      heightFactor: 0.94,
      child: OperationFormDialog(
        initialOpType: initialOpType,
        isDialog: false,
      ),
    ),
  );
}

/// Formulario guiado 100% en español para registrar operaciones contables y ajustes.
class OperationFormDialog extends ConsumerStatefulWidget {
  const OperationFormDialog({
    super.key,
    this.initialOpType,
    this.isDialog = false,
  });

  final String? initialOpType;
  final bool isDialog;

  @override
  ConsumerState<OperationFormDialog> createState() =>
      _OperationFormDialogState();
}

class _OperationFormDialogState extends ConsumerState<OperationFormDialog> {
  final _formKey = GlobalKey<FormState>();
  final _scrollController = ScrollController();
  final String _idempotencyKey = const Uuid().v4();

  late String _opType;
  late int _currentStep; // 1: Tipo, 2: Datos, 3: Opciones y Confirmación
  bool _hasSelectedType = false;
  bool _isSubmitting = false;
  String? _submitError;

  // Campos comunes
  String _accountCode = 'usd_cash';
  String _status = 'completed';
  final _amountCtrl = TextEditingController();
  final _commentCtrl = TextEditingController();

  // Remesa
  bool _secondPayoutEnabled = false;
  bool _secondPayoutEditing = false;
  String? _secondPayoutError;
  String? _prevSecondAccountCode;
  String? _prevSecondAmountText;
  String _secondAccountCode = 'cup_cash';
  final _secondAmountCtrl = TextEditingController();
  ClientModel? _selectedClient;
  String? _selectedRecipientId;
  bool _saveToAgenda = false;
  final _clientNameCtrl = TextEditingController();
  final _clientPhoneCtrl = TextEditingController();
  final _recipientCtrl = TextEditingController();
  final _recipientPhoneCtrl = TextEditingController();
  final _deliveryAddressCtrl = TextEditingController();
  final _deliveryNotesCtrl = TextEditingController();
  DeliveryZone? _selectedZone;
  bool _deliveryFeeEnabled = true;
  String _deliveryFeeAccountCode = 'usd_cash';
  final _deliveryFeeAmountCtrl = TextEditingController();

  // Renta semanal MN
  bool _partnerCommissionEnabled = true;
  String _partnerCommissionAccountCode = 'cup_cash';
  final _commissionPctCtrl = TextEditingController(text: '20');
  final _commissionAmountCtrl = TextEditingController();
  bool _commissionManualOverride = false;

  // Alquiler extranjeros + Depósito
  bool _securityDepositEnabled = false;
  String _securityDepositAccountCode = 'usd_cash';
  final _securityDepositAmountCtrl = TextEditingController();

  // Cambio entre cajas (swap)
  String _fromAccountCode = 'usd_cash';
  String _toAccountCode = 'cup_cash';
  final _fromAmountCtrl = TextEditingController();
  final _toAmountCtrl = TextEditingController();

  // Genéricas / Ajuste
  String _businessUnit = 'general';
  final _labelCtrl = TextEditingController();
  bool _adjustmentIsPositive = false;
  final _adjustmentReasonCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    final initial = widget.initialOpType;
    if (initial == null || initial.trim().isEmpty) {
      _opType = 'moto_rental_mn';
      _currentStep = 1;
      _hasSelectedType = false;
    } else {
      _opType = initial;
      _currentStep = 2;
      _hasSelectedType = true;
    }
    _applyDefaultsForOpType(_opType, resetInputs: false);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _amountCtrl.dispose();
    _secondAmountCtrl.dispose();
    _commentCtrl.dispose();
    _clientNameCtrl.dispose();
    _clientPhoneCtrl.dispose();
    _recipientCtrl.dispose();
    _recipientPhoneCtrl.dispose();
    _deliveryAddressCtrl.dispose();
    _deliveryNotesCtrl.dispose();
    _deliveryFeeAmountCtrl.dispose();
    _commissionPctCtrl.dispose();
    _commissionAmountCtrl.dispose();
    _securityDepositAmountCtrl.dispose();
    _fromAmountCtrl.dispose();
    _toAmountCtrl.dispose();
    _labelCtrl.dispose();
    _adjustmentReasonCtrl.dispose();
    super.dispose();
  }

  void _resetTransientInputs() {
    _amountCtrl.clear();
    _secondPayoutEnabled = false;
    _secondPayoutEditing = false;
    _secondPayoutError = null;
    _prevSecondAccountCode = null;
    _prevSecondAmountText = null;
    _secondAccountCode = 'cup_cash';
    _secondAmountCtrl.clear();
    _commentCtrl.clear();
    _selectedClient = null;
    _selectedRecipientId = null;
    _saveToAgenda = false;
    _clientNameCtrl.clear();
    _clientPhoneCtrl.clear();
    _recipientCtrl.clear();
    _recipientPhoneCtrl.clear();
    _deliveryAddressCtrl.clear();
    _deliveryNotesCtrl.clear();
    _selectedZone = null;
    _deliveryFeeAmountCtrl.clear();
    _commissionPctCtrl.text = '20';
    _commissionAmountCtrl.clear();
    _commissionManualOverride = false;
    _securityDepositEnabled = false;
    _securityDepositAmountCtrl.clear();
    _fromAmountCtrl.clear();
    _toAmountCtrl.clear();
    _labelCtrl.clear();
    _adjustmentIsPositive = false;
    _adjustmentReasonCtrl.clear();
  }

  void _applyDefaultsForOpType(String opType, {bool resetInputs = true}) {
    _submitError = null;
    if (resetInputs) {
      _resetTransientInputs();
    }
    switch (opType) {
      case 'remittance':
        _accountCode = 'usd_cash';
        _secondPayoutEnabled = false;
        _secondPayoutEditing = false;
        _secondPayoutError = null;
        _secondAccountCode = 'cup_cash';
        _status = 'pending';
        _deliveryFeeEnabled = true;
        _deliveryFeeAccountCode = 'usd_cash';
        break;
      case 'funding':
        _accountCode = 'usd_clasica';
        _status = 'pending';
        break;
      case 'moto_rental_mn':
        _accountCode = 'cup_cash';
        _status = 'completed';
        _partnerCommissionEnabled = true;
        _partnerCommissionAccountCode = 'cup_cash';
        if (resetInputs) {
          _commissionPctCtrl.text = '20';
          _commissionManualOverride = false;
          _recalculateCommission();
        }
        break;
      case 'moto_rental_foreign':
        _accountCode = 'usd_cash';
        _status = 'held';
        _securityDepositAccountCode = 'usd_cash';
        break;
      case 'swap':
        _fromAccountCode = 'usd_cash';
        _toAccountCode = 'cup_cash';
        _status = 'completed';
        break;
      case 'maintenance':
        _accountCode = 'cup_cash';
        _status = 'completed';
        break;
      case 'investment':
      case 'moto_purchase':
      case 'moto_sale':
        _accountCode = 'usd_cash';
        _status = 'completed';
        break;
      case 'generic_income':
      case 'generic_expense':
        _accountCode = 'usd_cash';
        _status = 'completed';
        _businessUnit = 'general';
        break;
      case 'adjustment':
        _accountCode = 'usd_cash';
        _businessUnit = 'general';
        _status = 'completed';
        break;
    }
  }

  static const Set<String> _simpleTwoStepOpTypes = {
    'funding',
    'maintenance',
    'investment',
    'moto_purchase',
    'moto_sale',
    'generic_income',
    'generic_expense',
  };

  bool get _isRemittanceFlow => _opType == 'remittance' && _hasSelectedType;

  bool get _isSimpleTwoStepFlow =>
      _hasSelectedType && _simpleTwoStepOpTypes.contains(_opType);

  int get _totalSteps {
    if (_isRemittanceFlow) return 5;
    if (_isSimpleTwoStepFlow) return 2;
    return 3;
  }

  void _scrollToTop() {
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  void _goToStep(int step) {
    FocusScope.of(context).unfocus();
    setState(() {
      _submitError = null;
      _currentStep = step;
    });
    _scrollToTop();
  }

  void _selectOpTypeAndAdvance(String selected) {
    FocusScope.of(context).unfocus();
    setState(() {
      if (!_hasSelectedType || selected != _opType) {
        _opType = selected;
        _hasSelectedType = true;
        _applyDefaultsForOpType(selected, resetInputs: true);
      } else {
        _submitError = null;
      }
      _currentStep = 2;
    });
    _scrollToTop();
  }

  void _handleNextStep() {
    FocusScope.of(context).unfocus();
    setState(() => _submitError = null);

    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }

    if (_opType == 'swap' && _fromAccountCode == _toAccountCode) {
      setState(() {
        _submitError =
            'La caja de origen y la caja de destino deben ser distintas.';
      });
      return;
    }

    if (_isRemittanceFlow && _currentStep == 2 && _secondPayoutEditing) {
      setState(() {
        _submitError =
            'Pulsa "Aceptar" para confirmar el segundo pago o "Cancelar" para continuar sin él.';
      });
      return;
    }

    if (_isRemittanceFlow &&
        _currentStep == 2 &&
        _secondPayoutEnabled &&
        _secondAccountCode == _accountCode) {
      setState(() {
        _submitError =
            'La segunda caja de entrega debe ser distinta a la principal.';
      });
      return;
    }

    if (_currentStep < _totalSteps) {
      _goToStep(_currentStep + 1);
    }
  }

  double? _currentYadioRate() {
    final balances = ref.read(balancesProvider).valueOrNull;
    if (balances == null) return null;
    final rate = tryParseDecimal(balances.fxRate.cupPerUsd);
    if (rate == null || rate <= 0) return null;
    return rate;
  }

  void _onZoneSelected(DeliveryZone? zone) {
    setState(() {
      _selectedZone = zone;
      if (zone != null) {
        _updateDeliveryFeeFromZone(zone);
      }
    });
  }

  void _selectClientFromAgenda(ClientModel? client) {
    setState(() {
      _selectedClient = client;
      _selectedRecipientId = null;
      if (client != null) {
        _clientNameCtrl.text = client.name;
        _clientPhoneCtrl.text = client.phone ?? '';
        _saveToAgenda = false;
      } else {
        _clientNameCtrl.clear();
        _clientPhoneCtrl.clear();
      }
    });
  }

  void _selectRecipientFromAgenda(RecipientModel recipient) {
    final zones = ref.read(deliveryZonesProvider).valueOrNull ?? const [];
    DeliveryZone? matchedZone;
    final mun = recipient.municipality?.trim().toLowerCase();
    if (mun != null && mun.isNotEmpty) {
      for (final z in zones) {
        if (z.municipality.trim().toLowerCase() == mun) {
          matchedZone = z;
          break;
        }
      }
    }

    setState(() {
      _selectedRecipientId = recipient.id;
      _recipientCtrl.text = recipient.name;
      _recipientPhoneCtrl.text = recipient.phone ?? '';
      _deliveryAddressCtrl.text = recipient.address ?? '';
      _deliveryNotesCtrl.text = recipient.notes ?? '';
      _saveToAgenda = false;
      if (matchedZone != null) {
        _selectedZone = matchedZone;
        _updateDeliveryFeeFromZone(matchedZone);
      }
    });
  }

  void _updateDeliveryFeeFromZone(DeliveryZone zone) {
    final baseUsd = parseDecimal(zone.defaultFeeUsd);
    if (baseUsd <= 0) return;
    if (_deliveryFeeAccountCode == 'cup_cash') {
      final rate = _currentYadioRate();
      if (rate != null && rate > 0) {
        final cupFee = (baseUsd * rate).ceil();
        _deliveryFeeAmountCtrl.text = cupFee.toString();
      }
    } else {
      _deliveryFeeAmountCtrl.text = baseUsd.toStringAsFixed(2);
    }
  }

  void _onDeliveryFeeAccountChanged(String newAccount) {
    if (newAccount == _deliveryFeeAccountCode) return;
    final previousAccount = _deliveryFeeAccountCode;
    final currentAmount = tryParseDecimal(_deliveryFeeAmountCtrl.text);
    final rate = _currentYadioRate();

    setState(() {
      _deliveryFeeAccountCode = newAccount;
      if (_selectedZone != null &&
          (currentAmount == null || currentAmount <= 0)) {
        _updateDeliveryFeeFromZone(_selectedZone!);
        return;
      }
      if (currentAmount != null &&
          currentAmount > 0 &&
          rate != null &&
          rate > 0) {
        if (previousAccount == 'usd_cash' && newAccount == 'cup_cash') {
          _deliveryFeeAmountCtrl.text = (currentAmount * rate).ceil().toString();
        } else if (previousAccount == 'cup_cash' && newAccount == 'usd_cash') {
          if (_selectedZone != null) {
            _deliveryFeeAmountCtrl.text =
                parseDecimal(_selectedZone!.defaultFeeUsd).toStringAsFixed(2);
          } else {
            _deliveryFeeAmountCtrl.text =
                (currentAmount / rate).toStringAsFixed(2);
          }
        }
      } else if (_selectedZone != null) {
        _updateDeliveryFeeFromZone(_selectedZone!);
      }
    });
  }

  void _recalculateCommission() {
    if (_commissionManualOverride) return;
    final rentalAmount = tryParseDecimal(_amountCtrl.text);
    final pct = tryParseDecimal(_commissionPctCtrl.text);
    if (rentalAmount != null &&
        rentalAmount > 0 &&
        pct != null &&
        pct > 0 &&
        pct <= 100) {
      final sourceCurrency = LabelsEs.accountCurrency(_accountCode);
      final commCurrency =
          LabelsEs.accountCurrency(_partnerCommissionAccountCode);
      var calc = rentalAmount * pct / 100.0;
      if (sourceCurrency != commCurrency) {
        final rate = _currentYadioRate();
        if (rate != null && rate > 0) {
          if (sourceCurrency == 'USD' && commCurrency == 'CUP') {
            calc = (calc * rate).roundToDouble();
          } else if (sourceCurrency == 'CUP' && commCurrency == 'USD') {
            calc = calc / rate;
          }
        }
      }
      _commissionAmountCtrl.text = _formatEditableAmount(calc, commCurrency);
    } else if (_amountCtrl.text.trim().isEmpty) {
      _commissionAmountCtrl.clear();
    }
  }

  String _formatEditableAmount(double value, String currency) {
    if (currency == 'CUP') {
      final rounded = value.roundToDouble();
      if ((value - rounded).abs() < 0.01) {
        return rounded.toStringAsFixed(0);
      }
    }
    return value.toStringAsFixed(2);
  }

  String _toApiDecimal(double value) => value.toStringAsFixed(2);

  String _businessUnitForOpType(String opType) {
    return switch (opType) {
      'remittance' || 'partner_delivery_fee' => 'forte_envios',
      'funding' || 'swap' => 'treasury',
      'moto_rental_mn' ||
      'partner_commission' ||
      'moto_rental_foreign' ||
      'security_deposit' ||
      'maintenance' ||
      'investment' ||
      'moto_purchase' ||
      'moto_sale' =>
        'bitride',
      'generic_income' || 'generic_expense' || 'adjustment' => _businessUnit,
      _ => 'general',
    };
  }

  String? _validatePositiveAmount(String? value, String label) {
    final parsed = tryParseDecimal(value);
    if (parsed == null) {
      return 'Ingresa un monto válido para $label.';
    }
    if (parsed <= 0) {
      return 'El monto de $label debe ser mayor que cero.';
    }
    return null;
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    setState(() => _submitError = null);

    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }

    final user = ref.read(authProvider).user;
    if ((_opType == 'remittance' ||
            _opType == 'funding' ||
            _opType == 'adjustment') &&
        user?.isAdmin != true) {
      setState(() {
        _submitError =
            'Solo el administrador puede registrar este tipo de operación.';
      });
      return;
    }

    if (_opType == 'swap' && _fromAccountCode == _toAccountCode) {
      setState(() {
        _submitError =
            'La caja de origen y la caja de destino deben ser distintas.';
      });
      return;
    }

    setState(() => _isSubmitting = true);

    final dio = ref.read(dioProvider);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    try {
      if (_opType == 'remittance' && _saveToAgenda) {
        if (_selectedClient == null &&
            _clientNameCtrl.text.trim().isNotEmpty) {
          final createdClient = await ContactsApi.createClient(
            dio,
            name: _clientNameCtrl.text,
            phone: _clientPhoneCtrl.text,
          );
          _selectedClient = createdClient;
          if (_recipientCtrl.text.trim().isNotEmpty) {
            final createdRecipient = await ContactsApi.createRecipient(
              dio,
              createdClient.id,
              name: _recipientCtrl.text,
              phone: _recipientPhoneCtrl.text,
              municipality: _selectedZone?.municipality,
              address: _deliveryAddressCtrl.text,
              notes: _deliveryNotesCtrl.text,
            );
            _selectedRecipientId = createdRecipient.id;
          }
          _saveToAgenda = false;
          ref.invalidate(clientsProvider);
        } else if (_selectedClient != null &&
            _selectedRecipientId == null &&
            _recipientCtrl.text.trim().isNotEmpty) {
          final createdRecipient = await ContactsApi.createRecipient(
            dio,
            _selectedClient!.id,
            name: _recipientCtrl.text,
            phone: _recipientPhoneCtrl.text,
            municipality: _selectedZone?.municipality,
            address: _deliveryAddressCtrl.text,
            notes: _deliveryNotesCtrl.text,
          );
          _selectedRecipientId = createdRecipient.id;
          _saveToAgenda = false;
          ref.invalidate(clientsProvider);
        }
      }

      final String endpoint = _opType == 'adjustment'
          ? '/api/operations/adjustment'
          : '/api/operations';
      final Map<String, dynamic> payload = _buildPayload();

      final resp = await dio.post<Map<String, dynamic>>(
        endpoint,
        data: payload,
      );

      final data = resp.data;
      final folio = (data?['folio'] as num?)?.toInt();

      ref.invalidate(balancesProvider);
      ref.invalidate(pendingBadgeCountProvider);
      HapticFeedback.lightImpact();

      if (mounted) {
        navigator.pop(true);
      }

      final folioText = folio != null ? '#$folio' : 'registrada';
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '${LabelsEs.opTypeLabel(_opType)} $folioText guardada correctamente.',
          ),
        ),
      );
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _submitError = ApiException.fromDio(e).message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitError =
              'No se pudo guardar la operación. Verifica los datos e intenta de nuevo.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  Map<String, dynamic> _buildPayload() {
    final comment = _commentCtrl.text.trim();
    final hasComment = comment.isNotEmpty;

    switch (_opType) {
      case 'remittance':
        final amount = parseDecimal(_amountCtrl.text);
        final secondAmt = _secondPayoutEnabled
            ? tryParseDecimal(_secondAmountCtrl.text)
            : null;
        final clientName = _clientNameCtrl.text.trim();
        final clientPhone = _clientPhoneCtrl.text.trim();
        final recipient = _recipientCtrl.text.trim();
        final recipientPhone = _recipientPhoneCtrl.text.trim();
        final deliveryAddress = _deliveryAddressCtrl.text.trim();
        final deliveryNotes = _deliveryNotesCtrl.text.trim();
        final feeAmount = _deliveryFeeEnabled
            ? tryParseDecimal(_deliveryFeeAmountCtrl.text)
            : null;

        return {
          'op_type': 'remittance',
          'idempotency_key': _idempotencyKey,
          'account_code': _accountCode,
          'amount': _toApiDecimal(amount),
          if (_secondPayoutEnabled &&
              _secondAccountCode != _accountCode &&
              secondAmt != null &&
              secondAmt > 0)
            'second_payout': {
              'account_code': _secondAccountCode,
              'amount': _toApiDecimal(secondAmt),
            },
          if (_selectedZone != null)
            'municipality': _selectedZone!.municipality,
          if (_selectedClient != null) 'client_id': _selectedClient!.id,
          if (clientName.isNotEmpty) 'client_name': clientName,
          if (clientPhone.isNotEmpty) 'client_phone': clientPhone,
          if (_selectedRecipientId != null) 'recipient_id': _selectedRecipientId,
          'recipient': recipient,
          if (recipientPhone.isNotEmpty) 'recipient_phone': recipientPhone,
          if (deliveryAddress.isNotEmpty) 'delivery_address': deliveryAddress,
          if (deliveryNotes.isNotEmpty) 'delivery_notes': deliveryNotes,
          if (hasComment) 'comment': comment,
          'delivery_fee': {
            'enabled': _deliveryFeeEnabled,
            if (_deliveryFeeEnabled) 'account_code': _deliveryFeeAccountCode,
            if (_deliveryFeeEnabled && feeAmount != null)
              'amount': _toApiDecimal(feeAmount),
          },
        };

      case 'funding':
        final amount = parseDecimal(_amountCtrl.text);
        return {
          'op_type': 'funding',
          'idempotency_key': _idempotencyKey,
          'account_code': _accountCode,
          'amount': _toApiDecimal(amount),
          if (hasComment) 'comment': comment,
        };

      case 'moto_rental_mn':
        final amount = parseDecimal(_amountCtrl.text);
        final commPct = tryParseDecimal(_commissionPctCtrl.text);
        final commAmount = tryParseDecimal(_commissionAmountCtrl.text);
        return {
          'op_type': 'moto_rental_mn',
          'idempotency_key': _idempotencyKey,
          'account_code': _accountCode,
          'amount': _toApiDecimal(amount),
          'status': _status,
          if (hasComment) 'comment': comment,
          'partner_commission': {
            'enabled': _partnerCommissionEnabled,
            if (_partnerCommissionEnabled && commPct != null)
              'pct': _toApiDecimal(commPct),
            if (_partnerCommissionEnabled && commAmount != null)
              'amount': _toApiDecimal(commAmount),
            if (_partnerCommissionEnabled)
              'account_code': _partnerCommissionAccountCode,
          },
        };

      case 'moto_rental_foreign':
        final amount = parseDecimal(_amountCtrl.text);
        final depAmount = tryParseDecimal(_securityDepositAmountCtrl.text);
        return {
          'op_type': 'moto_rental_foreign',
          'idempotency_key': _idempotencyKey,
          'account_code': _accountCode,
          'amount': _toApiDecimal(amount),
          'status': _status,
          if (hasComment) 'comment': comment,
          'security_deposit': {
            'enabled': _securityDepositEnabled,
            if (_securityDepositEnabled)
              'account_code': _securityDepositAccountCode,
            if (_securityDepositEnabled && depAmount != null)
              'amount': _toApiDecimal(depAmount),
          },
        };

      case 'swap':
        final fromAmt = parseDecimal(_fromAmountCtrl.text);
        final toAmt = parseDecimal(_toAmountCtrl.text);
        return {
          'op_type': 'swap',
          'idempotency_key': _idempotencyKey,
          'from_account_code': _fromAccountCode,
          'from_amount': _toApiDecimal(fromAmt),
          'to_account_code': _toAccountCode,
          'to_amount': _toApiDecimal(toAmt),
          'status': _status,
          if (hasComment) 'comment': comment,
        };

      case 'maintenance':
      case 'investment':
      case 'moto_purchase':
      case 'moto_sale':
        final amount = parseDecimal(_amountCtrl.text);
        return {
          'op_type': _opType,
          'idempotency_key': _idempotencyKey,
          'account_code': _accountCode,
          'amount': _toApiDecimal(amount),
          'status': _status,
          if (hasComment) 'comment': comment,
        };

      case 'generic_income':
      case 'generic_expense':
        final amount = parseDecimal(_amountCtrl.text);
        final label = _labelCtrl.text.trim();
        return {
          'op_type': _opType,
          'idempotency_key': _idempotencyKey,
          'business_unit': _businessUnit,
          'account_code': _accountCode,
          'amount': _toApiDecimal(amount),
          'status': _status,
          if (label.isNotEmpty) 'label': label,
          if (hasComment) 'comment': comment,
        };

      case 'adjustment':
        final rawAmount = parseDecimal(_amountCtrl.text).abs();
        final signed = _adjustmentIsPositive ? rawAmount : -rawAmount;
        return {
          'idempotency_key': _idempotencyKey,
          'account_code': _accountCode,
          'signed_amount': _toApiDecimal(signed),
          'business_unit': _businessUnit,
          'reason': _adjustmentReasonCtrl.text.trim(),
          if (hasComment) 'comment': comment,
        };

      default:
        throw StateError('Tipo de operación no soportado: $_opType');
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authProvider).user;
    final isAdmin = user?.isAdmin == true;
    final balancesAsync = ref.watch(balancesProvider);
    final balances = balancesAsync.valueOrNull;
    final unit = _businessUnitForOpType(_opType);
    final accentColor = _currentStep == 1
        ? AppColors.primary
        : LabelsEs.businessUnitColor(unit);

    final bottomInset =
        widget.isDialog ? 0.0 : MediaQuery.viewInsetsOf(context).bottom;

    return ClipRRect(
      borderRadius: widget.isDialog
          ? BorderRadius.circular(18)
          : const BorderRadius.vertical(top: Radius.circular(20)),
      child: Scaffold(
        backgroundColor: Theme.of(context).colorScheme.surface,
        body: Column(
          children: [
            if (!widget.isDialog)
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 2),
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppTheme.borderColor(context),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            _FormHeader(
              currentStep: _currentStep,
              opType: _opType,
              businessUnit: unit,
              accentColor: accentColor,
              onChangeType: _currentStep > 1 ? () => _goToStep(1) : null,
              onClose: () => Navigator.of(context).pop(false),
            ),
            _WizardStepIndicator(
              currentStep: _currentStep,
              totalSteps: _totalSteps,
              isRemittance: _isRemittanceFlow,
              accentColor: accentColor,
            ),
            const Divider(height: 1),
            Expanded(
              child: Form(
                key: _formKey,
                child: ListView(
                  controller: _scrollController,
                  padding: EdgeInsets.fromLTRB(18, 16, 18, 24 + bottomInset),
                  children: [
                    if (_submitError != null) ...[
                      _ErrorBanner(message: _submitError!),
                      const SizedBox(height: 16),
                    ],
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      layoutBuilder: (currentChild, previousChildren) {
                        return Stack(
                          alignment: Alignment.topCenter,
                          children: [
                            ...previousChildren,
                            if (currentChild != null) currentChild,
                          ],
                        );
                      },
                      transitionBuilder: (child, animation) {
                        final slide = Tween<Offset>(
                          begin: const Offset(0.03, 0),
                          end: Offset.zero,
                        ).animate(animation);
                        return FadeTransition(
                          opacity: animation,
                          child: SlideTransition(
                            position: slide,
                            child: child,
                          ),
                        );
                      },
                      child: KeyedSubtree(
                        key: ValueKey('step_${_currentStep}_$_opType'),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (_currentStep == 1)
                              _Step1TypeSelection(
                                selectedOpType:
                                    _hasSelectedType ? _opType : null,
                                isAdmin: isAdmin,
                                onSelected: _selectOpTypeAndAdvance,
                              )
                            else if (_isRemittanceFlow)
                              ..._buildRemittanceStep(_currentStep, balances)
                            else if (_currentStep == 2)
                              ..._buildStep2Fields(balances)
                            else
                              ..._buildStep3Fields(balances),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
                child: _buildFooterActions(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFooterActions() {
    if (_currentStep == 1) {
      return SizedBox(
        width: double.infinity,
        child: OutlinedButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
      );
    }

    if (_currentStep < _totalSteps) {
      return Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => _goToStep(_currentStep - 1),
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: const Text('Atrás'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 2,
            child: FilledButton.icon(
              onPressed: _handleNextStep,
              icon: const Icon(Icons.arrow_forward_rounded, size: 18),
              label: const Text('Siguiente'),
            ),
          ),
        ],
      );
    }

    final saveLabel = _totalSteps == 2 ? 'Guardar' : 'Confirmar y guardar';

    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: _isSubmitting ? null : () => _goToStep(_currentStep - 1),
            icon: const Icon(Icons.arrow_back_rounded, size: 18),
            label: const Text('Atrás'),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 2,
          child: FilledButton.icon(
            onPressed: _isSubmitting ? null : _submit,
            icon: _isSubmitting
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Theme.of(context).colorScheme.onPrimary,
                    ),
                  )
                : const Icon(Icons.check_rounded),
            label: Text(
              _isSubmitting ? 'Guardando...' : saveLabel,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildRemittanceStep(int step, BalancesResponse? balances) {
    return switch (step) {
      2 => _buildRemittanceStep2AccountAndAmount(balances),
      3 => _buildRemittanceStep3ClientAndRecipient(),
      4 => _buildRemittanceStep4DeliveryFee(balances),
      _ => [_buildConfirmationSummaryCard()],
    };
  }

  Widget _buildConfirmationSummaryCard() {
    final unit = _businessUnitForOpType(_opType);
    return _ConfirmationSummaryCard(
      opType: _opType,
      businessUnit: unit,
      accountCode: _accountCode,
      status: _status,
      amountText: _amountCtrl.text,
      secondPayoutEnabled: _secondPayoutEnabled,
      secondAccountCode: _secondAccountCode,
      secondAmountText: _secondAmountCtrl.text,
      commentText: _commentCtrl.text,
      clientNameText: _clientNameCtrl.text,
      clientPhoneText: _clientPhoneCtrl.text,
      recipientText: _recipientCtrl.text,
      recipientPhoneText: _recipientPhoneCtrl.text,
      deliveryAddressText: _deliveryAddressCtrl.text,
      deliveryNotesText: _deliveryNotesCtrl.text,
      selectedZone: _selectedZone,
      deliveryFeeEnabled: _deliveryFeeEnabled,
      deliveryFeeAccountCode: _deliveryFeeAccountCode,
      deliveryFeeAmountText: _deliveryFeeAmountCtrl.text,
      partnerCommissionEnabled: _partnerCommissionEnabled,
      partnerCommissionAccountCode: _partnerCommissionAccountCode,
      commissionPctText: _commissionPctCtrl.text,
      commissionAmountText: _commissionAmountCtrl.text,
      securityDepositEnabled: _securityDepositEnabled,
      securityDepositAccountCode: _securityDepositAccountCode,
      securityDepositAmountText: _securityDepositAmountCtrl.text,
      fromAccountCode: _fromAccountCode,
      toAccountCode: _toAccountCode,
      fromAmountText: _fromAmountCtrl.text,
      toAmountText: _toAmountCtrl.text,
      labelText: _labelCtrl.text,
      adjustmentIsPositive: _adjustmentIsPositive,
      adjustmentReasonText: _adjustmentReasonCtrl.text,
    );
  }

  List<Widget> _buildStep2Fields(BalancesResponse? balances) {
    switch (_opType) {
      case 'funding':
        return _buildFundingStep2(balances);
      case 'moto_rental_mn':
        return _buildMotoRentalMnStep2(balances);
      case 'moto_rental_foreign':
        return _buildMotoRentalForeignStep2(balances);
      case 'swap':
        return _buildSwapStep2(balances);
      case 'maintenance':
      case 'investment':
      case 'moto_purchase':
      case 'moto_sale':
        return _buildSimpleStep2(balances);
      case 'generic_income':
      case 'generic_expense':
        return _buildGenericStep2(balances);
      case 'adjustment':
        return _buildAdjustmentStep2(balances);
      default:
        return const [];
    }
  }

  List<Widget> _buildStep3Fields(BalancesResponse? balances) {
    return [
      ..._buildStep3Options(balances),
      _buildConfirmationSummaryCard(),
    ];
  }

  List<Widget> _buildStep3Options(BalancesResponse? balances) {
    switch (_opType) {
      case 'moto_rental_mn':
        final sourceCurrency = LabelsEs.accountCurrency(_accountCode);
        final commCurrency =
            LabelsEs.accountCurrency(_partnerCommissionAccountCode);
        return [
          _SwitchSectionCard(
            title: 'Generar pago 20% Admin. de negocio',
            subtitle:
                'Crea automáticamente la operación hija de comisión para el Admin. de negocio.',
            value: _partnerCommissionEnabled,
            onChanged: (val) {
              setState(() {
                _partnerCommissionEnabled = val;
                if (val) _recalculateCommission();
              });
            },
            child: _partnerCommissionEnabled
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _AccountChipSelector(
                        title: 'Caja de pago al Admin. de negocio',
                        accountCodes: _allAccountCodes,
                        selectedCode: _partnerCommissionAccountCode,
                        balances: balances,
                        showAvailableBalance: true,
                        onSelected: (code) {
                          setState(() {
                            _partnerCommissionAccountCode = code;
                            _commissionManualOverride = false;
                            _recalculateCommission();
                          });
                        },
                      ),
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 148,
                            child: TextFormField(
                              controller: _commissionPctCtrl,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              style: tabularStyle(),
                              decoration: const InputDecoration(
                                labelText: '% Admin. de negocio',
                                suffixText: '%',
                              ),
                              onChanged: (_) {
                                setState(() {
                                  _commissionManualOverride = false;
                                  _recalculateCommission();
                                });
                              },
                              validator: (v) {
                                if (!_partnerCommissionEnabled) return null;
                                final pct = tryParseDecimal(v);
                                if (pct == null || pct <= 0 || pct > 100) {
                                  return '1-100';
                                }
                                return null;
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _AmountField(
                              controller: _commissionAmountCtrl,
                              label: 'Monto comisión ($commCurrency)',
                              currency: commCurrency,
                              helperText: sourceCurrency != commCurrency &&
                                      balances != null
                                  ? 'Convertido con tasa Yadio (${formatMoney(balances.fxRate.cupPerUsd, 'CUP')}/USD), editable.'
                                  : null,
                              onChanged: (_) {
                                setState(() {
                                  _commissionManualOverride = true;
                                });
                              },
                              validator: (v) => _partnerCommissionEnabled
                                  ? _validatePositiveAmount(v, 'la comisión')
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ],
                  )
                : null,
          ),
          const SizedBox(height: 14),
          _CommentField(
            controller: _commentCtrl,
            hint: 'Ej. Semana 50 moto MN #1',
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 18),
        ];

      case 'moto_rental_foreign':
        final depositCurrency =
            LabelsEs.accountCurrency(_securityDepositAccountCode);
        return [
          _SwitchSectionCard(
            title: 'Incluir Depósito de garantía',
            subtitle:
                'Registra la custodia del depósito para liquidar devolución o daños al cerrar.',
            value: _securityDepositEnabled,
            onChanged: (val) => setState(() => _securityDepositEnabled = val),
            child: _securityDepositEnabled
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _AccountChipSelector(
                        title: 'Caja del depósito',
                        accountCodes: _allAccountCodes,
                        selectedCode: _securityDepositAccountCode,
                        balances: balances,
                        showAvailableBalance: false,
                        onSelected: (code) =>
                            setState(() => _securityDepositAccountCode = code),
                      ),
                      const SizedBox(height: 12),
                      _AmountField(
                        controller: _securityDepositAmountCtrl,
                        label: 'Monto del depósito ($depositCurrency)',
                        currency: depositCurrency,
                        onChanged: (_) => setState(() {}),
                        validator: (v) => _securityDepositEnabled
                            ? _validatePositiveAmount(v, 'el depósito')
                            : null,
                      ),
                    ],
                  )
                : null,
          ),
          const SizedBox(height: 14),
          _CommentField(
            controller: _commentCtrl,
            hint: 'Ej. Reserva 3 días turista',
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 18),
        ];

      case 'generic_income':
      case 'generic_expense':
        return [
          TextFormField(
            controller: _labelCtrl,
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Etiqueta libre (opcional)',
              hintText: 'Ej. Préstamo mecánico, Pago internet',
              prefixIcon: Icon(Icons.label_outline_rounded),
            ),
          ),
          const SizedBox(height: 14),
          _CommentField(
            controller: _commentCtrl,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 18),
        ];

      case 'adjustment':
        return [
          TextFormField(
            controller: _adjustmentReasonCtrl,
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Motivo obligatorio del ajuste *',
              hintText: 'Ej. Diferencia en arqueo físico de billetes',
              prefixIcon: Icon(Icons.edit_note_rounded),
            ),
            validator: (v) {
              if (v == null || v.trim().isEmpty) {
                return 'El motivo del ajuste es obligatorio.';
              }
              return null;
            },
          ),
          const SizedBox(height: 14),
          _CommentField(
            controller: _commentCtrl,
            hint: 'Observación adicional (opcional)',
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 18),
        ];

      case 'funding':
        return [
          _CommentField(
            controller: _commentCtrl,
            hint: 'Ej. Envío para remesas de la semana',
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 18),
        ];

      case 'swap':
        return [
          _CommentField(
            controller: _commentCtrl,
            hint: 'Ej. Cambio en la calle a 500 CUP',
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 18),
        ];

      default:
        return [
          _CommentField(
            controller: _commentCtrl,
            hint: switch (_opType) {
              'maintenance' => 'Ej. Cambio de aceite y frenos',
              'investment' => 'Ej. Compra de casco o cargador',
              'moto_purchase' => 'Ej. Compra de moto eléctrica',
              'moto_sale' => 'Ej. Venta de moto usada',
              _ => 'Detalle opcional',
            },
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 18),
        ];
    }
  }

  List<Widget> _buildRemittanceStep2AccountAndAmount(BalancesResponse? balances) {
    final currency = LabelsEs.accountCurrency(_accountCode);
    final secondCurrency = LabelsEs.accountCurrency(_secondAccountCode);
    final secondAccounts =
        _allAccountCodes.where((c) => c != _accountCode).toList();
    final accent = AppTheme.accentColor(context);

    return [
      _AccountChipSelector(
        title: 'Caja principal de entrega',
        accountCodes: _allAccountCodes,
        selectedCode: _accountCode,
        balances: balances,
        showAvailableBalance: true,
        onSelected: (code) {
          setState(() {
            _accountCode = code;
            if (_secondPayoutEnabled && _secondAccountCode == code) {
              _secondAccountCode =
                  _allAccountCodes.firstWhere((c) => c != code);
            }
          });
        },
      ),
      const SizedBox(height: 16),
      _AmountField(
        controller: _amountCtrl,
        label: 'Monto principal ($currency)',
        currency: currency,
        onChanged: (_) => setState(() {}),
        validator: (v) => _validatePositiveAmount(v, 'la remesa'),
      ),
      const SizedBox(height: 12),
      if (!_secondPayoutEnabled && !_secondPayoutEditing)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () {
              setState(() {
                _prevSecondAccountCode = null;
                _prevSecondAmountText = null;
                _secondPayoutEditing = true;
                _secondPayoutError = null;
                if (_secondAccountCode == _accountCode) {
                  _secondAccountCode =
                      _allAccountCodes.firstWhere((c) => c != _accountCode);
                }
              });
            },
            style: TextButton.styleFrom(
              foregroundColor: accent,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            ),
            child: const Text(
              '+ Agregar segundo pago (otra caja/moneda)',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        )
      else if (_secondPayoutEditing)
        Container(
          padding: const EdgeInsets.all(14),
          decoration: AppTheme.cardDecoration(
            context,
            borderColor: accent.withAlpha(90),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Segundo pago (entrega mixta)',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              _AccountChipSelector(
                title: 'Segunda caja de entrega',
                accountCodes: secondAccounts,
                selectedCode: _secondAccountCode,
                balances: balances,
                showAvailableBalance: true,
                onSelected: (code) => setState(() {
                  _secondAccountCode = code;
                  _secondPayoutError = null;
                }),
              ),
              const SizedBox(height: 14),
              _AmountField(
                controller: _secondAmountCtrl,
                label: 'Monto del segundo pago ($secondCurrency)',
                currency: secondCurrency,
                requiredField: false,
                onChanged: (_) {
                  if (_secondPayoutError != null) {
                    setState(() => _secondPayoutError = null);
                  } else {
                    setState(() {});
                  }
                },
              ),
              if (_secondPayoutError != null) ...[
                const SizedBox(height: 8),
                Text(
                  _secondPayoutError!,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.danger,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                        setState(() {
                          _secondPayoutEditing = false;
                          _secondPayoutError = null;
                          _submitError = null;
                          if (_secondPayoutEnabled &&
                              _prevSecondAccountCode != null) {
                            _secondAccountCode = _prevSecondAccountCode!;
                            _secondAmountCtrl.text =
                                _prevSecondAmountText ?? '';
                          } else {
                            _secondPayoutEnabled = false;
                            _secondAmountCtrl.clear();
                          }
                        });
                      },
                      child: const Text('Cancelar'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () {
                        final parsed = tryParseDecimal(_secondAmountCtrl.text);
                        if (parsed == null || parsed <= 0) {
                          setState(() {
                            _secondPayoutError =
                                'Ingresa un monto mayor que cero.';
                          });
                          return;
                        }
                        if (_secondAccountCode == _accountCode) {
                          setState(() {
                            _secondPayoutError =
                                'La segunda caja debe ser distinta a la principal.';
                          });
                          return;
                        }
                        setState(() {
                          _secondPayoutEnabled = true;
                          _secondPayoutEditing = false;
                          _secondPayoutError = null;
                          _submitError = null;
                        });
                      },
                      child: const Text('Aceptar'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        )
      else
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: AppTheme.cardDecoration(
            context,
            borderColor: accent.withAlpha(90),
          ),
          child: Row(
            children: [
              Icon(Icons.payments_outlined, size: 18, color: accent),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Pago 2: ${LabelsEs.accountCodeLabel(_secondAccountCode)} · ${formatMoney(parseDecimal(_secondAmountCtrl.text).toStringAsFixed(2), secondCurrency)}',
                  style: tabularStyle(
                    const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Editar',
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  setState(() {
                    _prevSecondAccountCode = _secondAccountCode;
                    _prevSecondAmountText = _secondAmountCtrl.text;
                    _secondPayoutEditing = true;
                    _secondPayoutError = null;
                  });
                },
                icon: const Icon(Icons.edit_outlined, size: 18),
              ),
              IconButton(
                tooltip: 'Quitar',
                visualDensity: VisualDensity.compact,
                color: AppColors.danger,
                onPressed: () {
                  setState(() {
                    _secondPayoutEnabled = false;
                    _secondPayoutEditing = false;
                    _secondPayoutError = null;
                    _secondAmountCtrl.clear();
                    _submitError = null;
                  });
                },
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
              ),
            ],
          ),
        ),
    ];
  }

  List<Widget> _buildRemittanceStep3ClientAndRecipient() {
    final zonesAsync = ref.watch(deliveryZonesProvider);
    final clientsAsync = ref.watch(clientsProvider);
    final accent = AppTheme.accentColor(context);
    final muted = AppTheme.mutedText(context);
    final showSaveToAgenda =
        _selectedClient == null || _selectedRecipientId == null;

    return [
      _SectionLabel(
        title: 'Emisor',
        trailing: _selectedClient != null
            ? TextButton(
                onPressed: () => _selectClientFromAgenda(null),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                ),
                child: const Text('Limpiar selección'),
              )
            : null,
      ),
      const SizedBox(height: 8),
      clientsAsync.when(
        loading: () => const SizedBox.shrink(),
        error: (_, __) => const SizedBox.shrink(),
        data: (clients) {
          if (clients.isEmpty) return const SizedBox.shrink();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _ClientAgendaSearchBox(
                clients: clients,
                selectedClient: _selectedClient,
                onSelected: _selectClientFromAgenda,
              ),
              const SizedBox(height: 12),
            ],
          );
        },
      ),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 3,
            child: TextFormField(
              controller: _clientNameCtrl,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Nombre del emisor',
                hintText: 'Ej. Carlos Rodríguez',
                prefixIcon: Icon(Icons.person_outline_rounded),
              ),
              onChanged: (val) {
                if (_selectedClient != null &&
                    val.trim() != _selectedClient!.name.trim()) {
                  setState(() {
                    _selectedClient = null;
                    _selectedRecipientId = null;
                  });
                }
              },
              validator: (v) {
                if (_saveToAgenda && (v == null || v.trim().isEmpty)) {
                  return 'Ingresa el nombre del emisor.';
                }
                return null;
              },
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 2,
            child: TextFormField(
              controller: _clientPhoneCtrl,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'Celular',
                hintText: '+1 305...',
              ),
            ),
          ),
        ],
      ),
      if (_selectedClient != null &&
          _selectedClient!.recipients.isNotEmpty) ...[
        const SizedBox(height: 14),
        Text(
          'Destinatarios guardados · toca para autocompletar',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: muted,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _selectedClient!.recipients.map((rec) {
            final selected = _selectedRecipientId == rec.id;
            final label = rec.municipality != null
                ? '${rec.name} · ${rec.municipality}'
                : rec.name;
            return ChoiceChip(
              label: Text(label),
              selected: selected,
              selectedColor: accent.withAlpha(32),
              onSelected: (_) => _selectRecipientFromAgenda(rec),
            );
          }).toList(),
        ),
      ],
      const SizedBox(height: 16),
      TextFormField(
        controller: _recipientCtrl,
        textCapitalization: TextCapitalization.words,
        decoration: const InputDecoration(
          labelText: 'Destinatario en Cuba *',
          hintText: 'Ej. María Pérez',
          prefixIcon: Icon(Icons.person_pin_circle_outlined),
        ),
        onChanged: (_) {
          if (_selectedRecipientId != null) {
            setState(() => _selectedRecipientId = null);
          }
        },
        validator: (v) {
          if (v == null || v.trim().isEmpty) {
            return 'El destinatario en Cuba es obligatorio.';
          }
          return null;
        },
      ),
      const SizedBox(height: 12),
      TextFormField(
        controller: _recipientPhoneCtrl,
        keyboardType: TextInputType.phone,
        decoration: const InputDecoration(
          labelText: 'Celular del destinatario',
          hintText: '+53 5...',
          prefixIcon: Icon(Icons.phone_outlined),
        ),
      ),
      const SizedBox(height: 14),
      _SectionLabel(
        title: 'Municipio de La Habana',
        trailing: _selectedZone != null
            ? Text(
                'Tarifa base: \$${parseDecimal(_selectedZone!.defaultFeeUsd).toStringAsFixed(0)} USD',
                style: tabularStyle(
                  const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.forteEnvios,
                  ),
                ),
              )
            : null,
      ),
      const SizedBox(height: 8),
      zonesAsync.when(
        loading: () => const Padding(
          padding: EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 10),
              Text('Cargando municipios...'),
            ],
          ),
        ),
        error: (_, __) => Text(
          'No se pudieron cargar los municipios. Puedes ingresar la tarifa manualmente.',
          style: TextStyle(fontSize: 12, color: muted),
        ),
        data: (zones) {
          final currentZoneId = _selectedZone != null &&
                  zones.any((z) => z.id == _selectedZone!.id)
              ? _selectedZone!.id
              : null;
          return DropdownButtonFormField<String?>(
            initialValue: currentZoneId,
            isExpanded: true,
            decoration: const InputDecoration(
              hintText: 'Selecciona un municipio',
              prefixIcon: Icon(Icons.location_city_outlined),
            ),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('Sin especificar'),
              ),
              ...zones.map((zone) {
                final fee = parseDecimal(zone.defaultFeeUsd).toStringAsFixed(0);
                return DropdownMenuItem<String?>(
                  value: zone.id,
                  child: Text('${zone.municipality} (\$$fee)'),
                );
              }),
            ],
            onChanged: (zoneId) {
              if (zoneId == null) {
                _onZoneSelected(null);
                return;
              }
              final found = zones.where((z) => z.id == zoneId).firstOrNull;
              _onZoneSelected(found);
            },
          );
        },
      ),
      const SizedBox(height: 12),
      TextFormField(
        controller: _deliveryAddressCtrl,
        maxLines: 2,
        minLines: 1,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(
          labelText: 'Dirección de entrega',
          hintText: 'Ej. Calle 23 #456 e/ J y K, Vedado',
          prefixIcon: Icon(Icons.home_outlined),
        ),
      ),
      const SizedBox(height: 12),
      TextFormField(
        controller: _deliveryNotesCtrl,
        maxLines: 2,
        minLines: 1,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(
          labelText: 'Comentario de entrega',
          hintText: 'Ej. Llamar antes de llegar o tocar timbre de arriba',
          prefixIcon: Icon(Icons.sticky_note_2_outlined),
        ),
      ),
      if (showSaveToAgenda) ...[
        const SizedBox(height: 10),
        InkWell(
          onTap: () => setState(() => _saveToAgenda = !_saveToAgenda),
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: _saveToAgenda
                  ? accent.withAlpha(22)
                  : AppTheme.subtleSurface(context),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _saveToAgenda ? accent : AppTheme.borderColor(context),
              ),
            ),
            child: Row(
              children: [
                Checkbox(
                  value: _saveToAgenda,
                  onChanged: (v) => setState(() => _saveToAgenda = v ?? false),
                  visualDensity: VisualDensity.compact,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _selectedClient == null
                        ? '+ Guardar emisor y destinatario en agenda'
                        : '+ Guardar nuevo destinatario en la agenda de ${_selectedClient!.name}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ];
  }

  List<Widget> _buildRemittanceStep4DeliveryFee(BalancesResponse? balances) {
    return [
      _SwitchSectionCard(
        title: 'Generar Mensajería',
        subtitle:
            'Crea una operación vinculada pendiente en efectivo para el mensajero.',
        value: _deliveryFeeEnabled,
        onChanged: (val) {
          setState(() {
            _deliveryFeeEnabled = val;
            if (val &&
                _deliveryFeeAmountCtrl.text.trim().isEmpty &&
                _selectedZone != null) {
              _updateDeliveryFeeFromZone(_selectedZone!);
            }
          });
        },
        child: _deliveryFeeEnabled
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _AccountChipSelector(
                    title: 'Caja de descuento de mensajería',
                    accountCodes: _cashAccountCodes,
                    selectedCode: _deliveryFeeAccountCode,
                    balances: balances,
                    showAvailableBalance: true,
                    onSelected: _onDeliveryFeeAccountChanged,
                  ),
                  const SizedBox(height: 12),
                  _AmountField(
                    controller: _deliveryFeeAmountCtrl,
                    label:
                        'Monto de mensajería (${LabelsEs.accountCurrency(_deliveryFeeAccountCode)})',
                    currency: LabelsEs.accountCurrency(_deliveryFeeAccountCode),
                    helperText: _deliveryFeeAccountCode == 'cup_cash' &&
                            balances != null
                        ? 'Convertido con tasa Yadio (${formatMoney(balances.fxRate.cupPerUsd, 'CUP')}/USD), editable.'
                        : 'Tarifa en efectivo editable.',
                    onChanged: (_) => setState(() {}),
                    validator: (v) => _deliveryFeeEnabled
                        ? _validatePositiveAmount(v, 'la mensajería')
                        : null,
                  ),
                ],
              )
            : null,
      ),
      const SizedBox(height: 14),
      _CommentField(
        controller: _commentCtrl,
        onChanged: (_) => setState(() {}),
      ),
    ];
  }

  List<Widget> _buildFundingStep2(BalancesResponse? balances) {
    final currency = LabelsEs.accountCurrency(_accountCode);
    return [
      const _InfoNoticeCard(
        icon: Icons.schedule_rounded,
        color: AppColors.treasury,
        text:
            'El fondeo se registra como Pendiente (+ Por recibir) hasta que el Admin. de negocio confirme la recepción en Cuba.',
      ),
      const SizedBox(height: 16),
      _AccountChipSelector(
        title: 'Caja destino en Cuba',
        accountCodes: _allAccountCodes,
        selectedCode: _accountCode,
        balances: balances,
        showAvailableBalance: false,
        onSelected: (code) => setState(() => _accountCode = code),
      ),
      const SizedBox(height: 16),
      _AmountField(
        controller: _amountCtrl,
        label: 'Monto enviado ($currency)',
        currency: currency,
        validator: (v) => _validatePositiveAmount(v, 'el fondeo'),
      ),
      const SizedBox(height: 16),
      _CommentField(
        controller: _commentCtrl,
        hint: 'Ej. Envío para remesas de la semana',
        onChanged: (_) => setState(() {}),
      ),
    ];
  }

  List<Widget> _buildMotoRentalMnStep2(BalancesResponse? balances) {
    final currency = LabelsEs.accountCurrency(_accountCode);

    return [
      _AccountChipSelector(
        title: 'Caja de cobro',
        accountCodes: _allAccountCodes,
        selectedCode: _accountCode,
        balances: balances,
        showAvailableBalance: false,
        onSelected: (code) {
          setState(() {
            final prev = _accountCode;
            _accountCode = code;
            if (_partnerCommissionAccountCode == prev) {
              _partnerCommissionAccountCode = code;
            }
            _recalculateCommission();
          });
        },
      ),
      const SizedBox(height: 16),
      _AmountField(
        controller: _amountCtrl,
        label: 'Monto de la renta ($currency)',
        currency: currency,
        onChanged: (_) => setState(_recalculateCommission),
        validator: (v) => _validatePositiveAmount(v, 'la renta'),
      ),
      const SizedBox(height: 16),
      _StatusChipSelector(
        title: 'Estado de la operación',
        options: const [
          _StatusOption(value: 'completed', label: 'Completada'),
          _StatusOption(value: 'pending', label: 'Pendiente'),
        ],
        selectedValue: _status,
        onSelected: (val) => setState(() => _status = val),
      ),
    ];
  }

  List<Widget> _buildMotoRentalForeignStep2(BalancesResponse? balances) {
    final currency = LabelsEs.accountCurrency(_accountCode);

    return [
      _AccountChipSelector(
        title: 'Caja de cobro del alquiler',
        accountCodes: _allAccountCodes,
        selectedCode: _accountCode,
        balances: balances,
        showAvailableBalance: false,
        onSelected: (code) => setState(() => _accountCode = code),
      ),
      const SizedBox(height: 16),
      _AmountField(
        controller: _amountCtrl,
        label: 'Monto del alquiler ($currency)',
        currency: currency,
        validator: (v) => _validatePositiveAmount(v, 'el alquiler'),
      ),
      const SizedBox(height: 16),
      _StatusChipSelector(
        title: 'Estado inicial de la reserva',
        options: const [
          _StatusOption(value: 'held', label: 'Retenido (en curso)'),
          _StatusOption(value: 'pending', label: 'Pendiente (agendada)'),
        ],
        selectedValue: _status,
        onSelected: (val) => setState(() => _status = val),
      ),
    ];
  }

  List<Widget> _buildSwapStep2(BalancesResponse? balances) {
    final fromCurrency = LabelsEs.accountCurrency(_fromAccountCode);
    final toCurrency = LabelsEs.accountCurrency(_toAccountCode);
    final fromAmt = tryParseDecimal(_fromAmountCtrl.text);
    final toAmt = tryParseDecimal(_toAmountCtrl.text);
    final refRate = _currentYadioRate();

    return [
      _AccountChipSelector(
        title: 'Caja origen (sale dinero)',
        accountCodes: _allAccountCodes,
        selectedCode: _fromAccountCode,
        balances: balances,
        showAvailableBalance: true,
        onSelected: (code) {
          setState(() {
            final prev = _fromAccountCode;
            _fromAccountCode = code;
            if (_toAccountCode == code) {
              _toAccountCode = prev != code
                  ? prev
                  : _allAccountCodes.firstWhere((c) => c != code);
            }
          });
        },
      ),
      const SizedBox(height: 12),
      _AmountField(
        controller: _fromAmountCtrl,
        label: 'Monto que sale ($fromCurrency)',
        currency: fromCurrency,
        onChanged: (_) => setState(() {}),
        validator: (v) => _validatePositiveAmount(v, 'salida'),
      ),
      const SizedBox(height: 16),
      _AccountChipSelector(
        title: 'Caja destino (entra dinero)',
        accountCodes: _allAccountCodes,
        selectedCode: _toAccountCode,
        disabledCode: _fromAccountCode,
        balances: balances,
        showAvailableBalance: false,
        onSelected: (code) {
          if (code == _fromAccountCode) return;
          setState(() => _toAccountCode = code);
        },
      ),
      const SizedBox(height: 12),
      _AmountField(
        controller: _toAmountCtrl,
        label: 'Monto que entra ($toCurrency)',
        currency: toCurrency,
        onChanged: (_) => setState(() {}),
        validator: (v) => _validatePositiveAmount(v, 'entrada'),
      ),
      const SizedBox(height: 16),
      _SwapLivePreviewCard(
        fromCurrency: fromCurrency,
        toCurrency: toCurrency,
        fromAmount: fromAmt,
        toAmount: toAmt,
        refRate: refRate,
      ),
      const SizedBox(height: 16),
      _StatusChipSelector(
        title: 'Estado del cambio',
        options: const [
          _StatusOption(value: 'completed', label: 'Completada'),
          _StatusOption(value: 'pending', label: 'Pendiente'),
        ],
        selectedValue: _status,
        onSelected: (val) => setState(() => _status = val),
      ),
    ];
  }

  List<Widget> _buildSimpleStep2(BalancesResponse? balances) {
    final currency = LabelsEs.accountCurrency(_accountCode);
    final isInflow = _opType == 'moto_sale';

    return [
      _AccountChipSelector(
        title: isInflow ? 'Caja donde entra el dinero' : 'Caja de pago',
        accountCodes: _allAccountCodes,
        selectedCode: _accountCode,
        balances: balances,
        showAvailableBalance: !isInflow,
        onSelected: (code) => setState(() => _accountCode = code),
      ),
      const SizedBox(height: 16),
      _AmountField(
        controller: _amountCtrl,
        label: 'Monto ($currency)',
        currency: currency,
        validator: (v) => _validatePositiveAmount(v, 'la operación'),
      ),
      const SizedBox(height: 16),
      _StatusChipSelector(
        title: 'Estado de la operación',
        options: const [
          _StatusOption(value: 'completed', label: 'Completada'),
          _StatusOption(value: 'pending', label: 'Pendiente'),
        ],
        selectedValue: _status,
        onSelected: (val) => setState(() => _status = val),
      ),
      const SizedBox(height: 16),
      _CommentField(
        controller: _commentCtrl,
        hint: switch (_opType) {
          'maintenance' => 'Ej. Cambio de aceite y frenos',
          'investment' => 'Ej. Compra de casco o cargador',
          'moto_purchase' => 'Ej. Compra de moto eléctrica',
          'moto_sale' => 'Ej. Venta de moto usada',
          _ => 'Detalle opcional',
        },
        onChanged: (_) => setState(() {}),
      ),
    ];
  }

  List<Widget> _buildGenericStep2(BalancesResponse? balances) {
    final currency = LabelsEs.accountCurrency(_accountCode);
    return [
      _BusinessUnitChipSelector(
        title: 'Negocio asociado',
        units: const ['bitride', 'forte_envios', 'general'],
        selectedUnit: _businessUnit,
        onSelected: (unit) => setState(() => _businessUnit = unit),
      ),
      const SizedBox(height: 16),
      _AccountChipSelector(
        title: _opType == 'generic_income'
            ? 'Caja donde entra'
            : 'Caja de donde sale',
        accountCodes: _allAccountCodes,
        selectedCode: _accountCode,
        balances: balances,
        showAvailableBalance: _opType == 'generic_expense',
        onSelected: (code) => setState(() => _accountCode = code),
      ),
      const SizedBox(height: 16),
      _AmountField(
        controller: _amountCtrl,
        label: 'Monto ($currency)',
        currency: currency,
        validator: (v) => _validatePositiveAmount(v, 'la operación'),
      ),
      const SizedBox(height: 16),
      _StatusChipSelector(
        title: 'Estado de la operación',
        options: const [
          _StatusOption(value: 'completed', label: 'Completada'),
          _StatusOption(value: 'pending', label: 'Pendiente'),
        ],
        selectedValue: _status,
        onSelected: (val) => setState(() => _status = val),
      ),
      const SizedBox(height: 16),
      TextFormField(
        controller: _labelCtrl,
        textCapitalization: TextCapitalization.sentences,
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(
          labelText: 'Etiqueta libre (opcional)',
          hintText: 'Ej. Préstamo mecánico, Pago internet',
          prefixIcon: Icon(Icons.label_outline_rounded),
        ),
      ),
      const SizedBox(height: 14),
      _CommentField(
        controller: _commentCtrl,
        onChanged: (_) => setState(() {}),
      ),
    ];
  }

  List<Widget> _buildAdjustmentStep2(BalancesResponse? balances) {
    final currency = LabelsEs.accountCurrency(_accountCode);
    return [
      const _InfoNoticeCard(
        icon: Icons.tune_rounded,
        color: AppColors.warning,
        text:
            'Usa este ajuste solo para cuadrar arqueo físico sin borrar historial. Quedará registrado como Completada.',
      ),
      const SizedBox(height: 16),
      _AccountChipSelector(
        title: 'Caja a cuadrar',
        accountCodes: _allAccountCodes,
        selectedCode: _accountCode,
        balances: balances,
        showAvailableBalance: !_adjustmentIsPositive,
        onSelected: (code) => setState(() => _accountCode = code),
      ),
      const SizedBox(height: 16),
      _BusinessUnitChipSelector(
        title: 'Negocio imputado',
        units: const ['bitride', 'forte_envios', 'treasury', 'general'],
        selectedUnit: _businessUnit,
        onSelected: (unit) => setState(() => _businessUnit = unit),
      ),
      const SizedBox(height: 16),
      _SegmentedPairToggle(
        label: 'Signo del ajuste',
        leftValue: 'negative',
        leftLabel: '- Restar de caja',
        leftIcon: Icons.remove_circle_outline_rounded,
        rightValue: 'positive',
        rightLabel: '+ Sumar a caja',
        rightIcon: Icons.add_circle_outline_rounded,
        currentValue: _adjustmentIsPositive ? 'positive' : 'negative',
        onChanged: (val) =>
            setState(() => _adjustmentIsPositive = val == 'positive'),
      ),
      const SizedBox(height: 12),
      _AmountField(
        controller: _amountCtrl,
        label: 'Monto del ajuste ($currency)',
        currency: currency,
        prefixSign: _adjustmentIsPositive ? '+' : '-',
        validator: (v) => _validatePositiveAmount(v, 'el ajuste'),
      ),
    ];
  }
}

class _FormHeader extends StatelessWidget {
  const _FormHeader({
    required this.currentStep,
    required this.opType,
    required this.businessUnit,
    required this.accentColor,
    required this.onChangeType,
    required this.onClose,
  });

  final int currentStep;
  final String opType;
  final String businessUnit;
  final Color accentColor;
  final VoidCallback? onChangeType;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final isStep1 = currentStep == 1;
    final titleText = isStep1
        ? '¿Qué vas a registrar?'
        : (opType == 'adjustment'
            ? 'Ajuste de cuadre'
            : LabelsEs.opTypeLabel(opType));
    final subtitleText = LabelsEs.businessUnitLabel(businessUnit);

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 10, 10),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: accentColor.withAlpha(32),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              isStep1
                  ? Icons.add_circle_outline_rounded
                  : LabelsEs.opTypeIcon(opType),
              color: accentColor,
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  titleText,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                  overflow: TextOverflow.ellipsis,
                ),
                if (!isStep1) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitleText,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: accentColor,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (onChangeType != null)
            TextButton.icon(
              onPressed: onChangeType,
              icon: const Icon(Icons.swap_horiz_rounded, size: 18),
              label: const Text('Cambiar tipo'),
            ),
          IconButton(
            tooltip: 'Cerrar',
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }
}

class _WizardStepIndicator extends StatelessWidget {
  const _WizardStepIndicator({
    required this.currentStep,
    required this.totalSteps,
    required this.isRemittance,
    required this.accentColor,
  });

  final int currentStep;
  final int totalSteps;
  final bool isRemittance;
  final Color accentColor;

  @override
  Widget build(BuildContext context) {
    final String stepTitle;
    if (isRemittance) {
      stepTitle = switch (currentStep) {
        1 => 'Paso 1 de 5 · Tipo',
        2 => 'Paso 2 de 5 · Caja y Monto',
        3 => 'Paso 3 de 5 · Emisor y Destinatario',
        4 => 'Paso 4 de 5 · Mensajería',
        _ => 'Paso 5 de 5 · Resumen',
      };
    } else if (totalSteps == 2) {
      stepTitle = switch (currentStep) {
        1 => 'Paso 1 de 2 · Tipo',
        _ => 'Paso 2 de 2 · Datos',
      };
    } else {
      stepTitle = switch (currentStep) {
        1 => 'Paso 1 de 3 · Tipo',
        2 => 'Paso 2 de 3 · Datos',
        _ => 'Paso 3 de 3 · Confirmar',
      };
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            stepTitle,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: accentColor,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: List.generate(totalSteps, (index) {
              final stepNum = index + 1;
              final active = stepNum <= currentStep;
              return Expanded(
                child: Padding(
                  padding:
                      EdgeInsets.only(right: index < totalSteps - 1 ? 6 : 0),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    height: 4,
                    decoration: BoxDecoration(
                      color: active
                          ? accentColor
                          : AppTheme.borderColor(context),
                      borderRadius: BorderRadius.circular(4),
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

class _OpTypeItem {
  const _OpTypeItem({
    required this.opType,
    required this.label,
    required this.color,
    this.subtitle,
  });

  final String opType;
  final String label;
  final Color color;
  final String? subtitle;
}

class _Step1TypeSelection extends StatelessWidget {
  const _Step1TypeSelection({
    required this.selectedOpType,
    required this.isAdmin,
    required this.onSelected,
  });

  final String? selectedOpType;
  final bool isAdmin;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final frequent = <_OpTypeItem>[
      if (isAdmin)
        const _OpTypeItem(
          opType: 'remittance',
          label: 'Remesa',
          subtitle: 'Forte Envíos',
          color: AppColors.forteEnvios,
        ),
      const _OpTypeItem(
        opType: 'moto_rental_mn',
        label: 'Renta Semanal',
        subtitle: 'Bitride',
        color: AppColors.bitride,
      ),
      const _OpTypeItem(
        opType: 'moto_rental_foreign',
        label: 'Alquiler Extranjeros',
        subtitle: 'Bitride',
        color: AppColors.bitride,
      ),
      const _OpTypeItem(
        opType: 'swap',
        label: 'Cambio',
        subtitle: 'Cajas',
        color: AppColors.treasury,
      ),
      if (isAdmin)
        const _OpTypeItem(
          opType: 'funding',
          label: 'Depósito',
          subtitle: 'Cajas',
          color: AppColors.treasury,
        ),
      const _OpTypeItem(
        opType: 'maintenance',
        label: 'Mantenimiento / Gasto',
        subtitle: 'Bitride',
        color: AppColors.bitride,
      ),
    ];

    final others = <_OpTypeItem>[
      const _OpTypeItem(
        opType: 'moto_purchase',
        label: 'Compra de Moto',
        color: AppColors.bitride,
      ),
      const _OpTypeItem(
        opType: 'moto_sale',
        label: 'Venta de Moto',
        color: AppColors.bitride,
      ),
      const _OpTypeItem(
        opType: 'investment',
        label: 'Inversión',
        color: AppColors.bitride,
      ),
      const _OpTypeItem(
        opType: 'generic_income',
        label: 'Ingreso Genérico',
        color: AppColors.income,
      ),
      const _OpTypeItem(
        opType: 'generic_expense',
        label: 'Egreso Genérico',
        color: AppColors.danger,
      ),
      if (isAdmin)
        const _OpTypeItem(
          opType: 'adjustment',
          label: 'Ajuste de cuadre',
          color: AppColors.warning,
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionLabel(title: 'Más frecuentes'),
        const SizedBox(height: 10),
        _FrequentOpGrid(
          items: frequent,
          selectedOpType: selectedOpType,
          onSelected: onSelected,
        ),
        const SizedBox(height: 18),
        const Divider(height: 1),
        const SizedBox(height: 14),
        const _SectionLabel(title: 'Otros movimientos'),
        const SizedBox(height: 10),
        _OtherOpPills(
          items: others,
          selectedOpType: selectedOpType,
          onSelected: onSelected,
        ),
      ],
    );
  }
}

class _FrequentOpGrid extends StatelessWidget {
  const _FrequentOpGrid({
    required this.items,
    required this.selectedOpType,
    required this.onSelected,
  });

  final List<_OpTypeItem> items;
  final String? selectedOpType;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 600 ? 3 : 2;
        final rows = <Widget>[];
        for (var i = 0; i < items.length; i += columns) {
          if (i > 0) rows.add(const SizedBox(height: 10));
          rows.add(
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var col = 0; col < columns; col++) ...[
                    if (col > 0) const SizedBox(width: 10),
                    Expanded(
                      child: i + col < items.length
                          ? _FrequentOpCard(
                              item: items[i + col],
                              selected: items[i + col].opType == selectedOpType,
                              onTap: () => onSelected(items[i + col].opType),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        return Column(children: rows);
      },
    );
  }
}

class _FrequentOpCard extends StatelessWidget {
  const _FrequentOpCard({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final _OpTypeItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final baseDecoration = AppTheme.cardDecoration(context);
    final decoration = selected
        ? baseDecoration.copyWith(
            color: item.color.withAlpha(18),
            border: Border.all(color: item.color, width: 1.5),
          )
        : baseDecoration;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: decoration,
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: item.color.withAlpha(24),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(
                LabelsEs.opTypeIcon(item.opType),
                size: 18,
                color: item.color,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.2,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    ),
                  ),
                  if (item.subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      item.subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: AppTheme.mutedText(context),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OtherOpPills extends StatelessWidget {
  const _OtherOpPills({
    required this.items,
    required this.selectedOpType,
    required this.onSelected,
  });

  final List<_OpTypeItem> items;
  final String? selectedOpType;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final item in items)
          _OtherOpPill(
            item: item,
            selected: item.opType == selectedOpType,
            onTap: () => onSelected(item.opType),
          ),
      ],
    );
  }
}

class _OtherOpPill extends StatelessWidget {
  const _OtherOpPill({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final _OpTypeItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? item.color.withAlpha(24)
              : AppTheme.subtleSurface(context),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? item.color : AppTheme.borderColor(context),
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              LabelsEs.opTypeIcon(item.opType),
              size: 15,
              color: item.color,
            ),
            const SizedBox(width: 6),
            Text(
              item.label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConfirmationSummaryCard extends StatelessWidget {
  const _ConfirmationSummaryCard({
    required this.opType,
    required this.businessUnit,
    required this.accountCode,
    required this.status,
    required this.amountText,
    this.secondPayoutEnabled = false,
    this.secondAccountCode = 'cup_cash',
    this.secondAmountText = '',
    required this.commentText,
    required this.clientNameText,
    required this.clientPhoneText,
    required this.recipientText,
    this.recipientPhoneText = '',
    required this.deliveryAddressText,
    required this.deliveryNotesText,
    required this.selectedZone,
    required this.deliveryFeeEnabled,
    required this.deliveryFeeAccountCode,
    required this.deliveryFeeAmountText,
    required this.partnerCommissionEnabled,
    required this.partnerCommissionAccountCode,
    required this.commissionPctText,
    required this.commissionAmountText,
    required this.securityDepositEnabled,
    required this.securityDepositAccountCode,
    required this.securityDepositAmountText,
    required this.fromAccountCode,
    required this.toAccountCode,
    required this.fromAmountText,
    required this.toAmountText,
    required this.labelText,
    required this.adjustmentIsPositive,
    required this.adjustmentReasonText,
  });

  final String opType;
  final String businessUnit;
  final String accountCode;
  final String status;
  final String amountText;
  final bool secondPayoutEnabled;
  final String secondAccountCode;
  final String secondAmountText;
  final String commentText;
  final String clientNameText;
  final String clientPhoneText;
  final String recipientText;
  final String recipientPhoneText;
  final String deliveryAddressText;
  final String deliveryNotesText;
  final DeliveryZone? selectedZone;
  final bool deliveryFeeEnabled;
  final String deliveryFeeAccountCode;
  final String deliveryFeeAmountText;
  final bool partnerCommissionEnabled;
  final String partnerCommissionAccountCode;
  final String commissionPctText;
  final String commissionAmountText;
  final bool securityDepositEnabled;
  final String securityDepositAccountCode;
  final String securityDepositAmountText;
  final String fromAccountCode;
  final String toAccountCode;
  final String fromAmountText;
  final String toAmountText;
  final String labelText;
  final bool adjustmentIsPositive;
  final String adjustmentReasonText;

  String _formatAmountInput(String raw, String currency) {
    final parsed = tryParseDecimal(raw);
    if (parsed == null) return '—';
    return formatMoney(parsed.toStringAsFixed(2), currency);
  }

  @override
  Widget build(BuildContext context) {
    final unitColor = LabelsEs.businessUnitColor(businessUnit);
    final currency = LabelsEs.accountCurrency(accountCode);

    final rows = <Widget>[
      _SummaryRow(
        label: 'Tipo',
        value: opType == 'adjustment'
            ? 'Ajuste de cuadre'
            : LabelsEs.opTypeLabel(opType),
        emphasize: true,
      ),
      _SummaryRow(
        label: 'Negocio',
        value: LabelsEs.businessUnitLabel(businessUnit),
      ),
    ];

    if (opType == 'swap') {
      final fromCur = LabelsEs.accountCurrency(fromAccountCode);
      final toCur = LabelsEs.accountCurrency(toAccountCode);
      rows.addAll([
        _SummaryRow(
          label: 'Sale de',
          value:
              '${LabelsEs.accountCodeLabel(fromAccountCode)} (-${_formatAmountInput(fromAmountText, fromCur)})',
        ),
        _SummaryRow(
          label: 'Entra en',
          value:
              '${LabelsEs.accountCodeLabel(toAccountCode)} (+${_formatAmountInput(toAmountText, toCur)})',
          emphasize: true,
        ),
        _SummaryRow(
          label: 'Estado',
          value: LabelsEs.opStatusLabel(status),
        ),
      ]);
    } else if (opType == 'adjustment') {
      final sign = adjustmentIsPositive ? '+' : '-';
      rows.addAll([
        _SummaryRow(
          label: 'Caja',
          value: LabelsEs.accountCodeLabel(accountCode),
        ),
        _SummaryRow(
          label: 'Ajuste',
          value: '$sign${_formatAmountInput(amountText, currency)}',
          emphasize: true,
        ),
        const _SummaryRow(
          label: 'Estado',
          value: 'Completada',
        ),
        if (adjustmentReasonText.trim().isNotEmpty)
          _SummaryRow(
            label: 'Motivo',
            value: adjustmentReasonText.trim(),
          ),
      ]);
    } else if (opType == 'remittance' && secondPayoutEnabled) {
      final secondCurrency = LabelsEs.accountCurrency(secondAccountCode);
      rows.addAll([
        _SummaryRow(
          label: 'Pago 1',
          value:
              '${LabelsEs.accountCodeLabel(accountCode)} · ${_formatAmountInput(amountText, currency)}',
          emphasize: true,
        ),
        _SummaryRow(
          label: 'Pago 2',
          value:
              '${LabelsEs.accountCodeLabel(secondAccountCode)} · ${_formatAmountInput(secondAmountText, secondCurrency)}',
          emphasize: true,
        ),
        _SummaryRow(
          label: 'Estado',
          value: LabelsEs.opStatusLabel(status),
        ),
      ]);
    } else {
      rows.addAll([
        _SummaryRow(
          label: 'Caja',
          value: LabelsEs.accountCodeLabel(accountCode),
        ),
        _SummaryRow(
          label: 'Monto',
          value: _formatAmountInput(amountText, currency),
          emphasize: true,
        ),
        _SummaryRow(
          label: 'Estado',
          value: LabelsEs.opStatusLabel(status),
        ),
      ]);
    }

    if (opType == 'remittance') {
      if (clientNameText.trim().isNotEmpty) {
        final phonePart = clientPhoneText.trim().isNotEmpty
            ? ' · ${clientPhoneText.trim()}'
            : '';
        rows.add(
          _SummaryRow(
            label: 'Emisor',
            value: '${clientNameText.trim()}$phonePart',
          ),
        );
      }
      if (selectedZone != null) {
        rows.add(
          _SummaryRow(
            label: 'Municipio',
            value: selectedZone!.municipality,
          ),
        );
      }
      if (recipientText.trim().isNotEmpty) {
        final phonePart = recipientPhoneText.trim().isNotEmpty
            ? ' · ${recipientPhoneText.trim()}'
            : '';
        rows.add(
          _SummaryRow(
            label: 'Destinatario',
            value: '${recipientText.trim()}$phonePart',
          ),
        );
      }
      if (deliveryAddressText.trim().isNotEmpty) {
        rows.add(
          _SummaryRow(
            label: 'Dirección',
            value: deliveryAddressText.trim(),
          ),
        );
      }
      if (deliveryNotesText.trim().isNotEmpty) {
        rows.add(
          _SummaryRow(
            label: 'Nota entrega',
            value: deliveryNotesText.trim(),
          ),
        );
      }
      if (deliveryFeeEnabled) {
        final feeCur = LabelsEs.accountCurrency(deliveryFeeAccountCode);
        rows.add(
          _SummaryRow(
            label: 'Mensajería',
            value:
                '${_formatAmountInput(deliveryFeeAmountText, feeCur)} (${LabelsEs.accountCodeLabel(deliveryFeeAccountCode)})',
          ),
        );
      }
    }

    if ((opType == 'generic_income' || opType == 'generic_expense') &&
        labelText.trim().isNotEmpty) {
      rows.add(
        _SummaryRow(
          label: 'Etiqueta',
          value: labelText.trim(),
        ),
      );
    }

    if (commentText.trim().isNotEmpty) {
      rows.add(
        _SummaryRow(
          label: 'Comentario',
          value: commentText.trim(),
        ),
      );
    }

    String? linkedTitle;
    String? linkedDetail;
    if (opType == 'moto_rental_mn' && partnerCommissionEnabled) {
      final commCur = LabelsEs.accountCurrency(partnerCommissionAccountCode);
      final pct = commissionPctText.trim();
      linkedTitle =
          'Operación vinculada: Pago ${pct.isNotEmpty ? '$pct%' : ''} Admin. de negocio';
      linkedDetail =
          '${_formatAmountInput(commissionAmountText, commCur)} desde ${LabelsEs.accountCodeLabel(partnerCommissionAccountCode)}';
    } else if (opType == 'moto_rental_foreign' && securityDepositEnabled) {
      final depCur = LabelsEs.accountCurrency(securityDepositAccountCode);
      linkedTitle = 'Operación vinculada: Depósito de Garantía';
      linkedDetail =
          '${_formatAmountInput(securityDepositAmountText, depCur)} en ${LabelsEs.accountCodeLabel(securityDepositAccountCode)} · Retenido';
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: AppTheme.cardDecoration(
        context,
        borderColor: unitColor.withAlpha(110),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.fact_check_outlined,
                size: 18,
                color: unitColor,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Revisar y confirmar',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Divider(height: 1),
          const SizedBox(height: 10),
          ...rows,
          if (linkedTitle != null && linkedDetail != null) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.primary.withAlpha(18),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.primary.withAlpha(70)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    linkedTitle,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    linkedDetail,
                    style: tabularStyle(
                      TextStyle(
                        fontSize: 12.5,
                        color: AppTheme.mutedText(context),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({
    required this.label,
    required this.value,
    this.emphasize = false,
  });

  final String label;
  final String value;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                color: AppTheme.mutedText(context),
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: tabularStyle(
                TextStyle(
                  fontSize: 13,
                  fontWeight: emphasize ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AccountChipSelector extends StatelessWidget {
  const _AccountChipSelector({
    required this.title,
    required this.accountCodes,
    required this.selectedCode,
    required this.onSelected,
    this.disabledCode,
    this.balances,
    this.showAvailableBalance = false,
  });

  final String title;
  final List<String> accountCodes;
  final String selectedCode;
  final String? disabledCode;
  final BalancesResponse? balances;
  final bool showAvailableBalance;
  final ValueChanged<String> onSelected;

  AccountBalance? _findAccount(String code) {
    if (balances == null) return null;
    for (final acc in balances!.accounts) {
      if (acc.code == code) return acc;
    }
    return null;
  }

  void _stepSelection(int delta) {
    final selectable =
        accountCodes.where((c) => c != disabledCode).toList();
    if (selectable.length <= 1) return;
    final currentIdx = selectable.indexOf(selectedCode);
    final nextIdx = currentIdx == -1
        ? 0
        : (currentIdx + delta + selectable.length) % selectable.length;
    onSelected(selectable[nextIdx]);
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accentColor(context);
    final muted = AppTheme.mutedText(context);
    final border = AppTheme.borderColor(context);
    final selectableCount =
        accountCodes.where((c) => c != disabledCode).length;
    final canStep = selectableCount > 1;
    final account = _findAccount(selectedCode);
    final availText = showAvailableBalance && account != null
        ? 'Disponible: ${formatMoney(account.availableBalance, account.currency)}'
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionLabel(title: title),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _SelectorArrowButton(
              isLeft: true,
              enabled: canStep,
              tooltip: 'Caja anterior',
              onTap: () => _stepSelection(-1),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: accent.withAlpha(22),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: accent.withAlpha(150),
                    width: 1.4,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LabelsEs.accountIcon(selectedCode),
                          size: 19,
                          color: accent,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            LabelsEs.accountCodeLabel(selectedCode),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.1,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (availText != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        availText,
                        textAlign: TextAlign.center,
                        style: tabularStyle(
                          TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: account?.hasDeficit == true
                                ? AppColors.danger
                                : muted,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            _SelectorArrowButton(
              isLeft: false,
              enabled: canStep,
              tooltip: 'Siguiente caja',
              onTap: () => _stepSelection(1),
            ),
          ],
        ),
        if (accountCodes.length > 1) ...[
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: accountCodes.map((code) {
              final isSelected = code == selectedCode;
              final isDisabled = code == disabledCode;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: isDisabled ? null : () => onSelected(code),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 4,
                  ),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    width: isSelected ? 18 : 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: isSelected
                          ? accent
                          : (isDisabled
                              ? border.withAlpha(90)
                              : border),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ],
    );
  }
}

class _SelectorArrowButton extends StatelessWidget {
  const _SelectorArrowButton({
    required this.isLeft,
    required this.enabled,
    required this.tooltip,
    required this.onTap,
  });

  final bool isLeft;
  final bool enabled;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: 40,
            height: 48,
            decoration: BoxDecoration(
              color: AppTheme.subtleSurface(context),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.borderColor(context)),
            ),
            child: Center(
              child: ChevronIcon(
                isLeft: isLeft,
                size: 22,
                color: enabled
                    ? Theme.of(context).colorScheme.onSurface
                    : AppTheme.mutedText(context).withAlpha(90),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BusinessUnitChipSelector extends StatelessWidget {
  const _BusinessUnitChipSelector({
    required this.title,
    required this.units,
    required this.selectedUnit,
    required this.onSelected,
  });

  final String title;
  final List<String> units;
  final String selectedUnit;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionLabel(title: title),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: units.map((unit) {
            final selected = unit == selectedUnit;
            final color = LabelsEs.businessUnitColor(unit);
            return ChoiceChip(
              avatar: Icon(
                LabelsEs.businessUnitIcon(unit),
                size: 16,
                color: selected ? color : null,
              ),
              label: Text(LabelsEs.businessUnitLabel(unit)),
              selected: selected,
              onSelected: (_) => onSelected(unit),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class _StatusOption {
  const _StatusOption({required this.value, required this.label});
  final String value;
  final String label;
}

class _StatusChipSelector extends StatelessWidget {
  const _StatusChipSelector({
    required this.title,
    required this.options,
    required this.selectedValue,
    required this.onSelected,
  });

  final String title;
  final List<_StatusOption> options;
  final String selectedValue;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionLabel(title: title),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: options.map((opt) {
            final selected = opt.value == selectedValue;
            final color = LabelsEs.opStatusColor(opt.value);
            return ChoiceChip(
              avatar: Icon(
                LabelsEs.opStatusIcon(opt.value),
                size: 16,
                color: selected ? color : null,
              ),
              label: Text(opt.label),
              selected: selected,
              onSelected: (_) => onSelected(opt.value),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class _SegmentedPairToggle extends StatelessWidget {
  const _SegmentedPairToggle({
    required this.label,
    required this.leftValue,
    required this.leftLabel,
    required this.leftIcon,
    required this.rightValue,
    required this.rightLabel,
    required this.rightIcon,
    required this.currentValue,
    required this.onChanged,
  });

  final String label;
  final String leftValue;
  final String leftLabel;
  final IconData leftIcon;
  final String rightValue;
  final String rightLabel;
  final IconData rightIcon;
  final String currentValue;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionLabel(title: label),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _PairTile(
                label: leftLabel,
                icon: leftIcon,
                selected: currentValue == leftValue,
                onTap: () => onChanged(leftValue),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _PairTile(
                label: rightLabel,
                icon: rightIcon,
                selected: currentValue == rightValue,
                onTap: () => onChanged(rightValue),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _PairTile extends StatelessWidget {
  const _PairTile({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.primary.withAlpha(28)
              : Theme.of(context).scaffoldBackgroundColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? AppColors.primary : AppTheme.borderColor(context),
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 18,
              color: selected ? AppColors.primary : AppTheme.mutedText(context),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AmountField extends StatelessWidget {
  const _AmountField({
    required this.controller,
    required this.label,
    required this.currency,
    this.helperText,
    this.prefixSign,
    this.requiredField = true,
    this.onChanged,
    this.validator,
  });

  final TextEditingController controller;
  final String label;
  final String currency;
  final String? helperText;
  final String? prefixSign;
  final bool requiredField;
  final ValueChanged<String>? onChanged;
  final String? Function(String?)? validator;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
      ],
      style: tabularStyle(
        const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
      ),
      onChanged: onChanged,
      decoration: InputDecoration(
        labelText: label,
        helperText: helperText,
        prefixText: prefixSign != null
            ? '$prefixSign '
            : (currency == 'USD' ? '\$ ' : null),
        suffixText: currency,
      ),
      validator: validator ??
          (requiredField
              ? (v) {
                  final parsed = tryParseDecimal(v);
                  if (parsed == null || parsed <= 0) {
                    return 'Ingresa un monto mayor a cero.';
                  }
                  return null;
                }
              : null),
    );
  }
}

class _CommentField extends StatelessWidget {
  const _CommentField({
    required this.controller,
    this.hint = 'Nota o detalle adicional (opcional)',
    this.onChanged,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      textCapitalization: TextCapitalization.sentences,
      maxLines: 2,
      minLines: 1,
      onChanged: onChanged,
      decoration: InputDecoration(
        labelText: 'Comentario (opcional)',
        hintText: hint,
        prefixIcon: const Icon(Icons.comment_outlined),
      ),
    );
  }
}

class _SwitchSectionCard extends StatelessWidget {
  const _SwitchSectionCard({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.child,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: AppTheme.cardDecoration(
        context,
        borderColor: value ? AppColors.primary.withAlpha(110) : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppTheme.mutedText(context),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Switch(
                value: value,
                onChanged: onChanged,
              ),
            ],
          ),
          if (child != null) ...[
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 12),
            child!,
          ],
        ],
      ),
    );
  }
}

class _SwapLivePreviewCard extends StatelessWidget {
  const _SwapLivePreviewCard({
    required this.fromCurrency,
    required this.toCurrency,
    required this.fromAmount,
    required this.toAmount,
    required this.refRate,
  });

  final String fromCurrency;
  final String toCurrency;
  final double? fromAmount;
  final double? toAmount;
  final double? refRate;

  @override
  Widget build(BuildContext context) {
    final validInputs = fromAmount != null &&
        fromAmount! > 0 &&
        toAmount != null &&
        toAmount! > 0;

    if (!validInputs) {
      return _InfoNoticeCard(
        icon: Icons.currency_exchange_rounded,
        color: AppColors.treasury,
        text: refRate != null
            ? 'Precio de referencia: 1 USD = ${refRate!.toStringAsFixed(0)} CUP. Ingresa ambos montos para ver el precio de cambio.'
            : 'Ingresa ambos montos para ver el precio de cambio.',
      );
    }

    String effectiveRateText;
    if (fromCurrency == 'USD' && toCurrency == 'CUP') {
      final rate = toAmount! / fromAmount!;
      effectiveRateText = '1 USD = ${rate.toStringAsFixed(2)} CUP';
    } else if (fromCurrency == 'CUP' && toCurrency == 'USD') {
      final rate = fromAmount! / toAmount!;
      effectiveRateText = '1 USD = ${rate.toStringAsFixed(2)} CUP';
    } else {
      final ratio = toAmount! / fromAmount!;
      effectiveRateText = 'Relación 1 : ${ratio.toStringAsFixed(4)}';
    }

    final refRateText = refRate != null
        ? '1 USD = ${refRate!.toStringAsFixed(0)} CUP'
        : 'No disponible';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: AppTheme.cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Precio de referencia',
                style: TextStyle(
                  fontSize: 13,
                  color: AppTheme.mutedText(context),
                ),
              ),
              Text(
                refRateText,
                style: tabularStyle(
                  const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Precio de cambio',
                style: TextStyle(
                  fontSize: 13,
                  color: AppTheme.mutedText(context),
                ),
              ),
              Text(
                effectiveRateText,
                style: tabularStyle(
                  const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InfoNoticeCard extends StatelessWidget {
  const _InfoNoticeCard({
    required this.icon,
    required this.color,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withAlpha(20),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withAlpha(80)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(fontSize: 12.5, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.danger.withAlpha(24),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.danger.withAlpha(120)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.error_outline_rounded,
            size: 18,
            color: AppColors.danger,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                fontSize: 13,
                color: AppColors.danger,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppTheme.mutedText(context),
            ),
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }
}

/// Buscador en vivo de emisores frecuentes por nombre o número de celular.
class _ClientAgendaSearchBox extends StatefulWidget {
  const _ClientAgendaSearchBox({
    required this.clients,
    required this.selectedClient,
    required this.onSelected,
  });

  final List<ClientModel> clients;
  final ClientModel? selectedClient;
  final ValueChanged<ClientModel?> onSelected;

  @override
  State<_ClientAgendaSearchBox> createState() => _ClientAgendaSearchBoxState();
}

class _ClientAgendaSearchBoxState extends State<_ClientAgendaSearchBox> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  String _normalizePhone(String input) =>
      input.replaceAll(RegExp(r'[\s\-\(\)\+]'), '').toLowerCase();

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accentColor(context);
    final muted = AppTheme.mutedText(context);
    final trimmed = _query.trim().toLowerCase();
    final normQuery = _normalizePhone(trimmed);

    final matches = trimmed.isEmpty
        ? const <ClientModel>[]
        : widget.clients.where((c) {
            final nameHit = c.name.toLowerCase().contains(trimmed);
            final phoneRaw = (c.phone ?? '').toLowerCase();
            final phoneHit = phoneRaw.contains(trimmed) ||
                (normQuery.isNotEmpty &&
                    _normalizePhone(phoneRaw).contains(normQuery));
            return nameHit || phoneHit;
          }).take(5).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _searchCtrl,
          decoration: InputDecoration(
            labelText: 'Buscar emisor en agenda (nombre o celular)',
            hintText: 'Ej. Ana o 5355...',
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _query.isNotEmpty
                ? IconButton(
                    tooltip: 'Limpiar búsqueda',
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() => _query = '');
                    },
                    icon: const Icon(Icons.close_rounded, size: 18),
                  )
                : null,
          ),
          onChanged: (v) => setState(() => _query = v),
        ),
        if (widget.selectedClient != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: accent.withAlpha(20),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: accent.withAlpha(110)),
            ),
            child: Row(
              children: [
                ContactAvatar(
                  id: widget.selectedClient!.id,
                  hasAvatar: widget.selectedClient!.hasAvatar,
                  size: 26,
                  borderRadius: 8,
                  iconSize: 16,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.selectedClient!.phone != null &&
                            widget.selectedClient!.phone!.isNotEmpty
                        ? '${widget.selectedClient!.name} · ${widget.selectedClient!.phone}'
                        : widget.selectedClient!.name,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: accent,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                InkWell(
                  onTap: () {
                    _searchCtrl.clear();
                    setState(() => _query = '');
                    widget.onSelected(null);
                  },
                  child: Icon(Icons.close_rounded, size: 16, color: accent),
                ),
              ],
            ),
          ),
        ],
        if (trimmed.isNotEmpty) ...[
          const SizedBox(height: 6),
          if (matches.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Text(
                'Sin coincidencias en agenda. Puedes escribir los datos abajo y guardarlo.',
                style: TextStyle(fontSize: 12, color: muted),
              ),
            )
          else
            Container(
              decoration: BoxDecoration(
                color: AppTheme.subtleSurface(context),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.borderColor(context)),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < matches.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    ListTile(
                      dense: true,
                      leading: ContactAvatar(
                        id: matches[i].id,
                        hasAvatar: matches[i].hasAvatar,
                        size: 36,
                        borderRadius: 10,
                        iconSize: 18,
                      ),
                      title: Text(
                        matches[i].name,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        [
                          if (matches[i].phone != null &&
                              matches[i].phone!.isNotEmpty)
                            matches[i].phone!,
                          '${matches[i].recipients.length} destinatario(s)',
                        ].join(' · '),
                        style: TextStyle(fontSize: 12, color: muted),
                      ),
                      onTap: () {
                        _searchCtrl.clear();
                        setState(() => _query = '');
                        widget.onSelected(matches[i]);
                      },
                    ),
                  ],
                ],
              ),
            ),
        ],
      ],
    );
  }
}
