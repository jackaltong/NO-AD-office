import 'dart:math' as math;
import 'dart:typed_data';

import '../models/document_models.dart';
import 'legacy_binary_text_extractor.dart';
import 'ole2_reader.dart';

/// Parser for legacy binary `.xls` (Excel 97-2003 / BIFF8) files.
///
/// Reads the OLE2 `Workbook` stream and decodes core BIFF8 records
/// (`BOUNDSHEET`, `SST` + `CONTINUE`, `LABELSST`, `LABEL`, `NUMBER`, `RK`,
/// `MULRK`, `BOOLERR`) to recover real multi-sheet 2D tables with both text
/// and numeric cells. Falls back cleanly to UTF-16LE heuristic extraction if
/// the binary cannot be decoded as BIFF8.
class XlsParser {
  static SpreadSheetDoc parse(Uint8List bytes) {
    final ole = Ole2Reader.tryParse(bytes);
    final workbook = ole?.stream('Workbook') ?? ole?.stream('Book');
    if (workbook != null && workbook.isNotEmpty) {
      final biffSheets = _parseBiff8Workbook(workbook);
      if (biffSheets.isNotEmpty) {
        return SpreadSheetDoc(
          sheets: biffSheets,
          isBestEffort: true,
          warning: '这是旧版 .xls 二进制格式，已通过轻量 BIFF8 引擎还原行列与基础数据；'
              '复杂公式与高级样式可能未完整呈现，建议转换为 .xlsx 查看完整效果。',
        );
      }
    }

    final paragraphs = LegacyBinaryTextExtractor.extractParagraphs(bytes);
    if (paragraphs.isEmpty) {
      throw const FormatException('未能从该 .xls 文件中提取到可识别的文本内容');
    }
    final rows = [
      for (final text in paragraphs) [text],
    ];
    return SpreadSheetDoc(
      sheets: [SpreadSheetTab(name: 'Sheet1', rows: rows)],
      isBestEffort: true,
      warning: '这是旧版 .xls 二进制格式，当前以兼容模式提取文本内容预览，'
          '原始行列结构、公式与数值格式未能完整还原。建议转换为 .xlsx 后查看完整效果。',
    );
  }

  static List<SpreadSheetTab> _parseBiff8Workbook(Uint8List data) {
    try {
      final bd = ByteData.sublistView(data);
      final sheetDecls = <_BiffSheetDecl>[];
      final sst = <String>[];

      // Pass 1: Read Workbook globals (BOUNDSHEET + SST + CONTINUE)
      var pos = 0;
      while (pos + 4 <= data.length) {
        final recId = bd.getUint16(pos, Endian.little);
        final recLen = bd.getUint16(pos + 2, Endian.little);
        pos += 4;
        if (pos + recLen > data.length) break;

        if (recId == 0x0085 && recLen >= 8) {
          // BOUNDSHEET
          final offset = bd.getUint32(pos, Endian.little);
          final nameLen = data[pos + 6];
          final flags = data[pos + 7];
          final isUtf16 = (flags & 0x01) != 0;
          final name = _readBiffStringBytes(data, pos + 8, nameLen, isUtf16);
          sheetDecls.add(_BiffSheetDecl(name.isEmpty ? 'Sheet' : name, offset));
        } else if (recId == 0x00FC && recLen >= 8) {
          // SST (may be followed by one or more CONTINUE 0x003C records)
          final chunks = <Uint8List>[Uint8List.sublistView(data, pos, pos + recLen)];
          var nextPos = pos + recLen;
          while (nextPos + 4 <= data.length) {
            final nextId = bd.getUint16(nextPos, Endian.little);
            final nextLen = bd.getUint16(nextPos + 2, Endian.little);
            if (nextId != 0x003C || nextPos + 4 + nextLen > data.length) break;
            chunks.add(Uint8List.sublistView(data, nextPos + 4, nextPos + 4 + nextLen));
            nextPos += 4 + nextLen;
          }
          _parseSst(chunks, sst);
          pos = nextPos;
          continue;
        } else if (recId == 0x000A) {
          // EOF of workbook globals
          break;
        }
        pos += recLen;
      }

      if (sheetDecls.isEmpty) return const [];

      // Pass 2: Read each worksheet substream
      final tabs = <SpreadSheetTab>[];
      for (final decl in sheetDecls) {
        if (decl.offset < 0 || decl.offset >= data.length) continue;
        final rows = _parseBiff8Sheet(data, bd, decl.offset, sst);
        if (rows.isNotEmpty) {
          tabs.add(SpreadSheetTab(name: decl.name, rows: rows));
        }
      }
      return tabs;
    } catch (_) {
      return const [];
    }
  }

  static List<List<String>> _parseBiff8Sheet(
    Uint8List data,
    ByteData bd,
    int startOffset,
    List<String> sst,
  ) {
    final grid = <int, Map<int, String>>{};
    var maxRow = -1;
    var maxCol = -1;

    void putCell(int r, int c, String val) {
      if (r < 0 || c < 0 || r > 50000 || c > 256) return;
      (grid[r] ??= <int, String>{})[c] = val;
      if (r > maxRow) maxRow = r;
      if (c > maxCol) maxCol = c;
    }

    var pos = startOffset;
    var bofDepth = 0;
    while (pos + 4 <= data.length) {
      final recId = bd.getUint16(pos, Endian.little);
      final recLen = bd.getUint16(pos + 2, Endian.little);
      pos += 4;
      if (pos + recLen > data.length) break;

      if (recId == 0x0809) {
        bofDepth++;
      } else if (recId == 0x000A) {
        bofDepth--;
        if (bofDepth <= 0) break;
      } else if (bofDepth == 1) {
        switch (recId) {
          case 0x00FD: // LABELSST
            if (recLen >= 10) {
              final r = bd.getUint16(pos, Endian.little);
              final c = bd.getUint16(pos + 2, Endian.little);
              final idx = bd.getUint32(pos + 6, Endian.little);
              if (idx < sst.length) putCell(r, c, sst[idx]);
            }
            break;
          case 0x0204: // LABEL (BIFF8 Unicode string)
            if (recLen >= 9) {
              final r = bd.getUint16(pos, Endian.little);
              final c = bd.getUint16(pos + 2, Endian.little);
              final charCount = bd.getUint16(pos + 6, Endian.little);
              final flags = data[pos + 8];
              final isUtf16 = (flags & 0x01) != 0;
              putCell(r, c, _readBiffStringBytes(data, pos + 9, charCount, isUtf16));
            }
            break;
          case 0x0203: // NUMBER (IEEE 754 double)
            if (recLen >= 14) {
              final r = bd.getUint16(pos, Endian.little);
              final c = bd.getUint16(pos + 2, Endian.little);
              final num = bd.getFloat64(pos + 6, Endian.little);
              putCell(r, c, _formatNumber(num));
            }
            break;
          case 0x027E: // RK
            if (recLen >= 10) {
              final r = bd.getUint16(pos, Endian.little);
              final c = bd.getUint16(pos + 2, Endian.little);
              final rk = bd.getUint32(pos + 6, Endian.little);
              putCell(r, c, _formatNumber(_decodeRk(rk)));
            }
            break;
          case 0x00BD: // MULRK
            if (recLen >= 12) {
              final r = bd.getUint16(pos, Endian.little);
              final firstCol = bd.getUint16(pos + 2, Endian.little);
              final lastCol = bd.getUint16(pos + recLen - 2, Endian.little);
              final count = lastCol - firstCol + 1;
              for (var i = 0; i < count; i++) {
                final rkOff = pos + 4 + i * 6 + 2;
                if (rkOff + 4 > pos + recLen) break;
                final rk = bd.getUint32(rkOff, Endian.little);
                putCell(r, firstCol + i, _formatNumber(_decodeRk(rk)));
              }
            }
            break;
          case 0x0205: // BOOLERR
            if (recLen >= 8) {
              final r = bd.getUint16(pos, Endian.little);
              final c = bd.getUint16(pos + 2, Endian.little);
              final val = data[pos + 6];
              final isErr = data[pos + 7] != 0;
              if (!isErr) putCell(r, c, val != 0 ? 'TRUE' : 'FALSE');
            }
            break;
        }
      }
      pos += recLen;
    }

    if (maxRow < 0 || maxCol < 0) return const [];
    final rows = <List<String>>[];
    for (var r = 0; r <= maxRow; r++) {
      final rowMap = grid[r];
      if (rowMap == null) {
        rows.add(const []);
      } else {
        final row = List<String>.filled(maxCol + 1, '');
        rowMap.forEach((c, v) => row[c] = v);
        rows.add(row);
      }
    }
    return rows;
  }

  static void _parseSst(List<Uint8List> chunks, List<String> out) {
    final reader = _ChunkedReader(chunks);
    if (reader.remainingInChunk < 8) return;
    reader.skip(4); // total strings
    final uniqueCount = reader.readUint32();
    for (var i = 0; i < uniqueCount; i++) {
      if (!reader.ensureBytes(3)) break;
      final charCount = reader.readUint16();
      final flags = reader.readByte();
      var isUtf16 = (flags & 0x01) != 0;
      final hasExt = (flags & 0x04) != 0;
      final hasRich = (flags & 0x08) != 0;
      final rtRuns = hasRich ? reader.readUint16() : 0;
      final extSize = hasExt ? reader.readUint32() : 0;

      final buf = StringBuffer();
      var charsLeft = charCount;
      while (charsLeft > 0) {
        if (reader.remainingInChunk == 0) {
          if (!reader.advanceChunk()) break;
          // Continuation chunk starts with 1-byte compression flag
          isUtf16 = (reader.readByte() & 0x01) != 0;
        }
        final bytesPerChar = isUtf16 ? 2 : 1;
        final canRead = math.min(charsLeft, reader.remainingInChunk ~/ bytesPerChar);
        if (canRead <= 0) break;
        for (var k = 0; k < canRead; k++) {
          final code = isUtf16 ? reader.readUint16() : reader.readByte();
          buf.writeCharCode(code);
        }
        charsLeft -= canRead;
      }
      out.add(buf.toString());
      if (rtRuns > 0) reader.skip(rtRuns * 4);
      if (extSize > 0) reader.skip(extSize);
    }
  }

  static String _readBiffStringBytes(
    Uint8List data,
    int offset,
    int charCount,
    bool isUtf16,
  ) {
    final buf = StringBuffer();
    if (isUtf16) {
      for (var i = 0; i < charCount; i++) {
        final p = offset + i * 2;
        if (p + 1 >= data.length) break;
        buf.writeCharCode(data[p] | (data[p + 1] << 8));
      }
    } else {
      for (var i = 0; i < charCount; i++) {
        final p = offset + i;
        if (p >= data.length) break;
        buf.writeCharCode(data[p]);
      }
    }
    return buf.toString();
  }

  static double _decodeRk(int rk) {
    final isDiv100 = (rk & 0x01) != 0;
    final isInt = (rk & 0x02) != 0;
    double value;
    if (isInt) {
      // Signed 30-bit integer (arithmetic shift right by 2)
      final signed32 = rk.toSigned(32);
      value = (signed32 >> 2).toDouble();
    } else {
      final bd = ByteData(8);
      bd.setUint32(4, rk & 0xFFFFFFFC, Endian.little);
      value = bd.getFloat64(0, Endian.little);
    }
    return isDiv100 ? value / 100.0 : value;
  }

  static String _formatNumber(double val) {
    if (val.isNaN || val.isInfinite) return '';
    if (val == val.roundToDouble() && val.abs() < 1e15) {
      return val.toInt().toString();
    }
    return double.parse(val.toStringAsPrecision(12)).toString();
  }
}

class _BiffSheetDecl {
  final String name;
  final int offset;
  const _BiffSheetDecl(this.name, this.offset);
}

class _ChunkedReader {
  final List<Uint8List> chunks;
  int chunkIdx = 0;
  int pos = 0;

  _ChunkedReader(this.chunks);

  int get remainingInChunk =>
      chunkIdx < chunks.length ? chunks[chunkIdx].length - pos : 0;

  bool advanceChunk() {
    if (chunkIdx + 1 >= chunks.length) return false;
    chunkIdx++;
    pos = 0;
    return true;
  }

  bool ensureBytes(int n) {
    while (remainingInChunk == 0) {
      if (!advanceChunk()) return false;
    }
    return remainingInChunk >= n;
  }

  int readByte() {
    while (remainingInChunk == 0) {
      if (!advanceChunk()) return 0;
    }
    return chunks[chunkIdx][pos++];
  }

  int readUint16() {
    final lo = readByte();
    final hi = readByte();
    return lo | (hi << 8);
  }

  int readUint32() {
    final b0 = readByte();
    final b1 = readByte();
    final b2 = readByte();
    final b3 = readByte();
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
  }

  void skip(int n) {
    var left = n;
    while (left > 0) {
      if (remainingInChunk == 0) {
        if (!advanceChunk()) return;
      }
      final step = math.min(left, remainingInChunk);
      pos += step;
      left -= step;
    }
  }
}
