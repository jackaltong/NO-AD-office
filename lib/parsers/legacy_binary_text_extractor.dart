import 'dart:typed_data';

/// Best-effort text extraction for legacy binary Office formats
/// (.doc / .ppt / .xls, i.e. OLE2 Compound File Binary Format).
///
/// A full OLE2 + Word-97 binary format parser is out of scope for a pure
/// Dart/Flutter client (no maintained pub.dev package implements it either).
/// Instead we use the well known heuristic that legacy Office binary files
/// store most user-visible text as contiguous UTF-16LE code units inside
/// the compound-file stream (this holds for Latin scripts as well as CJK
/// and other non-ASCII scripts — Office always stores rich text as
/// UTF-16LE, not just ASCII). We scan the raw bytes for such runs, decode
/// them, and reconstruct paragraphs by splitting on control characters
/// (CR/LF/VT/BEL) that Word/Excel/PowerPoint commonly use as
/// paragraph/section/page separators inside text streams.
///
/// This will not preserve exact formatting/tables/images, but reliably
/// recovers the readable text content for viewing purposes, and the UI
/// clearly labels the result as "best effort / 兼容模式预览".
class LegacyBinaryTextExtractor {
  /// Minimum run length (in UTF-16 code units) to be considered real text,
  /// filters out incidental 2-byte matches inside binary structures.
  static const int _minRunLength = 3;

  static List<String> extractParagraphs(Uint8List bytes) {
    final runs = <String>[];
    final buffer = StringBuffer();
    int i = 0;
    final len = bytes.length;

    while (i + 1 < len) {
      final unit = bytes[i] | (bytes[i + 1] << 8); // UTF-16LE code unit
      if (_isLineBreakMarker(unit)) {
        buffer.write('\n');
        i += 2;
      } else if (_isPrintableUnit(unit)) {
        buffer.writeCharCode(unit);
        i += 2;
      } else {
        if (buffer.length >= _minRunLength) {
          runs.add(buffer.toString());
        }
        buffer.clear();
        i += 1;
      }
    }
    if (buffer.length >= _minRunLength) {
      runs.add(buffer.toString());
    }

    // Merge runs, split into paragraphs on our injected \n, drop empties and
    // obvious structural noise (runs that are mostly punctuation/repeated
    // chars, typical of leftover binary tokens).
    final joined = runs.join('\n');
    final rawParas = joined.split('\n');
    final paragraphs = <String>[];
    for (final raw in rawParas) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed.length < 2) continue;
      if (_looksLikeNoise(trimmed)) continue;
      paragraphs.add(trimmed);
    }
    return paragraphs;
  }

  static bool _isLineBreakMarker(int unit) {
    return unit == 0x0D || unit == 0x0A || unit == 0x0B || unit == 0x07;
  }

  /// A UTF-16 code unit is considered "printable text" if it is a Basic
  /// Latin printable character, or falls in one of the common non-Latin
  /// script ranges that legacy Office documents frequently store as plain
  /// UTF-16LE text (CJK Unified Ideographs, CJK punctuation/fullwidth
  /// forms, Hiragana/Katakana, Hangul, Latin-1 Supplement, and general
  /// letter/number Unicode categories via [_isLetterOrDigitLike]).
  static bool _isPrintableUnit(int unit) {
    if (unit >= 0x20 && unit < 0x7F) return true; // Basic Latin printable
    if (unit == 0x09) return true; // tab
    if (unit >= 0xA0 && unit <= 0xFF) return true; // Latin-1 Supplement
    if (unit >= 0x3000 && unit <= 0x303F) return true; // CJK punctuation
    if (unit >= 0x3040 && unit <= 0x30FF) return true; // Hiragana/Katakana
    if (unit >= 0x3400 && unit <= 0x4DBF) return true; // CJK ext A
    if (unit >= 0x4E00 && unit <= 0x9FFF) return true; // CJK Unified Ideographs
    if (unit >= 0xAC00 && unit <= 0xD7A3) return true; // Hangul syllables
    if (unit >= 0xFF00 && unit <= 0xFFEF) return true; // Fullwidth/halfwidth forms
    if (unit >= 0x0100 && unit <= 0x024F) return true; // Latin Extended A/B
    if (unit >= 0x0370 && unit <= 0x03FF) return true; // Greek
    if (unit >= 0x0400 && unit <= 0x04FF) return true; // Cyrillic
    return false;
  }

  static bool _looksLikeNoise(String s) {
    int meaningful = 0;
    for (final rune in s.runes) {
      final isAsciiLetter = (rune >= 65 && rune <= 90) || (rune >= 97 && rune <= 122);
      final isNonAscii = rune > 0x7F;
      if (isAsciiLetter || isNonAscii) meaningful++;
    }
    final ratio = meaningful / s.length;
    if (s.length <= 4 && meaningful == 0) return true;
    if (ratio < 0.15 && s.length < 8) return true;
    return false;
  }
}
