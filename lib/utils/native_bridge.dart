import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A file opened externally via Android ACTION_VIEW ("Open with No Ad Office").
class ExternalOpenedFile {
  final String path;
  final String name;
  final bool isTemporary;

  const ExternalOpenedFile({
    required this.path,
    required this.name,
    required this.isTemporary,
  });
}

/// Lightweight bridge to our Android native methods in `MainActivity.kt`.
///
/// Consolidating storage paths, storage permissions, MediaStore querying,
/// GBK decoding, and incoming ACTION_VIEW intents onto a single channel lets
/// us remove `path_provider` (+ jni/jni_flutter native .so libs),
/// `permission_handler`, and `shared_preferences` (+ AndroidX DataStore)
/// without losing any functionality.
class NativeBridge {
  static const MethodChannel channel = MethodChannel(
    'com.internal.noadoffice/native',
  );

  /// Optional test overrides so unit/widget tests can run without Android.
  @visibleForTesting
  static String? appDocumentsDirOverride;

  @visibleForTesting
  static List<String>? externalStorageDirsOverride;

  @visibleForTesting
  static bool? storagePermissionOverride;

  static void Function(ExternalOpenedFile)? _externalFileHandler;
  static bool _handlerRegistered = false;

  static void setExternalFileHandler(
    void Function(ExternalOpenedFile)? handler,
  ) {
    _externalFileHandler = handler;
    if (!_handlerRegistered) {
      _handlerRegistered = true;
      channel.setMethodCallHandler((call) async {
        if (call.method == 'onExternalFileOpened') {
          final args = call.arguments;
          if (args is Map) {
            final path = args['path'] as String?;
            final name = args['name'] as String?;
            final isTemp = (args['isTemporary'] as bool?) ?? true;
            if (path != null && name != null) {
              _externalFileHandler?.call(
                ExternalOpenedFile(
                  path: path,
                  name: name,
                  isTemporary: isTemp,
                ),
              );
            }
          }
        }
      });
    }
  }

  static Future<ExternalOpenedFile?> consumeInitialIntentFile() async {
    if (!Platform.isAndroid) return null;
    try {
      final raw = await channel.invokeMapMethod<Object?, Object?>(
        'consumeInitialIntentFile',
      );
      if (raw == null) return null;
      final path = raw['path'] as String?;
      final name = raw['name'] as String?;
      final isTemp = (raw['isTemporary'] as bool?) ?? true;
      if (path == null || name == null) return null;
      return ExternalOpenedFile(path: path, name: name, isTemporary: isTemp);
    } catch (_) {
      return null;
    }
  }

  static Future<String> getAppDocumentsDir() async {
    if (appDocumentsDirOverride != null) return appDocumentsDirOverride!;
    try {
      final dir = await channel.invokeMethod<String>('getAppDocumentsDir');
      if (dir != null && dir.isNotEmpty) return dir;
    } catch (_) {
      // Fall back on non-Android / unit tests.
    }
    final fallback = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}no_ad_office_data',
    );
    if (!await fallback.exists()) {
      await fallback.create(recursive: true);
    }
    return fallback.path;
  }

  static Future<List<String>> getExternalStorageDirs() async {
    if (externalStorageDirsOverride != null) {
      return List<String>.from(externalStorageDirsOverride!);
    }
    try {
      final raw = await channel.invokeListMethod<String>(
        'getExternalStorageDirs',
      );
      return raw ?? const [];
    } catch (_) {
      return const [];
    }
  }

  static Future<bool> isStoragePermissionGranted() async {
    if (storagePermissionOverride != null) return storagePermissionOverride!;
    try {
      final granted = await channel.invokeMethod<bool>(
        'isStoragePermissionGranted',
      );
      return granted ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> requestStoragePermission() async {
    if (storagePermissionOverride != null) return storagePermissionOverride!;
    try {
      final granted = await channel.invokeMethod<bool>(
        'requestStoragePermission',
      );
      return granted ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> openAppSettings() async {
    try {
      await channel.invokeMethod<void>('openAppSettings');
    } catch (_) {
      // Ignore on unsupported platforms / tests.
    }
  }

  static Future<Map<String, Object?>> getStoragePermissionDiagnostics() async {
    if (storagePermissionOverride != null) {
      final label = storagePermissionOverride! ? 'granted' : 'denied';
      return {
        'manageExternalStorage': label,
        'readExternalStorage': label,
      };
    }
    try {
      final raw = await channel.invokeMapMethod<String, Object?>(
        'getStoragePermissionDiagnostics',
      );
      return raw ?? const {};
    } catch (_) {
      return const {};
    }
  }

  static Future<List<Map<Object?, Object?>>> queryMediaStoreDocuments(
    List<String> extensions,
  ) async {
    if (!Platform.isAndroid) return const [];
    try {
      final raw = await channel.invokeListMethod<Map<Object?, Object?>>(
        'queryDocuments',
        {'extensions': extensions.map((e) => e.toLowerCase()).toList()},
      );
      return raw ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// Uses Android's built-in JVM GB18030/GBK charset decoder (zero APK size
  /// cost) to decode legacy Chinese CSV files. Returns null on non-Android or
  /// if unavailable.
  static Future<String?> decodeGbk(Uint8List bytes) async {
    if (!Platform.isAndroid) return null;
    try {
      return await channel.invokeMethod<String>('decodeGbk', {'bytes': bytes});
    } catch (_) {
      return null;
    }
  }

  /// Launches Android's native SAF document picker (`ACTION_OPEN_DOCUMENT`)
  /// directly via `MainActivity.kt`, replacing the heavy `file_picker` plugin.
  static Future<ExternalOpenedFile?> pickDocument(
    List<String> extensions,
  ) async {
    if (!Platform.isAndroid) return null;
    final mimeTypes = _mimeTypesForExtensions(extensions);
    try {
      final raw = await channel.invokeMapMethod<Object?, Object?>(
        'pickDocument',
        {'mimeTypes': mimeTypes},
      );
      if (raw == null) return null;
      final path = raw['path'] as String?;
      final name = raw['name'] as String?;
      final isTemp = (raw['isTemporary'] as bool?) ?? true;
      if (path == null || name == null) return null;
      return ExternalOpenedFile(path: path, name: name, isTemporary: isTemp);
    } catch (_) {
      return null;
    }
  }

  /// Hands a file off to an installed external viewer (e.g. for 3D CAD
  /// formats or user-selected third-party CAD apps) via FileProvider.
  static Future<bool> openExternalViewer(String path, String name) async {
    if (!Platform.isAndroid) return false;
    try {
      final opened = await channel.invokeMethod<bool>(
        'openExternal',
        {'path': path, 'name': name},
      );
      return opened ?? false;
    } catch (_) {
      return false;
    }
  }

  static List<String> _mimeTypesForExtensions(List<String> extensions) {
    // When picking all formats, CSV, or CAD (many OEMs don't register MIME
    // types for .dwg/.dxf/.csv), allow */* so Android's SAF picker never grays
    // out valid files.
    if (extensions.length >= 6 ||
        extensions.contains('csv') ||
        extensions.contains('dwg')) {
      return const ['*/*'];
    }
    final mimes = <String>{};
    for (final ext in extensions) {
      switch (ext.toLowerCase()) {
        case 'pdf':
          mimes.add('application/pdf');
          break;
        case 'doc':
          mimes.add('application/msword');
          break;
        case 'docx':
          mimes.add(
            'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
          );
          break;
        case 'xls':
          mimes.add('application/vnd.ms-excel');
          break;
        case 'xlsx':
          mimes.add(
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          );
          break;
        case 'ppt':
          mimes.add('application/vnd.ms-powerpoint');
          break;
        case 'pptx':
          mimes.add(
            'application/vnd.openxmlformats-officedocument.presentationml.presentation',
          );
          break;
      }
    }
    return mimes.isEmpty ? const ['*/*'] : mimes.toList();
  }
}
