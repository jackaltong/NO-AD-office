import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/document_models.dart';
import '../parsers/csv_parser.dart';
import '../parsers/xls_parser.dart';
import '../parsers/xlsx_parser.dart';
import '../utils/file_format_utils.dart';
import '../widgets/common_views.dart';
import '../widgets/doc_rich_text.dart';

SpreadSheetDoc _parseSpreadsheetInIsolate(Map<String, Object> args) {
  final bytes = args['bytes'] as Uint8List;
  final kindIndex = args['kindIndex'] as int;
  final kind = DocKind.values[kindIndex];
  switch (kind) {
    case DocKind.xlsx:
      return XlsxParser.parse(bytes);
    case DocKind.xls:
      return XlsParser.parse(bytes);
    case DocKind.csv:
      return CsvParser.parse(bytes);
    default:
      throw const FormatException('不支持的表格格式');
  }
}

/// Mobile-optimized spreadsheet viewer for `.xlsx`, `.xls`, and `.csv`.
///
/// Key mobile upgrades:
/// - Background Isolate parsing (with native GB18030/GBK decoding for CSV)
/// - Virtualized 2D grid with true frozen header row + toggleable frozen first column
/// - Excel-style column letters (A, B, C...) and row numbers (1, 2, 3...)
/// - Smart screen-adaptive column sizing + zoom controls (75%–125%)
/// - Active cell preview / copy bar at top for reading long cell content
/// - One-tap Mobile Card View (竖屏卡片视图) for effortlessly browsing wide tables
/// - In-sheet search with match count and instant jump-to-row
class SheetViewerScreen extends StatefulWidget {
  final String filePath;
  final String fileName;
  final DocKind kind;

  const SheetViewerScreen({
    super.key,
    required this.filePath,
    required this.fileName,
    required this.kind,
  });

  @override
  State<SheetViewerScreen> createState() => _SheetViewerScreenState();
}

class _SheetViewerScreenState extends State<SheetViewerScreen> {
  SpreadSheetDoc? _doc;
  Object? _error;
  bool _loading = true;

  bool _cardMode = false;
  bool _freezeFirstCol = false;
  double _zoom = 1.0;
  bool _showSearch = false;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final bytes = await File(widget.filePath).readAsBytes();
      final SpreadSheetDoc doc;
      if (widget.kind == DocKind.csv) {
        // Uses native GB18030/GBK fallback on Android for Chinese CSV files.
        doc = await CsvParser.parseAsync(bytes);
      } else {
        final kindIndex = widget.kind.index;
        doc = await compute(
          _parseSpreadsheetInIsolate,
          <String, Object>{'bytes': bytes, 'kindIndex': kindIndex},
        );
      }
      if (!mounted) return;
      final defaultFreezeCol =
          doc.sheets.isNotEmpty && doc.sheets.first.frozenCols > 0;
      setState(() {
        _doc = doc;
        _freezeFirstCol = defaultFreezeCol;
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

  void _cycleZoom() {
    const levels = [0.75, 0.9, 1.0, 1.15, 1.3];
    final idx = levels.indexWhere((z) => (z - _zoom).abs() < 0.03);
    final next = levels[(idx + 1) % levels.length];
    setState(() => _zoom = next);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        appBar: AppBar(
          title: Text(widget.fileName, overflow: TextOverflow.ellipsis),
        ),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return Scaffold(
        appBar: AppBar(
          title: Text(widget.fileName, overflow: TextOverflow.ellipsis),
        ),
        body: DocumentErrorView(
          error: _error!,
          onRetry: () {
            setState(() {
              _loading = true;
              _error = null;
            });
            _load();
          },
        ),
      );
    }

    final doc = _doc!;
    return DefaultTabController(
      length: doc.sheets.length,
      child: Scaffold(
        backgroundColor: const Color(0xFFF5F6F8),
        appBar: AppBar(
          title: _showSearch
              ? TextField(
                  controller: _searchController,
                  autofocus: true,
                  decoration: const InputDecoration(
                    hintText: '搜索表格内容…',
                    border: InputBorder.none,
                  ),
                  onChanged: (v) => setState(() => _searchQuery = v.trim()),
                )
              : Text(widget.fileName, overflow: TextOverflow.ellipsis),
          actions: [
            if (_showSearch)
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  _searchController.clear();
                  setState(() {
                    _showSearch = false;
                    _searchQuery = '';
                  });
                },
              )
            else ...[
              IconButton(
                icon: const Icon(Icons.search_rounded),
                tooltip: '表内搜索',
                onPressed: () => setState(() => _showSearch = true),
              ),
              IconButton(
                icon: Icon(
                  _cardMode ? Icons.grid_on_rounded : Icons.view_agenda_outlined,
                ),
                tooltip: _cardMode ? '切换表格视图' : '切换手机卡片视图',
                onPressed: () => setState(() => _cardMode = !_cardMode),
              ),
              if (!_cardMode) ...[
                IconButton(
                  icon: Icon(
                    _freezeFirstCol
                        ? Icons.push_pin_rounded
                        : Icons.push_pin_outlined,
                    color: _freezeFirstCol
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  tooltip: _freezeFirstCol ? '取消冻结首列' : '冻结首列',
                  onPressed: () =>
                      setState(() => _freezeFirstCol = !_freezeFirstCol),
                ),
                TextButton(
                  onPressed: _cycleZoom,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  child: Text(
                    '${(_zoom * 100).round()}%',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ],
          bottom: doc.sheets.length > 1
              ? TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  tabs: [for (final s in doc.sheets) Tab(text: s.name)],
                )
              : null,
        ),
        body: Column(
          children: [
            if (doc.warning != null)
              CompatibilityWarningBanner(message: doc.warning!),
            Expanded(
              child: TabBarView(
                physics: _cardMode
                    ? null
                    : const NeverScrollableScrollPhysics(), // avoid conflicting with horizontal grid pan
                children: [
                  for (final s in doc.sheets)
                    _cardMode
                        ? _SheetCardView(
                            sheet: s,
                            searchQuery: _searchQuery,
                          )
                        : _VirtualizedSheetGrid(
                            sheet: s,
                            zoom: _zoom,
                            freezeFirstCol: _freezeFirstCol,
                            searchQuery: _searchQuery,
                          ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Converts 0-based column index into Excel letters: 0 -> A, 25 -> Z, 26 -> AA.
String _excelColumnLetter(int index) {
  var n = index + 1;
  final buf = StringBuffer();
  while (n > 0) {
    final rem = (n - 1) % 26;
    buf.writeCharCode(65 + rem);
    n = (n - 1) ~/ 26;
  }
  return buf.toString().split('').reversed.join();
}

/// True virtualized spreadsheet grid with frozen column-letter & first-row
/// header, optional frozen first column, synchronized scrollbars, merged cell
/// spans, and active cell content preview bar.
class _VirtualizedSheetGrid extends StatefulWidget {
  final SpreadSheetTab sheet;
  final double zoom;
  final bool freezeFirstCol;
  final String searchQuery;

  const _VirtualizedSheetGrid({
    required this.sheet,
    required this.zoom,
    required this.freezeFirstCol,
    required this.searchQuery,
  });

  @override
  State<_VirtualizedSheetGrid> createState() => _VirtualizedSheetGridState();
}

class _VirtualizedSheetGridState extends State<_VirtualizedSheetGrid> {
  final ScrollController _headerHScroll = ScrollController();
  final ScrollController _frozenRowHScroll = ScrollController();
  final ScrollController _bodyHScroll = ScrollController();
  final ScrollController _leftVScroll = ScrollController();
  final ScrollController _bodyVScroll = ScrollController();

  bool _syncingH = false;
  bool _syncingV = false;

  int? _selectedRow;
  int? _selectedCol;

  late int _maxCols;
  late List<double> _baseColWidths;
  // Maps "row:col" -> horizontal span (>1) or 0 if covered by a merge.
  late Map<String, int> _mergeColSpans;

  List<(int, int)> _searchMatches = const [];
  int _matchCursor = 0;

  @override
  void initState() {
    super.initState();
    _recomputeMetrics();
    _recomputeSearch();

    _headerHScroll.addListener(() => _syncHorizontal(_headerHScroll));
    _frozenRowHScroll.addListener(() => _syncHorizontal(_frozenRowHScroll));
    _bodyHScroll.addListener(() => _syncHorizontal(_bodyHScroll));
    _leftVScroll.addListener(() => _syncVertical(_leftVScroll));
    _bodyVScroll.addListener(() => _syncVertical(_bodyVScroll));
  }

  @override
  void didUpdateWidget(covariant _VirtualizedSheetGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sheet != widget.sheet) {
      _recomputeMetrics();
      _selectedRow = null;
      _selectedCol = null;
    }
    if (oldWidget.searchQuery != widget.searchQuery ||
        oldWidget.sheet != widget.sheet) {
      _recomputeSearch();
    }
  }

  @override
  void dispose() {
    _headerHScroll.dispose();
    _frozenRowHScroll.dispose();
    _bodyHScroll.dispose();
    _leftVScroll.dispose();
    _bodyVScroll.dispose();
    super.dispose();
  }

  void _syncHorizontal(ScrollController source) {
    if (_syncingH || !source.hasClients) return;
    _syncingH = true;
    final offset = source.offset;
    for (final ctrl in [_headerHScroll, _frozenRowHScroll, _bodyHScroll]) {
      if (ctrl != source && ctrl.hasClients && (ctrl.offset - offset).abs() > 0.5) {
        ctrl.jumpTo(offset.clamp(0.0, ctrl.position.maxScrollExtent));
      }
    }
    _syncingH = false;
  }

  void _syncVertical(ScrollController source) {
    if (_syncingV || !source.hasClients) return;
    _syncingV = true;
    final offset = source.offset;
    final target = source == _bodyVScroll ? _leftVScroll : _bodyVScroll;
    if (target.hasClients && (target.offset - offset).abs() > 0.5) {
      target.jumpTo(offset.clamp(0.0, target.position.maxScrollExtent));
    }
    _syncingV = false;
  }

  void _recomputeMetrics() {
    final rows = widget.sheet.rows;
    var maxCols = 0;
    for (final r in rows) {
      if (r.length > maxCols) maxCols = r.length;
    }
    _maxCols = maxCols;

    // Sample up to 120 rows to pick optimal column widths cleanly.
    final widths = List<double>.filled(maxCols, 76.0);
    for (var c = 0; c < maxCols; c++) {
      final hint = widget.sheet.columnWidths[c];
      if (hint != null && hint > 0) {
        widths[c] = (hint * 7.8 + 18.0).clamp(64.0, 240.0);
      }
    }
    final sampleCount = math.min(rows.length, 120);
    for (var r = 0; r < sampleCount; r++) {
      final row = rows[r];
      for (var c = 0; c < row.length && c < maxCols; c++) {
        final text = row[c];
        if (text.isEmpty) continue;
        // CJK characters are ~1.7x wider than ASCII characters
        var visualLen = 0.0;
        for (final rune in text.runes) {
          visualLen += rune > 0x7F ? 1.7 : 1.0;
        }
        final est = (visualLen * 8.0 + 22.0).clamp(68.0, 230.0);
        if (est > widths[c]) widths[c] = est;
      }
    }
    _baseColWidths = widths;

    // Precompute merge spans for fast O(1) cell lookup during scroll.
    _mergeColSpans = <String, int>{};
    for (final m in widget.sheet.mergedCells) {
      for (var r = m.startRow; r <= m.endRow; r++) {
        for (var c = m.startCol; c <= m.endCol; c++) {
          if (r == m.startRow && c == m.startCol) {
            _mergeColSpans['$r:$c'] = m.colSpan;
          } else {
            _mergeColSpans['$r:$c'] = 0;
          }
        }
      }
    }
  }

  void _recomputeSearch() {
    final q = widget.searchQuery.toLowerCase();
    if (q.isEmpty) {
      _searchMatches = const [];
      _matchCursor = 0;
      return;
    }
    final hits = <(int, int)>[];
    final rows = widget.sheet.rows;
    for (var r = 0; r < rows.length; r++) {
      final row = rows[r];
      for (var c = 0; c < row.length; c++) {
        if (row[c].toLowerCase().contains(q)) {
          hits.add((r, c));
        }
      }
    }
    _searchMatches = hits;
    _matchCursor = 0;
    if (hits.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToMatch(0));
    }
  }

  void _jumpToMatch(int idx) {
    if (_searchMatches.isEmpty || !mounted) return;
    final (r, c) = _searchMatches[idx];
    setState(() {
      _matchCursor = idx;
      _selectedRow = r;
      _selectedCol = c;
    });
    final hasFrozenRow = widget.sheet.rows.length > 1;
    final bodyRowIdx = hasFrozenRow ? math.max(0, r - 1) : r;
    final rowH = 38.0 * widget.zoom;
    if (_bodyVScroll.hasClients) {
      final targetY = (bodyRowIdx * rowH - 80)
          .clamp(0.0, _bodyVScroll.position.maxScrollExtent);
      _bodyVScroll.animateTo(
        targetY,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    }
  }

  String _cellText(int r, int c) {
    if (r < 0 || r >= widget.sheet.rows.length) return '';
    final row = widget.sheet.rows[r];
    return c < row.length ? row[c] : '';
  }

  @override
  Widget build(BuildContext context) {
    if (widget.sheet.rows.isEmpty || _maxCols == 0) {
      return const Center(child: Text('该工作表没有数据'));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final availW = constraints.maxWidth;
        final rowNumW = (widget.sheet.rows.length >= 1000 ? 48.0 : 40.0) * widget.zoom;
        final headerH = 26.0 * widget.zoom;
        final rowH = 38.0 * widget.zoom;

        // Scale column widths by zoom; if total width is narrower than screen,
        // expand proportionally to utilize full mobile screen width cleanly.
        final scaledWidths = [
          for (final w in _baseColWidths) w * widget.zoom,
        ];
        final sumCols = scaledWidths.fold<double>(0, (a, b) => a + b);
        final availForCols = availW - rowNumW;
        if (sumCols < availForCols && sumCols > 0) {
          final ratio = availForCols / sumCols;
          for (var c = 0; c < scaledWidths.length; c++) {
            scaledWidths[c] = scaledWidths[c] * ratio;
          }
        }

        final freezeCol0 = widget.freezeFirstCol && _maxCols > 1;
        final scrollStartCol = freezeCol0 ? 1 : 0;
        final scrollableWidth = scaledWidths
            .sublist(scrollStartCol)
            .fold<double>(0, (a, b) => a + b);

        final hasFrozenHeaderRow = widget.sheet.rows.length > 1;
        final bodyStartRow = hasFrozenHeaderRow ? 1 : 0;
        final bodyRowCount = widget.sheet.rows.length - bodyStartRow;

        final primaryColor = Theme.of(context).colorScheme.primary;
        final selectedText = (_selectedRow != null && _selectedCol != null)
            ? _cellText(_selectedRow!, _selectedCol!)
            : null;

        return Column(
          children: [
            // Search results navigation strip
            if (widget.searchQuery.isNotEmpty)
              Container(
                color: Colors.amber.shade50,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Row(
                  children: [
                    Icon(Icons.search_rounded, size: 16, color: Colors.amber.shade900),
                    const SizedBox(width: 6),
                    Text(
                      _searchMatches.isEmpty
                          ? '未找到匹配单元格'
                          : '匹配 ${_matchCursor + 1} / ${_searchMatches.length}',
                      style: TextStyle(fontSize: 12.5, color: Colors.amber.shade900),
                    ),
                    const Spacer(),
                    if (_searchMatches.isNotEmpty) ...[
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 20),
                        onPressed: () => _jumpToMatch(
                          (_matchCursor - 1 + _searchMatches.length) %
                              _searchMatches.length,
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
                        onPressed: () => _jumpToMatch(
                          (_matchCursor + 1) % _searchMatches.length,
                        ),
                      ),
                    ],
                  ],
                ),
              ),

            // Active cell preview bar (shows full untruncated cell value + copy)
            if (_selectedRow != null && _selectedCol != null)
              Container(
                width: double.infinity,
                color: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: primaryColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        '${_excelColumnLetter(_selectedCol!)}${_selectedRow! + 1}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: primaryColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SelectableText(
                          selectedText!.isEmpty ? '(空单元格)' : selectedText,
                          style: TextStyle(
                            fontSize: 13,
                            color: selectedText.isEmpty
                                ? Colors.grey
                                : const Color(0xFF1F2329),
                          ),
                        ),
                      ),
                    ),
                    if (selectedText.isNotEmpty)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.copy_rounded, size: 17),
                        tooltip: '复制单元格内容',
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: selectedText));
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('已复制单元格内容'),
                                duration: Duration(seconds: 1),
                              ),
                            );
                          }
                        },
                      ),
                  ],
                ),
              ),

            // Column Letters Row (A, B, C...)
            Container(
              height: headerH,
              decoration: BoxDecoration(
                color: const Color(0xFFEDF1F7),
                border: Border(
                  top: BorderSide(color: Colors.grey.shade300, width: 0.8),
                  bottom: BorderSide(color: Colors.grey.shade300, width: 0.8),
                ),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: rowNumW,
                    child: Center(
                      child: Text(
                        '#',
                        style: TextStyle(
                          fontSize: 11 * widget.zoom,
                          color: Colors.grey.shade600,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  if (freezeCol0)
                    _buildColLetterCell(0, scaledWidths[0], headerH, primaryColor),
                  Expanded(
                    child: SingleChildScrollView(
                      controller: _headerHScroll,
                      scrollDirection: Axis.horizontal,
                      physics: const ClampingScrollPhysics(),
                      child: Row(
                        children: [
                          for (var c = scrollStartCol; c < _maxCols; c++)
                            _buildColLetterCell(c, scaledWidths[c], headerH, primaryColor),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Frozen Row 1 (Table Header Row)
            if (hasFrozenHeaderRow)
              Container(
                height: rowH,
                decoration: BoxDecoration(
                  color: const Color(0xFFF3F6FB),
                  border: Border(
                    bottom: BorderSide(color: Colors.grey.shade400, width: 1.0),
                  ),
                ),
                child: Row(
                  children: [
                    _buildRowNumberCell(0, rowNumW, rowH, primaryColor),
                    if (freezeCol0)
                      _buildDataCell(
                        rowIndex: 0,
                        colIndex: 0,
                        width: scaledWidths[0],
                        height: rowH,
                        isHeaderRow: true,
                        isPinnedBoundary: true,
                        primaryColor: primaryColor,
                      ),
                    Expanded(
                      child: SingleChildScrollView(
                        controller: _frozenRowHScroll,
                        scrollDirection: Axis.horizontal,
                        physics: const ClampingScrollPhysics(),
                        child: _buildScrollableRowCells(
                          rowIndex: 0,
                          startCol: scrollStartCol,
                          widths: scaledWidths,
                          height: rowH,
                          isHeaderRow: true,
                          primaryColor: primaryColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

            // Virtualized Body Rows (Left Pinned + Right Horizontally Scrollable)
            Expanded(
              child: Row(
                children: [
                  // Left pinned pane (Row numbers + optional frozen Col A)
                  SizedBox(
                    width: rowNumW + (freezeCol0 ? scaledWidths[0] : 0),
                    child: ScrollConfiguration(
                      behavior: ScrollConfiguration.of(context)
                          .copyWith(scrollbars: false),
                      child: ListView.builder(
                        controller: _leftVScroll,
                        itemExtent: rowH,
                        itemCount: bodyRowCount,
                        physics: const ClampingScrollPhysics(),
                        itemBuilder: (context, idx) {
                          final r = bodyStartRow + idx;
                          return Row(
                            children: [
                              _buildRowNumberCell(r, rowNumW, rowH, primaryColor),
                              if (freezeCol0)
                                _buildDataCell(
                                  rowIndex: r,
                                  colIndex: 0,
                                  width: scaledWidths[0],
                                  height: rowH,
                                  isHeaderRow: false,
                                  isPinnedBoundary: true,
                                  primaryColor: primaryColor,
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),

                  // Horizontally + vertically scrollable virtualized data grid
                  Expanded(
                    child: Scrollbar(
                      controller: _bodyHScroll,
                      child: SingleChildScrollView(
                        controller: _bodyHScroll,
                        scrollDirection: Axis.horizontal,
                        physics: const ClampingScrollPhysics(),
                        child: SizedBox(
                          width: math.max(scrollableWidth, 1.0),
                          child: Scrollbar(
                            controller: _bodyVScroll,
                            child: ListView.builder(
                              controller: _bodyVScroll,
                              itemExtent: rowH,
                              itemCount: bodyRowCount,
                              physics: const ClampingScrollPhysics(),
                              itemBuilder: (context, idx) {
                                final r = bodyStartRow + idx;
                                return _buildScrollableRowCells(
                                  rowIndex: r,
                                  startCol: scrollStartCol,
                                  widths: scaledWidths,
                                  height: rowH,
                                  isHeaderRow: false,
                                  primaryColor: primaryColor,
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildColLetterCell(
    int col,
    double width,
    double height,
    Color primaryColor,
  ) {
    final isSelected = _selectedCol == col;
    return Container(
      width: width,
      height: height,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: isSelected
            ? primaryColor.withValues(alpha: 0.16)
            : Colors.transparent,
        border: Border(
          left: BorderSide(color: Colors.grey.shade300, width: 0.6),
        ),
      ),
      child: Text(
        _excelColumnLetter(col),
        style: TextStyle(
          fontSize: 11 * widget.zoom,
          fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
          color: isSelected ? primaryColor : Colors.grey.shade700,
        ),
      ),
    );
  }

  Widget _buildRowNumberCell(
    int row,
    double width,
    double height,
    Color primaryColor,
  ) {
    final isSelected = _selectedRow == row;
    return Container(
      width: width,
      height: height,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: isSelected
            ? primaryColor.withValues(alpha: 0.16)
            : const Color(0xFFEDF1F7),
        border: Border(
          right: BorderSide(color: Colors.grey.shade300, width: 0.8),
          bottom: BorderSide(color: Colors.grey.shade300, width: 0.6),
        ),
      ),
      child: Text(
        '${row + 1}',
        style: TextStyle(
          fontSize: 11 * widget.zoom,
          fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
          color: isSelected ? primaryColor : Colors.grey.shade700,
        ),
      ),
    );
  }

  Widget _buildScrollableRowCells({
    required int rowIndex,
    required int startCol,
    required List<double> widths,
    required double height,
    required bool isHeaderRow,
    required Color primaryColor,
  }) {
    final children = <Widget>[];
    var c = startCol;
    while (c < _maxCols) {
      final span = _mergeColSpans['$rowIndex:$c'];
      if (span == 0) {
        // Covered by a horizontal/vertical merge; check if left merge already consumed width.
        // If covered by vertical merge from an earlier row, render an empty placeholder cell.
        children.add(
          _buildDataCell(
            rowIndex: rowIndex,
            colIndex: c,
            width: widths[c],
            height: height,
            isHeaderRow: isHeaderRow,
            isPinnedBoundary: false,
            primaryColor: primaryColor,
            forceBlank: true,
          ),
        );
        c++;
        continue;
      }
      final effectiveSpan = (span != null && span > 1)
          ? span.clamp(1, _maxCols - c)
          : 1;
      var cellW = 0.0;
      for (var k = 0; k < effectiveSpan; k++) {
        cellW += widths[c + k];
      }
      children.add(
        _buildDataCell(
          rowIndex: rowIndex,
          colIndex: c,
          width: cellW,
          height: height,
          isHeaderRow: isHeaderRow,
          isPinnedBoundary: false,
          primaryColor: primaryColor,
        ),
      );
      c += effectiveSpan;
    }
    return Row(children: children);
  }

  Widget _buildDataCell({
    required int rowIndex,
    required int colIndex,
    required double width,
    required double height,
    required bool isHeaderRow,
    required bool isPinnedBoundary,
    required Color primaryColor,
    bool forceBlank = false,
  }) {
    final text = forceBlank ? '' : _cellText(rowIndex, colIndex);
    final style = widget.sheet.cellStyles['$rowIndex:$colIndex'];
    final isSelected = _selectedRow == rowIndex && _selectedCol == colIndex;
    final isMatch = widget.searchQuery.isNotEmpty &&
        text.isNotEmpty &&
        text.toLowerCase().contains(widget.searchQuery.toLowerCase());

    final parsedFill = FileFormatUtils.parseHexColor(style?.fillHex);
    Color bgColor;
    if (isMatch) {
      bgColor = const Color(0xFFFFE58F);
    } else if (parsedFill != null) {
      bgColor = parsedFill.withValues(alpha: 0.35);
    } else if (isHeaderRow) {
      bgColor = const Color(0xFFF3F6FB);
    } else {
      bgColor = rowIndex.isEven ? Colors.white : const Color(0xFFFAFBFD);
    }

    Alignment alignment;
    if (style?.align == TextAlignKind.center) {
      alignment = Alignment.center;
    } else if (style?.align == TextAlignKind.right ||
        (style?.isNumeric == true && !isHeaderRow)) {
      alignment = Alignment.centerRight;
    } else {
      alignment = Alignment.centerLeft;
    }

    final parsedTextColor = FileFormatUtils.parseHexColor(style?.textColorHex);
    final textColor = parsedTextColor != null
        ? FileFormatUtils.ensureReadableColor(parsedTextColor, bgColor)
        : const Color(0xFF1F2329);

    return GestureDetector(
      onTap: () => setState(() {
        _selectedRow = rowIndex;
        _selectedCol = colIndex;
      }),
      child: Container(
        width: width,
        height: height,
        alignment: alignment,
        padding: EdgeInsets.symmetric(horizontal: 8 * widget.zoom),
        decoration: BoxDecoration(
          color: bgColor,
          border: isSelected
              ? Border.all(color: primaryColor, width: 1.8)
              : Border(
                  right: BorderSide(
                    color: isPinnedBoundary
                        ? Colors.grey.shade400
                        : Colors.grey.shade300,
                    width: isPinnedBoundary ? 1.2 : 0.6,
                  ),
                  bottom: BorderSide(color: Colors.grey.shade300, width: 0.6),
                ),
        ),
        child: Text(
          text,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5 * widget.zoom,
            fontWeight:
                (isHeaderRow || (style?.bold ?? false))
                    ? FontWeight.w600
                    : FontWeight.normal,
            color: textColor,
            height: 1.25,
          ),
        ),
      ),
    );
  }
}

/// Mobile-friendly vertical Card View: converts each spreadsheet row into a
/// clean stacked key-value card using Row 1 as field labels, eliminating
/// awkward horizontal panning on narrow phones.
class _SheetCardView extends StatelessWidget {
  final SpreadSheetTab sheet;
  final String searchQuery;

  const _SheetCardView({required this.sheet, required this.searchQuery});

  @override
  Widget build(BuildContext context) {
    if (sheet.rows.isEmpty) {
      return const Center(child: Text('该工作表没有数据'));
    }
    final headers = sheet.rows.first;
    final dataStart = sheet.rows.length > 1 ? 1 : 0;
    final q = searchQuery.toLowerCase();

    final visibleRowIndices = <int>[];
    for (var r = dataStart; r < sheet.rows.length; r++) {
      final row = sheet.rows[r];
      if (row.every((c) => c.trim().isEmpty)) continue;
      if (q.isEmpty || row.any((c) => c.toLowerCase().contains(q))) {
        visibleRowIndices.add(r);
      }
    }

    if (visibleRowIndices.isEmpty) {
      return const Center(child: Text('没有匹配的记录'));
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      itemCount: visibleRowIndices.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, idx) {
        final r = visibleRowIndices[idx];
        final row = sheet.rows[r];
        final colCount = math.max(headers.length, row.length);

        return Card(
          elevation: 0,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: Colors.grey.shade200),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .primary
                            .withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '第 ${r + 1} 行',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                for (var c = 0; c < colCount; c++)
                  if ((c < row.length ? row[c] : '').trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 96,
                            child: Text(
                              (dataStart == 1 &&
                                      c < headers.length &&
                                      headers[c].trim().isNotEmpty)
                                  ? headers[c]
                                  : '列 ${_excelColumnLetter(c)}',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Colors.grey.shade600,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SelectableText(
                              c < row.length ? row[c] : '',
                              style: const TextStyle(
                                fontSize: 13.5,
                                color: Color(0xFF1F2329),
                                height: 1.35,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
              ],
            ),
          ),
        );
      },
    );
  }
}
