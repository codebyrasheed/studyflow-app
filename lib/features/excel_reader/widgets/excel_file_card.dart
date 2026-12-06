import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../excel_reader_constants.dart';
import '../models/workbook_model.dart';

/// Card representing a recently opened Excel workbook, matching StudyFlow's
/// translucent library card style for smooth scrolling.
class ExcelFileCard extends StatelessWidget {
  final RecentExcelFile file;
  final VoidCallback onOpen;
  final VoidCallback? onInfo;
  final VoidCallback? onRemove;
  final bool discovered;

  const ExcelFileCard({
    super.key,
    required this.file,
    required this.onOpen,
    this.onInfo,
    this.onRemove,
    this.discovered = false,
  });

  static String formatBytes(int bytes) {
    if (bytes <= 0) return 'Unknown size';
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(0)} KB';
    final mb = kb / 1024;
    if (mb < 1024) return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
    return '${(mb / 1024).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final subtitleParts = <String>[
      if (file.sizeBytes > 0) formatBytes(file.sizeBytes),
      if (file.sheetCount > 0)
        '${file.sheetCount} ${file.sheetCount == 1 ? 'sheet' : 'sheets'}',
      if (discovered && file.modifiedMs > 0)
        'Modified ${DateFormat('d MMM yyyy').format(DateTime.fromMillisecondsSinceEpoch(file.modifiedMs))}',
      if (!discovered && file.lastOpenedMs > 0)
        DateFormat('d MMM yyyy')
            .format(DateTime.fromMillisecondsSinceEpoch(file.lastOpenedMs)),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onOpen,
          child: Ink(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: isDark ? 0.08 : 0.6),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: Colors.white.withValues(alpha: isDark ? 0.14 : 0.8),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 52,
                  decoration: BoxDecoration(
                    color: kExcelAccent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.table_chart_rounded,
                    color: kExcelAccent,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        file.displayTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: onSurface,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitleParts.isEmpty
                            ? 'XLSX spreadsheet'
                            : subtitleParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                  ),
                ),
                if (onInfo != null || onRemove != null)
                  PopupMenuButton<String>(
                    tooltip: 'More options',
                    icon: Icon(
                      Icons.more_vert_rounded,
                      color: onSurface.withValues(alpha: 0.55),
                    ),
                    color: isDark ? const Color(0xFF1B1636) : Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    onSelected: (value) {
                      if (value == 'info') onInfo?.call();
                      if (value == 'remove') onRemove?.call();
                    },
                    itemBuilder: (_) => [
                      if (onInfo != null)
                        const PopupMenuItem(
                          value: 'info',
                          child: Text('Information'),
                        ),
                      if (onRemove != null)
                        const PopupMenuItem(
                          value: 'remove',
                          child: Text('Remove from recent'),
                        ),
                    ],
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Icon(
                      Icons.chevron_right_rounded,
                      color: onSurface.withValues(alpha: 0.45),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
