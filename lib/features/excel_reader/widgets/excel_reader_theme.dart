import 'package:flutter/material.dart';

import '../excel_reader_constants.dart';

/// A local, fixed light appearance for Excel Reader.
///
/// Keeping this theme at the feature boundary lets the global StudyFlow and
/// PDF Reader themes remain independent, while leaving room for an Excel-only
/// dark theme later.
class ExcelReaderTheme extends StatelessWidget {
  final Widget child;

  const ExcelReaderTheme({super.key, required this.child});

  static const Color _text = Color(0xFF1B1636);
  static const Color _mutedText = Color(0xFF5D6470);
  static const Color _surface = Colors.white;
  static const Color _background = Color(0xFFF7F8FA);
  static const Color _border = Color(0xFFDDE3EA);

  static ThemeData get lightTheme {
    final base = ThemeData.light(useMaterial3: true);
    final scheme = ColorScheme.fromSeed(
      seedColor: kExcelAccent,
      brightness: Brightness.light,
    ).copyWith(
      primary: kExcelAccent,
      secondary: kExcelAccentSoft,
      surface: _surface,
      onSurface: _text,
    );

    return base.copyWith(
      brightness: Brightness.light,
      colorScheme: scheme,
      scaffoldBackgroundColor: _background,
      canvasColor: _surface,
      cardColor: _surface,
      dividerColor: _border,
      textTheme: base.textTheme.apply(
        bodyColor: _text,
        displayColor: _text,
      ),
      iconTheme: const IconThemeData(color: _mutedText),
      appBarTheme: const AppBarTheme(
        backgroundColor: _surface,
        foregroundColor: _text,
        surfaceTintColor: Colors.transparent,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: _surface,
        modalBackgroundColor: _surface,
        surfaceTintColor: Colors.transparent,
      ),
      dialogTheme: const DialogThemeData(
        backgroundColor: _surface,
        surfaceTintColor: Colors.transparent,
      ),
      dividerTheme: const DividerThemeData(color: _border),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: _surface,
        hintStyle: const TextStyle(color: _mutedText),
        prefixIconColor: _mutedText,
        suffixIconColor: _mutedText,
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: _border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: kExcelAccent, width: 1.5),
        ),
      ),
      snackBarTheme: const SnackBarThemeData(
        backgroundColor: _text,
        contentTextStyle: TextStyle(color: Colors.white),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Theme(
        data: lightTheme,
        child: child,
      );
}
