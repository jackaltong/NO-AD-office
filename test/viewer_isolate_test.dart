// End-to-end widget tests exercising WordViewerScreen, SheetViewerScreen, and
// PptViewerScreen against real files across the real `compute()` isolate
// boundary. Regression guard against capturing State/_AsyncCompleter inside
// an Isolate closure ("Illegal argument in isolate message: _AsyncCompleter").

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:no_ad_office/models/document_models.dart';
import 'package:no_ad_office/screens/ppt_viewer_screen.dart';
import 'package:no_ad_office/screens/sheet_viewer_screen.dart';
import 'package:no_ad_office/screens/word_viewer_screen.dart';

Future<void> _pumpUntilLoaded(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      return;
    }
  }
}

void main() {
  testWidgets('WordViewerScreen parses sample.docx in isolate without error', (
    WidgetTester tester,
  ) async {
    final path = File('test_assets/sample.docx').absolute.path;
    await tester.pumpWidget(
      MaterialApp(
        home: WordViewerScreen(
          filePath: path,
          fileName: 'sample.docx',
          kind: DocKind.docx,
        ),
      ),
    );
    await _pumpUntilLoaded(tester);
    await tester.pumpAndSettle();

    expect(find.text('无法打开该文件'), findsNothing);
    expect(find.textContaining('测试文档标题', findRichText: true), findsWidgets);
  });

  testWidgets('SheetViewerScreen parses sample.xlsx in isolate without error', (
    WidgetTester tester,
  ) async {
    final path = File('test_assets/sample.xlsx').absolute.path;
    await tester.pumpWidget(
      MaterialApp(
        home: SheetViewerScreen(
          filePath: path,
          fileName: 'sample.xlsx',
          kind: DocKind.xlsx,
        ),
      ),
    );
    await _pumpUntilLoaded(tester);
    await tester.pumpAndSettle();

    expect(find.text('无法打开该文件'), findsNothing);
    expect(find.text('张三'), findsWidgets);
  });

  testWidgets('PptViewerScreen parses sample.pptx in isolate without error', (
    WidgetTester tester,
  ) async {
    final path = File('test_assets/sample.pptx').absolute.path;
    await tester.pumpWidget(
      MaterialApp(
        home: PptViewerScreen(
          filePath: path,
          fileName: 'sample.pptx',
          kind: DocKind.pptx,
        ),
      ),
    );
    await _pumpUntilLoaded(tester);
    await tester.pumpAndSettle();

    expect(find.text('无法打开该文件'), findsNothing);
    expect(find.textContaining('幻灯片标题一', findRichText: true), findsWidgets);
  });
}
