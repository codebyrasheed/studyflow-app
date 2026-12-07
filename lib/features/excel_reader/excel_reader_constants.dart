import 'package:flutter/material.dart';

/// Restrained Excel-inspired emerald accent used across the Excel Reader feature.
const Color kExcelAccent = Color(0xFF21A366);

/// Subtle secondary tint for active highlights and worksheet indicators.
const Color kExcelAccentSoft = Color(0xFF107C41);

/// Default minimum and maximum zoom scales for the spreadsheet viewport.
const double kExcelMinZoom = 0.6;
const double kExcelMaxZoom = 2.4;
const double kExcelDefaultZoom = 1.0;
const double kExcelZoomStep = 0.2;

/// Default cell and header sizing constants.
const double kExcelRowHeaderWidth = 52.0;
const double kExcelColumnHeaderHeight = 34.0;
const double kExcelDefaultColumnWidth = 124.0;
const double kExcelMinColumnWidth = 72.0;
const double kExcelMaxColumnWidth = 280.0;
const double kExcelDefaultRowHeight = 38.0;

/// Supported extension for Excel Reader 1.0.
const String kExcelSupportedExtension = 'xlsx';

/// SharedPreferences keys scoped strictly to Excel Reader.
const String kExcelRecentFilesPrefKey = 'excel_recent_files_v1';
const String kExcelSelectedFoldersPrefKey = 'excel_reader_selected_folders_v1';
const String kExcelFavoritesPrefKey = 'excel_reader_favorites_v1';
const String kExcelSortPrefKey = 'excel_reader_sort_v1';
const String kExcelKeepScreenOnPrefKey = 'excel_keep_screen_on_v1';
const String kExcelShowGridlinesPrefKey = 'excel_show_gridlines_v1';
const String kExcelWrapTextPrefKey = 'excel_wrap_text_v1';

/// Maximum number of recently opened entries retained locally.
const int kExcelMaxRecentFiles = 20;
