import 'dart:io';

import 'package:flutter/material.dart';

import '../models/document_models.dart';
import '../parsers/cad_parser.dart';
import '../utils/app_file_storage.dart';
import '../utils/file_format_utils.dart';
import '../utils/native_bridge.dart';
import '../utils/recent_files_store.dart';
import 'device_file_browser_screen.dart';
import 'document_router.dart';

const _supportedExtensions = [
  'pdf',
  'doc',
  'docx',
  'xls',
  'xlsx',
  'csv',
  'ppt',
  'pptx',
  ...cadExtensions,
];

/// A file-type category used for quick-access shortcuts and recent-files filtering.
enum FileCategory { all, pdf, word, excel, ppt, csv, cad }

extension FileCategoryMeta on FileCategory {
  String get label {
    switch (this) {
      case FileCategory.all:
        return '全部';
      case FileCategory.pdf:
        return 'PDF';
      case FileCategory.word:
        return 'Word';
      case FileCategory.excel:
        return 'Excel';
      case FileCategory.ppt:
        return 'PPT';
      case FileCategory.csv:
        return 'CSV';
      case FileCategory.cad:
        return 'CAD';
    }
  }

  IconData get icon {
    switch (this) {
      case FileCategory.all:
        return Icons.apps_rounded;
      case FileCategory.pdf:
        return FileFormatUtils.iconForKind(DocKind.pdf);
      case FileCategory.word:
        return FileFormatUtils.iconForKind(DocKind.docx);
      case FileCategory.excel:
        return FileFormatUtils.iconForKind(DocKind.xlsx);
      case FileCategory.ppt:
        return FileFormatUtils.iconForKind(DocKind.pptx);
      case FileCategory.csv:
        return FileFormatUtils.iconForKind(DocKind.csv);
      case FileCategory.cad:
        return FileFormatUtils.iconForKind(DocKind.cad);
    }
  }

  Color get color {
    switch (this) {
      case FileCategory.all:
        return const Color(0xFF3C7EFF);
      case FileCategory.pdf:
        return FileFormatUtils.colorForKind(DocKind.pdf);
      case FileCategory.word:
        return FileFormatUtils.colorForKind(DocKind.docx);
      case FileCategory.excel:
        return FileFormatUtils.colorForKind(DocKind.xlsx);
      case FileCategory.ppt:
        return FileFormatUtils.colorForKind(DocKind.pptx);
      case FileCategory.csv:
        return FileFormatUtils.colorForKind(DocKind.csv);
      case FileCategory.cad:
        return FileFormatUtils.colorForKind(DocKind.cad);
    }
  }

  List<String> get extensions {
    switch (this) {
      case FileCategory.all:
        return _supportedExtensions;
      case FileCategory.pdf:
        return ['pdf'];
      case FileCategory.word:
        return ['doc', 'docx'];
      case FileCategory.excel:
        return ['xls', 'xlsx'];
      case FileCategory.ppt:
        return ['ppt', 'pptx'];
      case FileCategory.csv:
        return ['csv'];
      case FileCategory.cad:
        return cadExtensions;
    }
  }

  bool matchesExt(String ext) => extensions.contains(ext.toLowerCase());
}

/// App home screen: document hub with quick file-type shortcuts, recent files,
/// and external Android `ACTION_VIEW` ("Open with No Ad Office") integration.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<RecentFileEntry> _recents = [];
  bool _loadingRecents = true;
  FileCategory _filter = FileCategory.all;
  bool _importing = false;

  bool _didInitialCleanup = false;

  @override
  void initState() {
    super.initState();
    _initHome();
  }

  /// Runs startup recent-list load BEFORE external intent handling, and only
  /// runs orphan cleanup once (after checking for any pending cold-start file),
  /// preventing a stale recent-list snapshot from ever racing with an incoming
  /// document import.
  Future<void> _initHome() async {
    await _loadRecents(runOrphanCleanup: false);
    await _setupExternalIntentHandling();
    if (!_didInitialCleanup && mounted) {
      _didInitialCleanup = true;
      final latest = await RecentFilesStore.load();
      await AppFileStorage.cleanupOrphanedCopies(
        latest.map((e) => e.path).toSet(),
      );
    }
  }

  @override
  void dispose() {
    NativeBridge.setExternalFileHandler(null);
    super.dispose();
  }

  Future<void> _setupExternalIntentHandling() async {
    NativeBridge.setExternalFileHandler((file) {
      if (!mounted) return;
      _importAndOpen(file.path, file.name, isTemporary: file.isTemporary);
    });
    final initial = await NativeBridge.consumeInitialIntentFile();
    if (initial != null && mounted) {
      await _importAndOpen(
        initial.path,
        initial.name,
        isTemporary: initial.isTemporary,
      );
    }
  }

  Future<void> _loadRecents({bool runOrphanCleanup = false}) async {
    final list = await RecentFilesStore.load();
    if (!mounted) return;
    setState(() {
      _recents = list;
      _loadingRecents = false;
    });
    if (runOrphanCleanup) {
      AppFileStorage.cleanupOrphanedCopies(list.map((e) => e.path).toSet());
    }
  }

  List<RecentFileEntry> get _filteredRecents {
    if (_filter == FileCategory.all) return _recents;
    return _recents.where((e) => _filter.matchesExt(e.ext)).toList();
  }

  Future<void> _pickAndOpen({FileCategory? category}) async {
    final effectiveCategory = category ?? _filter;
    final result = await Navigator.of(context).push<DeviceFileBrowserResult>(
      MaterialPageRoute(
        builder: (_) => DeviceFileBrowserScreen(category: effectiveCategory),
      ),
    );
    if (result == null || !mounted) return;
    await _importAndOpen(
      result.path,
      result.name,
      isTemporary: result.isTemporary,
    );
  }

  /// Opens a picked or externally shared document. Copies into app-owned
  /// storage ONLY when [isTemporary] is true (SAF cache / content URI);
  /// permanent device paths are opened directly without duplicating storage.
  Future<void> _importAndOpen(
    String sourcePath,
    String name, {
    required bool isTemporary,
  }) async {
    final ext = name.contains('.') ? name.split('.').last : '';
    final kind = docKindFromExtension(ext);
    if (kind == DocKind.unknown) {
      _showSnack('不支持的文件格式：.$ext');
      return;
    }

    setState(() => _importing = true);
    String storedPath;
    int sizeBytes;
    try {
      storedPath = await AppFileStorage.importFile(
        sourcePath,
        name,
        isTemporary: isTemporary,
      );
      sizeBytes = await File(storedPath).length();
    } catch (_) {
      if (!mounted) return;
      setState(() => _importing = false);
      _showSnack('文件读取失败，请重试');
      return;
    }
    if (!mounted) return;
    setState(() => _importing = false);

    await RecentFilesStore.addOrUpdate(
      RecentFileEntry(
        path: storedPath,
        name: name,
        ext: ext,
        lastOpenedMillis: DateTime.now().millisecondsSinceEpoch,
        sizeBytes: sizeBytes,
      ),
    );
    await _loadRecents();

    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DocumentRouter.buildViewer(
          filePath: storedPath,
          fileName: name,
          kind: kind,
        ),
      ),
    );
  }

  Future<void> _openRecent(RecentFileEntry entry) async {
    AppFileStorage.protectPath(entry.path);
    final kind = docKindFromExtension(entry.ext);
    final exists = await File(entry.path).exists();
    if (!exists) {
      if (!mounted) return;
      _showSnack('文件不存在或已被移动/删除');
      await RecentFilesStore.remove(entry.path);
      await _loadRecents();
      return;
    }
    await RecentFilesStore.addOrUpdate(
      RecentFileEntry(
        path: entry.path,
        name: entry.name,
        ext: entry.ext,
        lastOpenedMillis: DateTime.now().millisecondsSinceEpoch,
        sizeBytes: entry.sizeBytes,
      ),
    );
    await _loadRecents();
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DocumentRouter.buildViewer(
          filePath: entry.path,
          fileName: entry.name,
          kind: kind,
        ),
      ),
    );
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _removeRecent(RecentFileEntry entry) async {
    await RecentFilesStore.remove(entry.path);
    // Only deletes app-owned temporary copies; never touches original files on shared storage.
    await AppFileStorage.deleteIfManaged(entry.path);
    await _loadRecents();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F6F8),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth > 720;
            return RefreshIndicator(
              onRefresh: _loadRecents,
              child: CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: _Header(onOpenAll: () => _pickAndOpen()),
                  ),
                  SliverToBoxAdapter(
                    child: _QuickAccessRow(
                      onSelect: (category) => _pickAndOpen(category: category),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: _FilterBar(
                      selected: _filter,
                      onSelected: (c) => setState(() => _filter = c),
                    ),
                  ),
                  if (_loadingRecents)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (_filteredRecents.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: _EmptyState(
                        onOpen: () => _pickAndOpen(),
                        hasAnyRecents: _recents.isNotEmpty,
                      ),
                    )
                  else if (isWide)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 96),
                      sliver: SliverGrid(
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 340,
                          mainAxisExtent: 92,
                          crossAxisSpacing: 14,
                          mainAxisSpacing: 14,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, i) => _RecentTile(
                            entry: _filteredRecents[i],
                            onTap: () => _openRecent(_filteredRecents[i]),
                            onDismiss: () => _removeRecent(_filteredRecents[i]),
                          ),
                          childCount: _filteredRecents.length,
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                      sliver: SliverList(
                        delegate: SliverChildBuilderDelegate(
                          (context, i) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _RecentTile(
                              entry: _filteredRecents[i],
                              onTap: () => _openRecent(_filteredRecents[i]),
                              onDismiss: () =>
                                  _removeRecent(_filteredRecents[i]),
                            ),
                          ),
                          childCount: _filteredRecents.length,
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _importing ? null : () => _pickAndOpen(),
        icon: _importing
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : const Icon(Icons.add),
        label: Text(_importing ? '正在打开…' : '打开文件'),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  final VoidCallback onOpenAll;

  const _Header({required this.onOpenAll});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 22),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF3C7EFF), Color(0xFF6FA6FF)],
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF3C7EFF).withValues(alpha: 0.28),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'No Ad Office',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '纯净无广告的离线文档查看助手',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.9),
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          Material(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onOpenAll,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.folder_open_rounded,
                      color: Color(0xFF3C7EFF),
                      size: 20,
                    ),
                    SizedBox(width: 6),
                    Text(
                      '打开',
                      style: TextStyle(
                        color: Color(0xFF3C7EFF),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickAccessRow extends StatelessWidget {
  final ValueChanged<FileCategory> onSelect;

  const _QuickAccessRow({required this.onSelect});

  @override
  Widget build(BuildContext context) {
    const categories = [
      FileCategory.pdf,
      FileCategory.word,
      FileCategory.excel,
      FileCategory.ppt,
      FileCategory.csv,
      FileCategory.cad,
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Single 6-column row on wide screens; crisp 3x2 grid on phones so
          // all 6 shortcuts (including CAD) have generous touch targets.
          if (constraints.maxWidth >= 520) {
            return Row(
              children: [
                for (var i = 0; i < categories.length; i++)
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: i < categories.length - 1 ? 8 : 0,
                      ),
                      child: _QuickAccessButton(
                        category: categories[i],
                        onTap: () => onSelect(categories[i]),
                      ),
                    ),
                  ),
              ],
            );
          }
          return Column(
            children: [
              Row(
                children: [
                  for (var i = 0; i < 3; i++)
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(right: i < 2 ? 8 : 0),
                        child: _QuickAccessButton(
                          category: categories[i],
                          onTap: () => onSelect(categories[i]),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  for (var i = 3; i < 6; i++)
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(right: i < 5 ? 8 : 0),
                        child: _QuickAccessButton(
                          category: categories[i],
                          onTap: () => onSelect(categories[i]),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _QuickAccessButton extends StatelessWidget {
  final FileCategory category;
  final VoidCallback onTap;

  const _QuickAccessButton({required this.category, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.grey.shade200),
          ),
          child: Column(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: category.color.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(category.icon, color: category.color, size: 19),
              ),
              const SizedBox(height: 6),
              Text(
                category.label,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterBar extends StatelessWidget {
  final FileCategory selected;
  final ValueChanged<FileCategory> onSelected;

  const _FilterBar({required this.selected, required this.onSelected});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
      child: Row(
        children: [
          Text(
            '最近打开',
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: SizedBox(
              height: 32,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: FileCategory.values.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (context, i) {
                  final c = FileCategory.values[i];
                  final isSelected = c == selected;
                  return ChoiceChip(
                    label: Text(c.label, style: const TextStyle(fontSize: 12)),
                    selected: isSelected,
                    onSelected: (_) => onSelected(c),
                    visualDensity: VisualDensity.compact,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                    selectedColor: c.color.withValues(alpha: 0.18),
                    backgroundColor: Colors.white,
                    side: BorderSide(
                      color: isSelected ? c.color : Colors.grey.shade300,
                    ),
                    labelStyle: TextStyle(
                      color: isSelected ? c.color : Colors.grey.shade700,
                      fontWeight: FontWeight.w600,
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RecentTile extends StatelessWidget {
  final RecentFileEntry entry;
  final VoidCallback onTap;
  final VoidCallback onDismiss;

  const _RecentTile({
    required this.entry,
    required this.onTap,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final kind = docKindFromExtension(entry.ext);
    return Dismissible(
      key: ValueKey(entry.path),
      direction: DismissDirection.endToStart,
      onDismissed: (_) => onDismiss(),
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: Colors.red.shade400,
          borderRadius: BorderRadius.circular(14),
        ),
        child: const Icon(Icons.delete_outline_rounded, color: Colors.white),
      ),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.grey.shade200),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.03),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              children: [
                DocKindBadge(kind: kind),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${kind.label} · ${FileFormatUtils.formatSize(entry.sizeBytes)} · ${FileFormatUtils.formatRelativeTime(entry.lastOpenedMillis)}',
                        style: TextStyle(
                          color: Colors.grey.shade600,
                          fontSize: 12,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: Colors.grey.shade400),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final VoidCallback onOpen;
  final bool hasAnyRecents;

  const _EmptyState({required this.onOpen, required this.hasAnyRecents});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                color: const Color(0xFF3C7EFF).withValues(alpha: 0.08),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.folder_open_rounded,
                size: 40,
                color: Colors.blue.shade300,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              hasAnyRecents ? '该类型暂无最近文件' : '暂无最近打开的文件',
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              '支持 PDF、Word (doc/docx)、Excel (xls/xlsx)、CSV、PowerPoint (ppt/pptx)、CAD (dwg/dxf 等)',
              style: TextStyle(color: Colors.grey.shade600),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onOpen,
              icon: const Icon(Icons.add),
              label: const Text('打开文件'),
            ),
          ],
        ),
      ),
    );
  }
}
