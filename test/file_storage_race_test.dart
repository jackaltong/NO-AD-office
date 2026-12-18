// Regression tests for the cold-start / concurrent orphan-cleanup deletion
// race that caused `PdfRendererException: File not found` on first open, plus
// DocumentErrorView overflow protection on compact phone screens.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:no_ad_office/utils/app_file_storage.dart';
import 'package:no_ad_office/utils/native_bridge.dart';
import 'package:no_ad_office/widgets/common_views.dart';

void main() {
  late Directory tempDir;
  late Directory sourceDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('storage_race_test_');
    sourceDir = Directory(p.join(tempDir.path, 'sources'))..createSync();
    NativeBridge.appDocumentsDirOverride = p.join(tempDir.path, 'app_docs');
  });

  tearDown(() {
    NativeBridge.appDocumentsDirOverride = null;
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test(
    'concurrent cleanupOrphanedCopies with stale activePaths never deletes freshly imported files (60-file stress probe)',
    () async {
      final importedPaths = <String>[];

      // Stress-test 60 rapid imports racing against stale cleanup snapshots
      // (mirrors cold-start _loadRecents racing with incoming ACTION_VIEW / SAF picks).
      for (var i = 0; i < 60; i++) {
        final src = File(p.join(sourceDir.path, 'demo_$i.pdf'));
        src.writeAsStringSync('%PDF-1.4 dummy content $i');

        final importFuture = AppFileStorage.importFile(
          src.path,
          'demo_$i.pdf',
          isTemporary: true,
        );
        // Simulate stale cleanup snapshot that does NOT yet contain demo_$i.pdf!
        final cleanupFuture = AppFileStorage.cleanupOrphanedCopies(
          <String>{},
          minAge: AppFileStorage.defaultOrphanMinAge,
        );

        final results = await Future.wait([importFuture, cleanupFuture]);
        final storedPath = results.first as String;
        importedPaths.add(storedPath);
        expect(
          File(storedPath).existsSync(),
          isTrue,
          reason: 'Freshly imported file #$i must NEVER be deleted by concurrent cleanup',
        );
      }

      // Every single one of the 60 imported files must still exist on disk.
      for (final path in importedPaths) {
        expect(File(path).existsSync(), isTrue);
      }
    },
  );

  test(
    'cleanupOrphanedCopies removes genuinely old unreferenced copies while preserving active and original files',
    () async {
      final managedDir = Directory(
        p.join(NativeBridge.appDocumentsDirOverride!, 'opened_documents'),
      )..createSync(recursive: true);

      final oldOrphan = File(p.join(managedDir.path, 'old_orphan.pdf'))
        ..writeAsStringSync('orphan');
      oldOrphan.setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 5)),
      );

      final activeFile = File(p.join(managedDir.path, 'active.pdf'))
        ..writeAsStringSync('active');
      activeFile.setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 5)),
      );

      final externalOriginal = File(p.join(sourceDir.path, 'original.pdf'))
        ..writeAsStringSync('user original');

      await AppFileStorage.cleanupOrphanedCopies({activeFile.path});
      await AppFileStorage.deleteIfManaged(externalOriginal.path);

      expect(oldOrphan.existsSync(), isFalse);
      expect(activeFile.existsSync(), isTrue);
      expect(externalOriginal.existsSync(), isTrue);
    },
  );

  testWidgets(
    'DocumentErrorView keeps Retry button visible and overflow-free even with huge stack traces on narrow phones',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var retried = false;
      final hugeError = List.generate(
        60,
        (i) => 'at io.scer.pdfx.Messages.openDocumentFile(frame_$i.kt:$i)',
      ).join('\n');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DocumentErrorView(
              title: '无法打开该 PDF 文件',
              error: hugeError,
              onRetry: () => retried = true,
            ),
          ),
        ),
      );

      expect(find.text('重试'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(retried, isTrue);
    },
  );
}
