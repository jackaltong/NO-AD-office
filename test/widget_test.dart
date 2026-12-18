// Basic smoke test for the app shell: verifies the home screen renders
// with its title and "open file" action without requiring Android channels.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:no_ad_office/main.dart';
import 'package:no_ad_office/utils/native_bridge.dart';
import 'package:no_ad_office/utils/recent_files_store.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('widget_test_');
    RecentFilesStore.storageDirOverride = tempDir;
    NativeBridge.appDocumentsDirOverride = tempDir.path;
  });

  tearDown(() {
    RecentFilesStore.storageDirOverride = null;
    NativeBridge.appDocumentsDirOverride = null;
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Home screen renders app title and open-file action', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const NoAdOfficeApp());
    // Allow real dart:io file check in RecentFilesStore.load() to finish.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.text('No Ad Office'), findsWidgets);
    expect(find.text('打开文件'), findsWidgets);
    expect(find.byIcon(Icons.folder_open_rounded), findsWidgets);
  });
}
