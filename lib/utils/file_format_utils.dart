import 'package:flutter/material.dart';

import '../models/document_models.dart';

/// Shared formatting helpers and document visual metadata used across the
/// home screen, device file browser, and document viewers.
class FileFormatUtils {
  static String formatSize(int? bytes) {
    if (bytes == null || bytes < 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  static String formatRelativeTime(int millis) {
    final dt = DateTime.fromMillisecondsSinceEpoch(millis);
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    if (diff.inDays < 7) return '${diff.inDays} 天前';
    return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
  }

  static String shortenDevicePath(String path) {
    const marker = '/storage/emulated/0/';
    return path.startsWith(marker) ? path.substring(marker.length) : path;
  }

  static IconData iconForKind(DocKind kind) {
    switch (kind) {
      case DocKind.pdf:
        return Icons.picture_as_pdf_rounded;
      case DocKind.docx:
      case DocKind.doc:
        return Icons.description_rounded;
      case DocKind.xlsx:
      case DocKind.xls:
        return Icons.grid_on_rounded;
      case DocKind.csv:
        return Icons.table_chart_rounded;
      case DocKind.pptx:
      case DocKind.ppt:
        return Icons.slideshow_rounded;
      case DocKind.cad:
        return Icons.architecture_rounded;
      case DocKind.unknown:
        return Icons.insert_drive_file_rounded;
    }
  }

  static Color colorForKind(DocKind kind) {
    switch (kind) {
      case DocKind.pdf:
        return const Color(0xFFE5484D);
      case DocKind.docx:
      case DocKind.doc:
        return const Color(0xFF2F6FE4);
      case DocKind.xlsx:
      case DocKind.xls:
      case DocKind.csv:
        return const Color(0xFF1AA463);
      case DocKind.pptx:
      case DocKind.ppt:
        return const Color(0xFFE8792C);
      case DocKind.cad:
        return const Color(0xFF536DFE);
      case DocKind.unknown:
        return Colors.grey;
    }
  }

  /// Parses an optional RGB/ARGB hex string (`#RRGGBB`, `RRGGBB`, `AARRGGBB`).
  static Color? parseHexColor(String? hex) {
    if (hex == null || hex.isEmpty) return null;
    var h = hex.trim().replaceAll('#', '');
    if (h.length == 6) h = 'FF$h';
    if (h.length != 8) return null;
    final value = int.tryParse(h, radix: 16);
    if (value == null) return null;
    return Color(value);
  }

  /// Ensures readable contrast between [foreground] and [background].
  /// Prevents invisible "white text on white background" when a slide or
  /// document inherits a dark theme background we couldn't render.
  static Color ensureReadableColor(Color foreground, Color background) {
    final fgLum = foreground.computeLuminance();
    final bgLum = background.computeLuminance();
    final lighter = fgLum > bgLum ? fgLum : bgLum;
    final darker = fgLum > bgLum ? bgLum : fgLum;
    final contrastRatio = (lighter + 0.05) / (darker + 0.05);
    if (contrastRatio >= 2.6) return foreground;
    return bgLum > 0.5 ? const Color(0xFF1F2329) : const Color(0xFFF2F4F7);
  }
}

/// Shared icon badge for any [DocKind], eliminating duplicate badge widgets.
class DocKindBadge extends StatelessWidget {
  final DocKind kind;
  final double size;

  const DocKindBadge({super.key, required this.kind, this.size = 42});

  @override
  Widget build(BuildContext context) {
    final color = FileFormatUtils.colorForKind(kind);
    final icon = FileFormatUtils.iconForKind(kind);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, color: color, size: size * 0.52),
    );
  }
}
