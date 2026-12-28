import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../shared/widgets/ambient_background.dart';
import 'design_tokens.dart';

/// FinPilot's single dark theme: near-black surfaces, emerald accents and the Outfit typeface. Text scales with
/// the system setting and controls keep 48dp minimum touch targets (PRD accessibility requirement).
class AppTheme {
  AppTheme._();

  static const fontFamily = 'Outfit';

  static const scheme = ColorScheme(
    brightness: Brightness.dark,
    primary: AppColors.primary,
    onPrimary: Color(0xFF00190E),
    primaryContainer: AppColors.mutedGreen,
    onPrimaryContainer: AppColors.text,
    secondary: AppColors.secondary,
    onSecondary: AppColors.text,
    secondaryContainer: Color(0xFF1E2F24),
    onSecondaryContainer: Color(0xFF7CF0B8),
    tertiary: AppColors.amber,
    onTertiary: Color(0xFF241000),
    tertiaryContainer: Color(0xFF2E2414),
    onTertiaryContainer: Color(0xFFFFDDB0),
    error: AppColors.error,
    onError: Color(0xFF2A0405),
    errorContainer: Color(0xFF3A1719),
    onErrorContainer: Color(0xFFFFC9CA),
    surface: AppColors.background,
    onSurface: AppColors.text,
    onSurfaceVariant: AppColors.textMuted,
    surfaceContainerLowest: AppColors.background,
    surfaceContainerLow: AppColors.surface,
    surfaceContainer: AppColors.surface,
    surfaceContainerHigh: AppColors.card,
    surfaceContainerHighest: Color(0xFF202A23),
    outline: Color(0xFF4A5A50),
    outlineVariant: Color(0xFF253029),
    inverseSurface: Color(0xFFE6EDE8),
    onInverseSurface: AppColors.surface,
    inversePrimary: AppColors.secondary,
    shadow: Colors.black,
    scrim: Colors.black,
    surfaceTint: Colors.transparent,
  );

  static ThemeData dark() {
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: fontFamily,
    );
    final text = base.textTheme.copyWith(
      displaySmall: base.textTheme.displaySmall?.copyWith(
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
      ),
      headlineMedium: base.textTheme.headlineMedium?.copyWith(
        fontWeight: FontWeight.w700,
        letterSpacing: -0.4,
      ),
      headlineSmall: base.textTheme.headlineSmall?.copyWith(
        fontWeight: FontWeight.w700,
      ),
      titleLarge: base.textTheme.titleLarge?.copyWith(
        fontWeight: FontWeight.w700,
      ),
      titleMedium: base.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
      ),
    );

    OutlineInputBorder field(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.field),
          borderSide: BorderSide(color: color, width: width),
        );
    const pill = StadiumBorder();
    const buttonText = TextStyle(
      fontFamily: fontFamily,
      fontSize: 15,
      fontWeight: FontWeight.w700,
    );
    final rounded = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.card),
      side: const BorderSide(color: AppColors.hairline),
    );

    return base.copyWith(
      textTheme: text,
      scaffoldBackgroundColor: Colors.transparent,
      canvasColor: AppColors.surface,
      splashFactory: InkSparkle.splashFactory,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: AmbientPageTransitionsBuilder(),
          TargetPlatform.iOS: AmbientCupertinoTransitionsBuilder(),
          TargetPlatform.windows: AmbientPageTransitionsBuilder(),
          TargetPlatform.macOS: AmbientPageTransitionsBuilder(),
          TargetPlatform.linux: AmbientPageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        titleTextStyle: text.titleLarge?.copyWith(
          fontSize: 19,
          color: AppColors.text,
        ),
        systemOverlayStyle: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          statusBarBrightness: Brightness.dark,
          systemNavigationBarColor: AppColors.background,
          systemNavigationBarIconBrightness: Brightness.light,
        ),
      ),
      cardTheme: CardThemeData(
        color: AppColors.card,
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: AppSpace.xs),
        clipBehavior: Clip.antiAlias,
        shape: rounded,
      ),
      listTileTheme: const ListTileThemeData(
        iconColor: AppColors.primary,
        contentPadding: EdgeInsets.symmetric(horizontal: 18, vertical: 4),
        minVerticalPadding: 10,
        subtitleTextStyle: TextStyle(
          fontFamily: fontFamily,
          fontSize: 13,
          height: 1.35,
          color: AppColors.textMuted,
        ),
      ),
      dividerTheme: const DividerThemeData(color: AppColors.hairline),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surface,
        border: field(const Color(0xFF253029)),
        enabledBorder: field(const Color(0xFF253029)),
        focusedBorder: field(AppColors.primary, 1.5),
        errorBorder: field(AppColors.error),
        focusedErrorBorder: field(AppColors.error, 1.5),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 18,
          vertical: 18,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(54),
          shape: pill,
          textStyle: buttonText,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(54),
          shape: pill,
          foregroundColor: AppColors.text,
          side: const BorderSide(color: AppColors.mutedGreen, width: 1.4),
          textStyle: buttonText,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(shape: pill, textStyle: buttonText),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: AppColors.primary,
        foregroundColor: Color(0xFF00190E),
        elevation: 6,
        shape: pill,
        extendedTextStyle: buttonText,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: AppColors.mutedGreen,
        height: 72,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            color: states.contains(WidgetState.selected)
                ? AppColors.primary
                : AppColors.textMuted,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontFamily: fontFamily,
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: states.contains(WidgetState.selected)
                ? AppColors.text
                : AppColors.textMuted,
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.card,
        surfaceTintColor: Colors.transparent,
        shape: rounded,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.surface,
        modalBackgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadius.hero),
          ),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: AppColors.card,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.field),
          side: const BorderSide(color: AppColors.hairline),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF202A23),
        contentTextStyle: const TextStyle(
          fontFamily: fontFamily,
          color: AppColors.text,
        ),
        actionTextColor: AppColors.primary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.field),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: AppColors.surface,
        side: const BorderSide(color: AppColors.hairline),
        shape: pill,
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: AppColors.mutedGreen,
          selectedForegroundColor: AppColors.text,
          foregroundColor: AppColors.textMuted,
          side: const BorderSide(color: Color(0xFF253029)),
        ),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.primary,
        linearTrackColor: Color(0xFF243029),
        linearMinHeight: 6,
        borderRadius: BorderRadius.all(Radius.circular(8)),
      ),
    );
  }
}
