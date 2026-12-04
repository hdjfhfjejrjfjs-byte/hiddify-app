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
  /// orange, both blue with a Profile hop. Tuned to stay legible on both light and dark surfaces.
  (Color main, Color accent) colors(ChainMode mode) => switch (this) {
    _ when mode == ChainMode.profile => (const Color(0xFF1976D2), const Color(0xFF0097A7)),
    extraSecurity => (const Color(0xFF2E9E5B), const Color(0xFF0097A7)),
    unblocker => (const Color(0xFFD96B16), const Color(0xFFF59E0B)),
  };

  bool isDisable(ChainStatus status) => name != status.name;
  bool isEnable(ChainStatus status) => name == status.name;

  bool isUnblocker() => this == unblocker;
  bool isNotUnblocker() => this != unblocker;
  bool isExtraSecurity() => this == extraSecurity;
  bool isNotExtraSecurity() => this != extraSecurity;
}
