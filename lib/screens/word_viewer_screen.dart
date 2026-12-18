import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/document_models.dart';
import '../parsers/doc_parser.dart';
import '../parsers/docx_parser.dart';
import '../widgets/common_views.dart';
import '../widgets/doc_rich_text.dart';

WordDocument _parseWordInIsolate(Map<String, Object> args) {
  final bytes = args['bytes'] as Uint8List;
  final isDocx = args['isDocx'] as bool;
  return isDocx ? DocxParser.parse(bytes) : DocParser.parse(bytes);
}

class _OutlineItem {
  final int blockIndex;
  final int level;
  final String title;
  const _OutlineItem({
    required this.blockIndex,
    required this.level,
    required this.title,
  });
}

/// Mobile-first Word document viewer (`.docx` full rich parser, `.doc` legacy).
///
/// Features:
/// - Background Isolate parsing (zero UI jank on large files)
/// - Virtualized `ListView.builder` wrapped in `SelectionArea` (copyable text)
/// - Mobile-adaptive typography with font scale, line height, and Light/Sepia/Dark themes
/// - Embedded images with fullscreen pinch-to-zoom lightbox
/// - Auto-generated Heading Outline drawer & in-document keyword search
class WordViewerScreen extends StatefulWidget {
  final String filePath;
  final String fileName;
  final DocKind kind;

  const WordViewerScreen({
    super.key,
    required this.filePath,
    required this.fileName,
    required this.kind,
  });

  @override
  State<WordViewerScreen> createState() => _WordViewerScreenState();
}

class _WordViewerScreenState extends State<WordViewerScreen> {
  WordDocument? _doc;
  Object? _error;
  bool _loading = true;

  // Mobile reading controls
  double _fontScale = 1.0;
  double _lineHeight = 1.6;
  ReadingThemeMode _themeMode = ReadingThemeMode.light;

  // Outline & search
  List<_OutlineItem> _outline = const [];
  bool _showSearch = false;
  final TextEditingController _searchController = TextEditingController();
  List<int> _matchBlockIndices = const [];
  int _activeMatchCursor = 0;

  // Block keys for accurate scroll-to-section / scroll-to-match
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final bytes = await File(widget.filePath).readAsBytes();
      final isDocx = widget.kind == DocKind.docx;
      final doc = await compute(
        _parseWordInIsolate,
        <String, Object>{'bytes': bytes, 'isDocx': isDocx},
      );
      final outline = <_OutlineItem>[];
      for (var i = 0; i < doc.blocks.length; i++) {
        final b = doc.blocks[i];
        if (b is ParagraphBlock &&
            b.paragraph.headingLevel > 0 &&
            b.paragraph.plainText.trim().isNotEmpty) {
          outline.add(
            _OutlineItem(
              blockIndex: i,
              level: b.paragraph.headingLevel,
              title: b.paragraph.plainText.trim(),
            ),
          );
        }
      }
      if (!mounted) return;
      setState(() {
        _doc = doc;
        _outline = outline;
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

  void _updateSearch(String query) {
    final doc = _doc;
    final q = query.trim().toLowerCase();
    if (doc == null || q.isEmpty) {
      setState(() {
        _matchBlockIndices = const [];
        _activeMatchCursor = 0;
      });
      return;
    }
    final matches = <int>[];
    for (var i = 0; i < doc.blocks.length; i++) {
      final b = doc.blocks[i];
      if (b is ParagraphBlock) {
        if (b.paragraph.plainText.toLowerCase().contains(q)) matches.add(i);
      } else if (b is TableBlock) {
        final hit = b.table.rows.any(
          (row) => row.any(
            (cell) => cell.any((p) => p.plainText.toLowerCase().contains(q)),
          ),
        );
        if (hit) matches.add(i);
      }
    }
    setState(() {
      _matchBlockIndices = matches;
      _activeMatchCursor = 0;
    });
    if (matches.isNotEmpty) {
      _scrollToBlockIndex(matches.first);
    }
  }

  void _stepMatch(int delta) {
    if (_matchBlockIndices.isEmpty) return;
    final next =
        (_activeMatchCursor + delta + _matchBlockIndices.length) %
        _matchBlockIndices.length;
    setState(() => _activeMatchCursor = next);
    _scrollToBlockIndex(_matchBlockIndices[next]);
  }

  void _scrollToBlockIndex(int blockIndex) {
    final doc = _doc;
    if (doc == null || doc.blocks.isEmpty || !_scrollController.hasClients) return;
    final ratio = (blockIndex / doc.blocks.length).clamp(0.0, 1.0);
    final maxScroll = _scrollController.position.maxScrollExtent;
    _scrollController.animateTo(
      ratio * maxScroll,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  void _openReadingSettings() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            void update(VoidCallback fn) {
              setState(fn);
              setSheetState(() {});
            }

            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Text(
                          '阅读排版设置',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () => update(() {
                            _fontScale = 1.0;
                            _lineHeight = 1.6;
                            _themeMode = ReadingThemeMode.light;
                          }),
                          child: const Text('恢复默认'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Text('字号缩放', style: TextStyle(fontSize: 14)),
                        const SizedBox(width: 12),
                        IconButton.outlined(
                          icon: const Icon(Icons.remove, size: 18),
                          onPressed: _fontScale <= 0.85
                              ? null
                              : () => update(
                                  () => _fontScale = (_fontScale - 0.1).clamp(0.8, 1.7),
                                ),
                        ),
                        Expanded(
                          child: Slider(
                            value: _fontScale,
                            min: 0.8,
                            max: 1.7,
                            divisions: 9,
                            label: '${(_fontScale * 100).round()}%',
                            onChanged: (v) => update(() => _fontScale = v),
                          ),
                        ),
                        IconButton.outlined(
                          icon: const Icon(Icons.add, size: 18),
                          onPressed: _fontScale >= 1.65
                              ? null
                              : () => update(
                                  () => _fontScale = (_fontScale + 0.1).clamp(0.8, 1.7),
                                ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Text('行间距', style: TextStyle(fontSize: 14)),
                        const SizedBox(width: 16),
                        Expanded(
                          child: SegmentedButton<double>(
                            segments: const [
                              ButtonSegment(value: 1.38, label: Text('紧凑')),
                              ButtonSegment(value: 1.6, label: Text('舒适')),
                              ButtonSegment(value: 1.85, label: Text('宽松')),
                            ],
                            selected: {_lineHeight},
                            onSelectionChanged: (s) =>
                                update(() => _lineHeight = s.first),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        const Text('纸张主题', style: TextStyle(fontSize: 14)),
                        const SizedBox(width: 12),
                        Expanded(
                          child: SegmentedButton<ReadingThemeMode>(
                            segments: const [
                              ButtonSegment(
                                value: ReadingThemeMode.light,
                                label: Text('亮白'),
                              ),
                              ButtonSegment(
                                value: ReadingThemeMode.sepia,
                                label: Text('护眼'),
                              ),
                              ButtonSegment(
                                value: ReadingThemeMode.dark,
                                label: Text('夜间'),
                              ),
                            ],
                            selected: {_themeMode},
                            onSelectionChanged: (s) =>
                                update(() => _themeMode = s.first),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ReadingPalette.of(_themeMode);
    return Scaffold(
      backgroundColor: palette.scaffoldBg,
      endDrawer: _outline.isEmpty ? null : _buildOutlineDrawer(palette),
      appBar: AppBar(
        backgroundColor: palette.pageBg,
        foregroundColor: palette.textPrimary,
        title: _showSearch
            ? TextField(
                controller: _searchController,
                autofocus: true,
                style: TextStyle(color: palette.textPrimary, fontSize: 15),
                decoration: InputDecoration(
                  hintText: '搜索文档内容…',
                  hintStyle: TextStyle(color: palette.textSecondary),
                  border: InputBorder.none,
                ),
                onChanged: _updateSearch,
              )
            : Text(widget.fileName, overflow: TextOverflow.ellipsis),
        actions: [
          if (_showSearch) ...[
            if (_matchBlockIndices.isNotEmpty)
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    '${_activeMatchCursor + 1}/${_matchBlockIndices.length}',
                    style: TextStyle(fontSize: 12, color: palette.textSecondary),
                  ),
                ),
              ),
            IconButton(
              icon: const Icon(Icons.keyboard_arrow_up_rounded),
              tooltip: '上一处',
              onPressed: _matchBlockIndices.isEmpty ? null : () => _stepMatch(-1),
            ),
            IconButton(
              icon: const Icon(Icons.keyboard_arrow_down_rounded),
              tooltip: '下一处',
              onPressed: _matchBlockIndices.isEmpty ? null : () => _stepMatch(1),
            ),
            IconButton(
              icon: const Icon(Icons.close_rounded),
              onPressed: () {
                _searchController.clear();
                setState(() {
                  _showSearch = false;
                  _matchBlockIndices = const [];
                });
              },
            ),
          ] else if (_doc != null) ...[
            IconButton(
              icon: const Icon(Icons.search_rounded),
              tooltip: '搜索文本',
              onPressed: () => setState(() => _showSearch = true),
            ),
            IconButton(
              icon: const Icon(Icons.text_fields_rounded),
              tooltip: '排版与主题设置',
              onPressed: _openReadingSettings,
            ),
            if (_outline.isNotEmpty)
              Builder(
                builder: (btnCtx) => IconButton(
                  icon: const Icon(Icons.toc_rounded),
                  tooltip: '文档大纲目录',
                  onPressed: () => Scaffold.of(btnCtx).openEndDrawer(),
                ),
              ),
          ],
        ],
      ),
      body: _buildBody(palette),
    );
  }

  Widget _buildOutlineDrawer(ReadingPalette palette) {
    return Drawer(
      backgroundColor: palette.pageBg,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Text(
                '文档目录 (${_outline.length})',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
            ),
            Divider(height: 1, color: palette.divider),
            Expanded(
              child: ListView.builder(
                itemCount: _outline.length,
                itemBuilder: (context, i) {
                  final item = _outline[i];
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.only(
                      left: 16.0 + (item.level - 1) * 14.0,
                      right: 16,
                    ),
                    title: Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: item.level == 1 ? 14.5 : 13.5,
                        fontWeight:
                            item.level <= 2 ? FontWeight.w600 : FontWeight.normal,
                        color: palette.textPrimary,
                      ),
                    ),
                    onTap: () {
                      Navigator.of(context).pop();
                      _scrollToBlockIndex(item.blockIndex);
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(ReadingPalette palette) {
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

    final doc = _doc!;
    final query = _showSearch ? _searchController.text : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        final isWide = maxW > 680;
        final horizontalInset = isWide
            ? (maxW - 680) / 2
            : 0.0;
        final contentPadH = maxW < 380 ? 14.0 : (isWide ? 36.0 : 18.0);

        return SelectionArea(
          child: Scrollbar(
            controller: _scrollController,
            child: ListView.builder(
              controller: _scrollController,
              padding: EdgeInsets.symmetric(
                horizontal: horizontalInset,
                vertical: isWide ? 16 : 0,
              ),
              itemCount: doc.blocks.length + (doc.warning != null ? 1 : 0) + 1,
              itemBuilder: (context, index) {
                var blockIdx = index;
                if (doc.warning != null) {
                  if (index == 0) {
                    return CompatibilityWarningBanner(message: doc.warning!);
                  }
                  blockIdx = index - 1;
                }
                if (blockIdx >= doc.blocks.length) {
                  return Container(
                    color: palette.pageBg,
                    height: 56,
                  );
                }

                final block = doc.blocks[blockIdx];
                Widget child;
                if (block is ParagraphBlock) {
                  child = DocParagraphView(
                    paragraph: block.paragraph,
                    fontScale: _fontScale,
                    lineHeight: _lineHeight,
                    palette: palette,
                    searchQuery: query,
                  );
                } else if (block is TableBlock) {
                  child = DocTableView(
                    table: block.table,
                    fontScale: _fontScale,
                    palette: palette,
                    searchQuery: query,
                  );
                } else if (block is ImageBlock) {
                  child = DocImageView(block: block, palette: palette);
                } else if (block is DividerBlock) {
                  child = Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Row(
                      children: [
                        Expanded(child: Divider(color: palette.divider)),
                        if (block.isPageBreak) ...[
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: Text(
                              '分页符',
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.textSecondary,
                              ),
                            ),
                          ),
                          Expanded(child: Divider(color: palette.divider)),
                        ],
                      ],
                    ),
                  );
                } else {
                  child = const SizedBox.shrink();
                }

                final isFirstBlock = blockIdx == 0;
                return Container(
                  color: palette.pageBg,
                  padding: EdgeInsets.fromLTRB(
                    contentPadH,
                    isFirstBlock ? 16 : 0,
                    contentPadH,
                    0,
                  ),
                  child: child,
                );
              },
            ),
          ),
        );
      },
    );
  }
}
