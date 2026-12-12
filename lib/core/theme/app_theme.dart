import 'package:flutter/material.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';

class AppTheme {
  AppTheme(this.mode, this.fontFamily);
  final AppThemeMode mode;
  final String fontFamily;

  static const _seedColor = Color(0xFF293CA0);

  /// `dynamic_color: ^1.7.0` leaves the newer M3 `surfaceContainer*` tones
  /// unset (falling back to `surface`), which causes filled chips/inputs/cards
  /// to disappear into the page on Android 12+. Populate them from a seeded
  /// scheme when missing.
  ColorScheme _ensureSurfaceContainers(ColorScheme scheme) {
    if (scheme.surfaceContainerHighest != scheme.surface) return scheme;
    final seeded = ColorScheme.fromSeed(seedColor: scheme.primary, brightness: scheme.brightness);
    return scheme.copyWith(
      surfaceContainerLowest: seeded.surfaceContainerLowest,
      surfaceContainerLow: seeded.surfaceContainerLow,
      surfaceContainer: seeded.surfaceContainer,
      surfaceContainerHigh: seeded.surfaceContainerHigh,
      surfaceContainerHighest: seeded.surfaceContainerHighest,
    );
  }

  ThemeData _buildTheme(ColorScheme scheme, {required bool isDark}) {
    final trueBlack = isDark && mode.trueBlack;
    final effectiveScheme = trueBlack
        ? scheme.copyWith(
            surface: Colors.black,
            surfaceContainerLowest: Colors.black,
            surfaceContainerLow: const Color(0xFF0A0A0D),
            surfaceContainer: const Color(0xFF111116),
            surfaceContainerHigh: const Color(0xFF17171D),
            surfaceContainerHighest: const Color(0xFF1F1F27),
            outlineVariant: const Color(0xFF2B2B35),
          )
        : _ensureSurfaceContainers(scheme);

    final trueBlackBorder = trueBlack ? BorderSide(color: effectiveScheme.outlineVariant) : BorderSide.none;

    return ThemeData(
      useMaterial3: true,
      colorScheme: effectiveScheme,
      adaptations: const <Adaptation<Object>>[
        _AppSwitchThemeAdaptation(),
      ],
      scaffoldBackgroundColor: trueBlack ? Colors.black : effectiveScheme.surface,
      fontFamily: fontFamily,
      appBarTheme: AppBarTheme(
        centerTitle: false,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        backgroundColor: trueBlack ? Colors.black : effectiveScheme.surface,
      ),
      navigationBarTheme: trueBlack
          ? const NavigationBarThemeData(backgroundColor: Colors.black, surfaceTintColor: Colors.transparent)
          : null,
      navigationRailTheme: trueBlack ? const NavigationRailThemeData(backgroundColor: Colors.black) : null,
      cardTheme: CardThemeData(
        shape: RoundedRectangleBorder(borderRadius: AppRadius.card, side: trueBlackBorder),
      ),
      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(borderRadius: AppRadius.dialog, side: trueBlackBorder),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: effectiveScheme.surfaceContainerLow,
        shape: const RoundedRectangleBorder(borderRadius: BottomSheetConst.borderRadius),
        showDragHandle: true,
      ),
      dividerTheme: DividerThemeData(thickness: 1, space: 1, color: effectiveScheme.outlineVariant),
      extensions: <ThemeExtension<dynamic>>{
        if (isDark) ConnectionButtonTheme.dark else ConnectionButtonTheme.light,
        if (isDark) AppSemanticColors.dark else AppSemanticColors.light,
      },
    );
  }

  ThemeData lightTheme(ColorScheme? lightColorScheme) {
    final ColorScheme scheme = lightColorScheme ?? ColorScheme.fromSeed(seedColor: _seedColor);
    return _buildTheme(scheme, isDark: false);
  }

  ThemeData darkTheme(ColorScheme? darkColorScheme) {
    final ColorScheme scheme =
        darkColorScheme ?? ColorScheme.fromSeed(seedColor: _seedColor, brightness: Brightness.dark);
    return _buildTheme(scheme, isDark: true);
  }
}

/// Keeps `Switch.adaptive` / `SwitchListTile.adaptive` aligned with the app's Material 3
/// `ColorScheme` on macOS and iOS instead of falling back to Cupertino's default neon green.
class _AppSwitchThemeAdaptation extends Adaptation<SwitchThemeData> {
  const _AppSwitchThemeAdaptation();

  @override
  SwitchThemeData adapt(ThemeData theme, SwitchThemeData defaultValue) {
    switch (theme.platform) {
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
        final scheme = theme.colorScheme;
        final isDark = theme.brightness == Brightness.dark;
        return SwitchThemeData(
          thumbColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return scheme.onPrimary;
            }
            return isDark ? scheme.onSurfaceVariant : Colors.white;
          }),
          trackColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return scheme.primary;
            }
            return scheme.surfaceContainerHighest;
          }),
          trackOutlineColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return Colors.transparent;
            }
            return scheme.outlineVariant.withValues(alpha: 0.75);
          }),
          trackOutlineWidth: const WidgetStatePropertyAll<double>(1),
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return scheme.primary.withValues(alpha: 0.24);
            }
            return Colors.transparent;
          }),
        );
      case TargetPlatform.android:
      case TargetPlatform.fuchsia:
      case TargetPlatform.linux:
      case TargetPlatform.windows:
        return defaultValue;
    }
  }
}
