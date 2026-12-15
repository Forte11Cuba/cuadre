import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'formatters.dart';
import 'kv_storage.dart';

const String _themeModeStorageKey = 'cuadre_theme_mode';

/// Gestiona y persiste el modo de tema visual ('dark' / 'light') en almacenamiento local.
class ThemeModeNotifier extends StateNotifier<ThemeMode> {
  ThemeModeNotifier([PlatformKvStorage? storage])
      : _storage = storage ?? PlatformKvStorage(),
        super(ThemeMode.dark);

  final PlatformKvStorage _storage;

  Future<void> loadSavedTheme() async {
    final saved = await _storage.read(_themeModeStorageKey);
    if (saved == 'light') {
      super.state = ThemeMode.light;
    } else if (saved == 'dark') {
      super.state = ThemeMode.dark;
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (super.state == mode) return;
    super.state = mode;
    await _storage.write(
      _themeModeStorageKey,
      mode == ThemeMode.light ? 'light' : 'dark',
    );
  }

  Future<void> toggle() async {
    await setThemeMode(
      super.state == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark,
    );
  }

  @override
  set state(ThemeMode value) {
    unawaited(setThemeMode(value));
  }
}

/// Proveedor global del tema visual (oscuro por defecto, con modo claro para sol directo).
final themeModeProvider = StateNotifierProvider<ThemeModeNotifier, ThemeMode>(
  (ref) => ThemeModeNotifier(),
);

/// Paleta Obsidian & Bone y colores semánticos del sistema de diseño.
abstract final class AppColors {
  // Tema Oscuro (Obsidian)
  static const Color darkBg = Color(0xFF09090B);
  static const Color darkSurface = Color(0xFF111114);
  static const Color darkSubtleSurface = Color(0xFF18181B);
  static const Color darkBorder = Color(0xFF27272A);
  static const Color darkText = Color(0xFFFAFAFA);
  static const Color darkTextMuted = Color(0xFFA1A1AA);

  // Tema Claro (Bone)
  static const Color lightBg = Color(0xFFF9FAFB);
  static const Color lightSurface = Color(0xFFFFFFFF);
  static const Color lightSubtleSurface = Color(0xFFF3F4F6);
  static const Color lightBorder = Color(0xFFE5E7EB);
  static const Color lightText = Color(0xFF09090B);
  static const Color lightTextMuted = Color(0xFF6B7280);

  // Semánticos (sobrios)
  static const Color income = Color(0xFF10B981);
  static const Color warning = Color(0xFFF59E0B);
  static const Color danger = Color(0xFFEF4444);

  // Negocios
  static const Color bitride = Color(0xFFF7931A);
  static const Color forteEnvios = Color(0xFF0EA5E9);
  static const Color treasury = Color(0xFF8B5CF6);
  static const Color general = Color(0xFF64748B);

  // Acento principal (Oscuro / Claro)
  static const Color primary = Color(0xFF10B981);
  static const Color primaryLight = Color(0xFF059669);
}

/// Aplica dígitos tabulares para alinear montos y columnas numéricas.
TextStyle tabularStyle([TextStyle? base]) {
  final style = base ?? const TextStyle();
  return style.copyWith(
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

/// Renderiza montos estilo neo-banco con dígitos tabulares:
/// parte entera nítida (`w700`) y decimales + moneda en tono tenue y menor escala.
class SplitAmountText extends StatelessWidget {
  const SplitAmountText({
    super.key,
    required this.amount,
    required this.currency,
    this.fontSize = 24,
    this.secondaryFontSize,
    this.mainColor,
    this.secondaryColor,
    this.fontWeight = FontWeight.w700,
    this.showPlusSign = false,
    this.textAlign = TextAlign.start,
  });

  final String amount;
  final String currency;
  final double fontSize;
  final double? secondaryFontSize;
  final Color? mainColor;
  final Color? secondaryColor;
  final FontWeight fontWeight;
  final bool showPlusSign;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final defaultMain = isDark ? AppColors.darkText : AppColors.lightText;
    final defaultSecondary = AppTheme.mutedText(context);

    final formatted = formatMoney(
      amount,
      currency,
      showPlusSign: showPlusSign,
    );

    final dotIndex = formatted.lastIndexOf('.');
    final spaceIndex = formatted.indexOf(' ');
    final splitIndex = dotIndex != -1
        ? dotIndex
        : (spaceIndex != -1 ? spaceIndex : formatted.length);

    final mainPart = formatted.substring(0, splitIndex);
    final suffixPart = formatted.substring(splitIndex);
    final resolvedSecondarySize =
        secondaryFontSize ?? (fontSize * 0.54).clamp(11.0, 17.0);

    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: mainPart,
            style: tabularStyle(
              TextStyle(
                fontSize: fontSize,
                fontWeight: fontWeight,
                letterSpacing: -0.6,
                height: 1.1,
                color: mainColor ?? defaultMain,
              ),
            ),
          ),
          if (suffixPart.isNotEmpty)
            TextSpan(
              text: suffixPart,
              style: tabularStyle(
                TextStyle(
                  fontSize: resolvedSecondarySize,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0,
                  height: 1.1,
                  color: secondaryColor ?? defaultSecondary,
                ),
              ),
            ),
        ],
      ),
      textAlign: textAlign,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      softWrap: false,
    );
  }
}

/// Helper funcional para renderizar un monto dividido estilo neo-banco.
Widget buildSplitAmountText({
  required String amount,
  required String currency,
  double fontSize = 24,
  double? secondaryFontSize,
  Color? mainColor,
  Color? secondaryColor,
  FontWeight fontWeight = FontWeight.w700,
  bool showPlusSign = false,
  TextAlign textAlign = TextAlign.start,
}) {
  return SplitAmountText(
    amount: amount,
    currency: currency,
    fontSize: fontSize,
    secondaryFontSize: secondaryFontSize,
    mainColor: mainColor,
    secondaryColor: secondaryColor,
    fontWeight: fontWeight,
    showPlusSign: showPlusSign,
    textAlign: textAlign,
  );
}

/// Tema dual Obsidian & Bone optimizado para lectura numérica de tesorería.
abstract final class AppTheme {
  static ThemeData dark() {
    const colorScheme = ColorScheme.dark(
      primary: AppColors.primary,
      onPrimary: Color(0xFF042117),
      secondary: AppColors.darkTextMuted,
      onSecondary: AppColors.darkBg,
      surface: AppColors.darkSurface,
      onSurface: AppColors.darkText,
      error: AppColors.danger,
      onError: Colors.white,
      outline: AppColors.darkBorder,
      outlineVariant: AppColors.darkBorder,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: AppColors.darkBg,
      cardColor: AppColors.darkSurface,
      dividerColor: AppColors.darkBorder,
      appBarTheme: const AppBarTheme(
        backgroundColor: AppColors.darkBg,
        foregroundColor: AppColors.darkText,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      dividerTheme: const DividerThemeData(
        color: AppColors.darkBorder,
        thickness: 1,
        space: 1,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.darkSurface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.darkBorder),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.darkSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.darkSubtleSurface,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        labelStyle: const TextStyle(color: AppColors.darkTextMuted),
        hintStyle: TextStyle(color: AppColors.darkTextMuted.withAlpha(180)),
        prefixIconColor: AppColors.darkTextMuted,
        suffixIconColor: AppColors.darkTextMuted,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.primary, width: 1.25),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.danger, width: 1),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.danger, width: 1.25),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: const Color(0xFF042117),
          elevation: 0,
          textStyle: const TextStyle(
            fontWeight: FontWeight.w600,
            letterSpacing: -0.1,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.darkText,
          side: const BorderSide(color: AppColors.darkBorder),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.darkTextMuted,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: AppColors.darkSubtleSurface,
        selectedColor: AppColors.primary.withAlpha(32),
        disabledColor: AppColors.darkSubtleSurface,
        side: const BorderSide(color: AppColors.darkBorder, width: 1),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
        labelStyle: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
          color: AppColors.darkText,
        ),
        secondaryLabelStyle: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: AppColors.primary,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AppColors.darkSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 64,
        indicatorColor: AppColors.darkSubtleSurface,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? AppColors.darkText : AppColors.darkTextMuted,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            size: 21,
            color: selected ? AppColors.primary : AppColors.darkTextMuted,
          );
        }),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: AppColors.darkSurface,
        indicatorColor: AppColors.darkSubtleSurface,
        selectedIconTheme:
            const IconThemeData(color: AppColors.primary, size: 20),
        unselectedIconTheme:
            const IconThemeData(color: AppColors.darkTextMuted, size: 20),
        selectedLabelTextStyle: const TextStyle(
          color: AppColors.darkText,
          fontWeight: FontWeight.w600,
          fontSize: 13.5,
        ),
        unselectedLabelTextStyle: const TextStyle(
          color: AppColors.darkTextMuted,
          fontWeight: FontWeight.w500,
          fontSize: 13.5,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.darkSubtleSurface,
        contentTextStyle: const TextStyle(color: AppColors.darkText),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: AppColors.darkBorder),
        ),
        behavior: SnackBarBehavior.floating,
      ),
      tabBarTheme: TabBarThemeData(
        indicatorColor: AppColors.primary,
        indicatorSize: TabBarIndicatorSize.tab,
        dividerColor: AppColors.darkBorder,
        dividerHeight: 1,
        labelColor: AppColors.darkText,
        unselectedLabelColor: AppColors.darkTextMuted,
        labelStyle: const TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelStyle: const TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
        ),
        overlayColor: const WidgetStatePropertyAll(AppColors.darkSubtleSurface),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          elevation: const WidgetStatePropertyAll(0),
          visualDensity: VisualDensity.compact,
          textStyle: const WidgetStatePropertyAll(
            TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
          side: const WidgetStatePropertyAll(
            BorderSide(color: AppColors.darkBorder, width: 1),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return AppColors.primary.withAlpha(32);
            }
            return AppColors.darkSubtleSurface;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return AppColors.primary;
            }
            return AppColors.darkTextMuted;
          }),
        ),
      ),
    );
  }

  static ThemeData light() {
    const colorScheme = ColorScheme.light(
      primary: AppColors.primaryLight,
      onPrimary: Colors.white,
      secondary: AppColors.lightTextMuted,
      onSecondary: Colors.white,
      surface: AppColors.lightSurface,
      onSurface: AppColors.lightText,
      error: AppColors.danger,
      onError: Colors.white,
      outline: AppColors.lightBorder,
      outlineVariant: AppColors.lightBorder,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: AppColors.lightBg,
      cardColor: AppColors.lightSurface,
      dividerColor: AppColors.lightBorder,
      appBarTheme: const AppBarTheme(
        backgroundColor: AppColors.lightBg,
        foregroundColor: AppColors.lightText,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      dividerTheme: const DividerThemeData(
        color: AppColors.lightBorder,
        thickness: 1,
        space: 1,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.lightSurface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.lightBorder),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.lightSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.lightSubtleSurface,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        labelStyle: const TextStyle(color: AppColors.lightTextMuted),
        hintStyle: TextStyle(color: AppColors.lightTextMuted.withAlpha(180)),
        prefixIconColor: AppColors.lightTextMuted,
        suffixIconColor: AppColors.lightTextMuted,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide:
              const BorderSide(color: AppColors.primaryLight, width: 1.25),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.danger, width: 1),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.danger, width: 1.25),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.primaryLight,
          foregroundColor: Colors.white,
          elevation: 0,
          textStyle: const TextStyle(
            fontWeight: FontWeight.w600,
            letterSpacing: -0.1,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.lightText,
          side: const BorderSide(color: AppColors.lightBorder),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.lightTextMuted,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: AppColors.lightSubtleSurface,
        selectedColor: AppColors.primaryLight.withAlpha(24),
        disabledColor: AppColors.lightSubtleSurface,
        side: const BorderSide(color: AppColors.lightBorder, width: 1),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
        labelStyle: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
          color: AppColors.lightText,
        ),
        secondaryLabelStyle: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: AppColors.primaryLight,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AppColors.lightSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 64,
        indicatorColor: AppColors.lightSubtleSurface,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? AppColors.lightText : AppColors.lightTextMuted,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            size: 21,
            color: selected ? AppColors.primaryLight : AppColors.lightTextMuted,
          );
        }),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: AppColors.lightSurface,
        indicatorColor: AppColors.lightSubtleSurface,
        selectedIconTheme:
            const IconThemeData(color: AppColors.primaryLight, size: 20),
        unselectedIconTheme:
            const IconThemeData(color: AppColors.lightTextMuted, size: 20),
        selectedLabelTextStyle: const TextStyle(
          color: AppColors.lightText,
          fontWeight: FontWeight.w600,
          fontSize: 13.5,
        ),
        unselectedLabelTextStyle: const TextStyle(
          color: AppColors.lightTextMuted,
          fontWeight: FontWeight.w500,
          fontSize: 13.5,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.lightText,
        contentTextStyle: const TextStyle(color: Colors.white),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        behavior: SnackBarBehavior.floating,
      ),
      tabBarTheme: TabBarThemeData(
        indicatorColor: AppColors.primaryLight,
        indicatorSize: TabBarIndicatorSize.tab,
        dividerColor: AppColors.lightBorder,
        dividerHeight: 1,
        labelColor: AppColors.lightText,
        unselectedLabelColor: AppColors.lightTextMuted,
        labelStyle: const TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelStyle: const TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
        ),
        overlayColor: const WidgetStatePropertyAll(AppColors.lightSubtleSurface),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          elevation: const WidgetStatePropertyAll(0),
          visualDensity: VisualDensity.compact,
          textStyle: const WidgetStatePropertyAll(
            TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
          side: const WidgetStatePropertyAll(
            BorderSide(color: AppColors.lightBorder, width: 1),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return AppColors.primaryLight.withAlpha(24);
            }
            return AppColors.lightSubtleSurface;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return AppColors.primaryLight;
            }
            return AppColors.lightTextMuted;
          }),
        ),
      ),
    );
  }

  /// Decoración estándar para tarjetas minimalistas con borde hairline 1px.
  static BoxDecoration cardDecoration(
    BuildContext context, {
    Color? borderColor,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return BoxDecoration(
      color: isDark ? AppColors.darkSurface : AppColors.lightSurface,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(
        color: borderColor ??
            (isDark ? AppColors.darkBorder : AppColors.lightBorder),
        width: 1,
      ),
    );
  }

  /// Superficie sutil para inputs, pills o contenedores secundarios.
  static Color subtleSurface(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? AppColors.darkSubtleSurface : AppColors.lightSubtleSurface;
  }

  /// Color de acento principal adaptado al brillo actual.
  static Color accentColor(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? AppColors.primary : AppColors.primaryLight;
  }

  /// Color de texto secundario adaptado al brillo actual.
  static Color mutedText(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;
  }

  /// Color de borde hairline adaptado al brillo actual.
  static Color borderColor(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? AppColors.darkBorder : AppColors.lightBorder;
  }

  /// Color semántico de ingresos adaptado para mantener contraste en modo claro.
  static Color incomeColor(BuildContext context) {
    return Theme.of(context).brightness == Brightness.dark
        ? AppColors.income
        : const Color(0xFF047857);
  }

  /// Color semántico de advertencia adaptado para mantener contraste en modo claro.
  static Color warningColor(BuildContext context) {
    return Theme.of(context).brightness == Brightness.dark
        ? AppColors.warning
        : const Color(0xFFB45309);
  }
}

/// Tarjeta placeholder minimalista con borde hairline 1px para estados de carga.
class SkeletonCard extends StatelessWidget {
  const SkeletonCard({super.key, this.height = 88});

  final double height;

  @override
  Widget build(BuildContext context) {
    final barColor = AppTheme.borderColor(context);

    return Container(
      height: height,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.subtleSurface(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: barColor, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          FractionallySizedBox(
            widthFactor: 0.42,
            child: Container(
              height: 12,
              decoration: BoxDecoration(
                color: barColor,
                borderRadius: BorderRadius.circular(6),
              ),
            ),
          ),
          const SizedBox(height: 12),
          FractionallySizedBox(
            widthFactor: 0.72,
            child: Container(
              height: 18,
              decoration: BoxDecoration(
                color: barColor,
                borderRadius: BorderRadius.circular(6),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
