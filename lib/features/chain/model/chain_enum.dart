import 'package:flutter/material.dart';
import 'package:hiddify/gen/translations.g.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';

// UI helper
enum ChainType {
  extraSecurity,
  unblocker;

  String present(Translations t) => switch (this) {
    extraSecurity => t.pages.settings.chain.levels.extraSecurity.title,
    unblocker => t.pages.settings.chain.levels.unblocker.title,
  };

  /// Its colors, the main one and the one lighting its icon: extra security green, unblocker
  /// orange, both blue with a Profile hop. Adapted for light and dark surfaces.
  (Color main, Color accent) colors(ChainMode mode, {Brightness? brightness}) {
    final isDark = brightness == Brightness.dark;
    return switch (this) {
      _ when mode == ChainMode.profile =>
        isDark
            ? (const Color(0xFF42A5F5), const Color(0xFF26C6DA))
            : (const Color(0xFF1565C0), const Color(0xFF00838F)),
      extraSecurity =>
        isDark
            ? (const Color(0xFF34D399), const Color(0xFF26C6DA))
            : (const Color(0xFF2E7D32), const Color(0xFF00838F)),
      unblocker =>
        isDark
            ? (const Color(0xFFFB923C), const Color(0xFFFBBF24))
            : (const Color(0xFFC25E00), const Color(0xFFD97706)),
    };
  }

  bool isDisable(ChainStatus status) => name != status.name;
  bool isEnable(ChainStatus status) => name == status.name;

  bool isUnblocker() => this == unblocker;
  bool isNotUnblocker() => this != unblocker;
  bool isExtraSecurity() => this == extraSecurity;
  bool isNotExtraSecurity() => this != extraSecurity;
}
