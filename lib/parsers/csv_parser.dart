import 'dart:convert';
import 'dart:typed_data';

import '../models/document_models.dart';
import '../utils/native_bridge.dart';

/// Pure-Dart RFC-4180 compliant CSV parser (replaces the external `csv`
/// package to reduce APK size). Supports:
/// - UTF-8 BOM removal
/// - Automatic delimiter detection (comma, semicolon, tab) outside quotes
/// - Quoted fields containing delimiters, escaped quotes (`""`), and newlines
/// - Native GB18030/GBK decoding on Android via [parseAsync] for Chinese CSVs
class CsvParser {
  /// Synchronous parse (UTF-8 with Latin-1 fallback).
  static SpreadSheetDoc parse(Uint8List bytes) {
    final text = _decodeSync(bytes);
    return _parseText(text);
  }

  /// Asynchronous parse that tries UTF-8 first, then Android's built-in
  /// GB18030/GBK decoder (zero APK size overhead) for non-UTF-8 Chinese CSVs,
  /// falling back to Latin-1.
  static Future<SpreadSheetDoc> parseAsync(Uint8List bytes) async {
    String text;
    try {
      text = utf8.decode(bytes);
    } catch (_) {
      final gbk = await NativeBridge.decodeGbk(bytes);
      text = gbk ?? latin1.decode(bytes);
    }
    return _parseText(text);
  }

  static String _decodeSync(Uint8List bytes) {
    try {
      return utf8.decode(bytes);
    } catch (_) {
      return latin1.decode(bytes);
    }
  }

  static SpreadSheetDoc _parseText(String rawText) {
    // Strip UTF-8 BOM if present so the first header cell has no invisible char.
    var text = rawText;
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    if (text.trim().isEmpty) {
      throw const FormatException('CSV 文件内容为空');
    }

    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final delimiter = _detectDelimiter(normalized);
    final rows = _parseRfc4180(normalized, delimiter);

    if (rows.isEmpty) {
      throw const FormatException('CSV 文件不包含任何数据行');
    }
    return SpreadSheetDoc(
      sheets: [SpreadSheetTab(name: 'CSV', rows: rows)],
    );
  }

  /// Samples the first few non-empty lines outside double quotes to reliably
  /// pick between `,`, `;`, and `\t`.
  static String _detectDelimiter(String text) {
    final candidates = [',', ';', '\t'];
    final counts = <String, int>{',': 0, ';': 0, '\t': 0};
    var inQuotes = false;
    var linesSampled = 0;

    for (var i = 0; i < text.length && linesSampled < 5; i++) {
      final ch = text[i];
      if (ch == '"') {
        inQuotes = !inQuotes;
      } else if (ch == '\n' && !inQuotes) {
        linesSampled++;
      } else if (!inQuotes && counts.containsKey(ch)) {
        counts[ch] = counts[ch]! + 1;
      }
    }

    var best = ',';
    var bestCount = 0;
    for (final c in candidates) {
      if (counts[c]! > bestCount) {
        bestCount = counts[c]!;
        best = c;
      }
    }
    return best;
  }

  static List<List<String>> _parseRfc4180(String text, String delimiter) {
    final delimUnit = delimiter.codeUnitAt(0);
    final rows = <List<String>>[];
    var currentRow = <String>[];
    final field = StringBuffer();
    var inQuotes = false;
    var atFieldStart = true;

    final len = text.length;
    for (var i = 0; i < len; i++) {
      final unit = text.codeUnitAt(i);
      if (inQuotes) {
        if (unit == 0x22 /* " */) {
          if (i + 1 < len && text.codeUnitAt(i + 1) == 0x22) {
            field.write('"');
            i++; // escaped quote
          } else {
            inQuotes = false;
          }
        } else {
          field.writeCharCode(unit);
        }
      } else {
        if (atFieldStart && unit == 0x22 /* " */) {
          inQuotes = true;
          atFieldStart = false;
        } else if (unit == delimUnit) {
          currentRow.add(field.toString());
          field.clear();
          atFieldStart = true;
        } else if (unit == 0x0A /* \n */) {
          currentRow.add(field.toString());
          field.clear();
          atFieldStart = true;
          if (currentRow.any((cell) => cell.trim().isNotEmpty)) {
            rows.add(currentRow);
          }
          currentRow = <String>[];
        } else {
          field.writeCharCode(unit);
          atFieldStart = false;
        }
      }
    }

    // Flush final field / row.
    if (field.isNotEmpty || currentRow.isNotEmpty) {
      currentRow.add(field.toString());
      if (currentRow.any((cell) => cell.trim().isNotEmpty)) {
        rows.add(currentRow);
      }
    }
    return rows;
  }
}
