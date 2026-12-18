// Integration-style unit tests that exercise every document parser against
// real sample files plus regression tests for the new mobile formatting &
// parser bug fixes.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:no_ad_office/models/document_models.dart';
import 'package:no_ad_office/parsers/csv_parser.dart';
import 'package:no_ad_office/parsers/docx_parser.dart';
import 'package:no_ad_office/parsers/legacy_binary_text_extractor.dart';
import 'package:no_ad_office/parsers/pptx_parser.dart';
import 'package:no_ad_office/parsers/xls_parser.dart';
import 'package:no_ad_office/parsers/xlsx_parser.dart';

void main() {
  final assetsDir = Directory('test_assets');

  test('DocxParser extracts headings, runs with bold/italic, list items and a table', () {
    final bytes = File('${assetsDir.path}/sample.docx').readAsBytesSync();
    final doc = DocxParser.parse(bytes);

    final paragraphBlocks =
        doc.blocks.whereType<ParagraphBlock>().map((b) => b.paragraph).toList();
    final tableBlocks =
        doc.blocks.whereType<TableBlock>().map((b) => b.table).toList();

    expect(
      paragraphBlocks.any((p) => p.headingLevel == 1 && p.plainText.contains('测试文档标题')),
      isTrue,
    );
    expect(
      paragraphBlocks.any((p) => p.headingLevel == 2 && p.plainText.contains('二级标题')),
      isTrue,
    );

    final boldRunParagraph =
        paragraphBlocks.firstWhere((p) => p.plainText.contains('加粗文本'));
    expect(boldRunParagraph.runs.any((r) => r.bold && r.text == '加粗文本'), isTrue);
    expect(boldRunParagraph.runs.any((r) => r.italic && r.text == '斜体文本'), isTrue);

    expect(paragraphBlocks.where((p) => p.isListItem).length, 2);

    expect(tableBlocks, isNotEmpty);
    final table = tableBlocks.first;
    expect(table.rows.length, 2);
    expect(table.rows[0][0][0].plainText, '姓名');
    expect(table.rows[1][1][0].plainText, '30');
  });

  test('DocxParser preserves inline hyperlink & break ordering and Chinese styles.xml headings', () {
    final archive = Archive();
    const stylesXml = '''<?xml version="1.0" encoding="UTF-8"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:style w:type="paragraph" w:styleId="a3">
    <w:name w:val="heading 1"/>
  </w:style>
</w:styles>''';
    const docXml = '''<?xml version="1.0" encoding="UTF-8"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
            xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <w:body>
    <w:p>
      <w:pPr><w:pStyle w:val="a3"/></w:pPr>
      <w:r><w:t>中文一级标题</w:t></w:r>
    </w:p>
    <w:p>
      <w:r><w:t>请点击</w:t></w:r>
      <w:hyperlink r:id="rId1"><w:r><w:t>这里</w:t></w:r></w:hyperlink>
      <w:r><w:t>查看</w:t><w:br/><w:t>第二行</w:t></w:r>
    </w:p>
  </w:body>
</w:document>''';
    archive.addFile(ArchiveFile('word/styles.xml', stylesXml.length, utf8.encode(stylesXml)));
    archive.addFile(ArchiveFile('word/document.xml', docXml.length, utf8.encode(docXml)));
    final zipBytes = Uint8List.fromList(ZipEncoder().encode(archive)!);

    final doc = DocxParser.parse(zipBytes);
    final paras = doc.blocks.whereType<ParagraphBlock>().map((b) => b.paragraph).toList();
    expect(paras[0].headingLevel, 1);
    expect(paras[0].plainText, '中文一级标题');
    expect(paras[1].plainText, '请点击这里查看\n第二行');
  });

  test('PptxParser extracts slide titles/body text and slide dimensions', () {
    final bytes = File('${assetsDir.path}/sample.pptx').readAsBytesSync();
    final pres = PptxParser.parse(bytes);

    expect(pres.slides.length, 2);
    expect(pres.slideWidthEmu, 9144000);
    expect(pres.slideHeightEmu, 6858000);

    final slide1Text = pres.slides[0].textBoxes
        .map((b) => b.paragraphs.map((p) => p.plainText).join('\n'))
        .join('\n');
    expect(slide1Text, contains('幻灯片标题一'));
    expect(slide1Text, contains('第一条要点'));
    expect(slide1Text, contains('第二条要点'));

    final slide2Text = pres.slides[1].textBoxes
        .map((b) => b.paragraphs.map((p) => p.plainText).join('\n'))
        .join('\n');
    expect(slide2Text, contains('幻灯片标题二'));
    expect(slide2Text, contains('介绍内容示例文本'));
  });

  test('XlsxParser reconstructs sheet names, header row and typed cell values', () {
    final bytes = File('${assetsDir.path}/sample.xlsx').readAsBytesSync();
    final doc = XlsxParser.parse(bytes);

    expect(doc.sheets.map((s) => s.name), containsAll(['Sheet1', 'Sheet2']));
    final sheet1 = doc.sheets.firstWhere((s) => s.name == 'Sheet1');
    expect(sheet1.rows[0], ['姓名', '年龄', '入职日期']);
    expect(sheet1.rows[1][0], '张三');
    expect(sheet1.rows[1][1], '30');
    expect(sheet1.rows[2][1], '25.5');

    final sheet2 = doc.sheets.firstWhere((s) => s.name == 'Sheet2');
    expect(sheet2.rows[0], ['Hello', 'World']);
  });

  test('CsvParser handles UTF-8, BOM, comma delimiter, and quoted fields containing commas', () {
    final bytes = File('${assetsDir.path}/sample.csv').readAsBytesSync();
    final doc = CsvParser.parse(bytes);

    final rows = doc.sheets.single.rows;
    expect(rows[0], ['姓名', '年龄', '城市']);
    expect(rows[1], ['张三', '30', '北京']);
    expect(rows[3], ['王, 五', '28', '深圳']);

    // Verify UTF-8 BOM stripping and escaped quotes
    final bomBytes = Uint8List.fromList(
      utf8.encode('\uFEFF"标题A";"标题B"\r\n"含""引号""";"第二列"\r\n'),
    );
    final bomDoc = CsvParser.parse(bomBytes);
    expect(bomDoc.sheets.single.rows[0], ['标题A', '标题B']);
    expect(bomDoc.sheets.single.rows[1], ['含"引号"', '第二列']);
  });

  test('XlsParser (legacy .xls BIFF8) recovers 2D rows/numbers and flags compatibility mode', () {
    final bytes = File('${assetsDir.path}/sample.xls').readAsBytesSync();
    final doc = XlsParser.parse(bytes);

    expect(doc.isBestEffort, isTrue);
    expect(doc.warning, isNotNull);
    final allText = doc.sheets.single.rows.map((r) => r.join(' ')).join('\n');
    expect(allText, contains('姓名'));
    expect(allText, contains('张三'));
  });

  test('LegacyBinaryTextExtractor recovers UTF-16LE text runs from a synthetic OLE-like blob', () {
    final bytes = File('${assetsDir.path}/legacy_fake.bin').readAsBytesSync();
    final paragraphs = LegacyBinaryTextExtractor.extractParagraphs(bytes);

    final joined = paragraphs.join('\n');
    expect(joined, contains('这是第一段可提取文本'));
    expect(joined, contains('This is the second recoverable paragraph.'));
    expect(joined, contains('第三段'));
  });

  test('docKindFromExtension maps all supported extensions correctly', () {
    expect(docKindFromExtension('pdf'), DocKind.pdf);
    expect(docKindFromExtension('DOCX'), DocKind.docx);
    expect(docKindFromExtension('doc'), DocKind.doc);
    expect(docKindFromExtension('xlsx'), DocKind.xlsx);
    expect(docKindFromExtension('xls'), DocKind.xls);
    expect(docKindFromExtension('csv'), DocKind.csv);
    expect(docKindFromExtension('pptx'), DocKind.pptx);
    expect(docKindFromExtension('ppt'), DocKind.ppt);
    expect(docKindFromExtension('dwg'), DocKind.cad);
    expect(docKindFromExtension('DXF'), DocKind.cad);
    expect(docKindFromExtension('step'), DocKind.cad);
    expect(docKindFromExtension('txt'), DocKind.unknown);
  });
}
