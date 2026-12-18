import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'app_file_storage.dart';
import 'native_bridge.dart';

/// One entry in the "recently opened" list, persisted locally as a lightweight
/// JSON file in app-private storage (zero third-party plugin dependencies,
/// strictly offline).
class RecentFileEntry {
  final String path;
  final String name;
  final String ext;
  final int lastOpenedMillis;
  final int? sizeBytes;

  const RecentFileEntry({
    required this.path,
    required this.name,
    required this.ext,
    required this.lastOpenedMillis,
    this.sizeBytes,
  });

  Map<String, dynamic> toJson() => {
        'path': path,
        'name': name,
        'ext': ext,
        'lastOpenedMillis': lastOpenedMillis,
        'sizeBytes': sizeBytes,
      };

  factory RecentFileEntry.fromJson(Map<String, dynamic> json) => RecentFileEntry(
        path: json['path'] as String,
        name: json['name'] as String,
        ext: json['ext'] as String,
        lastOpenedMillis: json['lastOpenedMillis'] as int,
        sizeBytes: json['sizeBytes'] as int?,
      );
}

/// Simple local persistence for the "recent documents" list shown on the
/// home screen. Capped at [_maxEntries] most-recently-opened files, and
/// automatically cleans up evicted managed copies to prevent storage leaks.
class RecentFilesStore {
  static const _fileName = 'recent_files_v1.json';
  static const _maxEntries = 30;

  @visibleForTesting
  static Directory? storageDirOverride;

  static Future<File> _storeFile() async {
    final basePath =
        storageDirOverride?.path ?? await NativeBridge.getAppDocumentsDir();
    final dir = Directory(basePath);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return File(p.join(dir.path, _fileName));
  }

  static Future<List<RecentFileEntry>> load() async {
    try {
      final file = await _storeFile();
      if (!file.existsSync()) return [];
      final raw = file.readAsStringSync();
      if (raw.isEmpty) return [];
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) => RecentFileEntry.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _save(List<RecentFileEntry> entries) async {
    final file = await _storeFile();
    final encoded = jsonEncode(entries.map((e) => e.toJson()).toList());
    await file.writeAsString(encoded, flush: true);
  }

  static Future<void> addOrUpdate(RecentFileEntry entry) async {
    final current = await load();
    current.removeWhere((e) => e.path == entry.path);
    current.insert(0, entry);

    final evicted = current.length > _maxEntries
        ? current.sublist(_maxEntries)
        : const <RecentFileEntry>[];
    final capped = current.take(_maxEntries).toList();
    await _save(capped);

    for (final old in evicted) {
      await AppFileStorage.deleteIfManaged(old.path);
    }
  }

  static Future<void> remove(String path) async {
    final current = await load();
    current.removeWhere((e) => e.path == path);
    await _save(current);
  }

  static Future<void> clear() async {
    final current = await load();
    try {
      final file = await _storeFile();
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Ignore cleanup errors.
    }
    for (final e in current) {
      await AppFileStorage.deleteIfManaged(e.path);
    }
  }
}
