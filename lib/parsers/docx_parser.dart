import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../models/document_models.dart';
import 'xml_helpers.dart';

/// Rich parser for `.docx` (OOXML WordprocessingML) files.
///
/// Supports:
/// - `word/styles.xml` style inheritance & Chinese/English heading detection
/// - `word/numbering.xml` bullet & ordered list markers (`1.`, `a)`, etc.)
/// - `word/_rels/document.xml.rels` embedded images (`word/media/*`) & hyperlinks
/// - Exact child-element ordering for runs, hyperlinks, line breaks, tabs, and inline images
/// - Paragraph alignment, spacing, first-line indent, shading, borders, page breaks
/// - Table `gridSpan`, `vMerge`, header rows, cell shading, and column width ratios
class DocxParser {
  static const _wNs = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
  static const _rNs = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  static const _pkgRelNs = 'http://schemas.openxmlformats.org/package/2006/relationships';

  /// Parses raw bytes of a `.docx` file.
  static WordDocument parse(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final byName = <String, ArchiveFile>{};
    for (final f in archive.files) {
      if (f.isFile) {
        byName[_normalizePath(f.name)] = f;
      }
    }

    final docEntry = byName['word/document.xml'];
    if (docEntry == null) {
      throw const FormatException('word/document.xml 未找到，文件可能损坏或不是有效的 docx');
    }

    final styles = _parseStyles(byName['word/styles.xml']);
    final rels = _parseRelationships(byName['word/_rels/document.xml.rels']);
    final numbering = _parseNumbering(byName['word/numbering.xml']);
    final ctx = _DocxContext(
      archiveByName: byName,
      styles: styles,
      rels: rels,
      numbering: numbering,
    );

    final xmlStr = utf8.decode(docEntry.content as List<int>, allowMalformed: true);
    final doc = XmlDocument.parse(xmlStr);

    final body = doc.findAllElements('body', namespace: _wNs).firstOrNull ??
        doc.rootElement.findElements('body', namespace: _wNs).firstOrNull;
    if (body == null) {
      throw const FormatException('文档结构异常：未找到 <w:body>');
    }

    final blocks = <DocBlock>[];
    _collectBlocks(body, ctx, blocks);
    return WordDocument(blocks: blocks);
  }

  static void _collectBlocks(
    XmlElement container,
    _DocxContext ctx,
    List<DocBlock> out,
  ) {
    for (final child in container.childElements) {
      switch (child.name.local) {
        case 'p':
          _parseParagraphIntoBlocks(child, ctx, out);
          break;
        case 'tbl':
          out.add(TableBlock(_parseTable(child, ctx)));
          break;
        case 'sdt':
          final sdtContent = child.getElement('sdtContent', namespace: _wNs);
          if (sdtContent != null) {
            _collectBlocks(sdtContent, ctx, out);
          }
          break;
      }
    }
  }

  static void _parseParagraphIntoBlocks(
    XmlElement p,
    _DocxContext ctx,
    List<DocBlock> out,
  ) {
    final pPr = p.getElement('pPr', namespace: _wNs);
    if (pPr != null && pPr.getElement('pageBreakBefore', namespace: _wNs) != null) {
      out.add(DividerBlock(isPageBreak: true));
    }

    final inlineImages = <ImageBlock>[];
    final paragraph = _parseParagraph(p, ctx, inlineImages: inlineImages);

    final hasText = paragraph.plainText.trim().isNotEmpty;
    if (hasText || inlineImages.isEmpty) {
      out.add(ParagraphBlock(paragraph));
    }
    for (final img in inlineImages) {
      out.add(img);
    }
  }

  static DocParagraph _parseParagraph(
    XmlElement p,
    _DocxContext ctx, {
    List<ImageBlock>? inlineImages,
  }) {
    int headingLevel = 0;
    bool isListItem = false;
    String? listMarker;
    int indentLevel = 0;
    TextAlignKind align = TextAlignKind.left;
    double spaceBeforePt = 0;
    double spaceAfterPt = 0;
    double firstLineIndentPt = 0;
    double? lineSpacingMultiple;
    String? shadingColorHex;
    bool hasBottomBorder = false;

    _DocxStyle? resolvedStyle;
    String? numId;

    final pPr = p.getElement('pPr', namespace: _wNs);
    if (pPr != null) {
      final pStyle = pPr.getElement('pStyle', namespace: _wNs);
      final styleVal = _attr(pStyle, 'val');
      if (styleVal != null) {
        resolvedStyle = ctx.resolveStyle(styleVal);
        headingLevel = resolvedStyle?.headingLevel ?? _headingFromStyleName(styleVal);
        if (resolvedStyle?.align != null) {
          align = resolvedStyle!.align!;
        }
        if (resolvedStyle?.isList == true ||
            RegExp(r'^List(Bullet|Number|Paragraph)', caseSensitive: false)
                .hasMatch(styleVal)) {
          isListItem = true;
        }
        if (resolvedStyle?.numId != null) {
          numId = resolvedStyle!.numId;
        }
      }

      // Outline level explicitly set on paragraph (common in WPS / Chinese Word)
      final outlineLvl = pPr.getElement('outlineLvl', namespace: _wNs);
      final outlineVal = int.tryParse(_attr(outlineLvl, 'val') ?? '');
      if (headingLevel == 0 && outlineVal != null && outlineVal >= 0 && outlineVal <= 5) {
        headingLevel = outlineVal + 1;
      }

      final numPr = pPr.getElement('numPr', namespace: _wNs);
      if (numPr != null) {
        final nId = _attr(numPr.getElement('numId', namespace: _wNs), 'val');
        if (nId != null && nId != '0') {
          isListItem = true;
          numId = nId;
        } else if (nId == null) {
          isListItem = true;
        }
        final ilvl = numPr.getElement('ilvl', namespace: _wNs);
        indentLevel = int.tryParse(_attr(ilvl, 'val') ?? '0') ?? 0;
      }

      final jc = pPr.getElement('jc', namespace: _wNs);
      final jcVal = _attr(jc, 'val');
      if (jcVal != null) {
        align = _parseAlign(jcVal);
      }

      // Spacing (twips: 1pt = 20 twips; line: 240 = single spacing)
      final spacing = pPr.getElement('spacing', namespace: _wNs);
      if (spacing != null) {
        final before = int.tryParse(_attr(spacing, 'before') ?? '');
        final after = int.tryParse(_attr(spacing, 'after') ?? '');
        final line = int.tryParse(_attr(spacing, 'line') ?? '');
        final lineRule = _attr(spacing, 'lineRule');
        if (before != null) spaceBeforePt = before / 20.0;
        if (after != null) spaceAfterPt = after / 20.0;
        if (line != null && (lineRule == null || lineRule == 'auto')) {
          final mult = line / 240.0;
          if (mult >= 1.0 && mult <= 3.0) {
            lineSpacingMultiple = mult;
          }
        }
      }

      // Indentation (twips)
      final ind = pPr.getElement('ind', namespace: _wNs);
      if (ind != null) {
        final firstLine = int.tryParse(_attr(ind, 'firstLine') ?? '');
        if (firstLine != null && firstLine > 0) {
          firstLineIndentPt = firstLine / 20.0;
        }
        final left = int.tryParse(_attr(ind, 'left') ?? _attr(ind, 'start') ?? '');
        if (left != null && left > 0 && indentLevel == 0 && !isListItem) {
          indentLevel = (left / 420).round().clamp(0, 5);
        }
      }

      // Paragraph shading
      final shd = pPr.getElement('shd', namespace: _wNs);
      final fill = _attr(shd, 'fill');
      if (fill != null && fill.toLowerCase() != 'auto' && fill.toLowerCase() != 'ffffff') {
        shadingColorHex = fill;
      }

      // Bottom border (often used as section divider)
      final pBdr = pPr.getElement('pBdr', namespace: _wNs);
      final bottomBdr = pBdr?.getElement('bottom', namespace: _wNs);
      if (bottomBdr != null && _attr(bottomBdr, 'val') != 'none') {
        hasBottomBorder = true;
      }
    }

    if (isListItem) {
      listMarker = ctx.nextListMarker(numId, indentLevel);
    }

    // Traverse child elements in exact document order so hyperlinks, tracked
    // insertions, and runs never get scrambled!
    final runs = <TextRun>[];
    _collectRunsInOrder(
      p,
      ctx,
      runs,
      defaultStyle: resolvedStyle,
      inlineImages: inlineImages,
      align: align,
    );

    return DocParagraph(
      runs: runs,
      headingLevel: headingLevel,
      isListItem: isListItem,
      listMarker: listMarker,
      indentLevel: indentLevel,
      align: align,
      spaceBeforePt: spaceBeforePt,
      spaceAfterPt: spaceAfterPt,
      firstLineIndentPt: firstLineIndentPt,
      lineSpacingMultiple: lineSpacingMultiple,
      shadingColorHex: shadingColorHex,
      hasBottomBorder: hasBottomBorder,
    );
  }

  static void _collectRunsInOrder(
    XmlElement parent,
    _DocxContext ctx,
    List<TextRun> out, {
    _DocxStyle? defaultStyle,
    String? hyperlinkUrl,
    List<ImageBlock>? inlineImages,
    TextAlignKind align = TextAlignKind.left,
  }) {
    for (final child in parent.childElements) {
      switch (child.name.local) {
        case 'r':
          final run = _parseRun(
            child,
            ctx,
            defaultStyle: defaultStyle,
            hyperlinkUrl: hyperlinkUrl,
            inlineImages: inlineImages,
            align: align,
          );
          if (run != null) out.add(run);
          break;
        case 'hyperlink':
          final rId = child.getAttribute('id', namespace: _rNs) ??
              child.getAttribute('r:id');
          final targetUrl = rId != null ? ctx.rels[rId] : null;
          _collectRunsInOrder(
            child,
            ctx,
            out,
            defaultStyle: defaultStyle,
            hyperlinkUrl: targetUrl ?? hyperlinkUrl ?? '',
            inlineImages: inlineImages,
            align: align,
          );
          break;
        case 'ins':
        case 'smartTag':
          _collectRunsInOrder(
            child,
            ctx,
            out,
            defaultStyle: defaultStyle,
            hyperlinkUrl: hyperlinkUrl,
            inlineImages: inlineImages,
            align: align,
          );
          break;
        case 'sdt':
          final sdtContent = child.getElement('sdtContent', namespace: _wNs);
          if (sdtContent != null) {
            _collectRunsInOrder(
              sdtContent,
              ctx,
              out,
              defaultStyle: defaultStyle,
              hyperlinkUrl: hyperlinkUrl,
              inlineImages: inlineImages,
              align: align,
            );
          }
          break;
        // Skip <w:del> (deleted tracked changes) and <w:pPr>
      }
    }
  }

  static TextRun? _parseRun(
    XmlElement r,
    _DocxContext ctx, {
    _DocxStyle? defaultStyle,
    String? hyperlinkUrl,
    List<ImageBlock>? inlineImages,
    TextAlignKind align = TextAlignKind.left,
  }) {
    final buffer = StringBuffer();

    // Preserve exact intra-run order of text, line breaks, tabs, and drawings!
    for (final child in r.childElements) {
      switch (child.name.local) {
        case 't':
        case 'delText':
          buffer.write(child.innerText);
          break;
        case 'br':
        case 'cr':
          buffer.write('\n');
          break;
        case 'tab':
          buffer.write('    ');
          break;
        case 'noBreakHyphen':
          buffer.write('-');
          break;
        case 'drawing':
        case 'pict':
          if (inlineImages != null) {
            final img = _extractImageFromElement(child, ctx, align);
            if (img != null) inlineImages.add(img);
          }
          break;
      }
    }

    if (buffer.isEmpty) return null;

    bool bold = defaultStyle?.bold ?? false;
    bool italic = defaultStyle?.italic ?? false;
    bool underline = hyperlinkUrl != null;
    bool strikethrough = false;
    double? sizePt = defaultStyle?.fontSizePt;
    String? colorHex = defaultStyle?.colorHex;
    String? highlightHex;
    bool isSuperscript = false;
    bool isSubscript = false;

    final rPr = r.getElement('rPr', namespace: _wNs);
    if (rPr != null) {
      if (_hasTag(rPr, 'b')) bold = _flagPresent(rPr, 'b');
      if (_hasTag(rPr, 'i')) italic = _flagPresent(rPr, 'i');
      if (_hasTag(rPr, 'strike') || _hasTag(rPr, 'dstrike')) {
        strikethrough = _flagPresent(rPr, 'strike') || _flagPresent(rPr, 'dstrike');
      }
      final u = rPr.getElement('u', namespace: _wNs);
      if (u != null) {
        final uVal = _attr(u, 'val');
        underline = uVal != 'none';
      }
      final sz = rPr.getElement('sz', namespace: _wNs);
      final szVal = _attr(sz, 'val');
      if (szVal != null) {
        final half = int.tryParse(szVal);
        if (half != null && half > 0) sizePt = half / 2.0;
      }
      final color = rPr.getElement('color', namespace: _wNs);
      final colVal = _attr(color, 'val');
      if (colVal != null && colVal.toLowerCase() != 'auto') {
        colorHex = colVal;
      }
      final hl = rPr.getElement('highlight', namespace: _wNs);
      final hlVal = _attr(hl, 'val');
      if (hlVal != null && hlVal != 'none') {
        highlightHex = _namedHighlightToHex(hlVal);
      } else {
        final shd = rPr.getElement('shd', namespace: _wNs);
        final shdFill = _attr(shd, 'fill');
        if (shdFill != null &&
            shdFill.toLowerCase() != 'auto' &&
            shdFill.toLowerCase() != 'ffffff') {
          highlightHex = shdFill;
        }
      }
      final vertAlign = _attr(rPr.getElement('vertAlign', namespace: _wNs), 'val');
      if (vertAlign == 'superscript') isSuperscript = true;
      if (vertAlign == 'subscript') isSubscript = true;
    }

    if (hyperlinkUrl != null && colorHex == null) {
      colorHex = '1A66CC';
    }

    return TextRun(
      text: buffer.toString(),
      bold: bold,
      italic: italic,
      underline: underline,
      strikethrough: strikethrough,
      fontSizePt: sizePt,
      colorHex: colorHex,
      highlightColorHex: highlightHex,
      isSuperscript: isSuperscript,
      isSubscript: isSubscript,
      hyperlinkUrl: (hyperlinkUrl != null && hyperlinkUrl.isNotEmpty)
          ? hyperlinkUrl
          : null,
    );
  }

  static ImageBlock? _extractImageFromElement(
    XmlElement container,
    _DocxContext ctx,
    TextAlignKind align,
  ) {
    // Look for <a:blip r:embed="rId..."/> or VML <v:imagedata r:id="rId..."/>
    String? rId;
    for (final el in container.descendants.whereType<XmlElement>()) {
      if (el.name.local == 'blip') {
        rId = el.getAttribute('embed', namespace: _rNs) ??
            el.getAttribute('r:embed');
        if (rId != null) break;
      } else if (el.name.local == 'imagedata') {
        rId = el.getAttribute('id', namespace: _rNs) ?? el.getAttribute('r:id');
        if (rId != null) break;
      }
    }
    if (rId == null) return null;
    final target = ctx.rels[rId];
    if (target == null) return null;

    final resolved = _resolveWordTarget(target);
    final file = ctx.archiveByName[_normalizePath(resolved)];
    if (file == null) return null;

    // Skip unsupported vector formats like .emf/.wmf that Flutter cannot decode.
    final lowerName = resolved.toLowerCase();
    if (lowerName.endsWith('.emf') || lowerName.endsWith('.wmf')) return null;

    double? widthPt;
    double? heightPt;
    String? altText;
    for (final el in container.descendants.whereType<XmlElement>()) {
      if (el.name.local == 'extent' && widthPt == null) {
        final cx = double.tryParse(el.getAttribute('cx') ?? '');
        final cy = double.tryParse(el.getAttribute('cy') ?? '');
        if (cx != null && cx > 0) widthPt = cx / 12700.0; // EMU -> pt
        if (cy != null && cy > 0) heightPt = cy / 12700.0;
      } else if (el.name.local == 'docPr' && altText == null) {
        altText = el.getAttribute('descr') ?? el.getAttribute('name');
      }
    }

    return ImageBlock(
      bytes: Uint8List.fromList(file.content as List<int>),
      widthPt: widthPt,
      heightPt: heightPt,
      altText: altText,
      align: align,
    );
  }

  static DocTable _parseTable(XmlElement tbl, _DocxContext ctx) {
    // Parse optional <w:tblGrid><w:gridCol w:w="..."/> for proportional column widths
    List<double>? colRatios;
    final tblGrid = tbl.getElement('tblGrid', namespace: _wNs);
    if (tblGrid != null) {
      final rawWidths = <double>[];
      for (final col in tblGrid.findElements('gridCol', namespace: _wNs)) {
        final w = double.tryParse(_attr(col, 'w') ?? '');
        if (w != null && w > 0) rawWidths.add(w);
      }
      final sum = rawWidths.fold<double>(0, (a, b) => a + b);
      if (sum > 0) {
        colRatios = rawWidths.map((w) => w / sum).toList();
      }
    }

    final rows = <List<List<DocParagraph>>>[];
    final metaRows = <List<DocCellMeta>>[];

    final trList = tbl.findElements('tr', namespace: _wNs).toList();
    for (var rIdx = 0; rIdx < trList.length; rIdx++) {
      final tr = trList[rIdx];
      final trPr = tr.getElement('trPr', namespace: _wNs);
      final isHeaderRow =
          (trPr?.getElement('tblHeader', namespace: _wNs) != null) || rIdx == 0;

      final cells = <List<DocParagraph>>[];
      final cellMetas = <DocCellMeta>[];

      for (final tc in tr.findElements('tc', namespace: _wNs)) {
        final tcPr = tc.getElement('tcPr', namespace: _wNs);
        final gridSpan =
            int.tryParse(_attr(tcPr?.getElement('gridSpan', namespace: _wNs), 'val') ?? '1') ?? 1;
        final vMergeEl = tcPr?.getElement('vMerge', namespace: _wNs);
        final vMergeVal = _attr(vMergeEl, 'val');
        final isVMergeContinue = vMergeEl != null && vMergeVal != 'restart';
        final shdFill = _attr(tcPr?.getElement('shd', namespace: _wNs), 'fill');
        final shadingHex = (shdFill != null &&
                shdFill.toLowerCase() != 'auto' &&
                shdFill.toLowerCase() != 'ffffff')
            ? shdFill
            : null;

        final paras = <DocParagraph>[];
        for (final p in tc.findElements('p', namespace: _wNs)) {
          paras.add(_parseParagraph(p, ctx));
        }
        cells.add(paras);
        cellMetas.add(
          DocCellMeta(
            colSpan: gridSpan < 1 ? 1 : gridSpan,
            isMergedContinuation: isVMergeContinue,
            shadingHex: shadingHex,
            isHeader: isHeaderRow,
          ),
        );
      }
      rows.add(cells);
      metaRows.add(cellMetas);
    }

    return DocTable(
      rows: rows,
      cellMeta: metaRows,
      columnWidthRatios: colRatios,
    );
  }

  // ---- Styles, Relationships, and Numbering parsers ----

  static Map<String, _DocxStyle> _parseStyles(ArchiveFile? entry) {
    final map = <String, _DocxStyle>{};
    if (entry == null) return map;
    try {
      final xmlStr = utf8.decode(entry.content as List<int>, allowMalformed: true);
      final doc = XmlDocument.parse(xmlStr);
      for (final st in doc.findAllElements('style', namespace: _wNs)) {
        final id = _attr(st, 'styleId');
        if (id == null) continue;
        final name = _attr(st.getElement('name', namespace: _wNs), 'val');
        final basedOn = _attr(st.getElement('basedOn', namespace: _wNs), 'val');

        final pPr = st.getElement('pPr', namespace: _wNs);
        int headingLevel = _headingFromStyleName(name ?? id);
        final outlineLvl = int.tryParse(
          _attr(pPr?.getElement('outlineLvl', namespace: _wNs), 'val') ?? '',
        );
        if (headingLevel == 0 &&
            outlineLvl != null &&
            outlineLvl >= 0 &&
            outlineLvl <= 5) {
          headingLevel = outlineLvl + 1;
        }
        final jcVal = _attr(pPr?.getElement('jc', namespace: _wNs), 'val');
        final align = jcVal != null ? _parseAlign(jcVal) : null;
        final numId = _attr(
          pPr?.getElement('numPr', namespace: _wNs)?.getElement('numId', namespace: _wNs),
          'val',
        );
        final isList = (numId != null && numId != '0') ||
            RegExp(r'list', caseSensitive: false).hasMatch(name ?? '');

        final rPr = st.getElement('rPr', namespace: _wNs);
        bool? bold;
        bool? italic;
        double? fontSizePt;
        String? colorHex;
        if (rPr != null) {
          if (_hasTag(rPr, 'b')) bold = _flagPresent(rPr, 'b');
          if (_hasTag(rPr, 'i')) italic = _flagPresent(rPr, 'i');
          final sz = int.tryParse(_attr(rPr.getElement('sz', namespace: _wNs), 'val') ?? '');
          if (sz != null && sz > 0) fontSizePt = sz / 2.0;
          final col = _attr(rPr.getElement('color', namespace: _wNs), 'val');
          if (col != null && col.toLowerCase() != 'auto') colorHex = col;
        }

        map[id] = _DocxStyle(
          id: id,
          basedOn: basedOn,
          headingLevel: headingLevel,
          align: align,
          isList: isList,
          numId: numId,
          bold: bold,
          italic: italic,
          fontSizePt: fontSizePt,
          colorHex: colorHex,
        );
      }
    } catch (_) {
      // Malformed styles.xml should not prevent document body rendering.
    }
    return map;
  }

  static Map<String, String> _parseRelationships(ArchiveFile? entry) {
    final rels = <String, String>{};
    if (entry == null) return rels;
    try {
      final xmlStr = utf8.decode(entry.content as List<int>, allowMalformed: true);
      final doc = XmlDocument.parse(xmlStr);
      for (final rel in doc.findAllElements('Relationship', namespace: _pkgRelNs)) {
        final id = rel.getAttribute('Id');
        final target = rel.getAttribute('Target');
        if (id != null && target != null) {
          rels[id] = target;
        }
      }
    } catch (_) {
      // Ignore malformed rels.
    }
    return rels;
  }

  static _NumberingInfo _parseNumbering(ArchiveFile? entry) {
    final abstractFmts = <String, Map<int, String>>{}; // abstractNumId -> {ilvl -> numFmt}
    final numToAbstract = <String, String>{};
    if (entry == null) return _NumberingInfo(abstractFmts, numToAbstract);
    try {
      final xmlStr = utf8.decode(entry.content as List<int>, allowMalformed: true);
      final doc = XmlDocument.parse(xmlStr);
      for (final abs in doc.findAllElements('abstractNum', namespace: _wNs)) {
        final absId = _attr(abs, 'abstractNumId');
        if (absId == null) continue;
        final lvls = <int, String>{};
        for (final lvl in abs.findElements('lvl', namespace: _wNs)) {
          final ilvl = int.tryParse(_attr(lvl, 'ilvl') ?? '0') ?? 0;
          final fmt = _attr(lvl.getElement('numFmt', namespace: _wNs), 'val') ?? 'bullet';
          lvls[ilvl] = fmt;
        }
        abstractFmts[absId] = lvls;
      }
      for (final num in doc.findAllElements('num', namespace: _wNs)) {
        final numId = _attr(num, 'numId');
        final absRef = _attr(num.getElement('abstractNumId', namespace: _wNs), 'val');
        if (numId != null && absRef != null) {
          numToAbstract[numId] = absRef;
        }
      }
    } catch (_) {
      // Ignore malformed numbering.xml.
    }
    return _NumberingInfo(abstractFmts, numToAbstract);
  }

  // ---- Helpers ----

  static int _headingFromStyleName(String name) {
    final clean = name.trim();
    final en = RegExp(r'^heading\s*(\d)$', caseSensitive: false).firstMatch(clean);
    if (en != null) return int.tryParse(en.group(1)!) ?? 0;
    final zh = RegExp(r'^标题\s*(\d)$').firstMatch(clean);
    if (zh != null) return int.tryParse(zh.group(1)!) ?? 0;
    final lower = clean.toLowerCase();
    if (lower == 'title' || clean == '标题') return 1;
    if (lower == 'subtitle' || clean == '副标题') return 2;
    return 0;
  }

  static TextAlignKind _parseAlign(String val) {
    switch (val) {
      case 'center':
        return TextAlignKind.center;
      case 'right':
      case 'end':
        return TextAlignKind.right;
      case 'both':
      case 'distribute':
        return TextAlignKind.justify;
      default:
        return TextAlignKind.left;
    }
  }

  static String? _attr(XmlElement? el, String localName) {
    if (el == null) return null;
    return el.getAttribute(localName, namespace: _wNs) ??
        el.getAttribute('w:$localName') ??
        el.getAttribute(localName);
  }

  static bool _hasTag(XmlElement rPr, String tag) =>
      rPr.getElement(tag, namespace: _wNs) != null;

  static bool _flagPresent(XmlElement rPr, String tag) {
    final el = rPr.getElement(tag, namespace: _wNs);
    if (el == null) return false;
    final val = _attr(el, 'val');
    if (val == null) return true;
    return val == '1' || val.toLowerCase() == 'true';
  }

  static String _normalizePath(String path) {
    var p = path.replaceAll('\\', '/');
    while (p.startsWith('/')) {
      p = p.substring(1);
    }
    return p.toLowerCase();
  }

  static String _resolveWordTarget(String target) {
    if (target.startsWith('/')) return target.substring(1);
    if (target.startsWith('../')) return target.substring(3);
    if (target.startsWith('word/')) return target;
    return 'word/$target';
  }

  static String? _namedHighlightToHex(String name) {
    switch (name.toLowerCase()) {
      case 'yellow':
        return 'FFF59D';
      case 'green':
        return 'C8E6C9';
      case 'cyan':
        return 'B2EBF2';
      case 'magenta':
        return 'F8BBD0';
      case 'red':
        return 'FFCDD2';
      case 'blue':
        return 'BBDEFB';
      case 'lightgray':
        return 'E0E0E0';
      default:
        return null;
    }
  }
}

class _DocxStyle {
  final String id;
  final String? basedOn;
  final int headingLevel;
  final TextAlignKind? align;
  final bool isList;
  final String? numId;
  final bool? bold;
  final bool? italic;
  final double? fontSizePt;
  final String? colorHex;

  const _DocxStyle({
    required this.id,
    this.basedOn,
    this.headingLevel = 0,
    this.align,
    this.isList = false,
    this.numId,
    this.bold,
    this.italic,
    this.fontSizePt,
    this.colorHex,
  });
}

class _NumberingInfo {
  final Map<String, Map<int, String>> abstractFmts;
  final Map<String, String> numToAbstract;

  const _NumberingInfo(this.abstractFmts, this.numToAbstract);

  String formatFor(String? numId, int ilvl) {
    if (numId == null) return 'bullet';
    final absId = numToAbstract[numId];
    if (absId == null) return 'bullet';
    return abstractFmts[absId]?[ilvl] ?? 'bullet';
  }
}

class _DocxContext {
  final Map<String, ArchiveFile> archiveByName;
  final Map<String, _DocxStyle> styles;
  final Map<String, String> rels;
  final _NumberingInfo numbering;
  final Map<String, int> _counters = {};

  _DocxContext({
    required this.archiveByName,
    required this.styles,
    required this.rels,
    required this.numbering,
  });

  _DocxStyle? resolveStyle(String styleId) {
    final chain = <_DocxStyle>[];
    String? cur = styleId;
    final seen = <String>{};
    while (cur != null && seen.add(cur)) {
      final st = styles[cur];
      if (st == null) break;
      chain.add(st);
      cur = st.basedOn;
    }
    if (chain.isEmpty) return null;
    int heading = 0;
    TextAlignKind? align;
    bool isList = false;
    String? numId;
    bool? bold;
    bool? italic;
    double? fontSizePt;
    String? colorHex;
    // Apply from root base style down to child style.
    for (final st in chain.reversed) {
      if (st.headingLevel > 0) heading = st.headingLevel;
      if (st.align != null) align = st.align;
      if (st.isList) isList = true;
      if (st.numId != null) numId = st.numId;
      if (st.bold != null) bold = st.bold;
      if (st.italic != null) italic = st.italic;
      if (st.fontSizePt != null) fontSizePt = st.fontSizePt;
      if (st.colorHex != null) colorHex = st.colorHex;
    }
    return _DocxStyle(
      id: styleId,
      headingLevel: heading,
      align: align,
      isList: isList,
      numId: numId,
      bold: bold,
      italic: italic,
      fontSizePt: fontSizePt,
      colorHex: colorHex,
    );
  }

  String nextListMarker(String? numId, int ilvl) {
    final fmt = numbering.formatFor(numId, ilvl);
    if (fmt == 'bullet' || fmt == 'none') {
      const bullets = ['•', '◦', '▪'];
      return bullets[ilvl % bullets.length];
    }
    final key = '${numId ?? 'default'}:$ilvl';
    final next = (_counters[key] ?? 0) + 1;
    _counters[key] = next;
    // Reset deeper levels whenever a parent level increments.
    _counters.removeWhere((k, _) {
      if (!k.startsWith('${numId ?? 'default'}:')) return false;
      final lvl = int.tryParse(k.split(':').last) ?? 0;
      return lvl > ilvl;
    });
    switch (fmt) {
      case 'lowerLetter':
        return '${String.fromCharCode(96 + ((next - 1) % 26) + 1)})';
      case 'upperLetter':
        return '${String.fromCharCode(64 + ((next - 1) % 26) + 1)}.';
      case 'lowerRoman':
        return '${_toRoman(next).toLowerCase()}.';
      case 'upperRoman':
        return '${_toRoman(next)}.';
      default:
        return '$next.';
    }
  }

  static String _toRoman(int n) {
    if (n <= 0 || n > 3999) return '$n';
    const values = [1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1];
    const syms = ['M', 'CM', 'D', 'CD', 'C', 'XC', 'L', 'XL', 'X', 'IX', 'V', 'IV', 'I'];
    var rem = n;
    final buf = StringBuffer();
    for (var i = 0; i < values.length; i++) {
      while (rem >= values[i]) {
        buf.write(syms[i]);
        rem -= values[i];
      }
    }
    return buf.toString();
  }
}
