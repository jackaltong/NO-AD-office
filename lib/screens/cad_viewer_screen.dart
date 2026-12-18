import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../parsers/cad_parser.dart';
import '../services/cad_asset_server.dart';
import '../utils/native_bridge.dart';

/// Offline CAD drawing viewer for DWG / DXF / DWT / DWS (rendered in-app via
/// bundled LibreDWG WebAssembly + Canvas2D) with one-tap landscape fullscreen
/// mode for wide engineering blueprints and external CAD app handoff for
/// proprietary/3D CAD formats.
class CadViewerScreen extends StatefulWidget {
  final String filePath;
  final String fileName;

  const CadViewerScreen({
    super.key,
    required this.filePath,
    required this.fileName,
  });

  @override
  State<CadViewerScreen> createState() => _CadViewerScreenState();
}

class _CadViewerScreenState extends State<CadViewerScreen> {
  late final String _ext;
  WebViewController? _controller;
  bool _openingExternal = false;
  bool _ready = false;
  bool _landscapeFullscreen = false;
  String? _bootError;
  String? _viewerError;

  @override
  void initState() {
    super.initState();
    _ext = widget.fileName.contains('.')
        ? widget.fileName.split('.').last.toLowerCase()
        : '';
    if (_canRenderInApp) {
      _bootViewer();
    }
  }

  @override
  void dispose() {
    if (_landscapeFullscreen) {
      _restoreSystemUi();
    }
    super.dispose();
  }

  bool get _canRenderInApp => inAppCadExtensions.contains(_ext);

  Future<void> _enterLandscapeFullscreen() async {
    setState(() => _landscapeFullscreen = true);
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  Future<void> _restoreSystemUi() async {
    await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  Future<void> _exitLandscapeFullscreen() async {
    await _restoreSystemUi();
    if (mounted) {
      setState(() => _landscapeFullscreen = false);
    }
  }

  Future<void> _bootViewer() async {
    try {
      final CadAssetServer server = await CadAssetServer.instance();
      final String url = server.urlForFile(widget.filePath, widget.fileName);

      final WebViewController controller = WebViewController();
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.setBackgroundColor(const Color(0xFF12161C));
      await controller.addJavaScriptChannel(
        'CadHost',
        onMessageReceived: _onViewerMessage,
      );
      await controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (NavigationRequest request) {
            final Uri? uri = Uri.tryParse(request.url);
            final bool local =
                uri != null && uri.host == '127.0.0.1' && uri.port == server.port;
            return local
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
          onWebResourceError: (WebResourceError error) {
            if (error.isForMainFrame == false) return;
            if (!mounted) return;
            setState(() => _bootError = '本地渲染引擎加载失败：${error.description}');
          },
        ),
      );

      if (controller.platform is AndroidWebViewController) {
        final AndroidWebViewController android =
            controller.platform as AndroidWebViewController;
        await android.setMediaPlaybackRequiresUserGesture(false);
      }

      await controller.loadRequest(Uri.parse(url));
      if (!mounted) return;
      setState(() {
        _controller = controller;
        _ready = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _bootError = '无法启动内置 CAD 引擎：$e');
    }
  }

  void _onViewerMessage(JavaScriptMessage message) {
    Map<String, dynamic> payload;
    try {
      payload = jsonDecode(message.message) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final String type = payload['type'] as String? ?? '';
    if (type == 'loaded') {
      setState(() => _viewerError = null);
      if (kDebugMode) debugPrint('CAD loaded: $payload');
    } else if (type == 'error') {
      setState(() => _viewerError = payload['message'] as String?);
    }
  }

  Future<void> _openWithExternalViewer() async {
    setState(() => _openingExternal = true);
    try {
      final bool opened = await NativeBridge.openExternalViewer(
        widget.filePath,
        widget.fileName,
      );
      if (!mounted) return;
      if (!opened) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未找到可打开该 CAD 文件的应用')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('调用外部 CAD 查看器失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _openingExternal = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_landscapeFullscreen && _canRenderInApp) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _exitLandscapeFullscreen();
        },
        child: Scaffold(
          backgroundColor: const Color(0xFF12161C),
          body: Stack(
            children: [
              Positioned.fill(child: _buildInAppViewer()),
              Positioned(
                top: 10,
                left: 14,
                child: SafeArea(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: IconButton(
                      icon: const Icon(
                        Icons.fullscreen_exit_rounded,
                        color: Colors.white,
                      ),
                      tooltip: '退出横屏全屏',
                      onPressed: _exitLandscapeFullscreen,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFF12161C),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1A2029),
        foregroundColor: Colors.white,
        title: Text(widget.fileName, overflow: TextOverflow.ellipsis),
        actions: <Widget>[
          if (_canRenderInApp)
            IconButton(
              tooltip: '横屏全屏看图',
              onPressed: _enterLandscapeFullscreen,
              icon: const Icon(Icons.screen_rotation_rounded),
            ),
          IconButton(
            tooltip: '用其他 CAD 应用打开',
            onPressed: _openingExternal ? null : _openWithExternalViewer,
            icon: _openingExternal
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.open_in_new_rounded),
          ),
        ],
      ),
      body: _canRenderInApp ? _buildInAppViewer() : _buildExternalOnlyState(),
    );
  }

  Widget _buildInAppViewer() {
    final String? bootError = _bootError;
    if (bootError != null) {
      return _CadFallbackState(
        title: '内置渲染引擎启动失败',
        message: bootError,
        onOpenExternal: _openingExternal ? null : _openWithExternalViewer,
      );
    }
    final WebViewController? controller = _controller;
    if (!_ready || controller == null) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white70),
      );
    }
    return Stack(
      children: <Widget>[
        Positioned.fill(child: WebViewWidget(controller: controller)),
        if (_viewerError != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Material(
              color: const Color(0xFF2A1D22),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        _viewerError!,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12.5,
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed:
                            _openingExternal ? null : _openWithExternalViewer,
                        icon: const Icon(Icons.open_in_new_rounded, size: 18),
                        label: const Text('尝试用其他 CAD 应用打开'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildExternalOnlyState() {
    return _CadFallbackState(
      title: '已识别 ${_ext.toUpperCase()} CAD 文件',
      message:
          '应用内离线渲染目前支持 DWG / DXF / DWT / DWS（AutoCAD R11 ~ 2018+）。'
          'DWF、DGN、STEP、IGES、STL 等属于其它厂商专有或 3D 模型格式，'
          '可点击下方按钮交由设备上已安装的专业 CAD 应用打开。',
      onOpenExternal: _openingExternal ? null : _openWithExternalViewer,
    );
  }
}

class _CadFallbackState extends StatelessWidget {
  final String title;
  final String message;
  final VoidCallback? onOpenExternal;

  const _CadFallbackState({
    required this.title,
    required this.message,
    this.onOpenExternal,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            const Icon(
              Icons.architecture_rounded,
              size: 64,
              color: Colors.white30,
            ),
            const SizedBox(height: 18),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 17,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white60,
                fontSize: 13,
                height: 1.6,
              ),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: onOpenExternal,
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: const Text('用其他 CAD 应用打开'),
            ),
          ],
        ),
      ),
    );
  }
}
