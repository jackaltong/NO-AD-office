import 'dart:io';

import 'package:flutter/material.dart';
import 'package:pdfx/pdfx.dart';

import '../widgets/common_views.dart';

/// Mobile-optimized PDF viewer backed by Android's native `PdfRenderer` via
/// `pdfx` (zero heavy libpdfium.so APK bloat).
///
/// Features:
/// - Tap-to-toggle immersive fullscreen chrome for maximum phone reading area
/// - Bottom page scrubber slider for rapid navigation in long documents
/// - Tap page counter to jump directly to any page number
/// - Vertical continuous scroll vs horizontal page swipe toggle
class PdfViewerScreen extends StatefulWidget {
  final String filePath;
  final String fileName;

  const PdfViewerScreen({
    super.key,
    required this.filePath,
    required this.fileName,
  });

  @override
  State<PdfViewerScreen> createState() => _PdfViewerScreenState();
}

class _PdfViewerScreenState extends State<PdfViewerScreen> {
  late PdfControllerPinch _controller;
  Object? _error;
  int _currentPage = 1;
  int _totalPages = 0;
  bool _chromeVisible = true;
  Axis _scrollDirection = Axis.vertical;

  @override
  void initState() {
    super.initState();
    _initController();
  }

  void _initController({int initialPage = 1}) {
    _controller = PdfControllerPinch(
      initialPage: initialPage,
      document: _openPdfReliably(widget.filePath).catchError((Object e) {
        if (mounted) setState(() => _error = e);
        throw e;
      }),
    );
  }

  /// Opens a PDF resiliently:
  /// 1. Tries `PdfDocument.openFile(path)` directly (zero extra copy).
  /// 2. If Android's `ParcelFileDescriptor.open` throws a transient
  ///    `FileNotFoundException` (e.g. FUSE flush lag, symlink/mount quirk, or
  ///    external storage descriptor restriction), retries briefly and falls
  ///    back to reading the bytes into `PdfDocument.openData(...)`.
  static Future<PdfDocument> _openPdfReliably(String filePath) async {
    try {
      return await PdfDocument.openFile(filePath);
    } catch (firstError) {
      // Brief wait in case storage/FUSE metadata is still settling.
      await Future<void>.delayed(const Duration(milliseconds: 120));
      final file = File(filePath);
      if (await file.exists()) {
        try {
          return await PdfDocument.openFile(filePath);
        } catch (_) {
          // Final fallback: read bytes directly and hand to pdfx's cache-backed
          // openData(), bypassing ParcelFileDescriptor quirks on external paths.
          final bytes = await file.readAsBytes();
          if (bytes.isNotEmpty) {
            return await PdfDocument.openData(bytes);
          }
        }
      }
      throw firstError;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toggleScrollDirection() {
    final page = _currentPage;
    setState(() {
      _scrollDirection =
          _scrollDirection == Axis.vertical ? Axis.horizontal : Axis.vertical;
    });
    // Ensure page stays anchored after layout rebuild
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _totalPages > 0) {
        _controller.jumpToPage(page);
      }
    });
  }

  Future<void> _showJumpToPageDialog() async {
    if (_totalPages <= 1) return;
    final ctrl = TextEditingController(text: '$_currentPage');
    final target = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('跳转到指定页'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: InputDecoration(
            hintText: '输入页码 (1 - $_totalPages)',
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (v) {
            final parsed = int.tryParse(v.trim());
            Navigator.of(ctx).pop(parsed);
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(int.tryParse(ctrl.text.trim())),
            child: const Text('跳转'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (target != null && mounted) {
      final clamped = target.clamp(1, _totalPages);
      _controller.jumpToPage(clamped);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFE9ECF0),
      appBar: _chromeVisible
          ? AppBar(
              title: Text(widget.fileName, overflow: TextOverflow.ellipsis),
              actions: [
                if (_totalPages > 0)
                  IconButton(
                    icon: Icon(
                      _scrollDirection == Axis.vertical
                          ? Icons.swap_horiz_rounded
                          : Icons.swap_vert_rounded,
                    ),
                    tooltip: _scrollDirection == Axis.vertical
                        ? '切换横向翻页'
                        : '切换纵向连续滚动',
                    onPressed: _toggleScrollDirection,
                  ),
                if (_totalPages > 0)
                  InkWell(
                    onTap: _showJumpToPageDialog,
                    borderRadius: BorderRadius.circular(16),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Center(
                        child: Text(
                          '$_currentPage / $_totalPages',
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            )
          : null,
      body: _error != null
          ? DocumentErrorView(
              error: _error!,
              title: '无法打开该 PDF 文件',
              onRetry: () {
                _controller.dispose();
                setState(() {
                  _error = null;
                  _initController();
                });
              },
            )
          : Stack(
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: () => setState(() => _chromeVisible = !_chromeVisible),
                  child: PdfViewPinch(
                    controller: _controller,
                    scrollDirection: _scrollDirection,
                    padding: 8,
                    onDocumentLoaded: (doc) {
                      if (!mounted) return;
                      setState(() => _totalPages = doc.pagesCount);
                    },
                    onPageChanged: (page) {
                      if (!mounted) return;
                      setState(() => _currentPage = page);
                    },
                    builders: PdfViewPinchBuilders<DefaultBuilderOptions>(
                      options: const DefaultBuilderOptions(),
                      documentLoaderBuilder: (_) =>
                          const Center(child: CircularProgressIndicator()),
                      pageLoaderBuilder: (_) =>
                          const Center(child: CircularProgressIndicator()),
                      errorBuilder: (_, error) => DocumentErrorView(
                        error: error,
                        title: 'PDF 页面渲染失败',
                      ),
                    ),
                  ),
                ),

                // Floating immersive page badge when chrome is hidden
                if (!_chromeVisible && _totalPages > 0)
                  Positioned(
                    right: 14,
                    bottom: 18,
                    child: SafeArea(
                      child: GestureDetector(
                        onTap: () => setState(() => _chromeVisible = true),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Text(
                            '$_currentPage / $_totalPages',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                // Bottom page scrubber for fast navigation across multi-page PDFs
                if (_chromeVisible && _totalPages > 1)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 12,
                    child: SafeArea(
                      child: Material(
                        elevation: 4,
                        color: Colors.white.withValues(alpha: 0.96),
                        borderRadius: BorderRadius.circular(24),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          child: Row(
                            children: [
                              Text(
                                '$_currentPage',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Expanded(
                                child: Slider(
                                  value: _currentPage
                                      .clamp(1, _totalPages)
                                      .toDouble(),
                                  min: 1,
                                  max: _totalPages.toDouble(),
                                  divisions: _totalPages - 1,
                                  label: '第 $_currentPage 页',
                                  onChanged: (val) {
                                    final target = val.round();
                                    if (target != _currentPage) {
                                      setState(() => _currentPage = target);
                                      _controller.jumpToPage(target);
                                    }
                                  },
                                ),
                              ),
                              Text(
                                '$_totalPages',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
