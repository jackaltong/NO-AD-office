import 'dart:typed_data';

/// Minimal, zero-dependency pure-Dart reader for Microsoft OLE2 / CFBF
/// (Compound File Binary Format) containers used by legacy `.doc`, `.xls`,
/// and `.ppt` files.
///
/// Extracts named streams (such as `WordDocument`, `Workbook`/`Book`,
/// `PowerPoint Document`) directly so legacy parsers avoid reading raw
/// container headers, font tables, and metadata as document text.
class Ole2Reader {
  static const List<int> _magic = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
  static const int _endOfChain = 0xFFFFFFFE;
  static const int _freeSect = 0xFFFFFFFF;

  final Map<String, Uint8List> streams;

  const Ole2Reader._(this.streams);

  static bool isOle2(Uint8List bytes) {
    if (bytes.length < 512) return false;
    for (var i = 0; i < _magic.length; i++) {
      if (bytes[i] != _magic[i]) return false;
    }
    return true;
  }

  /// Attempts to parse an OLE2 container and extract its streams.
  /// Returns null if the bytes are not a valid OLE2 container.
  static Ole2Reader? tryParse(Uint8List bytes) {
    if (!isOle2(bytes)) return null;
    try {
      final bd = ByteData.sublistView(bytes);
      final sectorShift = bd.getUint16(30, Endian.little);
      final miniSectorShift = bd.getUint16(32, Endian.little);
      if (sectorShift < 7 || sectorShift > 16 || miniSectorShift < 4 || miniSectorShift > sectorShift) {
        return null;
      }
      final sectorSize = 1 << sectorShift;
      final miniSectorSize = 1 << miniSectorShift;
      final firstDirSector = bd.getUint32(48, Endian.little);
      final miniStreamCutoff = bd.getUint32(56, Endian.little);
      final firstMiniFatSector = bd.getUint32(60, Endian.little);
      final firstDifatSector = bd.getUint32(68, Endian.little);
      final numDifatSectors = bd.getUint32(72, Endian.little);

      // 1. Collect FAT sector indices from header DIFAT (109 entries) + extra DIFAT sectors
      final fatSectorIds = <int>[];
      for (var i = 0; i < 109; i++) {
        final sid = bd.getUint32(76 + i * 4, Endian.little);
        if (sid != _freeSect && sid != _endOfChain) fatSectorIds.add(sid);
      }
      var difatSid = firstDifatSector;
      var difatCount = 0;
      while (difatSid != _endOfChain &&
          difatSid != _freeSect &&
          difatCount < numDifatSectors &&
          difatCount < 1024) {
        final off = _sectorOffset(difatSid, sectorSize);
        if (off + sectorSize > bytes.length) break;
        final entriesPerSec = (sectorSize ~/ 4) - 1;
        for (var i = 0; i < entriesPerSec; i++) {
          final sid = bd.getUint32(off + i * 4, Endian.little);
          if (sid != _freeSect && sid != _endOfChain) fatSectorIds.add(sid);
        }
        difatSid = bd.getUint32(off + entriesPerSec * 4, Endian.little);
        difatCount++;
      }

      // 2. Build FAT table
      final fat = <int>[];
      final entriesPerFat = sectorSize ~/ 4;
      for (final sid in fatSectorIds) {
        final off = _sectorOffset(sid, sectorSize);
        if (off + sectorSize > bytes.length) break;
        for (var i = 0; i < entriesPerFat; i++) {
          fat.add(bd.getUint32(off + i * 4, Endian.little));
        }
      }

      Uint8List readChain(int startSector, int? exactLength) {
        final out = BytesBuilder(copy: false);
        var sid = startSector;
        final visited = <int>{};
        while (sid != _endOfChain &&
            sid != _freeSect &&
            sid >= 0 &&
            visited.add(sid)) {
          final off = _sectorOffset(sid, sectorSize);
          if (off < 0 || off >= bytes.length) break;
          final end = (off + sectorSize).clamp(0, bytes.length);
          out.add(bytes.sublist(off, end));
          if (exactLength != null && out.length >= exactLength) break;
          if (sid >= fat.length) break;
          sid = fat[sid];
        }
        final full = out.toBytes();
        if (exactLength != null && full.length > exactLength) {
          return Uint8List.sublistView(full, 0, exactLength);
        }
        return full;
      }

      // 3. Read directory entries
      final dirBytes = readChain(firstDirSector, null);
      final dirCount = dirBytes.length ~/ 128;
      final dirEntries = <_DirEntry>[];
      _DirEntry? rootEntry;

      for (var i = 0; i < dirCount; i++) {
        final base = i * 128;
        final ebd = ByteData.sublistView(dirBytes, base, base + 128);
        final nameLen = ebd.getUint16(64, Endian.little);
        final type = dirBytes[base + 66];
        if (type == 0 || nameLen < 2 || nameLen > 64) continue;
        final units = <int>[];
        for (var c = 0; c + 1 < nameLen - 2; c += 2) {
          units.add(ebd.getUint16(c, Endian.little));
        }
        final name = String.fromCharCodes(units);
        final startSector = ebd.getUint32(116, Endian.little);
        final size = ebd.getUint32(120, Endian.little);
        final entry = _DirEntry(name, type, startSector, size);
        if (type == 5) {
          rootEntry = entry;
        } else if (type == 2) {
          dirEntries.add(entry);
        }
      }

      // 4. Optional mini-stream & mini-FAT for small streams (< miniStreamCutoff)
      Uint8List? miniStream;
      final miniFat = <int>[];
      if (rootEntry != null &&
          rootEntry.startSector != _endOfChain &&
          rootEntry.startSector != _freeSect &&
          rootEntry.size > 0) {
        miniStream = readChain(rootEntry.startSector, rootEntry.size);
        if (firstMiniFatSector != _endOfChain && firstMiniFatSector != _freeSect) {
          final mfBytes = readChain(firstMiniFatSector, null);
          final mfBd = ByteData.sublistView(mfBytes);
          for (var i = 0; i + 4 <= mfBytes.length; i += 4) {
            miniFat.add(mfBd.getUint32(i, Endian.little));
          }
        }
      }

      Uint8List readMiniChain(int startSector, int exactLength) {
        if (miniStream == null) return Uint8List(0);
        final out = BytesBuilder(copy: false);
        var sid = startSector;
        final visited = <int>{};
        while (sid != _endOfChain &&
            sid != _freeSect &&
            sid >= 0 &&
            visited.add(sid)) {
          final off = sid * miniSectorSize;
          if (off >= miniStream.length) break;
          final end = (off + miniSectorSize).clamp(0, miniStream.length);
          out.add(miniStream.sublist(off, end));
          if (out.length >= exactLength) break;
          if (sid >= miniFat.length) break;
          sid = miniFat[sid];
        }
        final full = out.toBytes();
        if (full.length > exactLength) {
          return Uint8List.sublistView(full, 0, exactLength);
        }
        return full;
      }

      final streams = <String, Uint8List>{};
      for (final e in dirEntries) {
        if (e.size == 0) continue;
        final data = (e.size < miniStreamCutoff && miniStream != null)
            ? readMiniChain(e.startSector, e.size)
            : readChain(e.startSector, e.size);
        streams[e.name.toLowerCase()] = data;
      }
      return Ole2Reader._(streams);
    } catch (_) {
      return null;
    }
  }

  Uint8List? stream(String name) => streams[name.toLowerCase()];

  static int _sectorOffset(int sectorId, int sectorSize) =>
      (sectorId + 1) * sectorSize;
}

class _DirEntry {
  final String name;
  final int type;
  final int startSector;
  final int size;
  const _DirEntry(this.name, this.type, this.startSector, this.size);
}
