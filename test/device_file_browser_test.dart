// Widget test for the device-wide file browser: verifies that when the
// underlying storage permission is denied, the screen falls back to a
// friendly permission-request UI with a folder-picker escape hatch.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:no_ad_office/screens/device_file_browser_screen.dart';
import 'package:no_ad_office/screens/home_screen.dart' show FileCategory;
import 'package:no_ad_office/utils/native_bridge.dart';

void main() {
  setUp(() {
    NativeBridge.storagePermissionOverride = false;
  });

  tearDown(() {
    NativeBridge.storagePermissionOverride = null;
  });

  testWidgets(
    'Device file browser falls back to a permission request with a folder-picker escape hatch',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: DeviceFileBrowserScreen(category: FileCategory.pdf),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('需要文件访问权限'), findsOneWidget);
      expect(find.text('授予权限'), findsOneWidget);
      expect(find.text('暂不授权，从文件夹选择'), findsOneWidget);
    },
  );
}
