import 'package:flutter/material.dart';

import '../models/document_models.dart';
import 'cad_viewer_screen.dart';
import 'pdf_viewer_screen.dart';
import 'ppt_viewer_screen.dart';
import 'sheet_viewer_screen.dart';
import 'word_viewer_screen.dart';

/// Routes a file to the correct viewer screen based on its [DocKind],
/// showing a friendly message for unsupported types.
class DocumentRouter {
  static Widget buildViewer({
    required String filePath,
    required String fileName,
    required DocKind kind,
  }) {
    switch (kind) {
      case DocKind.pdf:
        return PdfViewerScreen(filePath: filePath, fileName: fileName);
      case DocKind.docx:
      case DocKind.doc:
        return WordViewerScreen(
          filePath: filePath,
          fileName: fileName,
          kind: kind,
        );
      case DocKind.xlsx:
      case DocKind.xls:
      case DocKind.csv:
        return SheetViewerScreen(
          filePath: filePath,
          fileName: fileName,
          kind: kind,
        );
      case DocKind.pptx:
      case DocKind.ppt:
        return PptViewerScreen(
          filePath: filePath,
          fileName: fileName,
          kind: kind,
        );
      case DocKind.cad:
        return CadViewerScreen(filePath: filePath, fileName: fileName);
      case DocKind.unknown:
        return _UnsupportedScreen(fileName: fileName);
    }
  }
}

class _UnsupportedScreen extends StatelessWidget {
  final String fileName;

  const _UnsupportedScreen({required this.fileName});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(fileName)),
      body: const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            '暂不支持该文件格式。当前支持 PDF、Word（doc/docx）、Excel（xls/xlsx）、CSV、PowerPoint（ppt/pptx）和 CAD（dwg/dxf/dwt/dws 等）。',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}
