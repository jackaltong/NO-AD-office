import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../models/document_models.dart';
import 'xml_helpers.dart';

/// Rich parser for `.xlsx` (OOXML SpreadsheetML) files.
///
/// Parses:
/// - Workbook sheet order & relationships (handles both relative and leading-`/` targets)
/// - Shared strings table (`xl/sharedStrings.xml`)
/// - `xl/styles.xml`: date serials -> `YYYY-MM-DD`, percentages, bold, fill color, alignment
/// - Merged cell ranges (`<mergeCells>`)
/// - Column width hints (`<cols>`) and frozen pane settings (`<sheetViews><pane>`)
class XlsxParser {
  static const _mainNs = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  static const _relNs =
      'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  static const _pkgRelNs =
      'http://schemas.openxmlformats.org/package/2006/relationships';

  static SpreadSheetDoc parse(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final byName = <String, ArchiveFile>{};
    for (final f in archive.files) {
      if (f.isFile) byName[_normalize(f.name)] = f;
    }

    final workbookEntry = byName['xl/workbook.xml'];
    if (workbookEntry == null) {
      throw const FormatException('未找到 xl/workbook.xml，文件可能损坏或不是有效的 xlsx');
    }
    final workbookXml = XmlDocument.parse(_decode(workbookEntry));

    final workbookPr =
        workbookXml.findAllElements('workbookPr', namespace: _mainNs).firstOrNull;
    final date1904 = workbookPr?.getAttribute('date1904') == '1' ||
        workbookPr?.getAttribute('date1904') == 'true';

    final sheetDecls = <MapEntry<String, String?>>[];
    for (final sheetEl in workbookXml.findAllElements('sheet', namespace: _mainNs)) {
      final name = sheetEl.getAttribute('name') ?? 'Sheet';
      final rId = sheetEl.getAttribute('id', namespace: _relNs) ??
          sheetEl.getAttribute('r:id');
      sheetDecls.add(MapEntry(name, rId));
    }
    if (sheetDecls.isEmpty) {
      throw const FormatException('该 xlsx 文件不包含任何工作表');
    }

    final relTargets = <String, String>{};
    final relsEntry = byName['xl/_rels/workbook.xml.rels'];
    if (relsEntry != null) {
      final relsXml = XmlDocument.parse(_decode(relsEntry));
      for (final rel
          in relsXml.findAllElements('Relationship', namespace: _pkgRelNs)) {
        final id = rel.getAttribute('Id');
        final target = rel.getAttribute('Target');
        if (id != null && target != null) {
          relTargets[id] = _resolveTarget(target);
        }
      }
    }

    final sharedStrings = <String>[];
    final sstEntry = byName['xl/sharedstrings.xml'];
    if (sstEntry != null) {
      final sstXml = XmlDocument.parse(_decode(sstEntry));
      for (final si in sstXml.findAllElements('si', namespace: _mainNs)) {
        sharedStrings.add(_siToString(si));
      }
    }

    final styles = _parseStyles(byName['xl/styles.xml']);

    final sheets = <SpreadSheetTab>[];
    var fallbackIndex = 1;
    for (final decl in sheetDecls) {
      final name = decl.key;
      final rId = decl.value;
      String? target = rId != null ? relTargets[rId] : null;
      target ??= 'xl/worksheets/sheet$fallbackIndex.xml';
      fallbackIndex++;

      final entry = byName[_normalize(target)];
      if (entry == null) continue;
      final sheetXml = XmlDocument.parse(_decode(entry));
      sheets.add(
        _parseSheet(
          name: name,
          sheetXml: sheetXml,
          sharedStrings: sharedStrings,
          styles: styles,
          date1904: date1904,
        ),
      );
    }

    if (sheets.isEmpty) {
      throw const FormatException('未能解析出任何工作表内容');
    }
    return SpreadSheetDoc(sheets: sheets);
  }

  static String _decode(ArchiveFile f) =>
      utf8.decode(f.content as List<int>, allowMalformed: true);

  static String _normalize(String path) {
    var p = path.replaceAll('\\', '/');
    while (p.startsWith('/')) {
      p = p.substring(1);
    }
    return p.toLowerCase();
  }

  static String _resolveTarget(String target) {
    if (target.startsWith('/')) return target.substring(1);
    if (target.startsWith('xl/')) return target;
    return 'xl/$target';
  }

  static String _siToString(XmlElement si) {
    final directT = si.getElement('t', namespace: _mainNs);
    if (directT != null) return directT.innerText;
    final buffer = StringBuffer();
    for (final r in si.findElements('r', namespace: _mainNs)) {
      final t = r.getElement('t', namespace: _mainNs);
      if (t != null) buffer.write(t.innerText);
    }
    return buffer.toString();
  }

  static SpreadSheetTab _parseSheet({
    required String name,
    required XmlDocument sheetXml,
    required List<String> sharedStrings,
    required _XlsxStyles styles,
    required bool date1904,
  }) {
    // Frozen panes (<sheetViews><sheetView><pane xSplit="..." ySplit="..."/>)
    int frozenRows = 1;
    int frozenCols = 0;
    final pane = sheetXml.findAllElements('pane', namespace: _mainNs).firstOrNull;
    if (pane != null) {
      final ySplit = double.tryParse(pane.getAttribute('ySplit') ?? '')?.round() ?? 0;
      final xSplit = double.tryParse(pane.getAttribute('xSplit') ?? '')?.round() ?? 0;
      if (ySplit > 0) frozenRows = ySplit.clamp(1, 5);
      if (xSplit > 0) frozenCols = xSplit.clamp(0, 3);
    }

    // Column width hints (<cols><col min="1" max="3" width="18"/>)
    final colWidths = <int, double>{};
    final colsEl = sheetXml.findAllElements('cols', namespace: _mainNs).firstOrNull;
    if (colsEl != null) {
      for (final col in colsEl.findElements('col', namespace: _mainNs)) {
        final minCol = int.tryParse(col.getAttribute('min') ?? '');
        final maxCol = int.tryParse(col.getAttribute('max') ?? '');
        final width = double.tryParse(col.getAttribute('width') ?? '');
        if (minCol != null && maxCol != null && width != null && width > 0) {
          final clampedMax = maxCol.clamp(minCol, minCol + 200);
          for (var c = minCol - 1; c < clampedMax; c++) {
            colWidths[c] = width;
          }
        }
      }
    }

    // Merged cells (<mergeCells><mergeCell ref="A1:C2"/>)
    final mergedCells = <SheetMergeRange>[];
    final mergeEl =
        sheetXml.findAllElements('mergeCells', namespace: _mainNs).firstOrNull;
    if (mergeEl != null) {
      for (final m in mergeEl.findElements('mergeCell', namespace: _mainNs)) {
        final ref = m.getAttribute('ref');
        final range = ref != null ? _parseRangeRef(ref) : null;
        if (range != null) mergedCells.add(range);
      }
    }

    final sheetData =
        sheetXml.findAllElements('sheetData', namespace: _mainNs).firstOrNull;
    if (sheetData == null) {
      return SpreadSheetTab(name: name, rows: const []);
    }

    final rows = <List<String>>[];
    final cellStyles = <String, SheetCellStyle>{};

    for (final rowEl in sheetData.findElements('row', namespace: _mainNs)) {
      final rAttr = int.tryParse(rowEl.getAttribute('r') ?? '');
      // Preserve small intentional blank row gaps (cap at 50 to avoid giant empty padding)
      if (rAttr != null && rAttr > rows.length + 1 && rAttr - rows.length <= 50) {
        while (rows.length < rAttr - 1) {
          rows.add(const []);
        }
      }

      final rowIndex = rows.length;
      final cellMap = <int, String>{};
      var maxCol = -1;

      for (final c in rowEl.findElements('c', namespace: _mainNs)) {
        final ref = c.getAttribute('r');
        final colIndex = ref != null ? _columnIndexFromRef(ref) : cellMap.length;
        if (colIndex < 0 || colIndex > 500) continue;

        final styleIdx = int.tryParse(c.getAttribute('s') ?? '');
        final xf = (styleIdx != null && styleIdx >= 0 && styleIdx < styles.xfs.length)
            ? styles.xfs[styleIdx]
            : null;

        final parsed = _cellValue(
          c,
          sharedStrings,
          xf: xf,
          styles: styles,
          date1904: date1904,
        );
        if (parsed.text.isNotEmpty || xf?.fillHex != null) {
          if (colIndex > maxCol) maxCol = colIndex;
          cellMap[colIndex] = parsed.text;
          if (xf != null || parsed.isNumeric) {
            cellStyles['$rowIndex:$colIndex'] = SheetCellStyle(
              bold: xf?.bold ?? false,
              fillHex: xf?.fillHex,
              textColorHex: xf?.textColorHex,
              align: xf?.align,
              isNumeric: parsed.isNumeric,
            );
          }
        }
      }

      if (maxCol < 0) {
        rows.add(const []);
      } else {
        final row = List<String>.filled(maxCol + 1, '');
        cellMap.forEach((idx, value) => row[idx] = value);
        rows.add(row);
      }
    }

    // Trim trailing completely empty rows
    while (rows.isNotEmpty && rows.last.every((cell) => cell.isEmpty)) {
      rows.removeLast();
    }

    return SpreadSheetTab(
      name: name,
      rows: rows,
      mergedCells: mergedCells,
      columnWidths: colWidths,
      cellStyles: cellStyles,
      frozenRows: frozenRows,
      frozenCols: frozenCols,
    );
  }

  static int _columnIndexFromRef(String ref) {
    var col = 0;
    for (var i = 0; i < ref.length; i++) {
      final code = ref.codeUnitAt(i);
      if (code < 65 || code > 90) break;
      col = col * 26 + (code - 64);
    }
    return col - 1;
  }

  static SheetMergeRange? _parseRangeRef(String ref) {
    final parts = ref.split(':');
    if (parts.length != 2) return null;
    final start = _parseCellCoord(parts[0]);
    final end = _parseCellCoord(parts[1]);
    if (start == null || end == null) return null;
    return SheetMergeRange(
      startRow: start.$1,
      startCol: start.$2,
      endRow: end.$1,
      endCol: end.$2,
    );
  }

  static (int, int)? _parseCellCoord(String ref) {
    var col = 0;
    var rowStart = 0;
    for (var i = 0; i < ref.length; i++) {
      final code = ref.codeUnitAt(i);
      if (code >= 65 && code <= 90) {
        col = col * 26 + (code - 64);
        rowStart = i + 1;
      } else {
        break;
      }
    }
    final row = int.tryParse(ref.substring(rowStart));
    if (col <= 0 || row == null || row <= 0) return null;
    return (row - 1, col - 1);
  }

  static _ParsedCell _cellValue(
    XmlElement c,
    List<String> sharedStrings, {
    required _XfStyle? xf,
    required _XlsxStyles styles,
    required bool date1904,
  }) {
    final type = c.getAttribute('t');
    if (type == 'inlineStr') {
      final isEl = c.getElement('is', namespace: _mainNs);
      return _ParsedCell(isEl != null ? _siToString(isEl) : '', false);
    }
    if (type == 's') {
      final v = c.getElement('v', namespace: _mainNs)?.innerText;
      final idx = int.tryParse(v ?? '');
      if (idx != null && idx >= 0 && idx < sharedStrings.length) {
        return _ParsedCell(sharedStrings[idx], false);
      }
      return const _ParsedCell('', false);
    }
    if (type == 'str') {
      return _ParsedCell(c.getElement('v', namespace: _mainNs)?.innerText ?? '', false);
    }
    if (type == 'b') {
      final v = c.getElement('v', namespace: _mainNs)?.innerText;
      return _ParsedCell(v == '1' ? 'TRUE' : 'FALSE', false);
    }
    if (type == 'e') {
      return _ParsedCell(
        c.getElement('v', namespace: _mainNs)?.innerText ?? '#ERROR',
        false,
      );
    }

    final v = c.getElement('v', namespace: _mainNs)?.innerText;
    if (v == null || v.isEmpty) return const _ParsedCell('', false);
    final numVal = double.tryParse(v);
    if (numVal == null) return _ParsedCell(v, false);

    final numFmtId = xf?.numFmtId ?? 0;
    final fmtCode = styles.customNumFmts[numFmtId];

    // Date / DateTime serial detection
    if (_isDateFormat(numFmtId, fmtCode)) {
      final formatted = _formatExcelDate(numVal, date1904: date1904, fmtCode: fmtCode);
      if (formatted != null) return _ParsedCell(formatted, false);
    }

    // Percentage format (built-in 9 = 0%, 10 = 0.00%, or custom containing '%')
    if (numFmtId == 9 ||
        numFmtId == 10 ||
        (fmtCode != null && fmtCode.contains('%'))) {
      final pct = numVal * 100.0;
      final decimals = numFmtId == 9 ? 0 : (pct == pct.roundToDouble() ? 0 : 2);
      return _ParsedCell('${pct.toStringAsFixed(decimals)}%', true);
    }

    // Clean integer or concise floating-point representation
    if (numVal == numVal.roundToDouble() && numVal.abs() < 1e15) {
      return _ParsedCell(numVal.toInt().toString(), true);
    }
    // Strip IEEE-754 representation artifacts like 25.500000000000004
    final fixed = numVal.toStringAsPrecision(12);
    final cleaned = double.parse(fixed).toString();
    return _ParsedCell(cleaned, true);
  }

  static bool _isDateFormat(int numFmtId, String? fmtCode) {
    // OOXML built-in date & time format IDs
    if ((numFmtId >= 14 && numFmtId <= 22) ||
        (numFmtId >= 45 && numFmtId <= 47) ||
        (numFmtId >= 27 && numFmtId <= 36) ||
        (numFmtId >= 50 && numFmtId <= 58)) {
      return true;
    }
    if (fmtCode == null || fmtCode.isEmpty) return false;
    // Strip quoted literals and bracketed locale/color tokens before checking
    final stripped = fmtCode
        .replaceAll(RegExp(r'"[^"]*"'), '')
        .replaceAll(RegExp(r'\[[^\]]*\]'), '')
        .toLowerCase();
    return stripped.contains('yy') ||
        stripped.contains('mm/dd') ||
        stripped.contains('dd/mm') ||
        stripped.contains('年') ||
        (stripped.contains('m') && stripped.contains('d'));
  }

  static String? _formatExcelDate(
    double serial, {
    required bool date1904,
    String? fmtCode,
  }) {
    if (serial < 0 || serial > 2958465) return null;
    final days = serial.floor();
    final frac = serial - days;

    DateTime base;
    int adjustedDays = days;
    if (date1904) {
      base = DateTime.utc(1904, 1, 1);
    } else {
      base = DateTime.utc(1899, 12, 31);
      // Account for Excel's intentional 1900 leap-year bug (1900-02-29 = 60)
      if (adjustedDays >= 60) adjustedDays -= 1;
    }
    final dt = base.add(Duration(days: adjustedDays));
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');

    final totalSeconds = (frac * 86400).round();
    if (totalSeconds > 0 && (fmtCode == null || fmtCode.toLowerCase().contains('h'))) {
      final hh = (totalSeconds ~/ 3600).clamp(0, 23).toString().padLeft(2, '0');
      final mm = ((totalSeconds % 3600) ~/ 60).clamp(0, 59).toString().padLeft(2, '0');
      return '$y-$m-$d $hh:$mm';
    }
    return '$y-$m-$d';
  }

  static _XlsxStyles _parseStyles(ArchiveFile? entry) {
    final customFmts = <int, String>{};
    final fontBolds = <bool>[];
    final fontColors = <String?>[];
    final fillHexes = <String?>[];
    final xfs = <_XfStyle>[];

    if (entry == null) {
      return _XlsxStyles(customNumFmts: customFmts, xfs: xfs);
    }
    try {
      final doc = XmlDocument.parse(_decode(entry));

      final numFmtsEl = doc.findAllElements('numFmts', namespace: _mainNs).firstOrNull;
      if (numFmtsEl != null) {
        for (final nf in numFmtsEl.findElements('numFmt', namespace: _mainNs)) {
          final id = int.tryParse(nf.getAttribute('numFmtId') ?? '');
          final code = nf.getAttribute('formatCode');
          if (id != null && code != null) customFmts[id] = code;
        }
      }

      final fontsEl = doc.findAllElements('fonts', namespace: _mainNs).firstOrNull;
      if (fontsEl != null) {
        for (final font in fontsEl.findElements('font', namespace: _mainNs)) {
          fontBolds.add(font.getElement('b', namespace: _mainNs) != null);
          final colorEl = font.getElement('color', namespace: _mainNs);
          final rgb = colorEl?.getAttribute('rgb');
          fontColors.add(_cleanRgb(rgb));
        }
      }

      final fillsEl = doc.findAllElements('fills', namespace: _mainNs).firstOrNull;
      if (fillsEl != null) {
        for (final fill in fillsEl.findElements('fill', namespace: _mainNs)) {
          final pf = fill.getElement('patternFill', namespace: _mainNs);
          final pt = pf?.getAttribute('patternType');
          if (pt == 'solid') {
            final fg = pf?.getElement('fgColor', namespace: _mainNs);
            fillHexes.add(_cleanRgb(fg?.getAttribute('rgb')));
          } else {
            fillHexes.add(null);
          }
        }
      }

      final cellXfsEl = doc.findAllElements('cellXfs', namespace: _mainNs).firstOrNull;
      if (cellXfsEl != null) {
        for (final xf in cellXfsEl.findElements('xf', namespace: _mainNs)) {
          final numFmtId = int.tryParse(xf.getAttribute('numFmtId') ?? '0') ?? 0;
          final fontId = int.tryParse(xf.getAttribute('fontId') ?? '0') ?? 0;
          final fillId = int.tryParse(xf.getAttribute('fillId') ?? '0') ?? 0;
          final bold = (fontId >= 0 && fontId < fontBolds.length)
              ? fontBolds[fontId]
              : false;
          final textColor = (fontId >= 0 && fontId < fontColors.length)
              ? fontColors[fontId]
              : null;
          final fillHex = (fillId >= 0 && fillId < fillHexes.length)
              ? fillHexes[fillId]
              : null;

          TextAlignKind? align;
          final alignEl = xf.getElement('alignment', namespace: _mainNs);
          switch (alignEl?.getAttribute('horizontal')) {
            case 'center':
            case 'centerContinuous':
              align = TextAlignKind.center;
              break;
            case 'right':
              align = TextAlignKind.right;
              break;
            case 'left':
              align = TextAlignKind.left;
              break;
          }

          xfs.add(
            _XfStyle(
              numFmtId: numFmtId,
              bold: bold,
              textColorHex: textColor,
              fillHex: fillHex,
              align: align,
            ),
          );
        }
      }
    } catch (_) {
      // Malformed styles.xml falls back gracefully.
    }
    return _XlsxStyles(customNumFmts: customFmts, xfs: xfs);
  }

  static String? _cleanRgb(String? rgb) {
    if (rgb == null || rgb.length < 6) return null;
    final clean = rgb.length == 8 ? rgb.substring(2) : rgb;
    if (clean.toLowerCase() == '000000' || clean.toLowerCase() == 'ffffff') {
      return null;
    }
    return clean;
  }
}

class _ParsedCell {
  final String text;
  final bool isNumeric;
  const _ParsedCell(this.text, this.isNumeric);
}

class _XfStyle {
  final int numFmtId;
  final bool bold;
  final String? textColorHex;
  final String? fillHex;
  final TextAlignKind? align;

  const _XfStyle({
    required this.numFmtId,
    required this.bold,
    this.textColorHex,
    this.fillHex,
    this.align,
  });
}

class _XlsxStyles {
  final Map<int, String> customNumFmts;
  final List<_XfStyle> xfs;
  const _XlsxStyles({required this.customNumFmts, required this.xfs});
}
