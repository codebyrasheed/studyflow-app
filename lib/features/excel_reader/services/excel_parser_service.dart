import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';

import '../excel_reader_constants.dart';
import '../models/spreadsheet_cell_model.dart';
import '../models/workbook_model.dart';
import '../models/worksheet_model.dart';
import 'excel_file_service.dart';

/// Offline OOXML (`.xlsx`) parser.
///
/// Built directly on `archive` and `xml` (already resolved in StudyFlow's
/// dependency graph) so it operates read-only without upgrading or conflicting
/// with `pdfrx`.
class ExcelParserService {
  const ExcelParserService();

  /// Parses [bytes] on a background isolate so large workbooks never block UI.
  Future<WorkbookModel> parseWorkbook(
    Uint8List bytes, {
    required String fileName,
    String? filePath,
    String? identifier,
  }) {
    return Isolate.run(
      () => parseWorkbookSync(
        bytes,
        fileName: fileName,
        filePath: filePath,
        identifier: identifier,
      ),
    );
  }

  /// Synchronous parser entry point, useful for isolates and direct unit tests.
  WorkbookModel parseWorkbookSync(
    Uint8List bytes, {
    required String fileName,
    String? filePath,
    String? identifier,
  }) {
    const fileService = ExcelFileService();
    fileService.validateRawBytes(bytes);

    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: false);
    } catch (_) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.invalidOrCorrupted,
        'Could not open this workbook. The .xlsx archive appears damaged.',
      );
    }

    final entries = <String, ArchiveFile>{};
    for (final file in archive.files) {
      if (!file.isFile) continue;
      final normalized = _normalizeZipPath(file.name);
      if (normalized.isNotEmpty) {
        entries[normalized.toLowerCase()] = file;
      }
    }

    if (entries.containsKey('encryptioninfo') ||
        entries.containsKey('encryptedpackage')) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.encryptedWorkbook,
        'Password-protected or encrypted Excel files are not supported.',
      );
    }

    final workbookPath = _resolveWorkbookPath(entries);
    final workbookFile = entries[workbookPath.toLowerCase()];
    if (workbookFile == null) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.invalidOrCorrupted,
        'This file does not contain a valid Excel workbook structure.',
      );
    }

    final workbookDoc = _parseXml(workbookFile, 'workbook definition');
    final workbookPr = workbookDoc.findAllElements('workbookPr').firstOrNull;
    final date1904 = _parseBoolAttr(workbookPr?.getAttribute('date1904'));

    final workbookRelsPath = _relsPathFor(workbookPath);
    final workbookRels = entries.containsKey(workbookRelsPath.toLowerCase())
        ? _parseRelationships(entries[workbookRelsPath.toLowerCase()]!)
        : <String, String>{};

    final sharedStrings = _parseSharedStrings(entries);
    final themeColors = _parseThemeColors(entries);
    final styles = _parseStyles(entries, themeColors);

    final sheetsElements = workbookDoc.findAllElements('sheet').toList();
    if (sheetsElements.isEmpty) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.emptyWorkbook,
        'This workbook contains no worksheets.',
      );
    }

    final workbookDir = _dirName(workbookPath);
    final worksheets = <WorksheetModel>[];
    for (var i = 0; i < sheetsElements.length; i++) {
      final sheetEl = sheetsElements[i];
      final rawName = sheetEl.getAttribute('name')?.trim();
      final sheetName =
          (rawName != null && rawName.isNotEmpty) ? rawName : 'Sheet ${i + 1}';

      final relId = _getRelId(sheetEl);
      final target = relId != null ? workbookRels[relId] : null;
      final resolvedSheetPath = target != null
          ? _resolveRelativePath(workbookDir, target)
          : 'xl/worksheets/sheet${i + 1}.xml';

      final sheetEntry = entries[resolvedSheetPath.toLowerCase()];
      if (sheetEntry == null) {
        worksheets.add(
          WorksheetModel(
            name: sheetName,
            rowCount: 0,
            columnCount: 0,
            rows: const {},
          ),
        );
        continue;
      }

      worksheets.add(
        _parseWorksheet(
          sheetEntry,
          sheetName: sheetName,
          sharedStrings: sharedStrings,
          styles: styles,
          date1904: date1904,
        ),
      );
    }

    if (worksheets.isEmpty) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.emptyWorkbook,
        'This workbook contains no readable worksheets.',
      );
    }

    return WorkbookModel(
      fileName: fileName,
      filePath: filePath,
      identifier: identifier,
      sizeBytes: bytes.length,
      worksheets: worksheets,
    );
  }

  String _resolveWorkbookPath(Map<String, ArchiveFile> entries) {
    final rootRels = entries['_rels/.rels'];
    if (rootRels != null) {
      try {
        final rels = _parseRelationshipsByType(rootRels);
        for (final entry in rels) {
          if (entry.type.endsWith('/officeDocument')) {
            return _normalizeZipPath(entry.target);
          }
        }
      } catch (_) {
        // Fall back to standard workbook path below.
      }
    }
    return 'xl/workbook.xml';
  }

  List<String> _parseSharedStrings(Map<String, ArchiveFile> entries) {
    final sstEntry = entries['xl/sharedstrings.xml'];
    if (sstEntry == null) return const [];
    final text = _decodeXmlText(sstEntry, 'shared strings');
    final result = <String>[];
    final buffer = StringBuffer();
    var inSi = false;
    var inRuby = false;
    var inT = false;

    try {
      for (final event in parseEvents(text, validateNesting: true)) {
        if (event is XmlStartElementEvent) {
          final name = event.localName;
          if (name == 'si') {
            buffer.clear();
            if (event.isSelfClosing) {
              result.add('');
            } else {
              inSi = true;
            }
          } else if (name == 'rPh' && !event.isSelfClosing) {
            inRuby = true;
          } else if (name == 't' && inSi && !inRuby && !event.isSelfClosing) {
            inT = true;
          }
        } else if (event is XmlTextEvent) {
          if (inT) buffer.write(event.value);
        } else if (event is XmlCDATAEvent) {
          if (inT) buffer.write(event.value);
        } else if (event is XmlEndElementEvent) {
          final name = event.localName;
          if (name == 't') {
            inT = false;
          } else if (name == 'rPh') {
            inRuby = false;
          } else if (name == 'si' && inSi) {
            result.add(buffer.toString());
            inSi = false;
          }
        }
      }
    } catch (_) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.invalidOrCorrupted,
        'Could not parse shared strings. The .xlsx file may be malformed.',
      );
    }
    return result;
  }

  List<Color> _parseThemeColors(Map<String, ArchiveFile> entries) {
    // Office default theme palette fallback (lt1, dk1, lt2, dk2, accent1..6, hlink, folHlink).
    final defaults = <Color>[
      const Color(0xFFFFFFFF),
      const Color(0xFF000000),
      const Color(0xFFEEECE1),
      const Color(0xFF1F497D),
      const Color(0xFF4F81BD),
      const Color(0xFFC0504D),
      const Color(0xFF9BBB59),
      const Color(0xFF8064A2),
      const Color(0xFF4BACC6),
      const Color(0xFFF79646),
      const Color(0xFF0000FF),
      const Color(0xFF800080),
    ];

    final themeEntry = entries['xl/theme/theme1.xml'];
    if (themeEntry == null) return defaults;

    try {
      final doc = _parseXml(themeEntry, 'theme');
      final scheme = doc.findAllElements('clrScheme').firstOrNull;
      if (scheme == null) return defaults;

      const order = [
        'lt1',
        'dk1',
        'lt2',
        'dk2',
        'accent1',
        'accent2',
        'accent3',
        'accent4',
        'accent5',
        'accent6',
        'hlink',
        'folHlink',
      ];
      final colors = List<Color>.from(defaults);
      for (var i = 0; i < order.length; i++) {
        final el = scheme.findElements(order[i]).firstOrNull;
        if (el == null) continue;
        final srgb = el.findElements('srgbClr').firstOrNull;
        final sys = el.findElements('sysClr').firstOrNull;
        final hex = srgb?.getAttribute('val') ?? sys?.getAttribute('lastClr');
        final parsed = _parseHexColor(hex);
        if (parsed != null) colors[i] = parsed;
      }
      return colors;
    } catch (_) {
      return defaults;
    }
  }

  _StylesTable _parseStyles(
    Map<String, ArchiveFile> entries,
    List<Color> themeColors,
  ) {
    final stylesEntry = entries['xl/styles.xml'];
    if (stylesEntry == null) return _StylesTable.empty;

    try {
      final doc = _parseXml(stylesEntry, 'styles');
      final customNumFmts = <int, String>{};
      final numFmtsEl = doc.findAllElements('numFmts').firstOrNull;
      if (numFmtsEl != null) {
        for (final nf in numFmtsEl.findElements('numFmt')) {
          final id = int.tryParse(nf.getAttribute('numFmtId') ?? '');
          final code = nf.getAttribute('formatCode');
          if (id != null && code != null) {
            customNumFmts[id] = code;
          }
        }
      }

      final fonts = <_FontStyle>[];
      final fontsEl = doc.findAllElements('fonts').firstOrNull;
      if (fontsEl != null) {
        for (final f in fontsEl.findElements('font')) {
          final bold = _elementBool(f.findElements('b').firstOrNull);
          final italic = _elementBool(f.findElements('i').firstOrNull);
          final szStr = f.findElements('sz').firstOrNull?.getAttribute('val');
          final fontSize = double.tryParse(szStr ?? '');
          final color = _resolveXmlColor(
            f.findElements('color').firstOrNull,
            themeColors,
          );
          fonts.add(_FontStyle(
            bold: bold,
            italic: italic,
            fontSize: fontSize,
            color: color,
          ));
        }
      }

      final fills = <Color?>[];
      final fillsEl = doc.findAllElements('fills').firstOrNull;
      if (fillsEl != null) {
        for (final fill in fillsEl.findElements('fill')) {
          final pattern = fill.findElements('patternFill').firstOrNull;
          final patternType = pattern?.getAttribute('patternType') ?? 'none';
          if (pattern == null || patternType == 'none') {
            fills.add(null);
            continue;
          }
          final fg = _resolveXmlColor(
                pattern.findElements('fgColor').firstOrNull,
                themeColors,
              ) ??
              _resolveXmlColor(
                pattern.findElements('bgColor').firstOrNull,
                themeColors,
              );
          fills.add(fg);
        }
      }

      final borders = <bool>[];
      final bordersEl = doc.findAllElements('borders').firstOrNull;
      if (bordersEl != null) {
        for (final border in bordersEl.findElements('border')) {
          bool hasEdge(String side) {
            final edge = border.findElements(side).firstOrNull;
            final style = edge?.getAttribute('style');
            return style != null && style.isNotEmpty && style != 'none';
          }

          borders.add(
            hasEdge('left') ||
                hasEdge('right') ||
                hasEdge('top') ||
                hasEdge('bottom'),
          );
        }
      }

      final cellFormats = <_CellXf>[];
      final xfsEl = doc.findAllElements('cellXfs').firstOrNull;
      if (xfsEl != null) {
        for (final xf in xfsEl.findElements('xf')) {
          final numFmtId = int.tryParse(xf.getAttribute('numFmtId') ?? '') ?? 0;
          final fontId = int.tryParse(xf.getAttribute('fontId') ?? '') ?? 0;
          final fillId = int.tryParse(xf.getAttribute('fillId') ?? '') ?? 0;
          final borderId = int.tryParse(xf.getAttribute('borderId') ?? '') ?? 0;
          final applyFont =
              _parseBoolAttr(xf.getAttribute('applyFont'), defaultValue: true);
          final applyFill =
              _parseBoolAttr(xf.getAttribute('applyFill'), defaultValue: true);
          final applyBorder = _parseBoolAttr(xf.getAttribute('applyBorder'),
              defaultValue: true);
          final alignAttr = xf
              .findElements('alignment')
              .firstOrNull
              ?.getAttribute('horizontal');
          final align = switch (alignAttr) {
            'center' || 'centerContinuous' => SpreadsheetTextAlign.center,
            'right' => SpreadsheetTextAlign.right,
            _ => null,
          };

          final font = (applyFont && fontId >= 0 && fontId < fonts.length)
              ? fonts[fontId]
              : const _FontStyle();
          final fill = (applyFill && fillId >= 0 && fillId < fills.length)
              ? fills[fillId]
              : null;
          final hasBorder =
              applyBorder && borderId >= 0 && borderId < borders.length
                  ? borders[borderId]
                  : false;

          final formatCode =
              customNumFmts[numFmtId] ?? _builtInNumFmtCodes[numFmtId];

          cellFormats.add(
            _CellXf(
              numFmtId: numFmtId,
              formatCode: formatCode,
              style: SpreadsheetCellStyle(
                bold: font.bold,
                italic: font.italic,
                fontSize: font.fontSize,
                backgroundColor: fill,
                textColor: font.color,
                horizontalAlign: align ?? SpreadsheetTextAlign.left,
                hasBorder: hasBorder,
              ),
              explicitAlignment: align,
            ),
          );
        }
      }

      return _StylesTable(cellFormats);
    } catch (_) {
      return _StylesTable.empty;
    }
  }

  WorksheetModel _parseWorksheet(
    ArchiveFile sheetEntry, {
    required String sheetName,
    required List<String> sharedStrings,
    required _StylesTable styles,
    required bool date1904,
  }) {
    final xmlText = _decodeXmlText(sheetEntry, 'worksheet "$sheetName"');

    final columnWidthsMap = <int, double>{};
    final rows = <int, Map<int, SpreadsheetCellModel>>{};
    final rowHeightsMap = <int, double>{};
    var maxRow = -1;
    var maxCol = -1;
    var sequentialRow = 0;

    var inRow = false;
    var currentRowIndex = 0;
    var sequentialCol = 0;

    var inCell = false;
    var cellRow = 0;
    var cellCol = 0;
    String? cellTypeAttr;
    var cellStyleIdx = 0;
    var hasFormula = false;
    var hasValueTag = false;
    final valueBuffer = StringBuffer();
    final inlineBuffer = StringBuffer();
    var inV = false;
    var inIs = false;
    var inIsRuby = false;
    var inIsT = false;

    void commitCell() {
      final xf = styles.at(cellStyleIdx);
      final cell = _buildParsedCell(
        row: cellRow,
        column: cellCol,
        cellTypeAttr: cellTypeAttr,
        hasFormula: hasFormula,
        valueText: hasValueTag ? valueBuffer.toString() : null,
        inlineText: inlineBuffer.isNotEmpty ? inlineBuffer.toString() : null,
        sharedStrings: sharedStrings,
        xf: xf,
        date1904: date1904,
      );
      final hasVisualStyle =
          cell.style.backgroundColor != null || cell.style.hasBorder;
      if (!cell.isEmpty || hasVisualStyle) {
        (rows[cellRow] ??= {})[cellCol] = cell;
        if (cellRow > maxRow) maxRow = cellRow;
        if (cellCol > maxCol) maxCol = cellCol;
      }
    }

    String? attrOf(XmlStartElementEvent event, String localName) {
      for (final attr in event.attributes) {
        if (attr.localName == localName) return attr.value;
      }
      return null;
    }

    try {
      for (final event in parseEvents(xmlText, validateNesting: true)) {
        if (event is XmlStartElementEvent) {
          final name = event.localName;
          if (name == 'col') {
            final min = int.tryParse(attrOf(event, 'min') ?? '');
            final max = int.tryParse(attrOf(event, 'max') ?? '');
            final width = double.tryParse(attrOf(event, 'width') ?? '');
            if (min != null && max != null && width != null && width > 0) {
              final px = (width * 7.8 + 16)
                  .clamp(kExcelMinColumnWidth, kExcelMaxColumnWidth)
                  .toDouble();
              final clampedMax = math.min(max, min + 256);
              for (var c = min - 1; c < clampedMax; c++) {
                if (c >= 0) columnWidthsMap[c] = px;
              }
            }
          } else if (name == 'row') {
            final rowNumAttr = int.tryParse(attrOf(event, 'r') ?? '');
            currentRowIndex =
                rowNumAttr != null ? rowNumAttr - 1 : sequentialRow;
            sequentialRow = currentRowIndex + 1;
            if (currentRowIndex >= 0) {
              final htAttr = double.tryParse(attrOf(event, 'ht') ?? '');
              if (htAttr != null && htAttr > 0) {
                rowHeightsMap[currentRowIndex] =
                    (htAttr * 1.45 + 10).clamp(28.0, 200.0).toDouble();
              }
            }
            if (!event.isSelfClosing) {
              inRow = true;
              sequentialCol = 0;
            }
          } else if (name == 'c' && inRow) {
            final ref = attrOf(event, 'r');
            if (ref != null && ref.isNotEmpty) {
              final parsedRef = _parseCellRef(ref);
              if (parsedRef != null) {
                cellRow = parsedRef.row;
                cellCol = parsedRef.column;
              } else {
                cellRow = currentRowIndex;
                cellCol = sequentialCol;
              }
            } else {
              cellRow = currentRowIndex;
              cellCol = sequentialCol;
            }
            sequentialCol = cellCol + 1;
            cellTypeAttr = attrOf(event, 't');
            cellStyleIdx = int.tryParse(attrOf(event, 's') ?? '') ?? 0;
            hasFormula = false;
            hasValueTag = false;
            valueBuffer.clear();
            inlineBuffer.clear();
            inV = false;
            inIs = false;
            inIsRuby = false;
            inIsT = false;

            if (cellRow >= 0 && cellCol >= 0) {
              if (event.isSelfClosing) {
                commitCell();
              } else {
                inCell = true;
              }
            }
          } else if (inCell) {
            if (name == 'f') {
              hasFormula = true;
            } else if (name == 'v' && !event.isSelfClosing) {
              hasValueTag = true;
              inV = true;
            } else if (name == 'is' && !event.isSelfClosing) {
              inIs = true;
            } else if (name == 'rPh' && inIs && !event.isSelfClosing) {
              inIsRuby = true;
            } else if (name == 't' &&
                inIs &&
                !inIsRuby &&
                !event.isSelfClosing) {
              inIsT = true;
            }
          }
        } else if (event is XmlTextEvent) {
          if (inV) {
            valueBuffer.write(event.value);
          } else if (inIsT) {
            inlineBuffer.write(event.value);
          }
        } else if (event is XmlCDATAEvent) {
          if (inV) {
            valueBuffer.write(event.value);
          } else if (inIsT) {
            inlineBuffer.write(event.value);
          }
        } else if (event is XmlEndElementEvent) {
          final name = event.localName;
          if (name == 'v') {
            inV = false;
          } else if (name == 't') {
            inIsT = false;
          } else if (name == 'rPh') {
            inIsRuby = false;
          } else if (name == 'is') {
            inIs = false;
          } else if (name == 'c' && inCell) {
            commitCell();
            inCell = false;
          } else if (name == 'row') {
            inRow = false;
          }
        }
      }
    } catch (_) {
      throw ExcelReaderException(
        ExcelReaderErrorKind.invalidOrCorrupted,
        'Could not parse worksheet "$sheetName". The .xlsx file may be malformed.',
      );
    }

    if (rows.isEmpty || maxRow < 0 || maxCol < 0) {
      return WorksheetModel(
        name: sheetName,
        rowCount: 0,
        columnCount: 0,
        rows: const {},
      );
    }

    final rowCount = maxRow + 1;
    final colCount = maxCol + 1;
    final columnWidths = List<double>.generate(
      colCount,
      (index) => columnWidthsMap[index] ?? kExcelDefaultColumnWidth,
    );
    final rowHeights = List<double>.generate(
      rowCount,
      (index) => rowHeightsMap[index] ?? kExcelDefaultRowHeight,
    );

    return WorksheetModel(
      name: sheetName,
      rowCount: rowCount,
      columnCount: colCount,
      rows: rows,
      columnWidths: columnWidths,
      rowHeights: rowHeights,
    );
  }

  SpreadsheetCellModel _buildParsedCell({
    required int row,
    required int column,
    required String? cellTypeAttr,
    required bool hasFormula,
    required String? valueText,
    required String? inlineText,
    required List<String> sharedStrings,
    required _CellXf? xf,
    required bool date1904,
  }) {
    var baseStyle = xf?.style ?? SpreadsheetCellStyle.plain;
    var type = SpreadsheetCellType.empty;
    var display = '';

    if (cellTypeAttr == 's') {
      final sstIndex = int.tryParse((valueText ?? '').trim());
      if (sstIndex != null &&
          sstIndex >= 0 &&
          sstIndex < sharedStrings.length) {
        display = sharedStrings[sstIndex];
        type = hasFormula
            ? SpreadsheetCellType.formulaCached
            : SpreadsheetCellType.text;
      }
    } else if (cellTypeAttr == 'inlineStr') {
      if (inlineText != null && inlineText.isNotEmpty) {
        display = inlineText;
        type = hasFormula
            ? SpreadsheetCellType.formulaCached
            : SpreadsheetCellType.text;
      }
    } else if (cellTypeAttr == 'str') {
      if (valueText != null && valueText.isNotEmpty) {
        display = valueText;
        type = hasFormula
            ? SpreadsheetCellType.formulaCached
            : SpreadsheetCellType.text;
      }
    } else if (cellTypeAttr == 'b') {
      if (valueText != null) {
        final trimmed = valueText.trim();
        if (trimmed == '1' || trimmed.toLowerCase() == 'true') {
          display = 'TRUE';
          type = hasFormula
              ? SpreadsheetCellType.formulaCached
              : SpreadsheetCellType.boolean;
        } else if (trimmed == '0' || trimmed.toLowerCase() == 'false') {
          display = 'FALSE';
          type = hasFormula
              ? SpreadsheetCellType.formulaCached
              : SpreadsheetCellType.boolean;
        }
        if (xf?.explicitAlignment == null) {
          baseStyle = _withAlignment(baseStyle, SpreadsheetTextAlign.center);
        }
      }
    } else if (cellTypeAttr == 'e') {
      if (valueText != null && valueText.isNotEmpty) {
        display = valueText;
        type = hasFormula
            ? SpreadsheetCellType.formulaCached
            : SpreadsheetCellType.text;
      }
    } else if (cellTypeAttr == 'd') {
      if (valueText != null && valueText.isNotEmpty) {
        final parsedDate = DateTime.tryParse(valueText.trim());
        display = parsedDate != null
            ? _formatDateTime(parsedDate, xf?.formatCode)
            : valueText;
        type = hasFormula
            ? SpreadsheetCellType.formulaCached
            : SpreadsheetCellType.date;
        if (xf?.explicitAlignment == null) {
          baseStyle = _withAlignment(baseStyle, SpreadsheetTextAlign.right);
        }
      }
    } else {
      // Numeric or cached numeric formula result (t="n" or omitted).
      if (valueText != null && valueText.trim().isNotEmpty) {
        final numeric = double.tryParse(valueText.trim());
        if (numeric != null) {
          final isDate =
              xf != null && _isDateFormat(xf.numFmtId, xf.formatCode);
          if (isDate) {
            final dt = _excelSerialToDateTime(numeric, date1904: date1904);
            display = dt != null
                ? _formatDateTime(dt, xf.formatCode)
                : _formatNumber(numeric, xf.formatCode);
            type = hasFormula
                ? SpreadsheetCellType.formulaCached
                : SpreadsheetCellType.date;
          } else {
            display = _formatNumber(numeric, xf?.formatCode);
            type = hasFormula
                ? SpreadsheetCellType.formulaCached
                : SpreadsheetCellType.number;
          }
          if (xf?.explicitAlignment == null) {
            baseStyle = _withAlignment(baseStyle, SpreadsheetTextAlign.right);
          }
        } else {
          display = valueText;
          type = hasFormula
              ? SpreadsheetCellType.formulaCached
              : SpreadsheetCellType.text;
        }
      }
    }

    return SpreadsheetCellModel(
      row: row,
      column: column,
      type: type,
      displayValue: display,
      searchableText: display.toLowerCase(),
      style: baseStyle,
      isFormulaResult: hasFormula && type != SpreadsheetCellType.empty,
    );
  }

  String _decodeXmlText(ArchiveFile file, String label) {
    final bytes = file.readBytes();
    if (bytes == null || bytes.isEmpty) {
      throw ExcelReaderException(
        ExcelReaderErrorKind.invalidOrCorrupted,
        'Workbook $label is empty or unreadable.',
      );
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  SpreadsheetCellStyle _withAlignment(
    SpreadsheetCellStyle style,
    SpreadsheetTextAlign alignment,
  ) =>
      SpreadsheetCellStyle(
        bold: style.bold,
        italic: style.italic,
        fontSize: style.fontSize,
        backgroundColor: style.backgroundColor,
        textColor: style.textColor,
        horizontalAlign: alignment,
        hasBorder: style.hasBorder,
      );

  XmlDocument _parseXml(ArchiveFile file, String label) {
    try {
      final bytes = file.readBytes();
      if (bytes == null || bytes.isEmpty) {
        throw ExcelReaderException(
          ExcelReaderErrorKind.invalidOrCorrupted,
          'Workbook $label is empty or unreadable.',
        );
      }
      final text = utf8.decode(bytes, allowMalformed: true);
      return XmlDocument.parse(text);
    } on ExcelReaderException {
      rethrow;
    } catch (_) {
      throw ExcelReaderException(
        ExcelReaderErrorKind.invalidOrCorrupted,
        'Could not parse $label. The .xlsx file may be malformed.',
      );
    }
  }

  Map<String, String> _parseRelationships(ArchiveFile file) {
    final map = <String, String>{};
    try {
      final doc = _parseXml(file, 'relationships');
      for (final rel in doc.findAllElements('Relationship')) {
        final id = rel.getAttribute('Id');
        final target = rel.getAttribute('Target');
        if (id != null && target != null) {
          map[id] = target;
        }
      }
    } catch (_) {
      // Ignore malformed optional rels and fall back to default paths.
    }
    return map;
  }

  List<_RelEntry> _parseRelationshipsByType(ArchiveFile file) {
    final doc = _parseXml(file, 'package relationships');
    final out = <_RelEntry>[];
    for (final rel in doc.findAllElements('Relationship')) {
      final type = rel.getAttribute('Type') ?? '';
      final target = rel.getAttribute('Target') ?? '';
      if (type.isNotEmpty && target.isNotEmpty) {
        out.add(_RelEntry(type: type, target: target));
      }
    }
    return out;
  }

  String? _getRelId(XmlElement element) {
    for (final attr in element.attributes) {
      if (attr.localName == 'id') return attr.value;
    }
    return null;
  }

  String _normalizeZipPath(String raw) {
    var path = raw.replaceAll('\\', '/').trim();
    while (path.startsWith('/')) {
      path = path.substring(1);
    }
    return path;
  }

  String _dirName(String path) {
    final idx = path.lastIndexOf('/');
    return idx < 0 ? '' : path.substring(0, idx);
  }

  String _relsPathFor(String partPath) {
    final dir = _dirName(partPath);
    final file = dir.isEmpty ? partPath : partPath.substring(dir.length + 1);
    return dir.isEmpty ? '_rels/$file.rels' : '$dir/_rels/$file.rels';
  }

  String _resolveRelativePath(String baseDir, String target) {
    final cleanTarget = target.replaceAll('\\', '/').trim();
    if (cleanTarget.startsWith('/')) {
      return _normalizeZipPath(cleanTarget);
    }
    final combined = baseDir.isEmpty ? cleanTarget : '$baseDir/$cleanTarget';
    final segments = <String>[];
    for (final part in combined.split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (segments.isNotEmpty) segments.removeLast();
      } else {
        segments.add(part);
      }
    }
    return segments.join('/');
  }

  static CellPosition? _parseCellRef(String ref) {
    var col = 0;
    var row = 0;
    var seenLetter = false;
    var seenDigit = false;
    for (var i = 0; i < ref.length; i++) {
      final code = ref.codeUnitAt(i);
      if (code >= 65 && code <= 90) {
        if (seenDigit) return null;
        seenLetter = true;
        col = col * 26 + (code - 64);
      } else if (code >= 97 && code <= 122) {
        if (seenDigit) return null;
        seenLetter = true;
        col = col * 26 + (code - 96);
      } else if (code >= 48 && code <= 57) {
        seenDigit = true;
        row = row * 10 + (code - 48);
      } else if (code != 36) {
        return null;
      }
    }
    if (!seenLetter || !seenDigit || row <= 0 || col <= 0) return null;
    return CellPosition(row - 1, col - 1);
  }

  static bool _parseBoolAttr(String? value, {bool defaultValue = false}) {
    if (value == null) return defaultValue;
    final lower = value.trim().toLowerCase();
    return lower == '1' || lower == 'true';
  }

  static bool _elementBool(XmlElement? element) {
    if (element == null) return false;
    final val = element.getAttribute('val');
    if (val == null) return true;
    return _parseBoolAttr(val, defaultValue: true);
  }

  static Color? _resolveXmlColor(XmlElement? colorEl, List<Color> themeColors) {
    if (colorEl == null) return null;
    Color? base;
    final rgb = colorEl.getAttribute('rgb');
    if (rgb != null && rgb.isNotEmpty) {
      base = _parseHexColor(rgb);
    } else {
      final themeIdx = int.tryParse(colorEl.getAttribute('theme') ?? '');
      if (themeIdx != null && themeIdx >= 0 && themeIdx < themeColors.length) {
        base = themeColors[themeIdx];
      } else {
        final indexed = int.tryParse(colorEl.getAttribute('indexed') ?? '');
        if (indexed != null &&
            indexed >= 0 &&
            indexed < _indexedPalette.length) {
          base = Color(_indexedPalette[indexed]);
        }
      }
    }
    if (base == null) return null;
    final tint = double.tryParse(colorEl.getAttribute('tint') ?? '');
    if (tint != null && tint != 0.0) {
      base = _applyTint(base, tint);
    }
    return base;
  }

  static Color? _parseHexColor(String? hex) {
    if (hex == null) return null;
    var clean = hex.trim().replaceAll('#', '');
    if (clean.length == 6) {
      clean = 'FF$clean';
    }
    if (clean.length != 8) return null;
    final value = int.tryParse(clean, radix: 16);
    if (value == null || (value & 0xFF000000) == 0) return null;
    return Color(value);
  }

  static Color _applyTint(Color color, double tint) {
    int adjust(int channel) {
      if (tint < 0) {
        return (channel * (1.0 + tint)).round().clamp(0, 255);
      }
      return (channel + (255 - channel) * tint).round().clamp(0, 255);
    }

    return Color.fromARGB(
      (color.a * 255).round(),
      adjust((color.r * 255).round()),
      adjust((color.g * 255).round()),
      adjust((color.b * 255).round()),
    );
  }

  static bool _isDateFormat(int numFmtId, String? formatCode) {
    if ((numFmtId >= 14 && numFmtId <= 22) ||
        (numFmtId >= 27 && numFmtId <= 36) ||
        (numFmtId >= 45 && numFmtId <= 47) ||
        (numFmtId >= 50 && numFmtId <= 58)) {
      return true;
    }
    if (formatCode == null || formatCode.isEmpty) return false;
    final cleaned = formatCode
        .replaceAll(RegExp(r'"[^"]*"'), '')
        .replaceAll(RegExp(r'\[[^\]]*\]'), '')
        .replaceAll(RegExp(r'\\.'), '')
        .toLowerCase();
    if (cleaned.contains('#') || cleaned.contains('0.0')) return false;
    return RegExp(r'(y+|d+|h+|s+|am/pm|a/p)').hasMatch(cleaned);
  }

  static DateTime? _excelSerialToDateTime(
    double serial, {
    required bool date1904,
  }) {
    if (serial.isNaN || serial.isInfinite || serial < 0 || serial > 2958465) {
      return null;
    }
    if (!date1904 && serial < 1.0) {
      // Time-only fraction of a day.
      final totalMs = (serial * 86400000).round();
      return DateTime.utc(1900, 1, 1).add(Duration(milliseconds: totalMs));
    }
    final adjustedSerial = (!date1904 && serial >= 60) ? serial - 1 : serial;
    final base =
        date1904 ? DateTime.utc(1904, 1, 1) : DateTime.utc(1899, 12, 31);
    final days = adjustedSerial.floor();
    final fracMs = ((adjustedSerial - days) * 86400000).round();
    return base.add(Duration(days: days, milliseconds: fracMs));
  }

  static String _formatDateTime(DateTime dt, String? formatCode) {
    String two(int n) => n.toString().padLeft(2, '0');
    final lower = (formatCode ?? '').toLowerCase();
    final hasTime =
        lower.contains('h') || lower.contains('s') || lower.contains('am/pm');
    final hasDate = lower.contains('y') || lower.contains('d') || !hasTime;

    if (!hasDate && hasTime) {
      return '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
    }
    final datePart = '${dt.year}-${two(dt.month)}-${two(dt.day)}';
    if (hasTime || dt.hour != 0 || dt.minute != 0 || dt.second != 0) {
      return '$datePart ${two(dt.hour)}:${two(dt.minute)}';
    }
    return datePart;
  }

  static String _formatNumber(double value, String? formatCode) {
    if (value.isNaN || value.isInfinite) return '';
    if (formatCode != null && formatCode.contains('%')) {
      final pct = value * 100;
      final decimals = _countDecimalsInFormat(formatCode);
      return '${_cleanDouble(pct, maxDecimals: decimals)}%';
    }
    final currency = _extractLeadingCurrency(formatCode);
    final formatted = _cleanDouble(value, maxDecimals: 6);
    return currency == null ? formatted : '$currency$formatted';
  }

  static int _countDecimalsInFormat(String formatCode) {
    final firstSection = formatCode.split(';').first;
    final dot = firstSection.indexOf('.');
    if (dot < 0) return 0;
    var count = 0;
    for (var i = dot + 1; i < firstSection.length; i++) {
      final ch = firstSection[i];
      if (ch == '0' || ch == '#') {
        count++;
      } else {
        break;
      }
    }
    return count.clamp(0, 4);
  }

  static String? _extractLeadingCurrency(String? formatCode) {
    if (formatCode == null || formatCode.isEmpty) return null;
    final first = formatCode.split(';').first;
    if (first.contains(r'$')) return r'$';
    if (first.contains('€')) return '€';
    if (first.contains('£')) return '£';
    if (first.contains('₹')) return '₹';
    return null;
  }

  static String _cleanDouble(double value, {int maxDecimals = 6}) {
    if ((value - value.roundToDouble()).abs() < 1e-9) {
      return value.round().toString();
    }
    final fixed = value.toStringAsFixed(maxDecimals);
    return fixed.replaceFirst(RegExp(r'\.?0+$'), '');
  }
}

class _RelEntry {
  final String type;
  final String target;
  const _RelEntry({required this.type, required this.target});
}

class _FontStyle {
  final bool bold;
  final bool italic;
  final double? fontSize;
  final Color? color;

  const _FontStyle({
    this.bold = false,
    this.italic = false,
    this.fontSize,
    this.color,
  });
}

class _CellXf {
  final int numFmtId;
  final String? formatCode;
  final SpreadsheetCellStyle style;
  final SpreadsheetTextAlign? explicitAlignment;

  const _CellXf({
    required this.numFmtId,
    this.formatCode,
    required this.style,
    this.explicitAlignment,
  });
}

class _StylesTable {
  final List<_CellXf> xfs;
  const _StylesTable(this.xfs);
  static const _StylesTable empty = _StylesTable([]);

  _CellXf? at(int index) {
    if (index < 0 || index >= xfs.length) return null;
    return xfs[index];
  }
}

const Map<int, String> _builtInNumFmtCodes = {
  0: 'General',
  1: '0',
  2: '0.00',
  3: '#,##0',
  4: '#,##0.00',
  9: '0%',
  10: '0.00%',
  14: 'mm-dd-yy',
  15: 'd-mmm-yy',
  16: 'd-mmm',
  17: 'mmm-yy',
  18: 'h:mm AM/PM',
  19: 'h:mm:ss AM/PM',
  20: 'h:mm',
  21: 'h:mm:ss',
  22: 'm/d/yy h:mm',
  45: 'mm:ss',
  46: '[h]:mm:ss',
  47: 'mmss.0',
};

const List<int> _indexedPalette = [
  0xFF000000,
  0xFFFFFFFF,
  0xFFFF0000,
  0xFF00FF00,
  0xFF0000FF,
  0xFFFFFF00,
  0xFFFF00FF,
  0xFF00FFFF,
  0xFF000000,
  0xFFFFFFFF,
  0xFFFF0000,
  0xFF00FF00,
  0xFF0000FF,
  0xFFFFFF00,
  0xFFFF00FF,
  0xFF00FFFF,
  0xFF800000,
  0xFF008000,
  0xFF000080,
  0xFF808000,
  0xFF800080,
  0xFF008080,
  0xFFC0C0C0,
  0xFF808080,
  0xFF9999FF,
  0xFF993366,
  0xFFFFFFCC,
  0xFFCCFFFF,
  0xFF660066,
  0xFFFF8080,
  0xFF0066CC,
  0xFFCCCCFF,
  0xFF000080,
  0xFFFF00FF,
  0xFFFFFF00,
  0xFF00FFFF,
  0xFF800080,
  0xFF800000,
  0xFF008080,
  0xFF0000FF,
  0xFF00CCFF,
  0xFFCCFFFF,
  0xFFCCFFCC,
  0xFFFFFF99,
  0xFF99CCFF,
  0xFFFF99CC,
  0xFFCC99FF,
  0xFFFFCC99,
  0xFF3366FF,
  0xFF33CCCC,
  0xFF99CC00,
  0xFFFFCC00,
  0xFFFF9900,
  0xFFFF6600,
  0xFF666699,
  0xFF969696,
  0xFF003366,
  0xFF339966,
  0xFF003300,
  0xFF333300,
  0xFF993300,
  0xFF993366,
  0xFF333399,
  0xFF333333,
];
