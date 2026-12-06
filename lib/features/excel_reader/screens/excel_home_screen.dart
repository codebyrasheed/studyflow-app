import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../main.dart';
import '../excel_reader_constants.dart';
import '../models/workbook_model.dart';
import '../models/excel_folder_model.dart';
import '../repositories/excel_repository.dart';
import '../services/excel_file_service.dart';
import '../widgets/excel_file_card.dart';
import '../widgets/excel_reader_theme.dart';
import 'spreadsheet_viewer_screen.dart';

/// Landing screen for Excel Reader inside Tools Hub.
///
/// Follows StudyFlow's glassmorphism design language and PDF Reader conventions:
/// search bar, primary file picker action, recently opened list, and clean
/// loading, empty, and error states.
class ExcelHomeScreen extends StatelessWidget {
  final ExcelRepository repository;

  const ExcelHomeScreen({
    super.key,
    this.repository = const ExcelRepository(),
  });

  @override
  Widget build(BuildContext context) => ExcelReaderTheme(
        child: _ExcelHomeScreenContent(repository: repository),
      );
}

class _ExcelHomeScreenContent extends StatefulWidget {
  final ExcelRepository repository;

  const _ExcelHomeScreenContent({required this.repository});

  @override
  State<_ExcelHomeScreenContent> createState() => _ExcelHomeScreenState();
}

class _ExcelHomeScreenState extends State<_ExcelHomeScreenContent> {
  final TextEditingController _searchController = TextEditingController();
  List<RecentExcelFile> _recentFiles = const [];
  List<RecentExcelFile> _discoveredFiles = const [];
  String _query = '';
  bool _loadingRecent = true;
  bool _loadingDiscovery = true;
  bool _openingFile = false;
  String? _errorMessage;
  List<ExcelFolderModel> _selectedFolders = const [];

  @override
  void initState() {
    super.initState();
    _loadRecent();
    _loadSelectedFolders();
    _refreshDiscovery();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadRecent() async {
    setState(() => _loadingRecent = true);
    final recent = await widget.repository.loadRecentFiles();
    if (!mounted) return;
    setState(() {
      _recentFiles = recent;
      _loadingRecent = false;
    });
  }

  Future<void> _loadSelectedFolders() async {
    final folders = await widget.repository.loadSelectedFolders();
    if (mounted) setState(() => _selectedFolders = folders);
  }

  Future<void> _refreshDiscovery() async {
    if (mounted) setState(() => _loadingDiscovery = true);
    try {
      final files = await widget.repository.discoverWorkbooks();
      if (!mounted) return;
      setState(() {
        _discoveredFiles = files;
        _loadingDiscovery = false;
      });
    } on ExcelReaderException catch (error) {
      if (!mounted) return;
      setState(() {
        _discoveredFiles = const [];
        _loadingDiscovery = false;
        _errorMessage ??= error.userMessage;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _discoveredFiles = const [];
        _loadingDiscovery = false;
      });
    }
  }

  Future<void> _manageFolders() async {
    lightHaptic();
    var folders = await widget.repository.loadSelectedFolders();
    if (!mounted) return;
    setState(() => _selectedFolders = folders);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          Future<void> reload() async {
            folders = await widget.repository.loadSelectedFolders();
            if (sheetContext.mounted) setSheetState(() {});
            if (mounted) setState(() => _selectedFolders = folders);
            await _refreshDiscovery();
          }

          Future<void> addFolder() async {
            if (!Platform.isAndroid) {
              ScaffoldMessenger.of(sheetContext).showSnackBar(
                const SnackBar(
                  content: Text('Folder selection is available on Android.'),
                ),
              );
              return;
            }
            try {
              final picked = await widget.repository.pickExcelFolder();
              if (picked != null) await reload();
            } catch (_) {
              if (sheetContext.mounted) {
                ScaffoldMessenger.of(sheetContext).showSnackBar(
                  const SnackBar(
                      content: Text("Couldn't keep access to that folder.")),
                );
              }
            }
          }

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
              child: Glass(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 38,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(
                          color: onSurf(sheetContext).withValues(alpha: 0.3),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                    Text('Excel folders',
                        style: TextStyle(
                          color: onSurf(sheetContext),
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        )),
                    const SizedBox(height: 6),
                    Text(
                      'Choose folders that Excel Reader can use. Android keeps access to each folder you select.',
                      style: TextStyle(
                          color: onSurf(sheetContext).withValues(alpha: 0.65),
                          height: 1.35),
                    ),
                    const SizedBox(height: 10),
                    if (folders.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text('No folders selected yet.',
                            style: TextStyle(
                                color: onSurf(sheetContext)
                                    .withValues(alpha: 0.65))),
                      )
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 250),
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: folders.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, index) {
                            final folder = folders[index];
                            return ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                folder.available
                                    ? Icons.folder_rounded
                                    : Icons.folder_off_rounded,
                                color: folder.available ? kExcelAccent : kBad,
                              ),
                              title: Text(folder.name),
                              subtitle: Text(folder.available
                                  ? 'Access saved'
                                  : 'Access unavailable · select again'),
                              trailing: IconButton(
                                tooltip: 'Remove folder',
                                icon: const Icon(Icons.close_rounded),
                                onPressed: () async {
                                  try {
                                    await widget.repository
                                        .removeSelectedFolder(folder.uri);
                                    await reload();
                                  } catch (_) {
                                    if (sheetContext.mounted) {
                                      ScaffoldMessenger.of(sheetContext)
                                          .showSnackBar(
                                        const SnackBar(
                                            content: Text(
                                                "Couldn't remove that folder.")),
                                      );
                                    }
                                  }
                                },
                              ),
                            );
                          },
                        ),
                      ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: addFolder,
                        icon: const Icon(Icons.create_new_folder_outlined),
                        label: const Text('Choose folder'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _onOpenFilePressed() async {
    lightHaptic();
    if (_openingFile) return;
    setState(() {
      _openingFile = true;
      _errorMessage = null;
    });

    try {
      final workbook = await widget.repository.pickAndOpenWorkbook();
      if (!mounted) return;
      setState(() => _openingFile = false);
      if (workbook == null) {
        // User cancelled file selection.
        return;
      }
      await _refreshRecentSilently();
      if (!mounted) return;
      await openScreen(
        context,
        SpreadsheetViewerScreen(
          title: workbook.displayTitle,
          initialWorkbook: workbook,
          repository: widget.repository,
        ),
      );
      await _refreshRecentSilently();
    } on ExcelReaderException catch (error) {
      if (!mounted) return;
      setState(() {
        _openingFile = false;
        _errorMessage = error.userMessage;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _openingFile = false;
        _errorMessage =
            'Could not open this spreadsheet. Please check that it is a valid .xlsx file.';
      });
    }
  }

  Future<void> _openRecentFile(RecentExcelFile file) async {
    lightHaptic();
    if (_openingFile) return;
    setState(() {
      _openingFile = true;
      _errorMessage = null;
    });

    try {
      final workbook = await widget.repository.openFromRecent(file);
      if (!mounted) return;
      setState(() => _openingFile = false);
      await _refreshRecentSilently();
      if (!mounted) return;
      await openScreen(
        context,
        SpreadsheetViewerScreen(
          title: workbook.displayTitle,
          initialWorkbook: workbook,
          recentFile: file,
          repository: widget.repository,
        ),
      );
      await _refreshRecentSilently();
    } on ExcelReaderException catch (error) {
      if (!mounted) return;
      setState(() => _openingFile = false);
      if (error.kind == ExcelReaderErrorKind.missingOrInaccessible) {
        await _handleMissingRecent(file, error.userMessage);
      } else {
        setState(() => _errorMessage = error.userMessage);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _openingFile = false;
        _errorMessage =
            'Could not open this spreadsheet. Please try selecting it again.';
      });
    }
  }

  Future<void> _openDiscoveredFile(RecentExcelFile file) async {
    lightHaptic();
    if (_openingFile) return;
    setState(() {
      _openingFile = true;
      _errorMessage = null;
    });
    try {
      final workbook = await widget.repository.openFromRecent(file);
      if (!mounted) return;
      setState(() => _openingFile = false);
      await _refreshRecentSilently();
      if (!mounted) return;
      await openScreen(
        context,
        SpreadsheetViewerScreen(
          title: workbook.displayTitle,
          initialWorkbook: workbook,
          recentFile: file,
          repository: widget.repository,
        ),
      );
      await _refreshRecentSilently();
      await _refreshDiscovery();
    } on ExcelReaderException catch (error) {
      if (!mounted) return;
      setState(() {
        _openingFile = false;
        _errorMessage = error.userMessage;
      });
      await _refreshDiscovery();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _openingFile = false;
        _errorMessage = 'Could not open this workbook. Please select it again.';
      });
    }
  }

  Future<void> _handleMissingRecent(
    RecentExcelFile file,
    String message,
  ) async {
    setState(() => _errorMessage = message);
    final shouldRemove = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('File unavailable'),
        content: Text(
          '"${file.fileName}" could not be accessed. It may have been moved, deleted, or its temporary access expired.\n\nWould you like to remove it from Recently Opened?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: kExcelAccent),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (shouldRemove == true) {
      await _removeRecent(file);
    }
  }

  Future<void> _removeRecent(RecentExcelFile file) async {
    await widget.repository.removeRecentFile(file.id);
    await _refreshRecentSilently();
  }

  Future<void> _refreshRecentSilently() async {
    final recent = await widget.repository.loadRecentFiles();
    if (!mounted) return;
    setState(() => _recentFiles = recent);
  }

  void _showFileInfo(RecentExcelFile file) {
    final onSurface = onSurf(context);
    Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 84,
                child: Text(
                  label,
                  style: TextStyle(color: onSurface.withValues(alpha: 0.6)),
                ),
              ),
              Expanded(child: Text(value)),
            ],
          ),
        );

    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Spreadsheet information'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              row('Name', file.fileName),
              row('Size', ExcelFileCard.formatBytes(file.sizeBytes)),
              if (file.sheetCount > 0) row('Sheets', '${file.sheetCount}'),
              if (file.modifiedMs > 0)
                row(
                  'Modified',
                  DateFormat('d MMM yyyy').format(
                    DateTime.fromMillisecondsSinceEpoch(file.modifiedMs),
                  ),
                ),
              if (file.filePath != null && file.filePath!.isNotEmpty)
                row('Location', file.filePath!),
            ],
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

  @override
  Widget build(BuildContext context) {
    final onSurface = onSurf(context);
    final query = _query.trim().toLowerCase();
    final visibleFiles = query.isEmpty
        ? _recentFiles
        : _recentFiles
            .where((item) => item.fileName.toLowerCase().contains(query))
            .toList();
    final recentKeys = {
      for (final item in _recentFiles) item.id,
      for (final item in _recentFiles)
        if (item.identifier != null) item.identifier!,
      for (final item in _recentFiles)
        if (item.filePath != null) item.filePath!,
    };
    final visibleDiscovered = _discoveredFiles
        .where((item) =>
            !recentKeys.contains(item.id) &&
            !recentKeys.contains(item.identifier) &&
            !recentKeys.contains(item.filePath) &&
            item.fileName.toLowerCase().contains(query))
        .toList();

    return screenFrame(
      context,
      Column(
        children: [
          SubHeader(
            title: 'Excel Reader',
            subtitle: _recentFiles.isEmpty
                ? 'View .xlsx spreadsheets offline'
                : '${_recentFiles.length} recent ${_recentFiles.length == 1 ? 'workbook' : 'workbooks'}${_selectedFolders.isEmpty ? '' : ' · ${_selectedFolders.length} folders'}',
            actions: [
              GlassIconBtn(
                Icons.folder_open_rounded,
                _manageFolders,
                color: kExcelAccent,
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: TextField(
              controller: _searchController,
              onChanged: (value) => setState(() => _query = value),
              decoration: deco(context, 'Search recent spreadsheets').copyWith(
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: Glass(
              radius: 22,
              padding: const EdgeInsets.all(16),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final introduction = Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: kExcelAccent.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Icon(
                          Icons.table_chart_rounded,
                          color: kExcelAccent,
                          size: 26,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Read-only .xlsx viewer',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: onSurface,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Browse device storage to inspect sheets locally.',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: onSurface.withValues(alpha: 0.62),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                  final openButton = FilledButton.icon(
                    onPressed: _openingFile ? null : _onOpenFilePressed,
                    style: FilledButton.styleFrom(
                      backgroundColor: kExcelAccent,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    icon: _openingFile
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.file_open_rounded, size: 18),
                    label:
                        Text(_openingFile ? 'Opening...' : 'Open Excel File'),
                  );

                  if (constraints.maxWidth < 360) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        introduction,
                        const SizedBox(height: 14),
                        openButton,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: introduction),
                      const SizedBox(width: 10),
                      openButton,
                    ],
                  );
                },
              ),
            ),
          ),
          if (_loadingRecent || _loadingDiscovery || _openingFile)
            const LinearProgressIndicator(
              minHeight: 2,
              color: kExcelAccent,
            ),
          if (_errorMessage != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Glass(
                radius: 18,
                padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline_rounded, color: kBad),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: TextStyle(
                          fontSize: 13,
                          color: onSurface.withValues(alpha: 0.9),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Dismiss',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => setState(() => _errorMessage = null),
                    ),
                  ],
                ),
              ),
            ),
          const SectionTitle('Recently Opened'),
          Expanded(
            child: _loadingRecent
                ? const Center(
                    child: CircularProgressIndicator(color: kExcelAccent),
                  )
                : visibleFiles.isEmpty && visibleDiscovered.isEmpty
                    ? _loadingDiscovery
                        ? const Center(
                            child: CircularProgressIndicator(
                              color: kExcelAccent,
                            ),
                          )
                        : ListView(
                            padding: const EdgeInsets.only(top: 8, bottom: 28),
                            children: [
                              EmptyCard(
                                Icons.table_chart_rounded,
                                query.isNotEmpty
                                    ? 'No workbooks match "$_query".'
                                    : 'No workbooks found yet. Choose folders to search, or open an Excel file.',
                              ),
                            ],
                          )
                    : ListView(
                        physics: const ClampingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                        padding: const EdgeInsets.only(bottom: 30),
                        children: [
                          if (_loadingDiscovery)
                            const LinearProgressIndicator(
                              minHeight: 2,
                              color: kExcelAccent,
                            ),
                          for (final item in visibleFiles)
                            ExcelFileCard(
                              key: ValueKey('recent-${item.id}'),
                              file: item,
                              onOpen: () => _openRecentFile(item),
                              onInfo: () => _showFileInfo(item),
                              onRemove: () => _removeRecent(item),
                            ),
                          if (visibleDiscovered.isNotEmpty) ...[
                            SectionTitle(
                              'Available Workbooks',
                              trailing: IconButton(
                                tooltip: 'Refresh workbooks',
                                onPressed: _loadingDiscovery
                                    ? null
                                    : _refreshDiscovery,
                                icon: const Icon(Icons.refresh_rounded),
                              ),
                            ),
                            for (final item in visibleDiscovered)
                              ExcelFileCard(
                                key: ValueKey('found-${item.id}'),
                                file: item,
                                discovered: true,
                                onOpen: () => _openDiscoveredFile(item),
                                onInfo: () => _showFileInfo(item),
                              ),
                          ],
                        ],
                      ),
          ),
        ],
      ),
    );
  }
}
