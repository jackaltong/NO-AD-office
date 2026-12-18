import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/document_models.dart';
import '../parsers/ppt_parser.dart';
import '../parsers/pptx_parser.dart';
import '../utils/file_format_utils.dart';
import '../widgets/common_views.dart';
import '../widgets/doc_rich_text.dart';

Presentation _parsePptInIsolate(Map<String, Object> args) {
  final bytes = args['bytes'] as Uint8List;
  final isPptx = args['isPptx'] as bool;
  return isPptx ? PptxParser.parse(bytes) : PptParser.parse(bytes);
}

/// Mobile-optimized PowerPoint viewer (`.pptx` full layout + `.ppt` legacy).
///
/// Dual-mode mobile experience:
/// 1. **原版画布模式**: Proportional logical canvas (`960 x H`) with exact
///    `<a:xfrm>` positioning for text boxes, images, tables, and slide
///    backgrounds, wrapped in `FittedBox` + `InteractiveViewer` (pinch & zoom),
///    plus one-tap landscape fullscreen presentation mode.
/// 2. **手机阅读模式**: Portrait-friendly continuous reflowed cards with
///    comfortable mobile typography, full-width zoomable images, tables, and
///    speaker notes.
class PptViewerScreen extends StatefulWidget {
  final String filePath;
  final String fileName;
  final DocKind kind;

  const PptViewerScreen({
    super.key,
    required this.filePath,
    required this.fileName,
    required this.kind,
  });

  @override
  State<PptViewerScreen> createState() => _PptViewerScreenState();
}

class _PptViewerScreenState extends State<PptViewerScreen> {
  Presentation? _presentation;
  Object? _error;
  bool _loading = true;
  final PageController _pageController = PageController();
  int _currentPage = 0;

  // Toggle between proportional slide canvas and portrait mobile reading view.
  bool _readingMode = false;
  bool _landscapeFullscreen = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    if (_landscapeFullscreen) {
      _restorePortraitAndUi();
    }
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final bytes = await File(widget.filePath).readAsBytes();
      final isPptx = widget.kind == DocKind.pptx;
      final pres = await compute(
        _parsePptInIsolate,
        <String, Object>{'bytes': bytes, 'isPptx': isPptx},
      );
      if (!mounted) return;
      // Legacy `.ppt` lacks shape coordinates, so default directly to clean reading mode.
      final hasAnyBounds = pres.slides.any(
        (s) =>
            s.textBoxes.any((b) => b.bounds != null) ||
            s.images.any((im) => im.bounds != null),
      );
      setState(() {
        _presentation = pres;
        _readingMode = !hasAnyBounds;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _enterLandscapeFullscreen() async {
    setState(() {
      _readingMode = false;
      _landscapeFullscreen = true;
    });
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  Future<void> _restorePortraitAndUi() async {
    await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  Future<void> _exitLandscapeFullscreen() async {
    await _restorePortraitAndUi();
    if (mounted) {
      setState(() => _landscapeFullscreen = false);
    }
  }

  void _showSpeakerNotes(String notes) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '第 ${_currentPage + 1} 页 · 演讲者备注',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              Flexible(
                child: SingleChildScrollView(
                  child: SelectableText(
                    notes,
                    style: const TextStyle(fontSize: 14.5, height: 1.6),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pres = _presentation;
    if (_landscapeFullscreen && pres != null) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _exitLandscapeFullscreen();
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            children: [
              PageView.builder(
                controller: _pageController,
                itemCount: pres.slides.length,
                onPageChanged: (i) => setState(() => _currentPage = i),
                itemBuilder: (context, index) => _ProportionalSlideCanvas(
                  slide: pres.slides[index],
                  aspectRatio: pres.aspectRatio,
                  fullscreen: true,
                ),
              ),
              Positioned(
                top: 12,
                left: 16,
                child: SafeArea(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: IconButton(
                      icon: const Icon(Icons.fullscreen_exit_rounded,
                          color: Colors.white),
                      tooltip: '退出横屏演示',
                      onPressed: _exitLandscapeFullscreen,
                    ),
                  ),
                ),
              ),
              Positioned(
                bottom: 12,
                right: 16,
                child: SafeArea(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      '${_currentPage + 1} / ${pres.slides.length}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final currentNotes = (pres != null && _currentPage < pres.slides.length)
        ? pres.slides[_currentPage].notes
        : null;

    return Scaffold(
      backgroundColor: const Color(0xFFF2F4F7),
      appBar: AppBar(
        title: Text(widget.fileName, overflow: TextOverflow.ellipsis),
        actions: pres == null
            ? null
            : [
                TextButton.icon(
                  onPressed: () =>
                      setState(() => _readingMode = !_readingMode),
                  icon: Icon(
                    _readingMode
                        ? Icons.slideshow_rounded
                        : Icons.article_outlined,
                    size: 18,
                  ),
                  label: Text(
                    _readingMode ? '画布' : '阅读',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                if (!_readingMode)
                  IconButton(
                    icon: const Icon(Icons.screen_rotation_rounded),
                    tooltip: '横屏全屏演示',
                    onPressed: _enterLandscapeFullscreen,
                  ),
                if (pres.slides.length > 1 && !_readingMode)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Center(
                      child: Text(
                        '${_currentPage + 1}/${pres.slides.length}',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
      ),
      body: _buildBody(currentNotes),
    );
  }

  Widget _buildBody(String? currentNotes) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return DocumentErrorView(
        error: _error!,
        onRetry: () {
          setState(() {
            _loading = true;
            _error = null;
          });
          _load();
        },
      );
    }

    final pres = _presentation!;
    if (_readingMode) {
      return _MobileReadingModeView(presentation: pres);
    }

    return Column(
      children: [
        if (pres.warning != null)
          CompatibilityWarningBanner(message: pres.warning!),
        Expanded(
          child: PageView.builder(
            controller: _pageController,
            itemCount: pres.slides.length,
            onPageChanged: (i) => setState(() => _currentPage = i),
            itemBuilder: (context, index) => _ProportionalSlideCanvas(
              slide: pres.slides[index],
              aspectRatio: pres.aspectRatio,
            ),
          ),
        ),
        if (currentNotes != null && currentNotes.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: ActionChip(
              avatar: const Icon(Icons.notes_rounded, size: 16),
              label: const Text('查看本页演讲者备注', style: TextStyle(fontSize: 12.5)),
              onPressed: () => _showSpeakerNotes(currentNotes),
            ),
          ),
        if (pres.slides.length > 1)
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: SizedBox(
                height: 44,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: pres.slides.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (context, index) {
                    final selected = index == _currentPage;
                    final primary = Theme.of(context).colorScheme.primary;
                    return GestureDetector(
                      onTap: () => _pageController.animateToPage(
                        index,
                        duration: const Duration(milliseconds: 240),
                        curve: Curves.easeOutCubic,
                      ),
                      child: Container(
                        width: 44,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: selected ? primary : Colors.grey.shade300,
                            width: selected ? 2 : 1,
                          ),
                          borderRadius: BorderRadius.circular(8),
                          color: selected
                              ? primary.withValues(alpha: 0.1)
                              : Colors.white,
                        ),
                        child: Text(
                          '${index + 1}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.normal,
                            color: selected ? primary : Colors.grey.shade700,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Renders a single slide onto a 960px-wide logical canvas preserving exact
/// `<a:xfrm>` bounds, then scales it cleanly into the mobile screen via
/// `FittedBox` + `InteractiveViewer` (pinch-to-zoom).
class _ProportionalSlideCanvas extends StatelessWidget {
  final Slide slide;
  final double aspectRatio;
  final bool fullscreen;

  const _ProportionalSlideCanvas({
    required this.slide,
    required this.aspectRatio,
    this.fullscreen = false,
  });

  @override
  Widget build(BuildContext context) {
    final safeRatio = aspectRatio <= 0.2 ? (16 / 9) : aspectRatio;
    const logicalW = 960.0;
    final logicalH = logicalW / safeRatio;

    final bgColor = FileFormatUtils.parseHexColor(slide.backgroundColorHex) ??
        Colors.white;
    final isDarkBg = bgColor.computeLuminance() < 0.4;
    final canvasPalette = isDarkBg
        ? ReadingPalette.of(ReadingThemeMode.dark).copyWithBg(bgColor)
        : ReadingPalette.of(ReadingThemeMode.light).copyWithBg(bgColor);

    final hasPositionedContent =
        slide.textBoxes.any((b) => b.bounds != null && b.bounds!.isValid) ||
            slide.images.any((i) => i.bounds != null && i.bounds!.isValid) ||
            slide.tables.any((t) => t.bounds != null && t.bounds!.isValid);

    final logicalCanvas = Container(
      width: logicalW,
      height: logicalH,
      clipBehavior: Clip.hardEdge,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(fullscreen ? 0 : 8),
        boxShadow: fullscreen
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.14),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (slide.backgroundImageBytes != null)
            Image.memory(
              slide.backgroundImageBytes!,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          if (slide.isEmpty)
            Center(
              child: Text(
                '(此幻灯片没有可提取的内容)',
                style: TextStyle(fontSize: 22, color: canvasPalette.textSecondary),
              ),
            )
          else if (hasPositionedContent)
            ..._buildPositionedLayers(logicalW, logicalH, bgColor, canvasPalette)
          else
            Padding(
              padding: const EdgeInsets.all(48),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final box in slide.textBoxes) ...[
                      for (final p in box.paragraphs)
                        DocParagraphView(
                          paragraph: p,
                          baseFontSize: box.isTitle ? 32 : 20,
                          lineHeight: 1.35,
                          palette: canvasPalette,
                          preserveExactCanvasSize: true,
                          canvasBackgroundColor: bgColor,
                        ),
                      const SizedBox(height: 16),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );

    return InteractiveViewer(
      minScale: 1.0,
      maxScale: 4.0,
      child: Padding(
        padding: EdgeInsets.all(fullscreen ? 0 : 12),
        child: Center(
          child: FittedBox(
            fit: BoxFit.contain,
            child: logicalCanvas,
          ),
        ),
      ),
    );
  }

  List<Widget> _buildPositionedLayers(
    double logicalW,
    double logicalH,
    Color slideBg,
    ReadingPalette palette,
  ) {
    final layers = <Widget>[];

    // 1. Embedded images (placed below text so background graphics don't cover text)
    for (final img in slide.images) {
      final b = img.bounds;
      if (b == null || !b.isValid) continue;
      layers.add(
        Positioned(
          left: b.left * logicalW,
          top: b.top * logicalH,
          width: b.width * logicalW,
          height: b.height * logicalH,
          child: Image.memory(
            img.bytes,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
        ),
      );
    }

    // 2. Positioned tables
    for (final tbl in slide.tables) {
      final b = tbl.bounds;
      if (b == null || !b.isValid) continue;
      layers.add(
        Positioned(
          left: b.left * logicalW,
          top: b.top * logicalH,
          width: b.width * logicalW,
          height: b.height * logicalH,
          child: SingleChildScrollView(
            child: DocTableView(
              table: tbl.table,
              palette: palette,
            ),
          ),
        ),
      );
    }

    // 3. Positioned text boxes
    for (final box in slide.textBoxes) {
      final b = box.bounds;
      final boxFill = FileFormatUtils.parseHexColor(box.fillColorHex);
      final boxBorder = FileFormatUtils.parseHexColor(box.borderColorHex);
      final effectiveBg = boxFill ?? slideBg;
      final boxPalette = effectiveBg.computeLuminance() < 0.4
          ? ReadingPalette.of(ReadingThemeMode.dark).copyWithBg(effectiveBg)
          : ReadingPalette.of(ReadingThemeMode.light).copyWithBg(effectiveBg);

      final content = Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: boxFill,
          border: boxBorder != null ? Border.all(color: boxBorder, width: 1.5) : null,
          borderRadius: BorderRadius.circular(4),
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final p in box.paragraphs)
                DocParagraphView(
                  paragraph: p,
                  baseFontSize: box.isTitle ? 32 : 20,
                  lineHeight: 1.3,
                  palette: boxPalette,
                  preserveExactCanvasSize: true,
                  canvasBackgroundColor: effectiveBg,
                ),
            ],
          ),
        ),
      );

      if (b != null && b.isValid) {
        layers.add(
          Positioned(
            left: b.left * logicalW,
            top: b.top * logicalH,
            width: b.width * logicalW,
            height: b.height * logicalH,
            child: content,
          ),
        );
      } else {
        layers.add(
          Positioned(
            left: 40,
            top: 40,
            right: 40,
            child: content,
          ),
        );
      }
    }

    return layers;
  }
}

/// Portrait-first continuous vertical reading mode: reflows each slide into
/// a clean mobile card with readable font sizes, zoomable images, tables, and
/// speaker notes.
class _MobileReadingModeView extends StatelessWidget {
  final Presentation presentation;

  const _MobileReadingModeView({required this.presentation});

  @override
  Widget build(BuildContext context) {
    final palette = ReadingPalette.of(ReadingThemeMode.light);
    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 32),
        itemCount:
            presentation.slides.length + (presentation.warning != null ? 1 : 0),
        itemBuilder: (context, idx) {
          var slideIdx = idx;
          if (presentation.warning != null) {
            if (idx == 0) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: CompatibilityWarningBanner(
                  message: presentation.warning!,
                ),
              );
            }
            slideIdx = idx - 1;
          }
          final slide = presentation.slides[slideIdx];
          final primary = Theme.of(context).colorScheme.primary;

          return Card(
            elevation: 0,
            margin: const EdgeInsets.only(bottom: 12),
            color: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: Colors.grey.shade200),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: primary.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '第 ${slide.index} / ${presentation.slides.length} 页',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (slide.isEmpty)
                    const Text(
                      '(此幻灯片没有可提取的内容)',
                      style: TextStyle(color: Colors.grey),
                    ),
                  for (final box in slide.textBoxes) ...[
                    for (final p in box.paragraphs)
                      DocParagraphView(
                        paragraph: p,
                        baseFontSize: box.isTitle ? 18.5 : 15,
                        lineHeight: 1.55,
                        palette: palette,
                      ),
                    const SizedBox(height: 6),
                  ],
                  for (final img in slide.images)
                    DocImageView(
                      block: ImageBlock(
                        bytes: img.bytes,
                        altText: img.altText ?? '第 ${slide.index} 页图片',
                      ),
                      palette: palette,
                    ),
                  for (final tbl in slide.tables)
                    DocTableView(table: tbl.table, palette: palette),
                  if (slide.notes != null && slide.notes!.trim().isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF7F8FA),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.grey.shade200),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '演讲者备注',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.grey.shade700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            slide.notes!,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.45,
                              color: Colors.grey.shade800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

extension _PaletteCopy on ReadingPalette {
  ReadingPalette copyWithBg(Color bg) => ReadingPalette(
        scaffoldBg: scaffoldBg,
        pageBg: bg,
        textPrimary: textPrimary,
        textSecondary: textSecondary,
        divider: divider,
        tableHeaderBg: tableHeaderBg,
        tableZebraBg: tableZebraBg,
        quoteBg: quoteBg,
        searchHighlightBg: searchHighlightBg,
      );
}
