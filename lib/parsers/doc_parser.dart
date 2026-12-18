import 'dart:typed_data';

import '../models/document_models.dart';
import 'legacy_binary_text_extractor.dart';
import 'ole2_reader.dart';

/// Best-effort parser for legacy binary `.doc` (Word 97-2003) files.
///
/// Extracts text directly from the OLE2 `WordDocument` stream when present
/// (filtering out OLE2 container headers, SummaryInformation, and font/style
/// metadata noise), falling back to raw-buffer extraction for non-OLE blobs.
class DocParser {
  static WordDocument parse(Uint8List bytes) {
    List<String> paragraphs = const [];
    final ole = Ole2Reader.tryParse(bytes);
    final wordStream = ole?.stream('WordDocument');
    if (wordStream != null && wordStream.isNotEmpty) {
      paragraphs = LegacyBinaryTextExtractor.extractParagraphs(wordStream);
    }
    if (paragraphs.isEmpty) {
      paragraphs = LegacyBinaryTextExtractor.extractParagraphs(bytes);
    }
    if (paragraphs.isEmpty) {
      throw const FormatException('未能从该 .doc 文件中提取到可识别的文本内容');
    }

    final blocks = <DocBlock>[
      for (final text in paragraphs)
        ParagraphBlock(DocParagraph(runs: [TextRun(text: text)])),
    ];
    return WordDocument(
      blocks: blocks,
      isBestEffort: true,
      warning: '这是旧版 .doc 二进制格式，当前以兼容模式提取纯文本预览，'
          '排版、图片、表格等格式信息未能完整还原。建议转换为 .docx 后查看完整效果。',
    );
  }
}
