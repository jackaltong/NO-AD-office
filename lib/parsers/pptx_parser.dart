import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../models/document_models.dart';
import 'xml_helpers.dart';

/// Rich parser for `.pptx` (OOXML PresentationML) files.
///
/// Features:
/// - True slide order via `ppt/presentation.xml` `<p:sldIdLst>` + rels
/// - Normalized shape bounds (`<a:xfrm>`) for canvas layout reconstruction
/// - Recursive nested `<p:grpSp>` traversal with group coordinate transform
/// - Embedded slide images (`<p:pic>`), slide tables (`<a:tbl>`), and backgrounds
/// - Speaker notes extracted from `ppt/notesSlides/notesSlideN.xml`
class PptxParser {
  static const _aNs = 'http://schemas.openxmlformats.org/drawingml/2006/main';
  static const _pNs = 'http://schemas.openxmlformats.org/presentationml/2006/main';
  static const _rNs =
      'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  static const _pkgRelNs =
      'http://schemas.openxmlformats.org/package/2006/relationships';

  static Presentation parse(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final byName = <String, ArchiveFile>{};
    for (final f in archive.files) {
      if (f.isFile) byName[_normalize(f.name)] = f;
    }

    double widthEmu = 9144000;
    double heightEmu = 5143500;
    final orderedSlidePaths = <String>[];

    final presRels = _parseRels(byName['ppt/_rels/presentation.xml.rels']);
    final presentationEntry = byName['ppt/presentation.xml'];
    if (presentationEntry != null) {
      final xmlStr =
          utf8.decode(presentationEntry.content as List<int>, allowMalformed: true);
      final doc = XmlDocument.parse(xmlStr);
      final sldSz = doc.findAllElements('sldSz', namespace: _pNs).firstOrNull;
      if (sldSz != null) {
        final cx = sldSz.getAttribute('cx');
        final cy = sldSz.getAttribute('cy');
        if (cx != null) widthEmu = double.tryParse(cx) ?? widthEmu;
        if (cy != null) heightEmu = double.tryParse(cy) ?? heightEmu;
      }

      // Extract true slide playback order from <p:sldIdLst>
      final sldIdLst =
          doc.findAllElements('sldIdLst', namespace: _pNs).firstOrNull;
      if (sldIdLst != null) {
        for (final sldId in sldIdLst.findElements('sldId', namespace: _pNs)) {
          final rId = sldId.getAttribute('id', namespace: _rNs) ??
              sldId.getAttribute('r:id');
          final target = rId != null ? presRels[rId] : null;
          if (target != null) {
            orderedSlidePaths.add(_resolveTarget('ppt', target));
          }
        }
      }
    }

    // Fallback to natural filename sort if presentation.xml / rels lacked order.
    final slideEntries = <MapEntry<String, ArchiveFile>>[];
    if (orderedSlidePaths.isNotEmpty) {
      for (final path in orderedSlidePaths) {
        final norm = _normalize(path);
        final entry = byName[norm];
        if (entry != null) slideEntries.add(MapEntry(norm, entry));
      }
    }
    if (slideEntries.isEmpty) {
      final fallback = archive.files
          .where((f) => RegExp(r'^ppt/slides/slide\d+\.xml$', caseSensitive: false)
              .hasMatch(f.name))
          .toList()
        ..sort((a, b) {
          final na = int.parse(RegExp(r'(\d+)').firstMatch(a.name)!.group(1)!);
          final nb = int.parse(RegExp(r'(\d+)').firstMatch(b.name)!.group(1)!);
          return na.compareTo(nb);
        });
      for (final f in fallback) {
        slideEntries.add(MapEntry(_normalize(f.name), f));
      }
    }

    if (slideEntries.isEmpty) {
      throw const FormatException('未在该 pptx 文件中找到任何幻灯片 (ppt/slides/slideN.xml)');
    }

    final slides = <Slide>[];
    for (var i = 0; i < slideEntries.length; i++) {
      final slidePath = slideEntries[i].key;
      final entry = slideEntries[i].value;
      final xmlStr =
          utf8.decode(entry.content as List<int>, allowMalformed: true);
      XmlDocument slideDoc;
      try {
        slideDoc = XmlDocument.parse(xmlStr);
      } catch (_) {
        continue;
      }

      final relsPath = _relsPathFor(slidePath);
      final slideRels = _parseRels(byName[relsPath]);
      final slideDir = slidePath.contains('/')
          ? slidePath.substring(0, slidePath.lastIndexOf('/'))
          : 'ppt/slides';

      final bgColor = _extractBackgroundColor(slideDoc);
      final bgImage = _extractBackgroundImage(slideDoc, slideRels, slideDir, byName);
      final notes = _extractNotes(slideRels, slideDir, byName);

      final textBoxes = <SlideTextBox>[];
      final images = <SlideImage>[];
      final tables = <SlideTable>[];

      final spTree =
          slideDoc.findAllElements('spTree', namespace: _pNs).firstOrNull;
      if (spTree != null) {
        _extractShapesRecursive(
          container: spTree,
          slideW: widthEmu,
          slideH: heightEmu,
          slideRels: slideRels,
          slideDir: slideDir,
          byName: byName,
          textBoxes: textBoxes,
          images: images,
          tables: tables,
          parentTransform: null,
        );
      }

      slides.add(
        Slide(
          index: i + 1,
          textBoxes: textBoxes,
          images: images,
          tables: tables,
          backgroundColorHex: bgColor,
          backgroundImageBytes: bgImage,
          notes: notes,
        ),
      );
    }

    return Presentation(
      slides: slides,
      slideWidthEmu: widthEmu,
      slideHeightEmu: heightEmu,
    );
  }

  static void _extractShapesRecursive({
    required XmlElement container,
    required double slideW,
    required double slideH,
    required Map<String, String> slideRels,
    required String slideDir,
    required Map<String, ArchiveFile> byName,
    required List<SlideTextBox> textBoxes,
    required List<SlideImage> images,
    required List<SlideTable> tables,
    required _GroupTransform? parentTransform,
  }) {
    for (final child in container.childElements) {
      switch (child.name.local) {
        case 'sp':
          final txBody = child.getElement('txBody', namespace: _pNs);
          if (txBody == null) break;
          final ph = child
              .getElement('nvSpPr', namespace: _pNs)
              ?.getElement('nvPr', namespace: _pNs)
              ?.getElement('ph', namespace: _pNs);
          final phType = ph?.getAttribute('type') ?? '';
          final isTitle = phType == 'title' || phType == 'ctrTitle';

          final spPr = child.getElement('spPr', namespace: _pNs);
          final rawBounds = _parseXfrm(spPr?.getElement('xfrm', namespace: _aNs));
          final normRect = _toNormalizedRect(rawBounds, slideW, slideH, parentTransform);

          final fillColor = _solidFillColor(spPr);
          final borderColor = _solidFillColor(spPr?.getElement('ln', namespace: _aNs));

          final paragraphs = <DocParagraph>[];
          for (final aP in txBody.findElements('p', namespace: _aNs)) {
            paragraphs.add(_parseParagraph(aP, isTitle: isTitle));
          }
          if (paragraphs.any((p) => p.plainText.trim().isNotEmpty)) {
            textBoxes.add(
              SlideTextBox(
                paragraphs: paragraphs,
                bounds: normRect,
                fillColorHex: fillColor,
                borderColorHex: borderColor,
                isTitle: isTitle,
              ),
            );
          }
          break;

        case 'pic':
          final blipFill = child.getElement('blipFill', namespace: _pNs);
          final blip = blipFill?.getElement('blip', namespace: _aNs);
          final rId = blip?.getAttribute('embed', namespace: _rNs) ??
              blip?.getAttribute('r:embed');
          if (rId == null) break;
          final target = slideRels[rId];
          if (target == null) break;
          final resolved = _resolveTarget(slideDir, target);
          final lower = resolved.toLowerCase();
          if (lower.endsWith('.emf') || lower.endsWith('.wmf')) break;
          final imgFile = byName[_normalize(resolved)];
          if (imgFile == null) break;

          final spPr = child.getElement('spPr', namespace: _pNs);
          final rawBounds = _parseXfrm(spPr?.getElement('xfrm', namespace: _aNs));
          final normRect = _toNormalizedRect(rawBounds, slideW, slideH, parentTransform);
          final cNvPr = child
              .getElement('nvPicPr', namespace: _pNs)
              ?.getElement('cNvPr', namespace: _pNs);
          final alt = cNvPr?.getAttribute('descr') ?? cNvPr?.getAttribute('name');

          images.add(
            SlideImage(
              bytes: Uint8List.fromList(imgFile.content as List<int>),
              bounds: normRect,
              altText: alt,
            ),
          );
          break;

        case 'graphicFrame':
          final tblEl = child.findAllElements('tbl', namespace: _aNs).firstOrNull;
          if (tblEl == null) break;
          final rawBounds = _parseXfrm(child.getElement('xfrm', namespace: _pNs));
          final normRect = _toNormalizedRect(rawBounds, slideW, slideH, parentTransform);
          final table = _parseDrawingTable(tblEl);
          if (table.rows.isNotEmpty) {
            tables.add(SlideTable(table: table, bounds: normRect));
          }
          break;

        case 'grpSp':
          final grpSpPr = child.getElement('grpSpPr', namespace: _pNs);
          final xfrm = grpSpPr?.getElement('xfrm', namespace: _aNs);
          final grpTransform = _parseGroupTransform(xfrm, parentTransform);
          _extractShapesRecursive(
            container: child,
            slideW: slideW,
            slideH: slideH,
            slideRels: slideRels,
            slideDir: slideDir,
            byName: byName,
            textBoxes: textBoxes,
            images: images,
            tables: tables,
            parentTransform: grpTransform,
          );
          break;
      }
    }
  }

  static DocTable _parseDrawingTable(XmlElement tblEl) {
    final rows = <List<List<DocParagraph>>>[];
    final metaRows = <List<DocCellMeta>>[];
    final trList = tblEl.findElements('tr', namespace: _aNs).toList();
    for (var rIdx = 0; rIdx < trList.length; rIdx++) {
      final cells = <List<DocParagraph>>[];
      final metas = <DocCellMeta>[];
      for (final tc in trList[rIdx].findElements('tc', namespace: _aNs)) {
        final txBody = tc.getElement('txBody', namespace: _aNs);
        final paras = <DocParagraph>[];
        if (txBody != null) {
          for (final aP in txBody.findElements('p', namespace: _aNs)) {
            paras.add(_parseParagraph(aP));
          }
        }
        final gridSpan = int.tryParse(tc.getAttribute('gridSpan') ?? '1') ?? 1;
        final hMerge = tc.getAttribute('hMerge') == '1';
        final vMerge = tc.getAttribute('vMerge') == '1';
        final tcPr = tc.getElement('tcPr', namespace: _aNs);
        final fill = _solidFillColor(tcPr);

        cells.add(paras);
        metas.add(
          DocCellMeta(
            colSpan: gridSpan < 1 ? 1 : gridSpan,
            isMergedContinuation: hMerge || vMerge,
            shadingHex: fill,
            isHeader: rIdx == 0,
          ),
        );
      }
      if (cells.isNotEmpty) {
        rows.add(cells);
        metaRows.add(metas);
      }
    }
    return DocTable(rows: rows, cellMeta: metaRows);
  }

  static DocParagraph _parseParagraph(XmlElement aP, {bool isTitle = false}) {
    TextAlignKind align = TextAlignKind.left;
    final pPr = aP.getElement('pPr', namespace: _aNs);
    switch (pPr?.getAttribute('algn')) {
      case 'ctr':
        align = TextAlignKind.center;
        break;
      case 'r':
        align = TextAlignKind.right;
        break;
      case 'just':
        align = TextAlignKind.justify;
        break;
    }
    final lvlAttr = pPr?.getAttribute('lvl');
    final indentLevel = int.tryParse(lvlAttr ?? '0') ?? 0;
    final buChar = pPr?.getElement('buChar', namespace: _aNs);
    final buAutoNum = pPr?.getElement('buAutoNum', namespace: _aNs);
    final buNone = pPr?.getElement('buNone', namespace: _aNs);
    final isListItem =
        buNone == null && (buChar != null || buAutoNum != null);
    final listMarker = buChar?.getAttribute('char') ?? (isListItem ? '•' : null);

    final runs = <TextRun>[];
    for (final child in aP.childElements) {
      if (child.name.local == 'r' || child.name.local == 'fld') {
        final tEl = child.getElement('t', namespace: _aNs);
        final text = tEl?.innerText ?? '';
        if (text.isEmpty) continue;
        final rPr = child.getElement('rPr', namespace: _aNs);
        final bold = rPr?.getAttribute('b') == '1' || isTitle;
        final italic = rPr?.getAttribute('i') == '1';
        final underline =
            rPr?.getAttribute('u') != null && rPr?.getAttribute('u') != 'none';
        final strike = rPr?.getAttribute('strike') != null &&
            rPr?.getAttribute('strike') != 'noStrike';
        double? sizePt;
        final szAttr = rPr?.getAttribute('sz');
        if (szAttr != null) {
          final hundredths = int.tryParse(szAttr);
          if (hundredths != null && hundredths > 0) sizePt = hundredths / 100.0;
        }
        final colorHex = _solidFillColor(rPr);

        runs.add(
          TextRun(
            text: text,
            bold: bold,
            italic: italic,
            underline: underline,
            strikethrough: strike,
            fontSizePt: sizePt,
            colorHex: colorHex,
          ),
        );
      } else if (child.name.local == 'br') {
        runs.add(const TextRun(text: '\n'));
      }
    }

    return DocParagraph(
      runs: runs,
      headingLevel: isTitle ? 1 : 0,
      isListItem: isListItem,
      listMarker: listMarker,
      indentLevel: indentLevel,
      align: align,
    );
  }

  static String? _extractBackgroundColor(XmlDocument slideDoc) {
    final bg = slideDoc.findAllElements('bg', namespace: _pNs).firstOrNull;
    if (bg == null) return null;
    final bgPr = bg.getElement('bgPr', namespace: _pNs);
    return _solidFillColor(bgPr);
  }

  static Uint8List? _extractBackgroundImage(
    XmlDocument slideDoc,
    Map<String, String> slideRels,
    String slideDir,
    Map<String, ArchiveFile> byName,
  ) {
    final bg = slideDoc.findAllElements('bg', namespace: _pNs).firstOrNull;
    final blip = bg
        ?.getElement('bgPr', namespace: _pNs)
        ?.getElement('blipFill', namespace: _aNs)
        ?.getElement('blip', namespace: _aNs);
    final rId = blip?.getAttribute('embed', namespace: _rNs) ??
        blip?.getAttribute('r:embed');
    if (rId == null) return null;
    final target = slideRels[rId];
    if (target == null) return null;
    final resolved = _resolveTarget(slideDir, target);
    final file = byName[_normalize(resolved)];
    if (file == null) return null;
    return Uint8List.fromList(file.content as List<int>);
  }

  static String? _extractNotes(
    Map<String, String> slideRels,
    String slideDir,
    Map<String, ArchiveFile> byName,
  ) {
    for (final target in slideRels.values) {
      if (!target.toLowerCase().contains('notesslide')) continue;
      final resolved = _resolveTarget(slideDir, target);
      final file = byName[_normalize(resolved)];
      if (file == null) continue;
      try {
        final xml = utf8.decode(file.content as List<int>, allowMalformed: true);
        final doc = XmlDocument.parse(xml);
        final lines = <String>[];
        for (final sp in doc.findAllElements('sp', namespace: _pNs)) {
          final ph = sp
              .getElement('nvSpPr', namespace: _pNs)
              ?.getElement('nvPr', namespace: _pNs)
              ?.getElement('ph', namespace: _pNs);
          if (ph?.getAttribute('type') == 'sldNum') continue;
          final txBody = sp.getElement('txBody', namespace: _pNs);
          if (txBody == null) continue;
          for (final p in txBody.findElements('p', namespace: _aNs)) {
            final text =
                p.findAllElements('t', namespace: _aNs).map((e) => e.innerText).join().trim();
            if (text.isNotEmpty) lines.add(text);
          }
        }
        if (lines.isNotEmpty) return lines.join('\n');
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  static String? _solidFillColor(XmlElement? parent) {
    if (parent == null) return null;
    final solidFill = parent.getElement('solidFill', namespace: _aNs);
    if (solidFill == null) return null;
    final srgb = solidFill.getElement('srgbClr', namespace: _aNs);
    final val = srgb?.getAttribute('val');
    if (val != null && val.length == 6) return val;
    final prst = solidFill.getElement('prstClr', namespace: _aNs)?.getAttribute('val');
    if (prst == 'white') return 'FFFFFF';
    if (prst == 'black') return '000000';
    return null;
  }

  static _EmuRect? _parseXfrm(XmlElement? xfrm) {
    if (xfrm == null) return null;
    final off = xfrm.getElement('off', namespace: _aNs);
    final ext = xfrm.getElement('ext', namespace: _aNs);
    if (off == null || ext == null) return null;
    final x = double.tryParse(off.getAttribute('x') ?? '');
    final y = double.tryParse(off.getAttribute('y') ?? '');
    final cx = double.tryParse(ext.getAttribute('cx') ?? '');
    final cy = double.tryParse(ext.getAttribute('cy') ?? '');
    if (x == null || y == null || cx == null || cy == null) return null;
    return _EmuRect(x, y, cx, cy);
  }

  static _GroupTransform? _parseGroupTransform(
    XmlElement? xfrm,
    _GroupTransform? parent,
  ) {
    if (xfrm == null) return parent;
    final off = xfrm.getElement('off', namespace: _aNs);
    final ext = xfrm.getElement('ext', namespace: _aNs);
    final chOff = xfrm.getElement('chOff', namespace: _aNs);
    final chExt = xfrm.getElement('chExt', namespace: _aNs);
    if (off == null || ext == null || chOff == null || chExt == null) return parent;
    final x = double.tryParse(off.getAttribute('x') ?? '') ?? 0;
    final y = double.tryParse(off.getAttribute('y') ?? '') ?? 0;
    final cx = double.tryParse(ext.getAttribute('cx') ?? '') ?? 0;
    final cy = double.tryParse(ext.getAttribute('cy') ?? '') ?? 0;
    final chX = double.tryParse(chOff.getAttribute('x') ?? '') ?? 0;
    final chY = double.tryParse(chOff.getAttribute('y') ?? '') ?? 0;
    final chCx = double.tryParse(chExt.getAttribute('cx') ?? '') ?? 1;
    final chCy = double.tryParse(chExt.getAttribute('cy') ?? '') ?? 1;
    if (cx <= 0 || cy <= 0 || chCx <= 0 || chCy <= 0) return parent;
    return _GroupTransform(
      x: x,
      y: y,
      cx: cx,
      cy: cy,
      chX: chX,
      chY: chY,
      chCx: chCx,
      chCy: chCy,
      parent: parent,
    );
  }

  static SlideRect? _toNormalizedRect(
    _EmuRect? raw,
    double slideW,
    double slideH,
    _GroupTransform? group,
  ) {
    if (raw == null || slideW <= 0 || slideH <= 0) return null;
    var r = raw;
    var g = group;
    while (g != null) {
      r = g.mapChild(r);
      g = g.parent;
    }
    final left = (r.x / slideW).clamp(0.0, 1.0);
    final top = (r.y / slideH).clamp(0.0, 1.0);
    final width = (r.cx / slideW).clamp(0.0, 1.0 - left);
    final height = (r.cy / slideH).clamp(0.0, 1.0 - top);
    if (width <= 0.005 || height <= 0.005) return null;
    return SlideRect(left: left, top: top, width: width, height: height);
  }

  static Map<String, String> _parseRels(ArchiveFile? entry) {
    final map = <String, String>{};
    if (entry == null) return map;
    try {
      final xml = utf8.decode(entry.content as List<int>, allowMalformed: true);
      final doc = XmlDocument.parse(xml);
      for (final rel in doc.findAllElements('Relationship', namespace: _pkgRelNs)) {
        final id = rel.getAttribute('Id');
        final target = rel.getAttribute('Target');
        if (id != null && target != null) map[id] = target;
      }
    } catch (_) {
      // Ignore malformed rels.
    }
    return map;
  }

  static String _relsPathFor(String partPath) {
    final idx = partPath.lastIndexOf('/');
    if (idx < 0) return '_rels/$partPath.rels';
    final dir = partPath.substring(0, idx);
    final file = partPath.substring(idx + 1);
    return '$dir/_rels/$file.rels';
  }

  static String _resolveTarget(String baseDir, String target) {
    var clean = target.replaceAll('\\', '/');
    if (clean.startsWith('/')) return clean.substring(1);
    final parts = baseDir.split('/').where((s) => s.isNotEmpty).toList();
    for (final seg in clean.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else {
        parts.add(seg);
      }
    }
    return parts.join('/');
  }

  static String _normalize(String path) {
    var p = path.replaceAll('\\', '/');
    while (p.startsWith('/')) {
      p = p.substring(1);
    }
    return p.toLowerCase();
  }
}

class _EmuRect {
  final double x;
  final double y;
  final double cx;
  final double cy;
  const _EmuRect(this.x, this.y, this.cx, this.cy);
}

class _GroupTransform {
  final double x, y, cx, cy;
  final double chX, chY, chCx, chCy;
  final _GroupTransform? parent;

  const _GroupTransform({
    required this.x,
    required this.y,
    required this.cx,
    required this.cy,
    required this.chX,
    required this.chY,
    required this.chCx,
    required this.chCy,
    this.parent,
  });

  _EmuRect mapChild(_EmuRect child) {
    final sx = cx / chCx;
    final sy = cy / chCy;
    return _EmuRect(
      x + (child.x - chX) * sx,
      y + (child.y - chY) * sy,
      child.cx * sx,
      child.cy * sy,
    );
  }
}
