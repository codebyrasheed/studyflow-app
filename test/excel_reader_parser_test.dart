import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_flow/features/excel_reader/models/spreadsheet_cell_model.dart';
import 'package:study_flow/features/excel_reader/services/excel_file_service.dart';
import 'package:study_flow/features/excel_reader/services/excel_parser_service.dart';

Uint8List buildSyntheticXlsx({
  required List<({String name, String sheetXml})> sheets,
  String? sharedStringsXml,
  String? stylesXml,
  bool date1904 = false,
  bool includeEncryptionMarker = false,
}) {
  final archive = Archive();

  void addXml(String path, String xml) {
    final bytes = utf8.encode(xml);
    archive.addFile(ArchiveFile.bytes(path, bytes));
  }

  addXml(
    '_rels/.rels',
    '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>''',
  );

  final sheetEntries = StringBuffer();
  final relEntries = StringBuffer();
  for (var i = 0; i < sheets.length; i++) {
    final rId = 'rId${i + 1}';
    sheetEntries.writeln(
      '    <sheet name="${sheets[i].name}" sheetId="${i + 1}" r:id="$rId"/>',
    );
    relEntries.writeln(
      '  <Relationship Id="$rId" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet${i + 1}.xml"/>',
    );
    addXml('xl/worksheets/sheet${i + 1}.xml', sheets[i].sheetXml);
  }

  addXml(
    'xl/workbook.xml',
    '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <workbookPr date1904="${date1904 ? 1 : 0}"/>
  <sheets>
$sheetEntries  </sheets>
</workbook>''',
  );

  addXml(
    'xl/_rels/workbook.xml.rels',
    '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
$relEntries</Relationships>''',
  );

  if (sharedStringsXml != null) {
    addXml('xl/sharedStrings.xml', sharedStringsXml);
  }
  if (stylesXml != null) {
    addXml('xl/styles.xml', stylesXml);
  }
  if (includeEncryptionMarker) {
    archive.addFile(ArchiveFile.bytes('EncryptionInfo', [1, 2, 3, 4]));
  }

  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  const fileService = ExcelFileService();
  const parser = ExcelParserService();

  group('ExcelFileService validation', () {
    test('rejects unsupported, legacy .xls, and .csv extensions clearly', () {
      expect(
        () => fileService.validateFileName('legacy.xls'),
        throwsA(
          isA<ExcelReaderException>().having(
            (e) => e.kind,
            'kind',
            ExcelReaderErrorKind.legacyXlsFormat,
          ),
        ),
      );
      expect(
        () => fileService.validateFileName('data.csv'),
        throwsA(
          isA<ExcelReaderException>().having(
            (e) => e.kind,
            'kind',
            ExcelReaderErrorKind.csvNotSupported,
          ),
        ),
      );
      expect(
        () => fileService.validateFileName('notes.pdf'),
        throwsA(
          isA<ExcelReaderException>().having(
            (e) => e.kind,
            'kind',
            ExcelReaderErrorKind.unsupportedExtension,
          ),
        ),
      );
      expect(
          () => fileService.validateFileName('Grades.XLSX'), returnsNormally);
    });

    test('rejects empty, non-zip, and OLE2-spoofed bytes', () {
      expect(
        () => fileService.validateRawBytes(Uint8List(0)),
        throwsA(
          isA<ExcelReaderException>().having(
            (e) => e.kind,
            'kind',
            ExcelReaderErrorKind.emptyFile,
          ),
        ),
      );
      expect(
        () => fileService.validateRawBytes(
          Uint8List.fromList([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1]),
        ),
        throwsA(
          isA<ExcelReaderException>().having(
            (e) => e.kind,
            'kind',
            ExcelReaderErrorKind.legacyXlsFormat,
          ),
        ),
      );
      expect(
        () => fileService
            .validateRawBytes(Uint8List.fromList(utf8.encode('not-a-zip'))),
        throwsA(
          isA<ExcelReaderException>().having(
            (e) => e.kind,
            'kind',
            ExcelReaderErrorKind.invalidOrCorrupted,
          ),
        ),
      );
    });
  });

  group('ExcelParserService parsing', () {
    test('parses text, numbers, booleans, dates, cached formulas, and styles',
        () async {
      final bytes = buildSyntheticXlsx(
        sharedStringsXml: '''<?xml version="1.0" encoding="UTF-8"?>
<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="2" uniqueCount="2">
  <si><t>Subject</t></si>
  <si><r><t>Total </t></r><r><t>Score</t></r></si>
</sst>''',
        stylesXml: '''<?xml version="1.0" encoding="UTF-8"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <fonts count="2">
    <font><sz val="11"/></font>
    <font><b/><sz val="13"/><color rgb="FFFFFFFF"/></font>
  </fonts>
  <fills count="3">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FF107C41"/></patternFill></fill>
  </fills>
  <borders count="2">
    <border/>
    <border><left style="thin"/><bottom style="thin"/></border>
  </borders>
  <cellXfs count="3">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
    <xf numFmtId="0" fontId="1" fillId="2" borderId="1">
      <alignment horizontal="center"/>
    </xf>
    <xf numFmtId="14" fontId="0" fillId="0" borderId="0"/>
  </cellXfs>
</styleSheet>''',
        sheets: [
          (
            name: 'Grades',
            sheetXml: '''<?xml version="1.0" encoding="UTF-8"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <cols>
    <col min="1" max="1" width="20"/>
  </cols>
  <sheetData>
    <row r="1" ht="24">
      <c r="A1" t="s" s="1"><v>0</v></c>
      <c r="B1" t="s" s="1"><v>1</v></c>
    </row>
    <row r="2">
      <c r="A2" t="inlineStr"><is><t>Algorithms</t></is></c>
      <c r="B2"><v>94.5</v></c>
      <c r="C2" t="b"><v>1</v></c>
      <c r="D2" s="2"><v>45658</v></c>
      <c r="E2"><f>SUM(B2:B2)</f><v>94.5</v></c>
    </row>
  </sheetData>
</worksheet>''',
          ),
          (
            name: 'EmptySheet',
            sheetXml: '''<?xml version="1.0" encoding="UTF-8"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData/>
</worksheet>''',
          ),
        ],
      );

      final workbook = await parser.parseWorkbook(
        bytes,
        fileName: 'semester.xlsx',
      );

      expect(workbook.displayTitle, 'semester');
      expect(workbook.worksheets, hasLength(2));

      final grades = workbook.worksheets[0];
      expect(grades.name, 'Grades');
      expect(grades.rowCount, 2);
      expect(grades.columnCount, 5);

      final headerA1 = grades.cellAt(0, 0)!;
      expect(headerA1.displayValue, 'Subject');
      expect(headerA1.style.bold, isTrue);
      expect(headerA1.style.fontSize, 13);
      expect(headerA1.style.backgroundColor, const Color(0xFF107C41));
      expect(headerA1.style.textColor, const Color(0xFFFFFFFF));
      expect(headerA1.style.horizontalAlign, SpreadsheetTextAlign.center);
      expect(headerA1.style.hasBorder, isTrue);

      expect(grades.cellAt(0, 1)!.displayValue, 'Total Score');
      expect(grades.cellAt(1, 0)!.displayValue, 'Algorithms');
      expect(grades.cellAt(1, 1)!.displayValue, '94.5');
      expect(grades.cellAt(1, 1)!.type, SpreadsheetCellType.number);
      expect(grades.cellAt(1, 2)!.displayValue, 'TRUE');
      expect(grades.cellAt(1, 2)!.type, SpreadsheetCellType.boolean);
      expect(grades.cellAt(1, 3)!.type, SpreadsheetCellType.date);
      expect(grades.cellAt(1, 3)!.displayValue, '2025-01-01');
      expect(grades.cellAt(1, 4)!.type, SpreadsheetCellType.formulaCached);
      expect(grades.cellAt(1, 4)!.displayValue, '94.5');
      expect(grades.cellAt(1, 4)!.isFormulaResult, isTrue);

      final emptySheet = workbook.worksheets[1];
      expect(emptySheet.isEmpty, isTrue);
    });

    test('rejects corrupted archive, encrypted workbook, and empty workbook',
        () {
      final corruptedZip = Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, 1, 2]);
      expect(
        () => parser.parseWorkbookSync(corruptedZip, fileName: 'bad.xlsx'),
        throwsA(isA<ExcelReaderException>()),
      );

      final encrypted = buildSyntheticXlsx(
        sheets: const [
          (
            name: 'Sheet1',
            sheetXml:
                '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData/></worksheet>',
          ),
        ],
        includeEncryptionMarker: true,
      );
      expect(
        () => parser.parseWorkbookSync(encrypted, fileName: 'locked.xlsx'),
        throwsA(
          isA<ExcelReaderException>().having(
            (e) => e.kind,
            'kind',
            ExcelReaderErrorKind.encryptedWorkbook,
          ),
        ),
      );

      final emptyWb = buildSyntheticXlsx(sheets: const []);
      expect(
        () => parser.parseWorkbookSync(emptyWb, fileName: 'nosheets.xlsx'),
        throwsA(
          isA<ExcelReaderException>().having(
            (e) => e.kind,
            'kind',
            ExcelReaderErrorKind.emptyWorkbook,
          ),
        ),
      );
    });
  });
}
