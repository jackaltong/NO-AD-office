import 'dart:io';

import 'package:path/path.dart' as p;

import 'native_bridge.dart';

/// Manages persistent app-owned copies for transient files (e.g. SAF/cache
/// paths or incoming `ACTION_VIEW` `content://` URIs), while avoiding
/// unnecessary duplication for files that already live at permanent on-device
/// paths discovered by the device file scanner.
///
/// Race-safety guarantees:
/// - Tracks active/in-flight imports in [_protectedPaths] so background orphan
///   cleanup can NEVER delete a file that is currently being imported or opened.
/// - Enforces a minimum age grace window ([orphanMinAge]) before deleting any
///   unreferenced file in `opened_documents/`, preventing stale recent-list
///   snapshots (e.g. cold-start `_loadRecents` racing with `ACTION_VIEW`) from
///   ever removing a freshly imported document.
class AppFileStorage {
  static const _subDir = 'opened_documents';

  /// Files newer than this threshold are never removed by background orphan
  /// cleanup, eliminating cold-start / concurrent-import deletion races.
  static const Duration defaultOrphanMinAge = Duration(seconds: 60);

  static final Set<String> _protectedPaths = <String>{};

  static Future<Directory> _storageDir() async {
    final basePath = await NativeBridge.getAppDocumentsDir();
    final dir = Directory(p.join(basePath, _subDir));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Marks [filePath] as actively in-use so concurrent cleanup skips it.
  static void protectPath(String filePath) {
    _protectedPaths.add(p.normalize(filePath));
  }

  /// Imports [sourcePath] into persistent app storage ONLY when [isTemporary]
  /// is true (e.g. SAF cache copy or `content://` intent copy).
  /// Permanent on-device paths are returned as-is to avoid doubling disk usage.
  static Future<String> importFile(
    String sourcePath,
    String originalName, {
    bool isTemporary = true,
  }) async {
    if (!isTemporary) {
      return sourcePath;
    }
    final dir = await _storageDir();
    final ext = p.extension(originalName);
    final baseName = p.basenameWithoutExtension(originalName);
    final safeBase = baseName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final uniquePrefix = DateTime.now().microsecondsSinceEpoch;
    final destPath = p.normalize(p.join(dir.path, '${uniquePrefix}_$safeBase$ext'));

    // Protect the destination path BEFORE creating the file so any concurrent
    // cleanup pass cannot touch it.
    _protectedPaths.add(destPath);

    final sourceFile = File(sourcePath);
    final destFile = await sourceFile.copy(destPath);
    return destFile.path;
  }

  /// Returns true only when [filePath] resides inside our own
  /// `opened_documents` directory, guaranteeing we never accidentally delete
  /// a user's original document on shared storage.
  static Future<bool> isManagedCopy(String filePath) async {
    try {
      final dir = await _storageDir();
      final normalizedDir = p.normalize(dir.path);
      final normalizedFile = p.normalize(filePath);
      return p.isWithin(normalizedDir, normalizedFile);
    } catch (_) {
      return false;
    }
  }

  /// Best-effort deletion of a managed copy; ignores original user files and
  /// swallows I/O errors so cleanup never crashes the UI.
  static Future<void> deleteIfManaged(String path) async {
    try {
      final normalized = p.normalize(path);
      _protectedPaths.remove(normalized);
      if (!await isManagedCopy(normalized)) return;
      final f = File(normalized);
      if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {
      // Best-effort cleanup only.
    }
  }

  /// Removes leftover files in `opened_documents/` that are no longer
  /// referenced by [activePaths], are NOT protected by an in-flight import,
  /// and are older than [minAge] (defaults to 60 seconds).
  static Future<void> cleanupOrphanedCopies(
    Set<String> activePaths, {
    Duration minAge = defaultOrphanMinAge,
  }) async {
    try {
      final dir = await _storageDir();
      if (!await dir.exists()) return;
      final normalizedActive = activePaths.map(p.normalize).toSet();
      final cutoff = DateTime.now().subtract(minAge);

      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final normPath = p.normalize(entity.path);
        if (normalizedActive.contains(normPath)) continue;
        if (_protectedPaths.contains(normPath)) continue;
        try {
          if (minAge > Duration.zero) {
            final stat = await entity.stat();
            if (stat.modified.isAfter(cutoff)) continue;
          }
          await entity.delete();
        } catch (_) {
          // Ignore single-file deletion errors.
        }
      }
    } catch (_) {
      // Best-effort cleanup only.
    }
  }
}
