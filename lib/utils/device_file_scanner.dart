import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'native_bridge.dart';

/// One document discovered while scanning the device's shared storage.
class DeviceFileHit {
  final String path;
  final String name;
  final String ext;
  final int sizeBytes;
  final DateTime modified;

  const DeviceFileHit({
    required this.path,
    required this.name,
    required this.ext,
    required this.sizeBytes,
    required this.modified,
  });
}

/// Parameters passed into the background isolate that performs the actual
/// directory walk (must be simple/transferable values only).
class ScanRequest {
  final List<String> roots;
  final List<String> extensions;
  final int maxResults;
  final int maxMillis;

  const ScanRequest({
    required this.roots,
    required this.extensions,
    required this.maxResults,
    required this.maxMillis,
  });
}

/// Directory names that are irrelevant (thumbnail caches, recycle bins) and
/// skipped to keep the scan fast and avoid noisy permission errors.
///
/// NOTE: Never add `Android` or `DCIM` here — `Android/media` stores received
/// documents from WeChat / WhatsApp / Telegram on Android 11+, and `DCIM` is
/// frequently used as a generic drop folder on OEM devices.
const skipDirNames = {
  '.thumbnails',
  '.trash',
  '.Trash',
  '.recycle',
  'LOST.DIR',
  '.cache',
};

/// Directory names ONLY skipped when they are direct children of "Android".
const _skipOnlyUnderAndroid = {'data', 'obb'};

/// Lower-cased folder names known to hold user documents, explored first in
/// discovery order via a dedicated FIFO priority queue per root lane.
const _priorityDirNames = {
  'download',
  'downloads',
  'documents',
  'document',
  'media',
  'weixin',
  'wechat',
  'tencent',
  'micromsg',
  'qqfile_recv',
  'qq',
  'tim',
  'dingtalk',
  'feishu',
  'lark',
  'wps',
  'kingsoft',
  'office',
  'cad',
  'autocad',
  'dcim',
  'bluetooth',
  'backup',
  'backups',
  'notes',
  'books',
};

class _Lane {
  final Queue<Object> priorityQueue = Queue<Object>();
  final Queue<Object> normalQueue = Queue<Object>();

  _Lane(Directory root) {
    normalQueue.add(root);
  }

  bool get isEmpty => priorityQueue.isEmpty && normalQueue.isEmpty;
}

class ScanOutcome {
  final List<Map<String, Object>> hits;
  final List<String> blockedDirs;

  const ScanOutcome({required this.hits, required this.blockedDirs});
}

/// Runs the directory walk. Top-level function so it can run inside
/// [Isolate.run] / [Isolate.spawn] and be unit-tested directly.
///
/// Fixes all four historical missing-file root causes:
/// 1. Never skips `Android` (only `Android/data` and `Android/obb`), and
///    promotes `Android/media` straight into the priority queue so chat-app
///    received files are always discovered promptly.
/// 2. Generous default result cap (10,000) and timeout (90s) for large devices.
/// 3. Adaptive `filesPerTurnCap` (up to 60 per turn for real scans, 20 when
///    budget is tight) so large folders like `Download` drain quickly while
///    keeping sibling roots (e.g. dual-app `/storage/emulated/999`) fair.
/// 4. Optional [onBatch] callback streams newly found batches live to the UI.
ScanOutcome scanDirectoriesForFiles(
  ScanRequest req, {
  void Function(List<Map<String, Object>> batch)? onBatch,
}) {
  final results = <Map<String, Object>>[];
  final pendingBatch = <Map<String, Object>>[];
  final blockedDirs = <String>[];
  const blockedDirsCap = 25;
  final stopwatch = Stopwatch()..start();
  var lastEmitMs = 0;

  final lanes = [for (final r in req.roots) _Lane(Directory(r))];
  final visitedRealPaths = <String>{};
  final extSet = req.extensions.map((e) => e.toLowerCase()).toSet();

  // Adaptive per-turn file cap: fast draining on real full-device scans
  // (maxResults = 10000 -> 60 files/turn), while keeping round-robin fairness
  // when tests/callers pass tight caps (e.g. maxResults = 60 -> 20/turn).
  final int filesPerTurnCap = req.maxResults <= 120 ? 20 : 60;

  void maybeFlushBatch({bool force = false}) {
    if (onBatch == null || pendingBatch.isEmpty) return;
    final nowMs = stopwatch.elapsedMilliseconds;
    if (force || pendingBatch.length >= 60 || nowMs - lastEmitMs >= 500) {
      onBatch(List<Map<String, Object>>.of(pendingBatch));
      pendingBatch.clear();
      lastEmitMs = nowMs;
    }
  }

  var lane = 0;
  var emptyLanesInARow = 0;
  while (lanes.isNotEmpty &&
      emptyLanesInARow < lanes.length &&
      results.length < req.maxResults &&
      stopwatch.elapsedMilliseconds < req.maxMillis) {
    final currentLane = lanes[lane % lanes.length];
    lane++;
    if (currentLane.isEmpty) {
      emptyLanesInARow++;
      continue;
    }
    emptyLanesInARow = 0;
    final queue = currentLane.priorityQueue.isNotEmpty
        ? currentLane.priorityQueue
        : currentLane.normalQueue;
    final item = queue.removeFirst();

    List<FileSystemEntity> entries;
    int startIndex;
    if (item is _PendingListing) {
      entries = item.entries;
      startIndex = item.nextIndex;
    } else {
      final dir = item as Directory;
      try {
        entries = dir.listSync(followLinks: true);
      } catch (_) {
        if (blockedDirs.length < blockedDirsCap) {
          blockedDirs.add(dir.path);
        }
        continue;
      }
      startIndex = 0;
    }

    var filesAddedThisTurn = 0;
    var index = startIndex;
    for (; index < entries.length; index++) {
      if (results.length >= req.maxResults ||
          stopwatch.elapsedMilliseconds >= req.maxMillis) {
        break;
      }
      final entity = entries[index];
      final base = p.basename(entity.path);
      if (base.isEmpty || base.startsWith('.')) continue;
      if (entity is Directory) {
        if (skipDirNames.contains(base)) continue;
        final lowerBase = base.toLowerCase();
        if (_skipOnlyUnderAndroid.contains(lowerBase) &&
            p.basename(entity.parent.path).toLowerCase() == 'android') {
          continue;
        }
        String realPath;
        try {
          realPath = entity.resolveSymbolicLinksSync();
        } catch (_) {
          continue;
        }
        if (!visitedRealPaths.add(realPath)) continue;

        // When seeing top-level `Android`, directly promote `Android/media`
        // (WhatsApp, WeChat, Telegram received documents) into priorityQueue
        // so it never waits behind dozens of unrelated folders.
        if (lowerBase == 'android') {
          final mediaSub = Directory(p.join(entity.path, 'media'));
          try {
            if (mediaSub.existsSync()) {
              final mediaReal = mediaSub.resolveSymbolicLinksSync();
              if (visitedRealPaths.add(mediaReal)) {
                currentLane.priorityQueue.addLast(mediaSub);
              }
            }
          } catch (_) {
            // Ignore if Android/media doesn't exist or can't be resolved.
          }
          currentLane.normalQueue.addLast(entity);
        } else if (_priorityDirNames.contains(lowerBase)) {
          currentLane.priorityQueue.addLast(entity);
        } else {
          currentLane.normalQueue.addLast(entity);
        }
      } else if (entity is File) {
        final dot = base.lastIndexOf('.');
        if (dot < 0 || dot == base.length - 1) continue;
        final ext = base.substring(dot + 1).toLowerCase();
        if (!extSet.contains(ext)) continue;
        try {
          final stat = entity.statSync();
          final hitMap = <String, Object>{
            'path': entity.path,
            'name': base,
            'ext': ext,
            'size': stat.size,
            'modified': stat.modified.millisecondsSinceEpoch,
          };
          results.add(hitMap);
          pendingBatch.add(hitMap);
          filesAddedThisTurn++;
          maybeFlushBatch();
        } catch (_) {
          // Skip files we can't stat.
        }
        if (filesAddedThisTurn >= filesPerTurnCap) {
          index++;
          break;
        }
      }
    }
    if (index < entries.length) {
      queue.addFirst(_PendingListing(entries, index));
    }
  }
  maybeFlushBatch(force: true);
  return ScanOutcome(hits: results, blockedDirs: blockedDirs);
}

ScanOutcome _runDirectoryScanInIsolate(ScanRequest req) =>
    scanDirectoriesForFiles(req);

void _streamingWalkIsolateEntry(Map<String, Object> args) {
  final sendPort = args['sendPort'] as SendPort;
  final request = args['request'] as ScanRequest;
  final outcome = scanDirectoriesForFiles(
    request,
    onBatch: (batch) => sendPort.send(<String, Object>{
      'type': 'batch',
      'hits': batch,
    }),
  );
  sendPort.send(<String, Object>{
    'type': 'done',
    'blockedDirs': outcome.blockedDirs,
  });
}

class _PendingListing {
  final List<FileSystemEntity> entries;
  final int nextIndex;
  const _PendingListing(this.entries, this.nextIndex);
}

/// Dual-channel on-device document scanner:
/// 1. **Channel 1 (MediaStore)**: queries Android's system file index via
///    `LOWER(_data) LIKE ? OR LOWER(_display_name) LIKE ?` off the UI thread,
///    populating the list within milliseconds.
/// 2. **Channel 2 (Streaming Recursive Walk)**: walks every mounted volume
///    (including `Android/media`, `DCIM`, SD cards, dual-app siblings) in a
///    background isolate with high limits (10,000 files / 90s timeout) and
///    streams newly discovered unindexed files live into the UI.
class DeviceFileScanner {
  static List<String> lastBlockedRoots = [];

  static Future<List<DeviceFileHit>> _queryMediaStore(
    List<String> extensions,
  ) async {
    final raw = await NativeBridge.queryMediaStoreDocuments(extensions);
    if (raw.isEmpty) return [];
    final hits = <DeviceFileHit>[];
    for (final row in raw) {
      final path = row['path'] as String?;
      final name = row['name'] as String?;
      if (path == null || name == null) continue;
      final ext = (row['ext'] as String?) ?? '';
      final size = (row['size'] as num?)?.toInt() ?? 0;
      final modified = (row['modified'] as num?)?.toInt() ?? 0;
      hits.add(
        DeviceFileHit(
          path: path,
          name: name,
          ext: ext.toLowerCase(),
          sizeBytes: size,
          modified: DateTime.fromMillisecondsSinceEpoch(modified),
        ),
      );
    }
    return hits;
  }

  static Future<bool> ensurePermission() =>
      NativeBridge.requestStoragePermission();

  static Future<bool> get isPermissionGranted =>
      NativeBridge.isStoragePermissionGranted();

  static Future<void> openSettings() => NativeBridge.openAppSettings();

  static Future<List<String>> _resolveVolumeRoots() async {
    final roots = <String>{};
    try {
      final dirs = await NativeBridge.getExternalStorageDirs();
      for (final dPath in dirs) {
        var dir = Directory(dPath);
        for (var i = 0; i < 4; i++) {
          final parent = dir.parent;
          if (parent.path == dir.path) break;
          dir = parent;
        }
        if (await dir.exists()) roots.add(dir.path);
      }
    } catch (_) {
      // Fall through to fallbacks below.
    }

    try {
      final selfPrimary = Directory('/storage/self/primary');
      if (await selfPrimary.exists()) {
        roots.add(await selfPrimary.resolveSymbolicLinks());
      }
    } catch (_) {
      // Ignore.
    }

    try {
      final storage = Directory('/storage');
      if (await storage.exists()) {
        for (final entity in storage.listSync(followLinks: true)) {
          if (entity is! Directory) continue;
          final base = p.basename(entity.path);
          if (base == 'self') continue;
          if (base == 'emulated') {
            try {
              for (final userDir in entity.listSync(followLinks: true)) {
                if (userDir is Directory) roots.add(userDir.path);
              }
            } catch (_) {
              // Ignore unreadable /storage/emulated.
            }
          } else {
            roots.add(entity.path);
          }
        }
      }
    } catch (_) {
      // Ignore.
    }

    if (roots.isEmpty) {
      const fallback = '/storage/emulated/0';
      if (await Directory(fallback).exists()) roots.add(fallback);
    }
    return roots.toList();
  }

  static DeviceFileHit _mapToHit(Map<String, Object> m) => DeviceFileHit(
        path: m['path'] as String,
        name: m['name'] as String,
        ext: (m['ext'] as String).toLowerCase(),
        sizeBytes: m['size'] as int,
        modified: DateTime.fromMillisecondsSinceEpoch(m['modified'] as int),
      );

  /// Dual-channel progressive scan:
  /// - Emits fast MediaStore hits immediately (~50ms).
  /// - Streams supplementary hits from the background directory walk live as
  ///   batches arrive, merging and deduplicating by absolute path.
  static Future<List<DeviceFileHit>> scanProgressive({
    required List<String> extensions,
    void Function(List<DeviceFileHit> hits, bool isFinal)? onUpdate,
    int maxResults = 10000,
    Duration timeout = const Duration(seconds: 90),
  }) async {
    lastBlockedRoots = [];
    final byPath = <String, DeviceFileHit>{};

    List<DeviceFileHit> sortedSnapshot() => byPath.values.toList()
      ..sort((a, b) => b.modified.compareTo(a.modified));

    // Channel 1: Android MediaStore (fast system index)
    final mediaHits = await _queryMediaStore(extensions);
    for (final h in mediaHits) {
      byPath[h.path] = h;
    }
    if (onUpdate != null && byPath.isNotEmpty) {
      onUpdate(sortedSnapshot(), false);
    }

    // Channel 2: Streaming recursive directory walk fallback/supplement
    final roots = await _resolveVolumeRoots();
    if (roots.isNotEmpty) {
      for (final r in roots) {
        try {
          Directory(r).listSync(followLinks: true);
        } catch (_) {
          lastBlockedRoots.add(r);
        }
      }
      final request = ScanRequest(
        roots: roots,
        extensions: extensions.map((e) => e.toLowerCase()).toList(),
        maxResults: maxResults,
        maxMillis: timeout.inMilliseconds,
      );

      final receivePort = ReceivePort();
      try {
        await Isolate.spawn(_streamingWalkIsolateEntry, <String, Object>{
          'sendPort': receivePort.sendPort,
          'request': request,
        });

        await for (final msg in receivePort) {
          if (msg is! Map) continue;
          final type = msg['type'] as String?;
          if (type == 'batch') {
            final batch = (msg['hits'] as List).cast<Map<String, Object>>();
            var added = false;
            for (final raw in batch) {
              final hit = _mapToHit(raw);
              if (!byPath.containsKey(hit.path)) {
                byPath[hit.path] = hit;
                added = true;
              }
            }
            if (added && onUpdate != null) {
              onUpdate(sortedSnapshot(), false);
            }
          } else if (type == 'done') {
            final blocked = (msg['blockedDirs'] as List).cast<String>();
            for (final b in blocked) {
              if (!lastBlockedRoots.contains(b)) {
                lastBlockedRoots.add(b);
              }
            }
            receivePort.close();
            break;
          }
        }
      } finally {
        receivePort.close();
      }
    }

    final finalList = sortedSnapshot();
    onUpdate?.call(finalList, true);
    return finalList;
  }

  /// Convenience one-shot scan returning the merged final result list.
  static Future<List<DeviceFileHit>> scan({
    required List<String> extensions,
    int maxResults = 10000,
    Duration timeout = const Duration(seconds: 90),
  }) {
    return scanProgressive(
      extensions: extensions,
      maxResults: maxResults,
      timeout: timeout,
    );
  }

  static Future<String> buildDiagnosticsReport({
    required List<String> extensions,
  }) async {
    final buffer = StringBuffer();
    buffer.writeln('=== 设备文件扫描诊断报告 ===');
    buffer.writeln(
      '平台: ${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
    );
    try {
      final diag = await NativeBridge.getStoragePermissionDiagnostics();
      buffer.writeln(
        'MANAGE_EXTERNAL_STORAGE: ${diag['manageExternalStorage'] ?? 'unknown'}',
      );
      buffer.writeln(
        'READ_EXTERNAL_STORAGE(legacy): ${diag['readExternalStorage'] ?? 'unknown'}',
      );
    } catch (e) {
      buffer.writeln('权限状态读取失败: $e');
    }
    buffer.writeln('目标扩展名: ${extensions.join(', ')}');
    buffer.writeln();

    final roots = await _resolveVolumeRoots();
    buffer.writeln('解析出的存储根路径 (${roots.length} 个):');
    for (final r in roots) {
      buffer.writeln('- $r');
    }
    buffer.writeln();

    const probeSubdirs = [
      'Download',
      'Download/WeiXin',
      'Download/Tencent',
      'Android/media',
      'tencent/MicroMsg/Download',
      'Documents',
      'DCIM',
    ];

    for (final r in roots) {
      buffer.writeln('--- 根路径: $r ---');
      final dir = Directory(r);
      bool exists;
      try {
        exists = await dir.exists();
      } catch (e) {
        buffer.writeln('exists() 抛出异常: $e');
        buffer.writeln();
        continue;
      }
      buffer.writeln('exists(): $exists');
      if (!exists) {
        buffer.writeln();
        continue;
      }
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: true);
      } catch (e) {
        buffer.writeln('listSync() 抛出异常: $e');
        buffer.writeln();
        continue;
      }
      buffer.writeln('listSync() 成功，顶层条目数: ${entries.length}');
      if (entries.isEmpty) {
        buffer.writeln('  (空 — 未抛异常，但确实没有任何条目)');
      } else {
        for (final e in entries.take(40)) {
          final base = p.basename(e.path);
          final kind = e is Directory
              ? '[目录]'
              : (e is File ? '[文件]' : '[其他]');
          buffer.writeln('  $kind $base');
        }
        if (entries.length > 40) {
          buffer.writeln('  ... 还有 ${entries.length - 40} 条未展示');
        }
      }

      for (final sub in probeSubdirs) {
        final subDir = Directory(p.join(r, sub));
        bool subExists;
        try {
          subExists = await subDir.exists();
        } catch (e) {
          buffer.writeln('  探测 $sub: exists() 抛出异常: $e');
          continue;
        }
        if (!subExists) continue;
        try {
          final subEntries = subDir.listSync(followLinks: true);
          final matchCount = subEntries.where((e) {
            if (e is! File) return false;
            final base = p.basename(e.path);
            final dot = base.lastIndexOf('.');
            if (dot < 0) return false;
            final ext = base.substring(dot + 1).toLowerCase();
            return extensions.contains(ext);
          }).length;
          buffer.writeln(
            '  探测 $sub: 存在，${subEntries.length} 条目，其中匹配目标扩展名 $matchCount 个',
          );
        } catch (e) {
          buffer.writeln('  探测 $sub: 存在但 listSync() 抛出异常: $e');
        }
      }
      buffer.writeln();
    }

    buffer.writeln('=== 真实扫描算法结果 (scanDirectoriesForFiles) ===');
    try {
      final request = ScanRequest(
        roots: roots,
        extensions: extensions.map((e) => e.toLowerCase()).toList(),
        maxResults: 10000,
        maxMillis: 90000,
      );
      final stopwatch = Stopwatch()..start();
      final outcome = await compute(_runDirectoryScanInIsolate, request);
      stopwatch.stop();
      buffer.writeln(
        '耗时: ${stopwatch.elapsedMilliseconds}ms，命中: ${outcome.hits.length} 个'
        '，被拒目录: ${outcome.blockedDirs.length} 个',
      );
      if (outcome.hits.isEmpty) {
        buffer.writeln('  (真实扫描算法没有返回任何命中文件)');
      } else {
        for (final m in outcome.hits.take(60)) {
          buffer.writeln('  [命中] ${m['path']}');
        }
        if (outcome.hits.length > 60) {
          buffer.writeln('  ... 还有 ${outcome.hits.length - 60} 条未展示');
        }
      }
      if (outcome.blockedDirs.isNotEmpty) {
        buffer.writeln('被拒目录列表:');
        for (final b in outcome.blockedDirs) {
          buffer.writeln('  - $b');
        }
      }
    } catch (e) {
      buffer.writeln('真实扫描算法执行异常: $e');
    }
    buffer.writeln();

    buffer.writeln('=== MediaStore 系统索引结果 (主数据源) ===');
    try {
      final mediaHits = await _queryMediaStore(extensions);
      buffer.writeln('MediaStore 命中: ${mediaHits.length} 个');
      for (final h in mediaHits.take(60)) {
        buffer.writeln('  [命中] ${h.path}');
      }
      if (mediaHits.length > 60) {
        buffer.writeln('  ... 还有 ${mediaHits.length - 60} 条未展示');
      }
    } catch (e) {
      buffer.writeln('MediaStore 查询异常: $e');
    }
    buffer.writeln();
    buffer.writeln('=== 报告结束 ===');
    return buffer.toString();
  }
}
