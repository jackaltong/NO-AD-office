import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// Serves the bundled offline CAD viewer (HTML + JS + gzipped LibreDWG WASM)
/// and the opened drawing over `http://127.0.0.1:<port>/<token>/...`.
///
/// Transparently serves pre-compressed `.gz` assets (`libredwg-web.wasm.gz`,
/// `index.js.gz`) with `Content-Encoding: gzip` so the APK stays ~7.5 MB
/// smaller AND WebView streams/instantiates WASM faster with lower peak RAM.
class CadAssetServer {
  CadAssetServer._(this._server, this.port, this.token);

  static const String _assetRoot = 'assets/cad_viewer';

  final HttpServer _server;
  final int port;
  final String token;

  static CadAssetServer? _instance;
  static Future<CadAssetServer>? _starting;

  final Map<String, String> _files = <String, String>{};
  int _nextFileId = 0;

  static const Map<String, String> _mimeTypes = <String, String>{
    '.html': 'text/html; charset=utf-8',
    '.js': 'text/javascript; charset=utf-8',
    '.mjs': 'text/javascript; charset=utf-8',
    '.css': 'text/css; charset=utf-8',
    '.wasm': 'application/wasm',
    '.json': 'application/json; charset=utf-8',
    '.svg': 'image/svg+xml',
    '.woff2': 'font/woff2',
    '.ttf': 'font/ttf',
  };

  static Future<CadAssetServer> instance() {
    final CadAssetServer? existing = _instance;
    if (existing != null) return Future<CadAssetServer>.value(existing);
    return _starting ??= _start().then(
      (CadAssetServer s) {
        _instance = s;
        _starting = null;
        return s;
      },
      onError: (Object e, StackTrace st) {
        _starting = null;
        throw e;
      },
    );
  }

  static Future<CadAssetServer> _start() async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
      shared: false,
    );
    server.defaultResponseHeaders.clear();
    final Random rng = Random.secure();
    final String token = List<int>.generate(16, (_) => rng.nextInt(256))
        .map((int b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final CadAssetServer instance =
        CadAssetServer._(server, server.port, token);
    server.listen(
      instance._handle,
      onError: (Object e) {},
      cancelOnError: false,
    );
    return instance;
  }

  String urlForFile(String path, String fileName) {
    final String id = (_nextFileId++).toString();
    _files[id] = path;
    if (_files.length > 8) _files.remove(_files.keys.first);
    final String name = Uri.encodeQueryComponent(fileName);
    return 'http://127.0.0.1:$port/$token/index.html'
        '?src=/$token/file/$id&name=$name';
  }

  Future<void> _handle(HttpRequest request) async {
    final HttpResponse response = request.response;
    try {
      final List<String> segments = request.uri.pathSegments;
      if (segments.isEmpty || segments.first != token) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }
      final List<String> rest = segments.sublist(1);
      response.headers.set('Cache-Control', 'no-store');
      response.headers.set('X-Content-Type-Options', 'nosniff');

      if (rest.length == 2 && rest.first == 'file') {
        await _serveDrawing(rest[1], response);
        return;
      }
      await _serveAsset(
        rest.isEmpty ? 'index.html' : rest.join('/'),
        request,
        response,
      );
    } catch (_) {
      try {
        response.statusCode = HttpStatus.internalServerError;
        await response.close();
      } catch (_) {
        // Client already disconnected.
      }
    }
  }

  Future<void> _serveDrawing(String id, HttpResponse response) async {
    final String? path = _files[id];
    if (path == null) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final File file = File(path);
    if (!await file.exists()) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final int length = await file.length();
    response.statusCode = HttpStatus.ok;
    response.headers.contentType = ContentType('application', 'octet-stream');
    response.headers.contentLength = length;
    await response.addStream(file.openRead());
    await response.close();
  }

  Future<void> _serveAsset(
    String relative,
    HttpRequest request,
    HttpResponse response,
  ) async {
    final String normalized = p.normalize(relative);
    if (normalized.startsWith('..') || p.isAbsolute(normalized)) {
      response.statusCode = HttpStatus.forbidden;
      await response.close();
      return;
    }
    final String key = '$_assetRoot/$normalized';
    ByteData? data;
    bool isGzipped = false;

    try {
      data = await rootBundle.load(key);
    } catch (_) {
      try {
        data = await rootBundle.load('$key.gz');
        isGzipped = true;
      } catch (_) {
        data = null;
      }
    }

    if (data == null) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }

    Uint8List bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final String ext = p.extension(normalized).toLowerCase();
    response.statusCode = HttpStatus.ok;
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      _mimeTypes[ext] ?? 'application/octet-stream',
    );

    if (isGzipped) {
      final acceptEnc =
          request.headers.value(HttpHeaders.acceptEncodingHeader) ?? '';
      if (acceptEnc.toLowerCase().contains('gzip')) {
        response.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
      } else {
        bytes = Uint8List.fromList(gzip.decode(bytes));
      }
    }

    response.headers.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  Future<void> dispose() async {
    await _server.close(force: true);
    if (_instance == this) _instance = null;
  }
}
