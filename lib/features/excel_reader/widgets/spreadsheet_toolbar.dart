import 'package:flutter/material.dart';

import '../excel_reader_constants.dart';

/// Top viewer bar, animated search strip, and bottom zoom controls following
/// StudyFlow's PDF Reader toolbar conventions.
class SpreadsheetTopBar extends StatelessWidget {
  final String title;
  final bool searchOpen;
  final bool canInteract;
  final VoidCallback onBack;
  final VoidCallback onToggleSearch;
  final VoidCallback onOpenSettings;

  const SpreadsheetTopBar({
    super.key,
    required this.title,
    required this.searchOpen,
    required this.canInteract,
    required this.onBack,
    required this.onToggleSearch,
    required this.onOpenSettings,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final barBg = isDark ? const Color(0xFF121024) : const Color(0xFFF6F7FB);
    final fg = isDark ? const Color(0xFFF7F5FF) : const Color(0xFF1B1636);

    Widget barBtn(IconData icon, VoidCallback? onPressed,
            {required String tooltip, Color? iconColor}) =>
        IconButton(
          tooltip: tooltip,
          icon: Icon(
            icon,
            color: onPressed == null
                ? fg.withValues(alpha: 0.3)
                : (iconColor ?? fg),
          ),
          onPressed: onPressed,
        );

    return Container(
      color: barBg,
      child: SafeArea(
        bottom: false,
        child: Container(
          height: 54,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          color: fg.withValues(alpha: 0.05),
          child: Row(
            children: [
              barBtn(Icons.arrow_back_ios_new_rounded, onBack, tooltip: 'Back'),
              const SizedBox(width: 2),
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: kExcelAccent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.table_chart_rounded,
                  color: kExcelAccent,
                  size: 16,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
              ),
              barBtn(
                Icons.search_rounded,
                canInteract ? onToggleSearch : null,
                tooltip: 'Search sheet',
                iconColor: searchOpen ? kExcelAccent : fg,
              ),
              barBtn(
                Icons.tune_rounded,
                onOpenSettings,
                tooltip: 'Viewer settings',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Expandable in-sheet search strip matching PDF Reader's animated search bar.
class SpreadsheetSearchBar extends StatelessWidget {
  final bool visible;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final int matchCount;
  final int currentMatchIndex;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onPreviousMatch;
  final VoidCallback onNextMatch;
  final VoidCallback onClearAndClose;

  const SpreadsheetSearchBar({
    super.key,
    required this.visible,
    required this.controller,
    this.focusNode,
    required this.matchCount,
    required this.currentMatchIndex,
    required this.onQueryChanged,
    required this.onSubmitted,
    required this.onPreviousMatch,
    required this.onNextMatch,
    required this.onClearAndClose,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final barBg = isDark ? const Color(0xFF121024) : const Color(0xFFF6F7FB);
    final fg = isDark ? const Color(0xFFF7F5FF) : const Color(0xFF1B1636);
    final hasQuery = controller.text.trim().isNotEmpty;

    Widget barBtn(IconData icon, VoidCallback? onPressed,
            {required String tooltip}) =>
        IconButton(
          tooltip: tooltip,
          icon: Icon(
            icon,
            color: onPressed == null ? fg.withValues(alpha: 0.3) : fg,
          ),
          onPressed: onPressed,
        );

    return AnimatedSize(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: !visible
          ? const SizedBox(width: double.infinity)
          : Container(
              color: barBg,
              child: Container(
                color: fg.withValues(alpha: 0.05),
                padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: controller,
                        focusNode: focusNode,
                        autofocus: true,
                        textInputAction: TextInputAction.search,
                        style: TextStyle(color: fg, fontSize: 14.5),
                        cursorColor: kExcelAccent,
                        decoration: InputDecoration(
                          hintText: 'Search in this worksheet',
                          hintStyle:
                              TextStyle(color: fg.withValues(alpha: 0.5)),
                          border: InputBorder.none,
                          isDense: true,
                        ),
                        onChanged: onQueryChanged,
                        onSubmitted: onSubmitted,
                      ),
                    ),
                    if (hasQuery) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          matchCount == 0
                              ? 'No matches'
                              : '${currentMatchIndex + 1} / $matchCount',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: matchCount == 0
                                ? fg.withValues(alpha: 0.6)
                                : kExcelAccent,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Clear query',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          Icons.backspace_outlined,
                          size: 18,
                          color: fg.withValues(alpha: 0.65),
                        ),
                        onPressed: () {
                          controller.clear();
                          onQueryChanged('');
                        },
                      ),
                    ],
                    barBtn(
                      Icons.keyboard_arrow_up_rounded,
                      matchCount > 0 ? onPreviousMatch : null,
                      tooltip: 'Previous match',
                    ),
                    barBtn(
                      Icons.keyboard_arrow_down_rounded,
                      matchCount > 0 ? onNextMatch : null,
                      tooltip: 'Next match',
                    ),
                    barBtn(
                      Icons.close_rounded,
                      onClearAndClose,
                      tooltip: 'Close search',
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

/// Compact zoom control strip displayed inside the viewer bottom toolbar.
class SpreadsheetZoomControls extends StatelessWidget {
  final double zoom;
  final bool enabled;
  final VoidCallback onZoomOut;
  final VoidCallback onZoomIn;
  final VoidCallback onResetZoom;

  const SpreadsheetZoomControls({
    super.key,
    required this.zoom,
    required this.enabled,
    required this.onZoomOut,
    required this.onZoomIn,
    required this.onResetZoom,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final fg = isDark ? const Color(0xFFF7F5FF) : const Color(0xFF1B1636);
    final canZoomOut = enabled && zoom > kExcelMinZoom + 0.001;
    final canZoomIn = enabled && zoom < kExcelMaxZoom - 0.001;
    final isDefaultZoom = (zoom - kExcelDefaultZoom).abs() < 0.01;
    final percentText = '${(zoom * 100).round()}%';

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Zoom out',
          visualDensity: VisualDensity.compact,
          icon: Icon(
            Icons.zoom_out_rounded,
            size: 20,
            color: canZoomOut ? fg : fg.withValues(alpha: 0.3),
          ),
          onPressed: canZoomOut ? onZoomOut : null,
        ),
        Tooltip(
          message: 'Reset zoom',
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: enabled && !isDefaultZoom ? onResetZoom : null,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: isDefaultZoom
                    ? fg.withValues(alpha: 0.06)
                    : kExcelAccent.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                percentText,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: enabled
                      ? (isDefaultZoom ? fg : kExcelAccent)
                      : fg.withValues(alpha: 0.4),
                ),
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: 'Zoom in',
          visualDensity: VisualDensity.compact,
          icon: Icon(
            Icons.zoom_in_rounded,
            size: 20,
            color: canZoomIn ? fg : fg.withValues(alpha: 0.3),
          ),
          onPressed: canZoomIn ? onZoomIn : null,
        ),
      ],
    );
  }
}
