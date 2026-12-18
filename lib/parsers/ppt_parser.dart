import 'dart:typed_data';

import '../models/document_models.dart';
import 'legacy_binary_text_extractor.dart';
import 'ole2_reader.dart';

/// Best-effort parser for legacy binary `.ppt` (PowerPoint 97-2003) files.
///
/// Parses the OLE2 `PowerPoint Document` record stream to recover actual
/// per-slide text atoms (`TextCharsAtom` 0x0FA0 / `TextBytesAtom` 0x0FA8)
/// grouped by `Slide` containers (0x03EE), falling back to UTF-16LE heuristic
/// extraction if the stream structure cannot be decoded.
class PptParser {
  static Presentation parse(Uint8List bytes) {
    final ole = Ole2Reader.tryParse(bytes);
    final pptStream = ole?.stream('PowerPoint Document');
    if (pptStream != null && pptStream.isNotEmpty) {
      final slides = _parsePptRecordStream(pptStream);
      if (slides.isNotEmpty) {
        return Presentation(
          slides: slides,
          slideWidthEmu: 9144000,
          slideHeightEmu: 5143500,
          isBestEffort: true,
          warning: '这是旧版 .ppt 二进制格式，已提取分页文本内容预览；'
              '复杂版式、图片与动画未能还原，建议转换为 .pptx 查看完整效果。',
        );
      }
    }

    final paragraphs = LegacyBinaryTextExtractor.extractParagraphs(bytes);
    if (paragraphs.isEmpty) {
      throw const FormatException('未能从该 .ppt 文件中提取到可识别的文本内容');
    }
    final slide = Slide(
      index: 1,
      textBoxes: [
        for (final text in paragraphs)
          SlideTextBox(paragraphs: [DocParagraph(runs: [TextRun(text: text)])]),
      ],
    );
    return Presentation(
      slides: [slide],
      slideWidthEmu: 9144000,
      slideHeightEmu: 5143500,
      isBestEffort: true,
      warning: '这是旧版 .ppt 二进制格式，当前以兼容模式提取纯文本预览，'
          '幻灯片分页、版式、图片等信息未能还原。建议转换为 .pptx 后查看完整效果。',
    );
  }

  static List<Slide> _parsePptRecordStream(Uint8List data) {
    final bd = ByteData.sublistView(data);
    final slideTexts = <List<String>>[];

    void walk(int start, int end, List<String>? currentSlideTexts) {
      var pos = start;
      while (pos + 8 <= end) {
        final verInst = bd.getUint16(pos, Endian.little);
        final recVer = verInst & 0x0F;
        final recType = bd.getUint16(pos + 2, Endian.little);
        final recLen = bd.getUint32(pos + 4, Endian.little);
        final bodyStart = pos + 8;
        final bodyEnd = bodyStart + recLen;
        if (bodyEnd > end || recLen > data.length) break;

        if (recType == 0x03EE && recVer == 0x0F) {
          // Slide container
          final bucket = <String>[];
          walk(bodyStart, bodyEnd, bucket);
          if (bucket.isNotEmpty) slideTexts.add(bucket);
        } else if (recVer == 0x0F) {
          // Other container record — recurse
          walk(bodyStart, bodyEnd, currentSlideTexts);
        } else if (currentSlideTexts != null) {
          if (recType == 0x0FA0 && recLen >= 2) {
            // TextCharsAtom (UTF-16LE)
            final buf = StringBuffer();
            for (var i = bodyStart; i + 1 < bodyEnd; i += 2) {
              final u = data[i] | (data[i + 1] << 8);
              buf.writeCharCode(u == 0x0D || u == 0x0B ? 0x0A : u);
            }
            final text = buf.toString().trim();
            if (text.isNotEmpty) currentSlideTexts.add(text);
          } else if (recType == 0x0FA8 && recLen >= 1) {
            // TextBytesAtom (Latin-1)
            final buf = StringBuffer();
            for (var i = bodyStart; i < bodyEnd; i++) {
              final b = data[i];
              buf.writeCharCode(b == 0x0D || b == 0x0B ? 0x0A : b);
            }
            final text = buf.toString().trim();
            if (text.isNotEmpty) currentSlideTexts.add(text);
          }
        }
        pos = bodyEnd;
      }
    }

    try {
      walk(0, data.length, null);
    } catch (_) {
      return const [];
    }

    final slides = <Slide>[];
    for (var i = 0; i < slideTexts.length; i++) {
      final boxes = <SlideTextBox>[];
      for (var j = 0; j < slideTexts[i].length; j++) {
        final lines = slideTexts[i][j]
            .split('\n')
            .map((l) => l.trim())
            .where((l) => l.isNotEmpty)
            .toList();
        if (lines.isEmpty) continue;
        boxes.add(
          SlideTextBox(
            isTitle: j == 0,
            paragraphs: [
              for (final line in lines)
                DocParagraph(
                  headingLevel: j == 0 ? 1 : 0,
                  runs: [TextRun(text: line, bold: j == 0)],
                ),
            ],
          ),
        );
      }
      if (boxes.isNotEmpty) {
        slides.add(Slide(index: slides.length + 1, textBoxes: boxes));
      }
    }
    return slides;
  }
}
