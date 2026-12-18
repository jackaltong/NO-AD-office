import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/document_models.dart';
import '../utils/file_format_utils.dart';

/// Reading color themes optimized for mobile long-form reading.
enum ReadingThemeMode { light, sepia, dark }

class ReadingPalette {
  final Color scaffoldBg;
  final Color pageBg;
  final Color textPrimary;
  final Color textSecondary;
  final Color divider;
  final Color tableHeaderBg;
  final Color tableZebraBg;
  final Color quoteBg;
  final Color searchHighlightBg;

  const ReadingPalette({
    required this.scaffoldBg,
    required this.pageBg,
    required this.textPrimary,
    required this.textSecondary,
    required this.divider,
    required this.tableHeaderBg,
    required this.tableZebraBg,
    required this.quoteBg,
    required this.searchHighlightBg,
  });

  static ReadingPalette of(ReadingThemeMode mode) {
    switch (mode) {
      case ReadingThemeMode.light:
        return const ReadingPalette(
          scaffoldBg: Color(0xFFF3F4F6),
          pageBg: Colors.white,
          textPrimary: Color(0xFF1F2329),
          textSecondary: Color(0xFF646A73),
          divider: Color(0xFFE5E6EB),
          tableHeaderBg: Color(0xFFF0F4FA),
          tableZebraBg: Color(0xFFFAFAFC),
          quoteBg: Color(0xFFF7F8FA),
          searchHighlightBg: Color(0xFFFFE58F),
        );
      case ReadingThemeMode.sepia:
        return const ReadingPalette(
          scaffoldBg: Color(0xFFEFE7D6),
          pageBg: Color(0xFFF9F4E8),
          textPrimary: Color(0xFF3B2F23),
          textSecondary: Color(0xFF7A6A58),
          divider: Color(0xFFE2D6BE),
          tableHeaderBg: Color(0xFFEFE6D4),
          tableZebraBg: Color(0xFFF4ECDC),
          quoteBg: Color(0xFFF1E8D6),
          searchHighlightBg: Color(0xFFFFD666),
        );
      case ReadingThemeMode.dark:
        return const ReadingPalette(
          scaffoldBg: Color(0xFF121417),
          pageBg: Color(0xFF1C1F24),
          textPrimary: Color(0xFFE5E7EB),
          textSecondary: Color(0xFF9CA3AF),
          divider: Color(0xFF2E333B),
          tableHeaderBg: Color(0xFF262B33),
          tableZebraBg: Color(0xFF21252C),
          quoteBg: Color(0xFF242930),
          searchHighlightBg: Color(0xFF9A6700),
        );
    }
  }
}

/// Converts our platform-agnostic [TextAlignKind] into Flutter's [TextAlign].
TextAlign textAlignFromKind(TextAlignKind kind) {
  switch (kind) {
    case TextAlignKind.center:
      return TextAlign.center;
    case TextAlignKind.right:
      return TextAlign.right;
    case TextAlignKind.justify:
      return TextAlign.justify;
    case TextAlignKind.left:
      return TextAlign.left;
  }
}

/// Maps desktop Word/PPT point sizes into comfortable, readable mobile font
/// sizes so 10.5pt Word body text isn't tiny and 36pt titles don't blow up
/// narrow phone viewports.
double adaptMobileFontSize({
  required double? rawPt,
  required double baseFontSize,
  required double fontScale,
  required int headingLevel,
  bool preserveExactCanvasSize = false,
}) {
  if (preserveExactCanvasSize) {
    return (rawPt ?? baseFontSize) * fontScale;
  }
  double logical;
  if (headingLevel > 0) {
    const headingSizes = {
      1: 23.0,
      2: 19.5,
      3: 17.5,
      4: 16.5,
      5: 15.5,
      6: 15.0,
    };
    logical = headingSizes[headingLevel] ?? 17.0;
    if (rawPt != null && rawPt > 14) {
      // Blend slightly with original size while capping for narrow phones.
      logical = (logical * 0.7 + rawPt.clamp(14.0, 28.0) * 0.3);
    }
  } else if (rawPt != null && rawPt > 0) {
    // Word normal body text is typically 10.5pt–12pt -> map cleanly around baseFontSize.
    if (rawPt <= 12.5) {
      logical = baseFontSize * (0.88 + (rawPt / 12.0) * 0.14);
    } else {
      logical = baseFontSize + (rawPt - 12.0) * 0.55;
    }
    logical = logical.clamp(12.5, 26.0);
  } else {
    logical = baseFontSize;
  }
  return (logical * fontScale).clamp(11.0, 38.0);
}

/// Renders a single [DocParagraph] as selectable rich text with mobile-adapted
/// typography, theme contrast protection, list markers, indentation, spacing,
/// and optional search highlighting.
class DocParagraphView extends StatelessWidget {
  final DocParagraph paragraph;
  final double baseFontSize;
  final double fontScale;
  final double lineHeight;
  final ReadingPalette palette;
  final String? searchQuery;
  final bool preserveExactCanvasSize;
  final Color? canvasBackgroundColor;

  const DocParagraphView({
    super.key,
    required this.paragraph,
    this.baseFontSize = 15.5,
    this.fontScale = 1.0,
    this.lineHeight = 1.6,
    this.palette = const ReadingPalette(
      scaffoldBg: Color(0xFFF3F4F6),
      pageBg: Colors.white,
      textPrimary: Color(0xFF1F2329),
      textSecondary: Color(0xFF646A73),
      divider: Color(0xFFE5E6EB),
      tableHeaderBg: Color(0xFFF0F4FA),
      tableZebraBg: Color(0xFFFAFAFC),
      quoteBg: Color(0xFFF7F8FA),
      searchHighlightBg: Color(0xFFFFE58F),
    ),
    this.searchQuery,
    this.preserveExactCanvasSize = false,
    this.canvasBackgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    if (paragraph.runs.isEmpty || paragraph.plainText.trim().isEmpty) {
      if (paragraph.hasBottomBorder) {
        return Divider(color: palette.divider, height: 20, thickness: 1);
      }
      return SizedBox(height: 8 * fontScale);
    }

    final effectiveBg = FileFormatUtils.parseHexColor(paragraph.shadingColorHex) ??
        canvasBackgroundColor ??
        palette.pageBg;
    final effectiveLineHeight = paragraph.lineSpacingMultiple != null
        ? (paragraph.lineSpacingMultiple! * 1.15).clamp(1.25, 2.2)
        : lineHeight;

    final spans = <InlineSpan>[];

    // First-line indent (e.g. 2-character Chinese paragraph indentation)
    if (!paragraph.isListItem &&
        paragraph.headingLevel == 0 &&
        paragraph.firstLineIndentPt > 4) {
      final indentPx =
          (paragraph.firstLineIndentPt * 1.05 * fontScale).clamp(14.0, 42.0);
      spans.add(WidgetSpan(child: SizedBox(width: indentPx)));
    }

    final query = (searchQuery != null && searchQuery!.trim().isNotEmpty)
        ? searchQuery!.trim().toLowerCase()
        : null;

    for (final run in paragraph.runs) {
      if (run.text.isEmpty) continue;

      final rawSize = adaptMobileFontSize(
        rawPt: run.fontSizePt,
        baseFontSize: baseFontSize,
        fontScale: fontScale,
        headingLevel: paragraph.headingLevel,
        preserveExactCanvasSize: preserveExactCanvasSize,
      );
      final fontSize =
          (run.isSuperscript || run.isSubscript) ? rawSize * 0.78 : rawSize;

      final parsedColor = FileFormatUtils.parseHexColor(run.colorHex);
      final baseColor = parsedColor != null
          ? FileFormatUtils.ensureReadableColor(parsedColor, effectiveBg)
          : palette.textPrimary;

      final decorations = <TextDecoration>[];
      if (run.underline) decorations.add(TextDecoration.underline);
      if (run.strikethrough) decorations.add(TextDecoration.lineThrough);

      final runBg = FileFormatUtils.parseHexColor(run.highlightColorHex);

      final style = TextStyle(
        fontSize: fontSize,
        fontWeight: (run.bold || paragraph.headingLevel > 0)
            ? FontWeight.w700
            : FontWeight.normal,
        fontStyle: run.italic ? FontStyle.italic : FontStyle.normal,
        decoration: decorations.isEmpty
            ? TextDecoration.none
            : TextDecoration.combine(decorations),
        decorationColor: baseColor,
        color: baseColor,
        backgroundColor: runBg,
        height: paragraph.headingLevel > 0 ? 1.35 : effectiveLineHeight,
      );

      if (query == null) {
        spans.add(TextSpan(text: run.text, style: style));
      } else {
        _addHighlightedSpans(spans, run.text, query, style, palette.searchHighlightBg);
      }
    }

    Widget textWidget = Text.rich(
      TextSpan(children: spans),
      textAlign: textAlignFromKind(paragraph.align),
    );

    if (paragraph.isListItem) {
      final marker = paragraph.listMarker ?? '•';
      final markerSize = adaptMobileFontSize(
        rawPt: null,
        baseFontSize: baseFontSize,
        fontScale: fontScale,
        headingLevel: 0,
        preserveExactCanvasSize: preserveExactCanvasSize,
      );
      textWidget = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(minWidth: 22 * fontScale),
            child: Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Text(
                marker,
                style: TextStyle(
                  fontSize: markerSize,
                  height: effectiveLineHeight,
                  color: palette.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          Expanded(child: textWidget),
        ],
      );
    }

    final shadingColor = FileFormatUtils.parseHexColor(paragraph.shadingColorHex);
    if (shadingColor != null) {
      textWidget = Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: shadingColor.withValues(alpha: 0.25),
          borderRadius: BorderRadius.circular(6),
        ),
        child: textWidget,
      );
    }

    if (paragraph.hasBottomBorder) {
      textWidget = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          textWidget,
          const SizedBox(height: 6),
          Divider(color: palette.divider, height: 1, thickness: 1),
        ],
      );
    }

    final topPad = paragraph.headingLevel > 0
        ? (paragraph.headingLevel == 1 ? 18.0 : 14.0)
        : math.max(3.5, (paragraph.spaceBeforePt * 0.6).clamp(0.0, 16.0));
    final bottomPad = paragraph.headingLevel > 0
        ? 8.0
        : math.max(4.5, (paragraph.spaceAfterPt * 0.6).clamp(0.0, 16.0));
    final leftIndent =
        (16.0 * paragraph.indentLevel).clamp(0.0, 72.0);

    return Padding(
      padding: EdgeInsets.only(
        left: leftIndent,
        top: topPad,
        bottom: bottomPad,
      ),
      child: textWidget,
    );
  }

  static void _addHighlightedSpans(
    List<InlineSpan> out,
    String text,
    String lowerQuery,
    TextStyle baseStyle,
    Color highlightBg,
  ) {
    final lower = text.toLowerCase();
    var start = 0;
    while (start < text.length) {
      final idx = lower.indexOf(lowerQuery, start);
      if (idx < 0) {
        out.add(TextSpan(text: text.substring(start), style: baseStyle));
        break;
      }
      if (idx > start) {
        out.add(TextSpan(text: text.substring(start, idx), style: baseStyle));
      }
      out.add(
        TextSpan(
          text: text.substring(idx, idx + lowerQuery.length),
          style: baseStyle.copyWith(
            backgroundColor: highlightBg,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      start = idx + lowerQuery.length;
    }
  }
}

/// Renders a [DocTable] cleanly on mobile screens:
/// - Handles jagged rows and horizontal `colSpan` safely without Flutter Table assertions
/// - Auto-fills narrow tables to screen width and smoothly scrolls wide tables with a hint
/// - Supports header styling, zebra striping, cell shading, and reading themes
class DocTableView extends StatelessWidget {
  final DocTable table;
  final double fontScale;
  final ReadingPalette palette;
  final String? searchQuery;

  const DocTableView({
    super.key,
    required this.table,
    this.fontScale = 1.0,
    this.palette = const ReadingPalette(
      scaffoldBg: Color(0xFFF3F4F6),
      pageBg: Colors.white,
      textPrimary: Color(0xFF1F2329),
      textSecondary: Color(0xFF646A73),
      divider: Color(0xFFE5E6EB),
      tableHeaderBg: Color(0xFFF0F4FA),
      tableZebraBg: Color(0xFFFAFAFC),
      quoteBg: Color(0xFFF7F8FA),
      searchHighlightBg: Color(0xFFFFE58F),
    ),
    this.searchQuery,
  });

  @override
  Widget build(BuildContext context) {
    if (table.rows.isEmpty) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        final availWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width - 32;

        // Compute logical total columns accounting for colSpan.
        var maxCols = 0;
        for (var r = 0; r < table.rows.length; r++) {
          var cols = 0;
          final row = table.rows[r];
          final metas = (table.cellMeta != null && r < table.cellMeta!.length)
              ? table.cellMeta![r]
              : null;
          for (var c = 0; c < row.length; c++) {
            final span = (metas != null && c < metas.length) ? metas[c].colSpan : 1;
            cols += span;
          }
          if (cols > maxCols) maxCols = cols;
        }
        if (maxCols == 0) return const SizedBox.shrink();

        // Compute per-column widths: narrow tables fill available screen width,
        // wide tables use comfortable min widths and scroll horizontally.
        final minColWidth = maxCols <= 3 ? 90.0 : 88.0;
        final colWidths = List<double>.filled(maxCols, minColWidth);

        if (table.columnWidthRatios != null &&
            table.columnWidthRatios!.length == maxCols) {
          final targetTotal = math.max(availWidth, maxCols * minColWidth);
          for (var c = 0; c < maxCols; c++) {
            colWidths[c] =
                (table.columnWidthRatios![c] * targetTotal).clamp(72.0, 260.0);
          }
        } else {
          // Estimate based on text lengths
          final maxChars = List<int>.filled(maxCols, 4);
          for (var r = 0; r < math.min(table.rows.length, 40); r++) {
            var colCursor = 0;
            final row = table.rows[r];
            final metas = (table.cellMeta != null && r < table.cellMeta!.length)
                ? table.cellMeta![r]
                : null;
            for (var c = 0; c < row.length; c++) {
              final span = (metas != null && c < metas.length) ? metas[c].colSpan : 1;
              if (span == 1 && colCursor < maxCols) {
                final txtLen = row[c].map((p) => p.plainText.length).fold(0, (a, b) => a + b);
                if (txtLen > maxChars[colCursor]) maxChars[colCursor] = txtLen;
              }
              colCursor += span;
            }
          }
          for (var c = 0; c < maxCols; c++) {
            colWidths[c] = (maxChars[c] * 11.0 + 24.0).clamp(76.0, 220.0);
          }
        }

        // If the whole table fits within available width, expand proportionally to fill cleanly.
        const borderWidth = 0.9;
        final innerAvailWidth = math.max(0.0, availWidth - borderWidth * 2);
        final rawTotal = colWidths.fold<double>(0, (a, b) => a + b);
        if (rawTotal < innerAvailWidth && rawTotal > 0) {
          final ratio = innerAvailWidth / rawTotal;
          for (var c = 0; c < maxCols; c++) {
            colWidths[c] = colWidths[c] * ratio;
          }
        }

        final totalWidth = colWidths.fold<double>(0, (a, b) => a + b);
        final needsScroll = totalWidth + borderWidth * 2 > availWidth + 2;

        final tableWidget = Container(
          width: totalWidth + borderWidth * 2,
          decoration: BoxDecoration(
            border: Border.all(color: palette.divider, width: borderWidth),
            borderRadius: BorderRadius.circular(6),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var r = 0; r < table.rows.length; r++)
                _buildRow(r, colWidths, maxCols),
            ],
          ),
        );

        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (needsScroll)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.swap_horiz_rounded,
                        size: 14,
                        color: palette.textSecondary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '表格较宽，可左右滑动查看',
                        style: TextStyle(
                          fontSize: 11,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: tableWidget,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildRow(int r, List<double> colWidths, int maxCols) {
    final row = table.rows[r];
    final metas = (table.cellMeta != null && r < table.cellMeta!.length)
        ? table.cellMeta![r]
        : null;
    final isHeader = (metas != null && metas.isNotEmpty && metas.first.isHeader) ||
        r == 0;
    final defaultRowBg = isHeader
        ? palette.tableHeaderBg
        : (r.isOdd ? palette.pageBg : palette.tableZebraBg);

    final cells = <Widget>[];
    var colCursor = 0;

    for (var c = 0; c < row.length && colCursor < maxCols; c++) {
      final meta = (metas != null && c < metas.length) ? metas[c] : null;
      final span = (meta?.colSpan ?? 1).clamp(1, maxCols - colCursor);
      var cellW = 0.0;
      for (var k = 0; k < span; k++) {
        cellW += colWidths[colCursor + k];
      }
      final cellBg = FileFormatUtils.parseHexColor(meta?.shadingHex)
              ?.withValues(alpha: 0.35) ??
          defaultRowBg;

      cells.add(
        Container(
          width: cellW,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: cellBg,
            border: Border(
              right: (colCursor + span < maxCols)
                  ? BorderSide(color: palette.divider, width: 0.6)
                  : BorderSide.none,
            ),
          ),
          child: (meta?.isMergedContinuation ?? false)
              ? const SizedBox.shrink()
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final p in row[c])
                      DocParagraphView(
                        paragraph: isHeader
                            ? DocParagraph(
                                runs: [
                                  for (final run in p.runs)
                                    TextRun(
                                      text: run.text,
                                      bold: true,
                                      italic: run.italic,
                                      underline: run.underline,
                                      strikethrough: run.strikethrough,
                                      fontSizePt: run.fontSizePt,
                                      colorHex: run.colorHex,
                                    ),
                                ],
                                align: p.align,
                              )
                            : p,
                        baseFontSize: 13.5,
                        fontScale: fontScale,
                        lineHeight: 1.4,
                        palette: palette,
                        searchQuery: searchQuery,
                      ),
                  ],
                ),
        ),
      );
      colCursor += span;
    }

    // Pad missing trailing columns on jagged rows
    if (colCursor < maxCols) {
      var remainW = 0.0;
      for (var k = colCursor; k < maxCols; k++) {
        remainW += colWidths[k];
      }
      cells.add(Container(width: remainW, color: defaultRowBg));
    }

    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: r < table.rows.length - 1
              ? BorderSide(color: palette.divider, width: 0.6)
              : BorderSide.none,
        ),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: cells,
        ),
      ),
    );
  }
}

/// Renders an embedded document image adapted to mobile width, with tap-to-zoom
/// fullscreen lightbox support.
class DocImageView extends StatelessWidget {
  final ImageBlock block;
  final ReadingPalette palette;

  const DocImageView({
    super.key,
    required this.block,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final alignment = switch (block.align) {
      TextAlignKind.left => Alignment.centerLeft,
      TextAlignKind.right => Alignment.centerRight,
      _ => Alignment.center,
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Align(
        alignment: alignment,
        child: GestureDetector(
          onTap: () => _openLightbox(context),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Container(
              constraints: const BoxConstraints(maxHeight: 420),
              decoration: BoxDecoration(
                border: Border.all(color: palette.divider, width: 0.6),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Stack(
                alignment: Alignment.bottomRight,
                children: [
                  Image.memory(
                    block.bytes,
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) => Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.broken_image_outlined,
                              color: palette.textSecondary),
                          const SizedBox(width: 8),
                          Text('无法解码的图片格式',
                              style: TextStyle(
                                  color: palette.textSecondary, fontSize: 12)),
                        ],
                      ),
                    ),
                  ),
                  Container(
                    margin: const EdgeInsets.all(6),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Icon(
                      Icons.zoom_in_rounded,
                      size: 14,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _openLightbox(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            title: Text(block.altText ?? '查看图片', overflow: TextOverflow.ellipsis),
          ),
          body: Center(
            child: InteractiveViewer(
              minScale: 0.8,
              maxScale: 5.0,
              child: Image.memory(block.bytes, fit: BoxFit.contain),
            ),
          ),
        ),
      ),
    );
  }
}

/// A dismissible warning banner used to flag compatibility-mode rendering for
/// legacy binary formats.
class CompatibilityWarningBanner extends StatefulWidget {
  final String message;

  const CompatibilityWarningBanner({super.key, required this.message});

  @override
  State<CompatibilityWarningBanner> createState() =>
      _CompatibilityWarningBannerState();
}

class _CompatibilityWarningBannerState
    extends State<CompatibilityWarningBanner> {
  bool _dismissed = false;

  @override
  Widget build(BuildContext context) {
    if (_dismissed) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: Colors.amber.shade50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.amber.shade300),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.info_outline_rounded,
                color: Colors.amber.shade800, size: 18),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.message,
              style: TextStyle(
                color: Colors.amber.shade900,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
          ),
          InkWell(
            onTap: () => setState(() => _dismissed = true),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(Icons.close_rounded,
                  size: 16, color: Colors.amber.shade800),
            ),
          ),
        ],
      ),
    );
  }
}
