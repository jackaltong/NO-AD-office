import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/document_models.dart';
import '../utils/device_file_scanner.dart';
import '../utils/file_format_utils.dart';
import '../utils/native_bridge.dart';
import 'home_screen.dart' show FileCategory, FileCategoryMeta;

/// Result of this screen: the file the user picked, plus whether [path] is a
/// transient cache path (from SAF `file_picker`) that must be copied into
/// persistent app storage, or a permanent on-device path that can be opened
/// directly without duplicating disk usage.
class DeviceFileBrowserResult {
  final String path;
  final String name;
  final bool isTemporary;

  const DeviceFileBrowserResult({
    required this.path,
    required this.name,
    this.isTemporary = false,
  });
}

/// Lets the user pick a document straight out of a progressively scanned list
/// of matching files already on the device (MediaStore shows hits in ~50ms,
/// while the background directory walk merges supplementary hits seamlessly).
class DeviceFileBrowserScreen extends StatefulWidget {
  final FileCategory category;

  const DeviceFileBrowserScreen({super.key, required this.category});

  @override
  State<DeviceFileBrowserScreen> createState() =>
      _DeviceFileBrowserScreenState();
}

enum _ScanState { checkingPermission, needsPermission, scanning, done, error }

class _DeviceFileBrowserScreenState extends State<DeviceFileBrowserScreen> {
  _ScanState _state = _ScanState.checkingPermission;
  bool _backgroundWalkRunning = false;
  List<DeviceFileHit> _hits = [];
  String _query = '';
  List<String> _blockedRoots = [];
  bool _diagnosticsLoading = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final granted = await DeviceFileScanner.isPermissionGranted;
    if (!mounted) return;
    if (granted) {
      await _scan();
    } else {
      setState(() => _state = _ScanState.needsPermission);
    }
  }

  Future<void> _requestPermission() async {
    final granted = await DeviceFileScanner.ensurePermission();
    if (!mounted) return;
    if (granted) {
      await _scan();
    } else {
      setState(() => _state = _ScanState.needsPermission);
    }
  }

  Future<void> _pickFromSystemFolders() async {
    final picked = await NativeBridge.pickDocument(widget.category.extensions);
    if (picked == null || !mounted) return;
    Navigator.of(context).pop(
      DeviceFileBrowserResult(
        path: picked.path,
        name: picked.name,
        isTemporary: picked.isTemporary,
      ),
    );
  }

  Future<void> _scan() async {
    setState(() {
      _state = _ScanState.scanning;
      _backgroundWalkRunning = true;
    });
    try {
      await DeviceFileScanner.scanProgressive(
        extensions: widget.category.extensions,
        onUpdate: (hits, isFinal) {
          if (!mounted) return;
          setState(() {
            _hits = hits;
            _blockedRoots = List.of(DeviceFileScanner.lastBlockedRoots);
            _state = _ScanState.done;
            _backgroundWalkRunning = !isFinal;
          });
        },
      );
      if (!mounted) return;
      if (_state == _ScanState.scanning) {
        setState(() {
          _blockedRoots = List.of(DeviceFileScanner.lastBlockedRoots);
          _state = _ScanState.done;
          _backgroundWalkRunning = false;
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _backgroundWalkRunning = false;
        if (_hits.isEmpty) _state = _ScanState.error;
      });
    }
  }

  List<DeviceFileHit> get _filtered {
    if (_query.isEmpty) return _hits;
    final q = _query.toLowerCase();
    return _hits.where((h) => h.name.toLowerCase().contains(q)).toList();
  }

  Future<void> _showDiagnostics() async {
    setState(() => _diagnosticsLoading = true);
    String report;
    try {
      report = await DeviceFileScanner.buildDiagnosticsReport(
        extensions: widget.category.extensions,
      );
    } catch (e) {
      report = '生成诊断报告时出错: $e';
    }
    if (!mounted) return;
    setState(() => _diagnosticsLoading = false);
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('存储扫描诊断报告'),
        content: SizedBox(
          width: double.maxFinite,
          height: 420,
          child: SingleChildScrollView(
            child: SelectableText(
              report,
              style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: report));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已复制到剪贴板')),
                );
              }
            },
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F6F8),
      appBar: AppBar(
        title: Text('设备中的 ${widget.category.label} 文件'),
        backgroundColor: Colors.white,
        actions: [
          if (_state == _ScanState.done || _state == _ScanState.error)
            IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: '重新扫描',
              onPressed: _scan,
            ),
          if (_state == _ScanState.done)
            IconButton(
              icon: _diagnosticsLoading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.bug_report_outlined),
              tooltip: '生成诊断报告',
              onPressed: _diagnosticsLoading ? null : _showDiagnostics,
            ),
        ],
      ),
      body: SafeArea(child: _buildBody(context)),
    );
  }

  Widget _buildBody(BuildContext context) {
    switch (_state) {
      case _ScanState.checkingPermission:
        return const Center(child: CircularProgressIndicator());
      case _ScanState.needsPermission:
        return _PermissionRequest(
          onGrant: _requestPermission,
          onBrowseFolders: _pickFromSystemFolders,
        );
      case _ScanState.scanning:
        return const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('正在扫描设备中的文件…'),
              ],
            ),
          ),
        );
      case _ScanState.error:
        return _ErrorState(
          onRetry: _scan,
          onBrowseFolders: _pickFromSystemFolders,
        );
      case _ScanState.done:
        return _ResultsList(
          category: widget.category,
          hits: _filtered,
          totalCount: _hits.length,
          blockedRoots: _blockedRoots,
          isBackgroundScanning: _backgroundWalkRunning,
          onSearchChanged: (v) => setState(() => _query = v),
          onBrowseFolders: _pickFromSystemFolders,
          onSelect: (hit) => Navigator.of(context).pop(
            DeviceFileBrowserResult(
              path: hit.path,
              name: hit.name,
              isTemporary: false,
            ),
          ),
        );
    }
  }
}

class _PermissionRequest extends StatelessWidget {
  final VoidCallback onGrant;
  final VoidCallback onBrowseFolders;

  const _PermissionRequest({
    required this.onGrant,
    required this.onBrowseFolders,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.folder_zip_rounded,
              size: 56,
              color: Colors.blue.shade300,
            ),
            const SizedBox(height: 18),
            Text(
              '需要文件访问权限',
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              '授权后即可直接浏览设备中已有的该类型文件，无需在系统文件夹里逐层查找。仅用于在本机读取文档，不会上传或联网传输。',
              style: TextStyle(color: Colors.grey.shade600),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onGrant,
              icon: const Icon(Icons.lock_open_rounded),
              label: const Text('授予权限'),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => DeviceFileScanner.openSettings(),
              child: const Text('去系统设置手动授权'),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: onBrowseFolders,
              child: const Text('暂不授权，从文件夹选择'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final VoidCallback onRetry;
  final VoidCallback onBrowseFolders;

  const _ErrorState({required this.onRetry, required this.onBrowseFolders});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: 48,
              color: Colors.red.shade300,
            ),
            const SizedBox(height: 16),
            const Text('扫描失败，请重试'),
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('重试')),
            const SizedBox(height: 8),
            TextButton(onPressed: onBrowseFolders, child: const Text('从文件夹选择')),
          ],
        ),
      ),
    );
  }
}

class _ResultsList extends StatelessWidget {
  final FileCategory category;
  final List<DeviceFileHit> hits;
  final int totalCount;
  final List<String> blockedRoots;
  final bool isBackgroundScanning;
  final ValueChanged<String> onSearchChanged;
  final ValueChanged<DeviceFileHit> onSelect;
  final VoidCallback onBrowseFolders;

  const _ResultsList({
    required this.category,
    required this.hits,
    required this.totalCount,
    required this.blockedRoots,
    required this.isBackgroundScanning,
    required this.onSearchChanged,
    required this.onSelect,
    required this.onBrowseFolders,
  });

  @override
  Widget build(BuildContext context) {
    if (totalCount == 0 && !isBackgroundScanning) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                category.icon,
                size: 48,
                color: category.color.withValues(alpha: 0.5),
              ),
              const SizedBox(height: 16),
              Text('未在设备中找到 ${category.label} 文件', textAlign: TextAlign.center),
              if (blockedRoots.isNotEmpty) ...[
                const SizedBox(height: 12),
                _BlockedRootsNotice(blockedRoots: blockedRoots),
              ],
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: onBrowseFolders,
                icon: const Icon(Icons.folder_open_rounded),
                label: const Text('从文件夹选择'),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      children: [
        if (isBackgroundScanning)
          const LinearProgressIndicator(minHeight: 2.5),
        if (blockedRoots.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: _BlockedRootsNotice(blockedRoots: blockedRoots),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  onChanged: onSearchChanged,
                  decoration: InputDecoration(
                    hintText: isBackgroundScanning
                        ? '已发现 $totalCount 个，仍在深度扫描…'
                        : '搜索文件名（共 $totalCount 个）',
                    prefixIcon: const Icon(Icons.search_rounded),
                    filled: true,
                    fillColor: Colors.white,
                    contentPadding: const EdgeInsets.symmetric(vertical: 0),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: Colors.grey.shade200),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                onPressed: onBrowseFolders,
                tooltip: '从文件夹选择',
                icon: const Icon(Icons.folder_open_rounded),
                style: IconButton.styleFrom(
                  backgroundColor: Colors.white,
                  side: BorderSide(color: Colors.grey.shade200),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: hits.isEmpty
              ? const Center(child: Text('没有匹配的文件'))
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  itemCount: hits.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, i) => _FileHitTile(
                    hit: hits[i],
                    onTap: () => onSelect(hits[i]),
                  ),
                ),
        ),
      ],
    );
  }
}

class _BlockedRootsNotice extends StatelessWidget {
  final List<String> blockedRoots;

  const _BlockedRootsNotice({required this.blockedRoots});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.orange.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.orange.shade200),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.warning_amber_rounded,
            size: 20,
            color: Colors.orange.shade700,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '检测到部分存储位置（如“应用双开”分身空间）系统拒绝了读取权限，'
              '本应用暂无法直接访问：\n${blockedRoots.join('\n')}\n'
              '这些位置里的文件可能仍存在，可尝试点击“从文件夹选择”，'
              '通过系统文件选择器手动定位。',
              style: TextStyle(
                fontSize: 12.5,
                color: Colors.orange.shade900,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FileHitTile extends StatelessWidget {
  final DeviceFileHit hit;
  final VoidCallback onTap;

  const _FileHitTile({required this.hit, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final kind = docKindFromExtension(hit.ext);
    return Material(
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
          ),
          child: Row(
            children: [
              DocKindBadge(kind: kind, size: 40),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hit.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${FileFormatUtils.formatSize(hit.sizeBytes)} · ${FileFormatUtils.shortenDevicePath(hit.path)}',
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
    );
  }
}
