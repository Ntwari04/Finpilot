import 'package:flutter/material.dart';

/// FinPilot's colour, shape and spacing tokens. Screens take colours from the theme; only the theme and the
/// shared decorative widgets read these directly.
class AppColors {
  AppColors._();

  static const background = Color(0xFF050706);
  static const surface = Color(0xFF101512);
  static const card = Color(0xFF171E19);
  static const primary = Color(0xFF00C878);
  static const secondary = Color(0xFF168A50);
  static const mutedGreen = Color(0xFF294A36);
  static const text = Color(0xFFFFFFFF);
  static const textMuted = Color(0xFF9BA69E);
  static const error = Color(0xFFF16D70);

  static const hairline = Color(0x14FFFFFF);
  static const forestDeep = Color(0xFF0C2A18);
  static const forest = Color(0xFF1D5C33);
  static const goldLight = Color(0xFFFFE08A);
  static const gold = Color(0xFFF2B325);
  static const goldDeep = Color(0xFF8A5A06);
  static const amber = Color(0xFFF29A4B);
  static const lime = Color(0xFFB7D84B);
}

class AppRadius {
  AppRadius._();

  static const field = 16.0;
  static const card = 24.0;
  static const hero = 32.0;
}

class AppSpace {
  AppSpace._();

  static const xs = 4.0;
  static const s = 8.0;
  static const m = 12.0;
  static const l = 16.0;
  static const xl = 24.0;
}
