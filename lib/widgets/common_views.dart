import 'package:flutter/material.dart';

/// Shared error view used across all document viewers (Word, Sheet, PPT, PDF).
///
/// Uses a scrollable body and caps error detail height so long platform
/// exceptions/stack traces never push the "重试" button off-screen on phones.
class DocumentErrorView extends StatelessWidget {
  final Object error;
  final String title;
  final VoidCallback? onRetry;

  const DocumentErrorView({
    super.key,
    required this.error,
    this.title = '无法打开该文件',
    this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline_rounded,
              color: Colors.red.shade400,
              size: 48,
            ),
            const SizedBox(height: 12),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: SingleChildScrollView(
                child: SelectableText(
                  '$error',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.grey, fontSize: 12.5),
                ),
              ),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重试'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
