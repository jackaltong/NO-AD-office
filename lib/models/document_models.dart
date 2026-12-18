/// Data models shared across all document parsers and viewers.
library;

import 'dart:typed_data';

/// Supported file categories recognized by the app.
enum DocKind { pdf, docx, doc, xlsx, xls, csv, pptx, ppt, cad, unknown }

/// Maps a file extension (lower-case, no dot) to a [DocKind].
DocKind docKindFromExtension(String ext) {
  switch (ext.toLowerCase()) {
    case 'pdf':
      return DocKind.pdf;
    case 'docx':
      return DocKind.docx;
    case 'doc':
      return DocKind.doc;
    case 'xlsx':
      return DocKind.xlsx;
    case 'xls':
      return DocKind.xls;
    case 'csv':
      return DocKind.csv;
    case 'pptx':
      return DocKind.pptx;
    case 'ppt':
      return DocKind.ppt;
    case 'dwg':
    case 'dxf':
    case 'dwt':
    case 'dws':
    case 'dwf':
    case 'dwfx':
    case 'dgn':
    case 'ifc':
    case 'step':
    case 'stp':
    case 'iges':
    case 'igs':
    case 'sat':
    case 'stl':
    case 'obj':
      return DocKind.cad;
    default:
      return DocKind.unknown;
  }
}

extension DocKindMeta on DocKind {
  /// Human readable label used in list tiles / headers.
  String get label {
    switch (this) {
      case DocKind.pdf:
        return 'PDF 文档';
      case DocKind.docx:
        return 'Word 文档 (docx)';
      case DocKind.doc:
        return 'Word 文档 (doc·旧版)';
      case DocKind.xlsx:
        return 'Excel 表格 (xlsx)';
      case DocKind.xls:
        return 'Excel 表格 (xls·旧版)';
      case DocKind.csv:
        return 'CSV 表格';
      case DocKind.pptx:
        return 'PowerPoint 演示 (pptx)';
      case DocKind.ppt:
        return 'PowerPoint 演示 (ppt·旧版)';
      case DocKind.cad:
        return 'CAD 图纸';
      case DocKind.unknown:
        return '未知文件';
    }
  }

  bool get isLegacyBinary =>
      this == DocKind.doc || this == DocKind.ppt || this == DocKind.xls;
}

/// One run of text inside a paragraph, with rich-text attributes.
class TextRun {
  final String text;
  final bool bold;
  final bool italic;
  final bool underline;
  final bool strikethrough;
  final double? fontSizePt;
  final String? colorHex;
  final String? highlightColorHex;
  final bool isSuperscript;
  final bool isSubscript;
  final String? hyperlinkUrl;

  const TextRun({
    required this.text,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strikethrough = false,
    this.fontSizePt,
    this.colorHex,
    this.highlightColorHex,
    this.isSuperscript = false,
    this.isSubscript = false,
    this.hyperlinkUrl,
  });
}

enum TextAlignKind { left, center, right, justify }

/// One paragraph made of multiple runs; may carry a heading level (1-6) or 0
/// for a normal paragraph, list styling, spacing, and indentation.
class DocParagraph {
  final List<TextRun> runs;
  final int headingLevel; // 0 = normal paragraph
  final bool isListItem;
  final String? listMarker; // e.g. '•', '1.', 'a)'
  final int indentLevel;
  final TextAlignKind align;
  final double spaceBeforePt;
  final double spaceAfterPt;
  final double firstLineIndentPt;
  final double? lineSpacingMultiple;
  final String? shadingColorHex;
  final bool hasBottomBorder;

  const DocParagraph({
    required this.runs,
    this.headingLevel = 0,
    this.isListItem = false,
    this.listMarker,
    this.indentLevel = 0,
    this.align = TextAlignKind.left,
    this.spaceBeforePt = 0,
    this.spaceAfterPt = 0,
    this.firstLineIndentPt = 0,
    this.lineSpacingMultiple,
    this.shadingColorHex,
    this.hasBottomBorder = false,
  });

  String get plainText => runs.map((r) => r.text).join();
}

/// Per-cell layout/styling metadata inside a [DocTable].
class DocCellMeta {
  final int colSpan;
  final int rowSpan;
  final bool isMergedContinuation;
  final String? shadingHex;
  final bool isHeader;

  const DocCellMeta({
    this.colSpan = 1,
    this.rowSpan = 1,
    this.isMergedContinuation = false,
    this.shadingHex,
    this.isHeader = false,
  });
}

/// A table model: rows of cells, each cell holding paragraphs, plus optional
/// span/shading metadata and normalized column width ratios.
class DocTable {
  final List<List<List<DocParagraph>>> rows; // rows -> cells -> paragraphs
  final List<List<DocCellMeta>>? cellMeta;
  final List<double>? columnWidthRatios;

  const DocTable({
    required this.rows,
    this.cellMeta,
    this.columnWidthRatios,
  });
}

/// A block inside a Word document preserving exact document order.
abstract class DocBlock {}

class ParagraphBlock extends DocBlock {
  final DocParagraph paragraph;
  ParagraphBlock(this.paragraph);
}

class TableBlock extends DocBlock {
  final DocTable table;
  TableBlock(this.table);
}

class ImageBlock extends DocBlock {
  final Uint8List bytes;
  final double? widthPt;
  final double? heightPt;
  final String? altText;
  final TextAlignKind align;

  ImageBlock({
    required this.bytes,
    this.widthPt,
    this.heightPt,
    this.altText,
    this.align = TextAlignKind.center,
  });
}

class DividerBlock extends DocBlock {
  final bool isPageBreak;
  DividerBlock({this.isPageBreak = false});
}

/// Parsed result for a Word-like document (docx or best-effort doc).
class WordDocument {
  final List<DocBlock> blocks;
  final bool isBestEffort;
  final String? warning;

  const WordDocument({
    required this.blocks,
    this.isBestEffort = false,
    this.warning,
  });
}

/// Normalized bounding rectangle (0.0 .. 1.0) on a slide canvas.
class SlideRect {
  final double left;
  final double top;
  final double width;
  final double height;

  const SlideRect({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  });

  bool get isValid => width > 0.001 && height > 0.001;
}

/// One shape's text content on a slide (paragraphs of runs + optional bounds).
class SlideTextBox {
  final List<DocParagraph> paragraphs;
  final SlideRect? bounds;
  final String? fillColorHex;
  final String? borderColorHex;
  final bool isTitle;

  const SlideTextBox({
    required this.paragraphs,
    this.bounds,
    this.fillColorHex,
    this.borderColorHex,
    this.isTitle = false,
  });
}

/// An embedded image positioned on a slide.
class SlideImage {
  final Uint8List bytes;
  final SlideRect? bounds;
  final String? altText;

  const SlideImage({
    required this.bytes,
    this.bounds,
    this.altText,
  });
}

/// A table positioned on a slide.
class SlideTable {
  final DocTable table;
  final SlideRect? bounds;

  const SlideTable({
    required this.table,
    this.bounds,
  });
}

/// A single slide: ordered text boxes, images, tables, background and notes.
class Slide {
  final List<SlideTextBox> textBoxes;
  final List<SlideImage> images;
  final List<SlideTable> tables;
  final String? backgroundColorHex;
  final Uint8List? backgroundImageBytes;
  final String? notes;
  final int index; // 1-based

  const Slide({
    required this.textBoxes,
    required this.index,
    this.images = const [],
    this.tables = const [],
    this.backgroundColorHex,
    this.backgroundImageBytes,
    this.notes,
  });

  bool get isEmpty => textBoxes.isEmpty && images.isEmpty && tables.isEmpty;
}

/// Parsed result for a PPT-like presentation.
class Presentation {
  final List<Slide> slides;
  final double slideWidthEmu;
  final double slideHeightEmu;
  final bool isBestEffort;
  final String? warning;

  const Presentation({
    required this.slides,
    required this.slideWidthEmu,
    required this.slideHeightEmu,
    this.isBestEffort = false,
    this.warning,
  });

  double get aspectRatio =>
      slideHeightEmu == 0 ? (16 / 9) : slideWidthEmu / slideHeightEmu;
}

/// A merged cell range (0-based inclusive row/column coordinates).
class SheetMergeRange {
  final int startRow;
  final int startCol;
  final int endRow;
  final int endCol;

  const SheetMergeRange({
    required this.startRow,
    required this.startCol,
    required this.endRow,
    required this.endCol,
  });

  int get rowSpan => endRow - startRow + 1;
  int get colSpan => endCol - startCol + 1;
}

/// Basic visual styling for a single spreadsheet cell.
class SheetCellStyle {
  final bool bold;
  final String? fillHex;
  final String? textColorHex;
  final TextAlignKind? align;
  final bool isNumeric;

  const SheetCellStyle({
    this.bold = false,
    this.fillHex,
    this.textColorHex,
    this.align,
    this.isNumeric = false,
  });
}

/// Parsed result for a spreadsheet: multiple named sheets, each a grid of
/// formatted string values plus optional merge/width/style metadata.
class SpreadSheetDoc {
  final List<SpreadSheetTab> sheets;
  final bool isBestEffort;
  final String? warning;

  const SpreadSheetDoc({
    required this.sheets,
    this.isBestEffort = false,
    this.warning,
  });
}

class SpreadSheetTab {
  final String name;
  final List<List<String>> rows;
  final List<SheetMergeRange> mergedCells;
  final Map<int, double> columnWidths; // 0-based col index -> Excel char width
  final Map<String, SheetCellStyle> cellStyles; // "row:col" -> style
  final int frozenRows;
  final int frozenCols;

  const SpreadSheetTab({
    required this.name,
    required this.rows,
    this.mergedCells = const [],
    this.columnWidths = const {},
    this.cellStyles = const {},
    this.frozenRows = 1,
    this.frozenCols = 0,
  });
}
