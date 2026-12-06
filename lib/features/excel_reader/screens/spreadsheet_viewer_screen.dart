import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../main.dart';
import '../excel_reader_constants.dart';
import '../models/spreadsheet_cell_model.dart';
import '../models/workbook_model.dart';
import '../models/worksheet_model.dart';
import '../repositories/excel_repository.dart';
import '../services/excel_file_service.dart';
import '../widgets/spreadsheet_grid.dart';
import '../widgets/spreadsheet_toolbar.dart';
import '../widgets/worksheet_tabs.dart';
import '../widgets/excel_reader_theme.dart';

/// Read-only spreadsheet viewer screen aligned with StudyFlow's PDF Reader
/// toolbar and search conventions. Excel Reader's local theme keeps this
/// screen in Light Mode independently.
class SpreadsheetViewerScreen extends StatelessWidget {
  final String title;
  final WorkbookModel? initialWorkbook;
  final RecentExcelFile? recentFile;
  final ExcelRepository repository;

  const SpreadsheetViewerScreen({
    super.key,
    required this.title,
    this.initialWorkbook,
    this.recentFile,
    this.repository = const ExcelRepository(),
  });

  @override
  Widget build(BuildContext context) => ExcelReaderTheme(
        child: _SpreadsheetViewerContent(
          title: title,
          initialWorkbook: initialWorkbook,
          recentFile: recentFile,
          repository: repository,
        ),
      );
}

class _SpreadsheetViewerContent extends StatefulWidget {
  final String title;
  final WorkbookModel? initialWorkbook;
  final RecentExcelFile? recentFile;
  final ExcelRepository repository;

  const _SpreadsheetViewerContent({
    required this.title,
    required this.initialWorkbook,
    required this.recentFile,
    required this.repository,
  });

  @override
  State<_SpreadsheetViewerContent> createState() =>
      _SpreadsheetViewerScreenState();
}

class _SpreadsheetViewerScreenState extends State<_SpreadsheetViewerContent> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ScrollController _horizontalController = ScrollController();
  final ScrollController _verticalController = ScrollController();

  final Map<int, ({double x, double y})> _sheetScrollOffsets = {};
  Timer? _searchDebounce;

  WorkbookModel? _workbook;
  int _activeSheetIndex = 0;
  double _zoom = kExcelDefaultZoom;
  bool _loading = false;
  String? _errorMessage;
  bool _searchOpen = false;
  bool _keepScreenOn = false;
  bool _showGridlines = true;
  bool _wrapText = false;

  List<CellPosition> _matches = const [];
  int _currentMatchIndex = 0;
  CellPosition? _selectedCell;
  ({
    WorksheetModel sheet,
    double zoom,
    bool wrapText,
    SpreadsheetLayoutMetrics metrics
  })? _metricsCache;

  @override
  void initState() {
    super.initState();
    _workbook = widget.initialWorkbook;
    unawaited(_loadPreferences());
    if (_workbook == null && widget.recentFile != null) {
      unawaited(_loadFromRecent(widget.recentFile!));
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    WakelockPlus.disable();
    _horizontalController.dispose();
    _verticalController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  Future<void> _loadPreferences() async {
    final prefs = await widget.repository.loadPreferences();
    if (!mounted) return;
    setState(() {
      _keepScreenOn = prefs.keepScreenOn;
      _showGridlines = prefs.showGridlines;
      _wrapText = prefs.wrapText;
    });
    if (prefs.keepScreenOn) {
      WakelockPlus.toggle(enable: true);
    }
  }

  Future<void> _loadFromRecent(RecentExcelFile recent) async {
    setState(() {
      _loading = true;
      _errorMessage = null;
    });
    try {
      final workbook = await widget.repository.openFromRecent(recent);
      if (!mounted) return;
      setState(() {
        _workbook = workbook;
        _activeSheetIndex = 0;
        _loading = false;
      });
    } on ExcelReaderException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage = error.userMessage;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage =
            'Could not open this spreadsheet. Check that the file is valid and accessible.';
      });
    }
  }

  WorksheetModel? get _activeWorksheet {
    final wb = _workbook;
    if (wb == null || wb.worksheets.isEmpty) return null;
    final idx = _activeSheetIndex.clamp(0, wb.worksheets.length - 1).toInt();
    return wb.worksheets[idx];
  }

  void _setZoom(double nextZoom) {
    final clamped = nextZoom.clamp(kExcelMinZoom, kExcelMaxZoom).toDouble();
    if ((clamped - _zoom).abs() < 0.001) return;
    final oldZoom = _zoom;
    final currentX = _safeOffset(_horizontalController);
    final currentY = _safeOffset(_verticalController);

    setState(() => _zoom = clamped);

    final ratio = clamped / oldZoom;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _jumpClamped(_horizontalController, currentX * ratio);
      _jumpClamped(_verticalController, currentY * ratio);
    });
  }

  double _safeOffset(ScrollController controller) {
    if (controller.positions.length != 1) return 0.0;
    final pos = controller.position;
    return pos.hasPixels ? pos.pixels : 0.0;
  }

  void _jumpClamped(ScrollController controller, double target) {
    if (controller.positions.length != 1) return;
    final pos = controller.position;
    if (!pos.hasContentDimensions) return;
    pos.jumpTo(target.clamp(pos.minScrollExtent, pos.maxScrollExtent));
  }

  void _toggleSearch() {
    selectionHaptic();
    _searchDebounce?.cancel();
    setState(() {
      _searchOpen = !_searchOpen;
      if (!_searchOpen) {
        _searchController.clear();
        _matches = const [];
        _currentMatchIndex = 0;
      }
    });
    if (_searchOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocusNode.requestFocus();
      });
    }
  }

  void _onSearchQueryChanged(String query) {
    _searchDebounce?.cancel();
    if (query.trim().isEmpty) {
      setState(() {
        _matches = const [];
        _currentMatchIndex = 0;
      });
      return;
    }
    _searchDebounce = Timer(
      const Duration(milliseconds: 120),
      () => _executeSearch(query, scrollToFirst: true),
    );
  }

  void _executeSearch(String rawQuery, {bool scrollToFirst = true}) {
    final sheet = _activeWorksheet;
    final query = rawQuery.trim().toLowerCase();
    if (sheet == null || query.isEmpty) {
      if (mounted) {
        setState(() {
          _matches = const [];
          _currentMatchIndex = 0;
        });
      }
      return;
    }

    final found = <CellPosition>[];
    final sortedRows = sheet.rows.keys.toList()..sort();
    for (final rowIndex in sortedRows) {
      final rowMap = sheet.rows[rowIndex]!;
      final sortedCols = rowMap.keys.toList()..sort();
      for (final colIndex in sortedCols) {
        final cell = rowMap[colIndex]!;
        if (cell.searchableText.contains(query)) {
          found.add(CellPosition(rowIndex, colIndex));
        }
      }
    }

    if (!mounted) return;
    setState(() {
      _matches = found;
      _currentMatchIndex = 0;
    });

    if (scrollToFirst && found.isNotEmpty) {
      _scrollToCell(found.first);
    }
  }

  void _stepMatch(int delta) {
    if (_matches.isEmpty) return;
    selectionHaptic();
    final nextIndex = (_currentMatchIndex + delta) % _matches.length;
    final wrapped = nextIndex < 0 ? nextIndex + _matches.length : nextIndex;
    setState(() => _currentMatchIndex = wrapped);
    _scrollToCell(_matches[wrapped]);
  }

  SpreadsheetLayoutMetrics _metricsFor(WorksheetModel sheet) {
    final cached = _metricsCache;
    if (cached != null &&
        identical(cached.sheet, sheet) &&
        (cached.zoom - _zoom).abs() < 0.0001 &&
        cached.wrapText == _wrapText) {
      return cached.metrics;
    }
    final computed = SpreadsheetLayoutMetrics.compute(
      worksheet: sheet,
      zoom: _zoom,
      wrapText: _wrapText,
    );
    _metricsCache = (
      sheet: sheet,
      zoom: _zoom,
      wrapText: _wrapText,
      metrics: computed,
    );
    return computed;
  }

  void _scrollToCell(CellPosition position) {
    final sheet = _activeWorksheet;
    if (sheet == null || sheet.isEmpty) return;

    final metrics = _metricsFor(sheet);
    if (position.column >= metrics.columnOffsets.length - 1 ||
        position.row >= metrics.rowOffsets.length - 1) {
      return;
    }

    final cellLeft = metrics.columnOffsets[position.column];
    final cellRight = metrics.columnOffsets[position.column + 1];
    final cellTop = metrics.rowOffsets[position.row];
    final cellBottom = metrics.rowOffsets[position.row + 1];
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    void revealAxis(
      ScrollController controller,
      double start,
      double end,
    ) {
      if (controller.positions.length != 1) return;
      final pos = controller.position;
      if (!pos.hasContentDimensions || !pos.hasPixels) return;
      final viewStart = pos.pixels;
      final viewEnd = viewStart + pos.viewportDimension;
      if (start >= viewStart && end <= viewEnd) return;

      final centered = (start + end) / 2 - pos.viewportDimension / 2;
      final clamped = centered.clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if (reduceMotion) {
        controller.jumpTo(clamped);
      } else {
        unawaited(
          controller.animateTo(
            clamped,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    }

    revealAxis(_horizontalController, cellLeft, cellRight);
    revealAxis(_verticalController, cellTop, cellBottom);
  }

  void _selectWorksheet(int index) {
    if (index == _activeSheetIndex) return;
    selectionHaptic();
    _searchDebounce?.cancel();

    _sheetScrollOffsets[_activeSheetIndex] = (
      x: _safeOffset(_horizontalController),
      y: _safeOffset(_verticalController),
    );

    setState(() {
      _activeSheetIndex = index;
      _selectedCell = null;
      _matches = const [];
      _currentMatchIndex = 0;
    });

    final savedOffset = _sheetScrollOffsets[index] ?? (x: 0.0, y: 0.0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _jumpClamped(_horizontalController, savedOffset.x);
      _jumpClamped(_verticalController, savedOffset.y);
      if (_searchOpen && _searchController.text.trim().isNotEmpty) {
        _executeSearch(_searchController.text, scrollToFirst: true);
      }
    });
  }

  void _persistPrefs() {
    unawaited(
      widget.repository.savePreferences(
        ExcelViewerPreferences(
          keepScreenOn: _keepScreenOn,
          showGridlines: _showGridlines,
          wrapText: _wrapText,
        ),
      ),
    );
  }

  void _showCellDetailDialog(
    CellPosition pos,
    SpreadsheetCellModel? cell,
  ) {
    final address = SpreadsheetLayoutMetrics.cellAddress(pos);
    final value = cell?.displayValue ?? '';
    final typeLabel = switch (cell?.type) {
      SpreadsheetCellType.number => 'Number',
      SpreadsheetCellType.boolean => 'Boolean',
      SpreadsheetCellType.date => 'Date / Time',
      SpreadsheetCellType.formulaCached => 'Cached formula result',
      SpreadsheetCellType.text => 'Text',
      _ => 'Empty cell',
    };

    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Cell $address · $typeLabel'),
        content: SingleChildScrollView(
          child: SelectableText(
            value.isEmpty ? 'This cell is empty.' : value,
            style: const TextStyle(fontSize: 14.5, height: 1.4),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _showViewerSettings() async {
    const panelBackground = Color(0xFFF7F9FC);
    const panelTop = Colors.white;
    const panelBorder = Color(0xFFDDE3EA);
    const primaryText = Color(0xFF1B1636);
    const secondaryText = Color(0xFF5D6470);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black26,
      builder: (modalContext) {
        final modalTheme = ExcelReaderTheme.lightTheme.copyWith(
          colorScheme: ExcelReaderTheme.lightTheme.colorScheme.copyWith(
            surface: panelBackground,
            onSurface: primaryText,
          ),
          scaffoldBackgroundColor: panelBackground,
          canvasColor: panelBackground,
          iconTheme: const IconThemeData(color: kExcelAccent),
        );
        return Theme(
          data: modalTheme,
          child: StatefulBuilder(
            builder: (ctx, setModalState) {
              Widget settingRow({
                required IconData icon,
                required String label,
                required bool value,
                required ValueChanged<bool> onChanged,
              }) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 30,
                        height: 42,
                        child: Icon(icon, color: kExcelAccent, size: 22),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          label,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: primaryText,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Switch(
                        value: value,
                        activeTrackColor: kExcelAccent.withValues(alpha: 0.78),
                        onChanged: onChanged,
                      ),
                    ],
                  ),
                );
              }

              return SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(30),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [panelTop, panelBackground],
                          ),
                          borderRadius: BorderRadius.circular(30),
                          border: Border.all(color: panelBorder, width: 1),
                        ),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Spreadsheet settings',
                                style: TextStyle(
                                  fontSize: 21,
                                  fontWeight: FontWeight.w800,
                                  color: primaryText,
                                ),
                              ),
                              const SizedBox(height: 4),
                              const Text(
                                'Excel Reader always uses Light Mode.',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: secondaryText,
                                ),
                              ),
                              const SizedBox(height: 16),
                              settingRow(
                                icon: Icons.screen_lock_portrait_rounded,
                                label: 'Keep screen on',
                                value: _keepScreenOn,
                                onChanged: (value) {
                                  setState(() => _keepScreenOn = value);
                                  setModalState(() {});
                                  WakelockPlus.toggle(enable: value);
                                  _persistPrefs();
                                },
                              ),
                              Divider(
                                color: panelBorder,
                                height: 1,
                              ),
                              settingRow(
                                icon: Icons.grid_on_rounded,
                                label: 'Show gridlines',
                                value: _showGridlines,
                                onChanged: (value) {
                                  setState(() => _showGridlines = value);
                                  setModalState(() {});
                                  _persistPrefs();
                                },
                              ),
                              Divider(
                                color: panelBorder,
                                height: 1,
                              ),
                              settingRow(
                                icon: Icons.wrap_text_rounded,
                                label: 'Wrap cell text',
                                value: _wrapText,
                                onChanged: (value) {
                                  setState(() => _wrapText = value);
                                  setModalState(() {});
                                  _persistPrefs();
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDarkMode = theme.brightness == Brightness.dark;
    final bodyBg = isDarkMode ? const Color(0xFF0E0D1D) : Colors.white;
    final barBg =
        isDarkMode ? const Color(0xFF121024) : const Color(0xFFF6F7FB);
    final fg = isDarkMode ? const Color(0xFFF7F5FF) : const Color(0xFF1B1636);
    final worksheet = _activeWorksheet;
    final canInteract = !_loading && _errorMessage == null && worksheet != null;

    Widget content;
    if (_loading) {
      content = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(color: kExcelAccent),
            const SizedBox(height: 14),
            Text(
              'Opening spreadsheet...',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: fg.withValues(alpha: 0.75),
              ),
            ),
          ],
        ),
      );
    } else if (_errorMessage != null) {
      content = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline_rounded, size: 42, color: kBad),
              const SizedBox(height: 12),
              Text(
                _errorMessage!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                style: FilledButton.styleFrom(backgroundColor: kExcelAccent),
                child: const Text('Go back'),
              ),
            ],
          ),
        ),
      );
    } else if (worksheet == null) {
      content = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.table_chart_outlined,
                size: 42,
                color: kExcelAccent.withValues(alpha: 0.8),
              ),
              const SizedBox(height: 12),
              Text(
                'No spreadsheet loaded',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Choose a valid .xlsx file from the Excel Reader home screen.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: fg.withValues(alpha: 0.65),
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      content = SpreadsheetGrid(
        worksheet: worksheet,
        zoom: _zoom,
        showGridlines: _showGridlines,
        wrapText: _wrapText,
        matchedCells: _matches.toSet(),
        activeMatch: _matches.isEmpty
            ? null
            : _matches[_currentMatchIndex.clamp(0, _matches.length - 1)],
        selectedCell: _selectedCell,
        horizontalController: _horizontalController,
        verticalController: _verticalController,
        onCellTap: (pos) {
          selectionHaptic();
          setState(() => _selectedCell = pos);
        },
      );
    }

    final selectedPos = _selectedCell;
    final selectedCellModel = (worksheet != null && selectedPos != null)
        ? worksheet.cellAt(selectedPos.row, selectedPos.column)
        : null;

    return Scaffold(
      backgroundColor: bodyBg,
      body: Column(
        children: [
          SpreadsheetTopBar(
            title: _workbook?.displayTitle ?? widget.title,
            searchOpen: _searchOpen,
            canInteract: canInteract,
            onBack: () => Navigator.of(context).pop(),
            onToggleSearch: _toggleSearch,
            onOpenSettings: _showViewerSettings,
          ),
          SpreadsheetSearchBar(
            visible: _searchOpen && canInteract,
            controller: _searchController,
            focusNode: _searchFocusNode,
            matchCount: _matches.length,
            currentMatchIndex: _currentMatchIndex,
            onQueryChanged: _onSearchQueryChanged,
            onSubmitted: (query) => _executeSearch(query, scrollToFirst: true),
            onPreviousMatch: () => _stepMatch(-1),
            onNextMatch: () => _stepMatch(1),
            onClearAndClose: _toggleSearch,
          ),
          Expanded(child: content),
          if (canInteract && selectedPos != null)
            _SelectedCellInspectorBar(
              position: selectedPos,
              cell: selectedCellModel,
              barBg: barBg,
              fg: fg,
              onExpand: () =>
                  _showCellDetailDialog(selectedPos, selectedCellModel),
              onClose: () => setState(() => _selectedCell = null),
            ),
          Container(
            color: barBg,
            child: SafeArea(
              top: false,
              child: Container(
                height: 54,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                color: fg.withValues(alpha: 0.05),
                child: Row(
                  children: [
                    Expanded(
                      child: WorksheetTabs(
                        worksheets: _workbook?.worksheets ?? const [],
                        activeIndex: _activeSheetIndex,
                        onSelect: _selectWorksheet,
                      ),
                    ),
                    SpreadsheetZoomControls(
                      zoom: _zoom,
                      enabled: canInteract,
                      onZoomOut: () => _setZoom(_zoom - kExcelZoomStep),
                      onZoomIn: () => _setZoom(_zoom + kExcelZoomStep),
                      onResetZoom: () => _setZoom(kExcelDefaultZoom),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SelectedCellInspectorBar extends StatelessWidget {
  final CellPosition position;
  final SpreadsheetCellModel? cell;
  final Color barBg;
  final Color fg;
  final VoidCallback onExpand;
  final VoidCallback onClose;

  const _SelectedCellInspectorBar({
    required this.position,
    required this.cell,
    required this.barBg,
    required this.fg,
    required this.onExpand,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final address = SpreadsheetLayoutMetrics.cellAddress(position);
    final value = cell?.displayValue ?? '';
    final isFormula = cell?.isFormulaResult ?? false;

    return Container(
      color: barBg,
      child: InkWell(
        onTap: onExpand,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
          decoration: BoxDecoration(
            color: fg.withValues(alpha: 0.07),
            border: Border(
              top: BorderSide(color: fg.withValues(alpha: 0.10)),
            ),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: kExcelAccent.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  isFormula ? '$address · fx' : address,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: kExcelAccent,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  value.isEmpty ? '(Empty cell)' : value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    color: value.isEmpty ? fg.withValues(alpha: 0.5) : fg,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Dismiss preview',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: fg.withValues(alpha: 0.6),
                ),
                onPressed: onClose,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
