import 'package:flutter/material.dart';

import 'screens/home_screen.dart';

void main() {
  runApp(const NoAdOfficeApp());
}

/// Root widget: sets up a Material 3 theme and the home screen. The app is
/// screen-size aware throughout (see [HomeScreen] and the viewer screens),
/// automatically adapting layouts between phones and tablets/landscape.
class NoAdOfficeApp extends StatelessWidget {
  const NoAdOfficeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'No Ad Office',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF3C7EFF),
        scaffoldBackgroundColor: const Color(0xFFF5F6F8),
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          foregroundColor: Colors.black87,
          elevation: 0.5,
        ),
      ),
      home: const HomeScreen(),
    );
  }
}
