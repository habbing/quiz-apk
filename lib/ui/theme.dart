import 'package:material_ui/material_ui.dart';

/// Semantic color tokens for quiz badges, scoring feedback, and academic UI.
@immutable
class QuizSemanticColors extends ThemeExtension<QuizSemanticColors> {
  const QuizSemanticColors({
    required this.singleChoice,
    required this.onSingleChoice,
    required this.singleChoiceContainer,
    required this.multipleChoice,
    required this.onMultipleChoice,
    required this.multipleChoiceContainer,
    required this.correct,
    required this.correctContainer,
    required this.wrong,
    required this.wrongContainer,
    required this.warning,
    required this.onWarning,
    required this.warningContainer,
    required this.academicNavy,
    required this.cardBorder,
  });

  final Color singleChoice;
  final Color onSingleChoice;
  final Color singleChoiceContainer;
  final Color multipleChoice;
  final Color onMultipleChoice;
  final Color multipleChoiceContainer;
  final Color correct;
  final Color correctContainer;
  final Color wrong;
  final Color wrongContainer;
  final Color warning;
  final Color onWarning;
  final Color warningContainer;
  final Color academicNavy;
  final Color cardBorder;

  static const light = QuizSemanticColors(
    singleChoice: Color(0xFF0F766E),
    onSingleChoice: Colors.white,
    singleChoiceContainer: Color(0xFFCCFBF1),
    multipleChoice: Color(0xFF3730A3),
    onMultipleChoice: Colors.white,
    multipleChoiceContainer: Color(0xFFE0E7FF),
    correct: Color(0xFF047857),
    correctContainer: Color(0xFFD1FAE5),
    wrong: Color(0xFFC23030),
    wrongContainer: Color(0xFFFEE2E2),
    warning: Color(0xFFB45309),
    onWarning: Colors.white,
    warningContainer: Color(0xFFFEF3C7),
    academicNavy: Color(0xFF1E3A5F),
    cardBorder: Color(0xFFE6E0D8),
  );

  static const dark = QuizSemanticColors(
    singleChoice: Color(0xFF5EEAD4),
    onSingleChoice: Color(0xFF042F2E),
    singleChoiceContainer: Color(0xFF134E4A),
    multipleChoice: Color(0xFFA5B4FC),
    onMultipleChoice: Color(0xFF1E1B4B),
    multipleChoiceContainer: Color(0xFF312E81),
    correct: Color(0xFF6EE7B7),
    correctContainer: Color(0xFF064E3B),
    wrong: Color(0xFFFCA5A5),
    wrongContainer: Color(0xFF7F1D1D),
    warning: Color(0xFFFCD34D),
    onWarning: Color(0xFF2B1800),
    warningContainer: Color(0xFF78350F),
    academicNavy: Color(0xFF93C5FD),
    cardBorder: Color(0xFF3A3333),
  );

  static QuizSemanticColors of(BuildContext context) {
    return Theme.of(context).extension<QuizSemanticColors>() ?? light;
  }

  @override
  QuizSemanticColors copyWith({
    Color? singleChoice,
    Color? onSingleChoice,
    Color? singleChoiceContainer,
    Color? multipleChoice,
    Color? onMultipleChoice,
    Color? multipleChoiceContainer,
    Color? correct,
    Color? correctContainer,
    Color? wrong,
    Color? wrongContainer,
    Color? warning,
    Color? onWarning,
    Color? warningContainer,
    Color? academicNavy,
    Color? cardBorder,
  }) {
    return QuizSemanticColors(
      singleChoice: singleChoice ?? this.singleChoice,
      onSingleChoice: onSingleChoice ?? this.onSingleChoice,
      singleChoiceContainer:
          singleChoiceContainer ?? this.singleChoiceContainer,
      multipleChoice: multipleChoice ?? this.multipleChoice,
      onMultipleChoice: onMultipleChoice ?? this.onMultipleChoice,
      multipleChoiceContainer:
          multipleChoiceContainer ?? this.multipleChoiceContainer,
      correct: correct ?? this.correct,
      correctContainer: correctContainer ?? this.correctContainer,
      wrong: wrong ?? this.wrong,
      wrongContainer: wrongContainer ?? this.wrongContainer,
      warning: warning ?? this.warning,
      onWarning: onWarning ?? this.onWarning,
      warningContainer: warningContainer ?? this.warningContainer,
      academicNavy: academicNavy ?? this.academicNavy,
      cardBorder: cardBorder ?? this.cardBorder,
    );
  }

  @override
  QuizSemanticColors lerp(
    covariant ThemeExtension<QuizSemanticColors>? other,
    double t,
  ) {
    if (other is! QuizSemanticColors) return this;
    return QuizSemanticColors(
      singleChoice: Color.lerp(singleChoice, other.singleChoice, t)!,
      onSingleChoice: Color.lerp(onSingleChoice, other.onSingleChoice, t)!,
      singleChoiceContainer:
          Color.lerp(singleChoiceContainer, other.singleChoiceContainer, t)!,
      multipleChoice: Color.lerp(multipleChoice, other.multipleChoice, t)!,
      onMultipleChoice:
          Color.lerp(onMultipleChoice, other.onMultipleChoice, t)!,
      multipleChoiceContainer: Color.lerp(
        multipleChoiceContainer,
        other.multipleChoiceContainer,
        t,
      )!,
      correct: Color.lerp(correct, other.correct, t)!,
      correctContainer:
          Color.lerp(correctContainer, other.correctContainer, t)!,
      wrong: Color.lerp(wrong, other.wrong, t)!,
      wrongContainer: Color.lerp(wrongContainer, other.wrongContainer, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      onWarning: Color.lerp(onWarning, other.onWarning, t)!,
      warningContainer:
          Color.lerp(warningContainer, other.warningContainer, t)!,
      academicNavy: Color.lerp(academicNavy, other.academicNavy, t)!,
      cardBorder: Color.lerp(cardBorder, other.cardBorder, t)!,
    );
  }
}

/// Material 3 Chinese academic theme definitions for 政刷通.
class AppTheme {
  AppTheme._();

  static const Color seedColor = Color(0xFF9B1C2E);
  static const Color lightSurface = Color(0xFFFAF9F6);
  static const Color lightCard = Color(0xFFFFFFFF);
  static const Color darkSurface = Color(0xFF161313);
  static const Color darkCard = Color(0xFF211C1C);

  /// Fixed deep crimson-to-navy stops ensuring readable white text in both modes.
  static const List<Color> scoreHeroLightGradient = [
    Color(0xFF8B1D2C),
    Color(0xFF1E3A5F),
  ];
  static const List<Color> scoreHeroDarkGradient = [
    Color(0xFF6B1623),
    Color(0xFF152942),
  ];

  static ThemeData light() {
    final scheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: Brightness.light,
    ).copyWith(
      surface: lightSurface,
      surfaceContainerLowest: lightCard,
      surfaceContainerLow: const Color(0xFFF4F1EC),
      surfaceContainer: const Color(0xFFEEEAE3),
      surfaceContainerHigh: const Color(0xFFE7E1D8),
      secondary: const Color(0xFF1E3A5F),
      secondaryContainer: const Color(0xFFDCE7F5),
      onSecondaryContainer: const Color(0xFF132842),
    );
    return _buildTheme(
      scheme: scheme,
      cardColor: lightCard,
      semantics: QuizSemanticColors.light,
    );
  }

  static ThemeData dark() {
    final scheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: Brightness.dark,
    ).copyWith(
      surface: darkSurface,
      surfaceContainerLowest: const Color(0xFF120F0F),
      surfaceContainerLow: darkCard,
      surfaceContainer: const Color(0xFF272121),
      surfaceContainerHigh: const Color(0xFF312A2A),
      secondary: const Color(0xFF93C5FD),
      secondaryContainer: const Color(0xFF1E3A5F),
      onSecondaryContainer: const Color(0xFFDCEAFE),
    );
    return _buildTheme(
      scheme: scheme,
      cardColor: darkCard,
      semantics: QuizSemanticColors.dark,
    );
  }

  static ThemeData _buildTheme({
    required ColorScheme scheme,
    required Color cardColor,
    required QuizSemanticColors semantics,
  }) {
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      extensions: [semantics],
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
          letterSpacing: 0.2,
        ),
      ),
      cardTheme: CardThemeData(
        color: cardColor,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: semantics.cardBorder),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          side: BorderSide(color: scheme.outlineVariant),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: cardColor,
        elevation: 0,
        indicatorColor: scheme.primaryContainer,
        surfaceTintColor: Colors.transparent,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          );
        }),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
        side: BorderSide(color: semantics.cardBorder),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: semantics.cardBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: semantics.cardBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: cardColor,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: cardColor,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: semantics.cardBorder,
        space: 1,
        thickness: 1,
      ),
    );
  }
}

/// Formats elapsed seconds as `MM:SS` or `H:MM:SS`.
String formatElapsedDuration(int totalSeconds) {
  final safe = totalSeconds < 0 ? 0 : totalSeconds;
  final hours = safe ~/ 3600;
  final minutes = (safe % 3600) ~/ 60;
  final seconds = safe % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:$mm:$ss';
  }
  return '$mm:$ss';
}

/// Formats a score cleanly without trailing `.0` for whole numbers.
String formatScoreValue(double value) {
  if ((value - value.roundToDouble()).abs() < 0.001) {
    return value.round().toString();
  }
  return value.toStringAsFixed(1);
}

/// Formats a millisecond epoch timestamp as `YYYY-MM-DD HH:mm`.
String formatExamTimestamp(int millis) {
  if (millis <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(millis);
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  return '${dt.year}-$m-$d $hh:$mm';
}
