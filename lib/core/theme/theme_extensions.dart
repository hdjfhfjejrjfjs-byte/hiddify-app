import 'package:flutter/material.dart';

class ConnectionButtonTheme extends ThemeExtension<ConnectionButtonTheme> {
  const ConnectionButtonTheme({this.idleColor, this.connectedColor});

  final Color? idleColor;
  final Color? connectedColor;

  static const ConnectionButtonTheme light = ConnectionButtonTheme(
    idleColor: Color(0xFF3E458A),
    connectedColor: Color(0xFF2E7D32),
  );

  static const ConnectionButtonTheme dark = ConnectionButtonTheme(
    idleColor: Color(0xFF7B85D6),
    connectedColor: Color(0xFF66BB6A),
  );

  static ConnectionButtonTheme of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<ConnectionButtonTheme>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  ThemeExtension<ConnectionButtonTheme> copyWith({Color? idleColor, Color? connectedColor}) => ConnectionButtonTheme(
    idleColor: idleColor ?? this.idleColor,
    connectedColor: connectedColor ?? this.connectedColor,
  );

  @override
  ThemeExtension<ConnectionButtonTheme> lerp(covariant ThemeExtension<ConnectionButtonTheme>? other, double t) {
    if (other is! ConnectionButtonTheme) {
      return this;
    }
    return ConnectionButtonTheme(
      idleColor: Color.lerp(idleColor, other.idleColor, t),
      connectedColor: Color.lerp(connectedColor, other.connectedColor, t),
    );
  }
}

/// Shared semantic status colors tuned independently for light and dark surfaces
/// (all foreground tones maintain >= 4.5:1 contrast against their default surface).
class AppSemanticColors extends ThemeExtension<AppSemanticColors> {
  const AppSemanticColors({
    required this.success,
    required this.warning,
    required this.danger,
    required this.info,
    required this.muted,
  });

  final Color success;
  final Color warning;
  final Color danger;
  final Color info;
  final Color muted;

  static const AppSemanticColors light = AppSemanticColors(
    success: Color(0xFF2E7D32),
    warning: Color(0xFFB45309),
    danger: Color(0xFFC62828),
    info: Color(0xFF1565C0),
    muted: Color(0xFF5F6368),
  );

  static const AppSemanticColors dark = AppSemanticColors(
    success: Color(0xFF66BB6A),
    warning: Color(0xFFFFB74D),
    danger: Color(0xFFFF6E6E),
    info: Color(0xFF64B5F6),
    muted: Color(0xFF9AA0A6),
  );

  static AppSemanticColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppSemanticColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  /// Semantic color for a proxy ping delay in milliseconds.
  Color delayColor(int delay) {
    if (delay < 800) return success;
    if (delay < 1500) return warning;
    return danger;
  }

  @override
  ThemeExtension<AppSemanticColors> copyWith({
    Color? success,
    Color? warning,
    Color? danger,
    Color? info,
    Color? muted,
  }) => AppSemanticColors(
    success: success ?? this.success,
    warning: warning ?? this.warning,
    danger: danger ?? this.danger,
    info: info ?? this.info,
    muted: muted ?? this.muted,
  );

  @override
  ThemeExtension<AppSemanticColors> lerp(covariant ThemeExtension<AppSemanticColors>? other, double t) {
    if (other is! AppSemanticColors) return this;
    return AppSemanticColors(
      success: Color.lerp(success, other.success, t) ?? success,
      warning: Color.lerp(warning, other.warning, t) ?? warning,
      danger: Color.lerp(danger, other.danger, t) ?? danger,
      info: Color.lerp(info, other.info, t) ?? info,
      muted: Color.lerp(muted, other.muted, t) ?? muted,
    );
  }
}
