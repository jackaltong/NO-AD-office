// Unit tests for the top-level directory-walk function used by
// DeviceFileScanner. These run against a real temp-directory tree (no
// platform channels / isolate needed since scanDirectoriesForFiles is a
// plain top-level function) and are the regression guard for the bug where
// `entity.uri.pathSegments.last` returned "" for directories, silently
// disabling the `skipDirNames` skip-list and causing the scan to waste its
// time/result budget descending into huge irrelevant trees like
// `Android/data` instead of reaching real user document folders such as
// `Download`.
//
// Covers every extension the app supports (not just pdf) to fulfil the
// explicit self-check request: a file of each type is placed both inside a
// normal, real-world-like folder (must be found) and inside a skip-listed
// folder (must NOT be found), proving the fix is uniform across all file
// types since they all share this same scan code path.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:no_ad_office/utils/device_file_scanner.dart';
import 'package:no_ad_office/utils/native_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('device_scan_test_');
  });

  tearDown(() {
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  /// All extensions the app is meant to be able to scan for.
  const allExtensions = [
    'pdf',
    'doc',
    'docx',
    'xls',
    'xlsx',
    'ppt',
    'pptx',
    'csv',
  ];

  void writeFile(String relativePath) {
    final file = File(p.join(tempRoot.path, relativePath));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('dummy content for $relativePath');
  }

  test(
    'finds files of every supported extension in normal folders like Download',
    () {
      for (final ext in allExtensions) {
        writeFile('storage/emulated/0/Download/visible_$ext.$ext');
      }

      final req = ScanRequest(
        roots: [p.join(tempRoot.path, 'storage/emulated/0')],
        extensions: allExtensions,
        maxResults: 400,
        maxMillis: 20000,
      );
      final outcome = scanDirectoriesForFiles(req);
      final results = outcome.hits;

      final foundNames = results.map((m) => m['name'] as String).toSet();
      for (final ext in allExtensions) {
        expect(
          foundNames.contains('visible_$ext.$ext'),
          isTrue,
          reason: 'Expected to find visible_$ext.$ext but it was missing '
              'from the scan results: $foundNames',
        );
      }
      expect(results.length, allExtensions.length);
    },
  );

  test(
    'skips every skip-listed directory (e.g. Android/data) for every extension, '
    'proving the directory basename check works and is not silently disabled',
    () {
      for (final ext in allExtensions) {
        // Hidden inside a skip-listed directory tree — must NOT be found.
        writeFile(
          'storage/emulated/0/Android/data/com.some.other.app/files/hidden_$ext.$ext',
        );
        writeFile('storage/emulated/0/.thumbnails/hidden2_$ext.$ext');
        writeFile('storage/emulated/0/LOST.DIR/hidden3_$ext.$ext');
        // Sitting alongside in a normal, non-skip-listed directory — must be found.
        writeFile('storage/emulated/0/Documents/visible_$ext.$ext');
      }

      final req = ScanRequest(
        roots: [p.join(tempRoot.path, 'storage/emulated/0')],
        extensions: allExtensions,
        maxResults: 400,
        maxMillis: 20000,
      );
      final outcome = scanDirectoriesForFiles(req);
      final results = outcome.hits;
      final foundNames = results.map((m) => m['name'] as String).toSet();

      for (final ext in allExtensions) {
        expect(
          foundNames.contains('visible_$ext.$ext'),
          isTrue,
          reason: 'visible_$ext.$ext should have been found',
        );
        expect(
          foundNames.contains('hidden_$ext.$ext'),
          isFalse,
          reason:
              'hidden_$ext.$ext lives under Android/data and must be skipped',
        );
        expect(foundNames.contains('hidden2_$ext.$ext'), isFalse);
        expect(
          foundNames.contains('hidden3_$ext.$ext'),
          isFalse,
          reason: 'hidden3_$ext.$ext lives under LOST.DIR and must be skipped',
        );
      }
      // Exactly one hit per extension (the visible one) — regression guard
      // against the empty-string-basename bug that used to let the scan
      // wander into Android/data/.thumbnails/LOST.DIR.
      expect(results.length, allExtensions.length);
    },
  );

  test('only returns files matching the requested extensions', () {
    writeFile('storage/emulated/0/Download/report.pdf');
    writeFile('storage/emulated/0/Download/notes.txt');
    writeFile('storage/emulated/0/Download/image.png');

    final req = ScanRequest(
      roots: [p.join(tempRoot.path, 'storage/emulated/0')],
      extensions: ['pdf'],
      maxResults: 400,
      maxMillis: 20000,
    );
    final outcome = scanDirectoriesForFiles(req);
    final results = outcome.hits;

    expect(results.length, 1);
    expect(results.single['name'], 'report.pdf');
  });

  test('directory basename extraction correctly identifies skip-listed dirs '
      '(regression guard for the trailing-slash Directory.uri bug)', () {
    // This is the precise scenario that used to fail: a directory literally
    // named "Android" sitting at the scan root must be recognised by its
    // basename and skipped, not descended into.
    writeFile('Android/data/some.pkg/files/leaked.pdf');
    writeFile('Download/found.pdf');

    final req = ScanRequest(
      roots: [tempRoot.path],
      extensions: ['pdf'],
      maxResults: 400,
      maxMillis: 20000,
    );
    final outcome = scanDirectoriesForFiles(req);
    final results = outcome.hits;
    final names = results.map((m) => m['name'] as String).toSet();

    expect(names, {'found.pdf'});
  });

  test(
    'scans Android/media (chat-app received files) but still skips '
    'Android/data and Android/obb',
    () {
      // Real-device fix: WhatsApp/Telegram and other chat apps store
      // user-visible received documents under Android/media/<pkg>/..., which
      // the old blanket "skip the whole Android directory" rule hid entirely.
      // Only Android/data and Android/obb are app-private sandboxes that
      // should be skipped; Android/media must be traversed.
      writeFile(
        'storage/emulated/0/Android/media/com.whatsapp/WhatsApp/'
        'Media/WhatsApp Documents/received_from_chat.pdf',
      );
      writeFile('storage/emulated/0/Android/data/com.some.app/files/private.pdf');
      writeFile('storage/emulated/0/Android/obb/com.some.game/cache.pdf');
      writeFile('storage/emulated/0/Download/normal.pdf');

      final req = ScanRequest(
        roots: [p.join(tempRoot.path, 'storage/emulated/0')],
        extensions: ['pdf'],
        maxResults: 2000,
        maxMillis: 60000,
      );
      final outcome = scanDirectoriesForFiles(req);
      final names = outcome.hits.map((m) => m['name'] as String).toSet();

      expect(
        names.contains('received_from_chat.pdf'),
        isTrue,
        reason:
            'files under Android/media (e.g. WhatsApp received documents) '
            'must be found, not skipped along with the whole Android dir',
      );
      expect(names.contains('normal.pdf'), isTrue);
      expect(
        names.contains('private.pdf'),
        isFalse,
        reason: 'Android/data must still be skipped',
      );
      expect(
        names.contains('cache.pdf'),
        isFalse,
        reason: 'Android/obb must still be skipped',
      );
    },
  );

  test(
    'follows symlinked folders instead of silently skipping them '
    '(regression guard for e.g. Download/WeiXin being a symlinked mount)',
    () {
      // Some OEM ROMs / chat apps expose a document folder as a symlink
      // rather than a real directory. With followLinks:false the old code
      // saw this as a `Link` entity — neither `is Directory` nor `is File`
      // — and dropped it (and everything inside it) entirely.
      final realTarget = Directory(
        p.join(tempRoot.path, 'real_target', 'WeiXin'),
      )..createSync(recursive: true);
      File(
        p.join(realTarget.path, 'received.pdf'),
      ).writeAsStringSync('dummy');

      final downloadDir = Directory(p.join(tempRoot.path, 'Download'))
        ..createSync(recursive: true);
      Link(
        p.join(downloadDir.path, 'WeiXin'),
      ).createSync(realTarget.path);

      final req = ScanRequest(
        roots: [tempRoot.path],
        extensions: ['pdf'],
        maxResults: 400,
        maxMillis: 20000,
      );
      final outcome = scanDirectoriesForFiles(req);
      final results = outcome.hits;
      final names = results.map((m) => m['name'] as String).toSet();

      expect(
        names.contains('received.pdf'),
        isTrue,
        reason:
            'files inside a symlinked folder like Download/WeiXin must be found',
      );
    },
  );

  test(
    'does not loop forever when a symlink points back to an ancestor directory',
    () {
      final cycleDir = Directory(p.join(tempRoot.path, 'cycle'))
        ..createSync(recursive: true);
      final subDir = Directory(p.join(cycleDir.path, 'sub'))
        ..createSync(recursive: true);
      Link(p.join(subDir.path, 'loop')).createSync(cycleDir.path);
      File(p.join(subDir.path, 'note.pdf')).writeAsStringSync('dummy');

      final req = ScanRequest(
        roots: [tempRoot.path],
        extensions: ['pdf'],
        maxResults: 400,
        maxMillis: 5000,
      );

      // The key assertion is that this returns at all within the test
      // timeout instead of spinning forever re-queuing the same cyclic
      // directory, plus that the real file is still found.
      final outcome = scanDirectoriesForFiles(req);
      final results = outcome.hits;
      final names = results.map((m) => m['name'] as String).toSet();
      expect(names, {'note.pdf'});
    },
  );

  test(
    'reaches known document folders (e.g. Download/WeiXin) before the '
    'result budget is exhausted by unrelated junk folders enumerated first',
    () {
      // Simulate the real-world failure mode: several large, irrelevant
      // top-level folders (cache/junk from other apps) happen to be
      // returned by listSync() before the real "Download" folder, and
      // together contain more matching files than maxResults allows. A
      // naive plain-FIFO walk would exhaust its budget on the junk folders
      // and never even enqueue Download, let alone Download/WeiXin.
      for (final junk in ['ZJunkAppCache', 'YOtherAppCache', 'XMiscCache']) {
        final junkDir = Directory(p.join(tempRoot.path, junk))
          ..createSync(recursive: true);
        for (var i = 0; i < 5; i++) {
          File(
            p.join(junkDir.path, 'junk_$i.pdf'),
          ).writeAsStringSync('dummy');
        }
      }
      final weixinDir = Directory(
        p.join(tempRoot.path, 'Download', 'WeiXin'),
      )..createSync(recursive: true);
      File(
        p.join(weixinDir.path, 'target.pdf'),
      ).writeAsStringSync('dummy');

      final req = ScanRequest(
        roots: [tempRoot.path],
        // Tight cap: junk folders alone (15 files) would exhaust this if
        // Download weren't prioritised ahead of them.
        extensions: ['pdf'],
        maxResults: 3,
        maxMillis: 20000,
      );
      final outcome = scanDirectoriesForFiles(req);
      final results = outcome.hits;
      final names = results.map((m) => m['name'] as String).toSet();

      expect(
        names.contains('target.pdf'),
        isTrue,
        reason:
            'Download/WeiXin should be prioritised so it is not starved out '
            'by junk folders when the result budget is tight',
      );
    },
  );

  test(
    'still reaches a second scan root (e.g. a dual-app storage sibling such '
    'as /storage/emulated/999) even when the first root alone is large '
    'enough to exhaust the whole result budget',
    () {
      // Regression guard for the cross-root starvation bug: when
      // ScanRequest.roots contains more than one root (e.g. the primary
      // user's own storage plus a MIUI "dual apps / 应用双开" sibling
      // partition added as an extra root), a single shared FIFO queue
      // seeded with all roots up front lets a huge first root's own
      // subdirectories monopolize maxResults/maxMillis before the walk
      // ever pops a directory belonging to the *second* root at all — even
      // though the priority-folder boost from the previous test only helps
      // *within* one root's own queue, not *across* separate roots.
      final primaryRoot = Directory(p.join(tempRoot.path, 'primary'))
        ..createSync(recursive: true);
      final primaryDownload = Directory(
        p.join(primaryRoot.path, 'Download'),
      )..createSync(recursive: true);
      // Far more matching files than maxResults, so this root alone is
      // "large enough to exhaust the whole budget" if it were allowed to
      // monopolize the walk. Fairness comes from filesPerTurnCap yielding
      // to the next lane every `filesPerTurnCap` matches, so with a
      // realistic maxResults comfortably larger than the cap, the second
      // root still gets interleaved turns.
      for (var i = 0; i < 200; i++) {
        File(
          p.join(primaryDownload.path, 'primary_$i.pdf'),
        ).writeAsStringSync('dummy');
      }

      final secondRoot = Directory(p.join(tempRoot.path, 'secondary_999'))
        ..createSync(recursive: true);
      final secondDownload = Directory(
        p.join(secondRoot.path, 'Download', 'WeiXin'),
      )..createSync(recursive: true);
      File(
        p.join(secondDownload.path, 'received_in_clone.pdf'),
      ).writeAsStringSync('dummy');

      final req = ScanRequest(
        roots: [primaryRoot.path, secondRoot.path],
        extensions: ['pdf'],
        // Comfortably larger than filesPerTurnCap so the round-robin yield
        // actually kicks in and interleaves the two roots, yet far smaller
        // than the 200 files in the first root's Download — proving the
        // first root cannot monopolize the budget.
        maxResults: 60,
        maxMillis: 20000,
      );
      final outcome = scanDirectoriesForFiles(req);
      final results = outcome.hits;
      final names = results.map((m) => m['name'] as String).toSet();

      expect(
        names.contains('received_in_clone.pdf'),
        isTrue,
        reason:
            'the second scan root must get a turn to be walked even though '
            'the first root alone has more matching files than maxResults',
      );
    },
  );

  test(
    'does not let a priority folder discovered later in the same listing '
    'cut in front of one discovered earlier (priority-inversion regression)',
    () {
      // Regression guard for a real-device bug report: a manual diagnostics
      // probe found 16 matching PDFs sitting directly in the root-level
      // `Download` folder (confirmed instantly reachable via a direct
      // listSync() bypassing the scan queue entirely), yet the real scan
      // returned nothing. Root cause: the old single-queue design used
      // `queue.addFirst(entity)` for every newly-discovered priority folder,
      // so each new priority folder discovered later in the *same* parent
      // listing (e.g. `tencent`, matched via the `micromsg` priority name,
      // or `backups`) jumped *ahead* of a priority folder discovered
      // earlier (e.g. `Download`) instead of behind it. Once the walk
      // entered `tencent`, its own children matched a priority name too and
      // kept cutting to the front again, so the walk dove deeper and deeper
      // into a huge, mostly-irrelevant cache tree and never got back to
      // finish `Download` before the budget ran out.
      //
      // This test reproduces that shape: `Download` (containing the target
      // file) is discovered first in the root listing, `tencent` (a huge,
      // deep, non-matching priority-named tree) is discovered right after
      // it, and the result/time budget is tight enough that a
      // priority-inversion bug would starve `Download` out entirely.
      final downloadDir = Directory(p.join(tempRoot.path, 'Download'))
        ..createSync(recursive: true);
      File(
        p.join(downloadDir.path, 'target.pdf'),
      ).writeAsStringSync('dummy');

      // `tencent` matches `_priorityDirNames` directly, and its child
      // `MicroMsg` also matches via `micromsg` — so under the old
      // addFirst-based design, discovering `MicroMsg` inside `tencent`
      // would cut to the front *again*, on top of `tencent` itself already
      // having cut in front of `Download`. These cache files use the same
      // `pdf` extension being scanned for (unlike a real WeChat cache,
      // which wouldn't) specifically so they actually compete for
      // `maxResults` budget — a non-matching extension wouldn't create any
      // real contention and the bug wouldn't reproduce.
      final tencentDir = Directory(p.join(tempRoot.path, 'tencent'))
        ..createSync(recursive: true);
      final microMsgDir = Directory(p.join(tencentDir.path, 'MicroMsg'))
        ..createSync(recursive: true);
      for (var i = 0; i < 20; i++) {
        File(
          p.join(microMsgDir.path, 'cache_$i.pdf'),
        ).writeAsStringSync('dummy');
      }

      final req = ScanRequest(
        roots: [tempRoot.path],
        extensions: ['pdf'],
        // Tight enough that under the old addFirst-based priority-inversion
        // bug, tencent/MicroMsg's 20 matching cache files would fill the
        // entire result budget before the walk ever got back to Download.
        maxResults: 3,
        maxMillis: 20000,
      );
      final outcome = scanDirectoriesForFiles(req);
      final names = outcome.hits.map((m) => m['name'] as String).toSet();

      expect(
        names.contains('target.pdf'),
        isTrue,
        reason:
            'Download was discovered before tencent/MicroMsg in the same '
            'root listing, so it must be fully explored first — a priority '
            'folder discovered later must never cut in front of one '
            'discovered earlier',
      );
    },
  );

  test(
    'reports an unreadable directory in ScanOutcome.blockedDirs instead of '
    'silently treating it the same as a genuinely empty directory',
    () {
      // Regression guard for the diagnostic added to distinguish "found
      // nothing because genuinely empty" from "found nothing because the OS
      // silently blocked reading it" (e.g. a MIUI dual-app storage sibling
      // such as /storage/emulated/999 that a normal app process cannot
      // actually list even though the path itself resolves/exists).
      //
      // Real permission-denial (EACCES) can't be simulated cross-platform in
      // a plain temp dir purely via chmod as root (root ignores file-mode
      // permission bits). Instead this exercises the exact code path that a
      // real access boundary would hit: a *scan root* that resolves/exists
      // long enough to be accepted into `ScanRequest.roots` but whose
      // `listSync()` throws the moment the walk actually tries to read it —
      // precisely the "stat succeeds, readdir fails" pattern reported for
      // MIUI dual-app storage siblings like /storage/emulated/999. A
      // sibling root that is deleted right before the walk starts
      // reproduces that: it is still handed to scanDirectoriesForFiles as a
      // root (so it's genuinely "discovered"), but by the time its turn
      // comes up in the lane, listSync() throws — hitting the same
      // `catch (_) { blockedDirs.add(dir.path); }` branch a real permission
      // denial would.
      //
      // (Subdirectories discovered *during* the walk go through
      // `resolveSymbolicLinksSync()` first, which itself throws and
      // `continue`s past the enqueue for a vanished path — so a deleted
      // subdirectory never even reaches the listSync catch block. Only the
      // initial per-root queue seed skips that check, which is also exactly
      // how a real inaccessible root behaves: it can't be "resolved away"
      // by a symlink check, because it wasn't reached via a symlink at all.)
      final normalRoot = Directory(p.join(tempRoot.path, 'normal'))
        ..createSync(recursive: true);
      File(
        p.join(normalRoot.path, 'visible.pdf'),
      ).writeAsStringSync('dummy');

      final vanishingRoot = Directory(p.join(tempRoot.path, 'vanishing_999'))
        ..createSync(recursive: true);
      vanishingRoot.deleteSync(recursive: true);

      final req = ScanRequest(
        roots: [normalRoot.path, vanishingRoot.path],
        extensions: ['pdf'],
        maxResults: 400,
        maxMillis: 20000,
      );
      final outcome = scanDirectoriesForFiles(req);

      expect(
        outcome.blockedDirs.contains(vanishingRoot.path),
        isTrue,
        reason:
            'a scan root that was discovered but could not be listed must '
            'be recorded in blockedDirs: ${outcome.blockedDirs}',
      );
      final names = outcome.hits.map((m) => m['name'] as String).toSet();
      expect(
        names.contains('visible.pdf'),
        isTrue,
        reason:
            'a sibling root that IS readable must still be scanned normally '
            'even though another root in the same request is blocked',
      );
    },
  );

  test(
    'blockedDirs never records the same unreadable path more than once, '
    'even across multiple lanes/turns',
    () {
      // Guards the cap/uniqueness assumption `DeviceFileScanner.scan()`
      // relies on when merging `outcome.blockedDirs` into
      // `lastBlockedRoots` (it only appends entries not already present).
      // A single root is only ever popped off its own lane's queue once
      // per scan (it's removed via `removeFirst()` and never re-added on
      // failure), so this asserts that invariant holds even when several
      // separate roots are simultaneously unreadable.
      final vanishingA = Directory(p.join(tempRoot.path, 'gone_a'))
        ..createSync(recursive: true);
      vanishingA.deleteSync(recursive: true);
      final vanishingB = Directory(p.join(tempRoot.path, 'gone_b'))
        ..createSync(recursive: true);
      vanishingB.deleteSync(recursive: true);

      final req = ScanRequest(
        roots: [vanishingA.path, vanishingB.path],
        extensions: ['pdf'],
        maxResults: 400,
        maxMillis: 20000,
      );
      final outcome = scanDirectoriesForFiles(req);

      for (final path in [vanishingA.path, vanishingB.path]) {
        final occurrences = outcome.blockedDirs.where((d) => d == path).length;
        expect(
          occurrences,
          1,
          reason:
              'each unreadable root must be recorded exactly once: '
              '${outcome.blockedDirs}',
        );
      }
    },
  );

  group('DeviceFileScanner.buildDiagnosticsReport', () {
    late Directory fakeStorageRoot;

    setUp(() {
      fakeStorageRoot = Directory(p.join(tempRoot.path, 'fake_storage_root'))
        ..createSync(recursive: true);
      final appPrivateDir = Directory(
        p.join(
          fakeStorageRoot.path,
          'Android',
          'data',
          'com.internal.noadoffice.no_ad_office',
          'files',
        ),
      )..createSync(recursive: true);

      NativeBridge.externalStorageDirsOverride = [appPrivateDir.path];
      NativeBridge.storagePermissionOverride = true;
    });

    tearDown(() {
      NativeBridge.externalStorageDirsOverride = null;
      NativeBridge.storagePermissionOverride = null;
    });

    test(
      'lists the resolved root, its top-level entries, and probed subfolder '
      'match counts, so a "successfully listed but suspiciously empty" '
      'directory is visible even though no exception was ever thrown',
      () async {
        final downloadDir = Directory(
          p.join(fakeStorageRoot.path, 'Download'),
        )..createSync(recursive: true);
        File(
          p.join(downloadDir.path, 'report.pdf'),
        ).writeAsStringSync('dummy');
        File(
          p.join(fakeStorageRoot.path, 'top_level_file.pdf'),
        ).writeAsStringSync('dummy');

        final report = await DeviceFileScanner.buildDiagnosticsReport(
          extensions: ['pdf'],
        );

        expect(report, contains(fakeStorageRoot.path));
        expect(report, contains('listSync() 成功'));
        expect(report, contains('top_level_file.pdf'));
        // The Download probe line should report exactly 1 pdf match.
        expect(report, contains('探测 Download: 存在'));
        expect(report, contains('匹配目标扩展名 1 个'));
      },
    );

    test(
      'reports zero top-level entries plainly (without throwing) for a '
      'genuinely empty resolved root, so an empty report is distinguishable '
      'from a report that never got far enough to list anything',
      () async {
        // fakeStorageRoot itself has nothing besides the Android/data
        // scaffolding created in setUp, and Android is skipped by the
        // production skip-list elsewhere but buildDiagnosticsReport lists
        // the root's raw top-level entries regardless of skipDirNames, so
        // Android should still show up as a plain [目录] entry.
        final report = await DeviceFileScanner.buildDiagnosticsReport(
          extensions: ['pdf'],
        );

        expect(report, contains(fakeStorageRoot.path));
        expect(report, contains('[目录] Android'));
      },
    );

    test(
      'includes a section reporting the real scanDirectoriesForFiles '
      'algorithm\'s own hits, distinct from the direct-probe section above, '
      'so the report can no longer look identical regardless of whether the '
      'real scan algorithm is actually finding files or not',
      () async {
        final downloadDir = Directory(
          p.join(fakeStorageRoot.path, 'Download'),
        )..createSync(recursive: true);
        File(
          p.join(downloadDir.path, 'real_scan_target.pdf'),
        ).writeAsStringSync('dummy');

        final report = await DeviceFileScanner.buildDiagnosticsReport(
          extensions: ['pdf'],
        );

        expect(report, contains('=== 真实扫描算法结果 (scanDirectoriesForFiles) ==='));
        expect(report, contains('命中: '));
        expect(
          report,
          contains('real_scan_target.pdf'),
          reason:
              'The real scan algorithm section must show the actual path it '
              'found — a file sitting in Download that the direct probe '
              'section already counted must also show up here, proving both '
              'sections are looking at the same underlying reality.',
        );
      },
    );
  });
}
