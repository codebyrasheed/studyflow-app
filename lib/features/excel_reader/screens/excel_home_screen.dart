import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../main.dart';
import '../excel_reader_constants.dart';
import '../models/workbook_model.dart';
import '../models/excel_folder_model.dart';
import '../repositories/excel_repository.dart';
import '../services/excel_file_service.dart';
import '../widgets/excel_file_card.dart';
import 'spreadsheet_viewer_screen.dart';

const Map<String, String> _excelSortLabels = {
  'modNew': 'Last Modified — Newest First',
  'modOld': 'Last Modified — Oldest First',
  'nameAz': 'Name — A to Z',
  'nameZa': 'Name — Z to A',
  'sizeBig': 'Size — Largest First',
  'sizeSmall': 'Size — Smallest First',
};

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
  Widget build(BuildContext context) =>
      _ExcelHomeScreenContent(repository: repository);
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
  String _filter = 'all';
  String _sort = 'modNew';
  String? _errorMessage;
  List<ExcelFolderModel> _selectedFolders = const [];

  @override
  void initState() {
    super.initState();
    _loadRecent();
    _loadSort();
    _loadSelectedFolders();
    _refreshDiscovery();
  }

  Future<void> _loadSort() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() => _sort = prefs.getString(kExcelSortPrefKey) ?? 'modNew');
    } catch (_) {}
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

  Future<void> _toggleFavorite(RecentExcelFile file) async {
    final next = !file.isFavorite;
    try {
      await widget.repository.setFavorite(file, next);
    } catch (_) {
      if (mounted) {
        setState(() => _errorMessage = 'Could not save this favourite.');
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _recentFiles = [
        for (final item in _recentFiles)
          if (item.id == file.id) item.copyWith(isFavorite: next) else item,
      ];
      _discoveredFiles = [
        for (final item in _discoveredFiles)
          if (item.id == file.id || item.identifier == file.identifier)
            item.copyWith(isFavorite: next)
          else
            item,
      ];
    });
  }

  Future<void> _selectSort(String value) async {
    setState(() => _sort = value);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kExcelSortPrefKey, value);
    } catch (_) {}
  }

  Future<void> _renameWorkbook(RecentExcelFile file) async {
    final controller = TextEditingController(text: file.fileName);
    final extension = file.fileName.contains('.')
        ? file.fileName.substring(file.fileName.lastIndexOf('.'))
        : '.xlsx';
    String? error;
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          void submit() {
            final value = controller.text.trim();
            if (value.isEmpty ||
                value.startsWith('.') ||
                RegExp(r'[\\/:*?"<>|]').hasMatch(value)) {
              setDialogState(() => error = 'Enter a valid workbook name.');
              return;
            }
            if (value.contains('.') &&
                !value.toLowerCase().endsWith(extension.toLowerCase())) {
              setDialogState(
                  () => error = 'The file extension cannot be changed.');
              return;
            }
            final base = value.toLowerCase().endsWith(extension.toLowerCase())
                ? value.substring(0, value.length - extension.length)
                : value;
            if (base.trim().isEmpty) {
              setDialogState(() => error = 'Enter a valid workbook name.');
              return;
            }
            Navigator.pop(dialogContext, '$base$extension');
          }

          return AlertDialog(
            title: const Text('Rename workbook'),
            content: TextField(
              controller: controller,
              autofocus: true,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                hintText: 'Workbook name',
                helperText: 'The $extension extension will be preserved.',
                errorText: error,
              ),
              onChanged: (_) {
                if (error != null) setDialogState(() => error = null);
              },
              onSubmitted: (_) => submit(),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancel')),
              FilledButton(onPressed: submit, child: const Text('Rename')),
            ],
          );
        },
      ),
    );
    controller.dispose();
    if (name == null || name == file.fileName) return;
    try {
      final uri = await widget.repository.renameWorkbook(file, name);
      await widget.repository.updateRenamedWorkbook(file, name: name, uri: uri);
      if (!mounted) return;
      setState(() {
        _recentFiles = [
          for (final item in _recentFiles)
            if (item.id == file.id)
              item.copyWith(
                  fileName: name, filePath: uri, identifier: uri, id: uri)
            else
              item,
        ];
        _discoveredFiles = [
          for (final item in _discoveredFiles)
            if (item.id == file.id || item.identifier == file.identifier)
              item.copyWith(
                  fileName: name, filePath: uri, identifier: uri, id: uri)
            else
              item,
        ];
      });
      await _refreshDiscovery();
      await _refreshRecentSilently();
    } on ExcelReaderException catch (e) {
      if (mounted) setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted)
        setState(() => _errorMessage = 'Could not rename this workbook.');
    }
  }

  Future<void> _shareWorkbook(RecentExcelFile file) async {
    try {
      await widget.repository.shareWorkbook(file);
    } on ExcelReaderException catch (e) {
      if (mounted) setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted)
        setState(() => _errorMessage = 'Could not share this workbook.');
    }
  }

  Future<void> _deleteWorkbook(RecentExcelFile file) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete workbook?'),
        content: Text(
            'Delete "${file.fileName}" from device storage? This cannot be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kBad),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.repository.deleteWorkbook(file);
      if (!mounted) return;
      setState(() {
        _recentFiles =
            _recentFiles.where((item) => item.id != file.id).toList();
        _discoveredFiles = _discoveredFiles
            .where((item) =>
                item.id != file.id && item.identifier != file.identifier)
            .toList();
      });
      await _refreshDiscovery();
    } on ExcelReaderException catch (e) {
      if (mounted) setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted)
        setState(() => _errorMessage = 'Could not delete this workbook.');
    }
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
              row(
                  'Type',
                  file.fileName.contains('.')
                      ? file.fileName
                          .substring(file.fileName.lastIndexOf('.') + 1)
                          .toUpperCase()
                      : 'Unknown'),
              row('Size', ExcelFileCard.formatBytes(file.sizeBytes)),
              if (file.sheetCount > 0) row('Sheets', '${file.sheetCount}'),
              if (file.modifiedMs > 0)
                row(
                  'Modified',
                  DateFormat('d MMM yyyy, h:mm a').format(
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
    final allById = <String, RecentExcelFile>{
      for (final item in _discoveredFiles) item.id: item,
    };
    for (final item in _discoveredFiles) {
      final match = _recentFiles.where((recent) =>
          recent.id == item.id ||
          (item.identifier != null && recent.identifier == item.identifier) ||
          (item.filePath != null && recent.filePath == item.filePath));
      if (match.isNotEmpty) {
        final recent = match.first;
        allById[item.id] = recent.copyWith(
          id: item.id,
          filePath: item.filePath,
          identifier: item.identifier,
          sizeBytes: item.sizeBytes > 0 ? item.sizeBytes : recent.sizeBytes,
          modifiedMs: item.modifiedMs,
          isFavorite: recent.isFavorite || item.isFavorite,
        );
      }
    }
    int byName(RecentExcelFile a, RecentExcelFile b) =>
        a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase());
    int byModified(RecentExcelFile a, RecentExcelFile b,
        {required bool newest}) {
      final result = a.modifiedMs.compareTo(b.modifiedMs);
      return newest ? -result : result;
    }

    int bySize(RecentExcelFile a, RecentExcelFile b, {required bool largest}) {
      final result = a.sizeBytes.compareTo(b.sizeBytes);
      return largest ? -result : result;
    }

    List<RecentExcelFile> visibleFiles;
    if (_filter == 'recent') {
      visibleFiles = [..._recentFiles]
        ..sort((a, b) => b.lastOpenedMs.compareTo(a.lastOpenedMs));
    } else {
      visibleFiles = allById.values.toList();
      if (_filter == 'favorites') {
        visibleFiles = visibleFiles.where((item) => item.isFavorite).toList();
      }
      switch (_sort) {
        case 'modOld':
          visibleFiles.sort((a, b) => byModified(a, b, newest: false));
        case 'nameAz':
          visibleFiles.sort(byName);
        case 'nameZa':
          visibleFiles.sort((a, b) => byName(b, a));
        case 'sizeBig':
          visibleFiles.sort((a, b) => bySize(a, b, largest: true));
        case 'sizeSmall':
          visibleFiles.sort((a, b) => bySize(a, b, largest: false));
        default:
          visibleFiles.sort((a, b) => byModified(a, b, newest: true));
      }
    }
    if (query.isNotEmpty) {
      visibleFiles = visibleFiles
          .where((item) => item.fileName.toLowerCase().contains(query))
          .toList();
    }

    return screenFrame(
      context,
      Column(
        children: [
          SubHeader(
            title: 'Excel Reader',
            subtitle:
                '${allById.length} workbooks${_selectedFolders.isEmpty ? '' : ' · ${_selectedFolders.length} folders'}',
            actions: [
              GlassIconBtn(
                Icons.folder_open_rounded,
                _manageFolders,
                color: kExcelAccent,
              ),
              GlassIconBtn(Icons.refresh_rounded, _refreshDiscovery),
              PopupMenuButton<String>(
                tooltip: 'Sort',
                color: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF1B1636)
                    : Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16)),
                onSelected: _selectSort,
                itemBuilder: (_) => [
                  for (final entry in _excelSortLabels.entries)
                    PopupMenuItem(
                      value: entry.key,
                      child: Row(children: [
                        Icon(Icons.check_rounded,
                            size: 18,
                            color: _sort == entry.key
                                ? kExcelAccent
                                : Colors.transparent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            entry.value,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ]),
                    ),
                ],
                child: Glass(
                  radius: 16,
                  padding: const EdgeInsets.all(11),
                  child: Icon(Icons.sort_rounded, size: 22, color: onSurface),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: TextField(
              controller: _searchController,
              onChanged: (value) => setState(() => _query = value),
              decoration: deco(context, 'Search workbooks').copyWith(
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
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                _filterChip('All', 'all'),
                const SizedBox(width: 8),
                _filterChip('Favourites', 'favorites',
                    icon: Icons.star_rounded),
                const SizedBox(width: 8),
                _filterChip('Recently Opened', 'recent',
                    icon: Icons.history_rounded),
              ]),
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
          Expanded(
            child: (_loadingRecent || _loadingDiscovery) && allById.isEmpty
                ? const Center(
                    child: CircularProgressIndicator(color: kExcelAccent),
                  )
                : visibleFiles.isEmpty
                    ? ListView(
                        padding: const EdgeInsets.only(top: 8, bottom: 28),
                        children: [
                          EmptyCard(
                            Icons.table_chart_rounded,
                            query.isNotEmpty
                                ? 'No workbooks match "$_query".'
                                : _filter == 'favorites'
                                    ? 'No favourite workbooks yet. Tap a star to save a workbook here.'
                                    : _filter == 'recent'
                                        ? 'No workbooks have been opened yet.'
                                        : 'No workbooks found yet. Choose folders to search for spreadsheets.',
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
                              key: ValueKey('workbook-${item.id}'),
                              file: item,
                              discovered: _filter != 'recent',
                              onOpen: () =>
                                  _recentFiles.any((r) => r.id == item.id)
                                      ? _openRecentFile(item)
                                      : _openDiscoveredFile(item),
                              onInfo: () => _showFileInfo(item),
                              onRemove: _filter == 'recent'
                                  ? () => _removeRecent(item)
                                  : null,
                              onFavorite: () => _toggleFavorite(item),
                              onRename: () => _renameWorkbook(item),
                              onShare: () => _shareWorkbook(item),
                              onDelete: () => _deleteWorkbook(item),
                            ),
                        ],
                      ),
          ),
        ],
      ),
    );
  }

  Widget _filterChip(String label, String value, {IconData? icon}) =>
      ChoiceChip(
        avatar: icon == null
            ? null
            : Icon(icon, size: 18, color: const Color(0xFFFFB020)),
        label: Text(label),
        selected: _filter == value,
        selectedColor: kExcelAccent.withValues(alpha: 0.28),
        onSelected: (_) => setState(() => _filter = value),
      );
}
